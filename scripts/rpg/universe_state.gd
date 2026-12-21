class_name UniverseState
extends RefCounted

## 单一权威 RPG 运行时状态根对象：跨重力井、2D 空间站与 UI 保持持久化。

const INITIAL_CREDITS: int = 1200

var current_well_id: StringName = &"qiming_hub"
## 空字符串表示当前位于重力井太空中；非空表示正停靠在对应空间站。
var docked_station_id: StringName = &"qiming_station"
## 进井出生方式：&"undock"（空间站外）或 &"jump_gate"（跃迁门旁）。
var last_well_entry_mode: StringName = &"undock"

var ledger := AccountLedger.new()
var people := {}
var enterprise := EnterpriseService.new()
var corporate_governance := CorporateGovernanceService.new()
var governance := GovernanceService.new()
var disputes := JurisdictionDisputes.new()
var peer_claims := GovernmentPeerService.new()
var reputation := CivicReputation.new()
var civil_ops := CivilianOperations.new()
var facilities := FacilityRegistry.new()
var military := {
	&"qiming_guard": MilitaryOrganization.new(&"qiming_guard", "启明星域卫队", &"qiming_civil", "卫队总长"),
	&"shield_escort": MilitaryOrganization.new(&"shield_escort", "盾卫护航队", &"qiming_shield", "护航队长"),
	&"iron_guard": MilitaryOrganization.new(&"iron_guard", "赤铁防卫军", &"iron_civil", "总司令"),
	&"freeport_guard": MilitaryOrganization.new(&"freeport_guard", "自由港警备队", &"shattered_freeport", "警备队长"),
	&"independent_wing": MilitaryOrganization.new(&"independent_wing", "远航独立舰团", &"", "舰团长"),
}
var pins: Array[StringName] = [&"starmap", &"contacts", &"profile"]
var credits: int:
	get:
		return ledger.cash("player")
	set(value):
		if value >= 0:
			ledger.external("player", value - credits, "调试调整")

func _init() -> void:
	ledger.open("player")
	ledger.external("player", INITIAL_CREDITS, "新局初始资金")
	bind_clock()

## 磁盘还原会重建时钟数据对象；新对象仍需安装本会话的正式周期入口。
func bind_clock() -> void:
	if not clock.second_elapsed.is_connected(_on_clock_second_elapsed):
		clock.second_elapsed.connect(_on_clock_second_elapsed)
	if not clock.cycle_ending.is_connected(_on_clock_cycle_ending):
		clock.cycle_ending.connect(_on_clock_cycle_ending)
	if not clock.cycle_started.is_connected(_on_clock_cycle_started):
		clock.cycle_started.connect(_on_clock_cycle_started)

## commodity_id -> int
var cargo: Dictionary = {}
## 仓库/机库中未安装的备选武器（WeaponLoadout）。
var owned_weapons: Array[WeaponLoadout] = []
## ship_id -> ShipLoadout 可写副本
var owned_ships: Dictionary = {}
## 只缓存停放舰。当前舰仍由 active_ship_hp 和 active_ship_weapon_ammo 持有权威状态。
var _parked_ship_state: Dictionary = {}
var active_ship_id: StringName = &"starter_fighter"
var active_ship_hp: int = 800
## RPG 探索模式下默认关闭武器保险，进入高危空域或按快捷键再展开；跨重力井持久化。
var weapons_armed: bool = false
## 四槽武器剩余弹药缓存（-1 表示满弹），用于跃迁/停靠时保持真实弹药状态。
var active_ship_weapon_ammo: Array[int] = [-1, -1, -1, -1]
## 平板上次打开的应用 ID。
var tablet := TabletSessionState.new()
var last_tablet_app: StringName = &"home"

## 已招募的跟随僚机 ID 列表。
var recruited_wingmates: Array[StringName] = []

## 静态与动态世界数据。
var commodities: Dictionary = {}
var wells: Dictionary = {}
var _retired_station_ids := {}
var _station_serial := 0
var _knowledge: KnowledgeService
signal knowledge_changed

func knowledge() -> KnowledgeService:
	if not _knowledge:
		_knowledge = KnowledgeService.new(self)
	return _knowledge

## 资金流水中的决策人快照：职务取交易当时状态，之后调岗不会改写旧记录。
func actor_context(actor: String, decision: String, title_override: String = "") -> Dictionary:
	var key := str(actor)
	if key.is_empty():
		return {
			"actor": "",
			"actor_name": "系统",
			"actor_title": "系统" if title_override.is_empty() else title_override,
			"decision": decision if not decision.is_empty() else "系统自动结算",
		}
	var person: PersonState = people.get(key)
	var name_text := person.title if person != null else equity.title(StringName(key))
	var title := title_override
	if title.is_empty():
		if person != null:
			title = person.job if not person.job.is_empty() else "待聘"
		else:
			title = "相关人员"
	return {
		"actor": key,
		"actor_name": name_text,
		"actor_title": title,
		"decision": decision if not decision.is_empty() else "个人决定",
	}

func allocate_station_id() -> StringName:
	var candidate: StringName
	while true:
		_station_serial += 1
		candidate = StringName("dynamic_%d" % _station_serial)
		if not _stations.has(candidate) and not _retired_station_ids.has(candidate):
			break
	return candidate

