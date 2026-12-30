class_name RpgSaveValidation
extends RefCounted

const CameraZoom := preload("res://scripts/camera/camera_zoom.gd")

static func _whole(row: Dictionary, key: String, lo: int, hi: int) -> bool:
	return row.get(key) is int and row[key]>=lo and row[key]<=hi

static func check(s: UniverseState) -> String:
	if s.clock.seconds<0 or s.clock.cycle<0 or s.clock.cycle!=floori(float(s.clock.seconds)/GameClock.PERIOD) 			or s.clock.remainder<0 or s.clock.remainder>=1 or s.ledger.cycle!=s.clock.cycle:
		return "时钟"
	if not is_finite(s.camera_zoom) or s.camera_zoom<CameraZoom.MIN or s.camera_zoom>CameraZoom.MAX:
		return "镜头缩放"
	if s.trade_policy==null or s.defense==null or s.world==null:
		return "脚本服务缺失"
	if s.trade_policy.tick()<0 or s.defense.tick<0 or int(s.world.last_tick())<0:
		return "脚本服务时钟"
	if s.host_session == null or not s.host_session.has_method("validate_state"):
		return "房主会话快照缺失"
	var host_issue: String = s.host_session.validate_state(s)
	if not host_issue.is_empty():
		return "房主会话快照"
	for region_id in s.governance.regions:
		var policy_region := s.governance.regions[region_id] as RegionalState
		if policy_region!=null and not (policy_region.protect_trade is bool):
			return "保护贸易政策"
	if not s.get_well(s.current_well_id) or not s.active_loadout():
		return "当前位置或舰船"
	if not s.docked_station_id.is_empty():
		var berth := s.station_in(s.current_well_id,s.docked_station_id)
		if not berth or not berth.dockable: return "停靠站"
	if not s.saved_flight.is_empty():
		var pose := s.saved_flight
		if pose.get("well")!=s.current_well_id or not pose.get("position") is Vector2 or not pose.position.is_finite() 				or pose.position.length()>100000 or not pose.get("velocity") is Vector2 or not pose.velocity.is_finite() 				or not pose.get("rotation") is float or not is_finite(pose.rotation):
			return "航行位置"
	var result := _ledger(s.ledger)
	if not result.is_empty(): return result
	if not s.forge_commerce.valid_state(s): return "三叉私有制造与实收专账"
	if not s.forge_refit.valid_state(s): return "三叉公共堆架、施工领料或预算托管"
	if not s.ledger.balances.has("player") or not s.ledger.balances.has("escrow") or not PersonDirectory.validate(s).is_empty():
		return "玩家、托管账户或人物"
	if s.active_ship_hp<0 or s.active_ship_hp>s.active_loadout().hp_max or s.active_ship_weapon_ammo.size()!=4:
		return "舰船状态"
	for key in s.cargo:
		if not s.commodities.has(key) or not s.cargo[key] is int or s.cargo[key]<=0 or s.cargo[key]>10000:
			return "货舱"
	if s.used_cargo()>s.cargo_capacity():
		return "货舱容量"
	var issue := _market_reserves(s)
	if not issue.is_empty(): return issue
	issue = _quests(s)
	if not issue.is_empty(): return issue
	issue = _equity(s)
	if not issue.is_empty(): return issue
	var fares := 0
	for id in s.economy.fleet.ships:
		var ship := s.economy.fleet.ships[id] as ConvoyState
		if not ship or ship.id!=id or not s.equity.companies.has(ship.company) or s.equity.merged(ship.company) or not s.get_well(ship.well) 				or ship.phase<0 or ship.phase>ConvoyState.Phase.REBUILD or ship.quantity<0 or ship.trip<0 or ship.capacity<1 				or ship.quantity>ship.capacity or ship.fee<0 or ship.remaining<0 or ship.history.size()>20:
			return "船队"
		if ship.forecast.get("civil_lift",&"")==CivilianOreLift.ID:
			var stage: Variant = ship.forecast.get("service_stage")
			var hold: Variant = ship.forecast.get("hold",&"")
			if ship.id!=CivilianOreLift.VESSEL or ship.company!=CivilianOreLift.OPERATOR \
					or not hold is StringName or hold not in [&"",&"berth",&"capacity",&"margin"] \
					or stage not in [&"approach",&"delivery"] or (stage==&"approach" and ship.quantity!=0) \
					or (stage==&"delivery" and (ship.origin_station!=CivilianOreLift.FROM or ship.destination_station!=CivilianOreLift.TO \
						or ship.commodity!=CivilianOreLift.ITEM or ship.quantity<CivilianOreLift.MIN_BATCH)) \
					or (hold!=&"" and (stage!=&"delivery" or ship.phase!=ConvoyState.Phase.INBOUND)):
				return "灰烬补料航次"
		if ship.phase in [ConvoyState.Phase.OUTBOUND,ConvoyState.Phase.JUMPING,ConvoyState.Phase.INBOUND]:
			var same_well := ship.origin==ship.destination
			var valid_berth := same_well and ship.quantity==0 and not ship.origin_station.is_empty() 					and ship.origin_station!=ship.destination_station 					and s.station_in(ship.origin,ship.origin_station)!=null 					and s.station_in(ship.destination,ship.destination_station)!=null 					and s.get_station(ship.destination_station).dockable and s.market_for(ship.destination_station)!=null
			if not s.get_well(ship.origin) or not s.get_well(ship.destination) 					or (same_well and not valid_berth) 					or (ship.quantity>0 and not s.commodities.has(ship.commodity)):
				return "在途航次"
			fares += ship.fee
		elif ship.quantity!=0 or ship.fee!=0: return "靠泊航次"
	if fares != s.ledger.cash("escrow"): return "航费托管"
	for id in s.equity.companies:
		var co := s.equity.companies[id] as CompanyState
		if not co or co.id!=id or not s.ledger.balances.has(id) or co.policy<0 or co.policy>2 or co.paid<0 				or (not co.manager.is_empty() and not s.people.has(co.manager)):
			return "公司登记"
		# 已并入的空壳只保留登记、账户与历史流水；承继公司必须是仍在营的存续企业。
		if s.equity.merged(id):
			var heir := s.equity.survivor(id)
			if not co.manager.is_empty() or heir.is_empty() or heir==id or s.enterprise.active(s,String(heir))==null 					or not s.ledger.balances.has(heir):
				return "合并承继主体"
	for key in s.equity.operates:
		var operator: Variant = s.equity.operates[key]
		if not s.equity.companies.has(operator) or s.equity.merged(StringName(operator)):
			return "经营资产归属"
	for id in s.governance.regions:
		var r := s.governance.regions[id] as RegionalState
		if not r or r.well!=id or not s.get_well(id) or r.treasury!="treasury:"+String(id) or not s.ledger.balances.has(r.treasury) 				or not (s.governance.governments.has(r.holder) or s.equity.companies.has(r.holder)) or s.equity.merged(r.holder) 				or r.tax_bps<0 or r.tax_bps>GovernanceService.TAX_LIMIT or r.term<1 or r.service<0 or r.service>2:
			return "地方财政或治权"
	var rim := s.governance.region(JurisdictionDisputes.WELL)
	if not rim or not s.ledger.balances.has(JurisdictionDisputes.ACCOUNT) or rim.handover_service_remaining<0 			or rim.handover_service_remaining>JurisdictionDisputes.MAX_SERVICE or rim.handover_service_periods<0 			or s.ledger.cash(JurisdictionDisputes.ACCOUNT)!=rim.handover_service_remaining*JurisdictionDisputes.CIVIC_FARE:
		return "民事交接托管"
	var last := s.disputes.next_id
	var unresolved := 0
	for item: JurisdictionCase in s.disputes.cases:
		if item.id<1 or item.id>=last or item.well!=JurisdictionDisputes.WELL or item.status<0 				or item.status>JurisdictionCase.Status.SUPERSEDED or item.revision<1 or item.revision>6 				or item.compensation<0 or item.compensation>JurisdictionDisputes.MAX_FEE 				or item.service_periods<JurisdictionDisputes.MIN_SERVICE or item.service_periods>JurisdictionDisputes.MAX_SERVICE 				or not _organization(s,item.applicant) or not _organization(s,item.incumbent) 				or item.applicant==item.incumbent or item.awaiting not in [item.applicant,item.incumbent]:
			return "民事争议记录"
		unresolved += int(item.active())
		last = item.id
	if unresolved>1 or s.disputes.next_id<1 or s.disputes.cases.size()>JurisdictionDisputes.LIMIT:
		return "民事争议序号"
	var peer := s.peer_claims
	if not peer.valid_rack_state(s): return "三叉听证联络案卷或案件范围"
	if peer.cases.size()>GovernmentPeerService.LIMIT or peer.next_id<1:
		return "双边案记录数"
	var peer_id := peer.next_id
	var active_scopes := {}
	for event: PeerClaim in peer.cases:
		if event.id<=0 or event.id>=peer_id or event.kind<0 or event.kind>PeerClaim.Kind.INVITE 				or event.status<0 or event.status>PeerClaim.Status.SUPERSEDED or event.well not in GovernmentPeerService.SCOPES 				or event.claimant==event.counterpart or not s.governance.governments.has(event.claimant) 				or not s.governance.governments.has(event.counterpart) or event.awaiting not in [event.claimant,event.counterpart] 				or event.incumbent not in [event.claimant,event.counterpart] or event.amount<0 or event.amount>2500 				or (event.player_signatory!=&"" and event.player_signatory not in [event.claimant,event.counterpart]) 				or (event.kind==PeerClaim.Kind.INVITE and (event.amount!=0 or event.awaiting!=event.counterpart 					or event.player_signatory!=event.claimant)):
			return "双边案件或主体"
		if event.active():
			if active_scopes.has(event.well): return "同辖区存在两个待决案"
			active_scopes[event.well] = true
		peer_id = event.id
	for key in peer.relations:
		if key not in GovernmentPeerService.SCOPES or not peer.relations[key] is Dictionary 				or not _whole(peer.relations[key],"status",0,GovernmentPeerService.Relation.COOPERATION):
			return "双边关系范围"
		var row: Dictionary = peer.relations[key]
		if row.has("civil_dispute"):
			var standing: Variant = row.civil_dispute
			if (not standing is Dictionary or not _whole(standing,"term",1,2147483647)
					or not s.governance.governments.has(standing.get("holder",&""))):
				return "民事争议任期"
			var parties: Variant = standing.get("parties")
			if (not parties is Array or parties.size()!=2 or parties[0]==parties[1]
					or not s.governance.governments.has(parties[0]) or not s.governance.governments.has(parties[1])
					or not parties.has(standing.holder)):
				return "民事争议双方"
	for key in peer.mandates:
		if not s.governance.governments.has(key) or not peer.mandates[key] is bool:
			return "双边代表权"
	var property := s.facilities
	if property.next_id<1 or property.offers.size()>30:
		return "产权登记范围"
	var sequence := property.next_id
	var pending := {}
	for site in property.titles:
		var deed := property.titles[site] as FacilityTitle
		if not FacilityRegistry.ASSETS.has(site) or not deed or deed.station!=site or deed.serial<1 \
				or deed.date<0 or deed.date>s.clock.cycle or deed.source.is_empty() or not _organization(s,deed.owner) \
				or s.equity.merged(deed.owner):
			return "产权身份"
	for site in FacilityRegistry.ASSETS:
		if s.get_station(site) and not property.titles.has(site):
			return "缺少已登记的地上资产"
	for offer: FacilityOffer in property.offers:
		if offer.id<=0 or offer.id>=sequence or offer.status<0 or offer.status>FacilityOffer.Status.EXPIRED \
				or not property.titles.has(offer.station) or not _organization(s,offer.seller) or not _organization(s,offer.buyer) \
				or offer.seller==offer.buyer or offer.awaiting not in [offer.seller,offer.buyer] \
				or offer.compensation<1 or offer.compensation>6000 or offer.revised<1 or offer.revised>3 \
				or offer.title_serial<1 or offer.answer_at<2 or offer.deadline!=offer.answer_at+8:
			return "产权补偿提案"
		if offer.active():
			if pending.has(offer.station): return "同一民用资产存在两个待决报价"
			pending[offer.station] = true
		sequence = offer.id
	var refinery := s.refinery
	if refinery.reserve<0 or refinery.harvested<0 or refinery.reserve+refinery.harvested!=CivilianRefinery.CAPACITY 			or not _order(refinery.batch,CivilianRefinery.DEST,CivilianRefinery.FUEL,{CivilianRefinery.FEED:2,CivilianRefinery.ORE:1},3,1):
		return "民用燃料生产"
	var fabrication := s.fabrication
	if fabrication.reserve<0 or fabrication.reclaimed<0 or fabrication.reserve+fabrication.reclaimed!=CivilianFabrication.CAPACITY \
			or not _order(fabrication.batch,CivilianFabrication.DEST,CivilianFabrication.CHIPS, \
				{CivilianFabrication.FEED:2,CivilianFabrication.POWER:1},3,1):
		return "民用芯片生产"
	var production := s.provisioning
	if production.stored.size()!=CivilianProvisioning.SOURCES.size() or production.orders.size()!=CivilianProvisioning.RECIPES.size() \
			or production.last_cycle<0 or production.last_cycle>s.clock.cycle:
		return "民用工场登记"
	for key in CivilianProvisioning.SOURCES:
		var remaining: Variant = production.stored.get(key)
		if not remaining is int or remaining<0 or remaining>CivilianProvisioning.SOURCES[key].limit:
			return "仓源余额"
	for key in CivilianProvisioning.RECIPES:
		var definition: Dictionary = CivilianProvisioning.RECIPES[key]
		var order := production.orders.get(key) as IndustryOrder
		if not order or not _order(order,definition.site,definition.item,definition.inputs,definition.qty,1):
			return "民用生产批次"
	var field := s.civil_ops.field
	var scope := s.get_well(CivilianOperations.FIELD)
	if not scope or not scope.stations.is_empty() or not _whole(field,"status",0,4) or not _whole(field,"departures",0,1000000) \
			or not _whole(field,"last_report",-1,s.clock.cycle) or not field.get("on_site") is StringName:
		return "无站民用监测"
	if field.status==0 and (field.departures!=0 or field.last_report!=-1) \
			or field.status>0 and field.departures<1 or field.status==3 and field.last_report<0:
		return "监测工作阶段"
	if field.status==2:
		var field_job := s.civil_ops.jobs.get(field.on_site) as CivilianJob
		if not field_job or field_job.incident!=CivilianOperations.FIELD_TASK or field_job.phase!=CivilianJob.Phase.WORKING:
			return "民用在场船组"
	elif not (field.on_site as StringName).is_empty():
		return "缺少在场工作记录"
	var civic := s.civic_affairs
	if not s.ledger.balances.has(CivicAffairs.ESCROW) or civic.next_id<1 or civic.previous.size()>24 or civic.plans.size()>CivicAffairs.PLAN_LIMIT:
		return "公域援助登记"
	var treaty := civic.current
	if not _accord_valid(treaty,civic.next_id) or s.ledger.cash(CivicAffairs.ESCROW)!=treaty.first_left+treaty.other_left:
		return "共同援助承诺或预算"
	var order_of_records := treaty.id
	for past: CivicAccord in civic.previous:
		if past.id<1 or not _accord_valid(past,order_of_records) or past.pending() or past.phase==CivicAccord.Phase.ACTIVE:
			return "过往援助协议"
		order_of_records = past.id
	for key in civic.mandate:
		if not CivicAffairs.PARTIES.has(key) or civic.mandate[key]!=true: return "援助授权"
	for key in civic.restrictions:
		var row: Variant = civic.restrictions[key]
		if not CivicAffairs.PARTIES.has(key) or not row is Dictionary or not _whole(row,"cycle",0,s.clock.cycle) \
				or not row.get("reason") is String or row.reason.is_empty(): return "公开援助限制"
	for key in civic.plans:
		# 班表以船号为键：每艘船至多一张；所属公司必须是未并入的存续企业，且正是该船船东。
		var plan := civic.plans[key] as CivicDutyPlan
		var ship := s.economy.fleet.ships.get(key) as ConvoyState if plan else null
		if not plan or plan.ship!=key or plan.actor!=&"player" or not s.equity.companies.has(plan.company) or s.equity.merged(plan.company) \
				or not ship or ship.company!=plan.company or plan.cap<1 or plan.cap>500 or plan.held<0 or plan.held>3 \
				or plan.price_paid<0 or plan.price_paid>500 or plan.job<0 or plan.job>=s.civil_ops.next_id \
				or plan.rounds<0 or plan.due<0 or plan.paid_job<0 or plan.paid_job>=s.civil_ops.next_id:
			return "工作班表"
		if plan.job>0:
			var tracked := s.civil_ops.jobs.get(key) as CivilianJob
			if not tracked or tracked.id!=plan.job or tracked.incident!=CivilianOperations.FIELD_TASK: return "班表工作凭证"
	var security := s.public_security
	var enclave := s.get_well(PublicSecurityOrder.ENCLAVE)
	if not enclave or not enclave.stations.is_empty() or not enclave.connected_wells.has(CivilianOperations.FIELD) \
			or not s.get_well(CivilianOperations.FIELD).connected_wells.has(PublicSecurityOrder.ENCLAVE) \
			or security.crews.size()!=PublicSecurityOrder.MEMBERS.size() or security.pressure<0 or security.pressure>100 \
			or security.visits_resolved<0 or security.serial<1 or security.docket.size()>60 or security.relation_since<0 \
			or security.relation_since>s.clock.cycle or security.relation_state not in [PublicSecurityOrder.Relation.NEUTRAL, \
				PublicSecurityOrder.Relation.REGIONAL_WAR,PublicSecurityOrder.Relation.GLOBAL_WAR,PublicSecurityOrder.Relation.TRUCE]:
		return "区域公共秩序"
	if security.relation_state!=PublicSecurityOrder.Relation.NEUTRAL and (security.relation_scope not in PublicSecurityOrder.SCOPES \
			or not PublicSecurityOrder.PARTIES.has(security.relation_party)):
		return "政治状态作用域"
	if security.relation_state==PublicSecurityOrder.Relation.TRUCE and security.truce_ends<security.relation_since:
		return "停战期限"
	var offer := security.truce_request
	if not offer.is_empty() and (offer.size()!=6 or not PublicSecurityOrder.PARTIES.has(offer.get("from")) \
			or not PublicSecurityOrder.PARTIES.has(offer.get("to")) or offer.from==offer.to \
			or not _whole(offer,"date",0,s.clock.cycle) or not _whole(offer,"decision",offer.date+2,offer.date+2) \
			or not _whole(offer,"deadline",offer.date+8,offer.date+8) or offer.get("state")!=security.relation_state):
		return "公开停战提案"
	for id in security.mandates:
		if not PublicSecurityOrder.PARTIES.has(id) or security.mandates[id]!=true: return "公开安全授权"
	var latest := security.serial
	for row in security.docket:
		if not _whole(row,"id",1,latest-1) or not _whole(row,"date",0,s.clock.cycle) \
				or not PublicSecurityOrder.PARTIES.has(row.get("government")) or not s.get_well(row.get("well",&"")) \
				or not row.get("action") is StringName or not row.get("reason") is String or row.reason.is_empty():
			return "公共安保公示历史"
		latest = row.id
	var assignments := {}
	for id in security.crews:
		var crew := security.crews[id] as PublicSecurityCrew
		var seed: Variant = PublicSecurityOrder.MEMBERS.get(id)
		if not crew or not seed is Dictionary or crew.id!=id or crew.owner!=seed.owner or crew.title!=seed.title \
				or not s.get_well(crew.location) or crew.phase<0 or crew.phase>PublicSecurityCrew.Phase.LOST \
				or crew.condition<0 or crew.condition>100 or crew.due<0 or crew.progress<0 or crew.progress>16 or crew.completed<0:
			return "公共安保队籍"
		if (crew.phase==PublicSecurityCrew.Phase.LOST)!=(crew.condition==0): return "安保损失状态"
		if crew.phase in [PublicSecurityCrew.Phase.TRANSIT,PublicSecurityCrew.Phase.ON_DUTY]:
			if not PublicSecurityOrder.SITES.has(crew.target) or assignments.has(crew.target): return "安保值勤占用"
			assignments[crew.target] = true
	var watch := s.enclave_watch
	if watch.stage<EnclaveWatch.Stage.OBSERVED or watch.stage>EnclaveWatch.Stage.LAPSED or watch.episode<1 \
			or watch.revision<1 or watch.next_at<0 or watch.members.size()!=EnclaveWatch.CONTACTS.size() \
			or watch.entries.size()>36 or watch.note.is_empty() or watch.reporter not in [&"",&"player"] \
			or (watch.approved_by!=&"" and not PublicSecurityOrder.PARTIES.has(watch.approved_by)):
		return "公开联络值班"
	if (watch.stage in [EnclaveWatch.Stage.OBSERVED,EnclaveWatch.Stage.DEFERRED,EnclaveWatch.Stage.DECLINED]) != (watch.next_at==0):
		return "公开联络时间"
	if watch.stage in [EnclaveWatch.Stage.REPORTED,EnclaveWatch.Stage.RELIEVED,EnclaveWatch.Stage.LAPSED] and watch.reporter!=&"player":
		return "公开观察人"
	if (watch.stage==EnclaveWatch.Stage.RELIEVED)!=(watch.approved_by!=&""): return "确认证据"
	for role in EnclaveWatch.CONTACTS:
		var value: Variant = watch.members.get(role)
		var person_id: String = EnclaveWatch.CONTACTS[role].person
		if not value is int or value<0 or value>EnclaveWatch.Watch.STANDBY or PersonDirectory.for_interactable(role)!=person_id \
				or not s.people.has(person_id): return "沉沙湾名册与个人登记映射"
	for report in watch.entries:
		if not _whole(report,"epoch",1,watch.episode) or not _whole(report,"time",0,s.clock.cycle) \
				or not report.get("action") is StringName or not report.get("reason") is String or report.reason.is_empty():
			return "沉沙湾公示留档"
	var relief := s.facility_relief
	if relief.next_id<1 or relief.served_episode<0 or relief.served_episode>watch.episode or relief.units_used<0 \
			or relief.units_used>relief.served_episode or relief.cases.size()>24: return "设施民用维护记录"
	var rank := relief.next_id
	var active_count := 0
	var used_episodes := {}
	for item: FacilityReliefCase in relief.cases:
		if item.id<1 or item.id>=rank or item.version<1 or item.phase<0 or item.phase>FacilityReliefCase.Phase.INVALID \
				or not (s.equity.companies.has(item.owner) or s.governance.governments.has(item.owner)) \
				or not s.equity.companies.has(item.operator) or s.equity.merged(item.owner) or s.equity.merged(item.operator) \
				or not s.governance.governments.has(item.authority) \
				or item.period<1 or item.title_serial<1 or item.event<1 or item.event>watch.episode or item.offered<1 \
				or item.offered>500 or item.floor<1 or item.review<0 or item.deadline<0 or item.note.is_empty(): return "有偿维护权利记录"
		if item.pending(): active_count += 1
		if item.phase==FacilityReliefCase.Phase.APPLIED:
			if item.offered!=item.paid or item.event>relief.served_episode or used_episodes.has(item.event):
				return "重复或无预算维护"
			used_episodes[item.event] = true
		elif item.paid!=0: return "还未生效的维护不得付款"
		rank = item.id
	if active_count>1: return "重复维护通知"
	if s.reputation.events.size()>CivicReputation.LIMIT or s.reputation.evidence.size()>512:
		return "民事信誉记录范围"
	for observer in s.reputation.scores:
		if not CivicReputation.valid_actor(s,observer) or not s.reputation.scores[observer] is Dictionary:
			return "信誉观察者"
		for subject in s.reputation.scores[observer]:
			var rating: Variant = s.reputation.scores[observer][subject]
			if not CivicReputation.valid_actor(s,subject) or subject==observer or not rating is int or absi(rating)>100:
				return "信誉对象或数值"
	for id in s.civil_ops.jobs:
		var job := s.civil_ops.jobs[id] as CivilianJob
		var ship := s.economy.fleet.ships.get(id) as ConvoyState
		if not job or not ship or job.ship!=id or job.company!=ship.company or job.condition<0 or job.condition>100 				or job.phase<0 or job.phase>CivilianJob.Phase.LOST or job.id<=0 or job.id>=s.civil_ops.next_id 				or not CivilianOperations.TASKS.has(job.incident) or not s.get_well(job.well) or not s.get_well(job.arrived_well):
			return "民用派遣记录"
	var supply := s.supply
	if supply.deposit<0 or supply.mined<0 or supply.deposit+supply.mined!=480 or supply.yard.batches not in [0,1] 			or not _order(supply.yard,CivilianSupply.YARD,CivilianSupply.HULL,{CivilianSupply.COMPONENT:8},1,3) 			or not _order(supply.plant,CivilianSupply.PLANT,CivilianSupply.COMPONENT,{CivilianSupply.ORE:3,CivilianSupply.POWER:1},3,1):
		return "工业订单"
	var trace_problem := _supply_trace(s,supply)
	if not trace_problem.is_empty(): return trace_problem
	if supply.procurement<0 or supply.procurement>CivilianSupply.Procurement.EXPIRED or 			s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)!=(CivilianSupply.CONTRACT_TOTAL if supply.procurement==CivilianSupply.Procurement.OPEN else 0):
		return "公共订单托管"
	if not supply.shipment_ref.is_empty():
		var assigned := s.economy.fleet.ships.get(supply.shipment_ref.get_slice("/",0)) as ConvoyState
		if not assigned or supply.shipment_ref!="%s/%d" % [assigned.id,assigned.trip] or assigned.contract!=CivilianSupply.CONTRACT_ID:
			return "公共订单承运"
	return ""

