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

override_resource {
  override_during = plan
  target          = aws_secretsmanager_secret.idp_hard_kill
  values          = { arn = "arn:aws:secretsmanager:us-east-1:000000000002:secret:honua-gate/idp/hard-kill-ghijkl" }
}
override_resource {
  override_during = plan
  target          = aws_secretsmanager_secret.idp_admin
  values          = { arn = "arn:aws:secretsmanager:us-east-1:000000000002:secret:honua-gate/idp/admin-mnopqr" }
}
override_resource {
  override_during = plan
  target          = aws_cognito_user_pool_client.gate
  values          = { id = "shared-client", client_secret = "shared-client-secret" }
}
override_resource {
  override_during = plan
  target          = aws_cognito_user_pool_client.hard_kill
  values          = { id = "hard-kill-client", client_secret = "hard-kill-client-secret" }
}

run "second_boundary_is_the_shared_one_without_batch_and_with_the_agent_rights" {
  command = plan
  assert {
    # The expected policy is the text of the shared one with the Batch entries cut out and the client secret swapped, so any other difference shows.
    condition = jsonencode(jsondecode(aws_iam_policy.hard_kill_boundary.policy).Statement) == jsonencode(concat(
      jsondecode(replace(replace(replace(replace(replace(replace(jsonencode(jsondecode(aws_iam_policy.workload_boundary.policy)),
        "secret:honua-gate/idp/client-secret-abcdef", "secret:honua-gate/idp/hard-kill-ghijkl"),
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
    error_message = "The second boundary may differ from the shared one only by the Batch entries, the client secret and the two agent statements."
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
          "arn:aws:ssm:us-east-1:000000000002:parameter/honua/honua-dogfood/watchdog/state" = false
          "arn:aws:ssm:us-east-1:000000000002:parameter/name"                               = false
          "arn:aws:ssm:us-east-1:000000000002:document/name"                                = false
          "arn:aws:ssm:us-east-1:000000000002:managed-instance/mi-0123456789abcdef0"        = false
          "arn:aws:ssm:us-east-1:000000000002:maintenancewindow/mw-0"                       = false
          "arn:aws:ssm:us-east-1:000000000002:patchbaseline/pb-0"                           = false
          "arn:aws:ssm:us-east-1:000000000002:association/a"                                = false
          "arn:aws:ssm:us-east-1:000000000002:automation-execution/a"                       = false
          "arn:aws:ssm:us-east-1:000000000002:opsitem/oi-0"                                 = false
          "arn:aws:ssm:us-east-1:000000000002:opsmetadata/a"                                = false
          "arn:aws:ec2:us-east-1:000000000002:instance/i-0"                                 = false
          "arn:aws:ecs:us-east-1:000000000002:task/honua-gate-42-Cluster-a/b"               = false
          "*"                                                                               = true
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

run "each_boundary_opens_only_its_own_client_secret" {
  command = plan
  assert {
    condition = (
      jsonencode(local.hard_kill_boundary_source) == replace(jsonencode(jsondecode(aws_iam_policy.workload_boundary.policy)),
      "secret:honua-gate/idp/client-secret-abcdef", "secret:honua-gate/idp/hard-kill-ghijkl")
      && !strcontains(aws_iam_policy.hard_kill_boundary.policy, "idp/client-secret")
      && !strcontains(aws_iam_policy.workload_boundary.policy, "idp/hard-kill")
    )
    error_message = "The hard-kill install must not reach the shared client secret, and no other install its secret."
  }
  assert {
    condition = alltrue([for name in ["client-secret-abcdef", "hard-kill-ghijkl"] : anytrue([
      for statement in jsondecode(name == "hard-kill-ghijkl" ? aws_iam_policy.hard_kill_boundary.policy : aws_iam_policy.workload_boundary.policy).Statement :
      try(statement.Effect == "Deny" && contains(statement.NotResource, "arn:aws:secretsmanager:us-east-1:000000000002:secret:honua-gate/idp/${name}"), false)
    ])])
    error_message = "The ownership deny of each boundary must except exactly the secret of its own client."
  }
  assert {
    condition     = jsondecode(aws_iam_policy.hard_kill_boundary.policy).Statement[0] == local.protected_controls && contains(local.protected_controls.Resource, "arn:aws:secretsmanager:us-east-1:000000000002:secret:honua-gate/idp/admin-mnopqr")
    error_message = "The hard-kill install must be denied the test operator's secret, like every other install."
  }
  assert {
    condition     = length(jsonencode(jsondecode(aws_iam_policy.hard_kill_boundary.policy))) <= 6144
    error_message = "The second boundary uses ${nonsensitive(length(jsonencode(jsondecode(aws_iam_policy.hard_kill_boundary.policy))))} of 6144 characters."
  }
}

run "the_secrets_refuse_the_other_installs_themselves" {
  command = plan
  assert {
    condition = jsondecode(aws_secretsmanager_secret_policy.idp_hard_kill.policy).Statement == [
      {
        Sid = "NoGateRoleOfAnotherInstall", Effect = "Deny", Principal = "*", Action = "secretsmanager:*", Resource = "*"
        Condition = {
          ArnLike         = { "aws:PrincipalArn" = ["arn:aws:iam::000000000002:role/honua-gate-*", "arn:aws:iam::000000000002:role/HonuaGate*"] }
          StringNotEquals = { "aws:PrincipalTag/honua:gate-variant" = "hard-kill" }
        }
      },
      {
        Sid = "OnlyTheExecutionRole", Effect = "Deny", Principal = "*", Action = "secretsmanager:*", Resource = "*"
        Condition = {
          ArnLike    = { "aws:PrincipalArn" = ["arn:aws:iam::000000000002:role/honua-gate-*", "arn:aws:iam::000000000002:role/HonuaGate*"] }
          ArnNotLike = { "aws:PrincipalArn" = "arn:aws:iam::000000000002:role/honua-gate-*-ExecutionRole-*" }
        }
      },
      {
        Sid       = "GateRolesOnlyRead", Effect = "Deny", Principal = "*", NotAction = "secretsmanager:GetSecretValue", Resource = "*"
        Condition = { ArnLike = { "aws:PrincipalArn" = ["arn:aws:iam::000000000002:role/honua-gate-*", "arn:aws:iam::000000000002:role/HonuaGate*"] } }
      }
    ] && aws_secretsmanager_secret_policy.idp_hard_kill.block_public_policy
    error_message = "Of all gate roles, only the execution role of a hard-kill install may read this secret, and none may do more."
  }
  assert {
    condition = anytrue([for statement in jsondecode(aws_secretsmanager_secret_policy.idp_client.policy).Statement : try(
      statement.Effect == "Deny" && statement.Principal == "*" && statement.Action == "secretsmanager:*"
      && statement.Condition == { StringEquals = { "aws:PrincipalTag/honua:gate-variant" = "hard-kill" } }, false
    )])
    error_message = "The shared client secret must refuse the hard-kill install."
  }
}

run "the_client_of_the_hard_kill_install_does_nothing_without_a_user" {
  command = plan
  assert {
    condition = (
      aws_cognito_user_pool_client.hard_kill.generate_secret && aws_cognito_user_pool_client.hard_kill.enable_token_revocation
      && toset(aws_cognito_user_pool_client.hard_kill.allowed_oauth_flows) == toset(["code"])
      && toset(aws_cognito_user_pool_client.hard_kill.allowed_oauth_scopes) == toset(["openid", "profile", "email"])
      && toset(aws_cognito_user_pool_client.hard_kill.explicit_auth_flows) == toset(["ALLOW_REFRESH_TOKEN_AUTH"])
      && toset(aws_cognito_user_pool_client.hard_kill.callback_urls) == toset(["https://hard-kill.invalid/admin/auth/callback"])
    )
    error_message = "The client may only exchange the code of a user who signed in on the provider's page."
  }
  assert {
    condition = (
      aws_cognito_user_pool_client.hard_kill.refresh_token_validity == 6
      && aws_cognito_user_pool_client.hard_kill.token_validity_units[0].refresh_token == "hours"
    )
    error_message = "A refresh token of this client must not outlive the longest life of a gate install."
  }
  assert {
    condition = (
      aws_secretsmanager_secret_version.idp_hard_kill.secret_string == "hard-kill-client-secret"
      && aws_secretsmanager_secret_version.idp_client.secret_string == "shared-client-secret"
    )
    error_message = "Each secret must hold the client secret of its own client."
  }
  assert {
    condition     = can(regex("resource \"aws_cognito_user_pool_client\" \"hard_kill\" \\{[^}]*\\}?[^}]*\n  lifecycle \\{ ignore_changes = \\[callback_urls\\] \\}\n", file("${path.module}/hard-kill-sign-in.tf")))
    error_message = "An apply during a run must leave the callback of the live install in place."
  }
  assert {
    condition     = aws_lambda_function.idp_callbacks.environment[0].variables.HARD_KILL_IDLE_CALLBACK == "https://hard-kill.invalid/admin/auth/callback"
    error_message = "The callback function must keep the idle callback: Cognito refuses a client without one."
  }
  assert {
    condition = (
      aws_lambda_function.idp_callbacks.environment[0].variables.HARD_KILL_CLIENT_ID == "hard-kill-client"
      && aws_lambda_function.idp_callbacks.environment[0].variables.CLIENT_ID == "shared-client"
      && output.hard_kill_oidc_client_id == "hard-kill-client"
    )
    error_message = "The callback function must know both clients apart."
  }
}
