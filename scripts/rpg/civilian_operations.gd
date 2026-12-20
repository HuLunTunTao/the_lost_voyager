class_name CivilianOperations
extends RefCounted

## 路网调度、港务和返厂；不修改战斗角色、派遣战斗单位或消费武器配置。
const FIELD := &"glass_shoal"
const FIELD_TASK := &"weather_watch"
const TASKS := {
	&"ember_dock": { "well":&"ember_gate","station":&"ash_yard","label":"通航浮标巡检","severity":2 },
	&"summer_relief": { "well":&"ever_summer","station":&"shepherd","label":"港务补给支援","severity":1 },
	&"rim_weather": { "well":&"shattered_rim","station":&"shattered_outpost","label":"空间天气后的接驳巡检","severity":3 },
	FIELD_TASK: { "well":FIELD,"station":&"","label":"尘雾浮标民用监测","severity":0 },
}
const FREE_CYCLES := 12
const EXPEDITE_CYCLES := 3
const EXPEDITE_PARTS := 2

var jobs: Dictionary = {}
var incidents: Dictionary = {}
var field := {"status":0,"departures":0,"last_report":-1,"on_site":&""}
var next_id := 1

func _reply(ok: bool, reason: String) -> Dictionary:
	return {"ok":ok,"reason":reason}

func excluded(ship_id: StringName) -> bool:
	var job := jobs.get(ship_id) as CivilianJob
	return job!=null and job.phase!=CivilianJob.Phase.COMPLETE

func lost(ship_id: StringName) -> bool:
	var job := jobs.get(ship_id) as CivilianJob
	return job!=null and job.phase==CivilianJob.Phase.LOST

func _authority(s: UniverseState, well: StringName) -> StringName:
	var r := s.governance.region(well)
	return r.holder if r else &""

func permits_berth(s: UniverseState, org: StringName, site: StringName) -> bool:
	var station := s.get_station(site)
	if not station or not station.dockable or not s.market_for(site):
		return false
	var r := s.governance.region(s.station_well(site))
	return not r or (r.recognized and s.reputation.permits(r.holder,org))

## 仅访问已连接的井。每个重力井进入队列最多一次；不随部门数量扫描全量站点对。
func reachable(s: UniverseState, origin: StringName) -> Dictionary:
	if not s.get_well(origin): return {}
	var queue: Array[StringName] = [origin]
	var distances := {origin:0}
	var offset := 0
	while offset<queue.size():
		var key := queue[offset]
		offset += 1
		var node := s.get_well(key)
		for adjacent in node.connected_wells:
			if not distances.has(adjacent) and s.get_well(adjacent):
				queue.append(adjacent)
				distances[adjacent] = int(distances[key])+1
	return distances

## 公开在场状态来自同一派遣记录，不由场景载入/离开生成或重置。
func field_presence(s: UniverseState) -> Dictionary:
	var ship_id := StringName(field.on_site)
	var vessel := s.economy.fleet.ships.get(ship_id) as ConvoyState
	var job := jobs.get(ship_id) as CivilianJob
	var duty := vessel!=null and job!=null and job.well==FIELD and job.phase==CivilianJob.Phase.WORKING
	return {"ship":ship_id if duty else &"","name":vessel.title if duty else "",
		"status":int(field.status),"departures":int(field.departures),"last_report":int(field.last_report)}

func field_message(s: UniverseState) -> String:
	var here := field_presence(s)
	if not String(here.name).is_empty(): return "监测船在场  /  "+here.name
	return ["尘雾浮标在线 · 尚无值守船","民用支援船在途","民用现场监测","完成一轮监测 · 浮标持续在线","已提前撤回 · 浮标持续在线"][here.status]

func _worksite_open(s: UniverseState, company: StringName, task: Dictionary) -> bool:
	if task.station==&"":
		return task.well==FIELD and s.get_well(FIELD)!=null
	return permits_berth(s,company,task.station)

func status_in(well: StringName) -> String:
	for id in TASKS:
		var task: Dictionary = TASKS[id]
		if task.well!=well: continue
		var entry: Dictionary = incidents.get(id,{})
		if entry.get("resolved",false):
			return "%s · 已验收（第 %d 周期）" % [task.label,entry.last_cycle]
		if not entry.is_empty():
			return "%s · 民用船组正在处理" % task.label
		return "%s · 待分配民用服务" % task.label
	return ""

