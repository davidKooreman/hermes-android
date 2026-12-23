"""Disposable successor compatibility tests, NOT a final Core or native proof.

The real digest-pinned 3a0 fixture is activated by the state machine with an
explicit lifecycle double. The next payload is the provisional qualification
target, not approval of its scheduler implementation or permission to install.
"""
import base64
import copy
import json
import shutil
import unittest
import uuid
from unittest.mock import patch

import test_runner as fixtures


class SuccessorCompatibilityTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        fixtures.MaintenanceFilesTest.setUpClass()

    @classmethod
    def tearDownClass(cls):
        fixtures.MaintenanceFilesTest.tearDownClass()

    def setUp(self):
        self.fixture = fixtures.MaintenanceFilesTest("test_payload_hash_and_path_allowlist")
        self.fixture.setUp()
        self.addCleanup(self.fixture.tearDown)
        self.r = fixtures.runner
        self.home, self.core = self.fixture.home, self.fixture.core
        self.host = self.make_host()
        if hasattr(self.host, "close"):
            self.addCleanup(self.host.close)
        self.fixture._write_prior_receipt(
            self.fixture.prior_action, supervisor_identity=self.host.identity()
        )
        self.fixture.prior_snapshot = self.fixture._snapshot_tree(self.fixture.prior_dir)
        import pathlib
        import zlib
        self.previous = json.loads(zlib.decompress(
            (pathlib.Path(__file__).parent / 'testdata' / 'approved-3a0-manifest.json.zlib').read_bytes()
        ))
        self.child = str(uuid.uuid4())
        with patch.object(self.r, 'SOURCE', self.r.APPROVED_SUCCESSOR_SOURCE), patch.object(
            self.r, 'PAYLOAD_SHA256', self.r.APPROVED_SUCCESSOR_PAYLOAD_SHA256
        ):
            self.fixture.engine = self.r.Maintenance(
                self.home, self.previous, lambda *_: self.host
            )
            for op in ("stage", "apply", "activate"):
                self.fixture.engine.run(op, self.child)
        self.previous_dir = self.home / ".ares-maintenance" / self.child
        self.previous_snapshot = self.fixture._snapshot_tree(self.previous_dir)
        self.assertEqual(self.r.digest(self.r.canonical(self.previous)),
                         self.r.APPROVED_SUCCESSOR_PAYLOAD_SHA256)
        self.previous_bytes = {
            name: (self.core / name).read_bytes() for name in self.r.ALLOWED
        }
        self.next_release = copy.deepcopy(self.fixture.release)
        self.name = "gateway/hosted_room_kanban_workers.py"
        self.patches = [
            patch.object(self.r, "SOURCE", self.next_release["source"]),
            patch.object(self.r, "PAYLOAD_SHA256", self.r.digest(self.r.canonical(self.next_release))),
        ]
        for p in self.patches:
            p.start()
            self.addCleanup(p.stop)
        self.action = str(uuid.uuid4())
        self.engine = self.fresh_engine()

    def make_host(self):
        return self.fixture.lifecycle

    def fresh_engine(self):
        return self.r.Maintenance(self.home, self.next_release, lambda *_: self.host)

    def read_child(self):
        return json.loads((self.previous_dir / "receipt.json").read_bytes())

    def change_child(self, mutator):
        rec = self.read_child()
        mutator(rec)
        (self.previous_dir / "receipt.json").write_bytes(self.r.canonical(rec))

    def assert_unchanged_core(self):
        self.assertEqual(self.previous_bytes,
                         {name: (self.core / name).read_bytes() for name in self.r.ALLOWED})

    def test_inspected_binding_required_before_any_stop_or_action_write(self):
        self.engine.baseline(self.host)
        expected = self.r.digest(self.r.canonical(self.engine.binding(self.host)))
        self.assertNotEqual(expected, '0' * 64)
        with self.assertRaisesRegex(self.r.Refused, 'binding_changed'):
            self.fresh_engine().run('stage', self.action, expected_binding_digest='0' * 64)
        self.assertFalse((self.home / '.ares-maintenance' / self.action).exists())
        self.assertEqual(self.host.stop_calls, 1)  # previous fixture activation only
        result = self.fresh_engine().run('stage', self.action, expected_binding_digest=expected)
        self.assertEqual(result['binding_digest'], expected)
        self.assertEqual(result['binding']['prior_action'], self.child)

    def test_approved_3a0_terminal_renewal_remains_readonly(self):
        result = self.fresh_engine().run('renew', self.child)
        self.assertEqual(result['state'], 'terminal_verified')
        self.assertEqual(result['source'], self.r.APPROVED_SUCCESSOR_SOURCE)
        self.assert_unchanged_core()
        self.assertEqual(self.fixture._snapshot_tree(self.previous_dir), self.previous_snapshot)

    def test_completed_linked_schema2_selects_exact_preimages_and_binding(self):
        tip = self.engine.baseline(self.host)
        self.assertEqual(tip, self.child)
        self.assertEqual(self.engine.file_baseline_source, self.r.APPROVED_SUCCESSOR_SOURCE)
        self.assertEqual(self.engine.prior_payload, self.r.APPROVED_SUCCESSOR_PAYLOAD_SHA256)
        for name, entry in self.previous["files"].items():
            self.assertEqual(self.engine.entries[name]["old"], entry["new"])
        self.assertEqual(self.fixture._snapshot_tree(self.previous_dir), self.previous_snapshot)
        self.assert_unchanged_core()

    def test_fresh_process_each_step_apply_rollback_restores_actual_3a0_bytes(self):
        for op, state in (("stage", "staged"), ("apply", "applied_awaiting_activation")):
            result = self.fresh_engine().run(op, self.action)
            self.assertEqual(result["state"], state)
            self.assertEqual(result["file_baseline_source"], self.r.APPROVED_SUCCESSOR_SOURCE)
            self.assertEqual(result["prior_action"], self.child)
        changed = "tui_gateway/hosted_room_service.py"
        self.assertNotEqual((self.core / changed).read_bytes(), self.previous_bytes[changed])
        self.fresh_engine().run("rollback", self.action)
        result = self.fresh_engine().run("activateRollback", self.action)
        self.assertEqual(result["active_source"], self.r.APPROVED_SUCCESSOR_SOURCE)
        self.assert_unchanged_core()
        # Files originally absent in 564 but added by 3a0 must NOT be unlinked.
        self.assertTrue((self.core / self.name).is_file())
        self.assertEqual(self.fresh_engine().run("renew", self.action)["revision"], "old")
        self.assertEqual(self.fresh_engine().run("stage", str(uuid.uuid4()))["state"], "staged")
        self.assertEqual(self.fixture._snapshot_tree(self.previous_dir), self.previous_snapshot)

    def test_fresh_process_activation_and_new_action_refusal(self):
        self.fresh_engine().run("stage", self.action)
        self.fresh_engine().run("apply", self.action)
        result = self.fresh_engine().run("activate", self.action)
        self.assertEqual(result["active_source"], self.r.SOURCE)
        self.assertEqual(self.fresh_engine().run("renew", self.action)["revision"], "new")
        with self.assertRaisesRegex(self.r.Refused, "already_at_reviewed_target"):
            self.fresh_engine().run("stage", str(uuid.uuid4()))

    def test_564_route_still_works_and_rolls_back_to_564(self):
        shutil.rmtree(self.previous_dir)
        for name in self.r.ALLOWED:
            p = self.core / name
            if name in self.fixture.overlay_564:
                p.write_bytes(self.fixture.overlay_564[name])
            elif p.exists():
                p.unlink()
        result = self.fresh_engine().run("stage", self.action)
        self.assertEqual(result["file_baseline_source"], self.r.FILE_BASELINE_SOURCE)
        self.assertEqual(result["prior_action"], self.fixture.prior_action)
        self.fresh_engine().run("apply", self.action)
        self.fresh_engine().run("rollback", self.action)
        self.fresh_engine().run("activateRollback", self.action)
        self.assertFalse((self.core / self.name).exists())
        self.assertEqual(self.fresh_engine().run("renew", self.action)["revision"], "old")

    def test_matching_3a0_bytes_without_receipt_are_not_activation_proof(self):
        shutil.rmtree(self.previous_dir)
        with self.assertRaisesRegex(self.r.Refused, "target_conflict"):
            self.engine.run("stage", self.action)
        self.assertFalse((self.home / ".ares-maintenance" / self.action).exists())
        self.assert_unchanged_core()
        self.assertEqual(self.host.stop_calls, 1)  # predecessor fixture only

    def test_schema2_without_root_refuses(self):
        self.fixture._mutated_prior_dir = True
        shutil.rmtree(self.fixture.prior_dir)
        with self.assertRaisesRegex(self.r.Refused, "missing_prior_receipt"):
            self.engine.run("stage", self.action)
        self.assert_unchanged_core()

    def test_duplicate_schema2_refuses_not_two_unrelated_roots(self):
        other = str(uuid.uuid4())
        other_dir = self.previous_dir.parent / other
        shutil.copytree(self.previous_dir, other_dir)
        rec = self.read_child()
        rec["action"] = other
        (other_dir / "receipt.json").write_bytes(self.r.canonical(rec))
        with self.assertRaisesRegex(self.r.Refused, "ambiguous_prior_receipt"):
            self.engine.run("stage", self.action)
        self.assert_unchanged_core()

    def test_wrong_link_refuses(self):
        self.change_child(lambda rec: rec.update(prior_action=str(uuid.uuid4())))
        with self.assertRaisesRegex(self.r.Refused, "invalid_prior_receipt_chain"):
            self.engine.run("stage", self.action)
        self.assert_unchanged_core()

    def test_unfinished_or_unrestored_voice_receipts_refuse(self):
        original = self.read_child()
        for state in ("staged", "stopping", "applied_awaiting_activation"):
            self.change_child(lambda rec: rec.update(state=state))
            with self.assertRaisesRegex(self.r.Refused, "unfinished_prior_action"):
                self.fresh_engine().run("stage", self.action)
        (self.previous_dir / "receipt.json").write_bytes(self.r.canonical(original))
        self.change_child(lambda rec: rec.update(voice={"was_running": True, "state": "paused"}))
        with self.assertRaisesRegex(self.r.Refused, "voice_not_restored"):
            self.fresh_engine().run("stage", self.action)
        self.assert_unchanged_core()

    def test_all_binding_dimensions_are_preserved(self):
        original = self.read_child()
        for key, value in (("uid", -1), ("home", "/other"), ("core", "/other"),
                           ("device", -1), ("inode", -1), ("supervisor", {}),
                           ("source", "0" * 40), ("payload", "0" * 64)):
            with self.subTest(key=key):
                (self.previous_dir / "receipt.json").write_bytes(self.r.canonical(original))
                self.change_child(lambda rec: rec["binding"].update({key: value}))
                with self.assertRaisesRegex(self.r.Refused, "invalid_prior_receipt"):
                    self.fresh_engine().run("stage", self.action)
        self.assert_unchanged_core()

    def test_wrong_payload_and_symlinked_manifest_refuse(self):
        original = self.read_child()
        self.change_child(lambda rec: rec.update(payload="0" * 64))
        with self.assertRaisesRegex(self.r.Refused, "invalid_prior_receipt"):
            self.engine.run("stage", self.action)
        (self.previous_dir / "receipt.json").write_bytes(self.r.canonical(original))
        manifest = self.previous_dir / "manifest.json"
        manifest.rename(self.previous_dir / "original-manifest")
        manifest.symlink_to(self.previous_dir / "original-manifest")
        with self.assertRaises(self.r.Refused):
            self.fresh_engine().run("stage", self.action)
        self.assert_unchanged_core()

    def test_byte_drift_and_staged_index_refuse_before_stop(self):
        import subprocess
        path = self.core / self.name
        path.write_bytes(self.previous_bytes[self.name] + b"\n# manual drift\n")
        with self.assertRaisesRegex(self.r.Refused, "target_conflict"):
            self.fresh_engine().run("stage", self.action)
        path.write_bytes(self.previous_bytes[self.name])
        subprocess.run(["git", "-C", str(self.core), "add", self.name], check=True)
        with self.assertRaisesRegex(self.r.Refused, "target_conflict"):
            self.fresh_engine().run("stage", self.action)
        self.assertEqual(self.host.stop_calls, 1)
        self.assert_unchanged_core()

    def test_future_new_file_is_removed_but_predecessor_new_files_remain(self):
        extra = "gateway/_successor_disposable_fixture.py"
        raw = b"# disposable test module only\n"
        self.next_release["files"][extra] = {
            "old": None, "new": self.r.digest(raw),
            "bytes": base64.b64encode(raw).decode(),
        }
        with patch.object(self.r, "ALLOWED", self.r.ALLOWED | {extra}), patch.object(
            self.r, "PAYLOAD_SHA256", self.r.digest(self.r.canonical(self.next_release))
        ):
            self.fresh_engine().run("stage", self.action)
            self.fresh_engine().run("apply", self.action)
            self.assertEqual((self.core / extra).read_bytes(), raw)
            self.fresh_engine().run("rollback", self.action)
            self.fresh_engine().run("activateRollback", self.action)
            self.assertFalse((self.core / extra).exists())
        self.assert_unchanged_core()

    def test_manifest_tamper_refuses(self):
        with (self.previous_dir / "manifest.json").open("ab") as f:
            f.write(b" ")
        with self.assertRaisesRegex(self.r.Refused, "invalid_prior_receipt"):
            self.engine.run("stage", self.action)
        self.assert_unchanged_core()

    def test_chain_change_after_stage_refuses_before_stop(self):
        self.engine.run("stage", self.action)
        self.change_child(lambda rec: rec.update(prior_action=str(uuid.uuid4())))
        with self.assertRaisesRegex(self.r.Refused, "invalid_prior_receipt_chain"):
            self.fresh_engine().run("apply", self.action)
        self.assertEqual(self.host.stop_calls, 1)
        self.assert_unchanged_core()

    def test_busy_and_unknown_after_stage_do_not_stop(self):
        self.engine.run("stage", self.action)
        for attr in ("busy", "unknown"):
            setattr(self.host, attr, True)
            with self.assertRaises(self.r.Refused):
                self.fresh_engine().run("apply", self.action)
            setattr(self.host, attr, False)
        self.assertEqual(self.host.stop_calls, 1)
        self.assert_unchanged_core()

    def test_already_at_current_reviewed_target_is_not_update_ready(self):
        with patch.object(self.r, "SOURCE", self.r.APPROVED_SUCCESSOR_SOURCE):
            with self.assertRaisesRegex(self.r.Refused, "already_at_reviewed_target"):
                self.engine.run("stage", self.action)
        self.assert_unchanged_core()

    def test_unknown_completed_rollback_is_not_silently_ignored(self):
        other = str(uuid.uuid4())
        directory = self.previous_dir.parent / other
        directory.mkdir()
        rec = self.read_child()
        rec.update(action=other, source="e" * 40, payload="e" * 64,
                   state="rolled_back_running")
        (directory / "receipt.json").write_bytes(self.r.canonical(rec))
        with self.assertRaisesRegex(self.r.Refused, "invalid_prior_receipt"):
            self.engine.run("stage", self.action)
        self.assert_unchanged_core()


