class_name EquityBrowser
extends VBoxContainer

const INK := Color("#ffe9bb")
const MINT := Color("#92cbb0")
const RED := Color("#ff806a")
var state: UniverseState
var subject: StringName = &"stlg"
@onready var chart: OwnershipChart = %Graph
@onready var detail: Label = %Details
@onready var account: Label = %Warning
@onready var venture: Label = %Assets
const DIRECTORY_PAGE := 8
var _history: Array[StringName] = []
@onready var _query: LineEdit = %Query
@onready var _results: ItemList = %Results
@onready var _directory: VBoxContainer = %Directory
var _matches: Array[StringName] = []
var _directory_page := 0
@onready var _dir_prev: Button = %DirPrev
@onready var _dir_next: Button = %DirNext
@onready var _dir_label: Label = %DirLabel
@onready var _back: Button = %Back
@onready var _prev: Button = %Prev
@onready var _next: Button = %Next
@onready var _index: Label = %Index
@onready var _mode: Button = %Mode
var _relation_page := 0
var _left: Dictionary = {}
var _right: Dictionary = {}
var _left_ids: Array = []
var _right_ids: Array = []
var _assets: Array = []
var _asset_page := 0
@onready var _asset_prev: Button = %AssetPrev
@onready var _asset_next: Button = %AssetNext
var _snapshot := -1
var _revealed := false

func _ready() -> void:
	_back.pressed.connect(_go_back)
	%Browse.pressed.connect(_toggle_directory)
	_mode.pressed.connect(_toggle_mode)
	_prev.pressed.connect(_turn.bind(-1))
	_next.pressed.connect(_turn.bind(1))
	_dir_prev.pressed.connect(_browse.bind(-1))
	_dir_next.pressed.connect(_browse.bind(1))
	_results.item_clicked.connect(_clicked)
	_results.item_activated.connect(_jump_result)
	chart.selected.connect(select_company)
	_asset_prev.pressed.connect(_show_assets.bind(-1))
	_asset_next.pressed.connect(_show_assets.bind(1))
	_query.text_changed.connect(func(_value: String) -> void: %Debounce.start())
	_query.text_submitted.connect(func(_value: String) -> void:
		%Debounce.stop()
		_search_entities()
	)
	%Debounce.timeout.connect(_search_entities)

func _toggle_directory() -> void:
	if _directory.visible:
		%Debounce.stop()
		_directory.hide()
	else:
		_search_entities()

func _search_entities() -> void:
	_directory.show()
	_matches = state.equity.directory(_query.text.strip_edges())
	_directory_page = 0
	_browse(0)

func _browse(step: int) -> void:
	var pages := maxi(1, ceili(float(_matches.size()) / DIRECTORY_PAGE))
	_directory_page = clampi(_directory_page + step, 0, pages - 1)
	_dir_prev.disabled = _directory_page == 0
	_dir_next.disabled = _directory_page + 1 == pages
	_dir_label.text = "匹配 %d 个主体   ·   %d / %d" % [_matches.size(), _directory_page + 1, pages]
	_results.clear()
	var first := _directory_page * DIRECTORY_PAGE
	for id in _matches.slice(first, first + DIRECTORY_PAGE):
		var label := "%s  %s" % [state.equity.title(id), StockExchange.SYMBOL.get(id,"")]
		_results.add_item(label)

func _clicked(index: int, _pos: Vector2, button: int) -> void:
	if button == MOUSE_BUTTON_LEFT:
		_jump_result(index)

func _jump_result(index: int) -> void:
	select_company(_matches[_directory_page * DIRECTORY_PAGE + index])

func _go_back() -> void:
	if not _history.is_empty():
		_focus(_history.pop_back())

func select_company(id: StringName) -> void:
	if not state.equity.visible(id):
		return
	if subject != id:
		_history.append(subject)
		if _history.size() > 64:
			_history.pop_front()
	_focus(id)

func _focus(id: StringName) -> void:
	subject = id
	%Debounce.stop()
	_directory.hide()
	_query.release_focus()
	_relation_page = 0
	_snapshot = -1
	refresh()

func _toggle_mode() -> void:
	chart.indirect = not chart.indirect
	_mode.text = "切换直接股东" if chart.indirect else "切换穿透股东"
	_relation_page = 0
	_snapshot = -1
	refresh()

