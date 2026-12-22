#!/usr/bin/env python3
"""Run the existing isolated civilian checks; never import the game or invoke the release gate."""
import argparse
import ast
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
# Stable case ID -> existing entry point, success marker(s). No full-game command here.
CORE = {
    "gut": ("gut/run.py", (r"R66 GUT OK: (\d+) tests, (\d+) assertions",)),
    "hud": ("run_notification_layout_isolated.py", (r"notification_layout_cache COMPLETE checks=[1-9]\d* failures=0", r"notification_service_check: OK")),
    "clock": ("run_notice_clock_isolated.py", (r"game_clock COMPLETE checks=[1-9]\d* failures=0 muted=false", r"ISOLATED CYCLE SCANS OK: 0 outside boundaries, exactly 3 for 3 boundaries")),
    "provisioning": ("provisioning/run.py", (r"PROVISIONING: cycles=3x4096 checks=[1-9]\d* first=[0-9a-f]{64} second=[0-9a-f]{64} model_ms=[\d.]+", r"PROVISIONING PASS")),
    "world-catalog": ("world_catalog/run.py", (r"world_catalog_dependency: OK",)),
    "architecture": ("civil_architecture.py", (r"Civil dependency boundaries: OK",)),
    "architecture-tests": ("test_civil_architecture.py", ()),
    "scheduler-tests": ("test_run_rpg.py", ()),
}
SANDBOX = {
    "v1-verify": ("civil_sandbox/verify.py", (r"CIVIL_SANDBOX checks=[1-9]\d* failures=0; .+",)),
    "v2-verify": ("civil_sandbox/verify_network.py", (r"CIVIL_NETWORK checks=[1-9]\d* failures=0; .+",)),
    "v1-audit-tests": ("civil_sandbox/test_audit.py", ()),
    "v1-sweep-tests": ("civil_sandbox/test_sweep.py", ()),
    "v2-authored-tests": ("civil_sandbox/test_authored_inputs.py", ()),
    "v2-analysis-tests": ("civil_sandbox/test_network_analysis.py", ()),
    "v3-payroll-tests": ("civil_sandbox/test_payroll.py", ()),
    "v3-paid-audit-tests": ("civil_sandbox/test_paid_audit.py", ()),
    "v3-paid-compare-tests": ("civil_sandbox/test_paid_compare.py", ()),
    "v3-retail-reorder-tests": ("civil_sandbox/test_retail_reorder.py", ()),
}
SHA = lambda data: hashlib.sha256(data).hexdigest()
ANSI = re.compile(r"\x1b\[[0-9;]*m")


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT)


def provenance():
    return {"commit": git("rev-parse", "HEAD").decode().strip(),
            "dirty": bool(git("status", "--porcelain", "--untracked-files=normal")),
            "runner_sha256": SHA(Path(__file__).read_bytes())}


def unique(pattern, output):
    hits = list(re.finditer("^" + pattern + "$", output, re.M))
    if len(hits) != 1:
        raise ValueError(f"expected one success marker ({pattern}), got {len(hits)}")
    return hits[0]


def validate(case, source, markers, log, junit):
    output = ANSI.sub("", log)
    if re.search(r"^\s*(?:SCRIPT |SHADER )?ERROR:", output, re.M):
        raise ValueError("engine diagnostic")
    found = [unique(pattern, output) for pattern in markers]
    details = {"markers": [m[0] for m in found]}
    if case == "gut":
        xml = ET.parse(junit).getroot()
        cases = [(s.get("name"), c) for s in xml.findall("testsuite") for c in s.findall("testcase")]
        ids = [f"{suite}::{c.get('name')}" for suite, c in cases]
        expected = {f"tests/{p.name}::{fn}" for p in (source.parent / "tests").glob("test_*.gd")
                    for fn in re.findall(r"^func (test_\w+)\(", p.read_text(), re.M)}
        if (not expected or len(ids) != len(set(ids)) or set(ids) != expected
                or any(c.get("status") != "pass" or int(c.attrib["assertions"]) < 1 for _, c in cases)
                or (len(ids), sum(int(c.attrib["assertions"]) for _, c in cases))
                != tuple(map(int, found[0].groups()))):
            raise ValueError("GUT case identities, status or assertion totals differ from evidence")
        details["tests"] = ids
    elif not markers:
        tree = ast.parse(source.read_text())
        expected = {f"{source.stem}.{cls.name}.{m.name}" for cls in tree.body if isinstance(cls, ast.ClassDef)
                    for m in cls.body if isinstance(m, ast.FunctionDef) and m.name.startswith("test_")}
        ids = re.findall(r"^test_\w+ \(([^)]+)\) \.\.\. ", output, re.M)
        count = int(unique(r"Ran (\d+) tests? in [\d.]+s", output)[1])
        unique("OK", output)  # Not OK (skipped=...).
        if not expected or len(ids) != count or len(set(ids)) != count or set(ids) != expected:
            raise ValueError("unittest case identities differ from source")
        details["tests"] = ids
    return details


