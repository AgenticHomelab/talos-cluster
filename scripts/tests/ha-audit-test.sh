#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
audit="$repo_root/scripts/ha-audit.sh"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

cat >"$tmpdir/invalid-class.yaml" <<'EOF'
apiVersion: homelab.example/v1alpha1
kind: AvailabilityPolicy
services:
  - name: example
    class: magic
    recoveryBudgetSeconds: 5
    probe:
      type: https
      target: https://example.invalid/health
EOF

if "$audit" --policy "$tmpdir/invalid-class.yaml" --policy-only >"$tmpdir/stdout" 2>"$tmpdir/stderr"; then
  echo "expected an unknown availability class to fail validation" >&2
  exit 1
fi

grep -Fq "unsupported class 'magic' for service 'example'" "$tmpdir/stderr"

echo "PASS: availability policy rejects unknown service classes"

cat >"$tmpdir/incomplete-seamless.yaml" <<'EOF'
apiVersion: homelab.example/v1alpha1
kind: AvailabilityPolicy
services:
  - name: example
    class: seamless
    recoveryBudgetSeconds: 5
    probe:
      type: https
      target: https://example.invalid/health
EOF

if "$audit" --policy "$tmpdir/incomplete-seamless.yaml" --policy-only >"$tmpdir/stdout" 2>"$tmpdir/stderr"; then
  echo "expected an incomplete seamless service to fail validation" >&2
  exit 1
fi

grep -Fq "seamless service 'example' must declare a supported replicated workload and deployment PDB" "$tmpdir/stderr"

echo "PASS: seamless services require an auditable replicated workload"

cat >"$tmpdir/missing-fields.yaml" <<'EOF'
apiVersion: homelab.example/v1alpha1
kind: AvailabilityPolicy
services:
  - name: example
    class: management
    recoveryBudgetSeconds: 300
    probe:
      type: workload
EOF

if "$audit" --policy "$tmpdir/missing-fields.yaml" --policy-only >"$tmpdir/stdout" 2>"$tmpdir/stderr"; then
  echo "expected a service with missing required fields to fail validation" >&2
  exit 1
fi

grep -Fq "service 'example' is missing required policy fields" "$tmpdir/stderr"

echo 'PASS: availability policy still reports selected services missing required fields'

cat >"$tmpdir/invalid-kind.yaml" <<'EOF'
apiVersion: homelab.example/v1alpha1
kind: AvailabilityPolicy
services:
  - name: example
    class: management
    recoveryBudgetSeconds: 300
    workload:
      kind: statefulset
      namespace: example
      name: example
    probe:
      type: workload
      target: example/example
EOF

if "$audit" --policy "$tmpdir/invalid-kind.yaml" --policy-only >"$tmpdir/stdout" 2>"$tmpdir/stderr"; then
  echo "expected an unsupported workload kind to fail validation" >&2
  exit 1
fi

grep -Fq "unsupported workload kind 'statefulset' for service 'example'" "$tmpdir/stderr"

echo "PASS: availability policy rejects unsupported workload kinds"

# Exercise the real audit with an entirely synthetic kubectl. Missing container
# status must not contribute to the distinct-node readiness count.
# Freeze backup timestamps before the audit captures its current time. Generating
# them during API reads can otherwise cross a second and look like future backups.
HA_AUDIT_FIXTURE_EPOCH="$(date +%s)"
export HA_AUDIT_FIXTURE_EPOCH
mkdir "$tmpdir/bin"
cat > "$tmpdir/bin/kubectl" <<'PY'
#!/usr/bin/env python3
import datetime
import json
import os
import sys
args = ' '.join(sys.argv[1:])
case = os.environ.get('VOLUME_CASE')
keep = json.loads(os.environ.get('RETAINED', '[]'))
ready = {'type': 'Ready', 'status': 'True'}
cluster = {'spec': {'instances': 3}, 'status': {'readyInstances': 3,
    'phase': 'Cluster in healthy state', 'conditions': [{'type': 'ContinuousArchiving', 'status': 'True'}]}}
if 'api-resources' in args:
    print('clusters.postgresql.cnpg.io')
    sys.exit(0)
