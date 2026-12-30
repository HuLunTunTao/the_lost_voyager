class_name RegionalDashboard
extends VBoxContainer

signal navigate(request: TabletOpenRequest)
signal knowledge_requested(key: String, filter: String)

const ROW := preload("res://scene/ui/component/tablet/app/governance/ledger_row.tscn")
const WellList := preload("res://scripts/ui/component/tablet/app/well_picker_list.gd")
const REGION_PAGE_SIZE := 8
var well_id: StringName = &"qiming_hub"
var pane: StringName
var state: UniverseState
var visuals: WellVisualService
var _region: RegionalState
var _region_browser_open := false
var _region_page := 0
var _region_matches: Array[GravityWellDef] = []
var _focused_term := 0
var _focused_case := ""
var _show_stale := false
var _offer: Dictionary = {}
var _candidate_company: StringName
var _company_query := ""
var _ledger_page := 0
var _treasury_cache := ""
var _director: StringName
var _strategy := 1
var _policy_active := false
var _policy_saved: Dictionary = {}
## 由其它页面经平板请求进入政策面板时为 true：返回键交还平板历史，回到来源页（如信誉案件）。
var _policy_request_nav := false

func setup(s: UniverseState, images: WellVisualService) -> void:
	state = s
	visuals = images

func _ready() -> void:
	%Holder.pressed.connect(_holder)
	%ShowCharter.pressed.connect(_show.bind(&"charter"))
	%ShowLedger.pressed.connect(_show.bind(&"ledger"))
	%ShowDelegates.pressed.connect(_show.bind(&"delegates"))
	%ShowGovernment.pressed.connect(_show.bind(&"government"))
	%ShowInfluence.pressed.connect(_show.bind(&"influence"))
	%ShowOverview.pressed.connect(_show.bind(&""))
	(%Policy as RegionalPolicyEditor).apply_requested.connect(_save_policy)
	(%Policy as RegionalPolicyEditor).open_panel_requested.connect(_open_policy_panel_for_region)
	%PolicyPanel.close_requested.connect(_on_policy_close_requested)
	(%Chart as FiscalChart).sample_changed.connect(_sample)
	%Charter.get_node("Offer").pressed.connect(_quote)
	%Charter.get_node("Register").pressed.connect(_register)
	%Charter.get_node("Company").item_selected.connect(_pick_company)
	%Charter.get_node("Find").text_changed.connect(_filter_companies)
	%Delegation.get_node("Officer").item_selected.connect(_pick_director)
	%Delegation.get_node("Strategy").item_selected.connect(func(i: int): _strategy = i)
	%Delegation.get_node("Assign").pressed.connect(_assign)
	%Confirm.pressed.connect(_confirm)
	%Cancel.pressed.connect(_show.bind(&""))
	%Prev.pressed.connect(_ledger_step.bind(-1))
	%Next.pressed.connect(_ledger_step.bind(1))
	for entry in ["全部收支","仅收入","仅支出"]:
		%LedgerFilter.add_item(entry)
	%LedgerFilter.item_selected.connect(func(_i: int): _ledger_page = 0; _ledger())
	for entry in ["商业优先  ·  1%","均衡  ·  3%","收益优先  ·  5%"]:
		%Delegation.get_node("Strategy").add_item(entry)
	%RegionPicker.pressed.connect(_open_region_browser)
	%RegionSearch.text_changed.connect(_region_search_changed)
	%RegionPrev.pressed.connect(_turn_region_page.bind(-1))
	%RegionNext.pressed.connect(_turn_region_page.bind(1))
	state.market_changed.connect(refresh)
	visibility_changed.connect(refresh)
	resized.connect(_layout)
	_layout()
	refresh()

func _layout() -> void:
	%Metrics.columns = 2 if size.x < 1100.0 else 4
	(%Columns as BoxContainer).vertical = size.x < 1150.0
	var show_portrait := size.x >= 1000.0
	var was_visible: bool = %Portrait.visible
	%Portrait.visible = show_portrait
	# 首次挂载时容器尚未完成布局，Portrait 可能先被隐藏；重新显示时需重新申请预览。
	if show_portrait and not was_visible and state:
		(%Portrait as FieldDiagram).configure(state,KnowledgeRef.key("well",well_id),visuals)

