extends GutTest

const Contract := preload("res://scripts/rpg/save/civil_field_contract.gd")

func test_actual_civil_models_have_one_owner_per_instance_field() -> void:
	for row: Array in [["ledger", AccountLedger], ["journal", FundsJournal], ["region", RegionalState],
			["industry", IndustryOrder], ["market", StationMarketState]]:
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
	assert_false(Contract.audit_registry({"quest": []}).has("quest: 新记录未指定协议归属"))
