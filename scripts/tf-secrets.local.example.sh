#!/usr/bin/env bash

# Local credentials helper for Terraform integration scripts.
# Usage:
#   cp scripts/tf-secrets.local.example.sh scripts/tf-secrets.local.sh
#   chmod 600 scripts/tf-secrets.local.sh
#   # edit scripts/tf-secrets.local.sh with real values
#   source scripts/tf-secrets.local.sh
#   # or persist into pass:
#   #   scripts/tf-pass-secrets.sh import --env-file scripts/tf-secrets.local.sh --force
#   #   source <(scripts/tf-pass-secrets.sh export)
#
# The local file (scripts/tf-secrets.local.sh) is git-ignored.

# Shared secrets
# Use at least 32 characters for the Honua admin password.
export HONUA_ADMIN_PASSWORD="<admin-password-at-least-32-chars>"
# Postgres admin password for live validation.
# Safe default: 32+ chars with mixed case, numbers, and a special from:
#   #%*()-_=+[]{}:?.
export HONUA_DB_PASSWORD="<postgres-admin-password>"

# Azure credentials (required for Azure/AKS live integration)
export ARM_CLIENT_ID="<service-principal-client-id>"
export ARM_CLIENT_SECRET="<service-principal-client-secret>"
export ARM_TENANT_ID="<tenant-id>"
export ARM_SUBSCRIPTION_ID="<subscription-id>"

# AWS credentials (required for AWS/EKS live integration)
export AWS_ACCESS_KEY_ID="<access-key-id>"
export AWS_SECRET_ACCESS_KEY="<secret-access-key>"
export AWS_SESSION_TOKEN="<session-token-if-applicable>"

# Image refs are configuration, not secrets.
# For local runs, prefer CLI flags such as:
#   --aca-image
#   --functions-image
#   --ecs-image
#   --serverless-image
# For GitHub Actions, prefer repository variables such as:
#   HONUA_ACA_IMAGE
#   HONUA_FUNCTIONS_IMAGE
#   HONUA_AWS_ECS_IMAGE
#   HONUA_AWS_SERVERLESS_IMAGE

# Required by AWS application stacks. Supply the immutable ARNs of retained keys.
export HONUA_AWS_KEY_RING_KMS_KEY_ARN="<key-ring-kms-key-arn>"
export HONUA_AWS_CONNECTION_KMS_KEY_ARN="<connection-kms-key-arn>"

# Optional existing AWS data stack reuse
# export HONUA_AWS_EXISTING_DB_ENDPOINT="<rds-endpoint>"
# export HONUA_AWS_EXISTING_DB_CONNECTION_STRING="Host=...;Port=5432;Database=honua;Username=honua;Password=...;SSL Mode=Require;Trust Server Certificate=false"
# export HONUA_AWS_EXISTING_VPC_ID="<vpc-id>"
# export HONUA_AWS_EXISTING_VPC_CIDR="<vpc-cidr>"
# export HONUA_AWS_EXISTING_PUBLIC_SUBNET_IDS='["subnet-...","subnet-..."]'
# export HONUA_AWS_EXISTING_PRIVATE_SUBNET_IDS='["subnet-...","subnet-..."]'

# Optional seeded Honua Cloud demo smoke credentials. These are consumed by
# .github/workflows/cloud-demo-smoke.yml and can be synced with:
#   scripts/tf-pass-secrets.sh sync-gh --scope cloud-demo --repo honua-io/honua-terraform
#
# Shared read credentials for non-browser smoke checks.
# export HONUA_CLOUD_DEMO_API_KEY="<read-api-key>"
# export HONUA_CLOUD_DEMO_BEARER_TOKEN="<read-bearer-token>"
#
# Guarded writable smoke credentials. Keep reset/write values server-side only;
# do not create VITE_* reset or write-token variables.
# export HONUA_CLOUD_DEMO_WRITE_TOKEN="<write-token>"
# export HONUA_CLOUD_DEMO_RESET_TOKEN="<reset-token>"
# export HONUA_CLOUD_DEMO_RESET_URL="<reset-url>"
#
# Optional browser sample read credentials. When omitted, the workflow falls
# back to HONUA_CLOUD_DEMO_API_KEY / HONUA_CLOUD_DEMO_BEARER_TOKEN.
# export VITE_HONUA_QUICKSTART_API_KEY="<quickstart-read-api-key>"
# export VITE_HONUA_QUICKSTART_BEARER_TOKEN="<quickstart-read-bearer-token>"
# export VITE_HONUA_SERVICE_EXPLORER_API_KEY="<service-explorer-read-api-key>"
# export VITE_HONUA_SERVICE_EXPLORER_BEARER_TOKEN="<service-explorer-read-bearer-token>"
# export VITE_HONUA_25D_API_KEY="<storytelling-read-api-key>"
# export HONUA_DEMO_API_KEY="<kepler-read-api-key>"
# export HONUA_DEMO_BEARER_TOKEN="<kepler-read-bearer-token>"
# export VITE_HONUA_EDIT_WORKFLOW_API_KEY="<edit-workflow-read-api-key>"
# export VITE_HONUA_EDIT_WORKFLOW_BEARER_TOKEN="<edit-workflow-read-bearer-token>"
