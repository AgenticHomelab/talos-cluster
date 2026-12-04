# Hermes restricted Kubernetes inspection identity

The existing `hermes-readonly` group is the target-side identity for Flux MCP and
bounded routine cluster observation. It retains its separate protected kubeconfig
and Omni issuance. The approved RBAC is read-only and excludes direct Secret, PV/PVC, Event and
pod-log reads. Flux MCP uses only Flux-instance status, targeted ownership tracing
and metrics; generic full-resource, Event and raw pod-log tools are deliberately
absent because they can persist unprojected specs or text in agent history.
Existing bounded, sanitized native projections remain the approved path for
Events, workload logs and detailed storage ownership.

The `hermes-readonly` group has only three additional preflight reads: list
`ingresses.networking.k8s.io` for the existing all-namespace ingress inventory;
list `snapshots.longhorn.io` only in `longhorn-system` through a namespaced
RoleBinding; and get only the three Flux CRD definitions used by the existing
nightly `flux check` (`gitrepositories`, `kustomizations` and `helmreleases`),
using exact `resourceNames`. It does not gain CRD listing, watch, object writes,
Secrets, Events or raw logs.

The detailed machine addresses, service identities, historical records and
operational/recovery commands are kept in the [private owner document](https://github.com/AgenticHomelab/homelab-secrets/blob/main/docs/agents/hermes-kubernetes-readonly.md).

For the current declarative Kubernetes desired state, inspect the owning
`kubernetes/` reconciliation unit and its offline validation.
