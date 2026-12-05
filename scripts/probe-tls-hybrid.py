#!/usr/bin/env python3
"""Record TLS 1.3 key exchange evidence for one controlled client hop."""

import argparse
import datetime
import json
import re
import subprocess

HYBRID_GROUP = "X25519MLKEM768"
CLASSICAL_GROUP = "X25519"


def run_probe(args, offered_groups, expected_group):
    evidence = {"offered_groups": list(offered_groups), "expected_group": expected_group}
    # Send an initial key share for each group to test selection without a retry.
    key_shares = ":".join(f"*{group}" for group in offered_groups)
    command = [
        args.openssl, "s_client", "-connect", args.endpoint, "-servername", args.server_name,
        "-verify_hostname", args.server_name, "-verify_return_error", "-tls1_3",
        "-groups", key_shares, "-brief",
    ]
    if args.ca_file:
        command.extend(("-CAfile", args.ca_file))
    if args.starttls:
        command.extend(("-starttls", args.starttls))
    try:
        result = subprocess.run(command, input="", capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired) as error:
        return {**evidence, "qualified": False, "error": type(error).__name__}
    transcript = result.stdout + result.stderr
    protocol = re.search(r"^Protocol version:\s*(\S+)", transcript, re.MULTILINE)
    negotiated = re.search(
        r"^(?:Negotiated TLS1\.3 group|Server Temp Key|Peer Temp Key):\s*([^,\s]+)", transcript, re.MULTILINE
    )
    verified = bool(re.search(r"^Verification:\s*OK\s*$", transcript, re.MULTILINE))
    protocol = protocol[1] if protocol else None
    negotiated = negotiated[1] if negotiated else None
    return {
        **evidence, "tls_version": protocol, "negotiated_group": negotiated,
        "certificate_verified": verified, "exit_code": result.returncode,
        "qualified": result.returncode == 0 and verified and protocol == "TLSv1.3" and negotiated == expected_group,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hop", required=True, help="Identifier of the client and TLS terminator.")
    parser.add_argument("--endpoint", required=True, help="TLS endpoint as host:port.")
    parser.add_argument("--server-name", required=True, help="Verified certificate DNS name and SNI.")
    parser.add_argument("--ca-file", help="Custom trust anchor for this hop.")
    parser.add_argument("--starttls", choices=["postgres"], help="Use Postgres TLS negotiation.")
    parser.add_argument("--openssl", default="openssl", help="Path to OpenSSL 3.5 or newer.")
    args = parser.parse_args()
    checks = {
        "hybrid": run_probe(args, (HYBRID_GROUP,), HYBRID_GROUP),
        "hybrid_preference": run_probe(args, (HYBRID_GROUP, CLASSICAL_GROUP), HYBRID_GROUP),
        "classical_compatibility": run_probe(args, (CLASSICAL_GROUP,), CLASSICAL_GROUP),
    }
    evidence = {
        "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "hop": args.hop,
        "endpoint": args.endpoint,
        "server_name": args.server_name,
        **checks,
    }
    try:
        evidence["openssl"] = subprocess.run(
            [args.openssl, "version"], capture_output=True, text=True, timeout=5, check=True
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        evidence["openssl"] = None
    print(json.dumps(evidence, indent=2))
    return 0 if all(check["qualified"] for check in checks.values()) else 1


if __name__ == "__main__":
    raise SystemExit(main())
