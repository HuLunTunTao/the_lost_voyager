extends "res://scripts/test/governance_test_kit.gd"

func _run() -> void:
	await _desk_flow()
	_reject_and_expire()
	done("jurisdiction_dispute")

func _setup() -> Dictionary:
	var s := UniverseState.create_new()
	var id := charter_company(s,"公平航路")
	return {"s":s,"firm":id,"region":s.governance.region(JurisdictionDisputes.WELL)}

func _desk_flow() -> void:
	var data := _setup()
	var s: UniverseState = data.s
	var firm: StringName = data.firm
	var r := data.region as RegionalState
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	_open_region(shell,r.well)
	await process_frame
	var panel := shell.get_active_app_node() as RegionalDashboard
	if not panel:
		check(false,"真实区域治理入口")
		return
	var desk := panel.get_node("%DisputeDesk") as DisputeDesk
	var company := desk.get_node("%Actor") as OptionButton
	check(desk.visible and company.item_count==1 and company.get_item_metadata(0)==firm,"区域治理真实选择合格签署企业")
	var cash := s.ledger.cash(firm)
	var incumbent := r.holder
	var old_control := r.term
	var old_owners := s.equity.owners.duplicate(true)
	var facility := s.get_station_operator(&"shattered_outpost")
	var preview := String(desk.get_node("%SubmitPreview").text)
	check((desk.get_node("%SubmitPreview") as Control).is_visible_in_tree()
		and preview.contains(s.disputes.account(s,firm)) and preview.contains("160 Cr")
		and preview.contains("6 期") and preview.contains("不扣款")
		and preview.contains("产权或运营权"),
		"提交前展示真实付款账户、自动接受门槛和三类权利不变")
	(desk.get_node("%Start") as Button).pressed.emit()
	var item := s.disputes.current(r.well)
	check(item!=null and item.awaiting==incumbent and s.ledger.cash(firm)==cash and r.holder==incumbent,"申请只发主张，不扣款或转移")
	if not item: return
	var stale := item.revision
	advance(s,2)
	check(item.status==JurisdictionCase.Status.COUNTERED and item.awaiting==firm and item.compensation==160 and item.service_periods==6
		and (desk.get_node("%Approve") as Button).visible,"真实对手延时还价，界面给玩家接受或拒绝")
	check(not s.disputes.respond(s,&"player",item.id,stale,&"accept").ok and r.holder==incumbent,"旧报价不能绕过对话")
	var saved := RpgSaveStore.snapshot(s)
	var decoded := RpgSaveStore.from_snapshot(bytes_to_var(var_to_bytes(saved.data)))
	check(decoded.ok and decoded.state.disputes.current(r.well).revision==item.revision,"等待答复的民事案件随存档保留")
	shell.restore_time()
	shell.queue_free()
	await process_frame
	if not decoded.ok: return
	s = decoded.state
	r = s.governance.region(JurisdictionDisputes.WELL)
	item = s.disputes.current(r.well)
	shell = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	_open_region(shell,r.well)
	await process_frame
	panel = shell.get_active_app_node() as RegionalDashboard
	desk = panel.get_node("%DisputeDesk") as DisputeDesk
	var before := s.ledger.cash(firm)
	var prior := s.ledger.cash(incumbent)
	var revision := item.revision
	(desk.get_node("%Approve") as Button).pressed.emit()
	check(item.status==JurisdictionCase.Status.COUNTERED and r.holder==incumbent
		and r.term==old_control and s.ledger.cash(firm)==before and s.ledger.cash(incumbent)==prior
		and (desk.get_node("%ConfirmBox") as Control).is_visible_in_tree()
		and String(desk.get_node("%ConfirmText").text).contains("补偿")
		and String(desk.get_node("%ConfirmText").text).contains("产权不变"),
		"首次接受只展示治权去向、付款账户与产权不变，不立即结算")
	(desk.get_node("%ConfirmCancel") as Button).pressed.emit()
	check(item.status==JurisdictionCase.Status.COUNTERED and r.holder==incumbent
		and not (desk.get_node("%ConfirmBox") as Control).visible and (desk.get_node("%Approve") as Button).visible,
		"取消确认不改变案件或付款")
	(desk.get_node("%Approve") as Button).pressed.emit()
	(desk.get_node("%ConfirmAccept") as Button).pressed.emit()
	check(item.status==JurisdictionCase.Status.ACCEPTED and r.holder==firm and r.term==old_control+1 and r.recognized,
		"重载后的合法双签才换治权")
	var bond := item.service_periods*JurisdictionDisputes.CIVIC_FARE
	check(s.ledger.cash(incumbent)==prior+item.compensation and s.ledger.cash(firm)==before-item.compensation-bond
		and s.ledger.cash(JurisdictionDisputes.ACCOUNT)==bond,"补偿、公共资金托管原子入账")
	check(s.get_station_operator(&"shattered_outpost")==facility and s.equity.owners==old_owners,"不同于资产没收：站点和股权均不变")
	var books := r.activity
	var received := item.compensation if s.disputes.account(s,item.incumbent)==r.treasury else 0
	check(int(books.get("handover_received",0))==received
		and int(books.get("handover_service_cost",0))==0
		and int(books.get("handover_paid",0))==0
		and int(books.opening)+int(books.retained)-int(books.cost)-int(books.procurement_reserved) \
			+int(books.procurement_refund)-int(books.peer_paid)+int(books.peer_received) \
			-int(books.facility_paid)+int(books.facility_received)-int(books.aid_paid)+int(books.aid_refunded) \
			-int(books.get("handover_paid",0))+int(books.get("handover_received",0)) \
			-int(books.get("rack_refit_reserved",0))+int(books.get("rack_refit_refunded",0))==int(books.closing),
		"公司出资的交接只把真实入账记到收款辖区，不把托管港务费冒充该区财政支出")
	var seq := s.ledger.sequence
	check(not s.disputes.respond(s,&"player",item.id,revision,&"accept").ok and s.ledger.sequence==seq,"旧回应与双击不能重复付款")
	advance(s,item.service_periods)
	check(r.handover_service_periods==item.service_periods and r.handover_service_remaining==0
		and s.ledger.cash(JurisdictionDisputes.ACCOUNT)==0 and same_accounts(s)
		and int(r.activity.get("handover_service_cost",0))==0
		and not r.periods.any(func(row: Dictionary) -> bool:
			return int(row.get("handover_service_cost",0))!=0),
		"预付服务逐周期结算完毕，托管支出不重复记成该辖区财政成本")
	shell.restore_time()
	shell.queue_free()
	await process_frame

