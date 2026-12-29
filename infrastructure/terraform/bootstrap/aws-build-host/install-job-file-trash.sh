# Installed before the runners: honua-gate-runner-prepare renames the home of a finished job into this directory.
# The path unit starts the deleter while homes wait, also after a crash or a reboot. One runs at a time: this
# disk has no I/O scheduler, so a priority setting would have no effect.
install -d -m 0700 /home/.gate-runner-trash
cat > /usr/local/sbin/honua-gate-runner-trash <<'TRASH'
#!/bin/bash
set -uo pipefail
trash=/home/.gate-runner-trash
waiting="$(find "$trash" -mindepth 1 -maxdepth 1 | wc -l)"
(( waiting <= 12 )) || echo "<4>${waiting} homes of finished jobs wait for deletion."
status=0
for home in "$trash"/*; do
  SECONDS=0
  rm -rf --one-file-system "$home" || status=1
  echo "Deleted ${home##*/} in ${SECONDS} s; ${waiting} were waiting."
done
# A home that cannot be deleted must not restart this in a tight loop.
sleep 2
exit "$status"
TRASH
chmod 0700 /usr/local/sbin/honua-gate-runner-trash

cat > /etc/systemd/system/honua-gate-runner-trash.service <<'SERVICE'
[Unit]
Description=Delete the homes of finished jobs
StartLimitIntervalSec=0

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/honua-gate-runner-trash
NoNewPrivileges=yes
ProtectSystem=strict
ReadWritePaths=/home/.gate-runner-trash
PrivateNetwork=yes
RestrictNamespaces=yes
CapabilityBoundingSet=CAP_DAC_OVERRIDE CAP_FOWNER
SERVICE

cat > /etc/systemd/system/honua-gate-runner-trash.path <<'SERVICE'
[Unit]
Description=Watch for homes of finished jobs

[Path]
DirectoryNotEmpty=/home/.gate-runner-trash

[Install]
WantedBy=multi-user.target
SERVICE

systemctl daemon-reload
systemctl enable --now honua-gate-runner-trash.path