func open_request(req: TabletOpenRequest) -> void:
	if req.page in [&"policy", &"policy_history"]:
		_open_policy_request(req)
		return
	if _policy_active:
		# 其它通知或深链到达时先收起政策面板，再按普通区域请求刷新。
		_policy_active = false
		_policy_request_nav = false
		_policy_saved = {}
		_apply_policy_visibility(false)
	if _region_browser_open:
		_close_region_browser()
	var next := req.well_id if not req.well_id.is_empty() else StringName(req.subject)
	if state.get_well(next):
		well_id = next
		_focused_term = req.term_id
		_focused_case = req.vessel if _is_case_ref(req.vessel) else ""
		_show_stale = _is_historical_entry()
		%Feedback.text = ""
		if not req.company_id.is_empty(): _candidate_company = req.company_id
		pane = &"" if _show_stale or req.page in [&"facility_relief",&"forge_refit"] else req.page
		_offer.clear()
		_treasury_cache = ""
	refresh()
	if req.page==&"facility_relief" and well_id==FacilityRelief.WELL:
		_reveal_relief.call_deferred()
	elif req.page==&"forge_refit" and well_id==PublicForgeRefit.WELL:
		_reveal_forge_refit.call_deferred()
	elif not pane.is_empty():
		_focus_sheet.call_deferred()
		_reveal_sheet.call_deferred()

func _is_case_ref(ref: String) -> bool:
	return ref.begins_with("civilian-dispute/") or ref.begins_with("peer/") \
		or ref.begins_with("aid-accord/")

func _is_historical_entry() -> bool:
	if not _focused_case.is_empty():
		return true
	if _focused_term <= 0:
		return false
	var region := state.governance.region(well_id)
	return not region or region.term > _focused_term

func _archive_text() -> String:
	if _focused_case.begins_with("civilian-dispute/"):
		for item: JurisdictionCase in state.disputes.cases:
			if item.case_ref() != _focused_case: continue
			return "历史案卷 %s\n%s → %s · %s · 任期 %d\n补偿 %d Cr · 港务保障 %d 期\n%s" % [
				item.case_ref(),state.governance.polity_name(state,item.applicant),
				state.governance.polity_name(state,item.incumbent),item.title(),item.term,
				item.compensation,item.service_periods,item.reason]
	elif _focused_case.begins_with("peer/"):
		for item: PeerClaim in state.peer_claims.cases:
			if item.case_ref() != _focused_case: continue
			return "历史案卷 %s\n%s · %s ↔ %s · 任期 %d\n%s · %s" % [
				item.case_ref(),item.label(),state.governance.polity_name(state,item.claimant),
				state.governance.polity_name(state,item.counterpart),item.term,
				item.status_label(),item.note]
	return "案号 %s 不在本档保留范围；仅显示当前公开概况，不推断当前待决案。" % _focused_case


