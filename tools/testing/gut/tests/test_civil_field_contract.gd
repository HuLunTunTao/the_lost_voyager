extends GutTest

const Contract := preload("res://scripts/rpg/save/civil_field_contract.gd")

func test_actual_civil_models_have_one_owner_per_instance_field() -> void:
	for row: Array in [["ledger", AccountLedger], ["journal", FundsJournal], ["region", RegionalState],
			["industry", IndustryOrder], ["market", StationMarketState],
			["quest", RpgQuestState], ["request", TabletOpenRequest]]:
		assert_eq(Contract.audit_script(row[0], row[1]), PackedStringArray(), row[0])

func test_undeclared_or_removed_property_fails_without_changing_wire_format() -> void:
	var before := String(Contract.PERSISTED.ledger)
	var fields := before.split(" ")
	fields.append("unreviewed_income")
	assert_eq(Contract.audit_names("ledger", fields),
		PackedStringArray(["ledger/unreviewed_income: 未声明状态归属"]))
	fields.remove_at(fields.find("sequence"))
	assert_true(Contract.audit_names("ledger", fields).has("ledger/sequence: 已声明但脚本不存在"))
	assert_eq(String(Contract.PERSISTED.ledger), before)

func test_runtime_lease_and_author_objects_are_not_persisted_by_reflection() -> void:
	assert_false("physical" in String(Contract.PERSISTED.convoy).split(" "))
	assert_true(Contract.RUNTIME.convoy.has("physical"))
	assert_true("remaining" in String(Contract.PERSISTED.convoy).split(" "))
	assert_false("profile" in String(Contract.PERSISTED.government).split(" "))
	assert_eq(Contract.AUTHOR_REFERENCES.government.profile, "profile_id")
	assert_eq(Contract.extra_wire_count("government"), 1)
	assert_eq(Contract.extra_wire_count("ledger"), 0)
	assert_true(Contract.ENVELOPE.economy.has("rng"))
	assert_true(Contract.DERIVED.equity.has("_investments"))

func test_new_registry_tag_cannot_bypass_the_contract_by_omission() -> void:
	var errors := Contract.audit_registry({"unassigned_record": [AccountLedger, Contract.PERSISTED.ledger]})
	assert_true(errors.has("unassigned_record: 新记录未指定协议归属"))
	assert_false(Contract.audit_registry({"organization": []}).has("organization: 新记录未指定协议归属"))

func test_root_projections_never_shadow_their_persistent_authority() -> void:
	var omitted := PackedStringArray(["credits", "_stations", "_station_wells", "_knowledge",
		"wells", "commodities", "factions", "universe_key"])
	var facts := PackedStringArray(["ledger", "markets", "_station_serial", "_retired_station_ids", "_control_overrides"])
	var source: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tests/root_fields.json"))
	assert_eq(Contract.audit_root_projection(PackedStringArray(source.declared), PackedStringArray(source.persisted)),
		PackedStringArray(), "actual root declarations and actual registered wire row")
	var declared := omitted + facts
	assert_eq(Contract.audit_root_projection(declared, facts), PackedStringArray())
	for field in omitted:
		var persisted := facts.duplicate()
		persisted.append(field)
		var errors := Contract.audit_root_projection(declared, persisted)
		assert_eq(errors.size(), 1)
		assert_string_contains(errors[0], "universe/" + field + ":")
	for field in facts:
		var missing := facts.duplicate()
		missing.remove_at(missing.find(field))
		assert_eq(Contract.audit_root_projection(declared, missing).size(), 1, field)
		var duplicate := facts.duplicate()
		duplicate.append(field)
		assert_eq(Contract.audit_root_projection(declared, duplicate).size(), 1, field)
	assert_true(Contract.ROOT_ENVELOPE.has("wells"), "mutable station/world overlay must survive")
	assert_false(Contract.ROOT_AUTHORED.has("wells"), "well placements are not immutable templates")


func test_bookmark_snapshot_is_detached_and_wire_compatible() -> void:
	var book := preload("res://scripts/rpg/knowledge/knowledge_bookmarks.gd").new()
	var fields := Contract._script_names(book.get_script())
	assert_true(fields.has("favorites") and fields.has("recent"))
	for values: Array in [[], ["station:银环", "old:not_in_current_catalog", "station:银环"]]:
		book.favorites.assign(values)
		book.recent.assign(values)
		var old_wire := {"favorites":Array(book.favorites), "recent":Array(book.recent)}
		var saved := book.snapshot()
		assert_eq(var_to_bytes(saved), var_to_bytes(old_wire), "exact old dictionary, element types and order")
		book.toggle_key("new"); book.remember_key("new")
		assert_eq(saved.favorites, values)
		assert_eq(saved.recent, values)
		saved.favorites.append("snapshot-only")
		assert_false(book.favorites.has("snapshot-only"))


