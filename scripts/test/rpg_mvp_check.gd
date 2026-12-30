extends "res://scripts/test/automated_check_tree.gd"

## 首版太空歌剧 RPG 切片自动化验收：
## 覆盖开始页入口、2D 空间站行走与交互、像素行走图加载、NPC 对话/任务、
## 3 重力井跃迁、动态库存定价、WeaponSlot 跨类型与规格拒装、换舰、NpcEscort 僚机护航与干净退出。

const _Assert := preload("res://scripts/test/check_assert.gd")
const _BattleScope := preload("res://scripts/entity/battle_scope.gd")

var _failures: PackedStringArray = []


func _initialize() -> void:
	_run_all.call_deferred()


func _run_all() -> void:
	# 0. 验证动态设备识别（PS / Xbox / Switch / 键鼠）与按键提示文案
	_Assert.keep(InputPrompt.classify_joy_name("DualSense Wireless Controller") == InputPrompt.JoyStyle.PLAYSTATION, "DualSense not classified as PLAYSTATION", _failures)
	_Assert.keep(InputPrompt.classify_joy_name("Xbox Series X Controller") == InputPrompt.JoyStyle.XBOX, "Xbox controller not classified as XBOX", _failures)
	_Assert.keep(InputPrompt.classify_joy_name("Nintendo Switch Pro Controller") == InputPrompt.JoyStyle.SWITCH, "Switch Pro not classified as SWITCH", _failures)
	PlayerInputService.set_prompt_device(InputPrompt.Device.JOY, InputPrompt.JoyStyle.PLAYSTATION)
	_Assert.keep(InputPrompt.slot_label(0) == "□" and InputPrompt.slot_label(1) == "△" and InputPrompt.slot_label(2) == "×" and InputPrompt.slot_label(3) == "○", "PS slot labels mismatch", _failures)
	_Assert.keep(InputPrompt.action_label(&"interact") == "×" and InputPrompt.action_label(&"space_interact") == "R1" and InputPrompt.action_label(&"tablet") == "Options" and InputPrompt.action_label(&"cancel") == "○", "PS action prompt labels mismatch", _failures)
	PlayerInputService.set_prompt_device(InputPrompt.Device.KEYBOARD)
	_Assert.keep(InputPrompt.action_label(&"interact") == "F" and InputPrompt.action_label(&"tablet") == "Tab" and InputPrompt.action_label(&"toggle_weapons") == "X", "Keyboard action prompt labels mismatch", _failures)

	# 1. 验证开始页同时保留招新入口与新增 RPG 入口
	var home_packed := load("res://scene/ui/page/start_page.tscn") as PackedScene
	_Assert.keep(home_packed != null, "start_page.tscn missing", _failures)
	if home_packed == null:
		_finish()
		return
	var home := home_packed.instantiate() as Control
	root.add_child(home)
	current_scene = home
	await process_frame
	_Assert.keep(home.get_node_or_null("Content/Stage/MenuScroll/MenuList/ChallengeButton") != null, "ChallengeButton missing on StartPage", _failures)
	_Assert.keep(PlayerInputService.current_mode() == PlayerInputService.InputMode.UI_PAGE, "StartPage should set InputMode.UI_PAGE", _failures)
	var rpg_btn := home.get_node_or_null("Content/Stage/MenuScroll/MenuList/RpgButton") as Button
	_Assert.keep(rpg_btn != null, "RpgButton missing on StartPage", _failures)
	if rpg_btn == null:
		_finish()
		return

	# 2. 点击 RPG 按钮进入启明综合空间站（2D 俯视角步行场景）
	rpg_btn.pressed.emit()
	var station := await _wait_for_scene("StationInterior") as StationInterior
	_Assert.keep(station != null, "RpgButton did not enter StationInterior", _failures)
	if station == null:
		_finish()
		return

	var avatar := station.get_avatar()
	_Assert.keep(avatar != null, "StationAvatar missing", _failures)
	var avatar_sprite := avatar.get_node_or_null("AvatarSprite") as Sprite2D
	_Assert.keep(avatar_sprite != null and avatar_sprite.texture != null and avatar_sprite.hframes == 4 and avatar_sprite.vframes == 4, "StationAvatar 4x4 girl sprite sheet not loaded", _failures)
	for iid in [&"ship_pad", &"npc_lingyin", &"trade_desk", &"npc_xingjian", &"news_board", &"npc_ajiu", &"npc_bailu"]:
		_Assert.keep(station.get_interactable(iid) != null, "missing station interactable %s" % String(iid), _failures)

	# 3. 触发 NPC 对话、资讯大屏并检验输入状态机与多模态栈隔离
	_Assert.keep(PlayerInputService.current_mode() == PlayerInputService.InputMode.STATION_WALK, "StationInterior should set InputMode.STATION_WALK", _failures)
	station.trigger_interactable(&"npc_xingjian")
	await process_frame
	_Assert.keep(station.get("_active_modal") is DialoguePanel, "xingjian did not open DialoguePanel", _failures)
	var dialogue := station.get("_active_modal") as DialoguePanel
	if dialogue != null:
		var dialogue_frame := dialogue.get_node("Frame") as Control
		var dialogue_profile := dialogue.get_node("Frame/Layout/Columns/Profile") as Control
		var dialogue_title := dialogue.get_node("Frame/Layout/Columns/Profile/Column/Title") as Label
		var dialogue_body := dialogue.get_node("Frame/Layout/Columns/Content/Body") as Label
		var dialogue_choices := dialogue.get_node("Frame/Layout/Columns/Content/Choices") as VBoxContainer
		_Assert.keep(dialogue_frame.size.x >= 1700.0, "DialoguePanel should use a wider dialog frame", _failures)
		_Assert.keep(dialogue_profile.size.x >= 360.0, "DialoguePanel should widen the profile card", _failures)
		_Assert.keep(dialogue_title.get_theme_font_size("font_size") >= 23, "DialoguePanel profile text should be larger", _failures)
		_Assert.keep(dialogue_body.get_theme_font_size("font_size") >= 26, "DialoguePanel body text should be larger", _failures)
		var first_choice: Button = null
		if dialogue_choices.get_child_count() > 0:
			first_choice = dialogue_choices.get_child(0) as Button
		_Assert.keep(
			first_choice != null and first_choice.get_theme_font_size("font_size") >= 23,
			"DialoguePanel choice text should be larger",
			_failures
		)
	_Assert.keep(PlayerInputService.current_mode() == PlayerInputService.InputMode.UI_MODAL and PlayerInputService.top_modal() == &"dialogue", "DialoguePanel should push UI_MODAL dialogue", _failures)
	# 验证多层模态栈：再压入 refit 后弹出 refit 仍保持 UI_MODAL，弹出 dialogue 才恢复 STATION_WALK
	PlayerInputService.push_modal(&"refit")
	_Assert.keep(PlayerInputService.modal_depth() == 2 and PlayerInputService.top_modal() == &"refit", "nested modal push failed", _failures)
	PlayerInputService.pop_modal(&"refit")
	_Assert.keep(PlayerInputService.current_mode() == PlayerInputService.InputMode.UI_MODAL and PlayerInputService.top_modal() == &"dialogue", "popping top modal should keep underlying dialogue modal active", _failures)
	station.close_active_modal()
	_Assert.keep(PlayerInputService.current_mode() == PlayerInputService.InputMode.STATION_WALK, "closing dialogue should restore STATION_WALK", _failures)
	station.trigger_interactable(&"news_board")
	await process_frame
	_Assert.keep(PlayerInputService.current_mode() == PlayerInputService.InputMode.UI_MODAL, "news_board should enter UI_MODAL", _failures)
	var station_tablet := station.get("_active_modal") as TabletShell
	_Assert.keep(station_tablet != null and station_tablet.active_app_id() == &"social" and station_tablet.get_active_app_node() is SocialPanel, "news_board should open social app", _failures)
	_Assert.keep(station_tablet != null and station_tablet.can_process(), "TabletShell must be processable (clickable) while unpaused in StationInterior", _failures)
	if station_tablet != null:
		station_tablet.select_app(&"profile")
		_Assert.keep(station_tablet.active_app_id() == &"profile", "TabletShell failed switching to profile", _failures)
		station_tablet.select_app(&"trade")
		_Assert.keep(station_tablet.active_app_id() == &"trade", "TabletShell failed switching to station trade app", _failures)
		station_tablet.select_app(&"refit")
		_Assert.keep(station_tablet.active_app_id() == &"refit", "TabletShell failed switching to station refit app", _failures)
	# 模拟按钮持有焦点时按 Tab，必须优先关闭平板而非被 GUI 焦点吞掉
	var tab_close := InputEventKey.new()
	tab_close.keycode = KEY_TAB
	tab_close.pressed = true
	Input.parse_input_event(tab_close)
	await process_frame
	_Assert.keep(PlayerInputService.current_mode() == PlayerInputService.InputMode.STATION_WALK, "Tab key should close tablet even when UI buttons exist", _failures)
	var tab_open := InputEventKey.new()
	tab_open.keycode = KEY_TAB
	tab_open.pressed = true
	Input.parse_input_event(tab_open)
	await process_frame
	_Assert.keep(PlayerInputService.current_mode() == PlayerInputService.InputMode.UI_MODAL and PlayerInputService.top_modal() == &"tablet", "Tab key should open tablet from StationInterior", _failures)
	var resumed := station.get("_active_modal") as TabletShell
	_Assert.keep(resumed != null and resumed.active_app_id() == &"profile", "临时交易与机库不能覆盖常驻应用恢复记录", _failures)
	station.close_active_modal()
	_Assert.keep(PlayerInputService.current_mode() == PlayerInputService.InputMode.STATION_WALK, "closing tablet should restore STATION_WALK", _failures)

	var state := RpgSession.ensure_state()
	_Assert.keep(state.accept_quest(&"quest_startup_cells"), "failed to accept quest_startup_cells", _failures)
	_Assert.keep(state.accept_quest(&"quest_rim_pirates"), "failed to accept quest_rim_pirates", _failures)
	var hire_res := state.recruit_wingmate(&"bailu")
	_Assert.keep(bool(hire_res.get("ok", false)) and state.is_wingmate_recruited(&"bailu"), "failed to recruit wingmate bailu", _failures)

	# 模拟在 STATION_WALK 下尝试触发 slot 1 激光按键，状态机必须忽略且不递增代数
	var gen_before := int(PlayerInputService._press_generations.get(&"ship_fire_slot_1", 0))
	PlayerInputService._record_just_pressed(&"ship_fire_slot_1")
	_Assert.keep(int(PlayerInputService._press_generations.get(&"ship_fire_slot_1", 0)) == gen_before, "STATION_WALK should not record ship fire press generations", _failures)

	# 4. 机库登舰出港 -> 启明港重力井战场
	station.trigger_interactable(&"ship_pad")
	var hub_ground := await _wait_for_scene("GravityWellGround") as GravityWellGround
	_Assert.keep(hub_ground != null, "undock did not enter GravityWellGround", _failures)
	if hub_ground == null:
		_finish()
		return
	await process_frame
	await process_frame
	_Assert.keep(PlayerInputService.current_mode() == PlayerInputService.InputMode.SPACE_FLIGHT, "GravityWellGround should set InputMode.SPACE_FLIGHT", _failures)
	var hub_player := hub_ground.get_player_ship() as Ship
	_check_nebula(hub_ground, state.current_well())
	var hub_hud := hub_ground.player_hud as ShipAmmoHud
	_Assert.keep(hub_player != null and hub_hud != null, "GravityWellGround did not spawn player or bind HUD", _failures)
	var overlay_layer := hub_ground.get_node_or_null("OverlayLayer")
	_Assert.keep(overlay_layer != null and overlay_layer.can_process(), "GravityWellGround OverlayLayer must be processable (clickable) while unpaused", _failures)
	# 检验 RPG 出港默认收起武器：HUD 武器槽隐藏、禁止开火
	_Assert.keep(not hub_player.weapons_armed, "RPG ship should start with weapons disarmed", _failures)
	hub_hud.refresh()
	for idx in hub_hud.slot_rows.size():
		_Assert.keep(not hub_hud.slot_rows[idx].visible, "disarmed ship HUD should hide weapon slot %d" % idx, _failures)
	var fire_cmd := ShipCommand.new()
	fire_cmd.fire_slots = [true, true, false, false]
	hub_player._try_fire(fire_cmd)
	_Assert.keep(hub_player.weapon_slots[0].ammo == hub_player.weapon_slots[0].max_ammo and hub_player.weapon_slots[1].ammo == hub_player.weapon_slots[1].max_ammo, "disarmed ship should not fire or consume ammo", _failures)

	# 展开武器：HUD 武器槽显现 -> 开火扣弹 -> 收起再展开不得免费回满弹药，且激光中断
	hub_ground.toggle_player_weapons()
	await process_frame
	_Assert.keep(hub_player.weapons_armed, "toggle_player_weapons did not arm ship", _failures)
	for idx in hub_hud.slot_rows.size():
		_Assert.keep(hub_hud.slot_rows[idx].visible, "armed ship HUD should show weapon slot %d" % idx, _failures)
	var ammo0_before := hub_player.weapon_slots[0].ammo
	var ammo1_before := hub_player.weapon_slots[1].ammo
	hub_player._try_fire(fire_cmd)
	var ammo0_after := hub_player.weapon_slots[0].ammo
	var ammo1_after := hub_player.weapon_slots[1].ammo
	_Assert.keep(ammo0_after < ammo0_before and ammo1_after < ammo1_before, "armed ship did not consume ammo on fire", _failures)
	# 收起武器应立即中断激光束，且不回满弹药；再展开后弹药保持真实值
	hub_ground.toggle_player_weapons()
	var laser_w := hub_player.weapon_slots[1].weapon as LaserWeapon
	_Assert.keep(laser_w == null or laser_w._beam == null or not laser_w._beam.is_casting, "disarming should stop active laser beam", _failures)
	hub_ground.toggle_player_weapons()
	_Assert.keep(hub_player.weapon_slots[0].ammo == ammo0_after and hub_player.weapon_slots[1].ammo == ammo1_after, "toggling weapons should preserve exact ammo without refilling", _failures)

	_Assert.keep(hub_ground.get_wingmates().size() == 1, "expected 1 recruited wingmate in GravityWellGround", _failures)
	_Assert.keep(hub_ground.get_node_or_null("WorldObjects/PlayerWingEscort") is NpcEscort, "NpcEscort missing for recruited wingmate", _failures)
	var main_station := hub_ground._station_nodes.get(&"qiming_station") as SpaceStation
	_Assert.keep(main_station != null and main_station.has_signal("ship_entered_portal"), "SpaceStation portal signal missing", _failures)

	# 验证星门打开星图本质是打开平板并切至 starmap App：慢放世界、居中、3 节点全在画布内
	hub_ground.open_starmap(true)
	await process_frame
	await process_frame
	_Assert.keep(not paused and is_equal_approx(Engine.time_scale, 0.2) and PlayerInputService.current_mode() == PlayerInputService.InputMode.UI_MODAL and PlayerInputService.top_modal() == &"tablet", "opening starmap should open TabletShell modal and slow time", _failures)
	var space_tablet := hub_ground.get("_active_modal") as TabletShell
	_Assert.keep(space_tablet != null and space_tablet.active_app_id() == &"starmap", "space starmap should be hosted inside TabletShell starmap app", _failures)
	if space_tablet != null:
		var view_rect := hub_ground.get_viewport_rect()
		var tablet_rect := space_tablet.get_tablet_frame_rect()
		var center_err := (tablet_rect.get_center() - view_rect.get_center()).length()
		var w_ratio := tablet_rect.size.x / maxf(1.0, view_rect.size.x)
		var h_ratio := tablet_rect.size.y / maxf(1.0, view_rect.size.y)
		_Assert.keep(tablet_rect.position.x >= 0.0 and tablet_rect.position.y >= 0.0 and center_err < 40.0, "tablet frame not centered in viewport: frame=%s view=%s" % [tablet_rect, view_rect], _failures)
		_Assert.keep(absf(w_ratio - 0.85) < 0.02 and absf(h_ratio - 0.85) < 0.02, "tablet should occupy 85%% of viewport, got %.3f x %.3f" % [w_ratio, h_ratio], _failures)
		var starmap := space_tablet.get_active_app_node() as StarmapPanel
		_Assert.keep(starmap != null, "starmap app node missing inside TabletShell", _failures)
		if starmap != null:
			var canvas := starmap.get_map_canvas()
			var canvas_rect := canvas.get_global_rect()
			for wid in state.wells:
				var btn := canvas.get_node_or_null("WellBtn_%s" % String(wid)) as Control
				_Assert.keep(btn != null and canvas_rect.encloses(btn.get_global_rect()), "starmap well button %s overflows map canvas" % String(wid), _failures)
	hub_ground.close_active_modal()
	await process_frame
	_Assert.keep(not paused and is_equal_approx(Engine.time_scale, 1.0) and PlayerInputService.current_mode() == PlayerInputService.InputMode.SPACE_FLIGHT, "closing tablet should restore SPACE_FLIGHT and unpause tree", _failures)

	# 5. 跃迁到赤铁矿带（先同步剩余弹药，验证跨井弹药不白送回满）-> 买电池（校验库存浮动涨价）-> 返港交付任务
	hub_ground._sync_ship_state_to_universe()
	RpgSession.enter_gravity_well(&"red_iron_belt", &"jump_gate")
	var belt_ground := await _wait_for_scene("GravityWellGround") as GravityWellGround
	_Assert.keep(belt_ground != null and state.current_well_id == &"red_iron_belt", "failed to jump to red_iron_belt", _failures)
	await process_frame
	var belt_player := belt_ground.get_player_ship() as Ship
	_check_nebula(belt_ground, state.current_well())
	_Assert.keep(belt_player != null and belt_player.weapon_slots[0].ammo <= ammo0_after + 1, "jumping gravity well should preserve weapon ammo instead of free refill", _failures)
	var iron_market := state.market_for(&"red_iron_station")
	var cell_price_before := iron_market.buy_price(&"fusion_cell")
	var buy_res := state.buy_commodity(&"red_iron_station", &"fusion_cell", 4)
	_Assert.keep(bool(buy_res.get("ok", false)) and state.cargo_qty(&"fusion_cell") == 4, "failed to buy 4 fusion_cell", _failures)
	_Assert.keep(iron_market.buy_price(&"fusion_cell") > cell_price_before, "buy price did not rise after reducing stock", _failures)
	_Assert.keep(state.quest_for(&"quest_startup_cells").status == RpgQuestState.Status.READY_TO_TURN_IN, "cell quest should be ready to turn in", _failures)

	# 校验货舱上限拦截
	var over_buy := state.buy_commodity(&"red_iron_station", &"red_iron_ore", 99)
	_Assert.keep(not bool(over_buy.get("ok", false)), "over-capacity purchase should be rejected", _failures)

	# 飞回启明港并停靠进站
	RpgSession.enter_gravity_well(&"qiming_hub", &"jump_gate")
	var hub_return := await _wait_for_scene("GravityWellGround") as GravityWellGround
	_Assert.keep(hub_return != null, "failed to return to qiming_hub", _failures)
	await process_frame
	_check_nebula(hub_return, state.current_well())
	hub_return.get_player_ship().global_position = hub_return._station.global_position + Vector2(300, 0)
	hub_return.request_dock()
	var station_again := await _wait_for_scene("StationInterior") as StationInterior
	_Assert.keep(station_again != null, "failed to dock back into StationInterior", _failures)

	# 交付星见任务，检查信用点与原始股凭证旗标
	var credits_before_turnin := state.credits
	var turnin_cells := state.turn_in_quest(&"quest_startup_cells")
	_Assert.keep(bool(turnin_cells.get("ok", false)), "failed to turn in quest_startup_cells", _failures)
	_Assert.keep(state.credits == credits_before_turnin + 950, "cell quest reward credits mismatch", _failures)
	_Assert.keep(bool(state.story_flags.get("xingjian_angel_voucher", false)), "xingjian_angel_voucher story flag not set", _failures)

	# 6. 机库改装：校验战机拒装 HEAVY、允许跨 Kind 装 LASER、换巡洋舰后允许装 HEAVY
	state.credits += 4000
	var reject_heavy := state.buy_and_equip_weapon(&"heavy_railgun", 0)
	_Assert.keep(not bool(reject_heavy.get("ok", false)), "starter fighter should reject HEAVY railgun", _failures)
	var buy_laser := state.buy_and_equip_weapon(&"overclock_laser", 0)
	_Assert.keep(bool(buy_laser.get("ok", false)), "starter fighter should accept MEDIUM overclock_laser", _failures)
	_Assert.keep(state.active_loadout().weapons[0].kind == WeaponLoadout.Kind.LASER, "slot 0 loadout not updated to LASER", _failures)

	# 验证 WeaponSlot 实例跨 Kind 切换（PROJECTILE -> LASER -> MELEE）
	var live_slot := WeaponSlot.new()
	live_slot.accepted_sizes = [WeaponLoadout.Size.LIGHT, WeaponLoadout.Size.MEDIUM]
	root.add_child(live_slot)
	live_slot.apply_definition(state.weapon_shop[0]["loadout"] as WeaponLoadout)
	_Assert.keep(live_slot.weapon is ProjectileWeapon, "WeaponSlot did not create ProjectileWeapon", _failures)
	live_slot.apply_definition(state.weapon_shop[2]["loadout"] as WeaponLoadout)
	_Assert.keep(live_slot.weapon is LaserWeapon, "WeaponSlot did not swap ProjectileWeapon -> LaserWeapon", _failures)
	live_slot.apply_definition(state.weapon_shop[3]["loadout"] as WeaponLoadout)
	_Assert.keep(live_slot.weapon is MeleeWeapon, "WeaponSlot did not swap LaserWeapon -> MeleeWeapon", _failures)
	live_slot.queue_free()

	var buy_cruiser := state.buy_or_switch_ship(&"battlecruiser")
	_Assert.keep(bool(buy_cruiser.get("ok", false)) and state.active_ship_id == &"battlecruiser", "failed to purchase/switch battlecruiser", _failures)
	_Assert.keep(state.cargo_capacity() == 45, "battlecruiser cargo capacity expected 45", _failures)
	var equip_heavy := state.buy_and_equip_weapon(&"heavy_railgun", 3)
	_Assert.keep(bool(equip_heavy.get("ok", false)), "battlecruiser should accept HEAVY railgun", _failures)

	# 7. 跃迁到碎星边缘 -> 检验巡洋舰 + 僚机；海盗只来自防务预先建档（不再进井现刷），赏金按真实受击归因。
	# 进井前在未观测的碎星边缘预置 3 艘防务海盗舰（2 个海盗团 + 1 艘同团增援），并把血量提高避免站炮在断言前抢杀。
	var defense: RpgDefense = state.defense
	var crew_a: Dictionary = defense.register_pirate(state, &"recruit", &"shattered_rim")
	_Assert.keep(bool(crew_a.get("ok", false)), "failed to pre-register defense pirate crew in shattered_rim", _failures)
	var pirate_org: StringName = StringName(crew_a.get("org_id", &""))
	# 同团增援到 3 艘（首次建档后区域进入整备冷却，不能同 tick 再建第二团）。
	for extra in [&"pirate_ship_extra_1", &"pirate_ship_extra_2"]:
		defense.register_ship(state, extra, {"org": pirate_org, "name": "海盗团增援艇", "class": &"fighter",
			"armed": true, "hp": 3000, "max_hp": 3000, "well": &"shattered_rim", "station": &"", "state": &"station"})
	var expected_pirate_keys: Array[StringName] = []
	for sid in defense.org_ships(pirate_org):
		defense.set_ship_state(state, sid, &"station", {"hp": 3000, "max_hp": 3000})
		expected_pirate_keys.append(sid)
	_Assert.keep(expected_pirate_keys.size() == 3, "expected 3 pre-registered pirate ships, got %d" % expected_pirate_keys.size(), _failures)
	# 旧危险度仍被拉高，仅用于确认进井逻辑不再读取它现刷海盗。
	state.set_danger(&"shattered_rim", 7)
	var credits_before_pirates := state.credits
	RpgSession.enter_gravity_well(&"shattered_rim", &"jump_gate")
	var rim_ground := await _wait_for_scene("GravityWellGround") as GravityWellGround
	_Assert.keep(rim_ground != null and state.current_well_id == &"shattered_rim", "failed to jump to shattered_rim", _failures)
	await process_frame
	await process_frame
	var rim_player := rim_ground.get_player_ship() as Ship
	_check_nebula(rim_ground, state.current_well())
	_Assert.keep(rim_player is BattlecruiserShip, "player did not spawn as BattlecruiserShip after buying it", _failures)
	_Assert.keep(rim_ground.get_wingmates().size() == 1, "wingmate did not follow to shattered_rim", _failures)
	var pirates := rim_ground.get_pirates().duplicate()
	_Assert.keep(pirates.size() == expected_pirate_keys.size() and not expected_pirate_keys.is_empty(),
		"expected %d pre-registered defense pirates in shattered_rim, got %d" % [expected_pirate_keys.size(), pirates.size()], _failures)
	var spawned_keys: Array[StringName] = []
	for pirate in pirates:
		if is_instance_valid(pirate):
			spawned_keys.append(_BattleScope.entity_id_of(pirate))
	for key in expected_pirate_keys:
		_Assert.keep(spawned_keys.has(key), "pre-registered pirate %s not materialized in well" % String(key), _failures)

	# 玩家真实受击归因击毁 3 艘海盗：任务完成，信用点只在交付赏金时增加 1400（无每艘 65 直接发奖）。
	for pirate in pirates:
		if is_instance_valid(pirate) and not pirate.is_dead:
			CombatDamage.apply_to(pirate, 999999.0, CombatDamage.Type.KINETIC,
				_BattleScope.make_source(&"projectile", rim_player, 0, {"attacker_key": &"player", "weapon": &"测试"}))
	await process_frame
	_Assert.keep(state.credits == credits_before_pirates, "pirate kills must not grant direct salvage credits: %d -> %d" % [credits_before_pirates, state.credits], _failures)
	_Assert.keep(state.quest_for(&"quest_rim_pirates").status == RpgQuestState.Status.READY_TO_TURN_IN, "pirate bounty quest should be ready after 3 attributed kills", _failures)
	var bounty_res := state.turn_in_quest(&"quest_rim_pirates")
	_Assert.keep(bool(bounty_res.get("ok", false)), "failed to turn in quest_rim_pirates", _failures)
	_Assert.keep(state.credits == credits_before_pirates + 1400, "pirate bounty payout should be exactly quest reward 1400: got %d" % (state.credits - credits_before_pirates), _failures)

	_finish()


