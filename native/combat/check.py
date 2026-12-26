#!/usr/bin/env python3
"""原生检查聚合入口；默认只做静态检查，运行测试须显式选择阶段和设备标签。"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent
PROJECT = ROOT.parents[1]
FORMAT_VERSION = "22.1.7"
GODOT_TESTS = [
    "projectile_collision_contract_check", "candidate_native_safety_check",
    "combat_roster_check", "station_guard_navigation_check",
    "npc_native_lifetime_check", "npc_target_lock_check", "npc_avoidance_check", "ship_brake_check",
    "runtime_cleanup_check", "kinetic_projectile_check", "npc_pilot_check", "combat_roster_lifecycle_check",
    "projectile_pool_check", "batched_multimesh_aabb_check", "combat_smoke_check", "space_showcase_check",
    "combat_integration_check", "missile_weapon_check",
]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--checks", nargs="+", choices=["static", "build", "core", "godot", "window"], default=["static"])
parser.add_argument("--device-label", default="")
parser.add_argument("--output", type=Path)
parser.add_argument("--godot", default="")
parser.add_argument("--clang-format", default="clang-format")
parser.add_argument("--clang-tidy", default="clang-tidy")
parser.add_argument("--compiler", default="")
parser.add_argument("--sanitizers", action="store_true")
parser.add_argument("--asan-runtime", default="")
parser.add_argument("--build-target", choices=["template_debug", "template_release"], default="template_release")
args = parser.parse_args()
if any(stage in args.checks for stage in ["core", "godot", "window"]) and not args.device_label:
    parser.error("运行测试必须明确 --device-label；设备选择由操作者配置")
stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
output = (args.output or PROJECT / ".godot/perf_runs/native_checks" / stamp).resolve()
output.mkdir(parents=True, exist_ok=True)
rows = []
manifest = {"device": args.device_label, "platform": platform.platform(), "python": sys.executable,
            "started_utc": stamp, "checks": args.checks,
            "check_tool_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(), "results": rows,
            "sanitizers": args.sanitizers, "audio_mute": True,
            "dependency": json.loads((ROOT / "dependency.json").read_text()),
            "source_sha256": {str(p.relative_to(PROJECT)): hashlib.sha256(p.read_bytes()).hexdigest()
                              for folder in ["core", "godot", "tests"] for p in (ROOT / folder).rglob("*") if p.suffix in [".h", ".cpp"]},
            "library_sha256": {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in (ROOT / "bin").glob("*") if p.suffix in [".dylib", ".dll", ".so", ".a"]}}

def save():
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")

def unavailable(name, reason):
    rows.append({"name": name, "status": "UNAVAILABLE", "reason": reason})
    save()

def find_tool(name, extra_dirs=("/opt/homebrew/opt/llvm/bin",)):
    # Homebrew LLVM 通常不在 PATH；回退只影响查找位置，版本仍由下方 marker 校验 22.1.7。
    found = shutil.which(name)
    if found:
        return found
    if os.path.sep in name:
        return None
    for folder in extra_dirs:
        candidate = os.path.join(folder, name)
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None

def exit_resource_diagnostics(log):
    # 引擎对1个对象/句柄使用单数，不能只匹配“instances / RIDs”而漏掉小规模泄漏。
    return sum(("ObjectDB instance" in line and "leaked" in line)
               or ("resource" in line.lower() and "still in use" in line)
               or ("RID" in line and "leaked" in line)
               for line in log.splitlines())

def run(name, command, expected=0, env=None, marker=None, clean_exit=False):
    started = time.monotonic()
    try:
        proc = subprocess.run(command, cwd=PROJECT, env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=180)
        code, log = proc.returncode, proc.stdout.decode("utf-8", errors="replace")
    except (OSError, subprocess.TimeoutExpired) as exc:
        code, log = 124, str(exc)
    (output / (name + ".log")).write_text(log, encoding="utf-8")
    ok = code == expected and (marker is None or marker in log)
    if marker and any(text in log for text in ["SCRIPT ERROR:", "AddressSanitizer:", "runtime error:"]):
        ok = False
    if clean_exit and ("runtime_cleanup: OK" not in log or exit_resource_diagnostics(log)):
        ok = False
    rows.append({"name": name, "status": "PASS" if ok else "FAIL", "exit": code,
                 "expected_exit": expected, "clean_exit_required": clean_exit,
                 "exit_resource_diagnostics": exit_resource_diagnostics(log), "command": command, "seconds": time.monotonic() - started,
                 "warning_lines": sum(": warning:" in line for line in log.splitlines()),
                 # 保留宿主退出资源诊断及预期故障注入日志，行为门禁通过不代表日志无告警。
                 "diagnostic_lines": sum(line.startswith(("WARNING:", "ERROR:")) for line in log.splitlines())})
    save()
    print(name, rows[-1]["status"], code, flush=True)
    return ok, log

if "static" in args.checks:
    sources = sorted(str(p) for folder in ["core", "godot", "tests"] for p in (ROOT / folder).rglob("*") if p.suffix in [".h", ".cpp"])
    tool_format = find_tool(args.clang_format)
    if tool_format:
        ok, version = run("format_version", [tool_format, "--version"], marker=FORMAT_VERSION)
        if ok:
            run("format", [tool_format, "--dry-run", "--Werror"] + sources)
    else:
        unavailable("format", "clang-format " + FORMAT_VERSION + " missing")
    tool_tidy = find_tool(args.clang_tidy)
    if tool_tidy:
        # 静态检查必须带实际构建的异常语义：自有源码与 godot-cpp 均以禁异常编译，
        # 缺了 -fno-exceptions 会让 bugprone-exception-escape 报出与构建不符的假阳性。
        flags = ["-std=c++17", "-I" + str(ROOT), "-fno-exceptions"]
        for folder in ["include", "gen/include", "gdextension"]:
            flags += ["-isystem", str(ROOT / "vendor/godot-cpp" / folder)]
        if sys.platform == "darwin":
            sdk = subprocess.check_output(["xcrun", "--show-sdk-path"], text=True).strip()
            flags += ["-isysroot", sdk, "-isystem", sdk + "/usr/include/c++/v1", "-isystem", sdk + "/usr/include"]
        elif os.name == "nt":
            # 对应核心测试的 /EHs-c- /D_HAS_EXCEPTIONS=0。
            flags += ["-fms-compatibility", "-D_HAS_EXCEPTIONS=0"]
            for folder in os.environ.get("INCLUDE", "").split(";"):
                if folder:
                    flags += ["-isystem", folder]
        run("tidy_version", [tool_tidy, "--version"], marker=FORMAT_VERSION)
        for source in sources:
            if source.endswith(".cpp"):
                name = "tidy_" + Path(source).stem
                run(name, [tool_tidy, "--checks=-*,clang-analyzer-*,bugprone-*,performance-*",
                           "--header-filter=^" + re.escape(ROOT.as_posix()) + "/(core|godot|tests)/", source, "--"] + flags)
    else:
        unavailable("tidy", "clang-tidy missing")

if "build" in args.checks:
    target_platform = "windows" if os.name == "nt" else "macos" if sys.platform == "darwin" else "linux"
    command = [sys.executable, str(ROOT / "build.py"), "--label", "native_checks", "platform=" + target_platform,
               "target=" + args.build_target]
    if args.sanitizers:
        command += ["sanitizers=address,undefined"]
    run("build", command)
    manifest["library_sha256"] = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                                  for p in (ROOT / "bin").glob("*") if p.suffix in [".dylib", ".dll", ".so", ".a"]}
    save()

if "core" in args.checks:
    compiler = [args.compiler] if args.compiler else ["cl"] if os.name == "nt" else ["xcrun", "clang++"] if sys.platform == "darwin" else ["c++"]
    if args.sanitizers and os.name == "nt":
        unavailable("core_sanitizers", "MSVC ASan+UBSan 组合未配置，不能当作通过")
    else:
        for stem in ["projectile_draw", "combat_candidate_index", "projectile_state", "projectile_travel"]:
            binary = output / (stem + (".exe" if os.name == "nt" else ""))
            source = [str(ROOT / "tests" / (stem + "_test.cpp")), str(ROOT / "core" / (stem + ".cpp"))]
            if os.name == "nt":
                command = compiler + ["/nologo", "/std:c++17", "/permissive-", "/W4", "/O2", "/DNDEBUG", "/utf-8",
                                      "/EHs-c-", "/D_HAS_EXCEPTIONS=0", "/I" + str(ROOT), "/Fe" + str(binary),
                                      "/Fo" + str(output) + os.sep] + source
            else:
                command = compiler + ["-std=c++17", "-fno-exceptions", "-fno-rtti", "-Wall", "-Wextra", "-Wpedantic",
                                      "-ffp-contract=off", "-DNDEBUG", "-I" + str(ROOT)] + source + ["-o", str(binary)]
                command += ["-O1", "-g", "-fsanitize=address,undefined", "-fno-omit-frame-pointer"] if args.sanitizers else ["-O2"]
            ok, _ = run(stem + "_compile", command)
            if ok:
                env = dict(os.environ, ASAN_OPTIONS="detect_leaks=0:halt_on_error=1", UBSAN_OPTIONS="halt_on_error=1:print_stacktrace=1")
                run(stem + "_normal", [str(binary)], env=env, marker=stem + "_test: OK")
                run(stem + "_forced", [str(binary), "--force-fail"], expected=1, env=env, marker=stem + "_test: FAIL")

if "godot" in args.checks or "window" in args.checks:
    if not args.godot:
        unavailable("godot", "需要 --godot 指定本设备引擎路径")
    elif args.sanitizers and os.name == "nt":
        unavailable("godot_sanitizers", "Windows ASan+UBSan 扩展组合未配置")
    elif args.sanitizers and sys.platform == "darwin" and not args.asan_runtime:
        unavailable("godot_sanitizers", "需要 --asan-runtime，普通宿主不能证明 sanitizer 覆盖")
    else:
        base = dict(os.environ, AUTOMATED_TEST_MUTE_AUDIO="1")
        if args.sanitizers:
            base.update(NPC_REQUIRE_SANITIZERS="1", ASAN_OPTIONS="detect_leaks=0:halt_on_error=1", UBSAN_OPTIONS="halt_on_error=1:print_stacktrace=1")
            if args.asan_runtime:
                base["DYLD_INSERT_LIBRARIES"] = args.asan_runtime
        if "godot" in args.checks:
            tests = [(script, None) for script in GODOT_TESTS]
            tests += [("npc_escort_deterministic_check", seed) for seed in [1, 2, 3]]
            tests += [("npc_formation_deterministic_check", seed) for seed in [1, 2, 3]]
            for script, seed in tests:
                env = dict(base, CPP_DRAW_TEST_SCRIPT="res://scripts/test/" + script + ".gd")
                command = [args.godot, "--headless", "--path", str(PROJECT)]
                if seed is not None:
                    env["NPC_CHECK_SEED"] = str(seed)
                if seed is not None or script in ("npc_avoidance_check", "station_guard_navigation_check"):
                    command += ["--fixed-fps", "60"]
                command += ["-s", "res://scripts/test/deferred_check_runner.gd"]
                run(script + ("_" + str(seed) if seed else ""), command, env=env, marker=script.replace("_deterministic", "") + ": OK", clean_exit=True)
            for label, flags, expected in [("application_quit", [], 0), ("application_quit_failure", ["--failure"], 1)]:
                env = dict(base, CPP_DRAW_TEST_SCRIPT="res://scripts/test/application_quit_check.gd")
                run(label, [args.godot, "--headless", "--path", str(PROJECT), "-s",
                            "res://scripts/test/deferred_check_runner.gd", "--"] + flags,
                    expected=expected, env=env, marker="application_quit_check: OK", clean_exit=True)
        if "window" in args.checks and args.sanitizers:
            unavailable("window_sanitizers", "sanitizer 窗口验收尚未配置；请分别运行 headless sanitizer 与正常窗口")
        if "window" in args.checks and not args.sanitizers:
            env = dict(base, CPP_DRAW_TEST_SCRIPT="res://scripts/test/ship_loadout_draw_check.gd", CPP_DRAW_OUT=str(output))
            engine_args = ["--path", str(PROJECT), "--rendering-method", "gl_compatibility",
                           "--resolution", "2200x1200", "-s", "res://scripts/test/deferred_check_runner.gd"]
            app = Path(args.godot).resolve().parents[2] if sys.platform == "darwin" else None
            if app and app.suffix == ".app":
                # SSH 下经 LaunchServices 激活远程窗口；只把测试标记放到公开命令中。
                command = ["open", "-n", "-W", "-a", str(app)]
                for key in ["AUTOMATED_TEST_MUTE_AUDIO", "CPP_DRAW_TEST_SCRIPT", "CPP_DRAW_OUT"]:
                    command += ["--env", key + "=" + env[key]]
                log_file = output / "window_engine.log"
                command += ["--args", "--log-file", str(log_file)] + engine_args
                ok, _ = run("window", command, env=env)
                log = log_file.read_text() if log_file.exists() else ""
                rows[-1]["status"] = "PASS" if ok and "ship_loadout_draw_check: OK" in log and "SCRIPT ERROR:" not in log and "runtime_cleanup: OK" in log and not exit_resource_diagnostics(log) else "FAIL"
                rows[-1]["clean_exit_required"] = True
                rows[-1]["exit_resource_diagnostics"] = exit_resource_diagnostics(log)
                rows[-1]["diagnostic_lines"] = sum(line.startswith(("WARNING:", "ERROR:")) for line in log.splitlines())
                save()
            else:
                run("window", [args.godot] + engine_args, env=env, marker="ship_loadout_draw_check: OK", clean_exit=True)
manifest["finished_utc"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
manifest["status"] = "INCOMPLETE" if any(row["status"] == "UNAVAILABLE" for row in rows) else "FAIL" if any(row["status"] == "FAIL" for row in rows) else "PASS_WITH_FINDINGS" if any(row.get("warning_lines", 0) or row.get("diagnostic_lines", 0) for row in rows) else "PASS"
save()
print(str(output / "manifest.json"))
raise SystemExit(0 if manifest["status"] in ["PASS", "PASS_WITH_FINDINGS"] else 1)
