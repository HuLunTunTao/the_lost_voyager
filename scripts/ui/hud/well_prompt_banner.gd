class_name WellPromptBanner
extends PanelContainer

## 重力井底部提示横幅：只显示 Ground 传入的最终文本或隐藏，不查询世界。

@onready var _label: Label = $Message


func show_prompt(text: String) -> void:
	_label.text = text
	visible = true
	_layout_safe()
	_queue_layout_safe()


func hide_prompt() -> void:
	visible = false


func _ready() -> void:
	SafeArea.safe_rect_changed.connect(_layout_safe)
	minimum_size_changed.connect(_queue_layout_safe)
	_layout_safe()


func _queue_layout_safe() -> void:
	_layout_safe.call_deferred()


func _layout_safe(_rect: Rect2 = Rect2()) -> void:
	var half_width := minf(280.0, maxf(0.0, SafeArea.rect_for(get_viewport()).size.x * 0.5 - 16.0))
	SafeArea.apply_offsets(self, Vector4(-half_width, -175, half_width, -118))
	pivot_offset = size * 0.5
	scale = Vector2.ONE * minf(1.0, (half_width * 2.0) / maxf(1.0, get_combined_minimum_size().x))
