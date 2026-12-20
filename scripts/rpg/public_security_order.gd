class_name PublicSecurityOrder
extends RefCounted

## 机构关系与太空公共秩序是虚构回合状态。不生成作战命令、武器或物理舰艇。
const ENCLAVE := &"silt_haven"
const AFFILIATION := "灰帆联合体（本作虚构海盗阵营）"
const SITES := [&"silt_haven",&"glass_shoal"]
const PARTIES := [&"qiming_civil",&"iron_civil"]
const SCOPES := [&"amber_forge",&"twin_tide"]
const MEMBERS := {
	&"qing_one":{"owner":&"qiming_civil","title":"启明通航保障一组","base":&"qiming_station","well":&"qiming_hub"},
	&"qing_two":{"owner":&"qiming_civil","title":"启明通航保障二组","base":&"tide_port","well":&"twin_tide"},
	&"iron_one":{"owner":&"iron_civil","title":"赤铁公共秩序一组","base":&"red_iron_station","well":&"red_iron_belt"},
	&"iron_two":{"owner":&"iron_civil","title":"赤铁公共秩序二组","base":&"forge_station","well":&"amber_forge"},
}
enum Relation { NEUTRAL, DISPUTE, REGIONAL_WAR, GLOBAL_WAR, TRUCE, ALLIANCE }
var crews: Dictionary = {}
var mandates: Dictionary = {}
var docket: Array[Dictionary] = []
var serial := 1
var pressure := 68
var visits_resolved := 0
var relation_state := Relation.NEUTRAL
var relation_scope: StringName
var relation_party: StringName
var relation_since := 0
var truce_request: Dictionary = {}
var truce_ends := 0

func _init() -> void:
	for id in MEMBERS:
		var seed: Dictionary = MEMBERS[id]
		var crew := PublicSecurityCrew.new()
		crew.id = id
		crew.owner = seed.owner
		crew.title = seed.title
		crew.base = seed.base
		crew.location = seed.well
		crews[id] = crew

func _reply(ok: bool, message: String) -> Dictionary:
	return {"ok":ok,"reason":message}

static func relation_title(status: int) -> String:
	return ["中立","局部争议","局部战争：公开政治标记","全面战争：公开政治标记","停战期","民用互助联盟"][status]

func relation(s: UniverseState) -> int:
	if relation_state in [Relation.REGIONAL_WAR,Relation.GLOBAL_WAR,Relation.TRUCE]:
		return relation_state
	for scope in SCOPES:
		if s.peer_claims.relation(scope)==GovernmentPeerService.Relation.LOCAL_DISPUTE:
			return Relation.DISPUTE
	if s.civic_affairs.posture(s)==CivicAffairs.Posture.MUTUAL_AID_ALLIANCE:
		return Relation.ALLIANCE
	return Relation.NEUTRAL

func _record(s: UniverseState, code: StringName, govt: StringName, zone: StringName, reason: String) -> void:
	docket.push_front({"id":serial,"date":s.clock.cycle,"action":code,"government":govt,"well":zone,"reason":reason})
	serial += 1
	if docket.size()>60: docket.pop_back()

func _other(id: StringName) -> StringName:
	return PARTIES[1] if id==PARTIES[0] else PARTIES[0]

func qualified(s: UniverseState, id: StringName) -> bool:
	if not PARTIES.has(id): return false
	var gov := s.governance.governments.get(id) as GovernmentState
	return gov!=null and (gov.leader==&"player" or gov.offices.get(&"administration",{}).get("holder","")=="player"
		or (mandates.has(id) and s.reputation.rating(id,&"player")>=12))

func authorize(s: UniverseState, actor: StringName, id: StringName) -> Dictionary:
	if actor!=&"player" or not PARTIES.has(id) or qualified(s,_other(id)) or s.reputation.rating(id,&"player")<12:
		return _reply(false,"只有具名信誉达到 +12 的独立本人可领取此公共值勤与政治登记授权")
	mandates[id] = true
	_record(s,&"mandate",id,ENCLAVE,"授予公共安全值勤及公开政治状态登记；不授权武力、治权接管或秘密行动")
	s.market_changed.emit()
	return _reply(true,"已登记独立授权")

