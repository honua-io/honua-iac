mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["us-east-1a", "us-east-1b", "us-east-1c"]
    }
  }
}
mock_provider "random" {}
mock_provider "null" {}

run "postgresql_data_stack" {
  command = plan
}

run "reject_retired_cache" {
  command = plan
  variables {
    redis_enabled = true
  }
  expect_failures = [var.redis_enabled]
}