signal well_changed(well_id: StringName, flags: int)
signal topology_changed
enum Change { INFO = 1, ICON = 2, PREVIEW = 4, OBJECTS = 8 }
var universe_key := "voyager/formal/1"
## 仅在磁盘载入后的首次进井应用；离井导航不会回到旧坐标。
var saved_flight: Dictionary = {}
var last_station_id: StringName
var factions: Dictionary = {}
var _stations: Dictionary = {}
var _station_wells: Dictionary = {}
var _control_overrides: Dictionary = {}
var _danger_overrides: Dictionary = {}
var markets: Dictionary = {}
var ship_catalog: Dictionary = {}
var weapon_shop: Array[Dictionary] = []
var wingmate_catalog: Dictionary = {}
var quests: Dictionary = {}
var story_flags: Dictionary = {}
var news_feed: Array[Dictionary] = []


signal market_changed
signal news_changed

var clock := GameClock.new()
var economy := EconomySimulation.new()
var supply := CivilianSupply.new()
var forge_commerce := ForgeCommerce.new()
var forge_refit := PublicForgeRefit.new()
var refinery := CivilianRefinery.new()
var fabrication := CivilianFabrication.new()
var provisioning := CivilianProvisioning.new()
var civic_affairs := CivicAffairs.new()
var public_security := PublicSecurityOrder.new()
var enclave_watch := EnclaveWatch.new()
var facility_relief := FacilityRelief.new()
var equity := EquityGraph.new()
var exchange := StockExchange.new()
var venture := VentureSimulation.new()
var feed := SpaceNetFeed.new()
var net_tab := 0

func advance_time(delta: float) -> void:
	clock.advance(delta)


func _on_clock_second_elapsed() -> void:
	economy.step_second(self)


func _on_clock_cycle_ending() -> void:
	economy.finish_cycle(self)


func _on_clock_cycle_started(now_cycle: int) -> void:
	economy.begin_cycle(self, now_cycle)
	# 每个周期都要记录结算后的待办；一次大步不能只看最后一个周期。
	# 不按帧或秒额外扫描；浮层折叠与队列容量仍由通知界面负责。
	tablet.messages.sync(self)


func record_event(event: EconomyEvent) -> void:
	var affected := equity.settle(event.company, event.amount)
	exchange.impact(self, event, affected)
	if event.company == &"startup" and event.kind in [&"delivery", &"loss"]:
		var trial: ConvoyState = economy.fleet.ships.get(event.asset)
		if trial == null or trial.history.is_empty() or trial.history[0].qty > 0:
			venture.settle(self, event.amount)
	if event.kind == &"delivery" and event.asset != &"trial":
		var vessel: ConvoyState = economy.fleet.ships.get(event.asset)
		if vessel != null and not vessel.history.is_empty():
			feed.record_delivery(event, vessel.history.front())
		else:
			feed.post(self, event)
	else:
		feed.post(self, event)
	market_changed.emit()

func salvage(cid: StringName, qty: int) -> void:
	if qty > 0:
		cargo[cid] = cargo_qty(cid) + qty
		_sync_cargo_quests()

func reveal_intel(price: int) -> String:
	if equity.revealed:
		return "该档案已经解密"
	if price < 0 or credits < price:
		return "信用点不足"
	ledger.external("player", -price, "情报", "", actor_context("player", "个人决定"))
	equity.revealed = true
	knowledge_changed.emit()
	feed.post(self, EconomyEvent.new(&"intel", &"shattered_freeport", 0, "黑匣子揭露碎星离岸 SPV 的代持关系"))
	var text := "星查查已解锁碎星离岸 SPV"
	tablet.messages.intel_unlocked(clock.cycle, text)
	return text

static func create_new(seed_value: int = 47, tax_enabled: bool = true) -> UniverseState:
	var state := UniverseState.new()
	state.commodities = RpgCatalog.build_commodities()
	state.wells = RpgCatalog.build_gravity_wells()
	state.reindex_world()
	state.markets = RpgCatalog.build_markets(state.commodities, state.wells)
	state.ship_catalog = RpgCatalog.build_ship_catalog()
	state.weapon_shop = RpgCatalog.build_weapon_shop()
	for row: Dictionary in state.weapon_shop:
		(row.loadout as WeaponLoadout).catalog_id = row.id
	state.wingmate_catalog = RpgCatalog.build_wingmate_catalog()
	state.quests = RpgCatalog.build_quests()

	var starter := RpgCatalog.make_initial_loadout(&"starter_fighter")
	state.owned_ships[&"starter_fighter"] = starter
	state.active_ship_id = &"starter_fighter"
	state.active_ship_hp = starter.hp_max

	state.news_feed = [
		{
			"tag": "星网快讯",
			"title": "启明港咖啡孵化器单日诞生 14 份“去中心化跃迁协议”BP",
			"detail": "业内人士点评：PPT 帧率比原型舰推进速度还高。",
		},
		{
			"tag": "大宗行情",
			"title": "赤铁矿带聚变电池清仓甩卖，启明港装卸区报价持续走高",
			"detail": "跑商提示：低买高卖是脱离社畜命运的第一桶金。",
		},
		{
			"tag": "空域警告",
			"title": "碎星边缘近期海盗活跃，酒馆悬赏池已上调赏金",
			"detail": "建议在启明港酒馆拉一位靠谱僚机再去碰瓷。",
		},
	]
	PersonDirectory.setup(state)
	state.economy.setup(state, seed_value)
	state.enterprise.setup(state)
	state.governance.tax_enabled = tax_enabled
	state.governance.setup(state)
	state.supply.configure(state)
	state.refinery.configure(state)
	state.fabrication.configure(state)
	state.provisioning.configure(state)
	state.civic_affairs.setup(state)
	state.facilities.setup(state)
	state.forge_commerce.setup(state)
	state.forge_refit.setup(state)
	state.disputes.setup(state)
	for issue in PersonDirectory.validate(state):
		push_error("具名人物引用无效：" + issue)
	return state


