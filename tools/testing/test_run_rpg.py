import os
from pathlib import Path
import stat
import struct
import tempfile
from dataclasses import replace
from threading import Barrier, Lock
import unittest
from unittest.mock import patch

import run_rpg as runner
from rpg_cases import ALL, COMPAT, FIXTURES, Group, LONG, SHORT, Stage


class RunnerTests(unittest.TestCase):
    def test_exact_gate_inventory(self):
        self.assertEqual(sum(len(g.stages) for g in SHORT), 133)
        self.assertEqual(sum(len(g.stages) for g in ALL.values()), 139)
        self.assertEqual(ALL["game_clock"], Group("game_clock", (Stage("game_clock_check", "game_clock"),)))
        self.assertEqual(len(LONG), 5)
        self.assertTrue(all(g.heavy for g in LONG))
        self.assertEqual(len(ALL), len(SHORT) + len(LONG) + 1)
        self.assertEqual(len(COMPAT.stages[0].fixtures), 16)

    def test_authored_replays_keep_every_saved_phase_in_one_group(self):
        lifecycles = {
            "rpg_save_restart": ("write", "resume"),
            "person_posting": ("write", "reopen"),
            "frontier_arrival": ("rim", "silt", "reopen"),
            "rpg_fast_forward": ("layer", "reopen"),
            "parts_delivery_intent": ("race", "complete", "reopen"),
            "public_security_scope": ("write", "resume", "politics"),
            "enclave_encounter": ("write", "resume", "done"),
            "facility_relief": ("write", "resume", "done"),
            "private_batch_shipyard": ("inputs", "yard", "handover", "reopen"),
            "public_forge_refit": ("write", "control", "deliver", "build", "reopen"),
            "refit_handoff": ("write", "resume", "reopen"),
            "rack_liaison": ("write", "apply", "hear", "refer", "reopen"),
            "managed_dividend": ("write", "resume", "reopen"),
            "managed_dividend_split": ("split",),
            "market_fact": ("write", "resume", "reopen"),
            "civic_aid_occupied": ("write", "resume"),
            "civic_aid_unoccupied": ("write", "resume"),
            "silver_ring_orders": ("write", "resume"),
            "governance_consent": ("write", "resume"),
            "governance_read_only": ("write", "resume"),
            "facility_title_stock_guard": ("write", "resume"),
        }
        for group, phases in lifecycles.items():
            self.assertEqual(tuple(stage.label for stage in ALL[group].stages), phases)
        self.assertNotIn("public_security_politics", ALL)

    def test_isolation_and_failed_replay_blocks_dependent_steps(self):
        data = []
        group = Group("same-replay", (
            Stage("first", "write", env=(("VOYAGER_STAGE", "write"),)),
            Stage("second", "resume", env=(("VOYAGER_STAGE", "resume"),)),
        ))
        fail = {"status": "failed", "counts": None}

        def capture(_engine, _project, env, *_):
            data.append(env)
            return fail

        with tempfile.TemporaryDirectory() as root, patch.dict(os.environ, {
            "VOYAGER_STAGE": "incorrect", "VOYAGER_UNRELATED": "bad",
            "CPP_DRAW_TEST_SCRIPT": "wrong", "CPP_DRAW_OLD": "wrong",
            "XDG_DATA_HOME": "/wrong", "XDG_CACHE_HOME": "/wrong",
        }), patch.object(runner, "invoke", side_effect=capture):
            report = runner.execute_group(group, Path(root), {}, Path(root), {})
        self.assertEqual(data[0]["VOYAGER_STAGE"], "write")
        self.assertEqual(data[0]["CPP_DRAW_TEST_SCRIPT"], "res://scripts/test/first.gd")
        self.assertNotIn("VOYAGER_UNRELATED", data[0])
        self.assertNotIn("CPP_DRAW_OLD", data[0])
        self.assertTrue(data[0]["XDG_DATA_HOME"].endswith("/same-replay/isolated/data"))
        self.assertTrue(data[0]["XDG_CACHE_HOME"].endswith("/same-replay/isolated/cache"))
        if runner.platform.system() == "Darwin":
            self.assertTrue(data[0]["HOME"].endswith("/same-replay/isolated/home"))
        self.assertEqual(len(data), 1)
        self.assertEqual(report["stages"][1]["status"], "blocked")

    def test_complete_replay_preserves_directory_but_other_group_is_independent(self):
        rows = []
        good = {"status": "passed", "counts": {"assertions": 1, "failures": 0}}

        def capture(_engine, _project, env, *_):
            rows.append((env["XDG_DATA_HOME"], env.get("VOYAGER_PHASE")))
            return good

        stages = (Stage("fixture", "write", env=(("VOYAGER_PHASE", "write"),)),
                  Stage("fixture", "resume", env=(("VOYAGER_PHASE", "resume"),)))
        with tempfile.TemporaryDirectory() as work, patch.object(runner, "invoke", side_effect=capture):
            root = Path(work)
            runner.execute_group(Group("first", stages), root, {}, root, {})
            runner.execute_group(Group("second", stages), root, {}, root, {})
        self.assertEqual(rows[0][0], rows[1][0])
        self.assertNotEqual(rows[0][0], rows[2][0])
        self.assertEqual([r[1] for r in rows], ["write", "resume", "write", "resume"])

    def test_release_long_workers_and_serial_barriers(self):
        quick = (Group("quick-a", (Stage("stub", "quick-a"),)),
                 Group("quick-b", (Stage("stub", "quick-b"),)))
        catalog = ALL["world_catalog"]
        other = Group("unreviewed-heavy", (Stage("stub", "serial"),), heavy=True)
        groups = (*quick, catalog, COMPAT, *LONG, other)
        long_ids = {group.id for group in LONG}
        serial_ids = {COMPAT.id, catalog.id, other.id}
        priority = ["governance_long", "enterprise_long_47", "enterprise_long_9",
                    "enterprise_long_131", "enterprise_long_fixed"]
        first_pair = set(priority[:2])
        barrier = Barrier(2, timeout=3)
        lock = Lock()
        active = set()
        starts = []
        finishes = []

        def fake(group, *_):
            with lock:
                active.add(group.id)
                starts.append((group.id, active.copy()))
            try:
                if group.id in first_pair:
                    barrier.wait()
                return {"group": group.id, "status": "passed"}
            finally:
                with lock:
                    active.remove(group.id)
                    finishes.append(group.id)

        submitted = []

        class RecordingExecutor(runner.ThreadPoolExecutor):
            def submit(self, fn, group, *args):
                submitted.append(group.id)
                return super().submit(fn, group, *args)

        with patch.object(runner, "ThreadPoolExecutor", RecordingExecutor), \
                patch.object(runner, "execute_group", side_effect=fake):
            reports = runner.run_groups(groups, None, None, None, None, 2, release=True)
        self.assertEqual(submitted, [*(group.id for group in quick), *priority])
        self.assertEqual({group for group, _ in starts[:len(quick)]}, {group.id for group in quick})
        self.assertEqual({group for group, _ in starts[len(quick):len(quick)+len(LONG)]}, long_ids)
        self.assertEqual(max(len(together) for _, together in starts), 2)
        for group, together in starts:
            if group in long_ids:
                self.assertTrue(together <= long_ids)
            if group in serial_ids:
                self.assertEqual(together, {group})
        self.assertEqual([group for group, _ in starts if group in serial_ids],
                         [COMPAT.id, catalog.id, other.id])
        self.assertCountEqual(finishes, (group.id for group in groups))
        # Same order as the old quick-then-heavy result grouping, not execution order.
        self.assertEqual([result["group"] for result in reports],
                         ["quick-a", "quick-b", COMPAT.id, catalog.id, *(group.id for group in LONG), other.id])

    def test_only_exact_independent_long_signature_can_join_release_batch(self):
        self.assertTrue(all(runner.can_parallelize_civilian_long(group) for group in LONG))
        original = LONG[0]
        stage = original.stages[0]
        self.assertFalse(runner.can_parallelize_civilian_long(replace(original, id="other-long")))
        self.assertFalse(runner.can_parallelize_civilian_long(replace(original, heavy=False)))
        self.assertFalse(runner.can_parallelize_civilian_long(replace(original, stages=(stage, stage))))
        for altered in (replace(stage, script="other"), replace(stage, label="other"),
                        replace(stage, env=()), replace(stage, fixtures=(("VOYAGER_F", "v3"),))):
            self.assertFalse(runner.can_parallelize_civilian_long(replace(original, stages=(altered,))))
        self.assertFalse(runner.can_parallelize_civilian_long(ALL["world_catalog"]))
        self.assertFalse(runner.can_parallelize_civilian_long(COMPAT))

    def test_release_executor_preserves_replay_order_isolation_and_failures(self):
        stages = (Stage("stub", "write", (("VOYAGER_R65_STAGE", "write"),)),
                  Stage("stub", "resume", (("VOYAGER_R65_STAGE", "resume"),)))
        replay = Group("civil-replay", stages)
        broken = Group("civil-failed-replay", stages)
        observed = {}

        def fake(_engine, _project, env, _argv, log, *_):
            key = log.parent.name
            observed.setdefault(key, []).append((env.get("VOYAGER_R65_STAGE"), env["XDG_DATA_HOME"]))
            failing = key == broken.id
            return {"status": "failed" if failing else "passed",
                    "counts": {"assertions": 1, "failures": int(failing)}}

        with tempfile.TemporaryDirectory() as work, patch.object(runner, "invoke", side_effect=fake):
            root = Path(work)
            reports = runner.run_groups((replay, broken, LONG[0]), root, {}, root, {}, 2, release=True)
        self.assertEqual([stage for stage, _ in observed[replay.id]], ["write", "resume"])
        self.assertEqual(observed[replay.id][0][1], observed[replay.id][1][1])
        self.assertNotEqual(observed[replay.id][0][1], observed[broken.id][0][1])
        self.assertNotEqual(observed[replay.id][0][1], observed[LONG[0].id][0][1])
        self.assertEqual([result["status"] for result in reports], ["passed", "failed", "passed"])
        self.assertEqual([stage["status"] for stage in reports[1]["stages"]], ["failed", "blocked"])
        self.assertEqual(len(observed[broken.id]), 1)

    def test_release_worker_exception_drains_phase_and_aborts_later_phases(self):
        first, other = LONG[:2]
        quick = Group("quick", (Stage("stub", "quick"),))
        completed = []
        started = []
        barrier = Barrier(2, timeout=3)

        def fake(group, *_):
            started.append(group.id)
            if group == quick:
                return {"group": group.id, "status": "passed"}
            barrier.wait()
            if group == first:
                raise runner.GateError("synthetic worker failure")
            completed.append(group.id)
            return {"group": group.id, "status": "passed"}

        with patch.object(runner, "execute_group", side_effect=fake):
            with self.assertRaisesRegex(runner.GateError, "synthetic worker failure"):
                runner.run_groups((quick, COMPAT, first, other), None, None, None, None, 2, release=True)
        self.assertEqual(started[0], quick.id)
        self.assertCountEqual(started[1:], [first.id, other.id])
        self.assertEqual(completed, [other.id])

    def test_warm_does_not_change_heavy_group_scheduling(self):
        work = Group("quick", (Stage("stub", "quick"),))
        starts = []

        def fake(group, *_):
            starts.append(group.id)
            return {"group": group.id, "status": "passed"}

        with patch.object(runner, "execute_group", side_effect=fake):
            runner.run_groups((*LONG, work), None, None, None, None, 2)
        self.assertEqual(starts, [work.id, *(group.id for group in LONG)])

    def test_native_runtime_follows_release_platform(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            descriptor = root / runner.EXTENSION
            descriptor.parent.mkdir(parents=True)
            descriptor.write_text('[libraries]\n'
                                  'linux.debug.x86_64 = "res://native/bin/linux.so"\n'
                                  'macos.debug.arm64 = "res://native/bin/macos.dylib"\n')
            (root / "native/bin").mkdir(parents=True)
            (root / "native/bin/linux.so").write_bytes(b"linux")
            (root / "native/bin/macos.dylib").write_bytes(b"macos")
            with patch.object(runner.platform, "system", return_value="Darwin"), \
                    patch.object(runner.platform, "machine", return_value="arm64"):
                self.assertEqual(runner.native_path(root), Path("native/bin/macos.dylib"))
            with patch.object(runner.platform, "system", return_value="Linux"), \
                    patch.object(runner.platform, "machine", return_value="x86_64"):
                self.assertEqual(runner.native_path(root), Path("native/bin/linux.so"))

    def test_fixture_copy_and_header(self):
        required = Group("fake", (Stage("fixture", "read", fixtures=(("VOYAGER_TEST", "v3"),)),))
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            records, run = root / "sources", root / "run"
            records.mkdir()
            run.mkdir()
            source = records / FIXTURES["v3"].name
            source.write_bytes(struct.pack("<II", 0x56524731, 4))
            with self.assertRaisesRegex(runner.GateError, "not the expected"):
                runner.capture_fixtures(records, [required], run)
            run = root / "run2"
            run.mkdir()
            source.write_bytes(struct.pack("<II", 0x56524731, 3) + b"independent test bytes")
            files, metadata = runner.capture_fixtures(records, [required], run)
            self.assertNotEqual(source, files["v3"])
            self.assertEqual(metadata["v3"]["sha256"], runner.digest(source))
            self.assertFalse(files["v3"].stat().st_mode & stat.S_IWUSR)

    def test_existing_legacy_zero_failure_markers_are_exact_and_uncounted(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            texts = (
                ("mvp", "rpg_mvp_check: OK", "passed"),
                ("space_net", "space_net_check failures=0 muted=true", "passed"),
                ("space_net", "space_net_check failures=1 muted=true", "failed"),
                ("space_net", "space_net_check failures=0 muted=false", "failed"),
                ("space_net", ("space_net_check failures=0 muted=true\n" * 2).rstrip(), "failed"),
            )
            for i, (marker, output, expected) in enumerate(texts):
                with self.subTest(marker=marker, output=output):
                    case = root / f"case_{i}"
                    case.write_text(f"#!/bin/sh\nprintf '%s\\n' '{output}'\n")
                    case.chmod(0o755)
                    result = runner.invoke({"path": str(case)}, root, os.environ, [],
                                           case.with_suffix(".log"), 2, marker)
                    self.assertEqual(result["status"], expected)
                    self.assertIsNone(result["counts"])

    def test_window_contract_rejects_truthy_missing_or_duplicate_evidence(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            files = []
            for i in range(9):
                path = root / f"{i}.png"
                path.touch()
                files.append(str(path))
            good = {"ok": True, "focused": True, "display": "macOS",
                    "checks": 9, "failures": 0, "size": [1280, 720], "screenshots": files}
            with patch.object(runner, "png_size", return_value=(1280, 720)):
                self.assertIsNone(runner.window_report_error(good, [1280, 720], root))
                for changes in ({"ok": "false"}, {"focused": 1}, {"checks": 0}, {"failures": 1},
                                {"display": "headless"}, {"screenshots": [files[0]] * 9},
                                {"size": [1280.0, 720]}):
                    with self.subTest(changes=changes):
                        self.assertIsNotNone(runner.window_report_error(good | changes, [1280, 720], root))

    def test_completion_identity_follows_emitted_legacy_and_replay_names(self):
        expected = {
            "rpg_economy": ["rpg_economy_check"],
            "company_activity": ["COMPANY_ACTIVITY"],
            "organization": ["ORGANIZATION"],
            "rpg_fast_forward": ["rpg_fast_forward", "rpg_fast_forward/reopen"],
            "parts_delivery_intent": ["parts_delivery/race", "parts_delivery/complete", "parts_delivery/reopen"],
            "enterprise_long_fixed": ["rpg_enterprise_long/fixed"],
            "civic_dispute_access": ["r41/refuse", "r41/counter", "r41/resolve", "r41/old-term"],
            "historical_saves": ["rpg_saved_versions_gate"],
        }
        for group, identities in expected.items():
            with self.subTest(group=group):
                self.assertEqual([runner.report_identity(s) for s in ALL[group].stages], identities)

    def test_process_and_report_failures(self):
        checks = [
            ("ok", "case COMPLETE checks=2 failures=0", "", 0, 0, "passed"),
            ("wrong_identity", "other COMPLETE checks=2 failures=0", "", 0, 0, "failed"),
            ("wrong_phase", "case/resume COMPLETE checks=2 failures=0", "", 0, 0, "failed"),
            ("no", "finished", "", 0, 0, "failed"),
            ("zero", "case COMPLETE checks=0 failures=0", "", 0, 0, "failed"),
            ("bad", "case COMPLETE checks=2 failures=1", "", 0, 0, "failed"),
            ("duplicate", "x COMPLETE checks=2 failures=0\ny COMPLETE checks=2 failures=0", "", 0, 0, "failed"),
            ("stderr", "case COMPLETE checks=2 failures=0", "unable to bind", 0, 0, "failed"),
            ("logged_error", "ERROR: no data\ncase COMPLETE checks=2 failures=0", "", 0, 0, "failed"),
            ("exit", "case COMPLETE checks=2 failures=0", "", 5, 0, "failed"),
            ("timeout", "case COMPLETE checks=2 failures=0", "", 0, 1, "failed"),
        ]
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            for name, out, err, exit_code, delay, expected in checks:
                fake = root / name
                fake.write_text(f"#!/bin/sh\nsleep {delay}\nprintf '%s\\n' '{out}'\nprintf '%s' '{err}' >&2\nexit {exit_code}\n")
                fake.chmod(0o755)
                result = runner.invoke({"path": str(fake)}, root, os.environ, [], root / (name+".log"),
                                       0.1 if delay else 2, "complete", "case")
                self.assertEqual(result["status"], expected, name)


if __name__ == "__main__":
    # The documented direct quick gate must run the same architecture cases as discovery.
    from test_civil_architecture import CivilDependencyTests
    unittest.main()
