class_name TabletReceipt
extends RefCounted

## 平板付款明细。字号只用 12 的整数倍，对齐像素字体栅格。
## 登记预览和确认页填同一套行，避免空格硬对齐和另一套卡片各写一份。

const INK := Color("#f3e7cc")
const META := Color("#a6c3c6")
const RULE := Color(0.1569, 0.2549, 0.2902, 1)
const TONE := {
	"out": Color("#ffd180"),
	"in": Color("#89dfd0"),
	"bad": Color("#ff9b83"),
}


static func credits(amount: int) -> String:
	var negative := amount < 0
	var digits := str(absi(amount))
	var parts: PackedStringArray = []
	while not digits.is_empty():
		var take := mini(3, digits.length())
		parts.insert(0, digits.substr(digits.length() - take, take))
		digits = digits.substr(0, digits.length() - take)
	return ("-" if negative else "") + ",".join(parts) + " Cr"


static func fill(host: Node, rows: Array) -> void:
	for child in host.get_children():
		host.remove_child(child)
		child.free()
	for entry in rows:
		var row: Dictionary = entry
		if row.get("rule", false):
			var rule := ColorRect.new()
			rule.color = RULE
			rule.custom_minimum_size = Vector2(0, 1)
			rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
			host.add_child(rule)
		var line := HBoxContainer.new()
		line.add_theme_constant_override("separation", 16)
		line.alignment = BoxContainer.ALIGNMENT_CENTER
		host.add_child(line)
		var copy := VBoxContainer.new()
		copy.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		copy.add_theme_constant_override("separation", 4)
		line.add_child(copy)
		var hero := bool(row.get("hero", false))
		var label := _text(str(row.get("label", "")), 24, META if hero else INK)
		if row.get("wrap",false): label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		copy.add_child(label)
		var detail := str(row.get("detail", ""))
		if not detail.is_empty():
			copy.add_child(_text(detail, 24, META))
		var value := _text(str(row.get("value", "")), 36 if hero else 24, TONE.get(str(row.get("tone", "")), INK))
		value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		value.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		value.size_flags_horizontal = Control.SIZE_SHRINK_END
		line.add_child(value)


static func _text(value: String, size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = value
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label
