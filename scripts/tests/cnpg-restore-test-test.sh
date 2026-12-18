#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
runner=./scripts/cnpg-restore-test.sh
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export PATH="$work:$PATH" work
cat > "$work/kubectl" <<'PY'
#!/usr/bin/env python3
import json
import os
import sys
from pathlib import Path

args = sys.argv[1:]
work = Path(os.environ["work"])
target = os.environ["TARGET"]
ns = "immich-restore-test" if target == "immich" else target
source = target + "-postgres"
restore = source + "-restore-test"
cluster = "cluster.postgresql.cnpg.io"
state = work / (restore + ".json")
phase = "Cluster in healthy state"
with (work / "calls").open("a") as out:
    print(*args, file=out)
if args == ["-n", target, "get", cluster, source, "-o", "json"]:
    print(json.dumps({"status": {"phase": phase, "readyInstances": 3}}))
elif args == ["-n", ns, "get", cluster, restore, "--ignore-not-found", "-o", "name"]:
    if state.exists():
        print(restore)
elif target == "immich" and args == ["-n", ns, "get", "objectstores.barmancloud.cnpg.io",
                                     "immich-postgres-restore-source", "-o", "name"]:
    print("immich-postgres-restore-source")
elif args == ["-n", target, "get", "backups.postgresql.cnpg.io", "-o", "json"]:
    def backup(day, cluster_name, phase):
        return {"spec": {"cluster": {"name": cluster_name}},
                "status": {"backupId": f"2026020{day}T010000", "phase": phase,
                           "stoppedAt": f"2026-02-0{day}T01:05:00Z"}}
    print(json.dumps({"items": [] if os.getenv("EMPTY") else [
        backup(2, source, "completed"), backup(1, source, "completed"),
        backup(3, source, "failed"), backup(4, "other", "completed")]}))
elif args == ["-n", ns, "create", "-f", "-"]:
    obj = json.load(sys.stdin)
    assert obj["metadata"]["name"] == restore and obj["metadata"]["namespace"] == ns
    spec = obj["spec"]
    assert spec["instances"] == 1 and "plugins" not in spec and "backup" not in spec
    assert spec["bootstrap"]["recovery"]["recoveryTarget"] == {"backupID": "20260202T010000"}
    assert spec["externalClusters"][0]["plugin"]["parameters"]["serverName"] == source
    obj["metadata"]["creationTimestamp"] = "2026-02-03T00:00:00Z"
    obj["status"] = {"phase": phase, "readyInstances": 1, "currentPrimary": restore + "-1",
                     "conditions": [{"type": "Ready", "status": "True", "lastTransitionTime": "2026-02-03T00:02:00Z"}]}
    state.write_text(json.dumps(obj))
elif args == ["-n", ns, "get", cluster, restore, "-o", "json"]:
    obj = json.loads(state.read_text())
    if os.getenv("WRONG_PRIMARY"):
        obj["status"]["currentPrimary"] = source + "-1"
    if os.getenv("WRONG_ID"):
        obj["spec"]["bootstrap"]["recovery"]["recoveryTarget"]["backupID"] = "20260201T010000"
    if os.getenv("WRONG_LABEL"):
        obj["metadata"]["labels"] = {}
    print(json.dumps(obj))
elif args[:3] == ["-n", ns, "exec"]:
    db, first, second = {
        "authentik": ("authentik", "django_migrations", "authentik_core_user"),
        "matrix": ("synapse", "users", "events"),
        "immich": ("immich", "asset", '"user"'),
    }[target]
    assert args[3:] == ["-i", restore + "-1", "-c", "postgres", "--", "psql", "-XAt", "--set=ON_ERROR_STOP=1", "-d", db]
    sql = sys.stdin.read().splitlines()
    assert sql[0] == "BEGIN READ ONLY;" and sql[-1] == "ROLLBACK;"
    assert len(sql) == 6 and all(q.startswith("SELECT ") for q in sql[1:-1])
    assert [f"SELECT to_regclass('public.{table}') IS NOT NULL;" for table in (first, second)] == sql[3:5]
    print("BEGIN", db, "t", "t", "f" if os.getenv("BAD_SQL") else "t", "ROLLBACK", sep="\n")
elif args == ["-n", ns, "delete", cluster, restore, "--wait=true"]:
    state.unlink()
elif args == ["-n", ns, "get", "pvc,pod,job", "-l", "cnpg.io/cluster=" + restore, "-o", "name"]:
    if os.getenv("READ_ERROR"):
        sys.exit(1)
else:
    raise AssertionError(args)
PY
chmod +x "$work/kubectl"
reject() {
  local expected="$1" rc=0
  shift
  "$runner" "$@" >/dev/null 2>&1 || rc=$?
  [[ "$rc" == "$expected" ]] || { echo "Expected exit $expected, got $rc for $*" >&2; exit 1; }
}
export TARGET=authentik
reject 2 --target invalid --apply --evidence-dir "$work"
reject 2 --cleanup
reject 2 --target matrix --cleanup --approve-cleanup authentik-postgres-restore-test
reject 2 --target immich --target matrix --verify
reject 2 --apply --cleanup
[[ ! -e "$work/calls" ]]

for TARGET in authentik matrix immich; do
  category=applications
  [[ "$TARGET" != authentik ]] || category=infrastructure
  dir="kubernetes/$category/$TARGET"
  # Exercise real templates without reaching a Kubernetes client.
  diff -u <(yq -o=json '.spec' "$dir/app/postgres-cluster.yaml" | jq -S '[.imageName,.storage,.postgresql.extensions,.postgresql.shared_preload_libraries]') \
    <(yq -o=json '.spec' "$dir/restore-test/cluster.yaml" | jq -S '[.imageName,.storage,.postgresql.extensions,.postgresql.shared_preload_libraries]')
  if grep -q 'restore-test' "$dir/kustomization.yaml" "$dir/app/kustomization.yaml"; then exit 1; fi
  args=(--target "$TARGET" --evidence-dir "$work/$TARGET")
  EMPTY=1 reject 1 "${args[@]}" --apply
  if [[ "$TARGET" == authentik ]]; then
    "$runner" --apply --evidence-dir "$work/$TARGET"
  else
    "$runner" "${args[@]}" --apply
  fi
  reject 1 "${args[@]}" --apply
  WRONG_PRIMARY=1 reject 1 "${args[@]}" --verify
  WRONG_ID=1 reject 1 "${args[@]}" --verify
  if [[ "$TARGET" != authentik ]]; then
    reject 1 --target "$TARGET" --verify --evidence-dir "$work/authentik"
  fi
  if grep -q ' exec ' "$work/calls"; then echo 'Unsafe SQL target' >&2; exit 1; fi
  BAD_SQL=1 reject 1 "${args[@]}" --verify
  "$runner" "${args[@]}" --verify
  jq -e --arg source "$TARGET-postgres" '
    .sourceCluster == $source and .state == "verified" and .recoveryElapsedSeconds == 120
    and .backupId == "20260202T010000" and all(.checks[]; . == true)
  ' "$work/$TARGET/cnpg-restore-evidence.json" >/dev/null
  cleanup=(--target "$TARGET" --cleanup --approve-cleanup "$TARGET-postgres-restore-test")
  WRONG_LABEL=1 reject 1 "${cleanup[@]}"
  "$runner" "${cleanup[@]}"
  : > "$work/calls"
done
"$runner" --target immich --apply --evidence-dir "$work/retry"
READ_ERROR=1 reject 1 "${cleanup[@]}"
echo 'PASS: isolated CNPG targets, pinned backup evidence, read-only SQL and scoped cleanup'
