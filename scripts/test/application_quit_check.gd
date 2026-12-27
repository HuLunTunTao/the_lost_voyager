extends SceneTree

## 走实际窗口关闭入口；非零状态同样必须保留，不能被收尾改成成功。
func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var audio := root.get_node("AudioManager")
	audio.music.select(&"orbit")
	await process_frame
	await process_frame
	audio.play_world(&"stop", Vector2.ZERO)
	var manager := root.get_node("SceneManager")
	print("application_quit_check: OK driver=%s" % AudioServer.get_driver_name())
	if "--failure" in OS.get_cmdline_user_args():
		manager.request_quit(1)
	else:
		manager.notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