func current_well() -> GravityWellDef:
	return wells.get(current_well_id) as GravityWellDef


func get_well(id: StringName) -> GravityWellDef:
	return wells.get(id) as GravityWellDef


func get_station(id: StringName) -> WellStationDef:
	return _stations.get(id) as WellStationDef


func station_in(well_id: StringName, id: StringName) -> WellStationDef:
	return get_station(id) if _station_wells.get(id) == well_id else null


func station_well(id: StringName) -> StringName:
	return _station_wells.get(id, &"")


func get_controlling_faction(id: StringName) -> WellFactionDef:
	var holder := governance.profile(self,id)
	if holder:
		return holder
	var well := get_well(id)
	return factions.get(_control_overrides.get(id, well.controlling_faction_id)) if well else null


func set_control(id: StringName, faction: StringName) -> bool:
	if governance.region(id):
		return governance.force_transfer(self,id,faction)
	if not wells.has(id) or (faction != &"" and not factions.has(faction)):
		return false
	_control_overrides[id] = faction
	well_changed.emit(id, Change.INFO)
	return true


func get_well_danger(id: StringName) -> int:
	var well := get_well(id)
	if not well:
		return -1
	var district := governance.region(id)
	return maxi(0, int(_danger_overrides.get(id, well.danger_level)) - (district.improvement if district else 0))


func get_well_pirate_count(id: StringName) -> int:
	var well := get_well(id)
	if not well:
		return 0
	var base := int(_danger_overrides.get(id, well.danger_level))
	return maxi(0, well.pirate_count - (base - get_well_danger(id)))


func set_danger(id: StringName, danger: int) -> bool:
	if not wells.has(id) or danger < 0 or danger > 2:
		return false
	_danger_overrides[id] = danger
	well_changed.emit(id, Change.INFO)
	return true


func get_station_operator(id: StringName) -> StringName:
	var station := get_station(id)
	var market := market_for(id)
	return market.company_id if market else (station.company_id if station else &"")


func set_operator(id: StringName, company: StringName) -> bool:
	var station := get_station(id)
	if not station:
		return false
	var market := market_for(id)
	if market:
		market.company_id = company
	else:
		station.company_id = company
	well_changed.emit(_station_wells[id], Change.INFO)
	return true


func touch_appearance(wid: StringName, flags := Change.ICON | Change.PREVIEW) -> void:
	if wells.has(wid): well_changed.emit(wid, flags)


func add_station(wid: StringName, station: WellStationDef) -> bool:
	if wid in [CivilianOperations.FIELD,PublicSecurityOrder.ENCLAVE]: return false
	var well := get_well(wid)
	if not well or not station or _retired_station_ids.has(station.station_id): return false
	well.stations.append(station)
	var errors := reindex_world()
	if not errors.is_empty():
		well.stations.pop_back()
		return false
	well_changed.emit(wid, Change.OBJECTS | Change.INFO | Change.ICON | Change.PREVIEW)
	return true


func remove_station(id: StringName) -> bool:
	var station := get_station(id)
	if not station:
		return false
	var wid: StringName = _station_wells[id]
	var well := get_well(wid)
	well.stations.erase(station)
	if well.primary_station_id == id:
		well.primary_station_id = &""
	_retired_station_ids[id] = true
	markets.erase(id)
	_stations.erase(id)
	_station_wells.erase(id)
	if well.visual.icon_target_id == id:
		well.visual.icon_target_id = &""
	if well.visual.preview_focus_id == id:
		well.visual.preview_focus_id = &""
	if docked_station_id == id:
		docked_station_id = &""
	well_changed.emit(wid, Change.OBJECTS | Change.INFO | Change.ICON | Change.PREVIEW)
	return true