func _route_time(s: UniverseState, from_well: StringName, to_well: StringName) -> int:
	var hops: int = reachable(s,from_well).get(to_well,-1)
	return -1 if hops<0 else maxi(1,hops*2)

func _home(s: UniverseState, job: CivilianJob) -> StringName:
	var distances := reachable(s,job.arrived_well)
	if permits_berth(s,job.company,job.home) and distances.has(s.station_well(job.home)):
		return job.home
	var best := &""
	var count := 2147483647
	for well_id: StringName in distances:
		var hops := int(distances[well_id])
		if hops>count: continue
		var well := s.get_well(well_id)
		for station in well.stations:
			if permits_berth(s,job.company,station.station_id) and (hops<count or best==&"" or String(station.station_id)<String(best)):
				best = station.station_id
				count = hops
	return best

func _managed(s: UniverseState, actor: String, company: StringName) -> bool:
	var co := s.enterprise.company(s,company)
	return actor=="player" and co!=null and co.manager==actor

func available(s: UniverseState, id: StringName) -> bool:
	if not TASKS.has(id): return false
	if not incidents.has(id): return true
	return id==FIELD_TASK and field.status==3 and s.clock.cycle>=int(field.last_report)+24

func can_start(s: UniverseState, actor: String, company: StringName, ship_id: StringName, incident: StringName) -> Dictionary:
	var ship := s.economy.fleet.ships.get(ship_id) as ConvoyState
	if not _managed(s,actor,company) or not ship or ship.company!=company:
		return _reply(false,"不是当值经理或船只不在本组织")
	if not available(s,incident) or excluded(ship_id) or ship.phase!=ConvoyState.Phase.DOCKED or ship.waiting_repair:
		return _reply(false,"该船或该公共任务当前不可用")
	var task: Dictionary = TASKS[incident]
	if not _worksite_open(s,company,task) or not permits_berth(s,company,ship.station):
		return _reply(false,"目的区域或当前母港不接受民用任务")
	var travel := _route_time(s,ship.well,task.well)
	if travel<0: return _reply(false,"没有可达的民用航线")
	return {"ok":true,"reason":"","travel":travel}

func start(s: UniverseState, actor: String, company: StringName, ship_id: StringName, incident: StringName, notify := true) -> Dictionary:
	var allowed := can_start(s,actor,company,ship_id,incident)
	if not allowed.ok: return allowed
	var ship := s.economy.fleet.ships.get(ship_id) as ConvoyState
	var task: Dictionary = TASKS[incident]
	var travel: int = allowed.travel
	var job := CivilianJob.new()
	job.id = next_id
	next_id += 1
	job.ship = ship_id
	job.company = company
	job.site = task.station
	job.well = task.well
	job.home = ship.station
	job.arrived_well = ship.well
	job.incident = incident
	job.due = s.clock.cycle + travel
	jobs[ship_id] = job
	incidents[incident] = {"assigned":job.id,"company":company,"resolved":false,"last_cycle":s.clock.cycle}
	ship.planned_destination = &""
	ship.planned_station = &""
	ship.status = "民用派遣中"
	if incident==FIELD_TASK:
		field.status = 1
		field.departures += 1
	if notify: s.market_changed.emit()
	return _reply(true,"已派往指定区域，暂不接普通货单")

func recall_field(s: UniverseState, ship: StringName, reason: String) -> void:
	var job := jobs.get(ship) as CivilianJob
	if not job or job.incident!=FIELD_TASK or job.phase not in [CivilianJob.Phase.OUTBOUND,CivilianJob.Phase.WORKING]:
		return
	job.outcome = reason
	if incidents.get(FIELD_TASK,{}).get("assigned",0)==job.id:
		incidents.erase(FIELD_TASK)
		field.status = 4
		field.on_site = &""
	_depart_home(s,job)

func expedite(s: UniverseState, actor: String, company: StringName, ship_id: StringName) -> Dictionary:
	var job := jobs.get(ship_id) as CivilianJob
	if not _managed(s,actor,company) or not job or job.company!=company or job.phase!=CivilianJob.Phase.RECOVERING 			or job.expedited or s.clock.cycle+EXPEDITE_CYCLES>=job.due or s.docked_station_id!=job.home 			or not permits_berth(s,company,job.home):
		return _reply(false,"需本人停靠有效修复港，且尚未加速")
	var stock := s.cargo_qty(CivilianSupply.COMPONENT)
	if stock<EXPEDITE_PARTS: return _reply(false,"加速需货舱内 %d 组民用船舶零件" % EXPEDITE_PARTS)
	if stock==EXPEDITE_PARTS: s.cargo.erase(CivilianSupply.COMPONENT)
	else: s.cargo[CivilianSupply.COMPONENT] = stock-EXPEDITE_PARTS
	s._sync_cargo_quests()
	job.expedited = true
	job.due = s.clock.cycle+EXPEDITE_CYCLES
	s.market_changed.emit()
	return _reply(true,"已消耗零件；%d 周期后恢复使用" % EXPEDITE_CYCLES)

