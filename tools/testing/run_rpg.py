#!/usr/bin/env python3
"""macOS-first RPG test runner: warm feedback or an immutable release replay."""

import argparse
import contextlib
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import struct
import subprocess
import sys
import tarfile
import tempfile
import time

sys.dont_write_bytecode = True
from rpg_cases import ALL, COMPAT, FIXTURES, LONG, PROFILES, SHORT

ROOT = Path(__file__).resolve().parents[2]
STAMP = Path(".godot/rpg-test-ready.json")
EXTENSION = Path("native/combat/combat.gdextension")
DRIVER = "res://scripts/test/deferred_check_runner.gd"
CATALOG = "res://tools/knowledge/build_catalog.gd"
WINDOW_SCRIPT = "rpg_macos_window_check"
MARKER = re.compile(r"^(\S+) COMPLETE checks=(\d+) failures=(\d+)(?:[\t ].*)?$", re.MULTILINE)
LEGACY_OK = {
    "mvp": "rpg_mvp_check: OK",
    "space_net": "space_net_check failures=0 muted=true",
}
ISSUE = re.compile(r"^[\t ]*(?:SCRIPT ERROR|ERROR|WARNING|Parse Error):", re.MULTILINE)
SCRIPT_HEADER = re.compile(rb"^[\t ]*(?:@tool\b|extends\b|class_name\b)[^\r\n]*", re.MULTILINE)
ROOTS = {"addons", "data", "resource", "scene", "scripts", "tools"}
MAX_FIXTURE = 24 * 1024 * 1024

# Keep new heavy workloads serial by default. Only these reviewed headless
# enterprise/governance partitions may share the release gate's worker budget.
# Submit the longest first in this phase, using the c96d91a Mac baseline:
# governance 26.864s; enterprise 47 18.034s, 9 17.465s, 131 16.699s, fixed 11.120s.
CIVILIAN_LONG_STAGES = {
    "governance_long": ("governance_long_check", "governance", ()),
    **{f"enterprise_long_{seed}": ("rpg_enterprise_partition_check", seed, (("VOYAGER_LONG_PARTITION", seed),))
       for seed in ("47", "9", "131", "fixed")},
}
GATE_EXCLUSIVE = frozenset(("world_catalog", COMPAT.id))


class GateError(Exception):
    pass


