class_name HeatRowHud
extends VBoxContainer

var ratio: float = 0.0
var _fill: StyleBoxFlat

@onready var _label: Label = $Top/Name
@onready var _bar: ProgressBar = $HeatBar


func _ready() -> void:
	_fill = _bar.get_theme_stylebox("fill").duplicate() as StyleBoxFlat
	_bar.add_theme_stylebox_override("fill", _fill)


func refresh(heat_ratio: float, overheated: bool) -> void:
	ratio = clampf(heat_ratio, 0.0, 1.0)
	if _label == null:
		return
	_label.text = "过热降推 · 松开冷却" if overheated else "推进器热量"
	_bar.value = ratio * 100.0
	if overheated:
		_fill.bg_color = Color(0.95, 0.25, 0.22)
	elif ratio >= 0.8:
		_fill.bg_color = Color(0.95, 0.72, 0.2)
	else:
		_fill.bg_color = Color(0.2, 0.8, 0.95)
