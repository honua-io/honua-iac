# aws-gate-quotas

Raises the limits of the gate account that decide how many release-gate installs can live side by side.

| Quota | Code | AWS default | Request |
|---|---|---|---|
| NAT gateways per Availability Zone | L-FE5A380F | 5 | 10 |

## Why 10

A gate install creates one NAT gateway in each zone it uses, and the account's standing installs already hold two in the
busiest zone. With 5, at most three gate installs fit beside them, and then no other gate can start. The live failure
soak needs five installs to inject every fault once. 10 leaves room for those and for other gates.

CloudTrail then becomes the tightest limit: a region allows five trails, one is standing and each install creates one,
so at most four installs fit side by side.

A raised quota costs nothing. Each NAT gateway is billed while its install exists.

## Apply (operator, gate account)

```bash
cd infrastructure/terraform/bootstrap/aws-gate-quotas
cp backend.tf.example backend.tf   # and fill in the state bucket
terraform init
terraform apply
```

Applying files a Service Quotas increase request, and AWS may hold it for review. Check `terraform output`, or Service
Quotas → Amazon Virtual Private Cloud in the console. Set `applied` to `true` for this root in `../drift-roots.json`
once its state exists.
