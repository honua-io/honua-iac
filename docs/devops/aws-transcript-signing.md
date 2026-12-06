---
type: guide
title: "Configure AWS model transcript signing"
description: "Configure a managed AWS ML-DSA-65 transcript signer and approve its public verification manifest."
---
# AWS model transcript signing

The maintained ECS, Lambda, and EKS modules and the `aws`, `aws-serverless`,
`aws-eks`, and `aws-cert` roots accept an optional `transcript_signing` object.
Provision a dedicated AWS KMS key with spec `ML_DSA_65` and usage `SIGN_VERIFY`
in a supported Region. A key operator can use the independent
[retained AWS custody root](../../infrastructure/terraform/bootstrap/aws-honua-key-custody/README.md)
to provision it.

| Input | Operator-owned value |
|---|---|
| `key_id` | Stable public manifest key ID of 1–128 letters, digits, dots, underscores, or hyphens. |
| `key_arn` | Full immutable ARN of the AWS KMS signing key. |

The runtime receives `StudioAiProxy__TranscriptSigning__KeyId` and
`StudioAiProxy__TranscriptSigning__KeyArn`. The serving task, function, or EKS
server workload IAM role receives `kms:GetPublicKey` and `kms:Sign` on that
ARN. The signing grant is restricted to `ML_DSA_SHAKE_256`. The KMS resource
policy must admit that role. Stable and canary ECS tasks use the same signer.
The `aws-cert` preview execution role and boundary carry the grant. Its runner,
capture set, and secret handoff omit it. Event functions and worker jobs
(including the EKS GP job workload role) omit the signer grants.

For an EKS Helm deployment using `modules/aws-eks` or `examples/aws-eks`, pass
`transcript_signing` to Terraform and copy the `chart_transcript_signing`
output into the chart's `security.transcriptSigning` values (or pass
`transcript_signing_environment_rendered` into `config.env` when not using
`security.transcriptSigning`). The module attaches the scoped IAM grant to the
server workload role only and binds it through Pod Identity or IRSA.

Use a server image with the ML-DSA-65 transcript contract. Remove earlier
private key and secret reference inputs, task secrets, and IAM permissions
when migrating. Approve the new public verification manifest and verification
key ID before qualifying the deploy. The server publishes this manifest as
`transcriptSigning` in the Studio AI capabilities response. The release
verifier pins the independently approved canonical manifest SHA-256 digest.
Coordinate the server, verifier, and public manifest changes as a single
deployment.

For rotation, provision a new signing key with a new key ID, publish the prior
public key in the server's overlap entries for the planned verification
window, and approve the updated manifest. Retain approved public verification
material through the historical receipt retention period and apply the
configured validity and revocation policy.

Mocked Terraform tests cover the runtime settings, permissions, and rejection
of invalid inputs. Release qualification requires a genuine model invocation
emitting a receipt from the deployed immutable candidate and successful
verification against the approved public manifest.