if 'get nodes ' in args:
    data = {'items': [{'metadata': {'name': str(n)}, 'status': {'conditions': [ready]}} for n in range(3)]}
elif 'get daemonset ' in args:
    data = {'spec': {'selector': {'matchLabels': {'app': 'fixture'}}},
            'status': {'desiredNumberScheduled': 3, 'numberReady': 3}}
elif 'get deployment ' in args:
    spread = {'topologyKey': 'kubernetes.io/hostname', 'whenUnsatisfiable': 'DoNotSchedule'}
    data = {'spec': {'replicas': 3, 'selector': {'matchLabels': {'app': 'fixture'}},
                     'template': {'spec': {'topologySpreadConstraints': [spread]}}},
            'status': {'readyReplicas': 3}}
elif 'get poddisruptionbudget.policy ' in args:
    data = {'spec': {'minAvailable': 1, 'selector': {'matchLabels': {'app': 'fixture'}}},
            'status': {'disruptionsAllowed': 1}}
elif 'get pods ' in args:
    status = {'phase': 'Running', 'conditions': [ready], 'containerStatuses': [{'ready': True}]}
    if os.environ.get('POD_STATUS') == 'missing':
        del status['containerStatuses']
    if os.environ.get('POD_STATUS') == 'unready':
        status['containerStatuses'][0]['ready'] = False
    data = {'items': [{'spec': {'nodeName': str(n)}, 'status': status} for n in range(3)]}
elif 'get clusters.postgresql.cnpg.io -A' in args:
    data = {'items': [cluster]}
elif 'get cluster.postgresql.cnpg.io' in args or 'get clusters.postgresql.cnpg.io' in args:
    data = cluster
    for namespace in ('matrix', 'immich'):
        if f'-n {namespace} ' in args and os.environ.get(f'{namespace.upper()}_BACKUP') == 'archive-failed':
            data['status']['conditions'][0]['status'] = 'False'
elif 'get objectstore.' in args:
    namespace = sys.argv[sys.argv.index('-n') + 1]
    name = f'{namespace}-postgres'
    timestamp = datetime.datetime.fromtimestamp(
        int(os.environ['HA_AUDIT_FIXTURE_EPOCH']), datetime.timezone.utc)
    if os.environ.get(f'{namespace.upper()}_BACKUP') == 'stale':
        timestamp -= datetime.timedelta(hours=27)
    data = {'status': {'serverRecoveryWindow': {name: {
        'lastSuccessfulBackupTime': timestamp.isoformat()}}}}
elif 'get nodes.longhorn.io' in args:
    data = {'items': [{'spec': {'allowScheduling': True}, 'status': {'conditions': [ready]}} for n in range(3)]}
elif 'get storageclass longhorn ' in args:
    data = {'parameters': {'numberOfReplicas': '3'}}
elif 'get replicas.longhorn.io' in args:
    nodes = ['a', 'b', 'b' if case == 'colocated' else 'c']
    volume = os.environ['RETIRED'] if case == 'retired' else 'active'
    data = {'items': [{'spec': {'volumeName': volume, 'nodeID': node}} for node in nodes]}
elif 'get volumes.longhorn.io' in args:
    if case == 'api-error':
        sys.exit(1)
    active = {'metadata': {'name': 'active'}, 'spec': {'numberOfReplicas': 3},
              'status': {'state': 'attached', 'robustness': 'healthy'}}
    items = [active]
    for r in keep:
        bound = r['binding'] == 'Bound'
        items.append({'metadata': {'name': r['name'], 'uid': r['uid']},
                      'spec': {'nodeID': '', 'migrationNodeID': ''},
                      'status': {'state': 'detached', 'robustness': 'unknown',
                                 'currentNodeID': '', 'restoreRequired': False,
                                 'kubernetesStatus': {'pvName': r['name'] if bound else '',
                                    'pvStatus': 'Bound' if bound else '',
                                    'namespace': r.get('namespace'), 'pvcName': r.get('claim')}}})
    if case == 'empty': items.clear()
    if case == 'missing': items.pop()
    if case == 'uid': items[1]['metadata']['uid'] = keep[1]['uid']
    if case == 'deleting': items[2]['metadata']['deletionTimestamp'] = 'today'
    if case == 'reattached': items[3]['status']['state'] = 'attached'
    if case == 'ticket': items[2]['spec']['nodeID'] = 'a'
    if case == 'retained-degraded': items[2]['status']['robustness'] = 'degraded'
    if case == 'active-degraded': active['status']['robustness'] = 'degraded'
    if case == 'unexpected-detached':
        items.append({'metadata': {'name': 'undocumented'}, 'status': {'state': 'detached', 'robustness': 'unknown'}})
    if case == 'retired':
        active['metadata']['name'] = os.environ['RETIRED']
    data = {'items': items}
