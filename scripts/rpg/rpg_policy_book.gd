class_name RpgPolicyBook
extends RefCounted

const PolicyDefinition := preload("res://scripts/rpg/rpg_policy_definition.gd")

## 政府政策登记、增量批次事务与生效版本记录。现行值只写入 RegionalState 与执行器；草案不进入本对象。
signal policy_submitted(batch: Dictionary)
signal policies_changed(government_id: StringName, wells: Array, batch_id: int)
signal patrol_demand_changed(government_id: StringName, well_id: StringName, enabled: bool)
signal batch_settled(batch: Dictionary)

const SCHEMA_VERSION := 1
const TAX := &"tax_rate"
const SERVICE := &"service_level"
const PROTECT_TRADE := &"protect_trade"
const PERM_GOVERNANCE := &"regional_governance"
const PERM_LEGISLATURE := &"government_legislature"
const KIND_GOVERNMENT := "government"
const KIND_ENTERPRISE := "enterprise"
const AUTHORITY_GOVERNMENT := "government"
const AUTHORITY_ENTERPRISE := "enterprise"
const CATEGORY_ALL := "全部"
const CATEGORY_FINANCE := "财政"
const CATEGORY_PUBLIC := "公共服务"
const CATEGORY_TRADE := "贸易与治安"
const RULE_TAX := &"regional_tax"
const RULE_SERVICE := &"regional_service"
const RULE_PROTECT_TRADE := &"protect_trade"
const STATUS_PENDING := "pending"
const STATUS_EFFECTIVE := "effective"
const STATUS_VOID := "void"
const STATUS_WITHDRAWN := "withdrawn"
const MAX_EVENTS := 512
const RESERVED_DEFAULTS := {
	"defaults": {},
	"overrides": {},
	"temporary": false,
	"expires_cycle": -1,
	"budget_cap": -1,
	"conditions": {},
}

static var _fallback_books: Dictionary = {}

var _state_ref: WeakRef
var _definitions: Array[PolicyDefinition] = []
var _definition_index: Dictionary = {}
var _rules: Dictionary = {}
var _conditions: Dictionary = {}
var _batches: Array[Dictionary] = []
var _history: Array[Dictionary] = []
var _version_log: Dictionary = {}
var _sources: Dictionary = {}
var _extras: Dictionary = {}
var _receipts: Dictionary = {}
var _patrol_demands: Dictionary = {}
var _events: Array[Dictionary] = []
var _next_batch_id := 1
var _next_history_seq := 1
var _next_event_seq := 1
var _tick := 0

static func batch_wells(batch: Dictionary) -> Array[StringName]:
	var wells: Array[StringName] = []
	for well in batch.get("wells", []):
		wells.append(StringName(well))
	return wells

## 同一井多个改动只计一次版本。
static func affected_wells(changes: Variant) -> Array:
	var wells: Array = []
	if changes is Array:
		for change in changes:
			if change is Dictionary:
				var well := StringName(String(change.get("well", "")))
				if not well.is_empty() and not wells.has(well):
					wells.append(well)
	return wells

## 取得本次会话的权威政策簿：优先使用协调端注入的 UniverseState.trade_policy，未注入时按世界状态懒建兼容实例。
static func for_state(s: UniverseState) -> RpgPolicyBook:
	if s == null:
		return null
	var injected: Variant = s.get("trade_policy")
	if injected is RpgPolicyBook:
		if not (injected as RpgPolicyBook).is_bound_to(s):
			(injected as RpgPolicyBook).setup(s)
		return injected
	var key := s.get_instance_id()
	var reference: Variant = _fallback_books.get(key)
	var book: RpgPolicyBook = reference.get_ref() as RpgPolicyBook if reference is WeakRef else null
	if book == null:
		if _fallback_books.size() > 64:
			for id: Variant in _fallback_books.keys():
				var other: Variant = _fallback_books[id]
				if not other is WeakRef or (other as WeakRef).get_ref() == null:
					_fallback_books.erase(id)
		book = RpgPolicyBook.new()
		book.setup(s)
		_fallback_books[key] = weakref(book)
		# 过渡期未注入字段时同步镜像到 meta，供防务等模块按同一政策簿只读查询。
		if not s.has_meta("trade_policy"):
			s.set_meta("trade_policy", book)
	return book

func setup(s: UniverseState) -> void:
	_state_ref = weakref(s) if s != null else null
	_definitions.clear()
	_definition_index.clear()
	_rules.clear()
	_conditions.clear()
	_batches.clear()
	_history.clear()
	_version_log.clear()
	_sources.clear()
	_extras.clear()
	_receipts.clear()
	_patrol_demands.clear()
	_events.clear()
	_next_batch_id = 1
	_next_history_seq = 1
	_next_event_seq = 1
	_tick = 0
	_register_builtin_definitions()
	if s != null:
		_ensure_logs(s)

func is_bound_to(s: UniverseState) -> bool:
	return s != null and _state_ref != null and _state_ref.get_ref() == s

## 读档若由通用编解码器直接写入字段，可在之后调用本方法重新绑定世界并补齐初始版本记录。
func bind_state(s: UniverseState) -> void:
	_state_ref = weakref(s) if s != null else null
	if s != null:
		if _definitions.is_empty():
			_register_builtin_definitions()
		_ensure_logs(s)
		for region_id: Variant in s.governance.regions:
			var region := s.governance.regions[region_id] as RegionalState
			if region != null:
				region.sync_pending_view()

func state() -> UniverseState:
	return _state_ref.get_ref() as UniverseState if _state_ref != null else null

## 世界步推进接口：记录绝对 60Hz 整数步供回执与失效说明使用；生效本身在周期边界由 begin_period 触发。
func advance(_s: UniverseState, tick: int) -> void:
	if tick < 0:
		return
	_tick = maxi(_tick, tick)

func tick() -> int:
	return _tick

# ---------------------------------------------------------------------------
# 政策登记

func _register_builtin_definitions() -> void:
	_register_rule(RULE_TAX)
	_register_rule(RULE_SERVICE)
	_register_rule(RULE_PROTECT_TRADE)
	var tax := PolicyDefinition.new()
	tax.policy_id = TAX
	tax.category = CATEGORY_FINANCE
	tax.title = "交易税率"
	tax.description = "按辖区对商品交易与民用销售征税，沿用区域税率与既有成交结算；0%～8%，每次 1 个百分点。"
	tax.applicable_authority = PackedStringArray([AUTHORITY_GOVERNMENT, AUTHORITY_ENTERPRISE])
	tax.permission = PERM_GOVERNANCE
	tax.value_type = &"int_range"
	tax.default_value = 0
	tax.min_value = 0
	tax.max_value = GovernanceService.TAX_LIMIT
	tax.step = 100
	tax.unit = "%"
	tax.rule_id = RULE_TAX
	tax.preview_rule = &"tax"
	tax.order = 10
	tax.reserved_fields = PackedStringArray(["defaults", "overrides", "temporary", "expires_cycle", "budget_cap", "conditions"])
	_push_definition(tax)
	var service := PolicyDefinition.new()
	service.policy_id = SERVICE
	service.category = CATEGORY_PUBLIC
	service.title = "公共服务"
	service.description = "公共安保与服务档位：节约 0 Cr、标准 2 Cr、充足 5 Cr / 周期，沿用现有服务结算与治安改善规则。"
	service.applicable_authority = PackedStringArray([AUTHORITY_GOVERNMENT, AUTHORITY_ENTERPRISE])
	service.permission = PERM_GOVERNANCE
	service.value_type = &"enum"
	service.default_value = 1
	service.options = [
		{"value": 0, "label": "节约"},
		{"value": 1, "label": "标准"},
		{"value": 2, "label": "充足"},
	]
	service.rule_id = RULE_SERVICE
	service.preview_rule = &"service"
	service.order = 20
	service.reserved_fields = PackedStringArray(["defaults", "overrides", "temporary", "expires_cycle", "budget_cap", "conditions"])
	_push_definition(service)
	var trade := PolicyDefinition.new()
	trade.policy_id = PROTECT_TRADE
	trade.category = CATEGORY_TRADE
	trade.title = "保护贸易"
	trade.description = "开启后，当地政府为辖区受袭的本方、友好与中立商船追究责任并调度可用执法力量；明确敌对不在保护范围，发布政策不等于现场已有执法舰。"
	trade.applicable_authority = PackedStringArray([AUTHORITY_GOVERNMENT])
	trade.permission = PERM_LEGISLATURE
	trade.value_type = &"bool"
	trade.default_value = false
	trade.rule_id = RULE_PROTECT_TRADE
	trade.preview_rule = &"protect_trade"
	trade.order = 30
	trade.reserved_fields = PackedStringArray(["defaults", "overrides", "temporary", "expires_cycle", "budget_cap", "conditions"])
	_push_definition(trade)

