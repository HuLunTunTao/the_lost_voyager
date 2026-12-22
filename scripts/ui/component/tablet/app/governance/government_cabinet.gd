class_name GovernmentCabinet
extends VBoxContainer

const ROLE_NODES := {&"military":"Military", &"economy":"Economy", &"administration":"Administration"}
const ROLE_TITLES := {&"military":"军事", &"economy":"经济", &"administration":"行政"}
const SOURCE_LABELS := {&"public":"公共招聘", &"retainer":"门客", &"invite":"邀请 NPC"}
const PAYER_LABELS := {&"treasury":"政府金库", &"personal":"个人支付"}

var state: UniverseState
var gov_id: StringName
var _picker_role: StringName = &""
var _feedback := ""

func _ready() -> void:
	for source in GovernanceService.OFFICE_SOURCES:
		%Source.add_item(SOURCE_LABELS.get(source,String(source)))
		%Source.set_item_metadata(%Source.item_count-1,source)
	for payer in GovernanceService.OFFICE_PAYERS:
		%Payer.add_item(PAYER_LABELS.get(payer,String(payer)))
		%Payer.set_item_metadata(%Payer.item_count-1,payer)
	%Source.select(0)
	%Payer.select(0)
	%Source.item_selected.connect(func(_i: int) -> void: _refresh_candidates())
	%Payer.item_selected.connect(func(_i: int) -> void: _refresh_candidates())
	%Search.text_changed.connect(func(_text: String) -> void: _refresh_candidates())
	%PickerBack.pressed.connect(_close_picker)
	for role in GovernanceService.OFFICE_ORDER:
		var row := _role_node(role)
		row.get_node("Body/Actions/Appoint").pressed.connect(_open_picker.bind(role))
		row.get_node("Body/Actions/Dismiss").pressed.connect(_dismiss_office.bind(role))

func bind(s: UniverseState, id: StringName) -> void:
	if state != s or gov_id != id:
		_feedback = ""
		_picker_role = &""
	state = s
	gov_id = id
	refresh()

func refresh() -> void:
	var government: GovernmentState = state.governance.governments.get(gov_id) if state else null
	var can_edit := government != null and government.leader == &"player"
	if not can_edit: _picker_role = &""
	var picking := not _picker_role.is_empty()
	%Roles.visible = government != null and not picking
	%Picker.visible = picking
	%Message.text = _feedback if not _feedback.is_empty() else (
		"只有玩家担任政府首脑时可任免负责人。" if not can_edit else "")
	if not government:
		%CabinetTitle.text = "无在册政府"
		%Leader.text = ""
		%Influence.text = ""
		return
	var governance := state.governance
	%CabinetTitle.text = government.profile.display_name + "  /  内阁"
	var leader: PersonState = state.people.get(String(government.leader))
	%Leader.text = "政府首脑：%s  ·  %s" % [
		leader.title if leader else "空缺",
		"玩家" if government.leader == &"player" else "NPC",
	]
	var parts: Array[String] = ["行政基础 %d" % GovernanceService.GOVERNMENT_BASE_INFLUENCE]
	for role in GovernanceService.OFFICE_ORDER:
		parts.append("%s +%d" % [ROLE_TITLES[role],governance.office_effect(state,gov_id,role)])
	%Influence.text = "政府影响力 %d  =  %s" % [governance.government_influence(state,gov_id)," · ".join(parts)]
	for role in GovernanceService.OFFICE_ORDER:
		var row := _role_node(role)
		var slot: Dictionary = governance.office(state,gov_id,role)
		var holder: PersonState = governance.office_holder(state,gov_id,role)
		var holder_label := row.get_node("Body/Info/Holder") as Label
		var effect_label := row.get_node("Body/Info/Effect") as Label
		var actions := row.get_node("Body/Actions") as Control
		actions.visible = can_edit
		if holder:
			var skill := String(GovernanceService.OFFICE_INFO[role].skill)
			holder_label.text = "%s  ·  %s %d" % [holder.title,ROLE_TITLES[role],int(holder.get(skill))]
			effect_label.text = "影响力 +%d  ·  %s  ·  %s" % [
				governance.office_effect(state,gov_id,role),
				SOURCE_LABELS.get(slot.get("source",&""),"—"),
				PAYER_LABELS.get(slot.get("payer",&""),"—"),
			]
		else:
			holder_label.text = "空缺"
			effect_label.text = "该岗位暂无影响力加成"
		(row.get_node("Body/Actions/Dismiss") as Button).disabled = holder == null
	if picking:
		_refresh_candidates()

