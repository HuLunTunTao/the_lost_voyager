class_name ExchangePage
extends VBoxContainer

const INK := Color("#ffe9bb")
const MINT := Color("#92cbb0")
const RED := Color("#ff806a")
var state: UniverseState

signal inspect(id: StringName)
signal changed(message: String)
const ORDERS := {"buy":"买入", "sell":"卖出", "short":"做空", "cover":"平空"}
var ticker: StringName = &"stlg"
var _shown: StringName
var _cycle := -1
@onready var chart: CandlestickChart = %Candles
@onready var price: Label = %Price
@onready var status: Label = %Status
@onready var account: Label = %Account
@onready var quantity: SpinBox = %Quantity
@onready var estimate: Label = %Estimate
@onready var venture: Label = %Venture
@onready var ledger: Label = %Ledger

func _ready() -> void:
	%Expand.toggled.connect(_expand)
	%Stocks.clear()
	for id in StockExchange.BASE:
		%Stocks.add_item("%s   %s" % [StockExchange.SYMBOL[id], EquityGraph.NAMES[id]])
	%Stocks.item_selected.connect(func(index: int) -> void: select_stock(StockExchange.BASE.keys()[index]))
	%Inspect.pressed.connect(func() -> void: inspect.emit(ticker))
	quantity.value_changed.connect(_estimate)
	%Buy.pressed.connect(_trade.bind(&"buy"))
	%Sell.pressed.connect(_trade.bind(&"sell"))
	%Short.pressed.connect(_trade.bind(&"short"))
	%Cover.pressed.connect(_trade.bind(&"cover"))
	%Invest.pressed.connect(_venture.bind(0))
	%Half.pressed.connect(_venture.bind(1))
	%Exit.pressed.connect(_venture.bind(2))
	%Register.pressed.connect(func() -> void: inspect.emit(&"startup"))

func _expand(expanded: bool) -> void:
	%Expand.text = "恢复交易布局" if expanded else "展开行情"
	$Columns/Order.visible = not expanded
	$Startup.visible = not expanded
	$History.visible = not expanded
	chart.custom_minimum_size.y = 550 if expanded else 320

func select_stock(id: StringName) -> void:
	if StockExchange.BASE.has(id):
		ticker = id
		%Stocks.select(StockExchange.BASE.keys().find(id))
		refresh()

func _sync_chart() -> void:
	var ex := state.exchange
	var cycle := state.clock.cycle
	var history: Array = ex.history[ticker]
	var current: Dictionary = ex.current[ticker]
	if _shown != ticker or _cycle != cycle:
		# 行情源只保留最近 120 根。跨周期按全局序号保留历史视口。
		chart.set_bars(history + [current], cycle - history.size() + 1, _shown == ticker)
		_shown = ticker
		_cycle = cycle
	else:
		chart.update_last(current)

func _estimate(_value: float = 0) -> void:
	var rows := PackedStringArray()
	for action in ORDERS:
		var quote := state.exchange.preview_order(state, ticker, action, int(quantity.value))
		rows.append("%s：%s" % [ORDERS[action], str(quote.error) if quote.has("error") else _settlement_text(quote,true)])
	estimate.text = "\n".join(rows)


func _settlement_text(quote: Dictionary, preview := false) -> String:
	var text := "%s %+d Cr · 手续费 %d" % ["预计现金变动" if preview else "现金实记",quote.cash,quote.fee]
	if quote.fee != quote.nominal_fee:
		text += "/%d（实收/名义）" % quote.nominal_fee
	if quote.action==&"short":
		return text + " · 冻结 %d" % quote.locked
	if quote.action==&"cover":
		text += " · 解冻 %d" % quote.released
	if quote.action in [&"sell",&"cover"]:
		# Both close directions retain the gross price spread before fees.
		if not quote.has("realized"):
			return text + " · 原价差资料不可用"
		var prefix := "预计价差" if preview else "已成交价差"
		text += " · %s（未扣手续费）%+d" % [prefix,int(quote.realized)]
		if quote.has("basis"): text += " · 分摊开仓额 %d Cr" % int(quote.basis)
		if quote.action==&"cover" and quote.shortfall>0:
			text += " · 不追缴 %d" % quote.shortfall
	return text


