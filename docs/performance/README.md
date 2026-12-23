# Space Showcase 性能测评

当前唯一有效的测评协议。成绩与优化原则见 [`roster_review.md`](roster_review.md)；历史报告见 [`../archive/`](../archive/README.md)。

## 场景

`res://scene/test/space_showcase_test.tscn`（继承 `scene/showcase/space_showcase_test.tscn`，脚本 `scripts/showcase/space_showcase_test.gd`）。[iPad 真机采样](ipad_showcase.md)单列，保留设备刷新率与垂直同步。

- 三阵营混战，无玩家机，`ObserverCamera` 观察
- 初始 **150 舰**（48 战机 + 2 巡洋 × 3 队）、**6 空间站**、**72 炮塔**
- 舰船与炮台 **无限弹药、无限燃料**；**太空站与炮台无敌**（舰船可被击毁）
- **REPLACE** 增援：舰毁后 0.5s 在本队 **fleet home 同槽**补同型（不是阵亡点），`guards_per_team=0`
- 持续交战基线（41051ce 起）：主场景独立配置禁残血逃跑。距世界原点 2200～2600 像素逐渐削弱向外追击，超过 2600 沿导航返航，回到 2000 内恢复决策。允许惯性越界。旧规则成绩单列。
- 每 15 秒 `TICK`、桌面 `summary.json` 时间桶快照及移动端每秒样本记录 `attack/idle/flee/return/guard/travel`、`outside`（>2600）、`radius_p95`（最近秩）、`radius_max`、`projectiles`（动能弹）和 `dead_delta`（同一序列上次快照以来阵亡数）。桌面桶在桶首采样，尾段见 `final_snapshot`。ATTACK 表示 AI 意图，结合阵亡率和弹量评估交战强度。

**REPLACE 地点**（`FleetSpawner._replace_spawn_pos`，与开局槽位相同）：

- 各队 home：`team_home(team)`，半径 `home_radius=1680`，三队均分圆周。队 0 在正上方 `(0, -1680)`，队 1 / 2 各转 120°。
- 朝向战场中心（`inward = -home.normalized()`）展开：巡洋 `home + inward*280`，战机 `home + inward*520`；横向按该 uid 的初始序号排开（战机间距 70）。
- 活舰数维持约 150；累计 `spawned_ships` 随补员增加。

**不能**靠减单位、停火、关无限资源、取消站体无敌、降 AI 频率、降内部分辨率或停增援来刷正式成绩。隔离 case 只用于定位瓶颈。`npcs_72` 等减配 case **不能**当正式过线。

## 工具链

三平台构建、回归及窗口验收边界见 [原生测试指南](../../native/combat/TESTING.md)。

| 文件 | 作用 |
|------|------|
| `scripts/test/space_showcase_benchmark.gd` | 主 benchmark（v3） |
| `scripts/test/space_showcase_bench_config.gd` | case / span 定义；未知参数退出码 2 |
| `scripts/test/run_space_showcase_bench.sh` | macOS/Linux 串行多次独立进程 |
| `scripts/test/run_macos_release_bench.py` | macOS arm64 官方 Release 模板，单进程单次窗口测试 |
| `scripts/test/win/run_case.sh` | **Windows**：bash 启 Godot + 系统监控 |
| `scripts/test/win/bench_monitor.ps1` | **Windows**：CPU/内存/GPU 计数器（纯 ASCII） |
| `scripts/showcase/combat_bench_hooks.gd` | 隔离开关、固定舰数等 hook |

每个 case **必须单独起一个 Godot 进程**。原始 CSV/JSON 写在 `.godot/perf_runs/`（不要提交 git）。

### macOS Release 模板复测

编辑器可执行文件加载 Release 扩展与 Release 模板加载 Release 扩展分开统计。每组 A/B 使用同一引擎二进制、同一启动方式，记录 `env.video_adapter`，区分 Apple OpenGL 和 ANGLE Metal。测代码收益时两边显式指定相同驱动；测项目默认配置的整体变化时两边都省略 `--driver`。

在 Mac mini 上准备无 `.git` 的独立副本，用同版编辑器完成导入，确认 `native/combat/bin/` 下有 arm64 Release 库。官方 4.8 `macos.zip` 中的 `godot_macos_release.arm64` 需放在有有效签名的应用包中。以下 `ENGINE` 指向包内可执行文件：

```bash
python3 scripts/test/run_macos_release_bench.py --engine "$ENGINE" --span short
python3 scripts/test/run_macos_release_bench.py --engine "$ENGINE" --span medium --driver opengl3
python3 scripts/test/run_macos_release_bench.py --engine "$ENGINE" --span long --driver opengl3_angle
```

官方模板不支持通过 `--path` 和 `-s` 运行基准。脚本在副本中临时注册基准主循环和空启动场景，结束时恢复脚本缓存并移除 `override.cfg`。不要同时打开这个副本；若进程被强制终止，请重新建立副本。每次运行输出目录、命令和 SHA 见 `.godot/perf_runs/release_*/manifest.json`。另记 Git 版本并检查日志、战斗负载和截图。

