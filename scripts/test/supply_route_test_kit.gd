extends "res://scripts/test/governance_test_kit.gd"

## 供应路线系列共享的场景流程夹具：常量与跨分支复用的辅助。
## 具体用例的 _run、阶段函数与断言留在各自脚本。

const YARD := CivilianSupply.YARD
const FORGE := CivilianSupply.PLANT
const MINE := CivilianSupply.MINE
const REFINERY := CivilianRefinery.DEST
const GASPORT := CivilianRefinery.SOURCE
const POWERPORT := CivilianSupply.POWER_PORT
const ORE := CivilianSupply.ORE
const GAS := CivilianRefinery.FEED
const CELL := CivilianSupply.POWER
const PART := CivilianSupply.COMPONENT
const COMPANY := "往潮民用运务"
const PENDING := "user://voyager_route_in_build.sav"
const SETTLED := "user://voyager_route_completed.sav"
const UNINTERRUPTED := "user://voyager_route_uninterrupted.json"

func _xingjian() -> bool:
	var station := current_scene as StationInterior
	if not station: return false
	station._open_xingjian_dialogue()
	await _frames()
	var dialog := station._active_modal as DialoguePanel
	if not dialog or dialog._choices_box.get_child_count()<1: return false
	var first := dialog._choices_box.get_child(0) as Button
	if not first: return false
	first.pressed.emit()
	await _frames()
	return true

func _charter() -> StringName:
	var station := current_scene as StationInterior
	if not station: return &""
	var req := TabletOpenRequest.new(&"enterprise",&"link","")
	req.page = &"register"
	station.open_tablet(&"enterprise","",req)
	await _frames()
	var shell := station._active_modal as TabletShell
	var app := shell.get_active_app_node() as EnterprisePanel if shell else null
	if not app: return &""
	app._form.company.text = COMPANY
	app._form.capital.value = 0
	(app._form.get_node("%Preview") as Button).pressed.emit()
	(app.get_node("Confirm/Actions/Yes") as Button).pressed.emit()
	var s := RpgSession.state
	var keys := s.equity.directory(COMPANY)
	var id: StringName = keys[0] if keys.size()==1 else &""
	check(not id.is_empty() and s.ledger.cash(id)==0,"从真实个人资金额缴登记费、零资本注册，流动金可先跑货")
	_close()
	return id

func _company_page(company: StringName, page: StringName = &"assets") -> EnterprisePanel:
	var ground := current_scene as GravityWellGround
	if not ground: return null
	var req := TabletOpenRequest.new(&"enterprise",&"link",String(company))
	req.page = page
	ground.open_tablet(&"enterprise",false,{"request":req})
	await _frames()
	var shell := ground._active_modal as TabletShell
	return shell.get_active_app_node() as EnterprisePanel if shell else null

func _trace(s: UniverseState, site: StringName, action: StringName, item: StringName) -> Dictionary:
	for row in s.supply.trace:
		if row.station==site and row.action==action and row.item==item and row.actor in [&"",&"player"]: return row
		if row.station==site and row.action==action and row.item==item and action in [&"commission",&"handover"]: return row
	return {}

func _journal(s: UniverseState, account: String, reference: String) -> Array:
	return s.ledger.journal.history(account).filter(func(row: Dictionary) -> bool: return row.ref==reference)

func _taxed(s: UniverseState, row: Dictionary, well: StringName) -> bool:
	if row.is_empty() or row.tax<=0 or row.gross-row.tax!=row.net or s.station_well(row.station)!=well: return false
	var tax := 0
	for line in _journal(s,s.governance.region(well).treasury,row.ref):
		tax += int(line.amount)
	var player_lines := _journal(s,"player",row.ref)
	return tax==row.tax and player_lines.size()==1 and player_lines[0].amount==row.net

