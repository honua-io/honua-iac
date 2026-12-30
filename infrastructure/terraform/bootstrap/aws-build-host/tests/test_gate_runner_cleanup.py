"""Check cleanup boundaries; opt-in integration uses isolated transient systemd units."""

import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
import unittest
import uuid


INSTALLER = Path(__file__).resolve().parents[1] / "install-gate-runner.sh"


def cleanup_function():
    return re.search(r"^end_previous_job\(\) \{.*\}$", INSTALLER.read_text(), re.M).group(0)


def temporary_files_function():
    return re.search(r"^remove_temporary_files\(\) \{\n.*?^\}", INSTALLER.read_text(), re.M | re.S).group(0)


def unit_body(source, unit):
    return re.search(rf"cat > /etc/systemd/system/{re.escape(unit)} <<'SERVICE'\n(.*?)\nSERVICE", source, re.S).group(1)


class CleanupContractTests(unittest.TestCase):
    def test_cleanup_stops_only_the_rootless_manager(self):
        body = cleanup_function()
        self.assertIn('systemctl stop "honua-gate-user@${index}.service"', body)
        self.assertNotRegex(body, r"\b(?:pkill|killall)\b")
        self.assertNotIn('systemctl stop "user-${uid}.slice"', body)

    def test_complete_search_runs_before_registration_and_not_while_stopping(self):
        body = re.search(r"<<'PREPARE'\n(.*?)\nPREPARE\n", INSTALLER.read_text(), re.S).group(1)
        sequence = body.rsplit("\nend_previous_job\n", 1)[1]
        stop, start = sequence.split("exit 0; }\n", 1)
        self.assertIn("remove_temporary_files direct;", stop)
        self.assertNotIn("remove_temporary_files all", stop)
        self.assertLess(start.index("remove_temporary_files all\n"), start.index("honua-gate-runner-registration register"))

    def test_user_manager_stays_outside_logind(self):
        source = INSTALLER.read_text()
        unit = unit_body(source, "honua-gate-user@.service")
        self.assertIn("ExecStart=/usr/lib/systemd/systemd --user", unit)
        self.assertNotIn("PAMName", unit)
        self.assertNotIn("enable-linger", source)
        self.assertNotIn('systemctl start "user@', source)
        self.assertNotIn("loginctl", source)

    def test_both_process_owners_have_control_group_cleanup(self):
        source = INSTALLER.read_text()
        unit = unit_body(source, "honua-gate-runner@.service")
        self.assertIn("KillMode=control-group", unit)
        manager = unit_body(source, "honua-gate-user@.service")
        self.assertIn("KillMode=control-group", manager)
        self.assertIn("ExecStartPre=+/usr/local/sbin/honua-gate-runner-prepare %i", unit)
        self.assertIn("ExecStopPost=+/usr/local/sbin/honua-gate-runner-prepare %i --clean", unit)

    def test_prepare_is_replaced_atomically_for_running_jobs(self):
        source = INSTALLER.read_text()
        self.assertIn('mktemp /usr/local/sbin/.honua-gate-runner-prepare.XXXXXX', source)
        self.assertIn('mv -f "$prepare_file" /usr/local/sbin/honua-gate-runner-prepare', source)
        self.assertNotIn("cat > /usr/local/sbin/honua-gate-runner-prepare", source)


