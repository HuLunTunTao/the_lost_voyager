class_name RackLiaison
extends RefCounted

## 三叉工程的一份实名民事联络案卷。不是首脑、一般代理权或拨款许可。
enum Phase { NONE, REVIEW, ISSUED, DENIED }
const REVIEW_TICKS := 2

var project := ""
var person: StringName
var authority: StringName
var signer: StringName
var well: StringName
var term := 0
var evidence: Array[int] = []
var phase := Phase.NONE
var filed := 0
var reviewed := 0
var hearing := 0
var referral := 0


func same_term(s: UniverseState) -> bool:
	var region := s.governance.region(well)
	return region!=null and region.holder==authority and region.term==term \
		and s.forge_refit.phase==PublicForgeRefit.Phase.COMPLETE and s.forge_refit.project_ref()==project \
		and s.forge_refit.has_completion_consent(s) and s.reputation.permits(authority,person)


func valid_state(s: UniverseState) -> bool:
	if phase==Phase.NONE:
		return project.is_empty() and person==&"" and authority==&"" and signer==&"" and well==&"" \
			and term==0 and evidence.is_empty() and filed==0 and reviewed==0 and hearing==0 and referral==0
	var r := s.governance.region(PublicForgeRefit.WELL)
	if not r or person!=&"player" or authority!=PublicForgeRefit.GOVERNMENT or signer!=PublicForgeRefit.SIGNER \
		or well!=PublicForgeRefit.WELL or project!=s.forge_refit.project_ref() or term!=s.forge_refit.term \
		or term<1 or term>r.term or s.forge_refit.phase!=PublicForgeRefit.Phase.COMPLETE \
		or phase<Phase.REVIEW or phase>Phase.DENIED or filed<s.forge_refit.completed_at or filed>s.clock.cycle \
		or evidence.size()!=3 or evidence[0]<1 or evidence[0]>=evidence[1] or evidence[1]>=evidence[2] \
		or evidence[2]>s.ledger.sequence or hearing<0 or referral<0 or (referral>0 and (hearing==0 or referral<=hearing)):
		return false
	if not s.forge_refit.retained_liaison_evidence(s,evidence,phase!=Phase.REVIEW):
		return false
	if phase==Phase.REVIEW:
		return reviewed==0 and hearing==0 and referral==0
	return reviewed>=filed+REVIEW_TICKS and reviewed<=s.clock.cycle \
		and (phase==Phase.ISSUED or (hearing==0 and referral==0))
