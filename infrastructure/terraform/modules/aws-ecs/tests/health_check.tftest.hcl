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
  managed_key_custody = {
    key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/11111111-1111-1111-1111-111111111111"
    connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/22222222-2222-2222-2222-222222222222"
  }
  # Recommended in Production; unset only plans with a check warning.
  audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123"

  image          = "ghcr.io/honua-io/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  admin_password = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

  existing_vpc_id             = "vpc-0123456789abcdef0"
  existing_vpc_cidr           = "10.0.0.0/16"
  existing_public_subnet_ids  = ["subnet-00000000000000001", "subnet-00000000000000002"]
  existing_private_subnet_ids = ["subnet-00000000000000003", "subnet-00000000000000004"]

  existing_db_endpoint          = "postgres.example.internal"
  existing_db_connection_string = "Host=postgres.example.internal;Database=honua;Username=honua;Password=test;SSL Mode=Require"

  kms_key_arn             = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000001"
  alb_access_logs_enabled = false
}

run "health_check_uses_the_image_probe_not_wget" {
  command = apply
  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.this.container_definitions)[0].healthCheck.command[0] == "CMD" &&
      jsondecode(aws_ecs_task_definition.this.container_definitions)[0].healthCheck.command[1] == "bash" &&
      strcontains(jsondecode(aws_ecs_task_definition.this.container_definitions)[0].healthCheck.command[3], "exec 3<>/dev/tcp/127.0.0.1/") &&
      strcontains(jsondecode(aws_ecs_task_definition.this.container_definitions)[0].healthCheck.command[3], "printf 'GET %s HTTP/1.0") &&
      jsondecode(aws_ecs_task_definition.this.container_definitions)[0].healthCheck.command[5] == "/healthz/live" &&
      strcontains(jsondecode(aws_ecs_task_definition.this.container_definitions)[0].healthCheck.command[3], "[ \"$code\" = 200 ]") &&
      !strcontains(join(" ", jsondecode(aws_ecs_task_definition.this.container_definitions)[0].healthCheck.command), "wget") &&
      !strcontains(join(" ", jsondecode(aws_ecs_task_definition.this.container_definitions)[0].healthCheck.command), "curl")
    )
    error_message = "The server health check must use the image's bash /dev/tcp probe; the image has no wget or curl."
  }
}

run "health_check_keeps_an_encoded_query_out_of_the_format" {
  command = apply
  variables {
    health_check_path = "/healthz/ready?check=a%20b%2F"
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.this.container_definitions)[0].healthCheck.command[5] == "/healthz/ready?check=a%20b%2F"
    error_message = "An encoded query must be passed as the printf argument, unchanged."
  }
}

run "health_check_accepts_an_apostrophe_path" {
  command = apply
  variables {
    health_check_path = "/healthz/ready?owner=O'Reilly&x=$HOME"
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.this.container_definitions)[0].healthCheck.command[5] == "/healthz/ready?owner=O'Reilly&x=$HOME"
    error_message = "Legal URI characters, including apostrophes and $, must pass through as the positional argument unchanged."
  }
}

run "health_check_path_rejects_whitespace" {
  command = plan
  variables {
    health_check_path = "/healthz/ready HTTP/1.1"
  }
  expect_failures = [var.health_check_path]
}

run "legacy_probe_default" {
  command = plan
  assert {
    condition = (
      local.container_health_check.command[0] == "CMD" &&
      local.container_health_check.command[1] == "bash" &&
      local.container_health_check.command[5] == "/healthz/live" &&
      aws_lb_target_group.this.health_check[0].path == "/healthz/live"
    )
    error_message = "Existing images must default to the Bash liveness probe and ALB target group health check on /healthz/live."
  }
  assert {
    condition     = length([for entry in local.primary_container_environment : entry if entry.name == "HONUA_HEALTH_PORT"]) == 0
    error_message = "The default must preserve the existing container environment."
  }
}

run "native_probe_custom_port" {
  command = apply
  variables {
    health_check_command  = ["CMD", "/app/honua-healthcheck", "--ready"]
    health_check_port     = 9090
    additional_env        = { HONUA_HEALTH_PORT = "1" }
    canary_additional_env = { HONUA_HEALTH_PORT = "2" }
  }
  assert {
    condition     = jsonencode(jsondecode(aws_ecs_task_definition.this.container_definitions)[0].healthCheck.command) == jsonencode(["CMD", "/app/honua-healthcheck", "--ready"])
    error_message = "The task definition must execute the native probe directly without a shell."
  }
  assert {
    condition     = alltrue([for environment in [local.primary_container_environment, local.canary_container_environment] : one([for entry in environment : entry.value if entry.name == "HONUA_HEALTH_PORT"]) == "9090"])
    error_message = "The typed health port must win exactly once in both task environments."
  }
}

run "native_probe_uses_container_port" {
  command = plan
  variables {
    health_check_command = ["CMD", "/app/honua-healthcheck"]
    container_port       = 8181
  }
  assert {
    condition     = one([for entry in local.primary_container_environment : entry.value if entry.name == "HONUA_HEALTH_PORT"]) == "8181"
    error_message = "The native probe must use container_port when health_check_port is omitted."
  }
}

run "reject_empty_command" {
  command = plan
  variables { health_check_command = [] }
  expect_failures = [var.health_check_command]
}

run "reject_missing_executable" {
  command = plan
  variables { health_check_command = ["CMD"] }
  expect_failures = [var.health_check_command]
}

run "reject_invalid_prefix" {
  command = plan
  variables { health_check_command = ["SHELL", "probe"] }
  expect_failures = [var.health_check_command]
}

run "reject_blank_executable" {
  command = plan
  variables { health_check_command = ["CMD", " "] }
  expect_failures = [var.health_check_command]
}

run "reject_null_argument" {
  command = plan
  variables { health_check_command = ["CMD", "/app/honua-healthcheck", null] }
  expect_failures = [var.health_check_command]
}

run "reject_zero_port" {
  command = plan
  variables {
    health_check_command = ["CMD", "/app/honua-healthcheck"]
    health_check_port    = 0
  }
  expect_failures = [var.health_check_port]
}

run "reject_out_of_range_port" {
  command = plan
  variables {
    health_check_command = ["CMD", "/app/honua-healthcheck"]
    health_check_port    = 65536
  }
  expect_failures = [var.health_check_port]
}

run "reject_fractional_port" {
  command = plan
  variables {
    health_check_command = ["CMD", "/app/honua-healthcheck"]
    health_check_port    = 8080.5
  }
  expect_failures = [var.health_check_port]
}

run "reject_port_without_custom_command" {
  command = plan
  variables { health_check_port = 9090 }
  expect_failures = [aws_ecs_task_definition.this]
}

run "custom_shell_command_is_preserved" {
  command = plan
  variables { health_check_command = ["CMD-SHELL", "true"] }
  assert {
    condition     = jsonencode(local.container_health_check.command) == jsonencode(["CMD-SHELL", "true"])
    error_message = "Custom shell commands must be preserved when explicitly selected for a compatible image."
  }
}
