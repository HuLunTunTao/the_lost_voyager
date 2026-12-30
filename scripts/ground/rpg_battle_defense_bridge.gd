extends RefCounted

## 战场 ⇄ 防务的统一桥接路径：以防务侧 RpgDefenseBattleAdapter 为唯一监听/上报器（袭商案件、舰船状态、
## 海盗清剿、犯罪组织逐舰失能/覆灭、宿主观测镜像与事件幂等），本脚本只负责把它装到 BattlefieldHost：
## - host.defense_bridge = adapter（唯一桥接对象，其它适配器看到后不会重复监听伤害事件）；
## - host.damage_gate / target_gate 转调 adapter.judge_hit / judge，使停战/互保等硬禁令在途命中即刻失效；
## - 自动登记玩家实体绑定（player_key → actor "player"），宿主切换观察者时同步 defense.observers。

const _Scope := preload("res://scripts/entity/battle_scope.gd")
const _Adapter := preload("res://scripts/rpg/defense/battlefield_adapter.gd")
const META_ADAPTER := &"defense_battle_adapter"
const META_GLUE := &"defense_bridge_glue"

var well_id: StringName = &""
var host: BattlefieldHost
var adapter
var player_key: StringName = &"player"
var strict_managed: bool = true
var report_attacks: bool = true
var stats: Dictionary = {
	"blocked_damage": 0,
	"blocked_targets": 0,
	"last_reason": "",
}
var _state_ref: WeakRef


static func defense_of(s: Variant) -> Variant:
	if s == null or not (s is Object):
		return null
	var direct: Variant = (s as Object).get("defense")
	if direct != null and direct is Object and is_instance_valid(direct):
		return direct
	if (s as Object).has_meta(&"defense"):
		var meta_def: Variant = (s as Object).get_meta(&"defense")
		if meta_def != null and meta_def is Object and is_instance_valid(meta_def):
			return meta_def
	return null


static func adapter_for(s: Variant) -> Variant:
	if s == null or not (s is Object):
		return null
	var holder := s as Object
	if holder.has_meta(META_ADAPTER):
		var existing: Variant = holder.get_meta(META_ADAPTER)
		if existing != null and existing is Object and is_instance_valid(existing):
			return existing
	var created = _Adapter.new()
	created.setup(s)
	holder.set_meta(META_ADAPTER, created)
	return created


static func attach(s: Variant, target_host: BattlefieldHost, options: Dictionary = {}) -> RefCounted:
	if target_host == null or not is_instance_valid(target_host):
		return null
	var adapter: Variant = adapter_for(s)
	if adapter == null:
		return null
	var previous: Variant = target_host.get_meta(META_GLUE) if target_host.has_meta(META_GLUE) else null
	if previous is WeakRef:
		var glue_prev: Variant = (previous as WeakRef).get_ref()
		if glue_prev != null and is_instance_valid(glue_prev) and glue_prev.host == target_host \
				and glue_prev.well_id == target_host.well_id and glue_prev.adapter == adapter:
			return glue_prev as RefCounted
	var glue = (load("res://scripts/ground/rpg_battle_defense_bridge.gd") as GDScript).new()
	glue.host = target_host
	glue.adapter = adapter
	glue._state_ref = weakref(s) if s != null and s is Object else null
	glue.well_id = target_host.well_id
	if options.has("player_key"):
		glue.player_key = StringName(String(options["player_key"]))
	if options.has("strict_managed"):
		glue.strict_managed = bool(options["strict_managed"])
	if options.has("report_attacks"):
		glue.report_attacks = bool(options["report_attacks"])
	if options.has("station_actor_key"):
		target_host.station_actor_key = StringName(String(options["station_actor_key"]))
	# 玩家实体显式绑定到责任人 player，其他舰船/商船/组织由适配器按持久 ID 隐式解析。
	if not glue.player_key.is_empty() and not String(glue.player_key).begins_with("__"):
		var defense: Variant = defense_of(s)
		if defense != null:
			adapter.bind_entity(s, glue.player_key, &"player", {"target_class": &"person", "well": glue.well_id})
	# 单一监听者：适配器监听 damage_recorded/combatant_died/advanced/layer_changed；host.defense_bridge 指向适配器本体。
	adapter.attach_host(s, target_host, {"listen_damage": true, "mirror_host_observers": true})
	target_host.defense_bridge = adapter
	target_host.damage_gate = Callable(glue, "_gate_damage")
	target_host.target_gate = Callable(glue, "_gate_target")
	target_host.set_meta(META_GLUE, weakref(glue))
	return glue as RefCounted


