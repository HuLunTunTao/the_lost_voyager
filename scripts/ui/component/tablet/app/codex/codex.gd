class_name CodexPage
extends VBoxContainer

signal navigate(request: TabletOpenRequest)
var state: UniverseState
var service: KnowledgeService
var visuals: WellVisualService
var mode := "home"
var subject := ""
var category := ""
var query := ""
var filter_id := ""
var offset := 0
var within := ""
var tag := ""
var anchor := ""
var section_offset := 0
var _drawer := false
var _signature := ""
@onready var _facts: Label = %Facts
var _serial := 0
const ARCHIVE_ICON := preload("res://resource/ui/tablet/aviation_icons/codex.svg")
const TABLET_THEME := preload("res://resource/ui/tablet/orbit.tres")
const GROUP_ICONS := {
	"宇宙纪事":"01 / 档案", "星域与天体":"02 / 天文", "势力与人物":"03 / 社会",
	"舰船与物品":"04 / 装备", "舰长手册":"05 / 手册",
}
## 12px 设计尺寸。更大的字只用整数倍，避免把像素字栅格化到 17/22/26。
const PIXEL_EM := 12
const CARD_COLOR := Color("#102b38")
const ACCENT := Color("#89dfd0")
const META := Color("#a6c3c6")
@onready var body: VBoxContainer = %Body
@onready var scroll: ScrollContainer = %Scroll
@onready var search_box: LineEdit = %Search
@onready var image: FieldDiagram = %Media

func setup(s: UniverseState, shared: WellVisualService = null) -> void:
	state = s
	service = s.knowledge()
	visuals = shared

func _ready() -> void:
	%Organization.pressed.connect(func() -> void:
		navigate.emit(TabletOpenRequest.new(&"organization",&"link",subject)))
	if not visuals:
		visuals = WellVisualService.new()
		add_child(visuals)
		visuals.bind(state)
	var title := _label("资料分类",18,ACCENT)
	%Sidebar.add_child(title)
	for group: String in KnowledgeService.GROUPS:
		var button := Button.new()
		button.text = group
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.pressed.connect(_go.bind(group,"group"))
		%Sidebar.add_child(button)
	resized.connect(_layout)
	service.changed.connect(_changed)
	visibility_changed.connect(_visibility)
	%Saved.pressed.connect(_go.bind("","saved"))
	%Catalog.pressed.connect(func() -> void:
		if size.x < 960:
			_drawer = not _drawer
			_layout()
		else: _go("", "home"))
	%Star.pressed.connect(_toggle)
	search_box.text_changed.connect(_typing)
	search_box.text_submitted.connect(func(_t: String) -> void: _search_now())
	refresh()

func _layout() -> void:
	var grid := body.get_node_or_null("HomeGrid") as GridContainer
	if grid: grid.columns = 2 if size.x >= 960 else 1
	var wide := size.x >= 1320
	var info: VBoxContainer = %Info
	var parent: Control = %Aside if wide else %Columns
	if info.get_parent() != parent:
		info.reparent(parent,false)
		if not wide: parent.move_child(info,1)
	%Directory.visible = size.x >= 960 or _drawer
	%Aside.visible = wide and mode == "entry"
	info.visible = mode == "entry"

func capture_position() -> void:
	if mode != "entry": return
	anchor = ""
	section_offset = scroll.scroll_vertical
	for child in body.get_children():
		if child.has_meta("chapter"):
			var pos := int(child.global_position.y-scroll.global_position.y)+scroll.scroll_vertical
			if pos <= scroll.scroll_vertical:
				anchor = child.get_meta("chapter")
				section_offset = scroll.scroll_vertical-pos

func restore_position(expected: String, target: String, delta: int) -> void:
	if not is_inside_tree() or expected != subject or mode != "entry": return
	for child in body.get_children():
		if child.get_meta("chapter","") == target and not target.is_empty():
			scroll.scroll_vertical = int(child.global_position.y-scroll.global_position.y)+scroll.scroll_vertical+delta
			return
	scroll.scroll_vertical = delta if target.is_empty() else 0

