"""Run the pool restart script with recorded commands instead of systemd and GitHub."""

import json
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "restart-idle-pool-runners.sh"
POOLS = ["gate", "heavy", "trunk-full", "trunk-full", "trunk-full"]


class RestartIdlePoolRunnersTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.calls = self.root / "calls"
        self.calls.touch()
        self.hold = self.root / "hold"
        (self.root / "runners.json").write_text(json.dumps({"runners": [{"pool": pool} for pool in POOLS]}))

    def restart(self, *arguments, working=(), refused=(), failing=""):
        source = SCRIPT.read_text()
        for path, replacement in (
            ("/etc/honua-gate-runner.json", self.root / "runners.json"),
            ("/run/honua-quiet-window.hold", self.hold),
            ("/run/honua-gate-runner-draining", self.root / "draining"),
            ("/usr/local/sbin/honua-gate-runner-registration", "registration"),
        ):
            self.assertIn(path, source)
            source = source.replace(path, str(replacement))
        stubs = f"""
systemctl() {{ echo "systemctl $*" >> "{self.calls}"; [[ "$*" != "{failing}" ]]; }}
registration() {{ echo "registration $*" >> "{self.calls}"; [[ " {' '.join(map(str, refused))} " != *" $2 "* ]]; }}
pgrep() {{ [[ " {' '.join(map(str, working))} " == *" ${{2##*-}} "* ]]; }}
"""
        return subprocess.run(["/bin/bash", "-s", *arguments], input=stubs + source,
                              capture_output=True, text=True, timeout=10)

    def recorded(self):
        return self.calls.read_text().splitlines()

    def test_only_the_pool_is_deregistered_and_then_restarted(self):
        result = self.restart()
        self.assertEqual(result.returncode, 0, result.stderr)
        units = [f"honua-gate-runner@{index}.service" for index in (3, 4, 5)]
        self.assertEqual(self.recorded(), [
            call for index, unit in zip((3, 4, 5), units)
            for call in (f"registration remove {index}", f"systemctl restart --no-block {unit}")
        ] + [f"systemctl start {unit}" for unit in units])

    def test_a_runner_github_refuses_to_remove_is_not_restarted(self):
        result = self.restart(refused=[4])
        self.assertEqual(result.returncode, 1)
        self.assertIn("restarted=3 5 skipped=4 failed=none", result.stdout)
        self.assertFalse([call for call in self.recorded() if "@4." in call])

    def test_a_failed_start_is_reported_after_the_other_runners(self):
        for command in ("restart --no-block", "start"):
            with self.subTest(command=command):
                result = self.restart(refused=[5], failing=f"{command} honua-gate-runner@3.service")
                self.assertEqual(result.returncode, 1)
                self.assertIn("restarted=4 skipped=5 failed=3", result.stdout)

    def test_a_runner_with_a_worker_is_left_registered(self):
        self.assertEqual(self.restart(working=[3, 4, 5]).returncode, 1)
        self.assertEqual(self.recorded(), [])

    def test_one_runner_can_be_selected(self):
        self.assertEqual(self.restart("5").returncode, 0)
        self.assertEqual(self.recorded()[0], "registration remove 5")
        self.assertFalse([call for call in self.recorded() if "@3." in call or "@4." in call])

    def test_a_runner_the_host_leaves_down_starts_only_when_named(self):
        (self.root / "runners.json").write_text(json.dumps({"runners": [{"pool": pool} for pool in POOLS], "disabled_runners": [2, 5]}))
        result = self.restart()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("restarted=3 4 skipped=none", result.stdout)
        self.assertFalse([call for call in self.recorded() if call.endswith(" 5") or "@5." in call])
        self.assertIn("restarted=5 ", self.restart("5").stdout)

    def test_a_runner_of_another_pool_is_rejected(self):
        self.assertEqual(self.restart("5", "2").returncode, 2)
        self.assertEqual(self.recorded(), [])

    def test_nothing_happens_during_the_quiet_window(self):
        self.hold.touch()
        self.assertEqual(self.restart().returncode, 1)
        self.assertEqual(self.recorded(), [])


if __name__ == "__main__":
    unittest.main()
