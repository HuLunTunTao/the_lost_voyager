class_name SocialPanel
extends SpaceNetPage

signal knowledge_requested(key: String, filter: String)
signal finance_requested(company: StringName, show_graph: bool)

const PAGE_SIZE := 8
const SEARCH_BUDGET_USEC := 1500
var _posts: Array[Dictionary] = []
var _generation := 0
var _max_batch_usec := 0
var _matches: Array[Dictionary] = []
var _page_index := 0
const NEWS_CARD := preload("res://scene/ui/component/news_card.tscn")
const NEWS_ACTION := preload("res://scene/ui/component/news_action.tscn")
var _first_news: Dictionary = {}
var _mode: StringName = &"news"
var _person_id := ""
var _person_origin: StringName = &"news"
## 人物档案内当前展开的信誉案件编号；用于从历史法规返回同一案情。
var open_case_id := -1
var _return_query := ""
var _return_page := 0
var _return_scroll := 0
var _dossier_refresh_queued := false
var _people_rows: Array[Dictionary] = []
@onready var _search_box: LineEdit = %Query
@onready var _previous: Button = %Previous
@onready var _next: Button = %Next
@onready var _count: Label = %Count
@onready var _update: Button = %Update
@onready var _people: Button = %People
@onready var _dossier: PersonDossier = %Dossier

func _ready() -> void:
	_search_box.text_changed.connect(_cancel_search)
	_search_box.text_submitted.connect(func(_text: String) -> void:
		%Debounce.stop()
		_filter()
	)
	%Debounce.timeout.connect(_filter)
	_previous.pressed.connect(_turn.bind(-1))
	_next.pressed.connect(_turn.bind(1))
	_update.pressed.connect(_latest)
	_people.pressed.connect(_toggle_people)
	_dossier.back_requested.connect(_close_person)
	_dossier.case_changed.connect(_on_case_changed)
	_update.grab_focus()
	state.news_changed.connect(_on_news, CONNECT_DEFERRED)
	state.market_changed.connect(_queue_dossier_refresh)
	state.well_changed.connect(_on_well_changed)
	_latest()

func _on_news() -> void:
	if not is_visible_in_tree() or _mode != &"news" or is_same(_first_news, state.news_feed[0]):
		return
	# 阅读历史消息时保留原来的位置，不把新帖强插在焦点之前。
	if _page_index > 0 or scroller.scroll_vertical > 0 or not _search_box.text.is_empty():
		_update.text = "有新动态 · 查看"
	else:
		_latest()

func _on_well_changed(_well_id: StringName, _flags: int) -> void:
	_queue_dossier_refresh()

func _queue_dossier_refresh() -> void:
	if _mode != &"person" or not is_visible_in_tree() or _dossier_refresh_queued:
		return
	_dossier_refresh_queued = true
	_refresh_open_dossier.call_deferred()

func _refresh_open_dossier() -> void:
	_dossier_refresh_queued = false
	if _mode == &"person" and is_visible_in_tree() and not _person_id.is_empty():
		_dossier.bind(state, _person_id, true, true)

func _latest() -> void:
	_update.text = "回到最新"
	_posts = state.news_feed.duplicate()
	_first_news = _posts[0]
	_filter()

func _cancel_search(_text: String) -> void:
	_generation += 1
	%Debounce.start()
	_count.text = "等待搜索…"
	_previous.disabled = true
	_next.disabled = true

func restore_search(index: int, scroll: int = -1) -> void:
	var mode := _mode
	await _filter()
	if not is_visible_in_tree() or _mode != mode:
		return
	_turn(index)
	if scroll >= 0:
		scroller.set_deferred("scroll_vertical", scroll)

func _filter() -> void:
	if _mode == &"people":
		_filter_people()
		return
	if _mode == &"person":
		return
	_generation += 1
	var generation := _generation
	var query := _search_box.text.strip_edges()
	_max_batch_usec = 0
	if query.is_empty():
		_matches = _posts
	else:
		_count.text = "搜索中…"
		_previous.disabled = true
		_next.disabled = true
		var found: Array[Dictionary] = []
		var started := Time.get_ticks_usec()
		for post in _posts:
			var company: StringName = post.get("company", &"")
			var text := "%s %s %s %s %s %s" % [post.tag, post.title, post.detail, post.get("comment", ""),
				state.equity.title(company), StockExchange.SYMBOL.get(company, "")]
			if text.containsn(query):
				found.append(post)
			var elapsed := Time.get_ticks_usec() - started
			if elapsed >= SEARCH_BUDGET_USEC:
				_max_batch_usec = maxi(_max_batch_usec, elapsed)
				# 只发布完整结果。换页、切应用或输入新关键词时废弃旧任务。
				await get_tree().process_frame
				if not is_inside_tree() or is_queued_for_deletion() or generation != _generation:
					return
				started = Time.get_ticks_usec()
		_max_batch_usec = maxi(_max_batch_usec, Time.get_ticks_usec() - started)
		_matches = found
	_page_index = 0
	_turn(0)

