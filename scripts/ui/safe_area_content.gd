extends Control

## 父节点铺满视口且不缩放；子控件按这个矩形锚定，背景留在外面。
func _ready() -> void:
	get_viewport().size_changed.connect(_update_rect)
	SafeArea.safe_rect_changed.connect(_on_safe_rect_changed)
	_update_rect()


func _on_safe_rect_changed(_rect: Rect2) -> void:
	_update_rect()


func _update_rect() -> void:
	SafeArea.apply_offsets(self, Vector4.ZERO)
