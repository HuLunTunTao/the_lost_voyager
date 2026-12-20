extends "res://scripts/test/governance_test_kit.gd"

func _run() -> void:
	await _migrate_v1()
	await _operations()
	await _refinery_and_finance()
	_home_fallback()
	_scale()
	done("civilian_closure")

func _migrate_v1() -> void:
	var file := String(OS.get_environment("VOYAGER_AUTHENTIC_V1"))
	if file.is_empty():
		check(false,"缺少未改动 v1 可执行树写出的真实迁移样本")
		return
	var digest := FileAccess.get_sha256(file)
	var restored := RpgSaveStore.read(file)
	check(restored.ok and restored.get("migrated_from",0)==1 and FileAccess.get_sha256(file)==digest,
		"真实 v1 写盘样本显式迁移且不写回源文件：" + String(restored.get("reason","")))
	if not restored.ok: return
	var s: UniverseState = restored.state
	var firm := &"isa_000001"
	var region := s.governance.region(CivilianSupply.YARD_WELL)
	var co := s.enterprise.company(s,firm)
	check(s.supply.yard.stage==IndustryOrder.Stage.BUILDING and s.supply.procurement==CivilianSupply.Procurement.OPEN
		and is_equal_approx(s.clock.remainder,0.625) and s.civil_ops.jobs.is_empty()
		and s.market_for(CivilianRefinery.SOURCE).has_commodity(CivilianRefinery.FEED),"旧进度与随机时间保留，新业务仅补兼容默认值")
	var last_cash := s.credits
	var old_influence := s.governance.influence_of(s,region.well,firm)
	advance(s,6)
	check(s.supply.procurement==CivilianSupply.Procurement.FULFILLED and s.supply.yard.stage==IndustryOrder.Stage.COMPLETE
		and s.governance.region(region.well).procurement_deliveries==1 and co.paid>0 and s.credits>last_cash,
		"迁移档真实抵达、生产、税与派息连续发生")
	check(s.reputation.rating(region.holder,firm)==12 and s.reputation.rating(firm,region.holder)==0
		and s.reputation.rating(region.holder,&"player")==12
		and s.governance.influence_of(s,region.well,firm)==old_influence
		and s.governance.charter_fee(s,firm)==270,"可归因的组织及个人双向不同，真实信誉调整授权费而非改影响力")
	check(not s.reputation.record(s,region.holder,firm,12,"重复凭证",CivilianSupply.CONTRACT_ID),"重复凭证不再加信誉")
	var alternate := RpgSaveStore.read(file)
	check(alternate.ok,"另一进度分支做违约检查")
	if alternate.ok:
		var a: UniverseState = alternate.state
		var carrier := a.economy.fleet.ships.get(a.supply.shipment_ref.get_slice("/",0)) as ConvoyState
		check(carrier!=null and a.enterprise.withdraw_public_contract(a,"player",firm,carrier.id,carrier.trip).ok,
			"合法经理可主动公开撤回现有公共单")
		check(a.reputation.rating(region.holder,firm)==-18
			and a.supply.contract_quote(a,CivilianSupply.YARD,CivilianSupply.COMPONENT,6,"",firm)==null
			and a.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)==660,"负面记录真正拒绝后续准入，地方托管不提前付款")
		check(not a.enterprise.withdraw_public_contract(a,"player",firm,carrier.id,carrier.trip).ok,"撤回不能重放")
	var title := _tablet(s)
	await process_frame
	title._navigate(TabletOpenRequest.new(&"organization",&"link",KnowledgeRef.key("company",firm)))
	await process_frame
	var sheet := title.get_active_app_node().find_child("Reputation",true,false) as ReputationSheet
	check(sheet!=null and sheet.get_node("%Ratings").get_child_count()>=2,"既有组织详情实际展示方向信誉和签署主体")
	title.restore_time()
	title.queue_free()
	await process_frame
	var fixture := OS.get_environment("VOYAGER_EXPORT_V2_FIXTURE")
	var target := fixture if not fixture.is_empty() else "user://civilian_v2_test.sav"
	check(RpgSaveStore.write(s,target).ok,"迁移后的会话可保存为新版本")
	var disk := RpgSaveStore.read(target)
	check(disk.ok and disk.get("migrated_from",-1)==0 and disk.state.reputation.rating(region.holder,firm)==12
		and disk.state.governance.region(region.well).procurement_deliveries==1,"新存档保持信誉及已结算单据")
	if fixture.is_empty():
		DirAccess.remove_absolute(ProjectSettings.globalize_path(target))

