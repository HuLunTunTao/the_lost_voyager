extends SceneTree

## Analytical scenario orchestrator, not a replacement for the in-game freight AI.
## Operating facts (prices, batches, reserve releases, ledger postings and taxes)
## come from production classes. The scenario chooses demand and transport timing.
var cfg: Dictionary
var markets := {}
var model := CivilProvisioningModel.new()
var ledger := AccountLedger.new()
var region: RegionalState
var origin: StringName
var dest: StringName
var item: StringName
var recipe: StringName
var order: IndustryOrder
var events: Array = []
var periods: Array = []
var cargo_qty := 0
var due := 0
var demand := 0
var consumed := 0
var cycle := 0
var trip := 0
var rng := RandomNumberGenerator.new()
var fixed := {}
var failure := ""

func _initialize() -> void:
	run.call_deferred()

func run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 2:
		printerr("Expected an input and an output path")
		quit(2)
		return
	var raw: Variant = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	if not raw is Dictionary:
		printerr("Invalid scenario")
		quit(2)
		return
	cfg = raw
	if not setup():
		printerr("Invalid production scenario: " + failure)
		quit(2)
		return
	var opening := snapshot()
	for tick in range(1, int(cfg.cycles) + 1):
		cycle = tick
		ledger.cycle = cycle
		demand_step()
		production_step()
		arrive()
		consume()
		dispatch()
		if not failure.is_empty():
			printerr(failure)
			quit(2)
			return
		periods.append(snapshot())
	var report := {"opening":opening, "periods":periods, "events":events, "final":periods.back(),
		"conventions":{"clock":"demand / production / due arrival / consumption / dispatch",
		"transport":"one occupied outbound capacity slot until paid delivery; no return leg",
		"source_reserves":"finite opening reserves of represented, configured source goods",
		"cash":"startup capitalization only; buyer, producer, carrier and government are distinct accounts",
		"demand":"unfilled demand carries forward; delivery pays at destination, consumption removes owned stock"}}
	var output := FileAccess.open(args[1], FileAccess.WRITE)
	if not output:
		printerr("Cannot create output")
		quit(2)
		return
	output.store_string(JSON.stringify(report))
	output.close()
	quit(0)

func setup() -> bool:
	origin = StringName(cfg.route.origin)
	dest = StringName(cfg.route.destination)
	item = StringName(cfg.route.item)
	recipe = StringName(cfg.recipe)
	if not model.orders.has(recipe):
		failure = "unknown native recipe"
		return false
	order = model.orders[recipe]
	if order.station != origin or order.output != item:
		failure = "route must ship the selected recipe's output from its actual station"
		return false
	var active := 0
	for site: String in cfg.markets:
		var m := StationMarketState.new()
		m.station_id = StringName(site)
		for good: String in cfg.markets[site]:
			var row: Dictionary = cfg.markets[site][good]
			m.configure_entry(StringName(good),int(row.base_price),int(row.stock),int(row.target),float(row.bias))
		markets[StringName(site)] = m
	for batch: IndustryOrder in model.orders.values():
		if markets.has(batch.station) and markets[batch.station].has_commodity(batch.output):
			active += 1
	if active != 1:
		failure = "this single-line scenario requires exactly one active native recipe"
		return false
	for good in order.inputs:
		if not markets[origin].has_commodity(good):
			failure = "missing listed recipe input: " + str(good)
			return false
	for id in ["producer","carrier","buyer","treasury"]:
		ledger.open(id)
	if not ledger.external("carrier", int(cfg.carrier_cash), "opening", "seed/carrier") or not ledger.external("buyer", int(cfg.buyer_cash), "opening", "seed/buyer"):
		failure = "opening capitalization failed"
		return false
	region = RegionalState.new(dest, &"government", int(cfg.tax_bps))
	region.treasury = "treasury"
	rng.seed = int(cfg.seed)
	for e: Dictionary in cfg.demand_events:
		fixed[int(e.cycle)] = int(e.qty)
	return true

func event(kind: String, fields: Dictionary) -> void:
	var row := {"kind":kind,"cycle":cycle}
	row.merge(fields)
	events.append(row)

func blocked(action: String, reason: String, qty: int) -> void:
	event("blocked",{"action":action,"reason":reason,"qty":qty,"item":item})

func reserves() -> Dictionary:
	var active := {}
	for site in CivilProvisioningModel.SOURCES:
		var desc: Dictionary = CivilProvisioningModel.SOURCES[site]
		if markets.has(site) and markets[site].has_commodity(desc.item):
			active[site] = int(model.stored[site])
	return active

func snapshot() -> Dictionary:
	var stock := {}
	for site in markets:
		var m: StationMarketState = markets[site]
		var quantities := {}
		for good in m.entries:
			quantities[good] = m.stock_of(good)
		stock[site] = quantities
	var holding := order.stage in [IndustryOrder.Stage.BUILDING,IndustryOrder.Stage.INSPECTION]
	return {"cycle":cycle,"stock":stock,"reserve":reserves(),"balances":ledger.balances.duplicate(),
		"ledger_sequence":ledger.sequence,"external_net":ledger.net,"sources":ledger.sources.duplicate(),
		"cargo":{"item":item,"qty":cargo_qty,"due":due},"demand":demand,"consumed":consumed,
		"backlog":demand-consumed,"batches":order.batches,"wip":{"recipe":recipe,
		"stage":["materials","building","inspection","complete"][order.stage],
		"inputs":order.inputs.duplicate() if holding else {}}}