func advance(s: UniverseState) -> void:
	for id in jobs:
		var job := jobs[id] as CivilianJob
		if job.phase in [CivilianJob.Phase.COMPLETE,CivilianJob.Phase.LOST]:
			continue
		if job.phase==CivilianJob.Phase.RECOVERING and not permits_berth(s,job.company,job.home):
			_depart_home(s,job)
			continue
		if s.clock.cycle<job.due: continue
		var ship := s.economy.fleet.ships.get(id) as ConvoyState
		if not ship: continue
		match job.phase:
			CivilianJob.Phase.OUTBOUND:
				job.arrived_well = job.well
				job.phase = CivilianJob.Phase.WORKING
				job.due = s.clock.cycle+(6 if job.incident==FIELD_TASK else 2)
				if job.incident==FIELD_TASK:
					field.status = 2
					field.on_site = job.ship
			CivilianJob.Phase.WORKING:
				_complete_work(s,job,ship)
			CivilianJob.Phase.AWAITING_PORT:
				_depart_home(s,job)
			CivilianJob.Phase.RETURNING:
				if not permits_berth(s,job.company,job.home):
					_depart_home(s,job)
					continue
				job.arrived_well = s.station_well(job.home)
				ship.well = job.arrived_well
				ship.station = job.home
				if job.condition<100:
					job.phase = CivilianJob.Phase.RECOVERING
					job.due = s.clock.cycle+FREE_CYCLES
					ship.status = "港内免费修复"
				else:
					_finish_return(s,job,ship)
			CivilianJob.Phase.RECOVERING:
				if not permits_berth(s,job.company,job.home):
					_depart_home(s,job)
					continue
				_finish_return(s,job,ship)

func _complete_work(s: UniverseState, job: CivilianJob, ship: ConvoyState) -> void:
	var task: Dictionary = TASKS[job.incident]
	if not _worksite_open(s,job.company,task):
		job.outcome = "作业泊位已关闭；本次未完成，不记违约"
		incidents.erase(job.incident)
		_depart_home(s,job)
		return
	if job.incident==FIELD_TASK:
		field.status = 3
		field.on_site = &""
		field.last_report = s.clock.cycle
	var severity := int(task.severity)
	if severity==2:
		job.condition = 70
	elif severity==3:
		# 太空天气模拟，仅决定民用业务可用性，不会生成或操作战斗实体。
		job.condition = maxi(0,100-s.economy.rng.randi_range(55,108))
	if job.condition==0:
		job.phase = CivilianJob.Phase.LOST
		job.outcome = "空间天气造成完全报废；该船不会重新加入运营"
		ship.status = "已永久报废"
		incidents.erase(job.incident)
		return
	incidents[job.incident] = {"assigned":job.id,"company":job.company,"resolved":true,"last_cycle":s.clock.cycle}
	job.outcome = "完成现场巡检／支援" if job.condition==100 else "任务完成，但本船受损，须返港修复"
	var holder := _authority(s,job.well)
	if holder!=&"":
		s.reputation.record(s,holder,job.company,6,"现场民用服务已验收","civic/%d" % job.id)
	_depart_home(s,job)

func _depart_home(s: UniverseState, job: CivilianJob) -> void:
	job.home = _home(s,job)
	if job.home==&"":
		job.phase = CivilianJob.Phase.AWAITING_PORT
		job.due = s.clock.cycle+2
	else:
		job.phase = CivilianJob.Phase.RETURNING
		job.due = s.clock.cycle+_route_time(s,job.arrived_well,s.station_well(job.home))

func _finish_return(s: UniverseState, job: CivilianJob, ship: ConvoyState) -> void:
	job.phase = CivilianJob.Phase.COMPLETE
	job.condition = 100
	ship.status = "待派单"
	ship.ready_cycle = s.clock.cycle+1
