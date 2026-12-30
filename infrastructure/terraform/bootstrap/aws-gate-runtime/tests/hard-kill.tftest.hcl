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
  member_account_id       = "000000000002"
  lane_principal_arns     = ["arn:aws:iam::000000000001:role/GateOperator"]
  shared_account          = true
  protected_state_buckets = [for index in range(2) : format("synthetic-state-%047d", index)]
  protected_ssm_paths     = [for index in range(18) : format("/synthetic/gate/runtime/protected-parameter-%02d", index)]
  budget_alert_email      = "gate@example.invalid"
}
override_resource {
  override_during = plan
  target          = aws_iam_policy.workload_boundary
  values          = { arn = "arn:aws:iam::000000000002:policy/HonuaGateWorkloadBoundary" }
}
override_resource {
  override_during = plan
  target          = aws_iam_policy.hard_kill_boundary
  values          = { arn = "arn:aws:iam::000000000002:policy/HonuaGateFaultWorkloadBoundary" }
}

override_resource {
  override_during = plan
  target          = aws_iam_policy.fis_boundary
  values          = { arn = "arn:aws:iam::000000000002:policy/HonuaGateFisBoundary" }
}

run "second_boundary_is_the_shared_one_without_batch_and_with_the_agent_rights" {
  command = plan
  assert {
    # The expected policy is the text of the shared one with the Batch entries cut out, so any other difference shows.
    condition = jsonencode(jsondecode(aws_iam_policy.hard_kill_boundary.policy).Statement) == jsonencode(concat(
      jsondecode(replace(replace(replace(replace(replace(jsonencode(jsondecode(aws_iam_policy.workload_boundary.policy)),
        "\"batch:*\",", ""),
        "\"batch:ListJobs\",\"batch:DescribeJobs\",\"batch:CancelJob\",\"batch:TerminateJob\",", ""),
        "\"batch:CreateComputeEnvironment\",\"batch:CreateJobQueue\",\"batch:RegisterJobDefinition\",", ""),
        "\"batch.amazonaws.com\",", ""),
        "{\"Action\":[\"batch:CancelJob\",\"batch:TerminateJob\"],\"Condition\":{\"StringNotLike\":{\"aws:ResourceTag/honua:stack\":\"honua-gate-*\"}},\"Effect\":\"Deny\",\"Resource\":\"*\"},", ""
      )).Statement,
      [
        {
          Effect    = "Allow", Action = "iam:PassRole"
          Resource  = "arn:aws:iam::000000000002:role/HonuaGateFaultAgent"
          Condition = { StringEquals = { "iam:PassedToService" = "ssm.amazonaws.com" } }
        },
        {
          Effect = "Allow", Action = ["ssm:CreateActivation", "ssm:AddTagsToResource"], NotResource = "arn:aws:*:*:*:*/*"
          Condition = {
            StringEquals = { "aws:RequestTag/HonuaGate" = "true" }
            StringLike   = { "aws:RequestTag/honua:stack-name" = "honua-gate-*" }
          }
        }
      ]
    ))
    error_message = "The second boundary may differ from the shared one only by the Batch entries and the two agent statements."
  }
  assert {
    condition     = !strcontains(aws_iam_policy.hard_kill_boundary.policy, "batch") && strcontains(aws_iam_policy.workload_boundary.policy, "batch:*")
    error_message = "The second boundary must hold no Batch right, and the shared one must keep its own."
  }
  assert {
    condition     = length(jsonencode(jsondecode(aws_iam_policy.hard_kill_boundary.policy))) <= 6144
    error_message = "The second boundary uses ${nonsensitive(length(jsonencode(jsondecode(aws_iam_policy.hard_kill_boundary.policy))))} of 6144 characters."
  }
  assert {
    condition     = alltrue([for right in ["CreateActivation", "AddTagsToResource", "HonuaGateFaultAgent"] : !strcontains(aws_iam_policy.workload_boundary.policy, right)])
    error_message = "Other gate installs must not gain the rights of the fault agent."
  }
  assert {
    # Every allow that covers the tag call must leave out each kind of thing that can take a tag, and leave in "*", which
    # stands for a call without a resource.
    condition = alltrue(flatten([
      for statement in jsondecode(aws_iam_policy.hard_kill_boundary.policy).Statement : [
        for resource, reachable in {
          "arn:aws:ssm:us-east-1:000000000002:parameter/honua/honua-dogfood/watchdog/state"      = false
          "arn:aws:ssm:us-east-1:000000000002:parameter/name"                                    = false
          "arn:aws:ssm:us-east-1:000000000002:document/name"                                     = false
          "arn:aws:ssm:us-east-1:000000000002:managed-instance/mi-0123456789abcdef0"             = false
          "arn:aws:ssm:us-east-1:000000000002:maintenancewindow/mw-0"                            = false
          "arn:aws:ssm:us-east-1:000000000002:patchbaseline/pb-0"                                = false
          "arn:aws:ssm:us-east-1:000000000002:association/a"                                     = false
          "arn:aws:ssm:us-east-1:000000000002:automation-execution/a"                            = false
          "arn:aws:ssm:us-east-1:000000000002:opsitem/oi-0"                                      = false
          "arn:aws:ssm:us-east-1:000000000002:opsmetadata/a"                                     = false
          "arn:aws:ec2:us-east-1:000000000002:instance/i-0"                                      = false
          "arn:aws:ecs:us-east-1:000000000002:task/honua-gate-42-Cluster-a/b"                    = false
          "*"                                                                                    = true
        } : (can(statement.NotResource) ?
          !anytrue([for pattern in flatten([statement.NotResource]) : can(regex("^${replace(pattern, "*", ".*")}$", resource))]) :
          anytrue([for pattern in flatten([statement.Resource]) : can(regex("^${replace(pattern, "*", ".*")}$", resource))])
        ) == reachable
      ]
      if statement.Effect == "Allow" && anytrue([for action in flatten([try(statement.Action, "*")]) : contains(["ssm:AddTagsToResource", "ssm:Add*", "*"], action)])
    ]))
    error_message = "The hard-kill install may tag only the activation it creates, never something that exists."
  }
}

