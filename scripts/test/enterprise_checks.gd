extends "res://scripts/test/automated_check_tree.gd"

var failures := 0
var checks := 0

func _initialize() -> void:
	_run.call_deferred()

func check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		if failures < 8:
			push_error(message)

func done(label: String) -> void:
	print(label, " COMPLETE checks=", checks, " failures=", failures, " muted=",AudioServer.is_bus_mute(0))
	finish_check(1 if failures else 0)

func fixture(s: UniverseState) -> void:
	for well in s.wells.values():
		var market := s.market_for(well.station_id)
		if not market: continue # 真实无站井不参与港口行情夹具。
		for key in s.commodities:
			var source: bool = (well.station_id == &"qiming_station") == (key in [&"compute_chip",&"synth_milk_tea"])
			market.configure_entry(key, 100, 42 if source else 1, 18, 0.6 if source else 1.8)
		well.danger_level = 0

func setup_firms(s: UniverseState) -> Array:
	s.credits = 12000
	var ids := []
	var service := s.enterprise
	for name_text in ["甲","乙"]:
		var co := service.register(s,"player",name_text,4000,service.quote(s))
		check(co.ok,"登记失败")
		ids.append(co.id)
		check(service.buy_ship(s,"player",co.id,"qiming_hub",service.quote(s)).ok,"交付失败")
	check(pass_manager(s,ids[1],"ajiu").ok,"委托失败")
	return ids


## 测试夹具：以玩家可代表的全部登记票投赞成，直到议案结束。
func pass_manager(s: UniverseState, company: StringName, candidate: StringName, proposer: StringName = &"player") -> Dictionary:
	var result := s.corporate_governance.propose_manager(s, company, proposer, candidate)
	if not result.ok:
		return result
	var proposal: CompanyProposal = result.proposal
	for holder in proposal.eligible.keys():
		if not proposal.is_open():
			break
		if s.corporate_governance.player_can_instruct(s, StringName(holder)):
			result = s.corporate_governance.cast_vote(
				s, proposal.id, StringName(holder), CompanyProposal.Vote.YES)
	return result


func _run() -> void:
	pass
