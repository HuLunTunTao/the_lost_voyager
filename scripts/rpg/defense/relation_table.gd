class_name RpgRelationTable
extends RefCounted

## 关系表：以双方主体、区域/井、起止 tick 与版本为键。组织继承上级适用规则（见 RpgDefense.lineage）。
## 判定顺序：同方 → 剧情保护 → 硬性互保/停战禁令 → 自卫/护航依据 → 战争/通缉/劫掠许可 → 默认不攻击。
## 重叠规则先取禁止；普通许可取最具体范围（井 > 全局，直接主体对 > 继承对），同级取版本高者，再取最新 id。
const NON_AGGRESSION := &"non_aggression"
const TRUCE := &"truce"
const WAR := &"war"
const WANTED := &"wanted"
const SELF_DEFENSE := &"self_defense"
const ESCORT := &"escort"
const PLUNDER := &"plunder"
const ATTITUDE := &"attitude"
const HARD_KINDS := [NON_AGGRESSION, TRUCE]
const ATTITUDES := [&"friendly", &"hostile", &"neutral"]

var rules: Dictionary = {}
var story_protection: Dictionary = {}
var plunder: Dictionary = {}
var next_id: int = 1
## 每次规则变更自增；战场/选敌缓存据此失效并解除过期锁定。
var revision: int = 0

func _add(kind: StringName, a: StringName, b: StringName, opts: Dictionary = {}) -> int:
	var id := next_id
	next_id += 1
	var version := int(opts.get("version", -1))
	rules[id] = {
		"id": id, "kind": kind, "a": a, "b": b,
		"well": StringName(opts.get("well", &"")),
		"start_tick": int(opts.get("start_tick", 0)),
		"expire_tick": int(opts.get("expire_tick", -1)),
		"version": version if version >= 0 else id,
		"source": String(opts.get("source", "")),
		"classes": _classes(opts.get("classes", [])),
		"attitude": StringName(opts.get("attitude", &"")),
	}
	revision += 1
	return id

static func _classes(value: Variant) -> Array:
	var result: Array = []
	if value is Array:
		for item in value:
			var name_text := StringName(item)
			if not name_text.is_empty() and not result.has(name_text):
				result.append(name_text)
	return result

func declare_war(a: StringName, b: StringName, well: StringName = &"", classes: Array = [],
		expire_tick: int = -1, version: int = -1, source: String = "") -> int:
	return _add(WAR, a, b, {"well": well, "classes": classes, "expire_tick": expire_tick,
		"version": version, "source": source})

func add_wanted(authority: StringName, offender: StringName, well: StringName = &"", classes: Array = [],
		expire_tick: int = -1, version: int = -1, source: String = "") -> int:
	return _add(WANTED, authority, offender, {"well": well, "classes": classes, "expire_tick": expire_tick,
		"version": version, "source": source})

func add_self_defense(defender: StringName, attacker: StringName, well: StringName = &"", classes: Array = [],
		expire_tick: int = -1, version: int = -1, source: String = "") -> int:
	return _add(SELF_DEFENSE, defender, attacker, {"well": well, "classes": classes, "expire_tick": expire_tick,
		"version": version, "source": source})

## 受托护航：escort 可保护 protected，并对正在侵害 protected 的目标取得反击许可。
func authorize_escort(escort: StringName, protected_org: StringName, well: StringName = &"",
		expire_tick: int = -1, version: int = -1, source: String = "") -> int:
	return _add(ESCORT, escort, protected_org, {"well": well, "expire_tick": expire_tick,
		"version": version, "source": source})

func set_truce(a: StringName, b: StringName, well: StringName = &"", expire_tick: int = -1,
		version: int = -1, source: String = "") -> int:
	return _add(TRUCE, a, b, {"well": well, "expire_tick": expire_tick, "version": version, "source": source})

func add_non_aggression(a: StringName, b: StringName, well: StringName = &"", expire_tick: int = -1,
		version: int = -1, source: String = "") -> int:
	return _add(NON_AGGRESSION, a, b, {"well": well, "expire_tick": expire_tick, "version": version, "source": source})

func set_attitude(a: StringName, b: StringName, attitude: StringName, well: StringName = &"",
		expire_tick: int = -1, version: int = -1, source: String = "") -> int:
	if not ATTITUDES.has(attitude):
		return 0
	return _add(ATTITUDE, a, b, {"well": well, "attitude": attitude, "expire_tick": expire_tick,
		"version": version, "source": source})

