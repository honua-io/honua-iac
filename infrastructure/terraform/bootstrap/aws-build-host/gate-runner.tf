# Ephemeral PR Gate, heavy test-shard and trunk full-run runners on the lane build host. Everything here is
# absent unless gate_runner_enabled is true.

locals {
  gate_runner_count = var.gate_runner_enabled ? 1 : 0
  trunk_full_runner = {
    pool               = "trunk-full"
    service_containers = true
    group              = "honua-trunk-full"
    # No generic self-hosted labels: only a job that names this pool can match it.
    labels            = ["honua-trunk-full"]
    cpu_quota_percent = var.trunk_full_runner_cpu_quota_percent
    memory_max_gib    = var.trunk_full_runner_memory_max_gib
  }
  # Runner N is element N-1: PR Gate runners first, then heavy test-shard runners, twelve trunk full-run
  # runners, short-job runners and the other trunk full-run runners. Changing a count renumbers the pools
  # after it, so drain the runners before a live convergence.
  build_host_runners = concat(
    [for _ in range(var.gate_runner_count) : {
      pool               = "gate"
      service_containers = false
      group              = "honua-server-gate"
      labels             = ["self-hosted", "linux", "x64", "honua-build"]
      cpu_quota_percent  = var.gate_runner_cpu_quota_percent
      memory_max_gib     = var.gate_runner_memory_max_gib
    }],
    [for offset in range(var.heavy_runner_count) : {
      pool = "heavy"
      # Service containers need /proc/1/cgroup, which ProtectProc=invisible hides.
      service_containers = true
      group              = "honua-heavy"
      # Heavy runners take short jobs too. From the thirteenth on they also take PR Gate jobs, of which three runners cannot keep up.
      labels            = concat(["self-hosted", "linux", "x64", "honua-heavy", "honua-short"], offset >= 12 ? ["honua-build"] : [])
      cpu_quota_percent = var.heavy_runner_cpu_quota_percent
      memory_max_gib    = var.heavy_runner_memory_max_gib
    }],
    [for _ in range(min(var.trunk_full_runner_count, 12)) : local.trunk_full_runner],
    [for _ in range(var.short_runner_count) : {
      pool               = "short"
      service_containers = false
      group              = "honua-heavy"
      # Without honua-heavy, no build or test shard sized for a heavy runner can land here.
      labels            = ["honua-short"]
      cpu_quota_percent = 400
      memory_max_gib    = 8
    }],
    # Last, so that adding them renumbers nobody and needs no drain.
    [for _ in range(max(var.trunk_full_runner_count - 12, 0)) : local.trunk_full_runner]
  )
  # The last heavy runners keep their numbers but do not start by themselves.
  disabled_heavy_runners = [
    for offset in range(var.heavy_runner_count) : var.gate_runner_count + offset + 1
    if offset >= var.heavy_runner_started_count
  ]
  disabled_heavy_runners_on_threaded_cores = [
    for offset in range(var.heavy_runner_count) : var.gate_runner_count + offset + 1
    if offset >= min(var.heavy_runner_started_count, 16)
  ]
  gate_runner_host_config = {
    region  = var.region
    org     = split("/", var.gate_runner_repository)[0]
    runners = local.build_host_runners
    trunk_full_pool = {
      cpu_quota_percent = var.trunk_full_pool_cpu_quota_percent
      memory_max_gib    = var.trunk_full_pool_memory_max_gib
    }
    memory = {
      user_slice_gib      = var.user_slice_memory_max_gib
      lane_sessions_gib   = var.lane_build_memory_max_gib
      lane_containers_gib = var.lane_container_memory_max_gib
    }
    disabled_runners_below_large_host = [
      for number in range(length(local.build_host_runners) - max(var.trunk_full_runner_count - 12, 0), length(local.build_host_runners)) : number + 1
    ]
    # The installer uses these instead on a host with at least this much memory.
    large_host = {
      min_memory_gib = 350
      trunk_full_pool = {
        cpu_quota_percent = var.trunk_full_pool_cpu_quota_percent
        memory_max_gib    = var.large_host_memory_max_gib.trunk_full_pool
      }
      memory = {
        user_slice_gib      = var.large_host_memory_max_gib.user_slice
        lane_sessions_gib   = var.large_host_memory_max_gib.lane_builds
        lane_containers_gib = var.large_host_memory_max_gib.lane_containers
      }
    }
    runner_count                       = length(local.build_host_runners)
    disabled_runners                   = local.disabled_heavy_runners
    disabled_runners_on_threaded_cores = local.disabled_heavy_runners_on_threaded_cores
    min_free_disk_gib                  = var.runner_min_free_disk_gib
    artifact_max_gib                   = var.managed_artifact_store_max_gib
    artifact_retention_hours           = var.managed_artifact_store_retention_hours
    runner_version                     = "2.338.2"
    runner_sha256                      = "baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40"
    # Checked against the signature that AWS publishes with the bundle.
    aws_cli_version     = "2.35.21"
    aws_cli_sha256      = "1fe665267a6149dfb8551cec52b419fa6e82533fab6dd7678939209246e792ee"
    app_parameter       = "/${local.name}/gate-runner/github-app"
    heartbeat_parameter = "/${local.name}/gate-runner/heartbeat"
  }
  # Rerunning this on a provisioned host converges it without a replacement (see the README).
  gate_runner_bootstrap = join("\n", [
    "(umask 077 && cat > /etc/honua-gate-runner.json.new) <<'CONFIG'",
    jsonencode(local.gate_runner_host_config),
    "CONFIG",
    local.bootstrap_scripts["install-job-file-trash.sh"],
    local.bootstrap_scripts["install-gate-runner.sh"]
  ])
  gated_build_bootstrap = join("\n", [
    local.bootstrap_scripts["install-idle-stop.sh"],
    local.bootstrap_scripts["../shared/install-docker.sh"],
    local.sdk_installer_bootstrap,
    local.bootstrap_scripts["install-build-tools.sh"],
    local.gate_runner_bootstrap,
    local.fetch_installers
  ])
  # User data is limited to 16 KiB and a parameter to 8 KiB, so the last installers come from two parameters named after their content.
  fetch_installers = join("\n", flatten([for index, content in local.installers : [
    "installers=\"$(mktemp)\"",
    "/usr/local/bin/aws ssm get-parameter --region ${var.region} --name ${local.installers_parameters[index]} --query Parameter.Value --output text | base64 -d | gunzip > \"$installers\"",
    "echo \"${sha256(content)}  $installers\" | sha256sum --check --strict",
    ". \"$installers\""
  ]]))
  installers = [
    join("\n", [
      local.bootstrap_scripts["install-nuget-fallback.sh"],
      local.bootstrap_scripts["install-managed-artifact-store.sh"],
      local.bootstrap_scripts["install-quiet-window.sh"]
    ]),
    join("\n", [
      local.bootstrap_scripts["install-lane-temp-cleanup.sh"],
      local.bootstrap_scripts["install-idle-checkouts.sh"]
    ])
  ]
  installers_parameters = [for content in local.installers : "/${local.name}/gate-runner/installers-${substr(sha256(content), 0, 16)}"]
  github_oidc_host      = "token.actions.githubusercontent.com"
}

