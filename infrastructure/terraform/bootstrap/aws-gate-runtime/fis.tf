locals {
  fis_roles         = "arn:aws:iam::${var.member_account_id}:role/honua-gate-*-fis-role"
  fis_template_arns = "arn:aws:fis:us-east-1:${var.member_account_id}:experiment-template/*"
  fis_cluster_arn   = "arn:aws:ecs:us-east-1:${var.member_account_id}:cluster/honua-gate-*-Cluster-*"
  # The only fault actions a gate experiment template may contain.
  fis_action_arns = [
    "arn:aws:fis:us-east-1:${var.member_account_id}:action/aws:ecs:stop-task",
    "arn:aws:fis:us-east-1:${var.member_account_id}:action/aws:rds:reboot-db-instances",
    "arn:aws:fis:us-east-1:${var.member_account_id}:action/aws:ecs:task-kill-process"
  ]
  # CloudFormation stamps aws:cloudformation:stack-name on every template it creates, and nobody can write an
  # aws: tag. The three gate tags alone prove nothing: a principal allowed to tag could add them to any template.
  fis_owned_template_conditions = {
    StringEquals = local.fis_target_conditions.StringEquals
    StringLike = merge(local.fis_target_conditions.StringLike, {
      "aws:ResourceTag/aws:cloudformation:stack-name" = "honua-gate-*"
    })
  }
  fis_created_template_conditions = {
    StringEquals = {
      "aws:RequestTag/HonuaGate"          = "true"
      "aws:RequestTag/honua:chaos-target" = "true"
    }
    StringLike = {
      "aws:RequestTag/honua:stack-name"              = "honua-gate-*"
      "aws:RequestTag/aws:cloudformation:stack-name" = "honua-gate-*"
    }
  }
  fis_target_conditions = {
    StringEquals = {
      "aws:ResourceTag/HonuaGate"          = "true"
      "aws:ResourceTag/honua:chaos-target" = "true"
    }
    StringLike = {
      "aws:ResourceTag/honua:stack-name" = "honua-gate-*"
    }
  }
  fis_ha_target_conditions = {
    StringEquals = merge(local.fis_target_conditions.StringEquals, {
      "aws:ResourceTag/honua:stack-variant" = "high-availability"
    })
    StringLike = local.fis_target_conditions.StringLike
  }
  fis_log_delivery_actions = [
    "logs:CreateLogDelivery",
    "logs:GetLogDelivery",
    "logs:UpdateLogDelivery",
    "logs:DeleteLogDelivery",
    "logs:ListLogDeliveries",
    "logs:DescribeLogGroups",
    "logs:DescribeResourcePolicies",
    "logs:PutResourcePolicy"
  ]
  fis_template_write_actions = [
    "fis:CreateExperimentTemplate",
    "fis:UpdateExperimentTemplate",
    "fis:DeleteExperimentTemplate",
    "fis:TagResource",
    "fis:UntagResource"
  ]
  fis_boundary_policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      local.protected_controls,
      {
        Sid      = "ResolveTaggedTargets"
        Effect   = "Allow"
        Action   = ["tag:GetResources"]
        Resource = "*"
      },
      {
        Sid       = "ListGateClusterTasks"
        Effect    = "Allow"
        Action    = ["ecs:ListTasks"]
        Resource  = "*"
        Condition = { ArnLike = { "ecs:cluster" = local.fis_cluster_arn } }
      },
      {
        Sid      = "DescribeGateTasks"
        Effect   = "Allow"
        Action   = ["ecs:DescribeTasks"]
        Resource = "arn:aws:ecs:us-east-1:${var.member_account_id}:task/honua-gate-*-Cluster-*/*"
      },
      {
        Sid      = "StopTaggedGateTasks"
        Effect   = "Allow"
        Action   = ["ecs:StopTask"]
        Resource = "arn:aws:ecs:us-east-1:${var.member_account_id}:task/honua-gate-*-Cluster-*/*"
        Condition = merge(local.fis_target_conditions, {
          ArnLike = { "ecs:cluster" = local.fis_cluster_arn }
        })
      },
      {
        # FIS filters rds:db targets on DescribeDBInstances output. AWS does not document that it names an instance
        # in that call, and a call without one is authorized against every instance. Metadata only.
        Sid      = "DescribeDatabases"
        Effect   = "Allow"
        Action   = ["rds:DescribeDBInstances"]
        Resource = "*"
      },
      {
        Sid       = "RebootTaggedGateDatabase"
        Effect    = "Allow"
        Action    = ["rds:RebootDBInstance"]
        Resource  = "arn:aws:rds:us-east-1:${var.member_account_id}:db:honua-gate-*"
        Condition = local.fis_ha_target_conditions
      },
      {
        Sid      = "DenyNonHaDatabaseReboot"
        Effect   = "Deny"
        Action   = ["rds:RebootDBInstance"]
        Resource = "*"
        Condition = {
          StringNotEqualsIfExists = {
            "aws:ResourceTag/honua:stack-variant" = "high-availability"
          }
        }
      },
      {
        Sid      = "DescribeGateFisStopAlarms"
        Effect   = "Allow"
        Action   = ["cloudwatch:DescribeAlarms"]
        Resource = "arn:aws:cloudwatch:us-east-1:${var.member_account_id}:alarm:honua-gate-*"
      },
      {
        Sid      = "FisExperimentLogDelivery"
        Effect   = "Allow"
        Action   = local.fis_log_delivery_actions
        Resource = "*"
      }
    ], local.fis_kill_statements, local.region_controls)
  })
}

