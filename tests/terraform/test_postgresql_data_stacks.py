"""Fresh data stacks allocate PostgreSQL and expose only its connection details."""

import re
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2] / "infrastructure/terraform"


class PostgresqlDataStacks(unittest.TestCase):
    def test_data_modules_and_examples_have_no_cache_resources_or_outputs(self):
        for provider in ("aws-data", "azure-data"):
            for directory in ("modules", "examples"):
                with self.subTest(provider=provider, directory=directory):
                    files = (ROOT / directory / provider).glob("*.tf")
                    source = "\n".join(path.read_text() for path in files)
                    retired = re.findall(
                        r'^(?:resource "(?:aws_elasticache_[^"]+|azurerm_redis_cache)"|output "redis_[^"]+")',
                        source, re.MULTILINE,
                    )
                    self.assertEqual(retired, [])

    def test_azure_reuses_postgres_alone_and_persists_only_its_settings(self):
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run([
                "bash", "-ceu", """
                    source "$1"
                    log_info() { :; }
                    log_warn() { :; }
                    DATA_CACHE_FILE="$2/reuse.env"
                    DATA_CACHE_FORMAT=v2-base64
                    FORCE_NEW_DATA_INFRA=false
                    EXISTING_DB_FQDN=db.example
                    EXISTING_DB_RESOURCE_GROUP=rg
                    EXISTING_DB_CONNECTION_STRING='Host=db.example;Database=honua'
                    has_existing_data_inputs
                    configure_data_stack_mode
                    [[ "$AUTO_PROVISION_DATA_STACK" == false ]]
                    persist_data_reuse_cache
                    ! grep -qi redis "$DATA_CACHE_FILE" || exit 1
                    EXISTING_DB_CONNECTION_STRING=
                    configure_data_stack_mode
                    [[ "$AUTO_PROVISION_DATA_STACK" == true ]]
                """, "data-stack-test", str(ROOT / "validation/scripts/azure/lib/config.sh"), tmp,
            ], check=True)