func _turn(step: int) -> void:
	var pages := maxi(1, ceili(float(maxi(_left.size(), _right.size())) / OwnershipChart.PER_SIDE))
	_relation_page = clampi(_relation_page + step, 0, pages - 1)
	_index.text = "%d / %d" % [_relation_page + 1, pages]
	_prev.disabled = _relation_page == 0
	_next.disabled = _relation_page + 1 == pages
	var holders := {}
	var investments := {}
	var titles := {subject:state.equity.title(subject)}
	var blocked := {}
	var start := _relation_page * OwnershipChart.PER_SIDE
	for id in _left_ids.slice(start, start + OwnershipChart.PER_SIDE):
		holders[id] = _left[id]
	for id in _right_ids.slice(start, start + OwnershipChart.PER_SIDE):
		investments[id] = _right[id]
	for id in holders.keys() + investments.keys():
		titles[id] = state.equity.title(id)
		if not state.equity.visible(id):
			blocked[id] = true
	chart.set_relations(subject, holders, investments, titles, blocked, state.equity.exposure(subject).members,
		Vector2i(_left.size(), _right.size()), StockExchange.SYMBOL.get(subject, "当前主体"))

func refresh() -> void:
	var g := state.equity
	var view := g.exposure(subject)
	if _snapshot != g.revision or _revealed != g.revealed:
		_snapshot = g.revision
		_revealed = g.revealed
		_back.disabled = _history.is_empty()
		_left = g.shareholders(subject)
		for id in _left:
			_left[id] /= EquityGraph.TOTAL
		if chart.indirect:
			_left = view.weights
		_right = g.investments(subject)
		for id in _right:
			_right[id] /= EquityGraph.TOTAL
		_left_ids = _left.keys()
		_right_ids = _right.keys()
		_assets.clear()
		_asset_page = 0
		for key in g.operates:
			# 旧档可能残留退役站的经营键或旧运营方。只展示活资产，不修改旧权属/账单。
			var market: StationMarketState = state.markets.get(key)
			var ship: ConvoyState = state.economy.fleet.ships.get(key)
			if not market and not ship:
				continue
			var owner: StringName = market.company_id if market else ship.company
			if owner == subject or g.exposure(owner).weights.has(subject):
				_assets.append(key)
		_turn(0)
		if _directory.visible:
			_search_entities()
	var firm := g.companies.get(subject) as CompanyState
	detail.text = g.title(subject)
	if g.merged(subject):
		detail.text += "   /   已并入 %s" % g.title(g.survivor(subject))
	if firm != null:
		detail.text += "   /   实控人 %s   ·   已实现结算 %+d Cr" % [
			OrganizationAccess.controller_name(state,subject),firm.realized]
		detail.tooltip_text = "显示模拟经营的已结算记录，不是公司估值或合并财报。"
	else:
		detail.tooltip_text = ""
	account.text = "按不同路径汇总有效持股，最多穿透 6 层，遇环停止。" if chart.indirect else "左侧为直接股东，右侧为直接投资。点击任一已披露主体可继续追踪。"
	if not view.cycles.is_empty():
		var names := PackedStringArray()
		for id in view.paths[view.cycles[0]]:
			names.append(g.title(id))
		account.text = "循环持股警示  ·  " + " → ".join(names)
		if view.cycles.size() > 1:
			account.text += "    另有 %d 条回边" % (view.cycles.size() - 1)
	account.add_theme_color_override("font_color", RED if not view.cycles.is_empty() else MINT)
	_show_assets(0)

func _show_assets(step: int) -> void:
	var pages := maxi(1, ceili(float(_assets.size()) / 5))
	_asset_page = clampi(_asset_page + step, 0, pages - 1)
	_asset_prev.visible = pages > 1
	_asset_next.visible = pages > 1
	_asset_prev.disabled = _asset_page == 0
	_asset_next.disabled = _asset_page == pages - 1
	var assets := PackedStringArray()
	for key in _assets.slice(_asset_page * 5, _asset_page * 5 + 5):
		if state.markets.has(key):
			assets.append(state.markets[key].station_name)
		else:
			var c: ConvoyState = state.economy.fleet.ships.get(key)
			if c: assets.append(c.title + "    " + c.route(state))
	venture.text = "关联资产 %d/%d    " % [_asset_page + 1, pages] + ("\n".join(assets) if assets.size() else "暂无已披露资产")
	if not state.equity.revealed:
		venture.text += "\n隐藏代持档案可通过碎星海盗黑匣子或启明港酒馆解锁。"
