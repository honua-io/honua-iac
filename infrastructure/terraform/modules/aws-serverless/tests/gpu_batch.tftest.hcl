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
      id             = "lt-0123456789abcdef0"
      latest_version = 1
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
      revision   = 1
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
    condition = (
      length(aws_batch_compute_environment.gpu) == 0 &&
      length(aws_batch_job_queue.gpu) == 0 &&
      length(aws_batch_job_definition.gpu) == 0 &&
      length(aws_cloudwatch_log_metric_filter.gpu_batch_errors) == 0 &&
      length(aws_cloudwatch_metric_alarm.gpu_batch_job_errors) == 0 &&
      length(aws_iam_role_policy.control_plane_events_gpu_batch) == 0
    )
    error_message = "Leaving gp_gpu_enabled = false must create zero GPU Batch, alarm, or event-IAM resources."
  }

  assert {
    condition = (
      output.gpu_batch_compute_environment_arn == null &&
      output.gpu_batch_job_queue_arn == null &&
      output.gpu_batch_job_definition_arn == null &&
      output.worker_nvidia_geoai_repository_url == null
    )
    error_message = "GPU outputs must be null when gp_gpu_enabled = false."
  }

  assert {
    condition = (
      !contains(keys(local.lambda_environment), "Features__GpuPacks__Enabled") &&
      !contains(keys(local.runtime_settings_document.ControlPlane), "AwsBatch")
    )
    error_message = "GPU env vars and ControlPlane:AwsBatch runtime settings must be omitted when gp_gpu_enabled = false."
  }
}

