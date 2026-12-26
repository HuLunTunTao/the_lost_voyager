extends CanvasLayer

## 自身是场景自动加载，不随 current_scene 销毁。
## 换场景仍在同一次调用里完成。黑幕先交到屏幕上，加载和首帧卡在黑幕后面，再揭幕。

signal arrival_toast_ready

const CURTAIN_OUT := 0.45
const CARD_HOLD := 1.8
const CARD_OUT := 0.7

@onready var _curtain: ColorRect = $Curtain
@onready var _card: Control = $Card
@onready var _kicker: Label = $Card/Lines/Kicker
@onready var _title: Label = $Card/Lines/Title
@onready var _rule: ColorRect = $Card/Lines/Rule
@onready var _subtitle: Label = $Card/Lines/Subtitle

## 单帧最多推进这么多，加载长帧不会把揭幕一次跳完。
const MAX_STEP := 0.05

var _generation: int = 0
var _prepared_generation: int = -1
var _defer_toast: bool = false
var _motion: Tween


func _ready() -> void:
	SafeArea.safe_rect_changed.connect(_layout_card)
	_layout_card()
	_curtain.visible = false
	_curtain.modulate.a = 0.0
	_curtain.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_card.visible = false
	_card.modulate.a = 0.0


func _layout_card(_rect: Rect2 = Rect2()) -> void:
	var safe := SafeArea.rect_for(get_viewport())
	SafeArea.apply_offsets(_card, Vector4(72, -340, maxf(72.0, minf(1280.0, safe.size.x - 32.0)), -72))


func cover() -> void:
	_generation += 1
	_stop_motion()
	_defer_toast = true
	_drop_toast_listeners()
	_card.visible = false
	_card.modulate.a = 0.0
	_curtain.visible = true
	_curtain.modulate.a = 1.0
	_curtain.mouse_filter = Control.MOUSE_FILTER_STOP


## 先写上地名并保持全黑。此时还不能淡出，新场景往往还没画出来。
func prepare(kicker: String, title: String, subtitle: String) -> void:
	_generation += 1
	_prepared_generation = _generation
	_stop_motion()
	_defer_toast = true
	_kicker.text = kicker
	_kicker.visible = not kicker.is_empty()
	_title.text = title
	_subtitle.text = subtitle
	_subtitle.visible = not subtitle.is_empty()
	_rule.visible = not title.is_empty()
	_card.visible = not title.is_empty()
	_card.modulate.a = 0.0
	_curtain.visible = true
	_curtain.modulate.a = 1.0
	_curtain.mouse_filter = Control.MOUSE_FILTER_STOP


## 新场景已经在黑幕下画出后才揭开。世代对不上说明中途又切了一次。
func reveal() -> void:
	if _prepared_generation != _generation:
		return
	var generation := _generation
	var motion := _begin_motion()
	motion.tween_property(_curtain, "modulate:a", 0.0, CURTAIN_OUT)\
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	if _card.visible:
		motion.parallel().tween_property(_card, "modulate:a", 1.0, CURTAIN_OUT)\
			.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	# 幕布淡出过半就放开点击，地名还在时可以开炮。
	motion.parallel().tween_callback(_release_pointer.bind(generation)).set_delay(CURTAIN_OUT * 0.5)
	motion.chain().tween_interval(CARD_HOLD)
	motion.tween_callback(_release_toast.bind(generation))
	motion.tween_property(_card, "modulate:a", 0.0, CARD_OUT)\
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	motion.tween_callback(_hide_card.bind(generation))


func abort() -> void:
	_generation += 1
	var generation := _generation
	_defer_toast = false
	_drop_toast_listeners()
	_card.visible = false
	_card.modulate.a = 0.0
	_curtain.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if not _curtain.visible and _curtain.modulate.a <= 0.01:
		return
	_curtain.visible = true
	var motion := _begin_motion()
	motion.tween_property(_curtain, "modulate:a", 0.0, 0.25)\
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	motion.tween_callback(func() -> void:
		if generation != _generation:
			return
		_curtain.visible = false
	)


func dismiss() -> void:
	_generation += 1
	_stop_motion()
	_defer_toast = false
	_drop_toast_listeners()
	_curtain.modulate.a = 0.0
	_curtain.visible = false
	_curtain.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_card.modulate.a = 0.0
	_card.visible = false


func defer_arrival_toast(callback: Callable) -> bool:
	if not _defer_toast or not callback.is_valid():
		return false
	arrival_toast_ready.connect(callback, CONNECT_ONE_SHOT)
	return true


func current_title() -> String:
	return _title.text if _title != null else ""


func current_kicker() -> String:
	return _kicker.text if _kicker != null else ""


func covers_screen() -> bool:
	return _curtain != null and _curtain.visible and _curtain.modulate.a > 0.01 and _curtain.mouse_filter == Control.MOUSE_FILTER_STOP


func holds_arrival_toast() -> bool:
	return _defer_toast


func is_clear() -> bool:
	return not _curtain.visible and not _card.visible


func _release_pointer(generation: int) -> void:
	if generation != _generation:
		return
	_curtain.mouse_filter = Control.MOUSE_FILTER_IGNORE


func _release_toast(generation: int) -> void:
	if generation != _generation:
		return
	_defer_toast = false
	arrival_toast_ready.emit()


func _hide_card(generation: int) -> void:
	if generation != _generation:
		return
	_card.visible = false
	if _curtain.modulate.a <= 0.01:
		_curtain.visible = false
		_curtain.mouse_filter = Control.MOUSE_FILTER_IGNORE


func _process(delta: float) -> void:
	if _motion == null or not _motion.is_valid():
		return
	var scale := Engine.time_scale
	# 平板把 time_scale 降到 0.2。幕布按真实时间走，避免地名卡和延迟提示被拖慢约五倍。
	var real_delta := delta / scale if scale > 0.0 else 0.0
	_motion.custom_step(minf(real_delta, MAX_STEP))


func _begin_motion() -> Tween:
	_stop_motion()
	_motion = create_tween()
	_motion.set_pause_mode(Tween.TWEEN_PAUSE_PROCESS)
	# 自己按钳制后的步长推进，避免和引擎的整帧 delta 各走一遍。
	_motion.pause()
	return _motion


func _stop_motion() -> void:
	if _motion != null and _motion.is_valid():
		_motion.kill()
	_motion = null


func _drop_toast_listeners() -> void:
	for connection in arrival_toast_ready.get_connections():
		arrival_toast_ready.disconnect(connection["callable"])