func _turn(step: int) -> void:
	if _mode == &"person":
		return
	if _mode == &"people":
		_turn_people(step)
		return
	var pages := maxi(1, ceili(float(_matches.size()) / PAGE_SIZE))
	_page_index = clampi(_page_index + step, 0, pages - 1)
	_previous.disabled = _page_index == 0
	_next.disabled = _page_index == pages - 1
	_count.text = "%d / %d  ·  %d 条" % [_page_index + 1, pages, _matches.size()]
	_clear()
	scroller.scroll_vertical = 0
	%Empty.visible = _matches.is_empty()
	var start := _page_index * PAGE_SIZE
	for post in _matches.slice(start, start + PAGE_SIZE):
		var card := NEWS_CARD.instantiate()
		page.add_child(card)
		var date := ""
		if post.has("cycle"):
			date = GameCalendar.short_label(int(post.cycle)) + "   /   "
		card.get_node("%Headline").text = "%s%s   /   %s" % [date, post.tag, post.title]
		card.get_node("%Content").text = post.detail
		card.get_node("%Reply").visible = post.has("comment")
		card.get_node("%Reply").text = post.get("comment", "")
		var links := card.get_node("%Links") as HBoxContainer
		links.visible = post.has("company") and state.equity.visible(post.company)
		if links.visible:
			var key := OrganizationAccess.key(state,post.company)
			if not key.is_empty() and knowledge_requested.has_connections():
				var detail := NEWS_ACTION.instantiate() as Button
				detail.text = state.equity.title(post.company)
				detail.pressed.connect(knowledge_requested.emit.bind(key,""))
				links.add_child(detail)
			_action(links, "股权图", post.company, true)
			for id in StockExchange.BASE:
				if post.company == id or state.equity.exposure(post.company).weights.has(id):
					_action(links, StockExchange.SYMBOL[id] + " 行情 →", id, false)

func _action(links: Container, title: String, id: StringName, show_graph: bool) -> void:
	var button := NEWS_ACTION.instantiate() as Button
	button.text = title
	button.pressed.connect(_link.bind(id, show_graph))
	links.add_child(button)

func _link(id: StringName, show_graph: bool) -> void:
	finance_requested.emit(id, show_graph)

func _set_query(text: String) -> void:
	_search_box.set_block_signals(true)
	_search_box.text = text
	_search_box.set_block_signals(false)


func _toggle_people() -> void:
	if _mode == &"person":
		_close_person()
	elif _mode == &"people":
		_show_news()
	else:
		_show_people()


func _show_news(preserve: bool = false) -> void:
	_mode = &"news"
	_person_id = ""
	open_case_id = -1
	_dossier.hide()
	$Header.show()
	scroller.show()
	%Empty.show()
	%Empty.text = "没有匹配的动态，试试公司名称或股票代码。"
	%Headline.text = "星际社交圈   /   实时热搜"
	_people.text = "人物"
	_update.show()
	_search_box.placeholder_text = "搜标题、评论、公司或代码"
	%Debounce.stop()
	if preserve:
		_set_query(_return_query)
		restore_search(_return_page, _return_scroll)
	else:
		_set_query("")
		_latest()
	_people.grab_focus()


func _show_people(preserve: bool = false) -> void:
	_mode = &"people"
	_person_id = ""
	open_case_id = -1
	_dossier.hide()
	$Header.show()
	scroller.show()
	%Empty.show()
	%Headline.text = "星际社交圈   /   人物"
	_people.text = "返回动态"
	_update.hide()
	_search_box.placeholder_text = "搜人物、职务或单位"
	%Debounce.stop()
	_set_query(_return_query if preserve else "")
	_filter_people()
	if preserve:
		_turn_people(_return_page)
		scroller.set_deferred("scroll_vertical", _return_scroll)
	_people.grab_focus()


