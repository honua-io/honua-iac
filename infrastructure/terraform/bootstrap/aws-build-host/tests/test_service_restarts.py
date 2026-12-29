"""A package upgrade must not restart a service that holds a job."""

import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import MappingProxyType


ROOT = Path(__file__).resolve().parents[1]
RUNNERS = (ROOT / "install-gate-runner.sh").read_text()
QUIET_WINDOW = (ROOT / "install-quiet-window.sh").read_text()
HOLD = "/run/honua-quiet-window.hold"
WINDOW_TIMER = "/etc/systemd/system/timers.target.wants/honua-quiet-window-drain.timer"
# needrestart evaluates each conf.d file as Perl, then restarts a service unless a pattern
# that matches its name maps to 0.
RESTARTED = r"""
our %nrconf;
$nrconf{override_rc}{qr(^docker)} = 0;  # Ubuntu's default, set before conf.d is read
eval do { local (@ARGV, $/) = shift; <> }; die $@ if $@;
for my $service (@ARGV) {
  my $restart = 1;
  for (keys %{$nrconf{override_rc}}) { $restart = $nrconf{override_rc}{$_} if $service =~ /$_/ }
  print "$service\n" if $restart;
}
"""


def heredoc(source, path):
    return re.search(rf"^cat > {re.escape(path)} <<'(\w+)'\n(.*?)\n\1$", source, re.M | re.S).group(2) + "\n"


DOCKER_QUERIES = {"docker": "ps -q", "pgrep": "-x docker|docker-buildx|docker-compose"}


@unittest.skipUnless(shutil.which("perl"), "needrestart configuration is Perl")
class ServiceRestartTests(unittest.TestCase):
    def restarted(self, services, in_quiet_window, docker_activity=MappingProxyType({}), window_enabled=True):
        with tempfile.TemporaryDirectory() as directory:
            hold = Path(directory) / "hold"
            if in_quiet_window:
                hold.touch()
            timer = Path(directory) / "timer"
            if window_enabled:
                timer.touch()
            config = Path(directory) / "honua.conf"
            text = heredoc(RUNNERS, "/etc/needrestart/conf.d/honua.conf")
            self.assertEqual(text.count(HOLD), 1)
            self.assertEqual(text.count(WINDOW_TIMER), 1)
            config.write_text(text.replace(HOLD, str(hold)).replace(WINDOW_TIMER, str(timer)))
            for command, arguments in DOCKER_QUERIES.items():
                stub = Path(directory) / command
                outcome = docker_activity.get(command, "true")
                stub.write_text(f"#!/bin/sh\n[ \"$*\" = '{arguments}' ] || {{ echo unexpected; exit; }}\n{outcome}\n")
                stub.chmod(0o755)
            result = subprocess.run(["perl", "-e", RESTARTED, str(config), *services],
                                    capture_output=True, text=True, check=True, timeout=10,
                                    env={**os.environ, "PATH": f"{directory}:{os.environ['PATH']}"})
        return result.stdout.split()

    def installed_services(self):
        units = re.findall(r"/etc/systemd/system/(honua-[^/\s\"]+\.service)[\s\"]", RUNNERS + QUIET_WINDOW)
        return sorted({unit.replace("@.service", "@20.service").replace("${phase}", "drain") for unit in units})

    def test_an_upgrade_never_restarts_a_service_of_ours(self):
        services = self.installed_services()
        for expected in ("honua-gate-runner@20.service", "honua-gate-user@20.service"):
            self.assertIn(expected, services)
        for in_quiet_window in (False, True):
            with self.subTest(in_quiet_window=in_quiet_window):
                self.assertEqual(self.restarted(services, in_quiet_window), [])

    def test_docker_restarts_only_when_idle_in_the_quiet_window(self):
        services = ["docker.service", "containerd.service"]
        self.assertEqual(self.restarted(services, in_quiet_window=False), [])
        self.assertEqual(self.restarted(services, in_quiet_window=True), services)
        for activity in ({"docker": "echo 42"}, {"docker": "exit 1"}, {"pgrep": "echo 42"}):
            with self.subTest(activity=activity):
                self.assertEqual(self.restarted(services, in_quiet_window=True, docker_activity=activity), [])

    def test_without_a_quiet_window_docker_restarts_whenever_it_is_idle(self):
        services = ["docker.service", "containerd.service"]
        self.assertEqual(self.restarted(services, False, window_enabled=False), services)
        self.assertEqual(self.restarted(services, False, {"docker": "echo 42"}, window_enabled=False), [])

    def test_other_services_still_restart_after_a_security_upgrade(self):
        services = ["ssh.service", "cron.service"]
        self.assertEqual(self.restarted(services, in_quiet_window=False), services)

    def test_the_hold_is_the_one_the_quiet_window_sets(self):
        self.assertIn(f"\nhold={HOLD}\n", QUIET_WINDOW)

    def test_upgrades_run_only_inside_the_quiet_window(self):
        timer = heredoc(QUIET_WINDOW, "/etc/systemd/system/apt-daily-upgrade.timer.d/quiet-window.conf")
        # The empty value drops Ubuntu's own schedule and its delay of up to an hour.
        self.assertEqual(re.findall(r"^OnCalendar=(.*)$", timer, re.M), ["", "*-*-* 13:05:00 UTC"])
        self.assertIn("\nRandomizedDelaySec=0\n", timer)
        opens, closes = re.search(r"HONUA_QUIET_START:-([\d:]+).*HONUA_QUIET_END:-([\d:]+)", QUIET_WINDOW).groups()
        self.assertTrue(opens < "13:05" < closes)
        self.assertLess(QUIET_WINDOW.index("apt-daily-upgrade.timer.d/quiet-window.conf"),
                        QUIET_WINDOW.index("systemctl restart apt-daily-upgrade.timer"))

    def test_the_restart_rule_precedes_every_package_install(self):
        self.assertLess(RUNNERS.index("/etc/needrestart/conf.d/honua.conf"),
                        re.search(r"apt_retry|apt-get", RUNNERS).start())


if __name__ == "__main__":
    unittest.main()
