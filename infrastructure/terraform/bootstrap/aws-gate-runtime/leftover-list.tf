# honua-release lists what deleted gate stacks left behind (clean-gate-leftovers.yml, list mode) with this role, and
# checks what installs side by side would share before a soak creates the first one (live-failure-suite.yml).
# It only reads. The workflow signs in as the release producer role and assumes this one from there.
resource "aws_iam_role" "leftover_list" {
  name = "HonuaGateLeftoverList"
  # A session that one role opens on another lasts at most one hour.
  max_session_duration = 3600
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { AWS = aws_iam_role.release_actions.arn }
    }]
  })
}

resource "aws_iam_role_policy" "leftover_list" {
  name = "read-leftovers-only"
  role = aws_iam_role.leftover_list.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Calls that take no resource scope or are made without naming a resource, and bucket settings. Encryption
        # is read for every bucket, because any of them can use a key that a deleted stack left. Tags and Object
        # Lock are read for the buckets that deleted stacks recorded, whatever their names.
        Sid      = "ReadLeftoverMetadata"
        Effect   = "Allow"
        Resource = "*"
        Action = [
          "cloudformation:ListStacks",
          "cloudformation:DescribeStacks",
          "rds:DescribeDBSnapshots",
          "rds:DescribeDBInstances",
          "backup:ListBackupVaults",
          "s3:ListAllMyBuckets",
          "s3:GetBucketTagging",
          "s3:GetBucketObjectLockConfiguration",
          "s3:GetEncryptionConfiguration",
          "logs:DescribeLogGroups",
          "ssm:DescribeParameters",
          "ssm:DescribeInstanceInformation",
          "ssm:DescribeActivations",
          "secretsmanager:ListSecrets",
          "kms:ListAliases",
          "iam:ListRoles",
          "cloudtrail:DescribeTrails",
          "config:DescribeConfigurationRecorders",
          "config:DescribeDeliveryChannels",
          "guardduty:ListDetectors",
          "tag:GetResources"
        ]
      },
      {
        # Calls that name one resource, limited to the kinds the list covers. There is no tag condition: a resource
        # that is already gone has no tags and would be answered with AccessDenied instead of not found.
        # GetTemplate returns whole template bodies, of stacks with any name: a leftover may be named only in the
        # template of a live stack, and such a leftover must stay.
        Sid    = "ReadNamedLeftovers"
        Effect = "Allow"
        Action = [
          "cloudformation:ListStackResources",
          "cloudformation:GetTemplate",
          "backup:ListRecoveryPointsByBackupVault",
          "backup:ListTags",
          "logs:ListTagsForResource",
          "ssm:ListTagsForResource",
          "cognito-idp:DescribeUserPool",
          "kms:DescribeKey",
          "kms:ListResourceTags",
          "iam:GetRole"
        ]
        Resource = [
          "arn:aws:cloudformation:us-east-1:${var.member_account_id}:stack/*",
          "arn:aws:backup:us-east-1:${var.member_account_id}:backup-vault:*",
          "arn:aws:logs:us-east-1:${var.member_account_id}:log-group:*",
          "arn:aws:ssm:us-east-1:${var.member_account_id}:parameter/*",
          "arn:aws:cognito-idp:us-east-1:${var.member_account_id}:userpool/*",
          "arn:aws:kms:us-east-1:${var.member_account_id}:key/*",
          "arn:aws:iam::${var.member_account_id}:role/*"
        ]
      },
      {
        # Object names and sizes, not contents.
        Sid      = "MeasureGateBuckets"
        Effect   = "Allow"
        Action   = "s3:ListBucketVersions"
        Resource = "arn:aws:s3:::honua-gate-*"
      }
    ]
  })
}

resource "aws_iam_role_policy" "assume_leftover_list" {
  name = "assume-leftover-list"
  role = aws_iam_role.release_actions.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "sts:AssumeRole"
      Resource = aws_iam_role.leftover_list.arn
    }]
  })
}

output "leftover_list_role_arn" {
  value       = aws_iam_role.leftover_list.arn
  sensitive   = true
  description = "Read-only role that lists what deleted gate stacks left; only the release producer role may assume it."
}
