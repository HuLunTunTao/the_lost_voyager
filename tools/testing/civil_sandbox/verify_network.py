#!/usr/bin/env python3
"""Run the public V2 CLI against real civilian production scripts, no game scenes."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from copy import deepcopy
import json
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default="godot")
    args = parser.parse_args()
    s = json.loads((HERE/"examples/network.json").read_text())
    with tempfile.TemporaryDirectory(prefix="civil-net-check-") as td:
        tmp = Path(td)

        def invoke(name, *params, ok=True):
            path = tmp/(name+".json")
            p = subprocess.run([sys.executable,str(HERE/"network.py"),"--godot",args.godot,*map(str,params),
                                "--output",str(path)],capture_output=True,text=True,timeout=180)
            if (p.returncode == 0) != ok:
                raise AssertionError(f"{name}: {p.returncode} {p.stderr[-1200:]}")
            return json.loads(path.read_text()) if ok else p.stderr

        def config(name, obj):
            path = tmp/(name+"-input.json")
            path.write_text(json.dumps(obj))
            return ["--scenario",path]

        all_lines = deepcopy(s)
        for site in ("summer_port","tide_port","qiming_station"):
            all_lines["sites"][site] = node = deepcopy(s["sites"]["green_ear"])
            node["goods"]["culture_base"]["stock"] = 8
            node["goods"]["fusion_cell"]["stock"] = 8
        all_lines["sites"]["qiming_station"]["goods"].update({k:deepcopy(v) for k,v in
                s["sites"]["pier_seven"]["goods"].items() if k != "fusion_cell"})
        all_lines["sites"]["qiming_station"]["goods"]["recovered_substrate"]["stock"] = 8
        all_lines["reserves"]["summer_port"] = 2

        reserve = deepcopy(s)
        reserve["sites"]["green_ear"]["goods"]["culture_base"]["target"] = 3
        reserve["sites"]["depot"]["goods"]["culture_base"] = {"stock":8,"target":8,"base_price":4,"bias":1}
        reserve["routes"]["cultures"] = dict(origin="depot",destination="green_ear",item="culture_base",
                    carrier="carrier",capacity=4,delay=4,stock_goal=6)
        reserve["routes"]["cultures_two"] = deepcopy(reserve["routes"]["cultures"])

        specs = {
            "normal":[], "dry":["--set","sites.shepherd.goods.fusion_feedstock.stock=0"],
            "blocked":["--set","accounts.bottler=0","--set","routes.cells_west.capacity=0"],
            "cash":["--cycles","3","--set","accounts.carrier=46"],
            "reserve":config("reserve",reserve), "all":config("all",all_lines),
        }
        reports = {}
        with ThreadPoolExecutor(max_workers=2) as pool:
            queued = {k:pool.submit(invoke,k,*v) for k,v in specs.items()}
            reports.update({k:f.result() for k,f in queued.items()})
        base = reports["normal"]
        final = base["final"]
        checks = []

        def expect(result, label):
            if not result:
                raise AssertionError(label)
            checks.append(label)

        def evt(report, kind):
            return [e for e in report["events"] if e["kind"] == kind]

        expect(set(final["orders"]) == {"shepherd_cell","green_drink","pier_chip"}
               and min(o["batches"] for o in final["orders"].values()) >= 2,
               "upstream and both downstream factories finish repeated actual batches")
        expect(min(sum(e["route"]==r for e in evt(base,"delivery")) for r in s["routes"]) >= 2
               and min(final["consumed"].values()) > 0, "repeated paid transfers on every link + final consumption")
        expect(all(sum(p["balances"].values()) == p["external_net"] == sum(s["accounts"].values())
                   and min(p["balances"].values()) >= 0 for p in base["periods"]), "all account money remains named and finite")
        expect(sum(e["tax"] for e in evt(base,"delivery")) == final["balances"]["treasury"] > 0,
               "all intermediate and final taxes enter treasury")
        dry = reports["dry"]["final"]
        expect(not any(o["batches"] for o in dry["orders"].values()) and not any(dry["consumed"].values()),
               "loss of upstream feedstock starves both downstream sectors, no synthetic replacement")
        blocked = reports["blocked"]
        expect(blocked["final"]["cargo"]["cells_east"]["qty"] > 0 and not evt(blocked,"delivery")
               and not any(blocked["final"]["consumed"].values()) and {e["reason"] for e in evt(blocked,"blocked")}
               >= {"buyer_cash","capacity"}, "zero-cash factory retains no unpaid cargo, zero-capacity sibling gets no shipment")
        expect(blocked["final"]["ledger_sequence"] == blocked["opening"]["ledger_sequence"]+1
               and blocked["final"]["balances"]["treasury"] == 0, "rejected attempts do not transfer money or assess tax")
        constrained = reports["cash"]
        expect(len(evt(constrained,"dispatch")) == 1 and constrained["final"]["balances"]["carrier"] == 0
               and any(e["reason"]=="carrier_cash" for e in evt(constrained,"blocked")),
               "simultaneous dispatches share carrier money, not a separate budget per lane")
        r = reports["reserve"]
        expect(any(e["route"].startswith("cultures") for e in evt(r,"delivery")) and
               all(p["stock"]["green_ear"]["culture_base"]+sum(p["cargo"][k]["qty"] for k in ("cultures","cultures_two"))
                   <= 6 for p in r["periods"]), "two incoming lanes reserve one destination; finite local releases respect the same slots")
        expect(len(reports["all"]["final"]["orders"]) == 7 and all(o["batches"]>=1 for o in reports["all"]["final"]["orders"].values()),
               "all seven native recipes including two at Qiming share normal market and material limits")
        bad = tmp/"edited.json"
        altered = deepcopy(base)
        altered["events"][-1]["qty"] = -1
        bad.write_text(json.dumps(altered))
        replay = invoke("replay","--replay",tmp/"normal.json")
        expect(replay==base and (tmp/"normal.json").read_bytes()==(tmp/"replay.json").read_bytes(),
               "fresh engine replay reproduces every byte")
        expect("replay mismatch" in invoke("tamper","--replay",bad,ok=False), "edited outcomes rejected on replay")
        expect("reserve" in invoke("excess","--set","reserves.green_ear=99999",ok=False),"out-of-world reserve rejected")
        expect("not an existing integer leaf" in invoke("bad_option","--set","accounts.nobody=8",ok=False),
               "parameter sweep cannot fabricate a new account")
        print(f"CIVIL_NETWORK checks={len(checks)} failures=0; deliveries={len(evt(base,'delivery'))}; "
              f"consumed={final['consumed']}; tax={final['balances']['treasury']}")


if __name__ == "__main__":
    main()