## 市场身份、商品、库存报价与原料储量；按原调用位置顺序返回首个错误，成功返回空串。
static func _market_reserves(s: UniverseState) -> String:
	for id in s.markets:
		var m := s.markets[id] as StationMarketState
		if not m or not s.get_station(id) or m.station_id!=id or not s.equity.companies.has(m.company_id) or s.equity.merged(m.company_id):
			return "市场身份"
		for cid in m.entries:
			if not s.commodities.has(cid) or not m.entries[cid] is Dictionary: return "市场商品"
			var row: Dictionary = m.entries[cid]
			if not _whole(row,"stock",0,10000000) or not _whole(row,"target_stock",1,10000000) 					or not _whole(row,"base_price",1,10000000) or not row.get("bias") is float or row.bias<0.4 or row.bias>2.5:
				return "市场库存或报价"
	for site in s.economy.raw_reserves:
		if not s.economy.raw_reserves[site] is Dictionary:
			return "原料储量"
		for cid in s.economy.raw_reserves[site]:
			var raw: Variant = s.economy.raw_reserves[site][cid]
			if not s.commodities.has(cid) or not raw is int or raw<0 or raw>10000000:
				return "原料储量"
	return ""


## 任务与奖励状态；按原调用位置返回首个错误，成功返回空串。
static func _quests(s: UniverseState) -> String:
	for id in s.quests:
		var q := s.quests[id] as RpgQuestState
		if not q or q.quest_id!=id or q.status<0 or q.status>RpgQuestState.Status.COMPLETED or q.progress<0 or q.target<1:
			return "任务与奖励状态"
	return ""


