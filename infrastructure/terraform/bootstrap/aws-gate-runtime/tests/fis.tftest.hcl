# Synthetic fixtures only; no live AWS calls.
mock_provider "aws" {
  override_during = plan
  mock_data "aws_iam_openid_connect_provider" {
    defaults = { arn = "arn:aws:iam::000000000002:oidc-provider/token.actions.githubusercontent.com" }
  }
  mock_resource "aws_secretsmanager_secret" { defaults = { arn = "arn:aws:secretsmanager:us-east-1:000000000002:secret:honua-gate/idp/client-secret-abcdef" } }
  mock_resource "aws_cognito_user_pool" { defaults = { id = "us-east-1_Synthetic", arn = "arn:aws:cognito-idp:us-east-1:000000000002:userpool/us-east-1_Synthetic" } }
  mock_resource "aws_iam_role" { defaults = { arn = "arn:aws:iam::000000000002:role/mock" } }
  mock_resource "aws_iam_policy" { defaults = { arn = "arn:aws:iam::000000000002:policy/mock" } }
}
mock_provider "archive" {}
variables {
  member_account_id   = "000000000002"
  lane_principal_arns = ["arn:aws:iam::000000000001:role/GateOperator"]
}
override_resource {
  override_during = plan
  target          = aws_iam_policy.fis_boundary
  values          = { arn = "arn:aws:iam::000000000002:policy/HonuaGateFisBoundary" }
}
override_resource {
  override_during = plan
  target          = aws_iam_role.cloudformation
  values          = { name = "HonuaGateCloudFormation", arn = "arn:aws:iam::000000000002:role/HonuaGateCloudFormation" }
}

