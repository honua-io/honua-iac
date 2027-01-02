# Synthetic fixtures only; deployment identifiers come from private SSM configuration.
mock_provider "aws" {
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
run "lane_is_stack_only_and_workloads_are_bounded" {
  command = plan
  assert {
    condition     = jsondecode(aws_iam_role_policy.lane.policy).Statement[0].Resource == format("arn:aws:cloudformation:us-east-1:%s:stack/honua-gate-*/*", format("%012d", 2)) && jsondecode(aws_iam_role_policy.lane.policy).Statement[0].Condition.StringEquals["cloudformation:RoleArn"] == local.service_role_arn
    error_message = "Lane mutations require a gate stack name and the single service role."
  }
  assert {
    condition     = contains(jsondecode(aws_iam_role_policy.lane.policy).Statement[0].Action, "cloudformation:ContinueUpdateRollback")
    error_message = "The lane continues a failed gate rollback only through the single service role."
  }
  assert {
    condition = (
      length([for statement in jsondecode(aws_iam_role_policy.lane.policy).Statement : statement if try(
        statement.Sid == "ListGateSnapshots" && statement.Effect == "Allow" && statement.Action == "rds:DescribeDBSnapshots" &&
        alltrue([for resource in statement.Resource : can(regex(":(db|snapshot):honua-gate-\\*$", resource))]), false
        )]) == 1 && !anytrue([for statement in jsondecode(aws_iam_role_policy.lane.policy).Statement : try(
        # lane-recovery.tftest.hcl pins the recovery statements and the boundary.
        statement.Effect == "Allow" && !contains([for recovery in local.lane_recovery_statements : recovery.Sid], try(statement.Sid, "")) &&
        anytrue([for action in flatten([statement.Action]) : startswith(action, "rds:") && action != "rds:DescribeDBSnapshots"]), false
      )])
    )
    error_message = "Outside the recovery statements the lane may only list gate database snapshot metadata in RDS."
  }
  assert {
    condition     = jsondecode(aws_iam_role_policy.cloudformation.policy).Statement[2].Condition.ArnEquals["iam:PermissionsBoundary"] == aws_iam_policy.workload_boundary.arn
    error_message = "CloudFormation must enforce the workload boundary at role creation."
  }
  assert {
    condition     = jsondecode(aws_iam_policy.workload_boundary.policy).Statement[0].Effect == "Deny" && jsondecode(aws_iam_role_policy.cloudformation.policy).Statement[0] == jsondecode(aws_iam_policy.workload_boundary.policy).Statement[0]
    error_message = "Templates and workload code must be unable to modify the reaper."
  }
  assert {
    condition = alltrue([for resource in [
      "arn:aws:lambda:us-east-1:${var.member_account_id}:function:honua-gate-reaper",
      "arn:aws:lambda:us-east-1:${var.member_account_id}:function:honua-gate-reaper:version",
      "arn:aws:logs:us-east-1:${var.member_account_id}:log-group:/aws/lambda/honua-gate-reaper",
      "arn:aws:logs:us-east-1:${var.member_account_id}:log-group:/aws/lambda/honua-gate-reaper:log-stream:synthetic"
    ] : anytrue([for pattern in local.protected_controls.Resource : can(regex("^${replace(pattern, "*", ".*")}$", resource))])])
    error_message = "Compact deny patterns must protect the reaper, function qualifiers and log streams."
  }
  assert {
    condition     = contains(jsondecode(aws_iam_role_policy.cloudformation.policy).Statement[5].Condition.StringEquals["iam:AWSServiceName"], "ecs.application-autoscaling.amazonaws.com") && contains(jsondecode(aws_iam_role_policy.cloudformation.policy).Statement[5].Condition.StringEquals["iam:AWSServiceName"], "guardduty.amazonaws.com")
    error_message = "A fresh account must permit the ECS autoscaling and GuardDuty service-linked roles."
  }
  assert {
    condition     = aws_cloudwatch_event_rule.nightly.schedule_expression == "cron(0 3 * * ? *)" && aws_lambda_function.reaper.environment[0].variables["SERVICE_ROLE_ARN"] == local.service_role_arn
    error_message = "The nightly reaper must delete through the same service role."
  }
  assert {
    condition     = length(aws_budgets_budget.shared) == 0 && length(local.region_controls) == 0 && length(local.shared_controls) == 0
    error_message = "Default member-account behavior must remain unchanged."
  }
  assert {
    condition     = alltrue([for sid in ["NameFence", "ReaperRule", "DenySharedBudget"] : anytrue([for statement in jsondecode(aws_iam_policy.workload_boundary.policy).Statement : try(statement.Sid == sid && statement.Effect == "Deny", false)])])
    error_message = "Member mode must keep the gate-name fence and the reaper and budget denies."
  }
}
run "wildcard_trust_is_rejected" {
  command = plan
  variables { lane_principal_arns = [format("arn:aws:iam::%s:role/*", format("%012d", 1))] }
  expect_failures = [var.lane_principal_arns]
}
run "shared_account_denies_and_alert_budget" {
  command = plan
  variables {
    shared_account          = true
    protected_state_buckets = ["synthetic-state"]
    protected_ssm_paths     = ["/synthetic/gate"]
    budget_alert_email      = "gate@example.invalid"
  }
  assert {
    condition = alltrue([for policy in [aws_iam_role_policy.lane.policy, aws_iam_role_policy.cloudformation.policy, aws_iam_policy.workload_boundary.policy] : anytrue([
      for statement in jsondecode(policy).Statement : try(statement.Sid == "DenyOtherRegions" && statement.Effect == "Deny" && statement.Condition.StringNotEquals["aws:RequestedRegion"] == "us-east-1" && toset(statement.NotAction) == toset(["iam:*", "route53:*", "cloudfront:*"]), false)
    ])])
    error_message = "All lane, service and workload identities must carry the region deny."
  }
  assert {
    # The boundary repeats DenyState only for gate-prefixed state buckets (batch-jobs.tftest.hcl).
    condition = alltrue([for policy in [aws_iam_role_policy.cloudformation.policy, aws_iam_policy.workload_boundary.policy] : alltrue([
      for sid in policy == aws_iam_role_policy.cloudformation.policy ? ["DenyOtherBuckets", "DenyState", "DenyNonGateChanges"] : ["DenyOtherBuckets", "DenyNonGateChanges"] : anytrue([for statement in jsondecode(policy).Statement : try(statement.Sid == sid && statement.Effect == "Deny", false)])
    ])]) && anytrue([for statement in jsondecode(aws_iam_role_policy.cloudformation.policy).Statement : try(statement.Sid == "DenyPrivateParameters" && statement.Effect == "Deny", false)])
    error_message = "Service and workload identities must protect existing shared resources."
  }
  assert {
    condition = anytrue([for statement in jsondecode(aws_iam_role_policy.cloudformation.policy).Statement : try(statement.Sid == "DenyNonGateContentReads" && statement.Effect == "Deny", false)]) && alltrue([
      # Registry login is exempt for the gate server repository (ecr.tftest.hcl); job polling for Batch (batch-jobs.tftest.hcl).
      for action in setsubtract(local.shared_content_read_actions, ["ecr:GetAuthorizationToken", "batch:DescribeJobs"]) : !anytrue([for pattern in local.boundary_ownership_deny.NotAction : can(regex("(?i)^${replace(replace(replace(pattern, "/[.+()\\[\\]{}|^$\\\\]/", "\\$0"), "*", ".*"), "?", ".")}$", action))])
    ])
    error_message = "Service metadata exemptions need an explicit content deny; every content action must remain denied by the workload ownership control."
  }
  assert {
    condition = alltrue([
      for policy in [aws_iam_role_policy.cloudformation.policy, aws_iam_policy.workload_boundary.policy] : anytrue([
        for statement in jsondecode(policy).Statement : try(statement.Sid == "DenyNonGateChanges" && statement.Condition.StringNotLikeIfExists["aws:ResourceTag/aws:cloudformation:stack-name"] == "honua-gate-*" && (policy == aws_iam_role_policy.cloudformation.policy || !contains(statement.NotAction, "ec2:CreateTags")) && !contains(statement.NotAction, "route53:ChangeResourceRecordSets"), false)
      ])
    ]) && contains(local.service_role_ownership_deny.NotAction, "secretsmanager:Get*") && !contains(local.boundary_ownership_deny.NotAction, "secretsmanager:Get*")
    error_message = "Missing ownership tags must deny mutation. Only the service role keeps account-wide metadata reads."
  }
  assert {
    condition     = contains(local.shared_controls[1].Resource, "arn:aws:s3:::synthetic-state/*") && local.shared_controls[2].NotResource == "arn:aws:ssm:us-east-1:${format("%012d", 2)}:parameter/honua/honua-gate-*/watchdog/*" && !can(local.shared_controls[2].Resource) && local.shared_controls[2].Action == "ssm:*" && local.shared_controls[2].Effect == "Deny"
    error_message = "State objects need explicit protection, and SSM is denied everywhere except gate stack watchdog parameters."
  }
  assert {
    condition = anytrue([for statement in jsondecode(aws_iam_role_policy.cloudformation.policy).Statement : try(
      statement.Sid == "WatchdogParameters" && statement.Effect == "Allow" && statement.Action == "ssm:*" && statement.Resource == "arn:aws:ssm:us-east-1:${format("%012d", 2)}:parameter/honua/honua-gate-*/watchdog/*", false)
      ]) && anytrue([for statement in jsondecode(aws_iam_policy.workload_boundary.policy).Statement : try(
        # The boundary shares this statement with gate Connection roles and gate stacks; see connection-roles.tftest.hcl.
      statement.Effect == "Allow" && statement.Action == ["ssm:*", "sts:AssumeRole", "cloudformation:*tStackPolicy", "cloudformation:UpdateTer*"] && statement.Resource == ["arn:aws:ssm:us-east-1:${format("%012d", 2)}:parameter/honua/honua-gate-*/watchdog/*", "arn:aws:iam::${format("%012d", 2)}:role/honua-connection-gate-*", "arn:aws:cloudformation:*:${format("%012d", 2)}:stack/honua-gate-*"], false)
      ]) && alltrue([for policy in [aws_iam_role_policy.cloudformation.policy, aws_iam_policy.workload_boundary.policy] : alltrue([for statement in jsondecode(policy).Statement : !(statement.Effect == "Allow" && try(statement.Resource == "*", false) && anytrue([for action in flatten([try(statement.Action, [])]) : startswith(action, "ssm:")]))])
    ]) && contains(local.service_role_ownership_deny.NotAction, "ssm:*") && contains(local.boundary_ownership_deny.NotAction, "ssm:*")
    error_message = "SSM is allowed only on gate stack watchdog parameters; a new parameter has no stack tag, so the name, not the ownership deny, scopes SSM."
  }
  assert {
    condition     = alltrue([for statement in jsondecode(aws_iam_policy.workload_boundary.policy).Statement : !(statement.Effect == "Allow" && anytrue([for action in flatten([try(statement.Action, "*")]) : contains(["*", "iam:*", "iam:Pass*", "iam:PassRole"], action)])) || try(statement.Resource == local.workload_roles, false)])
    error_message = "The workload boundary may allow PassRole only on gate roles."
  }
  assert {
    condition     = length(aws_iam_policy.workload_boundary.policy) <= 6144 && length(aws_iam_role_policy.cloudformation.policy) <= 10240
    error_message = "Generated policies must fit AWS managed and inline policy size limits."
  }
  assert {
    condition     = local.stack_tag_controls[0].Effect == "Deny" && local.stack_tag_controls[0].Condition.StringNotEqualsIfExists["aws:RequestTag/HonuaGate"] == "true"
    error_message = "Gate creation and updates must include the budget allocation tag."
  }
  assert {
    condition = alltrue([for policy in [aws_iam_role_policy.lane.policy, aws_iam_policy.lane_boundary.policy] : anytrue([
      for statement in jsondecode(policy).Statement : try(statement.Sid == "TagGateStacks" && statement.Effect == "Allow" && statement.Action == "cloudformation:TagResource" && statement.Resource == local.stack_arn && toset(statement.Condition.StringEquals["cloudformation:CreateAction"]) == toset(["CreateStack", "UpdateStack"]), false)
    ])])
    error_message = "Tagged stack creation and updates require tagging permission in both lane policies."
  }
  assert {
    condition     = aws_budgets_budget.shared[0].limit_amount == "300" && one(aws_budgets_budget.shared[0].cost_filter).name == "TagKeyValue" && one(one(aws_budgets_budget.shared[0].cost_filter).values) == "user:HonuaGate$true" && one(aws_budgets_budget.shared[0].notification).threshold == 80
    error_message = "Shared mode must budget only gate-tagged costs with an 80 percent alert."
  }
  assert {
    condition = alltrue([
      for policy in [aws_iam_role_policy.cloudformation.policy, aws_iam_policy.workload_boundary.policy] : alltrue([
        for action in ["kms:*", "cloudwatch:*", "sns:*", "sqs:*", "events:*", "cloudtrail:*", "budgets:*", "ce:*", "guardduty:*", "backup:*"] : anytrue([
          for statement in jsondecode(policy).Statement : try(statement.Effect == "Allow" && contains(statement.Action, action), false)
        ])
      ])
    ]) && alltrue([for action in ["ssm:*", "bedrock:*", "bedrock-agentcore:*", "securityhub:*", "scheduler:*"] : !contains(local.workload_services, action)])
    error_message = "Launch Stack services must be allowed, and SSM, agents, Security Hub and Scheduler must stay out of the workload allow."
  }
  assert {
    condition = alltrue([
      for action in ["kms:CreateKey", "kms:CreateAlias", "cloudwatch:PutMetricAlarm", "cloudwatch:PutCompositeAlarm", "sns:CreateTopic", "sqs:CreateQueue", "events:PutRule", "events:PutTargets", "cloudtrail:CreateTrail", "budgets:ModifyBudget", "ce:CreateAnomaly*", "guardduty:CreateDetector"] : contains(local.shared_creation_actions, action)
    ])
    error_message = "Resource allocation APIs for the added Launch Stack services must remain available before a stack tag exists."
  }
  assert {
    condition = alltrue([
      for policy in [aws_iam_policy.cloudformation_fences.policy, aws_iam_policy.workload_boundary.policy] : alltrue([
        anytrue([for statement in jsondecode(policy).Statement : try(statement.Sid == "NameFence" && statement.Effect == "Deny" && toset(statement.NotResource) == toset(concat(["arn:aws:events:us-east-1:${format("%012d", 2)}:rule/honua-gate-*", "arn:aws:cloudwatch:us-east-1:${format("%012d", 2)}:alarm:honua-gate-*", "arn:aws:budgets::${format("%012d", 2)}:budget/honua-gate-*"], policy == aws_iam_policy.cloudformation_fences.policy ? ["arn:aws:cloudwatch:us-east-1:${format("%012d", 2)}:alarm:$${*}"] : ["arn:aws:events:*:*:rule/AwsBackupManagedRule*"])), false)]),
        anytrue([for statement in jsondecode(policy).Statement : try(statement.Sid == "ReaperRule" && statement.Action == "events:*" && statement.Resource == "arn:aws:events:us-east-1:${format("%012d", 2)}:rule/honua-gate-nightly-reaper", false)]),
        anytrue([for statement in jsondecode(policy).Statement : try(statement.Sid == "DenySharedBudget" && statement.Action == "budgets:*" && statement.Resource == "arn:aws:budgets::${format("%012d", 2)}:budget/honua-gate-shared-monthly", false)])
      ])
    ])
    error_message = "Create-and-update APIs must stay on gate names, and the reaper schedule and shared budget stay denied."
  }
}
run "protected_ssm_paths_cannot_overlap_gate_watchdog_parameters" {
  command = plan
  variables {
    shared_account          = true
    protected_state_buckets = ["synthetic-state"]
    protected_ssm_paths     = ["/synthetic/gate", "/honua/honua-gate-synthetic/watchdog/mode"]
    budget_alert_email      = "gate@example.invalid"
  }
  expect_failures = [var.protected_ssm_paths]
}
run "shared_account_requires_private_protection_inputs" {
  command = plan
  variables { shared_account = true }
  expect_failures = [var.protected_state_buckets, var.protected_ssm_paths, var.budget_alert_email]
}

run "shared_account_policy_quotas_with_deployment_sized_inputs" {
  command = plan
  variables {
    shared_account          = true
    protected_state_buckets = [for index in range(2) : format("synthetic-state-%047d", index)]
    protected_ssm_paths     = [for index in range(18) : format("/synthetic/gate/runtime/protected-parameter-%02d", index)]
    budget_alert_email      = "gate@example.invalid"
  }
  assert {
    condition = alltrue([
      for policy in [aws_iam_policy.lane_boundary.policy, aws_iam_policy.workload_boundary.policy, aws_iam_policy.cloudformation_fences.policy] :
      length(jsonencode(jsondecode(policy))) <= 6144
    ])
    error_message = "Every managed policy must fit the 6144-character quota with 18 protected paths and two state buckets; workload uses ${nonsensitive(length(jsonencode(jsondecode(aws_iam_policy.workload_boundary.policy))))} characters."
  }
  assert {
    condition = alltrue([
      for policy in [aws_iam_role_policy.lane.policy, aws_iam_role_policy.cloudformation.policy, aws_iam_role_policy.reaper.policy] :
      length(jsonencode(jsondecode(policy))) <= 10240
    ])
    error_message = "Every inline role policy must fit the 10240-character quota; CloudFormation uses ${nonsensitive(length(jsonencode(jsondecode(aws_iam_role_policy.cloudformation.policy))))} characters."
  }
  assert {
    condition = alltrue([
      for policy in [aws_iam_role.lane.assume_role_policy, aws_iam_role.cloudformation.assume_role_policy, aws_iam_role.reaper.assume_role_policy] :
      length(jsonencode(jsondecode(policy))) <= 2048
    ])
    error_message = "Every role trust policy must fit the 2048-character quota."
  }
}

run "stack_cognito_lifecycle_without_user_reads" {
  command = plan
  variables {
    shared_account          = true
    protected_state_buckets = ["synthetic-state"]
    protected_ssm_paths     = ["/synthetic/gate"]
    budget_alert_email      = "gate@example.invalid"
  }
  assert {
    condition = alltrue([
      for action in ["CreateUserPool", "DeleteUserPool", "UpdateUserPool", "CreateUserPoolClient", "DeleteUserPoolClient", "UpdateUserPoolClient", "CreateUserPoolDomain", "DeleteUserPoolDomain", "UpdateUserPoolDomain", "CreateGroup", "DeleteGroup", "UpdateGroup", "AdminCreateUser", "AdminDeleteUser", "AdminGetUser", "AdminListGroupsForUser", "AdminAddUserToGroup", "AdminRemoveUserFromGroup", "DescribeUserPool", "DescribeUserPoolClient", "DescribeUserPoolDomain", "GetGroup", "GetUserPoolMfaConfig", "SetUserPoolMfaConfig", "TagResource", "UntagResource", "ListTagsForResource"] : anytrue([
        for statement in concat(jsondecode(aws_iam_role_policy.cloudformation.policy).Statement, jsondecode(aws_iam_policy.cloudformation_restores.policy).Statement) :
        try(statement.Effect == "Allow" && anytrue([for pattern in flatten([statement.Action]) : can(regex("^${replace(pattern, "*", ".*")}$", "cognito-idp:${action}"))]), false)
      ])
    ])
    error_message = "CloudFormation must allow stack-owned Cognito pool, client, domain, group and user lifecycle."
  }
  assert {
    condition = toset([for pattern in local.workload_services : pattern if startswith(pattern, "cognito-idp:")]) == toset(["cognito-idp:DescribeUserPool*"]) && !anytrue([
      for action in ["CreateUserPool", "UpdateUserPoolClient", "AdminCreateUser", "AdminAddUserToGroup", "SetUserPoolMfaConfig", "TagResource"] : anytrue([
        for statement in jsondecode(aws_iam_policy.workload_boundary.policy).Statement : try(statement.Effect == "Allow" && anytrue([for pattern in flatten([statement.Action]) : can(regex("^${replace(pattern, "*", ".*")}$", "cognito-idp:${action}"))]), false)
      ])
    ])
    error_message = "Launch Stack workloads only describe their pool and client; Cognito lifecycle belongs to CloudFormation."
  }
  assert {
    condition = alltrue([for policy in [aws_iam_policy.workload_boundary.policy, aws_iam_role_policy.cloudformation.policy] : alltrue([
      for action in ["ListUsers", "ListUsersInGroup", "GetUser", "AdminInitiateAuth", "InitiateAuth"] : !anytrue([
        for statement in jsondecode(policy).Statement : try(statement.Effect == "Allow" && anytrue([for pattern in statement.Action : can(regex("^${replace(pattern, "*", ".*")}$", "cognito-idp:${action}"))]), false)
      ])
    ])])
    error_message = "Cognito lifecycle must not allow user listing or authentication."
  }
  assert {
    condition = alltrue([for action in ["AdminGetUser", "AdminListGroupsForUser"] : !anytrue([
      for statement in jsondecode(aws_iam_policy.workload_boundary.policy).Statement : try(statement.Effect == "Allow" && anytrue([for pattern in flatten([statement.Action]) : can(regex("^${replace(pattern, "*", ".*")}$", "cognito-idp:${action}"))]), false)
      ]) && !anytrue([for deny in [local.boundary_ownership_deny, local.service_role_ownership_deny] : anytrue([for pattern in deny.NotAction : can(regex("^${replace(pattern, "*", ".*")}$", "cognito-idp:${action}"))])])
    ])
    error_message = "Only the CloudFormation role reads back a stack's Cognito user, and only in a gate-owned pool."
  }
  assert {
    condition = contains(local.shared_creation_actions, "cognito-idp:CreateUserPool") && alltrue([
      for action in ["CreateUserPoolClient", "CreateUserPoolDomain", "CreateGroup", "AdminCreateUser", "DeleteUserPool", "DeleteUserPoolClient", "DeleteUserPoolDomain", "DeleteGroup", "AdminDeleteUser", "AdminAddUserToGroup", "AdminRemoveUserFromGroup", "UpdateUserPool", "UpdateUserPoolClient", "UpdateUserPoolDomain", "UpdateGroup", "SetUserPoolMfaConfig", "UntagResource"] : alltrue([
        for deny in [local.boundary_ownership_deny, local.service_role_ownership_deny] : !anytrue([for pattern in deny.NotAction : can(regex("^${replace(pattern, "*", ".*")}$", "cognito-idp:${action}"))])
      ])
    ])
    error_message = "Pool allocation may bypass ownership; child creation, deletion and untagging require an existing gate-tagged pool."
  }
  assert {
    condition = alltrue([for deny in [local.boundary_ownership_deny, local.service_role_ownership_deny] : contains(deny.NotAction, "cognito-idp:DescribeUserPoolDomain")]) && alltrue([
      for action in ["DescribeUserPool", "DescribeUserPoolClient", "GetGroup", "GetUserPoolMfaConfig", "ListTagsForResource"] : !contains(local.boundary_ownership_deny.NotAction, "cognito-idp:${action}")
    ])
    error_message = "Domain description has no resource-level authorization; other workload metadata must still require the parent pool ownership tag."
  }

}

run "cognito_creation_tagging_and_client_reads_are_fenced" {
  command = plan
  variables {
    shared_account          = true
    protected_state_buckets = ["synthetic-state"]
    protected_ssm_paths     = ["/synthetic/gate"]
    budget_alert_email      = "gate@example.invalid"
  }
  assert {
    condition = alltrue([for deny in [local.boundary_ownership_deny, local.service_role_ownership_deny] :
      contains(deny.NotAction, "cognito-idp:TagResource") && !contains(deny.NotAction, "cognito-idp:DescribeUserPoolClient")
    ])
    error_message = "Creation-time tagging needs a separate fence; client descriptions must require ownership."
  }
  assert {
    condition = alltrue([for policy in [aws_iam_policy.workload_boundary.policy, aws_iam_role_policy.cloudformation.policy] : anytrue([
      for statement in jsondecode(policy).Statement : try(
        statement.Effect == "Deny" && statement.Action == "cognito-idp:TagResource" && statement.Resource == "*" &&
        statement.Condition.StringNotLikeIfExists == {
          "aws:ResourceTag/aws:cloudformation:stack-name" = "honua-gate-*"
          "aws:RequestTag/aws:cloudformation:stack-name"  = "honua-gate-*"
      }, false)
    ])])
    error_message = "Tagging requires existing ownership or CloudFormation's reserved creation tag; missing and foreign tags must fail closed."
  }
  assert {
    condition = alltrue([for policy in [aws_iam_policy.workload_boundary.policy, aws_iam_role_policy.cloudformation.policy] : anytrue([
      for statement in jsondecode(policy).Statement : try(statement.Effect == "Deny" && statement.Action == "*" && contains(statement.Resource, aws_cognito_user_pool.gate.arn), false)
    ])])
    error_message = "Shared-account policies must protect the bootstrap pool even if it has gate tags."
  }
}
run "member_account_bootstrap_pool_is_protected" {
  command = plan
  assert {
    condition = alltrue([for policy in [aws_iam_policy.workload_boundary.policy, aws_iam_role_policy.cloudformation.policy] : anytrue([
      for statement in jsondecode(policy).Statement : try(statement.Effect == "Deny" && statement.Action == "*" && contains(statement.Resource, aws_cognito_user_pool.gate.arn), false)
    ])])
    error_message = "Member-account policies must protect the bootstrap pool independently of shared ownership controls."
  }
}

run "orphan_cleanup_defaults_to_dry_run_and_scopes_mutations" {
  command = plan
  assert {
    condition     = aws_lambda_function.reaper.environment[0].variables["ORPHAN_DRY_RUN"] == "true"
    error_message = "Orphan mutations must require an explicit Terraform opt-in."
  }
  assert {
    condition = anytrue([for statement in jsondecode(aws_iam_role_policy.reaper.policy).Statement : try(
    contains(statement.Action, "iam:DeleteRole") && statement.Resource == "arn:aws:iam::${var.member_account_id}:role/honua-gate-*", false)])
    error_message = "Role mutations must stay within the gate role name fence."
  }
  assert {
    condition = anytrue([for statement in jsondecode(aws_iam_role_policy.reaper.policy).Statement : try(
      statement.Action == "kms:ScheduleKeyDeletion" && statement.Resource == "arn:aws:kms:us-east-1:${var.member_account_id}:key/*" &&
      statement.Condition.StringEquals["aws:ResourceTag/HonuaGate"] == "true" &&
    statement.Condition.NumericEquals["kms:ScheduleKeyDeletionPendingWindowInDays"] == 7, false)])
    error_message = "Key deletion must require gate ownership and the seven-day waiting period."
  }
}
run "orphan_cleanup_explicit_opt_in" {
  command = plan
  variables { orphan_cleanup_dry_run = false }
  assert {
    condition     = aws_lambda_function.reaper.environment[0].variables["ORPHAN_DRY_RUN"] == "false"
    error_message = "Main must be able to opt in after reviewing the dry-run log."
  }
}

run "protection_trail_cleanup_is_name_fenced_and_dry_run" {
  command = plan
  assert {
    condition     = aws_lambda_function.reaper.environment[0].variables["TRAIL_CLEANUP_DRY_RUN"] == "true"
    error_message = "Retained protection-trail deletion must require an explicit Terraform opt-in."
  }
  assert {
    condition = anytrue([for statement in jsondecode(aws_iam_role_policy.reaper.policy).Statement : try(
      toset(statement.Action) == toset(["cloudtrail:GetTrail", "cloudtrail:DeleteTrail"]) &&
    statement.Resource == "arn:aws:cloudtrail:us-east-1:${var.member_account_id}:trail/honua-protection-*", false)])
    error_message = "Trail deletion must be limited to honua-protection trails in the gate account and region."
  }
  assert {
    condition = anytrue([for statement in jsondecode(aws_iam_role_policy.reaper.policy).Statement : try(
      statement.Effect == "Deny" && contains(statement.Action, "cloudtrail:DeleteTrail") &&
    contains(statement.Resource, format("arn:aws:cloudtrail:us-east-1:%s:trail/honua-audit", var.member_account_id)), false)])
    error_message = "The reaper must explicitly deny deletion of the audit trail."
  }
  assert {
    condition = anytrue([for statement in jsondecode(aws_iam_role_policy.reaper.policy).Statement : try(
    statement.Effect == "Allow" && statement.Resource == "arn:aws:s3:::honua-gate-*", false)])
    error_message = "Bucket cleanup must stay inside the honua-gate name fence."
  }
  assert {
    condition = anytrue([for statement in jsondecode(aws_iam_role_policy.reaper.policy).Statement : try(
    statement.Effect == "Deny" && contains(statement.Resource, "arn:aws:s3:::honua-audit"), false)])
    error_message = "The reaper must explicitly deny deletion of the audit bucket."
  }
}

run "protection_trail_cleanup_explicit_opt_in" {
  command = plan
  variables { protection_trail_cleanup_dry_run = false }
  assert {
    condition     = aws_lambda_function.reaper.environment[0].variables["TRAIL_CLEANUP_DRY_RUN"] == "false"
    error_message = "Main must be able to opt in to retained protection-trail deletion."
  }
}

run "reaper_cannot_delete_templates" {
  command = plan
  assert {
    condition = [for statement in jsondecode(aws_iam_role_policy.reaper.policy).Statement : statement
      if statement.Effect == "Deny" && contains(flatten([statement.Resource]), "arn:aws:s3:::honua-gate-templates-000000000002")] == [{
        Effect = "Deny"
        Action = ["s3:DeleteBucket", "s3:DeleteObject", "s3:DeleteObjectVersion"]
        Resource = [
          "arn:aws:s3:::honua-gate-templates-000000000002",
          "arn:aws:s3:::honua-gate-templates-000000000002/*"
        ]
    }]
    error_message = "The reaper may delete honua-gate-* buckets, but never the template bucket or its objects."
  }
  assert {
    condition     = length(aws_iam_role_policy.reaper.policy) <= 10240
    error_message = "The inline policies of a role together may have at most 10,240 characters."
  }
}

run "reaper_errors_raise_an_alarm_gate_roles_cannot_change" {
  command = plan
  assert {
    condition = (
      aws_cloudwatch_metric_alarm.reaper_errors.namespace == "AWS/Lambda" &&
      aws_cloudwatch_metric_alarm.reaper_errors.metric_name == "Errors" &&
      aws_cloudwatch_metric_alarm.reaper_errors.dimensions == tomap({ FunctionName = "honua-gate-reaper" }) &&
      aws_cloudwatch_metric_alarm.reaper_errors.statistic == "Sum" &&
      aws_cloudwatch_metric_alarm.reaper_errors.threshold == 1 &&
      aws_cloudwatch_metric_alarm.reaper_errors.comparison_operator == "GreaterThanOrEqualToThreshold"
    )
    error_message = "One failed reaper invocation must raise the alarm."
  }
  assert {
    condition     = !startswith(aws_cloudwatch_metric_alarm.reaper_errors.alarm_name, "honua-gate-")
    error_message = "Gate roles may change honua-gate-* alarms, so the reaper's alarm needs another name."
  }
}

run "reaper_reads_what_is_in_use_and_nothing_more" {
  command = plan
  assert {
    condition = [for statement in jsondecode(aws_iam_role_policy.reaper.policy).Statement : statement if try(statement.Sid, "") == "ReadResourcesInUse"] == [{
      Sid = "ReadResourcesInUse", Effect = "Allow", Resource = "*"
      Action = [
        "rds:DescribeDBSnapshots", "rds:DescribeDBClusterSnapshots", "rds:DescribeDBInstances", "rds:DescribeDBClusters",
        "rds:DescribeDBInstanceAutomatedBackups", "rds:DescribeDBClusterAutomatedBackups",
        "backup:ListBackupVaults", "logs:DescribeLogGroups", "s3:GetEncryptionConfiguration", "kms:ListAliases",
        "config:DescribeConfigurationRecorders", "config:DescribeDeliveryChannels"
      ]
    }]
    error_message = "The usage reads must be exactly the calls the reaper makes."
  }
  assert {
    condition = [for statement in jsondecode(aws_iam_role_policy.reaper.policy).Statement : flatten([statement.Action])
      if statement.Effect == "Allow" && contains(flatten([statement.Resource]), "arn:aws:cloudformation:us-east-1:${var.member_account_id}:stack/*")] == [
      ["cloudformation:DescribeStacks", "cloudformation:ListStackResources"]
    ]
    error_message = "The reaper may read every stack of the account but must not change one outside the gate names."
  }
}
