class_name RpgSaveStore
extends RefCounted

const CameraZoom := preload("res://scripts/camera/camera_zoom.gd")
const SLOT := "user://voyager_rpg_v1.sav"
const CIVIC_BENCH_EPHEMERAL := &"debug_civic_bench_ephemeral"
const MAGIC := 0x56524731
# v11 uses the existing voyage graph, but v10 cannot honor waiting-to-unload.
## 12 / 13 are archived, incompatible side experiments and never official save formats.
## 15 was the unpublished R17 review draft; it cannot safely represent cancellation custody.
const VERSION := 17
const PUBLIC_RACK_VERSION := 16
const PRIVATE_FORGE_VERSION := 14
const ORE_LIFT_VERSION := 11
const SUPPLY_TRAIL_VERSION := 10
const FACILITY_REVIEW_VERSION := 9
const ENCOUNTER_VERSION := 8
const SECURITY_VERSION := 7
const CIVIC_VERSION := 6
const PROVISION_VERSION := 5
const FACILITY_VERSION := 4
const PEER_VERSION := 3
const REPUTATION_VERSION := 2
const LEGACY_VERSION := 1
const MAX_BYTES := 48 * 1024 * 1024
const HEADER := 44
const PAYLOAD_KEYS: Array[String] = [
	"state", "universe", "catalog", "world", "fitting", "rng_seed", "rng_state",
	"messages", "favorites", "recent", "slot_metadata", "camera_zoom", "host_session",
]

static func _fail(text: String) -> Dictionary:
	return {"ok":false,"reason":text}

static func available(path := SLOT) -> bool:
	return FileAccess.file_exists(path) or FileAccess.file_exists(path + ".bak")

static func _sha(bytes: PackedByteArray) -> PackedByteArray:
	var hasher := HashingContext.new()
	hasher.start(HashingContext.HASH_SHA256)
	hasher.update(bytes)
	return hasher.finish()

static func _refs(messages: TabletNotificationStore) -> Dictionary:
	return messages.save_reference_ids()

static func _restore_refs(messages: TabletNotificationStore, refs: Dictionary) -> bool:
	return messages.restore_reference_ids(refs)

## 当前格式所有活动井战斗检查点：复用 RpgBattleService.snapshot()，随既有 saved_flight 字段落盘
## （不改存档版本、顶层键或 SCHEMA/PERSISTED 顺序）；停靠站无航行姿态时写 battle_only 占位以通过既有校验。
static func _battle_snapshot(s: UniverseState) -> Dictionary:
	if s == null or not (s is Object):
		return {}
	var holder := s as Object
	var service: Variant = holder.get_meta(&"battle") if holder.has_meta(&"battle") else null
	if service == null:
		service = holder.get("battle")
	if service == null or not (service is Object) or not is_instance_valid(service):
		return {}
	if not (service as Object).has_method(&"snapshot"):
		return {}
	var blob: Variant = (service as Object).call(&"snapshot")
	if not (blob is Dictionary):
		return {}
	var rows: Variant = (blob as Dictionary).get("hosts", null)
	if not (rows is Dictionary) or (rows as Dictionary).is_empty():
		return {}
	return (blob as Dictionary).duplicate(true)


