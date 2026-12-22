#!/usr/bin/env python3
"""Run or exactly replay a finite civilian production and paid-freight network."""
import argparse
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

from run import HERE, ROOT, SOURCES, canonical, digest, integer

SCRIPT = "tools/testing/civil_sandbox/network.gd"
MODEL = (*SOURCES[:-1], SCRIPT)
SUPPORT = "tools/testing/civil_sandbox/run.py"


def keys(obj, names, label):
    if not isinstance(obj, dict) or set(obj) != set(names.split()):
        raise ValueError(f"{label}: expected fields {names}")


def ident(name):
    if not isinstance(name, str) or re.fullmatch(r"[a-z][a-z0-9_]{0,63}", name) is None:
        raise ValueError(f"invalid identifier: {name!r}")


def mapping(obj, minimum, maximum, label):
    if not isinstance(obj, dict) or not minimum <= len(obj) <= maximum:
        raise ValueError(f"{label}: invalid mapping size")
    for name in obj:
        ident(name)


def validate(s):
    keys(s, "id seed cycles accounts treasury sites reserves routes demands", "network")
    ident(s["id"])
    integer(s["seed"], 0, 2**31-1, "seed")
    integer(s["cycles"], 1, 2000, "cycles")
    a, sites = s["accounts"], s["sites"]
    mapping(a, 4, 128, "accounts")
    for amount in a.values():
        integer(amount, 0, 10**9, "capitalization")
    if s["treasury"] not in a:
        raise ValueError("unknown treasury")
    mapping(sites, 2, 32, "sites")
    for site, row in sites.items():
        keys(row, "owner tax_bps goods", site)
        if row["owner"] not in a or row["owner"] == s["treasury"]:
            raise ValueError("site must have a named non-treasury account")
        integer(row["tax_bps"], 0, 10000, "tax_bps")
        mapping(row["goods"], 1, 32, "goods")
        for item, g in row["goods"].items():
            keys(g, "stock target base_price bias", item)
            integer(g["target"], 1, 10000, "target")
            integer(g["stock"], 0, 2*g["target"], "opening stock")
            integer(g["base_price"], 1, 100000, "base_price")
            if type(g["bias"]) not in (float, int) or not math.isfinite(g["bias"]) or not .4 <= g["bias"] <= 2.5:
                raise ValueError("invalid price bias")
    mapping(s["reserves"], 0, 32, "reserves")
    for site, amount in s["reserves"].items():
        if site not in sites:
            raise ValueError("reserve refers to unknown site")
        integer(amount, 0, 10**6, "opening reserve")
    mapping(s["routes"], 1, 64, "routes")
    for lane, r in s["routes"].items():
        keys(r, "origin destination item capacity delay carrier stock_goal", lane)
        o, d, i = r["origin"], r["destination"], r["item"]
        if o not in sites or d not in sites or i not in sites[o]["goods"] or i not in sites[d]["goods"]:
            raise ValueError(f"{lane}: unlisted endpoint or commodity")
        if r["carrier"] not in a or len({sites[o]["owner"], sites[d]["owner"], r["carrier"], s["treasury"]}) != 4:
            raise ValueError(f"{lane}: origin, recipient, carrier, treasury require distinct title")
        integer(r["capacity"], 0, 1000, "capacity")
        integer(r["delay"], 1, 2000, "delay")
        integer(r["stock_goal"], 0, 2*sites[d]["goods"][i]["target"], "stock_goal")
    mapping(s["demands"], 1, 32, "demands")
    for name, d in s["demands"].items():
        keys(d, "site item qty jitter every", name)
        if d["site"] not in sites or d["item"] not in sites[d["site"]]["goods"]:
            raise ValueError("demand refers to unlisted site or commodity")
        integer(d["qty"], 0, 1000, "demand qty")
        integer(d["jitter"], 0, 1000, "demand jitter")
        integer(d["every"], 1, 2000, "demand frequency")


