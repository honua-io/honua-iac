#!/usr/bin/env python3
"""Read infrastructure/terraform/bootstrap/drift-roots.json for the bootstrap drift plan.

Usage:
  scripts/bootstrap-drift-roots.py --check                 # every bootstrap root is listed, nothing else
  scripts/bootstrap-drift-roots.py --matrix                # JSON matrix: [{"root", "applied", "operator"}]
  scripts/bootstrap-drift-roots.py --operator-roots        # roots planned by scripts/bootstrap-drift-operator.sh
  scripts/bootstrap-drift-roots.py --get ROOT KEY          # one field (JSON unless a string)
  scripts/bootstrap-drift-roots.py --tfvars ROOT ACCOUNT BUCKET   # the root's inputs as tfvars JSON
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
BOOTSTRAP = REPO / "infrastructure" / "terraform" / "bootstrap"
MANIFEST = BOOTSTRAP / "drift-roots.json"


def load_manifest(path: Path = MANIFEST) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def root_dirs(base: Path = BOOTSTRAP) -> list[str]:
    return sorted(p.name for p in base.iterdir() if p.is_dir() and any(p.glob("*.tf")))


def declared_variables(root: Path) -> set[str]:
    return {name for path in root.glob("*.tf")
            for name in re.findall(r'^variable\s+"([^"]+)"', path.read_text(encoding="utf-8"), re.MULTILINE)}


def required_variables(root: Path) -> set[str]:
    """Declared without a default. A block ends on its own line, or with a brace in the first column."""
    block = re.compile(r'^variable\s+"([^"]+)"\s*\{(?:([^\n]*)\}[ \t]*$|(.*?)^\})', re.MULTILINE | re.DOTALL)
    return {name for path in root.glob("*.tf")
            for name, line, body in block.findall(path.read_text(encoding="utf-8"))
            if not re.search(r"(?:^|\{)\s*default\s*=", line or body, re.MULTILINE)}


def missing_inputs_problems(name: str, operator: dict, root: Path) -> list[str]:
    """A root without an SSM parameter runs on its defaults, so each of its inputs needs one."""
    if operator.get("tfvars_parameter", "") is not None:
        return []
    values = operator.get("vars", {})
    missing = sorted(required_variables(root) - set(values if isinstance(values, dict) else {}))
    return [f"{name}: tfvars_parameter is null, but the root requires {', '.join(missing)}"] if missing else []


def is_plain_value(value) -> bool:
    """One line only: the drift script passes one Terraform argument per line, so a second line would be a flag."""
    return isinstance(value, (bool, int, float)) or isinstance(value, str) and value.isprintable()


def operator_vars_problems(name: str, operator: dict, root: Path) -> list[str]:
    values = operator.get("vars", {})
    if not isinstance(values, dict):
        return [f"{name}: operator.vars must be an object"]
    declared = declared_variables(root)
    found = [f"{name}: operator.vars sets {key!r}, which the root does not declare" for key in values if key not in declared]
    return found + [f"{name}: operator.vars {key!r} must be true, false, a number or a one-line string"
                    for key, value in values.items() if not is_plain_value(value)]


def names_its_inputs(operator: dict) -> bool:
    """Null says that the root runs on its defaults; a missing name is a mistake."""
    parameter = operator.get("tfvars_parameter", "")
    return parameter is None or str(parameter).startswith("/")


def problems(manifest: dict, base: Path = BOOTSTRAP) -> list[str]:
    found = []
    present = root_dirs(base)
    for name in present:
        if name not in manifest["roots"]:
            found.append(f"bootstrap/{name} is a Terraform root but drift-roots.json does not list it")
    for name, entry in manifest["roots"].items():
        if name not in present:
            found.append(f"drift-roots.json lists {name}, which is not a root under bootstrap/")
        if not entry.get("state_key", "").startswith(manifest["state_key_prefix"]):
            found.append(f"{name}: state_key must sit under {manifest['state_key_prefix']} (the drift role reads only that prefix)")
        operator = entry.get("operator")
        if operator is not None:
            if not entry.get("applied") or "vars" in entry:
                found.append(f"{name}: an operator root is applied and takes its inputs from SSM, not vars")
            if not (isinstance(operator, dict) and names_its_inputs(operator) and operator.get("region")):
                found.append(f"{name}: operator needs tfvars_parameter (an SSM name, or null for the defaults) and region")
            if isinstance(operator, dict):
                found += operator_vars_problems(name, operator, base / name)
                found += missing_inputs_problems(name, operator, base / name)
        elif entry.get("applied") and not isinstance(entry.get("vars"), dict):
            found.append(f"{name}: applied roots need a vars object (may be empty)")
    return found


def render(value, account: str, bucket: str):
    if isinstance(value, str):
        return value.replace("{account_id}", account).replace("{state_bucket}", bucket)
    if isinstance(value, list):
        return [render(v, account, bucket) for v in value]
    if isinstance(value, dict):
        return {k: render(v, account, bucket) for k, v in value.items()}
    return value


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--check", action="store_true")
    group.add_argument("--matrix", action="store_true")
    group.add_argument("--operator-roots", action="store_true")
    group.add_argument("--get", nargs=2, metavar=("ROOT", "KEY"))
    group.add_argument("--tfvars", nargs=3, metavar=("ROOT", "ACCOUNT", "BUCKET"))
    args = parser.parse_args()
    manifest = load_manifest()

    issues = problems(manifest)
    if issues:
        for issue in issues:
            print(f"::error::{issue}", file=sys.stderr)
        return 1
    if args.check:
        print("drift-roots.json covers: " + ", ".join(root_dirs()))
    elif args.matrix:
        print(json.dumps([
            {"root": n, "applied": bool(e.get("applied")), "operator": "operator" in e}
            for n, e in sorted(manifest["roots"].items())
        ]))
    elif args.operator_roots:
        print("\n".join(n for n, e in sorted(manifest["roots"].items()) if "operator" in e))
    elif args.get:
        value = manifest["roots"][args.get[0]].get(args.get[1], "")
        print(value if isinstance(value, str) else json.dumps(value))
    else:
        root, account, bucket = args.tfvars
        if not re.fullmatch(r"[0-9]{12}", account):
            print("ACCOUNT must be a 12-digit AWS account id", file=sys.stderr)
            return 1
        print(json.dumps(render(manifest["roots"][root].get("vars", {}), account, bucket), indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
