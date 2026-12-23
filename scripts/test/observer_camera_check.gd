extends SceneTree

## Headless：观察 / 跟踪 / 操作三层模式；开场隐藏玩家 HUD；可接管舰和炮塔。

const _Assert := preload("res://scripts/test/check_assert.gd")

const CAMERA_SCRIPT := preload("res://scripts/showcase/observer_camera.gd")
const HUD_SCENE := preload("res://scene/ui/hud/player_hud.tscn")
const CENSUS_SCENE := preload("res://scene/ui/hud/combat_census_hud.tscn")
const SHIP_SCENE := preload("res://scene/entity/ship/ship.tscn")
const TURRET_SCENE := preload("res://scene/entity/building/station_turret.tscn")
const AGGRESSIVE: NpcProfile = preload("res://resource/ship/npc/aggressive.tres")
const MODE_OBSERVE := 0
const MODE_FOLLOW := 1
const MODE_CONTROL := 2

var _failures: PackedStringArray = []


func _initialize() -> void:
	var host := Node2D.new()
	host.name = "ObserverHost"
	root.add_child(host)
	var hud := HUD_SCENE.instantiate()
	hud.name = "PlayerHud"
	host.add_child(hud)
	var census := CENSUS_SCENE.instantiate()
	census.name = "CombatCensusHud"
	host.add_child(census)
	var camera = CAMERA_SCRIPT.new()
	camera.name = "ObserverCamera"
	camera.player_hud_path = NodePath("../PlayerHud")
	camera.census_hud_path = NodePath("../CombatCensusHud")
	host.add_child(camera)
	var ship := SHIP_SCENE.instantiate() as Ship
	ship.name = "ObsFighter"
	ship.position = Vector2(80, 0)
	ship.use_player_pilot = false
	ship.npc_profile = AGGRESSIVE
	host.add_child(ship)
	var turret := TURRET_SCENE.instantiate() as StationTurret
	turret.name = "ObsTurret"
	turret.position = Vector2(-80, 0)
	host.add_child(turret)
	process_frame.connect(_after_ready.bind(host, camera, hud, census, ship, turret), CONNECT_ONE_SHOT)


func _after_ready(host: Node2D, camera, hud, census, ship: Ship, turret: StationTurret) -> void:
	_failures.append_array(_check_modes(camera, hud, census, ship, turret))
	camera.free()
	hud.free()
	if is_instance_valid(ship):
		ship.free()
	if is_instance_valid(turret):
		turret.free()
	host.free()
	_finish()


func _check_modes(camera, hud, census, ship: Ship, turret: StationTurret) -> PackedStringArray:
	var failures: PackedStringArray = []
	if not camera.has_method("select_unit") or not camera.has_method("enter_control") or not camera.has_method("step_back"):
		failures.append("ObserverCamera missing select_unit/enter_control/step_back")
		return failures
	if not camera.has_method("toggle_ui_hidden"):
		failures.append("ObserverCamera missing toggle_ui_hidden")
		return failures
	_Assert.keep(census.fps_label.visible, "census overlay should start visible", failures)
	_Assert.keep(not (int(camera.get("mode")) != MODE_OBSERVE), "start mode should be OBSERVE, got %s" % camera.get("mode"), failures)
	_Assert.keep(not (hud.visible), "observe mode should hide PlayerHud", failures)
	_Assert.keep(camera.select_unit(ship), "select_unit(ship) failed", failures)
	_Assert.keep(not (int(camera.get("mode")) != MODE_FOLLOW), "select ship should follow, got %s" % camera.get("mode"), failures)
	_Assert.keep(hud.visible, "follow ship should show PlayerHud", failures)
	camera.toggle_ui_hidden()
	_Assert.keep(not (hud.visible or census.fps_label.visible), "ui hidden should hide both census and PlayerHud", failures)
	camera.toggle_ui_hidden()
	_Assert.keep(census.fps_label.visible, "ui shown should restore census overlay", failures)
	_Assert.keep(hud.visible, "ui shown in follow mode should restore PlayerHud", failures)
	_Assert.keep(not (hud.subject != ship), "HUD should bind the followed ship", failures)
	_Assert.keep(not (hud.heat_row and not hud.heat_row.visible), "ship HUD should show heat", failures)
	_Assert.keep(camera.enter_control(), "enter_control(ship) failed", failures)
	_Assert.keep(not (int(camera.get("mode")) != MODE_CONTROL), "F from follow should control, got %s" % camera.get("mode"), failures)
	_Assert.keep(ship.use_player_pilot, "controlled ship should use player pilot", failures)
	_Assert.keep(not (ship.get_node_or_null("Pilot") == null or not (ship.get_node("Pilot") is PlayerMousePilot)), "controlled ship should have PlayerMousePilot", failures)
	camera.step_back()
	_Assert.keep(not (int(camera.get("mode")) != MODE_FOLLOW), "Esc from control should follow, got %s" % camera.get("mode"), failures)
	_Assert.keep(not (ship.use_player_pilot), "leaving control should restore NPC pilot", failures)
	_Assert.keep(not (ship.get_node_or_null("Pilot") == null or not (ship.get_node("Pilot") is NpcPilot)), "restored ship should have NpcPilot", failures)
	camera.step_back()
	_Assert.keep(not (int(camera.get("mode")) != MODE_OBSERVE), "Esc from follow should observe, got %s" % camera.get("mode"), failures)
	_Assert.keep(not (hud.visible), "observe after Esc should hide PlayerHud", failures)
	_Assert.keep(camera.select_unit(turret), "select_unit(turret) failed", failures)
	_Assert.keep(not (int(camera.get("mode")) != MODE_FOLLOW), "select turret should follow", failures)
	_Assert.keep(hud.visible, "follow turret should show PlayerHud", failures)
	_Assert.keep(not (hud.subject != turret), "HUD should bind the followed turret", failures)
	_Assert.keep(not (hud.heat_row and hud.heat_row.visible), "turret HUD should hide heat", failures)
	if hud.slot_rows.size() >= 4:
		_Assert.keep(not (not hud.slot_rows[0].visible or not hud.slot_rows[1].visible), "turret HUD should show Q/W", failures)
		_Assert.keep(not (hud.slot_rows[2].visible or hud.slot_rows[3].visible), "turret HUD should hide empty E/R", failures)
	_Assert.keep(camera.enter_control(), "enter_control(turret) failed", failures)
	_Assert.keep(bool(turret.player_controlled), "controlled turret should set player_controlled", failures)
	camera.step_back()
	_Assert.keep(not (bool(turret.player_controlled)), "leaving turret control should clear player_controlled", failures)
	turret.wreck()
	_Assert.keep(not (int(camera.get("mode")) != MODE_OBSERVE), "wrecked follow target should drop to observe", failures)
	_Assert.keep(not (hud.visible), "observe after wreck should hide PlayerHud", failures)
	return failures


func _finish() -> void:
	if _failures.is_empty():
		print("observer_camera_check: OK")
		quit(0)
	else:
		for line in _failures:
			push_error("observer_camera_check: " + line)
		quit(1)
