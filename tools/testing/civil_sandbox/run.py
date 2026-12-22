#!/usr/bin/env python3
"""Run one deterministic civilian production/haul/sale scenario, without game runtime assets."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = (
    "scripts/rpg/civil_domain/provisioning_model.gd", "scripts/rpg/industry_order.gd",
    "scripts/rpg/station_market_state.gd", "scripts/rpg/account_ledger.gd",
    "scripts/rpg/funds_journal.gd", "scripts/rpg/regional_state.gd",
    "scripts/rpg/regional_sale_quote.gd", "scripts/rpg/civil_domain/sale_settlement.gd",
    "tools/testing/civil_sandbox/scenario.gd",
)
RANGES = {"cycles": (1, 2000), "seed": (0, 2**31 - 1), "tax_bps": (0, 10000),
          "demand": (0, 1000), "demand_jitter": (0, 1000), "demand_every": (1, 2000),
          "capacity": (0, 1000), "delay": (1, 2000), "buyer_cash": (0, 10**9),
          "carrier_cash": (0, 10**9)}


def canonical(data):
    return json.dumps(data, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)


def digest(value):
    return hashlib.sha256(value).hexdigest()


def integer(value, low, high, label):
    if type(value) is not int or not low <= value <= high:
        raise ValueError(f"{label} must be an integer in [{low}, {high}]")


def validate(s):
    if not isinstance(s, dict) or set(s) != set(RANGES) | {"id","recipe","route","markets","demand_events"}:
        raise ValueError("invalid scenario keys; see examples/baseline.json")
    for key, (lo, hi) in RANGES.items():
        integer(s[key], lo, hi, key)
    for key in ["id", "recipe"]:
        if not isinstance(s[key], str) or not s[key] or len(s[key]) > 100:
            raise ValueError(f"invalid {key}")
    route, sites = s["route"], s["markets"]
    if not isinstance(route, dict) or set(route) != {"origin", "destination", "item"} or not all(
            isinstance(v, str) and 0 < len(v) <= 100 for v in route.values()):
        raise ValueError("route must name an origin, destination and traded item")
    if route["origin"] == route["destination"] or not isinstance(sites, dict) or set(sites) != {
            route["origin"], route["destination"]}:
        raise ValueError("scenario needs exactly two distinct endpoint markets")
    for site, goods in sites.items():
        if not isinstance(goods, dict) or not 1 <= len(goods) <= 20 or route["item"] not in goods:
            raise ValueError(f"{site}: missing traded good or bad catalog size")
        for item, row in goods.items():
            if not item or len(item) > 100 or not isinstance(row, dict) or set(row) != {"stock","target","base_price","bias"}:
                raise ValueError(f"{site}/{item}: invalid market definition")
            integer(row["target"], 1, 10000, "target")
            integer(row["stock"], 0, 2 * row["target"], "opening stock")
            integer(row["base_price"], 1, 100000, "base_price")
            if type(row["bias"]) not in (int, float) or not math.isfinite(row["bias"]) or not .4 <= row["bias"] <= 2.5:
                raise ValueError("bias outside StationMarketState bounds")
    if not isinstance(s["demand_events"], list) or len(s["demand_events"]) > 2000:
        raise ValueError("invalid demand_events")
    last = 0
    for e in s["demand_events"]:
        if not isinstance(e, dict) or set(e) != {"cycle", "qty"}:
            raise ValueError("demand event must contain exactly cycle and qty")
        integer(e["cycle"], last + 1, 2000, "event cycle")
        integer(e["qty"], 0, 1000, "event qty")
        last = e["cycle"]


def isolated_report(scenario, godot, *, sources, entry, schema, driver):
    """Import only the pinned civilian scripts in a fresh HOME, then run one report entry."""
    if entry not in sources:
        raise ValueError("entry must belong to the pinned source manifest")
    binary = shutil.which(godot)
    if not binary:
        raise ValueError(f"Godot binary not found: {godot}")
    version = subprocess.check_output([binary, "--version"], text=True, timeout=15).strip()
    with tempfile.TemporaryDirectory(prefix="voyager-civil-") as tmp:
        work = Path(tmp)
        project = work / "model"
        src_hash = {}
        for name in sources:
            data = (ROOT / name).read_bytes()
            src_hash[name] = digest(data)
            dest = project / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(data)
        (project / "project.godot").write_text('[application]\nconfig/name="Civil Lab"\n'
            '[rendering]\nrenderer/rendering_method="gl_compatibility"\n', encoding="utf-8")
        effective = canonical(scenario)
        config, result = work / "input.json", work / "report.json"
        config.write_text(effective, encoding="utf-8")
        env = os.environ.copy()
        env.update({k: str(work / k) for k in ("HOME","XDG_DATA_HOME","XDG_CONFIG_HOME","XDG_CACHE_HOME")})
        for args in (["--editor", "--import"],
                     ["--script", "res://" + entry, "--", str(config), str(result)]):
            proc = subprocess.run([binary, "--headless", "--path", str(project), *args], env=env,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=120)
            if proc.returncode or "SCRIPT ERROR:" in proc.stdout or "ERROR:" in proc.stdout:
                raise ValueError(f"civil sandbox failed ({proc.returncode}):\n{proc.stdout[-3000:]}")
        if not result.is_file():
            raise ValueError("civil sandbox exited without a report")
        body = json.loads(result.read_text(encoding="utf-8"))
    return dict(schema_version=schema, scenario=scenario, scenario_sha256=digest(effective.encode()),
                model_sha256=src_hash, driver_sha256=digest(Path(driver).read_bytes()), engine=version, seed=scenario["seed"], cycles=scenario["cycles"], **body)


def execute(scenario, godot="godot"):
    validate(scenario)
    return isolated_report(scenario, godot, sources=SOURCES, entry="tools/testing/civil_sandbox/scenario.gd",
                           schema=1, driver=__file__)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--scenario", type=Path, help="scenario JSON; defaults to examples/baseline.json")
    group.add_argument("--replay", type=Path, help="rerun from report inputs and require identical results")
    parser.add_argument("--godot", default="godot")
    parser.add_argument("--output", type=Path, help="report destination; otherwise print JSON")
    for key in RANGES:
        parser.add_argument("--" + key.replace("_", "-"), type=int)
    args = parser.parse_args()
    try:
        overrides = {k: getattr(args, k) for k in RANGES if getattr(args, k) is not None}
        if args.replay and overrides:
            raise ValueError("replay cannot override frozen parameters")
        path = args.replay or args.scenario or HERE / "examples/baseline.json"
        original = json.loads(path.read_text(encoding="utf-8"))
        scenario = original["scenario"] if args.replay else original
        report = execute({**scenario, **overrides}, args.godot)
        if args.replay and canonical(report) != canonical(original):
            raise ValueError("replay mismatch (scenario, inputs, engine, or outcomes differ)")
        payload = canonical(report) + "\n"
        if args.output:
            args.output.write_text(payload, encoding="utf-8")
        else:
            sys.stdout.write(payload)
    except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as exc:
        parser.exit(1, f"{exc}\n")


if __name__ == "__main__":
    main()
