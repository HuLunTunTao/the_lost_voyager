extends HFlowContainer

func bind(tags: Dictionary) -> void:
	for child: Label in get_children():
		child.visible = tags.has(String(child.name))
		child.tooltip_text = tags.get(String(child.name),"")
