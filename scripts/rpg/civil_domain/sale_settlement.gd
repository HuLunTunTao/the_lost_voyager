class_name CivilSaleSettlement
extends RefCounted

## 民用销售的含税报价与成组付款分录。现场交易与离线模拟共用；不读取世界或时钟。
static func rate_for(region: RegionalState, tax_enabled: bool) -> int:
	return region.tax_bps if region and tax_enabled else 0

## 先折算整万、再算余数，整单四舍五入；避免按件或浮点小数重复舍入。
@warning_ignore("integer_division")
static func portion(amount: int, bps: int, rounded := false) -> int:
	return amount / 10000 * bps + ((amount % 10000) * bps + (5000 if rounded else 0)) / 10000

static func quote_sale(id: StringName, gross: int, known_well: bool, region: RegionalState, tax_enabled := true) -> RegionalSaleQuote:
	var result := RegionalSaleQuote.new()
	result.well = id
	if not known_well or gross < 0 or gross > AccountLedger.LIMIT:
		return result
	result.ok = true
	result.gross = gross
	result.net = gross
	if not region:
		return result
	result.treasury = region.treasury
	result.holder = region.holder
	result.term = region.term
	result.version = region.version
	result.rate = rate_for(region, tax_enabled)
	result.tax = portion(gross,result.rate,true)
	result.net = gross - result.tax
	result.share = portion(result.tax,region.share_bps) if region.kind == RegionalState.Authority.ENTERPRISE else 0
	result.retained = result.tax - result.share
	return result

## 只追加计划，不写账、库存、财政活动或收据；调用方统一提交整笔。
static func append_payment(rows: Array, quote: RegionalSaleQuote, station: StringName, seller: StringName, ref: String, reason: String,
		seller_context: Dictionary = {}, authority_context: Dictionary = {}, contexts: Array = [], payer: String = "") -> void:
	var source := payer if not payer.is_empty() else "sys:" + String(station)
	if quote.net > 0:
		rows.append([source, seller, quote.net, reason, ref])
		contexts.append(seller_context)
	if quote.retained > 0:
		rows.append([source, quote.treasury, quote.retained, "商品税 · 地方留存", ref])
		contexts.append(authority_context)
	if quote.share > 0:
		rows.append([source, quote.holder, quote.share, "商品税 · 企业分成", ref])
		contexts.append(authority_context)
