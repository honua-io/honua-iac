# examples/aws-cert — real-AWS certification tier

A Honua-owned stack that **certifies the serverless + GP-over-Batch path against
real AWS** (no LocalStack). It mirrors the `stacks/aws` root in the private
[honua-io/honua-demo](https://github.com/honua-io/honua-demo) repo (formerly
`examples/aws-demo` here — see honua-iac#126) but is purpose-built for
certification: the durable GP Batch substrate is **on**, federation is
**GitHub OIDC**, and a budget guardrail caps spend.

Tracks honua-iac#2164 (cert), honua-server umbrella #2166, GitOps→GP #2165.

## Architecture

- **Serverless everywhere, no standing compute.** The Honua server runs on
  Lambda + API Gateway; GP runs on **AWS Batch Fargate-Spot scale-to-zero**
  (`enable_gp_batch = true`) — nothing stays warm between jobs.
- **Durable tiered substrate.** `modules/aws-serverless` mints a fixed **pool of
  job-definition size tiers** (`gp-s`/`gp-m`/`gp-l`/`gp-xl`) that differ only by
  ephemeral storage (the one knob SubmitJob cannot override). vCPU / memory /
  timeout / retry are applied by the server's `AwsBatchComputeBackend` as
  **SubmitJob overrides** at run time — there is **no per-job terraform apply**.
  The server selects a tier and submits against its job-definition ARN.
- **No long-lived keys.** The dispatched cert workflow assumes an IAM role via
  **GitHub OIDC** (`components/aws-github-oidc`), and by permission to the
  `honua-cert-*` surface. This stack pins the role's `sub` to the **tightest
  practical scope** — the `cert` GitHub Environment
  (`repo:honua-io/honua-server:environment:cert`), set as the default
  `github_oidc_subjects` — so the dispatched cert workflow **must run in a
  GitHub Environment named `cert`** or AWS will deny the assume-role.
- **Cost guardrail.** An `aws_budgets_budget` with SNS email notifications caps
  monthly spend.

`name_prefix = "honua-cert"` + `environment = "cert"` ⇒ `honua-cert-cert-*`
ARNs, the surface the OIDC role is scoped to.

## What it creates

| Resource | Purpose |
|---|---|
| `module.honua` (aws-serverless) | Lambda + API Gateway + RDS + GP Batch substrate (Fargate-Spot, tiered job-def pool) |
| `aws_s3_bucket.cert_artifacts` | Private cert artifact bucket (GP I/O + evidence), versioned, lifecycled |
| `module.github_oidc` | GitHub OIDC provider + least-privilege cert role |
| `aws_budgets_budget.cert` + `aws_sns_topic.budget` | Monthly cost ceiling + alerts |
| worker-gdal ECR repo (via the module) | Dedicated GP worker image lifecycle |
| Custom-code Batch substrate (via the module, opt-in) | SEPARATE hardened Fargate-Spot queue + size-tier pool for **untrusted user code** |
| worker-customcode-python ECR repo (via the module, opt-in) | Dedicated python custom-code worker image lifecycle |
| worker-customcode-dotnet ECR repo (via the module, opt-in) | Dedicated .NET custom-code worker image lifecycle (honua-server #2196) |
| ECS/ALB weighted-cutover cell (`ecs-alb-cert.tf`, opt-in) | Internal ALB + weighted stable/canary target groups + one smallest-Fargate service attached to both — certifies the production `AwsEcsAlbDeployBackend` against real ELBv2/ECS APIs |

## Usage

```bash
cp infrastructure/terraform/examples/aws-cert/terraform.tfvars.example \
   infrastructure/terraform/examples/aws-cert/terraform.tfvars
# fill in honua_image, honua_admin_password, managed_key_custody,
# budget_alert_emails, OIDC scoping
terraform -chdir=infrastructure/terraform/examples/aws-cert init
terraform -chdir=infrastructure/terraform/examples/aws-cert plan
# apply creates billable infra — run only intentionally for a cert session.
```

Wire the role into the cert workflow. Because this stack pins the role's `sub`
to the `cert` GitHub Environment, the job **must declare `environment: cert`** —
the token `sub` only carries `environment:cert` when the job runs in that
Environment:

```yaml
permissions:
  id-token: write
  contents: read
jobs:
  certify:
    environment: cert   # REQUIRED — the OIDC role trusts only sub=...:environment:cert
    steps:
      - uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: ${{ vars.HONUA_CERT_ROLE_ARN }}   # github_oidc_role_arn output
          aws-region: us-east-1
```

## Cross-repo variable mapping (terraform output → honua-server)

After `terraform apply`, wire the stack's outputs into the honua-server repo so
the dispatched cert workflow (honua-io/honua-server#2164) can reach this stack.
Each row is: **terraform output** → **honua-server Actions variable** (set under
the `cert` GitHub Environment) → **test env var** the workflow exports.

| terraform output | honua-server Actions variable | test env var |
|---|---|---|
| `github_oidc_role_arn` | `REALAWS_CERT_ROLE_ARN` | *(workflow `role-to-assume`)* |
| `gp_job_queue_arn` | `REALAWS_CERT_JOB_QUEUE_ARN` | `HONUA_REALAWS_CERT_JOB_QUEUE_ARN` |
| `gp_job_definition_arns.s` | `REALAWS_CERT_JOBDEF_ARN_S` | `HONUA_REALAWS_CERT_JOBDEF_ARN_S` |
| `gp_job_role_arn` | `REALAWS_CERT_JOB_ROLE_ARN` | `HONUA_REALAWS_CERT_JOB_ROLE_ARN` |
| `gp_execution_role_arn` | `REALAWS_CERT_EXECUTION_ROLE_ARN` | `HONUA_REALAWS_CERT_EXECUTION_ROLE_ARN` |
| `cert_artifact_bucket` | `REALAWS_CERT_ARTIFACT_BUCKET` | `HONUA_REALAWS_CERT_ARTIFACT_BUCKET` |

ECS/ALB weighted-cutover cell (only populated when `enable_ecs_alb_cert = true`;
the outputs are `null` otherwise):

| terraform output | honua-server Actions variable | test env var |
|---|---|---|
| `cert_ecs_cluster_name` | `REALAWS_CERT_ECS_CLUSTER` | `HONUA_REALAWS_CERT_ECS_CLUSTER` |
| `cert_ecs_service_name` | `REALAWS_CERT_ECS_SERVICE` | `HONUA_REALAWS_CERT_ECS_SERVICE` |
| `cert_alb_listener_arn` | `REALAWS_CERT_ALB_LISTENER_ARN` | `HONUA_REALAWS_CERT_ALB_LISTENER_ARN` |
| `cert_canary_target_group_arn` | `REALAWS_CERT_CANARY_TARGET_GROUP_ARN` | `HONUA_REALAWS_CERT_CANARY_TARGET_GROUP_ARN` |
| `cert_stable_target_group_arn` | `REALAWS_CERT_STABLE_TARGET_GROUP_ARN` | `HONUA_REALAWS_CERT_STABLE_TARGET_GROUP_ARN` |

The stack's default `region` is **`us-east-1`** (`variable "region"`); the
honua-server cert workflow aligns its `aws-region` to this value. Read the ARN
strings from `terraform output -raw <name>` (`gp_job_definition_arns` is a map —
`terraform output -json gp_job_definition_arns | jq -r .s` for the `s` tier).

### Per-run resource tagging

The cert stack's **standing** resources (the queue, the pooled job definitions,
the bucket, the role) carry `Purpose = real-aws-certification` (see
`local.tags`). The honua-server cert tests tag the **ephemeral** resources
**they** create per run — the registered job definitions and the S3 artifacts —
with `honua-cert-run=<id>` so a single run's resources can be identified,
verified, and torn down without disturbing the standing stack. The OIDC role
grants exactly the tag-write actions this needs on the honua-cert-* surface:
`batch:RegisterJobDefinition`/`DeregisterJobDefinition`/`TagResource`/`UntagResource`
on the job-definition prefix and `s3:PutObjectTagging`/`GetObjectTagging` on the
artifact bucket — no broader tagging or resource creation is permitted.

## Maintainer bootstrap checklist

One-time, per certification account:

1. **Dedicated account + region.** Use an isolated AWS account (blast-radius
   containment + clean budget attribution); keep `region = us-east-1` unless the
   honua-server workflow is realigned to match.
2. **Apply the state backend, then activate it.** Apply
   `bootstrap/aws-tfstate` on its own — with a `state_key_scopes` entry of
   `{ stack_name = "aws-cert", environment = "cert" }` — as a separate,
   explicitly decided operation. Then `cp backend.tf.example backend.tf` and
   replace every placeholder with that root's outputs, so state is remote,
   encrypted, versioned and locked before the first apply. Backend creation is
   never a side effect of `terraform init`, and `backend.tf` is gitignored
   because the filled-in copy names your account's bucket and role. Local state
   cannot certify anything: the governed wrappers refuse it with
   `REFUSED[local-state-refused]`. See [`docs/operator-state.md`](../../../../docs/operator-state.md).
3. **Fill `terraform.tfvars`** from the example — `honua_image`,
   `honua_admin_password`, `managed_key_custody`,
   `db_password`, `budget_alert_emails`, and OIDC
   scoping (`github_oidc_subjects` defaults to the `cert` Environment sub).
4. **`terraform apply`** (creates billable infra — run intentionally).
5. **Create the GitHub Environment `cert`** in honua-io/honua-server (the OIDC
   role trusts only `sub=…:environment:cert`).
6. **Set the repo/Environment variables** from the mapping table above (via
   `gh variable set <NAME> --env cert --repo honua-io/honua-server`).
7. **Confirm the SNS budget subscription** — each `budget_alert_emails`
   recipient must click the AWS-sent confirmation before alerts deliver.

## Runtime contract (devops agent / server)

The cert apply is **once per environment**, not per job. The devops agent and the
server consume the substrate's exported ARNs as opaque runtime config and submit
jobs against them with per-job overrides — no terraform re-apply per job:

- `gp_job_queue_arn` — the Fargate-Spot job queue.
- `gp_job_definition_arns` — map `{ s, m, l, xl }` of the size-tier ARNs; the
  server picks the tier whose ephemeral storage fits the job, then applies
  vCPU / memory / timeout / retry as `SubmitJob` overrides.
- `gp_compute_environment_arn`, `gp_job_role_arn`, `gp_execution_role_arn`,
  `gp_worker_gdal_repository_url`.

## Operator contract (`honua.operator-contract/v2`)

`operator-contract.tf` renders the three structured outputs the honua-devops
agent consumes — `deployment_contract`, `validation_contract`,
`operations_contract` — plus the `operator_contract` envelope, its digest, and
its qualification status. Without them the agent can plan this root through the
exact-plan substrate but refuses to consume it
(`ProjectsOperatorContract = false`).

The projection describes **this** stack, not the ECS one. Four differences are
deliberate and are commented at their point of use:

- `stack.runtime` is `lambda`; the workload is a Lambda alias, so
  `workload.cluster_id` and the validation `cluster_arn` / `service_arn`
  selectors are `null` rather than invented.
- `rollout.current_revision` / `desired_revision` **are** projected. The ECS root
  nulls them because a task-set revision is observed after apply; a Lambda
  alias's function version is Terraform-owned state.
- `rollout.canary` is disabled. The ECS/ALB weighted-cutover cell is a
  certification fixture for the server's `AwsEcsAlbDeployBackend`, not a canary
  of this workload, so it is reported under the contract's `extensions` block
  alongside the GP / custom-code substrate ARNs and the artifact bucket.
- `dependencies.object_storage` is disabled: `modules/aws-serverless` exposes no
  Honua file-storage provider, and the cert artifact bucket is job scratch plus
  evidence storage, not the application's object-storage backend.

Two v1 fields have no honest serverless analogue and are recorded as
"none declared" rather than guessed: `workload.cluster_name` (required
non-empty; the stack's resource-group name stands in) and the
`desired_count` / `max_capacity` integers (a demand-driven alias with no
reserved concurrency declares no standing instance count).

Pass `operator_contract_identity` to qualify the contract. Omit it and the
contract is emitted with `status = "unqualified"`, which certified consumers
must reject. The scalar outputs above are **not** superseded by the contract —
they are the substrate runtime contract the honua-server cert fixture reads —
so unlike `examples/aws` they carry no deprecation marker.

```bash
terraform -chdir=infrastructure/terraform/examples/aws-cert output -json \
  | ./scripts/validate-operator-contract.sh --require-qualified -
```

## Custom-code (UNTRUSTED user code) substrate — locked down

`enable_customcode_batch` (off by default) provisions a **SEPARATE, deliberately
hardened** Batch substrate for running **untrusted user code** (the custom-code
**python** and **dotnet** runtimes — honua-server #2196). It parallels the GP
substrate's tiered Fargate-Spot scale-to-zero shape but is locked down. The
**runtime selector** (`customcode.runtime = python | dotnet`) the server sends
picks **only the image**: each runtime gets its own size-tier job-def family
(`customcode-python-{s,m,l,xl}`, `customcode-dotnet-{s,m,l,xl}`, tiers differing
only by ephemeral storage) sharing the **identical** task role, security group,
and queue — the security posture is **runtime-independent**. The deltas from the
GP/GDAL family are the whole point:

- **Empty secrets.** The job definition injects **NO** Secrets Manager env refs —
  no DB connection string, no admin password, no master key. User code never sees
  platform secrets. It receives only the scoped runtime env the server injects at
  `SubmitJob` time (`HONUA_JOB_TOKEN`, `HONUA_API_ENDPOINT`,
  `customcode.output_prefix`, …).
- **Minimal task role.** A **distinct** task (job) role from the GP job role:
  **no** Secrets Manager, **no** RDS reach (no SG ingress to RDS, no 5432
  egress), **no** broad S3 — **only** `s3:GetObject`/`PutObject` scoped to the
  per-job artifact prefix (`customcode/*` under the artifact bucket). The job's
  callback to Honua is via the **scoped `HONUA_JOB_TOKEN`** (server-injected env),
  **not** AWS IAM — so the task role carries no platform-trust permissions.
- **Constrained egress.** The task security group is an **allowlist** (HTTPS +
  DNS to the operator-supplied CIDRs: PyPI/GitHub for pip+clone, the Honua API
  endpoint, the artifact S3), defaulting to the VPC CIDR only — **not** an open
  `0.0.0.0/0`. Full **two-phase egress isolation** (resolve deps with egress on,
  then run user code with egress off) is a **Beta hardening (Phase 3)**. For MVP
  the **scoped token is the primary T1/T2 trust boundary**; the egress allowlist
  is defense-in-depth.

Outputs (the cross-repo contract the server consumes, opaque ARNs):
`customcode_job_queue_arn`, `customcode_job_definition_arns` (keyed
**`{runtime}.{tier}`** — `python.s`…`python.xl`, `dotnet.s`…`dotnet.xl`),
`customcode_task_role_arn`, `customcode_python_repository_url`,
`customcode_dotnet_repository_url`. The server resolves `customcode.runtime` + the
selected size tier to a single job-def ARN from the keyed map and submits against
it, mirroring the GP `batch.job_queue_arn` / `batch.job_definition_arn` shape the
`AwsBatchComputeBackend` already reads.

## ECS/ALB weighted-cutover certification cell (`enable_ecs_alb_cert`, opt-in)

Off by default. When `enable_ecs_alb_cert = true`, the stack provisions the
**minimal standing substrate** the server's production `AwsEcsAlbDeployBackend`
certifies against **real AWS ELBv2 + ECS APIs** (honua-server#2164). The backend
rewrites the ALB listener's weighted forward action between a **stable** and a
**canary** target group, calls `ecs UpdateService`, observes deployment
convergence, then rolls back by restoring the weights.

**What it creates (all `count`-gated on the toggle):**

- One **ECS cluster** (Fargate only — no standing EC2 capacity).
- One **ECS service** (`desired_count = 1`) running the **smallest Fargate task**
  (0.25 vCPU / 512 MB).
- Two **target groups** — `stable` (starts weight 100) and `canary` (starts
  weight 0).
- One **internal ALB** with a single **HTTP :80 listener** whose default rule is
  a **weighted forward** (stable 100 / canary 0).
- A CloudWatch log group, task-execution role, and two security groups (internal
  ALB ↔ task on :80; task egress 443 for image pull + DNS).

**Design — single service, dual target group.** One ECS service registers with
**both** target groups (two `load_balancer` blocks), so both always carry the
**same healthy tasks**. The weight-shift the backend performs is therefore a
**pure ALB-level cutover** — it certifies the **weight mechanics + service
convergence + rollback** without needing two service revisions. The
two-revision (blue/green with a distinct canary task set) variant is
**honua-server#2165** territory, not this cell.

**Internal ALB (`internal = true`).** The cert tests drive the AWS
**control-plane** APIs (ELBv2 `ModifyRule`/`ModifyListener`/`DescribeRules`, ECS
`UpdateService`/`DescribeServices`), **not** the HTTP data path, so the ALB
needs **no public exposure** — an internal scheme keeps the cell off the public
internet.

**Image — `public.ecr.aws/nginx/nginx@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa`.** A tiny, long-term-stable,
unauthenticated public image that serves HTTP 200 on `/` at port 80, so the
target-group health checks pass and the tasks converge to healthy with no Honua
build. It is pulled over the base cert stack's **existing NAT egress** from the
module's private subnets (`assign_public_ip = false`).

**VPC.** Reuses `module.honua`'s VPC and **private subnets** (the module's
`vpc_id` / `private_subnet_ids` / `vpc_cidr_block` outputs). No new VPC, NAT
gateway, or subnets are minted for the cell.

**Serving mode (`ecs_alb_serve_honua`, `ecs_alb_internet_facing`, both default
off).** The placeholder above certifies the control plane only; no HTTP request
reaches Honua (honua-server#4414 defect 3). With `ecs_alb_serve_honua = true`,
`ecs_alb_image` must be a digest-pinned Honua server image. The task then runs
at 1 vCPU / 2 GB, listens on 8080, health-checks `/healthz/live`, and receives
the same database and admin secret references as the standing Lambda. The ECS
execution role reads those exact secrets. Its separate task role can use each
retained KMS key only with the corresponding Honua encryption context. The
service uses the Lambda security group for PostgreSQL access. `real-aws-certification.yml` runs on
GitHub-hosted runners, which cannot reach an internal ALB. Set
`ecs_alb_internet_facing = true` (with `ecs_alb_ingress_cidrs`) to move the ALB
to the public subnets. That **replaces the ALB, listener and listener rule**.
After the apply, update `REALAWS_CERT_ALB_LISTENER_ARN` from
`cert_alb_listener_arn`, and set `REALAWS_CERT_ALB_BASE_URL` from the output of
the same name. The serving step also needs `REALAWS_CERT_ALB_QUERY_PATH`,
`REALAWS_CERT_ALB_EXPECTED_COUNT` and, optionally, the
`REALAWS_CERT_ALB_ADMIN_API_KEY` secret.

**The cert DB schema is owned by the newest server image in the stack.** The
serving task and the standing Lambda share the cert PostGIS, and both run startup
migrations, so whichever surface starts the newer image migrates the shared schema
forward. Roll back only to images that include the schema-reader guard: schema 135
or later for additive migrations, and never across a contract-phase migration
without a restore. An image with that guard refuses a journal entry it cannot
qualify (`schema_reader_incompatible`), and the standing alias answers 502.
`honua-2026.1` is not a safe rollback target across any migration, and the only
safe way back to 2026.1 is restoring the backup taken before the upgrade: that
image predates the guard and serves a newer schema with no refusal. Rolling an
older image back does not undo the schema. It happened on 2026-10-21: the first
serving-mode apply put the candidate on ECS, it migrated the DB, and the standing
Lambda's older image could no longer start. Move both serving surfaces together.
Pin `honua_image` and `ecs_alb_image` to the same server revision during an
upgrade so one surface does not migrate ahead of the other. A guarded additive
rollback is allowed: either surface may then point at an older image that
includes the schema-reader guard at schema 135 or later. Never point either
surface at an image older than the schema when that image is unguarded, and
never do so across a contract-phase migration; restore the backup taken before
the upgrade instead. There is no release-named immutable
tag for the 2026.1 image yet
([honua-io/honua-release#776](https://github.com/honua-io/honua-release/issues/776)).

Changing `honua_image` also changes the module's runtime settings document. Copy
the `runtime_settings_retention_entry` output into
`retained_runtime_settings_documents` first, or the plan refuses to destroy a
document that published versions still pin. After any apply that re-registers the
GP job definitions, refresh `REALAWS_CERT_JOBDEF_ARN_*` from
`gp_job_definition_arns`.

**Cost when on (default OFF).** Itemized standing cost while `enable_ecs_alb_cert
= true` (us-east-1, on top of the base cert stack):

- **1 internal Application Load Balancer** — ~**$16.20/mo** hourly
  ($0.0225/hr × ~720 hr) **plus** LCU charges (negligible for the cert cell's
  health-check-only traffic, typically well under $1/mo).
- **1 smallest Fargate task ~24/7** — 0.25 vCPU + 0.5 GB ≈ **$9/mo**
  (0.25 × $0.04048 + 0.5 × $0.004445, ×~730 hr).
- CloudWatch logs / ECR pulls — negligible.

≈ **$25–26/mo** standing while enabled. No new NAT gateway (reuses the base
stack's). **Turn the toggle off** (or run `terraform destroy` after a cert
session) to drop it to $0.

## Notes

- **Design note — fixed-tier pool, per-job overrides.** The GP substrate is a
  fixed pool of job-definition size tiers, not a per-job resource. Per-job
  **vCPUs / memory / timeout / retry ride `SubmitJob` overrides** at run time;
  **ephemeral storage picks the tier** (`gp-s`/`m`/`l`/`xl`) — the one knob
  `SubmitJob` cannot override. There is **no per-job terraform apply**, and this
  run-tagging change does not alter that fixed-tier-vs-per-job-pool design.
- **GP GPU is out of scope for the Fargate-Spot cert cell.** GPU execution runs
  on the module's opt-in Managed EC2 Spot GPU substrate (`gp_gpu_enabled` in
  `modules/aws-serverless/gpu-batch.tf`), not Fargate Spot. Keep
  `gp_gpu_enabled = false` on the `aws-cert` cell.
- **State:** copy `backend.tf.example` to `backend.tf`
  (`honua/aws-cert/cert/terraform.tfstate`) after applying
  `bootstrap/aws-tfstate`, before the first real apply. Remote, encrypted,
  versioned and locked state is a precondition of certification, not a
  convenience.
- **Budget email subscriptions** require each subscriber to confirm via the
  AWS-sent email before alerts deliver.
- Do not commit `terraform.tfvars`. Validated in CI; CI never runs `apply`.

## Lambda GA certification substrate (release#282, ruling A)

`lambda-preview-cert.tf` adds the standing substrate for the server's
`lambda-preview-certification.yml` / `certify-lambda-preview.sh` lane. The
historical `preview` names are retained for compatibility; Lambda is a 2026.1
GA target. The inspected server revision is
`2ee4eb4eca080160cad4b2f4ba97cb0c370dc17d`.

**ECR login grant (coordinator ruling):** `aws ecr get-login-password` needs
`ecr:GetAuthorizationToken`, and [AWS exposes that action only on `Resource: "*"`](https://docs.aws.amazon.com/service-authorization/latest/reference/list_ecr.html)
— it is registry-wide and has no repository ARN form. It is granted here as its
own statement, confined to the certification region by `aws:RequestedRegion`.
The wildcard is not a widening of repository access: the token only
authenticates the Docker client, and every repository operation stays bound to
the certification repository ARN by `MirrorAndVerifyCertificationImage`. The
policy gate permits exactly this one wildcard statement and fails on any other.
No trust policy is widened and no OIDC subject changes.

The image repository has the exact script-required name
`honua-cert-cert-lambda-preview`, immutable tags, scan on push, AES256 encryption,
and a lifecycle policy retaining the newest `lambda_preview_image_retention_count`
(default **10**, positive integer) images tagged `candidate-*`. The script derives
tags from the revision and digest and reuses existing immutable images. ECR
expires older candidates asynchronously; retain enough for active certification
runs. The runner cannot edit the repository policy. Its only image deletion is
`ReplaceStaleCertificationMirrorTag`, which lets a rerun replace a stale mirror
tag in this one repository.

The lane creates `honua-certrun-lambda-<run-id>-<attempt>` with the two tags
`honua-cert-run=<run-id>-<attempt>` and
`honua-purpose=lambda-preview-certification`, invokes `GET /healthz/live`, checks
CloudWatch evidence, and deletes its function and log group. The image remains
for reuse/evidence until lifecycle expiration. These ephemeral resources are
owned by the script and are not Terraform resources. The lane clones the
standing function's VPC configuration (`--vpc-config`), because the candidate
must reach the certification PostGIS over the private subnets. The execution
role therefore carries the Lambda ENI actions, and the calling role carries
read-only VPC describes.

**Run namespace and teardown refusal.** Everything the lane creates is named
inside `honua-certrun-lambda-*` and tagged with its own run. Teardown refuses:

- to delete a function outside `honua-certrun-lambda-*` (script exit 90);
- to delete a function whose `honua-cert-run` tag is not this run's (exit 91);
- to delete a log group outside `/aws/lambda/honua-certrun-lambda-*` (exit 92).

IAM backs those refusals up. Function create, invoke, update and delete are
scoped to the namespace ARN and require the purpose and run tags. An existing
run or purpose tag cannot be rewritten. On the standing function, deletion is
allowed only on qualified version ARNs, never on the function itself. The
policy gate guards each of these statements and its resource scope, and fails
if a delete, `iam:PassRole`, `lambda:CreateFunction` or `lambda:TagResource`
grant shows up in any other statement.

### Licensing (operator ruling 2026-09-12 — 2026.1 certifies licensing-disabled)

The 2026.1 candidate ships with licensing **disabled** (honua-server #4721,
honua-iac #191), and the certification stack certifies it in that mode:
`licensing_mode = "Disabled"` (the default) declares `Licensing__Mode=Disabled`,
so the function loads and validates no license, registers no capacity meter, and
activates every `FeatureCatalog` entitlement — including
`editing.featureserver-edits`. A `terraform plan` with no license inputs shows
**no license secret** and no `secretsmanager:GetSecretValue` grant for one.

Verify on the alias with `GET /api/v1/admin/license` (or `/status`): it must
report `mode=disabled`, `edition=Unlicensed-2026.1`,
`validationState=Disabled`. An `edition=Community` here is a **failure**, not a
fallback: it means the function ignored the declared mode, took the server's
`Enabled` default, found no license source and gated editing — the exact shape
that failed certification runs 28 and 29 with an in-body 402 on the
deployed-phase `addFeatures` assertion (honua-server#4607 names the cause in
`serving-402:`; the assertion is deliberately not relaxed).

The earlier ruling A (2026-09-09) required a Pro envelope because the
licensing-disabled mode did not yet exist. Those inputs remain wired for the
2026.2 path and stay **off by default**:

| Variable | Effect | Secret? |
|---|---|---|
| `licensing_mode` | declares `Licensing__Mode`; `Disabled` (default) is the 2026.1 contract | No |
| `enable_pro_license` | forces `Licensing__Mode=Enabled`; grants the Lambda role `secretsmanager:GetSecretValue` on the license secret; injects `Licensing__LicenseContentSecretRef` and `Licensing__TrustedKeysSecretRef` when using both secret references | No |
| `pro_license_secret_arn` | an EXISTING secret in this region holding the signed envelope (ruling A: a Secrets Manager replica of the demo stack's `honua-demo-demo/license-pro`); Terraform creates no secret and no version | No, an ARN |
| `pro_license_key_id` | hyphen-free keyId matching the envelope (`honuademo2026q2`); a mismatch makes the envelope unverifiable | No |
| `pro_license_trusted_keys_secret_arn` | an existing secret in this account and Region with the ML-DSA-65 trust map. Use the default `aws/secretsmanager` KMS key. | No, an ARN |
| `pro_license_trusted_public_key` | inline ML-DSA-65 public key (`base64url:` prefix) for `pro_license_key_id`, an alternative to the trust-map ARN when the Lambda environment fits | No |
| `pro_license_content` | escape hatch for Terraform to own the envelope; never commit a value | **Yes**, local secret tfvars only |

Supplying an envelope forces `Licensing__Mode=Enabled`. Stage the envelope and
trust map in distinct secrets. The trust map is a JSON object such as
`{ "issuer-2026": "base64url:<encoded public key>" }`. Use the envelope's `keyId`
as the property name and the base64url encoding of the raw, 1,952-byte ML-DSA-65
public key as the value, with the `base64url:` prefix. Add a distinct key ID to the
map before issuing licenses with a new signer. Keep the signed envelope and
private signing material out of this repository and logs.

`terraform.tfvars.example` points the `pro_license_content` escape hatch at a
local secret tfvars file (`~/.config/honua/aws-cert.secret.tfvars`), but Terraform
only auto-loads `terraform.tfvars`, `terraform.tfvars.json`, and
`*.auto.tfvars[.json]` in the root -- that path is none of those, so plan/apply
must pass it explicitly:

```bash
scripts/terraform-exact-plan.sh \
  --root infrastructure/terraform/examples/aws-cert \
  --var-file="$HOME/.config/honua/aws-cert.secret.tfvars"
scripts/terraform-exact-apply.sh \
  --plan infrastructure/terraform/examples/aws-cert/honua.tfplan
```

or export `TF_VAR_pro_license_content` instead of using a file. For this 2026.2
path, review the governed full plan so the module and its IAM policies agree,
then apply the approved saved plan and verify with the alias
`GET /api/v1/admin/license/status` (`edition=Pro`, `validationState=Valid`)
before dispatching the next certification run.

### Static resource and IAM inventory — operator must confirm against governed state

This inventory is derived from source. It is **not an executed AWS plan**. No
AWS credentials, state, plan, or apply are used for local validation. It lists
every Terraform resource in `lambda-preview-cert.tf`, **11 in total**. On a
fresh certification account they are part of the full stack create. On an
existing stack, changes to this incremental preview substrate must stay within
this list. The standing `module.honua` environment and secret-policy
reconciliation is reviewed separately as described below. Stop on an unlisted
preview substrate address, any replacement, any destroy, or any trust difference. The policy gate fails if a resource, policy statement
or bootstrap output in the file is missing from this section.

| Terraform resource | Purpose |
|---|---|
| `aws_ecr_repository.lambda_preview` | Immutable, scanned image repository |
| `aws_ecr_lifecycle_policy.lambda_preview` | Retain newest N candidate images |
| `aws_ecr_repository_policy.lambda_preview` | Lambda service image retrieval |
| `aws_iam_policy.lambda_preview_execution_boundary` | Bound execution to lane log streams, Lambda ENIs and the stack's own secrets |
| `aws_iam_role.lambda_preview_execution` | Lambda-service-only execution identity |
| `aws_iam_role_policy_attachment.lambda_preview_basic_execution` | Attach AWSLambdaBasicExecutionRole |
| `aws_iam_role_policy_attachment.lambda_preview_vpc_access` | Attach AWSLambdaVPCAccessExecutionRole (the candidate is VPC-attached) |
| `aws_iam_role_policy.lambda_preview_execution_secrets` | Let the candidate resolve the standing environment's secret references at boot |
| `aws_iam_role_policy.lambda_preview_certification` | Add scoped permissions to existing certification OIDC role |
| `aws_lambda_function_url.cert_alias` | Function URL on the standing alias; the lane's write target |
| `aws_lambda_permission.cert_alias_function_url` | Allow Function URL invokes on that alias only |

IAM notation below contains no account identifiers: `F` =
`arn:<partition>:lambda:<region>:<account>:function:honua-certrun-lambda-*`;
`L` = `arn:<partition>:logs:<region>:<account>:log-group:/aws/lambda/honua-certrun-lambda-*`;
`E` = the certification repository ARN; `X` = the execution-role ARN; `S` = the
standing certification function ARN (`module.honua.lambda_function_arn`). `K`
contains the exact Secrets Manager ARNs for the database connection, admin
password and runtime settings document, plus the audit-chain key and the Pro
license and trusted-key documents when configured. `R` and `C` identify the
retained symmetric KMS keys for the Data Protection ring and saved connections.
`T` identifies the optional KMS ML-DSA-65 transcript signing key. Only the
preview runtime can use R, C and T. Account, region, and partition are Terraform-derived. All
statements are Allow unless marked Deny. No OIDC subject or provider changes
are introduced.

| Policy / statement | Actions | Resources | Conditions / principal |
|---|---|---|---|
| Execution trust / LambdaServiceOnly | `sts:AssumeRole` | Implicit attached role X (trust policy has no Resource field) | Only service `lambda.amazonaws.com`; no conditions |
| AWSLambdaBasicExecutionRole (AWS-managed) | `logs:CreateLogGroup`, `logs:CreateLogStream`, `logs:PutLogEvents` | `*` in AWS-managed policy | None; effective permissions intersect with the boundary below |
| Execution boundary / CertificationLogStreamsOnly | `logs:CreateLogStream`, `logs:PutLogEvents` | `L:log-stream:*` | None; runtime cannot create log groups |
| Execution boundary / CertificationVpcEni | `ec2:CreateNetworkInterface`, `ec2:DescribeNetworkInterfaces`, `ec2:DescribeSubnets`, `ec2:DeleteNetworkInterface`, `ec2:AssignPrivateIpAddresses`, `ec2:UnassignPrivateIpAddresses` | `*` (no resource-level form; the AWSLambdaVPCAccessExecutionRole shape) | None; the policy gate allowlists exactly these six actions |
| Execution boundary / CertificationStackSecretsRead | `secretsmanager:GetSecretValue` | K | Exact captured secret ARNs |
| AWSLambdaVPCAccessExecutionRole (AWS-managed) | ENI lifecycle actions | `*` in AWS-managed policy | None; effective permissions intersect with the boundary above |
| Execution inline / CertificationStackSecretsRead | `secretsmanager:GetSecretValue` | K | Same exact ARNs as the execution boundary |
| Execution boundary and inline / ProtectKeyRing | `kms:Encrypt`, `kms:Decrypt` | R | `kms:EncryptionContext:HonuaPurpose=Honua.Server.DataProtectionKeyRing.v1` |
| Execution boundary and inline / ProtectSavedConnections | `kms:Encrypt`, `kms:Decrypt` | C | `kms:EncryptionContext:HonuaPurpose=Honua.Server.SavedConnection.v1` |
| Execution boundary and inline / TranscriptGetPublicKey | `kms:GetPublicKey` | T | Present when transcript signing is configured |
| Execution boundary and inline / TranscriptSign | `kms:Sign` | T | `kms:SigningAlgorithm=ML_DSA_SHAKE_256` |
| ECR policy / LambdaCertificationImagePull | `ecr:BatchGetImage`, `ecr:GetDownloadUrlForLayer` | E | Service `lambda.amazonaws.com`; StringEquals `aws:SourceAccount=<current account>`; ArnLike `aws:SourceArn=F` |
| ECR policy / StandingCertificationImagePull | `ecr:BatchGetImage`, `ecr:GetDownloadUrlForLayer` | E | Service `lambda.amazonaws.com`; StringEquals `aws:SourceAccount=<current account>`; ArnLike `aws:SourceArn=S, S:*` (the upgrade step points the standing function at the mirror) |
| OIDC / PreserveCertificationRun (Deny) | `lambda:TagResource` | F | Null `aws:ResourceTag/honua-cert-run=false` AND StringNotEquals request run tag to existing resource run tag |
| OIDC / PreserveCertificationPurpose (Deny) | `lambda:TagResource` | F | Null `aws:ResourceTag/honua-purpose=false` AND StringNotEquals request purpose tag to existing resource purpose tag |
| OIDC / CreateTaggedCertificationFunction | `lambda:CreateFunction`, `lambda:TagResource` | F | StringEquals request `honua-purpose=lambda-preview-certification`; StringLike request `honua-cert-run=?*-?*`; ForAllValues:StringEquals `aws:TagKeys=[honua-cert-run,honua-purpose]` |
| OIDC / CaptureCertificationSecretVersions | `secretsmanager:GetSecretValue` | K | Exact maintained secret ARNs; runner pins VersionIds before deployment; no wildcard or inferred demo grant |
| OIDC / ObserveCertificationFunction | `lambda:GetFunction`, `lambda:ListTags` | F | None (collision detection, waiters, ownership inspection, absence verification) |
| OIDC / CertifyStandingAliasUpgradeRollback | `lambda:GetFunction`, `lambda:GetFunctionConfiguration`, `lambda:GetFunctionUrlConfig`, `lambda:GetAlias`, `lambda:ListAliases`, `lambda:ListVersionsByFunction`, `lambda:UpdateFunctionCode`, `lambda:UpdateFunctionConfiguration`, `lambda:PublishVersion`, `lambda:UpdateAlias`, `lambda:InvokeFunction`, `lambda:InvokeFunctionUrl` | S, `S:*` | None; no delete (the policy gate fails if `lambda:DeleteFunction` appears here) |
| OIDC / DeleteOnlyStandingFunctionVersions | `lambda:DeleteFunction` | `S:*` only (qualified version ARNs, never the function) | None; the lane deletes only the version it published |
| OIDC / CertificationVpcDescribe | `ec2:DescribeSubnets`, `ec2:DescribeSecurityGroups`, `ec2:DescribeVpcs`, `ec2:DescribeNetworkInterfaces` | `*` (read-only; no resource-level form) | None; Lambda validates the VPC config with the caller's credentials |
| OIDC / InvokeAndDeleteTaggedCertificationFunction | `lambda:InvokeFunction`, `lambda:DeleteFunction`, `lambda:UpdateFunctionConfiguration` (cold-start nonce, honua-server#4548) | F | StringEquals resource `honua-purpose=lambda-preview-certification`; StringLike resource `honua-cert-run=?*-?*` |
| OIDC / PassOnlyCertificationExecutionRole | `iam:PassRole` | X | StringEquals `iam:PassedToService=lambda.amazonaws.com` |
| OIDC / EcrAuthorizationTokenGlobal | `ecr:GetAuthorizationToken` | `*` (AWS supports no resource-level form) | StringEquals `aws:RequestedRegion=<var.region>`; token authenticates only, repository access still bound to E below |
| OIDC / ReplaceStaleCertificationMirrorTag | `ecr:DescribeImages`, `ecr:BatchDeleteImage` | E | None; a rerun replaces a stale immutable mirror tag in this repository only |
| OIDC / MirrorAndVerifyCertificationImage | `ecr:DescribeImages`, `ecr:BatchGetImage`, `ecr:GetDownloadUrlForLayer`, `ecr:GetRepositoryPolicy`, `ecr:BatchCheckLayerAvailability`, `ecr:InitiateLayerUpload`, `ecr:UploadLayerPart`, `ecr:CompleteLayerUpload`, `ecr:PutImage` | E | StringEquals resource `honua-purpose=lambda-preview-certification` |
| OIDC / CertificationLogGroupLifecycle | `logs:CreateLogGroup`, `logs:PutRetentionPolicy`, `logs:FilterLogEvents`, `logs:DeleteLogGroup` | `L:*` | None (the script creates untagged log groups) |
| Function URL permission / AllowCertificationFunctionUrlInvoke | `lambda:InvokeFunctionUrl` | The standing alias only | Principal `*` with `function_url_auth_type=NONE`; the server authenticates every request with its API key |

The [managed basic policy](https://docs.aws.amazon.com/aws-managed-policy/latest/reference/AWSLambdaBasicExecutionRole.html)
is explicitly requested by ruling A. The execution boundary caps both managed
policies to writes on the precreated lane log streams, the six Lambda ENI
actions, reads of K, and operations on the configured runtime wrapping and
transcript keys. The [repository service policy](https://docs.aws.amazon.com/lambda/latest/dg/images-create.html#images-permissions)
is installed by Terraform, so the runner does not need `ecr:SetRepositoryPolicy`.
`logs:DescribeLogGroups` is already allowed by the existing component's
`CloudWatchReadGlobal`; no global read grant is added. The pre-existing policy
statements remain unchanged and are not part of the incremental IAM table.

IAM enforces namespace plus purpose/run tags, not exact session ownership: the
workflow uses a fixed OIDC role-session name without run-specific session tags.
The script checks the exact run tag before function deletion and checks log-name
ownership before deleting the untagged log group. Existing run/purpose tags
cannot be changed through the new tagging grant. The run-tag pattern requires
nonempty components around a hyphen; numeric validation belongs to GitHub's run
identifiers. A caller with this role can still operate on other correctly tagged
functions in this dedicated lane namespace.

### Manifest-bound runner secret capture (2026.1 prerequisite)

The runner and the Lambda execution role are different principals. The trusted
producer resolves its bootstrap secret references before deployment so the
capture receipt can bind them to immutable version IDs.
`CaptureCertificationSecretVersions` grants the existing OIDC runner
`secretsmanager:GetSecretValue` only on exact captured secret ARNs.
The runtime receives the two immutable wrapping-key ARNs through
`managed_key_custody`. AWS KMS retains the key versions used for decryption.
Enable the [retained key custody root](../../bootstrap/aws-honua-key-custody/README.md)
for the cert account and region. The optional transcript key is likewise
managed by KMS. The runtime boundary permits operations for the configured key
use and the runner gains no key operations.

The optional `audit_chain_key_secret_arn` now also passes through to the maintained
module and joins the same exact read set only when supplied. Its existing
`audit_chain_key_configured` check remains intact: an omitted key warns that
hash-chain verification is unhealthy. Protected inputs for healthy certification
must provide the operator-owned key ARN, using the AWS-managed encryption key in
the cert account/region. Preserve the key for an existing audit history and follow
the module's activation guidance; selecting a new key is a separate governed
operation. The capture set starts with three documents. A configured audit key
adds one, and licensing adds each configured license or trust document. KMS
wrapping and signing keys stay in KMS throughout deployment and certification.

For **2026.1**, the protected operator flow must reconcile the standing function
from the maintained root **before rerunning certification**:

1. Check out the reviewed merged IaC revision, retain the existing governed
   backend/workspace and approved image pins, and supply the existing cert
   ring and saved-connection KMS key ARNs and the audit-chain Secrets Manager
   ARN in the protected input file. Do not create empty state,
   retrieve secret values, or copy the standing function's stale environment.
2. Set `licensing_mode = "Disabled"`, `enable_pro_license = false`, and leave
   `pro_license_secret_arn`, `pro_license_content`, and the trusted license key
   empty. The reviewed function configuration must declare
   `Licensing__Mode=Disabled` and remove inherited license-reference/trust keys.
   A demo license is not part of the 2026.1 secret capture set.
3. Produce the private saved-plan packet through the bounded standing-cert
   [plan-only entrypoint](../../../../docs/devops/standing-aws-cert-plan.md).
   Supply its protected request with the existing backend/workspace/lineage,
   separate OIDC role contracts, approved JSON tfvars and private retention owner:

   ```bash
   python3 -I infrastructure/terraform/validation/scripts/aws/standing_cert_plan.py \
     --request "$HOME/.config/honua/aws-cert/plan-request.json"
   ```

   This command never initializes/reconfigures the backend or selects/creates a
   workspace. It preserves all child output privately and reports
   `planned-unapproved`. Saved plans, JSON plans and complete metadata can contain
   secrets or private locators; publish only the generated public allowlist.
   A missing approved OIDC runtime, private retention/access contract or backend
   role setup is an explicit prerequisite, not permission to bypass the checks.
4. Independently review the exact private packet for the standing function
   environment reconciliation and exact OIDC/runtime secret grants. Stop on
   demo license access, wildcard reads, trust changes, replacements, deletions
   or unrelated resource drift. The expected captured set for this profile is the cert database, admin
   password and configured audit key.

   The later governed standing-cert actuator must verify trusted signed approval
   bound to these exact saved bytes and `plan_metadata_digest`, context/state,
   expiry and one-time operation identity. A workflow environment name or an
   echoed `--approved-digest` is not approval. The current generic DevOps catalog
   supports ECS-small; a standing-cert approval/apply consumer remains an
   integration prerequisite. This plan-only producer does not supply it. Do not
   invoke the low-level apply wrapper manually as a substitute, and do not use
   the generic manual-validation workflow to replace existing cert state.

   After a separately authorized governed apply exists and runs, retain its
   exact execution receipt and verify the resulting standing references and
   disabled licensing without dumping the environment or secret values.

5. Re-dispatch honua-server `lambda-preview-certification.yml` at `trunk` with
   the approved manifest's `source_image`, `source_digest`, `architecture`,
   `server_revision` and **nonempty `prepared_manifest`** inputs. Preserve the
   prepared operating-envelope binding. Capture the Actions run/head, measured
   ECR digest and deployment-input artifact, VersionId fingerprints, serving,
   upgrade/rollback and cleanup receipts in honua-release#282/#376. A run without
   prepared manifest binding cannot replace the required bound proof.

These are instructions for a reviewed deployment, not a record of execution.
Offline tests and this prerequisite PR do not satisfy live proof; #282 and the
remaining live criterion in honua-iac#191 stay open until the run passes.

### Operator handoff

Apply is **operator-run only**, after publishing a fingerprint-only plan summary
to the release evidence thread and reviewing the exact saved plan against the
existing governed backend. Confirm that every preview substrate address in the
plan appears in the 11-resource inventory above; review standing module changes
under the preceding secret-capture handoff, including the two wrapping keys, audit key and
licensing/environment reconciliation and their corresponding runtime grants.
There must be **no destroys**.
Stop on any unexpected change, replacement, or trust difference. Do not create
a new empty state for this existing stack. No local validation command applies
infrastructure. Do not treat this packet as a passing GA receipt; it is the
substrate the lane needs, not a certification result.

After the reviewed operator apply, set these **repository variables**:

| Terraform output | Repository variable | Workflow/script environment |
|---|---|---|
| `REALAWS_CERT_LAMBDA_PREVIEW_EXECUTION_ROLE_ARN` | `REALAWS_CERT_LAMBDA_PREVIEW_EXECUTION_ROLE_ARN` | `HONUA_LAMBDA_PREVIEW_EXECUTION_ROLE_ARN` |
| `REALAWS_CERT_LAMBDA_PREVIEW_REPOSITORY` | `REALAWS_CERT_LAMBDA_PREVIEW_REPOSITORY` | `HONUA_LAMBDA_PREVIEW_REPOSITORY` |
| `REALAWS_CERT_LAMBDA_FUNCTION` | `REALAWS_CERT_LAMBDA_FUNCTION` | `REALAWS_CERT_LAMBDA_FUNCTION` (standing function name) |
| `REALAWS_CERT_LAMBDA_ALIAS` | `REALAWS_CERT_LAMBDA_ALIAS` | `REALAWS_CERT_LAMBDA_ALIAS` (standing alias name) |
| `REALAWS_CERT_LAMBDA_WRITE_BASE_URL` | `REALAWS_CERT_LAMBDA_WRITE_BASE_URL` | `HONUA_LAMBDA_WRITE_BASE_URL` |
| `github_oidc_role_arn` (existing) | `REALAWS_CERT_ROLE_ARN` (existing) | OIDC role-to-assume |

These are every variable the workflow's "Require the certified bootstrap" step
checks that this stack owns. The remaining one, `HONUA_DEMO_BASE_URL`, belongs to
the demo deployment, not to this stack. Each `REALAWS_CERT_LAMBDA_*` output is
named for the repository variable it populates. The workflow reads
`vars.REALAWS_CERT_LAMBDA_PREVIEW_REPOSITORY` and
`vars.REALAWS_CERT_LAMBDA_PREVIEW_EXECUTION_ROLE_ARN`, then passes them to the
script as `HONUA_LAMBDA_PREVIEW_REPOSITORY` and
`HONUA_LAMBDA_PREVIEW_EXECUTION_ROLE_ARN`. It passes
`vars.REALAWS_CERT_LAMBDA_WRITE_BASE_URL` as `HONUA_LAMBDA_WRITE_BASE_URL`. Do
not create repository variables under the script names. Check that `cert` Environment variables do not override
these repository values. Keep the existing `REALAWS_CERT_REGION` aligned with
the stack — the ECR authorization-token grant is conditioned on that region.

```bash
for name in \
  REALAWS_CERT_LAMBDA_PREVIEW_EXECUTION_ROLE_ARN \
  REALAWS_CERT_LAMBDA_PREVIEW_REPOSITORY \
  REALAWS_CERT_LAMBDA_FUNCTION \
  REALAWS_CERT_LAMBDA_ALIAS \
  REALAWS_CERT_LAMBDA_WRITE_BASE_URL; do
  terraform -chdir=infrastructure/terraform/examples/aws-cert output -raw "$name" |
    gh variable set "$name" --repo honua-io/honua-server
done
```

Run without shell tracing. Outputs are piped directly to GitHub; publish only
fingerprints in evidence, never raw account identifiers, ARNs/URIs, or state.
Local checks are `terraform fmt -check -recursive infrastructure/terraform`,
`terraform init -backend=false -input=false` followed by `terraform validate`
in this root, and the existing
`infrastructure/terraform/validation/scripts/shared/test-terraform-policy-gate.sh`.
The policy-gate tests include negative mutations for this substrate's IAM guards,
covering the run namespace, the tag-preservation deny, confinement of destructive
and identity-passing actions, OIDC trust isolation, and this inventory.

### Certification serving fixture — recorded, sha-pinned seed apply

The apply host needs Bash and `python3` (or `python`) with pip to build the PostGIS bootstrap package.

The lane's serving smoke asserts **all ten named rows and the exact count** on
`test_service/0` and writes its run-owned row to the scratch layer
`test_service/10` (`scripts/cloud/lambda-certification.md`). Nothing else in
this stack seeds a Honua serving fixture: `real-aws-certification.tf` covers the
control plane and `ecs-alb-cert.tf` runs nginx. So the cert database has to
carry honua-server's client-compat snapshot,
[`tests/seed/client-compat-v1.sql`](https://github.com/honua-io/honua-server/blob/trunk/tests/seed/client-compat-v1.sql)
— the same fixture `docker/client-compat/seed/run.sh` applies — before the lane
runs. **Missing or drifted fixture data fails the run.**

The cert RDS instance lives in private subnets, so the apply host cannot reach
it. The seed therefore goes in through the same in-VPC `postgis-bootstrap`
Lambda that enables PostGIS, in its `script` mode:

| Event key | Contract |
|---|---|
| `script_url` | https URL of the SQL file, pinned to an immutable commit. Fetched over the VPC's existing NAT egress; a redirect off https is refused. 8 MB ceiling. |
| `script_sha256` | Lowercase hex sha256 of those exact bytes. **Required** with `script_url`; a mismatch aborts before any database session is opened. |
| `script` | Inline SQL alternative (mutually exclusive with `script_url`), for ad-hoc maintenance. |

The Lambda splits the file with a dollar-quote / string / comment-aware splitter
— `client-compat-v1.sql` is 52 KB with two `$$` bodies whose plpgsql contains
`;` and `END;`, so `split(";")` would corrupt it — and runs every statement
inside **one transaction**. All-or-nothing: a half-applied fixture would fail the
lane's exact-count assertions in a way that looks like a server defect. A script
that manages transactions itself (`BEGIN`/`COMMIT`/`SAVEPOINT`/…) is refused
rather than half-applied, and an unterminated literal, identifier, dollar quote
or block comment is refused rather than truncated.

Seeding is **off by default** (both variables empty). To enable it:

```bash
# 1. Pick the honua-server revision whose fixture this cert database should
#    carry, and take the digest from the file at that exact commit.
SEED_REF=<40-hex honua-server commit sha>
git -C ../honua-server show "$SEED_REF:tests/seed/client-compat-v1.sql" | sha256sum
# Without a checkout, read the same bytes through the GitHub API:
gh api "repos/honua-io/honua-server/contents/tests/seed/client-compat-v1.sql?ref=$SEED_REF" \
  --jq .content | base64 -d | sha256sum
```

```hcl
# 2. terraform.tfvars — the URL names the bytes, the digest proves them.
cert_fixture_seed_url    = "https://raw.githubusercontent.com/honua-io/honua-server/<40-hex sha>/tests/seed/client-compat-v1.sql"
cert_fixture_seed_sha256 = "<64-hex sha256 from step 1>"
```

A `raw.githubusercontent.com` URL carrying a branch or tag instead of a commit
sha is rejected at plan time: the bytes behind it change without the Terraform
input changing, which is exactly the unrecorded apply this step replaces.

**To bump the fixture to a newer server revision**, change both variables
together. Terraform re-invokes the Lambda whenever the invocation input changes,
so the new seed is applied on the next apply. Every statement in
`client-compat-v1.sql` is idempotent (`CREATE ... IF NOT EXISTS`, `ON CONFLICT
DO UPDATE`), so re-applying converges the fixture — it does not reset unrelated
standing data. Changing only the digest fails the fetch verification; changing
only the URL fails the plan-time pin check.

What the apply records, so evidence can state which server revision's fixture
this cert database carries:

| Output | Contents |
|---|---|
| `cert_fixture_seed_applied` | `url`, verified `sha256`, `bytes`, `committed`, `statement_count`, `rows_affected` — `null` when seeding is disabled |
| `cert_fixture_seed_result` | The Lambda's full per-statement result (index, bounded statement echo, row count) |
| `cert_fixture_seed_source` | The pinned `url`, `sha256` and `seeding_enabled`, reported whether or not this apply invoked the seed — the record of which fixture revision this database carries |

`client-compat-v1.sql` at honua-server `ecc83d115` is 52,187 bytes and applies as
**69 statements**; publish the digest and statement count, never raw state.

**Turning seeding off does not unseed the database.** Destroying the invocation
performs no API call, so nothing undoes SQL already committed to RDS — and a
resource that has left the configuration keeps no state to read back, so the
pinned inputs are the only place a durable record can live. Turn seeding off
with the flag, not by emptying the URL:

```hcl
# Stop re-applying the fixture; keep the record of what the database carries.
cert_fixture_seed_enabled = false
cert_fixture_seed_url     = "https://raw.githubusercontent.com/honua-io/honua-server/<40-hex sha>/tests/seed/client-compat-v1.sql"
cert_fixture_seed_sha256  = "<64-hex sha256>"
```

`cert_fixture_seed_applied` and `cert_fixture_seed_result` describe *the apply
that ran*, so they necessarily read `null` once the invocation leaves state;
`cert_fixture_seed_source` still names the pinned revision, and `plan` warns
that the stack holds a fixture it is no longer applying. Emptying
`cert_fixture_seed_url` stops seeding just the same, but takes that record with
it — every output then reads `null` while the database still carries the last
fixture applied, which means *this stack is no longer naming a fixture
revision*, not *this database has no fixture*. Capture the evidence from the
apply that seeded it, and to stop carrying a fixture at all, destroy and
recreate the stack.

No new IAM, network or egress is granted: the seed rides the bootstrap Lambda's
existing Secrets Manager HTTPS egress rule and its existing role. The invocation
depends on `aws_lambda_invocation.postgis_bootstrap`, so PostGIS exists before
the snapshot's `GEOMETRY` columns are created, and the two share the function's
single reserved concurrent execution.

The splitter and the fetch/verify path have stdlib-only unit tests that need
neither the deployment zip nor a database:

```bash
python3 infrastructure/terraform/examples/aws-cert/postgis-bootstrap/test_handler.py
# Optionally split the real fixture too:
HONUA_CERT_SEED_SQL=../honua-server/tests/seed/client-compat-v1.sql \
  python3 infrastructure/terraform/examples/aws-cert/postgis-bootstrap/test_handler.py
```

### Release-cell containment (#208)

The standing stack has non-overridable `Environment=cert`, `Lifecycle=standing`
and `Owner=release-standing` tags, including provider default tags. The disposable
cell role and reaper must deny those resources. See
[the separate bootstrap and activation checklist](../../bootstrap/aws-release-cells/README.md).
Actual-spend SNS notifications fire at absolute $100 and $200; confirm the email
subscription after applying. A pending subscription does not deliver alerts.

## Model transcript signing

The optional `transcript_signing` input passes the approved signer identity and
existing secret reference to the runtime module. It is disabled by default. See
[the signing guide](../../../../docs/devops/aws-transcript-signing.md) before
configuring protected inputs or approving a deployment.
