class_name KnowledgeService
extends RefCounted

signal changed
const ALIASES := preload("res://resource/rpg/knowledge/aliases.gd")
const ARTICLES: KnowledgeArticles = preload("res://resource/rpg/knowledge/catalog.tres")
const GROUPS := {"宇宙纪事":["lore"],"星域与天体":["well","star","planet","station","gate"],"势力与人物":["faction","company","military","person"],"舰船与物品":["ship","weapon","commodity"],"舰长手册":["mechanic"]}
const LABELS := {"well":"重力井","star":"恒星","planet":"行星","station":"站点","gate":"星门","faction":"政治势力","military":"军事组织","company":"公司","person":"人物","commodity":"商品","ship":"舰船","weapon":"武器","lore":"背景档案","mechanic":"机制"}
const Bookmarks := preload("res://scripts/rpg/knowledge/knowledge_bookmarks.gd")
var bookmarks := Bookmarks.new()
# 既有 UI 使用这两个类型化视图；持久化只经过 bookmarks 的整体快照/恢复。
var favorites: Array[String]:
	get: return bookmarks.favorites
	set(value): bookmarks.favorites = value
var recent: Array[String]:
	get: return bookmarks.recent
	set(value): bookmarks.recent = value
var builds := 0
var _owner: WeakRef
var _rows := {}
var _order: Array = []
var _hop_origin: StringName
var _reach: StarmapReach
var _edges := {}
var _dirty := true
var _equity_rev := -1
var _categories := {}
var _revealed := false
var _pending := false
var _pattern := RegEx.new()

func _init(s: UniverseState) -> void:
	_owner = weakref(s)
	_pattern.compile("\\[\\[([^|\\]]+)(?:\\|([^\\]]+))?\\]\\]")
	s.topology_changed.connect(_topology)
	s.knowledge_changed.connect(_invalidate)
	s.equity.disclosure_changed.connect(_invalidate)
	s.well_changed.connect(_well_changed)
	s.market_changed.connect(_notify)
	s.news_changed.connect(_notify)

func _topology() -> void:
	_reach = null
	_invalidate()

func _well_changed(_id: StringName, flags: int) -> void:
	if flags & (UniverseState.Change.OBJECTS | UniverseState.Change.INFO): _invalidate()
	else: _notify()

func _notify() -> void:
	if not _pending:
		_pending = true
		_deliver.call_deferred()

func _deliver() -> void:
	_pending = false
	changed.emit()

func _invalidate() -> void:
	_dirty = true
	_notify()

func _allowed(s: UniverseState, rules: PackedStringArray) -> bool:
	for rule in rules:
		var p := rule.split("/")
		if p.size() != 2: return false
		match p[0]:
			"story":
				if not s.story_flags.get(p[1], false): return false
			"person":
				if not s.people.has(p[1]) or not s.people[p[1]].known: return false
			"company":
				if not s.equity.companies.has(p[1]) or not s.equity.visible(p[1]): return false
			"quest_done":
				if not s.quests.has(p[1]) or s.quests[p[1]].status != RpgQuestState.Status.COMPLETED: return false
			_: return false
	return true

func _put(k: String, title: String, summary := "", n: KnowledgeNotes = null, scope := "") -> void:
	if k.is_empty() or _rows.has(k): return
	_rows[k] = {"key":k,"kind":k.get_slice("/",0),"title":title,"summary":summary,"scope":scope,"notes":n,"aliases":[],"sections":[],"text":""}
	_edges[k] = {}

func _edge(a: String,b: String, forward: String, reverse: String) -> void:
	if a == b or not _rows.has(a) or not _rows.has(b): return
	_edges[a][forward+"|"+b] = b
	_edges[b][reverse+"|"+a] = a

