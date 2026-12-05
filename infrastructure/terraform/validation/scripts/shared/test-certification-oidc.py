#!/usr/bin/env python3
"""Certification workflows must never fall back to static keys or mint new ones."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import yaml

ROOT = Path(__file__).resolve().parents[5]

class OidcContract(unittest.TestCase):
    def test_no_static_aws_credentials_or_user_bootstrap(self):
        for path in (ROOT / '.github/workflows').glob('terraform-*.yml'):
            source = path.read_text()
            self.assertNotIn('secrets.AWS_ACCESS_KEY_ID', source, path)
            self.assertNotIn('secrets.AWS_SECRET_ACCESS_KEY', source, path)
            self.assertNotIn('create_access_key=true', source, path)
            self.assertNotIn('output -raw secret_access_key', source, path)

    def test_live_jobs_use_oidc_and_refresh_separate_cleanup_identity(self):
        document = yaml.safe_load((ROOT / '.github/workflows/terraform-manual-validation.yml').read_text())
        for name in ['aws-live', 'eks-live']:
            job = document['jobs'][name]
            self.assertEqual('write', job['permissions']['id-token'])
            sessions = [s for s in job['steps'] if s.get('uses', '').startswith('aws-actions/configure-aws-credentials@')]
            self.assertEqual(2, len(sessions))
            self.assertNotEqual(sessions[0]['with']['role-to-assume'], sessions[1]['with']['role-to-assume'])
            self.assertIn('always()', sessions[1]['if'])
            for session in sessions:
                self.assertTrue(session['with']['unset-current-credentials'])
                self.assertIn('vars.HONUA_AWS_', session['with']['role-to-assume'])
                self.assertNotIn('aws-access-key-id', session['with'])

    def test_eks_live_supplies_both_retained_keys(self):
        document = yaml.safe_load((ROOT / '.github/workflows/terraform-manual-validation.yml').read_text())
        job = document['jobs']['eks-live']
        for name in ['HONUA_AWS_KEY_RING_KMS_KEY_ARN', 'HONUA_AWS_CONNECTION_KMS_KEY_ARN']:
            self.assertEqual('${{ vars.' + name + ' }}', job['env'][name])
            self.assertTrue(any(name in step.get('run', '') for step in job['steps']
                                if step['name'] == 'Validate required credentials (EKS)'))
        step = next(step for step in job['steps'] if step['name'] == 'Run EKS validation with the OIDC session')
        script = step['run'].split('plan_dir=', 1)[0]
        result = subprocess.run(['bash', '-c', script + 'env | grep ^TF_VAR_managed_key_custody='],
                                env={**os.environ, 'HONUA_AWS_KEY_RING_KMS_KEY_ARN': 'ring-arn',
                                     'HONUA_AWS_CONNECTION_KMS_KEY_ARN': 'connection-arn'},
                                capture_output=True, text=True, check=True)
        self.assertEqual('TF_VAR_managed_key_custody={"key_ring_key_arn":"ring-arn","connection_key_arn":"connection-arn"}',
                         result.stdout.strip())

    def test_k8s_live_stages_private_identity_inputs_and_cleans_up(self):
        document = yaml.safe_load((ROOT / '.github/workflows/terraform-manual-validation.yml').read_text())
        step = next(step for step in document['jobs']['k8s-live']['steps']
                    if step['name'] == 'Run Kubernetes live integration script')
        source = step['run'].replace('${{ inputs.no_destroy }}', 'false')
        with tempfile.TemporaryDirectory() as tmp:
            runner = Path(tmp) / 'infrastructure/terraform/validation/scripts/k8s/run-k8s-terraform-integration.sh'
            runner.parent.mkdir(parents=True)
            runner.write_text("""#!/usr/bin/env bash
set -euo pipefail
[[ "$*" == "--cluster-mode external --access-mode port-forward --kubeconfig "* ]]
[[ "$(cat "$6")" == "sample-kubeconfig" && "$(stat -c %a "$6")" == 600 ]]
[[ "$(stat -c %a "$HONUA_KEY_CUSTODY_VALUES_FILE")" == 600 ]]
jq -e '.security.managedKeys.provider == "AwsKms"' "$HONUA_KEY_CUSTODY_VALUES_FILE" >/dev/null
[[ -z "${HONUA_K8S_KUBECONFIG+x}${HONUA_K8S_KEY_CUSTODY_VALUES_JSON+x}" ]]
touch ran
""")
            runner.chmod(0o700)
            environment = {**os.environ, 'RUNNER_TEMP': tmp, 'HONUA_READY_SLO_SECONDS': '120',
                           'HONUA_MAX_LOAD_ERROR_RATE_PERCENT': '1', 'HONUA_K8S_KUBECONFIG': 'sample-kubeconfig',
                           'HONUA_K8S_KEY_CUSTODY_VALUES_JSON': '{"security":{"managedKeys":{"provider":"AwsKms"}}}'}
            for value in ['RUN_UPGRADE_ROLLBACK', 'SKIP_OBSERVABILITY', 'SKIP_DB_RESILIENCE',
                          'SKIP_HELM_STATIC_VALIDATION', 'SKIP_SCALE_CHECK', 'SKIP_IDEMPOTENCY',
                          'SKIP_PROTOCOL_CHECKS']:
                environment['HONUA_' + value] = 'false'
            subprocess.run(['bash', '-c', source], cwd=tmp, env=environment, check=True)
            marker = Path(tmp) / 'ran'
            self.assertTrue(marker.is_file())
            self.assertEqual([], list(Path(tmp).glob('honua-k8s.*')))
            marker.unlink()
            environment['HONUA_K8S_KEY_CUSTODY_VALUES_JSON'] = 'malformed-operator-secret'
            result = subprocess.run(['bash', '-c', source], cwd=tmp, env=environment, capture_output=True, text=True)
            self.assertNotEqual(0, result.returncode)
            self.assertNotIn('malformed-operator-secret', result.stdout + result.stderr)
            self.assertFalse(marker.exists())

    def test_scheduled_cleanup_authenticates_before_sweep(self):
        for name, key in [('terraform-validation-iam-sweeper.yml', 'sweep'), ('terraform-validation-infra-reaper.yml', 'reap'), ('release-cell-reaper.yml', 'reap')]:
            document = yaml.safe_load((ROOT / '.github/workflows' / name).read_text())
            self.assertEqual('write', document['permissions']['id-token'])
            job = document['jobs'][key]
            sessions = [i for i, step in enumerate(job['steps']) if step.get('uses', '').startswith('aws-actions/configure-aws-credentials@')]
            self.assertEqual(1, len(sessions))
            sweep = next(i for i, step in enumerate(job['steps']) if 'sweep-orphaned-validation-' in step.get('run', ''))
            self.assertLess(sessions[0], sweep)

if __name__ == '__main__':
    unittest.main()
