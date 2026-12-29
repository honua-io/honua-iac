# Retired lane host

The on-demand lane host was removed on 29 December 2026: instance, address, network, key pair,
instance profile, role permissions and budget. This root holds the two resources that outlived it.
It takes no inputs.

| Resource | Why it is still here | Remove it when |
|---|---|---|
| `aws_ebs_volume.lanes` | 500 GiB encrypted, detached. Holds lane worktrees and logs that may include unpushed work. | The volume has been inspected and any unpushed work rescued. Drop `prevent_destroy`, then destroy. |
| `aws_iam_role.lanes` | Has no permissions and no instance profile. `HonuaGateLane` in `bootstrap/aws-gate-runtime` still names it in its trust policy through `lane_principal_arns`, and IAM rejects a trust policy that names a missing role, so deleting it first would break that root's next apply. | `lane_principal_arns` no longer lists it and that change is applied. |

When both are gone, delete this directory with its entries in `../drift-roots.json` and
`.github/workflows/terraform-ci.yml`, then delete the SSM parameter `/honua/lane-host/tfvars`.
The operator drift script requires that parameter to exist until then; its values are unused.

Do not delete `/honua/lane-host/bot-app-id` or `/honua/lane-host/bot-app-key` with the host:
`bootstrap/aws-light-runners` reads both.

## Plan

```bash
cp backend.tf.example backend.tf   # set the state bucket
terraform init
terraform plan                     # expected: no changes
```
