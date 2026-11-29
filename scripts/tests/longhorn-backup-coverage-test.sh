#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
app_dir="$repo_root/kubernetes/infrastructure/longhorn/app"
recurring_jobs="$app_dir/recurringjobs.yaml"

# Keep these CRs under the existing Longhorn Flux Kustomization. Moving them
# to another pruning owner risks deleting live schedules during handover.
yq -e '.resources | contains(["recurringjobs.yaml"])' "$app_dir/kustomization.yaml" >/dev/null
test -f "$recurring_jobs"
test ! -e "$repo_root/kubernetes/infrastructure/longhorn/config-ks.yaml"

for task in backup snapshot filesystem-trim; do
  yq -e "select(.kind == \"RecurringJob\" and .spec.task == \"$task\") | (.spec.groups | contains([\"default\"]))" "$recurring_jobs" >/dev/null
done

# CNPG Barman backups do not replace the independent Longhorn backup,
# snapshot, and trim jobs in the default recurring-job group.
for manifest in \
  "$repo_root/kubernetes/infrastructure/authentik/app/postgres-cluster.yaml" \
  "$repo_root/kubernetes/applications/matrix/app/postgres-cluster.yaml" \
  "$repo_root/kubernetes/applications/immich/app/postgres-cluster.yaml"; do
  if yq -e 'select(.kind == "Cluster") | .spec.inheritedMetadata.labels."recurring-job-group.longhorn.io/default" == "disabled"' "$manifest" >/dev/null 2>&1; then
    echo "CNPG cluster disables the default Longhorn recurring-job group: ${manifest#$repo_root/}" >&2
    exit 1
  fi
done

printf '%s\n' 'PASS: Longhorn schedules retain their existing Flux owner and CNPG PVCs retain default recurring-job coverage.'
