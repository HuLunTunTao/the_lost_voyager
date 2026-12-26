class_name EnterpriseEventSettlement
extends RefCounted

## 先结算股权与行情，再处理创业分成，最后发布对应的交付摘要或普通新闻。
static func apply(world: UniverseState, event: EconomyEvent) -> void:
	var affected := world.equity.settle(event.company, event.amount)
	world.exchange.impact(world, event, affected)
	# 只有试航号自己的航次才推进创投轮次：星见动力若吸收其他公司，并入货船的交付不能冒充试航。
	if event.company == &"startup" and event.asset == &"trial" and event.kind in [&"delivery", &"loss"] and world.venture.active:
		var trial: ConvoyState = world.economy.fleet.ships.get(event.asset)
		if trial == null or trial.history.is_empty() or trial.history[0].qty > 0:
			world.venture.settle(world, event.amount)
	if event.kind == &"delivery" and event.asset != &"trial":
		var vessel: ConvoyState = world.economy.fleet.ships.get(event.asset)
		if vessel != null and not vessel.history.is_empty():
			world.feed.record_delivery(event, vessel.history.front())
		else:
			world.feed.post(world, event)
	else:
		world.feed.post(world, event)
