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

    def test_notification_links_are_pure_and_ui_edges_still_rejected(self):
        links = "scripts/rpg/tablet/notification/tablet_notification_links.gd"
        self.assertIn(links, guard.PURE)
        original = f'const Links := preload("res://{links}")\n'
        self.assertEqual(self.violations(original, guard.SAVE), [])
        self.assertEqual(self.violations(original), [])
        legacy = 'const Links := preload("res://scripts/ui/component/tablet/notification/tablet_notification_links.gd")\n'
        self.assertIn("outside boundary", "\n".join(self.violations(legacy, guard.SAVE)))
        extra = 'const Other := preload("res://scripts/ui/component/tablet/notification/widget.gd")'
        self.assertIn("outside boundary", "\n".join(self.violations(original + extra, guard.SAVE)))
        self.assertIn("dynamic resource path",
                      "\n".join(self.violations(original + 'func a(): return load("res://scripts/rpg/" + path)', guard.SAVE)))
        self.assertIn("undeclared external type/global: FakedType",
                      "\n".join(self.violations(original + 'func a(): return FakedType.new()', guard.SAVE)))

    def test_new_files_are_discovered_and_missing_pins_fail_closed(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / "project.godot").write_text('[autoload]\nnew_service="*res://demo.gd"\n')
            p = root / guard.DOMAIN / "nested" / "brand_new.gd"
            p.parent.mkdir(parents=True)
            p.write_text("extends RefCounted\nfunc run(): return new_service.state\n")
            links = "scripts/rpg/tablet/notification/tablet_notification_links.gd"
            issues = "\n".join(guard.audit(root))
            self.assertIn("brand_new.gd:2: autoload: new_service", issues)
            self.assertIn("missing declared source: scripts/rpg/account_ledger.gd", issues)
            self.assertIn("missing declared source: " + next(iter(guard.PINNED_DOMAIN)), issues)
            self.assertIn("missing declared source: scripts/rpg/tablet/tablet_open_request.gd", issues)
            self.assertIn("missing declared source: " + links, issues)


    def test_save_layer_rejects_ui_and_unresolvable_resource_edges(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / "project.godot").write_text("")
            save = root / "scripts/rpg/save"
            save.mkdir(parents=True)
            (save / "save_graph.gd").write_text(
                "extends RefCounted\n"
                'const Contract := preload("res://scripts/rpg/save/civil_field_contract.gd")\n'
                'const Domain := preload("res://scripts/rpg/civil_domain/provisioning_model.gd")\n'
                'const Ui := preload("res://scripts/ui/component/tablet/tablet_shell.gd")\n'
                'func a(): return load("res://scene/ui/hud/player_hud.tscn")\n'
                'func b(): return load("res://scripts/rpg/save/civil_field_contract.gd")\n'
                '# preload("res://scripts/ui/comment.gd")\n'
                'var note := "res://scripts/ui/plain-text.gd"\n'
            )
            (save / "save_store.gd").write_text(
                'extends "res://scripts/ui/base_store.gd"\n'
                'const Rel := preload("../../ui/component/tablet/tablet_app.gd")\n'
                'func a(): return ResourceLoader.load("res://scripts/ui/panel.gd")\n'
                'func b(): return ResourceLoader.load("res://scripts/rpg/save/civil_field_contract.gd")\n'
                'func c(): return other.load("res://scripts/ui/other-object.gd")\n'
                'func d(): return ResourceLoader.load(ResourceLoader.exists("x") and "y" or "z")\n'
            )
            nested = save / "nested"
            nested.mkdir()
            (nested / "new.gd").write_text(
                "extends RefCounted\n"
                "func a(): return load(path)\n"
                'func b(): return preload("res://scripts/rpg/" + name)\n'
                'func c(): return preload("uid://abcdef")\n'
                'func d(): return preload("res://../outside.gd")\n'
                'func e(): return preload("res://scripts/rpg/save/../../ui/x.gd")\n'
                'func f(): return preload("../../../../../outside.gd")\n'
            )
            issues = "\n".join(guard.audit(root))
            for expected in (
                "scripts/rpg/save/save_graph.gd:4: save layer UI dependency: res://scripts/ui/component/tablet/tablet_shell.gd",
                "scripts/rpg/save/save_graph.gd:5: save layer UI dependency: res://scene/ui/hud/player_hud.tscn",
                "scripts/rpg/save/save_store.gd:1: save layer UI dependency: res://scripts/ui/base_store.gd",
                "scripts/rpg/save/save_store.gd:2: save layer UI dependency: ../../ui/component/tablet/tablet_app.gd",
                "scripts/rpg/save/save_store.gd:3: save layer UI dependency: res://scripts/ui/panel.gd",
                "scripts/rpg/save/save_store.gd:6: save layer dynamic resource path",
                "scripts/rpg/save/nested/new.gd:2: save layer dynamic resource path",
                "scripts/rpg/save/nested/new.gd:3: save layer dynamic resource path",
                "scripts/rpg/save/nested/new.gd:4: save layer unresolvable resource: uid://abcdef",
                "scripts/rpg/save/nested/new.gd:5: save layer resource outside project: res://../outside.gd",
                "scripts/rpg/save/nested/new.gd:6: save layer UI dependency: res://scripts/rpg/save/../../ui/x.gd",
                "scripts/rpg/save/nested/new.gd:7: save layer resource outside project: ../../../../../outside.gd",
            ):
                self.assertIn(expected, issues)
            for allowed in ("save_graph.gd:2", "save_graph.gd:3", "save_graph.gd:6",
                            "save_graph.gd:7", "save_graph.gd:8", "save_store.gd:4",
                            "save_store.gd:5"):
                self.assertNotIn(allowed, issues)


    def test_migrated_tablet_types_keep_one_owner(self):
        owners = {
            "TabletOpenRequest": "scripts/rpg/tablet/tablet_open_request.gd",
            "TabletSessionState": "scripts/rpg/tablet/tablet_session_state.gd",
            "TabletNotificationStore": "scripts/rpg/tablet/notification/tablet_notification_store.gd",
        }
        self.assertEqual(guard.TYPE_OWNERS, owners)
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / "project.godot").write_text("")
            for name, owner in owners.items():
                path = root / owner
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(f"class_name {name}\nextends RefCounted\n")
            issues = "\n".join(guard.audit(root))
            self.assertNotIn("class owner", issues)
            self.assertNotIn("must be defined only by", issues)
            duplicate = root / "scripts/ui/component/tablet/tablet_open_request.gd"
            duplicate.parent.mkdir(parents=True, exist_ok=True)
            duplicate.write_text("class_name TabletOpenRequest\nextends RefCounted\n")
            issues = "\n".join(guard.audit(root))
            self.assertIn("class TabletOpenRequest must be defined only by scripts/rpg/tablet/tablet_open_request.gd: "
                          "scripts/rpg/tablet/tablet_open_request.gd, scripts/ui/component/tablet/tablet_open_request.gd",
                          issues)
            duplicate.unlink()
            (root / owners["TabletSessionState"]).unlink()
            moved = root / "scripts/ui/component/tablet/tablet_session_state.gd"
            moved.write_text("class_name TabletSessionState\nextends RefCounted\n")
            issues = "\n".join(guard.audit(root))
            self.assertIn("class TabletSessionState must be defined only by scripts/rpg/tablet/tablet_session_state.gd: "
                          "scripts/ui/component/tablet/tablet_session_state.gd", issues)
            (root / owners["TabletNotificationStore"]).unlink()
            issues = "\n".join(guard.audit(root))
            self.assertIn("missing class owner: TabletNotificationStore expected at "
                          "scripts/rpg/tablet/notification/tablet_notification_store.gd", issues)


if __name__ == "__main__":
    unittest.main()
