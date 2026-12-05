mock_provider "aws" {
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:us-east-1:123456789012:cert-budget" }
  }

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

mock_provider "archive" {}

# Skip the packaging provisioner: this suite makes no network or cloud calls.
override_resource {
  target = terraform_data.postgis_bootstrap_build
  values = {}
}

# Give the runner document a distinct rendered identity so attaching an
# execution-role document by mistake cannot satisfy the wiring assertion.
override_data {
  target = data.aws_iam_policy_document.lambda_preview_certification
  values = {
    json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Sid\":\"MockRunnerDocument\",\"Effect\":\"Allow\",\"Action\":\"secretsmanager:GetSecretValue\",\"Resource\":\"arn:aws:secretsmanager:us-east-1:123456789012:secret:fixture-ABC123\"}]}"
  }
}

variables {
  managed_key_custody = {
    key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000001"
    connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
  }
  honua_image                = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  honua_admin_password       = "Synthetic-Cert-Test-Only-Password-254!"
  audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:cert-audit-chain-ABC123"
}

override_resource {
  target = module.honua.aws_secretsmanager_secret.connection_string
  values = {
    arn  = "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-cert-cert/connection-string-ABC123"
    name = "honua-cert-cert/connection-string"
  }
}
override_resource {
  target = module.honua.aws_secretsmanager_secret.admin_password
  values = {
    arn  = "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-cert-cert/admin-password-ABC123"
    name = "honua-cert-cert/admin-password"
  }
}

run "cert_capture_exact_secret_set" {
  command = apply
  assert {
    condition = toset(local.lambda_preview_secret_arns) == toset([
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-cert-cert/connection-string-ABC123",
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-cert-cert/admin-password-ABC123",
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:cert-audit-chain-ABC123",
    ])
    error_message = "Cert capture must authorize exactly DB, admin and the configured audit key."
  }
  assert {
    condition = alltrue([for statement in data.aws_iam_policy_document.lambda_preview_certification.statement :
      toset(statement.actions) == toset(["secretsmanager:GetSecretValue"]) &&
      toset(statement.resources) == setunion(toset(local.lambda_preview_secret_arns), toset(local.lambda_preview_settings_secret_arns))
      if statement.sid == "CaptureCertificationSecretVersions"
    ]) && length([for statement in data.aws_iam_policy_document.lambda_preview_certification.statement : statement if statement.sid == "CaptureCertificationSecretVersions"]) == 1
    error_message = "The OIDC runner must have its own exact, read-only secret capture statement."
  }
  assert {
    condition = aws_iam_role_policy.lambda_preview_certification.role == "honua-cert-cert-gha" && aws_iam_role_policy.lambda_preview_certification.policy == data.aws_iam_policy_document.lambda_preview_certification.json && length([
      for statement in data.aws_iam_policy_document.lambda_preview_certification.statement : statement
      if anytrue([for action in statement.actions : startswith(action, "secretsmanager:")])
    ]) == 1
    error_message = "The single secret capture grant must attach to the existing OIDC runner, not only the Lambda runtime identity."
  }
  assert {
    condition = alltrue([for document in [data.aws_iam_policy_document.lambda_preview_execution_boundary, data.aws_iam_policy_document.lambda_preview_execution_secrets] :
      length([for statement in document.statement : statement if statement.sid == "CertificationStackSecretsRead" && toset(statement.resources) == setunion(toset(local.lambda_preview_secret_arns), toset(local.lambda_preview_settings_secret_arns)) && toset(statement.actions) == toset(["secretsmanager:GetSecretValue"])]) == 1
    ])
    error_message = "Both runtime grants and the boundary must match the runner's exact secret set."
  }
  assert {
    condition     = toset(values(output.deployment_contract.secret_refs)) == toset(local.lambda_preview_secret_arns) && toset([for ref in values(output.operations_contract.secrets.references) : ref.id]) == toset(local.lambda_preview_secret_arns)
    error_message = "Both emitted contracts must inventory exactly the runtime/capture secret set."
  }
  assert {
    condition     = output.deployment_contract.dependencies.cache.kind == "none" && !output.deployment_contract.dependencies.cache.enabled && output.deployment_contract.dependencies.cache.secret_ref == null && !output.operations_contract.resilience.cache_enabled
    error_message = "The fresh Lambda certification receipt must describe PostgreSQL shared state without a cache dependency."
  }
  assert {
    condition     = output.operations_contract.key_custody.key_ring_key_arn == var.managed_key_custody.key_ring_key_arn && output.operations_contract.secrets.references.audit_chain_key.managed_by == "operator" && output.operations_contract.secrets.references.audit_chain_key.kind == "audit_chain_key"
    error_message = "The key-ring and audit-key contract entries must retain their operator ownership and typed secret kinds."
  }
  assert {
    condition     = output.deployment_contract.key_custody.connection_key_arn == var.managed_key_custody.connection_key_arn && module.honua.audit_chain_key_secret_arn == var.audit_chain_key_secret_arn && module.honua.pro_license_secret_arn == null && output.licensing_mode == "Disabled"
    error_message = "The cert root must pass the declared keyring and retain 2026.1 disabled licensing with no license secret."
  }
}

