extends VBoxContainer

signal closed

const Exercise := preload("res://scripts/debug/civic_bench/cases.gd")
var _exercise := Exercise.new()
var _paused_running_session := false
var _was_processing := false
var _closing := false
var _expected_live: UniverseState

@onready var _selector: OptionButton = %Cases
@onready var _overview: Label = %Overview
@onready var _expected: Label = %Expected
@onready var _headline: Label = %Headline
@onready var _facts: GridContainer = %Facts
@onready var _note: Label = %Note
@onready var _run: Button = %Advance


func setup(live: UniverseState) -> void:
	_expected_live = live


func _ready() -> void:
	if not OS.is_debug_build() or _expected_live==null or RpgSession.state!=_expected_live or not RpgSession.can_debug_time():
		call_deferred("leave")
		return
	# Only held while this stationary panel is visible; never swap the active game.
	_was_processing = RpgSession.is_processing()
	RpgSession.set_process(false)
	_paused_running_session = true
	visibility_changed.connect(_visibility)
	for spec: Dictionary in Exercise.CASES:
		_selector.add_item(spec.title)
	_selector.select(0)
	_selector.item_selected.connect(_choose)
	(%Reset as Button).pressed.connect(_load_case)
	(%Back as Button).pressed.connect(leave)
	_run.pressed.connect(_advance)
	_choose(0)
	_selector.grab_focus.call_deferred()


func _exit_tree() -> void:
	_restore()


func leave() -> void:
	if _closing: return
	_closing = true
	_exercise.discard()
	_expected_live = null
	_restore()
	closed.emit()


func _visibility() -> void:
	if not is_visible_in_tree(): leave()


func _restore() -> void:
	if not _paused_running_session: return
	_paused_running_session = false
	if is_instance_valid(RpgSession):
		RpgSession.set_process(_was_processing)


func _choose(index: int) -> void:
	_exercise.discard()
	var spec: Dictionary = Exercise.CASES[index]
	_overview.text = spec.intro
	_expected.text = spec.expect
	_draw()


func _load_case() -> void:
	if _closing or not is_visible_in_tree() or RpgSession.state!=_expected_live:
		return
	_exercise.reset(Exercise.CASES[_selector.selected].id)
	_draw()
	if not _run.disabled: _run.grab_focus()


func _advance() -> void:
	if _closing or not is_visible_in_tree() or RpgSession.state!=_expected_live:
		return
	_exercise.advance()
	_draw()
	if _run.disabled: (%Reset as Button).grab_focus()


func _draw() -> void:
	_headline.text = _exercise.headline if not _exercise.headline.is_empty() else "等待载入 · 尚未创建临时会话"
	_headline.modulate = Color("#ffb994") if _exercise.bad else Color.WHITE
	_run.disabled = _exercise.action.is_empty()
	_run.text = _exercise.action if not _run.disabled else "没有待执行步骤"
	_note.text = _exercise.note
	_note.visible = not _note.text.is_empty()
	_facts.visible = not _exercise.rows.is_empty()
	for child in _facts.get_children():
		_facts.remove_child(child)
		child.queue_free()
	for fact: Array in _exercise.rows:
		var legend := Label.new()
		legend.text = String(fact[0])
		legend.add_theme_color_override("font_color",Color("#8ab1b5"))
		_facts.add_child(legend)
		var value := Label.new()
		value.text = String(fact[1])
		value.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		value.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		value.add_theme_color_override("font_color",Color("#f4e8cc"))
		_facts.add_child(value)
