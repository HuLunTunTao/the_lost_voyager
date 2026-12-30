class_name TabletApp
extends RefCounted

# 适配已有不同根类型的页面，跨场景只传值和相对路径。
const FIELDS := {
	"organization": ["subject", "section", "_expanded", "open_case_id"],
	"defense": ["_org_id", "_tab", "_government", "_garrison_station"],
	"enterprise":
	[
		"mode",
		"selected",
		"query",
		"filter",
		"investor",
		"offset",
		"section",
		"asset",
		"trip_target",
		"_payout_choice",
		"_delivery_choice",
		"_voyage_query",
		"alert_page",
		"voyage_page",
		"voyage_filter"
	],
	"contacts": ["selected", "query", "profile_id", "open_case_id"],
	"quest": ["selected"],
	"codex": ["mode","subject","category","query","filter_id","offset","anchor","section_offset","within","tag"],
	"starmap": ["_selected_well_id"],
	"governance": ["well_id","pane","_focused_term"],
	"trade": ["_selected", "_sort_key", "_sort_ascending"],
	"refit": ["_selected_slot"],
	"funds": ["tab", "org_id", "tx_page", "org_tx_page"],
}


static func snapshot(id: StringName, view: Control) -> Dictionary:
	if view is CodexPage: view.capture_position()
	var data := {"scroll": {}}
	for key in FIELDS.get(id, []):
		data[key] = view.get(key)
	for scroller in view.find_children("*", "ScrollContainer", true, false):
		data.scroll[view.get_path_to(scroller)] = scroller.scroll_vertical
	var focus := view.get_viewport().gui_get_focus_owner()
	if focus and view.is_ancestor_of(focus):
		data.focus = view.get_path_to(focus)
	if view is StarmapPanel:
		data.map_zoom = view._zoom
		data.map_pan = view._pan
		data.map_icons = view._show_icons
	if view is SpaceNetPanel:
		data.net_tab = view.state.net_tab
		data.ticker = view.exchange.ticker
		data.subject = view.eye.subject
		data.quantity = view.exchange.quantity.value
		data.search = view.eye._query.text
		data.directory = view.eye._directory_page
		data.open_directory = view.eye._directory.visible
	elif view is SocialPanel:
		data.search = view._search_box.text
		data.page = view._page_index
		data.social_mode = str(view._mode)
		data.social_person = view._person_id
		data.social_origin = str(view._person_origin)
		data.open_case_id = view.open_case_id
	elif id == &"enterprise":
		data.draft = view.company_name.text
		data.capital = view.capital.value
	return data


static func resume(id: StringName, view: Control, data: Dictionary, fresh: bool) -> void:
	view.process_mode = Node.PROCESS_MODE_INHERIT
	view.show()
	if not fresh:
		if view is TradePanel:
			view._ticket.check_requote()
			view.refresh()
		elif view.has_method("cancel_pending"):
			view.cancel_pending()
		elif view.has_method("refresh"):
			view.refresh()
		elif view is SocialPanel:
			view._on_news()
	elif not data.is_empty():
		if view is SpaceNetPanel:
			view.select_tab(data.net_tab)
			view.exchange.select_stock(data.ticker)
			view.exchange.quantity.value = data.quantity
			view.eye.select_company(data.subject)
			view.eye._query.text = data.search
			if data.open_directory:
				view.eye._search_entities()
				view.eye._browse(data.directory)
			view.refresh()
		elif view is SocialPanel:
			var social_mode := str(data.get("social_mode", "news"))
			view._set_query(str(data.get("search", "")))
			if social_mode == "person" and not str(data.get("social_person", "")).is_empty():
				var origin := str(data.get("social_origin", "news"))
				view.open_person(str(data.get("social_person", "")))
				view._person_origin = &"people" if origin == "people" else &"news"
				var restored_case := int(data.get("open_case_id", -1))
				view.open_case_id = restored_case
				if restored_case > 0:
					view._dossier.restore_open_case(restored_case)
			elif social_mode == "people":
				view._show_people()
				view._set_query(str(data.get("search", "")))
				view.restore_search(data.page)
			else:
				view.restore_search(data.page)
		elif id == &"enterprise":
			view.company_name.text = data.draft
			view.capital.value = data.capital
			view.refresh_registration()
	if view is StarmapPanel and data.has("map_zoom"):
		view._zoom = data.map_zoom
		view._zoom_target = view._zoom
		view._pan = data.map_pan
		view.set_icons_visible(data.map_icons)
		view._layout_well_buttons()
	for path in data.get("scroll", {}):
		if view.has_node(path):
			view.get_node(path).set_deferred("scroll_vertical", data.scroll[path])

	if view is CodexPage and view.mode == "entry" and data.has("anchor"):
		view.restore_position.call_deferred(view.subject,data.anchor,data.section_offset)


static func suspend(view: Control) -> void:
	view.hide()
	view.process_mode = Node.PROCESS_MODE_DISABLED


static func back(view: Control) -> bool:
	if view is SocialPanel:
		if view._mode == &"person":
			view._close_person()
			return true
		if view._mode == &"people":
			view._show_news()
			return true
	if view.has_method("close_profile") and view.close_profile():
		return true
	if view.has_method("cancel_pending"):
		if view.pending:
			view.cancel_pending()
		elif view.mode == "register":
			view._list_all()
		elif not view.asset.is_empty():
			view._choose(view.selected, view.section if view is EnterprisePanel else 1)
		elif not view.selected.is_empty():
			view._choose("")
		else:
			return false
		return true
	return false
