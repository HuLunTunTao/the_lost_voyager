#!/usr/bin/env python3
"""正常 RPG 会话真实双进程验收（1 房主进程 + 1 客户端进程，真实 UDP ENet 回环，真实 UniverseState/RpgBattleService）。

两端各自独立 Godot 进程与独立临时 HOME/用户目录（macOS Godot 用户数据跟随 HOME，绝不触碰真实存档），
通过 res://scripts/test/rpg_net_session_endpoint.gd 走正常入口：
  房主：RpgSession.start_new_session(false) 进井 → RpgSession.host_net_room（默认回环绑定）→ 真实唯一权威时钟推进；
  客户端：RpgSession.join_net_room → 本地不持有/不推进 UniverseState，只读快照；ShipCommand / 断线托管 / 重连 / 军令。
驱动做跨端一致性断言：guest 军令 order_id、断线受击后 HP 保留、快照舰船/版本、房主统计与客户端视图。

用法（在 code/ 目录）：
  python3 tools/testing/rpg_net/run_session.py [--godot /Applications/Godot/.../Godot] [--host-ms 16000]
"""
from __future__ import annotations

import argparse
import json
import os
import queue
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

CODE_DIR = Path(__file__).resolve().parents[3]
RUNNER = "res://scripts/test/deferred_check_runner.gd"
ENDPOINT = "res://scripts/test/rpg_net_session_endpoint.gd"
DEFAULT_GODOT = "/Applications/Godot/Godot.app/Contents/MacOS/Godot"
RESULT_PREFIX = "RPG_SESSION_RESULT "
READY_PREFIX = "RPG_SESSION_HOST_READY"
COMPLETE_RE = re.compile(r"^(\S+) COMPLETE checks=(\d+) failures=(\d+)")


def free_udp_port() -> int:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    return port


