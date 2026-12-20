class_name ForgeCommerceDesk
extends PanelContainer

const ACTIVE := Color("#92cbb0")
const QUIET := Color("#9eb6b2")
const NOTICE := Color("#efbb69")
var _state: UniverseState
var _signed: Array = []
var _sign_sale := false

func _ready() -> void:
	%Expand.toggled.connect(_expanded)
	%Action.pressed.connect(_preview)
	%Cancel.pressed.connect(_cancel)
	%Confirm.pressed.connect(_settle)
	%Details.visible = %Expand.button_pressed

func _expanded(open: bool) -> void:
	%Details.visible = open
	if not open: _cancel()
	elif _state:
		bind(_state)

func bind(s: UniverseState) -> void:
	_state = s
	var pilot := s.forge_commerce
	var words := ["待收料","封存制造","成品待售"]
	%Expand.text = "赤铁矿业 · 私有批次     ｜     "+words[pilot.phase]
	if not %Details.visible: return
	for i in 3:
		var step := %Phases.get_child(i) as Label
		step.modulate = ACTIVE if i==pilot.phase else QUIET
	%Available.text = "%d Cr" % s.ledger.cash(ForgeCommerce.EARNED)
	%Stock.text = "%d 组" % pilot.owned_output
	%Batch.text = "#%03d" % (pilot.batch if pilot.phase!=ForgeCommerce.Phase.INPUTS else pilot.batch+1)
	%LastReceipt.visible = not pilot.last_sale.is_empty()
	if %LastReceipt.visible:
		%LastReceipt.text = "上一批实收 %d Cr · 地方税 %d Cr" % [pilot.last_sale.net,pilot.last_sale.tax]
	if not pilot.authorized(s):
		%Hint.text = "受原经营与产权限制：柜台暂停，已付款物资保持原登记，不移交。"
	elif pilot.phase==ForgeCommerce.Phase.PROCESSING:
		%Hint.text = "3 矿 / 1 电已付款封存，预计再过 %d 周期验收。" % maxi(0,pilot.due-s.clock.cycle)
	elif pilot.phase==ForgeCommerce.Phase.INPUTS:
		%Hint.text = "收购 3 组赤铁矿锭＋1 组聚变电池；首批用公司预算，后续只用实收。"
	else:
		%Hint.text = "整批 3 组民用零件。原料实付成本＋10% 定价，另计本地税；不占用公售库存。"
	%Action.visible = pilot.phase!=ForgeCommerce.Phase.PROCESSING and _signed.is_empty()
	var q := _current_quote()
	%Action.text = "查看成品购买单" if pilot.phase==ForgeCommerce.Phase.PRODUCT else "查看原料交货单"
	# An unpayable quote still shows the live availability/amount on the receipt.
	%Action.disabled = not q.has("receipt")
	%Block.visible = _signed.is_empty() and %Action.visible and not q.ok
	%Block.text = q.reason if not q.ok else ""
	if not _signed.is_empty() and q.get("signature",[])!=_signed:
		%Confirm.disabled = true
		%Block.visible = true
		%Block.text = "报价或状态已刷新，请取消后查看新单。"

func _current_quote() -> Dictionary:
	var pilot := _state.forge_commerce
	return pilot.product_quote(_state) if pilot.phase==ForgeCommerce.Phase.PRODUCT else pilot.input_quote(_state)

func _preview() -> void:
	if not _state: return
	var q := _current_quote()
	if not q.has("receipt"): return
	var r := q.receipt as RegionalSaleQuote
	_signed = q.signature.duplicate()
	_sign_sale = _state.forge_commerce.phase==ForgeCommerce.Phase.PRODUCT
	%Review.visible = true
	%Gross.text = "%d Cr" % r.gross
	%Tax.text = "%d Cr" % r.tax
	%Net.text = "%d Cr" % r.net
	%GrossLabel.text = "玩家支付" if _sign_sale else "企业支出"
	%NetLabel.text = "企业实收" if _sign_sale else "玩家实收"
	%Block.visible = not q.ok
	%Block.text = q.reason
	%Action.visible = false
	%Confirm.disabled = not q.ok
	%Feedback.visible = false
	if q.ok: %Confirm.grab_focus()
	else: %Cancel.grab_focus()

func _cancel() -> void:
	_signed.clear()
	%Review.visible = false
	%Confirm.disabled = true
	if _state and %Details.visible: bind(_state)

func _settle() -> void:
	if not _state or _signed.is_empty() or %Confirm.disabled: return
	var expected := _signed.duplicate()
	var sale := _sign_sale
	_cancel()
	var pilot := _state.forge_commerce
	var result := pilot.deliver_output(_state,expected) if sale else pilot.accept_inputs(_state,expected)
	%Feedback.text = result.reason
	%Feedback.visible = true
	%Feedback.modulate = ACTIVE if result.ok else NOTICE
	bind(_state)
