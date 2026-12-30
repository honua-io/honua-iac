# What the lane role needs to finish a gate teardown and to run the upgrade and restore drill. The lane's own policy
# holds the exact grants. Its boundary has room only for their ceiling: the same actions on the same kinds of resource,
# without the conditions.
locals {
  protection_trail_arn = "arn:aws:cloudtrail:us-east-1:${var.member_account_id}:trail/honua-protection-*"
  # CloudFormation names the bucket <stack>-protectiontrailbucket-<suffix>, and shortens the middle part when the stack
  # name is long.
  protection_trail_bucket_arn = "arn:aws:s3:::honua-gate-*-protectiontrail*"
  # honua-release names a drill's change sets, snapshot and restored database with an eight-character stack hash.
  drill_change_set_names = ["upgrade-????????", "rollback-????????"]
  drill_snapshot_arn     = "arn:aws:rds:us-east-1:${var.member_account_id}:snapshot:honua-gate-*-snap-????????"
  drill_database_arn     = "arn:aws:rds:us-east-1:${var.member_account_id}:db:honua-gate-*-rst-????????"
  gate_database_arn      = "arn:aws:rds:us-east-1:${var.member_account_id}:db:honua-gate-*"

  lane_recovery_statements = [
    {
      # CancelUpdateStack takes no cloudformation:RoleArn condition; the rollback keeps the role of the update.
      Sid = "CancelGateUpdate", Effect = "Allow", Action = "cloudformation:CancelUpdateStack", Resource = local.stack_arn
    },
    {
      # The deletes below match names, not tags. A repeated teardown meets resources that are already gone and have no
      # tags; a tag condition would answer those with AccessDenied instead of not found, and the teardown would fail.
      Sid      = "DeleteRetainedTrail", Effect = "Allow", Action = "cloudtrail:DeleteTrail"
      Resource = local.protection_trail_arn
    },
    # A trail that another stack owns stays, whatever its name.
    local.foreign_trail_deny,
    {
      Sid      = "DeleteRetainedTrailBucket", Effect = "Allow", Action = ["s3:ListBucketVersions", "s3:DeleteBucket"]
      Resource = local.protection_trail_bucket_arn
    },
    {
      Sid      = "EmptyRetainedTrailBucket", Effect = "Allow", Action = ["s3:DeleteObject", "s3:DeleteObjectVersion"]
      Resource = "${local.protection_trail_bucket_arn}/*"
    },
    {
      # The tag exists only on a stack that exists, so a change set cannot create a stack around the CreateStack
      # denies. One that names resources to import is refused.
      Sid      = "CreateDrillChangeSets", Effect = "Allow", Action = "cloudformation:CreateChangeSet"
      Resource = local.stack_arn
      Condition = {
        StringEquals = { "aws:ResourceTag/HonuaGate" = "true", "cloudformation:RoleArn" = local.service_role_arn }
        StringLike   = { "cloudformation:ChangeSetName" = local.drill_change_set_names }
        Null         = { "cloudformation:ImportResourceTypes" = "true" }
      }
    },
    {
      Sid       = "RunDrillChangeSets", Effect = "Allow", Action = ["cloudformation:DescribeChangeSet", "cloudformation:ExecuteChangeSet"]
      Resource  = local.stack_arn
      Condition = { StringLike = { "cloudformation:ChangeSetName" = local.drill_change_set_names } }
    },
    {
      Sid = "ReadGateDatabases", Effect = "Allow", Action = "rds:DescribeDBInstances", Resource = local.gate_database_arn
    },
    {
      Sid       = "SnapshotGateDatabase", Effect = "Allow", Action = "rds:CreateDBSnapshot", Resource = local.gate_database_arn
      Condition = { StringEquals = { "aws:ResourceTag/HonuaGate" = "true" } }
    },
    {
      Sid = "ManageDrillSnapshot", Effect = "Allow", Action = ["rds:CreateDBSnapshot", "rds:DeleteDBSnapshot"], Resource = local.drill_snapshot_arn
    },
    {
      # A gate database copies its tags to its snapshots, and RDS checks that as a call of the lane. AWS does not say
      # whether it then sends the tags as request tags, so only the name fences this.
      Sid = "TagDrillSnapshot", Effect = "Allow", Action = "rds:AddTagsToResource", Resource = local.drill_snapshot_arn
    },
    {
      Sid       = "RestoreDrillSnapshot", Effect = "Allow", Action = local.snapshot_restore_action, Resource = local.drill_snapshot_arn
      Condition = { StringEquals = { "aws:ResourceTag/HonuaGate" = "true" } }
    },
    {
      # RDS authorizes a restore against the default option and parameter groups when the call names none. The
      # account's default subnet group is left out: a restored database belongs in its stack's network.
      Sid = "RestoreDrillDatabase", Effect = "Allow", Action = local.snapshot_restore_action
      Resource = [
        local.drill_database_arn,
        "arn:aws:rds:us-east-1:${var.member_account_id}:subgrp:honua-gate-*",
        "arn:aws:rds:us-east-1:${var.member_account_id}:og:default:postgres-*",
        "arn:aws:rds:us-east-1:${var.member_account_id}:pg:default.postgres*"
      ]
      Condition = { Bool = { "rds:PubliclyAccessible" = "false" } }
    },
    {
      Sid = "DeleteDrillDatabase", Effect = "Allow", Action = "rds:DeleteDBInstance", Resource = local.drill_database_arn
    },
    {
      # Two callers: RDS, as the lane, for an encrypted snapshot or database, and the check of what a deleted stack
      # left. A tag condition would answer a deleted key with AccessDenied instead of not found.
      Sid      = "DescribeKeys", Effect = "Allow", Action = "kms:DescribeKey"
      Resource = "arn:aws:kms:us-east-1:${var.member_account_id}:key/*"
    },
    {
      # Refuses the details of other stacks' secrets; tag:GetResources still shows their ARNs and tags. A deleted
      # secret has no tags, so this does not match it.
      Sid       = "ForeignSecretFence", Effect = "Deny", Action = "secretsmanager:DescribeSecret", Resource = "*"
      Condition = local.foreign_trail_deny.Condition
    },
    {
      Sid      = "GrantGateKeysToRds", Effect = "Allow", Action = "kms:CreateGrant"
      Resource = "arn:aws:kms:us-east-1:${var.member_account_id}:key/*"
      Condition = {
        StringEquals = { "aws:ResourceTag/HonuaGate" = "true", "kms:ViaService" = "rds.us-east-1.amazonaws.com" }
        Bool         = { "kms:GrantIsForAWSResource" = "true" }
      }
    }
  ]

  # One statement for every service, to stay in the 6,144-character quota: an action never matches another service's
  # ARN. The RDS wildcards stand for the resource type: db, snapshot and subgrp, then og and pg.
  lane_recovery_ceiling = {
    Effect = "Allow"
    Action = [
      "cloudtrail:DeleteTrail", "s3:ListBucketVersions", "s3:DeleteBucket", "s3:DeleteObject", "s3:DeleteObjectVersion",
      # Create, Describe, Execute and DeleteChangeSet; the lane's own policy leaves the last one out.
      "cloudformation:*ChangeSet",
      # Exactly CancelUpdateStack, and below exactly CreateDBSnapshot and DeleteDBSnapshot, shortened for the quota.
      "cloudformation:CancelUp*",
      "rds:DescribeDBSnapshots", "rds:DescribeDBInstances", "rds:*teDBSnapshot", "rds:AddTagsToResource",
      local.snapshot_restore_action, "rds:DeleteDBInstance", "kms:DescribeKey", "kms:CreateGrant",
      "kms:ListResourceTags", "cloudfront:GetVpcOrigin", "cloudfront:ListTagsForResource"
    ]
    Resource = [
      local.protection_trail_arn, local.protection_trail_bucket_arn, local.stack_arn,
      "arn:aws:rds:us-east-1:${var.member_account_id}:*:honua-gate-*",
      "arn:aws:rds:us-east-1:${var.member_account_id}:?g:default*",
      "arn:aws:kms:us-east-1:${var.member_account_id}:key/*", "arn:aws:cloudfront::${var.member_account_id}:vpcorigin/*"
    ]
  }
  # The ceiling covers the three grants. DenyOtherSecretReads stays in the lane's own policy, where it is just as
  # final; the boundary allows reading no other secret value, so repeating the deny there would only spend quota.
  lane_boundary_omits = ["ListGateSnapshots", "InspectKeyOwnership", "InspectVpcOrigins", "DenyOtherSecretReads"]
  lane_boundary_policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [for statement in local.lane_policy.Statement : statement if !contains(local.lane_boundary_omits, try(statement.Sid, ""))],
      [local.lane_recovery_ceiling]
    )
  })
}
