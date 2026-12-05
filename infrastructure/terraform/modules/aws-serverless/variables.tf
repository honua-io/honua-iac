variable "name_prefix" {
  description = "Name prefix for resources."
  type        = string
  default     = "honua"
}

variable "environment" {
  description = "Environment name (dev, staging, prod)."
  type        = string
  default     = "dev"
}

variable "tags" {
  description = "Additional tags to apply to resources."
  type        = map(string)
  default     = {}
}

variable "alarm_sns_topic_arns" {
  description = "SNS topic ARNs notified on CloudWatch alarm and OK transitions (Lambda errors, API Gateway 5xx). Empty by default."
  type        = list(string)
  default     = []
}

variable "alarm_email" {
  description = "If set, the module creates an SNS topic and subscribes this email address to receive Lambda/API Gateway alarm notifications. Leave empty to rely solely on alarm_sns_topic_arns."
  type        = string
  default     = ""
}

variable "geoservices_error_alarm_enabled" {
  description = <<-EOT
    Create a CloudWatch Logs metric filter + alarm on GeoServices in-band errors
    (HTTP 200 responses carrying an error envelope). AWS/Lambda Errors only
    counts handler exceptions, so it is blind to these; the server logs them and
    this filter turns them into an alarmable custom metric wired to the same SNS
    actions as the other alarms.
  EOT
  type        = bool
  default     = true
}

variable "geoservices_error_log_pattern" {
  description = <<-EOT
    CloudWatch Logs filter pattern that matches a GeoServices in-band error log
    line emitted by the server (companion to the honua_geoservices_error_total
    metric). Default targets the server's structured JSON error event; override
    to match your log schema. See
    https://docs.aws.amazon.com/AmazonCloudWatch/latest/logs/FilterAndPatternSyntax.html
  EOT
  type        = string
  default     = "{ $.event = \"geoservices_error\" }"
}

variable "geoservices_error_alarm_threshold" {
  description = "GeoServices in-band error count within a period that trips the alarm."
  type        = number
  default     = 5
}

variable "geoservices_error_alarm_period" {
  description = "Evaluation period (seconds) for the GeoServices in-band error alarm."
  type        = number
  default     = 300
}

variable "geoservices_error_alarm_evaluation_periods" {
  description = "Number of consecutive periods the GeoServices error threshold must be breached before alarming."
  type        = number
  default     = 2
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "CIDR blocks for public subnets."
  type        = list(string)
  default     = ["10.0.101.0/24", "10.0.102.0/24", "10.0.103.0/24"]
}

variable "private_subnet_cidrs" {
  description = "CIDR blocks for private subnets."
  type        = list(string)
  default     = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]
}

variable "existing_vpc_id" {
  description = "Existing VPC ID to reuse instead of creating a new VPC."
  type        = string
  default     = ""
}

variable "existing_vpc_cidr" {
  description = "CIDR block for existing_vpc_id. Required when reusing a VPC."
  type        = string
  default     = ""
}

variable "existing_public_subnet_ids" {
  description = "Public subnet IDs in existing_vpc_id. Required when reusing a VPC."
  type        = list(string)
  default     = []
}

variable "existing_private_subnet_ids" {
  description = "Private subnet IDs in existing_vpc_id. Required when reusing a VPC."
  type        = list(string)
  default     = []
}

variable "enable_nat_gateway" {
  description = "Whether to provision NAT gateways for private subnets."
  type        = bool
  default     = true
}

variable "enable_deploy_control_vpc_endpoints" {
  description = "Create interface VPC endpoints (Lambda control API, STS, CloudWatch metrics/logs) so the in-VPC deploy control plane can manage this function's alias for coordinated deploy/rollback and run the health-gated auto-rollback telemetry path. Only takes effect on the no-NAT path (enable_nat_gateway = false); a NAT gateway already provides this egress, so the endpoints are skipped when NAT is enabled. The lambda:GetAlias/UpdateAlias IAM grant on the execution role is always created regardless of this flag (see deploy-control.tf)."
  type        = bool
  default     = true
}

variable "image" {
  description = "Lambda container image URI (ECR). Use a SHA-256 digest; Lambda AOT builds are preferred."
  type        = string
  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9._-]*(:[0-9]+)?(/[A-Za-z0-9._-]+)+@sha256:[0-9a-f]{64}$", var.image))
    error_message = "image must be registry/repository@sha256:<64 lowercase hex>; mutable tags are refused."
  }
}

# Who owns the repository policy that lets Lambda pull `image` (honua-iac #214).
# ECR has one policy document per repository, so writing it replaces whatever the
# repository owner installed and destroying it deletes the policy for every stack
# that shares the repository.
#   owned -> this stack owns the repository: it installs the Lambda retrieval
#            policy and deletes it on destroy. The repository must be in the
#            deploying account and region.
#   reuse -> the repository is shared and its owner has already authorized
#            Lambda retrieval for this account: the module neither reads, writes
#            nor deletes its policy. Use for certification cells and any stack
#            that consumes a standing repository it does not own.
# Switching an existing stack from owned to reuse plans a policy DELETE; run
# `terraform state rm 'module.<name>.aws_ecr_repository_policy.lambda_image_access[0]'`
# first if the policy must survive.
variable "image_repository_policy_mode" {
  description = "Ownership of the ECR repository policy that authorizes Lambda to pull image: \"owned\" (this stack installs and deletes the Lambda retrieval policy; the repository must be in the deploying account and region) or \"reuse\" (the shared repository is already authorized by its owner; the module never reads, writes or deletes its policy)."
  type        = string
  default     = "owned"
  nullable    = false
  validation {
    condition     = contains(["owned", "reuse"], var.image_repository_policy_mode)
    error_message = "image_repository_policy_mode must be \"owned\" or \"reuse\"."
  }
}

variable "lambda_memory_size" {
  description = "Lambda memory size in MB."
  type        = number
  default     = 1024
}

variable "lambda_timeout_seconds" {
  description = "Lambda timeout in seconds. API Gateway HTTP API has a 30-second integration timeout ceiling."
  type        = number
  default     = 30
  validation {
    condition     = var.lambda_timeout_seconds >= 10 && var.lambda_timeout_seconds <= 900
    error_message = "Lambda timeout must be between 10 and 900 seconds."
  }
}

variable "lambda_ephemeral_storage_mb" {
  description = "Lambda ephemeral storage size in MB."
  type        = number
  default     = 512
}

variable "lambda_architectures" {
  description = "Lambda architectures (x86_64 or arm64). Defaults to x86_64, the architecture the 2026.1 platform manifest pins for Lambda (awsLambdaArchitecture); set arm64 only with an independently verified arm64 image."
  type        = list(string)
  default     = ["x86_64"]
}

variable "lambda_reserved_concurrent_executions" {
  description = "Reserved concurrency limit for the Lambda function (null for unreserved). 0 stops the function; to hold a deployment closed while it is migrated, prefer serving_closed, which keeps the pool sizing derived from this open value."
  type        = number
  default     = null
}

variable "serving_closed" {
  description = "Hold every request-serving and event-driven function closed: reserved concurrency 0 on the API function and on the control-plane event functions (reconcile, backstop, tick), so nothing (API Gateway, an internet scanner, EventBridge) can start an instance. Set it for the first apply of a new deployment whose database is migrated out-of-band, run the migration, then apply again with false. Only the reserved concurrency changes between the two applies: database pool sizing and the function environments are derived from the open values. The isolated migration function (migration_image) is never closed."
  type        = bool
  default     = false
}

variable "lambda_alias_name" {
  description = "Stable Lambda alias used for API Gateway traffic and control-plane rollouts."
  type        = string
  default     = "live"
}

variable "lambda_alias_version" {
  description = "Published Lambda version to pin the stable alias to. Leave null to follow the current published version from this apply."
  type        = string
  default     = null

  validation {
    condition     = var.lambda_alias_version == null || (trimspace(var.lambda_alias_version) != "" && trimspace(var.lambda_alias_version) != "$LATEST")
    error_message = "lambda_alias_version must be null or a published Lambda version number, never an empty string or $LATEST."
  }
}

variable "retained_runtime_settings_documents" {
  description = "Git-retained immutable settings documents for published Lambda rollback targets. Keys are the SHA-256 of each canonical JSON value. Carry the current output entry into this map before changing the settings document; ordinary plans refuse to destroy omitted entries."
  type        = map(string)
  default     = {}

  validation {
    condition = alltrue([
      for hash, document in var.retained_runtime_settings_documents :
      try(can(regex("^[0-9a-f]{64}$", hash)) && document == jsonencode(jsondecode(document)) && sha256(document) == hash, false)
    ])
    error_message = "Every retained runtime settings entry must use its full lowercase SHA-256 key and exact canonical JSON document."
  }
}

variable "admin_password" {
  description = "Admin API password for Honua (required in non-dev)."
  type        = string
  sensitive   = true
  validation {
    condition     = length(var.admin_password) >= 32
    error_message = "admin_password must be at least 32 characters."
  }
  # The server refuses to start in the Production environment (the Lambda
  # default) unless the admin password carries every character class
  # (AdminPasswordValidation.ValidateProductionPassword); fail the plan
  # instead of the cold start.
  validation {
    condition = (
      can(regex("[A-Z]", var.admin_password)) &&
      can(regex("[a-z]", var.admin_password)) &&
      can(regex("[0-9]", var.admin_password)) &&
      can(regex("[^A-Za-z0-9]", var.admin_password))
    )
    error_message = "admin_password must contain uppercase, lowercase, digit, and special characters (the server's production policy)."
  }
}

variable "connection_encryption_master_key" {
  description = "Master key for Honua connection encryption (Security__ConnectionEncryption__MasterKey). Leave null to auto-generate an independent key; set it to pin/rotate the key out of band. Must not be the admin password."
  type        = string
  sensitive   = true
  default     = null
  validation {
    condition     = var.connection_encryption_master_key == null ? true : length(var.connection_encryption_master_key) >= 32
    error_message = "connection_encryption_master_key must be at least 32 characters when set."
  }
}

variable "skip_migrations" {
  description = "Skip database migrations on startup."
  type        = bool
  default     = true
}