func _ensure() -> void:
	var s := _owner.get_ref() as UniverseState
	if not s: return
	if not _dirty and _equity_rev == s.equity.revision and _revealed == s.equity.revealed: return
	_dirty = false
	builds += 1
	_rows.clear()
	_categories.clear()
	_edges.clear()
	_equity_rev = s.equity.revision
	_revealed = s.equity.revealed
	for w: GravityWellDef in s.wells.values():
		_put(KnowledgeRef.key("well",w.well_id),w.display_name,w.summary,w.codex_notes)
		for p: WellPlanetDef in w.planets:
			_put(KnowledgeRef.key("planet",p.id,w.well_id),p.display_name,"",p.codex_notes,w.well_id)
		for p: WellStarDef in w.stars:
			_put(KnowledgeRef.key("star",p.id,w.well_id),p.display_name,"",p.codex_notes,w.well_id)
		for gate: WellGateDef in w.gates:
			_put(KnowledgeRef.key("gate",gate.id,w.well_id),gate.display_name,"",gate.codex_notes,w.well_id)
		for p: WellStationDef in w.stations:
			_put(KnowledgeRef.key("station",p.station_id),p.display_name,"",p.codex_notes,w.well_id)
	for unit: MilitaryOrganization in s.military.values():
		_put(KnowledgeRef.key("military",unit.id),unit.title,"独立军事组织" if unit.superior.is_empty() else "直属军事组织")
	for f: WellFactionDef in s.factions.values(): _put(KnowledgeRef.key("faction",f.id),f.display_name,f.summary)
	for id in s.equity.companies:
		if s.equity.visible(id): _put(KnowledgeRef.key("company",id),s.equity.title(id))
	for p: PersonState in s.people.values():
		if not p.visibility_changed.is_connected(_invalidate): p.visibility_changed.connect(_invalidate)
		if p.known: _put(KnowledgeRef.key("person",p.id),p.title)
	for c: CommodityDef in s.commodities.values():
		var ck := KnowledgeRef.key("commodity",c.id)
		_put(ck,c.display_name,c.description,c.codex_notes)
		_rows[ck].tag = String(c.category)
		_categories[String(c.category)] = true
	for v: Dictionary in s.ship_catalog.values(): _put(KnowledgeRef.key("ship",v.id),v.name,v.summary)
	for v: Dictionary in s.weapon_shop: _put(KnowledgeRef.key("weapon",v.id),v.loadout.display_name,v.summary)
	for a: KnowledgeArticle in ARTICLES.articles:
		if a.notes and _allowed(s,a.notes.requires): _put(a.key,a.title,"",a.notes)
	for k: String in _rows:
		var r: Dictionary = _rows[k]
		var n: KnowledgeNotes = r.notes
		if n and _allowed(s,n.requires):
			if not n.summary.is_empty(): r.summary = n.summary
			r.aliases = n.aliases
			for section: KnowledgeSection in n.sections:
				if not _allowed(s,section.requires): continue
				var safe := true
				var links := _pattern.search_all(section.body)
				for hit in links:
					if not _rows.has(hit.get_string(1)): safe = false
				if not safe: continue
				r.sections.append({"id":section.anchor,"title":section.title,"body":section.body})
				for hit in links: _edge(k,hit.get_string(1),"提及","出现在")
			for ref in n.references: _edge(k,ref,"延伸阅读","相关资料")
		r.erase("notes")
		r.text = str(r.sections).to_lower()
		r.folded = str(r.title).to_lower()
		r.folded_aliases = " ".join(r.aliases).to_lower()
		r.folded_summary = str(r.summary).to_lower()
		if not str(r.scope).is_empty(): _edge(KnowledgeRef.key("well",r.scope),k,"包含","所属井")
	for w: GravityWellDef in s.wells.values():
		var wk := KnowledgeRef.key("well",w.well_id)
		for adjacent in w.connected_wells:
			var destination := KnowledgeRef.key("well",adjacent)
			_edge(wk,destination,"航道至","航道自")
			for gate: WellGateDef in w.gates:
				_edge(KnowledgeRef.key("gate",gate.id,w.well_id),destination,"相邻航道","相邻星门")
		var faction := s.get_controlling_faction(w.well_id)
		var ref := s.governance.holder_ref(w.well_id)
		if not ref.is_empty():
			_edge(wk,ref,"区域管理者","管理区域")
		elif faction:
			_edge(wk,KnowledgeRef.key("faction",faction.id),"控制势力","控制区域")
		for st: WellStationDef in w.stations:
			var sk := KnowledgeRef.key("station",st.station_id)
			_edge(sk, KnowledgeRef.key("company",s.get_station_operator(st.station_id)),"运营方","运营设施")
			var m := s.market_for(st.station_id)
			if m:
				for cid in m.entries: _edge(sk,KnowledgeRef.key("commodity",cid),"交易商品","交易站点")
	for p: PersonState in s.people.values():
		_edge(KnowledgeRef.key("person",p.id),KnowledgeRef.key("company",p.employer),"任职","成员")
	for unit: MilitaryOrganization in s.military.values():
		_edge(KnowledgeRef.key("military",unit.id),OrganizationAccess.key(s,unit.superior),"隶属","下属部队")
	for co in s.equity.companies:
		for holder in s.equity.shareholders(co,true):
			_edge(OrganizationAccess.key(s,holder),KnowledgeRef.key("company",co),"持股","股东")

	_order = _rows.keys()
	_order.sort_custom(func(a: String,b: String) -> bool:
		if _rows[a].folded == _rows[b].folded: return a < b
		return _rows[a].folded < _rows[b].folded)