## 股权行、比例与总数；按原调用位置返回首个错误，成功返回空串。
static func _equity(s: UniverseState) -> String:
	for id in s.equity.owners:
		if not s.equity.owners[id] is Dictionary: return "股权行"
		var shares := 0.0
		for holder in s.equity.owners[id]:
			var owned: Variant = s.equity.owners[id][holder]
			if not (owned is int or owned is float) or owned<0 or owned>EquityGraph.TOTAL:
				return "股权比例"
			shares += owned
		if not is_equal_approx(shares,EquityGraph.TOTAL): return "股份总数"
	return ""


static func _organization(s: UniverseState, id: StringName) -> bool:
	return s.equity.companies.has(id) or s.governance.governments.has(id)

static func _accord_valid(entry: CivicAccord, next: int) -> bool:
	if not entry or entry.id<0 or entry.id>=next or entry.phase<0 or entry.phase>CivicAccord.Phase.WITHDRAWN \
			or entry.revision<1 or entry.revision>8 or entry.first_left<0 or entry.other_left<0 or entry.first_left>36 or entry.other_left>36:
		return false
	if entry.id==0: return entry.phase==CivicAccord.Phase.ENDED and entry.first_left==0 and entry.other_left==0
	if not CivicAffairs.PARTIES.has(entry.first) or not CivicAffairs.PARTIES.has(entry.other) or entry.first==entry.other \
			or entry.awaiting not in [entry.first,entry.other] or entry.representative not in [entry.first,entry.other] \
			or (entry.pending() and entry.representative!=entry.first) \
			or entry.grade<0 or entry.grade>CivicAccord.Grade.MUTUAL_AID_ALLIANCE or entry.term<12 or entry.term>CivicAffairs.MAX_TERM:
		return false
	if entry.phase==CivicAccord.Phase.ACTIVE: return entry.starts>=0 and entry.ends==entry.starts+entry.term
	return entry.first_left==0 and entry.other_left==0

