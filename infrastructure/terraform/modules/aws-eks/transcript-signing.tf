variable "transcript_signing" {
  description = "Studio transcript signer ID and immutable ARN of a dedicated AWS KMS ML_DSA_65 signing key."
  type = object({
    key_id  = string
    key_arn = string
  })
  default = null

  validation {
    condition = var.transcript_signing == null ? true : (
      can(regex("^[A-Za-z0-9._-]{1,128}$", var.transcript_signing.key_id)) &&
      can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|mrk-[0-9a-fA-F]{32})$", var.transcript_signing.key_arn))
    )
    error_message = "transcript_signing requires a nonempty safe key ID and an immutable AWS KMS key ARN."
  }
}

locals {
  transcript_signing_environment = var.transcript_signing == null ? {} : {
    StudioAiProxy__TranscriptSigning__KeyId  = var.transcript_signing.key_id
    StudioAiProxy__TranscriptSigning__KeyArn = var.transcript_signing.key_arn
  }
}

resource "aws_iam_role_policy" "transcript_signing" {
  count = var.transcript_signing == null ? 0 : 1
  name  = "${local.name}-server-transcript-signing"
  role  = aws_iam_role.workload["server"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["kms:GetPublicKey"]
        Resource = [var.transcript_signing.key_arn]
      },
      {
        Effect    = "Allow"
        Action    = ["kms:Sign"]
        Resource  = [var.transcript_signing.key_arn]
        Condition = { StringEquals = { "kms:SigningAlgorithm" = "ML_DSA_SHAKE_256" } }
      }
    ]
  })
}

output "transcript_signing_environment_rendered" {
  description = "Public signer identity and KMS key ARN for the Studio server."
  value       = local.transcript_signing_environment
}

output "chart_transcript_signing" {
  description = "Set this as security.transcriptSigning in the Helm chart, or null when transcript signing is disabled."
  value = var.transcript_signing == null ? null : {
    keyId  = var.transcript_signing.key_id
    keyArn = var.transcript_signing.key_arn
  }
}
