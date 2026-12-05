variable "aws_region" {
  description = "AWS region the deployment role is allowed to operate in."
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix for the roles and policies created by this root."
  type        = string
  default     = "honua"
}

variable "environment" {
  description = "Environment name used in role names and tags."
  type        = string
  default     = "prod"
}

variable "topology" {
  description = <<-EOT
    Approved cell shape. The deployment role's allow-list is the union of the
    action manifests for this shape. There is no full-grant default: name the
    compute platform, and set each optional feature the cell will actually use.

    compute       "ecs", "eks", or "lambda".
    static_console CloudFront static Console (ECS only). Off leaves CloudFront out.
    redis         Must be false. Honua stores shared state in PostgreSQL.
    custom_domain ACM and Route 53 for a customer hostname. Off leaves both out.
    waf           WAFv2 web ACLs. Off leaves every wafv2 action out.
    gp_batch      AWS Batch for the serverless module, including custom-code
                  batch resources. Off leaves every batch action out.
  EOT
  type = object({
    compute        = string
    static_console = optional(bool, false)
    redis          = optional(bool, false)
    custom_domain  = optional(bool, false)
    waf            = optional(bool, false)
    gp_batch       = optional(bool, false)
  })

  validation {
    condition     = contains(["ecs", "eks", "lambda"], var.topology.compute)
    error_message = "topology.compute must be one of: ecs, eks, lambda."
  }
  validation {
    condition     = !var.topology.redis
    error_message = "Honua stores shared state in PostgreSQL. Omit topology.redis or set it to false."
  }
  validation {
    condition     = !var.topology.static_console || var.topology.compute == "ecs"
    error_message = "static_console is supported only for compute=ecs."
  }
}

variable "trust_mode" {
  description = <<-EOT
    How the deployment role is reached.

    "oidc"  federate a CI/workload OIDC provider through
            sts:AssumeRoleWithWebIdentity (no long-lived credential exists).
    "sso"   let an existing IAM Identity Center / SSO permission set or another
            already-federated principal call sts:AssumeRole.
    "both"  accept either.

    There is no mode that accepts a long-lived IAM user.
  EOT
  type        = string
  default     = "oidc"

  validation {
    condition     = contains(["oidc", "sso", "both"], var.trust_mode)
    error_message = "trust_mode must be one of: oidc, sso, both."
  }
}

variable "oidc_provider_arn" {
  description = "Existing IAM OIDC provider ARN trusted to assume the deployment role. Required when trust_mode includes oidc."
  type        = string
  default     = ""
}

variable "oidc_provider_url" {
  description = "Issuer URL matching oidc_provider_arn, e.g. https://token.actions.githubusercontent.com."
  type        = string
  default     = ""
}

variable "oidc_subjects" {
  description = "Exact OIDC subjects allowed to assume the deployment role. They are matched exactly; wildcards are refused."
  type        = list(string)
  default     = []
  validation {
    condition = alltrue([
      for subject in var.oidc_subjects : trimspace(subject) != "" && !strcontains(subject, "*") && !strcontains(subject, "?") && !strcontains(subject, "$")
    ])
    error_message = "oidc_subjects must be exact subjects such as repo:honua-io/honua-iac:environment:prod; wildcards (* and ?), policy variables ($) and empty entries are refused."
  }
}

variable "oidc_audience" {
  description = "OIDC audience required in the token."
  type        = string
  default     = "sts.amazonaws.com"
}

variable "trusted_principal_arns" {
  description = "Already-federated principals (SSO permission-set roles, workload roles) allowed to assume the deployment role. Required when trust_mode includes sso."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for arn in var.trusted_principal_arns : !can(regex("^arn:[^:]+:iam::[0-9]{12}:user/", arn))
    ])
    error_message = "trusted_principal_arns must not contain IAM user principals; the certified path federates through STS."
  }
}

variable "max_session_duration" {
  description = "Maximum lifetime of a deployment session, in seconds."
  type        = number
  default     = 3600

  validation {
    condition     = var.max_session_duration >= 900 && var.max_session_duration <= 43200
    error_message = "max_session_duration must be between 900 and 43200 seconds."
  }
}

variable "state_bucket_arn" {
  description = "ARN of the Terraform state bucket from bootstrap/aws-tfstate. The deployment role is explicitly denied access to it."
  type        = string

  validation {
    condition     = can(regex("^arn:[^:]+:s3:::", var.state_bucket_arn))
    error_message = "state_bucket_arn must be an S3 bucket ARN."
  }
}

variable "state_lock_table_arn" {
  description = "ARN of the DynamoDB lock table, when lock_mode is dynamodb. Empty when locking on the S3 native lockfile."
  type        = string
  default     = ""
}

variable "backend_access_role_arn" {
  description = "ARN of the separate backend access role (bootstrap/aws-terraform-oidc). Recorded in the identity contract, asserted distinct from the deployment role, and the only role a deployment session may assume. Leave empty only when no backend block assumes a role."
  type        = string
  default     = ""

  validation {
    condition     = var.backend_access_role_arn == "" || can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$", var.backend_access_role_arn))
    error_message = "backend_access_role_arn must be one exact IAM role ARN, with no wildcard."
  }
}

variable "backend_access_policy_arn" {
  description = "ARN of the least-privilege backend access policy emitted by bootstrap/aws-tfstate."
  type        = string
  default     = ""
}

variable "task_execution_role_name_prefix" {
  description = "Name prefix of the ECS task EXECUTION roles the deployment role may pass. These pull images and fetch secrets; they are not the application identity."
  type        = string
  default     = "honua-"
}

variable "app_runtime_role_name_prefix" {
  description = "Name prefix of the application RUNTIME (ECS task) roles the deployment role may pass."
  type        = string
  default     = "honua-"
}

variable "task_execution_role_arn" {
  description = "Optional exact ECS task execution role ARN, recorded in the identity contract for separation evidence."
  type        = string
  default     = ""
}

variable "app_runtime_role_arn" {
  description = "Optional exact application runtime role ARN, recorded in the identity contract for separation evidence."
  type        = string
  default     = ""
}

variable "tags" {
  description = "Tags applied to the roles and policies."
  type        = map(string)
  default     = {}
}

# --- Approval-receipt MAC key (honua-devops#175) ----------------------------

variable "enable_approval_mac_key" {
  description = "Create the KMS HMAC key backing honua-devops approval receipts, plus the GenerateMac-only and VerifyMac-only policies. Off by default; existing operators of this root are unaffected until they turn it on and name the principals."
  type        = bool
  default     = false
}

variable "approval_signer_role_names" {
  description = "Names of the roles that ISSUE approval receipts. They receive kms:GenerateMac on the approval key and are explicitly denied kms:VerifyMac. Never defaulted: the issuer is a release-lane identity this root does not create, and defaulting it to the verifier would recreate the forgeable-receipt problem the key exists to remove."
  type        = list(string)
  default     = []
}

variable "approval_verifier_role_names" {
  description = "Names of the roles that VERIFY approval receipts. They receive kms:VerifyMac on the approval key and are explicitly denied kms:GenerateMac. Empty defaults to the deployment role this root creates, which is the lane the honua-devops agent runs in."
  type        = list(string)
  default     = []
}

variable "approval_mac_key_deletion_window_days" {
  description = "Waiting period before the approval MAC key is destroyed after a scheduled deletion."
  type        = number
  default     = 30

  validation {
    condition     = var.approval_mac_key_deletion_window_days >= 7 && var.approval_mac_key_deletion_window_days <= 30
    error_message = "approval_mac_key_deletion_window_days must be between 7 and 30."
  }
}
