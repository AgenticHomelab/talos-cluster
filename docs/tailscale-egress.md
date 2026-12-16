# Private Kubernetes egress with Tailscale

Existing Tailscale operator-managed egress provides selected workload connectivity. Native Kubernetes policies and scoped Tailnet access stay authoritative; endpoints and device identities are private.

The detailed machine addresses, service identities, historical records and
operational/recovery commands are kept in the [private owner document](https://github.com/AgenticHomelab/homelab-secrets/blob/main/docs/tailscale-egress.md).

For the current declarative Kubernetes desired state, inspect the owning
`kubernetes/` reconciliation unit and its offline validation.

## Node anti-affinity

The shared 2-replica `talos-home-egress` `ProxyGroup` references the
`talos-home-egress` `ProxyClass`, which enforces
`requiredDuringSchedulingIgnoredDuringExecution` Pod anti-affinity on
`kubernetes.io/hostname` across the 3 Talos nodes so a single-node failure
cannot take down both egress proxies simultaneously.

## Operator-only bounded live verification commands

Run only with explicit operator authorization; do not treat these commands as
automated CI checks.

1. **Distinct-node placement and Ready conditions (read-only):**
   ```sh
   kubectl get proxygroup talos-home-egress -o jsonpath='{.status.conditions[*].type}={.status.conditions[*].status}{"\n"}'
   kubectl -n tailscale get pods -l tailscale.com/parent-resource=talos-home-egress -o wide
   ```
   Pass criterion: `ProxyGroupReady=True`, both proxy Pods `Ready`, and `NODE`
   values are distinct across the 3 Talos nodes.

2. **TUN device and admission check (read-only):**
   ```sh
   for pod in $(kubectl -n tailscale get pods -l tailscale.com/parent-resource=talos-home-egress -o name); do
     kubectl -n tailscale exec "$pod" -c tailscale -- sh -c 'ls -l /dev/net/tun && tailscale status --json | head -c 200'
   done
   ```
   Pass criterion: `/dev/net/tun` character device present on both proxies and
   `tailscale status` reports active Tailnet peers.

3. **Bounded single-proxy failover (operator-gated):**
   ```sh
   kubectl -n tailscale delete pod talos-home-egress-0 --wait=false
   kubectl -n tailscale wait --for=condition=Ready pod/talos-home-egress-0 --timeout=120s
   kubectl -n tailscale get pods -l tailscale.com/parent-resource=talos-home-egress -o wide
   ```
   Pass criterion: `talos-home-egress-1` continues carrying Alloy remote-write
   traffic without `failed` counter increases while `talos-home-egress-0`
   recreates on a distinct node.

4. **Negative port/target denial check (operator-gated, from inside one egress proxy):**
   ```sh
   kubectl -n tailscale exec talos-home-egress-0 -c tailscale -- sh -c '
     nc -zv -w 3 <TARGET_TAILNET_IP> 22   && echo UNEXPECTED_ALLOW_22   || echo PASS_DENIED_22
     nc -zv -w 3 <TARGET_TAILNET_IP> 8428 && echo UNEXPECTED_ALLOW_8428 || echo PASS_DENIED_8428
     nc -zv -w 3 <UNRELATED_TAILNET_IP> 443 && echo UNEXPECTED_ALLOW_OTHER || echo PASS_DENIED_OTHER
   '
   ```
   Pass criterion: TCP 22, TCP 8428, and unrelated Tailnet targets all fail
   (timeout/refused), confirming Tailnet grant enforcement.
