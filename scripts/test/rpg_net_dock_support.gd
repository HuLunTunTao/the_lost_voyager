extends "res://scripts/test/counted_check_tree.gd"

func _env(key: String, fallback: String) -> String:
	var value := OS.get_environment(key)
	return value if not value.is_empty() else fallback

func _clean(value: Variant) -> Variant:
	match typeof(value):
		TYPE_STRING_NAME:
			return String(value)
		TYPE_VECTOR2:
			var vec: Vector2 = value
			return [vec.x, vec.y]
		TYPE_DICTIONARY:
			var out := {}
			for k in (value as Dictionary):
				out[String(k)] = _clean((value as Dictionary)[k])
			return out
		TYPE_ARRAY:
			var arr: Array = []
			for item in (value as Array):
				arr.append(_clean(item))
			return arr
	return value

func _wait(cond: Callable, timeout_ms: int) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if bool(cond.call()):
			return true
		await process_frame
	return bool(cond.call())

func _own_row(v: Variant, guest: Node) -> Dictionary:
	var sid: StringName = guest.own_ship_id()
	if sid.is_empty() and v != null:
		sid = v.own_ship_id()
	if sid.is_empty():
		return {}
	return v.ship(sid)

func _station_row(v: Variant, station_id: StringName) -> Dictionary:
	var rows: Variant = v.snapshot.get("stations", [])
	if rows is Array:
		for st in (rows as Array):
			if st is Dictionary and StringName(st.get("id", &"")) == station_id:
				return st
	return {}

func _fly_and_dock(guest: Node, room: Node, station_id: StringName, target_dist: float = 150.0, timeout_ms: int = 10000) -> Dictionary:
	var v: Variant = room.view
	var st_row := _station_row(v, station_id)
	if st_row.is_empty():
		return {"ok": false, "reason": "no_station_row"}
	var st_pos := Vector2(float(st_row.get("x", 0.0)), float(st_row.get("y", 0.0)))
	var start_ms := Time.get_ticks_msec()
	var deadline := start_ms + timeout_ms
	var phase := "approach"
	var last_send := -1000
	var next_dock_ms := 0
	var sent := 0
	var last_dist := -1.0
	var last_speed := -1.0
	var last_code := ""
	var cmd := ShipCommand.new()
	while Time.get_ticks_msec() < deadline:
		if v.is_docked() and String(v.docked_station) == String(station_id):
			return {"ok": true, "sent": sent, "ms": Time.get_ticks_msec() - start_ms, "distance": last_dist, "speed": last_speed, "last_code": last_code}
		var row := _own_row(v, guest)
		if not row.is_empty():
			var pos := Vector2(float(row.get("x", 0.0)), float(row.get("y", 0.0)))
			var vel := Vector2(float(row.get("vx", 0.0)), float(row.get("vy", 0.0)))
			var to_station := st_pos - pos
			var dist := to_station.length()
			var speed := vel.length()
			last_dist = dist
			last_speed = speed
			if phase == "approach" and dist <= target_dist:
				phase = "brake"
			if phase == "brake" and speed <= 12.0:
				phase = "ready"
			if phase == "approach":
				cmd.aim_direction = to_station.normalized() if dist > 0.001 else Vector2.RIGHT
				cmd.thrusting = true
				cmd.thrust_strength = 1.0
				cmd.brake_strength = 0.0
				cmd.brake_only = false
			elif phase == "brake":
				cmd.thrusting = false
				cmd.thrust_strength = 0.0
				cmd.brake_strength = 1.0
				cmd.brake_only = false
			else:
				cmd.thrusting = false
				cmd.thrust_strength = 0.0
				cmd.brake_strength = 0.0
				cmd.brake_only = false
			var now := Time.get_ticks_msec()
			if phase == "ready":
				if now >= next_dock_ms:
					guest.send_command_now(cmd)
					sent += 1
					var dock_req: Dictionary = guest.request_dock(station_id)
					var seq := int(dock_req.get("seq", 0))
					next_dock_ms = now + 600
					var wait_until := Time.get_ticks_msec() + 700
					var receipt: Dictionary = {}
					while Time.get_ticks_msec() < wait_until:
						if seq > 0:
							receipt = v.last_receipt_for(seq)
						if not receipt.is_empty():
							break
						await process_frame
					if bool(receipt.get("ok", false)):
						return {"ok": true, "sent": sent, "ms": Time.get_ticks_msec() - start_ms, "distance": dist, "speed": speed,
							"receipt": receipt, "last_code": String(receipt.get("code", ""))}
					last_code = String(receipt.get("code", "timeout"))
					if last_code == "too_far":
						phase = "approach"
					elif last_code == "too_fast":
						phase = "brake"
			elif now - last_send >= 40:
				guest.send_command_now(cmd)
				sent += 1
				last_send = now
		await process_frame
	return {"ok": false, "sent": sent, "ms": Time.get_ticks_msec() - start_ms, "distance": last_dist, "speed": last_speed, "last_code": last_code}

func _wait_panel_receipt(panel: Variant, seq: int, timeout_ms: int = 6000) -> Dictionary:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if int(panel.last_receipt.get("seq", 0)) == seq and not panel.last_receipt.is_empty():
			return panel.last_receipt
		await process_frame
	return {}

func _wait_view_receipt(room: Node, seq: int, timeout_ms: int = 6000) -> Dictionary:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		var r: Dictionary = room.view.last_receipt_for(seq)
		if not r.is_empty():
			return r
		await process_frame
	return {}
