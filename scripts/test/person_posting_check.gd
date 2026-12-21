extends "res://scripts/test/parts_delivery_intent_check.gd"

const INLINE := "user://person_posting_chain.sav"
const OLD := "VOYAGER_PERSON_POSTING_LEGACY"
const IRON := &"iron_civil"
const QIMING := &"qiming_civil"
const STORY := &"quest_startup_cells"
const IRON_HEAD := "administration_iron_civil"

func _run() -> void:
	RpgSession.set_process(false)
	var stage := OS.get_environment("VOYAGER_PERSON_POSTING")
	match stage:
		"write": await _story_and_civic()
		"reopen": await _reopen_chain()
		"legacy": await _legacy_graph()
		"office": await _office_control()
		_: check(false,"明确人物任职复验阶段")
	_close()
	if current_scene: current_scene.queue_free()
	await process_frame
	done("person_posting/"+stage)

func _story_and_civic() -> void:
	RpgSession.start_new_session()
	await _frames()
	var s := RpgSession.state
	var station := current_scene as StationInterior
	check(station!=null and s.credits==UniverseState.INITIAL_CREDITS and s.cargo.is_empty(),"无资金或货舱改动的真实新游戏")
	if not station: return
	var population := s.people.size()
	await _find_incumbent(s)
	await _iron_dossier(s)
	var social := await _social("bailu")
	check(social and social._person_id!="bailu" and not s.people.bailu.known
		and not s.knowledge().can_open("person/bailu") and s.people.size()==population,"新局用目录 ID 也看不到尚未遇见的小蓝")
	_close()
	station.trigger_interactable(&"npc_lingyin")
	await _frames()
	var dialogue := station._active_modal as DialoguePanel
	check(dialogue and dialogue.speaker_person_id=="lingyin" and dialogue._name_label.text=="小红","现场小红对话绑定确切注册 ID")
	if not dialogue: return
	_close()
	station.trigger_interactable(&"npc_xingjian")
	await _frames()
	dialogue = station._active_modal as DialoguePanel
	check(dialogue and dialogue.speaker_person_id=="xingjian" and dialogue._name_label.text=="小明","另一个真实现场小明发出电池委托")
	if not dialogue: return
	(dialogue._choices_box.get_child(0) as Button).pressed.emit()
	await _frames()
	var story := s.quest_for(STORY)
	check(story.status==RpgQuestState.Status.ACTIVE and story.giver_person_id==&"xingjian"
		and s.knowledge().can_open("person/xingjian") and s.people.size()==population,"已接故事委托沿用小明档案 ID；未造新人")
	_close()
	var desk := await _peer_desk()
	check(desk!=null,"实际双潮政府面板呈现启明方")
	if not desk: return
	var authorize := desk.get_node("%Authorize") as Button
	check(authorize.visible and authorize.disabled and s.reputation.rating(QIMING,&"player")==0
		and not s.peer_claims.qualified(s,QIMING),"未履约时，真实民事代表申请禁用")
	_close()
	var shop := await _dock(FORGE)
	if not shop: return
	for i in 20:
		if s.buy_limits(FORGE,PART).max>=CivilianSupply.CONTRACT_QTY: break
		advance(s,1)
	if not _trade(shop,PART,CivilianSupply.CONTRACT_QTY,true): return
	var yard := await _dock(YARD)
	if not yard: return
	var sale := s.preview_sell(YARD,PART,CivilianSupply.CONTRACT_QTY,TENDER)
	check(sale.ok and sale.contract==CivilianSupply.CONTRACT_ID,"六件正常购入后真实双潮合同可履约")
	if not sale.ok: return
	var before := s.credits
	(yard._supply.get_node("%Contract") as Button).pressed.emit()
	yard._ticket._confirm_btn.pressed.emit()
	check(s.supply.procurement_seller==&"player" and s.cargo_qty(PART)==0 and s.credits==before+sale.receipt.net
		and s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)==0,"真实双潮六件公共义务验收，入账并结清托管")
	check(s.reputation.rating(QIMING,&"player")==12 and s.reputation.rating(CivicReputation.ISA,&"player")==12
		and s.reputation.rating(IRON,&"player")==0,"+12 来自真实具名验收，只归授予该分的政府与 ISA")
	_close()
	await _frames()
	desk = await _peer_desk()
	check(desk!=null,"交货后仍能返回同一民事政府入口")
	if not desk: return
	authorize = desk.get_node("%Authorize") as Button
	check(authorize.visible and not authorize.disabled and not s.peer_claims.qualified(s,QIMING),
		"具名履约具备申请条件，并没有自动取得代表权")
	var authority_before := s.governance.region(CivilianSupply.YARD_WELL).holder
	authorize.pressed.emit()
	check(s.peer_claims.qualified(s,QIMING) and not s.peer_claims.qualified(s,IRON)
		and not s.governance.can_manage(s,s.governance.region(CivilianSupply.YARD_WELL))
		and s.governance.region(CivilianSupply.YARD_WELL).holder==authority_before,
		"真实签发只限授权的民事范围，未取得他方资格、行政岗位或治权")
	_close()
	if not await _travel(&"qiming_hub") or not _dock_ground(&"qiming_station"): return
	await _frames()
	station = current_scene as StationInterior
	var company := await _charter()
	check(not company.is_empty(),"正常用已经有的个人钱包新注册")
	if company.is_empty(): return
	var panel := await _enterprise_hr(company)
	check(panel!=null,"真实企业人事面板已载入")
	if not panel: return
	var pick := panel.find_child("OpenManagerPicker",true,false) as Button
	check(pick!=null and not pick.disabled,"股东本人具有当前提名入口")
	if not pick: return
	pick.pressed.emit()
	var candidate := panel.find_child("Candidate_lingyin",true,false)
	var appoint := candidate.find_child("Appoint",true,false) as Button if candidate else null
	check(appoint and not appoint.disabled,"实际股东会可提名此前对过话的小红")
	if not appoint or appoint.disabled: return
	appoint.pressed.emit()
	(panel.get_node("Confirm/Actions/Yes") as Button).pressed.emit()
	var company_state := s.enterprise.company(s,String(company))
	check(company_state and company_state.manager=="lingyin" and s.people.lingyin.known
		and s.people.lingyin.employer==String(company) and s.people.size()==population,
		"一人股东会真实执行；仍是原小红，无重复身份")
	_close()
	await _frames()
	await _manager_dossier(s,company)
	check(_civic_receipts(s)==2 and RpgSession.save_game(INLINE).ok,"保留具名人事、声望原因、范围授权及真实付款")
	print("R28 NORMAL T=",s.clock.cycle," company=",company," personal_cash=",s.credits,
		" tender=",sale.receipt.gross,"/",sale.receipt.tax,"/",sale.receipt.net,
		" authority=",authority_before," journal_seq=",s.ledger.sequence)