run "only_the_tagged_install_gets_the_second_boundary" {
  command = plan
  assert {
    condition = [
      for statement in flatten([
        for policy in [
          aws_iam_role_policy.cloudformation.policy, aws_iam_policy.cloudformation_workload_policies.policy, aws_iam_policy.cloudformation_chaos.policy,
          aws_iam_policy.cloudformation_restores.policy, aws_iam_policy.cloudformation_fences.policy, aws_iam_policy.cloudformation_fault_roles.policy, aws_iam_role_policy.lane.policy
        ] : [for statement in jsondecode(policy).Statement : jsonencode(statement)]
      ]) : jsondecode(statement) if strcontains(statement, "HonuaGateFaultWorkloadBoundary")
      ] == [{
        Sid = "CreateHardKillInstallRole", Effect = "Allow", Action = "iam:CreateRole", Resource = "arn:aws:iam::000000000002:role/honua-gate-*"
        Condition = {
          ArnEquals    = { "iam:PermissionsBoundary" = "arn:aws:iam::000000000002:policy/HonuaGateFaultWorkloadBoundary" }
          StringEquals = { "aws:RequestTag/HonuaGate" = "true", "aws:RequestTag/honua:gate-variant" = "hard-kill" }
          StringLike   = { "aws:RequestTag/honua:stack-name" = "honua-gate-*" }
        }
    }]
    error_message = "A role may get the second boundary only with a gate name, the gate tags and the tag of the hard-kill install."
  }
  assert {
    condition = alltrue([
      for statement in jsondecode(aws_iam_role_policy.cloudformation.policy).Statement :
      try(statement.Condition.ArnEquals["iam:PermissionsBoundary"], "") == "arn:aws:iam::000000000002:policy/HonuaGateWorkloadBoundary"
      if statement.Effect == "Allow" && anytrue([for action in flatten([try(statement.Action, [])]) : contains(["iam:CreateRole", "iam:PutRolePermissionsBoundary"], action)])
    ])
    error_message = "An install without the tag must keep the shared boundary."
  }
  assert {
    condition = alltrue(flatten([
      for policy in [
        aws_iam_policy.cloudformation_workload_policies.policy, aws_iam_policy.cloudformation_chaos.policy,
        aws_iam_policy.cloudformation_restores.policy, aws_iam_policy.cloudformation_fences.policy, aws_iam_policy.cloudformation_fault_roles.policy
        ] : [
        for statement in jsondecode(policy).Statement :
        contains(["arn:aws:iam::000000000002:policy/HonuaGateFaultWorkloadBoundary", "arn:aws:iam::000000000002:policy/HonuaGateFisBoundary"], try(statement.Condition.ArnEquals["iam:PermissionsBoundary"], ""))
        if statement.Effect == "Allow" && anytrue([for action in flatten([try(statement.Action, "*")]) : can(regex("^${replace(action, "*", ".*")}$", "iam:CreateRole"))])
      ]
    ]))
    error_message = "No attached policy may let CloudFormation create a role without one of the two special boundaries."
  }
  assert {
    condition = anytrue([for statement in jsondecode(aws_iam_policy.cloudformation_fault_roles.policy).Statement : statement == {
      Sid       = "FisRolesOnlyForFis", Effect = "Deny", Action = "iam:PassRole", Resource = "arn:aws:iam::000000000002:role/honua-gate-*-fis-role"
      Condition = { StringNotEquals = { "iam:PassedToService" = "fis.amazonaws.com" } }
    }])
    error_message = "An experiment role must not be passed to a task or a function."
  }
  assert {
    condition = (length(jsonencode(jsondecode(aws_iam_policy.cloudformation_fault_roles.policy))) <= 6144 &&
      aws_iam_role_policy_attachment.cloudformation_fault_roles.role == aws_iam_role.cloudformation.name &&
    length(jsonencode(jsondecode(aws_iam_role_policy.cloudformation.policy))) <= 10240)
    error_message = "The policy must be attached to the CloudFormation role, and both policies must fit their quotas."
  }
}

