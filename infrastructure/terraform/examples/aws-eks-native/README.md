# Native EKS deployment archive

First-release Honua Server deployment is blocked at Terraform plan. This path
has no qualified managed key custody for the Server key ring and saved
connections. Use the applicable qualified AWS deployment path for a new Server
installation. A Key Vault secret or a Kubernetes Secret alone does not provide
managed wrapping for Honua Server.

For historical installations, use the [v0.6.4 example at its immutable Git
commit](https://github.com/honua-io/honua-iac/tree/0bf1c290ff9854cb5dc6487e930e4c8a84d4eb88/infrastructure/terraform/examples/aws-eks-native).
Pair that source with the exact earlier Server image digest in the installation's
release receipt. Keep the existing Terraform state and deployment-specific
inputs together with those pins. This archive carries no first-release
qualification or attestation.
