"""v2 accounting audit: route-level custody and settled margins; per-good bound checks."""
from collections import Counter, defaultdict
import hashlib

from audit import (HERE, ROOT, canonical, digest, check, exact, field, integer, number, ints,
                   balances_from_legs, enumerate_events, source_provenance, stock_change)
from civil_oracle import LINES, DEPOTS, DEPOT_RATES
from network_bounds import preflight, joint_input_needs


def reset_state(cfg):
    stock = {s:{g: row["stock"] for g,row in site["goods"].items()} for s,site in cfg["sites"].items()}
    orders = {k:{"stage":"materials","inputs":{},"batches":0} for k,(s,g,_,_) in LINES.items() if g in stock.get(s,{})}
    zero = {d:0 for d in cfg["demands"]}
    capital = sum(cfg["accounts"].values())
    return {"cycle":0, "stock":stock, "reserve":dict(cfg["reserves"]), "balances":dict(cfg["accounts"]),
            "ledger_sequence":sum(n > 0 for n in cfg["accounts"].values()), "external_net":capital,
            "sources":{"sys:opening":capital} if capital else {}, "demand":zero.copy(),"consumed":zero.copy(),
            "backlog":zero.copy(), "cargo":{r:{"qty":0,"due":0,"trip":0} for r in cfg["routes"]}, "orders":orders}


def verify_snapshot(state, snap, cycle):
    check(type(snap) is dict,f"T{cycle}","expected snapshot object")
    # Canonical encoding distinguishes integer 1 from true, which Python equality does not.
    exact(set(snap),set(state),f"T{cycle}.snapshot fields")
    for k in state:
        if canonical(state[k]) != canonical(snap[k]):
            raise ValueError(f"T{cycle}.{k}: expected {state[k]!r}, got {snap[k]!r}")


