extends Node

## 统一输入状态机 + GUIDE 上下文管理器。
## 用「底座模式（base_mode）+ 模态栈（modal_stack）」隔离太空飞行、站内步行与 UI 焦点，
## 并在切换状态时自动禁用无关上下文、清空积压按键代数及启用松手门闩，防止跨场景/跨焦点串键。

enum InputMode {
	SPACE_FLIGHT,
	STATION_WALK,
	UI_MODAL,
	UI_PAGE,
}

signal mode_changed(old_mode: InputMode, new_mode: InputMode)
signal touch_action(action: StringName)
signal input_device_changed(device: InputPrompt.Device, joy_style: InputPrompt.JoyStyle)

const STICK_DEADZONE: float = 0.22
const MOUSE_SWITCH_DISTANCE_SQUARED: float = 0.25
const THROTTLE_DEADZONE: float = 0.05
const FIRE_ACTIONS: Array[StringName] = [
	&"ship_fire_slot_0",
	&"ship_fire_slot_1",
	&"ship_fire_slot_2",
	&"ship_fire_slot_3",
]
const FIRE_SLOT_KEYS: Array[Array] = [
	[KEY_Q],
	[KEY_W],
	[KEY_E],
	[KEY_R, KEY_B],
]

var _space_context: GUIDEMappingContext
var _station_context: GUIDEMappingContext
var _actions: Dictionary[StringName, GUIDEAction] = {}
var _joy_inputs: Array[GUIDEInputJoyBase] = []
var _press_generations: Dictionary[StringName, int] = {}
var _seen_press_generations: Dictionary[int, Dictionary] = {}
var _mapped_joy_index: int = -1
var _last_mouse_position: Vector2 = Vector2.ZERO
var _has_mouse_position: bool = false
var _controller_aim_active: bool = false
var _controller_aim_direction: Vector2 = Vector2.RIGHT

var _base_mode: InputMode = InputMode.SPACE_FLIGHT
var _modal_stack: Array[StringName] = []
var _effective_mode: InputMode = InputMode.SPACE_FLIGHT
## 切回 SPACE_FLIGHT 时若某槽位对应物理按键仍处于按住状态，则在松手前屏蔽该槽位开火。
var _latched_fire_slots: Dictionary = {}
var _latched_space_fire: bool = false
var touch_pad := preload("res://scripts/ui/hud/touch_pad.gd").new()


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_ensure_ui_joy_bindings()
	_build_space_context()
	_build_station_context()
	_last_mouse_position = _actions[&"aim_mouse"].value_axis_2d
	_has_mouse_position = true
	_refresh_selected_joy_index()
	_apply_context_for_mode(_effective_mode)
	var layer := CanvasLayer.new()
	layer.layer = 21
	add_child(layer)
	layer.add_child(touch_pad)
	touch_pad.fire_pressed.connect(func(slot: int) -> void: _record_just_pressed(FIRE_ACTIONS[slot]))
	if OS.has_feature("mobile"):
		set_prompt_device(InputPrompt.Device.TOUCH)


func _notification(what: int) -> void:
	if what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_WM_WINDOW_FOCUS_OUT]:
		_reset_touch()


func _reset_touch() -> void:
	touch_pad.reset()
	_discard_all_pending_presses()