func open_person(id: String) -> void:
	if not PersonDirectory.visible_person(state,id):
		return
	if _mode != &"person":
		_person_origin = &"people" if _mode == &"people" else &"news"
		_return_query = _search_box.text
		_return_page = _page_index
		_return_scroll = scroller.scroll_vertical
	_mode = &"person"
	if _person_id != id:
		open_case_id = -1
		_dossier.open_case_id = -1
	_person_id = id
	%Debounce.stop()
	$Header.hide()
	%Empty.hide()
	scroller.hide()
	_dossier.show()
	_dossier.bind(state, id, true)
	if open_case_id > 0:
		_dossier.restore_open_case(open_case_id)
	_dossier.focus_back()


func _on_case_changed(case_id: int) -> void:
	open_case_id = case_id


func _close_person() -> void:
	if _mode != &"person":
		return
	_dossier.hide()
	_person_id = ""
	open_case_id = -1
	_dossier.open_case_id = -1
	if _person_origin == &"people":
		_show_people(true)
	else:
		_show_news(true)


func _filter_people() -> void:
	_generation += 1
	var query := _search_box.text.strip_edges()
	var found: Array[Dictionary] = []
	for p: PersonState in state.people.values():
		if not PersonDirectory.visible_person(state,p.id):
			continue
		var posting := PersonProfile.posting(state, p)
		var text := "%s %s %s %s %s" % [p.title, p.id, posting.job, posting.employer, posting.area]
		if query.is_empty() or text.containsn(query):
			found.append({"id": p.id, "person": p, "posting": posting})
	found.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var pa: PersonState = a.person
		var pb: PersonState = b.person
		if (pa.id == "player") != (pb.id == "player"):
			return pa.id == "player"
		if pa.title != pb.title:
			return pa.title < pb.title
		return pa.id < pb.id)
	_people_rows = found
	_page_index = 0
	_turn_people(0)


func _turn_people(step: int) -> void:
	var pages := maxi(1, ceili(float(_people_rows.size()) / PAGE_SIZE))
	_page_index = clampi(_page_index + step, 0, pages - 1)
	_previous.disabled = _page_index == 0
	_next.disabled = _page_index == pages - 1
	_count.text = "%d / %d  ·  %d 人" % [_page_index + 1, pages, _people_rows.size()]
	_clear()
	scroller.scroll_vertical = 0
	%Empty.visible = _people_rows.is_empty()
	%Empty.text = "没有匹配的人物，试试姓名、职务或单位。"
	var start := _page_index * PAGE_SIZE
	for raw in _people_rows.slice(start, start + PAGE_SIZE):
		_people_card(raw)


func _people_card(raw: Dictionary) -> void:
	var person: PersonState = raw.person
	var card := PanelContainer.new()
	card.name = "Person_" + person.id.validate_node_name()
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#122631")
	style.border_color = Color("#335462")
	style.border_width_left = 3
	style.set_content_margin_all(12.0)
	card.add_theme_stylebox_override("panel", style)
	page.add_child(card)
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 12)
	card.add_child(line)
	var copy := VBoxContainer.new()
	copy.size_flags_horizontal = SIZE_EXPAND_FILL
	copy.add_theme_constant_override("separation", 4)
	line.add_child(copy)
	var title := Label.new()
	title.name = "Title"
	title.text = "%s   /   %s" % [person.title, person.id]
	title.add_theme_font_size_override("font_size", 24)
	title.add_theme_color_override("font_color", Color("#e5eee9"))
	copy.add_child(title)
	var posting: PersonProfile.Posting = raw.posting
	var job := Label.new()
	job.name = "Job"
	job.text = posting.job + ("   ·   " + posting.employer if not posting.employer.is_empty() else "")
	job.add_theme_font_size_override("font_size", 18)
	job.add_theme_color_override("font_color", Color("#b4ced6"))
	job.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	copy.add_child(job)
	var meta := Label.new()
	meta.name = "Meta"
	meta.text = "%s：%s   ·   %s   ·   %s" % [
		posting.area_label, posting.area, PersonProfile.relation_label(person),
		"公开档案" if person.id != "player" else "本人"]
	meta.add_theme_font_size_override("font_size", 18)
	meta.add_theme_color_override("font_color", Color("#88a8b0"))
	meta.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	copy.add_child(meta)
	var open := Button.new()
	open.name = "Open"
	open.text = "查看档案"
	open.custom_minimum_size = Vector2(140, 44)
	open.add_theme_font_size_override("font_size", 20)
	open.pressed.connect(open_person.bind(person.id))
	line.add_child(open)
