extends "res://scripts/test/governance_test_kit.gd"

const SOURCE := CivilianFabrication.SOURCE
const DEST := CivilianFabrication.DEST
const FEED := CivilianFabrication.FEED
const CHIPS := CivilianFabrication.CHIPS
const POWER := CivilianFabrication.POWER
const SAVE := "user://civilian_fabrication_test.sav"
var screen: TabletShell

func _run() -> void:
	if OS.get_environment("VOYAGER_FAB_STAGE")=="resume":
		_resume()
	else:
		await _write()
	done("civilian_fabrication/"+OS.get_environment("VOYAGER_FAB_STAGE"))

func _write() -> void:
	var s := UniverseState.create_new(47)
	s.economy.fleet.ships.clear()
	s.credits = 10000
	var source := s.market_for(SOURCE)
	var factory := s.market_for(DEST)
	var order := s.fabrication.batch
	var before := factory.stock_of(CHIPS)
	var initial_tax: int = s.governance.region(s.station_well(DEST)).activity.tax
	check(source.stock_of(FEED)==0 and factory.stock_of(FEED)==0,"启动无虚构新投入")
	advance(s,2)
	check(factory.stock_of(CHIPS)==before and order.stage==IndustryOrder.Stage.MATERIALS
		and source.stock_of(FEED)==8 and s.fabrication.reclaimed==8,"没有用料不增芯片，源站回收恰扣有限储量")
	var trade := await _trade(s,SOURCE)
	check(trade._row_cards.has(FEED) and trade._supply.visible,"真实源站交易单及回收进度")
	_commit(trade,FEED,2,true)
	check(s.cargo_qty(FEED)==2 and source.stock_of(FEED)==6,"玩家用交易单买两组，市场真实少两组")
	trade = await _trade(s,DEST)
	check(trade._supply.visible and "回收硅基料" in String(trade._supply.get_node("%Inputs").text),"目的站 UI 展示实际缺料")
	_commit(trade,FEED,2,false)
	check(s.cargo_qty(FEED)==0 and factory.stock_of(FEED)==2 and same_accounts(s),"真实出售入库并通过正常结算")
	check(s.governance.region(s.station_well(DEST)).activity.tax>initial_tax,"货款税按实际交易路径归属")
	factory.entries[POWER].stock = 0
	advance(s,1)
	check(factory.stock_of(CHIPS)==before and factory.stock_of(FEED)==2 and order.stage==IndustryOrder.Stage.MATERIALS,
		"燃料不足不会消耗基片或产生芯片")
	factory.entries[POWER].stock = 1
	advance(s,1)
	check(order.stage==IndustryOrder.Stage.BUILDING and factory.stock_of(FEED)==0 and factory.stock_of(POWER)==0,
		"实际两个输入在开工一次性扣除")
	check(RpgSaveStore.write(s,SAVE).ok,"中间态写到 v4 真实磁盘")
	advance(s,3)
	check(factory.stock_of(CHIPS)==before+3 and order.batches==1 and factory.stock_of(FEED)==0,"不重启路径恰产出三组一次")
	var file := FileAccess.open("user://civilian_fabrication_uninterrupted.txt",FileAccess.WRITE)
	file.store_string("%d/%d/%d/%d/%d" % [s.clock.cycle,factory.stock_of(CHIPS),factory.stock_of(FEED),order.batches,s.ledger.sequence])
	screen.restore_time()
	screen.queue_free()
	await process_frame

func _resume() -> void:
	var result := RpgSaveStore.read(SAVE)
	check(result.ok,"另一 Godot 进程恢复:v4 "+result.get("reason",""))
	if not result.ok: return
	var s: UniverseState = result.state
	var factory := s.market_for(DEST)
	var before := factory.stock_of(CHIPS)
	check(s.fabrication.batch.stage==IndustryOrder.Stage.BUILDING and factory.stock_of(FEED)==0,
		"续档保留已付投入和在产状态，不重新扣料")
	advance(s,3)
	var file := FileAccess.open("user://civilian_fabrication_uninterrupted.txt",FileAccess.READ)
	check(file and file.get_as_text()=="%d/%d/%d/%d/%d" % [s.clock.cycle,factory.stock_of(CHIPS),factory.stock_of(FEED),s.fabrication.batch.batches,s.ledger.sequence]
		and factory.stock_of(CHIPS)==before+3 and same_accounts(s),"连续/真实冷重启的时间、产量、库存、总账完全一致")
	check(RpgSaveStore.write(s,SAVE).ok,"再次落盘巩固完工状态")
	var later := RpgSaveStore.read(SAVE)
	if later.ok: advance(later.state,3)
	check(later.ok and later.state.fabrication.batch.batches==1 and later.state.market_for(DEST).stock_of(CHIPS)==before+3,
		"二次恢复不会重产上一批")

func _trade(s: UniverseState, site: StringName) -> TradePanel:
	if is_instance_valid(screen):
		screen.restore_time()
		screen.queue_free()
		await process_frame
	s.current_well_id = s.station_well(site)
	s.docked_station_id = site
	screen = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	screen.setup(s,{"station_id":site,"allow_trade":true,"initial_app":&"trade"})
	root.add_child(screen)
	screen.select_app(&"trade")
	await process_frame
	return screen.get_active_app_node() as TradePanel

func _commit(panel: TradePanel, item: StringName, qty: int, buy: bool) -> void:
	panel._selected = item
	panel.refresh()
	panel._ticket._set_mode(buy)
	panel._ticket._qty_edit.text = str(qty)
	panel._ticket._qty_edit.text_submitted.emit(str(qty))
	panel._ticket._confirm_btn.pressed.emit()
