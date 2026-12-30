extends Node

const start_scene = preload("res://scene/ui/page/start_page.tscn")

var multiplayer_scene = preload("res://scene/ground/multiplayer_ground.tscn")

var multiplayer_connect_page=preload("res://scene/ui/page/multiplayer_connect_page.tscn")

const RECRUITMENT_GROUND: PackedScene = preload("res://scene/ground/recruitment_ground.tscn")
const ARCADE_PAGE: PackedScene = preload("res://scene/ui/page/arcade_page.tscn")
const RPG_NET_ROOM_PAGE: PackedScene = preload("res://scene/ui/page/rpg_net_room_page.tscn")
const RPG_GUEST_WELL: PackedScene = preload("res://scene/ground/rpg_guest_well.tscn")
const GRAVITY_WELL_GROUND: PackedScene = preload("res://scene/ground/gravity_well_ground.tscn")
const STATION_INTERIOR: PackedScene = preload("res://scene/ground/station_interior.tscn")
const Presentation := preload("res://scripts/ui/hud/scene_presentation.gd")

## 新场景至少在黑幕下画出这么多帧再揭幕，把首帧着色器卡顿留在黑屏里。
const _COVER_WARM_FRAMES := 2

var _quit_requested: bool = false
## 幕布和地名卡是场景自动加载，不在这里实例化，换场景也不会被拆掉。
@onready var _presentation: Presentation = get_node(^"/root/ScenePresentation") as Presentation
## 为 true 时这次换场景属于进井/进站，不要把刚盖上的幕布清掉。
var _presented_change: bool = false
var _reveal_id: int = 0
var _pending_reveal: int = -1
var _warm_frames: int = 0
var _covered_scene: Node
var _hidden_scene: CanvasItem

func _ready() -> void:
	# 窗口关闭也走收尾，不能让默认立即quit跳过脱树对象池和音频退休队列。
	get_tree().auto_accept_quit = false


func begin_presented_change() -> void:
	_reveal_id += 1
	_pending_reveal = -1
	_warm_frames = 0
	_presented_change = true
	_covered_scene = get_tree().current_scene
	_hide_current_scene()
	_presentation.cover()
	# 旧场景已藏起，这一帧只画黑幕并立刻交换缓冲。后面的 instantiate 就冻在黑屏上。
	_present_black_frame()


func finish_presented_change(kicker: String, title: String, subtitle: String) -> void:
	_presented_change = false
	_hidden_scene = null
	_presentation.prepare(kicker, title, subtitle)
	# headless 主循环不调用 RenderingServer.draw()，frame_post_draw 永远不会来。
	# 若继续等揭幕，幕布会停在全屏挡指针，到达提示也一直被扣住。
	if not _can_present_frames():
		_pending_reveal = -1
		_covered_scene = null
		_presentation.dismiss()
		return
	_pending_reveal = _reveal_id
	_warm_frames = 0
	if not RenderingServer.frame_post_draw.is_connected(_on_cover_presented):
		RenderingServer.frame_post_draw.connect(_on_cover_presented)


func cancel_presented_change() -> void:
	_reveal_id += 1
	_pending_reveal = -1
	_presented_change = false
	_restore_hidden_scene()
	_presentation.abort()


func defer_arrival_toast(callback: Callable) -> bool:
	return _presentation.defer_arrival_toast(callback)


func presented_title() -> String:
	return _presentation.current_title()


func presented_kicker() -> String:
	return _presentation.current_kicker()


func presented_cover_blocks() -> bool:
	return _presentation.covers_screen()


func presented_holds_toast() -> bool:
	return _presentation.holds_arrival_toast()


func presented_is_clear() -> bool:
	return _presentation.is_clear()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		request_quit()

func request_quit(exit_code: int = 0) -> void:
	if _quit_requested:
		return
	_quit_requested = true
	var tree := get_tree()
	# 保留等待协程的owner到quit；其余节点由共用流程删除。
	var cleaned := await RuntimeCleanup.cleanup_tree(tree, self)
	tree.quit(exit_code if cleaned or exit_code != 0 else 1)

func change_scene(scene_name: String) -> Error:
	if scene_name == "gravity_well_ground":
		return change_world_scene(RpgSession.ensure_state().current_well_id)
	return _change_named_scene(scene_name)


