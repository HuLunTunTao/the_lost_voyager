extends RefCounted

## 存档只写通知 ID，不复制正文。三个索引中的值读回后必须指向 entries 中的同一条记录。
const FIELDS := {
	"_active": "顶层 messages/_active，按通知 ID 重连",
	"_offers": "顶层 messages/_offers，按通知 ID 重连",
	"_meetings": "顶层 messages/_meetings，按通知 ID 重连",
}

static func encode(entries: Array[Dictionary], indexes: Dictionary) -> Dictionary:
	var out := {}
	for name: String in FIELDS:
		var map := {}
		for key in indexes[name]:
			var row: Dictionary = indexes[name][key]
			if entries.has(row):
				map[key] = row.id
		out[name] = map
	return out

## 全部索引通过后才交给通知中心；空字典是失败，合法的空索引仍有三个键。
static func resolve(entries: Array[Dictionary], serial: int, refs: Dictionary) -> Dictionary:
	var by_id := {}
	for row in entries:
		if not row.get("id") is int or row.id <= 0 or row.id > serial or by_id.has(row.id):
			return {}
		if not row.get("target") is TabletOpenRequest or not row.get("pending") is bool or not row.get("read") is bool:
			return {}
		by_id[row.id] = row
	var out := {}
	for name: String in FIELDS:
		if not refs.get(name) is Dictionary:
			return {}
		var map := {}
		for key in refs[name]:
			if not by_id.has(refs[name][key]):
				return {}
			map[key] = by_id[refs[name][key]]
		out[name] = map
	return out
