"""Optimistic finite-horizon caps for single-good consumption, not forecasts or equilibria."""
from collections import Counter, defaultdict

from civil_oracle import LINES, DEPOTS, DEPOT_RATES


def preflight(cfg):
    """Topologically relax recipe inputs and destination import slots; ignore all money and competition."""
    horizon = cfg["cycles"]
    opening = {s: {g: x["stock"] for g,x in row["goods"].items()} for s,row in cfg["sites"].items()}
    available = Counter()
    local = defaultdict(Counter)
    for s, goods in opening.items():
        available.update(goods)
        local[s].update(goods)
    expected = {s for s,(g,_) in DEPOTS.items() if g in opening.get(s,{})}
    if set(cfg["reserves"]) != expected or any(cfg["reserves"][s] > DEPOTS[s][1] for s in expected):
        raise ValueError("preflight: missing, unlisted or over-limit native reserve")
    for site,out,inputs,_ in LINES.values():
        if out not in opening.get(site,{}):
            continue
        if not set(inputs) <= set(opening[site]):
            raise ValueError("preflight: missing input at active recipe site")
        if any(r["destination"]==site and r["item"]==out for r in cfg["routes"].values()):
            raise ValueError("preflight: incoming route overlaps local recipe output")
    release = {s: min(n, DEPOT_RATES[s] * horizon) for s,n in cfg["reserves"].items()}
    for s,n in release.items():
        good = DEPOTS[s][0]
        available[good] += n
        local[s][good] += n
    prefab = dict(available)
    routes = {}
    for rid, r in cfg["routes"].items():
        # One empty slot on T0; earliest dispatch T1, arrival T1+delay.
        # A paid delivery frees the same slot for a new dispatch in that very tick.
        cap = (horizon - 1) // r["delay"] * r["capacity"]
        routes[rid] = cap
        local[r["destination"]][r["item"]] += cap  # no reservation for any competing outlet
    lines = {k: line for k, line in LINES.items() if line[1] in opening.get(line[0], {})}
    goods = sorted({line[1] for line in lines.values()})
    pending = set(goods)
    per_line, factory_limits = {}, {}
    while pending:
        ready = [good for good in sorted(pending) if all(not (set(inputs) & pending)
                 for _,output,inputs,_ in lines.values() if output == good)]
        if not ready:
            raise ValueError("preflight cannot certify circular recipe graph")
        for good in ready:
            pending.remove(good)
            combined = 0
            for rid, (site, output, inputs, qty) in lines.items():
                if output != good:
                    continue
                limits = {"three_tick_factory": horizon // 3}
                for g, need in inputs.items():
                    limits[f"global:{g}"] = available[g] // need
                    limits[f"local_or_import:{g}"] = local[site][g] // need
                cap = min(limits.values())
                factory_limits[rid] = limits
                per_line[rid] = cap
                combined += cap * qty
                local[site][good] += cap * qty
            # Do not multiply the same global input merely because several sites have
            # the same recipe. Different outputs and competing destinations are still
            # independent optimistic envelopes, not jointly achievable allocations.
            producing = [(inputs, qty) for _,out,inputs,qty in lines.values() if out == good]
            for g in set.intersection(*(set(inputs) for inputs, _ in producing)):
                # Choose the most productive ratio among candidate recipes, rounding upper bound down.
                combined = min(combined, max(available[g] * qty // inputs[g] for inputs,qty in producing))
            available[good] += combined
    demand_caps = {}
    for did,d in cfg["demands"].items():
        g, s = d["item"], d["site"]
        caps = {"global_material": available[g], "local_or_import": local[s][g],
                "requested_max": ((horizon-1)//d["every"] + 1) * (d["qty"] + d["jitter"])}
        demand_min = ((horizon-1)//d["every"] + 1) * max(0,d["qty"] - d["jitter"])
        demand_caps[did] = {"max_consumable_units": min(caps.values()), "upper_bounds": caps,
                            "requested_min": demand_min, "unavoidable_unmet_min": max(0,demand_min-min(caps.values()))}
    req = Counter()
    for did,d in cfg["demands"].items():
        req[d["item"]] += demand_caps[did]["requested_min"]
    # Each output here has a single quantity and ingredient ratio across all producing sites.
    # Do not count opening finished goods or unprocessed finite stock as needing a new batch.
    rules = {}
    for g in goods:
        variants = [(inputs,qty) for _,output,inputs,qty in lines.values() if output==g]
        if all(v==variants[0] for v in variants):
            rules[g] = {"inputs":variants[0][0],"lot":variants[0][1]}
    needs = joint_input_needs(req,prefab,rules)
    ingredients = {g for rule in rules.values() for g in rule["inputs"]}
    shortages = {g:n-available[g] for g,n in needs.items() if g in ingredients and n>available[g]}
    return {"prefabricated_or_released":prefab, "shared_input_rules":rules,
            "inputs_needed_for_minimum_demand":dict(needs), "joint_minimum_demand_input_shortfall":shortages,
            "optimistic_only": True, "source_release_caps": release, "route_delivered_unit_caps": routes,
            "line_completed_batch_caps": per_line, "line_constraints": factory_limits,
            "per_good_units_ever_available_cap": dict(available), "per_demand": demand_caps}


def joint_input_needs(consumption, already_available, output_rules):
    """Necessary simultaneous input budget, also counting direct terminal consumption of the ingredient."""
    needed = Counter(consumption)
    for output,rule in output_rules.items():
        short=max(0,consumption.get(output,0)-already_available.get(output,0))
        lots=(short+rule["lot"]-1)//rule["lot"]
        for g,n in rule["inputs"].items():
            needed[g]+=n*lots
    return needed
