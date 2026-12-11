# Managed EC2 GPU Spot Batch substrate inputs (companion to gp_gpu_enabled in
# variables.tf). Consumed by gpu-batch-{iam,network,compute,governance}.tf.

variable "gpu_batch_image" {
  description = "Digest-pinned (@sha256:...) ECR image URI for the worker-nvidia-geoai GPU pack worker. Required when gp_gpu_enabled = true."
  type        = string
  default     = ""
}

variable "gpu_batch_workload_id" {
  description = "Stable WorkloadId registered under ControlPlane:ExecutionWorkloads for the Managed GPU Batch substrate."
  type        = string
  default     = "geoprocessing-gpu-batch"
}

variable "gpu_batch_workload_name" {
  description = "Human-friendly workload name surfaced on the GPU Batch execution-workload catalog entry."
  type        = string
  default     = "Honua GPU Geoprocessing (AWS Batch)"
}

variable "gpu_batch_instance_types" {
  description = "EC2 GPU instance types allowed in the Managed GPU Spot compute environment (broadened across L4, A10G, and T4 families for Spot capacity resilience)."
  type        = list(string)
  default     = ["g6.xlarge", "g5.xlarge", "g4dn.xlarge", "g6.2xlarge", "g5.2xlarge"]

  validation {
    condition     = length(var.gpu_batch_instance_types) > 0
    error_message = "gpu_batch_instance_types must include at least one EC2 GPU instance type."
  }
}

variable "gpu_batch_ami_type" {
  description = "AWS Batch EC2 GPU AMI type for the Managed GPU compute environment (ECS_AL2_NVIDIA or ECS_AL2023_NVIDIA)."
  type        = string
  default     = "ECS_AL2_NVIDIA"

  validation {
    condition     = contains(["ECS_AL2_NVIDIA", "ECS_AL2023_NVIDIA"], var.gpu_batch_ami_type)
    error_message = "gpu_batch_ami_type must be ECS_AL2_NVIDIA or ECS_AL2023_NVIDIA."
  }
}

variable "gpu_batch_max_vcpus" {
  description = "Maximum aggregate vCPUs the Managed GPU Spot compute environment may scale up to (cost ceiling; 16 vCPUs = up to 4x g5/g6/g4dn.xlarge)."
  type        = number
  default     = 16

  validation {
    condition     = var.gpu_batch_max_vcpus >= 4 && var.gpu_batch_max_vcpus <= 256 && floor(var.gpu_batch_max_vcpus) == var.gpu_batch_max_vcpus
    error_message = "gpu_batch_max_vcpus must be a whole number between 4 and 256."
  }
}

variable "gpu_batch_warm_min_vcpus" {
  description = "Minimum vCPUs kept warm in the Managed GPU Spot compute environment. Defaults to 0 (strict scale-to-zero, $0/hr idle). Set to e.g. 4 to keep one GPU node warm for low-latency raster GP."
  type        = number
  default     = 0

  validation {
    condition     = var.gpu_batch_warm_min_vcpus >= 0 && var.gpu_batch_warm_min_vcpus <= 256 && floor(var.gpu_batch_warm_min_vcpus) == var.gpu_batch_warm_min_vcpus
    error_message = "gpu_batch_warm_min_vcpus must be a whole number between 0 and 256."
  }
}

variable "gpu_batch_default_vcpus" {
  description = "Default vCPU allocation on the Managed GPU job definition (must not exceed gpu_batch_max_vcpus)."
  type        = number
  default     = 4

  validation {
    condition     = var.gpu_batch_default_vcpus >= 1 && var.gpu_batch_default_vcpus <= 256 && floor(var.gpu_batch_default_vcpus) == var.gpu_batch_default_vcpus
    error_message = "gpu_batch_default_vcpus must be a whole number between 1 and 256."
  }
}

variable "gpu_batch_default_memory_mib" {
  description = "Default memory allocation (MiB) on the Managed GPU job definition. Defaults to 12288 MiB to leave safe OS/ECS-agent registerable memory headroom on 16 GiB GPU nodes."
  type        = number
  default     = 12288

  validation {
    condition     = var.gpu_batch_default_memory_mib >= 1024 && var.gpu_batch_default_memory_mib <= 524288 && floor(var.gpu_batch_default_memory_mib) == var.gpu_batch_default_memory_mib
    error_message = "gpu_batch_default_memory_mib must be a whole number between 1024 and 524288 MiB."
  }
}

