extends "res://tools/testing/civil_sandbox/network.gd"

## 自愿启用的资金闭环；没有航费、工资或消费款的隐式外部来源。
func conventions() -> Dictionary:
	var result := super.conventions()
	result["payments"] = "only named finite accounts: fares are escrowed on dispatch; completed cargo trips pay wages and operations; retail purchases are separately taxed, bought and consumed"
	return result

func purchase(id: String, cost: int, ref: String) -> bool:
	var r: Dictionary = cfg.routes[id]
	return ledger.batch([[r.carrier,cfg.sites[r.origin].owner,cost,"产地购货",ref],
		CivilFreightTerms.reservation(r.carrier,cfg.civil_payments.escrow,ref)])

func append_trip_payment(id: String, ref: String, rows: Array, contexts: Array) -> void:
	var terms: Dictionary = cfg.civil_payments
	for leg: Array in CivilFreightTerms.completed(terms.escrow,terms.captains[id],terms.operations,ref):
		rows.append(leg)
		contexts.append({})

func delivery_legs(id: String, buyer: String, since: int) -> Array:
	var legs := super.delivery_legs(id,buyer,since)
	# Wholesale sales precede the escrow payout in the same atomic ledger transaction.
	legs.append_array(journal_legs(cfg.civil_payments.escrow,since))
	return legs

func consume_lot(id: String, d: Dictionary, market: StationMarketState, qty: int) -> void:
	var customer: Dictionary = cfg.civil_payments.customers[id]
	qty = mini(qty,int(customer.lot))
	var gross := int(market.preview_trade(d.item,qty,true).total)
	var q := CivilSaleSettlement.quote_sale(d.site,gross,true,regions[d.site])
	if not q.ok or gross <= 0:
		invalid("invalid civilian retail quote")
		return
	var payer: String = customer.payer
	var ref := "demand/%s/%d" % [id,cycle]
	var rows := []
	var contexts := []
	CivilSaleSettlement.append_payment(rows,q,d.site,cfg.sites[d.site].owner,ref,"零售消费",{},{},contexts,payer)
	var since := ledger.sequence
	var data := {"demand_id":id,"site":d.site,"item":d.item,"qty":qty,"payer":payer,"gross":gross}
	if not ledger.batch(rows,"",contexts):
		data["reason"] = "buyer_cash"
		add_event("consume_blocked",data)
		return
	if market.execute_buy(d.item,qty)!=gross:
		invalid("retail price changed during synchronous purchase")
		return
	consumed[id] += qty
	data.merge({"ref":ref,"net":q.net,"tax":q.tax,"legs":journal_legs(payer,since)})
	add_event("consume",data)
