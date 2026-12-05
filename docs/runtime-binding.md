---
type: reference
title: "Runtime identity for agent handoff"
description: "Credential-free Terraform resource identity and the independent verification required before agent handoff."
resource: "https://github.com/honua-io/honua-iac/blob/trunk/infrastructure/terraform/contracts/runtime-binding.v1.schema.json"
tags: [contract, operator, identity]
---
# Runtime identity for agent handoff

`runtime_binding_contract` is a credential-free projection of resources in an
applied Terraform root. Its schema is
[`honua.runtime-binding/v1`](../infrastructure/terraform/contracts/runtime-binding.v1.schema.json).
The Lambda module and `examples/aws-serverless` emit it. The schema also
describes the identities of ECS and EKS resources. Historical EKS receipts can
contain deployment, route, certificate, Pod Identity and Secrets Manager
locators.

The Lambda projection records the named alias's serving version, which may differ
from the latest published function version. It identifies the proxy route, API
integration and alias encoded in that integration's URI. It contains resource
identifiers, not passwords, connection strings or credentials.

The DevOps consumer must match these facts to the host-selected runtime, server
deployment target and environment. It must then independently read the actual
provider resources, verify the route and alias, and retain observation evidence.
Terraform output alone proves neither current reachability nor deployment and
rollback qualification. An absent or malformed projection cannot produce a
verified handoff.

The `examples/aws-eks` root provisions the cluster, data and identity
infrastructure for the Helm workflow. The
[native EKS archive](../infrastructure/terraform/examples/aws-eks-native/README.md)
preserves the pinned source for historical receipts. That root refuses
first-release runtime installation at plan time. A historically defined EKS
receipt cannot establish current rollout, rollback or managed key qualification.