func _ensure_ui_joy_bindings() -> void:
	# Built-in ui_* actions only contain keyboard events in this project. Bind the
	# physical controller layout once so focused buttons, dialogs and pages work
	# with the same A/B/D-pad conventions as the flight controls.
	var buttons := {
		&"ui_accept": JOY_BUTTON_A,
		&"ui_cancel": JOY_BUTTON_B,
		&"ui_up": JOY_BUTTON_DPAD_UP,
		&"ui_down": JOY_BUTTON_DPAD_DOWN,
		&"ui_left": JOY_BUTTON_DPAD_LEFT,
		&"ui_right": JOY_BUTTON_DPAD_RIGHT,
	}
	for action in buttons:
		if not InputMap.has_action(action) or _has_joy_button(action, buttons[action]):
			continue
		var event := InputEventJoypadButton.new()
		event.device = -1
		event.button_index = buttons[action]
		InputMap.action_add_event(action, event)
	var axes := {
		&"ui_up": [JOY_AXIS_LEFT_Y, -1.0],
		&"ui_down": [JOY_AXIS_LEFT_Y, 1.0],
		&"ui_left": [JOY_AXIS_LEFT_X, -1.0],
		&"ui_right": [JOY_AXIS_LEFT_X, 1.0],
	}
	for action in axes:
		if not InputMap.has_action(action):
			continue
		var mapping: Array = axes[action]
		if _has_joy_axis(action, mapping[0], mapping[1]):
			continue
		var event := InputEventJoypadMotion.new()
		event.device = -1
		event.axis = mapping[0]
		event.axis_value = mapping[1]
		InputMap.action_add_event(action, event)


func _has_joy_button(action: StringName, button: JoyButton) -> bool:
	for mapped in InputMap.action_get_events(action):
		if mapped is InputEventJoypadButton and (mapped as InputEventJoypadButton).button_index == button:
			return true
	return false


func _has_joy_axis(action: StringName, axis: JoyAxis, value: float) -> bool:
	for mapped in InputMap.action_get_events(action):
		if mapped is InputEventJoypadMotion:
			var motion := mapped as InputEventJoypadMotion
			if motion.axis == axis and is_equal_approx(motion.axis_value, value):
				return true
	return false


func _input(event: InputEvent) -> void:
	note_input(event)
	if (event is InputEventScreenTouch or event is InputEventScreenDrag) and touch_pad.handle(event):
		get_viewport().set_input_as_handled()


# 先于 Autoload 消费事件的模态界面仍需更新设备提示。
func note_input(event: InputEvent) -> void:
	var was_touch := _touch_active()
	if InputPrompt.note(event):
		if was_touch or _touch_active():
			_reset_touch()
		input_device_changed.emit(InputPrompt.last_device, InputPrompt.last_joy_style)


func set_prompt_device(device: InputPrompt.Device, joy_style: InputPrompt.JoyStyle = InputPrompt.JoyStyle.GENERIC) -> void:
	if InputPrompt.force_device(device, joy_style):
		_reset_touch()
		input_device_changed.emit(InputPrompt.last_device, InputPrompt.last_joy_style)


func is_event_action(event: InputEvent, action_id: StringName) -> bool:
	if event is InputEventKey:
		var key := event as InputEventKey
		if not key.pressed or key.echo:
			return false
		match action_id:
			&"interact", &"space_interact":
				return key.keycode == KEY_F
			&"toggle_weapons":
				return key.keycode == KEY_X
			&"raid":
				return key.keycode == KEY_G
			&"tablet":
				return key.keycode == KEY_TAB
			&"starmap":
				return key.keycode == KEY_M
			&"cancel":
				return key.keycode == KEY_ESCAPE
			&"tab_prev":
				return key.keycode == KEY_Q
			&"tab_next":
				return key.keycode == KEY_E
	elif event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		if not jb.pressed:
			return false
		match action_id:
			&"interact":
				return jb.button_index == JOY_BUTTON_A
			&"space_interact":
				return jb.button_index == JOY_BUTTON_RIGHT_SHOULDER
			&"toggle_weapons":
				return jb.button_index == JOY_BUTTON_DPAD_UP
			&"raid":
				return jb.button_index == JOY_BUTTON_DPAD_DOWN
			&"tablet":
				return jb.button_index == JOY_BUTTON_START
			&"starmap":
				return jb.button_index == JOY_BUTTON_DPAD_RIGHT
			&"cancel":
				return jb.button_index == JOY_BUTTON_B
			&"tab_prev":
				return jb.button_index == JOY_BUTTON_LEFT_SHOULDER
			&"tab_next":
				return jb.button_index == JOY_BUTTON_RIGHT_SHOULDER
	return false


