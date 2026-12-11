###############################################################################
# AWS Batch (Managed EC2 GPU Spot) compute for Honua GeoAI / NVIDIA GeoNeMo
# packs and GPU raster workloads (RuntimeProfile = "gpu-nvidia").
#
# Toggled off by default (gp_gpu_enabled = false). When enabled:
#   - Scales to zero by default (min_vcpus = 0, $0/hr idle) across a diversified
#     Spot GPU pool (g6.xlarge, g5.xlarge, g4dn.xlarge, g6.2xlarge, g5.2xlarge)
#     using SPOT_PRICE_CAPACITY_OPTIMIZED; operators may opt into a warm pool
#     via gpu_batch_warm_min_vcpus.
#   - Enforces Option A credential-free execution:
#       * No task/job role (jobRoleArn omitted), no Secrets Manager refs.
#       * Non-root uid 1001:1001, privileged = false, readonlyRootFilesystem =
#         true, linuxParameters.capabilities.drop = ["ALL"], ulimits, tmpfs
#         scratch for /tmp and /work, no volumes/mountPoints/devices, and a
#         digest-pinned @sha256: image.
#       * Single-container EC2 Batch jobs default to host networking (networkMode
#         is omitted). Isolation relies on Launch Template IMDSv2 hop_limit = 1
#         + persistent host iptables/ip6tables rules blocking uid 1001 OUTPUT
#         and DOCKER-USER traffic to 169.254.169.254, 169.254.170.2,
#         169.254.169.250, 127.0.0.1:51678, fd00:ec2::254, and [::1]:51678 +
#         AWS_EC2_METADATA_DISABLED=true.
#       * Dedicated security group with TCP/53 + UDP/53 VPC DNS, configurable
#         HTTPS egress (NAT or VPC-endpoint-only), and ZERO RDS (5432) egress.
#   - Bounded cost backstops:
#       * Compute environment max_vcpus cap (default 16).
#       * Attempt timeout ceiling (default 1800s).
#       * Single-attempt Batch execution (retry_strategy attempts = 1); Spot
#         reclaim retries are driven by ExecutionJobReconciler so every attempt
#         receives a fresh single-use HONUA_JOB_REDEMPTION_CODE.
#       * Optional AWS Budgets monthly spend alarm (80%/100% ACTUAL + 100%
#         FORECASTED via email and/or SNS; requires activating the
#         honua:workload cost-allocation tag once per AWS billing account).
#   - Model weights stay outside container overrides: API Lambda alone receives
#     scoped s3:GetObject (and optional kms:Decrypt) on the weights prefix and
#     brokers weights only after the worker redeems its single-use capability.
#
# Two-step disable / teardown guidance:
#   Before toggling gp_gpu_enabled from true -> false on a live stack, first
#   drain or terminate RUNNING/RUNNABLE GPU jobs and wait for Spot instances to
#   scale to 0 so AWS Batch does not block destroying the queue, CE, SG, or
#   instance profile.
###############################################################################

