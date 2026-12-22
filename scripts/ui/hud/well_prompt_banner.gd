class_name WellPromptBanner
extends PanelContainer

## 重力井底部提示横幅：只显示 Ground 传入的最终文本或隐藏，不查询世界。

@onready var _label: Label = $Message


func show_prompt(text: String) -> void:
	_label.text = text
	visible = true


func hide_prompt() -> void:
	visible = false
