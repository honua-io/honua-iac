# Appended after install-build-tools.sh when gate_runner_enabled is true.
# Each runner (PR Gate or heavy test shard) is an unprivileged account with its own rootless
# Docker. Before every job it gets a pristine home, a fresh daemon, no route to instance
# metadata and a just-in-time registration valid for exactly one job; after the job its
# home is emptied. Rerunning this script on a provisioned host adds missing runners and
# applies changed limits without restarting running ones.

# After a library upgrade needrestart restarts every service that uses the library. Ours would lose
# their jobs, and each runner starts anew after its job anyway. A Docker restart stops the host's
# containers and builds, so it waits until Docker is idle. Ubuntu's own rule for ^docker never restarts it; the same key replaces that rule.
# Written before this script installs any package.
install -d /etc/needrestart/conf.d
cat > /etc/needrestart/conf.d/honua.conf <<'NEEDRESTART'
$nrconf{override_rc}{qr(^honua-)} = 0;
$nrconf{override_rc}{$_} = !qx(timeout 10 docker ps -q || echo busy; pgrep -x "docker|docker-buildx|docker-compose") for qr(^docker), qr(^containerd);
NEEDRESTART

gate_config=/etc/honua-gate-runner.json
# A runner that is up keeps the account limits and port range of its number, so a number may change pool
# only while no runner is up. New runners at the end renumber nothing.
if [[ -f "$gate_config" ]] && systemctl is-active --quiet 'honua-gate-runner@*.service' &&
  ! jq -e -s '(.[0].runners | map(.pool)) as $old | (.[1].runners | map(.pool))[:$old | length] == $old' \
    "$gate_config" "$gate_config.new" > /dev/null; then
  echo 'This configuration renumbers the runners: run "honua-quiet-window drain" first.' >&2
  exit 1
fi
# The configuration is made to fit this host before it replaces the live one. The group limits are set for the
# smallest instance type, which also leaves the trunk runners above twelve down. A host with more memory has its
# own limits and starts them all.
use_large_host_limits() {
  local config="$1" total_gib limits_for="the smallest type"
  total_gib=$(( $(awk '/^MemTotal:/ {print $2}' "${meminfo:-/proc/meminfo}") / 1048576 ))
  if jq -e --argjson total "$total_gib" '.large_host // empty | $total >= .min_memory_gib' "$config" > /dev/null; then
    limits_for="a large host"
    jq '. + (.large_host | {memory, trunk_full_pool})' "$config" > "$config.resolved"
  else
    jq '.disabled_runners = (.disabled_runners // []) + (.disabled_runners_below_large_host // [])' "$config" > "$config.resolved"
  fi
  mv -f "$config.resolved" "$config"
  echo "This host has $total_gib GiB of memory and gets the limits for $limits_for."
}
# Two threads that share a core run at about half speed each, so such a host starts fewer heavy runners.
start_fewer_heavy_runners_on_threaded_cores() {
  local config="$1"
  (( $(lscpu -p=CORE,SOCKET | grep -v '^#' | sort -u | wc -l) < $(nproc --all) )) || return 0
  jq '.disabled_runners = ((.disabled_runners // []) + .disabled_runners_on_threaded_cores | unique)' "$config" > "$config.resolved"
  mv -f "$config.resolved" "$config"
}
# Not joined with &&, which would let a failed jq (a full disk) go on and leave an empty configuration.
(
  umask 077
  use_large_host_limits "$gate_config.new"
  start_fewer_heavy_runners_on_threaded_cores "$gate_config.new"
)
mv -f "$gate_config.new" "$gate_config"
gate() { jq -r ".$1" "$gate_config"; }

install_prerequisites() {
. /etc/os-release
curl -fsSL --retry 5 --retry-all-errors "https://packages.microsoft.com/config/ubuntu/${VERSION_ID}/packages-microsoft-prod.deb" -o /tmp/packages-microsoft-prod.deb
dpkg -i /tmp/packages-microsoft-prod.deb
# GitHub CLI's signed official repository supplies the admission checks' gh command.
install -d -m 0755 /etc/apt/keyrings
curl -fsSL --retry 5 --retry-all-errors https://cli.github.com/packages/githubcli-archive-keyring.gpg \
  -o /etc/apt/keyrings/githubcli-archive-keyring.gpg
chmod 0644 /etc/apt/keyrings/githubcli-archive-keyring.gpg
printf 'deb [arch=%s signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main\n' \
  "$(dpkg --print-architecture)" > /etc/apt/sources.list.d/github-cli.list
# Runner-enabled hosts need Node 24 for the managed artifact action's npm dependencies.
curl -fsSL --retry 5 --retry-all-errors https://deb.nodesource.com/setup_24.x | bash -
apt_retry update
apt_retry install -y "${packages[@]}"

# Ubuntu 24.04 confines unprivileged user namespaces; rootless Docker needs this exception.
cat > /etc/apparmor.d/usr.bin.rootlesskit <<'APPARMOR'
abi <abi/4.0>,
include <tunables/global>

/usr/bin/rootlesskit flags=(unconfined) {
  userns,
  include if exists <local/usr.bin.rootlesskit>
}
APPARMOR
apparmor_parser -r /etc/apparmor.d/usr.bin.rootlesskit
chmod 0750 /home/ubuntu

}
packages=(acl gh nodejs zip zstd xz-utils locales tzdata powershell uidmap slirp4netns dbus-user-session docker-ce-rootless-extras
  python3-pip python3-yaml)
if ! dpkg-query -W "${packages[@]}" > /dev/null 2>&1 || [[ ! -f /etc/apparmor.d/usr.bin.rootlesskit ]]; then
  install_prerequisites
