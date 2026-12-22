"""Paired acceptance: a funded retail purchase of the hauled good must cause a later reorder."""
from concurrent.futures import ThreadPoolExecutor
from copy import deepcopy
import json
from pathlib import Path
import unittest

from authored_inputs import compose, extract
from network import execute
from paid_audit import summarize


class RetailReorder(unittest.TestCase):
    def test_matched_controls_and_paid_reorder(self):
        template = json.loads((Path(__file__).parent/"examples/retail_reorder.input.json").read_text())
        funded, _ = compose(extract(), template)
        no_demand, no_cash = deepcopy(funded), deepcopy(funded)
        no_demand["demands"]["retail_tea"]["qty"] = 0
        # Change only the named payer; even per-account opening balances remain identical.
        no_cash["civil_payments"]["customers"]["retail_tea"]["payer"] = "unfunded_buyer"
        cases = (funded, no_demand, no_cash)
        with ThreadPoolExecutor(max_workers=2) as pool:
            normal, zero, broke = runs = list(pool.map(execute, cases))
        audits = [summarize(r, s) for r, s in zip(runs, cases)]
        lane = funded["routes"]["bottled_tea"]
        src, dst, item = lane["origin"], lane["destination"], lane["item"]
        self.assertEqual(funded["demands"]["retail_tea"]["item"], item)
        self.assertEqual(funded["demands"]["retail_tea"]["site"], dst)
        for r in runs:
            self.assertEqual(r["opening"], normal["opening"])
            self.assertEqual(r["final"]["sources"], r["opening"]["sources"])
        self.assertEqual([a["totals"]["deliveries"] for a in audits[1:]], [0, 1])
        self.assertEqual(broke["final"]["stock"][dst][item], lane["stock_goal"])
        self.assertEqual(broke["final"]["consumed"]["retail_tea"], 0)
        self.assertGreater(broke["final"]["backlog"]["retail_tea"], 0)

        purchases = {e["trip"]:e for e in normal["events"] if e["kind"]=="dispatch"}
        deliveries = [e for e in normal["events"] if e["kind"]=="delivery"]
        self.assertGreaterEqual(len(deliveries), 3)
        for sale in deliveries[:3]:
            purchase = purchases[sale["trip"]]
            self.assertGreaterEqual(sale["qty"], 6)
            self.assertGreater(sale["net"]-sum(leg["amount"] for leg in purchase["legs"]), 0)
        third = purchases[3]
        causal = [e for e in normal["events"] if e["cycle"]==third["cycle"] and e["kind"] in ("delivery","consume","dispatch")]
        self.assertEqual([e["kind"] for e in causal], ["delivery","consume","dispatch"])
        self.assertEqual([e["item"] for e in causal], [item]*3)
        self.assertEqual([e["qty"] for e in causal], [6]*3)
        self.assertEqual(causal[1]["payer"], "retail_buyer")
        paid_qty = normal["final"]["consumed"]["retail_tea"]
        self.assertEqual(paid_qty-normal["opening"]["stock"][dst][item],
                         sum(e["qty"] for e in deliveries))
        self.assertEqual(normal["final"]["stock"][dst][item], 0)
        self.assertTrue(any(e["kind"]=="blocked" and e["reason"]=="source_stock" for e in normal["events"]))
        self.assertEqual(normal["final"]["stock"][src]["fusion_cell"], 0)


if __name__ == "__main__":
    unittest.main()
