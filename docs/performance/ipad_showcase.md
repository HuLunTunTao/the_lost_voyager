# iPad 手动混战短测

移动端在 2200×1200 基准上使用 `expand` 和分数缩放。屏幕更窄时增加纵向视野，更宽时增加横向视野。Godot 保持游戏坐标和触控坐标一致。iPad Air 5 横屏为 2360×1640，实际视口为 2200×1528；桌面保留整数缩放。

## 构建准备

使用 Godot 4.8 与匹配的 `ios.zip`，在 `code/` 根目录用装有 SCons 的 Python 构建真机库（或直接加 `--build-native` 交给统一脚本）：

```sh
python3 native/combat/build.py --label ipad_release platform=ios arch=arm64 ios_simulator=no target=template_release
```

推荐用统一脚本完成导出、归档、安装与可选评测。所有构建产物和中间文件都放在仓库外的 `../build/ios/ipad/<YYYYMMDD-HHMMSS>/`（`source/`、`export/`、`DerivedData/`、`Voyager.xcarchive/`、`logs/`、`perf/`），不会写入 `code/` 内：

```sh
python3 tools/deploy_ios.py --target ipad --device '<设备标识>' --launch
```

手工流程：Godot 导出预设选 `iPad`，默认导出路径为 `../build/ios/ipad/Voyager.xcodeproj`；在本机填写 Apple Team ID，关闭“带调试导出”，仅导出 Xcode 工程。预设使用独立的 `com.hultuntao.thelostvoyager.ipad`，如签名需要可调整。用 Xcode 选择实际开发团队和真机，确认链接 `libcombat` 与 `libgodot-cpp` 两份 arm64 发布归档。用开发签名运行 Release 配置，方便访问应用数据容器。不要提交团队凭据、设备信息或构建产物。

## 操作与采样

1. 横屏打开「性能评测：三阵营混战」。单指拖动平移、双指缩放、轻点舰船或炮塔跟踪，点「接管」操作。左摇杆瞄准，右侧推进、刹车和 QWER 支持多指。依次点「返回」退回跟踪、观察。切换键鼠、手柄和触控时检查是否出现持续开火或推进；切后台再返回复查。站内用左摇杆移动，靠近目标后点「交互」。
2. 比较性能时每轮重新进入，保持默认镜头及相同数据开关状态，点「短测 15 秒」后不操作。预热 3 秒、采样 12 秒；采样完成时按钮显示平均 FPS，点同一按钮可再次采样。离场或失焦会标记中断。每次单独写入 `user://showcase_results/`，不依赖会被覆盖的 `space_showcase.log`。
3. 同机同版本独立启动三次，记录构建提交、电量、低电量模式、发热和屏幕刷新率。以三轮完整记录的中位数比较。JSON 包含墙钟帧率、P95/P99/最大帧时、起止镜头与战场快照。手动测试没有桌面正式协议的绘制有效性检查，受系统刷新率和垂直同步影响，单独报告。

## 在 Mac 回收

保持 iPad 解锁、已配对、开发者模式开启。在项目根目录运行：

```sh
xcrun devicectl list devices
bash tools/collect_ipad_showcase.sh '<设备标识>'
```

首参可换成设备 UUID；若改过 Bundle ID，作为第二个参数传入。脚本只复制应用容器的 `Documents/showcase_results` 到新的 `.godot/perf_runs/ipad-*` 目录，保留原始 JSON 并列出结果，不删除设备数据。每次回收包含历史记录，按文件名去重。若无法访问开发容器，可在 Xcode 的 Devices and Simulators 下载应用容器，查看 `AppData/Documents/showcase_results`。卸载或换签名前先回收。

## 从 Mac 发起自动测评

要自动串行运行并回收本批次新增的 JSON，可执行以下命令。它会多次重启应用，运行前先保存进度，期间保持设备解锁。每轮为启动、预热和落盘多留 10 秒，如果设备过慢或被打断，脚本会停止，原始数据仍在设备上。

```sh
python3 tools/testing/run_ipad_showcase.py --device '<设备标识>' keep expand expand keep keep expand long
```

安装新版后，`devicectl` 可用环境变量在独立进程中直接进入评测。每次会终止当前游戏进程，先保存手动游戏进度。正常桌面启动没有这些变量，仍显示主页。

```sh
xcrun devicectl device process launch --device '<设备标识>' --terminate-existing \
  --environment-variables '{"SHOWCASE_RUN":"expand","AUTOMATED_TEST_MUTE_AUDIO":"1"}' \
  com.hultuntao.thelostvoyager.ipad
```

| `SHOWCASE_RUN` | 用途 |
|---|---|
| `keep` | 旧版固定比例对照，3 秒预热 + 12 秒采样 |
| `expand` | 使用移动端默认视口，3 秒预热 + 12 秒采样 |
| `long` | 使用移动端默认视口，10 秒预热 + 170 秒采样 |
| `verify` | 首帧绘制后单独写 `Documents/showcase_view.png`，仅包含应用视口，不做性能采样 |

固定随机种子 20261223，保留场景默认 HUD 和战斗规则。等待按钮显示保存结果后再重启。iOS Release 控制台可能不输出 GDScript 的 `print`，以 JSON 文件为准。按 `keep / expand / expand / keep / keep / expand` 独立启动，最后单独测 `long`。不要把重复拷贝的旧记录计入新批次。

将同批次完整 JSON 放在一个目录，运行 `python3 tools/testing/ipad_showcase.py 目录`。脚本校验帧数、总时长、百分位、绘制与镜头，写入 `summary.csv`、`seconds.csv` 和 `buckets.csv`。帧时是连续 `_process` 调用间的墙钟间隔，百分位使用最近秩；每秒快照记录舰船、弹体、绘制、处理时间与渲染内存。峰值为每秒采样点中的最大值。15 秒桶按帧开始时间归属，最后不足 15 秒也保留。测量包含每秒抓取快照的开销。`process_ms`、`physics_ms` 为 Godot 监视器读数，不代表 GPU 执行时间。
