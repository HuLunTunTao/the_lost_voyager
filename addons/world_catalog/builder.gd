@tool
extends RefCounted

const DependencyIndex = preload("res://addons/world_catalog/dependency_index.gd")
const SOURCE := "res://scene/world/wells"
const OUTPUT := "res://resource/rpg/wells"
const INDEX := "res://resource/rpg/knowledge/world_catalog.json"
const BASE := "res://scene/ground/gravity_well_ground.tscn"
const ARTICLES := "res://resource/rpg/knowledge/catalog.tres"
var errors := PackedStringArray()
var _notes := {}
var _refs := []
var _keys := {}

func _error(where: String, message: String) -> void:
	errors.append(where + ": " + message)

func _discover(folder: String, suffix: String, result: PackedStringArray) -> void:
	var dir := DirAccess.open(folder)
	if not dir: return
	for file in dir.get_files():
		if file.ends_with(suffix): result.append(folder.path_join(file))
	for sub in dir.get_directories():
		if not sub.begins_with("."): _discover(folder.path_join(sub),suffix,result)

func _register(key: String, where: String, notes: KnowledgeNotes) -> void:
	if key.is_empty() or KnowledgeRef.parse(key).is_empty():
		_error(where,"缺少或无效的 entity_id")
		return
	if _keys.has(key): _error(where,"重键 %s（另一处 %s）" % [key,_keys[key]])
	_keys[key] = where
	if not notes: return
	_unique(notes,where + ".codex_notes")
	var anchors := {}
	var pattern := RegEx.create_from_string("\\[\\[([^|\\]]+)(?:\\|[^\\]]+)?\\]\\]")
	for ref in notes.references: _refs.append([ref,where+".codex_notes.references"])
	for sec in notes.sections:
		if not sec:
			_error(where,"空章节")
			continue
		_unique(sec,where+".codex_notes.sections/"+str(sec.anchor))
		if String(sec.anchor).is_empty() or anchors.has(sec.anchor): _error(where,"空或重复章节锚点 "+str(sec.anchor))
		anchors[sec.anchor] = true
		for match_ in pattern.search_all(sec.body): _refs.append([match_.get_string(1),where+".codex_notes.sections/"+str(sec.anchor)])

func _unique(resource: Resource, where: String) -> void:
	var key := str(resource.get_instance_id()) if resource.resource_path.is_empty() else resource.resource_path
	if _notes.has(key): _error(where,"共享可变文案（另一处 %s）" % _notes[key])
	_notes[key] = where

func _name_and_position(node: Node2D, where: String) -> void:
	if String(node.get("display_name")).strip_edges().is_empty(): _error(where,"正式名为空")
	var expected_scale := Vector2.ONE
	var expected_rotation := 0.0
	var expected_skew := 0.0
	if node is SpaceStation and not node.scene_file_path.is_empty():
		var template := ResourceLoader.load(node.scene_file_path,"PackedScene",ResourceLoader.CACHE_MODE_IGNORE_DEEP) as PackedScene
		var preview := template.instantiate() as SpaceStation if template else null
		if preview:
			expected_scale = preview.scale
			expected_rotation = preview.rotation
			expected_skew = preview.skew
			preview.free()
	if not node.position.is_finite() or not is_equal_approx(node.rotation,expected_rotation) or not is_equal_approx(node.skew,expected_skew) or not node.scale.is_equal_approx(expected_scale):
		_error(where,"非法坐标或不支持的实例旋转／缩放覆盖")

func _copy_exported(from: Object, to: Resource) -> void:
	for p in to.get_property_list():
		if (p.usage & PROPERTY_USAGE_STORAGE) and (p.usage & PROPERTY_USAGE_SCRIPT_VARIABLE):
			to.set(p.name,from.get(p.name))

func _copy_config(source: Resource, well: GravityWellDef) -> void:
	for p in source.get_property_list():
		if (p.usage & PROPERTY_USAGE_STORAGE) and (p.usage & PROPERTY_USAGE_SCRIPT_VARIABLE):
			well.set(p.name,source.get(p.name))

