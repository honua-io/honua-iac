terraform {
  required_version = ">= 1.7"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.39"
    }
  }
}

variable "deployment_name" {
  description = "Stable name of the deployment whose keys this independent state owns."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,62}$", var.deployment_name))
    error_message = "deployment_name must start with a letter and contain at most 63 lowercase letters, numbers or hyphens."
  }
}

variable "transcript_key_ids" {
  description = "Append-only set of Studio transcript signing key IDs to provision. Keep previous IDs during rotation."
  type        = set(string)
  default     = []

  validation {
    condition     = alltrue([for id in var.transcript_key_ids : can(regex("^[a-zA-Z0-9_-]{1,64}$", id))])
    error_message = "Each transcript key ID must have 1 to 64 letters, numbers, underscores or hyphens."
  }
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

data "aws_iam_policy_document" "retained_key" {
  statement {
    sid       = "DelegateAccountAccessToIam"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  statement {
    sid       = "RetainDependentBackups"
    effect    = "Deny"
    actions   = ["kms:DisableKey", "kms:ScheduleKeyDeletion"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
  }
}

resource "aws_kms_key" "wrapping" {
  for_each = toset(["key-ring", "connections"])

  description              = "Honua ${var.deployment_name} ${each.key} envelope custody"
  customer_master_key_spec = "SYMMETRIC_DEFAULT"
  key_usage                = "ENCRYPT_DECRYPT"
  enable_key_rotation      = true
  deletion_window_in_days  = 30
  policy                   = data.aws_iam_policy_document.retained_key.json

  tags = {
    Deployment = var.deployment_name
    Custody    = each.key
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_kms_alias" "wrapping" {
  for_each = aws_kms_key.wrapping

  name          = "alias/honua/${var.deployment_name}/${each.key}"
  target_key_id = each.value.key_id
}

resource "aws_kms_key" "transcript" {
  for_each = var.transcript_key_ids

  description              = "Honua ${var.deployment_name} Studio transcript signer ${each.key}"
  customer_master_key_spec = "ML_DSA_65"
  key_usage                = "SIGN_VERIFY"
  deletion_window_in_days  = 30
  policy                   = data.aws_iam_policy_document.retained_key.json

  tags = {
    Deployment = var.deployment_name
    Custody    = "studio-transcript"
    KeyId      = each.key
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_kms_alias" "transcript" {
  for_each = aws_kms_key.transcript

  name          = "alias/honua/${var.deployment_name}/transcript/${each.key}"
  target_key_id = each.value.key_id
}

output "managed_key_custody" {
  description = "Pass unchanged as managed_key_custody to an AWS deployment root."
  value = {
    key_ring_key_arn   = aws_kms_key.wrapping["key-ring"].arn
    connection_key_arn = aws_kms_key.wrapping["connections"].arn
  }
}

output "transcript_signing_keys" {
  description = "Select an entry as transcript_signing for the active Studio signer."
  value = {
    for id, key in aws_kms_key.transcript : id => {
      key_id  = id
      key_arn = key.arn
    }
  }
}
