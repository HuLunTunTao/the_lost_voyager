#!/usr/bin/env python3
"""Reconcile a real civilian network, prove optimistic bounds, or run paired one-factor experiments."""
import argparse
import copy
import csv
import json
import os
from pathlib import Path
import subprocess
import sys

from audit import HERE, check, compare_replay, exact, read_json
from network_audit import summarize
from network_bounds import preflight
from sweep import MAX_RUNS, MAX_TICKS

OVERRIDES={"routes":{"capacity","delay","stock_goal"},"sites":{"tax_bps"},
           "demands":{"qty","every","jitter"},"reserves":None,"accounts":None}


def change(base,token):
    raw,sep,value=token.rpartition("="); path=raw.split(".")
    retail_lot = ("civil_payments" in base and len(path)==4 and path[:2]==["civil_payments","customers"] and path[-1]=="lot")
    check(sep and (retail_lot or path[0] in OVERRIDES),"case","expected routes.ID.capacity=N, demands.ID.qty=N, sites.ID.tax_bps=N, reserves.ID=N, accounts.ID=N or paid civil_payments.customers.ID.lot=N")
    fields=OVERRIDES.get(path[0])
    opening_stock = len(path)==5 and path[0]=="sites" and path[2]=="goods" and path[4]=="stock"
    check(retail_lot or opening_stock or (len(path)==(3 if fields else 2) and (not fields or path[-1] in fields)),"case","unknown parameter path")
    from network import set_int
    target=copy.deepcopy(base)
    set_int(target,token)
    check(target!=base,"case","no-op case")
    return target, raw+"="+str(int(value))



def experiments(cfg,seeds,cases,godot,*,paid=False):
    import network
    network.validate(cfg)
    exact("civil_payments" in cfg,paid,"experiment.payment_schema")
    if paid:
        from paid_compare import assert_single_change, stats as analyze
        check(cases,"plan","a paid comparison needs at least one declared change")
    else:
        analyze=summarize
    check(len(seeds)==len(set(seeds)) and seeds,"plan","duplicate or absent seed")
    variants={}
    for token in cases:
        test,label=change(cfg,token)
        check(label not in variants,"plan","duplicate case")
        network.validate(test); variants[label]=test
    count=len(seeds)*(2+len(variants))
    check(count<=MAX_RUNS and count*cfg["cycles"]<=MAX_TICKS,"plan","batch exceeds simulation/tick budget")
    for seed in seeds:
        network.validate({**cfg,"seed":seed})
    result={"input":cfg,"seeds":seeds,"simulator_runs":count,"rows":[],"runs":[]}
    provenance=None
    for seed in seeds:
        inputs={**cfg,"seed":seed}
        baseline=network.execute(inputs,godot)
        metrics=analyze(baseline,inputs)
        compare_replay(baseline,network.execute(inputs,godot))
        if paid:
            metrics["replay_checked"]=True
        for label,case in [("baseline",None),*variants.items()]:
            if case is None:
                report,stats=baseline,metrics
            else:
                definition={**case,"seed":seed}; report=network.execute(definition,godot)
                if paid:
                    assert_single_change(baseline["scenario"],report["scenario"],label)
                stats=analyze(report,definition)
                if not label.startswith("demands."):
                    stream=lambda r:[(e["cycle"],e["demand_id"],e["qty"]) for e in r["events"] if e["kind"]=="demand"]
                    exact(stream(report),stream(baseline),"matched realized demand")
            identity={k:report[k] for k in ("engine","driver_sha256","support_sha256","model_sha256")}
            check(provenance is None or identity==provenance,"batch","support, driver, model or engine changed")
            provenance=identity
            row={"seed":seed,"case":label,"trace":stats["trace_fingerprint"],"baseline_trace":metrics["trace_fingerprint"]}
            for key,n in stats["totals"].items():
                row[key]=n; row["delta_"+key]=n-metrics["totals"][key]
            # Product units are nonfungible. Emit per-buyer figures rather than a combined consumption number.
            for did in sorted(stats["unmet"]):
                for name in ("consumed","unmet"):
                    row[f"{did}.{name}"]=stats[name][did]
                    row[f"{did}.delta_{name}"]=stats[name][did]-metrics[name][did]
            result["rows"].append(row)
            result["runs"].append({"seed":seed,"case":label,"summary":stats})
    if paid:
        result.update(schema_version=3,replayed_baselines=len(seeds))
    result["provenance"]=provenance
    return result


def main(argv=None):
    import network
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--paid",action="store_true",help="schema 3 only: wages, escrow and paid retail; default mode requires schema 2")
    ap.add_argument("--scenario",type=Path)
    ap.add_argument("--godot",default=os.environ.get("GODOT","godot"))
    ap.add_argument("--cycles",type=int)
    ap.add_argument("--seed",type=int,action="append")
    ap.add_argument("--case",action="append",default=[],help="repeat separate single-factor variants (e.g. routes.NAME.capacity=2)")
    ap.add_argument("--report",type=Path,help="audit a previously recorded network matching the specified inputs")
    ap.add_argument("--bounds-only",action="store_true",help="no simulator: static independent optimistic ceilings")
    ap.add_argument("--output",type=Path)
    ap.add_argument("--csv",type=Path)
    a=ap.parse_args(argv)
    if a.scenario is None:
        a.scenario=HERE/"examples"/("payroll.json" if a.paid else "network.json")
    try:
        paths=[p.resolve() for p in (a.scenario,a.report,a.output,a.csv) if p]
        check(len(set(paths))==len(paths),"paths","inputs and outputs must be distinct")
        cfg=read_json(a.scenario)
        if a.cycles is not None:
            cfg["cycles"]=a.cycles
        network.validate(cfg)
        exact("civil_payments" in cfg,a.paid,"experiment.payment_schema")
        seeds=a.seed or [cfg["seed"]]
        if a.report or a.bounds_only:
            check(not (a.report and a.bounds_only) and not a.case and not a.csv and len(seeds)==1,"options","offline modes take one case, no CSV")
            cfg={**cfg,"seed":seeds[0]}; network.validate(cfg)
            if a.paid:
                from paid_compare import bounds, stats
            else:
                bounds,stats=preflight,summarize
            result=stats(read_json(a.report),cfg) if a.report else {"input":cfg,"bounds":bounds(cfg)}
        else:
            result=experiments(cfg,seeds,a.case,a.godot,paid=a.paid)
        if a.csv:
            with a.csv.open("w",newline="",encoding="utf-8") as f:
                w=csv.DictWriter(f,fieldnames=list(result["rows"][0])); w.writeheader(); w.writerows(result["rows"])
        out=json.dumps(result,ensure_ascii=False,indent=2,sort_keys=True)+"\n"
        if a.output:
            a.output.write_text(out,encoding="utf-8")
        else:
            print(out,end="")
        return 0
    except (ValueError,OSError,TypeError,KeyError,subprocess.SubprocessError) as exc:
        print(f"CIVIL NETWORK ANALYSIS FAILED: {exc}",file=sys.stderr)
        return 1


if __name__=="__main__":
    raise SystemExit(main())
