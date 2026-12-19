class_name RpgAccountLedgerView
extends VBoxContainer

## 有界调试视图：一次最多 20 个账户、20 条同账户流水。
const PAGE_SIZE := 20
var original: UniverseState
var world: UniverseState
var account_id := "player"
var account_page := 0
var entry_page := 0
var filter := ""
var locked := false
var picker: OptionButton
var account_count: Label
var ledger_count: Label
var prev_account: Button
var next_account: Button
var prev_ledger: Button
var next_ledger: Button
var entries: VBoxContainer
var about: Label

func _ready() -> void:
	world = original
	var tools := _row()
	_button(tools, "刷新正式会话", _use_original)
	_button(tools, "隔离新局 · 快进 20 周期", _use_isolated)
	about = _label(self)
	var search := LineEdit.new()
	search.placeholder_text = "筛选账户名称或 ID"
	add_child(search)
	search.text_changed.connect(_filter)
	var accounts := _row()
	prev_account = _button(accounts, "上一组账户", _account_step.bind(-1))
	picker = OptionButton.new()
	accounts.add_child(picker)
	picker.size_flags_horizontal = SIZE_EXPAND_FILL
	picker.item_selected.connect(_pick)
	next_account = _button(accounts, "下一组账户", _account_step.bind(1))
	account_count = _label(self)
	var nav := _row()
	prev_ledger = _button(nav, "上一页流水", _entry_step.bind(-1))
	ledger_count = _label(nav)
	ledger_count.size_flags_horizontal = SIZE_EXPAND_FILL
	next_ledger = _button(nav, "下一页流水", _entry_step.bind(1))
	entries = VBoxContainer.new()
	add_child(entries)
	visibility_changed.connect(_show)
	_show()

func _row() -> HBoxContainer:
	var row := HBoxContainer.new()
	add_child(row)
	return row

func _button(parent: Control, title: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = title
	parent.add_child(button)
	button.pressed.connect(action)
	return button

func _label(parent: Control) -> Label:
	var label := Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(label)
	return label

func _use_original() -> void:
	world = original
	_refresh()

func _use_isolated() -> void:
	world = UniverseState.create_new()
	world.advance_time(240.0)
	_refresh()

func _show() -> void:
	if is_visible_in_tree():
		_refresh()

func _filter(value: String) -> void:
	filter = value.strip_edges()
	account_page = 0
	account_id = ""
	entry_page = 0
	_refresh()

func _account_step(delta: int) -> void:
	account_page += delta
	account_id = ""
	entry_page = 0
	_refresh()

func _entry_step(delta: int) -> void:
	entry_page += delta
	_refresh_entries()

func _pick(index: int) -> void:
	if locked:
		return
	account_id = picker.get_item_metadata(index)
	entry_page = 0
	_refresh_entries()

func _refresh() -> void:
	if world == null or not is_visible_in_tree():
		return
	var ids: Array = world.ledger.balances.keys()
	if not filter.is_empty():
		ids = ids.filter(func(key): return (str(key) + world.equity.title(key)).containsn(filter))
	ids.sort()
	about.text = "%s · T+%d · 最新 100 条/账户" % ["隔离新局" if world != original else "正式会话", world.clock.cycle]
	locked = true
	picker.clear()
	var pages := maxi(1, ceili(ids.size() / float(PAGE_SIZE)))
	account_page = clampi(account_page, 0, pages - 1)
	prev_account.disabled = account_page == 0
	next_account.disabled = account_page >= pages - 1
	account_count.text = "账户 %d · %d/%d" % [ids.size(), account_page + 1, pages]
	for id in ids.slice(account_page * PAGE_SIZE, (account_page + 1) * PAGE_SIZE):
		picker.add_item(world.equity.title(id) + " · " + str(id))
		picker.set_item_metadata(picker.item_count - 1, id)
		if id == account_id:
			picker.select(picker.item_count - 1)
	if picker.item_count > 0:
		account_id = picker.get_item_metadata(picker.selected)
	else:
		account_id = ""
	locked = false
	_refresh_entries()

func _refresh_entries() -> void:
	for child in entries.get_children():
		entries.remove_child(child)
		child.queue_free()
	var total: int = world.ledger.history.get(account_id, []).size()
	var pages := maxi(1, ceili(total / float(PAGE_SIZE)))
	entry_page = clampi(entry_page, 0, pages - 1)
	prev_ledger.disabled = entry_page == 0
	next_ledger.disabled = entry_page >= pages - 1
	var name_text := world.equity.title(account_id)
	ledger_count.text = "%s · %d Cr · %d 条，%d/%d" % [name_text, world.ledger.cash(account_id), total, entry_page + 1, pages]
	var person: PersonState = world.people.get(account_id)
	if person != null:
		_label(entries).text = "%s · %s · %s · %s" % [
			person.title, person.job, person.employer, person.decisions.slice(0, 1)]
	for entry in world.ledger.page(account_id, entry_page):
		var balance: int = entry.after[0 if entry.src == account_id else 1]
		_label(entries).text = "#%d T%d %s → %s %d Cr · %s · %s · 余额 %d Cr" % [
			entry.seq, entry.cycle, entry.src, entry.dst, entry.amount, entry.reason, entry.ref, balance]
