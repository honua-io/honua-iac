"""Execute the production resource generator against per-slot configurations."""

import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import unittest


INSTALLER = Path(__file__).resolve().parents[1] / "install-gate-runner.sh"


class RunnerResourceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.config = self.root / "runners.json"
        self.config.write_text(json.dumps({"runners": [
            {"memory_max_gib": 5, "cpu_quota_percent": 250},
            {"memory_max_gib": 16, "cpu_quota_percent": 800},
            {"memory_max_gib": 2, "cpu_quota_percent": 100},
        ]}))
        source = INSTALLER.read_text()
        match = re.search(r"(runner_resource_environment\(\) \{\n.*?\n\})", source, re.S)
        self.assertIsNotNone(match)
        self.generator = self.root / "resources.sh"
        self.generator.write_text("set -euo pipefail\n" + match.group(1) +
                                  '\nrunner_resource_environment "$1"\n')

    def resource_environment(self, index):
        result = subprocess.run(
            ["/bin/bash", str(self.generator), str(index)],
            env=dict(os.environ, gate_config=str(self.config)),
            capture_output=True, text=True, check=True, timeout=5,
        )
        section, assignment = result.stdout.strip().splitlines()
        self.assertEqual(section, "[Service]")
        return dict(item.split("=", 1) for item in shlex.split(assignment.removeprefix("Environment=")))

    def test_light_slot_reserves_memory_and_rounds_fractional_cpu_down(self):
        self.assertEqual(self.resource_environment(1), {"CODEQL_RAM": "3072", "CODEQL_THREADS": "2"})

    def test_each_slot_uses_its_own_configuration(self):
        self.assertEqual(self.resource_environment(2), {"CODEQL_RAM": "9830", "CODEQL_THREADS": "8"})
        self.assertEqual(self.resource_environment(3), {"CODEQL_RAM": "1228", "CODEQL_THREADS": "1"})

    def test_bootstrap_writes_budget_to_the_matching_runner_service(self):
        self.assertIn(
            'runner_resource_environment "$index" > "/etc/systemd/system/'
            'honua-gate-runner@${index}.service.d/55-codeql-resources.conf"',
            INSTALLER.read_text(),
        )

    def test_disabled_runners_are_installed_but_not_started(self):
        source = INSTALLER.read_text()
        loop = source[source.rindex('for index in $(seq 1 "$(gate runner_count)")'):]
        for disabled, expected in (({"disabled_runners": [2]}, ["enable 1", "disable 2", "enable 3"]),
                                   ({}, ["enable 1", "enable 2", "enable 3"])):
            self.config.write_text(json.dumps({"runner_count": 3, **disabled}))
            script = ('set -euo pipefail\ngate() { jq -r ".$1" "$gate_config"; }\n'
                      'systemctl() { local unit="${*: -1}"; unit="${unit#*@}"; echo "$1 ${unit%.service}"; }\n' + loop)
            result = subprocess.run(["/bin/bash", "-c", script], check=True, timeout=5, text=True, capture_output=True,
                                    env=dict(os.environ, gate_config=str(self.config)))
            self.assertEqual(result.stdout.split("\n")[:-1], expected)

    def test_a_host_with_threaded_cores_starts_fewer_heavy_runners(self):
        function = re.search(r"^start_fewer_heavy_runners_on_threaded_cores\(\) \{\n.*?^\}", INSTALLER.read_text(), re.M | re.S).group(0)
        for threads, expected in ((4, [3, 9]), (8, [2, 3, 9])):
            self.config.write_text(json.dumps({"disabled_runners": [3, 9], "disabled_runners_on_threaded_cores": [2, 3]}))
            script = (f"set -euo pipefail\nnproc() {{ echo {threads}; }}\n"
                      "lscpu() { echo '# comment'; for thread in 1 2; do printf '%s,0\\n' 0 1 2 3; done; }\n"
                      f"{function}\nstart_fewer_heavy_runners_on_threaded_cores \"$gate_config\"")
            subprocess.run(["/bin/bash", "-c", script], check=True, timeout=5, env=dict(os.environ, gate_config=str(self.config)))
            self.assertEqual(json.loads(self.config.read_text())["disabled_runners"], expected)

    def test_only_a_host_with_enough_memory_uses_the_large_limits(self):
        source = INSTALLER.read_text()
        function = re.search(r"^use_large_host_limits\(\) \{\n.*?^\}", source, re.M | re.S).group(0)
        self.assertLess(source.index('use_large_host_limits "$gate_config.new"'), source.index('mv -f "$gate_config.new" "$gate_config"'))
        small, large = {"memory": {"a": 1}, "trunk_full_pool": {"b": 1}}, {"memory": {"a": 2}, "trunk_full_pool": {"b": 2}}
        meminfo = self.root / "meminfo"
        for total_gib, extra, expected in ((247, True, small), (349, True, small), (350, True, large), (371, True, large), (371, False, small)):
            meminfo.write_text(f"MemTotal: {total_gib * 1048576 + 5} kB\nMemFree: 1 kB\n")
            self.config.write_text(json.dumps({**small, "kept": 7, "disabled_runners": [3], "disabled_runners_below_large_host": [9], **({"large_host": {"min_memory_gib": 350, **large}} if extra else {})}))
            subprocess.run(["/bin/bash", "-c", f"set -euo pipefail\n{function}\nuse_large_host_limits \"$gate_config\""], check=True, timeout=5,
                           env=dict(os.environ, gate_config=str(self.config), meminfo=str(meminfo)))
            result = json.loads(self.config.read_text())
            self.assertEqual({key: result[key] for key in small}, expected, total_gib)
            self.assertEqual(result["kept"], 7)
            self.assertEqual(result["disabled_runners"], [3] if expected is large else [3, 9])

    def test_pool_slices_have_their_limits_and_weight(self):
        pool = {"pool": "trunk-full", "memory_max_gib": 16, "cpu_quota_percent": 800}
        self.config.write_text(json.dumps({
            "runners": [{**pool, "pool": "heavy"}, pool, pool, {**pool, "pool": "short"}],
            "trunk_full_pool": {"cpu_quota_percent": 4800, "memory_max_gib": 48},
            "memory": {"user_slice_gib": 163, "lane_sessions_gib": 96, "lane_containers_gib": 24}}))
        source = INSTALLER.read_text()
        slice_name = re.search(r"runner_slice\(\) \{\n.*?\n\}", source, re.S).group(0)
        limits = source[source.index("limits='"):source.index('\nfor index in $(seq 1 "$(gate runner_count)")')]
        limits = limits.replace("/etc/systemd/system", str(self.root)).replace("/etc/docker", str(self.root)).replace("/run/sshd", str(self.root / "run")).replace("/usr/sbin/sshd", ":")
        loop_limits = re.search(r'  jq -r --argjson index "\$index" \\\n    "\.runners.*?50-gate-runner\.conf"\n', source, re.S).group(0)
        script = ('set -euo pipefail\ngate() { jq -r ".$1" "$gate_config"; }\ndocker() { :; }\nsystemctl() { [[ "$1" == show ]] && echo "1 hour ago" || echo "$*" >> "$ROOT/systemctl"; }\nid() { [[ "$2" == ubuntu ]] && echo 1000 || echo "100${2##*-}"; }\n' + slice_name + "\n" + limits +
                  '\nfor index in 1 2 3 4; do slice="$(runner_slice "$index")"; install -d "$ROOT/$slice.d"\n' +
                  loop_limits.replace("/etc/systemd/system", str(self.root)) + "done\n")
        subprocess.run(["/bin/bash", "-c", script], check=True, timeout=5,
                       env=dict(os.environ, gate_config=str(self.config), ROOT=str(self.root)))
        written = {str(path.relative_to(self.root)): path.read_text() for path in self.root.glob("*.slice.d/*")}
        runner_limits = "[Slice]\nCPUQuota=800%\nMemoryMax=16G\n"
        self.assertEqual(written, {
            "trunkfull.slice.d/50-pool.conf": "[Slice]\nCPUQuota=4800%\nMemoryMax=48G\nCPUWeight=50\nTasksMax=33%\n",
            "trunkfull-.slice.d/50-pool.conf": "[Slice]\nTasksMax=2%\n",
            "user.slice.d/50-build-host.conf": "[Slice]\nMemoryMax=163G\n",
            "user-1000.slice.d/50-build-host.conf": "[Slice]\nMemoryMax=96G\nCPUWeight=400\n",
            "lanedocker.slice.d/50-build-host.conf": "[Slice]\nMemoryMax=24G\nCPUWeight=50\n",
            "user-1001.slice.d/50-gate-runner.conf": runner_limits,
            "trunkfull-1002.slice.d/50-gate-runner.conf": runner_limits,
            "trunkfull-1003.slice.d/50-gate-runner.conf": runner_limits,
            "user-1004.slice.d/50-gate-runner.conf": runner_limits + "CPUWeight=25\n"})
        self.assertEqual(json.loads((self.root / "daemon.json").read_text()), {"cgroup-parent": "lanedocker.slice"})
        self.assertEqual((self.root / "systemctl").read_text().splitlines(), ["restart docker", "daemon-reload", "restart ssh"])
        self.assertEqual((self.root / "ssh.service.d/50-build-host.conf").read_text(), "[Service]\nOOMScoreAdjust=700\n")

    def test_ssh_restarts_only_for_a_new_setting_and_a_valid_configuration(self):
        source = INSTALLER.read_text()
        block = source[source.index("  ssh_setting="):source.index('\nfi\nfor index in $(seq 1 "$(gate runner_count)")')]
        block = block.replace("/etc/systemd/system", str(self.root)).replace("/run/sshd", str(self.root / "run")).replace("/usr/sbin/sshd", "check_ssh")
        calls, setting = self.root / "calls", self.root / "ssh.service.d/50-build-host.conf"
        restart = ["daemon-reload", "restart ssh"]
        # A run that a bad configuration or an interruption stopped before the restart leaves it to the next one.
        for started, valid, expected in (("1 hour ago", False, []), ("1 hour ago", True, restart), ("now + 1 minute", True, []), ("now + 1 minute", False, [])):
            calls.write_text("")
            subprocess.run(["/bin/bash", "-c", f'''set -euo pipefail
check_ssh() {{ {str(valid).lower()}; }}
systemctl() {{ if [[ "$1" == show ]]; then date -d "{started}"; else echo "$*" >> "{calls}"; fi; }}
{block}'''], timeout=5)
            self.assertEqual(setting.read_text(), "[Service]\nOOMScoreAdjust=700\n")
            self.assertEqual(calls.read_text().splitlines(), expected)

    def test_a_failed_adjustment_keeps_the_live_configuration(self):
        source = INSTALLER.read_text()
        adjust = source[source.index("use_large_host_limits() {"):source.index('\ngate() {')]
        self.assertIn('mv -f "$gate_config.new" "$gate_config"', adjust)
        self.config.write_text("live")
        for threads in (4, 8):
            for failing_call in (1, 2):
                Path(f"{self.config}.new").write_text(json.dumps({"disabled_runners_on_threaded_cores": [2]}))
                (self.root / "calls").unlink(missing_ok=True)
                script = (f"set -euo pipefail\nnproc() {{ echo {threads}; }}\nlscpu() {{ printf '%s,0\\n' 0 1 2 3; }}\n"
                          f'jq() {{ echo >> "$ROOT/calls"; (( $(wc -l < "$ROOT/calls") != FAILING + 1 )) && command jq "$@"; }}\n{adjust}')
                result = subprocess.run(["/bin/bash", "-c", script], capture_output=True, timeout=5,
                                        env=dict(os.environ, gate_config=str(self.config), ROOT=str(self.root), FAILING=str(failing_call)))
                fails = failing_call == 1 or threads == 8
                self.assertEqual(result.returncode != 0, fails, result.stderr)
                self.assertEqual(self.config.read_text() == "live", fails)
                self.config.write_text("live")

    def test_runner_and_its_docker_manager_join_the_same_slice(self):
        source = INSTALLER.read_text()
        self.assertIn('\nSlice=$(runner_slice "$1")\n', source)
        self.assertIn('slice="$(runner_slice "$index")"', source)
        self.assertIn("printf '[Service]\\nSlice=%s\\n' \"$slice\"", source)


if __name__ == "__main__":
    unittest.main()