run "runtime_custody_uses_exact_keys_and_contexts" {
  command = apply
  assert {
    condition = alltrue([for doc in [data.aws_iam_policy_document.lambda_preview_execution_boundary, data.aws_iam_policy_document.lambda_preview_execution_secrets] :
      alltrue([for name, purpose in { ProtectKeyRing = "Honua.Server.DataProtectionKeyRing.v1", ProtectSavedConnections = "Honua.Server.SavedConnection.v1" } :
        length([for grant in doc.statement : grant if grant.sid == name &&
          toset(grant.actions) == toset(["kms:Encrypt", "kms:Decrypt"]) &&
          toset(grant.resources) == toset([name == "ProtectKeyRing" ? var.managed_key_custody.key_ring_key_arn : var.managed_key_custody.connection_key_arn]) &&
          anytrue([for filter in grant.condition : filter.variable == "kms:EncryptionContext:HonuaPurpose" && filter.test == "StringEquals" && toset(filter.values) == toset([purpose])])
        ]) == 1
      ])
    ]) && alltrue([for grant in data.aws_iam_policy_document.lambda_preview_certification.statement : alltrue([for action in grant.actions : !startswith(action, "kms:")])])
    error_message = "Only the candidate runtime may use the two purpose-scoped wrapping keys."
  }
}

