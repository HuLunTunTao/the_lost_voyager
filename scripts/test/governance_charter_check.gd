extends "res://scripts/test/governance_test_kit.gd"

func _run() -> void:
	var s := UniverseState.create_new()
	var g := s.governance
	var id := charter_company(s)
	check(not g.charter_quote(s,GovernanceService.RIM,id).ok,"窗口前拒绝")
	var r := charter_open(s)
	var term := r.term
	var old := r.holder
	var q := g.charter_quote(s,r.well,id)
	var balance := s.ledger.cash(id)
	check(q.ok,"开放后有实际资格")
	check(g.reserve_charter(s,q).ok and s.ledger.cash(id)==balance-GovernanceService.PRICE,"公司付费一次")
	check(not g.reserve_charter(s,q).ok and not g.charter_quote(s,r.well,id).ok,"防止重放和并行占位")
	check(r.holder==old and not g.can_manage(s,r),"预约不是治理权")
	var player := s.credits
	var firm: Dictionary = s.equity.owners[id].duplicate()
	var port := s.get_station_operator(&"shattered_outpost")
	advance(s,r.deadline-s.clock.cycle)
	check(r.holder==id and r.term==term+1 and g.can_manage(s,r),"到期切换")
	check(s.credits==player and s.equity.owners[id]==firm and s.get_station_operator(&"shattered_outpost")==port,"账户、股权与运营方独立")
	check(not g.policy(s,r.well,&"player",term,r.version,800,2).ok,"旧任期命令无效")
	var version := r.version
	check(g.policy(s,r.well,&"player",r.term,version,800,2).ok and r.tax_bps==100,"延迟生效")
	check(not g.policy(s,r.well,&"player",r.term,version,300,1).ok,"草案版本冲突")
	advance(s,1)
	check(r.tax_bps==800 and r.service==2,"下期生效")
	check(g.assign(s,r.well,r.term,&"lingyin",1).ok and g.can_manage(s,r,&"lingyin"),"委托负责人")
	check(g.assign(s,r.well,r.term,&"",1).ok and not g.can_manage(s,r,&"lingyin"),"撤销立即失权")
	var tmp := UniverseState.create_new()
	var id2 := charter_company(tmp,"退款测试")
	var h := charter_open(tmp)
	var pre := tmp.ledger.cash(id2)
	var old_profit: int = tmp.equity.companies[id2].realized
	check(tmp.governance.reserve_charter(tmp,tmp.governance.charter_quote(tmp,h.well,id2)).ok,"早退前付款")
	check(tmp.governance.force_transfer(tmp,h.well,&"iron_civil") and tmp.ledger.cash(id2)==pre and tmp.equity.companies[id2].realized==old_profit,"提前移交自动退款及冲销")
	tmp.governance.force_transfer(tmp,h.well,&"qiming_civil")
	check(tmp.ledger.cash(id2)==pre,"不能重复退款")
	var fallback := UniverseState.create_new()
	var initial := fallback.governance.region(GovernanceService.RIM)
	advance(fallback,GovernanceService.INITIAL_TERM)
	check(initial.holder==GovernanceService.FALLBACK and initial.term==2,"空缺自动续任")
	check(same_accounts(s) and same_accounts(tmp),"内部账户守恒")
	done("governance_charter")
