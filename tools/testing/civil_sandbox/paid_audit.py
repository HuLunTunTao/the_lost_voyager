#!/usr/bin/env python3
"""Audit a schema-3 civilian trace against its scenario, installed model and optional replay."""
import argparse
from collections import Counter, deque
import math
import json

from audit import (balances_from_legs, check, compare_replay, digest, exact, integer,
                   number, read_json)
from network_audit import reconcile, verify_identity

# Accepted business contract, not imported from the implementation being tested.
FARE, WAGE = 30, 20
TAX = "商品税 · 地方留存"


def quote(row, stock, qty, buy):
    """Native retail/origin cart subtracts units; wholesale arrival uses the next stock and sell spread."""
    def unit(n):
        scarcity = (row["target"] + 4.) / (n + 4.) * row["bias"]
        return max(1, math.floor(row["base_price"] * min(1.90, max(.45, scarcity)) + .5))
    if buy:
        return sum(unit(stock-i) for i in range(qty))
    return sum(max(1, math.floor(unit(stock+i+1) * .92)) for i in range(qty))


class Payments:
    def __init__(self, cfg):
        self.cfg, self.terms = cfg, cfg["civil_payments"]
        self.breakdown = {a:Counter() for a in cfg["accounts"]}
        self.receipts, self.retail, self.rejections = Counter(), Counter(), Counter()

    def begin(self, cycle):
        self.cycle = cycle
        self.pending = deque(sorted(self.cfg["demands"]))
        self.last_arrival = ""

    def next_customer(self, st):
        while self.pending:
            did = self.pending[0]
            d = self.cfg["demands"][did]
            n = min(st["backlog"][did], st["stock"][d["site"]][d["item"]], self.terms["customers"][did]["lot"])
            if n:
                return did, n
            self.pending.popleft()
        return None, 0

    def finish(self, st):
        exact(self.next_customer(st)[0], None, f"T{self.cycle}.missing_retail_attempt")
        owed = FARE * sum(c["qty"] > 0 for c in st["cargo"].values())
        exact(st["balances"][self.terms["escrow"]], owed, f"T{self.cycle}.escrow_liabilities")

    def post(self, e, p, st, legs):
        legs = [leg for leg in legs if leg[2]]
        seq, delta = balances_from_legs(e, [leg[:3] for leg in legs], st["ledger_sequence"], p)
        for i, (src, dst, amount, reason) in enumerate(legs):
            exact(e["legs"][i]["reason"], reason, f"{p}.legs[{i}].reason")
            self.breakdown[src][reason] -= amount
            self.breakdown[dst][reason] += amount
            self.receipts[reason] += amount
        for acct, n in delta.items():
            st["balances"][acct] += n
            check(st["balances"][acct] >= 0, p, f"overdraft: {acct}")
        st["ledger_sequence"] = seq

    def sale(self, e, p, site, payer, seller, gross, reason):
        tax = (gross * self.cfg["sites"][site]["tax_bps"] + 5000) // 10000
        for k, v in {"gross":gross, "tax":tax, "net":gross-tax}.items():
            exact(number(e,k,p),v,p+"."+k)
        return [(payer,seller,gross-tax,reason),(payer,self.cfg["treasury"],tax,TAX)]

    def observe(self, e, p, st, wants, reserved, phase):
        kind, terms, cash = e["kind"], self.terms, st["balances"]
        if kind not in {"dispatch","delivery","consume"}:
            check("legs" not in e and "ref" not in e,p,"unexpected posting on a non-transaction")
        if phase == 4:
            # Before the first dispatch could alter a retail site's stock.
            exact(self.next_customer(st)[0],None,p+".missing_retail_attempt")
        if phase == 3:
            did, qty = self.next_customer(st)
            exact(e["demand_id"],did,p+".retail_attempt")
            self.pending.popleft()
            d = self.cfg["demands"][did]
            site, item, payer = d["site"], d["item"], terms["customers"][did]["payer"]
            exact((e["site"],e["item"],e["payer"],number(e,"qty",p)),(site,item,payer,qty),p+".cart")
            row = self.cfg["sites"][site]
            gross = quote(row["goods"][item],st["stock"][site][item],qty,True)
            exact(number(e,"gross",p),gross,p+".retail_quote")
            if cash[payer] < gross:
                exact((kind,e.get("reason")),("consume_blocked","buyer_cash"),p+".unfunded_cart")
                self.rejections[did] += 1
                return
            exact(kind,"consume",p+".funded_cart")
            exact(e["ref"],f"demand/{did}/{self.cycle}",p+".ref")
            self.post(e,p,st,self.sale(e,p,site,payer,row["owner"],gross,"零售消费"))
            self.retail[did] += gross
            return
        if phase not in {2,4}:
            return
        rid = e["route"]
        r = self.cfg["routes"][rid]
        carrier, item = r["carrier"], r["item"]
        src, dst = r["origin"],r["destination"]
        seller, buyer = self.cfg["sites"][src],self.cfg["sites"][dst]
        stock = st["stock"]
        reason = None
        if phase == 2:
            check(rid > self.last_arrival,p," arrivals out of order")
            self.last_arrival = rid
            qty = st["cargo"][rid]["qty"]
            gross = quote(buyer["goods"][item],stock[dst][item],qty,False)
            if cash[buyer["owner"]] < gross:
                reason = "buyer_cash"
        else:
            need = wants(rid)
            check(need > 0,p,"dispatch without demand or with a busy slot")
            room = 2*buyer["goods"][item]["target"]-stock[dst][item]-reserved[dst][item]
            qty = min(need,r["capacity"],stock[src][item],room)
            if r["capacity"] == 0:
                reason = "capacity"
            elif stock[src][item] == 0:
                reason = "source_stock"
            elif room <= 0:
                reason = "destination_room"
            else:
                gross = quote(seller["goods"][item],stock[src][item],qty,True)
                if cash[carrier] < gross + FARE:
                    reason = "carrier_cash"
            if reason in {"capacity","source_stock","destination_room"}:
                qty = need
        exact(number(e,"qty",p),qty,p+".eligible_qty")
        if reason:
            exact((kind,e.get("action"),e.get("reason")),("blocked","delivery" if phase==2 else "dispatch",reason),p+".blocked")
            return
        if phase == 4:
            exact(kind,"dispatch",p+".funded_dispatch")
            exact(number(e,"cost",p),gross,p+".origin_quote")
            legs = [(carrier,seller["owner"],gross,"产地购货"),(carrier,terms["escrow"],FARE,"航费托管")]
        else:
            exact(kind,"delivery",p+".funded_delivery")
            legs = self.sale(e,p,dst,buyer["owner"],carrier,gross,"到港成交")
            captain = terms["captains"][rid]
            if captain:
                legs.append((terms["escrow"],captain,WAGE,"船长工资"))
            legs.append((terms["escrow"],terms["operations"],FARE-(WAGE if captain else 0),"运营费"))
        self.post(e,p,st,legs)