func _wait_for_scene(expected_class_name: String) -> Node:
	for _i in 24:
		await process_frame
		if current_scene != null and is_instance_valid(current_scene):
			var script_obj: Variant = current_scene.get_script()
			if script_obj is Script and (script_obj as Script).get_global_name() == StringName(expected_class_name):
				return current_scene
	return null


func _check_nebula(world: GravityWellGround, well: GravityWellDef) -> void:
	var sky := world.get_node("BackgroundLayer/SpaceBackground") as SpaceBackground
	var mat := sky.shader_material()
	var config := well.nebula
	var strength := config.strength if config != null and config.enabled else 0.0
	_Assert.keep(world.nebula != config, "nebula edits would mutate the catalog", _failures)
	_Assert.keep(is_equal_approx(mat.get_shader_parameter("nebula_strength"), strength), "wrong nebula strength in %s" % well.well_id, _failures)
	if strength > 0.0:
		_Assert.keep(mat.get_shader_parameter("nebula_noise") is NoiseTexture2D, "missing nebula noise", _failures)
		_Assert.keep(mat.get_shader_parameter("nebula_tint") == config.tint, "wrong nebula tint", _failures)
		_Assert.keep(is_equal_approx(mat.get_shader_parameter("nebula_scale"), config.cloud_scale), "wrong nebula scale", _failures)
	else:
		_Assert.keep(mat.get_shader_parameter("nebula_noise") == null, "unexpected nebula texture", _failures)


func _finish() -> void:
	if _failures.is_empty():
		print("rpg_mvp_check: OK")
		finish_check(0)
	else:
		for f in _failures:
			push_error("rpg_mvp_check FAIL: %s" % f)
		finish_check(1)
