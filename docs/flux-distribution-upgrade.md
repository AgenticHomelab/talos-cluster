# Flux distribution and Kubernetes compatibility

## Proposed change from 2.9.6 to 2.10.1

The [2.9 line](https://github.com/fluxcd/flux2/releases/tag/v2.9.0) lists
Kubernetes support through 1.36. [Flux 2.10](https://github.com/fluxcd/flux2/releases/tag/v2.10.0)
supports Kubernetes 1.37 from 1.37.0, covering the 1.37.4 rendering target.
The `FluxInstance` and validation CLI select [2.10.1](https://github.com/fluxcd/flux2/releases/tag/v2.10.1),
the newest distribution bundled in the pinned [Operator 0.64.0](https://github.com/controlplaneio-fluxcd/flux-operator/tree/v0.64.0/config/data/flux).
[2.10.2](https://github.com/fluxcd/flux2/releases/tag/v2.10.2) is available
upstream, but the operator bundle has no matching version. Review its artifact
fetching and controller fixes when reviewing the next operator update.

An offline comparison using the 0.64.0 builder and the operator image's
bundled manifests preserved all 34 object identities. The controller targets
are source and kustomize 1.10.2, helm 1.7.2 and notification 1.10.1.
The rendered `crd-controller-flux-system` ClusterRole adds permission to
create SubjectAccessReviews. The Alert and Provider CRDs switch storage
from `v1beta3` to `v1` and continue serving `v1beta3`. Git declares no Alert
or Provider objects. Review live objects for deprecated fields and check
stored versions and object identity permissions before approving rollout.
Offline rendering cannot establish live migration safety or controller health.

## Historical acceptance on 2026-10-12

Flux Operator 0.61.0 managed the accepted 2.9.6 deployment. The independent
server-only web release was also at 0.61.0. Kubernetes was on 1.36.

The 2.8.6 -> 2.9.6 review checked removed image and notification
`v1beta2` APIs, stored CRD versions, GCR Receiver secret fields and Helm
post-renderer strategy changes. Existing controller and CRD identities were
preserved; optional upstream controller components were not enabled.
The operator performed supported CRD migration as part of the approved
reconciliation. The recorded post-upgrade observations showed the expected
controller images, Git/SOPS reconciliation, ready dependent releases and
no ownership transfer or availability regression.

See the [Flux 2.9.6 release](https://github.com/fluxcd/flux2/releases/tag/v2.9.6),
[full compare](https://github.com/fluxcd/flux2/compare/v2.8.6...v2.9.6)
and [upgrade guidance](https://fluxcd.io/flux/installation/upgrade/).

## Approval and rollout gates

1. Confirm the current `FluxInstance` and operator HelmRelease, installed
   versions, controller Deployments, CRD served/storage versions, Git source,
   ESO synchronization and application health.
2. Check Kubernetes support for the **new** version and review its complete
   changelog, CRD/API migrations, storage and ownership implications.
3. Require exact-head CI, current-`main` integration and explicit operator
   merge approval. Never reinstall/bootstrap over a live Flux installation.
4. Let normal Flux reconciliation handle the merged change; check controller
   and workload readiness, source revision, ExternalSecret-consuming resources and
   representative services afterwards.
5. Treat rollback as a distinct reviewed decision. Reverting a version
   selector does not revert migrated CRD storage or data.
