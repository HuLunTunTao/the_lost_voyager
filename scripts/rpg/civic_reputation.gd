class_name CivicReputation
extends RefCounted

## 谁信任谁：本地影响力、股权控制、外交授权不读此表。公开履约与可归责的袭商事件写入有向评分。
## 军事组织与 RpgDefense 登记的海盗/犯罪组织也可作为观察方或对象；评分方向、[-100,100] 范围与原因明细不变。
const ISA := &"isa"
const LIMIT := 80
const BAR := -15
## 袭商案件的首击/劫货/击毁累计扣分（试调值）：船属组织与当地政府分别取最重值，只补差额。
const ATTACK_HIT_OWNER := -12
const ATTACK_HIT_GOVERNMENT := -8
const ATTACK_LOOT_OWNER := -16
const ATTACK_LOOT_GOVERNMENT := -12
const ATTACK_DESTROYED_OWNER := -20
const ATTACK_DESTROYED_GOVERNMENT := -16

var scores: Dictionary = {}
var events: Array[Dictionary] = []
var evidence: Array[String] = []

static func valid_actor(s: UniverseState, key: StringName) -> bool:
	if key == ISA or s.governance.governments.has(key) or s.equity.companies.has(key) or s.people.has(String(key)):
		return true
	if s.military.has(key):
		return true
	var d: Variant = OrganizationAccess.defense_of(s)
	return d != null and d.has_actor(key)

static func actor_title(s: UniverseState, key: StringName) -> String:
	var person := s.people.get(String(key)) as PersonState
	if person != null:
		return person.title
	if key == ISA:
		return "ISA 民事登记处"
	if s.military.has(key):
		return s.military[key].title
	var d: Variant = OrganizationAccess.defense_of(s)
	if d != null and d.orgs.has(key):
		return String(d.orgs[key].get("title", String(key)))
	return s.governance.polity_name(s, key)

func rating(observer: StringName, subject: StringName) -> int:
	return int(scores.get(observer,{}).get(subject,0))

func permits(observer: StringName, subject: StringName) -> bool:
	return rating(observer,subject)>BAR

func record(s: UniverseState, observer: StringName, subject: StringName, amount: int, reason: String, ref: String) -> bool:
	if not valid_actor(s,observer) or not valid_actor(s,subject) or observer==subject or amount==0 			or absi(amount)>20 or reason.is_empty() or ref.is_empty():
		return false
	var key := "%s/%s/%s" % [observer,subject,ref]
	if evidence.has(key): return false
	evidence.push_back(key)
	if evidence.size()>512: evidence.pop_front()
	if not scores.has(observer): scores[observer] = {}
	var before := rating(observer,subject)
	var now := clampi(before+amount,-100,100)
	scores[observer][subject] = now
	var cycle := 0
	if s != null and s.clock != null:
		cycle = s.clock.cycle
	events.push_front({"cycle":cycle,"observer":observer,"subject":subject,"delta":now-before,
		"score":now,"reason":reason,"ref":ref})
	if events.size()>LIMIT: events.pop_back()
	return true

func public_contract(s: UniverseState, holder: StringName, seller: StringName, fulfilled: bool, ref: String) -> void:
	var reason := "公共补给按期交付" if fulfilled else "经理主动撤回已承接的公共补给"
	var amount := 12 if fulfilled else -18
	record(s,holder,seller,amount,reason,ref)
	record(s,ISA,seller,amount,reason,ref)
	var company := s.enterprise.company(s,seller)
	if company and not company.manager.is_empty() and company.manager!=String(seller):
		record(s,holder,StringName(company.manager),amount,reason,ref)

func direction_rows(subject: StringName, as_observer: bool) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if as_observer:
		for key in scores.get(subject,{}):
			result.append({"party":key,"score":rating(subject,key)})
	else:
		for key in scores:
			if scores[key].has(subject):
				result.append({"party":key,"score":rating(key,subject)})
	result.sort_custom(func(a: Dictionary,b: Dictionary) -> bool:
		return String(a.party)<String(b.party) if a.score==b.score else a.score>b.score)
	return result

## 某观察方对某对象最近若干条带原因的变化（含案件引用），供组织/角色详情页展示。
func history_for(observer: StringName, subject: StringName, limit: int = 8) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for item in events:
		if item.observer == observer and item.subject == subject:
			rows.append(item)
			if rows.size() >= limit:
				break
	return rows