func _extract(path: String) -> GravityWellDef:
	var packed := ResourceLoader.load(path,"PackedScene",ResourceLoader.CACHE_MODE_IGNORE_DEEP) as PackedScene
	if not packed:
		_error(path,"无法加载场景")
		return null
	var chain := packed.get_state().get_base_scene_state()
	var inherits := false
	while chain:
		if chain.get_path() == BASE: inherits = true
		chain = chain.get_base_scene_state()
	var root := packed.instantiate()
	if not root is GravityWellGround or not inherits:
		_error(path,"根必须继承 "+BASE)
		if root: root.free()
		return null
	var config: Resource = root.get("initial_config")
	if not config or not config is WellInitialConfig:
		_error(path,"缺少井的 initial_config")
		root.free()
		return null
	var well := GravityWellDef.new()
	_copy_config(config,well)
	var id := String(well.well_id)
	if not RegEx.create_from_string("^[A-Za-z0-9_-]+$").search(id):
		_error(path,"井 ID 只能含 ASCII 字母、数字、下划线及连字符")
	if well.display_name.strip_edges().is_empty() or not well.map_position.is_finite(): _error(path,"井名为空或井坐标非法")
	_register(KnowledgeRef.key("well",id),path,well.codex_notes)
	var known_nodes := {}
	var bodies := root.get_node_or_null("CelestialLayer")
	if bodies:
		if not bodies.transform.is_equal_approx(Transform2D.IDENTITY): _error(path,"CelestialLayer 不能有非单位变换")
		for layer in bodies.get_children():
			if not layer is Parallax2D: continue
			for body in layer.get_children():
				var at := path + ":" + str(root.get_path_to(body))
				if not body is SpacePlanet and not body is SpaceStar: continue
				known_nodes[body] = true
				_name_and_position(body,at)
				var factor := 0.14 if body is SpacePlanet else 0.03
				if not layer.transform.is_equal_approx(Transform2D.IDENTITY) or not layer.scroll_offset.is_finite() or not layer.scroll_scale.is_equal_approx(Vector2.ONE*factor) or not layer.autoscroll.is_zero_approx() or not layer.repeat_size.is_zero_approx():
					_error(at,"不支持的视差层变换、倍率、自动滚动、平铺或非有限偏移")
				if not is_finite(body.body_diameter) or body.body_diameter <= 0: _error(at,"天体直径必须有限且大于零")
				if body is SpacePlanet:
					var planet := WellPlanetDef.new()
					planet.id = body.get("entity_id")
					planet.display_name = body.get("display_name")
					planet.codex_notes = body.get("codex_notes")
					planet.position = body.position
					planet.offset = layer.scroll_offset
					planet.diameter = body.body_diameter
					planet.still_path = body.get("still_path")
					_media(planet.still_path,at)
					_copy_exported(body,planet.appearance)
					_register(KnowledgeRef.key("planet",planet.id,id),at,planet.codex_notes)
					well.planets.append(planet)
				else:
					var star := WellStarDef.new()
					for key in ["dark_color","mid_color","bright_color","glow_color","corona_color","pixel_cells","noise_scale","color_bands","animation_speed"]: star.set(key,body.get(key))
					star.id = body.get("entity_id")
					star.display_name = body.get("display_name")
					star.codex_notes = body.get("codex_notes")
					star.position = body.position
					star.offset = layer.scroll_offset
					star.diameter = body.body_diameter
					_register(KnowledgeRef.key("star",star.id,id),at,star.codex_notes)
					well.stars.append(star)
	var objects := root.get_node_or_null("WorldObjects")
	if objects:
		if not objects.transform.is_equal_approx(Transform2D.IDENTITY): _error(path,"WorldObjects 不能有非单位变换")
		for node in objects.get_children():
			if not node is SpaceStation and not node is JumpGate: continue
			known_nodes[node] = true
			var at := path + ":" + str(root.get_path_to(node))
			_name_and_position(node,at)
			if node is SpaceStation:
				var station := WellStationDef.new()
				station.station_id = node.get("entity_id")
				station.display_name = node.get("display_name")
				station.codex_notes = node.get("codex_notes")
				station.position = node.position
				station.company_id = node.get("initial_company_id")
				station.dockable = node.get("dockable")
				station.walkable = node.get("walkable")
				station.greeting = node.get("greeting")
				if node.scene_file_path != "res://scene/entity/building/space_station.tscn":
					station.scene_path = node.scene_file_path
					if station.scene_path.is_empty() or not ResourceLoader.exists(station.scene_path,"PackedScene"):
						_error(at,"站点缺少可复用的模板路径")
				station.artwork_path = node.get("artwork_path")
				_media(station.artwork_path,at)
				_register(KnowledgeRef.key("station",station.station_id),at,station.codex_notes)
				well.stations.append(station)
			else:
				var gate := WellGateDef.new()
				gate.id = node.get("entity_id")
				gate.display_name = node.get("display_name")
				gate.codex_notes = node.get("codex_notes")
				gate.position = node.position
				_register(KnowledgeRef.key("gate",gate.id,id),at,gate.codex_notes)
				well.gates.append(gate)
	_hidden_entities(root,root,path,known_nodes)
	root.free()
	well.stars.sort_custom(func(a,b): return String(a.id) < String(b.id))
	well.planets.sort_custom(func(a,b): return String(a.id) < String(b.id))
	well.stations.sort_custom(func(a,b): return String(a.station_id) < String(b.station_id))
	if well.gates.size() != 1: _error(path,"正式井必须恰好一座星门，目前 %d 座" % well.gates.size())
	if not well.primary_station_id.is_empty() and not well.primary(): _error(path,"primary_station_id 不属于本井")
	_media(well.visual.custom_icon_path,path+".visual.custom_icon_path")
	_media(well.visual.custom_portrait_path,path+".visual.custom_portrait_path")
	var targets := {}
	for obj in well.planets + well.stars + well.stations:
		var object_id: StringName = obj.station_id if obj is WellStationDef else obj.id
		if targets.has(object_id): _error(path,"图标/预览目标歧义 "+str(object_id))
		targets[object_id] = true
	for target in [well.visual.icon_target_id,well.visual.preview_focus_id] + well.visual.composition.keys():
		if not str(target).is_empty() and not targets.has(StringName(target)): _error(path,"悬空图标或构图目标 "+str(target))
	return well

