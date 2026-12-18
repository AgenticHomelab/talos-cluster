#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export work PATH="$work:$PATH"
cat > "$work/kubectl" <<'MOCK'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >>"$work/calls"
pod=pod/node-rejoin-network-check-abcde
case "$*" in
  'get node node-1.example') [[ "$scenario" != missing ]] ;;
  '-n longhorn-system create -f - -o name')
    cat > "$work/pod.yaml"
    [[ "$scenario" != create ]] || exit 1
    echo "$pod" ;;
  "-n longhorn-system wait --for=condition=Ready $pod --timeout=120s") [[ "$scenario" != wait ]] ;;
  "-n longhorn-system delete $pod --ignore-not-found --wait=false") [[ "$scenario" != cleanup ]] ;;
  "-n longhorn-system exec $pod -- nslookup kubernetes.default.svc.cluster.local") [[ "$scenario" != dns ]] ;;
  "-n longhorn-system exec $pod -- nslookup kubernetes.default.svc.cluster.local 192.0.2.3") [[ "$scenario" != remote_dns ]] ;;
  "-n longhorn-system exec $pod -- wget -T 5 -qO /dev/null http://longhorn-backend.longhorn-system.svc:9500/v1") [[ "$scenario" != service ]] ;;
  "-n longhorn-system exec $pod -- wget -T 5 -qO /dev/null http://192.0.2.3:9500/v1") [[ "$scenario" != remote_manager ]] ;;
  '-n kube-system get endpointslice -l kubernetes.io/service-name=kube-dns -o json'|\
  '-n longhorn-system get endpointslice -l kubernetes.io/service-name=longhorn-backend -o json')
    if [[ "$scenario" == local && "$2" == longhorn-system ]]; then remote=false; else remote=true; fi
    cat <<JSON
{"items":[{"endpoints":[
  {"targetRef":{"kind":"Pod","name":"local"},"conditions":{"ready":true},"addresses":["192.0.2.1"]},
  {"targetRef":{"kind":"Pod","name":"unready"},"conditions":{"ready":false},"addresses":["192.0.2.2"]},
  {"targetRef":{"kind":"Pod","name":"remote"},"conditions":{"ready":$remote},"addresses":["192.0.2.3"]}
]}]}
JSON
    [[ "$scenario" != slice_error ]] ;;
  '-n '*" get pod local -o jsonpath={.spec.nodeName}") echo node-1.example ;;
  '-n '*" get pod remote -o jsonpath={.spec.nodeName}") echo node-2.example ;;
  *) exit 99 ;;
esac
MOCK
chmod +x "$work/kubectl"
run_case() {
  local expected=$1 status=0
  shift
  : > "$work/calls"
  scripts/node-rejoin-network-check.sh "$@" >"$work/output" 2>&1 || status=$?
  [[ "$status" == "$expected" ]] || { cat "$work/output" >&2; exit 1; }
  if ((status != 0)) && grep -q '^PASS:' "$work/output"; then exit 1; fi
}
export scenario=ok
run_case 1
run_case 1 --all
run_case 1 node-1.example extra
run_case 1 $'node\nother: value'
run_case 1 node..example
[[ ! -s "$work/calls" ]]
run_case 0 node-1.example
grep -q '^PASS:' "$work/output"
grep -q 'nslookup .* 192.0.2.3$' "$work/calls"
grep -q 'wget .* http://192.0.2.3:9500/v1$' "$work/calls"
[[ $(grep -c ' delete ' "$work/calls") == 1 ]]
image=$(yq -r '.spec.containers[0].image' "$work/pod.yaml")
[[ "$image" =~ ^docker.io/library/busybox:1\.38\.0@sha256:[0-9a-f]{64}$ ]]
grep -Fq "image='$image'" scripts/network-policy-probe.sh
yq -o=json '.' "$work/pod.yaml" | jq -e '
  .metadata.namespace == "longhorn-system" and
  .metadata.labels == {"app.kubernetes.io/name": "node-rejoin-network-check"} and
  .spec.nodeName == "node-1.example" and .spec.automountServiceAccountToken == false and
  .spec.securityContext.runAsNonRoot and .spec.activeDeadlineSeconds == 300 and
  .spec.containers[0].securityContext.allowPrivilegeEscalation == false
' >/dev/null
for scenario in missing create wait dns service slice_error remote_dns local remote_manager cleanup; do
  run_case 1 node-1.example
  case "$scenario" in
    missing|create) if grep -q ' delete ' "$work/calls"; then exit 1; fi ;;
    *) [[ $(grep -c ' delete ' "$work/calls") == 1 ]] ;;
  esac
done
echo 'PASS: node selection, isolated Longhorn check, pinned image, endpoint failures and scoped cleanup.'
