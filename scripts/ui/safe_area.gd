extends Node

## 所有矩形均在根视口逻辑坐标内，不含各界面自己的设计边距。
signal safe_rect_changed(rect: Rect2)

const PREVIEW_PREFIX := "--ui-safe-insets="

var _rect := Rect2()
var _preview := Vector4(-1, -1, -1, -1)
var _preview_warned := false
var _mobile := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_mobile = OS.has_feature("mobile")
	if OS.is_debug_build():
		for arg in OS.get_cmdline_user_args():
			if arg.begins_with(PREVIEW_PREFIX):
				var parts := arg.trim_prefix(PREVIEW_PREFIX).split(",")
				if parts.size() == 4 and parts[0].is_valid_float() and parts[1].is_valid_float() \
						and parts[2].is_valid_float() and parts[3].is_valid_float():
					var insets := Vector4(float(parts[0]), float(parts[1]), float(parts[2]), float(parts[3]))
					if insets.is_finite() and minf(minf(insets.x, insets.y), minf(insets.z, insets.w)) >= 0.0:
						_preview = insets
	var window := get_tree().root
	window.size_changed.connect(_refresh)
	window.size_changed.connect(_queue_refresh)
	_refresh()
	if _mobile:
		# 系统手势区可能在窗口尺寸不变时变化，Godot 没有单独的安全区信号。
		var timer := Timer.new()
		timer.ignore_time_scale = true
		timer.wait_time = 0.25
		timer.timeout.connect(_refresh)
		add_child(timer)
		timer.start()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_RESUMED or what == NOTIFICATION_APPLICATION_FOCUS_IN:
		if is_node_ready():
			_queue_refresh()


func _queue_refresh() -> void:
	_refresh.call_deferred()


func rect_for(viewport: Viewport) -> Rect2:
	if viewport == null or not is_inside_tree():
		return Rect2()
	var visible_rect := viewport.get_visible_rect()
	if viewport != get_tree().root or not _rect.has_area():
		return visible_rect
	return _rect.intersection(visible_rect)


## 控件的父级必须铺满视口且未被平移/缩放（CanvasLayer 或全屏 Control），否则偏移量会算错。
## 此时可直接保留场景里的锚点与设计偏移。
func apply_offsets(control: Control, design: Vector4) -> void:
	var viewport := control.get_viewport()
	if viewport == null or not is_inside_tree():
		return
	var full := viewport.get_visible_rect()
	var safe := rect_for(viewport)
	var start := safe.position - full.position
	var end := safe.end - full.end
	control.offset_left = design.x + lerpf(start.x, end.x, control.anchor_left)
	control.offset_top = design.y + lerpf(start.y, end.y, control.anchor_top)
	control.offset_right = design.z + lerpf(start.x, end.x, control.anchor_right)
	control.offset_bottom = design.w + lerpf(start.y, end.y, control.anchor_bottom)


func _refresh() -> void:
	var window := get_tree().root
	var visible_rect := window.get_visible_rect()
	var next := visible_rect
	if _preview.x >= 0.0:
		var preview_rect := visible_rect.grow_individual(-_preview.x, -_preview.y, -_preview.z, -_preview.w)
		if preview_rect.has_area():
			next = preview_rect
		elif not _preview_warned:
			_preview_warned = true
			push_warning("SafeArea: --ui-safe-insets leaves no visible area; falling back to full viewport.")
	elif _mobile:
		var screen_safe := Rect2(DisplayServer.get_display_safe_area())
		# Godot iOS 已用渲染视图的尺寸和 UIKit inset 计算安全矩形。
		screen_safe.position -= Vector2(DisplayServer.window_get_position())
		next = project_rect(visible_rect, screen_safe, window.get_screen_transform())
	if not next.is_equal_approx(_rect):
		_rect = next
		safe_rect_changed.emit(_rect)


static func project_rect(visible_rect: Rect2, window_safe: Rect2, to_window: Transform2D) -> Rect2:
	if not window_safe.has_area() or not to_window.is_finite() or is_zero_approx(to_window.determinant()):
		return visible_rect
	var mapped := (to_window.affine_inverse() * window_safe).intersection(visible_rect)
	if not mapped.has_area():
		return visible_rect
	# 旋转瞬间或平台返回异常矩形时可能得到极窄条状交集，按无效安全区回退到完整视口。
	if mapped.size.x < visible_rect.size.x * 0.25 or mapped.size.y < visible_rect.size.y * 0.25:
		return visible_rect
	return mapped
