class_name CivicReputation
extends RefCounted

## 谁信任谁：本地影响力、股权控制、外交授权不读此表。只有有责任归属的公开履约可以写入。
const ISA := &"isa"
const LIMIT := 80
const BAR := -15

var scores: Dictionary = {}
var events: Array[Dictionary] = []
var evidence: Array[String] = []

static func valid_actor(s: UniverseState, key: StringName) -> bool:
	return key==ISA or s.governance.governments.has(key) or s.equity.companies.has(key) or s.people.has(String(key))

static func actor_title(s: UniverseState, key: StringName) -> String:
	var person := s.people.get(String(key)) as PersonState
	return "ISA 民事登记处" if key==ISA else (person.title if person else s.governance.polity_name(s,key))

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
	events.push_front({"cycle":s.clock.cycle,"observer":observer,"subject":subject,"delta":now-before,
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
