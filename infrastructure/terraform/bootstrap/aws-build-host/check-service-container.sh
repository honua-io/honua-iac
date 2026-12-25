#!/bin/bash
# Run as root on the build host: starts PostGIS on the rootless Docker of runner $1 as a CI service
# container would, checks that it stays inside the runner's slice, and removes it.
set -euo pipefail
index="${1:?runner number required}"
image="${2:-mirror.gcr.io/postgis/postgis:16-3.4}"
user="gate-runner-${index}"
uid="$(id -u "$user")"
name="honua-service-container-check-$$"
slice="$(systemctl show --value -p Slice "honua-gate-user@${index}.service")"

runner_docker() {
  timeout 300 setpriv --reuid "$uid" --regid "$(id -g "$user")" --init-groups \
    env HOME="/home/${user}" DOCKER_HOST="unix:///run/user/${uid}/docker.sock" docker "$@"
}

trap 'runner_docker rm --force --volumes "$name" > /dev/null' EXIT
runner_docker run --detach --name "$name" --env POSTGRES_HOST_AUTH_METHOD=trust "$image" > /dev/null
[[ "$(< "/proc/$(runner_docker inspect --format '{{.State.Pid}}' "$name")/cgroup")" == */"$slice"/* ]] ||
  { echo "The container runs outside ${slice}." >&2; exit 1; }
for _ in $(seq 1 60); do
  # The image's setup server listens only on its socket, so a TCP answer means setup is done.
  if runner_docker exec "$name" pg_isready --quiet --host 127.0.0.1; then
    echo "OK: ${user} started a PostGIS service container inside ${slice}."
    exit 0
  fi
  sleep 1
done
echo "PostGIS did not answer within 60 seconds." >&2
exit 1
