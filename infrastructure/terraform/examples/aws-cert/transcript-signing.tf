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