run "fault_agent_only_receives_commands_and_cleans_up" {
  command = plan
  assert {
    condition = toset(flatten([for statement in jsondecode(aws_iam_role_policy.fault_agent.policy).Statement : statement.Action])) == toset([
      "ssm:UpdateInstanceInformation", "ssm:DeleteActivation", "ssm:DeregisterManagedInstance",
      "ec2messages:AcknowledgeMessage", "ec2messages:DeleteMessage", "ec2messages:FailMessage",
      "ec2messages:GetEndpoint", "ec2messages:GetMessages", "ec2messages:SendReply"
    ])
    error_message = "The agent role must not open sessions or read parameters, secrets or objects."
  }
  assert {
    condition = (
      aws_iam_role_policies_exclusive.fault_agent.policy_names == toset(["receive-kill-command"])
      && length(aws_iam_role_policy_attachments_exclusive.fault_agent.policy_arns) == 0
    )
    error_message = "The agent role must have no other policy."
  }
  assert {
    condition = alltrue([
      for statement in jsondecode(aws_iam_role_policy.fault_agent.policy).Statement :
      statement.Resource == "arn:aws:ssm:us-east-1:000000000002:managed-instance/*" && try(statement.Condition.StringEquals["ssm:resourceTag/HonuaGate"], "") == "true"
      if statement.Action == "ssm:DeregisterManagedInstance"
    ])
    error_message = "The agent may deregister gate nodes only."
  }
  assert {
    condition = jsondecode(aws_iam_role.fault_agent.assume_role_policy).Statement == [{
      Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ssm.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = "000000000002" }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ssm:us-east-1:000000000002:*" }
      }
    }]
    error_message = "Only Systems Manager in this account may use the agent role."
  }
}

run "kill_command_reaches_gate_tasks_only" {
  command = plan
  assert {
    condition = [
      for statement in jsondecode(aws_iam_policy.fis_boundary.policy).Statement : statement
      if anytrue([for action in flatten([try(statement.Action, [])]) : startswith(action, "ssm:")])
      ] == [
      { Sid = "SendOnlyTheKillDocument", Effect = "Allow", Action = "ssm:SendCommand", Resource = "arn:aws:ssm:us-east-1::document/AWSFIS-Run-Kill-Process" },
      {
        Sid = "SendToGateTasks", Effect = "Allow", Action = "ssm:SendCommand", Resource = "arn:aws:ssm:us-east-1:000000000002:managed-instance/*"
        Condition = {
          StringEquals = { "aws:ResourceTag/HonuaGate" = "true", "aws:ResourceTag/honua:chaos-target" = "true" }
          StringLike = {
            "aws:ResourceTag/honua:stack-name" = "honua-gate-*"
            "aws:ResourceTag/ECS_TASK_ARN"     = "arn:aws:ecs:us-east-1:000000000002:task/honua-gate-*-Cluster-*/*"
          }
        }
      },
      { Sid = "FollowKillCommand", Effect = "Allow", Action = ["ssm:ListCommands", "ssm:CancelCommand"], Resource = "*" }
    ]
    error_message = "An experiment role may send only the kill document, and only to nodes that carry every gate tag and run in a gate cluster."
  }
  assert {
    condition = [
      for stack in ["honua-gate-42", "honua-dogfood", "honua-r11", "honua-gate", ""] : alltrue([
        for pattern, value in {
          "honua-gate-*"                                                     = stack
          "arn:aws:ecs:us-east-1:000000000002:task/honua-gate-*-Cluster-*/*" = "arn:aws:ecs:us-east-1:000000000002:task/${stack}-Cluster-a/b"
        } : contains(values(local.fis_kill_statements[1].Condition.StringLike), pattern) && can(regex("^${replace(pattern, "*", ".*")}$", value))
      ])
    ] == [true, false, false, false, false]
    error_message = "The patterns must match a gate install and no standing or untagged one."
  }
  assert {
    condition = (length(jsonencode(jsondecode(aws_iam_policy.fis_boundary.policy))) <= 6144 &&
    contains(local.fis_action_arns, "arn:aws:fis:us-east-1:000000000002:action/aws:ecs:task-kill-process"))
    error_message = "The experiment boundary must fit its quota and templates may contain the kill action."
  }
}

run "the_case_and_the_leftover_list_can_see_registrations" {
  command = plan
  assert {
    condition = alltrue([
      for policy in [aws_iam_role_policy.runs_itself.policy, aws_iam_role_policy.leftover_list.policy] : [
        for action in flatten([for statement in jsondecode(policy).Statement : try(statement.Action, []) if statement.Effect == "Allow"]) :
        action if contains(["ssm:DescribeInstanceInformation", "ssm:DescribeActivations", "ssm:CreateActivation", "ssm:SendCommand"], action)
      ] == ["ssm:DescribeInstanceInformation", "ssm:DescribeActivations"]
    ])
    error_message = "Both roles must see registrations and activations, and may create or use neither."
  }
}