func _chapter(id: String,title: String) -> void:
	var heading := _text(title)
	heading.set_meta("chapter",id)
	heading.add_theme_font_size_override("font_size",_pixel_em(26))
	var action := LinkButton.new()
	action.text = title
	action.pressed.connect(restore_position.bind(subject,id,0))
	%Contents.add_child(action)

func _toggle() -> void:
	service.toggle(subject)
	refresh()

func _unhandled_key_input(event: InputEvent) -> void:
	if is_visible_in_tree() and search_box.has_focus() and event.is_action_pressed("ui_cancel"):
		if not search_box.has_ime_text(): search_box.release_focus()
		get_viewport().set_input_as_handled()

func _typing(_t: String) -> void:
	_serial += 1
	var serial := _serial
	await get_tree().create_timer(0.15,true,false,true).timeout
	if serial == _serial and is_visible_in_tree(): _search_now()

func _search_now() -> void:
	if search_box.has_ime_text(): return
	var q := search_box.text.strip_edges()
	if mode != "search":
		if not q.is_empty(): _go(q,"search")
		else: _go("","home")
	else:
		query = q
		offset = 0
		refresh()

func _go(key: String, page := "entry", filter := "") -> void:
	if page not in ["home","search","group","saved"] and not service.can_open(key): return
	var req := TabletOpenRequest.new(&"codex",&"link",key)
	req.page = StringName(page)
	req.filter_id = StringName(filter)
	navigate.emit(req)

func apply_request(req: TabletOpenRequest) -> void:
	if req.page in [&"search",&"group",&"home",&"saved"]:
		mode = String(req.page)
		query = req.subject if mode == "search" else ""
		category = req.subject if mode == "group" else ""
		subject = ""
	else:
		mode = "entry"
		subject = service.resolve(req.subject)
		service.remember(subject)
		query = ""
	_drawer = false
	anchor = String(req.page) if mode == "entry" and req.page not in [&"entry",&""] else ""
	if not req.filter_id.is_empty(): anchor = "bodies"
	section_offset = 0
	filter_id = String(req.filter_id)
	offset = 0
	within = ""
	tag = ""
	if is_node_ready():
		search_box.text = query
		refresh()
		restore_position.call_deferred(subject,anchor,0)

func _visibility() -> void:
	if not is_visible_in_tree():
		image.release_preview()
	elif is_node_ready(): refresh()

func _media(r: Dictionary) -> void:
	if not is_visible_in_tree(): return
	image.visible = r.kind in ["well","star","planet","station","gate","commodity","ship","weapon"]
	if image.visible: image.configure(state,r.key,visuals)

func _pixel_em(requested: int) -> int:
	var steps := maxi(1, int(round(float(requested) / float(PIXEL_EM))))
	return steps * PIXEL_EM

func _label(value: String, font_size: int, tint := Color("#ebeedf")) -> Label:
	var label := Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.text = value
	label.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	label.add_theme_font_size_override("font_size",_pixel_em(font_size))
	label.add_theme_color_override("font_color",tint)
	return label

func _text(value: String) -> Label:
	var label := _label(value,22)
	body.add_child(label)
	return label

func _panel(host: Node, hero := false) -> VBoxContainer:
	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#153646") if hero else CARD_COLOR
	style.border_color = Color("#5aaba7") if hero else Color("#2b5461")
	style.set_border_width_all(1)
	style.border_width_left = 4 if hero else 2
	style.set_corner_radius_all(9)
	for side in [SIDE_LEFT,SIDE_TOP,SIDE_RIGHT,SIDE_BOTTOM]:
		style.set_content_margin(side,18.0 if hero else 13.0)
	panel.add_theme_stylebox_override("panel",style)
	host.add_child(panel)
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation",8)
	panel.add_child(stack)
	return stack

func _header(kicker: String, title: String, lead := "") -> void:
	var card := _panel(%Heading,true)
	var banner := HBoxContainer.new()
	banner.add_theme_constant_override("separation",16)
	card.add_child(banner)
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation",8)
	stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	banner.add_child(stack)
	stack.add_child(_label(kicker,17,ACCENT))
	stack.add_child(_label(title,36))
	if not lead.is_empty(): stack.add_child(_label(lead,20,META))
	if mode == "home" or mode == "saved":
		var mark := TextureRect.new()
		mark.texture = ARCHIVE_ICON
		mark.custom_minimum_size = Vector2(96,74)
		mark.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		mark.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
		banner.add_child(mark)

