#!/usr/bin/env python3
"""Reconcile the civil sandbox and compare matched, deterministic runs. Never starts the game."""
import argparse
import csv
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from audit import HERE, AuditError, check, compare_replay, compare_reports, read_json, summarize

KNOBS = {"tax_bps", "demand", "capacity"}


def variant_arg(text):
    fields = text.split("=")
    if len(fields) != 2 or fields[0] not in KNOBS:
        raise argparse.ArgumentTypeError("expected tax_bps=N, demand=N or capacity=N")
    try:
        return fields[0], int(fields[1])
    except ValueError as exc:
        raise argparse.ArgumentTypeError("variant needs an integer") from exc


def launch(scenario, options, godot, output):
    command = [sys.executable, str(HERE / "run.py"), "--scenario", str(scenario),
               "--godot", godot, "--output", str(output)]
    for key, val in options.items():
        command.extend(["--" + key.replace("_", "-"), str(val)])
    proc = subprocess.run(command, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=180)
    check(proc.returncode == 0, "runner", proc.stdout[-2400:])
    return read_json(output)


def csv_rows(path, runs):
    keys = ["run", "cycle", "demand_cumulative", "consumed_cumulative", "backlog",
            "source", "destination", "product", "units_at_source", "units_at_destination", "units_in_transit", "carrier_cash", "treasury_cash"]
    with path.open("w", encoding="utf-8", newline="") as out:
        writer = csv.writer(out)
        writer.writerow(keys)
        for label, report in runs.items():
            route = report["scenario"]["route"]
            src, dst, item = route["origin"], route["destination"], route["item"]
            for snap in [report["opening"], *report["periods"]]:
                writer.writerow([label, snap["cycle"], snap["demand"], snap["consumed"], snap["backlog"],
                                 src, dst, item, snap["stock"][src][item], snap["stock"][dst][item],
                                 snap["cargo"]["qty"], snap["balances"]["carrier"], snap["balances"]["treasury"]])


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scenario", type=Path, default=HERE / "examples/baseline.json")
    parser.add_argument("--godot", default=os.environ.get("GODOT", "godot"))
    parser.add_argument("--report", type=Path, help="audit one existing report against this scenario, without executing Godot")
    parser.add_argument("--seed", type=int)
    parser.add_argument("--cycles", type=int)
    for key in sorted(KNOBS):
        parser.add_argument("--" + key.replace("_", "-"), type=int, help="explicit baseline scenario override")
    parser.add_argument("--variant", action="append", default=[], type=variant_arg,
                        help="one matched variant with one or more changed knobs; baseline always runs twice")
    parser.add_argument("--csv", type=Path, help="optional per-cycle inventory, backlog and cash output")
    parser.add_argument("--output", type=Path, help="write JSON summary instead of stdout")
    args = parser.parse_args(argv)
    overrides = {k: getattr(args, k) for k in ("seed", "cycles", *sorted(KNOBS)) if getattr(args, k) is not None}
    changed = dict(args.variant)
    if len(changed) != len(args.variant):
        parser.error("repeated variant knob")
    if args.report and changed:
        parser.error("--report only audits one run; remove --report to execute a comparison")
    try:
        scenario = read_json(args.scenario)
        with tempfile.TemporaryDirectory(prefix="voyager-civil-analysis-") as tmp:
            path = Path(tmp)
            def run(label, options):
                return launch(args.scenario, options, args.godot, path / f"{label}.json")
            base = read_json(args.report) if args.report else run("baseline", overrides)
            result = {"baseline": summarize(base, scenario, overrides), "replay_checked": False}
            runs = {"baseline": base}
            if not args.report:
                compare_replay(base, run("baseline-replay", overrides))
                result["replay_checked"] = True
            if changed:
                options = {**overrides, **changed}
                other = run("variant", options)
                variant_summary = summarize(other, scenario, options)
                changed_values = compare_reports(base, other, changed)
                result.update(variant=variant_summary, changes=changed_values,
                              delta_variant_minus_baseline={k: variant_summary[k] - result["baseline"][k]
                                                          for k in COMPARABLE})
                runs["variant"] = other
            if args.csv:
                csv_rows(args.csv, runs)
        data = json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
        if args.output:
            args.output.write_text(data, encoding="utf-8")
        else:
            print(data, end="")
        return 0
    except (AuditError, ValueError, TypeError, KeyError, OSError, subprocess.SubprocessError) as exc:
        print(f"CIVIL AUDIT FAILED: {exc}", file=sys.stderr)
        return 1


COMPARABLE = ("demand", "consumed", "unmet", "tax_receipts", "dispatches", "deliveries",
              "delivered_units", "carrier_realized_margin", "carrier_cash_change",
              "in_transit_cost", "stockout_periods")


if __name__ == "__main__":
    raise SystemExit(main())
