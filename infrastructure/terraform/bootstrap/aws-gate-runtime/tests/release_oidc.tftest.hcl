# Synthetic fixtures only; deployment identifiers come from private SSM configuration.
mock_provider "aws" {
  mock_data "aws_iam_openid_connect_provider" {
    defaults = { arn = "arn:aws:iam::000000000002:oidc-provider/token.actions.githubusercontent.com" }
  }
  override_during = plan
  mock_resource "aws_secretsmanager_secret" { defaults = { arn = "arn:aws:secretsmanager:us-east-1:000000000002:secret:honua-gate/idp/client-secret-abcdef" } }
  mock_resource "aws_cognito_user_pool" { defaults = { id = "us-east-1_Synthetic", arn = "arn:aws:cognito-idp:us-east-1:000000000002:userpool/us-east-1_Synthetic" } }
  mock_resource "aws_iam_role" { defaults = { arn = "arn:aws:iam::000000000002:role/mock" } }
  mock_resource "aws_iam_policy" { defaults = { arn = "arn:aws:iam::000000000002:policy/mock" } }
  mock_resource "aws_lambda_function" { defaults = { arn = "arn:aws:lambda:us-east-1:000000000002:function:honua-gate-reaper" } }
  mock_resource "aws_cloudwatch_event_rule" { defaults = { arn = "arn:aws:events:us-east-1:000000000002:rule/mock" } }
  mock_resource "aws_cloudwatch_log_group" { defaults = { arn = "arn:aws:logs:us-east-1:000000000002:log-group:/aws/lambda/honua-gate-reaper" } }
}
mock_provider "archive" {}
variables {
  member_account_id   = format("%012d", 2)
  lane_principal_arns = [format("arn:aws:iam::%s:role/GateOperator", format("%012d", 1))]
}
override_resource {
  override_during = plan
  target          = aws_iam_role.release_actions
  values          = { arn = "arn:aws:iam::000000000002:role/HonuaGateReleaseActions" }
}
override_resource {
  override_during = plan
  target          = aws_iam_role.lane
  values          = { arn = "arn:aws:iam::000000000002:role/HonuaGateLane" }
}
override_resource {
  override_during = plan
  target          = aws_iam_role.leftover_list
  values          = { arn = "arn:aws:iam::000000000002:role/HonuaGateLeftoverList" }
}
run "release_role_can_assume_gate_lane" {
  command = plan
  assert {
    condition = contains(jsondecode(aws_iam_role.lane.assume_role_policy).Statement[0].Principal.AWS,
    "arn:aws:iam::${var.member_account_id}:role/HonuaGateReleaseActions")
    error_message = "The release producer role must be trusted by the gate lane."
  }
}

run "release_oidc_is_exact_and_has_no_direct_workload_permissions" {
  command = plan
  assert {
    condition = jsondecode(aws_iam_role.release_actions.assume_role_policy) == {
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Principal = { Federated = "arn:aws:iam::000000000002:oidc-provider/token.actions.githubusercontent.com" }
        Action    = "sts:AssumeRoleWithWebIdentity"
        Condition = { StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:honua-io/honua-release:environment:gate"
        } }
      }]
    }
    error_message = "Trust must require the exact GitHub provider, STS audience, release repository and default gate environment subject."
  }
  assert {
    condition = jsondecode(aws_iam_role_policy.release_actions.policy) == {
      Version   = "2012-10-17"
      Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Resource = aws_iam_role.lane.arn }]
    } && output.release_actions_role_arn == aws_iam_role.release_actions.arn
    error_message = "This policy of the output role must allow only AssumeRole for HonuaGateLane."
  }
  assert {
    condition = alltrue([for subject in [
      "repo:honua-io/another-repo:environment:gate",
      "repo:honua-io/honua-release:environment:production",
      "repo:honua-io/honua-release:environment:gate:ref:refs/heads/feature",
      "repo:honua-io/honua-release:environment:gate:ref:refs/tags/release",
      "repo:honua-io/honua-release:environment:gate:ref:refs/pull/1/merge",
      "repo:honua-io/honua-release:environment:gate:ref:refs/heads/trunk",
      "repo:honua-io/honua-release:ref:refs/heads/trunk"
    ] : jsondecode(aws_iam_role.release_actions.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] != subject])
    error_message = "Foreign repositories, other environments, custom subjects and subjects without an environment must be rejected."
  }
}

run "only_the_release_role_assumes_the_list_role" {
  command = plan
  assert {
    condition = jsondecode(aws_iam_role.leftover_list.assume_role_policy) == {
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Action    = "sts:AssumeRole"
        Principal = { AWS = "arn:aws:iam::000000000002:role/HonuaGateReleaseActions" }
      }]
    }
    error_message = "Only the release producer role may assume the list role; lane hosts may not."
  }
  assert {
    condition = (aws_iam_role.leftover_list.name == "HonuaGateLeftoverList" && aws_iam_role.leftover_list.max_session_duration == 3600 &&
    output.leftover_list_role_arn == aws_iam_role.leftover_list.arn)
    error_message = "The list role is exported and keeps the one-hour limit of a chained session."
  }
}