def reconcile(report, cfg, payments=None):
    state = reset_state(cfg)
    verify_snapshot(state,field(report,"opening","report"),0)
    stock, cash, cargo = state["stock"],state["balances"],state["cargo"]
    scenarios = cfg["sites"]
    reserved=defaultdict(Counter)
    periods, cycles = report["periods"],cfg["cycles"]
    check(type(periods) is list and len(periods) == cycles,"periods","wrong horizon")
    groups = enumerate_events(report,cycles)
    bounds = preflight(cfg)
    cash_open = cash.copy()
    metrics = {r:dict(dispatches=0,deliveries=0,delivered=0,paid=0,billed=0,tax=0,realized_margin=0,
                      in_transit_cost=0,stockout_periods=0,blocked={}) for r in cargo}
    breakdown={a:Counter() for a in cash}
    scheduled=sorted(cfg["routes"])
    def wants(rid):
        r=cfg["routes"][rid]; d,g=r["destination"],r["item"]
        matching=[state["backlog"][k] for k,v in cfg["demands"].items() if (v["site"],v["item"])==(d,g)]
        target=min(r["stock_goal"],sum(matching)) if matching else r["stock_goal"]
        return max(0,target-stock[d][g]-reserved[d][g]) if not cargo[rid]["qty"] else 0
    released, transformed, produced, sunk = Counter(), Counter(), Counter(), Counter()
    for t,snap in enumerate(periods,1):
        state["cycle"] = t
        progress = set()
        old_demand = state["demand"].copy()
        for k,o in state["orders"].items():
            if o["stage"] == "complete":
                o["stage"] = "materials"
            elif o["stage"] == "building":
                o["stage"] = "inspection"
                progress.add(k)
        stockouts, blocked, release_sites = set(), set(), set()
        due_routes={r for r,c in cargo.items() if c["qty"] and c["due"]<=t}
        pivot=(t-1)%len(scheduled)
        dispatch_queue=iter(scheduled[pivot:]+scheduled[:pivot])
        if payments:
            payments.begin(t)
        last_phase=-1
        for i,e in enumerate(groups[t]):
            p = f"T{t}.events[{i}]"; kind = field(e,"kind",p)
            action=e.get("action") if kind=="blocked" else kind
            if payments and action=="consume_blocked":
                action="consume"
            phase={"demand":0,"source_release":1,"batch_started":1,"batch_completed":1,"delivery":2,"consume":3,"dispatch":4}.get(action,-1)
            check(phase>=0 and phase>=last_phase,p,"unknown action or inconsistent cycle phase")
            last_phase=phase
            if payments:
                payments.observe(e,p,state,wants,reserved,phase)
                if kind=="consume_blocked":
                    continue
            if action=="dispatch":
                expected=next((r for r in dispatch_queue if wants(r)),None)
                exact(e["route"],expected,p+".dispatch_due")
            elif action=="delivery":
                check(e["route"] in due_routes,p,"missing cargo or repeated arrival attempt")
                due_routes.remove(e["route"])
            q = None if kind == "batch_started" else integer(field(e,"qty",p),p+".qty",1)
            if kind == "source_release":
                s = e["site"]; check(s in state["reserve"],p,"unknown active reserve")
                item = DEPOTS[s][0]; exact(e["item"],item,p+".item")
                check(q<=DEPOT_RATES[s] and s not in release_sites,p,"source release exceeds one native tick")
                release_sites.add(s)
                state["reserve"][s] -= q
                check(state["reserve"][s]>=0,p,"finite source overdraft")
                stock[s][item] += q; released[item]+=q
            elif kind in ("batch_started","batch_completed"):
                k = e["recipe"]; check(k in state["orders"] and k not in progress,p,"unknown or twice advanced line")
                site,out,needs,lot = LINES[k]; o=state["orders"][k]
                exact(e["site"],site,p+".site"); progress.add(k)
                if kind == "batch_started":
                    exact(o["stage"],"materials",p+".stage")
                    exact(ints(e["inputs"],p+".inputs"),needs,p+".inputs")
                    for g,n in needs.items():
                        stock[site][g] -= n
                        check(stock[site][g]>=0,p,f"overdraft {site}/{g}")
                    o.update(stage="building",inputs=needs.copy())
                else:
                    exact(o["stage"],"inspection",p+".stage")
                    exact(e["item"],out,p+".item"); exact(q,lot,p+".batch_qty")
                    stock[site][out] += q; produced[out]+=q; transformed.update(needs)
                    o.update(stage="complete",inputs={},batches=o["batches"]+1)
            elif kind in ("demand","consume"):
                d=e["demand_id"]; check(d in cfg["demands"],p,"unknown end buyer")
                spec=cfg["demands"][d]; s,g = spec["site"],spec["item"]
                exact(e["site"],s,p+".site"); exact(e["item"],g,p+".item")
                if kind=="demand":
                    state["demand"][d] += q; state["backlog"][d] += q
                else:
                    state["consumed"][d] += q; state["backlog"][d] -= q
                    stock[s][g] -= q; sunk[g] += q
                    check(stock[s][g]>=0 and state["backlog"][d]>=0,p,"unfunded inventory or demand overdraft")
            elif kind in ("dispatch","delivery","blocked"):
                rid=field(e,"route",p); check(rid in cfg["routes"],p,"unknown route")
                r=cfg["routes"][rid]; m=metrics[rid]; c=cargo[rid]
                s,d,g,firm = r["origin"],r["destination"],r["item"],r["carrier"]
                exact(e["item"],g,p+".item")
                if kind=="blocked":
                    action,reason=e["action"],e["reason"]; key=f"{action}:{reason}"
                    check((action,reason) in BLOCKED and (rid,action) not in blocked,p,"unknown or duplicate blocked operation")
                    blocked.add((rid,action))
                    exact(e["trip"],c["trip"]+(action=="dispatch"),p+".blocked.trip")
                    if reason=="capacity":
                        exact(r["capacity"],0,p+".capacity")
                    if reason=="source_stock":
                        check(action=="dispatch" and not c["qty"] and stock[s][g]==0,p,"not a source stockout")
                        stockouts.add(rid)
                    if action=="delivery":
                        check(c["qty"] and t>=c["due"],p,"blocked nonexistent or early arrival")
                    m["blocked"][key]=m["blocked"].get(key,0)+1
                    continue
                exact(e["origin"],s,p+".origin"); exact(e["dest"],d,p+".dest")
                shipment = integer(e["trip"],p+".trip",1)
                if kind=="dispatch":
                    exact(c["qty"],0,p+".empty_slot"); exact(shipment,m["dispatches"]+1,p+".trip")
                    exact(e["due"],t+r["delay"],p+".due"); check(q<=r["capacity"] and q<=stock[s][g],p,"cargo exceeds slot/stock")
                    amount=integer(e["cost"],p+".cost",1); stock[s][g]-=q
                    c.update(qty=q,due=e["due"],trip=shipment)
                    reserved[d][g]+=q
                    check(reserved[d][g]+stock[d][g]<=2*scenarios[d]["goods"][g]["target"],p,"destination is overbooked")
                    m["dispatches"]+=1; m["paid"]+=amount; m["in_transit_cost"]=amount
                    breakdown[firm]["purchases_for_haul"]-=amount
                    breakdown[scenarios[s]["owner"]]["sales_at_origin"]+=amount
                    legs=[(firm,scenarios[s]["owner"],amount)]
                    suffix="buy"
                else:
                    exact(c["qty"],q,p+".qty"); exact(c["trip"],shipment,p+".trip")
                    check(t>=c["due"],p,"early settlement")
                    gross,tax,net=(number(e,k,p) for k in ("gross","tax","net"))
                    exact(tax,(gross*scenarios[d]["tax_bps"]+5000)//10000,p+".tax")
                    exact(net+tax,gross,p+".invoice")
                    payer=scenarios[d]["owner"]
                    legs=[(payer,firm,net),(payer,cfg["treasury"],tax)]
                    stock[d][g]+=q; reserved[d][g]-=q; c.update(qty=0,due=0)
                    m["deliveries"]+=1; m["delivered"]+=q; m["billed"]+=gross; m["tax"]+=tax
                    m["realized_margin"]+=net-m["in_transit_cost"]; m["in_transit_cost"]=0
                    breakdown[payer]["destination_purchases"]-=gross
                    breakdown[firm]["net_receipts_for_haul"]+=net
                    breakdown[cfg["treasury"]]["tax_receipts"]+=tax
                    suffix="sale"
                exact(e["ref"],f"{rid}/{shipment}/{suffix}",p+".ref")
                if payments:
                    continue  # extended postings already reconciled, including escrow
                state["ledger_sequence"],delta=balances_from_legs(e,[l for l in legs if l[2]],state["ledger_sequence"],p)
                for account,n in delta.items():
                    cash[account]+=n
                    check(cash[account]>=0,p,"account overdraft")
            else:
                raise ValueError(f"{p}: unknown event kind {kind!r}")
        check(not due_routes,f"T{t}.arrival_due","missing arrival or failed-payment notice")
        check(not any(wants(r) for r in dispatch_queue),f"T{t}.dispatch_due","missing dispatch or blocker")
        for r in stockouts:
            metrics[r]["stockout_periods"] += 1
        for did,spec in cfg["demands"].items():
            added=state["demand"][did]-old_demand[did]
            if (t-1)%spec["every"]==0:
                check(max(0,spec["qty"]-spec["jitter"])<=added<=spec["qty"]+spec["jitter"],f"T{t}.{did}","outside seeded demand band")
            else:
                exact(added,0,f"T{t}.{did}.schedule")
        for s,goods in stock.items():
            for g,n in goods.items():
                check(n+reserved[s][g]<=2*scenarios[s]["goods"][g]["target"],f"T{t}.{s}.{g}","market + incoming exceeds room")
        if payments:
            payments.finish(state)
        verify_snapshot(state,snap,t)
    verify_snapshot(state,report["final"],cycles)
    for r,m in metrics.items():
        check(m["delivered"]<=bounds["route_delivered_unit_caps"][r],r,"deliveries exceed optimistic slot bound")
    for k,o in state["orders"].items():
        check(o["batches"]<=bounds["line_completed_batch_caps"][k],k,"output exceeds optimistic batch bound")
    for k,n in state["consumed"].items():
        check(n<=bounds["per_demand"][k]["max_consumable_units"],k,"consumption exceeds input, route or horizon bound")
    for g,n in sunk.items():
        check(n <= bounds["per_good_units_ever_available_cap"].get(g,0),g,"consumer outflow exceeds global material cap")
    actual_needs = joint_input_needs(sunk,bounds["prefabricated_or_released"],bounds["shared_input_rules"])
    for g,n in actual_needs.items():
        check(n<=bounds["per_good_units_ever_available_cap"][g],g,"joint consumption violates the shared input envelope")
    if payments:
        breakdown = payments.breakdown
    for a,flows in breakdown.items():
        exact(cash[a]-cash_open[a],sum(flows.values()),a+".cash_source_breakdown")
    gross_by_good, carrier_margin = Counter(),Counter()
    for r,m in metrics.items():
        spec=cfg["routes"][r]
        gross_by_good[spec["item"]]+=m["delivered"]
        carrier_margin[spec["carrier"]]+=m["realized_margin"]
    totals = {key:sum(v[key] for v in metrics.values()) for key in
              ("dispatches","deliveries","tax","realized_margin","in_transit_cost","stockout_periods")}
    return {"bounds":bounds,"routes":metrics,"cash_change_breakdown":{a:dict(v) for a,v in breakdown.items()},"delivered_by_good":dict(gross_by_good),"carrier_freight_margin":dict(carrier_margin),"totals":totals,"requested":state["demand"],"consumed":state["consumed"],
            "unmet":state["backlog"],"cash_changes":{k:cash[k]-cash_open[k] for k in cash},"wip":state["orders"],
            "raw_released":dict(released),"completed_recipe_inputs":dict(transformed),"completed_recipe_outputs":dict(produced),
            "consumer_sinks":dict(sunk),"stock_change_by_site":stock_change(report["opening"]["stock"],stock),
            "reserve_remaining":state["reserve"],"cargo":cargo,
            "opening_external_cash":state["sources"],"runtime_external_cash_change":0,
            "verified_runtime_ledger_legs":state["ledger_sequence"]-report["opening"]["ledger_sequence"]}


BLOCKED={("dispatch",s) for s in ("source_stock","carrier_cash","destination_room","capacity")} | {("delivery","buyer_cash")}


def verify_identity(report,cfg,schema,model):
    import network
    network.validate(cfg)
    exact("civil_payments" in cfg, schema == 3, "scenario.payment_schema")
    exact(canonical(report["scenario"]),canonical(cfg),"network.scenario")
    exact(report["scenario_sha256"],digest(cfg),"network.scenario_sha256")
    exact(integer(report["schema_version"],"schema_version"),schema,"schema_version")
    for k in ("cycles","seed"):
        exact(integer(report[k],k),cfg[k],k)
    source_provenance(report,model)
    support={network.SUPPORT:hashlib.sha256((ROOT/network.SUPPORT).read_bytes()).hexdigest()}
    exact(report["support_sha256"],support,"network.support_sha256")
    check(type(report.get("engine")) is str and report["engine"],"report.engine","missing engine identity")
    exact(report["driver_sha256"],hashlib.sha256((HERE/"network.py").read_bytes()).hexdigest(),"network.driver_sha256")


def summarize(report,cfg):
    import network
    verify_identity(report,cfg,2,network.MODEL)
    result=reconcile(report,cfg)
    result.update(scenario_sha256=report["scenario_sha256"],trace_fingerprint=digest(report),engine=report["engine"])
    return result
