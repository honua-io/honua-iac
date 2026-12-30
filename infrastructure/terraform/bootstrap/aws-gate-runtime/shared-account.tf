locals {
  region_controls = var.shared_account ? [{
    Sid       = "DenyOtherRegions", Effect = "Deny", Resource = "*"
    NotAction = ["iam:*", "route53:*", "cloudfront:*"]
    Condition = { StringNotEquals = { "aws:RequestedRegion" = "us-east-1" } }
  }] : []

  stack_tag_controls = var.shared_account ? [{
    Sid       = "RequireGateCostTag", Effect = "Deny"
    Action    = ["cloudformation:CreateStack", "cloudformation:UpdateStack"]
    Resource  = local.stack_arn
    Condition = { StringNotEqualsIfExists = { "aws:RequestTag/HonuaGate" = "true" } }
  }] : []

  stack_tag_permissions = var.shared_account ? [{
    Sid       = "TagGateStacks", Effect = "Allow"
    Action    = "cloudformation:TagResource"
    Resource  = local.stack_arn
    Condition = { StringEquals = { "cloudformation:CreateAction" = ["CreateStack", "UpdateStack"] } }
  }] : []

  # These APIs allocate resources; they do not authorize changing an existing
  # resource merely because its name starts with honua-gate-. Unsupported
  # ownership checks fail closed, including tag-changing APIs.
  shared_creation_actions = [
    "acm:RequestCertificate", "backup:CreateBackupVault", "backup:CreateBackupPlan",
    "cognito-idp:CreateUserPool",
    "batch:CreateComputeEnvironment", "batch:CreateJobQueue", "batch:RegisterJobDefinition",
    "cloudfront:CreateDistribution", "cloudfront:CreateDistributionWithTags",
    "cloudfront:CreateOriginAccessControl", "cloudfront:CreateFunction", "cloudfront:CreateVpcOrigin",
    "ec2:AllocateAddress", "ec2:CreateVpc", "ec2:CreateSubnet", "ec2:CreateRouteTable",
    "ec2:CreateInternetGateway", "ec2:CreateNatGateway", "ec2:CreateSecurityGroup",
    "ec2:CreateVpcEndpoint", "ec2:CreateNetworkAcl", "ec2:CreateFlowLogs", "ec2:RunInstances",
    "ecs:CreateCluster", "ecs:CreateService", "ecs:RegisterTaskDefinition",
    "elasticloadbalancing:CreateLoadBalancer", "elasticloadbalancing:CreateTargetGroup",
    "lambda:CreateFunction", "logs:CreateLogGroup",
    "rds:CreateDBInstance", "rds:CreateDBCluster", "rds:CreateDBSubnetGroup",
    # Exactly CreateDBParameterGroup and CreateDBClusterParameterGroup, shortened for the service-role quota.
    "rds:CreateDB*ParameterGroup",
    "route53:CreateHostedZone", "secretsmanager:CreateSecret", "wafv2:CreateWebACL",
    "wafv2:CreateIPSet", "wafv2:CreateRegexPatternSet",
    # ce:CreateAnomaly* is exactly CreateAnomalyMonitor and CreateAnomalySubscription, shortened for the boundary quota.
    "budgets:ModifyBudget", "ce:CreateAnomaly*",
    "cloudtrail:CreateTrail", "cloudwatch:PutMetricAlarm", "cloudwatch:PutCompositeAlarm",
    "events:PutRule", "events:PutTargets", "guardduty:CreateDetector",
    "kms:CreateKey", "kms:CreateAlias", "sns:CreateTopic", "sqs:CreateQueue",
    "iam:CreateRole", "iam:CreateServiceLinkedRole", "iam:PassRole"
  ]
  # These patterns match no API (IAM, SNS, SQS, Route 53 and Lambda have no Describe actions, Budgets and RDS no Get
  # action), so leaving them out changes no permission and keeps the service role's inline policy inside its quota.
  unmatched_read_patterns = ["iam:Describe*", "sns:Describe*", "sqs:Describe*", "route53:Describe*", "budgets:Get*", "lambda:Describe*", "rds:Get*"]
  metadata_read_actions = concat([for action in flatten([
    for service in ["acm", "application-autoscaling", "backup", "batch", "budgets", "ce", "cloudfront", "cloudtrail", "cloudwatch", "ec2", "ecs", "elasticloadbalancing", "events", "guardduty", "kms", "lambda", "logs", "rds", "route53", "secretsmanager", "sns", "sqs", "wafv2", "ecr", "iam"] : [
      "${service}:Get*", "${service}:List*", "${service}:Describe*"
    ]
    ]) : action if !contains(concat(local.shared_content_read_actions, local.unmatched_read_patterns), action)], [
    "cognito-idp:DescribeUserPool", "cognito-idp:DescribeUserPoolDomain",
    "cognito-idp:GetGroup", "cognito-idp:GetUserPoolMfaConfig", "cognito-idp:ListTagsForResource"
  ])
  # IAM and KMS reject aws:-prefixed tags, so gate roles and keys never carry
  # the CloudFormation stack-name tag. They do carry the stack's required
  # HonuaGate=true tag, which CloudFormation propagates; the deny applies only
  # when a resource has neither. Gate principals cannot add that tag to a
  # resource they do not already own.
  ownership_condition = {
    StringNotLikeIfExists   = { "aws:ResourceTag/aws:cloudformation:stack-name" = "honua-gate-*" }
    StringNotEqualsIfExists = { "aws:ResourceTag/HonuaGate" = "true" }
  }
  # EC2 accepts the reserved stack-name tag on post-create tagging. RDS instead
  # needs the customer request tag plus a gate name, account and region fence.
  creation_tag_actions = concat(["ec2:CreateTags", "acm:AddTagsToCertificate", "rds:AddTagsToResource"], keys(local.named_tag_targets))
  creation_tag_deny = {
    Sid = "CreationTags", Effect = "Deny", Action = ["ec2:CreateTags"], Resource = "*"
    Condition = {
      StringNotLikeIfExists = merge(local.ownership_condition.StringNotLikeIfExists, {
        "aws:RequestTag/aws:cloudformation:stack-name" = "honua-gate-*"
      })
      StringNotEqualsIfExists = local.ownership_condition.StringNotEqualsIfExists
      Null                    = { "ec2:CreateAction" = "true" }
    }
  }
  # EC2 authorizes tag-on-create separately; the resource has no ownership tags yet.
  ec2_creation_tag_deny = {
    Sid = "EC2CreationTags", Effect = "Deny", Action = ["ec2:CreateTags"], Resource = "*"
    Condition = {
      Null                    = { "ec2:CreateAction" = "false" }
      StringNotEqualsIfExists = { "aws:RequestTag/HonuaGate" = "true" }
    }
  }
  rds_gate_arns = [for kind in ["subgrp", "db", "cluster", "pg", "og", "snapshot"] :
    "arn:aws:rds:us-east-1:${var.member_account_id}:${kind}:honua-gate-*"
  ]
  rds_creation_tag_deny = {
    Sid = "RDSCreationTags", Effect = "Deny", Action = "rds:AddTagsToResource", Resource = "*"
    Condition = merge(local.ownership_condition, {
      StringNotEqualsIfExists = merge(local.ownership_condition.StringNotEqualsIfExists, {
        "aws:RequestTag/HonuaGate" = "true"
      })
    })
  }
  snapshot_restore_action = "rds:RestoreDBInstanceFromDBSnapshot"
  # Only an instance snapshot in this account carrying the gate cost tag (a gate database copies its tags to its
  # snapshots, including the AWS Backup ones) can be restored, and only into a gate-named instance and subnet group.
  # The NotResource list also refuses Multi-AZ cluster snapshots, snapshots shared from other accounts and capacity
  # reservations. Option and parameter groups stay open, as for rds:CreateDBInstance: the defaults carry no tags.
  restored_snapshot_denies = [{
    Sid       = "RestoreGateSnapshots", Effect = "Deny", Action = local.snapshot_restore_action
    Resource  = "arn:aws:rds:us-east-1:${var.member_account_id}:snapshot:*"
    Condition = { StringNotEqualsIfExists = { "aws:ResourceTag/HonuaGate" = "true" } }
    }, {
    Sid = "RestoreGateTargets", Effect = "Deny", Action = local.snapshot_restore_action
    NotResource = concat(["arn:aws:rds:us-east-1:${var.member_account_id}:snapshot:*"],
      [for kind in ["db", "subgrp"] : "arn:aws:rds:us-east-1:${var.member_account_id}:${kind}:honua-gate-*"],
    [for kind in ["og", "pg"] : "arn:aws:rds:us-east-1:${var.member_account_id}:${kind}:*"])
  }]
  rds_creation_name_deny = {
    Sid         = "RDSCreationNames", Effect = "Deny", Action = "rds:AddTagsToResource"
    NotResource = local.rds_gate_arns
  }
  # First tagging precedes ownership. Each API keeps its own name/account/region fence.
  named_tag_targets = {
    "cloudwatch:TagResource" = ["arn:aws:cloudwatch:us-east-1:${var.member_account_id}:alarm:honua-gate-*"]
    "lambda:TagResource"     = ["arn:aws:lambda:us-east-1:${var.member_account_id}:function:honua-gate-*"]
    "logs:TagResource" = [
      "arn:aws:logs:us-east-1:${var.member_account_id}:log-group:/honua/honua-gate-*",
      "arn:aws:logs:us-east-1:${var.member_account_id}:log-group:/aws/lambda/honua-gate-*",
      # AWS WAF accepts only log groups named aws-waf-logs-*; waf-logs.tf fences delivery to the same prefix.
      "arn:aws:logs:us-east-1:${var.member_account_id}:log-group:aws-waf-logs-honua-gate-*",
      # CloudFront access logs (standard logging v2): a /aws/vendedlogs/ group named after the stack, and the
      # delivery source, destination and delivery the stack tags on create (names use the stack GUID).
      "arn:aws:logs:us-east-1:${var.member_account_id}:log-group:/aws/vendedlogs/honua/honua-gate-*",
      "arn:aws:logs:us-east-1:${var.member_account_id}:delivery-source:honua-*-edge",
      "arn:aws:logs:us-east-1:${var.member_account_id}:delivery-destination:honua-*-edge",
      "arn:aws:logs:us-east-1:${var.member_account_id}:delivery:*"
    ]
  }
  # ACM requests a certificate untagged, then tags it with the stack tags only (no
  # reserved stack-name tag, live 20 Nov). Its ARNs carry no name to fence; the
  # service role reaches only certificates it requested (the lane's change sets cannot name one to import).
  named_tag_denies = concat([{
    Sid = "NamedCreationTags", Effect = "Deny", Action = concat(keys(local.named_tag_targets), ["acm:AddTagsToCertificate"]), Resource = "*"
    Condition = merge(local.ownership_condition, {
      StringNotEqualsIfExists = merge(local.ownership_condition.StringNotEqualsIfExists, {
        "aws:RequestTag/HonuaGate" = "true"
      })
    })
    }], [for action, arns in local.named_tag_targets : {
    Effect = "Deny", Action = action, NotResource = arns
  }])
  temporary_subnet_cleanup_actions = length(var.temporary_cleanup_subnet_group_names) > 0 ? ["rds:DeleteDBSubnetGroup"] : []
  temporary_subnet_cleanup_denies = length(local.temporary_subnet_cleanup_actions) > 0 ? [{
    Sid = "TemporarySubnetCleanup", Effect = "Deny", Action = "rds:DeleteDBSubnetGroup"
    NotResource = [for name in sort(tolist(var.temporary_cleanup_subnet_group_names)) :
      "arn:aws:rds:us-east-1:${var.member_account_id}:subgrp:${name}"
    ]
  }] : []
  # Exact IDs are supplied privately and removed immediately after orphan cleanup.
  network_cleanup_permissions = length(var.temporary_cleanup_vpc_ids) + length(var.temporary_cleanup_gateway_ids) > 0 ? [{
    Sid    = "TemporaryNetworkCleanup", Effect = "Allow"
    Action = ["ec2:DeleteVpc", "ec2:DeleteInternetGateway", "ec2:DetachInternetGateway"]
    Resource = concat(
      [for id in sort(tolist(var.temporary_cleanup_vpc_ids)) : "arn:aws:ec2:us-east-1:${var.member_account_id}:vpc/${id}"],
      [for id in sort(tolist(var.temporary_cleanup_gateway_ids)) : "arn:aws:ec2:us-east-1:${var.member_account_id}:internet-gateway/${id}"]
    )
  }] : []
  # CloudFront cache, origin-request and response-headers policies and origin access controls cannot carry
  # tags, their create calls take no resource and their other calls name a random ID, so neither tag nor
  # name can fence them. Only the service role (CloudFormation acting for a gate stack) may manage them;
  # workload roles keep the full fence. Functions are named, so the name fences them.
  # Route 53 health checks and CloudFront monitoring subscriptions are in the same position: their APIs take no
  # resource or a random ID and support no tag condition keys, so the edge probe and real-time metrics follow
  # the same service-role-only rule; the subscription pattern matches exactly Create, Delete and Get (the Get
  # returns only the distribution's real-time metrics setting). Hosted zones stay fenced. Risks: README.md.
  # cloudfront:Create*Policy is exactly the cache, origin-request, response-headers and (unattached until a
  # fenced UpdateDistribution) continuous-deployment policy creates; one pattern keeps the role within quota.
  # ecs:DeregisterTaskDefinition takes no resource or condition key, so stack teardown needs it here too.
  # AWS Config rules cannot carry tags from CloudFormation and their ARNs hold a random ID, so the drift rule follows
  # the same service-role-only rule; organization and aggregate rule APIs need an organization or aggregator the
  # gate account does not have (README).
  untaggable_creates  = ["cloudfront:Create*Policy", "cloudfront:*MonitoringSubscription", "route53:CreateHealthCheck", "ecs:DeregisterTaskDefinition", local.config_rule_actions]
  config_rule_actions = "config:*ConfigRule*"
  # The stack's recorder function finds the account's recorder or creates, starts and (on a failed create) removes its
  # own. Recorders and delivery channels are account singletons without tag context, so only the wildcards fence them:
  # service-linked recorders also need iam:CreateServiceLinkedRole, which the boundary never allows (README).
  workload_config_actions = ["config:*Recorder*", "config:*DeliveryChannel*"]
  untaggable_arns = concat([
    for type in ["origin-access-control", "cache-policy", "origin-request-policy", "response-headers-policy"] :
    "arn:aws:cloudfront::${var.member_account_id}:${type}/*"
    ], ["arn:aws:cloudfront::${var.member_account_id}:function/honua-gate-*", "arn:aws:route53:::healthcheck/*",
    # UpdateWebACL also authorizes against each AWS managed rule group it references, and those carry no tags;
    # the web ACL itself stays fenced by its own ownership tags. The other managedruleset actions act only on
    # rule sets this account sells as a vendor, which it does not.
    "arn:aws:wafv2:us-east-1:${var.member_account_id}:global/managedruleset/*/*",
    # AWS RDS does not populate aws:ResourceTag/* on DB parameter group mutations, so the ownership deny cannot
    # match gate-owned parameter groups by tag. Fence them by account, region and honua-gate-* name for the
    # service role only; non-gate and default parameter groups and all workload roles keep the full fence.
  "arn:aws:rds:us-east-1:${var.member_account_id}:pg:honua-gate-*"])
  # CloudWatch Logs does not evaluate resource tags on existing delivery sources, destinations and deliveries (a gate
  # create was refused GetDeliveryDestination and DeleteDeliveryDestination on its HonuaGate=true destination), so the
  # ownership deny, which also covers logs:Get*, cannot tell a gate one. The service role is exempt from it for delivery
  # resources; delivery_denies fences them by account and name instead (README), and the region deny fixes the region.
  delivery_arns = "arn:aws:logs:*:*:delivery*"
  # Route 53 evaluates no resource tags, so hosted zones stay fenced except the gate test zone (test-domain.tf), whose
  # records only the service role may change; workloads keep the full fence.
  service_role_unfenced = concat([aws_secretsmanager_secret.idp_client.arn, local.delivery_arns], local.untaggable_arns, aws_route53_zone.gate_test[*].arn)
  # The service role keeps account-wide metadata reads. The workload boundary
  # cannot repeat that list and stay inside the managed-policy quota, so its
  # copy exempts allocation calls, named gate buckets, Cognito domain description
  # and the lookup Lambda's four network metadata calls, which have no resource tags.
  service_role_ownership_deny = {
    Sid = "DenyNonGateChanges", Effect = "Deny", NotResource = local.service_role_unfenced
    # A stack's customer-managed policy (BatchSubmitPolicy) takes no tags, so its lifecycle is fenced by name in
    # main.tf workload_policies instead. iam:*tePolicy* is exactly Create/DeletePolicy and Create/DeletePolicyVersion
    # (not PutRolePolicy or DeleteRolePolicy), shortened for the inline quota; the policy reads are metadata.
    # A restore drill stack creates its database from a gate AWS Backup snapshot. The new instance has no tags
    # when RDS authorizes the restore, like rds:CreateDBInstance. restored_snapshot_denies (attached as
    # HonuaGateCloudFormationRestores) fence the source snapshot and the new instance's name and subnet group; the
    # RDS creation tag deny fences its tags.
    # cloudfront:GetVpcOrigin returns only origin name, ALB ARN and ports (no secrets/content). Once CloudFront
    # finishes deleting a VPC origin, the absent origin has no tags, so DenyNonGateChanges would return AccessDenied
    # instead of EntityNotFound when AWS::CloudFront::VpcOrigin polls teardown completion.
    # FIS templates and nested stacks have no tags when their create is authorized; HonuaGateCloudFormationChaos
    # (fis.tf) fences both instead.
    NotAction = concat(local.metadata_read_actions, ["s3:*", "ssm:*", "cognito-idp:TagResource", "cloudfront:GetVpcOrigin", "logs:*LogDelivery", "backup-storage:MountCapsule", "iam:*tePolicy*", "fis:*", "cloudformation:*", local.snapshot_restore_action], local.shared_creation_actions, local.untaggable_creates, local.creation_tag_actions, local.named_teardown_actions, local.temporary_subnet_cleanup_actions)
    # An HTTPS listener makes ACM grant ELB use of the AWS-managed aws/acm key as the caller, a function with
    # environment variables makes Lambda encrypt them with aws/lambda, and a secret without KmsKeyId makes Secrets
    # Manager encrypt it with aws/secretsmanager; none of these keys can carry HonuaGate=true. kms:ViaService only
    # ever carries AWS service endpoints (acm.<region>.amazonaws.com).
    Condition = merge(local.ownership_condition, { StringNotLike = { "kms:ViaService" = concat(["acm.*"], [for service in local.managed_key_services : "${service}.*"]) } })
  }
  # Lambda and Secrets Manager, unlike ACM, let a template choose the key (KmsKeyArn, KmsKeyId), so their exemptions
  # above are pinned here: through each, the service role may use only that service's AWS-managed key, named by ARN
  # because the request always carries the resource, or a key tagged HonuaGate=true.
  managed_key_services = { LambdaManagedOrGateKeys = "lambda", SecretsManagerManagedOrGateKeys = "secretsmanager" }
  managed_key_denies = [for sid, service in local.managed_key_services : {
    Sid = sid, Effect = "Deny", Action = "kms:*", NotResource = one([for alias in data.aws_kms_alias.managed : alias.target_key_arn if alias.name == "alias/aws/${service}"])
    Condition = {
      StringLike              = { "kms:ViaService" = "${service}.*" }
      StringNotEqualsIfExists = { "aws:ResourceTag/HonuaGate" = "true" }
    }
  }]
  # CloudFront access logs (standard logging v2). Delivery resources are outside the ownership deny (delivery_arns), so
  # these denies fence them. Creates must carry the stack's HonuaGate=true request tag, a destination may only point at
  # a gate vended-log group, and every call that names a source or destination must name a Launch Stack one
  # (honua-<stack GUID>-edge) in this account, so a delivery cannot link another account's destination. Delivery IDs are
  # random, so deliveries are fenced only through their source and destination, and destination policies stay denied.
  # A source or destination named like a Launch Stack's but owned by a non-gate stack is not protected (README).
  delivery_creation_actions = ["logs:PutDeliverySource", "logs:PutDeliveryDestination", "logs:CreateDelivery"]
  delivery_names            = [for kind in ["source", "destination"] : "arn:aws:logs:us-east-1:${var.member_account_id}:delivery-${kind}:honua-*-edge"]
  delivery_denies = [{
    Sid       = "DeliveryCreationTags", Effect = "Deny", Action = local.delivery_creation_actions, Resource = "*"
    Condition = { StringNotEqualsIfExists = { "aws:RequestTag/HonuaGate" = "true" } }
    }, {
    Sid = "DeliveryDestinationTargets", Effect = "Deny", Action = "logs:PutDeliveryDestination", Resource = "*"
    Condition = { StringNotLike = {
      "logs:DeliveryDestinationResourceArn" = "arn:aws:logs:us-east-1:${var.member_account_id}:log-group:/aws/vendedlogs/honua/honua-gate-*"
    } }
    }, {
    Sid         = "DeliveryNames", Effect = "Deny"
    Action      = ["logs:*DeliverySource", "logs:*DeliveryDestination", "logs:DeleteDeliveryDestinationPolicy", "logs:GetDeliveryDestinationPolicy", "logs:CreateDelivery", "logs:UpdateDeliveryConfiguration"]
    NotResource = concat(local.delivery_names, ["arn:aws:logs:us-east-1:${var.member_account_id}:delivery:*"])
    }, {
    Sid = "DeliveryDestinationPolicies", Effect = "Deny", Action = "logs:PutDeliveryDestinationPolicy", Resource = "*"
  }]
  # Alias tags are unavailable; failed-create rules and log groups whose first tag failed may lack ownership
  # tags. Only the service role may remove these resources; name fences still reject foreign resources.
  # Log groups share the first-tag name fence, so every gate log group a stack creates stays deletable.
  named_teardown_actions = ["events:RemoveTargets", "events:DeleteRule", "kms:DeleteAlias", "logs:DeleteLogGroup", "cloudtrail:DeleteTrail"]
  named_teardown_deny = {
    Sid = "NamedTeardownFence", Effect = "Deny", Action = [for action in local.named_teardown_actions : action if action != "cloudtrail:DeleteTrail"]
    NotResource = concat([
      "arn:aws:events:us-east-1:${var.member_account_id}:rule/honua-gate-*",
      "arn:aws:kms:us-east-1:${var.member_account_id}:alias/honua-gate-*",
      "arn:aws:kms:us-east-1:${var.member_account_id}:key/*"
    ], [for arn in local.named_tag_targets["logs:TagResource"] : arn if strcontains(arn, ":log-group:")])
  }
  # A failed create rolls back a protection trail that was never created; it has no tags, so the
  # ownership deny would refuse the delete. DeleteTrail is therefore exempt from that deny and fenced here:
  # a trail tagged by a non-gate stack is refused, and outside the Launch Stack's protection-trail name
  # the usual ownership rule applies unchanged. Tagged gate trails of any name stay deletable. A hand-made untagged
  # trail with the protection name is not protected (README).
  foreign_trail_deny = {
    Sid = "TrailTeardownFence", Effect = "Deny", Action = "cloudtrail:DeleteTrail", Resource = "*"
    Condition = {
      Null          = { "aws:ResourceTag/aws:cloudformation:stack-name" = "false" }
      StringNotLike = { "aws:ResourceTag/aws:cloudformation:stack-name" = "honua-gate-*" }
    }
  }
  trail_teardown_denies = [local.foreign_trail_deny, {
    Sid         = "UntaggedTrailNames", Effect = "Deny", Action = "cloudtrail:DeleteTrail"
    NotResource = local.protection_trail_arn
    Condition   = local.ownership_condition
  }]
  # DeleteAlias authorizes both alias and key. Alias names supply the name fence;
  # the backing key must independently carry the gate ownership tag.
  alias_teardown_key_deny = {
    Sid       = "AliasTeardownKeys", Effect = "Deny", Action = "kms:DeleteAlias"
    Resource  = "arn:aws:kms:us-east-1:${var.member_account_id}:key/*"
    Condition = { StringNotEqualsIfExists = { "aws:ResourceTag/HonuaGate" = "true" } }
  }
  # The gate server repository is Terraform-owned, so it has no stack tag; the
  # boundary allows only pulls on ECR, and registry login (ecr:GetAuth*, exactly
  # GetAuthorizationToken) has no resource. The region wildcard saves quota; the
  # region deny already confines ECR to us-east-1.
  # ECS tasks launched by a gate service do not inherit CloudFormation stack
  # tags; exempting only task/honua-gate-* lets a qualification task describe
  # its own task (QualificationWedgeDiscovery) while keeping non-gate ECS tasks
  # fenced. The region/account wildcards save quota (region_controls confines
  # ECS to us-east-1 and workload policies scope to the stack cluster).
  gate_ecs_tasks_arn = "arn:aws:ecs:*:*:task/honua-gate-*"
  boundary_ownership_deny = {
    Sid = "DenyNonGateChanges", Effect = "Deny", NotResource = [aws_secretsmanager_secret.idp_client.arn, local.boundary_repository_arn, local.guardduty_agent_repository_arn, local.backup_managed_rule_arn, local.gate_ecs_tasks_arn]
    # The boundary allows no IAM creates or Cognito pool creates, so exempting iam:CreateRole,
    # iam:CreateServiceLinkedRole or cognito-idp:CreateUserPool here would grant nothing; leaving them out
    # keeps the managed policy within its 6,144-character quota.
    # backup:Describe*Job is exactly DescribeBackupJob, DescribeCopyJob, DescribeReportJob, DescribeRestoreJob and
    # DescribeScanJob: job status with no resource or tag scope, which a restore drill runner polls.
    # guardduty:ListD* is exactly ListDetectors (the Launch Stack detector lookup), shortened for that quota.
    # ec2:DescribeM*, DescribeAv*, DescribeSu*, DescribeR* and DescribeVpc* cover the lookup Lambda's
    # DescribeManagedPrefixLists, DescribeAvailabilityZones, DescribeSubnets, DescribeRouteTables (the S3 gateway
    # joins a reused VPC's task route tables), DescribeVpcs and DescribeVpcEndpoints, shortened for the quota;
    # DescribeR* also matches Regions, ReservedInstances*, ReplaceRootVolumeTasks and RouteServer*, and DescribeVpc*
    # the VPC attribute, peering and endpoint-service reads; all are metadata, none of the content reads in
    # content-reads.tf.
    # The server finds, polls, cancels and terminates its Batch jobs. ListJobs and DescribeJobs have no resource,
    # and jobs carry only honua:stack, so all four are exempt; boundary_job_stop_deny fences the stops to gate jobs.
    # PutMetricData has no resource, so the ownership tags never match it; the operations and watchdog heartbeats
    # need it. The template's role policies fence it to their Honua/Operations and Honua/Watchdog namespaces.
    # GetMetricData has no resource either; an S3 backup job, run as the backup role, failed with "Unable to perform
    # cloudwatch:GetMetricData" (21 Nov). cloudwatch:??tMetricData matches only these two (README accepts the reads).
    # cloudfront:GetVpcOrigin returns only origin name, ALB ARN and ports (no secrets/content). During stack teardown
    # VpcOriginDeletionFunction polls GetVpcOrigin until CloudFront returns EntityNotFound; once deleted, the origin
    # has no tags, so DenyNonGateChanges would otherwise return AccessDenied instead of EntityNotFound. Only workload
    # roles whose own identity policy allows GetVpcOrigin can call it; deletes, updates and other reads stay fenced.
    # ecs:ListTasks, elasticloadbalancing:DescribeTargetHealth and backup:ListBackupJobs accept only Resource "*" with
    # no resource-tag context. The Watchdog and server task roles need them for live health facts and operations status;
    # their identity policies scope ecs:ListTasks to the stack cluster. Service-role-only creation calls never used by
    # workloads are excluded to stay inside the 6,144-character managed-policy quota.
    NotAction = concat(["s3:*", "ssm:*", "cognito-idp:DescribeUserPoolDomain", "cognito-idp:TagResource", "cloudfront:GetVpcOrigin", "ecr:GetAuth*", "ec2:DescribeM*", "ec2:DescribeAv*", "ec2:DescribeSu*", "ec2:DescribeR*", "ec2:DescribeVpc*", "ecs:ListTasks", "elasticloadbalancing:DescribeTargetHealth", "guardduty:ListD*", "backup:Describe*Job", "backup:ListBackupJobs", "batch:ListJobs", "batch:DescribeJobs", "batch:CancelJob", "batch:TerminateJob", "cloudwatch:??tMetricData", "events:ListRules"], local.backup_snapshot_actions, local.workload_config_actions, [for action in local.shared_creation_actions : action if !startswith(action, "iam:Create") && !contains(["cognito-idp:CreateUserPool", "cloudwatch:PutCompositeAlarm", "cloudfront:CreateDistributionWithTags", "cloudfront:CreateOriginAccessControl", "elasticloadbalancing:CreateLoadBalancer", "elasticloadbalancing:CreateTargetGroup"], action)])
    # Secrets Manager decrypts with its AWS-managed key for callers already allowed to read the secret;
    # kms:ViaService only ever carries AWS service endpoints (secretsmanager.<region>.amazonaws.com).
    Condition = merge(local.ownership_condition, { StringNotLike = { "kms:ViaService" = "secretsmanager.*" } })
  }
  # Only metadata exceptions need a separate content deny; all other content
  # APIs are already fenced by DenyNonGateChanges. Fully denied metadata
  # families are also omitted from its exceptions to fit the inline quota.
  shared_controls = [for control in [
    {
      Sid = "DenyOtherBuckets", Effect = "Deny", Action = "s3:*"
      # The wildcard also matches every object in those buckets.
      NotResource = ["arn:aws:s3:::honua-gate-*"]
    },
    {
      Sid      = "DenyState", Effect = "Deny", Action = "s3:*"
      Resource = flatten([for bucket in sort(tolist(var.protected_state_buckets)) : ["arn:aws:s3:::${bucket}", "arn:aws:s3:::${bucket}/*"]])
    },
    {
      # Only a gate stack's watchdog state and mode parameters are reachable.
      # PutParameter creates and updates in one call, so the name fences it.
      Sid         = "DenyPrivateParameters", Effect = "Deny", Action = "ssm:*"
      NotResource = local.watchdog_parameters
    },
    {
      Sid = "DenyNonGateContentReads", Effect = "Deny", NotResource = [aws_secretsmanager_secret.idp_client.arn]
      Action = [for action in local.shared_content_read_actions : action if anytrue([
        for pattern in local.metadata_read_actions : can(regex("^${replace(pattern, "*", ".*")}$", action))
      ])]
      Condition = { StringNotLikeIfExists = { "aws:ResourceTag/aws:cloudformation:stack-name" = "honua-gate-*" } }
    },
    {
      # CreateUserPool requires tagging before a pool has ownership tags. Only
      # CloudFormation can supply the reserved creation tag used by this fence.
      Sid = "PoolTags", Effect = "Deny", Action = "cognito-idp:TagResource", Resource = "*"
      Condition = { StringNotLikeIfExists = {
        "aws:ResourceTag/aws:cloudformation:stack-name" = "honua-gate-*"
        "aws:RequestTag/aws:cloudformation:stack-name"  = "honua-gate-*"
      } }
    }
  ] : control if var.shared_account]
  # The ownership NotAction deny already covers every content-read action.
  # Keep the explicit content list only in the metadata-reading service policy
  # to avoid duplicating it inside the 6,144-character managed boundary.
  # The boundary allows SSM only on watchdog parameters, so it needs no
  # separate SSM deny either; that also keeps it inside the managed quota.
  # Jobs are tagged honua:stack=<stack name> at submit (the template requires it), and the boundary
  # denies batch:TagResource on every existing job, so only gate jobs can be stopped. The value matches
  # any gate stack: one gate's server can stop another gate's job if it knows the job ID.
  # AWS Backup takes a stack database backup as the stack's backup role (a workload role): it looks up its
  # snapshot:awsbackup:job-* ID before creating it, so neither call can name a tagged resource and the ownership
  # deny refused both (live 21 Nov). DescribeDBSnapshots is metadata (identifiers, source instance, key ID, master
  # user name, size). CreateDBSnapshot leaves the ownership deny like the other creates; boundary_snapshot_denies
  # keep its source a gate database, so only gate data can ever carry HonuaGate=true, which the restore fence
  # (restored_snapshot_denies) trusts, and allow only AWS Backup's awsbackup:job-* names, so workloads cannot
  # fill the account's manual snapshot quota with snapshots of their own.
  backup_snapshot_actions = ["rds:DescribeDBSnapshots", "rds:CreateDBSnapshot"]
  # The database ARN's region and account are wildcards for quota: a wider Resource only denies more, and in the
  # NotResource the region deny keeps RDS in us-east-1 and no call snapshots another account's database.
  boundary_snapshot_denies = [{
    Effect    = "Deny", Action = "rds:CreateDBSnapshot", Resource = "arn:aws:rds:*:*:db:*"
    Condition = local.ownership_condition
    }, {
    Effect      = "Deny", Action = "rds:CreateDBSnapshot"
    NotResource = ["arn:aws:rds:*:*:db:*", "arn:aws:rds:us-east-1:${var.member_account_id}:snapshot:awsbackup:*"]
  }]
  # A files-bucket (S3) backup job, run as the stack's backup role, lists rules account-wide and then creates
  # AWS Backup's own managed EventBridge rule; CloudTrail showed the boundary refusing ListRules, DescribeRule and
  # PutRule (21 Nov). That rule has neither gate tags nor a gate name, so its ARN leaves the ownership deny and the
  # name fence, and ListRules (names and patterns, no resource) leaves the ownership deny. The backup role's AWS
  # managed policy allows only rule calls on that ARN. No action deny narrows it further: PutRule and DeleteRule,
  # which a job needs, already let a caller rewrite or remove the rule, and the boundary has no quota left.
  # The region and account wildcards save quota, as for the GuardDuty agent repository: the region deny keeps
  # EventBridge in us-east-1, and another account's rules stay behind that account's own policies.
  backup_managed_rule_arn = "arn:aws:events:*:*:rule/AwsBackupManagedRule*"
  boundary_job_stop_deny = {
    Effect    = "Deny", Action = ["batch:CancelJob", "batch:TerminateJob"], Resource = "*"
    Condition = { StringNotLike = { "aws:ResourceTag/honua:stack" = "honua-gate-*" } }
  }
  # DenyOtherBuckets already denies every bucket outside honua-gate-*, so the boundary repeats only the
  # state buckets inside that prefix (none when the prefix is reserved, see README). One trailing wildcard
  # covers the bucket and its objects within the quota; it also denies longer bucket names, which fails closed.
  boundary_state_buckets = [for bucket in sort(tolist(var.protected_state_buckets)) : bucket if startswith(bucket, "honua-gate-")]
  boundary_state_deny = [for bucket in [local.boundary_state_buckets] : {
    Sid      = "DenyState", Effect = "Deny", Action = "s3:*"
    Resource = [for name in bucket : "arn:aws:s3:::${name}*"]
  } if length(bucket) > 0]
  boundary_shared_denies = concat([for control in local.shared_controls : control if !contains(["DenyNonGateContentReads", "DenyPrivateParameters", "DenyState"], control.Sid)], local.boundary_state_deny, local.idp_secret_controls, var.shared_account ? [local.boundary_ownership_deny] : [], var.shared_account ? [local.boundary_job_stop_deny] : [], [for statement in local.boundary_snapshot_denies : statement if var.shared_account])
  # CloudFormation reads listeners, rules, ECS task definitions and Batch job definitions to create them;
  # none of these APIs accepts a resource or tag scope. Task and task-set reads stay denied.
  service_role_content_reads = ["elasticloadbalancing:DescribeListeners", "elasticloadbalancing:DescribeRules", "ecs:DescribeTask*", "batch:DescribeJobD*"]
  service_role_shared_controls = [for control in local.shared_controls : try(control.Sid, "") == "DenyNonGateContentReads" ? merge(control, {
    Action      = concat([for action in control.Action : action if !contains(local.service_role_content_reads, action)], ["ecs:DescribeTasks", "ecs:DescribeTaskSets"])
    NotResource = concat(control.NotResource, aws_route53_zone.gate_test[*].arn)
  }) : control]
  service_role_shared_denies = concat(local.service_role_shared_controls, local.idp_secret_controls, var.shared_account ? [local.service_role_ownership_deny] : [])
  # PutRule, PutTargets, PutMetricAlarm, PutCompositeAlarm and ModifyBudget are
  # create and update in one API, so a missing stack tag cannot gate them.
  # Names do. The reaper schedule and shared budget match the gate prefix and
  # need their own denies.
  launch_name_denies = [
    {
      Sid    = "NameFence", Effect = "Deny"
      Action = ["events:PutRule", "events:PutTargets", "cloudwatch:Put*Alarm", "budgets:ModifyBudget"]
      NotResource = [
        "arn:aws:events:us-east-1:${var.member_account_id}:rule/honua-gate-*",
        "arn:aws:cloudwatch:us-east-1:${var.member_account_id}:alarm:honua-gate-*",
        "arn:aws:budgets::${var.member_account_id}:budget/honua-gate-*"
      ]
    },
    {
      Sid      = "ReaperRule", Effect = "Deny", Action = "events:*"
      Resource = "arn:aws:events:us-east-1:${var.member_account_id}:rule/honua-gate-nightly-reaper"
    },
    {
      Sid      = "DenySharedBudget", Effect = "Deny", Action = "budgets:*"
      Resource = "arn:aws:budgets::${var.member_account_id}:budget/honua-gate-shared-monthly"
    }
  ]
  # CloudWatch also authorizes the CloudFormation composite-alarm create against the literal alarm:* (seen
  # live). The IAM variable $${*} matches only that asterisk. If CloudWatch evaluates PutCompositeAlarm only
  # against alarm:*, the service role can create or overwrite any composite alarm in the account (README).
  # Service role only: workloads create no composite alarms and the boundary has no room.
  boundary_launch_name_denies = [for deny in local.launch_name_denies : deny.Sid == "NameFence" ? merge(deny, {
    NotResource = concat(deny.NotResource, [local.backup_managed_rule_arn])
  }) : deny]
  service_role_launch_name_denies = [for deny in local.launch_name_denies : deny.Sid == "NameFence" ? merge(deny, {
    NotResource = concat(deny.NotResource, ["arn:aws:cloudwatch:us-east-1:${var.member_account_id}:alarm:$${*}"])
  }) : deny]
}

resource "aws_budgets_budget" "shared" {
  count        = var.shared_account ? 1 : 0
  name         = "honua-gate-shared-monthly"
  budget_type  = "COST"
  limit_amount = "300"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"
  cost_filter {
    name   = "TagKeyValue"
    values = ["user:HonuaGate$true"]
  }
  notification {
    comparison_operator        = "GREATER_THAN"
    notification_type          = "ACTUAL"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    subscriber_email_addresses = [var.budget_alert_email]
  }
}

# The account's AWS-managed Lambda and Secrets Manager keys (see managed_key_denies), read at plan time. KMS creates
# a key on this read if its service has not yet.
data "aws_kms_alias" "managed" {
  for_each = var.shared_account ? toset(values(local.managed_key_services)) : toset([])
  name     = "alias/aws/${each.key}"
}
