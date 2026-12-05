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
  audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123"

  image          = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  admin_password = "Synthetic-Terraform-Test-Admin-4721!aA1"


  enable_gp_batch = true
}

run "gp_job_uses_postgresql_state" {
  command = apply

  assert {
    condition = alltrue([
      for tier, jd in aws_batch_job_definition.gp : length([
        for e in jsondecode(jd.container_properties).environment : e
        if contains(["ConnectionStrings__redis", "Operations__SecretChannel__KeyRingCertificatePkcs12"], e.name)
      ]) == 0
    ])
    error_message = "GP jobs must omit both the retired Redis reference and the key-ring certificate."
  }

  assert {
    condition = !contains(
      flatten([for s in jsondecode(aws_iam_role_policy.batch_job_secrets[0].policy).Statement : s.Resource]),
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-keyring-ABC123"
    )
    error_message = "The GP job role must exclude the retired certificate secret."
  }

  assert {
    condition     = length([for e in aws_security_group.batch[0].egress : e if e.from_port == 6379]) == 0
    error_message = "The GP Batch security group must omit port 6379 egress."
  }

  assert {
    condition     = local.db_port == 5432 && length([for rule in aws_security_group.batch[0].egress : rule if rule.description == "PostgreSQL access"]) == 1 && alltrue([for rule in aws_security_group.batch[0].egress : rule.from_port == 5432 && rule.to_port == 5432 if rule.description == "PostgreSQL access"])
    error_message = "GP Batch must retain narrow port 5432 egress for the module-managed database."
  }
}

run "existing_custom_database_port_reaches_gp_batch" {
  command = plan
  variables {
    existing_db_endpoint          = "database.example"
    existing_db_port              = 5544
    existing_db_connection_string = "Host=database.example;Port=5544;Database=honua;Username=test;Password=synthetic-only"
  }
  assert {
    condition = (
      local.db_port == 5544 &&
      length([for rule in aws_security_group.batch[0].egress : rule if contains(["PostgreSQL access", "Existing PostgreSQL access"], rule.description)]) == 1 &&
      alltrue([for rule in aws_security_group.batch[0].egress : rule.from_port == 5544 && rule.to_port == 5544 if contains(["PostgreSQL access", "Existing PostgreSQL access"], rule.description)])
    )
    error_message = "GP Batch must reach a reused database only on its configured custom port."
  }
}

run "existing_custom_database_port_reaches_the_execution_phase_only" {
  command = plan
  variables {
    existing_db_endpoint               = "database.example"
    existing_db_port                   = 5544
    existing_db_connection_string      = "Host=database.example;Port=5544;Database=honua;Username=test;Password=synthetic-only"
    enable_customcode_egress_isolation = true
  }
  assert {
    condition = (
      length([for rule in aws_security_group.batch_provisioning[0].egress : rule if startswith(rule.description, "PostgreSQL to the VPC")]) == 0 &&
      length([for rule in aws_security_group.batch_execution[0].egress : rule if startswith(rule.description, "PostgreSQL to the VPC")]) == 1 &&
      alltrue([for rule in aws_security_group.batch_execution[0].egress : rule.from_port == 5544 && rule.to_port == 5544 if startswith(rule.description, "PostgreSQL to the VPC")])
    )
    error_message = "Only the execution phase reaches the reused database. Dependency restore has no PostgreSQL egress."
  }
}
