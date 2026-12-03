#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
kubectl kustomize kubernetes/infrastructure/hermes-admin/app | yq -o=json -I=0 '.' | python3 -c '
import json,sys
objects=[json.loads(line) for line in sys.stdin if line.strip()]
assert len(objects)==2
role=next(x for x in objects if x["kind"]=="ClusterRole")
binding=next(x for x in objects if x["kind"]=="ClusterRoleBinding")
assert role["metadata"]=={"name":"hermes-maintenance"}
assert binding["kind"]=="ClusterRoleBinding"
assert binding["metadata"]=={"name":"hermes-admin-maintenance"}
assert binding["roleRef"]=={"apiGroup":"rbac.authorization.k8s.io","kind":"ClusterRole","name":"hermes-maintenance"}
assert binding["subjects"]==[{"apiGroup":"rbac.authorization.k8s.io","kind":"Group","name":"hermes-admin"}]
expected = {
    ("", "events", "get"), ("", "events", "list"),
    ("events.k8s.io", "events", "get"), ("events.k8s.io", "events", "list"),
    ("", "persistentvolumes", "get"), ("", "persistentvolumes", "list"),
    ("", "persistentvolumeclaims", "get"), ("", "persistentvolumeclaims", "list"),
    ("storage.k8s.io", "storageclasses", "get"), ("storage.k8s.io", "storageclasses", "list"),
    ("storage.k8s.io", "volumeattachments", "get"), ("storage.k8s.io", "volumeattachments", "list"),
    ("external-secrets.io", "clustersecretstores", "get"), ("external-secrets.io", "clustersecretstores", "list"),
    ("external-secrets.io", "externalsecrets", "get"), ("external-secrets.io", "externalsecrets", "list"),
    ("", "pods", "delete"),
    ("", "pods/log", "get"),
    ("", "pods/exec", "create"),
    ("", "pods/portforward", "create"),
    ("apps", "daemonsets", "patch"), ("apps", "daemonsets", "update"),
    ("apps", "deployments", "patch"), ("apps", "deployments", "update"),
    ("apps", "statefulsets", "patch"), ("apps", "statefulsets", "update"),
    ("kustomize.toolkit.fluxcd.io", "kustomizations", "patch"),
    ("helm.toolkit.fluxcd.io", "helmreleases", "patch"),
    ("postgresql.cnpg.io", "clusters", "patch"),
    ("postgresql.cnpg.io", "clusters", "update"),
}
permissions=set()
for rule in role["rules"]:
    assert set(rule)=={"apiGroups","resources","verbs"}
    assert len(rule["apiGroups"])==1
    group=rule["apiGroups"][0]
    permissions.update((group, resource, verb) for resource in rule["resources"] for verb in rule["verbs"])
assert permissions==expected
assert not any(group in {"rbac.authorization.k8s.io", "authorization.k8s.io"} for group,_,_ in permissions)
assert not any(resource in {"secrets", "roles", "rolebindings", "serviceaccounts/token", "namespaces"} for _,resource,_ in permissions)
assert not any(resource in {"persistentvolumes", "persistentvolumeclaims"} and verb not in {"get", "list"} for _,resource,verb in permissions)
assert all(resource != "*" and verb != "*" for _,resource,verb in permissions)
print("PASS: cluster-wide native maintenance role retains workload, Event and pod-log diagnostics without direct Secret/RBAC/token/destructive storage/namespace access")
'
