class_name OperatingFacts
extends VBoxContainer

const PANEL := String("res://scene/ui/component/finance/operating_facts.tscn")

static func mount(view: Control, s: UniverseState, company: StringName) -> OperatingFacts:
	var card := (load(PANEL) as PackedScene).instantiate() as OperatingFacts
	view.add_child(card)
	card.bind(s,company)
	return card

func bind(s: UniverseState, id: StringName) -> void:
	var co := s.equity.companies.get(id) as CompanyState
	visible = co!=null
	if not co: return
	%Quote.text = "%d Cr / 股  ·  模拟交易所行情  ·  %s" % [s.exchange.prices[id],GameCalendar.short_label(s.clock.cycle)] \
		if s.exchange.prices.has(id) else "未上市 · 无模拟报价"
	%Profit.text = "%+d Cr  ·  累计已实现结算" % co.realized
	%SignalFacts.text = "本企业 %+d  ·  随持股传导 %+.1f" % [co.operating_result,co.consolidated_result]
	%Cash.text = "%d Cr  ·  当前经营现金" % s.ledger.cash(id) if s.enterprise.authorized(s,id) else "未向当前查看方披露"
	var list := s.enterprise.assets(s,id)
	var deliveries := 0
	var total := 0
	for ship in list:
		for row: Dictionary in ship.history.slice(0,5):
			if int(row.get("qty",0))<=0: continue
			deliveries += 1
			total += int(row.get("net",0))
	%Recent.text = "%+d Cr  ·  %d 个近期载货航次" % [total,deliveries] if deliveries>0 else "暂无可比较的近期载货记录"