run "gp_gpu_enabled_enforces_hardening_wiring_iam_and_observability" {
  command = apply

  variables {
    gp_gpu_enabled                   = true
    enable_control_plane_events      = true
    enable_dashboard                 = true
    gpu_batch_image                  = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-worker-nvidia-geoai@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    gpu_batch_weights_bucket_enabled = true
    gpu_batch_weights_bucket_arn     = "arn:aws:s3:::honua-geonemo-weights"
    gpu_batch_weights_kms_key_arn    = "arn:aws:kms:us-east-1:123456789012:key/33333333-3333-3333-3333-333333333333"
    gpu_batch_log_group_kms_key_arn  = "arn:aws:kms:us-east-1:123456789012:key/44444444-4444-4444-4444-444444444444"
    gpu_batch_monthly_budget_usd     = 150
    gpu_batch_budget_alert_emails    = ["ops@honua.io"]
    gpu_batch_budget_sns_topic_arns  = ["arn:aws:sns:us-east-1:123456789012:honua-gpu-alerts"]
    create_worker_nvidia_geoai_repo  = true
  }

  assert {
    condition = (
      aws_launch_template.gpu_batch[0].metadata_options[0].http_tokens == "required" &&
      aws_launch_template.gpu_batch[0].metadata_options[0].http_put_response_hop_limit == 1 &&
      contains([for ts in aws_launch_template.gpu_batch[0].tag_specifications : ts.resource_type], "instance") &&
      contains([for ts in aws_launch_template.gpu_batch[0].tag_specifications : ts.resource_type], "volume")
    )
    error_message = "GPU Launch Template must enforce IMDSv2 hop_limit = 1 and tag both instance and volume resources for AWS Budgets."
  }

  assert {
    condition = (
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "--uid-owner 1001") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "169.254.169.254/32") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "169.254.170.2/32") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "169.254.169.250/32") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "127.0.0.1/32 -p tcp --dport 51678") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "::1/128 -p tcp --dport 51678") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "ip6tables -N DOCKER-USER") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "ip6tables -C DOCKER-USER -d fd00:ec2::254/128 -j DROP") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "iptables-save") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "ip6tables-save") &&
      strcontains(base64decode(aws_launch_template.gpu_batch[0].user_data), "honua-gpu-imds-block.service")
    )
    error_message = "GPU Launch Template user_data must persistently block IPv4/IPv6 IMDS, ECS task metadata, link-local metadata, and ECS Agent loopback (51678) across both OUTPUT and DOCKER-USER."
  }

  assert {
    condition = (
      aws_batch_compute_environment.gpu[0].name_prefix == "${local.gpu_batch_name}-ce-" &&
      aws_batch_compute_environment.gpu[0].compute_resources[0].type == "SPOT" &&
      aws_batch_compute_environment.gpu[0].compute_resources[0].allocation_strategy == "SPOT_PRICE_CAPACITY_OPTIMIZED" &&
      aws_batch_compute_environment.gpu[0].compute_resources[0].min_vcpus == 0 &&
      aws_batch_compute_environment.gpu[0].compute_resources[0].max_vcpus == 16 &&
      aws_batch_compute_environment.gpu[0].compute_resources[0].ec2_configuration[0].image_type == "ECS_AL2_NVIDIA" &&
      length(aws_batch_compute_environment.gpu[0].compute_resources[0].instance_type) == 5 &&
      contains(aws_batch_compute_environment.gpu[0].compute_resources[0].instance_type, "g4dn.xlarge") &&
      contains(aws_batch_compute_environment.gpu[0].compute_resources[0].instance_type, "g6.2xlarge")
    )
    error_message = "GPU compute environment must use name_prefix, SPOT_PRICE_CAPACITY_OPTIMIZED, scale-to-zero default, broadened 5-type Spot pool, and ECS_AL2_NVIDIA default AMI."
  }

  assert {
    condition = (
      length([for e in aws_security_group.gpu_batch[0].egress : e if e.from_port == 5432 || e.to_port == 5432]) == 0 &&
      length([for e in aws_security_group.gpu_batch[0].egress : e if e.from_port == 53 && e.protocol == "udp"]) == 1 &&
      length([for e in aws_security_group.gpu_batch[0].egress : e if e.from_port == 53 && e.protocol == "tcp"]) == 1 &&
      length([for e in aws_security_group.gpu_batch[0].egress : e if e.from_port == 443 && contains(e.cidr_blocks, "0.0.0.0/0")]) == 1
    )
    error_message = "GPU Batch security group must block PostgreSQL (5432), allow both UDP/53 and TCP/53 VPC DNS, and allow NAT TCP/443 by default so ECS/ECR work without VPC endpoints."
  }

  assert {
    condition     = aws_cloudwatch_log_group.gpu_batch[0].kms_key_id == "arn:aws:kms:us-east-1:123456789012:key/44444444-4444-4444-4444-444444444444"
    error_message = "GPU CloudWatch Log Group must apply optional gpu_batch_log_group_kms_key_arn."
  }

  assert {
    condition = (
      aws_batch_job_definition.gpu[0].deregister_on_new_revision == true &&
      !contains(keys(jsondecode(aws_batch_job_definition.gpu[0].container_properties)), "networkMode") &&
      jsondecode(aws_batch_job_definition.gpu[0].container_properties).user == "1001:1001" &&
      jsondecode(aws_batch_job_definition.gpu[0].container_properties).privileged == false &&
      jsondecode(aws_batch_job_definition.gpu[0].container_properties).readonlyRootFilesystem == true &&
      jsondecode(aws_batch_job_definition.gpu[0].container_properties).linuxParameters.capabilities.drop == ["ALL"] &&
      length(jsondecode(aws_batch_job_definition.gpu[0].container_properties).linuxParameters.tmpfs) == 2 &&
      length(jsondecode(aws_batch_job_definition.gpu[0].container_properties).ulimits) == 3 &&
      one([for r in jsondecode(aws_batch_job_definition.gpu[0].container_properties).resourceRequirements : r.value if r.type == "MEMORY"]) == "12288" &&
      jsondecode(aws_batch_job_definition.gpu[0].container_properties).logConfiguration.options["awslogs-region"] == "us-east-1" &&
      !contains(keys(jsondecode(aws_batch_job_definition.gpu[0].container_properties)), "jobRoleArn") &&
      length(jsondecode(aws_batch_job_definition.gpu[0].container_properties).secrets) == 0 &&
      length(jsondecode(aws_batch_job_definition.gpu[0].container_properties).volumes) == 0 &&
      length(jsondecode(aws_batch_job_definition.gpu[0].container_properties).mountPoints) == 0 &&
      length(jsondecode(aws_batch_job_definition.gpu[0].container_properties).linuxParameters.devices) == 0
    )
    error_message = "GPU job definition must enforce uid 1001:1001, non-privileged, readonlyRootFilesystem, capabilities drop ALL, tmpfs scratch, ulimits, 12288 MiB default memory, v5-compatible region, and zero jobRoleArn/secrets/volumes/mountPoints/devices."
  }

  assert {
    condition = (
      aws_batch_job_definition.gpu[0].retry_strategy[0].attempts == 1 &&
      length(aws_batch_job_definition.gpu[0].retry_strategy[0].evaluate_on_exit) == 0 &&
      aws_batch_job_definition.gpu[0].timeout[0].attempt_duration_seconds == 1800
    )
    error_message = "GPU job definition must enforce single-attempt Batch execution (attempts = 1; control plane drives Spot retries with fresh redemption codes) and 1800s timeout ceiling."
  }

  assert {
    condition = (
      anytrue([for c in data.aws_iam_policy_document.gpu_batch_service_assume[0].statement[0].condition : c.variable == "aws:SourceAccount"]) &&
      anytrue([for c in data.aws_iam_policy_document.gpu_batch_ec2_assume[0].statement[0].condition : c.variable == "aws:SourceAccount"]) &&
      anytrue([for c in data.aws_iam_policy_document.gpu_batch_execution_assume[0].statement[0].condition : c.variable == "aws:SourceAccount"])
    )
    error_message = "All 3 GPU Batch assume-role policies must include an aws:SourceAccount condition."
  }

  assert {
    condition = (
      length(aws_iam_role_policy.control_plane_events_gpu_batch) == 1 &&
      anytrue([
        for s in jsondecode(aws_iam_role_policy.lambda_gpu_submit[0].policy).Statement :
        s.Sid == "CancelAndTerminateGpuBatchJobsScoped" &&
        contains(s.Action, "batch:CancelJob") &&
        contains(s.Action, "batch:TerminateJob") &&
        s.Resource == ["arn:aws:batch:us-east-1:123456789012:job/*"] &&
        s.Condition.StringEquals["aws:ResourceTag/honua:stack"] == local.name
      ]) &&
      anytrue([
        for s in jsondecode(aws_iam_role_policy.control_plane_events_gpu_batch[0].policy).Statement :
        s.Sid == "SubmitGpuBatchJobsScoped" && contains(s.Action, "batch:SubmitJob")
      ]) &&
      anytrue([
        for s in jsondecode(aws_iam_role_policy.control_plane_events_gpu_batch[0].policy).Statement :
        s.Sid == "CancelAndTerminateGpuBatchJobsScoped" && contains(s.Action, "batch:TerminateJob")
      ])
    )
    error_message = "Both API Lambda and control_plane_events roles must have GPU Batch SubmitJob, Describe/List, and honua:stack-scoped CancelJob/TerminateJob on batch:job/*."
  }

  assert {
    condition = (
      length(aws_iam_role_policy.lambda_gpu_weights_read) == 1 &&
      anytrue([
        for s in jsondecode(aws_iam_role_policy.lambda_gpu_weights_read[0].policy).Statement :
        s.Sid == "ReadPinnedModelWeightsForBroker" &&
        s.Resource == ["arn:aws:s3:::honua-geonemo-weights/models/*"]
      ]) &&
      anytrue([
        for s in jsondecode(aws_iam_role_policy.lambda_gpu_weights_read[0].policy).Statement :
        s.Sid == "DecryptPinnedModelWeightsForBroker" &&
        s.Action == ["kms:Decrypt"] &&
        s.Resource == ["arn:aws:kms:us-east-1:123456789012:key/33333333-3333-3333-3333-333333333333"]
      ])
    )
    error_message = "Weights read policy must gate on gpu_batch_weights_bucket_enabled, scope S3 prefix, and grant kms:Decrypt when gpu_batch_weights_kms_key_arn is set."
  }

  assert {
    condition = (
      aws_lambda_function.this.environment[0].variables["Features__GpuPacks__Enabled"] == "true" &&
      aws_lambda_function.this.environment[0].variables["ControlPlane__ExecutionWorkloads__0__RuntimeProfile"] == "gpu-nvidia" &&
      aws_lambda_function.this.environment[0].variables["ControlPlane__ExecutionWorkloads__0__ParameterEntries__0__Key"] == "batch.job_queue_arn" &&
      aws_lambda_function.this.environment[0].variables["ControlPlane__ExecutionWorkloads__0__ParameterEntries__0__Value"] == aws_batch_job_queue.gpu[0].arn &&
      aws_lambda_function.this.environment[0].variables["ControlPlane__ExecutionWorkloads__0__ParameterEntries__1__Key"] == "batch.job_definition_arn" &&
      aws_lambda_function.this.environment[0].variables["ControlPlane__ExecutionWorkloads__0__ParameterEntries__1__Value"] == aws_batch_job_definition.gpu[0].arn &&
      aws_lambda_function.this.environment[0].variables["Features__GpuPacks__WeightsBucketArn"] == "arn:aws:s3:::honua-geonemo-weights" &&
      aws_lambda_function.this.environment[0].variables["Features__GpuPacks__WeightsPrefix"] == "models/" &&
      local.runtime_settings_document.ControlPlane.AwsBatch.StackName == local.name &&
      local.lambda_environment_bytes.api <= local.lambda_environment_limit_bytes
    )
    error_message = "Lambda environment and runtime settings must wire Features__GpuPacks__Enabled, GPU Batch queue/job-def ARNs, weights bucket/prefix, and ControlPlane:AwsBatch:StackName within the 4 KB limit."
  }

  assert {
    condition = (
      length(aws_budgets_budget.gpu_batch) == 1 &&
      length(aws_budgets_budget.gpu_batch[0].notification) == 3 &&
      anytrue([for n in aws_budgets_budget.gpu_batch[0].notification : n.notification_type == "FORECASTED" && n.threshold == 100 && contains(n.subscriber_sns_topic_arns, "arn:aws:sns:us-east-1:123456789012:honua-gpu-alerts")]) &&
      anytrue([for n in aws_budgets_budget.gpu_batch[0].notification : n.notification_type == "ACTUAL" && n.threshold == 80 && contains(n.subscriber_email_addresses, "ops@honua.io")])
    )
    error_message = "GPU AWS Budget must configure 80%/100% ACTUAL and 100% FORECASTED alerts to email and SNS subscribers."
  }

  assert {
    condition = (
      length(aws_cloudwatch_log_metric_filter.gpu_batch_errors) == 1 &&
      length(aws_cloudwatch_metric_alarm.gpu_batch_job_errors) == 1 &&
      length(aws_cloudwatch_metric_alarm.gpu_batch_reconcile_errors) == 1 &&
      strcontains(aws_cloudwatch_dashboard.serverless[0].dashboard_body, "GPU Batch")
    )
    error_message = "GPU Batch CloudWatch dashboard widgets, log metric filter, and alarms must be created when gp_gpu_enabled = true."
  }
}

