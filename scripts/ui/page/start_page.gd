extends "res://scripts/ui/page/menu_page.gd"

const AppSettings := preload("res://scripts/ui/external/app_settings.gd")
const ExternalUi := preload("res://scripts/ui/external/external_ui.gd")
const ArcadeLeaderboard := preload("res://scripts/arcade/arcade_leaderboard.gd")
const LISTENER_GROUP := &"arcade_leaderboard_listeners"
const MenuEntryScene: PackedScene = preload("res://scene/ui/component/menu_entry.tscn")

@onready var developer: Button = $Content/Stage/BottomRight
@onready var resume: MenuEntry = $Content/Stage/MenuScroll/MenuList/ContinueButton
@onready var start: MenuEntry = $Content/Stage/MenuScroll/MenuList/RpgButton
@onready var arcade: MenuEntry = $Content/Stage/MenuScroll/MenuList/ChallengeButton
@onready var _intro_player: AnimationPlayer = $AnimationPlayer
@onready var _empty_arcade: String = arcade.description
var _continue_slot := ""


static func is_showcase_run() -> bool:
	return OS.has_feature("ios") and OS.get_environment("SHOWCASE_RUN") in ["keep", "expand", "long", "verify"]


func _ready() -> void:
	set_process(false)
	AppSettings.apply_on_startup()
	_ensure_net_room_entry()
	super()
	add_to_group(LISTENER_GROUP)
	developer.pressed.connect(_leave_menu.bind("developer_page", -1.0))
	_continue_slot = RpgSaveSlotCatalog.newest()
	resume.description = _save_note()
	resume.disabled = _continue_slot.is_empty()
	resume.focus_mode = Control.FOCUS_NONE if resume.disabled else Control.FOCUS_ALL
	resume.mouse_filter = Control.MOUSE_FILTER_IGNORE if resume.disabled else Control.MOUSE_FILTER_STOP
	if not resume.disabled:
		start.tooltip_text = "新局不会覆盖手动存档，自动存档会随进度轮换。"
	_refresh_arcade_summary()
	if is_showcase_run():
		_run_showcase.call_deferred()
		return
	$Content/Version.text = ProjectSettings.get_setting("application/config/version", "")
	_present()


func _save_note() -> String:
	if _continue_slot.is_empty():
		return resume.description
	var meta := RpgSaveSlotCatalog.metadata(_continue_slot)
	var place := String(meta.get("well_name", ""))
	if place.is_empty():
		place = "旧版存档" if _continue_slot == RpgSaveSlotCatalog.LEGACY_ID else "最近存档"
	var stamp := String(meta.get("saved_at_text", "")).left(16)
	return place if stamp.is_empty() else place + " · " + stamp


func _present() -> void:
	_focus_first()
	# 返回菜单时直接显示操作区，避免每次离开二级页都要再看片头。
	if not get_tree().has_meta(&"home_intro_played") and not get_tree().has_meta(RETURNING):
		_split_intro()
	get_tree().set_meta(&"home_intro_played", true)
	if get_tree().has_meta(RETURNING):
		get_tree().remove_meta(RETURNING)
		developer.grab_focus()
		_enter_menu(-1.0)


func _input(event: InputEvent) -> void:
	super(event)
	if _intro_player.is_playing() and event.is_pressed() and not event.is_echo():
		_finish_intro()
		get_viewport().set_input_as_handled()


func _split_intro() -> void:
	_intro_player.play(&"intro")
	_intro_player.advance(0)


func _finish_intro() -> void:
	_intro_player.seek(_intro_player.current_animation_length, true)
	_intro_player.stop(true)


func _on_challenge_pressed() -> void:
	SceneManager.change_scene("arcade_page")


## 正常 RPG 多人房间入口（本机/LAN）：在菜单列表末尾追加本地动作项，不占用街机联机入口。
func _ensure_net_room_entry() -> void:
	var list: Node = $Content/Stage/MenuScroll/MenuList
	if list == null or list.has_node("RpgNetButton"):
		return
	var entry: Button = MenuEntryScene.instantiate()
	entry.name = "RpgNetButton"
	entry.set("title", "多人房间")
	entry.set("description", "本机或局域网合作：开房 / 入房")
	entry.set("local_action", true)
	entry.pressed.connect(_on_net_room_pressed)
	list.add_child(entry)


func _on_net_room_pressed() -> void:
	SceneManager.change_scene("rpg_net_room_page")


## 设置清除街机战绩后由 call_group 调用，首页的街机入口说明随之刷新。
func refresh_records() -> void:
	_refresh_arcade_summary()
	_fit_content.call_deferred()


func _refresh_arcade_summary() -> void:
	var last := ArcadeLeaderboard.latest_record()
	arcade.description = _empty_arcade if last.is_empty() else (
		"上局 %d 分 · 击毁 %d 艘" % [last.score, last.kills])


func _run_showcase() -> void:
	var run := OS.get_environment("SHOWCASE_RUN")
	if OS.get_environment("AUTOMATED_TEST_MUTE_AUDIO") == "1":
		AudioServer.set_bus_mute(AudioServer.get_bus_index(&"Master"), true)
	if run == "keep":
		get_window().content_scale_aspect = Window.CONTENT_SCALE_ASPECT_KEEP
	print("SHOWCASE_START ", run, " ", get_window().size, " ", get_viewport_rect().size)
	SimRng.lock_to(20261223)
	seed(20261223)
	_on_showcase_pressed()


func _on_showcase_pressed() -> void:
	SceneManager.change_scene("space_showcase_test")


func _on_rpg_pressed() -> void:
	RpgSession.start_new_session(true)

func _on_continue_pressed() -> void:
	if _continue_slot.is_empty():
		return
	var result := RpgSession.load_slot(_continue_slot)
	if not result.ok:
		$Content/SaveFeedback.text = result.reason + "。仍可选择新游戏，不会自动覆盖旧文件。"
		$Content/SaveFeedback.show()


func _on_settings_pressed() -> void:
	ExternalUi.open(self, "settings")
