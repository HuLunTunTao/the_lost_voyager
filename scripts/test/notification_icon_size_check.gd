extends "res://scripts/test/enterprise_checks.gd"

func _run() -> void:
	var s := UniverseState.create_new()
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	await process_frame
	var status_panel := shell.get_node("TabletBezel/Screen/ScreenLayout/Status") as Control
	var inbox := shell.status.get_node("Inbox/Messages") as Button
	var before_height := status_panel.size.y
	var before_size := inbox.get_global_rect().size
	shell.show_notification_plate(420.0,Color("#7fdbc8"),TabletShell.Look.icon(&"governance"),99)
	await create_timer(0.3,true,false,true).timeout
	check(inbox.icon == TabletShell.Look.icon(&"governance"),"标题栏使用区域治理图标")
	check(inbox.get_global_rect().size == before_size,"图标不改变消息入口尺寸")
	check(is_equal_approx(status_panel.size.y,before_height),"区域政策通知不撑高标题栏")
	check(inbox.get_theme_constant("icon_max_width")==28,"标题栏图标宽度受控")
	var capture := OS.get_environment("NOTIFICATION_ICON_CAPTURE")
	if not capture.is_empty():
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(capture)
	shell.restore_time()
	shell.queue_free()
	await process_frame
	done("notification_icon_size")
