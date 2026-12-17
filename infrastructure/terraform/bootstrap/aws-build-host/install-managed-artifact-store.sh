# Appended after install-nuget-fallback.sh: shared host-local managed test artifact store.
# Bounded by age retention and a hard disk ceiling for PR Gate build-host handoff.
g=honua-managed-artifacts
r=/var/lib/honua-managed-artifacts
if [[ "$(getent group "$g" | cut -d: -f3)" != 70101 ]]; then
  ! getent group "$g" > /dev/null || groupdel "$g"
  groupadd --system --gid 70101 "$g"
fi
for i in $(seq 1 "$(jq -r .runner_count /etc/honua-gate-runner.json)"); do usermod -aG "$g" "gate-runner-$i"; done
install -d -o root -g "$g" -m 2770 "$r" "$r/blobs" "$r/runs"
! command -v setfacl > /dev/null || setfacl -m "g:$g:rwx" -d -m "g:$g:rwx" "$r" "$r/blobs" "$r/runs"
f="$(mktemp /usr/local/sbin/.honua-managed-artifact-prune.XXXXXX)"
cat > "$f" <<'PRUNE'
#!/bin/bash
set -euo pipefail
r="${HONUA_MANAGED_ARTIFACT_LOCAL_STORE:-/var/lib/honua-managed-artifacts}" b="$r/blobs" u="$r/runs"
for d in "$r" "$b" "$u"; do [[ ! -L "$d" && -d "$d" ]] || { echo "symlink:$d" >&2; exit 1; }; done
read -r mg rh < <(jq -r '[.artifact_max_gib//20,.artifact_retention_hours//6]|@tsv' "${CFG:-/etc/honua-gate-runner.json}" 2>/dev/null || echo "20 6")
mb="${MAX_BYTES:-$(( mg << 30 ))}" ma="${MAX_AGE:-$(( rh * 3600 ))}" ta="${TMP_AGE:-1800}" now="$(date +%s)"
find -P "$u" "$b" -mindepth 1 -type l -delete 2>/dev/null || true
pe() { find -P "$u" -mindepth 1 -type d -empty -delete 2>/dev/null || true; }
declare -A refs=()
while IFS= read -r -d '' p; do
  a=$(( now - $(stat -c %Y "$p" 2>/dev/null || echo "$now") )) n="${p##*/}"
  [[ "$n" != *.tmp.* ]] || { (( a > ta )) && rm -f "$p"; continue; }
  (( a <= ma )) && [[ "$n" == *.manifest.json ]] || { rm -f "$p"; continue; }
  s="$(jq -er '.archive_sha256|strings|select(test("^[a-f0-9]{64}$"))' "$p" 2>/dev/null || true)"
  [[ -n "$s" ]] && refs["$s"]+="$p"$'\n' || rm -f "$p"
done < <(find -P "$u" -mindepth 1 -type f -print0)
pe
tot=0 cs=()
while IFS= read -r -d '' p; do
  read -r mt sz < <(stat -c '%Y %s' "$p" 2>/dev/null || echo "$now 0")
  a=$(( now - mt )) n="${p##*/}"
  [[ "$n" != *.tmp.* ]] || { (( a > ta )) && rm -f "$p"; continue; }
  s="${n%.tar.gz}" k=0
  [[ "$n" == *.tar.gz && "$s" =~ ^[a-f0-9]{64}$ ]] || { rm -f "$p"; continue; }
  [[ -n "${refs[$s]:-}" ]] && k=1
  (( k == 1 || a <= ma )) || { rm -f "$p"; continue; }
  tot=$(( tot + sz )) cs+=("$k $mt $sz $s $p")
done < <(find -P "$b" -mindepth 1 -maxdepth 1 -type f -print0)
if (( tot > mb && ${#cs[@]} > 0 )); then
  while read -r k _ sz s p; do
    (( tot <= mb )) && break
    rm -f "$p"; tot=$(( tot - sz ))
    (( k == 1 )) || continue
    while IFS= read -r m; do [[ -z "$m" ]] || rm -f "$m"; done <<< "${refs[$s]}"
    unset 'refs[$s]'
  done < <(printf '%s\n' "${cs[@]}" | sort -k1,1n -k2,2n)
  pe
fi
PRUNE
chmod 0700 "$f"
mv -f "$f" /usr/local/sbin/honua-managed-artifact-prune
cat > /etc/systemd/system/honua-managed-artifact-prune.service <<'SERVICE'
[Unit]
Description=Prune managed artifacts
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/honua-managed-artifact-prune
KillMode=control-group
Nice=10
IOSchedulingClass=idle
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=/var/lib/honua-managed-artifacts
SERVICE
cat > /etc/systemd/system/honua-managed-artifact-prune.timer <<'TIMER'
[Unit]
Description=Prune managed artifacts
[Timer]
OnBootSec=5min
OnUnitActiveSec=15min
[Install]
WantedBy=timers.target
TIMER
systemctl daemon-reload
systemctl enable --now honua-managed-artifact-prune.timer
