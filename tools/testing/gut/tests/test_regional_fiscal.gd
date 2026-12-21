extends GutTest

var ledger: AccountLedger
var capital: RegionalState
var destination: RegionalState

func before_each() -> void:
	ledger = AccountLedger.new()
	capital = RegionalState.new(&"capital", &"government", 200)
	destination = RegionalState.new(&"destination", &"neighbor", 300)
	for account: String in [capital.treasury,destination.treasury,"player","merchant"]:
		assert_true(ledger.open(account))
		assert_true(ledger.external(account,60,"用例起始余额"))
	capital.open_period(0,ledger.cash(capital.treasury))
	destination.open_period(0,ledger.cash(destination.treasury))

func _salary(region: RegionalState, payer: String, amount: int) -> bool:
	return RegionalState.pay_classified(ledger,region,payer,amount,RegionalState.OFFICE_EXPENSE,
		"government/economy",{"actor":"leader","decision":"政府首脑决定"})

func _investment(region: RegionalState, payer: String, amount: int) -> bool:
	return RegionalState.pay_classified(ledger,region,payer,amount,RegionalState.INFLUENCE_EXPENSE,
		"government/destination",{"actor":"leader","decision":"政府首脑决定"})

func test_public_payroll_and_investment_land_in_actual_paying_region() -> void:
	assert_true(_salary(capital,capital.treasury,15))
	assert_true(_investment(capital,capital.treasury,25))
	assert_eq(ledger.cash(capital.treasury),20)
	assert_eq(capital.activity[RegionalState.OFFICE_EXPENSE],15)
	assert_eq(capital.activity[RegionalState.INFLUENCE_EXPENSE],25)
	assert_eq(destination.activity[RegionalState.INFLUENCE_EXPENSE],0)
	var item: Dictionary = ledger.page(capital.treasury)[0]
	assert_eq(item.src,capital.treasury)
	assert_eq(item.amount,25)
	assert_eq(item.ref,"government/destination")
	assert_eq(item.reason,"区域影响力投资")
	assert_eq(item.purpose_code,RegionalState.INFLUENCE_EXPENSE)
	assert_eq(ledger.journal.history(capital.treasury)[1].purpose_code,RegionalState.OFFICE_EXPENSE)
	assert_eq(ledger.journal.actor_history("leader")[0].purpose_code,RegionalState.INFLUENCE_EXPENSE)

func test_personal_or_corporate_money_is_not_local_treasury_spend() -> void:
	assert_true(_salary(null,"player",15))
	assert_true(_investment(null,"merchant",25))
	assert_eq(ledger.cash("player"),45)
	assert_eq(ledger.cash("merchant"),35)
	assert_eq(ledger.cash(capital.treasury),60)
	assert_eq(ledger.cash(destination.treasury),60)
	assert_eq(capital.activity[RegionalState.OFFICE_EXPENSE],0)
	assert_eq(destination.activity[RegionalState.INFLUENCE_EXPENSE],0)
	assert_eq(ledger.journal.history("player")[0].src,"player")
	assert_eq(ledger.journal.history("player")[0].purpose_code,RegionalState.OFFICE_EXPENSE)
	assert_eq(ledger.journal.history("merchant")[0].src,"merchant")

