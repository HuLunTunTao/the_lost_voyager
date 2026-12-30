extends "res://scripts/test/counted_check_tree.gd"

## 正常入口 UI 验收：标题页「多人房间」入口 → 房间页 → 开房（默认回环绑定，进入真实重力井）→ 房主唯一权威时钟推进 →
## 军令平板（RpgDefensePanel）写操作走网关序号+目标版本并由回执刷新 → 退出房间/返回标题（external_ui）清理房间。
## 运行（独立 HOME 临时目录）：AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/rpg_net_room_ui_check.gd \
##   Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd
const PANEL_SCENE := "res://scene/ui/component/tablet/app/defense/defense_command.tscn"
const ExternalUiScene: PackedScene = preload("res://scene/ui/external/external_ui.tscn")

var _s: UniverseState = null
var _d: RpgDefense = null
var _runtime: Node = null
var _panel: Variant = null

func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("rpg_net_room_ui")
		return
	RpgSession.reset()
	SceneManager.change_scene("start_page")
	for i in 20:
		await process_frame
		if current_scene != null and current_scene.name == "StartPage":
			break
	var start := current_scene
	check(start != null and start.name == "StartPage", "正常入口：标题页加载")
	var net_button := start.get_node_or_null("Content/Stage/MenuScroll/MenuList/RpgNetButton") as Button
	check(net_button != null and net_button.text == "多人房间", "标题页菜单新增「多人房间」入口（不占用街机入口）")
	net_button.pressed.emit()
	for i in 20:
		await process_frame
		if current_scene != null and current_scene.name == "RpgNetRoomPage":
			break
	var page := current_scene
	check(page != null and page.name == "RpgNetRoomPage", "按「多人房间」进入房间页")
	if page == null or page.name != "RpgNetRoomPage":
		done("rpg_net_room_ui")
		return
	# 页面控件由脚本构建在 ScrollContainer 内，按 name 递归查找。
	var host_port := page.find_child("HostPort", true, false) as LineEdit
	var bind_mode := page.find_child("BindMode", true, false) as OptionButton
	var guest_op := page.find_child("GuestOperator", true, false) as LineEdit
	var guest_token := page.find_child("GuestToken", true, false) as LineEdit
	var host_btn := page.find_child("HostRoomButton", true, false) as Button
	var join_btn := page.find_child("JoinRoomButton", true, false) as Button
	var status := page.find_child("RoomStatus", true, false) as RichTextLabel
	check(host_port != null and bind_mode != null and guest_op != null and guest_token != null and host_btn != null and join_btn != null and status != null, "房间页提供开房（端口/绑定范围/来宾操作者/令牌）与入房（地址/端口/操作者/令牌）控件")
	check(bind_mode.selected == 0 and bind_mode.get_item_text(0).contains("127.0.0.1") and bind_mode.get_item_text(1).contains("0.0.0.0"), "绑定范围默认仅本机回环，LAN(0.0.0.0) 必须显式选择")
	check(status.text.contains("当前未加入任何房间"), "初始状态显示未加入房间（单机模式说明）")
	# ---- 通过页面开房：默认回环绑定，新局直接离港进井 ----
	var udp := PacketPeerUDP.new()
	var err := udp.bind(0, "127.0.0.1")
	var port := udp.get_local_port() if err == OK else 43210
	udp.close()
	host_port.text = str(port)
	guest_op.text = "guest"
	guest_token.text = "tok_ui_guest"
	bind_mode.select(0)
	bind_mode.item_selected.emit(0)
	host_btn.pressed.emit()
	for i in 60:
		await process_frame
		if current_scene is GravityWellGround and (current_scene as GravityWellGround)._battle_host != null and (current_scene as GravityWellGround)._player != null:
			break
	var ground := current_scene as GravityWellGround
	check(ground != null and ground._battle_host != null and ground._player != null, "房间页开房后正常进入重力井（GravityWellGround + 前景宿主 + 玩家舰）")
	_runtime = RpgSession.net_runtime_or_null()
	check(_runtime != null and _runtime.is_host() and _runtime.bind_address == "127.0.0.1" and not _runtime.lan_exposed, "默认开房仅绑定回环 127.0.0.1（lan_exposed=false）")
	check(_runtime != null and _runtime.room_tokens.has(&"guest") and String(_runtime.room_tokens[&"guest"]) == "tok_ui_guest", "房间页配置的来宾操作者/令牌已登记到房间")
	_s = RpgSession.state
	_d = _s.defense if _s != null else null
	check(_s != null and _d != null and _s.current_well_id == &"qiming_hub", "房主权威世界为真实 UniverseState（当前井 qiming_hub）")
	_s.governance.governments[&"qiming_civil"].leader = &"player"
	# 唯一权威时钟：RpgSession 自动推进真实世界，会话 tick 跟随 absolute_tick。
	var tick_a := int(_s.absolute_tick())
	for i in 30:
		await process_frame
		if int(_s.absolute_tick()) >= tick_a + 12:
			break
	var tick_b := int(_s.absolute_tick())
	check(tick_b > tick_a, "开房后 RpgSession 唯一权威时钟持续推进（absolute_tick %d -> %d）" % [tick_a, tick_b])
	check(_runtime.session.tick == int(_s.absolute_tick()), "权威会话 tick 与 absolute_tick 一致（%d）" % int(_runtime.session.tick))
	var host_ship := _snapshot_row(_runtime.local_snapshot, &"player")
	check(not host_ship.is_empty() and host_ship.has("x") and host_ship.has("y") and bool(host_ship.get("viewer_controls", false)) and int(host_ship.get("hp", 0)) > 0, "房主本地快照含真实玩家舰 player（坐标/HP/可操作）")
	# ---- 军令平板：房主在房间内提交走网关（序号+目标版本），回执刷新面板 ----
	_panel = (load(PANEL_SCENE) as PackedScene).instantiate()
	root.add_child(_panel)
	await process_frame
	_panel.notice.connect(func(_text: String) -> void: pass)
	_panel.navigate.connect(func(_request: TabletOpenRequest) -> void: pass)
	_panel.bind(_s, _d, &"player")
	await process_frame
	_panel.call("_set_tab", "order")
	await process_frame
	var org_opt := _panel.get_node("%Org") as OptionButton
	var org_picked := false
	for i in org_opt.item_count:
		if StringName(org_opt.get_item_metadata(i)) == &"qiming_guard":
			org_opt.select(i)
			org_opt.item_selected.emit(i)
			org_picked = true
			break
	check(org_picked, "平板组织下拉选中启明星域卫队")
	await process_frame
	var kind := _panel.get_node("%TaskKind") as OptionButton
	_select_index(kind, 2)
	await process_frame
	var well_opt := _panel.get_node("%TaskWell") as OptionButton
	for i in well_opt.item_count:
		if StringName(well_opt.get_item_metadata(i)) == &"qiming_hub":
			well_opt.select(i)
			well_opt.item_selected.emit(i)
			break
	await process_frame
	# 只选空闲舰 C（默认守站令占用 A/B）。
	for sid in [&"qiming_guard_a", &"qiming_guard_b", &"qiming_guard_c"]:
		var box := _panel.find_child("Ship_" + String(sid), true, false) as CheckBox
		if box != null:
			box.button_pressed = sid == &"qiming_guard_c"
	await process_frame
	var preview := _panel.get_node("%Preview") as Label
	check(preview.text.contains("可下达") and preview.text.contains("巡逻"), "平板巡逻表单（卫队 C 舰）预览可下达")
	var base_next := int(_d.orders.next_id)
	var seq_before := int(_runtime.local_next_seq)
	(_panel.get_node("%Submit") as Button).pressed.emit()
	var notice := _panel.get_node("%Notice") as Label
	check(notice.text.contains("已提交至权威端") and notice.text.contains("序号 %d" % (seq_before + 1)) and notice.text.contains("目标版本 %d" % base_next), "房间内平板提交先入权威会话队列（序号 %d，目标版本 %d）" % [seq_before + 1, base_next])
	check(int(_d.orders.next_id) == base_next, "提交当帧真实军令簿尚未改动（下一权威 tick 才提交）")
	await process_frame
	var done_ok := false
	for i in 120:
		await process_frame
		if notice.text.contains("下达任务成功") and int(_d.orders.next_id) == base_next + 1:
			done_ok = true
			break
	check(done_ok, "权威回执到达后平板刷新并显示下达成功，真实军令簿版本 %d -> %d" % [base_next, int(_d.orders.next_id)])
	check(int(_d.ships[&"qiming_guard_c"].order_id) == base_next and notice.text.contains("命令 #%d" % base_next), "真实卫队 C 舰被军令 #%d 预留，面板显示命令编号" % base_next)
	check(int(_runtime.local_snapshot.get("orders_next_id", -1)) == base_next + 1, "房主本地快照同步新军令簿版本 %d" % (base_next + 1))
	_panel.queue_free()
	await process_frame
	# ---- 退出：系统菜单返回标题会退出房间并停服；房主本地会话保留 ----
	var external: Variant = ExternalUiScene.instantiate()
	root.add_child(external)
	for i in 8:
		await process_frame
	external.call("_return_home")
	for i in 40:
		await process_frame
		if current_scene != null and current_scene.name == "StartPage":
			break
	check(current_scene != null and current_scene.name == "StartPage", "系统菜单返回标题成功切换回标题页")
	check(RpgSession.net_mode() == &"off" and RpgSession.net_runtime_or_null() == null, "返回标题时自动退出多人房间并停止监听")
	check(RpgSession.state == _s, "房主返回标题后本地 RPG 会话状态保留（可继续游戏）")
	# ---- 房间页「返回标题」按钮：从标题页再进房间页并返回 ----
	SceneManager.change_scene("rpg_net_room_page")
	for i in 20:
		await process_frame
		if current_scene != null and current_scene.name == "RpgNetRoomPage":
			break
	var page2 := current_scene
	check(page2 != null and page2.name == "RpgNetRoomPage", "可再次进入房间页")
	page2.call("_on_back_pressed")
	for i in 20:
		await process_frame
		if current_scene != null and current_scene.name == "StartPage":
			break
	check(current_scene != null and current_scene.name == "StartPage" and RpgSession.net_mode() == &"off", "房间页「返回标题」退出房间并回到标题页")
	RpgSession.reset()
	done("rpg_net_room_ui")

func _snapshot_row(snap: Dictionary, ship_id: StringName) -> Dictionary:
	for row in snap.get("ships", []):
		if row is Dictionary and StringName(row.get("id", &"")) == ship_id:
			return row
	return {}

func _select_index(opt: OptionButton, index: int) -> void:
	if index >= 0 and index < opt.item_count:
		opt.select(index)
		opt.item_selected.emit(index)
