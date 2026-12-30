"""The AWS CLI that jobs and services use is the pinned official bundle, verified before it runs."""
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
import zipfile

MODULE = Path(__file__).resolve().parents[1]
INSTALLER = (MODULE / "install-gate-runner.sh").read_text()
INSTALL = re.search(r"^install_aws_cli\(\) \{.*?\|\| install_aws_cli$", INSTALLER, re.M | re.S).group(0)
BUNDLE_INSTALLER = """#!/bin/bash
set -e
target=ROOT/usr/local/aws-cli/v2/VERSION
mkdir -p "$target" ROOT/usr/local/bin
touch "$target/aws"
ln -sfn "$target/aws" ROOT/usr/local/bin/aws
"""


class AwsCliTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def install(self, version, checksum=None):
        bundle = self.root / f"{version}.zip"
        with zipfile.ZipFile(bundle, "w") as archive:
            entry = zipfile.ZipInfo("aws/install")
            entry.create_system, entry.external_attr = 3, 0o755 << 16
            archive.writestr(entry, BUNDLE_INSTALLER.replace("ROOT", str(self.root)).replace("VERSION", version))
        checksum = checksum or hashlib.sha256(bundle.read_bytes()).hexdigest()
        script = (f'set -euo pipefail\ngate() {{ case "$1" in aws_cli_version) echo {version};; *) echo {checksum};; esac; }}\n'
                  f'curl() {{ while [[ "$1" != -o ]]; do shift; done; echo x >> {self.root}/downloads; cp {bundle} "$2"; }}\n{INSTALL}\n')
        return subprocess.run(["bash", "-c", script.replace("/usr/local/", f"{self.root}/usr/local/")],
                              capture_output=True, text=True, timeout=20)

    def installed(self):
        return (self.root / "usr/local/bin/aws").resolve().parent.name

    def test_each_version_is_downloaded_once(self):
        for version in ("2.0", "2.0", "2.1"):
            result = self.install(version)
            self.assertEqual((result.returncode, self.installed()), (0, version), result.stderr)
        self.assertEqual((self.root / "downloads").read_text().count("x"), 2)

    def test_a_wrong_checksum_runs_nothing_from_the_bundle(self):
        self.assertNotEqual(self.install("2.0", "0" * 64).returncode, 0)
        self.assertFalse((self.root / "usr").exists())

    def test_the_check_before_registration_has_the_restrictions_of_a_job(self):
        check = re.search(r"^check_prerequisites\(\) \{.*?^\}", INSTALLER, re.M | re.S).group(0)
        self.assertRegex(check, r"setpriv [^\n]*--no-new-privs")


class PackageVersionsTests(unittest.TestCase):
    def test_every_root_with_the_installer_supplies_the_versions_it_reads(self):
        needed = set(re.findall(r"\$\(gate (\w+_(?:version|sha256))\)", INSTALLER))
        self.assertEqual(needed, set(json.loads((MODULE / "gate-runner-packages.json").read_text())))
        roots = {}
        for file in MODULE.parent.glob("*/*.tf"):
            roots[file.parent.name] = roots.get(file.parent.name, "") + file.read_text()
        with_installer = {name: text for name, text in roots.items() if '"install-gate-runner.sh"' in text}
        self.assertLessEqual({"aws-build-host", "aws-light-runners"}, set(with_installer))
        for name, text in with_installer.items():
            with self.subTest(root=name):
                self.assertRegex(text, r"host_config += merge\(jsondecode\(file\(\"[^\"]*/gate-runner-packages\.json\"\)\), \{")


if __name__ == "__main__":
    unittest.main()
