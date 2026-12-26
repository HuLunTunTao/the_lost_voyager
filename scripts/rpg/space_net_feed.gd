class_name SpaceNetFeed
extends RefCounted

const COMMENTS := {
	"loss":["物流公司表示，失联货物已成功移出资产负债表。","@港口会计：这就是轻资产运营？"],
	"delivery":["公司发布本航次结算简报。","@星际打工人：准时送到居然也能上热搜。"],
	"shortage":["港务局呼吁理性采购。","@仓管：货架上的灰倒是不限购。"],
	"recovery":["补货已抵达，缺货预警解除。","@倒爷：我的库存突然不香了。"],
	"venture":["小明更新了路演材料。","@投资人：这次 PPT 终于有实物了。"],
	"short":["交易所披露新增空仓。","@散户：舰长是不是知道什么？"],
	"margin":["交易所完成保证金清算。","@风控：别把救生舱也抵押了。"],
	"intel":["星查查更新了代持档案。","@匿名用户：原来大家都是一家人。"],
	"attack":["航线遇袭，货运保险正在重新定价。","@乘客：说好的全程无忧呢？"]
}
const REPLIES := {
	"delivery":["@签收人：运输用了三十秒，找快递柜花了三小时。","@空港职员：先别庆祝，卸货的还没下班。"],
	"recovery":["@采购部：刚签完高价长单就到货了。","@码头小报：排队的人比货先消失了。"],
	"shortage":["@自由商贩：我这就出港，给我留个泊位。","@供应链专家：我司非常重视，正在申请扩建空货架。"],
	"loss":["@船险理赔：请船长本人携原船到场办理。","@股东：我买的是物流股，为什么每天都在看战报？"]
}
const TAGS := {
	"loss":"航运快讯","delivery":"航运简报","shortage":"市场快讯","recovery":"市场快讯",
	"venture":"创投观察","short":"交易所","margin":"交易所","intel":"星查查","attack":"安全警报",
}
var last_post: Dictionary = {}
var reply_index: Dictionary = {}

func post(s: UniverseState, event: EconomyEvent) -> void:
	var key := "%s/%s/%s" % [event.kind, event.company, event.asset if event.kind == &"attack" else &""]
	var tick := s.clock.cycle
	if event.kind in [&"delivery", &"short", &"attack"] and tick - int(last_post.get(key, -10)) < 2:
		return
	last_post[key] = tick
	var copy: Array = COMMENTS[event.kind]
	var replies: Array = [copy[1]] + REPLIES.get(event.kind, [])
	var index := int(reply_index.get(event.kind, 0))
	reply_index[event.kind] = (index + 1) % replies.size()
	s.push_news(TAGS.get(event.kind,"星网快讯"), event.title, copy[0], {
		"company":event.company, "comment":replies[index], "kind":event.kind, "amount":event.amount
	})

var _deliveries := {}

func record_delivery(event: EconomyEvent, freight: Dictionary) -> void:
	var company := String(event.company)
	var batch: Dictionary = _deliveries.get(company, {"trips":0, "quantity":0, "sale":0, "net":0})
	batch.trips += 1
	batch.quantity += int(freight.qty)
	batch.sale += int(freight.sale)
	batch.net += event.amount
	_deliveries[company] = batch

## 被吸收方本周期尚未发布的交付汇总并入存续公司，合并生效后仍按新主体出简报。
func inherit_company(from: String, to: String) -> void:
	if not _deliveries.has(from):
		return
	var earned: Dictionary = _deliveries[from]
	_deliveries.erase(from)
	if from == to:
		return
	var kept: Dictionary = _deliveries.get(to, {"trips":0, "quantity":0, "sale":0, "net":0})
	for key in kept:
		kept[key] = int(kept[key]) + int(earned.get(key, 0))
	_deliveries[to] = kept

func publish_deliveries(s: UniverseState, cycle: int) -> void:
	# 交换临时桶，再发消息，确保观察者不会读到部分简报或重复发布。
	var pending := _deliveries
	_deliveries = {}
	var ids := pending.keys()
	ids.sort()
	for id in ids:
		var row: Dictionary = pending[id]
		s.push_news("航运简报", s.equity.title(id) + " · 交付简报",
			"共完成 %d 趟载货交付，合计 %d 件；卖款 %d Cr，净损益 %+d Cr。" % [
				row.trips, row.quantity, row.sale, row.net],
			{"company":id, "kind":&"delivery", "amount":row.net,
			 "voyages":row.trips, "quantity":row.quantity, "sales":row.sale, "cycle":cycle})
