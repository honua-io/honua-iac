# enable_rds_proxy from the deployable serverless root: off by default (no
# proxy, null outputs), and on it must reach modules/aws-serverless and route
# the Lambda through the proxy while the migration secret keeps the direct
# endpoint. Mocked providers; no credentials, no AWS calls.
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

  mock_resource "aws_db_proxy" {
    defaults = {
      arn      = "arn:aws:rds:us-east-1:123456789012:db-proxy:prx-0123456789abcdef0"
      endpoint = "honua-mock-pg-proxy.proxy-abcdefghijkl.us-east-1.rds.amazonaws.com"
    }
  }

  # RDS names the default target group "default"; a random mock name can fail
  # the provider's own name validation on aws_db_proxy_target.
  mock_resource "aws_db_proxy_default_target_group" {
    defaults = {
      name = "default"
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
  audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123"

  honua_image_uri      = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  honua_admin_password = "Synthetic-Terraform-Test-Admin-4721!aA1"
  # checkov:skip=CKV_SECRET_6: Synthetic test-only database password for mocked providers, not a credential.
  db_password    = "Synthetic-Terraform-Test-Db-4721aA1"
  redis_enabled  = false
  enable_postgis = false
}

run "proxy_is_off_by_default" {
  command = plan

  assert {
    condition     = var.enable_rds_proxy == false && length(module.honua.rds_proxy_endpoint[*]) == 0 && module.honua.rds_proxy_connection_pool == null
    error_message = "enable_rds_proxy must default to false and provision no proxy."
  }

  assert {
    condition     = var.rds_proxy_max_connections_percent == 90 && var.rds_proxy_max_idle_connections_percent == 50 && var.rds_proxy_connection_borrow_timeout_seconds == 120
    error_message = "The proxy pool pass-through variables must default to the module's defaults (90 / 50 / 120)."
  }
}

run "proxy_passes_through_to_the_module" {
  # enable_rds_proxy changes the settings document (Database:QueryCache); a
  # fresh state keeps this run from planning to destroy the retained default one.
  state_key = "rds_proxy"
  command   = apply

  variables {
    enable_rds_proxy = true
  }

  assert {
    condition     = output.rds_proxy_endpoint == "honua-mock-pg-proxy.proxy-abcdefghijkl.us-east-1.rds.amazonaws.com" && output.rds_proxy_arn != null
    error_message = "enable_rds_proxy must reach the module and the root must output the proxy endpoint and ARN."
  }

  assert {
    condition     = output.migrate_db_connection_secret_arn == module.honua.db_connection_secret_arn
    error_message = "The migration input must stay the direct-endpoint connection secret."
  }
}

run "proxy_defaults_reach_the_module" {
  # enable_rds_proxy changes the settings document (Database:QueryCache); a
  # fresh state keeps this run from planning to destroy the retained default one.
  state_key = "rds_proxy"
  command   = plan

  variables {
    enable_rds_proxy = true
  }

  assert {
    condition     = module.honua.rds_proxy_connection_pool == { max_connections_percent = 90, max_idle_connections_percent = 50, connection_borrow_timeout = 120, idle_client_timeout = 600 }
    error_message = "Without overrides the proxy must use the module's pool defaults."
  }
}

# The certification cell (db.t3.micro, runner migrate/seed on the direct
# endpoint) declares a lower ceiling so direct sessions keep headroom.
run "proxy_pool_settings_pass_through" {
  # enable_rds_proxy changes the settings document (Database:QueryCache); a
  # fresh state keeps this run from planning to destroy the retained default one.
  state_key = "rds_proxy"
  command   = plan

  variables {
    enable_rds_proxy                            = true
    rds_proxy_max_connections_percent           = 70
    rds_proxy_max_idle_connections_percent      = 20
    rds_proxy_connection_borrow_timeout_seconds = 60
  }

  assert {
    condition     = module.honua.rds_proxy_connection_pool == { max_connections_percent = 70, max_idle_connections_percent = 20, connection_borrow_timeout = 60, idle_client_timeout = 600 }
    error_message = "rds_proxy_max_connections_percent, rds_proxy_max_idle_connections_percent and rds_proxy_connection_borrow_timeout_seconds must reach the module."
  }
}

run "proxy_percent_out_of_range_is_rejected" {
  # enable_rds_proxy changes the settings document (Database:QueryCache); a
  # fresh state keeps this run from planning to destroy the retained default one.
  state_key = "rds_proxy"
  command   = plan

  variables {
    enable_rds_proxy                  = true
    rds_proxy_max_connections_percent = 0
  }

  expect_failures = [var.rds_proxy_max_connections_percent]
}

run "proxy_idle_client_timeout_passes_through" {
  state_key = "rds_proxy"
  command   = plan

  variables {
    enable_rds_proxy                      = true
    rds_proxy_idle_client_timeout_seconds = 60
  }

  assert {
    condition     = module.honua.rds_proxy_connection_pool.idle_client_timeout == 60
    error_message = "rds_proxy_idle_client_timeout_seconds must reach the module's proxy."
  }
}

run "proxy_idle_client_timeout_out_of_range_is_rejected" {
  state_key = "rds_proxy"
  command   = plan

  variables {
    enable_rds_proxy                      = true
    rds_proxy_idle_client_timeout_seconds = 0
  }

  expect_failures = [var.rds_proxy_idle_client_timeout_seconds]
}
