variable "region" {
  description = "Region the IAM resources are managed from (IAM itself is global)."
  type        = string
  default     = "us-east-1"
}

variable "oidc_provider_arn" {
  description = "ARN of the existing token.actions.githubusercontent.com OIDC provider (this root never creates it)."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:oidc-provider/token\\.actions\\.githubusercontent\\.com$", var.oidc_provider_arn))
    error_message = "oidc_provider_arn must be the GitHub Actions OIDC provider of this account."
  }
}

variable "bedrock_regions" {
  description = "Regions the us.* cross-Region inference profiles route to. The Bedrock roles may invoke models only there."
  type        = list(string)
  default     = ["us-east-1", "us-east-2", "us-west-1", "us-west-2"]
  validation {
    condition     = length(var.bedrock_regions) > 0 && alltrue([for region in var.bedrock_regions : can(regex("^us-[a-z]+-[0-9]$", region))])
    error_message = "bedrock_regions must be exact US Region names."
  }
}

variable "inventory_role_name" {
  description = "Role whose single inline policy the honua-iac release-cell-inventory-policy workflow reviews and applies (honua-release tools/cloud_cell_inventory_policy.py ROLE)."
  type        = string
  default     = "honua-release-cicd"
}

variable "launch_stack_template_bucket" {
  description = "Bucket created by honua-marketplace template-hosting.yaml (its BucketName output). Set, the launch-stack-publish role may create and read templates/* there; null, no publish role is created."
  type        = string
  default     = null
  validation {
    condition     = var.launch_stack_template_bucket == null || can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.launch_stack_template_bucket))
    error_message = "launch_stack_template_bucket must be an S3 bucket name."
  }
}

variable "dev_stack_name" {
  description = "The one dev qualification Launch Stack the honua-marketplace dev-stack-auto-update workflow moves to each certified server image. Set, the dev-stack-update role may change that stack's server image only; null, no role is created. Supplied from the SSM tfvars, never committed."
  type        = string
  default     = null
  validation {
    # CloudFormation keeps the whole stack name in <stack>-BatchExecutionRole-<suffix> only up to 32 characters.
    condition     = var.dev_stack_name == null || can(regex("^[A-Za-z][A-Za-z0-9-]{0,31}$", var.dev_stack_name))
    error_message = "dev_stack_name must be a CloudFormation stack name of at most 32 characters."
  }
}

variable "dev_stack_region" {
  description = "Region of dev_stack_name; required with it."
  type        = string
  default     = null
  validation {
    condition     = var.dev_stack_region == null || can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", var.dev_stack_region))
    error_message = "dev_stack_region must be an AWS Region name."
  }
}
