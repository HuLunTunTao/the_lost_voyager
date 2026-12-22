"""Independent reconciliation of traces emitted by the 青穗民用 supply-chain scenario."""
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
from run import validate as validate_scenario, SOURCES as MODEL_PATHS

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FOOD, CELL, TEA = "culture_base", "fusion_cell", "synth_milk_tea"
SOURCE, BUYER = "green_ear", "buyer_depot"
# An independent oracle for the shipped single-line scenarios; never learn a recipe
# from the allegedly correct output events. Extend deliberately when the designs change.
_LINES = {
    **{name: (site, TEA, {FOOD: 2, CELL: 1}, 4) for name, site in (
        ("green_drink", SOURCE), ("summer_drink", "summer_port"),
        ("tide_drink", "tide_port"), ("qiming_drink", "qiming_station"))},
    **{name: (site, "compute_chip", {"recovered_substrate": 2, CELL: 1}, 3) for name, site in (
        ("pier_chip", "pier_seven"), ("qiming_chip", "qiming_station"))},
    "shepherd_cell": ("shepherd", CELL, {"fusion_feedstock": 2, "red_iron_ore": 1}, 3),
}
_DEPOTS = {SOURCE: (FOOD, 900), "summer_port": (FOOD, 360), "pier_seven": ("recovered_substrate", 410)}

ACCOUNTS = {"producer", "carrier", "treasury", "buyer"}


class AuditError(ValueError):
    pass


def check(condition, path, message):
    if not condition:
        raise AuditError(f"{path}: {message}")


def obj(value, path):
    check(type(value) is dict, path, "expected object")
    return value


def integer(value, path, minimum=0):
    check(type(value) is int and value >= minimum, path, f"expected integer >= {minimum}, got {value!r}")
    return value


def exact(actual, expected, path):
    check(actual == expected, path, f"expected {expected!r}, got {actual!r}")


def canonical(data):
    return json.dumps(data, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False).encode()


def digest(data):
    return hashlib.sha256(canonical(data)).hexdigest()


def read_json(path):
    def no_duplicates(pairs):
        mapping = {}
        for key, value in pairs:
            check(key not in mapping, str(path), f"duplicate JSON field {key!r}")
            mapping[key] = value
        return mapping
    def invalid(value):
        raise AuditError(f"{path}: nonfinite value {value}")
    return json.loads(Path(path).read_text(encoding="utf-8"), object_pairs_hook=no_duplicates, parse_constant=invalid)


def field(value, key, path):
    check(key in obj(value, path), path, f"missing {key!r}")
    return value[key]


def number(value, key, path):
    return integer(field(value, key, path), f"{path}.{key}")


def ints(value, path, keys=None):
    obj(value, path)
    if keys is not None:
        exact(set(value), set(keys), path)
    return {k: integer(n, f"{path}.{k}") for k, n in value.items()}


def stock_change(opening, closing):
    return {site: {good: n - opening[site][good] for good, n in goods.items()}
            for site, goods in closing.items()}


def compare_reports(left, right, changed):
    """Only the declared numeric knobs may differ; an unrelated run is not an A/B result."""
    first, second = left["scenario"], right["scenario"]
    same = set(first) | set(second)
    diff = {key for key in same if key not in first or key not in second or first[key] != second[key]}
    exact(diff, set(changed), "comparison.scenario")
    exact(left["model_sha256"], right["model_sha256"], "comparison.model_sha256")
    exact(left["seed"], right["seed"], "comparison.seed")
    exact(left["cycles"], right["cycles"], "comparison.cycles")
    exact(left["engine"], right["engine"], "comparison.engine")
    exact(left["driver_sha256"], right["driver_sha256"], "comparison.driver_sha256")
    if "demand" not in changed or first["demand_events"]:
        demands = lambda r: [(e["cycle"], e["qty"]) for e in r["events"] if e["kind"] == "demand"]
        exact(demands(left), demands(right), "comparison.realized_demand_stream")
    return {key: [first[key], second[key]] for key in sorted(diff)}


