class_name PolicyPanel
extends VBoxContainer

## 统一政府政策面板：平板 → 组织 → 某政府 → 政府政策、区域治理页「调整政策」与信誉案件「事发时法规」共用。
## 草案只保存在面板内存中；提交走 GovernanceService / RpgPolicyBook 的增量批次事务。
signal close_requested

const PolicyBook := preload("res://scripts/rpg/rpg_policy_book.gd")
const NetGateway := preload("res://scripts/net/rpg_net_gateway.gd")
const TABS := {"current": "TabCurrent", "draft": "TabDraft", "pending": "TabPending", "history": "TabHistory"}
const SOURCE_LABELS := {
	"initial": "初始设定",
	"policy_batch": "政府政策批次",
	"transition_continuation": "政局交接延续",
	"conquest_continuation": "强制接管延续",
}

var state: UniverseState
var _gov: StringName = &""
var _scope_mode := "all"
var _multi_selected: Array[StringName] = []
var _category := PolicyBook.CATEGORY_ALL
var _search := ""
var _tab := "current"
var _selected_policy: StringName = &""
var _drafts: Dictionary = {}
var _history_mode := false
var _history_cycle := -1
var _history_well: StringName = &""
var _editor_signature := ""
var _editor_value: Variant = null
var _editor_touched := false
var _target_checked: Dictionary = {}
var _preview: Dictionary = {}
var _preview_changes: Array[Dictionary] = []
var _locate_error: Dictionary = {}
var _refreshing := false
var _pending_refresh := false
var _signals_bound := false
var _net_connected := false
var _book: RpgPolicyBook

func _ready() -> void:
	%GovernmentOption.item_selected.connect(_on_government_selected)
	%ScopeOption.item_selected.connect(_on_scope_selected)
	%Search.text_changed.connect(_on_search_changed)
	%CloseButton.pressed.connect(func() -> void: close_requested.emit())
	%TabCurrent.pressed.connect(_set_tab.bind("current"))
	%TabDraft.pressed.connect(_set_tab.bind("draft"))
	%TabPending.pressed.connect(_set_tab.bind("pending"))
	%TabHistory.pressed.connect(_set_tab.bind("history"))
	%DiscardDraft.pressed.connect(_discard_draft)
	%PreviewButton.pressed.connect(_preview_draft)
	%PreviewConfirm.pressed.connect(_confirm_submit)
	%AddDraft.pressed.connect(_add_to_draft)

func bind(s: UniverseState, government_id: StringName = &"", well_id: StringName = &"",
		policy_id: StringName = &"", historical_cycle: int = -1) -> void:
	state = s
	if state == null:
		return
	_book = PolicyBook.for_state(state)
	_connect_signals()
	_ensure_net_signals()
	if historical_cycle >= 0:
		_history_mode = true
		_history_cycle = historical_cycle
		_history_well = well_id
		_tab = "current"
		_history_cycle = historical_cycle
		var resolved := government_id
		if resolved.is_empty() and not well_id.is_empty():
			resolved = StringName(String(_book.policy_snapshot_at(well_id, historical_cycle).get("government", &"")))
		if resolved.is_empty() or not state.governance.governments.has(resolved):
			resolved = _first_government()
		_gov = resolved
		_scope_mode = "all" if well_id.is_empty() else "single"
		if not well_id.is_empty():
			_select_single_well(well_id)
		if not policy_id.is_empty() and _book.definition(policy_id) != null:
			_selected_policy = policy_id
		_editor_touched = false
		_editor_signature = ""
		_feedback("历史只读版本：星历 %s 的现行法规；历史不可覆盖。" % GameCalendar.short_label(historical_cycle))
		refresh()
		return
	_history_mode = false
	_history_cycle = -1
	var target := government_id
	if target.is_empty() or not state.governance.governments.has(target):
		if not well_id.is_empty():
			var region := state.governance.region(well_id)
			if region != null and region.kind == RegionalState.Authority.GOVERNMENT and state.governance.governments.has(region.holder):
				target = region.holder
	if target.is_empty() or not state.governance.governments.has(target):
		target = _first_government()
	if target != _gov or _scope_mode != "all" or not well_id.is_empty():
		_editor_signature = ""
		_editor_touched = false
	_gov = target
	if not well_id.is_empty():
		var direct := state.governance.government_wells(state, _gov)
		if direct.has(well_id):
			_scope_mode = "single"
			_select_single_well(well_id)
		elif _scope_mode == "single":
			_scope_mode = "all"
	if not policy_id.is_empty() and _book.definition(policy_id) != null:
		_selected_policy = policy_id
	# 宿主每次打开面板都从「现行政策」页签开始；面板内切页签不重绑，草案与所选政策仍保留。
	_tab = "current"
	_locate_error = {}
	_ensure_selection()
	refresh()

func _connect_signals() -> void:
	if _signals_bound or state == null:
		return
	_signals_bound = true
	state.well_changed.connect(_on_world_changed)
	state.market_changed.connect(_on_market_changed)
	if _book != null:
		_book.policy_submitted.connect(_on_policy_event)
		_book.policies_changed.connect(_on_policies_changed)
		_book.batch_settled.connect(_on_policy_event)

func _on_world_changed(_well: StringName, _flags: int) -> void:
	_schedule_refresh()

func _on_market_changed() -> void:
	_schedule_refresh()

func _on_policy_event(_batch: Dictionary) -> void:
	_schedule_refresh()

func _on_policies_changed(_government: StringName, _wells: Array, _batch: int) -> void:
	_schedule_refresh()

func _schedule_refresh() -> void:
	if state == null or not is_inside_tree():
		return
	if _refreshing:
		_pending_refresh = true
		return
	refresh.call_deferred()

func _first_government() -> StringName:
	for id: Variant in state.governance.governments:
		return StringName(String(id))
	return &""

func _set_tab(tab: String) -> void:
	if _history_mode or tab == "preview":
		return
	_tab = tab
	_feedback("")
	refresh()

func _feedback(text: String) -> void:
	if has_node("%Feedback"):
		%Feedback.text = text

func _perms() -> Dictionary:
	if state == null or _gov.is_empty():
		return {"can_legislate": false, "reason": ""}
	return state.governance.policy_permissions(state, _gov, &"player")