func _cover(key: String, host: Node, show_kind := true) -> void:
	if not service.can_open(key): return
	var parts := KnowledgeRef.parse(key)
	var row := Button.new()
	row.name = "Card_%s" % key.sha256_text().left(18)
	row.custom_minimum_size.y = 35
	row.tooltip_text = service.label(key)
	row.accessibility_name = row.tooltip_text
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color("#102833")
	normal.border_color = Color("#28434d")
	normal.border_width_bottom = 1
	row.add_theme_stylebox_override("normal",normal)
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = Color("#214655")
	row.add_theme_stylebox_override("hover",hover)
	row.add_theme_stylebox_override("pressed",hover)
	host.add_child(row)
	var inset := MarginContainer.new()
	inset.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(inset)
	inset.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	inset.add_theme_constant_override("margin_left",12)
	inset.add_theme_constant_override("margin_right",12)
	var columns := HBoxContainer.new()
	columns.mouse_filter = Control.MOUSE_FILTER_IGNORE
	columns.add_theme_constant_override("separation",14)
	inset.add_child(columns)
	var title := Label.new()
	title.name = "Title"
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title.text = service.label(key)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	columns.add_child(title)
	var meta := PackedStringArray()
	if parts.size() == 3:
		meta.append(service.label(KnowledgeRef.key("well",parts[1])))
	if show_kind:
		meta.append(String(KnowledgeService.LABELS.get(parts[0],"资料")))
	if not meta.is_empty():
		var detail := Label.new()
		detail.name = "Metadata"
		detail.mouse_filter = Control.MOUSE_FILTER_IGNORE
		detail.text = "  ·  ".join(meta)
		detail.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		detail.size_flags_stretch_ratio = 0.55
		detail.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		detail.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		detail.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		detail.add_theme_font_size_override("font_size",_pixel_em(17))
		detail.add_theme_color_override("font_color",META)
		columns.add_child(detail)
		row.tooltip_text += " · "+" · ".join(meta)
		row.accessibility_description = " · ".join(meta)
	row.pressed.connect(_go.bind(key))

func _sections(title: String, keys: Array, empty := "") -> void:
	_text(title).add_theme_color_override("font_color",ACCENT)
	var visible_keys := keys.filter(func(k: String) -> bool: return service.can_open(k))
	if visible_keys.is_empty():
		_panel(body).add_child(_label(empty,20,META))
	for key: String in visible_keys: _cover(key,body)

func _action(title: String,cb: Callable) -> LinkButton:
	var link := LinkButton.new()
	link.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	link.underline = LinkButton.UNDERLINE_MODE_ON_HOVER
	link.text = title
	link.pressed.connect(cb)
	body.add_child(link)
	return link

## 词条上的层级各自跳转：知识库回首页，分组看全类，类型只看这一类。
func _trail(group: String, kind: String) -> void:
	var row := HBoxContainer.new()
	row.name = "Trail"
	row.add_theme_constant_override("separation", 0)
	body.add_child(row)
	_crumb(row, "知识库", _go.bind("", "home"))
	_mark(row, " 〉 ")
	_crumb(row, group, _go.bind(group, "group"))
	_mark(row, " 〉 ")
	_crumb(row, str(KnowledgeService.LABELS[kind]), _go.bind(group, "group", kind))

func _crumb(row: Node, title: String, cb: Callable) -> void:
	var link := LinkButton.new()
	link.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	link.underline = LinkButton.UNDERLINE_MODE_ON_HOVER
	link.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	link.text = title
	link.pressed.connect(cb)
	row.add_child(link)

func _mark(row: Node, text: String) -> void:
	var mark := Label.new()
	mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mark.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	mark.text = text
	mark.add_theme_color_override("font_color", META)
	row.add_child(mark)

