extends SceneTree

## 仅负责民用推演的时序与线路意图；库存价格、投产、税基和付款均走游戏内核。
var cfg: Dictionary
var markets := {}
var regions := {}
var model := CivilProvisioningModel.new()
var ledger := AccountLedger.new()
var active := {}
var cargo := {}
var demand := {}
var consumed := {}
var incoming := {}
var events: Array = []
var rng := RandomNumberGenerator.new()
var cycle := 0
var failure := ""

func _initialize() -> void:
	run.call_deferred()

func setup() -> bool:
	rng.seed = int(cfg.seed)
	for acct: String in cfg.accounts:
		if not ledger.open(acct) or not ledger.external(acct,int(cfg.accounts[acct]),"opening","seed/"+acct):
			return invalid("invalid capitalization")
	for site: String in cfg.sites:
		var m := StationMarketState.new()
		m.station_id = StringName(site)
		var row: Dictionary = cfg.sites[site]
		for item: String in row.goods:
			var g: Dictionary = row.goods[item]
			m.configure_entry(StringName(item),int(g.base_price),int(g.stock),int(g.target),float(g.bias))
		markets[site] = m
		var region := RegionalState.new(StringName(site),&"government",int(row.tax_bps))
		region.treasury = cfg.treasury
		regions[site] = region
		incoming[site] = {}
		var src: Dictionary = CivilProvisioningModel.SOURCES.get(site,{})
		if not src.is_empty() and m.has_commodity(src.item):
			if not cfg.reserves.has(site) or int(cfg.reserves[site]) > src.limit:
				return invalid("missing reserve or amount above native limit at "+site)
			model.stored[site] = int(cfg.reserves[site])
		elif cfg.reserves.has(site):
			return invalid("reserve declared without an active source at "+site)
	for id in model.orders:
		var order: IndustryOrder = model.orders[id]
		var m: StationMarketState = markets.get(order.station)
		if m == null or not m.has_commodity(order.output): continue
		for material in order.inputs:
			if not m.has_commodity(material):
				return invalid("missing input "+str(material)+" for "+str(id))
		active[id] = order
	for id: String in cfg.routes:
		var r: Dictionary = cfg.routes[id]
		for order: IndustryOrder in active.values():
			if order.station == StringName(r.destination) and order.output == StringName(r.item):
				return invalid("incoming route overlaps local recipe output: "+id)
		cargo[id] = {"qty":0,"due":0,"trip":0}
	for id: String in cfg.demands:
		demand[id] = 0
		consumed[id] = 0
	return true

func invalid(reason: String) -> bool:
	failure = reason
	return false

func run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 2:
		quit(2)
		return
	cfg = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	if not setup():
		printerr(failure)
		quit(2)
		return
	var opening := snapshot()
	var periods := []
	# Python writes canonical sorted scenario keys. Explicitly sort the competition list.
	var route_ids: Array = cfg.routes.keys()
	route_ids.sort()
	for tick in range(1,int(cfg.cycles)+1):
		cycle = tick
		ledger.cycle = cycle
		advance_demand()
		advance_production()
		for id: String in route_ids: arrive(id)
		consume()
		for n in route_ids.size():
			dispatch(route_ids[(n+cycle-1) % route_ids.size()])
		if not failure.is_empty():
			printerr(failure)
			quit(2)
			return
		periods.append(snapshot())
	var output := FileAccess.open(args[1], FileAccess.WRITE)
	if output == null:
		quit(2)
		return
	output.store_string(JSON.stringify({"opening":opening,"periods":periods,"events":events,"final":periods.back(),
		"conventions":conventions()}))
	output.close()
	quit(0)

func conventions() -> Dictionary:
	return {"clock":"demand, production, due arrivals, consumption, rotating dispatch",
		"ownership":"each site owner owns its market and funded inputs; carrier owns cargo until paid delivery",
		"transport":"one occupied slot per route; lanes can share carrier cash; no return legs",
		"flows":"only opening capitalization, finite reserves, native recipe conversions and declared consumption"}

func add_event(kind: String, fields: Dictionary) -> void:
	fields["kind"] = kind
	fields["cycle"] = cycle
	events.append(fields)

