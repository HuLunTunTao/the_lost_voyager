extends RefCounted

## 目录只处理匹配、稳定排序和结果行焦点；是否可配送 / 区域选择效果由页面决定。
var matches: Array[GravityWellDef] = []
var total := 0
var unavailable := 0
var filtered := false

func _init(wells: Dictionary, anchor: GravityWellDef, query: String, eligible := Callable()) -> void:
	var words := query.strip_edges().to_lower().split(" ",false)
	filtered = not words.is_empty()
	for well: GravityWellDef in wells.values():
		if not well: continue
		total += 1
		if filtered and not _matches_words(well,words): continue
		if eligible.is_valid() and not eligible.call(well.well_id):
			unavailable += 1
			continue
		matches.append(well)
	matches.sort_custom(func(a: GravityWellDef,b: GravityWellDef) -> bool:
		var left := rank(a,anchor)
		var right := rank(b,anchor)
		if left != right: return left < right
		if a.display_name != b.display_name: return a.display_name < b.display_name
		return String(a.well_id) < String(b.well_id))

static func rank(well: GravityWellDef, anchor: GravityWellDef) -> int:
	if anchor:
		if well.well_id==anchor.well_id: return 0
		if well.well_id in anchor.connected_wells: return 1
	return 2

static func _matches_words(well: GravityWellDef, words: PackedStringArray) -> bool:
	var titles := PackedStringArray([well.display_name,String(well.well_id)])
	for station in well.stations:
		titles.append(station.display_name)
		titles.append(String(station.station_id))
	var haystack := " ".join(titles).to_lower()
	for word in words:
		if not haystack.contains(word): return false
	return true

static func clear_rows(rows: VBoxContainer) -> StringName:
	var focused := rows.get_viewport().gui_get_focus_owner()
	var id: StringName = focused.get_meta("well_id",&"") if focused and rows.is_ancestor_of(focused) else &""
	for child in rows.get_children():
		rows.remove_child(child)
		child.queue_free()
	return id

static func add_choice(rows: VBoxContainer, button: Button, id: StringName, selected: StringName, focused: StringName, choose: Callable) -> void:
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button.set_meta("well_id",id)
	if id==selected: button.theme_type_variation = &"Active"
	rows.add_child(button)
	button.pressed.connect(choose.bind(id))
	if id==focused: button.grab_focus()

static func focus_after_turn(rows: VBoxContainer, search: LineEdit, prev: Button, next: Button) -> void:
	var focus := rows.get_viewport().gui_get_focus_owner()
	if (focus==prev and prev.disabled) or (focus==next and next.disabled) or not focus:
		if rows.get_child_count() and rows.get_child(0) is Button: rows.get_child(0).grab_focus()
		else: search.grab_focus()
