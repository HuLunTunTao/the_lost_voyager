class_name TabletNotificationStore
extends RefCounted

const SaveLinks := preload("res://scripts/ui/component/tablet/notification/tablet_notification_links.gd")

signal changed
signal posted(row: Dictionary)

var entries: Array[Dictionary] = []
var _active: Dictionary = {}
var _offers: Dictionary = {}
var _meetings: Dictionary = {}
var _serial := 0


## 这里是三个通知索引的唯一恢复入口；读取同一记录的多个索引保留别名。
func save_reference_ids() -> Dictionary:
	var indexes := {}
	for name: String in SaveLinks.FIELDS:
		indexes[name] = get(name)
	return SaveLinks.encode(entries, indexes)

func restore_reference_ids(refs: Dictionary) -> bool:
	var resolved := SaveLinks.resolve(entries, _serial, refs)
	if resolved.is_empty():
		return false
	for name: String in SaveLinks.FIELDS:
		set(name, resolved[name])
	return true


## text 供标题栏和桌面使用，消息中心保留事件发生时的来源、标题与摘要。
func _add(
	cycle: int, text: String, target: TabletOpenRequest, pending: bool, direct: bool = false,
	kind: StringName = &"", source: String = "", title: String = "", summary: String = "",
	metadata: Dictionary = {},
) -> Dictionary:
	_serial += 1
	var row := {
		"id": _serial, "text": text, "target": target, "cycle": cycle,
		"pending": pending, "direct": direct, "read": false,
		"kind": kind if not kind.is_empty() else target.app,
		"source": source, "title": title if not title.is_empty() else text, "summary": summary,
	}
	# 订阅者同步收到完整记录；额外数据不能覆盖通知的身份或状态。
	row.merge(metadata, false)
	entries.push_front(row)
	changed.emit()
	posted.emit(row)
	return row


func receipt(s: UniverseState, text: String, target: TabletOpenRequest) -> void:
	var station := s.get_station(target.station_id)
	if target.app == &"trade":
		var source := station.display_name + " · 交易所" if station else "交易所"
		_add(s.clock.cycle, text, target, false, false, &"trade", source, "货物成交", text)
	else:
		_add(s.clock.cycle, text, target, false, false, &"finance", "证券交易所",
			s.equity.title(target.subject) + " · 证券清算", text)
	_trim()


func economy_receipt(s: UniverseState, ref: String, title: String, summary: String, target: TabletOpenRequest = null) -> void:
	if entries.any(func(entry: Dictionary) -> bool: return entry.get("economic_ref","") == ref):
		return
	var actual := target if target else TabletOpenRequest.new(&"",&"message")
	_add(s.clock.cycle,title,actual,false,false,
		target.app if target else &"system","自动结算",title,summary,{"economic_ref": ref})
	_trim()


func quest_update(cycle: int, quest: RpgQuestState, action: String) -> void:
	var title := "%s · %s" % [action, quest.title]
	var summary := quest.description
	if quest.status == RpgQuestState.Status.COMPLETED:
		summary = quest.reward_note
	elif quest.status == RpgQuestState.Status.READY_TO_TURN_IN:
		summary = "已达到交付条件，返回启明港领取奖励。"
	else:
		summary = "%d / %d   %s" % [quest.progress, quest.target, summary]
	_add(cycle, title + " · " + summary, TabletOpenRequest.new(&"quest", &"message", String(quest.quest_id)),
		false, false, &"quest", "待办", title, summary)
	_trim()


func intel_unlocked(cycle: int, text: String) -> void:
	_add(cycle, text, TabletOpenRequest.new(&"finance", &"message", "spv"), false, false,
		&"intel", "星查查", "碎星离岸 SPV 档案已解密", "可查阅碎星自由港的股权代持关系。")
	_trim()


