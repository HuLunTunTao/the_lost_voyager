class_name ReputationSheet
extends PanelContainer

const CARD := String("res://scene/ui/component/tablet/app/reputation_sheet.tscn")
var _state: UniverseState
var _subject: StringName

static func append_to(parent: Control, state: UniverseState, subject: StringName) -> ReputationSheet:
	var sheet := (load(CARD) as PackedScene).instantiate() as ReputationSheet
	parent.add_child(sheet)
	sheet.bind(state,subject)
	return sheet

func _ready() -> void:
	%Hand.item_selected.connect(func(_i: int) -> void: _render())
	%Hand.add_item("其他对象如何看待此方")
	%Hand.add_item("此方如何看待其他对象")

func bind(s: UniverseState, subject: StringName) -> void:
	_state = s
	_subject = subject
	_render()

func _render() -> void:
	if not _state: return
	var outward: bool = %Hand.selected==1
	for list: VBoxContainer in [%Ratings,%Events]:
		for child in list.get_children():
			list.remove_child(child)
			child.queue_free()
	var rows := _state.reputation.direction_rows(_subject,outward)
	%Empty.visible = rows.is_empty()
	for row in rows.slice(0,8):
		_pair(%Ratings,CivicReputation.actor_title(_state,row.party),"%+d" % row.score)
	var n := 0
	for rec in _state.reputation.events:
		if rec.observer!=_subject if outward else rec.subject!=_subject: continue
		var other: StringName = rec.subject if outward else rec.observer
		_pair(%Events,"%s  ·  %s" % [CivicReputation.actor_title(_state,other),rec.reason],
			"%+d  /  周期 %d" % [rec.delta,rec.cycle],String(rec.ref))
		n += 1
		if n>=6: break

func _pair(owner: VBoxContainer,left: String,right: String,ref := "") -> void:
	var line := HBoxContainer.new()
	owner.add_child(line)
	line.add_theme_constant_override("separation",12)
	var label := Label.new()
	label.text = left
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.tooltip_text = ref
	line.add_child(label)
	var value := Label.new()
	value.text = right
	value.add_theme_color_override("font_color",Color("#89dccc"))
	line.add_child(value)
