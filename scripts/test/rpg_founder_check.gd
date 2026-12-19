extends "res://scripts/test/enterprise_checks.gd"

func _run() -> void:
	for branch in ["reject","accept","stale","poor","expire","underway","no_profit"]:
		var s := UniverseState.create_new()
		fixture(s)
		var e := s.enterprise
		e.introduce(s)
		e.cooperate(s)
		var c: ConvoyState = s.economy.fleet.ships.express1
		for i in 3:
			c.history.push_back({"net":0 if branch=="no_profit" else 200})
		c.trip = 3
		e.consider(s)
		if branch=="no_profit":
			check(not e.pending(),"无利润")
			continue
		check(e.pending() and e.offer.partner==300,"未报价")
		var request: int = e.offer.id
		if branch=="expire":
			s.economy.cycle = e.offer.until
		if branch=="poor":
			s.credits = 0
		if branch=="stale":
			s.ledger.external("xiaohu",-1,"调试")
		if branch=="underway":
			s.economy.fleet.dispatch(s,c)
		var before := s.credits
		e.answer(s,"player",request,branch!="reject")
		check(not e.answer(s,"player",request,true).ok,"重复接受")
		if branch!="accept":
			check(s.credits==before and e.founded=="","未确认扣款 "+branch)
			if branch=="underway":
				check(e.offer.status=="等待靠港","在途")
				s.economy.fleet.arrive(s,c,c.trip)
				s.advance_economy(6)
				s.economy.fleet.arrive(s,c,c.trip)
				check(e.founded!="" and s.credits==900,"靠港复核")
			if branch=="reject":
				s.ledger.external("xiaohu",400,"调试")
				s.economy.cycle+=12
				c.trip+=1
				e.consider(s)
				check(e.founded!="" and not s.equity.owners[e.founded].has("player"),"拒绝后独资")
			continue
		var co := e.company(s,e.founded)
		check(s.credits==900 and s.ledger.cash(co.id)==800 and s.equity.owners[co.id].player==1500,"净出资股权")
		check(not e.top_up(s,"player",co.id,1,e.quote(s)).ok,"非同比")
		for net in [200,-300,400]:
			co.realized+=net
			s.ledger.external(co.id,net,"夹具损益")
		check(e.distributable(s,co)==300,"亏损抵扣")
		check(e.distribute(s,"xiaohu",co.id,101,e.quote(s)).ok and co.payouts.player==15 and co.payouts.xiaohu==86,"最大余数")
		check(not e.distribute(s,"xiaohu",co.id,1,e.quote(s)).ok and co.realized==300,"重复派息")
		check(not e.top_up(s,"player",co.id,100,e.quote(s)).ok,"无缺口补资")
		s.ledger.external(co.id,-500,"周转缺口")
		s.ledger.external("xiaohu",500,"储蓄")
		var hu := s.ledger.cash("xiaohu")
		var player := s.credits
		var cash := s.ledger.cash(co.id)
		var q := e.quote(s)
		check(e.top_up(s,"player",co.id,100,q).ok and s.credits==player-15 and s.ledger.cash("xiaohu")==hu-85 and s.ledger.cash(co.id)==cash+100,"同比补资")
		check(not e.top_up(s,"player",co.id,100,q).ok,"重复补资")
		s.equity.owners[co.id] = {"player":5000.0,"xiaohu":5000.0}
		s.equity.invalidate()
		var proposal_result := s.corporate_governance.propose_manager(s,co.id,&"player",&"player")
		check(proposal_result.ok,"平股可提交任免议案")
		if proposal_result.ok:
			s.corporate_governance.cast_vote(s,proposal_result.id,&"player",CompanyProposal.Vote.YES)
		check(co.manager=="xiaohu","平股单方不得任免")
		e.review(s)
		check(co.manager=="xiaohu","旧自动确认已移除")
		if proposal_result.ok:
			s.corporate_governance.advance(s)
			check(co.manager=="xiaohu" and proposal_result.proposal.status==CompanyProposal.Status.REJECTED,"平股另一方的票不可忽略")
	done("rpg_founder")