def summarize(report, cfg, replay=None):
    import network
    verify_identity(report,cfg,3,network.PAID_MODEL)
    if replay is not None:
        compare_replay(report,replay)
    policy = Payments(cfg)
    result = reconcile(report,cfg,policy)
    # The common gross haul margin excludes fares. Attribute fares to the same trip,
    # while distinguishing completed trips from cash tied up in outstanding cargo.
    for rid, row in result["routes"].items():
        fees = FARE * row["deliveries"]
        row["realized_margin"] -= fees
        row["in_transit_cost"] += FARE * (row["dispatches"] - row["deliveries"])
        result["carrier_freight_margin"][cfg["routes"][rid]["carrier"]] -= fees
    for key in ("realized_margin","in_transit_cost"):
        result["totals"][key] = sum(row[key] for row in result["routes"].values())
    result["totals"]["wholesale_tax"] = result["totals"]["tax"]
    result["totals"]["tax"] = policy.receipts[TAX]
    result.update(posted_by_reason=dict(policy.receipts), retail_spend=dict(policy.retail),
                  unfunded_cart_attempts=dict(policy.rejections), trace_fingerprint=digest(report),
                  scenario_sha256=report["scenario_sha256"],engine=report["engine"],replay_checked=replay is not None)
    return result


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("scenario"); p.add_argument("report"); p.add_argument("--replay")
    a = p.parse_args()
    try:
        print(json.dumps(summarize(read_json(a.report),read_json(a.scenario),read_json(a.replay) if a.replay else None),
                         ensure_ascii=False,sort_keys=True,indent=2))
    except (KeyError,TypeError,ValueError,OSError) as exc:
        p.exit(1,f"{exc}\n")