func _can_legislate() -> bool:
	return not _history_mode and bool(_perms().get("can_legislate", false))

func _well_name(well: StringName) -> String:
	var well_def: GravityWellDef = state.get_well(well)
	return well_def.display_name if well_def != null else String(well)

func _direct_wells() -> Array[StringName]:
	if _history_mode:
		return _historical_wells()
	return state.governance.government_wells(state, _gov)

func _historical_wells() -> Array[StringName]:
	var rows: Array[StringName] = []
	if state == null or _gov.is_empty() or _history_cycle < 0:
		return rows
	for region_id: Variant in state.governance.regions:
		var region := state.governance.regions[region_id] as RegionalState
		if region == null:
			continue
		var snapshot := _book.policy_snapshot_at(region.well, _history_cycle)
		if String(snapshot.get("government", &"")) == String(_gov) and String(snapshot.get("kind", "")) == PolicyBook.KIND_GOVERNMENT:
			rows.append(region.well)
	rows.sort_custom(func(a: StringName, b: StringName) -> bool: return String(a) < String(b))
	return rows

func _select_single_well(well: StringName) -> void:
	_multi_selected = [well]
	_scope_mode = "single"

func _scope_wells() -> Array[StringName]:
	var direct := _direct_wells()
	var result: Array[StringName] = []
	if _scope_mode == "single":
		if not _multi_selected.is_empty() and direct.has(_multi_selected[0]):
			result.append(_multi_selected[0])
		return result
	if _scope_mode == "multi" and not _history_mode:
		for well: StringName in direct:
			if _multi_selected.has(well):
				result.append(well)
		return result
	return direct.duplicate()

func _definition_filter() -> Array:
	var result := []
	for definition: RpgPolicyDefinition in _book.definitions():
		if _category != PolicyBook.CATEGORY_ALL and definition.category != _category:
			continue
		if not _search.is_empty():
			var needle := _search.to_lower()
			if not definition.title.to_lower().contains(needle) and not definition.description.to_lower().contains(needle) \
					and not String(definition.policy_id).to_lower().contains(needle):
				continue
		result.append(definition)
	return result

func _ensure_selection() -> void:
	var definitions := _definition_filter()
	if definitions.is_empty():
		_selected_policy = &""
		return
	if _selected_policy.is_empty() or _book.definition(_selected_policy) == null:
		_selected_policy = definitions[0].policy_id
		return
	if _tab == "current" and not definitions.any(func(definition: RpgPolicyDefinition) -> bool: return definition.policy_id == _selected_policy):
		_selected_policy = definitions[0].policy_id

func _current_value(well: StringName, policy_id: StringName) -> Variant:
	if _history_mode:
		return _book.policy_snapshot_at(well, _history_cycle, policy_id).get("value", null)
	return _book.effective(well, policy_id)

func _pending_for(well: StringName, policy_id: StringName) -> Array[Dictionary]:
	if _history_mode:
		return []
	return _book.pending_for(well, policy_id)

func _value_texts(wells: Array[StringName], policy_id: StringName, pending: bool = false) -> Array[String]:
	var texts: Array[String] = []
	for well: StringName in wells:
		if pending:
			var rows := _pending_for(well, policy_id)
			if rows.is_empty():
				continue
			texts.append(_book.format_value(policy_id, rows[0].get("value", null)))
		else:
			texts.append(_book.format_value(policy_id, _current_value(well, policy_id)))
	return texts

func _mixed_text(wells: Array[StringName], policy_id: StringName, pending: bool = false) -> String:
	var texts := _value_texts(wells, policy_id, pending)
	if texts.is_empty():
		return "—" if pending else "—"
	var unique := {}
	for text in texts:
		unique[text] = true
	if unique.size() > 1:
		return "各地不同"
	return texts[0]

func _pending_cell(wells: Array[StringName], policy_id: StringName) -> String:
	var texts := _value_texts(wells, policy_id, true)
	if texts.is_empty():
		return "—"
	var unique := {}
	for text in texts:
		unique[text] = true
	if unique.size() > 1:
		return "各地不同"
	var nearest := -1
	for well: StringName in wells:
		for row in _pending_for(well, policy_id):
			var cycle := int(row.get("cycle", 0))
			if nearest < 0 or cycle < nearest:
				nearest = cycle
	if nearest < 0:
		return "—"
	return "%s · 星历 %s" % [texts[0], GameCalendar.short_label(nearest)]

func _source_label(record: Dictionary) -> String:
	var source := String(record.get("source", "initial"))
	if source == "policy_batch":
		return "政府政策批次 #%d" % int(record.get("batch", 0))
	return String(SOURCE_LABELS.get(source, source))

func _issuer_name(issuer: Variant) -> String:
	var id := StringName(String(issuer))
	if id.is_empty():
		return "系统"
	if state.governance.governments.has(id):
		return state.governance.governments[id].profile.display_name
	if state.military.has(id):
		return state.military[id].title
	if state.people.has(String(id)):
		return state.people[String(id)].title
	return state.equity.title(id)

# ---------------------------------------------------------------------------
# 刷新

func refresh() -> void:
	if state == null or not is_inside_tree() or not has_node("%GovernmentOption"):
		return
	if _refreshing:
		_pending_refresh = true
		return
	_refreshing = true
	_refresh_header()
	_ensure_selection()
	_refresh_tabs()
	_refresh_bottom()
	_render_list()
	_render_detail()
	_refreshing = false
	if _pending_refresh:
		_pending_refresh = false
		refresh.call_deferred()

