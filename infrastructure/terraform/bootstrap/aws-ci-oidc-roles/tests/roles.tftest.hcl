# Trust and permissions of the CI OIDC roles. Rendered by the real AWS
# provider with fake credentials; nothing reaches AWS.

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
  skip_requesting_account_id  = true
}

override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/t", user_id = "AIDATEST" }
}

# for_each module instances are overridden one by one.
override_data {
  target = module.oidc["bedrock-smoke"].data.aws_caller_identity.current
  values = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/t", user_id = "AIDATEST" }
}

override_data {
  target = module.oidc["bedrock-smoke"].data.aws_region.current
  values = { name = "us-east-1", id = "us-east-1" }
}

override_data {
  target = module.oidc["bedrock-eval"].data.aws_caller_identity.current
  values = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/t", user_id = "AIDATEST" }
}

override_data {
  target = module.oidc["bedrock-eval"].data.aws_region.current
  values = { name = "us-east-1", id = "us-east-1" }
}

override_data {
  target = module.oidc["bedrock-console"].data.aws_caller_identity.current
  values = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/t", user_id = "AIDATEST" }
}

override_data {
  target = module.oidc["bedrock-console"].data.aws_region.current
  values = { name = "us-east-1", id = "us-east-1" }
}

override_data {
  target = module.oidc["inventory-plan"].data.aws_caller_identity.current
  values = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/t", user_id = "AIDATEST" }
}

override_data {
  target = module.oidc["inventory-plan"].data.aws_region.current
  values = { name = "us-east-1", id = "us-east-1" }
}

override_data {
  target = module.oidc["inventory-apply"].data.aws_caller_identity.current
  values = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/t", user_id = "AIDATEST" }
}

override_data {
  target = module.oidc["inventory-apply"].data.aws_region.current
  values = { name = "us-east-1", id = "us-east-1" }
}

variables {
  oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
}

run "each_role_trusts_one_exact_environment_subject" {
  command = plan

  assert {
    condition = {
      for key, role in module.oidc : key => jsondecode(role.trust_policy_json).Statement[0].Condition
      } == {
      for key, subject in {
        bedrock-smoke   = "repo:honua-io/honua-server:environment:bedrock-smoke"
        bedrock-eval    = "repo:honua-io/honua-sdk-js:environment:bedrock-eval"
        bedrock-console = "repo:honua-io/honua-console:environment:bedrock-live-llm"
        inventory-plan  = "repo:honua-io/honua-iac:environment:cell-inventory-plan"
        inventory-apply = "repo:honua-io/honua-iac:environment:cell-inventory-apply"
        } : key => {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = subject
        }
      }
    }
    error_message = "Each role must trust exactly its consumer's environment subject (no ref, pull_request or wildcard subject)."
  }

  assert {
    condition     = alltrue([for role in module.oidc : length(role.cert_policy_names) == 0])
    error_message = "No CI role may carry the certification policy."
  }
}

