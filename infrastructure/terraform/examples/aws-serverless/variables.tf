variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name used in resource naming."
  type        = string
  default     = "it"

  validation {
    condition     = try(trimspace(var.environment) != "", false)
    error_message = "environment must contain a non-whitespace character for resource and operator-contract identity."
  }
}

variable "name_prefix" {
  description = "Prefix used for resource names."
  type        = string
  default     = "honuasl"

  validation {
    condition     = try(trimspace(var.name_prefix) != "", false)
    error_message = "name_prefix must contain a non-whitespace character for resource and operator-contract identity."
  }
}

variable "existing_vpc_id" {
  description = "Existing VPC ID to reuse."
  type        = string
  default     = ""
}

variable "existing_vpc_cidr" {
  description = "CIDR for existing_vpc_id."
  type        = string
  default     = ""
}

variable "existing_public_subnet_ids" {
  description = "Public subnet IDs in existing_vpc_id."
  type        = list(string)
  default     = []
}

variable "existing_private_subnet_ids" {
  description = "Private subnet IDs in existing_vpc_id."
  type        = list(string)
  default     = []
}

variable "honua_admin_password" {
  description = "Admin API password for Honua."
  type        = string
  sensitive   = true
}

variable "db_password" {
  description = "PostgreSQL admin password used for deterministic integration tests."
  type        = string
  sensitive   = true
  default     = null
}

variable "existing_db_endpoint" {
  description = "Existing PostgreSQL endpoint to reuse."
  type        = string
  default     = ""
}

variable "existing_db_port" {
  description = "Port of the reused PostgreSQL endpoint and existing_db_connection_string. The module-managed database remains on 5432."
  type        = number
  default     = 5432
  validation {
    condition     = var.existing_db_port >= 1 && var.existing_db_port <= 65535 && floor(var.existing_db_port) == var.existing_db_port
    error_message = "existing_db_port must be a whole TCP port from 1 to 65535."
  }
}

variable "existing_db_egress_cidrs" {
  description = "IPv4 CIDRs the server may reach on the database port when existing_db_endpoint is set. Empty (the default) means the VPC CIDR; list the database's range when it lives outside the VPC."
  type        = list(string)
  default     = []
}

variable "existing_db_connection_string" {
  description = "Existing PostgreSQL connection string to reuse."
  type        = string
  sensitive   = true
  default     = ""
}

variable "honua_image_uri" {
  description = "ECR image URI for Honua Lambda image (`*-lambda-aot` preferred; `*-lambda` debug fallback)."
  type        = string
}

variable "image_repository_policy_mode" {
  description = "\"owned\" (default) installs the Lambda retrieval policy on honua_image_uri's repository, which must be in this account and region. \"reuse\" consumes a shared repository whose owner already authorizes Lambda retrieval and never reads, writes or deletes its policy; certification cells installing from the standing honua-server repository must use reuse."
  type        = string
  default     = "owned"
  nullable    = false
}

variable "lambda_architectures" {
  description = "Lambda architectures. Defaults to x86_64, the architecture the 2026.1 platform manifest pins for Lambda (awsLambdaArchitecture: x86_64). Set [\"arm64\"] only with an independently verified arm64 image."
  type        = list(string)
  default     = ["x86_64"]
}

variable "lambda_alias_name" {
  description = "Stable Lambda alias used by API Gateway."
  type        = string
  default     = "live"
}

variable "lambda_alias_version" {
  description = "Optional published Lambda version to pin the stable alias to."
  type        = string
  default     = null
}

variable "retained_runtime_settings_documents" {
  description = "Previously published runtime settings entries to retain for Lambda rollback, copied from the runtime_settings_retention_entry output."
  type        = map(string)
  default     = {}
}

variable "db_publicly_accessible" {
  description = "Expose RDS publicly for integration testing."
  type        = bool
  default     = false
}

