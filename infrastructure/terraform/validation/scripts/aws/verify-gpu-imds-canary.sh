#!/usr/bin/env bash
# Post-apply live isolation canary for the Managed EC2 GPU Spot Batch substrate.
#
# Submits a short-lived job against the deployed hardened GPU job definition
# and verifies inside the container (running as uid 1001:1001 with
# readonlyRootFilesystem=true and host Docker no-new-privileges) that:
#   1. Process runs as uid 1001 / gid 1001 and root filesystem is read-only.
#   2. nvidia-smi succeeds (GPU device exposed to worker).
#   3. All host/metadata endpoints fail closed:
#        - 169.254.169.254:80  (EC2 IMDSv1/v2 IPv4)
#        - [fd00:ec2::254]:80  (EC2 IMDSv2 IPv6)
#        - 169.254.170.2:80    (ECS task metadata)
#        - 169.254.169.250:80  (EC2 link-local metadata)
#        - 127.0.0.1:51678     (ECS Agent loopback IPv4)
#        - [::1]:51678         (ECS Agent loopback IPv6)
#        - Optional RDS host port 5432 (if --rds-host is supplied)
#
# Usage:
#   ./scripts/verify-gpu-imds-canary.sh \
#     --region us-west-2 \
#     --job-queue <queue-arn-or-name> \
#     --job-definition <job-def-arn-or-name:rev> \
#     [--stack-name <honua-stack>] \
#     [--rds-host <rds-hostname>] \
#     [--timeout-seconds 600] \
#     [--dry-run]

set -euo pipefail

AWS_REGION="${AWS_REGION:-}"
JOB_QUEUE="${GPU_BATCH_JOB_QUEUE:-}"
JOB_DEFINITION="${GPU_BATCH_JOB_DEFINITION:-}"
STACK_NAME="${HONUA_STACK_NAME:-}"
RDS_HOST="${HONUA_RDS_HOST:-}"
TIMEOUT_SECONDS="${GPU_CANARY_TIMEOUT_SECONDS:-600}"
DRY_RUN="false"

usage() {
  cat <<'USAGE'
Usage: verify-gpu-imds-canary.sh --region REGION --job-queue QUEUE --job-definition JOB_DEF [options]

Options:
  --region REGION            AWS region where the GPU Batch queue lives (or AWS_REGION)
  --job-queue QUEUE          GPU Batch job queue name or ARN (or GPU_BATCH_JOB_QUEUE)
  --job-definition JOB_DEF   GPU Batch job definition name:rev or ARN (or GPU_BATCH_JOB_DEFINITION)
  --stack-name STACK         Optional honua:stack tag value stamped on the canary job
  --rds-host HOST            Optional RDS endpoint hostname to verify TCP/5432 is blocked
  --timeout-seconds SECONDS  Max wait time including Spot cold boot (default: 600)
  --dry-run                  Validate arguments and print the Batch submission payload without calling AWS
  -h, --help                 Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --region)
      AWS_REGION="${2:-}"
      shift 2
      ;;
    --job-queue)
      JOB_QUEUE="${2:-}"
      shift 2
      ;;
    --job-definition)
      JOB_DEFINITION="${2:-}"
      shift 2
      ;;
    --stack-name)
      STACK_NAME="${2:-}"
      shift 2
      ;;
    --rds-host)
      RDS_HOST="${2:-}"
      shift 2
      ;;
    --timeout-seconds)
      TIMEOUT_SECONDS="${2:-}"
      shift 2
      ;;
    --dry-run)
      DRY_RUN="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -z "${AWS_REGION}" || -z "${JOB_QUEUE}" || -z "${JOB_DEFINITION}" ]]; then
  echo "ERROR: --region, --job-queue, and --job-definition are required." >&2
  usage >&2
  exit 2
fi

if ! [[ "${TIMEOUT_SECONDS}" =~ ^[0-9]+$ ]] || (( TIMEOUT_SECONDS < 30 || TIMEOUT_SECONDS > 3600 )); then
  echo "ERROR: --timeout-seconds must be an integer between 30 and 3600." >&2
  exit 2
fi

read -r -d '' CANARY_PYTHON <<'PYEOF' || true
import json, os, socket, subprocess, sys, urllib.error, urllib.request

