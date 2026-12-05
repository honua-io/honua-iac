variable "managed_key_custody" {
  description = "Immutable ARNs of retained AWS KMS symmetric keys for the operation key ring and saved connection secrets."
  type = object({
    key_ring_key_arn   = string
    connection_key_arn = string
  })
  default = null

  validation {
    condition = var.managed_key_custody == null ? true : (
      var.managed_key_custody.key_ring_key_arn != var.managed_key_custody.connection_key_arn &&
      alltrue([for arn in values(var.managed_key_custody) : can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|mrk-[0-9a-fA-F]{32})$", arn))])
    )
    error_message = "managed_key_custody requires two distinct immutable KMS key ARNs."
  }
}

locals {
  managed_key_custody_environment = var.managed_key_custody == null ? {} : {
    Operations__SecretChannel__KeyRingProvider        = "AwsKms"
    Operations__SecretChannel__AwsKmsKeyArn           = var.managed_key_custody.key_ring_key_arn
    Operations__SecretChannel__AwsKmsConnectionKeyArn = var.managed_key_custody.connection_key_arn
  }

  managed_key_custody_resources = var.managed_key_custody == null ? {} : {
    "Honua.Server.DataProtectionKeyRing.v1" = var.managed_key_custody.key_ring_key_arn
    "Honua.Server.SavedConnection.v1"       = var.managed_key_custody.connection_key_arn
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
}

resource "terraform_data" "managed_key_custody_validation" {
  lifecycle {
    precondition {
      condition = var.managed_key_custody == null ? true : alltrue([for name in keys(var.additional_env) :
        !contains([
          "operations__secretchannel__keyringprovider",
          "operations__secretchannel__awskmskeyarn",
          "operations__secretchannel__awskmsconnectionkeyarn",
          "operations__secretchannel__keyringcertificatepkcs12",
          "security__connectionencryption__masterkey",
        ], lower(replace(name, ":", "__")))
      ])
      error_message = "Configure managed_key_custody through its typed inputs without overriding key provider or local key material via additional_env."
    }
  }
}

resource "aws_iam_role_policy" "managed_key_custody" {
  count  = var.managed_key_custody == null ? 0 : 1
  name   = "${local.name}-managed-key-custody"
  role   = aws_iam_role.lambda.id
  policy = local.managed_key_custody_policy
}

resource "aws_iam_role_policy" "managed_key_custody_events" {
  count  = var.managed_key_custody != null && local.control_plane_events_enabled ? 1 : 0
  name   = "${local.name}-managed-key-custody"
  role   = aws_iam_role.control_plane_events[0].id
  policy = local.managed_key_custody_policy
}

resource "aws_iam_role_policy" "managed_key_custody_batch" {
  count  = var.managed_key_custody != null && local.gp_batch_enabled ? 1 : 0
  name   = "${local.name}-managed-key-custody"
  role   = aws_iam_role.batch_job[0].id
  policy = local.managed_key_custody_policy
}

output "managed_key_custody_policy" {
  description = "Scoped KMS policy for runtime identities that clone the Honua Lambda configuration."
  value       = var.managed_key_custody == null ? null : local.managed_key_custody_policy
}
