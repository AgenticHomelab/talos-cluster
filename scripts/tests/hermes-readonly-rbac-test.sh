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
assert {x["kind"] for x in objects} == {"ClusterRole", "ClusterRoleBinding", "Role", "RoleBinding"}
assert len(objects) == 6
cluster_role = next(x for x in objects if x["kind"] == "ClusterRole")
cluster_binding = next(x for x in objects if x["kind"] == "ClusterRoleBinding")
snapshot_role = next(
    x for x in objects if x["kind"] == "Role" and x["metadata"].get("name") == "hermes-readonly-longhorn-snapshots"
)
snapshot_binding = next(
    x for x in objects if x["kind"] == "RoleBinding" and x["metadata"].get("name") == "hermes-readonly-longhorn-snapshots"
)
backuptarget_role = next(
    x for x in objects if x["kind"] == "Role" and x["metadata"].get("name") == "hermes-readonly-longhorn-backuptargets"
)
backuptarget_binding = next(
    x for x in objects if x["kind"] == "RoleBinding" and x["metadata"].get("name") == "hermes-readonly-longhorn-backuptargets"
)
assert cluster_role["metadata"] == {"name": "hermes-readonly"}
assert cluster_binding["metadata"] == {"name": "hermes-readonly"}
assert cluster_binding["roleRef"] == {
    "apiGroup": "rbac.authorization.k8s.io",
    "kind": "ClusterRole",
    "name": "hermes-readonly",
}
assert cluster_binding["subjects"] == [
    {"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "hermes-readonly"}
]
assert snapshot_role["apiVersion"] == "rbac.authorization.k8s.io/v1"
assert snapshot_role["metadata"] == {
    "name": "hermes-readonly-longhorn-snapshots",
    "namespace": "longhorn-system",
}
assert snapshot_role["rules"] == [{
    "apiGroups": ["longhorn.io"],
    "resources": ["snapshots"],
    "verbs": ["list"],
}]
assert snapshot_binding["metadata"] == {
    "name": "hermes-readonly-longhorn-snapshots",
    "namespace": "longhorn-system",
}
assert snapshot_binding["roleRef"] == {
    "apiGroup": "rbac.authorization.k8s.io",
    "kind": "Role",
    "name": "hermes-readonly-longhorn-snapshots",
}
assert snapshot_binding["subjects"] == [
    {"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "hermes-readonly"}
]
assert backuptarget_role["apiVersion"] == "rbac.authorization.k8s.io/v1"
assert backuptarget_role["metadata"] == {
    "name": "hermes-readonly-longhorn-backuptargets",
    "namespace": "longhorn-system",
}
assert backuptarget_role["rules"] == [{
    "apiGroups": ["longhorn.io"],
    "resources": ["backuptargets"],
    "verbs": ["list"],
}]
assert backuptarget_binding["metadata"] == {
    "name": "hermes-readonly-longhorn-backuptargets",
    "namespace": "longhorn-system",
}
assert backuptarget_binding["roleRef"] == {
    "apiGroup": "rbac.authorization.k8s.io",
    "kind": "Role",
    "name": "hermes-readonly-longhorn-backuptargets",
}
assert backuptarget_binding["subjects"] == [
    {"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "hermes-readonly"}
]
base = {"get", "list"}
expected = {
    "": {"nodes": base, "namespaces": base, "pods": base, "services": base},
    "apps": {"deployments": base, "daemonsets": base, "statefulsets": base, "replicasets": base},
    "batch": {"jobs": base, "cronjobs": base},
    "kustomize.toolkit.fluxcd.io": {"kustomizations": base},
    "helm.toolkit.fluxcd.io": {"helmreleases": base},
    "source.toolkit.fluxcd.io": {"gitrepositories": base, "ocirepositories": base, "helmrepositories": base, "helmcharts": base},
    "fluxcd.controlplane.io": {"fluxinstances": base},
    "metrics.k8s.io": {"nodes": base, "pods": base},
    "postgresql.cnpg.io": {"backups": base, "clusters": base, "databases": base, "poolers": base, "scheduledbackups": base},
    "longhorn.io": {"backups": base, "backupvolumes": base, "engineimages": base, "engines": base, "instancemanagers": base, "nodes": base, "recurringjobs": base, "replicas": base, "settings": base, "volumes": base},
    "networking.k8s.io": {"ingresses": {"list"}},
}
flux_crd_names = {
    "gitrepositories.source.toolkit.fluxcd.io",
    "kustomizations.kustomize.toolkit.fluxcd.io",
    "helmreleases.helm.toolkit.fluxcd.io",
}
permissions = set()
seen_groups = set()
crd_rules = []
for rule in cluster_role["rules"]:
    assert len(rule["apiGroups"]) == 1
    group = rule["apiGroups"][0]
    if group == "apiextensions.k8s.io":
        assert set(rule) == {"apiGroups", "resources", "resourceNames", "verbs"}
        assert set(rule["resources"]) == {"customresourcedefinitions"}
        assert set(rule["resourceNames"]) == flux_crd_names
        assert set(rule["verbs"]) == {"get"}
        crd_rules.append(rule)
        continue
    assert set(rule) == {"apiGroups", "resources", "verbs"}
    assert group in expected and group not in seen_groups
    seen_groups.add(group)
    observed = {resource: set(rule["verbs"]) for resource in rule["resources"]}
    assert observed == expected[group]
    for resource, verbs in observed.items():
        permissions.update((group, resource, verb) for verb in verbs)
assert len(crd_rules) == 1
assert seen_groups == set(expected)
assert all(resource not in {"secrets", "configmaps", "events", "pods/log", "pods/exec"}
           for _, resource, _ in permissions)
assert all(verb not in {"watch", "create", "update", "patch", "delete"}
           for _, _, verb in permissions)
assert not any(item["kind"] in {"Role", "RoleBinding"} and item["metadata"].get("namespace") != "longhorn-system" for item in objects)
print("PASS: existing allow/deny policy preserved; snapshot and BackupTarget lists are namespace-scoped; ingress list and three named Flux CRD gets only")
'
