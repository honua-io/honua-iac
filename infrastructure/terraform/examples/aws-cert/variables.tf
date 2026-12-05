###############################################################################
# Inputs for the real-AWS certification tier (examples/aws-cert, honua-iac#2164).
###############################################################################

variable "region" {
  description = "AWS region for the certification stack."
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix used for resource names. Combined with environment yields the honua-cert-* surface."
  type        = string
  default     = "honua-cert"
}

variable "environment" {
  description = "Environment name. 'cert' yields honua-cert-cert-* ARNs."
  type        = string
  default     = "cert"
}

variable "tags" {
  description = "Additional tags merged onto every resource."
  type        = map(string)
  default     = {}
}

variable "honua_image" {
  description = "Lambda container image URI (ECR). Use the SHA-256 digest of a Lambda AOT image."
  type        = string
}

variable "honua_admin_password" {
  description = "Admin API password for Honua (minimum 32 characters). The module generates an independent connection-encryption master key."
  type        = string
  sensitive   = true
}

# Redis requires managed key custody or an explicitly selected legacy key-ring certificate.
variable "operation_key_ring_certificate_secret_arn" {
  description = "Complete ARN of the operator-owned Secrets Manager PKCS#12 key-ring secret for this cert stack. Required for Redis when managed key custody is absent. Use the AWS-managed Secrets Manager encryption key. Only the ARN enters Terraform."
  type        = string
  default     = ""

  validation {
    condition     = var.operation_key_ring_certificate_secret_arn == "" || can(regex("^arn:aws[a-z-]*:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+-[A-Za-z0-9]{6}$", var.operation_key_ring_certificate_secret_arn))
    error_message = "Supply the exact key-ring secret ARN including its six-character suffix, not a shorthand, wildcard, selector, or private-key material."
  }
}

variable "audit_chain_key_secret_arn" {
  description = "Optional complete ARN of the operator-owned audit hash-chain key secret in this cert account/region, encrypted with the AWS-managed Secrets Manager key. Supply it for a healthy audit verification check; preserve the existing key for a deployment with audit history. Only the ARN enters Terraform."
  type        = string
  default     = ""

  validation {
    condition     = var.audit_chain_key_secret_arn == "" || can(regex("^arn:aws[a-z-]*:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+-[A-Za-z0-9]{6}$", var.audit_chain_key_secret_arn))
    error_message = "audit_chain_key_secret_arn must be an exact Secrets Manager secret ARN including its suffix, or empty; never a shorthand, wildcard, selector, or key material."
  }
}

variable "db_password" {
  description = "PostgreSQL admin password. Leave null to auto-generate."
  type        = string
  sensitive   = true
  default     = null
}

# --- GP Batch substrate ----------------------------------------------------
# Only substrate-level inputs live here. Per-job sizing (vCPU/memory/timeout/
# retry) is a runtime SubmitJob override applied by the server — NOT a terraform
# variable — and ephemeral storage is fixed by the job-def size-tier pool the
# module mints. So there are intentionally no per-job gp_batch_* knobs.

variable "gp_batch_image" {
  description = "ECR image URI for the GP/GDAL worker. Defaults to honua_image (HONUA_JOB_KIND branch) when empty. Substrate-level: every tier in the job-def pool uses this image."
  type        = string
  default     = ""
}

variable "gp_batch_cpu_architecture" {
  description = "CPU architecture for the cert GP Fargate task (X86_64 or ARM64). Must match the GP image build."
  type        = string
  default     = "X86_64"
}

variable "gp_batch_workload_id" {
  description = "Stable workload identifier for the GP Batch substrate (ControlPlane:ExecutionWorkloads selector)."
  type        = string
  default     = "geoprocessing-batch"
}

variable "gp_batch_workload_name" {
  description = "Human-readable name for the GP Batch workload."
  type        = string
  default     = "Honua Geoprocessing (AWS Batch)"
}

variable "gp_batch_max_vcpus" {
  description = "Max vCPUs ceiling for the GP Fargate-Spot compute environment."
  type        = number
  default     = 16
}

variable "create_worker_gdal_repo" {
  description = "Create the dedicated worker-gdal ECR repository for the cert GP worker image."
  type        = bool
  default     = true
}

# --- Custom-code (untrusted) Batch substrate -------------------------------
# A SEPARATE, hardened Batch family for untrusted user code: empty secrets, a
# minimal task role (scoped artifact S3 only, no DB/secrets), a constrained
# egress allowlist. Off by default in cert; the scoped HONUA_JOB_TOKEN is the
# trust boundary. Only substrate-level inputs live here (per-job sizing is a
# runtime SubmitJob override; tiers are fixed by the module's size pool).