func _open_region(shell: TabletShell, well: StringName) -> void:
	var request := TabletOpenRequest.new(&"governance",&"link",String(well))
	request.well_id = well
	shell._navigate(request)

func _reject_and_expire() -> void:
	var data := _setup()
	var s: UniverseState = data.s
	var firm: StringName = data.firm
	var r := data.region as RegionalState
	var original := r.holder
	check(not s.disputes.propose(s,&"unknown",r.well,firm,100,5).ok,"拒绝冒用签署身份")
	check(not s.disputes.propose(s,&"player",&"qiming_hub",firm,100,5).ok,"范围限制为碎星边缘")
	check(s.disputes.propose(s,&"player",r.well,firm,0,5).ok,"低价主张公开递交")
	advance(s,2)
	check(s.disputes.current(r.well).status==JurisdictionCase.Status.REJECTED and r.holder==original
		and s.ledger.cash(JurisdictionDisputes.ACCOUNT)==0,"对方拒绝不会转移或扣款")
	check(s.disputes.propose(s,&"player",r.well,firm,100,5).ok,"关闭后可独立发起")
	advance(s,2)
	var counter := s.disputes.current(r.well)
	advance(s,WINDOW_LENGTH(counter,s))
	check(counter.status==JurisdictionCase.Status.EXPIRED and r.holder==original,"不答复会关闭，不自动升级")

func WINDOW_LENGTH(item: JurisdictionCase,s: UniverseState) -> int:
	return item.expires-s.clock.cycle+1
