variable "region" {
  description = "Example region; select the deployment region by current spot price and set it explicitly."
  type        = string
  default     = "us-east-1"
}

variable "root_volume_gib" {
  description = "Build disk size. Server builds and test containers write tens of GiB per run."
  type        = number
  default     = 500
  validation {
    condition     = var.root_volume_gib >= 100 && var.root_volume_gib <= 2000
    error_message = "root_volume_gib must be between 100 and 2000."
  }
}

variable "allowed_ssh_cidrs" {
  description = "Explicit IPv4 CIDRs allowed to reach SSH; broad internet access is prohibited."
  type        = set(string)
  validation {
    condition = length(var.allowed_ssh_cidrs) > 0 && alltrue([
      for cidr in var.allowed_ssh_cidrs : can(cidrnetmask(cidr)) && try(tonumber(split("/", cidr)[1]) >= 24, false)
    ])
    error_message = "Supply valid IPv4 CIDRs of /24 or narrower (an operator address, ideally /32); broader SSH ranges are refused."
  }
}

variable "ssh_public_key" {
  description = "Public key for the ubuntu SSH account."
  type        = string
  validation {
    condition     = can(regex("^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)) [A-Za-z0-9+/=]+( .*)?$", trimspace(var.ssh_public_key)))
    error_message = "Supply an OpenSSH public key."
  }
}

variable "idle_stop_minutes" {
  description = "Scale the group to zero after this many minutes without observed build activity."
  type        = number
  default     = 30
  validation {
    condition     = var.idle_stop_minutes >= 10 && var.idle_stop_minutes % 5 == 0
    error_message = "idle_stop_minutes must be a multiple of 5 and at least 10."
  }
}

variable "nightly_stop_enabled" {
  description = "Stop the host unconditionally every night. Off by default: lanes build overnight, and a scheduled stop interrupts running builds. The idle stop already ends billing when the host is unused."
  type        = bool
  default     = false
}

variable "nightly_stop_cron" {
  description = "EventBridge Scheduler cron expression for the unconditional nightly stop, evaluated in nightly_stop_timezone. Avoid 02:00 local, which does not exist on the spring daylight-saving change."
  type        = string
  default     = "cron(0 3 * * ? *)"
}

variable "nightly_stop_timezone" {
  type    = string
  default = "America/Los_Angeles"
}

variable "monthly_budget_usd" {
  description = "Monthly EC2 compute cost that triggers email alerts (80% actual, 100% forecast). Alerts lag several hours and do not stop the host."
  type        = number
  default     = 75
}

variable "budget_alert_email" {
  description = "Email that receives the EC2 cost alerts."
  type        = string
  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.budget_alert_email))
    error_message = "Supply an email address."
  }
}

variable "gate_runner_enabled" {
  description = "Register ephemeral GitHub Actions runners for the honua-server PR Gate on this host. Requires the GitHub App credential in the gate runner parameter and the organization runner group described in the README."
  type        = bool
  default     = false
}

variable "gate_runner_repository" {
  description = "The only repository whose pull_request and exact trunk-branch workflows may assume the wake role; its owner is the organization the runners register with."
  type        = string
  default     = "honua-io/honua-server"
  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.gate_runner_repository))
    error_message = "Use owner/repository."
  }
}

variable "gate_runner_count" {
  description = "Concurrent gate jobs on the host, each in its own unprivileged account and resource slice."
  type        = number
  default     = 3
  validation {
    condition     = var.gate_runner_count >= 1 && var.gate_runner_count <= 4
    error_message = "gate_runner_count must be between 1 and 4."
  }
}

variable "gate_runner_cpu_quota_percent" {
  description = "CPU ceiling per gate runner, including its Docker containers (100 = one vCPU). Three default gate runners have a combined eighteen-vCPU ceiling; account for the heavy pool and lane builds separately."
  type        = number
  default     = 600
  validation {
    condition     = var.gate_runner_cpu_quota_percent >= 100 && var.gate_runner_cpu_quota_percent <= 1600
    error_message = "gate_runner_cpu_quota_percent must be between 100 and 1600."
  }
}

variable "gate_runner_memory_max_gib" {
  description = "Memory ceiling per gate runner, including its Docker containers."
  type        = number
  default     = 16
  validation {
    condition     = var.gate_runner_memory_max_gib >= 4 && var.gate_runner_memory_max_gib <= 24
    error_message = "gate_runner_memory_max_gib must be between 4 and 24."
  }
}

