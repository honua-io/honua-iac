# AWS KMS Studio transcript signing and managed wrapping key contracts.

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

  # Control-plane event targets and schedules validate these ARNs in-provider.
  mock_resource "aws_lambda_function" {
    defaults = {
      arn = "arn:aws:lambda:us-east-1:123456789012:function:honua-mock"
    }
  }

  mock_resource "aws_cloudwatch_event_rule" {
    defaults = {
      arn = "arn:aws:events:us-east-1:123456789012:rule/honua-mock"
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
    key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/11111111-1111-1111-1111-111111111111"
    connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/22222222-2222-2222-2222-222222222222"
  }
  # Recommended in Production; unset only plans with a check warning.
  audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123"

  image          = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  admin_password = "Synthetic-Terraform-Test-Admin-4721!aA1"

  # ElastiCache validates the auth token in-provider and the random provider is
  # mocked here, so supply one explicitly instead of auto-generating it.
  redis_enabled    = false
  redis_auth_token = "aaaaAAAA1111&&&&aaaaAAAA1111&&&&"
}

# Synthetic references and mocked providers: no AWS calls or private seed reads.
run "aws_kms_signer_settings_and_permissions" {
  command = apply
  variables {
    transcript_signing = { key_id = "approved-model-key", key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000007" }
  }
  assert {
    condition = local.transcript_signing_environment == tomap({
      StudioAiProxy__TranscriptSigning__KeyId  = "approved-model-key"
      StudioAiProxy__TranscriptSigning__KeyArn = var.transcript_signing.key_arn
    })
    error_message = "The Studio server needs the public signer ID and exact key ARN."
  }
  assert {
    condition     = lookup(aws_lambda_function.this.environment[0].variables, "StudioAiProxy__TranscriptSigning__KeyArn", null) == var.transcript_signing.key_arn && !contains(keys(aws_lambda_function.this.environment[0].variables), "StudioAiProxy__TranscriptSigning__PrivateKeyReference")
    error_message = "The serving workload needs the ARN and must never be given a private key reference."
  }
  assert {
    condition = aws_iam_role_policy.transcript_signing[0].role == aws_iam_role.lambda.id && jsondecode(aws_iam_role_policy.transcript_signing[0].policy).Statement == [
      { Effect = "Allow", Action = ["kms:GetPublicKey"], Resource = [var.transcript_signing.key_arn] },
      { Effect = "Allow", Action = ["kms:Sign"], Resource = [var.transcript_signing.key_arn], Condition = { StringEquals = { "kms:SigningAlgorithm" = "ML_DSA_SHAKE_256" } } },
    ]
    error_message = "The workload role must only retrieve the public key and sign with the dedicated ML-DSA key."
  }
}

run "reject_signer_alias" {
  command = plan
  variables {
    transcript_signing = { key_id = "active", key_arn = "arn:aws:kms:us-east-1:123456789012:alias/signing" }
  }
  expect_failures = [var.transcript_signing]
}

run "reject_empty_signer_identity" {
  command = plan
  variables {
    transcript_signing = { key_id = "", key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000007" }
  }
  expect_failures = [var.transcript_signing]
}

run "reject_legacy_private_key_reference" {
  command = plan
  variables {
    additional_env = { StudioAiProxy__TranscriptSigning__PrivateKeyReference = "legacy" }
  }
  expect_failures = [terraform_data.transcript_signing_validation]
}

run "two_managed_keys_are_scoped_to_their_own_purpose" {
  command = apply
  variables {
    managed_key_custody = {
      key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000008"
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000009"
    }
  }
  assert {
    condition = (
      lookup(aws_lambda_function.this.environment[0].variables, "Operations__SecretChannel__KeyRingProvider", null) == "AwsKms" &&
      lookup(aws_lambda_function.this.environment[0].variables, "Operations__SecretChannel__AwsKmsKeyArn", null) == var.managed_key_custody.key_ring_key_arn &&
      lookup(aws_lambda_function.this.environment[0].variables, "Operations__SecretChannel__AwsKmsConnectionKeyArn", null) == var.managed_key_custody.connection_key_arn
    )
    error_message = "The serving workload must receive both distinct wrapping keys."
  }
  assert {
    condition = (
      aws_iam_role_policy.managed_key_custody.role == aws_iam_role.lambda.id &&
      { for statement in jsondecode(aws_iam_role_policy.managed_key_custody.policy).Statement :
        statement.Condition.StringEquals["kms:EncryptionContext:HonuaPurpose"] => statement.Resource[0]
        if toset(statement.Action) == toset(["kms:Encrypt", "kms:Decrypt"]) && length(statement.Resource) == 1 && statement.Effect == "Allow"
        } == {
        "Honua.Server.DataProtectionKeyRing.v1" = var.managed_key_custody.key_ring_key_arn
        "Honua.Server.SavedConnection.v1"       = var.managed_key_custody.connection_key_arn
      }
    )
    error_message = "Grant only Encrypt and Decrypt, each tied to its immutable ARN and purpose."
  }
}

run "reject_reused_wrapping_key" {
  command = plan
  variables {
    managed_key_custody = { key_ring_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000008", connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000008" }
  }
  expect_failures = [var.managed_key_custody]
}

run "signing_cannot_bypass_lambda_environment_budget" {
  command = plan
  variables {
    transcript_signing = { key_id = "approved-model-key", key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000007" }
    additional_env     = { HONUA_PADDING = format("%4096s", "x") }
  }
  expect_failures = [aws_lambda_function.this]
}