static func snapshot(s: UniverseState, metadata: Dictionary = {}) -> Dictionary:
	if s.has_meta(CIVIC_BENCH_EPHEMERAL):
		return _fail("民事沙盘仅在内存中，不能写入任何存档。")
	var codec := RpgSaveGraph.new()
	var previous_flight: Dictionary = s.saved_flight
	var battle_blob := _battle_snapshot(s)
	var flight: Dictionary = previous_flight.duplicate(true) if previous_flight is Dictionary else {}
	if not battle_blob.is_empty():
		if flight.is_empty():
			flight = {"well": s.current_well_id, "position": Vector2.ZERO, "velocity": Vector2.ZERO,
				"rotation": 0.0, "battle_only": true}
		flight["battle_service"] = battle_blob
		s.saved_flight = flight
	elif flight.has("battle_service"):
		flight.erase("battle_service")
		s.saved_flight = flight
	var value: Variant = codec.encode(s)
	s.saved_flight = previous_flight
	var world := RpgSaveWorld.capture(s)
	var fitting := RpgSaveWorld.capture_assets(s)
	if not codec.error.is_empty(): return _fail(codec.error)
	if world.is_empty() or fitting.is_empty(): return _fail("此会话含有不受支持的本地地图或装配")
	var bookmarks := s.knowledge().bookmarks.snapshot()
	var host_session_blob: Variant = null
	if s.host_session != null and s.host_session.has_method("snapshot"):
		var host_issue: String = s.host_session.validate_state(s)
		if not host_issue.is_empty(): return _fail("房主会话快照无效：" + host_issue)
		host_session_blob = s.host_session.snapshot()
	else:
		host_session_blob = {"version": 1, "active": false, "data": {}}
	return {"ok":true,"data":{"state":value,"universe":s.universe_key,"catalog":RpgSaveWorld.catalog(s),
		"world":world,"fitting":fitting,"rng_seed":s.economy.rng.seed,"rng_state":s.economy.rng.state,
		"messages":_refs(s.tablet.messages),"favorites":bookmarks.favorites,"recent":bookmarks.recent,
		"slot_metadata":metadata,"camera_zoom":s.camera_zoom,"host_session":host_session_blob}}

