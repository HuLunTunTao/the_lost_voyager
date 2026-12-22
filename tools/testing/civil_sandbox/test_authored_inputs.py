"""Exercise authoring changes through the isolated real Godot initializer."""
import copy
import json
from pathlib import Path
import shutil
import tempfile
import unittest

from authored_inputs import ROOT, compose, extract


class AuthoredOpening(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.manifest = extract()
        cls.scenario = json.loads((Path(__file__).parent/"examples/network.json").read_text())

    def test_real_stations_and_working_capital_are_distinct(self):
        s = self.scenario
        out, evidence = compose(self.manifest, s, substitutions=["depot=silent_eye"])
        self.assertEqual(out["accounts"], s["accounts"])
        self.assertEqual(out["demands"]["tea"]["site"], "silent_eye")
        self.assertEqual(out["sites"]["silent_eye"]["owner"], s["sites"]["depot"]["owner"])
        self.assertEqual(out["sites"]["shepherd"]["goods"]["fusion_feedstock"], self.manifest["markets"]["shepherd"]["fusion_feedstock"])
        self.assertEqual(out["reserves"]["green_ear"], self.manifest["sources"]["green_ear"]["limit"])
        self.assertFalse(evidence["assumed_sites"])
        self.assertIn("depot", s["sites"])

    def test_unbacked_rows_and_incomplete_recipes_rejected(self):
        with self.assertRaisesRegex(ValueError, "no authored"):
            compose(self.manifest, self.scenario)
        out, _ = compose(self.manifest, self.scenario, ["depot"])
        self.assertEqual(out["sites"]["depot"], self.scenario["sites"]["depot"])
        broken = copy.deepcopy(self.scenario)
        del broken["sites"]["shepherd"]["goods"]["red_iron_ore"]
        with self.assertRaisesRegex(ValueError, "recipe operand"):
            compose(self.manifest, broken, ["depot"])
        with self.assertRaises(ValueError):
            compose(self.manifest, self.scenario, ["shepherd"])

    def test_changed_authoritative_price_and_invalid_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            for name in self.manifest["source_sha256"]:
                (d/name).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT/name, d/name)
            path = "resource/rpg/commodities/fusion_cell.tres"
            p = d/path
            old = self.manifest["markets"]["shepherd"]["fusion_cell"]["base_price"]
            p.write_text(p.read_text().replace(f"base_price = {old}", f"base_price = {old+1}"))
            changed = extract(d)
            self.assertNotEqual(changed["source_sha256"][path], self.manifest["source_sha256"][path])
            self.assertEqual(changed["markets"]["shepherd"]["fusion_cell"]["base_price"], old+1)
            p.write_text(p.read_text().replace('id = &"fusion_cell"', 'id = &"wrong"'))
            with self.assertRaisesRegex(ValueError, "identity"):
                extract(d)


if __name__ == "__main__":
    unittest.main()