func _hidden_entities(node: Node, root: Node, path: String, known: Dictionary) -> void:
	for child in node.get_children():
		if known.has(child): continue
		if child is SpacePlanet or child is SpaceStar or child is SpaceStation or child is JumpGate:
			if child.owner == root or not str(child.get("entity_id")).is_empty():
				_error(path+":"+str(root.get_path_to(child)),"正式实体层级不合法")
			continue
		if child.scene_file_path.is_empty(): _hidden_entities(child,root,path,known)

func _media(path: String, where: String) -> void:
	if not path.is_empty() and (not path.begins_with("res://") or not ResourceLoader.exists(path,"Texture2D")):
		_error(where,"无效图片路径 "+path)

const LEGACY_UIDS := {"qiming_hub":"uid://b4mnxv8qodenw","red_iron_belt":"uid://b5jhhdn0ll35","shattered_rim":"uid://cdhc5r2s5xxih"}

func _validate_references(paths: Dictionary) -> void:
	var article_catalog := ResourceLoader.load(ARTICLES) as KnowledgeArticles
	var cross := {}
	if article_catalog:
		for article in article_catalog.articles: cross[article.key] = true
	for id in RpgCatalog.build_commodities(): cross[KnowledgeRef.key("commodity",id)] = true
	for id in RpgCatalog.build_ship_catalog(): cross[KnowledgeRef.key("ship",id)] = true
	for row in RpgCatalog.build_weapon_shop(): cross[KnowledgeRef.key("weapon",row.id)] = true
	for id in ["player","xiaohu","xingjian","lingyin","bailu","ajiu"]:
		cross[KnowledgeRef.key("person",id)] = true
	var equity := EquityGraph.new()
	for id in equity.companies: cross[KnowledgeRef.key("company",id)] = true
	for path in (ResourceLoader.list_directory("res://resource/rpg/factions") if DirAccess.dir_exists_absolute("res://resource/rpg/factions") else PackedStringArray()):
		if path.ends_with(".tres"):
			var faction := load("res://resource/rpg/factions/"+path) as WellFactionDef
			if faction: cross[KnowledgeRef.key("faction",faction.id)] = true
	for ref in _refs:
		if not _keys.has(ref[0]) and not cross.has(ref[0]): _error(ref[1],"悬空或非规范引用 "+ref[0])
	for id in paths:
		var record: Dictionary = paths[id]
		var edges := {}
		for target in record.well.connected_wells:
			if target == id or not paths.has(String(target)) or edges.has(target): _error(record.scene_path,"重复或非法航道目标 "+str(target))
			edges[target] = true

func _stabilize(obj: Resource, sequence: Array, visited: Dictionary) -> void:
	if not obj or obj is Script or obj is Texture2D or obj is PackedScene or not obj.resource_path.is_empty() and not obj.resource_path.contains("::"): return
	if visited.has(obj): return
	visited[obj] = true
	if obj.resource_path.contains("::"): obj.resource_path = ""
	sequence[0] += 1
	obj.resource_scene_unique_id = "world_%03d" % sequence[0]
	for row in obj.get_property_list():
		if not (row.usage & PROPERTY_USAGE_STORAGE) or not (row.usage & PROPERTY_USAGE_SCRIPT_VARIABLE): continue
		var value: Variant = obj.get(row.name)
		if value is Resource: _stabilize(value,sequence,visited)
		elif value is Array:
			for child in value:
				if child is Resource: _stabilize(child,sequence,visited)

