class_name EnterpriseRegistration
extends ScrollContainer

signal preview_requested(title: String, contribution: int, rows: Array)

@onready var company: LineEdit = %Company
@onready var capital: SpinBox = %Capital
var _state: UniverseState
var _preset := 0


func setup(state: UniverseState) -> void:
	_state = state
	if is_node_ready(): refresh()


func _ready() -> void:
	capital.max_value = AccountLedger.LIMIT
	capital.value_changed.connect(func(_value: float) -> void: refresh())
	company.text_changed.connect(func(_text: String) -> void: refresh())
	%Preset.pressed.connect(_suggest_name)
	%Keys.pressed.connect(func() -> void: %Keyboard.visible = not %Keyboard.visible)
	%Preview.pressed.connect(_preview)
	for ch in "星海航运远征贸易曙光工业ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789←":
		var key := Button.new()
		key.text = ch
		key.pressed.connect(_type.bind(ch))
		%Keyboard.add_child(key)
	resized.connect(_layout)
	_layout()
	refresh()


func _layout() -> void:
	%Keyboard.columns = clampi(floori((size.x - 52.0) / 43.0),3,12)


func _suggest_name() -> void:
	const NAMES := ["星海航运","远征贸易","曙光工业"]
	company.text = NAMES[_preset % NAMES.size()] + str(floori(float(_preset) / NAMES.size()) + 1)
	_preset += 1
	refresh()


func _type(ch: String) -> void:
	company.text = company.text.left(-1) if ch == "←" else (company.text + ch).left(24)
	refresh()


func _preview() -> void:
	# Only parse a live edit. The committed SpinBox value remains the
	# authority after focus moves; its display can update on the next frame.
	if capital.get_line_edit().has_focus(): capital.apply()
	var draft := _draft()
	_show_draft(draft)
	if not %Preview.disabled: preview_requested.emit(draft.title,draft.capital,draft.rows)


func _draft() -> Dictionary:
	var contribution := int(capital.value)
	var balance := _state.ledger.cash("player") if _state else 0
	var after := balance - EnterpriseService.FEE - contribution
	var rows: Array = [
		{"label": "本次支出", "value": TabletReceipt.credits(EnterpriseService.FEE + contribution), "tone": "out", "hero": true},
		{"label": "登记费", "detail": "星际管理局", "value": TabletReceipt.credits(EnterpriseService.FEE)},
		{"label": "创始注资", "detail": "进入企业账户", "value": TabletReceipt.credits(contribution)},
	]
	if _state:
		rows.append({
			"rule": true,
			"label": "个人余额",
			"value": "%s → %s" % [TabletReceipt.credits(balance), TabletReceipt.credits(after) if after >= 0 else "不足"],
			"tone": "bad" if after < 0 else "",
		})
		rows.append({"label": "企业开立", "value": TabletReceipt.credits(contribution), "tone": "in"})
	return {"title":company.text.strip_edges(),"capital":contribution,"after":after,"rows":rows}


func refresh() -> void:
	if is_node_ready(): _show_draft(_draft())


func _show_draft(draft: Dictionary) -> void:
	TabletReceipt.fill(%LedgerLines, draft.rows)
	var after: int = draft.after
	if not _state:
		%Preview.disabled = true
		return
	if after < 0:
		%Status.text = "余额不足：还需 %d Cr（登记费和注资均由个人账户支付）。" % -after
	elif draft.title.is_empty():
		%Status.text = "请填写企业名称。"
	else:
		%Status.text = "下一步只预览。确认登记前不会扣款。"
	%Status.add_theme_color_override("font_color", Color("#ff9b83") if after < 0 else Color("#a6c3c6"))
	%Preview.disabled = after < 0 or draft.title.is_empty()
