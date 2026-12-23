# Synthetic fixtures only; no live AWS calls. The lane role finishes a teardown (retained trail and bucket) and runs the
# upgrade and restore drill; nothing outside those names is reachable.
mock_provider "aws" {
  override_during = plan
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
  protected_state_buckets = ["synthetic-state"]
  protected_ssm_paths     = ["/synthetic/gate"]
  budget_alert_email      = "gate@example.invalid"
}

run "lane_recovery_calls_reach_only_gate_names" {
  command = plan
  assert {
    # A call passes when the lane's own policy and its boundary both allow its action on its resource.
    condition = alltrue([for call in [
      { action = "cloudtrail:DeleteTrail", arn = "arn:aws:cloudtrail:us-east-1:000000000002:trail/honua-protection-0a1b2c3d", allowed = true },
      { action = "cloudtrail:DeleteTrail", arn = "arn:aws:cloudtrail:us-east-1:000000000002:trail/honua-audit", allowed = false },
      { action = "cloudtrail:DeleteTrail", arn = "arn:aws:cloudtrail:us-east-1:000000000003:trail/honua-protection-0a1b2c3d", allowed = false },
      { action = "cloudtrail:StopLogging", arn = "arn:aws:cloudtrail:us-east-1:000000000002:trail/honua-protection-0a1b2c3d", allowed = false },
      { action = "s3:ListBucketVersions", arn = "arn:aws:s3:::honua-gate-udr-1-protectiontrailbucket-abc", allowed = true },
      { action = "s3:DeleteBucket", arn = "arn:aws:s3:::honua-gate-udr-1-protectiontrailbucket-abc", allowed = true },
      { action = "s3:DeleteObject", arn = "arn:aws:s3:::honua-gate-udr-1-protectiontrailbucket-abc/AWSLogs/x", allowed = true },
      { action = "s3:DeleteObjectVersion", arn = "arn:aws:s3:::honua-gate-udr-1-protectiontrailbucket-abc/AWSLogs/x", allowed = true },
      { action = "s3:GetObject", arn = "arn:aws:s3:::honua-gate-udr-1-protectiontrailbucket-abc/AWSLogs/x", allowed = false },
      { action = "s3:PutBucketPolicy", arn = "arn:aws:s3:::honua-gate-udr-1-protectiontrailbucket-abc", allowed = false },
      { action = "s3:DeleteBucket", arn = "arn:aws:s3:::honua-gate-templates-000000000002", allowed = false },
      { action = "s3:DeleteObject", arn = "arn:aws:s3:::honua-gate-templates-000000000002/templates/x", allowed = false },
      { action = "s3:DeleteBucket", arn = "arn:aws:s3:::honua-gate-udr-1-filesbucket-abc", allowed = false },
      { action = "s3:DeleteBucket", arn = "arn:aws:s3:::customer-protectiontrailbucket-abc", allowed = false },
      { action = "cloudformation:CreateChangeSet", arn = "arn:aws:cloudformation:us-east-1:000000000002:stack/honua-gate-udr-1/id", allowed = true },
      { action = "cloudformation:DescribeChangeSet", arn = "arn:aws:cloudformation:us-east-1:000000000002:stack/honua-gate-udr-1/id", allowed = true },
      { action = "cloudformation:ExecuteChangeSet", arn = "arn:aws:cloudformation:us-east-1:000000000002:stack/honua-gate-udr-1/id", allowed = true },
      { action = "cloudformation:DeleteChangeSet", arn = "arn:aws:cloudformation:us-east-1:000000000002:stack/honua-gate-udr-1/id", allowed = false },
      { action = "cloudformation:CreateChangeSet", arn = "arn:aws:cloudformation:us-east-1:000000000002:stack/customer/id", allowed = false },
      { action = "cloudformation:ExecuteChangeSet", arn = "arn:aws:cloudformation:us-east-1:000000000002:stack/customer/id", allowed = false },
      { action = "rds:DescribeDBSnapshots", arn = "arn:aws:rds:us-east-1:000000000002:snapshot:honua-gate-udr-1-final", allowed = true },
      { action = "rds:DescribeDBSnapshots", arn = "arn:aws:rds:us-east-1:000000000002:db:honua-gate-udr-1-database-abc", allowed = true },
      { action = "rds:DescribeDBSnapshots", arn = "arn:aws:rds:us-east-1:000000000002:snapshot:customer", allowed = false },
      { action = "rds:DescribeDBInstances", arn = "arn:aws:rds:us-east-1:000000000002:db:honua-gate-udr-1-database-abc", allowed = true },
      { action = "rds:DescribeDBInstances", arn = "arn:aws:rds:us-east-1:000000000002:db:customer", allowed = false },
      { action = "rds:CreateDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:db:honua-gate-udr-1-database-abc", allowed = true },
      { action = "rds:CreateDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:snapshot:honua-gate-udr-1-database-abc-snap-0123abcd", allowed = true },
      { action = "rds:CreateDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:db:customer", allowed = false },
      { action = "rds:CreateDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:snapshot:honua-gate-other", allowed = false },
      { action = "rds:DeleteDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:snapshot:honua-gate-udr-1-database-abc-snap-0123abcd", allowed = true },
      { action = "rds:DeleteDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:snapshot:honua-gate-udr-1-snapshot-database-abc", allowed = false },
      { action = "rds:DeleteDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:snapshot:awsbackup:job-0123abcd", allowed = false },
      { action = "rds:RestoreDBInstanceFromDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:snapshot:honua-gate-udr-1-database-abc-snap-0123abcd", allowed = true },
      { action = "rds:RestoreDBInstanceFromDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:db:honua-gate-udr-1-database-abc-rst-0123abcd", allowed = true },
      { action = "rds:RestoreDBInstanceFromDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:subgrp:honua-gate-udr-1-databasesubnets-abc", allowed = true },
      { action = "rds:RestoreDBInstanceFromDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:og:default:postgres-16", allowed = true },
      { action = "rds:RestoreDBInstanceFromDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:pg:default.postgres16", allowed = true },
      { action = "rds:RestoreDBInstanceFromDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:db:honua-gate-udr-1-database-abc", allowed = false },
      { action = "rds:RestoreDBInstanceFromDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:subgrp:default", allowed = false },
      { action = "rds:RestoreDBInstanceFromDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000002:snapshot:awsbackup:job-0123abcd", allowed = false },
      { action = "rds:RestoreDBInstanceFromDBSnapshot", arn = "arn:aws:rds:us-east-1:000000000003:snapshot:honua-gate-x-snap-0123abcd", allowed = false },
      { action = "rds:DeleteDBInstance", arn = "arn:aws:rds:us-east-1:000000000002:db:honua-gate-udr-1-database-abc-rst-0123abcd", allowed = true },
      { action = "rds:DeleteDBInstance", arn = "arn:aws:rds:us-east-1:000000000002:db:honua-gate-udr-1-database-abc", allowed = false },
      { action = "rds:ModifyDBInstance", arn = "arn:aws:rds:us-east-1:000000000002:db:honua-gate-udr-1-database-abc", allowed = false },
      { action = "rds:ModifyDBSnapshotAttribute", arn = "arn:aws:rds:us-east-1:000000000002:snapshot:honua-gate-udr-1-database-abc-snap-0123abcd", allowed = false },
      { action = "rds:AddTagsToResource", arn = "arn:aws:rds:us-east-1:000000000002:snapshot:honua-gate-udr-1-database-abc-snap-0123abcd", allowed = false },
      { action = "kms:CreateGrant", arn = "arn:aws:kms:us-east-1:000000000002:key/abc", allowed = true },
      { action = "kms:DescribeKey", arn = "arn:aws:kms:us-east-1:000000000002:key/abc", allowed = true },
      { action = "kms:Decrypt", arn = "arn:aws:kms:us-east-1:000000000002:key/abc", allowed = false },
      { action = "ecs:DescribeTaskDefinition", arn = "*", allowed = false },
      ] : call.allowed == alltrue([for policy in [aws_iam_role_policy.lane.policy, aws_iam_policy.lane_boundary.policy] :
        anytrue([for statement in jsondecode(policy).Statement :
          statement.Effect == "Allow" &&
          anytrue([for pattern in flatten([statement.Action]) : can(regex("^${replace(pattern, "*", ".*")}$", call.action))]) &&
          anytrue([for pattern in flatten([statement.Resource]) : can(regex("^${replace(replace(replace(pattern, ".", "\\."), "*", ".*"), "?", ".")}$", call.arn))])
      ])])
    ])
    error_message = "The lane may touch only gate trails, trail buckets, change sets and drill databases, and both its policy and its boundary must allow each call it needs."
  }
  assert {
    # An allow whose condition key AWS leaves out, or a tag condition on a delete that may be repeated, breaks a teardown.
    condition = alltrue([for sid in ["DeleteRetainedTrail", "DeleteRetainedTrailBucket", "EmptyRetainedTrailBucket", "ReadGateDatabases", "ManageDrillSnapshot", "DeleteDrillDatabase"] :
      length([for statement in jsondecode(aws_iam_role_policy.lane.policy).Statement : statement if try(statement.Sid, "") == sid && !can(statement.Condition)]) == 1
    ])
    error_message = "Reads and deletes that a repeated teardown makes must not depend on the tags of a resource that may be gone."
  }
  assert {
    condition = anytrue([for statement in jsondecode(aws_iam_role_policy.lane.policy).Statement : try(
      statement.Effect == "Deny" && statement.Action == "cloudtrail:DeleteTrail" && statement.Resource == "*" &&
      statement.Condition.Null["aws:ResourceTag/aws:cloudformation:stack-name"] == "false" &&
      statement.Condition.StringNotLike["aws:ResourceTag/aws:cloudformation:stack-name"] == "honua-gate-*", false)
    ])
    error_message = "The lane must not delete a protection trail that another stack owns."
  }
}

