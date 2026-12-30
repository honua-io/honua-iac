"""Run the lane temporary-file cleanup on a fixture with its own process table."""

import contextlib
import io
import os
from pathlib import Path
import re
import tempfile
import time
import unittest

MODULE = Path(__file__).resolve().parents[1]
INSTALLER = (MODULE / "install-lane-temp-cleanup.sh").read_text()
PROGRAM = re.search(r"<<'PYTHON'\n(.*?)\nPYTHON\n", INSTALLER, re.S).group(1)
DAY = 86400


class LaneTempCleanupTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name) / "tmp"
        self.proc = Path(directory.name) / "proc"
        self.process = self.proc / "123"
        (self.process / "fd").mkdir(parents=True)
        (self.proc / "net").mkdir()
        (self.proc / "net/unix").write_text("Num RefCount Protocol Flags Type St Inode Path\n")
        for name in ("maps", "mountinfo"):
            (self.process / name).touch()
        self.root.mkdir()
        self.program = {"__name__": "program"}
        exec(PROGRAM, self.program)
        self.program.update(PROC=str(self.proc), ROOTS=(str(self.root),), SHARED=(str(self.root / "busy/lock"),))
        # A test cannot set a change time, so the program sees each entry's change time as its modification time.
        self.program["os"] = self.FakeOs()

    class FakeOs:
        uid = os.getuid()

        def __getattr__(self, name):
            return getattr(os, name)

        def getuid(self):
            return self.uid

        def lstat(self, path):
            status = os.lstat(path)
            return type("Status", (), {"st_mtime": status.st_mtime, "st_ctime": status.st_mtime, "st_atime": status.st_atime})

    def entry(self, name, changed_days=3, read_days=3):
        path = self.root / name / "deep/file"
        path.parent.mkdir(parents=True)
        path.touch()
        now = time.time()
        os.utime(path, (now - read_days * DAY, now - changed_days * DAY))
        for parent in (path.parent, path.parent.parent):
            os.utime(parent, (now, now - 3 * DAY))
        return path

    def clean(self):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            self.program["main"]()
        return sorted(os.listdir(self.root)), output.getvalue()

    def test_only_idle_entries_go(self):
        self.entry("idle")
        self.entry("changed", changed_days=1)
        self.entry("read", read_days=1)
        left, output = self.clean()
        self.assertEqual(left, ["changed", "read"])
        self.assertIn("Untouched for 48 hours: 1; still in use: 0; not deletable: 0.", output)

    def test_entries_in_use_stay(self):
        for name in ("open", "directory", "mapped", "mounted", "socket", "idle"):
            self.entry(name)
        (self.process / "fd/3").symlink_to(self.root / "open/deep/file")
        (self.process / "cwd").symlink_to(self.root / "directory/deep")
        (self.process / "maps").write_text(f"7f00-7f01 r-xp 00000000 08:01 12   {self.root}/mapped/deep/file\n7f02-7f03 rw-p 0 0:0 0\n")
        (self.process / "mountinfo").write_text(f"36 35 8:1 {self.root}/mounted /data rw - ext4 /dev/root rw\n")
        with (self.proc / "net/unix").open("a") as sockets:
            sockets.write(f"0000: 00000002 0 00010000 0001 01 99 {self.root}/socket/deep/file\n0000: 00000002 0 0 0001 01 98\n")
        self.assertEqual(self.clean()[0], ["directory", "mapped", "mounted", "open", "socket"])

    def test_an_unreadable_process_table_stops_the_cleanup(self):
        self.entry("idle")
        (self.process / "fd").chmod(0)
        self.addCleanup((self.process / "fd").chmod, 0o700)
        if os.geteuid() == 0:
            self.skipTest("root reads every directory")
        with self.assertRaises(PermissionError):
            self.clean()
        self.assertTrue((self.root / "idle").exists())

    def test_a_process_that_ends_meanwhile_is_skipped(self):
        self.entry("idle")
        (self.proc / "124").mkdir()
        self.assertEqual(self.clean()[0], [])

    def test_files_of_other_accounts_stay(self):
        self.entry("theirs")
        self.program["os"].uid = os.getuid() + 1
        self.assertEqual(self.clean()[0], ["theirs"])

    def test_links_go_without_their_targets(self):
        target = self.root.parent / "target"
        target.mkdir()
        (self.root / "link").symlink_to(target)
        os.utime(self.root / "link", (0, 0), follow_symlinks=False)
        self.assertEqual(self.clean()[0], [])
        self.assertTrue(target.exists())

    def test_idle_lock_files_go_from_a_directory_in_use(self):
        lock = self.root / "busy/lock"
        lock.mkdir(parents=True)
        for name, age in (("old", 3), ("new", 0)):
            (lock / name).touch()
            os.utime(lock / name, (time.time() - age * DAY,) * 2)
        self.clean()
        self.assertEqual(os.listdir(lock), ["new"])

    def test_the_service_cannot_delete_files_of_others(self):
        service = re.search(r"cleanup\.service <<'SERVICE'\n(.*?)\nSERVICE", INSTALLER, re.S).group(1)
        self.assertIn("User=ubuntu", service)
        self.assertIn("CapabilityBoundingSet=CAP_SYS_PTRACE CAP_DAC_READ_SEARCH\n", service)
        self.assertIn("ReadWritePaths=/tmp /var/tmp\n", service)

    def test_user_data_keeps_the_python_indentation(self):
        stack = (MODULE / "main.tf").read_text()
        self.assertRegex(stack, r'contains\(\[[^\]]*"install-lane-temp-cleanup\.sh"[^\]]*\], name\) \? "/\^\$/"')


if __name__ == "__main__":
    unittest.main()