## 先在临时索引验证所有引用，全部有效才发布；失败返回带字段路径的诊断。
func reindex_world() -> PackedStringArray:
	var errors := PackedStringArray()
	for fid in factions:
		var faction := factions[fid] as WellFactionDef
		if not faction or faction.id != fid or String(fid).is_empty(): errors.append("factions[%s].id" % fid)
	var owners := {}
	var stations_by_id := {}
	for key in wells:
		var w := get_well(key)
		if not w or w.well_id != key or String(key).is_empty():
			errors.append("%s.well_id" % key)
			continue
		if not w.map_position.is_finite():
			errors.append("%s.position" % key)
		# Formal sources must supply exactly one gate. Pure data fixtures
		# can opt into their own explicitly initialized gate.
		var gate := w.main_gate()
		if w.gates.size() > 1 or (gate and (gate.id.is_empty() or not gate.position.is_finite())):
			errors.append("%s.gates" % key)
		if w.danger_level < 0 or w.danger_level > 2:
			errors.append("%s.danger_level" % key)
		if w.controlling_faction_id != &"" and not factions.has(w.controlling_faction_id):
			errors.append("%s.controlling_faction_id" % key)
		var targets := {}
		var bodies: Array = []
		bodies.append_array(w.stars)
		bodies.append_array(w.planets)
		for body in bodies:
			if not body or body.id == &"" or targets.has(body.id) or not is_finite(body.diameter) or body.diameter <= 0.0 or not body.position.is_finite() or not body.offset.is_finite() or (body is WellPlanetDef and body.appearance == null):
				errors.append("%s.bodies" % key)
				continue
			targets[body.id] = true
		for station in w.stations:
			if not station or station.station_id == &"" or not station.position.is_finite() or targets.has(station.station_id) or owners.has(station.station_id) or _retired_station_ids.has(station.station_id):
				errors.append("%s.stations" % key)
				continue
			targets[station.station_id] = true
			owners[station.station_id] = key
			stations_by_id[station.station_id] = station
		if w.primary_station_id != &"" and not w.primary():
			errors.append("%s.primary_station_id" % key)
		if not w.visual or (w.visual.icon_target_id != &"" and not targets.has(w.visual.icon_target_id)) or (w.visual.preview_focus_id != &"" and not targets.has(w.visual.preview_focus_id)):
			errors.append("%s.visual" % key)
		var seen := {}
		for edge in w.connected_wells:
			if not wells.has(edge) or seen.has(edge) or edge == key:
				errors.append("%s.connected_wells[%s]" % [key, edge])
			seen[edge] = true
	if errors.is_empty():
		_stations = stations_by_id
		_station_wells = owners
		topology_changed.emit()
	return errors


func market_for(station_id: StringName) -> StationMarketState:
	return markets.get(station_id) as StationMarketState if _stations.has(station_id) else null


func active_ship_info() -> Dictionary:
	return ship_catalog.get(active_ship_id, {})


func active_loadout() -> ShipLoadout:
	return owned_ships.get(active_ship_id) as ShipLoadout


func active_jump_range() -> int:
	var loadout := active_loadout()
	if loadout != null and StarmapReach.is_valid_range(loadout.jump_range_hops):
		return loadout.jump_range_hops
	push_warning("当前舰 %s 的跃迁航程无效，按 1 跳处理" % active_ship_id)
	return 1


func cargo_capacity() -> int:
	var info := active_ship_info()
	return int(info.get("cargo_capacity", 20))


func used_cargo() -> int:
	var total := 0
	for cid in cargo:
		var qty := int(cargo[cid])
		if qty <= 0:
			continue
		var def := commodities.get(cid) as CommodityDef
		var vol := def.cargo_volume if def != null else 1
		total += qty * vol
	return total


func free_cargo() -> int:
	return maxi(0, cargo_capacity() - used_cargo())


func cargo_qty(commodity_id: StringName) -> int:
	return int(cargo.get(commodity_id, 0))


## 计算某商品的买入上限：库存、货舱空间与逐件累计后的余额三者取最小。
## 返回各限制的件数与最终 max，供交易单说明“为什么最多只能买这么多”。
func buy_limits(station_id: StringName, commodity_id: StringName) -> Dictionary:
	var market := market_for(station_id)
	var def := commodities.get(commodity_id) as CommodityDef
	if market == null or def == null or not market.has_commodity(commodity_id):
		return {"stock": 0, "space": 0, "credit": 0, "max": 0}
	var stock := market.stock_of(commodity_id)
	var space := int(free_cargo() / maxi(1, def.cargo_volume))
	var credit := 0
	var pending_stock := stock
	var spent := 0
	for _i in stock:
		var price := market.buy_price_at_stock(commodity_id, pending_stock)
		if spent + price > credits:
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


func buy_commodity(station_id: StringName, commodity_id: StringName, quantity: int) -> Dictionary:
	if quantity <= 0:
		return {"ok": false, "reason": "购买数量必须大于 0"}
	var market := market_for(station_id)
	var def := commodities.get(commodity_id) as CommodityDef
	if market == null or def == null or not market.has_commodity(commodity_id):
		return {"ok": false, "reason": "该站点未挂牌此商品"}
	var stock := market.stock_of(commodity_id)
	if stock < quantity:
		return {"ok": false, "reason": "站点库存不足"}
	var need_vol := quantity * def.cargo_volume
	if need_vol > free_cargo():
		return {"ok": false, "reason": "货舱剩余空间不足"}
	# 先按当前价格试算总价，防止余额不足扣一半。
	var preview_cost := _preview_buy_cost(market, commodity_id, quantity)
	if preview_cost > credits:
		return {"ok": false, "reason": "信用点不足（需要 %d）" % preview_cost}
	var ref := "buy/%s/%d" % [station_id,ledger.sequence+1]
	if not ledger.external("player",-preview_cost,"商品采购",ref,actor_context("player","个人决定")):
		return {"ok":false,"reason":"采购款未结算，货物没有变更"}
	var spent := market.execute_buy(commodity_id, quantity)
	cargo[commodity_id] = cargo_qty(commodity_id) + quantity
	if docked_station_id==station_id and current_well_id==station_well(station_id):
		supply.note_trade(self,&"buy",station_id,commodity_id,quantity,ref,&"player",spent,0,spent)
	_sync_cargo_quests()
	market_changed.emit()
	return {"ok": true, "spent": spent, "quantity": quantity, "ref":ref}


