extends "res://scripts/test/governance_test_kit.gd"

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

func _run() -> void:
	RpgSession.set_process(false)
	var mode := OS.get_environment("VOYAGER_ROUTE_STAGE")
	match mode:
		"write": await _write()
		"resume": await _resume()
		"done": await _reopen()
		_: check(false,"必须选择 write/resume/done")
	_close()
	if current_scene: current_scene.queue_free()
	await process_frame
	done("supply_route/"+mode)

func _write() -> void:
	var older := OS.get_environment("VOYAGER_AUTHENTIC_V9")
	var fingerprint := FileAccess.get_sha256(older)
	var previous := RpgSaveStore.read(older)
	check(previous.ok and previous.get("migrated_from",0)==9 and FileAccess.get_sha256(older)==fingerprint,
		"真实 v9 文件升级，不修改旧档")
	if previous.ok:
		var old: UniverseState = previous.state
		check(old.supply.yard.stage==IndustryOrder.Stage.BUILDING and old.supply.commissioned
			and old.supply.commissioned_for.is_empty() and old.supply.trace.is_empty(),
			"旧档在建续接，不为旧市场虚构流水或替旧工程补委托方")
	RpgSession.start_new_session()
	await _frames()
	var s := RpgSession.state
	check(s.credits==UniverseState.INITIAL_CREDITS and s.economy.fleet.ships.size()==4,"标准种子与未清空的现有商队资金和规模")
	var quest := await _xingjian()
	check(quest and s.quest_for(&"quest_startup_cells").status==RpgQuestState.Status.ACTIVE,"真实中庭对话接取合法交货委托")
	if not quest: return
	var red := await _dock(POWERPORT)
	if not red or not _trade(red,CELL,4,true): return
	if not await _travel(&"qiming_hub"): return
	if not _dock_ground(&"qiming_station"): return
	await _frames()
	var cash := s.credits
	var finish := await _xingjian()
	check(finish and s.credits==cash+950 and s.cargo_qty(CELL)==0,"真实交货换取经营本金；不写入测试银两或货物")
	if not finish: return
	var company := await _charter()
	if company.is_empty(): return
	var public_safe := await _dock(YARD)
	if not public_safe: return
	var option := public_safe._supply.get_node("%Owner") as OptionButton
	check(option.selected==1 and public_safe._supply._beneficiaries[option.selected]==company,"船厂选择确实存在且由玩家管理的登记企业")
	(public_safe._supply.get_node("%Commission") as Button).pressed.emit()
	check(s.supply.commissioned and s.supply.commissioned_for==company and s.supply.yard.stage==IndustryOrder.Stage.MATERIALS
		and _trace(s,YARD,&"commission",CivilianSupply.HULL).actor==company,"实际委托单落到真实企业，不先给船")
	cash = s.ledger.cash(company)
	advance(s,3)
	check(s.supply.yard.stage==IndustryOrder.Stage.MATERIALS and not s.supply.hull_ready()
		and s.ledger.cash(company)==cash and (public_safe._supply.get_node("%Inputs") as Label).text.contains("8"),
		"有意未交零件，实机持续显示缺八组；不提前扣账、不发船")
	# 先备燃料原料并保留后续补给预算；不得把买满矿的可支付上限当作营业预算。
	var gas := await _dock(GASPORT)
	if not gas or not _trade(gas,GAS,2,true): return
	var mine := await _dock(MINE)
	if not mine: return
	check(not s.current_well().primary_station_id==MINE and s.supply.mined>0 and s.supply.deposit+s.supply.mined==480
		and s.supply.extraction.total==s.supply.mined and s.market_for(MINE).stock_of(ORE)>=12,"灰烬真实次站在新局空矿仓开采，矿藏与可购库存有来源")
	for waits in 10:
		var quote := s.preview_buy(MINE,ORE,12)
		if quote.get("quantity",0)==12 and s.credits-int(quote.total)>=250: break
		advance(s,1)
	var ore_quote := s.preview_buy(MINE,ORE,12)
	check(ore_quote.get("quantity",0)==12 and s.credits-int(ore_quote.total)>=250,
		"矿山实际补库存后可买齐 12 组，且留足继续运作的 250 Cr")
	if not _trade(mine,ORE,12,true): return
	var refinery := await _dock(REFINERY)
	if not refinery: return
	check(s.current_well_id==&"mirror_sea" and s.current_well().primary_station_id!=REFINERY,"银环是另一真实重力井的次站，非主站替代交易")
	if not _trade(refinery,GAS,2,false): return
	var before := s.refinery.batch.batches
	var refinery_stock := s.market_for(REFINERY).stock_of(GAS)
	advance(s,1)
	check(s.refinery.batch.stage==IndustryOrder.Stage.MATERIALS and s.refinery.batch.batches==before
		and s.market_for(REFINERY).stock_of(GAS)==refinery_stock,"只交燃料原料，故意延迟矿石；银环停工并不预扣原料")
	if not _trade(refinery,ORE,3,false): return
	var silver_sale := _trace(s,REFINERY,&"sell",ORE)
	check(_taxed(s,silver_sale,&"mirror_sea"),"银环矿货交付有真实子站与镜海地区税")
	advance(s,3)
	var silver_used := _trace(s,REFINERY,&"materials",CELL)
	var silver_product := _trace(s,REFINERY,&"production",CELL)
	check(s.refinery.batch.batches>before and not silver_used.is_empty() and silver_used.inputs=={GAS:2,ORE:1}
		and silver_product.ref==silver_used.ref and s.market_for(REFINERY).stock_of(CELL)>=3,
		"补矿恢复；银环按同一批号领真实材料、完成验收并入账三组电池")
	if not _trade(refinery,CELL,3,true): return
	var forge := await _dock(FORGE)
	if not forge: return
	if not _trade(forge,ORE,9,false) or not _trade(forge,CELL,3,false): return
	check(_taxed(s,_trace(s,FORGE,&"sell",ORE),&"amber_forge")
		and _taxed(s,_trace(s,FORGE,&"sell",CELL),&"amber_forge"),"经正式泊位入库，实物与琥珀炉税收各对应")
	var delivered_cycle := s.clock.cycle
	var batches_before := s.supply.plant.batches
	# 保留原版工厂已登记的开局储备；不能把进厂之前的产出算作本次投料。
	for step in 7:
		var input_row := _trace(s,FORGE,&"materials",PART)
		var output_row := _trace(s,FORGE,&"production",PART)
		if input_row.get("cycle",0)>delivered_cycle and input_row.get("ref")==output_row.get("ref"): break
		advance(s,1)
	var made := _trace(s,FORGE,&"production",PART)
	var consumed := _trace(s,FORGE,&"materials",PART)
	check(s.supply.plant.batches>batches_before and consumed.get("cycle",0)>delivered_cycle
		and consumed.get("ref")==made.get("ref") and consumed.get("inputs")=={ORE:3,CELL:1},
		"同一批号在本次到货之后领三矿一电并验收，不把开局产出冒充本趟")
	for step in 19:
		var remaining := 8-s.cargo_qty(PART)
		if remaining==0: break
		var buyable := mini(remaining,s.buy_limits(FORGE,PART).max)
		if buyable>0 and not _trade(forge,PART,buyable,true): return
		if s.cargo_qty(PART)<8: advance(s,1)
	var processed := _trace(s,FORGE,&"production",PART)
	check(s.supply.plant.batches>=3 and not processed.is_empty() and s.cargo_qty(PART)==8,
		"允许现有商队竞争首批，玩家从连续真实配方购齐八组零件")
	if s.cargo_qty(PART)<8: return
	var yard := await _dock(YARD)
	if not yard: return
	check(s.cargo_qty(PART)==8 and s.supply.yard.stage==IndustryOrder.Stage.MATERIALS,"真实玩家运输零件到双潮港，出售前工程仍缺实物")
	if not _trade(yard,PART,8,false): return
	check(_taxed(s,_trace(s,YARD,&"sell",PART),&"twin_tide") and s.cargo_qty(PART)==0 and s.market_for(YARD).stock_of(PART)==8,
		"货舱、船厂库房和双潮税收对应；没有把交付托管混为八件现货")
	advance(s,1)
	var issued := _trace(s,YARD,&"materials",CivilianSupply.HULL)
	check(s.supply.yard.stage==IndustryOrder.Stage.BUILDING and s.market_for(YARD).stock_of(PART)==0
		and issued.get("inputs")=={PART:8} and s.supply.hull_serial.is_empty(),
		"有料后实领八组只一次，施工中没有成品")
	_close()
	await _frames()
	var result := RpgSession.save_game(PENDING)
	check(result.ok,"从实际双潮航行场景保存未验收工程："+result.get("reason",""))
	var snapshot := RpgSaveStore.snapshot(s)
	check(snapshot.ok,"实际 v10 运行图可生成可验证快照")
	if snapshot.ok:
		var data: Dictionary = snapshot.data
		var rows: Array = data.state.fields.supply.fields.trace
		rows[0]["station"] = &"made_up_dock"
		check(not RpgSaveStore.from_snapshot(data).ok and RpgSession.state==s and s.supply.yard.stage==IndustryOrder.Stage.BUILDING,
			"格式正确但场站伪造的 v10 流水被拒，未覆盖活动会话")
	check(_taxed(s,_trace(s,YARD,&"sell",PART),&"twin_tide") and same_accounts(s)
		and not s.ledger.sources.has("sys:调试调整"),"无伪造款项与凭空货物；总账守恒")
	if not result.ok: return
	advance(s,s.supply.yard.next_cycle+1-s.clock.cycle)
	var out := FileAccess.open(UNINTERRUPTED,FileAccess.WRITE)
	check(out and s.supply.hull_ready(),"同一真实游戏局不读档可完成，保存比对基准")
	if out: out.store_string(JSON.stringify(_fingerprint(s)))

