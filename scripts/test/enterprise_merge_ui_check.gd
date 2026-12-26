extends "res://scripts/test/enterprise_checks.gd"


func _contains_label(node: Node, value: String) -> bool:
	for item in node.find_children("*","Label",true,false):
		if item.is_visible_in_tree() and item.text.contains(value):
			return true
	return false


func _press(node: Node, label: String) -> Button:
	for item in node.find_children("*","Button",true,false):
		if item is Button and item.is_visible_in_tree() and item.text == label and not item.disabled:
			item.pressed.emit()
			return item
	return null


func _run() -> void:
	var s := UniverseState.create_new()
	s.credits = 20000
	var registered := s.enterprise.register(s,"player","启明联合航运",4000,s.enterprise.quote(s))
	check(registered.ok,"登记合并界面企业")
	var id := StringName(registered.id)
	s.equity.owners[id] = {&"player":7000.0,&"xingjian":3000.0}
	# 未委托经营的预定义公司：玩家持七成，可代表其股东会。
	s.equity.owners["mirror_info"] = {&"player":7000.0,&"fund":3000.0}
	s.equity.invalidate()
	# 被吸收方在合并前派发过一次股息，用于验证合并后旧股息通知仍展示原凭条。
	check(s.ledger.external("mirror_info",1000,"夹具经营金"),"被吸收方经营金")
	var mirror := s.equity.companies["mirror_info"] as CompanyState
	mirror.realized = 500
	check(s.enterprise._pay_dividend(s,mirror,300).ok and mirror.paid == 300,"被吸收方合并前派发股息")
	var dividend_ref := "dividend/mirror_info/%d" % s.clock.cycle
	check(s.ledger.cash("mirror_info") == 700, "合并前股息已从被吸收方账户付出")
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s,{"station_id":s.docked_station_id})
	root.add_child(shell)
	await process_frame
	shell._navigate(TabletOpenRequest.new(&"enterprise",&"link",String(id)))
	await process_frame
	var panel := shell.get_active_app_node() as EnterprisePanel
	check(panel != null and panel.selected == String(id),"打开合并发起企业")
	if panel == null:
		shell.queue_free()
		await process_frame
		done("enterprise_merge_ui")
		return
	panel._tab(EnterprisePanel.Section.MEETINGS)
	await process_frame
	var open := panel.find_child("OpenMergerPicker",true,false) as Button
	check(open != null and not open.disabled,"股东会提供发起合并入口")
	if open == null:
		shell.queue_free()
		await process_frame
		done("enterprise_merge_ui")
		return
	open.pressed.emit()
	await process_frame
	check(panel.find_child("MergerPicker",true,false) != null and panel._picker_kind == &"merger","合并选择器是真实节点")
	var row := panel.find_child("Absorb_mirror_info",true,false)
	check(row != null,"候选列表包含预定义公司")
	if row == null:
		shell.queue_free()
		await process_frame
		done("enterprise_merge_ui")
		return
	var preview := row.find_child("PreviewMerger",true,false) as Button
	check(preview != null and not preview.disabled,"合法候选可以预览")
	if preview == null:
		shell.queue_free()
		await process_frame
		done("enterprise_merge_ui")
		return
	preview.pressed.emit()
	check(panel.pending and _contains_label(panel.get_node("Confirm"),"折股比例")
		and _contains_label(panel.get_node("Confirm"),"承继与承接"),"提交前预览折股比例与承继清单")
	panel.get_node("Confirm/Actions/No").pressed.emit()
	await process_frame
	check(not panel.pending and panel.find_child("MergerPicker",true,false) != null and s.corporate_governance.proposals.is_empty(),
		"取消预览不提交议案且返回选择器")
	row = panel.find_child("Absorb_mirror_info",true,false)
	(row.find_child("PreviewMerger",true,false) as Button).pressed.emit()
	panel.get_node("Confirm/Actions/Yes").pressed.emit()
	await process_frame
	var absorb: CompanyProposal = s.corporate_governance.active_for(s,id)[0] if not s.corporate_governance.active_for(s,id).is_empty() else null
	var into: CompanyProposal = s.corporate_governance.active_for(s,&"mirror_info")[0] if not s.corporate_governance.active_for(s,&"mirror_info").is_empty() else null
	check(absorb != null and into != null and absorb.kind == CompanyProposal.Kind.MERGE_ABSORB and into.kind == CompanyProposal.Kind.MERGE_INTO,
		"确认后双方各生成一条合并议案")
	if absorb == null or into == null:
		shell.queue_free()
		await process_frame
		done("enterprise_merge_ui")
		return
	check(panel.find_child("Proposal_%04d" % absorb.id,true,false) != null and _contains_label(panel,"吸收合并"),
		"吸收方股东会显示合并议案")
	check((panel.find_child("OpenMergerPicker",true,false) as Button).disabled,"合并槽位待决时不能重复发起")
	check(panel.find_child("OpenManagerPicker",true,false) != null and not (panel.find_child("OpenManagerPicker",true,false) as Button).disabled,
		"合并槽位不阻挡经理任免议案")
	panel._list_all()
	await process_frame
	check(panel._managed_ids.has("mirror_info") and panel.find_child("Company_mirror_info",true,false) != null,
		"企业列表列出有表决权的未委托经营公司")
	panel._choose("mirror_info",EnterprisePanel.Section.OVERVIEW)
	await process_frame
	check(panel.section == EnterprisePanel.Section.MEETINGS and _contains_label(panel,"未委托经营"),"未委托经营公司只开放股东会")
	var tabs := panel.get_node("Tabs")
	check(tabs.get_child(EnterprisePanel.Section.MEETINGS).visible and not tabs.get_child(EnterprisePanel.Section.OVERVIEW).visible,
		"未委托经营公司隐藏其他经营页签")
	check(panel.find_child("OpenManagerPicker",true,false) == null,"未委托经营公司不能发起经理任免")
	check(panel.find_child("Proposal_%04d" % into.id,true,false) != null and _contains_label(panel,"并入 "),
		"被吸收方股东会显示并入议案")
	var yes := panel.find_child("VoteYes_player",true,false) as Button
	check(yes != null,"被吸收方股东可投票")
	if yes:
		yes.pressed.emit()
	await process_frame
	check(into.status == CompanyProposal.Status.PASSED,"被吸收方 70% 赞成提前通过")
	panel._choose(String(id),EnterprisePanel.Section.MEETINGS)
	await process_frame
	yes = panel.find_child("VoteYes_player",true,false) as Button
	if yes:
		yes.pressed.emit()
	await process_frame
	check(absorb.status == CompanyProposal.Status.PASSED,"吸收方 70% 赞成提前通过")
	s.corporate_governance.advance(s)
	await process_frame
	await process_frame
	check(s.equity.merged(&"mirror_info") and s.equity.survivor(&"mirror_info") == id,"周期推进后合并生效")
	check(_contains_label(panel,"合并生效") or _contains_label(panel,"已吸收"),"历史决议显示合并生效")
	panel._list_all()
	await process_frame
	check(not panel._managed_ids.has("mirror_info") and panel.find_child("Company_mirror_info",true,false) == null,
		"合并生效后被吸收方退出企业列表")
	var receipt := TabletOpenRequest.new(&"enterprise",&"message","mirror_info")
	receipt.page = &"dividend"
	receipt.filter_id = StringName(dividend_ref)
	panel.open_request(receipt)
	for i in 4:
		await process_frame
	var stamp := panel.find_child("DividendStamp",true,false) as Label
	check(panel.selected == String(id) and panel.section == EnterprisePanel.Section.MONEY and stamp != null
		and stamp.text.contains("镜海信息技术公司"),"旧股息通知打开存续公司，仍展示被吸收方原凭条")
	panel.open_request(TabletOpenRequest.new(&"enterprise",&"link","mirror_info"))
	await process_frame
	check(panel.selected == String(id),"旧通知指向被吸收方时落到存续公司")
	shell.queue_free()
	await process_frame
	done("enterprise_merge_ui")
