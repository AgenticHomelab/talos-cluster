#!/usr/bin/env python3
"""Verify one isolated Longhorn restore. Never query the original claim or pod."""
import argparse
import datetime
import json
import secrets
import signal
import subprocess
import sys
import time
from urllib.parse import parse_qs, urlsplit

IMAGE = "docker.io/library/python:3.14-slim@sha256:03d49e06b761277805c529646a538515c22d7b1e2240fc62b704b0e027a2ae2e"
LH = "longhorn-system"
# Copy the database AND any WAL into bounded memory. SQLite can rebuild SHM
# there, without ignoring committed WAL contents or writing to the mount.
CHECK = """
import os, shutil, sqlite3, stat
try:
    for suffix in ("", "-wal", "-journal"):
        name = "db.sqlite3" + suffix
        try:
            fd = os.open("/source/" + name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except FileNotFoundError:
            if not suffix:
                raise
            continue
        with os.fdopen(fd, "rb") as src, open("/work/" + name, "xb") as dst:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                raise ValueError()
            shutil.copyfileobj(src, dst)
    db = sqlite3.connect("file:/work/db.sqlite3?mode=rw", uri=True)
    db.execute("PRAGMA trusted_schema=OFF")
    db.execute("PRAGMA temp_store=MEMORY")
    db.execute("PRAGMA query_only=ON")
    if db.execute("PRAGMA integrity_check").fetchmany(2) != [("ok",)]:
        raise ValueError()
    required = {"users", "ciphers", "organizations", "attachments", "devices"}
    tables = {r[0] for r in db.execute("SELECT name FROM sqlite_schema WHERE type='table'")}
    if not required <= tables:
        raise ValueError()
    db.close()
except BaseException:
    os._exit(1)
"""


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def latest(items):
    candidates = []
    for item in items:
        s = item.get("status", {})
        if s.get("state") != "Completed":
            continue
        meta = json.loads(s.get("labels", {}).get("KubernetesStatus", "{}"))
        if (meta.get("namespace"), meta.get("pvcName")) != ("vaultwarden", "vaultwarden"):
            continue
        require(meta.get("pvName") == s["volumeName"], "Inconsistent source metadata")
        stamp = datetime.datetime.fromisoformat(s["snapshotCreatedAt"].replace("Z", "+00:00"))
        candidates.append((stamp, item))
    require(candidates, "No completed backup")
    stamp, item = max(candidates, key=lambda pair: pair[0])
    s = item["status"]
    url = urlsplit(s["url"])
    require(url.scheme == "nfs" and url.hostname and not url.username and not url.password
            and not url.fragment and parse_qs(url.query, strict_parsing=True) == {
                "backup": [item["metadata"]["name"]], "volume": [s["volumeName"]]},
            "Unexpected backup URL")
    require(s["progress"] == 100 and not s.get("error") and s["backupTargetName"] == "default"
            and 0 < int(s["volumeSize"]) <= 10 * 1024**3, "Unsafe restore parameters")
    return stamp, s


def pod(ns):
    return {
        "apiVersion": "v1", "kind": "Pod", "metadata": {"name": "check", "namespace": ns},
        "spec": {
            "automountServiceAccountToken": False, "enableServiceLinks": False,
            "restartPolicy": "Never", "activeDeadlineSeconds": 600,
            "securityContext": {"seccompProfile": {"type": "RuntimeDefault"}},
            "volumes": [
                {"name": "source", "persistentVolumeClaim": {"claimName": "copy", "readOnly": True}},
                {"name": "work", "emptyDir": {"medium": "Memory", "sizeLimit": "512Mi"}},
            ],
            "containers": [{
                "name": "sqlite", "image": IMAGE, "command": ["python", "-IBc", CHECK],
                "securityContext": {"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True,
                                    "capabilities": {"drop": ["ALL"]}},
                "resources": {"requests": {"memory": "768Mi", "cpu": "100m"},
                              "limits": {"memory": "1Gi", "cpu": "1"}},
                "volumeMounts": [{"name": "source", "mountPath": "/source", "readOnly": True},
                                 {"name": "work", "mountPath": "/work"}],
            }],
        },
    }


def kubectl(*args, obj=None):
    result = subprocess.run(["kubectl", "--context=omni-talos-home", "--request-timeout=30s", *args],
                            input=json.dumps(obj) if obj else None, capture_output=True,
                            timeout=45, text=True)
    require(result.returncode == 0, "kubectl failed during " + args[0] + " " + args[1])
    if args[0] == "delete":
        return {}
    return json.loads(result.stdout) if result.stdout.strip() else {}


