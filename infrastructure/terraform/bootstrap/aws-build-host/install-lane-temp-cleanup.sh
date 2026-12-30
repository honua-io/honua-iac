# Lane commands leave test directories in /tmp for good. This deletes what no lane has touched for two days.
# It runs as the lane account, so it cannot delete the files of others; the two capabilities only let it read
# which files other processes hold open.
cat > /usr/local/sbin/honua-lane-temp-cleanup <<'PYTHON'
#!/usr/bin/python3 -I
import errno
import os
import re
import shutil
import time

# A read updates the access time at most once a day (relatime), so one day would not prove that a file is unused.
IDLE_SECONDS = 48 * 3600
PROC = "/proc"
ROOTS = ("/tmp", "/var/tmp")
# NuGet adds a lock file for every package here and deletes none; the directory itself is always in use.
SHARED = ("/tmp/NuGetScratchubuntu/lock",)


def is_idle(path, since):
    status = os.lstat(path)
    if max(status.st_mtime, status.st_ctime) >= since:
        return False
    if not os.path.isdir(path) or os.path.islink(path):
        return status.st_atime < since
    with os.scandir(path) as entries:
        return all(is_idle(entry.path, since) for entry in entries)


def idle_entries(directory, since):
    with os.scandir(directory) as entries:
        for entry in entries:
            try:
                if entry.stat(follow_symlinks=False).st_uid == os.getuid() and is_idle(entry.path, since):
                    yield entry.path
            except (FileNotFoundError, PermissionError):
                continue


def paths_of_process(process):
    links = [f"{process}/cwd", f"{process}/exe", f"{process}/root"]
    links += [f"{process}/fd/{number}" for number in os.listdir(f"{process}/fd")]
    for link in links:
        try:
            yield os.readlink(link)
        except FileNotFoundError:
            continue
    with open(f"{process}/maps", errors="replace") as maps:
        yield from (fields[5].rstrip("\n") for fields in (line.split(None, 5) for line in maps) if len(fields) == 6)
    # The fourth field is the host directory that a container has mounted.
    with open(f"{process}/mountinfo", errors="replace") as mounts:
        yield from (line.split()[3] for line in mounts)


def paths_in_use():
    used = set()
    with open(f"{PROC}/net/unix", errors="replace") as sockets:
        found = [line.split()[7] for line in sockets if len(line.split()) == 8]
    for name in filter(str.isdigit, os.listdir(PROC)):
        try:
            found += paths_of_process(f"{PROC}/{name}")
        except OSError as error:
            # The process has ended. Any other error means that files in use may be missing from the list.
            if error.errno not in (errno.ENOENT, errno.ESRCH, errno.EINVAL):
                raise
    for path in found:
        path = re.sub(r" \(deleted\)$", "", path)
        while path not in used and len(path) > 1 and path.startswith("/"):
            used.add(path)
            path = os.path.dirname(path)
    return used


def main():
    since = time.time() - IDLE_SECONDS
    idle = [path for directory in ROOTS + SHARED if os.path.isdir(directory) for path in idle_entries(directory, since)]
    used = paths_in_use()
    failed = 0
    for path in idle:
        if path in used:
            continue
        try:
            if os.path.isdir(path) and not os.path.islink(path):
                shutil.rmtree(path)
            else:
                os.unlink(path)
        except FileNotFoundError:
            continue
        except OSError as error:
            failed += 1
            print(f"Kept {path}: {error.strerror}")
    print(f"Untouched for {IDLE_SECONDS // 3600} hours: {len(idle)}; still in use: {len(used.intersection(idle))}; not deletable: {failed}.")


if __name__ == "__main__":
    main()
PYTHON
chmod 0755 /usr/local/sbin/honua-lane-temp-cleanup

cat > /etc/systemd/system/honua-lane-temp-cleanup.service <<'SERVICE'
[Unit]
Description=Delete temporary files that lanes no longer use

[Service]
Type=oneshot
User=ubuntu
ExecStart=/usr/local/sbin/honua-lane-temp-cleanup
Nice=19
TimeoutStartSec=30min
AmbientCapabilities=CAP_SYS_PTRACE CAP_DAC_READ_SEARCH
CapabilityBoundingSet=CAP_SYS_PTRACE CAP_DAC_READ_SEARCH
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=read-only
ReadWritePaths=/tmp /var/tmp
RestrictNamespaces=yes
SERVICE

cat > /etc/systemd/system/honua-lane-temp-cleanup.timer <<'SERVICE'
[Unit]
Description=Delete temporary files that lanes no longer use, every six hours

[Timer]
OnBootSec=30min
OnUnitActiveSec=6h

[Install]
WantedBy=timers.target
SERVICE

systemctl daemon-reload
systemctl enable --now honua-lane-temp-cleanup.timer