func _process(_delta: float) -> void:
	_refresh_selected_joy_index()
	if _effective_mode == InputMode.SPACE_FLIGHT:
		_update_release_latches()


func current_mode() -> InputMode:
	return _effective_mode


func base_mode() -> InputMode:
	return _base_mode


func has_open_modal() -> bool:
	return not _modal_stack.is_empty()


## 除开发者工具外，其它模态层会挡住 HUD 通知与 J 跳转。
func blocks_notification_hud() -> bool:
	return has_open_modal() and top_modal() != &"developer_tools"


func top_modal() -> StringName:
	if _modal_stack.is_empty():
		return &""
	return _modal_stack[_modal_stack.size() - 1]


func modal_depth() -> int:
	return _modal_stack.size()


func set_base_mode(mode: InputMode, clear_modal_stack: bool = true) -> void:
	_base_mode = mode
	if clear_modal_stack:
		_modal_stack.clear()
	_recompute_mode()


func push_modal(modal_id: StringName) -> void:
	if modal_id == &"":
		return
	var existing := _modal_stack.find(modal_id)
	if existing >= 0:
		_modal_stack.remove_at(existing)
	_modal_stack.append(modal_id)
	_recompute_mode()


func pop_modal(modal_id: StringName = &"") -> void:
	if _modal_stack.is_empty():
		return
	if modal_id == &"":
		_modal_stack.pop_back()
	else:
		var idx := _modal_stack.rfind(modal_id)
		if idx >= 0:
			_modal_stack.remove_at(idx)
	_recompute_mode()


func clear_modals() -> void:
	if _modal_stack.is_empty():
		return
	_modal_stack.clear()
	_recompute_mode()


func station_move_vector() -> Vector2:
	if _effective_mode != InputMode.STATION_WALK:
		return Vector2.ZERO
	if InputPrompt.last_device == InputPrompt.Device.TOUCH:
		return touch_pad.stick
	var action := _actions.get(&"station_move") as GUIDEAction
	if action == null:
		return Vector2.ZERO
	var raw := action.value_axis_2d
	if raw.length() < STICK_DEADZONE:
		return Vector2.ZERO
	return raw.normalized() if raw.length_squared() > 1.0 else raw


func write_command(ship: Node2D, command: ShipCommand, allow_space_fire: bool = false) -> ShipCommand:
	command.thrusting = false
	command.thrust_strength = 0.0
	command.brake_strength = 0.0
	command.fire_slots.resize(4)
	command.fire_held.resize(4)
	command.fire_slots.fill(false)
	command.fire_held.fill(false)
	if _effective_mode != InputMode.SPACE_FLIGHT or not ship.get_window().has_focus():
		_discard_pending_just_presses(ship)
		command.aim_direction = ship.facing_direction() if ship.has_method("facing_direction") else Vector2.RIGHT
		return command

	_update_release_latches()
	command.aim_direction = current_aim_direction(ship)
	command.brake_strength = _pedal_strength(&"brake_mouse", &"brake_joy")
	command.thrust_strength = throttle_strength() if command.brake_strength == 0.0 else 0.0
	command.thrusting = command.thrust_strength > 0.0
	for i in FIRE_ACTIONS.size():
		var action := FIRE_ACTIONS[i]
		var pressed := _consume_just_pressed(ship, action)
		var held := touch_pad.held(i) if _touch_active() else _actions[action].is_triggered()
		if bool(_latched_fire_slots.get(i, false)):
			command.fire_slots[i] = false
			command.fire_held[i] = false
		else:
			command.fire_slots[i] = pressed
			command.fire_held[i] = held
	var space_just_pressed := _consume_just_pressed(ship, &"ship_fire_slot_0_space")
	if allow_space_fire and space_just_pressed and not _latched_space_fire:
		command.fire_slots[0] = true
	return command


