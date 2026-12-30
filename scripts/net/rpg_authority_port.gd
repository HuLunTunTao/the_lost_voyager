class_name RpgAuthorityPort
extends RefCounted

## 权威会话与具体世界之间的可插拔接口（duck typing；session 参数不标注类型，避免循环依赖）。
## 生产实现可包装 UniverseState/RpgDefense/WorldRuntime/BattleHost；测试/独立验收使用 RpgMemoryAuthorityPort。
## 所有返回 Dictionary 的方法都应是纯数据；port 不得读取或信任客户端传入的 operator 之外的命令身份，
## operator 一律由 RpgAuthoritySession 从 peer 绑定后传入。

## 返回 {well, ship, ships:[...], control_mode?, ...}；会话每 tick 与快照前调用以同步操作者位置/舰船。
func operator_context(_operator: StringName, _session: Variant) -> Dictionary:
	return {}

## 某操作者当前是否控制该舰（ShipCommand 权限）。
func controls_ship(operator: StringName, ship_id: StringName, session: Variant) -> bool:
	var ctx: Dictionary = operator_context(operator, session)
	if (ctx.get("ships", []) as Array).has(ship_id):
		return true
	return StringName(ctx.get("ship", &"")) == ship_id

## 业务命令权限复核（不校验版本/库存；提交前与 tick 落地前各检查一次）。
func command_permission(_operator: StringName, _command: Dictionary, _session: Variant) -> Dictionary:
	return {"ok": true, "code": "ok", "reason": ""}

## 原子校验并应用业务命令：权限、目标版本、资源、冲突都在此处复核。
## 返回 {ok, code, reason, result?, state?, events?: [{kind, well, payload}]}；失败时不得产生任何状态变更。
func command_apply(_operator: StringName, command: Dictionary, _session: Variant) -> Dictionary:
	return {"ok": false, "code": "unsupported_command", "reason": "未实现的业务命令：" + String(command.get("kind", ""))}

## 失败回执中附带的当前目标状态（当前版本/归属/库存等），让被拒客户端直接看到新状态。
func command_state(_operator: StringName, _command: Dictionary, _session: Variant) -> Dictionary:
	return {}

## 应用 ShipCommand 输入（由 peer 绑定得到 operator；only authority 调用）。
func apply_ship_input(_operator: StringName, ship_id: StringName, _input: Dictionary, tick: int, _session: Variant) -> Dictionary:
	return {"ok": true, "code": "ok", "reason": "", "result": {"ship": ship_id, "tick": tick}}

## 重连/首次绑定回调；返回 {control: "player"} 等。
func on_operator_online(_operator: StringName, _resume: bool, _session: Variant) -> Dictionary:
	return {"control": "player"}

## 断线回调：船必须保留在世界中（断线留船），返回托管控制方式（默认 autopilot_evacuate）。
func on_operator_offline(_operator: StringName, _reason: StringName, _session: Variant) -> Dictionary:
	return {"control": "autopilot_evacuate"}

## 世界步进（在提交本 tick 输入/命令之后调用）；返回需要广播的可靠事件 spec 列表
## [{kind, well, payload, targets?}]；也可直接调用 session.record_event。
func tick(_tick: int, _session: Variant) -> Array:
	return []

## 某井快照数据（只应包含本井附近内容）；返回 {ships:[...], objects?:[...], ...}。
func well_snapshot(_session: Variant, _well_id: StringName, _viewer: StringName) -> Dictionary:
	return {"ships": []}

## 房主会话快照导出/导入接口（与 RpgHostSessionSnapshot 对齐）：只返回纯数据，不含凭据。
## 默认端口无持久占用；世界/防务端口覆写本接口保存操作者/舰船占有与托管控制。
func export_state() -> Dictionary:
	return {"kind": "base", "data": {}}

func import_state(state: Dictionary) -> bool:
	return state is Dictionary and String(state.get("kind", "")) == "base" and state.get("data", null) is Dictionary and (state.data as Dictionary).is_empty()
