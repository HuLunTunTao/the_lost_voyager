#!/usr/bin/env python3
"""Probe real clock and notification code without importing the game project.

The production clock methods are embedded verbatim in a small UniverseState fixture.
The remaining world services are controlled civil doubles; the regular RPG gate
runs the same assertion script with the full production UniverseState.
"""
import argparse
from pathlib import Path
import re
import sys

from civil_probe import civil_project, step

SOURCES = (
    "scripts/rpg/game_clock.gd",
    "scripts/rpg/game_calendar.gd",
    "scripts/rpg/save/civil_field_contract.gd",
    "scripts/rpg/tablet/tablet_session_state.gd",
    "scripts/rpg/tablet/notification/tablet_notification_links.gd",
    "scripts/rpg/rpg_quest_state.gd",
    "scripts/rpg/tablet/tablet_open_request.gd",
    "scripts/rpg/tablet/notification/tablet_notification_store.gd",
    "scripts/test/counted_check_tree.gd",
    "scripts/test/game_clock_check.gd",
)

CLOCK_METHODS = (
    "bind_clock", "advance_time", "_on_clock_second_elapsed",
    "_on_clock_cycle_ending", "_on_clock_cycle_started",
)

DOUBLES = {
    "scripts/test/automated_check_tree.gd": """extends SceneTree
func finish_check(code: int) -> void:
	quit(code)
""",
    "scripts/rpg/enterprise_service.gd": """class_name EnterpriseService
extends RefCounted
const ALERT_SCAN_LIMIT := 6
var offer := {}
var inbox: Array[Dictionary] = []
var scans := 0
func alerts(_s: UniverseState, _limit: int) -> Array[Dictionary]:
	scans += 1
	return []
""",
    "scripts/rpg/convoy_state.gd": """class_name ConvoyState
extends RefCounted
var title := ""
""",
    "scripts/rpg/company_proposal.gd": """class_name CompanyProposal
extends RefCounted
enum Kind { APPOINT_MANAGER, DISMISS_MANAGER }
var kind := Kind.APPOINT_MANAGER
var id := 0
var company := &""
var candidate := &""
var deadline_cycle := 0
var reason := ""
func is_open() -> bool:
	return false
func status_label() -> String:
	return ""
""",
    "scripts/rpg/organization_access.gd": """class_name OrganizationAccess
extends RefCounted
static func title(_s: UniverseState, actor: StringName) -> String:
	return str(actor)
""",
}

UNIVERSE = """class_name UniverseState
extends RefCounted

class FixtureStation extends RefCounted:
	var display_name := "模拟港"
class FixtureEquity extends RefCounted:
	func title(id: String) -> String:
		return id
class FixtureGovernance extends RefCounted:
	var proposals: Array[CompanyProposal] = []
	func player_vote_weight(_s: UniverseState, _p: CompanyProposal) -> float:
		return 0.0
	func player_pending_weight(_s: UniverseState, _p: CompanyProposal) -> float:
		return 0.0
class FixtureTablet extends RefCounted:
	var messages := TabletNotificationStore.new()
class FixtureEconomy extends RefCounted:
	var fleet := {"ships": {}}
	func step_second(_s: UniverseState) -> void:
		pass
	func finish_cycle(_s: UniverseState) -> void:
		pass
	func begin_cycle(s: UniverseState, cycle: int) -> void:
		s.ledger.cycle = cycle
		if not s.enterprise.offer.is_empty() and cycle >= s.enterprise.offer.until:
			s.enterprise.offer.status = "已过期"

var clock := GameClock.new()
var ledger := {"cycle": 0}
var economy := FixtureEconomy.new()
var equity := FixtureEquity.new()
var corporate_governance := FixtureGovernance.new()
var tablet := FixtureTablet.new()
var enterprise := EnterpriseService.new()

static func create_new() -> UniverseState:
	return UniverseState.new()

func _init() -> void:
	bind_clock()

func get_station(_id: StringName) -> FixtureStation:
	return null
"""

ADDITIONAL = """extends SceneTree
func _initialize() -> void:
	_test.call_deferred()

func _test() -> void:
	var s := UniverseState.new()
	s.advance_time(11.5)
	if s.enterprise.scans != 0:
		push_error("Notifications scanned outside a cycle")
		quit(1)
		return
	s.advance_time(36.0)
	if s.enterprise.scans != 3 or s.ledger.cycle != 3:
		push_error("Notifications did not run exactly once per crossed cycle")
		quit(1)
		return
	s.advance_time(0.25)
	if s.enterprise.scans != 3:
		push_error("Subsecond advance re-scanned notifications")
		quit(1)
		return
	print("ISOLATED CYCLE SCANS OK: 0 outside boundaries, exactly 3 for 3 boundaries")
	quit(0)
"""

def put(project, filename, data):
    target = project / filename
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(data, encoding="utf-8")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkout", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--godot", default="godot")
    args = parser.parse_args()
    checkout = args.checkout.resolve()
    with civil_project(args.godot, "voyager-notice-test-", parser) as (project, env, cli):
        put(project, "project.godot",
            'config_version=5\n[application]\nconfig/name="Voyager Civil Notification Isolate"\n'
            '[rendering]\nrenderer/rendering_method="gl_compatibility"\n')
        for name in SOURCES:
            put(project, name, (checkout / name).read_text(encoding="utf-8"))
        for name, script in DOUBLES.items():
            put(project, name, script)
        clock_source = (checkout / "scripts/rpg/universe_state.gd").read_text(encoding="utf-8")
        methods = []
        for method in CLOCK_METHODS:
            sections = re.findall(
                rf"^func {method}\([^\n]*\n(?:\t[^\n]*\n|\n)*(?=^\S|\Z)",
                clock_source,
                re.M,
            )
            if len(sections) != 1:
                parser.error(f"expected a single exact source body for {method}")
            methods.append(sections[0])
        put(project, "scripts/rpg/universe_state.gd", UNIVERSE + "\n\n" + "\n\n".join(methods))
        put(project, "scripts/test/isolated_scan_count.gd", ADDITIONAL)
        if not step(cli + ["--editor", "--import"], project, env, timeout=120):
            return 1
        probes = (
            ("game_clock_check.gd", re.compile(r"game_clock COMPLETE checks=[1-9]\d* failures=0\b")),
            ("isolated_scan_count.gd", re.compile("ISOLATED CYCLE SCANS OK:")),
        )
        for script, marker in probes:
            if not step(cli + ["-s", "scripts/test/" + script], project, env, marker, timeout=120):
                return 1
    return 0

if __name__ == "__main__":
    sys.exit(main())
