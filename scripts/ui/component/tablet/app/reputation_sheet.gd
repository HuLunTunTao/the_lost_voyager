class_name ReputationSheet
extends PanelContainer

## 履约信誉与可归责袭商案件的平板入口。案件只读 RpgDefense 的公开视图；「事发时法规」复用统一政府政策面板的历史只读版本。
signal navigate_requested(request: TabletOpenRequest)
signal case_changed(case_id: int)

const CARD := String("res://scene/ui/component/tablet/app/reputation_sheet.tscn")
const PolicyBook := preload("res://scripts/rpg/rpg_policy_book.gd")
const TIER_LABELS := {"hit": "首次有效命中", "loot": "劫掠货物", "destroyed": "击毁船只"}
const STATUS_LABELS := {"active": "追缉中", "closed": "已结案", "disengaged": "已脱战"}
var _state: UniverseState
var _subject: StringName
var _open_case_id := -1
var _case_view: Dictionary = {}
var _incident_well: StringName = &""
var _incident_government: StringName = &""
var _incident_cycle := 0
var _last_history_request: TabletOpenRequest

static func append_to(parent: Control, state: UniverseState, subject: StringName) -> ReputationSheet:
	var sheet := (load(CARD) as PackedScene).instantiate() as ReputationSheet
	parent.add_child(sheet)
	sheet.bind(state,subject)
	return sheet

func _ready() -> void:
	%Hand.item_selected.connect(func(_i: int) -> void: _render())
	%Hand.add_item("其他对象如何看待此方")
	%Hand.add_item("此方如何看待其他对象")
	%CasePolicy.pressed.connect(_open_incident_policy)
	%CaseClose.pressed.connect(close_case)

func bind(s: UniverseState, subject: StringName) -> void:
	var changed := _state != s or _subject != subject
	_state = s
	_subject = subject
	if changed:
		_open_case_id = -1
		_case_view = {}
		_last_history_request = null
	_render()

func _render() -> void:
	if not _state: return
	var outward: bool = %Hand.selected==1
	for list: VBoxContainer in [%Ratings,%Events]:
		for child in list.get_children():
			list.remove_child(child)
			child.queue_free()
	# 与当前主体相关的袭商案件直接列入口，不因「谁看谁」方向筛选而隐藏案件。
	for child in %CaseLinks.get_children():
		%CaseLinks.remove_child(child)
		child.queue_free()
	var related_cases: Array[int] = []
	for rec in _state.reputation.events:
		if rec.observer != _subject and rec.subject != _subject:
			continue
		var linked_case := _event_case_id(String(rec.ref))
		if linked_case > 0 and not related_cases.has(linked_case):
			related_cases.append(linked_case)
	related_cases.sort()
	for linked_case in related_cases:
		var case_button := Button.new()
		case_button.name = "CaseLink_%d" % linked_case
		case_button.text = "信誉案件 #%d  〉" % linked_case
		case_button.tooltip_text = "查看案件 #%d 的参与方、响应、事发时法规与当前法规" % linked_case
		case_button.pressed.connect(open_case.bind(linked_case))
		%CaseLinks.add_child(case_button)
	%CaseLinks.visible = not related_cases.is_empty()
	var rows := _state.reputation.direction_rows(_subject,outward)
	%Empty.visible = rows.is_empty() and _open_case_id < 0 and related_cases.is_empty()
	for row in rows.slice(0,8):
		_pair(%Ratings,CivicReputation.actor_title(_state,row.party),"%+d" % row.score)
	var n := 0
	for rec in _state.reputation.events:
		if rec.observer!=_subject if outward else rec.subject!=_subject: continue
		var other: StringName = rec.subject if outward else rec.observer
		var line := _pair(%Events,"%s  ·  %s" % [CivicReputation.actor_title(_state,other),rec.reason],
			"%+d  /  周期 %d" % [rec.delta,rec.cycle],String(rec.ref))
		var case_id := _event_case_id(String(rec.ref))
		if case_id > 0:
			var button := Button.new()
			button.name = "ViewCase_%d" % case_id
			button.flat = true
			button.text = "查看案件 〉"
			button.tooltip_text = "查看信誉案件 #%d 的参与方、响应与事发时法规" % case_id
			button.pressed.connect(open_case.bind(case_id))
			line.add_child(button)
		n += 1
		if n>=6: break
	if _open_case_id >= 0:
		_render_case()
	else:
		%CaseBox.visible = false

func _pair(owner: VBoxContainer,left: String,right: String,ref := "") -> HBoxContainer:
	var line := HBoxContainer.new()
	owner.add_child(line)
	line.add_theme_constant_override("separation",12)
	var label := Label.new()
	label.text = left
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.tooltip_text = ref
	line.add_child(label)
	var value := Label.new()
	value.text = right
	value.add_theme_color_override("font_color",Color("#89dccc"))
	line.add_child(value)
	return line

