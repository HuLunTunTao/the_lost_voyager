extends RefCounted

## 本机设置读写：音量与全屏。系统菜单修改后立即应用，启动时由首页统一恢复。
const CameraZoom := preload("res://scripts/camera/camera_zoom.gd")

const PATH := "user://settings.cfg"


static func load_volume() -> float:
	var config := ConfigFile.new()
	if config.load(PATH) != OK:
		return 1.0
	return clampf(float(config.get_value("audio", "master", 1.0)), 0.0, 1.0)


static func load_fullscreen() -> bool:
	var config := ConfigFile.new()
	if config.load(PATH) != OK:
		return false
	return bool(config.get_value("display", "fullscreen", false))


static func save_volume(value: float) -> void:
	var config := ConfigFile.new()
	config.load(PATH)
	config.set_value("audio", "master", clampf(value, 0.0, 1.0))
	config.save(PATH)


static func save_fullscreen(enabled: bool) -> void:
	var config := ConfigFile.new()
	config.load(PATH)
	config.set_value("display", "fullscreen", enabled)
	config.save(PATH)


static func load_arcade_zoom() -> float:
	var config := ConfigFile.new()
	if config.load(PATH) != OK:
		return CameraZoom.MIN
	return CameraZoom.clamp_zoom(float(config.get_value("camera", "arcade_zoom", CameraZoom.MIN)))


static func save_arcade_zoom(value: float) -> void:
	var config := ConfigFile.new()
	config.load(PATH)
	config.set_value("camera", "arcade_zoom", CameraZoom.clamp_zoom(value))
	config.save(PATH)


static func apply_volume(value: float) -> void:
	var bus := AudioServer.get_bus_index(&"Master")
	if bus >= 0:
		AudioServer.set_bus_volume_linear(bus, clampf(value, 0.0, 1.0))


static func supports_fullscreen() -> bool:
	return OS.get_name() not in ["iOS", "Android"]


static func apply_fullscreen(enabled: bool) -> void:
	if not supports_fullscreen():
		return
	var mode := DisplayServer.WINDOW_MODE_FULLSCREEN if enabled else DisplayServer.WINDOW_MODE_WINDOWED
	if DisplayServer.window_get_mode() != mode:
		DisplayServer.window_set_mode(mode)


static func apply_on_startup() -> void:
	var config := ConfigFile.new()
	if config.load(PATH) != OK:
		return
	if config.has_section_key("audio", "master"):
		apply_volume(float(config.get_value("audio", "master", 1.0)))
	if config.has_section_key("display", "fullscreen"):
		apply_fullscreen(bool(config.get_value("display", "fullscreen", false)))


const CHANNELS := {&"Music": "背景音乐", &"SFX": "游戏音效", &"UI": "界面音效"}


static func apply_audio() -> void:
	var config := ConfigFile.new()
	config.load(PATH)
	apply_volume(float(config.get_value("audio", "master", 1.0)))
	for bus in CHANNELS:
		set_channel(bus, float(config.get_value("audio", String(bus).to_lower(), 1.0)), false)


static func set_channel(bus: StringName, level: float, persist := true) -> void:
	var index := AudioServer.get_bus_index(bus)
	if index < 0 or not CHANNELS.has(bus):
		return
	level = clampf(level, 0.0, 1.0)
	AudioServer.set_bus_volume_linear(index, level)
	AudioServer.set_bus_mute(index, level == 0.0)
	if persist:
		var config := ConfigFile.new()
		config.load(PATH)
		config.set_value("audio", String(bus).to_lower(), level)
		config.save(PATH)
