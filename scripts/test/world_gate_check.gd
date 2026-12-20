extends "res://scripts/test/enterprise_checks.gd"

func _run() -> void:
	var state := UniverseState.create_new()
	var kb := state.knowledge()
	var keys := ["qiming_hub", "red_iron_belt", "shattered_rim", "twin_tide", "amber_forge", "mirror_sea", "ever_summer", "ember_gate"]
	for id: String in keys:
		var well := state.get_well(id)
		var key := KnowledgeRef.key("gate","main_gate",id)
		check(KnowledgeRef.parse(key)==PackedStringArray(["gate",id,"main_gate"]), "星门规范键 "+id)
		check(well != null and well.gates.size()==1 and well.main_gate().position==well.jump_gate_position, "星门坐标与兼容接口一致 "+id)
		if not well or well.gates.is_empty(): continue
		var entry := kb.entry(key)
		check(entry.get("title","")==well.main_gate().display_name and kb.search(well.main_gate().display_name).has(key), "无专属文案亦可搜索 "+id)
		check(kb.entry("well/"+id).get("links",{}).values().has(key) and entry.get("links",{}).values().has("well/"+id), "井与门双向关系 "+id)
		for destination in well.connected_wells:
			check(state.get_well(destination).connected_wells.has(StringName(id)), "正式航道可返航 " + id)
			check(entry.get("links",{}).values().has("well/"+String(destination)), "相邻航道从井网推导 "+String(destination))
	var key := "gate/qiming_hub/main_gate"
	var gate := state.get_well(&"qiming_hub").main_gate()
	if not gate:
		done("world_gate")
		return
	var notes := KnowledgeNotes.new()
	notes.summary = "测试公开门档案"
	var chapter := KnowledgeSection.new()
	chapter.anchor = &"restricted"
	chapter.title = "保密段"
	chapter.body = "秘密辨识词乌木"
	chapter.requires = PackedStringArray(["company/spv"])
	notes.sections.append(chapter)
	gate.codex_notes = notes
	state.knowledge_changed.emit()
	check(kb.entry(key).get("summary","")==notes.summary and not kb.search(chapter.body).has(key),"公开详情、未披露时受限正文不入索引")
	state.equity.revealed = true
	check(kb.search(chapter.body).has(key),"已披露章节进入搜索")
	state.equity.revealed = false
	check(not kb.search(chapter.body).has(key),"撤销后清除搜索结果")
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(state)
	root.add_child(shell)
	await process_frame
	shell.select_app(&"codex")
	var page := shell.get_active_app_node() as CodexPage
	page._go("well/qiming_hub")
	var link := page.body.find_child("Entry_"+key.sha256_text().left(18)+"_*",true,false) as LinkButton
	check(link != null,"井详情列出真实门链接")
	if link:
		link.pressed.emit()
		check(page.subject==key,"真实平板打开门详情")
		page.get_node("%Star").pressed.emit()
		check(kb.favorites.has(key),"门可加入收藏")
		shell.go_back()
		check(page.subject=="well/qiming_hub","返回所属井")
	shell.queue_free()
	await process_frame
	done("world_gate")
