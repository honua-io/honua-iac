#!/usr/bin/env python3
"""A lane command must not outlive its SSH client or run without limit."""
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
SOURCE = (HERE / "install-idle-stop.sh").read_text().split("<<'PYTHON'\n", 1)[1].split("\nPYTHON\n", 1)[0]
LANE = "bash -c source /etc/profile.d/dotnet.sh; cd /home/ubuntu/wt/lane-a/. &&  env dotnet test"


class LaneCommandReaperTests(unittest.TestCase):
    def stopped_sessions(self, *rows):
        namespace = {"__name__": "idle_stop"}
        exec(compile(SOURCE, "idle-stop", "exec"), namespace)
        killed = []

        def run(command, **_):
            if command[0] == "ps":
                return SimpleNamespace(stdout="".join(f"{row}\n" for row in rows))
            killed.append(command)

        with mock.patch.object(namespace["subprocess"], "run", run), mock.patch("builtins.print"):
            namespace["reap_lane_commands"]()
        self.assertTrue(all(command[:3] == ["pkill", "-KILL", "-s"] for command in killed))
        return [command[3] for command in killed]

    def test_a_command_whose_client_is_gone_is_stopped(self):
        self.assertEqual(self.stopped_sessions(f"  101     1   30 {LANE}", f"  102   900   30 {LANE}"), ["101"])

    def test_a_connected_command_is_stopped_after_six_hours(self):
        self.assertEqual(self.stopped_sessions(f"103 900 21600 {LANE}", f"104 900 21601 {LANE}"), ["104"])

    def test_other_processes_are_left_alone(self):
        self.assertEqual(self.stopped_sessions(
            "105 1 90000 /usr/bin/dotnet exec service.dll",
            "106 1 90000 /usr/lib/systemd/systemd --user",
            "107 1 90000 bash -c source /etc/profile.d/dotnet.sh; cd /srv/other && run",
            "108 101 90000 dotnet test"), [])

    def test_a_process_without_a_command_line_does_not_stop_the_check(self):
        self.assertEqual(self.stopped_sessions("109 1 30 ", f"110 1 30 {LANE}"), ["110"])


if __name__ == "__main__":
    unittest.main()
