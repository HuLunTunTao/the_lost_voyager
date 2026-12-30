#!/usr/bin/env python3
"""Run 12-config 120s sustain matrix in real engine-frame mode for a given code tree."""
import datetime
import hashlib
import importlib.util
import json
import os
import platform
import subprocess
import sys
from pathlib import Path

code_dir = Path(sys.argv[1]).resolve()
out = Path(sys.argv[2]).resolve()
label = sys.argv[3]
mod_path = code_dir / "tools/testing/rpg_world_path_bench.py"
spec = importlib.util.spec_from_file_location("benchmod", mod_path)
b = importlib.util.module_from_spec(spec)
spec.loader.exec_module(b)

out.mkdir(parents=True, exist_ok=True)
for d in ("logs", "json"):
    (out / d).mkdir(exist_ok=True)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


try:
    godot_version = subprocess.run([b.DEFAULT_GODOT, "--version"], capture_output=True, text=True, timeout=10).stdout.strip()
except Exception as exc:
    godot_version = f"unknown: {exc}"


def sysctl(key):
    try:
        return subprocess.run(["sysctl", "-n", key], capture_output=True, text=True, timeout=3).stdout.strip()
    except Exception:
        return ""


mem_raw = sysctl("hw.memsize")
mem_gb = round(float(mem_raw) / (1024.0 ** 3), 1) if mem_raw else None
summary = {
    "label": label,
    "utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "host": {"platform": platform.platform(), "machine": platform.machine(), "cpu_count": os.cpu_count(),
             "cpu": sysctl("machdep.cpu.brand_string"), "memory_gb": mem_gb, "python": sys.executable},
    "godot": b.DEFAULT_GODOT,
    "godot_version": godot_version,
    "native_lib_sha256": {rel: sha256(code_dir / rel) for rel in [
        "native/combat/bin/libcombat.macos.template_debug.arm64.dylib",
        "native/combat/bin/libcombat.macos.template_release.arm64.dylib"] if (code_dir / rel).exists()},
    "realtime": [],
}
print(f"realtime matrix ({code_dir}) -> {out}", flush=True)
for cfg in b.SUSTAIN_CONFIGS:
    if len(cfg) == 8:
        lbl, wells, people, ships, mode, seconds, active_wells, combat = cfg
    else:
        lbl, wells, people, ships, mode, seconds = cfg
        active_wells, combat = 1, 0
    row = b.run_config(b.DEFAULT_GODOT, out, "realtime", lbl, wells, people, ships, mode, seconds,
                       min(30, 30), True, max(300, seconds * 20), active_wells=active_wells, combat=combat,
                       realtime=True)
    summary["realtime"].append(row)
    (out / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2))
print("DONE", flush=True)
