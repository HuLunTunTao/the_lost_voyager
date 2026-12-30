class_name RpgSaveGraph
extends RefCounted

## 协议只接收有限的值和固定脚本对应的字段；没有存档提供的类型名、路径、代码或场景会被加载。
const CivilFields := preload("res://scripts/rpg/save/civil_field_contract.gd")
const MARK := &"@voyager.object"
const MAX_DEPTH := 48
const MAX_VALUES := 2200000
const RpgWorldRuntimeScript := preload("res://scripts/rpg/world_runtime.gd")
## 服务快照暂存在本次解码器中，等市场、地图和舰船配置就位再按依赖顺序恢复。
const SERVICE_RECORDS := ["trade_policy", "defense", "world"]
var _services := {}
var _pre_services: bool
var SCHEMA := {
	"universe": [UniverseState,"current_well_id docked_station_id last_well_entry_mode ledger people enterprise corporate_governance governance disputes peer_claims reputation civil_ops facilities military pins cargo _parked_ship_state active_ship_id active_ship_hp weapons_armed active_ship_weapon_ammo tablet last_tablet_app recruited_wingmates _retired_station_ids _station_serial _control_overrides _danger_overrides markets quests story_flags news_feed clock economy supply forge_commerce forge_refit refinery fabrication provisioning civic_affairs public_security enclave_watch facility_relief equity exchange venture feed net_tab last_station_id saved_flight defense trade_policy world"],
	"ledger": [AccountLedger,CivilFields.PERSISTED.ledger],
	"journal": [FundsJournal,CivilFields.PERSISTED.journal],
	"clock": [GameClock,CivilFields.PERSISTED.clock],
	"economy": [EconomySimulation,CivilFields.PERSISTED.economy],
	"fleet": [ConvoySimulation,CivilFields.PERSISTED.fleet],
	"convoy": [ConvoyState,CivilFields.PERSISTED.convoy],
	"enterprise": [EnterpriseService,CivilFields.PERSISTED.enterprise],
	"corporate": [CorporateGovernanceService,CivilFields.PERSISTED.corporate],
	"proposal": [CompanyProposal,CivilFields.PERSISTED.proposal],
	"company": [CompanyState,CivilFields.PERSISTED.company],
	"equity": [EquityGraph,CivilFields.PERSISTED.equity],
	"exchange": [StockExchange,CivilFields.PERSISTED.exchange],
	"venture": [VentureSimulation,CivilFields.PERSISTED.venture],
	"feed": [SpaceNetFeed,CivilFields.PERSISTED.feed],
	"person": [PersonState,CivilFields.PERSISTED.person],
	"governance": [GovernanceService,CivilFields.PERSISTED.governance],
	"government": [GovernmentState,CivilFields.PERSISTED.government],
	"region": [RegionalState,CivilFields.PERSISTED.region],
	"supply": [CivilianSupply,CivilFields.PERSISTED.supply],
	"forge_commerce": [ForgeCommerce,CivilFields.PERSISTED.forge_commerce],
	"forge_refit": [PublicForgeRefit,CivilFields.PERSISTED.forge_refit],
	"industry": [IndustryOrder,CivilFields.PERSISTED.industry],
	"market": [StationMarketState,CivilFields.PERSISTED.market],
	"quest": [RpgQuestState,CivilFields.PERSISTED.quest],
	"organization": [MilitaryOrganization,"id title superior office commander"],
	"tablet": [TabletSessionState,CivilFields.PERSISTED.tablet],
	"messages": [TabletNotificationStore,CivilFields.PERSISTED.messages],
	"disputes": [JurisdictionDisputes,CivilFields.PERSISTED.disputes],
	"dispute": [JurisdictionCase,CivilFields.PERSISTED.dispute],
	"refinery": [CivilianRefinery,CivilFields.PERSISTED.refinery],
	"fabrication": [CivilianFabrication,CivilFields.PERSISTED.fabrication],
	"provisioning": [CivilianProvisioning,CivilFields.PERSISTED.provisioning],
	"civic_reputation": [CivicReputation,CivilFields.PERSISTED.civic_reputation],
	"civil_operations": [CivilianOperations,CivilFields.PERSISTED.civil_operations],
	"civic_affairs": [CivicAffairs,CivilFields.PERSISTED.civic_affairs],
	"civic_accord": [CivicAccord,CivilFields.PERSISTED.civic_accord],
	"civic_duty": [CivicDutyPlan,CivilFields.PERSISTED.civic_duty],
	"public_security": [PublicSecurityOrder,"crews mandates docket serial pressure visits_resolved relation_state relation_scope relation_party relation_since truce_request truce_ends"],
	"public_security_crew": [PublicSecurityCrew,"id owner title location base target phase condition due progress expedited result completed"],
	"enclave_watch": [EnclaveWatch,"stage episode revision members entries next_at greeted reporter approved_by note"],
	"facility_relief": [FacilityRelief,CivilFields.PERSISTED.facility_relief],
	"facility_relief_case": [FacilityReliefCase,CivilFields.PERSISTED.facility_relief_case],
	"civil_job": [CivilianJob,CivilFields.PERSISTED.civil_job],
	"peer_service": [GovernmentPeerService,"mandates cases relations next_id rack_liaison"],
	"rack_liaison": [RackLiaison,"project person authority signer well term evidence phase filed reviewed hearing referral"],
	"peer_claim": [PeerClaim,"id well claimant counterpart incumbent awaiting player_signatory term kind status revision amount opened answer_at deadline closed note"],
	"facility_registry": [FacilityRegistry,CivilFields.PERSISTED.facility_registry],
	"facility_title": [FacilityTitle,CivilFields.PERSISTED.facility_title],
	"facility_offer": [FacilityOffer,CivilFields.PERSISTED.facility_offer],
	"request": [TabletOpenRequest,CivilFields.PERSISTED.request],
	"trade_policy": [RpgPolicyBook,"next_batch_id batches history next_history_seq version_log sources extras receipts patrol_demands events next_event_seq tick"],
	"defense": [RpgDefense,"tick serial orgs ships squads contracts observers relations orders garrison attacks pirates criminals"],
	"world": [RpgWorldRuntimeScript,"version seed available last_tick convoy_authority well_ids station_ids gate_ids ship_ids pilot_ids person_ids person_owner defense_rows native"],
}

