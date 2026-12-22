extends RefCounted

## 只读测试观测器，不是读档校验器，也不在游戏循环中运行。窗口的两端必须来自同一条时间线。
static func cash_point(ledger: AccountLedger) -> Dictionary:
	var income := {}
	var expense := {}
	for account in ledger.balances:
		income[account] = ledger.journal.income_total(account)
		expense[account] = ledger.journal.outflow_total(account)
	return {"balances": ledger.balances.duplicate(), "sources": ledger.sources.duplicate(),
		"income": income, "expense": expense, "net": ledger.net, "seq": ledger.sequence,
		"records": ledger.journal.recorded}

static func _union(a: Dictionary, b: Dictionary, c: Dictionary = {}) -> Array:
	var keys := a.duplicate()
	keys.merge(b)
	keys.merge(c)
	return keys.keys()

## 核对存量、窗口净流入和各账户分录。流水明细可被截断：不从有界历史重算终身收入。
static func cash_window(before: Dictionary, after: Dictionary) -> PackedStringArray:
	var errors := PackedStringArray()
	var total := 0
	for id in _union(before.balances, after.balances):
		var cash := int(after.balances.get(id, 0))
		total += cash
		if not after.balances.has(id) or cash < 0 or cash > AccountLedger.LIMIT:
			errors.append("cash.account/%s: missing or out of bounds" % id)
		var income := int(after.income.get(id, 0)) - int(before.income.get(id, 0))
		var expense := int(after.expense.get(id, 0)) - int(before.expense.get(id, 0))
		var delta := cash - int(before.balances.get(id, 0))
		if income < 0 or expense < 0 or delta != income - expense:
			errors.append("cash.journal/%s: cash delta=%d, in=%d, out=%d" % [id, delta, income, expense])
	if total != int(after.net):
		errors.append("cash.total: balances=%d, net=%d" % [total, int(after.net)])
	var external := 0
	for id in _union(before.sources, after.sources):
		external += int(after.sources.get(id, 0)) - int(before.sources.get(id, 0))
	if external != int(after.net) - int(before.net):
		errors.append("cash.external: system flows=%d, net delta=%d" % [external, int(after.net)-int(before.net)])
	var steps := int(after.seq) - int(before.seq)
	if steps < 0 or steps != int(after.records)-int(before.records):
		errors.append("cash.sequence: legs=%d, journal records=%d" % [steps, int(after.records)-int(before.records)])
	return errors

## 专用于“这次调用不允许发生任何结算”的命令边界。一个合法的分账可共享同一个业务 ref。
static func no_payment(before: Dictionary, after: Dictionary) -> PackedStringArray:
	var errors := cash_window(before, after)
	if before != after:
		errors.append("settlement.changed: rejected/replayed command wrote financial state")
	return errors

## 输入是“保管处 -> {物料:数量}”的已观测数据。expected 是调用方独立提供的净配方，
## 普通搬运/提取（含储量）为零；不假设不同物料价值、质量或总件数守恒。
static func material_window(before: Dictionary, after: Dictionary, expected: Dictionary) -> PackedStringArray:
	var errors := PackedStringArray()
	var left := _totals(before, errors)
	var right := _totals(after, errors)
	for good in _union(left, right, expected):
		var delta := int(right.get(good, 0)) - int(left.get(good, 0))
		if delta != int(expected.get(good, 0)):
			errors.append("material.delta/%s: actual=%d, expected=%d" % [good, delta, int(expected.get(good, 0))])
	return errors

static func _totals(stores: Dictionary, errors: PackedStringArray) -> Dictionary:
	var totals := {}
	for site in stores:
		var row: Dictionary = stores[site]
		for good in row:
			if not row[good] is int or row[good] < 0:
				errors.append("material.stock/%s/%s: invalid quantity" % [site, good])
				continue
			totals[good] = int(totals.get(good, 0)) + int(row[good])
	return totals

## 看的是厂房产权，不把经营方、属地、公司股东当产权人，也不禁止同一企业持有多个资产。
static func titles(registry: Dictionary, required: Array) -> PackedStringArray:
	var errors := PackedStringArray()
	var seen := {}
	for key in registry:
		var title := registry[key] as FacilityTitle
		if not title or title.station.is_empty() or title.owner.is_empty() or title.serial < 1:
			errors.append("title.invalid/%s" % key)
			continue
		if key != title.station or seen.has(title.station):
			errors.append("title.identity/%s: claimed site=%s" % [key, title.station])
		seen[title.station] = true
	for site in required:
		if not registry.has(site):
			errors.append("title.missing/%s" % site)
	return errors
