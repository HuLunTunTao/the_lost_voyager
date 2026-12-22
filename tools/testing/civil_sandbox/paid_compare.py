"""Schema-3 columns for the existing paired scheduler. No second simulator or accounting logic."""
from copy import deepcopy

from audit import canonical, check
from network_bounds import preflight
from paid_audit import WAGE, quote, summarize


def assert_single_change(base, candidate, label):
    path, value=label.split("=")
    original=base
    restored=deepcopy(candidate)
    node=restored
    segments=path.split(".")
    for part in segments[:-1]:
        original, node=original[part], node[part]
    leaf=segments[-1]
    check(type(node[leaf]) is int and node[leaf]==int(value) and node[leaf]!=original[leaf],label,"changed value mismatch")
    node[leaf]=original[leaf]
    check(canonical(restored)==canonical(base),label,"undeclared change in paired scenarios")


def bounds(cfg, material=None):
    """Necessary ceilings only: same funds cannot be spent twice across a buyer's demands."""
    if "civil_payments" not in cfg:
        raise ValueError("paid bounds need a schema-3 scenario")
    b = preflight(cfg) if material is None else material
    terms=cfg["civil_payments"]
    buyers={v["payer"] for v in terms["customers"].values()}
    budgets={a:cfg["accounts"][a] for a in sorted(buyers)}
    for rid,captain in terms["captains"].items():
        if captain in buyers and cfg["routes"][rid]["capacity"]:
            # Earliest T1 dispatch; positive cargo; only completed deliveries pay wages.
            trips=(cfg["cycles"]-1)//cfg["routes"][rid]["delay"]
            budgets[captain] += WAGE * min(trips,b["route_delivered_unit_caps"][rid])
    caps={}
    for did,d in cfg["demands"].items():
        row=cfg["sites"][d["site"]]["goods"][d["item"]]
        buyer=terms["customers"][did]
        # Stock <= twice target. This most favorable one-item price is a lower bound
        # for every unit in every cart; quantities from different goods are not additive.
        cheapest=quote(row,2*row["target"],1,True)
        limit=min(budgets[buyer["payer"]]//cheapest,cfg["cycles"]*buyer["lot"],
                  b["per_demand"][did]["max_consumable_units"])
        caps[did]={"min_unit_price":cheapest,"max_paid_units":limit}
    return {**b,"paid":{"max_total_spend_by_payer":budgets,"per_demand":caps,
            "scope":"optimistic ceilings only; shared budgets; assumes neither sales nor wages will actually be funded"}}


def stats(report,cfg):
    s=summarize(report,cfg)
    s["bounds"]=bounds(cfg,s["bounds"])
    flow=s["posted_by_reason"]
    totals=s["totals"]  # existing batch emits both values and differences against this seed's baseline
    totals.update(wages=flow.get("船长工资",0), operations=flow.get("运营费",0),
                  retail_paid=sum(s["retail_spend"].values()),
                  escrow_at_close=report["final"]["balances"][cfg["civil_payments"]["escrow"]])
    spend={a:0 for a in s["bounds"]["paid"]["max_total_spend_by_payer"]}
    for d, c in cfg["civil_payments"]["customers"].items():
        paid=s["retail_spend"].get(d,0)
        spend[c["payer"]] += paid
        check(s["consumed"][d]<=s["bounds"]["paid"]["per_demand"][d]["max_paid_units"],d,"above paid quantity bound")
        totals[d+".retail_spend"]=paid
        totals[d+".unfunded_carts"]=s["unfunded_cart_attempts"].get(d,0)
    for a,n in spend.items():
        check(n<=s["bounds"]["paid"]["max_total_spend_by_payer"][a],a,"exceeds shared opening cash + wage bound")
    # Use only transfers the independent auditor has verified. Filter by actual
    # carrier account, not "gross" values (tax is not carrier income).
    costs={}
    s["completed_trips"]=[]
    for e in report["events"]:
        if e["kind"] not in {"dispatch","delivery"}:
            continue
        key=e["route"],e["trip"]
        if e["kind"]=="dispatch":
            costs[key]=sum(leg["amount"] for leg in e["legs"])
        else:
            carrier=cfg["routes"][key[0]]["carrier"]
            proceeds=sum(leg["amount"] for leg in e["legs"] if leg["dst"]==carrier)
            s["completed_trips"].append({"route":key[0],"trip":key[1],"cycle":e["cycle"],
                "outlay_including_fare":costs.pop(key),"net_receipt":proceeds})
            row=s["completed_trips"][-1]
            row["margin"]=proceeds-row["outlay_including_fare"]
    for rid,r in s["routes"].items():
        totals[rid+".completed_margin"]=r["realized_margin"]
        totals[rid+".transit_qty"]=s["cargo"][rid]["qty"]
    for site,goods in report["final"]["stock"].items():
        for good,qty in goods.items():
            totals["stock."+site+"."+good]=qty
    return s