var error := ""
var _budget := MAX_VALUES
var _tags := {}

func _init(pre_services := false) -> void:
	_pre_services = pre_services
	for key in SCHEMA:
		_tags[SCHEMA[key][0]] = key

func restore_services(state: UniverseState) -> bool:
	if _pre_services:
		return state.setup_services(true)
	for key: String in SERVICE_RECORDS:
		if not _services.has(key): return false
		var blob: Variant = decode(_services[key], state, 2)
		if not error.is_empty(): return false
		if key == "trade_policy": blob["schema"] = RpgPolicyBook.SCHEMA_VERSION
		if not state.get(key).restore(state, blob): return false
	return true

func _bad(message: String) -> Variant:
	if error.is_empty():
		error = message
	return null

func _bound(depth: int) -> bool:
	_budget -= 1
	return depth <= MAX_DEPTH and _budget >= 0 and error.is_empty()

func _key(value: Variant) -> bool:
	return typeof(value) in [TYPE_STRING,TYPE_STRING_NAME,TYPE_INT] or (value is NodePath and _local_node_path(value))

func _local_node_path(value: NodePath) -> bool:
	if value.is_absolute() or value.get_subname_count()!=0: return false
	for i in value.get_name_count():
		if value.get_name(i)==&"..": return false
	return true

func _scalar(data: Variant) -> bool:
	match typeof(data):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING, TYPE_STRING_NAME:
			return true
		TYPE_FLOAT:
			return is_finite(data)
		TYPE_NODE_PATH:
			return _local_node_path(data)
		TYPE_VECTOR2:
			return data.is_finite() or data == Vector2.INF
		TYPE_VECTOR2I, TYPE_COLOR, TYPE_RECT2, TYPE_RECT2I, TYPE_PACKED_STRING_ARRAY:
			return true
	return false

