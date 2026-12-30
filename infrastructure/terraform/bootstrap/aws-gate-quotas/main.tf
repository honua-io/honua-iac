# The limits of the gate account that decide how many release-gate installs can live side by side.
# Applying this files a Service Quotas increase request; AWS may hold it for review. The request's
# status is in the `nat_gateways_per_availability_zone` output and in the Service Quotas console.

resource "aws_servicequotas_service_quota" "nat_gateways_per_availability_zone" {
  service_code = "vpc"
  quota_code   = "L-FE5A380F"
  value        = var.nat_gateways_per_availability_zone
}

output "nat_gateways_per_availability_zone" {
  description = "Requested value and request status of the NAT gateway quota."
  value = {
    requested = aws_servicequotas_service_quota.nat_gateways_per_availability_zone.value
    status    = try(aws_servicequotas_service_quota.nat_gateways_per_availability_zone.request_status, null)
  }
}
