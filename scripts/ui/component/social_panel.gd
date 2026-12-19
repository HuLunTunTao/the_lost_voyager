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
@onready var _search_box: LineEdit = %Query
@onready var _previous: Button = %Previous
@onready var _next: Button = %Next
@onready var _count: Label = %Count
@onready var _update: Button = %Update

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
	_update.grab_focus()
	state.news_changed.connect(_on_news, CONNECT_DEFERRED)
	_latest()

func _on_news() -> void:
	if not is_visible_in_tree() or is_same(_first_news, state.news_feed[0]):
		return
	# 阅读历史消息时保留原来的位置，不把新帖强插在焦点之前。
	if _page_index > 0 or scroller.scroll_vertical > 0 or not _search_box.text.is_empty():
		_update.text = "有新动态 · 查看"
	else:
		_latest()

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

func restore_search(index: int) -> void:
	await _filter()
	if is_visible_in_tree():
		_turn(index)

func _filter() -> void:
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
