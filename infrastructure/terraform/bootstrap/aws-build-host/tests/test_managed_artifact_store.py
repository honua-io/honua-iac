"""Exercise the host-local managed test artifact store prune logic and bootstrap wiring."""

import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
import unittest


MODULE = Path(__file__).resolve().parents[1]
INSTALLER = MODULE / "install-managed-artifact-store.sh"
TEXT = INSTALLER.read_text()


def heredoc(marker):
    return re.search(rf"<<'{marker}'\n(.*?)\n{marker}\n", TEXT, re.S).group(1)


class ManagedArtifactStoreTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.temp = Path(temp.name)
        self.root = self.temp / "store"
        (self.root / "blobs").mkdir(parents=True)
        (self.root / "runs").mkdir(parents=True)
        self.prune = self.temp / "prune.sh"
        self.prune.write_text(heredoc("PRUNE"))
        self.prune.chmod(0o755)
        self.config = self.temp / "gate-runner.json"
        self.config.write_text(json.dumps({
            "artifact_max_gib": 20,
            "artifact_retention_hours": 6,
        }))

    def run_prune(self, **overrides):
        env = {
            "PATH": os.environ["PATH"],
            "HONUA_MANAGED_ARTIFACT_LOCAL_STORE": str(self.root),
            "CFG": str(self.config),
            **{k: str(v) for k, v in overrides.items()},
        }
        return subprocess.run(
            ["/bin/bash", str(self.prune)],
            env=env,
            capture_output=True,
            text=True,
            timeout=15,
        )

    def write_blob(self, sha, size, age_seconds=0):
        blob = self.root / "blobs" / f"{sha}.tar.gz"
        blob.write_bytes(b"x" * size)
        mtime = time.time() - age_seconds
        os.utime(blob, (mtime, mtime))
        return blob

    def write_manifest(self, relative_path, sha, age_seconds=0):
        manifest = self.root / "runs" / f"{relative_path}.manifest.json"
        manifest.parent.mkdir(parents=True, exist_ok=True)
        manifest.write_text(json.dumps({"archive_sha256": sha}))
        mtime = time.time() - age_seconds
        os.utime(manifest, (mtime, mtime))
        return manifest

    def test_prunes_expired_manifests_unreferenced_blobs_and_stale_temps(self):
        sha_live = "a" * 64
        sha_old_unreferenced = "b" * 64
        sha_old_referenced = "c" * 64
        live_blob = self.write_blob(sha_live, 100, age_seconds=60)
        live_manifest = self.write_manifest("101/1/managed-tests-1-core", sha_live, age_seconds=60)
        old_unref_blob = self.write_blob(sha_old_unreferenced, 100, age_seconds=7200)
        old_ref_blob = self.write_blob(sha_old_referenced, 100, age_seconds=7200)
        fresh_manifest = self.write_manifest("102/1/managed-tests-1-server", sha_old_referenced, age_seconds=30)
        expired_manifest = self.write_manifest("99/1/managed-tests-1-old", sha_old_unreferenced, age_seconds=7200)
        stale_tmp = self.root / "blobs" / f"{sha_live}.tar.gz.tmp.123.deadbeef"
        stale_tmp.write_bytes(b"partial")
        os.utime(stale_tmp, (time.time() - 3600, time.time() - 3600))
        fresh_tmp = self.root / "blobs" / f"{sha_live}.tar.gz.tmp.124.cafebabe"
        fresh_tmp.write_bytes(b"active")

        result = self.run_prune(MAX_AGE=3600, TMP_AGE=1800)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(live_blob.exists())
        self.assertTrue(live_manifest.exists())
        self.assertTrue(old_ref_blob.exists(), "blob still referenced by a fresh manifest must survive age prune")
        self.assertTrue(fresh_manifest.exists())
        self.assertFalse(expired_manifest.exists())
        self.assertFalse((self.root / "runs" / "99").exists(), "empty run directory should be pruned")
        self.assertFalse(old_unref_blob.exists())
        self.assertFalse(stale_tmp.exists())
        self.assertTrue(fresh_tmp.exists())

    def test_enforces_hard_quota_evicting_unreferenced_before_referenced_oldest_first(self):
        sha_unref_old = "1" * 64
        sha_unref_new = "2" * 64
        sha_ref_old = "3" * 64
        sha_ref_new = "4" * 64
        b1 = self.write_blob(sha_unref_old, 100, age_seconds=400)
        b2 = self.write_blob(sha_unref_new, 100, age_seconds=100)
        b3 = self.write_blob(sha_ref_old, 100, age_seconds=300)
        m3 = self.write_manifest("201/1/managed-tests-1-a", sha_ref_old, age_seconds=300)
        b4 = self.write_blob(sha_ref_new, 100, age_seconds=50)
        m4 = self.write_manifest("202/1/managed-tests-1-b", sha_ref_new, age_seconds=50)

        # Quota of 150 bytes must drop both unreferenced blobs AND the oldest referenced blob + its manifest.
        result = self.run_prune(MAX_BYTES=150, MAX_AGE=86400)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(b1.exists())
        self.assertFalse(b2.exists())
        self.assertFalse(b3.exists())
        self.assertFalse(m3.exists())
        self.assertFalse((self.root / "runs" / "201").exists())
        self.assertTrue(b4.exists())
        self.assertTrue(m4.exists())

    def test_refuses_symlinked_store_paths(self):
        target = self.temp / "elsewhere"
        target.mkdir()
        (self.root / "blobs").rmdir()
        (self.root / "blobs").symlink_to(target)

        result = self.run_prune()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("symlink", result.stderr)

    def test_wiring_and_hardening_contracts(self):
        runner = (MODULE / "install-gate-runner.sh").read_text()
        environment = re.search(r"<<'ENVIRONMENT'\n(.*?)\nENVIRONMENT\n", runner, re.S).group(1)
        self.assertIn("export HONUA_MANAGED_ARTIFACT_LOCAL_STORE=/var/lib/honua-managed-artifacts", environment)
        self.assertIn("[[ ! -w /var/lib/honua-managed-artifacts ]]", environment)
        self.assertIn('local.bootstrap_scripts["install-managed-artifact-store.sh"]', (MODULE / "gate-runner.tf").read_text())
        self.assertRegex((MODULE / "main.tf").read_text(), r'bootstrap_scripts = \{ for name in \[[^\]]*"install-managed-artifact-store\.sh"')
        self.assertIn("--gid 70101", TEXT)
        self.assertIn("ProtectSystem=strict", TEXT)
        self.assertIn("NoNewPrivileges=yes", TEXT)
        self.assertIn("KillMode=control-group", TEXT)

    def test_trunk_full_runners_are_never_members_of_the_store_group(self):
        self.config.write_text(json.dumps({"runners": [{"pool": pool} for pool in ("gate", "heavy", "trunk-full")]}))
        command = next(line for line in TEXT.splitlines() if line.startswith("gpasswd "))
        result = subprocess.run(
            ["/bin/bash", "-c", 'group=store; gpasswd() { printf "%s\\n" "$@"; }\n' +
             command.replace("/etc/honua-gate-runner.json", str(self.config))],
            capture_output=True, text=True, check=True, timeout=5)
        self.assertEqual(result.stdout.splitlines(), ["-M", "gate-runner-1,gate-runner-2", "store"])
        self.assertNotIn("usermod", TEXT)


if __name__ == "__main__":
    unittest.main()