variable "db_additional_ingress_cidrs" {
  description = "Extra CIDRs allowed to connect to Postgres."
  type        = list(string)
  default     = []
}

variable "enable_postgis" {
  description = "Enable PostGIS and PostGIS Raster during apply."
  type        = bool
  default     = true
}

variable "postgis_readiness_max_attempts" {
  description = "Maximum readiness attempts before PostGIS enablement fails."
  type        = number
  default     = 90
}

variable "postgis_readiness_sleep_seconds" {
  description = "Seconds to sleep between PostgreSQL readiness attempts."
  type        = number
  default     = 10
}

variable "audit_chain_key_secret_kms_key_arn" {
  description = "Customer-managed KMS key ARN encrypting the audit-chain key secret. Leave empty for the AWS-managed aws/secretsmanager key."
  type        = string
  default     = ""
  nullable    = false
}

variable "audit_chain_key_secret_arn" {
  description = "ARN of an existing operator-owned Secrets Manager secret holding the base64 audit hash-chain key (at least 32 decoded bytes). Recommended for Production; the module validates the ARN. Never pass the key itself in tfvars."
  type        = string
  default     = ""
  nullable    = false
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

variable "skip_migrations" {
  description = "Skip migrations on Lambda startup (default true). The database must then be migrated out-of-band before serving; the migrate_* outputs carry the inputs for that step (see README, \"Migrations on the serverless root\")."
  type        = bool
  default     = true
}

variable "serving_closed" {
  description = "Hold the deployment closed until its database is migrated: reserved concurrency 0 on the API function and the control-plane event functions, so no request or event can start an instance against an unmigrated schema (honua-server#6750). With skip_migrations=true, apply a new deployment with true, run the out-of-band migration (migrate_* outputs), then apply again with false; only reserved concurrency changes. Default false."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Additional tags for resources."
  type        = map(string)
  default     = {}

  validation {
    condition     = try(alltrue([for key in keys(var.tags) : can(regex("^[ -~]+$", key))]), false)
    error_message = "Tag names must contain only printable ASCII characters and cannot be empty, as required by the canonical operator contract."
  }
}

variable "enable_dashboard" {
  description = "Create the CloudWatch serverless dashboard for the demo Lambda."
  type        = bool
  default     = false
}

variable "enable_xray_tracing" {
  description = "Enable X-Ray active tracing on the Lambda and the matching app-side flag."
  type        = bool
  default     = false
}

variable "enable_lambda_insights" {
  description = "Attach the CloudWatch Lambda Insights policy and dashboard widgets."
  type        = bool
  default     = false
}

variable "licensing_mode" {
  description = "Licensing deployment mode declared to the server as Licensing__Mode. Defaults to Disabled: the 2026.1 contract is no license envelope, no capacity metering, every entitlement active."
  type        = string
  default     = "Disabled"

  validation {
    condition     = contains(["Disabled", "Enabled"], var.licensing_mode)
    error_message = "licensing_mode must be \"Disabled\" or \"Enabled\"."
  }
}

variable "enable_pro_license" {
  description = "Deliver a signed Pro license to the Lambda via Secrets Manager and set Licensing__Mode=Enabled. Off by default; with no envelope the deployment runs with licensing disabled (all entitlements active), not Community."
  type        = bool
  default     = false
}

variable "enable_bedrock_ai" {
  description = "Grant the Lambda bedrock:InvokeModel for the configured Claude model and route the AI studio (WorkflowGeneration) flows to Amazon Bedrock."
  type        = bool
  default     = false
}

variable "pro_license_content" {
  description = "Signed Pro license envelope JSON (relabeled hyphen-free keyId). Required when enable_pro_license is true."
  type        = string
  default     = ""
  sensitive   = true
}

variable "pro_license_key_id" {
  description = "Hyphen-free license keyId as relabeled in the envelope (Licensing__TrustedKeys__<keyId>)."
  type        = string
  default     = "honuademo2026q2"
}

variable "pro_license_secret_arn" {
  description = "Exact ARN of an existing Secrets Manager secret holding the signed license envelope. Mutually exclusive with pro_license_content."
  type        = string
  default     = ""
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
  description = "Bedrock model id for the AI studio flows. Defaults to the cross-region Claude Sonnet 4.6 inference profile; Claude and OpenAI GPT models on Bedrock are accepted."
  type        = string
  default     = "us.anthropic.claude-sonnet-4-6"
}

variable "bedrock_ai_region" {
  description = "AWS region the server invokes Bedrock in. Defaults to us-west-2."
  type        = string
  default     = "us-west-2"
}

variable "enable_control_plane_events" {
  description = "Provision the event-driven control-plane reconcile path (EventBridge Batch-state-change reconcile Lambda + EventBridge Scheduler backstop Lambda, ControlPlane__TriggerMode=Event). Off by default."
  type        = bool
  default     = false
}

variable "control_plane_events_image" {
  description = "Optional dedicated image URI for the control-plane reconcile/backstop Lambdas. Defaults to the API image when empty."
  type        = string
  default     = ""
}

variable "control_plane_events_memory_size" {
  description = "Memory (MB) for the control-plane reconcile/backstop Lambdas."
  type        = number
  default     = 1024
}

variable "control_plane_events_timeout_seconds" {
  description = "Timeout (seconds) for the control-plane reconcile/backstop Lambdas."
  type        = number
  default     = 120
}

variable "control_plane_scheduled_tick_schedules" {
  description = "EventBridge Scheduler cadences for the PERIODIC control-plane ticks (Phase 3): map of tick kind -> rate(...)/cron(...) expression. Only used when enable_control_plane_events is true (TriggerMode=Event). Defaults mirror the in-process timer cadences."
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
    JobStoreRetention    = "rate(10 minutes)"
    OpsNotifications     = "rate(1 minute)"
  }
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
  description = "Optional Studio AI proxy size limits, passed through to the module. With Bedrock enabled the module publishes set fields in the runtime settings document. Null fields keep the server defaults (MaxPromptCharacters 128000, MaxRequestBytes/MaxEventBytes/MaxResponseBytes per StudioAiProxyConfiguration)."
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

variable "permissions_boundary_arn" {
  description = "Operator-owned boundary for every workload role in a certification cell."
  type        = string
  default     = null
}

variable "use_batch_service_linked_role" {
  description = "Use the operator-precreated AWS Batch service-linked role for bounded certification cells."
  type        = bool
  default     = false
}

variable "cors_allowed_origins" {
  description = "Browser origins allowed to call the API (for example the Honua Console/Studio origin), rendered as Cors__AllowedOrigins__<n>; the server answers CORS, API Gateway does not. Empty (default) configures no CORS; API-only cells need none."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "operations_policy_rules" {
  description = "Ordered first-match-wins operation policy rules passed to the module and rendered as Operations__Policy__Rules__<n>__<Field>. The server runs in Production, where Operations:Policy denies every typed operation (for example service.publish) unless a rule allows it. decision is Allow, RequireApproval, DryRunFirst or Deny; operation_id defaults to \"*\". Empty (default) keeps the fail-closed default."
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
}

variable "studio_end_user_authorization" {
  description = "Let any authenticated principal use the Studio authoring API subject to the server's per-resource Studio authorization; off = admins only (server default). Rendered as Studio__EndUserAuthorization__Enabled=true only when true."
  type        = bool
  default     = false
  nullable    = false
}

# --- GP on AWS Batch (Fargate Spot) -----------------------------------------
# The Lambda+Batch GA cell: the Lambda serves the API and geoprocessing/import
# jobs run on a scale-to-zero Fargate Spot Batch queue. Off by default.

variable "enable_gp_batch" {
  description = "Provision the AWS Batch (Fargate Spot) backend for geoprocessing/import jobs and wire it into the server's ControlPlane execution-workload catalog (the Lambda+Batch cell). Off by default."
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
  description = "Digest-pinned image (registry/repository@sha256:<64 hex>) for the GP Batch job. The container runs the image's own entrypoint. Use the generic ECS image for the Server profile and the standalone Honua.Worker.Gdal image for the GDAL profile. An empty Server image falls back to honua_image_uri."
  type        = string
  default     = ""
}

variable "gp_batch_runtime_profile" {
  description = "Batch image entrypoint: server for Honua.Server, gdal for pinned standalone Honua.Worker.Gdal."
  type        = string
  default     = "server"
  nullable    = false
}

variable "gp_batch_cpu_architecture" {
  description = "Fargate CPU architecture for the GP job (X86_64 or ARM64). Must match gp_batch_image. Defaults to X86_64, the architecture the 2026.1 platform manifest pins for the generic ECS image (awsEcsArchitecture: x86_64)."
  type        = string
  default     = "X86_64"
}

variable "gp_batch_max_vcpus" {
  description = "Maximum aggregate vCPUs the GP Fargate Spot compute environment may scale to. Caps concurrent jobs and cost; scales to zero between jobs."
  type        = number
  default     = 16
}

variable "gp_batch_data_bucket_arn" {
  description = "Optional S3 bucket ARN the GP job role may read and write. Only used when gp_batch_data_bucket_enabled is true."
  type        = string
  default     = ""
}

variable "gp_batch_data_bucket_enabled" {
  description = "Grant the GP job role S3 access to gp_batch_data_bucket_arn. A separate plan-time-known flag because the ARN may be unknown until apply; set both together."
  type        = bool
  default     = false
}

variable "gp_gpu_enabled" {
  description = "Enable the opt-in Managed EC2 GPU Spot Batch substrate for Honua GeoAI packs and GPU raster workloads. Off by default."
  type        = bool
  default     = false
}

variable "gpu_batch_image" {
  description = "Digest-pinned (@sha256:...) ECR image URI for the worker-nvidia-geoai GPU pack worker. Required when gp_gpu_enabled = true."
  type        = string
  default     = ""
}

variable "gpu_batch_instance_types" {
  description = "EC2 GPU instance types allowed in the Managed GPU Spot compute environment."
  type        = list(string)
  default     = ["g6.xlarge", "g5.xlarge", "g4dn.xlarge", "g6.2xlarge", "g5.2xlarge"]
}

variable "gpu_batch_ami_type" {
  description = "AWS Batch EC2 GPU AMI type (ECS_AL2_NVIDIA or ECS_AL2023_NVIDIA)."
  type        = string
  default     = "ECS_AL2_NVIDIA"
}

variable "gpu_batch_max_vcpus" {
  description = "Maximum aggregate vCPUs the Managed GPU Spot compute environment may scale up to."
  type        = number
  default     = 16
}

variable "gpu_batch_warm_min_vcpus" {
  description = "Minimum vCPUs kept warm in the Managed GPU Spot compute environment (0 = scale-to-zero)."
  type        = number
  default     = 0
}

variable "gpu_batch_default_vcpus" {
  description = "Default vCPU allocation on the Managed GPU job definition."
  type        = number
  default     = 4
}

variable "gpu_batch_default_memory_mib" {
  description = "Default memory allocation (MiB) on the Managed GPU job definition."
  type        = number
  default     = 12288
}

variable "gpu_batch_shm_mib" {
  description = "Shared memory size (/dev/shm, MiB) for PyTorch / DataLoader IPC."
  type        = number
  default     = 8192
}

variable "gpu_batch_root_volume_gib" {
  description = "Encrypted gp3 root volume size (GiB) on Managed GPU Spot instances."
  type        = number
  default     = 100
}

variable "gpu_batch_attempt_timeout_seconds" {
  description = "Hard AWS Batch attempt timeout ceiling (seconds) for Managed GPU jobs."
  type        = number
  default     = 1800
}

variable "gpu_batch_egress_https_cidrs" {
  description = "Explicit destination CIDRs for TCP/443 egress from Managed GPU workers. Empty defaults to 0.0.0.0/0 for NAT-backed subnets unless gpu_batch_egress_vpc_endpoints_only is true."
  type        = list(string)
  default     = []
}

variable "gpu_batch_egress_vpc_endpoints_only" {
  description = "Restrict default TCP/443 egress to the VPC CIDR only (requires ECS/ECR/CloudWatch/S3 VPC endpoints)."
  type        = bool
  default     = false
}

variable "gpu_batch_egress_https_prefix_list_ids" {
  description = "Optional AWS managed prefix list IDs (for example S3 gateway endpoint pl-*) granted TCP/443 egress from Managed GPU workers."
  type        = list(string)
  default     = []
}

variable "gpu_batch_log_group_kms_key_arn" {
  description = "Optional KMS key ARN encrypting the GPU Batch CloudWatch log group."
  type        = string
  default     = ""
}

variable "gpu_batch_weights_bucket_enabled" {
  description = "Grant the API Lambda role scoped s3:GetObject access to gpu_batch_weights_bucket_arn under gpu_batch_weights_prefix."
  type        = bool
  default     = false
}

variable "gpu_batch_weights_bucket_arn" {
  description = "S3 bucket ARN holding pinned model checkpoints read exclusively by the API Lambda weights broker."
  type        = string
  default     = ""
}

variable "gpu_batch_weights_prefix" {
  description = "S3 key prefix under gpu_batch_weights_bucket_arn for pinned model weights (must end with '/')."
  type        = string
  default     = "models/"
}

variable "gpu_batch_weights_kms_key_arn" {
  description = "Optional KMS key ARN encrypting objects under gpu_batch_weights_bucket_arn."
  type        = string
  default     = ""
}

variable "gpu_batch_monthly_budget_usd" {
  description = "Monthly USD spend ceiling for the GPU compute AWS Budgets alarm (0 disables budget creation)."
  type        = number
  default     = 100
}

variable "gpu_batch_budget_alert_emails" {
  description = "Optional email addresses receiving AWS Budgets spend notifications for GPU compute."
  type        = list(string)
  default     = []
}

variable "gpu_batch_budget_sns_topic_arns" {
  description = "Optional SNS topic ARNs receiving GPU AWS Budgets and CloudWatch alarm notifications."
  type        = list(string)
  default     = []
}

variable "create_worker_nvidia_geoai_repo" {
  description = "Create a dedicated worker-nvidia-geoai ECR repository for digest-pinned GPU pack images. Off by default."
  type        = bool
  default     = false
}

variable "enable_rds_proxy" {
  description = "Put Amazon RDS Proxy in front of the cell's PostgreSQL and route the Lambda functions and GP Batch jobs through it, so Lambda scale-out cannot exhaust the instance's connection slots. Migrations keep the direct endpoint. Off by default; see the module README's database connection budget."
  type        = bool
  default     = false
  nullable    = false
}

variable "rds_proxy_max_connections_percent" {
  description = "With enable_rds_proxy: the proxy's ceiling on database connections, as a percentage of the instance's max_connections. The remainder stays free for direct sessions (migrations and fixture seeding from the runner, the PostGIS bootstrap, operators). 70 suits a db.t3.micro cell whose runner migrates and seeds directly; see the module README's database connection budget."
  type        = number
  default     = 90
  nullable    = false

  validation {
    condition     = var.rds_proxy_max_connections_percent >= 1 && var.rds_proxy_max_connections_percent <= 100 && floor(var.rds_proxy_max_connections_percent) == var.rds_proxy_max_connections_percent
    error_message = "rds_proxy_max_connections_percent must be a whole number from 1 to 100."
  }
}

variable "rds_proxy_idle_client_timeout_seconds" {
  description = "With enable_rds_proxy: seconds a client connection may sit idle before the proxy closes it. This is what returns database connections held, and pinned, by frozen Lambda environments. A short value suits a small cell whose burst of new environments would otherwise keep every proxy connection pinned."
  type        = number
  default     = 600
  nullable    = false

  validation {
    condition     = var.rds_proxy_idle_client_timeout_seconds >= 1 && var.rds_proxy_idle_client_timeout_seconds <= 28800 && floor(var.rds_proxy_idle_client_timeout_seconds) == var.rds_proxy_idle_client_timeout_seconds
    error_message = "rds_proxy_idle_client_timeout_seconds must be a whole number from 1 to 28800."
  }
}

variable "rds_proxy_max_idle_connections_percent" {
  description = "With enable_rds_proxy: idle database connections the proxy keeps open, as a percentage of the instance's max_connections. At most rds_proxy_max_connections_percent."
  type        = number
  default     = 50
  nullable    = false

  validation {
    condition     = var.rds_proxy_max_idle_connections_percent >= 0 && var.rds_proxy_max_idle_connections_percent <= 100 && floor(var.rds_proxy_max_idle_connections_percent) == var.rds_proxy_max_idle_connections_percent
    error_message = "rds_proxy_max_idle_connections_percent must be a whole number from 0 to 100."
  }
}

variable "rds_proxy_connection_borrow_timeout_seconds" {
  description = "With enable_rds_proxy: seconds a client waits for a free database connection when the proxy is at its ceiling, before the proxy returns an error (instead of PostgreSQL's 53300)."
  type        = number
  default     = 120
  nullable    = false

  validation {
    condition     = var.rds_proxy_connection_borrow_timeout_seconds >= 0 && var.rds_proxy_connection_borrow_timeout_seconds <= 3600 && floor(var.rds_proxy_connection_borrow_timeout_seconds) == var.rds_proxy_connection_borrow_timeout_seconds
    error_message = "rds_proxy_connection_borrow_timeout_seconds must be a whole number from 0 to 3600."
  }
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

variable "file_storage_provider" {
  description = "Honua file storage provider: Local (server default; renders nothing) or AwsS3. AwsS3 makes the API Lambda, the control-plane event functions and the GP Batch workers share file_storage_aws_s3_bucket_name, which background imports on Batch require."
  type        = string
  default     = "Local"
}

variable "file_storage_aws_s3_bucket_name" {
  description = "Existing S3 bucket for shared Honua file storage. Required with file_storage_provider = AwsS3; the module grants access but does not create it."
  type        = string
  default     = ""
}

variable "file_storage_aws_s3_region" {
  description = "S3 bucket region. Leave empty to use region."
  type        = string
  default     = ""
}

variable "file_storage_aws_s3_key_prefix" {
  description = "Key prefix for Honua objects in the shared bucket; the IAM grants are scoped to it."
  type        = string
  default     = "honua"
}

variable "layer_publishing_materialization_timeout_seconds" {
  description = "Optional budget, in whole seconds, for the canonical snapshot copy a layer publish makes (honua-server LayerPublishing__MaterializationTimeoutSeconds, docs/reference/configuration/environment-variables.md; the server default is 300 when unset; valid 1-3600). Known issue in 2026.1-rc.2 (honua-server#6917): publishing a very large layer (about 300,000+ features) can exceed the default 300 s budget; set 600 to raise it. Null (default) sets nothing and keeps the server default."
  type        = number
  nullable    = true
  default     = null

  validation {
    condition     = var.layer_publishing_materialization_timeout_seconds == null || try(floor(var.layer_publishing_materialization_timeout_seconds) == var.layer_publishing_materialization_timeout_seconds && var.layer_publishing_materialization_timeout_seconds >= 1 && var.layer_publishing_materialization_timeout_seconds <= 3600, false)
    error_message = "layer_publishing_materialization_timeout_seconds must be null or a whole number of seconds from 1 to 3600 (honua-server's documented range)."
  }
}
