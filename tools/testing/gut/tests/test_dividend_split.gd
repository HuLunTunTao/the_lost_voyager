extends GutTest


func test_equal_remainders_tie_break_by_string_id_and_zero_shares_are_dropped() -> void:
	var split: Dictionary = DividendSplit.split(2, {"alpha": 3000.0, "zeta": 3000.0, "beta": 4000.0}, 10000.0)
	assert_eq(split.order, ["beta", "alpha", "zeta"])
	assert_eq(split.parts, {"alpha": 1, "zeta": 0, "beta": 1})
	assert_eq(split.parts["zeta"], 0)


func test_larger_remainder_wins_before_tie_break() -> void:
	var split: Dictionary = DividendSplit.split(1, {"a": 2500.0, "b": 7500.0}, 10000.0)
	assert_eq(split.order, ["b", "a"])
	assert_eq(split.parts, {"a": 0, "b": 1})


func test_total_is_the_passed_denominator_and_bad_remainder_returns_empty() -> void:
	var half: Dictionary = DividendSplit.split(10, {"a": 50.0, "b": 50.0}, 100.0)
	assert_eq(half.parts, {"a": 5, "b": 5})
	assert_eq(DividendSplit.split(1, {}, 10000.0), {})
	assert_eq(DividendSplit.split(1, {"a": 10000.0, "b": 10000.0}, 10000.0), {})
	assert_eq(DividendSplit.split(10000, {"a": 10000.0}, 10000.0).parts, {"a": 10000})
