# aws-gate-quotas

Raises the limits of the gate account that decide how many release-gate installs can live side by side.

| Quota | Code | AWS default | Request |
|---|---|---|---|
| NAT gateways per Availability Zone | L-FE5A380F | 5 | 10 |

## Why 10

A gate install creates one NAT gateway in each zone it uses, and the account's standing installs already hold two in the
busiest zone. With 5, at most three gate installs fit beside them, and then no other gate can start. With 10, NAT
gateways stop being the tightest limit.

**At most four installs fit side by side**, because a region allows five CloudTrail trails, one is standing and each
install creates one. AWS does not raise that limit. The live failure soak needs five installs to inject every fault
once, so it runs them in groups.

Each install also creates one VPC, and one Elastic IP address for each NAT gateway. The account's limits already leave
room for four: 10 VPCs and 30 addresses in the region. This root therefore does not request them.

A raised quota costs nothing. Each NAT gateway is billed while its install exists.

## Apply (operator, gate account)

```bash
cd infrastructure/terraform/bootstrap/aws-gate-quotas
cp backend.tf.example backend.tf   # and fill in the state bucket
terraform init
terraform apply
```

Applying files a Service Quotas increase request, and AWS may hold it for review. Check `terraform output`, or Service
Quotas → Amazon Virtual Private Cloud in the console.

| The request | What another plan or apply does |
|---|---|
| is pending or approved | nothing |
| was declined or closed by AWS | the plan shows a change again, and an apply files a new request |

After a decline, answer AWS in the support case before you apply again. If the limit has to stay, lower the installs that
run side by side and remove the quota from the state (`terraform state rm`), which leaves the quota as it is. Then
delete the state object and, in `../drift-roots.json`, set `applied` to `false` and delete the `operator` entry. Keep the
root in that list: the drift check refuses a root that is not listed.

## Drift

The nightly check's role cannot read quotas, so `../drift-roots.json` lists this root as an operator root on its default
inputs. The nightly check only asks whether its state exists, and is red until the first apply.
`scripts/bootstrap-drift-operator.sh` plans it with the operator's credentials.
