variable "stage" {
  description = "off: nothing exists. connection: only the GitHub connection, which a person then authorises. runners: the connection and the runner project."
  type        = string
  default     = "off"
  validation {
    condition     = contains(["off", "connection", "runners"], var.stage)
    error_message = "stage must be off, connection or runners."
  }
}

variable "region" {
  description = "Region of the runner project and its connection."
  type        = string
  default     = "eu-north-1"
}

variable "name" {
  description = "Project name. Workflows select it with the runner label codebuild-<name>-<run id>-<run attempt>."
  type        = string
  default     = "honua-ci-trunk"
}

variable "repository" {
  description = "The one GitHub repository, as owner/name, whose jobs the project runs."
  type        = string
  default     = "honua-io/honua-server"
}

variable "workflow_name" {
  description = "The one workflow, by its name field, whose jobs the project runs."
  type        = string
  default     = "CI"
}

variable "allowed_actor_ids" {
  description = "Numeric GitHub account ids whose workflow runs may start a runner. Required for the runners stage."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for id in var.allowed_actor_ids : can(regex("^[0-9]+$", id))])
    error_message = "allowed_actor_ids takes numeric account ids, not logins."
  }
}

variable "max_concurrent_builds" {
  description = "Most jobs that may run at once. A job above it can hang, so the workflow's own parallel limit must be lower. The account quota for this size must be higher."
  type        = number
  default     = 50
  validation {
    condition     = var.max_concurrent_builds >= 1 && floor(var.max_concurrent_builds) == var.max_concurrent_builds
    error_message = "max_concurrent_builds must be a whole number of at least 1."
  }
}

variable "build_timeout_minutes" {
  description = "Longest a runner may live. The longest trunk job has a 90-minute limit."
  type        = number
  default     = 100
}

variable "queued_timeout_minutes" {
  description = "Longest a build may wait for capacity before it is dropped."
  type        = number
  default     = 15
}

variable "image" {
  description = "Build image. The AWS-managed Ubuntu 24.04 image is cached on the build machines."
  type        = string
  default     = "aws/codebuild/standard:8.0"
}

variable "log_retention_days" {
  description = "CloudWatch retention of runner logs."
  type        = number
  default     = 14
}

variable "monthly_budget_usd" {
  description = "Monthly CodeBuild cost that triggers email alerts (50% and 100% actual). Alerts lag by hours and stop nothing."
  type        = number
  default     = 100
}

variable "daily_build_alarm" {
  description = "Runner starts in 24 hours that raise the alarm. One full trunk run starts about 190."
  type        = number
  default     = 450
}

variable "alert_email" {
  description = "Address for the budget and alarm. Required for the runners stage."
  type        = string
  default     = ""
}