static func from_snapshot(data: Variant, version := VERSION) -> Dictionary:
	if version not in [VERSION,PUBLIC_RACK_VERSION,PRIVATE_FORGE_VERSION] and (version<LEGACY_VERSION or version>ORE_LIFT_VERSION): return _fail("未支持的存档版本")
	var legacy := version==LEGACY_VERSION
	if not data is Dictionary or data.size() not in [10,11,12,13] or not data.get("world") is Dictionary or not data.get("fitting") is Dictionary 			or not data.get("rng_seed") is int or not data.get("rng_state") is int or not data.get("state") is Dictionary 			or not data.get("messages") is Dictionary or not data.get("favorites") is Array or not data.get("recent") is Array:
		return _fail("存档主结构无效")
	if version == VERSION and not data.has("host_session"):
		return _fail("存档缺少房主会话快照（格式不匹配，请新开游戏）")
	if data.has("host_session") and not data.host_session is Dictionary:
		return _fail("存档房主会话快照无效")
	if data.has("slot_metadata") and not data.slot_metadata is Dictionary:
		return _fail("存档槽位信息无效")
	for key in data:
		if key not in PAYLOAD_KEYS:
			return _fail("存档主结构无效")
	if data.has("camera_zoom") and (not (data.camera_zoom is float or data.camera_zoom is int) or not is_finite(float(data.camera_zoom))):
		return _fail("存档镜头缩放无效")
	# Version adapters rewrite nested records; a failed load must leave the caller's
	# snapshot available for retry, inspection or an independent conversion.
	if version < VERSION:
		data = data.duplicate(true)
	var candidate := UniverseState.create_new()
	var known := RpgSaveWorld.catalog(candidate)
	if legacy: known[1].erase(String(CivilianRefinery.FEED))
	if version<FACILITY_VERSION: known[1].erase(String(CivilianFabrication.FEED))
	if version<SECURITY_VERSION: known[0].erase(String(PublicSecurityOrder.ENCLAVE))
	if version<PROVISION_VERSION:
		known[0].erase(String(CivilianOperations.FIELD))
		known[1].erase(String(CivilianProvisioning.FOOD))
	if data.get("universe") != candidate.universe_key:
		return _fail("存档地图或配置版本不兼容")
	var world: Dictionary = data.world
	var new_wells: Array[StringName] = []
	var new_markets: Dictionary = {}
	if not RpgSaveWorld.compatible_config(known,data.get("catalog")):
		# 历史格式先走各自的封存迁移；本通道不接受旧格式与新目录同时变动。
		var growth := RpgSaveCatalogGrowth.plan(known,data.get("catalog"))
		if version != VERSION or growth.is_empty() or growth.wells.is_empty() \
				or not growth.commodities.is_empty() or not growth.ship_models.is_empty():
			return _fail("存档地图或配置版本不兼容")
		new_wells.assign(growth.wells)
		world = RpgSaveCatalogGrowth.reconcile_world(world,RpgSaveWorld.capture(candidate),new_wells)
		if world.is_empty():
			return _fail("无法安全合并新增重力井")
		var defaults := RpgSaveWorld.ordinary_well_defaults(candidate,new_wells)
		if not defaults.ok:
			return _fail("新增重力井包含需要专门存档迁移的规则")
		new_markets = defaults.markets
	if legacy:
		var old: Variant = data.state.get("fields")
		if not old is Dictionary or old.has("reputation") or old.has("civil_ops") or old.has("refinery"):
			return _fail("v1 状态结构不匹配")
		var migration := RpgSaveGraph.new()
		old["reputation"] = migration.encode(candidate.reputation)
		old["civil_ops"] = migration.encode(candidate.civil_ops)
		old["refinery"] = migration.encode(candidate.refinery)
	if version<PEER_VERSION:
		var fields: Variant = data.state.get("fields")
		if not fields is Dictionary or fields.has("peer_claims"):
			return _fail("旧版双边字段无效")
		fields["peer_claims"] = RpgSaveGraph.new().encode(candidate.peer_claims)
		var layers: Variant = fields.get("governance")
		if not layers is Dictionary or not layers.get("fields") is Dictionary or not layers.fields.get("regions") is Dictionary:
			return _fail("旧版地方财政字段无效")
		for region in layers.fields.regions.values():
			if not region is Dictionary or not region.get("fields") is Dictionary or not region.fields.get("activity") is Dictionary 					or not region.fields.get("periods") is Array:
				return _fail("旧版财政周期无效")
			for row in region.fields.periods + [region.fields.activity]:
				if not row is Dictionary: return _fail("旧版财政行无效")
				row["peer_paid"] = 0
				row["peer_received"] = 0
	if version<FACILITY_VERSION:
		var fields: Variant = data.state.get("fields")
		if not fields is Dictionary or fields.has("facilities") or fields.has("fabrication"):
			return _fail("旧版民用产权字段无效")
		var migration := RpgSaveGraph.new()
		fields["facilities"] = migration.encode(candidate.facilities)
		fields["fabrication"] = migration.encode(candidate.fabrication)
		var layers: Variant = fields.get("governance")
		if not layers is Dictionary or not layers.get("fields") is Dictionary or not layers.fields.get("regions") is Dictionary:
			return _fail("旧版辖区字段无效")
		for region in layers.fields.regions.values():
			if not region is Dictionary or not region.get("fields") is Dictionary or not region.fields.get("activity") is Dictionary 					or not region.fields.get("periods") is Array:
				return _fail("旧版预算数据无效")
			for row in region.fields.periods + [region.fields.activity]:
				if not row is Dictionary: return _fail("旧版预算行无效")
				row["facility_paid"] = 0
				row["facility_received"] = 0
	if version<PROVISION_VERSION:
		var fields: Variant = data.state.get("fields")
		if not fields is Dictionary or fields.has("provisioning") or not fields.get("civil_ops") is Dictionary:
			return _fail("旧版民用生产或浮标字段无效")
		var civic: Variant = fields.civil_ops.get("fields")
		if not civic is Dictionary or (not legacy and civic.has("field")):
			return _fail("旧版民用派遣字段无效")
		var encoded := RpgSaveGraph.new()
		fields["provisioning"] = encoded.encode(candidate.provisioning)
		if not legacy: civic["field"] = encoded.encode(candidate.civil_ops.field)
		var local := RpgSaveWorld.capture(candidate)
		var launch: Variant = data.world.get(&"shattered_rim")
		if not local.has(CivilianOperations.FIELD) or data.world.has(CivilianOperations.FIELD) \
				or not launch is Dictionary or not launch.get("connected_wells") is Array \
				or launch.connected_wells.has(CivilianOperations.FIELD):
			return _fail("旧版星图无法接入新登记的民用监测井")
		data.world[CivilianOperations.FIELD] = local[CivilianOperations.FIELD]
		launch.connected_wells.append(CivilianOperations.FIELD)
	if version<CIVIC_VERSION:
		var fields: Variant = data.state.get("fields")
		if not fields is Dictionary or fields.has("civic_affairs"):
			return _fail("旧版公域援助字段无效")
		fields["civic_affairs"] = RpgSaveGraph.new().encode(candidate.civic_affairs)
		var governance: Variant = fields.get("governance")
		if not governance is Dictionary or not governance.get("fields") is Dictionary or not governance.fields.get("regions") is Dictionary:
			return _fail("旧版公域财政字段无效")
		for region in governance.fields.regions.values():
			if not region is Dictionary or not region.get("fields") is Dictionary or not region.fields.get("activity") is Dictionary \
					or not region.fields.get("periods") is Array: return _fail("旧版公域财政时期无效")
			for row in region.fields.periods + [region.fields.activity]:
				if not row is Dictionary: return _fail("旧版公域收支无效")
				row["aid_paid"] = 0
				row["aid_refunded"] = 0
	if version<SECURITY_VERSION:
		var fields: Variant = data.state.get("fields")
		if not fields is Dictionary or fields.has("public_security"):
			return _fail("旧版公共安保状态无效")
		fields["public_security"] = RpgSaveGraph.new().encode(candidate.public_security)
		var authored := RpgSaveWorld.capture(candidate)
		var old_side: Variant = data.world.get(CivilianOperations.FIELD)
		if not authored.has(PublicSecurityOrder.ENCLAVE) or data.world.has(PublicSecurityOrder.ENCLAVE) \
				or not old_side is Dictionary or not old_side.get("connected_wells") is Array:
			return _fail("无法把正式的无站支线并入旧星图")
		if not old_side.connected_wells.has(PublicSecurityOrder.ENCLAVE):
			old_side.connected_wells.append(PublicSecurityOrder.ENCLAVE)
		elif version>=PROVISION_VERSION:
			return _fail("旧版星图包含未知的安保区域邻接")
		data.world[PublicSecurityOrder.ENCLAVE] = authored[PublicSecurityOrder.ENCLAVE]
	if version<ENCOUNTER_VERSION:
		var fields: Variant = data.state.get("fields")
		if not fields is Dictionary or fields.has("enclave_watch") or not fields.get("people") is Dictionary:
			return _fail("旧版沉沙湾值班目录无效")
		var local := RpgSaveGraph.new()
		fields["enclave_watch"] = local.encode(candidate.enclave_watch)
		for identity: Dictionary in EnclaveWatch.CONTACTS.values():
			var id: String = identity.person
			if fields.people.has(id) or not candidate.people.has(id):
				return _fail("旧版人物数据与正式联络 ID 冲突")
			fields.people[id] = local.encode(candidate.people[id])
	if version<FACILITY_REVIEW_VERSION:
		var fields: Variant = data.state.get("fields")
		if not fields is Dictionary or fields.has("facility_relief"): return _fail("旧版设施审查目录无效")
		fields["facility_relief"] = RpgSaveGraph.new().encode(candidate.facility_relief)
	if version<SUPPLY_TRAIL_VERSION:
		var fields: Variant = data.state.get("fields")
		if not fields is Dictionary or not fields.get("supply") is Dictionary or not fields.supply.get("fields") is Dictionary:
			return _fail("旧版民用工程记录无效")
		var orders: Dictionary = fields.supply.fields
		if orders.has("trace") or orders.has("trace_seq") or orders.has("commissioned_for") or orders.has("extraction"):
			return _fail("旧版档案含不相容的工程记录")
		var trail_codec := RpgSaveGraph.new()
		orders["trace"] = trail_codec.encode(candidate.supply.trace)
		orders["trace_seq"] = 0
		orders["commissioned_for"] = trail_codec.encode(&"")
		orders["extraction"] = trail_codec.encode({})
	if version<PRIVATE_FORGE_VERSION:
		var old: Variant = data.state.get("fields")
		if not old is Dictionary or old.has("forge_commerce"): return _fail("旧版夹带私有制造账户")
		old["forge_commerce"] = RpgSaveGraph.new().encode(candidate.forge_commerce)
	if version<PUBLIC_RACK_VERSION:
		var old: Variant = data.state.get("fields")
		if not old is Dictionary or old.has("forge_refit"): return _fail("旧档夹带公共堆架工程")
		old["forge_refit"] = RpgSaveGraph.new().encode(candidate.forge_refit)
	if version>=PEER_VERSION and version<VERSION:
		var fields: Variant = data.state.get("fields")
		if not fields is Dictionary or not fields.get("peer_claims") is Dictionary \
				or not fields.peer_claims.get("fields") is Dictionary or fields.peer_claims.fields.has("rack_liaison"):
			return _fail("旧版双边登记夹带堆架联络权")
		fields.peer_claims.fields["rack_liaison"] = RpgSaveGraph.new().encode(candidate.peer_claims.rack_liaison)
	var codec := RpgSaveGraph.new()
	if codec.decode(data.state,candidate) != candidate or not codec.error.is_empty():
		return _fail("存档数据无法读取：" + codec.error)
	if version<PUBLIC_RACK_VERSION and not candidate.forge_refit.setup(candidate): return _fail("旧档夹带公共堆架托管")
	if version<PRIVATE_FORGE_VERSION and not candidate.forge_commerce.setup(candidate): return _fail("旧版资金图夹带私有制造账户")
	if version<ORE_LIFT_VERSION:
		for loaded_ship in candidate.economy.fleet.ships.values():
			var vessel := loaded_ship as ConvoyState
			if vessel and vessel.forecast.get("civil_lift",&"")==CivilianOreLift.ID:
				return _fail("旧版档案夹带只有新版能处理的待卸航次")
	if candidate.current_well_id in new_wells:
		return _fail("存档当前位置不属于原目录")
	if not RpgSaveWorld.restore(candidate,world) or not RpgSaveWorld.restore_assets(candidate,data.fitting):
		return _fail("存档不含有效的地图或舰船配置")
	if not RpgSaveWorld.attach_new_well_markets(candidate,new_markets):
		return _fail("新增重力井的市场或运营方与存档不兼容")
	if legacy: candidate.refinery.configure(candidate)
	if version<FACILITY_VERSION: candidate.fabrication.configure(candidate)
	if version<PROVISION_VERSION: candidate.provisioning.configure(candidate)
	if version<CIVIC_VERSION: candidate.civic_affairs.setup(candidate)
	if not _restore_refs(candidate.tablet.messages,data.messages):
		return _fail("存档通知引用无效")
	candidate.camera_zoom = float(data.get("camera_zoom", CameraZoom.MIN))
	var offer := candidate.enterprise.offer
	if not offer.is_empty():
		var matched := false
		for record: Dictionary in candidate.enterprise.inbox:
			if record.get("id") == offer.get("id") and record == offer:
				candidate.enterprise.offer = record
				matched = true
				break
		if not matched and String(offer.get("status","")) in ["待答复","等待靠港"]:
			return _fail("有效企业邀约和收件箱不一致")
	# 政策簿、防务与原生世界运行时在民事/世界记录全部就位后、一致性校验前恢复。
	if not candidate.restore_pending_services(codec):
		return _fail("存档脚本服务（政策/防务/世界）恢复失败")
	# 房主会话快照最后恢复：先恢复权威世界/端口数据对象，再导入会话去重/队列/事件与占用（不含凭据）。
	var host_blob: Variant = data.get("host_session", {"version": 1, "active": false, "data": {}})
	if candidate.host_session == null or not candidate.host_session.has_method("restore"):
		return _fail("房主会话快照服务缺失")
	if not candidate.host_session.restore(candidate, host_blob):
		return _fail("房主会话快照无效：" + String(candidate.host_session.last_error))
	var issue := RpgSaveValidation.check(candidate)
	if not issue.is_empty():
		return _fail("存档一致性校验失败：" + issue)
	candidate.bind_clock()
	candidate.economy.rng.seed = data.rng_seed
	candidate.economy.rng.state = data.rng_state
	if not candidate.knowledge().bookmarks.restore(data.favorites, data.recent):
		return _fail("图鉴书签类型无效")
	# 所有活动井战斗检查点：原生世界/防务/房主会话恢复并校验通过后再重建宿主与实体状态。
	var saved_flight: Variant = candidate.saved_flight
	if saved_flight is Dictionary and (saved_flight as Dictionary).get("battle_service", null) is Dictionary:
		var battle_blob: Dictionary = (saved_flight as Dictionary)["battle_service"]
		if not battle_blob.is_empty():
			var battle_script: Script = load("res://scripts/ground/rpg_battle_service.gd") as Script
			if battle_script == null:
				return _fail("战场检查点服务缺失")
			var battle_service: Variant = battle_script.call("of", candidate)
			if battle_service == null or not (battle_service is Object) or not (battle_service as Object).has_method(&"restore"):
				return _fail("战场检查点服务无效")
			if not bool((battle_service as Object).call(&"restore", candidate, battle_blob)):
				return _fail("存档战场检查点恢复失败：" + String((battle_service as Object).get("last_error")))
	return {"ok":true,"state":candidate,"migrated_from":version if version<VERSION else 0}

