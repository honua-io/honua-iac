variable "keys" {
  description = "Retained AWS KMS key ARNs for the operation key ring and saved connections. Null grants no access."
  type = object({
    key_ring_key_arn   = string
    connection_key_arn = string
  })

  validation {
    # AWS KMS multi-Region replicas share key material under the same key ID.
    condition = var.keys == null ? true : try(
      alltrue([for arn in values(var.keys) : can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|mrk-[0-9a-fA-F]{32})$", arn))]) &&
      length(distinct([for arn in values(var.keys) : replace(lower(arn), "/:kms:[^:]+:([0-9]{12}:key/mrk-)/", ":kms:$1")])) == 2,
      false,
    )
    error_message = "Managed key custody requires two distinct immutable KMS key ARNs. Regional replicas of a multi-Region key share key material."
  }
}

output "keys" {
  description = "Validated retained KMS key ARNs by purpose."
  value       = var.keys
}