fi

# The official bundle, not the snap: snap programs cannot start in a job, because runners have NoNewPrivileges.
install_aws_cli() {
  local staging
  staging="$(mktemp -d)"
  curl -fsSL --retry 5 --retry-all-errors -o "${staging}/aws.zip" \
    "https://awscli.amazonaws.com/awscli-exe-linux-x86_64-$(gate aws_cli_version).zip"
  echo "$(gate aws_cli_sha256)  ${staging}/aws.zip" | sha256sum --check --strict
  unzip -q "${staging}/aws.zip" -d "$staging"
  "${staging}/aws/install" --update
  rm -rf "${staging:?}"
}
[[ "$(readlink -f /usr/local/bin/aws)" == "/usr/local/aws-cli/v2/$(gate aws_cli_version)/"* ]] || install_aws_cli

# Every job starts from this package, so root installs and owns it. Each version has its own directory, complete
# once it has its name, because running jobs use the version they started with.
runner_package="/opt/honua-actions-runner/$(gate runner_version)"
install_runner_package() {
  local staging
  staging="$(mktemp -d /opt/honua-actions-runner/.new.XXXXXX)"
  curl -fsSL --retry 5 --retry-all-errors -o "${staging}/package.tar.gz" \
    "https://github.com/actions/runner/releases/download/v$(gate runner_version)/actions-runner-linux-x64-$(gate runner_version).tar.gz"
  echo "$(gate runner_sha256)  ${staging}/package.tar.gz" | sha256sum --check --strict
  install -d -m 0755 "${staging}/package"
  tar --no-same-owner -xzf "${staging}/package.tar.gz" -C "${staging}/package"
  "${staging}/package/bin/installdependencies.sh"
  mv -T "${staging}/package" "$runner_package"
  rm -rf "$staging"
}
install -d -m 0755 /opt/honua-actions-runner
[[ -d "$runner_package" ]] || install_runner_package
ln -sfn "$runner_package" /opt/honua-actions-runner/current.new
mv -fT /opt/honua-actions-runner/current.new /opt/honua-actions-runner/current

# Replaced atomically, like the registration script below: between jobs a runner may be running it.
cat > /usr/local/bin/honua-gate-dockerd.new <<'DOCKERD'
#!/bin/bash
set -euo pipefail
pool_first=7712
ports_per_runner=512
runner_limit=48
pool_last=$((pool_first + ports_per_runner * runner_limit - 1))
if [[ "${1:-}" == --check-host ]]; then
  read -r first last < /proc/sys/net/ipv4/ip_local_port_range
  if (( first <= pool_last && last >= pool_first )); then
    echo "Host ephemeral ports overlap the runner pool ${pool_first}-${pool_last}." >&2
    exit 1
  fi
  exit 0
fi
index="${HONUA_RUNNER_INDEX:-}"
if [[ ! "$index" =~ ^([1-9]|[123][0-9]|4[0-8])$ || "${_DOCKERD_ROOTLESS_CHILD:-}" != 1 ]]; then
  echo 'Expected a rootless child and runner index 1-48.' >&2
  exit 1
fi
# The kernel denies this unprivileged user namespace access to host network sysctls.
read -r inside_uid outside_uid mapped_count < /proc/self/uid_map
if [[ "${DOCKERD_ROOTLESS_ROOTLESSKIT_DETACH_NETNS:-}" != false ||
  "$inside_uid" != 0 || "$outside_uid" == 0 || "$mapped_count" != 1 ]]; then
  echo 'Expected a rootless user mapping and attached child network namespace.' >&2
  exit 1
fi
# A daemon keeps the range it started with: change this layout only on drained runners.
first=$((pool_first + (index - 1) * ports_per_runner))
last=$((first + ports_per_runner - 1))
sysctl -q -w "net.ipv4.ip_local_port_range=${first} ${last}" net.ipv4.tcp_tw_reuse=1
read -r actual_first actual_last < /proc/sys/net/ipv4/ip_local_port_range
if [[ "$actual_first" != "$first" || "$actual_last" != "$last" || "$(< /proc/sys/net/ipv4/tcp_tw_reuse)" != 1 ]]; then
  echo "Runner port range or reuse was not applied." >&2
  exit 1
