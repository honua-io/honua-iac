#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../../.." && pwd)"
POLICY_GATE_SCRIPT="$SCRIPT_DIR/terraform-policy-gate.sh"
SOURCE_ROOT="${1:-$REPO_ROOT/infrastructure/terraform}"

if [[ ! -x "$POLICY_GATE_SCRIPT" ]]; then
  echo "[ERROR] terraform-policy-gate.sh is not executable: $POLICY_GATE_SCRIPT" >&2
  exit 1
fi

if [[ ! -d "$SOURCE_ROOT" ]]; then
  echo "[ERROR] Terraform root not found: $SOURCE_ROOT" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
FAKE_BIN="$TMP_DIR/fake-bin"
mkdir -p "$FAKE_BIN"

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

cat > "$FAKE_BIN/tflint" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "--init" ]]; then
  exit 0
fi
exit "${FAKE_TFLINT_EXIT_CODE:-0}"
EOF

cat > "$FAKE_BIN/checkov" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit "${FAKE_CHECKOV_EXIT_CODE:-0}"
EOF

cat > "$FAKE_BIN/tfsec" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit "${FAKE_TFSEC_EXIT_CODE:-0}"
EOF

chmod +x "$FAKE_BIN/tflint" "$FAKE_BIN/checkov" "$FAKE_BIN/tfsec"

# Build a hermetic copy of the Terraform tree to run the gate against. We exclude
# provider/module caches (.terraform) and Terraform state so the custom policy
# checks see only repository-managed sources. This mirrors how ripgrep skips
# .gitignored paths in CI; without it the grep fallback would descend into
# downloaded modules that legitimately contain wildcard IAM actions and produce
# false positives, and the negative cases below would not be isolated.
FIXTURE_ROOT="$TMP_DIR/fixture"
mkdir -p "$FIXTURE_ROOT"
(
  cd "$SOURCE_ROOT"
  tar \
    --exclude='.terraform' \
    --exclude='.terraform.lock.hcl' \
    --exclude='*.tfstate' \
    --exclude='*.tfstate.*' \
    -cf - .
) | (
  cd "$FIXTURE_ROOT"
  tar -xf -
)

run_gate() {
  local strict="$1"
  local tflint_code="$2"
  local checkov_code="$3"
  local tfsec_code="$4"
  local target_root="${5:-$FIXTURE_ROOT}"

  GATE_OUTPUT_FILE="$TMP_DIR/policy-gate-$(basename "$target_root")-${strict}-${tflint_code}-${checkov_code}-${tfsec_code}.log"
  set +e
  PATH="$FAKE_BIN:$PATH" \
    FAKE_TFLINT_EXIT_CODE="$tflint_code" \
    FAKE_CHECKOV_EXIT_CODE="$checkov_code" \
    FAKE_TFSEC_EXIT_CODE="$tfsec_code" \
    HONUA_TERRAFORM_POLICY_STRICT="$strict" \
    "$POLICY_GATE_SCRIPT" "$target_root" >"$GATE_OUTPUT_FILE" 2>&1
  GATE_EXIT_CODE=$?
  set -e
}

assert_output_contains() {
  local pattern="$1"
  if ! grep -Eq "$pattern" "$GATE_OUTPUT_FILE"; then
    echo "[ERROR] Expected pattern not found: $pattern" >&2
    cat "$GATE_OUTPUT_FILE" >&2
    exit 1
  fi
}

# --- Scanner exit-code plumbing (strict vs non-strict) ---

run_gate "false" 2 0 0
if [[ "$GATE_EXIT_CODE" -ne 0 ]]; then
  echo "[ERROR] Non-strict mode should not fail when tflint fails (exit code: $GATE_EXIT_CODE)" >&2
  cat "$GATE_OUTPUT_FILE" >&2
  exit 1
fi
assert_output_contains 'continuing because strict mode is disabled'

run_gate "true" 0 7 0
if [[ "$GATE_EXIT_CODE" -ne 7 ]]; then
  echo "[ERROR] Strict mode should propagate checkov exit code 7 (got $GATE_EXIT_CODE)" >&2
  cat "$GATE_OUTPUT_FILE" >&2
  exit 1
fi
assert_output_contains 'checkov modules failed with exit code 7'