func _tablet(s: UniverseState) -> TabletShell:
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	return shell

func _operations() -> void:
	var s := UniverseState.create_new()
	var firm := charter_company(s,"民用服务队")
	var ship := s.enterprise.assets(s,firm).front() as ConvoyState
	var shell := _tablet(s)
	await process_frame
	var request := TabletOpenRequest.new(&"enterprise",&"link",firm)
	request.page = &"assets"
	shell._navigate(request)
	await process_frame
	var desk := shell.get_active_app_node().find_child("CivilianOps",true,false) as CivilianOpsDesk
	check(desk!=null,"货运资产真实挂载民用派遣")
	if not desk:
		return
	var start := desk.get_node("%Assign") as Button
	check(not start.disabled,"可用停靠舰取得任务")
	start.pressed.emit()
	var job := s.civil_ops.jobs.get(ship.id) as CivilianJob
	check(job and job.site==&"ash_yard" and job.phase==CivilianJob.Phase.OUTBOUND,"从现有货运资产派到真实分站")
	if not job: return
	var record := RpgSaveStore.snapshot(s)
	var resumed := RpgSaveStore.from_snapshot(bytes_to_var(var_to_bytes(record.data)))
	check(resumed.ok and resumed.state.civil_ops.excluded(ship.id)
		and resumed.state.civil_ops.jobs[ship.id].due==job.due,"在途民务任务落档、仍占用同一船")
	advance(s,12)
	check(job.phase==CivilianJob.Phase.RECOVERING and job.condition==70 and s.civil_ops.incidents[job.incident].resolved,
		"民用巡检验收，非战斗受损的船前往友好港免费修复")
	if job.phase!=CivilianJob.Phase.RECOVERING:
		return
	var starting_term := job.due
	s.current_well_id = s.station_well(job.home)
	s.docked_station_id = job.home
	s.cargo[CivilianSupply.COMPONENT] = 2
	s.market_changed.emit()
	await process_frame
	desk = shell.get_active_app_node().find_child("CivilianOps",true,false) as CivilianOpsDesk
	var enhance := desk.get_node("%Accelerate") as Button
	check(enhance.visible and not enhance.disabled and starting_term>s.clock.cycle+3,"真实界面显示本地零件修复加速")
	enhance.pressed.emit()
	check(job.due==s.clock.cycle+3 and s.cargo_qty(CivilianSupply.COMPONENT)==0,"加速一次真实扣两组零件")
	advance(s,3)
	check(job.phase==CivilianJob.Phase.COMPLETE and job.condition==100 and not s.civil_ops.excluded(ship.id),"短修后恢复可用")
	shell.restore_time()
	shell.queue_free()
	await process_frame
	check(s.civil_ops.start(s,"player",firm,ship.id,&"rim_weather").ok,"接第二个民用环境事件")
	job = s.civil_ops.jobs[ship.id]
	job.phase = CivilianJob.Phase.WORKING
	job.arrived_well = job.well
	job.due = s.clock.cycle
	# 控制环境随机样本以覆盖灾害的永久报废分支，不注入损失结果。
	for seed in range(1,100):
		s.economy.rng.seed = seed
		if s.economy.rng.randi_range(55,108)>=100:
			s.economy.rng.seed = seed
			break
	s.civil_ops.advance(s)
	advance(s,20)
	check(job.phase==CivilianJob.Phase.LOST and not s.enterprise.assets(s,firm).has(ship)
		and not s.civil_ops.expedite(s,"player",firm,ship.id).ok,"环境报废永久移出营运，免费或加速均不复活")

