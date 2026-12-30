class_name PersonDossier
extends VBoxContainer

signal back_requested
## 人物档案内信誉案件展开状态变化；Contacts/Social 据此保存快照并从历史法规返回同一案情。
signal case_changed(case_id: int)

const INFO := preload("res://scene/ui/component/tablet/app/info.tscn")
const ROW := preload("res://scene/ui/component/tablet/app/row.tscn")
const ACTION := preload("res://scene/ui/component/tablet/app/action.tscn")
const INK := Color("#e5eee9")
const GOLD := Color("#f0d490")
const MINT := Color("#89dfd0")
const PALE := Color("#b4ced6")
const MUTED := Color("#88a8b0")
const CARD := Color("#122631")
const LINE := Color("#335462")
const PersonWhereaboutsScript := preload("res://scripts/rpg/person_whereabouts.gd")

var state: UniverseState
var person_id := ""
var open_case_id := -1
var _rendered_id := ""

func _ready() -> void:
	%Back.pressed.connect(back_requested.emit)

func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree():
		_rendered_id = ""

func bind(s: UniverseState, id: String, with_back: bool = false, preserve_view: bool = false) -> void:
	state = s
	var keep_view := preserve_view and id == _rendered_id
	var previous_person := person_id
	person_id = id
	if id != previous_person:
		open_case_id = -1
	%Back.visible = with_back
	_render(keep_view)
	_rendered_id = id

## 恢复已展开的信誉案件（跨历史法规导航返回同一案情）；无案件时收起。
func restore_open_case(case_id: int) -> void:
	open_case_id = case_id
	var sheet := find_child("Reputation", true, false) as ReputationSheet
	if sheet == null:
		return
	if case_id > 0:
		if not sheet.open_case(case_id):
			open_case_id = -1
	else:
		sheet.close_case()

func _on_reputation_case_changed(case_id: int) -> void:
	open_case_id = case_id
	case_changed.emit(case_id)


func focus_back() -> void:
	if %Back.visible:
		%Back.grab_focus()

