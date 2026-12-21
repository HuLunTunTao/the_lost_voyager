class_name AccountLedger
extends RefCounted

## 外部收入/支出必须有 sys: 前缀；本系统内的现金只能通过对手方转移。
const LIMIT := 9000000000000000
var balances := {}
var history := {}
var sources := {}
var journal := FundsJournal.new()
var net := 0
var sequence := 0
var cycle := 0

func open(id: String) -> bool:
	if id.is_empty() or id.begins_with("sys:") or balances.has(id):
		return false
	balances[id] = 0
	history[id] = []
	if journal:
		journal.open(id)
	return true

func cash(id: String) -> int:
	return balances.get(id, 0)

func page(id: String, index: int = 0) -> Array:
	var rows: Array = history.get(id, [])
	var first := clampi(index, 0, 4) * 20
	return rows.slice(first, first + 20, 1, true)

func transfer(src: String, dst: String, amount: int, reason: String, ref: String, context: Dictionary = {}) -> bool:
	return batch([[src, dst, amount, reason, ref]], "", [] if context.is_empty() else [context])

func external(id: String, delta: int, reason: String, ref: String = "", context: Dictionary = {}) -> bool:
	if delta == 0:
		return balances.has(id)
	if delta < -LIMIT:
		return false
	var outside := "sys:" + reason
	var rows := [[outside, id, delta, reason, ref]] if delta > 0 else [[id, outside, -delta, reason, ref]]
	return batch(rows, "", [] if context.is_empty() else [context])

## contexts 与 rows 等长时逐行记录决策快照；留空则视为系统自动结算。原子校验失败时不会写入日志。
func batch(rows: Array, create: String = "", contexts: Array = []) -> bool:
	if not contexts.is_empty() and contexts.size() != rows.size():
		return false
	var next := {}
	if create != "":
		if balances.has(create) or create.begins_with("sys:"):
			return false
		next[create] = 0
	var after := []
	var total := net
	for row in rows:
		if not row is Array or row.size() != 5 or not row[2] is int:
			return false
		var src := str(row[0])
		var dst := str(row[1])
		var n: int = row[2]
		if src == dst or n <= 0 or n > LIMIT or str(row[3]).is_empty():
			return false
		if src.begins_with("sys:") and dst.begins_with("sys:"):
			return false
		for id: String in [src, dst]:
			var delta := n if id == dst else -n
			if id.begins_with("sys:"):
				if id.length() == 4:
					return false
				total -= delta
			else:
				if not balances.has(id) and not next.has(id):
					return false
				var value := int(next.get(id, cash(id))) + delta
				if value < 0 or value > LIMIT:
					return false
				next[id] = value
		if total < 0 or total > LIMIT:
			return false
		after.append([next.get(src), next.get(dst)])
	if not create.is_empty():
		open(create)
	balances.merge(next, true)
	net = total
	for i in rows.size():
		var row: Array = rows[i]
		sequence += 1
		var entry := {"seq":sequence, "cycle":cycle, "src":str(row[0]), "dst":str(row[1]),
			"amount":row[2], "reason":row[3], "ref":row[4], "after":after[i]}
		var context: Dictionary = contexts[i] if i < contexts.size() else {}
		var purpose: String = str(context.get("purpose_code", ""))
		if not purpose.is_empty():
			entry["purpose_code"] = purpose
		for id: String in [entry.src, entry.dst]:
			if id.begins_with("sys:"):
				sources[id] = int(sources.get(id, 0)) + (int(row[2]) if id == entry.src else -int(row[2]))
			else:
				history[id].push_front(entry)
				if history[id].size() > 100:
					history[id].pop_back()
		if journal:
			journal.record(entry, context)
	return true
