extends RefCounted

## 只读的通知目标校验：显式接收 state 与 request，按 app 判断目标是否仍可打开。
## 不持有会话、不连消息信号、不读取 HUD 样式或过期状态，也不改 durable inbox 的 target。
static func valid(state: UniverseState, target: TabletOpenRequest) -> bool:
	if not state or not target: return false
	if not target.station_id.is_empty() and target.station_id != state.docked_station_id: return false
	match target.app:
		&"starmap":
			return target.subject.is_empty() or state.get_well(target.subject) != null
		&"trade":
			var market := state.market_for(state.docked_station_id)
			return market != null and (target.subject.is_empty() or market.has_commodity(target.subject))
		&"refit":
			return not state.docked_station_id.is_empty()
		&"codex":
			return target.subject.is_empty() or state.knowledge().can_open(target.subject)
		&"enterprise":
			if not target.subject.is_empty() and not state.equity.visible(target.subject): return false
			if target.vessel.is_empty(): return true
			return state.tablet.messages.entries.any(func(row: Dictionary) -> bool:
				var current := row.target as TabletOpenRequest
				return row.pending and current.app == target.app and current.subject == target.subject and current.vessel == target.vessel and current.trip == target.trip)
		&"contacts":
			if target.subject.is_empty(): return target.page.is_empty()
			var person := state.people.get(target.subject) as PersonState
			if not person or not person.known: return false
			if target.page.is_empty(): return true
			return state.enterprise.inbox.any(func(offer: Dictionary) -> bool:
				return String(target.page) == str(offer.id) and offer.status in ["待答复","等待靠港"])
		&"finance":
			return target.subject.is_empty() or state.equity.visible(target.subject)
		&"governance":
			var well := target.well_id if not target.well_id.is_empty() else StringName(target.subject)
			return state.get_well(well) != null
		&"quest":
			if target.subject.is_empty(): return true
			var quest := state.quest_for(StringName(target.subject))
			return quest != null and quest.status != RpgQuestState.Status.AVAILABLE
		&"profile",&"social",&"home":
			return target.subject.is_empty()
	return false
