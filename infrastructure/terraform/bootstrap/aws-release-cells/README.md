# AWS release-cell identities (operator staging)

This bootstrap separates provisioning, ECR mirroring, and teardown into three
GitHub OIDC roles. Each trusts a different, exact protected environment. It does
not update or replace `honua-release-cicd` automatically. An operator must review
the plan, configure environment protections and migrate the callers before the
new roles become active. Never attach PowerUserAccess to these roles.

The release promise is safe AWS certification of the GA ECS/Lambda substrates:
a disposable certification run must not modify or destroy standing certification
or demo resources. This is the pre-cut containment work in honua-iac#208.

## Certification hostnames

`cert_demo_hosted_zone_id` defaults to empty. An empty value adds no Route 53,
ACM, or API Gateway custom-domain permissions. Set it only to the public zone
that should own `*.cert.demo.honua.io`. Route 53 does not evaluate resource
tags, so the Environment and Lifecycle guardrail cannot deny a record change
in that zone. The enforceable DNS boundary is the zone id itself plus the
`*.cert.demo.honua.io` name condition. Do not set the variable to a standing
or demo zone; an allow cannot add a tag check Route 53 will not enforce.
Confirm the zone is not tagged `Environment` `cert`, `standing`, or `demo`,
and is not tagged `Lifecycle` `standing` or `demo`, before choosing it. The
tag guardrail still denies ACM certificates and other taggable resources that
carry those tags. The grants let the provision and reaper roles manage
`*.cert.demo.honua.io` records in that one zone, cell-tagged ACM certificates,
and tagged API Gateway domain names. They do not grant the zone apex. Route 53
is global, so those four DNS actions are exempt from the regional deny; every
other action stays in the cell region. Customer cells keep the caller's domain
and `cors_allowed_origins`; this bootstrap does not bake a harness origin into
a customer default. Applying the variable is an operator action and is not
part of the change that adds it.

## Plan and verify

Supply the existing GitHub OIDC provider and ECR mirror repository ARNs:

```sh
terraform init -backend=false
terraform plan -out=cell-identities.tfplan \
  -var='oidc_provider_arn=arn:aws:iam::ACCOUNT:oidc-provider/token.actions.githubusercontent.com' \
  -var='mirror_repository_arn=arn:aws:ecr:us-east-1:ACCOUNT:repository/honua-server'
terraform show cell-identities.tfplan
```

The plan creates three roles, three inline grant policies, one shared guardrail policy,
three guardrail attachments, and one workload boundary.
It grants no access to standing state, budgets, account controls or identity
providers. It does not create service-linked roles. Operator-created service
linked roles and backend identities are separate prerequisites. The cell role
cannot assume another role; each job must obtain its own web identity session.

```sh
terraform test -json -verbose > /tmp/cell-policy-tests.jsonl
python3 ../../validation/scripts/aws/verify-release-cell-policies.py \
  /tmp/cell-policy-tests.jsonl --receipt /tmp/cell-policy-decisions.json
```

The second command calls IAM SimulateCustomPolicy with the actual rendered
policies and independent allow/deny fixtures. It never deletes or changes a cloud
resource. Its caller needs `iam:SimulateCustomPolicy`. Simulator results establish
policy decisions for the supplied context, not end-to-end service authorization.
CloudWatch cases use log-group authorization ARNs ending in `:*`; the simulator
returns a false implicit deny for concrete log-stream ARNs even with an isolated
allow-all policy. The verifier additionally checks exact ECS/Lambda/Batch stream
ARNs against the rendered resource ceiling and rejects an unrelated stream.

## State and apply (operator)

The identities were first applied on 2026-10-10 without retained state. They are now imported into the account's state bucket, at key `bootstrap/aws-release-cells/terraform.tfstate`. Copy `backend.tf.example` to the gitignored `backend.tf`, set `bucket` to `honua-tfstate-<account-id>`, and keep the account's applied inputs in a gitignored `terraform.tfvars`:

```hcl
oidc_provider_arn     = "arn:aws:iam::<account-id>:oidc-provider/token.actions.githubusercontent.com"
mirror_repository_arn = "arn:aws:ecr:us-east-1:<account-id>:repository/honua-server"
runtime_bedrock_model_arns = [
  "arn:aws:bedrock:us-east-1:<account-id>:inference-profile/us.anthropic.claude-sonnet-4-6",
  "arn:aws:bedrock:us-east-1::foundation-model/anthropic.claude-sonnet-4-6",
  "arn:aws:bedrock:us-east-2::foundation-model/anthropic.claude-sonnet-4-6",
  "arn:aws:bedrock:us-west-2::foundation-model/anthropic.claude-sonnet-4-6",
  "arn:aws:bedrock:us-east-1:<account-id>:inference-profile/us.openai.gpt-6.1-terra",
  "arn:aws:bedrock:us-east-1::foundation-model/openai.gpt-6.1-terra",
  "arn:aws:bedrock:us-east-2::foundation-model/openai.gpt-6.1-terra",
  "arn:aws:bedrock:us-west-2::foundation-model/openai.gpt-6.1-terra",
]
runtime_audit_chain_key_secret_arns                = ["arn:aws:secretsmanager:us-east-1:<account-id>:secret:honua-release/cert/audit-chain-key-RLtpME"]
```

