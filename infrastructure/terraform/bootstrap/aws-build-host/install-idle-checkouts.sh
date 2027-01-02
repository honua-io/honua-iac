# remote-run keeps one checkout per lane worktree and batch slot, 17 to 42 GiB each once built. This removes idle ones.
# remote-run creates a removed checkout again on its next run.
cat > /usr/local/sbin/honua-idle-checkouts <<'SCRIPT'
#!/bin/bash
# Remove idle remote-run checkouts. With --dry-run, list them and change nothing.
set -euo pipefail
checkouts=/home/ubuntu/wt repositories=/home/ubuntu/repos processes=/proc
[[ $# == 0 || "$*" == --dry-run ]] || { echo "usage: honua-idle-checkouts [--dry-run]" >&2; exit 2; }
# In minutes. A batch slot serves one trunk base: used every few minutes while lanes work on that base, then never again.
idle_limit() { case "$1" in *_batch-queue_checkouts_*) echo 20 ;; *) echo 1440 ;; esac; }
# The Git directory of a checkout that remote-run made; fails for any other directory.
git_directory() {
  local directory
  [[ -f "$1/.git" && ! -L "$1" ]] || return 1
  directory="$(sed -n 's/^gitdir: //p' "$1/.git")"
  [[ "$directory" =~ ^"$repositories"/[^/]+\.git/worktrees/[^/]+$ && -d "$directory" ]] && echo "$directory"
}
# Every remote-run adds and removes its marker, which changes the time of the directory.
idle_minutes() {
  local newest
  newest="$(stat -c %Y "$1" "$2/HEAD" "$2/index" "$1"/.honua-active.* 2>/dev/null | sort -rn | head -1)" || true
  echo $(( ($(date +%s) - newest) / 60 ))
}
# remote-run treats a marker as abandoned after 12 hours, because a killed run leaves it behind.
in_use() {
  [[ -n "$(find "$1" -maxdepth 1 -name '.honua-active.*' -mmin -720)" ]] && return
  local used
  used="$(
    { find "$processes"/[0-9]*/{cwd,exe,fd} -maxdepth 1 -type l -printf '%l\n' || true
      cat "$processes"/[0-9]*/mountinfo | cut -d ' ' -f 4,5 | tr ' ' '\n' || true; } 2>&1)"
  # Processes that end meanwhile are normal. One that cannot be read might use the checkout.
  # Not a here-string: Bash writes a long one to a temporary file, and the service has no writable place for it.
  if [[ "$used" == *"Permission denied"* || $'\n'"$used" != *$'\n/'* ]]; then unreadable=1; return; fi
  # A fixed string: as a pattern, a name with a parenthesis would be an error, and so look unused.
  printf '%s\n' "$used" | sed 's|$|/|' | grep -F -- "$1/" > /dev/null
}
# Git refuses to create a checkout again while the old one is still registered.
unregister() {
  local directory
  directory="$(git_directory "$1")" || return 0
  [[ -e "$(cat "$directory/gitdir")" ]] || rm -rf "$directory"
}
delete() { rm -rf --one-file-system "$1" 2> /dev/null || { chmod -R u+rwX "$1" && rm -rf --one-file-system "$1"; } 2> /dev/null; }
removable() { (( $(idle_minutes "$1" "$2") >= $(idle_limit "$1") )) && ! in_use "$1"; }

# A run marks its checkout under this lock, so none can start between the last check and the move.
exec {marker_lock}> "$checkouts/.markers.lock"
removed=0 left=0 unreadable=0
for checkout in "$checkouts"/*/; do
  checkout="${checkout%/}"
  directory="$(git_directory "$checkout")" || continue
  removable "$checkout" "$directory" || continue
  echo "$checkout: idle for $(idle_minutes "$checkout" "$directory") minutes"
  if [[ $# == 1 ]]; then removed=$((removed + 1)); continue; fi
  aside="$(mktemp -d "$checkouts/.idle-XXXXXX")"
  flock "$marker_lock"
  if removable "$checkout" "$directory"; then
    mv -T "$checkout" "$aside/checkout"
    unregister "$aside/checkout"
    removed=$((removed + 1))
  fi
  flock -u "$marker_lock"
done
# Also what an interrupted run left behind, or an interrupted eviction of remote-run.
while IFS= read -r -d '' aside; do
  if [[ $# == 1 ]]; then echo "$aside: left by an interrupted run, to be deleted unless in use"; continue; fi
  flock "$marker_lock"
  unregister "$aside/checkout"
  unregister "$aside"
  flock -u "$marker_lock"
  # Directly before the deletion, because the lock can take a while.
  if in_use "$aside"; then left=$((left + 1)); echo "$aside: in use or mounted"; continue; fi
  delete "$aside" || { left=$((left + 1)); echo "$aside: not everything in it can be deleted"; }
done < <(find "$checkouts" -maxdepth 1 -type d \( -name '.idle-*' -o -name '.evict-*' -cmin +1440 \) -print0)
[[ $# == 1 ]] && result="Would remove" || result="Removed"
echo "$result $removed checkouts; $left could not be deleted completely. Free: $(df -BG --output=avail "$checkouts" | tail -1 | tr -d ' ')"
(( unreadable == 0 )) || { echo "Not every process could be read, so checkouts were kept." >&2; exit 1; }
SCRIPT
chmod 0755 /usr/local/sbin/honua-idle-checkouts
install -d -o ubuntu -g ubuntu /home/ubuntu/wt /home/ubuntu/repos

# A timer that somebody turned off stays off. A new host has none yet.
idle_checkouts_timer="$(systemctl is-enabled honua-idle-checkouts.timer 2> /dev/null || true)"

cat > /etc/systemd/system/honua-idle-checkouts.service <<'SERVICE'
[Unit]
Description=Remove checkouts that lanes no longer use

[Service]
Type=oneshot
User=ubuntu
ExecStart=/usr/local/sbin/honua-idle-checkouts
Nice=19
TimeoutStartSec=1h
AmbientCapabilities=CAP_SYS_PTRACE CAP_DAC_READ_SEARCH
CapabilityBoundingSet=CAP_SYS_PTRACE CAP_DAC_READ_SEARCH
NoNewPrivileges=yes
ProtectSystem=strict
ReadWritePaths=/home/ubuntu/wt /home/ubuntu/repos
SERVICE

# The same service, and so the same restrictions, for the dry run.
sed -e 's/^Description=.*/Description=List checkouts that lanes no longer use/' -e 's/^ExecStart=.*/& --dry-run/' \
  /etc/systemd/system/honua-idle-checkouts.service > /etc/systemd/system/honua-idle-checkouts-dry-run.service

# Without Persistent=, enabling the timer starts no run.
cat > /etc/systemd/system/honua-idle-checkouts.timer <<'SERVICE'
[Unit]
Description=Remove checkouts that lanes no longer use, every ten minutes

[Timer]
OnCalendar=*:0/10

[Install]
WantedBy=timers.target
SERVICE

systemctl daemon-reload
[[ "$idle_checkouts_timer" == disabled ]] || systemctl enable --now honua-idle-checkouts.timer