# The founder writes {"app_id": ..., "private_key": ...} here; Terraform never holds the value.
resource "aws_ssm_parameter" "gate_runner_app" {
  count       = local.gate_runner_count
  name        = local.gate_runner_host_config.app_parameter
  description = "GitHub App credential that mints single-job runner registrations; readable only by the build host root services."
  type        = "SecureString"
  value       = "unset"
  tags        = local.tags
  lifecycle { ignore_changes = [value] }
}

# A changed script gets a new parameter before the launch template names it.
resource "aws_ssm_parameter" "installers" {
  count          = local.gate_runner_count * length(local.installers)
  name           = local.installers_parameters[count.index]
  description    = "Installers that the build host runs at boot; the launch template pins their checksum."
  type           = "String"
  tier           = "Advanced"
  insecure_value = base64gzip(local.installers[count.index])
  tags           = local.tags
  lifecycle { create_before_destroy = true }
}

# The host reports its instance and idle runner count; the PR Gate reads it to choose compute.
resource "aws_ssm_parameter" "gate_runner_heartbeat" {
  count       = local.gate_runner_count
  name        = local.gate_runner_host_config.heartbeat_parameter
  description = "Build host gate runner readiness: instance, epoch seconds and idle runners."
  type        = "String"
  value       = "{}"
  tags        = local.tags
  lifecycle { ignore_changes = [value] }
}

resource "aws_iam_role_policy" "gate_runner_host" {
  count = local.gate_runner_count
  name  = "gate-runner-registration"
  role  = aws_iam_role.build.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "ssm:GetParameter", Resource = aws_ssm_parameter.gate_runner_app[0].arn },
      { Effect = "Allow", Action = "ssm:GetParameter", Resource = "arn:aws:ssm:*:*:parameter/${local.name}/gate-runner/installers-*" },
      { Effect = "Allow", Action = "ssm:PutParameter", Resource = aws_ssm_parameter.gate_runner_heartbeat[0].arn }
    ]
  })
}

data "aws_iam_openid_connect_provider" "github" {
  count = local.gate_runner_count
  url   = "https://${local.github_oidc_host}"
}

resource "aws_iam_role" "gate_runner_wake" {
  count                = local.gate_runner_count
  name_prefix          = "${local.name}-wake-"
  max_session_duration = 3600
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = data.aws_iam_openid_connect_provider.github[0].arn }
      Condition = {
        StringEquals = {
          "${local.github_oidc_host}:aud" = "sts.amazonaws.com"
          "${local.github_oidc_host}:sub" = [
            "repo:${var.gate_runner_repository}:pull_request",
            "repo:${var.gate_runner_repository}:ref:refs/heads/trunk"
          ]
        }
      }
    }]
  })
  tags = local.tags
}

data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}

locals {
  light_runner_heartbeat_arn = "arn:${data.aws_partition.current.partition}:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${var.light_runner_heartbeat_parameter}"
}

resource "aws_iam_role_policy" "gate_runner_wake" {
  count = local.gate_runner_count
  name  = "wake-build-host"
  role  = aws_iam_role.gate_runner_wake[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # DescribeAutoScalingGroups has no resource-level permissions.
      { Effect = "Allow", Action = "autoscaling:DescribeAutoScalingGroups", Resource = "*" },
      { Effect = "Allow", Action = "autoscaling:SetDesiredCapacity", Resource = aws_autoscaling_group.build.arn },
      { Effect = "Allow", Action = "ssm:GetParameter", Resource = [aws_ssm_parameter.gate_runner_heartbeat[0].arn, local.light_runner_heartbeat_arn] }
    ]
  })
}
