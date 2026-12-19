extends RefCounted

const RELATIONS := ["直接控股","间接控制","参股"]
const LINE := preload("res://scene/ui/component/tablet/app/company_line.tscn")

static func add(host: Control, title: String, note: String, kind: String, stake: String,
		value: String, action: Callable) -> Button:
	var line := LINE.instantiate() as Button
	host.add_child(line)
	line.get_node("Cells/Identity/Title").text = title
	line.get_node("Cells/Identity/Note").text = note
	line.get_node("Cells/Identity/Note").visible = not note.is_empty()
	line.get_node("Cells/Kind").text = kind
	line.get_node("Cells/Stake").text = stake
	line.get_node("Cells/Value").text = value
	line.get_node("Cells/Value").visible = not value.is_empty()
	if action.is_valid():
		line.tooltip_text = "  ".join([title,note,kind,stake,value])
		line.pressed.connect(action)
	else:
		line.custom_minimum_size.y = 34
		line.disabled = true
		line.flat = true
		line.focus_mode = Control.FOCUS_NONE
		line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return line


static func portfolio(host: Control, graph: EquityGraph, rows: Array[Dictionary], open: Callable,
		preview: bool = false) -> void:
	var counts := [0,0,0]
	for entry in rows:
		counts[entry.kind] += 1
	var caption := "直接控股 %d  ·  间接控制 %d  ·  参股 %d" % counts
	add(host,caption,"","关系","直接持股","",Callable())
	for entry in rows.slice(0,3) if preview else rows:
		var kind: String = RELATIONS[entry.kind]
		if entry.direct == EquityGraph.TOTAL:
			kind = "全资"
		var note := ""
		if entry.kind == 1:
			var parts := PackedStringArray()
			for holder in entry.sources:
				parts.append("%s %.2f%%" % [graph.title(holder),entry.sources[holder]/100.0])
			note = "取得控制时 %.2f%%  ·  " % (entry.votes/100.0) + " + ".join(parts)
		add(host,graph.title(entry.id),note,kind,"%.2f%%" % (entry.direct/100.0),"",open.bind(entry.id))
