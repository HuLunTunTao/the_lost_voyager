extends GutTest

func test_quote_rounding_authority_split_and_invalid_well() -> void:
	var region := RegionalState.new(&"delta",&"operator",500)
	region.term = 3
	region.version = 9
	region.share_bps = 7000
	var sale := CivilSaleSettlement.quote_sale(&"delta",50,true,region)
	# 2.5 Cr tax is rounded once; a government never distributes an enterprise share.
	assert_eq(sale.signature(),[&"delta",&"operator",3,9,500,50,3])
	assert_eq([sale.net,sale.retained,sale.share],[47,3,0])
	region.kind = RegionalState.Authority.ENTERPRISE
	var enterprise := CivilSaleSettlement.quote_sale(&"delta",50,true,region)
	assert_eq([enterprise.net,enterprise.retained,enterprise.share],[47,1,2])
	var disabled := CivilSaleSettlement.quote_sale(&"delta",50,true,region,false)
	assert_eq(disabled.signature(),[&"delta",&"operator",3,9,0,50,0])
	assert_eq(disabled.treasury,region.treasury)
	var unregulated := CivilSaleSettlement.quote_sale(&"plain",50,true,null)
	assert_true(unregulated.ok)
	assert_eq([unregulated.net,unregulated.tax,unregulated.treasury],[50,0,""])
	assert_false(CivilSaleSettlement.quote_sale(&"missing",50,false,region).ok)
	assert_false(CivilSaleSettlement.quote_sale(&"delta",-1,true,region).ok)
	assert_false(CivilSaleSettlement.quote_sale(&"delta",AccountLedger.LIMIT+1,true,region).ok)
	var max_sale := CivilSaleSettlement.quote_sale(&"delta",AccountLedger.LIMIT,true,region)
	assert_eq(max_sale.tax,450000000000000)
	assert_eq(max_sale.net + max_sale.retained + max_sale.share,AccountLedger.LIMIT)

func test_ordered_payment_legs_use_actual_payer_context_and_atomic_batch() -> void:
	var region := RegionalState.new(&"delta",&"owner",500)
	region.kind = RegionalState.Authority.ENTERPRISE
	region.share_bps = 7000
	var sale := CivilSaleSettlement.quote_sale(&"delta",50,true,region)
	var ref := "trade/42"
	var seller := {"actor":"seller-manager","purpose_code":"sale"}
	var authority := {"actor":"governor","purpose_code":"tax"}
	var rows := []
	var contexts := []
	CivilSaleSettlement.append_payment(rows,sale,&"port",&"carrier",ref,"货运",seller,authority,contexts,"client")
	assert_eq(rows,[["client",&"carrier",47,"货运",ref],["client",region.treasury,1,"商品税 · 地方留存",ref],
		["client",&"owner",2,"商品税 · 企业分成",ref]])
	assert_eq(contexts,[seller,authority,authority])
	var ledger := AccountLedger.new()
	for id: String in ["client","carrier",region.treasury,"owner"]: ledger.open(id)
	assert_true(ledger.external("client",49,"开户","open"))
	var before := [ledger.sequence,ledger.journal.recorded,ledger.balances.duplicate(true),ledger.history.duplicate(true)]
	assert_false(ledger.batch(rows,"",contexts))
	assert_eq([ledger.sequence,ledger.journal.recorded,ledger.balances,ledger.history],before)
	assert_true(ledger.external("client",1,"补足","top-up"))
	assert_true(ledger.batch(rows,"",contexts))
	assert_eq([ledger.cash("client"),ledger.cash("carrier"),ledger.cash(region.treasury),ledger.cash("owner"),ledger.net],
		[0,47,1,2,50])
	assert_eq(ledger.history["carrier"][0].purpose_code,"sale")
	assert_eq(ledger.history["owner"][0].purpose_code,"tax")
	var default_rows := []
	CivilSaleSettlement.append_payment(default_rows,sale,&"port",&"carrier",ref,"货运")
	assert_eq(default_rows[0][0],"sys:port")
	var qty_before := default_rows.size()
	CivilSaleSettlement.append_payment(default_rows,CivilSaleSettlement.quote_sale(&"delta",0,true,region),
		&"port",&"carrier",ref,"零额不入账")
	assert_eq(default_rows.size(),qty_before)
