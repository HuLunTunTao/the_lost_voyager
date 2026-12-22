import tempfile
import unittest
from pathlib import Path

import civil_architecture as guard

ROOT = Path(__file__).resolve().parents[2]


class CivilDependencyTests(unittest.TestCase):
    def violations(self, code, path=guard.DOMAIN + "/cycle.gd"):
        return guard.inspect(path, guard.tokens(code), pure_paths=guard.PURE,
                             pure_types={"AccountLedger", "IndustryOrder", "StationMarketState"},
                             autoloads={"RpgSession", "lowercase_autoload"})

    def test_project_civil_sources(self):
        self.assertEqual(guard.audit(ROOT), [])

    def test_comments_labels_literals_and_enum_names_are_not_edges(self):
        text = (
            "class_name ProductionCycle\nextends RefCounted\n"
            '# preload("res://ui/a.tscn") RpgSession.get_node("panel")\n'
            'enum Phase { READY, RUNNING = 3 }\nconst MSG := """\n'
            'UniverseState RpgSession $Tab preload("res://bad")\n"""\n'
            'func compute(m: StationMarketState, n: int):\n'
            '    return [MSG, &"RpgSession", Phase.READY, n % 2, 1E3, m]\n'
        )
        self.assertEqual(self.violations(text), [])

    def test_forbidden_edges_and_legal_pure_edges(self):
        pure = ('extends "../industry_order.gd"\n'
                'const Store := preload("res://scripts/rpg/station_market_state.gd")\n')
        self.assertEqual(self.violations(pure), [])
        bad = {
            'extends Control': "Control",
            'extends "res://scripts/ui/panel.gd"': "base resource",
            'const P := preload(\n  "res://ui/panel.tscn"\n)': "outside boundary",
            'const S := preload("../save/save_graph.gd")': "outside boundary",
            'func a(): return load(path)': "dynamic resource path",
            'func a(): return load("res://scripts/rpg/" + path)': "dynamic resource path",
            'func a(): return UniverseState.new()': "UniverseState",
            'func a(): return lowercase_autoload.state': "autoload",
            'func a(): return RpgSession.state': "autoload",
            'func a(): return get_tree()': "scene lookup",
            'func a(): return %Panel': "scene node",
            'func a(): return $Panel': "scene node",
        }
        for source, expected in bad.items():
            with self.subTest(source=source):
                self.assertIn(expected, "\n".join(self.violations(source)))

    def test_save_debt_allows_one_edge_not_an_entire_directory(self):
        target, = guard.LEGACY[guard.SAVE]
        original = f'const Links := preload("res://{target}")\n'
        self.assertEqual(self.violations(original, guard.SAVE), [])
        self.assertIn("remove unused", "\n".join(self.violations("# removed", guard.SAVE)))
        extra = 'const Other := preload("res://scripts/ui/component/tablet/notification/widget.gd")'
        self.assertIn("outside boundary", "\n".join(self.violations(original + extra, guard.SAVE)))
        self.assertIn("outside boundary", "\n".join(self.violations(original)))

    def test_new_files_are_discovered_and_missing_pins_fail_closed(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / "project.godot").write_text('[autoload]\nnew_service="*res://demo.gd"\n')
            p = root / guard.DOMAIN / "nested" / "brand_new.gd"
            p.parent.mkdir(parents=True)
            p.write_text("extends RefCounted\nfunc run(): return new_service.state\n")
            issues = "\n".join(guard.audit(root))
            self.assertIn("brand_new.gd:2: autoload: new_service", issues)
            self.assertIn("missing declared source: scripts/rpg/account_ledger.gd", issues)
            self.assertIn("missing declared source: " + next(iter(guard.PINNED_DOMAIN)), issues)
            self.assertIn("missing allowed legacy dependency", issues)


if __name__ == "__main__":
    unittest.main()
