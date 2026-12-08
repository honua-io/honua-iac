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
