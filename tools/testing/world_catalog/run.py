"""Run the *production* dependency collector in a disposable, extension-free Godot project."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--godot", default="godot")
    engine = str(Path(shutil.which(args.parse_args().godot) or "godot").resolve())
    here = Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory(prefix="voyager-catalog-") as tmp:
        project = Path(tmp) / "project"
        project.mkdir()
        (project / "project.godot").write_text('config_version=5\n[application]\nconfig/name="Catalog dependency contract"\n')
        shutil.copyfile(here.parents[2] / "addons/world_catalog/dependency_index.gd", project / "dependency_index.gd")
        shutil.copyfile(here / "dependency_check.gd", project / "check.gd")
        env = os.environ.copy()
        for name in ("HOME", "XDG_CACHE_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME"):
            folder = Path(tmp) / name
            folder.mkdir()
            env[name] = str(folder)
        result = subprocess.run([engine, "--headless", "--path", str(project), "--script", "res://check.gd"],
                                cwd=project, env=env, capture_output=True, text=True, timeout=45)
        print(result.stdout, end="")
        print(result.stderr, end="")
        if result.returncode or "SCRIPT ERROR:" in result.stderr or "ERROR:" in result.stderr:
            return 1
        return 0 if result.stdout.splitlines().count("world_catalog_dependency: OK") == 1 else 1


if __name__ == "__main__":
    raise SystemExit(main())
