class_name RpgSaveGraph
extends RefCounted

## 协议只接收有限的值和固定脚本对应的字段；没有存档提供的类型名、路径、代码或场景会被加载。
const MARK := &"@voyager.object"
const MAX_DEPTH := 48
const MAX_VALUES := 2200000
var SCHEMA := {
	"universe": [UniverseState,"current_well_id docked_station_id last_well_entry_mode ledger people enterprise corporate_governance governance disputes peer_claims reputation civil_ops facilities military pins cargo _parked_ship_state active_ship_id active_ship_hp weapons_armed active_ship_weapon_ammo tablet last_tablet_app recruited_wingmates _retired_station_ids _station_serial _control_overrides _danger_overrides markets quests story_flags news_feed clock economy supply forge_commerce forge_refit refinery fabrication provisioning civic_affairs public_security enclave_watch facility_relief equity exchange venture feed net_tab last_station_id saved_flight"],
	"ledger": [AccountLedger,"balances history sources journal net sequence cycle"],
	"journal": [FundsJournal,"entries totals actors recorded"],
	"clock": [GameClock,"cycle seconds remainder"],
	"economy": [EconomySimulation,"fleet shortages raw_reserves"],
	"fleet": [ConvoySimulation,"ships"],
	"convoy": [ConvoyState,"id title company well destination station origin_station destination_station planned_station contract commodity capacity quantity cost phase remaining trip hp targeted attacked location velocity captain trip_captain origin fee waiting_repair history status ready_cycle planned_destination forecast"],
	"enterprise": [EnterpriseService,"offer inbox founded _number _vessel _message _ticket _used _sample"],
	"corporate": [CorporateGovernanceService,"proposals _next_id"],
	"proposal": [CompanyProposal,"id company kind candidate proposer body slot rule created_cycle deadline_cycle eligible ballots ballot_reasons no_representative status closed_cycle early reason"],
	"company": [CompanyState,"id title operating_result consolidated_result managed manager policy expansion auto_dividend auto_dividend_configured status realized paid payouts contributed last_dividend last_expansion completed stats"],
	"equity": [EquityGraph,"companies government_titles owners control operates revealed revision"],
	"exchange": [StockExchange,"prices positions history current trades"],
	"venture": [VentureSimulation,"active invested trials valuation series_a"],
	"feed": [SpaceNetFeed,"last_post reply_index _deliveries"],
	"person": [PersonState,"id title ambition risk social military_skill economy_skill administration_skill health_of_relation known willing job employer can_manage_enterprise vessel next_review decisions"],
	"governance": [GovernanceService,"regions governments _request_id _quotes influence_points tax_enabled"],
	"government": [GovernmentState,"leader capital default_service offices"],
	"region": [RegionalState,"well treasury holder kind authority_source recognized issuer start deadline term tax_bps share_bps service version pending reservation administrator assigning_manager mandate strategy strong weak improvement procurement_deliveries handover_service_remaining handover_service_periods handover_service_reference note periods terms activity"],
	"supply": [CivilianSupply,"deposit mined plant yard commissioned commissioned_for trace trace_seq extraction hull_serial delivered_hull procurement deadline procurement_seller procurement_term shipment_ref procurement_receipt last_cycle"],
	"forge_commerce": [ForgeCommerce,"phase batch due input_cost owned_inputs owned_output earned_total reinvested_total last_input last_sale"],
	"forge_refit": [PublicForgeRefit,"phase serial term title_revision filed review_at expires finish_at material_bill reserve_at_signing held custody receipt completed_at last_reason"],
	"industry": [IndustryOrder,"station inputs output quantity duration stage next_cycle batches"],
	"market": [StationMarketState,"station_id station_name company_id entries"],
	"quest": [RpgQuestState,"quest_id title description giver_person_id status progress target reward_credits reward_note"],
	"organization": [MilitaryOrganization,"id title superior office commander"],
	"tablet": [TabletSessionState,"running recent desktop service_station pages wallpaper widgets messages"],
	"messages": [TabletNotificationStore,"entries _serial"],
	"disputes": [JurisdictionDisputes,"cases next_id"],
	"dispute": [JurisdictionCase,"id well applicant incumbent awaiting term revision opened reply_after expires compensation service_periods status closed reason"],
	"refinery": [CivilianRefinery,"reserve harvested batch last_cycle"],
	"fabrication": [CivilianFabrication,"reserve reclaimed batch last_cycle"],
	"provisioning": [CivilianProvisioning,"stored orders last_cycle"],
	"civic_reputation": [CivicReputation,"scores events evidence"],
	"civil_operations": [CivilianOperations,"jobs incidents next_id field"],
	"civic_affairs": [CivicAffairs,"mandate restrictions current previous next_id qualified_for_alliance plans"],
	"civic_accord": [CivicAccord,"id first other awaiting representative grade phase revision term answer deadline starts ends first_left other_left note"],
	"civic_duty": [CivicDutyPlan,"company ship actor enabled repeat cap held price_paid home due job paid_job rounds note"],
	"public_security": [PublicSecurityOrder,"crews mandates docket serial pressure visits_resolved relation_state relation_scope relation_party relation_since truce_request truce_ends"],
	"public_security_crew": [PublicSecurityCrew,"id owner title location base target phase condition due progress expedited result completed"],
	"enclave_watch": [EnclaveWatch,"stage episode revision members entries next_at greeted reporter approved_by note"],
	"facility_relief": [FacilityRelief,"cases next_id served_episode units_used"],
	"facility_relief_case": [FacilityReliefCase,"id version phase owner operator authority period title_serial event offered floor review deadline paid note"],
	"civil_job": [CivilianJob,"id ship company site well home arrived_well incident phase condition due expedited outcome"],
	"peer_service": [GovernmentPeerService,"mandates cases relations next_id rack_liaison"],
	"rack_liaison": [RackLiaison,"project person authority signer well term evidence phase filed reviewed hearing referral"],
	"peer_claim": [PeerClaim,"id well claimant counterpart incumbent awaiting player_signatory term kind status revision amount opened answer_at deadline closed note"],
	"facility_registry": [FacilityRegistry,"titles offers next_id"],
	"facility_title": [FacilityTitle,"station owner serial date source"],
	"facility_offer": [FacilityOffer,"id station seller buyer awaiting revised title_serial compensation deadline answer_at status note"],
	"request": [TabletOpenRequest,"app source subject vessel trip filter_id page station_id well_id company_id term_id previous"],
}

var error := ""
var _budget := MAX_VALUES
var _tags := {}

func _init() -> void:
	for key in SCHEMA:
		_tags[SCHEMA[key][0]] = key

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
		for field in String(SCHEMA[key][1]).split(" "):
			fields[field] = encode(value.get(field),depth+1)
		if key == "government":
			var government := value as GovernmentState
			fields["profile_id"] = government.profile.id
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
	if fields.size() != expected.size() + int(key == "government"):
		return _bad("存档记录字段数不符：" + key)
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
			var id: Variant = fields.get("profile_id")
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
