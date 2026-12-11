###############################################################################
# AWS Batch (Managed EC2 GPU Spot) — host isolation, launch template, security
# group, and dedicated CloudWatch log group.
###############################################################################

locals {
  gpu_batch_egress_https_cidrs = length(var.gpu_batch_egress_https_cidrs) > 0 ? var.gpu_batch_egress_https_cidrs : (
    var.gpu_batch_egress_vpc_endpoints_only ? [local.vpc_cidr_block] : ["0.0.0.0/0"]
  )

  # Single-container EC2 Batch jobs default to host networking, so IMDSv2 hop=1
  # alone does not stop uid 1001 from reaching link-local metadata or the host
  # ECS Agent loopback. Install persistent IPv4/IPv6 firewall rules before
  # Docker and ECS start so container processes remain credential-free.
  gpu_batch_user_data = base64encode(<<-EOF
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="==HONUA_GPU_BOUNDARY=="

--==HONUA_GPU_BOUNDARY==
Content-Type: text/x-shellscript; charset="us-ascii"

#!/bin/bash
set -euo pipefail

install -d -m 0755 /usr/local/sbin
cat <<'SCRIPT' >/usr/local/sbin/honua-gpu-imds-block.sh
#!/bin/bash
set -euo pipefail

if command -v iptables >/dev/null 2>&1; then
  for dst in 169.254.169.254/32 169.254.170.2/32 169.254.169.250/32; do
    iptables -C OUTPUT -d "$dst" -m owner --uid-owner 1001 -j REJECT 2>/dev/null || \
      iptables -I OUTPUT 1 -d "$dst" -m owner --uid-owner 1001 -j REJECT
  done
  iptables -C OUTPUT -d 127.0.0.1/32 -p tcp --dport 51678 -m owner --uid-owner 1001 -j REJECT 2>/dev/null || \
    iptables -I OUTPUT 1 -d 127.0.0.1/32 -p tcp --dport 51678 -m owner --uid-owner 1001 -j REJECT

  iptables -N DOCKER-USER 2>/dev/null || true
  for dst in 169.254.169.254/32 169.254.170.2/32 169.254.169.250/32; do
    iptables -C DOCKER-USER -d "$dst" -j DROP 2>/dev/null || \
      iptables -I DOCKER-USER 1 -d "$dst" -j DROP
  done
fi

if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -C OUTPUT -d fd00:ec2::254/128 -m owner --uid-owner 1001 -j REJECT 2>/dev/null || \
    ip6tables -I OUTPUT 1 -d fd00:ec2::254/128 -m owner --uid-owner 1001 -j REJECT
  ip6tables -C OUTPUT -d ::1/128 -p tcp --dport 51678 -m owner --uid-owner 1001 -j REJECT 2>/dev/null || \
    ip6tables -I OUTPUT 1 -d ::1/128 -p tcp --dport 51678 -m owner --uid-owner 1001 -j REJECT

  ip6tables -N DOCKER-USER 2>/dev/null || true
  ip6tables -C DOCKER-USER -d fd00:ec2::254/128 -j DROP 2>/dev/null || \
    ip6tables -I DOCKER-USER 1 -d fd00:ec2::254/128 -j DROP
fi

if [[ -d /etc/sysconfig ]]; then
  if command -v iptables-save >/dev/null 2>&1; then
    iptables-save >/etc/sysconfig/iptables
  fi
  if command -v ip6tables-save >/dev/null 2>&1; then
    ip6tables-save >/etc/sysconfig/ip6tables
  fi
fi
SCRIPT
chmod 0755 /usr/local/sbin/honua-gpu-imds-block.sh
/usr/local/sbin/honua-gpu-imds-block.sh

if command -v systemctl >/dev/null 2>&1 && [[ -d /etc/systemd/system ]]; then
  cat <<'UNIT' >/etc/systemd/system/honua-gpu-imds-block.service
[Unit]
Description=Honua GPU worker IMDS and ECS agent firewall hardening
DefaultDependencies=no
After=network-pre.target
Before=docker.service ecs.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/honua-gpu-imds-block.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable honua-gpu-imds-block.service
fi

# Enforce no-new-privileges in Docker daemon config while preserving NVIDIA
# runtime keys shipped by ECS_AL2_NVIDIA / ECS_AL2023_NVIDIA AMIs. AWS Batch's
# LinuxParameters API does not support capabilities.drop; running non-root
# uid 1001 with no-new-privileges keeps CapEff=0 and prevents setuid escalation.
if command -v python3 >/dev/null 2>&1; then
  install -d -m 0755 /etc/docker
  python3 - <<'PYDOCKER'
import json, pathlib
path = pathlib.Path("/etc/docker/daemon.json")
cfg = json.loads(path.read_text()) if path.exists() and path.read_text().strip() else {}
if cfg.get("no-new-privileges") is not True:
    cfg["no-new-privileges"] = True
    path.write_text(json.dumps(cfg, indent=2) + "\n")
PYDOCKER
  if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet docker; then
    systemctl restart docker
  fi
fi

--==HONUA_GPU_BOUNDARY==--
EOF
  )
}