func encode(value: Variant, depth := 0) -> Variant:
	if not _bound(depth):
		return _bad("存档数据层级或大小超出限制")
	if _scalar(value):
		return value
	if value is Object:
		var key := String(_tags.get(value.get_script(),""))
		if key.is_empty():
			return _bad("存在不支持的运行时对象")
		var fields := {}
		if key in SERVICE_RECORDS:
			var blob: Variant = value.call("snapshot")
			if not blob is Dictionary:
				return _bad("服务快照无效：" + key)
			for field in String(SCHEMA[key][1]).split(" "):
				fields[field] = encode((blob as Dictionary).get(field),depth+1)
			return {MARK: key,"fields": fields}
		for field in String(SCHEMA[key][1]).split(" "):
			fields[field] = encode(value.get(field),depth+1)
		if key == "government":
			var government := value as GovernmentState
			fields[CivilFields.PROFILE_WIRE_KEY] = government.profile.id
		return {MARK:key,"fields":fields}
	if value is Dictionary:
		if value.has(MARK):
			return _bad("存档字段冲突")
		var row := {}
		for key in value:
			if not _key(key): return _bad("不支持的存档键")
			row[key] = encode(value[key],depth+1)
		return row
	if value is Array:
		var list := []
		for item in value:
			list.append(encode(item,depth+1))
		return list
	return _bad("不支持的存档值")

func decode(value: Variant, state: UniverseState, depth := 0) -> Variant:
	if not _bound(depth):
		return _bad("存档数据层级或大小超出限制")
	if _scalar(value):
		return value
	if value is Dictionary:
		if value.has(MARK):
			return _object(value,state,depth)
		var row := {}
		for key in value:
			if not _key(key): return _bad("非法存档键")
			row[key] = decode(value[key],state,depth+1)
		return row
	if value is Array:
		var list := []
		for item in value:
			list.append(decode(item,state,depth+1))
		return list
	return _bad("存档含不允许的值")

func _object(row: Dictionary, state: UniverseState, depth: int) -> Variant:
	if not row[MARK] is String or not SCHEMA.has(row[MARK]) or row.size() != 2 or not row.get("fields") is Dictionary:
		return _bad("未知的存档记录类型")
	var key: String = row[MARK]
	var fields: Dictionary = row.fields
	var expected := String(SCHEMA[key][1]).split(" ")
	if _pre_services:
		if key == "universe":
			for service in SERVICE_RECORDS: expected.remove_at(expected.find(service))
		elif key == "region":
			expected.remove_at(expected.find("protect_trade"))
	if fields.size() != expected.size() + CivilFields.extra_wire_count(key):
		return _bad("存档记录字段数不符：" + key)
	if key in SERVICE_RECORDS:
		if _pre_services or depth != 1 or _services.has(key): return _bad("服务记录位置无效：" + key)
		for field in expected:
			if not fields.has(field):
				return _bad("缺少存档字段：" + key + "/" + field)
		_services[key] = fields
		return state.get(key)
	var object := _make(key,fields,state,depth)
	if not object:
		return _bad("存档的配置或引用无效：" + key)
	for field in expected:
		if not fields.has(field):
			return _bad("缺少存档字段：" + key + "/" + field)
		var val: Variant = decode(fields[field],state,depth+1)
		if not error.is_empty() or not _assign(object,field,val):
			return _bad("存档字段类型无效：" + key + "/" + field)
	return object

func _make(key: String, fields: Dictionary, state: UniverseState, depth: int) -> Object:
	match key:
		"universe": return state if depth == 0 else null
		"company": return CompanyState.new(&"","")
		"person": return PersonState.new("","",50)
		"government":
			var id: Variant = fields.get(CivilFields.PROFILE_WIRE_KEY)
			if not id is StringName: return null
			var faction := state.factions.get(id) as WellFactionDef
			return GovernmentState.new(faction,&"") if faction and state.governance.governments.has(id) else null
		"region": return RegionalState.new(&"",&"",0)
		"industry": return IndustryOrder.new(&"",{},&"",0,1)
		"organization": return MilitaryOrganization.new(&"","",&"","")
		"request": return TabletOpenRequest.new(&"")
	return SCHEMA[key][0].new()

func _assign(target: Object, field: String, value: Variant) -> bool:
	var initial: Variant = target.get(field)
	if typeof(value) != typeof(initial):
		return false
	if initial is Object and value.get_script() != initial.get_script():
		return false
	if initial is Array and initial.is_typed():
		var typed: Array = initial.duplicate()
		typed.clear()
		var kind: int = typed.get_typed_builtin()
		for item in value:
			if typeof(item) != kind:
				return false
			if kind == TYPE_OBJECT and typed.get_typed_script() != null and item.get_script() != typed.get_typed_script():
				return false
			typed.append(item)
		target.set(field,typed)
	else:
		target.set(field,value)
	return true
