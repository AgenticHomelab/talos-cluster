# Trusted Hermes administration of talos-home

Hermes is permitted to perform only assigned, authorized Talos/`control-01` operations under the approved administrator contract. Native security boundaries, least privilege, independent recovery and GitOps/Omni ownership remain mandatory. Access to unrelated OCI resources and OKE is never authorized.

The declared Kubernetes access model separates the `hermes-readonly` baseline
from the `hermes-admin` maintenance role. The target maintenance role is
intentionally cluster-wide within `talos-home` because assigned incidents may
span namespaces; it is not `cluster-admin` and does not grant direct Secret
reads, RBAC administration, impersonation, service-account token creation, or
destructive PV/PVC/namespace operations.
It retains workload restart/exec, scoped repair changes, Flux/CNPG operations,
Event get/list and `pods/log` get for native incident diagnosis. These Event/log
rights are raw Kubernetes API capabilities, not sanitized by RBAC; use only the
bounded projections in the private operations contract. They are not exposed by
Flux MCP, which uses only Flux-instance status, targeted ownership tracing and
metrics. The separate Alloy collector remains limited to its two declared
namespaces per [Talos log collection](../talos-logs.md).

These RBAC rules are not a security sandbox: pod exec, workload changes, Flux
reconciliation, control-host root and the Omni signing key retain indirect
capabilities documented in the private owner contract. The exact deployed
identity and acceptance evidence are kept in the
[private owner document](https://github.com/AgenticHomelab/homelab-secrets/blob/main/docs/agents/hermes-operational-access.md).

Use the [current private operations runbook](https://github.com/AgenticHomelab/homelab-secrets/blob/main/operations/hermes/runbooks/hermes-operational-workflow.md)
for bounded checks, approved repairs and independent recovery.

All production operations still require their separately approved changes,
current source review and verified live acceptance.
