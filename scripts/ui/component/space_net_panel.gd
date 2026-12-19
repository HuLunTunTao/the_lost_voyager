class_name SpaceNetPanel
extends SpaceNetPage

signal manage_requested(id: StringName)
signal changed(message: String)
@onready var exchange: ExchangePage = %Exchange
@onready var eye: EquityBrowser = %Eye
@onready var market: CommodityPage = %Market
@onready var buttons: Array[Button] = [%ExchangeTab, %EyeTab, %MarketTab]

func _ready() -> void:
	exchange.state = state
	$Tabs/Manage.pressed.connect(func() -> void: manage_requested.emit(eye.subject))
	eye.state = state
	market.setup(state)
	exchange.inspect.connect(_inspect)
	exchange.changed.connect(func(message: String) -> void:
		_refresh_ticker()
		changed.emit(message)
	)
	for i in buttons.size():
		buttons[i].pressed.connect(select_tab.bind(i))
	state.market_changed.connect(refresh, CONNECT_DEFERRED)
	select_tab(state.net_tab)

func select_tab(index: int) -> void:
	state.net_tab = index
	for i in buttons.size():
		buttons[i].theme_type_variation = &"Active" if i == index else &"Dock"
		page.get_child(i).visible = i == index
	buttons[index].grab_focus()
	scroller.scroll_vertical = 0
	refresh()

func _inspect(id: StringName) -> void:
	select_tab(1)
	select_company(id)

func select_company(id: StringName) -> void:
	eye.select_company(id)
	refresh()

func select_stock(id: StringName) -> void:
	exchange.select_stock(id)

func _refresh_ticker() -> void:
	%Ticker.text = "SPACE NET   /   星历 %s     STLG  %d   ·   QCOM  %d      可用余额  %d Cr" % [
		GameCalendar.short_label(state.economy.cycle), state.exchange.prices.stlg, state.exchange.prices.qiming_commerce, state.credits]

func refresh() -> void:
	if is_visible_in_tree() and not is_queued_for_deletion():
		$Tabs/Manage.visible = state.net_tab == 1 and state.enterprise.authorized(state,eye.subject)
		_refresh_ticker()
		match state.net_tab:
			0: exchange.refresh()
			1: eye.refresh()
			2: market.refresh()
