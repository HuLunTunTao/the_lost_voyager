class_name FacilityTitleDesk
extends PanelContainer

var _state: UniverseState
var _station: StringName
var _buyer_ids: Array[StringName] = []

func _ready() -> void:
	%Expand.toggled.connect(func(open: bool) -> void: %Details.visible = open)
	%Buyer.item_selected.connect(func(_index: int) -> void: _refresh())
	%Amount.value_changed.connect(func(_amount: float) -> void: _refresh_buttons())
	%Offer.pressed.connect(_submit)
	%Accept.pressed.connect(_respond.bind(true))
	%Reject.pressed.connect(_respond.bind(false))
	%Details.hide()

func bind(s: UniverseState, station: StringName) -> void:
	_state = s
	_station = station
	_refresh()

func _name(id: StringName) -> String:
	var gov := _state.governance.governments.get(id) as GovernmentState
	return gov.profile.display_name if gov else _state.equity.title(id)

func _refresh() -> void:
	var title := _state.facilities.titles.get(_station) as FacilityTitle
	visible = title != null
	if not title: return
	var asset: Dictionary = FacilityRegistry.ASSETS[_station]
	%Expand.text = "民用资产登记  /  %s" % asset.label
	%Owner.text = _name(title.owner)
	%Operator.text = _name(_state.get_station_operator(_station))
	var well := _state.station_well(_station)
	var holder := _state.get_controlling_faction(well)
	%Jurisdiction.text = holder.display_name if holder else "尚未登记"
	%Registry.text = "第 %02d 号  ·  %s" % [title.serial,title.source]
	var old := _selected()
	var next := _state.facilities.buyers(_state,_station)
	if next!=_buyer_ids:
		_buyer_ids = next
		%Buyer.clear()
		for id in _buyer_ids:
			%Buyer.add_item(_name(id))
			%Buyer.set_item_metadata(%Buyer.item_count-1,id)
		if not _buyer_ids.is_empty(): %Buyer.select(maxi(0,_buyer_ids.find(old)))
	var case := _state.facilities.current(_station)
	%CaseStatus.text = case.label() if case else "尚无产权报价"
	%CaseAmount.text = "%d Cr" % case.compensation if case else "—"
	var blocked := _state.facilities.title_transfer_block(_state,_station)
	%Reason.text = blocked if not blocked.is_empty() else (
		case.note if case else "可递交自愿收购；产权不授予交易所经营权或治权。")
	%TransferTerms.visible = _station==ForgeCommerce.STATION
	var waiting := case!=null and case.active()
	%Draft.visible = not waiting and not _buyer_ids.is_empty()
	var can_reply := waiting and case.awaiting==case.buyer and _state.facilities.can_sign(_state,case.buyer)
	%Decision.visible = can_reply
	%Accept.disabled = not can_reply or not blocked.is_empty() or _state.facilities.available(_state,case.buyer)<case.compensation
	_refresh_buttons()

func _selected() -> StringName:
	var idx: int = %Buyer.selected
	return _buyer_ids[idx] if idx>=0 and idx<_buyer_ids.size() else &""

func _refresh_buttons() -> void:
	if not _state or not visible: return
	var buyer := _selected()
	var funds := _state.facilities.available(_state,buyer) if not buyer.is_empty() else 0
	%Available.text = "%d Cr" % funds
	%Offer.disabled = funds<int(%Amount.value) or not _state.facilities.title_transfer_block(_state,_station).is_empty()

func _submit() -> void:
	var reply := _state.facilities.purchase_offer(_state,&"player",_station,_selected(),int(%Amount.value))
	_refresh()
	if not reply.ok: %Reason.text = reply.reason

func _respond(accept: bool) -> void:
	var case := _state.facilities.current(_station)
	if not case: return
	var reply := _state.facilities.respond(_state,&"player",_station,case.id,case.revised,accept)
	_refresh()
	if not reply.ok: %Reason.text = reply.reason
