class_name RegionSummary
extends PanelContainer

signal requested
var _current: StringName

func _ready() -> void:
	%Open.pressed.connect(requested.emit)

func bind(state: UniverseState, id: StringName) -> void:
	var region := state.governance.region(id)
	visible = region != null
	if not region:
		return
	_current = id
	%Tax.text = "免税" if state.governance.basis_points(id) == 0 else "税率  " + GovernanceMoney.percent(state.governance.basis_points(id))
	%Risk.text = GovernanceMoney.risk(state.get_well_danger(id))
	%Term.visible = region.deadline >= 0
	if %Term.visible:
		%Term.value = 100.0*float(region.deadline-state.economy.cycle)/maxi(1,region.deadline-region.start)
		%Term.tooltip_text = "企业治权至 %s · 剩 %d 周期" % [
			GameCalendar.short_label(region.deadline),maxi(0, region.deadline-state.economy.cycle)]
