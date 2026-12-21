#!/usr/bin/env python3
"""Run the real toast scene and controls headless without opening the game project."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ASSETS = (
    "scene/ui/hud/notification_hud.tscn",
    "resource/ui/tablet/orbit.tres",
    "resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf",
    "resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf.import",
    "resource/ui/tablet/aviation_icons/mail.svg",
    "resource/ui/tablet/aviation_icons/governance.svg",
    "scripts/ui/hud/input_prompt.gd",
    "scripts/ui/hud/notification_hud.gd",
    "scripts/ui/component/tablet/tablet_open_request.gd",
    "scripts/ui/component/tablet/notification/notification_look.gd",
    "scripts/test/notification_layout_cache_check.gd",
    "scripts/test/notification_service_check.gd",
    "scripts/test/check_assert.gd",
    "scripts/test/deferred_check_runner.gd",
)
ICONS = ("alert", "codex", "contacts", "enterprise", "finance",
         "intel", "quest", "starmap", "system", "trade")
SOURCES = ASSETS + tuple(f"resource/ui/tablet/icons/notice/{icon}.svg" for icon in ICONS)
DIAGNOSTIC = re.compile(r"^\s*(?:(?:SCRIPT|SHADER) )?ERROR:", re.M)
COMPLETION = re.compile(r"^notification_layout_cache COMPLETE checks=[1-9][0-9]* failures=0$", re.M)
PROJECT = """config_version=5
[application]
config/name="Voyager isolated HUD"
[autoload]
PlayerInputService="*res://fixture_input.gd"
[display]
window/size/viewport_width=1280
window/size/viewport_height=720
[rendering]
renderer/rendering_method="gl_compatibility"
"""
# No game input service or autoload graph: deliver the original HUD's input
# notifications to exactly the production InputPrompt implementation.
FIXTURE_INPUT = """extends Node
func note_input(event: InputEvent) -> void:
	InputPrompt.note(event)
"""


def step(command, cwd, env, marker=None):
    result = subprocess.run(command, cwd=cwd, env=env, text=True, errors="replace",
                            capture_output=True, timeout=30)
    output = re.sub(r"\x1b\[[0-9;]*m", "", result.stdout + result.stderr)
    print(output, end="", flush=True)
    return result.returncode == 0 and not DIAGNOSTIC.search(output) and (
        marker is None or marker.search(output) is not None
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkout", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--godot", default="godot")
    args = parser.parse_args()
    godot = shutil.which(args.godot)
    if godot is None:
        parser.error(f"Godot executable not found: {args.godot}")
    godot = str(Path(godot).resolve())
    try:
        with tempfile.TemporaryDirectory(prefix="voyager-hud-") as temporary:
            scratch = Path(temporary)
            project = scratch / "project"
            project.mkdir()
            (project / "project.godot").write_text(PROJECT, encoding="utf-8")
            (project / "fixture_input.gd").write_text(FIXTURE_INPUT, encoding="utf-8")
            for name in SOURCES:
                target = project / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(args.checkout / name, target)
            env = os.environ.copy()
            for var in ("HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME"):
                isolated = scratch / var.lower()
                isolated.mkdir(mode=0o700)
                env[var] = str(isolated)
            cli = [godot, "--headless", "--path", str(project)]
            if not step(cli + ["--editor", "--import"], project, env):
                return 1
            probes = (
                ("notification_layout_cache", COMPLETION),
                ("notification_service", re.compile(r"^notification_service_check: OK$", re.M)),
            )
            for probe, marker in probes:
                scoped = {**env, "CPP_DRAW_TEST_SCRIPT": f"res://scripts/test/{probe}_check.gd"}
                if not step(cli + ["-s", "scripts/test/deferred_check_runner.gd"], project, scoped, marker):
                    return 1
    except subprocess.TimeoutExpired as exc:
        print((exc.stdout or b"").decode(errors="replace"), end="")
        print((exc.stderr or b"").decode(errors="replace"), end="")
        print(f"Isolated HUD check timed out: {exc}", flush=True)
        return 1
    except OSError as exc:
        print(f"Isolated HUD check failed: {exc}", flush=True)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