class Endpoint:
    def __init__(self, godot: str, role: str, port: int, operator: str, token: str, host_ms: int):
        self.role = role
        self.tmp_root = Path(tempfile.mkdtemp(prefix=f"rpg_session_{role}_"))
        (self.tmp_root / "data").mkdir()
        (self.tmp_root / "config").mkdir()
        (self.tmp_root / "cache").mkdir()
        (self.tmp_root / "tmp").mkdir()
        env = {k: v for k, v in os.environ.items() if not k.startswith(("VOYAGER_", "CPP_DRAW_", "RPG_SESSION_"))}
        env.update(
            {
                "HOME": str(self.tmp_root),
                "XDG_DATA_HOME": str(self.tmp_root / "data"),
                "XDG_CONFIG_HOME": str(self.tmp_root / "config"),
                "XDG_CACHE_HOME": str(self.tmp_root / "cache"),
                "TMPDIR": str(self.tmp_root / "tmp"),
                "VOYAGER_TEST_USER_DIR_ISOLATED": "1",
                "AUTOMATED_TEST_MUTE_AUDIO": "1",
                "GODOT_SILENCE_ROOT_WARNING": "1",
                "CPP_DRAW_TEST_SCRIPT": ENDPOINT,
                "RPG_SESSION_ROLE": role,
                "RPG_SESSION_PORT": str(port),
                "RPG_SESSION_OPERATOR": operator,
                "RPG_SESSION_TOKEN": token,
                "RPG_SESSION_HOST_MS": str(host_ms),
                "RPG_SESSION_WATCHDOG_MS": str(host_ms + 14000),
            }
        )
        cmd = [godot, "--headless", "--path", str(CODE_DIR), "-s", RUNNER]
        self.cmd = cmd
        self.env = env
        self.proc: subprocess.Popen[str] | None = None
        self.lines: list[str] = []
        self._q: queue.Queue[str | None] = queue.Queue()
        self._thread: threading.Thread | None = None

    def start(self) -> None:
        self.proc = subprocess.Popen(self.cmd, cwd=str(CODE_DIR), env=self.env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
        self._thread = threading.Thread(target=self._pump, daemon=True)
        self._thread.start()

    def _pump(self) -> None:
        assert self.proc is not None and self.proc.stdout is not None
        for line in self.proc.stdout:
            text = line.rstrip("\n")
            self.lines.append(text)
            self._q.put(text)
        self._q.put(None)

    def wait_line(self, prefix: str, timeout: float) -> bool:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                line = self._q.get(timeout=0.1)
            except queue.Empty:
                if self.proc is not None and self.proc.poll() is not None and self._q.empty():
                    return False
                continue
            if line is None:
                return False
            if line.startswith(prefix):
                return True
        return False

    def finish(self, timeout: float) -> tuple[int, str, int, int]:
        assert self.proc is not None
        try:
            self.proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait(timeout=5)
        if self._thread is not None:
            self._thread.join(timeout=2)
        result = ""
        checks = 0
        failures = -1
        for line in self.lines:
            if line.startswith(RESULT_PREFIX):
                result = line[len(RESULT_PREFIX):]
            m = COMPLETE_RE.match(line)
            if m:
                checks = int(m.group(2))
                failures = int(m.group(3))
        return (self.proc.returncode if self.proc.returncode is not None else -1), result, checks, failures

    def cleanup(self) -> None:
        shutil.rmtree(self.tmp_root, ignore_errors=True)

    def tail(self, n: int = 25) -> str:
        return "\n".join(self.lines[-n:])


class Checker:
    def __init__(self) -> None:
        self.count = 0
        self.failures: list[str] = []

    def check(self, cond: bool, message: str) -> None:
        self.count += 1
        if not cond:
            self.failures.append(message)
            print(f"  [FAIL] {message}", flush=True)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--godot", default=DEFAULT_GODOT)
    parser.add_argument("--host-ms", type=int, default=16000)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    godot = args.godot
    if not Path(godot).exists():
        print(f"godot not found: {godot}", file=sys.stderr)
        return 2
    port = args.port or free_udp_port()
    operator = "guest"
    token = "tok_session_guest"
    host = Endpoint(godot, "host", port, operator, token, args.host_ms)
    client = Endpoint(godot, "client", port, operator, token, args.host_ms)
    c = Checker()
    started = time.monotonic()
    host.start()
    ready = host.wait_line(READY_PREFIX, 18.0)
    if not ready:
        print("host did not become ready; tail:", file=sys.stderr)
        print(host.tail(40), file=sys.stderr)
        host.proc and host.proc.kill()
        host.cleanup()
        client.cleanup()
        return 1
    client.start()
    host_rc, host_raw, host_checks, host_failures = host.finish(args.host_ms / 1000.0 + 16.0)
    client_rc, client_raw, client_checks, client_failures = client.finish(24.0)
    elapsed = time.monotonic() - started
    print(f"host: rc={host_rc} checks={host_checks} failures={host_failures} elapsed={elapsed:.1f}s")
    print(f"client: rc={client_rc} checks={client_checks} failures={client_failures}")
    c.check(host_rc == 0 and host_failures == 0 and host_checks > 0, f"host 进程通过（rc={host_rc}, checks={host_checks}, failures={host_failures}）")
    c.check(client_rc == 0 and client_failures == 0 and client_checks > 0, f"client 进程通过（rc={client_rc}, checks={client_checks}, failures={client_failures}）")
    if host_failures != 0:
        print("--- host tail ---\n" + host.tail(40))
    if client_failures != 0:
        print("--- client tail ---\n" + client.tail(40))
    try:
        h = json.loads(host_raw) if host_raw else {}
        cl = json.loads(client_raw) if client_raw else {}
    except json.JSONDecodeError as exc:
        print(f"result json decode failed: {exc}", file=sys.stderr)
        h, cl = {}, {}
    c.check(bool(h.get("ok")) and bool(cl.get("ok")), "两端均输出有效结果 JSON（ok=true）")
    # ---- 跨端一致性断言 ----
    c.check(int(cl.get("order_id", -1)) > 0 and int(cl.get("order_id", -2)) == int(h.get("guest_order_id", -1)), f"客户端军令回执 order_id={cl.get('order_id')} 与房主真实军令 #%s 一致" % h.get("guest_order_id"))
    c.check(int(cl.get("order_seq", 0)) == 1 and bool(cl.get("order_ok", False)), "客户端军令 seq=1 且 ok")
    c.check(int(h.get("player_order_id", 0)) == int(h.get("guest_order_id", -1)) + 1, f"房主平板网关军令 #%s 紧接 guest 军令 #%s" % (h.get("player_order_id"), h.get("guest_order_id")))
    c.check(int(h.get("player_order_version", -1)) == int(h.get("guest_order_id", 0)) + 1, "房主平板提交的 target_version 等于当前军令簿版本")
    # 断线托管受击与重连保留 HP
    hp_before = float(cl.get("hp_before", 0.0))
    hp_after = float(cl.get("hp_after", 0.0))
    c.check(hp_before > 0.0 and hp_after < hp_before - 1.0, f"客户端断线托管后重连快照 HP+盾下降（{hp_before:.1f} -> {hp_after:.1f}）")
    host_rec_hp = float(h.get("reconnect_hp", -1))
    client_hp_only = float(cl.get("hp_only_after", -1.0))
    c.check(host_rec_hp > 0.0 and abs(host_rec_hp - client_hp_only) <= 4.0, f"房主重连后快照 HP {host_rec_hp:.1f} 与客户端重连快照 HP {client_hp_only:.1f} 一致（容差 4 内为采样间隔）")
    c.check(float(h.get("reconnect_hp", 0)) + float(h.get("reconnect_shield", 0.0)) < hp_before - 1.0, "房主重连后 HP+盾仍低于断线前（保留托管受击损失）")
    c.check(float(h.get("offline_hp_after", 0)) + float(h.get("offline_shield_after", 0.0)) < hp_before - 1.0, "房主记录的托管期间 HP+盾下降与客户端一致")
    c.check(int(cl.get("replay_events", 0)) >= 1 and "operator_offline" in (cl.get("event_kinds") or []), f"客户端重连回放缺失事件（replay={cl.get('replay_events')}，含 operator_offline）")
    c.check(bool(cl.get("local_state_null", False)), "客户端全程 RpgSession.state 为空（不持有/不推进本地权威世界）")
    c.check(cl.get("welcome", {}).get("operator") == operator and cl.get("ship_id") == "guest_ship", "客户端身份绑定为 guest，本人舰 guest_ship")
    # 房主统计
    stats = h.get("stats", {})
    c.check(int(stats.get("joins", 0)) >= 2, f"房主会话绑定房主本地 + 远程 guest（joins={stats.get('joins')}）")
    c.check(int(stats.get("reconnects", 0)) >= 1 and int(stats.get("disconnects", 0)) >= 1, f"房主记录断线与重连（disconnects={stats.get('disconnects')}, reconnects={stats.get('reconnects')}）")
    c.check(int(stats.get("ship_inputs_applied", 0)) >= 2 and int(stats.get("ship_inputs_rejected", 0)) >= 0, f"房主应用远程 ShipCommand 至少 2 条（applied={stats.get('ship_inputs_applied')}）")
    c.check(int(stats.get("commands_applied", 0)) >= 2 and int(stats.get("version_conflicts", 0)) >= 1, f"房主提交业务命令并出现版本冲突（applied={stats.get('commands_applied')}, version_conflicts={stats.get('version_conflicts')}）")
    c.check(int(stats.get("forbidden", 0)) >= 1, f"房主拒绝 guest 越权驻防（forbidden={stats.get('forbidden')}）")
    c.check(int(h.get("session_tick", 0)) > 0 and int(h.get("state_tick", -1)) >= int(h.get("session_tick", 0)), f"房主权威会话 tick 跟随唯一权威时钟（session={h.get('session_tick')}, state={h.get('state_tick')}）")
    c.check(int(cl.get("tick", 0)) > 0 and int(cl.get("tick", 0)) <= int(h.get("state_tick", -1)), f"客户端快照 tick={cl.get('tick')} 来自房主权威时钟（state_tick={h.get('state_tick')}）")
    # 按井实际快照跨端
    host_snap = h.get("online_snapshot", h.get("local_snapshot", {}))
    host_ships = {row.get("id"): row for row in host_snap.get("ships", []) if isinstance(row, dict)}
    c.check("player" in host_ships and "guest_ship" in host_ships, f"房主按井实际快照含 player 与 guest_ship（{sorted(host_ships)}）")
    c.check(all(row.get("well") == "qiming_hub" for row in host_ships.values()), "房主快照仅含本井 qiming_hub 舰船")
    guest_row = host_ships.get("guest_ship", {})
    c.check(guest_row.get("operator") == "guest" and guest_row.get("online") is True and guest_row.get("viewer_controls") is False and guest_row.get("control") == "player", "房主快照 guest_ship 行：operator=guest online viewer_controls=false control=player")
    player_row = host_ships.get("player", {})
    c.check(player_row.get("operator") == "player" and player_row.get("viewer_controls") is True and player_row.get("online") is True, "房主快照 player 行：operator=player viewer_controls=true online")
    c.check(all(k in guest_row for k in ("x", "y", "vx", "vy", "hp", "shield")), "房主快照舰船行带真实位置/速度/HP/盾字段")
    c.check({"player", "guest_ship"}.issubset(set(cl.get("ship_ids") or [])), f"客户端快照含 player 与 guest_ship（{cl.get('ship_ids')}）")
    c.check(int(cl.get("orders_next_id", 0)) == int(h.get("player_order_id", -1)) + 1, f"客户端最终快照 orders_next_id={cl.get('orders_next_id')} 与房主军令簿一致")
    c.check(cl.get("welcome", {}).get("resume") is True and cl.get("welcome", {}).get("resync") == "events", "客户端重连欢迎帧 resume=true resync=events")
    # 临时用户目录相互独立且用完清理
    c.check(host.tmp_root != client.tmp_root and "rpg_session_host_" in str(host.tmp_root) and "rpg_session_client_" in str(client.tmp_root), "两端使用各自独立的临时 HOME/用户目录")
    host.cleanup()
    client.cleanup()
    c.check(not host.tmp_root.exists() and not client.tmp_root.exists(), "临时用户目录已清理")
    if c.failures:
        print(f"rpg_net_session: FAIL checks={c.count} failures={len(c.failures)} elapsed_s={elapsed:.1f}")
        for f in c.failures:
            print(f"  - {f}")
        return 1
    print(f"rpg_net_session: PASS checks={c.count} host_checks={host_checks} client_checks={client_checks} elapsed_s={elapsed:.1f}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
