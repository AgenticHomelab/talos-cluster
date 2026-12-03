# Hermes restricted Kubernetes inspection identity

The existing `hermes-readonly` group is the target-side identity for Flux MCP and
bounded routine cluster observation. It retains its separate protected kubeconfig
and Omni issuance. The approved RBAC is read-only and excludes direct Secret, PV/PVC, Event and
pod-log reads. Flux MCP uses only Flux-instance status, targeted ownership tracing
and metrics; generic full-resource, Event and raw pod-log tools are deliberately
absent because they can persist unprojected specs or text in agent history.
Existing bounded, sanitized native projections remain the approved path for
Events, workload logs and detailed storage ownership.

The detailed machine addresses, service identities, historical records and
operational/recovery commands are kept in the [private owner document](https://github.com/AgenticHomelab/homelab-secrets/blob/main/docs/agents/hermes-kubernetes-readonly.md).

For the current declarative Kubernetes desired state, inspect the owning
`kubernetes/` reconciliation unit and its offline validation.