func _reopen_chain() -> void:
	var digest := FileAccess.get_sha256(INLINE)
	check(RpgSession.continue_saved_game(INLINE).ok,"新 Godot 进程通过正式入口重开真实存档")
	await _frames()
	var s := RpgSession.state
	if not s: return
	await _iron_dossier(s)
	await _manager_dossier(s,&"isa_000001")
	check(s.quest_for(STORY).giver_person_id==&"xingjian" and s.people.xingjian.known and not s.people.bailu.known,
		"旧委托人和角色发现准确保持；仍不公开别的接触")
	var social := await _social("player")
	check(social!=null and social._person_id=="player","本人档案可继续打开")
	if social:
		var sheet := _printed(social._dossier)
		check(sheet.contains("公共补给按期交付") and sheet.contains("+12"),"人物档案仍可核对公开履约的真实原因与分数")
		check(sheet.contains("当前区域") and sheet.contains(s.current_well().display_name),"本人地点来自实际当前区域，不给远处人物猜地点")
	_close()
	var desk := await _peer_desk()
	check(desk and not (desk.get_node("%Authorize") as Button).visible
		and s.peer_claims.qualified(s,QIMING) and not s.peer_claims.qualified(s,IRON),
		"同一政府的有效授权续档；仍无他方授权")
	var sequence := s.ledger.sequence
	check(s.supply.tender_state(s,&"player")==CivilianSupply.TenderState.FULFILLED and _civic_receipts(s)==2
		and s.ledger.sequence==sequence and FileAccess.get_sha256(INLINE)==digest,"旧款和名誉不重领、不改旧存档")

func _legacy_graph() -> void:
	var save := OS.get_environment(OLD)
	var digest := FileAccess.get_sha256(save)
	check(RpgSession.continue_saved_game(save).ok,"旧发布的真实 v16 人物档重开依然可读")
	await _frames()
	var s := RpgSession.state
	if not s: return
	await _iron_dossier(s)
	check(s.people.xiaohu.known and s.people.xiaohu.willing and s.people.xiaohu.job=="船长"
		and s.people.xiaohu.health_of_relation==20 and s.people.xiaohu.vessel=="express1"
		and not s.people.bailu.known and FileAccess.get_sha256(save)==digest,"不回填或重写旧人物、合作关系、所在船和原文件")

