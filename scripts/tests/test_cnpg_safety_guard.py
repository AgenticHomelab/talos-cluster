import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "automation"))
import authentik_cnpg_safety_guard as guard


def healthy(target):
    cluster = f"{target}-postgres"
    capacity = (50 if target == "matrix" else 30) * 1024**3
    instances = [
        dict(name=f"{cluster}-{number}", pvc_request_bytes=capacity, pvc_capacity_bytes=capacity,
             collector_up=1, wal_bytes=1024, archive_ready=0, slots=[])
        for number in (2, 4, 5)
    ]
    instances[0]["slots"] = [
        dict(name=guard.expected_slot(replica["name"]), active=True, lag_bytes=0)
        for replica in instances[1:]
    ]
    return dict(namespace=target, cluster=cluster, phase=guard.HEALTHY_PHASE,
                ready=True, continuous_archiving=True, instances_desired=3,
                ready_instances=3, current_primary=instances[0]["name"], instances=instances)


class SafetyGuardTests(unittest.TestCase):
    def invoke(self, *args):
        output = io.StringIO()
        with patch.object(sys, "argv", ["guard", *args]), redirect_stdout(output):
            status = guard.main()
        return status, json.loads(output.getvalue())

    def offline(self, snapshot, *args):
        with tempfile.TemporaryDirectory() as work, patch.object(guard, "collect_live") as live:
            path = Path(work) / "snapshot.json"
            path.write_text(json.dumps(snapshot))
            result = self.invoke("--snapshot", str(path), *args)
            live.assert_not_called()
            return result

    def test_single_targets_and_legacy_interface(self):
        for name in ("authentik", "matrix", "immich"):
            with self.subTest(name=name):
                snapshot = healthy(name)
                status, result = self.offline(snapshot, "--target", name)
                self.assertEqual((status, result["status"], result["namespace"]), (0, "PASS", name))
                self.assertEqual(self.offline(snapshot, "--namespace", name, "--cluster", name + "-postgres")[0], 0)
                for key, value, reason in [
                    ("continuous_archiving", False, "CONTINUOUS_ARCHIVING_FALSE"),
                    ("ready_instances", 2, "READY_INSTANCE_COUNT_MISMATCH"),
                ]:
                    status, result = self.offline({**snapshot, key: value}, "--target", name)
                    self.assertEqual(status, 2)
                    self.assertIn(reason, [r["code"] for r in result["reasons"]])
                replica = snapshot["instances"][1]
                replica["wal_bytes"] = replica["pvc_capacity_bytes"] // 2
                replica["archive_ready"] = 1
                status, result = self.offline(snapshot, "--target", name)
                self.assertEqual(status, 2)
                self.assertEqual({r["code"] for r in result["reasons"]},
                                 {"WAL_FRACTION_EXCEEDED", "WAL_ARCHIVE_BACKLOG"})

    def test_all_requires_every_identity_and_reports_every_result(self):
        snapshots = {name: healthy(name) for name in guard.TARGETS}
        self.assertEqual(self.offline(snapshots, "--target", "all")[0], 0)
        snapshots["matrix"]["continuous_archiving"] = False
        status, result = self.offline(snapshots, "--target", "all")
        self.assertEqual((status, result["status"]), (2, "BLOCK"))
        self.assertEqual([r["status"] for r in result["clusters"]], ["PASS", "BLOCK", "PASS"])
        for bad in [None, healthy("matrix")]:
            snapshots["immich"] = bad
            status, result = self.offline(snapshots, "--target", "all")
            self.assertEqual(status, 1)
            self.assertEqual(result["clusters"][2]["reasons"][0]["code"], "EVIDENCE_UNAVAILABLE")
        self.assertEqual(self.offline(healthy("authentik"), "--target", "matrix")[0], 1)

    def test_collection_error_does_not_skip_other_targets(self):
        with patch.object(guard, "collect_live", side_effect=[
            healthy("authentik"), guard.GuardError("unavailable"), healthy("immich")
        ]) as collect:
            status, result = self.invoke("--target", "all")
        self.assertEqual([call.args for call in collect.call_args_list],
                         [(n, n + "-postgres") for n in ("authentik", "matrix", "immich")])
        self.assertEqual(status, 1)
        self.assertEqual(result["clusters"][-1]["status"], "PASS")

    def test_invalid_or_ambiguous_cli_does_not_collect(self):
        with patch.object(guard, "collect_live") as live, patch.object(sys, "stderr", io.StringIO()):
            for args in [("--target", "other"), ("--target", "all", "--cluster", "other")]:
                with self.assertRaises(SystemExit):
                    self.invoke(*args)
            live.assert_not_called()