## 正式成绩 vs 诊断

### 正式（过线用）

- 真实**前台**窗口，GL Compatibility
- 视口 / content scale / render target：**2200×1200**
- `--vsync=0`、`--max-fps=0`
- **`--probe=0`**（探针有额外开销）
- 正式音频保留真实驱动：**CoreAudio**（macOS）、**WASAPI**（Windows）、**PulseAudio**（Linux）；自动测试传 `AUTOMATED_TEST_MUTE_AUDIO=1` 只静音 Master，A/B 设置一致。历史 Dummy 音频数据只作诊断。
- `window_run_valid=true`：`unfocused_frames=0` 且 `zero_draw_frames=0`  
  失焦或整段 0 draw call → **FPS 作废**

### 诊断（不过线）

| 方式 | 用途 |
|------|------|
| headless | CPU/脚本趋势；不画激光/粒子/行星，不能当 GPU 正式成绩 |
| `--probe=1` | CPU 归因（`PerfProbe`）；父子探针不能相加 |
| 隔离 case | 定位瓶颈，不能当正式通过 |
| `--fixed-tick=1` | 舰船、NPC、武器补给和动能弹随物理帧推进。可加 `--fixed-hz=60`、`90` 或 `120`；该参数会改变整个进程的物理频率。 |

固定模式单独报告渲染 FPS 与 `physics_steps_per_second`（采样期实际物理步数 / 墙钟秒），同时核对 `env.fixed_tick`、`env.physics_ticks`、开火和弹丸数量。录制和回放须选择相同的物理频率，旧录像可能因时钟修正而产生不同战果。默认战斗保留原时钟。

隔离语义：`hide` 只隐藏；`stop_script` 停处理并隐藏；`stop_fire` 仍移动/思考只禁开火；`stop_collision` / `stop_physics` 进一步拆物理。

## 指标

- **平均 FPS** = `采样帧数 / 采样墙钟秒`（不要对逐帧 FPS 再取平均）
- 同时报 P95 / P99 / max 帧时，以及超过 16.67 ms、33.33 ms 的帧数
- 长测另报峰值活舰/弹体，以及每 **15 秒**一桶的后期趋势
- 正式数字：同一配置 **3 次串行独立进程的中位数**

### 过线目标

- 平均 FPS **> 100**
- P95 帧时 **≤ 10 ms**
- 仅平均达标、P95 或长测未达标 → 标为**部分达标**

增援无上限；长测不能承诺固定帧率，但必须报告后期压力。

## 时长（span）

| span | 预热 | 采样 | 墙钟合计 | 用途 |
|------|------|------|---------|------|
| `short` | 3s | 12s | **15s** | 正式短测 / 快速回归 |
| `medium` | 5s | 45s | **50s** | 正式中测 / 窗口 A/B |
| `stress60` | 5s | 60s | 65s | 高压隔离（如 `npcs_200`） |
| `long` | 10s | 170s | **180s** | 正式长测；报 15s 桶与时间–FPS |
| `endurance` | 10s | 590s | 600s | 约 10 分钟耐久 |
| `marathon_short` | 10s | 180s | 190s | 长跑记录短验 |
| `marathon` | 60s | 25200s | — | 7 小时长跑 + 流式 CSV |

`marathon` / `marathon_short` 启用 `MarathonRecorder`：输出目录下 `perf_frames.csv`、`perf_agg.csv`、`units.csv`、`buckets.csv`、`events.csv`、`unit_registry.jsonl`、`config.json`；不写全量 `samples.csv`。

## 常用 case

- **正式验收**：`baseline`（即 150 舰 + 72 炮塔 + 无限弹药/燃料 + 站体无敌 + REPLACE home）
- **规模**（诊断减配/加压，非正式过线）：`npcs_72`、`npcs_150`、`npcs_200` …
- **炮塔**：`turrets_0` / `12` / `24` / `48`、`turrets_no_fire`
- **视觉**：`hide_celestial`、`hide_background`、`hide_npc_ships`
- **名册**：`roster_linear`、`roster_spatial`、`roster_spatial_no_cache`
- **停火**：`npc_no_fire`、`all_no_fire`

完整列表：`scripts/test/space_showcase_bench_config.gd`。

## 怎么跑

引擎参数（分辨率、`--rendering-method` 等）写在 `-s` **前面**；`--case` 等写在 `--` **后面**。

```bash
GODOT=/Applications/Godot/Godot.app/Contents/MacOS/Godot

# 诊断：headless CPU（非正式过线）
scripts/test/run_space_showcase_bench.sh --case=baseline --span=short --runs=1 --probe=0

# 正式窗口短测（示例；包装脚本默认 headless，窗口需直接调引擎）
"$GODOT" --display-driver macos --resolution 2200x1200 --rendering-method gl_compatibility \
  --path . -s res://scripts/test/space_showcase_benchmark.gd -- \
  --case=baseline --span=short --probe=0 --seed=1 --vsync=0 --max-fps=0 \
  --out=.godot/perf_runs/manual_short
```

