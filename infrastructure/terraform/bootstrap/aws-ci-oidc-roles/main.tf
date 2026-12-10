# GitHub OIDC roles that replace long-lived AWS access keys held as repository
# secrets (readable from any branch's workflow).
#
# Every role trusts one exact environment subject, built with
# components/aws-github-oidc (existing provider, StringEquals, certification
# policy off, 1-hour session). A job presents the environment subject only when
# it declares `environment:`, so each consumer must declare its environment
# before it switches from the key to `role-to-assume`.
#
#   bedrock-smoke   honua-server ci.yml mcp-llm-smoke        environment bedrock-smoke
#   bedrock-eval    honua-sdk-js mcp-eval-live.yml           environment bedrock-eval
#   bedrock-console honua-console console-live-llm-nightly   environment bedrock-live-llm
#   inventory-plan  honua-iac release-cell-inventory-policy  environment cell-inventory-plan
#   inventory-apply honua-iac release-cell-inventory-policy  environment cell-inventory-apply
#   launch-stack-publish honua-marketplace publish-launch-stack environment launch-stack-publish
#
# The Bedrock roles may only invoke the model families their workflow selects
# (Anthropic; the sdk-js eval also Amazon Nova), directly or through the US
# inference profiles, with a two-hour session. The inventory roles may only
# read (plan) or read and write (apply) the inline policies of the one release
# role, and each trusts an environment used by that workflow alone, so another
# honua-iac job approved in a shared environment cannot assume them.
# The Launch Stack publish role exists only once launch_stack_template_bucket
# names the hosting bucket; it may only create objects under templates/ there
# (conditional writes, which the bucket policy also demands) and read them back
# to confirm a retried upload. It has no delete, retention bypass or policy
# rights, so a published version stays immutable.

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id

  roles = merge({
    bedrock-smoke = {
      repository  = "honua-server"
      environment = "bedrock-smoke"
      role_name   = "honua-server-gha-bedrock-smoke"
      kind        = "bedrock"
      models      = ["anthropic."]
    }
    bedrock-eval = {
      repository  = "honua-sdk-js"
      environment = "bedrock-eval"
      role_name   = "honua-sdk-js-gha-bedrock-eval"
      kind        = "bedrock"
      models      = ["anthropic.", "amazon.nova-"]
    }
    bedrock-console = {
      repository  = "honua-console"
      environment = "bedrock-live-llm"
      role_name   = "honua-console-gha-bedrock-live-llm"
      kind        = "bedrock"
      models      = ["anthropic."]
    }
    inventory-plan = {
      repository  = "honua-iac"
      environment = "cell-inventory-plan"
      role_name   = "honua-iac-gha-cell-inventory-plan"
      kind        = "inventory-read"
      models      = []
    }
    inventory-apply = {
      repository  = "honua-iac"
      environment = "cell-inventory-apply"
      role_name   = "honua-iac-gha-cell-inventory-apply"
      kind        = "inventory-write"
      models      = []
    }
    }, var.launch_stack_template_bucket == null ? {} : {
    launch-stack-publish = {
      repository  = "honua-marketplace"
      environment = "launch-stack-publish"
      role_name   = "honua-marketplace-gha-launch-stack-publish"
      kind        = "template-publish"
      models      = []
    }
    }, var.dev_stack_name == null ? {} : {
    dev-stack-update = {
      repository  = "honua-marketplace"
      environment = "dev-stack-update"
      role_name   = "honua-marketplace-gha-dev-stack-update"
      kind        = "dev-stack-update"
      models      = []
    }
  })

  inventory_role_arn = "arn:aws:iam::${local.account_id}:role/${var.inventory_role_name}"
  template_objects   = "arn:aws:s3:::${coalesce(var.launch_stack_template_bucket, "unset")}/templates/*"

  # CloudFormation names the dev stack's resources <stack>-<LogicalId>-<suffix>; the update runs with this role's
  # own credentials, so it holds exactly what an image-only change set and its rollback call.
  dev_stack       = coalesce(var.dev_stack_name, "unset")
  dev_stack_arn   = "arn:aws:cloudformation:${coalesce(var.dev_stack_region, "unset")}:${local.account_id}:stack/${local.dev_stack}/*"
  dev_change_sets = "arn:aws:cloudformation:${coalesce(var.dev_stack_region, "unset")}:${local.account_id}:changeSet/honua-auto-update-*/*"
  dev_region_arn  = "${coalesce(var.dev_stack_region, "unset")}:${local.account_id}"
  dev_iam_arn     = "arn:aws:iam::${local.account_id}"
  # Every write happens only inside a CloudFormation operation on the caller's credentials, never as a direct call.
  through_cloudformation = { "ForAnyValue:StringEquals" = { "aws:CalledVia" = ["cloudformation.amazonaws.com"] } }

  # One statement per Bedrock role: the model-ID prefixes its workflow selects,
  # as foundation models and as this account's US inference profiles.
  bedrock_statements = {
    for key, role in local.roles : key => {
      Sid    = "InvokeSelectedModels"
      Effect = "Allow"
      Action = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
      Resource = flatten([
        for family in role.models : [
          for region in var.bedrock_regions : [
            "arn:aws:bedrock:${region}::foundation-model/${family}*",
            "arn:aws:bedrock:${region}:${local.account_id}:inference-profile/us.${family}*",
          ]
        ]
      ])
    } if role.kind == "bedrock"
  }

  policies = {
    inventory-read = [{
      Sid      = "ReadReleaseRoleInlinePolicy"
      Effect   = "Allow"
      Action   = ["iam:GetRolePolicy"]
      Resource = [local.inventory_role_arn]
    }]
    inventory-write = [{
      Sid      = "ApplyReleaseRoleInlinePolicy"
      Effect   = "Allow"
      Action   = ["iam:GetRolePolicy", "iam:PutRolePolicy"]
      Resource = [local.inventory_role_arn]
    }]
    template-publish = [{
      Sid       = "CreateTemplateObjectsOnly"
      Effect    = "Allow"
      Action    = ["s3:PutObject"]
      Resource  = [local.template_objects]
      Condition = { Null = { "s3:if-none-match" = "false" } }
      }, {
      Sid      = "ReadBackRetriedTemplateObjects"
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = [local.template_objects]
    }]
    dev-stack-update = [{
      Sid      = "ReadDevStack"
      Effect   = "Allow"
      Action   = ["cloudformation:DescribeStacks", "cloudformation:DescribeStackEvents", "cloudformation:DescribeStackResource", "cloudformation:ListStackResources", "cloudformation:GetStackPolicy"]
      Resource = [local.dev_stack_arn]
      }, {
      Sid      = "DescribeAutoUpdateChangeSets"
      Effect   = "Allow"
      Action   = ["cloudformation:DescribeChangeSet"]
      Resource = [local.dev_stack_arn, local.dev_change_sets]
      }, {
      Sid       = "RunAutoUpdateChangeSets"
      Effect    = "Allow"
      Action    = ["cloudformation:CreateChangeSet", "cloudformation:ExecuteChangeSet", "cloudformation:DeleteChangeSet"]
      Resource  = [local.dev_stack_arn, local.dev_change_sets]
      Condition = { StringLike = { "cloudformation:ChangeSetName" = "honua-auto-update-*" } }
      }, {
      Sid      = "KeepDevStackProtected"
      Effect   = "Allow"
      Action   = ["cloudformation:SetStackPolicy", "cloudformation:UpdateTerminationProtection"]
      Resource = [local.dev_stack_arn]
      }, {
      Sid      = "ReadServerRollout"
      Effect   = "Allow"
      Action   = ["ecs:DescribeTaskDefinition", "batch:DescribeJobDefinitions", "elasticloadbalancing:DescribeTargetHealth"]
      Resource = ["*"]
      }, {
      Sid      = "ReadDevServiceAndTasks"
      Effect   = "Allow"
      Action   = ["ecs:DescribeServices", "ecs:DescribeTasks"]
      Resource = ["arn:aws:ecs:${local.dev_region_arn}:service/${local.dev_stack}-*/${local.dev_stack}-*", "arn:aws:ecs:${local.dev_region_arn}:task/${local.dev_stack}-*/*"]
      }, {
      Sid       = "RegisterServerTaskDefinitionsThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["ecs:RegisterTaskDefinition", "ecs:DeregisterTaskDefinition"]
      Resource  = ["*"]
      Condition = local.through_cloudformation
      }, {
      Sid      = "TagRegisteredTaskDefinitionsThroughCloudFormation"
      Effect   = "Allow"
      Action   = ["ecs:TagResource"]
      Resource = ["*"]
      Condition = merge(local.through_cloudformation, {
        StringEquals = { "ecs:CreateAction" = "RegisterTaskDefinition" }
      })
      }, {
      Sid       = "RollOutDevServiceThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["ecs:UpdateService"]
      Resource  = ["arn:aws:ecs:${local.dev_region_arn}:service/${local.dev_stack}-*/${local.dev_stack}-*"]
      Condition = local.through_cloudformation
      }, {
      Sid    = "PassDevTaskRolesThroughCloudFormation"
      Effect = "Allow"
      Action = ["iam:PassRole"]
      Resource = [for role in ["TaskRole", "ExecutionRole", "BatchJobRole", "BatchExecutionRole"] :
      "${local.dev_iam_arn}:role/${local.dev_stack}-${role}-*"]
      Condition = merge(local.through_cloudformation, {
        StringEquals = { "iam:PassedToService" = ["ecs-tasks.amazonaws.com", "batch.amazonaws.com"] }
      })
      }, {
      # CloudFormation names an unnamed job definition <LogicalId>-<suffix>, without the stack name.
      Sid       = "RegisterBatchJobDefinitionsThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["batch:RegisterJobDefinition", "batch:DeregisterJobDefinition", "batch:TagResource"]
      Resource  = ["arn:aws:batch:${local.dev_region_arn}:job-definition/BatchDefinition-*"]
      Condition = local.through_cloudformation
      }, {
      Sid      = "ReadStackRuntimePolicies"
      Effect   = "Allow"
      Action   = ["iam:GetRolePolicy", "iam:GetPolicy", "iam:GetPolicyVersion", "iam:ListPolicyVersions"]
      Resource = ["${local.dev_iam_arn}:role/${local.dev_stack}-TaskRole-*", "${local.dev_iam_arn}:policy/${local.dev_stack}-BatchSubmitPolicy-*"]
      }, {
      Sid       = "UpdateOperationsPolicyThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["iam:PutRolePolicy"]
      Resource  = ["${local.dev_iam_arn}:role/${local.dev_stack}-TaskRole-*"]
      Condition = local.through_cloudformation
      }, {
      Sid       = "UpdateBatchSubmitPolicyThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["iam:CreatePolicyVersion", "iam:DeletePolicyVersion"]
      Resource  = ["${local.dev_iam_arn}:policy/${local.dev_stack}-BatchSubmitPolicy-*"]
      Condition = local.through_cloudformation
      }, {
      Sid       = "InvokePreUpgradeSnapshotThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["lambda:InvokeFunction"]
      Resource  = ["arn:aws:lambda:${local.dev_region_arn}:function:${local.dev_stack}-PrefixLookupFunction-*"]
      Condition = local.through_cloudformation
      }, {
      Sid    = "ReadDevStackRoles"
      Effect = "Allow"
      Action = ["iam:GetRole"]
      Resource = [for role in ["TaskRole", "ExecutionRole", "BatchJobRole", "BatchExecutionRole"] :
      "${local.dev_iam_arn}:role/${local.dev_stack}-${role}-*"]
      }, {
      Sid      = "ReadDevScalingAndAlarms"
      Effect   = "Allow"
      Action   = ["application-autoscaling:DescribeScalableTargets", "application-autoscaling:DescribeScalingPolicies", "application-autoscaling:DescribeScalingActivities", "cloudwatch:DescribeAlarms"]
      Resource = ["*"]
      }, {
      Sid       = "UpdateDevScalingThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["application-autoscaling:RegisterScalableTarget", "application-autoscaling:PutScalingPolicy"]
      Resource  = ["*"]
      Condition = local.through_cloudformation
      }, {
      Sid       = "UpdateDevAlarmsThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["cloudwatch:PutMetricAlarm"]
      Resource  = ["arn:aws:cloudwatch:${local.dev_region_arn}:alarm:${local.dev_stack}-*"]
      Condition = local.through_cloudformation
      }, {
      Sid      = "ResolveDevStackAttributes"
      Effect   = "Allow"
      Action   = ["rds:DescribeDBInstances", "lambda:GetFunction"]
      Resource = ["arn:aws:rds:${local.dev_region_arn}:db:${local.dev_stack}-*", "arn:aws:lambda:${local.dev_region_arn}:function:${local.dev_stack}-*"]
      }, {
      Sid       = "ResolveDevStackKeyAttributes"
      Effect    = "Allow"
      Action    = ["kms:DescribeKey"]
      Resource  = ["*"]
      Condition = { StringEquals = { "aws:ResourceTag/aws:cloudformation:stack-name" = local.dev_stack } }
      }, {
      Sid      = "ResolveDevStackAttributesWithoutResourceScope"
      Effect   = "Allow"
      Action   = ["ecs:DescribeClusters", "elasticloadbalancing:DescribeLoadBalancers", "elasticloadbalancing:DescribeTargetGroups", "ec2:DescribeVpcs", "cloudfront:GetDistribution", "backup:DescribeBackupVault"]
      Resource = ["*"]
    }]
  }
}