func _push_definition(definition: PolicyDefinition) -> void:
	_definitions.append(definition)
	_definition_index[String(definition.policy_id)] = definition
	_definitions.sort_custom(func(a: PolicyDefinition, b: PolicyDefinition) -> bool:
		if a.order != b.order:
			return a.order < b.order
		return String(a.policy_id) < String(b.policy_id))

func _register_rule(rule_id: StringName) -> void:
	_rules[String(rule_id)] = true

## 登记新政策定义；仅登记资源不会允许发布，仍需 register_executor。
func register_definition(definition: PolicyDefinition) -> bool:
	if definition == null or definition.policy_id.is_empty() or definition.title.is_empty():
		return false
	if _definition_index.has(String(definition.policy_id)):
		return false
	if not definition.value_type in [&"bool", &"int_range", &"enum"]:
		return false
	if definition.value_type == &"enum" and definition.options.is_empty():
		return false
	if definition.value_type == &"int_range" and definition.max_value < definition.min_value:
		return false
	_push_definition(definition)
	return true

## 注册权威执行器；custom 政策的执行器在生效时以 (state, batch, item) 调用。
func register_executor(rule_id: StringName, executor: Callable = Callable()) -> bool:
	if rule_id.is_empty():
		return false
	_rules[String(rule_id)] = executor if executor.is_valid() else true
	return true

func unregister_executor(rule_id: StringName) -> void:
	if rule_id in [RULE_TAX, RULE_SERVICE, RULE_PROTECT_TRADE]:
		return
	_rules.erase(String(rule_id))

func has_executor(rule_id: StringName) -> bool:
	return not rule_id.is_empty() and _rules.has(String(rule_id))

func register_condition(condition_id: StringName, validator: Callable) -> bool:
	if condition_id.is_empty() or not validator.is_valid():
		return false
	_conditions[String(condition_id)] = validator
	return true

func definitions() -> Array[PolicyDefinition]:
	return _definitions.duplicate()

func definition(policy_id: StringName) -> PolicyDefinition:
	return _definition_index.get(String(policy_id)) as PolicyDefinition

func categories() -> Array[String]:
	var result: Array[String] = [CATEGORY_ALL]
	for definition: PolicyDefinition in _definitions:
		if not definition.category.is_empty() and not result.has(definition.category):
			result.append(definition.category)
	return result

func format_value(policy_id: StringName, value: Variant) -> String:
	var definition := definition(policy_id)
	return definition.value_label(value) if definition else str(value)

# ---------------------------------------------------------------------------
# 统一现行值查询

func _ensure_logs(s: UniverseState) -> void:
	if s == null:
		return
	for region_id: Variant in s.governance.regions:
		var r := s.governance.regions[region_id] as RegionalState
		if r == null:
			continue
		var key := String(r.well)
		if not _version_log.has(key) or not (_version_log[key] is Array) or (_version_log[key] as Array).is_empty():
			var initial := _log_entry(s, r, 0, 0, "initial", StringName(String(r.issuer)))
			_version_log[key] = [initial]
			_sources[key] = {}
			for policy_id: StringName in [TAX, SERVICE, PROTECT_TRADE]:
				_sources[key][String(policy_id)] = _source_record(initial, policy_id)
		elif not _sources.has(key) or not (_sources[key] is Dictionary):
			_sources[key] = {}
			var first: Dictionary = _version_log[key][0]
			for policy_id: StringName in [TAX, SERVICE, PROTECT_TRADE]:
				_sources[key][String(policy_id)] = _source_record(first, policy_id)
		if not _extras.has(key):
			_extras[key] = {}

func _log_entry(s: UniverseState, r: RegionalState, cycle: int, batch: int, source: String, issuer: StringName) -> Dictionary:
	var extra: Dictionary = (_extras.get(String(r.well), {}) as Dictionary).duplicate(true)
	return {
		"cycle": cycle,
		"well": r.well,
		"government": r.holder,
		"holder": r.holder,
		"kind": KIND_GOVERNMENT if r.kind == RegionalState.Authority.GOVERNMENT else KIND_ENTERPRISE,
		"term": r.term,
		"version": r.version,
		"batch": batch,
		"source": source,
		"issuer": issuer,
		"values": {
			"tax_bps": r.tax_bps,
			"service": r.service,
			"protect_trade": r.protect_trade if r.kind == RegionalState.Authority.GOVERNMENT else false,
			"extra": extra,
		},
	}

func _source_record(entry: Dictionary, policy_id: StringName) -> Dictionary:
	return {
		"cycle": int(entry.cycle),
		"batch": int(entry.batch),
		"issuer": entry.issuer,
		"source": entry.source,
		"version": int(entry.version),
		"value": _value_from_entry(entry, policy_id),
	}

## 只查现行保护贸易开关；待生效批次、政策快照与辖区归属由调用方按事发时刻另行取证。
func protects(well_id: StringName) -> bool:
	var s := state()
	if s == null:
		return false
	var r := s.governance.region(well_id) as RegionalState
	return r != null and r.kind == RegionalState.Authority.GOVERNMENT and bool(r.protect_trade)

func effective(well_id: StringName, policy_id: StringName) -> Variant:
	var s := state()
	if s == null:
		return null
	_ensure_logs(s)
	var r := s.governance.region(well_id) as RegionalState
	if r == null:
		return null
	match policy_id:
		TAX:
			return r.tax_bps
		SERVICE:
			return r.service
		PROTECT_TRADE:
			return r.protect_trade if r.kind == RegionalState.Authority.GOVERNMENT else false
	var definition_row := definition(policy_id)
	var extra: Dictionary = _extras.get(String(well_id), {})
	if extra.has(String(policy_id)):
		return extra[String(policy_id)]
	return definition_row.default_value if definition_row else null

func effective_all(well_id: StringName) -> Dictionary:
	var s := state()
	var values := {}
	if s == null:
		return values
	for definition_row: PolicyDefinition in _definitions:
		values[String(definition_row.policy_id)] = effective(well_id, definition_row.policy_id)
	return values

func effective_source(well_id: StringName, policy_id: StringName) -> Dictionary:
	var s := state()
	if s == null:
		return {}
	_ensure_logs(s)
	var rows: Variant = _sources.get(String(well_id), {})
	if rows is Dictionary and (rows as Dictionary).has(String(policy_id)):
		var row: Dictionary = (rows as Dictionary)[String(policy_id)].duplicate(true)
		row["well"] = well_id
		row["policy_id"] = policy_id
		return row
	var r := s.governance.region(well_id) as RegionalState
	if r == null:
		return {}
	return {"cycle": 0, "batch": 0, "issuer": StringName(String(r.issuer)), "source": "initial",
		"version": r.version, "value": effective(well_id, policy_id), "well": well_id, "policy_id": policy_id}

func _value_from_entry(entry: Dictionary, policy_id: StringName) -> Variant:
	var values: Dictionary = entry.get("values", {})
	match policy_id:
		TAX:
			return int(values.get("tax_bps", 0))
		SERVICE:
			return int(values.get("service", 1))
		PROTECT_TRADE:
			if String(entry.get("kind", KIND_GOVERNMENT)) != KIND_GOVERNMENT:
				return false
			return bool(values.get("protect_trade", false))
	var extra: Dictionary = values.get("extra", {})
	if extra.has(String(policy_id)):
		return extra[String(policy_id)]
	var definition_row := definition(policy_id)
	return definition_row.default_value if definition_row else null

## 事发周期当时的有效法规只读快照；快照按版本不可变追加，查询不会改写历史。
func policy_snapshot_at(well_id: StringName, cycle: int, policy_id: StringName = &"") -> Dictionary:
	var s := state()
	if s == null:
		return {}
	_ensure_logs(s)
	var logs: Array = _version_log.get(String(well_id), [])
	if logs.is_empty():
		return {}
	var chosen: Dictionary = logs[0]
	for entry: Variant in logs:
		if entry is Dictionary and int((entry as Dictionary).get("cycle", 0)) <= cycle:
			chosen = entry
		else:
			break
	if policy_id.is_empty():
		return chosen.duplicate(true)
	return {
		"well": well_id,
		"cycle": int(chosen.cycle),
		"query_cycle": cycle,
		"government": chosen.government,
		"holder": chosen.holder,
		"kind": chosen.kind,
		"term": int(chosen.term),
		"version": int(chosen.version),
		"batch": int(chosen.batch),
		"source": chosen.source,
		"issuer": chosen.issuer,
		"policy_id": policy_id,
		"value": _value_from_entry(chosen, policy_id),
		"values": (chosen.values as Dictionary).duplicate(true),
	}

