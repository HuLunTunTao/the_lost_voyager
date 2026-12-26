class_name EquityGraph
extends RefCounted

## 按被投资方索引股东。流通股用一万股为总股本，未上市股权保留小数。
const TOTAL := 10000.0
const NAMES := {
	"mirror_info":"镜海信息技术公司", "summer_food":"长夏食品联合公司",
	"tycoon":"天穹财阀", "fund":"星云 VC",
	"qiming_shield":"启明盾卫私人军事公司",
	"holding":"天穹控股", "spv":"碎星离岸 SPV", "float":"流通股池",
	"stlg":"星穹物流", "qiming_commerce":"启明商业", "red_iron_mining":"赤铁矿业",
	"shattered_freeport":"碎星自由港", "startup":"星见动力"
}
var companies: Dictionary = {}
var government_titles: Dictionary = {}
var owners: Dictionary = {
	"mirror_info":{"fund":6000.0,"holding":4000.0},
	"summer_food":{"qiming_commerce":6500.0,"fund":3500.0},
	"qiming_shield":{"qiming_civil":6000.0,"fund":4000.0},
	"holding":{"tycoon":10000.0}, "spv":{"tycoon":10000.0}, "fund":{"tycoon":6000.0,"xingjian":4000.0},
	"stlg":{"holding":5500.0,"red_iron_mining":800.0,"float":3700.0},
	"qiming_commerce":{"holding":6000.0,"float":4000.0},
	"red_iron_mining":{"stlg":7000.0,"holding":3000.0},
	"shattered_freeport":{"spv":10000.0},
	"startup":{"xingjian":9000.0,"spv":1000.0}
}
var control: Dictionary = {"startup":"xingjian"}
var operates: Dictionary = {}
signal disclosure_changed
var revealed := false:
	set(value):
		if revealed == value: return
		revealed = value
		disclosure_changed.emit()
var _cache: Dictionary = {}
var _investments: Dictionary = {}
var revision := 0

func invalidate() -> void:
	revision += 1
	_cache.clear()
	_investments.clear()

func title(id: StringName) -> String:
	if id == &"unknown" or (id == &"spv" and not revealed):
		return "未披露代持"
	if companies.has(id):
		return companies[id].title
	var entry := PersonDirectory.authored(id)
	return entry.display_name if entry else government_titles.get(id,NAMES.get(id,String(id)))

func visible(id: StringName) -> bool:
	if id == &"unknown" or (id == &"spv" and not revealed):
		return false
	var person := PersonDirectory.authored(id)
	return companies.has(id) or NAMES.has(id) or government_titles.has(id) or (person!=null and person.opening_account)

# 股东 → 被投公司反向索引，翻页和拖拽时不扫描全部公司。
func investments(id: StringName) -> Dictionary:
	if _investments.is_empty():
		for child in owners:
			for holder in owners[child]:
				if not _investments.has(holder):
					_investments[holder] = {}
				_investments[holder][child] = owners[child][holder]
	if not visible(id):
		return {}
	var result: Dictionary = _investments.get(id, {}).duplicate()
	if not revealed:
		result.erase("spv")
	return result

func directory(query: String) -> Array[StringName]:
	var result: Array[StringName] = []
	var ids := NAMES.duplicate()
	ids.merge(companies)
	ids.merge(government_titles)
	for id in ids:
		if not visible(id):
			continue
		var text := "%s %s %s" % [title(id), id, StockExchange.SYMBOL.get(id, "")]
		if query.is_empty() or text.containsn(query):
			result.append(id)
	return result


func _init() -> void:
	for id in owners:
		companies[id] = CompanyState.new(id, NAMES[id])

func shareholders(id: StringName, public_view: bool = true) -> Dictionary:
	if public_view and not revealed and id == &"spv":
		return {}
	var result: Dictionary = owners.get(id, {}).duplicate()
	if public_view and not revealed and result.has("spv"):
		result["unknown"] = result["spv"]
		result.erase("spv")
	return result

func controller(id: StringName, public_view: bool = true) -> String:
	# 已并入的空壳跟随存续公司，不把自己报成实控人。
	var heir := survivor(id)
	if not heir.is_empty() and heir != id:
		return controller(heir, public_view)
	var node := String(id)
	var seen := {}
	while owners.has(node):
		if seen.has(node):
			return "循环控制"
		seen[node] = true
		var next := String(control.get(node, ""))
		var row := shareholders(node, public_view)
		if next.is_empty():
			for key in row:
				if row[key] > TOTAL / 2.0 and key != "float":
					next = key
		if next.is_empty() or next == "unknown":
			return "未披露"
		node = next
	return title(node) if visible(node) else "未披露"

func exposure(target: StringName, public_view: bool = true) -> Dictionary:
	var key := "%s/%s/%s" % [target, public_view, revealed]
	if not _cache.has(key):
		var out := {"weights":{}, "cycles":[], "paths":{}, "members":{}}
		_walk(String(target), 1.0, [], out, public_view)
		_cache[key] = out
	return _cache[key]

func _walk(node: String, weight: float, path: Array, out: Dictionary, public_view: bool) -> void:
	if path.size() >= 6:
		return
	var row := shareholders(node, public_view)
	for key in row:
		if key == node or path.has(key):
			# 同一条回边只记录一次，保留可展示的闭环路径。
			var edge := [key, node]
			if not out.paths.has(edge):
				var chain := path.slice(path.find(key)) if key != node else []
				chain.append(node)
				chain.append(key)
				chain.reverse()
				out.paths[edge] = chain
				out.cycles.append(edge)
				for member in chain:
					out.members[member] = true
			continue
		var w := weight * float(row[key]) / TOTAL
		out.weights[key] = float(out.weights.get(key, 0.0)) + w
		_walk(key, w, path + [node], out, public_view)

