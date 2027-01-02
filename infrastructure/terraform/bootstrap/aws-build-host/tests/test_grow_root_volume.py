#!/usr/bin/env python3
"""Run the volume growth script with a recorded AWS CLI and SSH."""

from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = (Path(__file__).resolve().parents[1] / "grow-root-volume.sh").read_text()


class GrowRootVolumeTests(unittest.TestCase):
    def grow(self, *arguments, volume="1000 12000 1000", template="2000 16000 1500", modification="completed",
             filesystem="clean", jobs="0 5", instances="i-1", growpart=0, final_gib=1968,
             permission="DryRunOperation", after="optimizing", runners=None):
        with tempfile.TemporaryDirectory() as directory:
            calls, changed = Path(directory) / "calls", Path(directory) / "changed"
            calls.touch()
            stubs = f"""
export BUILD_REGION=test-region BUILD_HOST=192.0.2.1
sleep() {{ :; }}
aws() {{
  case "$*" in
    *"modify-volume --dry-run "*) echo "An error occurred ({permission}) for caller-name" >&2; return 254 ;;
    *"modify-volume "*) echo "$*" >> {calls}; touch {changed} ;;
    *describe-auto-scaling-groups*InService*) echo "{instances}" ;;
    *describe-auto-scaling-groups*LaunchTemplateId*) echo lt-1 ;;
    *describe-auto-scaling-groups*Version*) echo 24 ;;
    *describe-instances*) echo 192.0.2.1 ;;
    *describe-launch-template-versions*"--launch-template-id lt-1 --versions 24 "*) echo "{template}" ;;
    *describe-volumes-modifications*) if [[ -e {changed} ]]; then echo "{after}"; else echo "{modification}"; fi ;;
    *describe-volumes*VolumeId*) echo vol-1 ;;
    *describe-volumes*) if [[ -e {changed} ]]; then echo "{template} in-use"; else echo "{volume} in-use"; fi ;;
    *) echo "unexpected: $*" >&2; return 9 ;;
  esac
}}
ssh() {{
  case "${{!#}}" in
    *findmnt*) echo "/dev/nvme0n1p1 ext4" ;;
    *tune2fs*) echo "{filesystem}" ;;
    *Runner.Worker*) {f"echo '{jobs}'" if runners is None else self.host_shell(runners)} ;;
    *growpart*) echo "grow filesystem" >> {calls}; {self.host_shell(f"growpart() {{ return {growpart}; }}; resize2fs() {{ echo resized >> {calls}; }}")} ;;
    *df*) echo {final_gib} ;;
  esac
}}
"""
            result = subprocess.run(["/bin/bash", "-s", "--", *arguments], input=stubs + SCRIPT,
                                    capture_output=True, text=True, timeout=20)
            return result, calls.read_text().splitlines()

    @staticmethod
    def host_shell(functions):
        """The host's shell does not inherit the script's options."""
        return f"""( set +euo pipefail; {functions}; sudo() {{ "$@"; }}; eval "${{!#}}" )"""

    def test_jobs_are_counted_by_pool(self):
        runners = """jq() { printf '%s\\n' "1 gate" "2 heavy" "24 trunk-full" "25 trunk-full"; }; pgrep() { [ "$2" != gate-runner-25 ]; }"""
        result, _ = self.grow(runners=runners)
        self.assertIn("1 of the trunk full run, 2 others", result.stdout, result.stderr)

    def test_jobs_that_cannot_be_counted_stop_it(self):
        for runners in ("jq() { return 5; }", "jq() { echo '1 gate'; }; pgrep() { return 3; }", "jq() { :; }"):
            with self.subTest(runners=runners):
                result, calls = self.grow("--apply", runners=runners)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn("could not be counted", result.stderr)
                self.assertEqual(calls, [])

    def test_the_report_checks_permission_without_showing_the_caller(self):
        for arguments in ((), ("--apply",)):
            result, calls = self.grow(*arguments, permission="UnauthorizedOperation")
            self.assertEqual(result.returncode, 1)
            self.assertIn("may not modify the volume", result.stderr)
            self.assertNotIn("caller-name", result.stdout + result.stderr)
            self.assertEqual(calls, [])

    def test_without_apply_it_only_reports(self):
        result, calls = self.grow(jobs="3 7")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("would modify the volume, then grow", result.stdout)
        self.assertIn("running now: 3 of the trunk full run, 7 others", result.stdout)
        self.assertEqual(calls, [])

    def test_apply_uses_the_values_of_the_launch_template(self):
        result, calls = self.grow("--apply")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--volume-id vol-1 --size 2000 --iops 16000 --throughput 1500", calls[0])
        self.assertEqual(calls[1:], ["grow filesystem", "resized"])

    def test_a_rerun_finishes_the_filesystem_without_another_modification(self):
        for growpart in (0, 1):
            result, calls = self.grow("--apply", volume="2000 16000 1500", modification="optimizing", growpart=growpart)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(calls, ["grow filesystem", "resized"])

    def test_unsafe_states_change_nothing(self):
        for state, message in (
            ({"modification": "modifying"}, "in progress"), ({"modification": "optimizing"}, "in progress"),
            ({"filesystem": "not clean"}, "not clean"), ({"template": "500 16000 1500"}, "declares less"),
            ({"jobs": "2 0"}, "2 trunk full-run jobs"), ({"instances": "i-1 i-2"}, "exactly one"), ({"instances": "None"}, "exactly one"),
        ):
            with self.subTest(state=state):
                result, calls = self.grow("--apply", **state)
                self.assertEqual(result.returncode, 1)
                self.assertIn(message, result.stderr)
                self.assertEqual(calls, [])

    def test_failures_after_the_modification_are_reported(self):
        result, calls = self.grow("--apply", growpart=2)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("resized", calls)
        result, calls = self.grow("--apply", after="failed")
        self.assertEqual(result.returncode, 1)
        self.assertIn("modification failed", result.stderr)
        self.assertEqual(len(calls), 1)
        result, _ = self.grow("--apply", final_gib=968)
        self.assertEqual(result.returncode, 1)
        self.assertIn("does not fill the volume", result.stderr)


if __name__ == "__main__":
    unittest.main()