func focus_first() -> void:
	if not is_visible_in_tree():
		return
	if not _picker_role.is_empty():
		%Search.grab_focus()
		return
	for role in GovernanceService.OFFICE_ORDER:
		var button := _role_node(role).get_node("Body/Actions/Appoint") as Button
		if button.is_visible_in_tree() and not button.disabled:
			button.grab_focus()
			return
	grab_focus()

func _role_node(role: StringName) -> PanelContainer:
	return get_node("Roles/" + ROLE_NODES[role]) as PanelContainer

func _selected_source() -> StringName:
	return StringName(%Source.get_item_metadata(%Source.selected))

func _selected_payer() -> StringName:
	return StringName(%Payer.get_item_metadata(%Payer.selected))

func _open_picker(role: StringName) -> void:
	if not state or not gov_id:
		return
	var government: GovernmentState = state.governance.governments.get(gov_id)
	if not government or government.leader != &"player":
		return
	_picker_role = role
	_feedback = ""
	%PickerTitle.text = "任命" + String(GovernanceService.OFFICE_INFO[role].title)
	%Search.text = ""
	refresh()
	%Search.grab_focus()

func _close_picker() -> void:
	_picker_role = &""
	refresh()
	focus_first.call_deferred()

func _refresh_candidates() -> void:
	if _picker_role.is_empty():
		return
	var governance := state.governance
	var source := _selected_source()
	var payer := _selected_payer()
	var query: String = %Search.text.strip_edges().to_lower()
	for child in %Rows.get_children():
		%Rows.remove_child(child)
		child.queue_free()
	var ids := governance.office_candidates(state,source)
	var shown := 0
	var info: Dictionary = GovernanceService.OFFICE_INFO[_picker_role]
	for id in ids:
		var person: PersonState = state.people.get(id)
		if not person:
			continue
		if not query.is_empty() and not (person.title + " " + person.id).to_lower().contains(query):
			continue
		var skill := String(info.skill)
		var choice := Button.new()
		choice.text = "%s    %s %d  ·  影响力 +%d" % [
			person.title,ROLE_TITLES[_picker_role],int(person.get(skill)),
			floori(int(person.get(skill)) / 5.0),
		]
		choice.tooltip_text = "ID：%s  ·  军事 %d / 经济 %d / 行政 %d" % [
			person.id,person.military_skill,person.economy_skill,person.administration_skill,
		]
		choice.alignment = HORIZONTAL_ALIGNMENT_LEFT
		choice.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		choice.set_meta("person_id",person.id)
		choice.pressed.connect(_appoint_candidate.bind(person.id))
		%Rows.add_child(choice)
		shown += 1
	if shown == 0:
		var empty := Label.new()
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty.text = "该来源暂无可任命人选。"
		%Rows.add_child(empty)
	%PickerHint.text = "%s  ·  %s  ·  薪资 %d Cr / 周期；首个周期起薪后，余额不足会自动离职。" % [
		SOURCE_LABELS[source],PAYER_LABELS[payer],int(info.salary),
	]

func _appoint_candidate(person_id: String) -> void:
	if not state or _picker_role.is_empty(): return
	var result := state.governance.appoint_office(
		state,&"player",gov_id,_picker_role,person_id,_selected_source(),_selected_payer())
	if result.ok: _picker_role = &""
	_finish_command(result)
	focus_first.call_deferred()

func _dismiss_office(role: StringName) -> void:
	if state: _finish_command(state.governance.dismiss_office(state,&"player",gov_id,role))

func _finish_command(result: Dictionary) -> void:
	_feedback = result.reason
	refresh()
