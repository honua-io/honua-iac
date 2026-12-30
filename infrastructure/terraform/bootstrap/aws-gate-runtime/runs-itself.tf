locals {
  runs_itself_policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      local.protected_controls,
      {
        # Change sets run UPDATE against an existing honua-gate-* stack, reusing
        # its HonuaGateCloudFormation service role. Stack creation and deletion
        # are explicitly denied below.
        Sid    = "GateStacks"
        Effect = "Allow"
        Action = [
          "cloudformation:DescribeStacks",
          "cloudformation:DescribeStackEvents",
          "cloudformation:DescribeStackResource",
          "cloudformation:ListStackResources",
          "cloudformation:GetTemplate",
          "cloudformation:CreateChangeSet",
          "cloudformation:DescribeChangeSet",
          "cloudformation:ExecuteChangeSet",
          "cloudformation:DeleteChangeSet"
        ]
        Resource = local.stack_arn
      },
      {
        # The installer's update script passes every stack tag with its change set. The role may repeat or add tags
        # there, but not change the gate tag, and without UntagResource it cannot drop one.
        Sid      = "TagGateStacksInChangeSets"
        Effect   = "Allow"
        Action   = "cloudformation:TagResource"
        Resource = local.stack_arn
        Condition = {
          StringEquals         = { "cloudformation:CreateAction" = ["CreateChangeSet", "ExecuteChangeSet"] }
          StringEqualsIfExists = { "aws:RequestTag/HonuaGate" = "true" }
        }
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
        # Reads that AWS scopes to no resource, or that name none here: health states, database events, metrics, the
        # list of experiment templates, and the managed nodes and activations of a hard-kill install. One statement
        # keeps the managed boundary within its quota.
        Sid    = "GateUnscopedReads"
        Effect = "Allow"
        Action = [
          "elasticloadbalancing:DescribeTargetHealth",
          "rds:DescribeEvents",
          "cloudwatch:GetMetricStatistics",
          "cloudwatch:GetMetricData",
          "fis:ListExperimentTemplates",
          "ssm:DescribeInstanceInformation",
          "ssm:DescribeActivations"
        ]
        Resource = "*"
      },
      {
        Sid      = "GateDatabaseChaos"
        Effect   = "Allow"
        Action   = ["rds:DescribeDBInstances", "rds:StopDBInstance", "rds:StartDBInstance"]
        Resource = "arn:aws:rds:us-east-1:${var.member_account_id}:db:honua-gate-*"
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
        # Each action reads only the one resource type listed for it, so a single statement grants no more than four and
        # keeps the managed boundary within its quota. DescribeAlarms with CompositeAlarm (needed for OpsAlarmSiteDown)
        # evaluates against alarm:* in CloudWatch; SetAlarmState and alarm history remain fenced to honua-gate-*.
        Sid    = "GateScopedReads"
        Effect = "Allow"
        Action = ["cloudwatch:DescribeAlarms", "logs:FilterLogEvents", "ssm:GetParameter", "s3:GetObject"]
        Resource = [
          "arn:aws:cloudwatch:us-east-1:${var.member_account_id}:alarm:*",
          "arn:aws:logs:us-east-1:${var.member_account_id}:log-group:/honua/honua-gate-*/*/server*",
          local.watchdog_parameters,
          "${local.template_objects}/ephemeral-test-stack.yaml"
        ]
      },
      {
        Sid      = "GateAlarms"
        Effect   = "Allow"
        Action   = ["cloudwatch:DescribeAlarmHistory", "cloudwatch:SetAlarmState"]
        Resource = "arn:aws:cloudwatch:us-east-1:${var.member_account_id}:alarm:honua-gate-*"
      },
      {
        Sid       = "GateFisTemplateAccess"
        Effect    = "Allow"
        Action    = ["fis:GetExperimentTemplate", "fis:StartExperiment"]
        Resource  = "arn:aws:fis:us-east-1:${var.member_account_id}:experiment-template/*"
        Condition = local.fis_owned_template_conditions
      },
      {
        # The first experiment in an account makes FIS create its service-linked role as the caller.
        Sid       = "CreateFisServiceLinkedRole"
        Effect    = "Allow"
        Action    = "iam:CreateServiceLinkedRole"
        Resource  = "arn:aws:iam::${var.member_account_id}:role/aws-service-role/fis.amazonaws.com/AWSServiceRoleForFIS"
        Condition = { StringEquals = { "iam:AWSServiceName" = "fis.amazonaws.com" } }
      },
      {
        # The rotation case stores a new application database password. Write-only: reading any secret stays denied.
        # CloudFormation shortens the logical id in the name it generates (ApplicationDatabaseCredenti-<suffix>),
        # and stamps the stack-name tag nobody can write.
        Sid       = "StoreGateDatabasePassword"
        Effect    = "Allow"
        Action    = "secretsmanager:PutSecretValue"
        Resource  = "arn:aws:secretsmanager:us-east-1:${var.member_account_id}:secret:ApplicationDatabaseCredenti*"
        Condition = { StringLike = { "aws:ResourceTag/aws:cloudformation:stack-name" = "honua-gate-*" } }
      },
      {
        # Secrets Manager encrypts the stored value with the stack's own key as the caller.
        Sid      = "EncryptGateDatabasePassword"
        Effect   = "Allow"
        Action   = ["kms:GenerateDataKey", "kms:Decrypt"]
        Resource = "arn:aws:kms:us-east-1:${var.member_account_id}:key/*"
        Condition = { StringEquals = {
          "aws:ResourceTag/HonuaGate" = "true"
          "kms:ViaService"            = "secretsmanager.us-east-1.amazonaws.com"
        } }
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
        Sid       = "GateFisExperimentControl"
        Effect    = "Allow"
        Action    = ["fis:GetExperiment", "fis:ListExperimentResolvedTargets", "fis:StopExperiment"]
        Resource  = "arn:aws:fis:us-east-1:${var.member_account_id}:experiment/*"
        Condition = local.fis_target_conditions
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