func aim_stick_vector() -> Vector2:
	if _effective_mode != InputMode.SPACE_FLIGHT:
		return Vector2.ZERO
	return touch_pad.stick if _touch_active() else _actions[&"aim_stick"].value_axis_2d


func _touch_active() -> bool:
	return InputPrompt.last_device == InputPrompt.Device.TOUCH


func is_throttle_active() -> bool:
	return throttle_strength() > 0.0


func throttle_strength() -> float:
	return _pedal_strength(&"throttle_mouse", &"throttle_joy")


func camera_zoom_axis() -> float:
	if _effective_mode != InputMode.SPACE_FLIGHT:
		return 0.0
	var action := _actions.get(&"camera_zoom_axis") as GUIDEAction
	return action.value_axis_1d if action != null else 0.0


func _pedal_strength(mouse: StringName, trigger: StringName) -> float:
	if _effective_mode != InputMode.SPACE_FLIGHT:
		return 0.0
	if _touch_active():
		return float(touch_pad.held(4 if mouse == &"throttle_mouse" else 5))
	if _actions[mouse].is_triggered():
		return 1.0
	var raw_strength := clampf(absf(_actions[trigger].value_axis_1d), 0.0, 1.0)
	if raw_strength <= THROTTLE_DEADZONE:
		return 0.0
	return (raw_strength - THROTTLE_DEADZONE) / (1.0 - THROTTLE_DEADZONE)


func fire_slot_zero_held() -> bool:
	if _effective_mode != InputMode.SPACE_FLIGHT:
		return false
	if bool(_latched_fire_slots.get(0, false)):
		return false
	return touch_pad.held(0) if _touch_active() else _actions[FIRE_ACTIONS[0]].is_triggered()


## 每个消费者各自记按键代数，炮台和飞船不会抢走对方的这一下。
func consume_fire_slot(consumer: Node2D, slot: int) -> bool:
	if _effective_mode != InputMode.SPACE_FLIGHT:
		return false
	if consumer == null or slot < 0 or slot >= FIRE_ACTIONS.size():
		return false
	var pressed := _consume_just_pressed(consumer, FIRE_ACTIONS[slot])
	if bool(_latched_fire_slots.get(slot, false)):
		return false
	return pressed


## 丢弃该消费者此前积压的开火按键代数。
func discard_pending_presses(consumer: Node2D) -> void:
	if consumer == null:
		return
	_discard_pending_just_presses(consumer)


func _recompute_mode() -> void:
	var next_mode: InputMode = InputMode.UI_MODAL if not _modal_stack.is_empty() else _base_mode
	if next_mode == _effective_mode:
		return
	var old_mode := _effective_mode
	_effective_mode = next_mode
	touch_pad.reset()
	_apply_context_for_mode(_effective_mode)
	_discard_all_pending_presses()
	if _effective_mode == InputMode.SPACE_FLIGHT:
		_arm_release_latches()
	else:
		_latched_fire_slots.clear()
		_latched_space_fire = false
	mode_changed.emit(old_mode, _effective_mode)


func _apply_context_for_mode(mode: InputMode) -> void:
	if _space_context != null:
		if mode == InputMode.SPACE_FLIGHT:
			if not GUIDE.is_mapping_context_enabled(_space_context):
				GUIDE.enable_mapping_context(_space_context)
		elif GUIDE.is_mapping_context_enabled(_space_context):
			GUIDE.disable_mapping_context(_space_context)
	if _station_context != null:
		if mode == InputMode.STATION_WALK:
			if not GUIDE.is_mapping_context_enabled(_station_context):
				GUIDE.enable_mapping_context(_station_context)
		elif GUIDE.is_mapping_context_enabled(_station_context):
			GUIDE.disable_mapping_context(_station_context)


