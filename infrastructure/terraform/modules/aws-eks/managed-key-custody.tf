variable "managed_key_custody" {
  description = "Immutable ARNs of retained AWS KMS symmetric keys for the operation key ring and saved connection secrets."
  type = object({
    key_ring_key_arn   = string
    connection_key_arn = string
  })
  nullable = false
}

module "managed_key_custody" {
  source = "../aws-managed-key-custody"
  keys   = var.managed_key_custody
}

locals {
  managed_key_custody_environment = {
    Operations__SecretChannel__KeyRingProvider        = "AwsKms"
    Operations__SecretChannel__AwsKmsKeyArn           = module.managed_key_custody.keys.key_ring_key_arn
    Operations__SecretChannel__AwsKmsConnectionKeyArn = module.managed_key_custody.keys.connection_key_arn
  }

  managed_key_ring_purpose = "Honua.Server.DataProtectionKeyRing.v1"
  managed_key_custody_resources = {
    (local.managed_key_ring_purpose)  = module.managed_key_custody.keys.key_ring_key_arn
    "Honua.Server.SavedConnection.v1" = module.managed_key_custody.keys.connection_key_arn
  }

  managed_key_custody_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [for purpose, arn in local.managed_key_custody_resources : {
      Effect    = "Allow"
      Action    = ["kms:Encrypt", "kms:Decrypt"]
      Resource  = [arn]
      Condition = { StringEquals = { "kms:EncryptionContext:HonuaPurpose" = purpose } }
    }]
  })

  managed_key_ring_reader_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = ["kms:Decrypt"]
      Resource  = [module.managed_key_custody.keys.key_ring_key_arn]
      Condition = { StringEquals = { "kms:EncryptionContext:HonuaPurpose" = local.managed_key_ring_purpose } }
    }]
  })
}

resource "aws_iam_role_policy" "managed_key_custody" {
  for_each = local.workload_service_accounts

  name   = "${each.value.role_name}-managed-key-custody"
  role   = aws_iam_role.workload[each.key].id
  policy = each.key == "gp-job" && var.gp_job_runtime_profile == "gdal" ? local.managed_key_ring_reader_policy : local.managed_key_custody_policy
}

output "chart_managed_keys" {
  description = "Set this as security.managedKeys in the Helm chart."
  value = {
    provider = "AwsKms"
    aws = {
      keyRingKeyArn    = module.managed_key_custody.keys.key_ring_key_arn
      connectionKeyArn = module.managed_key_custody.keys.connection_key_arn
    }
  }
}
