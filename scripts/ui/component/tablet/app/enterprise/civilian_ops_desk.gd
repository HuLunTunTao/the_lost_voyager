class_name CivilianOpsDesk
extends PanelContainer

const SCENE := "res://scene/ui/component/tablet/app/enterprise/civilian_ops_desk.tscn"
var _state: UniverseState
var _company: StringName

static func mount(view: Control,s: UniverseState,company: StringName) -> CivilianOpsDesk:
	var card := (load(SCENE) as PackedScene).instantiate() as CivilianOpsDesk
	view.add_child(card)
	card.bind(s,company)
	return card

func _ready() -> void:
	%Ship.item_selected.connect(func(_i: int) -> void: _chosen())
	%Task.item_selected.connect(func(_i: int) -> void: _chosen())
	%Assign.pressed.connect(_assign)
	%Accelerate.pressed.connect(_accelerate)

func _selection(node: OptionButton) -> StringName:
	return StringName(node.get_item_metadata(node.selected)) if node.selected>=0 else &""

func bind(s: UniverseState,company: StringName) -> void:
	_state = s
	_company = company
	%Ship.clear()
	%Task.clear()
	for ship in s.enterprise.assets(s,company):
		%Ship.add_item(ship.title)
		%Ship.set_item_metadata(%Ship.item_count-1,ship.id)
	for id in CivilianOperations.TASKS:
		var task: Dictionary = CivilianOperations.TASKS[id]
		var station := s.get_station(task.station)
		var well := s.get_well(task.well)
		if not station and not (id==CivilianOperations.FIELD_TASK and well): continue
		var caption := station.display_name if station else well.display_name+"（无站）"
		var state := s.civil_ops.incidents.get(id,{}) as Dictionary
		var status := " · 可重新值守" if state.get("resolved",false) and s.civil_ops.available(s,id) else (
			" · 已验收" if state.get("resolved",false) else (" · 已派遣" if not state.is_empty() else ""))
		%Task.add_item(String(task.label)+" · "+caption+status)
		%Task.set_item_metadata(%Task.item_count-1,id)
	%Log.text = ""
	for job: CivilianJob in s.civil_ops.jobs.values():
		if job.company!=company or job.phase!=CivilianJob.Phase.LOST: continue
		%Log.text += ("\n" if not %Log.text.is_empty() else "")+String(job.ship)+" · "+job.outcome
	%Log.visible = not %Log.text.is_empty()
	_chosen()

func _chosen() -> void:
	if not _state: return
	var ship_id := _selection(%Ship)
	var task := _selection(%Task)
	var job := _state.civil_ops.jobs.get(ship_id) as CivilianJob
	var ship := _state.economy.fleet.ships.get(ship_id) as ConvoyState
	var info: Dictionary = CivilianOperations.TASKS.get(task,{})
	%Manage.visible = ship!=null
	%Assign.disabled = not ship or task==&"" or _state.civil_ops.excluded(ship_id) 		or not _state.civil_ops.available(_state,task) or ship.phase!=ConvoyState.Phase.DOCKED or ship.waiting_repair
	%Details.text = "需一艘正在停靠且可用的本组织货船。"
	%Progress.visible = job!=null and _state.civil_ops.excluded(ship_id)
	%Accelerate.visible = job!=null and job.phase==CivilianJob.Phase.RECOVERING
	if job:
		var home := _state.get_station(job.home)
		%Details.text = "%s · 船况 %d%% · %s" % [job.label(),job.condition,home.display_name if home else "无可接收母港"]
		%Next.text = job.outcome if job.phase==CivilianJob.Phase.COMPLETE else "第 %d 周期复核/完成 · %s" % [job.due,job.outcome]
		%Progress.value = job.condition
		%Accelerate.disabled = _state.docked_station_id!=job.home or job.expedited 			or _state.cargo_qty(CivilianSupply.COMPONENT)<CivilianOperations.EXPEDITE_PARTS 			or job.due<=_state.clock.cycle+CivilianOperations.EXPEDITE_CYCLES
	else:
		var levels := ["无站监测；完成后返航，不需要目的泊位","常规","有受损风险","空间天气会使船受损或永久报废"]
		%Next.text = "任务风险：" + levels[int(info.get("severity",0))]
	%Accelerate.tooltip_text = "本人在修复泊位时，消耗货舱 2 组民用船舶零件，把剩余修复缩短至最多 3 周期。"

func _assign() -> void:
	# 业务信号会让上层企业页重新绑定；反馈同时写到任务状态供新视图显示。
	var result := _state.civil_ops.start(_state,"player",_company,_selection(%Ship),_selection(%Task))
	%Feedback.text = result.reason

func _accelerate() -> void:
	var result := _state.civil_ops.expedite(_state,"player",_company,_selection(%Ship))
	%Feedback.text = result.reason
