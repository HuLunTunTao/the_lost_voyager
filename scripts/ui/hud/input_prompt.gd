class_name InputPrompt
extends RefCounted

## 统一输入设备识别与动态按键提示：
## 自动跟踪玩家最近一次有效输入（键鼠 / PlayStation / Xbox / Switch / 通用手柄），
## 为 HUD、太空提示、站内交互与平板 OS 提供一致的设备按键文案。

enum Device { KEYBOARD, JOY, TOUCH }

enum JoyStyle {
	GENERIC,
	PLAYSTATION,
	XBOX,
	SWITCH,
}

const SLOT_ACTIONS: PackedStringArray = [
	"fire_slot_0",
	"fire_slot_1",
	"fire_slot_2",
	"fire_slot_3",
]

const JOY_SLOT_LABELS: PackedStringArray = ["X", "Y", "A", "B"]
const PS_SLOT_LABELS: PackedStringArray = ["□", "△", "×", "○"]
const SWITCH_SLOT_LABELS: PackedStringArray = ["Y", "X", "B", "A"]

static var last_device: Device = Device.KEYBOARD
static var last_joy_style: JoyStyle = JoyStyle.GENERIC
static var last_joy_device_id: int = -1
static var last_joy_name: String = ""


## 记录最新输入事件；返回 true 表示设备类型或手柄样式发生了切换。
static func note(event: InputEvent) -> bool:
	if event == null:
		return false
	var prev_device := last_device
	var prev_style := last_joy_style
	if event is InputEventMouse and event.device == InputEvent.DEVICE_ID_EMULATION:
		return false
	if event is InputEventScreenTouch and event.is_pressed():
		last_device = Device.TOUCH
	elif event is InputEventKey and event.is_pressed() and not event.is_echo():
		last_device = Device.KEYBOARD
	elif event is InputEventMouseButton and event.is_pressed():
		last_device = Device.KEYBOARD
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if mm.relative.length_squared() >= 16.0:
			last_device = Device.KEYBOARD
	elif event is InputEventJoypadButton and event.is_pressed():
		_note_joy_device(event.device)
	elif event is InputEventJoypadMotion and absf((event as InputEventJoypadMotion).axis_value) >= 0.45:
		_note_joy_device(event.device)
	return last_device != prev_device or last_joy_style != prev_style


static func force_device(device: Device, joy_style: JoyStyle = JoyStyle.GENERIC) -> bool:
	var changed := last_device != device or (device == Device.JOY and last_joy_style != joy_style)
	last_device = device
	if device == Device.JOY:
		last_joy_style = joy_style
	return changed


static func _note_joy_device(device_id: int) -> void:
	last_device = Device.JOY
	last_joy_device_id = device_id
	var joy_name := Input.get_joy_name(device_id)
	var joy_guid := Input.get_joy_guid(device_id)
	last_joy_name = joy_name
	last_joy_style = classify_joy_name(joy_name, joy_guid)


static func classify_joy_name(joy_name: String, joy_guid: String = "") -> JoyStyle:
	var combined := ("%s %s" % [joy_name, joy_guid]).to_lower()
	if (
		combined.contains("playstation")
		or combined.contains("dualsense")
		or combined.contains("dualshock")
		or combined.contains("ps5")
		or combined.contains("ps4")
		or combined.contains("ps3")
		or combined.contains("sony")
		or combined.contains("wireless controller")
	):
		return JoyStyle.PLAYSTATION
	if (
		combined.contains("nintendo")
		or combined.contains("switch")
		or combined.contains("joy-con")
		or combined.contains("joycon")
		or combined.contains("pro controller")
	):
		return JoyStyle.SWITCH
	if (
		combined.contains("xbox")
		or combined.contains("xinput")
		or combined.contains("microsoft")
		or combined.contains("x-box")
	):
		return JoyStyle.XBOX
	return JoyStyle.GENERIC


static func device_display_name() -> String:
	if last_device == Device.TOUCH:
		return "触控"
	if last_device == Device.KEYBOARD:
		return "键鼠"
	match last_joy_style:
		JoyStyle.PLAYSTATION:
			return "PS 手柄"
		JoyStyle.XBOX:
			return "Xbox 手柄"
		JoyStyle.SWITCH:
			return "Switch 手柄"
		_:
			return "手柄"


static func slot_label(index: int) -> String:
	if index < 0 or index >= SLOT_ACTIONS.size():
		return "?"
	if last_device == Device.JOY:
		match last_joy_style:
			JoyStyle.PLAYSTATION:
				return PS_SLOT_LABELS[index]
			JoyStyle.SWITCH:
				return SWITCH_SLOT_LABELS[index]
			_:
				return JOY_SLOT_LABELS[index]
	var action := SLOT_ACTIONS[index]
	if not InputMap.has_action(action):
		return "?"
	for event in InputMap.action_get_events(action):
		if event is InputEventKey:
			var key := event as InputEventKey
			var code := key.physical_keycode if key.physical_keycode != KEY_NONE else key.keycode
			var text := OS.get_keycode_string(code)
			if not text.is_empty():
				return text
	return "?"


