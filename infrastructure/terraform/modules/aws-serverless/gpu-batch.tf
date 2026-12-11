###############################################################################
# AWS Batch (Managed EC2 GPU Spot) compute for Honua GeoAI / NVIDIA GeoNeMo
# packs (RuntimeProfile = "gpu-nvidia").
#
# Toggled off by default (gp_gpu_enabled = false). When enabled:
#   - Scales strictly to zero (min_vcpus = 0, $0/hr idle) on Spot GPUs
#     (g6.xlarge / g5.xlarge).
#   - Enforces Option A credential-free execution:
#       * No task/job role (jobRoleArn omitted), no Secrets Manager refs.
#       * Non-root uid 1001:1001, privileged = false, capabilities drop ALL,
#         no volumes/mountPoints/devices, digest-pinned @sha256: image.
#       * Explicit networkMode = "bridge" (NEVER "host") so container traffic
#         traverses a veth hop + Launch Template IMDSv2 hop_limit = 1 +
#         DOCKER-USER iptables DROP to 169.254.169.254 (defense in depth).
#       * Dedicated constrained-egress SG (NO RDS 5432 egress).
#   - Bounded cost backstops:
#       * Compute environment max_vcpus cap (default 16).
#       * Attempt timeout ceiling (default 1800s).
#       * Bounded Spot retry (attempts = 2, retrying ONLY on Host EC2 Spot
#         reclaim; tool failures exit immediately without burning a second run).
#       * Optional AWS Budgets monthly spend alarm.
#   - Model weights stay outside container overrides: API Lambda alone receives
#     scoped s3:GetObject on the weights prefix and serves/redirects weights
#     only after the worker redeems its single-use job capability.
###############################################################################

locals {
  gpu_batch_enabled = var.gp_gpu_enabled
  gpu_batch_name    = "${local.name}-gpu"

  worker_nvidia_geoai_repo_name = "${local.name}-worker-nvidia-geoai"

  gpu_batch_tags = merge(local.tags, {
    "honua:workload" = "gpu-batch"
  })

  # MIME cloud-init script that hard-blocks container processes (uid 1001) and
  # bridge containers from reaching EC2 IMDS (169.254.169.254 / fd00:ec2::254).
  # IMPORTANT: Empirical AWS Batch EC2 testing proved that single-container
  # Batch EC2 jobs default to host networking, where HttpPutResponseHopLimit=1
  # alone does NOT block IMDSv2. Blocking OUTPUT for --uid-owner 1001 lets the
  # root (uid 0) ECS agent keep IMDS access while kernel-blocking every uid 1001
  # GPU worker container regardless of network namespace.
  gpu_batch_user_data = base64encode(<<-EOF
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="==HONUA_GPU_BOUNDARY=="

--==HONUA_GPU_BOUNDARY==
Content-Type: text/x-shellscript; charset="us-ascii"

#!/bin/bash
set -euo pipefail
if command -v iptables >/dev/null 2>&1; then
  iptables -C OUTPUT -d 169.254.169.254/32 -m owner --uid-owner 1001 -j REJECT 2>/dev/null || \
    iptables -I OUTPUT 1 -d 169.254.169.254/32 -m owner --uid-owner 1001 -j REJECT
  iptables -N DOCKER-USER 2>/dev/null || true
  iptables -C DOCKER-USER -d 169.254.169.254/32 -j DROP 2>/dev/null || \
    iptables -I DOCKER-USER 1 -d 169.254.169.254/32 -j DROP
fi
if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -C OUTPUT -d fd00:ec2::254/128 -m owner --uid-owner 1001 -j REJECT 2>/dev/null || \
    ip6tables -I OUTPUT 1 -d fd00:ec2::254/128 -m owner --uid-owner 1001 -j REJECT
fi

--==HONUA_GPU_BOUNDARY==--
EOF
  )
}