func _refinery_and_finance() -> void:
	var s := UniverseState.create_new()
	for ship: ConvoyState in s.economy.fleet.ships.values(): ship.ready_cycle = 1000
	var source := s.market_for(CivilianRefinery.SOURCE)
	var target := s.market_for(CivilianRefinery.DEST)
	target.entries[CivilianRefinery.FUEL].stock = 0
	target.entries[CivilianRefinery.FEED].stock = 0
	target.entries[CivilianRefinery.ORE].stock = 4
	advance(s,4)
	check(target.stock_of(CivilianRefinery.FUEL)==0 and target.stock_of(CivilianRefinery.ORE)==4,
		"新精炼链缺原料停工，不先吞掉赤铁矿")
	s.credits = 4000
	var bought := s.buy_commodity(source.station_id,CivilianRefinery.FEED,6)
	var sold := s.sell_commodity(target.station_id,CivilianRefinery.FEED,6)
	advance(s,9)
	check(bought.ok and sold.ok and sold.receipt.well==&"mirror_sea" and target.stock_of(CivilianRefinery.FUEL)>0
		and s.refinery.reserve+s.refinery.harvested==CivilianRefinery.CAPACITY,
		"实际买卖入库、缴税后燃料开工，开采有有限储量")
	var shell := _tablet(s)
	await process_frame
	var req := TabletOpenRequest.new(&"finance",&"link","stlg")
	req.page = &"stock"
	shell._navigate(req)
	await process_frame
	var finance := shell.get_active_app_node() as SpaceNetPanel
	var facts := finance.exchange.get_node("%OperatingFacts") as OperatingFacts if finance else null
	check(facts!=null and facts.get_node("%Quote").text.contains("交易所行情") and facts.get_node("%Cash").text.contains("未向")
		and facts.get_node("%Profit").text.contains("累计"),"实际股交所区分报价、已知经营数据和未披露项")
	if facts:
		facts.bind(s,&"red_iron_mining")
		check(facts.get_node("%Quote").text.contains("未上市"),"没有给未上市企业生成即时股价")
	shell.restore_time()
	shell.queue_free()
	await process_frame

func _home_fallback() -> void:
	var s := UniverseState.create_new()
	var firm := charter_company(s,"备降运营")
	var ship := s.enterprise.assets(s,firm).front() as ConvoyState
	check(s.civil_ops.start(s,"player",firm,ship.id,&"ember_dock").ok,"实船进入免费修复案例")
	var job := s.civil_ops.jobs[ship.id] as CivilianJob
	advance(s,12)
	check(job.phase==CivilianJob.Phase.RECOVERING and job.home==&"qiming_station","原母港先为合法可用")
	var old := job.home
	s.remove_station(old)
	advance(s,1)
	check(job.home!=old and job.home!=&"" and s.civil_ops.permits_berth(s,firm,job.home)
		and job.phase==CivilianJob.Phase.RETURNING,"母港关闭后一周期改派可接收站，未凭空恢复船体")
	advance(s,24)
	check(job.phase==CivilianJob.Phase.COMPLETE and job.condition==100 and not job.expedited
		and same_accounts(s),"不消耗零件也能在改派港完成免费修复")

func _scale() -> void:
	var s := UniverseState.create_new()
	var tail := &"qiming_hub"
	for i in 210:
		var well := GravityWellDef.new()
		well.well_id = StringName("ops_scale_%03d" % i)
		well.connected_wells.append(tail)
		s.get_well(tail).connected_wells.append(well.well_id)
		s.wells[well.well_id] = well
		tail = well.well_id
	var hops := s.civil_ops.reachable(s,&"qiming_hub")
	check(hops.size()==218 and hops[tail]==210,"超过 200 个井只做邻接有界的单源遍历")
