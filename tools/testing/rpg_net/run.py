#!/usr/bin/env python3
"""RPG 权威会话真实本机多进程 ENet 验收（双端/四端）。

每个场景启动 1 个独立 Godot 服务端进程 + 2/4 个独立 Godot 客户端进程，
全部通过真实 UDP ENet（127.0.0.1）通信；端点脚本 res://scripts/test/rpg_net_endpoint.gd
只加载 scripts/net/ 独立网络模块。驱动解析各端输出的 `RPG_NET_RESULT <json>` 并断言：
  - 双端同井：抢同一艘舰/最后一件货只一份成功、另一份收到当前状态与拒绝原因、重复请求幂等；
  - 双端不同井：快照/商品/事件互不泄漏，跨井业务命令被拒；
  - 断线与重连：断线留船托管并继续受击，重连先快照后补发缺失事件，重连后命令/输入恢复；
  - 四端两井：两井各一对同 tick 抢舰/抢货，一井操作者断线重连不影响另外三人。

用法：
  mlpython3119 tools/testing/rpg_net/run.py [--godot /Applications/Godot/.../Godot] [--scenario same_well_race]
  （在 code/ 目录下运行；不修改仓库构建产物，不提交 Git。）
"""
from __future__ import annotations

import argparse
import json
import os
import queue
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path

CODE_DIR = Path(__file__).resolve().parents[3]
ENDPOINT = "res://scripts/test/rpg_net_endpoint.gd"
DEFAULT_GODOT = "/Applications/Godot/Godot.app/Contents/MacOS/Godot"
RESULT_PREFIX = "RPG_NET_RESULT "
SERVER_PREFIX = "RPG_NET_SERVER "
READY_PREFIX = "RPG_NET_SERVER_READY"
TOKEN_PREFIX = "tok_"


def free_udp_port() -> int:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    return port


