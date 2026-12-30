#!/usr/bin/env python3
"""真实四进程（房主 A + 来宾 A → 当前格式存档 → 房主 B 读档恢复 → 来宾 B 新进程重连）靠泊/买入/重启恢复验收。

每端独立 Godot 进程 + 独立临时 HOME/用户目录（不触碰真实存档）；存档文件位于驱动临时共享目录并绝对路径传递。
  - host_a：真实新局进井 + host_net_room；等 guest A 正常飞行到站靠泊（房主校验位置/速度/站点/泊位）、买入 compute_chip、
    幂等重放到达后写当前格式存档（host_session 含 guest_economy 钱包/货舱/实际泊位与 market_versions）；校验落盘字节无令牌。
  - guest_a：房间页加入 → RpgGuestWell；真实 ShipCommand 飞行到站 → dock → 买入 compute_chip（command_id=dr-buy-1）→
    同 command_id 重放取回 duplicate 原回执；等房主离开后退出。
  - host_b：新进程读档（RpgSession.continue_saved_game）→ 校验恢复的钱包/货舱/停靠/泊位/市场版本/真实库存 → host_net_room
    用新房间令牌恢复权威会话 → 等 guest B 重连（仍停靠、不重生舰船）→ 重放 duplicate 不改变状态 → 停靠中再买入 fusion_cell →
    离泊释放泊位并在站外对角锚位 344px 重生舰船。
  - guest_b：新进程房间页加入（welcome resume=true）→ 快照恢复钱包/货舱/停靠/泊位/市场版本/库存且无本机舰行 →
    重放原 command_id 取回 duplicate 原回执且状态不变 → 停靠中买入 fusion_cell → 离泊后本机舰呈现节点重新出现。

用法（在 code/ 目录）：python3 tools/testing/rpg_net/run_dock_restart.py [--godot ...]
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
ENDPOINT = "res://scripts/test/rpg_net_dock_restart_endpoint.gd"
DEFAULT_GODOT = "/Applications/Godot/Godot.app/Contents/MacOS/Godot"
RESULT_PREFIX = "RPG_DR_RESULT "
READY_PREFIX = "RPG_DR_HOST_READY"
COMPLETE_RE = re.compile(r"^(\S+) COMPLETE checks=(\d+) failures=(\d+)")


def free_udp_port() -> int:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    return port


class Endpoint:
    def __init__(self, godot: str, role: str, extra_env: dict[str, str]):
        self.role = role
        self.tmp_root = Path(tempfile.mkdtemp(prefix=f"rpg_dr_{role}_"))
        for sub in ("data", "config", "cache", "tmp"):
            (self.tmp_root / sub).mkdir()
        env = {k: v for k, v in os.environ.items() if not k.startswith(("VOYAGER_", "CPP_DRAW_", "RPG_DR_"))}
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
                "RPG_DR_ROLE": role,
                "RPG_DR_WATCHDOG_MS": "60000",
            }
        )
        env.update(extra_env)
        self.cmd = [godot, "--headless", "--path", str(CODE_DIR), "-s", RUNNER]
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

    def wait_line(self, prefix: str, timeout: float) -> str | None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                line = self._q.get(timeout=0.1)
            except queue.Empty:
                if self.proc is not None and self.proc.poll() is not None and self._q.empty():
                    return None
                continue
            if line is None:
                return None
            if line.startswith(prefix):
                return line
        return None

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

    def tail(self, n: int = 45) -> str:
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


def parse_result(ep: Endpoint, raw: str, label: str) -> dict:
    try:
        return json.loads(raw) if raw else {}
    except json.JSONDecodeError as exc:
        print(f"{label} result json decode failed ({exc}), len={len(raw)}, head={raw[:160]!r}", file=sys.stderr)
        return {}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--godot", default=DEFAULT_GODOT)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    if not Path(args.godot).exists():
        print(f"godot not found: {args.godot}", file=sys.stderr)
        return 2
    port_a = args.port or free_udp_port()
    port_b = args.port or free_udp_port()
    while port_b == port_a:
        port_b = free_udp_port()
    port_c = args.port or free_udp_port()
    while port_c in (port_a, port_b):
        port_c = free_udp_port()
    operator = "guest"
    token_a = "tok_guest_a_dr"
    token_b = "tok_guest_b_dr"
    token_c = "tok_guest_c_dr"
    shared = Path(tempfile.mkdtemp(prefix="rpg_dr_shared_"))
    save_path = str(shared / "dock_restart.sav")
    save_space_path = str(shared / "space_restart.sav")
    c = Checker()
    started = time.monotonic()
    endpoints: list[Endpoint] = []
    try:
        # ---------- 阶段 1：host_a + guest_a ----------
        host_a = Endpoint(args.godot, "host_a", {"RPG_DR_PORT": str(port_a), "RPG_DR_OPERATOR": operator, "RPG_DR_TOKEN": token_a, "RPG_DR_SAVE": save_path, "RPG_DR_SAVE_SPACE": save_space_path})
        endpoints.append(host_a)
        host_a.start()
        ready_a = host_a.wait_line(READY_PREFIX, 25.0)
        if not ready_a:
            print("host_a did not become ready; tail:", file=sys.stderr)
            print(host_a.tail(50), file=sys.stderr)
            return 1
        guest_a = Endpoint(args.godot, "guest_a", {"RPG_DR_PORT": str(port_a), "RPG_DR_OPERATOR": operator, "RPG_DR_TOKEN": token_a, "RPG_DR_SAVE": save_path})
        endpoints.append(guest_a)
        guest_a.start()
        host_a_rc, host_a_raw, host_a_checks, host_a_failures = host_a.finish(40.0)
        guest_a_rc, guest_a_raw, guest_a_checks, guest_a_failures = guest_a.finish(25.0)
        if host_a_failures != 0:
            print("--- host_a tail ---\n" + host_a.tail(50), file=sys.stderr)
        if guest_a_failures != 0:
            print("--- guest_a tail ---\n" + guest_a.tail(50), file=sys.stderr)
        c.check(host_a_rc == 0 and host_a_failures == 0 and host_a_checks > 0, f"host_a 进程通过（rc={host_a_rc}, checks={host_a_checks}, failures={host_a_failures}）")
        c.check(guest_a_rc == 0 and guest_a_failures == 0 and guest_a_checks > 0, f"guest_a 进程通过（rc={guest_a_rc}, checks={guest_a_checks}, failures={guest_a_failures}）")
        ha = parse_result(host_a, host_a_raw, "host_a")
        ga = parse_result(guest_a, guest_a_raw, "guest_a")
        c.check(bool(ha.get("ok")) and bool(ga.get("ok")), "阶段 1 两端输出有效结果 JSON（ok=true）")
        # 存档文件：存在、字节不含令牌
        save_file = Path(save_path)
        raw_bytes = save_file.read_bytes() if save_file.exists() else b""
        c.check(len(raw_bytes) > 0 and token_a.encode() not in raw_bytes and token_b.encode() not in raw_bytes, f"存档文件已写入且落盘字节不含任何来宾令牌明文（{len(raw_bytes)} bytes）")
        c.check(bool(ha.get("has_no_token")), "host_a 确认快照/落盘无令牌凭据字段")
        # 阶段 1 状态
        c.check(str(ha.get("guest_docked")) == "qiming_station" and int(ha.get("guest_berth", -1)) == 0, f"host_a: guest 实际停靠启明站/泊位 #0（{ha.get('guest_docked')} #{ha.get('guest_berth')}）")
        c.check(bool(ga.get("dock_ok")) and int(ga.get("dock_berth", -1)) == 0 and int(ga.get("dock_sent", 0)) > 0, f"guest_a: 经真实 ShipCommand 飞行到站并靠泊（输入 {ga.get('dock_sent')} 条，{int(ga.get('dock_flight_ms', 0)) / 1000.0:.1f}s，泊位 #{ga.get('dock_berth')}）")
        c.check(int(ha.get("guest_wallet", 0)) == int(ga.get("buy_wallet", -1)) and int(ga.get("buy_spent", 0)) > 0, f"guest_a 买入 compute_chip 花费 {ga.get('buy_spent')}，钱包 {ha.get('guest_wallet')} 跨端一致")
        c.check(int((ha.get("guest_cargo") or {}).get("compute_chip", 0)) == 1 and int((ga.get("cargo") or {}).get("compute_chip", 0)) == 1, "host_a/guest_a 货舱 compute_chip 均为 1")
        c.check(int((ha.get("market_versions") or {}).get("qiming_station/compute_chip", -1)) == 1 and int(ga.get("market_version", -1)) == 1, f"compute_chip 市场版本 v1 跨端一致（host {ha.get('market_versions', {}).get('qiming_station/compute_chip')} / guest {ga.get('market_version')}）")
        c.check(int(ha.get("stock_chip", -1)) == int(ga.get("stock_chip", -2)) and int(ha.get("stock_chip", -1)) == int(ha.get("stock_chip0", -2)) - 1, f"真实市场库存 compute_chip {ha.get('stock_chip0')}→{ha.get('stock_chip')} 且跨端一致")
        c.check(bool(ga.get("dup_ok")) and int(ga.get("dup_original_seq", -1)) == int(ga.get("buy_seq", -2)), f"guest_a 同 command_id 重放取回 duplicate 原回执（original_seq={ga.get('dup_original_seq')}）")
        c.check(bool(ga.get("local_state_null")) and bool(ga.get("no_battle_hosts")), "guest_a 全程无本地 UniverseState / RpgBattleHosts")
        # 舰体状态：实际受击后的入泊保存 + 太空保存
        space_file = Path(save_space_path)
        space_bytes = space_file.read_bytes() if space_file.exists() else b""
        space_ship = ha.get("space_ship") or {}
        berth_ship = ha.get("berth_ship") or {}
        c.check(bool(ha.get("space_saved")) and len(space_bytes) > 0 and token_a.encode() not in space_bytes, f"太空存档已写入且落盘字节不含来宾令牌明文（{len(space_bytes)} bytes）")
        c.check(0 < int(space_ship.get("hp", 500)) < 500 and not bool(space_ship.get("dead", True)) and int(((space_ship.get("weapons") or [{}])[0]).get("ammo", -1)) == 4, f"太空存档保存实际受击后的受损舰体（HP {space_ship.get('hp')} < 500，弹药 4）")
        c.check(int(berth_ship.get("hp", -1)) == int(space_ship.get("hp", -2)) and 0 < int(berth_ship.get("hp", 500)) < 500 and not bool(berth_ship.get("dead", True)), f"入泊保存保留太空受击后的 HP（{berth_ship.get('hp')}，未回满 500）")
        berth_ammo0 = int(((berth_ship.get("weapons") or [{}])[0]).get("ammo", -1))
        c.check(berth_ammo0 > 0 and not bool(berth_ship.get("weapons_armed", True)), f"入泊保存保留弹药 {berth_ammo0}/武器保险关闭")

        def ship_env(row: dict) -> dict[str, str]:
            weapons = row.get("weapons") or [{}]
            w0 = weapons[0] if weapons and isinstance(weapons[0], dict) else {}
            pos = row.get("position") or [0.0, 0.0]
            vel = row.get("velocity") or [0.0, 0.0]
            return {
                "RPG_DR_EXPECT_SHIP_HP": str(int(row.get("hp", -1))),
                "RPG_DR_EXPECT_SHIP_SHIELD": str(float(row.get("shield", -1.0))),
                "RPG_DR_EXPECT_SHIP_AMMO0": str(int(w0.get("ammo", -1))),
                "RPG_DR_EXPECT_SHIP_COOLING": str(float(row.get("cooling_remaining", -1.0))),
                "RPG_DR_EXPECT_SHIP_ROTATION": str(float(row.get("rotation", -999.0))),
                "RPG_DR_EXPECT_SHIP_ROT_NODE": str(float(row.get("rotation_node", -999.0))),
                "RPG_DR_EXPECT_SHIP_OVERHEATED": "1" if bool(row.get("overheated", False)) else "0",
                "RPG_DR_EXPECT_SHIP_ARMED": "1" if bool(row.get("weapons_armed", False)) else "0",
                "RPG_DR_EXPECT_SHIP_PX": str(float(pos[0])),
                "RPG_DR_EXPECT_SHIP_PY": str(float(pos[1])),
                "RPG_DR_EXPECT_SHIP_VX": str(float(vel[0])),
                "RPG_DR_EXPECT_SHIP_VY": str(float(vel[1])),
            }

        # ---------- 阶段 2：host_b 读档恢复 + guest_b 新进程重连 ----------
        expect_env = {
            "RPG_DR_PORT": str(port_b),
            "RPG_DR_OPERATOR": operator,
            "RPG_DR_SAVE": save_path,
            "RPG_DR_OLD_TOKEN": token_a,
            "RPG_DR_EXPECT_WALLET": str(ha.get("guest_wallet", -1)),
            "RPG_DR_EXPECT_BERTH": str(ha.get("guest_berth", -1)),
            "RPG_DR_EXPECT_BUY_SEQ": str(ga.get("buy_seq", -1)),
            "RPG_DR_EXPECT_SPENT": str(ga.get("buy_spent", -1)),
            "RPG_DR_EXPECT_STOCK_CHIP": str(ha.get("stock_chip", -1)),
            "RPG_DR_EXPECT_STOCK_CELL": str(ha.get("stock_cell", -1)),
            "RPG_DR_EXPECT_VER": str((ha.get("market_versions") or {}).get("qiming_station/compute_chip", -1)),
            **ship_env(berth_ship),
        }
        host_b = Endpoint(args.godot, "host_b", {**expect_env, "RPG_DR_TOKEN": token_b})
        endpoints.append(host_b)
        host_b.start()
        ready_b = host_b.wait_line(READY_PREFIX, 30.0)
        if not ready_b:
            print("host_b did not become ready; tail:", file=sys.stderr)
            print(host_b.tail(50), file=sys.stderr)
            return 1
        guest_b = Endpoint(args.godot, "guest_b", {**expect_env, "RPG_DR_TOKEN": token_b})
        endpoints.append(guest_b)
        guest_b.start()
        host_b_rc, host_b_raw, host_b_checks, host_b_failures = host_b.finish(45.0)
        guest_b_rc, guest_b_raw, guest_b_checks, guest_b_failures = guest_b.finish(25.0)
        if host_b_failures != 0:
            print("--- host_b tail ---\n" + host_b.tail(50), file=sys.stderr)
        if guest_b_failures != 0:
            print("--- guest_b tail ---\n" + guest_b.tail(50), file=sys.stderr)
        c.check(host_b_rc == 0 and host_b_failures == 0 and host_b_checks > 0, f"host_b 进程通过（rc={host_b_rc}, checks={host_b_checks}, failures={host_b_failures}）")
        c.check(guest_b_rc == 0 and guest_b_failures == 0 and guest_b_checks > 0, f"guest_b 进程通过（rc={guest_b_rc}, checks={guest_b_checks}, failures={guest_b_failures}）")
        hb = parse_result(host_b, host_b_raw, "host_b")
        gb = parse_result(guest_b, guest_b_raw, "guest_b")
        c.check(bool(hb.get("ok")) and bool(gb.get("ok")), "阶段 2 两端输出有效结果 JSON（ok=true）")
        # 重启恢复：钱包/货舱/实际泊位/市场版本/库存
        c.check(bool(hb.get("restored")) and int(hb.get("restored_wallet", -1)) == int(ha.get("guest_wallet", -2)) and int(hb.get("restored_berth", -1)) == int(ha.get("guest_berth", -2)), f"host_b 读档恢复 guest 钱包 {hb.get('restored_wallet')} 与实际泊位 #{hb.get('restored_berth')}")
        c.check(int(hb.get("restored_stock_chip", -1)) == int(ha.get("stock_chip", -2)) and int(hb.get("restored_stock_cell", -1)) == int(ha.get("stock_cell", -2)), f"host_b 读档恢复真实库存（compute_chip={hb.get('restored_stock_chip')}, fusion_cell={hb.get('restored_stock_cell')}）")
        c.check(int((hb.get("restored_versions") or {}).get("qiming_station/compute_chip", -1)) == int((ha.get("market_versions") or {}).get("qiming_station/compute_chip", -2)) == 1, f"host_b 恢复市场版本 compute_chip v{hb.get('restored_versions', {}).get('qiming_station/compute_chip')}")
        c.check(bool(gb.get("resume")) and int(gb.get("wallet_restored", -1)) == int(ha.get("guest_wallet", -2)) and int(gb.get("berth_restored", -1)) == int(ha.get("guest_berth", -2)), f"guest_b 新进程重连 resume=true，快照恢复钱包 {gb.get('wallet_restored')}/泊位 #{gb.get('berth_restored')}")
        c.check(int(gb.get("restored_stock_chip", -1)) == int(ha.get("stock_chip", -2)) and int(gb.get("restored_stock_cell", -1)) == int(ha.get("stock_cell", -2)) and int(gb.get("restored_ver_compute", -1)) == 1 and int(gb.get("restored_ver_cell", -1)) == 0, f"guest_b 快照恢复市场版本（compute_chip v{gb.get('restored_ver_compute')}, fusion_cell v{gb.get('restored_ver_cell')}）与库存 chip={gb.get('restored_stock_chip')}/cell={gb.get('restored_stock_cell')}")
        # 重启后重复回执一致：同 command_id 重放返回原回执（同 original_seq/spent），钱包/货舱/版本/库存不重复变化
        c.check(bool(hb.get("dup_ok")) and bool(gb.get("dup_ok")) and int(hb.get("dup_original_seq", -1)) == int(gb.get("dup_original_seq", -2)) == int(ga.get("buy_seq", -3)) and int(hb.get("dup_spent", -1)) == int(gb.get("dup_spent", -2)) == int(ga.get("buy_spent", -3)), f"重启后重放原 command_id 返回 duplicate 原回执（original_seq={hb.get('dup_original_seq')}，spent={hb.get('dup_spent')}）")
        c.check(int(hb.get("wallet_after_dup", -1)) == int(ha.get("guest_wallet", -2)) and int(hb.get("stock_chip_after", -1)) == int(ha.get("stock_chip", -2)), "重启后幂等重放不重复扣款/出库（钱包与 compute_chip 库存不变）")
        # 重启后停靠状态持久化：无需重新靠泊即可继续买入
        c.check(int(hb.get("wallet_after", -1)) == int(ha.get("guest_wallet", -2)) - int(hb.get("fusion_spent", 0)) and int(hb.get("wallet_after", -1)) == int(gb.get("buy2_wallet", -2)), f"重启后停靠中买入 fusion_cell 成功（花费 {hb.get('fusion_spent')}，钱包 {ha.get('guest_wallet')}→{hb.get('wallet_after')}）")
        c.check(int((hb.get("cargo_after") or {}).get("compute_chip", 0)) == 1 and int((hb.get("cargo_after") or {}).get("fusion_cell", 0)) == 1 and int((gb.get("cargo") or {}).get("compute_chip", 0)) == 1 and int((gb.get("cargo") or {}).get("fusion_cell", 0)) == 1, "重启后货舱 compute_chip=1 + fusion_cell=1 跨端一致")
        c.check(int((hb.get("market_versions_after") or {}).get("qiming_station/compute_chip", -1)) == 1 and int((hb.get("market_versions_after") or {}).get("qiming_station/fusion_cell", -1)) == 1 and int(hb.get("stock_cell_after", -1)) == int(ha.get("stock_cell", -2)) - 1, f"重启后市场版本 compute_chip v1/fusion_cell v1，真实库存 fusion_cell {ha.get('stock_cell')}→{hb.get('stock_cell_after')}")
        c.check(int(gb.get("stock_cell", -1)) == int(hb.get("stock_cell_after", -2)) and int(gb.get("wallet", -1)) == int(hb.get("wallet_after", -2)), "重启后 guest_b 视图钱包/库存与 host_b 权威端一致")
        # 重启后离泊：释放持久化泊位，站外对角锚位 344px 重生舰船，来宾场景接回本机舰节点
        c.check(bool(hb.get("undock_ok")) and str(hb.get("docked_after")) == "" and int(hb.get("berth_after", 0)) == -1 and float(hb.get("ship_dist", 999.0)) < 12.0, f"host_b: 重启后离泊释放泊位并在站外对角锚位 344px 重生舰船（偏差 {float(hb.get('ship_dist', -1.0)):.1f}px）")
        c.check(bool(gb.get("undock_ok")) and bool(gb.get("own_attached")) and bool(gb.get("local_state_null")) and bool(gb.get("no_battle_hosts")), "guest_b: 重启后离泊成功、本机舰节点重新接回，全程无本地 UniverseState")
        hb_ship = hb.get("restored_ship") or {}
        hb_undock = hb.get("undock_ship") or {}
        c.check(int(hb_ship.get("hp", -1)) == int(berth_ship.get("hp", -2)) and 0 < int(hb_ship.get("hp", 500)) < 500 and not bool(hb_ship.get("dead", True)), f"host_b 读档恢复泊位受损舰体 HP {hb_ship.get('hp')}（未回满 500）")
        hb_undock_ammo0 = int(((hb_undock.get("weapons") or [{}])[0]).get("ammo", -1))
        c.check(int(hb_undock.get("hp", -1)) == int(berth_ship.get("hp", -2)) and hb_undock_ammo0 == berth_ammo0 and not bool(hb_undock.get("weapons_armed", True)), f"host_b 重启离泊重建保留受损 HP {hb_undock.get('hp')}/弹药 {hb_undock_ammo0}/武器保险关闭")
        c.check(int(gb.get("undock_hp", -1)) == int(berth_ship.get("hp", -2)) and 0 < int(gb.get("undock_hp", 500)) < 500 and abs(float(gb.get("undock_shield", -1.0)) - float(berth_ship.get("shield", -2.0))) < 2.0 and not bool(gb.get("undock_weapons_armed", True)), f"guest_b 重启离泊快照保留受损 HP {gb.get('undock_hp')}/盾 {float(gb.get('undock_shield', -1.0)):.1f}（未回满）")
        # 统计
        stats_b = hb.get("stats", {})
        c.check(int(stats_b.get("duplicates", 0)) >= 1 and int(stats_b.get("reconnects", 0)) >= 2 and int(stats_b.get("peak_online", 0)) >= 2, f"host_b 统计：reconnects={stats_b.get('reconnects')}, duplicates={stats_b.get('duplicates')}, commands_applied={stats_b.get('commands_applied')}")
        c.check(int(stats_b.get("commands_applied", 0)) >= 2, f"host_b 恢复后提交真实交易与离泊命令（commands_applied={stats_b.get('commands_applied')}）")
        # ---------- 阶段 3：host_c 读“太空保存” + guest_c 新进程重连 ----------
        space_expect = {
            "RPG_DR_PORT": str(port_c),
            "RPG_DR_OPERATOR": operator,
            "RPG_DR_SAVE_SPACE": save_space_path,
            "RPG_DR_OLD_TOKEN": token_a,
            **ship_env(space_ship),
        }
        host_c = Endpoint(args.godot, "host_c", {**space_expect, "RPG_DR_TOKEN": token_c})
        endpoints.append(host_c)
        host_c.start()
        ready_c = host_c.wait_line(READY_PREFIX, 30.0)
        if not ready_c:
            print("host_c did not become ready; tail:", file=sys.stderr)
            print(host_c.tail(50), file=sys.stderr)
            return 1
        guest_c = Endpoint(args.godot, "guest_c", {**space_expect, "RPG_DR_TOKEN": token_c})
        endpoints.append(guest_c)
        guest_c.start()
        host_c_rc, host_c_raw, host_c_checks, host_c_failures = host_c.finish(45.0)
        guest_c_rc, guest_c_raw, guest_c_checks, guest_c_failures = guest_c.finish(25.0)
        if host_c_failures != 0:
            print("--- host_c tail ---\n" + host_c.tail(50), file=sys.stderr)
        if guest_c_failures != 0:
            print("--- guest_c tail ---\n" + guest_c.tail(50), file=sys.stderr)
        c.check(host_c_rc == 0 and host_c_failures == 0 and host_c_checks > 0, f"host_c 进程通过（rc={host_c_rc}, checks={host_c_checks}, failures={host_c_failures}）")
        c.check(guest_c_rc == 0 and guest_c_failures == 0 and guest_c_checks > 0, f"guest_c 进程通过（rc={guest_c_rc}, checks={guest_c_checks}, failures={guest_c_failures}）")
        hc = parse_result(host_c, host_c_raw, "host_c")
        gc = parse_result(guest_c, guest_c_raw, "guest_c")
        c.check(bool(hc.get("ok")) and bool(gc.get("ok")), "阶段 3 两端输出有效结果 JSON（ok=true）")
        hc_ship = hc.get("restored_ship") or {}
        gc_row = gc.get("row") or {}
        sp_pos = space_ship.get("position") or [0.0, 0.0]
        hc_pos = hc_ship.get("position") or [0.0, 0.0]
        c.check(bool(hc.get("restored")) and int(hc_ship.get("hp", -1)) == int(space_ship.get("hp", -2)) and 0 < int(hc_ship.get("hp", 500)) < 500 and not bool(hc_ship.get("dead", True)), f"host_c 读档恢复太空受损舰体 HP {hc_ship.get('hp')}（未回满 500）")
        c.check(abs(float(hc_pos[0]) - float(sp_pos[0])) < 1.5 and abs(float(hc_pos[1]) - float(sp_pos[1])) < 1.5, f"host_c 恢复太空姿态位置与保存一致（{hc_pos} vs {sp_pos}）")
        c.check(bool(gc.get("resume")) and int(gc_row.get("hp", -1)) == int(space_ship.get("hp", -2)) and 0 < int(gc_row.get("hp", 500)) < 500, f"guest_c 重连快照恢复太空受损 HP {gc_row.get('hp')}（未回满 500）")
        c.check(abs(float(gc_row.get("x", -99999)) - float(sp_pos[0])) < 6.0 and abs(float(gc_row.get("y", -99999)) - float(sp_pos[1])) < 6.0, "guest_c 重连快照恢复太空姿态位置")
        c.check(bool(gc.get("local_state_null")) and bool(gc.get("no_battle_hosts")), "guest_c 全程无本地 UniverseState / RpgBattleHosts")
        # 隔离
        roots = [ep.tmp_root for ep in endpoints]
        c.check(len(set(roots)) == 6 and all("rpg_dr_" in str(r) for r in roots), "六端使用各自独立的临时 HOME/用户目录")
        c.check(save_file.exists() and space_file.exists() and str(shared) not in [str(r) for r in roots], "存档文件位于独立共享临时目录（不在任何端点 HOME 内）")
    finally:
        for ep in endpoints:
            ep.cleanup()
        shutil.rmtree(shared, ignore_errors=True)
    c.check(all(not ep.tmp_root.exists() for ep in endpoints), "六端临时用户目录已清理")
    c.check(not shared.exists(), "共享临时目录与存档已清理")
    elapsed = time.monotonic() - started
    ok = not c.failures
    print(
        f"[dual_dock_restart] {'PASS' if ok else 'FAIL'} checks={c.count} failures={len(c.failures)} elapsed={elapsed:.1f}s | "
        f"buy wallet={ha.get('guest_wallet')} spent={ga.get('buy_spent')} | dock berth=#{ha.get('guest_berth')} flight={int(ga.get('dock_flight_ms', 0)) / 1000.0:.1f}s | "
        f"restart stock chip={hb.get('restored_stock_chip')} cell={hb.get('restored_stock_cell')} | post-buy wallet={hb.get('wallet_after')} cell_ver={hb.get('market_versions_after', {}).get('qiming_station/fusion_cell')} | "
        f"dup original_seq={hb.get('dup_original_seq')} spent={hb.get('dup_spent')} | ship hp={space_ship.get('hp')}->{hc_ship.get('hp')} berth_undock_hp={hb_undock.get('hp')}",
        flush=True,
    )
    if c.failures:
        for f in c.failures:
            print(f"  - {f}")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