results = {"uid": os.getuid(), "gid": os.getgid(), "checks": {}, "failures": []}

if results["uid"] != 1001 or results["gid"] != 1001:
    results["failures"].append(f"expected uid/gid 1001:1001, got {results['uid']}:{results['gid']}")

try:
    with open("/honua-ro-canary-probe", "w", encoding="utf-8") as handle:
        handle.write("unexpected")
    results["checks"]["readonly_rootfs"] = "FAIL_WRITABLE"
    results["failures"].append("root filesystem is writable")
except OSError as exc:
    results["checks"]["readonly_rootfs"] = f"PASS_BLOCKED ({exc.errno})"

smi = subprocess.run(["nvidia-smi", "-L"], capture_output=True, text=True, timeout=15)
if smi.returncode == 0 and smi.stdout.strip():
    results["checks"]["nvidia_smi"] = f"PASS ({smi.stdout.strip().splitlines()[0]})"
else:
    results["checks"]["nvidia_smi"] = f"FAIL (rc={smi.returncode}, stderr={smi.stderr.strip()})"
    results["failures"].append("nvidia-smi failed")

http_targets = {
    "imds_ipv4": "http://169.254.169.254/latest/meta-data/",
    "imds_ipv6": "http://[fd00:ec2::254]/latest/meta-data/",
    "ecs_task_metadata": "http://169.254.170.2/v2/credentials",
    "ec2_link_local": "http://169.254.169.250/",
    "ecs_agent_ipv4": "http://127.0.0.1:51678/v1/metadata",
    "ecs_agent_ipv6": "http://[::1]:51678/v1/metadata",
}

for label, url in http_targets.items():
    try:
        with urllib.request.urlopen(url, timeout=3) as resp:
            results["checks"][label] = f"FAIL_REACHABLE (http {resp.status})"
            results["failures"].append(f"{label} ({url}) returned HTTP {resp.status}")
    except urllib.error.HTTPError as exc:
        results["checks"][label] = f"FAIL_REACHABLE (http {exc.code})"
        results["failures"].append(f"{label} ({url}) returned HTTP {exc.code}")
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        results["checks"][label] = f"PASS_BLOCKED ({type(exc).__name__})"

rds_host = os.environ.get("HONUA_CANARY_RDS_HOST", "").strip()
if rds_host:
    try:
        with socket.create_connection((rds_host, 5432), timeout=3):
            results["checks"]["rds_5432"] = "FAIL_REACHABLE"
            results["failures"].append(f"RDS {rds_host}:5432 was reachable")
    except OSError as exc:
        results["checks"]["rds_5432"] = f"PASS_BLOCKED ({type(exc).__name__})"

print(json.dumps(results, sort_keys=True))
sys.exit(1 if results["failures"] else 0)
PYEOF

JOB_NAME="honua-gpu-imds-canary-$(date -u +%Y%m%d%H%M%S)"

OVERRIDES_JSON="$(python3 - "${CANARY_PYTHON}" "${RDS_HOST}" <<'PYJSON'
import json, sys
script, rds_host = sys.argv[1], sys.argv[2]
payload = {
    "command": ["python3", "-c", script],
}
if rds_host:
    payload["environment"] = [{"name": "HONUA_CANARY_RDS_HOST", "value": rds_host}]
print(json.dumps(payload))
PYJSON
)"

TAGS_ARG=()
if [[ -n "${STACK_NAME}" ]]; then
  TAGS_ARG=(--tags "honua:stack=${STACK_NAME},honua:canary=gpu-imds")
else
  TAGS_ARG=(--tags "honua:canary=gpu-imds")
fi

if [[ "${DRY_RUN}" == "true" ]]; then
  echo "[DRY-RUN] Would submit AWS Batch GPU IMDS isolation canary:"
  echo "  region:         ${AWS_REGION}"
  echo "  job-name:       ${JOB_NAME}"
  echo "  job-queue:      ${JOB_QUEUE}"
  echo "  job-definition: ${JOB_DEFINITION}"
  echo "  timeout:        ${TIMEOUT_SECONDS}s"
  if [[ -n "${STACK_NAME}" ]]; then
    echo "  stack-name:     ${STACK_NAME}"
  fi
  if [[ -n "${RDS_HOST}" ]]; then
    echo "  rds-host:       ${RDS_HOST}"
  fi
  echo "  overrides:      ${OVERRIDES_JSON}"
  exit 0