func _verified(s: UniverseState, actor: StringName, id: StringName) -> bool:
	return actor==&"player" and qualified(s,id) and not qualified(s,_other(id))

func _rival_access(s: UniverseState, site: StringName) -> bool:
	if relation(s)==Relation.GLOBAL_WAR:
		return false
	if relation(s)==Relation.REGIONAL_WAR:
		return site!=relation_scope
	return true

func public_berth(s: UniverseState, party: StringName, station: StringName) -> bool:
	var site := s.get_station(station)
	if not site or not site.dockable or not s.market_for(station): return false
	var zone := s.station_well(station)
	var admin := s.governance.region(zone)
	if not admin or not admin.recognized or admin.kind!=RegionalState.Authority.GOVERNMENT:
		return false
	return (admin.holder==party or _rival_access(s,zone)) and s.reputation.permits(admin.holder,party)

func airspace_brief(s: UniverseState, zone: StringName) -> String:
	if zone!=ENCLAVE: return ""
	return "%s  ·  无常驻站／非认可治权\n公共通航压力 %d / 100  ·  已完成值守 %d 次" % [AFFILIATION,pressure,visits_resolved]

func escalate(s: UniverseState, actor: StringName, govt: StringName, zone: StringName, globally: bool, confirmed: bool) -> Dictionary:
	if not confirmed or not _verified(s,actor,govt) or not SCOPES.has(zone) or not truce_request.is_empty():
		return _reply(false,"须本方代表明确确认作用范围，且没有待签停战")
	var parties := s.peer_claims.available_pair(s,zone)
	if not parties.has(govt):
		return _reply(false,"此区域没有本方可参加的公开两方争议")
	if globally:
		if relation_state!=Relation.REGIONAL_WAR or relation_scope!=zone or relation_party!=govt or s.clock.cycle-relation_since<4:
			return _reply(false,"仅本方原登记人在同一局部状态维持四周期后，可再次明确升级")
		relation_state = Relation.GLOBAL_WAR
	else:
		if relation_state!=Relation.NEUTRAL or s.peer_claims.relation(zone)!=GovernmentPeerService.Relation.LOCAL_DISPUTE:
			return _reply(false,"本区必须实际存在未调缓争议；停战和已生效的标记不会自动升级")
		relation_state = Relation.REGIONAL_WAR
	relation_scope = zone
	relation_party = govt
	relation_since = s.clock.cycle
	var note := "明确登记政治状态；只限制涉及的双方公共安保泊位，不改变普通贸易、治权或武力行为"
	_record(s,&"global" if globally else &"regional",govt,zone,note)
	s.market_changed.emit()
	return _reply(true,note)

func ask_truce(s: UniverseState, actor: StringName, govt: StringName) -> Dictionary:
	if not _verified(s,actor,govt) or relation_state not in [Relation.REGIONAL_WAR,Relation.GLOBAL_WAR] or not truce_request.is_empty():
		return _reply(false,"须独立代表且存在明确冲突；只能有一份待签停战")
	truce_request = {"from":govt,"to":_other(govt),"date":s.clock.cycle,"decision":s.clock.cycle+2,
		"deadline":s.clock.cycle+8,"state":relation_state}
	_record(s,&"truce_offer",govt,relation_scope,"停战请求已公开；对方回应前仍适用原权限")
	s.market_changed.emit()
	return _reply(true,"等待对方正式回应，原状态仍有效")

func _resolve_truce(s: UniverseState) -> void:
	if truce_request.is_empty(): return
	var signer := StringName(truce_request.from)
	if s.clock.cycle>=int(truce_request.deadline) or not qualified(s,signer) or qualified(s,_other(signer)):
		_record(s,&"truce_unconfirmed",signer,relation_scope,"停战未获独立确认，原政治状态保留")
		truce_request.clear()
	elif s.clock.cycle>=int(truce_request.decision):
		# 虚构对手的明确民事同意规则；不是物理战斗结算。
		var opponent := _other(signer)
		if s.reputation.permits(opponent,signer):
			relation_state = Relation.TRUCE
			relation_since = s.clock.cycle
			truce_ends = s.clock.cycle+24
			_record(s,&"truce_agreed",opponent,relation_scope,"双方停战 24 周期；恢复公用泊位，不转移当地治理或财产")
		else:
			_record(s,&"truce_declined",opponent,relation_scope,"对方公开拒绝；维持当前公用通行条件")
		truce_request.clear()

