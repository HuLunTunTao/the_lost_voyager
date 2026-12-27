extends Control

## 街机模式二级入口：查看历史排名与单局详情，再进入三分钟挑战。
## 布局与样式在 arcade_page.tscn、arcade_rank_row.tscn 与 hud_theme.tres 中维护。
const ArcadeLeaderboard := preload("res://scripts/arcade/arcade_leaderboard.gd")
const ROW: PackedScene = preload("res://scene/ui/component/arcade_rank_row.tscn")
const ArcadeRankRow := preload("res://scripts/ui/component/arcade_rank_row.gd")
const ExternalUi := preload("res://scripts/ui/external/external_ui.gd")
const LISTENER_GROUP := &"arcade_leaderboard_listeners"
## 详情面板按固定字符数手动折行，避免自动换行在布局前按 0 宽度算出过高的最小高度。
const COMMENT_LINE_LENGTH := 20

@onready var _content: VBoxContainer = $Content
@onready var _best_value: Label = $Content/SummaryPanel/SummaryRow/Best/Value
@onready var _runs_value: Label = $Content/SummaryPanel/SummaryRow/Runs/Value
@onready var _wins_value: Label = $Content/SummaryPanel/SummaryRow/Wins/Value
@onready var _fastest_value: Label = $Content/SummaryPanel/SummaryRow/Fastest/Value
@onready var _list_count: Label = $Content/Body/ListPanel/ListBox/ListHead/ListCount
@onready var _list_scroll: ScrollContainer = $Content/Body/ListPanel/ListBox/ListScroll
@onready var _rows: VBoxContainer = $Content/Body/ListPanel/ListBox/ListScroll/Rows
@onready var _empty_state: Label = $Content/Body/ListPanel/ListBox/EmptyState
@onready var _detail_title: Label = $Content/Body/DetailPanel/DetailBox/DetailTitle
@onready var _detail_empty: Label = $Content/Body/DetailPanel/DetailBox/DetailEmpty
@onready var _detail_grid: GridContainer = $Content/Body/DetailPanel/DetailBox/DetailGrid
@onready var _detail_played_at: Label = $Content/Body/DetailPanel/DetailBox/DetailGrid/PlayedAtValue
@onready var _detail_time: Label = $Content/Body/DetailPanel/DetailBox/DetailGrid/TimeValue
@onready var _detail_score: Label = $Content/Body/DetailPanel/DetailBox/DetailGrid/ScoreValue
@onready var _detail_reason: Label = $Content/Body/DetailPanel/DetailBox/DetailGrid/ReasonValue
@onready var _detail_waves: Label = $Content/Body/DetailPanel/DetailBox/DetailGrid/WavesValue
@onready var _detail_kills: Label = $Content/Body/DetailPanel/DetailBox/DetailGrid/KillsValue
@onready var _detail_attack: Label = $Content/Body/DetailPanel/DetailBox/DetailGrid/AttackValue
@onready var _detail_time_left: Label = $Content/Body/DetailPanel/DetailBox/DetailGrid/TimeLeftValue
@onready var _comment_text: Label = $Content/Body/DetailPanel/DetailBox/CommentText
@onready var _start_button: Button = $Content/Footer/StartButton
@onready var _settings_button: Button = $Content/Header/HeaderButtons/SettingsButton
@onready var _back_button: Button = $Content/Header/HeaderButtons/BackButton

var _records: Array[Dictionary] = []
var _row_buttons: Array = []
var _selected_id: int = 0


func _ready() -> void:
	add_to_group(LISTENER_GROUP)
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.UI_PAGE)
	get_viewport().size_changed.connect(_fit_content)
	SafeArea.safe_rect_changed.connect(_on_safe_rect_changed)
	_start_button.pressed.connect(_on_start_pressed)
	_settings_button.pressed.connect(_on_settings_pressed)
	_back_button.pressed.connect(_on_back_pressed)
	refresh_records()
	_fit_content.call_deferred()
	_start_button.grab_focus.call_deferred()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"ui_cancel") and not event.is_echo():
		get_viewport().set_input_as_handled()
		_on_back_pressed()


## 设置清除战绩后由 call_group 调用；重建列表并尽量保留原焦点与选中项。
func refresh_records() -> void:
	if not is_node_ready():
		return
	var previous_id := _selected_id
	var focus_owner := get_viewport().gui_get_focus_owner()
	var row_focused := focus_owner != null and _rows.is_ancestor_of(focus_owner)
	_records = ArcadeLeaderboard.list_records()
	_rebuild_rows()
	_update_summary()
	if previous_id > 0 and _index_of(previous_id) >= 0:
		_selected_id = previous_id
	elif not _records.is_empty():
		_selected_id = int(_records[0]["id"])
	else:
		_selected_id = 0
	_apply_selection()
	if row_focused:
		var index := _index_of(_selected_id)
		if index >= 0 and index < _row_buttons.size():
			_row_buttons[index].grab_focus()
		else:
			_start_button.grab_focus()