run_gate "true" 5 0 0
if [[ "$GATE_EXIT_CODE" -ne 5 ]]; then
  echo "[ERROR] Strict mode should propagate tflint exit code 5 (got $GATE_EXIT_CODE)" >&2
  cat "$GATE_OUTPUT_FILE" >&2
  exit 1
fi
assert_output_contains 'tflint \(.+\) failed with exit code 5'

# --- Custom security-guard coverage ---
#
# The strict/non-strict cases above only exercise scanner exit-code propagation.
# They do not prove the bespoke guards in run_custom_policy_checks() actually
# catch a violation. assert_regex_absent passes whenever its pattern matches
# nothing, so a stale or typo'd "absent" guard would silently false-pass. The
# cases below inject each disallowed pattern those guards target and assert the
# gate exits non-zero with the matching label, so a neutered guard regex fails
# the suite instead of going unnoticed.

# Positive control: a clean copy of the tree passes all gates (scanners stubbed
# green). This guards against the negative cases passing for the wrong reason
# (e.g. an unrelated guard already failing on the pristine fixture).
run_gate "true" 0 0 0
if [[ "$GATE_EXIT_CODE" -ne 0 ]]; then
  echo "[ERROR] Clean fixture should pass the policy gate (exit code: $GATE_EXIT_CODE)" >&2
  cat "$GATE_OUTPUT_FILE" >&2
  exit 1
fi
assert_output_contains 'Terraform policy gate checks completed successfully'

assert_violation_detected() {
  local label="$1"
  local target_file="$2"
  local inject_line="$3"

  local fixture="$TMP_DIR/violation-$label"
  rm -rf "$fixture"
  cp -a "$FIXTURE_ROOT" "$fixture"

  local target_path="$fixture/$target_file"
  if [[ ! -f "$target_path" ]]; then
    echo "[ERROR] Negative-test target file not found: $target_path" >&2
    exit 1
  fi
  printf '\n%s\n' "$inject_line" >> "$target_path"

  run_gate "true" 0 0 0 "$fixture"
  if [[ "$GATE_EXIT_CODE" -eq 0 ]]; then
    echo "[ERROR] Policy gate did not fail after injecting '$label' violation into $target_file" >&2
    cat "$GATE_OUTPUT_FILE" >&2
    exit 1
  fi
  assert_output_contains "Policy check failed \\($label\\): disallowed pattern found"
  rm -rf "$fixture"
}

# The injected violation strings are assembled from fragments so this test file
# does not itself contain any literal pattern the assert_regex_absent guards
# match -- the policy gate scans the whole Terraform tree, which includes this
# file, so a raw literal here would make the real gate flag its own test.
Q='"'
STAR='*'
DOLLAR='$'
OPEN_BRACE='{'
RC='redis_connection'

# Least-privilege IAM (HCL list form and embedded JSON policy form).
assert_violation_detected 'least-privilege-actions' \
  'modules/aws-ecs/main.tf' "  actions = [${Q}${STAR}${Q}]"
assert_violation_detected 'least-privilege-actions-json' \
  'modules/aws-ecs/main.tf' "        ${Q}Action${Q}: ${Q}${STAR}${Q}"

# Fresh AWS deployments and shared data stacks use PostgreSQL.
assert_violation_detected 'aws-serverless-no-redis' \
  'modules/aws-serverless/main.tf' "  ConnectionStrings__redis = local.${RC}"
assert_violation_detected 'aws-serverless-no-redis' \
  'modules/aws-serverless/main.tf' '  elasticache_subnets = ["10.0.5.0/24"]'
assert_violation_detected 'aws-eks-no-redis' \
  'modules/aws-eks/main.tf' '  elasticache_subnet_ipv6_prefixes = [5]'
assert_violation_detected 'aws-eks-no-redis' \
  'modules/aws-eks/data-plane.tf' "resource ${Q}aws_elasticache_replication_group${Q} ${Q}cache${Q} {"
assert_violation_detected 'aws-ecs-no-redis' \
  'modules/aws-ecs/main.tf' "  name = ${Q}ConnectionStrings__Redis${Q}"
assert_violation_detected 'azure-data-no-redis' \
  'modules/azure-data/main.tf' "resource ${Q}azurerm_redis_cache${Q} ${Q}cache${Q} {"
