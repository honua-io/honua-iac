# EKS hybrid PQ TLS policy handoff and AWS KMS ML-DSA-65 Studio transcript signing contracts.

mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["us-east-1a", "us-east-1b", "us-east-1c"]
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

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
      arn        = "arn:aws:iam::123456789012:user/terraform-test"
      user_id    = "AIDATEST"
    }
  }

  mock_data "aws_region" {
    defaults = {
      id     = "us-east-1"
      name   = "us-east-1"
      region = "us-east-1"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json          = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
      minified_json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

mock_provider "tls" {}
mock_provider "time" {}
mock_provider "cloudinit" {}
mock_provider "null" {}
mock_provider "random" {}

override_resource {
  target          = aws_secretsmanager_secret.db_connection
  override_during = plan
  values = {
    arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-test-db-AAAAAA"
  }
}

override_resource {
  target          = aws_secretsmanager_secret.admin_password
  override_during = plan
  values = {
    arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-test-admin-BBBBBB"
  }
}

variables {
  managed_key_custody = {
    key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/11111111-1111-1111-1111-111111111111"
    connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/22222222-2222-2222-2222-222222222222"
  }
  name_prefix                       = "honua"
  environment                       = "test"
  cluster_secret_encryption_enabled = false
  audit_chain_key_secret_arn        = "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123"
}

run "ingress_tls_policy_omitted_by_default" {
  command = plan

  variables {
    domain_name     = "cell.cert.demo.example.com"
    route53_zone_id = "Z0123456789ABCDEFGHIJ"
  }

  assert {
    condition = (
      length(output.ingress_service_annotations) == 3 &&
      !contains(keys(output.ingress_service_annotations), "service.beta.kubernetes.io/aws-load-balancer-ssl-negotiation-policy")
    )
    error_message = "Default ingress annotations must remain backward compatible when ingress_tls_policy is empty."
  }
}

run "ingress_tls_policy_emits_hybrid_pq_annotation" {
  command = plan

  variables {
    domain_name        = "cell.cert.demo.example.com"
    route53_zone_id    = "Z0123456789ABCDEFGHIJ"
    ingress_tls_policy = "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09"
  }

  assert {
    condition = (
      length(output.ingress_service_annotations) == 4 &&
      output.ingress_service_annotations["service.beta.kubernetes.io/aws-load-balancer-ssl-negotiation-policy"] == "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09" &&
      output.ingress_service_annotations["service.beta.kubernetes.io/aws-load-balancer-ssl-ports"] == "443"
    )
    error_message = "Setting ingress_tls_policy with a managed domain must emit aws-load-balancer-ssl-negotiation-policy."
  }
}

run "reject_legacy_ingress_tls_policy" {
  command = plan

  variables {
    domain_name        = "cell.cert.demo.example.com"
    route53_zone_id    = "Z0123456789ABCDEFGHIJ"
    ingress_tls_policy = "ELBSecurityPolicy-2016-08"
  }

  expect_failures = [var.ingress_tls_policy]
}

run "transcript_signing_disabled_by_default" {
  command = plan

  assert {
    condition = (
      length(aws_iam_role_policy.transcript_signing) == 0 &&
      length(output.transcript_signing_environment_rendered) == 0 &&
      output.chart_transcript_signing == null &&
      !contains(keys(output.honua_server_environment), "StudioAiProxy__TranscriptSigning__KeyArn") &&
      !contains(keys(output.chart_config_env), "StudioAiProxy__TranscriptSigning__KeyArn")
    )
    error_message = "Transcript signing must stay disabled by default with no IAM grant or rendered variables."
  }
}

run "transcript_signing_grants_scoped_mldsa_permissions_on_server_role_only" {
  command = plan

  variables {
    transcript_signing = {
      key_id  = "approved-model-key"
      key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000007"
    }
  }

  assert {
    condition = (
      output.transcript_signing_environment_rendered == tomap({
        StudioAiProxy__TranscriptSigning__KeyId  = "approved-model-key"
        StudioAiProxy__TranscriptSigning__KeyArn = var.transcript_signing.key_arn
      }) &&
      output.honua_server_environment["StudioAiProxy__TranscriptSigning__KeyId"] == "approved-model-key" &&
      output.honua_server_environment["StudioAiProxy__TranscriptSigning__KeyArn"] == var.transcript_signing.key_arn &&
      !contains(keys(output.chart_config_env), "StudioAiProxy__TranscriptSigning__KeyId") &&
      !contains(keys(output.chart_config_env), "StudioAiProxy__TranscriptSigning__KeyArn") &&
      output.chart_transcript_signing.keyId == "approved-model-key" &&
      output.chart_transcript_signing.keyArn == var.transcript_signing.key_arn
    )
    error_message = "Transcript signing must populate chart_transcript_signing and honua_server_environment without duplicating into chart_config_env."
  }

  assert {
    condition = (
      length(aws_iam_role_policy.transcript_signing) == 1 &&
      aws_iam_role_policy.transcript_signing[0].role == aws_iam_role.workload["server"].name &&
      aws_iam_role_policy.transcript_signing[0].role != aws_iam_role.workload["gp-job"].name &&
      jsondecode(aws_iam_role_policy.transcript_signing[0].policy).Statement == [
        { Effect = "Allow", Action = ["kms:GetPublicKey"], Resource = [var.transcript_signing.key_arn] },
        { Effect = "Allow", Action = ["kms:Sign"], Resource = [var.transcript_signing.key_arn], Condition = { StringEquals = { "kms:SigningAlgorithm" = "ML_DSA_SHAKE_256" } } },
      ]
    )
    error_message = "Transcript signing IAM permissions must attach only to the server workload role with ML_DSA_SHAKE_256 condition."
  }
}

run "reject_transcript_signing_alias_arn" {
  command = plan

  variables {
    transcript_signing = {
      key_id  = "approved-model-key"
      key_arn = "arn:aws:kms:us-east-1:123456789012:alias/transcript-signer"
    }
  }

  expect_failures = [var.transcript_signing]
}

run "reject_empty_transcript_signing_key_id" {
  command = plan

  variables {
    transcript_signing = {
      key_id  = ""
      key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000007"
    }
  }

  expect_failures = [var.transcript_signing]
}
