class_name FundsJournal
extends RefCounted

## 按账户保存有界交易记录与终身收支汇总。账本 history 仍保留原有 100 条上限；
## 这里的每条记录携带交易发生时的决策人姓名、职务与决策类型快照，不随之后调岗改写。
const ACCOUNT_LIMIT := 240

var entries := {}
var totals := {}
## 按决策人索引的经手交易，每条交易只记录一次，供人物档案展示。
var actors := {}
var recorded := 0

func open(id: String) -> void:
	if not entries.has(id):
		entries[id] = []
	if not totals.has(id):
		totals[id] = {}

func record(entry: Dictionary, context: Dictionary = {}) -> void:
	recorded += 1
	var meta := _context(context)
	var purpose := str(entry.get("purpose_code", ""))
	if not meta.actor.is_empty():
		if not actors.has(meta.actor):
			actors[meta.actor] = []
		var actor_row := {
			"seq": int(entry.get("seq", 0)),
			"cycle": int(entry.get("cycle", 0)),
			"src": str(entry.get("src", "")),
			"dst": str(entry.get("dst", "")),
			"amount": int(entry.get("amount", 0)),
			"reason": str(entry.get("reason", "")),
			"ref": str(entry.get("ref", "")),
			"decision": meta.decision,
			"actor_title": meta.actor_title,
		}
		if not purpose.is_empty():
			actor_row["purpose_code"] = purpose
		actors[meta.actor].push_front(actor_row)
		if actors[meta.actor].size() > ACCOUNT_LIMIT:
			actors[meta.actor].pop_back()
	for raw_id in [entry.get("src", ""), entry.get("dst", "")]:
		var id := str(raw_id)
		if id.is_empty() or id.begins_with("sys:"):
			continue
		open(id)
		var incoming: bool = id == str(entry.get("dst", ""))
		var delta: int = int(entry.get("amount", 0)) if incoming else -int(entry.get("amount", 0))
		var after: Array = entry.get("after", [])
		var slot := 1 if incoming else 0
		var row := {
			"seq": int(entry.get("seq", 0)),
			"cycle": int(entry.get("cycle", 0)),
			"src": str(entry.get("src", "")),
			"dst": str(entry.get("dst", "")),
			"amount": int(entry.get("amount", 0)),
			"delta": delta,
			"reason": str(entry.get("reason", "")),
			"ref": str(entry.get("ref", "")),
			"balance": int(after[slot]) if slot < after.size() and after[slot] != null else 0,
			"actor": meta.actor,
			"actor_name": meta.actor_name,
			"actor_title": meta.actor_title,
			"decision": meta.decision,
		}
		if not purpose.is_empty():
			row["purpose_code"] = purpose
		entries[id].push_front(row)
		if entries[id].size() > ACCOUNT_LIMIT:
			entries[id].pop_back()
		var bucket: Dictionary = totals[id]
		var reason := str(entry.get("reason", ""))
		if not bucket.has(reason):
			bucket[reason] = {"in": 0, "out": 0, "count": 0, "in_count": 0, "out_count": 0, "last_cycle": 0}
		var sum: Dictionary = bucket[reason]
		if incoming:
			sum["in"] = int(sum["in"]) + int(entry.get("amount", 0))
			sum["in_count"] = int(sum.get("in_count", 0)) + 1
		else:
			sum["out"] = int(sum["out"]) + int(entry.get("amount", 0))
			sum["out_count"] = int(sum.get("out_count", 0)) + 1
		sum["count"] = int(sum["count"]) + 1
		sum["last_cycle"] = int(entry.get("cycle", 0))

func _context(context: Dictionary) -> Dictionary:
	var actor := str(context.get("actor", ""))
	var actor_name := str(context.get("actor_name", ""))
	if actor_name.is_empty():
		actor_name = "系统" if actor.is_empty() else actor
	var title := str(context.get("actor_title", ""))
	if title.is_empty():
		title = "系统" if actor.is_empty() else "未注明"
	var decision := str(context.get("decision", ""))
	if decision.is_empty():
		decision = "系统自动结算" if actor.is_empty() else "未注明"
	return {
		"actor": actor,
		"actor_name": actor_name,
		"actor_title": title,
		"decision": decision,
	}

func history(account: String) -> Array:
	return entries.get(account, [])

## 合并多个账户的流水；内部转账在两边各有一条记录，按序号只保留一次。
func merged_history(accounts: Array) -> Array:
	var rows: Array = []
	var seen := {}
	for raw in accounts:
		for row in history(str(raw)):
			var seq := int(row.seq)
			if seen.has(seq):
				continue
			seen[seq] = true
			rows.append(row)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a.seq) != int(b.seq):
			return int(a.seq) > int(b.seq)
		return str(a.reason) < str(b.reason))
	return rows

func actor_history(actor: String) -> Array:
	return actors.get(actor, [])

## 收入来源按原因聚合，包含初始资金等所有入账；返回金额从高到低。
func income_sources(account: String) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var bucket: Dictionary = totals.get(account, {})
	for reason in bucket:
		var sum: Dictionary = bucket[reason]
		var amount := int(sum.get("in", 0))
		if amount > 0:
			result.append({
				"reason": str(reason),
				"amount": amount,
				"out": int(sum.get("out", 0)),
				"count": int(sum.get("count", 0)),
				"in_count": int(sum.get("in_count", 0)),
				"out_count": int(sum.get("out_count", 0)),
				"last_cycle": int(sum.get("last_cycle", 0)),
			})
	result.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a.amount) != int(b.amount):
			return int(a.amount) > int(b.amount)
		return str(a.reason) < str(b.reason))
	return result

func income_total(account: String) -> int:
	var total := 0
	for reason in totals.get(account, {}):
		total += int(totals[account][reason].get("in", 0))
	return total

func outflow_total(account: String) -> int:
	var total := 0
	for reason in totals.get(account, {}):
		total += int(totals[account][reason].get("out", 0))
	return total