func resolve(k: String) -> String:
	var seen := {}
	while ALIASES.REDIRECTS.has(k):
		if seen.has(k): return ""
		seen[k] = true
		k = ALIASES.REDIRECTS[k]
	return k if not KnowledgeRef.parse(k).is_empty() else ""

func can_open(k: String) -> bool:
	_ensure()
	return _rows.has(resolve(k))

func label(k: String) -> String:
	_ensure()
	return _rows.get(resolve(k),{}).get("title","")

func entry(k: String) -> Dictionary:
	k = resolve(k)
	if not can_open(k): return {}
	var r: Dictionary = _rows[k].duplicate(true)
	for internal in ["text","folded","folded_aliases","folded_summary"]: r.erase(internal)
	r.facts = {}
	r.links = _edges[k].duplicate()
	var s := _owner.get_ref() as UniverseState
	var parts := KnowledgeRef.parse(k)
	var id := StringName(parts[-1])
	match parts[0]:
		"well":
			var w := s.get_well(id)
			r.facts["危险度"] = ["安全","中危","高危"][s.get_well_danger(id)]
			r.facts["产业定位"] = w.subtitle
			var region := s.governance.region(id)
			if region:
				r.facts["商品出售税率"] = "%d%%" % floori(s.governance.basis_points(id)/100.0)
				r.facts["公共服务计划"] = GovernanceService.SERVICE[region.service]
				r.facts["管辖类型"] = (
					"强制接管 · 未获承认" if not region.recognized
					else ("企业授权" if region.kind == RegionalState.Authority.ENTERPRISE else "正式管辖")
				)
			if not _reach or _hop_origin != s.current_well_id:
				_hop_origin = s.current_well_id
				_reach = StarmapReach.measure(s.wells,_hop_origin)
			var hops := _reach.distance_to(id)
			r.facts["距当前位置"] = "%d 跳" % hops if hops >= 0 else "不连通"
			if not w.description.is_empty(): r.sections.push_front({"id":"geography","title":"地理与产业","body":w.description})
		"gate":
			var owning_well := s.get_well(parts[1])
			r.facts["所属井"] = owning_well.display_name
			r.facts["相邻航道"] = owning_well.connected_wells.size()
			r.facts["跃迁条件"] = "航道邻接不代表当前可跃迁；请查看实际舰船航程及星门状态。"
		"station":
			var st := s.get_station(id)
			r.facts["接驳"] = "开放" if st.dockable else "未开放"
			r.facts["可步行"] = "是" if st.walkable else "否"
		"commodity":
			var c: CommodityDef = s.commodities[id]
			r.facts = {"基准价":"%d Cr" % c.base_price,"单位体积":"%d 格" % c.cargo_volume,"已持有":s.cargo_qty(id)}
			var m := s.market_for(s.docked_station_id)
			if m and m.has_commodity(id):
				var sale := s.governance.quote_sale(s,s.station_well(m.station_id),m.sell_price(id))
				r.facts["本站买入 / 税后卖出"] = "%d / %d Cr" % [m.buy_price(id),sale.net]
		"ship":
			var v: Dictionary = s.ship_catalog[id]
			r.facts = {"货舱容量":"%d 格" % v.cargo_capacity,"目录价":"%d Cr" % v.price}
			if s.active_ship_id == id: r.facts["我的舰体耐久"] = s.active_ship_hp
		"weapon":
			for v: Dictionary in s.weapon_shop:
				if v.id == id:
					var w: WeaponLoadout = v.loadout
					r.facts = {"发射方式":RpgCatalog.kind_label(w.kind),"规格":RpgCatalog.size_label(w.size),"伤害类型":CombatDamage.Type.keys()[w.damage_type],"伤害":w.damage,"冷却":"%.2f 秒" % w.cooldown}
		"military":
			var unit: MilitaryOrganization = s.military[id]
			r.facts["隶属"] = "独立" if unit.superior.is_empty() else OrganizationAccess.title(s,unit.superior)
			r.facts[unit.office] = OrganizationAccess.title(s,unit.commander)
		"person":
			var posting := PersonProfile.posting(s,s.people.get(String(id)) as PersonState)
			r.facts["公开职务"] = posting.job
			r.facts["任职单位"] = posting.employer if not posting.employer.is_empty() else "未记录"
			r.facts[posting.area_label] = posting.area
		"mechanic":
			if id == &"jump": r.facts["当前引擎航程"] = "无限" if s.active_jump_range() < 0 else "%d 跳" % s.active_jump_range()
	return r