func _arm_release_latches() -> void:
	_latched_fire_slots.clear()
	for i in FIRE_SLOT_KEYS.size():
		if _is_any_slot_key_pressed(i) or _actions[FIRE_ACTIONS[i]].is_triggered():
			_latched_fire_slots[i] = true
	_latched_space_fire = Input.is_key_pressed(KEY_SPACE) or _actions[&"ship_fire_slot_0_space"].is_triggered()


func _update_release_latches() -> void:
	if not _latched_fire_slots.is_empty():
		var to_release: Array[int] = []
		for slot_idx in _latched_fire_slots:
			var i := int(slot_idx)
			if not _is_any_slot_key_pressed(i) and not _actions[FIRE_ACTIONS[i]].is_triggered():
				to_release.append(i)
		for i in to_release:
			_latched_fire_slots.erase(i)
	if _latched_space_fire:
		if not Input.is_key_pressed(KEY_SPACE) and not _actions[&"ship_fire_slot_0_space"].is_triggered():
			_latched_space_fire = false


func _is_any_slot_key_pressed(slot: int) -> bool:
	if slot < 0 or slot >= FIRE_SLOT_KEYS.size():
		return false
	for k in FIRE_SLOT_KEYS[slot]:
		if Input.is_key_pressed(k as Key):
			return true
	return false


func current_aim_direction(ship: Node2D) -> Vector2:
	if _touch_active():
		return touch_pad.aim if touch_pad.aim != Vector2.ZERO else ship.facing_direction()
	var mouse_position: Vector2 = _actions[&"aim_mouse"].value_axis_2d
	if _has_mouse_position and mouse_position.distance_squared_to(_last_mouse_position) > MOUSE_SWITCH_DISTANCE_SQUARED:
		_controller_aim_active = false
	_last_mouse_position = mouse_position
	_has_mouse_position = true

	var stick := aim_stick_vector()
	if stick.length() >= STICK_DEADZONE:
		_controller_aim_direction = stick.normalized()
		_controller_aim_active = true
	if _controller_aim_active:
		return _controller_aim_direction

	var viewport := ship.get_viewport()
	var mouse_global := viewport.get_canvas_transform().affine_inverse() * mouse_position
	var to_mouse := mouse_global - ship.global_position
	if to_mouse.length_squared() > 0.0001:
		return to_mouse.normalized()
	if ship.has_method("facing_direction"):
		return ship.facing_direction()
	return Vector2.RIGHT


func _build_space_context() -> void:
	_space_context = GUIDEMappingContext.new()
	_space_context.display_name = "飞船控制"

	_add_action(_space_context, &"aim_mouse", GUIDEAction.GUIDEActionValueType.AXIS_2D, [_mouse_position_input()])
	_add_action(_space_context, &"aim_stick", GUIDEAction.GUIDEActionValueType.AXIS_2D, [_left_stick_input()])
	_add_action(_space_context, &"throttle_mouse", GUIDEAction.GUIDEActionValueType.BOOL, [_mouse_button_input(MOUSE_BUTTON_LEFT)])
	_add_action(_space_context, &"throttle_joy", GUIDEAction.GUIDEActionValueType.AXIS_1D, [_joy_axis_input(JOY_AXIS_TRIGGER_RIGHT)])
	_add_action(_space_context, &"brake_mouse", GUIDEAction.GUIDEActionValueType.BOOL, [_mouse_button_input(MOUSE_BUTTON_RIGHT)])
	_add_action(_space_context, &"brake_joy", GUIDEAction.GUIDEActionValueType.AXIS_1D, [_joy_axis_input(JOY_AXIS_TRIGGER_LEFT)])
	_add_action(_space_context, &"camera_zoom_axis", GUIDEAction.GUIDEActionValueType.AXIS_1D, [_joy_axis_input(JOY_AXIS_RIGHT_Y)])

	var keyboard_keys: Array[Key] = [KEY_Q, KEY_W, KEY_E, KEY_R]
	var joy_buttons: Array[JoyButton] = [JOY_BUTTON_X, JOY_BUTTON_Y, JOY_BUTTON_A, JOY_BUTTON_B]
	for i in FIRE_ACTIONS.size():
		var inputs: Array[GUIDEInput] = [_key_input(keyboard_keys[i]), _joy_button_input(joy_buttons[i])]
		if i == 3:
			inputs.append(_key_input(KEY_B))
		_add_action(_space_context, FIRE_ACTIONS[i], GUIDEAction.GUIDEActionValueType.BOOL, inputs, true)

	# LocalPlayerPilot 原先额外支持空格开 slot 0；独立 action 保留单机/联机差异。
	_add_action(_space_context, &"ship_fire_slot_0_space", GUIDEAction.GUIDEActionValueType.BOOL, [_key_input(KEY_SPACE)], true)