func state() -> Variant:
	return _state_ref.get_ref() if _state_ref != null else null


func detach() -> void:
	if host == null or not is_instance_valid(host):
		return
	if adapter != null and adapter is Object and is_instance_valid(adapter):
		adapter.detach_host(host)
	host.damage_gate = Callable()
	host.target_gate = Callable()
	if host.defense_bridge == adapter:
		host.defense_bridge = null
	if host.has_meta(META_GLUE):
		host.remove_meta(META_GLUE)


## 观察者进出后立即把宿主的 L0/observed 状态镜像到 RpgDefense.observers（enter_observer 在已是 L0 时不发 layer_changed）。
func sync_adapter_observers() -> void:
	if adapter == null or not (adapter is Object) or not is_instance_valid(adapter):
		return
	var s: Variant = state()
	if s == null or host == null or not is_instance_valid(host):
		return
	if adapter.has_method(&"_sync_host_observer"):
		adapter.call(&"_sync_host_observer", s, host, host.get_instance_id())


func _gate_damage(target: Object, source: Variant) -> bool:
	if target == null or not (source is Dictionary):
		return true
	var s: Variant = state()
	if s == null or adapter == null or defense_of(s) == null:
		return true
	var src := source as Dictionary
	var source_kind := StringName(src.get("source_kind", &""))
	if source_kind in [&"environment", &"unknown"]:
		return true
	var attacker_key := StringName(src.get("attacker_key", &""))
	var attacker_node: Variant = instance_from_id(int(src.get("attacker_id", 0)))
	if attacker_key.is_empty() and attacker_node is StationTurret:
		attacker_key = host.station_actor_key
	if attacker_key.is_empty():
		return true
	var target_key := _Scope.entity_id_of(target)
	if target_key.is_empty() and (target is StationTurret or target is Building):
		target_key = host.station_actor_key
	if target_key.is_empty() or target_key == attacker_key:
		return true
	var manual := attacker_key == player_key or bool(src.get("manual", false)) or (attacker_node is Ship and (attacker_node as Ship).use_player_pilot)
	var context := {"manual": manual, "fired_under": int(src.get("fired_under", -1))}
	if src.has("target_class"):
		context["target_class"] = src["target_class"]
	var verdict: Dictionary = adapter.judge_hit(s, attacker_key, target_key, well_id, context)
	if bool(verdict.get("block", false)):
		stats.blocked_damage = int(stats.blocked_damage) + 1
		stats.last_reason = String(verdict.get("reason", ""))
		return false
	return true


func _gate_target(attacker: Combatant, candidate: Combatant) -> bool:
	if candidate == null:
		return true
	var s: Variant = state()
	if s == null or adapter == null or defense_of(s) == null:
		return true
	# 站炮/未登记攻击者（巡逻舰等）沿用原阵营规则；已映射实体按交战许可过滤选敌。
	# 未显式给出 station_actor_key 时站体/炮台不纳入规则闸门（避免把 "<station>/<turret>" 实体键当成未知主体全部拒绝）。
	var attacker_key: StringName
	if attacker != null and not (attacker is StationTurret) and not (attacker is Building):
		attacker_key = _Scope.entity_id_of(attacker)
	else:
		attacker_key = host.station_actor_key
	if attacker_key.is_empty():
		return true
	var target_key := _Scope.entity_id_of(candidate)
	if target_key.is_empty() and (candidate is StationTurret or candidate is Building):
		target_key = host.station_actor_key
	if target_key.is_empty() or target_key == attacker_key:
		return true
	# 未登记进防务系统的单位（例如街机式巡逻桩）保持原有阵营选敌；只有双方都能解析为主体时才套用交战许可。
	if adapter.resolve(s, attacker_key).is_empty() or adapter.resolve(s, target_key).is_empty():
		return true
	var manual := attacker_key == player_key or (attacker is Ship and (attacker as Ship).use_player_pilot)
	var verdict: Dictionary = adapter.judge(s, "target", attacker_key, target_key, well_id, {"manual": manual})
	if not bool(verdict.get("allowed", true)):
		stats.blocked_targets = int(stats.blocked_targets) + 1
		stats.last_reason = String(verdict.get("reason", ""))
		return false
	return true
