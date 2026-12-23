# iPad 手动混战短测

## 构建准备

使用 Godot 4.8 与匹配的 `ios.zip`，在项目根目录用装有 SCons 的 Python 构建真机库：

```sh
python3 native/combat/build.py --label ipad_release platform=ios arch=arm64 ios_simulator=no target=template_release
mkdir -p build/ipad
```

Godot 导出预设选 `iPad`，在本机填写 Apple Team ID，关闭“带调试导出”，仅导出 Xcode 工程。预设使用独立的 `com.hultuntao.thelostvoyager.ipad`，如签名需要可调整。用 Xcode 选择实际开发团队和真机，确认链接 `libcombat` 与 `libgodot-cpp` 两份 arm64 发布归档。用开发签名运行 Release 配置，方便访问应用数据容器。不要提交团队凭据或构建产物。

## 操作与采样

1. 横屏打开「性能评测：三阵营混战」。单指拖动平移、双指缩放、轻点舰船或炮塔跟踪，点「接管」操作。左摇杆瞄准，右侧推进、刹车和 QWER 支持多指。依次点「返回」退回跟踪、观察。切换键鼠、手柄和触控时检查是否出现持续开火或推进；切后台再返回复查。站内用左摇杆移动，靠近目标后点「交互」。
2. 比较性能时每轮重新进入，保持默认镜头及相同数据开关状态，点「短测 15 秒」后不操作。预热 3 秒、采样 12 秒；采样完成时按钮显示平均 FPS，点同一按钮可再次采样。离场或失焦会标记中断。每次单独写入 `user://showcase_results/`，不依赖会被覆盖的 `space_showcase.log`。
3. 同机同版本独立启动三次，记录构建提交、电量、低电量模式、发热和屏幕刷新率。以三轮完整记录的中位数比较。JSON 包含墙钟帧率、P95/P99/最大帧时、起止镜头与战场快照。手动测试没有桌面正式协议的绘制有效性检查，受系统刷新率和垂直同步影响，单独报告。

## 在 Mac 回收

保持 iPad 解锁、已配对、开发者模式开启。在项目根目录运行：

```sh
xcrun devicectl list devices
bash tools/collect_ipad_showcase.sh 'hltt tablet'
```

首参可换成设备 UUID；若改过 Bundle ID，作为第二个参数传入。脚本只复制应用容器的 `Documents/showcase_results` 到新的 `.godot/perf_runs/ipad-*` 目录，保留原始 JSON 并列出结果，不删除设备数据。每次回收包含历史记录，按文件名去重。若无法访问开发容器，可在 Xcode 的 Devices and Simulators 下载应用容器，查看 `AppData/Documents/showcase_results`。卸载或换签名前先回收。