func _trade(action: StringName) -> void:
	if quantity.get_line_edit().has_focus():
		quantity.apply()
	_result(state.exchange.order(state, ticker, action, int(quantity.value)))

func _venture(action: int) -> void:
	_result(state.venture.invest(state) if action == 0 else state.venture.sell(state, action == 2))

func _result(msg: String) -> void:
	status.text = msg
	changed.emit(msg)
	refresh()

func _signal_label(bar: Dictionary, history: Array) -> void:
	var event: String = bar.event
	var number: int = state.clock.cycle+1
	if event.is_empty():
		for index in range(history.size()-1,-1,-1):
			var marked: String = history[index].event
			if marked.is_empty(): continue
			event = marked
			number = state.clock.cycle-history.size()+1+index
			break
	%Signal.text = "保留行情中暂无标记事件" if event.is_empty() else "最近行情事件 · K%d：%s" % [number,event]


func refresh() -> void:
	var ex := state.exchange
	var bar: Dictionary = ex.current[ticker]
	var history: Array = ex.history[ticker]
	var reference: int = bar.open if history.is_empty() else history.back().open
	var move := (float(bar.close) / reference - 1.0) * 100
	price.text = "%s    %d Cr / 股" % [StockExchange.SYMBOL[ticker],bar.close]
	price.add_theme_color_override("font_color", MINT if move >= 0 else RED)
	%QuoteTiming.text = "模拟交易所报价  ·  星历 %s" % GameCalendar.short_label(state.clock.cycle)
	var listed := state.equity.owners.has(ticker)
	for button: Button in [%Buy,%Sell,%Short,%Cover]:
		button.disabled = not listed
	if not listed:
		%QuoteTiming.text = "已退市  ·  被吸收合并，不再交易"
	var anchor := "开局参考价" if history.is_empty() else "相对上根 K 线开价"
	%QuoteMove.text = "%s %d Cr / 股  ·  %+.2f%%" % [anchor,reference,move]
	if not listed:
		%QuoteMove.text = "最后参考价 %d Cr / 股  ·  历史行情只读" % bar.close
	_signal_label(bar,history)
	_sync_chart()
	(%OperatingFacts as OperatingFacts).bind(state,ticker)
	account.text = "可用 %d Cr  ·  未持仓" % state.credits
	if ex.positions.has(ticker):
		var pos: Dictionary = ex.positions[ticker]
		account.text = "可用 %d Cr  ·  %s %d 股  ·  均价 %.2f\n浮盈亏 %+d Cr" % [
			state.credits,"空头" if pos.short else "多头", pos.qty, float(pos.cost)/pos.qty, ex.pnl(ticker)]
		if pos.short:
			account.text += "  ·  冻结 %d  ·  保证金率 %.1f%%" % [pos.margin, 100.0*(pos.margin + ex.pnl(ticker))/(pos.qty*bar.close)]
	_estimate()
	var v := state.venture
	venture.text = "到启明港找星见，交付 4 组聚变电池可获得 5% 原始股。"
	%Invest.disabled = not v.active or v.invested or v.series_a or state.credits < 500
	for button: Button in [%Half, %Exit]:
		button.disabled = not v.series_a or not state.equity.owners.startup.has("player")
	if v.active:
		var trial: ConvoyState = state.economy.fleet.ships.trial
		venture.text = "%s  ·  融资参考 %d Cr  ·  持股 %.3f%%  ·  已结算 %d 航次\n%s  /  %s" % [
			"A 轮 · 可转让老股" if v.series_a else "种子轮 · 3 次试航后融资", v.valuation,
			float(state.equity.owners.startup.get("player",0))/100, v.trials, trial.title, trial.route(state)]
	var rows := PackedStringArray()
	for t in ex.trades.slice(0, 12):
		var label: String = "强平" if t.liquidation else ORDERS[t.action]
		rows.append("%s   %s %d 股 × %d Cr · %s" % [StockExchange.SYMBOL[t.id], label, t.qty, t.price, _settlement_text(t)])
	ledger.text = "\n".join(rows) if rows.size() else "暂无成交"