variable "migration_image" {
  description = "Optional preview image derived from the exact serving Lambda image with docker/Dockerfile.migration-lambda. Must be digest-pinned in the same ECR repository. Enables isolated schema initialization and receipt verification before serving deployment. No matching public migration artifact is currently qualified; leave null for existing installs."
  type        = string
  default     = null
  validation {
    condition     = var.migration_image == null ? true : can(regex("^[^@]+@sha256:[a-f0-9]{64}$", var.migration_image))
    error_message = "migration_image must be null or a digest-pinned ECR image."
  }
}

variable "migration_packaged_manifest_sha256" {
  description = "Canonical packaged migration manifest hash from the matching qualified server release; required with migration_image. Not an image digest or a source-tree hash."
  type        = string
  default     = null
  validation {
    condition     = var.migration_packaged_manifest_sha256 == null ? true : can(regex("^[a-f0-9]{64}$", var.migration_packaged_manifest_sha256))
    error_message = "migration_packaged_manifest_sha256 must be a lowercase SHA-256 digest."
  }
}

variable "migration_target_locator_sha256" {
  description = "Optional canonical honua.database-locator/v1 hash override for an existing database with different locator names or connection-option overrides. Default hashes the direct endpoint, effective existing_db_port or managed port 5432, db_name and Database:Schema. The runtime verifies the resolved secret before database preflight or mutation."
  type        = string
  default     = null
  validation {
    condition     = var.migration_target_locator_sha256 == null ? true : can(regex("^[a-f0-9]{64}$", var.migration_target_locator_sha256))
    error_message = "migration_target_locator_sha256 must be a lowercase SHA-256 digest."
  }
}

variable "migration_create_secretsmanager_endpoint" {
  description = "Create a Secrets Manager interface endpoint for isolated migrations in a reused VPC or a module-created no-NAT VPC, unless custom-code isolation already owns one. Set false only when the VPC provides Secrets Manager reachability."
  type        = bool
  default     = true
}

variable "db_username" {
  description = "PostgreSQL admin username."
  type        = string
  default     = "honua"
}

variable "db_password" {
  description = "PostgreSQL admin password. Leave null to auto-generate."
  type        = string
  sensitive   = true
  default     = null
}

variable "db_name" {
  description = "PostgreSQL database name."
  type        = string
  default     = "honua"
}

variable "db_instance_class" {
  description = "RDS instance class."
  type        = string
  default     = "db.t3.micro"
}

variable "db_allocated_storage" {
  description = "RDS allocated storage in GB."
  type        = number
  default     = 20
}

variable "db_max_allocated_storage" {
  description = "Maximum allocated storage in GB for RDS storage autoscaling. Must be >= db_allocated_storage."
  type        = number
  default     = 100
}

variable "db_publicly_accessible" {
  description = "Whether the RDS instance is publicly accessible."
  type        = bool
  default     = false
}

variable "db_additional_ingress_cidrs" {
  description = "Additional CIDRs allowed to access PostgreSQL (for controlled migration/PostGIS operations)."
  type        = list(string)
  default     = []
}

variable "db_multi_az" {
  description = "Enable Multi-AZ for RDS."
  type        = bool
  default     = false
}

variable "db_require_ssl" {
  description = "Append SSL requirements to the connection string."
  type        = bool
  default     = true
}

variable "existing_db_endpoint" {
  description = "Existing PostgreSQL endpoint to reuse. Set with existing_db_connection_string."
  type        = string
  default     = ""
}

variable "existing_db_port" {
  description = "Port of the existing PostgreSQL endpoint and pinned connection string. Set with an existing database when it uses a nondefault port; the module-managed database remains on 5432."
  type        = number
  default     = 5432
  validation {
    condition     = var.existing_db_port >= 1 && var.existing_db_port <= 65535 && floor(var.existing_db_port) == var.existing_db_port
    error_message = "existing_db_port must be a whole TCP port from 1 to 65535."
  }
}

variable "existing_db_egress_cidrs" {
  description = "IPv4 CIDRs the functions and GP workers may reach on the database port when they use an existing database. Empty (the default) means the VPC CIDR; list the database's address range when it lives outside the VPC."
  type        = list(string)
  default     = []
  validation {
    condition = alltrue([
      for cidr in var.existing_db_egress_cidrs : can(cidrnetmask(cidr)) && try(tonumber(split("/", cidr)[1]) >= 8, false)
    ])
    error_message = "existing_db_egress_cidrs must be valid IPv4 CIDRs of /8 or narrower; 0.0.0.0/0 is refused."
  }
}

variable "existing_db_connection_string" {
  description = "Existing PostgreSQL connection string to reuse. Set with existing_db_endpoint."
  type        = string
  default     = ""
  sensitive   = true
}

variable "enable_postgis" {
  description = "Attempt to enable PostGIS and PostGIS Raster via local-exec (requires psql + network access)."
  type        = bool
  default     = false
}

variable "postgis_readiness_max_attempts" {
  description = "Maximum readiness attempts before PostGIS enablement fails."
  type        = number
  default     = 90

  validation {
    condition     = var.postgis_readiness_max_attempts >= 1
    error_message = "postgis_readiness_max_attempts must be at least 1."
  }
}

variable "postgis_readiness_sleep_seconds" {
  description = "Seconds to sleep between PostgreSQL readiness attempts."
  type        = number
  default     = 10

  validation {
    condition     = var.postgis_readiness_sleep_seconds >= 1
    error_message = "postgis_readiness_sleep_seconds must be at least 1."
  }
}

variable "additional_env" {
  description = "Additional environment variables for the Lambda function."
  type        = map(string)
  default     = {}

  validation {
    condition = length(setintersection(toset([for name in keys(var.additional_env) : lower(replace(name, ":", "__"))]), toset([
      "operations__secretchannel__keyringcertificatepath",
      "operations__secretchannel__keyringcertificatepassword",
      "operations__secretchannel__keyringcertificatepkcs12",
      "auditlog__chainverification__key",
      "oidc__tokenvalidation__symmetricsigningkey"
    ]))) == 0
    error_message = "Set the operation key-ring certificate, audit-chain key and static OIDC signing key through operation_key_ring_certificate_secret_arn, audit_chain_key_secret_arn and oidc_static_jwt, not additional_env: a Lambda environment value is plaintext, so key material must stay in Secrets Manager."
  }
}

variable "operations_policy_rules" {
  description = "Ordered first-match-wins operation policy rules, rendered as Operations__Policy__Rules__<n>__{OperationId,Role,Tier,Decision,Reason,ApprovalLane}. The server image runs in Production, where Operations:Policy is enabled with DefaultDecision Deny, so every typed operation (for example service.publish) is denied until a rule allows it. operation_id defaults to \"*\" (any operation, otherwise matched exactly); role and tier are optional case-insensitive filters; decision is Allow, RequireApproval, DryRunFirst or Deny. Empty (default) renders nothing and keeps the fail-closed default."
  type = list(object({
    operation_id  = optional(string, "*")
    role          = optional(string)
    tier          = optional(string)
    decision      = string
    reason        = optional(string)
    approval_lane = optional(string)
  }))
  default  = []
  nullable = false

  validation {
    condition     = alltrue([for rule in var.operations_policy_rules : contains(["Allow", "RequireApproval", "DryRunFirst", "Deny"], rule.decision)])
    error_message = "Each operations_policy_rules decision must be one of Allow, RequireApproval, DryRunFirst or Deny (the server's PolicyDecisionKind names)."
  }

  validation {
    condition     = alltrue([for rule in var.operations_policy_rules : rule.operation_id != null && trimspace(rule.operation_id) != ""])
    error_message = "operations_policy_rules operation_id must be an operation id or \"*\"; omit it to match any operation."
  }
}

variable "studio_end_user_authorization" {
  description = "Let any authenticated principal use the Studio authoring API subject to the server's per-resource Studio authorization; off = admins only (server default). Rendered as Studio__EndUserAuthorization__Enabled=true only when true."
  type        = bool
  default     = false
  nullable    = false
}

variable "import_background_job_threshold_bytes" {
  description = "Upload size in bytes above which honua-server runs an import as a background job instead of inline. Rendered as Import__Limits__BackgroundJobThresholdBytes on the API Lambda, the control-plane event functions and the GP Batch job definitions. Null (default) renders nothing and keeps the server default (100 MiB)."
  type        = number
  default     = null

  validation {
    condition     = var.import_background_job_threshold_bytes == null || try(var.import_background_job_threshold_bytes > 0 && floor(var.import_background_job_threshold_bytes) == var.import_background_job_threshold_bytes, false)
    error_message = "import_background_job_threshold_bytes must be null or a whole number of bytes greater than 0."
  }
}

# Shared file storage (honua-server#5916). A background import accepted by the
# API Lambda runs on the GP Batch workload, so the Lambda stages the upload and
# the Batch worker reads it: both must use the same S3 bucket. With the server's
# default Local provider each process sees only its own disk, and the server
# answers background imports with 503 (reasonCode shared-file-storage-required).
# Same names, defaults and validation as modules/aws-ecs.
variable "file_storage_provider" {
  description = "Honua file storage provider (FileStorage__Provider): Local (server default; renders nothing) or AwsS3. AwsS3 renders FileStorage__* on the API Lambda, the control-plane event functions and every GP Batch job-definition tier, and grants those roles object access under file_storage_aws_s3_key_prefix in file_storage_aws_s3_bucket_name. Background imports on Batch require AwsS3."
  type        = string
  default     = "Local"
  nullable    = false

  validation {
    condition     = contains(["Local", "AwsS3"], var.file_storage_provider)
    error_message = "file_storage_provider must be Local or AwsS3 for the AWS serverless module."
  }
}

variable "file_storage_aws_s3_bucket_name" {
  description = "Existing S3 bucket used for shared Honua file storage when file_storage_provider is AwsS3 (FileStorage__AwsS3__BucketName). The module does not create it."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.file_storage_aws_s3_bucket_name == "" || can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.file_storage_aws_s3_bucket_name))
    error_message = "file_storage_aws_s3_bucket_name must be empty or a valid 3-63 character S3 bucket name."
  }
}

variable "file_storage_aws_s3_region" {
  description = "Region of the shared S3 bucket (FileStorage__AwsS3__Region, which the server requires). Leave empty to use the module AWS provider region."
  type        = string
  default     = ""
  nullable    = false
}

