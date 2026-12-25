#!/bin/bash
# Run as root on the build host: restarts the idle trunk full-run runners, or only those numbered in
# the arguments. A runner that holds a job is left alone and makes the exit status 1.
set -euo pipefail
config=/etc/honua-gate-runner.json
if [[ -e /run/honua-quiet-window.hold || -e /run/honua-gate-runner-draining ]]; then
  echo "The host is draining its runners; run this again afterwards." >&2
  exit 1
fi
mapfile -t pool < <(jq -r '.runners | to_entries[] | select(.value.pool == "trunk-full") | .key + 1' "$config")
(( ${#pool[@]} > 0 )) || { echo "This host has no trunk full-run runner." >&2; exit 1; }
selected=("${@:-${pool[@]}}")
for index in "${selected[@]}"; do
  [[ " ${pool[*]} " == *" ${index} "* ]] || { echo "Runner ${index} is not a trunk full-run runner." >&2; exit 2; }
done

busy() { pgrep -u "gate-runner-$1" -x Runner.Worker > /dev/null; }
# GitHub refuses to remove a runner that holds a job, so a removed one can no longer receive any.
deregistered() { /usr/local/sbin/honua-gate-runner-registration remove "$1" > /dev/null 2>&1; }

restarted=() skipped=()
for index in "${selected[@]}"; do
  if ! busy "$index" && deregistered "$index"; then
    systemctl restart --no-block "honua-gate-runner@${index}.service"
    restarted+=("honua-gate-runner@${index}.service")
  else
    skipped+=("$index")
  fi
done
# Joins the queued restarts and waits until the runners are up.
(( ${#restarted[@]} == 0 )) || systemctl start "${restarted[@]}"
echo "restarted=${#restarted[@]} skipped=${skipped[*]:-none}"
(( ${#skipped[@]} == 0 ))
