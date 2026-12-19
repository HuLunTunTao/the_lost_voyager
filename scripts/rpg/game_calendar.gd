class_name GameCalendar
extends RefCounted

## ISA 星历只是 economy.cycle 的历法投影，不是第二个计时器。
const START_YEAR := 318
const CYCLES_PER_YEAR := 360
const CYCLES_PER_QUARTER := 90


static func year_of(cycle: int) -> int:
	return START_YEAR + floori(float(cycle) / CYCLES_PER_YEAR)


static func period_of_year(cycle: int) -> int:
	return posmod(cycle, CYCLES_PER_YEAR)


static func quarter_of(cycle: int) -> int:
	return period_of_year(cycle) / CYCLES_PER_QUARTER


static func short_label(cycle: int) -> String:
	return "%d·%03d" % [year_of(cycle), period_of_year(cycle)]


static func full_label(cycle: int) -> String:
	return "星历 %d 年 · 第 %d 周期" % [year_of(cycle), period_of_year(cycle)]


static func range_label(from_cycle: int, to_cycle: int) -> String:
	if from_cycle == to_cycle:
		return short_label(from_cycle)
	return "%s → %s" % [short_label(from_cycle), short_label(to_cycle)]


static func relative_label(from_cycle: int, to_cycle: int) -> String:
	var delta := to_cycle - from_cycle
	if delta > 0:
		return "剩 %d 周期" % delta
	if delta == 0:
		return "本周期"
	return "已过 %d 周期" % -delta
