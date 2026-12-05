variable "managed_key_custody" {
  description = "Immutable ARNs of retained AWS KMS symmetric keys for the operation key ring and saved connection secrets."
  type = object({
    key_ring_key_arn   = string
    connection_key_arn = string
  })
  nullable = false
}

output "chart_managed_keys" {
  description = "Set this as security.managedKeys in the Helm chart."
  value       = module.eks.chart_managed_keys
}
