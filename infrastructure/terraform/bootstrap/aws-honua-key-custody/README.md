# Retained AWS KMS keys for Honua

Apply this root once per deployment from a dedicated, versioned and locked
remote state. Use the AWS Region and account of the consuming deployment.
Configure a restricted operator role for provisioning and key administration.
The workload roles in the deployment roots need only the separately scoped
permissions described below.

Copy `backend.tf.example` and `terraform.tfvars.example` to their active names,
replace the example values, and inspect the plan. An authorized key operator
applies the plan. Reuse this root, state key, and deployment name on subsequent
runs. Keep the state and its version history independently recoverable from
the application or database.

```sh
terraform init
terraform plan -out=custody.tfplan
terraform apply custody.tfplan
terraform output -json managed_key_custody
terraform output -json transcript_signing_keys
```

Pass `managed_key_custody` unchanged to the `aws`, `aws-serverless`,
`aws-cert` or `aws-eks` root. The two ARNs identify separate symmetric
keys for the operation data-protection key ring and saved database connections.
The deployment grants each workload IAM identity only `kms:Encrypt` and
`kms:Decrypt` on the corresponding key, with an exact
`kms:EncryptionContext:HonuaPurpose` condition. ECS uses the task IAM role,
Lambda uses the relevant execution role, AWS Batch uses the task role, and
EKS uses the IAM roles associated with the named Kubernetes service accounts.

Use immutable key ARNs throughout. The aliases are for operator inventory and
state recovery. If state must be reconstructed, resolve the original key IDs
from those aliases, compare their ARNs with the deployment and backup records,
and import the original keys and aliases before applying anything.

Both symmetric keys enable AWS KMS automatic material rotation. KMS retains
prior managed material and decrypts existing envelopes under the same ARN.
Keep both keys usable through the latest expiry of the production database,
its backups, and any copies held for recovery. Workload teardown and reapply
consume the same ARNs. This root has independent state, Terraform
`prevent_destroy`, and a key policy explicitly denying key disablement and
scheduled deletion. Limit key-policy updates to the custody operator. Moving
or changing the root requires preserving its resource addresses and state.
A restore in another Region or account still depends on access to the original
keys unless a separately validated custody migration has transferred the data.

To configure Studio transcript signing, select one provisioned signing key
entry as `transcript_signing` in a supported serving root. Add a new unique
ID to `transcript_key_ids` for each rotation and retain previous entries.
These ML-DSA-65 keys are independently provisioned for signing. Keep the
approved verification keys for the receipt retention interval. See
[AWS model transcript signing](../../../../docs/devops/aws-transcript-signing.md).