def compare_replay(first, second):
    exact(digest(first), digest(second), "replay.fingerprint")

def snapshot(snap, cycle, scenario):
    site, good, inputs, _ = _LINES[scenario["recipe"]]
    depots = {k for k,(g,_) in _DEPOTS.items() if g in scenario["markets"].get(k,{})}
    path = f"T{cycle}"
    exact(number(snap, "cycle", path), cycle, path + ".cycle")
    stocks = obj(field(snap, "stock", path), path + ".stock")
    exact(set(stocks), set(scenario["markets"]), path + ".stock")
    for k, goods in scenario["markets"].items():
        ints(stocks[k], path + ".stock." + k, goods)
    ints(field(snap, "reserve", path), path + ".reserve", depots)
    ints(field(snap, "balances", path), path + ".balances", ACCOUNTS)
    ints(field(snap, "sources", path), path + ".sources")
    for key in ("ledger_sequence", "external_net", "demand", "consumed", "backlog", "batches"):
        number(snap, key, path)
    exact(sum(snap["balances"].values()), snap["external_net"], path + ".cash-total")
    exact(sum(snap["sources"].values()), snap["external_net"], path + ".external-total")
    exact(snap["demand"] - snap["consumed"], snap["backlog"], path + ".backlog")
    cargo = obj(field(snap, "cargo", path), path + ".cargo")
    number(cargo, "qty", path + ".cargo")
    exact(field(cargo, "item", path), good, path + ".cargo.item")
    number(cargo, "due", path + ".cargo")
    wip = obj(field(snap, "wip", path), path + ".wip")
    stage = field(wip, "stage", path)
    check(stage in ("materials", "building", "inspection", "complete"), path + ".stage", str(stage))
    actual_inputs = ints(field(wip, "inputs", path), path + ".wip.inputs")
    exact(field(wip, "recipe", path), scenario["recipe"], path + ".recipe")
    exact(actual_inputs, inputs if stage in ("building", "inspection") else {}, path + ".wip.inputs")
    return snap


def source_provenance(report, paths):
    recorded = obj(field(report, "model_sha256", "report"), "report.model_sha256")
    exact(set(recorded), set(paths), "report.model_sha256.paths")
    for rel, expected in recorded.items():
        file = ROOT / rel  # only after exact match with the runner's fixed manifest
        exact(hashlib.sha256(file.read_bytes()).hexdigest(), expected, f"report.model_sha256.{rel}")


def balances_from_legs(event, expected, last_seq, path):
    legs = field(event, "legs", path)
    check(type(legs) is list, path + ".legs", "expected ordered array")
    exact(len(legs), len(expected), path + ".legs.length")
    changes = Counter()
    for i, (actual, (src, dst, amount)) in enumerate(zip(legs, expected)):
        p = f"{path}.legs[{i}]"
        exact(number(actual, "seq", p), last_seq + i + 1, p + ".seq")
        exact(field(actual, "src", p), src, p + ".src")
        exact(field(actual, "dst", p), dst, p + ".dst")
        exact(number(actual, "amount", p), amount, p + ".amount")
        exact(field(actual, "ref", p), event["ref"], p + ".ref")
        reason = field(actual, "reason", p)
        check(type(reason) is str and reason, p + ".reason", "expected posted journal reason")
        changes[src] -= amount
        changes[dst] += amount
    return last_seq + len(legs), changes


def enumerate_events(report, cycles):
    rows = field(report, "events", "report")
    check(type(rows) is list, "events", "expected ordered array")
    result = defaultdict(list)
    previous = 1
    for i, row in enumerate(rows):
        p = f"events[{i}]"
        t = number(row, "cycle", p)
        check(previous <= t <= cycles, p + ".cycle", "cycle out of range or reordered")
        previous = t
        result[t].append(row)
    return result