func _closest(s: UniverseState, crew: PublicSecurityCrew) -> StringName:
	var links := s.civil_ops.reachable(s,crew.location)
	if public_berth(s,crew.owner,crew.base) and links.has(s.station_well(crew.base)): return crew.base
	var found := &""
	var count := 9999999
	for well in links:
		if int(links[well])>count: continue
		for station: WellStationDef in s.get_well(well).stations:
			if public_berth(s,crew.owner,station.station_id) and (int(links[well])<count or found==&"" or String(station.station_id)<String(found)):
				found = station.station_id
				count = links[well]
	return found

func outlook(s: UniverseState, crew: PublicSecurityCrew, zone: StringName) -> Dictionary:
	var distance: int = s.civil_ops.reachable(s,crew.location).get(zone,-1)
	return {"reachable":distance>=0,"cycles":maxi(1,2*distance),"base":_closest(s,crew),
		"pressure":pressure if zone==ENCLAVE else 18}

func assign(s: UniverseState, actor: StringName, id: StringName, zone: StringName) -> Dictionary:
	var crew := crews.get(id) as PublicSecurityCrew
	if not crew or not _verified(s,actor,crew.owner) or not SITES.has(zone) or crew.condition<=0 \
			or crew.phase not in [PublicSecurityCrew.Phase.READY,PublicSecurityCrew.Phase.TRANSIT,PublicSecurityCrew.Phase.ON_DUTY]:
		return _reply(false,"该组织、目标或值班阶段不能授权排班")
	if crew.target==zone and crew.phase in [PublicSecurityCrew.Phase.TRANSIT,PublicSecurityCrew.Phase.ON_DUTY]:
		return _reply(false,"同一区域已经登记，不重置任务")
	for other: PublicSecurityCrew in crews.values():
		if other!=crew and other.target==zone and other.phase in [PublicSecurityCrew.Phase.TRANSIT,PublicSecurityCrew.Phase.ON_DUTY]:
			return _reply(false,"该公域已经有值勤队，不重复占用")
	var view := outlook(s,crew,zone)
	if not view.reachable or view.base==&"": return _reply(false,"无可达通航路线或可接受的非敌对回港泊位")
	var action := &"assigned" if crew.phase==PublicSecurityCrew.Phase.READY else &"reassigned"
	crew.target = zone
	crew.phase = PublicSecurityCrew.Phase.TRANSIT
	crew.due = s.clock.cycle+view.cycles
	crew.progress = 0
	crew.expedited = false
	crew.result = "已授权通航值勤；不生成作战或武器命令"
	_record(s,action,crew.owner,zone,crew.result)
	s.market_changed.emit()
	return _reply(true,crew.result)

func withdraw(s: UniverseState, actor: StringName, id: StringName) -> Dictionary:
	var crew := crews.get(id) as PublicSecurityCrew
	if not crew or not _verified(s,actor,crew.owner) or crew.phase not in [PublicSecurityCrew.Phase.TRANSIT,PublicSecurityCrew.Phase.ON_DUTY]:
		return _reply(false,"只能由有效代表撤回正在部署的本队")
	crew.result = "主动撤回；未将未完成活动误记为胜利"
	_record(s,&"withdrawn",crew.owner,crew.target,crew.result)
	_home(s,crew)
	s.market_changed.emit()
	return _reply(true,crew.result)

func expedite(s: UniverseState, actor: StringName, id: StringName) -> Dictionary:
	var crew := crews.get(id) as PublicSecurityCrew
	if not crew or not _verified(s,actor,crew.owner) or crew.phase!=PublicSecurityCrew.Phase.REPAIR or crew.expedited \
			or s.docked_station_id!=crew.base or not public_berth(s,crew.owner,crew.base) or s.clock.cycle+3>=crew.due:
		return _reply(false,"须本人在同一有效修复港，仍有可缩短的免费修复时间")
	var supplies := s.cargo_qty(CivilianSupply.COMPONENT)
	if supplies<2: return _reply(false,"需要货舱内真实的两组民用船舶零件")
	if supplies==2: s.cargo.erase(CivilianSupply.COMPONENT)
	else: s.cargo[CivilianSupply.COMPONENT] = supplies-2
	s._sync_cargo_quests()
	crew.expedited = true
	crew.due = s.clock.cycle+3
	_record(s,&"repair_supplies",crew.owner,crew.location,"已消耗两组民用物资，三周期后恢复；没有重复复活")
	s.market_changed.emit()
	return _reply(true,"修复缩短为 3 周期")