func set_plunder(org_id: StringName, enabled: bool = true, classes: Array = [&"merchant"]) -> void:
	if not enabled:
		if plunder.erase(org_id):
			revision += 1
		return
	plunder[org_id] = _classes(classes) if classes.size() > 0 else [&"merchant"]
	revision += 1

func set_story_protection(actor_id: StringName, protected: bool, reason: String = "") -> void:
	if protected:
		story_protection[actor_id] = reason
	else:
		story_protection.erase(actor_id)
	revision += 1

func remove_rule(id: int) -> bool:
	if not rules.erase(id):
		return false
	revision += 1
	return true

## 清理到期规则；返回清理数量。每次清理使 revision 自增。
func expire(tick: int) -> int:
	var dropped := 0
	for id in rules.keys():
		var rule: Dictionary = rules[id]
		var end_tick := int(rule.get("expire_tick", -1))
		if end_tick >= 0 and tick >= end_tick:
			rules.erase(id)
			dropped += 1
	if dropped > 0:
		revision += 1
	return dropped

func _live(rule: Dictionary, tick: int) -> bool:
	var start_tick := int(rule.get("start_tick", 0))
	if tick < start_tick:
		return false
	var end_tick := int(rule.get("expire_tick", -1))
	return end_tick < 0 or tick < end_tick

func _scope_ok(rule: Dictionary, well: StringName) -> bool:
	var scope: StringName = rule.get("well", &"")
	return scope.is_empty() or scope == well

func _class_ok(rule: Dictionary, target_class: StringName) -> bool:
	var classes: Array = rule.get("classes", [])
	if classes.is_empty():
		return true
	return target_class != &"" and classes.has(target_class)

static func _symmetric(la: Array, lb: Array, a: StringName, b: StringName) -> bool:
	return (la.has(a) and lb.has(b)) or (la.has(b) and lb.has(a))

static func _directed(la: Array, lb: Array, a: StringName, b: StringName) -> bool:
	return la.has(a) and lb.has(b)

## 返回硬禁令；无禁令返回空字典。
func _prohibition(la: Array, lb: Array, attacker: StringName, target: StringName, well: StringName,
		tick: int) -> Dictionary:
	if attacker == target or la[0] == lb[0]:
		return {"basis": "same_side", "rule_id": 0, "reason": "同方目标：首版关闭友伤", "hard": true}
	# 同方（同一上级/控制主体）也属于硬禁令。
	for left in la:
		if lb.has(left):
			return {"basis": "same_side", "rule_id": 0, "reason": "同方目标：首版关闭友伤", "hard": true}
	for side in lb:
		if story_protection.has(side):
			return {"basis": "story_protect", "rule_id": 0, "reason": "剧情保护：" + String(story_protection[side]), "hard": true}
	for side in la:
		if story_protection.has(side):
			return {"basis": "story_protect", "rule_id": 0, "reason": "剧情保护：" + String(story_protection[side]), "hard": true}
	var best := {}
	var best_key := []
	for id in rules:
		var rule: Dictionary = rules[id]
		var kind: StringName = rule.kind
		if not HARD_KINDS.has(kind) or not _live(rule, tick) or not _scope_ok(rule, well):
			continue
		if not _symmetric(la, lb, rule.a, rule.b):
			continue
		var key := [1 if not StringName(rule.well).is_empty() else 0, int(rule.version), id]
		if best.is_empty() or _key_gt(key, best_key):
			best = rule
			best_key = key
	if not best.is_empty():
		var text := "停战禁令：不得产生新伤害" if best.kind == TRUCE else "硬性互不攻击约定：双向禁选禁伤"
		return {"basis": String(best.kind), "rule_id": int(best.id), "reason": text, "hard": true}
	return {}

static func _key_gt(a: Array, b: Array) -> bool:
	for i in range(mini(a.size(), b.size())):
		if a[i] != b[i]:
			return a[i] > b[i]
	return a.size() > b.size()