func _record_version(s: UniverseState, r: RegionalState, cycle: int, batch: int, source: String,
		issuer: StringName, changed: Array) -> Dictionary:
	var entry := _log_entry(s, r, cycle, batch, source, issuer)
	var key := String(r.well)
	if not _version_log.has(key):
		_version_log[key] = []
	(_version_log[key] as Array).append(entry)
	if not _sources.has(key):
		_sources[key] = {}
	for policy_id: Variant in changed:
		(_sources[key] as Dictionary)[String(policy_id)] = _source_record(entry, StringName(String(policy_id)))
	return entry

## 治权交接后延续既有政策但更新责任主体；写入新版本记录供历史只读查询区分事发时政府。
func record_holder_change(s: UniverseState, r: RegionalState, _previous: StringName, origin: StringName) -> void:
	if s == null or r == null:
		return
	_ensure_logs(s)
	var source := "conquest_continuation" if origin == &"conquest" else "transition_continuation"
	var issuer: StringName = StringName(String(r.issuer))
	if r.kind == RegionalState.Authority.GOVERNMENT:
		var gov: GovernmentState = s.governance.governments.get(r.holder)
		if gov != null:
			issuer = gov.leader
	_record_version(s, r, s.clock.cycle, 0, source, issuer, [TAX, SERVICE, PROTECT_TRADE])

# ---------------------------------------------------------------------------
# 待生效项与权限

func _pending_items(r: RegionalState) -> Dictionary:
	if r == null:
		return {}
	var items: Variant = r.pending.get("items", {})
	if items is Dictionary:
		return items
	return {}

func pending_for(well_id: StringName, policy_id: StringName = &"") -> Array[Dictionary]:
	var s := state()
	var rows: Array[Dictionary] = []
	if s == null:
		return rows
	var r := s.governance.region(well_id) as RegionalState
	if r == null:
		return rows
	var items := _pending_items(r)
	var keys: Array = [String(policy_id)] if not policy_id.is_empty() else items.keys()
	for key: Variant in keys:
		var bucket: Variant = items.get(key, [])
		if not bucket is Array:
			continue
		for row: Variant in bucket:
			if row is Dictionary:
				var copy: Dictionary = (row as Dictionary).duplicate(true)
				copy["policy_id"] = StringName(String(copy.get("policy_id", key)))
				copy["well"] = well_id
				rows.append(copy)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a.get("cycle", 0)) != int(b.get("cycle", 0)):
			return int(a.get("cycle", 0)) < int(b.get("cycle", 0))
		if String(a.policy_id) != String(b.policy_id):
			return String(a.policy_id) < String(b.policy_id)
		return int(a.get("batch", 0)) < int(b.get("batch", 0)))
	return rows

func pending_policies(government_id: StringName = &"", well_id: StringName = &"") -> Array[Dictionary]:
	var s := state()
	var rows: Array[Dictionary] = []
	if s == null:
		return rows
	for region_id: Variant in s.governance.regions:
		var r := s.governance.regions[region_id] as RegionalState
		if r == null:
			continue
		if not government_id.is_empty() and r.holder != government_id:
			continue
		if not well_id.is_empty() and r.well != well_id:
			continue
		for row in pending_for(r.well):
			var copy := row
			copy["government"] = r.holder
			rows.append(copy)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a.get("cycle", 0)) != int(b.get("cycle", 0)):
			return int(a.get("cycle", 0)) < int(b.get("cycle", 0))
		if String(a.well) != String(b.well):
			return String(a.well) < String(b.well)
		return String(a.policy_id) < String(b.policy_id))
	return rows

func actor_has_permission(s: UniverseState, r: RegionalState, actor: StringName, definition_row: PolicyDefinition) -> bool:
	if s == null or r == null or definition_row == null or actor.is_empty():
		return false
	if r.kind == RegionalState.Authority.GOVERNMENT:
		var gov: GovernmentState = s.governance.governments.get(r.holder)
		if gov == null or gov.leader != actor:
			return false
		return definition_row.permission in [PERM_GOVERNANCE, PERM_LEGISLATURE]
	if not definition_row.applicable_authority.has(AUTHORITY_ENTERPRISE):
		return false
	if definition_row.permission != PERM_GOVERNANCE:
		return false
	return s.governance.can_manage(s, r, actor)

func can_legislate(government_id: StringName, actor: StringName = &"player") -> bool:
	var s := state()
	if s == null:
		return false
	var gov: GovernmentState = s.governance.governments.get(government_id)
	return gov != null and not actor.is_empty() and gov.leader == actor

func _same_value(definition_row: PolicyDefinition, left: Variant, right: Variant) -> bool:
	if left == null or right == null:
		return false
	if definition_row == null:
		return left == right
	if not definition_row.accepts(right):
		return false
	var a: Variant = definition_row.normalize(left)
	var b: Variant = definition_row.normalize(right)
	return a == b

# ---------------------------------------------------------------------------
# 预检与影响预览

func _error(well: StringName, policy_id: StringName, code: String, reason: String, extra: Dictionary = {}) -> Dictionary:
	var row := {"well": well, "policy_id": policy_id, "code": code, "reason": reason}
	row.merge(extra)
	return row

func _normalize_changes(changes: Variant) -> Array[Dictionary]:
	var normalized: Array[Dictionary] = []
	if not changes is Array:
		return normalized
	for raw: Variant in changes:
		if not raw is Dictionary:
			normalized.append({"malformed": true})
			continue
		var row: Dictionary = raw
		if not row.has("well") or not row.has("policy_id") or not row.has("value"):
			normalized.append({"malformed": true})
			continue
		var item := {
			"well": StringName(String(row.well)),
			"policy_id": StringName(String(row.policy_id)),
			"value": row.value,
			"has_old": row.has("old"),
			"old": row.get("old", null),
		}
		normalized.append(item)
	return normalized

func _auto_key(gov_id: StringName, actor: StringName, effective_cycle: int, normalized: Array[Dictionary]) -> String:
	var parts: Array[String] = []
	for item: Dictionary in normalized:
		if bool(item.get("malformed", false)):
			return ""
		parts.append("%s@%s=%s" % [String(item.well), String(item.policy_id), str(item.value)])
	parts.sort()
	var joined := ""
	for index in parts.size():
		if index > 0:
			joined += ","
		joined += parts[index]
	return "auto:%s|%s|%d|%s" % [String(gov_id), String(actor), effective_cycle, joined]

func _receipt_for(key: String) -> Dictionary:
	if key.is_empty() or not _receipts.has(key):
		return {}
	var stored: Dictionary = (_receipts[key] as Dictionary).duplicate(true)
	var batch_id := int(stored.get("batch_id", 0))
	var status := _batch_status(batch_id)
	# 自动指纹只对仍在等待的批次去重；撤回/失效后同一周期重新提交相同改动应生成新批次。
	# 显式命令 ID 永远返回原回执，保证多人命令重试幂等。
	if key.begins_with("auto:") and status != STATUS_PENDING:
		_receipts.erase(key)
		return {}
	stored["duplicate"] = true
	stored["status"] = status
	var batch := _find_batch(batch_id)
	if not batch.is_empty():
		stored["result"] = batch.get("result", "")
		stored["withdrawn_by"] = batch.get("withdrawn_by", &"")
	return stored

func _batch_status(batch_id: int) -> String:
	var batch := _find_batch(batch_id)
	return String(batch.get("status", "unknown")) if not batch.is_empty() else "unknown"

func _find_batch(batch_id: int) -> Dictionary:
	for batch: Dictionary in _batches:
		if int(batch.get("id", 0)) == batch_id:
			return batch
	return {}

func find_batch(batch_id: int) -> Dictionary:
	var batch := _find_batch(batch_id)
	return batch.duplicate(true) if not batch.is_empty() else {}

func readiness_for(s: UniverseState, gov_id: StringName, well_id: StringName) -> Dictionary:
	if s == null:
		return {"available": 0, "committed": 0, "stations": 0, "linked": false, "source": "unlinked"}
	return _readiness(s, gov_id, well_id)

