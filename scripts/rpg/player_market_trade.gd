class_name PlayerMarketTrade
extends RefCounted

## 无持久状态：账户、持货和市场库存仍由原有对象持有，地区税款由 governance 报价。

## 商船补货、地区政策等不会递增网络成交版本。按确认时的报价复核，再动账。
static func market_trade(world: UniverseState, station: StringName, item: StringName, side: String, qty: int, expected: Array) -> Dictionary:
	match side:
		"sell": return sell_commodity(world, station, item, qty, expected, UniverseState.SaleIntent.MARKET)
		"buy":
			if not expected.is_empty() and preview_buy(world, station, item, qty).get("signature") != expected:
				return _stale_quote()
			return buy_commodity(world, station, item, qty)
	return {"ok": false, "code": "bad_payload", "reason": "交易方向无效"}

static func _stale_quote() -> Dictionary:
	return {"ok": false, "code": "stale_quote", "reason": "价格、库存或政策已改变，请重新确认", "stale": true}

## 计算某商品的买入上限：库存、货舱空间与逐件累计后的余额三者取最小。
## 返回各限制的件数与最终 max，供交易单说明“为什么最多只能买这么多”。
static func buy_limits(world: UniverseState, station_id: StringName, commodity_id: StringName) -> Dictionary:
	var market := world.market_for(station_id)
	var def := world.commodities.get(commodity_id) as CommodityDef
	if market == null or def == null or not market.has_commodity(commodity_id):
		return {"stock": 0, "space": 0, "credit": 0, "max": 0}
	return _buy_capacity(market, commodity_id, def.cargo_volume, world.free_cargo(), world.credits)


## 同一个快照用于余额和容量上限，不逐件重读钱包。
static func _buy_capacity(market: StationMarketState, commodity_id: StringName, volume: int, free_space: int, cash: int) -> Dictionary:
	var stock := market.stock_of(commodity_id)
	var space := int(free_space / maxi(1, volume))
	var credit := 0
	var pending_stock := stock
	var spent := 0
	for _i in stock:
		var price := market.buy_price_at_stock(commodity_id, pending_stock)
		if spent + price > cash:
			break
		spent += price
		credit += 1
		pending_stock -= 1
	return {
		"stock": stock,
		"space": space,
		"credit": credit,
		"max": mini(stock, mini(space, credit)),
	}


## 单机、房主和来宾使用同一份逐件报价和错误码。校验期间不改钱包和库存。
static func check_purchase(world: UniverseState, station_id: StringName, commodity_id: StringName, quantity: int,
		free_space: int, credits: int) -> Dictionary:
	if quantity <= 0:
		return {"ok": false, "code": "bad_payload", "reason": "购买数量必须大于 0"}
	var market := world.market_for(station_id)
	var def := world.commodities.get(commodity_id) as CommodityDef
	if market == null or def == null or not market.has_commodity(commodity_id):
		return {"ok": false, "code": "bad_payload", "reason": "该站点未挂牌此商品"}
	var stock := market.stock_of(commodity_id)
	if stock < quantity:
		return {"ok": false, "code": "sold_out" if stock <= 0 else "insufficient_stock", "reason": "站点库存不足"}
	if quantity > int(free_space / maxi(1, def.cargo_volume)):
		return {"ok": false, "code": "cargo_full", "reason": "货舱剩余空间不足"}
	# 先按当前价格试算总价，防止余额不足扣一半。
	var preview_cost := int(market.preview_trade(commodity_id, quantity, true).total)
	if preview_cost > credits:
		return {"ok": false, "code": "insufficient_credits", "reason": "信用点不足（需要 %d）" % preview_cost}
	return {"ok": true, "total": preview_cost}


static func buy_commodity(world: UniverseState, station_id: StringName, commodity_id: StringName, quantity: int) -> Dictionary:
	var quote := check_purchase(world, station_id, commodity_id, quantity, world.free_cargo(), world.credits)
	if not quote.ok:
		return quote
	var ref := "buy/%s/%d" % [station_id,world.ledger.sequence+1]
	if not world.ledger.external("player",-int(quote.total),"商品采购",ref,world.actor_context("player","个人决定")):
		return {"ok":false,"reason":"采购款未结算，货物没有变更"}
	var spent := world.market_for(station_id).execute_buy(commodity_id, quantity)
	world.cargo[commodity_id] = world.cargo_qty(commodity_id) + quantity
	if _at_dock(world, station_id):
		world.supply.note_trade(world,&"buy",station_id,commodity_id,quantity,ref,&"player",spent,0,spent)
	world._sync_cargo_quests()
	world.market_changed.emit()
	return {"ok": true, "spent": spent, "quantity": quantity, "ref":ref}