func demand_step() -> void:
	var qty := 0
	if not fixed.is_empty():
		qty = int(fixed.get(cycle,0))
	elif (cycle-1) % int(cfg.demand_every) == 0:
		var jitter := int(cfg.demand_jitter)
		qty = maxi(0,int(cfg.demand) + (rng.randi_range(-jitter,jitter) if jitter > 0 else 0))
	if qty > 0:
		demand += qty
		event("demand",{"item":item,"qty":qty,"site":dest})

func production_step() -> void:
	var old_reserve := reserves()
	var old_stage := order.stage
	var old_batches := order.batches
	model.step(cycle, markets)
	for site in old_reserve:
		var released := int(old_reserve[site]) - int(model.stored[site])
		if released > 0:
			event("source_release",{"site":site,"item":CivilProvisioningModel.SOURCES[site].item,"qty":released})
	if old_stage in [IndustryOrder.Stage.COMPLETE,IndustryOrder.Stage.MATERIALS] and order.stage == IndustryOrder.Stage.BUILDING:
		event("batch_started",{"site":origin,"recipe":recipe,"inputs":order.inputs.duplicate()})
	if order.batches != old_batches:
		event("batch_completed",{"site":origin,"recipe":recipe,"item":item,"qty":order.quantity})

func cash_legs(payer: String, since: int) -> Array:
	var rows := []
	for entry: Dictionary in ledger.page(payer):
		if int(entry.seq) <= since: break
		rows.append({"seq":entry.seq,"src":entry.src,"dst":entry.dst,"amount":entry.amount,
			"ref":entry.ref,"reason":entry.reason})
	rows.reverse()
	return rows

func dispatch() -> void:
	var need := demand - consumed
	if cargo_qty > 0 or need <= 0: return
	if int(cfg.capacity) <= 0:
		blocked("dispatch","capacity",need)
		return
	var seller: StationMarketState = markets[origin]
	var depot: StationMarketState = markets[dest]
	var qty := mini(need,mini(int(cfg.capacity),seller.stock_of(item)))
	if qty <= 0:
		blocked("dispatch","source_stock",need)
		return
	var room := 2 * depot.target_stock_of(item) - depot.stock_of(item)
	qty = mini(qty,room)
	if qty <= 0:
		blocked("dispatch","destination_room",need)
		return
	var cost := int(seller.preview_trade(item,qty,true).total)
	var ref := "trip/%d/buy" % (trip+1)
	var since := ledger.sequence
	if not ledger.transfer("carrier","producer",cost,"产地购货",ref):
		blocked("dispatch","carrier_cash",qty)
		return
	if seller.execute_buy(item,qty) != cost:
		failure = "committed origin price differed from its synchronous production quote"
		return
	trip += 1
	cargo_qty = qty
	due = cycle + int(cfg.delay)
	event("dispatch",{"origin":origin,"dest":dest,"item":item,"qty":qty,"cost":cost,
		"ref":ref,"due":due,"trip":trip,"legs":cash_legs("carrier",since)})

func arrive() -> void:
	if cargo_qty == 0 or cycle < due: return
	var depot: StationMarketState = markets[dest]
	if depot.stock_of(item) + cargo_qty > 2 * depot.target_stock_of(item):
		blocked("delivery","destination_room",cargo_qty)
		return
	var gross := int(depot.preview_trade(item,cargo_qty,false).total)
	var terms := CivilSaleSettlement.quote_sale(dest,gross,true,region,true)
	if not terms.ok:
		failure = "invalid destination regional sale quote"
		return
	var ref := "trip/%d/sale" % trip
	var rows: Array = []
	var contexts: Array = []
	CivilSaleSettlement.append_payment(rows,terms,dest,&"carrier",ref,"到港成交",{},{},contexts,"buyer")
	var since := ledger.sequence
	if not ledger.batch(rows,"",contexts):
		blocked("delivery","buyer_cash",cargo_qty)
		return
	if depot.execute_sell(item,cargo_qty) != gross:
		failure = "committed destination price differed from its synchronous production quote"
		return
	event("delivery",{"origin":origin,"dest":dest,"item":item,"qty":cargo_qty,
		"gross":terms.gross,"tax":terms.tax,"net":terms.net,"ref":ref,"trip":trip,"legs":cash_legs("buyer",since)})
	cargo_qty = 0
	due = 0

func consume() -> void:
	var depot: StationMarketState = markets[dest]
	var qty := mini(depot.stock_of(item),demand-consumed)
	if qty <= 0: return
	depot.entries[item].stock -= qty
	consumed += qty
	event("consume",{"site":dest,"item":item,"qty":qty})