static func _order(order: IndustryOrder, site: StringName, item: StringName, input: Dictionary, qty: int, length: int) -> bool:
	return order.station==site and order.output==item and order.inputs==input and order.quantity==qty 		and order.duration==length and order.stage>=0 and order.stage<=IndustryOrder.Stage.COMPLETE 		and order.next_cycle>=0 and order.batches>=0

static func _ledger(ledger: AccountLedger) -> String:
	if ledger.sequence<0 or ledger.journal.recorded!=ledger.sequence:
		return "流水序号"
	var total := 0
	for account in ledger.balances:
		var amount: Variant = ledger.balances[account]
		if not amount is int or amount<0 or amount>AccountLedger.LIMIT or total>AccountLedger.LIMIT-amount 				or str(account).is_empty() or str(account).begins_with("sys:"):
			return "余额边界"
		total += amount
		if not ledger.history.get(account) is Array or ledger.history[account].size()>100 				or not ledger.journal.entries.get(account) is Array:
			return "余额账户无流水表"
	if total!=ledger.net: return "总账不平"
	var external := 0
	for key in ledger.sources:
		var amount: Variant = ledger.sources[key]
		if not String(key).begins_with("sys:") or not amount is int or amount < -AccountLedger.LIMIT or amount>AccountLedger.LIMIT:
			return "现金来源"
		external += amount
		if external < -AccountLedger.LIMIT*2 or external > AccountLedger.LIMIT*2: return "现金来源边界"
	if external!=ledger.net: return "现金来源不平"
	for id in ledger.history:
		var latest := ledger.sequence+1
		for row in ledger.history[id]:
			if not row is Dictionary or not _whole(row,"seq",1,latest-1) or not _whole(row,"amount",1,AccountLedger.LIMIT) 					or not row.get("src") is String or not row.get("dst") is String or (id!=row.src and id!=row.dst):
				return "流水损坏"
			latest = row.seq
	return ""

