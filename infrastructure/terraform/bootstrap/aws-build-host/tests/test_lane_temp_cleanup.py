"""Run the lane temporary-file cleanup on a scratch tree, with a process table of its own or the real one."""

import contextlib
import fcntl
import io
import itertools
import os
from pathlib import Path
import re
import signal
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
        self.others = set()

    def __getattr__(self, name):
        return getattr(os, name)

    def getuid(self):
        return self.uid

    def lstat(self, path):
        real = os.lstat(path)
        status = types.SimpleNamespace(**{name: getattr(real, name) for name in dir(real) if name.startswith("st_")})
        status.st_ctime = real.st_mtime
        status.st_uid += os.path.basename(path) in self.others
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
        environment = mock.patch.dict(os.environ, RUNTIME_DIRECTORY=str(self.base))
        environment.start()
        self.addCleanup(environment.stop)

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
        self.assertIn("Partly deleted: ", output)

    def refuse_moves(self, error, names):
        move = self.program["move"]

        def refuse(path, target):
            if os.path.basename(path) in names:
                raise error
            move(path, target)
        self.program["move"] = refuse

    def test_a_run_that_can_move_nothing_fails_the_service(self):
        self.entry("a")
        self.entry("b")
        self.refuse_moves(PermissionError(1, "Operation not permitted"), ("a", "b"))
        self.assertEqual(self.clean()[0], ["a", "b"])
        self.assertEqual(self.status, "None of the 2 idle entries could be moved, so nothing was cleaned up.")

    def test_a_single_entry_that_cannot_be_moved_does_not_fail_the_service(self):
        self.entry("a")
        self.entry("b")
        self.refuse_moves(PermissionError(1, "Operation not permitted"), ("a",))
        self.assertEqual(self.clean()[0], ["a"])
        self.assertEqual(self.status, 0)

    def test_an_entry_that_disappears_before_its_move_does_not_fail_the_service(self):
        self.entry("a")
        self.refuse_moves(FileNotFoundError(2, "No such file or directory"), ("a",))
        self.clean()
        self.assertEqual(self.status, 0)

    def look_again(self, action):
        """Act at the second look at the processes, when the entries have been moved aside."""
        look, looks = self.program["Snapshot"], []

        def snapshot():
            looks.append(None)
            if len(looks) == 2:
                action(*self.root.glob(".honua-lane-temp-*"))
            return look()
        self.program["Snapshot"] = snapshot

    def test_entries_in_use_go_back_before_anything_is_deleted(self):
        used = self.entry("used")
        self.entry("idle")
        used.write_text("used")
        self.age(used)
        self.look_again(lambda aside: (self.process / "fd/3").symlink_to(
            next(path for path in aside.glob("*/deep/file") if path.read_text() == "used")))
        delete, seen = self.program["delete"], []
        self.program["delete"] = lambda path: (seen.append(used.exists()), delete(path))
        self.assertEqual(self.clean()[0], ["used"])
        self.assertEqual(seen, [True])

    def test_a_read_only_entry_in_use_goes_back_with_its_mode(self):
        used = self.entry("used").parent.parent
        used.chmod(0o500)
        self.addCleanup(used.chmod, 0o700)
        self.look_again(lambda aside: (self.process / "fd/3").symlink_to(aside / "used/deep/file"))
        self.assertEqual(self.clean()[0], ["used"])
        self.assertEqual(used.stat().st_mode & 0o777, 0o500)

    def test_nothing_can_be_written_to_an_entry_after_its_check(self):
        first = self.entry("a")
        self.entry("b")
        check, late = self.program["is_idle"], []

        def is_idle(path, *arguments):
            if path.endswith("/b"):
                late.append(first.exists())
            return check(path, *arguments)
        self.program["is_idle"] = is_idle
        self.assertEqual(self.clean()[0], [])
        self.assertEqual(late, [False])

    def test_a_stop_directly_after_a_move_loses_nothing(self):
        for mode in (0o700, 0o500):
            with self.subTest(mode=oct(mode)):
                entry = self.root / f"entry{mode}"
                self.entry(entry.name)
                entry.chmod(mode)
                self.addCleanup(entry.chmod, 0o700)
                rename = self.program["rename"]

                def stop(source, target):
                    rename(source, target)
                    self.program["rename"] = rename
                    raise SystemExit("Stopped.")
                self.program["rename"] = stop
                self.assertIn(entry.name, self.clean()[0])
                self.assertEqual((self.status, entry.stat().st_mode & 0o777), ("Stopped.", mode))

    def test_files_that_disappear_after_the_listing_do_not_matter(self):
        self.entry("idle")
        for arguments in (("--dry-run",), ()):
            with self.subTest(arguments=arguments):
                program_os, gone = self.program["os"], ["a-gone", "zz-gone"]
                program_os.listdir = lambda path: os.listdir(path) + (gone if str(path) == str(self.root) else [])
                self.clean(*arguments)
                self.assertEqual(self.status, 0)
        self.assertEqual(os.listdir(self.root), [])

    def test_a_batch_ends_after_its_time_even_if_the_scan_finds_nothing_more(self):
        seconds = itertools.count()
        self.program["time"] = types.SimpleNamespace(time=time.time, monotonic=lambda: next(seconds))
        batches, delete_all = [], self.program["delete_all"]
        self.program["delete_all"] = lambda root, aside: (batches.append(len(os.listdir(aside))), delete_all(root, aside))[1]
        self.entry("a-idle")
        (self.root / "b-new").write_text("new")
        self.entry("c-idle")
        self.assertEqual((self.clean()[0], batches), (["b-new"], [1, 1]))

    def test_a_name_taken_at_the_last_moment_is_not_replaced(self):
        used = self.entry("used").parent.parent
        used.chmod(0o500)
        self.look_again(lambda aside: (self.process / "fd/3").symlink_to(aside / "used/deep/file"))
        move = self.program["move"]

        def late(path, target):
            if target == str(used):
                used.mkdir()
            move(path, target)
        self.program["move"] = late
        left, output = self.clean()
        self.addCleanup((self.root / left[0] / "used").chmod, 0o700)
        self.assertEqual((os.listdir(used), len(left)), ([], 2))
        self.assertIn("its name is taken again", output)
        self.assertEqual((self.root / left[0] / "used").stat().st_mode & 0o777, 0o500)

    def test_the_dry_run_names_leftovers(self):
        for name in ("checking-a", "unused-b"):
            (self.root / f".honua-lane-temp-{name}").mkdir()
        output = self.clean("--dry-run")[1]
        self.assertIn(f"to be put back: {self.root}/.honua-lane-temp-checking-a\n", output)
        self.assertIn(f"to be deleted: {self.root}/.honua-lane-temp-unused-b\n", output)

    def test_leftovers_of_the_first_version_are_never_put_back(self):
        # It numbered the entries, so their names are lost. The idle rule applies to them like to any other entry.
        self.entry(".honua-lane-temp-cleanup-old/0")
        self.age(self.root / ".honua-lane-temp-cleanup-old")
        self.entry(".honua-lane-temp-cleanup-new/0", changed_days=1)
        self.assertEqual(self.clean()[0], [".honua-lane-temp-cleanup-new"])

    def test_only_the_service_deletes(self):
        self.entry("idle")
        with mock.patch.dict(os.environ):
            del os.environ["RUNTIME_DIRECTORY"]
            self.assertEqual(self.clean()[0], ["idle"])
        self.assertIn("start honua-lane-temp-cleanup.service", self.status)

    def test_a_run_that_is_stopped_while_it_checks_puts_everything_back(self):
        for name in ("one", "two"):
            self.entry(name)
        self.look_again(lambda aside: os.kill(os.getpid(), signal.SIGTERM))
        self.addCleanup(signal.signal, signal.SIGTERM, signal.getsignal(signal.SIGTERM))
        self.assertEqual(self.clean()[0], ["one", "two"])
        self.assertEqual(self.status, "Stopped.")

    def test_what_a_killed_run_left_goes_back_or_is_deleted(self):
        for name in ("used", "taken", "unused"):
            self.entry(name, changed_days=0)
        checking, unused = self.root / ".honua-lane-temp-checking-a", self.root / ".honua-lane-temp-unused-b"
        for directory, names in ((checking, ("used", "taken")), (unused, ("unused",))):
            directory.mkdir()
            for name in names:
                (self.root / name).rename(directory / name)
        self.entry("taken", changed_days=0)
        left, output = self.clean()
        self.assertEqual(left, [checking.name, "taken", "used"])
        self.assertEqual(os.listdir(checking), ["taken"])
        self.assertIn(f"{self.root}/taken is at {checking}/taken", output)

    def test_a_read_only_entry_goes(self):
        path = self.entry("idle")
        path.parent.parent.chmod(0o500)
        self.assertEqual(self.clean()[0], [])

    def test_a_file_of_another_account_inside_an_entry_does_not_keep_it(self):
        for name in ("entry", "full", "empty", "top-level"):
            self.entry(name)
        (self.root / "entry/deep/file").rename(self.root / "entry/deep/theirs")
        (self.root / "full/their-directory").mkdir()
        (self.root / "full/their-directory/file").touch()
        (self.root / "empty/their-directory").mkdir()
        for path in ("entry/deep", "entry", "full/their-directory/file", "full/their-directory", "full", "empty/their-directory", "empty"):
            self.age(self.root / path)
        self.program["os"].others = {"theirs", "their-directory", "top-level"}
        self.assertEqual(self.clean()[0], ["full", "top-level"])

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
        self.assertTrue(left[0].startswith(".honua-lane-temp-checking-"))
        self.assertIn("its name is taken again", output)
        self.assertEqual(os.fstat(opened[0].fileno()).st_nlink, 1)


if __name__ == "__main__":
    unittest.main()
