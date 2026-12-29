#!/bin/bash
# Run on the operator machine: grows the running host's root volume to the size, IOPS and throughput that its applied launch
# template declares, then grows the partition and the filesystem. Without --apply it only reports what it would do.
# Rerunning it after an interruption finishes the job.
set -euo pipefail
: "${BUILD_REGION:?}" "${BUILD_HOST:?}"
apply="${1:-}"
[[ -z "$apply" || "$apply" == --apply ]] || { echo "usage: grow-root-volume.sh [--apply]" >&2; exit 2; }
refuse() { echo "Nothing changed: $1" >&2; exit 1; }
ec2() { aws ec2 "$@" --region "$BUILD_REGION" --output text; }
on_host() { ssh -n "ubuntu@${BUILD_HOST}" "$1"; }

group() {
  aws autoscaling describe-auto-scaling-groups --region "$BUILD_REGION" --output text \
    --auto-scaling-group-names honua-lane-build-host --query "AutoScalingGroups[0].$1"
}
read -r instance other < <(group "Instances[?LifecycleState=='InService'].InstanceId")
[[ "$instance" == i-* && -z "${other:-}" ]] || refuse "the group must have exactly one instance in service."
[[ "$(ec2 describe-instances --instance-ids "$instance" --query 'Reservations[0].Instances[0].PublicIpAddress')" == "$BUILD_HOST" ]] ||
  refuse "BUILD_HOST is not the address of the instance in service."
specification=MixedInstancesPolicy.LaunchTemplate.LaunchTemplateSpecification
read -r size iops throughput < <(ec2 describe-launch-template-versions \
  --launch-template-id "$(group "$specification.LaunchTemplateId")" --versions "$(group "$specification.Version")" \
  --query 'LaunchTemplateVersions[0].LaunchTemplateData.BlockDeviceMappings[0].Ebs.[VolumeSize,Iops,Throughput]')

mapfile -t volumes < <(ec2 describe-volumes --filters "Name=attachment.instance-id,Values=${instance}" --query 'Volumes[].[VolumeId]')
(( ${#volumes[@]} == 1 )) || refuse "the host has ${#volumes[@]} volumes, expected one."
volume="${volumes[0]}"
current() { ec2 describe-volumes --volume-ids "$volume" --query 'Volumes[0].[Size,Iops,Throughput,State]'; }
modification() {
  ec2 describe-volumes-modifications --filters "Name=volume-id,Values=${volume}" --query 'VolumesModifications[0].ModificationState'
}
read -r now_size now_iops now_throughput state < <(current)
echo "Volume now: ${now_size} GiB, ${now_iops} IOPS, ${now_throughput} MiB/s. Launch template: ${size} GiB, ${iops} IOPS, ${throughput} MiB/s."
[[ "$state" == in-use ]] || refuse "the volume is ${state}."
(( size >= now_size && iops >= now_iops && throughput >= now_throughput )) || refuse "the launch template declares less than the volume has."

root=/dev/nvme0n1p1
[[ "$(on_host 'findmnt -nvo SOURCE,FSTYPE / | xargs')" == "$root ext4" ]] || refuse "the root filesystem is not ext4 on ${root}."
[[ "$(on_host "sudo tune2fs -l $root | sed -n 's/^Filesystem state: *//p'")" == clean ]] || refuse "the filesystem is not clean."
trunk_jobs="$(on_host 'for n in $(sudo jq -r ".runners | to_entries[] | select(.value.pool == \"trunk-full\") | .key + 1" /etc/honua-gate-runner.json); do
  pgrep -u "gate-runner-$n" -x Runner.Worker; done | wc -l')"
if [[ "$size $iops $throughput" == "$now_size $now_iops $now_throughput" ]]; then
  change=0
else
  change=1
  case "$(modification)" in modifying | optimizing) refuse "a volume modification is in progress." ;; esac
fi
if [[ -z "$apply" ]]; then
  echo "Dry run: would $( (( change )) && echo "modify the volume, then " )grow the partition and the filesystem. Trunk full-run jobs running now: ${trunk_jobs}."
  exit 0
fi
# The disk can be slower while AWS optimises the volume.
[[ "$trunk_jobs" == 0 ]] || refuse "${trunk_jobs} trunk full-run jobs are running."

if (( change )); then
  ec2 modify-volume --volume-id "$volume" --size "$size" --iops "$iops" --throughput "$throughput" > /dev/null
  for _ in {1..60}; do
    modified="$(modification)"
    [[ "$modified" != optimizing && "$modified" != completed ]] || break
    sleep 5
  done
  [[ "$modified" == optimizing || "$modified" == completed ]] || { echo "The volume is still ${modified}; run this again later." >&2; exit 1; }
fi
# growpart exits 1 when the partition already fills the disk.
on_host "sudo growpart ${root%p1} 1 || [ \$? -eq 1 ]; sudo resize2fs $root"
echo "Volume now: $(current | xargs)"
filesystem_gib="$(on_host "df -BG --output=size / | tail -1 | tr -dc 0-9")"
echo "Filesystem now: ${filesystem_gib} GiB"
(( filesystem_gib * 100 >= size * 95 )) || { echo "The filesystem does not fill the volume." >&2; exit 1; }
