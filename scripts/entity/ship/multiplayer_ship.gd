class_name MultiplayerShip
extends Ship

## 联机舰：本机 Pilot 写命令 → 同步器复制到服务器 → 服务器做物理/开火。
## 非权威端不跑完整物理，只接收位置 / 血 / 热量与过热状态 / 弹药。

@onready var player_input_multiplayer_synchronizer: MultiplayerSynchronizer = $PlayerInputMultiplayerSynchronizer

var owner_peer_id: int = -1
var input_multiplayer_authority: int = 1
var has_multiplayer_game_over_called: bool = false


func _ready() -> void:
	if player_input_multiplayer_synchronizer:
		player_input_multiplayer_synchronizer.set_multiplayer_authority(input_multiplayer_authority)
		# 固定 tick 的渲染间帧不允许旧飞机的手柄回退覆盖同步命令。
		player_input_multiplayer_synchronizer.set_process(false)
	super._ready()
	if _is_local_input():
		_ensure_local_camera()


func _setup_pilot() -> void:
	if _is_local_input():
		_pilot = LocalPlayerPilot.new()
	else:
		_pilot = Pilot.new()
	_pilot.name = "Pilot"
	add_child(_pilot)


func _tick_combat(delta: float) -> void:
	if is_dead:
		return
	var sync := player_input_multiplayer_synchronizer
	if _Replay.mode != _Replay.Mode.PLAYBACK and sync and sync.is_multiplayer_authority():
		sync.write_command(super._combat_command())
	if is_multiplayer_authority():
		super._tick_combat(delta)
	else:
		_tick_flash(delta)


func _combat_command() -> ShipCommand:
	var sync := player_input_multiplayer_synchronizer
	return sync.to_command() if sync else ShipCommand.new()


func _is_local_input() -> bool:
	return input_multiplayer_authority == multiplayer.get_unique_id()


func _ensure_local_camera() -> void:
	if get_node_or_null("Camera2D") != null:
		return
	var camera := Camera2D.new()
	camera.name = "Camera2D"
	add_child(camera)
	camera.make_current()


func hit(value, damage_type: CombatDamage.Type = CombatDamage.Type.UNTYPED) -> void:
	if is_multiplayer_authority():
		super.hit(value, damage_type)


func _hit_feedback() -> void:
	start_flash_rpc.rpc()


func _die() -> void:
	# 在 Spawner 删除节点前可靠广播，双方都执行相同的死亡表现和清理。
	_finish_match.rpc()


@rpc("authority", "call_local", "reliable")
func _finish_match() -> void:
	if has_multiplayer_game_over_called:
		return
	has_multiplayer_game_over_called = true
	var won := not _is_local_input()
	hp = 0
	shield = 0.0
	_apply_death()
	# 客户端等待 MultiplayerSpawner 的 despawn，提前释放会丢失复制 ID。
	if is_multiplayer_authority():
		queue_free()
	Global.is_last_game_win = won
	Global.win_or_lose(won)


@rpc("authority", "call_local")
func start_flash_rpc() -> void:
	_flash()
	if _is_local_input():
		Input.start_joy_vibration(Global.joy_id, 0.8, 0.8, 0.5)