def wait(probe, seconds=600):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if probe():
            return
        time.sleep(4)
    raise RuntimeError("Timed out waiting for isolated resource")


def run():
    stamp, backup = latest(kubectl("get", "backups.longhorn.io", "-n", LH, "-o", "json")["items"])
    ns = "vw-check-" + secrets.token_hex(8)
    print("Snapshot", stamp.isoformat(), "scratch", ns, flush=True)
    owned = []
    size = str(int(backup["volumeSize"]))

    def create(obj):
        uid = kubectl("create", "-f", "-", "-o", "json", obj=obj)["metadata"]["uid"]
        if obj["kind"] in ("Namespace", "StorageClass"):
            owned.append((obj["kind"], uid))

    def get(kind, name, *args):
        return kubectl("get", kind, name, *args, "--ignore-not-found", "-o", "json")

    def finished():
        status = get("pod", "check", "-n", ns).get("status", {})
        require(status.get("phase") != "Failed", "Scratch pod failed")
        if status.get("phase") != "Succeeded":
            return False
        containers = status["containerStatuses"]
        require(len(containers) == 1 and containers[0]["name"] == "sqlite"
                and containers[0]["state"]["terminated"]["exitCode"] == 0, "Unexpected exit")
        return True

    def gone():
        pvs = kubectl("get", "pv", "-o", "json")["items"]
        volumes = kubectl("get", "volumes.longhorn.io", "-n", LH, "-o", "json")["items"]
        return (not any(p["spec"].get("storageClassName") == ns for p in pvs)
                and not any(v["metadata"]["name"] == handle or
                            v["status"].get("kubernetesStatus", {}).get("namespace") == ns
                            for v in volumes))

    handle = None
    try:
        create({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": ns}})
        create({"apiVersion": "networking.k8s.io/v1", "kind": "NetworkPolicy",
                "metadata": {"name": "isolate", "namespace": ns},
                "spec": {"podSelector": {}, "policyTypes": ["Ingress", "Egress"]}})
        create({"apiVersion": "storage.k8s.io/v1", "kind": "StorageClass", "metadata": {"name": ns},
                "provisioner": "driver.longhorn.io", "reclaimPolicy": "Delete",
                "volumeBindingMode": "Immediate",
                "parameters": {"fromBackup": backup["url"], "numberOfReplicas": "1",
                               "dataEngine": "v1", "fsType": "ext4", "backupTargetName": "default"}})
        create({"apiVersion": "v1", "kind": "PersistentVolumeClaim",
                "metadata": {"name": "copy", "namespace": ns},
                "spec": {"storageClassName": ns, "accessModes": ["ReadWriteOnce"],
                         "resources": {"requests": {"storage": size}}}})
        def claim():
            return get("pvc", "copy", "-n", ns)

        wait(lambda: claim().get("status", {}).get("phase") == "Bound")
        pvc = claim()
        handle = "pvc-" + pvc["metadata"]["uid"]
        require(handle != backup["volumeName"] and pvc["spec"]["volumeName"] == handle,
                "Unexpected claim binding")
        pv = get("pv", handle)["spec"]
        require(pv["storageClassName"] == ns and pv["csi"]["driver"] == "driver.longhorn.io"
                and pv["csi"]["volumeHandle"] == handle and pv["claimRef"]["uid"] == pvc["metadata"]["uid"]
                and pv["persistentVolumeReclaimPolicy"] == "Delete", "Unexpected PV")
        volume = get("volumes.longhorn.io", handle, "-n", LH)
        require(volume["spec"]["fromBackup"] == backup["url"], "Unexpected restore source")
        create(pod(ns))
        wait(finished, 660)
        print("PASS SQLite integrity and required tables")
    finally:
        # Never delete a PV or a Longhorn object directly. CSI owns reclamation.
        errors = []
        for kind, uid in owned:
            try:
                current = get(kind, ns)
                if current:
                    require(current["metadata"]["uid"] == uid, "Scratch owner changed")
                    kubectl("delete", kind, ns, "--wait=false", "-o", "name")
                    wait(lambda: not get(kind, ns), 300)
            except Exception:
                errors.append(kind)
        wait(gone, 300)
        require(not errors, "Inspect cleanup of " + ", ".join(errors))
        print("PASS scratch cleanup")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--execute", action="store_true", required=True)
    parser.parse_args()
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    try:
        run()
    except Exception as exc:
        sys.exit(str(exc) if isinstance(exc, RuntimeError) else "Restore verification failed")
