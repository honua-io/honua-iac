# Historical Git-pinned module example

The [original v0.3.0 demonstration at its immutable Git revision](https://github.com/honua-io/honua-iac/tree/d5b7bec9073e72ad294da5ce802aff0c58abad07/infrastructure/terraform/examples/registry-pin)
illustrates Git-source pinning for that historical module interface. Use it
only with the exact earlier Server image digest in the original installation's
release receipt. It is outside first-release qualification.

For current deployments, pin a published IaC revision that supplies managed key
custody, together with the Server image digest qualified with that revision.
See [Module Versioning](../../../../docs/module-versioning.md).
