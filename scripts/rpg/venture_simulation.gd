class_name VentureSimulation
extends RefCounted

var active := false
var invested := false
var trials := 0
var valuation := 5000
var series_a := false

func start(s: UniverseState) -> void:
	if active or not s.story_flags.get("xingjian_angel_voucher", false):
		return
	active = true
	s.ledger.external("startup", 5000, "试航开局经营金", "", s.actor_context("xingjian", "创始经营金", "创始人"))
	s.equity.transfer(&"startup", "xingjian", "player", 500.0)
	s.economy.fleet.add(s, &"trial", "星见试航号", &"startup", &"qiming_hub", 8)
	_report(s, "星见动力兑现 5% 原始股，试航号启航在即")

func invest(s: UniverseState) -> String:
	if not active or invested or series_a or s.credits < 500:
		return "无法追加，请检查轮次和余额"
	invested = true
	s.ledger.transfer("player", "startup", 500, "追加投资", "startup", s.actor_context("player", "个人投资"))
	valuation += 500
	s.equity.issue_startup("player", 500.0 / valuation)
	_report(s, "星见动力获自由舰长追加投资 500 Cr")
	return "已追加 500 Cr"

func settle(s: UniverseState, amount: int) -> void:
	if not active:
		return
	trials += 1
	valuation = clampi(valuation + amount, 1200, 1000000)
	if trials == 3:
		series_a = true
		s.equity.issue_startup("fund", 0.20)
		valuation = roundi(valuation * 1.25)
		_report(s, "星云 VC 领投 A 轮，星见动力投后估值 %d Cr" % valuation)

func sell(s: UniverseState, all: bool) -> String:
	var units := float(s.equity.owners.startup.get("player", 0.0)) * (1.0 if all else 0.5)
	var gain := roundi(valuation * units / EquityGraph.TOTAL)
	if not series_a or gain <= 0 or not s.equity.transfer(&"startup", "player", "fund", units):
		return "暂无可转让股权"
	s.ledger.external("player", gain, "老股转让", "startup", s.actor_context("player", "个人投资"))
	return "老股转让到账 %d Cr" % gain

func _report(s: UniverseState, title: String) -> void:
	s.feed.post(s, EconomyEvent.new(&"venture", &"startup", 0, title))