func _home(s: UniverseState, crew: PublicSecurityCrew) -> void:
	crew.base = _closest(s,crew)
	crew.target = &""
	if crew.base==&"":
		crew.phase = PublicSecurityCrew.Phase.AWAITING_PORT
		crew.due = s.clock.cycle+2
	else:
		crew.phase = PublicSecurityCrew.Phase.RETURNING
		crew.due = s.clock.cycle+maxi(1,2*int(s.civil_ops.reachable(s,crew.location).get(s.station_well(crew.base),1)))

func _progress(s: UniverseState, crew: PublicSecurityCrew) -> void:
	# 虚构秩序计分，不模拟实体接触。公开压力只驱动可解释的任务磨损。
	var difficulty := pressure if crew.location==ENCLAVE else 18
	var fatigue := 32 if difficulty>=94 else (17 if difficulty>=62 else 7)
	crew.progress += clampi(ceili(float(crew.condition)/28.0),1,4)
	crew.condition = maxi(0,crew.condition-fatigue)
	if crew.condition==0:
		crew.phase = PublicSecurityCrew.Phase.LOST
		crew.target = &""
		crew.result = "抽象值勤资源永久损失；不可复原"
		_record(s,&"loss",crew.owner,crew.location,crew.result)
		return
	if crew.progress>=8:
		if crew.location==ENCLAVE:
			pressure = maxi(0,pressure-20)
			visits_resolved += 1
			s.enclave_watch.confirm_relief(s,crew)
		crew.completed += 1
		crew.result = "公共安全任务通过验收，范围仅限本站区；队伍回港修复"
		_record(s,&"completed",crew.owner,crew.location,crew.result)
		_home(s,crew)
	else:
		crew.due = s.clock.cycle+1

func advance(s: UniverseState) -> void:
	_resolve_truce(s)
	if relation_state==Relation.TRUCE and s.clock.cycle>=truce_ends:
		_record(s,&"truce_term",relation_party,relation_scope,"停战期结束；以现有争议或合作记录重新计算公共关系，不自动升级")
		relation_state = Relation.NEUTRAL
		relation_scope = &""
		relation_party = &""
		truce_ends = 0
	if s.clock.cycle%8==0: pressure = mini(100,pressure+1)
	for crew: PublicSecurityCrew in crews.values():
		if crew.phase in [PublicSecurityCrew.Phase.READY,PublicSecurityCrew.Phase.LOST]: continue
		if crew.phase==PublicSecurityCrew.Phase.REPAIR and not public_berth(s,crew.owner,crew.base):
			_home(s,crew)
			continue
		if s.clock.cycle<crew.due: continue
		match crew.phase:
			PublicSecurityCrew.Phase.TRANSIT:
				crew.location = crew.target
				crew.phase = PublicSecurityCrew.Phase.ON_DUTY
				crew.due = s.clock.cycle+1
			PublicSecurityCrew.Phase.ON_DUTY:
				_progress(s,crew)
			PublicSecurityCrew.Phase.AWAITING_PORT:
				_home(s,crew)
			PublicSecurityCrew.Phase.RETURNING:
				if not public_berth(s,crew.owner,crew.base):
					_home(s,crew)
					continue
				crew.location = s.station_well(crew.base)
				crew.phase = PublicSecurityCrew.Phase.REPAIR if crew.condition<100 else PublicSecurityCrew.Phase.READY
				crew.due = s.clock.cycle+12 if crew.phase==PublicSecurityCrew.Phase.REPAIR else 0
			PublicSecurityCrew.Phase.REPAIR:
				crew.condition = 100
				crew.phase = PublicSecurityCrew.Phase.READY
				crew.due = 0
