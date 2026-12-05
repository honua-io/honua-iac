---
type: guide
title: "Deploy Honua as a platform operator"
description: "The end-to-end path for an operator standing up Honua on their own cloud account, from module selection through to a running deployment."
resource: "https://github.com/honua-io/honua-iac/tree/trunk/infrastructure/terraform/examples"
tags: [deployment, operator, terraform]
---
# Operator Deployment Guide

This guide is for platform operators deploying Honua into their own cloud subscriptions/accounts.

## Prerequisites

- Terraform `>= 1.5, < 2.0` (the AWS release lane's S3 native state lock needs 1.10 or later, see [Plan and state lineage](operator-state.md))
- Cloud credentials configured locally
- Container image accessible from target runtime
- Strong admin and database passwords

## Choose a deployment target

Qualified 2026.1 targets:

- AWS containers: `infrastructure/terraform/examples/aws`
- AWS serverless: `infrastructure/terraform/examples/aws-serverless`

Preview, not a qualified 2026.1 target (same licensing default, no qualification claim):

- Azure containers: `infrastructure/terraform/examples/azure`
- Azure serverless: `infrastructure/terraform/examples/azure-functions`

Studio, mixed ECS+Batch, EKS, multi-tenancy, and Helm are outside the qualified scope.

## Standard workflow

1. Create stack config:

```bash
cp infrastructure/terraform/examples/<stack>/terraform.tfvars.example \
   infrastructure/terraform/examples/<stack>/terraform.tfvars
```

2. Edit `terraform.tfvars`:

- Set `honua_admin_password`
- Set DB password (`db_password` or `db_admin_password`)
- Set container image (`honua_image` or `honua_image_uri`)
- Optionally wire existing DB/VPC if reusing infra (Redis is retired for 2026.1-rc.2 deployments)

For a disposable, single-node development cell, keep secrets in
`terraform.tfvars` and add the committed non-secret preset to both plan and
apply:

```bash
terraform -chdir=infrastructure/terraform/examples/<stack> init
terraform -chdir=infrastructure/terraform/examples/<stack> plan \
  -var-file=presets/small.tfvars.example
terraform -chdir=infrastructure/terraform/examples/<stack> apply \
  -var-file=presets/small.tfvars.example
```

See [deployment-presets.md](deployment-presets.md) for the exact target-to-root
mapping, secret handling, and the distinction between infrastructure size and
the server capability deployment profile.

3. Deploy without a preset when you have supplied an environment-specific size:

```bash
terraform -chdir=infrastructure/terraform/examples/<stack> init
terraform -chdir=infrastructure/terraform/examples/<stack> plan
terraform -chdir=infrastructure/terraform/examples/<stack> apply
```

4. Verify:

- Read outputs (`honua_url`, DB endpoint/FQDN)
- Run `HonuaClient(<honua_url>).readiness()` from the supported Python SDK.

5. Destroy when needed:

```bash
terraform -chdir=infrastructure/terraform/examples/<stack> destroy
```

The AWS ECS root enables ALB and production RDS deletion protection by
default. Before destroying that root, make a separate approved apply with
both protections disabled, then generate a fresh destroy plan:

```bash
terraform -chdir=infrastructure/terraform/examples/aws apply \
  -var='alb_deletion_protection=false' \
  -var='rds_deletion_protection=false'
terraform -chdir=infrastructure/terraform/examples/aws destroy
```

Changing protection spends any previously generated plan; do not reuse it.

## Governed AWS deployment (remote state + short-lived identity)

The workflow above is the disposable-development path: local state, whatever
credentials your shell happens to hold, and a plan that is regenerated at apply
time. That is fine for an account you own and will delete. It is **not** the path
for anything shared, long-lived, or release-bound.

Use the immutable honua-iac `v0.6.1` release for the coordinated
honua-devops `v2026.1.2` path. It provides operator-contract v2 and exact
deploy-identity actions; the DevOps loader refuses wildcard actions.

For those, three things change:

1. **Remote state, created separately.** Apply `bootstrap/aws-tfstate` on its own,
   then copy the stack's `backend.tf.example` to `backend.tf`. Backend creation is
   never a side effect of `terraform init`.
2. **A short-lived deployment identity.** Apply `bootstrap/aws-terraform-oidc`
   (backend access) and `bootstrap/aws-exec-identity` (infrastructure deployment).
   No IAM user, no access key. The shell that runs the exact-plan wrappers must
   already be the deployment role, and `backend.tf` must assume a different
   backend-access role. Supply the state bucket and backend role outputs and the
   approved topology to the identity bootstrap; export its `deploy_identity_contract`
   for the trusted operator launcher and configure the workload permissions
   boundary as described in the [bootstrap guide](../infrastructure/terraform/bootstrap/aws-exec-identity/README.md).
   The role's policy is exactly the approved `topology`;
   the agent that assumes it cannot widen that policy and does not need
   IAM-admin. `bootstrap/aws-ecs`, `bootstrap/aws-serverless`, and
   `bootstrap/aws-eks` create long-lived IAM users and are local-only and
   unsupported for release.
3. **One exact saved plan.** Produce the plan and its approval digest once, then
   apply exactly those bytes:

```bash
scripts/terraform-exact-plan.sh \
  --root infrastructure/terraform/examples/aws \
  --action apply --plan-out out/honua.tfplan \
  --actor "operator:you@example.com"

scripts/terraform-exact-apply.sh \
  --plan out/honua.tfplan --receipt-out out/receipt.json
```

The apply wrapper refuses before touching anything if the account, role, backend,
workspace, provider lock, IaC revision, inputs, or state lineage moved since the
plan, if the plan expired, or if it was already applied. Full field and refusal
reference: [`docs/devops/terraform-exact-plan-contract.md`](devops/terraform-exact-plan-contract.md)
and [`docs/operator-state.md`](operator-state.md).

## Recommended operator defaults

- Pin the published server image by digest (`name@sha256:<64 hex>`). No `v*` honua-server tag exists; `v1.2.x-aot` and other version tags 404. Do not use `latest`.
- The `examples/aws` root defaults to `enable_postgis = false` because the
  database is private by default. Set it to `true` only when the Terraform
  runner can reach PostgreSQL. The ECS module bootstraps PostGIS with local
  `psql`, so a private
  RDS endpoint cannot be bootstrapped from a normal laptop or external CI
  runner. Use an in-VPC bootstrap first, or temporarily set
  `db_publicly_accessible=true` with narrowly scoped
  `db_additional_ingress_cidrs` for the bootstrap apply.
- Keep DB private by default (`db_publicly_accessible = false`)
- Use managed secrets and a remote state backend (mandatory for anything shared
  or long-lived; see [`operator-state.md`](operator-state.md))
- Add mandatory tags (owner, env, cost center)
- Leave the licensing inputs alone. The 2026.1 AWS roots, and the Azure
  preview roots, default to `licensing_mode = "Disabled"`, which declares
  `Licensing__Mode=Disabled` on the deployed server: no license envelope, no
  capacity metering, every capability active. The server's own default is
  Enabled and would boot the Community edition if the variable were omitted.
  Confirm it on the live service with `GET /api/v1/admin/license` — it must
  report `mode=disabled` and `edition=Unlicensed-2026.1`. An `edition=Community`
  there means the mode did not reach the server and paid capabilities are
  gated. Licensing returns in 2026.2; see the `aws-ecs` and `aws-serverless`
  module READMEs for the licensed path. Azure preview stacks declare the same
  mode and are still not a qualified target.

## Horizontal scaling contract

The ECS and Container Apps stacks default to one server task/replica and
`Deployment__Mode=SingleInstance`. Their Terraform modules fail the plan before
deployment if the configured scaling ceiling can exceed one without all of the
MultiNode prerequisites:

- `deployment_mode = "MultiNode"`;
- shared cloud file storage: `AwsS3` with an existing bucket for ECS, or
  `AzureBlob` with an existing storage connection string and container for ACA.
  The ECS module requires two retained KMS keys. Supply immutable ARNs for
  the operation key ring and saved connection secrets.

Jobs, leases and sessions are rows in PostgreSQL. The ECS module does not
provision a cache. The Azure Container Apps module may still take a Redis
connection; that input is not part of `aws-ecs`.

The modules wire these values into Honua's runtime configuration. The AWS module
also grants its ECS task role least-privilege access to the named bucket. The
Azure module keeps the supplied storage connection string in Key Vault. Neither
module creates the shared file-storage bucket/container, so provision it before
enabling horizontal scaling.

Treat these settings as one topology change. Do not place
`Deployment__Mode` or the module-managed `FileStorage__*` keys in
`additional_env`; use the typed inputs so Terraform can validate the topology.

## Consuming modules at a pinned version

Operators who template their own root module (instead of using the in-repo
`examples/*` stacks) can pin a Honua module to a released version via Git source:

```hcl
module "honua" {
  source = "git::https://github.com/honua-io/honua-iac.git//infrastructure/terraform/modules/aws-ecs?ref=<reviewed-managed-key-release>"
  managed_key_custody = {
    key_ring_key_arn   = var.key_ring_key_arn
    connection_key_arn = var.connection_key_arn
  }
  # ...module inputs...
}
```

Swap `aws-ecs` for any Tier 1 / Tier 2 module and pin the newest release tag
listed in `CHANGELOG.md`.
Run `terraform init` (or `terraform init -upgrade` to move to a newer tag). A
ready-to-copy example lives at
`infrastructure/terraform/examples/registry-pin/`.

Modules are not published to the public Terraform Registry: the Honua repos are
licensed under the Fair Core License 1.0, ALv2 Future License (FCL-1.0-ALv2), which the public registry does
not permit. FCL-1.0-ALv2 still applies to consumers who pull modules via Git source. See
[`module-versioning.md`](module-versioning.md) and
[`module-publishing-decision.md`](module-publishing-decision.md) for the full
distribution policy.

## Existing infrastructure reuse

All main stacks support reusing existing data/network resources via `existing_*` variables.
Use this when your platform team provides shared VPCs or databases (Redis is retired for 2026.1-rc.2 deployments).

## Related docs

- `infrastructure/terraform/README.md` (module and maintainer details)
- `docs/devops/terraform-validation.md` (validation and CI runbook)

### AWS deployment safety

For native ECS rollout observation and recovery, use the opt-in
[deployment safety profile](devops/aws-deployment-safety.md). The default
single-instance stack has a service interruption during replacement; its ECS
startup circuit breaker is not a post-activation protected-change certificate.
