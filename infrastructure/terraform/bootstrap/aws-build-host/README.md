# Lane build host

One Ubuntu 24.04 build host for agent lanes whose local disk cannot sustain
.NET server builds. A Spot-only Auto Scaling group has minimum zero, maximum one,
and initial desired capacity one. It offers `m8a.24xlarge` (96 whole cores) and, as a fallback, `c6i.32xlarge` (128 vCPUs on 64 two-thread cores), the types the runner counts were measured on,
across one public subnet per available regional availability zone, all amd64 with at
least 256 GiB RAM, on a gp3 root volume (`root_volume_gib`, 100–2000 GiB) at 16,000 IOPS and 1,500 MiB/s. The `capacity-optimized-prioritized` strategy selects the pool
with the best capacity and follows this order where it can, so the fallback may start although the first type is available; there is no On-Demand fallback or capacity rebalance surge.
**A shortage of both types in every zone leaves no build host until capacity returns.** Lane builds
stop, and trunk full-run and short jobs that name this host wait; PR Gate and heavy shards use hosted runners.

Choose `region` by current Spot prices before deployment and set it explicitly.
The region default is an example, not the expected deployment. The backend region
is configured separately in `backend.tf`.

Cost controls:

- **Idle stop:** the installed timer checks every five minutes and scales the group
  to zero after `idle_stop_minutes` (default 30) without observed remote job markers
  or running .NET/Docker builds, provided no SSH session is younger than that
  interval. A job marker counts while it is younger than that interval or while a
  process still works inside its checkout, so a killed lane run cannot keep the
  host up. Failed activity inspection leaves capacity unchanged. The instance
  role can only set desired capacity on this group. Scaling to zero terminates the
  instance; simply shutting down EC2 would cause an immediate replacement.
- **Abandoned lane commands:** the same timer stops a command that the lane tool `remote-run`
  started once its SSH connection is gone, or after six hours. Without a terminal, sshd leaves such
  a command running, and it would also keep the host up. See
  `journalctl -u honua-build-host-idle-stop | grep 'stopping lane command'`.
- **Nightly stop (off by default):** `nightly_stop_enabled = true` scales the group
  to zero unconditionally at 03:00 America/Los_Angeles, including during builds.
- **Cost alerts:** an AWS Budget on EC2 compute cost emails `budget_alert_email` at
  80% of `monthly_budget_usd` (default 75) actual and 100% forecast. Budget data lags
  several hours; these alerts do not stop instances.

Interrupted instances are replaced while desired capacity is one. Each new host
gets a fresh encrypted gp3 root disk, so NuGet/npm/container caches must warm up.
Idle termination deletes that disk. At capacity zero, no build instance or root
disk remains billed. Terraform ignores subsequent desired-capacity changes, so
an apply does not wake an idle group. The timer is installed before network
bootstrap and uses only Python standard-library modules, so a failed package
download does not disable idle shutdown.

## Wake and discover from remote build tooling

Use the output `autoscaling_group_name` to request capacity. Replace the fixed EC2
instance ID in the shim with the output `instance_lookup_filters` (shown below).
Run these commands only from authorized operator tooling, in the selected region:

```bash
aws autoscaling set-desired-capacity --region "$BUILD_REGION" \
  --auto-scaling-group-name honua-lane-build-host --desired-capacity 1
aws ec2 describe-instances --region "$BUILD_REGION" \
  --filters Name=tag:aws:autoscaling:groupName,Values=honua-lane-build-host \
            Name=instance-state-name,Values=running \
  --query 'Reservations[].Instances[].[InstanceId,PublicDnsName]' --output text
```

Poll discovery until exactly one running host appears, then wait for SSH and
`cloud-init status --wait` to succeed before dispatching builds. Refresh discovery
on interruption; do not restart a terminated instance ID. Setting desired capacity
zero stops the fleet. Stopping or terminating a single EC2 instance while desired
capacity is one requests a replacement. The shim operator needs describe-instances
and set-desired-capacity permissions; the host role is scoped to its own group.

Only SSH from `allowed_ssh_cidrs` is allowed inbound. IMDSv2 is required. Docker
group membership grants root-equivalent access, including the idle-stop role.

Copy `backend.tf.example` to `backend.tf`, replace the bucket placeholder and
initialise. After the first apply, set this root to `applied=true` in
`bootstrap/drift-roots.json`. Migrating the former single-instance root destroys
that instance and its disk and replaces the old subnet with regional subnets.
Coordinate downtime and shim discovery changes with the host owner before apply.
Launch-template changes take effect on the next replacement; to roll out user
data deliberately, scale to zero, wait for termination, then scale to one after
active jobs drain. Terraform does not start a rolling refresh during builds.

## PR Gate runners (off by default)

`gate_runner_enabled = true` adds `gate_runner_count` (default 3) ephemeral GitHub
Actions runners for the honua-server PR Gate. They are labelled
`self-hosted, linux, x64, honua-build` and registered in the organization runner
group `honua-server-gate`, which only `gate_runner_repository` can use.

- **One job per registration.** Before each job a root-only service ends every
  process of the runner account, deletes its home and temporary files, restores a
  pristine home, starts a fresh rootless Docker daemon and requests a just-in-time
  runner configuration that is valid for exactly one job. A job therefore inherits
  no files, caches, images or processes from an earlier job.
- **Registration cleanup.** Before either runner starts on boot, a root service
  removes offline, non-busy registrations with build-host names from this runner
  group, including leftovers from abrupt termination. Each runner's root-owned
  registration ID is removed after service exit, including shutdown. A five-second
  IMDS spot-notice check stops both runners to deregister before interruption.
  Other runner groups, online runners and unrelated names are left alone.
- **Isolation.** Each runner is its own account (`gate-runner-N`): no sudo, not in
  the `docker` group, no access to `/home/ubuntu` (lane checkouts and SSH keys),
  `NoNewPrivileges`, and other users' processes are hidden. Its containers run in
  its own rootless Docker, so container root maps to an unprivileged subordinate
  UID rather than host root. An `iptables` owner rule rejects instance metadata
  (169.254.0.0/16, `fd00:ec2::254`) for the account and its rootless network stack,
  so jobs cannot obtain the instance role.
- **Job admission.** GitHub assigns a job by the labels its workflow file names, so
  the host decides which jobs run. Every runner starts with a root-owned job-started
  hook, `/usr/local/bin/honua-gate-runner-admit.sh`, which the runner calls after a
  job is assigned and before its first step. The hook admits a job only when the
  event's pull request head and triggering workflow run belong to the repository
  that owns the run. For any other source, or an event that cannot be read, the
  hook ends the runner's worker process, so the job fails and none of its steps
  start; the service then registers again for the next job. A runner does not start
  when the hook is missing or is not owned and writable by root alone. The heavy and
  light pools share this bootstrap and the same rule. A runner keeps the environment
  it started with, so after a live rerun of the bootstrap the hook applies from each
  runner's next start: restart idle runner services, never busy ones. Do not remove
  the hook while runner services are active. A refusal is recorded in the host journal
  under `honua-gate-runner-admit`; the job itself ends as a lost worker. An admitted
  job's `Set up runner` step logs that a job started hook is configured. To try the
  hook by hand, run it from a throwaway shell (`bash -c 'bash <hook>; echo admitted'`),
  because a refusal ends the calling process.
- **Published ports.** The shared installer assigns each runner a disjoint 512-port
  dynamic range within `7712-32287`, in runner order (up to 48 runners). A lane service on a
  fixed port in that range, such as 8080 or 18080, can collide. Rootless Docker stays in
  RootlessKit's attached child network namespace so its allocator reads that
  runner's range. This prevents separate daemons from selecting the same dynamic
  host port for service containers. Startup fails if the host ephemeral range
  overlaps this pool; the host sysctl is never changed. Explicit fixed port
  publications and other host listeners still require separate coordination.
  The assignment lives in both the new account and its pristine reset template.
  Updating the bootstrap source does not change existing hosts: activation needs
  a separately approved maintenance rollout and a concurrent two-runner service
  container canary before retrying blocked jobs.
