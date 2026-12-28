extends Button

## 开发者功能二级入口的单个条目。标题、说明与目标场景均在检查器中配置；
## 新增功能时在 developer_page.tscn 的 FeatureList 下复制一个实例并改写这几项即可。
@export var title: String = "开发者功能":
	set(value):
		title = value
		_sync()

@export var description: String = "":
	set(value):
		description = value
		_sync()

@export var target_scene: String = "":
	set(value):
		target_scene = value
		_sync()

@onready var _title: Label = $Layout/Info/Title
@onready var _description: Label = $Layout/Info/Description


func _ready() -> void:
	pressed.connect(_on_pressed)
	_sync()


func _sync() -> void:
	if not is_node_ready():
		return
	_title.text = title
	_description.text = description
	_description.visible = not description.is_empty()
	disabled = target_scene.is_empty()
	mouse_default_cursor_shape = Control.CURSOR_ARROW if disabled else Control.CURSOR_POINTING_HAND


func _on_pressed() -> void:
	if target_scene.is_empty():
		return
	SceneManager.change_scene(target_scene)