These values include the currently documented Sonnet 4.6 and GPT-6.1 Terra model allowlist and the audit-chain secret. Configure the custody keys separately before running a new Honua cell. The same variable accepts the identical four-ARN shape for `us.anthropic.claude-opus-5-5`, `us.anthropic.claude-sonnet-5-5` and `us.openai.gpt-6.1-sol`. This root is not applied from the model-allowlist change. The one-time import that adopted the existing resources:

```sh
AWS_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
A=arn:aws:iam::${AWS_ACCOUNT_ID}:policy
for lane in provision reaper mirror; do
  terraform import "aws_iam_role.cell[\"$lane\"]" "honua-release-cell-$lane"
  terraform import "aws_iam_role_policy.cell[\"$lane\"]" "honua-release-cell-$lane:cell-permissions"
  terraform import "aws_iam_role_policy_attachment.guardrails[\"$lane\"]" "honua-release-cell-$lane/$A/honua-release-cell-guardrails"
done
terraform import aws_iam_policy.guardrails "$A/honua-release-cell-guardrails"
terraform import aws_iam_policy.workload_boundary "$A/honua-release-cell-workload-boundary"
terraform import aws_iam_role.approver honua-release-approver
terraform import aws_iam_role_policy.approver honua-release-approver:approver-generate-mac-only
terraform import aws_iam_role_policy.verifier honua-release-cell-provision:approval-verifier-no-generate-mac
terraform plan -out=cell-identities.tfplan   # expect in-place policy updates only
```

The `honua-release-approval-mac-*` managed-policy attachments on the provision and approver roles belong to `bootstrap/aws-exec-identity`, not this root.

## Caller migration (required before activation)

- Provision, mirror and reap jobs use their corresponding `role_arns` output and
  protected GitHub environment. Do not share a single unrestricted trunk subject.
- Cell resources carry `Owner=release-cell`, a nonempty `ValidationRunId` in the
  reaper format `gha-RUN_ID-aws-STACK`, and an ephemeral
  Environment. Names remain in `honuar*`, `honuan*`, or `honuaeks*` namespaces.
- Pass `permissions_boundary_arn` to both `examples/aws` and
  `examples/aws-serverless`. Every workload role these modules create retains the boundary,
  including Batch task, custom-code and scheduled-event roles. Bounded Batch
  deployments must set `use_batch_service_linked_role=true` and use an
  operator-created AWSServiceRoleForBatch infrastructure role. Legacy roles in these
  namespaces must be inventoried and bounded by the operator before PassRole is
  enabled; a name alone does not establish that an old role is safe.
  `enable_workload_role_passing` defaults to false and only the operator can
  activate it after that inventory.
- Invoke the reaper with `--owner-tag release-cell`; it reads the same
  `ValidationRunId` as the IAM contract. honua-release#1430 retired the
  honua-release reaper, so the reaper lane trusts
  `repo:honua-io/honua-iac:environment:aws-cell-reaper`: the
  `release-cell-reaper.yml` workflow sweeps the
  leftovers once `HONUA_AWS_CELL_REAPER_ROLE_ARN` is set in honua-iac. Create
  the honua-iac `aws-cell-reaper` environment with a trunk-only deployment
  branch policy BEFORE setting that variable: GitHub creates a missing
  environment unprotected the first time a branch workflow names it, and that
  would hand any branch the reaper's OIDC subject.
- Read-only discovery is account-wide. Mutation grants require cell tags and,
  where a service exposes names, the cell namespace. APIs that cannot supply the
  relevant tag context fail closed. Do not remove those conditions to make an
  apply succeed. Capture the actual denied API and qualify a narrow alternative.
- One such alternative: S3 evaluates no resource tag on a bucket without bucket
  ABAC, and aws-ecs log buckets do not enable it, so `DeleteCellLogBuckets`
  lets the reaper empty and delete only `honuar*-alb-logs-*` and
  `honuan*-alb-logs-*` buckets, by name. The reaper finds them through the tag
  API (`Owner=release-cell` and a `ValidationRunId` whose run has ended) and
  deletes only that bucket shape (`--delete-log-buckets`). The script accepts
  any `*-alb-logs-<hex>` name, so this IAM name pattern is the real limit;
  standing `honua-*` buckets stay denied by `ProtectStandingNames`.
- Another, `RetireCellStateSecrets`: honua-release stores each cell's
  app and tenant keys as untagged `honua-cloud-cell-state/*-app-key` and
  `*-tenant-signing-key` secrets, so the reaper may delete those by name, only
  with a 7-day recovery window, and only for a finished run
  (`--cell-state-secrets`). The base state key and its `-retirement-` copies
  hold a cell's sealed Terraform state and are never granted: retire the cell.