func _refresh_header() -> void:
	var government_option: OptionButton = %GovernmentOption
	government_option.clear()
	var selected := 0
	var index := 0
	for id: Variant in state.governance.governments:
		var government: GovernmentState = state.governance.governments[id]
		government_option.add_item(government.profile.display_name)
		government_option.set_item_metadata(index, StringName(String(id)))
		if StringName(String(id)) == _gov:
			selected = index
		index += 1
	if index > 0:
		government_option.select(selected)
	government_option.disabled = _history_mode or index <= 1
	var scope_option: OptionButton = %ScopeOption
	scope_option.clear()
	var direct := _direct_wells()
	var scope_selected := 0
	if _history_mode:
		scope_option.add_item("全部辖区（事发时）")
		scope_option.set_item_metadata(0, "all")
		if _scope_mode == "single" and not _multi_selected.is_empty():
			scope_option.add_item(_well_name(_multi_selected[0]))
			scope_option.set_item_metadata(1, String(_multi_selected[0]))
			scope_selected = 1
		scope_option.select(scope_selected)
		scope_option.disabled = direct.is_empty() and _scope_mode != "single"
	else:
		scope_option.add_item("全部直属辖区")
		scope_option.set_item_metadata(0, "all")
		if _scope_mode == "all":
			scope_selected = 0
		for well: StringName in direct:
			var item_index := scope_option.item_count
			scope_option.add_item(_well_name(well))
			scope_option.set_item_metadata(item_index, String(well))
			if _scope_mode == "single" and not _multi_selected.is_empty() and _multi_selected[0] == well:
				scope_selected = item_index
		var multi_index := scope_option.item_count
		scope_option.add_item("多选辖区…")
		scope_option.set_item_metadata(multi_index, "multi")
		if _scope_mode == "multi":
			scope_selected = multi_index
		scope_option.select(scope_selected)
	%MultiScope.visible = _scope_mode == "multi" and not _history_mode
	if %MultiScope.visible:
		for child in %MultiScope.get_children():
			%MultiScope.remove_child(child)
			child.queue_free()
		for well: StringName in state.governance.government_wells(state, _gov):
			var check := CheckBox.new()
			check.name = "Multi_" + String(well)
			check.text = _well_name(well)
			check.button_pressed = _multi_selected.has(well)
			check.toggled.connect(_on_multi_toggled.bind(well))
			%MultiScope.add_child(check)
	%HistoryBanner.visible = _history_mode
	if _history_mode:
		%HistoryBanner.text = "历史版本  ·  星历 %s  ·  只读  ·  历史不可覆盖" % GameCalendar.short_label(maxi(0, _history_cycle))
	if %Search.text != _search:
		%Search.text = _search

func _refresh_tabs() -> void:
	%Tabs.visible = not _history_mode
	var draft_count := _draft_items().size()
	var pending_count := 0
	for row in _book.pending_policies(_gov):
		if _scope_wells().has(row.well) if not _scope_wells().is_empty() else true:
			pending_count += 1
	%TabDraft.text = "我的草案 %d" % draft_count
	%TabPending.text = "待生效 %d" % pending_count
	for key: String in TABS:
		var button: Button = get_node("%" + TABS[key]) as Button
		button.disabled = _history_mode or (key == "draft" and not _can_legislate())
		button.set_pressed_no_signal(key == _tab)
		button.theme_type_variation = &"Active" if key == _tab else &""

func _refresh_bottom() -> void:
	var draft := _draft_items()
	var wells := {}
	for row in draft:
		wells[row.well] = true
	if _history_mode:
		%DraftSummary.text = "历史只读版本：仅查阅星历 %s 的现行法规与发布来源。" % GameCalendar.short_label(maxi(0, _history_cycle))
	else:
		var perms := _perms()
		if not bool(perms.get("can_legislate", false)):
			%DraftSummary.text = "公开档案：只读查阅现行政策、待生效批次与历史。"
		elif draft.is_empty():
			%DraftSummary.text = "已修改 0 项 · 选择政策并加入草案后可预览并提交"
		else:
			%DraftSummary.text = "已修改 %d 项 · 涉及 %d 个辖区 · 下周期生效（星历 %s）" % [
				draft.size(), wells.size(), GameCalendar.short_label(state.clock.cycle + 1)]
	var show_draft := not _history_mode and _can_legislate()
	%DiscardDraft.visible = show_draft
	%PreviewButton.visible = show_draft and _tab in ["current", "draft", "preview"]
	%PreviewButton.text = "返回草案" if _tab == "preview" else "预览并提交"
	%PreviewButton.disabled = _tab != "preview" and draft.is_empty()
	%DiscardDraft.disabled = draft.is_empty()
	%PreviewConfirm.visible = show_draft and _tab == "preview"
	%PreviewConfirm.disabled = not bool(_preview.get("ok", false))

# ---------------------------------------------------------------------------
# 左侧列表

func _clear_list() -> void:
	for child in %PolicyList.get_children():
		%PolicyList.remove_child(child)
		child.queue_free()

func _render_list() -> void:
	_clear_list()
	_render_category_bar()
	match _tab:
		"current":
			_render_current()
		"draft":
			_render_draft()
		"pending":
			_render_pending()
		"history":
			_render_history()
		"preview":
			_render_preview()

func _render_category_bar() -> void:
	for child in %CategoryBar.get_children():
		%CategoryBar.remove_child(child)
		child.queue_free()
	%CategoryBar.visible = _tab == "current"
	if _tab != "current":
		return
	for category: String in _book.categories():
		var button := Button.new()
		button.name = "Category_" + category
		button.text = category
		button.toggle_mode = true
		button.set_pressed_no_signal(category == _category)
		button.theme_type_variation = &"Active" if category == _category else &""
		button.pressed.connect(_on_category.bind(category))
		%CategoryBar.add_child(button)

func _empty_list(text: String) -> void:
	var label := Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.text = text
	label.add_theme_font_size_override("font_size", 18)
	label.add_theme_color_override("font_color", Color("#b4ced6"))
	%PolicyList.add_child(label)

func _render_current() -> void:
	var wells := _scope_wells()
	var definitions := _definition_filter()
	if definitions.is_empty():
		_empty_list("没有匹配的政策。")
		return
	for definition: RpgPolicyDefinition in definitions:
		var row := Button.new()
		row.name = "Row_" + String(definition.policy_id)
		row.alignment = HORIZONTAL_ALIGNMENT_LEFT
		row.custom_minimum_size = Vector2(0, 62)
		row.size_flags_horizontal = SIZE_EXPAND_FILL
		row.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		row.theme_type_variation = &"Active" if definition.policy_id == _selected_policy else &""
		var current_text := "—" if wells.is_empty() else _mixed_text(wells, definition.policy_id)
		var pending_text := "—" if wells.is_empty() else _pending_cell(wells, definition.policy_id)
		var scope_note := "；".join(_value_texts_count(wells, definition.policy_id)) if wells.size() > 1 and current_text == "各地不同" else ""
		var line := "%s  ·  %s      现行 %s      待生效 %s" % [definition.category, definition.title, current_text, pending_text]
		if not scope_note.is_empty():
			line += "\n" + scope_note
		row.text = line
		row.tooltip_text = definition.description
		row.pressed.connect(_select_policy.bind(definition.policy_id))
		%PolicyList.add_child(row)

