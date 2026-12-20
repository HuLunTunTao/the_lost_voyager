extends VBoxContainer

signal navigate(request: TabletOpenRequest)

const INFO := preload("res://scene/ui/component/tablet/app/info.tscn")
const ROW := preload("res://scene/ui/component/tablet/app/row.tscn")
const ACTION := preload("res://scene/ui/component/tablet/app/action.tscn")
const PIE := preload("res://scene/ui/component/tablet/app/governance/influence_pie.tscn")
const PAGE_SIZE := 8
const INK := Color("#e5eee9")
const GOLD := Color("#f0d490")
const MINT := Color("#89dfd0")
const PALE := Color("#b4ced6")
const MUTED := Color("#88a8b0")
const OUT := Color("#ffd180")
const CARD := Color("#122631")
const LINE := Color("#335462")
const PALETTE := [
	Color("#89dfd0"), Color("#f0d490"), Color("#8fb8f2"), Color("#e6a4d8"),
	Color("#a9d88a"), Color("#f0a878"), Color("#b6b8f0"), Color("#79c8c8"),
]

var state: UniverseState
var tab := 0
var org_id := ""
var tx_page := 0
var org_tx_page := 0
var _orgs: Array[Dictionary] = []
var _org: Dictionary = {}
var _source_map := {}
var _income_total := 0
var _income_selected: StringName = &""
var _pie_detail: Label
var _pending := false

func _ready() -> void:
	%PersonalTab.pressed.connect(_set_tab.bind(0))
	%OrgsTab.pressed.connect(_set_tab.bind(1))
	if state != null:
		state.market_changed.connect(_queue)
		state.well_changed.connect(_well_changed)
	_refresh()

func _well_changed(_well: StringName, flags: int) -> void:
	if flags & (UniverseState.Change.INFO | UniverseState.Change.OBJECTS):
		_queue()

func _queue() -> void:
	if is_visible_in_tree() and not _pending:
		_pending = true
		_refresh.call_deferred()

func refresh() -> void:
	if not is_inside_tree():
		return
	_refresh()

func open_organization(id: String) -> void:
	org_id = id
	tab = 1
	org_tx_page = 0
	if is_node_ready():
		%Scroll.scroll_vertical = 0
	_refresh()

func _set_tab(index: int) -> void:
	if tab == index:
		return
	tab = index
	%Scroll.scroll_vertical = 0
	_refresh()

func _refresh() -> void:
	_pending = false
	if state == null:
		return
	var keep_scroll: int = %Scroll.scroll_vertical
	var focus_key := _focus_key()
	for child in %Rows.get_children():
		%Rows.remove_child(child)
		child.queue_free()
	_pie_detail = null
	_orgs = FundsService.governed_organizations(state)
	%PersonalTab.theme_type_variation = &"Active" if tab == 0 else &""
	%OrgsTab.theme_type_variation = &"Active" if tab == 1 else &""
	%Subtitle.text = "可用余额 %s   ·   管辖组织 %d 个" % [
		TabletReceipt.credits(state.ledger.cash("player")), _orgs.size()]
	%Subtitle.tooltip_text = %Subtitle.text
	if tab == 0:
		_personal()
	else:
		_organizations()
	%Scroll.set_deferred("scroll_vertical", keep_scroll)
	_restore_focus(focus_key)


func _focus_key() -> String:
	if not is_inside_tree():
		return ""
	var focus := get_viewport().gui_get_focus_owner()
	if focus is Button and %Rows.is_ancestor_of(focus):
		return String(focus.name)
	return ""


func _restore_focus(key: String) -> void:
	if key.is_empty() or not is_visible_in_tree():
		return
	var fallback: Button = null
	for raw in %Rows.find_children("*", "Button", true, false):
		var button := raw as Button
		if button == null or not button.is_visible_in_tree() or button.disabled:
			continue
		if String(button.name) == key:
			button.grab_focus()
			return
		if fallback == null:
			fallback = button
	if fallback != null:
		fallback.grab_focus()