func _readiness(s: UniverseState, gov_id: StringName, well_id: StringName) -> Dictionary:
	var stations := 0
	var well: GravityWellDef = s.get_well(well_id)
	if well != null:
		stations = well.stations.size()
	var defense: Variant = s.get("defense")
	if defense == null and s.has_meta("defense"):
		defense = s.get_meta("defense")
	if defense is Object:
		var defense_object := defense as Object
		# 首选显式防务就绪查询；其次直接读取 RpgDefense 既有组织与空闲舰接口，不复制其状态。
		if defense_object.has_method("policy_readiness"):
			var info: Variant = defense_object.call("policy_readiness", gov_id, well_id)
			if info is Dictionary:
				var out: Dictionary = (info as Dictionary).duplicate(true)
				out["available"] = maxi(0, int(out.get("available", 0)))
				out["committed"] = maxi(0, int(out.get("committed", 0)))
				out["stations"] = int(out.get("stations", stations))
				out["linked"] = true
				out["source"] = "defense"
				return out
		if defense_object.has_method("free_ships") and defense_object.has_method("org_ships"):
			var available := 0
			var total := 0
			var formations := 0
			for unit_id: Variant in s.military:
				var unit: Variant = s.military[unit_id]
				if not unit is MilitaryOrganization or (unit as MilitaryOrganization).superior != gov_id:
					continue
				formations += 1
				var free_rows: Variant = defense_object.call("free_ships", s, StringName(String(unit_id)))
				var all_rows: Variant = defense_object.call("org_ships", StringName(String(unit_id)))
				if free_rows is Array:
					available += (free_rows as Array).size()
				if all_rows is Array:
					total += (all_rows as Array).size()
			return {"available": available, "committed": maxi(0, total - available), "stations": stations,
				"formations": formations, "linked": true, "source": "defense"}
	var formations := 0
	for unit: Variant in s.military.values():
		if unit is MilitaryOrganization and (unit as MilitaryOrganization).superior == gov_id:
			formations += 1
	return {"available": 0, "committed": 0, "stations": stations, "formations": formations,
		"linked": false, "source": "unlinked"}

func _impact(s: UniverseState, r: RegionalState, definition_row: PolicyDefinition,
		old_value: Variant, new_value: Variant, gov_id: StringName) -> Dictionary:
	var well_name := String(r.well)
	var well: GravityWellDef = s.get_well(r.well)
	if well != null:
		well_name = well.display_name
	var base := {
		"policy_id": definition_row.policy_id,
		"well": r.well,
		"old": old_value,
		"new": new_value,
		"old_label": definition_row.value_label(old_value),
		"new_label": definition_row.value_label(new_value),
		"preview_rule": definition_row.preview_rule,
	}
	match definition_row.policy_id:
		TAX:
			var gross := int(r.activity.get("gross", 0))
			var old_tax := GovernanceService.portion(gross, int(old_value), true)
			var new_tax := GovernanceService.portion(gross, int(new_value), true)
			var old_share := GovernanceService.portion(old_tax, int(r.share_bps)) if r.kind == RegionalState.Authority.ENTERPRISE else 0
			var new_share := GovernanceService.portion(new_tax, int(r.share_bps)) if r.kind == RegionalState.Authority.ENTERPRISE else 0
			var old_retained := old_tax - old_share
			var new_retained := new_tax - new_share
			base.merge({
				"gross": gross,
				"estimated": true,
				"budget_delta": new_retained - old_retained,
				"note": "仅按本期既有成交额 %d Cr 估算，不保证未来收入。" % gross,
			})
		SERVICE:
			var old_cost := int(GovernanceService.COST[clampi(int(old_value), 0, GovernanceService.COST.size() - 1)])
			var new_cost := int(GovernanceService.COST[clampi(int(new_value), 0, GovernanceService.COST.size() - 1)])
			base.merge({
				"cost_old": old_cost,
				"cost_new": new_cost,
				"budget_delta": old_cost - new_cost,
				"note": "公共服务支出 %d → %d Cr / 周期；从该辖区金库扣除。" % [old_cost, new_cost],
			})
		PROTECT_TRADE:
			var ready := _readiness(s, gov_id, r.well)
			var enabled := bool(new_value)
			base.merge({
				"protected": ["本方", "友好", "中立"] if enabled else [],
				"excluded": ["明确敌对"],
				"stations": int(ready.get("stations", 0)),
				"readiness": ready,
				"groups_note": "保护本方、友好与中立商船；明确敌对不适用本政策。" if enabled else "关闭后仅保留既有自卫、合同与站防。",
				"force_note": _force_note(ready, well_name, enabled),
				"note": "开启后由政府向下属部队发出巡逻需求；L0～L2 下个可调度步复核军令，L3 立即重算航迹，L4 仅更新待命或到达后任务。",
			})
		_:
			base.merge({"note": "该项由已登记执行器规则 %s 生效。" % String(definition_row.rule_id), "budget_delta": 0})
	return base

func _force_note(ready: Dictionary, well_name: String, enabled: bool) -> String:
	if not enabled:
		return "保护贸易关闭。"
	if not bool(ready.get("linked", false)):
		return "%s：防务调度尚未接入，按 0 艘可用巡逻舰估算；发布后将记录巡逻需求。" % well_name
	var available := int(ready.get("available", 0))
	var committed := int(ready.get("committed", 0))
	if available <= 0:
		return "%s 当前无空闲巡逻舰（在岗/在途 %d 艘）；发布后记录责任并按可用兵力调度。" % [well_name, committed]
	return "%s 可响应 %d 艘空闲巡逻舰，在岗/在途 %d 艘。" % [well_name, available, committed]

