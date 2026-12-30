# Lane commands leave test directories in /tmp for good. This deletes what no lane has used for two days.
# It runs as the lane account; the two capabilities only let it read which files other processes hold open.
cat > /usr/local/sbin/honua-lane-temp-cleanup <<'PYTHON'
#!/usr/bin/python3 -I
"""Delete idle temporary files of the calling account. With --dry-run, print them and change nothing."""
import errno
import itertools
import os
import re
import shutil
import stat
import sys
import tempfile
import time

IDLE_SECONDS = 48 * 3600
BATCH = 2000
PROC = "/proc"
ROOTS = ("/tmp", "/var/tmp")
# A lock changes no time of its file, and its next user must find the same file: never delete shared locks.
SHARED_LOCKS = re.compile(r"NuGetScratch|\.dotnet$|.*lock", re.IGNORECASE)


class Snapshot:
    """The paths and socket names that running processes use at one moment."""

    def __init__(self):
        self.paths = set()
        with open(f"{PROC}/net/unix", errors="replace") as lines:
            fields = [line.rstrip("\n").split(None, 7) for line in lines]
        self.sockets = {os.path.basename(line[7]) for line in fields if len(line) == 8}
        for name in filter(str.isdigit, os.listdir(PROC)):
            try:
                for path in paths_of_process(f"{PROC}/{name}"):
                    self.add(path)
            except OSError as error:
                # The process has ended. After any other error, files in use may be missing from the list.
                if error.errno not in (errno.ENOENT, errno.ESRCH, errno.EINVAL):
                    raise

    def add(self, path):
        path = re.sub(r" \(deleted\)$", "", path)
        while path.startswith("/") and len(path) > 1 and path not in self.paths:
            self.paths.add(path)
            path = os.path.dirname(path)


def mounts(process):
    """Yield each mounted source directory and the place where it is mounted."""
    with open(f"{process}/mountinfo", errors="replace") as lines:
        for line in lines:
            for field in line.split(" ")[3:5]:
                yield re.sub(r"\\([0-7]{3})", lambda code: chr(int(code[1], 8)), field)


def paths_of_process(process):
    for link in [f"{process}/cwd", f"{process}/exe", f"{process}/root"] + [f"{process}/fd/{n}" for n in os.listdir(f"{process}/fd")]:
        try:
            yield os.readlink(link)
        except FileNotFoundError:
            continue
    with open(f"{process}/maps", errors="replace") as lines:
        yield from (fields[5].rstrip("\n") for fields in (line.split(None, 5) for line in lines) if len(fields) == 6)
    yield from mounts(process)


def is_idle(path, since, device, snapshot):
    """True if the whole tree is idle, belongs to this account and lies on one device."""
    status = os.lstat(path)
    if status.st_uid != os.getuid() or status.st_dev != device or max(status.st_mtime, status.st_ctime) >= since:
        return False
    if stat.S_ISSOCK(status.st_mode) and os.path.basename(path) in snapshot.sockets:
        return False
    if not stat.S_ISDIR(status.st_mode):
        return status.st_atime < since
    with os.scandir(path) as entries:
        return all(is_idle(entry.path, since, device, snapshot) for entry in entries)


def idle_entries(root, since, snapshot):
    device = os.lstat(root).st_dev
    for name in sorted(os.listdir(root)):
        path = f"{root}/{name}"
        if SHARED_LOCKS.match(name) or path in snapshot.paths:
            continue
        try:
            if is_idle(path, since, device, snapshot):
                yield path
        except (FileNotFoundError, NotADirectoryError, PermissionError):
            continue


def delete(path):
    if os.path.islink(path) or not os.path.isdir(path):
        os.unlink(path)
        return
    for directory, _, _ in os.walk(path):
        os.chmod(directory, 0o700)
    shutil.rmtree(path)


def delete_unused(moved):
    """Delete entries that were moved aside. No process can open them by their old path any more, so a process
    that uses one had it open before the move and appears here under the new path."""
    snapshot = Snapshot()
    deleted = failed = 0
    for original, path in moved:
        if path in snapshot.paths:
            if os.path.lexists(original):
                print(f"In use, and its name is taken again; left at {path}: {original}")
            else:
                os.rename(path, original)
            continue
        try:
            delete(path)
            deleted += 1
        except OSError as error:
            failed += 1
            print(f"Partly deleted; the rest is at {path}: {original}: {error.strerror}")
    return deleted, failed


def clean(root, since):
    deleted = failed = 0
    snapshot = Snapshot()
    aside = tempfile.mkdtemp(prefix=".honua-lane-temp-cleanup-", dir=root)
    entries = idle_entries(root, since, snapshot)
    numbers = itertools.count()
    more = True
    while more:
        moved = []
        more = False
        for original in entries:
            path = f"{aside}/{next(numbers)}"
            try:
                os.rename(original, path)
            except OSError as error:
                print(f"Kept {original}: {error.strerror}")
                continue
            moved.append((original, path))
            if len(moved) == BATCH:
                more = True
                break
        counts = delete_unused(moved)
        deleted, failed = deleted + counts[0], failed + counts[1]
    if not os.listdir(aside):
        os.rmdir(aside)
    return deleted, failed


def main():
    dry_run = sys.argv[1:] == ["--dry-run"]
    if sys.argv[1:] and not dry_run:
        sys.exit("usage: honua-lane-temp-cleanup [--dry-run]")
    since = time.time() - IDLE_SECONDS
    deleted = failed = 0
    for root in filter(os.path.isdir, ROOTS):
        if os.statvfs(root).f_flag & os.ST_NOATIME:
            sys.exit(f"{root} records no access times, so files that are only read would look idle.")
        if dry_run:
            for deleted, path in enumerate(idle_entries(root, since, Snapshot()), deleted + 1):
                print(path)
        else:
            counts = clean(root, since)
            deleted, failed = deleted + counts[0], failed + counts[1]
    print(f"{'Would delete' if dry_run else 'Deleted'} {deleted} entries; {failed} only partly.")
    sys.exit(1 if failed else 0)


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
TimeoutStartSec=1h
AmbientCapabilities=CAP_SYS_PTRACE CAP_DAC_READ_SEARCH
CapabilityBoundingSet=CAP_SYS_PTRACE CAP_DAC_READ_SEARCH
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=read-only
ReadWritePaths=/tmp /var/tmp
RestrictNamespaces=yes
SERVICE

# Between the two daily full CI runs. Without Persistent=, enabling the timer starts no run.
cat > /etc/systemd/system/honua-lane-temp-cleanup.timer <<'SERVICE'
[Unit]
Description=Delete temporary files that lanes no longer use, once a day

[Timer]
OnCalendar=*-*-* 11:30:00 UTC

[Install]
WantedBy=timers.target
SERVICE

systemctl daemon-reload
systemctl enable --now honua-lane-temp-cleanup.timer
