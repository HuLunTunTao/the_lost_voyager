#!/usr/bin/env python3
"""Compare real frame-driven simulation with opt-in native+project fast-forward."""
import argparse
import json
import os
import sys
import tempfile
import time
from pathlib import Path

sys.dont_write_bytecode = True
from run_rpg import (
    ROOT, STAMP, DRIVER, GateError, assert_imported, checkout_lock,
    godot_identity, import_signature, invoke, isolated_env, native_path, write_json,
)

PREFIX = "FAST_FORWARD_PROOF "
PROOF = ("seconds", "cycle", "batches", "paid_rows", "stock", "digest")


def read_proof(log, mode):
    lines = [line[len(PREFIX):] for line in log.read_text().splitlines() if line.startswith(PREFIX)]
    if len(lines) != 1:
        raise GateError(f"{mode}: missing unique program proof")
    proof = json.loads(lines[0])
    if proof.get("mode") != mode or not all(name in proof for name in PROOF):
        raise GateError(f"{mode}: invalid proof content")
    return proof


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default="godot")
    parser.add_argument("--quick", action="store_true", help="only the accelerated replay and its independent reopen; no realtime comparison")
    parser.add_argument("--report-dir", type=Path, default=ROOT / ".godot/rpg-test-runs")
    args = parser.parse_args()
    if sys.platform != "linux":
        raise GateError("Linux only: this runner must isolate Godot saves with XDG directories")
    args.report_dir.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="clock-pair-", dir=args.report_dir.resolve()))
    print(f"Reports: {run}", flush=True)
    began = time.monotonic()
    records, proofs = {}, {}
    status = "failed"
    try:
        with checkout_lock(False):
            assert_imported(ROOT)
            runtime = native_path(ROOT)
            engine = godot_identity(args.godot, ROOT, isolated_env(os.environ, run / "tools"))
            if not (ROOT / STAMP).is_file() or json.loads((ROOT / STAMP).read_text()) != import_signature(ROOT, engine, runtime):
                raise GateError("Warm inputs changed; run tools/testing/run_rpg.py prepare first")
            stages = (("layer", ["--fixed-fps", "60"]),) if args.quick else (
                ("frame", []), ("layer", ["--fixed-fps", "60"]))
            for mode, cli in stages:
                target = run / mode
                target.mkdir()
                env = isolated_env(os.environ, target)
                env["CPP_DRAW_TEST_SCRIPT"] = "res://scripts/test/rpg_fast_forward_check.gd"
                env["VOYAGER_TIME_PROBE"] = mode
                log = target / "test.log"
                row = invoke(engine, ROOT, env, [*cli, "-s", DRIVER], log, 110, "complete")
                records[mode] = row
                if row["status"] != "passed":
                    raise GateError(f"{mode}: {row['error']}; see {log} and any stderr.log")
                proof = read_proof(log, mode)
                proofs[mode] = proof
                print(f"{mode}: {row['wall_seconds']:.2f}s, {row['counts']['assertions']} assertions")
                env["VOYAGER_TIME_PROBE"] = "reopen"
                reopen_log = target / "reopen.log"
                restored_row = invoke(engine, ROOT, env, ["-s", DRIVER], reopen_log, 40, "complete")
                records[f"{mode}_reopen"] = restored_row
                if restored_row["status"] != "passed":
                    raise GateError(f"{mode} restart: {restored_row['error']}; see {reopen_log}")
                restored = read_proof(reopen_log, "reopen")
                proofs[f"{mode}_reopen"] = restored
                if any(proof[key] != restored[key] for key in PROOF):
                    raise GateError(f"{mode}: a fresh process reopened a different completed-second state")
            if not args.quick and any(proofs["frame"][key] != proofs["layer"][key] for key in PROOF):
                raise GateError("Frame-driven and accelerated results differ; do not use accelerated mode on this flow")
        if args.quick:
            print(f"Accelerated outcome at second {proofs['layer']['seconds']} also reopened in a fresh process (no real-time comparison in this run)")
        else:
            print(f"Same complete game-second state at second {proofs['frame']['seconds']}; both outcomes reopened in fresh processes")
        print(f"Elapsed {time.monotonic()-began:.2f}s. Opt-in test only, not the full release gate.")
        status = "passed"
        return 0
    finally:
        write_json(run / "summary.json", {"status": status, "proofs": proofs, "modes": records})


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (GateError, OSError, ValueError) as problem:
        print(f"Fast-forward pair: {problem}", file=sys.stderr)
        raise SystemExit(1)
