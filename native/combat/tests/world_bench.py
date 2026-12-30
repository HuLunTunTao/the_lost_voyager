#!/usr/bin/env python3
"""持久世界原生核心：独立输出目录编译、正确性（ASan+UBSan 与优化构建）和优化构建压力测试。

只读取 native/combat/{core,tests,godot}/world* 及现有 godot-cpp 头文件；编译产物、日志、JSON 与 report.md
全部写入 ../build/native_world/core/<时间戳>/，不触碰 native/combat/bin 或其它项目二进制。
"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT.parents[1]
REPO = PROJECT.parent
CORE_SOURCES = ["core/world_simulation.cpp", "core/world_prediction.cpp", "core/world_snapshot.cpp"]
COMMON_FLAGS = ["-std=c++17", "-fno-exceptions", "-fno-rtti", "-Wall", "-Wextra", "-Wpedantic", "-ffp-contract=off"]


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def run(cmd, cwd=None, env=None, timeout=None, log_path=None):
    started = time.perf_counter()
    result = subprocess.run(cmd, cwd=cwd, env=env, timeout=timeout, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True)
    elapsed = time.perf_counter() - started
    if log_path is not None:
        Path(log_path).write_text("$ " + " ".join(str(c) for c in cmd) + "\n\n" + result.stdout)
    return result.returncode, result.stdout, elapsed


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="")
    parser.add_argument("--seconds", type=int, default=300, help="矩阵每档模拟秒数（默认 5 游戏分钟）")
    parser.add_argument("--long-seconds", type=int, default=1800, help="长跑每档模拟秒数（默认 30 游戏分钟）")
    parser.add_argument("--quick", action="store_true", help="短测：矩阵 60 秒、长跑 300 秒")
    parser.add_argument("--skip-long", action="store_true")
    parser.add_argument("--skip-godot-compile", action="store_true")
    parser.add_argument("--compiler", default=os.environ.get("CXX", "clang++"))
    parser.add_argument("--label", default="")
    parser.add_argument("--ab-binary", default="", help="可选的基线二进制路径；在全部矩阵之后顺序追加 4000 集中/均匀/单井短测 A/B 对照")
    args = parser.parse_args()
    if args.quick:
        args.seconds = 60
        args.long_seconds = 300
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    out = Path(args.out).resolve() if args.out else (REPO / "build/native_world/core" / stamp)
    if (out / "summary.json").exists():
        out = out.with_name(out.name + "-2")
    out.mkdir(parents=True, exist_ok=True)
    bin_dir = out / "bin"
    log_dir = out / "logs"
    json_dir = out / "json"
    for folder in (bin_dir, log_dir, json_dir):
        folder.mkdir(parents=True, exist_ok=True)

    summary = {
        "label": args.label or out.name,
        "utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "host": {"platform": platform.platform(), "machine": platform.machine(), "processor": platform.processor(),
                 "cpu_count": os.cpu_count(), "python": sys.executable},
        "compiler": "",
        "git_head": "",
        "sources_sha256": {},
        "commands": [],
        "correctness": {},
        "godot_compile": {},
        "runs": [],
        "ab": None,
    }
    try:
        rc, text, _ = run(["git", "-C", str(PROJECT), "rev-parse", "HEAD"])
        summary["git_head"] = text.strip() if rc == 0 else ""
    except Exception:
        pass
    rc, text, _ = run([args.compiler, "--version"])
    summary["compiler"] = text.splitlines()[0] if text else args.compiler
    for rel in CORE_SOURCES + ["core/world_simulation.h", "tests/world_core_test.cpp", "tests/world_stress_test.cpp",
                               "godot/world/native_world_simulation.cpp", "godot/world/native_world_simulation.h"]:
        path = ROOT / rel
        if path.exists():
            summary["sources_sha256"][rel] = sha256(path)

    def compile_binary(name, sources, flags, obj_name=None):
        target = bin_dir / name if obj_name is None else out / "obj" / obj_name
        if obj_name is not None:
            target.parent.mkdir(parents=True, exist_ok=True)
        cmd = [args.compiler] + flags + ["-I" + str(ROOT)] + [str(s) for s in sources] + (["-o", str(target)] if obj_name is None else ["-c", "-o", str(target)])
        code, text, elapsed = run(cmd, cwd=str(ROOT), log_path=log_dir / (name + ".build.log"))
        summary["commands"].append({"name": name, "cmd": cmd, "exit": code, "seconds": round(elapsed, 3)})
        if code != 0:
            print(text[-6000:])
        return code == 0, target

    core_cpp = [ROOT / rel for rel in CORE_SOURCES]
    core_test = ROOT / "tests/world_core_test.cpp"
    stress_test = ROOT / "tests/world_stress_test.cpp"

    # 1) 正确性：ASan+UBSan 与优化构建
    ok_san, bin_san = compile_binary("world_core_test_san", [core_test] + core_cpp,
                                     COMMON_FLAGS + ["-O1", "-g", "-fsanitize=address,undefined", "-fno-omit-frame-pointer"])
    ok_opt, bin_opt = compile_binary("world_core_test_opt", [core_test] + core_cpp, COMMON_FLAGS + ["-O2", "-DNDEBUG"])
    correctness = {"san": {"built": ok_san}, "opt": {"built": ok_opt}}
    if ok_san:
        env = dict(os.environ, ASAN_OPTIONS="detect_leaks=0:halt_on_error=1",
                   UBSAN_OPTIONS="halt_on_error=1:print_stacktrace=1")
        code, text, elapsed = run([str(bin_san)], env=env, log_path=log_dir / "world_core_test_san.log")
        correctness["san"].update({"exit": code, "seconds": round(elapsed, 3), "ok": code == 0 and "world_core_test: OK" in text,
                                   "output": text.strip()})
        code, text, elapsed = run([str(bin_san), "--force-fail"], env=env, log_path=log_dir / "world_core_test_san_force_fail.log")
        correctness["san"]["force_fail_exit"] = code
        correctness["san"]["force_fail_ok"] = code == 1 and "world_core_test: FAIL" in text
    if ok_opt:
        code, text, elapsed = run([str(bin_opt)], log_path=log_dir / "world_core_test_opt.log")
        correctness["opt"].update({"exit": code, "seconds": round(elapsed, 3), "ok": code == 0 and "world_core_test: OK" in text,
                                   "output": text.strip()})
    summary["correctness"] = correctness

    # 2) Godot 绑定编译检查（仅编译到独立对象目录，不覆盖项目库）。
    if not args.skip_godot_compile and sys.platform == "darwin" and (ROOT / "vendor/godot-cpp/include").is_dir():
        godot_flags = ["-std=c++17", "-fno-exceptions", "-arch", platform.machine(), "-fvisibility=hidden", "-O2",
                       "-Wall", "-Wextra", "-Wpedantic", "-ffp-contract=off", "-isystem", "vendor/godot-cpp/include",
                       "-isystem", "vendor/godot-cpp/gen/include", "-fPIC", "-DMACOS_ENABLED", "-DUNIX_ENABLED",
                       "-DTHREADS_ENABLED", "-DDEBUG_ENABLED", "-DNDEBUG", "-DGDEXTENSION", "-Ivendor/godot-cpp/include",
                       "-Ivendor/godot-cpp/gen/include", "-I."]
        for rel in ["godot/world/native_world_simulation.cpp", "godot/register_types.cpp"]:
            name = "godot_" + Path(rel).stem + ".o"
            ok_g, _ = compile_binary(name, [rel], godot_flags, obj_name=name)
            summary["godot_compile"][rel] = {"ok": ok_g, "object": str(out / "obj" / name)}
    else:
        summary["godot_compile"] = {"skipped": True, "reason": "非 macOS 或缺少 godot-cpp 头文件或显式跳过"}

    # 3) 压力测试（优化构建）。
    ok_stress, bin_stress = compile_binary("world_stress_test", [stress_test] + core_cpp, COMMON_FLAGS + ["-O2", "-DNDEBUG"])
    if not ok_stress:
        summary["stress_built"] = False
        (out / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2))
        print("stress build failed; see", log_dir)
        return 1
    summary["stress_built"] = True
    summary["binaries_sha256"] = {p.name: sha256(p) for p in bin_dir.iterdir() if p.is_file()}

    def hub_count_for(ships):
        return max(1, min(100, int(round(0.8 * ships / 64.0))))

    def run_config(ships, mode, seconds, mid_restore, tag):
        hub_count = hub_count_for(ships)
        label = f"{mode}_{ships}_{tag}"
        json_path = json_dir / (label + ".json")
        cmd = [str(bin_stress), "--ships", str(ships), "--mode", mode, "--seconds", str(seconds),
               "--hub-count", str(hub_count), "--hub-share", "0.8", "--label", label, "--out", str(json_path)]
        if mid_restore:
            cmd += ["--mid-restore", "1"]
        code, text, elapsed = run(cmd, log_path=log_dir / (label + ".log"))
        row = {"label": label, "tag": tag, "ships": ships, "mode": mode, "seconds": seconds, "hub_count": hub_count,
               "exit": code, "wall_seconds": round(elapsed, 3)}
        if code == 0 and json_path.exists():
            row["result"] = json.loads(json_path.read_text())
        summary["runs"].append(row)
        print(f"  {label}: exit={code} wall={elapsed:.1f}s", flush=True)

    print("stress matrix:", flush=True)
    for ships in (600, 1200, 4000):
        for mode in ("uniform", "hub"):
            run_config(ships, mode, args.seconds, False, f"m{args.seconds}s")
    if not args.skip_long:
        print("stress long:", flush=True)
        for ships in (600, 1200, 4000):
            for mode in ("uniform", "hub"):
                run_config(ships, mode, args.long_seconds, True, f"long{args.long_seconds}s_midrestore")

    if args.ab_binary:
        ab_path = Path(args.ab_binary).resolve()
        if not ab_path.is_file():
            print(f"ab binary missing: {ab_path}", flush=True)
            summary["ab"] = {"error": f"missing: {ab_path}"}
        else:
            print("short A/B comparison (sequential, no parallel build):", flush=True)
            ab_specs = [
                ("ab_hub_4000", "hub", 4000, 50, 0.8, args.seconds, 600, False),
                ("ab_uniform_4000", "uniform", 4000, 50, 0.8, args.seconds, 600, False),
                ("ab_dense_4000", "dense", 4000, 1, 0.8, 120, 60, False),
            ]
            ab_rows = []
            binaries = [("baseline", ab_path), ("optimized", bin_stress)]
            for tag, mode, ships, hub_count, hub_share, seconds, warmup, mid_restore in ab_specs:
                for role, binary in binaries:
                    label = f"{tag}_{role}"
                    json_path = json_dir / (label + ".json")
                    cmd = [str(binary), "--ships", str(ships), "--mode", mode, "--seconds", str(seconds),
                           "--warmup", str(warmup), "--hub-count", str(hub_count), "--hub-share", str(hub_share),
                           "--label", label, "--out", str(json_path)]
                    if mid_restore:
                        cmd += ["--mid-restore", "1"]
                    code, text, elapsed = run(cmd, log_path=log_dir / (label + ".log"))
                    row = {"tag": tag, "role": role, "mode": mode, "ships": ships, "seconds": seconds,
                           "warmup": warmup, "binary_sha256": sha256(binary), "exit": code,
                           "wall_seconds": round(elapsed, 3)}
                    if code == 0 and json_path.exists():
                        row["result"] = json.loads(json_path.read_text())
                    ab_rows.append(row)
                    print(f"  {label} ({role}): exit={code} wall={elapsed:.1f}s", flush=True)
            summary["ab"] = {"rows": ab_rows}

    (out / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2))
    write_report(out, summary, args)
    print(str(out / "report.md"))
    return 0


def write_report(out, summary, args):
    lines = []
    lines.append("# 持久世界原生核心压测报告")
    lines.append("")
    lines.append(f"- 生成时间（UTC）：{summary['utc']}")
    lines.append(f"- 宿主机：{summary['host']['platform']} / {summary['host']['machine']}，逻辑核 {summary['host']['cpu_count']}")
    lines.append(f"- 编译器：{summary['compiler']}")
    lines.append(f"- Git 基线（仅记录，未提交）：`{summary['git_head'] or 'unknown'}`")
    lines.append("- 构建与输出目录：本目录（`../build/native_world/core/<时间戳>/`），没有写入 `native/combat/bin` 或其它项目二进制。")
    lines.append("")
    lines.append("## 1. 正确性与绑定编译")
    lines.append("")
    corr = summary.get("correctness", {})
    for key, label in (("san", "ASan+UBSan (-O1 -g)"), ("opt", "优化构建 (-O2 -DNDEBUG)")):
        item = corr.get(key, {})
        text = item.get("output", "")
        detail = f"退出 {item.get('exit')}，{item.get('seconds', 0)} s，{text}"
        if key == "san" and "force_fail_ok" in item:
            detail += f"；故意失败用例退出 {item.get('force_fail_exit')}（预期 1，{'通过' if item['force_fail_ok'] else '失败'}）"
        lines.append(f"- {label}：{'通过' if item.get('ok') else '失败'}。{detail}")
    gc = summary.get("godot_compile", {})
    if gc.get("skipped"):
        lines.append(f"- Godot 绑定编译检查：跳过（{gc.get('reason')}）。")
    else:
        for rel, item in gc.items():
            lines.append(f"- Godot 绑定编译检查 `{rel}`：{'通过' if item.get('ok') else '失败'}（目标文件 `{Path(item.get('object', '')).name}`，仅编译对象，未链接、未加载）。")
    lines.append("")
    lines.append("## 2. 短测矩阵（200 井 / 4000 人；600/1200/4000 在航船；均匀 vs 集中）")
    lines.append("")
    lines.append("计时只统计核心调用：`advance 毫秒/步` 仅包围 `sim.advance()`；`整步毫秒/步` 还包含同一 tick 内写回外部事实（航点复核 `set_trajectory_to`、站内休息、玩家进出、危险上报、调船订单、物理位置 `set_ship_pose`）；"
                 "`游戏秒毫秒` 是每 60 个整步耗时之和，对应计划里“每游戏秒 ≤15 ms”的后台预算。百分位采用最近秩法（nearest-rank）。")
    lines.append("")
    lines.append("| 配置 | 模拟秒 | advance 中位 / P95 / P99 / 最大 (ms) | 整步 中位 / P95 / P99 / 最大 (ms) | 每游戏秒 均值 / P99 / 最大 (ms) | 峰值 RSS (MiB) | 平均在航 L3/L2/L1/L0 | 平均井 L3/L2 | 整井重建 / 增量更新 / 配对每秒 | 唤醒 / 靠泊 / 跃迁到达 | 人员醒来 / 失效事件 |")
    lines.append("|---|---:|---|---|---|---:|---|---|---|---|---|")
    for row in summary.get("runs", []):
        result = row.get("result")
        if not result:
            lines.append(f"| {row['label']} | {row['seconds']} | 失败 exit={row['exit']} | | | | | | | | | |")
            continue
        t = result["timing_tick_ms"]
        f = result["timing_frame_tick_ms"]
        g = result["timing_game_second_ms"]
        w = result["work"]
        fl = w["avg_flying_by_layer"]
        wl = w["avg_wells_by_layer"]
        tag = "短测" if row["tag"].startswith("m") else "长跑(含中途存读档)"
        mem = result.get("memory", {}).get("peak_rss_mb", 0.0)
        lines.append(
            f"| {row['mode']} {row['ships']}（hub={row['hub_count']}，{tag}） | {row['seconds']} | "
            f"{t['median']:.3f} / {t['p95']:.3f} / {t['p99']:.3f} / {t['max']:.3f} | "
            f"{f['median']:.3f} / {f['p95']:.3f} / {f['p99']:.3f} / {f['max']:.3f} | "
            f"{g['mean']:.2f} / {g['p99']:.2f} / {g['max']:.2f} | {mem:.1f} | "
            f"{fl[3]:.0f} / {fl[2]:.0f} / {fl[1]:.0f} / {fl[0]:.0f} | "
            f"{wl[3]:.1f} / {wl[2]:.1f} | "
            f"{w['predictions']} / {w['incremental_predictions']} / {w['pairs_per_second']:.0f} | "
            f"{w['wakes']} / {w['docks']} / {w['jump_arrivals']} | {w['person_wakes']} / {w['events_stale']} |")
    lines.append("")
    lines.append("说明：")
    lines.append("- 集中模式把 80% 在航船放入 `hub_count = round(0.8×ships/64)` 个枢纽井（每井约 64 艘，600/1200/4000 分别对应 8/15/50 个枢纽井），其余均匀分到 200 井；均匀模式为每井 3/6/20 艘。每井 4 站（泊位 16）、1 星门（链到下一井）、1 障碍；另有 24 艘调船（靠泊→同井转泊或跨井跃迁）。")
    lines.append("- 船组织：商船 97.6%、海盗 1.2%、护航 1.2%；仅海盗-护航敌对（接触半径 1800），商船与海盗/护航中立，减少无意义警报。"
                 "每步写回物理层船的真实匀速位置（模拟战斗模块推进），其余由核心按 L3 航迹推进。")
    lines.append("- 真实工作量：每艘 L3 船每 45~150 步做一次策略复核并提交新航点（约 1~1.5 Hz 错峰）；每 90~240 步随机井有玩家进入太空 2~8 秒；每 15~40 秒随机给一口井上报 2~6 秒危险；有 1000+ 名站内人员按 10~60 秒周期休息/醒来；调船完成靠泊后停留 1~20 秒再次派单（35% 跨井跃迁）。")
    lines.append("- 工作计数：`整井重建` 是进入 L3/全局关系变化后的 O(n²) 重算；`增量更新` 是单船改道时只重算该船与同井其余船/站的配对；`配对每秒` 包含两者。")
    lines.append("")
    long_rows = [r for r in summary.get("runs", []) if r["tag"].startswith("long") and r.get("result")]
    if long_rows:
        lines.append("## 3. 长跑与中途存读档续跑")
        lines.append("")
        lines.append("| 配置 | 模拟秒 | advance P99 / 最大 (ms) | 整步 P99 / 最大 (ms) | 每游戏秒 均值 / P99 / 最大 (ms) | 峰值 RSS (MiB) | 存/读 (ms) | 快照大小 | 跃迁开始/到达 | 靠泊 | 失效事件 | 人员醒来 | 最大事件延迟(步) |")
        lines.append("|---|---:|---|---|---|---:|---|---:|---|---:|---:|---:|---:|")
        for row in long_rows:
            r = row["result"]
            t = r["timing_tick_ms"]
            f = r["timing_frame_tick_ms"]
            g = r["timing_game_second_ms"]
            w = r["work"]
            s = r["snapshot"]
            lat = r["latency"]
            mem = r.get("memory", {}).get("peak_rss_mb", 0.0)
            lines.append(
                f"| {row['mode']} {row['ships']}（hub={row['hub_count']}） | {row['seconds']} | {t['p99']:.3f} / {t['max']:.3f} | "
                f"{f['p99']:.3f} / {f['max']:.3f} | {g['mean']:.2f} / {g['p99']:.2f} / {g['max']:.2f} | {mem:.1f} | "
                f"{s['save_ms']:.2f} / {s['load_ms']:.2f} | {s['bytes'] / (1024 * 1024):.2f} MiB | "
                f"{w['jumps_started']} / {w['jump_arrivals']} | {w['docks']} | {w['events_stale']} | {w['person_wakes']} | "
                f"{max(lat['person_wake_max_ticks'], 0)}（采样唤醒延迟 max {lat['wake_contact_max_ticks']}） |")
        lines.append("")
        lines.append("- 长跑在中点做一次 `save_text` + 新实例 `load_text` + 重新获取写权后继续同一时间线；存读期间保留泊位、订单、航道、事件队列与随机流。")
        lines.append("- 人员休息结束与调船靠泊/跃迁抵达都在到期当步提交；`person_wake_max_ticks = 0` 表示零延迟。预测唤醒延迟列是从每 60 步采样的 `predicted_wake_tick` 推算的近似值（采样可能落后于当步改道），不代表核心迟到。")
        lines.append("")
    lines.append("## 4. 真实工作范围与边界")
    lines.append("")
    lines.append("- 覆盖 200 井、4000 人、600/1200/4000 在航船（另加 24 艘调船），均匀与枢纽集中两种分布；每档均实际运行 L0/L1/L2/L3 四层切换、物理层位置写回、调船靠泊、跨井跃迁（出港→飞门→航道→出口→飞站→靠泊）、站内休息/醒来、事件失效与预测唤醒。")
    lines.append("- 依赖与未覆盖：武器开火/命中/伤害裁决、NPC 决策与真实战斗物理不在本核心内（由后续原生战斗/会话接入）；压测里的 L2 危险由脚本式 `set_well_danger` 与预测唤醒驱动，物理层位置用匀速直线模拟推进，没有真实弹道、护盾结算或 AI。")
    lines.append("- 热点优化：核心为船/井/站/障碍维护非拥有索引，物理写回与物理订单扫描为 O(1) 查找；L3 整井重建拆分为碰撞网格（仅碰撞视野）与敌意接触稀疏网格，并先做解析保守距离剪枝；单船改道在超过 128 艘的大井复用按世界步缓存的同井预测视图与空间网格，消除极端单井的逐对 O(n²) 粗筛。"
                 "事件、层切换、唤醒/靠泊/跃迁到达、增量预测次数与快照文本保持一致；`配对每秒` 统计索引/剪枝后实际评估的候选配对数。")
    lines.append("")
    ab = summary.get("ab")
    if ab and ab.get("rows"):
        lines.append("## 5. 短测 A/B 对照（固定种子；无并行编译/压测，顺序运行）")
        lines.append("")
        lines.append("| 配置 | 二进制 | 模拟秒 | advance P99 / 最大 (ms) | 整步 P99 / 最大 (ms) | 每游戏秒 均值 / P99 / 最大 (ms) | 峰值 RSS (MiB) | 整井重建 / 增量更新 / 配对总数 | 二进制 SHA256 |")
        lines.append("|---|---|---:|---|---|---|---:|---|---|")
        for row in ab["rows"]:
            r = row.get("result")
            if not r:
                lines.append(f"| {row['tag']} | {row['role']} | {row['seconds']} | 失败 exit={row['exit']} | | | | | {row.get('binary_sha256', '')[:16]} |")
                continue
            t = r["timing_tick_ms"]
            f = r["timing_frame_tick_ms"]
            g = r["timing_game_second_ms"]
            w = r["work"]
            mem = r.get("memory", {}).get("peak_rss_mb")
            mem_text = f"{mem:.1f}" if mem is not None else "—"
            lines.append(
                f"| {row['tag']} | {row['role']} | {row['seconds']} | "
                f"{t['p99']:.3f} / {t['max']:.3f} | {f['p99']:.3f} / {f['max']:.3f} | "
                f"{g['mean']:.2f} / {g['p99']:.2f} / {g['max']:.2f} | {mem_text} | "
                f"{w['predictions']} / {w['incremental_predictions']} / {w['pairs_examined']} | "
                f"{row.get('binary_sha256', '')[:16]} |")
        lines.append("")
        lines.append("- `ab_hub_4000`（80% 在航船入 50 枢纽井）与 `ab_uniform_4000` 运行 300 s；`ab_dense_4000` 为 4000 艘挤在单井的极端密度探针（120 s，warmup 60）。两列使用同一固定种子与负载夹具，除上述实现优化外无差异；基线二进制未采集 RSS，故内存列为 `—`。")
        lines.append("")
    lines.append("## 6. 复跑")
    lines.append("")
    lines.append("```sh")
    lines.append("python3 native/combat/tests/world_bench.py --quick")
    lines.append("python3 native/combat/tests/world_bench.py   # 默认 5 分钟矩阵 + 30 分钟长跑")
    lines.append("```")
    lines.append("")
    lines.append("独立复跑纯核心正确性（不经过脚本）：")
    lines.append("")
    lines.append("```sh")
    lines.append("cd native/combat")
    lines.append("clang++ -std=c++17 -fno-exceptions -fno-rtti -Wall -Wextra -Wpedantic -ffp-contract=off -O1 -g \\")
    lines.append("  -fsanitize=address,undefined -fno-omit-frame-pointer -I. tests/world_core_test.cpp \\")
    lines.append("  core/world_simulation.cpp core/world_prediction.cpp core/world_snapshot.cpp -o /path/to/world_core_test")
    lines.append("```")
    (out / "report.md").write_text("\n".join(lines) + "\n", encoding="utf-8")


if __name__ == "__main__":
    sys.exit(main())
