variable "region" {
  description = "Region the gate installs run in."
  type        = string
  default     = "us-east-1"
}

variable "nat_gateways_per_availability_zone" {
  description = "NAT gateways that all installs of the account together may have in one Availability Zone."
  type        = number
  default     = 10
  validation {
    condition = (
      var.nat_gateways_per_availability_zone > 5 && var.nat_gateways_per_availability_zone <= 20 &&
      floor(var.nat_gateways_per_availability_zone) == var.nat_gateways_per_availability_zone
    )
    error_message = "nat_gateways_per_availability_zone must be a whole number above the AWS default of 5 and at most 20."
  }
}