assert_violation_detected 'aws-data-no-redis' \
  'modules/aws-data/main.tf' "resource ${Q}aws_elasticache_subnet_group${Q} ${Q}cache${Q} {"
assert_violation_detected 'azure-functions-redis-plaintext-env' \
  'modules/azure-functions/main.tf' "  ConnectionStrings__redis = local.${RC}"

# The AWS validation runner must never execute its data-cache files.
assert_violation_detected 'aws-cache-source-execution' \
  'validation/scripts/aws/run-aws-terraform-integration.sh' "  source ${Q}${DOLLAR}DATA_CACHE_FILE${Q}"

# Helm provider must declare a kubernetes block, not a kubernetes attribute (=).
assert_violation_detected 'helm-provider-kubernetes-attribute' \
  'examples/observability/main.tf' "  kubernetes = ${OPEN_BRACE}"

# The runtime requires two retained wrapping keys. Reject a default even when
# all external scanners report success.
REQUIRED_KEY_FIXTURE="$TMP_DIR/violation-managed-key-custody-required"
cp -a "$FIXTURE_ROOT" "$REQUIRED_KEY_FIXTURE"
sed -i '/variable "managed_key_custody" {/a\  default = null' \
  "$REQUIRED_KEY_FIXTURE/modules/aws-ecs/managed-key-custody.tf"
run_gate "true" 0 0 0 "$REQUIRED_KEY_FIXTURE"
if [[ "$GATE_EXIT_CODE" -eq 0 ]]; then
  echo "[ERROR] Policy gate accepted a default for managed_key_custody" >&2
  cat "$GATE_OUTPUT_FILE" >&2
  exit 1
fi
assert_output_contains 'Policy check failed \(managed-key-custody-required\)'
rm -rf "$REQUIRED_KEY_FIXTURE"

# Validation runners must supply the same retained key identifiers to Terraform. Removing
# either the host export or Docker forwarding must fail the custom gate.
for wiring_case in \
  'aws-validation-managed-key-custody:export TF_VAR_managed_key_custody' \
  'aws-docker-managed-key-custody:-e TF_VAR_managed_key_custody'; do
  wiring_label="${wiring_case%%:*}"
  wiring_pattern="${wiring_case#*:}"
  WIRING_FIXTURE="$TMP_DIR/violation-$wiring_label"
  cp -a "$FIXTURE_ROOT" "$WIRING_FIXTURE"
  sed -i "\\|$wiring_pattern|d" \
    "$WIRING_FIXTURE/validation/scripts/aws/run-aws-terraform-integration.sh"
  run_gate "true" 0 0 0 "$WIRING_FIXTURE"
  if [[ "$GATE_EXIT_CODE" -eq 0 ]]; then
    echo "[ERROR] Policy gate accepted missing validation wiring: $wiring_label" >&2
    cat "$GATE_OUTPUT_FILE" >&2
    exit 1
  fi
  assert_output_contains "Policy check failed \\($wiring_label\\): expected pattern not found"
  rm -rf "$WIRING_FIXTURE"
done

# --- governed execution substrate guards (honua-iac#149) ---------------------
#
# The state bootstrap's hardening, the certified identity's role boundaries, and
# the unsupported IAM-user bootstraps' hard markers are all "assert_regex_present"
# guards: they false-pass if the guard itself rots. These cases delete the exact
# property each guard protects and require the gate to notice.

assert_missing_property_detected() {
  local label="$1"
  local target_file="$2"
  local delete_pattern="$3"

  local fixture="$TMP_DIR/violation-$label"
  rm -rf "$fixture"
  cp -a "$FIXTURE_ROOT" "$fixture"

  local target_path="$fixture/$target_file"
  if [[ ! -f "$target_path" ]]; then
    echo "[ERROR] Negative-test target file not found: $target_path" >&2
    exit 1
  fi
  sed -i "\\|$delete_pattern|d" "$target_path"

  run_gate "true" 0 0 0 "$fixture"
  if [[ "$GATE_EXIT_CODE" -eq 0 ]]; then
    echo "[ERROR] Policy gate accepted a missing '$label' property in $target_file" >&2
    cat "$GATE_OUTPUT_FILE" >&2
    exit 1
  fi
  assert_output_contains "Policy check failed \\($label\\): expected pattern not found"
  rm -rf "$fixture"
}

