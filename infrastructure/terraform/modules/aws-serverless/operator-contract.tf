locals {
  # Publish the same secret references in deployment and operations contracts.
  # A runtime connection can go through RDS Proxy even when migrations do not.
  operator_contract_secret_refs = { for name, arn in {
    admin_password                   = aws_secretsmanager_secret.admin_password.arn
    connection_encryption_master_key = aws_secretsmanager_secret.master_key.arn
    db_connection                    = local.runtime_connection_secret.arn
    redis_connection                 = nonsensitive(local.redis_connection_secret_arn)
    operation_key_ring_certificate   = local.operation_key_ring_certificate_secret_arn
    audit_chain_key                  = one(local.audit_chain_key_secret_arns)
    pro_license                      = local.pro_license_effective_secret_arn
    pro_license_trust                = local.pro_license_trusted_keys_secret_arn
  } : name => arn if arn != null }

  operator_contract_secret_kms_keys = {
    operation_key_ring_certificate = var.operation_key_ring_certificate_secret_kms_key_arn == "" ? null : var.operation_key_ring_certificate_secret_kms_key_arn
    audit_chain_key                = one(local.audit_chain_key_kms_key_arns)
  }

  operator_contract_operator_secrets = toset(concat(
    ["operation_key_ring_certificate", "audit_chain_key", "pro_license_trust"],
    nonsensitive(local.pro_license_manage_version) ? [] : ["pro_license"]
  ))

  operator_contract_secret_registry = { for name, arn in local.operator_contract_secret_refs : name => {
    # The v1 registry has no dedicated kinds for the license or its trust map.
    kind        = contains(["pro_license", "pro_license_trust"], name) ? "other" : name
    provider    = "aws-secretsmanager"
    id          = arn
    kms_key_ref = lookup(local.operator_contract_secret_kms_keys, name, null)
    managed_by  = contains(local.operator_contract_operator_secrets, name) ? "operator" : "honua-iac"
  } }
}

# Non-secret facts for the customer-facing operator-contract producer. Derive
# routing and ownership from the same resources/locals used by the runtime.
output "operator_contract_facts" {
  description = "Non-secret applied Lambda dependency facts for the operator contract; not a verified installation receipt."
  value = {
    workload_identity = aws_lambda_function.this.role
    resource_group    = local.name
    tags              = local.tags
    log_group         = aws_cloudwatch_log_group.lambda.name
    metrics_namespace = "Honua/${local.name}"
    # Declassify only the presence/ownership booleans, never connection values.
    database_managed  = !nonsensitive(local.db_use_existing)
    database_kind     = nonsensitive(local.db_use_existing) ? "postgres" : "aws-rds-postgres"
    database_endpoint = nonsensitive(local.rds_proxy_enabled ? aws_db_proxy.this[0].endpoint : local.db_endpoint)
    cache_kind        = nonsensitive(local.redis_create) ? "aws-elasticache-redis" : "redis"
    secret_refs       = local.operator_contract_secret_refs
    secret_registry   = local.operator_contract_secret_registry
    object_storage = {
      kind    = local.file_storage_shared ? "aws-s3" : null
      enabled = local.file_storage_shared
      bucket  = local.file_storage_shared ? var.file_storage_aws_s3_bucket_name : null
      prefix  = local.file_storage_shared ? var.file_storage_aws_s3_key_prefix : null
    }
  }
}
