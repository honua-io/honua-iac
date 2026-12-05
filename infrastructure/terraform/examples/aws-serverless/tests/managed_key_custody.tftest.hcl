# Verify the retained KMS keys and the independent audit-chain secret in the deployment contract.


mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["us-east-1a", "us-east-1b", "us-east-1c"]
    }
  }

  mock_data "aws_region" {
    defaults = {
      id     = "us-east-1"
      name   = "us-east-1"
      region = "us-east-1"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
      arn        = "arn:aws:iam::123456789012:user/terraform-test"
      user_id    = "AIDATEST"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      dns_suffix         = "amazonaws.com"
      id                 = "aws"
      partition          = "aws"
      reverse_dns_prefix = "com.amazonaws"
    }
  }

  mock_data "aws_ecr_repository" {
    defaults = {
      arn            = "arn:aws:ecr:us-east-1:123456789012:repository/honua-server"
      registry_id    = "123456789012"
      repository_url = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-server"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json          = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
      minified_json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::123456789012:policy/honua-test"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/honua-test"
    }
  }

  mock_resource "aws_batch_compute_environment" {
    defaults = {
      arn = "arn:aws:batch:us-east-1:123456789012:compute-environment/honua-mock"
    }
  }

  mock_resource "aws_batch_job_queue" {
    defaults = {
      arn = "arn:aws:batch:us-east-1:123456789012:job-queue/honua-mock"
    }
  }

  mock_resource "aws_batch_job_definition" {
    defaults = {
      arn = "arn:aws:batch:us-east-1:123456789012:job-definition/honua-mock:1"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-east-1:123456789012:log-group:honua-mock:*"
    }
  }

  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      arn           = "arn:aws:apigateway:us-east-1::/apis/abcdefghij"
      execution_arn = "arn:aws:execute-api:us-east-1:123456789012:abcdefghij"
    }
  }

  mock_resource "aws_secretsmanager_secret" {
    defaults = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-mock-AbCdEf"
    }
  }
}

mock_provider "random" {}
mock_provider "null" {}

variables {
  managed_key_custody = {
    key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000001"
    connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
  }
  # Recommended in Production; unset only plans with a check warning.
  audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123"

  honua_image_uri      = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  honua_admin_password = "Synthetic-Terraform-Test-Admin-4721!aA1"
  # checkov:skip=CKV_SECRET_6: Synthetic test-only database password for mocked providers, not a credential.
  db_password    = "Synthetic-Terraform-Test-Db-4721aA1"
  enable_postgis = false
}

run "fresh_install_custody" {
  command = apply
  assert {
    condition = (
      output.deploy_contract.key_custody.provider == "aws-kms" &&
      output.deploy_contract.key_custody.key_ring_key_arn == var.managed_key_custody.key_ring_key_arn &&
      output.deploy_contract.key_custody.connection_key_arn == var.managed_key_custody.connection_key_arn &&
      !contains(keys(output.deploy_contract.secret_refs), "operation_key_ring_certificate") &&
      !contains(keys(output.deploy_contract.secret_refs), "redis_connection") &&
      output.deployment_contract.dependencies.cache.kind == "none" &&
      !output.deployment_contract.dependencies.cache.enabled &&
      output.deployment_contract.dependencies.cache.secret_ref == null
    )
    error_message = "The deployed application requires both retained KMS wrapping keys."
  }
}

run "reject_alias" {
  command = plan
  variables {
    managed_key_custody = {
      key_ring_key_arn   = "alias/replace"
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
    }
  }
  expect_failures = [var.managed_key_custody]
}

run "reject_shared" {
  command = plan
  variables {
    managed_key_custody = {
      key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
    }
  }
  expect_failures = [var.managed_key_custody]
}

run "deploy_contract_lists_the_audit_chain_key" {
  command = apply

  variables {
    audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123"
  }

  assert {
    condition     = output.deploy_contract.secret_refs["audit_chain_key"] == "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123"
    error_message = "The deploy contract must advertise the operator-owned audit-chain key."
  }
}

run "reject_redis_enabled" {
  command = plan
  variables { redis_enabled = true }
  expect_failures = [var.redis_enabled]
}

run "reject_redis_connection_string" {
  command = plan
  variables { redis_connection_string = "redis.example.internal:6379,ssl=true" }
  expect_failures = [var.redis_connection_string]
}

run "reject_redis_connection_cidrs" {
  command = plan
  variables { redis_connection_cidrs = ["10.0.0.0/16"] }
  expect_failures = [var.redis_connection_cidrs]
}
