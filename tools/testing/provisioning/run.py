#!/usr/bin/env python3
"""Run the shipped civil provisioning model on stock Godot, without game scenes or add-ons."""
import argparse
import os
from pathlib import Path
import shutil
import re
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(HERE.parent))
from civil_probe import civil_project, step

SOURCES = ("scripts/rpg/station_market_state.gd", "scripts/rpg/industry_order.gd",
           "scripts/rpg/civil_domain/provisioning_model.gd")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default=os.environ.get("GODOT", "godot"))
    args = parser.parse_args()
    with civil_project(args.godot, "voyager-provisioning-", parser) as (path, env, cli):
        (path / "project.godot").write_text('config_version=5\n[application]\nconfig/name="Civil provisioning"\n')
        for source in SOURCES:
            shutil.copyfile(ROOT / source, path / Path(source).name)
        shutil.copyfile(HERE / "check.gd", path / "check.gd")
        for cmd, marker in ((["--editor", "--import"], None),
                            (["--script", "res://check.gd"], re.compile(r"^PROVISIONING PASS$", re.M))):
            if not step(cli + cmd, path, env, marker, timeout=60, diagnostic=re.compile("ERROR:")):
                return 1
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