static func _supply_trace(s: UniverseState,supply: CivilianSupply) -> String:
	if supply.trace_seq<0 or supply.trace.size()>CivilianSupply.TRACE_LIMIT:
		return "民用工程流水数量"
	if not supply.commissioned_for.is_empty() and (not supply.commissioned or not s.equity.companies.has(supply.commissioned_for) or s.equity.merged(supply.commissioned_for)):
		return "货船工程委托企业"
	if not supply.extraction.is_empty():
		var extraction := supply.extraction
		if extraction.get("action")!=&"mine" or extraction.get("station")!=CivilianSupply.MINE or extraction.get("item")!=CivilianSupply.ORE \
				or not _whole(extraction,"id",1,supply.trace_seq) or not _whole(extraction,"cycle",0,s.clock.cycle) \
				or not _whole(extraction,"quantity",1,CivilianSupply.MINING_RATE) or extraction.get("total")!=supply.mined:
			return "开采出库汇总"
	var highest := supply.trace_seq+1
	for row in supply.trace:
		if not _whole(row,"id",1,highest-1) or not _whole(row,"cycle",0,s.clock.cycle) or not _whole(row,"quantity",1,1000000) \
				or not row.get("action") is StringName or not CivilianSupply.TRACE_ACTIONS.has(row.action) or row.action==&"mine" \
				or not row.get("station") is StringName or not row.get("item") is StringName or not row.get("actor") is StringName \
				or not row.get("origin") is StringName or not row.get("ref") is String or row.ref.is_empty() \
				or not _whole(row,"gross",0,AccountLedger.LIMIT) or not _whole(row,"tax",0,row.gross) \
				or not _whole(row,"net",0,row.gross) or not row.get("inputs") is Dictionary or not _whole(row,"batch",0,s.clock.cycle):
			return "民用工程流水条目"
		if not row.actor.is_empty() and row.actor!=&"player" and not s.equity.companies.has(row.actor):
			return "工程流水主体"
		if row.action in [&"buy",&"sell",&"delivery"]:
			if not CivilianSupply.TRADE_ITEMS.get(row.station,[]).has(row.item) or row.actor.is_empty() or row.gross<1 \
					or row.gross!=row.net+row.tax or not _trade_trace_ref(row):
				return "民用工程成交或到站引用"
		elif row.station in [CivilianSupply.PLANT,CivilianSupply.YARD,CivilianRefinery.DEST]:
			var order := supply.plant if row.station==CivilianSupply.PLANT else (s.refinery.batch if row.station==CivilianRefinery.DEST else supply.yard)
			if row.item!=order.output or row.quantity!=order.quantity or (row.action==&"materials" and row.inputs!=order.inputs):
				return "工程流水与正式生产配方不符"
		else:
			return "工程流水场站"
		highest = row.id
	return ""


static func _trade_trace_ref(row: Dictionary) -> bool:
	var reference: String = row.ref
	if reference.length()>160: return false
	match row.action:
		&"buy":
			return row.actor==&"player" and row.tax==0 and reference.begins_with("buy/%s/" % row.station) \
				and reference.get_slice("/",2).is_valid_int()
		&"sell":
			return row.actor==&"player" and (
				(reference==CivilianSupply.CONTRACT_ID and row.station==CivilianSupply.YARD)
				or (reference.begins_with("sale/%s/" % row.station) and reference.get_slice("/",2).is_valid_int()))
		&"delivery":
			return not row.origin.is_empty() and row.origin!=row.station and (
				(reference==CivilianSupply.CONTRACT_ID and row.station==CivilianSupply.YARD)
				or (reference.get_slice_count("/")==2 and reference.get_slice("/",1).is_valid_int()))
	return false
