class_name WellVisualService
extends Node

## 同一时间只有一项离屏工作。请求只入队，磁盘 I/O 在消费时执行。
signal ready_texture(generation: int, id: StringName, kind: StringName, version: int)
const RENDERER := preload("res://scene/ui/component/starmap/well_preview_renderer.tscn")
const DIR := "user://well_visuals_v1/"
const DISK_LIMIT := 256 * 1024 * 1024
const SIZE := {&"icon": Vector2i(128,128), &"preview": Vector2i(1024,512), &"atlas": Vector2i(128,128), &"star": Vector2i(512,512), &"planet": Vector2i(512,512)}
const ASSET_DIGEST := preload("res://resource/rpg/well_visuals/asset_digests.gd")
const PUBLISHED := preload("res://resource/rpg/well_visuals/manifest.tres")
var limits := {&"icon": 32 << 20, &"preview": 32 << 20, &"atlas": 16 << 20, &"star": 16 << 20, &"planet": 16 << 20}
var stats := {"renders":0, "memory":0, "disk":0, "published":0, "evictions":0, "peak_queue":0, "headless":0}
var generation := 0
var state: UniverseState
var _slots := {}
var _memory := {}
var _queue := {}
var _sequence := 0
var _clock := 0
var _busy := false
var _renderer: WellPreviewRenderer
var _consumers := {}
var _asset_hashes := {}
var _pipeline := ""
var _pins := {}
var _watches: Array = []
var cache_root := DIR


func pin_preview(consumer: Node, id: StringName, panel_size: Vector2 = Vector2.ZERO) -> void:
	_pins[consumer.get_instance_id()] = {"id": id, "panel": panel_size}


func panel_render_dims(panel: Vector2, kind: StringName) -> Vector2i:
	if panel.x < 16.0 or panel.y < 16.0 or not SIZE.has(kind):
		return SIZE[kind]
	var long_edge := 1024 if kind == &"preview" else 512
	var aspect := panel.x / panel.y
	if aspect >= 1.0:
		return Vector2i(long_edge, maxi(64, int(round(float(long_edge) / aspect))))
	return Vector2i(maxi(64, int(round(float(long_edge) * aspect))), long_edge)


func _consumer_render_dims(consumer: Node, kind: StringName) -> Vector2i:
	if consumer:
		var pin: Variant = _pins.get(consumer.get_instance_id())
		if pin is Dictionary:
			return panel_render_dims(pin.get("panel", Vector2.ZERO), kind)
	return SIZE[kind]


func _pinned_preview_ids() -> Array:
	var ids: Array = []
	for pin: Variant in _pins.values():
		if pin is Dictionary:
			ids.append(pin.get("id"))
	return ids


func clear_test_cache() -> bool:
	if not state or not state.universe_key.begins_with("fixture/"): return false
	var folder := _folder()
	for file in (DirAccess.get_files_at(folder) if DirAccess.dir_exists_absolute(folder) else PackedStringArray()):
		var name := file.trim_suffix(".json").trim_suffix(".png")
		if name.length() == 64 and name.is_valid_hex_number():
			DirAccess.remove_absolute(folder + file)
	var source := state
	bind(null)
	bind(source)
	return true


func _folder() -> String:
	return cache_root + state.universe_key.sha256_text() + "/"


func _pipeline_digest() -> String:
	if _pipeline.is_empty():
		var sources := PackedStringArray()
		for path: String in ASSET_DIGEST.HASHES:
			sources.append(path + ":" + _asset(path))
		_pipeline = "\n".join(sources).sha256_text()
	return _pipeline



func bind(source: UniverseState) -> void:
	if state == source: return
	if state and state.well_changed.is_connected(invalidate): state.well_changed.disconnect(invalidate)
	_clear_watches()
	generation += 1
	_queue.clear()
	_slots.clear()
	_memory.clear()
	_asset_hashes.clear()
	_pipeline = ""
	_pins.clear()
	if is_instance_valid(_renderer): _renderer.clear()
	state = source
	if state:
		state.well_changed.connect(invalidate)
		_watch_templates()


func _clear_watches() -> void:
	for row in _watches:
		if row[0].changed.is_connected(row[1]): row[0].changed.disconnect(row[1])
	_watches.clear()


func _watch_templates() -> void:
	for w: GravityWellDef in state.wells.values():
		var sources: Array = [w.visual,w.nebula]
		sources.append_array(w.stars)
		sources.append_array(w.stations)
		for planet in w.planets:
			sources.append(planet)
			sources.append(planet.appearance)
		for source: Resource in sources:
			if not source: continue
			var flags := UniverseState.Change.PREVIEW if source == w.nebula else UniverseState.Change.ICON | UniverseState.Change.PREVIEW
			var cb := state.touch_appearance.bind(w.well_id,flags)
			if not source.changed.is_connected(cb):
				source.changed.connect(cb)
				_watches.append([source, cb])


