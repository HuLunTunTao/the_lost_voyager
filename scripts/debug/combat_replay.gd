class_name CombatReplay
extends RefCounted

## 固定物理 tick 的舰船指令录制/回放。默认关闭，不影响正式游玩时钟。

enum Mode { OFF, RECORD, PLAYBACK }

static var mode: int = Mode.OFF
static var uses_fixed_tick: bool = false
static var physics_tick: int = 0
static var path: String = ""
static var _frames: Dictionary = {}
static var _buffer: PackedStringArray = []


static func reset() -> void:
	mode = Mode.OFF
	uses_fixed_tick = false
	physics_tick = 0
	path = ""
	_frames.clear()
	_buffer.clear()


static func begin_record(out_path: String, fixed_tick: bool = true) -> void:
	reset()
	mode = Mode.RECORD
	uses_fixed_tick = fixed_tick
	path = out_path


static func begin_playback(in_path: String, fixed_tick: bool = true) -> Error:
	reset()
	var file := FileAccess.open(in_path, FileAccess.READ)
	if file == null:
		return FileAccess.get_open_error()
	mode = Mode.PLAYBACK
	uses_fixed_tick = fixed_tick
	path = in_path
	while not file.eof_reached():
		var line := file.get_line().strip_edges()
		if line.is_empty():
			continue
		var parsed: Variant = JSON.parse_string(line)
		if not (parsed is Dictionary):
			continue
		var row := parsed as Dictionary
		var tick := int(row.get("tick", 0))
		var ship_name := String(row.get("name", ""))
		if not _frames.has(tick):
			_frames[tick] = {}
		(_frames[tick] as Dictionary)[ship_name] = row
	return OK


static func advance_physics() -> void:
	if mode == Mode.OFF:
		return
	physics_tick += 1


static func is_active() -> bool:
	return mode != Mode.OFF


static func record(ship_name: String, cmd: ShipCommand) -> void:
	if mode != Mode.RECORD or cmd == null:
		return
	var fire: Array = []
	var held: Array = []
	for i in 4:
		fire.append(1 if i < cmd.fire_slots.size() and cmd.fire_slots[i] else 0)
		held.append(1 if i < cmd.fire_held.size() and cmd.fire_held[i] else 0)
	var row := {
		"tick": physics_tick,
		"name": ship_name,
		"aim_x": cmd.aim_direction.x,
		"aim_y": cmd.aim_direction.y,
		"thrust": cmd.thrusting,
		"thrust_strength": cmd.thrust_strength,
		"brake_strength": cmd.brake_strength,
		"brake_only": cmd.brake_only,
		"fire": fire,
		"held": held,
	}
	_buffer.append(JSON.stringify(row))


static func command_for(ship_name: String) -> ShipCommand:
	var cmd := ShipCommand.new()
	var bucket: Dictionary = _frames.get(physics_tick, {})
	if not bucket.has(ship_name):
		return cmd
	var row: Dictionary = bucket[ship_name]
	cmd.aim_direction = Vector2(float(row.get("aim_x", 0.0)), float(row.get("aim_y", 0.0)))
	cmd.thrusting = bool(row.get("thrust", false))
	cmd.thrust_strength = float(row.get("thrust_strength", 1.0))
	cmd.brake_strength = float(row.get("brake_strength", 0.0))
	cmd.brake_only = bool(row.get("brake_only", false))
	var fire: Array = row.get("fire", [])
	var held: Array = row.get("held", [])
	for i in 4:
		if i < cmd.fire_slots.size():
			cmd.fire_slots[i] = i < fire.size() and int(fire[i]) != 0
		if i < cmd.fire_held.size():
			cmd.fire_held[i] = i < held.size() and int(held[i]) != 0
	return cmd


static func flush() -> void:
	if mode != Mode.RECORD or path.is_empty():
		return
	var abs_dir := path.get_base_dir()
	if not abs_dir.is_empty():
		DirAccess.make_dir_recursive_absolute(abs_dir)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("CombatReplay: cannot write %s" % path)
		return
	for line in _buffer:
		file.store_line(line)
	file.close()
	_buffer.clear()
