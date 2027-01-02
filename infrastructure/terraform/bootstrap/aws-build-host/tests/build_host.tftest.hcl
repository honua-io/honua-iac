mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["eu-north-1a", "eu-north-1b", "eu-north-1c"] }
  }

}

variables {
  allowed_ssh_cidrs  = ["192.0.2.1/32"]
  ssh_public_key     = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest"
  budget_alert_email = "ops@example.com"
}

override_data {
  target = data.aws_iam_policy_document.scheduler_assume
  values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
}
override_data {
  target = data.aws_iam_policy_document.stop_group
  values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
}

run "spot_host_that_stops_itself" {
  command = apply
  assert {
    condition     = length(regexall("(?s)systemctl enable --now honua-build-host-idle-stop.timer.*curl -fsSL", base64decode(aws_launch_template.build.user_data))) == 1
    error_message = "The dependency-free idle timer must be enabled before network bootstrap."
  }
  assert {
    condition     = aws_subnet.build["eu-north-1c"].cidr_block == "10.88.18.0/24"
    error_message = "Zone c must keep a stable subnet regardless of which other zones are available."
  }
  assert {
    condition     = aws_autoscaling_group.build.min_size == 0 && aws_autoscaling_group.build.max_size == 1 && aws_autoscaling_group.build.desired_capacity == 1
    error_message = "The group must support zero or one build host."
  }
  assert {
    condition     = one(one(aws_autoscaling_group.build.mixed_instances_policy).instances_distribution).on_demand_base_capacity == 0 && one(one(aws_autoscaling_group.build.mixed_instances_policy).instances_distribution).on_demand_percentage_above_base_capacity == 0 && one(one(aws_autoscaling_group.build.mixed_instances_policy).instances_distribution).spot_allocation_strategy == "capacity-optimized-prioritized"
    error_message = "Only Spot capacity in the order of the listed types is allowed."
  }
  assert {
    condition     = [for item in one(one(aws_autoscaling_group.build.mixed_instances_policy).launch_template).override : item.instance_type] == ["m8a.24xlarge", "c6i.32xlarge"]
    error_message = "A replacement must be one of the two measured types, with the whole-core type preferred."
  }
  assert {
    condition     = length(aws_subnet.build) == 3 && toset([for subnet in aws_subnet.build : subnet.availability_zone]) == toset(data.aws_availability_zones.build.names) && toset(aws_autoscaling_group.build.vpc_zone_identifier) == toset([for subnet in aws_subnet.build : subnet.id])
    error_message = "Every regional availability zone must be available to the group."
  }
  assert {
    condition     = one(aws_launch_template.build.metadata_options).http_tokens == "required" && one(aws_launch_template.build.iam_instance_profile).name == aws_iam_instance_profile.build.name && one(one(aws_launch_template.build.block_device_mappings).ebs).encrypted
    error_message = "The template must require IMDSv2, encrypted storage and the scoped idle-stop role."
  }
  assert {
    condition     = aws_scheduler_schedule.nightly_stop.state == "DISABLED" && one(aws_scheduler_schedule.nightly_stop.target).arn == "arn:aws:scheduler:::aws-sdk:autoscaling:setDesiredCapacity" && jsondecode(one(aws_scheduler_schedule.nightly_stop.target).input).DesiredCapacity == 0 && jsondecode(one(aws_scheduler_schedule.nightly_stop.target).input).AutoScalingGroupName == aws_autoscaling_group.build.name
    error_message = "The disabled-by-default nightly stop must scale the group to zero."
  }
  assert {
    condition     = one(data.aws_iam_policy_document.stop_group.statement).actions == toset(["autoscaling:SetDesiredCapacity"]) && one(data.aws_iam_policy_document.stop_group.statement).resources == toset([aws_autoscaling_group.build.arn]) && aws_iam_role_policy.build.policy == data.aws_iam_policy_document.stop_group.json
    error_message = "The host may only change desired capacity on its own group."
  }
  assert {
    condition     = alltrue([for tag in aws_autoscaling_group.build.tag : tag.propagate_at_launch]) && contains([for tag in aws_autoscaling_group.build.tag : "${tag.key}=${tag.value}"], "Name=honua-lane-build-host")
    error_message = "Stable discovery tags must propagate to replacement instances."
  }
  assert {
    condition     = strcontains(base64decode(aws_launch_template.build.user_data), "fonts-dejavu-core libatomic1 xmlstarlet skopeo clang zlib1g-dev")
    error_message = "Replacement hosts need the native build/runtime dependencies."
  }
  assert {
    condition     = strcontains(base64decode(aws_launch_template.build.user_data), "apt_retry install -y libasound2t64 libatk-bridge2.0-0t64 libatk1.0-0t64 libatspi2.0-0t64 libcairo2 libcups2t64 libdbus-1-3 libdrm2 libgbm1 libglib2.0-0t64 libnspr4 libnss3 libpango-1.0-0 libx11-6 libxcb1 libxcomposite1 libxdamage1 libxext6 libxfixes3 libxkbcommon0 libxrandr2")
    error_message = "Replacement hosts need the Chromium system libraries that browser tests load."
  }
  assert {
    condition     = one(aws_budgets_budget.build_host.cost_filter).name == "Service" && contains(one(aws_budgets_budget.build_host.cost_filter).values, "Amazon Elastic Compute Cloud - Compute") && length(aws_budgets_budget.build_host.notification) == 2
    error_message = "EC2 compute cost must raise budget email alerts."
  }
  assert {
    condition     = length(aws_security_group.build.ingress) == 1 && one(aws_security_group.build.ingress).cidr_blocks == tolist(["192.0.2.1/32"]) && one(aws_security_group.build.ingress).from_port == 22
    error_message = "Only configured SSH ingress is allowed."
  }
  assert {
    condition     = strcontains(base64decode(aws_launch_template.build.user_data), "OnUnitActiveSec=5min") && strcontains(base64decode(aws_launch_template.build.user_data), "systemctl enable --now honua-build-host-idle-stop.timer") && strcontains(base64decode(aws_launch_template.build.user_data), "ExecStart=/usr/local/sbin/honua-build-host-idle-stop")
    error_message = "User data must install and enable the five-minute idle-stop timer."
  }
  assert {
    condition     = startswith(base64decode(aws_launch_template.build.user_data), "#!/bin/bash") && strcontains(base64decode(aws_launch_template.build.user_data), "apt_retry install -y git")
    error_message = "User data must be the shared Docker installer followed by the build tools."
  }
}