@unittest.skipUnless(os.environ.get("HONUA_SYSTEMD_CGROUP_TEST") == "1", "requires opt-in root systemd fixture")
class CleanupCgroupTests(unittest.TestCase):
    def setUp(self):
        self.assertEqual(os.geteuid(), 0, "run the opt-in fixture as root")
        self.root = Path(tempfile.mkdtemp(prefix="honua-cleanup-test-"))
        self.addCleanup(lambda: subprocess.run(["rm", "-rf", str(self.root)], check=True))
        self.root.chmod(0o755)
        self.prefix = "honua-cleanup-test-" + uuid.uuid4().hex
        self.account = "hcgt-" + self.prefix[-16:]
        subprocess.run(["useradd", "--system", "--no-create-home", "--user-group", self.account],
                       check=True, capture_output=True, timeout=10)
        self.addCleanup(lambda: subprocess.run(["userdel", self.account], check=True, capture_output=True, timeout=10))
        self.uid = int(subprocess.check_output(["id", "-u", self.account], text=True))
        self.units = {name: f"{self.prefix}-{name}.service" for name in ("manager", "runner", "foreign")}
        self.addCleanup(self.remove_units)
        self.script = self.root / "cleanup.sh"
        # Redirect only the manager's name. Process signals
        # and the service lifecycle use the real kernel/systemd and the real UID.
        self.script.write_text(f'''#!/bin/bash
set -euo pipefail
index=1
uid={self.uid}
user={self.uid}
systemctl() {{
  [[ "$*" == "stop honua-gate-user@${{index}}.service" ]] || return 91
  /usr/bin/systemctl stop {self.units['manager']}
}}
{cleanup_function()}
end_previous_job
''')
        self.script.chmod(0o700)

    def remove_units(self):
        subprocess.run(["systemctl", "stop", *self.units.values()], capture_output=True, timeout=30)
        subprocess.run(["systemctl", "reset-failed", *self.units.values()], capture_output=True, timeout=10)

    def start_unit(self, name):
        properties = [f"User={self.uid}", f"Group={self.uid}", "KillMode=control-group", "TimeoutStopSec=5"]
        if name == "runner":
            properties += [f"ExecStartPre=+{self.script}", f"ExecStopPost=+{self.script}"]
        command = ["systemd-run", "--quiet", "--unit=" + self.units[name]]
        for value in properties:
            command += ["--property=" + value]
        result = subprocess.run(command + ["/bin/sleep", "infinity"], capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        return self.pid(name)

    def pid(self, name):
        result = subprocess.run(["systemctl", "show", "--value", "-p", "MainPID", self.units[name]],
                                check=True, capture_output=True, text=True, timeout=10)
        return int(result.stdout.strip())

    def assert_running(self, pid):
        # systemd-executor publishes MainPID before it drops credentials and
        # execs the command. During that window /proc shows a root "(sleep)"
        # in uninterruptible exec, so wait for the service uid at rest.
        uid_pattern = rf"(?m)^Uid:\s+{self.uid}\s+{self.uid}\s"
        state_pattern = r"(?m)^State:\s+[SR]"
        deadline = time.monotonic() + 2
        status = ""
        while time.monotonic() < deadline:
            status = Path(f"/proc/{pid}/status").read_text()
            if re.search(uid_pattern, status) and re.search(state_pattern, status):
                return
            time.sleep(0.02)
        self.assertRegex(status, uid_pattern)
        self.assertRegex(status, state_pattern)

    def test_same_uid_foreign_cgroup_survives_start_and_stop(self):
        foreign = self.start_unit("foreign")
        previous_manager = self.start_unit("manager")
        runner = self.start_unit("runner")
        self.assert_running(foreign)
        self.assert_running(runner)
        self.assertFalse(Path(f"/proc/{previous_manager}").exists())
        next_manager = self.start_unit("manager")
        groups = [Path(f"/proc/{pid}/cgroup").read_text() for pid in (foreign, runner, next_manager)]
        self.assertEqual(len(set(groups)), 3)
        subprocess.run(["systemctl", "stop", self.units["runner"]], check=True, capture_output=True, timeout=15)
        self.assertFalse(Path(f"/proc/{runner}").exists())
        self.assertFalse(Path(f"/proc/{next_manager}").exists())
        self.assert_running(foreign)


@unittest.skipUnless(os.environ.get("HONUA_SYSTEMD_CGROUP_TEST") == "1", "requires root to create accounts")
class TemporaryFileTests(unittest.TestCase):
    """Real accounts in a scratch tree; the numeric IDs lie outside the ranges that useradd assigns."""

    RUNNER, OTHER, GROUP = 1_900_000_001, 1_900_000_002, 1_900_000_003
    SUB_START, SUB_COUNT = 1_950_000_000, 65_536

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="honua-temporary-files-test-"))
        self.addCleanup(lambda: subprocess.run(["rm", "-rf", str(self.root)], check=True))
        self.root.chmod(0o1777)
        self.state = Path(tempfile.mkdtemp(prefix="honua-search-state-test-"))
        self.addCleanup(lambda: subprocess.run(["rm", "-rf", str(self.state)], check=True))

    def searched(self, seconds_ago):
        """Pretend that the runner's last search began at this time, before its job."""
        (self.state / "searched-7").touch()
        os.utime(self.state / "searched-7", (time.time() - seconds_ago,) * 2)

    def directory(self, path, owner, mode=0o755, group=None):
        target = self.root / path
        target.mkdir()
        os.chown(target, owner, group or owner)
        target.chmod(mode)

    def file(self, path, owner):
        (self.root / path).touch()
        os.chown(self.root / path, owner, owner)

    def leave_files(self):
        self.directory("own", self.RUNNER)
        self.file("own/file", self.RUNNER)
        self.file("own/container", self.SUB_START + self.SUB_COUNT - 1)
        self.file("container", self.SUB_START)
        self.directory("lane", self.OTHER)
        self.file("lane/file", self.OTHER)
        for name, mode, group in (("sticky", 0o1777, None), ("open", 0o777, None), ("grouped", 0o770, self.GROUP)):
            self.directory(f"lane/{name}", self.OTHER, mode, group)
            self.file(f"lane/{name}/runner", self.RUNNER)
            self.file(f"lane/{name}/lane", self.OTHER)
        self.directory("lane/closed", self.OTHER, 0o777)
        self.file("lane/closed/runner", self.RUNNER)
        (self.root / "lane/closed").chmod(0o700)
        self.file("before-range", self.SUB_START - 1)
        self.file("after-range", self.SUB_START + self.SUB_COUNT)
        os.symlink(self.root / "lane", self.root / "link")
        os.chown(self.root / "link", self.RUNNER, self.RUNNER, follow_symlinks=False)

    def remove(self, scope):
        function = temporary_files_function().replace("/tmp /var/tmp /dev/shm", f'"{self.root}"').replace("/run/honua-gate-runner-searched-", f"{self.state}/searched-")
        script = f"""set -euo pipefail
user={self.RUNNER} index=7
grep() {{ echo "fixture:{self.SUB_START}:{self.SUB_COUNT}"; }}
{function}
remove_temporary_files {scope}"""
        subprocess.run(["/bin/bash", "-c", script], check=True, timeout=30)

    def owned_by_the_job(self):
        owners = {self.RUNNER, *range(self.SUB_START, self.SUB_START + self.SUB_COUNT)}
        return sorted(str(path.relative_to(self.root)) for path in self.root.rglob("*") if path.lstat().st_uid in owners)

    def test_nothing_of_the_job_is_left_before_the_next_one(self):
        self.leave_files()
        others = {path for path in self.root.rglob("*") if path.lstat().st_uid in
                  (self.OTHER, self.SUB_START - 1, self.SUB_START + self.SUB_COUNT)}
        self.remove("all")
        self.assertEqual(self.owned_by_the_job(), [])
        self.assertEqual({path for path in self.root.rglob("*")}, others)

    def test_a_directory_closed_during_the_job_is_searched(self):
        self.searched(seconds_ago=60)
        self.leave_files()
        self.remove("all")
        self.assertEqual(self.owned_by_the_job(), [])

    def test_only_directories_closed_for_the_whole_job_are_skipped(self):
        self.leave_files()
        self.searched(seconds_ago=-60)
        self.remove("all")
        self.assertEqual(self.owned_by_the_job(), ["lane/closed/runner"])

    def test_a_search_records_when_it_began(self):
        before = time.time() - 1
        self.remove("all")
        self.assertGreaterEqual((self.state / "searched-7").stat().st_mtime, before)
        self.assertEqual([path.name for path in self.state.iterdir()], ["searched-7"])

    def test_the_stop_path_removes_what_lies_directly_in_the_shared_directory(self):
        self.leave_files()
        self.remove("direct")
        self.assertEqual(self.owned_by_the_job(), [f"lane/{name}/runner" for name in ("closed", "grouped", "open", "sticky")])
        self.assertTrue((self.root / "lane/file").exists())
        self.assertTrue((self.root / "after-range").exists())


if __name__ == "__main__":
    unittest.main()