run "lane_recovery_grants_keep_their_conditions" {
  command = plan
  assert {
    condition = alltrue([for sid, condition in {
      CreateDrillChangeSets = {
        StringEquals = { "aws:ResourceTag/HonuaGate" = "true", "cloudformation:RoleArn" = "arn:aws:iam::000000000002:role/HonuaGateCloudFormation" }
        StringLike   = { "cloudformation:ChangeSetName" = ["upgrade-????????", "rollback-????????"] }
        Null         = { "cloudformation:ImportResourceTypes" = "true" }
      }
      RunDrillChangeSets   = { StringLike = { "cloudformation:ChangeSetName" = ["upgrade-????????", "rollback-????????"] } }
      SnapshotGateDatabase = { StringEquals = { "aws:ResourceTag/HonuaGate" = "true" } }
      RestoreDrillSnapshot = { StringEquals = { "aws:ResourceTag/HonuaGate" = "true" } }
      RestoreDrillDatabase = { Bool = { "rds:PubliclyAccessible" = "false" } }
      DescribeGateKeysForRds = {
        StringEquals = { "aws:ResourceTag/HonuaGate" = "true", "kms:ViaService" = "rds.us-east-1.amazonaws.com" }
      }
      GrantGateKeysToRds = {
        StringEquals = { "aws:ResourceTag/HonuaGate" = "true", "kms:ViaService" = "rds.us-east-1.amazonaws.com" }
        Bool         = { "kms:GrantIsForAWSResource" = "true" }
      }
      } : length([for statement in jsondecode(aws_iam_role_policy.lane.policy).Statement : statement if try(
        statement.Sid == sid && statement.Effect == "Allow" && jsonencode(statement.Condition) == jsonencode(condition), false)
    ]) == 1])
    error_message = "Change sets update existing gate stacks through the gate service role and import nothing; snapshots, restores and key grants stay with gate-tagged data."
  }
  assert {
    # The calls above ignore conditions, so a second, unconditional allow for the same action would pass them.
    condition = alltrue([for action, count in {
      "cloudformation:CreateChangeSet"      = 1, "cloudformation:ExecuteChangeSet" = 1, "rds:CreateDBSnapshot" = 2
      "rds:RestoreDBInstanceFromDBSnapshot" = 2, "kms:CreateGrant" = 1, "kms:DescribeKey" = 1
      } : length([for statement in jsondecode(aws_iam_role_policy.lane.policy).Statement : statement if statement.Effect == "Allow" && (
        can(statement.NotAction) || anytrue([for pattern in flatten([try(statement.Action, [])]) : can(regex("^${replace(pattern, "*", ".*")}$", action))])
    )]) == count])
    error_message = "Each conditioned lane action must be allowed only by its conditioned statements."
  }
}