## 返回指定逻辑动作在当前输入设备下的可读提示文案（不含外层括号）。
static func action_label(action_id: StringName) -> String:
	if last_device == Device.TOUCH:
		return {&"move": "摇杆", &"thrust": "推进", &"brake": "刹车", &"interact": "交互",
			&"space_interact": "交互", &"toggle_weapons": "武器", &"cancel": "返回",
			&"camera_zoom": "捏合"}.get(action_id, "点击")
	if action_id == &"open_notification" or action_id == &"dismiss_notification":
		return _mapped_label(action_id)
	if last_device == Device.KEYBOARD:
		match action_id:
			&"interact", &"space_interact":
				return "F"
			&"raid":
				return "G"
			&"toggle_weapons":
				return "X"
			&"tablet":
				return "Tab"
			&"starmap":
				return "M"
			&"cancel":
				return "Esc"
			&"tab_prev":
				return "Q"
			&"tab_next":
				return "E"
			&"camera_zoom":
				return "+/-"
			&"move":
				return "WASD"
			&"thrust":
				return "鼠标左键"
			&"brake":
				return "鼠标右键"
			_:
				return String(action_id)

	match last_joy_style:
		JoyStyle.PLAYSTATION:
			match action_id:
				&"interact":
					return "×"
				&"space_interact":
					return "R1"
				&"raid":
					return "方向键下"
				&"toggle_weapons":
					return "方向键上"
				&"tablet":
					return "Options"
				&"starmap":
					return "方向键右"
				&"cancel":
					return "○"
				&"tab_prev":
					return "L1"
				&"tab_next":
					return "R1"
				&"camera_zoom":
					return "L1"
				&"move":
					return "左摇杆"
				&"thrust":
					return "R2"
				&"brake":
					return "L2"
		JoyStyle.SWITCH:
			match action_id:
				&"interact":
					return "B"
				&"space_interact":
					return "R"
				&"raid":
					return "方向键下"
				&"toggle_weapons":
					return "方向键上"
				&"tablet":
					return "+"
				&"starmap":
					return "方向键右"
				&"cancel":
					return "A"
				&"tab_prev":
					return "L"
				&"tab_next":
					return "R"
				&"camera_zoom":
					return "L"
				&"move":
					return "左摇杆"
				&"thrust":
					return "ZR"
				&"brake":
					return "ZL"
		_:
			match action_id:
				&"interact":
					return "A"
				&"space_interact":
					return "RB"
				&"raid":
					return "方向键下"
				&"toggle_weapons":
					return "方向键上"
				&"tablet":
					return "Menu"
				&"starmap":
					return "方向键右"
				&"cancel":
					return "B"
				&"tab_prev":
					return "LB"
				&"tab_next":
					return "RB"
				&"camera_zoom":
					return "LB"
				&"move":
					return "左摇杆"
				&"thrust":
					return "RT"
				&"brake":
					return "LT"
	return String(action_id)


static func bracket(action_id: StringName) -> String:
	return "[%s]" % action_label(action_id)


## Native InputMap actions intentionally show the same events that are handled.
## No binding for the current device means the card only advertises clicking.
static func _mapped_label(action_id: StringName) -> String:
	if not InputMap.has_action(action_id): return ""
	for event: InputEvent in InputMap.action_get_events(action_id):
		if event is InputEventKey and last_device == Device.KEYBOARD:
			var code: Key = event.keycode
			if code == KEY_NONE:
				code = event.physical_keycode
				if DisplayServer.get_name() != "headless":
					var translated := DisplayServer.keyboard_get_keycode_from_physical(code)
					if translated != KEY_NONE: code = translated
			if code == KEY_NONE: continue
			var keys := PackedStringArray()
			if event.ctrl_pressed: keys.append("Ctrl")
			if event.alt_pressed: keys.append("Alt")
			if event.shift_pressed: keys.append("Shift")
			if event.meta_pressed: keys.append("Meta")
			keys.append(OS.get_keycode_string(code))
			return "+".join(keys)
		if event is InputEventJoypadButton and last_device == Device.JOY:
			if event.device >= 0 and event.device != last_joy_device_id: continue
			return _joy_button_label(event.button_index)
	return ""


static func _joy_button_label(button: JoyButton) -> String:
	match button:
		JOY_BUTTON_LEFT_STICK: return "L3"
		JOY_BUTTON_RIGHT_STICK: return "R3"
		JOY_BUTTON_LEFT_SHOULDER: return "L1" if last_joy_style == JoyStyle.PLAYSTATION else ("L" if last_joy_style == JoyStyle.SWITCH else "LB")
		JOY_BUTTON_RIGHT_SHOULDER: return "R1" if last_joy_style == JoyStyle.PLAYSTATION else ("R" if last_joy_style == JoyStyle.SWITCH else "RB")
		JOY_BUTTON_DPAD_UP: return "方向键上"
		JOY_BUTTON_DPAD_DOWN: return "方向键下"
		JOY_BUTTON_DPAD_LEFT: return "方向键左"
		JOY_BUTTON_DPAD_RIGHT: return "方向键右"
		JOY_BUTTON_A, JOY_BUTTON_B, JOY_BUTTON_X, JOY_BUTTON_Y:
			var labels := ["A","B","X","Y"]
			if last_joy_style == JoyStyle.PLAYSTATION: labels = ["×","○","□","△"]
			elif last_joy_style == JoyStyle.SWITCH: labels = ["B","A","Y","X"]
			return labels[button]
		JOY_BUTTON_BACK: return "Share" if last_joy_style == JoyStyle.PLAYSTATION else ("-" if last_joy_style == JoyStyle.SWITCH else "View")
		JOY_BUTTON_START: return "Options" if last_joy_style == JoyStyle.PLAYSTATION else ("+" if last_joy_style == JoyStyle.SWITCH else "Menu")
		_: return "按钮 %d" % (button+1)
