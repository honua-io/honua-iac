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
  target          = aws_iam_role.runs_itself
  values          = { arn = "arn:aws:iam::000000000002:role/HonuaGateRunsItself" }
}
override_resource {
  override_during = plan
  target          = aws_iam_policy.runs_itself_boundary
  values          = { arn = "arn:aws:iam::000000000002:policy/HonuaGateRunsItselfBoundary" }
}

run "runs_itself_trust_and_session_are_workflow_pinned" {
  command = plan
  assert {
    condition     = aws_iam_role.runs_itself.name == "HonuaGateRunsItself" && aws_iam_role.runs_itself.max_session_duration == 14400
    error_message = "Runs-Itself role must be named HonuaGateRunsItself with a 4-hour (14400s) direct OIDC session."
  }
  assert {
    condition     = aws_iam_role.runs_itself.permissions_boundary == aws_iam_policy.runs_itself_boundary.arn && aws_iam_policy.runs_itself_boundary.name == "HonuaGateRunsItselfBoundary"
    error_message = "Runs-Itself role must attach HonuaGateRunsItselfBoundary."
  }
  assert {
    condition     = aws_iam_policy.runs_itself_boundary.policy == aws_iam_role_policy.runs_itself.policy && output.runs_itself_role_arn == aws_iam_role.runs_itself.arn
    error_message = "Permissions boundary must match the inline policy identically and the role ARN must be exported."
  }
  assert {
    condition = jsondecode(aws_iam_role.runs_itself.assume_role_policy) == {
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Principal = { Federated = "arn:aws:iam::000000000002:oidc-provider/token.actions.githubusercontent.com" }
        Action    = "sts:AssumeRoleWithWebIdentity"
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
    }
    error_message = "Trust policy must enforce exact aud, sub, and job_workflow_ref for produce-runs-itself-proof.yml and live-failure-suite.yml on refs/heads/trunk."
  }
  assert {
    condition = alltrue([for workflow_ref in [
      "honua-io/honua-release/.github/workflows/produce-runs-itself-proof.yml@refs/heads/feature",
      "honua-io/honua-release/.github/workflows/produce-runs-itself-proof.yml@refs/pull/1/merge",
      "honua-io/honua-release/.github/workflows/live-failure-suite.yml@refs/heads/feature",
      "honua-io/honua-release/.github/workflows/live-failure-suite.yml@refs/pull/1/merge",
      "honua-io/honua-release/.github/workflows/produce-launch-stack-proof.yml@refs/heads/trunk",
      "honua-io/another-repo/.github/workflows/produce-runs-itself-proof.yml@refs/heads/trunk"
    ] : !contains(jsondecode(aws_iam_role.runs_itself.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:job_workflow_ref"], workflow_ref)])
    error_message = "Other workflows, non-trunk refs, and foreign repositories must not match job_workflow_ref."
  }
  assert {
    condition     = !contains(jsondecode(aws_iam_role.lane.assume_role_policy).Statement[0].Principal.AWS, aws_iam_role.runs_itself.arn)
    error_message = "HonuaGateRunsItself must stay isolated from HonuaGateLane trust."
  }
}

run "runs_itself_shared_account_denies_and_gate_fences" {
  command = plan
  variables {
    shared_account          = true
    protected_state_buckets = ["synthetic-state"]
    protected_ssm_paths     = ["/synthetic/gate"]
    budget_alert_email      = "gate@example.invalid"
  }
  assert {
    condition     = aws_iam_policy.runs_itself_boundary.policy == aws_iam_role_policy.runs_itself.policy
    error_message = "Boundary and inline policy must remain identical in shared-account mode."
  }
  assert {
    condition = (
      length(jsonencode(jsondecode(aws_iam_policy.runs_itself_boundary.policy))) <= 6144 &&
      length(jsonencode(jsondecode(aws_iam_role_policy.runs_itself.policy))) <= 10240 &&
      length(jsonencode(jsondecode(aws_iam_role.runs_itself.assume_role_policy))) <= 2048
    )
    error_message = "Runs-Itself boundary, inline, and trust policies must fit AWS IAM character quotas."
  }
  assert {
    condition = alltrue([
      for action in [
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
        ] : anytrue([
          for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
            statement.Sid == "DenyForbiddenOperations" && statement.Effect == "Deny" && statement.Resource == "*" && contains(statement.Action, action),
            false
          )
      ])
    ])
    error_message = "Forbidden stack, task-definition, exec, FIS template write, and secret operations must be explicitly denied."
  }
  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
        statement.Sid == "GateFisTemplateAccess" &&
        statement.Effect == "Allow" &&
        toset(statement.Action) == toset(["fis:GetExperimentTemplate", "fis:StartExperiment"]) &&
        statement.Resource == "arn:aws:fis:us-east-1:000000000002:experiment-template/*" &&
        statement.Condition.StringEquals["aws:ResourceTag/HonuaGate"] == "true" &&
        statement.Condition.StringEquals["aws:ResourceTag/honua:chaos-target"] == "true" &&
        statement.Condition.StringLike["aws:ResourceTag/honua:stack-name"] == "honua-gate-*" &&
        statement.Condition.StringLike["aws:ResourceTag/aws:cloudformation:stack-name"] == "honua-gate-*",
        false
      )
      ]) && anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
        statement.Sid == "GateFisExperimentStart" &&
        statement.Effect == "Allow" &&
        toset(statement.Action) == toset(["fis:StartExperiment", "fis:TagResource"]) &&
        statement.Resource == "arn:aws:fis:us-east-1:000000000002:experiment/*" &&
        statement.Condition.StringEquals["aws:RequestTag/HonuaGate"] == "true" &&
        statement.Condition.StringEquals["aws:RequestTag/honua:chaos-target"] == "true" &&
        statement.Condition.StringLike["aws:RequestTag/honua:stack-name"] == "honua-gate-*",
        false
      )
      ]) && anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
        statement.Sid == "GateFisExperimentControl" &&
        statement.Effect == "Allow" &&
        toset(statement.Action) == toset(["fis:GetExperiment", "fis:ListExperimentResolvedTargets", "fis:StopExperiment"]) &&
        statement.Resource == "arn:aws:fis:us-east-1:000000000002:experiment/*" &&
        statement.Condition.StringEquals["aws:ResourceTag/HonuaGate"] == "true" &&
        statement.Condition.StringEquals["aws:ResourceTag/honua:chaos-target"] == "true" &&
        statement.Condition.StringLike["aws:ResourceTag/honua:stack-name"] == "honua-gate-*",
        false
      )
    ])
    error_message = "FIS actions on HonuaGateRunsItself must require the gate tags, and templates must also carry the CloudFormation-owned stack-name tag."
  }
  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
        statement.Sid == "DenyOtherRegions" &&
        statement.Effect == "Deny" &&
        statement.Condition.StringNotEquals["aws:RequestedRegion"] == "us-east-1" &&
        toset(statement.NotAction) == toset(["iam:*", "route53:*", "cloudfront:*"]),
        false
      )
    ])
    error_message = "Shared-account mode must explicitly deny non-us-east-1 regions."
  }
  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
        statement.Effect == "Deny" &&
        statement.Action == "*" &&
        toset(statement.Resource) == toset(local.protected_controls.Resource),
        false
      )
    ])
    error_message = "Runs-Itself role must include protected bootstrap controls denies."
  }
  assert {
    condition = alltrue([
      for action in [
        "ecs:StopTask",
        "rds:StopDBInstance",
        "rds:StartDBInstance",
        "cloudwatch:SetAlarmState",
        "cloudformation:CreateChangeSet",
        "cloudformation:ExecuteChangeSet",
        "cloudformation:DeleteChangeSet",
        "cloudformation:TagResource",
        "sqs:ReceiveMessage",
        "sqs:DeleteMessage"
        ] : (
        anytrue([
          for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement :
          statement.Effect == "Allow" && contains(flatten([try(statement.Action, [])]), action)
        ]) &&
        alltrue([
          for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement :
          !(statement.Effect == "Allow" && contains(flatten([try(statement.Action, [])]), action)) ||
          alltrue([
            for resource in flatten([statement.Resource]) :
            can(regex("^arn:aws:[a-z0-9-]+:us-east-1:000000000002:(stack/|service/|task/|service-deployment/|service-revision/|db:|alarm:)?honua-gate-", resource))
          ])
        ])
      )
    ])
    error_message = "Every mutating Runs-Itself action must be strictly scoped to honua-gate-* resources in us-east-1 and the gate account."
  }
  assert {
    condition = [
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : statement
      if statement.Effect == "Allow" && anytrue([for action in flatten([statement.Action]) : can(regex("(?i)tagresource|^cloudformation:\\*", action)) && startswith(action, "cloudformation:")])
      ] == [{
        Sid      = "TagGateStacksInChangeSets", Effect = "Allow", Action = "cloudformation:TagResource"
        Resource = "arn:aws:cloudformation:us-east-1:000000000002:stack/honua-gate-*/*"
        Condition = {
          StringEquals         = { "cloudformation:CreateAction" = ["CreateChangeSet", "ExecuteChangeSet"] }
          StringEqualsIfExists = { "aws:RequestTag/HonuaGate" = "true" }
        }
    }]
    error_message = "Runs-Itself may tag only honua-gate-* stacks, only through a change set, and never remove a tag or change the gate tag."
  }
  assert {
    condition = [
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : statement
      if statement.Effect == "Allow" && anytrue([for action in flatten([statement.Action]) : startswith(action, "s3:")])
      ] == [{
        Sid      = "ReadGateTestStackTemplate", Effect = "Allow", Action = "s3:GetObject"
        Resource = "arn:aws:s3:::honua-gate-templates-000000000002/templates/*/ephemeral-test-stack.yaml"
    }]
    error_message = "Runs-Itself may read only the test stack's own template, and write none."
  }
  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
        statement.Sid == "PassGateCfnRole" &&
        statement.Effect == "Allow" &&
        statement.Action == "iam:PassRole" &&
        statement.Resource == local.service_role_arn &&
        statement.Condition.StringEquals["iam:PassedToService"] == "cloudformation.amazonaws.com",
        false
      )
      ]) && alltrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement :
      !(statement.Effect == "Allow" && contains(flatten([try(statement.Action, [])]), "iam:PassRole")) ||
      statement.Resource == local.service_role_arn
    ])
    error_message = "iam:PassRole must be limited to HonuaGateCloudFormation for cloudformation.amazonaws.com only."
  }
  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
        statement.Sid == "ListGateTasks" &&
        statement.Effect == "Allow" &&
        statement.Action == "ecs:ListTasks" &&
        statement.Resource == "*" &&
        statement.Condition.ArnLike["ecs:cluster"] == "arn:aws:ecs:us-east-1:000000000002:cluster/honua-gate-*-Cluster-*",
        false
      )
    ])
    error_message = "ecs:ListTasks must remain conditioned to honua-gate-*-Cluster-* clusters in us-east-1."
  }
  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
        statement.Sid == "GateAlarmReads" &&
        statement.Effect == "Allow" &&
        toset(statement.Action) == toset(["cloudwatch:DescribeAlarms"]) &&
        statement.Resource == "arn:aws:cloudwatch:us-east-1:000000000002:alarm:*",
        false
      )
    ])
    error_message = "Read-only DescribeAlarms must allow alarm:* so CompositeAlarm reads (OpsAlarmSiteDown) succeed."
  }
  assert {
    condition = [
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : toset(flatten([statement.Action]))
      if statement.Effect == "Allow" && statement.Resource == "*" && !can(statement.Condition)
      ] == [toset([
        "elasticloadbalancing:DescribeTargetHealth", "rds:DescribeEvents", "cloudwatch:GetMetricStatistics",
        "cloudwatch:GetMetricData", "fis:ListExperimentTemplates"
    ])]
    error_message = "Without a resource scope Runs-Itself may only read health states, database events, metrics and the template list."
  }
  assert {
    condition = !anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement :
      statement.Effect == "Allow" && anytrue([
        for action in flatten([try(statement.Action, [])]) :
        can(regex("^(budgets:|logs:|cloudformation:.*Drift|rds:RebootDBInstance|ec2:.*NetworkAcl|elasticloadbalancing:(CreateTargetGroup|ModifyListener)|codedeploy:)", action))
      ])
    ])
    error_message = "Runs-Itself must have no budget, log or drift access, direct RDS reboot, NACL, canary, or blue-green permissions."
  }
  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
        statement.Sid == "GateWatchdogState" &&
        statement.Effect == "Allow" &&
        toset(statement.Action) == toset(["ssm:GetParameter"]) &&
        statement.Resource == "arn:aws:ssm:us-east-1:000000000002:parameter/honua/honua-gate-*/watchdog/*",
        false
      )
    ])
    error_message = "SSM reads must be limited to gate stack watchdog parameters."
  }
  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
        statement.Sid == "GateNotifications" &&
        statement.Effect == "Allow" &&
        toset(statement.Action) == toset(["sns:ListSubscriptionsByTopic", "sqs:GetQueueAttributes"]),
        false
      )
      ]) && anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : try(
        statement.Sid == "GateNotificationTap" &&
        statement.Effect == "Allow" &&
        toset(statement.Action) == toset(["sqs:ReceiveMessage", "sqs:DeleteMessage"]) &&
        statement.Resource == "arn:aws:sqs:us-east-1:000000000002:honua-gate-*-tap",
        false
      )
      ]) && !anytrue([
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement :
      statement.Effect == "Allow" && length(setintersection(toset(flatten([try(statement.Action, [])])), toset(["sns:Publish", "sqs:SendMessage"]))) > 0
    ])
    error_message = "Runs-Itself drains only its tap queue and never publishes notices."
  }
  assert {
    condition = [
      for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement : statement
      if statement.Effect == "Allow" && anytrue([for action in flatten([statement.Action]) : can(regex("^(secretsmanager|kms|iam):", action))])
      ] == [
      {
        Sid       = "PassGateCfnRole", Effect = "Allow", Action = "iam:PassRole", Resource = local.service_role_arn
        Condition = { StringEquals = { "iam:PassedToService" = "cloudformation.amazonaws.com" } }
      },
      {
        Sid       = "CreateFisServiceLinkedRole", Effect = "Allow", Action = "iam:CreateServiceLinkedRole"
        Resource  = "arn:aws:iam::000000000002:role/aws-service-role/fis.amazonaws.com/AWSServiceRoleForFIS"
        Condition = { StringEquals = { "iam:AWSServiceName" = "fis.amazonaws.com" } }
      },
      {
        Sid       = "StoreGateDatabasePassword", Effect = "Allow", Action = "secretsmanager:PutSecretValue"
        Resource  = "arn:aws:secretsmanager:us-east-1:000000000002:secret:ApplicationDatabaseCredenti*"
        Condition = { StringLike = { "aws:ResourceTag/aws:cloudformation:stack-name" = "honua-gate-*" } }
      },
      {
        Sid       = "EncryptGateDatabasePassword", Effect = "Allow", Action = ["kms:GenerateDataKey", "kms:Decrypt"]
        Resource  = "arn:aws:kms:us-east-1:000000000002:key/*"
        Condition = { StringEquals = { "aws:ResourceTag/HonuaGate" = "true", "kms:ViaService" = "secretsmanager.us-east-1.amazonaws.com" } }
      }
    ]
    error_message = "Secret, key and IAM grants must be exactly: pass the CloudFormation role, create the FIS service-linked role, and write (never read) a gate stack's application database password."
  }
  assert {
    condition = alltrue([
      for name, allowed in {
        "ApplicationDatabaseCredenti-AbCdEfGhIjKl-MnOpQr" = true
        "DatabaseCredentials-AbCdEfGhIjKl-MnOpQr"         = false
        "AdminSecret-AbCdEfGhIjKl-MnOpQr"                 = false
        } : allowed == anytrue([
          for statement in jsondecode(aws_iam_role_policy.runs_itself.policy).Statement :
          can(regex("^${replace(statement.Resource, "*", ".*")}$", "arn:aws:secretsmanager:us-east-1:000000000002:secret:${name}"))
          if try(statement.Sid, "") == "StoreGateDatabasePassword"
      ])
    ])
    error_message = "The password grant must match the name CloudFormation generates, which shortens the logical id, and no other secret."
  }
  assert {
    condition = (
      contains(local.boundary_ownership_deny.NotResource, "arn:aws:ecs:*:*:task/honua-gate-*") &&
      contains(local.boundary_ownership_deny.NotAction, "ecs:ListTasks") &&
      contains(local.boundary_ownership_deny.NotAction, "elasticloadbalancing:DescribeTargetHealth") &&
      contains(local.boundary_ownership_deny.NotAction, "backup:ListBackupJobs") &&
      length(jsonencode(jsondecode(aws_iam_policy.workload_boundary.policy))) <= 6144
    )
    error_message = "Workload boundary must exempt gate ECS tasks and resource-star Watchdog/task metadata reads while staying within 6144 chars."
  }
}
