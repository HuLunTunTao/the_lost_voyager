extends Control

## 开发者功能二级入口：集中列出可用的调试与试验工具，再进入具体开发者场景。
## 布局与样式在 developer_page.tscn、developer_feature_button.tscn 与 hud_theme.tres 中维护。

@onready var _content: VBoxContainer = $Content
@onready var _back_button: Button = $Content/Header/BackButton


func _ready() -> void:
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.UI_PAGE)
	get_viewport().size_changed.connect(_fit_content)
	SafeArea.safe_rect_changed.connect(_on_safe_rect_changed)
	_back_button.pressed.connect(_on_back_pressed)
	_fit_content.call_deferred()
	_grab_first_feature_focus.call_deferred()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"ui_cancel") and not event.is_echo():
		get_viewport().set_input_as_handled()
		_on_back_pressed()


func _on_safe_rect_changed(_rect: Rect2) -> void:
	_fit_content.call_deferred()


func _fit_content() -> void:
	var minimum := _content.get_combined_minimum_size().max(_content.size)
	var safe := SafeArea.rect_for(get_viewport())
	var available := (safe.size - Vector2(48.0, 32.0)).max(Vector2.ONE)
	var factor := minf(1.0, minf(available.x / minimum.x, available.y / minimum.y))
	# 与首页、街机页相同：保留固定设计尺寸，安全区变化只调整中心位置和整体缩放。
	SafeArea.apply_offsets(_content, Vector4(-_content.size.x * 0.5, -_content.size.y * 0.5,
		_content.size.x * 0.5, _content.size.y * 0.5))
	_content.pivot_offset = _content.size * 0.5
	_content.scale = Vector2.ONE * factor


func _grab_first_feature_focus() -> void:
	var feature_list := $Content/FeatureList as VBoxContainer
	for child in feature_list.get_children():
		var feature := child as BaseButton
		if feature != null and not feature.disabled:
			feature.grab_focus()
			return
	_back_button.grab_focus()


func _on_back_pressed() -> void:
	SceneManager.change_scene("start_page")