func _value_texts_count(wells: Array[StringName], policy_id: StringName) -> Array[String]:
	var rows: Array[String] = []
	for well: StringName in wells:
		rows.append("%s %s" % [_well_name(well), _book.format_value(policy_id, _current_value(well, policy_id))])
	return rows

func _draft_items() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	if state == null or _gov.is_empty():
		return rows
	var gov_draft: Variant = _drafts.get(String(_gov), {})
	if not gov_draft is Dictionary:
		return rows
	for key: Variant in gov_draft:
		var item: Dictionary = gov_draft[key]
		rows.append(item)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var da := _book.definition(a.policy_id)
		var db := _book.definition(b.policy_id)
		var oa := da.order if da != null else 999
		var ob := db.order if db != null else 999
		if oa != ob:
			return oa < ob
		if String(a.well) != String(b.well):
			return String(a.well) < String(b.well)
		return String(a.policy_id) < String(b.policy_id))
	return rows

func _draft_changes() -> Array[Dictionary]:
	var changes: Array[Dictionary] = []
	for item in _draft_items():
		changes.append({"well": item.well, "policy_id": item.policy_id, "value": item.value, "old": item.old})
	return changes

func _render_draft() -> void:
	var draft := _draft_items()
	if draft.is_empty():
		_empty_list("尚无草案。切到「现行政策」选择政策与目标辖区后加入草案；切换分类或政府不会丢失草案。")
		return
	for item in draft:
		var definition := _book.definition(item.policy_id)
		var row := HBoxContainer.new()
		row.name = "Draft_%s_%s" % [String(item.well), String(item.policy_id)]
		row.add_theme_constant_override("separation", 8)
		var label := Button.new()
		label.name = "Label"
		label.flat = true
		label.alignment = HORIZONTAL_ALIGNMENT_LEFT
		label.size_flags_horizontal = SIZE_EXPAND_FILL
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.text = "%s · %s：%s → %s" % [
			_well_name(item.well), definition.title if definition != null else String(item.policy_id),
			_book.format_value(item.policy_id, item.old), _book.format_value(item.policy_id, item.value)]
		if not _locate_error.is_empty() and _locate_error.get("well", &"") == item.well \
				and String(_locate_error.get("policy_id", "")) == String(item.policy_id):
			label.theme_type_variation = &"Active"
		label.pressed.connect(_select_policy.bind(item.policy_id))
		row.add_child(label)
		var restore := Button.new()
		restore.name = "Remove"
		restore.text = "还原"
		restore.disabled = not _can_legislate()
		restore.pressed.connect(_remove_draft_item.bind(item.well, item.policy_id))
		row.add_child(restore)
		%PolicyList.add_child(row)

func _render_pending() -> void:
	var wells := _scope_wells()
	var batches := _book.policy_batches(_gov, PolicyBook.STATUS_PENDING)
	var shown := 0
	for batch: Dictionary in batches:
		var items: Array = []
		for change: Dictionary in batch.changes:
			if not wells.is_empty() and not wells.has(change.well):
				continue
			items.append(change)
		if items.is_empty():
			continue
		shown += 1
		var panel := PanelContainer.new()
		panel.name = "PendingBatch_%d" % int(batch.id)
		var box := VBoxContainer.new()
		box.add_theme_constant_override("separation", 4)
		panel.add_child(box)
		var lines: Array[String] = []
		lines.append("批次 #%d · 星历 %s 生效 · 签发者 %s · 提出于星历 %s" % [
			int(batch.id), GameCalendar.short_label(int(batch.effective_cycle)),
			_issuer_name(batch.issuer), GameCalendar.short_label(int(batch.proposed_cycle))])
		for change: Dictionary in items:
			var definition := _book.definition(change.policy_id)
			lines.append("  %s · %s：%s → %s" % [
				_well_name(change.well), definition.title if definition != null else String(change.policy_id),
				_book.format_value(change.policy_id, change.get("old", null)),
				_book.format_value(change.policy_id, change.get("value", null))])
			if String(change.policy_id) == String(PolicyBook.PROTECT_TRADE) and bool(change.get("value", false)):
				var ready := _book.readiness_for(state, _gov, change.well)
				lines.append("  保护范围：本方、友好、中立；" + ("可响应 %d 艘空闲巡逻舰（在岗/在途 %d 艘）" % [int(ready.available), int(ready.committed)] if bool(ready.get("linked", false)) else "防务调度尚未接入；生效后登记巡逻需求"))
		var text_label := Label.new()
		text_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		text_label.text = "\n".join(lines)
		box.add_child(text_label)
		var withdraw := Button.new()
		withdraw.name = "Withdraw"
		withdraw.text = "撤回批次 #%d" % int(batch.id)
		withdraw.disabled = not _can_legislate()
		withdraw.pressed.connect(_withdraw_batch.bind(int(batch.id)))
		box.add_child(withdraw)
		%PolicyList.add_child(panel)
	if shown == 0:
		_empty_list("当前范围内没有待生效批次。已提交的政策只在下周期边界复核并整批生效。")

func _render_history() -> void:
	var wells := _scope_wells()
	var rows := _book.policy_history(_gov)
	var shown := 0
	for row: Dictionary in rows:
		if not wells.is_empty() and not wells.has(row.well):
			continue
		shown += 1
		var status_text: String = {"effective": "已生效", "void": "整批失效", "withdrawn": "已撤回"}.get(String(row.status), String(row.status))
		var button := Button.new()
		button.name = "History_%d" % int(row.seq)
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		button.custom_minimum_size = Vector2(0, 52)
		button.text = "[星历 %s] 批次 #%d · %s · %s · %s：%s → %s · %s · 签发者 %s" % [
			GameCalendar.short_label(int(row.cycle)), int(row.batch), status_text, _well_name(row.well),
			String(row.title), String(row.old_label), String(row.new_label), String(row.reason), _issuer_name(row.issuer)]
		button.pressed.connect(_select_policy.bind(StringName(String(row.policy_id))))
		%PolicyList.add_child(button)
	if shown == 0:
		_empty_list("当前范围还没有已结算的政策变更。生效、撤回或失效后会在历史中逐项列出差异与原因。")

