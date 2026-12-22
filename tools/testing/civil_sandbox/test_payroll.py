"""Focused paid-freight checks. Each engine invocation gets its own isolated civil project."""
from concurrent.futures import ThreadPoolExecutor
from copy import deepcopy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import network
from authored_inputs import compose, extract

HERE = Path(__file__).resolve().parent


def read_example(name):
    return json.loads((HERE/"examples"/name).read_text())


def events(report, kind):
    return [e for e in report["events"] if e["kind"] == kind]


class PaidFreight(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        s = read_example("payroll.json")
        cls.config = s
        cases = {"normal": s}

        def case(name, cycles):
            c = cases[name] = deepcopy(s)
            c["cycles"] = cycles
            return c

        case("carrier_short", 1)["accounts"]["freighter"] = 32  # fare 30 + purchase 3
        case("no_buyer", 3)["accounts"]["shop"] = 0
        case("uncrewed", 3)["civil_payments"]["captains"]["tea_haul"] = ""
        case("retail_short", 1)["accounts"]["captain"] = 18  # one unit costs 19
        actual, _ = compose(extract(), read_example("payroll_authored.input.json"))
        cases["authored"] = actual
        with ThreadPoolExecutor(max_workers=2) as pool:
            jobs = {name: pool.submit(network.execute, cfg) for name, cfg in cases.items()}
            cls.runs = {name: job.result() for name, job in jobs.items()}

    def test_paid_work_funds_repeated_retail(self):
        r = self.runs["normal"]
        paid, bought = events(r, "delivery"), events(r, "consume")
        wages = sum(leg["amount"] for e in paid for leg in e["legs"] if leg["dst"] == "captain")
        spending = sum(e["gross"] for e in bought)
        self.assertTrue(len(paid) >= 2 and len(bought) >= 2 and wages > 0)
        self.assertEqual(r["opening"]["balances"]["captain"], 0)
        self.assertEqual(wages-spending, r["final"]["balances"]["captain"])
        self.assertEqual(r["final"]["balances"]["treasury"],sum(e["tax"] for e in paid+bought))
        for row in r["periods"]:
            self.assertEqual(sum(row["balances"].values()), sum(self.config["accounts"].values()))
            self.assertEqual(row["sources"], r["opening"]["sources"])
            self.assertEqual(row["balances"]["escrow"], 30*sum(c["qty"] > 0 for c in row["cargo"].values()))

    def test_failure_is_atomic_and_unpaid_goods_stay_put(self):
        short = self.runs["carrier_short"]
        self.assertEqual(short["final"]["balances"], short["opening"]["balances"])
        self.assertEqual(short["final"]["ledger_sequence"], short["opening"]["ledger_sequence"])
        self.assertEqual(short["final"]["stock"], short["opening"]["stock"])
        poor = self.runs["no_buyer"]
        self.assertFalse(events(poor, "delivery"))
        self.assertEqual(poor["final"]["balances"]["escrow"], 30)
        self.assertEqual(poor["final"]["cargo"]["tea_haul"]["qty"], 1)
        self.assertEqual(poor["final"]["balances"]["operations"], 0)
        self.assertEqual(poor["final"]["balances"]["captain"], 0)
        bad = self.runs["retail_short"]
        self.assertEqual(events(bad, "consume_blocked")[0]["gross"], 19)
        self.assertFalse(events(bad, "consume"))
        self.assertEqual(bad["final"]["stock"]["port_shop"]["synth_milk_tea"], 1)
        self.assertEqual(bad["final"]["balances"]["captain"], 18)

    def test_uncaptained_trip_pays_no_wage(self):
        r = self.runs["uncrewed"]
        self.assertTrue(events(r, "delivery"))
        self.assertEqual(r["final"]["balances"]["operations"], 30*len(events(r, "delivery")))
        self.assertEqual(r["final"]["balances"]["captain"], 0)
        self.assertFalse(events(r, "consume"))

    def test_authored_profitable_batches_and_paid_consumption(self):
        r = self.runs["authored"]
        dispatch = {e["trip"]: e for e in events(r,"dispatch")}
        paid = events(r,"delivery")
        self.assertGreaterEqual(len(paid), 2)
        for sale in paid:
            purchase = dispatch[sale["trip"]]
            self.assertGreaterEqual(sale["qty"], 6)
            self.assertGreater(sale["net"]-purchase["cost"]-30, 0)
        self.assertGreaterEqual(len(events(r,"consume")), 2)
        self.assertEqual(r["final"]["sources"], r["opening"]["sources"])

    def test_fresh_cli_replay_and_segregated_accounts(self):
        r = self.runs["normal"]
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)/"report.json"
            p.write_text(json.dumps(r))
            replay = subprocess.run([sys.executable,str(HERE/"network.py"),"--replay",str(p)],
                                    capture_output=True,text=True,timeout=180,check=True)
            self.assertEqual(json.loads(replay.stdout),r)
        for key, val in (("escrow","shop"),("operations","treasury")):
            s = deepcopy(self.config)
            s["civil_payments"][key] = val
            with self.assertRaises(ValueError):
                network.validate(s)
        s = deepcopy(self.config)
        s["civil_payments"]["customers"]["tea"]["payer"] = "shop"
        with self.assertRaises(ValueError):
            network.validate(s)


if __name__ == "__main__":
    unittest.main()