class Endpoint:
    def __init__(self, godot: str, role: str, scenario: str, port: int, operator: str = "", server_ms: int = 8000):
        env = os.environ.copy()
        env.update(
            {
                "AUTOMATED_TEST_MUTE_AUDIO": "1",
                "RPG_NET_ROLE": role,
                "RPG_NET_SCENARIO": scenario,
                "RPG_NET_PORT": str(port),
                "RPG_NET_OPERATOR": operator,
                "RPG_NET_TOKEN": f"{TOKEN_PREFIX}{operator}" if operator else "",
                "RPG_NET_SERVER_MS": str(server_ms),
                "RPG_NET_WATCHDOG_MS": str(server_ms + 12000),
            }
        )
        cmd = [godot, "--headless", "--path", str(CODE_DIR), "-s", ENDPOINT]
        self.operator = operator
        self.role = role
        self.proc = subprocess.Popen(cmd, cwd=str(CODE_DIR), env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
        self.lines: list[str] = []
        self._q: queue.Queue[str | None] = queue.Queue()
        self._thread = threading.Thread(target=self._pump, daemon=True)
        self._thread.start()

    def _pump(self) -> None:
        assert self.proc.stdout is not None
        for line in self.proc.stdout:
            text = line.rstrip("\n")
            self.lines.append(text)
            self._q.put(text)
        self._q.put(None)

    def wait_line(self, prefix: str, timeout: float) -> str | None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                line = self._q.get(timeout=0.1)
            except queue.Empty:
                if self.proc.poll() is not None and self._q.empty():
                    return None
                continue
            if line is None:
                return None
            if line.startswith(prefix):
                return line
        return None

    def finish(self, timeout: float) -> tuple[int, str]:
        try:
            self.proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait(timeout=5)
        self._thread.join(timeout=2)
        text = "\n".join(self.lines)
        result = ""
        for line in self.lines:
            if line.startswith(RESULT_PREFIX):
                result = line[len(RESULT_PREFIX):]
            elif line.startswith(SERVER_PREFIX):
                result = line[len(SERVER_PREFIX):]
        return self.proc.returncode if self.proc.returncode is not None else -1, result


class Checker:
    def __init__(self, name: str):
        self.name = name
        self.failures: list[str] = []
        self.count = 0

    def check(self, cond: bool, message: str) -> bool:
        self.count += 1
        if not cond:
            self.failures.append(message)
            print(f"  [FAIL] {message}", flush=True)
        return cond


def parse_json(text: str) -> dict:
    if not text:
        return {}
    try:
        data = json.loads(text)
        return data if isinstance(data, dict) else {}
    except json.JSONDecodeError:
        return {}


def run_scenario(godot: str, scenario: str, server_ms: int) -> tuple[Checker, bool]:
    checker = Checker(scenario)
    port = free_udp_port()
    server = Endpoint(godot, "server", scenario, port, server_ms=server_ms)
    ready = server.wait_line(READY_PREFIX, 12.0)
    if ready is None:
        checker.check(False, f"服务端未就绪：{server.finish(3)}")
        print(f"[{scenario}] FAILED (server not ready)", flush=True)
        print("\n".join(server.lines[-20:]), flush=True)
        return checker, False

    client_ops = {
        "same_well_race": ["alpha", "beta"],
        "split_wells": ["alpha", "gamma"],
        "reconnect_keep": ["alpha", "beta"],
        "four_endpoints": ["a1", "a2", "b1", "b2"],
    }[scenario]
    clients: dict[str, Endpoint] = {}
    for op in client_ops:
        clients[op] = Endpoint(godot, "client", scenario, port, operator=op)
        time.sleep(0.02)

    results: dict[str, dict] = {}
    client_ok = True
    for op, client in clients.items():
        code, raw = client.finish(timeout=server_ms / 1000.0 + 7.0)
        data = parse_json(raw)
        results[op] = data
        if code != 0 or not data:
            client_ok = False
            checker.check(False, f"客户端 {op} 失败(exit={code}) 输出: {client.lines[-6:]}")
    server_code, server_raw = server.finish(timeout=server_ms / 1000.0 + 8.0)
    server_data = parse_json(server_raw)
    if server_code != 0 or not server_data:
        checker.check(False, f"服务端异常退出(exit={server_code})：{server.lines[-8:]}")
    if not client_ok:
        print(f"[{scenario}] FAILED (client error)", flush=True)
        print("  server-lines=" + " | ".join(server.lines[-8:]), flush=True)
        for op, client in clients.items():
            print(f"  {op}-lines=" + " | ".join(client.lines[-8:]), flush=True)
        return checker, False

    if scenario == "same_well_race":
        check_same_well(checker, results, server_data)
    elif scenario == "split_wells":
        check_split_wells(checker, results, server_data)
    elif scenario == "reconnect_keep":
        check_reconnect_keep(checker, results, server_data)
    elif scenario == "four_endpoints":
        check_four(checker, results, server_data)
    ok = not checker.failures
    print(f"[{scenario}] {'PASS' if ok else 'FAILED'} checks={checker.count} failures={len(checker.failures)}", flush=True)
    if not ok:
        if scenario == "four_endpoints":
            print("  a2=" + json.dumps(results.get("a2", {}), ensure_ascii=False)[:1500], flush=True)
        print("  clients=" + json.dumps(results, ensure_ascii=False)[:900], flush=True)
        print("  server=" + json.dumps(server_data, ensure_ascii=False)[:800], flush=True)
    return checker, ok


def item_map(items: list) -> dict:
    return {str(row.get("id")): row for row in items or []}


def check_same_well(c: Checker, r: dict, server: dict) -> None:
    a, b = r["alpha"], r["beta"]
    c.check(a.get("ready") is True and b.get("ready") is True, "双客户端均就绪")
    c.check(a.get("initial_snapshot_ships") == ["alpha_ship", "beta_ship", "shared_ship"], f"alpha 初始快照舰船 {a.get('initial_snapshot_ships')}")
    c.check(b.get("initial_snapshot_ships") == ["alpha_ship", "beta_ship", "shared_ship"], f"beta 初始快照舰船 {b.get('initial_snapshot_ships')}")
    c.check(list(item_map(a.get("initial_items")).keys()) == ["last_item"], "快照仅含本井商品（无 far_item）")
    ra, rb = a.get("claim_receipt", {}), b.get("claim_receipt", {})
    ok_a, ok_b = bool(ra.get("ok")), bool(rb.get("ok"))
    c.check(ok_a != ok_b, f"抢同一艘舰恰好一份成功（alpha={ok_a}, beta={ok_b}）")
    winner = "alpha" if ok_a else "beta"
    loser, loser_r = ("beta", rb) if ok_a else ("alpha", ra)
    winner_r = ra if ok_a else rb
    c.check(winner_r.get("result", {}).get("owner") == winner and winner_r.get("result", {}).get("order_version") == 2, f"胜者回执 {winner}: owner/版本正确")
    c.check(loser_r.get("code") in ("version_conflict", "ship_busy") and loser_r.get("state", {}).get("owner") == winner and loser_r.get("state", {}).get("order_version") == 2, f"败者 {loser} 收到拒绝原因({loser_r.get('code')})与当前状态 owner=winner v2")
    for op, data in (("alpha", a), ("beta", b)):
        dup = data.get("claim_dup", {})
        orig = data.get("claim_receipt", {})
        c.check(bool(dup.get("duplicate")) and dup.get("seq") == orig.get("seq") and dup.get("ok") == orig.get("ok") and dup.get("code") == orig.get("code"), f"{op} 重放同 seq/command_id 返回 duplicate 原回执")
        final_ship = data.get("final_ship", {})
        c.check(final_ship.get("owner") == winner and final_ship.get("order_version") == 2 and bool(final_ship.get("viewer_controls")) == (op == winner), f"{op} 最终快照 race ship owner={final_ship.get('owner')}, v={final_ship.get('order_version')}, viewer_controls={final_ship.get('viewer_controls')}")
        c.check(item_map(data.get("final_items")).get("last_item", {}).get("stock") == 0, f"{op} 最终快照 last_item 库存 0")
    ba, bb = a.get("buy_receipt", {}), b.get("buy_receipt", {})
    ok_ba, ok_bb = bool(ba.get("ok")), bool(bb.get("ok"))
    c.check(ok_ba != ok_bb, f"抢最后一件货恰好一份成交（alpha={ok_ba}, beta={ok_bb}）")
    if ok_ba:
        c.check(ba.get("result", {}).get("remaining") == 0 and ba.get("result", {}).get("version") == 2, "alpha 成交后 remaining=0, version=2")
        c.check(bb.get("state", {}).get("stock") == 0 and bb.get("code") in ("version_conflict", "sold_out"), f"beta 被拒({bb.get('code')})并收到 stock=0 当前状态")
    else:
        c.check(bb.get("result", {}).get("remaining") == 0 and bb.get("result", {}).get("version") == 2, "beta 成交后 remaining=0, version=2")
        c.check(ba.get("state", {}).get("stock") == 0 and ba.get("code") in ("version_conflict", "sold_out"), f"alpha 被拒({ba.get('code')})并收到 stock=0 当前状态")
    sold_a = [ev for ev in a.get("events", []) if ev.get("kind") == "item_sold"]
    sold_b = [ev for ev in b.get("events", []) if ev.get("kind") == "item_sold"]
    init_a_stock = item_map(a.get("initial_items")).get("last_item", {}).get("stock")
    init_b_stock = item_map(b.get("initial_items")).get("last_item", {}).get("stock")
    buyer = "alpha" if ok_ba else "beta"
    if init_a_stock == 1 and init_b_stock == 1:
        c.check(len(sold_a) == 1 and len(sold_b) == 1 and sold_a[0].get("seq") == sold_b[0].get("seq") and sold_a[0].get("payload", {}).get("buyer") == buyer, "item_sold 事件两客户端同一序号且仅一条（无重复成交）")
    else:
        # 后加入的客户端初始快照已反映售罄（stock=0），不补发加入前事件；先到者必须收到唯一 item_sold。
        c.check((len(sold_a) == (1 if init_a_stock == 1 else 0)) and (len(sold_b) == (1 if init_b_stock == 1 else 0)) and (sold_a or sold_b) and (sold_a or sold_b)[0].get("payload", {}).get("buyer") == buyer, "item_sold 仅投递给成交时已在线的客户端，唯一且无重复成交")
    stats = server.get("stats", {})
    c.check(stats.get("commands_applied") == 2, f"服务端仅提交 2 条成功命令（claim+buy），实际 {stats.get('commands_applied')}")
    c.check(stats.get("commands_rejected") == 2, f"服务端拒绝 2 条（败者 claim+buy），实际 {stats.get('commands_rejected')}")
    c.check(stats.get("duplicates", 0) >= 2, f"服务端识别重复请求 duplicates={stats.get('duplicates')}")
    c.check(stats.get("peak_online") == 2, f"服务端峰值在线操作者 2，实际 {stats.get('peak_online')}")


def check_split_wells(c: Checker, r: dict, server: dict) -> None:
    a, g = r["alpha"], r["gamma"]
    c.check(a.get("initial_snapshot_ships") == ["alpha_ship", "hub_free"], f"alpha 快照仅启明舰 {a.get('initial_snapshot_ships')}")
    c.check(g.get("initial_snapshot_ships") == ["belt_free", "gamma_ship"], f"gamma 快照仅赤铁舰 {g.get('initial_snapshot_ships')}")
    c.check(a.get("final_snapshot_ships") == ["alpha_ship", "hub_free"] and g.get("final_snapshot_ships") == ["belt_free", "gamma_ship"], "推进/事件/购买后快照仍严格按井隔离")
    c.check("gamma_ship" not in a.get("final_snapshot_ships", []) and "alpha_ship" not in g.get("final_snapshot_ships", []), "两井互不可见对方舰船")
    c.check(list(item_map(a.get("initial_items")).keys()) == ["hub_item"] and list(item_map(g.get("initial_items")).keys()) == ["belt_item"], "商品按井隔离")
    c.check(0 < a.get("alpha_hp", 300) < 300, f"启明井 hazard 对 alpha_ship 生效 hp={a.get('alpha_hp')}")
    c.check(g.get("gamma_hp_before") == 300 and g.get("gamma_hp_after") == 300, f"赤铁矿带 gamma_ship 不受启明井 hazard 影响 hp={g.get('gamma_hp_after')}")
    a_events = a.get("events", [])
    g_events = g.get("events", [])
    c.check(len(a_events) >= 1 and all(ev.get("well") == "qiming_hub" for ev in a_events), f"alpha 收到的事件全部属于启明井：{[(e.get('kind'), e.get('well')) for e in a_events]}")
    c.check(any(ev.get("kind") == "ship_damaged" for ev in a_events), "alpha 收到本井 ship_damaged 事件")
    c.check(all(ev.get("well") == "red_iron_belt" for ev in g_events), f"gamma 收到的事件全部属于赤铁井：{[(e.get('kind'), e.get('well')) for e in g_events]}")
    c.check(not any(ev.get("kind") == "ship_damaged" for ev in g_events), "gamma 未收到启明井 ship_damaged 事件")
    c.check(not any(ev.get("kind") == "item_sold" for ev in a_events), "alpha 未收到赤铁井 item_sold 事件")
    cross = a.get("cross_receipt", {})
    c.check(not bool(cross.get("ok")) and cross.get("code") == "not_in_well" and cross.get("state", {}).get("stock") in (1, 2), f"alpha 跨井购买被拒 not_in_well 并回报当前库存：{cross.get('code')}/{cross.get('state', {}).get('stock')}")
    buy = g.get("buy_receipt", {})
    c.check(bool(buy.get("ok")) and buy.get("result", {}).get("remaining") == 1 and buy.get("result", {}).get("version") == 2, "gamma 本井购买成功 remaining=1, v=2")
    c.check(any(ev.get("kind") == "item_sold" and ev.get("payload", {}).get("buyer") == "gamma" for ev in g_events), "gamma 收到本井 item_sold 事件")
    c.check(item_map(g.get("final_items_snapshot")).get("belt_item", {}).get("stock") == 1, "gamma 快照库存刷新为 1")
    c.check(item_map(a.get("final_items")).get("hub_item", {}).get("stock") == 2, "alpha 快照 hub_item 库存未受跨井请求影响（仍为 2）")
    stats = server.get("stats", {})
    c.check(stats.get("commands_applied") == 1 and stats.get("commands_rejected") == 1, f"服务端 applied=1 rejected=1，实际 {stats.get('commands_applied')}/{stats.get('commands_rejected')}")


def check_reconnect_keep(c: Checker, r: dict, server: dict) -> None:
    a, b = r["alpha"], r["beta"]
    c.check(a.get("saw_offline_event") is True, "在线观察者 alpha 收到 operator_offline 事件")
    brow = a.get("beta_row", {})
    c.check(brow.get("online") is False and brow.get("control") == "autopilot_evacuate", f"alpha 快照显示 beta_ship 离线托管：online={brow.get('online')} control={brow.get('control')}")
    c.check(0 < brow.get("hp", 300) < 300, f"断线期间 beta_ship 继续受击（alpha 所见 hp={brow.get('hp')}）")
    c.check(a.get("beta_damage_events", 0) >= 1, "alpha 收到 beta_ship 断线受击的 ship_damaged 事件")
    c.check(200 < b.get("initial_hp", 0) <= 300, f"beta 连接时 HP 接近满值且未被误判为离线（实际 {b.get('initial_hp')}）")
    c.check(bool(b.get("claim_receipt", {}).get("ok")), "beta 断线前占舰成功")
    c.check(b.get("ready_again") is True, "beta 硬断线后重连成功就绪")
    welcome = b.get("welcome", {})
    c.check(welcome.get("ok") is True and welcome.get("resume") is True and welcome.get("resync") == "events" and welcome.get("missed_event_count", 0) >= 2, f"重连 welcome: resume={welcome.get('resume')} resync={welcome.get('resync')} missed={welcome.get('missed_event_count')}")
    frames = b.get("reconnect_frames", [])
    c.check(len(frames) >= 3 and frames[0] == "welcome" and frames[1] == "snapshot" and "events" in frames[2:], f"重连帧顺序 welcome→snapshot→events：{frames}")
    last_ack = b.get("last_ack", 0)
    replay = b.get("replay_events", [])
    seqs = [ev.get("seq", 0) for ev in replay]
    c.check(len(replay) >= 2 and all(s > last_ack for s in seqs) and seqs == sorted(seqs) and len(set(seqs)) == len(seqs), f"回放事件序号严格递增且都在 last_ack({last_ack}) 之后：{seqs[:10]}")
    c.check(any(ev.get("kind") == "operator_offline" for ev in replay), "回放含 operator_offline")
    c.check(any(ev.get("kind") == "ship_damaged" and ev.get("payload", {}).get("ship") == "beta_ship" for ev in replay), "回放含 beta_ship 离线受击事件")
    snap_b = b.get("snapshot_beta", {})
    c.check(snap_b.get("online") is True and snap_b.get("control") == "player" and snap_b.get("owner") == "beta", f"重连快照恢复 beta_ship 在线/本人控制：{snap_b.get('online')}/{snap_b.get('control')}")
    c.check(isinstance(snap_b.get("hp"), int) and 0 < snap_b.get("hp") < b.get("initial_hp", 0), f"重连快照保留断线受击后 HP：{b.get('initial_hp')}→{snap_b.get('hp')}")
    c.check(b.get("snapshot_shared", {}).get("owner") == "beta", "断线前的 shared_ship 归属保留")
    c.check(b.get("your", {}).get("operator") == "beta" and b.get("your", {}).get("ship") == "beta_ship" and b.get("your", {}).get("online") is True, "本人视图恢复 beta/beta_ship")
    ack = b.get("ship_ack", {})
    c.check(bool(ack.get("ok")) and ack.get("seq") == b.get("ship_send", {}).get("seq"), f"重连后 ShipCommand 经 ENet 应用并回 ack：{ack.get('code')}")
    after_move = b.get("snapshot_beta_after_move", {})
    c.check(after_move.get("vx") == 60 and after_move.get("x", 0) > snap_b.get("x", 0), f"重连后 ShipCommand 推动舰船（x {snap_b.get('x')}→{after_move.get('x')}, vx={after_move.get('vx')}）")
    c.check(bool(b.get("buy_receipt", {}).get("ok")) and b.get("buy_receipt", {}).get("result", {}).get("remaining") == 0, "重连后业务命令成交（买到最后一件货）")
    stats = server.get("stats", {})
    c.check(stats.get("reconnects") == 1 and stats.get("disconnects", 0) >= 1, f"服务端重连/断线计数：reconnects={stats.get('reconnects')} disconnects={stats.get('disconnects')}（含客户端收尾断开）")
    c.check(stats.get("commands_applied") == 2 and stats.get("commands_rejected") == 0, f"服务端 applied/rejected：{stats.get('commands_applied')}/{stats.get('commands_rejected')}")


def check_four(c: Checker, r: dict, server: dict) -> None:
    a1, a2, b1, b2 = r["a1"], r["a2"], r["b1"], r["b2"]
    hub_ids = ["a1_ship", "a2_ship", "race_hub"]
    belt_ids = ["b1_ship", "b2_ship", "race_belt"]
    for name, data in (("a1", a1), ("a2", a2)):
        c.check(data.get("initial_snapshot_ships") == hub_ids and data.get("final_snapshot_ships") == hub_ids, f"{name} 仅见启明井 3 舰：{data.get('initial_snapshot_ships')}")
        c.check(list(item_map(data.get("initial_items")).keys()) == ["hub_item"], f"{name} 仅见启明井商品")
    for name, data in (("b1", b1), ("b2", b2)):
        c.check(data.get("initial_snapshot_ships") == belt_ids and data.get("final_snapshot_ships") == belt_ids, f"{name} 仅见赤铁井 3 舰：{data.get('initial_snapshot_ships')}")
        c.check(list(item_map(data.get("initial_items")).keys()) == ["belt_item", "belt_spare"], f"{name} 仅见赤铁井商品")
    # 启明井抢舰/抢货
    ra1, ra2 = a1.get("race_receipt", {}), a2.get("race_receipt", {})
    c.check(bool(ra1.get("ok")) != bool(ra2.get("ok")), f"启明井抢 race_hub 恰好一份成功（a1={ra1.get('ok')}, a2={ra2.get('ok')}）")
    hub_winner = "a1" if bool(ra1.get("ok")) else "a2"
    hub_win, hub_lose = (ra1, ra2) if hub_winner == "a1" else (ra2, ra1)
    c.check(hub_win.get("result", {}).get("owner") == hub_winner and hub_win.get("result", {}).get("order_version") == 2, "启明胜者回执 owner/v2 正确")
    c.check(hub_lose.get("code") in ("version_conflict", "ship_busy") and hub_lose.get("state", {}).get("owner") == hub_winner and hub_lose.get("state", {}).get("order_version") == 2, f"启明败者拒绝({hub_lose.get('code')})且回报 owner/版本")
    ba1, ba2 = a1.get("buy_receipt", {}), a2.get("buy_receipt", {})
    c.check(bool(ba1.get("ok")) != bool(ba2.get("ok")), f"启明井抢 hub_item 恰好一份成交（a1={ba1.get('ok')}, a2={ba2.get('ok')}）")
    hub_buyer = "a1" if bool(ba1.get("ok")) else "a2"
    hub_buy_win, hub_buy_lose = (ba1, ba2) if hub_buyer == "a1" else (ba2, ba1)
    c.check(hub_buy_win.get("result", {}).get("remaining") == 0 and hub_buy_win.get("result", {}).get("version") == 2, "启明成交者 remaining=0 v2")
    c.check(hub_buy_lose.get("state", {}).get("stock") == 0 and hub_buy_lose.get("code") in ("version_conflict", "sold_out"), f"启明未成交者拒绝({hub_buy_lose.get('code')})并收到 stock=0 当前状态")
    # 赤铁井抢舰/抢货
    rb1, rb2 = b1.get("race_receipt", {}), b2.get("race_receipt", {})
    c.check(bool(rb1.get("ok")) != bool(rb2.get("ok")), f"赤铁井抢 race_belt 恰好一份成功（b1={rb1.get('ok')}, b2={rb2.get('ok')}）")
    belt_winner = "b1" if bool(rb1.get("ok")) else "b2"
    belt_win, belt_lose = (rb1, rb2) if belt_winner == "b1" else (rb2, rb1)
    c.check(belt_win.get("result", {}).get("owner") == belt_winner and belt_win.get("result", {}).get("order_version") == 2, "赤铁胜者回执 owner/v2 正确")
    c.check(belt_lose.get("code") in ("version_conflict", "ship_busy") and belt_lose.get("state", {}).get("owner") == belt_winner and belt_lose.get("state", {}).get("order_version") == 2, f"赤铁败者拒绝({belt_lose.get('code')})且回报 owner/版本")
    bb1, bb2 = b1.get("buy_receipt", {}), b2.get("buy_receipt", {})
    c.check(bool(bb1.get("ok")) != bool(bb2.get("ok")), f"赤铁井抢 belt_item 恰好一份成交（b1={bb1.get('ok')}, b2={bb2.get('ok')}）")
    belt_buy_win, belt_buy_lose = (bb1, bb2) if bool(bb1.get("ok")) else (bb2, bb1)
    c.check(belt_buy_win.get("result", {}).get("remaining") == 0 and belt_buy_win.get("result", {}).get("version") == 2, "赤铁成交者 remaining=0 v2")
    c.check(belt_buy_lose.get("state", {}).get("stock") == 0 and belt_buy_lose.get("code") in ("version_conflict", "sold_out"), f"赤铁未成交者拒绝({belt_buy_lose.get('code')})并收到 stock=0 当前状态")
    spare = b1.get("spare_receipt", {})
    c.check(bool(spare.get("ok")) and spare.get("result", {}).get("remaining") == 3 and spare.get("result", {}).get("version") == 2, f"b1 购买赤铁备货 2 件成功 remaining=3：{spare.get('code')}")
    # a2 断线重连（其余三人继续工作）
    c.check(a2.get("ready_again") is True, "a2 断线后重连就绪")
    w2 = a2.get("welcome", {})
    c.check(w2.get("resume") is True and w2.get("resync") == "events" and w2.get("missed_event_count", 0) >= 1, f"a2 重连 welcome：resume={w2.get('resume')} resync={w2.get('resync')} missed={w2.get('missed_event_count')}")
    replay2 = a2.get("replay_events", [])
    c.check(all(ev.get("seq", 0) > a2.get("last_ack", 0) and ev.get("well") == "qiming_hub" for ev in replay2) and len(replay2) >= 1, f"a2 回放事件序号在 last_ack 之后且全部属于启明井（{len(replay2)} 条）")
    c.check(any(ev.get("kind") == "ship_damaged" and ev.get("payload", {}).get("ship") == "a2_ship" for ev in replay2), "a2 回放含自身离线期间受击事件")
    snap_a2 = a2.get("snapshot_a2", {})
    c.check(snap_a2.get("online") is True and snap_a2.get("control") == "player" and 0 < snap_a2.get("hp", 999) < a2.get("hp_before_offline", 0), f"a2 重连快照：在线/本人控制/离线受击 hp {a2.get('hp_before_offline')}→{snap_a2.get('hp')}")
    after2 = a2.get("after_reconnect_receipt", {})
    c.check(not bool(after2.get("ok")) and after2.get("code") == "sold_out" and after2.get("state", {}).get("stock") == 0, f"a2 重连后下单得到权威 sold_out 与 stock=0 状态：{after2.get('code')}")
    # 最终快照与事件隔离
    for name, data, winner in (("a1", a1, hub_winner), ("a2", a2, hub_winner), ("b1", b1, belt_winner), ("b2", b2, belt_winner)):
        expect_ship = "race_hub" if name.startswith("a") else "race_belt"
        row = data.get("final_race_ship", {})
        c.check(row.get("owner") == winner and row.get("order_version") == 2 and bool(row.get("viewer_controls")) == (name == winner), f"{name} 最终快照 {expect_ship} owner={row.get('owner')} v={row.get('order_version')} viewer_controls={row.get('viewer_controls')}")
        well = "qiming_hub" if name.startswith("a") else "red_iron_belt"
        events = data.get("events", [])
        c.check(len(events) >= 1 and all(ev.get("well") == well for ev in events), f"{name} 收到的事件全部属于本井 {well}（{len(events)} 条）")
        item_id = "hub_item" if name.startswith("a") else "belt_item"
        sold = [ev for ev in events if ev.get("kind") == "item_sold" and ev.get("payload", {}).get("item") == item_id]
        init_stock = item_map(data.get("initial_items")).get(item_id, {}).get("stock")
        expected_sold = 1 if init_stock == 1 else 0
        c.check(len(sold) == expected_sold, f"{name} 的 item_sold({item_id}) 事件数 {len(sold)} 与加入时库存 {init_stock} 匹配（加入后成交=1；加入前已售罄=0）")
        other_item = "belt_item" if name.startswith("a") else "hub_item"
        c.check(not any(ev.get("kind") == "item_sold" and ev.get("payload", {}).get("item") == other_item for ev in events), f"{name} 未收到他井 {other_item} 的 item_sold 事件")
    a1_items = item_map(a1.get("final_items"))
    c.check(a1_items.get("hub_item", {}).get("stock") == 0, "a1 最终快照 hub_item 库存 0")
    b1_items = item_map(b1.get("final_items"))
    c.check(b1_items.get("belt_item", {}).get("stock") == 0 and b1_items.get("belt_spare", {}).get("stock") == 3, f"b1 最终快照 belt_item=0, belt_spare=3：{b1_items}")
    stats = server.get("stats", {})
    c.check(stats.get("commands_applied") == 5, f"四端服务端 applied=5，实际 {stats.get('commands_applied')}")
    c.check(stats.get("commands_rejected") == 5, f"四端服务端 rejected=5，实际 {stats.get('commands_rejected')}")
    c.check(stats.get("reconnects") == 1 and stats.get("disconnects", 0) >= 1, f"四端重连/断线计数 reconnects={stats.get('reconnects')} disconnects={stats.get('disconnects')}（含客户端收尾断开）")
    c.check(stats.get("peak_online") == 4, f"四端服务端峰值在线操作者 4，实际 {stats.get('peak_online')}")


def main() -> int:
    parser = argparse.ArgumentParser(description="RPG 权威会话真实本机多进程 ENet 验收")
    parser.add_argument("--godot", default=os.environ.get("GODOT", DEFAULT_GODOT))
    parser.add_argument("--scenario", default="", help="只跑指定场景：same_well_race / split_wells / reconnect_keep / four_endpoints")
    args = parser.parse_args()
    if not Path(args.godot).exists():
        print(f"Godot 不存在: {args.godot}", file=sys.stderr)
        return 2
    plan = [("same_well_race", 7000), ("split_wells", 7000), ("reconnect_keep", 9500), ("four_endpoints", 11000)]
    if args.scenario:
        plan = [row for row in plan if row[0] == args.scenario]
        if not plan:
            print(f"未知场景: {args.scenario}", file=sys.stderr)
            return 2
    started = time.monotonic()
    all_ok = True
    total_checks = 0
    for scenario, server_ms in plan:
        print(f"=== rpg_net scenario: {scenario} (port auto, server_ms={server_ms})", flush=True)
        checker, ok = run_scenario(args.godot, scenario, server_ms)
        all_ok = all_ok and ok
        total_checks += checker.count
    elapsed = time.monotonic() - started
    print(f"rpg_net: {'PASS' if all_ok else 'FAIL'} scenarios={len(plan)} checks={total_checks} elapsed_s={elapsed:.1f}")
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
