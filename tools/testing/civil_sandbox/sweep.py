#!/usr/bin/env python3
"""Matched, bounded single-parameter experiments over real scene-free civilian simulations."""
import argparse
import csv
import json
import os
from pathlib import Path
import subprocess
import sys

from analyze import COMPARABLE, variant_arg
from audit import HERE, check, compare_replay, compare_reports, read_json, summarize
from run import execute, validate

MAX_RUNS, MAX_TICKS = 32, 16000


def validate_plan(scenario, seeds, cases):
    validate(scenario)
    check(cases and seeds, "plan", "provide at least one case and seed")
    check(len(seeds) == len(set(seeds)), "plan", "duplicate seed")
    check(len(cases) == len(set(cases)), "plan", "duplicate case")
    runs = len(seeds) * (2 + len(cases))
    check(runs <= MAX_RUNS and runs * scenario["cycles"] <= MAX_TICKS, "plan",
          f"request costs {runs} runs × {scenario['cycles']} ticks; maxima {MAX_RUNS} runs and {MAX_TICKS} total ticks")
    for seed in seeds:
        validate({**scenario, "seed": seed})
    for key, value in cases:
        check(key in ("tax_bps", "capacity", "demand"), "plan", f"unsupported knob: {key}")
        check(value != scenario[key], "plan", f"{key}={value} repeats the baseline")
        check(not (key == "demand" and scenario["demand_events"]), "plan",
              "fixed demand_events override the demand knob; choose a periodically generated demand scenario")
        validate({**scenario, key: value})
    return runs


def sweep(scenario, seeds, cases, godot, runner=execute):
    count = validate_plan(scenario, seeds, cases)
    rows, provenance = [], None
    for seed in seeds:
        baseline = {**scenario, "seed": seed}
        base = runner(baseline, godot)
        base_stats = summarize(base, baseline)
        compare_replay(base, runner(baseline, godot))
        current = {k: base[k] for k in ("engine", "model_sha256", "driver_sha256")}
        check(provenance is None or current == provenance, "sweep.model", "engine or source changed between seeds")
        provenance = current
        for key, value in [(None, None), *cases]:
            if key is None:
                label, stat = "baseline", base_stats
            else:
                label = f"{key}={value}"
                altered = runner({**baseline, key: value}, godot)
                stat = summarize(altered, baseline, {key: value})
                compare_reports(base, altered, {key})
            row = {"seed": seed, "case": label, "scenario_sha256": stat["scenario_sha256"],
                   "trace_fingerprint": stat["trace_fingerprint"],
                   "baseline_fingerprint": base_stats["trace_fingerprint"]}
            for name in COMPARABLE:
                row[name] = stat[name]
                row["delta_" + name] = stat[name] - base_stats[name]
            rows.append(row)
    return {"schema_version": 1, "input": scenario, "seeds": seeds, "cases": [{key: value} for key, value in cases],
            "simulator_runs": count, "replayed_baselines": len(seeds), "provenance": provenance, "rows": rows}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scenario", type=Path, default=HERE / "examples/baseline.json")
    parser.add_argument("--seed", type=int, action="append", help="repeat for multiple seeds; defaults to scenario seed")
    parser.add_argument("--case", type=variant_arg, action="append", required=True,
                        help="repeat for separate single-variable comparisons against the same baseline")
    parser.add_argument("--cycles", type=int)
    parser.add_argument("--godot", default=os.environ.get("GODOT", "godot"))
    parser.add_argument("--output", type=Path, help="JSON output, default stdout")
    parser.add_argument("--csv", type=Path, help="write one summary row per seed and case (including baseline)")
    args = parser.parse_args(argv)
    try:
        paths = [path.resolve() for path in (args.scenario, args.output, args.csv) if path]
        check(len(set(paths)) == len(paths), "output", "scenario, CSV and JSON paths must be distinct")
        scenario = read_json(args.scenario)
        if args.cycles is not None:
            scenario["cycles"] = args.cycles
        result = sweep(scenario, args.seed or [scenario["seed"]], args.case, args.godot)
        if args.csv:
            with args.csv.open("w", newline="", encoding="utf-8") as out:
                writer = csv.DictWriter(out, fieldnames=list(result["rows"][0]))
                writer.writeheader()
                writer.writerows(result["rows"])
        payload = json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
        if args.output:
            args.output.write_text(payload, encoding="utf-8")
        else:
            print(payload, end="")
        return 0
    except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as exc:
        print(f"CIVIL SWEEP FAILED: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