- This initial policy intentionally does not authorize EKS provisioning  . That path still requires a scoped
  service-specific policy and a live positive lifecycle receipt before replacing
  the existing six-cell workflow role. The runtime allowlist supports exact-model Bedrock inputs, namespaced Batch
  submission and event invocation; all need live qualification for #207. The workload boundary excludes IAM and role chaining even if a task receives a broad inline policy.

For Lambda VPC networking, an operator can add exact `workload_vpc_arns` after
creating and tagging the ephemeral VPC. Terraform rejects standing/demo,
unowned, wrong-account and wrong-region VPCs. ENI operations require that exact
VPC context on the subnet/security-group authorization checks for creation
and on existing ENIs for mutations; an empty allowlist grants none. This two-stage setup and the
service-linked Batch role must be qualified with real deployments before use.

For StudioAi, set `runtime_bedrock_model_arns` to the exact model/profile ARNs
used by the ECS/Lambda module from #207, including each inference-profile
destination. An empty set grants no invocation; wildcard ARNs are rejected.
Batch submission is limited to namespaced queues/job definitions and scheduler
invocation to namespaced Lambda handlers. These are permissions ceilings: each
workload role must still carry its own scoped grants. Standing/region denies
continue to apply. The native fixture checks the IAM policy size with networking
and the four certification model/profile ARNs enabled together.

Before provisioning a new Honua cell, set `runtime_managed_key_custody` to its
`key_ring_key_arn` and `connection_key_arn`. Use the same distinct immutable
ARNs as the cell's `managed_key_custody` input. Keep both symmetric keys in an
operator-owned state outside the cell lifecycle and retain their history through
the last backup that needs them. Replicas of the same multi-Region key share
key material and cannot fill both purposes. The boundary admits Encrypt and Decrypt on
each exact ARN with the corresponding KMS encryption context. Leaving the
input unset grants no custody-key access.

For transcript signing, set `runtime_transcript_signing_key_arn` to the same
retained ML-DSA-65 key ARN as `transcript_signing.key_arn` in the workload.
The boundary permits GetPublicKey and Sign on that exact key, with Sign
limited to the `ML_DSA_SHAKE_256` signing algorithm. Leave the input unset
for cells that do not sign transcripts.

The audit hash-chain key secret (`audit_chain_key_secret_arn`) is admitted
through `runtime_audit_chain_key_secret_arns`. For a customer-managed key use
`runtime_audit_chain_key_kms_key_arns`, which admits decryption through Secrets
Manager for the approved audit secrets.

## Standing stack and alerts

`examples/aws-cert` fixes `Owner=release-standing`, `Lifecycle=standing` and
`Environment=cert` after caller tags and applies them as provider default tags to
all taggable resources. IAM explicitly denies standing/demo resources, including
EC2's service-specific tag keys; protected S3/ECR names also cover actions without
a resource-tag context. The reaper independently excludes protected tags even
when a disposable owner/run/expiry is accidentally also present.

Actual-spend alerts are absolute $100 and $200 thresholds; the forecast alert
remains. After the operator applies the standing-stack plan, verify both budgets
notifications and the SNS subscriptions:

```sh
aws budgets describe-notifications-for-budget --account-id ACCOUNT \
  --budget-name honua-cert-cert-monthly
aws sns list-subscriptions-by-topic --region us-east-1 --topic-arn TOPIC_ARN
```

An email recipient must confirm their subscription. Empty results or
`PendingConfirmation` are not acceptance evidence. Terraform cannot confirm an
email subscription on the recipient's behalf.

## Qualification status, 2026-09-29

After merging the #207 inputs from trunk, all 47 ECS and 32 serverless native
module tests pass together. The bootstrap has five native policy tests and
98 passing AWS IAM decisions with independently specified expectations.

Read-only inspection of the production account found the existing $200 budget
with actual 50%, 80%, 100% notifications, 73 `Environment=cert` tagged resources
but no `Lifecycle=standing`, no SNS subscriptions in us-east-1, and the existing
`honua-release-cicd` role still attached to PowerUserAccess. No apply was performed.
The new role policy simulator and hermetic reaper tests do not close the live
activation, six-cell positive lifecycle, standing-tag apply, or confirmed-alert
criteria. These remain pre-cut work under #208, not candidate-dependent releases.

## Provision-approval approver

`approval.tf` adds `honua-release-approver`, a fourth OIDC role trusted only by
the `terraform-live-approval` environment of `honua-io/honua-release`. It is
denied every action except `kms:GenerateMac`; the provision lane is denied
`kms:GenerateMac`. The key and the scoped Allows come from
`bootstrap/aws-exec-identity` (`enable_approval_mac_key`), applied after this
root. See
[docs/devops/provision-approval-two-principal.md](../../../../docs/devops/provision-approval-two-principal.md).