variable "heavy_runner_count" {
  description = "Ephemeral runners for honua-server heavy test shards (label honua-heavy, runner group honua-heavy), added only when gate_runner_enabled is true. Requires the runner group described in the README."
  type        = number
  default     = 20
  validation {
    condition     = var.heavy_runner_count >= 0 && var.heavy_runner_count <= 24 && floor(var.heavy_runner_count) == var.heavy_runner_count
    error_message = "heavy_runner_count must be an integer between 0 and 24."
  }
}

variable "heavy_runner_started_count" {
  description = "Heavy runners that start by themselves, at boot, after a convergence and on a plain resume. The others are installed but disabled. A host whose cores run two threads starts at most twelve, its measured limit."
  type        = number
  default     = 20
  validation {
    condition     = var.heavy_runner_started_count >= 0 && var.heavy_runner_started_count <= 20 && floor(var.heavy_runner_started_count) == var.heavy_runner_started_count
    error_message = "heavy_runner_started_count must be an integer between 0 and 20."
  }
}

variable "heavy_runner_cpu_quota_percent" {
  description = "CPU ceiling per heavy runner, including its Docker containers (100 = one vCPU). Twenty runners at the default are ceilings, not reservations. A host with 64 two-thread cores supports about twelve runners."
  type        = number
  default     = 800
  validation {
    condition     = var.heavy_runner_cpu_quota_percent >= 100 && var.heavy_runner_cpu_quota_percent <= 1600
    error_message = "heavy_runner_cpu_quota_percent must be between 100 and 1600."
  }
}

variable "heavy_runner_memory_max_gib" {
  description = "Memory ceiling per heavy runner, including its Docker containers. The default matches a GitHub-hosted runner."
  type        = number
  default     = 16
  validation {
    condition     = var.heavy_runner_memory_max_gib >= 4 && var.heavy_runner_memory_max_gib <= 24
    error_message = "heavy_runner_memory_max_gib must be between 4 and 24."
  }
}

variable "short_runner_count" {
  description = "Ephemeral runners for honua-server's short control jobs (label honua-short, runner group honua-heavy), each capped at 4 vCPUs and 8 GiB, added only when gate_runner_enabled is true."
  type        = number
  default     = 8
  validation {
    condition     = var.short_runner_count >= 0 && var.short_runner_count <= 12 && floor(var.short_runner_count) == var.short_runner_count
    error_message = "short_runner_count must be an integer between 0 and 12."
  }
}

variable "trunk_full_runner_count" {
  description = "Ephemeral runners that take only honua-server's trunk full CI run (label and runner group honua-trunk-full), added only when gate_runner_enabled is true. Requires the runner group described in the README."
  type        = number
  default     = 12
  validation {
    condition     = var.trunk_full_runner_count >= 0 && var.trunk_full_runner_count <= 12 && floor(var.trunk_full_runner_count) == var.trunk_full_runner_count
    error_message = "trunk_full_runner_count must be an integer between 0 and 12."
  }
}

variable "trunk_full_runner_cpu_quota_percent" {
  description = "CPU ceiling per trunk full-run runner, including its Docker containers (100 = one vCPU). The pool ceiling below binds first when all twelve are busy."
  type        = number
  default     = 800
  validation {
    condition     = var.trunk_full_runner_cpu_quota_percent >= 100 && var.trunk_full_runner_cpu_quota_percent <= 1600
    error_message = "trunk_full_runner_cpu_quota_percent must be between 100 and 1600."
  }
}

variable "trunk_full_runner_memory_max_gib" {
  description = "Memory ceiling per trunk full-run runner, including its Docker containers. The default matches a GitHub-hosted runner."
  type        = number
  default     = 16
  validation {
    condition     = var.trunk_full_runner_memory_max_gib >= 4 && var.trunk_full_runner_memory_max_gib <= 24
    error_message = "trunk_full_runner_memory_max_gib must be between 4 and 24."
  }
}

variable "trunk_full_pool_cpu_quota_percent" {
  description = "CPU ceiling for all trunk full-run runners together (100 = one vCPU). The default, 48 vCPUs, leaves 80 of a 128-vCPU host, or 48 of a 96-core one, to lane builds and the other runners."
  type        = number
  default     = 4800
  validation {
    condition     = var.trunk_full_pool_cpu_quota_percent >= 400 && var.trunk_full_pool_cpu_quota_percent <= 9600
    error_message = "trunk_full_pool_cpu_quota_percent must be between 400 and 9600."
  }
}