variable "file_storage_aws_s3_key_prefix" {
  description = "Key prefix for Honua objects in the shared S3 bucket (FileStorage__AwsS3__KeyPrefix). The IAM grants are scoped to objects under it; empty renders no prefix and grants the whole bucket."
  type        = string
  default     = "honua"
  nullable    = false
}

variable "redis_connection_string" {
  description = "Redis connection string for multi-node mode. Leave empty to create Redis."
  type        = string
  default     = ""
  sensitive   = true
}

variable "redis_connection_cidrs" {
  description = "Trusted CIDR ranges allowed for Redis egress when reusing an existing Redis endpoint."
  type        = list(string)
  default     = []
}

variable "redis_auth_token" {
  description = "Redis auth token (used when creating Redis). Leave empty to auto-generate. Must be 16-128 characters using letters, digits, or ElastiCache-supported special characters (!&#$^<>-)."
  type        = string
  default     = ""
  sensitive   = true

  validation {
    condition = var.redis_auth_token == "" || (
      length(var.redis_auth_token) >= 16 &&
      length(var.redis_auth_token) <= 128 &&
      can(regex("^[A-Za-z0-9!&#$^<>-]+$", var.redis_auth_token)) &&
      length([
        for pattern in ["[A-Z]", "[a-z]", "[0-9]", "[!&#$^<>-]"] : pattern
        if can(regex(pattern, var.redis_auth_token))
      ]) >= 3
    )
    error_message = "redis_auth_token must be 16-128 characters, contain only letters, digits, or !&#$^<>-, and use at least three character classes."
  }
}

variable "additional_allowed_hosts" {
  description = "Extra host patterns the server accepts besides the API Gateway domain (HostValidation__AllowedHosts__N), e.g. \"*.lambda-url.<region>.on.aws\" when a Function URL fronts the alias."
  type        = list(string)
  default     = []
}

variable "audit_chain_key_secret_kms_key_arn" {
  description = "Customer-managed KMS key ARN encrypting the audit-chain key secret. Leave empty for the AWS-managed aws/secretsmanager key."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.audit_chain_key_secret_kms_key_arn == "" || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[A-Za-z0-9-]+$", var.audit_chain_key_secret_kms_key_arn))
    error_message = "audit_chain_key_secret_kms_key_arn must be an exact KMS key ARN or empty."
  }
}

variable "audit_chain_key_secret_arn" {
  description = "ARN of an existing operator-owned Secrets Manager secret whose value is the base64 audit hash-chain key (at least 32 decoded bytes; AuditLog:ChainVerification:Key). Recommended for every Production deployment: without it audit rows are still written but scheduled chain verification never succeeds and the audit-chain-integrity health check is Unhealthy. Only the ARN enters Terraform; the Lambda (and the GP Batch job) receive an aws:secretsmanager: reference that the server resolves at startup with its own role, never the value. Set it at first install, or follow the server's phased activation for a deployment that already has audit rows."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.audit_chain_key_secret_arn == "" || can(regex("^arn:aws[a-z-]*:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+-[A-Za-z0-9]{6}$", var.audit_chain_key_secret_arn))
    error_message = "audit_chain_key_secret_arn must be a complete Secrets Manager secret ARN (including its six-character suffix), not key material, a wildcard, or a JSON-key selector."
  }
}

variable "operation_key_ring_certificate_secret_kms_key_arn" {
  description = "Customer-managed KMS key ARN encrypting the operation key-ring certificate secret. Leave empty for the AWS-managed aws/secretsmanager key. Granted to the Lambda roles only when Redis is configured."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.operation_key_ring_certificate_secret_kms_key_arn == "" || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[A-Za-z0-9-]+$", var.operation_key_ring_certificate_secret_kms_key_arn))
    error_message = "operation_key_ring_certificate_secret_kms_key_arn must be an exact KMS key ARN or empty."
  }
}

variable "operation_key_ring_certificate_secret_arn" {
  description = "ARN of an existing operator-owned Secrets Manager secret containing base64 PKCS#12 or a JSON {pkcs12,password} bundle with a private key. Required for Redis, including an existing Redis connection. Only the ARN enters Terraform: the Lambda receives an aws:secretsmanager: reference that the server resolves at startup with the function role, never the value. The module grants the Lambda roles read access; supply operation_key_ring_certificate_secret_kms_key_arn for a customer-managed key."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.operation_key_ring_certificate_secret_arn == "" || can(regex("^arn:aws[a-z-]*:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+-[A-Za-z0-9]{6}$", var.operation_key_ring_certificate_secret_arn))
    error_message = "operation_key_ring_certificate_secret_arn must be a complete Secrets Manager secret ARN (including its six-character suffix), not PKCS#12 material, a wildcard, or a JSON-key selector."
  }
}

variable "redis_enabled" {
  description = "Provision Redis (ElastiCache) for multi-node mode."
  type        = bool
  default     = true
}

variable "redis_node_type" {
  description = "ElastiCache node type."
  type        = string
  default     = "cache.t3.micro"
}

variable "redis_engine_version" {
  description = "Redis engine version."
  type        = string
  default     = "7.0"
}

variable "redis_parameter_group_name" {
  description = "Redis parameter group name."
  type        = string
  default     = "default.redis7"
}

variable "redis_num_cache_clusters" {
  description = "Number of cache clusters in the replication group. Use 1 for lowest-cost validation; use >=2 for HA failover."
  type        = number
  default     = 1
}

variable "redis_port" {
  description = "Redis port."
  type        = number
  default     = 6379
}

variable "log_retention_days" {
  description = "CloudWatch log retention in days."
  type        = number
  default     = 365
}

variable "single_nat_gateway" {
  description = "Use a single NAT gateway instead of one per AZ (cost savings for non-prod)."
  type        = bool
  default     = true
}

variable "api_throttle_burst_limit" {
  description = "API Gateway burst throttle limit (requests)."
  type        = number
  default     = 100
}

variable "api_throttle_rate_limit" {
  description = "API Gateway steady-state throttle limit (requests per second)."
  type        = number
  default     = 50
}

variable "cors_allowed_origins" {
  description = "Browser origins allowed to call the API (for example the Honua Console/Studio origin). Each entry is rendered to the server as Cors__AllowedOrigins__<n>; the server is the only CORS source (API Gateway CORS is not configured, so preflights reach the server). Empty (default) or null configures no CORS: API-only cells called by SDKs, the CLI or server-side clients need none."
  type        = list(string)
  default     = []
}

variable "db_engine_version" {
  description = "PostgreSQL engine version for RDS."
  type        = string
  default     = "15"
}

variable "serve_admin_ui" {
  description = "Whether to serve the Honua admin UI."
  type        = bool
  default     = false
}

variable "db_connection_string_options" {
  description = "Extra Npgsql options appended to the generated connection string, e.g. \"Maximum Pool Size=4;Connection Idle Lifetime=60\". A leading separator is added automatically. With many concurrent Lambda environments, keep Maximum Pool Size small — each environment gets its own pool."
  type        = string
  default     = ""

  validation {
    condition     = !startswith(var.db_connection_string_options, ";")
    error_message = "db_connection_string_options must not start with ';' — the separator is added automatically."
  }
}

variable "lambda_db_max_pool_size" {
  description = "Override for the PostgreSQL connections each warm API Lambda instance may hold (Limits:Connections:MaxConnectionPoolSize and MaxConcurrentQueries, and Maximum Pool Size on the module-built connection string). Null (default) sizes it from db_instance_class (or db_max_connections_override) and lambda_reserved_concurrent_executions, and falls back to 8 when either is unknown or RDS Proxy is on; see the README's Database connection sizing."
  type        = number
  default     = null

  validation {
    condition     = var.lambda_db_max_pool_size == null || try(var.lambda_db_max_pool_size >= 1 && var.lambda_db_max_pool_size <= 1000 && floor(var.lambda_db_max_pool_size) == var.lambda_db_max_pool_size, false)
    error_message = "lambda_db_max_pool_size must be null or a whole number from 1 to 1000."
  }
}

variable "db_max_connections_override" {
  description = "PostgreSQL max_connections to size the pools from, instead of the module's table for db_instance_class. Set it when a custom parameter group changes max_connections, for an instance class missing from the table, or with existing_db_endpoint. Null (default) uses the table (README: Database connection sizing)."
  type        = number
  default     = null

  validation {
    condition     = var.db_max_connections_override == null || try(var.db_max_connections_override >= 1 && floor(var.db_max_connections_override) == var.db_max_connections_override, false)
    error_message = "db_max_connections_override must be null or a whole number of at least 1."
  }
}

variable "db_pools_per_process" {
  description = "Npgsql pools each server process opens on the database (the main data source and the connection-string pool; add one per bound secure connection). Used to size the pools and in the connection-budget check."
  type        = number
  default     = 2
  nullable    = false

  validation {
    condition     = var.db_pools_per_process >= 1 && var.db_pools_per_process <= 10 && floor(var.db_pools_per_process) == var.db_pools_per_process
    error_message = "db_pools_per_process must be a whole number from 1 to 10."
  }
}

variable "db_connection_safety_fraction" {
  description = "Share of the usable database connections (max_connections less the reserved slots) the server pools may take when sized; the rest stays for migrations, bootstrap and operator sessions."
  type        = number
  default     = 0.85
  nullable    = false

  validation {
    condition     = var.db_connection_safety_fraction > 0 && var.db_connection_safety_fraction <= 1
    error_message = "db_connection_safety_fraction must be greater than 0 and at most 1."
  }
}

variable "control_plane_db_max_pool_size" {
  description = "Maximum PostgreSQL connections each warm control-plane event Lambda instance (reconcile, backstop, scheduled tick) may hold (Limits:Connections:MaxConnectionPoolSize)."
  type        = number
  default     = 2
  nullable    = false

  validation {
    condition     = var.control_plane_db_max_pool_size >= 1 && var.control_plane_db_max_pool_size <= 1000 && floor(var.control_plane_db_max_pool_size) == var.control_plane_db_max_pool_size
    error_message = "control_plane_db_max_pool_size must be a whole number from 1 to 1000."
  }
}