func refresh() -> void:
	if not is_inside_tree() or not is_visible_in_tree():
		return
	if _policy_active:
		return
	var well := state.get_well(well_id)
	if not well:
		well_id = state.current_well_id
		well = state.current_well()
	if not well:
		return
	_region = state.governance.region(well_id)
	# Resolve the mode before giving any current-only panel a live context.
	_show_stale = _is_historical_entry()
	%CurrentActions.visible = not _show_stale
	%CurrentActions.process_mode = Node.PROCESS_MODE_DISABLED if _show_stale else Node.PROCESS_MODE_INHERIT
	%CaseArchive.visible = not _focused_case.is_empty()
	if %CaseArchive.visible:
		%ArchiveText.text = _archive_text()
	if _show_stale:
		pane = &""
		_offer.clear()
	_set_picker()
	%Title.text = well.display_name
	%Title.tooltip_text = well.display_name
	(%Portrait as FieldDiagram).configure(state,KnowledgeRef.key("well",well_id),visuals)
	if not _show_stale:
		(%DisputeDesk as DisputeDesk).bind(state,well_id)
		(%PeerDesk as GovernmentPeerDesk).bind(state,well_id)
		(%CivicAccord as CivicAccordDesk).bind(state,well_id)
		(%PublicSecurity as PublicSecurityDesk).bind(state,well_id)
		(%FacilityRelief as FacilityReliefDesk).bind(state,well_id)
		var public_project := %PublicProject as SupplyStrip
		public_project.bind(state,CivilianSupply.YARD if well_id == CivilianSupply.YARD_WELL else &"",true)
	var faction := state.get_controlling_faction(well_id)
	%Holder.text = faction.display_name if faction else "暂无治理主体"
	%Holder.tooltip_text = %Holder.text
	%Holder.disabled = not faction
	%Badge.texture = faction.badge if faction and faction.badge else GovernanceService.NEUTRAL
	%RiskValue.text = GovernanceMoney.risk(state.get_well_danger(well_id))
	%RateValue.text = GovernanceMoney.percent(state.governance.basis_points(well_id))
	var enterprise := _region != null and _region.kind == RegionalState.Authority.ENTERPRISE
	var limited := _region != null and _region.deadline >= 0
	if enterprise:
		%Authority.text = (
			"企业治权  /  历史强制接管记录  ·  未获承认"
			if _region.authority_source == &"conquest" else "ISA  /  企业授权"
		)
	else:
		%Authority.text = "地方政府  /  正式治权" if _region else "公开航行区域"
	%TermMeter.visible = limited
	if limited:
		var left := maxi(0,_region.deadline-state.clock.cycle)
		%Term.text = "任期 %02d  ·  至 %s  ·  剩 %d 周期" % [
			_region.term,GameCalendar.short_label(_region.deadline),left]
		%TermMeter.value = 100.0*left/maxi(1,_region.deadline-_region.start)
	elif enterprise:
		%Term.text = "企业治权  ·  无固定任期"
	else:
		%Term.text = "长期治权" if _region else "暂无地方税与财政活动"
	%GrossValue.text = GovernanceMoney.amount(_region.activity.gross if _region else 0)
	%BalanceValue.text = GovernanceMoney.amount(state.governance.treasury_balance(state,well_id)) if _region else "—"
	if _show_stale:
		%Feedback.text = "旧任期入口，仅供查阅。概况显示当前公开数据；请从星图或区域选择器进入当前治理。"
	elif _region and _focused_term > _region.term:
		%Feedback.text = "预约尚未生效，现任仍在管理此区域。"
	# The existing project audit explicitly supports historical read-only access.
	(%ForgeRefit as PublicForgeRefitDesk).bind(state,well_id,_show_stale)
	var standings := state.governance.influence_table(state,well_id)
	var standing_parts := PackedStringArray()
	for i in mini(3,standings.size()):
		var entry: Dictionary = standings[i]
		standing_parts.append("%s %d" % [
			state.governance.polity_name(state,StringName(entry.id)),int(entry.score)])
	%Influence.text = "区域影响力  " + " · ".join(standing_parts) if not standing_parts.is_empty() else "区域影响力  —"
	var editable := not _show_stale and state.governance.can_manage(state,_region)
	%ShowLedger.visible = editable
	%Policy.visible = editable
	%ShowDelegates.visible = not _show_stale and enterprise and state.governance.majority(state,_region.holder)
	%ShowCharter.visible = (
		not _show_stale and enterprise and _region.authority_source == &"authorized"
	)
	%ShowGovernment.visible = (
		not _show_stale and _region != null and _region.kind == RegionalState.Authority.GOVERNMENT
	)
	%ShowInfluence.visible = not _show_stale and _region != null
	%Tabs.visible = (
		%ShowCharter.visible or %ShowLedger.visible or %ShowDelegates.visible
		or %ShowGovernment.visible or %ShowInfluence.visible
	)
	if editable:
		(%Policy as RegionalPolicyEditor).bind(state,_region)
	var rows: Array[Dictionary] = []
	if _region:
		rows = _region.periods
		var last: Dictionary = rows.back() if not rows.is_empty() else {}
		var actual := int(last.get("actual",-1))
		var label_text := "计划 %s档  ·  %s / 期" % [GovernanceService.SERVICE[_region.service],GovernanceMoney.amount(GovernanceService.COST[_region.service])]
		if actual >= 0:
			label_text += "\n上期实付 %s · %s档" % [GovernanceMoney.amount(last.cost),GovernanceService.SERVICE[actual]]
		if well_id == CivilianSupply.YARD_WELL:
			label_text += "\n港务服务  +%d" % _region.procurement_deliveries
		var civic := state.civil_ops.status_in(well_id)
		%ServiceStatus.text = label_text + ("\n" + civic if not civic.is_empty() else "")
		%Context.text = ("后台风险已改善；实地单位变化在下次进井应用。" if _region.improvement else "风险随实付安保变化，连续五期充足可降一档。")
		if _region.improvement and well.danger_level == 0:
			%Context.text = "本井基础风险已是最低；投入不会进一步降低。"
		(%Distribution as FiscalSplit).bind(_region.activity.retained,_region.activity.share)
	else:
		%ServiceStatus.text = "无公共财政"
		%Context.text = "这处航行区域目前不征收地方交易税。"
		(%Distribution as FiscalSplit).bind(0,0)
	var count := mini(12,rows.size())
	var past := mini(12, maxi(0,rows.size()-12))
	if past >= 12:
		var newer := _sum(rows.slice(-12),"gross")
		var older := _sum(rows.slice(-24,-12),"gross")
		%Samples.text = "近 12 期  ·  与前 12 期差 %s" % GovernanceMoney.amount(newer-older)
	else:
		%Samples.text = "近 12 期  ·  已结算 %d / 12 期" % count
	(%Chart as FiscalChart).bind(rows,state.clock.cycle,well_id)
	if pane == &"ledger" and not editable or pane == &"delegates" and not %ShowDelegates.visible:
		pane = &""
		%Feedback.text = "当前任期权限已失效，已返回区域概览。"
	elif pane == &"government" and not %ShowGovernment.visible:
		pane = &""
	elif pane == &"influence" and not %ShowInfluence.visible:
		pane = &""
	elif pane == &"charter" and not %ShowCharter.visible:
		pane = &""
	if pane == &"confirm" and (_show_stale or not _region or _region.term != _offer.get("term",0)):
		pane = &"charter"
		_offer.clear()
		%Feedback.text = "报价任期已结束，请重新查看。"
	_update_pane()
	if _region_browser_open:
		_refresh_region_matches()

