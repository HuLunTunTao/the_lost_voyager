extends "res://scripts/test/counted_check_tree.gd"

## 在入树前追加临时条目，模拟直接在场景里复制按钮，不写入用户目录。
func _run() -> void:
	var home := preload("res://scene/ui/page/start_page.tscn").instantiate()
	var caption := home.get_node("Content/Prologue") as Label
	caption.text = "片头文案测试"
	root.add_child(home)
	current_scene = home
	var player := home.get_node("AnimationPlayer") as AnimationPlayer
	player.seek(0.7, true)
	check(caption.visible and caption.text == "片头文案测试", "片头应读取场景标签文案")
	home._finish_intro()
	check(not caption.visible and not player.is_playing(), "跳过后片头应完全隐藏")
	_check_width(home)
	var tools := preload("res://scene/ui/page/developer_page.tscn").instantiate()
	var scroll := tools.get_node("Content/Stage/MenuScroll") as ScrollContainer
	var list := scroll.get_node("MenuList")
	for i in 12:
		var item := preload("res://scene/ui/component/menu_entry.tscn").instantiate()
		item.title = "测试工具 %d" % i
		item.target_scene = "audio_lab"
		list.add_child(item)
	change_scene_to_node(tools)
	await scene_changed
	await create_timer(0.45).timeout
	_check_width(tools)
	var last := list.get_child(-1) as Button
	check(scroll.get_v_scroll_bar().visible, "列表溢出时应显示滚动条")
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	wheel.position = scroll.get_global_rect().get_center()
	wheel.pressed = true
	root.push_input(wheel, true)
	await process_frame
	check(scroll.scroll_vertical > 0, "鼠标滚轮应滚动工具列表")
	scroll.scroll_vertical = 0
	(list.get_node("AudioLab") as Button).grab_focus()
	for i in 13:
		var down := InputEventKey.new()
		down.keycode = KEY_DOWN
		down.pressed = true
		root.push_input(down, true)
		await process_frame
		down.pressed = false
		root.push_input(down, true)
	await process_frame
	check(last.has_focus(), "方向键应能到达末项")
	check(scroll.get_global_rect().grow(1).encloses(last.get_global_rect()), "焦点行应完整显示")
	check(last.text == last.get("title"), "工具名称应从实例属性同步")
	done("menu_layout")


func _check_width(page: Node) -> void:
	var first := page.get_node("Content/Stage/MenuScroll/MenuList").get_child(1) as Button
	check(first.scene_file_path == "res://scene/ui/component/menu_entry.tscn", "两页应复用菜单项场景")
	check(first.get_node("Description").text == first.get("description"), "右侧说明应同步实例文案")
	check(page.get_node("Transition").has_animation(&"exit_right"), "两页应继承转场动画")
	var title := page.get_node("Content/Stage/Branding/Title") as Label
	var line := page.get_node("Content/Stage/Branding/Eyebrow/SignalLine") as Control
	var width := title.get_theme_font("font").get_string_size(title.text, HORIZONTAL_ALIGNMENT_LEFT, -1, title.get_theme_font_size("font_size")).x
	check(absf(line.size.x - width) <= 2, "光迹范围应覆盖完整标题")
