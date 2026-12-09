# AWS CI OIDC roles

This root replaces long-lived AWS access keys held as repository secrets
(readable from a workflow on any branch) with GitHub OIDC roles. Each role
trusts one exact environment subject, with audience `sts.amazonaws.com`, a
no certification policy, and a two-hour session for the Bedrock and dev stack roles (one hour for the others). It does not create the OIDC
provider or any access key.

| Key | Repository and workflow | Environment | Role | Grant |
| --- | --- | --- | --- | --- |
| `bedrock-smoke` | honua-server `ci.yml` (mcp-llm-smoke) | `bedrock-smoke` | `honua-server-gha-bedrock-smoke` | invoke Anthropic models |
| `bedrock-eval` | honua-sdk-js `mcp-eval-live.yml` | `bedrock-eval` | `honua-sdk-js-gha-bedrock-eval` | invoke Anthropic and Amazon Nova models |
| `bedrock-console` | honua-console `console-live-llm-nightly.yml` | `bedrock-live-llm` | `honua-console-gha-bedrock-live-llm` | invoke Anthropic models |
| `inventory-plan` | honua-iac `release-cell-inventory-policy.yml` (plan) | `cell-inventory-plan` | `honua-iac-gha-cell-inventory-plan` | read the release role's inline policy |
| `inventory-apply` | honua-iac `release-cell-inventory-policy.yml` (deploy) | `cell-inventory-apply` | `honua-iac-gha-cell-inventory-apply` | read and write the release role's inline policy |
| `launch-stack-publish` | honua-marketplace `publish-launch-stack.yml` | `launch-stack-publish` | `honua-marketplace-gha-launch-stack-publish` | create (conditional write) and read `templates/*` in the Launch Stack hosting bucket |
| `dev-stack-update` | honua-marketplace `dev-stack-auto-update.yml` | `dev-stack-update` | `honua-marketplace-gha-dev-stack-update` | move the one dev stack named by `dev_stack_name` to a new server image through a change set |

The Bedrock grant is `bedrock:InvokeModel` and
`bedrock:InvokeModelWithResponseStream` on the role's model-ID prefixes
(`anthropic.`, plus `amazon.nova-` for the sdk-js eval), as foundation models
and as this account's `us.` inference profiles, in `bedrock_regions` (default
us-east-1, us-east-2, us-west-1 and us-west-2, where the US profiles route).
The publish role exists only when `launch_stack_template_bucket` names the
bucket created by honua-marketplace `template-hosting.yaml`. It may create
objects under `templates/` only with a conditional write, which the bucket policy
also demands, and read them back to confirm a retried upload; it has no delete,
Object Lock bypass or bucket policy rights, so a published version stays
immutable. Its environment needs a required reviewer and trunk as the only
deployment branch, plus the variables `LAUNCH_STACK_TEMPLATE_BUCKET`,
`LAUNCH_STACK_TEMPLATE_REGION` and `LAUNCH_STACK_PUBLISH_ROLE_ARN` (the
`role_arns` output).
The dev stack role exists only when `dev_stack_name` (with `dev_stack_region`)
names the dev qualification Launch Stack. That stack has no CloudFormation
service role, so its updates run on the caller's credentials, and the role holds
exactly what an image-only change set and its rollback call, scoped to that
stack's `<stack>-<LogicalId>-*` resources:

- CloudFormation on that stack only: describe it, its events and resources,
  read and set its stack policy, turn termination protection on, and create,
  describe, execute and delete change sets named `honua-auto-update-*`. It
  cannot create, update or delete a stack directly.
- Reads the workflow makes itself: the stack's service and tasks, task and job
  definitions, and target health.
- Writes only through CloudFormation (`aws:CalledVia` is
  `cloudformation.amazonaws.com`), never as a direct call: register and
  deregister task definitions and tag them while registering, update the
  stack's service, pass its task, execution and Batch roles to ECS tasks or
  Batch, register and deregister `BatchDefinition-*` job definitions
  (CloudFormation leaves the stack name out of a generated job definition name),
  put the `TaskRole` inline policy (`OpsRuntimePolicy`), version its
  `BatchSubmitPolicy`, and invoke its `PrefixLookupFunction`, which takes the
  pre-upgrade database snapshot under its own role.

