extends "res://scripts/test/enterprise_checks.gd"

func _run() -> void:
	var s := UniverseState.create_new()
	var e := s.enterprise
	var q := e.quote(s)
	var co := e.register(s,"player"," 航线 A ",600,q)
	check(co.ok and s.credits==400 and s.ledger.cash(co.id)==600,"登记扣款")
	check(not e.register(s,"player","B",0,q).ok,"重复请求")
	for name_text in [" 航线 a","\n","test\nfoo","ISA","碎星离岸 SPV","星穹物流",""]:
		check(not e.register(s,"player",name_text,0,e.quote(s)).ok,"名称")
	check(not e.register(s,"player","负数",-1,e.quote(s)).ok,"负数")
	check(not e.buy_ship(s,"player",co.id,"qiming_hub",e.quote(s)).ok and s.ledger.cash(co.id)==600 and e.assets(s,co.id).is_empty(),"资金不足")
	check(s.equity.directory("航线").has(co.id) and s.equity.investments("player").has(co.id) and not s.equity.visible("spv"),"目录")
	var other := e.register(s,"player","B",0,e.quote(s))
	check(other.ok and s.ledger.cash(other.id)==0 and s.credits==200,"空公司")
	q = e.quote(s)
	s.advance_time(36)
	check(not e.top_up(s,"player",co.id,1,q).ok,"过期")
	s.credits = 2000
	check(e.top_up(s,"player",co.id,1000,e.quote(s)).ok,"补资")
	check(not e.buy_ship(s,"xiaohu",co.id,"qiming_hub",e.quote(s)).ok,"越权")
	q = e.quote(s)
	var ship := e.buy_ship(s,"player",co.id,"qiming_hub",q)
	check(ship.ok and s.equity.operates[ship.id]==co.id and s.owned_ships.size()==1,"经营资产归属")
	check(not e.buy_ship(s,"player",co.id,"qiming_hub",q).ok and s.ledger.cash(co.id)==400,"重复购船")
	done("rpg_company_registration")