func test_opening_matches_prior_close_and_new_payroll_uses_ledger_cycle() -> void:
	assert_true(_investment(capital,capital.treasury,25))
	assert_true(ledger.external(capital.treasury,9,"用例实收税款"))
	capital.activity.retained = 9
	assert_true(ledger.external(capital.treasury,-2,"用例公共服务"))
	capital.close_period(ledger.cash(capital.treasury),1,2)
	assert_eq(capital.periods[0].closing,42)
	assert_eq(capital.periods[0].opening+capital.periods[0].retained
		-capital.periods[0][RegionalState.INFLUENCE_EXPENSE]-capital.periods[0].cost,42)
	ledger.cycle = 1
	capital.open_period(ledger.cycle,ledger.cash(capital.treasury))
	assert_true(_salary(capital,capital.treasury,15))
	capital.term = 2
	capital.service = 0
	capital.tax_bps = 300
	capital.version = 5
	capital.sync_period_policy()
	assert_eq(capital.activity.opening,capital.periods[0].closing)
	assert_eq(capital.activity[RegionalState.OFFICE_EXPENSE],15)
	assert_eq(capital.activity[RegionalState.INFLUENCE_EXPENSE],0)
	assert_eq(capital.periods[0][RegionalState.OFFICE_EXPENSE],0)
	assert_eq(capital.periods[0].term,1)
	assert_eq(capital.activity.term,2)
	assert_eq(capital.activity.rate,300)
	assert_eq(capital.activity.planned,0)
	assert_eq(capital.activity.version,5)
	assert_eq(ledger.page(capital.treasury)[0].cycle,1)
	capital.close_period(ledger.cash(capital.treasury),0,0)
	assert_eq(capital.periods[1].closing,capital.periods[1].opening-15)

func test_twice_refused_payment_writes_no_cash_activity_or_ledger_entry() -> void:
	var seq := ledger.sequence
	var entries := ledger.journal.recorded
	var snapshot := capital.activity.duplicate()
	for _attempt in 2:
		assert_false(_investment(capital,capital.treasury,65))
		assert_false(_salary(capital,capital.treasury,61))
		assert_false(_salary(null,"unfunded",15))
	assert_eq(ledger.cash(capital.treasury),60)
	assert_eq(ledger.sequence,seq)
	assert_eq(ledger.journal.recorded,entries)
	assert_eq(capital.activity,snapshot)
	assert_true(_investment(capital,capital.treasury,60))
	assert_false(_investment(capital,capital.treasury,1))
	assert_eq(ledger.sequence,seq+1)
	assert_eq(capital.activity[RegionalState.INFLUENCE_EXPENSE],60)

func test_legacy_missing_categories_keep_original_amounts_and_allow_incremental_payment() -> void:
	capital.activity.erase(RegionalState.OFFICE_EXPENSE)
	capital.activity.erase(RegionalState.INFLUENCE_EXPENSE)
	capital.activity.erase("classified_from_opening")
	# 旧期余额不必能由新增分类反推。
	capital.activity.opening = 79
	capital.periods.append(capital.activity.duplicate())
	capital.periods[0].closing = 61
	assert_true(_salary(capital,capital.treasury,15))
	assert_eq(capital.activity[RegionalState.OFFICE_EXPENSE],15)
	assert_false(capital.activity.has(RegionalState.INFLUENCE_EXPENSE))
	assert_false(capital.activity.has("classified_from_opening"))
	assert_false(capital.periods[0].has(RegionalState.OFFICE_EXPENSE))
	assert_eq(capital.periods[0].closing,61)
	capital.close_period(ledger.cash(capital.treasury),0,0)
	capital.open_period(1,ledger.cash(capital.treasury))
	assert_eq(capital.periods[1].opening,79)
	assert_eq(capital.activity.opening,45)
	assert_true(capital.activity.classified_from_opening)
	assert_eq(capital.activity[RegionalState.OFFICE_EXPENSE],0)

func test_zero_existing_payment_is_not_logged_and_unclassified_rows_are_unchanged() -> void:
	var seq := ledger.sequence
	assert_true(_salary(capital,capital.treasury,0))
	assert_false(_salary(null,"missing",0))
	assert_false(_salary(capital,capital.treasury,-1))
	assert_eq(ledger.sequence,seq)
	assert_false(ledger.page(capital.treasury)[0].has("purpose_code"))
	assert_false(ledger.journal.history(capital.treasury)[0].has("purpose_code"))
	assert_eq(capital.activity[RegionalState.OFFICE_EXPENSE],0)
