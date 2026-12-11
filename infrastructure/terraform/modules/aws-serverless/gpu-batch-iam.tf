###############################################################################
# AWS Batch (Managed EC2 GPU Spot) — shared locals, Lambda wiring, and IAM.
#
# Opt-in via gp_gpu_enabled = true. Enforces Option A credential-free GPU
# container execution: no jobRoleArn and no Secrets Manager references on the
# container; only the API Lambda receives scoped s3:GetObject (and optional
# kms:Decrypt) on the weights prefix and brokers weights after the worker
# redeems its single-use HONUA_JOB_REDEMPTION_CODE.
###############################################################################

locals {
  gpu_batch_enabled = var.gp_gpu_enabled
  gpu_batch_name    = "${local.name}-gpu"

  gpu_batch_tags = merge(local.tags, {
    "honua:workload" = "gpu-batch"
  })

  gpu_batch_workload_index   = local.gp_batch_enabled ? 1 : 0
  gpu_batch_job_arn_wildcard = "arn:${data.aws_partition.current.partition}:batch:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:job/*"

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
      # Conservative 63-character max S3 bucket name so the 4 KB Lambda env
      # budget check never underestimates a long apply-time bucket ARN.
      Features__GpuPacks__WeightsBucketArn = "arn:${data.aws_partition.current.partition}:s3:::honua-gpu-weights-bucket-max-length-standin-0000000000000000000"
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

# EC2 instance-role assumption does not populate aws:SourceAccount; adding a
# StringEquals condition on aws:SourceAccount causes host credential retrieval
# and ECS agent registration to fail.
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