run "bedrock_roles_invoke_only_their_model_families" {
  command = plan

  assert {
    condition = alltrue([
      for key in ["bedrock-smoke", "bedrock-console"] :
      jsondecode(aws_iam_role_policy.grant[key].policy).Statement == [{
        Sid    = "InvokeSelectedModels"
        Effect = "Allow"
        Action = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
        Resource = [
          "arn:aws:bedrock:us-east-1::foundation-model/anthropic.*",
          "arn:aws:bedrock:us-east-1:123456789012:inference-profile/us.anthropic.*",
          "arn:aws:bedrock:us-east-2::foundation-model/anthropic.*",
          "arn:aws:bedrock:us-east-2:123456789012:inference-profile/us.anthropic.*",
          "arn:aws:bedrock:us-west-1::foundation-model/anthropic.*",
          "arn:aws:bedrock:us-west-1:123456789012:inference-profile/us.anthropic.*",
          "arn:aws:bedrock:us-west-2::foundation-model/anthropic.*",
          "arn:aws:bedrock:us-west-2:123456789012:inference-profile/us.anthropic.*",
        ]
      }]
    ])
    error_message = "The server smoke and console roles may only invoke Anthropic models, directly or through the US inference profiles."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.grant["bedrock-eval"].policy).Statement == [{
      Sid    = "InvokeSelectedModels"
      Effect = "Allow"
      Action = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
      Resource = [
        "arn:aws:bedrock:us-east-1::foundation-model/anthropic.*",
        "arn:aws:bedrock:us-east-1:123456789012:inference-profile/us.anthropic.*",
        "arn:aws:bedrock:us-east-2::foundation-model/anthropic.*",
        "arn:aws:bedrock:us-east-2:123456789012:inference-profile/us.anthropic.*",
        "arn:aws:bedrock:us-west-1::foundation-model/anthropic.*",
        "arn:aws:bedrock:us-west-1:123456789012:inference-profile/us.anthropic.*",
        "arn:aws:bedrock:us-west-2::foundation-model/anthropic.*",
        "arn:aws:bedrock:us-west-2:123456789012:inference-profile/us.anthropic.*",
        "arn:aws:bedrock:us-east-1::foundation-model/amazon.nova-*",
        "arn:aws:bedrock:us-east-1:123456789012:inference-profile/us.amazon.nova-*",
        "arn:aws:bedrock:us-east-2::foundation-model/amazon.nova-*",
        "arn:aws:bedrock:us-east-2:123456789012:inference-profile/us.amazon.nova-*",
        "arn:aws:bedrock:us-west-1::foundation-model/amazon.nova-*",
        "arn:aws:bedrock:us-west-1:123456789012:inference-profile/us.amazon.nova-*",
        "arn:aws:bedrock:us-west-2::foundation-model/amazon.nova-*",
        "arn:aws:bedrock:us-west-2:123456789012:inference-profile/us.amazon.nova-*",
      ]
    }]
    error_message = "The sdk-js eval role may invoke the Anthropic and Amazon Nova models its workflow selects, and nothing else."
  }
}

run "inventory_roles_touch_only_the_release_role" {
  command = plan

  assert {
    condition = jsondecode(aws_iam_role_policy.grant["inventory-plan"].policy).Statement == [{
      Sid      = "ReadReleaseRoleInlinePolicy"
      Effect   = "Allow"
      Action   = ["iam:GetRolePolicy"]
      Resource = ["arn:aws:iam::123456789012:role/honua-release-cicd"]
    }]
    error_message = "The plan role may only read the release role's inline policy."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.grant["inventory-apply"].policy).Statement == [{
      Sid      = "ApplyReleaseRoleInlinePolicy"
      Effect   = "Allow"
      Action   = ["iam:GetRolePolicy", "iam:PutRolePolicy"]
      Resource = ["arn:aws:iam::123456789012:role/honua-release-cicd"]
    }]
    error_message = "The apply role may only read and write the release role's inline policy."
  }
}

run "reject_non_us_bedrock_region" {
  command = plan
  variables {
    bedrock_regions = ["eu-west-1"]
  }
  expect_failures = [var.bedrock_regions]
}

run "reject_foreign_oidc_provider" {
  command = plan
  variables {
    oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/oidc.example.com"
  }
  expect_failures = [var.oidc_provider_arn]
}

run "no_publish_role_until_the_hosting_bucket_is_named" {
  command = plan

  assert {
    condition     = !contains(keys(module.oidc), "launch-stack-publish")
    error_message = "Without launch_stack_template_bucket there must be no Launch Stack publish role."
  }
}

run "publish_role_only_creates_and_reads_template_objects" {
  command = plan
  variables {
    launch_stack_template_bucket = "honua-template-hosting-bucket"
  }

  override_data {
    target = module.oidc["launch-stack-publish"].data.aws_caller_identity.current
    values = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/t", user_id = "AIDATEST" }
  }

  override_data {
    target = module.oidc["launch-stack-publish"].data.aws_region.current
    values = { name = "us-east-1", id = "us-east-1" }
  }

  assert {
    condition = jsondecode(module.oidc["launch-stack-publish"].trust_policy_json).Statement[0].Condition == {
      StringEquals = {
        "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        "token.actions.githubusercontent.com:sub" = "repo:honua-io/honua-marketplace:environment:launch-stack-publish"
      }
    }
    error_message = "The publish role must trust only the honua-marketplace launch-stack-publish environment."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.grant["launch-stack-publish"].policy).Statement == [{
      Sid       = "CreateTemplateObjectsOnly"
      Effect    = "Allow"
      Action    = ["s3:PutObject"]
      Resource  = ["arn:aws:s3:::honua-template-hosting-bucket/templates/*"]
      Condition = { Null = { "s3:if-none-match" = "false" } }
      }, {
      Sid      = "ReadBackRetriedTemplateObjects"
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = ["arn:aws:s3:::honua-template-hosting-bucket/templates/*"]
    }]
    error_message = "The publish role may only create objects under templates/ with a conditional write and read them back."
  }

  assert {
    condition     = length(module.oidc["launch-stack-publish"].cert_policy_names) == 0 && module.oidc["launch-stack-publish"].role_name == "honua-marketplace-gha-launch-stack-publish"
    error_message = "The publish role carries no certification policy and has the documented name."
  }
}