func _render_preview() -> void:
	_ensure_preview()
	var errors: Array = _preview.get("errors", [])
	var plain: Array = _preview.get("plain_errors", [])
	var impact: Array = _preview.get("impact", [])
	var warnings: Array = _preview.get("warnings", [])
	var head := Label.new()
	head.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	head.add_theme_font_size_override("font_size", 19)
	if not plain.is_empty() or not errors.is_empty():
		head.text = "预检未通过：修正以下阻断项后可重新提交（可直接在草案中移除冲突辖区）。"
		head.add_theme_color_override("font_color", Color("#ffb08a"))
	else:
		head.text = "预检通过 · 涉及 %d 项 · 预计星历 %s 整批生效" % [impact.size(), GameCalendar.short_label(int(_preview.get("effective_cycle", state.clock.cycle + 1)))]
		head.add_theme_color_override("font_color", Color("#8fe0d0"))
	%PolicyList.add_child(head)
	var line_index := 0
	for text: String in plain:
		line_index += 1
		_add_preview_line("阻断：" + text, Color("#ffb08a"), "PlainError_%d" % line_index)
	for row: Dictionary in impact:
		var definition := _book.definition(row.policy_id)
		var impact_row: Dictionary = row.get("impact", {})
		var lines: Array[String] = ["%s · %s：%s → %s" % [
			_well_name(row.well), definition.title if definition != null else String(row.policy_id),
			_book.format_value(row.policy_id, row.old), _book.format_value(row.policy_id, row.value)]]
		if not String(impact_row.get("groups_note", "")).is_empty():
			lines.append("  " + String(impact_row.groups_note))
		if not String(impact_row.get("force_note", "")).is_empty():
			lines.append("  " + String(impact_row.force_note))
		if not String(impact_row.get("note", "")).is_empty():
			lines.append("  " + String(impact_row.note))
		if impact_row.has("budget_delta"):
			lines.append("  预算变化：%s" % GovernanceMoney.amount(int(impact_row.budget_delta)))
		if impact_row.has("stations"):
			lines.append("  受影响站点：%d 座" % int(impact_row.stations))
		_add_preview_line("\n".join(lines), Color("#d9e6e2"), "Impact_%s_%s" % [String(row.well), String(row.policy_id)])
	for row: Dictionary in warnings:
		line_index += 1
		_add_preview_line("警告（可继续提交）：" + String(row.reason), Color("#f0d490"), "Warning_%d" % line_index)
	for row: Dictionary in errors:
		line_index += 1
		_add_preview_line("阻断：%s · %s：%s" % [_well_name(row.well) if not String(row.well).is_empty() else "批次", String(row.policy_id), String(row.reason)],
			Color("#ffb08a"), "Error_%d" % line_index)

func _add_preview_line(text: String, color: Color, node_name: String) -> void:
	var label := Label.new()
	label.name = node_name
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.text = text
	label.add_theme_font_size_override("font_size", 18)
	label.add_theme_color_override("font_color", color)
	%PolicyList.add_child(label)

# ---------------------------------------------------------------------------
# 右侧详情与编辑

func _selected_definition() -> RpgPolicyDefinition:
	if _selected_policy.is_empty():
		return null
	return _book.definition(_selected_policy)

func _render_detail() -> void:
	var definition := _selected_definition()
	var wells := _scope_wells()
	if definition == null:
		%DetailTitle.text = "政府政策"
		%DetailMeta.text = ""
		%DetailDescription.text = "顶部选择政府与辖区范围，再选择政策查看现行值、来源、待生效批次与影响。"
		_clear_children(%CurrentValues)
		%ReadOnlyNote.visible = not _can_legislate()
		_toggle_editor(false)
		%ImpactPreview.text = ""
		return
	var authority_text := "政府直属辖区"
	if not _history_mode and _gov in state.equity.companies:
		authority_text = "企业治权"
	var executor_ok := _book.has_executor(definition.rule_id)
	var meta := "%s  ·  权限 %s  ·  执行规则 %s（%s）" % [
		definition.category, "政府首脑立法" if definition.permission == PolicyBook.PERM_LEGISLATURE else "区域治理权",
		String(definition.rule_id), "已登记" if executor_ok else "缺失，禁止发布"]
	if _history_mode:
		var snapshot := _book.policy_snapshot_at(wells[0] if not wells.is_empty() else _history_well, _history_cycle) if (not wells.is_empty() or not _history_well.is_empty()) else {}
		meta = "历史版本  ·  星历 %s  ·  %s  ·  责任政府 %s  ·  %s" % [
			GameCalendar.short_label(maxi(0, _history_cycle)), definition.category,
			_issuer_name(snapshot.get("government", "")), String(definition.rule_id)]
	%DetailTitle.text = "%s  ·  %s" % [definition.category, definition.title]
	%DetailMeta.text = meta
	%DetailDescription.text = definition.description
	_clear_children(%CurrentValues)
	if wells.is_empty():
		var empty := Label.new()
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty.text = "当前范围内没有直属辖区。"
		%CurrentValues.add_child(empty)
	for well: StringName in wells:
		var value: Variant = _current_value(well, definition.policy_id)
		var source := _book.effective_source(well, definition.policy_id) if not _history_mode else _book.policy_snapshot_at(well, _history_cycle, definition.policy_id)
		if _history_mode:
			var snap := _book.policy_snapshot_at(well, _history_cycle, definition.policy_id)
			var history_line := "%s：%s  ·  来源 %s  ·  生效星历 %s  ·  发布人 %s  ·  责任政府 %s" % [
				_well_name(well), _book.format_value(definition.policy_id, value), _source_label(snap),
				GameCalendar.short_label(int(snap.get("cycle", 0))), _issuer_name(snap.get("issuer", "")), _issuer_name(snap.get("government", ""))]
			_add_value_line(history_line, Color("#d9e6e2"))
			continue
		var line := "%s：%s  ·  来源 %s  ·  生效星历 %s  ·  发布人 %s" % [
			_well_name(well), _book.format_value(definition.policy_id, value), _source_label(source),
			GameCalendar.short_label(int(source.get("cycle", 0))), _issuer_name(source.get("issuer", ""))]
		_add_value_line(line, Color("#d9e6e2"))
		for row in _pending_for(well, definition.policy_id):
			var pending_line := "  待生效：%s（批次 #%d，星历 %s 生效，签发者 %s）" % [
				_book.format_value(definition.policy_id, row.get("value", null)), int(row.get("batch", 0)),
				GameCalendar.short_label(int(row.get("cycle", 0))), _issuer_name(row.get("issuer", ""))]
			_add_value_line(pending_line, Color("#f0d490"))
	var editable := _can_legislate() and _tab in ["current"] and not wells.is_empty()
	if not editable:
		%ImpactPreview.text = ""
	%ReadOnlyNote.visible = not _history_mode and not _can_legislate()
	%ReadOnlyNote.text = "公开档案：可查阅现行政策、待生效批次与变更历史，不能发布政策，也不显示内部兵力与预算细目。"
	_toggle_editor(editable)
	if editable:
		_build_editor(definition, wells)
		_update_candidate_impact()