func _set_picker() -> void:
	%RegionPicker.text = "切换区域  〉"
	%RegionPicker.tooltip_text = "当前区域：%s。打开治理区域搜索。" % state.get_well(well_id).display_name

func _open_region_browser() -> void:
	if _region_browser_open:
		return
	_region_browser_open = true
	_region_page = 0
	%RegionSearch.text = ""
	%Scroll.visible = false
	%RegionBrowser.visible = true
	%RegionPicker.visible = false
	_refresh_region_matches()
	%RegionSearch.grab_focus()

func _close_region_browser() -> void:
	if not _region_browser_open:
		return
	_region_browser_open = false
	%RegionBrowser.visible = false
	%Scroll.visible = true
	%RegionPicker.visible = true
	%RegionPicker.grab_focus()

func _region_search_changed(_query: String) -> void:
	_region_page = 0
	_refresh_region_matches()

func _turn_region_page(step: int) -> void:
	_region_page += step
	_refresh_region_matches()
	WellList.focus_after_turn(%RegionRows,%RegionSearch,%RegionPrev,%RegionNext)

func _choose_region(id: StringName) -> void:
	if not state.get_well(id):
		return
	if _region_browser_open:
		_close_region_browser()
	well_id = id
	_focused_term = 0
	_focused_case = ""
	_show_stale = false
	_treasury_cache = ""
	_ledger_page = 0
	%Feedback.text = ""
	_show(&"")
	refresh()

func _refresh_region_matches() -> void:
	if not _region_browser_open:
		return
	var current := state.get_well(well_id)
	var directory := WellList.new(state.wells,current,%RegionSearch.text)
	_region_matches = directory.matches
	var page_count := maxi(1,ceili(float(_region_matches.size()) / REGION_PAGE_SIZE))
	_region_page = clampi(_region_page,0,page_count-1)
	var focus_id := WellList.clear_rows(%RegionRows)
	if _region_matches.is_empty():
		var empty := Label.new()
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty.text = "没有匹配的治理区域，请更换关键词。"
		%RegionRows.add_child(empty)
	for well: GravityWellDef in _region_matches.slice(_region_page*REGION_PAGE_SIZE,(_region_page+1)*REGION_PAGE_SIZE):
		var group: String = ["当前区域","相邻区域","其他区域"][WellList.rank(well,current)]
		var choice := Button.new()
		choice.text = "%s    %s  ·  %s" % [group,well.display_name,well.station_name]
		choice.tooltip_text = "%s (%s)  ·  空间站 %s" % [well.display_name,well.well_id,well.station_name]
		choice.custom_minimum_size = Vector2(0,42)
		WellList.add_choice(%RegionRows,choice,well.well_id,well_id,focus_id,_choose_region)
	%RegionPrev.disabled = _region_page == 0
	%RegionNext.disabled = _region_page + 1 >= page_count
	%RegionPage.text = "第 %d / %d 页" % [_region_page + 1,page_count]
	%RegionCount.text = ("共 %d 个重力井" % directory.total) if not directory.filtered else ("匹配 %d / %d 个" % [_region_matches.size(),directory.total])
	%RegionHint.text = "当前区域和相邻区域优先排列，每页最多 8 个。" if not directory.filtered else "按井名、空间站名或 ID 搜索，多个关键词用空格分隔。"

func _sum(rows: Array, key: String) -> int:
	var total := 0
	for row in rows: total += int(row[key])
	return total