variable "enable_customcode_batch" {
  description = "Provision the hardened custom-code (untrusted) Batch substrate in the cert stack. Off by default."
  type        = bool
  default     = false
}

variable "customcode_batch_image" {
  description = "ECR image URI for the PYTHON custom-code worker (customcode.runtime=python). Required as an explicit digest pin when custom-code workers are enabled."
  type        = string
  default     = ""
}

variable "customcode_dotnet_batch_image" {
  description = "ECR image URI for the DOTNET custom-code worker (customcode.runtime=dotnet; honua-server #2196). Required as an explicit digest pin when custom-code workers are enabled."
  type        = string
  default     = ""
}

variable "customcode_batch_cpu_architecture" {
  description = "CPU architecture for the custom-code Fargate task (X86_64 or ARM64). Must match the worker image build."
  type        = string
  default     = "X86_64"
}

variable "customcode_batch_max_vcpus" {
  description = "Max vCPUs ceiling for the custom-code Fargate-Spot compute environment."
  type        = number
  default     = 16
}

variable "create_worker_customcode_repo" {
  description = "Create the dedicated worker-customcode-python ECR repository for the python custom-code worker image."
  type        = bool
  default     = false
}

variable "create_worker_customcode_dotnet_repo" {
  description = "Create the dedicated worker-customcode-dotnet ECR repository for the .NET custom-code worker image (honua-server #2196)."
  type        = bool
  default     = false
}

variable "customcode_egress_https_cidrs" {
  description = "CIDR allowlist for HTTPS egress from untrusted custom-code tasks (PyPI/GitHub/Honua API/artifact S3). Empty defaults to the VPC CIDR only (no open internet)."
  type        = list(string)
  default     = []
}

# --- ECS/ALB weighted-cutover certification cell ---------------------------
# Opt-in, billable-while-on. Provisions the minimal standing substrate the
# server's production AwsEcsAlbDeployBackend certifies against real ELBv2 + ECS
# APIs: an internal ALB with a weighted stable/canary listener rule and one
# Fargate service attached to both target groups. See ecs-alb-cert.tf.

variable "enable_ecs_alb_cert" {
  description = "Provision the ECS/ALB weighted-cutover certification cell (internal ALB + weighted stable/canary target groups + one smallest-Fargate service attached to both). OFF by default: while on it costs ~1 ALB (hourly + LCU) plus one 0.25 vCPU/512 MB Fargate task running ~24/7. The cert tests exercise the ELBv2/ECS control-plane APIs, so the ALB is internal (no public exposure)."
  type        = bool
  default     = false
}

# --- Certification budget guardrail ----------------------------------------

variable "monthly_budget_usd" {
  description = "Monthly cost ceiling (USD) for the certification account/stack. An SNS-backed budget alarm fires as spend approaches this."
  type        = number
  default     = 200

  validation {
    condition     = var.monthly_budget_usd > 0
    error_message = "monthly_budget_usd must be greater than 0."
  }
}

variable "budget_alert_emails" {
  description = "Email addresses subscribed to the budget SNS topic. Each receives a confirmation email it must accept before alerts deliver."
  type        = list(string)
  default     = []
}

variable "budget_alert_thresholds_percent" {
  description = "Percent-of-budget thresholds that trigger a notification (actual + forecasted)."
  type        = list(number)
  default     = [50, 80, 100]
}

# --- GitHub OIDC trust scoping (passed to the aws-github-oidc component) ----

variable "github_owner" {
  description = "GitHub org/owner allowed to assume the cert OIDC role."
  type        = string
  default     = "honua-io"
}

variable "github_repository" {
  description = "GitHub repository whose cert workflow may assume the role."
  type        = string
  default     = "honua-server"
}

variable "github_oidc_subjects" {
  description = "Exact OIDC `sub` values (StringEquals; components/aws-github-oidc refuses wildcards) allowed to assume the cert role. Overrides github_owner/github_repository when non-empty. The cert stack defaults to the tightest practical scope — the `cert` GitHub Environment on honua-io/honua-server — so the dispatched cert workflow MUST run in a GitHub Environment named `cert`. Override only to pin a different ref/environment."
  type        = list(string)
  default     = ["repo:honua-io/honua-server:environment:cert"]
}

variable "create_oidc_provider" {
  description = "Create the GitHub OIDC provider. Set false (and pass existing_oidc_provider_arn) if the account already has one."
  type        = bool
  default     = true
}

variable "existing_oidc_provider_arn" {
  description = "Existing GitHub OIDC provider ARN to reuse when create_oidc_provider = false."
  type        = string
  default     = ""
}

