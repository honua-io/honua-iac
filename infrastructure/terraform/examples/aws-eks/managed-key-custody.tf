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

output "chart_managed_keys" {
  description = "Set this as security.managedKeys in the Helm chart."
  value       = module.eks.chart_managed_keys
}