static func _read(path: String) -> Dictionary:
	var file := FileAccess.open(path,FileAccess.READ)
	if not file: return _fail("没有可读取的存档")
	if file.get_length() < HEADER or file.get_length() > MAX_BYTES + HEADER or file.get_32() != MAGIC:
		return _fail("存档文件头无效")
	var version := file.get_32()
	if version not in [LEGACY_VERSION,REPUTATION_VERSION,PEER_VERSION,FACILITY_VERSION,PROVISION_VERSION,CIVIC_VERSION,SECURITY_VERSION,ENCOUNTER_VERSION,FACILITY_REVIEW_VERSION,SUPPLY_TRAIL_VERSION,ORE_LIFT_VERSION,PRIVATE_FORGE_VERSION,PUBLIC_RACK_VERSION,VERSION]:
		return _fail("未支持的存档版本")
	var size := file.get_32()
	var checksum := file.get_buffer(32)
	if size <= 0 or size > MAX_BYTES or file.get_length() != HEADER + size:
		return _fail("存档残缺或超过大小限制")
	var data := file.get_buffer(size)
	if _sha(data) != checksum: return _fail("存档校验失败")
	# 禁止对象反序列化；只有硬编码的 schema 才能在新会话中创建受信任的数据对象。
	return from_snapshot(bytes_to_var(data),version)