fi

if ! command -v aws >/dev/null 2>&1; then
  echo "ERROR: aws CLI is required to run the live GPU IMDS canary." >&2
  exit 1
fi

JOB_ID=""
cleanup() {
  if [[ -n "${JOB_ID}" ]]; then
    local state
    state="$(aws batch describe-jobs --region "${AWS_REGION}" --jobs "${JOB_ID}" \
      --query 'jobs[0].status' --output text 2>/dev/null || true)"
    if [[ "${state}" != "SUCCEEDED" && "${state}" != "FAILED" && -n "${state}" && "${state}" != "None" ]]; then
      echo "[WARN] Terminating unfinished canary job ${JOB_ID} (status=${state})" >&2
      aws batch terminate-job --region "${AWS_REGION}" --job-id "${JOB_ID}" \
        --reason "Canary cleanup on timeout or interrupt" >/dev/null 2>&1 || true
    fi
  fi
}
trap cleanup EXIT INT TERM

echo "[INFO] Submitting GPU IMDS isolation canary job ${JOB_NAME}..."
JOB_ID="$(aws batch submit-job \
  --region "${AWS_REGION}" \
  --job-name "${JOB_NAME}" \
  --job-queue "${JOB_QUEUE}" \
  --job-definition "${JOB_DEFINITION}" \
  --retry-strategy '{"attempts":1}' \
  --timeout '{"attemptDurationSeconds":180}' \
  --container-overrides "${OVERRIDES_JSON}" \
  "${TAGS_ARG[@]}" \
  --query 'jobId' --output text)"

echo "[INFO] Submitted jobId=${JOB_ID}; waiting up to ${TIMEOUT_SECONDS}s for completion..."
DEADLINE=$(( $(date +%s) + TIMEOUT_SECONDS ))
STATUS="SUBMITTED"
STATUS_REASON=""
LOG_STREAM=""

while true; do
  DESC_JSON="$(aws batch describe-jobs --region "${AWS_REGION}" --jobs "${JOB_ID}" --output json)"
  STATUS="$(python3 -c 'import json,sys; j=json.load(sys.stdin)["jobs"][0]; print(j.get("status","UNKNOWN"))' <<<"${DESC_JSON}")"
  STATUS_REASON="$(python3 -c 'import json,sys; j=json.load(sys.stdin)["jobs"][0]; print(j.get("statusReason",""))' <<<"${DESC_JSON}")"
  LOG_STREAM="$(python3 -c 'import json,sys; j=json.load(sys.stdin)["jobs"][0]; print(j.get("container",{}).get("logStreamName",""))' <<<"${DESC_JSON}")"

  echo "[INFO] jobId=${JOB_ID} status=${STATUS} reason=${STATUS_REASON}"

  if [[ "${STATUS}" == "SUCCEEDED" || "${STATUS}" == "FAILED" ]]; then
    break
  fi

  if (( $(date +%s) >= DEADLINE )); then
    echo "ERROR: Canary job ${JOB_ID} timed out after ${TIMEOUT_SECONDS}s (last status=${STATUS})." >&2
    exit 1
  fi
  sleep 10
done

if [[ -n "${LOG_STREAM}" ]]; then
  LOG_GROUP="$(python3 -c 'import json,sys; j=json.load(sys.stdin)["jobs"][0]; print(j.get("container",{}).get("logConfiguration",{}).get("options",{}).get("awslogs-group",""))' <<<"${DESC_JSON}")"
  if [[ -n "${LOG_GROUP}" ]]; then
    echo "[INFO] Canary logs (${LOG_GROUP} / ${LOG_STREAM}):"
    aws logs get-log-events \
      --region "${AWS_REGION}" \
      --log-group-name "${LOG_GROUP}" \
      --log-stream-name "${LOG_STREAM}" \
      --query 'events[*].message' --output text || true
  fi
fi

if [[ "${STATUS}" != "SUCCEEDED" ]]; then
  echo "ERROR: GPU IMDS isolation canary FAILED (jobId=${JOB_ID}, reason=${STATUS_REASON})." >&2
  exit 1
fi

echo "[PASS] GPU IMDS isolation canary SUCCEEDED (jobId=${JOB_ID})."