## 从信誉证据引用 "attack/<case_id>/<role>/<tier>" 解析防务袭商案件编号。
static func _event_case_id(ref: String) -> int:
	if not ref.begins_with("attack/"):
		return 0
	var parts := ref.split("/")
	if parts.size() < 3 or not parts[1].is_valid_int():
		return 0
	return int(parts[1])

## 打开信誉案件详情；案情、响应与事发时政策快照来自 RpgDefense.case_view / attack_case。
func open_case(case_id: int) -> bool:
	if _state == null or case_id <= 0:
		return false
	_open_case_id = case_id
	var ok := _render_case()
	case_changed.emit(case_id if ok else -1)
	if not ok:
		_open_case_id = -1
	return ok

func close_case() -> void:
	if _open_case_id < 0:
		return
	_open_case_id = -1
	_case_view = {}
	%CaseBox.visible = false
	%Empty.visible = _state != null and _state.reputation.direction_rows(_subject, %Hand.selected == 1).is_empty() and %CaseLinks.get_child_count() == 0
	case_changed.emit(-1)

func open_case_id() -> int:
	return _open_case_id

func case_view() -> Dictionary:
	return _case_view.duplicate(true)

func last_history_request() -> TabletOpenRequest:
	return _last_history_request

## 事发时星历：优先读取案卷快照里的 cycle；防务案件以绝对 60Hz tick 记录，按 60 × 12 秒一周期换算。
static func incident_cycle(view: Dictionary) -> int:
	var snapshot: Variant = view.get("snapshot", {})
	if snapshot is Dictionary and (snapshot as Dictionary).has("cycle"):
		return maxi(0, int((snapshot as Dictionary).get("cycle", 0)))
	var tick := int(view.get("opened_tick", view.get("last_event_tick", 0)))
	return maxi(0, floori(float(maxi(0, tick)) / float(60 * GameClock.PERIOD)))

func _render_case() -> bool:
	var defense: Variant = OrganizationAccess.defense_of(_state)
	var view: Dictionary = {}
	if defense != null:
		if defense.has_method("case_view"):
			view = defense.call("case_view", _state, _open_case_id, &"player")
		if view.is_empty() and defense.has_method("attack_case"):
			view = defense.call("attack_case", _open_case_id)
	_case_view = view
	%CaseBox.visible = true
	%CaseTitle.text = "信誉案件 #%d" % _open_case_id
	if view.is_empty():
		_incident_well = &""
		_incident_government = &""
		_incident_cycle = 0
		%CaseSummary.text = "案卷不存在或当前无法核实；不推断责任人、位置或法规。"
		%CaseEvents.text = ""
		%CasePolicy.disabled = true
		%CasePolicy.text = "事发时法规（无适用政策）"
		%CasePolicyNote.text = "缺少案卷记录，无法定位事发时法规。"
		return false
	var snapshot: Dictionary = {}
	if view.get("snapshot") is Dictionary:
		snapshot = view.get("snapshot", {})
	_incident_well = StringName(String(snapshot.get("well", view.get("well", &""))))
	_incident_government = StringName(String(snapshot.get("government", &"")))
	_incident_cycle = incident_cycle(view)
	var tier := String(view.get("tier", ""))
	var status := String(view.get("status", &"active"))
	var attacker_title := String(view.get("attacker_title", CivicReputation.actor_title(_state, StringName(String(view.get("attacker", &""))))))
	var victim_title := String(view.get("victim_title", CivicReputation.actor_title(_state, StringName(String(view.get("victim_org", &""))))))
	var target_title := String(view.get("target_title", String(view.get("target", ""))))
	var well_name := String(view.get("well_name", _well_name(_incident_well)))
	if not _incident_well.is_empty() and _incident_well != StringName(String(view.get("well", &""))):
		well_name = _well_name(_incident_well)
	var government_title := String(view.get("government_title", ""))
	if not _incident_government.is_empty() and government_title.is_empty():
		government_title = CivicReputation.actor_title(_state, _incident_government)
	if government_title == "无有效政府":
		government_title = ""
	%CaseTitle.text = "信誉案件 #%d  ·  %s  ·  %s" % [_open_case_id, String(STATUS_LABELS.get(status, status)), String(TIER_LABELS.get(tier, tier))]
	var lines: Array[String] = []
	lines.append("责任人：%s  ·  受害船：%s  ·  船属组织：%s" % [attacker_title, target_title, victim_title])
	lines.append("事发井：%s  ·  事发星历 %s（tick %d） ·  %s" % [
		well_name, GameCalendar.short_label(_incident_cycle), int(view.get("opened_tick", 0)),
		"已结案：" + String(view.get("close_reason", "")) if status == "closed" and not String(view.get("close_reason", "")).is_empty() else "追缉期限 tick %d" % int(view.get("pursuit_deadline", 0))])
	var gov_response: Dictionary = view.get("government_response", {}) if view.get("government_response") is Dictionary else {}
	var victim_response: Dictionary = view.get("victim_response", {}) if view.get("victim_response") is Dictionary else {}
	lines.append("政府裁决：" + _response_text(gov_response, "未触发政府执法", "已派政府舰响应", "政府未派舰"))
	lines.append("船属组织响应：" + _response_text(victim_response, "无船属响应记录", "已派所属舰响应", "船属组织未派舰"))
	%CaseSummary.text = "\n".join(lines)
	var event_lines: Array[String] = []
	var events: Array = view.get("events", []) if view.get("events") is Array else []
	for index in mini(events.size(), 6):
		var entry: Dictionary = events[index]
		var detail := "事件 %d · %s · tick %d · %s" % [
			int(entry.get("event", index + 1)), String(TIER_LABELS.get(String(entry.get("kind", "")), String(entry.get("kind", "")))),
			int(entry.get("tick", 0)), _well_name(StringName(String(entry.get("well", ""))))]
		if int(entry.get("damage", 0)) > 0:
			detail += " · 伤害 %d" % int(entry.get("damage", 0))
		if int(entry.get("qty", 0)) > 0:
			detail += " · 夺货 %d" % int(entry.get("qty", 0))
		event_lines.append(detail)
	%CaseEvents.text = "\n".join(event_lines)
	# 事发时法规快照与现行值分离显示；仅快照存在且事发时有有效政府时才提供历史只读入口。
	var policy_on := bool(snapshot.get("policy_on", false))
	var policy_version := int(snapshot.get("policy_version", 0))
	var region_version := int(snapshot.get("government_region_version", 0))
	var term := int(snapshot.get("government_term", 0))
	var snapshot_valid := not snapshot.is_empty()
	var government_text := government_title if not _incident_government.is_empty() else "无有效政府"
	lines.clear()
	lines.append("事发时法规：%s  ·  保护贸易 %s  ·  政策版本 %d  ·  辖区版本 %d%s" % [
		government_text if snapshot_valid else "缺少政策快照", "开启" if policy_on else "关闭",
		policy_version, region_version, ("  ·  任期 %d" % term) if term > 0 else ""])
	var book := _state.governance.policy_book(_state)
	var current_on := book.protects(_incident_well)
	var current_source: Dictionary = {}
	if not _incident_well.is_empty():
		current_source = book.effective_source(_incident_well, PolicyBook.PROTECT_TRADE)
	var current_version := int(current_source.get("version", 0))
	var differs := snapshot_valid and (current_on != policy_on or (not _incident_government.is_empty() and String(current_source.get("source", "")) != "initial" and current_version != policy_version))
	lines.insert(1, "当前法规：保护贸易 %s  ·  政策版本 %d%s" % [
		"开启" if current_on else "关闭", current_version,
		"  ·  与案发时不同" if differs else "  ·  与案发时一致"])
	%CasePolicyNote.text = "\n".join(lines)
	var applicable := snapshot_valid and not _incident_government.is_empty() and not _incident_well.is_empty() \
		and _state.get_well(_incident_well) != null and _state.governance.governments.has(_incident_government)
	if applicable:
		%CasePolicy.disabled = false
		%CasePolicy.text = "事发时法规  〉"
		%CasePolicy.tooltip_text = "打开星历 %s 的历史只读版本：%s · 保护贸易 %s" % [
			GameCalendar.short_label(_incident_cycle), government_text, "开启" if policy_on else "关闭"]
	else:
		%CasePolicy.disabled = true
		%CasePolicy.text = "事发时法规（无适用政策）"
		%CasePolicy.tooltip_text = ""
	return true

