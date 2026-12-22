#!/usr/bin/env python3
"""Export authored civilian opening markets. No full game, save, AI or economic simulation."""
import argparse
import copy
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[3]
RPG = "scripts/rpg/"
GOODS = ("red_iron_ore", "fusion_cell", "compute_chip", "synth_milk_tea",
         "culture_base", "fusion_feedstock", "recovered_substrate")


def one(pattern, source):
    rows = re.findall(pattern, source, re.M)
    if len(rows) != 1:
        raise ValueError("missing or ambiguous authored declaration: " + pattern)
    return rows[0]


def function(source, name):
    # Includes only the top-level function's indented body, never adjacent declarations.
    return one(r"^((?:static )?func " + name + r"\([^\n]+:\n(?:\t[^\n]*\n|\n)+)", source).rstrip()


def constants(source, names):
    return "\n".join(one(r"^(const " + n + r" := (?:\{\n(?:\t[^\n]*\n)*\}|[^\n]+))$", source)
                     for n in names)


def extract(root=ROOT, godot="godot"):
    evidence = {}

    def read(path):
        data = (root/path).read_bytes()
        evidence[path] = hashlib.sha256(data).hexdigest()
        return data.decode()

    catalog = read(RPG + "rpg_catalog.gd")
    keys = json.loads(read("resource/rpg/knowledge/world_catalog.json"))
    if keys.get("schema") != 2 or not isinstance(keys.get("keys"), list):
        raise ValueError("unexpected world catalog schema")
    stations = [k[8:] for k in keys["keys"] if isinstance(k, str) and k.startswith("station/")]
    if not stations or len(stations) != len(set(stations)):
        raise ValueError("empty or duplicate authored station keys")
    prices = {}
    for item in GOODS:
        name = f"resource/rpg/commodities/{item}.tres"
        if f'"res://{name}"' not in function(catalog, "build_commodities"):
            raise ValueError("commodity no longer registered: " + item)
        body = read(name).split("\n[resource]\n")
        if len(body) != 2 or one(r'^id = &"([^"]+)"$', body[1]) != item:
            raise ValueError("commodity identity mismatch: " + item)
        price = int(one(r"^base_price = (\d+)$", body[1]))
        if price < 1:
            raise ValueError("invalid base price: " + item)
        prices[item] = {"base_price": price}

    # Evaluate the actual market initializer and civilian configure methods in a small,
    # temporary Godot project. Station identity and commodity price are the only inputs.
    probe = (Path(__file__).with_name("authored_probe.gd.in")).read_text()
    probe += "\n" + constants(catalog, ("STOCK_ORDER", "OPENING_STOCK")) + "\n" + function(catalog, "build_markets")
    for adapter in ("refinery", "fabrication", "provisioning"):
        a = read(RPG + f"civilian_{adapter}.gd")
        if adapter == "provisioning":
            model = read(RPG + "civil_domain/provisioning_model.gd")
            names = re.findall(r'^const (\w+) := &"[a-z_]+"$', model, re.M)
            declarations = constants(model, (*names, "SOURCES", "RECIPES"))
            if not re.search(r"^\s*stored\[site\]\s*=\s*SOURCES\[site\]\.limit\s*$", function(model, "_init"), re.M):
                raise ValueError("opening provisioning reserve is no longer the authored source limit")
            methods = function(a, "configure") + "\n" + function(a, "_enable_market")
        else:
            declarations = constants(a, ("SOURCE", "DEST", "FEED"))
            methods = function(a, "configure")
        code = (declarations + "\n" + methods).replace("s: UniverseState", "s: MarketTable")
        probe += "\n\nclass " + adapter.capitalize() + ":\n" + "\n".join("\t"+s if s else "" for s in code.splitlines())
    market = read(RPG + "station_market_state.gd")
    with tempfile.TemporaryDirectory(prefix="civil-authored-") as tmp:
        d = Path(tmp)
        (d/"project.godot").write_text('[application]\nconfig/name="Civil Market Authoring"\n')
        (d/"market.gd").write_text(market)
        (d/"probe.gd").write_text(probe + "\n")
        (d/"in.json").write_text(json.dumps({"sites": stations, "prices": prices}))
        env = dict(os.environ, **{k: str(d/k) for k in ("HOME","XDG_DATA_HOME","XDG_CONFIG_HOME","XDG_CACHE_HOME")})
        p = subprocess.run([godot, "--headless", "--path", tmp, "--script", "res://probe.gd"],
                           env=env, text=True, capture_output=True, timeout=30)
        if p.returncode or "ERROR:" in p.stdout+p.stderr or not (d/"out.json").exists():
            raise ValueError("authored market probe failed: " + (p.stdout+p.stderr)[-2500:])
        manifest = json.loads((d/"out.json").read_text())
    if not manifest["markets"] or not manifest["sources"] or not manifest["recipes"]:
        raise ValueError("empty authored market, source or recipe table")
    for name, source in manifest["sources"].items():
        if source["item"] not in manifest["markets"].get(name, {}):
            raise ValueError("authored source absent from market: " + name)
    for name, recipe in manifest["recipes"].items():
        if not (set(recipe["inputs"]) | {recipe["item"]}) <= set(manifest["markets"].get(recipe["site"], {})):
            raise ValueError("authored recipe goods absent from market: " + name)
    return dict(schema=1, source_sha256=evidence, probe_sha256=hashlib.sha256((probe+"\n").encode()).hexdigest(),
                engine=subprocess.check_output([godot, "--version"], text=True, timeout=15).strip(), **manifest)