func _office_control() -> void:
	RpgSession.start_new_session()
	await _frames()
	var s := RpgSession.state
	var g := s.governance
	var govt := g.governments[IRON] as GovernmentState
	var id := "office_applicant_2"
	check(not g.appoint_office(s,&"player",IRON,&"administration",id,&"public",&"treasury").ok
		and not s.people[id].known,"未授权的玩家命令不能任命或提前公开该角色")
	check(g.appoint_office(s,govt.leader,IRON,&"administration",id,&"public",&"treasury").ok
		and g.office_holder(s,IRON,&"administration")==s.people[id],"单独控制：用正式 NPC 权限任命已有民事行政负责人")
	var social := await _social(id)
	var seat := s.get_well(govt.capital).display_name
	var labels := _printed(social._dossier) if social else ""
	check(labels.contains(govt.profile.display_name) and labels.contains("任职辖区") and labels.contains(seat)
		and not labels.contains("当前所在"),"档案使用真实民事行政岗位及办公辖区，不猜当前位置")
	_close()
	check(g.dismiss_office(s,govt.leader,IRON,&"administration").ok,"同一行政槽用真实权限撤任")
	social = await _social(id)
	labels = _printed(social._dossier) if social else ""
	check(s.people[id].known and not labels.contains(govt.profile.display_name) and not labels.contains("任职辖区"),
		"撤任清除当前政府单位/驻地而非抹去历史人物发现")
	_close()

	# 当前玩法没有普通选举入口；单独模拟权威名册交接，保留原人物的旧职称作反例。
	govt.leader = StringName(id)
	check(s.people[IRON_HEAD].job=="政府首脑","更换权威名单对照有意保留原首脑的旧称谓")
	social = await _social(IRON_HEAD)
	labels = _printed(social._dossier) if social else ""
	check(labels.contains("无现任公职") and not labels.contains(govt.profile.display_name)
		and not labels.contains("任职辖区") and labels.contains("未记录"),
		"老首脑档案不再把旧任命说成当前公职或当前驻地")
	_close()
	var former_facts := await _codex_facts(IRON_HEAD)
	check(former_facts.contains("无现任公职") and not former_facts.contains("任职辖区"),
		"星典历史联系人页也不能沿用过期的公开职务")
	print("R28 CODEX former=",former_facts.replace("\n"," "))
	social = await _social(id)
	labels = _printed(social._dossier) if social else ""
	check(labels.contains("政府首脑") and labels.contains(govt.profile.display_name)
		and labels.contains(seat) and social._person_id==String(govt.leader),"只依据权威名册显示新现任，不依赖未同步的个人职位字段")
	_close()
	var current_facts := await _codex_facts(id)
	check(current_facts.contains("政府首脑") and current_facts.contains(govt.profile.display_name)
		and current_facts.contains(seat),"星典与实际任职名册同源，给新任同样的属地标示")
	print("R28 CODEX current=",current_facts.replace("\n"," "))

func _find_incumbent(s: UniverseState) -> void:
	var govt := s.governance.governments[IRON] as GovernmentState
	var social := await _social("")
	check(social!=null,"实际社交人物索引已打开")
	if not social: return
	(social.get_node("%People") as Button).pressed.emit()
	var query := social.get_node("%Query") as LineEdit
	query.text = govt.profile.display_name
	query.text_submitted.emit(query.text)
	await _frames()
	var card := social.find_child("Person_"+IRON_HEAD,true,false) as Control
	check(card and card.is_visible_in_tree() and _printed(card).contains(govt.profile.display_name)
		and _printed(card).contains("任职辖区") and not _printed(card).contains("启明港"),
		"公开人物索引可以用实际政府名找到同一个首脑、单位及任职辖区")
	if card:
		(card.find_child("Open",true,false) as Button).pressed.emit()
		check(social._person_id==IRON_HEAD,"搜索结果按注册 ID 打开同一个人")
	_close()
	await _open(TabletOpenRequest.new(&"contacts",&"link",IRON_HEAD))
	var shell := _tablet()
	var contacts := shell.get_active_app_node() if shell else null
	var contact := contacts.find_child("Contact_"+IRON_HEAD,true,false) as Control if contacts else null
	check(contact and contact.is_visible_in_tree() and _printed(contact).contains(govt.profile.display_name)
		and _printed(contact).contains("任职辖区"),"通讯录与人物搜索使用同一政府任职记录")
	var buttons := contact.find_children("*","Button",true,false) if contact else []
	var dossier_button := buttons[0] as Button if not buttons.is_empty() else null
	check(dossier_button!=null,"公开通讯录确有档案入口")
	if dossier_button:
		dossier_button.pressed.emit()
		check(contacts._dossier.visible and contacts._dossier.person_id==IRON_HEAD,"通讯录仍按同一公开人物 ID 打开档案")
	_close()
	var facts := await _codex_facts(IRON_HEAD)
	var seat := s.get_well(govt.capital).display_name
	check(facts.contains("政府首脑") and facts.contains(govt.profile.display_name)
		and facts.contains("任职辖区") and facts.contains(seat) and not facts.contains("启明港"),
		"以同一公开人物键打开实际星典档案，现职、单位、辖区与社交和通讯录一致")
	check(s.knowledge().entry("person/bailu").is_empty(),"另一名未发现人物不会因为新事实行进入星典")
	print("R28 CODEX starting=",facts.replace("\n"," "))