run "nightly_stop_when_enabled" {
  command = apply
  variables { nightly_stop_enabled = true }
  assert {
    condition     = aws_scheduler_schedule.nightly_stop.state == "ENABLED" && one(aws_scheduler_schedule.nightly_stop.target).arn == "arn:aws:scheduler:::aws-sdk:autoscaling:setDesiredCapacity" && jsondecode(one(aws_scheduler_schedule.nightly_stop.target).input).DesiredCapacity == 0
    error_message = "Enabling the nightly stop must scale the group to zero."
  }
}

run "reject_world_ssh" {
  command = plan
  variables { allowed_ssh_cidrs = ["0.0.0.0/0"] }
  expect_failures = [var.allowed_ssh_cidrs]
}

run "very_broad_ssh_prefix_is_rejected" {
  command = plan
  variables { allowed_ssh_cidrs = ["192.0.2.1/32", "10.0.0.0/8"] }
  expect_failures = [var.allowed_ssh_cidrs]
}

run "configured_idle_window" {
  command = apply
  variables { idle_stop_minutes = 10 }
  assert {
    condition     = strcontains(base64decode(aws_launch_template.build.user_data), jsonencode({ region = var.region, group = "honua-lane-build-host", idle_seconds = 600 }))
    error_message = "The activity timer must receive the configured idle window and fleet identity."
  }
}

run "zone_subnets_do_not_shift" {
  command = apply
  override_data {
    target = data.aws_availability_zones.build
    values = { names = ["eu-north-1b", "eu-north-1c"] }
  }
  assert {
    condition     = aws_subnet.build["eu-north-1c"].cidr_block == "10.88.18.0/24"
    error_message = "Removing another zone must not renumber the remaining subnets."
  }
}