func attach_consumer(consumer: Node) -> void:
	_consumers[consumer.get_instance_id()] = weakref(consumer)
	set_process(true)


func detach_consumer(consumer: Node) -> void:
	_consumers.erase(consumer.get_instance_id())
	_pins.erase(consumer.get_instance_id())
	if _consumers.is_empty():
		_queue.clear()
		# Switching from map to Codex in one frame may reattach to the
		# same in-flight render. Don't clear it before the readback resolves.
		if not _busy and is_instance_valid(_renderer): _renderer.clear()
		set_process(false)


func invalidate(id: StringName, flags: int) -> void:
	if flags & UniverseState.Change.OBJECTS:
		_clear_watches()
		_watch_templates()
	if flags & (UniverseState.Change.ICON | UniverseState.Change.PREVIEW | UniverseState.Change.OBJECTS):
		var w := state.get_well(id)
		if w:
			for p in w.stations:
				if p.artwork: _asset_hashes.erase(p.artwork.resource_path)
	# 单天体以知识库键索引，按所属井清理。
	if flags & (UniverseState.Change.ICON | UniverseState.Change.PREVIEW | UniverseState.Change.OBJECTS):
		for slot_id: String in _slots.keys():
			var slot: Dictionary = _slots[slot_id]
			if slot.kind in [&"star", &"planet"] and slot.snap.id == id:
				_queue.erase(slot.key)
				_slots.erase(slot_id)
	for kind: StringName in [&"icon",&"preview",&"atlas",&"star",&"planet"]:
		if kind in [&"star", &"planet"]:
			if not (flags & (UniverseState.Change.ICON | UniverseState.Change.PREVIEW | UniverseState.Change.OBJECTS)):
				continue
		elif not (flags & (UniverseState.Change.PREVIEW if kind == &"preview" else UniverseState.Change.ICON)) and not (flags & UniverseState.Change.OBJECTS):
			continue
		for slot_id: String in _slots.keys():
			var old: Dictionary = _slots[slot_id]
			if old.get("id") == id and old.get("kind") == kind:
				_queue.erase(old.key)
				_slots.erase(slot_id)
		_sequence += 1


func _slot_id(id: StringName, kind: StringName, dims: Vector2i) -> String:
	return str(id) + "/" + str(kind) + "@" + str(dims.x) + "x" + str(dims.y)


func _asset(path: String) -> String:
	if path.is_empty(): return ""
	if not _asset_hashes.has(path):
		_asset_hashes[path] = FileAccess.get_sha256(path) if FileAccess.file_exists(path) else ASSET_DIGEST.HASHES.get(path, "")
	return _asset_hashes[path]


func _slot(id: StringName, kind: StringName, dims: Vector2i = Vector2i.ZERO) -> Dictionary:
	if not SIZE.has(kind):
		return {}
	if dims == Vector2i.ZERO:
		dims = SIZE[kind]
	var slot_id := _slot_id(id, kind, dims)
	if _slots.has(slot_id): return _slots[slot_id]
	if not state: return {}
	var w: GravityWellDef
	var snap: Dictionary
	if kind in [&"star", &"planet"]:
		var parts := KnowledgeRef.parse(id)
		if parts.size() != 3 or parts[0] != String(kind): return {}
		w = state.get_well(parts[1])
		if not w: return {}
		snap = WellSnapshot.single_star(w, parts[2]) if kind == &"star" else WellSnapshot.single_planet(w, parts[2])
		if snap.is_empty(): return {}
	else:
		w = state.get_well(id)
		if not w: return {}
		snap = WellSnapshot.resolve(w,kind)
	var assets := [_pipeline_digest()]
	for d: Dictionary in snap.layers:
		if d.has("texture"): assets.append(_asset(d.texture))
	var canonical_parts: Array = [state.universe_key, id, kind, dims, Engine.get_version_info().string, RenderingServer.get_current_rendering_method(), snap, assets]
	if kind == &"preview":
		canonical_parts.append(WellPreviewRenderer.STATION_BOOST) # 倍数改了就要重烘焙；焦点仍按放大后的宽度占 1/4。
		canonical_parts.append(WellPreviewRenderer.PLANET_PARALLAX)
		canonical_parts.append(WellPreviewRenderer.STAR_PARALLAX)
		canonical_parts.append(WellPreviewRenderer.CAMERA_ZOOM)
		canonical_parts.append(WellPreviewRenderer.VIEW_SIZE)
	var canonical := WellSnapshot.canonical(canonical_parts)
	_sequence += 1
	var data := {"id":id, "kind":kind, "dims":dims, "key":canonical.sha256_text(), "snap":snap, "version":_sequence, "generation":generation, "override":null if kind in [&"star", &"planet"] else (w.visual.custom_portrait if kind == &"preview" else w.visual.custom_icon), "failed":false}
	_slots[slot_id] = data
	return data


