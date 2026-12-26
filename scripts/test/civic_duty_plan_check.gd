extends "res://scripts/test/enterprise_checks.gd"

## 班表按船登记：同一公司可为多艘船各保留一张班表；停止只影响所选船，不指定船号才清空该公司全部在班班表。
func _run() -> void:
	var s := UniverseState.create_new()
	s.credits = 30000
	var registered := s.enterprise.register(s, "player", "双船值守航运", 6000, s.enterprise.quote(s))
	check(registered.ok, "登记双船样本企业")
	var id := StringName(registered.id)
	var first := s.enterprise.buy_ship(s, "player", String(id), "qiming_hub", s.enterprise.quote(s))
	var second := s.enterprise.buy_ship(s, "player", String(id), "qiming_hub", s.enterprise.quote(s))
	check(first.ok and second.ok, "样本企业购买两艘货船")
	var ship_a := StringName(first.id)
	var ship_b := StringName(second.id)
	check(s.civic_affairs.schedule(s, &"player", id, ship_a, true, 500).ok, "为第一艘船登记班表")
	check(s.civic_affairs.schedule(s, &"player", id, ship_b, false, 260).ok, "同一企业可为第二艘船另行登记班表")
	check(s.civic_affairs.plans.size() == 2 and s.civic_affairs.plans.has(ship_a) and s.civic_affairs.plans.has(ship_b),
		"班表以船号为键，两张班表并存")
	var plan_a := s.civic_affairs.plans[ship_a] as CivicDutyPlan
	var plan_b := s.civic_affairs.plans[ship_b] as CivicDutyPlan
	check(plan_a.company == id and plan_b.company == id and plan_a.cap == 500 and plan_b.cap == 260
		and plan_a.repeat and not plan_b.repeat, "两张班表各自保留授权上限与连班设置")
	check(plan_a.ref() == "civil-duty/%s/%s/1" % [id, ship_a] and plan_b.ref() == "civil-duty/%s/%s/1" % [id, ship_b],
		"班表流水引用含公司、船号与轮次，不因同公司而撞号")
	check(not s.civic_affairs.schedule(s, &"player", id, ship_a, true, 500).ok, "同一艘船已有在班班表时不能重复登记")
	check(RpgSaveValidation.check(s).is_empty(), "双班表状态通过存档校验：" + RpgSaveValidation.check(s))

	var desk := preload("res://scene/ui/component/tablet/app/enterprise/civic_duty_desk.tscn").instantiate() as CivicDutyDesk
	root.add_child(desk)
	await process_frame
	desk.bind(s, id)
	var vessel := desk.get_node("%Vessel") as OptionButton
	check(vessel.item_count == 2, "值班台列出企业两艘船")
	check(desk._ship() == ship_a, "值班台优先选中正在值守的船")
	check((desk.get_node("%Stop") as Button).disabled == false and (desk.get_node("%Schedule") as Button).disabled == true
		and int((desk.get_node("%Cap") as SpinBox).value) == 500 and (desk.get_node("%Repeat") as CheckBox).button_pressed,
		"值班台按所选船显示在班状态、授权上限与连班设置")
	(desk.get_node("%Stop") as Button).pressed.emit()
	await process_frame
	check(not plan_a.enabled and plan_b.enabled and String((desk.get_node("%Feedback") as Label).text).contains("已停止"),
		"停止只撤回所选船的班表，另一艘船仍值守")
	check((desk.get_node("%Stop") as Button).disabled and not (desk.get_node("%Schedule") as Button).disabled,
		"停班后停止按钮置灰，同一艘船可重新开班")
	check(not s.civic_affairs.schedule(s, &"player", id, ship_b, false, 500).ok, "仍在班的另一艘船不能重复开班")
	vessel.select(1)
	vessel.item_selected.emit(1)
	await process_frame
	check(desk._ship() == ship_b and (desk.get_node("%Stop") as Button).disabled == false
		and int((desk.get_node("%Cap") as SpinBox).value) == 260 and not (desk.get_node("%Repeat") as CheckBox).button_pressed,
		"切换到另一艘船时值班台显示它自己的班表内容")
	(desk.get_node("%Stop") as Button).pressed.emit()
	await process_frame
	check(not plan_b.enabled, "值班台停止按钮只停当前选中的船")
	vessel.select(0)
	vessel.item_selected.emit(0)
	(desk.get_node("%Cap") as SpinBox).value = 180
	(desk.get_node("%Repeat") as CheckBox).button_pressed = true
	(desk.get_node("%Schedule") as Button).pressed.emit()
	await process_frame
	check(plan_a.enabled and plan_a.cap == 180 and plan_a.repeat and not plan_b.enabled, "停班后可为该船重新登记新条件")
	check(s.civic_affairs.schedule(s, &"player", id, ship_b, false, 320).ok and plan_b.enabled, "另一艘船也可同时重新开班")
	check(s.civic_affairs.stop(s, &"player", id).ok, "不指定船号时停止该公司全部在班班表")
	check(not plan_a.enabled and not plan_b.enabled, "两张班表都已停班")
	check(not s.civic_affairs.stop(s, &"player", id).ok, "没有在班班表时停止返回失败")
	check(s.civic_affairs.schedule(s, &"player", id, ship_a, true, 400).ok and plan_a.enabled, "再次为第一艘船开班")
	check(s.civic_affairs.stop(s, &"player", id, ship_b).ok == false and plan_a.enabled, "停止未开班的船不影响其他在班班表")
	check(s.civic_affairs.stop(s, &"player", id, ship_a).ok and not plan_a.enabled, "按船号精确停止在班班表")
	check(RpgSaveValidation.check(s).is_empty(), "班表操作后存档校验通过：" + RpgSaveValidation.check(s))
	desk.queue_free()
	await process_frame
	done("civic_duty_plan")