- **Port reuse.** Docker's proxy opens a connection from the runner's 512 ports for every client of a published port, and
  a closed one would hold its port for 60 seconds. Shards open up to 480 database connections a minute, so each runner's
  namespace sets `net.ipv4.tcp_tw_reuse=1` (loopback and bridge), and its Docker does not start without it.
- **Resources.** Each runner and its containers share one slice capped at
  `gate_runner_cpu_quota_percent` (default 600, six vCPUs) and
  `gate_runner_memory_max_gib` (default 16). Three gate jobs at the cap consume up to eighteen vCPUs and 48 GiB, before
  lane builds and OS overhead. These are shared ceilings, not dedicated capacity reservations.
- **Registration credential.** The `/honua-lane-build-host/gate-runner/github-app`
  SecureString holds `{"app_id": "...", "private_key": "..."}` for a GitHub App with
  organization **Self-hosted runners: write**. Terraform creates it with the value
  `unset` and ignores later values. Only root services on the host read it; each
  registration requests an installation token narrowed to that one permission and
  revokes it afterwards. Credentials are passed in root-only files, never in
  process arguments.
- **Wake and readiness.** Every 30 seconds the host writes its instance ID, a
  timestamp and its idle runner count to `/honua-lane-build-host/gate-runner/heartbeat`.
  The PR Gate assumes the output `gate_runner_wake_role_arn` by GitHub OIDC (only
  `pull_request` runs and the exact `ref:refs/heads/trunk` subject of the
  configured repository). No wildcard branch, tag or environment subjects are
  trusted. This also lets trusted trunk certification workflows read the existing
  instance/heartbeat through their bounded advisory selector. The selector does
  not wake or resize the host, and still reserves two idle heavy runners for
  required PR checks. This trust change requires a plan and apply from merged
  trunk before those workflows can select heavy compute; until then they keep
  their hosted fallback. That role can describe Auto Scaling
  groups, set this group's desired capacity and read the heartbeat, nothing else.
  The gate wakes the group, uses the runners if the heartbeat from the in-service
  instance is fresh and shows two idle runners within three minutes, and otherwise
  runs on GitHub-hosted runners.
- **Idle stop.** A running job (`Runner.Worker`) counts as build activity. Idle
  runners waiting for work do not, so the host still stops after
  `idle_stop_minutes` without jobs.
- **Drain and resume.** `sudo honua-quiet-window drain` stops the runners without ending a job, for
  maintenance or a benchmark. There is no daily drain.
  - It creates `/run/honua-quiet-window.hold`. A runner unit does not start while the hold
    exists, so a runner whose job ends stays down.
  - Only `resume` or a reboot removes it. A convergence does not, so after a forgotten hold the runners stay down.
  - Each idle runner is deregistered first, then stopped. GitHub refuses to delete a runner that
    holds a job, so a job a listener has just accepted is never killed. A busy runner is waited
    for. After two hours the drain ends; run it again if `busy` is not 0.
  - With no idle runner, the heartbeat sends PR Gate to hosted runners.
  - Status is one line in `/run/honua-quiet-window`, for example
    `open until=<epoch> busy=0 drained=43/43 load=1.20 at=<UTC>`. Until `until`, the idle stop
    treats the host as active.
  - `sudo honua-quiet-window resume` starts every runner that starts at boot; `resume 1 2 3` starts only those,
    also disabled ones, until the next reboot.
    **Nothing resumes the runners for you.**