def compose(manifest, scenario, assumed_sites=(), substitutions=()):
    out = copy.deepcopy(scenario)
    renamed = {}
    for choice in substitutions:
        old, sep, new = choice.partition("=")
        if not sep or old not in out["sites"] or old in manifest["markets"] or new in out["sites"] or new not in manifest["markets"]:
            raise ValueError("replacement requires a scenario-only site and an unused authored site: " + choice)
        out["sites"][new] = out["sites"].pop(old)
        for route in out["routes"].values():
            for end in ("origin", "destination"):
                if route[end] == old:
                    route[end] = new
        for demand in out["demands"].values():
            if demand["site"] == old:
                demand["site"] = new
        if old in out["reserves"]:
            out["reserves"][new] = out["reserves"].pop(old)
        renamed[old] = new
    assumed = set(assumed_sites)
    if not assumed <= set(out["sites"]) - set(manifest["markets"]):
        raise ValueError("--assume-site accepts only explicitly supplied non-catalog markets")
    used = []
    reserves = {}
    for site, row in out["sites"].items():
        if site in assumed:
            continue
        for item in row["goods"]:
            try:
                row["goods"][item] = manifest["markets"][site][item].copy()
            except KeyError:
                raise ValueError(f"no authored civilian market row: {site}/{item}") from None
            used.append(f"{site}/{item}")
        for recipe in manifest["recipes"].values():
            if recipe["site"] == site and recipe["item"] in row["goods"] and not set(recipe["inputs"]) <= row["goods"].keys():
                raise ValueError("missing authored recipe operand at " + site)
        source = manifest["sources"].get(site)
        if source and source["item"] in row["goods"]:
            reserves[site] = source["limit"]
    if set(out["reserves"]) - reserves.keys():
        raise ValueError("cannot derive non-authored reserve")
    out["reserves"] = reserves
    from network import validate
    validate(out)
    return out, dict(authored_market_rows=sorted(used), authored_reserves=sorted(reserves),
                     assumed_sites=sorted(assumed), replaced_sites=renamed, scenario_only=["accounts","ownership","taxes","routes","demand","seed","cycles"])


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--godot", default="godot")
    p.add_argument("--manifest", type=Path, required=True)
    p.add_argument("--scenario", type=Path)
    p.add_argument("--output", type=Path)
    p.add_argument("--assume-site", action="append", default=[])
    p.add_argument("--replace-site", action="append", default=[], metavar="SCENARIO=AUTHORED")
    a = p.parse_args()
    if bool(a.output) != bool(a.scenario) or ((a.assume_site or a.replace_site) and not a.scenario):
        p.error("--scenario and --output are a pair; --assume-site requires both")
    ins = {v.resolve() for v in (a.scenario,) if v}
    outs = [v.resolve() for v in (a.output, a.manifest) if v]
    if len(set(outs)) != len(outs) or any(v in ins for v in outs):
        p.error("input, scenario output, and manifest must be distinct files")
    try:
        m = extract(godot=a.godot)
        if any(v == (ROOT / name).resolve() for v in outs for name in m["source_sha256"]):
            raise ValueError("refusing to overwrite authoritative source data")
        if a.scenario:
            result, m["composition"] = compose(m, json.loads(a.scenario.read_text()), a.assume_site, a.replace_site)
            a.output.write_text(json.dumps(result, ensure_ascii=False, indent=2)+"\n")
        a.manifest.write_text(json.dumps(m, ensure_ascii=False, indent=2)+"\n")
    except (OSError, ValueError, KeyError, subprocess.TimeoutExpired) as e:
        p.exit(1, str(e)+"\n")


if __name__ == "__main__":
    main()