run "gate_runner_off_by_default" {
  command = apply
  assert {
    condition     = length(aws_iam_role.gate_runner_wake) == 0 && length(aws_ssm_parameter.gate_runner_app) == 0 && length(aws_iam_role_policy.gate_runner_host) == 0 && !strcontains(base64decode(aws_launch_template.build.user_data), "honua-gate-runner") && !strcontains(base64decode(aws_launch_template.build.user_data), "gunzip")
    error_message = "Without gate_runner_enabled the host must not register runners or gain registration access."
  }
  assert {
    condition     = strcontains(base64decode(aws_launch_template.build.user_data), "if command == \"Runner.Worker\":")
    error_message = "A running gate job must count as build activity for the idle stop."
  }
}

run "gate_runner_enabled" {
  command = apply
  variables { gate_runner_enabled = true }
  assert {
    condition = length(aws_ssm_parameter.installers) == 2 && alltrue([for index, content in local.installers :
      aws_ssm_parameter.installers[index].insecure_value == base64gzip(content) && length(base64gzip(content)) <= 8192 && aws_ssm_parameter.installers[index].tier == "Advanced" &&
      strcontains(local.fetch_installers, "--name ${aws_ssm_parameter.installers[index].name} ") && strcontains(local.fetch_installers, sha256(content))
    ])
    error_message = "The host must fetch exactly the published installers and check them against the launch template's checksum."
  }
  assert {
    condition     = alltrue([for runner in local.build_host_runners : runner.memory_max_gib == 16 && runner.cpu_quota_percent == 600 if runner.pool == "gate"])
    error_message = "Gate runner parent slices must allow 16 GiB while retaining six-vCPU ceilings."
  }
  assert {
    condition     = aws_launch_template.build.user_data == base64gzip(local.build_host_bootstrap) && startswith(aws_launch_template.build.user_data, "H4sI") && endswith(local.build_host_bootstrap, local.gated_build_bootstrap) && local.gated_build_bootstrap == join("\n", [local.bootstrap_scripts["install-idle-stop.sh"], local.bootstrap_scripts["../shared/install-docker.sh"], local.sdk_installer_bootstrap, local.bootstrap_scripts["install-build-tools.sh"], local.gate_runner_bootstrap, local.fetch_installers]) && join("\n", local.installers) == join("\n", [local.bootstrap_scripts["install-nuget-fallback.sh"], local.bootstrap_scripts["install-managed-artifact-store.sh"], local.bootstrap_scripts["install-quiet-window.sh"], local.bootstrap_scripts["install-lane-temp-cleanup.sh"], local.bootstrap_scripts["install-idle-checkouts.sh"]]) && strcontains(local.bootstrap_scripts["install-quiet-window.sh"], "ConditionPathExists=!/run/honua-quiet-window.hold") && strcontains(local.bootstrap_scripts["install-managed-artifact-store.sh"], "unit=honua-managed-artifact-prune") && strcontains(local.gate_runner_bootstrap, jsonencode(local.gate_runner_host_config)) && endswith(local.gate_runner_bootstrap, local.bootstrap_scripts["install-gate-runner.sh"]) && !strcontains(local.build_host_bootstrap, "\n# ") && strcontains(local.bootstrap_scripts["install-gate-runner.sh"], "honua-gate-user@") && local.bootstrap_scripts["install-gate-runner.sh"] != file("install-gate-runner.sh")
    error_message = "The enabled host must install the runner services with their configuration."
  }
  assert {
    condition     = local.gate_runner_host_config.memory == { user_slice_gib = 163, lane_sessions_gib = 96, lane_containers_gib = 24 } && local.gate_runner_host_config.min_free_disk_gib == 200
    error_message = "The memory limits must fit a 247 GiB host and the disk floor must cover many concurrent jobs."
  }
  assert {
    condition     = local.user_data_bytes <= 15360
    error_message = "EC2 user data must stay within 16 KiB."
  }
  assert {
    condition     = toset(jsondecode(aws_iam_role.gate_runner_wake[0].assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"]) == toset(["repo:honua-io/honua-server:pull_request", "repo:honua-io/honua-server:ref:refs/heads/trunk"]) && jsondecode(aws_iam_role.gate_runner_wake[0].assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:aud"] == "sts.amazonaws.com"
    error_message = "Only honua-server pull_request and exact trunk subjects may assume the wake role; no other branch, tag, environment or repository is trusted."
  }
  assert {
    condition     = toset([for statement in jsondecode(aws_iam_role_policy.gate_runner_wake[0].policy).Statement : statement.Action]) == toset(["autoscaling:DescribeAutoScalingGroups", "autoscaling:SetDesiredCapacity", "ssm:GetParameter"]) && contains([for statement in jsondecode(aws_iam_role_policy.gate_runner_wake[0].policy).Statement : statement.Resource if statement.Action == "autoscaling:SetDesiredCapacity"], aws_autoscaling_group.build.arn)
    error_message = "The wake role may only read the group and heartbeat and set this group's capacity."
  }
  assert {
    condition     = toset(flatten([for statement in jsondecode(aws_iam_role_policy.gate_runner_wake[0].policy).Statement : statement.Resource if statement.Action == "ssm:GetParameter"])) == toset([aws_ssm_parameter.gate_runner_heartbeat[0].arn, local.light_runner_heartbeat_arn]) && endswith(local.light_runner_heartbeat_arn, ":parameter/honua-light-runners/heartbeat")
    error_message = "The wake role may read only the build host's heartbeat and the light pool's heartbeat."
  }
  assert {
    condition     = toset([for statement in jsondecode(aws_iam_role_policy.gate_runner_host[0].policy).Statement : "${statement.Action}=${statement.Resource}"]) == toset(["ssm:GetParameter=${aws_ssm_parameter.gate_runner_app[0].arn}", "ssm:GetParameter=arn:aws:ssm:*:*:parameter/${local.name}/gate-runner/installers-*", "ssm:PutParameter=${aws_ssm_parameter.gate_runner_heartbeat[0].arn}"])
    error_message = "The host may only read the App credential and write its heartbeat."
  }
  assert {
    condition     = aws_ssm_parameter.gate_runner_app[0].type == "SecureString" && aws_ssm_parameter.gate_runner_app[0].value == "unset"
    error_message = "Terraform creates only an encrypted placeholder for the App credential."
  }
}

run "maximum_runner_pool_fits_user_data" {
  command = apply
  variables {
    region                              = "ap-southeast-1"
    gate_runner_enabled                 = true
    gate_runner_count                   = 4
    heavy_runner_count                  = 24
    heavy_runner_started_count          = 0
    trunk_full_runner_count             = 12
    short_runner_count                  = 8
    gate_runner_cpu_quota_percent       = 575
    gate_runner_memory_max_gib          = 13
    heavy_runner_cpu_quota_percent      = 1150
    heavy_runner_memory_max_gib         = 19
    trunk_full_runner_cpu_quota_percent = 1350
    trunk_full_runner_memory_max_gib    = 17
  }
  assert {
    condition     = local.gate_runner_host_config.runner_count == 48 && local.user_data_bytes <= 15360
    error_message = "The maximum supported runner pool must fit EC2's 16 KiB user-data limit."
  }
}

run "reject_memory_limits_that_do_not_fit_the_host" {
  command = plan
  variables { user_slice_memory_max_gib = 164 }
  expect_failures = [aws_launch_template.build]
}

run "reject_more_than_48_total_runners" {
  command = plan
  variables {
    gate_runner_enabled     = true
    gate_runner_count       = 4
    heavy_runner_count      = 24
    trunk_full_runner_count = 12
    short_runner_count      = 9
  }
  expect_failures = [aws_launch_template.build]
}

run "reject_more_started_heavy_runners_than_the_pool" {
  command = plan
  variables { heavy_runner_started_count = 21 }
  expect_failures = [var.heavy_runner_started_count]
}

run "reject_more_heavy_runners_than_supported" {
  command = plan
  variables { heavy_runner_count = 25 }
  expect_failures = [var.heavy_runner_count]
}

run "heavy_runners_follow_the_gate_runners" {
  command = apply
  variables { gate_runner_enabled = true }
  assert {
    condition     = local.gate_runner_host_config.runner_count == 47 && [for runner in local.build_host_runners : runner.pool] == concat(["gate", "gate", "gate"], [for _ in range(20) : "heavy"], [for _ in range(12) : "trunk-full"], [for _ in range(8) : "short"], [for _ in range(4) : "trunk-full"])
    error_message = "Runner N is element N-1: the PR Gate runners first, then the heavy, twelve trunk full-run, the short-job and the other trunk full-run runners."
  }
  assert {
    condition     = alltrue([for runner in local.build_host_runners : runner.group == "honua-heavy" && contains(runner.labels, "honua-heavy") && runner.cpu_quota_percent == 800 && runner.memory_max_gib == 16 if runner.pool == "heavy"])
    error_message = "Heavy runners join only the honua-heavy group and label with eight vCPUs and 16 GiB each."
  }
  assert {
    condition     = local.user_data_bytes <= 15360
    error_message = "EC2 user data must stay within 16 KiB."
  }
}

run "all_heavy_runners_start_unless_cores_are_threaded" {
  command = apply
  variables { gate_runner_enabled = true }
  assert {
    condition     = local.gate_runner_host_config.disabled_runners_below_large_host == [44, 45, 46, 47]
    error_message = "A host below 350 GiB must start only twelve trunk full-run runners."
  }
  assert {
    condition     = length(local.gate_runner_host_config.disabled_runners) == 0 && local.gate_runner_host_config.disabled_runners_on_threaded_cores == [for number in range(20, 24) : number]
    error_message = "A host with threaded cores must leave heavy runners 17 to 20, numbered 20 to 23, disabled; the preferred type starts all."
  }
  assert {
    condition     = [for index, runner in local.build_host_runners : index + 1 if contains(runner.labels, "honua-build")] == concat([1, 2, 3], range(16, 24))
    error_message = "PR Gate builds may run on the gate runners and on heavy runners from the thirteenth on only."
  }
}

run "a_large_host_has_its_own_memory_limits" {
  command = apply
  variables { gate_runner_enabled = true }
  assert {
    condition = local.gate_runner_host_config.large_host == {
      min_memory_gib  = 350
      trunk_full_pool = { cpu_quota_percent = 4800, memory_max_gib = 66 }
      memory          = { user_slice_gib = 240, lane_sessions_gib = 152, lane_containers_gib = 32 }
    }
    error_message = "A host with 350 GiB must have room for twelve pre-pr runs and leave 12 GiB to the system."
  }
}

run "large_host_limits_must_fit_the_host" {
  command = plan
  variables {
    gate_runner_enabled       = true
    large_host_memory_max_gib = { user_slice = 241, lane_builds = 152, lane_containers = 32, trunk_full_pool = 66 }
  }
  expect_failures = [var.large_host_memory_max_gib]
}

run "every_heavy_runner_can_start" {
  command = apply
  variables {
    gate_runner_enabled        = true
    heavy_runner_started_count = 20
  }
  assert {
    condition     = length(local.gate_runner_host_config.disabled_runners) == 0
    error_message = "A started count of the whole pool must disable nothing."
  }
}

run "trunk_full_runners_have_their_own_pool" {
  command = apply
  variables { gate_runner_enabled = true }
  assert {
    condition     = length([for runner in local.build_host_runners : runner if runner.pool == "trunk-full"]) == 16 && alltrue([for runner in local.build_host_runners : runner.group == "honua-trunk-full" && runner.labels == ["honua-trunk-full"] if runner.pool == "trunk-full"])
    error_message = "Sixteen trunk full-run runners must join only their own group, with their own label and nothing generic that another job could match."
  }
  assert {
    condition     = alltrue([for runner in local.build_host_runners : !contains(runner.labels, "honua-trunk-full") && runner.group != "honua-trunk-full" if runner.pool != "trunk-full"])
    error_message = "No other runner may take trunk full-run work."
  }
  assert {
    condition     = local.gate_runner_host_config.trunk_full_pool == { cpu_quota_percent = 4800, memory_max_gib = 48 }
    error_message = "The pool must stay within 48 vCPUs and 48 GiB, leaving 80 vCPUs and about 199 GiB of a 128-vCPU, 247 GiB host."
  }
}

run "trunk_full_runners_can_be_turned_off" {
  command = apply
  variables {
    gate_runner_enabled     = true
    trunk_full_runner_count = 0
  }
  assert {
    condition     = local.gate_runner_host_config.runner_count == 31 && !contains([for runner in local.build_host_runners : runner.pool], "trunk-full")
    error_message = "A count of zero must leave the other pools."
  }
}

run "reject_more_trunk_full_runners_than_port_ranges" {
  command = plan
  variables { trunk_full_runner_count = 17 }
  expect_failures = [var.trunk_full_runner_count]
}

run "short_job_runners_keep_their_numbers_and_take_only_short_jobs" {
  command = apply
  variables { gate_runner_enabled = true }
  assert {
    condition     = [for runner in slice(local.build_host_runners, 35, 43) : runner.pool] == [for _ in range(8) : "short"]
    error_message = "Short-job runners must keep numbers 36 to 43, so a live convergence renumbers nothing."
  }
  assert {
    condition     = alltrue([for runner in local.build_host_runners : runner.labels == ["honua-short"] && runner.group == "honua-heavy" && runner.cpu_quota_percent == 400 && runner.memory_max_gib == 8 if runner.pool == "short"])
    error_message = "Short-job runners must stay small and out of reach of jobs that ask for honua-heavy."
  }
  assert {
    condition     = alltrue([for runner in local.build_host_runners : contains(runner.labels, "honua-short") == contains(["heavy", "short"], runner.pool)])
    error_message = "Only the heavy and short-job runners may take short jobs."
  }
}

run "short_job_runners_can_be_turned_off" {
  command = apply
  variables {
    gate_runner_enabled = true
    short_runner_count  = 0
  }
  assert {
    condition     = local.gate_runner_host_config.runner_count == 39 && !contains([for runner in local.build_host_runners : runner.pool], "short")
    error_message = "A count of zero must leave the other pools as they are."
  }
}

run "reject_more_short_runners_than_port_ranges" {
  command = plan
  variables { short_runner_count = 13 }
  expect_failures = [var.short_runner_count]
}

run "pr_gate_runners_never_start_service_containers" {
  command = apply
  variables { gate_runner_enabled = true }
  assert {
    condition     = alltrue([for runner in local.build_host_runners : runner.service_containers == contains(["heavy", "trunk-full"], runner.pool)])
    error_message = "Only heavy and trunk full-run runners expose /proc/1/cgroup for service containers; the others keep ProtectProc=invisible."
  }
}

run "gate_runner_trust_follows_configured_repository" {
  command = apply
  variables {
    gate_runner_enabled    = true
    gate_runner_repository = "example/another-server"
  }
  assert {
    condition     = local.user_data_bytes <= 15360
    error_message = "EC2 user data must stay within 16 KiB."
  }
  assert {
    condition     = toset(jsondecode(aws_iam_role.gate_runner_wake[0].assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"]) == toset(["repo:example/another-server:pull_request", "repo:example/another-server:ref:refs/heads/trunk"])
    error_message = "Trust must contain only the configured repository's PR and exact trunk identities."
  }
}

run "oversized_user_data_is_rejected_before_apply" {
  command = plan
  variables {
    gate_runner_enabled    = true
    gate_runner_repository = "${join("", [for index in range(60) : sha512(index)])}/server"
  }
  expect_failures = [aws_launch_template.build]
}

run "root_volume_allows_up_to_2000_gib" {
  command = plan
  variables { root_volume_gib = 2000 }
  assert {
    condition     = one(one(aws_launch_template.build.block_device_mappings).ebs).volume_size == 2000
    error_message = "The root volume must accept up to 2000 GiB."
  }
}

run "root_volume_rejects_above_2000_gib" {
  command = plan
  variables { root_volume_gib = 2001 }
  expect_failures = [var.root_volume_gib]
}