func sell_limit(station_id: StringName, commodity_id: StringName) -> int:
	var owned := cargo_qty(commodity_id)
	var market := market_for(station_id)
	return mini(owned,FreightRoutes.material_room(self,market,commodity_id)) if FreightRoutes.bounded_material(commodity_id) and market else owned


## Legacy script callers keep auto-matching. The trade UI picks market or an explicit tender.
enum SaleIntent { AUTO, MARKET, TENDER }

func _player_tender(station_id: StringName, commodity_id: StringName, quantity: int, intent: SaleIntent) -> RegionalSaleQuote:
	if intent == SaleIntent.MARKET or docked_station_id != station_id or current_well_id != station_well(station_id):
		return null
	return supply.contract_quote(self,station_id,commodity_id,quantity,"",&"player")

func _tender_refusal(station_id: StringName, commodity_id: StringName, quantity: int) -> Dictionary:
	var reason := "须在双潮转运站实际停靠，并整批交付 %d 组民用船舶零件。" % CivilianSupply.CONTRACT_QTY
	if station_id==CivilianSupply.YARD and commodity_id==CivilianSupply.COMPONENT and quantity==CivilianSupply.CONTRACT_QTY \
		and docked_station_id==station_id and current_well_id==CivilianSupply.YARD_WELL:
		reason = "公共采购不可交付："+CivilianSupply.TENDER_TEXT[supply.tender_state(self,&"player")]+"。"
	return {"ok":false,"reason":reason,"stale":true}


func sell_commodity(station_id: StringName, commodity_id: StringName, quantity: int, expected: Array = [],
		intent: SaleIntent = SaleIntent.AUTO) -> Dictionary:
	if quantity <= 0:
		return {"ok": false, "reason": "卖出数量必须大于 0"}
	var market := market_for(station_id)
	if market == null or not market.has_commodity(commodity_id):
		return {"ok": false, "reason": "该站点不收购此商品"}
	var owned := cargo_qty(commodity_id)
	if owned < quantity:
		return {"ok": false, "reason": "货舱内数量不足"}
	if quantity>sell_limit(station_id,commodity_id):
		return {"ok":false,"reason":"燃料原料仓位不足（已预留在途货物）"}
	var market_quote := market.preview_trade(commodity_id,quantity,false)
	var contract := _player_tender(station_id,commodity_id,quantity,intent)
	if intent == SaleIntent.TENDER and not contract:
		return _tender_refusal(station_id,commodity_id,quantity)
	var receipt := contract if contract else governance.quote_sale(self,station_well(station_id),market_quote.total)
	var contract_id := CivilianSupply.CONTRACT_ID if contract else ""
	if not receipt.ok:
		return {"ok":false, "reason":"地区或成交金额无效"}
	var signature := _sale_signature(station_id,commodity_id,quantity,owned,market_quote.stock_before,receipt) + [contract_id]
	if not expected.is_empty() and signature != expected:
		return {"ok":false,"reason":"价格、库存或政策已改变，请重新确认","stale":true}
	var rows: Array = []
	var contexts: Array = []
	var ref := contract_id if contract else "sale/%s/%d" % [station_id,ledger.sequence+1]
	governance.append_payment(rows,receipt,station_id,&"player",ref,"公共采购 · 履约" if contract else "商品出售",
		self,actor_context("player","个人决定"),contexts,CivilianSupply.CONTRACT_ACCOUNT if contract else "")
	if not ledger.batch(rows, "", contexts):
		return {"ok":false,"reason":"结算失败，货物和库存未变更"}
	if not contract:
		market.execute_sell(commodity_id, quantity)
	var left := owned - quantity
	if left <= 0:
		cargo.erase(commodity_id)
	else:
		cargo[commodity_id] = left
	governance.record_sale(self,receipt,quantity,false)
	if contract:
		supply.accept_delivery(self,&"player",receipt)
	if docked_station_id==station_id and current_well_id==station_well(station_id):
		supply.note_trade(self,&"sell",station_id,commodity_id,quantity,ref,&"player",receipt.gross,receipt.tax,receipt.net)
	_sync_cargo_quests()
	market_changed.emit()
	return {"ok":true,"gain":receipt.net,"quantity":quantity,"receipt":receipt.snapshot(),
		"gross":receipt.gross,"tax":receipt.tax,"ref":ref,"contract":contract_id}


