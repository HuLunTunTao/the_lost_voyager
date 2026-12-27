extends Button

## 街机排行榜单行。布局在 arcade_rank_row.tscn，样式由 hud_theme.tres 的
## ArcadeRankRow / ArcadeRankRowSelected 变体提供。
const ArcadeLeaderboard := preload("res://scripts/arcade/arcade_leaderboard.gd")

@onready var _rank: Label = $Layout/Rank
@onready var _headline: Label = $Layout/Info/Headline
@onready var _meta: Label = $Layout/Info/Meta
@onready var _comment: Label = $Layout/Info/Comment
@onready var _score: Label = $Layout/Score


func configure(record: Dictionary, rank: int) -> void:
	var won := bool(record.get("won", false))
	_rank.text = "#%d" % rank
	_rank.add_theme_color_override("font_color", _rank_color(rank))
	_headline.text = "挑战胜利" if won else "挑战失败"
	if won:
		_headline.remove_theme_color_override("font_color")
	else:
		_headline.add_theme_color_override("font_color", Color(1.0, 0.5647, 0.4588, 1.0))
	var played := ArcadeLeaderboard.format_datetime(int(record.get("played_at", 0)))
	_meta.text = "%s · 用时 %s · 波次 %d/%d · 击毁 %d" % [
		played.substr(5, 11),
		ArcadeLeaderboard.format_clock(int(record.get("elapsed_seconds", 0))),
		int(record.get("waves_cleared", 0)),
		int(record.get("total_waves", 0)),
		int(record.get("kills", 0)),
	]
	_score.text = "%d 分" % int(record.get("score", 0))
	# 留言只占一行，超出部分由 Label 裁切并以 ... 结尾；完整内容在右侧详情里查看。
	var comment := String(record.get("comment", ""))
	if comment.is_empty():
		_comment.text = "暂无留言"
		_comment.add_theme_color_override("font_color", Color(0.45, 0.5686, 0.6039, 1.0))
	else:
		_comment.text = "留言：%s" % comment
		_comment.remove_theme_color_override("font_color")


func set_selected(selected: bool) -> void:
	theme_type_variation = &"ArcadeRankRowSelected" if selected else &"ArcadeRankRow"


func _rank_color(rank: int) -> Color:
	match rank:
		1:
			return Color(0.9373, 0.7333, 0.4118, 1.0)
		2:
			return Color(0.8353, 0.8706, 0.9059, 1.0)
		3:
			return Color(0.8235, 0.6039, 0.4157, 1.0)
		_:
			return Color(0.5725, 0.7961, 0.6902, 1.0)
