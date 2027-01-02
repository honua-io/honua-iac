# Lane commands leave test directories in /tmp for good. This deletes what no lane has used for two days.
# It runs as the lane account; the two capabilities only let it read which files other processes hold open.
cat > /usr/local/sbin/honua-lane-temp-cleanup <<'PYTHON'
#!/usr/bin/python3 -I
# Delete idle temporary files of the calling account. With --dry-run, print them and change nothing.
import collections
import contextlib
import ctypes
import errno
import fcntl
import itertools
import os
import re
import shutil
import signal
import stat
import sys
import tempfile
import time

IDLE_SECONDS = 48 * 3600
BATCH = 2000
# A process that uses an entry misses it from its move until the end of the batch.
BATCH_SECONDS = 2
LIBC = ctypes.CDLL(None, use_errno=True)
MOVES = collections.Counter()
PROC = "/proc"
ROOTS = ("/tmp", "/var/tmp")
# Directories of this program, for entries that may still be in use and for those that are not.
CHECKING = ".honua-lane-temp-checking-"
UNUSED = ".honua-lane-temp-unused-"
# A lock changes no time of its file, and its next user must find the same file: never delete shared locks.
SHARED_LOCKS = re.compile(r"NuGetScratch|\.dotnet$|.*lock", re.IGNORECASE)


# The paths and socket names that running processes use at one moment.
class Snapshot:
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


# Each mounted source directory and the place where it is mounted.
def mounts(process):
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


# True if the whole tree is idle, lies on one device and can be deleted. In its own directories this account may
# also delete another account's files and empty directories.
def is_idle(path, since, device, snapshot):
    status = os.lstat(path)
    if status.st_dev != device or max(status.st_mtime, status.st_ctime) >= since:
        return False
    if stat.S_ISSOCK(status.st_mode) and os.path.basename(path) in snapshot.sockets:
        return False
    if not stat.S_ISDIR(status.st_mode):
        return status.st_atime < since
    with os.scandir(path) as entries:
        if status.st_uid != os.getuid():
            return next(entries, None) is None
        return all(is_idle(entry.path, since, device, snapshot) for entry in entries)


# Yields None for each entry that stays, so that a batch can end during a long scan.
def idle_entries(root, since, snapshot):
    device = os.lstat(root).st_dev
    for name in sorted(os.listdir(root)):
        path = f"{root}/{name}"
        if name.startswith((CHECKING, UNUSED)) or SHARED_LOCKS.match(name) or path in snapshot.paths:
            yield None
            continue
        try:
            # The sticky bit protects the top-level entries of other accounts.
            idle = os.lstat(path).st_uid == os.getuid() and is_idle(path, since, device, snapshot)
        except (FileNotFoundError, NotADirectoryError, PermissionError):
            idle = False
        yield path if idle else None


# Unlike os.rename, fails if the target exists.
def rename(path, target):
    current_directory, no_replace = -100, 1
    if LIBC.renameat2(current_directory, os.fsencode(path), current_directory, os.fsencode(target), no_replace):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), path)


# A directory that is moved to another parent must be writable.
def move(path, target):
    status = os.lstat(path)
    if not stat.S_ISDIR(status.st_mode) or status.st_mode & stat.S_IWUSR:
        rename(path, target)
        return
    mode = stat.S_IMODE(status.st_mode)
    os.chmod(path, mode | stat.S_IWUSR)
    try:
        rename(path, target)
    finally:
        # A stop signal can arrive directly after the rename.
        os.chmod(path if os.path.lexists(path) else target, mode)


def delete(path):
    if os.path.islink(path) or not os.path.isdir(path):
        os.unlink(path)
        return
    for directory, _, _ in os.walk(path):
        if os.lstat(directory).st_uid == os.getuid():
            os.chmod(directory, 0o700)
    shutil.rmtree(path)


# Moves entries back to their names and returns how many could not go back.
def restore(root, aside, names):
    left = 0
    for name in names:
        try:
            move(f"{aside}/{name}", f"{root}/{name}")
        except FileExistsError:
            left += 1
            print(f"Not put back, because its name is taken again: {root}/{name} is at {aside}/{name}")
    return left


def delete_all(root, aside):
    deleted = failed = 0
    for name in os.listdir(aside):
        try:
            delete(f"{aside}/{name}")
            deleted += 1
        except OSError as error:
            failed += 1
            print(f"Partly deleted: {root}/{name} is at {aside}/{name}: {error.strerror}")
    if not failed:
        os.rmdir(aside)
    return deleted, failed


