#!/usr/bin/env python3
"""Independent v2 audit, bounds and manipulated-trace counterexamples on a real civilian run."""
import copy
import os
import unittest

from audit import HERE, read_json
from network import execute
from network_audit import summarize
from network_bounds import preflight, joint_input_needs
from network_analyze import change


class NetworkAnalysisTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cfg=read_json(HERE/"examples/network.json")
        cls.report=execute(cls.cfg,os.environ.get("GODOT","godot"))

    def reject(self,edit,message):
        r=copy.deepcopy(self.report); edit(r)
        with self.assertRaisesRegex(ValueError,message):
            summarize(r,self.cfg)

    def test_observed_ownership_reconciles_with_both_subindustries(self):
        summary=summarize(self.report,self.cfg)
        self.assertTrue(all(n>0 for n in summary["consumed"].values()))
        self.assertTrue(all(r["deliveries"]>1 for r in summary["routes"].values()))
        self.assertEqual(sum(summary["cash_changes"].values()),0)
        self.assertEqual(summary["totals"]["tax"],summary["cash_changes"]["treasury"])
        self.assertEqual(summary["cash_changes"]["carrier"],summary["totals"]["realized_margin"]-summary["totals"]["in_transit_cost"])

    def test_unchanged_headlines_do_not_validate_a_tampered_ledger_or_custody(self):
        delivery=lambda r:next(e for e in r["events"] if e["kind"]=="delivery")
        self.reject(lambda r:delivery(r)["legs"][0].update(dst="treasury"),"dst")
        self.reject(lambda r:delivery(r)["legs"][0].update(seq=1),"seq")
        self.reject(lambda r:delivery(r).update(route="cells_west" if delivery(r)["route"]=="cells_east" else "cells_east"),"arrival|dest|qty|trip|item|ref")
        self.reject(lambda r:r["periods"][0]["orders"]["shepherd_cell"]["inputs"].update(fusion_feedstock=0), "orders")
        self.reject(lambda r:r["periods"][0]["reserve"].update(green_ear=48), "reserve")
        self.reject(lambda r:r["periods"][0]["stock"]["depot"].update(compute_chip=1), "stock")
        self.reject(lambda r:r["periods"][0]["cargo"]["tea"].update(qty=4),"cargo")
        self.reject(lambda r:r["final"]["consumed"].update(tea=9999),"consumed")
        self.reject(lambda r:r.update(support_sha256={}),"support_sha256")
        self.reject(lambda r:r["events"].remove(next(e for e in r["events"] if e["kind"]=="blocked")),"dispatch_due")

    def test_raw_cut_and_closed_lane_produce_necessary_not_jointly_achievable_caps(self):
        closed,_=change(self.cfg,"routes.cells_east.capacity=0")
        f=preflight(closed)
        self.assertEqual(f["per_demand"]["tea"]["max_consumable_units"],0)
        self.assertGreater(f["per_demand"]["chips"]["max_consumable_units"],0)
        scarce,_=change(self.cfg,"sites.shepherd.goods.fusion_feedstock.stock=2")
        f=preflight(scarce)
        self.assertEqual(f["line_completed_batch_caps"]["shepherd_cell"],1)
        self.assertEqual(f["per_good_units_ever_available_cap"]["fusion_cell"],3)
        self.assertEqual(f["per_demand"]["tea"]["max_consumable_units"],12)
        self.assertEqual(f["per_demand"]["chips"]["max_consumable_units"],9)
        self.assertEqual(f["joint_minimum_demand_input_shortfall"]["fusion_cell"],6)
        joint=joint_input_needs({"synth_milk_tea":12,"compute_chip":9},
                               f["prefabricated_or_released"],f["shared_input_rules"])
        self.assertEqual(joint["fusion_cell"],6)  # individual maxima both need the same three batteries
        first=preflight({**self.cfg,"cycles":1})
        self.assertTrue(all(n==0 for n in first["route_delivered_unit_caps"].values()))

    def test_bounds_only_rejects_absent_reserve_and_missing_native_input(self):
        bad=copy.deepcopy(self.cfg); bad["reserves"].pop("green_ear")
        with self.assertRaisesRegex(ValueError,"reserve"):
            preflight(bad)
        bad=copy.deepcopy(self.cfg); bad["sites"]["shepherd"]["goods"].pop("fusion_feedstock")
        with self.assertRaisesRegex(ValueError,"missing input"):
            preflight(bad)


if __name__=="__main__":
    unittest.main()
