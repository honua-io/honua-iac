# Workload identity for the Honua server pods and the GP Kubernetes Job pods.
#
# Two IAM roles, both named under local.name (the release account's guardrail
# only admits roles in the cell's own name prefix):
#   * server — the chart's server service account; resolves the
#     aws:secretsmanager: references in honua_server_environment.
#   * gp-job — the service account GP Jobs run as
#     (ControlPlane:Kubernetes:DefaultServiceAccount). The worker resolves only
#     the database and optional Redis references: the chart scopes
#     the worker environment to them (honua-helm#110,
#     geoprocessing.kubernetesJobs.environmentScope=worker). The admin password
#     and audit-chain key stay with the server unless
#     gp_job_reads_server_secrets is true. Standalone GDAL instead receives
#     its connection string from a Kubernetes Secret.
#
# pod_identity (default): EKS Pod Identity associations, made through the EKS
# API — no IAM OIDC provider, no service-account annotation. irsa: the cluster's
# OIDC provider (created by the EKS module) trusted per service account; the
# chart must annotate the service accounts with *_service_account_annotations.
#
# Neither path creates Kubernetes objects: the chart owns the service accounts
# (and the Job RBAC); an association may name a service account before it exists.

locals {
  gp_job_namespace = var.gp_job_namespace != "" ? var.gp_job_namespace : var.kubernetes_namespace

  workload_service_accounts = {
    server = {
      role_name       = "${local.name}-server"
      namespace       = var.kubernetes_namespace
      service_account = var.server_service_account_name
    }
    gp-job = {
      role_name       = "${local.name}-gp-job"
      namespace       = local.gp_job_namespace
      service_account = var.gp_job_service_account_name
    }
  }

  # honua-server resolves every aws:secretsmanager: security reference in its
  # environment at process start, before any job code runs, so a reference the
  # worker role cannot read fails the pod (honua-release#1059: S10 workers exited
  # 139 on AuditLog:ChainVerification:Key when a chart before honua-helm#110
  # imported the server's whole environment). A chart with honua-helm#110 gives
  # the worker the database and optional Redis references. Set
  # gp_job_reads_server_secrets for environmentScope=server.
  audit_chain_key_secret_arns = var.audit_chain_key_secret_arn != "" ? [var.audit_chain_key_secret_arn] : []

  server_secret_arns = concat(
    [
      aws_secretsmanager_secret.db_connection.arn,
      aws_secretsmanager_secret.admin_password.arn,
    ],
    aws_secretsmanager_secret.redis_connection[*].arn,
    local.audit_chain_key_secret_arns,
  )

  gp_job_secret_arns = var.gp_job_reads_server_secrets ? local.server_secret_arns : concat(
    [
      aws_secretsmanager_secret.db_connection.arn,
    ],
    aws_secretsmanager_secret.redis_connection[*].arn,
  )

  workload_secret_arns = {
    server = local.server_secret_arns
    gp-job = local.gp_job_secret_arns
  }

  server_kms_key_arns = distinct(concat(
    var.secrets_kms_key_arn != "" ? [var.secrets_kms_key_arn] : [],
    var.audit_chain_key_secret_arn != "" && var.audit_chain_key_secret_kms_key_arn != "" ? [var.audit_chain_key_secret_kms_key_arn] : [],
  ))

  gp_job_kms_key_arns = var.gp_job_reads_server_secrets ? local.server_kms_key_arns : (var.secrets_kms_key_arn != "" ? [var.secrets_kms_key_arn] : [])

  workload_kms_key_arns = {
    server = local.server_kms_key_arns
    gp-job = local.gp_job_kms_key_arns
  }

  pod_identity_trust_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "EksPodIdentity"
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
      }
    }]
  })

  irsa_trust_policies = {
    for key, workload in local.workload_service_accounts : key => jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Sid       = "EksIrsa"
        Effect    = "Allow"
        Principal = { Federated = module.eks.oidc_provider_arn }
        Action    = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "${module.eks.oidc_provider}:sub" = "system:serviceaccount:${workload.namespace}:${workload.service_account}"
            "${module.eks.oidc_provider}:aud" = "sts.amazonaws.com"
          }
        }
      }]
    })
  }

  workload_service_account_annotations = {
    for key, workload in local.workload_service_accounts : key => (
      local.irsa_enabled ? { "eks.amazonaws.com/role-arn" = aws_iam_role.workload[key].arn } : {}
    )
  }
}

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

