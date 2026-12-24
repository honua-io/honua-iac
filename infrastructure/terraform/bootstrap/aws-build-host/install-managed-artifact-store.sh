# Appended after install-nuget-fallback.sh: shared host-local managed test artifact store.
# Bounded by age retention and a hard disk ceiling for PR Gate build-host handoff.
group=honua-managed-artifacts
root=/var/lib/honua-managed-artifacts
unit=honua-managed-artifact-prune
getent group "$group" | grep -q :70101: || { groupdel "$group" 2>/dev/null || true; groupadd --system --gid 70101 "$group"; }
# Pull request jobs write this store, so the trunk full-run runners stay out of it.
gpasswd -M "$(jq -r '[.runners | to_entries[] | select(.value.pool != "trunk-full") | "gate-runner-\(.key + 1)"] | join(",")' /etc/honua-gate-runner.json)" "$group"
install -d -o root -g "$group" -m 2770 "$root" "$root/blobs" "$root/runs"
! command -v setfacl > /dev/null || setfacl -R -m "g:${group}:rwx,d:g:${group}:rwx" "$root"
file="$(mktemp "/usr/local/sbin/.${unit}.XXXXXX")"
cat > "$file" <<'PRUNE'
#!/bin/bash
set -euo pipefail
root="${HONUA_MANAGED_ARTIFACT_LOCAL_STORE:-/var/lib/honua-managed-artifacts}"
blobs="$root/blobs"
runs="$root/runs"
for dir in "$root" "$blobs" "$runs"; do [[ ! -L "$dir" && -d "$dir" ]] || { echo "symlink:$dir" >&2; exit 1; }; done
read -r limit_gib hours < <(jq -r '[.artifact_max_gib//20,.artifact_retention_hours//6|floor]|@tsv' "${CFG:-/etc/honua-gate-runner.json}" 2>/dev/null || echo "20 6")
max_bytes="${MAX_BYTES:-$(( limit_gib << 30 ))}"
cutoff=$(( $(date +%s) - ${MAX_AGE:-$(( hours * 3600 ))} ))
find -P "$runs" "$blobs" -mindepth 1 \( -type l -o -name '*.tmp.*' -mmin "+$(( ${TMP_AGE:-1800} / 60 ))" \) -delete
clean_empty() { find -P "$runs" -mindepth 1 -type d -empty -delete; }
declare -A manifests=()
while IFS=' ' read -r -d '' modified path; do
  name="${path##*/}"
  (( modified >= cutoff )) && [[ "$name" == *.manifest.json ]] || { rm -f "$path"; continue; }
  hash="$(jq -er '.archive_sha256|strings|select(test("^[a-f0-9]{64}$"))' "$path" 2>/dev/null || true)"
  [[ -n "$hash" ]] && manifests["$hash"]+="$path"$'\n' || rm -f "$path"
done < <(find -P "$runs" -mindepth 1 -type f ! -name '*.tmp.*' -printf '%Ts %p\0')
clean_empty
total=0
items=()
while IFS=' ' read -r -d '' modified size path; do
  name="${path##*/}"
  hash="${name%.tar.gz}"
  used=0
  [[ "$name" == *.tar.gz && "$hash" =~ ^[a-f0-9]{64}$ ]] || { rm -f "$path"; continue; }
  [[ -n "${manifests[$hash]:-}" ]] && used=1
  (( used == 1 || modified >= cutoff )) || { rm -f "$path"; continue; }
  total=$(( total + size ))
  items+=("$used $modified $size $hash $path")
done < <(find -P "$blobs" -mindepth 1 -maxdepth 1 -type f ! -name '*.tmp.*' -printf '%Ts %s %p\0')
if (( total > max_bytes )); then
  while read -r used _ size hash path; do
    (( total <= max_bytes )) && break
    rm -f "$path"
    total=$(( total - size ))
    (( used == 1 )) || continue
    while read -r entry; do [[ $entry ]] && rm -f "$entry"; done <<< "${manifests[$hash]}"
  done < <(printf '%s\n' "${items[@]}" | sort -k1,1n -k2,2n)
  clean_empty
fi
PRUNE
chmod 0700 "$file"
mv -f "$file" "/usr/local/sbin/${unit}"
cat > "/etc/systemd/system/${unit}.service" <<SERVICE
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/${unit}
KillMode=control-group
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=${root}
SERVICE
cat > "/etc/systemd/system/${unit}.timer" <<'TIMER'
[Timer]
OnBootSec=5min
OnUnitActiveSec=15min
[Install]
WantedBy=timers.target
TIMER
systemctl daemon-reload
systemctl enable --now "${unit}.timer"
