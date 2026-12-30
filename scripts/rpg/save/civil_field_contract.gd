extends RefCounted

const NoticeLinks := preload("res://scripts/rpg/tablet/notification/tablet_notification_links.gd")

## 当前存档协议的民事记录。PERSISTED 的顺序也是写档顺序；改名、删项、改类型均须迁移。
## 只允许显式字段进入载荷；不因运行时反射发现新 var 就自动写盘。
const PERSISTED := {
	"ledger": "balances history sources journal net sequence cycle",
	"journal": "entries totals actors recorded",
	"clock": "cycle seconds remainder",
	"economy": "fleet shortages raw_reserves",
	"fleet": "ships",
	"convoy": "id title company well destination station origin_station destination_station planned_station contract commodity capacity quantity cost phase remaining trip hp targeted attacked location velocity captain trip_captain origin fee waiting_repair history status ready_cycle planned_destination forecast",
	"enterprise": "offer inbox founded _number _vessel _message _ticket _used _sample",
	"corporate": "proposals _next_id",
	"proposal": "id company kind candidate proposer body slot rule created_cycle deadline_cycle eligible ballots ballot_reasons no_representative status closed_cycle early reason",
	"company": "id title operating_result consolidated_result managed manager policy expansion auto_dividend auto_dividend_configured status realized paid payouts contributed last_dividend last_expansion completed stats",
	"equity": "companies government_titles owners control operates revealed revision",
	"exchange": "prices positions history current trades",
	"venture": "active invested trials valuation series_a",
	"feed": "last_post reply_index _deliveries",
	"person": "id title ambition risk social military_skill economy_skill administration_skill health_of_relation known willing job employer can_manage_enterprise vessel next_review decisions",
	"governance": "regions governments _request_id _quotes influence_points tax_enabled",
	"government": "leader capital default_service offices",
	"region": "well treasury holder kind authority_source recognized issuer start deadline term tax_bps share_bps service version pending reservation administrator assigning_manager mandate strategy strong weak improvement procurement_deliveries handover_service_remaining handover_service_periods handover_service_reference note periods terms activity protect_trade",
	"supply": "deposit mined plant yard commissioned commissioned_for trace trace_seq extraction hull_serial delivered_hull procurement deadline procurement_seller procurement_term shipment_ref procurement_receipt last_cycle",
	"forge_commerce": "phase batch due input_cost owned_inputs owned_output earned_total reinvested_total last_input last_sale",
	"forge_refit": "phase serial term title_revision filed review_at expires finish_at material_bill reserve_at_signing held custody receipt completed_at last_reason",
	"industry": "station inputs output quantity duration stage next_cycle batches",
	"market": "station_id station_name company_id entries",
	"disputes": "cases next_id",
	"dispute": "id well applicant incumbent awaiting term revision opened reply_after expires compensation service_periods status closed reason",
	"refinery": "reserve harvested batch last_cycle",
	"fabrication": "reserve reclaimed batch last_cycle",
	"provisioning": "stored orders last_cycle",
	"civic_reputation": "scores events evidence",
	"civil_operations": "jobs incidents next_id field",
	"civic_affairs": "mandate restrictions current previous next_id qualified_for_alliance plans",
	"civic_accord": "id first other awaiting representative grade phase revision term answer deadline starts ends first_left other_left note",
	"civic_duty": "company ship actor enabled repeat cap held price_paid home due job paid_job rounds note",
	"facility_relief": "cases next_id served_episode units_used",
	"facility_relief_case": "id version phase owner operator authority period title_serial event offered floor review deadline paid note",
	"civil_job": "id ship company site well home arrived_well incident phase condition due expedited outcome",
	"facility_registry": "titles offers next_id",
	"facility_title": "station owner serial date source",
	"facility_offer": "id station seller buyer awaiting revised title_serial compensation deadline answer_at status note",
	"quest": "quest_id title description giver_person_id status progress target reward_credits reward_note",
	"tablet": "running recent desktop service_station pages wallpaper widgets messages",
	"messages": "entries _serial",
	"request": "app source subject vessel trip filter_id page station_id well_id company_id term_id previous",
}

## 这些既有记录仍由各自原有协议管理。本阶段不接管它们；新增 tag 必须显式选择归属。
const OTHER_RECORDS := [
	"universe", "organization", "public_security", "public_security_crew",
	"enclave_watch", "peer_service", "rack_liaison", "peer_claim",
	"trade_policy", "defense", "world",
]

const PROFILE_WIRE_KEY := "profile_id"
# 跨边界的对象按 ID 重连，不把作者资源写进记录。值是现行协议的额外 wire 键。
const AUTHOR_REFERENCES := {"government": {"profile": PROFILE_WIRE_KEY}}
# 这些字段有意不由通用记录编解码；每个分类说明谁负责恢复它。
const ENVELOPE := {"economy": {"rng": "save_store 顶层 rng_seed / rng_state"}, "messages": NoticeLinks.FIELDS}
const DERIVED := {
	"equity": {"_cache": "由股权图查询重算", "_investments": "由 owners 反向索引重建"},
	"governance": {"_company_profiles": "由地区持有人资料按需重建"},
}
const RUNTIME := {"convoy": {"physical": "场景驱动权，读档后必须重新获取"}}

