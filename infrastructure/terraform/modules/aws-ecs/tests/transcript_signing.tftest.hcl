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

  mock_data "aws_elb_service_account" {
    defaults = {
      arn = "arn:aws:iam::127311923021:root"
      id  = "127311923021"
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

  mock_data "aws_iam_policy_document" {
    defaults = {
      json          = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
      minified_json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_resource "aws_lb" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/app/honua-test/0000000000000000"
    }
  }

  mock_resource "aws_lb_target_group" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:targetgroup/honua-test/0000000000000000"
    }
  }

  mock_resource "aws_lb_listener" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:listener/app/honua-test/0000000000000000/1111111111111111"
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
}

mock_provider "random" {}
mock_provider "null" {}

variables {
  operation_key_ring_certificate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-keyring-transcript-signing.tftest-AbC123"
  # Recommended in Production; unset only plans with a check warning.
  audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123"

  image                            = "ghcr.io/honua-io/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  admin_password                   = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  connection_encryption_master_key = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

  existing_vpc_id             = "vpc-0123456789abcdef0"
  existing_vpc_cidr           = "10.0.0.0/16"
  existing_public_subnet_ids  = ["subnet-00000000000000001", "subnet-00000000000000002"]
  existing_private_subnet_ids = ["subnet-00000000000000003", "subnet-00000000000000004"]

  existing_db_endpoint          = "postgres.example.internal"
  existing_db_connection_string = "Host=postgres.example.internal;Database=honua;Username=honua;Password=test;SSL Mode=Require"

  kms_key_arn             = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000001"
  alb_access_logs_enabled = false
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
    condition     = lookup({ for item in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].environment : item.name => item.value }, "StudioAiProxy__TranscriptSigning__KeyArn", null) == var.transcript_signing.key_arn && !contains(keys({ for item in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].environment : item.name => item.value }), "StudioAiProxy__TranscriptSigning__PrivateKeyReference")
    error_message = "The serving workload needs the ARN and must never be given a private key reference."
  }
  assert {
    condition = aws_iam_role_policy.transcript_signing[0].role == aws_iam_role.task.id && jsondecode(aws_iam_role_policy.transcript_signing[0].policy).Statement == [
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
      lookup({ for item in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].environment : item.name => item.value }, "Operations__SecretChannel__KeyRingProvider", null) == "AwsKms" &&
      lookup({ for item in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].environment : item.name => item.value }, "Operations__SecretChannel__AwsKmsKeyArn", null) == var.managed_key_custody.key_ring_key_arn &&
      lookup({ for item in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].environment : item.name => item.value }, "Operations__SecretChannel__AwsKmsConnectionKeyArn", null) == var.managed_key_custody.connection_key_arn
    )
    error_message = "The serving workload must receive both distinct wrapping keys."
  }
  assert {
    condition = (
      aws_iam_role_policy.managed_key_custody[0].role == aws_iam_role.task.id &&
      { for statement in jsondecode(aws_iam_role_policy.managed_key_custody[0].policy).Statement :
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
