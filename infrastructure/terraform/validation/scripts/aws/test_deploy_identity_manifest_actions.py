"""Checks deploy-identity manifest discovery and action constraints."""
import importlib.util
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

path = Path(__file__).with_name("generate-deploy-identity-manifests.py")
spec = importlib.util.spec_from_file_location("deploy_identity_manifests", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class ResourceDiscoveryTests(unittest.TestCase):
    def discovered(self, source, version="5.21.0", root_uses_cache=False):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            modules = root / ".terraform" / "modules"
            child = modules / "vpc"
            child.mkdir(parents=True)
            registry = {"Key": "vpc", "Source": source, "Version": version, "Dir": ".terraform/modules/vpc"}
            (modules / "modules.json").write_text(json.dumps({"Modules": [registry]}))
            cache = 'resource "aws_elasticache_subnet_group" "example" {}'
            (child / "main.tf").write_text(cache + '\nresource "aws_subnet" "private" {}')
            if root_uses_cache:
                (root / "main.tf").write_text(cache)
            return module.module_resource_types(root)

    def test_verified_registry_vpc_skips_only_its_unused_cache_group(self):
        source = "registry.terraform.io/terraform-aws-modules/vpc/aws"
        self.assertEqual(self.discovered(source), {"aws_subnet"})
        self.assertIn("aws_elasticache_subnet_group", self.discovered(source, root_uses_cache=True))

    def test_other_sources_and_new_vpc_versions_require_review(self):
        source = "registry.terraform.io/terraform-aws-modules/vpc/aws"
        self.assertIn("aws_elasticache_subnet_group", self.discovered(source, "6.0.0"))
        self.assertIn("aws_elasticache_subnet_group", self.discovered("./other"))


class WildcardActionTests(unittest.TestCase):
    def test_checks_every_action_field(self):
        manifest = {
            "id": "test",
            "region_actions": ["ecs:Create*"],
            "global_actions": ["route53:Get?"],
            "iam_statements": [{"actions": ["iam:List*"]}],
            "simulate_allow": ["lambda:Get?"],
        }
        self.assertEqual(len(module.wildcard_action_problems(manifest)), 4)

    def test_rejects_malformed_actions(self):
        manifest = {"id": "test", "region_actions": ["ecs:", "ecs:Create_Cluster"],
                    "global_actions": [], "iam_statements": []}
        self.assertEqual(len(module.wildcard_action_problems(manifest)), 2)

    def test_accepts_exact_actions(self):
        manifest = {
            "id": "test",
            "region_actions": ["ecs:CreateCluster"],
            "global_actions": [],
            "iam_statements": [{"actions": ["iam:GetRole"]}],
        }
        self.assertEqual(module.wildcard_action_problems(manifest), [])


if __name__ == "__main__":
    unittest.main()
