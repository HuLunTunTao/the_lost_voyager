extends VBoxContainer

signal navigate(app: StringName, subject: String, vessel: String, trip: int)
signal notice(message: String)

var state: UniverseState
var mode := ""
var selected := ""
var offset := 0
var filter := 0
var query := ""
var section := 0
var asset := ""
var trip_target := -1
var main: VBoxContainer
var feedback: Label
var search: LineEdit
var company_name: LineEdit
var capital: SpinBox
var picker: OptionButton
var _payout_choice := -1
var pending := false
var service: EnterpriseService
var _pending_refresh := false

var _confirmation: Callable
var _focus_before_confirmation: NodePath


func _ready() -> void:
	service = state.enterprise
	main = $Scroll/Rows
	search = $Header/Search
	search.text = query
	search.text_changed.connect(_filter)
	feedback = $Feedback
	$Confirm/Actions/Yes.pressed.connect(
		func() -> void:
			if pending and _confirmation.is_valid():
				_execute(_confirmation)
	)
	$Confirm/Actions/No.pressed.connect(cancel_pending)
	state.market_changed.connect(_queue)


func cancel_pending() -> void:
	pending = false
	_confirmation = Callable()
	_refresh()


func _refresh() -> void:
	_pending_refresh = false
	if not is_inside_tree() or pending:
		return
	var focus := get_viewport().gui_get_focus_owner()
	if focus is LineEdit and main.is_ancestor_of(focus):
		return
	var index := main.get_path_to(focus) if focus and main.is_ancestor_of(focus) else NodePath()
	$Confirm.hide()
	$Header.show()
	$Scroll.show()
	if feedback:
		feedback.show()
	_clear()
	_render()
	if (
		not _focus_before_confirmation.is_empty()
		and has_node(_focus_before_confirmation)
		and get_node(_focus_before_confirmation).is_visible_in_tree()
	):
		get_node(_focus_before_confirmation).grab_focus()
	elif not index.is_empty() and main.has_node(index):
		main.get_node(index).grab_focus()
	elif not get_viewport().gui_get_focus_owner() and is_visible_in_tree():
		for button in find_children("*", "Button", true, false):
			if button.is_visible_in_tree() and not button.disabled:
				button.grab_focus()
				break

	_focus_before_confirmation = NodePath()


func _render() -> void:
	pass


func _confirm(message: String, command: Callable, receipt: Dictionary = {}) -> void:
	pending = true
	_confirmation = command
	var origin := get_viewport().gui_get_focus_owner()
	if origin and is_ancestor_of(origin):
		_focus_before_confirmation = get_path_to(origin)
	$Scroll.hide()
	$Header.hide()
	$Poster.hide()
	if feedback:
		feedback.hide()
	$Confirm.show()
	_show_receipt(message, receipt)
	$Confirm/Actions/Yes.grab_focus()


func _show_receipt(message: String, receipt: Dictionary) -> void:
	var head := $Confirm/Head
	var kicker: Label = head.get_node("Kicker")
	var title: Label = head.get_node("Title")
	var lead: Label = head.get_node("Lead")
	var sheet: Control = $Confirm/Sheet
	kicker.text = str(receipt.get("kicker", ""))
	kicker.visible = not kicker.text.is_empty()
	kicker.add_theme_font_size_override("font_size", 24)
	title.text = message
	title.add_theme_font_size_override("font_size", 36 if not receipt.is_empty() else 24)
	lead.text = str(receipt.get("lead", ""))
	lead.visible = not lead.text.is_empty()
	lead.add_theme_font_size_override("font_size", 24)
	var rows: Array = receipt.get("rows", [])
	sheet.visible = not rows.is_empty()
	if sheet.visible:
		TabletReceipt.fill(sheet.get_node("Lines"), rows)


func _execute(command: Callable) -> void:
	if not is_visible_in_tree():
		return
	pending = false
	_confirmation = Callable()
	var result: Dictionary = command.call()
	feedback.text = result.reason
	notice.emit(result.reason)
	if result.ok and mode == "register":
		company_name.clear()
		capital.value = 0
		mode = "enterprise"
		_choose(result.id)
	else:
		_refresh()


func _note(parent: Control, value: String, pixels := 21) -> Label:
	var label := preload("res://scene/ui/component/tablet/app/info.tscn").instantiate() as Label
	label.text = value
	label.add_theme_font_size_override("font_size", maxi(12, int(round(float(pixels) / 12.0)) * 12))
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = SIZE_EXPAND_FILL
	parent.add_child(label)
	return label


func _row(parent: Control) -> HBoxContainer:
	var box := preload("res://scene/ui/component/tablet/app/row.tscn").instantiate() as HBoxContainer
	box.add_theme_constant_override("separation", 12)
	parent.add_child(box)
	return box


func _button(parent: Control, label: String, action: Callable) -> Button:
	var b := preload("res://scene/ui/component/tablet/app/action.tscn").instantiate() as Button
	b.name = label.validate_node_name()
	b.text = label
	b.custom_minimum_size.y = 44
	b.add_theme_font_size_override("font_size", 24)
	b.pressed.connect(action)
	parent.add_child(b)
	return b


func _number(parent: Control) -> SpinBox:
	var n := preload("res://scene/ui/component/tablet/app/amount.tscn").instantiate() as SpinBox
	n.max_value = 100000000
	n.custom_minimum_size.x = 220
	n.suffix = "Cr"
	parent.add_child(n)
	return n


func _queue() -> void:
	if is_visible_in_tree() and not _pending_refresh:
		_pending_refresh = true
		_refresh.call_deferred()


func clear_query() -> void:
	query = ""
	if search == null:
		return
	# 深链会先写入选中项，再清空残留搜索。不能让 text_changed 把选中项清掉。
	search.set_block_signals(true)
	search.text = ""
	search.set_block_signals(false)


func _filter(value: String) -> void:
	query = value
	offset = 0
	selected = ""
	_refresh()


func _group(value: int) -> void:
	filter = value
	_filter(query)


func _page(step: int) -> void:
	offset += step
	_refresh()


func _choose(key: String, tab: int = 0) -> void:
	if key != selected:
		feedback.text = ""
		_payout_choice = -1
	selected = key
	section = tab
	asset = ""
	trip_target = -1
	pending = false
	_refresh()


func _clear() -> void:
	for child in main.get_children():
		main.remove_child(child)
		child.queue_free()


func _jump(app: String, id: String = "", vessel: String = "", trip: int = -1) -> void:
	navigate.emit(app, id, vessel, trip)
