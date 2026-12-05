variable "managed_key_custody" {
  description = "Immutable ARNs of retained AWS KMS symmetric keys for the operation key ring and saved connection secrets."
  type = object({
    key_ring_key_arn   = string
    connection_key_arn = string
  })
  nullable = false

  validation {
    condition = (
      var.managed_key_custody.key_ring_key_arn != var.managed_key_custody.connection_key_arn &&
      alltrue([for arn in values(var.managed_key_custody) : can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|mrk-[0-9a-fA-F]{32})$", arn))])
    )
    error_message = "managed_key_custody requires two distinct immutable KMS key ARNs."
  }
}

locals {
  managed_key_custody_environment = {
    Operations__SecretChannel__KeyRingProvider        = "AwsKms"
    Operations__SecretChannel__AwsKmsKeyArn           = var.managed_key_custody.key_ring_key_arn
    Operations__SecretChannel__AwsKmsConnectionKeyArn = var.managed_key_custody.connection_key_arn
  }

  managed_key_ring_purpose = "Honua.Server.DataProtectionKeyRing.v1"
  managed_key_custody_resources = {
    (local.managed_key_ring_purpose)  = var.managed_key_custody.key_ring_key_arn
    "Honua.Server.SavedConnection.v1" = var.managed_key_custody.connection_key_arn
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
      Resource  = [var.managed_key_custody.key_ring_key_arn]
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
      keyRingKeyArn    = var.managed_key_custody.key_ring_key_arn
      connectionKeyArn = var.managed_key_custody.connection_key_arn
    }
  }
}