func _validate_batch(s: UniverseState, gov_id: StringName, actor: StringName, normalized: Array[Dictionary],
		options: Dictionary) -> Dictionary:
	_ensure_logs(s)
	var proposed_cycle := s.clock.cycle
	var effective_cycle := int(options.get("effective_cycle", proposed_cycle + 1))
	var errors: Array[Dictionary] = []
	var warnings: Array[Dictionary] = []
	var plain_errors: Array[String] = []
	if gov_id.is_empty() or (not s.governance.governments.has(gov_id) and not s.equity.companies.has(gov_id)):
		plain_errors.append("政府或治权主体不存在")
	if normalized.is_empty():
		plain_errors.append("没有可提交的政策改动")
	if effective_cycle <= proposed_cycle:
		plain_errors.append("生效周期必须晚于当前周期")
	for item: Dictionary in normalized:
		if bool(item.get("malformed", false)):
			plain_errors.append("改动项格式无效")
			break
	var result := {
		"ok": false,
		"government": gov_id,
		"actor": actor,
		"kind": "",
		"proposed_cycle": proposed_cycle,
		"effective_cycle": effective_cycle,
		"errors": errors,
		"plain_errors": plain_errors,
		"warnings": warnings,
		"items": [],
	}
	if not plain_errors.is_empty():
		result.reason = plain_errors[0]
		return result
	var seen := {}
	var target := {}
	var first_region: RegionalState = null
	var batch_kind := ""
	for item: Dictionary in normalized:
		var well: StringName = item.well
		var policy_id: StringName = item.policy_id
		var definition_row := definition(policy_id)
		var r := s.governance.region(well) as RegionalState
		var row_errors: Array[Dictionary] = []
		var key := "%s|%s" % [String(well), String(policy_id)]
		if seen.has(key):
			row_errors.append(_error(well, policy_id, "duplicate_item", "同一批次不能重复修改同一辖区的同一政策"))
		seen[key] = true
		if r == null:
			row_errors.append(_error(well, policy_id, "missing_region", "目标辖区不存在"))
		elif first_region == null:
			first_region = r
			batch_kind = KIND_GOVERNMENT if r.kind == RegionalState.Authority.GOVERNMENT else KIND_ENTERPRISE
		if r != null and definition_row == null:
			row_errors.append(_error(well, policy_id, "unknown_policy", "未知政策"))
		if r != null and definition_row != null:
			var r_kind := KIND_GOVERNMENT if r.kind == RegionalState.Authority.GOVERNMENT else KIND_ENTERPRISE
			if r_kind != batch_kind:
				row_errors.append(_error(well, policy_id, "mixed_authority", "同一批次只能属于同一政府的直属辖区或同一企业治权"))
			if r.holder != gov_id:
				row_errors.append(_error(well, policy_id, "foreign_well", "目标井不属于该政府或治权主体"))
			if not definition_row.applicable_authority.has(batch_kind):
				row_errors.append(_error(well, policy_id, "authority_not_applicable",
					"企业治权仅保留既有税务与服务权限，不能发布该政府政策" if batch_kind == KIND_ENTERPRISE else "该政策不适用于当前治权类型"))
			var accepted := definition_row.accepts(item.value)
			var normalized_value: Variant = definition_row.normalize(item.value) if accepted else item.value
			if not accepted:
				row_errors.append(_error(well, policy_id, "illegal_value", "%s 的取值非法：%s" % [definition_row.title, str(item.value)]))
			if not actor_has_permission(s, r, actor, definition_row):
				row_errors.append(_error(well, policy_id, "unauthorized", "越权：没有该辖区的立法或治理权限（军事指挥权不授予立法权）"))
			if not has_executor(definition_row.rule_id):
				row_errors.append(_error(well, policy_id, "missing_executor", "缺少权威执行器，暂不可发布：%s" % definition_row.title))
			for condition: Variant in definition_row.conditions:
				var validator: Variant = _conditions.get(String(condition))
				if not validator is Callable or not (validator as Callable).is_valid():
					row_errors.append(_error(well, policy_id, "missing_condition", "关联条件缺少权威校验：%s" % String(condition)))
				elif accepted and not bool((validator as Callable).call(s, well, normalized_value, actor)):
					row_errors.append(_error(well, policy_id, "condition_failed", "关联条件不再满足：%s" % String(condition)))
			if options.has("term") and int(options.term) != r.term:
				row_errors.append(_error(well, policy_id, "stale_term", "任期已变化，请刷新"))
			if r.deadline >= 0 and effective_cycle >= int(r.deadline):
				row_errors.append(_error(well, policy_id, "term_expired", "本任期已没有可生效周期"))
			var strict := bool(options.get("strict_version", false))
			if strict and options.has("version") and int(options.version) != r.version:
				row_errors.append(_error(well, policy_id, "stale_version", "权限、任期或报价已改变"))
			if accepted:
				var current: Variant = _current_value(s, r, policy_id)
				if bool(item.get("has_old", false)) and not _same_value(definition_row, current, item.old):
					row_errors.append(_error(well, policy_id, "stale_old", "现行值已变化，请刷新后重试"))
				var base_versions: Variant = options.get("base_versions", {})
				if base_versions is Dictionary and (base_versions as Dictionary).has(String(well)):
					if int((base_versions as Dictionary)[String(well)]) != r.version:
						if not bool(item.get("has_old", false)) or not _same_value(definition_row, current, item.old):
							row_errors.append(_error(well, policy_id, "stale_version", "政策版本已变化，请刷新后重试"))
				if _same_value(definition_row, current, normalized_value):
					row_errors.append(_error(well, policy_id, "noop", "与现行政策相同，无需变更"))
				for pending: Dictionary in pending_for(well, policy_id):
					if int(pending.get("cycle", -1)) == effective_cycle:
						row_errors.append(_error(well, policy_id, "conflict",
							"同项已有待生效批次 #%d（星历 %d 生效），请刷新或撤回" % [int(pending.get("batch", 0)), effective_cycle],
							{"conflict_batch": int(pending.get("batch", 0))}))
			for error: Dictionary in row_errors:
				errors.append(error)
			item["normalized_value"] = normalized_value
			item["definition"] = definition_row
			item["region"] = r
			if not target.has(String(well)):
				target[String(well)] = {"well": well, "kind": r_kind, "term": r.term, "mandate": r.mandate, "version": r.version}
	result["kind"] = batch_kind
	result["target"] = target
	result["items"] = normalized
	if first_region == null:
		result.reason = errors[0].reason if not errors.is_empty() else plain_errors[0]
		result["ok"] = false
		return result
	if not errors.is_empty():
		result.reason = errors[0].reason
		result["ok"] = false
		return result
	var impact_items: Array[Dictionary] = []
	for item: Dictionary in normalized:
		var definition_row: PolicyDefinition = item.definition
		var r: RegionalState = item.region
		var current: Variant = _current_value(s, r, item.policy_id)
		var impact := _impact(s, r, definition_row, current, item.normalized_value, gov_id)
		var row := {
			"well": item.well,
			"policy_id": item.policy_id,
			"old": current,
			"value": item.normalized_value,
			"term": r.term,
			"mandate": r.mandate,
			"base_version": r.version,
			"impact": impact,
		}
		impact_items.append(row)
		if definition_row.policy_id == PROTECT_TRADE and bool(item.normalized_value):
			var ready: Dictionary = impact.get("readiness", {})
			var well: GravityWellDef = s.get_well(r.well)
			var well_name := well.display_name if well != null else String(r.well)
			if not bool(ready.get("linked", false)):
				warnings.append(_error(item.well, item.policy_id, "readiness_unlinked",
					"%s：尚未接入防务调度，按 0 艘可用巡逻舰估算；可继续提交" % well_name))
			elif int(ready.get("available", 0)) <= 0:
				warnings.append(_error(item.well, item.policy_id, "no_patrol",
					"%s 当前无空闲巡逻舰；可继续提交，生效后记录责任并按可用兵力调度" % well_name))
	result["impact"] = impact_items
	result["warnings"] = warnings
	result["ok"] = true
	result["reason"] = "预检通过"
	return result

func _current_value(s: UniverseState, r: RegionalState, policy_id: StringName) -> Variant:
	match policy_id:
		TAX:
			return r.tax_bps
		SERVICE:
			return r.service
		PROTECT_TRADE:
			return r.protect_trade if r.kind == RegionalState.Authority.GOVERNMENT else false
	var extra: Dictionary = _extras.get(String(r.well), {})
	if extra.has(String(policy_id)):
		return extra[String(policy_id)]
	var definition_row := definition(policy_id)
	return definition_row.default_value if definition_row else null

func preview_batch(s: UniverseState, gov_id: StringName, actor: StringName, changes: Variant,
		options: Dictionary = {}) -> Dictionary:
	if s == null:
		return {"ok": false, "reason": "世界状态不存在", "errors": [], "warnings": [], "impact": []}
	var result := _validate_batch(s, gov_id, actor, _normalize_changes(changes), options)
	return {
		"ok": bool(result.ok),
		"reason": String(result.get("reason", "")),
		"government": gov_id,
		"actor": actor,
		"kind": result.get("kind", ""),
		"proposed_cycle": int(result.proposed_cycle),
		"effective_cycle": int(result.effective_cycle),
		"errors": (result.errors as Array).duplicate(true),
		"plain_errors": (result.get("plain_errors", []) as Array).duplicate(),
		"warnings": (result.warnings as Array).duplicate(true),
		"impact": (result.get("impact", []) as Array).duplicate(true),
		"items": (result.items as Array).map(func(row: Dictionary) -> Dictionary:
			return {"well": row.well, "policy_id": row.policy_id, "value": row.get("normalized_value", row.value),
				"old": _current_value(s, row.region, row.policy_id)}),
	}

# ---------------------------------------------------------------------------
# 增量提交、撤回、生效复核

