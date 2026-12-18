# Flux Operator ownership and future upgrade gates

The GitOps target is Flux `2.10.1` on Kubernetes `1.37.4`. The
`flux-operator` reconciliation unit owns the adopted `flux-system/flux-operator`
Helm release. The independent `flux-web-ui` unit owns the server-only
`flux-web` release. Both pin chart `0.64.0`. Neither owns the `flux-system`
Namespace. See the [distribution review](flux-distribution-upgrade.md)
for compatibility, offline evidence and outstanding live checks.

[Flux Operator self-management guidance](https://fluxoperator.dev/docs/guides/migration/#automating-flux-operator-upgrades).

## Ownership invariants

- Keep the existing `flux-operator` HelmRelease identity, namespace,
  service account, permissions and release state. Its registry resource has
  prune protection to prevent accidental control-plane uninstall.
- Pin the operator OCI chart version **and** digest; review them together.
  Preserve CRD ownership and use the configured chart CRD upgrade strategy.
- Only the `FluxInstance` selects the Flux controller distribution. The
  independent server-only web release does not satisfy operator compatibility.
- Normal Flux reconciliation follows approved Git merges. Never use manual
  Helm upgrades, destructive bootstrap or force reconciliation merely to
  bypass a failing PR gate.

## Recorded 2026-10-12 upgrade

The operator was upgraded from 0.48.0 to 0.61.0 and adopted into GitOps
before the Flux distribution moved from 2.8.6 to 2.9.6.
The pre-upgrade chart comparison found no removed/added operator resource
identities or RBAC rule changes. The distribution review examined removed
beta APIs, post-render behavior, stored CRD versions and GCR Receiver changes.
Post-reconciliation checks confirmed Flux controllers, FluxInstance, the
Git/SOPS source and dependent Kustomizations/HelmReleases healthy.

The [Flux 2.9 release](https://github.com/fluxcd/flux2/releases/tag/v2.9.0)
listed Kubernetes 1.34–1.36. The [Flux 2.10 release](https://github.com/fluxcd/flux2/releases/tag/v2.10.0)
adds Kubernetes 1.37 support.

## For future operator or distribution upgrades

Prepare separate operator, Flux controller and (if relevant) web UI changes.
Before approval, compare current and target chart identities, CRDs and
`status.storedVersions`, RBAC, `FluxInstance` API compatibility, workload
readiness and Git source and ESO behavior. Check the official release interval, run
exact-head validation and review integration with current `main`. Use one
approved rollout at a time.

After a merge, require the expected controller image versions and CRDs,
healthy FluxInstance, ready child Kustomizations and HelmReleases, and
representative application availability. If a regression appears, stop the
change queue and propose a scoped forward fix or compatible rollback.
A Git revert does not restore upgraded CRD schemas, data or source state.
Never uninstall the operator or weaken the prune protection as recovery.
