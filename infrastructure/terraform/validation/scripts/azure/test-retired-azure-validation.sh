#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../../.." && pwd)"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
mkdir -p "$work_dir/bin" "$work_dir/home"

cat > "$work_dir/bin/cloud-command" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${0##*/}" >> "$COMMAND_TRACE"
exit 97
STUB
chmod +x "$work_dir/bin/cloud-command"
for command in az terraform docker curl kubectl helm kubelogin psql gh; do
  ln -s cloud-command "$work_dir/bin/$command"
done

invoke() {
  env -i PATH="$work_dir/bin:$PATH" HOME="$work_dir/home" TMPDIR="$work_dir" \
    COMMAND_TRACE="$work_dir/calls" \
    ARM_CLIENT_ID=fake-client ARM_CLIENT_SECRET=fake-secret ARM_TENANT_ID=fake-tenant \
    ARM_SUBSCRIPTION_ID=fake-subscription HONUA_ADMIN_PASSWORD='Test-only-admin1!RegressionFixture' \
    HONUA_DB_PASSWORD='Test-only-db1!' HONUA_AZURE_DATA_CACHE_FILE="$work_dir/missing-cache" \
    HONUA_ACA_IMAGE=fake.example/honua-server:test HONUA_FUNCTIONS_IMAGE=fake.example/honua-server:test-functions-aot \
    HONUA_K8S_IMAGE=fake.example/honua-server:test HONUA_AZURE_DB_FIREWALL_START_IP=192.0.2.1 \
    HONUA_AZURE_DB_FIREWALL_END_IP=192.0.2.1 HONUA_AZURE_LOGIN_MAX_ATTEMPTS=1 \
    "$@"
}

run_case() {
  local expected_status="$1" script="$2" output status=0
  shift 2
  : > "$work_dir/calls"
  output="$(invoke "$script" "$@" 2>&1)" || status=$?
  if [[ -s "$work_dir/calls" ]]; then
    printf 'FAIL: %s %s invoked prohibited commands\n' "$script" "$*" >&2
    cat "$work_dir/calls" >&2
    return 1
  fi
  if [[ "$status" -ne "$expected_status" ||
    "$output" != *'workload validation is archived'* ||
    "$output" != *'docs/devops/terraform-validation.md'* ||
    "$output" != *'https://github.com/honua-io/honua-terraform/tree/0bf1c290ff9854cb5dc6487e930e4c8a84d4eb88'* ]]; then
    printf 'FAIL: %s %s exited %s (expected %s)\n%s\n' "$script" "$*" "$status" "$expected_status" "$output" >&2
    return 1
  fi
  if [[ "$expected_status" -eq 0 && "$output" != *'Usage:'* ]]; then
    printf 'FAIL: %s %s omitted usage\n%s\n' "$script" "$*" "$output" >&2
    return 1
  fi
}

for entrypoint_dir in "$SCRIPT_DIR" "$REPO_ROOT/scripts"; do
  azure_runner="$entrypoint_dir/run-azure-terraform-integration.sh"
  aks_runner="$entrypoint_dir/run-aks-terraform-integration.sh"

  run_case 1 "$azure_runner"
  for stack in aca functions both; do
    run_case 1 "$azure_runner" --stack "$stack" --skip-quota-preflight --no-destroy
  done
  run_case 1 "$aks_runner"
  run_case 1 "$aks_runner" --aot --skip-quota-preflight --no-destroy

  for help_option in --help -h; do
    run_case 0 "$azure_runner" "$help_option"
    run_case 0 "$aks_runner" "$help_option"
  done
done

echo "Passed 20 retired Azure workload entrypoint cases"
