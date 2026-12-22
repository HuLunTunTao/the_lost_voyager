#!/usr/bin/env python3
"""Plan failure tests and a real baseline/replay/paired experiment with two variants."""
import os
import unittest

from audit import HERE, read_json
from run import execute
from sweep import sweep, validate_plan


class MatchedSweepTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.inputs = read_json(HERE / "examples/baseline.json")

    def test_preflight_rejects_invalid_duplicate_noop_and_oversized_requests(self):
        for seeds, cases in (([47, 47], [("demand", 6)]), ([47], [("capacity", 4)] * 2),
                             ([47], [("tax_bps", self.inputs["tax_bps"])]), ([47], [("tax_bps", 10001)]),
                             (list(range(12)), [("demand", 9)]), ([47], [("unrelated", 7)])):
            with self.subTest(seeds=seeds, cases=cases), self.assertRaises(ValueError):
                validate_plan(self.inputs, seeds, cases)
        with self.assertRaisesRegex(ValueError, "override"):
            validate_plan({**self.inputs, "demand_events": [{"cycle": 1, "qty": 8}]}, [0], [("demand", 9)])

    def test_real_two_case_pairs_reuse_one_verified_baseline(self):
        calls = []
        def tracked(inputs, godot):
            calls.append(inputs.copy())
            return execute(inputs, godot)
        result = sweep(self.inputs, [47], [("tax_bps", 1000), ("capacity", 0)], os.environ.get("GODOT", "godot"), tracked)
        base, taxed, stopped = result["rows"]
        self.assertEqual(len(calls), result["simulator_runs"])
        self.assertEqual(len(calls), 4)
        self.assertEqual(calls[0], calls[1])
        self.assertEqual(result["replayed_baselines"], 1)
        self.assertEqual(len({r["baseline_fingerprint"] for r in result["rows"]}), 1)
        self.assertEqual(len({r["trace_fingerprint"] for r in result["rows"]}), 3)
        self.assertEqual(taxed["demand"], base["demand"])
        self.assertGreater(taxed["delta_tax_receipts"], 0)
        self.assertEqual(stopped["dispatches"], 0)
        self.assertEqual(stopped["delta_deliveries"], -base["deliveries"])


if __name__ == "__main__":
    unittest.main()