run "gp_gpu_warm_pool_al2023_vpc_endpoints_and_rollback_retention" {
  command = plan

  variables {
    enable_gp_batch                        = true
    gp_batch_image                         = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-server@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
    gp_batch_retain_prior_definitions      = true
    gp_gpu_enabled                         = true
    gpu_batch_image                        = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-worker-nvidia-geoai@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    gpu_batch_warm_min_vcpus               = 4
    gpu_batch_ami_type                     = "ECS_AL2023_NVIDIA"
    gpu_batch_egress_vpc_endpoints_only    = true
    gpu_batch_egress_https_prefix_list_ids = ["pl-63a5400a"]
  }

  assert {
    condition = (
      aws_batch_compute_environment.gpu[0].compute_resources[0].min_vcpus == 4 &&
      aws_batch_compute_environment.gpu[0].compute_resources[0].desired_vcpus == 4 &&
      aws_batch_compute_environment.gpu[0].compute_resources[0].ec2_configuration[0].image_type == "ECS_AL2023_NVIDIA" &&
      aws_batch_job_definition.gpu[0].deregister_on_new_revision == false &&
      output.gp_batch_prior_definitions_retained == true
    )
    error_message = "Warm pool min/desired vCPUs, ECS_AL2023_NVIDIA AMI, and rollback definition retention must be wired cleanly."
  }

  assert {
    condition = (
      length([for e in aws_security_group.gpu_batch[0].egress : e if e.from_port == 443 && contains(coalesce(e.cidr_blocks, []), "0.0.0.0/0")]) == 0 &&
      length([for e in aws_security_group.gpu_batch[0].egress : e if e.from_port == 443 && contains(coalesce(e.cidr_blocks, []), local.vpc_cidr_block)]) == 1 &&
      length([for e in aws_security_group.gpu_batch[0].egress : e if e.from_port == 443 && contains(coalesce(e.prefix_list_ids, []), "pl-63a5400a")]) == 1
    )
    error_message = "VPC-endpoint-only mode must restrict TCP/443 egress to VPC CIDR and configured prefix lists (no 0.0.0.0/0)."
  }

  assert {
    condition = (
      local.lambda_environment["ControlPlane__ExecutionWorkloads__0__WorkloadId"] == var.gp_batch_workload_id &&
      local.lambda_environment["ControlPlane__ExecutionWorkloads__1__WorkloadId"] == var.gpu_batch_workload_id &&
      local.lambda_environment["ControlPlane__ExecutionWorkloads__1__RuntimeProfile"] == "gpu-nvidia" &&
      local.lambda_environment_bytes.api <= local.lambda_environment_limit_bytes
    )
    error_message = "Enabling both Fargate GP Batch and Managed GPU Batch must register non-overlapping ExecutionWorkloads indices 0 and 1 within the 4 KB Lambda env limit."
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

run "gp_gpu_enabled_rejects_bounded_cell_without_service_linked_role" {
  command = plan

  variables {
    gp_gpu_enabled                = true
    gpu_batch_image               = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-worker-nvidia-geoai@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    permissions_boundary_arn      = "arn:aws:iam::123456789012:policy/honua-workload-boundary"
    use_batch_service_linked_role = false
  }

  expect_failures = [
    aws_batch_compute_environment.gpu,
  ]
}

run "gp_gpu_enabled_rejects_default_vcpus_above_max" {
  command = plan

  variables {
    gp_gpu_enabled          = true
    gpu_batch_image         = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-worker-nvidia-geoai@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    gpu_batch_max_vcpus     = 16
    gpu_batch_default_vcpus = 32
  }

  expect_failures = [
    aws_batch_job_definition.gpu,
  ]
}

run "gp_gpu_enabled_rejects_warm_min_vcpus_above_max" {
  command = plan

  variables {
    gp_gpu_enabled           = true
    gpu_batch_image          = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-worker-nvidia-geoai@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    gpu_batch_max_vcpus      = 16
    gpu_batch_warm_min_vcpus = 32
  }

  expect_failures = [
    aws_batch_compute_environment.gpu,
  ]
}

run "gp_gpu_enabled_rejects_invalid_weights_prefix" {
  command = plan

  variables {
    gp_gpu_enabled           = true
    gpu_batch_image          = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-worker-nvidia-geoai@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    gpu_batch_weights_prefix = "/models/../escape/"
  }

  expect_failures = [
    var.gpu_batch_weights_prefix,
  ]
}

run "gp_gpu_enabled_rejects_weights_enabled_without_bucket_arn" {
  command = plan

  variables {
    gp_gpu_enabled                   = true
    gpu_batch_image                  = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-worker-nvidia-geoai@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    gpu_batch_weights_bucket_enabled = true
    gpu_batch_weights_bucket_arn     = ""
  }

  expect_failures = [
    aws_iam_role_policy.lambda_gpu_weights_read,
  ]
}

run "gp_gpu_enabled_rejects_invalid_ami_type" {
  command = plan

  variables {
    gp_gpu_enabled     = true
    gpu_batch_image    = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-worker-nvidia-geoai@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    gpu_batch_ami_type = "ECS_AL2"
  }

  expect_failures = [
    var.gpu_batch_ami_type,
  ]
}
