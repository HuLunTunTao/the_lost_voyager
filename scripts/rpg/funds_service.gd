class_name FundsService
extends RefCounted

## 资金与交易页的只读索引：组织范围只来自玩家当前控制/管理的政府和企业。

static func account_title(s: UniverseState, account: String) -> String:
	if account == "player":
		return "自由舰长（个人）"
	if account == "escrow":
		return "航费托管"
	if account.begins_with("sys:"):
		var suffix := account.substr(4)
		if suffix == "ISA":
			return "星际管理局"
		var station := s.get_station(StringName(suffix))
		if station != null:
			return station.display_name
		return "系统 · " + suffix
	if account.begins_with("treasury:"):
		var well_id := StringName(account.substr(9))
		var well := s.get_well(well_id)
		return (well.display_name if well != null else String(well_id)) + " · 区域金库"
	if s.governance.governments.has(StringName(account)):
		return s.governance.governments[StringName(account)].profile.display_name + " · 政府持股账户"
	if s.people.has(account):
		return s.people[account].title
	return s.equity.title(StringName(account))

static func _organization_accounts(s: UniverseState, id: StringName, kind: String) -> Array[String]:
	var accounts: Array[String] = [String(id)]
	var authority := RegionalState.Authority.GOVERNMENT if kind == "government" else RegionalState.Authority.ENTERPRISE
	for region: RegionalState in s.governance.regions.values():
		if region.holder == id and region.kind == authority and not accounts.has(region.treasury):
			accounts.append(region.treasury)
	return accounts

static func governed_organizations(s: UniverseState) -> Array[Dictionary]:
	var access := OrganizationAccess.new(s)
	var result: Array[Dictionary] = []
	for id: StringName in s.governance.governments:
		var gov: GovernmentState = s.governance.governments[id]
		if gov.leader != &"player":
			continue
		var accounts := _organization_accounts(s, id, "government")
		result.append({
			"id": id,
			"title": gov.profile.display_name,
			"kind": "government",
			"kind_label": "政府",
			"role": "政府首脑",
			"accounts": accounts,
			"balance": _balance(s, accounts),
		})
	for id: StringName in s.equity.companies:
		var co: CompanyState = s.equity.companies[id]
		if not s.equity.visible(id):
			continue
		var manager := co.managed and co.manager == "player"
		if not manager and not access.controls(id):
			continue
		var accounts := _organization_accounts(s, id, "company")
		var roles := PackedStringArray()
		if access.controls(id):
			roles.append("控股")
		if manager:
			roles.append("经理")
		result.append({
			"id": id,
			"title": co.title,
			"kind": "company",
			"kind_label": "企业",
			"role": " / ".join(roles),
			"accounts": accounts,
			"balance": _balance(s, accounts),
		})
	result.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a.balance != b.balance:
			return a.balance > b.balance
		if a.kind != b.kind:
			return a.kind < b.kind
		return str(a.title) < str(b.title))
	return result

static func organization_accounts(s: UniverseState, org: Dictionary) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for raw in org.get("accounts", []):
		var account := str(raw)
		rows.append({
			"id": account,
			"title": account_title(s, account),
			"balance": s.ledger.cash(account),
		})
	return rows

static func _balance(s: UniverseState, accounts: Array[String]) -> int:
	var total := 0
	for account in accounts:
		total += s.ledger.cash(account)
	return total

static func organization_history(s: UniverseState, org: Dictionary) -> Array:
	return s.ledger.journal.merged_history(org.get("accounts", []))