func search(query: String, kinds: Array = [], offset := 0, limit := 40, scope := "", tag := "") -> Array:
	_ensure()
	var q := query.strip_edges().to_lower()
	var words := q.split(" ",false)
	var buckets := {}
	for k: String in _order:
		var r: Dictionary = _rows[k]
		if not kinds.is_empty() and r.kind not in kinds: continue
		if not scope.is_empty() and r.scope != scope: continue
		if not tag.is_empty() and r.get("tag","") != tag: continue
		var title: String = r.folded
		var rank := 0
		var matches := true
		for word in words:
			if title == word: continue
			elif title.begins_with(word): rank += 1
			elif title.contains(word): rank += 2
			elif r.folded_aliases.contains(word): rank += 3
			elif str(LABELS[r.kind]).contains(word) or r.kind.contains(word) or str(r.get("tag","")).containsn(word): rank += 4
			elif r.folded_summary.contains(word): rank += 5
			elif r.text.contains(word): rank += 6
			else:
				matches = false
				break
		if matches:
			if not buckets.has(rank): buckets[rank] = []
			buckets[rank].append(k)
	var scores := buckets.keys()
	scores.sort()
	var result := []
	var skipped := 0
	for score in scores:
		for k: String in buckets[score]:
			if skipped < offset:
				skipped += 1
				continue
			result.append(k)
			if result.size() >= limit: return result
	return result

func tags() -> Array:
	_ensure()
	return _categories.keys()

func remember(k: String) -> void:
	k = resolve(k)
	if not can_open(k): return
	bookmarks.remember_key(k)

func toggle(k: String) -> void:
	k = resolve(k)
	if not can_open(k): return
	bookmarks.toggle_key(k)