- **Security upgrades (13:05 UTC, 03:05 HST).** Ubuntu's `unattended-upgrades` stays on. After
  a library upgrade, `needrestart` restarts the services that use the library; on
  24 Dec 2026 a libc upgrade at 06:24 UTC restarted every runner and killed a build.
  - `/etc/needrestart/conf.d/honua.conf` stops it from restarting any `honua-*` service, on
    this host and the light host. A runner loads the new library when it starts after its
    current job.
  - The host's Docker and containerd, which serve lane builds and benchmarks, are restarted only
    while no container or Docker client is running (a Docker that does not answer counts as
    busy). The runners use their own rootless Docker.
  - `apt-daily-upgrade.timer` runs at 13:05 UTC. A missed run is made up when the timer next starts.
  - When Docker was busy, it keeps the old library until a later upgrade.
    Check with `sudo needrestart -r l`.
  - A new kernel needs a reboot, which nothing schedules yet (#680). Until then, reboot by hand
    during a drain.

One-time setup before enabling:

1. Grant the GitHub App the organization permission **Self-hosted runners:
   Read and write** and approve the installation's permission request.
2. Create the runner group, limited to honua-server:

   ```bash
   repo_id=$(gh api repos/honua-io/honua-server --jq .id)
   gh api -X POST orgs/honua-io/actions/runner-groups -f name=honua-server-gate \
     -f visibility=selected -F allows_public_repositories=true \
     -F "selected_repository_ids[]=${repo_id}"
   ```

3. Apply with `gate_runner_enabled = true`, then store the App credential (the
   key never appears in arguments or output):

   ```bash
   umask 077
   jq -n --arg app_id "$APP_ID" --rawfile private_key "$KEY_PEM" \
     '{app_id: $app_id, private_key: $private_key}' > /tmp/gate-runner-app.json
   aws ssm put-parameter --region "$BUILD_REGION" --overwrite --type SecureString \
     --name /honua-lane-build-host/gate-runner/github-app \
     --value file:///tmp/gate-runner-app.json > /dev/null
   shred -u /tmp/gate-runner-app.json
   ```

4. Roll out the new launch template by scaling to zero and back to one (see above).

The runner version and checksum are pinned in `gate-runner.tf`; ephemeral runners
also self-update if GitHub requires a newer version before the pin is bumped.


## Updating the heartbeat independently

MAIN activates heartbeat changes after source review and normal PR gates. Do not
rerun the bootstrap installer on a live host to update this one script: it also
changes runner configuration, resource limits and services.

1. Resolve the existing `honua-gate-runner-heartbeat.service` `ExecStart` and
   inspect the current script, timer and configured runner pools. The deployed
   target can be under `/usr/local/bin` even when bootstrap uses
   `/usr/local/sbin`. Stop if the target is a symlink, is not root-owned, or the
   existing gate-count loop differs from the reviewed source. Record its hash,
   mode and service definition; retain a root-only backup outside the target.
2. Extract only the `HEARTBEAT` heredoc from the reviewed full commit. Check it
   with `bash -n`, compare the gate-count loop with the backup, and install a
   root-owned mode-0700 temporary file alongside the existing target. Atomically
   rename that file over the target. Preserve its path, service and timer,
   credentials, instance configuration and all running runner services.
3. Let the existing thirty-second timer publish normally. Read the existing SSM
   parameter and verify the current instance, a nonfuture timestamp no older
   than ninety seconds, unchanged gate-count semantics and version-1 heavy
   availability matching configured, labelled, active idle heavy runners.
   Validate busy-gate/idle-heavy and missing/stale proof with consumer fixtures;
   do not dispatch extra CI or restart jobs to create those states.
4. If verification fails, atomically restore the root-owned backup at the same
   path and wait for the normal timer publication. Confirm the old gate payload
   returns. The consumer must use hosted heavy runners when the additive field
   is absent. Preserve both hashes, verification evidence and rollback receipt.

## Heavy test-shard runners

With `gate_runner_enabled`, `heavy_runner_count` (default 20, at most 24) adds runners for honua-server's server
test shards with the same machinery and isolation as the PR Gate runners. They are
labelled `self-hosted, linux, x64, honua-heavy`, join the organization runner group
`honua-heavy` (create it like `honua-server-gate` above, limited to honua-server),
and are numbered after the gate runners (`gate-runner-4` to `gate-runner-23` with three gate
runners). Each runner slice is capped at `heavy_runner_cpu_quota_percent` (default
800) and `heavy_runner_memory_max_gib` (default 16, a hosted runner's memory); twenty
runners at the defaults are ceilings, not reservations, on the host. The heartbeat's existing `idle` field counts only gate runners, so heavy jobs
never change the two-producer admission threshold. Its additive
`heavy: {"version": 1, "idle": N}` field independently counts configured heavy
runners with the `honua-heavy` label, an active runner service, a Listener and no
Worker. Invalid pool definitions publish zero heavy availability. Consumers must validate the outer
current instance and timestamp (at most 90 seconds old, never in the future),
version 1 and an integer idle count of at least 1 before routing heavy work.
Missing or rejected proof selects GitHub-hosted compute. This is availability
observation, not slot reservation; concurrent runs can still queue.
Heavy runners also carry the label `honua-short` and take the short jobs described below. From the thirteenth on (`gate-runner-16` with
the defaults) they carry `honua-build` too and help the three gate runners with PR Gate builds; the `idle` count does not include them.
At most 48 runners total fit the host's 512-port ranges (defaults: 3 gate + 20 heavy + 16 trunk-full + 8 short = 47); `terraform plan` rejects larger totals.

**Sizing (measured 26-29 December 2026 on a 128-vCPU, 247 GiB host).** A busy heavy runner used
3.1 vCPUs and at most 7 GiB of unreclaimable memory, a trunk full-run runner 1.4 vCPUs and at most
10 GiB, a short-job runner 0.7 vCPUs, and lane builds 25 vCPUs on average. With every runner busy
that is about 62 + 17 + 6 + 25 = 110 busy threads. That host has 64 physical cores of two threads,
and a thread runs at about half speed while its core's other thread is busy. With 110 of 128 threads
busy a test shard would take about 1.4 times as long as with 51, the measured median. With sixteen heavy
runners instead of twenty about 98 are busy, plus those of more batch runs; every shard then gets slower, but jobs wait less for a runner. So
that type starts at most sixteen heavy runners: at boot, on a Spot replacement,
after a convergence and on a plain `resume`. The other four (20 to 23) are installed but disabled.
`m8a.24xlarge` starts `heavy_runner_started_count` (default 20). With twenty busy, three slow test shards took
140 to 189 s there, against 118 to 125 s alone. That test had no other load: with every pool and lane busy the same sum is
about 117 busy CPUs on 96 cores. If PR shards slow down, lower the batch queue's total first, then `heavy_runner_started_count`. The installer looks at the host's cores, not at the type name.
Benchmark test shards on another type before adding it to the group in `main.tf`. The limits are ceilings for single runaway jobs, so
they may add up to more than the host. A busy heavy runner held 2.4 GiB on average (19 GiB for eight), so sixteen need about 38 GiB; at 7 GiB each
they would need 112. The three gate runners add about 7 threads (2.4 each, without
their containers).

**Memory limits (GiB, for the smallest host's 247 and no swap).** Groups are limited, not only single runners:

| Group | Limit | Measured |
|---|---:|---|
| `user.slice`: gate, heavy and short-job runners, plus lane sessions | 163 (`user_slice_memory_max_gib`) | 8 busy heavy runners 19 |
| of which lane sessions, `user-<ubuntu>.slice` | 96 (`lane_build_memory_max_gib`) | 10 in one `pre-pr` run at its peak, plus 9 for the shared compiler server; one runaway build took 240 |
| `trunkfull.slice` | 48 (`trunk_full_pool_memory_max_gib`) | 38 with twelve running |
| `lanedocker.slice`: containers and image builds of the host's Docker | 24 (`lane_container_memory_max_gib`) | 1 |
| System, not limited | 12 | 2 |
| **Total** | **247** | |

At least 67 GiB is left to the PR runners when lanes are at their limit, about 2.5 GiB for each of the 27 that start.
A host with at least 350 GiB (`m8a.24xlarge`) uses `large_host_memory_max_gib` instead: 240 for `user.slice`, of which 152 for
lane sessions, 66 for `trunkfull.slice` and 32 for `lanedocker.slice`. The 152 GiB hold twelve `pre-pr` runs at their peak with
21 GiB to spare, and the PR runners keep at least 88 GiB. The installer reads the host's memory, so the fallback type gets the table's limits:
set the batch queue back to eight runs at once when that type starts (`HONUA_BATCH_PARALLEL` in the lanes' `lane.env`). The installer
logs which set it chose: `grep 'GiB of memory' /var/log/cloud-init-output.log`.
At a limit the kernel ends a process inside that group. When `user.slice` itself is full, lane processes go first:
SSH sessions carry an out-of-memory score of 700, against 500 for the Actions runner's jobs and 200 for their containers.
- If CI alone fills `user.slice`, small SSH sessions go first too, such as an operator's shell or a convergence. A new login still works.
  To protect a repair session, run this in it before anything else: `echo -1000 | sudo tee /proc/$$/oom_score_adj`.
- A session keeps the score it started with. After the first convergence with this setting, check that a new session shows 700
  (`cat /proc/self/oom_score_adj`), that the listener shows -1000 (`cat /proc/$(systemctl show -p MainPID --value ssh)/oom_score_adj`), and that no lane process
  is left at 0. An old compiler server is: end it at an idle moment (`pkill -u ubuntu -f VBCSCompiler`).

A runner's containers count against its own
slice, because its Docker is rootless. The host's Docker reads its limit group only when it starts:
the installer restarts it if no container is running; otherwise restart it yourself during a drain.
A convergence applies changed limits at once, without restarting runners. Lower one only while its group is idle: the kernel
ends processes in a group that holds more than its new limit.

Heavy jobs start PostGIS as a service container. The Actions runner reads
`/proc/1/cgroup` before it starts one, so heavy runners use `ProtectProc=default`:
they can list other processes and their command lines, but other accounts'
environments and memory stay unreadable, and `/home/ubuntu` stays inaccessible.

- **Temporary files.** Each job exports `TMPDIR` inside its private home. Fixed-name
  test directories therefore cannot inherit another runner account’s ownership.
  The temporary root is reset with that home after every job.
  Files that a job leaves in `/tmp`, `/var/tmp` or `/dev/shm` are removed in two steps. When the job ends, its
  entries directly in those directories go, with everything inside them. Files it left in directories of other
  accounts go before the same runner takes its next job; until then, or while that runner is stopped, they stay
  readable to others as their mode allows. That complete search takes longer the more files all accounts keep there.
- **Temporary files of lanes.** `honua-lane-temp-cleanup.timer` runs daily at 11:30 UTC, between the two full CI
  runs, and deletes what the lane account left in `/tmp` and `/var/tmp`. Enabling the timer starts no run.
  - It judges top-level entries as a whole. One goes when nothing in it was changed for 48 hours or read for at least
    24 (the disk records a read only once a day), and no process uses anything in it. To keep an entry, change it.
  - It keeps entries that hold a mount point or another account's directory with something in it, and by name `NuGetScratch*`, `.dotnet` and
    everything with `lock` in it, because deleting a shared lock lets two processes hold it.
  - Entries are first moved aside, so nobody can open them any more; then those in use are moved back, and only after that the rest is deleted.
    A process that comes back to a two-day-old entry at that moment misses it for a few seconds, or longer while a very large entry is checked.
    If a run ends early, what it had not finished checking goes back at once or, at the latest, at the start of the next run. If a name is taken again by then,
    the entry stays in `/tmp/.honua-lane-temp-checking-*`, and every run says so.
  - A source directory of a stopped container's mount does not count as used.
  - A failed delete makes the service fail, and so does a run that can move none of the idle entries: `systemctl status honua-lane-temp-cleanup`. To list without deleting:
    `sudo systemd-run --pipe --wait --uid=ubuntu -p "AmbientCapabilities=CAP_SYS_PTRACE CAP_DAC_READ_SEARCH" honua-lane-temp-cleanup --dry-run`
- **Idle checkouts of lanes.** `honua-idle-checkouts.timer` runs every ten minutes and removes whole `remote-run` checkouts:
  a lane's after 24 idle hours, a batch-queue slot's after 20 minutes. The next `remote-run` creates the checkout again and builds from scratch.
  - The queue has up to `HONUA_BATCH_CHECKOUTS_PER_BASE` slots for each trunk commit that a branch starts from. Lanes use a slot every few minutes
    for about an hour and then hardly ever again. On 30 December the 435 runs of four hours left 55 slots with 905 GiB. In a replay of those runs,
    20 minutes kept at most 29 slots and needed 66 full builds instead of 63; removing the build output after every run would have needed 435.
  - **On a changed version, look at the dry run (below) before the first removal**: turn the timer off before the convergence
    (`sudo systemctl disable --now honua-idle-checkouts.timer`), check the list, then turn it on (`sudo systemctl enable --now ...`).
    A convergence leaves the timer on or off, as it was. On a new host it is on from the start.
  - **The timer is on by decision since 30 December 2026**, after a review and a dry run of the 20-minute rule. Its first run removed
    45 checkouts and freed 700 GiB. If you find it off and nobody is checking a changed version, turn it on.
    Without it, old checkouts stay until less than 400 GiB is free. Then `remote-run` clears build output, and below 200 GiB it creates no new checkout.
  - Idle counts from the last start or end of a `remote-run` in the checkout: both change its directory. A request that waits in the queue
    holds no checkout. If one waits longer than 20 minutes, its slot may be gone; it then builds from scratch.
    Below 200 GiB free, `remote-run` creates no checkout: the request goes back to the queue, or ends as `error` if its base has no other run.
  - It keeps a checkout with a `.honua-active.*` marker younger than 12 hours (`remote-run` treats older ones as left by a killed run),
    with a process or an open file in it, or mounted somewhere. If it cannot read every process, it removes nothing more and fails. It takes the lock under which `remote-run` marks a checkout, so no run can start in one that is being removed.
  - It ignores directories that are not worktrees of the repositories in `/home/ubuntu/repos`. A worktree added there by hand counts like a lane's. Files that only exist in a removed checkout are lost.
    A lane's uncommitted work is not among them: `remote-run` copies it from the lane's own worktree on every run.
  - A tree with files of another account, or in use or mounted when it should be deleted, stays as `/home/ubuntu/wt/.idle-*` or `.evict-*`, and every run names it. Look at it, then remove it as root.
  - It also deletes `.evict-*` directories older than a day, which an interrupted eviction of `remote-run` leaves.
  - To list without removing, leftovers of an interrupted run included, under the same restrictions as the service: `sudo systemctl start honua-idle-checkouts-dry-run`,
    then `journalctl -u honua-idle-checkouts-dry-run -o cat --no-pager`.
- **Workspace cleanup.** When a job ends, the service stops the account's rootless
  Docker and empties its home, including `runner/_work`, images and volumes. The
  next start restores the pristine home before registering again.
  - Emptying renames the home into `/home/.gate-runner-trash` in one step. `honua-gate-runner-trash.path` starts
    the deleter while homes wait, also after a crash or reboot. Ten jobs that end together
    once kept their runners away for up to eleven minutes, because all deleted at the same time.
  - One deleter runs at a time. Measured on the busy host, it deletes a 12 GiB home in 5 to 6 seconds; 386 jobs
    ended in the busiest hour. The disk has no I/O scheduler, so an I/O priority would have no effect.
  - Below the disk floor a runner deletes its own home before it goes on, so waiting homes cannot fill the disk.
  - The deleter logs every home, and a warning above 12 waiting ones: `journalctl -u honua-gate-runner-trash`. The
    heartbeat reports them as `homes_waiting`. Nothing sends an alert on either yet.
- **Runner package.** Root owns it, in `/opt/honua-actions-runner/<version>`, installed from the checksum-verified archive.
  Jobs link to its `externals` (600 of 683 MB) and copy the rest. A new version gets its own directory, so
  running jobs keep theirs; delete the old one after the last such job.
- **Disk guard.** Lane builds share the root volume. A runner registers for its next
  job only while at least `runner_min_free_disk_gib` (default 200) is free, because all runners can
  pass the check together and one job has used 43 GiB. Homes waiting for deletion count as used. Each runner's home, with its work directory
  and Docker layers, is emptied after its job. `remote-run` removes build output of idle lane
  checkouts below 400 GiB until 500 GiB is free. A runner
  retries every few seconds otherwise.
- **Routing.** honua-server sends part of its shard matrix to these runners when the
  repository variable `HONUA_HEAVY_RUNNER` holds the runner JSON
  (`{"group":"honua-heavy","labels":["honua-heavy"]}`); unset, every shard runs
  hosted. Fork pull requests always run hosted.

Rolling these runners out does not need a new host. The installer is idempotent:
it skips prerequisites already installed for the pinned runner version, provisions
only missing accounts and rewrites every runner's limits, so rerunning the applied
launch template's runner bootstrap converges the running host without touching
running jobs. When a change gives a running runner's number to another pool, the installer
refuses until the runners are drained: run `sudo honua-quiet-window drain` (running jobs finish;
no new ones start), wait for `busy=0` in `/run/honua-quiet-window`, converge, then run
`sudo honua-quiet-window resume`. Runner-enabled user data uses cloud-init’s native gzip decoding for Docker,
build tools, and runner setup together to stay below EC2's 16 KiB limit (13,866 of 16,384 bytes in the largest tested
configuration; the tests refuse more than 15,360). The NuGet, artifact store and quiet-window installers come from the SSM parameter
`gate-runner/installers-<hash>`, whose checksum the user data pins. An apply that changes them deletes the previous
parameter, so an older launch template version no longer boots. Full-line `# `
comments, unit descriptions, line continuations and, except in the two scripts that embed Python, indentation
are also dropped from the embedded scripts (the files keep them), so do not add
indentation-sensitive text to the others. Extract only the runner section
for a live convergence; the idle timer still installs before network bootstrap.
**An apply alone changes nothing on the running host**, only the next one; the convergence does.

Running jobs continue, but the convergence has side effects. Before it:

- **Compare `/etc/honua-gate-runner.json` with the template.** Limits are rewritten at once, so a value changed on the host is lost.
  Some values differ by design, because the installer adapts them to the host: `disabled_runners`, and on a host with at least
  350 GiB also `memory` and `trunk_full_pool`.
- **Pause the batch queue and wait until no lane runs.** The host's Docker restarts when no container is running, which ends a
  `docker build` or pull. Runner jobs have their own Docker.
- **Note the timers that are off and the runners stopped by hand.** All timers of this section are enabled again: heartbeat, Spot notice,
  NuGet fill, artifact prune and lane temporary files. The idle-checkout timer stays on or off as it was. `apt-daily-upgrade.timer` restarts. Stopped runners start again,
  except the disabled ones, unless `/run/honua-quiet-window.hold` exists.

```bash
# After terraform apply, on the operator machine:
aws ec2 describe-launch-template-versions --region "$BUILD_REGION" \
  --launch-template-name "$(aws autoscaling describe-auto-scaling-groups --region "$BUILD_REGION" \
    --auto-scaling-group-names honua-lane-build-host \
    --query 'AutoScalingGroups[0].MixedInstancesPolicy.LaunchTemplate.LaunchTemplateSpecification.LaunchTemplateName' --output text)" \
  --versions '$Latest' --query 'LaunchTemplateVersions[0].LaunchTemplateData.UserData' --output text |
  base64 -d | gunzip |
  sed -n '/^(umask 077 && cat > \/etc\/honua-gate-runner.json.new)/,$p' > runner-bootstrap.sh
# A failed query leaves an empty file, and an empty script succeeds without doing anything.
if test -s runner-bootstrap.sh; then
  ssh ubuntu@"$BUILD_HOST" 'sudo bash -c "apt_retry() { apt-get \"\$@\"; }; set -euo pipefail; source /dev/stdin"' < runner-bootstrap.sh
else
  echo "Empty script: nothing was converged." >&2
fi
ssh ubuntu@"$BUILD_HOST" 'sudo systemd-run --quiet --pipe --wait --uid=gate-runner-4 -p NoNewPrivileges=yes aws --version; systemctl --failed'
```

Then turn off again the timers you noted. If it stopped halfway, fix the cause and run it again; a second run repeats only the side effects above.

### Rollout of the 47-runner layout

1. **Plan and apply.** `root_volume_gib` must match the volume the launch template already has (2000), or
   the next host gets a smaller disk. Expect 0 to add, 5 to change, 0 to destroy: launch template,
   Auto Scaling group, security group, and two role policies that render unchanged. Apply the saved plan.
2. **Check first.** The one SSH address must be the operator's current address, or the apply locks you
   out. Lane memory that cannot be reclaimed must be far below 96 GiB:
   `grep -E '^(anon|shmem) ' /sys/fs/cgroup/user.slice/user-1000.slice/memory.stat`.
3. **Drain.** Pause lane builds, wait for any trunk full run to end, then run
   `sudo honua-quiet-window drain` until `busy=0`.
4. **Converge** with the command above. It starts no runner and leaves the hold in place until step 6. The command skips the
   idle-stop script, which also stops abandoned lane commands. Install it from the same user data:
   `sed -n '/^cat > \/usr\/local\/sbin\/honua-build-host-idle-stop/,/^systemctl enable --now honua-build-host-idle-stop.timer/p'`.
5. **Docker.** If containers kept it running, `sudo systemctl restart docker`, which ends them. Then
   `docker info` must work and a new container's `/proc/<pid>/cgroup` must name `lanedocker.slice`.
6. **Start:** `sudo honua-quiet-window resume` starts 39 of the 47 runners, 16 of them heavy (all 47, 20 of them heavy, on `m8a.24xlarge`). To begin with eight heavy,
   use `resume {1..11} {24..43}` and add `resume {12..19}` later
   (on `m8a.24xlarge` also `{44..47}` and `{20..23}`). Watch shard durations, free memory and
   I/O wait for one PR Gate cycle.
7. Leave 20 to 23 down on a host with two-thread cores (see Sizing), and 44 to 47 on one with less than 350 GiB. To lower `heavy_runner_started_count` later, drain before
   converging: the installer disables a runner but does not stop one that is up.
8. Run the host check below with a trunk full-run runner, 24 to 35 (or 44 to 47 where they start).

**Rollback.** The previous installer does not refuse to renumber running runners, so the drain is required:

1. Revert the workflow change that sends more shards to this host, if it has merged.
2. `sudo honua-quiet-window drain` until `busy=0`.
3. `sudo systemctl disable honua-gate-runner@{31..47}.service`. To go back only to twelve trunk runners, disable
   `{44..47}` instead. Otherwise they retry registration for ever.
4. Remove the limits that the previous installer does not know:

   ```bash
   sudo rm -f /etc/systemd/system/{user,user-1000,lanedocker}.slice.d/50-build-host.conf /etc/docker/daemon.json
   sudo systemctl daemon-reload
   ```

   Then restart Docker once its containers may end.
5. Revert, plan with the same `root_volume_gib`, apply, and converge with the reverted README's command;
   its marker line differs.
6. `sudo honua-quiet-window resume`. The daily 12:00 UTC drain is back.

### Replacing the host with another instance type

There must never be two build hosts. The group's maximum of one does not ensure that: honua-server's PR Gate and any waiting
`remote-run` set the capacity back to one when they find zero, and the group then starts a new host while the old one is
still shutting down. So launches stay suspended until the old host is terminated.

```bash
group=honua-lane-build-host   # and: export AWS_REGION=<region>
```

1. **Check** that the region offers the type and that the Spot quota covers its vCPUs:
   `aws ec2 describe-instance-type-offerings --location-type availability-zone --filters Name=instance-type,Values=m8a.24xlarge`
   and `aws service-quotas get-service-quota --service-code ec2 --quota-code L-34B43A08`. The live variables must have
   `root_volume_gib = 2000` and must not override the memory limits or `heavy_runner_started_count`.
2. **Plan and apply** the saved plan. The running host does not change. **From here on, a Spot interruption or an idle stop
   brings up the new type unattended**, so go on at once. Do not apply this root again until step 6 is done: an apply can end the suspension.
3. **Empty the host.** Copy off what is needed: the disk goes, with lane checkouts, uncollected results, package caches and lab data.
   Pause the batch queue and stop `remote-run` in the lanes. Wait for trunk full runs and PR Gate runs to end, then run
   `sudo honua-quiet-window drain` until `/run/honua-quiet-window` shows `busy=0`.
   **Then list the PR Gate runs that are still unfinished**, for step 8. Their remaining shards need test files that earlier jobs
   built and left on the old disk; without these a shard builds them itself and can run into its time limit:
   `gh run list -R honua-io/honua-server --workflow pr-gate.yml --status in_progress --limit 100`, and the same with `--status queued`.
4. **Suspend launches, then end the old host** and wait until it is gone:

   ```bash
   aws autoscaling suspend-processes --auto-scaling-group-name "$group" --scaling-processes Launch
   aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$group" \
     --query 'AutoScalingGroups[0].SuspendedProcesses[].ProcessName' --output text   # must print Launch
   old=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$group" \
     --query 'AutoScalingGroups[0].Instances[].InstanceId' --output text)
   aws autoscaling terminate-instance-in-auto-scaling-group --instance-id "$old" --should-decrement-desired-capacity
   aws ec2 wait instance-terminated --instance-ids "$old"
   ```

   Whoever sets the capacity to one meanwhile starts nothing. PR Gate jobs use hosted runners and `remote-run` waits.
   **Nothing alarms while launches are suspended.** If your session ends here, there is no build host until someone runs
   step 5. That is accepted because the pause takes minutes and an operator attends it. Whoever finds the group empty checks
   the `SuspendedProcesses` query above and runs step 5.
5. **Allow launches again.** This also undoes step 4 when the replacement is called off:

   ```bash
   aws autoscaling resume-processes --auto-scaling-group-name "$group" --scaling-processes Launch
   aws autoscaling set-desired-capacity --auto-scaling-group-name "$group" --desired-capacity 1
   ```

6. **Boot without runners.** A new host starts all its runners at the end of its boot. As soon as SSH answers, which is minutes earlier, run:

   ```bash
   ssh ubuntu@"$BUILD_HOST" 'sudo bash -s' <<'HOLD'
   touch /run/honua-quiet-window.hold
   install -d /etc/systemd/system/honua-gate-runner@.service.d
   printf '[Unit]\nConditionPathExists=!/run/honua-quiet-window.hold\n' > /etc/systemd/system/honua-gate-runner@.service.d/quiet-window.conf
   HOLD
   ```

   The boot then starts no runner, and the hold stays until step 8. After `cloud-init status --wait`,
   `systemctl is-active 'honua-gate-runner@*'` must show none. If it shows some, the hold came too late: drain them.
7. **Check** `nproc`, `free -g`, the limits (`systemctl show -p MemoryMax user.slice user-1000.slice trunkfull.slice lanedocker.slice`)
   and `jq .disabled_runners /etc/honua-gate-runner.json`. A runner account must be able to start `aws` with a job's restrictions:
   `sudo systemd-run --quiet --pipe --wait --uid=gate-runner-4 -p NoNewPrivileges=yes aws --version`.
8. **Canary.** `sudo honua-quiet-window resume 4` starts one heavy runner. When its first job has passed,
   `sudo honua-quiet-window resume` starts the others. Then lift the pause of the batch queue, at eight runs at once.
   In the next PR Gate run, the log of `PR Gate / Runner select` must say `build host online`. With `build host unreadable`,
   test shards go to hosted runners while this host stands idle.
   Wait until every run listed in step 3 has ended; one failed 40 minutes after its first job on the new host.
   Then rerun each one that failed in `Build missing managed test outputs`, with all its jobs:
   `gh run rerun <run id> -R honua-io/honua-server`. `--failed` is not enough, because it does not build the files again.

**Rollback.** Changing the order of the types is not enough, because it is only a preference. Revert the change, which leaves the old type
as the only one, apply, and repeat steps 3 to 8 with it. A fault that only concerns limits or runner counts needs a convergence, not a replacement.

### Growing the running host's disk

An apply changes the disk only for the next host. `grow-root-volume.sh` brings the running host's volume to the size, IOPS
and throughput of the applied launch template, without a restart, and then grows the partition and the filesystem:

```bash
cd infrastructure/terraform/bootstrap/aws-build-host
BUILD_REGION=... BUILD_HOST=... ./grow-root-volume.sh           # reports only
BUILD_REGION=... BUILD_HOST=... ./grow-root-volume.sh --apply
```

- **It refuses** when the group does not have exactly one instance in service, a modification is in progress, the filesystem is
  not clean, the template declares less than the volume has, the AWS identity may not modify the volume, or a trunk full-run
  job is running or cannot be ruled out. The report also counts other CI jobs, which do not stop it.
- **It cannot be undone.** A volume cannot shrink; only a new host gets a smaller disk.
- **One change at a time.** AWS accepts the next change only when the previous one is `completed`, and at most four in
  24 hours.
- **The new size** is usable within seconds to minutes. The new IOPS and throughput can take hours, sometimes more than a
  day; until then the disk is at least as fast as before.
- **After an interruption,** run it again. It finishes the partition and filesystem steps.
- **Check:** it prints the volume's values and the filesystem size. `df -h /` on the host must show the new size.

## Short-job runners

Every honua-server workflow run starts with control jobs of 10 to 60 seconds (hygiene, clean
code, runner selection, the PR Gate summary). A runner needs about 35 seconds between two
jobs, so their throughput depends on the number of runners. With `gate_runner_enabled`,
`short_runner_count` (default 8, at most 12) adds small runners for them.

- **Label.** They carry only `honua-short` and join the group `honua-heavy`, so no new group
  is needed. The heavy runners carry `honua-short` too: twenty started runners serve it by default. A job that
  asks for `honua-heavy` expects 8 vCPUs and 16 GiB and never lands on a short-job runner.
- **Limits.** 4 vCPUs and 8 GiB each. Eight add 32 vCPUs and 64 GiB to the ceilings,
  which are not reservations. Each slice has a quarter of the default CPU weight, so short
  jobs yield to lane builds and the other runners when the host is busy.
- **No service containers.** They hide other accounts' processes, like the PR Gate runners.
- **Numbering.** They follow the first twelve trunk full-run runners (`gate-runner-36` to `gate-runner-43` with the defaults), so
  adding them renumbers no running runner. Changing the count of an earlier pool shifts
  every pool after it and needs the drain described above.
- **Heartbeat.** They are not counted in `idle`, `heavy` or `trunk_full`.
- **Routing.** honua-server sends its control jobs to `HONUA_LIGHT_RUNNER`. Do not set it to
  `honua-short` until both of these are true:

  1. honua-server's `server-tests-light` job (`ci.yml`) no longer uses `HONUA_LIGHT_RUNNER`
     but a variable of its own. That job starts PostgreSQL as a service container, which
     fails on a short-job runner.
  2. The convergence is done and the runners list `honua-short`.

  ```bash
  gh variable set HONUA_LIGHT_RUNNER -R honua-io/honua-server \
    --body '{"group":"honua-heavy","labels":["honua-short"]}'
  ```

  Jobs already queued keep asking for `honua-heavy`, which the heavy runners still serve. To
  go back, set the label to `honua-heavy` again.

Rollout and rollback follow "Rollout of the 47-runner layout". To send short jobs elsewhere, set the
variable back first and let queued `honua-short` jobs finish.

## Trunk full-run runners

With `gate_runner_enabled`, `trunk_full_runner_count` (default 16, at most 16) adds
ephemeral runners that take only honua-server's trunk full CI run, with the same
one-job registration, wipe and isolation as the runners above. They are numbered after
the heavy runners (`gate-runner-24` to `gate-runner-35` with the defaults). Those above twelve come last
(`gate-runner-44` to `gate-runner-47`) and start only on a host with at least 350 GiB: sixteen need about
51 GiB, more than the pool may use on a smaller one.

- **Own label.** They carry only `honua-trunk-full`, without `self-hosted`, `linux` or
  `x64`, so no other job can match them.
- **Full trunk runs only, enforced on the host.** Before the first step, the job
  admission hook refuses any job that is not a `schedule` or `workflow_dispatch` run of
  honua-server's `ci.yml` on `refs/heads/trunk`, and refuses deferred-shard and affected
  dispatches of it. It recognises the pool by its cgroup, which a job cannot set. The
  runner group (setup below) limits the pool to honua-server and to that workflow file
  before a job is even assigned.
- **Fixed limits for the pool.** All of them run under `trunkfull.slice`, capped at
  `trunk_full_pool_cpu_quota_percent` (default 4800, 48 vCPUs) and
  `trunk_full_pool_memory_max_gib` (default 48). On a 128-vCPU, 247 GiB host that leaves
  80 vCPUs and about 199 GiB. Within it, one runner may use up to 8 vCPUs and 16 GiB, a
  hosted runner's memory. Twelve at 16 GiB would need 192 GiB, so the pool limit
  assumes an average of 4 GiB (measured: 3 GiB, at most 10 GiB in one runner); at the limit the kernel ends a process in this pool, not
  a lane build. The pool has half the CPU weight of the other runners and lane sessions
  together, so it yields first when the host is busy, and systemd's per-user task limit. With the gate, heavy and short-job caps (210 vCPUs, 432 GiB) the ceilings total 258
  vCPUs and 480 GiB, more than a 128-vCPU host has: they are not reservations, and with every pool at its cap lane builds
  would compete for the host.
- **No shared artifact store.** Pull request jobs write `/var/lib/honua-managed-artifacts`,
  so these runners are not in its group and use GitHub artifacts instead.
- **Heartbeat.** `trunk_full: {"version": 1, "idle": N}` counts idle runners of this pool.
  The `idle` and `heavy` fields do not change.
- **Service containers.** Without root, Docker's systemd cgroup driver works only inside
  `user-UID.slice`: Docker reads that slice's `cgroup.controllers`, and runc finds the
  account's own systemd manager through the slice name. This pool runs in `trunkfull.slice`
  instead, so its Docker uses `native.cgroupdriver=cgroupfs`. The runner and pool limits
  cover its containers, but a container's own `--memory`, `--cpus` or `--pids-limit` is
  accepted and not enforced. That includes the limits honua-server's `PostgresFixture` sets
  for its bounded tests. A test that needs such a limit enforced must not run here. Each
  runner's slice allows 2% of the kernel's tasks, so one runner cannot use up the pool's.
- **Disk.** Twelve more job directories share the root volume. Each runner still waits
  while less than `runner_min_free_disk_gib` is free.

**Create the runner group before the live convergence.** Without it all trunk full-run runners
retry every one to three minutes, take no jobs and spend the App's API quota that the other runners
need:

```bash
repo_id=$(gh api repos/honua-io/honua-server --jq .id)
gh api -X POST orgs/honua-io/actions/runner-groups -f name=honua-trunk-full \
  -f visibility=selected -F allows_public_repositories=true \
  -F "selected_repository_ids[]=${repo_id}" -F restricted_to_workflows=true \
  -f "selected_workflows[]=honua-io/honua-server/.github/workflows/ci.yml@refs/heads/trunk"
gh api orgs/honua-io/actions/runner-groups --jq '.runner_groups[]
  | select(.name == "honua-trunk-full")
  | {visibility, restricted_to_workflows, selected_workflows, workflow_restrictions_read_only}'
```

The answer must show `"visibility": "selected"`. `restricted_to_workflows` should be `true`;
GitHub documents that setting for Enterprise Cloud, so if this plan does not keep it, the
admission hook alone limits the workflow. If GitHub rejects the request, repeat it without
`restricted_to_workflows` and `selected_workflows[]`. Without the restriction another
honua-server job that names the label can be assigned a runner; the hook ends it before its
first step, at the cost of that one registration.

Once the runners register, check that each lists only the label `honua-trunk-full`.

An idle pool runner keeps the Docker it started with. After a convergence without a drain, restart the idle pool runners. The script reads the pool's runner numbers
from the host, leaves out those the host does not start by itself, deregisters each runner first and restarts only those GitHub agrees to
remove, which excludes a runner with a job. It names the ones it skipped or could not start
and exits 1. Run it again when the skipped runners' jobs end:

```bash
cd infrastructure/terraform/bootstrap/aws-build-host
ssh ubuntu@"$BUILD_HOST" 'sudo bash -s' < restart-idle-pool-runners.sh
```

**Host check.** Before a trunk run depends on the pool, and again after every Docker,
containerd or runc upgrade on the host, start and remove a PostGIS service container as one
pool account (here runner 24). It prints `OK:` or fails. Then restart that runner with the
same guard, so that its next job starts without the check's image:

```bash
ssh ubuntu@"$BUILD_HOST" 'sudo bash -s 24' < check-service-container.sh
ssh ubuntu@"$BUILD_HOST" 'sudo bash -s 24' < restart-idle-pool-runners.sh
```

**Task limit.** The first command must print about 38,000 (2% of the host's task limit), not
`infinity`. After the first full run, the second must show `max 0`: no process was refused.

```bash
ssh ubuntu@"$BUILD_HOST" 'systemctl show -p TasksMax trunkfull-$(id -u gate-runner-24).slice'
ssh ubuntu@"$BUILD_HOST" 'cat /sys/fs/cgroup/trunkfull.slice/trunkfull-$(id -u gate-runner-24).slice/pids.events'
```

To take the pool out of use, unset honua-server's `HONUA_TRUNK_FULL_RUNNER` variable and let a full run that
already uses it finish.

`aws-light-runners` embeds the same installer, so its next plan also shows new user data.
Applying that root replaces the light host and cancels its running jobs: drain it first.
This rollout does not need it.

Measure the pool on the host:

```bash
cat /sys/fs/cgroup/trunkfull.slice/memory.peak /sys/fs/cgroup/trunkfull.slice/memory.events
```

`memory.peak` includes reclaimable page cache; `oom_kill` above 0 means the limit ended a
process.

To stop using the pool, delete honua-server's `HONUA_TRUNK_FULL_RUNNER` variable: idle
runners cost nothing. Removing it from a running host gives its first numbers to the
short-job runners: apply `trunk_full_runner_count = 0`, then drain, converge and resume as
described under "Heavy test-shard runners".

### Runner process cleanup and running-host convergence

Each runner service uses `KillMode=control-group` for its job processes. Each
account's systemd user manager, which runs its rootless Docker, is the system
service `honua-gate-user@N.service` (same `KillMode`), not a lingering
`user@UID.service`: stopping a lingering user's manager makes systemd-logind
stall every new login for about 25 s (honua-iac#543). The unit mounts a private
`/run/user/UID` tmpfs (10% of RAM, as logind would) and removes it on stop. The
pre-job and post-job hooks stop only that unit.
Do not open a login session as a runner account: logind would mount its own
`/run/user/UID` over the job's and remove it at logout. Cleanup must never signal processes by
UID or stop `user-UID.slice`: rootful containers can share the numeric UID, and
that slice also contains the active runner service.

This correction applies to the existing host through the live convergence above;
no host replacement is required. Apply the versioned launch-template change and
rerun only its runner bootstrap. The prepare hook is replaced atomically, and
`daemon-reload` updates the unit configuration without restarting active jobs.
The next natural job stop/start uses the corrected cleanup. The operator owns
this rollout; source validation alone does not prove the installed cohort stable.

The offline bootstrap suite checks both lifecycle hooks and cleanup configuration.
Its opt-in systemd fixture creates a temporary system account and three uniquely
named transient services with that UID in separate cgroups, runs the production cleanup function
in `ExecStartPre` and `ExecStopPost`, and checks the foreign service survives while
runner/manager processes stop. Only the manager unit name and filesystem cleanup
are substituted; process signaling uses real systemd and kernel cgroups. The
fixture removes its services and account afterward. CI runs:

```bash
sudo env HONUA_SYSTEMD_CGROUP_TEST=1 python3 -m unittest discover \
  -s infrastructure/terraform/bootstrap/aws-build-host/tests \
  -p test_gate_runner_cleanup.py -v
```

`test_lane_temp_cleanup.py` has root tests too, with a real mount, open file and lock. CI runs them the same way.

### PR Gate tool and environment contract

The three selected jobs (`pr-gate`, `fast-tests`, `format`) use the same image.
The dependency audit covers `lean-gate`, `format-check`, `managed-test-artifacts`,
`setup-dotnet-ci`, their admission/generation/build/boot scripts, and the
conditional public installation proof in honua-server's PR Gate workflow.

| Consumer | Required tools and provisioning |
| --- | --- |
| Checkout, admission, classification, scope and retry scripts | Bash, git, gh, jq, the libcurl command-line client, OpenSSL, coreutils (including timeout, sha256sum, base64, realpath), findutils, grep, sed, awk, procps and util-linux. Ubuntu/base installers provide these; the runner installer adds gh from GitHub's signed official apt repository. |
| Python admission fixtures, certification/CITE contracts, scope planners, managed artifact packing and generated indexes | Python 3 with its standard library (including venv, unittest, sqlite3, ssl, tarfile and compression modules); pip and `PyYAML>=6,<7` for `okf-requirements.txt`. Distro python3-venv/pip/yaml plus a private venv with system-site-packages keep pip installs off the system interpreter. |
| Markdown command policy | PowerShell 7 from Microsoft's official Ubuntu repository; it runs in both lean-gate and the docs-only exit. |
| Managed builds, format, generators and tests | setup-dotnet installs the workflow/global.json SDK into writable storage: `$HOME/.dotnet` by default; setup-dotnet-ci overrides this with `$RUNNER_TEMP/honua-managed-sdk/<sdk>` for managed artifacts. Existing native dependencies include ICU, OpenSSL, zlib, fontconfig/DejaVu and libatomic; the runner dependency installer completes the runtime prerequisites. |
| Testcontainers PostGIS, boot/migration smoke, public installation proof | Docker engine/CLI, buildx and Compose from Docker's official apt repository. Each runner uses its own rootless daemon through DOCKER_HOST/XDG_RUNTIME_DIR; host PostgreSQL/psql is unnecessary because psql runs inside the image. |
| Managed artifact npm dependencies | Host Node 24 and npm from NodeSource's official 24.x repository. The managed action declares Node >=24. JavaScript actions also use the runner distribution's bundled Node runtime. Enabling runners upgrades the base image's Node 22 to 24. |
| SDK/Python downloads, caches and artifact archives | tar, gzip, xz, zip, unzip and zstd; the HTTP download client and CA certificates. RUNNER_TOOL_CACHE/AGENT_TOOLSDIRECTORY point to `$HOME/.cache/toolcache`, allowing setup-python's conditional Python 3.11 installation without privileged writes. The installation proof creates its own SDK venv. |
| Locale, time and limits | locales/tzdata; LANG=LC_ALL=C.UTF-8, TZ=UTC, and a 65,536 soft / 524,288 hard open-file limit. Culture-specific tests set their own culture. No extra process-limit override is needed. |

The workflow's hosted-image disk cleanup uses best-effort `sudo ... || true`;
it grants no privileges to these accounts. GitHub/AWS CLIs used by the hosted
`runner-select` job are separate from this image's job requirements. The root
registration/heartbeat service uses the existing AWS CLI; jobs cannot access
its credential or instance metadata.

Before GitHub registration and again before starting Runner.Listener,
`honua-gate-runner-check` verifies required
executables, Node/PowerShell/PyYAML compatibility, writable SDK/tool caches,
locale/time/open-file limits, and rootless Docker/buildx/Compose. A failing image
cannot advertise idle readiness. Each pristine home template is root-owned and
stored beneath a root-only parent; restore explicitly transfers ownership of the
copy to its unprivileged account. SDKs, Python installs and caches are disposable
and reset with every job. No secrets are baked into the template.

Validate locally without cloud access:

```bash
terraform fmt -check -recursive infrastructure/terraform
terraform fmt -check -recursive docs/devops/examples
terraform -chdir=infrastructure/terraform/bootstrap/aws-build-host validate -no-color
terraform -chdir=infrastructure/terraform/bootstrap/aws-build-host test -no-color
python3 -m unittest discover -s infrastructure/terraform/bootstrap/aws-build-host/tests -p 'test_*.py'
```

A passing local test does not prove a replacement image or workflow run. After
the operator applies and replaces the drained host, verify both services stay
ready, then enable the repository selector and record a normal non-skipped PR
run's job conclusions, `i-` runner names, execution and queue times. Compare build
10–14 minutes, fast tests 6–12 minutes and format 8–21 minutes before expanding
the runner workload. Server test shards use the heavy runners above, not these.

### Shared NuGet fallback folder

Each job starts with an empty home, so without a host copy every job downloads
the ~1.7 GB NuGet package archive from the Actions cache (measured 18 Nov 2026:
Setup .NET 77-86 s on these runners against 31 s hosted, about 50 s of it the
archive). `install-nuget-fallback.sh` adds `honua-nuget-fill`, a system account
with no credentials. Its timer checks honua-server trunk every two hours. When
the package inputs (`*.csproj`, `*.props`, `*.targets`, `NuGet.config`,
`global.json`) change, it restores `Honua.sln` with the trunk-pinned SDK into
`/var/lib/honua-nuget-fallback/staging`. A root `ExecStopPost` step runs after
systemd has killed the unit's processes, and only for a successful fill. It
moves the staged tree into a root-only directory and refuses it if it holds
anything other than regular files and directories. It then publishes it as a
root-owned, read-only `gen-<hash>` and repoints `current` (only ever to a
root-owned generation).

- Trust: the account cannot reach instance metadata (`IPAddressDeny`) and can
  write only `staging/` (`ProtectSystem=strict`). It runs trunk's restore, which
  is merged code, with a throwaway HOME and a per-run SDK. No run can change
  an SDK, user config or package that a later run or job uses. Runners and the
  fill account cannot write published generations.
- Source mapping: the fill uses the repository's `NuGet.config`. GitHub
  Packages refuses the account, so private packages are never fetched, and
  every `honua.*` directory is deleted before publication. A job therefore
  cannot get a Honua package from nuget.org through this folder.
- Only complete packages (with `.nupkg.metadata`) are published. A restore with
  fewer than 100 packages, or fewer than 90% of the current generation's count,
  keeps the current generation. A missing or stale package costs the job a
  normal download, never a different package.
- Account id: the account and its group are pinned to UID/GID 70100. Under
  rootful Docker a container process keeps its numeric id on the host, and
  images commonly run as 0-999 (the postgres/PostGIS server is 999), 1000-1001,
  1654, 10001 or 65532-65534. An unpinned `useradd --system` id landed on 999,
  and the publish step's former `pkill -u` then killed every container Postgres
  every two hours. 70100 lies above the 16-bit ids images use and below the
  100000+ subordinate ids `useradd` gives rootless runner accounts. A bootstrap
  rerun deletes an account with any other id (without signalling its processes),
  recreates it with the pinned id and removes the throwaway `staging/` tree.
- Process cleanup: the unit uses `KillMode=control-group`, so systemd kills the
  fill's whole cgroup before `ExecStopPost`. Nothing signals processes by user
  or UID.
- The fill waits while free disk is below the runners' `min_free_disk_gib`
  plus 20 GiB. `current` and the previous generation are kept. A job that pins
  a generation can lose it only if trunk's package inputs change twice while
  it runs.

The runner environment exports `HONUA_NUGET_FALLBACK=/var/lib/honua-nuget-fallback/current`.
The light runners share that environment file but have no folder. A consumer
must treat a missing path as "no fallback". Pending honua-server change:
`setup-dotnet-ci` will use the folder only for jobs that opt in and only when it
resolves to a read-only generation, and will then skip the Actions cache
archive. Until then nothing reads it. After apply and a bootstrap rerun, check
`systemctl status honua-nuget-fallback-fill`, `readlink /var/lib/honua-nuget-fallback/current`
and that `id honua-nuget-fill` reports 70100.

### Host-local managed test artifact store

When `gate_runner_enabled = true`, `install-managed-artifact-store.sh` provisions
`/var/lib/honua-managed-artifacts` (`blobs/` and `runs/`) owned by
`root:honua-managed-artifacts` (pinned GID `70101`, mode `2770` with default
group ACLs) and limits that group to the gate and heavy runner accounts;
trunk full-run runners stay out because pull request jobs write the store. When the
runner can write the directory, `/etc/honua-gate-runner-env` exports
`HONUA_MANAGED_ARTIFACT_LOCAL_STORE=/var/lib/honua-managed-artifacts` so PR Gate
producers and build-host heavy shards can hand off SHA-256-verified managed test
archives without redundant GitHub Actions uploads. Light hosts do not run this
installer and leave the variable unset.

Retention and disk usage are bounded by `honua-managed-artifact-prune.timer`
(every 15 minutes):

- Age retention (`managed_artifact_store_retention_hours`, default `6`): expires
  manifests and unreferenced blobs older than the retention window, plus stale
  `.tmp.*` staging files older than 30 minutes, and removes empty run directories.
- Hard disk ceiling (`managed_artifact_store_max_gib`, default `20`): evicts
  oldest unreferenced blobs first, then oldest referenced blobs together with
  their referencing manifests if total blob bytes still exceed the ceiling.
- Isolation: the prune unit runs under `ProtectSystem=strict`, `NoNewPrivileges`,
  `KillMode=control-group`, and refuses symlinked store paths.

### Spot drain and CPU budget

On the two-minute spot warning, the notice service creates a root-owned volatile
`/run/honua-gate-runner-draining` marker before stopping heartbeat publication and
all runner services together. Service conditions and checks before registration
and listener startup prevent restarts from admitting more jobs. The marker lasts
until reboot. Stopping the listeners sends GitHub's runner-shutdown signal;
GitHub records interrupted jobs as failed, rather than transparently reassigning
a running job. The honua-server full-CI shutdown observer requests one retry of
those failed jobs after the attempt completes. Successful jobs are retained;
product failures and second interruptions remain failures.

The runner ceilings add up to more than the host has; "Sizing" above gives the measured
demand they are based on.
Do not infer a reserved CPU budget from an idle heartbeat. Changing the ceilings
requires Terraform configuration and the documented bootstrap rollout; this
change does not apply infrastructure or silently change active job limits.

The light-host configuration also supplies the shared installer's per-account
`runners` array and 40 GiB free-disk floor. Light accounts retain their configured
CPU and memory ceilings and enable service-container process visibility. Their
heartbeat counts idle light listeners without advertising heavy capacity.