run "list_role_only_reads" {
  command = plan
  assert {
    condition = jsondecode(aws_iam_role_policy.leftover_list.policy) == {
      Version = "2012-10-17"
      Statement = [
        {
          Sid      = "ReadLeftoverMetadata"
          Effect   = "Allow"
          Resource = "*"
          Action = [
            "cloudformation:ListStacks",
            "cloudformation:DescribeStacks",
            "rds:DescribeDBSnapshots",
            "rds:DescribeDBInstances",
            "backup:ListBackupVaults",
            "s3:ListAllMyBuckets",
            "s3:GetBucketTagging",
            "s3:GetBucketObjectLockConfiguration",
            "s3:GetEncryptionConfiguration",
            "logs:DescribeLogGroups",
            "ssm:DescribeParameters",
            "ssm:DescribeInstanceInformation",
            "ssm:DescribeActivations",
            "secretsmanager:ListSecrets",
            "kms:ListAliases",
            "iam:ListRoles",
            "cloudtrail:DescribeTrails",
            "config:DescribeConfigurationRecorders",
            "config:DescribeDeliveryChannels",
            "guardduty:ListDetectors",
            "tag:GetResources"
          ]
        },
        {
          Sid    = "ReadNamedLeftovers"
          Effect = "Allow"
          Action = [
            "cloudformation:ListStackResources",
            "cloudformation:GetTemplate",
            "backup:ListRecoveryPointsByBackupVault",
            "backup:ListTags",
            "logs:ListTagsForResource",
            "ssm:ListTagsForResource",
            "cognito-idp:DescribeUserPool",
            "kms:DescribeKey",
            "kms:ListResourceTags",
            "iam:GetRole"
          ]
          Resource = [
            "arn:aws:cloudformation:us-east-1:000000000002:stack/*",
            "arn:aws:backup:us-east-1:000000000002:backup-vault:*",
            "arn:aws:logs:us-east-1:000000000002:log-group:*",
            "arn:aws:ssm:us-east-1:000000000002:parameter/*",
            "arn:aws:cognito-idp:us-east-1:000000000002:userpool/*",
            "arn:aws:kms:us-east-1:000000000002:key/*",
            "arn:aws:iam::000000000002:role/*"
          ]
        },
        {
          Sid      = "MeasureGateBuckets"
          Effect   = "Allow"
          Action   = "s3:ListBucketVersions"
          Resource = "arn:aws:s3:::honua-gate-*"
        }
      ]
    }
    error_message = "The list role gets exactly the reads of list mode: no write, no secret value, object or log content."
  }
  assert {
    condition     = length(aws_iam_role_policy.leftover_list.policy) <= 10240
    error_message = "The inline policies of a role together may have at most 10,240 characters."
  }
}

run "release_role_assumes_only_the_lane_and_list_roles" {
  command = plan
  assert {
    condition = flatten([for policy in [aws_iam_role_policy.release_actions.policy, aws_iam_role_policy.assume_leftover_list.policy] : jsondecode(policy).Statement]) == [
      { Effect = "Allow", Action = "sts:AssumeRole", Resource = "arn:aws:iam::000000000002:role/HonuaGateLane" },
      { Effect = "Allow", Action = "sts:AssumeRole", Resource = "arn:aws:iam::000000000002:role/HonuaGateLeftoverList" }
    ]
    error_message = "The release producer role may assume the lane role and the list role and do nothing else."
  }
  assert {
    # Trust and output included, so a policy or attachment in any form adds a reference.
    condition = {
      for reference in ["aws_iam_role\\.release_actions\\b", "aws_iam_role\\.leftover_list\\b", "HonuaGateReleaseActions", "managed_policy_arns|inline_policy"] :
      reference => length(flatten([for file in fileset(path.module, "*.tf") : regexall(reference, file("${path.module}/${file}"))]))
      } == {
      "aws_iam_role\\.release_actions\\b" = 5
      "aws_iam_role\\.leftover_list\\b"   = 3
      "HonuaGateReleaseActions"           = 1
      "managed_policy_arns|inline_policy" = 0
    }
    error_message = "A new use of the release or list role must be reviewed: neither may get a policy or attachment besides those checked here."
  }
  assert {
    condition     = flatten([for file in fileset(path.module, "*.tf") : regexall("HonuaGateLeftover\\w*", file("${path.module}/${file}"))]) == ["HonuaGateLeftoverList"]
    error_message = "The list role is named once, and no role may delete leftovers: the deletion list is not approved."
  }
  assert {
    condition     = toset(flatten([for file in fileset(path.module, "*.tf") : regexall("resource \"aws_iam_role\" \"(\\w+)\"", file("${path.module}/${file}"))])) == toset(["cloudformation", "fault_agent", "idp_callbacks", "lane", "leftover_list", "reaper", "release_actions", "runs_itself"])
    error_message = "A new role in this root must be added here after a check that it is not a role that deletes leftovers."
  }
}
