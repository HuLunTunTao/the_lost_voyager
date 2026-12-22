"""Common process and filesystem isolation for the small, scene-independent civil probes."""
from contextlib import contextmanager
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ANSI = re.compile(r"\x1b\[[0-9;]*m")
ERROR = re.compile(r"^\s*(?:(?:SCRIPT|SHADER) )?ERROR:", re.M)


@contextmanager
def civil_project(godot, prefix, parser):
    executable = shutil.which(godot)
    if not executable: parser.error(f"Godot executable not found: {godot}")
    with tempfile.TemporaryDirectory(prefix=prefix) as tmp:
        root = Path(tmp)
        project = root / "project"
        project.mkdir()
        env = os.environ.copy()
        for name in ("HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME"):
            path = root / name.lower()
            path.mkdir(mode=0o700)
            env[name] = str(path)
        yield project, env, [str(Path(executable).resolve()), "--headless", "--path", str(project)]


def step(command, project, env, marker=None, *, timeout, diagnostic=ERROR):
    result = subprocess.run(command, cwd=project, env=env, text=True, errors="replace",
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
    output = ANSI.sub("", result.stdout)
    print(output, end="", flush=True)
    return result.returncode == 0 and not diagnostic.search(output) and (
        marker is None or marker.search(output) is not None
    )