func change_world_scene(well_id: StringName, universe: UniverseState = null) -> Error:
	if not universe: universe = RpgSession.ensure_state()
	return _change_world_scene_to(well_id, universe)


## 内部交接：入树前把会话与目标井注入未入树实例；发布与写回仍由 RpgSession 在同一调用栈完成。
func _change_world_scene_to(well_id: StringName, universe: UniverseState) -> Error:
	if not universe.get_well(well_id): return ERR_DOES_NOT_EXIST
	var source := RpgCatalog.scene_path_for(well_id)
	var packed := GRAVITY_WELL_GROUND
	if not source.is_empty():
		packed = load(source) as PackedScene
		if not packed: return ERR_CANT_OPEN
	var instance := packed.instantiate()
	if not instance: return ERR_CANT_CREATE
	var ground := instance as GravityWellGround
	if not ground or (not source.is_empty() and (not ground.initial_config or ground.initial_config.well_id != well_id)):
		instance.free()
		push_error("重力井场景和目标不符: %s (%s)" % [source,well_id])
		return ERR_INVALID_DATA
	ground.configure_world(universe, well_id)
	var result := get_tree().change_scene_to_node(instance)
	if result != OK:
		instance.free()
		return result
	_clear_unpresented_overlay()
	return result


func _change_named_scene(scene_name: String) -> Error:
	var scene_to_load
	match scene_name:
		"developer_page":
			scene_to_load = load("res://scene/ui/page/developer_page.tscn")
		"audio_lab":
			scene_to_load = load("res://scene/developer/audio_lab.tscn")
		"start_page":
			scene_to_load=start_scene
		"space_showcase_test":
			scene_to_load = load("res://scene/showcase/space_showcase_test.tscn")
		"multiplayer_scene":
			scene_to_load=multiplayer_scene
		"multiplayer_connect_page":
			scene_to_load=multiplayer_connect_page
		"rpg_net_room_page":
			scene_to_load=RPG_NET_ROOM_PAGE
		"rpg_guest_well":
			scene_to_load=RPG_GUEST_WELL
		"recruitment_ground":
			scene_to_load=RECRUITMENT_GROUND
		"arcade_page":
			scene_to_load=ARCADE_PAGE
		"station_interior":
			scene_to_load=STATION_INTERIOR

	if scene_to_load == null: return ERR_DOES_NOT_EXIST
	var result := get_tree().change_scene_to_packed(scene_to_load)
	if result == OK:
		_clear_unpresented_overlay()
	return result


func _clear_unpresented_overlay() -> void:
	if _presented_change or _presentation == null:
		return
	_reveal_id += 1
	_pending_reveal = -1
	_covered_scene = null
	_hidden_scene = null
	_presentation.dismiss()


func _on_cover_presented() -> void:
	if _pending_reveal != _reveal_id:
		_disconnect_cover_presented()
		return
	if not _new_scene_is_current():
		return
	_warm_frames += 1
	if _warm_frames < _COVER_WARM_FRAMES:
		return
	_disconnect_cover_presented()
	_pending_reveal = -1
	_covered_scene = null
	_presentation.reveal()


func _new_scene_is_current() -> bool:
	var current := get_tree().current_scene
	if current == null:
		return false
	if not is_instance_valid(_covered_scene):
		return true
	return current != _covered_scene


func _hide_current_scene() -> void:
	_hidden_scene = null
	var current := get_tree().current_scene
	if current is CanvasItem and (current as CanvasItem).visible:
		_hidden_scene = current
		_hidden_scene.visible = false


func _restore_hidden_scene() -> void:
	if is_instance_valid(_hidden_scene):
		_hidden_scene.visible = true
	_hidden_scene = null
	_covered_scene = null


func _can_present_frames() -> bool:
	return DisplayServer.get_name() != "headless"


func _present_black_frame() -> void:
	if not _can_present_frames():
		return
	RenderingServer.force_draw(true, 0.0)


func _disconnect_cover_presented() -> void:
	if RenderingServer.frame_post_draw.is_connected(_on_cover_presented):
		RenderingServer.frame_post_draw.disconnect(_on_cover_presented)