func _add_value_line(text: String, color: Color) -> void:
	var label := Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.text = text
	label.add_theme_font_size_override("font_size", 17)
	label.add_theme_color_override("font_color", color)
	%CurrentValues.add_child(label)

func _clear_children(host: Node) -> void:
	for child in host.get_children():
		host.remove_child(child)
		child.queue_free()

func _toggle_editor(visible_flag: bool) -> void:
	%EditTitle.visible = visible_flag
	%ValueEditor.visible = visible_flag
	%TargetWells.visible = visible_flag
	%AddDraft.visible = visible_flag
	%ImpactPreview.visible = visible_flag or (_can_legislate() and _tab in ["draft", "preview"]) or _history_mode

func _editor_control_value() -> Variant:
	return _editor_value

func _build_editor(definition: RpgPolicyDefinition, wells: Array[StringName]) -> void:
	var signature := "%s|%s|%s" % [String(definition.policy_id), String(_gov), ",".join(PackedStringArray(wells))]
	_clear_children(%ValueEditor)
	_clear_children(%TargetWells)
	if signature != _editor_signature:
		_editor_signature = signature
		_editor_touched = false
		var initial: Variant = _current_value(wells[0], definition.policy_id)
		if definition.accepts(initial):
			_editor_value = definition.normalize(initial)
		else:
			_editor_value = definition.default_value if definition.accepts(definition.default_value) else definition.normalize(0)
		_target_checked = {}
		for well: StringName in wells:
			_target_checked[well] = true
	else:
		if _editor_value == null or not definition.accepts(_editor_value):
			_editor_value = definition.default_value if definition.accepts(definition.default_value) else definition.normalize(0)
	for well: StringName in wells:
		if not _target_checked.has(well):
			_target_checked[well] = true
	var control: Control
	match definition.value_type:
		&"bool":
			var option := OptionButton.new()
			option.name = "ValueControl"
			option.add_item("关闭")
			option.set_item_metadata(0, false)
			option.add_item("开启")
			option.set_item_metadata(1, true)
			option.select(1 if bool(_editor_value) else 0)
			option.item_selected.connect(func(index: int) -> void:
				_on_editor_changed(bool(option.get_item_metadata(index))))
			control = option
		&"enum":
			var option := OptionButton.new()
			option.name = "ValueControl"
			var selected := 0
			for index in definition.options.size():
				var entry: Dictionary = definition.options[index]
				option.add_item(String(entry.get("label", str(entry.get("value", index)))))
				option.set_item_metadata(index, int(entry.get("value", index)))
				if int(entry.get("value", -1)) == int(_editor_value):
					selected = index
			option.select(selected)
			option.item_selected.connect(func(index: int) -> void:
				_on_editor_changed(int(option.get_item_metadata(index))))
			control = option
		&"int_range":
			var spin := SpinBox.new()
			spin.name = "ValueControl"
			var scale := 100.0 if definition.unit == "%" else 1.0
			spin.min_value = float(definition.min_value) / scale
			spin.max_value = float(definition.max_value) / scale
			spin.step = float(maxi(1, definition.step)) / scale
			spin.value = float(int(_editor_value)) / scale
			spin.custom_minimum_size = Vector2(140, 40)
			if not definition.unit.is_empty():
				spin.suffix = definition.unit
			spin.value_changed.connect(func(value: float) -> void:
				_on_editor_changed(roundi(value * scale)))
			control = spin
	if control != null:
		control.size_flags_horizontal = SIZE_EXPAND_FILL
		%ValueEditor.add_child(control)
	%EditTitle.text = "设为新值：%s（目标辖区可勾选）" % definition.title
	for well: StringName in wells:
		var check := CheckBox.new()
		check.name = "Target_" + String(well)
		check.text = "%s  ·  现行 %s" % [_well_name(well), _book.format_value(definition.policy_id, _current_value(well, definition.policy_id))]
		check.button_pressed = bool(_target_checked.get(well, true))
		check.toggled.connect(_on_target_toggled.bind(well))
		%TargetWells.add_child(check)
	%AddDraft.disabled = not _editor_touched

func _on_editor_changed(value: Variant) -> void:
	_editor_value = value
	_editor_touched = true
	%AddDraft.disabled = false
	_update_candidate_impact()

func _on_target_toggled(checked: bool, well: StringName) -> void:
	_target_checked[well] = checked
	_update_candidate_impact()

func _candidate_changes() -> Array[Dictionary]:
	var changes: Array[Dictionary] = []
	var definition := _selected_definition()
	if definition == null or not _editor_touched:
		return changes
	var wells := _scope_wells()
	for well: StringName in wells:
		if not bool(_target_checked.get(well, true)):
			continue
		if not state.governance.government_wells(state, _gov).has(well):
			continue
		var current: Variant = _current_value(well, definition.policy_id)
		if definition.accepts(_editor_value) and definition.normalize(_editor_value) == definition.normalize(current):
			continue
		changes.append({"well": well, "policy_id": definition.policy_id, "value": _editor_value, "old": current})
	return changes