# Dedicated least-privilege boundary for CloudFormation-managed honua-gate-*-fis-role
# experiment roles, keeping HonuaGateWorkloadBoundary scoped strictly to product stacks.
resource "aws_iam_policy" "fis_boundary" {
  name   = "HonuaGateFisBoundary"
  policy = local.fis_boundary_policy
}

# Manages AWS::FIS::ExperimentTemplate lifecycle and honua-gate-*-fis-role passing for
# HonuaGateCloudFormation without expanding its near-quota inline policy.
resource "aws_iam_policy" "cloudformation_chaos" {
  name = "HonuaGateCloudFormationChaos"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ListFisTemplates"
        Effect   = "Allow"
        Action   = ["fis:ListExperimentTemplates"]
        Resource = "*"
      },
      {
        Sid      = "CreateTaggedFisTemplates"
        Effect   = "Allow"
        Action   = ["fis:CreateExperimentTemplate"]
        Resource = local.fis_template_arns
        Condition = {
          StringEquals = local.fis_created_template_conditions.StringEquals
          StringLike   = { "aws:RequestTag/honua:stack-name" = "honua-gate-*" }
        }
      },
      {
        # FIS authorizes a template write against the template and against every action it contains. Actions are
        # AWS-owned and carry no tags.
        Sid      = "UseGateFisActions"
        Effect   = "Allow"
        Action   = ["fis:CreateExperimentTemplate", "fis:UpdateExperimentTemplate"]
        Resource = local.fis_action_arns
      },
      {
        Sid       = "ManageTaggedFisTemplates"
        Effect    = "Allow"
        Action    = ["fis:GetExperimentTemplate", "fis:UpdateExperimentTemplate", "fis:DeleteExperimentTemplate", "fis:ListTagsForResource", "fis:UntagResource"]
        Resource  = local.fis_template_arns
        Condition = local.fis_owned_template_conditions
      },
      {
        Sid       = "TagCreatedFisTemplates"
        Effect    = "Allow"
        Action    = ["fis:TagResource"]
        Resource  = local.fis_template_arns
        Condition = local.fis_created_template_conditions
      },
      {
        Sid       = "TagOwnedFisTemplates"
        Effect    = "Allow"
        Action    = ["fis:TagResource"]
        Resource  = local.fis_template_arns
        Condition = local.fis_owned_template_conditions
      },
      {
        Sid      = "DenyFisTagTakeover"
        Effect   = "Deny"
        Action   = ["fis:TagResource"]
        Resource = local.fis_template_arns
        Condition = {
          StringNotLikeIfExists = {
            "aws:ResourceTag/aws:cloudformation:stack-name" = "honua-gate-*"
            "aws:RequestTag/aws:cloudformation:stack-name"  = "honua-gate-*"
          }
        }
      },
      {
        Sid      = "DenyFisWithoutGateTag"
        Effect   = "Deny"
        Action   = local.fis_template_write_actions
        Resource = local.fis_template_arns
        Condition = {
          StringNotEqualsIfExists = {
            "aws:ResourceTag/HonuaGate" = "true"
            "aws:RequestTag/HonuaGate"  = "true"
          }
        }
      },
      {
        Sid      = "DenyFisWithoutChaosTag"
        Effect   = "Deny"
        Action   = local.fis_template_write_actions
        Resource = local.fis_template_arns
        Condition = {
          StringNotEqualsIfExists = {
            "aws:ResourceTag/honua:chaos-target" = "true"
            "aws:RequestTag/honua:chaos-target"  = "true"
          }
        }
      },
      {
        Sid      = "DenyFisWithoutStackTag"
        Effect   = "Deny"
        Action   = local.fis_template_write_actions
        Resource = local.fis_template_arns
        Condition = {
          StringNotLikeIfExists = {
            "aws:ResourceTag/honua:stack-name" = "honua-gate-*"
            "aws:RequestTag/honua:stack-name"  = "honua-gate-*"
          }
        }
      },
      {
        Sid      = "DenyFisUntagRequiredKeys"
        Effect   = "Deny"
        Action   = ["fis:UntagResource"]
        Resource = "*"
        Condition = {
          "ForAnyValue:StringEquals" = {
            "aws:TagKeys" = ["HonuaGate", "honua:chaos-target", "honua:stack-name"]
          }
        }
      },
      {
        Sid    = "DenyFisNonTemplateActions"
        Effect = "Deny"
        Action = [
          "fis:StartExperiment",
          "fis:StopExperiment",
          "fis:GetExperiment",
          "fis:ListExperiments",
          "fis:CreateTargetAccountConfiguration",
          "fis:UpdateTargetAccountConfiguration",
          "fis:DeleteTargetAccountConfiguration"
        ]
        Resource = "*"
      },
      {
        Sid       = "CreateGateFisRole"
        Effect    = "Allow"
        Action    = ["iam:CreateRole", "iam:PutRolePermissionsBoundary"]
        Resource  = local.fis_roles
        Condition = { ArnEquals = { "iam:PermissionsBoundary" = aws_iam_policy.fis_boundary.arn } }
      },
      {
        Sid       = "PassGateFisRole"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = local.fis_roles
        Condition = { StringEquals = { "iam:PassedToService" = "fis.amazonaws.com" } }
      },
      {
        # The test stack wraps the Launch Stack as a nested stack, which CloudFormation creates, updates, reads and
        # deletes as this role. Nested stack names start with the parent's name.
        Sid    = "ManageNestedGateStacks"
        Effect = "Allow"
        Action = [
          "cloudformation:CreateStack",
          "cloudformation:UpdateStack",
          "cloudformation:DeleteStack",
          "cloudformation:DescribeStacks",
          "cloudformation:DescribeStackEvents",
          "cloudformation:ListStackResources",
          "cloudformation:GetStackPolicy",
          "cloudformation:SetStackPolicy",
          "cloudformation:GetTemplate",
          "cloudformation:UpdateTerminationProtection"
        ]
        Resource = local.stack_arn
      },
      {
        # CloudFormation hands a nested stack the parent's service role, which needs leave to pass itself.
        Sid       = "PassOwnRoleToNestedStacks"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = local.service_role_arn
        Condition = { StringEquals = { "iam:PassedToService" = "cloudformation.amazonaws.com" } }
      },
      {
        Sid       = "TagNestedGateStacks"
        Effect    = "Allow"
        Action    = "cloudformation:TagResource"
        Resource  = local.stack_arn
        Condition = { StringEquals = { "cloudformation:CreateAction" = ["CreateStack", "UpdateStack"] } }
      },
      {
        Sid       = "NestedStacksCarryGateTag"
        Effect    = "Deny"
        Action    = "cloudformation:CreateStack"
        Resource  = "*"
        Condition = { StringNotEqualsIfExists = { "aws:RequestTag/HonuaGate" = "true" } }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "cloudformation_chaos" {
  role       = aws_iam_role.cloudformation.name
  policy_arn = aws_iam_policy.cloudformation_chaos.arn
}

output "fis_boundary_arn" {
  value       = aws_iam_policy.fis_boundary.arn
  sensitive   = true
  description = "Required PermissionsBoundary on CloudFormation-managed honua-gate-*-fis-role experiment roles."
}