func block(id: String, action: String, reason: String, qty: int) -> void:
	add_event("blocked",{"route":id,"action":action,"reason":reason,"qty":qty,"item":cfg.routes[id].item,
		"trip":int(cargo[id].trip) if action=="delivery" else int(cargo[id].trip)+1})

func reserves() -> Dictionary:
	var amounts := {}
	for site: String in cfg.reserves: amounts[site] = int(model.stored[site])
	return amounts

func snapshot() -> Dictionary:
	var stocks := {}
	for site: String in markets:
		var market: StationMarketState = markets[site]
		var goods := {}
		for item in market.entries: goods[item] = market.stock_of(item)
		stocks[site] = goods
	var orders := {}
	for id in active:
		var order: IndustryOrder = active[id]
		var holding := order.stage in [IndustryOrder.Stage.BUILDING,IndustryOrder.Stage.INSPECTION]
		orders[id] = {"stage":["materials","building","inspection","complete"][order.stage],
			"inputs":order.inputs.duplicate() if holding else {},"batches":order.batches}
	var backlog := {}
	for id: String in demand: backlog[id] = int(demand[id])-int(consumed[id])
	return {"cycle":cycle,"stock":stocks,"reserve":reserves(),"orders":orders,"balances":ledger.balances.duplicate(),
		"ledger_sequence":ledger.sequence,"sources":ledger.sources.duplicate(),"external_net":ledger.net,
		"cargo":cargo.duplicate(true),"demand":demand.duplicate(),"consumed":consumed.duplicate(),"backlog":backlog}

func advance_demand() -> void:
	for id: String in cfg.demands:
		var d: Dictionary = cfg.demands[id]
		if (cycle-1) % int(d.every) != 0: continue
		var jitter := int(d.jitter)
		var qty := maxi(0,int(d.qty)+(rng.randi_range(-jitter,jitter) if jitter else 0))
		if qty <= 0: continue
		demand[id] += qty
		add_event("demand",{"demand_id":id,"site":d.site,"item":d.item,"qty":qty})

func room(site: String, item: String) -> int:
	var market: StationMarketState = markets[site]
	return 2*market.target_stock_of(item)-market.stock_of(item)-int(incoming[site].get(item,0))

func advance_production() -> void:
	var old := reserves()
	var source_room := {}
	for site: String in old: source_room[site] = room(site,CivilProvisioningModel.SOURCES[site].item)
	var prior := {}
	for id in active: prior[id] = active[id].stage
	model.step(cycle,markets,source_room)
	for site: String in old:
		var released := int(old[site])-int(model.stored[site])
		if released > 0:
			add_event("source_release",{"site":site,"item":CivilProvisioningModel.SOURCES[site].item,"qty":released})
	for id in active:
		var order: IndustryOrder = active[id]
		if prior[id] == order.stage: continue
		if order.stage == IndustryOrder.Stage.BUILDING:
			add_event("batch_started",{"site":order.station,"recipe":id,"inputs":order.inputs.duplicate()})
		elif order.stage == IndustryOrder.Stage.COMPLETE:
			add_event("batch_completed",{"site":order.station,"recipe":id,"item":order.output,"qty":order.quantity})

func consume() -> void:
	for id: String in cfg.demands:
		var d: Dictionary = cfg.demands[id]
		var m: StationMarketState = markets[d.site]
		var qty := mini(m.stock_of(d.item),int(demand[id])-int(consumed[id]))
		if qty == 0: continue
		consume_lot(id,d,m,qty)

func consume_lot(id: String, d: Dictionary, m: StationMarketState, qty: int) -> void:
	m.entries[d.item].stock -= qty
	consumed[id] += qty
	add_event("consume",{"demand_id":id,"site":d.site,"item":d.item,"qty":qty})

func target(r: Dictionary) -> int:
	var terminal := false
	var need := 0
	for id: String in cfg.demands:
		var d: Dictionary = cfg.demands[id]
		if d.site != r.destination or d.item != r.item: continue
		terminal = true
		need += int(demand[id])-int(consumed[id])
	return mini(need,int(r.stock_goal)) if terminal else int(r.stock_goal)

