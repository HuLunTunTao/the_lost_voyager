# 游戏音频

从主页「开发者功能」进入二级入口，再打开音频实验室，或按 F6 直接打开 `scene/developer/audio_lab.tscn`。初始不播放循环音。先试持续推进和快速点按，再拖动左右位置比较远近，最后试旧版对照、高速掠过、200 架编队。编队只模拟音频登记和筛选，不执行战斗逻辑。右侧可以叠加试听武器、爆炸、界面音和配乐。移动位置也影响右侧的世界音效。超过该事件可听距离时请将位置归零。Esc 返回开发者功能页。

## 星门

实验室的「星门」一行可单独试听六个事件。展开会启动循环，收起会淡出循环。点「能量场」可单独开关，左右位置调节距离和方位，推力滑杆模拟门内激活程度。就绪、穿越和抵达始终以玩家为中心。

实景由 GravityWellGround 读取门面进度和实际跃迁许可。NPC 也可以唤醒星门，只有玩家进入可跃迁范围才播放就绪提示。能量场随距离衰减，在 1450 世界单位外静音。跃迁请求成功后，AudioManager 保持穿越声，穿越结束且目标场景已就绪才播放抵达声。出站和读档不触发穿越。六个事件均走 Environment → SFX。拒绝跃迁沿用界面错误提示。

## 生命周期和混音

- `AudioManager` 在第一个 Autoload 进入场景树时读取本机设置。`AUTOMATED_TEST_MUTE_AUDIO=1` 或非空 `SHOWCASE_RUN` 会先静音 Master。直接运行文件名以 `_benchmark.gd`、`_bench.gd` 结尾的脚本也会静音。自动化启动器仍应显式传入该环境变量，不修改系统音量，不禁用真实驱动。设置页只写音量与子总线的静音状态。
- Music 下分 BGM 和 Stinger。SFX 下分 Engine、Weapon、Impact、Explosion、Environment 和 UI。因此界面音量会再乘以游戏音效音量。总音量沿用 `user://settings.cfg` 的 audio/master。暂停时世界音效暂停，配乐降至 38%，UI 继续。
- 场景退出时回收世界声源。短音由播放器池承载，爆炸可以比发射者活得久。持续激光跟随武器，在关闭光束时停止。退出程序由 RuntimeCleanup 等待音频播放对象回收。
- 玩家位置取 Ground.get_player_ship()，无玩家时回退到相机。NPC 每 80 ms 筛选一次，桌面端 12 个、移动端 6 个，另保留自机和淡出位置。550～1500 世界单位间混合两个引擎循环。普通引擎 2300 单位外不可闻。

## 接入

- 界面调用 `AudioManager.play_ui(&"reward")`。普通按钮会自动接入，在入树前设置元数据 `silent = true` 可关闭默认反馈。
- 战场调用 `JetAudio.event(&"burst", global_position)`。事件名、总线、增益、距离、间隔与变体见 `scripts/audio/sound_bank.gd`。高频音效使用独立随机数。ShipLoadout.engine_pitch 控制机型音高，WeaponLoadout.shot_sound 可覆盖普通发射音，激光和导弹走专用事件。
- 使用 `AudioManager.music.select(&"boss", 0.8)` 以秒为单位设置过渡，空名称淡出。同曲持续播放。普通 Ground 依据本机开火和受击积累强度，脱战 8 秒后回到巡航。五波挑战由 RecruitmentGround 控制普通战、激战、首领、强化间奏和胜负。增加自管音乐的场景时同步修改 AudioManager._scene_changed 的分配规则。
- 在 code 目录执行 `mlpython3119 tools/render_audio.py` 可重建本批原创素材，会覆盖同名 OGG。依赖 NumPy、SciPy 和提供 libvorbis 的 ffmpeg。保留 .import 中的循环参数。素材来源见 [索引](../asset_sources.md)。

## 回归

使用项目的 deferred_check_runner.gd 和隔离用户目录运行 audio_lab_check、external_ui_check、recruitment_run_check、ship_brake_check、三类武器检查、runtime_cleanup_check 和 application_quit_check。音量和播放状态检查可以在 Master 静音时运行。听感与设备扬声器效果需另外手动试听。