class SuccessorQueueVoiceTest(unittest.TestCase):
    """Queue/Voice state-machine doubles; not a scheduler or CLI execution proof."""
    @classmethod
    def setUpClass(cls):
        fixtures.MaintenanceFilesTest.setUpClass()

    @classmethod
    def tearDownClass(cls):
        fixtures.MaintenanceFilesTest.tearDownClass()

    def setUp(self):
        from test_queue import _QueueLifecycleHarness
        self.case = SuccessorCompatibilityTest(
            "test_completed_linked_schema2_selects_exact_preimages_and_binding"
        )
        self.case.make_host = lambda: _QueueLifecycleHarness(
            self.case.home, self.case.core, self.case.r
        )
        self.case.setUp()
        self.addCleanup(self.case.doCleanups)
        self.r, self.host = self.case.r, self.case.host
        self.action = self.case.action

    def test_queue_fresh_tick_binds_3a0_then_waits_for_idle(self):
        self.host.root_active_agents = 2
        queued = self.case.fresh_engine().run("queueWhenIdle", self.action)
        self.assertEqual(queued["file_baseline_source"], self.r.APPROVED_SUCCESSOR_SOURCE)
        self.assertEqual(queued["prior_action"], self.case.child)
        tick = self.case.fresh_engine().run_queue_tick(self.action, scheduled=True)
        self.assertEqual(tick["state"], "queued")
        self.case.assert_unchanged_core()
        self.host.root_active_agents = 0
        result = self.case.fresh_engine().run_queue_tick(self.action, scheduled=True)
        self.assertEqual(result["state"], "activated_awaiting_feature")
        self.assertEqual(result["queue"]["state"], "done")
        self.assertFalse(self.host.job_installed)
        receipt = self.case.fresh_engine().run("receipt", self.action)
        self.assertEqual(receipt["active_source"], self.r.SOURCE)

    def test_voice_rollback_restores_3a0_not_564(self):
        self.host.setup_voice()
        engine = self.case.fresh_engine()
        stage = engine.run("stageWithVoice", self.action)
        self.assertEqual(stage["file_baseline_source"], self.r.APPROVED_SUCCESSOR_SOURCE)
        self.assertFalse(self.host.voice_running_flag)
        self.case.fresh_engine().run("apply", self.action)
        self.case.fresh_engine().run("rollback", self.action)
        self.case.fresh_engine().run("activateRollback", self.action)
        result = self.case.fresh_engine().run("restoreVoice", self.action)
        self.assertEqual(result["active_source"], self.r.APPROVED_SUCCESSOR_SOURCE)
        self.assertEqual(result["voice"]["restored_source"], self.r.APPROVED_SUCCESSOR_SOURCE)
        self.assertTrue(self.host.voice_running_flag)
        self.case.assert_unchanged_core()


if __name__ == "__main__":
    unittest.main()