run "reject_keyring_shorthand" {
  command = plan
  variables {
    managed_key_custody = {
      key_ring_key_arn   = "hck"
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
    }
  }
  expect_failures = [var.managed_key_custody]
}
run "reject_keyring_wildcard" {
  command = plan
  variables {
    managed_key_custody = {
      key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/*"
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
    }
  }
  expect_failures = [var.managed_key_custody]
}

run "optional_2026_2_license_is_explicit" {
  command = apply
  variables {
    enable_pro_license                  = true
    pro_license_secret_arn              = "arn:aws:secretsmanager:us-east-1:123456789012:secret:cert-license-ABC123"
    pro_license_trusted_keys_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:cert-license-trust-XyZ123"
  }
  assert {
    condition = (
      output.licensing_mode == "Enabled" &&
      length(local.lambda_preview_secret_arns) == 5 &&
      contains(local.lambda_preview_secret_arns, var.pro_license_secret_arn) &&
      contains(local.lambda_preview_secret_arns, var.pro_license_trusted_keys_secret_arn) &&
      output.deployment_contract.secret_refs.pro_license_trust == var.pro_license_trusted_keys_secret_arn &&
      output.operations_contract.secrets.references.pro_license_trust.id == var.pro_license_trusted_keys_secret_arn
    )
    error_message = "The paid-license path must preserve both exact operator references in the preview and deployment contracts."
  }
}

run "reject_keyring_outside_cert_account" {
  command = plan
  variables {
    managed_key_custody = {
      key_ring_key_arn   = "arn:aws:kms:us-east-1:999999999999:key/00000000-0000-0000-0000-000000000001"
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
    }
  }
  expect_failures = [aws_iam_role_policy.lambda_preview_certification]
}
run "reject_keyring_outside_cert_region" {
  command = plan
  variables {
    managed_key_custody = {
      key_ring_key_arn   = "arn:aws:kms:us-west-2:123456789012:key/00000000-0000-0000-0000-000000000001"
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
    }
  }
  expect_failures = [aws_iam_role_policy.lambda_preview_certification]
}

run "reject_audit_key_wildcard" {
  command = plan
  variables { audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:cert-audit-*" }
  expect_failures = [var.audit_chain_key_secret_arn]
}
run "reject_audit_key_outside_cert_account" {
  command = plan
  variables { audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:999999999999:secret:cert-audit-chain-ABC123" }
  expect_failures = [aws_iam_role_policy.lambda_preview_certification]
}

run "reject_license_wildcard" {
  command = plan
  variables {
    enable_pro_license             = true
    pro_license_secret_arn         = "arn:aws:secretsmanager:us-east-1:123456789012:secret:*"
    pro_license_trusted_public_key = "base64url:c3ludGhldGljLXRlc3Qta2V5"
  }
  expect_failures = [var.pro_license_secret_arn]
}
run "reject_license_outside_cert_account" {
  command = plan
  variables {
    enable_pro_license             = true
    pro_license_secret_arn         = "arn:aws:secretsmanager:us-east-1:999999999999:secret:cert-license-ABC123"
    pro_license_trusted_public_key = "base64url:c3ludGhldGljLXRlc3Qta2V5"
  }
  expect_failures = [aws_iam_role_policy.lambda_preview_certification]
}
run "reject_license_outside_cert_region" {
  command = plan
  variables {
    enable_pro_license             = true
    pro_license_secret_arn         = "arn:aws:secretsmanager:us-west-2:123456789012:secret:cert-license-ABC123"
    pro_license_trusted_public_key = "base64url:c3ludGhldGljLXRlc3Qta2V5"
  }
  expect_failures = [aws_iam_role_policy.lambda_preview_certification]
}
run "operator_contract_tracks_changed_keys" {
  command = apply
  variables {
    audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:other-cert-audit-DEF456"
  }
  assert {
    condition     = output.deployment_contract.key_custody.key_ring_key_arn == var.managed_key_custody.key_ring_key_arn && output.deployment_contract.secret_refs.audit_chain_key == var.audit_chain_key_secret_arn && output.operator_contract_digest != run.cert_capture_exact_secret_set.operator_contract_digest
    error_message = "Changing declared operator-owned key references must change the emitted references and contract digest."
  }
}

run "signer_is_runtime_only_and_never_runner_capture" {
  command = apply
  variables {
    transcript_signing = { key_id = "approved-model-key", key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000007" }
  }
  assert {
    condition = module.honua.transcript_signing_environment_rendered == tomap({
      StudioAiProxy__TranscriptSigning__KeyId  = "approved-model-key"
      StudioAiProxy__TranscriptSigning__KeyArn = var.transcript_signing.key_arn
    })
    error_message = "The cert root must pass the immutable ARN and public signer identity."
  }
  assert {
    condition = alltrue([for document in [data.aws_iam_policy_document.lambda_preview_execution_boundary, data.aws_iam_policy_document.lambda_preview_execution_secrets] :
      toset(flatten([for statement in document.statement : statement.actions if contains(statement.resources, var.transcript_signing.key_arn)])) == toset(["kms:GetPublicKey", "kms:Sign"])
    ])
    error_message = "Only the preview runtime policy and boundary may authorize public-key lookup and signing."
  }
  assert {
    condition = (
      length(local.lambda_preview_secret_arns) == 3 &&
      alltrue([for statement in data.aws_iam_policy_document.lambda_preview_certification.statement : !contains(statement.resources, var.transcript_signing.key_arn)]) &&
      !contains(values(output.deployment_contract.secret_refs), var.transcript_signing.key_arn) &&
      !contains([for reference in values(output.operations_contract.secrets.references) : reference.id], var.transcript_signing.key_arn)
    )
    error_message = "The capture runner must not inherit signer privileges or treat the key ARN as a captured secret."
  }
}

run "cert_root_rejects_missing_key_arn" {
  command = plan
  variables {
    transcript_signing = { key_id = "active", key_arn = "" }
  }
  expect_failures = [var.transcript_signing]
}
