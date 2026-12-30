extends "res://scripts/ui/component/tablet/app/paged_list.gd"

var profile_id := ""
## 当前展开的信誉案件编号（人物档案历史法规返回同一案情用），随 contacts 页快照保存。
var open_case_id := -1
@onready var _dossier: PersonDossier = %Dossier


func _ready() -> void:
	super()
	$Header/All.pressed.connect(_choose.bind(""))
	_dossier.back_requested.connect(_close_profile)
	_dossier.case_changed.connect(_on_case_changed)
	_refresh()


func _refresh(preserve_profile_view: bool = true) -> void:
	_pending_refresh = false
	if not is_inside_tree():
		return
	if not profile_id.is_empty():
		pending = false
		_confirmation = Callable()
		_clear()
		$Confirm.hide()
		$Header.hide()
		$Scroll.hide()
		$Poster.hide()
		feedback.hide()
		_dossier.show()
		_dossier.bind(state, profile_id, true, preserve_profile_view)
		if open_case_id > 0:
			_dossier.restore_open_case(open_case_id)
		return
	if pending:
		return
	_dossier.hide()
	$Poster.show()
	super()


## 应用自己解释打开请求：仅由经理在原 subject 非空分支调用，不放在 _ready。
func open_request(request: TabletOpenRequest) -> void:
	profile_id = ""
	selected = request.subject
	asset = request.vessel
	section = 1 if not request.vessel.is_empty() else 0
	trip_target = request.trip
	mode = str(request.app)
	clear_query()
	cancel_pending()
	if not request.page.is_empty():
		reveal_offer.call_deferred(request.page)


func _open_profile(id: String) -> void:
	if not PersonDirectory.visible_person(state,id):
		return
	profile_id = id
	open_case_id = -1
	_dossier.open_case_id = -1
	pending = false
	_confirmation = Callable()
	_refresh(false)
	_dossier.focus_back()

func _on_case_changed(case_id: int) -> void:
	open_case_id = case_id


func close_profile() -> bool:
	if profile_id.is_empty():
		return false
	_close_profile()
	return true


func _close_profile() -> void:
	if profile_id.is_empty():
		return
	profile_id = ""
	open_case_id = -1
	_dossier.open_case_id = -1
	$Poster.show()
	_refresh()


func _render() -> void:
	$Header/All.visible = not selected.is_empty()
	var count := 0
	for p: PersonState in state.people.values():
		if (
			not p.known
			or (not selected.is_empty() and selected != p.id)
			or (not query.is_empty() and not (p.title + p.id).containsn(query))
		):
			continue
		count += 1
		var line := _row(main)
		line.name = "Contact_" + str(p.id).validate_node_name()
		var posting := PersonProfile.posting(state, p)
		var identity := "%s   /   %s" % [p.title, posting.job]
		if not posting.employer.is_empty():
			identity += "   ·   " + posting.employer
		_note(line, identity + "   ·   %s：%s" % [posting.area_label, posting.area])
		var live_label := _note(line, "实时位置：%s" % String(state.person_whereabouts(p.id).get("summary", "暂无权威实时定位")), 18)
		live_label.name = "LiveWhereabouts"
		_button(line, "查看档案", _open_profile.bind(p.id))
		if not p.employer.is_empty() and state.equity.visible(StringName(p.employer)):
			_button(line, "星查查 · " + state.equity.title(p.employer), _jump.bind("eye", p.employer))
		var ship := state.economy.fleet.ships.get(p.vessel) as ConvoyState
		if ship:
			_note(main, "%s · 第 %d 趟 · %s" % [ship.title, ship.trip, "有意合作" if p.willing else "尚未确认合作意向"], 18)
		if not p.decisions.is_empty():
			_note(main, p.decisions.front(), 18)
		if p.id == "xiaohu":
			if not p.willing:
				_button(main, "愿意一起做生意", service.cooperate.bind(state))
			for msg in service.inbox:
				var invitation := _note(
					main,
					(
						"邀约 #%d · %s   /   小胡出资 %d，另付登记费 200；你出资 %d Cr，持股 %.2f%%，经理小胡 · %s 截止"
						% [
							msg.id,
							msg.status,
							msg.own,
							msg.partner,
							100.0 * msg.partner / (msg.own + msg.partner),
							GameCalendar.short_label(int(msg.until))
						]
					)
				)
				invitation.name = "Offer" + str(msg.id)
				if msg.status == "已接受" and msg.has("company"):
					_button(main, "星查查 · " + state.equity.title(msg.company), _jump.bind("eye", msg.company))
				if msg.status == "待答复":
					var buttons := _row(main)
					_button(
						buttons,
						"接受并出资",
						_confirm.bind(
							"接受邀约",
							service.answer.bind(state, "player", msg.id, true),
							{
								"kicker": "确认出资",
								"lead": "小胡出资 %s，另付登记费。你持股 %.2f%%，经理由小胡担任。" % [
									TabletReceipt.credits(msg.own),
									100.0 * msg.partner / (msg.own + msg.partner),
								],
								"rows": [
									{"label": "你的出资", "value": TabletReceipt.credits(msg.partner), "tone": "out", "hero": true},
									{"rule": true, "label": "个人余额", "value": "%s → %s" % [
										TabletReceipt.credits(state.credits), TabletReceipt.credits(state.credits - msg.partner)]},
								],
							}
						)
					)
					_button(buttons, "拒绝", _execute.bind(service.answer.bind(state, "player", msg.id, false)))
		main.add_child(HSeparator.new())
	if count == 0:
		_note(main, "没有匹配的联系人。可去启明港找小红，请她介绍小胡。")


func reveal_offer(id: StringName) -> void:
	var invitation := main.get_node_or_null("Offer" + String(id)) as Control
	if invitation and is_visible_in_tree():
		$Scroll.ensure_control_visible(invitation)