func _holder() -> void:
	var ref := state.governance.holder_ref(well_id)
	if ref.is_empty():
		var profile := state.get_controlling_faction(well_id)
		if profile: ref = KnowledgeRef.key("faction",profile.id)
	if not ref.is_empty(): knowledge_requested.emit(ref,"")

func _sample(row: Dictionary) -> void:
	%Point.text = "当前样本暂无已结算数据" if row.is_empty() else "%s  ·  %s  ·  %d 趟交付  ·  税率 %s" % [
		GameCalendar.short_label(int(row.cycle)),GovernanceMoney.amount(row.gross),row.arrivals,GovernanceMoney.percent(row.rate)]
	%FiscalPeriod.visible = not row.is_empty()
	if row.is_empty():
		return
	%PeriodOpening.text = GovernanceMoney.amount(int(row.opening))
	%PeriodClosing.text = GovernanceMoney.amount(int(row.closing))
	%PeriodOffices.text = _fiscal_expense(row,RegionalState.OFFICE_EXPENSE)
	%PeriodInfluence.text = _fiscal_expense(row,RegionalState.INFLUENCE_EXPENSE)

func _fiscal_expense(row: Dictionary, purpose: String) -> String:
	if not row.has(purpose):
		return "未分类"
	var amount := GovernanceMoney.amount(int(row[purpose]))
	return amount if row.get("classified_from_opening",false) else "已记录 " + amount

func _show(next: StringName) -> void:
	if _is_historical_entry(): return
	pane = next
	if next != &"confirm": _offer.clear()
	_update_pane()
	if next != &"":
		_focus_sheet.call_deferred()
		_reveal_sheet.call_deferred()

func _reveal_relief() -> void:
	if not is_inside_tree(): return
	await get_tree().process_frame
	await get_tree().process_frame
	if not is_inside_tree() or well_id!=FacilityRelief.WELL or not %FacilityRelief.is_visible_in_tree(): return
	%Scroll.ensure_control_visible(%FacilityRelief)
	(%FacilityRelief as FacilityReliefDesk).focus_first()

func _reveal_forge_refit() -> void:
	if not is_inside_tree(): return
	await get_tree().process_frame
	await get_tree().process_frame
	if not is_inside_tree() or well_id!=PublicForgeRefit.WELL or not %ForgeRefit.is_visible_in_tree(): return
	var desk := %ForgeRefit as PublicForgeRefitDesk
	var heading := desk.get_node("%AuditHeading") as Control
	if heading.is_visible_in_tree():
		%Scroll.ensure_control_visible(heading)
		desk.focus_audit()
	else:
		# New work has no audit yet; open at its actual heading instead of the region header.
		heading = desk.get_node("%ProjectHeading") as Control
		%Scroll.ensure_control_visible(heading)
		heading.grab_focus()

func _reveal_sheet() -> void:
	if not is_inside_tree():
		return
	await get_tree().process_frame
	await get_tree().process_frame
	if not is_inside_tree() or pane.is_empty() or not %Sheet.visible:
		return
	%Scroll.ensure_control_visible(%Sheet)

func panel_back() -> bool:
	if _policy_active:
		var pop_history := _policy_request_nav
		_close_policy_panel()
		# 外部来源（信誉案件/通知）进入的政策页交给平板历史返回来源页并恢复案情。
		return not pop_history
	if _region_browser_open:
		_close_region_browser()
		return true
	if pane.is_empty():
		return false
	_show(&"charter" if pane == &"confirm" else &"")
	return true

func _focus_sheet() -> void:
	if not is_visible_in_tree(): return
	match pane:
		&"charter": %Charter.get_node("Find").grab_focus()
		&"ledger": %LedgerFilter.grab_focus()
		&"delegates": %Delegation.get_node("Officer").grab_focus()
		&"government": (%Government as GovernmentCabinet).focus_first()
		&"influence": (%InfluenceSheet as InfluenceSheet).focus_first()
		&"confirm": %Cancel.grab_focus()