func _response_text(response: Dictionary, fallback: String, dispatched_text: String, not_dispatched_text: String) -> String:
	if response.is_empty():
		return fallback
	if not bool(response.get("applicable", true)):
		return fallback
	if bool(response.get("dispatched", false)):
		var ships: Array = response.get("ships", []) if response.get("ships") is Array else []
		return "%s%s" % [dispatched_text, ("（%d 艘）" % ships.size()) if not ships.is_empty() else ""]
	var reason := String(response.get("reason", ""))
	return "%s%s" % [not_dispatched_text, ("：" + reason) if not reason.is_empty() else ""]

func _well_name(well: StringName) -> String:
	var well_def: GravityWellDef = _state.get_well(well) if _state != null else null
	return well_def.display_name if well_def != null else (String(well) if not well.is_empty() else "未知井")

func _open_incident_policy() -> void:
	if %CasePolicy.disabled or _incident_well.is_empty() or _incident_government.is_empty():
		return
	# 复用统一请求：well + 案发星历周期 + 政策 ID + 事发时责任政府；panel 以只读历史版本打开。
	var request := GovernanceMoney.policy_history_request(_incident_well, _incident_cycle, PolicyBook.PROTECT_TRADE, _incident_government)
	_last_history_request = request
	_request_navigation(request)

func _request_navigation(request: TabletOpenRequest) -> void:
	if not navigate_requested.get_connections().is_empty():
		navigate_requested.emit(request)
		return
	# 联系人/社交等人物详情没有独立的 navigate 信号：向上找到所属平板并沿用其导航入口。
	var node := get_parent()
	while node != null:
		if node is TabletShell:
			var shell := node as TabletShell
			if not shell.open_notification(request):
				shell.call("_navigate", request)
			return
		node = node.get_parent()
