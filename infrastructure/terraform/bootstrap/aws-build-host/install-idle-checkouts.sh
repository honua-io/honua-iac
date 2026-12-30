# remote-run keeps one checkout per lane worktree and batch slot, 17 to 42 GiB each once built. This removes idle ones.
# remote-run creates a removed checkout again on its next run.
cat > /usr/local/sbin/honua-idle-checkouts <<'SCRIPT'
#!/bin/bash
# Remove idle remote-run checkouts. With --dry-run, list them and change nothing.
set -euo pipefail
checkouts=/home/ubuntu/wt repositories=/home/ubuntu/repos processes=/proc
[[ $# == 0 || "$*" == --dry-run ]] || { echo "usage: honua-idle-checkouts [--dry-run]" >&2; exit 2; }
# A batch slot serves one trunk base and is idle for good once trunk has moved on.
idle_limit() { case "$1" in *_batch-queue_checkouts_*) echo 6 ;; *) echo 24 ;; esac; }
# The Git directory of a checkout that remote-run made; fails for any other directory.
git_directory() {
  local directory
  [[ -f "$1/.git" && ! -L "$1" ]] || return 1
  directory="$(sed -n 's/^gitdir: //p' "$1/.git")"
  [[ "$directory" =~ ^"$repositories"/[^/]+\.git/worktrees/[^/]+$ && -d "$directory" ]] && echo "$directory"
}
# Every remote-run writes HEAD, also when the commit is the same.
idle_hours() {
  local newest
  newest="$(stat -c %Y "$1" "$2/HEAD" "$2/index" "$1"/.honua-active.* 2>/dev/null | sort -rn | head -1)" || true
  echo $(( ($(date +%s) - newest) / 3600 ))
}
# remote-run treats a marker as abandoned after 12 hours, because a killed run leaves it behind.
in_use() {
  [[ -n "$(find "$1" -maxdepth 1 -name '.honua-active.*' -mmin -720)" ]] && return
  { readlink "$processes"/[0-9]*/cwd || true; cat "$processes"/[0-9]*/mountinfo | cut -d ' ' -f 4,5 | tr ' ' '\n' || true; } 2>/dev/null |
    grep -E "^$1(/|\$)" > /dev/null
}
removable() { (( $(idle_hours "$1" "$2") >= $(idle_limit "$1") )) && ! in_use "$1"; }

# A run marks its checkout under this lock, so none can start between the last check and the move.
exec {marker_lock}> "$checkouts/.markers.lock"
removed=0 failed=0
for checkout in "$checkouts"/*/; do
  checkout="${checkout%/}"
  directory="$(git_directory "$checkout")" || continue
  removable "$checkout" "$directory" || continue
  echo "$checkout: idle for $(idle_hours "$checkout" "$directory") hours"
  if [[ $# == 1 ]]; then removed=$((removed + 1)); continue; fi
  aside="$(mktemp -d "$checkouts/.idle-XXXXXX")"
  flock "$marker_lock"
  if removable "$checkout" "$directory"; then
    mv -T "$checkout" "$aside/checkout"
    # Git refuses to create a checkout again while the old one is still registered.
    rm -rf "$directory"
    removed=$((removed + 1))
  fi
  flock -u "$marker_lock"
done
if [[ $# == 0 ]]; then
  # Also what an interrupted run left behind.
  for aside in "$checkouts"/.idle-*/; do
    [[ ! -d "$aside" ]] || rm -rf "$aside" || failed=$((failed + 1))
  done
fi
[[ $# == 1 ]] && result="Would remove" || result="Removed"
echo "$result $removed checkouts; $failed only partly. Free: $(df -BG --output=avail "$checkouts" | tail -1 | tr -d ' ')"
(( failed == 0 ))
SCRIPT
chmod 0755 /usr/local/sbin/honua-idle-checkouts
install -d -o ubuntu -g ubuntu /home/ubuntu/wt /home/ubuntu/repos

cat > /etc/systemd/system/honua-idle-checkouts.service <<'SERVICE'
[Unit]
Description=Remove checkouts that lanes no longer use

[Service]
Type=oneshot
User=ubuntu
ExecStart=/usr/local/sbin/honua-idle-checkouts
Nice=19
TimeoutStartSec=1h
AmbientCapabilities=CAP_SYS_PTRACE
CapabilityBoundingSet=CAP_SYS_PTRACE
NoNewPrivileges=yes
ProtectSystem=strict
ReadWritePaths=/home/ubuntu/wt /home/ubuntu/repos
SERVICE

# Without Persistent=, enabling the timer starts no run.
cat > /etc/systemd/system/honua-idle-checkouts.timer <<'SERVICE'
[Unit]
Description=Remove checkouts that lanes no longer use, every three hours

[Timer]
OnCalendar=*-*-* 01/3:20:00 UTC

[Install]
WantedBy=timers.target
SERVICE

systemctl daemon-reload
systemctl enable --now honua-idle-checkouts.timer
