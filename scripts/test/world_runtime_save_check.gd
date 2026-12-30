extends "res://scripts/test/governance_test_kit.gd"

## 主线接入验收：UniverseState 注入 world/defense/trade_policy，绝对 tick 推进，政策/防务/原生世界随主线存档往返。
## 原生扩展未重建时验证空转与存档契约；扩展加载后额外验证 NativeWorldSimulation 推进与恢复一致性。

const CivilFields := preload("res://scripts/rpg/save/civil_field_contract.gd")
const PolicyBook := preload("res://scripts/rpg/rpg_policy_book.gd")
const WorldRuntime := preload("res://scripts/rpg/world_runtime.gd")


func _run() -> void:
	var errors := CivilFields.audit_registry(RpgSaveGraph.new().SCHEMA)
	check(errors.is_empty(), "存档权属审计（protect_trade / defense / trade_policy / world）：" + "; ".join(errors))
	var s := UniverseState.create_new()
	check(s.world != null and s.world is WorldRuntime, "UniverseState 注入 RpgWorldRuntime")
	check(s.defense != null and s.defense is RpgDefense, "UniverseState 注入 RpgDefense")
	check(s.trade_policy != null and s.trade_policy is PolicyBook, "UniverseState 注入 RpgPolicyBook")
	check(s.get_meta("trade_policy") == s.trade_policy and s.get_meta("defense") == s.defense,
		"meta 兼容镜像指向同一服务实例")
	var native := WorldRuntime.native_class_available()
	check(s.world.last_tick() == 0 and s.defense.tick == 0 and s.trade_policy.tick() == 0, "新局服务 tick 均为 0")
	# 政策批次：让政策簿包含待生效/现行记录与保护贸易字段，随存档往返。
	var gov: StringName = &"qiming_civil"
	s.governance.governments[gov].leader = &"player"
	var submitted := s.governance.submit_policy_batch(s, gov, &"player", [
		{"well": &"qiming_hub", "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
	])
	check(submitted.ok, "政策批次提交成功")
	# 太空状态：未停靠时玩家位于 qiming_hub 太空，世界运行时同步太空玩家。
	s.docked_station_id = &""
	s.current_well_id = &"qiming_hub"
	for i in 30:
		s.advance_time(1.0 / 60.0)
	var tick := s.absolute_tick()
	check(tick >= 29 and tick <= 31, "绝对 60Hz tick 由权威时钟换算")
	check(s.world.last_tick() == tick, "world.advance 收到绝对 tick")
	check(s.defense.tick == tick and s.trade_policy.tick() == tick, "defense/trade_policy 同步推进到绝对 tick")
	s.advance_time(0.0)
	check(s.defense.tick == tick and s.world.last_tick() == tick, "零时间步不推进服务")
	s.advance_time(12.0)
	check(s.trade_policy.protects(&"qiming_hub"), "周期边界后保护贸易生效")
	var tick2 := s.absolute_tick()
	check(tick2 >= tick + 700, "大步长推进仍到绝对 tick")
	var before: Dictionary = s.world.snapshot()
	check(s.world.advance(s, tick2) == 0 and s.world.advance(s, tick2 - 1) == 0, "world.advance 对相同/更小 tick 幂等")
	check(s.world.last_tick() == tick2, "幂等推进不改变 last_tick")
	s.defense.advance(s, tick2)
	s.trade_policy.advance(s, tick2)
	if native:
		check(s.world.native_available(), "原生扩展加载后 world 运行时启用 NativeWorldSimulation")
		var sim: Variant = s.world.native_simulation()
		check(sim != null and int(sim.now()) == tick2, "原生世界已推进到绝对 tick")
		check(s.world.well_native_id(&"qiming_hub") > 0, "井映射为非零整数 ID")
		check(s.world.ship_native_id("player:" + String(s.active_ship_id)) > 0, "玩家舰已镜像到原生世界")
		var report: Dictionary = s.world.last_report()
		check(int(report.get("status", -1)) == 0 and int(report.get("to_tick", 0)) == tick2, "原生推进返回成功报告")
		var wid: int = s.world.well_native_id(&"qiming_hub")
		var well: Dictionary = sim.well_info(wid)
		check(int(well.get("layer", -1)) == 0, "太空玩家所在井进入 L0")
		check(int(well.get("player_count", 0)) == 1, "L0 井记录一名太空玩家")
	else:
		check(not s.world.native_available(), "未加载原生类时运行时安全空转")
		check(s.world.last_error.contains("unavailable"), "空转原因可诊断")
		check(before.has("well_ids") and before.well_ids.size() == s.wells.size(), "空转时仍保存井映射")
	# 主线存档往返。
	var saved := RpgSaveStore.snapshot(s)
	check(saved.ok, "主线存档快照成功")
	var loaded := RpgSaveStore.from_snapshot(saved.data)
	check(loaded.ok, "主线存档读档成功")
	if not loaded.ok:
		done("world_runtime_save")
		return
	var s2: UniverseState = loaded.state
	check(s2.get_meta("defense") == s2.defense and s2.get_meta("trade_policy") == s2.trade_policy,
		"读档后兼容入口与权威服务一致")
	var w1: Dictionary = s.world.snapshot()
	var w2: Dictionary = s2.world.snapshot()
	check(w1.last_tick == w2.last_tick and w1.well_ids == w2.well_ids and w1.station_ids == w2.station_ids \
			and w1.gate_ids == w2.gate_ids and w1.ship_ids == w2.ship_ids and w1.pilot_ids == w2.pilot_ids \
			and w1.available == w2.available, "读档后 world 运行时映射与时间一致")
	if native:
		check(w1.native is Dictionary and w2.native is Dictionary and int(w1.native.tick) == int(w2.native.tick),
			"读档后原生世界恢复到存档 tick")
	check(s2.defense.snapshot() == s.defense.snapshot(), "读档后防务快照一致")
	check(s2.trade_policy.snapshot() == s.trade_policy.snapshot(), "读档后政策簿快照一致")
	check(s2.absolute_tick() == s.absolute_tick(), "读档后绝对 tick 一致")
	check(s2.trade_policy.is_bound_to(s2) and s2.world.native_available() == native, "读档后服务重新绑定到新世界")
	check(s2.governance.region(&"qiming_hub").protect_trade, "protect_trade 随辖区记录持久化")
	# 恢复后同步推进：两侧服务快照保持一致（原生可用时包含原生快照文本）。
	for i in 30:
		s.advance_time(1.0 / 60.0)
		s2.advance_time(1.0 / 60.0)
	check(s2.world.snapshot() == s.world.snapshot(), "恢复后继续推进 30 步世界运行时一致")
	check(s2.defense.snapshot() == s.defense.snapshot(), "恢复后继续推进 30 步防务一致")
	check(s2.trade_policy.snapshot() == s.trade_policy.snapshot(), "恢复后继续推进 30 步政策簿一致")
	# 篡改的服务记录被拒绝且不破坏当前世界。
	var bad: Dictionary = saved.data.duplicate(true)
	var fields: Dictionary = bad["state"]["fields"]
	fields.world.fields.native = "broken"
	var rejected := RpgSaveStore.from_snapshot(bad)
	check(not rejected.ok, "损坏的世界运行时快照被拒绝")
	for service in RpgSaveGraph.SERVICE_RECORDS:
		var missing: Dictionary = saved.data.duplicate(true)
		missing.state.fields.erase(service)
		check(not RpgSaveStore.from_snapshot(missing).ok, "当前格式必须包含服务：" + service)
	check(s2.world.last_tick() == s.absolute_tick(), "拒绝损坏存档不影响当前世界")
	if native:
		var resumed := WorldRuntime.new()
		check(resumed.restore(s2, w2), "读档恢复太空玩家")
		var hub_id := resumed.well_native_id(&"qiming_hub")
		var guest_id := WorldRuntime.PLAYER_SPACE_ID + 100
		var native_world: Variant = resumed.native_simulation()
		check(native_world.set_space_player(resumed.writer_token(), hub_id, guest_id, true) == 0
			and native_world.well_info(hub_id).player_count == 2, "同井登记另一个独立玩家")
		s2.docked_station_id = &"qiming_station"
		resumed.advance(s2, s2.absolute_tick() + 1)
		check(native_world.well_info(hub_id).player_count == 1, "读档后首步进站只移除本地太空玩家登记")
		native_world.set_space_player(resumed.writer_token(), hub_id, guest_id, false)
		check(native_world.well_info(hub_id).player_count == 0, "剩余登记确为来宾")
		var ids: Dictionary = before.ship_ids
		ids[ids.keys()[0]] = ids.values()[1]
		check(not WorldRuntime.new().restore(s, before), "拒绝两艘舰船共用同一原生 ID 的存档")
	done("world_runtime_save")