locals {
  gpu_batch_enabled = var.gp_gpu_enabled
  gpu_batch_name    = "${local.name}-gpu"

  worker_nvidia_geoai_repo_name = "${local.name}-worker-nvidia-geoai"

  gpu_batch_tags = merge(local.tags, {
    "honua:workload" = "gpu-batch"
  })

  gpu_batch_workload_index   = local.gp_batch_enabled ? 1 : 0
  gpu_batch_job_arn_wildcard = "arn:${data.aws_partition.current.partition}:batch:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:job/*"

  gpu_batch_egress_https_cidrs = length(var.gpu_batch_egress_https_cidrs) > 0 ? var.gpu_batch_egress_https_cidrs : (
    var.gpu_batch_egress_vpc_endpoints_only ? [local.vpc_cidr_block] : ["0.0.0.0/0"]
  )

  gpu_batch_has_budget_subscribers = length(var.gpu_batch_budget_alert_emails) > 0 || length(var.gpu_batch_budget_sns_topic_arns) > 0
  gpu_batch_budget_notifications = local.gpu_batch_has_budget_subscribers ? {
    actual_80 = {
      threshold         = 80
      notification_type = "ACTUAL"
    }
    actual_100 = {
      threshold         = 100
      notification_type = "ACTUAL"
    }
    forecasted_100 = {
      threshold         = 100
      notification_type = "FORECASTED"
    }
  } : {}

  # Plan-time-known ControlPlane settings merged into runtime-settings.tf when
  # gp_gpu_enabled = true so AwsBatchComputeBackend always stamps honua:stack
  # on submitted Batch jobs (matching CancelJob/TerminateJob IAM tag scoping).
  gpu_batch_control_plane_settings = local.gpu_batch_enabled ? {
    AwsBatch = {
      StackName = local.name
    }
  } : {}

  # Lambda environment variables injected into the API Lambda (and inherited by
  # control-plane event Lambdas) when gp_gpu_enabled = true.
  gpu_batch_environment = local.gpu_batch_enabled ? merge(
    {
      Features__GpuPacks__Enabled                                                                       = "true"
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__WorkloadId"                 = var.gpu_batch_workload_id
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__WorkloadName"               = var.gpu_batch_workload_name
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__TargetKind"                 = "AwsBatch"
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__Backend"                    = "honua-aws-batch"
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__Kind"                       = "Geoprocessing"
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__RuntimeProfile"             = "gpu-nvidia"
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__ArtifactReference"          = var.gpu_batch_image
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__ParameterEntries__0__Key"   = "batch.job_queue_arn"
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__ParameterEntries__0__Value" = aws_batch_job_queue.gpu[0].arn
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__ParameterEntries__1__Key"   = "batch.job_definition_arn"
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__ParameterEntries__1__Value" = aws_batch_job_definition.gpu[0].arn
    },
    var.gpu_batch_weights_bucket_enabled ? {
      Features__GpuPacks__WeightsBucketArn = var.gpu_batch_weights_bucket_arn
      Features__GpuPacks__WeightsPrefix    = var.gpu_batch_weights_prefix
    } : {},
  ) : {}

  # Same-length plan-time stand-ins for apply-time GPU ARNs so the 4 KB Lambda
  # environment budget check remains plan-time deterministic on first apply.
  gpu_batch_environment_size_stand_ins = local.gpu_batch_enabled ? merge(
    {
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__ParameterEntries__0__Value" = "arn:${data.aws_partition.current.partition}:batch:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:job-queue/${local.gpu_batch_name}-queue"
      "ControlPlane__ExecutionWorkloads__${local.gpu_batch_workload_index}__ParameterEntries__1__Value" = "arn:${data.aws_partition.current.partition}:batch:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:job-definition/${local.gpu_batch_name}-nvidia-geoai:000"
    },
    var.gpu_batch_weights_bucket_enabled ? {
      Features__GpuPacks__WeightsBucketArn = "arn:${data.aws_partition.current.partition}:s3:::honua-gpu-weights-bucket-000000000000"
    } : {},
  ) : {}

  # Shared least-privilege GPU Batch IAM policy JSON attached to both the API
  # Lambda role and (when enabled) the control-plane events Lambda role.
  gpu_batch_iam_policy_json = local.gpu_batch_enabled ? jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "SubmitGpuBatchJobsScoped"
        Effect = "Allow"
        Action = [
          "batch:SubmitJob"
        ]
        Resource = [
          aws_batch_job_queue.gpu[0].arn,
          "${aws_batch_job_definition.gpu[0].arn_prefix}:*"
        ]
      },
      {
        Sid    = "TagGpuBatchJobsScoped"
        Effect = "Allow"
        Action = [
          "batch:TagResource"
        ]
        Resource = [
          local.gpu_batch_job_arn_wildcard
        ]
        Condition = {
          StringEquals = {
            "aws:RequestTag/honua:stack" = local.name
          }
        }
      },
      {
        Sid    = "CancelAndTerminateGpuBatchJobsScoped"
        Effect = "Allow"
        Action = [
          "batch:CancelJob",
          "batch:TerminateJob"
        ]
        Resource = [
          local.gpu_batch_job_arn_wildcard
        ]
        Condition = {
          StringEquals = {
            "aws:ResourceTag/honua:stack" = local.name
          }
        }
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
  }) : ""

  # MIME cloud-init script that hard-blocks container processes (uid 1001) and
  # bridge containers from reaching EC2 IMDS, ECS task metadata, link-local
  # metadata services, and the host ECS Agent loopback (port 51678), and
  # persists both iptables and ip6tables rules across host reboots via a
  # systemd unit and /etc/sysconfig/ip{,6}tables.
  gpu_batch_user_data = base64encode(<<-EOF
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="==HONUA_GPU_BOUNDARY=="

--==HONUA_GPU_BOUNDARY==
Content-Type: text/x-shellscript; charset="us-ascii"

#!/bin/bash
set -euo pipefail

install -d -m 0755 /usr/local/sbin
cat <<'SCRIPT' >/usr/local/sbin/honua-gpu-imds-block.sh
#!/bin/bash
set -euo pipefail

if command -v iptables >/dev/null 2>&1; then
  for dst in 169.254.169.254/32 169.254.170.2/32 169.254.169.250/32; do
    iptables -C OUTPUT -d "$dst" -m owner --uid-owner 1001 -j REJECT 2>/dev/null || \
      iptables -I OUTPUT 1 -d "$dst" -m owner --uid-owner 1001 -j REJECT
  done
  iptables -C OUTPUT -d 127.0.0.1/32 -p tcp --dport 51678 -m owner --uid-owner 1001 -j REJECT 2>/dev/null || \
    iptables -I OUTPUT 1 -d 127.0.0.1/32 -p tcp --dport 51678 -m owner --uid-owner 1001 -j REJECT

  iptables -N DOCKER-USER 2>/dev/null || true
  for dst in 169.254.169.254/32 169.254.170.2/32 169.254.169.250/32; do
    iptables -C DOCKER-USER -d "$dst" -j DROP 2>/dev/null || \
      iptables -I DOCKER-USER 1 -d "$dst" -j DROP
  done
fi

if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -C OUTPUT -d fd00:ec2::254/128 -m owner --uid-owner 1001 -j REJECT 2>/dev/null || \
    ip6tables -I OUTPUT 1 -d fd00:ec2::254/128 -m owner --uid-owner 1001 -j REJECT
  ip6tables -C OUTPUT -d ::1/128 -p tcp --dport 51678 -m owner --uid-owner 1001 -j REJECT 2>/dev/null || \
    ip6tables -I OUTPUT 1 -d ::1/128 -p tcp --dport 51678 -m owner --uid-owner 1001 -j REJECT

  ip6tables -N DOCKER-USER 2>/dev/null || true
  ip6tables -C DOCKER-USER -d fd00:ec2::254/128 -j DROP 2>/dev/null || \
    ip6tables -I DOCKER-USER 1 -d fd00:ec2::254/128 -j DROP
fi

if [[ -d /etc/sysconfig ]]; then
  if command -v iptables-save >/dev/null 2>&1; then
    iptables-save >/etc/sysconfig/iptables
  fi
  if command -v ip6tables-save >/dev/null 2>&1; then
    ip6tables-save >/etc/sysconfig/ip6tables
  fi
fi
SCRIPT
chmod 0755 /usr/local/sbin/honua-gpu-imds-block.sh
/usr/local/sbin/honua-gpu-imds-block.sh

if command -v systemctl >/dev/null 2>&1 && [[ -d /etc/systemd/system ]]; then
  cat <<'UNIT' >/etc/systemd/system/honua-gpu-imds-block.service
[Unit]
Description=Honua GPU worker IMDS and ECS agent firewall hardening
DefaultDependencies=no
After=network-pre.target
Before=docker.service ecs.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/honua-gpu-imds-block.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable honua-gpu-imds-block.service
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
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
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
# uid 1001 GPU containers due to IMDSv2 hop_limit=1 + persistent host
# iptables/ip6tables OUTPUT --uid-owner 1001 REJECT and DOCKER-USER DROP).
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "gpu_batch_ec2_assume" {
  count = local.gpu_batch_enabled ? 1 : 0

  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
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
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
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
# EC2 Launch Template — IMDSv2 required, hop_limit=1, persistent host
# iptables/ip6tables IMDS & ECS-agent blocks, encrypted gp3 root volume
# tagged for AWS Budgets cost allocation.
# ---------------------------------------------------------------------------

resource "aws_launch_template" "gpu_batch" {
  count       = local.gpu_batch_enabled ? 1 : 0
  name_prefix = "${local.gpu_batch_name}-imds-"
  description = "Hardened launch template for Honua Managed GPU Spot workers (IMDSv2 hop=1 + persistent iptables/ip6tables isolation)"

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

  tag_specifications {
    resource_type = "volume"
    tags          = local.gpu_batch_tags
  }

  tags = local.gpu_batch_tags

  lifecycle {
    create_before_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Security group — HTTPS egress + VPC DNS (UDP & TCP); ZERO RDS (5432) egress.
#
# Private subnets without ECS/ECR/CloudWatch/S3 VPC endpoints require outbound
# TCP/443 via NAT so the EC2 ECS agent can register and pull images. Operators
# running private VPC endpoints can set gpu_batch_egress_vpc_endpoints_only =
# true (plus gpu_batch_egress_https_prefix_list_ids for S3 ECR layers) or supply
# an explicit CIDR allowlist via gpu_batch_egress_https_cidrs.
# ---------------------------------------------------------------------------

#checkov:skip=CKV2_AWS_5: Security group is attached to Managed EC2 GPU Batch instances via the GPU compute environment.
resource "aws_security_group" "gpu_batch" {
  count = local.gpu_batch_enabled ? 1 : 0
  #checkov:skip=CKV2_AWS_5: Security group is attached to Managed EC2 GPU Batch instances via the GPU compute environment.
  name_prefix = "${local.gpu_batch_name}-"
  description = "Honua Managed GPU Batch worker security group — HTTPS egress + VPC DNS, no DB access"
  vpc_id      = local.vpc_id

  dynamic "egress" {
    for_each = local.gpu_batch_egress_https_cidrs
    content {
      description = "Outbound HTTPS (ECS agent / ECR / CloudWatch Logs / Honua API / allowlisted STAC)"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = [egress.value]
    }
  }

  dynamic "egress" {
    for_each = var.gpu_batch_egress_https_prefix_list_ids
    content {
      description     = "Outbound HTTPS to managed VPC prefix list (for example S3 gateway endpoint for ECR layers)"
      from_port       = 443
      to_port         = 443
      protocol        = "tcp"
      prefix_list_ids = [egress.value]
    }
  }

  egress {
    description = "VPC DNS resolution (UDP)"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = [local.vpc_cidr_block]
  }

  egress {
    description = "VPC DNS resolution (TCP fallback for large records and CNAME chains)"
    from_port   = 53
    to_port     = 53
    protocol    = "tcp"
    cidr_blocks = [local.vpc_cidr_block]
  }

  tags = local.gpu_batch_tags
}

# ---------------------------------------------------------------------------
# CloudWatch Log Group (dedicated GPU worker stream).
# ---------------------------------------------------------------------------

#checkov:skip=CKV_AWS_158: Log-group KMS integration is optional via gpu_batch_log_group_kms_key_arn and supplied by the deployment environment.
#checkov:skip=CKV_AWS_338: Retention period is caller-configurable.
resource "aws_cloudwatch_log_group" "gpu_batch" {
  count = local.gpu_batch_enabled ? 1 : 0
  #checkov:skip=CKV_AWS_158: Log-group KMS integration is optional via gpu_batch_log_group_kms_key_arn and supplied by the deployment environment.
  #checkov:skip=CKV_AWS_338: Retention period is caller-configurable.
  name              = "/aws/batch/${local.gpu_batch_name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.gpu_batch_log_group_kms_key_arn != "" ? var.gpu_batch_log_group_kms_key_arn : null
  tags              = local.gpu_batch_tags
}

# ---------------------------------------------------------------------------
# Managed EC2 Spot GPU Compute Environment (scale-to-zero by default, optional
# warm pool via gpu_batch_warm_min_vcpus).
# ---------------------------------------------------------------------------

resource "aws_batch_compute_environment" "gpu" {
  count = local.gpu_batch_enabled ? 1 : 0

  name_prefix  = "${local.gpu_batch_name}-ce-"
  type         = "MANAGED"
  service_role = var.use_batch_service_linked_role ? null : aws_iam_role.gpu_batch_service[0].arn

  compute_resources {
    type                = "SPOT"
    allocation_strategy = "SPOT_PRICE_CAPACITY_OPTIMIZED"
    min_vcpus           = var.gpu_batch_warm_min_vcpus
    max_vcpus           = var.gpu_batch_max_vcpus
    desired_vcpus       = var.gpu_batch_warm_min_vcpus
    instance_type       = var.gpu_batch_instance_types
    instance_role       = aws_iam_instance_profile.gpu_batch_ecs_instance[0].arn

    subnets            = local.private_subnets
    security_group_ids = [aws_security_group.gpu_batch[0].id]

    ec2_configuration {
      image_type = var.gpu_batch_ami_type
    }

    launch_template {
      launch_template_id = aws_launch_template.gpu_batch[0].id
      version            = tostring(aws_launch_template.gpu_batch[0].latest_version)
    }

    tags = local.gpu_batch_tags
  }

  tags = local.gpu_batch_tags

  lifecycle {
    precondition {
      condition     = var.permissions_boundary_arn == null || var.use_batch_service_linked_role
      error_message = "Bounded cells require use_batch_service_linked_role=true and an operator-precreated AWSServiceRoleForBatch; a workload boundary cannot operate Batch infrastructure."
    }

    precondition {
      condition     = var.gpu_batch_warm_min_vcpus <= var.gpu_batch_max_vcpus
      error_message = "gpu_batch_warm_min_vcpus must not exceed gpu_batch_max_vcpus."
    }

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
# Digest-pinned image, uid 1001:1001, non-privileged, readonlyRootFilesystem,
# capabilities drop ALL, ulimits, tmpfs scratch (/tmp, /work), zero
# jobRoleArn/secrets/volumes/mountPoints/devices, single-attempt Batch retry
# (ExecutionJobReconciler drives Spot retries with fresh redemption codes).
# Single-container EC2 Batch jobs omit networkMode (host networking) and rely
# on the Launch Template IMDSv2 hop_limit=1 + persistent host iptables rules.
# ---------------------------------------------------------------------------

resource "aws_batch_job_definition" "gpu" {
  count = local.gpu_batch_enabled ? 1 : 0

  lifecycle {
    precondition {
      condition     = var.gpu_batch_image != "" && can(regex("@sha256:[0-9a-f]{64}$", var.gpu_batch_image))
      error_message = "Managed GPU workers require an explicit @sha256: digest-pinned worker-nvidia-geoai image."
    }

    precondition {
      condition     = var.gpu_batch_default_vcpus <= var.gpu_batch_max_vcpus
      error_message = "gpu_batch_default_vcpus must not exceed gpu_batch_max_vcpus."
    }
  }

  name                       = "${local.gpu_batch_name}-nvidia-geoai"
  type                       = "container"
  platform_capabilities      = ["EC2"]
  deregister_on_new_revision = !var.gp_batch_retain_prior_definitions

  container_properties = jsonencode({
    image                  = var.gpu_batch_image
    user                   = "1001:1001"
    privileged             = false
    readonlyRootFilesystem = true
    executionRoleArn       = aws_iam_role.gpu_batch_execution[0].arn

    resourceRequirements = [
      { type = "GPU", value = "1" },
      { type = "VCPU", value = tostring(var.gpu_batch_default_vcpus) },
      { type = "MEMORY", value = tostring(var.gpu_batch_default_memory_mib) },
    ]

    linuxParameters = {
      sharedMemorySize = var.gpu_batch_shm_mib
      devices          = []
      capabilities = {
        drop = ["ALL"]
      }
      tmpfs = [
        {
          containerPath = "/tmp"
          size          = min(1024, floor(var.gpu_batch_default_memory_mib / 2))
          mountOptions  = ["rw", "nosuid", "nodev"]
        },
        {
          containerPath = "/work"
          size          = min(4096, floor(var.gpu_batch_default_memory_mib / 2))
          mountOptions  = ["rw", "noexec", "nosuid", "nodev"]
        }
      ]
    }

    ulimits = [
      { name = "core", softLimit = 0, hardLimit = 0 },
      { name = "nofile", softLimit = 65536, hardLimit = 65536 },
      { name = "nproc", softLimit = 4096, hardLimit = 4096 }
    ]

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
        "awslogs-region"        = data.aws_region.current.name
        "awslogs-stream-prefix" = "gpu-nvidia"
      }
    }
  })

  # Single-attempt Batch baseline (matching batch.tf / customcode-batch.tf).
  # Spot reclaim retries are driven by ExecutionJobReconciler through
  # PrepareSubmissionAsync so each retry mints a fresh single-use
  # HONUA_JOB_REDEMPTION_CODE instead of replaying an already-spent code.
  retry_strategy {
    attempts = 1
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
  count  = local.gpu_batch_enabled ? 1 : 0
  name   = "${local.gpu_batch_name}-lambda-submit"
  role   = aws_iam_role.lambda.id
  policy = local.gpu_batch_iam_policy_json
}

# Gated on the plan-time-known gpu_batch_weights_bucket_enabled boolean flag —
# NOT on gpu_batch_weights_bucket_arn != "" — because callers may pass an
# apply-time aws_s3_bucket.*.arn, which count cannot depend on.
resource "aws_iam_role_policy" "lambda_gpu_weights_read" {
  count = local.gpu_batch_enabled && var.gpu_batch_weights_bucket_enabled ? 1 : 0
  name  = "${local.gpu_batch_name}-lambda-weights-read"
  role  = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Sid      = "ReadPinnedModelWeightsForBroker"
          Effect   = "Allow"
          Action   = ["s3:GetObject"]
          Resource = ["${var.gpu_batch_weights_bucket_arn}/${var.gpu_batch_weights_prefix}*"]
        }
      ],
      var.gpu_batch_weights_kms_key_arn != "" ? [
        {
          Sid      = "DecryptPinnedModelWeightsForBroker"
          Effect   = "Allow"
          Action   = ["kms:Decrypt"]
          Resource = [var.gpu_batch_weights_kms_key_arn]
        }
      ] : []
    )
  })

  lifecycle {
    precondition {
      condition     = var.gpu_batch_weights_bucket_arn != ""
      error_message = "gpu_batch_weights_bucket_enabled = true requires a non-empty gpu_batch_weights_bucket_arn."
    }
  }
}

# ---------------------------------------------------------------------------
# AWS Budgets monthly spend alarm for GPU compute (cost backstop).
#
# IMPORTANT: TagKeyValue = user:honua:workload$gpu-batch matches $0.00 until
# the honua:workload cost-allocation tag is activated once per AWS billing
# account (Billing Console -> Cost allocation tags, or
# `aws ce update-cost-allocation-tags-status --cost-allocation-tags-status
# TagKey=honua:workload,Status=Active`).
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
    for_each = local.gpu_batch_budget_notifications
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value.threshold
      threshold_type             = "PERCENTAGE"
      notification_type          = notification.value.notification_type
      subscriber_email_addresses = var.gpu_batch_budget_alert_emails
      subscriber_sns_topic_arns  = var.gpu_batch_budget_sns_topic_arns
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