func submit_batch(s: UniverseState, gov_id: StringName, actor: StringName, changes: Variant,
		options: Dictionary = {}) -> Dictionary:
	if s == null:
		return {"ok": false, "reason": "世界状态不存在", "errors": [], "warnings": [], "duplicate": false}
	_ensure_logs(s)
	var explicit_id := String(options.get("command_id", ""))
	var normalized := _normalize_changes(changes)
	var effective_guess := int(options.get("effective_cycle", s.clock.cycle + 1))
	var receipt_key := "cmd:" + explicit_id if not explicit_id.is_empty() else _auto_key(gov_id, actor, effective_guess, normalized)
	if not explicit_id.is_empty() and options.get("source") == "net_gateway":
		# 会话的 command_id 仅在同一操作者内唯一。旧档未分区的回执只允许原签发者重放。
		if _receipts.get(receipt_key, {}).get("issuer") != actor:
			receipt_key = "operator:%d:%s:%s" % [actor.length(), actor, explicit_id]
	var duplicate := _receipt_for(receipt_key)
	if not duplicate.is_empty():
		return duplicate
	var validated := _validate_batch(s, gov_id, actor, normalized, options)
	if not bool(validated.ok):
		return {
			"ok": false,
			"reason": String(validated.get("reason", "政策批次预检失败")),
			"errors": (validated.errors as Array).duplicate(true),
			"plain_errors": (validated.get("plain_errors", []) as Array).duplicate(),
			"warnings": (validated.warnings as Array).duplicate(true),
			"impact": [],
			"government": gov_id,
			"duplicate": false,
		}
	var proposed_cycle := int(validated.proposed_cycle)
	var effective_cycle := int(validated.effective_cycle)
	var kind := String(validated.kind)
	var impact_items: Array = validated.impact
	var id := _next_batch_id
	_next_batch_id += 1
	var batch_changes: Array[Dictionary] = []
	var wells: Array[StringName] = []
	var auth_versions := {}
	var base_versions := {}
	var first_term := 0
	for index in impact_items.size():
		var row: Dictionary = impact_items[index]
		var well: StringName = row.well
		if not wells.has(well):
			wells.append(well)
		if first_term == 0:
			first_term = int(row.term)
		auth_versions[String(well)] = {"term": int(row.term), "mandate": int(row.mandate), "holder": gov_id, "kind": kind}
		base_versions[String(well)] = int(row.base_version)
		batch_changes.append({
			"well": well,
			"policy_id": row.policy_id,
			"old": row.old,
			"value": row.value,
			"term": int(row.term),
			"mandate": int(row.mandate),
			"base_version": int(row.base_version),
		})
	var batch := {
		"id": id,
		"government": gov_id,
		"kind": kind,
		"issuer": actor,
		"wells": wells,
		"term": first_term,
		"authorization_version": auth_versions,
		"base_versions": base_versions,
		"changes": batch_changes,
		"proposed_cycle": proposed_cycle,
		"effective_cycle": effective_cycle,
		"status": STATUS_PENDING,
		"created_tick": _tick,
		"settled_cycle": -1,
		"reason": String(options.get("reason", "")),
		"source": String(options.get("source", "submission")),
		"result": "",
		"withdrawn_by": &"",
		"warnings": (validated.warnings as Array).duplicate(true),
		"reserved": RESERVED_DEFAULTS.duplicate(true),
	}
	_batches.append(batch)
	var source := String(batch.source)
	for change: Dictionary in batch_changes:
		var r := s.governance.region(change.well) as RegionalState
		if r == null:
			continue
		var items := _pending_items(r)
		if not r.pending.has("items"):
			items = {}
		var key := String(change.policy_id)
		if not items.has(key) or not items[key] is Array:
			items[key] = []
		(items[key] as Array).append({
			"batch": id,
			"policy_id": key,
			"value": change.value,
			"old": change.old,
			"cycle": effective_cycle,
			"proposed_cycle": proposed_cycle,
			"term": int(change.term),
			"mandate": int(change.mandate),
			"issuer": actor,
			"source": source,
		})
		r.pending["items"] = items
		r.sync_pending_view()
	var receipt := {
		"ok": true,
		"reason": "政策批次 #%d 已排程，星历 %s 生效" % [id, GameCalendar.short_label(effective_cycle)],
		"receipt_id": id,
		"batch_id": id,
		"id": id,
		"government": gov_id,
		"issuer": actor,
		"kind": kind,
		"wells": wells.duplicate(),
		"changes": batch_changes.duplicate(true),
		"impact": impact_items.duplicate(true),
		"cycle": effective_cycle,
		"effective_cycle": effective_cycle,
		"proposed_cycle": proposed_cycle,
		"status": STATUS_PENDING,
		"duplicate": false,
		"warnings": (validated.warnings as Array).duplicate(true),
	}
	if not receipt_key.is_empty():
		_receipts[receipt_key] = receipt.duplicate(true)
	var submitted: Dictionary = batch.duplicate(true)
	policy_submitted.emit(submitted)
	return receipt

func _append_history(s: UniverseState, batch: Dictionary, change: Dictionary, status: String, applied: bool,
		old_value: Variant, new_value: Variant, reason: String, cycle: int) -> void:
	var definition_row := definition(change.policy_id)
	_history.append({
		"seq": _next_history_seq,
		"cycle": cycle,
		"batch": int(batch.id),
		"government": batch.government,
		"issuer": batch.issuer,
		"well": change.well,
		"policy_id": String(change.policy_id),
		"title": definition_row.title if definition_row != null else String(change.policy_id),
		"old": old_value,
		"new": new_value,
		"old_label": definition_row.value_label(old_value) if definition_row != null else str(old_value),
		"new_label": definition_row.value_label(new_value) if definition_row != null else str(new_value),
		"status": status,
		"applied": applied,
		"reason": reason,
		"effective_cycle": int(batch.effective_cycle),
		"proposed_cycle": int(batch.proposed_cycle),
		"source": batch.source,
	})
	_next_history_seq += 1

func _push_event(event: Dictionary) -> void:
	event["seq"] = _next_event_seq
	_next_event_seq += 1
	_events.append(event)
	if _events.size() > MAX_EVENTS:
		_events = _events.slice(_events.size() - MAX_EVENTS)

func _notify(s: UniverseState, batch: Dictionary, title: String) -> void:
	if s == null or s.tablet == null or s.tablet.messages == null:
		return
	var wells: Array = batch.get("wells", [])
	if wells.is_empty():
		return
	var well: StringName = wells[0]
	s.tablet.messages.region_event(s.clock.cycle, well, batch.government, int(batch.get("term", 0)), title)

func _remove_batch_pending(s: UniverseState, batch_id: int) -> Array[StringName]:
	var touched: Array[StringName] = []
	for region_id: Variant in s.governance.regions:
		var r := s.governance.regions[region_id] as RegionalState
		if r == null:
			continue
		var items := _pending_items(r)
		if items.is_empty():
			continue
		var changed := false
		for key: Variant in items.keys():
			var rows: Variant = items[key]
			if not rows is Array:
				items.erase(key)
				changed = true
				continue
			var kept: Array = []
			for row: Variant in rows:
				if row is Dictionary and int((row as Dictionary).get("batch", 0)) == batch_id:
					changed = true
					continue
				kept.append(row)
			if kept.is_empty():
				items.erase(key)
			else:
				items[key] = kept
		if changed:
			r.pending["items"] = items
			r.sync_pending_view()
			touched.append(r.well)
	return touched

func _update_receipt_status(batch_id: int, status: String, note: String = "") -> void:
	for key: Variant in _receipts.keys():
		var receipt: Dictionary = (_receipts[key] as Dictionary).duplicate(true)
		if int(receipt.get("batch_id", 0)) == batch_id:
			receipt["status"] = status
			if not note.is_empty():
				receipt["settled_reason"] = note
			_receipts[key] = receipt

func _revalidate(s: UniverseState, batch: Dictionary) -> Dictionary:
	var errors: Array[Dictionary] = []
	for change: Dictionary in batch.changes:
		var well: StringName = change.well
		var policy_id: StringName = change.policy_id
		var r := s.governance.region(well) as RegionalState
		var expected_kind := String(batch.kind)
		if r == null:
			errors.append(_error(well, policy_id, "missing_region", "辖区已不存在"))
			continue
		var r_kind := KIND_GOVERNMENT if r.kind == RegionalState.Authority.GOVERNMENT else KIND_ENTERPRISE
		if r.holder != batch.government or r_kind != expected_kind:
			errors.append(_error(well, policy_id, "holder_changed", "井已易主或治权类型变化"))
			continue
		var pending := r.pending_item(policy_id, int(batch.effective_cycle))
		if pending.is_empty() or int(pending.get("batch", 0)) != int(batch.id):
			errors.append(_error(well, policy_id, "pending_cleared", "待生效项已被清除"))
			continue
		if int(change.get("term", 0)) != r.term or int(change.get("mandate", 0)) != r.mandate:
			errors.append(_error(well, policy_id, "term_changed", "任期或治权版本已变化"))
			continue
		var definition_row := definition(policy_id)
		if definition_row == null:
			errors.append(_error(well, policy_id, "unknown_policy", "政策定义已撤销"))
			continue
		if not definition_row.applicable_authority.has(expected_kind):
			errors.append(_error(well, policy_id, "authority_not_applicable", "政策不适用于当前治权类型"))
			continue
		if not definition_row.accepts(change.value):
			errors.append(_error(well, policy_id, "illegal_value", "政策值不再合法"))
			continue
		if not actor_has_permission(s, r, batch.issuer, definition_row):
			errors.append(_error(well, policy_id, "unauthorized", "签发者权限已失效"))
			continue
		if not has_executor(definition_row.rule_id):
			errors.append(_error(well, policy_id, "missing_executor", "缺少权威执行器"))
			continue
		for condition: Variant in definition_row.conditions:
			var validator: Variant = _conditions.get(String(condition))
			if not validator is Callable or not (validator as Callable).is_valid():
				errors.append(_error(well, policy_id, "missing_condition", "关联条件缺少权威校验：%s" % String(condition)))
			elif not bool((validator as Callable).call(s, well, definition_row.normalize(change.value), batch.issuer)):
				errors.append(_error(well, policy_id, "condition_failed", "关联条件不再满足：%s" % String(condition)))
	return {"ok": errors.is_empty(), "errors": errors}