resource "aws_iam_role" "workload" {
  for_each = local.workload_service_accounts

  name                 = each.value.role_name
  description          = "Honua ${each.key} pods on ${module.eks.cluster_name} (${each.value.namespace}/${each.value.service_account})"
  assume_role_policy   = local.irsa_enabled ? local.irsa_trust_policies[each.key] : local.pod_identity_trust_policy
  permissions_boundary = var.permissions_boundary_arn != "" ? var.permissions_boundary_arn : null
  tags                 = local.tags

  lifecycle {
    precondition {
      condition     = each.key != "gp-job" || each.value.service_account != var.server_service_account_name || each.value.namespace != var.kubernetes_namespace
      error_message = "GP jobs must use a different namespace or service account name from the Honua Server."
    }

    precondition {
      condition     = each.key != "gp-job" || var.gp_job_runtime_profile != "gdal" || can(regex("^[A-Za-z0-9][A-Za-z0-9._-]*(:[0-9]+)?(/[A-Za-z0-9._-]+)+@sha256:[0-9a-f]{64}$", var.gp_job_image))
      error_message = "gp_job_runtime_profile=gdal requires an explicit digest-pinned Honua.Worker.Gdal image as gp_job_image."
    }

    precondition {
      condition     = each.key != "gp-job" || var.gp_job_runtime_profile != "gdal" || var.gp_job_database_secret_ref != null
      error_message = "Standalone GDAL requires gp_job_database_secret_ref to provide the Kubernetes Secret name and data key."
    }
  }
}

resource "aws_iam_role_policy" "workload_secrets" {
  for_each = {
    for key, workload in local.workload_service_accounts : key => workload
    if key == "server" || var.gp_job_runtime_profile == "server"
  }

  name = "${each.value.role_name}-secrets"
  role = aws_iam_role.workload[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([{
      Sid      = "ReadHonuaRuntimeSecrets"
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
      Resource = local.workload_secret_arns[each.key]
      }], length(local.workload_kms_key_arns[each.key]) > 0 ? [{
      Sid      = "DecryptHonuaRuntimeSecrets"
      Effect   = "Allow"
      Action   = ["kms:Decrypt"]
      Resource = local.workload_kms_key_arns[each.key]
      Condition = {
        StringLike   = { "kms:ViaService" = "secretsmanager.*.amazonaws.com" }
        StringEquals = { "kms:EncryptionContext:SecretARN" = local.workload_secret_arns[each.key] }
      }
    }] : [])
  })
}

# Gated on the plan-known flag, not on the ARN, because callers pass a bucket ARN
# computed at apply time (same contract as aws-serverless gp_batch_data_bucket_*).
resource "aws_iam_role_policy" "workload_data_bucket" {
  for_each = var.gp_job_data_bucket_enabled ? local.workload_service_accounts : {}

  name = "${each.value.role_name}-gp-data"
  role = aws_iam_role.workload[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = ["${var.gp_job_data_bucket_arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [var.gp_job_data_bucket_arn]
      }
    ]
  })

  lifecycle {
    precondition {
      condition     = can(regex("^arn:aws[a-z-]*:s3:::[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.gp_job_data_bucket_arn))
      error_message = "gp_job_data_bucket_enabled requires gp_job_data_bucket_arn to be an S3 bucket ARN (arn:aws:s3:::<bucket>)."
    }
  }
}

resource "aws_eks_pod_identity_association" "workload" {
  for_each = local.pod_identity_enabled ? local.workload_service_accounts : {}

  cluster_name    = module.eks.cluster_name
  namespace       = each.value.namespace
  service_account = each.value.service_account
  role_arn        = aws_iam_role.workload[each.key].arn
  tags            = local.tags

  # The agent add-on must be running before a pod can exchange its token.
  depends_on = [module.eks]
}