func _personal() -> void:
	var rows: VBoxContainer = %Rows
	var balance := state.ledger.cash("player")
	var journal := state.ledger.journal
	var sources := journal.income_sources("player")
	_income_total = journal.income_total("player")
	var outflow := journal.outflow_total("player")
	_source_map.clear()
	for source in sources:
		_source_map[str(source.reason)] = source

	var hero := _card(rows, Color("#4d7770"))
	var stats := HBoxContainer.new()
	stats.add_theme_constant_override("separation", 24)
	hero.add_child(stats)
	_stat(stats, "当前可用资金", TabletReceipt.credits(balance), GOLD)
	_stat(stats, "累计收入", TabletReceipt.credits(_income_total), MINT,
		"%d 类来源" % sources.size())
	_stat(stats, "累计支出", TabletReceipt.credits(outflow), OUT,
		"账本终身汇总")

	_section(rows, "收入来源与构成")
	var chart := _card(rows)
	var pie := PIE.instantiate() as InfluencePie
	pie.funds_mode = true
	pie.name = "IncomePie"
	chart.add_child(pie)
	_pie_detail = _label(chart, "点击或悬停色块可查看单项收入的金额与占比。", MUTED, 18)
	pie.sample_changed.connect(_on_income_sample)
	pie.selection_changed.connect(_on_income_selected)
	pie.bind(_pie_entries(sources), _income_selected)

	if sources.is_empty():
		_income_selected = &""
		_label(_card(rows), "暂无收入记录。", MUTED, 20)
	else:
		var list := _card(rows)
		for source in sources:
			_income_row(list, source)

	_section(rows, "个人交易记录")
	var history := journal.history("player")
	var pages := maxi(1, ceili(history.size() / float(PAGE_SIZE)))
	tx_page = clampi(tx_page, 0, pages - 1)
	_pager(rows, history.size(), tx_page, "个人流水", _step_tx)
	var shown := 0
	for raw in history.slice(tx_page * PAGE_SIZE, (tx_page + 1) * PAGE_SIZE):
		_personal_trade(rows, raw)
		shown += 1
	if shown == 0:
		_label(_card(rows), "暂无个人交易记录。", MUTED, 20)

func _organizations() -> void:
	var rows: VBoxContainer = %Rows
	if _orgs.is_empty():
		var card := _card(rows)
		_label(card, "尚未管辖政府或企业。", GOLD, 24)
		_label(card, "登记企业、担任经理或政府首脑后，组织的资金与署名交易会在这里显示。", PALE, 20)
		return
	var found := false
	for org in _orgs:
		if str(org.id) == org_id:
			_org = org
			found = true
			break
	if not found:
		_org = _orgs[0]
		org_id = str(_org.id)
		org_tx_page = 0
	var picker_line := _row(rows)
	_label(picker_line, "管辖组织", MUTED, 18)
	var picker := OptionButton.new()
	picker.name = "OrgPicker"
	picker.size_flags_horizontal = SIZE_EXPAND_FILL
	picker.add_theme_font_size_override("font_size", 20)
	for i in _orgs.size():
		var item: Dictionary = _orgs[i]
		picker.add_item("%s  ·  %s  ·  %s" % [
			str(item.title), str(item.role), TabletReceipt.credits(int(item.balance))])
		picker.set_item_metadata(i, str(item.id))
		if str(item.id) == org_id:
			picker.select(i)
	picker.item_selected.connect(_select_org)
	picker_line.add_child(picker)

	var summary := _card(rows, Color("#4d7770"))
	var head := _row(summary)
	var identity := VBoxContainer.new()
	identity.size_flags_horizontal = SIZE_EXPAND_FILL
	identity.add_theme_constant_override("separation", 4)
	head.add_child(identity)
	_label(identity, str(_org.title), INK, 30)
	_label(identity, "%s  ·  %s" % [str(_org.kind_label), str(_org.role)], MINT, 18)
	var total := VBoxContainer.new()
	total.add_theme_constant_override("separation", 4)
	head.add_child(total)
	_label(total, "组织资金合计", MUTED, 18)
	var total_label := _label(total, TabletReceipt.credits(int(_org.balance)), GOLD, 30)
	total_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var accounts := FundsService.organization_accounts(state, _org)
	_label(summary, "账户构成  ·  共 %d 个账户" % accounts.size(), PALE, 18)
	for account in accounts:
		var line := _row(summary)
		var name_label := _label(line, str(account.title), INK, 20)
		name_label.size_flags_horizontal = SIZE_EXPAND_FILL
		name_label.tooltip_text = str(account.id)
		var value_label := _label(line, TabletReceipt.credits(int(account.balance)), GOLD, 22)
		value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT

	_section(rows, "组织交易记录")
	var history := FundsService.organization_history(state, _org)
	var pages := maxi(1, ceili(history.size() / float(PAGE_SIZE)))
	org_tx_page = clampi(org_tx_page, 0, pages - 1)
	_pager(rows, history.size(), org_tx_page, "组织流水", _step_org_tx)
	var shown := 0
	for raw in history.slice(org_tx_page * PAGE_SIZE, (org_tx_page + 1) * PAGE_SIZE):
		_org_trade(rows, raw)
		shown += 1
	if shown == 0:
		_label(_card(rows), "该组织暂无资金交易记录。", MUTED, 20)

