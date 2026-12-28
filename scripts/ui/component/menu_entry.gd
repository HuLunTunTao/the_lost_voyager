@tool
extends Button

## 菜单项名称。在 MenuList 下复制实例即可增加入口。
@export var title: String = "菜单项":
	set(value):
		title = value
		_sync()

## 名称右侧的简短说明，留空则隐藏。
@export var description: String = "":
	set(value):
		description = value
		_sync()

## 开启后由页面自行连接 pressed 信号并管理可用状态。
@export var local_action: bool = false:
	set(value):
		local_action = value
		disabled = false
		_sync()

## SceneManager 已注册的场景名，留空时入口不可用。
@export var target_scene: String = "":
	set(value):
		target_scene = value
		_sync()

@onready var _description: Label = $Description


func _ready() -> void:
	_sync()


func _sync() -> void:
	if not is_node_ready():
		return
	text = title
	_description.text = description
	_description.visible = not description.is_empty()
	if not local_action:
		disabled = target_scene.is_empty()
	mouse_default_cursor_shape = Control.CURSOR_ARROW if disabled else Control.CURSOR_POINTING_HAND