It has no Secrets Manager, SSM, RDS, S3 or KMS rights and no stack delete.
A change set on the dev stack still controls its runtime (a task
definition runs with the stack's task role), so the role is named for one
non-customer stack and nothing else. `sts:GetCallerIdentity` needs no grant.
Its environment should allow trunk only, plus the honua-marketplace repository
variables `DEV_STACK_AUTO_UPDATE_STACK`, `DEV_STACK_AUTO_UPDATE_REGION` and
`DEV_STACK_AUTO_UPDATE_ROLE_ARN` (the `role_arns` output).

The inventory grants are limited to `inventory_role_name` (default
`honua-release-cicd`). The inventory environments are used by
`release-cell-inventory-policy.yml` alone (configured via
`HONUA_AWS_CELL_INVENTORY_PLAN_ROLE_ARN` and
`HONUA_AWS_CELL_INVENTORY_APPLY_ROLE_ARN`): the shared `terraform-ephemeral`
and `terraform-live-approval` environments also run manual validation and the
hosted-pilot bootstrap, whose approved jobs must not be able to rewrite the
release role's policy.

## Order

1. Create the GitHub environments: `bedrock-smoke` (honua-server),
   `bedrock-eval` (honua-sdk-js), `bedrock-live-llm` (honua-console),
   `cell-inventory-plan` (honua-iac, trunk only) and `cell-inventory-apply`
   (honua-iac, trunk only, required reviewer). Apply this root (main; new
   roles only, nothing imported).
2. Each consumer declares its `environment:` on the job and switches
   `aws-actions/configure-aws-credentials` from the key secrets to
   `role-to-assume` with the `role_arns` output, plus `id-token: write`. A job
   without the environment presents a ref or pull_request subject and is
   refused. Anything handed static credentials (the console LiteLLM sidecar)
   must also receive `AWS_SESSION_TOKEN`.
3. Delete the repository key secrets (honua-server `BEDROCK_AWS_*` and the
   unused `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`; honua-iac
   `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`) and deactivate the IAM user keys
   behind them.

Applied 18 November 2026 (environments trunk-only, admin bypass off;
`cell-inventory-apply` has a required reviewer).

## Apply (operator)

The bucket and dev stack names are deployment identifiers, so the inputs live in
SSM SecureString `/honua/ci-oidc-roles/tfvars` (us-east-1): `oidc_provider_arn`,
and when set `launch_stack_template_bucket`, `dev_stack_name` and
`dev_stack_region`. To add the dev stack without printing the other values:

```bash
aws ssm get-parameter --region us-east-1 --name /honua/ci-oidc-roles/tfvars --with-decryption \
  --query Parameter.Value --output text > "$HOME/ci-oidc-roles.tfvars"
printf 'dev_stack_name = "%s"\ndev_stack_region = "%s"\n' "$STACK" "$REGION" >> "$HOME/ci-oidc-roles.tfvars"
aws ssm put-parameter --region us-east-1 --name /honua/ci-oidc-roles/tfvars --type SecureString \
  --overwrite --value "file://$HOME/ci-oidc-roles.tfvars" >/dev/null && shred -u "$HOME/ci-oidc-roles.tfvars"
```

(The first time, create the parameter with `oidc_provider_arn` alone.) Then,
from a pushed trunk commit:

```bash
cd infrastructure/terraform/bootstrap/aws-ci-oidc-roles
B="honua-tfstate-$(aws sts get-caller-identity --query Account --output text)"
sed "s/REPLACE_WITH_STATE_BUCKET_NAME/$B/" backend.tf.example > backend.tf
aws ssm get-parameter --region us-east-1 --name /honua/ci-oidc-roles/tfvars --with-decryption \
  --query Parameter.Value --output text > "$HOME/ci-oidc-roles.tfvars"
terraform init && terraform plan -var-file="$HOME/ci-oidc-roles.tfvars" -out=ci-oidc-roles.tfplan
terraform apply ci-oidc-roles.tfplan; shred -u "$HOME/ci-oidc-roles.tfvars"
terraform output -json role_arns
```

The root is an operator root in `../drift-roots.json`:
`scripts/bootstrap-drift-operator.sh` plans it with the same SSM inputs.

## State

Remote, at `bootstrap/aws-ci-oidc-roles/terraform.tfstate`
(`backend.tf.example`; copy it to the gitignored `backend.tf`).

## Tests

`terraform test` renders the trusts and grants with the real provider and fake
credentials; nothing reaches AWS.