func _sale_signature(station: StringName,item: StringName,quantity: int,owned: int,stock: int, receipt: RegionalSaleQuote) -> Array:
	return [station,item,quantity,owned,stock] + receipt.signature()


## 买入预览（只读）：数量按可买上限夹紧，返回逐件明细与玩家侧变化。
func preview_buy(station_id: StringName, commodity_id: StringName, quantity: int) -> Dictionary:
	var market := market_for(station_id)
	var def := commodities.get(commodity_id) as CommodityDef
	if market == null or def == null or not market.has_commodity(commodity_id):
		return {"ok": false, "reason": "该站点未挂牌此商品"}
	var limits := buy_limits(station_id, commodity_id)
	var max_qty := int(limits["max"])
	var qty := clampi(quantity, 0, max_qty)
	var quote := market.preview_trade(commodity_id, qty, true)
	var volume := maxi(1, def.cargo_volume)
	quote["ok"] = true
	quote["requested"] = quantity
	quote["quantity"] = qty
	quote["max"] = max_qty
	quote["limits"] = limits
	quote["cargo_volume"] = volume
	quote["credits_after"] = credits - int(quote["total"])
	quote["used_cargo_after"] = used_cargo() + qty * volume
	quote["held_after"] = cargo_qty(commodity_id) + qty
	return quote


## 卖出预览（只读）：数量按持有量夹紧，返回逐件明细与玩家侧变化。
func preview_sell(station_id: StringName, commodity_id: StringName, quantity: int,
		intent: SaleIntent = SaleIntent.AUTO) -> Dictionary:
	var market := market_for(station_id)
	var def := commodities.get(commodity_id) as CommodityDef
	if market == null or def == null or not market.has_commodity(commodity_id):
		return {"ok": false, "reason": "该站点不收购此商品"}
	var owned := cargo_qty(commodity_id)
	var allowed := sell_limit(station_id,commodity_id)
	var qty := clampi(quantity,0,allowed)
	var quote := market.preview_trade(commodity_id, qty, false)
	var volume := maxi(1, def.cargo_volume)
	quote["ok"] = true
	quote["requested"] = quantity
	quote["quantity"] = qty
	quote["max"] = allowed
	quote["limits"] = {"owned":owned}
	quote["cargo_volume"] = volume
	var contract := _player_tender(station_id,commodity_id,qty,intent)
	if intent == SaleIntent.TENDER and (not contract or quantity != qty):
		if owned < CivilianSupply.CONTRACT_QTY and station_id == CivilianSupply.YARD and commodity_id == CivilianSupply.COMPONENT \
			and docked_station_id == station_id and current_well_id == CivilianSupply.YARD_WELL \
			and supply.tender_state(self,&"player") == CivilianSupply.TenderState.READY:
			return {"ok":false,"reason":"货舱不足 %d 组，不能拆分履约。" % CivilianSupply.CONTRACT_QTY}
		return _tender_refusal(station_id,commodity_id,quantity)
	var receipt := contract if contract else governance.quote_sale(self,station_well(station_id),quote.total)
	var contract_id := CivilianSupply.CONTRACT_ID if contract else ""
	if contract:
		quote["rows"] = [{"quantity":qty,"unit_price":CivilianSupply.CONTRACT_UNIT,"subtotal":receipt.gross}]
		quote["total"] = receipt.gross
		quote["average"] = float(CivilianSupply.CONTRACT_UNIT)
		quote["stock_after"] = quote.stock_before
	quote["contract"] = contract_id
	if not receipt.ok:
		return {"ok":false,"reason":"地区或成交金额无效"}
	quote["credits_after"] = credits + receipt.net
	quote["receipt"] = receipt.snapshot()
	quote["signature"] = _sale_signature(station_id,commodity_id,qty,owned,quote.stock_before,receipt) + [contract_id]
	quote["used_cargo_after"] = used_cargo() - qty * volume
	quote["held_after"] = owned - qty
	return quote


func _preview_buy_cost(market: StationMarketState, commodity_id: StringName, quantity: int) -> int:
	# 与成交共用逐件定价，避免界面预览和真实扣款出现算法差异。
	return int(market.preview_trade(commodity_id, quantity, true)["total"])


func active_accepted_sizes() -> Array:
	return active_ship_info().get("accepted_sizes", [WeaponLoadout.Size.LIGHT, WeaponLoadout.Size.MEDIUM])


func can_equip_size_on_active_ship(size: WeaponLoadout.Size) -> bool:
	return active_accepted_sizes().has(size)