func _resume() -> void:
	var restored := RpgSession.continue_saved_game(PENDING)
	check(restored.ok,"第二进程从真实未完成工程读档："+restored.get("reason",""))
	if not restored.ok: return
	await _frames()
	var s := RpgSession.state
	var company := s.supply.commissioned_for
	var market := s.market_for(YARD)
	var used := _trace(s,YARD,&"materials",CivilianSupply.HULL)
	check(not company.is_empty() and s.current_well_id==CivilianSupply.YARD_WELL and s.supply.yard.stage==IndustryOrder.Stage.BUILDING
		and used.get("inputs")=={PART:8} and market.stock_of(PART)==0 and _taxed(s,_trace(s,YARD,&"sell",PART),&"twin_tide"),
		"委托方、已领料时间和同笔地方货款可跨进程复核")
	var count_due := s.supply.yard.next_cycle-s.clock.cycle
	advance(s,count_due)
	check(s.supply.yard.stage==IndustryOrder.Stage.INSPECTION and not s.supply.hull_ready(),
		"按读档前期限进入验收，不再次领料")
	advance(s,1)
	check(s.supply.can_claim_hull(company) and not s.supply.can_claim_hull(&"stlg")
		and s.supply.hull_serial=="TIDE-F001" and _trace(s,YARD,&"ready",CivilianSupply.HULL).ref==used.ref,
		"同批号验收、原委托企业可领取、他方不能占用")
	var baseline := FileAccess.get_file_as_string(UNINTERRUPTED)
	check(not baseline.is_empty() and baseline==JSON.stringify(_fingerprint(s)),
		"连续游戏与读档后同周期的工程流水、库存、钱和船体一致")
	var earned := s.credits
	var money := await _company_page(company,&"money")
	if not money: return
	var contribute: Button
	for node in money.main.find_children("*","Button",true,false):
		if (node as Button).text=="同比补资":
			contribute = node as Button
			break
	if not contribute:
		check(false,"企业财务页缺少补资入口")
		return
	contribute.pressed.emit()
	var capital := money.main.find_children("*","SpinBox",true,false)
	if capital.is_empty():
		check(false,"企业补资没有可输入金额")
		return
	(capital[0] as SpinBox).value = EnterpriseService.PRICE
	for node in money.main.find_children("*","Button",true,false):
		if (node as Button).text=="预览":
			(node as Button).pressed.emit()
			break
	(money.get_node("Confirm/Actions/Yes") as Button).pressed.emit()
	check(s.ledger.cash(company)==EnterpriseService.PRICE and s.credits==earned-EnterpriseService.PRICE,
		"从实际营业资金经企业财务和确认单转入船价，不耗尽前期流动资本（此前零资本注册）")
	_close()
	await _frames()
	var buy := await _company_page(company)
	if not buy: return
	var accept := buy.find_child("ConfirmShipPurchase",true,false) as Button
	check(accept and not accept.disabled and s.ledger.cash(company)>=EnterpriseService.PRICE,"实际货运资产页面允许有资金的登记企业确认")
	if not accept or accept.disabled: return
	var account := s.ledger.cash(company)
	accept.pressed.emit()
	(buy.get_node("Confirm/Actions/Yes") as Button).pressed.emit()
	var item := s.supply.delivered_hull
	check(not item.is_empty() and s.ledger.cash(company)==account-EnterpriseService.PRICE
		and s.economy.fleet.ships[item].station==YARD and s.equity.operates[item]==company,
		"真实企业付款后交付实际货运资产到原船厂")
	var record := _trace(s,YARD,&"handover",CivilianSupply.HULL)
	check(record.ref==item and _journal(s,String(company),item).size()==1
		and not s.enterprise.buy_ship(s,"player",String(company),String(CivilianSupply.YARD_WELL),s.enterprise.quote(s)).ok,
		"船号与账单一致，拒绝第二次购买同一工程")
	_close()
	await _frames()
	var result := RpgSession.save_game(SETTLED)
	check(result.ok,"从真实游戏写盘已交付结果："+result.get("reason",""))

