variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name used in resource naming."
  type        = string
  default     = "it"
}

variable "name_prefix" {
  description = "Prefix used for resource names."
  type        = string
  default     = "honuadata"
}

variable "db_password" {
  description = "PostgreSQL admin password."
  type        = string
  sensitive   = true
  default     = null
}

variable "db_publicly_accessible" {
  description = "Expose RDS publicly when validation runners need direct reachability."
  type        = bool
  default     = false
}

variable "db_additional_ingress_cidrs" {
  description = "Extra CIDRs allowed to connect to PostgreSQL."
  type        = list(string)
  default     = []
}

variable "enable_postgis" {
  description = "Enable PostGIS and PostGIS Raster during apply when the runner has psql and database reachability."
  type        = bool
  default     = false
}

variable "postgis_readiness_max_attempts" {
  description = "Maximum readiness attempts before PostGIS enablement fails."
  type        = number
  default     = 120
}

variable "postgis_readiness_sleep_seconds" {
  description = "Seconds to sleep between PostgreSQL readiness attempts."
  type        = number
  default     = 10
}

variable "redis_enabled" {
  description = "Honua uses PostgreSQL for shared state. Redis must be disabled."
  type        = bool
  default     = false
  nullable    = false

  validation {
    condition     = !var.redis_enabled
    error_message = "Honua data stacks use PostgreSQL. Set redis_enabled to false."
  }
}

variable "tags" {
  description = "Additional tags for resources."
  type        = map(string)
  default     = {}
}
