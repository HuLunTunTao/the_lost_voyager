from copy import deepcopy
import os
import unittest

from audit import HERE, read_json
from authored_inputs import compose, extract
from network_analyze import experiments, main
from paid_compare import assert_single_change, bounds


class PaidComparison(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.godot=os.environ.get("GODOT","godot")
        cls.cfg,_=compose(extract(godot=cls.godot),read_json(HERE/"examples/payroll_authored.input.json"))

    def test_real_authored_market_cash_vs_closed_route(self):
        result=experiments(self.cfg,[47],["routes.chip_haul.capacity=0"],self.godot,paid=True)
        self.assertEqual((result["simulator_runs"],result["replayed_baselines"]),(3,1))
        a,b=result["rows"]
        self.assertEqual(a["trace"],b["baseline_trace"])
        self.assertNotEqual(a["trace"],b["trace"])
        self.assertEqual([a[k] for k in ("deliveries","wages","retail_paid","culture.consumed","culture.unmet",
                                        "chip_haul.completed_margin","escrow_at_close")],[2,40,37,2,16,768,0])
        self.assertEqual([b[k] for k in ("deliveries","wages","retail_paid","culture.consumed","culture.unmet",
                                        "stock.green_ear.culture_base")],[0,0,0,0,18,36])
        first,closed=[r["summary"] for r in result["runs"]]
        self.assertTrue(first["replay_checked"])
        self.assertFalse(closed["replay_checked"])
        self.assertEqual([t["margin"] for t in first["completed_trips"]],[696,72])
        self.assertEqual(closed["bounds"]["paid"]["max_total_spend_by_payer"],{"captain":0})
        self.assertEqual(first["bounds"]["paid"]["per_demand"]["culture"]["max_paid_units"],10)

    def test_reject_unmatched_pairs_modes_and_no_op(self):
        cfg=self.cfg
        changed=deepcopy(cfg); changed["routes"]["chip_haul"]["capacity"]=0
        for key in ("seed","cycles"):
            bad=deepcopy(changed); bad[key]+=1
            with self.assertRaisesRegex(ValueError,"undeclared change"):
                assert_single_change(cfg,bad,"routes.chip_haul.capacity=0")
        with self.assertRaisesRegex(ValueError,"value mismatch"):
            assert_single_change(cfg,changed,"routes.chip_haul.capacity=2")
        with self.assertRaisesRegex(ValueError,"no-op"):
            experiments(cfg,[47],["routes.chip_haul.capacity=6"],self.godot,paid=True)
        with self.assertRaisesRegex(ValueError,"payment_schema"):
            experiments(cfg,[47],[],self.godot)
        self.assertNotEqual(main(["--bounds-only","--paid","--scenario",str(HERE/"examples/network.json")]),0)

    def test_shared_wallet_does_not_double_wage_ceiling(self):
        cfg=deepcopy(self.cfg)
        cfg["demands"]["second"]=dict(cfg["demands"]["culture"])
        cfg["civil_payments"]["customers"]["second"]=dict(cfg["civil_payments"]["customers"]["culture"])
        b=bounds(cfg)["paid"]
        self.assertEqual(b["max_total_spend_by_payer"],{"captain":160}) # shared across both carts
        self.assertEqual(b["per_demand"]["second"],b["per_demand"]["culture"])


if __name__=="__main__":
    unittest.main()
