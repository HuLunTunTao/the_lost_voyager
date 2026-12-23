extends "res://scripts/test/enterprise_checks.gd"


func _run() -> void:
	var state := WellTestFixtures.multi()
	var w := state.current_well()
	var service := WellVisualService.new()
	root.add_child(service)
	service.bind(state)
	service.attach_consumer(root)
	service.clear_test_cache()
	var giant := service._slot(&"planet/ever_summer/moon", &"planet")
	var lava := service._slot(&"planet/ember_gate/planet", &"planet")
	check(not giant.is_empty() and giant.snap.layers.size() == 1 and giant.snap.layers[0].look.ring_enabled,
		"牧神图鉴单独渲染环带")
	check(not lava.is_empty() and lava.snap.layers[0].look.surface_style == 4 and lava.key != giant.key,
		"烬土继承熔岩模板，预览缓存相互独立")
	var id := w.well_id
	var original_key: String = service._slot(id,&"preview").key
	var icon_key: String = service._slot(id,&"icon").key
	service.request_preview(id)
	service.request_preview(id)
	check(service._queue.size()==1,"重复请求合并")
	var data := service.descriptor(id,&"preview")
	var qiming := load("res://resource/rpg/wells/qiming_hub.tres") as GravityWellDef
	var qiming_station := qiming.primary() as WellStationDef
	var station_scene := load("res://scene/entity/building/qiming_port.tscn") as PackedScene
	var station_node := station_scene.instantiate() as SpaceStation
	var hull := station_node.get_node("Hull") as Sprite2D
	var actual_size := hull.texture.get_size() * hull.scale * station_node.scale
	var snapshot := WellSnapshot.resolve(qiming, &"preview")
	var station_layer: Dictionary = snapshot.layers.filter(func(item: Dictionary) -> bool: return item.id == qiming_station.station_id)[0]
	check(is_equal_approx(WellPreviewRenderer._screen_span(station_layer), maxf(actual_size.x, actual_size.y) * WellPreviewRenderer.CAMERA_ZOOM), "启明港预览尺寸与实际站体一致")
	station_node.free()
	var default_station := WellStationDef.new()
	var default_scene := load("res://scene/entity/building/space_station.tscn") as PackedScene
	var default_node := default_scene.instantiate() as SpaceStation
	var default_hull := default_node.get_node("Hull") as Sprite2D
	var default_size := default_hull.texture.get_size() * default_hull.scale * default_node.scale
	var default_layer := {"kind": "station", "texture": default_station.artwork_path}
	check(is_equal_approx(WellPreviewRenderer._screen_span(default_layer), maxf(default_size.x, default_size.y) * WellPreviewRenderer.CAMERA_ZOOM), "普通站预览尺寸与实际站体一致")
	default_node.free()
	var ids := []
	for d in data.layers: ids.append(d.id)
	check(ids.has(w.visual.preview_focus_id) and ids.has(w.station_id),"预览包含焦点与主站等井内实体")
	var qiming_icon := WellSnapshot.resolve(qiming, &"icon")
	check(qiming_icon.focus == &"planet" and qiming_icon.layers.size() == 2 and qiming_icon.layers[0].kind == "planet" and qiming_icon.get("station_badge") == &"qiming_station",
		"启明港图标改画行星，站留作角标")
	var qiming_atlas := WellSnapshot.resolve(qiming, &"atlas")
	check(qiming_atlas.focus == qiming_icon.focus and qiming_atlas.layers.size() == 2 and qiming_atlas.get("station_badge") == &"qiming_station",
		"启明港转动帧与图标同一套主体")
	check(WellSnapshot.resolve(qiming, &"preview").focus == &"qiming_station", "启明港大预览仍以站为主体")
	var iron := load("res://resource/rpg/wells/red_iron_belt.tres") as GravityWellDef
	var iron_icon := WellSnapshot.resolve(iron, &"icon")
	check(iron_icon.focus == &"planet" and iron_icon.layers.size() == 1 and not iron_icon.has("station_badge"),
		"行星主体井的图标仍只画行星")
	var star_port := GravityWellDef.new()
	star_port.well_id = &"star_port"
	var star_only := WellStarDef.new()
	star_only.id = &"star"
	star_only.diameter = 220.0
	star_port.stars.append(star_only)
	var star_station := WellStationDef.new()
	star_station.station_id = &"star_port_station"
	star_port.stations.append(star_station)
	star_port.primary_station_id = star_station.station_id
	star_port.visual.icon_target_id = star_station.station_id
	var star_icon := WellSnapshot.resolve(star_port, &"icon")
	check(star_icon.focus == &"star" and star_icon.layers.size() == 2 and star_icon.get("station_badge") == &"star_port_station",
		"没有行星时图标改画恒星并保留站角标")
	var bare := GravityWellDef.new()
	bare.well_id = &"bare_port"
	var bare_station := WellStationDef.new()
	bare_station.station_id = &"bare_station"
	bare.stations.append(bare_station)
	bare.primary_station_id = bare_station.station_id
	bare.visual.icon_target_id = bare_station.station_id
	var bare_icon := WellSnapshot.resolve(bare, &"icon")
	check(bare_icon.focus == &"bare_station" and bare_icon.layers.size() == 1 and not bare_icon.has("station_badge"),
		"没有行星和恒星时图标仍画站")
	var renderer := WellVisualService.RENDERER.instantiate() as WellPreviewRenderer
	root.add_child(renderer)
	renderer.configure(data,Vector2i(1024,512))
	check(Array(renderer.ids)==ids,"实际预览组件和解析层 ID 一致")
	var sources := {}
	for planet: WellPlanetDef in w.planets:
		sources[planet.id] = planet
	var materials := {}
	for n: Node in renderer.get_node("Layers").get_children():
		if n is SpacePlanet:
			var definition: WellPlanetDef = sources.get(n.get_meta("body_id"))
			check(definition != null and n.ocean_color == definition.appearance.ocean_color and n.animation_speed == 0,"每颗行星按自身 ID 冻结实际外观")
			check(not materials.has(n._owned_material()),"各预览实例材质独立")
			materials[n._owned_material()] = true
	renderer.configure(qiming_icon, Vector2i(128,128))
	var icon_layers := renderer.get_node("Layers")
	var planet_body := icon_layers.get_child(0) as Node2D
	var station_badge := icon_layers.get_child(1) as Sprite2D
	check(planet_body.position.is_equal_approx(Vector2(64,64)), "站角标不挪动行星图标中心")
	check(station_badge != null and station_badge.texture != null, "启明港图标画出站角标")
	if station_badge and station_badge.texture:
		var drawn := station_badge.texture.get_size() * station_badge.scale.abs()
		check(is_equal_approx(maxf(drawn.x, drawn.y), 64.0), "站角标长边占图标一半")
		check(station_badge.position.x - drawn.x * 0.5 <= 0.5 and station_badge.position.y + drawn.y * 0.5 >= 127.5,
			"站角标贴在图标左下角")
	var subject := w.planets[0]
	var old_layout := WellPreviewRenderer._auto_layout(data,Vector2(1024,512))
	var original_position := subject.position
	var original_offset := subject.offset
	var original_ocean := subject.appearance.ocean_color
	subject.position += Vector2(24,36)
	subject.offset += Vector2(50,62)
	subject.appearance.ocean_color = Color.WEB_PURPLE
	state.touch_appearance(w.well_id)
	var moved := service.descriptor(id,&"preview")
	var mapped := WellPreviewRenderer._auto_layout(moved,Vector2(1024,512))
	check(service._slot(id,&"preview").key!=original_key and old_layout[subject.id].center!=mapped[subject.id].center,"移动和视差变化更新真实预览位置与键")
	var edited_layer: Dictionary = moved.layers.filter(func(item: Dictionary) -> bool: return item.id==subject.id)[0]
	check(edited_layer.position==subject.position and edited_layer.offset==subject.offset and edited_layer.look.ocean_color==subject.appearance.ocean_color,"预览保留位置、视差偏移与外观的各自来源")
	subject.position = original_position
	subject.offset = original_offset
	subject.appearance.ocean_color = original_ocean
	state.touch_appearance(w.well_id)
	w.planets.reverse()
	w.summary += " 变更"
	service.invalidate(id,UniverseState.Change.INFO)
	check(service._slot(id,&"preview").key==original_key,"改名/信息不重烘焙")
	service.invalidate(id,UniverseState.Change.PREVIEW)
	check(service._slot(id,&"preview").key==original_key,"调整数组顺序不变更主体")
	w.ambient_tint = Color.FUCHSIA
	state.well_changed.emit(id,UniverseState.Change.PREVIEW)
	check(service._slot(id,&"preview").key!=original_key and service._slot(id,&"icon").key==icon_key,"环境只影响预览")
	var previous: Dictionary = service._slot(id,&"icon")
	state.remove_station(w.primary_station_id)
	check(not service._current(previous) and service._slot(id,&"icon").key!=previous.key,"移除主站使旧图标回调无效")
	var clean := WellTestFixtures.multi()
	clean.universe_key = "fixture/cache-independent"
	var gen := service.generation
	service.bind(clean)
	check(service.generation!=gen and service._slot(id,&"icon").key!=icon_key,"不同世界不混用")
	service.clear_test_cache()
	var d := service._slot(id,&"preview")
	var image := Image.create_empty(1024,512,false,Image.FORMAT_RGBA8)
	image.fill(Color.REBECCA_PURPLE)
	var path: String = service._folder() + d.key + ".png"
	DirAccess.make_dir_recursive_absolute(service._folder())
	image.save_png(path)
	service._touch(d,path,FileAccess.get_sha256(path))
	service.request_preview(id)
	await process_frame
	await process_frame
	check(service.stats.disk==1 and service.stats.renders==0 and service.get_preview(id)!=null,"匹配文件/校验和后零重烘焙")
	service.bind(null)
	service.bind(clean)
	var f := FileAccess.open(path,FileAccess.WRITE)
	f.store_string("broken")
	f.close()
	service.request_preview(id)
	await process_frame
	await process_frame
	if DisplayServer.get_name()=="headless":
		check(service.stats.headless==1 and service.stats.renders==0 and FileAccess.get_sha256(path)=="broken".sha256_text(),"损坏缓存不接受，headless 不写黑图")
	service.limits[&"icon"] = 128*128*4
	for key: StringName in [&"qiming_hub",&"red_iron_belt",&"shattered_rim"]:
		service._install(service._slot(key,&"icon"),clean.get_well(key).planets[0].still,Vector2i(128,128))
	check(service.stats.evictions>=2,"低预算按最近使用淘汰")
	gen = service.generation
	var old := service._slot(id,&"preview")
	service.request_icon(id)
	service.bind(state)
	check(not service._current(old) and service._queue.is_empty() and service.generation>gen,"切换会话取消迟到任务")
	for i in 20:
		service.attach_consumer(renderer)
		service.detach_consumer(renderer)
	check(service._consumers.size()==1,"20次开关没有遗留订阅")
	service.detach_consumer(root)
	check(service._queue.is_empty() and not service.is_processing(),"隐藏后停止消费")
	renderer.queue_free()
	service.queue_free()
	await process_frame
	done("well_visual_cache")
