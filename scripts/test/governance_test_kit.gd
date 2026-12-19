extends "res://scripts/test/enterprise_checks.gd"

func advance(s: UniverseState, cycles: int) -> void:
	s.advance_time(float(cycles * GameClock.PERIOD))

func charter_company(s: UniverseState, name_text := "领航运输") -> StringName:
	s.credits = 11000
	var e := s.enterprise
	var result := e.register(s,"player",name_text,9000,e.quote(s))
	check(result.ok, "创建公司夹具")
	var id := StringName(result.id)
	check(e.buy_ship(s,"player",id,"qiming_hub",e.quote(s)).ok,"购入测试商船")
	var card := e.company(s,id)
	card.stats.deliveries = 3
	return id

func same_accounts(s: UniverseState) -> bool:
	var n := 0
	for cash in s.ledger.balances.values():
		if int(cash)<0: return false
		n += int(cash)
	return n == s.ledger.net

func charter_open(s: UniverseState) -> RegionalState:
	var r := s.governance.region(GovernanceService.RIM)
	if s.clock.cycle < r.deadline-GovernanceService.WINDOW:
		advance(s,r.deadline-GovernanceService.WINDOW-s.clock.cycle)
	return r
