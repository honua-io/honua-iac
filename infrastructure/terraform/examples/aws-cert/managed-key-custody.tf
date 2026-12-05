variable "managed_key_custody" {
  description = "Immutable ARNs of retained AWS KMS symmetric keys for the operation key ring and saved connection secrets."
  type = object({
    key_ring_key_arn   = string
    connection_key_arn = string
  })
  nullable = false
}

module "managed_key_custody" {
  source = "../../modules/aws-managed-key-custody"
  keys   = var.managed_key_custody
}
