#!/usr/bin/env python3
"""A finished job's home is renamed away in one step and deleted by one separate service."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

MODULE = Path(__file__).resolve().parents[1]
RUNNER_INSTALLER = (MODULE / "install-gate-runner.sh").read_text()
INSTALLER = (MODULE / "install-job-file-trash.sh").read_text()
TRASH = "/home/.gate-runner-trash"


def heredoc(target, marker):
    return re.search(rf"{re.escape(target)} <<'{marker}'\n(.*?)\n{marker}\n", INSTALLER, re.S).group(1)


def function(name):
    return re.search(rf"^{name}\(\) \{{(?:[^\n]*\}}$|\n.*?^\}})", RUNNER_INSTALLER, re.M | re.S).group(0)


DELETER = heredoc("/usr/local/sbin/honua-gate-runner-trash", "TRASH")
UNIT = heredoc("honua-gate-runner-trash.service", "SERVICE")
PATH_UNIT = heredoc("honua-gate-runner-trash.path", "SERVICE")


class JobFileTrashTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.home, self.trash = self.root / "home", self.root / "trash"
        self.trash.mkdir()
        self.fill_home()

    def fill_home(self):
        (self.home / "runner/_work").mkdir(parents=True)
        (self.home / "runner/_work/file name").write_text("job")
        (self.home / ".hidden").write_text("job")

    def run_script(self, body, free=500):
        script = (f'set -euo pipefail\nhome={self.home}\nindex=4\nuser="$(id -un)"\nsetting() {{ echo 150; }}\n'
                  f'install() {{ mkdir -p "${{@: -1}}"; }}\n'
                  f'df() {{ printf "Avail\\n {free}G\\n"; }}\n{body}\n').replace(TRASH, str(self.trash))
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=20)

    def empty_home(self, free=500):
        result = self.run_script(f'{function("free_gib")}\n{function("empty_home")}\nempty_home', free)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(list(self.home.iterdir()), [])

    def delete_trash(self, prelude=""):
        script = f'{prelude}\n{DELETER}'.replace(TRASH, str(self.trash)).replace("sleep 2", ":")
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=20)

    def test_the_whole_home_moves_in_one_rename(self):
        inode = self.home.stat().st_ino
        self.empty_home()
        [entry] = self.trash.iterdir()
        self.assertEqual(entry.stat().st_ino, inode)
        self.assertTrue((entry / ".hidden").exists())
        self.assertRegex(entry.name, r"^4-\d+$")

    def test_every_job_gets_its_own_entry_and_an_empty_home_gets_none(self):
        self.empty_home()
        self.empty_home()
        self.assertEqual(len(list(self.trash.iterdir())), 1)
        self.fill_home()
        self.empty_home()
        self.assertEqual(len(list(self.trash.iterdir())), 2)

    def test_a_deleter_that_runs_during_every_handoff_never_breaks_one(self):
        loop = subprocess.Popen(["bash", "-c", f"while :; do rm -rf {self.trash}/*; done"])
        try:
            for _ in range(40):
                self.empty_home()
                self.fill_home()
        finally:
            loop.kill()
            loop.wait()

    def test_a_missing_home_is_created_again(self):
        self.empty_home()
        self.home.rmdir()
        self.empty_home()

    def test_below_the_disk_floor_the_runner_deletes_before_it_goes_on(self):
        self.empty_home(free=149)
        self.assertEqual(list(self.trash.iterdir()), [])

    def test_a_home_that_cannot_be_renamed_is_deleted(self):
        self.trash.rmdir()
        self.empty_home()

    def test_waiting_homes_count_as_used_disk(self):
        body = f'{function("free_gib")}\n{function("require_free_disk")}\nrequire_free_disk'
        self.assertEqual(self.run_script(body, free=150).returncode, 0)
        refused = self.run_script(body, free=149)
        self.assertEqual(refused.returncode, 1)
        self.assertIn("Only 149 GiB free; runner 4 waits", refused.stderr)

    def test_an_interrupted_delete_is_finished_by_the_next_run(self):
        self.empty_home()
        [entry] = self.trash.iterdir()
        (entry / ".hidden").unlink()
        self.assertEqual(self.delete_trash().returncode, 0)
        self.assertEqual(self.delete_trash().returncode, 0)
        self.assertEqual(list(self.trash.iterdir()), [])

    def test_a_failed_delete_is_reported_and_does_not_block_the_others(self):
        for name in ("1-1", "2-1"):
            (self.trash / name).mkdir()
        result = self.delete_trash('rm() { [[ "${!#}" != */1-1 ]] && command rm "$@"; }')
        self.assertEqual(result.returncode, 1)
        self.assertEqual([entry.name for entry in self.trash.iterdir()], ["1-1"])

    def test_a_backlog_is_a_warning(self):
        for number in range(12):
            (self.trash / f"{number}-1").mkdir()
        self.assertNotIn("<4>", self.delete_trash().stdout)
        for number in range(13):
            (self.trash / f"{number}-1").mkdir()
        self.assertIn("<4>13 homes", self.delete_trash().stdout)

    def test_the_deleter_does_not_follow_links(self):
        kept = self.root / "kept"
        kept.mkdir()
        (kept / "file").write_text("host")
        os.symlink(kept, self.home / "link")
        self.empty_home()
        self.delete_trash()
        self.assertTrue((kept / "file").exists())

    def test_the_deleter_may_only_write_to_the_trash(self):
        for line in ("Type=oneshot", "StartLimitIntervalSec=0", "NoNewPrivileges=yes", "ProtectSystem=strict",
                     f"ReadWritePaths={TRASH}", "PrivateNetwork=yes", "CapabilityBoundingSet=CAP_DAC_OVERRIDE CAP_FOWNER"):
            self.assertIn(line, UNIT.splitlines())
        self.assertIn(f"DirectoryNotEmpty={TRASH}", PATH_UNIT)
        self.assertLess(INSTALLER.index(f"install -d -m 0700 {TRASH}"), INSTALLER.index("systemctl enable --now"))

    def test_both_hosts_install_the_deleter_before_the_runners(self):
        for stack in ("gate-runner.tf", "../aws-light-runners/main.tf"):
            self.assertRegex((MODULE / stack).read_text(), r'\["install-job-file-trash\.sh"\],\s+local\.bootstrap_scripts\["install-gate-runner\.sh"\]')


if __name__ == "__main__":
    unittest.main()
