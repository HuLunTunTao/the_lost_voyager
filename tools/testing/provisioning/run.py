#!/usr/bin/env python3
"""Run the shipped civil provisioning model on stock Godot, without game scenes or add-ons."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = ("scripts/rpg/station_market_state.gd", "scripts/rpg/industry_order.gd",
           "scripts/rpg/civil_domain/provisioning_model.gd")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default=os.environ.get("GODOT", "godot"))
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="voyager-provisioning-") as tmp:
        path = Path(tmp)
        (path / "project.godot").write_text('config_version=5\n[application]\nconfig/name="Civil provisioning"\n')
        for source in SOURCES:
            shutil.copyfile(ROOT / source, path / Path(source).name)
        shutil.copyfile(HERE / "check.gd", path / "check.gd")
        # Godot writes editor metadata, shader data and user://logs even in headless mode.
        # Isolate those writes as well as the temporary project; never rely on host HOME.
        env = os.environ.copy()
        for key, subdir in (("XDG_DATA_HOME", "data"), ("XDG_CACHE_HOME", "cache"),
                            ("XDG_CONFIG_HOME", "config")):
            user_dir = path / subdir
            user_dir.mkdir()
            (user_dir / ".gdignore").touch()
            env[key] = str(user_dir)
        for cmd in (["--editor", "--import"], ["--script", "res://check.gd"]):
            result = subprocess.run([args.godot, "--headless", "--path", tmp, *cmd],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60, env=env)
            print(result.stdout, end="")
            if result.returncode or "SCRIPT ERROR" in result.stdout or "ERROR:" in result.stdout:
                return result.returncode or 1
        return 0 if "PROVISIONING PASS" in result.stdout else 1


if __name__ == "__main__":
    raise SystemExit(main())
