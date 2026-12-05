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

override_resource {
  target = aws_secretsmanager_secret.connection_string
  values = { arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-test/connection-string-Ab12Cd" }
}
override_resource {
  target = aws_secretsmanager_secret.admin_password
  values = { arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-test/admin-password-Ab12Cd" }
}
variables {
  managed_key_custody = {
    key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/11111111-1111-1111-1111-111111111111"
    connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/22222222-2222-2222-2222-222222222222"
  }
  image          = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  admin_password = "Synthetic-Terraform-Test-Admin-4721!aA1"


  audit_chain_key_secret_arn  = "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123"
  enable_control_plane_events = true
  enable_gp_batch             = true
}

run "control_plane_event_role_reads_the_api_secret_set" {
  command = apply

  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_role_policy.control_plane_events[0].policy).Statement : s.Resource if contains(s.Action, "secretsmanager:GetSecretValue")
      ])) == toset(flatten([
      for s in jsondecode(aws_iam_policy.lambda_secrets.policy).Statement : s.Resource if contains(s.Action, "secretsmanager:GetSecretValue")
    ]))
    error_message = "The control-plane event role must read exactly the secrets the API Lambda role reads."
  }

  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_policy.lambda_secrets.policy).Statement : s.Resource if contains(s.Action, "secretsmanager:GetSecretValue")
      ])) == toset([
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-test/connection-string-Ab12Cd",
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:honua-test/admin-password-Ab12Cd",
      aws_secretsmanager_secret.runtime_settings[local.runtime_settings_hash].arn,
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123",
    ])
    error_message = "The API Lambda role must read exactly its connection string, admin password, runtime settings and audit-chain secrets."
  }

  assert {
    condition = (
      !contains(keys(aws_lambda_function.this.environment[0].variables), "ConnectionStrings__redis") &&
      alltrue([
        for fn in [aws_lambda_function.control_plane_reconcile[0], aws_lambda_function.control_plane_backstop[0], aws_lambda_function.control_plane_tick[0]] :
        !contains(keys(fn.environment[0].variables), "ConnectionStrings__redis") &&
        fn.environment[0].variables["Operations__SecretChannel__AwsKmsKeyArn"] == var.managed_key_custody.key_ring_key_arn &&
        fn.environment[0].variables["Operations__SecretChannel__AwsKmsConnectionKeyArn"] == var.managed_key_custody.connection_key_arn
      ]) &&
      aws_iam_role_policy.managed_key_custody_events[0].policy == aws_iam_role_policy.managed_key_custody.policy
    )
    error_message = "Every control-plane event function must use the API wrapping keys and exact context-scoped KMS grants without injecting Redis."
  }
}

# The event functions carry the request-secret-reference allowlist in the API
# environment, so they need the same read grant as the API role.
run "control_plane_event_role_reads_request_secret_references" {
  command = apply

  variables {
    request_secret_reference_allowed_secret_reference_prefixes = ["aws:secretsmanager:arn:aws:secretsmanager:us-east-1:123456789012:secret:honua/imports/"]
    request_secret_reference_secret_arns                       = ["arn:aws:secretsmanager:us-east-1:123456789012:secret:honua/imports/*"]
    request_secret_reference_kms_key_arns                      = ["arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000003"]
  }

  assert {
    condition = (
      jsondecode(aws_iam_role_policy.control_plane_events_request_secret_references[0].policy) ==
      jsondecode(aws_iam_role_policy.lambda_request_secret_references[0].policy)
    )
    error_message = "The control-plane event role must get the same request-secret-reference grant as the API Lambda role."
  }
}

run "no_request_secret_references_grants_nothing" {
  command = plan

  assert {
    condition     = length(aws_iam_role_policy.control_plane_events_request_secret_references) == 0
    error_message = "With no request_secret_reference_secret_arns the event role must get no extra grant."
  }
}

run "gp_batch_server_uses_both_managed_keys" {
  command = apply

  assert {
    condition = (
      alltrue([
        for job in aws_batch_job_definition.gp :
        one([for entry in jsondecode(job.container_properties).environment : entry.value if entry.name == "Operations__SecretChannel__AwsKmsKeyArn"]) == var.managed_key_custody.key_ring_key_arn &&
        one([for entry in jsondecode(job.container_properties).environment : entry.value if entry.name == "Operations__SecretChannel__AwsKmsConnectionKeyArn"]) == var.managed_key_custody.connection_key_arn
      ]) &&
      aws_iam_role_policy.managed_key_custody_batch[0].policy == aws_iam_role_policy.managed_key_custody.policy
    )
    error_message = "Every full Server Batch tier must retain the API wrapping keys and context-scoped KMS grants."
  }
}