variable "gp_batch_db_max_pool_size" {
  description = "Maximum PostgreSQL connections each running GP Batch job may hold (Limits:Connections:MaxConnectionPoolSize)."
  type        = number
  default     = 4
  nullable    = false

  validation {
    condition     = var.gp_batch_db_max_pool_size >= 1 && var.gp_batch_db_max_pool_size <= 1000 && floor(var.gp_batch_db_max_pool_size) == var.gp_batch_db_max_pool_size
    error_message = "gp_batch_db_max_pool_size must be a whole number from 1 to 1000."
  }
}

variable "db_connection_idle_lifetime_seconds" {
  description = "Seconds an idle pooled PostgreSQL connection is kept before it is closed: Connection Idle Lifetime on the module-built connection string, and Limits:Connections:ConnectionIdleLifetimeSeconds (with MinConnectionPoolSize 0) on the GP Batch job. A frozen Lambda instance does not prune, so on Lambda the pool caps are what bound connections."
  type        = number
  default     = 60
  nullable    = false

  validation {
    # Npgsql refuses an idle lifetime shorter than the pruning interval (10 s).
    condition     = var.db_connection_idle_lifetime_seconds >= 10 && var.db_connection_idle_lifetime_seconds <= 3600 && floor(var.db_connection_idle_lifetime_seconds) == var.db_connection_idle_lifetime_seconds
    error_message = "db_connection_idle_lifetime_seconds must be a whole number from 10 (the pruning interval) to 3600."
  }
}

variable "db_apply_immediately" {
  description = "Apply RDS instance modifications (e.g. instance class changes) immediately instead of waiting for the maintenance window. Causes a short outage on resize; acceptable for non-prod stacks."
  type        = bool
  default     = false
}

# --- Serverless observability ---------------------------------------------
# CloudWatch dashboard + X-Ray active tracing for the demo Lambda. All default
# off so existing stacks are unchanged until an operator opts in.

variable "enable_dashboard" {
  description = "Create a CloudWatch dashboard for the Honua Lambda (duration/errors/throttles/concurrency + cold-start + custom Honua metrics). Default off."
  type        = bool
  default     = false
}

variable "enable_xray_tracing" {
  description = "Enable AWS X-Ray active tracing on the Lambda function and grant the least-privilege xray:PutTraceSegments / GetSamplingRules permissions. Pairs with the app-side Tracing__XRay__Enabled flag. Default off."
  type        = bool
  default     = false
}

variable "enable_lambda_insights" {
  description = "Attach the CloudWatch Lambda Insights managed policy and surface the LambdaInsights namespace widgets on the dashboard. The Lambda Insights extension layer must be present in the container image/layer for metrics to flow. Default off."
  type        = bool
  default     = false
}

variable "honua_metrics_namespace" {
  description = "CloudWatch namespace that the Honua custom metrics (cold-start, custom Honua meters) are published to via an ADOT/EMF collector. Used by the dashboard's custom-metric widgets. Empty disables those widgets."
  type        = string
  default     = "Honua/Serverless"
}

# --- GP on AWS Batch (Fargate Spot) ---------------------------------------
# Optional, off by default. When enabled, provisions a Fargate Spot Batch
# compute environment + queue + job definition for Honua geoprocessing/import
# jobs, grants the Lambda execution role scoped batch:SubmitJob/DescribeJobs/
# TerminateJob, and surfaces the queue/job-definition ARNs to the server as a
# ControlPlane:ExecutionWorkloads entry (Backend=honua-aws-batch).

variable "enable_gp_batch" {
  description = "Provision the AWS Batch (Fargate Spot) backend for Honua geoprocessing/import jobs and wire it into the server's ControlPlane execution-workload catalog. Off by default so existing deploys are unchanged."
  type        = bool
  default     = false
}

variable "gp_batch_retain_prior_definitions" {
  description = "Retain prior ACTIVE Batch job-definition revisions during a governed update/rollback window. Published Lambda versions pin these revisions. When true, the operator must deregister retained revisions after all jobs finish and the rollback window closes; destroying the current revision does not clean prior retained revisions."
  type        = bool
  default     = false
  nullable    = false
}

variable "gp_batch_image" {
  description = "Container image URI (ECR) for the geoprocessing Batch job. Defaults to the same image as the Lambda when empty."
  type        = string
  default     = ""
  validation {
    condition     = var.gp_batch_image == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9._-]*(:[0-9]+)?(/[A-Za-z0-9._-]+)+@sha256:[0-9a-f]{64}$", var.gp_batch_image))
    error_message = "gp_batch_image must be registry/repository@sha256:<64 lowercase hex>; mutable tags are refused."
  }
}

variable "gp_batch_workload_id" {
  description = "Stable WorkloadId the server's ControlPlane uses to select this Batch workload (ControlPlane:ExecutionWorkloads)."
  type        = string
  default     = "geoprocessing-batch"
}

variable "gp_batch_workload_name" {
  description = "Human-friendly workload name surfaced on the execution-workload catalog entry."
  type        = string
  default     = "Honua Geoprocessing (AWS Batch)"
}

variable "gp_batch_cpu_architecture" {
  description = "CPU architecture for the Fargate GP task (X86_64 or ARM64). ARM64 (Graviton) Fargate Spot is cheaper; match the image build."
  type        = string
  default     = "X86_64"

  validation {
    condition     = contains(["X86_64", "ARM64"], var.gp_batch_cpu_architecture)
    error_message = "gp_batch_cpu_architecture must be X86_64 or ARM64."
  }
}

variable "gp_batch_max_vcpus" {
  description = "Maximum aggregate vCPUs the GP Fargate Spot compute environment may scale to. Caps concurrent job throughput (and cost). Scales to zero between jobs."
  type        = number
  default     = 16
}

variable "gp_batch_data_bucket_arn" {
  description = "Optional S3 bucket ARN the GP job role may read/write (e.g. the FileStorage data bucket). Used as the policy resource when gp_batch_data_bucket_enabled is true."
  type        = string
  default     = ""
}

variable "gp_batch_data_bucket_enabled" {
  description = "Whether to grant the GP job role S3 access to gp_batch_data_bucket_arn. This is a separate plan-time-known boolean (rather than testing the ARN for emptiness) because callers typically pass a bucket ARN that is computed at apply time (e.g. aws_s3_bucket.x.arn); a count/for_each cannot depend on an apply-unknown value. Set true and provide gp_batch_data_bucket_arn together."
  type        = bool
  default     = false
}

# --- Custom-code GP egress isolation (two-phase + CodeArtifact) ----------------
# Phase 3 security hardening for CUSTOM-CODE geoprocessing jobs. The MVP GP Batch
# path runs dependency-restore (pip/git -> PyPI/GitHub) AND user code in ONE
# Fargate task with 443 to 0.0.0.0/0 (aws_security_group.batch). When this flag is
# on, the module provisions a TWO-PHASE separate-job model: a PROVISIONING job
# (restore via an AWS CodeArtifact pull-through cache reached over VPC endpoints +
# a tight GitHub allowlist) and a locked-down EXECUTION job (user code, NO
# dependency-registry / open-internet egress). A Fargate task has one ENI / one
# SG for its whole life, so the two egress postures MUST be two separate jobs/CEs.
# Requires enable_gp_batch = true. Off by default — the MVP coarse-allowlist path
# is unchanged. See infrastructure/terraform/docs/customcode-egress-isolation.md.

variable "enable_customcode_egress_isolation" {
  description = "Enable the two-phase custom-code GP egress-isolation model (separate PROVISIONING + EXECUTION Batch jobs, AWS CodeArtifact pull-through cache, CodeArtifact/STS/Secrets/S3 VPC endpoints, and locked-down execution SG). Requires enable_gp_batch. Off by default; the MVP coarse-allowlist GP path is unchanged when false. See docs/customcode-egress-isolation.md for the architecture and residual-risk writeup."
  type        = bool
  default     = false
}

variable "customcode_codeartifact_domain_name" {
  description = "Name of the AWS CodeArtifact domain that fronts the custom-code dependency pull-through cache. Two pull-through repositories are minted under it: <name>-pypi (public:pypi) and <name>-nuget (public:nuget-org). Only used when enable_customcode_egress_isolation is true."
  type        = string
  default     = "honua-customcode"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,48}[a-z0-9]$", var.customcode_codeartifact_domain_name))
    error_message = "customcode_codeartifact_domain_name must be 2-50 chars, lowercase alphanumeric or hyphen, and start with a letter (CodeArtifact domain naming)."
  }
}

variable "customcode_github_egress_cidrs" {
  description = "TIGHT HTTPS (443) egress allowlist for the PROVISIONING phase so it can git-clone the pinned dependency SHA from GitHub. EMPTY by default => NO GitHub egress at all (operators that restore purely from CodeArtifact leave it empty). Operators that need git-sourced deps set the GitHub IP ranges explicitly (see https://api.github.com/meta). This list is the documented residual-risk boundary: the provisioning phase can reach exactly these CIDRs and nothing else on the open internet. Only used when enable_customcode_egress_isolation is true."
  type        = list(string)
  default     = []
}

# --- GP job-definition POOL (size tiers) --------------------------------------
# Terraform provisions a DURABLE per-environment substrate, NOT a unique per-job
# config. Per-job sizing happens at RUNTIME: the server's AwsBatchComputeBackend
# overrides vCPU / memory / timeout / retry per job at SubmitJob time
# (ContainerOverrides + RetryStrategy + Timeout) with zero infra change, so
# terraform must NOT template those per job.
#
# The ONLY job-def knob SubmitJob cannot override is ephemeral (scratch) storage.
# So the module mints a fixed POOL of 4 job definitions (gp-s/m/l/xl, see
# local.gp_batch_tiers in batch.tf) differing ONLY by ephemeral storage
# (20/50/100/200 GiB); the server selects the tier per job. vCPU/memory are just
# job-def DEFAULTS (1 vCPU / 2048 MiB) the server overrides. There are
# intentionally NO per-job vcpus/memory/timeout/retry/ephemeral/gpu variables.

