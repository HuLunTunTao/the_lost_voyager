extends RefCounted

## 站内是 Node2D，飞行场景继承 Ground。只共享界面状态，暂停、接驳和提示刷新由场景决定。
var active: Control
var root: Control
var _modal_id: StringName = &""
var _center_panel_connection: Callable = Callable()


func attach(layer: CanvasLayer, root_name: String) -> void:
	root = Control.new()
	root.name = root_name
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(root)
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func handle_input(event: InputEvent, base_mode: int, close_panel: Callable, open_page: Callable) -> void:
	if active is TabletShell or not is_instance_valid(root):
		return
	var mode := PlayerInputService.current_mode()
	if PlayerInputService.is_event_action(event, &"cancel"):
		if mode == PlayerInputService.InputMode.UI_MODAL and is_instance_valid(active):
			root.get_viewport().set_input_as_handled()
			close_panel.call()
		return
	if mode != base_mode:
		return
	for page: StringName in [&"tablet", &"starmap"]:
		if PlayerInputService.is_event_action(event, page):
			root.get_viewport().set_input_as_handled()
			open_page.call(&"" if page == &"tablet" else page)
			return


func _release_panel() -> void:
	if _center_panel_connection.is_valid():
		if SafeArea.safe_rect_changed.is_connected(_center_panel_connection):
			SafeArea.safe_rect_changed.disconnect(_center_panel_connection)
		_center_panel_connection = Callable()
	if is_instance_valid(active):
		if active is TabletShell:
			active.restore_time()
		active.queue_free()
	active = null


func open(panel: Control, modal_id: StringName) -> void:
	var previous := _modal_id
	_release_panel()
	active = panel
	_modal_id = modal_id
	# 替换时先压入新模态，避免短暂恢复移动和武器输入。
	PlayerInputService.push_modal(modal_id)
	if previous != &"" and previous != modal_id:
		PlayerInputService.pop_modal(previous)
	root.add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if panel is CenterContainer:
		# 居中弹窗以安全区为父矩形，避免刘海一侧把弹窗整体推偏。
		SafeArea.apply_offsets(panel, Vector4.ZERO)
		_center_panel_connection = _inset_center_panel.bind(panel)
		SafeArea.safe_rect_changed.connect(_center_panel_connection)


func _inset_center_panel(_rect: Rect2, panel: Control) -> void:
	if is_instance_valid(panel):
		SafeArea.apply_offsets(panel, Vector4.ZERO)


func close() -> void:
	_release_panel()
	var previous := _modal_id
	_modal_id = &""
	if previous != &"":
		PlayerInputService.pop_modal(previous)


func toast(scene: Node, message: String, seconds: float, style: int) -> void:
	var source := weakref(scene) as WeakRef
	NotificationService.show(message, "", seconds, style, false, null, func() -> bool:
		var node := source.get_ref() as Node
		return is_instance_valid(node) and node.is_inside_tree())