# ResourceSaver emits generated ext-resource tokens that depend on the
# process/temp path. Normalize its output only; no authored scene is parsed.
func _stable_external_ids(content: String) -> String:
	var ext_ids := {}
	var lines := content.split("\n")
	var declaration := RegEx.create_from_string(" id=\"([^\"]+)\"")
	var uid := RegEx.create_from_string(" uid=\"[^\"]+\"")
	var reference := RegEx.create_from_string("ExtResource\\(\"([^\"]+)\"\\)")
	for i in lines.size():
		if not lines[i].begins_with("[ext_resource "): continue
		var match_ := declaration.search(lines[i])
		if not match_: continue
		var old := match_.get_string(1)
		var stable := "dep_%02d" % (ext_ids.size()+1)
		ext_ids[old] = stable
		lines[i] = lines[i].substr(0,match_.get_start(1)) + stable + lines[i].substr(match_.get_end(1))
		lines[i] = uid.sub(lines[i],"")
	# Match actual references, not arbitrary text inside strings. Godot
	# serializes quotes in authored strings with a preceding escape.
	for i in lines.size():
		if lines[i].begins_with("[ext_resource "): continue
		var hits := reference.search_all(lines[i])
		hits.reverse()
		for match_ in hits:
			var stable: String = ext_ids.get(match_.get_string(1),"")
			if not stable.is_empty(): lines[i] = lines[i].substr(0,match_.get_start(1)) + stable + lines[i].substr(match_.get_end(1))
	return "\n".join(lines)

func _save_temp(well: GravityWellDef, temp: String) -> String:
	_stabilize(well,[0],{})
	if ResourceSaver.save(well,temp) != OK:
		_error(temp,"无法序列化定义")
		return ""
	var out := _stable_external_ids(FileAccess.get_file_as_string(temp))
	DirAccess.remove_absolute(temp)
	var id := String(well.well_id)
	var uid: String = LEGACY_UIDS.get(id,"")
	if uid.is_empty(): uid = ResourceUID.id_to_text(("world:"+id.sha256_text().left(15)).get_slice(":",1).hex_to_int())
	if not out.get_slice("\n",0).contains("uid="):
		var end := out.find("]")
		out = out.insert(end," uid=\""+uid+"\"")
	return out

func _commit(outputs: Dictionary, obsolete: PackedStringArray) -> bool:
	var temporary := {}
	var previous := {}
	for target in outputs:
		if FileAccess.file_exists(target) and FileAccess.get_file_as_string(target)==outputs[target]: continue
		var temp: String = target+".world-stage"
		var err := DirAccess.make_dir_recursive_absolute(target.get_base_dir())
		var file := FileAccess.open(temp,FileAccess.WRITE) if err == OK else null
		if not file:
			_error(target,"无法准备生成文件")
			for ready in temporary.values(): DirAccess.remove_absolute(ready)
			return false
		file.store_string(outputs[target])
		file.close()
		temporary[target] = temp
		previous[target] = FileAccess.get_file_as_string(target) if FileAccess.file_exists(target) else null
	var installed := []
	for target in temporary:
		if DirAccess.rename_absolute(temporary[target],target) != OK:
			_error(target,"无法替换生成文件，正在回滚")
			for dest in installed:
				if previous[dest] == null: DirAccess.remove_absolute(dest)
				else:
					var backup := FileAccess.open(dest,FileAccess.WRITE)
					if backup: backup.store_string(previous[dest])
			for ready in temporary.values(): DirAccess.remove_absolute(ready)
			return false
		installed.append(target)
	for path in obsolete:
		if DirAccess.remove_absolute(path) != OK:
			_error(path,"无法清除旧清单中的产物")
			return false
	return true

func run(check_only: bool, source_dir := SOURCE, output_dir := OUTPUT, index_path := INDEX) -> bool:
	# 仅在显式请求时打印剖析数据，不污染目录清单或普通门禁输出。
	var profile := OS.get_environment("VOYAGER_CATALOG_PROFILE") == "1"
	var start := Time.get_ticks_usec()
	var times := {}
	var success := _run(check_only, source_dir, output_dir, index_path, times)
	if profile:
		times["total_us"] = Time.get_ticks_usec() - start
		print("world_catalog_profile ", JSON.stringify(times))
	return success