func buy_and_equip_weapon(shop_weapon_id: StringName, slot_index: int) -> Dictionary:
	if slot_index < 0 or slot_index >= 4:
		return {"ok": false, "reason": "无效武器槽位"}
	var entry := _find_weapon_shop_entry(shop_weapon_id)
	if entry.is_empty():
		return {"ok": false, "reason": "商店无此武器"}
	var template := entry["loadout"] as WeaponLoadout
	if template == null:
		return {"ok": false, "reason": "武器配置无效"}
	if not can_equip_size_on_active_ship(template.size):
		return {
			"ok": false,
			"reason": "当前舰船硬点拒绝 %s 规格（需先换装巡洋舰）" % RpgCatalog.size_label(template.size),
		}
	var price := int(entry["price"])
	if credits < price:
		return {"ok": false, "reason": "信用点不足（需要 %d）" % price}
	ledger.external("player", -price, "换装", "", actor_context("player", "个人决定"))
	var loadout := active_loadout()
	while loadout.weapons.size() < 4:
		loadout.weapons.append(null)
	var previous := loadout.weapons[slot_index]
	if previous != null:
		owned_weapons.append(previous)
	loadout.weapons[slot_index] = template.duplicate(true) as WeaponLoadout
	if slot_index < active_ship_weapon_ammo.size():
		active_ship_weapon_ammo[slot_index] = -1
	push_news("机库改装", "自由舰长在启明港完成 %s 换装" % template.display_name, "小红点评：至少这次没用胶带绑炮管。")
	return {"ok": true, "spent": price, "weapon_name": template.display_name}


func equip_owned_weapon(owned_index: int, slot_index: int) -> Dictionary:
	if slot_index < 0 or slot_index >= 4:
		return {"ok": false, "reason": "无效武器槽位"}
	if owned_index < 0 or owned_index >= owned_weapons.size():
		return {"ok": false, "reason": "仓库中无此备件"}
	var candidate := owned_weapons[owned_index]
	if candidate == null or not can_equip_size_on_active_ship(candidate.size):
		return {
			"ok": false,
			"reason": "当前舰船硬点拒绝 %s 规格" % RpgCatalog.size_label(candidate.size if candidate else WeaponLoadout.Size.HEAVY),
		}
	var loadout := active_loadout()
	while loadout.weapons.size() < 4:
		loadout.weapons.append(null)
	var previous := loadout.weapons[slot_index]
	loadout.weapons[slot_index] = candidate
	owned_weapons.remove_at(owned_index)
	if previous != null:
		owned_weapons.append(previous)
	if slot_index < active_ship_weapon_ammo.size():
		active_ship_weapon_ammo[slot_index] = -1
	return {"ok": true, "weapon_name": candidate.display_name}


func buy_or_switch_ship(ship_id: StringName) -> Dictionary:
	if not ship_catalog.has(ship_id):
		return {"ok": false, "reason": "未知舰船型号"}
	var info: Dictionary = ship_catalog[ship_id]
	var next_capacity := int(info["cargo_capacity"])
	if used_cargo() > next_capacity:
		return {"ok": false, "reason": "当前货舱货物（%d）超过目标舰容量（%d），请先卸货" % [used_cargo(), next_capacity]}
	if not owned_ships.has(ship_id):
		var price := int(info["price"])
		if credits < price:
			return {"ok": false, "reason": "信用点不足（需要 %d）" % price}
		ledger.external("player", -price, "个人购舰", "", actor_context("player", "个人决定"))
		owned_ships[ship_id] = RpgCatalog.make_initial_loadout(ship_id)
		push_news("星舰消费", "启明港机库成交一艘全新 %s" % String(info["name"]), "星网热评：全款提舰？这年头不按揭的都是狠人。")
	if ship_id != active_ship_id:
		_parked_ship_state[active_ship_id] = {
			"hp": active_ship_hp,
			"ammo": active_ship_weapon_ammo.duplicate(),
		}
		active_ship_id = ship_id
		if _parked_ship_state.has(ship_id):
			var parked: Dictionary = _parked_ship_state[ship_id]
			active_ship_hp = parked.hp
			active_ship_weapon_ammo = parked.ammo
			_parked_ship_state.erase(ship_id)
		else:
			active_ship_hp = active_loadout().hp_max
			active_ship_weapon_ammo = [-1, -1, -1, -1]
	knowledge_changed.emit()
	return {"ok": true, "ship_name": String(info["name"])}


func repair_cost() -> int:
	var loadout := active_loadout()
	if loadout == null:
		return 0
	var missing := maxi(0, loadout.hp_max - active_ship_hp)
	if missing <= 0:
		return 0
	return maxi(10, int(ceil(float(missing) * 0.25)))


func repair_active_ship() -> Dictionary:
	var loadout := active_loadout()
	if loadout == null:
		return {"ok": false, "reason": "无活动舰船"}
	var cost := repair_cost()
	if cost <= 0:
		return {"ok": false, "reason": "舰体状态完好，无需维修"}
	if credits < cost:
		return {"ok": false, "reason": "信用点不足（需要 %d）" % cost}
	ledger.external("player", -cost, "维修", "", actor_context("player", "个人决定"))
	active_ship_hp = loadout.hp_max
	active_ship_weapon_ammo = [-1, -1, -1, -1]
	return {"ok": true, "spent": cost}


func is_wingmate_recruited(wingmate_id: StringName) -> bool:
	return recruited_wingmates.has(wingmate_id)