def execute(s, godot="godot"):
    validate(s)
    binary = shutil.which(godot)
    if not binary:
        raise ValueError(f"Godot not found: {godot}")
    version = subprocess.check_output([binary, "--version"], text=True, timeout=15).strip()
    with tempfile.TemporaryDirectory(prefix="civil-network-") as tmp:
        work = Path(tmp)
        project = work/"model"
        hashes = {}
        for name in MODEL:
            p = project/name
            p.parent.mkdir(exist_ok=True, parents=True)
            b = (ROOT/name).read_bytes()
            p.write_bytes(b)
            hashes[name] = digest(b)
        (project/"project.godot").write_text('[application]\nconfig/name="Civil Network"\n[rendering]\nrenderer/rendering_method="gl_compatibility"\n')
        data = work/"input.json"
        data.write_text(canonical(s), encoding="utf-8")
        result = work/"output.json"
        env = dict(os.environ, **{k: str(work/k) for k in ("HOME","XDG_DATA_HOME","XDG_CONFIG_HOME","XDG_CACHE_HOME")})
        for command in (["--editor", "--import"], ["--script", "res://"+SCRIPT, "--", str(data), str(result)]):
            p = subprocess.run([binary,"--headless","--path",str(project),*command], capture_output=True,
                               timeout=120, text=True, env=env)
            logs = p.stdout + p.stderr
            if p.returncode or "SCRIPT ERROR:" in logs or "ERROR:" in logs:
                raise ValueError(f"civil network failed ({p.returncode}): {logs[-3500:]}")
        body = json.loads(result.read_text())
    return dict(schema_version=2, scenario=s, scenario_sha256=digest(canonical(s).encode()), engine=version,
                seed=s["seed"], cycles=s["cycles"], model_sha256=hashes, driver_sha256=digest(Path(__file__).read_bytes()),
                support_sha256={SUPPORT:digest((ROOT/SUPPORT).read_bytes())}, **body)


def set_int(config, setting):
    """Change an explicitly named integer leaf; never synthesize accounts, commodities or routes."""
    path, equal, raw = setting.partition("=")
    fields = path.split(".")
    if not equal or not raw or not re.fullmatch(r"-?[0-9]+", raw):
        raise ValueError(f"expected path.to.integer=N: {setting!r}")
    node = config
    for key in fields[:-1]:
        if not isinstance(node, dict) or key not in node:
            raise ValueError(f"unknown scenario key: {path!r}")
        node = node[key]
    last = fields[-1]
    if not isinstance(node, dict) or type(node.get(last)) is not int:
        raise ValueError(f"not an existing integer leaf: {path!r}")
    node[last] = int(raw)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    g = p.add_mutually_exclusive_group()
    g.add_argument("--scenario", type=Path, default=HERE/"examples/network.json")
    g.add_argument("--replay", type=Path)
    p.add_argument("--set", action="append", default=[], metavar="PATH=N", help="override a named integer scenario leaf (repeatable)")
    p.add_argument("--cycles", type=int)
    p.add_argument("--seed", type=int)
    p.add_argument("--godot", default="godot")
    p.add_argument("--output", type=Path)
    a = p.parse_args()
    try:
        original = json.loads((a.replay or a.scenario).read_text())
        overrides = {k: getattr(a,k) for k in ("cycles","seed") if getattr(a,k) is not None}
        if a.replay and (overrides or a.set):
            raise ValueError("replay cannot override frozen parameters")
        effective = original["scenario"] if a.replay else {**original,**overrides}
        seen = set(overrides)
        for item in a.set:
            path = item.partition("=")[0]
            if path in seen:
                raise ValueError(f"duplicate override: {path}")
            seen.add(path)
            set_int(effective,item)
        report = execute(effective, a.godot)
        if a.replay and canonical(report) != canonical(original):
            raise ValueError("network replay mismatch")
        out = canonical(report)+"\n"
        if a.output:
            a.output.write_text(out, encoding="utf-8")
        else:
            print(out, end="")
    except (ValueError, TypeError, KeyError, OSError, subprocess.SubprocessError) as exc:
        p.exit(1, f"{exc}\n")


if __name__ == "__main__":
    main()