run "reject_invalid_template_bucket" {
  command = plan
  variables {
    launch_stack_template_bucket = "Not_A_Bucket"
  }
  expect_failures = [var.launch_stack_template_bucket]
}

run "no_dev_stack_role_until_the_stack_is_named" {
  command = plan

  assert {
    condition     = !contains(keys(module.oidc), "dev-stack-update")
    error_message = "Without dev_stack_name there must be no dev stack update role."
  }
}

run "dev_stack_role_changes_only_the_named_stack_image" {
  command = plan
  variables {
    dev_stack_name   = "honua-dev"
    dev_stack_region = "us-west-2"
  }

  override_data {
    target = module.oidc["dev-stack-update"].data.aws_caller_identity.current
    values = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/t", user_id = "AIDATEST" }
  }

  override_data {
    target = module.oidc["dev-stack-update"].data.aws_region.current
    values = { name = "us-east-1", id = "us-east-1" }
  }

  assert {
    condition = jsondecode(module.oidc["dev-stack-update"].trust_policy_json).Statement[0].Condition == {
      StringEquals = {
        "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        "token.actions.githubusercontent.com:sub" = "repo:honua-io/honua-marketplace:environment:dev-stack-update"
      }
    }
    error_message = "The dev stack role must trust only the honua-marketplace dev-stack-update environment."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.grant["dev-stack-update"].policy).Statement == [{
      Sid      = "ReadDevStack"
      Effect   = "Allow"
      Action   = ["cloudformation:DescribeStacks", "cloudformation:DescribeStackEvents", "cloudformation:DescribeStackResource", "cloudformation:ListStackResources", "cloudformation:GetStackPolicy"]
      Resource = ["arn:aws:cloudformation:us-west-2:123456789012:stack/honua-dev/*"]
      }, {
      Sid      = "DescribeAutoUpdateChangeSets"
      Effect   = "Allow"
      Action   = ["cloudformation:DescribeChangeSet"]
      Resource = ["arn:aws:cloudformation:us-west-2:123456789012:stack/honua-dev/*", "arn:aws:cloudformation:us-west-2:123456789012:changeSet/honua-auto-update-*/*"]
      }, {
      Sid       = "RunAutoUpdateChangeSets"
      Effect    = "Allow"
      Action    = ["cloudformation:CreateChangeSet", "cloudformation:ExecuteChangeSet", "cloudformation:DeleteChangeSet"]
      Resource  = ["arn:aws:cloudformation:us-west-2:123456789012:stack/honua-dev/*", "arn:aws:cloudformation:us-west-2:123456789012:changeSet/honua-auto-update-*/*"]
      Condition = { StringLike = { "cloudformation:ChangeSetName" = "honua-auto-update-*" } }
      }, {
      Sid      = "KeepDevStackProtected"
      Effect   = "Allow"
      Action   = ["cloudformation:SetStackPolicy", "cloudformation:UpdateTerminationProtection"]
      Resource = ["arn:aws:cloudformation:us-west-2:123456789012:stack/honua-dev/*"]
      }, {
      Sid      = "ReadServerRollout"
      Effect   = "Allow"
      Action   = ["ecs:DescribeTaskDefinition", "batch:DescribeJobDefinitions", "elasticloadbalancing:DescribeTargetHealth"]
      Resource = ["*"]
      }, {
      Sid      = "ReadDevServiceAndTasks"
      Effect   = "Allow"
      Action   = ["ecs:DescribeServices", "ecs:DescribeTasks"]
      Resource = ["arn:aws:ecs:us-west-2:123456789012:service/honua-dev-*/honua-dev-*", "arn:aws:ecs:us-west-2:123456789012:task/honua-dev-*/*"]
      }, {
      Sid       = "RegisterServerTaskDefinitionsThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["ecs:RegisterTaskDefinition", "ecs:DeregisterTaskDefinition"]
      Resource  = ["*"]
      Condition = { "ForAnyValue:StringEquals" = { "aws:CalledVia" = ["cloudformation.amazonaws.com"] } }
      }, {
      Sid      = "TagRegisteredTaskDefinitionsThroughCloudFormation"
      Effect   = "Allow"
      Action   = ["ecs:TagResource"]
      Resource = ["*"]
      Condition = {
        "ForAnyValue:StringEquals" = { "aws:CalledVia" = ["cloudformation.amazonaws.com"] }
        StringEquals               = { "ecs:CreateAction" = "RegisterTaskDefinition" }
      }
      }, {
      Sid       = "RollOutDevServiceThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["ecs:UpdateService"]
      Resource  = ["arn:aws:ecs:us-west-2:123456789012:service/honua-dev-*/honua-dev-*"]
      Condition = { "ForAnyValue:StringEquals" = { "aws:CalledVia" = ["cloudformation.amazonaws.com"] } }
      }, {
      Sid    = "PassDevTaskRolesThroughCloudFormation"
      Effect = "Allow"
      Action = ["iam:PassRole"]
      Resource = [
        "arn:aws:iam::123456789012:role/honua-dev-TaskRole-*",
        "arn:aws:iam::123456789012:role/honua-dev-ExecutionRole-*",
        "arn:aws:iam::123456789012:role/honua-dev-BatchJobRole-*",
        "arn:aws:iam::123456789012:role/honua-dev-BatchExecutionRole-*",
      ]
      Condition = {
        "ForAnyValue:StringEquals" = { "aws:CalledVia" = ["cloudformation.amazonaws.com"] }
        StringEquals               = { "iam:PassedToService" = ["ecs-tasks.amazonaws.com", "batch.amazonaws.com"] }
      }
      }, {
      Sid       = "RegisterBatchJobDefinitionsThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["batch:RegisterJobDefinition", "batch:DeregisterJobDefinition", "batch:TagResource"]
      Resource  = ["arn:aws:batch:us-west-2:123456789012:job-definition/BatchDefinition-*"]
      Condition = { "ForAnyValue:StringEquals" = { "aws:CalledVia" = ["cloudformation.amazonaws.com"] } }
      }, {
      Sid      = "ReadStackRuntimePolicies"
      Effect   = "Allow"
      Action   = ["iam:GetRolePolicy", "iam:GetPolicy", "iam:GetPolicyVersion", "iam:ListPolicyVersions"]
      Resource = ["arn:aws:iam::123456789012:role/honua-dev-TaskRole-*", "arn:aws:iam::123456789012:policy/honua-dev-BatchSubmitPolicy-*"]
      }, {
      Sid       = "UpdateOperationsPolicyThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["iam:PutRolePolicy"]
      Resource  = ["arn:aws:iam::123456789012:role/honua-dev-TaskRole-*"]
      Condition = { "ForAnyValue:StringEquals" = { "aws:CalledVia" = ["cloudformation.amazonaws.com"] } }
      }, {
      Sid       = "UpdateBatchSubmitPolicyThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["iam:CreatePolicyVersion", "iam:DeletePolicyVersion"]
      Resource  = ["arn:aws:iam::123456789012:policy/honua-dev-BatchSubmitPolicy-*"]
      Condition = { "ForAnyValue:StringEquals" = { "aws:CalledVia" = ["cloudformation.amazonaws.com"] } }
      }, {
      Sid       = "InvokePreUpgradeSnapshotThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["lambda:InvokeFunction"]
      Resource  = ["arn:aws:lambda:us-west-2:123456789012:function:honua-dev-PrefixLookupFunction-*"]
      Condition = { "ForAnyValue:StringEquals" = { "aws:CalledVia" = ["cloudformation.amazonaws.com"] } }
      }, {
      Sid      = "ReadDevStackRoles"
      Effect   = "Allow"
      Action   = ["iam:GetRole"]
      Resource = ["arn:aws:iam::123456789012:role/honua-dev-TaskRole-*", "arn:aws:iam::123456789012:role/honua-dev-ExecutionRole-*", "arn:aws:iam::123456789012:role/honua-dev-BatchJobRole-*", "arn:aws:iam::123456789012:role/honua-dev-BatchExecutionRole-*"]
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
      Condition = { "ForAnyValue:StringEquals" = { "aws:CalledVia" = ["cloudformation.amazonaws.com"] } }
      }, {
      Sid       = "UpdateDevAlarmsThroughCloudFormation"
      Effect    = "Allow"
      Action    = ["cloudwatch:PutMetricAlarm"]
      Resource  = ["arn:aws:cloudwatch:us-west-2:123456789012:alarm:honua-dev-*"]
      Condition = { "ForAnyValue:StringEquals" = { "aws:CalledVia" = ["cloudformation.amazonaws.com"] } }
      }, {
      Sid      = "ResolveDevStackAttributes"
      Effect   = "Allow"
      Action   = ["rds:DescribeDBInstances", "lambda:GetFunction"]
      Resource = ["arn:aws:rds:us-west-2:123456789012:db:honua-dev-*", "arn:aws:lambda:us-west-2:123456789012:function:honua-dev-*"]
      }, {
      Sid       = "ResolveDevStackKeyAttributes"
      Effect    = "Allow"
      Action    = ["kms:DescribeKey"]
      Resource  = ["*"]
      Condition = { StringEquals = { "aws:ResourceTag/aws:cloudformation:stack-name" = "honua-dev" } }
      }, {
      Sid      = "ResolveDevStackAttributesWithoutResourceScope"
      Effect   = "Allow"
      Action   = ["ecs:DescribeClusters", "elasticloadbalancing:DescribeLoadBalancers", "elasticloadbalancing:DescribeTargetGroups", "ec2:DescribeVpcs", "cloudfront:GetDistribution", "backup:DescribeBackupVault"]
      Resource = ["*"]
    }]
    error_message = "The dev stack role holds only what an image-only change set on the named stack calls."
  }

  assert {
    condition = alltrue([
      for statement in jsondecode(aws_iam_role_policy.grant["dev-stack-update"].policy).Statement :
      length([for action in statement.Action : action if can(regex("^(secretsmanager|rds|s3|kms|ssm):|^cloudformation:(DeleteStack|UpdateStack|CreateStack)$", action)) && !contains(["rds:DescribeDBInstances", "kms:DescribeKey"], action)]) == 0
    ])
    error_message = "The dev stack role must not read secrets, write RDS, S3, KMS or SSM (it may only describe the database and keys), or create, update or delete stacks directly."
  }

  assert {
    condition = alltrue([
      for statement in jsondecode(aws_iam_role_policy.grant["dev-stack-update"].policy).Statement :
      try(statement.Condition["ForAnyValue:StringEquals"]["aws:CalledVia"], []) == ["cloudformation.amazonaws.com"]
      if length([for action in statement.Action : action if can(regex(":(Put|Create|Delete|Register|Deregister|Update|Tag|Pass|Invoke)", action)) && !startswith(action, "cloudformation:")]) > 0
    ])
    error_message = "Every non-CloudFormation write must happen only through CloudFormation (aws:CalledVia)."
  }

  assert {
    condition     = module.oidc["dev-stack-update"].role_name == "honua-marketplace-gha-dev-stack-update" && length(module.oidc["dev-stack-update"].cert_policy_names) == 0
    error_message = "The dev stack role carries no certification policy and has the documented name."
  }
}

run "dev_stack_needs_its_region" {
  command = plan
  variables {
    dev_stack_name = "honua-dev"
  }

  override_data {
    target = module.oidc["dev-stack-update"].data.aws_caller_identity.current
    values = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/t", user_id = "AIDATEST" }
  }

  override_data {
    target = module.oidc["dev-stack-update"].data.aws_region.current
    values = { name = "us-east-1", id = "us-east-1" }
  }

  expect_failures = [aws_iam_role_policy.grant]
}

run "reject_long_or_invalid_dev_stack_name" {
  command = plan
  variables {
    dev_stack_name   = "a-stack-name-longer-than-thirty-two-chars"
    dev_stack_region = "us-west-2"
  }
  expect_failures = [var.dev_stack_name]
}
