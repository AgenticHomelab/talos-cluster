#!/usr/bin/env bash
set -euo pipefail

NODE="${1:-}"
NAMESPACE="longhorn-system"

# The node is embedded in a Pod manifest. Require one DNS subdomain.
label='[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?'
if [[ $# != 1 || ${#NODE} -gt 253 || ! "$NODE" =~ ^$label([.]$label)*$ ]]; then
  echo "Usage: $0 <kubernetes-node-name>" >&2
  exit 1
fi

for command in kubectl jq; do
  command -v "$command" >/dev/null 2>&1 || {
    echo "Missing required command: $command" >&2
    exit 1
  }
done

if ! kubectl get node "$NODE" >/dev/null 2>&1; then
  echo "Node not found: $NODE" >&2
  exit 1
fi

# Use a unique Pod and never delete or adopt an earlier check.
POD="$(kubectl -n "$NAMESPACE" create -f - -o name <<EOF_POD
apiVersion: v1
kind: Pod
metadata:
  generateName: node-rejoin-network-check-
  namespace: ${NAMESPACE}
  labels:
    app.kubernetes.io/name: node-rejoin-network-check
spec:
  automountServiceAccountToken: false
  activeDeadlineSeconds: 300
  nodeName: "${NODE}"
  restartPolicy: Never
  tolerations:
    - operator: Exists
  securityContext:
    runAsNonRoot: true
    runAsUser: 65534
    runAsGroup: 65534
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: check
      image: docker.io/library/busybox:1.38.0@sha256:fd8d9aa63ba2f0982b5304e1ee8d3b90a210bc1ffb5314d980eb6962f1a9715d
      command:
        - sleep
        - "300"
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop:
            - ALL
EOF_POD
)"
[[ "$POD" =~ ^pod/node-rejoin-network-check-[a-z0-9]+$ ]] || exit 1
cleanup() {
  kubectl -n "$NAMESPACE" delete "$POD" --ignore-not-found --wait=false >/dev/null || {
    echo "Cleanup failed for $NAMESPACE/$POD." >&2
    exit 1
  }
}
trap cleanup EXIT

kubectl -n "$NAMESPACE" wait \
  --for=condition=Ready \
  "$POD" \
  --timeout=120s

printf '%s\n' '=== Cluster DNS and Service routing ==='
kubectl -n "$NAMESPACE" exec "$POD" -- \
  nslookup kubernetes.default.svc.cluster.local

kubectl -n "$NAMESPACE" exec "$POD" -- \
  wget -T 5 -qO /dev/null http://longhorn-backend.longhorn-system.svc:9500/v1

check_remote_endpoints() {
  local endpoint_namespace="$1"
  local service_name="$2"
  local protocol="$3"
  local port="$4"
  local found=0 endpoint_node endpoints
  endpoints="$(kubectl -n "$endpoint_namespace" get endpointslice \
    -l "kubernetes.io/service-name=$service_name" -o json |
    jq -r '
      .items[].endpoints[]
      | select(.conditions.ready != false and .targetRef.kind == "Pod")
      | [.addresses[0], .targetRef.name]
      | @tsv
    ')"

  while IFS=$'\t' read -r address pod_name; do
    [[ -n "$address" && -n "$pod_name" ]] || continue

    endpoint_node="$(
      kubectl -n "$endpoint_namespace" get pod "$pod_name" \
        -o jsonpath='{.spec.nodeName}'
    )"

    [[ -n "$endpoint_node" ]] || { echo "Endpoint has no assigned node." >&2; return 1; }
    [[ "$endpoint_node" != "$NODE" ]] || continue
    found=1

    printf 'Testing %s endpoint %s on %s\n' "$service_name" "$address" "$endpoint_node"

    case "$protocol" in
      dns)
        kubectl -n "$NAMESPACE" exec "$POD" -- \
          nslookup kubernetes.default.svc.cluster.local "$address"
        ;;
      http)
        if [[ "$address" == *:* ]]; then address="[$address]"; fi
        kubectl -n "$NAMESPACE" exec "$POD" -- \
          wget -T 5 -qO /dev/null "http://${address}:${port}/v1"
        ;;
      *)
        echo "Unknown endpoint protocol: $protocol" >&2
        exit 1
        ;;
    esac
  done <<<"$endpoints"

  if (( found == 0 )); then
    echo "No remote Ready endpoints found for ${endpoint_namespace}/${service_name}." >&2
    exit 1
  fi
}

printf '\n%s\n' '=== Direct cross-node CoreDNS endpoints ==='
check_remote_endpoints kube-system kube-dns dns 53

printf '\n%s\n' '=== Direct cross-node Longhorn manager endpoints ==='
check_remote_endpoints longhorn-system longhorn-backend http 9500

trap - EXIT
cleanup
printf '\nPASS: %s has working pod, DNS, Service and cross-node overlay networking.\n' "$NODE"
