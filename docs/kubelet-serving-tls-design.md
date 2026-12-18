# Kubelet serving TLS: simplicity and lifecycle assessment

This design records kubelet serving TLS and native metric-collector trust requirements. No new CSR approver or machine configuration is authorized by this document.

The detailed machine addresses, service identities, historical records and
operational/recovery commands are kept in the [private owner document](https://github.com/AgenticHomelab/homelab-secrets/blob/main/docs/kubelet-serving-tls-design.md).

For the current declarative Kubernetes desired state, inspect the owning
`kubernetes/` reconciliation unit and its offline validation.

## 2026-12-18 reassessment

**Hold at the approver prerequisite.** With Talos v1.14.8, Kubernetes
v1.37.4 and Omni v1.15.1, all three current 10250 certificates have only
the node DNS SAN. Each failed chain verification with the Kubernetes public
root. Alloy discovers InternalIPs, so a CA-only change would still leave
address verification broken. The exception stays confined to the resource
scrape. API discovery and remote-write keep their existing trust checks.

| Gate | Finding |
| --- | --- |
| Cluster CA | Existing leaves fail issuer verification. Verify the actual issued chain against the projected bundle before changing Alloy. |
| Exact SANs | Require both the requesting node's hostname and its InternalIP. Reject missing, extra or foreign names and addresses. |
| Cross-node protection | None of the reviewed stock policies binds that exact pair to an independently trusted machine identity. |
| Unattended renewal | No accepted issuer path yet. Require unattended replacement, validity overlap and recovery from pending requests and signer or approver outages. |
| Rollback | No tested one-node fallback from managed serving certificates. Keep the existing Omni template and working collectors unchanged. |

### Approver review

- [kubelet-serving-cert-approver v0.12.1](https://github.com/alex1989hu/kubelet-serving-cert-approver/blob/v0.12.1/controller/certificatesigningrequest/helper.go)
  checks requester/CN equality and permits either DNS or IP. Its
  [authorization review](https://github.com/alex1989hu/kubelet-serving-cert-approver/blob/v0.12.1/controller/certificatesigningrequest/controller.go)
  tests permission to create CSRs without checking ownership of the requested SANs.
- [PostFinance v1.2.16](https://github.com/postfinance/kubelet-csr-approver/blob/v1.2.16/internal/controller/regex_ip_checks.go)
  still returns success from the DNS check when no DNS SAN is present.
  IP prefixes can include every legitimate node address while allowing
  a requester to select a different node's IP. The
  [provider hook](https://github.com/postfinance/kubelet-csr-approver/blob/v1.2.16/internal/controller/provider_specific_checks.go)
  supplies no independent check.
- [Talos CCM v1.14.1](https://github.com/siderolabs/talos-cloud-controller-manager/blob/v1.14.1/pkg/talos/helper.go)
  compares requested SANs with the requester's Node status. This constrains
  addresses but allows subsets and relies on the provenance of Node status.
  Rendering [chart 0.5.9](https://github.com/siderolabs/talos-cloud-controller-manager/tree/v1.14.1/charts/talos-cloud-controller-manager)
  with only `node-csr-approval` still requested Talos reader credentials,
  Node writes and service account token creation.

[Kubernetes initialization](https://github.com/kubernetes/kubernetes/blob/v1.37.4/cmd/kubelet/app/server.go)
skips the default self-signed generation path with serving bootstrap enabled.
[Talos still diagnoses missing approval](https://github.com/siderolabs/talos/blob/v1.14.8/internal/app/machined/pkg/controllers/runtime/internal/diagnostics/kubelet_csr_not_approved.go)
on the local kubelet endpoint. A pending initial request can therefore break
existing consumers. Do not enable rotation as a discovery test. Revisit when
a maintained policy enforces both SANs against trusted inventory. Prove renewal
and rollback in isolation before the staged canary and separate Alloy change.