func _link(key: String,caption := "") -> void:
	if not service.can_open(key): return
	var link := _action(service.label(key) if caption.is_empty() else caption,_go.bind(key))
	link.name = "Entry_%s_%s" % [key.sha256_text().left(18),caption.sha256_text().left(8)]

func _paragraph(content: String) -> void:
	var rich := RichTextLabel.new()
	rich.fit_content = true
	rich.scroll_active = false
	rich.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	rich.add_theme_font_size_override("normal_font_size", PIXEL_EM * 2)
	rich.add_theme_constant_override("line_separation", 14)
	rich.meta_underlined = false
	_panel(body).add_child(rich)
	var re := RegEx.new()
	re.compile("\\[\\[([^|\\]]+)(?:\\|([^\\]]+))?\\]\\]")
	var start := 0
	var linked := []
	for hit in re.search_all(content):
		var k := hit.get_string(1)
		rich.add_text(content.substr(start,hit.get_start()-start))
		if service.can_open(k):
			rich.push_meta(k,RichTextLabel.META_UNDERLINE_ON_HOVER)
			rich.push_color(Color("#A4DCD9"))
			rich.add_text(hit.get_string(2) if not hit.get_string(2).is_empty() else service.label(k))
			rich.pop()
			rich.pop()
			if k not in linked: linked.append(k)
		start = hit.get_end()
	rich.add_text(content.substr(start))
	rich.meta_clicked.connect(func(k: Variant) -> void: _go(str(k)))
	for k: String in linked: _link(k,"文中链接 · "+service.label(k))

func _fact_text(facts: Dictionary) -> String:
	var out := PackedStringArray()
	for field in facts: out.append("%s　%s" % [field,facts[field]])
	return "\n".join(out)

func _changed() -> void:
	if not is_visible_in_tree(): return
	if mode == "entry":
		var r := service.entry(subject)
		if not r.is_empty() and _signature == _stable(r) and is_instance_valid(_facts):
			_set_facts(r.facts)
			_media(r)
			return
	var y := scroll.scroll_vertical
	refresh()
	scroll.set_deferred("scroll_vertical",y)

func _set_facts(facts: Dictionary) -> void:
	%FactCard.visible = not facts.is_empty()
	_facts.text = "档案参数\n\n"+_fact_text(facts) if not facts.is_empty() else ""

func _stable(r: Dictionary) -> String:
	return str([r.title,r.summary,r.sections,r.links])