func _batch_error_reason(errors: Array[Dictionary], change: Dictionary) -> String:
	for error: Dictionary in errors:
		if error.get("well", &"") == change.well and String(error.get("policy_id", "")) == String(change.policy_id):
			return String(error.reason)
	if not errors.is_empty():
		return String(errors[0].reason)
	return "批次失效"

func _void_batch(s: UniverseState, batch: Dictionary, errors: Array[Dictionary], cycle: int) -> void:
	_remove_batch_pending(s, int(batch.id))
	batch["status"] = STATUS_VOID
	batch["settled_cycle"] = cycle
	batch["errors"] = errors.duplicate(true)
	var first_reason := String(errors[0].reason) if not errors.is_empty() else "批次失效"
	batch["result"] = "批次失效：" + first_reason + ((" 等 %d 项" % errors.size()) if errors.size() > 1 else "")
	for change: Dictionary in batch.changes:
		var reason := _batch_error_reason(errors, change)
		_append_history(s, batch, change, STATUS_VOID, false, change.get("old", null), change.get("value", null),
			"批次失效：" + reason, cycle)
	var snapshot: Dictionary = batch.duplicate(true)
	_update_receipt_status(int(batch.id), STATUS_VOID, String(batch.result))
	_notify(s, batch, "政策批次 #%d 已失效：%s" % [int(batch.id), first_reason])
	policies_changed.emit(StringName(String(batch.government)), (batch.wells as Array).duplicate(), int(batch.id))
	batch_settled.emit(snapshot)

func _apply_effective(s: UniverseState, batch: Dictionary, cycle: int) -> void:
	var affected_wells: Array[StringName] = []
	var changed_rows: Array[Dictionary] = []
	var old_values := {}
	for change: Dictionary in batch.changes:
		var well: StringName = change.well
		var r := s.governance.region(well) as RegionalState
		if r == null:
			continue
		var policy_id: StringName = change.policy_id
		var new_value: Variant = change.value
		var definition_row := definition(policy_id)
		var normalized: Variant = definition_row.normalize(new_value) if definition_row != null else new_value
		var old_value: Variant = _current_value(s, r, policy_id)
		old_values["%s|%s" % [String(well), String(policy_id)]] = old_value
		var changed := not _same_value(definition_row, old_value, normalized)
		if changed:
			match policy_id:
				TAX:
					r.tax_bps = int(normalized)
				SERVICE:
					r.service = int(normalized)
				PROTECT_TRADE:
					if r.kind == RegionalState.Authority.GOVERNMENT:
						r.protect_trade = bool(normalized)
				_:
					if not _extras.has(String(well)):
						_extras[String(well)] = {}
					(_extras[String(well)] as Dictionary)[String(policy_id)] = normalized
			if not affected_wells.has(well):
				affected_wells.append(well)
			changed_rows.append({"well": well, "policy_id": policy_id, "old": old_value, "new": normalized})
		# 撤下该批次已落地的待生效项。
		var items := _pending_items(r)
		var key := String(policy_id)
		if items.has(key) and items[key] is Array:
			var kept: Array = []
			for row: Variant in items[key]:
				if row is Dictionary and int((row as Dictionary).get("batch", 0)) == int(batch.id) \
						and int((row as Dictionary).get("cycle", -1)) == int(batch.effective_cycle):
					continue
				kept.append(row)
			if kept.is_empty():
				items.erase(key)
			else:
				items[key] = kept
		r.pending["items"] = items
	# 第二遍：写版本、来源与历史，保证同一批同一井只提交一次版本。
	var changed_by_well := {}
	for row: Dictionary in changed_rows:
		if not changed_by_well.has(String(row.well)):
			changed_by_well[String(row.well)] = []
		(changed_by_well[String(row.well)] as Array).append(row.policy_id)
	for well: StringName in affected_wells:
		var r := s.governance.region(well) as RegionalState
		if r == null:
			continue
		r.version += 1
		_record_version(s, r, cycle, int(batch.id), "policy_batch", batch.issuer,
			changed_by_well.get(String(well), []))
		r.sync_pending_view()
	for region_id: Variant in s.governance.regions:
		var r := s.governance.regions[region_id] as RegionalState
		if r != null:
			r.sync_pending_view()
	for change: Dictionary in batch.changes:
		var old_value: Variant = old_values.get("%s|%s" % [String(change.well), String(change.policy_id)], change.get("old", null))
		var new_value: Variant = change.value
		var definition_row := definition(change.policy_id)
		var applied := definition_row != null and definition_row.accepts(new_value) \
			and not _same_value(definition_row, old_value, definition_row.normalize(new_value))
		var reason := "生效" if applied else "生效（值与当时现行值相同，未改变）"
		_append_history(s, batch, change, STATUS_EFFECTIVE, applied, old_value, change.value, reason, cycle)
	batch["status"] = STATUS_EFFECTIVE
	batch["settled_cycle"] = cycle
	batch["result"] = "已生效"
	batch["applied_versions"] = {}
	for well: StringName in affected_wells:
		var r := s.governance.region(well) as RegionalState
		if r != null:
			(batch["applied_versions"] as Dictionary)[String(well)] = r.version
	# 保护贸易生效/关闭时登记巡逻需求，供防务与军事组织模块消费。
	for change: Dictionary in batch.changes:
		if String(change.policy_id) != String(PROTECT_TRADE):
			continue
		var well: StringName = change.well
		var r := s.governance.region(well) as RegionalState
		if r == null or r.kind != RegionalState.Authority.GOVERNMENT:
			continue
		var enabled := bool(r.protect_trade)
		_patrol_demands[String(well)] = {"government": r.holder, "well": well, "enabled": enabled,
			"since_cycle": cycle, "batch": int(batch.id)}
		_push_event({"kind": "patrol_demand", "government": r.holder, "well": well,
			"enabled": enabled, "cycle": cycle, "batch": int(batch.id)})
		patrol_demand_changed.emit(r.holder, well, enabled)
	for item: Dictionary in batch.changes:
		var definition_row := definition(item.policy_id)
		if definition_row == null:
			continue
		var executor: Variant = _rules.get(String(definition_row.rule_id))
		if executor is Callable and (executor as Callable).is_valid():
			var payload := {"well": item.well, "policy_id": item.policy_id, "value": item.value,
				"old": old_values.get("%s|%s" % [String(item.well), String(item.policy_id)], null)}
			(executor as Callable).call(s, batch.duplicate(true), payload)
	_push_event({"kind": "policy_effective", "government": batch.government, "wells": affected_wells.duplicate(),
		"batch": int(batch.id), "cycle": cycle,
		"changed": changed_rows.map(func(row: Dictionary) -> Dictionary:
			return {"well": row.well, "policy_id": String(row.policy_id), "old": row.old, "new": row.new})})
	var snapshot: Dictionary = batch.duplicate(true)
	_update_receipt_status(int(batch.id), STATUS_EFFECTIVE, "已生效")
	_notify(s, batch, "政策批次 #%d 已生效" % int(batch.id))
	policies_changed.emit(StringName(String(batch.government)), affected_wells.duplicate(), int(batch.id))
	batch_settled.emit(snapshot)

## 周期边界入口：先复核全部待生效批次（易主、权限、任期、条件），到期且整批有效才一次提交全部值与版本。
func on_cycle_started(s: UniverseState) -> void:
	if s == null:
		return
	_ensure_logs(s)
	var cycle := s.clock.cycle
	var ordered: Array[Dictionary] = []
	for batch: Dictionary in _batches:
		if String(batch.get("status", "")) == STATUS_PENDING:
			ordered.append(batch)
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a.id) < int(b.id))
	for batch: Dictionary in ordered:
		if not _batches.has(batch) or String(batch.get("status", "")) != STATUS_PENDING:
			continue
		var check := _revalidate(s, batch)
		if not bool(check.ok):
			_void_batch(s, batch, check.errors, cycle)
			continue
		if int(batch.effective_cycle) <= cycle:
			_apply_effective(s, batch, cycle)