# --- GPU (substrate flag, out of scope) ---------------------------------------
# GPU is NOT supported on the Fargate-Spot path (GPU requires an EC2 / managed-EC2
# compute environment with a GPU instance type and an ECS-GPU AMI). Enabling it
# is a separate, opt-in GPU compute environment, out of scope for this substrate.
# This flag exists only to make that decision explicit; it provisions NOTHING
# today (no EC2/GPU resources). Leave false on the default Fargate-Spot path.
variable "gp_gpu_enabled" {
  description = "Out-of-scope placeholder for a future opt-in GPU compute environment. GPU is NOT supported on Fargate-Spot and this flag provisions no EC2/GPU resources today; leave false."
  type        = bool
  default     = false

  validation {
    condition     = var.gp_gpu_enabled == false
    error_message = "gp_gpu_enabled is a placeholder only — GPU compute environments are out of scope and not yet implemented. Leave it false."
  }
}

# --- Dedicated GP worker (GDAL) ECR repository --------------------------------
# Today GP reuses the Honua Lambda image and branches to the worker via
# HONUA_JOB_KIND. This optional repo gives the GP/GDAL worker its own image
# lifecycle (independent of the Lambda image cadence). Off by default so
# existing deploys are unchanged; the repo name is the same with or without the
# flag, so an operator can pre-create it, push, then enable.

variable "create_worker_gdal_repo" {
  description = "Create a dedicated worker-gdal ECR repository for the GP/GDAL worker image (separate from the Honua Lambda image). Off by default; GP defaults to reusing the Lambda image via HONUA_JOB_KIND."
  type        = bool
  default     = false
}

variable "worker_gdal_repo_image_tag_mutability" {
  description = "Image tag mutability for the worker-gdal ECR repository (MUTABLE or IMMUTABLE). IMMUTABLE is recommended so a pushed cert/job tag can never be silently overwritten."
  type        = string
  default     = "IMMUTABLE"

  validation {
    condition     = contains(["MUTABLE", "IMMUTABLE"], var.worker_gdal_repo_image_tag_mutability)
    error_message = "worker_gdal_repo_image_tag_mutability must be MUTABLE or IMMUTABLE."
  }
}

variable "worker_gdal_repo_max_image_count" {
  description = "Number of most-recent images the worker-gdal ECR lifecycle policy retains (older untagged/extra images are expired to control storage cost)."
  type        = number
  default     = 10

  validation {
    condition     = var.worker_gdal_repo_max_image_count >= 1
    error_message = "worker_gdal_repo_max_image_count must be at least 1."
  }
}

variable "worker_gdal_repo_force_delete" {
  description = "Allow terraform destroy to delete the worker-gdal ECR repository even when it still contains images. Convenient for ephemeral cert environments; leave false for anything durable."
  type        = bool
  default     = false
}

# --- Custom-code (untrusted user code) AWS Batch substrate --------------------
# A SEPARATE, deliberately HARDENED Batch family for running untrusted user code
# (the custom-code python + dotnet runtimes). Mirrors the GP substrate's tiered,
# scale-to-zero, Fargate-Spot shape but with: EMPTY secrets/env on the job
# definition, a MINIMAL task role (no Secrets Manager, no RDS, only scoped
# artifact S3), and a constrained egress allowlist instead of open 0.0.0.0/0. The
# scoped HONUA_JOB_TOKEN (server-injected env) is the primary T1/T2 trust
# boundary; the egress allowlist is defense-in-depth. Full two-phase egress
# isolation is a Beta hardening (Phase 3). Off by default so existing deploys are
# unchanged.
#
# The runtime selector (customcode.runtime = python | dotnet) chooses ONLY the
# per-job image; both runtimes share the identical role/SG/queue hardening, so
# only the image inputs (customcode_batch_image / customcode_dotnet_batch_image)
# and the per-runtime ECR repo flags differ.

variable "enable_customcode_batch" {
  description = "Provision the SEPARATE, hardened AWS Batch (Fargate Spot) substrate for untrusted custom-code jobs (empty secrets, minimal task role, constrained egress). Off by default; independent of enable_gp_batch."
  type        = bool
  default     = false
}

variable "customcode_batch_image" {
  description = "Container image URI for the PYTHON custom-code worker (customcode.runtime=python). Required as an explicit digest pin when custom-code workers are enabled."
  type        = string
  default     = ""
  validation {
    condition     = var.customcode_batch_image == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9._-]*(:[0-9]+)?(/[A-Za-z0-9._-]+)+@sha256:[0-9a-f]{64}$", var.customcode_batch_image))
    error_message = "customcode_batch_image must be registry/repository@sha256:<64 lowercase hex>; mutable tags are refused."
  }
}

variable "customcode_dotnet_batch_image" {
  description = "Container image URI for the DOTNET custom-code worker (customcode.runtime=dotnet; honua-server #2196's worker-customcode-dotnet image). Required as an explicit digest pin when custom-code workers are enabled."
  type        = string
  default     = ""
  validation {
    condition     = var.customcode_dotnet_batch_image == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9._-]*(:[0-9]+)?(/[A-Za-z0-9._-]+)+@sha256:[0-9a-f]{64}$", var.customcode_dotnet_batch_image))
    error_message = "customcode_dotnet_batch_image must be registry/repository@sha256:<64 lowercase hex>; mutable tags are refused."
  }
}

variable "customcode_batch_cpu_architecture" {
  description = "CPU architecture for the custom-code Fargate task (X86_64 or ARM64). Match the worker image build."
  type        = string
  default     = "X86_64"

  validation {
    condition     = contains(["X86_64", "ARM64"], var.customcode_batch_cpu_architecture)
    error_message = "customcode_batch_cpu_architecture must be X86_64 or ARM64."
  }
}

variable "customcode_batch_max_vcpus" {
  description = "Maximum aggregate vCPUs the custom-code Fargate Spot compute environment may scale to. Caps concurrent untrusted-job throughput (and cost). Scales to zero between jobs."
  type        = number
  default     = 16
}

variable "customcode_artifact_bucket_arn" {
  description = "Deprecated compatibility input; ignored. Configure server-owned cloud storage for the authenticated artifact broker. No IAM permissions are granted to user code."
  type        = string
  default     = ""
}

variable "customcode_artifact_prefix" {
  description = "Deprecated compatibility input; ignored. Artifact object keys are assigned by the server's job/attempt-bound broker."
  type        = string
  default     = "customcode"
}

variable "customcode_egress_https_cidrs" {
  description = "CIDR allowlist for HTTPS (443) egress from untrusted custom-code tasks (PyPI/GitHub for pip+clone, the Honua API endpoint, the artifact S3). Empty defaults to the VPC CIDR only (in-VPC endpoints, no open internet). Use a tight allowlist for MVP; full two-phase egress isolation is Beta (Phase 3)."
  type        = list(string)
  default     = []
}

variable "customcode_egress_dns_cidrs" {
  description = "CIDR allowlist for DNS (UDP 53) egress so pip/clone can resolve allowlisted hosts. Empty defaults to the VPC CIDR (covers the AmazonProvidedDNS resolver). No open 0.0.0.0/0 DNS."
  type        = list(string)
  default     = []
}

variable "create_worker_customcode_repo" {
  description = "Create a dedicated worker-customcode-python ECR repository for the custom-code worker image (separate from the Lambda and worker-gdal images). Off by default; the repo name is stable so an operator can pre-create + push, then enable."
  type        = bool
  default     = false
}

variable "worker_customcode_repo_image_tag_mutability" {
  description = "Image tag mutability for the worker-customcode-python ECR repository (MUTABLE or IMMUTABLE). IMMUTABLE is recommended so a pushed worker tag can never be silently overwritten."
  type        = string
  default     = "IMMUTABLE"

  validation {
    condition     = contains(["MUTABLE", "IMMUTABLE"], var.worker_customcode_repo_image_tag_mutability)
    error_message = "worker_customcode_repo_image_tag_mutability must be MUTABLE or IMMUTABLE."
  }
}

variable "worker_customcode_repo_max_image_count" {
  description = "Number of most-recent images the worker-customcode-python ECR lifecycle policy retains (older images expired to control storage cost)."
  type        = number
  default     = 10

  validation {
    condition     = var.worker_customcode_repo_max_image_count >= 1
    error_message = "worker_customcode_repo_max_image_count must be at least 1."
  }
}

variable "worker_customcode_repo_force_delete" {
  description = "Allow terraform destroy to delete the worker-customcode-python ECR repository even when it still contains images. Convenient for ephemeral environments; leave false for anything durable."
  type        = bool
  default     = false
}

# --- honua-worker-etl ECR repository (ADR-0038 roadmap F) -----------------
# The heavyweight GDAL/PDAL/PROJ ETL worker image's dedicated repository,
# decoupled from the Honua Lambda image and the worker-gdal image. Off by
# default; the repository name is stable regardless of the flag so an operator
# can pre-create + push, then enable. Mirrors the worker-gdal repo variables.

variable "create_worker_etl_repo" {
  description = "Create a dedicated worker-etl ECR repository for the heavyweight GDAL/PDAL/PROJ ETL worker image (separate from the Honua Lambda image and the worker-gdal image). Off by default."
  type        = bool
  default     = false
}

variable "worker_etl_repo_image_tag_mutability" {
  description = "Image tag mutability for the worker-etl ECR repository (MUTABLE or IMMUTABLE). IMMUTABLE is recommended so a pushed cert/job tag can never be silently overwritten."
  type        = string
  default     = "IMMUTABLE"

  validation {
    condition     = contains(["MUTABLE", "IMMUTABLE"], var.worker_etl_repo_image_tag_mutability)
    error_message = "worker_etl_repo_image_tag_mutability must be MUTABLE or IMMUTABLE."
  }
}

variable "worker_etl_repo_max_image_count" {
  description = "Number of most-recent images the worker-etl ECR lifecycle policy retains (older untagged/extra images are expired to control storage cost)."
  type        = number
  default     = 10

  validation {
    condition     = var.worker_etl_repo_max_image_count >= 1
    error_message = "worker_etl_repo_max_image_count must be at least 1."
  }
}

variable "worker_etl_repo_force_delete" {
  description = "Allow terraform destroy to delete the worker-etl ECR repository even when it still contains images. Convenient for ephemeral cert environments; leave false for anything durable."
  type        = bool
  default     = false
}

variable "create_worker_customcode_dotnet_repo" {
  description = "Create a dedicated worker-customcode-dotnet ECR repository for the .NET custom-code worker image (honua-server #2196). Separate from the python custom-code, Lambda and worker-gdal images. Off by default; the repo name is stable so an operator can pre-create + push, then enable."
  type        = bool
  default     = false
}

