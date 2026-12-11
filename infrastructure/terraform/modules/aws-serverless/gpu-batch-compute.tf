###############################################################################
# AWS Batch (Managed EC2 GPU Spot) — compute environment, job queue, and
# hardened job definition (RuntimeProfile = "gpu-nvidia").
#
# Two-step disable / teardown guidance:
#   Before toggling gp_gpu_enabled from true -> false on a live stack, first
#   drain or terminate RUNNING/RUNNABLE GPU jobs and wait for Spot instances to
#   scale to 0 so AWS Batch does not block destroying the queue, CE, SG, or
#   instance profile.
###############################################################################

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

    # AWS Batch autoscaling owns desired_vcpus and rejects decreases below the
    # current running capacity; min_vcpus alone configures the warm floor.
    ignore_changes = [compute_resources[0].desired_vcpus]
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
# host Docker daemon no-new-privileges (AWS Batch LinuxParameters does not
# support capabilities), ulimits, tmpfs scratch (/tmp, /work), zero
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
