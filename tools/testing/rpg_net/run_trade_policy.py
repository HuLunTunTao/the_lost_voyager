#!/usr/bin/env python3
"""真实双进程（房主 + 来宾）市场交易与保护贸易政策网络权威命令验收。

每端独立 Godot 进程 + 独立临时 HOME/用户目录（macOS Godot 用户数据跟随 HOME，不触碰真实存档），
经 res://scripts/test/rpg_net_trade_policy_endpoint.gd 驱动真实会话：
  - 真实靠泊/离泊：房间配置 docked_station 被忽略（来宾初始未停靠，交易 not_docked）；来宾经真实 ShipCommand 飞行到站并减速，
    发 dock 命令由房主校验位置/速度/站点/空闲泊位并分配泊位、舰船入泊移出太空；离泊释放泊位并在站外重新生成舰船（交易 not_docked），
    再次飞行靠泊成功；
  - 抢最后一件货：房主（本地网关）与来宾（GuestTradePolicyPanel→同一网关）同时以市场版本 0 提交买入 red_iron_ore（库存 1），
    只成交一次，另一方 version_conflict + 当前状态（库存 0 / v1）；刷新版本重试 sold_out；重放不重复成交；
  - 来宾正常买入/旧版本/他井校验；硬断线自动重连后同 command_id/seq 重放取回 duplicate 原回执且不重复扣款；
  - 保护贸易政策：非法批次整批拒绝；合法原子批次（protect_trade + tax_rate）pending、重复提交幂等；
    房主推进星历周期结算生效（protect_trade true / tax 200 / 版本+1），guest 快照与 policy_changed 事件同步；
    提交后撤回批次不生效；撤销 guest 首脑权限后 guest 提交 forbidden；新首脑 player 经房主网关提交并撤回批次；
  - 跨端断言市场库存/版本/钱包/货舱/政策状态一致与房主统计/性能。

用法（在 code/ 目录）：python3 tools/testing/rpg_net/run_trade_policy.py [--godot ...] [--host-ms 22000]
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
ENDPOINT = "res://scripts/test/rpg_net_trade_policy_endpoint.gd"
DEFAULT_GODOT = "/Applications/Godot/Godot.app/Contents/MacOS/Godot"
RESULT_PREFIX = "RPG_TP_RESULT "
READY_PREFIX = "RPG_TP_HOST_READY"
COMPLETE_RE = re.compile(r"^(\S+) COMPLETE checks=(\d+) failures=(\d+)")


def free_udp_port() -> int:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    return port


class Endpoint:
    def __init__(self, godot: str, role: str, port: int, operator: str, token: str, host_ms: int, gov: str = ""):
        self.role = role
        self.tmp_root = Path(tempfile.mkdtemp(prefix=f"rpg_tp_{role}_"))
        for sub in ("data", "config", "cache", "tmp"):
            (self.tmp_root / sub).mkdir()
        env = {k: v for k, v in os.environ.items() if not k.startswith(("VOYAGER_", "CPP_DRAW_", "RPG_TP_"))}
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
                "RPG_TP_ROLE": role,
                "RPG_TP_PORT": str(port),
                "RPG_TP_OPERATOR": operator,
                "RPG_TP_TOKEN": token,
                "RPG_TP_HOST_MS": str(host_ms),
                "RPG_TP_WATCHDOG_MS": str(host_ms + 16000),
                "RPG_TP_GOV": gov,
            }
        )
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


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--godot", default=DEFAULT_GODOT)
    parser.add_argument("--host-ms", type=int, default=22000)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    if not Path(args.godot).exists():
        print(f"godot not found: {args.godot}", file=sys.stderr)
        return 2
    port = args.port or free_udp_port()
    operator = "guest"
    token = "tok_guest"
    c = Checker()
    host = Endpoint(args.godot, "host", port, operator, token, args.host_ms)
    guest = Endpoint(args.godot, "guest", port, operator, token, args.host_ms)
    started = time.monotonic()
    host.start()
    ready_line = host.wait_line(READY_PREFIX, 20.0)
    if not ready_line:
        print("host did not become ready; tail:", file=sys.stderr)
        print(host.tail(50), file=sys.stderr)
        if host.proc:
            host.proc.kill()
        host.cleanup()
        guest.cleanup()
        return 1
    try:
        ready_info = json.loads(ready_line[len(READY_PREFIX):].strip())
    except json.JSONDecodeError:
        ready_info = {}
    gov = str(ready_info.get("gov", ""))
    guest.env["RPG_TP_GOV"] = gov
    guest.start()
    host_rc, host_raw, host_checks, host_failures = host.finish(args.host_ms / 1000.0 + 16.0)
    guest_rc, guest_raw, guest_checks, guest_failures = guest.finish(30.0)
    elapsed = time.monotonic() - started
    print(f"host: rc={host_rc} checks={host_checks} failures={host_failures} elapsed={elapsed:.1f}s")
    print(f"guest: rc={guest_rc} checks={guest_checks} failures={guest_failures}")
    c.check(host_rc == 0 and host_failures == 0 and host_checks > 0, f"房主进程通过（rc={host_rc}, checks={host_checks}, failures={host_failures}）")
    c.check(guest_rc == 0 and guest_failures == 0 and guest_checks > 0, f"来宾进程通过（rc={guest_rc}, checks={guest_checks}, failures={guest_failures}）")
    if host_failures != 0:
        print("--- host tail ---\n" + host.tail(50))
    if guest_failures != 0:
        print("--- guest tail ---\n" + guest.tail(50))
    try:
        h = json.loads(host_raw) if host_raw else {}
    except json.JSONDecodeError as exc:
        print(f"host result json decode failed ({exc}), len={len(host_raw)}, head={host_raw[:160]!r}", file=sys.stderr)
        h = {}
    try:
        g = json.loads(guest_raw) if guest_raw else {}
    except json.JSONDecodeError as exc:
        print(f"guest result json decode failed ({exc}), len={len(guest_raw)}, head={guest_raw[:160]!r}", file=sys.stderr)
        g = {}
    c.check(bool(h.get("ok")) and bool(g.get("ok")), "两端输出有效结果 JSON（ok=true）")
    # ---- 抢最后一件货：只成交一次 ----
    h_ok = bool(h.get("race_ok"))
    g_ok = bool(g.get("race_ok"))
    c.check(h_ok != g_ok, f"抢最后一件货只成交一次（房主 ok={h_ok}，来宾 ok={g_ok}）")
    loser_code = str(g.get("race_code") if h_ok else h.get("race_code"))
    c.check(loser_code in ("version_conflict", "sold_out", "insufficient_stock"), f"失败方收到明确拒绝（{loser_code}）")
    loser_state = g.get("race_state") if h_ok else h.get("race_state")
    c.check(int(loser_state.get("stock", -1)) == 0 and int(loser_state.get("version", -1)) == 1, f"失败方回执附当前状态（库存 0 / 市场版本 v1，实际 {loser_state}）")
    mstock = h.get("market_stock", {})
    c.check(int(mstock.get("red_iron_ore", -1)) == 0, f"真实市场 red_iron_ore 库存归零（{mstock.get('red_iron_ore')}）")
    c.check(int(h.get("market_versions", {}).get("qiming_station/red_iron_ore", -1)) == 1, f"市场版本 red_iron_ore=v1（{h.get('market_versions', {}).get('qiming_station/red_iron_ore')}）")
    c.check(int(g.get("red_iron_ore_stock", -1)) == 0, f"来宾快照 red_iron_ore 库存 0（{g.get('red_iron_ore_stock')}）")
    # 只有赢家持有 red_iron_ore 且扣款一致
    host_has_ore = int((h.get("host_cargo") or {}).get("red_iron_ore", 0))
    guest_has_ore = int((g.get("cargo") or {}).get("red_iron_ore", 0))
    c.check(host_has_ore + guest_has_ore == 1, f"仅一位买家得到 red_iron_ore（房主 {host_has_ore}，来宾 {guest_has_ore}）")
    c.check((host_has_ore == 1) == h_ok and (guest_has_ore == 1) == g_ok, "货物归属与成交结果一致")
    # ---- 来宾正常买入 + 重连幂等回执 ----
    c.check(bool(g.get("buy_ok")) and bool(g.get("dup_ok")) and int(g.get("dup_original_seq", -1)) == int(g.get("buy_seq", -2)), "来宾重连后同 command_id/seq 重放取回 duplicate 原回执")
    c.check(str(g.get("stale_code")) == "version_conflict" and str(g.get("wrong_well_code")) == "wrong_well", f"旧市场版本 version_conflict / 他井 wrong_well（{g.get('stale_code')}/{g.get('wrong_well_code')}）")
    chip_ver = int((h.get("market_versions") or {}).get("qiming_station/compute_chip", -1))
    c.check(chip_ver == 1, f"来宾买入 compute_chip 仅成交一次（市场版本 v{chip_ver}，幂等重放/旧版本/他井均未再成交）")
    c.check(int(g.get("wallet", -1)) == int(h.get("guest_wallet", -2)), f"来宾视图钱包 {g.get('wallet')} 与房主权威端口一致（{h.get('guest_wallet')}）")
    c.check(int(h.get("guest_wallet", 0)) == int(g.get("buy_wallet", -1)), f"幂等重放后钱包保持为买入后余额（{h.get('guest_wallet')} vs {g.get('buy_wallet')}）")
    c.check(int((h.get("guest_cargo") or {}).get("compute_chip", 0)) == 1 and int((g.get("cargo") or {}).get("compute_chip", 0)) == 1, "来宾权威/视图货舱 compute_chip 均为 1")
    c.check(bool(g.get("reconnect_ok")) and int(g.get("disconnect_count", 0)) >= 1 and int(g.get("reconnect_ok_count", 0)) >= 1, f"来宾断线自动重连并恢复快照（disconnect={g.get('disconnect_count')}, reconnect_ok={g.get('reconnect_ok_count')}）")
    c.check(bool(g.get("local_state_null")) and bool(g.get("no_battle_hosts")), "来宾全程无本地 UniverseState / RpgBattleHosts")
    # ---- 真实靠泊/离泊：正常飞行到站，房主校验位置/速度/站点/泊位；配置不伪造靠泊 ----
    c.check(str(g.get("pre_dock_code")) == "not_docked", f"来宾未实际靠泊时交易被拒 not_docked（{g.get('pre_dock_code')}）")
    c.check(bool(g.get("dock_ok")) and int(g.get("dock_berth", -1)) >= 0 and int(g.get("dock_sent", 0)) > 0, f"来宾经真实 ShipCommand 飞行到站并靠泊成功（泊位 #{g.get('dock_berth')}，输入 {g.get('dock_sent')} 条，{int(g.get('dock_flight_ms', 0)) / 1000.0:.1f}s）")
    c.check(str(h.get("guest_docked")) == "qiming_station" and int(h.get("guest_berth", -1)) == int(g.get("dock_berth", -2)) and not bool(h.get("guest_ship_present", True)), f"房主权威端记录实际停靠站/泊位 #{h.get('guest_berth')} 且来宾舰已入泊移出太空")
    c.check(bool(g.get("undock_ok")) and str(g.get("undocked_trade_code")) == "not_docked" and bool(g.get("redock_ok")) and int(g.get("redock_berth", -1)) >= 0, f"来宾离泊释放泊位（太空交易 not_docked）后再次正常飞行靠泊成功（泊位 #{g.get('redock_berth')}）")
    c.check(str(g.get("docked_station")) == "qiming_station" and int(g.get("berth", -1)) >= 0, f"来宾最终视图：停靠启明站/泊位 #{g.get('berth')}")
    # ---- 政策：原子批次 / 权限 / 结算 / 撤回 / 失效权限 ----
    c.check(str(g.get("policy_invalid_code")) == "invalid_change", f"来宾政策批次含非法项被整批拒绝 invalid_change（{g.get('policy_invalid_code')}）")
    c.check(int(g.get("batch1", 0)) > 0 and bool(g.get("policy_dup_ok")), f"来宾原子批次 #%s 提交成功且重复提交幂等" % g.get("batch1"))
    c.check(str(h.get("host_forbid_code")) == "forbidden", f"非首脑房主发布保护贸易被拒 forbidden（{h.get('host_forbid_code')}）")
    c.check(bool(g.get("settled_ok")) and bool(g.get("protect_trade")) and int(g.get("tax_rate", -1)) == 200, f"来宾快照同步周期结算：保护贸易 true / 税率 200 / 版本 v{g.get('policy_version')}")
    c.check(bool(h.get("protect_trade")) and int(h.get("tax_bps", -1)) == 200 and int(h.get("policy_version", -1)) == int(h.get("policy_version0", -1)) + 1, f"房主真实政策结算：保护贸易 true / 税率 200 / 版本 v{h.get('policy_version0')}->v{h.get('policy_version')}")
    c.check(int(g.get("policy_version", -1)) == int(h.get("policy_version", -2)), f"政策版本跨端一致（guest v{g.get('policy_version')} / host v{h.get('policy_version')}）")
    c.check(int(g.get("policy_version0", -1)) == int(h.get("policy_version0", -2)), "初始政策版本跨端一致")
    c.check(bool(g.get("withdraw_ok")) and int(h.get("batches_withdrawn", 0)) >= 1 and int(h.get("pending", -1)) == 0 and bool(h.get("protect_trade")), f"来宾提交后撤回批次不生效（withdrawn={h.get('batches_withdrawn')}, pending={h.get('pending')}, protect={h.get('protect_trade')}）")
    c.check(bool(g.get("revoked_forbidden_ok")), "首脑权限撤销后来宾发布政策被拒 forbidden")
    c.check(bool(h.get("h_sub_ok")) and bool(h.get("h_wd_ok")) and int(h.get("service_level", -1)) == 1, f"新首脑 player 经房主网关提交/撤回批次成功且不生效（service_level={h.get('service_level')}）")
    c.check(int(g.get("batch2", 0)) > 0, "来宾撤回的第二批有真实批次号")
    # ---- 房主统计/性能/隔离 ----
    stats = h.get("stats", {})
    c.check(int(stats.get("joins", 0)) >= 2, f"房主绑定本地 player + 远程 guest（joins={stats.get('joins')}）")
    c.check(int(stats.get("disconnects", 0)) >= 1 and int(stats.get("reconnects", 0)) >= 1, f"房主记录来宾断线/重连（disconnects={stats.get('disconnects')}, reconnects={stats.get('reconnects')}）")
    c.check(int(stats.get("duplicates", 0)) >= 2, f"房主去重统计含重连幂等回执与政策重复提交（duplicates={stats.get('duplicates')}）")
    c.check(int(stats.get("version_conflicts", 0)) >= 1, f"房主记录版本冲突（version_conflicts={stats.get('version_conflicts')}）")
    c.check(int(stats.get("forbidden", 0)) >= 2, f"房主拒绝越权/失效权限命令（forbidden={stats.get('forbidden')}）")
    c.check(int(stats.get("commands_applied", 0)) >= 4, f"房主提交真实交易与政策命令（commands_applied={stats.get('commands_applied')}）")
    perf = h.get("perf", {})
    c.check(int(perf.get("ticks", 0)) > 120 and float(perf.get("step_avg_ms", 999.0)) < 8.0, f"房主服务端步耗时正常（ticks={perf.get('ticks')}, step_avg={float(perf.get('step_avg_ms', 0)):.3f}ms p95={float(perf.get('step_p95_ms', 0)):.3f}ms）")
    c.check(host.tmp_root != guest.tmp_root and "rpg_tp_host_" in str(host.tmp_root) and "rpg_tp_guest_" in str(guest.tmp_root), "两端使用各自独立的临时 HOME/用户目录")
    host.cleanup()
    guest.cleanup()
    c.check(not host.tmp_root.exists() and not guest.tmp_root.exists(), "临时用户目录已清理")
    ok = not c.failures
    print(
        f"[dual_trade_policy] {'PASS' if ok else 'FAIL'} checks={c.count} failures={len(c.failures)} elapsed={elapsed:.1f}s | "
        f"race host_ok={h_ok} guest_ok={g_ok} loser={loser_code} | stock red_iron_ore={mstock.get('red_iron_ore')} compute_chip={mstock.get('compute_chip')} chip_ver={chip_ver} | "
        f"policy protect={h.get('protect_trade')} tax={h.get('tax_bps')} ver={h.get('policy_version')} | "
        f"server step avg={float(perf.get('step_avg_ms', 0)):.3f}ms ticks={perf.get('ticks')}",
        flush=True,
    )
    if c.failures:
        for f in c.failures:
            print(f"  - {f}")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