variable "worker_customcode_dotnet_repo_image_tag_mutability" {
  description = "Image tag mutability for the worker-customcode-dotnet ECR repository (MUTABLE or IMMUTABLE). IMMUTABLE is recommended so a pushed worker tag can never be silently overwritten."
  type        = string
  default     = "IMMUTABLE"

  validation {
    condition     = contains(["MUTABLE", "IMMUTABLE"], var.worker_customcode_dotnet_repo_image_tag_mutability)
    error_message = "worker_customcode_dotnet_repo_image_tag_mutability must be MUTABLE or IMMUTABLE."
  }
}

variable "worker_customcode_dotnet_repo_max_image_count" {
  description = "Number of most-recent images the worker-customcode-dotnet ECR lifecycle policy retains (older images expired to control storage cost)."
  type        = number
  default     = 10

  validation {
    condition     = var.worker_customcode_dotnet_repo_max_image_count >= 1
    error_message = "worker_customcode_dotnet_repo_max_image_count must be at least 1."
  }
}

variable "worker_customcode_dotnet_repo_force_delete" {
  description = "Allow terraform destroy to delete the worker-customcode-dotnet ECR repository even when it still contains images. Convenient for ephemeral environments; leave false for anything durable."
  type        = bool
  default     = false
}

# --- Licensing mode --------------------------------------------------------
# The 2026.1 candidate ships with licensing DISABLED (operator ruling
# 2026-09-12; honua-server #4721): no license envelope, no validation, no
# capacity metering, every FeatureCatalog entitlement active. The module
# DECLARES that mode as Licensing__Mode=Disabled rather than relying on the
# absence of a license, because the server's own default is Mode=Enabled, which
# with no license source resolves to Community and gates editing/sync/streaming/
# geocoding.

variable "licensing_mode" {
  description = "Licensing deployment mode declared to the server as Licensing__Mode. Defaults to Disabled (the 2026.1 contract: no license, no metering, all entitlements active). Set to Enabled to load and validate a license; supplying one via enable_pro_license implies Enabled regardless of this value."
  type        = string
  default     = "Disabled"

  validation {
    condition     = contains(["Disabled", "Enabled"], var.licensing_mode)
    error_message = "licensing_mode must be \"Disabled\" or \"Enabled\" (the server rejects any other value at startup)."
  }
}

# --- Pro license (Secrets Manager delivery) -------------------------------
# Optional, off by default. When enabled, stores the signed Pro license
# envelope in a Secrets Manager secret, grants the Lambda role
# secretsmanager:GetSecretValue on it, and injects
# Licensing__LicenseContentSecretRef + Licensing__TrustedKeys__<keyId> so the
# server activates Pro (editing/sync/streaming/geocoding) without the ~2KB
# envelope having to fit Lambda's 4KB environment-variable limit. The server
# resolves the reference at startup and refuses to start if a paid deployment
# cannot resolve a valid license.
#
# This is the 2026.2 path. For 2026.1 leave it off: the module then creates no
# license secret, grants the execution role no access to one, and declares
# Licensing__Mode=Disabled (see licensing_mode).

variable "enable_pro_license" {
  description = "Deliver a signed Pro license to the Lambda via Secrets Manager and set Licensing__Mode=Enabled. Off by default; when off the deployment runs with licensing disabled (all entitlements active, no metering), NOT Community. Requires pro_license_trusted_public_key when enabled."
  type        = bool
  default     = false
}

# --- AI studio on Amazon Bedrock ------------------------------------------
# Optional, off by default. When enabled, grants the Lambda execution role
# least-privilege bedrock:InvokeModel / InvokeModelWithResponseStream on the
# Claude model the server's WorkflowGeneration uses, and injects the
# WorkflowGeneration__* env so the AI studio flows route to Bedrock. The server
# calls Bedrock via the Lambda execution role (AWS credential chain) — without
# this grant the AI console gets AccessDenied.

variable "enable_bedrock_ai" {
  description = "Grant the Lambda execution role bedrock:InvokeModel / InvokeModelWithResponseStream for the configured Claude model and route the server's AI studio (WorkflowGeneration) flows to Amazon Bedrock. Off by default so existing deploys are unchanged."
  type        = bool
  default     = false
}

variable "pro_license_content" {
  description = "The signed Pro license envelope JSON (the relabeled, hyphen-free keyId envelope, e.g. keyId=honuademo2026q2). Stored in a dedicated Secrets Manager secret and referenced by Licensing__LicenseContentSecretRef. OPTIONAL: leave empty to keep the envelope's VALUE managed outside Terraform (staged directly in Secrets Manager). When empty, this module never reads or writes the secret's value and no aws_secretsmanager_secret_version is created. Mutually exclusive with pro_license_secret_arn."
  type        = string
  default     = ""
  sensitive   = true
}

# Adopt-by-ARN: point the module at a Secrets Manager secret that already exists
# and is managed entirely outside Terraform (created and populated out-of-band).
# The module then provisions NO secret and NO secret version for the license — it
# only wires the reference into the Lambda environment
# (Licensing__LicenseContentSecretRef) and grants the execution role
# secretsmanager:GetSecretValue on this exact ARN.
#
# This is the delivery mode for signed envelopes that must never transit a
# terraform.tfvars, a plan file, or state: Terraform learns the secret's ARN
# (not secret) and nothing else. Because the secret is not in state, a later
# `enable_pro_license = false` — or a `terraform destroy` — cannot delete the
# envelope. Leave empty to have the module create and own <name>/license-pro.
variable "pro_license_secret_arn" {
  description = "ARN of an EXISTING Secrets Manager secret holding the signed Pro license envelope, managed outside Terraform. When set, the module creates no secret and no secret version; it only injects Licensing__LicenseContentSecretRef and grants the Lambda role GetSecretValue on this ARN. Mutually exclusive with pro_license_content. Leave empty to have the module create and own <name>/license-pro."
  type        = string
  default     = ""

  validation {
    condition     = trimspace(var.pro_license_secret_arn) == "" || can(regex("^arn:aws[a-zA-Z-]*:secretsmanager:", var.pro_license_secret_arn))
    error_message = "pro_license_secret_arn must be a Secrets Manager secret ARN (arn:aws:secretsmanager:...) or empty."
  }
}

variable "pro_license_key_id" {
  description = "The license signing keyId as relabeled in the envelope. Must be hyphen-free so it is a legal Lambda env var name segment (Licensing__TrustedKeys__<keyId>). Defaults to the demo key."
  type        = string
  default     = "honuademo2026q2"

  validation {
    condition     = can(regex("^[A-Za-z_][A-Za-z0-9_]*$", var.pro_license_key_id))
    error_message = "pro_license_key_id must be a valid environment-variable name segment (letters, digits, underscore; no hyphens)."
  }
}

variable "pro_license_trusted_keys_secret_arn" {
  description = "Exact ARN of an existing Secrets Manager secret with a JSON object mapping license key IDs to raw ML-DSA-65 public keys (base64url: prefix or standard base64). Use the default Secrets Manager encryption key. Terraform reads no secret value. Mutually exclusive with pro_license_trusted_public_key."
  type        = string
  default     = ""

  validation {
    condition     = trimspace(var.pro_license_trusted_keys_secret_arn) == "" || can(regex("^arn:aws[a-z-]*:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+-[A-Za-z0-9]{6}$", trimspace(var.pro_license_trusted_keys_secret_arn)))
    error_message = "pro_license_trusted_keys_secret_arn must be an exact Secrets Manager secret ARN including its suffix, or empty."
  }
}

variable "pro_license_trusted_public_key" {
  description = "Inline raw ML-DSA-65 public key with a base64url: prefix for pro_license_key_id. Prefer pro_license_trusted_keys_secret_arn to support key rotation and keep Lambda under its environment limit."
  type        = string
  default     = ""
}

variable "bedrock_ai_model" {
  description = "Bedrock model id the server's WorkflowGeneration uses. Defaults to the cross-region Claude Sonnet 4.6 inference profile; Claude and OpenAI GPT models on Bedrock are accepted (the `us.` prefix routes across us-east-1/us-east-2/us-west-2). The IAM grant is scoped to this model's inference-profile + foundation-model ARNs."
  type        = string
  default     = "us.anthropic.claude-sonnet-4-6"
  validation {
    condition     = can(regex("^(us[.])?(anthropic[.]claude-[a-z0-9-]+(-v[0-9]+:[0-9]+)?|openai[.]gpt-[a-z0-9.-]+)$", var.bedrock_ai_model))
    error_message = "Pin an exact Claude or OpenAI GPT Bedrock model id or us. inference profile; wildcards and arbitrary ARN grants are forbidden."
  }
}

variable "bedrock_ai_region" {
  description = "AWS region the server invokes Bedrock in (WorkflowGeneration provider Region). Defaults to us-west-2."
  type        = string
  default     = "us-west-2"
}

variable "bedrock_ai_max_tokens" {
  description = "Max output tokens for Bedrock AI generation (WorkflowGeneration provider MaxTokens)."
  type        = number
  default     = 4096

  validation {
    condition     = var.bedrock_ai_max_tokens >= 256 && var.bedrock_ai_max_tokens <= 32768
    error_message = "bedrock_ai_max_tokens must be between 256 and 32768 (server-side WorkflowGeneration validation range)."
  }
}

variable "bedrock_ai_timeout_seconds" {
  description = "Per-request timeout for Bedrock AI generation (WorkflowGeneration provider TimeoutSeconds)."
  type        = number
  default     = 120

  validation {
    condition     = var.bedrock_ai_timeout_seconds >= 5 && var.bedrock_ai_timeout_seconds <= 300
    error_message = "bedrock_ai_timeout_seconds must be between 5 and 300 (server-side WorkflowGeneration validation range)."
  }
}