# Both archived Azure workload runners must retain the entrypoint guard.
for archived_runner in run-azure-terraform-integration.sh run-aks-terraform-integration.sh; do
  assert_missing_property_detected 'archived-azure-validation-entrypoint' \
    "validation/scripts/azure/$archived_runner" '^refuse_archived_azure_workload '
done

# Backend hardening: a state bucket that can be published, unversioned, or
# destroyed is not a trustworthy state store.
assert_missing_property_detected 'tfstate-restrict-public-buckets' \
  'bootstrap/aws-tfstate/main.tf' 'restrict_public_buckets = true'
assert_missing_property_detected 'tfstate-insecure-transport-denied' \
  'bootstrap/aws-tfstate/main.tf' 'aws:SecureTransport'
assert_missing_property_detected 'tfstate-protection-tamper-denied' \
  'bootstrap/aws-tfstate/main.tf' 'DenyStateSubstrateAdministration'

# Role boundaries: the deployment role must stay out of the state substrate and
# must never be able to mint a long-lived credential.
assert_missing_property_detected 'exec-identity-state-substrate-denied' \
  'bootstrap/aws-exec-identity/main.tf' 'DenyStateSubstrateAccess'
assert_missing_property_detected 'exec-identity-long-lived-credentials-denied' \
  'bootstrap/aws-exec-identity/main.tf' 'DenyLongLivedCredentials'
assert_missing_property_detected 'exec-identity-privileged-passrole-denied' \
  'bootstrap/aws-exec-identity/main.tf' 'DenyPassingPrivilegedRoles'

# The unsupported local-only bootstraps must keep their machine-readable marker
# and reject the unsafe ECS access-key input at variable-validation time.
assert_missing_property_detected 'unsupported-bootstrap-input-validation' \
  'bootstrap/aws-ecs/variables.tf' 'condition     = !var.create_access_key'
assert_missing_property_detected 'unsupported-bootstrap-output-marker' \
  'bootstrap/aws-ecs/outputs.tf' 'output "supported_for_release"'
assert_missing_property_detected 'unsupported-bootstrap-posture-tag' \
  'bootstrap/aws-eks/main.tf' 'HonuaReleasePosture'

# The certified identity path must not grow a long-lived principal. The literal
# is assembled from fragments so this test file does not itself trip the guard.
IAM_USER_RESOURCE="resource ${Q}aws_iam_user${Q} ${Q}smuggled${Q} {"
assert_violation_detected 'exec-identity-no-iam-user' \
  'bootstrap/aws-exec-identity/main.tf' "$IAM_USER_RESOURCE"

# Lambda certification's IAM boundary must fail closed when a property is
# removed, and must reject a new global resource or repository-policy write.
LAMBDA_CERT='examples/aws-cert/lambda-preview-cert.tf'
assert_violation_detected 'lambda-cert-no-global-resources' \
  "$LAMBDA_CERT" "  resources = [${Q}${STAR}${Q}]"
assert_violation_detected 'lambda-cert-no-extra-capabilities' \
  "$LAMBDA_CERT" "  actions = [${Q}ecr:SetRepositoryPolicy${Q}]"
assert_violation_detected 'lambda-cert-no-extra-capabilities' \
  "$LAMBDA_CERT" "  actions = [${Q}ec2:CreateNetworkInterface${Q}]"
assert_missing_property_detected 'lambda-cert-vpc-eni-statement' \
  "$LAMBDA_CERT" 'sid = "CertificationVpcEni"'
# An ec2 action beyond the six ENI actions inside the ENI statement must fail.
eni_fixture="$TMP_DIR/violation-lambda-cert-vpc-eni-allowlist"
rm -rf "$eni_fixture"; cp -a "$FIXTURE_ROOT" "$eni_fixture"
sed -i 's|"ec2:UnassignPrivateIpAddresses",|"ec2:UnassignPrivateIpAddresses",\n      "ec2:RunInstances",|' "$eni_fixture/$LAMBDA_CERT"
# ...and inside the caller's describe statement.
desc_fixture="$TMP_DIR/violation-lambda-cert-vpc-describe-allowlist"
rm -rf "$desc_fixture"; cp -a "$FIXTURE_ROOT" "$desc_fixture"
sed -i 's|"ec2:DescribeVpcs",|"ec2:DescribeVpcs",\n      "ec2:AuthorizeSecurityGroupIngress",|' "$desc_fixture/$LAMBDA_CERT"
run_gate "true" 0 0 0 "$desc_fixture"
if [[ "$GATE_EXIT_CODE" -eq 0 ]]; then
  echo "[ERROR] Policy gate accepted an extra ec2 action inside CertificationVpcDescribe" >&2
  exit 1