func refresh() -> void:
	if not is_node_ready() or not body: return
	_layout()
	for child in %Contents.get_children():
		%Contents.remove_child(child)
		child.queue_free()
	_set_facts({})
	if mode != "entry": image.hide()
	if mode != "entry": image.release_preview()
	if mode == "search" and search_box.text != query: search_box.text = query
	for host in [body,%Heading]:
		for child in host.get_children():
			host.remove_child(child)
			child.queue_free()
	%Saved.set_pressed_no_signal(mode == "saved")
	%Organization.visible = mode == "entry" and OrganizationAccess.supports(state,subject)
	%Star.visible = mode == "entry" and service.can_open(subject)
	match mode:
		"entry":
			var r := service.entry(subject)
			if r.is_empty():
				image.hide()
				image.release_preview()
				_header("航行资料 / 不可用","该条目已不可用","此实体已撤销或不再公开。")
				return
			_signature = _stable(r)
			%Star.text = "取消收藏" if service.favorites.has(subject) else "加入收藏"
			_header("航行档案 / "+str(KnowledgeService.LABELS[r.kind]),r.title,r.summary)
			for group: String in KnowledgeService.GROUPS:
				if r.kind in KnowledgeService.GROUPS[group]:
					_trail(group, r.kind)
					break
			_set_facts(r.facts)
			_media(r)
			for sec: Dictionary in r.sections:
				_chapter(sec.id,sec.title)
				_paragraph(sec.body)
			if not r.links.is_empty(): _chapter("bodies","天体与设施" if not filter_id.is_empty() else "相关资料")
			for name_key: String in r.links:
				var k: String = r.links[name_key]
				if not filter_id.is_empty() and k.get_slice("/",0) != filter_id: continue
				_link(k,name_key.get_slice("|",0)+" · "+service.label(k))
		"search","group":
			_header("资料索引",category if mode == "group" else "搜索结果",query)
			var kinds: Array = KnowledgeService.GROUPS.get(category,[]) if mode == "group" else []
			if mode == "group":
				_make_filters(kinds)
				if filter_id in kinds: kinds = [filter_id]
			var hits := service.search(query,kinds,offset,41,within,tag)
			if hits.is_empty(): _panel(body).add_child(_label("没有符合条件的公开资料",20,META))
			var list := VBoxContainer.new()
			list.add_theme_constant_override("separation",2)
			body.add_child(list)
			var display_kinds := {}
			for k: String in hits.slice(0,40): display_kinds[k.get_slice("/",0)] = true
			for k: String in hits.slice(0,40):
				_cover(k,list,kinds.size()!=1 and display_kinds.size()>1)
			if offset > 0: _action("上一页",_page.bind(-40))
			if hits.size() > 40: _action("下一页",_page.bind(40))
		"saved":
			_header("船长书签","收藏夹","在资料页选择「加入收藏」，即可从此页返回。")
			_sections("已收藏资料",service.favorites,"还没有可查阅的收藏。")
		_:
			_header("VOYAGER / FIELD ARCHIVE","舰载知识库","查阅航线、天体、货物和航行手册。随当前航行更新，无需联网。")
			var row := GridContainer.new()
			row.name = "HomeGrid"
			row.columns = 2 if size.x >= 960 else 1
			row.add_theme_constant_override("h_separation",12)
			row.add_theme_constant_override("v_separation",12)
			body.add_child(row)
			for group: String in KnowledgeService.GROUPS:
				var stack := _panel(row)
				(stack.get_parent() as Control).size_flags_horizontal = Control.SIZE_EXPAND_FILL
				stack.add_child(_label(GROUP_ICONS[group],16,ACCENT))
				var open := Button.new()
				open.text = group
				open.alignment = HORIZONTAL_ALIGNMENT_LEFT
				open.pressed.connect(_go.bind(group,"group"))
				stack.add_child(open)
			_sections("当前航程",[KnowledgeRef.key("well",state.current_well_id),KnowledgeRef.key("ship",state.active_ship_id),KnowledgeRef.key("station",state.docked_station_id)])
			_sections("最近阅读" if not service.recent.is_empty() else "从这里开始",service.recent.slice(0,4) if not service.recent.is_empty() else ["lore/port_life","mechanic/jump","mechanic/trade"])

func _filter(selected: int, box: OptionButton, field: String) -> void:
	var value := str(box.get_item_metadata(selected))
	match field:
		"kind": filter_id = value
		"well": within = value
		"tag": tag = value
	offset = 0
	refresh()

func _options(title: String,field: String,names: Dictionary,selected: String) -> void:
	var box := OptionButton.new()
	box.theme = TABLET_THEME
	box.get_popup().theme = TABLET_THEME
	box.get_popup().max_size = Vector2i(0,480)
	box.add_item(title+" · 全部")
	box.set_item_metadata(0,"")
	for id: String in names:
		box.add_item(names[id])
		box.set_item_metadata(box.item_count-1,id)
		if id == selected: box.select(box.item_count-1)
	box.item_selected.connect(_filter.bind(box,field))
	body.add_child(box)

func _make_filters(kinds: Array) -> void:
	var names := {}
	for k: String in kinds: names[k] = KnowledgeService.LABELS[k]
	_options("类型","kind",names,filter_id)
	if category == "星域与天体":
		names = {}
		for w: GravityWellDef in state.wells.values(): names[String(w.well_id)] = w.display_name
		_options("所属井","well",names,within)
	if category == "舰船与物品":
		names = {}
		for k: String in service.tags():
			names[k] = {"energy":"能源","mineral":"矿产","tech":"科技","luxury":"消费品"}.get(k,k)
		_options("商品分类","tag",names,tag)

func _page(step: int) -> void:
	offset = maxi(0,offset+step)
	refresh()
	scroll.set_deferred("scroll_vertical",0)
