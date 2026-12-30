class_name RegionalPolicyEditor
extends VBoxContainer

signal apply_requested(term: int, version: int, bps: int, service: int)
signal open_panel_requested(well_id: StringName)
var _well: StringName
var _term := -1
var _version := -1
var _dirty := false
var _syncing := false
var _tier := 1
var _state: UniverseState
var _region: RegionalState

func _ready() -> void:
	%Rate.value_changed.connect(_changed)
	for i in 3:
		get_node("Options/Tier"+str(i)).pressed.connect(_choose.bind(i))
	%Apply.pressed.connect(func(): apply_requested.emit(_term,_version,roundi(%Rate.value)*100,_tier))
	%Reset.pressed.connect(func(): _dirty = false; _load())
	%OpenPanel.pressed.connect(func(): open_panel_requested.emit(_well))

func bind(state: UniverseState, region: RegionalState) -> void:
	_state = state
	_region = region
	if _well != region.well or _term != region.term:
		_dirty = false
	if not _dirty:
		_load()
	else:
		_feedback()

func accepted() -> void:
	_dirty = false
	_load()

func _load() -> void:
	if not _region:
		return
	_syncing = true
	_well = _region.well
	_term = _region.term
	_version = _region.version
	%Rate.value = float(_region.pending.get("rate",_region.tax_bps)) / 100.0
	_tier = int(_region.pending.get("service",_region.service))
	get_node("Options/Tier"+str(_tier)).button_pressed = true
	_syncing = false
	_feedback()

func _choose(i: int) -> void:
	_tier = i
	_changed(0)

func _changed(_unused: float) -> void:
	if not _syncing and _region:
		_dirty = true
		_feedback()

func _feedback() -> void:
	var bps := roundi(%Rate.value)*100
	var gross: int = _region.activity.gross
	var delta := GovernanceService.portion(gross,bps,true)-GovernanceService.portion(gross,_region.tax_bps,true)
	%Actual.text = "草案 · %s · %d Cr / 周期" % [GovernanceService.SERVICE[_tier],GovernanceService.COST[_tier]]
	var pending_note := ""
	if not _region.pending.is_empty():
		pending_note = " · 已有待生效批次 #%d" % int(_region.pending.get("batches", [0])[0])
	%Impact.text = ("现有成交额不变时：税款差额 %s · 星历 %s 生效%s" % [
		GovernanceMoney.amount(delta),GameCalendar.short_label(_state.clock.cycle+1),pending_note]) if _version == _region.version else "现行政策版本有变化。用「还原」重新核对。"
	%Apply.disabled = not _dirty or _version != _region.version or (_region.deadline>=0 and _state.clock.cycle+1>=_region.deadline)
