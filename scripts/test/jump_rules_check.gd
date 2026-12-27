extends "res://scripts/test/enterprise_checks.gd"

var entries: Array[StringName] = []


func _run() -> void:
	var previous := RpgSession.state
	var scale_before := Engine.time_scale
	var s := WellTestFixtures.chain()
	var r := StarmapReach.measure(s.wells,&"A")
	for hops: int in [1,2,6,7,100,StarmapReach.UNLIMITED]:
		for i in 8:
			var target := StringName(String.chr(65+i))
			var code := JumpRules.evaluate(s.wells,r,target,hops,true)
			check(code == (JumpRules.Status.CURRENT_WELL if i==0 else JumpRules.Status.AVAILABLE if hops<0 or hops>=i else JumpRules.Status.OUT_OF_RANGE),"%d 跳到 %s" % [hops,target])
		check(JumpRules.evaluate(s.wells,r,&"X",hops,false)==JumpRules.Status.NO_ROUTE,"断网优先于星门")
	check(StarmapReach.measure(s.wells,&"Z").distance_to(&"H")==-1,"单向航道不可逆行")
	check(JumpRules.evaluate(s.wells,r,&"missing",-1,false)==JumpRules.Status.INVALID_TARGET,"未知目的地优先")
	s.active_loadout().jump_range_hops = 0
	check(s.active_jump_range()==1,"非法航程仅回退一跳")
	s.active_loadout().jump_range_hops = 6
	s.active_ship_hp = 521
	s.cargo[&"fusion_cell"] = 2
	RpgSession.state = s
	node_added.connect(func(node: Node) -> void:
		if node is GravityWellGround: entries.append(s.current_well_id))
	SceneManager.change_scene("gravity_well_ground")
	await scene_changed
	var g := current_scene as GravityWellGround
	var player := g.get_player_ship() as Ship
	player.global_position = g._jump_gate.global_position
	g.open_starmap(true)
	var shell := g._active_modal as TabletShell
	var m := shell.get_active_app_node() as StarmapPanel
	m._select_well(&"G")
	check(m.jump_range == 6 and m.can_depart_to(&"G") and not m.can_depart_to(&"H"),"真实平板收到引擎航程")
	player.global_position = g._jump_gate.global_position + Vector2(650,0)
	g._on_starmap_jump_requested(&"G")
	check(s.current_well_id == &"A","提交前已离门")
	player.global_position = g._jump_gate.global_position
	s.active_loadout().jump_range_hops = 1
	m._jump_btn.disabled = false
	m._jump_btn.pressed.emit()
	check(s.current_well_id == &"A","改短航程后伪造按钮不能跳")
	s.active_loadout().jump_range_hops = 6
	s.wells.D.connected_wells.erase(&"E")
	g._on_starmap_jump_requested(&"G")
	check(s.current_well_id == &"A","真实入口复核航道")
	s.wells.D.connected_wells.append(&"E")
	player.is_dead = true
	g._on_starmap_jump_requested(&"G")
	check(s.current_well_id == &"A","失能玩家被拒绝")
	check(not AudioManager.transit.playing and not AudioManager.jump_pending, "拒绝跃迁不播放穿越声")
	player.is_dead = false
	m._jump_btn.pressed.emit()
	g._on_starmap_jump_requested(&"G")
	await scene_changed
	var arrived := current_scene as GravityWellGround
	check(AudioManager.transit.playing or AudioManager.world.times.has("gate_arrivalself"), "穿越声跨场景播放")
	check(entries == [&"A",&"G"],"只加载目的地且不重复提交：%s" % str(entries))
	check(arrived._player.position.distance_to(arrived._jump_gate.position)<350,"抵达目的地星门")
	check(s.cargo_qty(&"fusion_cell") == 2 and arrived._player.hp == 521,"航行保留货物和耐久")
	check(is_equal_approx(Engine.time_scale,scale_before) and not paused and PlayerInputService.current_mode()==PlayerInputService.InputMode.SPACE_FLIGHT,"恢复输入与时间")
	await create_timer(1.7, true, false, true).timeout
	check(AudioManager.world.times.has("gate_arrivalself"), "抵达声在新世界播放")
	RpgSession.state = previous
	done("jump_rules")