variable "studio_ai_proxy_limits" {
  description = "Optional Studio AI proxy size limits, published in the runtime settings document only when Bedrock is enabled. Null fields keep the server defaults (MaxPromptCharacters 128000, MaxRequestBytes/MaxEventBytes/MaxResponseBytes per StudioAiProxyConfiguration). The genuine-model canary raises all four; the release harness passes this object when the root declares it. The Lambda environment cannot hold the four variables on the Redis-on cell."
  type = object({
    max_prompt_characters = optional(number)
    max_request_bytes     = optional(number)
    max_event_bytes       = optional(number)
    max_response_bytes    = optional(number)
  })
  default = null

  validation {
    condition = var.studio_ai_proxy_limits == null ? true : alltrue([
      try(var.studio_ai_proxy_limits.max_prompt_characters, null) == null ? true : (var.studio_ai_proxy_limits.max_prompt_characters >= 1000 && var.studio_ai_proxy_limits.max_prompt_characters <= 500000),
      try(var.studio_ai_proxy_limits.max_request_bytes, null) == null ? true : (var.studio_ai_proxy_limits.max_request_bytes >= 1024 && var.studio_ai_proxy_limits.max_request_bytes <= 16777216),
      try(var.studio_ai_proxy_limits.max_event_bytes, null) == null ? true : (var.studio_ai_proxy_limits.max_event_bytes >= 1024 && var.studio_ai_proxy_limits.max_event_bytes <= 16777216),
      try(var.studio_ai_proxy_limits.max_response_bytes, null) == null ? true : (var.studio_ai_proxy_limits.max_response_bytes >= 1024 && var.studio_ai_proxy_limits.max_response_bytes <= 33554432),
    ])
    error_message = "studio_ai_proxy_limits: max_prompt_characters 1000-500000; byte limits 1 KiB-16 MiB (response up to 32 MiB)."
  }
}

# Amazon Location Service geocoding — replaces an external Nominatim provider
# for VPCs with no NAT/internet-gateway egress (honua-server#2948). Off by
# default. When enabled, the module provisions an Amazon Location place index,
# grants the Lambda role least-privilege geo:Search*/DescribePlaceIndex on it,
# and routes Geocoding__DefaultProvider to amazon-location. The service is
# reached over AWS's private network via a VPC interface endpoint
# (com.amazonaws.<region>.geo) — see the calling example root for that
# endpoint (regional, VPC-specific, so it is not provisioned here).

variable "enable_amazon_location_geocoding" {
  description = "Provision an Amazon Location place index and grant the Lambda role geo:SearchPlaceIndexForText / geo:SearchPlaceIndexForPosition / geo:SearchPlaceIndexForSuggestions / geo:DescribePlaceIndex on it, and route Geocoding__DefaultProvider to amazon-location (Nominatim is explicitly disabled to avoid a double network-timeout failover hazard in no-NAT VPCs). Off by default so existing deploys are unchanged. The caller must separately provision a VPC interface endpoint for com.amazonaws.<region>.geo if the Lambda has no general internet egress (see the aws-demo example's vpc-endpoints.tf for the pattern)."
  type        = bool
  default     = false
}

variable "amazon_location_place_index_name" {
  description = "Name of the Amazon Location place index to create. Defaults to '<name_prefix>-<environment>-geocode' when empty. Must be unique per account+region."
  type        = string
  default     = ""
}

variable "amazon_location_data_source" {
  description = "Amazon Location place index DataSource: \"Esri\" or \"Here\" (the values the Amazon Location API accepts). Determines the results' licensing/attribution and Amazon Location's per-request pricing."
  type        = string
  default     = "Esri"

  validation {
    condition     = contains(["Esri", "Here"], var.amazon_location_data_source)
    error_message = "amazon_location_data_source must be \"Esri\" or \"Here\"."
  }
}

variable "amazon_location_intended_use" {
  description = "Amazon Location place index DataSourceConfiguration.IntendedUse. \"SingleUse\" (default) permits real-time geocoding/reverse-geocoding without storing or caching results and is the right choice for the demo's live geocoding proxy. \"Storage\" is required only if results are persisted (e.g. bulk geocode-and-save workflows), and costs more per request."
  type        = string
  default     = "SingleUse"

  validation {
    condition     = contains(["SingleUse", "Storage"], var.amazon_location_intended_use)
    error_message = "amazon_location_intended_use must be \"SingleUse\" or \"Storage\"."
  }
}

variable "amazon_location_max_results" {
  description = "Default max results the server requests per Amazon Location geocode call (server-side GeocodeProviderCapabilities.MaxResultsPerRequest is already capped at 50 for this provider; this only affects the env-advertised default)."
  type        = number
  default     = 10
}

# --- Control-plane event triggers (TriggerMode=Event) ---------------------
# Optional, off by default. When enabled, provisions a reconcile Lambda fired by
# EventBridge on Batch job state changes plus a backstop Lambda fired every ~2
# minutes by EventBridge Scheduler, so the control plane reconciles event-driven
# (no always-on in-process timer). Both Lambdas reuse the server image and the
# API host's DI env, and add ControlPlane__TriggerMode=Event.

variable "enable_control_plane_events" {
  description = "Provision the event-driven control-plane reconcile path: a reconcile Lambda fired by EventBridge on Batch job state changes and a backstop Lambda fired every ~2 minutes by EventBridge Scheduler, with ControlPlane__TriggerMode=Event. Off by default so existing deploys are unchanged."
  type        = bool
  default     = false
}

variable "control_plane_events_image" {
  description = "Container image URI (ECR) for the control-plane reconcile/backstop Lambdas. Defaults to the same image as the API Lambda (var.image) when empty; both event handlers are selected at runtime via HONUA_CONTROL_PLANE_LAMBDA_HANDLER, so the image must bundle the batch-event and backstop entrypoints."
  type        = string
  default     = ""
  validation {
    condition     = var.control_plane_events_image == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9._-]*(:[0-9]+)?(/[A-Za-z0-9._-]+)+@sha256:[0-9a-f]{64}$", var.control_plane_events_image))
    error_message = "control_plane_events_image must be registry/repository@sha256:<64 lowercase hex>; mutable tags are refused."
  }
}

variable "control_plane_events_memory_size" {
  description = "Memory (MB) for the control-plane reconcile/backstop Lambdas."
  type        = number
  default     = 1024
}

variable "control_plane_events_timeout_seconds" {
  description = "Timeout (seconds) for the control-plane reconcile/backstop Lambdas. Not bound by the API Gateway 30s ceiling since these are invoked asynchronously by EventBridge / EventBridge Scheduler."
  type        = number
  default     = 120

  validation {
    condition     = var.control_plane_events_timeout_seconds >= 10 && var.control_plane_events_timeout_seconds <= 900
    error_message = "control_plane_events_timeout_seconds must be between 10 and 900 seconds."
  }
}

variable "control_plane_events_reserved_concurrent_executions" {
  description = "Legacy: one reserved concurrency for all three control-plane Lambdas (reconcile, backstop, scheduled tick). When set it overrides control_plane_reconcile_reserved_concurrency, control_plane_backstop_reserved_concurrency and control_plane_tick_reserved_concurrency; leave null to use those."
  type        = number
  default     = null

  validation {
    condition     = var.control_plane_events_reserved_concurrent_executions == null || try(var.control_plane_events_reserved_concurrent_executions >= 1, false)
    error_message = "control_plane_events_reserved_concurrent_executions must be null or at least 1 (0 would stop the functions)."
  }
}

variable "control_plane_reconcile_reserved_concurrency" {
  description = "Reserved concurrency for the control-plane reconcile (Batch job state change) Lambda. Each instance holds its own database pool (control_plane_db_max_pool_size) and keeps it while frozen, so this ceiling bounds the function's connections; invocations above it wait in Lambda's asynchronous queue. Ignored when control_plane_events_reserved_concurrent_executions is set."
  type        = number
  default     = 2
  nullable    = false

  validation {
    condition     = var.control_plane_reconcile_reserved_concurrency >= 1 && floor(var.control_plane_reconcile_reserved_concurrency) == var.control_plane_reconcile_reserved_concurrency
    error_message = "control_plane_reconcile_reserved_concurrency must be a whole number of at least 1 (0 would stop the function)."
  }
}

variable "control_plane_backstop_reserved_concurrency" {
  description = "Reserved concurrency for the control-plane backstop Lambda. Each instance holds its own database pool (control_plane_db_max_pool_size) and keeps it while frozen, so this ceiling bounds the function's connections; invocations above it wait in Lambda's asynchronous queue. Ignored when control_plane_events_reserved_concurrent_executions is set."
  type        = number
  default     = 1
  nullable    = false

  validation {
    condition     = var.control_plane_backstop_reserved_concurrency >= 1 && floor(var.control_plane_backstop_reserved_concurrency) == var.control_plane_backstop_reserved_concurrency
    error_message = "control_plane_backstop_reserved_concurrency must be a whole number of at least 1 (0 would stop the function)."
  }
}

variable "control_plane_tick_reserved_concurrency" {
  description = "Reserved concurrency for the control-plane scheduled-tick Lambda. Each instance holds its own database pool (control_plane_db_max_pool_size) and keeps it while frozen, so this ceiling bounds the function's connections; invocations above it wait in Lambda's asynchronous queue. Ignored when control_plane_events_reserved_concurrent_executions is set."
  type        = number
  default     = 1
  nullable    = false

  validation {
    condition     = var.control_plane_tick_reserved_concurrency >= 1 && floor(var.control_plane_tick_reserved_concurrency) == var.control_plane_tick_reserved_concurrency
    error_message = "control_plane_tick_reserved_concurrency must be a whole number of at least 1 (0 would stop the function)."
  }
}