func _codex_facts(id: String) -> String:
	var key := KnowledgeRef.key("person",id)
	var request := TabletOpenRequest.new(&"codex",&"link",key)
	request.page = &"entry"
	await _open(request)
	var shell := _tablet()
	var codex := shell.get_active_app_node() as CodexPage if shell else null
	var facts := codex.get_node("%Facts") as Label if codex else null
	var labelled := facts.text if facts and codex.subject==key and facts.is_visible_in_tree() else ""
	_close()
	return labelled

func _iron_dossier(s: UniverseState) -> void:
	var govt := s.governance.governments[IRON] as GovernmentState
	var social := await _social(IRON_HEAD)
	var content := _printed(social._dossier) if social else ""
	var summary := (social._dossier.get_node("%Subtitle") as Label).text if social else ""
	var seat := s.get_well(govt.capital).display_name
	check(social and social._person_id==String(govt.leader) and s.knowledge().can_open("person/"+IRON_HEAD)
		and social._dossier.get_node("%Title").text=="闻铸","真实开局公开档案与当时在任政府首脑为同一注册人")
	check(summary.contains(govt.profile.display_name) and content.contains("任职辖区")
		and content.contains(seat) and not content.contains("启明港") and not content.contains("当前所在"),
		"现任官职、法定单位和办公区一致，绝不把闻铸定位于启明港")
	print("R28 DOSSIER profile=",summary," actual=",govt.profile.display_name,"/ ",seat,
		" body=",content.substr(0,240).replace("\n"," | "))
	_close()

func _manager_dossier(s: UniverseState,company: StringName) -> void:
	var social := await _social("lingyin")
	var labels := _printed(social._dossier) if social else ""
	var firm := s.enterprise.company(s,String(company))
	check(firm and social and social._person_id=="lingyin" and social._dossier.get_node("%Title").text=="小红"
		and s.knowledge().can_open("person/lingyin") and firm.manager=="lingyin"
		and labels.contains(s.equity.title(company)) and labels.contains("经理")
		and not labels.contains("任职辖区"),"真实企业任命与档案同 ID 同单位，不误套政府岗位")

func _social(id: String) -> SocialPanel:
	var q := TabletOpenRequest.new(&"social",&"link",id)
	await _open(q)
	var shell := _tablet()
	return shell.get_active_app_node() as SocialPanel if shell else null

func _peer_desk() -> GovernmentPeerDesk:
	await _open(GovernanceMoney.request(CivilianSupply.YARD_WELL))
	var shell := _tablet()
	var page := shell.get_active_app_node() if shell else null
	var desk := page.get_node_or_null("%PeerDesk") as GovernmentPeerDesk if page else null
	if not desk: return null
	var selected := desk.get_node("%Principal") as OptionButton
	for i in selected.item_count:
		if selected.get_item_metadata(i)==QIMING:
			selected.select(i)
			selected.item_selected.emit(i)
			return desk
	return null

func _enterprise_hr(company: StringName) -> EnterprisePanel:
	var q := TabletOpenRequest.new(&"enterprise",&"link",String(company))
	await _open(q)
	var shell := _tablet()
	var page := shell.get_active_app_node() as EnterprisePanel if shell else null
	if page:
		(page.get_node("Tabs").get_child(EnterprisePanel.Section.PEOPLE) as Button).pressed.emit()
	return page

func _open(q: TabletOpenRequest) -> void:
	_close()
	await _frames()
	if current_scene is StationInterior:
		(current_scene as StationInterior).open_tablet(q.app,q.subject,q)
	elif current_scene is GravityWellGround:
		(current_scene as GravityWellGround).open_tablet(q.app,false,{"request":q})
	await _frames()

func _printed(node: Control) -> String:
	var content := PackedStringArray()
	for child in node.find_children("*","Label",true,false):
		if child.is_visible_in_tree():
			content.append(child.text)
	return "\n".join(content)

func _civic_receipts(s: UniverseState) -> int:
	return s.reputation.events.filter(func(row: Dictionary) -> bool:
		return row.ref==CivilianSupply.CONTRACT_ID and row.subject==&"player").size()
