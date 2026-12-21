class_name EnclaveWatch
extends RefCounted

## 沉沙湾的联络场景完全非战斗。只有治理记录、消息与自愿通行承诺，不生成物理敌对单位。
const SITE := &"silt_haven"
const RADIO_TITLE := "沉沙湾 · 公开联络"
const CONTACTS := {
	&"silt_relay_keeper":{"person":"silt_nacre","role":"公开通联"},
	&"silt_record_keeper":{"person":"silt_tamarisk","role":"值班记录"},
	&"silt_aid_witness":{"person":"silt_drift","role":"救援见证"},
}
enum Stage { OBSERVED, DEFERRED, OFFERED, PASSAGE, DECLINED, REPORTED, RELIEVED, LAPSED }
enum Watch { AVAILABLE, SECONDARY, STANDBY }
var stage := Stage.OBSERVED
var episode := 1
var revision := 1
var members: Dictionary = {}
var entries: Array[Dictionary] = []
var next_at := 0
var greeted := false
var reporter: StringName
var approved_by: StringName
var note := "灰帆值班团队可在公开频道联系；本站区没有港口或战斗巡逻流程。"

func _init() -> void:
	_rotate()

func _rotate() -> void:
	var i := 0
	members.clear()
	for id in CONTACTS:
		members[id] = (i+episode-1)%3
		i += 1

func title() -> String:
	return ["等待公开联络","已挂断／可再联系","正在等待回应","民事通行已约定","对方未同意","公开报告待核实","通航支援已验收","本轮报告未核实"][stage]

static func duty_label(value: int) -> String:
	return ["当值","备勤","随时待命"][clampi(value,0,2)]

func _result(ok: bool, message: String) -> Dictionary:
	return {"ok":ok,"reason":message}

func _history(s: UniverseState, action: StringName, message: String) -> void:
	entries.push_front({"epoch":episode,"time":s.clock.cycle,"action":action,"reason":message})
	if entries.size()>36: entries.pop_back()

func _emit(s: UniverseState, change: int, next: int, action: StringName, message: String) -> Dictionary:
	stage = change
	revision += 1
	next_at = next
	note = message
	_history(s,action,message)
	s.market_changed.emit()
	return _result(true,message)

func contact(s: UniverseState, actor: StringName) -> Dictionary:
	if actor!=&"player" or s.current_well_id!=SITE or not s.docked_station_id.is_empty():
		return _result(false,"只有现场的本人可打开公开频道")
	if not greeted:
		greeted = true
		for contact_id in CONTACTS:
			var id := PersonDirectory.for_interactable(contact_id)
			if id==CONTACTS[contact_id].person: PersonDirectory.discover(s,id)
		_history(s,&"contact","已通过公开联络认识本班三位登记人员，没有撰造冲突或实际拦截。")
		s.market_changed.emit()
	return _result(true,note)

func choices() -> Dictionary:
	return {"talk":stage in [Stage.OBSERVED,Stage.DEFERRED],
		"defer":stage in [Stage.OBSERVED,Stage.DECLINED],
		"report":stage in [Stage.OBSERVED,Stage.DEFERRED,Stage.DECLINED,Stage.PASSAGE]}

func respond(s: UniverseState, actor: StringName, watch: int, expected: int, action: StringName) -> Dictionary:
	if actor!=&"player" or s.current_well_id!=SITE or not greeted or not s.docked_station_id.is_empty() \
			or watch!=episode or expected!=revision or not choices().get(String(action),false):
		return _result(false,"角色、坐标或公开值班版本不匹配；没有提交。")
	match action:
		&"talk":
			return _emit(s,Stage.OFFERED,s.clock.cycle+2,action,"已询问本班是否同意和平通行。退出频道等候回应，不支付通行费。")
		&"defer":
			return _emit(s,Stage.DEFERRED,0,action,"已挂断，可继续自主通行或稍后重新联络。未付费，没有发布指控。")
		&"report":
			reporter = actor
			approved_by = &""
			return _emit(s,Stage.REPORTED,s.clock.cycle+30,action,
				"只报送公开观察，待有资质的现场值守核验；现在不扣信誉、不自动公报归责。")
	return _result(false,"无法识别公开响应。")

func confirm_relief(s: UniverseState, crew: PublicSecurityCrew) -> void:
	if stage!=Stage.REPORTED or s.clock.cycle>=next_at or crew.location!=SITE or crew.progress<8 \
			or s.public_security.crews.get(crew.id)!=crew or reporter==&"":
		return
	approved_by = crew.owner
	s.reputation.record(s,crew.owner,reporter,4,"沉沙湾公开观察经实名通航队核验","enclave_watch/%d/verified" % episode)
	_emit(s,Stage.RELIEVED,s.clock.cycle+24,&"relief","现场公共通航队已经核验并完成本次支援；仅记录正式确认，不归责到任何无证据对象。")

func advance(s: UniverseState) -> void:
	if next_at==0 or s.clock.cycle<next_at: return
	match stage:
		Stage.OFFERED:
			if s.public_security.pressure<92:
				_emit(s,Stage.PASSAGE,s.clock.cycle+24,&"accepted","双方公开确认本班和平通行；不转移管辖，不调整私人贸易。")
			else:
				_emit(s,Stage.DECLINED,0,&"declined","对方未承诺本班通行。可挂断或提交可核实的公开观察。")
		Stage.REPORTED:
			_emit(s,Stage.LAPSED,s.clock.cycle+12,&"lapsed","本轮未得到现场核验，没有发放奖励、扣减名誉或登记有罪方。")
		Stage.RELIEVED, Stage.LAPSED, Stage.PASSAGE:
			episode += 1
			greeted = false
			reporter = &""
			approved_by = &""
			_rotate()
			_emit(s,Stage.OBSERVED,0,&"new_watch","已换班：同一公开团队轮班，上一轮记录仍可查询。")