elif 'get pv ' in args or 'get pvc ' in args:
    pvs, claims = [], []
    for r in keep:
        if r['binding'] == 'None':
            if case == 'alias':
                pvs.append({'metadata': {'name': 'alias'}, 'spec': {'csi': {'volumeHandle': r['name']}}})
            continue
        claim = {'name': r['claim'], 'namespace': r['namespace'], 'uid': r['name'][4:]}
        pvs.append({'metadata': {'name': r['name'], 'uid': r['pvUID']}, 'status': {'phase': 'Bound'},
                    'spec': {'csi': {'driver': 'driver.longhorn.io', 'volumeHandle': r['name']},
                             'persistentVolumeReclaimPolicy': 'Retain', 'claimRef': claim}})
        claims.append({'metadata': dict(claim), 'status': {'phase': 'Bound'}, 'spec': {'volumeName': r['name']}})
    if case == 'delete': pvs[0]['spec']['persistentVolumeReclaimPolicy'] = 'Delete'
    if case == 'pv-uid': pvs[0]['metadata']['uid'] = 'replacement'
    if case == 'driver': pvs[0]['spec']['csi']['driver'] = 'other'
    if case == 'handle': pvs[1]['spec']['csi']['volumeHandle'] = 'other'
    if case == 'released': pvs[0]['status']['phase'] = 'Released'
    if case == 'claim-ref': pvs[0]['spec']['claimRef']['uid'] = 'replacement'
    if case == 'claim-uid': claims[0]['metadata']['uid'] = 'replacement'
    if case == 'lost': claims[0]['status']['phase'] = 'Lost'
    data = {'items': pvs if 'get pv ' in args else claims}
else:
    # Unused report tables.
    data = {'items': []}
print(json.dumps(data))
PY
chmod +x "$tmpdir/bin/kubectl"
cat > "$tmpdir/ready-policy.yaml" <<'YAML'
services:
  - name: fixture
    class: seamless
    recoveryBudgetSeconds: 10
    workload: {kind: daemonset, namespace: fixture, name: fixture, minReplicas: 3}
    probe: {type: workload, target: fixture/fixture}
YAML
if ! "$audit" --policy "$tmpdir/ready-policy.yaml" --policy-only >"$tmpdir/stdout" 2>"$tmpdir/stderr"; then
  cat "$tmpdir/stderr" >&2
  echo "expected a complete policy to pass when no invalid service is selected" >&2
  exit 1
fi
grep -Fq 'PASS: availability policy is valid:' "$tmpdir/stdout"
echo 'PASS: empty invalid-service selection does not reject a complete availability policy'
if ! PATH="$tmpdir/bin:$PATH" "$audit" --policy "$tmpdir/ready-policy.yaml" > "$tmpdir/audit.log"; then
  cat "$tmpdir/audit.log" >&2
  exit 1
fi
for status in missing unready; do
  if POD_STATUS="$status" PATH="$tmpdir/bin:$PATH" "$audit" --policy "$tmpdir/ready-policy.yaml" > "$tmpdir/audit.log" 2>&1; then
    echo "audit accepted $status container readiness" >&2
    exit 1
  fi
done
echo 'PASS: HA audit does not count missing or unready container statuses as ready nodes'