module "oidc" {
  source   = "../../components/aws-github-oidc"
  for_each = local.roles

  create_oidc_provider       = false
  existing_oidc_provider_arn = var.oidc_provider_arn

  github_owner             = "honua-io"
  github_repository        = each.value.repository
  github_oidc_subjects     = ["repo:honua-io/${each.value.repository}:environment:${each.value.environment}"]
  role_name                = each.value.role_name
  cert_permissions_enabled = false
  # Eval and live-LLM runs, and a stack update that runs on its caller's session, can outlast one hour.
  max_session_duration_seconds = contains(["bedrock", "dev-stack-update"], each.value.kind) ? 7200 : 3600

  name_prefix = each.value.repository
  environment = each.value.environment
  purpose     = "ci-${each.key}"
  tags        = { Owner = "honua-platform" }
}

resource "aws_iam_role_policy" "grant" {
  for_each = local.roles

  name = each.key
  role = module.oidc[each.key].role_name
  # Encoded per branch: the statement lists differ in length, which a conditional cannot unify.
  policy = each.value.kind == "bedrock" ? jsonencode({
    Version   = "2012-10-17"
    Statement = [local.bedrock_statements[each.key]]
    }) : jsonencode({
    Version   = "2012-10-17"
    Statement = local.policies[each.value.kind]
  })

  lifecycle {
    precondition {
      condition     = var.dev_stack_name == null || var.dev_stack_region != null
      error_message = "dev_stack_region is required with dev_stack_name."
    }
  }
}
