extends "res://scripts/test/enterprise_checks.gd"

func _run() -> void:
	var s := UniverseState.create_new()
	var l := s.ledger
	var e := s.enterprise
	check(s.credits == 1200, "新局金额")
	var net := l.net
	check(l.transfer("xiaohu","player",30,"测试","1") and l.net == net and s.credits==1230,"守恒")
	var seq := l.sequence
	for id in ["player","?"]:
		check(not l.transfer("player",id,10,"重复","1"),"非法对手")
	check(not l.batch([["player","xiaohu",1,"测试","2"],["player","xiaohu",1230,"测试","3"]]) and l.sequence==seq and s.credits==1230,"原子回滚")
	check(not l.external("player",AccountLedger.LIMIT,"溢出"),"整数溢出")
	e.introduce(s)
	e.cooperate(s)
	e.introduce(s)
	e.cooperate(s)
	check(s.people.xiaohu.health_of_relation==20,"重复介绍")
	check(s.recruit_wingmate(&"bailu").ok and not s.recruit_wingmate(&"bailu").ok and s.people.bailu.job=="随队","招募")
	var cash := l.cash("xiaohu")
	s.advance_time(12)
	var fleet := s.economy.fleet
	var ship: ConvoyState = fleet.ships.express1
	fleet.arrive(s,ship,ship.trip)
	check(l.cash("xiaohu")==cash and s.people.xiaohu.location(s).contains("→"),"中途发薪或位置错误")
	s.advance_time(6)
	fleet.arrive(s,ship,ship.trip)
	fleet.arrive(s,ship,ship.trip)
	check(l.cash("xiaohu")==cash+20 and l.page("xiaohu")[0].ref=="express1/1","工资")
	check(not UniverseState.create_new().people.xiaohu.known,"新局串号")
	s.credits = 0
	check(l.external("player",0,"紧急救援") and s.credits==0,"空账户")
	done("rpg_people_accounts")
