class_name DividendSplit
extends RefCounted

## 纯计算：把整数分红按原持股映射与传入的 TOTAL 分到有序收款人。
## 不读取账本、UI、时钟或全局；调用方负责股东账户存在性并在写账前把空结果转回原错误。
static func split(amount: int, owners: Dictionary, total: float) -> Dictionary:
	var parts := {}
	var fractions := {}
	var left := amount
	for holder in owners:
		var exact: float = amount * owners[holder] / total
		parts[holder] = floori(exact)
		fractions[holder] = exact - floori(exact)
		left -= int(parts[holder])
	var ids := parts.keys()
	ids.sort_custom(func(a, b): return str(a) < str(b) if is_equal_approx(fractions[a], fractions[b]) else fractions[a] > fractions[b])
	if left < 0 or left > ids.size():
		return {}
	for i in left:
		parts[ids[i]] += 1
	return {"order": ids, "parts": parts}
