"""Tests for the TLS qualification receipt and exit status."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location(
    "probe_tls_hybrid", Path(__file__).with_name("probe-tls-hybrid.py")
)
PROBE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROBE)

HYBRID = "X25519MLKEM768"
CLASSICAL = "X25519"
HYBRID_OFFER = f"*{HYBRID}"
CLASSICAL_OFFER = f"*{CLASSICAL}"
MIXED_OFFER = f"{HYBRID_OFFER}:{CLASSICAL_OFFER}"


def handshake(group, return_code=0, transcript="Protocol version: TLSv1.3\nVerification: OK\n"):
    if group:
        transcript += f"Negotiated TLS1.3 group: {group}\n"
    return subprocess.CompletedProcess([], return_code, "", transcript)


class TlsHybridProbeTests(unittest.TestCase):
    def run_probe(self, mixed_result):
        responses = {
            HYBRID_OFFER: handshake(HYBRID),
            MIXED_OFFER: mixed_result,
            CLASSICAL_OFFER: handshake(CLASSICAL),
        }
        offers = []

        def run(command, **_):
            if command[1] == "version":
                return subprocess.CompletedProcess(command, 0, "OpenSSL 3.5.10\n", "")
            self.assertIn("-verify_return_error", command)
            self.assertIn("-tls1_3", command)
            for flag in ("-verify_hostname", "-servername"):
                self.assertEqual(command[command.index(flag) + 1], "test.example")
            offer = command[command.index("-groups") + 1]
            offers.append(offer)
            return responses[offer]

        command = ["probe", "--hop", "viewer", "--endpoint", "localhost:443", "--server-name", "test.example"]
        output = io.StringIO()
        with patch.object(sys, "argv", command), patch.object(PROBE.subprocess, "run", run):
            with contextlib.redirect_stdout(output):
                status = PROBE.main()
        self.assertEqual(offers, [HYBRID_OFFER, MIXED_OFFER, CLASSICAL_OFFER])
        return status, json.loads(output.getvalue())

    def test_records_actual_hybrid_selection(self):
        status, receipt = self.run_probe(handshake(HYBRID))
        self.assertEqual(status, 0)
        preference = receipt["hybrid_preference"]
        self.assertTrue(preference["qualified"])
        self.assertEqual(preference["offered_groups"], [HYBRID, CLASSICAL])
        self.assertEqual(preference["negotiated_group"], HYBRID)

    def test_classical_selection_fails_preference_with_compatibility_intact(self):
        status, receipt = self.run_probe(handshake(CLASSICAL))
        self.assertEqual(status, 1)
        self.assertTrue(receipt["hybrid"]["qualified"])
        self.assertTrue(receipt["classical_compatibility"]["qualified"])
        self.assertFalse(receipt["hybrid_preference"]["qualified"])
        self.assertEqual(receipt["hybrid_preference"]["negotiated_group"], CLASSICAL)

    def test_requires_actual_group_certificate_tls13_and_success(self):
        for result in (
            handshake(None),
            handshake(HYBRID, transcript="Protocol version: TLSv1.3\nVerification: hostname mismatch\n"),
            handshake(HYBRID, transcript="Protocol version: TLSv1.2\nVerification: OK\n"),
            handshake(HYBRID, return_code=1),
        ):
            with self.subTest(result=result):
                status, receipt = self.run_probe(result)
                self.assertEqual(status, 1)
                self.assertFalse(receipt["hybrid_preference"]["qualified"])


if __name__ == "__main__":
    unittest.main()
