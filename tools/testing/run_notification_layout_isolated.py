#!/usr/bin/env python3
"""Run the real toast scene and controls headless without opening the game project."""

import argparse
from pathlib import Path
import re
import shutil
import subprocess

from civil_probe import civil_project, step

ASSETS = (
    "scene/ui/hud/notification_hud.tscn",
    "resource/ui/tablet/orbit.tres",
    "resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf",
    "resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf.import",
    "resource/ui/tablet/aviation_icons/mail.svg",
    "resource/ui/tablet/aviation_icons/governance.svg",
    "scripts/ui/hud/input_prompt.gd",
    "scripts/ui/hud/notification_hud.gd",
    "scripts/ui/safe_area.gd",
    "scripts/rpg/tablet/tablet_open_request.gd",
    "scripts/ui/component/tablet/notification/notification_look.gd",
    "scripts/test/notification_layout_cache_check.gd",
    "scripts/test/notification_service_check.gd",
    "scripts/test/check_assert.gd",
    "scripts/test/deferred_check_runner.gd",
)
ICONS = ("alert", "codex", "contacts", "enterprise", "finance",
         "intel", "quest", "starmap", "system", "trade")
SOURCES = ASSETS + tuple(f"resource/ui/tablet/icons/notice/{icon}.svg" for icon in ICONS)
COMPLETION = re.compile(r"^notification_layout_cache COMPLETE checks=[1-9][0-9]* failures=0$", re.M)
PROJECT = """config_version=5
[application]
config/name="Voyager isolated HUD"
[autoload]
SafeArea="*res://scripts/ui/safe_area.gd"
PlayerInputService="*res://fixture_input.gd"
[display]
window/size/viewport_width=1280
window/size/viewport_height=720
window/stretch/mode="viewport"
[rendering]
renderer/rendering_method="gl_compatibility"
"""
# No game input service or autoload graph: deliver the original HUD's input
# notifications to exactly the production InputPrompt implementation.
FIXTURE_INPUT = """extends Node
func note_input(event: InputEvent) -> void:
	InputPrompt.note(event)
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkout", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--godot", default="godot")
    args = parser.parse_args()
    try:
        with civil_project(args.godot, "voyager-hud-", parser) as (project, env, cli):
            (project / "project.godot").write_text(PROJECT, encoding="utf-8")
            (project / "fixture_input.gd").write_text(FIXTURE_INPUT, encoding="utf-8")
            for name in SOURCES:
                target = project / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(args.checkout / name, target)
            if not step(cli + ["--editor", "--import"], project, env, timeout=30):
                return 1
            probes = (
                ("notification_layout_cache", COMPLETION),
                ("notification_service", re.compile(r"^notification_service_check: OK$", re.M)),
            )
            for probe, marker in probes:
                scoped = {**env, "CPP_DRAW_TEST_SCRIPT": f"res://scripts/test/{probe}_check.gd"}
                if not step(cli + ["-s", "scripts/test/deferred_check_runner.gd"], project, scoped, marker, timeout=30):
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