run "gp_batch_gdal_only_reads_the_operation_key_ring" {
  command = apply
  variables {
    gp_batch_runtime_profile = "gdal"
    gp_batch_image           = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-worker-gdal@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  }

  assert {
    condition = (
      aws_lambda_function.this.environment[0].variables["ControlPlane__ExecutionWorkloads__0__RuntimeProfile"] == "native" &&
      length(aws_iam_role_policy.batch_job_secrets) == 0 &&
      length(aws_iam_role_policy.batch_job_request_secret_references) == 0 &&
      alltrue([
        for job in aws_batch_job_definition.gp :
        jsondecode(job.container_properties).image == var.gp_batch_image &&
        jsondecode(job.container_properties).secrets[0].name == "ConnectionStrings__DefaultConnection" &&
        jsondecode(job.container_properties).secrets[0].valueFrom == aws_secretsmanager_secret.connection_string.arn &&
        !contains([for entry in jsondecode(job.container_properties).environment : entry.name], "ConnectionStrings__DefaultConnection") &&
        !contains([for entry in jsondecode(job.container_properties).environment : entry.name], "HONUA_ADMIN_PASSWORD")
      ])
    )
    error_message = "The native workload must use the standalone image and database secret injection, without full Server secret access."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.batch_execution_database_secret[0].policy).Statement == jsondecode(jsonencode([{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = [aws_secretsmanager_secret.connection_string.arn]
    }]))
    error_message = "The native job execution role must receive only the exact database secret injection grant."
  }

  assert {
    condition = alltrue([
      for job in aws_batch_job_definition.gp : {
        for entry in jsondecode(job.container_properties).environment :
        entry.name => entry.value if startswith(entry.name, "Operations__SecretChannel__")
        } == {
        Operations__SecretChannel__KeyRingProvider = "AwsKms"
        Operations__SecretChannel__AwsKmsKeyArn    = var.managed_key_custody.key_ring_key_arn
      }
    ])
    error_message = "Each standalone GDAL tier must receive only the key provider and operation key-ring ARN."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.managed_key_custody_batch[0].policy).Statement == jsondecode(jsonencode([{
      Effect    = "Allow"
      Action    = ["kms:Decrypt"]
      Resource  = [var.managed_key_custody.key_ring_key_arn]
      Condition = { StringEquals = { "kms:EncryptionContext:HonuaPurpose" = "Honua.Server.DataProtectionKeyRing.v1" } }
    }]))
    error_message = "The standalone GDAL role must only decrypt the operation key ring."
  }
}

run "gp_batch_gdal_rejects_a_missing_worker_image" {
  command = plan
  variables { gp_batch_runtime_profile = "gdal" }
  expect_failures = [aws_batch_job_definition.gp]
}

run "required_keys_are_reachable_without_nat" {
  command = plan
  variables { enable_nat_gateway = false }

  assert {
    condition = (
      aws_vpc_endpoint.kms[0].service_name == "com.amazonaws.us-east-1.kms" &&
      aws_vpc_endpoint.kms[0].private_dns_enabled &&
      aws_vpc_endpoint.kms[0].vpc_endpoint_type == "Interface"
    )
    error_message = "The default no-NAT deployment must provide private KMS DNS and connectivity."
  }
}

run "reject_local_certificate_environment" {
  command = plan
  variables { additional_env = { "operations:secretchannel:keyringcertificatepkcs12" = "private-material" } }
  expect_failures = [terraform_data.managed_key_custody_validation]
}

run "reject_local_master_key_environment" {
  command = plan
  variables { additional_env = { Security__ConnectionEncryption__MasterKey = "retired-local-key" } }
  expect_failures = [terraform_data.managed_key_custody_validation]
}

run "reject_reusing_the_same_wrapping_key" {
  command = plan
  variables {
    managed_key_custody = {
      key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/11111111-1111-1111-1111-111111111111"
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/11111111-1111-1111-1111-111111111111"
    }
  }
  expect_failures = [var.managed_key_custody]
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

run "reject_redis_environment_connection_string" {
  command = plan
  variables { additional_env = { "ConnectionStrings:Redis" = "redis.example.internal:6379" } }
  expect_failures = [var.additional_env]
}

run "reject_redis_environment_connection_string_prefix" {
  command = plan
  variables { additional_env = { REDISCACHECONNSTR_redis = "redis.example.internal:6379" } }
  expect_failures = [var.additional_env]
}

run "reject_redis_environment_custom_connection_string_prefix" {
  command = plan
  variables { additional_env = { CUSTOMCONNSTR_redis = "redis.example.internal:6379" } }
  expect_failures = [var.additional_env]
}