fi
run_gate "true" 0 0 0 "$eni_fixture"
if [[ "$GATE_EXIT_CODE" -eq 0 ]]; then
  echo "[ERROR] Policy gate accepted an extra ec2 action inside CertificationVpcEni" >&2
  exit 1
fi
assert_missing_property_detected 'lambda-cert-service-trust' \
  "$LAMBDA_CERT" 'identifiers.*lambda.amazonaws.com'
assert_missing_property_detected 'lambda-cert-execution-boundary' \
  "$LAMBDA_CERT" 'permissions_boundary ='
assert_missing_property_detected 'lambda-cert-required-run-tag' \
  "$LAMBDA_CERT" 'aws:RequestTag/honua-cert-run'
assert_missing_property_detected 'lambda-cert-tagged-lifecycle' \
  "$LAMBDA_CERT" 'aws:ResourceTag/honua-purpose'
assert_missing_property_detected 'lambda-cert-passrole-service' \
  "$LAMBDA_CERT" 'iam:PassedToService'
assert_missing_property_detected 'lambda-cert-passrole-resource' \
  "$LAMBDA_CERT" 'resources.*aws_iam_role.lambda_preview_execution.arn'
assert_missing_property_detected 'lambda-cert-image-pull-source' \
  "$LAMBDA_CERT" 'aws:SourceArn'
assert_missing_property_detected 'lambda-cert-immutable-images' \
  "$LAMBDA_CERT" 'image_tag_mutability'

# ecr:GetAuthorizationToken is the one action AWS exposes only on Resource "*".
# It is tolerated as a single statement, but only while it stays confined to the
# certification region; dropping that condition must fail the gate.
assert_missing_property_detected 'lambda-cert-auth-token-region' \
  "$LAMBDA_CERT" 'aws:RequestedRegion'

# A wildcard resource list split across lines is ordinary HCL formatting, and a
# line-oriented regex cannot see it. The guard collapses whitespace per
# statement; this proves the multiline form is still rejected.
MULTILINE_WILDCARD="$(printf '  resources = [\n    %s%s%s\n  ]' "$Q" "$STAR" "$Q")"
assert_violation_detected 'lambda-cert-no-global-resources' \
  "$LAMBDA_CERT" "$MULTILINE_WILDCARD"

# The presence guards must be scoped to the statement or block that carries the
# invariant. The Lambda service principal and the purpose resource tag each
# appear twice in the substrate, so deleting only the guarded copy must still
# fail even though the unrelated copy remains and would satisfy a file-wide
# match. assert_missing_property_detected deletes every matching line and so
# cannot detect this; these cases delete one occurrence.
delete_nth_match() {
  local file="$1"
  local pattern="$2"
  local occurrence="$3"

  awk -v pat="$pattern" -v n="$occurrence" '
    $0 ~ pat { count++; if (count == n) next }
    { print }
  ' "$file" > "$file.scoped" && mv "$file.scoped" "$file"
}

assert_scoped_guard_detected() {
  local label="$1"
  local pattern="$2"
  local occurrence="$3"

  local fixture="$TMP_DIR/violation-scoped-$label-$occurrence"
  rm -rf "$fixture"
  cp -a "$FIXTURE_ROOT" "$fixture"

  local target_path="$fixture/$LAMBDA_CERT"
  local before after
  before="$(grep -Ec "$pattern" "$target_path")"
  delete_nth_match "$target_path" "$pattern" "$occurrence"
  after="$(grep -Ec "$pattern" "$target_path")"

  if [[ "$after" -ne $((before - 1)) || "$after" -lt 1 ]]; then
    echo "[ERROR] Scoped test setup for '$label' did not leave a decoy match ($before -> $after)" >&2
    exit 1
  fi

  run_gate "true" 0 0 0 "$fixture"
  if [[ "$GATE_EXIT_CODE" -eq 0 ]]; then
    echo "[ERROR] Policy gate accepted removal of occurrence $occurrence of '$pattern' ($label)" >&2
    cat "$GATE_OUTPUT_FILE" >&2
    exit 1
  fi
  assert_output_contains "Policy check failed \\($label\\): expected pattern not found"
  rm -rf "$fixture"
}