func _permission(la: Array, lb: Array, attacker: StringName, target: StringName, well: StringName,
		tick: int, target_class: StringName) -> Dictionary:
	var best := {}
	var best_key := []
	for id in rules:
		var rule: Dictionary = rules[id]
		var kind: StringName = rule.kind
		if kind in HARD_KINDS or kind == ATTITUDE or kind == ESCORT or not _live(rule, tick) \
				or not _scope_ok(rule, well):
			continue
		var basis := ""
		if kind == WAR:
			if _symmetric(la, lb, rule.a, rule.b) and _class_ok(rule, target_class):
				basis = "war"
		elif kind == WANTED or kind == SELF_DEFENSE:
			if _directed(la, lb, rule.a, rule.b) and _class_ok(rule, target_class):
				basis = String(kind)
		if basis.is_empty():
			continue
		var exact := 0
		if kind == WAR:
			exact = 1 if ((rule.a == attacker and rule.b == target) or (rule.a == target and rule.b == attacker)) else 0
		else:
			exact = 1 if (rule.a == attacker and rule.b == target) else 0
		var key := [1 if not StringName(rule.well).is_empty() else 0, exact, int(rule.version), id]
		if best.is_empty() or _key_gt(key, best_key):
			best = {"basis": basis, "rule_id": id, "rule": rule, "reason": _permission_reason(basis)}
			best_key = key
	# 劫掠许可：海盗组织对指定目标类别（默认商船）。
	for side in la:
		if plunder.has(side):
			var classes: Array = plunder[side]
			if target_class != &"" and (classes.is_empty() or classes.has(target_class)):
				var value := {"basis": "plunder", "rule_id": 0, "reason": "劫掠许可：可袭击指定商船类别", "org": side}
				var key := [0, 1 if side == attacker else 0, 1, 0]
				if best.is_empty() or _key_gt(key, best_key):
					best = value
					best_key = key
	# 护航依据：escort 对正在侵害被护方的目标取得反击许可。
	for id in rules:
		var rule: Dictionary = rules[id]
		if rule.kind != ESCORT or not _live(rule, tick) or not _scope_ok(rule, well):
			continue
		if not la.has(rule.a):
			continue
		# 被护方对同一目标存在有效自卫记录或明确敌对态度时，护航方可反击。
		var protected_side: StringName = rule.b
		if _defending(protected_side, target, lb, well, tick, target_class):
			var key := [1 if not StringName(rule.well).is_empty() else 0, 1 if rule.a == attacker else 0,
				int(rule.version), id]
			if best.is_empty() or _key_gt(key, best_key):
				best = {"basis": "escort", "rule_id": id, "reason": "受托护航：被护方受袭，依法响应", "escort": rule.a}
				best_key = key
	return best

func _defending(defender_side: StringName, target: StringName, target_lineage: Array, well: StringName,
		tick: int, target_class: StringName) -> bool:
	var dl := [defender_side]
	if dl.has(target) or target_lineage.has(defender_side):
		return false
	for id in rules:
		var rule: Dictionary = rules[id]
		if not _live(rule, tick) or not _scope_ok(rule, well):
			continue
		if rule.kind == SELF_DEFENSE and dl.has(rule.a) and target_lineage.has(rule.b) and _class_ok(rule, target_class):
			return true
		if rule.kind == WAR and _symmetric(dl, target_lineage, rule.a, rule.b) and _class_ok(rule, target_class):
			return true
		if rule.kind == ATTITUDE and rule.attitude == &"hostile" and _symmetric(dl, target_lineage, rule.a, rule.b):
			return true
	return attitude_raw(dl, target_lineage, well, tick) == &"hostile"

static func _permission_reason(basis: String) -> String:
	match basis:
		"war":
			return "授权区域内的战争许可"
		"wanted":
			return "通缉/明确授权：可攻击指定武装与据点"
		"self_defense":
			return "有效自卫：反击袭击者"
		"escort":
			return "受托护航：被护方受袭，依法响应"
		"plunder":
			return "劫掠许可：可袭击指定商船类别"
	return ""

func attitude_raw(a_lineage: Array, b_lineage: Array, well: StringName, tick: int) -> StringName:
	var found_friendly := false
	for id in rules:
		var rule: Dictionary = rules[id]
		if not _live(rule, tick):
			continue
		if rule.kind == WAR and _scope_ok(rule, well) and _symmetric(a_lineage, b_lineage, rule.a, rule.b):
			return &"hostile"
		if rule.kind == ATTITUDE and _scope_ok(rule, well) and _symmetric(a_lineage, b_lineage, rule.a, rule.b):
			if rule.attitude == &"hostile":
				return &"hostile"
			if rule.attitude == &"friendly":
				found_friendly = true
	return &"friendly" if found_friendly else &"neutral"

