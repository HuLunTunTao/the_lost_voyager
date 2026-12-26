class_name JumpGate
extends Area2D

## 重力井外缘跃迁门：玩家飞入触发半径后可按 [F] 打开星图跳转相邻重力井。
## 门洞能量面由 Portal 子节点（GatePortal）按 portal_profile 绘制；不同星门换用不同 Profile 即可改变样式、颜色与效果。

const DEFAULT_PORTAL_PROFILE: GatePortalProfile = preload("res://resource/portal_profiles/default.tres")

@export_group("世界身份")
## 仅在可玩重力井中设定的实例 ID；模板留空。
@export var entity_id: StringName
## 玩家看到的正式名称。
@export var display_name: String
@export_group("知识库")
## 实例独享的可选文案。
@export var codex_notes: KnowledgeNotes

@export_group("门与外观")
## 跃迁门触发半径（像素）。
@export var gate_radius: float = 155.0
## 门环主色调（世界名牌文字颜色）。
@export var ring_color: Color = Color(1.0, 0.74, 0.24, 0.92)
## 门洞能量面统一配置（样式、调色板、效果倍率、像素风格化）；各星门在场景里覆盖为各自的 Profile。
@export var portal_profile: GatePortalProfile = DEFAULT_PORTAL_PROFILE
## 能量面自动开合范围（像素）：范围内有舰船时展开，远离后收起；0 表示常开。
@export var portal_auto_range: float = 760.0

signal ship_entered_gate(ship: Ship)
signal ship_exited_gate(ship: Ship)

var _label: Label
var _portal: GatePortal
var _portal_preview: bool = false
var _ships_inside: int = 0


func _ready() -> void:
	collision_layer = 0
	collision_mask = 2
	monitoring = true
	monitorable = false
	var shape_node := get_node_or_null("CollisionShape2D") as CollisionShape2D
	if shape_node == null:
		shape_node = CollisionShape2D.new()
		shape_node.name = "CollisionShape2D"
		var circle := CircleShape2D.new()
		circle.radius = gate_radius
		shape_node.shape = circle
		add_child(shape_node)
	elif shape_node.shape is CircleShape2D:
		shape_node.shape = shape_node.shape.duplicate()
		(shape_node.shape as CircleShape2D).radius = gate_radius
	var frame := get_node_or_null("Frame") as Sprite2D
	_label = get_node_or_null("GateLabel") as Label
	if _label == null:
		_label = Label.new()
		_label.name = "GateLabel"
		_label.text = display_name if not display_name.is_empty() else "星图跃迁门"
		_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		# 标签避开门环顶部的机械天线，交互半径仍只覆盖中心通道。
		var top := frame.get_rect().position.y * frame.scale.y if frame else -gate_radius
		_label.position = Vector2(-90.0, top - 36.0)
		_label.size = Vector2(180.0, 28.0)
		_label.add_theme_color_override("font_color", ring_color)
		var font := load("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf") as Font
		if font != null:
			_label.add_theme_font_override("font", font)
		_label.add_theme_font_size_override("font_size", 20)
		add_child(_label)
	_setup_portal(frame)
	if not body_entered.is_connected(_on_body_entered):
		body_entered.connect(_on_body_entered)
	if not body_exited.is_connected(_on_body_exited):
		body_exited.connect(_on_body_exited)


func _process(_delta: float) -> void:
	if _portal == null or _portal_preview:
		return
	var target_open := 1.0 if portal_auto_range <= 0.0 else 0.0
	if portal_auto_range > 0.0:
		var range_sq := portal_auto_range * portal_auto_range
		for node in get_tree().get_nodes_in_group("plane"):
			if not node is Ship:
				continue
			var ship := node as Ship
			if ship.is_dead or ship.global_position.distance_squared_to(global_position) > range_sq:
				continue
			target_open = 1.0
			break
	_portal.set_targets(target_open, 1.0 if _ships_inside > 0 else 0.0)


## 运行时切换能量面配置（样式、调色板、效果、像素风格化）并重建尺寸。
func set_portal_profile(next_profile: GatePortalProfile) -> void:
	portal_profile = next_profile
	if is_node_ready():
		_setup_portal(get_node_or_null("Frame") as Sprite2D)


## 预览/录屏：由外部直接驱动开合与激活，不再根据舰船距离自动切换。
func set_portal_preview(next_open: float, next_activity: float, immediate: bool = false) -> void:
	_portal_preview = true
	if _portal == null:
		return
	if immediate:
		_portal.snap_to(next_open, next_activity)
	else:
		_portal.set_targets(next_open, next_activity)


## 当前能量面进度：x = 开合（0 关，1 开），y = 激活增强（0 待机，1 激活）。
func portal_progress() -> Vector2:
	if _portal == null:
		return Vector2.ZERO
	return Vector2(_portal.open_amount, _portal.activity)


func _setup_portal(frame: Sprite2D) -> void:
	_portal = get_node_or_null("Portal") as GatePortal
	if _portal == null:
		return
	var hole_radius := gate_radius * 0.95
	if frame != null and frame.texture != null:
		var measured := GatePortal.measure_hole_radius(frame.texture)
		if measured > 0.0:
			hole_radius = measured * maxf(absf(frame.scale.x), absf(frame.scale.y))
	_portal.configure(portal_profile, hole_radius)
	_portal.snap_to(0.0 if portal_auto_range > 0.0 else 1.0, 0.0)


func _on_body_entered(body: Node2D) -> void:
	if body is Ship:
		_ships_inside += 1
		ship_entered_gate.emit(body as Ship)


func _on_body_exited(body: Node2D) -> void:
	if body is Ship:
		_ships_inside = maxi(_ships_inside - 1, 0)
		ship_exited_gate.emit(body as Ship)
