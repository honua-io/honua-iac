# Rights for the one gate install whose server is killed without warning. AWS FIS reaches the server process through an
# SSM agent container in the same task, which registers itself with the task role and then acts as HonuaGateFaultAgent.
locals {
  fault_agent_role_arn    = "arn:aws:iam::${var.member_account_id}:role/HonuaGateFaultAgent"
  managed_nodes           = "arn:aws:ssm:us-east-1:${var.member_account_id}:managed-instance/*"
  existing_resources      = "arn:aws:*:*:*:*/*"
  kill_document_arn       = "arn:aws:ssm:us-east-1::document/AWSFIS-Run-Kill-Process"
  hard_kill_install_label = "hard-kill"

  # The installer creates Batch resources only for its optional feature "batch", which this install refuses. A right
  # that is missing after all fails the creation of the stack.
  hard_kill_left_out_actions = [
    "batch:*", "batch:ListJobs", "batch:DescribeJobs", "batch:CancelJob", "batch:TerminateJob",
    "batch:CreateComputeEnvironment", "batch:CreateJobQueue", "batch:RegisterJobDefinition"
  ]
  hard_kill_left_out_services = ["batch.amazonaws.com"]

  # This install reads its own sign-in client secret, and the ownership deny then covers the shared one.
  hard_kill_boundary_source = jsondecode(replace(
    aws_iam_policy.workload_boundary.policy, aws_secretsmanager_secret.idp_client.arn, aws_secretsmanager_secret.idp_hard_kill.arn
  ))
  hard_kill_boundary_inherited = [
    for statement in local.hard_kill_boundary_source.Statement : merge(
      statement,
      { for key, value in statement : key => [for action in value : action if !contains(local.hard_kill_left_out_actions, action)]
      if contains(["Action", "NotAction"], key) && can(value[0]) },
      { for key, value in statement : key => { StringEquals = { "iam:PassedToService" = [
        for service in value.StringEquals["iam:PassedToService"] : service if !contains(local.hard_kill_left_out_services, service)
      ] } } if key == "Condition" && can(value.StringEquals["iam:PassedToService"][0]) }
    )
    # A statement about left-out actions only would be left without an action, which IAM refuses.
    if length(setsubtract(flatten([try(statement.Action, "NotAction")]), local.hard_kill_left_out_actions)) > 0
  ]
  # No statement names here: the quota has no room for them.
  hard_kill_boundary_added = [
    {
      Effect    = "Allow"
      Action    = "iam:PassRole"
      Resource  = local.fault_agent_role_arn
      Condition = { StringEquals = { "iam:PassedToService" = "ssm.amazonaws.com" } }
    },
    {
      # CreateActivation has no resource, so AWS checks it against "*", which this pattern does not match. Everything
      # else that can take a tag is a type/name ARN: this task must not tag it.
      Effect      = "Allow"
      Action      = ["ssm:CreateActivation", "ssm:AddTagsToResource"]
      NotResource = local.existing_resources
      Condition = {
        StringEquals = { "aws:RequestTag/HonuaGate" = "true" }
        StringLike   = { "aws:RequestTag/honua:stack-name" = "honua-gate-*" }
      }
    }
  ]

  # Lets CloudFormation create roles under the second boundary. The tag stops mistakes, not intent: whoever may
  # create gate stacks can also set it.
  create_hard_kill_role = {
    Sid      = "CreateHardKillInstallRole"
    Effect   = "Allow"
    Action   = "iam:CreateRole"
    Resource = local.workload_roles
    Condition = {
      ArnEquals = { "iam:PermissionsBoundary" = aws_iam_policy.hard_kill_boundary.arn }
      StringEquals = {
        "aws:RequestTag/HonuaGate"          = "true"
        "aws:RequestTag/honua:gate-variant" = local.hard_kill_install_label
      }
      StringLike = { "aws:RequestTag/honua:stack-name" = "honua-gate-*" }
    }
  }

  # What a gate experiment role needs to kill a process in a gate task, and nothing else on a managed node.
  fis_kill_statements = [
    {
      Sid      = "SendOnlyTheKillDocument"
      Effect   = "Allow"
      Action   = "ssm:SendCommand"
      Resource = local.kill_document_arn
    },
    {
      Sid      = "SendToGateTasks"
      Effect   = "Allow"
      Action   = "ssm:SendCommand"
      Resource = local.managed_nodes
      Condition = {
        StringEquals = local.fis_target_conditions.StringEquals
        StringLike = merge(local.fis_target_conditions.StringLike, {
          "aws:ResourceTag/ECS_TASK_ARN" = "arn:aws:ecs:us-east-1:${var.member_account_id}:task/honua-gate-*-Cluster-*/*"
        })
      }
    },
    {
      # Neither action has a resource or a tag condition.
      Sid      = "FollowKillCommand"
      Effect   = "Allow"
      Action   = ["ssm:ListCommands", "ssm:CancelCommand"]
      Resource = "*"
    }
  ]
}