## 统一判定入口。action ∈ protect / target / fire / damage / attack。
func check(action: String, a_lineage: Array, t_lineage: Array, attacker: StringName, target: StringName,
		well: StringName, context: Dictionary = {}, tick: int = 0) -> Dictionary:
	var manual := bool(context.get("manual", false))
	var target_class := StringName(context.get("target_class", &""))
	if action == "protect":
		# 允许保护：受托护航或同方；不需要攻击许可，也不受互保禁令影响。
		if a_lineage[0] == t_lineage[0] or _shared(a_lineage, t_lineage):
			return {"allowed": true, "lawful": true, "basis": "same_side", "reason": "同方保护", "rule_id": 0,
				"prohibition": false, "manual": manual}
		for id in rules:
			var rule: Dictionary = rules[id]
			if rule.kind == ESCORT and _live(rule, tick) and _scope_ok(rule, well) \
					and _directed(a_lineage, t_lineage, rule.a, rule.b):
				return {"allowed": true, "lawful": true, "basis": "escort", "reason": "受托护航", "rule_id": id,
					"prohibition": false, "manual": manual}
		return {"allowed": false, "lawful": false, "basis": "no_escort", "reason": "未受托护航且非同方，不主动保护",
			"rule_id": 0, "prohibition": false, "manual": manual}
	var prohibition := _prohibition(a_lineage, t_lineage, attacker, target, well, tick)
	if not prohibition.is_empty():
		return {"allowed": false, "lawful": false, "basis": String(prohibition.basis), "reason": String(prohibition.reason),
			"rule_id": int(prohibition.rule_id), "prohibition": true, "manual": manual}
	var permission := _permission(a_lineage, t_lineage, attacker, target, well, tick, target_class)
	if not permission.is_empty():
		return {"allowed": true, "lawful": true, "basis": String(permission.basis), "reason": String(permission.reason),
			"rule_id": int(permission.rule_id), "prohibition": false, "manual": manual}
	if manual:
		return {"allowed": true, "lawful": false, "basis": "illegal_attack",
			"reason": "玩家显式实施非法袭击：记录违法与受害者自卫权，不绕过硬性保护",
			"rule_id": 0, "prohibition": false, "manual": true}
	return {"allowed": false, "lawful": false, "basis": "default_no_attack", "reason": "无交战许可：默认不攻击",
		"rule_id": 0, "prohibition": false, "manual": manual}

static func _shared(a: Array, b: Array) -> bool:
	for item in a:
		if b.has(item):
			return true
	return false

func summary() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for id in rules:
		rows.append((rules[id] as Dictionary).duplicate(true))
	for actor_id in story_protection:
		rows.append({"id": 0, "kind": "story_protect", "a": actor_id, "b": &"", "well": &"", "source": story_protection[actor_id]})
	for org_id in plunder:
		rows.append({"id": 0, "kind": "plunder", "a": org_id, "b": &"", "well": &"", "classes": (plunder[org_id] as Array).duplicate()})
	return rows

func snapshot() -> Dictionary:
	return {
		"rules": rules.duplicate(true),
		"story_protection": story_protection.duplicate(true),
		"plunder": plunder.duplicate(true),
		"next_id": next_id,
		"revision": revision,
	}

func restore(data: Dictionary) -> bool:
	if not data is Dictionary:
		return false
	if not data.get("rules", null) is Dictionary or not data.get("story_protection", null) is Dictionary \
			or not data.get("plunder", null) is Dictionary:
		return false
	if not data.get("next_id", null) is int or not data.get("revision", null) is int:
		return false
	if int(data.next_id) < 1 or int(data.revision) < 0:
		return false
	var loaded_rules := {}
	for key in data.rules:
		var row: Variant = data.rules[key]
		if not row is Dictionary:
			return false
		for field in ["id", "kind", "a", "b", "well", "start_tick", "expire_tick", "version", "source", "classes", "attitude"]:
			if not row.has(field):
				return false
		if not row.id is int or not row.kind is StringName or not row.a is StringName or not row.b is StringName \
				or not row.well is StringName or not row.start_tick is int or not row.expire_tick is int \
				or not row.version is int or not row.source is String or not row.classes is Array \
				or not row.attitude is StringName:
			return false
		if int(row.id) >= int(data.next_id) or loaded_rules.has(int(row.id)):
			return false
		loaded_rules[int(row.id)] = row.duplicate(true)
	rules = loaded_rules
	story_protection = data.story_protection.duplicate(true)
	plunder = data.plunder.duplicate(true)
	next_id = int(data.next_id)
	revision = int(data.revision)
	return true