func _update_pane() -> void:
	%Sheet.visible = not pane.is_empty()
	%Columns.visible = pane.is_empty()
	%Charter.visible = pane == &"charter"
	%Government.visible = pane == &"government"
	%InfluenceSheet.visible = pane == &"influence"
	%Treasury.visible = pane == &"ledger"
	%Delegation.visible = pane == &"delegates"
	%ConfirmTitle.visible = pane == &"confirm"
	%ConfirmCash.visible = %ConfirmTitle.visible
	%ConfirmTerms.visible = %ConfirmTitle.visible
	%Confirm.visible = %ConfirmTitle.visible
	%Cancel.visible = pane == &"confirm"
	var active_tab := &"charter" if pane == &"confirm" else pane
	%ShowOverview.theme_type_variation = &"Active" if active_tab.is_empty() else &""
	%ShowCharter.theme_type_variation = &"Active" if active_tab == &"charter" else &""
	%ShowLedger.theme_type_variation = &"Active" if active_tab == &"ledger" else &""
	%ShowDelegates.theme_type_variation = &"Active" if active_tab == &"delegates" else &""
	%ShowGovernment.theme_type_variation = &"Active" if active_tab == &"government" else &""
	%ShowInfluence.theme_type_variation = &"Active" if active_tab == &"influence" else &""
	match pane:
		&"charter": _charter()
		&"government": _government_panel()
		&"influence": _influence_panel()
		&"ledger": _ledger()
		&"delegates": _delegate_panel()

func _government_panel() -> void:
	if _region and _region.kind == RegionalState.Authority.GOVERNMENT:
		(%Government as GovernmentCabinet).bind(state,_region.holder)

func _influence_panel() -> void:
	(%InfluenceSheet as InfluenceSheet).bind(state,well_id)

func _register() -> void:
	if _is_historical_entry(): return
	var request := TabletOpenRequest.new(&"enterprise",&"link","player")
	request.page = &"register"
	navigate.emit(request)

func _filter_companies(value: String) -> void:
	_company_query = value.strip_edges()
	_charter()

func _pick_company(i: int) -> void:
	_candidate_company = %Charter.get_node("Company").get_item_metadata(i)
	_charter(false)

func _charter(rebuild := true) -> void:
	if not _region:
		return
	var ids: Array[StringName] = []
	var access := OrganizationAccess.new(state)
	for id in state.equity.companies:
		if (
			state.enterprise.company(state,id)
			and (
				state.equity.owners.get(id,{}).get("player",0.0) > 0.0
				or state.governance.majority(state,id,access)
			)
			and (_company_query.is_empty() or state.equity.title(id).containsn(_company_query))
		):
			ids.append(id)
	ids.sort()
	if rebuild:
		%Charter.get_node("Company").clear()
		var index := 0
		for id in ids:
			%Charter.get_node("Company").add_item(state.equity.title(id))
			%Charter.get_node("Company").set_item_metadata(%Charter.get_node("Company").item_count-1,id)
			if id == _candidate_company: index = %Charter.get_node("Company").item_count-1
		if not ids.is_empty():
			%Charter.get_node("Company").select(index)
			_candidate_company = ids[index]
	var terms := "每任 %d 周期 · %s 分成" % [GovernanceService.TERM_LENGTH,GovernanceMoney.percent(GovernanceService.SHARE)]
	if not _region.reservation.is_empty():
		terms += "\n下一任已预约 · " + state.equity.title(_region.reservation.company)
	elif state.governance.is_open(_region,state.clock.cycle):
		terms += "\n申请开放至 %s（不含）" % GameCalendar.short_label(_region.deadline)
	elif _region.deadline >= 0:
		terms += "\n%s 开放申请" % GameCalendar.short_label(_region.deadline-GovernanceService.WINDOW)
	%Charter.get_node("CharterTerms").text = terms
	var q := state.governance.qualification(state,_candidate_company) if not ids.is_empty() else {}
	%Charter.get_node("SelectInfo").text = "请选择付款企业" if q.is_empty() else state.equity.title(q.id)
	%Charter.get_node("ControlRow/Control").text = "已控制" if q.get("control",false) else "需控制"
	%Charter.get_node("ShipsRow/Ships").text = "%d / 1" % int(q.get("ships",0))
	%Charter.get_node("TripsRow/Trips").text = "%d / 3" % int(q.get("trips",0))
	%Charter.get_node("CashRow/Cash").text = "—" if q.is_empty() else ("缺 " + GovernanceMoney.amount(q.shortfall) if q.shortfall else GovernanceMoney.amount(q.cash-q.fee))
	%Charter.get_node("Fees/Fee").text = GovernanceMoney.amount(int(q.get("fee",GovernanceService.PRICE)))
	if not q.is_empty() and q.fee!=GovernanceService.PRICE:
		%Charter.get_node("Fees/Fee").text += " · 公共履约信誉调整"
	var recent := _region.periods.slice(-12)
	if not recent.is_empty():
		var low := AccountLedger.LIMIT
		var high := 0
		for sample in recent:
			var estimate := GovernanceService.portion(sample.tax,GovernanceService.SHARE)*GovernanceService.TERM_LENGTH
			low = mini(low,estimate)
			high = maxi(high,estimate)
		%Charter.get_node("Estimate").text = "%d 期样本：按最低/最高单期推算，任期分成 %s ～ %s。无收益保证。" % [
			recent.size(),GovernanceMoney.amount(low),GovernanceMoney.amount(high)]
	else:
		%Charter.get_node("Estimate").text = "历史样本不足。分成不保证覆盖授权费。"
	%Charter.get_node("Register").visible = not state.enterprise.can_manage(state)
	%Charter.get_node("Offer").disabled = _show_stale or not bool(q.get("ok",false)) or not state.governance.is_open(_region,state.clock.cycle) or not _region.reservation.is_empty()