func transfer(id: StringName, source: String, dest: String, units: float) -> bool:
	var row: Dictionary = owners.get(id, {})
	if not is_finite(units) or units <= 0 or units > float(row.get(source, 0.0)):
		return false
	row[source] -= units
	if is_zero_approx(row[source]):
		row.erase(source)
	row[dest] = float(row.get(dest, 0.0)) + units
	invalidate()
	return true

func issue_startup(dest: String, fraction: float) -> void:
	for key in owners.startup:
		owners.startup[key] *= 1.0 - fraction
	owners.startup[dest] = float(owners.startup.get(dest, 0.0)) + TOTAL * fraction
	invalidate()


## 吸收合并后被吸收方只保留登记、账户和流水，股权行整行移除。
func merged(id: StringName) -> bool:
	return companies.has(id) and not owners.has(id)


## 空壳的承继公司；未合并的公司没有承继方。
func survivor(id: StringName) -> StringName:
	if not merged(id):
		return &""
	return StringName(control.get(String(id), ""))


## 合并后的股权行纯计算：双方互持注销，其余股东按净资产比折股并归一化到总股本。
## ratio 为被吸收方每一股换取的吸收方股数；为 INF 表示吸收方净资产为零，原股东不保留股份。
## 不修改任何状态；没有可承接的股东时返回空表。
func merged_row(acquirer: StringName, target: StringName, ratio: float) -> Dictionary:
	var left: Dictionary = owners.get(String(acquirer), {})
	var right: Dictionary = owners.get(String(target), {})
	var weights := {}
	var kept := 1.0 / (1.0 + ratio)
	var issued := ratio / (1.0 + ratio)
	if is_inf(ratio):
		kept = 0.0
		issued = 1.0
	for holder in left:
		if String(holder) == String(target) or float(left[holder]) <= 0.0:
			continue
		var share := float(left[holder]) * kept
		if share > 0.0:
			weights[holder] = float(weights.get(holder, 0.0)) + share
	for holder in right:
		if String(holder) == String(acquirer) or float(right[holder]) <= 0.0:
			continue
		var share := float(right[holder]) * issued
		if share > 0.0:
			weights[holder] = float(weights.get(holder, 0.0)) + share
	var total := 0.0
	for holder in weights:
		total += float(weights[holder])
	if total <= 0.0:
		return {}
	for holder in weights:
		weights[holder] = float(weights[holder]) * TOTAL / total
	return weights


## 执行吸收合并的股权过户；被吸收方的控制键改记吸收方，供存档校验与界面辨认空壳。
func merge_owners(acquirer: StringName, target: StringName, ratio: float) -> Dictionary:
	var weights := merged_row(acquirer, target, ratio)
	if weights.is_empty():
		return {}
	owners[String(acquirer)] = weights
	owners.erase(String(target))
	control[String(target)] = String(acquirer)
	# 被吸收方在其他公司的持股同样由存续公司承继；双方自己的股权行已在上方重建。
	for company in owners:
		if String(company) == String(acquirer) or String(company) == String(target):
			continue
		var row: Dictionary = owners[company]
		if not row.has(target):
			continue
		var units := float(row[target])
		row.erase(target)
		if String(acquirer) != String(company):
			row[acquirer] = float(row.get(acquirer, 0.0)) + units
	for key in control.keys():
		if key != String(target) and String(control[key]) == String(target):
			control[key] = String(acquirer)
	invalidate()
	return weights

func settle(id: StringName, amount: int) -> Dictionary:
	var affected: Dictionary = exposure(id, false).weights.duplicate()
	affected[id] = 1.0
	companies[id].operating_result += amount
	for parent in affected:
		if companies.has(parent):
			companies[parent].consolidated_result += amount * float(affected[parent])
	return affected


## 只从当前主体出发，按已披露的股份逐层取得控制。来源保留首次过半时的证据，
## 避免把取得控制后才解锁的交叉持股反算成取得控制的原因。
func portfolio(subject: StringName) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	if not visible(subject):
		return rows
	var controlled := {subject:true}
	var frontier := [subject]
	var stakes := {}
	while not frontier.is_empty():
		var following := []
		for holder in frontier:
			var children := investments(holder)
			for child in children:
				var units := float(children[child])
				if units <= 0 or controlled.has(child) or not companies.has(child):
					continue
				if not stakes.has(child):
					stakes[child] = {"id":child,"direct":0.0,"votes":0.0,"sources":{}}
				var stake: Dictionary = stakes[child]
				if holder == subject:
					stake.direct = units
				stake.sources[holder] = units
				stake.votes += units
				if stake.votes > TOTAL / 2.0 and not following.has(child):
					following.append(child)
		for child in following:
			controlled[child] = true
		frontier = following
	for stake: Dictionary in stakes.values():
		stake.kind = 0 if stake.direct > TOTAL / 2.0 else 1 if controlled.has(stake.id) else 2
		# 不把子公司持有的少数股权算作本主体的直接投资。
		if stake.kind != 2 or stake.direct > 0:
			rows.append(stake)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a.kind != b.kind:
			return a.kind < b.kind
		return a.direct > b.direct if a.direct != b.direct else String(a.id) < String(b.id))
	return rows


func majority_holder(company: StringName) -> StringName:
	var disclosed := shareholders(company)
	for holder in disclosed:
		if holder != "float" and visible(holder) and disclosed[holder] > TOTAL / 2.0:
			return holder
	return &""
