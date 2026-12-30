class_name SpaceStation
extends Building

## 太空站：整栋共享 Building HP；中枢碰撞留空，飞船才能飞进出入口。
## 炮台继承 team_id；进出流程尚未做，闸门只在控制台打印。

@onready var _hull: Sprite2D = $Hull
@onready var _portal: Area2D = $Portal

@export_group("世界身份")
## 仅在可玩重力井中设定的实例 ID；模板留空。
@export var entity_id: StringName
## 玩家看到的正式名称。
@export var display_name: String
@export_group("知识库")
## 实例独享的可选文案。
@export var codex_notes: KnowledgeNotes

@export_group("初始接驳与运营")
## 新局运营公司；后续变化由会话保存。
@export var initial_company_id: StringName
## 是否允许接驳。
@export var dockable: bool = true
## 能否步行进入内部。
@export var walkable: bool = false
## 接驳后的欢迎文字。
@export_multiline var greeting: String
## 预览站外观的惰性图像路径。
@export_file("*.png", "*.webp", "*.tres") var artwork_path: String = "res://resource/sprite/station/station_twin_tower.png"

@export_group("运行设置")
@export var portal_print: bool = true
## 到点自己回满 HP 并唤醒炮台。默认关，战场按站打开。
@export var auto_restore: bool = false:
	set(value):
		auto_restore = value
		_sync_restore_process()
@export var restore_interval: float = 40.0
## 没拆掉时也定时回满；关掉则只在残骸上恢复。
@export var restore_while_standing: bool = true
## 本站炮台无限弹药（综合测试用，开火不扣弹）。
@export var turret_infinite_ammo: bool = false:
	set(value):
		turret_infinite_ammo = value
		if is_inside_tree():
			_apply_turret_supply()
## 本站炮台无敌（综合测试用，不受 hit 伤害）。
@export var turret_invincible: bool = false:
	set(value):
		turret_invincible = value
		if is_inside_tree():
			_apply_turret_supply()

signal restored(hp_before: int, was_destroyed: bool, turrets_revived: int)
signal ship_entered_portal(ship: Ship)
signal ship_exited_portal(ship: Ship)

const HOSTILE_REFRESH_EVERY := 3
const _Roster := preload("res://scripts/ground/combat_roster.gd")

var _hostile_candidates: Array[Ship] = []
var _hostile_tick: int = -1
## 多井宿主手动步计数：不依赖全局 Engine.get_physics_frames()，否则同一引擎帧内多次宿主步不会刷新目标。
var _battle_step: int = 0
var _station_extent: float = -1.0
var _max_engage: float = -1.0
var _roster = null
var restore_count: int = 0
var _restore_acc: float = 0.0

# 共享世界坐标凸包，仅用于导航。保留暂时损毁的炮台位置，避免复活时截断巡逻航线。
var _guard_hull := PackedVector2Array()
var _guard_transform: Transform2D
var guard_outline: PackedVector2Array:
	get:
		if _guard_hull.is_empty() or _guard_transform != global_transform:
			_build_guard_hull()
		return _guard_hull


func _build_guard_hull() -> void:
	var points := PackedVector2Array()
	_guard_transform = global_transform
	# 保留站体顶点，炮台圆形取外接矩形，排除 Portal 等非实体区域。
	var bodies: Array[Node] = [self]
	for child in get_children():
		if child is StationTurret:
			bodies.append(child)
	for body in bodies:
		for child in body.get_children():
			var col := child as CollisionShape2D
			if col == null or col.shape == null:
				continue
			if col.shape is ConvexPolygonShape2D:
				for point in (col.shape as ConvexPolygonShape2D).points:
					points.append(col.to_global(point))
			else:
				var rect := col.shape.get_rect()
				points.append(col.to_global(rect.position))
				points.append(col.to_global(rect.end))
				points.append(col.to_global(Vector2(rect.end.x, rect.position.y)))
				points.append(col.to_global(Vector2(rect.position.x, rect.end.y)))
	_guard_hull = Geometry2D.convex_hull(points)
	# 原生首尾取模，去掉重复端点；统一使边的右法线指向外部。
	if _guard_hull.size() > 1 and _guard_hull[0] == _guard_hull[-1]:
		_guard_hull.resize(_guard_hull.size() - 1)
	if Geometry2D.is_polygon_clockwise(_guard_hull):
		_guard_hull.reverse()


func guard_spawn_point(direction: Vector2, clearance: float) -> Vector2:
	var hull := guard_outline
	var axis := direction.normalized() if not direction.is_zero_approx() else Vector2.RIGHT
	var distance := INF
	for i in hull.size():
		var normal := (hull[(i + 1) % hull.size()] - hull[i]).orthogonal().normalized()
		var along := axis.dot(normal)
		if along > 0.0001:
			distance = minf(distance, ((hull[i] - global_position).dot(normal) + clearance) / along)
	return global_position + axis * (distance if is_finite(distance) else clearance)


