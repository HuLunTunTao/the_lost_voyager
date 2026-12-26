extends Control

@onready var ip_text_edit:TextEdit=$ipTextEdit
@onready var joy_id_text_edit:TextEdit=$JoyIdTextEdit
@onready var team_id_text_edit: TextEdit = $TeamIdTextEdit
@onready var port_text_edit: TextEdit = $PortTextEdit
var _design_layout: Dictionary = {}

# const PORT:int=43003


func _ready():
	for child in get_children():
		if child is Control and child.name != "ColorRect":
			_design_layout[child] = [child.position, child.size, child.scale]
	SafeArea.safe_rect_changed.connect(_layout_safe_area)
	_layout_safe_area()
	multiplayer.connected_to_server.connect(_on_connected_to_server) # 作为客户端连接到服务器时发出的信号
	set_joy_id_label(Global.joy_id)


func _layout_safe_area(_rect: Rect2 = Rect2()) -> void:
	var safe := SafeArea.rect_for(get_viewport())
	var design := Rect2(120.0, 320.0, 760.0, 300.0)
	var scale_factor := maxf(0.1, minf(1.0, minf((safe.size.x - 48.0) / design.size.x, (safe.size.y - 48.0) / design.size.y)))
	for child in _design_layout:
		var values: Array = _design_layout[child]
		var visual_size: Vector2 = values[1] * values[2]
		child.scale = values[2] * scale_factor
		child.position = safe.get_center() + (values[0] + visual_size * 0.5 - design.get_center()) * scale_factor - visual_size * scale_factor * 0.5

func _on_host_button_pressed() -> void:
	Global.joy_id=int(joy_id_text_edit.text)
	Global.team_id=int(team_id_text_edit.text)


	var server_peer:=ENetMultiplayerPeer.new()

	var port=int(port_text_edit.text)
	server_peer.create_server(port)
	multiplayer.multiplayer_peer=server_peer
	

	SceneManager.change_scene("multiplayer_scene")

func _on_join_button_pressed() -> void:
	Global.joy_id=int(joy_id_text_edit.text)
	Global.team_id=int(team_id_text_edit.text)

	var client_peer := ENetMultiplayerPeer.new()
	var port=int(port_text_edit.text)
	client_peer.create_client(ip_text_edit.text,port)
	multiplayer.multiplayer_peer=client_peer

	

func _on_connected_to_server(): #作为客户端连接到服务器时执行
	SceneManager.change_scene("multiplayer_scene")

func set_joy_id_label(joy_id:int):
	joy_id_text_edit.text="%d"%joy_id