func sync(s: UniverseState) -> void:
	var live := {}
	for a in s.enterprise.alerts(s, EnterpriseService.ALERT_SCAN_LIMIT):
		var key := "%s/%s/%s" % [a.company, a.ship, a.status]
		var ship: ConvoyState = s.economy.fleet.ships[a.ship]
		var request := TabletOpenRequest.new(&"enterprise", &"message", a.company, a.ship, a.trip)
		if not _active.has(key):
			_active[key] = _add(
				s.clock.cycle, "%s · %s · %s" % [s.equity.title(a.company), ship.title, a.status], request, true,
				false, &"enterprise", s.equity.title(a.company), ship.title + " · " + str(a.status),
				"前往企业管理查看舰船状态和航次详情。"
			)
		_active[key].target = request
		_active[key].person = a.person
		live[key] = _active[key]
	for key in _active:
		if not live.has(key):
			_active[key].pending = false
			_active[key].target = TabletOpenRequest.new(&"enterprise", &"message")
			_active[key].summary = "经营提醒已解除。"
			_active[key].erase("person")
			changed.emit()
	_active = live
	for offer in s.enterprise.inbox:
		var text := "小胡 · 合伙邀请 #%d · %s" % [offer.id, offer.status]
		if _offers.has(offer.id):
			var old: Dictionary = _offers[offer.id]
			if old.text == text:
				continue
			old.pending = false
			old.target.page = &""
			old.summary = "邀请状态已更新 · " + str(offer.status)
		var request := TabletOpenRequest.new(&"contacts", &"message", "xiaohu")
		var pending: bool = offer.status in ["待答复", "等待靠港"]
		if pending: request.page = str(offer.id)
		_offers[offer.id] = _add(s.clock.cycle, text, request, pending, true, &"contacts",
			"小胡", "合伙邀请 #%d" % offer.id, str(offer.status) + (" · 前往联系人查看邀请" if pending else ""))
	for key in _offers.keys():
		if not s.enterprise.inbox.any(func(o: Dictionary) -> bool: return o.id == key):
			_offers[key].pending = false
			_offers[key].target.page = &""
			_offers[key].summary = "邀请已结束。"
			_offers.erase(key)
			changed.emit()
	_sync_meetings(s)
	_trim()


func _sync_meetings(s: UniverseState) -> void:
	var live := {}
	var dirty := false
	for proposal in s.corporate_governance.proposals:
		var weight := s.corporate_governance.player_vote_weight(s, proposal)
		if weight <= 0.0:
			continue
		var subject := (
			"任命 %s 为企业经理" % OrganizationAccess.title(s, proposal.candidate)
			if proposal.kind == CompanyProposal.Kind.APPOINT_MANAGER
			else "罢免现任经理"
		)
		var title := "第 %04d 号议案 · %s" % [proposal.id, subject]
		var pending := proposal.is_open() and s.corporate_governance.player_pending_weight(s, proposal) > 0.0
		var summary := "你的表决权 %.2f%% · " % (weight / 100.0)
		if proposal.is_open():
			summary += (
				"截止 %s" % GameCalendar.short_label(proposal.deadline_cycle)
				if pending else "已投票，等待 %s 结算" % GameCalendar.short_label(proposal.deadline_cycle)
			)
		else:
			summary += proposal.status_label()
			if not proposal.reason.is_empty():
				summary += " · " + proposal.reason
		var text := "股东会 · %s" % s.equity.title(proposal.company)
		if _meetings.has(proposal.id):
			var old: Dictionary = _meetings[proposal.id]
			if old.title != title or old.text != text or old.summary != summary or old.pending != pending:
				old.title = title
				old.text = text
				old.summary = summary
				old.pending = pending
				dirty = true
			live[proposal.id] = old
			continue
		var target := TabletOpenRequest.new(&"enterprise", &"message", String(proposal.company))
		target.page = &"meeting"
		_meetings[proposal.id] = _add(
			s.clock.cycle, text, target, pending, false, &"enterprise",
			"股东会", title, summary
		)
		live[proposal.id] = _meetings[proposal.id]
	for id in _meetings.keys():
		if not live.has(id):
			_meetings[id].pending = false
			_meetings[id].summary = "议案记录已失效。"
			_meetings.erase(id)
			dirty = true
	if dirty:
		changed.emit()


func _trim() -> void:
	var count := 0
	for row in entries.duplicate():
		if not row.pending:
			count += 1
			if count > 100:
				entries.erase(row)


func unread(app: StringName = &"") -> int:
	var count := 0
	for row in entries:
		if not row.read and (app.is_empty() or row.target.app == app):
			count += 1
	return count

func region_event(cycle: int, well: StringName, company: StringName, term: int, title: String,
		case_ref: String = "") -> void:
	var target := TabletOpenRequest.new(&"governance",&"message",String(well))
	target.well_id = well
	target.company_id = company
	target.term_id = term
	# 沿用既有请求字段保存案号，旧档无需新增序列化列；空案号只回地区公开概况。
	target.vessel = case_ref
	_add(cycle,title,target,false,false,&"governance","ISA 区域管理",title,
		"查看对应历史案卷" if not case_ref.is_empty() else "查看当前地区与有效任期")
	_trim()
