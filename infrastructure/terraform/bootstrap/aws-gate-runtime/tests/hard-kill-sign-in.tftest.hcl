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
  values          = { id = "shared-client" }
}
override_resource {
  override_during = plan
  target          = aws_cognito_user_pool_client.hard_kill
  values          = { id = "hard-kill-client" }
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