func recruit_wingmate(wingmate_id: StringName) -> Dictionary:
	if governance.has_assignment(wingmate_id):
		return {"ok":false,"reason":"该人员担任区域负责人，须先撤任"}
	if wingmate_id == &"bailu" and not people.bailu.employer.is_empty():
		return {"ok":false, "reason":"小蓝已受聘为经理"}
	if is_wingmate_recruited(wingmate_id):
		return {"ok": false, "reason": "该僚机已在编队中"}
	if not wingmate_catalog.has(wingmate_id):
		return {"ok": false, "reason": "未知僚机"}
	var info: Dictionary = wingmate_catalog[wingmate_id]
	var cost := int(info.get("hire_cost", 0))
	if credits < cost:
		return {"ok": false, "reason": "签约金不足（需要 %d 信用点）" % cost}
	ledger.external("player", -cost, "招募", "", actor_context("player", "个人决定"))
	recruited_wingmates.append(wingmate_id)
	if people.has(wingmate_id):
		people[wingmate_id].known = true
		knowledge_changed.emit()
		people[wingmate_id].job = "随队"
	push_news("佣兵动态", "前大厂机师 %s 正式签约加入自由编队" % String(info["name"]), "小蓝表示：只要按时打款，护航绝不摸鱼。")
	return {"ok": true, "spent": cost, "name": String(info["name"])}


func quest_for(quest_id: StringName) -> RpgQuestState:
	return quests.get(quest_id) as RpgQuestState


func accept_quest(quest_id: StringName) -> bool:
	var q := quest_for(quest_id)
	if q == null or q.status != RpgQuestState.Status.AVAILABLE:
		return false
	q.status = RpgQuestState.Status.ACTIVE
	_sync_cargo_quests(false)
	tablet.messages.quest_update(clock.cycle, q, "已接取")
	return true


func record_pirate_kill(well_id: StringName) -> void:
	if well_id != &"shattered_rim":
		return
	var q := quest_for(&"quest_rim_pirates")
	if q == null:
		return
	if q.status != RpgQuestState.Status.ACTIVE:
		return
	q.progress = mini(q.target, q.progress + 1)
	if q.progress >= q.target:
		q.status = RpgQuestState.Status.READY_TO_TURN_IN
		push_news("空域战报", "碎星边缘海盗小队遭自由编队重创", "酒馆赏金板已点亮结算标记。")

	tablet.messages.quest_update(clock.cycle, q, q.status_label())


func turn_in_quest(quest_id: StringName) -> Dictionary:
	_sync_cargo_quests()
	var q := quest_for(quest_id)
	if q == null or q.status != RpgQuestState.Status.READY_TO_TURN_IN:
		return {"ok": false, "reason": "任务尚未满足交付条件"}
	if quest_id == &"quest_startup_cells":
		if cargo_qty(&"fusion_cell") < q.target:
			return {"ok": false, "reason": "货舱内聚变电池不足 %d 组" % q.target}
		var left := cargo_qty(&"fusion_cell") - q.target
		if left <= 0:
			cargo.erase(&"fusion_cell")
		else:
			cargo[&"fusion_cell"] = left
		story_flags["xingjian_angel_voucher"] = true
		venture.start(self)
		push_news("创投八卦", "「星见动力」拿到首批廉价聚变电池，宣布原型机进入 PPT 2.0 阶段", "神秘天使投资人获赠原始股凭证一份。")
	elif quest_id == &"quest_rim_pirates":
		story_flags["rim_pirates_cleared"] = true
		push_news("赏金结算", "碎星边缘清剿悬赏已由小方结清", "海盗频道吐槽：现在连自由舰长都带护航编队了？")
	ledger.external("player", q.reward_credits, "任务奖励", "", actor_context("player", "任务结算"))
	q.status = RpgQuestState.Status.COMPLETED
	tablet.messages.quest_update(clock.cycle, q, "已完成")
	knowledge_changed.emit()
	return {"ok": true, "reward": q.reward_credits, "note": q.reward_note}


func active_quest_summary() -> String:
	for qid in [&"quest_startup_cells", &"quest_rim_pirates"]:
		var q := quest_for(qid)
		if q != null and (q.status == RpgQuestState.Status.ACTIVE or q.status == RpgQuestState.Status.READY_TO_TURN_IN):
			return "%s：%s" % [q.title, q.status_label()]
	return "暂无进行中任务（去启明港中庭或酒馆聊聊）"


func push_news(tag: String, title: String, detail: String, extra: Dictionary = {}) -> void:
	news_feed.push_front({
		"tag": tag,
		"title": title,
		"detail": detail,
		"cycle": clock.cycle,
	}.merged(extra))
	if news_feed.size() > 100:
		news_feed.resize(100)
	news_changed.emit()


func _sync_cargo_quests(notify: bool = true) -> void:
	var q := quest_for(&"quest_startup_cells")
	if q == null:
		return
	if q.status != RpgQuestState.Status.ACTIVE and q.status != RpgQuestState.Status.READY_TO_TURN_IN:
		return
	var before := q.progress
	q.progress = mini(q.target, cargo_qty(&"fusion_cell"))
	q.status = RpgQuestState.Status.READY_TO_TURN_IN if q.progress >= q.target else RpgQuestState.Status.ACTIVE
	if notify and before != q.progress:
		tablet.messages.quest_update(clock.cycle, q, q.status_label())


func _find_weapon_shop_entry(shop_weapon_id: StringName) -> Dictionary:
	for entry in weapon_shop:
		if entry.get("id", &"") == shop_weapon_id:
			return entry
	return {}