static func sell_limit(world: UniverseState, station_id: StringName, commodity_id: StringName) -> int:
	return _sell_limit(world, world.market_for(station_id), commodity_id, world.cargo_qty(commodity_id))


static func _sell_limit(world: UniverseState, market: StationMarketState, commodity_id: StringName, owned: int) -> int:
	return mini(owned,FreightRoutes.material_room(world,market,commodity_id)) if FreightRoutes.bounded_material(commodity_id) and market else owned


static func check_sale(world: UniverseState, market: StationMarketState, commodity_id: StringName, quantity: int, owned: int) -> Dictionary:
	if quantity <= 0:
		return {"ok": false, "code": "bad_payload", "reason": "卖出数量必须大于 0"}
	if market == null or not market.has_commodity(commodity_id):
		return {"ok": false, "code": "bad_payload", "reason": "该站点不收购此商品"}
	if owned < quantity:
		return {"ok": false, "code": "insufficient_cargo", "reason": "货舱内数量不足"}
	if quantity > _sell_limit(world, market, commodity_id, owned):
		return {"ok": false, "code": "cargo_blocked", "reason": "燃料原料仓位不足（已预留在途货物）"}
	return {"ok": true}


static func remove_cargo(cargo: Dictionary, item: StringName, quantity: int) -> void:
	var left := int(cargo[item]) - quantity
	if left == 0:
		cargo.erase(item)
	else:
		cargo[item] = left


static func _at_dock(world: UniverseState, station: StringName) -> bool:
	return world.docked_station_id == station and world.current_well_id == world.station_well(station)


static func _player_tender(world: UniverseState, station_id: StringName, commodity_id: StringName, quantity: int, intent: UniverseState.SaleIntent) -> RegionalSaleQuote:
	if intent == UniverseState.SaleIntent.MARKET or not _at_dock(world, station_id):
		return null
	return world.supply.contract_quote(world,station_id,commodity_id,quantity,"",&"player")

static func _tender_refusal(world: UniverseState, station_id: StringName, commodity_id: StringName, quantity: int) -> Dictionary:
	var reason := "须在双潮转运站实际停靠，并整批交付 %d 组民用船舶零件。" % CivilianSupply.CONTRACT_QTY
	if station_id==CivilianSupply.YARD and commodity_id==CivilianSupply.COMPONENT and quantity==CivilianSupply.CONTRACT_QTY \
		and world.docked_station_id==station_id and world.current_well_id==CivilianSupply.YARD_WELL:
		reason = "公共采购不可交付："+CivilianSupply.TENDER_TEXT[world.supply.tender_state(world,&"player")]+"。"
	return {"ok":false,"reason":reason,"stale":true}


static func sell_commodity(world: UniverseState, station_id: StringName, commodity_id: StringName, quantity: int, expected: Array = [],
		intent: UniverseState.SaleIntent = UniverseState.SaleIntent.AUTO) -> Dictionary:
	var market := world.market_for(station_id)
	var owned := world.cargo_qty(commodity_id)
	var sale := check_sale(world, market, commodity_id, quantity, owned)
	if not sale.ok:
		return sale
	var market_quote := market.preview_trade(commodity_id,quantity,false)
	var contract := _player_tender(world, station_id,commodity_id,quantity,intent)
	if intent == UniverseState.SaleIntent.TENDER and not contract:
		return _tender_refusal(world, station_id,commodity_id,quantity)
	var terms := _sale_terms(world, station_id, commodity_id, quantity, owned, market_quote, contract)
	var receipt: RegionalSaleQuote = terms.receipt
	var contract_id: String = terms.id
	if not receipt.ok:
		return {"ok":false, "reason":"地区或成交金额无效"}
	if not expected.is_empty() and terms.signature != expected:
		return _stale_quote()
	var rows: Array = []
	var contexts: Array = []
	var ref := contract_id if contract else "sale/%s/%d" % [station_id,world.ledger.sequence+1]
	world.governance.append_payment(rows,receipt,station_id,&"player",ref,"公共采购 · 履约" if contract else "商品出售",
		world,world.actor_context("player","个人决定"),contexts,CivilianSupply.CONTRACT_ACCOUNT if contract else "")
	if not world.ledger.batch(rows, "", contexts):
		return {"ok":false,"reason":"结算失败，货物和库存未变更"}
	if not contract:
		market.execute_sell(commodity_id, quantity)
	remove_cargo(world.cargo, commodity_id, quantity)
	world.governance.record_sale(world,receipt,quantity,false)
	if _at_dock(world, station_id):
		world.supply.note_trade(world,&"sell",station_id,commodity_id,quantity,ref,&"player",receipt.gross,receipt.tax,receipt.net)
	var notify := world.supply.accept_delivery(world, &"player", receipt) if contract else Callable()
	world._sync_cargo_quests()
	if notify.is_valid():
		notify.call()
	world.market_changed.emit()
	return {"ok":true,"gain":receipt.net,"quantity":quantity,"receipt":receipt.snapshot(),
		"gross":receipt.gross,"tax":receipt.tax,"ref":ref,"contract":contract_id}