func _quote() -> void:
	if _is_historical_entry(): return
	var quote := state.governance.charter_quote(state,well_id,_candidate_company)
	if not quote.ok:
		%Feedback.text = quote.reason
		return
	_offer = quote
	%ConfirmTitle.text = "确认由企业支付授权费"
	%ConfirmCash.text = "%s  ·  %s" % [state.equity.title(quote.company),GovernanceMoney.amount(quote.fee)]
	%ConfirmCash.tooltip_text = %ConfirmCash.text
	%ConfirmTerms.text = "付款后余额 %s。%s 接任，%s 截止，分成 %s。付款不立即授予治理权。" % [
		GovernanceMoney.amount(state.ledger.cash(quote.company)-quote.fee),
		GameCalendar.short_label(quote.start),GameCalendar.short_label(quote.end),
		GovernanceMoney.percent(quote.share)]
	_show(&"confirm")

func _confirm() -> void:
	if _is_historical_entry(): return
	if _offer.is_empty():
		return
	var exact := _offer
	_offer = {}
	var result := state.governance.reserve_charter(state,exact)
	%Feedback.text = result.reason
	_show(&"" if result.ok else &"charter")

func _save_policy(term: int, version: int, bps: int, budget: int) -> void:
	if _is_historical_entry() or _policy_active: return
	var region := state.governance.region(well_id)
	if region == null:
		return
	# 原快捷入口改为增量批次提交：只改有差异的税率/服务项，保护贸易等其他待生效项不受影响。
	var changes: Array[Dictionary] = []
	if bps != region.tax_bps:
		changes.append({"well": well_id, "policy_id": &"tax_rate", "value": bps, "old": region.tax_bps})
	if budget != region.service:
		changes.append({"well": well_id, "policy_id": &"service_level", "value": budget, "old": region.service})
	if changes.is_empty():
		%Feedback.text = "与现行政策相同，无需提交变更。"
		return
	var result := state.governance.submit_policy_batch(state, region.holder, &"player", changes, {
		"term": term, "strict_version": true, "version": version,
		"effective_cycle": state.clock.cycle + 1, "source": "region_editor",
	})
	%Feedback.text = String(result.get("reason", "政策排程失败"))
	if bool(result.get("ok", false)):
		(%Policy as RegionalPolicyEditor).accepted()
		refresh()

func _save_policy_context() -> Dictionary:
	return {
		"well_id": well_id, "pane": pane, "_focused_term": _focused_term, "_focused_case": _focused_case,
		"_show_stale": _show_stale, "_candidate_company": _candidate_company, "_company_query": _company_query,
		"_ledger_page": _ledger_page, "_offer": _offer.duplicate(true), "_treasury_cache": _treasury_cache,
		"_ledger_filter": %LedgerFilter.selected,
	}

func _apply_policy_visibility(active: bool) -> void:
	%Navigation.visible = not active
	%Scroll.visible = not active
	%Bottom.visible = not active
	if active:
		%RegionBrowser.visible = false
	%PolicyPanel.visible = active

func _open_policy_request(req: TabletOpenRequest) -> void:
	if not _policy_active:
		if _region_browser_open:
			_close_region_browser()
		_policy_saved = _save_policy_context()
		_policy_active = true
	_policy_request_nav = true
	var panel := %PolicyPanel
	var government_id: StringName = StringName(req.subject)
	if req.page == &"policy_history":
		var cycle := maxi(0, req.term_id)
		var focus_well: StringName = req.well_id
		if government_id.is_empty() and not focus_well.is_empty():
			government_id = StringName(String(state.governance.policy_snapshot_at(state, focus_well, cycle).get("government", &"")))
		panel.bind(state, government_id, focus_well, req.filter_id, cycle)
	else:
		if not state.governance.governments.has(government_id) and not req.well_id.is_empty():
			var region := state.governance.region(req.well_id)
			if region != null and region.kind == RegionalState.Authority.GOVERNMENT:
				government_id = region.holder
		panel.bind(state, government_id, req.well_id, req.filter_id, -1)
	_apply_policy_visibility(true)