static func extra_wire_count(tag: String) -> int:
	return AUTHOR_REFERENCES.get(tag, {}).size()

## 只在开发/测试时审计。读写旧档绝不以当前反射列表代替协议。
static func audit_names(tag: String, declared: PackedStringArray) -> PackedStringArray:
	var errors := PackedStringArray()
	if not PERSISTED.has(tag):
		errors.append(tag + ": 未声明的民事记录")
		return errors
	var classified := {}
	for field in String(PERSISTED[tag]).split(" ", false):
		if classified.has(field):
			errors.append(tag + "/" + field + ": 持久字段重复")
		classified[field] = true
	for category: Dictionary in [AUTHOR_REFERENCES, ENVELOPE, DERIVED, RUNTIME]:
		for field: String in category.get(tag, {}):
			if classified.has(field):
				errors.append(tag + "/" + field + ": 状态有多个权威")
			classified[field] = true
	for field in declared:
		if not classified.has(field):
			errors.append(tag + "/" + field + ": 未声明状态归属")
	for field: String in classified:
		if not declared.has(field):
			errors.append(tag + "/" + field + ": 已声明但脚本不存在")
	return errors

static func _script_names(script: Script) -> PackedStringArray:
	var names := PackedStringArray()
	for property: Dictionary in script.get_script_property_list():
		if (int(property.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE) != 0:
			names.append(String(property.name))
	return names

static func audit_script(tag: String, script: Script) -> PackedStringArray:
	return audit_names(tag, _script_names(script))

## 混合根记录不整体接管，仅标记可独立验证的民事投影；不把其余字段误列为可丢弃。
const ROOT_PROJECTIONS := {
	"credits": "余额由 ledger 的 player 账户计算",
	"_stations": "由井与站点定义重建的 ID 索引",
	"_station_wells": "由同一目录重建的站点到井的索引",
	"_knowledge": "运行时服务；收藏及最近访问另由顶层载荷恢复",
}

# 本地作者定义不是玩家存档。只校验货物目录 ID；政府 record 的 profile_id 重连派系资料。
const ROOT_AUTHORED := {
	"commodities": "作者商品定义；catalog 仅核对 ID，不序列化资源",
	"factions": "政府配置注册的派系资料；政府记录按 profile_id 引用",
}
# 混合根字段由顶层载荷/本地配置共同还原，不能直接放入 state.fields。
const ROOT_ENVELOPE := {
	"universe_key": "顶层 universe 检查本地世界标识",
	"wells": "本地作者井为基底，catalog 核对 ID；world 叠加玩家可编辑的站点与井数据",
	"camera_zoom": "顶层载荷可选字段 camera_zoom；旧档缺省 1.0",
}
# 这些与目录相关的实例事实不能从默认配置或当前投影推回，必须恰好保存一次。
const ROOT_FACTS := {
	"ledger": "账本余额和实际过账",
	"markets": "实例市场库存与交易状态，不是商品定义",
	"_station_serial": "下一动态站点编号的计数基础",
	"_retired_station_ids": "不可重用的已退役站点 ID",
	"_control_overrides": "实例治权覆盖而非派系定义",
}

static func audit_root_projection(declared: PackedStringArray, persisted: PackedStringArray) -> PackedStringArray:
	var errors := PackedStringArray()
	var classified := {}
	for group: Dictionary in [ROOT_PROJECTIONS, ROOT_AUTHORED, ROOT_ENVELOPE, ROOT_FACTS]:
		for field: String in group:
			if classified.has(field):
				errors.append("universe/" + field + ": 民事根状态有多个权威")
			classified[field] = true
			var count := 1 if ROOT_FACTS.has(field) else 0
			if not declared.has(field) or persisted.count(field) != count:
				errors.append("universe/" + field + ": 根字段缺失或持久归属不符")
	return errors

## 用真实注册表审计全部民事记录；不实例化世界，不改玩家状态。
static func audit_registry(schema: Dictionary) -> PackedStringArray:
	var errors := PackedStringArray()
	var root: Variant = schema.get("universe")
	if root is Array and root.size() == 2 and root[0] is Script and root[1] is String:
		errors.append_array(audit_root_projection(_script_names(root[0]), String(root[1]).split(" ")))
	else:
		errors.append("universe: 无法验证民事投影边界")
	for tag: String in schema:
		if not PERSISTED.has(tag) and not tag in OTHER_RECORDS:
			errors.append(tag + ": 新记录未指定协议归属")
	for tag: String in PERSISTED:
		var row: Variant = schema.get(tag)
		if not row is Array or row.size() != 2 or not row[0] is Script or row[1] != PERSISTED[tag]:
			errors.append(tag + ": 编解码器与字段契约不一致")
			continue
		errors.append_array(audit_script(tag, row[0]))
	return errors
