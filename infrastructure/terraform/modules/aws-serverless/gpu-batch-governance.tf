###############################################################################
# AWS Batch (Managed EC2 GPU Spot) — FinOps spend cap (AWS Budgets) and
# optional dedicated worker-nvidia-geoai ECR repository + lifecycle policy.
###############################################################################

locals {
  worker_nvidia_geoai_repo_name = "${local.name}-worker-nvidia-geoai"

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
