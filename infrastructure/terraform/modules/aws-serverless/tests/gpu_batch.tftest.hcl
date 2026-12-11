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

  mock_resource "aws_iam_instance_profile" {
    defaults = {
      arn = "arn:aws:iam::123456789012:instance-profile/honua-test"
    }
  }

  mock_resource "aws_launch_template" {
    defaults = {
      id = "lt-0123456789abcdef0"
    }
  }

  mock_resource "aws_batch_compute_environment" {
    defaults = {
      arn = "arn:aws:batch:us-east-1:123456789012:compute-environment/honua-gpu-mock"
    }
  }

  mock_resource "aws_batch_job_queue" {
    defaults = {
      arn = "arn:aws:batch:us-east-1:123456789012:job-queue/honua-gpu-mock"
    }
  }

  mock_resource "aws_batch_job_definition" {
    defaults = {
      arn        = "arn:aws:batch:us-east-1:123456789012:job-definition/honua-gpu-mock:1"
      arn_prefix = "arn:aws:batch:us-east-1:123456789012:job-definition/honua-gpu-mock"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-east-1:123456789012:log-group:honua-gpu-mock:*"
    }
  }

  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      arn           = "arn:aws:apigateway:us-east-1::/apis/abcdefghij"
      execution_arn = "arn:aws:execute-api:us-east-1:123456789012:abcdefghij"
    }
  }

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
}

run "gp_gpu_disabled_creates_no_gpu_resources" {
  command = plan

  variables {
    gp_gpu_enabled = false
  }

  assert {
    condition     = length(aws_batch_compute_environment.gpu) == 0 && length(aws_batch_job_queue.gpu) == 0 && length(aws_batch_job_definition.gpu) == 0
    error_message = "Leaving gp_gpu_enabled = false must create zero GPU Batch resources."
  }

  assert {
    condition     = output.gpu_batch_job_queue_arn == null && output.gpu_batch_job_definition_arn == null
    error_message = "GPU outputs must be null when gp_gpu_enabled = false."
  }
}

run "gp_gpu_enabled_enforces_hardening_and_cost_backstops" {
  command = apply

  variables {
    gp_gpu_enabled                  = true
    gpu_batch_image                 = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-worker-nvidia-geoai@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    gpu_batch_weights_bucket_arn    = "arn:aws:s3:::honua-geonemo-weights"
    gpu_batch_monthly_budget_usd    = 150
    gpu_batch_budget_alert_emails   = ["ops@honua.io"]
    create_worker_nvidia_geoai_repo = true
  }

  assert {
    condition     = aws_launch_template.gpu_batch[0].metadata_options[0].http_tokens == "required" && aws_launch_template.gpu_batch[0].metadata_options[0].http_put_response_hop_limit == 1
    error_message = "GPU Launch Template must enforce IMDSv2 required with hop_limit = 1."
  }

  assert {
    condition = (
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "--uid-owner 1001") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "DOCKER-USER") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "169.254.169.254") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "fd00:ec2::254")
    )
    error_message = "GPU Launch Template user_data must kernel-block uid 1001 OUTPUT and DOCKER-USER traffic to IPv4/IPv6 IMDS."
  }

  assert {
    condition     = aws_batch_compute_environment.gpu[0].compute_resources[0].type == "SPOT" && aws_batch_compute_environment.gpu[0].compute_resources[0].min_vcpus == 0 && aws_batch_compute_environment.gpu[0].compute_resources[0].max_vcpus == 16
    error_message = "GPU compute environment must scale to zero (min_vcpus = 0) on Spot with max_vcpus cap."
  }

  assert {
    condition     = length([for e in aws_security_group.gpu_batch[0].egress : e if e.from_port == 5432 || e.to_port == 5432]) == 0
    error_message = "GPU Batch security group must have zero PostgreSQL (5432) egress."
  }

  assert {
    condition = (
      !contains(keys(jsondecode(aws_batch_job_definition.gpu[0].container_properties)), "networkMode") &&
      jsondecode(aws_batch_job_definition.gpu[0].container_properties).user == "1001:1001" &&
      jsondecode(aws_batch_job_definition.gpu[0].container_properties).privileged == false &&
      !contains(keys(jsondecode(aws_batch_job_definition.gpu[0].container_properties)), "jobRoleArn") &&
      length(jsondecode(aws_batch_job_definition.gpu[0].container_properties).secrets) == 0 &&
      length(jsondecode(aws_batch_job_definition.gpu[0].container_properties).volumes) == 0 &&
      length(jsondecode(aws_batch_job_definition.gpu[0].container_properties).mountPoints) == 0 &&
      length(jsondecode(aws_batch_job_definition.gpu[0].container_properties).linuxParameters.devices) == 0
    )
    error_message = "GPU job definition must use default EC2 bridge containerProperties (no ecsProperties/host networking), uid 1001:1001, non-privileged, and zero jobRoleArn/secrets/volumes/mountPoints/devices."
  }

  assert {
    condition     = aws_batch_job_definition.gpu[0].retry_strategy[0].attempts == 2 && aws_batch_job_definition.gpu[0].timeout[0].attempt_duration_seconds == 1800
    error_message = "GPU job definition must enforce bounded Spot retry (2 attempts) and 1800s timeout ceiling."
  }

  assert {
    condition     = length(aws_budgets_budget.gpu_batch) == 1 && length(aws_iam_role_policy.lambda_gpu_weights_read) == 1
    error_message = "GPU budget alarm and Lambda-only weights read policy must be created when configured."
  }
}

run "gp_gpu_enabled_rejects_unpinned_image" {
  command = plan

  variables {
    gp_gpu_enabled  = true
    gpu_batch_image = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-worker-nvidia-geoai:latest"
  }

  expect_failures = [
    aws_batch_job_definition.gpu,
  ]
}