def reconcile(report):
    """Start with real opening custody. Reconstruct each account and site from independent event rules."""
    scenario, cycles = report["scenario"], report["cycles"]
    opening = snapshot(field(report, "opening", "report"), 0, scenario)
    periods = field(report, "periods", "report")
    check(type(periods) is list, "periods", "expected array")
    exact(len(periods), cycles, "periods.length")
    by_cycle = enumerate_events(report, cycles)
    stock = {site: dict(goods) for site, goods in opening["stock"].items()}
    balances = Counter(opening["balances"])
    reserve = dict(opening["reserve"])
    origin, output, inputs, output_qty = _LINES[scenario["recipe"]]
    dest = scenario["route"]["destination"]
    seq = opening["ledger_sequence"]
    demand = consumed = batches = units = dispatches = deliveries = total_tax = realized = 0
    acquired = billed = delivered_cost = 0
    in_transit = cost_basis = due = 0
    active_batch = False
    blocked, stockout = Counter(), set()
    released, transformed, produced = Counter(), Counter(), Counter()
    used = set()
    for key in ("demand", "consumed", "backlog", "batches"):
        exact(opening[key], 0, "opening." + key)
    exact(opening["cargo"]["qty"], 0, "opening.cargo")
    exact(opening["wip"]["stage"], "materials", "opening.stage")

    fixed = {e["cycle"]: e["qty"] for e in scenario["demand_events"]}
    for t, now in enumerate(periods, 1):
        before_demand = demand
        snapshot(now, t, scenario)
        for index, event in enumerate(by_cycle[t]):
            p = f"T{t}.event[{index}]"
            kind = field(event, "kind", p)
            check(type(kind) is str, p + ".kind", "expected event name")
            qty = None if kind == "batch_started" else integer(field(event, "qty", p), p + ".qty", 1)
            item = None if kind == "batch_started" else field(event, "item", p)
            if kind in {"batch_started", "batch_completed"}:
                exact(field(event, "recipe", p), scenario["recipe"], p + ".recipe")
                exact(field(event, "site", p), origin, p + ".site")
            if kind in {"consume", "demand"}:
                exact(field(event, "site", p), dest, p + ".site")
            if kind == "source_release":
                site = field(event, "site", p)
                check(site in reserve, p, "unknown finite external store")
                exact(item, _DEPOTS[site][0], p + ".item")
                reserve[site] -= qty
                released[item] += qty
                stock[site][item] += qty
            elif kind == "batch_started":
                exact(ints(field(event, "inputs", p), p + ".inputs"), inputs, p + ".inputs")
                check(not active_batch, p, "second draw for an active batch")
                active_batch = True
                for good, n in inputs.items():
                    stock[origin][good] -= n
            elif kind == "batch_completed":
                exact(item, output, p + ".item")
                exact(qty, output_qty, p + ".qty")
                check(active_batch, p, "output without work in progress")
                active_batch = False
                transformed.update(inputs)  # completed batches only: unfinished inputs are still in WIP
                produced[output] += qty
                stock[origin][output] += qty
                batches += 1
            elif kind == "demand":
                exact(item, output, p + ".item")
                demand += qty
            elif kind == "consume":
                exact(item, output, p + ".item")
                consumed += qty
                stock[dest][output] -= qty
                check(consumed <= demand, p, "consumption exceeded funded buyer's requested units")
            elif kind in ("dispatch", "delivery"):
                exact(item, output, p + ".item")
                check(qty > 0, p + ".qty", "shipment cannot be empty")
                exact(field(event, "origin", p), origin, p + ".origin")
                exact(field(event, "dest", p), dest, p + ".dest")
                ref = field(event, "ref", p)
                check(type(ref) is str and ref and (kind, ref) not in used, p + ".ref", "duplicate/empty settlement ref")
                used.add((kind, ref))
                if kind == "dispatch":
                    check(not in_transit, p, "dispatch with occupied cargo")
                    check(qty <= scenario["capacity"], p, "shipment exceeds declared capacity")
                    cost_basis = number(event, "cost", p)
                    acquired += cost_basis
                    due, in_transit = number(event, "due", p), qty
                    exact(due, t + scenario["delay"], p + ".due")
                    exact(number(event, "trip", p), dispatches + 1, p + ".trip")
                    stock[origin][output] -= qty
                    dispatches += 1
                    expected = [("carrier", "producer", cost_basis)]
                else:
                    exact(qty, in_transit, p + ".shipment-units")
                    exact(number(event, "trip", p), dispatches, p + ".trip")
                    check(t >= due, p, "delivery before contracted due cycle")
                    gross, tax, net = (number(event, f, p) for f in ("gross", "tax", "net"))
                    exact(net + tax, gross, p + ".invoice")
                    exact(tax, (gross * scenario["tax_bps"] + 5000) // 10000, p + ".tax")
                    billed += gross
                    realized += net - cost_basis
                    delivered_cost += cost_basis
                    total_tax += tax
                    units += qty
                    deliveries += 1
                    stock[dest][output] += qty
                    expected = [("buyer", "carrier", net), ("buyer", "treasury", tax)]
                    in_transit = cost_basis = due = 0
                seq, changes = balances_from_legs(event, [leg for leg in expected if leg[2]], seq, p)
                balances.update(changes)
            elif kind == "blocked":
                action, reason = field(event, "action", p), field(event, "reason", p)
                exact(item, output, p + ".item")
                check((action, reason) in ALLOWED_BLOCKS, p, f"unknown blocked action/reason {action}/{reason}")
                blocked[f"{action}:{reason}"] += 1
                if reason == "source_stock":
                    check(not in_transit and demand > consumed and stock[origin][output] == 0, p, "not a source stockout")
                    stockout.add(t)
            else:
                raise AuditError(f"{p}: unknown event {kind!r}")
            check(all(n >= 0 for n in reserve.values()) and all(n >= 0 for loc in stock.values() for n in loc.values()), p, "material overdraft")
            check(all(n >= 0 for n in balances.values()), p, "cash overdraft")
        if fixed:
            exact(demand - before_demand, fixed.get(t, 0), f"T{t}.demand_schedule")
        elif (t - 1) % scenario["demand_every"] == 0:
            spread = scenario["demand_jitter"]
            check(max(0, scenario["demand"] - spread) <= demand - before_demand <= scenario["demand"] + spread,
                  f"T{t}.demand", "outside configured seeded demand band")
        else:
            exact(demand - before_demand, 0, f"T{t}.demand_schedule")
        # An omitted blocking event must not silently turn a real stockout into a zero.
        should_stockout = not in_transit and demand > consumed and scenario["capacity"] > 0 and not stock[origin][output]
        exact(t in stockout, bool(should_stockout), f"T{t}.source_stockout")
        for k, v in (("stock", stock), ("reserve", reserve), ("balances", dict(balances)),
                     ("demand", demand), ("consumed", consumed), ("backlog", demand - consumed),
                     ("batches", batches), ("ledger_sequence", seq), ("sources", opening["sources"]),
                     ("external_net", opening["external_net"])):
            exact(now[k], v, f"T{t}.{k}")
        exact(now["cargo"]["qty"], in_transit, f"T{t}.cargo.qty")
        exact(now["cargo"]["due"], due, f"T{t}.cargo.due")
        exact(now["wip"]["inputs"], inputs if active_batch else {}, f"T{t}.wip")
    final = field(report, "final", "report")
    exact(canonical(final), canonical(periods[-1] if periods else opening), "final")
    d_cash = {a: int(balances[a]) - opening["balances"][a] for a in sorted(ACCOUNTS)}
    exact(realized - cost_basis, d_cash["carrier"], "carrier.cash-vs-realized")
    exact(total_tax, d_cash["treasury"], "treasury.cash-vs-tax")
    return {"demand": demand, "consumed": consumed, "unmet": demand - consumed,
            "peak_backlog": max((s["backlog"] for s in [opening, *periods]), default=0),
            "dispatches": dispatches, "deliveries": deliveries, "delivered_units": units,
            "in_transit_units": in_transit, "in_transit_cost": cost_basis, "production_batches_completed": batches,
            "purchase_cost": acquired, "delivered_cost": delivered_cost, "buyer_paid": billed, "tax_receipts": total_tax,
            "carrier_realized_margin": realized, "carrier_cash_change": d_cash["carrier"], "cash_change_by_account": d_cash,
            "opening_external_cash": opening["sources"], "runtime_external_cash_change": final["external_net"] - opening["external_net"],
            "raw_released_internal": dict(released), "completed_recipe_inputs": dict(transformed),
            "completed_recipe_outputs": dict(produced), "end_consumer_sink_units": {output: consumed},
            "stock_change_by_site": stock_change(opening["stock"], final["stock"]), "stock_final": final["stock"],
            "reserve_opening": opening["reserve"], "reserve_final": final["reserve"],
            "wip_inputs_final": final["wip"]["inputs"], "blocked_events": dict(sorted(blocked.items())),
            "stockout_periods": len(stockout), "stockout_first_cycle": min(stockout) if stockout else None,
            "verified_runtime_ledger_legs": seq - opening["ledger_sequence"]}


ALLOWED_BLOCKS = {("dispatch", s) for s in ("source_stock", "carrier_cash", "capacity", "destination_room")} | {
    ("delivery", s) for s in ("buyer_cash", "destination_room")}

def summarize(report, requested, overrides=None):
    obj(report, "report")
    schema = field(report, "schema_version", "report")
    check(type(schema) is int and schema == 1, "report.schema_version", "unsupported trace version")
    scenario = obj(field(report, "scenario", "report"), "scenario")
    effective = {**obj(requested, "input"), **(overrides or {})}
    exact(canonical(scenario), canonical(effective), "scenario vs requested input")
    exact(field(report, "scenario_sha256", "report"), digest(scenario), "report.scenario_sha256")
    source_provenance(report, MODEL_PATHS)
    exact(field(report, "driver_sha256", "report"), hashlib.sha256((HERE / "run.py").read_bytes()).hexdigest(), "report.driver_sha256")
    validate_scenario(scenario)
    check(scenario["recipe"] in _LINES, "scenario.recipe", "no independent recipe oracle")
    origin, good, _, _ = _LINES[scenario["recipe"]]
    exact(scenario["route"]["origin"], origin, "scenario.route.origin")
    exact(scenario["route"]["item"], good, "scenario.route.item")
    engine = field(report, "engine", "report")
    check(type(engine) is str and engine, "report.engine", "missing engine identity")
    for k in ("cycles", "seed"):
        exact(number(report, k, "report"), number(scenario, k, "scenario"), "report." + k)
    opening = snapshot(field(report, "opening", "report"), 0, scenario)
    initial_stock = {site: {item: number(values, "stock", "scenario.markets") for item, values in obj(goods, site).items()}
                     for site, goods in scenario["markets"].items()}
    exact(opening["stock"], initial_stock, "opening.stock")
    exact(opening["balances"], {"producer": 0, "treasury": 0, "buyer": scenario["buyer_cash"],
                                "carrier": scenario["carrier_cash"]}, "opening.cash")
    exact(opening["reserve"], {k: n for k,(item,n) in _DEPOTS.items() if item in initial_stock.get(k,{})}, "opening.reserve")
    capital = sum(opening["balances"].values())
    exact(opening["sources"], {"sys:opening": capital} if capital else {}, "opening.sources")
    exact(opening["ledger_sequence"], sum(v > 0 for v in opening["balances"].values()), "opening.ledger_sequence")
    result = reconcile(report)
    result.update(engine=engine, scenario_id=scenario["id"], seed=scenario["seed"], cycles=scenario["cycles"],
                  scenario_sha256=report["scenario_sha256"], model_sha256=report["model_sha256"], driver_sha256=report["driver_sha256"],
                  trace_fingerprint=digest(report), assumptions=scenario)
    return result