# ---------------------------------------------------------------------------
# EC2 Launch Template — IMDSv2 required, hop_limit=1, encrypted gp3 root
# volume tagged for AWS Budgets cost allocation.
# ---------------------------------------------------------------------------

resource "aws_launch_template" "gpu_batch" {
  count       = local.gpu_batch_enabled ? 1 : 0
  name_prefix = "${local.gpu_batch_name}-imds-"
  description = "Hardened launch template for Honua Managed GPU Spot workers (IMDSv2 hop=1 + persistent iptables/ip6tables isolation)"

  user_data = local.gpu_batch_user_data

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = var.gpu_batch_root_volume_gib
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = local.gpu_batch_tags
  }

  tag_specifications {
    resource_type = "volume"
    tags          = local.gpu_batch_tags
  }

  tags = local.gpu_batch_tags

  lifecycle {
    create_before_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Security group — HTTPS egress + VPC DNS (UDP & TCP); ZERO RDS (5432) egress.
#
# Private subnets without ECS/ECR/CloudWatch/S3 VPC endpoints require outbound
# TCP/443 via NAT so the EC2 ECS agent can register and pull images. Operators
# running private VPC endpoints can set gpu_batch_egress_vpc_endpoints_only =
# true (plus gpu_batch_egress_https_prefix_list_ids for S3 ECR layers) or supply
# an explicit CIDR allowlist via gpu_batch_egress_https_cidrs.
# ---------------------------------------------------------------------------

#checkov:skip=CKV2_AWS_5: Security group is attached to Managed EC2 GPU Batch instances via the GPU compute environment.
resource "aws_security_group" "gpu_batch" {
  count = local.gpu_batch_enabled ? 1 : 0
  #checkov:skip=CKV2_AWS_5: Security group is attached to Managed EC2 GPU Batch instances via the GPU compute environment.
  name_prefix = "${local.gpu_batch_name}-"
  description = "Honua Managed GPU Batch worker security group — HTTPS egress + VPC DNS, no DB access"
  vpc_id      = local.vpc_id

  dynamic "egress" {
    for_each = local.gpu_batch_egress_https_cidrs
    content {
      description = "Outbound HTTPS (ECS agent / ECR / CloudWatch Logs / Honua API / allowlisted STAC)"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = [egress.value]
    }
  }

  dynamic "egress" {
    for_each = var.gpu_batch_egress_https_prefix_list_ids
    content {
      description     = "Outbound HTTPS to managed VPC prefix list (for example S3 gateway endpoint for ECR layers)"
      from_port       = 443
      to_port         = 443
      protocol        = "tcp"
      prefix_list_ids = [egress.value]
    }
  }

  egress {
    description = "VPC DNS resolution (UDP)"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = [local.vpc_cidr_block]
  }

  egress {
    description = "VPC DNS resolution (TCP fallback for large records and CNAME chains)"
    from_port   = 53
    to_port     = 53
    protocol    = "tcp"
    cidr_blocks = [local.vpc_cidr_block]
  }

  tags = local.gpu_batch_tags
}

# ---------------------------------------------------------------------------
# CloudWatch Log Group (dedicated GPU worker stream).
# ---------------------------------------------------------------------------

#checkov:skip=CKV_AWS_158: Log-group KMS integration is optional via gpu_batch_log_group_kms_key_arn and supplied by the deployment environment.
#checkov:skip=CKV_AWS_338: Retention period is caller-configurable.
resource "aws_cloudwatch_log_group" "gpu_batch" {
  count = local.gpu_batch_enabled ? 1 : 0
  #checkov:skip=CKV_AWS_158: Log-group KMS integration is optional via gpu_batch_log_group_kms_key_arn and supplied by the deployment environment.
  #checkov:skip=CKV_AWS_338: Retention period is caller-configurable.
  name              = "/aws/batch/${local.gpu_batch_name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.gpu_batch_log_group_kms_key_arn != "" ? var.gpu_batch_log_group_kms_key_arn : null
  tags              = local.gpu_batch_tags
}