variable "lambda_preview_image_retention_count" {
  description = "Number of newest candidate-tagged Lambda certification images to retain in ECR."
  type        = number
  default     = 10

  validation {
    condition     = var.lambda_preview_image_retention_count >= 1 && floor(var.lambda_preview_image_retention_count) == var.lambda_preview_image_retention_count
    error_message = "lambda_preview_image_retention_count must be a positive integer."
  }
}

###############################################################################
# Certification serving fixture (release#282).
#
# The Lambda GA certification lane's serving smoke asserts ten named rows on
# `test_service/0` and writes its run-owned row to the scratch layer
# `test_service/10`, so the cert PostGIS must already carry honua-server's
# client-compat snapshot (tests/seed/client-compat-v1.sql). The database is
# reachable only from inside the VPC, so the seed is applied through the
# in-VPC postgis-bootstrap Lambda instead of by hand from an operator shell —
# which is what makes it a recorded, sha-pinned apply step rather than an
# unrecorded one. Leave both empty to skip fixture seeding entirely.
###############################################################################

variable "cert_fixture_seed_url" {
  description = "HTTPS URL of the certification serving fixture SQL, pinned to an immutable commit (e.g. https://raw.githubusercontent.com/honua-io/honua-server/<40-hex sha>/tests/seed/client-compat-v1.sql). Empty means no fixture has been pinned. To stop seeding a stack that has already been seeded, set cert_fixture_seed_enabled = false and leave this set: emptying it discards the record of what the database carries, and neither spelling removes a fixture already committed to the database."
  type        = string
  default     = ""

  validation {
    condition     = var.cert_fixture_seed_url == "" || startswith(var.cert_fixture_seed_url, "https://")
    error_message = "cert_fixture_seed_url must be an https URL (the bootstrap Lambda refuses any other scheme)."
  }

  # A raw.githubusercontent.com URL carrying a branch name rather than a commit
  # sha is exactly the unrecorded apply this variable exists to prevent: the
  # bytes behind it change without the Terraform input changing.
  #
  # The authority is normalized before the check because more than one spelling
  # reaches the same server: hostnames are case-insensitive, `:443` is https's
  # default port, and a `user@` prefix is ignored by the fetch. Matching the
  # literal lowercase host only would let `RAW.GITHUBUSERCONTENT.COM/...` or
  # `raw.githubusercontent.com:443/...` skip the pin check and still serve a
  # mutable branch URL.
  validation {
    condition = (
      !can(regex("^https://([^/@]*@)?raw\\.githubusercontent\\.com(:443)?/", lower(var.cert_fixture_seed_url))) ||
      can(regex("^https://([^/@]*@)?raw\\.githubusercontent\\.com(:443)?/[^/]+/[^/]+/[0-9a-f]{40}/", lower(var.cert_fixture_seed_url)))
    )
    error_message = "A raw.githubusercontent.com cert_fixture_seed_url must be pinned to a 40-hex commit sha, not a branch or tag."
  }
}

variable "cert_fixture_seed_sha256" {
  description = "Lowercase hex sha256 of the bytes at cert_fixture_seed_url. The bootstrap Lambda refuses to apply anything else, and changing it re-runs the seed."
  type        = string
  default     = ""

  validation {
    condition     = var.cert_fixture_seed_sha256 == "" || can(regex("^[0-9a-f]{64}$", var.cert_fixture_seed_sha256))
    error_message = "cert_fixture_seed_sha256 must be 64 lowercase hex characters."
  }
}

# Disabling seeding and forgetting what was seeded are different acts, and
# Terraform can only durably record the second one here: destroying the
# invocation performs no API call, so it cannot undo SQL already committed to
# RDS, and a resource that has left the configuration keeps no state to read
# back. The pinned inputs are therefore the record. Turning this off stops the
# stack re-applying the fixture while `cert_fixture_seed_url` and
# `cert_fixture_seed_sha256` stay set, so `cert_fixture_seed_source` still names
# the revision the database carries.
variable "cert_fixture_seed_enabled" {
  description = "Whether this apply invokes the certification fixture seed. Set false to stop seeding a stack that has already been seeded while keeping the pinned URL and digest — the database still carries the last fixture applied, and cert_fixture_seed_source keeps naming it. Seeding is already off whenever cert_fixture_seed_url is empty."
  type        = bool
  default     = true
}

variable "licensing_mode" {
  description = "Licensing deployment mode for the certification stack (module aws-serverless licensing_mode). Defaults to Disabled: the 2026.1 candidate certifies with licensing disabled — no license envelope, no capacity metering, every entitlement active — so GeoServices editing certification needs no license."
  type        = string
  default     = "Disabled"

  validation {
    condition     = contains(["Disabled", "Enabled"], var.licensing_mode)
    error_message = "licensing_mode must be \"Disabled\" or \"Enabled\"."
  }
}

