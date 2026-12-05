mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

variables {
  deployment_name = "honua-test"
}

run "wrapping_keys_are_independent_and_retained" {
  command = plan

  assert {
    condition = toset(keys(aws_kms_key.wrapping)) == toset(["key-ring", "connections"]) && alltrue([
      for key in aws_kms_key.wrapping : key.customer_master_key_spec == "SYMMETRIC_DEFAULT" && key.key_usage == "ENCRYPT_DECRYPT" && key.enable_key_rotation
    ])
    error_message = "The operation key ring and saved connections require separate, rotating symmetric KMS keys."
  }

  assert {
    condition = one([
      for statement in data.aws_iam_policy_document.retained_key.statement :
      statement.effect == "Deny" && toset(statement.actions) == toset(["kms:DisableKey", "kms:ScheduleKeyDeletion"])
      if statement.sid == "RetainDependentBackups"
    ])
    error_message = "The key policy must protect historical backups from key disablement and scheduled deletion."
  }

  assert {
    condition     = length(aws_kms_key.transcript) == 0
    error_message = "A deployment opts in to transcript signing separately."
  }
}

run "transcript_keys_use_separate_signing_resources" {
  command = plan

  variables {
    transcript_key_ids = ["initial", "rotation-1"]
  }

  assert {
    condition = toset(keys(aws_kms_key.transcript)) == var.transcript_key_ids && alltrue([
      for key in aws_kms_key.transcript : key.customer_master_key_spec == "ML_DSA_65" && key.key_usage == "SIGN_VERIFY"
    ])
    error_message = "Each Studio signer ID must own an independently provisioned ML-DSA-65 signing key."
  }
}