resource "aws_iam_policy" "hard_kill_boundary" {
  name = "HonuaGateFaultWorkloadBoundary"
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = concat(local.hard_kill_boundary_inherited, local.hard_kill_boundary_added)
  })
}

# A policy of its own, because the other policies of the CloudFormation role are at their quotas or are kept to one subject.
resource "aws_iam_policy" "cloudformation_fault_roles" {
  name = "HonuaGateCloudFormationFaultRoles"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      local.create_hard_kill_role,
      {
        # The pass-role grant for stack roles matches the names of experiment roles too.
        Sid       = "FisRolesOnlyForFis"
        Effect    = "Deny"
        Action    = "iam:PassRole"
        Resource  = local.fis_roles
        Condition = { StringNotEquals = { "iam:PassedToService" = "fis.amazonaws.com" } }
      }
    ]
  })
}
resource "aws_iam_role_policy_attachment" "cloudformation_fault_roles" {
  role       = aws_iam_role.cloudformation.name
  policy_arn = aws_iam_policy.cloudformation_fault_roles.arn
}

resource "aws_iam_role" "fault_agent" {
  name = "HonuaGateFaultAgent"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ssm.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.member_account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ssm:us-east-1:${var.member_account_id}:*" }
      }
    }]
  })
}

# AWS's own policy for managed nodes (AmazonSSMManagedInstanceCore) also reads parameters and opens sessions.
resource "aws_iam_role_policy" "fault_agent" {
  name = "receive-kill-command"
  role = aws_iam_role.fault_agent.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReportAsManagedNode"
        Effect   = "Allow"
        Action   = "ssm:UpdateInstanceInformation"
        Resource = local.managed_nodes
      },
      {
        # The message channel of the agent. These actions have no resource.
        Sid    = "ReceiveCommands"
        Effect = "Allow"
        Action = [
          "ec2messages:AcknowledgeMessage",
          "ec2messages:DeleteMessage",
          "ec2messages:FailMessage",
          "ec2messages:GetEndpoint",
          "ec2messages:GetMessages",
          "ec2messages:SendReply"
        ]
        Resource = "*"
      },
      {
        # The agent deletes its activation when it stops. AWS offers no way to limit this to one activation.
        Sid      = "DeleteActivation"
        Effect   = "Allow"
        Action   = "ssm:DeleteActivation"
        Resource = "*"
      },
      {
        Sid       = "DeregisterGateNode"
        Effect    = "Allow"
        Action    = "ssm:DeregisterManagedInstance"
        Resource  = local.managed_nodes
        Condition = { StringEquals = { "ssm:resourceTag/HonuaGate" = "true" } }
      }
    ]
  })
}

# Terraform removes any other policy that somebody gives the agent role.
resource "aws_iam_role_policies_exclusive" "fault_agent" {
  role_name    = aws_iam_role.fault_agent.name
  policy_names = [aws_iam_role_policy.fault_agent.name]
}
resource "aws_iam_role_policy_attachments_exclusive" "fault_agent" {
  role_name   = aws_iam_role.fault_agent.name
  policy_arns = []
}

output "hard_kill_boundary_arn" {
  value       = aws_iam_policy.hard_kill_boundary.arn
  sensitive   = true
  description = "Required PermissionsBoundary of the gate install that carries the fault agent."
}

output "fault_agent_role_name" {
  value       = aws_iam_role.fault_agent.name
  description = "Role that the fault agent of a gate task acts as; only the hard-kill install may pass it."
}
