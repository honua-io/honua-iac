variables {
  keys = {
    key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/mrk-0123456789abcdef0123456789abcdef"
    connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/mrk-1123456789abcdef0123456789abcdef"
  }
}

run "retained_distinct_keys_pass_through" {
  command = plan

  assert {
    condition     = output.keys == var.keys
    error_message = "Approved immutable key identifiers must pass through unchanged."
  }
}

run "null_grants_no_access" {
  command = plan

  variables {
    keys = null
  }

  assert {
    condition     = output.keys == null
    error_message = "An unconfigured boundary must have no retained wrapping keys."
  }
}

run "regional_replicas_share_key_material" {
  command = plan

  variables {
    keys = {
      key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/mrk-0123456789abcdef0123456789abcdef"
      connection_key_arn = "arn:aws:kms:us-east-2:123456789012:key/mrk-0123456789ABCDEF0123456789ABCDEF"
    }
  }

  expect_failures = [var.keys]
}

run "identical_uuid_rejected" {
  command = plan

  variables {
    keys = {
      key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
    }
  }

  expect_failures = [var.keys]
}

run "alias_rejected" {
  command = plan

  variables {
    keys = {
      key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:alias/connection"
    }
  }

  expect_failures = [var.keys]
}

run "wildcard_rejected" {
  command = plan

  variables {
    keys = {
      key_ring_key_arn   = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000002"
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/*"
    }
  }

  expect_failures = [var.keys]
}

run "missing_key_rejected" {
  command = plan

  variables {
    keys = {
      key_ring_key_arn   = null
      connection_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000003"
    }
  }

  expect_failures = [var.keys]
}