func _trade(panel: TradePanel, item: StringName, qty: int, is_buy: bool) -> bool:
	var s := RpgSession.state
	var start := s.cargo_qty(item)
	var stock := s.market_for(panel._station_id).stock_of(item)
	panel._selected = item
	panel.refresh()
	panel._ticket._set_mode(is_buy)
	panel._ticket._qty_edit.text = str(qty)
	panel._ticket._qty_edit.text_submitted.emit(str(qty))
	panel._ticket._confirm_btn.pressed.emit()
	if s.cargo_qty(item)==start and panel._ticket._feedback_label.text.contains("再次确认"):
		var quote := s.preview_buy(panel._station_id,item,qty) if is_buy else s.preview_sell(panel._station_id,item,qty)
		check(quote.get("quantity")==qty and s.market_for(panel._station_id).stock_of(item)==stock,"行情变动后真实交易单第一次点击不结算，核对新报价")
		panel._ticket._confirm_btn.pressed.emit()
	print("ROUTE T",s.clock.cycle," ",panel._station_id," ",item," ", "buy" if is_buy else "sell", " wanted=",qty,
		" changed=",s.cargo_qty(item)-start," inventory=",s.market_for(panel._station_id).stock_of(item)," cash=",s.credits,
		" feedback=",panel._ticket._feedback_label.text)
	var result := s.cargo_qty(item)==start+(qty if is_buy else -qty) and s.market_for(panel._station_id).stock_of(item)==stock+(-qty if is_buy else qty)
	check(result,"实机交易：%s %s × %d @ %s（余额 %d）" % ["买入" if is_buy else "卖出",item,qty,panel._station_id,s.credits])
	return result

func _dock(site: StringName) -> TradePanel:
	var s := RpgSession.state
	if not await _travel(s.station_well(site)):
		check(false,"正式星图无法抵达 "+String(site)+"，当前井 "+String(s.current_well_id))
		return null
	if not _dock_ground(site): return null
	await _frames()
	if current_scene is StationInterior:
		(current_scene as StationInterior)._open_trade_panel()
		await _frames()
	var tablet := _tablet()
	var trade := tablet.get_active_app_node() as TradePanel if tablet else null
	check(trade and trade._station_id==site and s.docked_station_id==site,"实际泊位接入对象 "+String(site))
	return trade

func _dock_ground(site: StringName) -> bool:
	var ground := current_scene as GravityWellGround
	if not ground or not ground._station_nodes.has(site):
		check(false,"未进入目标场景的正式站点 "+String(site))
		return false
	var node := ground._station_nodes[site] as Node2D
	ground._player.global_position = node.global_position + Vector2(14,0)
	ground._player.velocity = Vector2.ZERO
	ground.request_dock()
	var located := RpgSession.state.docked_station_id==site
	check(located,"通过正式邻近泊位鉴权 "+String(site))
	return located

func _travel(target: StringName) -> bool:
	var s := RpgSession.state
	_close()
	if current_scene is StationInterior:
		RpgSession.undock_to_well()
		await _frames()
	for attempt in 9:
		if s.current_well_id==target: return true
		var ground := current_scene as GravityWellGround
		if not ground or not ground._jump_gate: return false
		var route := StarmapReach.measure(s.wells,s.current_well_id).route_to(target)
		if route.size()<2: return false
		ground._player.global_position = ground._jump_gate.global_position + Vector2(20,0)
		ground._player.velocity = Vector2.ZERO
		ground.open_starmap(true)
		await _frames()
		var shell := _tablet()
		var map := shell.get_active_app_node() as StarmapPanel if shell else null
		if not map: return false
		var next: StringName = route[1]
		map._select_well(next)
		if not map.can_depart_to(next): return false
		map._jump_btn.pressed.emit()
		await _frames()
		if s.current_well_id!=next: return false
	return false

func _tablet() -> TabletShell:
	var view := current_scene
	if view is StationInterior: return (view as StationInterior)._active_modal as TabletShell
	if view is GravityWellGround: return (view as GravityWellGround)._active_modal as TabletShell
	return null

func _close() -> void:
	var view := current_scene
	if view is StationInterior: (view as StationInterior).close_active_modal()
	if view is GravityWellGround: (view as GravityWellGround).close_active_modal()

func _frames() -> void:
	for i in 11: await process_frame