func test_bookmark_restore_validates_both_lists_before_publishing() -> void:
	var book := preload("res://scripts/rpg/knowledge/knowledge_bookmarks.gd").new()
	book.toggle_key("original")
	book.remember_key("visited")
	var view := book.favorites
	assert_false(book.restore(["new"], ["valid", 9]))
	assert_eq(view, ["original"])
	assert_eq(book.recent, ["visited"])
	assert_false(book.restore("not an array", []))
	var input := ["legacy", "legacy", "missing:article"]
	assert_true(book.restore(input, []))
	input.clear()
	assert_eq(view, ["legacy", "legacy", "missing:article"], "preserve legacy order, duplicates and unknown keys")
	assert_true(book.restore(book.recent, book.favorites), "allow aliased input views")
	assert_eq(view.size(), 0)
	assert_eq(book.recent, ["legacy", "legacy", "missing:article"])


func test_notification_links_reject_bad_rows_and_missing_indexes_before_resolving() -> void:
	var Links := preload("res://scripts/rpg/tablet/notification/tablet_notification_links.gd")
	var rows: Array[Dictionary] = [
		{"id": 1, "target": TabletOpenRequest.new(&"quest", &"notice", "quest_rim_pirates"), "pending": true, "read": false},
		{"id": 2, "target": TabletOpenRequest.new(&"trade", &"notice"), "pending": false, "read": true},
	]
	var refs := {"_active": {"a": 1}, "_offers": {7: 2}, "_meetings": {}}
	var resolved: Dictionary = Links.resolve(rows, 2, refs)
	assert_eq(resolved.size(), 3)
	assert_true(is_same(resolved["_active"]["a"], rows[0]))
	assert_true(is_same(resolved["_offers"][7], rows[1]))
	assert_true(resolved["_meetings"].is_empty())
	var duplicate: Dictionary = rows[0].duplicate()
	duplicate.id = 2
	var duplicate_rows: Array[Dictionary] = [rows[0], rows[1], duplicate]
	assert_eq(Links.resolve(duplicate_rows, 2, refs), {}, "duplicate id")
	var zero: Dictionary = rows[0].duplicate()
	zero.id = 0
	var zero_rows: Array[Dictionary] = [zero]
	assert_eq(Links.resolve(zero_rows, 2, refs), {}, "non-positive id")
	var future: Dictionary = rows[0].duplicate()
	future.id = 3
	var future_rows: Array[Dictionary] = [future]
	assert_eq(Links.resolve(future_rows, 2, refs), {}, "id beyond serial")
	var bad_target: Dictionary = rows[0].duplicate()
	bad_target.target = {}
	var bad_target_rows: Array[Dictionary] = [bad_target]
	assert_eq(Links.resolve(bad_target_rows, 2, refs), {}, "target must be TabletOpenRequest")
	var bad_pending: Dictionary = rows[0].duplicate()
	bad_pending.pending = 1
	var bad_pending_rows: Array[Dictionary] = [bad_pending]
	assert_eq(Links.resolve(bad_pending_rows, 2, refs), {}, "pending must be bool")
	var bad_read: Dictionary = rows[0].duplicate()
	bad_read.read = "false"
	var bad_read_rows: Array[Dictionary] = [bad_read]
	assert_eq(Links.resolve(bad_read_rows, 2, refs), {}, "read must be bool")
	for missing in ["_active", "_offers", "_meetings"]:
		var partial := refs.duplicate()
		partial.erase(missing)
		assert_eq(Links.resolve(rows, 2, partial), {}, "missing " + missing)
	var list_index := {"_active": {"a": 1}, "_offers": {7: 2}, "_meetings": []}
	assert_eq(Links.resolve(rows, 2, list_index), {}, "index must be a dictionary")
	var unknown := {"_active": {"a": 1}, "_offers": {7: 2}, "_meetings": {8: 999}}
	assert_eq(Links.resolve(rows, 2, unknown), {}, "unknown id")
	assert_eq(Links.resolve(rows, 2, {}), {}, "empty dictionary is a failure")
	var empty := {"_active": {}, "_offers": {}, "_meetings": {}}
	assert_eq(Links.resolve(rows, 2, empty), empty, "three empty maps are valid")
	var no_rows: Array[Dictionary] = []
	assert_eq(Links.resolve(no_rows, 2, empty), empty, "no entries with empty indexes")
