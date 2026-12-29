#!/usr/bin/env python3
"""A runner number may move to another pool only while no runner is up."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

INSTALLER = Path(__file__).resolve().parents[1] / "install-gate-runner.sh"
CONFIG = "/etc/honua-gate-runner.json"


class RunnerRenumberingTests(unittest.TestCase):
    def install(self, old, new, runners_up):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / "config.json"
            layout = lambda pools: json.dumps({"runners": [{"pool": pool} for pool in pools]})
            if old is not None:
                config.write_text(layout(old))
            Path(f"{config}.new").write_text(layout(new))
            source = INSTALLER.read_text()
            script = source[source.index("gate_config="):source.index("\ngate() {")].replace(CONFIG, str(config))
            result = subprocess.run(
                ["bash", "-c", f"set -euo pipefail\nsystemctl() {{ return {0 if runners_up else 3}; }}\n{script}"],
                capture_output=True, text=True, timeout=10)
            installed = [runner["pool"] for runner in json.loads(config.read_text())["runners"]] if config.exists() else None
        return result, installed

    def test_renumbering_is_refused_while_a_runner_is_up(self):
        old, new = ["gate", "heavy", "short"], ["gate", "heavy", "heavy", "short"]
        result, installed = self.install(old, new, runners_up=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("honua-quiet-window drain", result.stderr)
        self.assertEqual(installed, old)

    def test_safe_changes_are_installed(self):
        for old, new, runners_up in (
            (None, ["gate"], False),
            (["gate", "heavy", "short"], ["gate", "heavy", "heavy", "short"], False),
            (["gate", "short"], ["gate", "short", "short"], True),
        ):
            with self.subTest(old=old, new=new):
                result, installed = self.install(old, new, runners_up)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(installed, new)


if __name__ == "__main__":
    unittest.main()
