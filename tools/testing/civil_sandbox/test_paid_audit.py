"""A real paid trace, a wage-funded multistage chain and fail-closed counterexamples."""
from copy import deepcopy
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import audit
import network
import network_audit
import run
from paid_audit import summarize


class PaidAuditTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.godot = os.environ.get("GODOT","godot")
        cls.cfg = audit.read_json(audit.HERE/"examples/payroll.json")
        cls.report = network.execute(cls.cfg, cls.godot)

    def test_checkout_is_wage_funded_but_the_finite_carrier_loses_money(self):
        replay = network.execute(self.cfg, self.godot)
        result = summarize(self.report,self.cfg,replay)
        net = result["cash_change_breakdown"]["captain"]
        self.assertEqual(self.cfg["accounts"]["captain"],0)
        self.assertEqual(net["船长工资"],260)
        self.assertEqual(result["retail_spend"]["tea"],247)
        self.assertEqual(result["unmet"]["tea"],23)
        self.assertEqual(result["carrier_freight_margin"]["freighter"],-242)
        self.assertTrue(result["replay_checked"])
        self.assertEqual(sum(result["cash_changes"].values()),0)
        with self.assertRaisesRegex(ValueError,"payment_schema|schema_version"):
            network_audit.summarize(self.report,self.cfg)

    def test_shared_finite_upstream_materials_feed_two_real_paid_outlets(self):
        cfg = audit.read_json(audit.HERE/"examples/network.json")
        captains = {k:"pilot_"+k for k in cfg["routes"]}
        cfg["accounts"].update({v:0 for v in captains.values()},escrow=0,operations=0)
        cfg["civil_payments"] = {"escrow":"escrow","operations":"operations",
            "captains":captains,
            "customers":{"tea":{"payer":captains["cells_east"],"lot":1},
                         "chips":{"payer":captains["cells_west"],"lot":1}}}
        result = summarize(network.execute(cfg,self.godot),cfg)
        self.assertTrue(all(n>0 for n in result["consumed"].values()))
        self.assertTrue(all(o["batches"] for o in result["wip"].values()))
        self.assertGreater(result["verified_runtime_ledger_legs"],0)
        self.assertEqual(sum(result["cash_changes"].values()),0)

    def test_false_evidence_rejected_with_unchanged_headlines(self):
        def evt(r,kind):
            return next(e for e in r["events"] if e["kind"] == kind)
        for field, mutate in (
            ("amount",lambda r:evt(r,"dispatch")["legs"][-1].update(amount=29)),
            ("dst",lambda r:evt(r,"delivery")["legs"][-2].update(dst="grower")),
            ("reason",lambda r:evt(r,"delivery")["legs"][-1].update(reason="船长工资")),
            ("ref",lambda r:evt(r,"consume")["legs"][0].update(ref="fake")),
            ("retail_quote",lambda r:evt(r,"consume").update(gross=1)),
            ("unexpected posting",lambda r:evt(r,"consume_blocked").update(legs=[])),
            ("missing_retail_attempt",lambda r:r["events"].remove(evt(r,"consume_blocked"))),
            ("stock",lambda r:r["periods"][0]["stock"]["port_shop"].update(synth_milk_tea=0)),
            ("cargo",lambda r:r["periods"][0]["cargo"]["tea_haul"].update(qty=0)),
            ("balances",lambda r:r["periods"][0]["balances"].update(captain=20)),
            ("sources",lambda r:r["final"]["sources"].update(extra=1)),
            ("support_sha256",lambda r:r.update(support_sha256={})),
            ("model_sha256",lambda r:r["model_sha256"].pop(network.PAID_SCRIPT)),
        ):
            with self.subTest(field=field):
                changed=deepcopy(self.report); mutate(changed)
                with self.assertRaisesRegex(ValueError,field):
                    summarize(changed,self.cfg)
        changed=deepcopy(self.report); changed["engine"] += "other"
        with self.assertRaisesRegex(ValueError,"fingerprint"):
            summarize(self.report,self.cfg,changed)

    def test_real_underpaid_wages_fail_even_with_matching_code_hashes(self):
        # The modified model balances perfectly: an extra credit is paid to operations.
        # Verify its real receipts against the business contract, not just a stale hash.
        with tempfile.TemporaryDirectory(prefix="civil-wage-control-") as name:
            root=Path(name)
            for rel in network.PAID_MODEL:
                dest=root/rel; dest.parent.mkdir(parents=True,exist_ok=True)
                dest.write_bytes((audit.ROOT/rel).read_bytes())
            terms=root/"scripts/rpg/civil_domain/freight_terms.gd"
            before=terms.read_text()
            after=before.replace("const WAGE := 20","const WAGE := 19")
            self.assertNotEqual(before,after)
            terms.write_text(after)
            with patch.object(run,"ROOT",root), patch.object(audit,"ROOT",root):
                bad=network.execute(self.cfg,self.godot)
                with self.assertRaisesRegex(ValueError,r"legs\[2\].amount"):
                    summarize(bad,self.cfg)


if __name__=="__main__":
    unittest.main()
