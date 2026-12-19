class_name TreasuryRow
extends HBoxContainer

func bind(row: Dictionary, account: String) -> void:
	var income: bool = row.dst == account
	%Cycle.text = GameCalendar.short_label(int(row.cycle))
	%Kind.text = "收入" if income else "支出"
	%Memo.text = row.reason
	%Memo.tooltip_text = String(row.ref)
	%Amount.text = ("+" if income else "") + GovernanceMoney.amount(row.amount if income else -row.amount)
	%Amount.modulate = Color("#9DE7C4") if income else Color("#FAC489")
