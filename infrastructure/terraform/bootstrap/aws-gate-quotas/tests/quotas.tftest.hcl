mock_provider "aws" {}

run "defaults_request_ten_nat_gateways_per_zone" {
  command = plan
  assert {
    condition = (
      aws_servicequotas_service_quota.nat_gateways_per_availability_zone.service_code == "vpc" &&
      aws_servicequotas_service_quota.nat_gateways_per_availability_zone.quota_code == "L-FE5A380F" &&
      aws_servicequotas_service_quota.nat_gateways_per_availability_zone.value == 10
    )
    error_message = "defaults must request 10 NAT gateways per Availability Zone"
  }
}

run "a_value_at_the_aws_default_is_refused" {
  command = plan
  variables {
    nat_gateways_per_availability_zone = 5
  }
  expect_failures = [var.nat_gateways_per_availability_zone]
}

run "a_fraction_is_refused" {
  command = plan
  variables {
    nat_gateways_per_availability_zone = 7.5
  }
  expect_failures = [var.nat_gateways_per_availability_zone]
}
