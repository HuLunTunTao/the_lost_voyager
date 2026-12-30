class_name OrganizationAccess
extends RefCounted

## 每次打开页面或执行授权操作时重算。经理身份、军职和恰好半数股份不传递表决权。
## 军令按实际操作者求值；民事值勤授权（PublicSecurityOrder.mandates、民事信誉）不在此处产生任何军权。
var actor: StringName = &"player"
var principals := {}
var sources := {}
var _state: UniverseState

func _init(s: UniverseState, as_actor: StringName = &"player") -> void:
	_state = s
	actor = as_actor
	_rebuild(s)

func _rebuild(s: UniverseState) -> void:
	principals = {actor: true}
	sources = {}
	for id in s.governance.governments:
		if s.governance.governments[id].leader == actor:
			principals[id] = true
	# 分层扩展，只记录取得控制时已成立的路径，避免交叉持股自证控制。
	while true:
		var added := {}
		for id in s.equity.companies:
			if principals.has(id):
				continue
			var votes := 0.0
			var incoming := {}
			for holder in s.equity.owners.get(id, {}):
				var units := float(s.equity.owners[id][holder])
				if principals.has(holder) and units > 0.0:
					incoming[holder] = units
					votes += units
			if votes > EquityGraph.TOTAL / 2.0:
				sources[id] = incoming
				added[id] = true
		if added.is_empty():
			break
		principals.merge(added)

func controls(id: StringName) -> bool:
	return principals.has(id)

## 兼容旧调用：默认以当前对象记录的操作者求值；传入实际操作者时按该操作者重算。
func commands(unit: MilitaryOrganization, as_actor: StringName = &"") -> bool:
	if unit == null:
		return false
	if as_actor.is_empty() or as_actor == actor:
		return unit.commander == actor or controls(unit.superior)
	return commands_for(_state, unit, as_actor)

## 按实际操作者判断是否指挥某军事组织：直接任职，或控制其上级（政府/企业）。
static func commands_for(s: UniverseState, unit: MilitaryOrganization, who: StringName) -> bool:
	if s == null or unit == null or who.is_empty():
		return false
	if unit.commander == who:
		return true
	if unit.superior.is_empty():
		return false
	return OrganizationAccess.new(s, who).controls(unit.superior)

static func controls_for(s: UniverseState, id: StringName, who: StringName) -> bool:
	if s == null or who.is_empty():
		return false
	return OrganizationAccess.new(s, who).controls(id)

## 安全读取由协调集成注入的 s.defense；未接入时回退测试/过渡期的 meta 注入。
static func defense_of(s: UniverseState) -> Variant:
	if s == null:
		return null
	var d: Variant = s.get("defense")
	if d == null and s.has_meta("defense"):
		d = s.get_meta("defense")
	return d

static func org_meta(s: UniverseState, id: StringName) -> Dictionary:
	var d: Variant = defense_of(s)
	if d != null and d.orgs.has(id):
		return d.orgs[id]
	if s != null and s.military.has(id):
		var unit: MilitaryOrganization = s.military[id]
		return {"id": unit.id, "title": unit.title, "superior": unit.superior, "office": unit.office,
			"commander": unit.commander, "kind": unit.kind, "status": unit.status, "version": unit.version,
			"budget": unit.budget, "stronghold": unit.stronghold, "reinforcement": unit.reinforcement}
	return {}

## 军事组织（state.military）或犯罪/海盗组织（defense.orgs）均可下达军令；民事授权不在此列。
static func can_command_org(s: UniverseState, org_id: StringName, who: StringName) -> bool:
	if s == null or who.is_empty():
		return false
	if s.military.has(org_id):
		return commands_for(s, s.military[org_id], who)
	var d: Variant = defense_of(s)
	if d == null or not d.orgs.has(org_id):
		return false
	var org: Dictionary = d.orgs[org_id]
	if org.get("status", &"active") == &"collapsed":
		return false
	if org.get("commander", &"") == who:
		return true
	var parent: StringName = org.get("superior", &"")
	return not parent.is_empty() and controls_for(s, parent, who)

## 军令授权：直接任职 / 控制上级，或有效的雇佣合同。公共安全值勤授权与个人信誉不产生军权。
static func military_authority(s: UniverseState, org_id: StringName, who: StringName,
		order_type: StringName = &"any", well_id: StringName = &"") -> Dictionary:
	if s == null or who.is_empty():
		return {"ok": false, "code": "forbidden", "reason": "缺少操作者", "basis": ""}
	var meta := org_meta(s, org_id)
	if meta.is_empty():
		return {"ok": false, "code": "unknown_org", "reason": "未知组织", "basis": ""}
	if meta.get("status", &"active") == &"collapsed":
		return {"ok": false, "code": "org_collapsed", "reason": "组织已经覆灭", "basis": ""}
	var d: Variant = defense_of(s)
	if d != null:
		if d.is_org_collapsed(s, org_id):
			return {"ok": false, "code": "org_collapsed", "reason": "组织已经覆灭", "basis": ""}
	if can_command_org(s, org_id, who):
		return {"ok": true, "code": "ok", "reason": "", "basis": "command"}
	if d == null:
		return {"ok": false, "code": "forbidden", "reason": "无该组织的军令权限", "basis": ""}
	var tick: int = d.tick
	for cid in d.contracts:
		var contract: Dictionary = d.contracts[cid]
		if contract.get("org", &"") != org_id or not contract.get("active", true):
			continue
		var client: StringName = contract.get("client", &"")
		var client_ok: bool = client == who or (not client.is_empty() and controls_for(s, client, who))
		if not client_ok:
			continue
		if int(contract.get("expire_tick", -1)) >= 0 and tick >= int(contract.get("expire_tick", -1)):
			continue
		var types: Array = contract.get("types", [])
		if not types.is_empty() and not types.has(order_type) and not types.has(&"any"):
			continue
		var scope: StringName = contract.get("well", &"")
		if not scope.is_empty() and not well_id.is_empty() and scope != well_id:
			continue
		return {"ok": true, "code": "contract", "reason": "", "basis": "contract", "contract_id": int(cid)}
	return {"ok": false, "code": "forbidden", "reason": "没有适用的军令授权", "basis": ""}

## 股权图原本只能追踪单一大股东的静态控制链；联合表决要回到实时表决权。
static func controller_name(s: UniverseState, id: StringName) -> String:
	if OrganizationAccess.new(s).controls(id):
		var direct := float(s.equity.owners.get(id,{}).get("player",0.0))
		var player_name := s.equity.title(&"player")
		return player_name if direct > EquityGraph.TOTAL * 0.5 else player_name + "（表决控制）"
	return s.equity.controller(id)

static func key(s: UniverseState, id: StringName) -> String:
	if s.governance.governments.has(id):
		return KnowledgeRef.key("faction", id)
	if s.equity.companies.has(id) and s.equity.visible(id):
		return KnowledgeRef.key("company", id)
	if s.military.has(id):
		return KnowledgeRef.key("military", id)
	return ""

static func supports(s: UniverseState, subject: String) -> bool:
	var parts := KnowledgeRef.parse(subject)
	return parts.size() == 2 and key(s, parts[1]) == subject

static func title(s: UniverseState, id: StringName) -> String:
	if id.is_empty():
		return "空缺"
	if s.governance.governments.has(id):
		return s.governance.governments[id].profile.display_name
	if s.military.has(id):
		return s.military[id].title
	if s.people.has(id):
		return s.people[id].title
	var d: Variant = defense_of(s)
	if d != null and d.orgs.has(id):
		return String(d.orgs[id].get("title", String(id)))
	return s.equity.title(id)
