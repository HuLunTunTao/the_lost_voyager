extends RefCounted

## 详情页的即时快照。只读当前归属，不用公司名称、历史销量或个人权限推断业务。
var fleet: Array[ConvoyState]
var stations: Array[WellStationDef] = []
var units: Array[MilitaryOrganization] = []
var investments: Array[Dictionary]
var direct: Array[RegionalState] = []
var indirect: Array[RegionalState] = []
var tags := {}
var controlled := 0

func _init(state: UniverseState, id: StringName) -> void:
	fleet = state.enterprise.assets(state,id)
	for well: GravityWellDef in state.wells.values():
		for station: WellStationDef in well.stations:
			if state.get_station_operator(station.station_id) == id:
				stations.append(station)
	for unit: MilitaryOrganization in state.military.values():
		if unit.superior == id:
			units.append(unit)
	investments = state.equity.portfolio(id)
	var subsidiaries := {}
	var minority := 0
	for entry in investments:
		if entry.kind == 2:
			minority += 1
		else:
			subsidiaries[entry.id] = true
	controlled = subsidiaries.size()
	for region: RegionalState in state.governance.regions.values():
		if region.kind != RegionalState.Authority.ENTERPRISE:
			continue
		if region.deadline >= 0 and region.deadline <= state.economy.cycle:
			continue
		if region.holder == id:
			direct.append(region)
		elif subsidiaries.has(region.holder):
			indirect.append(region)
	if not fleet.is_empty():
		tags.Freight = "名下货船 %d 艘，含待修和重建中的船只" % fleet.size()
	if not stations.is_empty():
		var names := PackedStringArray()
		for station in stations:
			names.append(station.display_name)
		tags.Station = "运营站点  " + "、".join(names)
	if not units.is_empty():
		tags.Military = "直属军事组织 %d 支" % units.size()
	if controlled > 0:
		tags.Holding = "直接或间接控制 %d 家企业" % controlled
	if minority > 0:
		tags.Investment = "直接参股 %d 家未控股企业" % minority
	if not direct.is_empty():
		tags.Charter = "本企业持有 %d 处有效治权" % direct.size()
	if not indirect.is_empty():
		tags.Subsidiary = "控股企业持有 %d 处有效治权" % indirect.size()
	if tags.is_empty():
		tags.Empty = "当前没有可识别的在营业务"


## 地理分布按船体计数。跃迁和重建时 well 可能仍指向上一个位置。
func fleet_distribution() -> Dictionary:
	var counts := {}
	for ship in fleet:
		var key := ship.well
		if ship.phase == ConvoyState.Phase.JUMPING:
			key = &"@jump"
		elif ship.phase == ConvoyState.Phase.REBUILD:
			key = &"@rebuild"
		counts[key] = counts.get(key,0) + 1
	return counts


func charter_note(state: UniverseState, region: RegionalState) -> String:
	var parts := PackedStringArray()
	if direct.has(region):
		parts.append("本企业直接持有")
	else:
		parts.append("控股企业持有  " + state.equity.title(region.holder))
	if not region.recognized:
		parts.append("未获承认")
	if region.deadline >= 0:
		parts.append("至 %s · 剩 %d 周期" % [
			GameCalendar.short_label(region.deadline),region.deadline-state.economy.cycle])
	else:
		parts.append("无固定期限")
	parts.append("可治理" if state.governance.can_manage(state,region) else "仅查看")
	return "  ·  ".join(parts)