func _rebuild_rows() -> void:
	for child in _rows.get_children():
		# 先摘出容器再释放，避免旧行仍被当成当前行。
		_rows.remove_child(child)
		child.queue_free()
	_row_buttons.clear()
	for i in _records.size():
		var record := _records[i]
		var row := ROW.instantiate() as ArcadeRankRow
		_rows.add_child(row)
		row.configure(record, i + 1)
		row.pressed.connect(_select_record.bind(int(record["id"])))
		_row_buttons.append(row)
	var empty := _records.is_empty()
	_empty_state.visible = empty
	_list_scroll.visible = not empty
	_list_scroll.scroll_vertical = 0


func _update_summary() -> void:
	var summary := ArcadeLeaderboard.summarize(_records)
	var best := int(summary["best_score"])
	var fastest := int(summary["fastest_win_seconds"])
	_best_value.text = str(best) if best > 0 else "-"
	_runs_value.text = str(summary["count"])
	_wins_value.text = str(summary["wins"])
	_fastest_value.text = ArcadeLeaderboard.format_clock(fastest) if fastest > 0 else "-"
	_list_count.text = "共 %d 条" % _records.size()


func _select_record(id: int) -> void:
	if _index_of(id) < 0:
		return
	_selected_id = id
	_apply_selection()


func _apply_selection() -> void:
	for i in _row_buttons.size():
		_row_buttons[i].set_selected(int(_records[i]["id"]) == _selected_id)
	_show_detail(_record_by_id(_selected_id))


func _show_detail(record: Dictionary) -> void:
	if record.is_empty():
		_detail_title.text = "战绩详情"
		_detail_empty.visible = true
		_detail_grid.visible = false
		_comment_text.text = "暂无留言"
		return
	var won := bool(record.get("won", false))
	var rank := _index_of(int(record.get("id", 0))) + 1
	_detail_title.text = "第 %d 名 · %s" % [rank, "挑战胜利" if won else "挑战失败"]
	_detail_empty.visible = false
	_detail_grid.visible = true
	_detail_played_at.text = ArcadeLeaderboard.format_datetime(int(record.get("played_at", 0)))
	_detail_time.text = ArcadeLeaderboard.format_clock(int(record.get("elapsed_seconds", 0)))
	_detail_score.text = "%d 分" % int(record.get("score", 0))
	_detail_reason.text = _reason_text(record)
	_detail_waves.text = "%d / %d" % [int(record.get("waves_cleared", 0)), int(record.get("total_waves", 0))]
	_detail_kills.text = str(int(record.get("kills", 0)))
	_detail_attack.text = "+%d%%" % int(record.get("attack_bonus", 0))
	_detail_time_left.text = ArcadeLeaderboard.format_clock(int(record.get("time_left_seconds", 0))) if won else "-"
	var comment := String(record.get("comment", ""))
	_comment_text.text = _wrap_comment(comment) if not comment.is_empty() else "暂无留言"


func _wrap_comment(comment: String) -> String:
	if comment.length() <= COMMENT_LINE_LENGTH:
		return comment
	return comment.substr(0, COMMENT_LINE_LENGTH) + "\n" + comment.substr(COMMENT_LINE_LENGTH)


func _reason_text(record: Dictionary) -> String:
	if bool(record.get("won", false)):
		return "五波全清"
	var reason := String(record.get("reason", ""))
	return reason if not reason.is_empty() else "挑战结束"


func _index_of(id: int) -> int:
	for i in _records.size():
		if int(_records[i]["id"]) == id:
			return i
	return -1


func _record_by_id(id: int) -> Dictionary:
	var index := _index_of(id)
	return _records[index] if index >= 0 else {}


func _on_safe_rect_changed(_rect: Rect2) -> void:
	_fit_content.call_deferred()


func _fit_content() -> void:
	var minimum := _content.get_combined_minimum_size().max(_content.size)
	var safe := SafeArea.rect_for(get_viewport())
	var available := (safe.size - Vector2(48.0, 32.0)).max(Vector2.ONE)
	var factor := minf(1.0, minf(available.x / minimum.x, available.y / minimum.y))
	# 与首页相同：保留固定设计尺寸，安全区变化只调整中心位置和整体缩放。
	SafeArea.apply_offsets(_content, Vector4(-_content.size.x * 0.5, -_content.size.y * 0.5,
		_content.size.x * 0.5, _content.size.y * 0.5))
	_content.pivot_offset = _content.size * 0.5
	_content.scale = Vector2.ONE * factor


func _on_start_pressed() -> void:
	SceneManager.change_scene("recruitment_ground")


func _on_settings_pressed() -> void:
	ExternalUi.open(self, "settings")


func _on_back_pressed() -> void:
	SceneManager.change_scene("start_page")