func texture(id: StringName, kind: StringName, allow_placeholder := true) -> Texture2D:
	var data := _slot(id, kind)
	if data.is_empty(): return null
	if data.override: return data.override if kind != &"atlas" else null
	if _memory.has(data.key):
		_clock += 1
		_memory[data.key].tick = _clock
		stats.memory += 1
		return _memory[data.key].tex
	return WellSnapshot.placeholder(state.get_well(id),data.snap,kind) if allow_placeholder and kind in [&"icon",&"preview"] else null


## Detail images accept authored well portraits or baked Shader output only.
## The historical icon and preview fallback API is still available to other callers.
func detail_texture(id: StringName, kind: StringName) -> Texture2D:
	return texture(id, kind, false)


func detail_texture_for(consumer: Node, id: StringName, kind: StringName) -> Texture2D:
	return texture_for(consumer, id, kind, false)


func texture_for(consumer: Node, id: StringName, kind: StringName, allow_placeholder := true) -> Texture2D:
	var dims := _consumer_render_dims(consumer, kind)
	var data := _slot(id, kind, dims)
	if data.is_empty(): return null
	if data.override: return data.override if kind != &"atlas" else null
	if _memory.has(data.key):
		_clock += 1
		_memory[data.key].tick = _clock
		stats.memory += 1
		return _memory[data.key].tex
	return WellSnapshot.placeholder(state.get_well(id), data.snap, kind) if allow_placeholder and kind in [&"icon", &"preview"] else null


func get_icon(id: StringName) -> Texture2D: return texture(id,&"icon")
func get_preview(id: StringName) -> Texture2D: return texture(id,&"preview")
func request_icon(id: StringName, priority := 2) -> void: request(id,&"icon",priority)
func request_preview(id: StringName, priority := 0) -> void: request(id,&"preview",priority)


func request_for(consumer: Node, id: StringName, kind: StringName, priority := 2) -> void:
	var dims := _consumer_render_dims(consumer, kind)
	_request_slot(_slot(id, kind, dims), priority)


func request(id: StringName, kind: StringName, priority := 2) -> void:
	_request_slot(_slot(id, kind), priority)


func _request_slot(data: Dictionary, priority: int) -> void:
	if data.is_empty() or data.override or data.failed or _memory.has(data.key): return
	if _queue.has(data.key):
		_queue[data.key].priority = mini(_queue[data.key].priority, priority)
		return
	if data.get("running",false): return
	data.priority = priority
	_queue[data.key] = data
	stats.peak_queue = maxi(stats.peak_queue, _queue.size())


func _process(_delta: float) -> void:
	if _busy or _queue.is_empty() or _consumers.is_empty(): return
	var choice := {}
	for data: Dictionary in _queue.values():
		if choice.is_empty() or data.priority < choice.priority: choice = data
	_queue.erase(choice.key)
	_busy = true
	choice.running = true
	await _consume(choice)
	if _consumers.is_empty() and is_instance_valid(_renderer): _renderer.clear()
	choice.running = false
	_busy = false


func _current(d: Dictionary) -> bool:
	return is_inside_tree() and not is_queued_for_deletion() and d.generation == generation and not _consumers.is_empty() and _slots.get(_slot_id(d.id, d.kind, d.get("dims", SIZE[d.kind])), {}).get("version", -1) == d.version


func _consume(d: Dictionary) -> void:
	var dims: Vector2i = d.get("dims", SIZE[d.kind])
	var output := Vector2i(dims.x * (16 if d.kind == &"atlas" else 1), dims.y)
	var published := PUBLISHED.images.get(d.key) as Texture2D
	if published and published.get_size() == Vector2(output):
		stats.published += 1
		_install(d,published,output)
		return
	var path: String = _folder() + d.key + ".png"
	var file := FileAccess.open(path + ".json", FileAccess.READ) if FileAccess.file_exists(path + ".json") else null
	var meta: Variant = JSON.parse_string(file.get_as_text()) if file else null
	file = null
	if meta is Dictionary and meta.get("key") == d.key and meta.get("format") == 1 and meta.get("kind") == String(d.kind) and meta.get("width") == output.x and meta.get("height") == output.y and FileAccess.file_exists(path) and FileAccess.get_sha256(path) == meta.get("sha"):
		var image := Image.load_from_file(path)
		if _valid(image,output,d.kind):
			stats.disk += 1
			_touch(d,path,meta.sha)
			_install(d,ImageTexture.create_from_image(image),output)
			return
	if DisplayServer.get_name() == "headless":
		stats.headless += 1
		d.failed = true
		return
	if not _renderer:
		_renderer = RENDERER.instantiate()
		add_child(_renderer)
	var output_image: Image
	for i in (16 if d.kind == &"atlas" else 1):
		if not _current(d): return
		_renderer.configure(d.snap,dims,false,i)
		await RenderingServer.frame_post_draw
		if not _current(d): return
		_renderer.render_target_update_mode = SubViewport.UPDATE_ONCE
		await RenderingServer.frame_post_draw
		if not _current(d): return
		var frame := _renderer.get_texture().get_image()
		if not _valid(frame,dims,d.kind):
			d.failed = true
			_renderer.clear()
			return
		frame.convert(Image.FORMAT_RGBA8)
		if d.kind != &"atlas":
			output_image = frame
		else:
			if not output_image: output_image = Image.create_empty(output.x,output.y,false,Image.FORMAT_RGBA8)
			output_image.blit_rect(frame,Rect2i(Vector2i.ZERO,dims),Vector2i(i*dims.x,0))
	_renderer.clear()
	stats.renders += 1
	if DirAccess.make_dir_recursive_absolute(_folder()) == OK:
		var tmp := path + ".%d.tmp" % get_instance_id()
		if output_image.save_png(tmp) == OK and DirAccess.rename_absolute(tmp,path) == OK:
			_touch(d,path,FileAccess.get_sha256(path))
			_trim_disk()
	_install(d,ImageTexture.create_from_image(output_image),output)