func _select_org(index: int) -> void:
	if index < 0 or index >= _orgs.size():
		return
	var next := str(_orgs[index].id)
	if next == org_id:
		return
	org_id = next
	org_tx_page = 0
	%Scroll.scroll_vertical = 0
	_refresh()

func _step_tx(delta: int) -> void:
	var total := state.ledger.journal.history("player").size()
	var pages := maxi(1, ceili(total / float(PAGE_SIZE)))
	tx_page = clampi(tx_page + delta, 0, pages - 1)
	%Scroll.scroll_vertical = 0
	_refresh()

func _step_org_tx(delta: int) -> void:
	if _org.is_empty():
		return
	var total := FundsService.organization_history(state, _org).size()
	var pages := maxi(1, ceili(total / float(PAGE_SIZE)))
	org_tx_page = clampi(org_tx_page + delta, 0, pages - 1)
	%Scroll.scroll_vertical = 0
	_refresh()

func _pie_entries(sources: Array) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var other := 0
	for i in sources.size():
		var source: Dictionary = sources[i]
		if i < 5:
			entries.append({
				"id": str(source.reason),
				"label": str(source.reason),
				"value": int(source.amount),
				"color": PALETTE[i % PALETTE.size()],
			})
		else:
			other += int(source.amount)
	if other > 0:
		entries.append({
			"id": "其他",
			"label": "其他收入",
			"value": other,
			"color": PALETTE[5 % PALETTE.size()],
		})
	return entries

func _on_income_selected(id: StringName) -> void:
	_income_selected = id


func _on_income_sample(entry: Dictionary) -> void:
	if not is_instance_valid(_pie_detail):
		return
	if entry.is_empty():
		_income_selected = &""
		_pie_detail.text = "点击或悬停色块可查看单项收入的金额与占比。"
		return
	var id := str(entry.get("id", ""))
	var amount := int(entry.get("value", 0))
	var percent := 100.0 * float(amount) / float(maxi(1, _income_total))
	if id == "其他":
		_pie_detail.text = "%s  ·  %s  ·  %.1f%%" % [
			str(entry.get("label", "其他收入")), TabletReceipt.credits(amount), percent]
	else:
		var source: Dictionary = _source_map.get(id, {})
		_pie_detail.text = "%s  ·  %s  ·  %.1f%%  ·  入账 %d 笔  ·  最近 %s" % [
			id, TabletReceipt.credits(amount), percent,
			int(source.get("in_count", 0)),
			GameCalendar.short_label(int(source.get("last_cycle", 0)))]

func _income_row(parent: VBoxContainer, source: Dictionary) -> void:
	var line := _row(parent)
	var reason := _label(line, str(source.reason), INK, 21)
	reason.size_flags_horizontal = SIZE_EXPAND_FILL
	var amount := _label(line, TabletReceipt.credits(int(source.amount)), GOLD, 22)
	amount.custom_minimum_size.x = 150
	amount.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var percent := 100.0 * float(source.amount) / float(maxi(1, _income_total))
	var share := _label(line, "%.1f%%" % percent, MINT, 20)
	share.custom_minimum_size.x = 82
	share.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var detail := "入账 %d 笔  ·  最近 %s" % [
		int(source.get("in_count", 0)), GameCalendar.short_label(int(source.get("last_cycle", 0)))]
	if int(source.get("out", 0)) > 0:
		detail += "  ·  支出 %s" % TabletReceipt.credits(int(source.out))
	_label(parent, detail, MUTED, 16)

func _personal_trade(parent: VBoxContainer, raw: Dictionary) -> void:
	var row: Dictionary = raw
	var incoming: bool = int(row.delta) > 0
	var card := _card(parent, Color("#3c6268") if incoming else Color("#665744"))
	var line := _row(card)
	var cycle := _label(line, GameCalendar.short_label(int(row.cycle)), MUTED, 18)
	cycle.custom_minimum_size.x = 82
	var reason := _label(line, str(row.reason), INK, 21)
	reason.size_flags_horizontal = SIZE_EXPAND_FILL
	var amount := _label(line, ("+" if incoming else "-") + TabletReceipt.credits(absi(int(row.delta))),
		MINT if incoming else OUT, 24)
	amount.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var counterparty := str(row.src) if incoming else str(row.dst)
	var facts := "对手方  %s  ·  余额 %s" % [
		FundsService.account_title(state, counterparty), TabletReceipt.credits(int(row.balance))]
	if not str(row.ref).is_empty():
		facts += "  ·  凭证 " + str(row.ref)
	_label(card, facts, PALE, 18)
	var actor := str(row.get("actor", ""))
	if actor.is_empty():
		_label(card, "决策记录  ·  系统自动结算", MUTED, 16)
	else:
		_label(card, "决策记录  ·  %s  ·  时任 %s  ·  %s" % [
			str(row.actor_name), str(row.actor_title), str(row.decision)], MUTED, 16)

