# Use Synapse as the Matrix bridge platform

Synapse remains the established Matrix homeserver and bridge hub (`matrix.${BASE_DOMAIN}` / `matrix-auth.${BASE_DOMAIN}`). Federation and deployed user/server identities are durable production contracts; this documentation does not authorize changing them.

We keep Synapse with Matrix Authentication Service (MAS) and the `mautrix-*` bridges rather than migrating to lighter homeservers (such as Tuwunel or Continuwuity) because existing E2EE bridge state, MAS/Authentik OIDC integration, and federation identity continuity outweigh marginal memory savings.

Detailed machine addresses, private service identities, historical records, and operational/recovery procedures are kept in the [private Matrix documentation](https://github.com/AgenticHomelab/homelab-secrets/blob/main/docs/matrix.md).

For the current declarative Kubernetes desired state, inspect the owning `kubernetes/applications/matrix*` reconciliation units and `scripts/validate-matrix-platform.sh`.