func _ready() -> void:
	super._ready()
	if _portal:
		if not _portal.body_entered.is_connected(_on_portal_body_entered):
			_portal.body_entered.connect(_on_portal_body_entered)
		if not _portal.body_exited.is_connected(_on_portal_body_exited):
			_portal.body_exited.connect(_on_portal_body_exited)
	set_physics_process(true)
	_sync_restore_process()
	_apply_turret_supply()


func _process(delta: float) -> void:
	if BattleScope.is_manual(self) or not auto_restore or restore_interval <= 0.0:
		return
	_restore_acc += delta
	if _restore_acc < restore_interval:
		return
	_restore_acc = 0.0
	try_auto_restore()


func _physics_process(_delta: float) -> void:
	if BattleScope.is_manual(self):
		return
	_refresh_hostile_if_due()


## 多井宿主固定步：刷新敌舰缓存后推进本站每座炮台。
func step_battle(delta: float) -> void:
	if BattleScope.is_manual(self):
		_battle_step += 1
	_refresh_hostile_if_due()
	for child in get_children():
		if child is StationTurret:
			(child as StationTurret).step_battle(delta)


func try_auto_restore() -> bool:
	if not auto_restore:
		return false
	if not restore_while_standing and not _needs_restore():
		return false
	var hp_before := hp
	var was_dead := is_destroyed
	var turrets_dead := 0
	for child in get_children():
		if child is StationTurret and (child as StationTurret).is_destroyed:
			turrets_dead += 1
	restore()
	restore_count += 1
	restored.emit(hp_before, was_dead, turrets_dead)
	return true


func _needs_restore() -> bool:
	if is_destroyed or hp < hp_max:
		return true
	for child in get_children():
		if child is StationTurret and (child as StationTurret).is_destroyed:
			return true
	return false


func _sync_restore_process() -> void:
	if is_inside_tree():
		set_process(auto_restore)


func cached_roster():
	if _roster != null:
		return _roster
	_roster = _Roster.from_node(self)
	return _roster


func nearest_hostile_for(turret: StationTurret) -> Ship:
	_refresh_hostile_if_due()
	var origin := global_position
	var max_r := 2000.0
	if turret != null and is_instance_valid(turret):
		origin = turret.global_position
		max_r = turret.engage_radius
	return CombatCandidateQuery.nearest_station_ship(_hostile_candidates, origin, team_id, max_r) as Ship


func _refresh_hostile_if_due() -> void:
	var tick := _battle_step if BattleScope.is_manual(self) else Engine.get_physics_frames()
	if _hostile_tick >= 0 and tick - _hostile_tick < HOSTILE_REFRESH_EVERY:
		return
	_refresh_hostile_candidates()
	_hostile_tick = tick


func _refresh_hostile_candidates() -> void:
	_hostile_candidates.clear()
	var roster = cached_roster()
	if roster == null:
		return
	var radius := _engage_cover_radius()
	roster.collect_station_ships(global_position, team_id, radius, _hostile_candidates)


func _engage_cover_radius() -> float:
	if _station_extent < 0.0 or _max_engage < 0.0:
		_station_extent = 0.0
		_max_engage = 2000.0
		for child in get_children():
			if not (child is StationTurret):
				continue
			var turret := child as StationTurret
			_station_extent = maxf(_station_extent, turret.global_position.distance_to(global_position))
			_max_engage = maxf(_max_engage, turret.engage_radius)
	return _max_engage + _station_extent


func notify_gate(ship: Ship, action: String) -> void:
	if ship == null or not portal_print:
		return
	print("[station] %s %s team=%d" % [action, ship.name, ship.team_id])


func _on_portal_body_entered(body: Node2D) -> void:
	if body is Ship:
		var ship := body as Ship
		notify_gate(ship, "enter")
		ship_entered_portal.emit(ship)


func _on_portal_body_exited(body: Node2D) -> void:
	if body is Ship:
		var ship := body as Ship
		notify_gate(ship, "exit")
		ship_exited_portal.emit(ship)


func _flash() -> void:
	if _hull == null:
		return
	if _flash_tween != null and _flash_tween.is_valid():
		_flash_tween.kill()
	_hull.modulate = Color(1.0, 0.55, 0.55, 1.0)
	_flash_tween = create_tween()
	_flash_tween.tween_property(_hull, "modulate", Color.WHITE, 0.18)


func restore() -> void:
	super.restore()
	_guard_hull.clear()
	NpcHull.bump_epoch(self)
	if _portal:
		_portal.monitoring = true
		_portal.visible = true
	if _hull:
		_hull.modulate = Color.WHITE
	for child in get_children():
		if child is StationTurret:
			(child as StationTurret).restore()
		elif child.has_method("restore"):
			child.restore()
	_apply_turret_supply()


func _apply_turret_supply() -> void:
	for child in get_children():
		if child is StationTurret:
			var turret := child as StationTurret
			turret.infinite_ammo = turret_infinite_ammo
			turret.invincible = turret_invincible


func _destroy() -> void:
	super._destroy()
	NpcHull.bump_epoch(self)
	if _portal:
		_portal.monitoring = false
		_portal.visible = false
	if _hull:
		_hull.modulate = debris_modulate
	for child in get_children():
		if child.has_method("wreck"):
			child.wreck()