func _reopen() -> void:
	var reopened := RpgSession.continue_saved_game(SETTLED)
	check(reopened.ok,"第三进程正式恢复已交付："+reopened.get("reason",""))
	if not reopened.ok: return
	await _frames()
	var s := RpgSession.state
	var company := s.supply.commissioned_for
	var hull := s.supply.delivered_hull
	var money := s.ledger.cash(company)
	var serial := s.ledger.sequence
	check(not hull.is_empty() and s.supply.yard.batches==1 and not s.supply.hull_ready()
		and _journal(s,String(company),hull).size()==1 and _trace(s,YARD,&"handover",CivilianSupply.HULL).ref==hull,
		"重进仍是唯一船身、唯一工程批次和唯一付款")
	var page := await _company_page(company)
	if not page: return
	var buy := page.find_child("ConfirmShipPurchase",true,false) as Button
	check(buy and buy.disabled and not s.enterprise.buy_ship(s,"player",String(company),String(CivilianSupply.YARD_WELL),s.enterprise.quote(s)).ok
		and s.ledger.sequence==serial and s.ledger.cash(company)==money and same_accounts(s),
		"再次使用旧船厂路线，真实 UI 和业务层都不重复")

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

func _fingerprint(s: UniverseState) -> Array:
	var stable := _trace(s,YARD,&"ready",CivilianSupply.HULL)
	var markets := []
	for site in [MINE,REFINERY,FORGE,YARD]:
		var market := s.market_for(site)
		markets.append([market.stock_of(ORE),market.stock_of(CELL),market.stock_of(PART)])
	return [s.clock.cycle,s.ledger.sequence,s.credits,s.supply.hull_serial,s.supply.yard.batches,
		s.supply.commissioned_for,stable.get("ref"),stable.get("cycle"),markets]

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
