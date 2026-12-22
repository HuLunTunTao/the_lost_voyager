class_name StationMarketState
extends RefCounted

## 单座空间站的商品市场状态，按库存与目标库存比值实时浮动定价。

const MIN_PRICE_MULTIPLIER: float = 0.45
const MAX_PRICE_MULTIPLIER: float = 1.90
const SELL_SPREAD: float = 0.92

var station_id: StringName = &""
var station_name: String = ""
## 所属企业标识，为 Phase 2 骑砍商队与股权穿透预留挂钩点。
var company_id: StringName = &""
## commodity_id -> { "stock": int, "target_stock": int, "base_price": int, "bias": float }
var entries: Dictionary = {}


func configure_entry(
		commodity_id: StringName,
		base_price: int,
		stock: int,
		target_stock: int,
		bias: float = 1.0
	) -> void:
	entries[commodity_id] = {
		"stock": maxi(0, stock),
		"target_stock": maxi(1, target_stock),
		"base_price": maxi(1, base_price),
		"bias": clampf(bias, 0.4, 2.5),
	}


func has_commodity(commodity_id: StringName) -> bool:
	return entries.has(commodity_id)


func stock_of(commodity_id: StringName) -> int:
	if not entries.has(commodity_id):
		return 0
	return int(entries[commodity_id]["stock"])


func target_stock_of(commodity_id: StringName) -> int:
	if not entries.has(commodity_id):
		return 1
	return int(entries[commodity_id]["target_stock"])


## 有限货源转入市场；返回实际出库量，调用方据此扣减自己的储备和累计表。
## limit 是本周期批量上限（可已扣除在途占位），不是仓储容量。
func release_from_reserve(item: StringName, remaining: int, limit: int) -> int:
	if not has_commodity(item): return 0
	var room := maxi(0, 2 * target_stock_of(item) - stock_of(item))
	var released := mini(remaining, clampi(limit, 0, room))
	entries[item].stock += released
	return released


func price_multiplier(commodity_id: StringName) -> float:
	if not entries.has(commodity_id):
		return 1.0
	return _price_multiplier_at_stock(commodity_id, stock_of(commodity_id))


func _price_multiplier_at_stock(commodity_id: StringName, stock: int) -> float:
	var row: Dictionary = entries[commodity_id]
	var target := float(maxi(1, int(row["target_stock"])))
	var bias := float(row["bias"])
	# 库存低于目标时涨价，高于目标时打折；用平滑比值避免 stock=0 除零。
	var scarcity := (target + 4.0) / (float(maxi(0, stock)) + 4.0)
	return clampf(scarcity * bias, MIN_PRICE_MULTIPLIER, MAX_PRICE_MULTIPLIER)


## 以指定库存试算买入价；不修改行情，供预览与实际成交共用同一公式。
func buy_price_at_stock(commodity_id: StringName, stock: int) -> int:
	if not entries.has(commodity_id):
		return 0
	var base := float(entries[commodity_id]["base_price"])
	return maxi(1, int(round(base * _price_multiplier_at_stock(commodity_id, stock))))


func sell_price_at_stock(commodity_id: StringName, stock: int) -> int:
	var buy := buy_price_at_stock(commodity_id, stock + 1)
	if buy <= 0:
		return 0
	return maxi(1, int(floor(float(buy) * SELL_SPREAD)))


func buy_price(commodity_id: StringName) -> int:
	if not entries.has(commodity_id):
		return 0
	return buy_price_at_stock(commodity_id, stock_of(commodity_id))


func sell_price(commodity_id: StringName) -> int:
	if not entries.has(commodity_id):
		return 0
	return sell_price_at_stock(commodity_id, stock_of(commodity_id))


## 只读试算一批交易：逐件价格、合计、成交后库存与下一件价格。
## rows 会把连续同价的件次合并；调用方必须自行按数量上限夹紧，本函数不修改行情。
func preview_trade(commodity_id: StringName, quantity: int, is_buy: bool) -> Dictionary:
	var stock := stock_of(commodity_id)
	if quantity <= 0 or not entries.has(commodity_id):
		return {
			"quantity": 0,
			"rows": [],
			"total": 0,
			"average": 0.0,
			"stock_before": stock,
			"stock_after": stock,
			"target_stock": target_stock_of(commodity_id),
			"base_price": int(entries[commodity_id]["base_price"]) if entries.has(commodity_id) else 0,
			"bias": float(entries[commodity_id]["bias"]) if entries.has(commodity_id) else 1.0,
			"multiplier": price_multiplier(commodity_id),
			"next_buy_price": buy_price(commodity_id),
			"next_sell_price": sell_price(commodity_id),
		}
	var taken := mini(quantity, stock) if is_buy else quantity
	var rows: Array[Dictionary] = []
	var total := 0
	for _i in taken:
		var price := buy_price_at_stock(commodity_id, stock) if is_buy else sell_price_at_stock(commodity_id, stock)
		total += price
		if not rows.is_empty() and int(rows[-1]["unit_price"]) == price:
			rows[-1]["quantity"] = int(rows[-1]["quantity"]) + 1
			rows[-1]["subtotal"] = int(rows[-1]["subtotal"]) + price
		else:
			rows.append({"quantity": 1, "unit_price": price, "subtotal": price})
		stock += -1 if is_buy else 1
	return {
		"quantity": taken,
		"rows": rows,
		"total": total,
		"average": float(total) / float(taken) if taken > 0 else 0.0,
		"stock_before": stock_of(commodity_id),
		"stock_after": stock,
		"target_stock": target_stock_of(commodity_id),
		"base_price": int(entries[commodity_id]["base_price"]),
		"bias": float(entries[commodity_id]["bias"]),
		"multiplier": price_multiplier(commodity_id),
		"next_buy_price": buy_price_at_stock(commodity_id, stock),
		"next_sell_price": sell_price_at_stock(commodity_id, stock),
	}


func execute_buy(commodity_id: StringName, quantity: int) -> int:
	return _execute_trade(commodity_id, quantity, true)


func execute_sell(commodity_id: StringName, quantity: int) -> int:
	return _execute_trade(commodity_id, quantity, false)


func _execute_trade(commodity_id: StringName, quantity: int, is_buy: bool) -> int:
	var quote := preview_trade(commodity_id, quantity, is_buy)
	if quote.quantity > 0:
		entries[commodity_id].stock = quote.stock_after
	return quote.total
