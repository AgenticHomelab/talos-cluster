#!/usr/bin/env bash
set -euo pipefail
umask 077

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
target=
mode=
evidence_dir=
approval=

usage() {
  cat <<'EOF'
Usage: cnpg-restore-test.sh [--target authentik|matrix|immich] MODE
  --apply --evidence-dir PATH
  --verify --evidence-dir PATH
  --cleanup --approve-cleanup TARGET-postgres-restore-test

The default target is authentik. Apply and cleanup require explicit approval.
Verification uses read-only SQL on the isolated restore. Immich requires a
separate restore namespace and read-only source ObjectStore. See docs/cnpg-restore-test.md.
EOF
}

while (($#)); do
  case "$1" in
    --apply|--verify|--cleanup)
      [[ -z "$mode" ]] || { usage >&2; exit 2; }
      mode="${1#--}"; shift ;;
    --target|--evidence-dir|--approve-cleanup)
      [[ -n "${2:-}" && "$2" != --* ]] || { usage >&2; exit 2; }
      case "$1" in
        --target) [[ -z "$target" ]] || exit 2; target="$2" ;;
        --evidence-dir) evidence_dir="$2" ;;
        --approve-cleanup) approval="$2" ;;
      esac
      shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

target="${target:-authentik}"
namespace="$target"
production_cluster="$target-postgres"
restore_cluster="$production_cluster-restore-test"
object_store="$production_cluster-backups"
category=applications
case "$target" in
  authentik)
    category=infrastructure
    database=authentik
    tables=(public.django_migrations public.authentik_core_user)
    checks=(djangoMigrationsTable authentikUserTable) ;;
  matrix)
    database=synapse
    tables=(public.users public.events)
    checks=(synapseUsersTable synapseEventsTable) ;;
  immich)
    namespace=immich-restore-test
    object_store=immich-postgres-restore-source
    database=immich
    tables=(public.asset 'public."user"')
    checks=(immichAssetTable immichUserTable) ;;
  *) usage >&2; exit 2 ;;
esac
manifest="$repo_root/kubernetes/$category/$target/restore-test/cluster.yaml"
evidence_file="$evidence_dir/cnpg-restore-evidence.json"
case "$mode" in
  cleanup)
    [[ "$approval" == "$restore_cluster" ]] || {
      echo "Cleanup requires --approve-cleanup $restore_cluster" >&2
      exit 2
    } ;;
  apply|verify) [[ -n "$evidence_dir" ]] || { usage >&2; exit 2; } ;;
  *) usage >&2; exit 2 ;;
esac

assert_production_healthy() {
  kubectl -n "$target" get cluster.postgresql.cnpg.io "$production_cluster" -o json |
    jq -e '.status.phase == "Cluster in healthy state" and .status.readyInstances == 3' >/dev/null
}

