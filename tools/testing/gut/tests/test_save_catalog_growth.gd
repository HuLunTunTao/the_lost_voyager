extends GutTest

func _ids() -> Array:
	return [["old_a", "old_b"], ["ore"], ["ferry"]]


func test_equal_catalog_and_additions_are_deterministic() -> void:
	var same := RpgSaveCatalogGrowth.plan(_ids(), [[&"old_b", &"old_a"], [&"ore"], [&"ferry"]])
	assert_eq(same.wells, [])
	var growth := RpgSaveCatalogGrowth.plan([["z", "old_b", "a", "old_a"], ["ore", "tea"], ["boat", "ferry"]], _ids())
	assert_eq(growth.wells, [&"a", &"z"])
	assert_eq(growth.commodities, [&"tea"])
	assert_eq(growth.ship_models, [&"boat"])


func test_missing_or_renamed_original_id_is_not_additive() -> void:
	assert_true(RpgSaveCatalogGrowth.plan([["old_a", "renamed"], ["ore"], ["ferry"]], _ids()).is_empty())
	assert_true(RpgSaveCatalogGrowth.plan([["old_a", "old_b"], ["tea"], ["ferry"]], _ids()).is_empty())
	assert_true(RpgSaveCatalogGrowth.plan([["old_a", "old_b"], ["ore"], ["boat"]], _ids()).is_empty())


func test_invalid_or_duplicate_id_is_rejected() -> void:
	assert_true(RpgSaveCatalogGrowth.plan(_ids(), [["old_a", &"old_a"], ["ore"], ["ferry"]]).is_empty())
	assert_true(RpgSaveCatalogGrowth.plan(_ids(), [["old_a", 4], ["ore"], ["ferry"]]).is_empty())
	assert_true(RpgSaveCatalogGrowth.plan(_ids(), [["old_a", ""], ["ore"], ["ferry"]]).is_empty())
	assert_true(RpgSaveCatalogGrowth.plan(_ids(), [["old_a", "old_b"], {}, ["ferry"]]).is_empty())


func _world() -> Dictionary:
	return {&"old_a": {"connected_wells": [&"old_b"], "stations": {&"private": {"cash": 73}}, "title": "saved"},
		&"old_b": {"connected_wells": [], "stations": {}}}


func test_new_well_uses_authored_only_and_does_not_restore_old_retired_station() -> void:
	var saved := _world()
	var authored := {&"old_a": {"connected_wells": [&"new_linked"], "stations": {&"retired": {}}},
		&"old_b": {"connected_wells": [&"old_a"], "stations": {}},
		&"new_linked": {"connected_wells": [&"old_a"], "stations": {&"new_port": {}}},
		&"new_standalone": {"connected_wells": [], "stations": {}}}
	var added: Array[StringName] = [&"new_linked", &"new_standalone"]
	var merged := RpgSaveCatalogGrowth.reconcile_world(saved, authored, added)
	assert_eq(merged[&"old_a"].title, "saved")
	assert_eq(merged[&"old_a"].stations, {&"private": {"cash": 73}})
	assert_eq(merged[&"old_a"].connected_wells, [&"old_b", &"new_linked"])
	assert_eq(merged[&"old_b"].connected_wells, [])
	assert_eq(merged[&"new_linked"], authored[&"new_linked"])
	assert_eq(merged[&"new_standalone"], authored[&"new_standalone"])
	assert_eq(saved, _world(), "old input was not modified")
	merged[&"new_linked"].stations.clear()
	assert_true(authored[&"new_linked"].stations.has(&"new_port"), "authored data was not aliased")


func test_missing_or_fabricated_world_row_is_rejected() -> void:
	var authored := _world()
	authored[&"new"] = {"connected_wells": [&"old_a"]}
	var added: Array[StringName] = [&"new"]
	var missing := _world()
	missing.erase(&"old_b")
	assert_true(RpgSaveCatalogGrowth.reconcile_world(missing, authored, added).is_empty())
	var fabricated := _world()
	fabricated[&"old_a"].connected_wells.append(&"new")
	assert_true(RpgSaveCatalogGrowth.reconcile_world(fabricated, authored, added).is_empty())
