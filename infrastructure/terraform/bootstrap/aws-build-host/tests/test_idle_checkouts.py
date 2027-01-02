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
        (self.process / "cwd").symlink_to("/")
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

    def clean(self, *arguments, extra="", prefix="", patch=("", "")):
        program = prefix + self.program(extra).replace(*patch)
        self.result = subprocess.run(["/bin/bash", "-c", program, "cleanup", *arguments], text=True, capture_output=True, timeout=30)
        return sorted(name for name in os.listdir(self.checkouts) if name != ".markers.lock")

    def test_a_lane_checkout_goes_after_a_day_and_a_batch_slot_after_twenty_minutes(self):
        self.checkout("lane-old", 24)
        self.checkout("lane-recent", 23)
        self.checkout(SLOT, 20 / 60)
        self.checkout(SLOT[:-1] + "2", 18 / 60)
        self.assertEqual(self.clean(), [SLOT[:-1] + "2", "lane-recent"])
        self.assertEqual(self.result.returncode, 0, self.result.stderr)
        self.assertIn("Removed 2 checkouts; 0 could not be deleted completely.", self.result.stdout)

    def test_a_removed_checkout_can_be_created_again(self):
        path = self.checkout("lane", 30)
        self.clean()
        self.checkout("lane", 0)
        self.assertTrue(path.exists())

    def test_dry_run_lists_and_changes_nothing(self):
        path = self.checkout("lane", 30)
        (self.checkouts / ".idle-left").mkdir()
        self.assertEqual(self.clean("--dry-run"), [".idle-left", "lane"])
        self.assertIn(".idle-left: left by an interrupted run, to be deleted unless in use\n", self.result.stdout)
        self.assertTrue((path / "bin/output.dll").exists() and self.git_directory(path).is_dir())
        self.assertIn(f"{path}: idle for 1801 minutes\n", self.result.stdout)
        self.assertIn("Would remove 1 checkouts", self.result.stdout)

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
        (self.process / "cwd").unlink()
        (self.process / "cwd").symlink_to(self.checkouts / "directory/bin")
        (self.base / "proc/124").mkdir()
        (self.process / "mountinfo").write_text(f"36 35 8:1 {self.checkouts}/mounted/bin /data rw - ext4 /dev/root rw\n")
        self.assertEqual(self.clean(), ["directory", "mounted"])

    def test_a_name_with_special_characters_is_compared_literally(self):
        for name in ("we(ird", "a.b", "plain"):
            self.checkout(name, 30)
        (self.process / "cwd").unlink()
        (self.process / "cwd").symlink_to(self.checkouts / "we(ird/bin")
        (self.process / "exe").symlink_to(self.checkouts / "plain-2/bin/output.dll")
        self.assertEqual(self.clean(), ["we(ird"])

    def test_a_leftover_that_is_used_while_the_lock_is_awaited_stays(self):
        (self.checkouts / ".idle-left/checkout/bin").mkdir(parents=True)
        self.clean(extra=f'flock() {{ ln -sfn "$checkouts/.idle-left/checkout/bin" "{self.process}/exe"; }}')
        self.assertTrue((self.checkouts / ".idle-left/checkout/bin").is_dir())
        self.assertIn(".idle-left: in use or mounted", self.result.stdout)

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

    def test_a_checkout_that_was_moved_but_not_unregistered_can_be_created_again(self):
        path = self.checkout("lane", 30)
        (self.checkouts / ".idle-left").mkdir()
        path.rename(self.checkouts / ".idle-left/checkout")
        self.assertEqual(self.clean(), [])
        self.checkout("lane", 0)

    def test_the_registration_of_a_checkout_created_again_stays(self):
        path = self.checkout("lane", 1)
        (self.checkouts / ".idle-left/checkout").mkdir(parents=True)
        (self.checkouts / ".idle-left/checkout/.git").write_text((path / ".git").read_text())
        self.assertEqual(self.clean(), ["lane"])
        self.assertTrue(self.git_directory(path).is_dir())

    def test_a_read_only_directory_is_deleted(self):
        path = self.checkout("lane", 30)
        (path / "bin").chmod(0o500)
        self.assertEqual(self.clean(), [])

    def test_what_cannot_be_deleted_is_named_and_does_not_fail_the_service(self):
        self.checkout("lane", 30)
        self.clean(extra='rm() { [[ "${!#}" != */.idle-* ]] || return 1; command rm "$@"; }')
        self.assertEqual(self.result.returncode, 0, self.result.stderr)
        self.assertRegex(self.result.stdout, r"\.idle-\w+: not everything in it can be deleted\nRemoved 1 checkouts; 1 could not")

    def test_an_open_file_or_a_program_from_a_checkout_keeps_it(self):
        for name in ("opened", "program", "inside", "idle"):
            self.checkout(name, 30)
        (self.process / "fd").mkdir()
        (self.process / "fd/7").symlink_to(self.checkouts / "opened/bin/output.dll")
        (self.process / "exe").symlink_to(self.checkouts / "program/bin/output.dll")
        (self.process / "mountinfo").write_text(f"36 35 8:1 /data {self.checkouts}/inside/bin rw - ext4 /dev/root rw\n")
        self.assertEqual(self.clean(), ["inside", "opened", "program"])

    def test_an_unreadable_process_keeps_everything_and_fails(self):
        self.checkout("lane", 30)
        for case in ("closed", "empty"):
            with self.subTest(case=case):
                if case == "closed":
                    (self.process / "fd").mkdir(mode=0)
                else:
                    (self.process / "fd").rmdir()
                    (self.process / "cwd").unlink()
                self.assertEqual(self.clean(), ["lane"])
                self.assertEqual(self.result.returncode, 1)
                self.assertIn("Not every process could be read", self.result.stderr)

    def test_a_long_list_of_open_files_needs_no_temporary_file(self):
        for name in ("opened", "idle"):
            self.checkout(name, 30)
        (self.process / "fd").mkdir()
        for number in range(1500):
            (self.process / f"fd/{number}").symlink_to(f"/a/long/path/to/some/file/that/a/process/of/this/host/has/open/right/now/{number}")
        (self.process / "fd/z").symlink_to(self.checkouts / "opened/bin/output.dll")
        # Like the read-only file system of the service, a size limit of zero lets no temporary file be written.
        self.assertEqual(self.clean(prefix="ulimit -f 0\n"), ["opened"])

    def test_the_dry_run_service_differs_only_in_its_argument(self):
        service = re.search(r"checkouts\.service <<'SERVICE'\n(.*?)\nSERVICE", INSTALLER, re.S).group(1)
        command = re.search(r"^sed .*?dry-run\.service$", INSTALLER, re.M | re.S).group(0)
        (self.base / "honua-idle-checkouts.service").write_text(service + "\n")
        subprocess.run(["bash", "-c", command.replace("/etc/systemd/system", str(self.base))], check=True)
        changed = set((self.base / "honua-idle-checkouts-dry-run.service").read_text().splitlines()) - set(service.splitlines())
        self.assertEqual(changed, {"Description=List checkouts that lanes no longer use", "ExecStart=/usr/local/sbin/honua-idle-checkouts --dry-run"})

    def test_only_old_evictions_are_removed(self):
        # Renaming a checkout keeps its modification time and renews its change time, which a test cannot set.
        (self.checkouts / ".evict-lane-1/bin").mkdir(parents=True)
        os.utime(self.checkouts / ".evict-lane-1", (0, 0))
        self.assertEqual(self.clean(), [".evict-lane-1"])
        self.assertEqual(self.clean(patch=("-cmin +1440", "-cmin -1440")), [])

    def test_a_leftover_with_a_mount_inside_stays(self):
        (self.checkouts / ".idle-left/checkout/bin").mkdir(parents=True)
        (self.process / "mountinfo").write_text(f"36 35 8:1 /data {self.checkouts}/.idle-left/checkout/bin rw - ext4 /dev/root rw\n")
        self.assertEqual(self.clean(), [".idle-left"])
        self.assertIn(".idle-left: in use or mounted", self.result.stdout)

    def test_the_lock_is_held_during_the_move(self):
        self.checkout("lane", 30)
        self.clean(extra=f'mv() {{ if (exec 8> "$checkouts/.markers.lock"; command flock -n 8); then touch "{self.base}/unlocked"; fi; command mv "$@"; }}')
        self.assertIn("Removed 1 checkouts", self.result.stdout)
        self.assertFalse((self.base / "unlocked").exists())

    def test_each_sign_of_use_counts(self):
        for name in ("directory", "HEAD", "index"):
            path = self.checkout(name, 30)
            os.utime(path if name == "directory" else self.git_directory(path) / name)
        self.assertEqual(self.clean(), ["HEAD", "directory", "index"])

    def test_a_timer_that_was_turned_off_stays_off(self):
        state = re.search(r"^idle_checkouts_timer=.*$", INSTALLER, re.M).group(0)
        enable = INSTALLER.rstrip().splitlines()[-1]
        for before, enabled in (("disabled", False), ("enabled", True), ("", True)):
            with self.subTest(before=before):
                systemctl = f'systemctl() {{ if [[ $1 == is-enabled ]]; then echo "{before}"; [[ "{before}" == enabled ]]; else echo "called $*"; fi; }}'
                output = subprocess.run(["bash", "-euo", "pipefail", "-c", f"{systemctl}\n{state}\n{enable}"], check=True, text=True, capture_output=True).stdout
                self.assertEqual(output, "called enable --now honua-idle-checkouts.timer\n" if enabled else "")

    def test_enabling_the_timer_starts_no_run(self):
        timer = re.search(r"checkouts\.timer <<'SERVICE'\n(.*?)\nSERVICE", INSTALLER, re.S).group(1)
        self.assertRegex(timer, r"(?m)^OnCalendar=")
        self.assertNotRegex(timer, r"(?m)^(Persistent|OnBootSec|OnActiveSec|OnUnitActiveSec|OnStartupSec)=")


if __name__ == "__main__":
    unittest.main()
