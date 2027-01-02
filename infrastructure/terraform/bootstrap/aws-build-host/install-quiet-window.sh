# Drains and restarts the runners by hand, for maintenance and benchmarks. Pools other than the
# build host's own are left alone. Installed after the runner services; rerunning converges.
cat > /usr/local/sbin/honua-quiet-window <<'QUIET'
#!/bin/bash
# honua-quiet-window drain|resume [runner...]. drain: no runner restarts after its job; an idle runner is
# deregistered first (GitHub refuses a runner holding a job) and only then stopped, so no job is
# killed; a busy one is waited for up to two hours. resume: start all that start at boot, or only those named.
set -uo pipefail
config=/etc/honua-gate-runner.json
status=/run/honua-quiet-window
hold=/run/honua-quiet-window.hold
wait_seconds="${HONUA_QUIET_WAIT_SECONDS:-7200}" poll="${HONUA_QUIET_POLL_SECONDS:-10}"
indices=($(jq -r '.runners | to_entries[] | select(.value.pool | IN("gate", "heavy", "trunk-full", "short")) | .key + 1' "$config"))
busy() { pgrep -u "gate-runner-$1" -x Runner.Worker > /dev/null; }
deregistered() { /usr/local/sbin/honua-gate-runner-registration remove "$1" > /dev/null 2>&1; }
report() {
  local stopped=0 index
  for index in "${indices[@]}"; do
    systemctl is-active --quiet "honua-gate-runner@${index}.service" || stopped=$((stopped + 1))
  done
  printf '%s drained=%d/%d load=%s at=%s\n' "$1" "$stopped" "${#indices[@]}" \
    "$(cut -d' ' -f1 /proc/loadavg)" "$(date -u +%FT%TZ)" > "$status.tmp" && mv -f "$status.tmp" "$status"
}
case "${1:-}" in
  drain)
    closes=$(($(date +%s) + wait_seconds))
    touch "$hold"
    pending=("${indices[@]}")
    while :; do
      # Resume ends the drain; it must not stop restarted runners.
      [[ -e "$hold" ]] || break
      left=()
      for index in "${pending[@]}"; do
        if ! busy "$index" && deregistered "$index"; then
          systemctl stop "honua-gate-runner@${index}.service"
        else
          left+=("$index")
        fi
      done
      pending=("${left[@]}")
      report "open until=$closes busy=${#pending[@]}"
      (( ${#pending[@]} > 0 && SECONDS < wait_seconds )) || break
      sleep "$poll"
    done
    # A runner still busy at the deadline keeps its job; the hold stops it restarting afterwards.
    exit 0 ;;
  resume)
    for index in "${@:2}"; do [[ " ${indices[*]} " == *" $index "* ]] || { echo "no runner $index" >&2; exit 2; }; done
    disabled=" "
    if (( $# > 1 )); then indices=("${@:2}"); else disabled=" $(jq -r '.disabled_runners // [] | join(" ")' "$config") "; fi
    rm -f "$hold"
    for index in "${indices[@]}"; do
      [[ "$disabled" == *" $index "* ]] || systemctl start --no-block "honua-gate-runner@${index}.service"
    done
    report closed
    exit 0 ;;
  *) echo "usage: honua-quiet-window drain | resume [runner...]" >&2; exit 2 ;;
esac
QUIET
chmod 0700 /usr/local/sbin/honua-quiet-window

mkdir -p /etc/systemd/system/honua-gate-runner@.service.d
cat > /etc/systemd/system/honua-gate-runner@.service.d/quiet-window.conf <<'DROPIN'
[Unit]
ConditionPathExists=!/run/honua-quiet-window.hold
DROPIN

# Unattended upgrades run at a quiet hour, not at Ubuntu's 06:00-07:00 UTC.
install -d /etc/systemd/system/apt-daily-upgrade.timer.d
cat > /etc/systemd/system/apt-daily-upgrade.timer.d/quiet-window.conf <<'DROPIN'
[Timer]
OnCalendar=
OnCalendar=*-*-* 13:05:00 UTC
RandomizedDelaySec=0
DROPIN
# Earlier versions drained the runners every day.
systemctl disable --now honua-quiet-window-{drain,resume}.timer honua-quiet-window-boot.service 2>/dev/null || true
rm -f /etc/systemd/system/honua-quiet-window-*
# A hold stays until "resume": the runners' start jobs may still be queued, and systemd checks the hold only when it runs them.
systemctl daemon-reload
systemctl restart apt-daily-upgrade.timer