variable "gpu_batch_shm_mib" {
  description = "Shared memory size (/dev/shm, MiB) for PyTorch / DataLoader IPC (capped at 16384 MiB)."
  type        = number
  default     = 8192

  validation {
    condition     = var.gpu_batch_shm_mib >= 512 && var.gpu_batch_shm_mib <= 16384
    error_message = "gpu_batch_shm_mib must be between 512 and 16384 MiB."
  }
}

variable "gpu_batch_root_volume_gib" {
  description = "Encrypted gp3 root volume size (GiB) on Managed GPU Spot instances for CUDA layers and /work scratch."
  type        = number
  default     = 100

  validation {
    condition     = var.gpu_batch_root_volume_gib >= 50 && var.gpu_batch_root_volume_gib <= 500
    error_message = "gpu_batch_root_volume_gib must be between 50 and 500 GiB."
  }
}

variable "gpu_batch_attempt_timeout_seconds" {
  description = "Hard AWS Batch attempt timeout ceiling (seconds) for Managed GPU jobs."
  type        = number
  default     = 1800

  validation {
    condition     = var.gpu_batch_attempt_timeout_seconds >= 60 && var.gpu_batch_attempt_timeout_seconds <= 7200
    error_message = "gpu_batch_attempt_timeout_seconds must be between 60 and 7200 seconds."
  }
}

variable "gpu_batch_egress_https_cidrs" {
  description = "Explicit destination CIDRs for TCP/443 egress from Managed GPU workers. When non-empty, only these CIDRs (plus gpu_batch_egress_https_prefix_list_ids) are allowed. When empty, defaults to 0.0.0.0/0 (for NAT-backed private subnets so ECS agent registration, ECR pulls, CloudWatch Logs, and allowlisted STAC endpoints succeed) unless gpu_batch_egress_vpc_endpoints_only is true."
  type        = list(string)
  default     = []
}

variable "gpu_batch_egress_vpc_endpoints_only" {
  description = "Restrict default TCP/443 egress (when gpu_batch_egress_https_cidrs is empty) to the VPC CIDR only. Enable only when the VPC provisions ECS, ECR, CloudWatch Logs, and S3 gateway VPC endpoints (pair with gpu_batch_egress_https_prefix_list_ids for S3 ECR layers)."
  type        = bool
  default     = false
}

variable "gpu_batch_egress_https_prefix_list_ids" {
  description = "Optional AWS managed prefix list IDs (for example the regional S3 gateway endpoint pl-* prefix list) granted TCP/443 egress from Managed GPU workers for ECR layer pulls in VPC-endpoint-only subnets."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for id in var.gpu_batch_egress_https_prefix_list_ids : can(regex("^pl-[0-9a-f]+$", id))])
    error_message = "gpu_batch_egress_https_prefix_list_ids entries must be AWS prefix list IDs (pl-...)."
  }
}

variable "gpu_batch_log_group_kms_key_arn" {
  description = "Optional KMS key ARN encrypting the /aws/batch/<name>-gpu CloudWatch log group. Empty uses AWS-managed CloudWatch Logs encryption."
  type        = string
  default     = ""

  validation {
    condition     = var.gpu_batch_log_group_kms_key_arn == "" || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[A-Za-z0-9-]+$", var.gpu_batch_log_group_kms_key_arn))
    error_message = "gpu_batch_log_group_kms_key_arn must be an exact KMS key ARN or empty."
  }
}

variable "gpu_batch_weights_bucket_enabled" {
  description = "Grant the API Lambda role scoped s3:GetObject access to gpu_batch_weights_bucket_arn under gpu_batch_weights_prefix. Separate plan-time-known boolean gate because gpu_batch_weights_bucket_arn may be computed at apply time."
  type        = bool
  default     = false
}

variable "gpu_batch_weights_bucket_arn" {
  description = "S3 bucket ARN holding pinned model checkpoints read exclusively by the API Lambda weights broker (never granted to the GPU container). Used when gpu_batch_weights_bucket_enabled = true."
  type        = string
  default     = ""
}