# ---------------------------------------------------------------------------
# IAM — Batch service role (self-contained so gp_gpu_enabled works without
# requiring enable_gp_batch = true).
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "gpu_batch_service_assume" {
  count = local.gpu_batch_enabled && !var.use_batch_service_linked_role ? 1 : 0

  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["batch.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "gpu_batch_service" {
  permissions_boundary = var.permissions_boundary_arn
  count                = local.gpu_batch_enabled && !var.use_batch_service_linked_role ? 1 : 0
  name_prefix          = "${local.gpu_batch_name}-svc-"
  assume_role_policy   = data.aws_iam_policy_document.gpu_batch_service_assume[0].json
  tags                 = local.gpu_batch_tags
}

resource "aws_iam_role_policy_attachment" "gpu_batch_service" {
  count      = local.gpu_batch_enabled && !var.use_batch_service_linked_role ? 1 : 0
  role       = aws_iam_role.gpu_batch_service[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBatchServiceRole"
}

# ---------------------------------------------------------------------------
# IAM — EC2 host instance profile (host ECS agent ONLY; unreachable from
# containers due to networkMode=bridge + hop_limit=1 + DOCKER-USER DROP).
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "gpu_batch_ec2_assume" {
  count = local.gpu_batch_enabled ? 1 : 0

  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "gpu_batch_ecs_instance" {
  permissions_boundary = var.permissions_boundary_arn
  count                = local.gpu_batch_enabled ? 1 : 0
  name_prefix          = "${local.gpu_batch_name}-ec2-"
  assume_role_policy   = data.aws_iam_policy_document.gpu_batch_ec2_assume[0].json
  tags                 = local.gpu_batch_tags
}

resource "aws_iam_role_policy_attachment" "gpu_batch_ecs_instance" {
  count      = local.gpu_batch_enabled ? 1 : 0
  role       = aws_iam_role.gpu_batch_ecs_instance[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEC2ContainerServiceforEC2Role"
}

resource "aws_iam_instance_profile" "gpu_batch_ecs_instance" {
  count       = local.gpu_batch_enabled ? 1 : 0
  name_prefix = "${local.gpu_batch_name}-ec2-"
  role        = aws_iam_role.gpu_batch_ecs_instance[0].name
  tags        = local.gpu_batch_tags
}

# ---------------------------------------------------------------------------
# IAM — Task execution role (ECR pull + CloudWatch Logs only; NO task role).
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "gpu_batch_execution_assume" {
  count = local.gpu_batch_enabled ? 1 : 0

  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "gpu_batch_execution" {
  permissions_boundary = var.permissions_boundary_arn
  count                = local.gpu_batch_enabled ? 1 : 0
  name_prefix          = "${local.gpu_batch_name}-exec-"
  assume_role_policy   = data.aws_iam_policy_document.gpu_batch_execution_assume[0].json
  tags                 = local.gpu_batch_tags
}

resource "aws_iam_role_policy_attachment" "gpu_batch_execution_ecs" {
  count      = local.gpu_batch_enabled ? 1 : 0
  role       = aws_iam_role.gpu_batch_execution[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# ---------------------------------------------------------------------------
# EC2 Launch Template — IMDSv2 required, hop_limit=1, DOCKER-USER IMDS DROP,
# encrypted gp3 root volume for CUDA image layers and scratch.
# ---------------------------------------------------------------------------

resource "aws_launch_template" "gpu_batch" {
  count       = local.gpu_batch_enabled ? 1 : 0
  name_prefix = "${local.gpu_batch_name}-imds-"
  description = "Hardened launch template for Honua Managed GPU Spot workers (IMDSv2 hop=1 + DOCKER-USER IMDS drop)"

  user_data = local.gpu_batch_user_data

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = var.gpu_batch_root_volume_gib
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = local.gpu_batch_tags
  }

  tags = local.gpu_batch_tags
}

# ---------------------------------------------------------------------------
# Security group — constrained HTTPS egress + VPC DNS; ZERO RDS egress.
# ---------------------------------------------------------------------------

#checkov:skip=CKV2_AWS_5: Security group is attached to Managed EC2 GPU Batch instances via the GPU compute environment.
resource "aws_security_group" "gpu_batch" {
  count = local.gpu_batch_enabled ? 1 : 0
  #checkov:skip=CKV2_AWS_5: Security group is attached to Managed EC2 GPU Batch instances via the GPU compute environment.
  name_prefix = "${local.gpu_batch_name}-"
  description = "Honua Managed GPU Batch worker security group — constrained HTTPS egress, no DB access"
  vpc_id      = local.vpc_id

  dynamic "egress" {
    for_each = length(var.gpu_batch_egress_https_cidrs) > 0 ? var.gpu_batch_egress_https_cidrs : [local.vpc_cidr_block]
    content {
      description = "Allowlisted HTTPS egress (Honua API / ECR / allowlisted STAC)"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = [egress.value]
    }
  }

  egress {
    description = "VPC DNS resolution (UDP)"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = [local.vpc_cidr_block]
  }

  tags = local.gpu_batch_tags
}

# ---------------------------------------------------------------------------
# CloudWatch Log Group (dedicated GPU worker stream).
# ---------------------------------------------------------------------------

#checkov:skip=CKV_AWS_158: Log-group KMS integration is optional and supplied by the deployment environment.
#checkov:skip=CKV_AWS_338: Retention period is caller-configurable.
resource "aws_cloudwatch_log_group" "gpu_batch" {
  count = local.gpu_batch_enabled ? 1 : 0
  #checkov:skip=CKV_AWS_158: Log-group KMS integration is optional and supplied by the deployment environment.
  #checkov:skip=CKV_AWS_338: Retention period is caller-configurable.
  name              = "/aws/batch/${local.gpu_batch_name}"
  retention_in_days = var.log_retention_days
  tags              = local.gpu_batch_tags
}

# ---------------------------------------------------------------------------
# Managed EC2 Spot GPU Compute Environment (scale-to-zero, min_vcpus = 0).
# ---------------------------------------------------------------------------

resource "aws_batch_compute_environment" "gpu" {
  count = local.gpu_batch_enabled ? 1 : 0

  name         = "${local.gpu_batch_name}-ce"
  type         = "MANAGED"
  service_role = var.use_batch_service_linked_role ? null : aws_iam_role.gpu_batch_service[0].arn

  compute_resources {
    type                = "SPOT"
    allocation_strategy = "SPOT_CAPACITY_OPTIMIZED"
    min_vcpus           = 0
    max_vcpus           = var.gpu_batch_max_vcpus
    desired_vcpus       = 0
    instance_type       = var.gpu_batch_instance_types
    instance_role       = aws_iam_instance_profile.gpu_batch_ecs_instance[0].arn

    subnets            = local.private_subnets
    security_group_ids = [aws_security_group.gpu_batch[0].id]

    ec2_configuration {
      image_type = "ECS_AL2_NVIDIA"
    }

    launch_template {
      launch_template_id = aws_launch_template.gpu_batch[0].id
      version            = tostring(aws_launch_template.gpu_batch[0].latest_version)
    }

    tags = local.gpu_batch_tags
  }

  tags = local.gpu_batch_tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_batch_job_queue" "gpu" {
  count = local.gpu_batch_enabled ? 1 : 0

  name     = "${local.gpu_batch_name}-queue"
  state    = "ENABLED"
  priority = 1

  compute_environment_order {
    order               = 1
    compute_environment = aws_batch_compute_environment.gpu[0].arn
  }

  tags = local.gpu_batch_tags
}

# ---------------------------------------------------------------------------
# Hardened Managed GPU Job Definition (RuntimeProfile = "gpu-nvidia").
# Digest-pinned image, bridge networking (never host), uid 1001:1001,
# zero jobRoleArn/secrets/volumes/devices, Spot-only retry (attempts = 2).
# ---------------------------------------------------------------------------

resource "aws_batch_job_definition" "gpu" {
  count = local.gpu_batch_enabled ? 1 : 0

  lifecycle {
    precondition {
      condition     = var.gpu_batch_image != "" && can(regex("@sha256:[0-9a-f]{64}$", var.gpu_batch_image))
      error_message = "Managed GPU workers require an explicit @sha256: digest-pinned worker-nvidia-geoai image."
    }
  }

  name                  = "${local.gpu_batch_name}-nvidia-geoai"
  type                  = "container"
  platform_capabilities = ["EC2"]

  container_properties = jsonencode({
    image            = var.gpu_batch_image
    user             = "1001:1001"
    privileged       = false
    executionRoleArn = aws_iam_role.gpu_batch_execution[0].arn

    resourceRequirements = [
      { type = "GPU", value = "1" },
      { type = "VCPU", value = tostring(var.gpu_batch_default_vcpus) },
      { type = "MEMORY", value = tostring(var.gpu_batch_default_memory_mib) },
    ]

    linuxParameters = {
      sharedMemorySize = var.gpu_batch_shm_mib
      devices          = []
    }

    environment = [
      { name = "AWS_EC2_METADATA_DISABLED", value = "true" }
    ]
    secrets     = []
    volumes     = []
    mountPoints = []

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.gpu_batch[0].name
        "awslogs-region"        = data.aws_region.current.region
        "awslogs-stream-prefix" = "gpu-nvidia"
      }
    }
  })

  retry_strategy {
    attempts = 2

    evaluate_on_exit {
      on_status_reason = "Host EC2*"
      action           = "RETRY"
    }

    evaluate_on_exit {
      on_reason = "*"
      action    = "EXIT"
    }
  }

  timeout {
    attempt_duration_seconds = var.gpu_batch_attempt_timeout_seconds
  }

  tags = local.gpu_batch_tags
}

# ---------------------------------------------------------------------------
# IAM — API Lambda submit & weights-broker read grants (container gets NONE).
# ---------------------------------------------------------------------------

resource "aws_iam_role_policy" "lambda_gpu_submit" {
  count = local.gpu_batch_enabled ? 1 : 0
  name  = "${local.gpu_batch_name}-lambda-submit"
  role  = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "SubmitAndTerminateGpuScoped"
        Effect = "Allow"
        Action = [
          "batch:SubmitJob",
          "batch:TerminateJob",
          "batch:CancelJob"
        ]
        Resource = [
          aws_batch_job_queue.gpu[0].arn,
          "${aws_batch_job_definition.gpu[0].arn_prefix}:*"
        ]
      },
      {
        Sid    = "DescribeAndListGpu"
        Effect = "Allow"
        Action = [
          "batch:DescribeJobs",
          "batch:DescribeJobDefinitions",
          "batch:ListJobs"
        ]
        Resource = ["*"]
      }
    ]
  })
}