func _run(check_only: bool, source_dir: String, output_dir: String, index_path: String, times: Dictionary) -> bool:
	var start := Time.get_ticks_usec()
	output_dir = output_dir.trim_suffix("/")
	errors.clear()
	_notes.clear()
	_refs.clear()
	_keys.clear()
	var sources := PackedStringArray()
	_discover(source_dir,".tscn",sources)
	sources.sort()
	if sources.is_empty(): _error(source_dir,"没有正式井场景")
	var rows := {}
	var lowered := {}
	for path in sources:
		var well := _extract(path)
		if not well: continue
		var id := String(well.well_id)
		if lowered.has(id.to_lower()): _error(path,"井 ID 与 %s 重复或大小写冲突" % lowered[id.to_lower()])
		lowered[id.to_lower()] = path
		rows[id] = {"well":well,"scene_path":path,"well_id":id,"definition_path":output_dir.path_join(id+".tres")}
	_validate_references(rows)
	times["discover_extract_validate_us"] = Time.get_ticks_usec() - start
	if not errors.is_empty(): return false
	var ids := rows.keys()
	ids.sort()
	var keys := _keys.keys()
	keys.sort()
	var catalog: Array[Dictionary] = []
	var outputs := {}
	var required_paths := {index_path:true}
	var index := DependencyIndex.new(OUTPUT, INDEX)
	var scan_us := 0
	var serialize_us := 0
	for id in ids:
		var row: Dictionary = rows[id]
		start = Time.get_ticks_usec()
		var dependencies := {}
		index.collect(row.scene_path,dependencies)
		required_paths[row.scene_path] = true
		required_paths[row.definition_path] = true
		var paths := PackedStringArray([row.well.visual.custom_icon_path,row.well.visual.custom_portrait_path])
		for planet in row.well.planets: paths.append(planet.still_path)
		for station in row.well.stations:
			paths.append(station.artwork_path)
			paths.append(station.scene_path)
		for path in paths:
			if path.is_empty(): continue
			required_paths[path] = true
			index.collect(path,dependencies)
		for path in ["res://scripts/rpg/well_initial_config.gd","res://scripts/rpg/gravity_well_def.gd","res://scripts/rpg/well_gate_def.gd","res://scripts/rpg/planet_appearance.gd","res://addons/world_catalog/builder.gd","res://addons/world_catalog/dependency_index.gd"]:
			index.collect(path,dependencies)
		scan_us += Time.get_ticks_usec() - start
		start = Time.get_ticks_usec()
		var temp := "user://world_catalog_%d_%s.tres" % [get_instance_id(),id]
		outputs[row.definition_path] = _save_temp(row.well,temp)
		row.erase("well")
		row["dependency_digest"] = JSON.stringify(dependencies,"",true).sha256_text()
		catalog.append(row)
		serialize_us += Time.get_ticks_usec() - start
	times["dependency_us"] = scan_us
	times["serialize_us"] = serialize_us
	times["unique_files_read"] = index.files_read()
	times["shared_reads_avoided"] = index.cache_hits
	start = Time.get_ticks_usec()
	if not errors.is_empty(): return false
	var exported := required_paths.keys()
	exported.sort()
	outputs[index_path] = JSON.stringify({"schema":2,"keys":keys,"wells":catalog,"required_paths":exported},"\t",true)+"\n"
	var obsolete := PackedStringArray()
	var decoder := JSON.new()
	var prior: Variant = null
	if FileAccess.file_exists(index_path) and decoder.parse(FileAccess.get_file_as_string(index_path)) == OK:
		prior = decoder.data
	if prior is Dictionary:
		for old in prior.get("wells",[]):
			var path: String = old.get("definition_path","") if old is Dictionary else ""
			if path.get_base_dir() == output_dir and path.ends_with(".tres") and not outputs.has(path) and FileAccess.file_exists(path): obsolete.append(path)
	if check_only:
		for target in outputs:
			if not FileAccess.file_exists(target) or FileAccess.get_file_as_string(target) != outputs[target]: _error(target,"产物缺失或过期")
		for target in obsolete: _error(target,"清单含已移除的井")
		times["check_or_publish_us"] = Time.get_ticks_usec() - start
		return errors.is_empty()
	var published := _commit(outputs,obsolete)
	times["check_or_publish_us"] = Time.get_ticks_usec() - start
	return published
