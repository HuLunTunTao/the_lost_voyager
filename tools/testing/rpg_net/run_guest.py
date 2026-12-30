#!/usr/bin/env python3
"""正常 RPG 会话来宾只读重力井真实多进程验收：同井 / 分井 / 四端（房主 + 3 来宾）。

每个端点独立 Godot 进程 + 独立临时 HOME/用户目录（macOS Godot 用户数据跟随 HOME，不触碰真实存档），
经 res://scripts/test/rpg_net_guest_endpoint.gd 驱动真实会话：
  房主：RpgSession.start_new_session(false) 进井 → RpgSession.host_net_room（默认回环）→ 唯一权威时钟；
  来宾：RpgNetRoomPage 点「加入房间」→ 自动进入 RpgGuestWell 只读呈现（不建本地 UniverseState/RpgBattleService/
        BattlefieldHost、不结算命中），权威快照位置插值、玩家舰与相机、HUD 连接状态、自动重连、防务客户端指令经同一网关。
驱动跨端断言并输出实测：平滑度（帧步 avg/max/p95、跳变帧、缓冲插值占比）、快照延迟（avg/max）、
快照间隔、服务端步耗时（单 tick avg/p95/max、帧 avg、每帧最大 tick 数、世界桥调用次数）。

用法（在 code/ 目录）：
  python3 tools/testing/rpg_net/run_guest.py [--scenario all|same_well|split_wells|four_endpoints]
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
ENDPOINT = "res://scripts/test/rpg_net_guest_endpoint.gd"
DEFAULT_GODOT = "/Applications/Godot/Godot.app/Contents/MacOS/Godot"
RESULT_PREFIX = "RPG_GUEST_RESULT "
READY_PREFIX = "RPG_GUEST_HOST_READY"
COMPLETE_RE = re.compile(r"^(\S+) COMPLETE checks=(\d+) failures=(\d+)")

SCENARIOS = {
    "same_well": {"guests": [("guest", "qiming_hub")], "commander": "guest", "reconnector": "guest", "host_ms": 19000},
    "split_wells": {"guests": [("guest", "red_iron_belt")], "commander": "guest", "reconnector": "guest", "host_ms": 19000},
    "four_endpoints": {
        "guests": [("g1", "qiming_hub"), ("g2", "qiming_hub"), ("g3", "red_iron_belt")],
        "commander": "g1",
        "reconnector": "g2",
        "host_ms": 24000,
    },
}


def free_udp_port() -> int:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    return port


class Endpoint:
    def __init__(self, godot: str, scenario: str, role: str, port: int, operator: str, token: str, host_ms: int):
        self.role = role
        self.operator = operator or role
        self.tmp_root = Path(tempfile.mkdtemp(prefix=f"rpg_guest_{role}_{self.operator}_"))
        for sub in ("data", "config", "cache", "tmp"):
            (self.tmp_root / sub).mkdir()
        env = {k: v for k, v in os.environ.items() if not k.startswith(("VOYAGER_", "CPP_DRAW_", "RPG_GUEST_"))}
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
                "RPG_GUEST_ROLE": role,
                "RPG_GUEST_SCENARIO": scenario,
                "RPG_GUEST_PORT": str(port),
                "RPG_GUEST_OPERATOR": operator,
                "RPG_GUEST_TOKEN": token,
                "RPG_GUEST_HOST_MS": str(host_ms),
                "RPG_GUEST_WATCHDOG_MS": str(host_ms + 16000),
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

    def tail(self, n: int = 40) -> str:
        return "\n".join(self.lines[-n:])


class Checker:
    def __init__(self, scenario: str) -> None:
        self.scenario = scenario
        self.count = 0
        self.failures: list[str] = []

    def check(self, cond: bool, message: str) -> None:
        self.count += 1
        if not cond:
            self.failures.append(message)
            print(f"  [FAIL][{self.scenario}] {message}", flush=True)


def run_scenario(godot: str, scenario: str, args: argparse.Namespace) -> tuple[bool, dict]:
    cfg = SCENARIOS[scenario]
    guests = cfg["guests"]
    commander = cfg["commander"]
    reconnector = cfg["reconnector"]
    host_ms = args.host_ms or cfg["host_ms"]
    port = args.port or free_udp_port()
    c = Checker(scenario)
    endpoints: list[Endpoint] = []
    host = Endpoint(godot, scenario, "host", port, "", "", host_ms)
    endpoints.append(host)
    started = time.monotonic()
    host.start()
    ready = host.wait_line(READY_PREFIX, 20.0)
    if not ready:
        print(f"[{scenario}] host did not become ready; tail:", file=sys.stderr)
        print(host.tail(50), file=sys.stderr)
        if host.proc:
            host.proc.kill()
        for e in endpoints:
            e.cleanup()
        return False, {}
    guest_eps: dict[str, Endpoint] = {}
    for op, _well in guests:
        ge = Endpoint(godot, scenario, "guest", port, op, f"tok_{op}", host_ms)
        guest_eps[op] = ge
        endpoints.append(ge)
        ge.start()
    host_rc, host_raw, host_checks, host_failures = host.finish(host_ms / 1000.0 + 18.0)
    guest_out: dict[str, tuple[int, str, int, int]] = {}
    for op, ge in guest_eps.items():
        guest_out[op] = ge.finish(30.0)
    elapsed = time.monotonic() - started
    h = {}
    try:
        h = json.loads(host_raw) if host_raw else {}
    except json.JSONDecodeError:
        h = {}
    g: dict[str, dict] = {}
    for op, (_rc, raw, _ck, _fl) in guest_out.items():
        try:
            g[op] = json.loads(raw) if raw else {}
        except json.JSONDecodeError:
            g[op] = {}
    # ---- 进程级 ----
    c.check(host_rc == 0 and host_failures == 0 and host_checks > 0, f"房主进程通过（rc={host_rc}, checks={host_checks}, failures={host_failures}）")
    if host_failures != 0:
        print(f"--- [{scenario}] host tail ---\n" + host.tail(50))
    for op, (rc, _raw, ck, fl) in guest_out.items():
        c.check(rc == 0 and fl == 0 and ck > 0, f"来宾 {op} 进程通过（rc={rc}, checks={ck}, failures={fl}）")
        if fl != 0:
            print(f"--- [{scenario}] guest {op} tail ---\n" + guest_eps[op].tail(50))
    c.check(bool(h.get("ok")), "房主输出有效结果 JSON（ok=true）")
    for op in guest_eps:
        c.check(bool(g[op].get("ok")), f"来宾 {op} 输出有效结果 JSON（ok=true）")
    # ---- 服务端步耗时 ----
    perf = h.get("perf", {})
    step_avg = float(perf.get("step_avg_ms", 999.0))
    step_p95 = float(perf.get("step_p95_ms", 999.0))
    step_max = float(perf.get("step_max_ms", 999.0))
    frame_avg = float(perf.get("frame_avg_ms", 999.0))
    frame_p95 = float(perf.get("frame_p95_ms", 999.0))
    ticks = int(perf.get("ticks", 0))
    c.check(ticks > 200 and int(perf.get("step_samples", 0)) > 200, f"房主服务端步采样充足（ticks={ticks}, samples={perf.get('step_samples')}）")
    c.check(step_avg < 8.0 and step_p95 < 24.0 and step_max < 80.0, f"房主单 tick 权威步耗时在预算内（avg={step_avg:.3f}ms p95={step_p95:.3f}ms max={step_max:.3f}ms）")
    c.check(frame_avg < 16.0 and frame_p95 < 40.0, f"房主每帧轮询+提交耗时在预算内（avg={frame_avg:.3f}ms p95={frame_p95:.3f}ms max={float(perf.get('frame_max_ms', 999.0)):.3f}ms, max_ticks_per_frame={perf.get('max_ticks_per_frame')}）")
    c.check(int(perf.get("catchup_frames", 0)) == 0, f"房主无大跨度补帧（catchup_frames={perf.get('catchup_frames')}）")
    # ---- 房主权威统计与按井快照 ----
    stats = h.get("stats", {})
    c.check(int(stats.get("joins", 0)) >= 1 + len(guests), f"房主会话绑定房主 + {len(guests)} 位来宾（joins={stats.get('joins')}）")
    c.check(int(stats.get("disconnects", 0)) >= 1 and int(stats.get("reconnects", 0)) >= 1, f"房主记录来宾断线与重连（disconnects={stats.get('disconnects')}, reconnects={stats.get('reconnects')}）")
    c.check(int(stats.get("ship_inputs_applied", 0)) >= len(guests), f"房主应用来宾 ShipCommand（applied={stats.get('ship_inputs_applied')}）")
    c.check(int(stats.get("version_conflicts", 0)) >= 1, f"房主拒绝来宾旧版本军令 version_conflicts={stats.get('version_conflicts')}")
    expect_forbidden = 1 + (2 if scenario == "four_endpoints" else 0)
    c.check(int(stats.get("forbidden", 0)) >= expect_forbidden, f"房主拒绝来宾越权/非长官防务指令 forbidden={stats.get('forbidden')}（期望 ≥{expect_forbidden}）")
    moves = h.get("moves", {})
    for op, well in guests:
        c.check(bool(moves.get(op, False)), f"房主确认来宾 {op} 的 ShipCommand 驱动 {well} 井真实舰船移动")
    host_ids = set(h.get("host_snapshot_ids", []))
    c.check("player" in host_ids, "房主 qiming_hub 快照含真实玩家舰 player")
    for op, well in guests:
        ship_id = f"{op}_ship"
        if well == "qiming_hub":
            c.check(ship_id in host_ids, f"房主 qiming_hub 快照含同井来宾舰 {ship_id}")
        else:
            c.check(ship_id not in host_ids, f"房主 qiming_hub 快照不含他井来宾舰 {ship_id}")
            wsnap = h.get("guest_well_snapshots", {}).get(op, {})
            wids = set(wsnap.get("ship_ids", []))
            c.check(wsnap.get("well") == well and ship_id in wids and "player" not in wids, f"房主侧 {op} 所在井 {well} 快照含 {ship_id} 且不含 player（按井隔离）")
    order_id = int(h.get("order_id", 0))
    c.check(order_id > 0, f"房主真实 RpgDefense 记录长官 {commander} 的来宾军令 order_id={order_id}")
    # ---- 来宾指标 ----
    for op, well in guests:
        res = g[op]
        m = res.get("metrics", {})
        c.check(res.get("well") == well and res.get("own_ship") == f"{op}_ship", f"来宾 {op} 井={res.get('well')} 本机舰={res.get('own_ship')}（期望 {well}/{op}_ship）")
        c.check(bool(res.get("local_state_null")) and bool(res.get("no_battle_hosts")), f"来宾 {op} 全程无本地 UniverseState / RpgBattleHosts（不结算命中）")
        # 平滑度
        own_steps = int(m.get("own_steps", 0))
        step_avg_px = float(m.get("moving_step_avg_px", 0.0))
        step_med = float(m.get("moving_step_median_px", 0.0))
        step_p95_px = float(m.get("moving_step_p95_px", 0.0))
        step_max_px = float(m.get("step_max_px", 999.0))
        jump_frames = int(m.get("jump_frames", 999))
        buffered = int(m.get("buffered_frames", 0))
        extrap = int(m.get("extrapolated_frames", 0))
        hold = int(m.get("hold_frames", 0))
        buf_ratio = buffered / max(1, buffered + extrap + hold)
        c.check(own_steps >= 60 and int(m.get("moving_steps", 0)) >= 40, f"来宾 {op} 插值帧步样本充足（own_steps={own_steps}, moving={m.get('moving_steps')}）")
        c.check(step_avg_px > 0.1 and step_max_px <= 12.0 and step_p95_px <= 8.0, f"来宾 {op} 位置插值平滑（移动帧 avg={step_avg_px:.3f}px median={step_med:.3f}px p95={step_p95_px:.3f}px / 全部帧 max={step_max_px:.3f}px，阈值 max≤12）")
        c.check(jump_frames == 0, f"来宾 {op} 无跳变帧（jump_frames={jump_frames}, 阈值 {float(m.get('jump_threshold_px', 0.0)):.2f}px）")
        c.check(buf_ratio >= 0.55 and buffered >= 20, f"来宾 {op} 多数帧处于样本缓冲插值（buffered={buffered}/{buffered + extrap + hold} = {buf_ratio * 100:.0f}%, extrap={extrap}, hold={hold}）")
        c.check(int(m.get("ship_node_count", 0)) >= 1 and int(m.get("frames", 0)) > 100, f"来宾 {op} 只读呈现舰船节点={m.get('ship_node_count')}，渲染帧={m.get('frames')}")
        # 快照延迟/间隔
        snap_n = int(m.get("snapshot_count", 0))
        lat_avg = float(m.get("snapshot_latency_avg_ms", -1.0))
        lat_max = float(m.get("snapshot_latency_max_ms", -1.0))
        int_avg = float(m.get("snapshot_interval_avg_ms", -1.0))
        int_max = float(m.get("snapshot_interval_max_ms", -1.0))
        age = int(m.get("last_snapshot_age_ms", 9999))
        c.check(snap_n >= 10, f"来宾 {op} 收到权威快照 {snap_n} 份")
        c.check(0.0 <= lat_avg <= 80.0 and 0.0 <= lat_max <= 300.0, f"来宾 {op} 快照延迟在预算内（avg={lat_avg:.1f}ms max={lat_max:.1f}ms）")
        c.check(50.0 <= int_avg <= 220.0 and int_max <= 700.0, f"来宾 {op} 快照间隔符合 10Hz 节奏（avg={int_avg:.1f}ms max={int_max:.1f}ms）")
        c.check(0 <= age <= 350, f"来宾 {op} 持续接收快照（距上次 {age}ms）")
        c.check(int(m.get("input_acks_ok", 0)) >= 1 and bool(m.get("last_ack", {}).get("ok", False)), f"来宾 {op} 收到权威 ShipCommand 回执 ok")
        # 按井快照内容
        ids = set(m.get("ship_ids", []))
        c.check(f"{op}_ship" in ids, f"来宾 {op} 快照含本机舰 {op}_ship")
        c.check(("player" in ids) == (well == "qiming_hub"), f"来宾 {op} 的 player 可见性符合所在井（well={well}, player_in={('player' in ids)}）")
        if scenario == "four_endpoints":
            if op in ("g1", "g2"):
                c.check({"g1_ship", "g2_ship"}.issubset(ids) and "g3_ship" not in ids, f"来宾 {op} 同井快照含 g1_ship/g2_ship 不含 g3_ship（{sorted(ids)}）")
            else:
                c.check("g3_ship" in ids and not ({"player", "g1_ship", "g2_ship"} & ids), f"来宾 g3 分井快照只含 g3_ship（{sorted(ids)}）")
        elif scenario == "split_wells":
            c.check("player" not in ids and "qiming_guard_a" not in ids, f"来宾 {op} 分井快照不含 qiming_hub 舰船（{sorted(ids)}）")
        # 防务网关
        if op == commander:
            c.check(bool(res.get("defense_ok")) and int(res.get("order_id", 0)) == order_id, f"来宾 {op} 防务面板经同一网关的军令 order_id={res.get('order_id')} 与房主一致（{order_id}）")
            c.check(int(res.get("order_seq", 0)) >= 1 and int(res.get("order_version", -1)) >= 0, f"来宾 {op} 军令带序号 {res.get('order_seq')} 与目标版本 {res.get('order_version')}")
            c.check(bool(res.get("old_conflict_ok")), f"来宾 {op} 旧目标版本经权威被拒 version_conflict 并附当前状态")
            c.check(bool(res.get("defense_forbidden_ok")), f"来宾 {op} 越权驻防经同一网关被拒 forbidden")
        else:
            c.check(bool(res.get("defense_forbidden_ok")), f"来宾 {op} 防务面板经同一网关提交被拒 forbidden（绑定身份复核）")
        if op == reconnector:
            c.check(bool(res.get("reconnect_ok")), f"来宾 {op} 断线提示 + 自动重连恢复并收到重连后快照")
            c.check(int(m.get("disconnect_count", 0)) >= 1 and int(m.get("reconnect_ok_count", 0)) >= 1, f"来宾 {op} 记录断线/重连成功（{m.get('disconnect_count')}/{m.get('reconnect_ok_count')}）")
    # ---- 临时用户目录独立且清理 ----
    roots = [e.tmp_root for e in endpoints]
    c.check(len(set(roots)) == len(roots) and all(f"rpg_guest_" in str(r) for r in roots), "各端使用各自独立的临时 HOME/用户目录")
    for e in endpoints:
        e.cleanup()
    c.check(all(not e.tmp_root.exists() for e in endpoints), "临时用户目录已清理")
    ok = not c.failures
    print(
        f"[{scenario}] {'PASS' if ok else 'FAIL'} checks={c.count} failures={len(c.failures)} elapsed={elapsed:.1f}s | "
        f"server step avg={step_avg:.3f}ms p95={step_p95:.3f}ms max={step_max:.3f}ms frame_avg={frame_avg:.3f}ms ticks={ticks} | "
        + " | ".join(
            f"{op}: smooth move_avg={float(g[op].get('metrics', {}).get('moving_step_avg_px', 0)):.2f}px p95={float(g[op].get('metrics', {}).get('moving_step_p95_px', 0)):.2f}px max={float(g[op].get('metrics', {}).get('step_max_px', 0)):.2f}px jumps={g[op].get('metrics', {}).get('jump_frames')} buf={int(g[op].get('metrics', {}).get('buffered_frames', 0))} lat={float(g[op].get('metrics', {}).get('snapshot_latency_avg_ms', -1)):.1f}/{float(g[op].get('metrics', {}).get('snapshot_latency_max_ms', -1)):.1f}ms int={float(g[op].get('metrics', {}).get('snapshot_interval_avg_ms', -1)):.0f}ms"
            for op in guest_eps
        ),
        flush=True,
    )
    if c.failures:
        for f in c.failures:
            print(f"  - {f}")
    return ok, {"scenario": scenario, "checks": c.count, "failures": len(c.failures), "elapsed": elapsed, "step_avg_ms": step_avg, "step_p95_ms": step_p95, "step_max_ms": step_max, "frame_avg_ms": frame_avg, "ticks": ticks}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--godot", default=DEFAULT_GODOT)
    parser.add_argument("--scenario", default="all", choices=["all", *SCENARIOS.keys()])
    parser.add_argument("--host-ms", type=int, default=0)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    if not Path(args.godot).exists():
        print(f"godot not found: {args.godot}", file=sys.stderr)
        return 2
    names = list(SCENARIOS.keys()) if args.scenario == "all" else [args.scenario]
    results = []
    all_ok = True
    t0 = time.monotonic()
    for name in names:
        ok, info = run_scenario(args.godot, name, args)
        all_ok = all_ok and ok
        results.append(info)
    total_checks = sum(r.get("checks", 0) for r in results)
    total_failures = sum(r.get("failures", 0) for r in results)
    print(f"rpg_net_guest: {'PASS' if all_ok else 'FAIL'} scenarios={len(results)} checks={total_checks} failures={total_failures} elapsed_s={time.monotonic() - t0:.1f}")
    return 0 if all_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