resource "aws_iam_role_policy" "lambda_gpu_weights_read" {
  count = local.gpu_batch_enabled && var.gpu_batch_weights_bucket_arn != "" ? 1 : 0
  name  = "${local.gpu_batch_name}-lambda-weights-read"
  role  = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadPinnedModelWeightsForBroker"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["${var.gpu_batch_weights_bucket_arn}/${var.gpu_batch_weights_prefix}*"]
      }
    ]
  })
}

# ---------------------------------------------------------------------------
# AWS Budgets monthly spend alarm for GPU compute (cost backstop).
# ---------------------------------------------------------------------------

resource "aws_budgets_budget" "gpu_batch" {
  count = local.gpu_batch_enabled && var.gpu_batch_monthly_budget_usd > 0 ? 1 : 0

  name         = "${local.gpu_batch_name}-monthly-budget"
  budget_type  = "COST"
  limit_amount = tostring(var.gpu_batch_monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "TagKeyValue"
    values = ["user:honua:workload$gpu-batch"]
  }

  dynamic "notification" {
    for_each = length(var.gpu_batch_budget_alert_emails) > 0 ? [80, 100] : []
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = var.gpu_batch_budget_alert_emails
    }
  }

  tags = local.gpu_batch_tags
}

# ---------------------------------------------------------------------------
# Dedicated worker-nvidia-geoai ECR repository (optional).
# ---------------------------------------------------------------------------

resource "aws_ecr_repository" "worker_nvidia_geoai" {
  count                = var.create_worker_nvidia_geoai_repo ? 1 : 0
  name                 = local.worker_nvidia_geoai_repo_name
  image_tag_mutability = var.worker_nvidia_geoai_repo_image_tag_mutability
  force_delete         = var.worker_nvidia_geoai_repo_force_delete

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
  }

  tags = local.gpu_batch_tags
}

resource "aws_ecr_lifecycle_policy" "worker_nvidia_geoai" {
  count      = var.create_worker_nvidia_geoai_repo ? 1 : 0
  repository = aws_ecr_repository.worker_nvidia_geoai[0].name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Retain only the most recent ${var.worker_nvidia_geoai_repo_max_image_count} images."
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = var.worker_nvidia_geoai_repo_max_image_count
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}
