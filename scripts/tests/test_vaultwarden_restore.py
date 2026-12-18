import importlib.util
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "restore", Path(__file__).resolve().parents[1] / "verify_vaultwarden_restore.py")
restore = importlib.util.module_from_spec(spec)
spec.loader.exec_module(restore)


def backup(day=1, ns="vaultwarden", state="Completed"):
    return {"metadata": {"name": "sample"}, "status": {
        "state": state, "volumeName": "original", "progress": 100,
        "volumeSize": "5368709120", "backupTargetName": "default",
        "url": "nfs://example.invalid:/data?backup=sample&volume=original",
        "snapshotCreatedAt": f"2026-01-{day:02d}T00:00:00Z",
        "labels": {"KubernetesStatus": json.dumps({
            "namespace": ns, "pvcName": "vaultwarden", "pvName": "original"})}}}


class RestoreTest(unittest.TestCase):
    def test_select_latest_complete_matching_snapshot(self):
        stamp, _ = restore.latest([backup(4, "other"), backup(3, state="Error"),
                                   backup(2), backup()])
        self.assertEqual(stamp.day, 2)
        with self.assertRaises(RuntimeError):
            restore.latest([backup(1, "other")])
        bad = backup()
        bad["status"]["url"] += "&unexpected=1"
        with self.assertRaises(RuntimeError):
            restore.latest([bad])

    def test_isolation(self):
        pod = restore.pod("scratch")["spec"]
        self.assertFalse(pod["automountServiceAccountToken"])
        self.assertEqual(pod["volumes"][0]["persistentVolumeClaim"],
                         {"claimName": "copy", "readOnly": True})
        self.assertEqual(pod["volumes"][1]["emptyDir"]["medium"], "Memory")
        container, = pod["containers"]
        self.assertTrue(container["volumeMounts"][0]["readOnly"])
        self.assertIn("@sha256:", container["image"])
        self.assertEqual(container["securityContext"]["capabilities"]["drop"], ["ALL"])

    def test_sqlite_checks_include_wal_and_never_emit_rows(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "source"
            src.mkdir()
            db = sqlite3.connect(src / "db.sqlite3")
            self.addCleanup(db.close)
            db.execute("PRAGMA journal_mode=WAL")
            for table in ("users", "ciphers", "organizations", "attachments"):
                db.execute(f"CREATE TABLE {table} (id INTEGER)")
            db.commit()
            for valid in (False, True):
                if valid:
                    db.execute("CREATE TABLE devices (id INTEGER)")
                    db.commit()
                work = Path(tmp) / str(valid)
                work.mkdir()
                code = restore.CHECK.replace("/source/", str(src) + "/").replace("/work/", str(work) + "/")
                proc = subprocess.run([sys.executable, "-IBc", code], capture_output=True)
                self.assertEqual(proc.returncode, 0 if valid else 1)
                self.assertEqual(proc.stdout + proc.stderr, b"")

    def test_failure_removes_only_created_resources(self):
        created, deleted = {}, []

        def fake(action, kind, *args, obj=None):
            if action == "create":
                kind = obj["kind"]
                if kind == "PersistentVolumeClaim":
                    raise RuntimeError("injected")
                created[kind] = {"metadata": {"uid": kind}}
                return created[kind]
            if action == "delete":
                deleted.append(kind)
                return created.pop(kind)
            if kind == "backups.longhorn.io":
                return {"items": [backup()]}
            if kind in ("pv", "volumes.longhorn.io"):
                return {"items": []}
            return created.get(kind, {})

        with patch.object(restore, "kubectl", fake), self.assertRaisesRegex(RuntimeError, "injected"):
            restore.run()
        self.assertEqual(deleted, ["Namespace", "StorageClass"])