fi
# Docker's systemd cgroup driver works without root only inside user-UID.slice, which the trunk full-run
# pool leaves for its capped slice. There containers stay in Docker's own cgroup: the slice's limits
# cover them, and a container's own memory or CPU limit is ignored.
[[ "$(< /proc/self/cgroup)" != */trunkfull.slice/* ]] || set -- "$@" --exec-opt native.cgroupdriver=cgroupfs
exec /usr/bin/dockerd "$@"
DOCKERD
chmod 0755 /usr/local/bin/honua-gate-dockerd.new
mv -f /usr/local/bin/honua-gate-dockerd.new /usr/local/bin/honua-gate-dockerd
/usr/local/bin/honua-gate-dockerd --check-host

configure_rootless_ports() {
  local directory="$1/.config/systemd/user/docker.service.d"
  install -d -m 0755 "$directory"
  cat > "$directory/50-honua-ports.conf" <<PORTS
[Service]
Environment="DOCKERD=/usr/local/bin/honua-gate-dockerd"
Environment="HONUA_RUNNER_INDEX=$2"
Environment="DOCKERD_ROOTLESS_ROOTLESSKIT_DETACH_NETNS=false"
PORTS
}

cat > /usr/local/sbin/honua-gate-runner-registration.new <<'REGISTRATION'
#!/bin/bash
set -euo pipefail
umask 077
config=/etc/honua-gate-runner.json
setting() { jq -r ".$1" "$config"; }
base64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
github() {
  curl -fsS --connect-timeout 5 --max-time 20 --retry 2 -H "@$1" \
    -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' "${@:2}"
}
cleanup_credentials() {
  if [[ -f "${secrets}/runner-auth" ]]; then
    github "${secrets}/runner-auth" -X DELETE https://api.github.com/installation/token > /dev/null || true
  fi
  rm -rf "${secrets:?}"
}
# An ephemeral runner may already have removed itself after its job.
delete_runner() {
  local status
  status="$(curl -sS --connect-timeout 5 --max-time 20 --retry 2 \
    -H "@${secrets}/runner-auth" -H 'Accept: application/vnd.github+json' \
    -H 'X-GitHub-Api-Version: 2022-11-28' -X DELETE -o /dev/null -w '%{http_code}' \
    "https://api.github.com/orgs/$(setting org)/actions/runners/$1")"
  [[ "$status" == 204 || "$status" == 404 ]]
}
group_id_named() {
  github "${secrets}/runner-auth" "https://api.github.com/orgs/$(setting org)/actions/runner-groups?per_page=100" |
    jq -r --arg name "$1" '.runner_groups[] | select(.name == $name) | .id'
}
remove_offline_runners() {
  local group_id="$1" page=1 response id selected
  local ids=()
  # Collect every page before deletion so shrinking pages cannot skip registrations.
  while :; do
    response="$(github "${secrets}/runner-auth" \
      "https://api.github.com/orgs/$(setting org)/actions/runner-groups/${group_id}/runners?per_page=100&page=${page}")"
    selected="$(jq -r '.runners[] | select(.status == "offline" and .busy == false) |
      select(.name | test("^i-[0-9a-f]+-[0-9]+-[0-9]+$")) | .id' <<< "$response")"
    while read -r id; do
      [[ -z "$id" ]] || ids+=("$id")
    done <<< "$selected"
    [[ "$(jq '.runners | length' <<< "$response")" -eq 100 ]] || break
    page=$((page + 1))
  done
  for id in "${ids[@]}"; do
    delete_runner "$id" || echo "Could not remove offline runner ${id}." >&2
  done
}
mode="${1:?registration mode required}"
case "$mode" in
  register|remove)
    index="${2:?runner index required}"
    [[ "$index" =~ ^[1-9][0-9]*$ ]]
    state="/run/honua-gate-runner-state/${index}"
    [[ "$mode" != remove || -f "$state" ]] || exit 0
    ;;
  prune) ;;
  *) exit 2 ;;
esac
secrets="$(mktemp -d -p /run)"
trap cleanup_credentials EXIT
/usr/local/bin/aws ssm get-parameter --region "$(setting region)" --name "$(setting app_parameter)" \
  --with-decryption --query Parameter.Value --output text > "${secrets}/app.json"
jq -r .private_key "${secrets}/app.json" > "${secrets}/key.pem"
header="$(printf '{"alg":"RS256","typ":"JWT"}' | base64url)"
payload="$(jq -cn --arg app "$(jq -r .app_id "${secrets}/app.json")" --argjson now "$(date +%s)" \
  '{iat: ($now - 60), exp: ($now + 540), iss: $app}' | base64url)"
signature="$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "${secrets}/key.pem" -binary | base64url)"
printf 'Authorization: Bearer %s.%s.%s\n' "$header" "$payload" "$signature" > "${secrets}/app-auth"
installation="$(github "${secrets}/app-auth" "https://api.github.com/orgs/$(setting org)/installation" | jq -r .id)"
github "${secrets}/app-auth" -X POST -d '{"permissions":{"organization_self_hosted_runners":"write"}}' \
  "https://api.github.com/app/installations/${installation}/access_tokens" |
  jq -r '"Authorization: Bearer " + .token' > "${secrets}/runner-auth"

case "$mode" in
  prune)
    for group in $(jq -r '[.runners[].group] | unique | .[]' "$config"); do
      group_id="$(group_id_named "$group")"
      if [[ -n "$group_id" ]]; then
        remove_offline_runners "$group_id"
      else
        echo "Runner group ${group} does not exist." >&2
      fi
    done
    ;;
  remove)
    id="$(cat "$state")"
    [[ "$id" =~ ^[0-9]+$ ]]
    delete_runner "$id"
    rm -f "$state"
    ;;
  register)
    user="gate-runner-${index}"
    runner="$(jq -c --argjson index "$index" '.runners[$index - 1]' "$config")"
    group="$(jq -r .group <<< "$runner")"
    group_id="$(group_id_named "$group")"
    [[ -n "$group_id" ]] || { echo "Runner group ${group} does not exist." >&2; exit 1; }
    install -d -m 0700 /run/honua-gate-runner-state

    imds="$(curl -fsS -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token)"
    instance="$(curl -fsS -H "X-aws-ec2-metadata-token: ${imds}" http://169.254.169.254/latest/meta-data/instance-id)"
    request="$(jq -cn --arg name "${instance}-${index}-$(date +%s)" --argjson group "$group_id" \
      --argjson labels "$(jq -c .labels <<< "$runner")" \
      '{name: $name, runner_group_id: $group, labels: $labels, work_folder: "_work"}')"
    install -d -o "$user" -g "$user" -m 0700 "/run/honua-gate-runner/${index}"
    github "${secrets}/runner-auth" -X POST -d "$request" "https://api.github.com/orgs/$(setting org)/actions/runners/generate-jitconfig" |
      jq -e '{id: .runner.id, encoded_jit_config}' > "${secrets}/registration.json"
    id="$(jq -er '.id | numbers' "${secrets}/registration.json")"
    printf '%s\n' "$id" > "$state"
    jq -er .encoded_jit_config "${secrets}/registration.json" |
      install -o "$user" -g "$user" -m 0400 /dev/stdin "/run/honua-gate-runner/${index}/jitconfig"
    ;;
esac
REGISTRATION
chmod 0700 /usr/local/sbin/honua-gate-runner-registration.new
mv -f /usr/local/sbin/honua-gate-runner-registration.new /usr/local/sbin/honua-gate-runner-registration

prepare_file="$(mktemp /usr/local/sbin/.honua-gate-runner-prepare.XXXXXX)"
cat > "$prepare_file" <<'PREPARE'
#!/bin/bash
# Runs as root before each job of runner $1, and with --clean after it.
set -euo pipefail
index="$1"
user="gate-runner-${index}"
uid="$(id -u "$user")"
home="/home/${user}"
config=/etc/honua-gate-runner.json
setting() { jq -r ".$1" "$config"; }

# The runner unit kills its job cgroup; this stops only its rootless Docker cgroup.
end_previous_job() { systemctl stop "honua-gate-user@${index}.service"; }

# Container users map to the account's subordinate UIDs, so their files count as the job's too.
# The complete search enters the directories of every account, so its time grows with their files. It runs before a
# runner takes its next job; the stop timeout leaves room only for what lies directly in the shared directories.
remove_temporary_files() {
  local sub_start sub_count owned
  IFS=: read -r _ sub_start sub_count < <(grep "^${user}:" /etc/subuid)
  owned=( \( -user "$user" -o \( -uid "+$((sub_start - 1))" -uid "-$((sub_start + sub_count))" \) \) )
  if [[ "$1" == direct ]]; then
    find /tmp /var/tmp /dev/shm -xdev -mindepth 1 -maxdepth 1 "${owned[@]}" -execdir rm -rf --one-file-system -- {} +
  else
    find /tmp /var/tmp /dev/shm -xdev -mindepth 1 "${owned[@]}" -delete
  fi 2>/dev/null || true
}

free_gib() { df -BG --output=avail / | tail -1 | tr -dc 0-9; }

# Jobs that end together would slow each other's deletes for minutes, so the home is renamed away in one step
# and honua-gate-runner-trash.service deletes it. Below the disk floor the runner waits for its own delete.
empty_home() {
  if [[ -n "$(ls -A "$home" 2>/dev/null)" ]]; then
    { (( $(free_gib) >= $(setting min_free_disk_gib) )) &&
      mv -T "$home" "/home/.gate-runner-trash/${index}-$(date +%s%N)"; } ||
      find "$home" -mindepth 1 -delete
  fi
  install -d -o "$user" -g "$user" -m 0700 "$home"
}

restore_pristine_home() {
  local package
  package="$(readlink -e /opt/honua-actions-runner/current)"
  empty_home
  rsync -a --chown="${user}:${user}" "/var/lib/honua-gate-runner/home-${index}/" "${home}/"
  install -d -o "$user" -g "$user" -m 0700 "${home}/.cache/tmp"
  # The bundled Node.js versions are nearly 90% of the package, and jobs only read them: link to them.
  rsync -a --exclude=/externals --chown="${user}:${user}" "${package}/" "${home}/runner/"
  ln -s "${package}/externals" "${home}/runner/"
  systemctl start "honua-gate-user@${index}.service"
  for _ in $(seq 1 60); do
    [[ -S "/run/user/${uid}/docker.sock" ]] && return 0
    sleep 1
  done
  echo "Rootless Docker for ${user} did not start." >&2
  return 1
}

block_instance_metadata() {
  local rule=(OUTPUT -m owner --uid-owner "$uid" -d 169.254.0.0/16 -j REJECT)
  iptables -C "${rule[@]}" 2>/dev/null || iptables -I "${rule[@]}"
  local rule6=(OUTPUT -m owner --uid-owner "$uid" -d fd00:ec2::254/128 -j REJECT)
  ip6tables -C "${rule6[@]}" 2>/dev/null || ip6tables -I "${rule6[@]}"
}

require_free_disk() {
  # Files waiting for deletion still count as used.
  if (( $(free_gib) < $(setting min_free_disk_gib) )); then
    echo "Only $(free_gib) GiB free; runner ${index} waits for disk before taking a job." >&2
    return 1
  fi
}

check_prerequisites() {
  # Unlike runuser/PAM, setpriv preserves the service's open-file limit. Jobs have no new privileges either.
  setpriv --reuid "$uid" --regid "$(id -g "$user")" --init-groups --no-new-privs \
    env HOME="$home" /bin/bash -c '. /etc/honua-gate-runner-env; exec /usr/local/bin/honua-gate-runner-check'
}

end_previous_job
[[ "${2:-}" != --clean ]] || { remove_temporary_files direct; empty_home; exit 0; }
remove_temporary_files all
[[ ! -e /run/honua-gate-runner-draining ]] || exit 1
require_free_disk
restore_pristine_home
block_instance_metadata
check_prerequisites
[[ ! -e /run/honua-gate-runner-draining ]] || exit 1
# Every start costs GitHub API calls, so a failed registration must not repeat at the restart interval.
/usr/local/sbin/honua-gate-runner-registration register "$index" || { sleep $((60 + RANDOM % 120)); exit 1; }
PREPARE
chmod 0700 "$prepare_file"
mv -f "$prepare_file" /usr/local/sbin/honua-gate-runner-prepare

# Job admission. GitHub assigns a job by the labels its workflow file names, so the host
# decides which jobs run: the runner calls this hook after a job is assigned and before its
# first step. Replaced atomically, and before the start wrapper that requires it.
admit_file="$(mktemp /usr/local/bin/.honua-gate-runner-admit.XXXXXX)"
cat > "$admit_file" <<'ADMIT'
#!/bin/bash
# Admits a job only when its event comes from the repository that owns the run. The event
# and the repository name are written by the runner from GitHub's job message. A runner of the
# trunk full-run pool also admits only a full run of honua-server's CI workflow on trunk.
set -euo pipefail
trap '' HUP INT QUIT TERM
# A failed hook only marks the job failed. Any exit other than admission therefore ends the
# worker that called this hook, so that no step of the job starts. The runner is registered
# for this one job and its service starts again with a new registration.
trap '[[ $? -eq 0 || $PPID -le 1 ]] || kill -KILL "$PPID"' EXIT
refuse() {
  echo "::error::This runner refuses the job: $1."
  # The job log ends with the worker, so the host journal keeps the reason.
  /usr/bin/timeout 2 /usr/bin/logger -t honua-gate-runner-admit "refused a job: $1" || true
  exit 1
}
[[ -n "${GITHUB_REPOSITORY:-}" ]] || refuse "the repository is unknown"
# The kernel names the runner's own slice, so a job's environment cannot hide its pool.
if [[ "$(< /proc/self/cgroup)" == */trunkfull.slice/* ]]; then
  [[ "${GITHUB_WORKFLOW_REF:-}" == honua-io/honua-server/.github/workflows/ci.yml@refs/heads/trunk &&
    "${GITHUB_EVENT_NAME:-}" =~ ^(schedule|workflow_dispatch)$ ]] &&
    command -p jq -e '.inputs | (.deferred_shards // "") == "" and
      ((.selective_base // "") == "" or "\(.full_ci)" == "true")' "${GITHUB_EVENT_PATH:-}" > /dev/null 2>&1 ||
    refuse "it is not a full CI run on trunk"
fi
[[ -r "${GITHUB_EVENT_PATH:-}" ]] || refuse "the event is unreadable"
command -p jq -e -s --arg repository "$GITHUB_REPOSITORY" '
  def own: type == "string" and ascii_downcase == ($repository | ascii_downcase);
  def from_repository(name): . == null or (type == "object" and ((try name catch null) | own));
  length == 1 and (.[0] | type == "object"
    and (.pull_request | from_repository(.head.repo.full_name))
    and (.workflow_run | from_repository(.head_repository.full_name)))
' "$GITHUB_EVENT_PATH" > /dev/null 2>&1 || refuse "its source is not the repository that owns the run, or cannot be read"
ADMIT
chmod 0755 "$admit_file"
mv -f "$admit_file" /usr/local/bin/honua-gate-runner-admit.sh
# Fail the bootstrap here, rather than every runner start, when others could replace the hook.
[[ "$(stat -Lc %u /usr/local/bin)" == 0 && -z "$(find /usr/local/bin -maxdepth 0 -perm /022)" ]] ||
  { echo "The job admission hook directory must be root-only." >&2; exit 1; }

cat > /usr/local/bin/honua-gate-runner-run <<'RUN'
#!/bin/bash
# Starts runner $1 for the single job its just-in-time configuration registers.
set -euo pipefail
[[ ! -e /run/honua-gate-runner-draining ]] || exit 1
jit_file="/run/honua-gate-runner/$1/jitconfig"
ACTIONS_RUNNER_INPUT_JITCONFIG="$(< "$jit_file")"
export ACTIONS_RUNNER_INPUT_JITCONFIG
rm -f "$jit_file"
. /etc/honua-gate-runner-env
/usr/local/bin/honua-gate-runner-check
# Set after the environment file. A runner starts only with an admission hook that it can
# run and that only root can change.
admit=/usr/local/bin/honua-gate-runner-admit.sh
root_only() { [[ "$(stat -Lc %u "$1")" == 0 ]] && (( (8#$(stat -Lc %a "$1") & 8#022) == 0 )); }
if ! { [[ -f "$admit" && -r "$admit" && -x "$admit" ]] && root_only "$admit" && root_only "${admit%/*}"; }; then
  echo "The job admission hook is missing or is not root-only." >&2
  exit 1
fi
export ACTIONS_RUNNER_HOOK_JOB_STARTED="$admit"
cd "${HOME}/runner"
exec ./run.sh
RUN

cat > /etc/honua-gate-runner-env <<'ENVIRONMENT'
# These paths are private, writable, and reset with the home after every job.
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
export DOCKER_HOST="unix://${XDG_RUNTIME_DIR}/docker.sock"
export TMPDIR="${HOME}/.cache/tmp"
export DOTNET_INSTALL_DIR="${HOME}/.dotnet" DOTNET_ROOT="${HOME}/.dotnet"
export RUNNER_TOOL_CACHE="${HOME}/.cache/toolcache" AGENT_TOOLSDIRECTORY="${HOME}/.cache/toolcache"
export PATH="${HOME}/.venv/bin:${HOME}/.dotnet:${HOME}/.local/bin:${PATH}"
export LANG=C.UTF-8 LC_ALL=C.UTF-8 TZ=UTC DOTNET_CLI_TELEMETRY_OPTOUT=1
# Shared and read-only (install-nuget-fallback.sh); job setup resolves its current generation.
export HONUA_NUGET_FALLBACK=/var/lib/honua-nuget-fallback/current
# Shared host-local managed test artifact store (install-managed-artifact-store.sh); absent on light hosts
# and closed to the trunk full-run pool.
[[ ! -w /var/lib/honua-managed-artifacts ]] || export HONUA_MANAGED_ARTIFACT_LOCAL_STORE=/var/lib/honua-managed-artifacts
ENVIRONMENT
chmod 0644 /etc/honua-gate-runner-env

# Fail before advertising readiness when a replacement image lacks workflow prerequisites.
cat > /usr/local/bin/honua-gate-runner-check <<'CHECK'
#!/bin/bash
set -euo pipefail
for tool in gh jq python3 pwsh docker git zip unzip curl node npm tar gzip xz zstd timeout openssl; do
  command -v "$tool" > /dev/null
done
aws --version
node -e 'if (Number(process.versions.node.split(".")[0]) < 24) process.exit(1)'
python3 -c 'import yaml; assert int(yaml.__version__.split(".")[0]) == 6'
python3 -m pip install --dry-run --no-index 'PyYAML>=6,<7'
pwsh -NoLogo -NoProfile -Command '$ErrorActionPreference="Stop"; if ($PSVersionTable.PSVersion.Major -lt 7) { exit 1 }'
for directory in "$DOTNET_INSTALL_DIR" "$RUNNER_TOOL_CACHE"; do
  [[ -d "$directory" && -w "$directory" ]]
done
[[ "$(locale charmap)" == UTF-8 ]]
[[ "$(date +%Z)" == UTC ]]
[[ "$(ulimit -n)" -ge 65536 ]]
docker buildx version
docker compose version
docker info --format '{{json .SecurityOptions}}' | jq -e 'index("name=rootless") != null' > /dev/null
CHECK
chmod 0755 /usr/local/bin/honua-gate-runner-check

cat > /usr/local/sbin/honua-gate-runner-heartbeat <<'HEARTBEAT'
#!/bin/bash
# Publishes this instance and its idle PR Gate runner count for the PR Gate runner selection.
set -euo pipefail
config=/etc/honua-gate-runner.json
setting() { jq -r ".$1" "$config"; }
imds="$(curl -fsS -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token)"
instance="$(curl -fsS -H "X-aws-ec2-metadata-token: ${imds}" http://169.254.169.254/latest/meta-data/instance-id)"
idle=0
for index in $(jq -r '.runners | to_entries[] | select(.value.pool == "gate" or .value.pool == "light") | .key + 1' "$config"); do
  user="gate-runner-${index}"
  if pgrep -u "$user" -x Runner.Listener > /dev/null && ! pgrep -u "$user" -x Runner.Worker > /dev/null; then
    idle=$((idle + 1))
  fi
done
worker_absent() {
  local status=0
  pgrep -u "$1" -x Runner.Worker > /dev/null || status=$?
  [[ "$status" == 1 ]]
}
pool_idle_count() {
  local index user count=0
  for index in $(jq -r --arg pool "$1" '.runners | to_entries[] | select(.value.pool == $pool) | .key + 1' "$config"); do
    user="gate-runner-${index}"
    if systemctl is-active --quiet "honua-gate-runner@${index}.service" &&
      pgrep -u "$user" -x Runner.Listener > /dev/null && worker_absent "$user"; then
      count=$((count + 1))
    fi
  done
  echo "$count"
}
heavy_idle_count() {
  jq -e '
    .runners | select(type == "array") | map(select(.pool | IN("trunk-full", "short") | not)) |
    select(all(.[]; .pool == "gate" or .pool == "heavy")) |
    map(select(.pool == "heavy")) |
    select(length > 0) |
    select(all(.[]; (.labels | type) == "array" and (.labels | index("honua-heavy")) != null))
    | true' "$config" > /dev/null || { echo 0; return; }
  pool_idle_count heavy
}
heavy_idle="$(heavy_idle_count)"
/usr/local/bin/aws ssm put-parameter --region "$(setting region)" --name "$(setting heartbeat_parameter)" \
  --type String --overwrite --value \
  "$(jq -cn --arg instance "$instance" --argjson at "$(date +%s)" --argjson idle "$idle" \
    --argjson heavy_idle "$heavy_idle" --argjson trunk_full_idle "$(pool_idle_count trunk-full)" \
    --argjson homes_waiting "$(find /home/.gate-runner-trash -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)" \
    '{instance: $instance, at: $at, idle: $idle, homes_waiting: $homes_waiting, heavy: {version: 1, idle: $heavy_idle},
      trunk_full: {version: 1, idle: $trunk_full_idle}}')" > /dev/null
HEARTBEAT
chmod 0700 /usr/local/sbin/honua-gate-runner-prepare /usr/local/sbin/honua-gate-runner-heartbeat
chmod 0755 /usr/local/bin/honua-gate-runner-run

cat > /etc/systemd/system/honua-gate-runner@.service <<'SERVICE'
[Unit]
Description=Ephemeral build-host runner %i
Wants=network-online.target
Wants=honua-gate-runner-prune.service
After=network-online.target honua-gate-runner-prune.service
StartLimitIntervalSec=0
ConditionPathExists=!/run/honua-gate-runner-draining

[Service]
User=gate-runner-%i
ExecStartPre=+/usr/local/sbin/honua-gate-runner-prepare %i
ExecStart=/usr/local/bin/honua-gate-runner-run %i
ExecStopPost=+/usr/local/sbin/honua-gate-runner-registration remove %i
ExecStopPost=+/usr/local/sbin/honua-gate-runner-prepare %i --clean
TimeoutStopSec=45
Restart=always
RestartSec=5
TimeoutStartSec=5min
KillMode=control-group
LimitNOFILE=65536:524288
NoNewPrivileges=yes
ProtectSystem=full
ProtectProc=invisible
InaccessiblePaths=-/home/ubuntu -/root

[Install]
WantedBy=multi-user.target
SERVICE

cat > /etc/systemd/system/honua-gate-runner-prune.service <<'SERVICE'
[Unit]
Description=Remove abandoned offline build-host runner registrations
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/honua-gate-runner-registration prune
TimeoutStartSec=5min
SERVICE

cat > /usr/local/sbin/honua-gate-runner-spot-notice <<'SPOT'
#!/bin/bash
set -euo pipefail
imds="$(curl -fsS --connect-timeout 2 --max-time 5 -X PUT \
  -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token)"
status="$(curl -sS --connect-timeout 2 --max-time 5 -o /dev/null -w '%{http_code}' \
  -H "X-aws-ec2-metadata-token: ${imds}" http://169.254.169.254/latest/meta-data/spot/instance-action)"
[[ "$status" == 200 ]] || exit 0
# Volatile until reboot: no runner may register again on this departing instance.
install -m 0600 /dev/null /run/honua-gate-runner-draining
systemctl stop honua-gate-runner-heartbeat.timer honua-gate-runner-heartbeat.service || true
units=()
for index in $(seq 1 "$(jq -r .runner_count /etc/honua-gate-runner.json)"); do
  units+=("honua-gate-runner@${index}.service")
done
systemctl stop "${units[@]}"
SPOT
chmod 0700 /usr/local/sbin/honua-gate-runner-spot-notice

cat > /etc/systemd/system/honua-gate-runner-spot-notice.service <<'SERVICE'
[Unit]
Description=Deregister build-host runners on a spot interruption notice

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/honua-gate-runner-spot-notice
SERVICE

cat > /etc/systemd/system/honua-gate-runner-spot-notice.timer <<'TIMER'
[Unit]
Description=Check for a spot interruption notice every five seconds

[Timer]
OnBootSec=5s
OnUnitActiveSec=5s
AccuracySec=1s

[Install]
WantedBy=timers.target
TIMER

cat > /etc/systemd/system/honua-gate-runner-heartbeat.service <<'SERVICE'
[Unit]
Description=Publish PR Gate runner readiness
ConditionPathExists=!/run/honua-gate-runner-draining

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/honua-gate-runner-heartbeat
SERVICE

cat > /etc/systemd/system/honua-gate-runner-heartbeat.timer <<'TIMER'
[Unit]
Description=Publish PR Gate runner readiness every thirty seconds

[Timer]
OnBootSec=30s
OnUnitActiveSec=30s
AccuracySec=5s

[Install]
WantedBy=timers.target
TIMER

# A lingering user@ under logind stalls every new login for 25 s after each per-job stop,
# so each runner's user manager is a plain system service instead.
cat > /etc/systemd/system/honua-gate-user@.service <<'SERVICE'
[Unit]
Description=User manager for build-host runner %i, outside logind

[Service]
User=gate-runner-%i
Type=notify-reload
ExecStart=/usr/lib/systemd/systemd --user
KillMode=control-group
Delegate=pids memory cpu
DelegateSubgroup=init.scope
TasksMax=infinity
TimeoutStopSec=120s
KeyringMode=private
OOMScoreAdjust=100
SERVICE

# systemd nests a slice under the part of its name before the dash: every trunk full-run runner
# sits in trunkfull.slice, whose limits cover the whole pool.
runner_slice() {
  jq -r --argjson index "$1" --arg uid "$(id -u "gate-runner-$1")" \
    '.runners[$index - 1] | (if .pool == "trunk-full" then "trunkfull" else "user" end) + "-\($uid).slice"' "$gate_config"
}

# Like logind's runtime directory: a private tmpfs, 10% of RAM, gone after each job.
configure_user_manager() {
  local uid gid
  uid="$(id -u "gate-runner-$1")" gid="$(id -g "gate-runner-$1")"
  install -d "/etc/systemd/system/honua-gate-user@$1.service.d"
  cat > "/etc/systemd/system/honua-gate-user@$1.service.d/50-account.conf" <<MANAGER
[Service]
Slice=$(runner_slice "$1")
Environment=XDG_RUNTIME_DIR=/run/user/${uid}
ExecStartPre=+/bin/sh -c 'install -d -m 0700 /run/user/${uid} && mount -t tmpfs -o mode=0700,uid=${uid},gid=${gid},size=10%%,nosuid,nodev tmpfs /run/user/${uid}'
ExecStopPost=+/bin/sh -c 'umount -l /run/user/${uid}; rmdir /run/user/${uid}'
MANAGER
}

# Root-owned templates and a root-only parent prevent jobs from changing the next job's home.
install -d -m 0700 /var/lib/honua-gate-runner
provision_account() {
  local index="$1" user="gate-runner-$1" uid
  useradd --create-home --shell /bin/bash "$user"
  uid="$(id -u "$user")"
  chmod 0700 "/home/${user}"
  configure_rootless_ports "/home/${user}" "$index"
  chown -R "${user}:${user}" "/home/${user}/.config"
  configure_user_manager "$index"
  systemctl daemon-reload
  systemctl start "honua-gate-user@${index}.service"
  for _ in $(seq 1 30); do
    [[ -S "/run/user/${uid}/bus" ]] && break
    sleep 1
  done
  runuser -u "$user" -- env "XDG_RUNTIME_DIR=/run/user/${uid}" "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/${uid}/bus" \
    dockerd-rootless-setuptool.sh install > /dev/null
  # Isolated pip installs avoid Ubuntu's externally-managed system Python (PEP 668).
  # The distro PyYAML satisfies okf-requirements.txt inside this disposable venv.
  runuser -u "$user" -- python3 -m venv --system-site-packages "/home/${user}/.venv"
  install -d -o "$user" -g "$user" -m 0700 "/home/${user}/.dotnet" "/home/${user}/.cache/toolcache"
  install -d -m 0700 "/var/lib/honua-gate-runner/home-${index}"
  rsync -a --exclude .local/share/docker "/home/${user}/" "/var/lib/honua-gate-runner/home-${index}/"
  chown -R root:root "/var/lib/honua-gate-runner/home-${index}"
}

runner_resource_environment() {
  jq -er --argjson index "$1" '.runners[$index - 1] |
    (.memory_max_gib * 1024 * 0.6 | floor) as $ram |
    ([1, (.cpu_quota_percent / 100 | floor)] | max) as $threads |
    "[Service]\nEnvironment=\"CODEQL_RAM=\($ram)\" \"CODEQL_THREADS=\($threads)\""' "$gate_config"
}

limits='"[Slice]\nCPUQuota=\(.cpu_quota_percent)%\nMemoryMax=\(.memory_max_gib)G"'
if jq -e .trunk_full_pool "$gate_config" > /dev/null; then
  install -d /etc/systemd/system/trunkfull{,-}.slice.d
  # Half the CPU weight of user.slice, so lane builds and the other runners win a contended host.
  # The task limit is the one systemd gives every user slice.
  jq -r ".trunk_full_pool | $limits + \"\nCPUWeight=50\nTasksMax=33%\"" "$gate_config" \
    > /etc/systemd/system/trunkfull.slice.d/50-pool.conf
  # Applies to each runner's slice, so one runner cannot use up the pool's tasks.
  printf '[Slice]\nTasksMax=2%%\n' > /etc/systemd/system/trunkfull-.slice.d/50-pool.conf
fi
# Memory limits for everything that is not trunk full-run work: user.slice holds the PR runners and the
# lane sessions, whose own limit is inside it. Lane containers belong to the host's Docker, outside both.
if jq -e .memory "$gate_config" > /dev/null; then
  lane_uid="$(id -u ubuntu)"
  install -d /etc/systemd/system/{user,"user-$lane_uid",lanedocker}.slice.d
  printf '[Slice]\nMemoryMax=%sG\n' "$(gate memory.user_slice_gib)" > /etc/systemd/system/user.slice.d/50-build-host.conf
  printf '[Slice]\nMemoryMax=%sG\nCPUWeight=400\n' "$(gate memory.lane_sessions_gib)" > "/etc/systemd/system/user-$lane_uid.slice.d/50-build-host.conf"
  printf '[Slice]\nMemoryMax=%sG\nCPUWeight=50\n' "$(gate memory.lane_containers_gib)" > /etc/systemd/system/lanedocker.slice.d/50-build-host.conf
  echo '{"cgroup-parent":"lanedocker.slice"}' > /etc/docker/daemon.json
  # Docker reads it only when it starts, and a start stops running containers.
  [[ -n "$(docker ps -q)" ]] || systemctl restart docker
  # When user.slice is full, the kernel ends the process with the highest score first. The Actions runner gives its
  # jobs 500, to which their memory adds up to 100. Lanes come in over SSH and inherit this one, so they go first.
  ssh_setting=/etc/systemd/system/ssh.service.d/50-build-host.conf
  install -d /run/sshd "${ssh_setting%/*}"
  grep -qsx OOMScoreAdjust=700 "$ssh_setting" || printf '[Service]\nOOMScoreAdjust=700\n' > "$ssh_setting"
  # Only a service that started before the setting was written lacks it.
  if (( $(stat -c %Y "$ssh_setting") > $(date -d "$(systemctl show -p ExecMainStartTimestamp --value ssh)" +%s) )); then
    # SSH is the only way into this host: a bad configuration must not stop the listener.
    /usr/sbin/sshd -t
    systemctl daemon-reload
    # Open sessions survive the restart and keep their score until they end.
    systemctl restart ssh
  fi
fi
for index in $(seq 1 "$(gate runner_count)"); do
  user="gate-runner-${index}"
  id -u "$user" > /dev/null 2>&1 || provision_account "$index"
  configure_rootless_ports "/var/lib/honua-gate-runner/home-${index}" "$index"
  configure_user_manager "$index"
  slice="$(runner_slice "$index")"
  # The runner and its rootless Docker share the account's slice, so one ceiling covers both.
  install -d "/etc/systemd/system/${slice}.d" "/etc/systemd/system/honua-gate-runner@${index}.service.d"
  # Short jobs yield to lane builds and the other runners on a contended host.
  jq -r --argjson index "$index" \
    ".runners[\$index - 1] | $limits + (if .pool == \"short\" then \"\nCPUWeight=25\" else \"\" end)" "$gate_config" \
    > "/etc/systemd/system/${slice}.d/50-gate-runner.conf"
  printf '[Service]\nSlice=%s\n' "$slice" > "/etc/systemd/system/honua-gate-runner@${index}.service.d/50-slice.conf"
  runner_resource_environment "$index" > "/etc/systemd/system/honua-gate-runner@${index}.service.d/55-codeql-resources.conf"
  # The Actions runner reads /proc/1/cgroup before it starts service containers.
  proc_dropin="/etc/systemd/system/honua-gate-runner@${index}.service.d/60-service-containers.conf"
  if jq -e --argjson index "$index" '.runners[$index - 1].service_containers' "$gate_config" > /dev/null; then
    printf '[Service]\nProtectProc=default\n' > "$proc_dropin"
  else
    rm -f "$proc_dropin"
  fi
done
systemctl daemon-reload
systemctl enable --now honua-gate-runner-heartbeat.timer honua-gate-runner-spot-notice.timer
for index in $(seq 1 "$(gate runner_count)"); do
  if jq -e --argjson index "$index" '.disabled_runners // [] | any(. == $index)' "$gate_config" > /dev/null; then
    systemctl disable "honua-gate-runner@${index}.service"
  else
    systemctl enable --now --no-block "honua-gate-runner@${index}.service"
  fi
done