# Check the same identity and recovery-only contract before creation, SQL or deletion.
assert_isolated() {
  jq -e --arg name "$restore_cluster" --arg ns "$namespace" \
    --arg source "$production_cluster" --arg store "$object_store" '
    .kind == "Cluster" and .apiVersion == "postgresql.cnpg.io/v1" and
    .metadata.name == $name and .metadata.namespace == $ns and
    .metadata.labels["restore-purpose"] == "quarterly-restore-test" and
    .spec.instances == 1 and (.spec.plugins // [] | length) == 0 and .spec.backup == null and
    .spec.bootstrap.recovery.source == ($source + "-backup") and
    (.spec.externalClusters | length) == 1 and
    (.spec.externalClusters[0] |
      .name == ($source + "-backup") and .plugin.name == "barman-cloud.cloudnative-pg.io" and
      .plugin.parameters.serverName == $source and .plugin.parameters.barmanObjectName == $store)
  ' >/dev/null
}

assert_production_healthy
case "$mode" in
  apply)
    existing="$(kubectl -n "$namespace" get cluster.postgresql.cnpg.io "$restore_cluster" --ignore-not-found -o name)"
    [[ -z "$existing" ]] || { echo "Refusing to replace an existing restore." >&2; exit 1; }
    if [[ "$target" == immich ]]; then
      kubectl -n "$namespace" get objectstores.barmancloud.cnpg.io "$object_store" -o name >/dev/null
    fi
    backup_record="$(kubectl -n "$target" get backups.postgresql.cnpg.io -o json |
      jq -c --arg cluster "$production_cluster" '
        [.items[] | select(.spec.cluster.name == $cluster and .status.phase == "completed")
         | {id:(.status.backupId // .status.backupID), stopped:.status.stoppedAt}
         | select(.id != null and .stopped != null)] | sort_by(.stopped) | last')"
    backup_id="$(jq -r '.id // empty' <<<"$backup_record")"
    target_time="$(jq -r '.stopped // empty' <<<"$backup_record")"
    [[ "$backup_id" =~ ^[0-9]{8}T[0-9]{6}$ && -n "$target_time" ]] || {
      echo "No completed backup is available for a pinned restore." >&2; exit 1;
    }

    candidate="$(yq -o=json '.' "$manifest" |
      jq --arg id "$backup_id" '.spec.bootstrap.recovery.recoveryTarget = {backupID:$id}')"
    assert_isolated <<<"$candidate"
    mkdir -p "$evidence_dir"
    # Preserve the original evidence filename and refuse to overwrite a previous exercise.
    (set -C
     jq -n --arg cluster "$restore_cluster" --arg source "$production_cluster" --arg backupId "$backup_id" \
       --arg backupCompletedAt "$target_time" --arg requestedAt "$(date -u +%FT%TZ)" \
       '{restoreCluster:$cluster,sourceCluster:$source,backupId:$backupId,backupCompletedAt:$backupCompletedAt,
         requestedAt:$requestedAt,state:"requested"}' >"$evidence_file")
    kubectl -n "$namespace" create -f - <<<"$candidate"
    echo "Restore requested. Wait for completion, then run --target $target --verify."
    ;;
  verify)
    [[ -f "$evidence_file" ]] || { echo "Apply-time evidence is required for verification." >&2; exit 1; }
    backup_id="$(jq -er --arg source "$production_cluster" --arg restore "$restore_cluster" '
      select(.sourceCluster == $source and .restoreCluster == $restore and
             (.backupCompletedAt | type == "string" and length > 0)) | .backupId' "$evidence_file")" || {
      echo "Apply-time evidence does not match the selected target." >&2; exit 1;
    }
    [[ "$backup_id" =~ ^[0-9]{8}T[0-9]{6}$ ]] || exit 1
    restore_json="$(kubectl -n "$namespace" get cluster.postgresql.cnpg.io "$restore_cluster" -o json)"
    assert_isolated <<<"$restore_json"
    jq -e --arg id "$backup_id" '
      .spec.bootstrap.recovery.recoveryTarget.backupID == $id and
      .status.phase == "Cluster in healthy state" and .status.readyInstances == 1
    ' <<<"$restore_json" >/dev/null
    primary="$(jq -r '.status.currentPrimary // empty' <<<"$restore_json")"
    [[ "$primary" =~ ^$restore_cluster-[0-9]+$ ]] || {
      echo "Restore-test primary could not be identified safely." >&2; exit 1;
    }

    query_result="$(kubectl -n "$namespace" exec -i "$primary" -c postgres -- \
      psql -XAt --set=ON_ERROR_STOP=1 -d "$database" <<SQL
BEGIN READ ONLY;
SELECT current_database();
SELECT count(*) > 0 FROM pg_namespace WHERE nspname = 'public';
SELECT to_regclass('${tables[0]}') IS NOT NULL;
SELECT to_regclass('${tables[1]}') IS NOT NULL;
ROLLBACK;
SQL
)"
    expected=$'BEGIN\n'"$database"$'\nt\nt\nt\nROLLBACK'
    [[ "$query_result" == "$expected" ]] || { echo "Representative read-only integrity checks failed." >&2; exit 1; }
    restored_at="$(jq -er '[.status.conditions[]? | select(.type == "Ready" and .status == "True")] |
      last | .lastTransitionTime // empty' <<<"$restore_json")"
    created_at="$(jq -er '.metadata.creationTimestamp' <<<"$restore_json")"
    created_epoch="$(date -d "$created_at" +%s)"
    restored_epoch="$(date -d "$restored_at" +%s)"
    ((restored_epoch >= created_epoch)) || exit 1
    jq --arg startedAt "$created_at" --arg completedAt "$restored_at" --arg verifiedAt "$(date -u +%FT%TZ)" \
      --arg first "${checks[0]}" --arg second "${checks[1]}" --arg database "$database" \
      --argjson elapsedSeconds "$((restored_epoch - created_epoch))" \
      '. + {state:"verified",database:$database,restoreStartedAt:$startedAt,restoreCompletedAt:$completedAt,
        verifiedAt:$verifiedAt,recoveryElapsedSeconds:$elapsedSeconds,
        checks:{clusterHealthy:true,databaseName:true,publicSchema:true,($first):true,($second):true,productionHealthy:true}}' \
      "$evidence_file" >"$evidence_file.tmp"
    mv "$evidence_file.tmp" "$evidence_file"
    echo "PASS: isolated restore and representative read-only integrity checks succeeded."
    ;;
  cleanup)
    kubectl -n "$namespace" get cluster.postgresql.cnpg.io "$restore_cluster" -o json | assert_isolated
    kubectl -n "$namespace" delete cluster.postgresql.cnpg.io "$restore_cluster" --wait=true
    for _ in {1..30}; do
      remaining="$(kubectl -n "$namespace" get pvc,pod,job -l "cnpg.io/cluster=$restore_cluster" -o name)"
      if [[ -z "$remaining" ]]; then
        assert_production_healthy
        echo "PASS: restore-test cluster and owned runtime resources were removed."
        exit 0
      fi
      sleep 2
    done
    echo "Cleanup incomplete: restore-test resources remain." >&2
    exit 1
    ;;
esac
