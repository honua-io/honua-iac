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
}