func _org_trade(parent: VBoxContainer, raw: Dictionary) -> void:
	var row: Dictionary = raw
	var accounts: Array = _org.get("accounts", [])
	var src := str(row.src)
	var dst := str(row.dst)
	var internal := accounts.has(src) and accounts.has(dst)
	var incoming := accounts.has(dst) and not internal
	var outgoing := accounts.has(src) and not internal
	var tone := PALE
	var sign_text := ""
	if incoming:
		tone = MINT
		sign_text = "+"
	elif outgoing:
		tone = OUT
		sign_text = "-"
	var card := _card(parent, Color("#3c6268") if incoming else Color("#665744") if outgoing else LINE)
	var line := _row(card)
	var cycle := _label(line, GameCalendar.short_label(int(row.cycle)), MUTED, 18)
	cycle.custom_minimum_size.x = 82
	var reason := _label(line, str(row.reason), INK, 21)
	reason.size_flags_horizontal = SIZE_EXPAND_FILL
	var amount := _label(line, sign_text + TabletReceipt.credits(int(row.amount)), tone, 24)
	amount.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var route := "%s  →  %s" % [
		FundsService.account_title(state, src), FundsService.account_title(state, dst)]
	if internal:
		route += "  ·  组织内部划转"
	if not str(row.ref).is_empty():
		route += "  ·  凭证 " + str(row.ref)
	_label(card, route, PALE, 18)
	var actor := str(row.get("actor", ""))
	if actor.is_empty():
		_label(card, "决策记录  ·  系统自动结算", MUTED, 18)
		return
	var attribution := _row(card)
	var decision := _label(attribution, "决策人  %s  ·  时任职务 %s  ·  %s" % [
		str(row.actor_name), str(row.actor_title), str(row.decision)], GOLD, 18)
	decision.size_flags_horizontal = SIZE_EXPAND_FILL
	if not PersonDirectory.visible_person(state,actor): return
	var jump := _button(attribution, "社交档案 · %s" % str(row.actor_name), _open_person.bind(actor))
	jump.tooltip_text = "在社交 app 查看 %s 的人物详情" % str(row.actor_name)

func _open_person(actor: String) -> void:
	if not PersonDirectory.visible_person(state,actor):
		return
	navigate.emit(TabletOpenRequest.new(&"social", &"link", actor))

func _stat(parent: HBoxContainer, title: String, value: String, color: Color, note: String = "") -> void:
	var box := VBoxContainer.new()
	box.size_flags_horizontal = SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 4)
	parent.add_child(box)
	_label(box, title, MUTED, 18)
	_label(box, value, color, 30)
	if not note.is_empty():
		_label(box, note, PALE, 16)

func _pager(parent: VBoxContainer, total: int, page: int, label: String, step: Callable) -> void:
	var pages := maxi(1, ceili(total / float(PAGE_SIZE)))
	page = clampi(page, 0, pages - 1)
	var line := _row(parent)
	var prev := _button(line, "上一页", step.bind(-1))
	prev.disabled = page <= 0
	var count := _label(line, "%s  %d / %d  ·  共 %d 条" % [label, page + 1, pages, total], PALE, 18)
	count.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	count.size_flags_horizontal = SIZE_EXPAND_FILL
	var next := _button(line, "下一页", step.bind(1))
	next.disabled = page >= pages - 1

func _section(parent: VBoxContainer, title: String) -> void:
	_label(parent, title, GOLD, 21)

func _card(parent: VBoxContainer, accent: Color = LINE) -> VBoxContainer:
	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = CARD
	style.border_color = accent
	style.border_width_left = 3
	style.border_width_bottom = 1
	style.set_content_margin_all(12.0)
	panel.add_theme_stylebox_override("panel", style)
	parent.add_child(panel)
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation", 8)
	panel.add_child(stack)
	return stack

func _row(parent: Control) -> HBoxContainer:
	var box := ROW.instantiate() as HBoxContainer
	parent.add_child(box)
	return box

func _button(parent: Control, title: String, action: Callable) -> Button:
	var button := ACTION.instantiate() as Button
	button.name = title.validate_node_name()
	button.text = title
	button.add_theme_font_size_override("font_size", 20)
	button.pressed.connect(action)
	parent.add_child(button)
	return button

func _label(parent: Control, text: String, color: Color = PALE, pixels: int = 18) -> Label:
	var label := INFO.instantiate() as Label
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = SIZE_EXPAND_FILL
	label.add_theme_color_override("font_color", color)
	label.add_theme_font_size_override("font_size", pixels)
	parent.add_child(label)
	return label