func _open_policy_panel_for_region(well: StringName) -> void:
	if not _policy_active:
		if _region_browser_open:
			_close_region_browser()
		_policy_saved = _save_policy_context()
		_policy_active = true
	_policy_request_nav = false
	var region := state.governance.region(well)
	var government_id: StringName = &""
	if region != null and region.kind == RegionalState.Authority.GOVERNMENT:
		government_id = region.holder
	%PolicyPanel.bind(state, government_id, well, &"", -1)
	_apply_policy_visibility(true)

func _on_policy_close_requested() -> void:
	if _policy_active and _policy_request_nav:
		var shell := _tablet_shell()
		if shell != null:
			# 走平板返回：panel_back 关闭面板并交还历史，恢复到来源页与来源案情。
			shell.go_back()
			return
	_close_policy_panel()

func _tablet_shell() -> TabletShell:
	var node := get_parent()
	while node != null:
		if node is TabletShell:
			return node as TabletShell
		node = node.get_parent()
	return null

func _close_policy_panel() -> void:
	if not _policy_active:
		return
	_policy_active = false
	_policy_request_nav = false
	_apply_policy_visibility(false)
	var saved := _policy_saved
	_policy_saved = {}
	if not saved.is_empty():
		well_id = saved.get("well_id", well_id)
		pane = saved.get("pane", &"")
		_focused_term = int(saved.get("_focused_term", 0))
		_focused_case = String(saved.get("_focused_case", ""))
		_show_stale = bool(saved.get("_show_stale", false))
		_candidate_company = saved.get("_candidate_company", &"")
		_company_query = String(saved.get("_company_query", ""))
		_ledger_page = int(saved.get("_ledger_page", 0))
		_offer = (saved.get("_offer", {}) as Dictionary).duplicate(true)
		_treasury_cache = String(saved.get("_treasury_cache", ""))
		%LedgerFilter.select(clampi(int(saved.get("_ledger_filter", 0)), 0, 2))
	refresh()

func _ledger_step(step: int) -> void:
	_ledger_page = maxi(0,_ledger_page+step)
	_ledger()

func _ledger() -> void:
	if not state.governance.can_manage(state,_region) or _show_stale:
		return
	var data := state.governance.transactions(state,_region,_ledger_page,%LedgerFilter.selected)
	var stamp := "%s/%d/%d/%d" % [well_id, _ledger_page, %LedgerFilter.selected, state.ledger.sequence]
	if stamp == _treasury_cache:
		return
	_treasury_cache = stamp
	for child in %LedgerRows.get_children():
		%LedgerRows.remove_child(child)
		child.queue_free()
	for row: Dictionary in data:
		var line := ROW.instantiate() as TreasuryRow
		%LedgerRows.add_child(line)
		line.bind(row,_region.treasury)
	%Prev.disabled = _ledger_page <= 0
	%Next.disabled = state.governance.transactions(state,_region,_ledger_page+1,%LedgerFilter.selected).is_empty()

func _pick_director(index: int) -> void:
	_director = %Delegation.get_node("Officer").get_item_metadata(index)

func _delegate_panel() -> void:
	if not _region:
		return
	%Delegation.get_node("Current").text = ("当前由企业亲管" if _region.administrator.is_empty() else state.people[_region.administrator].title) + " · " + _region.note
	var selected := 0
	%Delegation.get_node("Officer").clear()
	%Delegation.get_node("Officer").add_item("企业亲管（撤销地区负责人）")
	%Delegation.get_node("Officer").set_item_metadata(0,&"")
	for id: String in state.governance.delegates(state,_region):
		var p: PersonState = state.people[id]
		%Delegation.get_node("Officer").add_item(p.title + "  ·  " + p.job)
		var row: int = %Delegation.get_node("Officer").item_count-1
		%Delegation.get_node("Officer").set_item_metadata(row,p.id)
		if p.id == _director: selected = row
	%Delegation.get_node("Officer").select(selected)
	%Delegation.get_node("Strategy").select(_strategy)

func _assign() -> void:
	if _is_historical_entry(): return
	var result := state.governance.assign(state,well_id,_region.term,_director,_strategy)
	%Feedback.text = result.reason
	if result.ok: _show(&"")
