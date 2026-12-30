"""Run the lane temporary-file cleanup on a scratch tree, with a process table of its own or the real one."""

import contextlib
import fcntl
import io
import os
from pathlib import Path
import re
import socket
import subprocess
import tempfile
import time
import types
import unittest
from unittest import mock

MODULE = Path(__file__).resolve().parents[1]
INSTALLER = (MODULE / "install-lane-temp-cleanup.sh").read_text()
PROGRAM = re.search(r"<<'PYTHON'\n(.*?)\nPYTHON\n", INSTALLER, re.S).group(1)
DAY = 86400


class FakeOs:
    """A test cannot set a change time, so the program sees each entry's modification time in its place."""

    def __init__(self):
        self.uid = os.getuid()

    def __getattr__(self, name):
        return getattr(os, name)

    def getuid(self):
        return self.uid

    def lstat(self, path):
        real = os.lstat(path)
        status = types.SimpleNamespace(**{name: getattr(real, name) for name in dir(real) if name.startswith("st_")})
        status.st_ctime = real.st_mtime
        return status


class CleanupTestCase(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.base = Path(directory.name)
        self.root = self.base / "tmp"
        self.root.mkdir()
        self.program = {"__name__": "program"}
        exec(PROGRAM, self.program)
        self.program.update(ROOTS=(str(self.root),), os=FakeOs())

    def entry(self, name, changed_days=3, read_days=3):
        path = self.root / name / "deep/file"
        path.parent.mkdir(parents=True)
        path.write_text("content")
        self.age(path, changed_days, read_days)
        for parent in (path.parent, path.parent.parent):
            self.age(parent)
        return path

    @staticmethod
    def age(path, changed_days=3, read_days=3):
        now = time.time()
        os.utime(path, (now - read_days * DAY, now - changed_days * DAY), follow_symlinks=False)

    def clean(self, *arguments):
        output = io.StringIO()
        with contextlib.redirect_stdout(output), mock.patch("sys.argv", ["cleanup", *arguments]):
            with self.assertRaises(SystemExit) as end:
                self.program["main"]()
        self.status = end.exception.code
        return sorted(os.listdir(self.root)), output.getvalue()

    def before_each_move(self, action):
        """Act after the first look at the processes and before the entry is moved aside."""
        listed = self.program["idle_entries"]

        def idle_entries(*arguments):
            for path in listed(*arguments):
                action(path)
                yield path
        self.program["idle_entries"] = idle_entries


class LaneTempCleanupTests(CleanupTestCase):
    def setUp(self):
        super().setUp()
        self.proc = self.base / "proc"
        self.process = self.proc / "123"
        (self.process / "fd").mkdir(parents=True)
        (self.proc / "net").mkdir()
        (self.proc / "net/unix").write_text("Num RefCount Protocol Flags Type St Inode Path\n")
        for name in ("maps", "mountinfo"):
            (self.process / name).touch()
        self.program["PROC"] = str(self.proc)

    def test_only_idle_entries_go(self):
        self.entry("idle")
        self.entry("changed", changed_days=1)
        self.entry("read", read_days=1)
        left, output = self.clean()
        self.assertEqual(left, ["changed", "read"])
        self.assertEqual((output, self.status), ("Deleted 1 entries; 0 only partly.\n", 0))

    def test_dry_run_lists_and_changes_nothing(self):
        path = self.entry("idle")
        self.entry("changed", changed_days=1)
        left, output = self.clean("--dry-run")
        self.assertEqual(left, ["changed", "idle"])
        self.assertTrue(path.exists())
        self.assertEqual(output, f"{self.root}/idle\nWould delete 1 entries; 0 only partly.\n")

    def test_an_unknown_argument_deletes_nothing(self):
        self.entry("idle")
        self.assertEqual(self.clean("--dryrun")[0], ["idle"])
        self.assertIn("usage", self.status)

    def test_entries_in_use_stay(self):
        for name in ("open", "directory", "mapped", "source", "mount point", "idle"):
            self.entry(name)
        (self.process / "fd/3").symlink_to(self.root / "open/deep/file")
        (self.process / "cwd").symlink_to(self.root / "directory/deep")
        (self.process / "maps").write_text(f"7f00-7f01 r-xp 00000000 08:01 12   {self.root}/mapped/deep/file\n7f02-7f03 rw-p 0 0:0 0\n")
        (self.process / "mountinfo").write_text(
            f"36 35 8:1 {self.root}/source /data rw - ext4 /dev/root rw\n"
            f"37 35 8:1 /elsewhere {self.root}/mount\\040point/deep rw - ext4 /dev/root rw\n")
        self.assertEqual(self.clean()[0], ["directory", "mapped", "mount point", "open", "source"])

    def test_live_sockets_stay_whatever_path_they_were_bound_to(self):
        for name in ("live", "stale"):
            (self.root / name).mkdir()
            with socket.socket(socket.AF_UNIX) as listener:
                listener.bind(str(self.root / name / f"{name} socket"))
            self.age(self.root / name / f"{name} socket")
            self.age(self.root / name)
        with (self.proc / "net/unix").open("a") as sockets:
            sockets.write("0000: 00000002 0 00010000 0001 01 99 live socket\n0000: 00000002 0 0 0001 01 98\n")
        self.assertEqual(self.clean()[0], ["live"])

    def test_shared_locks_stay(self):
        names = [".dotnet", "NuGetScratchubuntu", "package.lock", "honua-locks"]
        for name in names:
            self.entry(name)
        self.assertEqual(self.clean()[0], sorted(names))

    def test_an_unreadable_process_table_stops_the_cleanup(self):
        if os.geteuid() == 0:
            self.skipTest("root reads every directory")
        self.entry("idle")
        (self.process / "fd").chmod(0)
        self.addCleanup((self.process / "fd").chmod, 0o700)
        with self.assertRaises(PermissionError), mock.patch("sys.argv", ["cleanup"]):
            self.program["main"]()
        self.assertTrue((self.root / "idle").exists())

    def test_a_process_that_ends_meanwhile_is_skipped(self):
        self.entry("idle")
        (self.proc / "124").mkdir()
        self.assertEqual(self.clean()[0], [])

    def test_entries_with_files_of_other_accounts_stay(self):
        self.entry("theirs")
        self.program["os"].uid = os.getuid() + 1
        self.assertEqual(self.clean()[0], ["theirs"])

    def test_links_go_without_their_targets(self):
        target = self.base / "target"
        target.mkdir()
        (self.root / "link").symlink_to(target)
        self.age(self.root / "link")
        self.assertEqual(self.clean()[0], [])
        self.assertTrue(target.exists())

    def test_read_only_directories_inside_an_entry_go_too(self):
        path = self.entry("idle")
        path.parent.chmod(0o500)
        self.assertEqual(self.clean()[0], [])

    def test_a_failed_delete_is_reported_as_partial_and_fails_the_service(self):
        self.entry("idle")

        def fail(path):
            raise OSError(5, "Input/output error")
        self.program["shutil"] = types.SimpleNamespace(rmtree=fail)
        left, output = self.clean()
        self.assertEqual((len(left), self.status), (1, 1))
        self.assertIn("Partly deleted; the rest is at ", output)

    def test_several_batches_delete_everything(self):
        self.program["BATCH"] = 2
        for number in range(5):
            self.entry(f"idle{number}")
        self.assertEqual(self.clean()[0], [])

    def test_a_disk_without_access_times_is_refused(self):
        self.entry("idle")
        self.program["os"].statvfs = lambda path: types.SimpleNamespace(f_flag=os.ST_NOATIME)
        self.assertEqual(self.clean()[0], ["idle"])
        self.assertIn("no access times", self.status)

    def test_the_service_reads_everything_and_writes_only_temporary_files_of_the_lane_account(self):
        service = re.search(r"cleanup\.service <<'SERVICE'\n(.*?)\nSERVICE", INSTALLER, re.S).group(1)
        self.assertIn("User=ubuntu", service)
        self.assertIn("CapabilityBoundingSet=CAP_SYS_PTRACE CAP_DAC_READ_SEARCH\n", service)
        self.assertIn("ReadWritePaths=/tmp /var/tmp\n", service)

    def test_enabling_the_timer_starts_no_run(self):
        timer = re.search(r"cleanup\.timer <<'SERVICE'\n(.*?)\nSERVICE", INSTALLER, re.S).group(1)
        self.assertRegex(timer, r"(?m)^OnCalendar=")
        self.assertNotRegex(timer, r"(?m)^(Persistent|OnBootSec|OnActiveSec|OnUnitActiveSec|OnStartupSec)=")

    def test_user_data_keeps_the_python_indentation(self):
        stack = (MODULE / "main.tf").read_text()
        self.assertRegex(stack, r'contains\(\[[^\]]*"install-lane-temp-cleanup\.sh"[^\]]*\], name\) \? "/\^\$/"')


@unittest.skipUnless(os.environ.get("HONUA_SYSTEMD_CGROUP_TEST") == "1", "requires root for mounts and the real process table")
class RealProcessTests(CleanupTestCase):
    def mount(self, target):
        outside = self.base / "outside"
        outside.mkdir()
        (outside / "file").write_text("keep")
        self.age(outside / "file")
        self.age(outside)
        subprocess.run(["mount", "--bind", str(outside), str(target)], check=True)
        self.addCleanup(self.unmount)
        return outside / "file"

    def unmount(self):
        for line in Path("/proc/self/mountinfo").read_text().splitlines():
            if line.split()[4].startswith(str(self.base)):
                subprocess.run(["umount", line.split()[4]], check=True)

    def test_nothing_is_deleted_through_a_mount(self):
        self.entry("mounted")
        self.entry("idle")
        outside = self.mount(self.root / "mounted/deep")
        self.assertEqual(self.clean()[0], ["mounted"])
        self.assertTrue(outside.exists())

    def test_nothing_is_deleted_through_a_mount_made_during_the_run(self):
        self.entry("mounted")
        self.before_each_move(lambda path: self.mount(self.root / "mounted/deep"))
        self.assertEqual(self.clean()[0], ["mounted"])
        self.assertTrue((self.base / "outside/file").exists())

    def test_a_file_opened_or_locked_during_the_run_stays(self):
        self.entry("idle")
        path = self.entry("used")
        opened = []
        self.addCleanup(lambda: [file.close() for file in opened])

        def use(entry):
            if entry.endswith("/used"):
                opened.append(path.open())
                fcntl.flock(opened[0], fcntl.LOCK_EX)
        self.before_each_move(use)
        self.assertEqual(self.clean()[0], ["used"])
        self.assertEqual(os.fstat(opened[0].fileno()).st_ino, path.stat().st_ino)

    def test_a_used_entry_whose_name_is_taken_again_is_kept_aside(self):
        path = self.entry("used")
        opened = []
        self.addCleanup(lambda: [file.close() for file in opened])
        self.before_each_move(lambda entry: opened.append(path.open()))
        look = self.program["Snapshot"]
        looks = []

        def snapshot():
            looks.append(None)
            if len(looks) == 2:
                (self.root / "used").write_text("new")
            return look()
        self.program["Snapshot"] = snapshot
        left, output = self.clean()
        self.assertEqual((self.root / "used").read_text(), "new")
        self.assertEqual(len(left), 2)
        self.assertIn("its name is taken again", output)
        self.assertEqual(os.fstat(opened[0].fileno()).st_nlink, 1)


if __name__ == "__main__":
    unittest.main()
