extends Node

const TRACKS := {
	&"home": preload("res://resource/sound/music/home.ogg"),
	&"orbit": preload("res://resource/sound/music/orbit.ogg"),
	&"battle": preload("res://resource/sound/music/battle.ogg"),
	&"surge": preload("res://resource/sound/music/surge.ogg"),
	&"boss": preload("res://resource/sound/music/boss.ogg"),
	&"victory": preload("res://resource/sound/music/victory.ogg"),
	&"defeat": preload("res://resource/sound/music/defeat.ogg"),
}
var state: StringName
var decks: Array[AudioStreamPlayer] = []
var active := -1
var fade := 1.0
var duration := 1.0
var initial := Vector2.ZERO
var duck := 1.0


func _ready() -> void:
	for i in 2:
		var deck := AudioStreamPlayer.new()
		decks.append(deck)
		add_child(deck)
		deck.volume_linear = 0.0


func select(track: StringName, seconds := 1.6) -> void:
	if state == track and (active < 0 or decks[active].playing):
		return
	if track != &"" and not TRACKS.has(track):
		return
	state = track
	duration = maxf(seconds, 0.05)
	fade = 0.0
	initial = Vector2(decks[0].volume_linear, decks[1].volume_linear) / duck
	active = -1
	if track == &"":
		return
	for i in 2:
		if decks[i].playing and decks[i].stream == TRACKS[track]:
			active = i
			return
	active = 0 if initial.x <= initial.y else 1
	var deck := decks[active]
	deck.stop()
	initial[active] = 0.0
	deck.bus = &"Stinger" if track in [&"victory", &"defeat"] else &"BGM"
	deck.stream = TRACKS[track]
	deck.volume_linear = 0.0
	deck.play()


func _process(delta: float) -> void:
	duck = move_toward(duck, 0.38 if get_tree().paused else 1.0, delta * 2.0)
	fade = minf(1.0, fade + delta / duration)
	for i in 2:
		var goal := 0.22 if i == active else 0.0
		decks[i].volume_linear = duck * sqrt(lerpf(initial[i] * initial[i], goal * goal, fade))
		if fade >= 1.0 and i != active and decks[i].playing:
			decks[i].stop()