func journal_legs(payer: String, since: int) -> Array:
	var rows := []
	for entry: Dictionary in ledger.page(payer):
		if int(entry.seq) <= since: break
		rows.append({"seq":entry.seq,"src":entry.src,"dst":entry.dst,"amount":entry.amount,
			"ref":entry.ref,"reason":entry.reason})
	rows.reverse()
	return rows

func purchase(id: String, cost: int, ref: String) -> bool:
	var r: Dictionary = cfg.routes[id]
	return ledger.transfer(r.carrier,cfg.sites[r.origin].owner,cost,"产地购货",ref)

func append_trip_payment(_id: String, _ref: String, _rows: Array, _contexts: Array) -> void:
	pass

func delivery_legs(_id: String, buyer: String, since: int) -> Array:
	return journal_legs(buyer,since)

func dispatch(id: String) -> void:
	var r: Dictionary = cfg.routes[id]
	var c: Dictionary = cargo[id]
	if int(c.qty) > 0: return
	var source: StationMarketState = markets[r.origin]
	var dest: StationMarketState = markets[r.destination]
	var reserved := int(incoming[r.destination].get(r.item,0))
	var need := target(r)-dest.stock_of(r.item)-reserved
	if need <= 0: return
	if int(r.capacity)==0:
		block(id,"dispatch","capacity",need)
		return
	var qty := mini(need,mini(int(r.capacity),source.stock_of(r.item)))
	if qty<=0:
		block(id,"dispatch","source_stock",need)
		return
	qty = mini(qty,room(r.destination,r.item))
	if qty<=0:
		block(id,"dispatch","destination_room",need)
		return
	var cost := int(source.preview_trade(r.item,qty,true).total)
	var trip := int(c.trip)+1
	var ref := "%s/%d/buy" % [id,trip]
	var since := ledger.sequence
	if not purchase(id,cost,ref):
		block(id,"dispatch","carrier_cash",qty)
		return
	if source.execute_buy(r.item,qty)!=cost:
		invalid("origin price changed during a synchronous transfer")
		return
	c.qty = qty
	c.trip = trip
	c.due = cycle+int(r.delay)
	incoming[r.destination][r.item] = reserved+qty
	add_event("dispatch",{"route":id,"origin":r.origin,"dest":r.destination,"item":r.item,"qty":qty,
		"cost":cost,"ref":ref,"due":c.due,"trip":trip,"legs":journal_legs(r.carrier,since)})

func arrive(id: String) -> void:
	var r: Dictionary = cfg.routes[id]
	var c: Dictionary = cargo[id]
	var qty := int(c.qty)
	if qty==0 or cycle<int(c.due): return
	var dest: StationMarketState = markets[r.destination]
	if room(r.destination,r.item)<0:
		invalid("reserved destination room lost")
		return
	var gross := int(dest.preview_trade(r.item,qty,false).total)
	var q := CivilSaleSettlement.quote_sale(r.destination,gross,true,regions[r.destination])
	if not q.ok:
		invalid("invalid settlement quote")
		return
	var buyer: String = cfg.sites[r.destination].owner
	var ref := "%s/%d/sale" % [id,int(c.trip)]
	var rows := []
	var contexts := []
	CivilSaleSettlement.append_payment(rows,q,r.destination,r.carrier,ref,"到港成交",{},{},contexts,buyer)
	append_trip_payment(id,ref,rows,contexts)
	var since := ledger.sequence
	if not ledger.batch(rows,"",contexts):
		block(id,"delivery","buyer_cash",qty)
		return
	if dest.execute_sell(r.item,qty)!=gross:
		invalid("destination price changed during a synchronous settlement")
		return
	add_event("delivery",{"route":id,"origin":r.origin,"dest":r.destination,"item":r.item,"qty":qty,
		"gross":q.gross,"net":q.net,"tax":q.tax,"ref":ref,"trip":c.trip,"legs":delivery_legs(id,buyer,since)})
	incoming[r.destination][r.item] -= qty
	c.qty = 0
	c.due = 0
