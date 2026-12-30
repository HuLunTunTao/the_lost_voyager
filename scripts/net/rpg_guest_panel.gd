@abstract
extends PanelContainer

const Gateway := preload("res://scripts/net/rpg_net_gateway.gd")

signal command_submitted(kind: StringName, result: Dictionary)

var _room: Node = null
var _operator: StringName = &""
var _notice_label: Label
var _built := false
var _generation := 0
var last_result: Dictionary = {}
var last_receipt: Dictionary = {}
var submitted: Array[Dictionary] = []

func _ready() -> void:
	_ensure_built()

@abstract func _ensure_built() -> void
@abstract func _show_receipt(receipt: Dictionary) -> void
@abstract func _refresh_panel() -> void

func _row(children: Array) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	for c in children:
		row.add_child(c)
	return row

func _label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	return l

func _line(node_name: String, text: String, width: float) -> LineEdit:
	var e := LineEdit.new()
	e.name = node_name
	e.text = text
	e.custom_minimum_size = Vector2(width, 0)
	return e

func _spin(node_name: String, value: int, min_v: int, max_v: int, step: int) -> SpinBox:
	var s := SpinBox.new()
	s.name = node_name
	s.min_value = min_v
	s.max_value = max_v
	s.step = step
	s.value = value
	s.custom_minimum_size = Vector2(72, 0)
	return s

func _button(node_name: String, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.name = node_name
	b.text = text
	b.pressed.connect(cb)
	return b

func bind(room: Node, operator: StringName) -> void:
	_ensure_built()
	if room != _room or operator != _operator:
		if is_instance_valid(_room):
			_room.snapshot_received.disconnect(_on_snapshot)
		_room = room
		_operator = operator
		_generation += 1
		last_result = {}
		last_receipt = {}
		submitted.clear()
		_set_notice("")
		if room != null:
			room.snapshot_received.connect(_on_snapshot)
	_refresh_panel()

func _on_receipt(receipt: Dictionary, generation: int) -> void:
	if generation == _generation:
		last_receipt = receipt.duplicate(true)
		_show_receipt(receipt)
		_refresh_panel()

func _on_snapshot(_snapshot: Dictionary) -> void:
	_refresh_panel()

func _set_notice(text: String) -> void:
	if _notice_label != null:
		_notice_label.text = text

func notice_text() -> String:
	return _notice_label.text if _notice_label != null else ""

func _submit(kind: StringName, send: Callable) -> Dictionary:
	_ensure_built()
	var res: Dictionary
	if is_instance_valid(_room) and _room == Gateway.active_room() and _room.is_client() and _room.client_operator == _operator:
		res = send.call()
	else:
		res = {"ok": false, "code": "not_in_room", "reason": "面板未绑定当前来宾"}
	last_result = res.duplicate(true)
	if Gateway.await_receipt(res, _on_receipt.bind(_generation)):
		submitted.append({"kind": kind, "seq": int(res.get("seq", 0)), "target_version": int(res.get("target_version", -1))})
		_set_notice("已提交 %s（序号 %d，目标版本 %d），等待权威回执…" % [String(kind), int(res.get("seq", 0)), int(res.get("target_version", -1))])
	else:
		_set_notice("%s 未提交：%s %s" % [String(kind), String(res.get("code", "rejected")), String(res.get("reason", ""))])
	command_submitted.emit(kind, res)
	return res
