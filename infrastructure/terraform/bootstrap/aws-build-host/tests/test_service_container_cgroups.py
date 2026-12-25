"""Check that each pool's rootless Docker gets a cgroup driver that works in the pool's slice."""

import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


INSTALLER = Path(__file__).resolve().parents[1] / "install-gate-runner.sh"
CGROUPFS = ["--exec-opt", "native.cgroupdriver=cgroupfs"]


class ServiceContainerCgroupTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.source = INSTALLER.read_text()

    def runner_slice(self, pool):
        config = self.root / "runners.json"
        config.write_text(json.dumps({"runners": [{"pool": pool}]}))
        function = re.search(r"^runner_slice\(\) \{\n.*?^\}", self.source, re.M | re.S).group(0)
        return subprocess.run(
            ["/bin/bash", "-c", "id() { echo 1001; }\n" + function + "\nrunner_slice 1"],
            env=dict(os.environ, gate_config=str(config)),
            capture_output=True, text=True, check=True, timeout=5,
        ).stdout.strip()

    def daemon_arguments(self, slice_name):
        """Run the daemon wrapper from the end of its network checks, inside the given slice."""
        cgroup = self.root / "cgroup"
        parent = slice_name.split("-")[0] + ".slice"
        cgroup.write_text(f"0::/{parent}/{slice_name}/honua-gate-user@1.service/app.slice/docker.service\n")
        wrapper = re.search(r"<<'DOCKERD'\n(.*?)\nDOCKERD\n", self.source, re.S).group(1)
        launch = wrapper.rsplit("\nfi\n", 1)[1]
        self.assertIn('exec /usr/bin/dockerd "$@"', launch)
        launch = launch.replace("/proc/self/cgroup", str(cgroup)).replace("exec /usr/bin/dockerd", "printf '%s\\n'")
        result = subprocess.run(["/bin/bash", "-euo", "pipefail", "-c", launch, "dockerd", "--debug"],
                                capture_output=True, text=True, check=True, timeout=5)
        return result.stdout.splitlines()

    def test_a_pool_outside_the_user_slice_does_not_use_the_systemd_driver(self):
        slice_name = self.runner_slice("trunk-full")
        self.assertEqual(slice_name, "trunkfull-1001.slice")
        self.assertEqual(self.daemon_arguments(slice_name), ["--debug", *CGROUPFS])

    def test_pools_in_the_user_slice_keep_the_default_driver(self):
        for pool in ("gate", "heavy", "light"):
            with self.subTest(pool=pool):
                slice_name = self.runner_slice(pool)
                self.assertEqual(slice_name, "user-1001.slice")
                self.assertEqual(self.daemon_arguments(slice_name), ["--debug"])


if __name__ == "__main__":
    unittest.main()
