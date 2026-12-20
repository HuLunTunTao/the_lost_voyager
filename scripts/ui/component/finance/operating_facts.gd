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
	%Quote.text = "%d Cr / 股  ·  交易所行情" % s.exchange.prices[id] if s.exchange.prices.has(id) else "未上市 · 无实时行情"
	%Profit.text = "%+d Cr  ·  %s" % [co.realized if co.managed else co.operating_result,
		"累计已实现经营结果" if co.managed else "累计经营事件记录"]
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
