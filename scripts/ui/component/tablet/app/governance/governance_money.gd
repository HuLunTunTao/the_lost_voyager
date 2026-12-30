class_name GovernanceMoney
extends RefCounted

static func amount(value: int) -> String:
	var src := str(absi(value))
	var out := ""
	for i in src.length():
		if i > 0 and (src.length() - i) % 3 == 0:
			out += ","
		out += src[i]
	return ("-" if value < 0 else "") + out + " Cr"

static func percent(bps: int) -> String:
	return "%d%%" % floori(bps/100.0)

static func risk(level: int) -> String:
	return ["○ ○ ○  低","◆ ○ ○  中","◆ ◆ ○  高"][clampi(level,0,2)]

static func request(id: StringName, term := 0, company: StringName = &"", page: StringName = &"") -> TabletOpenRequest:
	var result := TabletOpenRequest.new(&"governance",&"link",id)
	result.well_id = id
	result.term_id = term
	result.company_id = company
	result.page = page
	return result

## 统一政府政策面板入口：平板 → 组织 → 某政府 → 政府政策、区域治理页「调整政策」、驻防页「查看保护贸易」共用。
## subject 携带政府 ID，well_id 带入当前井，filter_id 带入当前政策；page=&"policy" 为现行可编辑视图。
static func policy_request(government_id: StringName, well_id: StringName = &"", policy_id: StringName = &"",
		source: StringName = &"link") -> TabletOpenRequest:
	var result := TabletOpenRequest.new(&"governance", source, String(government_id))
	result.page = &"policy"
	result.well_id = well_id
	result.filter_id = policy_id
	return result

## 信誉案件「事发时法规」：按事发井与星历周期打开同一面板的历史只读版本；政府为空时从版本记录解析事发时责任政府。
static func policy_history_request(well_id: StringName, cycle: int, policy_id: StringName = &"",
		government_id: StringName = &"", source: StringName = &"link") -> TabletOpenRequest:
	var result := TabletOpenRequest.new(&"governance", source, String(government_id))
	result.page = &"policy_history"
	result.well_id = well_id
	result.term_id = maxi(0, cycle)
	result.filter_id = policy_id
	return result