# The directories that a run which was ended left behind.
def leftovers(root):
    for name in sorted(os.listdir(root)):
        # Other programs delete their files meanwhile, so only this program's names are looked at.
        if name.startswith((CHECKING, UNUSED)):
            status = os.lstat(f"{root}/{name}")
            if status.st_uid == os.getuid() and stat.S_ISDIR(status.st_mode):
                yield name


# Entries that the ended run had not finished checking go back; the others were unused.
def finish_ended_run(root):
    deleted = failed = 0
    for name in leftovers(root):
        aside = f"{root}/{name}"
        if name.startswith(UNUSED):
            counts = delete_all(root, aside)
            deleted, failed = deleted + counts[0], failed + counts[1]
        elif not restore(root, aside, os.listdir(aside)):
            os.rmdir(aside)
    return deleted, failed


# Moves each entry aside as soon as it is found idle, so that no process can open it by its path any more. A process
# that uses one had it open before the move and appears in the snapshot under the new path. Those go back before
# anything is deleted.
def delete_unused(root, entries):
    end = time.monotonic() + BATCH_SECONDS
    aside = tempfile.mkdtemp(prefix=CHECKING, dir=root)
    used = None
    try:
        for original in entries:
            if original:
                try:
                    move(original, f"{aside}/{os.path.basename(original)}")
                    MOVES["done"] += 1
                except FileNotFoundError:
                    continue
                except OSError as error:
                    MOVES["refused"] += 1
                    print(f"Kept {original}: {error.strerror}")
            if time.monotonic() >= end:
                break
        snapshot = Snapshot()
        used = [name for name in os.listdir(aside) if f"{aside}/{name}" in snapshot.paths]
    finally:
        # After an error or a stop signal, everything goes back.
        left = restore(root, aside, os.listdir(aside) if used is None else used)
        if not os.listdir(aside):
            os.rmdir(aside)
    if not os.path.isdir(aside):
        return 0, 0
    if left:
        taken, aside = aside, tempfile.mkdtemp(prefix=CHECKING, dir=root)
        for name in set(os.listdir(taken)) - set(used):
            move(f"{taken}/{name}", f"{aside}/{name}")
    unused = f"{root}/{UNUSED}{os.path.basename(aside)[len(CHECKING):]}"
    os.rename(aside, unused)
    return delete_all(root, unused)


def clean(root, since):
    deleted, failed = finish_ended_run(root)
    entries = idle_entries(root, since, Snapshot())
    for first in filter(None, entries):
        counts = delete_unused(root, itertools.chain([first], itertools.islice(entries, BATCH - 1)))
        deleted, failed = deleted + counts[0], failed + counts[1]
    return deleted, failed


# Two runs at once would take each other's entries for leftovers. Other accounts cannot open this file.
def lock():
    if "RUNTIME_DIRECTORY" not in os.environ:
        sys.exit("Without --dry-run, start honua-lane-temp-cleanup.service instead.")
    file = open(os.environ["RUNTIME_DIRECTORY"] + "/lock", "w")
    fcntl.flock(file, fcntl.LOCK_EX)
    return file


def main():
    dry_run = sys.argv[1:] == ["--dry-run"]
    if sys.argv[1:] and not dry_run:
        sys.exit("usage: honua-lane-temp-cleanup [--dry-run]")
    signal.signal(signal.SIGTERM, lambda *_: sys.exit("Stopped."))
    since = time.time() - IDLE_SECONDS
    deleted = failed = 0
    with contextlib.nullcontext() if dry_run else lock():
        for root in filter(os.path.isdir, ROOTS):
            if os.statvfs(root).f_flag & os.ST_NOATIME:
                sys.exit(f"{root} records no access times, so files that are only read would look idle.")
            if dry_run:
                for name in leftovers(root):
                    print(f"Left by a run that was ended, {'to be deleted' if name.startswith(UNUSED) else 'to be put back'}: {root}/{name}")
                for deleted, path in enumerate(filter(None, idle_entries(root, since, Snapshot())), deleted + 1):
                    print(path)
            else:
                counts = clean(root, since)
                deleted, failed = deleted + counts[0], failed + counts[1]
    print(f"{'Would delete' if dry_run else 'Deleted'} {deleted} entries; {failed} only partly.")
    if MOVES["refused"] and not MOVES["done"]:
        sys.exit(f"None of the {MOVES['refused']} idle entries could be moved, so nothing was cleaned up.")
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
RuntimeDirectory=honua-lane-temp-cleanup
RuntimeDirectoryMode=0700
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
