# The hard-kill install runs an agent as root beside its server, so whoever controls that agent can read the server's
# sign-in client secret. That install therefore has a client of its own on the gate's pool.
locals {
  # Cognito refuses an authorization-code client without a callback. No host can have a name under .invalid.
  hard_kill_idle_callback = "https://hard-kill.invalid/admin/auth/callback"
  gate_role_arns = [
    "arn:aws:iam::${var.member_account_id}:role/honua-gate-*",
    "arn:aws:iam::${var.member_account_id}:role/HonuaGate*"
  ]
}

resource "aws_cognito_user_pool_client" "hard_kill" {
  name                                 = "honua-gate-hard-kill"
  user_pool_id                         = aws_cognito_user_pool.gate.id
  generate_secret                      = true
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["openid", "profile", "email"]
  explicit_auth_flows                  = ["ALLOW_REFRESH_TOKEN_AUTH"]
  supported_identity_providers         = ["COGNITO"]
  callback_urls                        = [local.hard_kill_idle_callback]
  # The agent can read a refresh token in the server's memory, so its life ends with that of the longest gate install.
  refresh_token_validity = 6
  token_validity_units { refresh_token = "hours" }
  prevent_user_existence_errors = "ENABLED"
  enable_token_revocation       = true
  # honua-gate-reaper-callbacks owns the live list.
  lifecycle { ignore_changes = [callback_urls] }
}

resource "aws_secretsmanager_secret" "idp_hard_kill" {
  name                    = "honua-gate/idp/hard-kill"
  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret_version" "idp_hard_kill" {
  secret_id     = aws_secretsmanager_secret.idp_hard_kill.id
  secret_string = aws_cognito_user_pool_client.hard_kill.client_secret
}

resource "aws_secretsmanager_secret_policy" "idp_hard_kill" {
  secret_arn          = aws_secretsmanager_secret.idp_hard_kill.arn
  block_public_policy = true
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid = "NoGateRoleOfAnotherInstall", Effect = "Deny", Principal = "*", Action = "secretsmanager:*", Resource = "*"
        Condition = {
          ArnLike = { "aws:PrincipalArn" = local.gate_role_arns }
          # A role without the tag is refused too: a missing key makes this operator true.
          StringNotEquals = { "aws:PrincipalTag/honua:gate-variant" = local.hard_kill_install_label }
        }
      },
      {
        Sid = "OnlyTheExecutionRole", Effect = "Deny", Principal = "*", Action = "secretsmanager:*", Resource = "*"
        Condition = {
          ArnLike    = { "aws:PrincipalArn" = local.gate_role_arns }
          ArnNotLike = { "aws:PrincipalArn" = local.idp_execution_role_pattern }
        }
      },
      {
        Sid       = "GateRolesOnlyRead", Effect = "Deny", Principal = "*", NotAction = "secretsmanager:GetSecretValue", Resource = "*"
        Condition = { ArnLike = { "aws:PrincipalArn" = local.gate_role_arns } }
      }
    ]
  })
}

output "hard_kill_oidc_client_id" {
  value     = aws_cognito_user_pool_client.hard_kill.id
  sensitive = true
}
output "hard_kill_oidc_client_secret_arn" {
  value     = aws_secretsmanager_secret.idp_hard_kill.arn
  sensitive = true
}
