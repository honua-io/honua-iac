#!/usr/bin/env python3
"""A finished job's files are renamed away at once and deleted in the background."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

INSTALLER = (Path(__file__).resolve().parents[1] / "install-gate-runner.sh").read_text()
TRASH = "/home/.gate-runner-trash"
UNIT = re.search(r"honua-gate-runner-trash\.service <<'SERVICE'\n(.*?)\nSERVICE", INSTALLER, re.S).group(1)
PATH_UNIT = re.search(r"honua-gate-runner-trash\.path <<'SERVICE'\n(.*?)\nSERVICE", INSTALLER, re.S).group(1)


def function(name):
    return re.search(rf"^{name}\(\) \{{(?:[^\n]*\}}$|\n.*?^\}})", INSTALLER, re.M | re.S).group(0)


class JobFileTrashTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.home, self.trash = self.root / "home", self.root / "trash"
        self.trash.mkdir()
        (self.home / "runner/_work").mkdir(parents=True)
        (self.home / "runner/_work/file name").write_text("job")
        (self.home / ".hidden").write_text("job")

    def run_script(self, body, free=500):
        script = (f'set -euo pipefail\nhome={self.home}\nindex=4\nsetting() {{ echo 150; }}\n'
                  f'df() {{ printf "Avail\\n {free}G\\n"; }}\n{body}\n').replace(TRASH, str(self.trash))
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=20)

    def empty_home(self, free=500):
        result = self.run_script(f'{function("free_gib")}\n{function("empty_home")}\nempty_home', free)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(list(self.home.iterdir()), [])

    def delete_trash(self):
        command = re.search(r"^ExecStart=/bin/sh -c '(.*)'$", UNIT, re.M).group(1)
        script = command.replace(TRASH, str(self.trash)).replace("sleep 2", ":")
        subprocess.run(["/bin/sh", "-c", script], check=True, timeout=20)

    def test_files_are_renamed_not_deleted(self):
        inode = (self.home / "runner/_work/file name").stat().st_ino
        self.empty_home()
        [batch] = self.trash.iterdir()
        self.assertEqual((batch / "runner/_work/file name").stat().st_ino, inode)
        self.assertTrue((batch / ".hidden").exists())

    def test_jobs_that_end_together_do_not_collide(self):
        self.empty_home()
        (self.home / "runner").mkdir()
        self.empty_home()
        self.assertEqual(len(list(self.trash.iterdir())), 2)

    def test_below_the_disk_floor_the_runner_deletes_before_it_goes_on(self):
        self.empty_home(free=149)
        self.assertEqual(list(self.trash.iterdir()), [])

    def test_a_home_that_cannot_be_renamed_is_deleted(self):
        self.trash.rmdir()
        self.empty_home()

    def test_waiting_files_count_as_used_disk(self):
        body = f'{function("free_gib")}\n{function("require_free_disk")}\nrequire_free_disk'
        self.assertEqual(self.run_script(body, free=150).returncode, 0)
        refused = self.run_script(body, free=149)
        self.assertEqual(refused.returncode, 1)
        self.assertIn("Only 149 GiB free; runner 4 waits", refused.stderr)

    def test_an_interrupted_delete_is_finished_by_the_next_run(self):
        self.empty_home()
        [batch] = self.trash.iterdir()
        (batch / ".hidden").unlink()
        self.delete_trash()
        self.delete_trash()
        self.assertEqual(list(self.trash.iterdir()), [])

    def test_the_deleter_does_not_follow_links(self):
        kept = self.root / "kept"
        kept.mkdir()
        (kept / "file").write_text("host")
        os.symlink(kept, self.home / "link")
        self.empty_home()
        self.delete_trash()
        self.assertTrue((kept / "file").exists())

    def test_one_low_priority_deleter_is_started_whenever_files_wait(self):
        for line in ("Type=oneshot", "Nice=19", "IOSchedulingClass=idle", "StartLimitIntervalSec=0"):
            self.assertIn(line, UNIT)
        for line in (f"DirectoryNotEmpty={TRASH}", "MakeDirectory=yes", "DirectoryMode=0700", "WantedBy=multi-user.target"):
            self.assertIn(line, PATH_UNIT)
        self.assertRegex(INSTALLER, r"systemctl enable --now .*honua-gate-runner-trash\.path")

    def test_the_shared_part_of_the_runner_belongs_to_root(self):
        self.assertIn("ln -s /opt/actions-runner/externals", function("restore_pristine_home"))
        self.assertLess(INSTALLER.index("chown -R root:root /opt/actions-runner"),
                        INSTALLER.rindex("systemctl enable --now --no-block"))


if __name__ == "__main__":
    unittest.main()