# The Lambda service principal also appears in the ECR repository policy (one
# statement per pulling function scope), so the execution-role trust is not at
# a fixed index. Resolve the occurrence inside the trust block and delete
# exactly that one, leaving the ECR copies as decoys.
lambda_trust_occurrence="$(awk -v pat='identifiers.*lambda[.]amazonaws[.]com' '
  /data "aws_iam_policy_document" "lambda_preview_trust"/ { in_trust = 1 }
  $0 ~ pat { n++; if (in_trust) { print n; exit } }
' "$FIXTURE_ROOT/$LAMBDA_CERT")"
if [[ -z "$lambda_trust_occurrence" || "$lambda_trust_occurrence" -lt 2 ]]; then
  echo "[ERROR] Could not resolve the lambda_preview_trust principal behind a decoy (got '${lambda_trust_occurrence}')" >&2
  exit 1
fi
assert_scoped_guard_detected 'lambda-cert-service-trust' \
  'identifiers.*lambda[.]amazonaws[.]com' "$lambda_trust_occurrence"
# Occurrence 1 is the function invoke/delete lifecycle condition, occurrence 2
# the ECR mirror grant.
assert_scoped_guard_detected 'lambda-cert-tagged-lifecycle' \
  'aws:ResourceTag/honua-purpose' 1

# --- honua-iac#168: teardown scope, trust isolation, bootstrap inventory ------
#
# Each case applies one sed mutation to a copy of the tree, refuses a mutation
# that changed nothing (a stale sed would otherwise pass vacuously), and
# requires the gate to fail with the named guard.
MUTATION_COUNT=0
assert_mutation_detected() {
  local label="$1"
  local target_file="$2"
  local sed_script="$3"
  local expected="$4"

  MUTATION_COUNT=$((MUTATION_COUNT + 1))
  local fixture="$TMP_DIR/mutation-$MUTATION_COUNT-$label"
  rm -rf "$fixture"
  cp -a "$FIXTURE_ROOT" "$fixture"

  local target_path="$fixture/$target_file"
  if [[ ! -f "$target_path" ]]; then
    echo "[ERROR] Negative-test target file not found: $target_path" >&2
    exit 1
  fi
  sed -i "$sed_script" "$target_path"
  if cmp -s "$FIXTURE_ROOT/$target_file" "$target_path"; then
    echo "[ERROR] Mutation $MUTATION_COUNT for '$label' did not change $target_file" >&2
    exit 1
  fi

  run_gate "true" 0 0 0 "$fixture"
  if [[ "$GATE_EXIT_CODE" -eq 0 ]]; then
    echo "[ERROR] Policy gate accepted mutation $MUTATION_COUNT ($label) of $target_file: $sed_script" >&2
    cat "$GATE_OUTPUT_FILE" >&2
    exit 1
  fi
  assert_output_contains "Policy check failed \\($label\\): $expected"
  rm -rf "$fixture"
}

NOT_FOUND='expected pattern not found'
DISALLOWED='disallowed pattern found'
OIDC_COMPONENT='components/aws-github-oidc/main.tf'
CERT_README='examples/aws-cert/README.md'

# Run namespace: widening either per-run ARN lets teardown reach foreign resources.
assert_mutation_detected 'lambda-cert-run-namespace' "$LAMBDA_CERT" \
  's|:function:honua-certrun-lambda-\*"|:function:honua-*"|' "$NOT_FOUND"
assert_mutation_detected 'lambda-cert-run-namespace' "$LAMBDA_CERT" \
  's|/aws/lambda/honua-certrun-lambda-\*"|/aws/lambda/*"|' "$NOT_FOUND"

# Tag preservation: the Deny must stay a Deny and must keep covering both keys.
assert_mutation_detected 'lambda-cert-tag-preservation' "$LAMBDA_CERT" \
  's|effect    = "Deny"|effect    = "Allow"|' "$NOT_FOUND"
