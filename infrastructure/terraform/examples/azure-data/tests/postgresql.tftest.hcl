mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id = "00000000-0000-0000-0000-000000000001"
      object_id = "00000000-0000-0000-0000-000000000002"
    }
  }
}
mock_provider "random" {}
mock_provider "null" {}
mock_provider "time" {}

variables {
  honua_admin_password = "fixture-password-for-planning"
}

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