## 报价及实际提交都从同一份市场快照和同一地区税则取得回执与失效键。
static func _sale_terms(world: UniverseState, station: StringName, item: StringName, quantity: int,
		owned: int, quote: Dictionary, contract: RegionalSaleQuote) -> Dictionary:
	var receipt := contract if contract else world.governance.quote_sale(world, world.station_well(station), quote.total)
	var id := CivilianSupply.CONTRACT_ID if contract else ""
	return {"receipt": receipt, "id": id,
		"signature": [station, item, quantity, owned, quote.stock_before] + receipt.signature() + [id] if receipt.ok else []}


## 买入预览（只读）：数量按可买上限夹紧，返回逐件明细与玩家侧变化。
static func preview_buy(world: UniverseState, station_id: StringName, commodity_id: StringName, quantity: int) -> Dictionary:
	var market := world.market_for(station_id)
	var def := world.commodities.get(commodity_id) as CommodityDef
	if market == null or def == null or not market.has_commodity(commodity_id):
		return {"ok": false, "reason": "该站点未挂牌此商品"}
	var limits := _buy_capacity(market, commodity_id, def.cargo_volume, world.free_cargo(), world.credits)
	var max_qty := int(limits["max"])
	var qty := clampi(quantity, 0, max_qty)
	var quote := market.preview_trade(commodity_id, qty, true)
	quote["signature"] = [station_id, commodity_id, quote.total, qty, max_qty, quote.stock_before]
	var volume := maxi(1, def.cargo_volume)
	quote["ok"] = true
	quote["requested"] = quantity
	quote["quantity"] = qty
	quote["max"] = max_qty
	quote["limits"] = limits
	quote["cargo_volume"] = volume
	quote["credits_after"] = world.credits - int(quote["total"])
	quote["used_cargo_after"] = world.used_cargo() + qty * volume
	quote["held_after"] = world.cargo_qty(commodity_id) + qty
	return quote


## 卖出预览（只读）：数量按持有量夹紧，返回逐件明细与玩家侧变化。
static func preview_sell(world: UniverseState, station_id: StringName, commodity_id: StringName, quantity: int,
		intent: UniverseState.SaleIntent = UniverseState.SaleIntent.AUTO) -> Dictionary:
	var market := world.market_for(station_id)
	var def := world.commodities.get(commodity_id) as CommodityDef
	if market == null or def == null or not market.has_commodity(commodity_id):
		return {"ok": false, "reason": "该站点不收购此商品"}
	var owned := world.cargo_qty(commodity_id)
	var allowed := sell_limit(world, station_id,commodity_id)
	var qty := clampi(quantity,0,allowed)
	var quote := market.preview_trade(commodity_id, qty, false)
	var volume := maxi(1, def.cargo_volume)
	quote["ok"] = true
	quote["requested"] = quantity
	quote["quantity"] = qty
	quote["max"] = allowed
	quote["limits"] = {"owned":owned}
	quote["cargo_volume"] = volume
	var contract := _player_tender(world, station_id,commodity_id,qty,intent)
	if intent == UniverseState.SaleIntent.TENDER and (not contract or quantity != qty):
		if owned < CivilianSupply.CONTRACT_QTY and station_id == CivilianSupply.YARD and commodity_id == CivilianSupply.COMPONENT \
			and world.docked_station_id == station_id and world.current_well_id == CivilianSupply.YARD_WELL \
			and world.supply.tender_state(world,&"player") == CivilianSupply.TenderState.READY:
			return {"ok":false,"reason":"货舱不足 %d 组，不能拆分履约。" % CivilianSupply.CONTRACT_QTY}
		return _tender_refusal(world, station_id,commodity_id,quantity)
	var terms := _sale_terms(world, station_id, commodity_id, qty, owned, quote, contract)
	var receipt: RegionalSaleQuote = terms.receipt
	var contract_id: String = terms.id
	if contract:
		quote["rows"] = [{"quantity":qty,"unit_price":CivilianSupply.CONTRACT_UNIT,"subtotal":receipt.gross}]
		quote["total"] = receipt.gross
		quote["average"] = float(CivilianSupply.CONTRACT_UNIT)
		quote["stock_after"] = quote.stock_before
	quote["contract"] = contract_id
	if not receipt.ok:
		return {"ok":false,"reason":"地区或成交金额无效"}
	quote["credits_after"] = world.credits + receipt.net
	quote["receipt"] = receipt.snapshot()
	quote["signature"] = terms.signature
	quote["used_cargo_after"] = world.used_cargo() - qty * volume
	quote["held_after"] = owned - qty
	return quote
