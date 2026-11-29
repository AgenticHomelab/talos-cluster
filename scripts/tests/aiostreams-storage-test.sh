#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
app="$root/kubernetes/applications/aiostreams/app"
claim=aiostreams-restored-20261129
volume=aiostreams-restore-20261129-26nov

assert_equal() {
  local actual="$1" expected="$2" description="$3"
  if [[ "$actual" != "$expected" ]]; then
    printf 'FAIL: %s: expected %s, got %s\n' "$description" "$expected" "$actual" >&2
    exit 1
  fi
}

assert_equal "$(yq -r '.spec.values.persistence.data.existingClaim // ""' "$app/helmrelease.yaml")" "$claim" 'Helm claim'
[[ "$(yq -r '.spec.values.persistence.data | has("storageClass") or has("size") or has("retain") or has("accessMode")' "$app/helmrelease.yaml")" == false ]] || { echo 'FAIL: existingClaim conflicts with provisioned-PVC settings' >&2; exit 1; }
assert_equal "$(yq -r 'select(.kind == "PersistentVolume") | .spec.csi.volumeHandle' "$app/restored-storage.yaml")" "$volume" 'CSI handle'
assert_equal "$(yq -r 'select(.kind == "PersistentVolume") | .spec.persistentVolumeReclaimPolicy' "$app/restored-storage.yaml")" Retain 'PV reclaim policy'
assert_equal "$(yq -r 'select(.kind == "PersistentVolume") | .spec.claimRef.namespace + "/" + .spec.claimRef.name' "$app/restored-storage.yaml")" "aiostreams/$claim" 'PV reservation'
assert_equal "$(yq -r 'select(.kind == "PersistentVolumeClaim") | .spec.volumeName' "$app/restored-storage.yaml")" "$volume" 'PVC prebinding'
assert_equal "$(yq -r 'select(.kind == "PersistentVolumeClaim") | .spec.storageClassName' "$app/restored-storage.yaml")" '' 'PVC storage class'
kubectl kustomize "$app" | yq -o=json -I=0 'select(.kind == "PersistentVolume" or .kind == "PersistentVolumeClaim")' | jq -s -e 'length == 2' >/dev/null
printf 'PASS: AIOStreams restored storage is explicitly prebound and retained\n'
