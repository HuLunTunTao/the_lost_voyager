#!/usr/bin/env python3
"""Run the real isolated civilian scenario, then check that modified traces are rejected."""
import copy
import os
import unittest

from audit import AuditError, HERE, compare_replay, compare_reports, read_json, summarize
from run import execute


class EconomicAuditTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.scenario = read_json(HERE / "examples/baseline.json")
        cls.report = execute(cls.scenario, os.environ.get("GODOT", "godot"))

    def rejects(self, edit, message):
        changed = copy.deepcopy(self.report)
        edit(changed)
        with self.assertRaisesRegex(AuditError, message):
            summarize(changed, self.scenario)

    def test_measured_cash_is_not_margin_when_an_unpaid_shipment_exists(self):
        m = summarize(self.report, self.scenario)
        self.assertGreater(m["deliveries"], 0)
        self.assertGreater(m["tax_receipts"], 0)
        self.assertGreater(m["in_transit_cost"], 0)
        self.assertEqual(m["carrier_realized_margin"] - m["carrier_cash_change"], m["in_transit_cost"])
        self.assertEqual(m["demand"], m["consumed"] + m["unmet"])
        self.assertEqual(sum(m["cash_change_by_account"].values()), 0)

    def test_false_success_cannot_hide_extra_or_missing_goods(self):
        self.rejects(lambda r: r["periods"][0]["stock"]["green_ear"].update(culture_base=42), "T1.stock")
        self.rejects(lambda r: r["periods"][0]["reserve"].update(green_ear=900), "T1.reserve")
        self.rejects(lambda r: r["periods"][0]["wip"]["inputs"].update(fusion_cell=True), "wip.inputs")
        self.rejects(lambda r: r["events"].remove(next(e for e in r["events"] if e["kind"] == "blocked")), "source_stockout")

    def test_false_success_cannot_hide_wrong_payee_replayed_leg_or_tax(self):
        def first(r, kind):
            return next(e for e in r["events"] if e["kind"] == kind)
        self.rejects(lambda r: first(r, "delivery")["legs"][0].update(dst="treasury"), "legs.*dst")
        self.rejects(lambda r: first(r, "dispatch")["legs"][0].update(seq=2), "legs.*seq")
        self.rejects(lambda r: first(r, "delivery").update(tax=0), "invoice")
        self.rejects(lambda r: r["periods"][0].update(ledger_sequence=8), "T1.ledger_sequence")

    def test_missing_wrong_scenario_or_modified_code_provenance_is_not_accepted(self):
        self.rejects(lambda r: r["periods"].pop(), "periods.length")
        self.rejects(lambda r: r["scenario"].update(seed=1234), "requested input")
        self.rejects(lambda r: r.pop("driver_sha256"), "driver_sha256")
        self.rejects(lambda r: r["model_sha256"].update({"not-a-source": "x"}), "model_sha256.paths")

    def test_replay_and_comparison_guards(self):
        changed = copy.deepcopy(self.report)
        changed["final"]["backlog"] += 1
        with self.assertRaisesRegex(AuditError, "replay.fingerprint"):
            compare_replay(self.report, changed)
        changed["scenario"]["capacity"] += 1
        with self.assertRaisesRegex(AuditError, "comparison.scenario"):
            compare_reports(self.report, changed, {"tax_bps"})
        next(e for e in changed["events"] if e["kind"] == "demand")["qty"] += 1
        with self.assertRaisesRegex(AuditError, "demand_stream"):
            compare_reports(self.report, changed, {"capacity"})


if __name__ == "__main__":
    unittest.main()