# Matrix can still serve /versions while MAS and database writes are broken.
# Healthy Authentik backups must not mask a Matrix archive/backup failure.
for failure in archive-failed stale; do
  if MATRIX_BACKUP="$failure" PATH="$tmpdir/bin:$PATH" "$audit" --policy "$tmpdir/ready-policy.yaml" > "$tmpdir/audit.log" 2>&1; then
    echo "audit accepted Matrix backup failure: $failure" >&2
    exit 1
  fi
done
echo 'PASS: HA audit rejects Matrix archive failures and stale backups independently of Authentik'

# Healthy Authentik and Matrix backups must not mask an Immich backup failure.
for failure in archive-failed stale; do
  if IMMICH_BACKUP="$failure" PATH="$tmpdir/bin:$PATH" "$audit" --policy "$tmpdir/ready-policy.yaml" > "$tmpdir/audit.log" 2>&1; then
    echo "audit accepted Immich backup failure: $failure" >&2
    exit 1
  else
    [[ $? == 1 ]]
  fi
  grep -Eq '^FAIL: .*immich-postgres' "$tmpdir/audit.log"
done
echo 'PASS: HA audit rejects Immich archive failures and stale backups'

fixture="$repo_root/scripts/tests/fixtures/availability-policy.yaml"
PATH="$tmpdir/bin:$PATH" "$audit" --policy "$fixture" > "$tmpdir/audit.log" 2>&1
grep -q '^PASS: immich-postgres class=' "$tmpdir/audit.log"
grep -q '^PASS: immich class=' "$tmpdir/audit.log"
yq -o=json '.services' "$fixture" | jq -e '
  (map(.name) | contains(["immich", "immich-postgres", "truenas-csi-nodes", "truenas-csi-controller"]))
  and all(.[]; .workload.namespace != "nfs-csi")
' >/dev/null

# Use synthetic identifiers for a restore base and two bound volumes.
export RETIRED=pvc-00000000-0000-0000-0000-000000000099
export RETAINED
RETAINED="$(jq -cn '
  def id: "00000000-0000-0000-0000-" + (tostring | ("000000000000" + .)[-12:]);
  [{name:"restore-base", uid:(1|id), binding:"None"}] +
  [range(2;4) | {name:("pvc-" + (.|id)), uid:(.+10|id), binding:"Bound",
    pvUID:(.+20|id), namespace:"fixture", claim:("test-" + tostring)}]
')"
yq '.retainedLonghornVolumes = env(RETAINED) | .retiredLonghornVolumes = [strenv(RETIRED)]' \
  "$tmpdir/ready-policy.yaml" > "$tmpdir/retained.yaml"
run_inventory() {
  PATH="$tmpdir/bin:$PATH" VOLUME_CASE="$1" "$audit" --policy "$tmpdir/retained.yaml" > "$tmpdir/audit.log" 2>&1
}
run_inventory valid
[[ "$(grep -c '^RETAINED' "$tmpdir/audit.log")" == "$(jq length <<<"$RETAINED")" ]]
for failure in api-error empty missing uid deleting reattached ticket retained-degraded \
    active-degraded unexpected-detached retired colocated alias delete pv-uid driver handle \
    released claim-ref claim-uid lost; do
  if run_inventory "$failure"; then
    echo "audit accepted volume failure: $failure" >&2
    exit 1
  else
    [[ $? == 1 ]]
  fi
  grep -q 'Longhorn volume replica placement' "$tmpdir/audit.log"
done

for change in '.retainedLonghornVolumes[0].name = "*"' \
    '.retainedLonghornVolumes[2].uid = .retainedLonghornVolumes[1].uid' \
    'del(.retainedLonghornVolumes[1].pvUID)' \
    '.retainedLonghornVolumes += [.retainedLonghornVolumes[0]]' \
    '.retiredLonghornVolumes = [.retainedLonghornVolumes[1].name]'; do
  yq "$change" "$tmpdir/retained.yaml" > "$tmpdir/bad.yaml"
  if "$audit" --policy-only --policy "$tmpdir/bad.yaml" > "$tmpdir/audit.log" 2>&1; then
    echo "audit allowed invalid inventory" >&2
    exit 1
  fi
done
echo 'PASS: retained identities, bindings, read failures and active placement enforced'