窗口测前置**游戏进程 PID**（macOS：`set frontmost` 含 `space_showcase_benchmark.gd` 的子进程），不要 `activate` 编辑器。Windows 见下文。

## Windows 怎么跑

工具在 `scripts/test/win/`：`run_case.sh`（驱动）+ `bench_monitor.ps1`（系统监控，**纯 ASCII**，勿加中文注释）。

### 前置

- Godot **4.8** win64 official，GL Compatibility；项目 `project.godot` 视口 2200×1200。
- 需要 **Git Bash**（或 WSL bash）+ PowerShell 5.1+。
- 设置环境变量（示例路径按本机改）：

```bash
export GODOT='C:/path/to/Godot_v4.8-stable_win64.exe'
# 默认从 GODOT 文件名推导进程名。仅在进程名不一致时设置 GODOT_PROC_NAME。
```

### 为什么不用 PowerShell 直启 Godot

本机实测 PS 5.1 `Start-Process` / `.NET` 直启会**重拼命令行**（损坏裸 `--` 前的参数）或**管道阻塞**挂起。**必须用 bash 后台启动 + 文件重定向**：

```bash
"$GODOT" ... > godot_stdout.log 2> godot_stderr.log &
```

bash 的 `$!` 是 Cygwin PID，不是 Win32 PID；监控脚本会按 `-ProcessName` 回退解析真实 Godot 进程。

### 推荐流程

1. **插 AC**（电池供电跑间噪声大）；关其它重负载；可选先采空闲基线。
2. **Phase A 门禁**（headless，不挂监控）：`godot --headless --path . --script res://scripts/test/space_showcase_check.gd` 等 check，全部 `OK`。
3. **Phase B headless 诊断**：`bash scripts/test/win/run_case.sh headless baseline short`（3s+12s=15s，监控 `-GpuEvery 0`，避免监控拖慢 CPU 测量）。
4. **Phase C 窗口正式/隔离**：`bash scripts/test/win/run_case.sh window baseline medium`（5s+45s=50s，`--vsync=0 --max-fps=0`）。**全程前台、勿动鼠标/不切焦点**；校验 `summary.json` 里 `window_run_valid=true`。

```bash
# headless 隔离 / 规模
bash scripts/test/win/run_case.sh headless npc_no_fire short
bash scripts/test/win/run_case.sh headless npcs_200 short

# 窗口 A/B（同热态连续跑，对比 delta）
bash scripts/test/win/run_case.sh window hide_celestial medium

# 空闲基线 ~8s
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test/win/bench_monitor.ps1 \
  -ProcessId 0 -MaxSamples 8 -IntervalSec 1 -GpuEvery 0 -OutCsv .godot/perf_runs_win/idle.csv
```

### 产出目录

`.godot/perf_runs_win/<mode>_<case>_<span>_<stamp>/`：

| 文件 | 来源 |
|------|------|
| `summary.json` / `samples.csv` / `env.json` | Godot benchmark |
| `monitor.csv` / `monitor.csv.summary.json` | `bench_monitor.ps1` |
| `godot_stdout.log` / `godot_stderr.log` | 驱动重定向 |

### Windows 判读注意

- 帧级信号看 benchmark 的 `mean_fps`、`p95_frame_ms`、`avg_process_ms`；`monitor.csv` 的 1 Hz `godot_cpu_pct` 只作环境上下文。
- **headless 与窗口帧时不可直接比**（Dummy 渲染器 vs 真实 GL）。
- 对比多个 run 时看 `monitor.csv` 的 **`cpu_perf_pct`**（频率相对标称%）：只比接近时刻、频率相近的 run。
- headless 退出时 Dummy RID / ObjectDB 泄漏日志可忽略（`exitcode=0` 即可）。
- `turrets_48` 语义是炮塔目标 **48**（低于场景峰值 ~69），是**减配**不是加压。

## 输出

`--out` 目录含 `summary.json`、`env.json`（含 git revision）、`samples.csv`；窗口模式另有 `sample_start.png` / `sample_end.png`。stdout 行：`summary case=... mean_fps=... p95=...`。

## 改代码时的附带验收

- 战斗/HUD/武器：F6 `scene/test/ship_loadout_test.tscn`
- 综合场景：`space_showcase_check.gd` 等现有 check
- `Ground` 子类覆盖 `_process` 或 `_physics_process` 时必须调用对应的父方法。联机弹丸的权威判断统一放在 `_tick_projectiles`，避免客户端重复模拟。

自动化启动脚本默认设置 `AUTOMATED_TEST_MUTE_AUDIO=1`，只静音测试进程的 Master 总线，保留音频驱动；编辑器/F6 手动运行保持声音。音效专项验收可将该变量设为 `0`。临时测试命令也应传入此标记；A/B 使用相同设置，`summary.json` 的 `env.audio_master_muted` 记录实际静音状态。