func _build_station_context() -> void:
	_station_context = GUIDEMappingContext.new()
	_station_context.display_name = "空间站步行"

	var move_action := GUIDEAction.new()
	move_action.name = &"station_move"
	move_action.action_value_type = GUIDEAction.GUIDEActionValueType.AXIS_2D
	move_action.is_remappable = true
	move_action.display_name = "站内移动"
	move_action.display_category = "空间站"
	_actions[&"station_move"] = move_action

	var move_mapping := GUIDEActionMapping.new()
	move_mapping.action = move_action

	var negate_x := GUIDEModifierNegate.new()
	negate_x.x = true
	negate_x.y = false
	negate_x.z = false

	var swizzle_yx := GUIDEModifierInputSwizzle.new()
	swizzle_yx.order = GUIDEModifierInputSwizzle.GUIDEInputSwizzleOperation.YXZ

	var negate_y := GUIDEModifierNegate.new()
	negate_y.x = false
	negate_y.y = true
	negate_y.z = false

	_append_mapping(move_mapping, _key_input(KEY_D), [])
	_append_mapping(move_mapping, _key_input(KEY_RIGHT), [])
	_append_mapping(move_mapping, _key_input(KEY_A), [negate_x])
	_append_mapping(move_mapping, _key_input(KEY_LEFT), [negate_x])
	_append_mapping(move_mapping, _key_input(KEY_S), [swizzle_yx])
	_append_mapping(move_mapping, _key_input(KEY_DOWN), [swizzle_yx])
	_append_mapping(move_mapping, _key_input(KEY_W), [swizzle_yx, negate_y])
	_append_mapping(move_mapping, _key_input(KEY_UP), [swizzle_yx, negate_y])
	_append_mapping(move_mapping, _left_stick_input(), [])

	_station_context.mappings.append(move_mapping)


func _append_mapping(action_mapping: GUIDEActionMapping, input: GUIDEInput, mods: Array) -> void:
	var im := GUIDEInputMapping.new()
	im.input = input
	im.is_remappable = true
	var typed_mods: Array[GUIDEModifier] = []
	for m in mods:
		if m is GUIDEModifier:
			typed_mods.append(m as GUIDEModifier)
	im.modifiers = typed_mods
	action_mapping.input_mappings.append(im)


func _add_action(
		context: GUIDEMappingContext,
		action_name: StringName,
		value_type: GUIDEAction.GUIDEActionValueType,
		inputs: Array,
		track_just_pressed: bool = false
	) -> void:
	var action := GUIDEAction.new()
	action.name = action_name
	action.action_value_type = value_type
	action.is_remappable = true
	action.display_name = String(action_name)
	action.display_category = "飞船"
	_actions[action_name] = action
	if track_just_pressed:
		_press_generations[action_name] = 0
		action.just_triggered.connect(_record_just_pressed.bind(action_name))

	var action_mapping := GUIDEActionMapping.new()
	action_mapping.action = action
	for untyped_input in inputs:
		var input := untyped_input as GUIDEInput
		var input_mapping := GUIDEInputMapping.new()
		input_mapping.input = input
		input_mapping.is_remappable = true
		action_mapping.input_mappings.append(input_mapping)
	context.mappings.append(action_mapping)


