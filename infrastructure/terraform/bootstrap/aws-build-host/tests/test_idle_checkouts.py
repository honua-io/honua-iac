"""Run the idle-checkout cleanup on real Git worktrees in a scratch tree, with a process table of its own."""

import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
import unittest

MODULE = Path(__file__).resolve().parents[1]
INSTALLER = (MODULE / "install-idle-checkouts.sh").read_text()
PROGRAM = re.search(r"<<'SCRIPT'\n(.*?)\nSCRIPT\n", INSTALLER, re.S).group(1)
HOUR = 3600
SLOT = "handoffs_x_batch-queue_checkouts_0123456789abcdef-1"


class IdleCheckoutTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.base = Path(directory.name).resolve()
        self.checkouts = self.base / "wt"
        self.repository = self.base / "repos/server.git"
        self.process = self.base / "proc/123"
        for path in (self.checkouts, self.repository, self.process):
            path.mkdir(parents=True)
        (self.process / "mountinfo").touch()
        self.git("init", "-q", "--bare")
        tree = self.git("hash-object", "-t", "tree", "-w", "/dev/null")
        self.commit = self.git("-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit-tree", "-m", "snapshot", tree)

    def git(self, *arguments):
        return subprocess.run(["git", "-C", self.repository, *arguments], check=True, text=True, capture_output=True).stdout.strip()

    def checkout(self, name, idle_hours):
        path = self.checkouts / name
        self.git("worktree", "add", "-q", "--detach", str(path), self.commit)
        (path / "bin").mkdir()
        (path / "bin/output.dll").write_text("built")
        self.age(path, idle_hours)
        return path

    def git_directory(self, path):
        return Path((path / ".git").read_text().removeprefix("gitdir: ").strip())

    def age(self, path, hours):
        moment = time.time() - hours * HOUR - 60
        for file in (path, *path.glob(".honua-active.*"), self.git_directory(path) / "HEAD", self.git_directory(path) / "index"):
            if file.exists():
                os.utime(file, (moment, moment))

    def program(self, extra=""):
        return (PROGRAM.replace("=/home/ubuntu/wt", f"={self.checkouts}").replace("=/home/ubuntu/repos", f"={self.base}/repos")
                .replace("=/proc", f"={self.base}/proc").replace("# A run marks its checkout", extra + "\n# A run marks its checkout"))

    def clean(self, *arguments, extra=""):
        self.result = subprocess.run(["/bin/bash", "-c", self.program(extra), "cleanup", *arguments], text=True, capture_output=True, timeout=30)
        return sorted(name for name in os.listdir(self.checkouts) if name != ".markers.lock")

    def test_a_lane_checkout_goes_after_a_day_and_a_batch_slot_after_six_hours(self):
        self.checkout("lane-old", 24)
        self.checkout("lane-recent", 23)
        self.checkout(SLOT, 6)
        self.checkout(SLOT[:-1] + "2", 5)
        self.assertEqual(self.clean(), [SLOT[:-1] + "2", "lane-recent"])
        self.assertEqual(self.result.returncode, 0, self.result.stderr)
        self.assertIn("Removed 2 checkouts; 0 only partly.", self.result.stdout)

    def test_a_removed_checkout_can_be_created_again(self):
        path = self.checkout("lane", 30)
        self.clean()
        self.checkout("lane", 0)
        self.assertTrue(path.exists())

    def test_dry_run_lists_and_changes_nothing(self):
        path = self.checkout("lane", 30)
        (self.checkouts / ".idle-left").mkdir()
        self.assertEqual(self.clean("--dry-run"), [".idle-left", "lane"])
        self.assertTrue((path / "bin/output.dll").exists() and self.git_directory(path).is_dir())
        self.assertIn(f"{path}: idle for 30 hours\nWould remove 1 checkouts", self.result.stdout)

    def test_an_unknown_argument_removes_nothing(self):
        self.checkout("lane", 30)
        self.assertEqual(self.clean("--dryrun"), ["lane"])
        self.assertEqual(self.result.returncode, 2)

    def test_a_marked_checkout_stays_until_the_marker_is_abandoned(self):
        for name, hours in (("marked", 11), ("abandoned", 30)):
            path = self.checkout(name, 30)
            (path / ".honua-active.7").touch()
            self.age(path, 30)
            moment = time.time() - hours * HOUR
            os.utime(path / ".honua-active.7", (moment, moment))
        slot = self.checkout(SLOT, 30)
        (slot / ".honua-active.7").touch()
        self.age(slot, 11)
        self.assertEqual(self.clean(), [SLOT, "marked"])

    def test_a_checkout_with_a_process_or_a_mount_stays(self):
        for name in ("directory", "mounted", "mount", "idle"):
            self.checkout(name, 30)
        (self.process / "cwd").symlink_to(self.checkouts / "directory/bin")
        (self.base / "proc/124").mkdir()
        (self.process / "mountinfo").write_text(f"36 35 8:1 {self.checkouts}/mounted/bin /data rw - ext4 /dev/root rw\n")
        self.assertEqual(self.clean(), ["directory", "mounted"])

    def test_a_checkout_used_before_the_lock_is_taken_stays(self):
        path = self.checkout("lane", 30)
        self.assertEqual(self.clean(extra=f'flock() {{ touch "{path}/.honua-active.9"; }}'), ["lane"])
        self.assertTrue((path / "bin/output.dll").exists() and self.git_directory(path).is_dir())

    def test_other_directories_and_links_stay(self):
        (self.checkouts / "by-hand").mkdir()
        outside = self.checkouts / "foreign"
        outside.mkdir()
        (outside / ".git").write_text("gitdir: /elsewhere/repos/x.git/worktrees/foreign\n")
        target = self.checkout("target", 1)
        (self.checkouts / "link").symlink_to(target)
        for name in ("by-hand", "foreign"):
            os.utime(self.checkouts / name, (0, 0))
        self.assertEqual(self.clean(), ["by-hand", "foreign", "link", "target"])

    def test_what_an_interrupted_run_left_is_removed(self):
        (self.checkouts / ".idle-left/checkout").mkdir(parents=True)
        self.assertEqual(self.clean(), [])

    def test_a_failed_delete_is_reported_and_fails_the_service(self):
        self.checkout("lane", 30)
        self.clean(extra='rm() { [[ "$2" != */.idle-* ]] || return 1; command rm "$@"; }')
        self.assertEqual(self.result.returncode, 1)
        self.assertIn("Removed 1 checkouts; 1 only partly.", self.result.stdout)

    def test_enabling_the_timer_starts_no_run(self):
        timer = re.search(r"checkouts\.timer <<'SERVICE'\n(.*?)\nSERVICE", INSTALLER, re.S).group(1)
        self.assertRegex(timer, r"(?m)^OnCalendar=")
        self.assertNotRegex(timer, r"(?m)^(Persistent|OnBootSec|OnActiveSec|OnUnitActiveSec|OnStartupSec)=")


if __name__ == "__main__":
    unittest.main()
