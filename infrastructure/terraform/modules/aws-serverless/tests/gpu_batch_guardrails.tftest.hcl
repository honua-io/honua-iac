mock_provider "aws" {
  source = "./tests/mocks/aws"
}

mock_provider "random" {}
mock_provider "null" {}

variables {
  managed_key_custody = {
    key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/11111111-1111-1111-1111-111111111111"
    connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/22222222-2222-2222-2222-222222222222"
  }
  audit_chain_key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:operator-audit-chain-AbC123"
  image                      = "123456789012.dkr.ecr.us-east-1.amazonaws.com/honua-server@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  admin_password             = "Synthetic-Terraform-Test-Admin-4721!aA1"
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