func _render(keep_view: bool = false) -> void:
	var body: VBoxContainer = %Body
	var scroller := $Scroll as ScrollContainer
	var scroll := 0
	var focus_path := NodePath()
	var had_body_focus := false
	if keep_view:
		scroll = scroller.scroll_vertical
		var focus := get_viewport().gui_get_focus_owner()
		if focus != null and body.is_ancestor_of(focus):
			had_body_focus = true
			focus_path = body.get_path_to(focus)
	for child in body.get_children():
		body.remove_child(child)
		child.queue_free()
	var person := PersonDirectory.visible_person(state,person_id)
	if person == null:
		%Title.text = "未知人物"
		%Title.tooltip_text = ""
		%Subtitle.text = ""
		%Subtitle.tooltip_text = ""
		_section(body, "档案")
		_label(body, "暂无此人的公开档案。", MUTED)
		_restore_view(keep_view, scroll, focus_path, had_body_focus)
		return
	%Title.text = person.title
	%Title.tooltip_text = person.title
	var posting := PersonProfile.posting(state, person)
	%Subtitle.text = posting.job + ("  ·  " + posting.employer if not posting.employer.is_empty() else "")
	%Subtitle.tooltip_text = %Subtitle.text

	_section(body, "公开档案")
	var identity := _card(body)
	_info(identity, "身份编号", person.id)
	_info(identity, "现任职务", posting.job)
	_info(identity, "任职单位", posting.employer if not posting.employer.is_empty() else "未记录")
	_info(identity, posting.area_label, posting.area)
	_info(identity, "合作关系", PersonProfile.relation_label(person))
	if person.health_of_relation != 0:
		_info(identity, "关系评价", "%+d" % person.health_of_relation)
	if person.can_manage_enterprise:
		_info(identity, "任职资格", "可参与企业经理遴选")
	if not person.vessel.is_empty() and state.economy.fleet.ships.has(person.vessel):
		var vessel: ConvoyState = state.economy.fleet.ships[person.vessel]
		_info(identity, "所在船只", "%s · %s" % [vessel.title, vessel.route(state)])

	_section(body, "实时位置与活动")
	var whereabouts := _card(body)
	(whereabouts.get_parent() as Control).name = "WhereaboutsCard"
	var live: Dictionary = state.person_whereabouts(person_id)
	if bool(live.get("ok", false)):
		_info(whereabouts, "实时位置", String(live.get("location_text", "暂无权威实时定位")))
		_info(whereabouts, "当前活动", String(live.get("activity", "未知")))
		_info(whereabouts, "活动类型", PersonWhereaboutsScript.activity_chip(live))
		if not String(live.get("threat", "")).is_empty():
			_info(whereabouts, "威胁", String(live.get("threat", "")))
		_info(whereabouts, "观测时刻与来源", "tick %d  ·  %s" % [int(live.get("observed_tick", 0)), String(live.get("source_label", "原生世界模拟"))])
	else:
		_info(whereabouts, "实时位置", "暂无权威实时定位")
		_info(whereabouts, "说明", String(live.get("summary", "不以任职地或旧航线推断实时位置")))

	_section(body, "能力与倾向")
	var skills := _card(body)
	_label(skills, "政务   军事 %d   经济 %d   行政 %d" % [
		person.military_skill, person.economy_skill, person.administration_skill], MINT, 20)
	_label(skills, "性格   雄心 %d   风险 %d   社交 %d" % [
		person.ambition, person.risk, person.social], PALE, 20)

	var reputation_sheet := ReputationSheet.append_to(body,state,StringName(person_id))
	reputation_sheet.case_changed.connect(_on_reputation_case_changed)
	if open_case_id > 0:
		reputation_sheet.open_case(open_case_id)

	var roles := PersonProfile.roles(state, person_id)
	_section(body, "组织任职与持股")
	var role_card := _card(body)
	if roles.is_empty():
		_label(role_card, "暂无公开组织任职或持股。", MUTED)
	for role in roles:
		var line := _row(role_card)
		var title := _label(line, str(role.title), INK, 20)
		title.size_flags_horizontal = SIZE_EXPAND_FILL
		_label(line, str(role.detail), PALE, 18)

	_section(body, "近期决策")
	var decision_card := _card(body)
	if person.decisions.is_empty():
		_label(decision_card, "暂无公开决策记录。", MUTED)
	else:
		for decision in person.decisions:
			_label(decision_card, "· " + decision, PALE, 18)

	var trades := PersonProfile.transaction_log(state, person_id)
	_section(body, "经手交易")
	var trade_card := _card(body)
	if trades.is_empty():
		_label(trade_card, "暂无带署名的资金交易记录。", MUTED)
	else:
		for row in trades.slice(0, 12):
			var entry := _row(trade_card)
			var left := VBoxContainer.new()
			left.size_flags_horizontal = SIZE_EXPAND_FILL
			left.add_theme_constant_override("separation", 2)
			entry.add_child(left)
			_label(left, "%s  ·  %s  ·  %s" % [
				GameCalendar.short_label(int(row.cycle)), str(row.decision), str(row.actor_title)], GOLD, 18)
			_label(left, "%s  ·  %s  ·  %s → %s" % [
				str(row.reason), TabletReceipt.credits(int(row.amount)),
				FundsService.account_title(state, str(row.src)),
				FundsService.account_title(state, str(row.dst))], INK, 18)
		if trades.size() > 12:
			_label(trade_card, "仅显示最近 12 条，共 %d 条署名交易。" % trades.size(), MUTED, 16)
	_restore_view(keep_view, scroll, focus_path, had_body_focus)


func _restore_view(keep_view: bool, scroll: int, focus_path: NodePath, had_body_focus: bool) -> void:
	var scroller := $Scroll as ScrollContainer
	if not keep_view:
		scroller.scroll_vertical = 0
		return
	scroller.set_deferred("scroll_vertical", scroll)
	if not had_body_focus:
		return
	var target := %Body.get_node_or_null(focus_path) as Control
	if target != null and target.is_visible_in_tree():
		target.grab_focus()
	elif %Back.visible:
		%Back.grab_focus()

func _section(parent: VBoxContainer, title: String) -> void:
	_label(parent, title, GOLD, 21)

func _card(parent: VBoxContainer) -> VBoxContainer:
	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = CARD
	style.border_color = LINE
	style.border_width_left = 2
	style.set_content_margin_all(12.0)
	panel.add_theme_stylebox_override("panel", style)
	parent.add_child(panel)
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation", 6)
	panel.add_child(stack)
	return stack

func _row(parent: VBoxContainer) -> HBoxContainer:
	var box := ROW.instantiate() as HBoxContainer
	parent.add_child(box)
	return box

func _label(parent: Control, text: String, color: Color = PALE, pixels: int = 18) -> Label:
	var label := INFO.instantiate() as Label
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = SIZE_EXPAND_FILL
	label.add_theme_color_override("font_color", color)
	label.add_theme_font_size_override("font_size", pixels)
	parent.add_child(label)
	return label

func _info(parent: VBoxContainer, key: String, value: String) -> void:
	var line := _row(parent)
	var key_label := _label(line, key, MUTED, 18)
	key_label.custom_minimum_size.x = 108
	var value_label := _label(line, value, INK, 18)
	value_label.size_flags_horizontal = SIZE_EXPAND_FILL