assert_mutation_detected 'lambda-cert-tag-preservation' "$LAMBDA_CERT" \
  '/PreserveCertificationPurpose[[:space:]]*=/d' "$NOT_FOUND"
# Dropping the Null condition would make the Deny block initial tagging.
assert_mutation_detected 'lambda-cert-tag-preservation' "$LAMBDA_CERT" \
  '/test     = "Null"/,/^      }/d' "$NOT_FOUND"

# Destructive and identity-passing actions stay in their sanctioned statement.
assert_mutation_detected 'lambda-cert-destructive-action-scope' "$LAMBDA_CERT" \
  's|"lambda:PublishVersion",|"lambda:PublishVersion",\n      "lambda:DeleteFunction",|' "$DISALLOWED"
assert_mutation_detected 'lambda-cert-destructive-action-scope' "$LAMBDA_CERT" \
  's|actions   = \["lambda:GetFunction", "lambda:ListTags"\]|actions   = ["lambda:GetFunction", "lambda:ListTags", "logs:DeleteLogGroup"]|' "$DISALLOWED"
assert_mutation_detected 'lambda-cert-destructive-action-scope' "$LAMBDA_CERT" \
  's|"ecr:PutImage"|"ecr:PutImage",\n      "ecr:BatchDeleteImage"|' "$DISALLOWED"
assert_mutation_detected 'lambda-cert-destructive-action-scope' "$LAMBDA_CERT" \
  's|actions   = \["lambda:GetFunction", "lambda:ListTags"\]|actions   = ["lambda:GetFunction", "lambda:ListTags", "iam:PassRole"]|' "$DISALLOWED"
assert_mutation_detected 'lambda-cert-destructive-action-scope' "$LAMBDA_CERT" \
  's|actions   = \["lambda:GetFunction", "lambda:ListTags"\]|actions   = ["lambda:GetFunction", "lambda:ListTags", "lambda:TagResource"]|' "$DISALLOWED"

# ...a sanctioned statement cannot silently lose its grant...
assert_mutation_detected 'lambda-cert-required-action-grant' "$LAMBDA_CERT" \
  '/"logs:DeleteLogGroup"/d' "$NOT_FOUND"
assert_mutation_detected 'lambda-cert-required-action-grant' "$LAMBDA_CERT" \
  's|actions   = \["lambda:DeleteFunction"\]|actions   = ["lambda:GetFunction"]|' "$NOT_FOUND"
assert_mutation_detected 'lambda-cert-required-action-grant' "$LAMBDA_CERT" \
  's|actions   = \["iam:PassRole"\]|actions   = ["iam:GetRole"]|' "$NOT_FOUND"

# ...and each sanctioned statement keeps its namespaced resource scope.
assert_mutation_detected 'lambda-cert-destructive-resource-scope' "$LAMBDA_CERT" \
  's|resources = \["\${module.honua.lambda_function_arn}:\*"\]|resources = [module.honua.lambda_function_arn, "${module.honua.lambda_function_arn}:*"]|' "$NOT_FOUND"
assert_mutation_detected 'lambda-cert-destructive-resource-scope' "$LAMBDA_CERT" \
  's|resources = \["\${local.lambda_preview_log_arn}:\*"\]|resources = ["arn:aws:logs:us-east-1:123456789012:log-group:/aws/lambda/honua-cert*"]|' "$NOT_FOUND"

# Trust isolation: no federation in the substrate, policy on the existing role,
# and the component trust keeps its audience/subject conditions.
assert_mutation_detected 'lambda-cert-oidc-trust-untouched' "$LAMBDA_CERT" \
  '$a\  actions = ["sts:AssumeRoleWithWebIdentity"]' "$DISALLOWED"
assert_mutation_detected 'lambda-cert-oidc-role-attachment' "$LAMBDA_CERT" \
  's|role   = module.github_oidc.role_name|role   = aws_iam_role.lambda_preview_execution.id|' "$NOT_FOUND"
assert_mutation_detected 'oidc-trust-audience-condition' "$OIDC_COMPONENT" \
  '\|"token.actions.githubusercontent.com:aud"|d' "$NOT_FOUND"
