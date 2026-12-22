locals {
  runs_itself_policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      local.protected_controls,
      {
        Sid    = "ReadGateStacks"
        Effect = "Allow"
        Action = [
          "cloudformation:DescribeStacks",
          "cloudformation:DescribeStackEvents",
          "cloudformation:DescribeStackResource",
          "cloudformation:ListStackResources",
          "cloudformation:GetTemplate"
        ]
        Resource = local.stack_arn
      },
      {
        # Change sets run UPDATE against an existing honua-gate-* stack, reusing
        # its HonuaGateCloudFormation service role. Stack creation and deletion
        # are explicitly denied below.
        Sid    = "MutateGateChangeSets"
        Effect = "Allow"
        Action = [
          "cloudformation:CreateChangeSet",
          "cloudformation:DescribeChangeSet",
          "cloudformation:ExecuteChangeSet",
          "cloudformation:DeleteChangeSet"
        ]
        Resource = local.stack_arn
      },
      {
        Sid       = "PassGateCfnRole"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = local.service_role_arn
        Condition = { StringEquals = { "iam:PassedToService" = "cloudformation.amazonaws.com" } }
      },
      {
        Sid    = "GateEcsChaos"
        Effect = "Allow"
        Action = [
          "ecs:DescribeServices",
          "ecs:DescribeTasks",
          "ecs:StopTask",
          "ecs:ListServiceDeployments",
          "ecs:DescribeServiceDeployments",
          "ecs:DescribeServiceRevisions"
        ]
        Resource = [
          "arn:aws:ecs:us-east-1:${var.member_account_id}:service/honua-gate-*-Cluster-*/*",
          "arn:aws:ecs:us-east-1:${var.member_account_id}:task/honua-gate-*-Cluster-*/*",
          "arn:aws:ecs:us-east-1:${var.member_account_id}:service-deployment/honua-gate-*-Cluster-*/*/*",
          "arn:aws:ecs:us-east-1:${var.member_account_id}:service-revision/honua-gate-*-Cluster-*/*/*"
        ]
      },
      {
        Sid       = "ListGateTasks"
        Effect    = "Allow"
        Action    = "ecs:ListTasks"
        Resource  = "*"
        Condition = { ArnLike = { "ecs:cluster" = "arn:aws:ecs:us-east-1:${var.member_account_id}:cluster/honua-gate-*-Cluster-*" } }
      },
      {
        # DescribeTargetHealth does not support resource-level IAM scoping; it returns health state only.
        Sid      = "GateTargetHealth"
        Effect   = "Allow"
        Action   = ["elasticloadbalancing:DescribeTargetHealth"]
        Resource = "*"
      },
      {
        Sid      = "GateDatabaseChaos"
        Effect   = "Allow"
        Action   = ["rds:DescribeDBInstances", "rds:StopDBInstance", "rds:StartDBInstance"]
        Resource = "arn:aws:rds:us-east-1:${var.member_account_id}:db:honua-gate-*"
      },
      {
        Sid      = "GateWatchdogState"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = local.watchdog_parameters
      },
      {
        # Product queues are only inspected for depth.
        Sid    = "GateNotifications"
        Effect = "Allow"
        Action = ["sns:ListSubscriptionsByTopic", "sqs:GetQueueAttributes"]
        Resource = [
          "arn:aws:sns:us-east-1:${var.member_account_id}:honua-gate-*",
          "arn:aws:sqs:us-east-1:${var.member_account_id}:honua-gate-*"
        ]
      },
      {
        # The release producer drains only its own SNS subscription queue to record notice message IDs.
        Sid      = "GateNotificationTap"
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage"]
        Resource = "arn:aws:sqs:us-east-1:${var.member_account_id}:honua-gate-*-tap"
      },
      {
        # DescribeAlarms with CompositeAlarm (needed for OpsAlarmSiteDown) evaluates against alarm:* in CloudWatch;
        # mutating SetAlarmState and alarm history remain strictly fenced to honua-gate-*.
        Sid      = "GateAlarmReads"
        Effect   = "Allow"
        Action   = ["cloudwatch:DescribeAlarms"]
        Resource = "arn:aws:cloudwatch:us-east-1:${var.member_account_id}:alarm:*"
      },
      {
        Sid      = "GateAlarms"
        Effect   = "Allow"
        Action   = ["cloudwatch:DescribeAlarmHistory", "cloudwatch:SetAlarmState"]
        Resource = "arn:aws:cloudwatch:us-east-1:${var.member_account_id}:alarm:honua-gate-*"
      },
      {
        Sid      = "GateMetrics"
        Effect   = "Allow"
        Action   = ["cloudwatch:GetMetricStatistics", "cloudwatch:GetMetricData"]
        Resource = "*"
      },
      {
        Sid      = "GateBakeLogs"
        Effect   = "Allow"
        Action   = ["logs:FilterLogEvents"]
        Resource = ["arn:aws:logs:us-east-1:${var.member_account_id}:log-group:/honua/honua-gate-*"]
      },
      {
        # DescribeBudgets supports no resource-level IAM scope; read-only visibility only.
        Sid      = "GateBudgetRead"
        Effect   = "Allow"
        Action   = ["budgets:ViewBudget"]
        Resource = "*"
      },
      {
        Sid    = "GateDriftReads"
        Effect = "Allow"
        Action = [
          "cloudformation:DetectStackDrift",
          "cloudformation:DescribeStackResourceDrifts"
        ]
        Resource = local.stack_arn
      },
      {
        # DescribeStackDriftDetectionStatus takes only StackDriftDetectionId and has no stack resource scope.
        Sid      = "GateDriftStatus"
        Effect   = "Allow"
        Action   = "cloudformation:DescribeStackDriftDetectionStatus"
        Resource = "*"
      },
      {
        # ListExperimentTemplates has no resource or tag scope in AWS FIS.
        Sid      = "GateFisTemplates"
        Effect   = "Allow"
        Action   = "fis:ListExperimentTemplates"
        Resource = "*"
      },
      {
        Sid      = "GateFisTemplateAccess"
        Effect   = "Allow"
        Action   = ["fis:GetExperimentTemplate", "fis:StartExperiment"]
        Resource = "arn:aws:fis:us-east-1:${var.member_account_id}:experiment-template/*"
        Condition = {
          StringEquals = {
            "aws:ResourceTag/HonuaGate"          = "true"
            "aws:ResourceTag/honua:chaos-target" = "true"
          }
          StringLike = {
            "aws:ResourceTag/honua:stack-name" = "honua-gate-*"
          }
        }
      },
      {
        # AWS FIS does not copy template tags to started experiments; the runner supplies them on StartExperiment.
        Sid      = "GateFisExperimentStart"
        Effect   = "Allow"
        Action   = ["fis:StartExperiment", "fis:TagResource"]
        Resource = "arn:aws:fis:us-east-1:${var.member_account_id}:experiment/*"
        Condition = {
          StringEquals = {
            "aws:RequestTag/HonuaGate"          = "true"
            "aws:RequestTag/honua:chaos-target" = "true"
          }
          StringLike = {
            "aws:RequestTag/honua:stack-name" = "honua-gate-*"
          }
        }
      },
      {
        Sid      = "GateFisExperimentControl"
        Effect   = "Allow"
        Action   = ["fis:GetExperiment", "fis:StopExperiment"]
        Resource = "arn:aws:fis:us-east-1:${var.member_account_id}:experiment/*"
        Condition = {
          StringEquals = {
            "aws:ResourceTag/HonuaGate"          = "true"
            "aws:ResourceTag/honua:chaos-target" = "true"
          }
          StringLike = {
            "aws:ResourceTag/honua:stack-name" = "honua-gate-*"
          }
        }
      },
      {
        Sid    = "DenyForbiddenOperations"
        Effect = "Deny"
        Action = [
          "cloudformation:CreateStack",
          "cloudformation:DeleteStack",
          "cloudformation:ImportResourcesToStack",
          "cloudformation:CreateStackRefactor",
          "ecs:DescribeTaskDefinition",
          "ecs:ExecuteCommand",
          "fis:CreateExperimentTemplate",
          "fis:UpdateExperimentTemplate",
          "fis:DeleteExperimentTemplate",
          "secretsmanager:GetSecretValue",
          "secretsmanager:BatchGetSecretValue"
        ]
        Resource = "*"
      }
    ], local.region_controls)
  })
}

resource "aws_iam_policy" "runs_itself_boundary" {
  name   = "HonuaGateRunsItselfBoundary"
  policy = local.runs_itself_policy
}

resource "aws_iam_role" "runs_itself" {
  name                 = "HonuaGateRunsItself"
  max_session_duration = 14400
  permissions_boundary = aws_iam_policy.runs_itself_boundary.arn
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = data.aws_iam_openid_connect_provider.github.arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:honua-io/honua-release:environment:gate"
          "token.actions.githubusercontent.com:job_workflow_ref" = [
            "honua-io/honua-release/.github/workflows/produce-runs-itself-proof.yml@refs/heads/trunk",
            "honua-io/honua-release/.github/workflows/live-failure-suite.yml@refs/heads/trunk"
          ]
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "runs_itself" {
  name   = "gate-runs-itself-only"
  role   = aws_iam_role.runs_itself.id
  policy = local.runs_itself_policy
}

output "runs_itself_role_arn" {
  value       = aws_iam_role.runs_itself.arn
  sensitive   = true
  description = "Workflow-pinned GitHub OIDC role for live Runs-Itself fault qualification on honua-gate-* stacks."
}