variable "trunk_full_pool_memory_max_gib" {
  description = "Memory ceiling for all trunk full-run runners together. The default leaves about 199 GiB of a 247 GiB host to lane builds and the other runners."
  type        = number
  default     = 48
  validation {
    condition     = var.trunk_full_pool_memory_max_gib >= 16 && var.trunk_full_pool_memory_max_gib <= 192
    error_message = "trunk_full_pool_memory_max_gib must be between 16 and 192."
  }
}

variable "user_slice_memory_max_gib" {
  description = "Memory ceiling for the PR Gate, heavy and short-job runners and the lane sessions together. With the trunk full-run pool, lane containers and 12 GiB for the system it must fit the smallest host's 247 GiB."
  type        = number
  default     = 163
  validation {
    condition     = var.user_slice_memory_max_gib >= 64
    error_message = "user_slice_memory_max_gib must be at least 64."
  }
}

variable "lane_build_memory_max_gib" {
  description = "Memory ceiling for all lane builds and sessions of the ubuntu account, inside user_slice_memory_max_gib. The host has no swap: without this limit one runaway build can take the memory of every runner."
  type        = number
  default     = 96
  validation {
    condition     = var.lane_build_memory_max_gib >= 32
    error_message = "lane_build_memory_max_gib must be at least 32."
  }
}

variable "lane_container_memory_max_gib" {
  description = "Memory ceiling for the containers and image builds of the host's own Docker, which lane builds use."
  type        = number
  default     = 24
  validation {
    condition     = var.lane_container_memory_max_gib >= 8
    error_message = "lane_container_memory_max_gib must be at least 8."
  }
}

variable "runner_min_free_disk_gib" {
  description = "A runner takes its next job only while the root volume has at least this much free space; lane builds share the disk."
  type        = number
  default     = 200
  validation {
    condition     = var.runner_min_free_disk_gib >= 10 && var.runner_min_free_disk_gib <= 200
    error_message = "runner_min_free_disk_gib must be between 10 and 200."
  }
}

variable "managed_artifact_store_max_gib" {
  description = "Hard disk ceiling in GiB for the shared host-local managed test artifact store under /var/lib/honua-managed-artifacts."
  type        = number
  default     = 20
  validation {
    condition     = var.managed_artifact_store_max_gib >= 5 && var.managed_artifact_store_max_gib <= 100 && floor(var.managed_artifact_store_max_gib) == var.managed_artifact_store_max_gib
    error_message = "managed_artifact_store_max_gib must be an integer between 5 and 100."
  }
}

variable "managed_artifact_store_retention_hours" {
  description = "Maximum age in hours for manifests and unreferenced blobs in the shared host-local managed test artifact store."
  type        = number
  default     = 6
  validation {
    condition     = var.managed_artifact_store_retention_hours >= 1 && var.managed_artifact_store_retention_hours <= 48 && floor(var.managed_artifact_store_retention_hours) == var.managed_artifact_store_retention_hours
    error_message = "managed_artifact_store_retention_hours must be an integer between 1 and 48."
  }
}

variable "light_runner_heartbeat_parameter" {
  description = "Heartbeat parameter of the light runner pool in this region; full CI runs read it to decide how many test shards the pool can take."
  type        = string
  default     = "/honua-light-runners/heartbeat"

  validation {
    condition     = can(regex("^/[A-Za-z0-9_./-]+$", var.light_runner_heartbeat_parameter))
    error_message = "Give an absolute SSM parameter name starting with /."
  }
}

variable "large_host_memory_max_gib" {
  description = "The same memory ceilings for a host with at least 350 GiB, such as m8a.24xlarge. Lane builds get room for twelve pre-pr runs at once: 12 x 10.2 GiB, 9 GiB for the shared compiler server and 21 GiB of headroom."
  type = object({
    user_slice      = number
    lane_builds     = number
    lane_containers = number
    trunk_full_pool = number
  })
  default = {
    user_slice      = 240
    lane_builds     = 152
    lane_containers = 32
    trunk_full_pool = 66
  }
  validation {
    condition     = var.large_host_memory_max_gib.user_slice + var.large_host_memory_max_gib.lane_containers + var.large_host_memory_max_gib.trunk_full_pool <= 338 && var.large_host_memory_max_gib.lane_builds < var.large_host_memory_max_gib.user_slice
    error_message = "The limits must leave 12 of 350 GiB to the system, and the lane limit must be below the user slice's."
  }
  validation {
    condition     = min(var.large_host_memory_max_gib.lane_builds, var.large_host_memory_max_gib.lane_containers, var.large_host_memory_max_gib.trunk_full_pool) >= 16
    error_message = "Each limit must be at least 16 GiB."
  }
}