assert_mutation_detected 'oidc-trust-subject-condition' "$OIDC_COMPONENT" \
  '\|"token.actions.githubusercontent.com:sub"|d' "$NOT_FOUND"
assert_mutation_detected 'oidc-trust-subject-condition' "$OIDC_COMPONENT" \
  's|values   = local.oidc_subjects|values   = ["repo:honua-io/other-repo:*"]|' "$NOT_FOUND"
assert_mutation_detected 'oidc-trust-audience-condition' "$OIDC_COMPONENT" \
  '/^data "aws_iam_policy_document" "trust"/,/^}/s|test     = "StringEquals"|test     = "StringLike"|' "$NOT_FOUND"
# The subject must stay an exact match: a StringLike subject would let a
# wildcard (repo:<owner>/<repo>:*) admit every branch, PR and environment.
assert_mutation_detected 'oidc-trust-subject-condition' "$OIDC_COMPONENT" \
  '/^data "aws_iam_policy_document" "trust"/,/^}/{/test     = "StringEquals"/{N;s|test     = "StringEquals"\(\n[[:space:]]*variable = "token.actions.githubusercontent.com:sub"\)|test     = "StringLike"\1|}}' "$NOT_FOUND"
assert_mutation_detected 'oidc-trust-subject-wiring' "$OIDC_COMPONENT" \
  's|? var.github_oidc_subjects :|? ["repo:honua-io/other-repo:*"] :|' "$NOT_FOUND"
assert_mutation_detected 'oidc-trust-subject-wiring' 'examples/aws-cert/main.tf' \
  's|github_oidc_subjects = var.github_oidc_subjects|github_oidc_subjects = ["repo:honua-io/other-repo:*"]|' "$NOT_FOUND"
assert_mutation_detected 'aws-cert-oidc-subject-scope' 'examples/aws-cert/variables.tf' \
  's|"repo:honua-io/honua-server:environment:cert"|"repo:honua-io/honua-server:*"|' "$NOT_FOUND"

# Bootstrap inventory: an unlisted resource, statement or output fails.
assert_mutation_detected 'lambda-cert-readme-inventory' "$CERT_README" \
  '/aws_lambda_function_url\.cert_alias`/d' "$NOT_FOUND"
assert_mutation_detected 'lambda-cert-readme-inventory' "$CERT_README" \
  '/CertificationVpcDescribe/d' "$NOT_FOUND"
for runtime_statement in ProtectKeyRing ProtectSavedConnections TranscriptGetPublicKey TranscriptSign; do
  assert_mutation_detected 'lambda-cert-readme-inventory' "$CERT_README" \
    "/${runtime_statement}/d" "$NOT_FOUND"
done
assert_mutation_detected 'lambda-cert-readme-inventory' "$CERT_README" \
  '/REALAWS_CERT_LAMBDA_ALIAS/d' "$NOT_FOUND"

echo "[INFO] terraform-policy-gate Lambda certification guard tests passed"
echo "[INFO] terraform-policy-gate governed-execution guard tests passed"
echo "[INFO] terraform-policy-gate strict/non-strict regression tests passed"
echo "[INFO] terraform-policy-gate custom security-guard negative tests passed"

# Explicit deny-all is a safety boundary, not an overprivileged grant. The same
# wildcard in an Allow (scalar or array) must still fail in JSON/templates.
json_fixture="$TMP_DIR/json-actions"
mkdir -p "$json_fixture"
checker="$SCRIPT_DIR/check-json-iam-actions.py"
printf '%s\n' '{"Statement":[{"Effect":"Deny","Action":"*","Resource":"*"},{"Effect":"Allow","Action":"ec2:CreateTags","Condition":{"StringLike":{"ec2:CreateAction":"*"}}}]}' > "$json_fixture/policy.json.tftpl"
python3 "$checker" "$json_fixture"
for action in '"*"' '["*"]'; do
  printf '{"Statement":[{"Effect":"Allow","Action":%s,"Resource":"*"}]}\n' "$action" > "$json_fixture/policy.json.tftpl"
  if python3 "$checker" "$json_fixture" >/dev/null 2>&1; then
    echo '[ERROR] wildcard JSON Allow was accepted' >&2
    exit 1
  fi
done
echo '[PASS] JSON IAM denies and condition keys preserve wildcard-grant rejection'