static func read(path := SLOT) -> Dictionary:
	var main := _read(path)
	if main.ok: return main
	var backup := _read(path+".bak")
	if backup.ok:
		backup["recovered"] = true
		return backup
	return main if FileAccess.file_exists(path) else backup

static func write(s: UniverseState, path := SLOT, metadata: Dictionary = {}) -> Dictionary:
	var captured := snapshot(s, metadata)
	if not captured.ok: return captured
	var bytes := var_to_bytes(captured.data)
	if bytes.is_empty() or bytes.size()>MAX_BYTES: return _fail("存档超过大小限制")
	var temp := path + ".temp"
	var file := FileAccess.open(temp,FileAccess.WRITE)
	if not file: return _fail("无法写入临时存档")
	file.store_32(MAGIC)
	file.store_32(VERSION)
	file.store_32(bytes.size())
	file.store_buffer(_sha(bytes))
	file.store_buffer(bytes)
	file.flush()
	file.close()
	var verified := _read(temp)
	if not verified.ok:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temp))
		return _fail("写入后的回读未通过；原存档未改动：" + String(verified.reason))
	var dst := ProjectSettings.globalize_path(path)
	var old := ProjectSettings.globalize_path(path+".bak")
	var preserved := ""
	if FileAccess.file_exists(path):
		if _read(path).ok:
			if DirAccess.rename_absolute(dst,old) != OK:
				return _fail("无法保留上个有效存档；停止写入")
		else:
			# 损坏主档是玩家证据，不应在修复写入时静默删除。
			preserved = path+".corrupt-%d-%d" % [Time.get_unix_time_from_system(),Time.get_ticks_usec()]
			if DirAccess.rename_absolute(dst,ProjectSettings.globalize_path(preserved)) != OK:
				return _fail("无法保留损坏的主存档；停止写入")
	if DirAccess.rename_absolute(ProjectSettings.globalize_path(temp),dst) != OK:
		return _fail("无法发布存档，旧备份仍可读取")
	return {"ok":true,"reason":("已保存；损坏主档保留为 %s" % preserved) if not preserved.is_empty() else "已保存","preserved_corrupt":preserved}