func _update_candidate_impact() -> void:
	if not _can_legislate() or _tab != "current":
		%ImpactPreview.text = ""
		return
	if not _editor_touched:
		%ImpactPreview.text = "未触碰的混合值保持原样；选择新值并勾选目标辖区后显示影响预览。"
		return
	var changes := _candidate_changes()
	if changes.is_empty():
		%ImpactPreview.text = "所选辖区已是该值，无需加入草案。"
		return
	var options := {"effective_cycle": state.clock.cycle + 1}
	var result := state.governance.preview_policy_batch(state, _gov, &"player", changes, options)
	%ImpactPreview.text = _impact_summary(result)

func _impact_summary(result: Dictionary) -> String:
	var lines: Array[String] = []
	for row in result.get("plain_errors", []):
		lines.append("阻断：" + str(row))
	for row: Dictionary in result.get("errors", []):
		lines.append("阻断：%s · %s" % [String(row.get("well", "")), String(row.get("reason", ""))])
	for row: Dictionary in result.get("impact", []):
		var impact: Dictionary = row.get("impact", {})
		var definition := _book.definition(row.policy_id)
		var head := "%s · %s：%s → %s" % [
			_well_name(row.well), definition.title if definition != null else String(row.policy_id),
			_book.format_value(row.policy_id, row.old), _book.format_value(row.policy_id, row.value)]
		lines.append(head)
		if not String(impact.get("groups_note", "")).is_empty():
			lines.append("  " + String(impact.groups_note))
		if not String(impact.get("force_note", "")).is_empty():
			lines.append("  " + String(impact.force_note))
		if impact.has("budget_delta"):
			lines.append("  预算变化约 %s / 周期" % GovernanceMoney.amount(int(impact.budget_delta)))
		if not String(impact.get("note", "")).is_empty():
			lines.append("  " + String(impact.note))
	for row: Dictionary in result.get("warnings", []):
		lines.append("警告（可继续提交）：" + String(row.get("reason", "")))
	if lines.is_empty():
		return String(result.get("reason", ""))
	return "\n".join(lines)

# ---------------------------------------------------------------------------
# 草案、预览与提交

func _add_to_draft() -> void:
	if not _can_legislate():
		_feedback("只读身份不能修改政策。")
		return
	if not _editor_touched:
		_feedback("请先选择新的政策值，再勾选目标辖区加入草案。")
		return
	var changes := _candidate_changes()
	if changes.is_empty():
		_feedback("所选辖区已是该值，未加入草案；未触碰的混合值保持原样。")
		return
	var definition := _selected_definition()
	if definition == null:
		return
	# 与当前草案内同一政策同项的值合并：直接替换，不重复占用。
	for change: Dictionary in changes:
		var key := "%s|%s" % [String(change.well), String(change.policy_id)]
		if not _drafts.has(String(_gov)):
			_drafts[String(_gov)] = {}
		(_drafts[String(_gov)] as Dictionary)[key] = {
			"well": change.well,
			"policy_id": definition.policy_id,
			"value": definition.normalize(change.value),
			"old": change.old,
		}
	_locate_error = {}
	_feedback("已加入草案：%d 项。可切换分类或政府继续编辑，草案不会丢失。" % changes.size())
	refresh()

func _remove_draft_item(well: StringName, policy_id: StringName) -> void:
	if not _can_legislate():
		return
	if _drafts.has(String(_gov)):
		(_drafts[String(_gov)] as Dictionary).erase("%s|%s" % [String(well), String(policy_id)])
	_locate_error = {}
	_feedback("已从草案还原该辖区该项。")
	refresh()

func _discard_draft() -> void:
	if not _can_legislate():
		return
	_drafts.erase(String(_gov))
	_preview = {}
	_preview_changes.clear()
	_locate_error = {}
	_editor_touched = false
	if _tab == "preview":
		_tab = "draft"
	_feedback("已放弃未提交草案。")
	refresh()

func _preview_draft() -> void:
	if _tab == "preview":
		_tab = "draft"
		_preview = {}
		refresh()
		return
	if not _can_legislate():
		_feedback("只读身份不能提交政策。")
		return
	var changes := _draft_changes()
	if changes.is_empty():
		_feedback("草案为空，没有可提交的改动。")
		return
	_preview_changes = changes
	_preview = state.governance.preview_policy_batch(state, _gov, &"player", changes,
		{"effective_cycle": state.clock.cycle + 1})
	_locate_error = {}
	_tab = "preview"
	_feedback("预览：请核对逐井差异、预算、受保护群体与可响应兵力后确认提交。" if bool(_preview.get("ok", false)) else "预检未通过：" + String(_preview.get("reason", "")))
	refresh()

func _ensure_preview() -> void:
	if _tab == "preview" and _preview.is_empty():
		_preview = state.governance.preview_policy_batch(state, _gov, &"player", _draft_changes(),
			{"effective_cycle": state.clock.cycle + 1})

func _locate_first_error(result: Dictionary) -> void:
	_locate_error = {}
	var errors: Array = result.get("errors", [])
	if errors.is_empty():
		return
	var first: Dictionary = errors[0]
	_locate_error = first.duplicate(true)
	var well: StringName = first.get("well", &"")
	var policy_id: StringName = first.get("policy_id", &"")
	if _book.definition(policy_id) != null:
		_selected_policy = policy_id
		_category = PolicyBook.CATEGORY_ALL
		_search = ""
		%Search.text = ""
	var direct := state.governance.government_wells(state, _gov)
	if direct.has(well):
		_scope_mode = "single"
		_multi_selected = [well]

## 多人房间：政策发布/撤回与房主本地平板同样走 RpgNetGateway（序号+目标版本=受影响井政策版本之和），回执到达后刷新面板。
func _ensure_net_signals() -> void:
	if _net_connected:
		return
	var room: Variant = NetGateway.active_room()
	if room == null:
		return
	_net_connected = true
	if room.has_signal("receipt_received") and not room.receipt_received.is_connected(_on_net_receipt):
		room.receipt_received.connect(_on_net_receipt)

func _on_net_receipt(receipt: Dictionary) -> void:
	if not is_inside_tree() or state == null:
		return
	var room: Variant = NetGateway.active_room()
	if room == null or bool(room.is_client()):
		return
	if StringName(receipt.get("operator", &"")) != &"player" or bool(receipt.get("pending", false)):
		return
	var kind := StringName(receipt.get("kind", &""))
	if not (kind in [&"policy_batch_submit", &"policy_batch_withdraw"]):
		return
	if bool(receipt.get("ok", false)):
		if kind == &"policy_batch_submit":
			_drafts.erase(String(_gov))
			_preview = {}
			_preview_changes.clear()
			_locate_error = {}
			_editor_touched = false
			_tab = "pending"
		_feedback(String(receipt.get("reason", "政策批次已排程" if kind == &"policy_batch_submit" else "批次已撤回")))
		refresh()
		return
	_feedback("政策%s被拒（%s）：%s" % ["提交" if kind == &"policy_batch_submit" else "撤回", String(receipt.get("code", "rejected")), String(receipt.get("reason", ""))])
	refresh()

