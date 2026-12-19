extends "res://scripts/test/automated_check_tree.gd"

var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		if failures < 8:
			push_error(message)


func done(label: String) -> void:
	print(label, " COMPLETE checks=", checks, " failures=", failures, " muted=",AudioServer.is_bus_mute(0))
	finish_check(1 if failures else 0)


func _run() -> void:
	check(GameCalendar.START_YEAR == 318, "星历起始年")
	check(GameCalendar.CYCLES_PER_YEAR == 360, "一年 360 周期")
	check(GameCalendar.year_of(0) == 318 and GameCalendar.period_of_year(0) == 0, "开局为 318 年周期 0")
	check(GameCalendar.year_of(359) == 318 and GameCalendar.period_of_year(359) == 359, "年末周期")
	check(GameCalendar.year_of(360) == 319 and GameCalendar.period_of_year(360) == 0, "周期 360 跨年")
	check(GameCalendar.year_of(1080) == 321 and GameCalendar.period_of_year(1080) == 0, "三年边界")
	check(GameCalendar.quarter_of(0) == 0 and GameCalendar.quarter_of(89) == 0
		and GameCalendar.quarter_of(90) == 1 and GameCalendar.quarter_of(359) == 3, "季度只由周期派生")
	check(GameCalendar.short_label(84) == "318·084", "短日期格式")
	check(GameCalendar.full_label(84) == "星历 318 年 · 第 84 周期", "完整日期格式")
	check(GameCalendar.range_label(0,3) == "318·000 → 318·003", "同年区间")
	check(GameCalendar.range_label(359,362) == "318·359 → 319·002", "跨年区间")
	check(GameCalendar.relative_label(120,123) == "剩 3 周期", "相对期限")
	check(GameCalendar.relative_label(120,120) == "本周期", "本周期相对期限")
	check(GameCalendar.relative_label(120,118) == "已过 2 周期", "已过期相对期限")

	var s := UniverseState.create_new()
	var news := {}
	s.economy.seconds = 6
	s.economy.remainder = 0.25
	check(is_equal_approx(s.economy.cycle_progress(),0.5208333333), "当前周期进度由整秒与余量派生")
	check(s.economy.cycle_progress_percent() == 52, "当前周期百分比向下取整")
	s.economy.remainder = 0.0
	s.economy.cycle = 359
	s.push_news("星网快讯","测试新闻","正文")
	news = s.news_feed[0]
	check(int(news.get("cycle",-1)) == 359, "新闻自动记录发生周期")
	var topbar = load("res://scripts/ui/hud/rpg_top_bar.gd").new()
	root.add_child(topbar)
	await process_frame
	topbar.refresh(s,"启明港")
	check(topbar._calendar_label.text == "318·359 · 50%", "未开平板的站内/飞行顶栏显示星历和周期进度")
	check(topbar._calendar_label.tooltip_text == "星历 318 年 · 第 359 周期\n当前周期已过 50%",
		"未开平板顶栏的完整星历提示")
	var hud_capture := OS.get_environment("HUD_CALENDAR_CAPTURE")
	if not hud_capture.is_empty():
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(hud_capture)
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s,{"station_id":s.docked_station_id})
	root.add_child(shell)
	await process_frame
	check(shell.notification_region().size.x >= 600.0,"星历日期不挤占标题栏通知的可读宽度")
	var calendar := shell.status.get_node("Calendar") as Label
	check(calendar != null and calendar.get_index() == 0 and calendar.text == "◢ 星历 318·359 · 50%",
		"顶栏左侧独立日期位显示当前星历和周期进度")
	check(calendar.tooltip_text == "星历 318 年 · 第 359 周期\n当前周期已过 50%", "顶栏提示完整星历和周期进度")
	var calendar_font := calendar.get_theme_font("font")
	var calendar_width := calendar_font.get_string_size(
		calendar.text,HORIZONTAL_ALIGNMENT_LEFT,-1,calendar.get_theme_font_size("font_size")).x
	check(calendar_width <= calendar.size.x + 0.5, "星历和周期百分比不被顶栏截断")
	s.economy.seconds = 9
	await process_frame
	await process_frame
	check(calendar.text == "◢ 星历 318·359 · 75%", "平板顶栏每帧刷新周期进度")
	check(topbar._calendar_label.text == "318·359 · 75%", "未开平板顶栏每帧刷新周期进度")
	s.economy.cycle = 360
	s.economy.seconds = 12
	shell._refresh()
	check(calendar.text == "◢ 星历 319·000 · 0%", "跨年后顶栏刷新并归零进度")
	topbar.refresh(s,"启明港")
	check(topbar._calendar_label.text == "319·000 · 0%", "未开平板顶栏随周期刷新")
	s.economy.cycle = 725
	s.economy.seconds = 725 * 12 + 6
	shell._refresh()
	check(calendar.text == "◢ 星历 320·005 · 50%", "跨年后的年内周期")
	topbar.queue_free()
	shell.queue_free()
	await process_frame
	done("calendar")
