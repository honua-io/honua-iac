#!/bin/bash
# Run as root on the build host: restarts the idle trunk full-run runners that this host starts by itself, or
# only those numbered in the arguments, which may name one the configuration leaves down. A runner that holds a job is left alone. Exits 1 if any was left alone or did not start.
set -euo pipefail
config=/etc/honua-gate-runner.json
if [[ -e /run/honua-quiet-window.hold || -e /run/honua-gate-runner-draining ]]; then
  echo "The host is draining its runners; run this again afterwards." >&2
  exit 1
fi
mapfile -t pool < <(jq -r '.runners | to_entries[] | select(.value.pool == "trunk-full") | .key + 1' "$config")
(( ${#pool[@]} > 0 )) || { echo "This host has no trunk full-run runner." >&2; exit 1; }
mapfile -t started < <(jq -r '.disabled_runners as $down | .runners | to_entries[] | (.key + 1) as $index |
  select(.value.pool == "trunk-full" and ($down // [] | index($index) | not)) | $index' "$config")
selected=("$@")
(( $# > 0 )) || selected=("${started[@]}")
for index in "${selected[@]}"; do
  [[ " ${pool[*]} " == *" ${index} "* ]] || { echo "Runner ${index} is not a trunk full-run runner." >&2; exit 2; }
done

busy() { pgrep -u "gate-runner-$1" -x Runner.Worker > /dev/null; }
# GitHub refuses to remove a runner that holds a job, so a removed one has none.
deregistered() { /usr/local/sbin/honua-gate-runner-registration remove "$1" > /dev/null 2>&1; }

queued=() restarted=() skipped=() failed=()
for index in "${selected[@]}"; do
  if ! busy "$index" && deregistered "$index"; then
    if systemctl restart --no-block "honua-gate-runner@${index}.service"; then queued+=("$index"); else failed+=("$index"); fi
  else
    skipped+=("$index")
  fi
done
for index in "${queued[@]}"; do
  # Joins the queued restart and waits until the runner is up.
  if systemctl start "honua-gate-runner@${index}.service"; then restarted+=("$index"); else failed+=("$index"); fi
done
echo "restarted=${restarted[*]:-none} skipped=${skipped[*]:-none} failed=${failed[*]:-none}"
(( ${#skipped[@]} + ${#failed[@]} == 0 ))
