class_name CivicDutyDesk
extends PanelContainer

var _state: UniverseState
var _company: StringName
var _factory_armed := false

func _ready() -> void:
	%Detail.hide()
	%Expand.toggled.connect(func(value: bool) -> void: %Detail.visible = value)
	%Vessel.item_selected.connect(func(_index: int) -> void:
		_factory_armed = false
		_preview())
	%Schedule.pressed.connect(_schedule)
	%Stop.pressed.connect(_stop)
	%Factory.pressed.connect(_factory)

func bind(state: UniverseState,company: StringName) -> void:
	_state = state
	_company = company
	_factory_armed = false
	var plan := state.civic_affairs.plans.get(company) as CivicDutyPlan
	for ship in state.enterprise.assets(state,company):
		%Vessel.add_item(ship.title)
		%Vessel.set_item_metadata(%Vessel.item_count-1,ship.id)
		if plan and plan.ship==ship.id: %Vessel.select(%Vessel.item_count-1)
	if plan:
		%Expand.button_pressed = plan.enabled
		%Cap.value = plan.cap
		%Repeat.button_pressed = plan.repeat
	_preview()

func _ship() -> StringName:
	var picker := %Vessel as OptionButton
	return StringName(picker.get_item_metadata(picker.selected)) if picker.selected>=0 else &""

func _preview() -> void:
	if not _state: return
	var affairs := _state.civic_affairs
	var preview := affairs.hint(_state,_company,_ship())
	var home := _state.get_station(preview.site)
	var plan := affairs.plans.get(_company) as CivicDutyPlan
	var active := plan!=null and plan.enabled
	%From.text = home.display_name if home else "暂无可用起航站"
	%Elapsed.text = "%d 周期" % preview.cycles if preview.reachable else "断开"
	%Price.text = "%d Cr / 1 组电池" % preview.cost if preview.cost>0 else "当前无可购电池"
	%Public.text = CivicAffairs.posture_title(affairs.posture(_state))
	var actual := _state.civil_ops.jobs.get(plan.ship) as CivilianJob if plan and plan.job>0 else null
	%Readout.text = ("行情仅供参考。开航前按当时的库存、价格与公司准备金核验，超过授权上限不会扣款。" if not plan else (
		plan.note if not actual else "%s · %s · 下次复核第 %d 周期" % [actual.label(),plan.note,actual.due]))
	%Schedule.disabled = active or _ship().is_empty()
	%Stop.disabled = not active
	_factory_preview(plan)

func _factory_preview(plan: CivicDutyPlan) -> void:
	var ship_id := _ship()
	%Factory.visible = plan!=null and not ship_id.is_empty()
	if not %Factory.visible:
		%FactoryNote.text = ""
		return
	var quote := _state.refinery.factory_quote(_state,_company,ship_id)
	if not quote.ok:
		_factory_armed = false
		%FactoryNote.text = "银环出厂批次：" + String(quote.reason)
		%Factory.text = "预览银环出厂批次"
		%Factory.disabled = true
		return
	%FactoryNote.text = "银环出厂批次：从本人货舱实交 2 组牧神原料 + 1 组矿石 → 3 组电池；支付 %d Cr（税 %d，生产方实收 %d），进入本班受控库存，不进入公共库存。下批 2+1 原料按公开现价约 %d Cr，加 %d Cr 周转需 %d Cr：%s。" % [
		quote.gross,quote.tax,quote.net,quote.next_inputs,quote.turnover,quote.next_required,
		("实收可覆盖，余 %d Cr" % quote.margin) if quote.covers_next else ("实收不足，缺 %d Cr" % -quote.margin)]
	%Factory.disabled = false
	%Factory.text = "确认支付 %d Cr 购买出厂批次" % quote.gross if _factory_armed else "预览银环出厂批次"

func _schedule() -> void:
	_factory_armed = false
	%Feedback.text = _state.civic_affairs.schedule(_state,&"player",_company,_ship(),%Repeat.button_pressed,int(%Cap.value)).reason
	_preview()

func _stop() -> void:
	_factory_armed = false
	%Feedback.text = _state.civic_affairs.stop(_state,&"player",_company).reason
	_preview()

func _factory() -> void:
	if not _factory_armed:
		_factory_armed = true
		%Feedback.text = "尚未付款；请核对出厂批次价格、税、受控库存和实耗条件。"
		_preview()
		return
	_factory_armed = false
	var result := _state.refinery.buy_factory_batch(_state,&"player",_company,_ship())
	%Feedback.text = result.reason
	_preview()
