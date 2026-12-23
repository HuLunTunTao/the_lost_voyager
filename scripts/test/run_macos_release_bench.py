"""在独立、已导入的 macOS 测试副本中运行 Godot 4.8 Release 模板。"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", required=True, type=Path, help="已签名的 arm64 Release 模板可执行文件")
    parser.add_argument("--span", choices=["short", "medium", "long"], default="short")
    parser.add_argument("--driver", choices=["opengl3", "opengl3_angle"], help="省略则使用项目默认值")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    if (root / ".git").exists():
        parser.error("只允许在无 .git 的独立测试副本运行，避免修改工作仓库的导入缓存")
    engine = args.engine.resolve(strict=True)
    cache = root / ".godot/global_script_class_cache.cfg"
    library = root / "native/combat/bin/libcombat.macos.template_release.arm64.dylib"
    output = root / ".godot/perf_runs"
    output.mkdir(exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="release_", dir=output))
    print(run, flush=True)
    # 官方模板不接受 --path 和 -s。用独立副本的主循环配置加载同一份基准脚本。
    original = cache.read_bytes()
    if not original.startswith(b"list=[") or b'&"BenchLoop"' in original:
        parser.error("全局脚本缓存格式不符或 BenchLoop 已存在，请重新导入测试副本")
    entry = (b'{"base": &"SceneTree", "class": &"BenchLoop", "icon":"", "is_abstract":false, '
             b'"is_tool":false, "language": &"GDScript", "path":"res://scripts/test/space_showcase_benchmark.gd"},')
    empty = run / "empty.tscn"
    empty.write_text('[gd_scene format=3]\n[node name="Empty" type="Node"]\n')
    settings = ('[application]\nrun/main_loop_type="BenchLoop"\n'
                f'run/main_scene="res://{empty.relative_to(root)}"\n')
    cmd = [str(engine), "--log-file", str(run / "engine.log"), "--display-driver", "macos",
           "--resolution", "2200x1200", "--rendering-method", "gl_compatibility", "--audio-driver", "CoreAudio"]
    if args.driver:
        cmd.extend(["--rendering-driver", args.driver])
    cmd.extend(["--", "--case=baseline", f"--span={args.span}", "--probe=0", "--fixed-tick=0",
                "--seed=1", "--vsync=0", "--max-fps=0", f"--out={run.relative_to(root)}"])
    manifest = {"command": cmd, "engine": sha(engine), "project": sha(root / "project.godot"),
                "library": sha(library), "override": settings, "audio_mute": True,
                "sources": {str(f.relative_to(root)): sha(f) for folder in ("scripts", "scene", "native/combat/godot", "native/combat/core")
                            for f in (root / folder).rglob("*") if f.suffix in (".gd", ".tscn", ".cpp", ".h")}}
    override = root / "override.cfg"
    # 独占创建，已有项目覆盖配置或另一个测试运行时直接拒绝。
    config = override.open("x")
    try:
        with config:
            config.write(settings)
        cache.write_bytes(original.replace(b"list=[", b"list=[" + entry, 1))
        with (run / "console.log").open("w") as log:
            result = subprocess.run(cmd, cwd=root, env={**os.environ, "AUTOMATED_TEST_MUTE_AUDIO": "1"},
                                    stdout=log, stderr=subprocess.STDOUT, timeout=240)
        manifest["exit"] = result.returncode
    finally:
        cache.write_bytes(original)
        override.unlink()
        (run / "manifest.json").write_text(json.dumps(manifest, indent=2))
    if result.returncode or not (run / "summary.json").exists():
        return 1
    summary = json.loads((run / "summary.json").read_text())
    env = summary["env"]
    print(env["video_adapter"], summary["mean_fps"], summary["p95_frame_ms"])
    valid = (summary["window_run_valid"] and not summary["npc_native_errors"] and not env["probe_timing"]
             and not env.get("fixed_tick") and not env["max_fps"] and not env["vsync"]
             and env["renderer"] == "gl_compatibility" and env["audio_master_muted"] and env["audio_driver"] == "CoreAudio"
             and env["window_size"] == env["render_target"] == env["content_scale_size"] == [2200, 1200]
             and "ERROR:" not in (run / "console.log").read_text())
    return 0 if valid else 1


if __name__ == "__main__":
    sys.exit(main())