variable "control_plane_scheduled_tick_schedules" {
  description = <<-EOT
    EventBridge Scheduler cadences for the PERIODIC (bucket-b) control-plane ticks (Phase 3). Each
    entry maps a tick KIND (matching Honua's ScheduledTickKind enum) to a schedule_expression
    (rate(...) or cron(...)). Under ControlPlane__TriggerMode=Event these schedules drive the
    server's idempotent per-tick bodies through the scheduled-tick Lambda/endpoint instead of an
    always-on in-process timer; under Poll the server hosts the timers and these are inert (the whole
    block is gated on enable_control_plane_events). Defaults mirror the in-process timer cadences:
    WorkflowSchedule ~1min, JobReconciliation ~1min, TileCacheExpiry/Eviction a few minutes, the
    cleanups hourly/30-min, DigestFlush a few minutes, OpsNotifications every minute. Override per environment as needed.
  EOT
  type        = map(string)
  default = {
    WorkflowSchedule     = "rate(1 minute)"
    JobReconciliation    = "rate(1 minute)"
    TileCacheExpiry      = "rate(5 minutes)"
    TileCacheEviction    = "rate(5 minutes)"
    WorkspaceCleanup     = "rate(1 hour)"
    FileStorageCleanup   = "rate(1 hour)"
    TemporaryFileCleanup = "rate(30 minutes)"
    DigestFlush          = "rate(5 minutes)"
    OpsNotifications     = "rate(1 minute)"
  }
}

# Allowlist for request-supplied secret references (honua-server #5055). The
# server section Security:RequestSecretReferences is deny-by-default: with all
# three lists empty the server resolves no secret reference named in a request
# (import credentials, workflow source steps, secure-connection registration),
# and does not resolve a reference stored on a secure connection at runtime.
# Server images that predate the setting ignore the rendered variables.
variable "request_secret_reference_allowed_environment_variables" {
  description = "Exact environment variable names a request may name as env:NAME (case-sensitive). Rendered as Security__RequestSecretReferences__AllowedEnvironmentVariables__<n>. Empty permits none."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for name in var.request_secret_reference_allowed_environment_variables : can(regex("^[A-Za-z_][A-Za-z0-9_]*$", name))
    ])
    error_message = "Each entry must be a valid environment variable name."
  }
}

variable "request_secret_reference_allowed_environment_variable_prefixes" {
  description = "Environment variable name prefixes a request may name as env:NAME, for example HONUA_IMPORT_. A prefix never matches a name containing a double underscore. Rendered as Security__RequestSecretReferences__AllowedEnvironmentVariablePrefixes__<n>. Empty permits none."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for prefix in var.request_secret_reference_allowed_environment_variable_prefixes : can(regex("^[A-Za-z_][A-Za-z0-9_]*$", prefix))
    ])
    error_message = "Each entry must be a valid environment variable name prefix."
  }
}

variable "request_secret_reference_allowed_secret_reference_prefixes" {
  description = "Whole-reference prefixes a request may name for the other providers, including the provider segment, for example aws:secretsmanager:honua/imports/. The provider segment is case-insensitive; the remainder is a case-sensitive prefix of the reference. Rendered as Security__RequestSecretReferences__AllowedSecretReferencePrefixes__<n>. Empty permits none."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for prefix in var.request_secret_reference_allowed_secret_reference_prefixes :
      length(prefix) <= 512 && can(regex("^[A-Za-z][A-Za-z0-9-]{0,31}:[^\\s{}$;]+$", prefix)) && lower(split(":", prefix)[0]) != "env"
    ])
    error_message = "Each entry must be '<provider>:<identifier-prefix>' for a non-environment provider."
  }
}

# Cloud authorization for the allowlist above. The allowlist only decides which
# request-supplied references the server will try to resolve; the server then
# reads them with its own runtime credentials, so an allowed aws:secretsmanager:
# reference outside this module's own secrets also needs an IAM grant. Keep
# these as narrow as the allowlist entries they back.
variable "request_secret_reference_secret_arns" {
  description = "Secrets Manager secret ARNs (a trailing * wildcard is allowed, e.g. arn:aws:secretsmanager:us-east-1:123456789012:secret:honua/imports/*) that the Lambda role and, when enable_gp_batch is set, the geoprocessing Batch job role may read with secretsmanager:GetSecretValue to resolve allowlisted request-supplied references. Empty grants nothing beyond the module's own secrets."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for arn in var.request_secret_reference_secret_arns : can(regex("^arn:aws[a-z-]*:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[^\\s*]+\\*?$", arn))
    ])
    error_message = "Each entry must be a Secrets Manager secret ARN in an explicit region and account; only a single trailing * wildcard is allowed."
  }
}

variable "request_secret_reference_kms_key_arns" {
  description = "Customer-managed KMS key ARNs that encrypt the secrets in request_secret_reference_secret_arns. Granted kms:Decrypt only while request_secret_reference_secret_arns is non-empty. Leave empty for secrets encrypted with the AWS-managed aws/secretsmanager key."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for arn in var.request_secret_reference_kms_key_arns : can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[A-Za-z0-9-]+$", arn))
    ])
    error_message = "Each entry must be a KMS key ARN."
  }
}

variable "permissions_boundary_arn" {
  description = "Operator-owned permissions boundary applied to every module-created IAM role. Required by the release-cell provisioning role."
  type        = string
  default     = null
  validation {
    condition     = var.permissions_boundary_arn == null ? true : can(regex("^arn:aws:iam::[0-9]{12}:policy/.+$", var.permissions_boundary_arn))
    error_message = "permissions_boundary_arn must be an IAM managed policy ARN."
  }
}

variable "use_batch_service_linked_role" {
  description = "Use the operator-precreated AWSServiceRoleForBatch instead of a module-created infrastructure role. Required when workload permissions boundaries and GP Batch are enabled; the workload boundary must not cap AWS Batch's control plane."
  type        = bool
  default     = false
}

variable "enable_rds_proxy" {
  description = "Put Amazon RDS Proxy in front of the module-managed PostgreSQL and route the API Lambda, control-plane event Lambdas and GP Batch jobs through it (rds-proxy.tf). Migrations, fixture seeding, the enable_postgis bootstrap and the db_connection_string / db_connection_secret_arn outputs keep the direct instance endpoint. Not supported with existing_db_endpoint. See the README's database connection budget."
  type        = bool
  default     = false
  nullable    = false
}

variable "rds_proxy_max_connections_percent" {
  description = "RDS Proxy ceiling on database connections, as a percentage of the instance's max_connections. The remainder stays free for direct sessions (migrations, PostGIS bootstrap, operators)."
  type        = number
  default     = 90
  nullable    = false

  validation {
    condition     = var.rds_proxy_max_connections_percent >= 1 && var.rds_proxy_max_connections_percent <= 100 && floor(var.rds_proxy_max_connections_percent) == var.rds_proxy_max_connections_percent
    error_message = "rds_proxy_max_connections_percent must be a whole number from 1 to 100."
  }
}

variable "rds_proxy_max_idle_connections_percent" {
  description = "Idle database connections RDS Proxy keeps open, as a percentage of the instance's max_connections. At most rds_proxy_max_connections_percent."
  type        = number
  default     = 50
  nullable    = false

  validation {
    condition     = var.rds_proxy_max_idle_connections_percent >= 0 && var.rds_proxy_max_idle_connections_percent <= 100 && floor(var.rds_proxy_max_idle_connections_percent) == var.rds_proxy_max_idle_connections_percent
    error_message = "rds_proxy_max_idle_connections_percent must be a whole number from 0 to 100."
  }
}

variable "rds_proxy_connection_borrow_timeout_seconds" {
  description = "Seconds a client waits for a free database connection when the proxy is at its ceiling, before the proxy returns an error (instead of PostgreSQL's 53300)."
  type        = number
  default     = 120
  nullable    = false

  validation {
    condition     = var.rds_proxy_connection_borrow_timeout_seconds >= 0 && var.rds_proxy_connection_borrow_timeout_seconds <= 3600 && floor(var.rds_proxy_connection_borrow_timeout_seconds) == var.rds_proxy_connection_borrow_timeout_seconds
    error_message = "rds_proxy_connection_borrow_timeout_seconds must be a whole number from 0 to 3600."
  }
}

variable "rds_proxy_set_role_session_defaults" {
  description = "With enable_rds_proxy: run ALTER ROLE <db_username> SET lock_timeout / statement_timeout / idle_in_transaction_session_timeout on the direct endpoint during apply (local-exec psql, like enable_postgis), so the server's Database__SessionSettings__Mode=role-defaults finds its session timeouts. Null (default) follows enable_postgis, because both need psql on the machine running Terraform and network access to the instance. When false, run the statements the server logs (event 5870) yourself; until then sessions run without those timeouts."
  type        = bool
  default     = null
}

variable "rds_proxy_idle_client_timeout_seconds" {
  description = "Seconds a client connection may sit idle before RDS Proxy closes it. This is what returns database connections held (and pinned) by frozen Lambda environments; AWS's default is 1800."
  type        = number
  default     = 600
  nullable    = false

  validation {
    condition     = var.rds_proxy_idle_client_timeout_seconds >= 1 && var.rds_proxy_idle_client_timeout_seconds <= 28800 && floor(var.rds_proxy_idle_client_timeout_seconds) == var.rds_proxy_idle_client_timeout_seconds
    error_message = "rds_proxy_idle_client_timeout_seconds must be a whole number from 1 to 28800."
  }
}

# --- Redis client timeouts (README: Redis connections) ---

variable "redis_connect_timeout_ms" {
  description = "connectTimeout (milliseconds) appended to the Redis connection string this module builds. Default 10000 ms: a cold Lambda instance opens its first TLS connection during startup, often in parallel with the database. Not applied to a caller-supplied redis_connection_string."
  type        = number
  default     = 10000
  nullable    = false

  validation {
    condition     = var.redis_connect_timeout_ms >= 1000 && var.redis_connect_timeout_ms <= 60000 && floor(var.redis_connect_timeout_ms) == var.redis_connect_timeout_ms
    error_message = "redis_connect_timeout_ms must be a whole number from 1000 to 60000."
  }
}

variable "redis_sync_timeout_ms" {
  description = "syncTimeout (milliseconds) appended to the Redis connection string this module builds. Default 10000, twice the StackExchange.Redis default of 5000, which has timed out under load (honua-server PR #4967). Not applied to a caller-supplied redis_connection_string."
  type        = number
  default     = 10000
  nullable    = false

  validation {
    condition     = var.redis_sync_timeout_ms >= 1000 && var.redis_sync_timeout_ms <= 60000 && floor(var.redis_sync_timeout_ms) == var.redis_sync_timeout_ms
    error_message = "redis_sync_timeout_ms must be a whole number from 1000 to 60000."
  }
}

variable "redis_keep_alive_seconds" {
  description = "keepAlive (seconds) appended to the Redis connection string this module builds, below the server-side idle timeout so idle connections are not dropped. Not applied to a caller-supplied redis_connection_string."
  type        = number
  default     = 60
  nullable    = false

  validation {
    condition     = var.redis_keep_alive_seconds >= 1 && var.redis_keep_alive_seconds <= 300 && floor(var.redis_keep_alive_seconds) == var.redis_keep_alive_seconds
    error_message = "redis_keep_alive_seconds must be a whole number from 1 to 300."
  }
}