func _record_just_pressed(action_name: StringName) -> void:
	# 非 SPACE_FLIGHT 态下绝不记录飞船开火按键代数，从根源阻断跨状态误射。
	if _effective_mode != InputMode.SPACE_FLIGHT:
		return
	_press_generations[action_name] = int(_press_generations.get(action_name, 0)) + 1


func _consume_just_pressed(ship: Node2D, action_name: StringName) -> bool:
	var seen := _press_cursor_for(ship)
	var generation := int(_press_generations.get(action_name, 0))
	var was_pressed := generation > int(seen.get(action_name, 0))
	seen[action_name] = generation
	return was_pressed


func _discard_pending_just_presses(ship: Node2D) -> void:
	var seen := _press_cursor_for(ship)
	for action_name in _press_generations:
		seen[action_name] = _press_generations[action_name]


func _discard_all_pending_presses() -> void:
	for ship_id in _seen_press_generations:
		var seen: Dictionary = _seen_press_generations[ship_id]
		for action_name in _press_generations:
			seen[action_name] = _press_generations[action_name]


func _press_cursor_for(ship: Node2D) -> Dictionary:
	var ship_id := ship.get_instance_id()
	if not _seen_press_generations.has(ship_id):
		var initial: Dictionary = {}
		# 新接入消费者从当前代数起步，不补发出生之前其他界面产生的历史按键。
		for action_name in _press_generations:
			initial[action_name] = _press_generations[action_name]
		_seen_press_generations[ship_id] = initial
		ship.tree_exiting.connect(_forget_press_consumer.bind(ship_id), CONNECT_ONE_SHOT)
	return _seen_press_generations[ship_id]


func _forget_press_consumer(ship_id: int) -> void:
	_seen_press_generations.erase(ship_id)


func _mouse_position_input() -> GUIDEInputMousePosition:
	return GUIDEInputMousePosition.new()


func _mouse_button_input(button: MouseButton) -> GUIDEInputMouseButton:
	var input := GUIDEInputMouseButton.new()
	input.button = button
	return input


func _key_input(key: Key) -> GUIDEInputKey:
	var input := GUIDEInputKey.new()
	input.key = key
	return input


func _joy_button_input(button: JoyButton) -> GUIDEInputJoyButton:
	var input := GUIDEInputJoyButton.new()
	input.button = button
	_joy_inputs.append(input)
	return input


func _left_stick_input() -> GUIDEInputJoyAxis2D:
	var input := GUIDEInputJoyAxis2D.new()
	input.x = JOY_AXIS_LEFT_X
	input.y = JOY_AXIS_LEFT_Y
	_joy_inputs.append(input)
	return input


func _joy_axis_input(axis: JoyAxis) -> GUIDEInputJoyAxis1D:
	var input := GUIDEInputJoyAxis1D.new()
	input.axis = axis
	_joy_inputs.append(input)
	return input


func _refresh_selected_joy_index() -> void:
	var connected_joys := Input.get_connected_joypads()
	if not connected_joys.is_empty() and not connected_joys.has(Global.joy_id):
		Global.joy_id = connected_joys[0]
	var selected_index := connected_joys.find(Global.joy_id)
	if selected_index < 0:
		# 使用连接数作为无效索引，避免 GUIDE 的 -1“任意手柄”默认值。
		selected_index = connected_joys.size()
	if selected_index == _mapped_joy_index:
		return

	_mapped_joy_index = selected_index
	for input in _joy_inputs:
		input.joy_index = _mapped_joy_index
	if _space_context and GUIDE.is_mapping_context_enabled(_space_context):
		GUIDE.disable_mapping_context(_space_context)
		GUIDE.enable_mapping_context(_space_context)
	if _station_context and GUIDE.is_mapping_context_enabled(_station_context):
		GUIDE.disable_mapping_context(_station_context)
		GUIDE.enable_mapping_context(_station_context)
