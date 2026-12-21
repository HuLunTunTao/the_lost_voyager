import os
from pathlib import Path
import stat
import struct
import tempfile
import unittest
from unittest.mock import patch

import run_rpg as runner
from rpg_cases import ALL, COMPAT, FIXTURES, Group, LONG, SHORT, Stage


class RunnerTests(unittest.TestCase):
    def test_exact_gate_inventory(self):
        self.assertEqual(sum(len(g.stages) for g in SHORT), 130)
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

    def test_process_and_report_failures(self):
        checks = [
            ("ok", "case COMPLETE checks=2 failures=0", "", 0, 0, "passed"),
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
                                       0.1 if delay else 2, "complete")
                self.assertEqual(result["status"], expected, name)


if __name__ == "__main__":
    unittest.main()
