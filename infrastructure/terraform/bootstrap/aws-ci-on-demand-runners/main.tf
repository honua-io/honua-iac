provider "aws" { region = var.region }

# One CodeBuild build per queued GitHub Actions job, each an ephemeral runner that ends with its job.

locals {
  connection_count = var.stage == "off" ? 0 : 1
  runner_count     = var.stage == "runners" ? 1 : 0
  tags = {
    Environment = "it"
    Owner       = "honua-platform"
    ManagedBy   = "terraform"
    Purpose     = "ci-on-demand-runners"
  }
}

data "aws_caller_identity" "current" {}

resource "aws_codeconnections_connection" "github" {
  count         = local.connection_count
  name          = var.name
  provider_type = "GitHub"
  tags          = local.tags
}

resource "aws_cloudwatch_log_group" "runner" {
  count             = local.runner_count
  name              = "/aws/codebuild/${var.name}"
  retention_in_days = var.log_retention_days
  tags              = local.tags
}

resource "aws_iam_role" "runner" {
  count       = local.runner_count
  name_prefix = "${var.name}-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "codebuild.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:codebuild:${var.region}:${data.aws_caller_identity.current.account_id}:project/${var.name}" }
      }
    }]
  })
  tags = local.tags
}

# Job code runs with this role, so it can read whatever the role can read. See "Trust boundary" in the README.
resource "aws_iam_role_policy" "runner" {
  count = local.runner_count
  name  = "runner"
  role  = aws_iam_role.runner[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "WriteLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.runner[0].arn}:*"
      },
      {
        Sid      = "RegisterRunner"
        Effect   = "Allow"
        Action   = ["codeconnections:GetConnection", "codeconnections:GetConnectionToken"]
        Resource = aws_codeconnections_connection.github[0].arn
      },
    ]
  })
}

resource "aws_codebuild_project" "runner" {
  count                  = local.runner_count
  name                   = var.name
  description            = "Ephemeral GitHub Actions runners for full trunk runs"
  service_role           = aws_iam_role.runner[0].arn
  build_timeout          = var.build_timeout_minutes
  queued_timeout         = var.queued_timeout_minutes
  concurrent_build_limit = var.max_concurrent_builds

  artifacts { type = "NO_ARTIFACTS" }

  environment {
    type         = "LINUX_CONTAINER"
    compute_type = "BUILD_GENERAL1_LARGE"
    image        = var.image
    # Service containers and Testcontainers need a Docker daemon.
    privileged_mode             = true
    image_pull_credentials_type = "CODEBUILD"
  }

  source {
    type     = "GITHUB"
    location = "https://github.com/${var.repository}.git"
    auth {
      type     = "CODECONNECTIONS"
      resource = aws_codeconnections_connection.github[0].arn
    }
  }

  logs_config {
    cloudwatch_logs { group_name = aws_cloudwatch_log_group.runner[0].name }
  }

  tags = local.tags

  lifecycle {
    precondition {
      condition     = length(var.allowed_actor_ids) > 0 && var.alert_email != ""
      error_message = "The runners stage needs allowed_actor_ids and alert_email."
    }
  }

  depends_on = [aws_iam_role_policy.runner]
}

resource "aws_codebuild_webhook" "runner" {
  count        = local.runner_count
  project_name = aws_codebuild_project.runner[0].name
  build_type   = "BUILD"

  filter_group {
    filter {
      type    = "EVENT"
      pattern = "WORKFLOW_JOB_QUEUED"
    }
    filter {
      type    = "WORKFLOW_NAME"
      pattern = "^${var.workflow_name}$"
    }
    filter {
      type    = "ACTOR_ACCOUNT_ID"
      pattern = "^(${join("|", var.allowed_actor_ids)})$"
    }
  }

  depends_on = [aws_budgets_budget.runner, aws_cloudwatch_metric_alarm.daily_builds]
}