func _confirm_submit() -> void:
	if not _can_legislate():
		_feedback("只读身份不能提交政策。")
		return
	var changes := _draft_changes()
	if changes.is_empty():
		_feedback("草案为空，没有可提交的改动。")
		return
	if _tab == "preview" and not bool(_preview.get("ok", false)):
		_feedback("预检未通过，已定位到阻断项：" + String(_preview.get("reason", "")))
		_locate_first_error(_preview)
		_tab = "draft"
		refresh()
		return
	_ensure_net_signals()
	if NetGateway.is_networked():
		var net_res: Dictionary = NetGateway.policy_batch_submit(state, null, &"player", _gov, changes,
			{"effective_cycle": state.clock.cycle + 1, "source": "policy_panel"})
		if bool(net_res.get("queued", false)):
			_feedback("政策批次已提交至权威端（序号 %d，目标版本 %d），等待权威回执…" % [int(net_res.get("seq", 0)), int(net_res.get("target_version", -1))])
			return
		if not bool(net_res.get("ok", false)):
			_locate_first_error(net_res)
			_tab = "draft"
			_preview = {}
			_feedback("提交失败（%s）：%s" % [String(net_res.get("code", "rejected")), String(net_res.get("reason", "提交失败"))])
			refresh()
			return
	var result := state.governance.submit_policy_batch(state, _gov, &"player", changes,
		{"effective_cycle": state.clock.cycle + 1, "source": "policy_panel"})
	if bool(result.get("ok", false)):
		_drafts.erase(String(_gov))
		_preview = {}
		_preview_changes.clear()
		_locate_error = {}
		_editor_touched = false
		_tab = "pending"
		_feedback(String(result.get("reason", "政策批次已排程")))
		refresh()
		return
	_locate_first_error(result)
	_tab = "draft"
	_preview = {}
	var detail := String(result.get("reason", "提交失败"))
	if not _locate_error.is_empty():
		detail = "已定位阻断项 · %s · %s：%s" % [_well_name(_locate_error.get("well", &"")), String(_locate_error.get("policy_id", "")), String(_locate_error.get("reason", detail))]
	_feedback("提交失败：" + detail)
	refresh()

func _withdraw_batch(batch_id: int) -> void:
	if not _can_legislate():
		_feedback("只读身份不能撤回批次。")
		return
	_ensure_net_signals()
	if NetGateway.is_networked():
		var net_res: Dictionary = NetGateway.policy_batch_withdraw(state, null, &"player", _gov, batch_id)
		if bool(net_res.get("queued", false)):
			_feedback("撤回批次 #%d 已提交至权威端（序号 %d，目标版本 %d），等待权威回执…" % [batch_id, int(net_res.get("seq", 0)), int(net_res.get("target_version", -1))])
			return
		_feedback("撤回失败（%s）：%s" % [String(net_res.get("code", "rejected")), String(net_res.get("reason", "撤回失败"))])
		refresh()
		return
	var result := state.governance.withdraw_policy_batch(state, _gov, &"player", batch_id)
	_feedback(String(result.get("reason", "撤回失败")))
	refresh()

# ---------------------------------------------------------------------------
# 头部控件回调

func _on_government_selected(index: int) -> void:
	var id: StringName = %GovernmentOption.get_item_metadata(index)
	if id == _gov:
		return
	_gov = id
	_scope_mode = "all"
	_multi_selected.clear()
	_editor_signature = ""
	_editor_touched = false
	_locate_error = {}
	_preview = {}
	if _tab == "preview":
		_tab = "current"
	_feedback("")
	refresh()

func _on_scope_selected(index: int) -> void:
	var meta: String = String(%ScopeOption.get_item_metadata(index))
	if meta == "all":
		_scope_mode = "all"
	elif meta == "multi":
		_scope_mode = "multi"
		var direct := state.governance.government_wells(state, _gov)
		if _multi_selected.is_empty():
			_multi_selected = direct.duplicate()
		else:
			var kept: Array[StringName] = []
			for well: StringName in _multi_selected:
				if direct.has(well):
					kept.append(well)
			_multi_selected = kept
			if _multi_selected.is_empty():
				_multi_selected = direct.duplicate()
	else:
		_scope_mode = "single"
		_multi_selected = [StringName(meta)]
	_locate_error = {}
	refresh()

func _on_multi_toggled(checked: bool, well: StringName) -> void:
	if checked:
		if not _multi_selected.has(well):
			_multi_selected.append(well)
	else:
		_multi_selected.erase(well)
	refresh()

func _on_search_changed(text: String) -> void:
	_search = text.strip_edges()
	refresh()

func _on_category(category: String) -> void:
	_category = category
	refresh()

func _select_policy(policy_id: StringName) -> void:
	if policy_id.is_empty() or _book.definition(policy_id) == null:
		return
	_selected_policy = policy_id
	if _tab in ["draft", "pending", "history"]:
		# 留在当前列表，仅切换右侧详情。
		refresh()
		return
	refresh()

# ---------------------------------------------------------------------------
# 测试与宿主查询辅助

func government_id() -> StringName:
	return _gov

func is_history_mode() -> bool:
	return _history_mode

func selected_policy() -> StringName:
	return _selected_policy

func scope_wells() -> Array[StringName]:
	return _scope_wells()

func draft_count(for_government: StringName = &"") -> int:
	var target := _gov if for_government.is_empty() else for_government
	return int((_drafts.get(String(target), {}) as Dictionary).size())

func select_tab(tab: String) -> void:
	_set_tab(tab)

func current_policy_ids() -> Array[StringName]:
	var rows: Array[StringName] = []
	for row in %PolicyList.get_children():
		if String(row.name).begins_with("Row_"):
			rows.append(StringName(String(row.name).substr(4)))
	return rows
