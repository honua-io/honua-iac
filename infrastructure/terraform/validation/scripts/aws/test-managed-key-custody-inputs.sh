#!/usr/bin/env bash
# Hermetic runner contract: no AWS calls, applies, Docker daemon or secret values.
set -euo pipefail
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export HONUA_AWS_KEY_RING_KMS_KEY_ARN=arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000001
export HONUA_AWS_CONNECTION_KMS_KEY_ARN=arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002
source "$TEST_DIR/run-aws-terraform-integration.sh"
REGION=us-east-1
ECS_IMAGE="ghcr.io/honua-io/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SERVERLESS_IMAGE="123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
unset TF_VAR_redis_enabled
if rejected="$(unset AWS_ACCESS_KEY_ID; TF_VAR_redis_enabled=true main --stack serverless --serverless-image "$SERVERLESS_IMAGE" 2>&1)"; then
  echo "The runner accepted explicitly requested Redis" >&2; exit 1
fi
[[ "$rejected" == *"Redis is retired"* ]] || { echo "$rejected" >&2; exit 1; }
(
  apply_aot_mode() {
    [[ ! -v TF_VAR_redis_enabled ]]
    exit 0
  }
  export TF_VAR_redis_enabled=false
  main --stack serverless --serverless-image "$SERVERLESS_IMAGE"
)
for STACK in ecs serverless both; do
  validate_requested_images
  for name in HONUA_AWS_KEY_RING_KMS_KEY_ARN HONUA_AWS_CONNECTION_KMS_KEY_ARN; do
    if (unset "$name"; validate_requested_images) >/dev/null 2>&1; then
      echo "$STACK accepted missing $name" >&2; exit 1
    fi
  done
done
for invalid in "$HONUA_AWS_KEY_RING_KMS_KEY_ARN" "arn:aws:kms:us-east-1:123456789012:alias/connection" \
  "${HONUA_AWS_CONNECTION_KMS_KEY_ARN/us-east-1/us-west-2}" "${HONUA_AWS_CONNECTION_KMS_KEY_ARN/123456789012/111111111111}"; do
  if (HONUA_AWS_CONNECTION_KMS_KEY_ARN="$invalid"; validate_requested_images) >/dev/null 2>&1; then
    echo "Runner accepted an invalid custody pair" >&2; exit 1
  fi
done
STACK=data
(unset HONUA_AWS_KEY_RING_KMS_KEY_ARN HONUA_AWS_CONNECTION_KMS_KEY_ARN; validate_requested_images)
HONUA_ADMIN_PASSWORD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
HONUA_DB_PASSWORD=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
HTTP_INGRESS_CIDR=127.0.0.1/32
ECS_NAME_PREFIX=managed-key-test
SERVERLESS_NAME_PREFIX=managed-key-test
ensure_existing_vpc_private_egress() { :; }
check_custody() {
  jq -e --arg ring "$HONUA_AWS_KEY_RING_KMS_KEY_ARN" --arg connection "$HONUA_AWS_CONNECTION_KMS_KEY_ARN" \
    '. == {key_ring_key_arn:$ring,connection_key_arn:$connection}' <<< "$TF_VAR_managed_key_custody" >/dev/null
}
set_serverless_tf_vars
[[ ! -v TF_VAR_redis_enabled ]]
check_custody
set_ecs_tf_vars
terraform() { [[ ! -v TF_VAR_redis_enabled ]] && check_custody; }
TEMP_TF_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEMP_TF_ROOT"' EXIT
mkdir -p "$TEMP_TF_ROOT/terraform"
run_tf version
docker() {
  [[ " $* " != *" -e TF_VAR_redis_enabled "* ]] || return 1
  while (( $# > 1 )); do
    if [[ "$1" == -e && "$2" == TF_VAR_managed_key_custody ]]; then check_custody; return; fi
    shift
  done
  return 1
}
USE_DOCKER_TF=true
run_tf version
set_data_tf_vars
[[ ! -v TF_VAR_managed_key_custody && ! -v TF_VAR_redis_enabled ]]
echo "PASS: app stacks require distinct retained KMS keys, host and Docker forward both, data needs neither."
