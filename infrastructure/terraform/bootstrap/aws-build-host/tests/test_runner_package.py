#!/usr/bin/env python3
"""The runner package that every job starts from is verified, complete and never reused from an old location."""
import hashlib
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile
import unittest

INSTALLER = (Path(__file__).resolve().parents[1] / "install-gate-runner.sh").read_text()
INSTALL = re.search(r'^runner_package="/opt.*?actions-runner/current$', INSTALLER, re.M | re.S).group(0)


class RunnerPackageTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        program = self.root / "source/bin/installdependencies.sh"
        program.parent.mkdir(parents=True)
        program.write_text("#!/bin/sh\n")
        program.chmod(0o755)
        self.archive = self.root / "archive.tar.gz"
        with tarfile.open(self.archive, "w:gz") as archive:
            archive.add(self.root / "source", arcname=".")
        self.checksum = hashlib.sha256(self.archive.read_bytes()).hexdigest()

    def install(self, version, checksum=None):
        script = (f'set -euo pipefail\ngate() {{ case "$1" in runner_version) echo {version};; *) echo {checksum or self.checksum};; esac; }}\n'
                  f'curl() {{ while [[ "$1" != -o ]]; do shift; done; echo x >> {self.root}/downloads; cp {self.archive} "$2"; }}\n{INSTALL}\n')
        return subprocess.run(["bash", "-c", script.replace("/opt/", f"{self.root}/opt/")],
                              capture_output=True, text=True, timeout=20)

    def test_a_new_version_leaves_the_running_one_in_place(self):
        packages = self.root / "opt/honua-actions-runner"
        self.assertEqual(self.install("1.0").returncode, 0)
        self.assertEqual((packages / "current").resolve().name, "1.0")
        self.assertEqual(self.install("2.0").returncode, 0)
        self.assertEqual((packages / "current").resolve().name, "2.0")
        self.assertTrue((packages / "1.0/bin").is_dir())
        self.assertEqual(self.install("2.0").returncode, 0)
        self.assertEqual((self.root / "downloads").read_text().count("x"), 2)
        self.assertEqual({entry.name for entry in packages.iterdir()}, {"1.0", "2.0", "current"})

    def test_a_wrong_checksum_installs_nothing(self):
        self.assertNotEqual(self.install("1.0", "0" * 64).returncode, 0)
        self.assertFalse((self.root / "opt/honua-actions-runner/1.0").exists())
        self.assertFalse((self.root / "opt/honua-actions-runner/current").exists())

    def test_files_belong_to_root_not_to_the_archive_owner(self):
        self.assertIn("tar --no-same-owner", INSTALL)
        self.assertNotRegex(INSTALLER, r"/opt/actions-runner\b")


if __name__ == "__main__":
    unittest.main()