func _valid(img: Image, dims: Vector2i, kind: StringName) -> bool:
	if not img or img.is_empty() or img.get_size() != dims or not img.get_used_rect().has_area(): return false
	if kind == &"preview":
		var tiny := img.duplicate() as Image
		tiny.resize(8,8,Image.INTERPOLATE_LANCZOS)
		for y in 8:
			for x in 8:
				if tiny.get_pixel(x,y).v > 0.015: return true
		return false
	return img.get_pixel(0,0).a < 0.4


func _install(d: Dictionary, tex: Texture2D, dims: Vector2i) -> void:
	if not _current(d): return
	_clock += 1
	_memory[d.key] = {"kind":d.kind,"id":d.id,"tex":tex,"bytes":dims.x*dims.y*4,"tick":_clock}
	var sum := 0
	var keys := []
	for key in _memory:
		if _memory[key].kind == d.kind:
			sum += int(_memory[key].bytes)
			keys.append(key)
	keys.sort_custom(func(a,b): return _memory[a].tick < _memory[b].tick)
	for key in keys:
		if sum <= limits[d.kind]: break
		if d.kind == &"preview" and _pinned_preview_ids().has(_memory[key].id) and keys.size() > 1: continue
		sum -= int(_memory[key].bytes)
		_memory.erase(key)
		stats.evictions += 1
	ready_texture.emit(generation,d.id,d.kind,d.version)


func _touch(d: Dictionary,path: String,digest: String) -> void:
	var tmp := path + ".json.%d.tmp" % get_instance_id()
	var file := FileAccess.open(tmp,FileAccess.WRITE)
	if not file: return
	var dims: Vector2i = d.get("dims", SIZE[d.kind])
	file.store_string(JSON.stringify({"format":1,"key":d.key,"kind":d.kind,"width":dims.x * (16 if d.kind == &"atlas" else 1),"height":dims.y,"sha":digest,"used":int(Time.get_unix_time_from_system())}))
	file.close()
	DirAccess.rename_absolute(tmp,path + ".json")


func _trim_disk() -> void:
	var entries := []
	var bytes := 0
	for ns in DirAccess.get_directories_at(cache_root):
		if ns.length() != 64 or not ns.is_valid_hex_number(): continue
		var folder := cache_root.path_join(ns) + "/"
		for file in DirAccess.get_files_at(folder):
			if not file.ends_with(".png") or file.length() != 68 or not file.trim_suffix(".png").is_valid_hex_number(): continue
			var path := folder + file
			var f := FileAccess.open(path,FileAccess.READ)
			if not f: continue
			var length := f.get_length()
			var sidecar := FileAccess.open(path+".json",FileAccess.READ) if FileAccess.file_exists(path+".json") else null
			if sidecar: length += sidecar.get_length()
			bytes += length
			entries.append([FileAccess.get_modified_time(path),path,length] if not sidecar else [FileAccess.get_modified_time(path+".json"),path,length])
	entries.sort_custom(func(a,b): return a[0]<b[0])
	for entry in entries:
		if bytes <= DISK_LIMIT: break
		DirAccess.remove_absolute(entry[1])
		DirAccess.remove_absolute(entry[1]+".json")
		bytes -= int(entry[2])


func descriptor(id: StringName, kind: StringName) -> Dictionary:
	var data := _slot(id,kind)
	return data.snap.duplicate(true) if not data.is_empty() else {}


func _exit_tree() -> void:
	bind(null)
	_consumers.clear()