run "lane_restores_stay_in_a_gate_network" {
  command = plan
  assert {
    condition = anytrue([for statement in jsondecode(aws_iam_role_policy.lane.policy).Statement : try(
      statement.Sid == "RestoreDrillDatabase" && toset(statement.Resource) == toset([
        "arn:aws:rds:us-east-1:000000000002:db:honua-gate-*-rst-????????",
        "arn:aws:rds:us-east-1:000000000002:subgrp:honua-gate-*",
        "arn:aws:rds:us-east-1:000000000002:og:default:postgres-*",
        "arn:aws:rds:us-east-1:000000000002:pg:default.postgres*"
    ]), false)])
    error_message = "A restore may create only a drill database, in a gate subnet group, with default PostgreSQL groups."
  }
}

run "lane_boundary_is_the_lane_policy_with_one_ceiling" {
  command = plan
  variables {
    temporary_cleanup_vpc_ids     = ["vpc-00000000000000001", "vpc-00000000000000002"]
    temporary_cleanup_gateway_ids = ["igw-00000000000000001", "igw-00000000000000002"]
  }
  assert {
    condition = (
      length(setsubtract(
        [for statement in jsondecode(aws_iam_policy.lane_boundary.policy).Statement : jsonencode(statement)],
        [for statement in jsondecode(aws_iam_role_policy.lane.policy).Statement : jsonencode(statement)]
      )) == 1 &&
      toset([for statement in jsondecode(aws_iam_role_policy.lane.policy).Statement : try(statement.Sid, "") if !contains([
        for bound in jsondecode(aws_iam_policy.lane_boundary.policy).Statement : jsonencode(bound)
        ], jsonencode(statement))]) == toset(concat(["ListGateSnapshots", "DenyOtherSecretReads"],
      [for statement in local.lane_recovery_statements : statement.Sid]))
    )
    error_message = "The boundary must repeat the lane policy except for the recovery statements, which one ceiling statement covers, and the secret deny."
  }
  assert {
    condition     = length(jsonencode(jsondecode(aws_iam_policy.lane_boundary.policy))) <= 6144 && length(jsonencode(jsondecode(aws_iam_role_policy.lane.policy))) <= 10240
    error_message = "With every temporary cleanup ID set, the lane boundary uses ${nonsensitive(length(jsonencode(jsondecode(aws_iam_policy.lane_boundary.policy))))} of 6144 characters and the lane policy ${nonsensitive(length(jsonencode(jsondecode(aws_iam_role_policy.lane.policy))))} of 10240."
  }
}
