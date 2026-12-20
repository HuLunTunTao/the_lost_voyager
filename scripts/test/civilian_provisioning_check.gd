extends "res://scripts/test/governance_test_kit.gd"

const Q := &"qiming_station"
const PIER := &"pier_seven"
const FARM := &"green_ear"
const FOOD := CivilianProvisioning.FOOD
const TEA := CivilianProvisioning.DRINK
const CELL := CivilianProvisioning.BATTERY
const CHIP := CivilianProvisioning.CHIP
const WAFER := CivilianProvisioning.WAFER
var screen: TabletShell

func _run() -> void:
	var s := UniverseState.create_new(47)
	s.economy.fleet.ships.clear()
	s.credits = 9000
	var qiming := s.market_for(Q)
	var pier := s.market_for(PIER)
	var farm := s.market_for(FARM)
	var source := s.provisioning.stored[FARM] as int
	var pier_open := s.provisioning.stored[PIER] as int
	check(farm.stock_of(FOOD)==0 and qiming.stock_of(FOOD)==0 and qiming.stock_of(WAFER)==0,
		"初始成品可以来自旧库存，新原料不凭空补齐")
	for site in [Q,PIER,FARM,&"summer_port",&"tide_port",&"shepherd"]:
		var market := s.market_for(site)
		market.entries[CELL].stock = 0
		market.entries[CHIP].stock = 0
		market.entries[TEA].stock = 0
	var shepherd := s.market_for(&"shepherd")
	shepherd.entries[CivilianProvisioning.GAS].stock = 0
	shepherd.entries[CivilianProvisioning.ORE].stock = 0
	advance(s,3)
	check(qiming.stock_of(CELL)==0 and qiming.stock_of(CHIP)==0 and qiming.stock_of(TEA)==0
		and pier.stock_of(CELL)==0 and pier.stock_of(CHIP)==0 and shepherd.stock_of(CELL)==0,
		"启明、码头、牧神不靠旧副产品路径从缺料增产")
	check(farm.stock_of(FOOD)>0 and farm.stock_of(FOOD)+s.provisioning.stored[FARM]==source
		and pier.stock_of(WAFER)+s.provisioning.stored[PIER]==pier_open,"培养场和回收库按清单等量实出")
	var trade := await _trade(s,FARM)
	var pane := trade._production_desk
	(pane.get_node("%Fold") as Button).button_pressed = true
	check(pane.get_node("%Source").visible and "备案" in String(pane.get_node("%SourceTitle").text),
		"交易 UI 明示仓源来历和剩余")
	_commit(trade,FOOD,2,true)
	check(s.cargo_qty(FOOD)==2,"从正式交易单买到有来源的两组原浆")
	trade = await _trade(s,Q)
	pane = trade._production_desk
	(pane.get_node("%Fold") as Button).button_pressed = true
	check(pane.get_node("%Orders").get_child_count()==2,"启明工场显示为两套独立配方，而非混合副产品")
	_commit(trade,FOOD,2,false)
	check(s.cargo_qty(FOOD)==0 and qiming.stock_of(FOOD)==2 and s.governance.region(&"qiming_hub").activity.tax>0,
		"实售进入启明库存，总账和税走现有市场")
	qiming.entries[CELL].stock = 1
	advance(s,3)
	check(qiming.stock_of(TEA)==4 and qiming.stock_of(CHIP)==0 and qiming.stock_of(FOOD)==0 and qiming.stock_of(CELL)==0
		and s.provisioning.orders[&"qiming_drink"].batches==1 and s.provisioning.orders[&"qiming_chip"].batches==0,
		"只有饮料投料通过则产饮料，没有芯片或电池副产品")
	pier.entries[CELL].stock = 1
	pier.entries[CHIP].stock = 2*pier.target_stock_of(CHIP)
	var chip_input := pier.stock_of(WAFER)
	s.provisioning.stored[PIER] = 0
	advance(s,2)
	check(pier.stock_of(CHIP)==2*pier.target_stock_of(CHIP) and pier.stock_of(CELL)==1 and pier.stock_of(WAFER)==chip_input,
		"仓满不扣芯片原料、不越库存上限")
	pier.entries[CHIP].stock = 0
	advance(s,3)
	check(pier.stock_of(CHIP)==3 and pier.stock_of(CELL)==0 and pier.stock_of(WAFER)==chip_input-2 and same_accounts(s),
		"库存有位后仅用真实基片和电池生产")
	var state := RpgSaveStore.snapshot(s)
	var reloaded := RpgSaveStore.from_snapshot(bytes_to_var(var_to_bytes(state.data)))
	check(reloaded.ok and reloaded.state.provisioning.orders[&"pier_chip"].batches==1
		and reloaded.state.provisioning.stored[PIER]==0 and reloaded.state.market_for(PIER).stock_of(CHIP)==3,
		"生产批次、库存和仓源余量可恢复")
	for site in EconomySimulation.INDUSTRY:
		for item in EconomySimulation.INDUSTRY[site]:
			if EconomySimulation.INDUSTRY[site][item]>0:
				check(s.economy.raw_reserves.get(site,{}).has(StringName(item)), "剩余直接增量必须绑定有限已登记来源")
	screen.restore_time()
	screen.queue_free()
	await process_frame
	done("civilian_provisioning")

func _trade(s: UniverseState, station: StringName) -> TradePanel:
	if is_instance_valid(screen):
		screen.restore_time()
		screen.queue_free()
		await process_frame
	s.current_well_id = s.station_well(station)
	s.docked_station_id = station
	screen = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	screen.setup(s,{"station_id":station,"allow_trade":true,"initial_app":&"trade"})
	root.add_child(screen)
	screen.select_app(&"trade")
	await process_frame
	return screen.get_active_app_node() as TradePanel

func _commit(panel: TradePanel,item: StringName,quantity: int,buy: bool) -> void:
	panel._selected = item
	panel.refresh()
	panel._ticket._set_mode(buy)
	var text := str(quantity)
	panel._ticket._qty_edit.text = text
	panel._ticket._qty_edit.text_submitted.emit(text)
	panel._ticket._confirm_btn.pressed.emit()
