"""Behavioral verification through the real command-line sandbox. Does not launch game scenes."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--godot", default="godot")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="civil-sandbox-check-") as td:
        tmp = Path(td)
        cmd = [sys.executable, str(HERE / "run.py"), "--godot", args.godot]

        def run(name, *extra, success=True):
            path = tmp / (name + ".json")
            p = subprocess.run([*cmd, *map(str, extra), "--output", str(path)],
                               capture_output=True, text=True, timeout=180)
            if (p.returncode == 0) != success:
                raise AssertionError(f"{name}: exit {p.returncode}: {p.stderr[-1000:]}")
            return json.loads(path.read_text()) if success else p.stderr

        fixed = json.loads((HERE / "examples/baseline.json").read_text())
        fixed["demand_events"] = [{"cycle": 2, "qty": 1}, {"cycle": 9, "qty": 5}]
        (tmp / "fixed_input.json").write_text(json.dumps(fixed))
        specs = {
            "base": [], "poor": ["--scenario", HERE / "examples/buyer_cash_short.json"],
            "zero": ["--capacity", 0], "chips": ["--scenario", HERE / "examples/pier_chips.json"],
            "fixed": ["--scenario", tmp / "fixed_input.json"],
        }
        with ThreadPoolExecutor(max_workers=2) as pool:
            jobs = {n: pool.submit(run, n, *params) for n, params in specs.items()}
            reports = {n: f.result() for n, f in jobs.items()}
        base, poor, zero, chips, explicit = [reports[k] for k in specs]
        checks = []

        def expect(ok, why):
            if not ok:
                raise AssertionError(why)
            checks.append(why)

        def events(r, kind):
            return [e for e in r["events"] if e["kind"] == kind]

        closed = events(base, "delivery")
        expect(len(closed) >= 2 and base["final"]["consumed"] > 0, "baseline repeats paid deliveries")
        expect(sum(e["tax"] for e in closed) == base["final"]["balances"]["treasury"] > 0, "tax is actually paid")
        arrivals = {e["trip"]: e["due"] for e in events(base, "dispatch")}
        expect(all(e["cycle"] >= arrivals[e["trip"]] for e in closed), "arrival never precedes transport delay")
        expect(sum(e["qty"] for e in events(base, "dispatch")) ==
               sum(e["qty"] for e in closed) + base["final"]["cargo"]["qty"], "end cargo is not lost")
        expect(all(sum(p["balances"].values()) == p["external_net"] == base["opening"]["external_net"]
                   for p in base["periods"]), "no running subsidy or hidden sink")
        expect(not events(poor, "delivery") and not events(poor, "consume") and
               poor["final"]["cargo"]["qty"] > 0 and any(e["reason"] == "buyer_cash" for e in events(poor, "blocked")),
               "unfunded buyer neither receives nor consumes stranded cargo")
        expect(poor["final"]["balances"]["treasury"] == 0 and poor["final"]["ledger_sequence"] ==
               poor["opening"]["ledger_sequence"] + 1, "failed deliveries never settle tax or mutate journal")
        expect(not events(zero, "dispatch") and zero["final"]["batches"] > 0 and
               any(e["reason"] == "capacity" for e in events(zero, "blocked")),
               "zero transport does not disable production or teleport output")
        expect(chips["scenario"]["route"]["item"] == "compute_chip" and len(events(chips, "delivery")) >= 2,
               "second native recipe uses same runner, not a tea special case")
        expect([(e["cycle"], e["qty"]) for e in events(explicit, "demand")] == [(2,1),(9,5)],
               "explicit demand tape replaces random periodic demand")
        with ThreadPoolExecutor(max_workers=2) as pool:
            replay = pool.submit(run, "replayed", "--replay", tmp / "base.json")
            altered = json.loads((tmp / "base.json").read_text())
            altered["events"][-1]["qty"] = -1
            (tmp / "altered.json").write_text(json.dumps(altered))
            reject = pool.submit(run, "rejected", "--replay", tmp / "altered.json", success=False)
            expect(replay.result() == base and (tmp / "replayed.json").read_bytes() == (tmp / "base.json").read_bytes(),
                   "independent replay produces identical canonical report bytes")
            expect("replay mismatch" in reject.result(), "tampered outcome rejected, not replayed as truth")
        print(f"CIVIL_SANDBOX checks={len(checks)} failures=0; " +
              f"baseline deliveries={len(closed)}, consumption={base['final']['consumed']}, " +
              f"tax={base['final']['balances']['treasury']}; chip deliveries={len(events(chips, 'delivery'))}")


if __name__ == "__main__":
    main()