run "fis_boundary_and_cloudformation_chaos_are_least_privilege" {
  command = plan
  variables {
    shared_account          = true
    protected_state_buckets = ["synthetic-state"]
    protected_ssm_paths     = ["/synthetic/gate"]
    budget_alert_email      = "gate@example.invalid"
  }
  assert {
    condition = (
      aws_iam_policy.fis_boundary.name == "HonuaGateFisBoundary" &&
      output.fis_boundary_arn == aws_iam_policy.fis_boundary.arn &&
      length(jsonencode(jsondecode(aws_iam_policy.fis_boundary.policy))) <= 6144 &&
      length(jsonencode(jsondecode(aws_iam_policy.cloudformation_chaos.policy))) <= 6144
    )
    error_message = "FIS boundary and CloudFormation chaos policies must be named, exported, and fit AWS managed-policy quotas."
  }
  assert {
    condition = (
      aws_iam_role_policy_attachment.cloudformation_chaos.role == aws_iam_role.cloudformation.name &&
      aws_iam_role_policy_attachment.cloudformation_chaos.policy_arn == aws_iam_policy.cloudformation_chaos.arn &&
      contains(local.service_role_ownership_deny.NotAction, "fis:*") &&
      !contains(local.boundary_ownership_deny.NotAction, "fis:*")
    )
    error_message = "Only HonuaGateCloudFormation receives the FIS ownership exemption and managed chaos policy."
  }
  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_policy.fis_boundary.policy).Statement : try(
        statement.Sid == "StopTaggedGateTasks" &&
        statement.Effect == "Allow" &&
        toset(statement.Action) == toset(["ecs:StopTask"]) &&
        statement.Resource == "arn:aws:ecs:us-east-1:000000000002:task/honua-gate-*-Cluster-*/*" &&
        statement.Condition.ArnLike["ecs:cluster"] == "arn:aws:ecs:us-east-1:000000000002:cluster/honua-gate-*-Cluster-*" &&
        statement.Condition.StringEquals["aws:ResourceTag/HonuaGate"] == "true" &&
        statement.Condition.StringEquals["aws:ResourceTag/honua:chaos-target"] == "true" &&
        statement.Condition.StringLike["aws:ResourceTag/honua:stack-name"] == "honua-gate-*",
        false
      )
      ]) && anytrue([
      for statement in jsondecode(aws_iam_policy.fis_boundary.policy).Statement : try(
        statement.Sid == "RebootTaggedGateDatabase" &&
        statement.Effect == "Allow" &&
        toset(statement.Action) == toset(["rds:RebootDBInstance"]) &&
        statement.Resource == "arn:aws:rds:us-east-1:000000000002:db:honua-gate-*" &&
        statement.Condition.StringEquals["aws:ResourceTag/HonuaGate"] == "true" &&
        statement.Condition.StringEquals["aws:ResourceTag/honua:chaos-target"] == "true" &&
        statement.Condition.StringEquals["aws:ResourceTag/honua:stack-variant"] == "high-availability" &&
        statement.Condition.StringLike["aws:ResourceTag/honua:stack-name"] == "honua-gate-*",
        false
      )
      ]) && anytrue([
      for statement in jsondecode(aws_iam_policy.fis_boundary.policy).Statement : try(
        statement.Sid == "DenyNonHaDatabaseReboot" &&
        statement.Effect == "Deny" &&
        toset(statement.Action) == toset(["rds:RebootDBInstance"]) &&
        statement.Condition.StringNotEqualsIfExists["aws:ResourceTag/honua:stack-variant"] == "high-availability",
        false
      )
      ]) && anytrue([
      for statement in jsondecode(aws_iam_policy.fis_boundary.policy).Statement : try(
        statement.Sid == "DescribeGateFisStopAlarms" &&
        statement.Effect == "Allow" &&
        toset(statement.Action) == toset(["cloudwatch:DescribeAlarms"]) &&
        statement.Resource == "arn:aws:cloudwatch:us-east-1:000000000002:alarm:honua-gate-*",
        false
      )
      ]) && anytrue([
      for statement in jsondecode(aws_iam_policy.fis_boundary.policy).Statement : try(
        statement.Sid == "DenyOtherRegions" && statement.Effect == "Deny",
        false
      )
    ])
    error_message = "FIS boundary must fence task stops and HA-only database reboots by gate ARN, cluster, and chaos/variant tags, scope stop-condition alarm reads, and deny other regions."
  }
  assert {
    condition = !anytrue([
      for policy in [aws_iam_policy.fis_boundary.policy, aws_iam_policy.cloudformation_chaos.policy] : anytrue([
        for statement in jsondecode(policy).Statement :
        statement.Effect == "Allow" && anytrue([
          for action in flatten([try(statement.Action, [])]) :
          can(regex("^(ec2:.*NetworkAcl|elasticloadbalancing:(CreateTargetGroup|ModifyListener)|codedeploy:)", action))
        ])
      ])
    ])
    error_message = "FIS policies must not grant NACL/network-partition, canary target-group, listener, or blue-green permissions."
  }
  assert {
    condition = alltrue([
      for sid in ["DenyFisWithoutGateTag", "DenyFisWithoutChaosTag", "DenyFisWithoutStackTag", "DenyFisUntagRequiredKeys", "DenyFisNonTemplateActions"] : anytrue([
        for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement : try(
          statement.Sid == sid && statement.Effect == "Deny",
          false
        )
      ])
    ])
    error_message = "HonuaGateCloudFormationChaos must independently deny writes missing any of the three gate tags, deny stripping required tag keys, and deny non-template FIS actions."
  }
  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement : try(
        statement.Sid == "CreateGateFisRole" &&
        statement.Resource == "arn:aws:iam::000000000002:role/honua-gate-*-fis-role" &&
        statement.Condition.ArnEquals["iam:PermissionsBoundary"] == aws_iam_policy.fis_boundary.arn,
        false
      )
      ]) && anytrue([
      for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement : try(
        statement.Sid == "PassGateFisRole" &&
        statement.Action == "iam:PassRole" &&
        statement.Resource == "arn:aws:iam::000000000002:role/honua-gate-*-fis-role" &&
        statement.Condition.StringEquals["iam:PassedToService"] == "fis.amazonaws.com",
        false
      )
    ])
    error_message = "HonuaGateCloudFormationChaos must limit FIS role creation and passing to honua-gate-*-fis-role with HonuaGateFisBoundary."
  }
  assert {
    condition = one([
      for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement : statement if try(statement.Sid, "") == "UseGateFisActions"
      ]) == {
      Sid    = "UseGateFisActions", Effect = "Allow"
      Action = ["fis:CreateExperimentTemplate", "fis:UpdateExperimentTemplate"]
      Resource = [
        "arn:aws:fis:us-east-1:000000000002:action/aws:ecs:stop-task",
        "arn:aws:fis:us-east-1:000000000002:action/aws:rds:reboot-db-instances",
        "arn:aws:fis:us-east-1:000000000002:action/aws:ecs:task-kill-process"
      ]
      } && alltrue([
        for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement :
        statement.Resource == "arn:aws:fis:us-east-1:000000000002:experiment-template/*"
        if startswith(try(statement.Sid, ""), "DenyFisWithout")
    ])
    error_message = "Template writes must be allowed on exactly the three fault actions, and the tag denies must not reach AWS-owned action ARNs, which carry no tags."
  }
  assert {
    condition = alltrue([
      for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement : anytrue([
        try(statement.Condition.StringLike["aws:RequestTag/aws:cloudformation:stack-name"], "") == "honua-gate-*",
        try(statement.Condition.StringLike["aws:ResourceTag/aws:cloudformation:stack-name"], "") == "honua-gate-*"
      ])
      if statement.Effect == "Allow" && contains(flatten([statement.Action]), "fis:TagResource")
      ]) && one([
      for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement : statement if try(statement.Sid, "") == "DenyFisTagTakeover"
      ]).Condition == {
      StringNotLikeIfExists = {
        "aws:ResourceTag/aws:cloudformation:stack-name" = "honua-gate-*"
        "aws:RequestTag/aws:cloudformation:stack-name"  = "honua-gate-*"
      }
      } && one([
        for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement : statement if try(statement.Sid, "") == "ManageTaggedFisTemplates"
    ]).Condition.StringLike["aws:ResourceTag/aws:cloudformation:stack-name"] == "honua-gate-*"
    error_message = "Tagging a FIS template must need the CloudFormation-owned stack-name tag, so gate tags cannot be put on a template another stack or person owns."
  }
  assert {
    condition = alltrue([
      for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement : statement.Resource == local.stack_arn
      if statement.Effect == "Allow" && anytrue([for action in flatten([statement.Action]) : startswith(action, "cloudformation:")])
      ]) && alltrue([
      for action in ["cloudformation:CreateStack", "cloudformation:UpdateStack", "cloudformation:DeleteStack", "cloudformation:DescribeStacks"] : anytrue([
        for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement :
        statement.Effect == "Allow" && contains(flatten([statement.Action]), action)
      ])
      ]) && anytrue([
      for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement :
      statement.Effect == "Deny" && try(statement.Condition.StringNotEqualsIfExists["aws:RequestTag/HonuaGate"], "") == "true" &&
      statement.Action == "cloudformation:CreateStack"
      ]) && contains(local.service_role_ownership_deny.NotAction, "cloudformation:*") && !contains(local.boundary_ownership_deny.NotAction, "cloudformation:*") && alltrue([
      for statement in jsondecode(aws_iam_role_policy.cloudformation.policy).Statement :
      statement.Effect != "Allow" || !anytrue([for action in flatten([try(statement.Action, [])]) : startswith(action, "cloudformation:")])
    ])
    error_message = "HonuaGateCloudFormation must manage nested stacks named and tagged as gate stacks only, and workloads must not."
  }
  assert {
    condition = toset(flatten([
      for statement in jsondecode(aws_iam_policy.cloudformation_chaos.policy).Statement :
      [for action in flatten([statement.Action]) : action if startswith(action, "cloudformation:")]
      if statement.Effect == "Allow"
      ])) == toset([
      "cloudformation:CreateStack", "cloudformation:UpdateStack", "cloudformation:DeleteStack", "cloudformation:DescribeStacks",
      "cloudformation:DescribeStackEvents", "cloudformation:ListStackResources", "cloudformation:GetStackPolicy",
      "cloudformation:SetStackPolicy", "cloudformation:GetTemplate", "cloudformation:UpdateTerminationProtection",
      "cloudformation:TagResource"
    ])
    error_message = "HonuaGateCloudFormation may only create, update, read, tag and delete nested stacks."
  }
  assert {
    condition = [
      for statement in flatten([
        for policy in [
          aws_iam_policy.cloudformation_chaos.policy, aws_iam_role_policy.cloudformation.policy, aws_iam_policy.cloudformation_fences.policy,
          aws_iam_policy.cloudformation_restores.policy, aws_iam_policy.cloudformation_workload_policies.policy
        ] : jsondecode(policy).Statement
      ]) : statement
      if statement.Effect == "Allow" && contains(flatten([try(statement.Action, [])]), "iam:PassRole") && anytrue([
        for pattern in flatten([try(statement.Resource, [])]) : can(regex("^${replace(pattern, "*", ".*")}$", local.service_role_arn))
      ])
      ] == [{
        Sid       = "PassOwnRoleToNestedStacks", Effect = "Allow", Action = "iam:PassRole"
        Resource  = "arn:aws:iam::000000000002:role/HonuaGateCloudFormation"
        Condition = { StringEquals = { "iam:PassedToService" = "cloudformation.amazonaws.com" } }
    }]
    error_message = "HonuaGateCloudFormation must pass itself, and to CloudFormation only, or no nested stack is created."
  }
  assert {
    condition = [
      for statement in jsondecode(aws_iam_policy.fis_boundary.policy).Statement : statement
      if statement.Effect == "Allow" && anytrue([for action in flatten([statement.Action]) : startswith(action, "rds:")]) && statement.Resource == "*"
    ][*].Action == [["rds:DescribeDBInstances"]]
    error_message = "Only the read of database metadata may be unscoped in the FIS boundary."
  }
}
