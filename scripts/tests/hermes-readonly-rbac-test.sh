#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"
# Offline policy contract; effective authorization through Omni needs a later
# bounded identity test. No API server or kubeconfig is used here.
kubectl kustomize kubernetes/infrastructure/hermes-readonly/app | yq -o=json -I=0 '.' | python3 -c '
import json
import sys

objects = [json.loads(line) for line in sys.stdin if line.strip()]
assert len(objects) == 2
role = next(x for x in objects if x["kind"] == "ClusterRole")
binding = next(x for x in objects if x["kind"] == "ClusterRoleBinding")
assert role["metadata"] == {"name": "hermes-readonly"}
assert binding["metadata"] == {"name": "hermes-readonly"}
assert binding["roleRef"] == {
    "apiGroup": "rbac.authorization.k8s.io",
    "kind": "ClusterRole",
    "name": "hermes-readonly",
}
assert binding["subjects"] == [
    {"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "hermes-readonly"}
]
expected = {
    "": {"nodes", "namespaces", "pods", "services"},
    "apps": {"deployments", "daemonsets", "statefulsets", "replicasets"},
    "batch": {"jobs", "cronjobs"},
    "kustomize.toolkit.fluxcd.io": {"kustomizations"},
    "helm.toolkit.fluxcd.io": {"helmreleases"},
    "source.toolkit.fluxcd.io": {"gitrepositories", "ocirepositories", "helmrepositories", "helmcharts"},
    "fluxcd.controlplane.io": {"fluxinstances"},
    "metrics.k8s.io": {"nodes", "pods"},
    "postgresql.cnpg.io": {"backups", "clusters", "databases", "poolers", "scheduledbackups"},
    "longhorn.io": {"backups", "backupvolumes", "engineimages", "engines", "instancemanagers", "nodes", "recurringjobs", "replicas", "settings", "volumes"},
}
permissions = set()
seen_groups = set()
for rule in role["rules"]:
    assert set(rule) == {"apiGroups", "resources", "verbs"}
    assert set(rule["verbs"]) == {"get", "list"}
    assert len(rule["apiGroups"]) == 1
    group = rule["apiGroups"][0]
    assert group in expected and group not in seen_groups
    seen_groups.add(group)
    assert set(rule["resources"]) == expected[group]
    for resource in rule["resources"]:
        permissions.update((group, resource, verb) for verb in rule["verbs"])
assert seen_groups == set(expected)
positive = {(g, r, v) for g, resources in expected.items() for r in resources for v in ("get", "list")}
assert permissions == positive
assert all(resource not in {"secrets", "configmaps", "pods/log", "events"}
           for _, resource, _ in permissions)
assert not any(item["kind"] == "RoleBinding" for item in objects)
print("PASS: exact read-only resource allowlist; no Secret, Event, or pod-log access")
'