def launch(case, entry, out, godot, archive, timeout):
    start = time.monotonic()
    source, markers = entry
    source = HERE / source
    cmd = [sys.executable, str(source)]
    if not markers:  # Discover this one file, not arbitrary sibling suites.
        cmd = [sys.executable, "-m", "unittest", "discover", "-s", str(source.parent), "-p", source.name, "-v"]
    elif case != "architecture":
        cmd += ["--godot", godot]
    junit = out / "gut-junit.xml"
    if case == "gut":
        cmd += ["--junit", str(junit)]
        if archive: cmd += ["--gut-archive", str(archive)]
    env = {**os.environ, "GODOT": godot, "PYTHONDONTWRITEBYTECODE": "1"}
    path = out / (case + ".log")
    row = {"id": case, "command": cmd, "status": "failed", "exit": None, "log": path.name,
           "started_monotonic": start}
    try:
        row["entry_sha256"] = SHA(source.read_bytes())
        with path.open("wb") as log:
            proc = subprocess.Popen(cmd, cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT,
                                    start_new_session=True)
            try:
                row["exit"] = proc.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                try: os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError: pass
                proc.wait()
                raise ValueError(f"timeout after {timeout}s")
        if row["exit"] != 0:
            raise ValueError(f"nonzero exit: {row['exit']}")
        row.update(validate(case, source, markers, path.read_text(errors="replace"), junit))
        row["status"] = "passed"
    except (OSError, ValueError, KeyError, ET.ParseError, SyntaxError) as exc:
        row["error"] = str(exc)
    if path.exists(): row["log_sha256"] = SHA(path.read_bytes())
    row["ended_monotonic"] = time.monotonic()
    row["wall_seconds"] = round(row["ended_monotonic"] - start, 3)
    return row


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--jobs", type=int, choices=range(1, 5), default=2, help="maximum concurrent suite commands (1–4)")
    p.add_argument("--godot", default=os.environ.get("GODOT", "godot"))
    p.add_argument("--gut-archive", type=Path, help="optional path to the upstream SHA-pinned GUT archive")
    p.add_argument("--allow-dirty", action="store_true", help="developer feedback only: allow a dirty tree; never label the result frozen")
    p.add_argument("--include-sandbox", action="store_true", help="also run the existing civilian V1/V2 verifiers and V1/V2/V3 audit, payroll and analysis unit suites")
    p.add_argument("--output", type=Path, help="new report directory outside the checkout (default: unique temporary directory)")
    a = p.parse_args()
    if os.name != "posix": p.error("this coordinator requires POSIX process groups for timeout cleanup")
    executable = shutil.which(a.godot)
    if not executable: p.error("Godot executable not found")
    godot = str(Path(executable).resolve())
    archive = a.gut_archive.resolve() if a.gut_archive else None
    if archive and not archive.is_file(): p.error("GUT archive not found")
    if a.output:
        out = a.output.resolve()
        if out.exists() or out.is_relative_to(ROOT): p.error("--output must be a new directory outside checkout")
        out.mkdir(parents=True)
    else: out = Path(tempfile.mkdtemp(prefix="voyager-civil-baseline-")).resolve()
    registry = {**CORE, **(SANDBOX if a.include_sandbox else {})}
    start = time.monotonic()
    report = {"schema": "voyager.civil-baseline.v1", "status": "running", "jobs": a.jobs,
              "scope": "isolated-civilian-plus-sandbox" if a.include_sandbox else "isolated-civilian-core",
              "release_gate": "not_run", "frozen": False,
              "source_policy": "developer-feedback" if a.allow_dirty else "require-clean",
              "started_utc": datetime.now(timezone.utc).isoformat(),
              "expected_cases": list(registry), "cases": [], "platform": platform.platform(),
              "python": sys.version.split()[0]}
    destination = out / "report.json"
    def save():
        tmp = destination.with_suffix(".tmp")
        tmp.write_text(json.dumps(report, ensure_ascii=False, indent=2)+"\n")
        tmp.replace(destination)
    save()
    print(f"Report: {destination}", flush=True)
    try:
        before = provenance()
        report["source"] = before
        if before["dirty"] and not a.allow_dirty:
            raise ValueError("dirty checkout: commit the inputs or use --allow-dirty for non-frozen feedback")
        report["godot"] = subprocess.check_output([godot, "--version"], timeout=15, text=True).strip()
        if archive: report["gut_archive_sha256"] = SHA(archive.read_bytes())
        with ThreadPoolExecutor(a.jobs) as pool:
            futures = [pool.submit(launch, key, spec, out, godot, archive, 600 if key in SANDBOX else 180)
                       for key, spec in registry.items()]
            for done in as_completed(futures):
                row = done.result()
                report["cases"].append(row)
                print(f"{row['id']}: {row['status']} ({row['wall_seconds']}s)", flush=True)
                save()
        rows = report["cases"]
        report["source_at_end"] = provenance()
        report["peak_suites"] = max(sum(r["started_monotonic"] <= t < r["ended_monotonic"] for r in rows)
                                    for t in (r["started_monotonic"] for r in rows))
        if (before != report["source_at_end"] or len(rows) != len(registry)
                or {r["id"] for r in rows} != set(registry) or any(r["status"] != "passed" for r in rows)):
            raise ValueError("incomplete/failed case evidence or repository provenance changed")
        # The permissive mode never claims reproducibility of mutable files.
        report["frozen"] = not a.allow_dirty
        report["status"] = "passed"
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        report.update(status="failed", error=str(exc))
    finally:
        report["wall_seconds"] = round(time.monotonic()-start, 3)
        save()
    return 0 if report["status"] == "passed" else 1


if __name__ == "__main__":
    raise SystemExit(main())