def digest(path):
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def stable_hash(data):
    return hashlib.sha256(json.dumps(data, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def write_json(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def git(*args, project=ROOT):
    p = subprocess.run(["git", "-C", str(project), *args], capture_output=True, check=False)
    if p.returncode:
        raise GateError(p.stderr.decode(errors="replace").strip() or f"git {args[0]} failed")
    return p.stdout


def cpu_budget():
    count = len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else os.cpu_count() or 1
    try:
        maximum, period = Path("/sys/fs/cgroup/cpu.max").read_text().split()
        if maximum != "max":
            count = min(count, max(1, int(maximum) // int(period)))
    except (OSError, ValueError, ZeroDivisionError):
        pass
    return max(1, min(4, count))


def isolated_env(base, root):
    env = {k: v for k, v in base.items() if not k.startswith(("VOYAGER_", "CPP_DRAW_", "XDG_"))}
    for key, sub in (("XDG_DATA_HOME", "data"), ("XDG_CONFIG_HOME", "config"), ("XDG_CACHE_HOME", "cache")):
        folder = root / sub
        folder.mkdir(parents=True, exist_ok=True)
        env[key] = str(folder)
    (root / "tmp").mkdir(exist_ok=True)
    env["TMPDIR"] = str(root / "tmp")
    env["AUTOMATED_TEST_MUTE_AUDIO"] = "1"
    env["GODOT_SILENCE_ROOT_WARNING"] = "1"
    # 会清空或覆盖 user:// 存档的检查靠它确认自己不在日常用户目录里。
    env["VOYAGER_TEST_USER_DIR_ISOLATED"] = "1"
    if platform.system() == "Darwin":
        # macOS Godot ignores XDG for user data and follows HOME. An isolated HOME
        # keeps every replay away from the regular Library/Application Support saves.
        home = root / "home"
        home.mkdir(exist_ok=True)
        env["HOME"] = str(home)
    return env


def godot_identity(executable, project, env):
    found = shutil.which(executable)
    if not found:
        raise GateError(f"Godot executable not found: {executable}")
    binary = str(Path(found).resolve())
    try:
        result = subprocess.run([binary, "--version"], cwd=project, env=env, capture_output=True, timeout=20)
    except subprocess.TimeoutExpired as problem:
        raise GateError("Godot --version timed out") from problem
    version = result.stdout.decode(errors="replace").strip()
    expected = re.search(r'(?m)^config/features=PackedStringArray\("(\d+\.\d+)"', (project / "project.godot").read_text())
    if result.returncode or not expected or not (version + ".").startswith(expected[1] + "."):
        raise GateError(f"Project requires Godot {expected[1] if expected else '?'}; found {version or '?'}")
    return {"path": binary, "version": version}


def native_path(project):
    system = platform.system()
    family = {"Linux": "linux", "Darwin": "macos"}.get(system)
    arch = {"amd64": "x86_64", "x86_64": "x86_64", "aarch64": "arm64", "arm64": "arm64"}.get(platform.machine())
    if family is None or arch is None:
        raise GateError(f"Unsupported release host: {system} {platform.machine()}")
    descriptor = (project / EXTENSION).read_text()
    match = re.search(rf'(?m)^{family}\.debug\.{arch}\s*=\s*"res://([^"]+)"', descriptor)
    if not match:
        raise GateError(f"No supported {family} debug runtime for {platform.machine()}; see native/combat/README.md")
    relative = Path(match[1])
    if relative.is_absolute() or ".." in relative.parts:
        raise GateError("Invalid native runtime path in the project descriptor")
    binary = project / relative
    if not binary.is_file() or binary.stat().st_size == 0:
        raise GateError(f"Missing built desktop runtime {relative}; see native/combat/README.md")
    return relative


def native_inputs(project):
    folder = (project / EXTENSION).parent
    files = [folder / f for f in ("SConstruct", "dependency.json", "build_profile.json", EXTENSION.name)]
    for sub in ("core", "godot"):
        files.extend(p for p in (folder / sub).rglob("*") if p.suffix in {".h", ".hpp", ".cpp", ".c"})
    return stable_hash([(str(p.relative_to(project)), digest(p)) for p in sorted(files)])


def import_signature(project, engine, runtime):
    """Stamp import-sensitive inputs; existing GDScript bodies still load from source."""
    entries = []
    files = git("ls-files", "-z", "--cached", "--others", "--exclude-standard", project=project)
    for name in sorted({os.fsdecode(part) for part in files.split(b"\0") if part}):
        path = Path(name)
        if name not in ("project.godot", "icon.svg") and path.parts[0] not in ROOTS:
            continue
        if path.suffix in {".md", ".py", ".sh"}:
            continue
        local = project / path
        if not local.is_file():
            entries.append((name, "missing"))
        elif path.suffix == ".gd":
            match = SCRIPT_HEADER.findall(local.read_bytes())
            entries.append((name, [line.decode(errors="replace").strip() for line in match]))
        else:
            info = local.stat()
            entries.append((name, info.st_size, info.st_mtime_ns, info.st_ctime_ns))
    return {
        "format": 1, "project": str(project), "engine": engine, "runtime_sha256": digest(project / runtime),
        "native_inputs_sha256": native_inputs(project), "import_inputs_sha256": stable_hash(entries),
    }


def assert_imported(project):
    imported = project / ".godot/imported"
    if not (project / ".godot/global_script_class_cache.cfg").is_file() or not imported.is_dir() \
            or not any(imported.iterdir()):
        raise GateError("No complete Godot imports; run prepare first")


# Match the identities emitted by the existing Godot scripts. Replay summaries
# must name the actual phase, not merely the script or a different phase.
REPORT_NAMES = {
    "company_activity": "COMPANY_ACTIVITY",
    "organization": "ORGANIZATION",
    "rpg_economy": "rpg_economy_check",
    "civic_dispute_access": "r41",
    "parts_delivery_intent": "parts_delivery",
    "rpg_enterprise_partition": "rpg_enterprise_long",
    "supply_route_playthrough": "supply_route",
}
PHASED_REPORTS = frozenset("""
civic_aid_accord civic_dispute_access civilian_fabrication civilian_ore_lift
enclave_encounter facility_relief facility_title_stock_guard forge_commerce
frontier_arrival governance_consent governance_read_only managed_dividend market_fact
parts_delivery_intent person_identity person_posting private_batch_shipyard
public_forge_refit public_security_scope rack_liaison refit_handoff
rpg_enterprise_partition rpg_save_restart silver_ring_orders stationless_civilian
supply_route_playthrough
""".split())


def report_identity(stage):
    script = stage.script.removesuffix("_check")
    label = REPORT_NAMES.get(script, script)
    if script in PHASED_REPORTS or (script == "rpg_fast_forward" and stage.label == "reopen"):
        return f"{label}/{stage.label}"
    return label


def invoke(engine, project, env, args, log, timeout, marker=None, expected_report=None):
    start = time.monotonic()
    status, error, code, counts = "passed", None, None, None
    stderr = log.with_suffix(".stderr.log")
    with log.open("wb") as stream, stderr.open("wb") as errors:
        try:
            # End only our own child session if Godot (or an import helper it started) hangs.
            process = subprocess.Popen([engine["path"], "--headless", *args], cwd=project, env=env,
                                       stdout=stream, stderr=errors, start_new_session=True)
            try:
                code = process.wait(timeout=timeout)
            except (subprocess.TimeoutExpired, KeyboardInterrupt):
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait()
                raise
        except subprocess.TimeoutExpired:
            status, error = "failed", f"timeout after {timeout}s"
        except OSError as problem:
            status, error = "failed", str(problem)
    wall = time.monotonic() - start
    output = log.read_text(errors="replace")
    if status == "passed" and code != 0:
        status, error = "failed", f"Godot exit {code}"
    err_text = stderr.read_text(errors="replace").strip()
    if not err_text:
        stderr.unlink()
    elif status == "passed":
        status, error = "failed", f"unexpected stderr: {err_text.splitlines()[0]}"
    issue = ISSUE.search(output)
    if status == "passed" and issue:
        status, error = "failed", output[issue.start():].splitlines()[0].strip()
    matches = MARKER.findall(output)
    if marker == "complete":
        if len(matches) == 1:
            label, checks, failures = matches[0]
            counts = {"reported_as": label, "assertions": int(checks), "failures": int(failures)}
        if status == "passed" and (counts is None or counts["assertions"] < 1 or counts["failures"]):
            status, error = "failed", "missing, ambiguous, empty, or failing COMPLETE assertion summary"
        elif status == "passed" and counts["reported_as"] != expected_report:
            status, error = "failed", (f"unexpected COMPLETE identity {counts['reported_as']!r}; "
                                       f"expected {expected_report!r}")
    if marker not in (None, "complete", "catalog", *LEGACY_OK) and status == "passed":
        status, error = "failed", f"unknown report contract {marker!r}"
    if marker in LEGACY_OK and status == "passed" and output.splitlines().count(LEGACY_OK[marker]) != 1:
        status, error = "failed", f"missing or ambiguous legacy {marker} success marker"
    if marker == "catalog" and status == "passed" and output.splitlines().count("World catalog current") != 1:
        status, error = "failed", "missing or ambiguous generated catalog verification marker"
    return {"status": status, "error": error, "exit_code": code, "wall_seconds": round(wall, 3),
            "log": str(log), "stderr_log": str(stderr) if err_text else None, "counts": counts}


def capture_fixtures(directory, groups, run):
    required = sorted({key for group in groups for stage in group.stages for _, key in stage.fixtures})
    if not required:
        return {}, {}
    if directory is None:
        raise GateError(f"--fixtures is required ({', '.join(FIXTURES[k].name for k in required)})")
    target = run / "fixture-inputs"
    target.mkdir()
    paths, metadata = {}, {}
    for key in required:
        spec = FIXTURES[key]
        source = directory / spec.name
        if not source.is_file() or source.stat().st_size > MAX_FIXTURE:
            raise GateError(f"Missing or oversized authentic fixture: {source}")
        with source.open("rb") as handle:
            header = handle.read(8)
        if len(header) != 8 or struct.unpack("<II", header) != (0x56524731, spec.version):
            raise GateError(f"{source.name} is not the expected original v{spec.version} save")
        local = target / spec.name
        shutil.copyfile(source, local)
        local.chmod(0o444)
        paths[key] = local
        metadata[key] = {"name": spec.name, "version": spec.version, "sha256": digest(local)}
    return paths, metadata


def execute_group(group, project, engine, run, fixture_paths):
    directory = run / group.id
    directory.mkdir()
    env = isolated_env(os.environ, directory / "isolated")
    start = time.monotonic()
    failed = False
    rows = []
    for i, stage in enumerate(group.stages, 1):
        if failed:
            rows.append({"stage": stage.label, "status": "blocked", "error": "prior step in this replay failed",
                         "wall_seconds": 0, "counts": None})
            continue
        scoped = {**env, **dict(stage.env), **{name: str(fixture_paths[key]) for name, key in stage.fixtures}}
        scoped["CPP_DRAW_TEST_SCRIPT"] = f"res://scripts/test/{stage.script}.gd"
        row = invoke(engine, project, scoped, ["-s", DRIVER], directory / f"{i:02}-{stage.label}.log",
                     stage.timeout, stage.marker, report_identity(stage))
        row["stage"] = stage.label
        rows.append(row)
        failed = row["status"] != "passed"
    elapsed = round(time.monotonic() - start, 3)
    counts = sum(r["counts"]["assertions"] for r in rows if r["counts"])
    print(f"{'FAIL' if failed else 'PASS'} {group.id:<28} {elapsed:6.2f}s  {counts} reported assertions",
          flush=True)
    return {"group": group.id, "wall_seconds": elapsed, "status": "failed" if failed else "passed", "stages": rows}


def can_parallelize_civilian_long(group):
    if not group.heavy or len(group.stages) != 1:
        return False
    stage = group.stages[0]
    return not stage.fixtures and CIVILIAN_LONG_STAGES.get(group.id) == (stage.script, stage.label, stage.env)


def run_groups(groups, project, engine, run, paths, jobs, *, release=False):
    quick = [group for group in groups if not group.heavy]
    heavy = [group for group in groups if group.heavy]
    report_order = [*quick, *heavy]
    phases = [quick]
    serial = heavy
    if release:
        eligible = {group.id: group for group in heavy if can_parallelize_civilian_long(group)}
        civilian = [eligible[group_id] for group_id in CIVILIAN_LONG_STAGES if group_id in eligible]
        # Drain each parallel phase before the next. Civilian long partitions
        # do not compete with other workloads; catalog and history run alone.
        phases = [[group for group in quick if group.id not in GATE_EXCLUSIVE], civilian]
        serial = [group for group in report_order
                  if group.id in GATE_EXCLUSIVE or (group.heavy and group.id not in eligible)]

    outcomes = {}
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        for phase in phases:
            futures = [(group.id, pool.submit(execute_group, group, project, engine, run, paths)) for group in phase]
            for group_id, future in futures:
                outcomes[group_id] = future.result()
    for group in serial:
        outcomes[group.id] = execute_group(group, project, engine, run, paths)
    # Keep the previous JSON group order regardless of execution/completion order.
    return [outcomes[group.id] for group in report_order]


def prepare(project, engine, runtime, run, env, metadata, check_catalog=False):
    if project == ROOT:
        (project / STAMP).unlink(missing_ok=True)
    metadata["import"] = invoke(engine, project, env, ["--editor", "--import"], run / "import.log", 400)
    if metadata["import"]["status"] != "passed":
        raise GateError(f"Godot import failed; see {run / 'import.log'}")
    assert_imported(project)
    if check_catalog:
        metadata["catalog"] = invoke(engine, project, env, ["-s", CATALOG, "--", "--check"],
                                    run / "catalog.log", 400, "catalog")
        if metadata["catalog"]["status"] != "passed":
            raise GateError(f"Generated world catalog needs attention; see {run / 'catalog.log'}")
    if project == ROOT:
        write_json(project / STAMP, import_signature(project, engine, runtime))


@contextlib.contextmanager
def checkout_lock(exclusive):
    import fcntl
    folder = ROOT / ".godot"
    folder.mkdir(exist_ok=True)
    with (folder / "rpg-test-import.lock").open("a+b") as handle:
        try:
            fcntl.flock(handle, (fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH) | fcntl.LOCK_NB)
        except BlockingIOError as problem:
            raise GateError("This checkout is importing or providing warm assets; retry when that run finishes") from problem
        yield


def require_scripts(project, groups):
    missing = sorted({stage.script for group in groups for stage in group.stages
                      if not (project / "scripts/test" / f"{stage.script}.gd").is_file()})
    if missing:
        raise GateError(f"Selected revision lacks required runner drivers: {', '.join(missing)}")


def immutable_project(run, commit, runtime):
    started = time.monotonic()
    revision = git("rev-parse", "--verify", "--end-of-options", f"{commit}^{{commit}}").decode().strip()
    checksum = git("rev-parse", f"{revision}^{{tree}}").decode().strip()
    for filename in ("tools/testing/run_rpg.py", "tools/testing/rpg_cases.py"):
        if git("show", f"{revision}:{filename}") != (ROOT / filename).read_bytes():
            raise GateError("Gate runner or fixed case list differs from the frozen commit; check out that harness")
    project = run / "project"
    project.mkdir()
    with tempfile.TemporaryFile() as transfer:
        proc = subprocess.run(["git", "-C", str(ROOT), "archive", "--format=tar", revision],
                              stdout=transfer, stderr=subprocess.PIPE)
        if proc.returncode:
            raise GateError(proc.stderr.decode(errors="replace"))
        transfer.seek(0)
        with tarfile.open(fileobj=transfer, mode="r:") as archive:
            archive.extractall(project, filter="data")
    if native_inputs(ROOT) != native_inputs(project):
        raise GateError("Native inputs in this checkout differ from the frozen commit; use its built runtime")
    target = project / runtime
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(ROOT / runtime, target)
    return project, {"commit": revision, "tree": checksum, "copy_seconds": round(time.monotonic()-started, 3)}


def mac_app(executable):
    path = Path(executable)
    for parent in path.parents:
        if parent.suffix == ".app":
            return parent
    raise GateError(f"macOS window replay requires a Godot .app bundle, found {executable}")


def png_size(path):
    with path.open("rb") as handle:
        header = handle.read(24)
    if len(header) != 24 or header[:8] != b"\x89PNG\r\n\x1a\n":
        raise GateError(f"Window replay did not produce a valid PNG: {path}")
    return struct.unpack(">II", header[16:24])


def window_report_error(report, expected, output):
    if not isinstance(report, dict):
        return "expected a window report object"
    display = report.get("display")
    checks, failures = report.get("checks"), report.get("failures")
    size = report.get("size")
    if (report.get("ok") is not True or report.get("focused") is not True
            or not isinstance(display, str) or not display.strip()
            or display.strip().lower() == "headless"
            or type(checks) is not int or checks < 1
            or type(failures) is not int or failures != 0
            or not isinstance(size, list) or any(type(part) is not int for part in size)
            or size != expected):
        return "invalid window status, display, size, or assertion counts"
    files = report.get("screenshots")
    if not isinstance(files, list) or len(files) != 9 or any(not isinstance(p, str) or not p for p in files):
        return "expected nine window screenshots"
    paths = [Path(p).resolve() for p in files]
    if len(set(paths)) != 9:
        return "duplicate window screenshots"
    for path in paths:
        if not path.is_relative_to(output.resolve()) or not path.is_file() or list(png_size(path)) != expected:
            return f"invalid window screenshot: {path}"
    return None


def invoke_window(engine, project, env, size, output, run):
    app = mac_app(engine["path"])
    directory = run / f"window-{size}"
    directory.mkdir()
    log = directory / "window.log"
    result = directory / "result.json"
    scoped = {**env,
              "CPP_DRAW_TEST_SCRIPT": f"res://scripts/test/{WINDOW_SCRIPT}.gd",
              "VOYAGER_WINDOW_SIZE": size,
              "VOYAGER_WINDOW_OUTPUT": str(output),
              "VOYAGER_WINDOW_RESULT": str(result)}
    command = ["open", "-n", "-W", "-a", str(app)]
    for key in ("HOME", "TMPDIR", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME",
                "AUTOMATED_TEST_MUTE_AUDIO", "GODOT_SILENCE_ROOT_WARNING", "CPP_DRAW_TEST_SCRIPT",
                "VOYAGER_TEST_USER_DIR_ISOLATED",
                "VOYAGER_WINDOW_SIZE", "VOYAGER_WINDOW_OUTPUT", "VOYAGER_WINDOW_RESULT"):
        command += ["--env", f"{key}={scoped[key]}"]
    command += ["--args", "--path", str(project), "--resolution", size, "--log-file", str(log),
                "-s", DRIVER]
    started = time.monotonic()
    process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        # open 本身会等待进程结束；期间把新实例显式激活，逼真实前台输入条件。
        time.sleep(1.0)
        subprocess.run(["osascript", "-e", f'tell application "{app.stem}" to activate'],
                       capture_output=True, timeout=20, check=False)
        subprocess.run(["open", "-a", str(app)], capture_output=True, timeout=20, check=False)
        process.communicate(timeout=900)
    except subprocess.TimeoutExpired:
        subprocess.run(["osascript", "-e", f'tell application "{app.stem}" to quit'],
                       capture_output=True, timeout=20, check=False)
        process.kill()
        raise
    wall = round(time.monotonic() - started, 3)
    if not result.is_file():
        return {"status": "failed", "error": "window replay did not write its result",
                "exit_code": process.returncode, "wall_seconds": wall, "log": str(log)}
    try:
        report = json.loads(result.read_text())
        expected = [int(part) for part in size.split("x")]
        error = window_report_error(report, expected, output)
        if process.returncode != 0:
            error = f"LaunchServices exit {process.returncode}"
    except (OSError, ValueError, RuntimeError, struct.error) as problem:
        report, error = {}, f"invalid window report: {problem}"
    passed = error is None
    if not isinstance(report, dict):
        report = {}
    return {"status": "passed" if passed else "failed", "error": error,
            "exit_code": process.returncode, "wall_seconds": wall, "log": str(log),
            "result": str(result), "focused": report.get("focused") is True,
            "hardware_joypads": report.get("connected_joypads", []),
            "counts": {"assertions": report["checks"], "failures": report["failures"]} if passed else {}}


def run_window(args, engine, runtime, run, core_env):
    if platform.system() != "Darwin":
        raise GateError("Window replay is the macOS release check")
    with checkout_lock(False):
        project, frozen = immutable_project(run, args.commit, runtime)
    godot_identity(engine["path"], project, core_env)
    meta = {"frozen": frozen, "sizes": args.size, "windows": []}
    prepare(project, engine, runtime, run, core_env, meta, True)
    for size in args.size:
        if "x" not in size or any(not part.isdigit() or int(part) < 1 for part in size.split("x")):
            raise GateError(f"Invalid window size: {size}")
        output = (args.screenshots or run / "screenshots") / size
        output.mkdir(parents=True, exist_ok=True)
        isolated = isolated_env(os.environ, run / f"isolated-{size}")
        row = invoke_window(engine, project, isolated, size, output, run)
        row["size"] = size
        meta["windows"].append(row)
        print(f"{row['status'].upper():<6} window {size} {row['wall_seconds']:6.2f}s",
              f"{row.get('counts', {}).get('assertions', 0)} reported assertions", flush=True)
    meta["status"] = "passed" if all(row["status"] == "passed" for row in meta["windows"]) else "failed"
    return meta


def arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("list", help="list the fixed groups and profiles")
    hint = commands.add_parser("hint", help="non-authoritative profile suggestions for changed paths")
    hint.add_argument("--from", dest="base", required=True, help="compare working tree against a Git ref")
    for name in ("prepare", "warm", "gate"):
        cmd = commands.add_parser(name, help={"prepare": "import and stamp this worktree",
            "warm": "reuse prepared imports for selected feedback", "gate": "full isolated cold release replay"}[name])
        cmd.add_argument("--godot", default="godot")
        cmd.add_argument("--report-dir", type=Path, default=ROOT / ".godot/rpg-test-runs")
        if name == "prepare":
            cmd.add_argument("--check-catalog", action="store_true")
        else:
            cmd.add_argument("--jobs", type=int, default=min(2, cpu_budget()))
            cmd.add_argument("--fixtures", type=Path)
        if name == "warm":
            cmd.add_argument("--scope", choices=sorted(PROFILES))
            cmd.add_argument("--case", action="append", default=[], help="fixed group id; repeat or separate by commas")
        if name == "gate":
            cmd.add_argument("--commit", required=True, help="exact commit or ref to archive, not working-tree files")
    window = commands.add_parser("window", help="macOS real-window and input replay")
    window.add_argument("--godot", default="/Applications/Godot/Godot.app/Contents/MacOS/Godot")
    window.add_argument("--report-dir", type=Path, default=ROOT / ".godot/rpg-test-runs")
    window.add_argument("--commit", required=True, help="exact commit or ref to archive, not working-tree files")
    window.add_argument("--size", action="append", default=[], help="window size such as 2200x1200")
    window.add_argument("--screenshots", type=Path)
    return parser.parse_args()


def main():
    args = arguments()
    if args.command == "list":
        for name, groups in PROFILES.items():
            print(f"{name}: {', '.join(groups)}")
        print(f"\nrelease: {sum(len(g.stages) for g in SHORT)} short invocations + "
              f"{len(LONG)} long partitions + historical saves")
        for name, group in ALL.items():
            details = sorted({FIXTURES[k].name for stage in group.stages for _, k in stage.fixtures})
            print(f"{name}: {', '.join(stage.label for stage in group.stages)}"
                  + (f" [{', '.join(details)}]" if details else ""))
        return 0
    if args.command == "hint":
        base = git("rev-parse", "--verify", "--end-of-options", f"{args.base}^{{commit}}").decode().strip()
        changed = git("diff", "--name-only", base, "--").decode().splitlines()
        profiles = {"smoke"}
        if any(f.startswith(("scene/ui/", "scripts/ui/")) for f in changed): profiles.add("ui")
        if any(f.startswith(("scripts/rpg/", "resource/rpg/commodities/")) for f in changed): profiles.add("economy")
        if any(f.startswith(("scene/world/", "resource/rpg/knowledge/", "addons/world_catalog/")) for f in changed):
            profiles.add("world")
        if any("person" in f or "quest" in f or f.startswith("scripts/ground/") for f in changed):
            profiles.add("story")
        print(f"Suggested warm profiles: {', '.join(sorted(profiles))}. Release always uses the full gate.")
        return 0
    if sys.platform not in ("linux", "darwin"):
        raise GateError("This runner supports macOS and Linux release hosts only")
    if sys.version_info < (3, 11):
        raise GateError("Python 3.11 or newer is required for safe archive extraction")

    args.report_dir.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix=args.command+"-", dir=args.report_dir.resolve()))
    meta = {"mode": args.command, "project": str(ROOT), "run": str(run), "catalog": None}
    start = time.monotonic()
    print(f"Reports: {run}", flush=True)
    try:
        core_env = isolated_env(os.environ, run / "_tools")
        runtime = native_path(ROOT)
        engine = godot_identity(args.godot, ROOT, core_env)
        meta["engine"] = engine
        meta["runtime_sha256"] = digest(ROOT / runtime)
        meta["native_inputs_sha256"] = native_inputs(ROOT)
        if args.command == "window":
            if not args.size:
                args.size = ["2200x1200", "1280x720"]
            report = run_window(args, engine, runtime, run, core_env)
            meta["window"] = report
            meta["status"] = report["status"]
            totals = [row.get("counts", {}) for row in report["windows"]]
            meta["totals"] = {"assertions_reported": sum(int(row.get("assertions", 0)) for row in totals),
                              "assertion_failures_reported": sum(int(row.get("failures", 0)) for row in totals)}
            print(f"{meta['status'].upper()} macOS window replay {meta['totals']} in "
                  f"{time.monotonic()-start:.2f}s (see summary.json)", flush=True)
            return 0 if meta["status"] == "passed" else 1
        if args.command == "prepare":
            with checkout_lock(True):
                prepare(ROOT, engine, runtime, run, core_env, meta, args.check_catalog)
            meta["status"] = "passed"
            print("Prepared warm imports." if not args.check_catalog else "Prepared imports; world catalog verified.")
            return 0
        if not 1 <= args.jobs <= cpu_budget():
            raise GateError(f"--jobs must be 1..{cpu_budget()} on this {platform.system()} host")
        meta["jobs"] = args.jobs
        if args.command == "gate":
            # Always the complete release set. No path filter or case flag for this command.
            groups = [*SHORT, COMPAT, *LONG]
            paths, meta["fixtures"] = capture_fixtures(args.fixtures, groups, run)
            with checkout_lock(False):
                project, meta["frozen"] = immutable_project(run, args.commit, runtime)
            require_scripts(project, groups)
            godot_identity(engine["path"], project, core_env)
            prepare(project, engine, runtime, run, core_env, meta, True)
        else:
            assert_imported(ROOT)
            if not (ROOT / STAMP).is_file():
                raise GateError("No warm checkpoint; run prepare once (Godot reuses existing cache incrementally)")
            if json.loads((ROOT / STAMP).read_text()) != import_signature(ROOT, engine, runtime):
                raise GateError("Warm inputs changed (engine/runtime, classes, scenes/assets or configuration); run prepare")
            ids = [*PROFILES[args.scope]] if args.scope else []
            for item in args.case:
                ids.extend(name.strip() for name in item.split(",") if name.strip())
            ids = list(dict.fromkeys(ids or PROFILES["smoke"]))
            unknown = [name for name in ids if name not in ALL]
            if unknown:
                raise GateError(f"Unknown fixed case: {', '.join(unknown)} (run list)")
            groups = [ALL[name] for name in ids]
            meta["working_head"] = git("rev-parse", "HEAD").decode().strip()
            meta["tracked_dirty"] = bool(git("status", "--porcelain", "--untracked-files=no"))
            paths, meta["fixtures"] = capture_fixtures(args.fixtures, groups, run)
            project = ROOT
        require_scripts(project, groups)
        if args.command == "warm":
            with checkout_lock(False):
                if not (ROOT / STAMP).is_file() or json.loads((ROOT / STAMP).read_text()) != import_signature(ROOT, engine, runtime):
                    raise GateError("Warm checkpoint changed while preparing this run; run prepare")
                reports = run_groups(groups, project, engine, run, paths, args.jobs)
        else:
            reports = run_groups(groups, project, engine, run, paths, args.jobs, release=True)
        meta["groups"] = reports
        rows = [stage for report in reports for stage in report["stages"]]
        meta["totals"] = {status: sum(row["status"] == status for row in rows)
                          for status in ("passed", "failed", "blocked")}
        meta["totals"]["assertions_reported"] = sum(row["counts"]["assertions"] for row in rows if row["counts"])
        meta["totals"]["assertion_failures_reported"] = sum(row["counts"]["failures"] for row in rows if row["counts"])
        if any(digest(path) != meta["fixtures"][key]["sha256"] for key, path in paths.items()):
            raise GateError("A staged historical fixture changed during replay")
        meta["status"] = "passed" if all(report["status"] == "passed" for report in reports) else "failed"
        print(f"{meta['status'].upper()} {meta['totals']} in {time.monotonic()-start:.2f}s (see summary.json)")
        return 0 if meta["status"] == "passed" else 1
    except (GateError, OSError, ValueError, tarfile.TarError) as problem:
        meta.update(status="failed", error=str(problem))
        print(f"RPG test runner: {problem}", file=sys.stderr)
        return 1
    finally:
        meta.setdefault("status", "failed")
        meta["wall_seconds"] = round(time.monotonic() - start, 3)
        write_json(run / "summary.json", meta)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (GateError, OSError) as problem:
        print(f"RPG test runner: {problem}", file=sys.stderr)
        raise SystemExit(1)