# Pro license for the certification Lambda. Ruling A (2026-09-09) required an
# envelope because runs 28/29 failed deployed-phase addFeatures with an in-body
# 402 while the function ran Community. The 2026-09-12 ruling supersedes that
# for 2026.1: leave these unset and the stack declares Licensing__Mode=Disabled
# (no license secret, no execution-role grant). The inputs stay wired for the
# 2026.2 path. Reference an EXISTING secret (pro_license_secret_arn, e.g. a
# us-east-1 replica of the demo stack's license) so no license material is
# written here, in state outputs, or in logs.
variable "enable_pro_license" {
  description = "Deliver a signed Pro license to the certification Lambda via Secrets Manager and set Licensing__Mode=Enabled. Off by default: with no envelope the stack declares Licensing__Mode=Disabled (every entitlement active), not Community."
  type        = bool
  default     = false
}

variable "pro_license_secret_arn" {
  description = "ARN of an EXISTING Secrets Manager secret (same region as the stack) holding the signed Pro license envelope. When set, Terraform creates no secret and no version; it only injects Licensing__LicenseContentSecretRef and grants the Lambda role GetSecretValue on it."
  type        = string
  default     = ""

  validation {
    condition     = var.pro_license_secret_arn == "" || can(regex("^arn:aws[a-z-]*:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+-[A-Za-z0-9]{6}$", var.pro_license_secret_arn))
    error_message = "pro_license_secret_arn must be an exact Secrets Manager secret ARN including its suffix, or empty; never a shorthand, wildcard, or selector."
  }
}

variable "pro_license_content" {
  description = "Escape hatch: the signed Pro license envelope JSON for Terraform to store itself. Prefer pro_license_secret_arn. Never commit a value; set it only in the operator's local secret tfvars."
  type        = string
  default     = ""
  sensitive   = true
}

variable "pro_license_key_id" {
  description = "The license signing keyId as relabeled in the envelope (hyphen-free; it becomes the env-var segment Licensing__TrustedKeys__<keyId>)."
  type        = string
  default     = "honuademo2026q2"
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

variable "ecs_alb_image" {
  description = "Digest-pinned HTTP fixture image (port 80), required when enable_ecs_alb_cert is true."
  type        = string
  default     = ""
  validation {
    condition     = var.ecs_alb_image == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9._-]*(:[0-9]+)?(/[A-Za-z0-9._-]+)+@sha256:[0-9a-f]{64}$", var.ecs_alb_image))
    error_message = "ecs_alb_image must be digest-pinned."
  }
}

# Serving mode for the ECS/ALB cutover cell (honua-server#4414 defect 3). Off, the
# cell runs the HTTP fixture in ecs_alb_image on port 80 and certifies only the
# weighted-cutover control plane. On, ecs_alb_image must be a digest-pinned Honua
# server image: the task listens on 8080, health-checks /healthz/live, and boots
# with the same cert PostGIS, Redis, admin, master-key and key-ring secrets the
# standing certification Lambda resolves, so real-aws-certification.yml can
# certify Honua serving through the ALB data path.
variable "lambda_timeout_seconds" {
  description = "Timeout of the standing certification Lambda. The cold start (VPC attach, secret resolution, startup migrations) exceeds the 30 s API Gateway ceiling; the certification lane targets the alias Function URL."
  type        = number
  default     = 90
}

variable "retained_runtime_settings_documents" {
  description = "Immutable settings documents still pinned by published standing-function versions, keyed by SHA-256 (module aws-serverless). Before changing honua_image, copy the runtime_settings_retention_entry output's hash and document into this map; the module refuses to destroy an omitted entry."
  type        = map(string)
  default     = {}
}

variable "ecs_alb_serve_honua" {
  description = "Run a Honua server image (ecs_alb_image) behind the cutover ALB instead of the port-80 HTTP fixture."
  type        = bool
  default     = false
}

# The serving certification runs on GitHub-hosted runners, which cannot reach an
# internal ALB. Flipping this REPLACES the ALB, its listener and listener rule
# (new ARNs): update REALAWS_CERT_ALB_LISTENER_ARN from cert_alb_listener_arn
# after the apply.
variable "ecs_alb_internet_facing" {
  description = "Place the cutover ALB in the public subnets with an internet-facing scheme. Replaces the ALB and listener when changed."
  type        = bool
  default     = false
}

variable "ecs_alb_ingress_cidrs" {
  description = "CIDRs allowed to reach the cutover ALB on HTTP 80 when ecs_alb_internet_facing is true. Empty means the VPC CIDR only."
  type        = list(string)
  default     = []
}