## 治权交接、经理变更或外部清空待生效项时，整批作废涉及该井的全部待生效批次。
func void_pending_for_region(s: UniverseState, well_id: StringName, reason: String) -> void:
	if s == null:
		return
	_ensure_logs(s)
	var r := s.governance.region(well_id) as RegionalState
	if r == null:
		return
	var ids: Array[int] = []
	var items := _pending_items(r)
	for key: Variant in items:
		var rows: Variant = items[key]
		if not rows is Array:
			continue
		for row: Variant in rows:
			if row is Dictionary:
				var batch_id := int((row as Dictionary).get("batch", 0))
				if batch_id > 0 and not ids.has(batch_id):
					ids.append(batch_id)
	ids.sort()
	var cycle := s.clock.cycle
	for batch_id: int in ids:
		var batch := _find_batch(batch_id)
		if batch.is_empty() or String(batch.get("status", "")) != STATUS_PENDING:
			continue
		var errors: Array[Dictionary] = []
		for change: Dictionary in batch.changes:
			if change.well == well_id:
				errors.append(_error(change.well, change.policy_id, "region_reset", reason))
			else:
				errors.append(_error(change.well, change.policy_id, "batch_voided", "同批辖区治权变化，整批作废"))
		_void_batch(s, batch, errors, cycle)
	# 若调用方清空了 pending 但批次仍引用本井，下一次周期复核会按“待生效项已被清除”作废整批。

func withdraw_batch(s: UniverseState, batch_id: int, actor: StringName, reason: String = "") -> Dictionary:
	if s == null:
		return {"ok": false, "reason": "世界状态不存在"}
	var batch := _find_batch(batch_id)
	if batch.is_empty():
		return {"ok": false, "reason": "政策批次不存在"}
	if String(batch.get("status", "")) != STATUS_PENDING:
		return {"ok": false, "reason": "批次已不是待生效状态"}
	var changes: Array = batch.changes
	if changes.is_empty():
		return {"ok": false, "reason": "批次没有改动项"}
	var first: Dictionary = changes[0]
	var first_region := s.governance.region(first.well) as RegionalState
	var first_def := definition(first.policy_id)
	if first_region == null or first_def == null or not actor_has_permission(s, first_region, actor, first_def):
		return {"ok": false, "code": "forbidden", "reason": "无权撤回该批次"}
	var cycle := s.clock.cycle
	_remove_batch_pending(s, batch_id)
	batch["status"] = STATUS_WITHDRAWN
	batch["settled_cycle"] = cycle
	batch["withdrawn_by"] = actor
	batch["result"] = "签发者撤回" if reason.is_empty() else reason
	for change: Dictionary in changes:
		_append_history(s, batch, change, STATUS_WITHDRAWN, false, change.get("old", null), change.get("value", null),
			batch.result, cycle)
	var snapshot: Dictionary = batch.duplicate(true)
	_update_receipt_status(batch_id, STATUS_WITHDRAWN, String(batch.result))
	_notify(s, batch, "政策批次 #%d 已撤回" % batch_id)
	policies_changed.emit(StringName(String(batch.government)), (batch.wells as Array).duplicate(), batch_id)
	batch_settled.emit(snapshot)
	return {"ok": true, "batch_id": batch_id, "status": STATUS_WITHDRAWN, "cycle": cycle,
		"effective_cycle": int(batch.effective_cycle), "reason": "已撤回批次 #%d" % batch_id}

# ---------------------------------------------------------------------------
# 查询

func policy_batches(government_id: StringName = &"", status: String = "") -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for batch: Dictionary in _batches:
		if not government_id.is_empty() and batch.government != government_id:
			continue
		if not status.is_empty() and String(batch.get("status", "")) != status:
			continue
		rows.append(batch.duplicate(true))
	rows.reverse()
	return rows

func policy_history(government_id: StringName = &"", filters: Dictionary = {}) -> Array[Dictionary]:
	var well_filter := StringName(String(filters.get("well", "")))
	var policy_filter := String(filters.get("policy_id", ""))
	var status_filter := String(filters.get("status", ""))
	var rows: Array[Dictionary] = []
	for index in range(_history.size() - 1, -1, -1):
		var row: Dictionary = _history[index]
		if not government_id.is_empty() and row.government != government_id:
			continue
		if not well_filter.is_empty() and row.well != well_filter:
			continue
		if not policy_filter.is_empty() and String(row.policy_id) != policy_filter:
			continue
		if not status_filter.is_empty() and String(row.status) != status_filter:
			continue
		rows.append(row.duplicate(true))
		if filters.has("limit") and rows.size() >= int(filters.limit):
			break
	return rows

func patrol_demands() -> Dictionary:
	return _patrol_demands.duplicate(true)

func patrol_demand(well_id: StringName) -> Dictionary:
	return (_patrol_demands.get(String(well_id), {}) as Dictionary).duplicate(true)

func events_since(seq: int = 0) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for event: Dictionary in _events:
		if int(event.get("seq", 0)) > seq:
			rows.append(event.duplicate(true))
	return rows

func last_event_seq() -> int:
	return _next_event_seq - 1

# ---------------------------------------------------------------------------
# 存档接口

func snapshot() -> Dictionary:
	return {
		"schema": SCHEMA_VERSION,
		"next_batch_id": _next_batch_id,
		"batches": _batches.duplicate(true),
		"history": _history.duplicate(true),
		"next_history_seq": _next_history_seq,
		"version_log": _version_log.duplicate(true),
		"sources": _sources.duplicate(true),
		"extras": _extras.duplicate(true),
		"receipts": _receipts.duplicate(true),
		"patrol_demands": _patrol_demands.duplicate(true),
		"events": _events.duplicate(true),
		"next_event_seq": _next_event_seq,
		"tick": _tick,
	}

func restore(s: UniverseState, data: Dictionary) -> bool:
	if s == null or data.is_empty() or int(data.get("schema", 0)) != SCHEMA_VERSION:
		return false
	for key: String in ["batches", "history", "events"]:
		if not data.get(key) is Array:
			return false
	for key: String in ["version_log", "sources", "extras", "receipts", "patrol_demands"]:
		if not data.get(key) is Dictionary:
			return false
	for key: String in ["next_batch_id", "next_history_seq", "next_event_seq", "tick"]:
		if not (data.get(key) is int or data.get(key) is float):
			return false
	var next_batch := int(data.next_batch_id)
	var next_history := int(data.next_history_seq)
	var next_event := int(data.next_event_seq)
	if next_batch < 1 or next_history < 1 or next_event < 1 or int(data.tick) < 0:
		return false
	var batch_ids := {}
	for raw: Variant in data.batches:
		if not raw is Dictionary:
			return false
		var batch: Dictionary = raw
		var id := int(batch.get("id", 0))
		if id < 1 or id >= next_batch or batch_ids.has(id):
			return false
		if not batch.get("changes") is Array or not batch.get("wells") is Array:
			return false
		if not String(batch.get("status", "")) in [STATUS_PENDING, STATUS_EFFECTIVE, STATUS_VOID, STATUS_WITHDRAWN]:
			return false
		if StringName(String(batch.get("government", &""))).is_empty():
			return false
		batch_ids[id] = String(batch.status)
	for raw: Variant in data.history:
		if not raw is Dictionary:
			return false
		var row: Dictionary = raw
		var seq := int(row.get("seq", 0))
		if seq < 1 or seq >= next_history:
			return false
	for key: Variant in data.version_log:
		if not data.version_log[key] is Array:
			return false
	for key: Variant in data.receipts:
		if not data.receipts[key] is Dictionary:
			return false
	# 待生效项必须引用仍在等待的批次。
	for region_id: Variant in s.governance.regions:
		var r := s.governance.regions[region_id] as RegionalState
		if r == null:
			continue
		var items: Variant = r.pending.get("items", {})
		if not items is Dictionary:
			continue
		for policy_key: Variant in items:
			var rows: Variant = items[policy_key]
			if not rows is Array:
				return false
			for row: Variant in rows:
				if not row is Dictionary:
					return false
				var batch_id := int((row as Dictionary).get("batch", 0))
				if not batch_ids.has(batch_id) or String(batch_ids[batch_id]) != STATUS_PENDING:
					return false
	_batches.clear()
	for raw: Dictionary in data.batches:
		_batches.append(raw.duplicate(true))
	_history.clear()
	for raw: Dictionary in data.history:
		_history.append(raw.duplicate(true))
	_next_batch_id = next_batch
	_next_history_seq = next_history
	_next_event_seq = next_event
	_tick = int(data.tick)
	_version_log = (data.version_log as Dictionary).duplicate(true)
	_sources = (data.sources as Dictionary).duplicate(true)
	_extras = (data.extras as Dictionary).duplicate(true)
	_receipts = (data.receipts as Dictionary).duplicate(true)
	_patrol_demands = (data.patrol_demands as Dictionary).duplicate(true)
	_events.clear()
	for event: Dictionary in data.events:
		_events.append(event.duplicate(true))
	if _definitions.is_empty():
		_register_builtin_definitions()
	bind_state(s)
	return true