variable "gpu_batch_weights_prefix" {
  description = "S3 key prefix under gpu_batch_weights_bucket_arn for pinned model weights (non-empty, no leading '/', no '..', trailing '/')."
  type        = string
  default     = "models/"

  validation {
    condition = (
      length(trimspace(var.gpu_batch_weights_prefix)) > 0 &&
      !startswith(var.gpu_batch_weights_prefix, "/") &&
      !strcontains(var.gpu_batch_weights_prefix, "..") &&
      endswith(var.gpu_batch_weights_prefix, "/") &&
      can(regex("^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*/$", var.gpu_batch_weights_prefix))
    )
    error_message = "gpu_batch_weights_prefix must be a non-empty relative S3 prefix ending with '/' containing no leading '/' or '..' segments (for example 'models/')."
  }
}

variable "gpu_batch_weights_kms_key_arn" {
  description = "Optional KMS key ARN encrypting objects under gpu_batch_weights_bucket_arn; when set with gpu_batch_weights_bucket_enabled = true, grants the API Lambda role kms:Decrypt on this key."
  type        = string
  default     = ""

  validation {
    condition     = var.gpu_batch_weights_kms_key_arn == "" || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[A-Za-z0-9-]+$", var.gpu_batch_weights_kms_key_arn))
    error_message = "gpu_batch_weights_kms_key_arn must be an exact KMS key ARN or empty."
  }
}

variable "gpu_batch_monthly_budget_usd" {
  description = "Monthly USD spend ceiling for the GPU compute AWS Budgets alarm (0 disables budget creation). Filters on TagKeyValue user:honua:workload$gpu-batch — activate the honua:workload cost-allocation tag once per AWS billing account."
  type        = number
  default     = 100

  validation {
    condition     = var.gpu_batch_monthly_budget_usd >= 0
    error_message = "gpu_batch_monthly_budget_usd must be non-negative."
  }
}

variable "gpu_batch_budget_alert_emails" {
  description = "Optional email addresses receiving 80% ACTUAL, 100% ACTUAL, and 100% FORECASTED AWS Budgets spend notifications for GPU compute."
  type        = list(string)
  default     = []
}

variable "gpu_batch_budget_sns_topic_arns" {
  description = "Optional SNS topic ARNs receiving AWS Budgets spend notifications (80%/100% ACTUAL, 100% FORECASTED) and GPU Batch CloudWatch alarm notifications."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for arn in var.gpu_batch_budget_sns_topic_arns : can(regex("^arn:aws[a-z-]*:sns:[a-z0-9-]+:[0-9]{12}:[A-Za-z0-9_.-]+$", arn))])
    error_message = "gpu_batch_budget_sns_topic_arns entries must be valid SNS topic ARNs."
  }
}

variable "create_worker_nvidia_geoai_repo" {
  description = "Create a dedicated worker-nvidia-geoai ECR repository for digest-pinned GPU pack images. Off by default."
  type        = bool
  default     = false
}

variable "worker_nvidia_geoai_repo_image_tag_mutability" {
  description = "Image tag mutability for the worker-nvidia-geoai ECR repository (IMMUTABLE recommended)."
  type        = string
  default     = "IMMUTABLE"

  validation {
    condition     = contains(["MUTABLE", "IMMUTABLE"], var.worker_nvidia_geoai_repo_image_tag_mutability)
    error_message = "worker_nvidia_geoai_repo_image_tag_mutability must be MUTABLE or IMMUTABLE."
  }
}

variable "worker_nvidia_geoai_repo_max_image_count" {
  description = "Number of most-recent images retained in the worker-nvidia-geoai ECR repository."
  type        = number
  default     = 10

  validation {
    condition     = var.worker_nvidia_geoai_repo_max_image_count >= 1
    error_message = "worker_nvidia_geoai_repo_max_image_count must be at least 1."
  }
}

variable "worker_nvidia_geoai_repo_force_delete" {
  description = "Allow terraform destroy to delete the worker-nvidia-geoai ECR repository when non-empty. Leave false in durable environments."
  type        = bool
  default     = false
}
