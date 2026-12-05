import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { canonicalize, validateDocument } from './validate-operator-contract.mjs';

const schema = JSON.parse(readFileSync(new URL('../../../contracts/operator-contract.v2.schema.json', import.meta.url)));
const terraformOutput = JSON.parse(readFileSync(new URL('../../../contracts/fixtures/valid-aws-ecs-small.json', import.meta.url)));
const validator = fileURLToPath(new URL('./validate-operator-contract.mjs', import.meta.url));
const historical = Object.fromEntries(
  ['deployment_contract', 'validation_contract', 'operations_contract'].map(key => [key, terraformOutput[key].value]),
);
const options = { schema, requireQualified: true, requireManagedKeyCustody: true };
const custody = {
  provider: 'aws-kms',
  key_ring_key_arn: 'arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000001',
  connection_key_arn: 'arn:aws:kms:us-east-1:123456789012:key/mrk-00000000000000000000000000000002',
};
const retiredKind = 'connection_encryption_master_key';
const archivedRedis = 'redis_connection';

function managed() {
  const envelope = structuredClone(historical);
  envelope.deployment_contract.key_custody = { ...custody };
  envelope.operations_contract.key_custody = { ...custody };
  delete envelope.deployment_contract.secret_refs[retiredKind];
  delete envelope.operations_contract.secrets.references[retiredKind];
  delete envelope.deployment_contract.secret_refs[archivedRedis];
  delete envelope.operations_contract.secrets.references[archivedRedis];
  envelope.deployment_contract.dependencies.cache = { kind: 'none', enabled: false, secret_ref: null };
  envelope.operations_contract.resilience.cache_enabled = false;
  envelope.operations_contract.resilience.protection_profile.durable_state.cache_enabled = false;
  return bindDigest(envelope);
}

function bindDigest(envelope) {
  for (const contract of Object.values(envelope)) delete contract.identity.contract_digest;
  const bytes = canonicalize({ schema_version: 'honua.operator-contract/v2', ...envelope });
  const digest = createHash('sha256').update(bytes).digest('hex');
  for (const contract of Object.values(envelope)) contract.identity.contract_digest = digest;
  return envelope;
}

test('historical handoffs keep ordinary v2 validation and fail the fresh-install gate', () => {
  assert.deepEqual(validateDocument(historical, { schema, requireQualified: true }), []);
  assert(validateDocument(historical, options).some(finding => finding.code === 'E_MANAGED_KEY_CUSTODY'));
});

test('the CLI accepts matching exact purpose keys and the digest covers those keys', () => {
  const document = managed();
  const result = spawnSync(process.execPath, [validator, '--require-qualified', '--require-managed-key-custody', '-'], {
    input: JSON.stringify(document),
    encoding: 'utf8',
  });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  document.deployment_contract.key_custody.key_ring_key_arn += '0';
  assert(validateDocument(document, options).some(finding => finding.code === 'E_DIGEST_MISMATCH'));
});

test('a managed handoff cannot omit one projection or bind different purpose keys', () => {
  const document = managed();
  delete document.operations_contract.key_custody;
  assert(validateDocument(document, { schema }).some(finding => finding.code === 'E_MANAGED_KEY_CUSTODY'));
  document.operations_contract.key_custody = { ...custody, connection_key_arn: custody.key_ring_key_arn };
  assert(validateDocument(document, options).some(finding => finding.code === 'E_MANAGED_KEY_CUSTODY'));
});

test('managed custody requires distinct exact keys and cannot carry retired secret references', () => {
  const document = managed();
  for (const contract of [document.deployment_contract, document.operations_contract]) {
    contract.key_custody.connection_key_arn = contract.key_custody.key_ring_key_arn;
  }
  assert(validateDocument(document, options).some(finding => finding.message.includes('distinct KMS keys')));
  const references = historical.operations_contract.secrets.references;
  document.operations_contract.secrets.references.renamed = references[retiredKind];
  assert(validateDocument(document, options).some(finding => finding.message.includes('retired key custody')));
  document.operations_contract.key_custody.connection_key_arn = 'arn:aws:kms:us-east-1:123456789012:alias/honua';
  assert(validateDocument(document, options).some(finding => finding.code === 'E_SCHEMA' && finding.path.endsWith('.connection_key_arn')));
});

test('managed handoffs reject multi-Region replicas even during ordinary v2 validation', () => {
  const document = managed();
  const ring = 'arn:aws:kms:us-west-2:123456789012:key/mrk-00000000000000000000000000000001';
  for (const contract of [document.deployment_contract, document.operations_contract]) {
    contract.key_custody.key_ring_key_arn = ring;
  }
  assert.deepEqual(validateDocument(bindDigest(document), { schema }), []);
  for (const contract of [document.deployment_contract, document.operations_contract]) {
    contract.key_custody.connection_key_arn = ring.replace('us-west-2', 'us-east-1');
  }
  const findings = validateDocument(bindDigest(document), { schema });
  assert(findings.some(finding => finding.code === 'E_MANAGED_KEY_CUSTODY'
    && finding.message.includes('distinct KMS keys')), JSON.stringify(findings));
});

test('managed contracts refuse Redis in every deployment and operations projection', async (t) => {
  const historicalRef = historical.operations_contract.secrets.references[archivedRedis];
  const cases = [
    ['$.deployment_contract.dependencies.cache.kind', 'aws-elasticache-redis'],
    ['$.deployment_contract.dependencies.cache.enabled', true],
    ['$.deployment_contract.dependencies.cache.secret_ref', historicalRef.id],
    ['$.deployment_contract.secret_refs.redis_connection', historicalRef.id],
    ['$.operations_contract.resilience.cache_enabled', true],
    ['$.operations_contract.resilience.protection_profile.durable_state.cache_enabled', true],
    ['$.operations_contract.secrets.references.redis_connection', historicalRef],
    ['$.operations_contract.secrets.references.stale_cache', historicalRef],
  ];

  for (const [path, value] of cases) {
    await t.test(path, () => {
      const document = managed();
      const fields = path.split('.').slice(1);
      const name = fields.pop();
      fields.reduce((parent, key) => parent[key], document)[name] = value;
      bindDigest(document);

      for (const flags of [{ schema }, options]) {
        const findings = validateDocument(document, flags);
        assert(findings.some(finding => finding.code === 'E_RETIRED_CACHE' && finding.path === path),
          JSON.stringify(findings));
      }
    });
  }
});
