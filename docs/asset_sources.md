# 素材索引

路径相对 [resource/](../resource/)。用途随场景调整。仅有提交号的旧素材可追溯到入库记录，原作者与许可未记录。

## 启动插画

- [hangar_sunset.png](../resource/ui/hangar_sunset.png)：两名角色坐在机库内，望向飞机与窗外的星球。用于 Godot 静态启动图和首次进入主菜单前的加载页。
- 项目作者确认使用 OpenAI ChatGPT ImageGen 生成。2026-12-23 提供的 JPEG（1344 × 756）经 ImageMagick 转为 PNG，保留原尺寸和构图。生成工具以作者确认为准，原始文件名不作为判断依据。
- 原 JPEG SHA-256：`f4afde5ed0e8676a26b6121bf60358cfe2a8610459682fdaaf510d2958e0391a`。

## 星门与空间站

2026-12-18 使用 OpenAI imagegen，参考原有空间站与星门素材重绘；保留透明背景。旧版及其他风格素材已移至项目外备份目录。

| 文件 | 描述 | 用途 | 来源 |
|---|---|---|---|
| [gate_tripod.png](../resource/sprite/jump_gate/gate_tripod.png) | 三节点双轨环 | 在用 · 重力井跃迁门 | OpenAI imagegen 重绘 |
| [station_qiming_port.png](../resource/sprite/station/station_qiming_port.png) | 启明港专用空间站，透明背景 | 在用 · 启明港 | OpenAI ChatGPT ImageGen，项目作者确认 |
| [station_twin_tower.png](../resource/sprite/station/station_twin_tower.png) | 双塔站体 | 在用 · 空间站主体 | OpenAI imagegen 重绘 |
| [gate_cross.png](../resource/sprite/jump_gate/gate_cross.png) | 四向锚点，中央留有圆形传送区 | 备选 · 星门 | OpenAI imagegen，参考重绘版星门 |
| [gate_hexagon.png](../resource/sprite/jump_gate/gate_hexagon.png) | 六边外框，中央留有圆形传送区 | 在用 · 琥珀炉 | OpenAI imagegen，参考重绘版星门 |
| [gate_crescent.png](../resource/sprite/jump_gate/gate_crescent.png) | 双侧弯月，中央留有圆形传送区 | 在用 · 双潮湾 | OpenAI imagegen，参考重绘版星门 |
| [gate_square.png](../resource/sprite/jump_gate/gate_square.png) | 方形框架，中央留有圆形传送区 | 备选 · 星门 | OpenAI imagegen，参考重绘版星门 |
| [gate_trident.png](../resource/sprite/jump_gate/gate_trident.png) | 细长三翼，中央留有圆形传送区 | 备选 · 星门 | OpenAI imagegen，参考重绘版星门 |
| [station_cross.png](../resource/sprite/station/station_cross.png) | 四向停靠臂 | 在用 · 双潮湾 | OpenAI imagegen，参考重绘版空间站 |
| [station_spine.png](../resource/sprite/station/station_spine.png) | 长轴模块站 | 备选 · 空间站 | OpenAI imagegen，参考重绘版空间站 |
| [station_hexagon.png](../resource/sprite/station/station_hexagon.png) | 六边形堡垒站 | 备选 · 空间站 | OpenAI imagegen，参考重绘版空间站 |
| [station_dockyard.png](../resource/sprite/station/station_dockyard.png) | 不对称工业站 | 备选 · 空间站 | OpenAI imagegen，参考重绘版空间站 |
| [station_trident.png](../resource/sprite/station/station_trident.png) | 三翼指挥站 | 在用 · 琥珀炉 | OpenAI imagegen，参考重绘版空间站 |
| `sprite/station/station_turret.png` | 独立炮塔 | 站体挂点 | OpenAI ChatGPT ImageGen，项目作者确认，2026-09-05 |

项目作者确认所有空间站和炮塔均使用 OpenAI ChatGPT ImageGen 生成。涉及参考图的重绘素材仍需核对参考图的使用权。

### 星门能量面着色器

2026-12-27 为星门门洞加入能量面（`GatePortal`）。候选着色器来自 godotshaders.com，按决定保留 4 种样式（第 3 个候选 Portals 与旧版自绘 CLASSIC 已移除），许可与作者见 [THIRDPARTY.md](../THIRDPARTY.md)。

| 文件 | 描述 | 用途 | 来源 |
|---|---|---|---|
| [gate_portal_swirling.gdshader](../resource/shader/fx/gate/gate_portal_swirling.gdshader) | 程序化螺旋臂 + 能量云 + 火花，原生 `appear` 开合闪光 | 在用 · 样式 `SWIRLING` | pixeldreamerstudio，MIT |
| [gate_portal_swirl.gdshader](../resource/shader/fx/gate/gate_portal_swirl.gdshader) | 极坐标噪声旋涡 + 发光边，轻量 | 在用 · 样式 `SWIRL` | quangtran，CC0 |
| [gate_portal_texture_vortex.gdshader](../resource/shader/fx/gate/gate_portal_texture_vortex.gdshader) | 星云贴图扭转 + 呼吸 + 滚动 | 在用 · 样式 `TEXTURE_VORTEX` | Stinkysunstep，MIT |
| [gate_portal_wormhole.gdshader](../resource/shader/fx/gate/gate_portal_wormhole.gdshader) | 事件视界亮环 + 湍流 + 星点，原生 `activity` | 在用 · 默认样式 `WORMHOLE` | hoxsec，CC0 |
| `sprite/jump_gate/portal_noise.png` | 512×512 灰度无缝周期 FBM 噪声 | `SWIRL` 的 `portal_noise_texture` | `tools/generate_portal_noise.py` 生成 |
| `sprite/jump_gate/portal_cloud.png` | 512×512 无缝星云贴图（蓝紫 → 青白） | `TEXTURE_VORTEX` 的 `portal_texture` | `tools/generate_portal_noise.py` 生成 |

各样式对应材质模板在 `resource/shader/fx/gate/gate_portal_*_material.tres`；预览/录屏场景为 `scene/test/gate_portal_preview.tscn`。4 个着色器均追加了项目自写的像素风格化辅助函数与 `pixel_grid` / `color_levels` uniform（按像素块中心采样并可选量化颜色）。

统一配置由 [gate_portal_profile.gd](../scripts/entity/world/gate_portal_profile.gd)（`GatePortalProfile`）封装：样式、四色调色板、`flow_scale` / `energy_scale` / `twist_scale` / `activity_boost` 效果倍率与像素风格化（默认 64 块、不量化颜色）。各星门在 `resource/portal_profiles/<well_id>.tres` 配置不同颜色与效果，并在 `scene/world/wells/<well_id>.tscn` 的 `MainGate` 上绑定；`default.tres` 为未覆盖时的默认配置。

## 角色、舰船与特效

| 文件 | 描述与用途 | 来源 |
|---|---|---|
| `sprite/rpg/station_girl_sheet.png` | 4×4 行走图，站内角色与对话头像 | 项目作者使用 [KsanaDock](https://www.ksanadock.ai/zh) 创作，商用和源文件分发授权待核实（`0c21254`） |
| `sprite/ship/small/ship_01.png` 至 `ship_16.png` | 小型飞船，64×64 透明 PNG，机头朝上。16 号为短机鼻、无翼面白条的变体 | OpenAI imagegen 独立生成，未使用旧战机作参考，2026-12-23 |
| `sprite/ship/small/ship_20.png` | 默认小型飞船，64×64 透明 PNG，机头朝上 | OpenAI imagegen，2026-12-25 |
| `sprite/ship/small/ship_20_paint.png` | 20 号阵营涂装 | 提取自 20 号蓝色区域 |
| `sprite/ship/small/ship_20_exhaust.png` | 20 号旧版整组尾焰，4 帧，每帧 24×26 | 使用项目独立尾焰拼接 |
| `sprite/ship/small/ship_13_paint.png` | 13 号机翼灰度涂装，按阵营着色 | 从 13 号蓝色区域提取 |
| `sprite/ship/small/exhaust.png` | 20 号主推、侧推和姿态喷口共用的 4 帧尾焰，单帧 12×24 | 项目程序绘制 |
| `sprite/plane/{blue_plane,red_plane}.png`、`img/plane.png` | 已停用，禁止用于生成 AI 衍生素材 | 旧战机，蓝红图入库于 `8b546a1` |
| `sprite/plane/Spaceship_Asset.png` | 飞船图集，旧版备选 | Guardian，[Black/Yellow Spaceship Asset](https://guardian5.itch.io/spaceship-asset)，游戏内可商用，禁止作为素材单独分发（`94b3c29`） |
| `sprite/ship/klaed/battlecruiser_{base,engine}.png` | 巡洋舰船体与引擎动画 | Foozle，[Void - Fleet Pack 1 - Kla'ed](https://foozlecc.itch.io/void-fleet-pack-1)，CC0 1.0，项目作者确认（`501c918`） |
| `sprite/weapon/klaed_torpedo.png` | 鱼雷弹体贴图，备选 | `e7746a5` |
| `sprite/vfx/explosion/256/explosion_v01…03.png` | 三组爆炸序列帧 | [项目粒子烘焙](../scripts/tools/explosion_sprite_bake.gd)，`b294ae9` |
| [laser_beam/](../scene/vfx/laser_beam/) | 激光束与光斑 | [GDQuest Harvester](https://github.com/gdquest-demos/godot-2d-space-game)，脚本与场景 MIT，`ion_spark.svg` 为项目独立绘制，见[许可](../THIRDPARTY.md) |

## 界面与声音

| 文件 | 描述与用途 | 来源 |
|---|---|---|
| `ui/tablet/{horizon,footer}.png` | 平板侧栏与页底 | 用户提供 `orbit-poster-kit.zip/art/`，2026-12-15 |
| `ui/theme/home_theme.tres` | 开始页与系统菜单的深空蓝按钮、面板、焦点和设置控件主题 | 项目样式资源，2026-12-24 |
| `ui/theme/save_preview_placeholder.svg` | 空槽位与缺失缩略图占位插画 | 项目 SVG 代码绘制，2026-12-24 |
| `font/fusion-pixel-12px-monospaced-zh_hans.ttf` | 简中等宽 12px 像素字，HUD 与界面。字号只用 12 的整数倍；导入关闭抗锯齿、hinting、亚像素和超采样 | [Fusion Pixel Font](https://github.com/TakWolf/fusion-pixel-font) 2026.11.10，OFL-1.1，见 `font/fusion-pixel-OFL.txt` |
| `icon/enemy_arrow.png` | 敌人方向指示 | `508b8f8` |
| `icon/{icon_heart,Missile}.png` | 恢复与攻击强化拾取物 | `fd73f19` |
| `icon/{Honeycomb_Blue,icon_brush}.png` | 蜂巢与画笔图标，备选 | `fd73f19` |
| `sound/jet.ogg`、`sound/shut_down.mp3` | 喷气与停机音效，历史备用 | 项目作者本人录制创作（`b0ed46a`、`df83d68`） |

### 程序合成音乐与音效

2026-12-27，OpenAI Codex（GPT-6，具体版本未记录）编写 [tools/render_audio.py](../tools/render_audio.py)，在本机用 NumPy、SciPy 与 ffmpeg（libvorbis）原创合成。未使用第三方采样。旧 `sound/jet.ogg` 与 `sound/shut_down.mp3` 仅作历史备用。

| 目录 | 描述与用途 | 来源 |
|---|---|---|
| [sound/music/](../resource/sound/music/) | `home`、`orbit`、`battle`、`surge`、`boss`、`victory`、`defeat`，前五首循环，胜负曲单次播放 | OpenAI Codex GPT-6 编写 `tools/render_audio.py`，本机 NumPy / SciPy / ffmpeg 原创合成，无第三方采样 |
| [sound/gate/](../resource/sound/gate/) | 星门展开、收起、就绪、穿越、抵达，以及 8 秒循环能量场 | 同上，见 `gates()` |
| [sound/engine/](../resource/sound/engine/) | `thrust`、`distant` 循环引擎，以及 `start`、`stop`、`pass` | 同上 |
| [sound/weapon/](../resource/sound/weapon/) | `cannon`、`heavy`、`laser`、`missile`、`melee`、`plasma` 各三变体 | 同上 |
| [sound/impact/](../resource/sound/impact/) | `metal`、`shield`、`break`、`hurt` 各三变体 | 同上 |
| [sound/explosion/](../resource/sound/explosion/) | `burst`、`ship` 各三变体 | 同上 |
| [sound/ui/](../resource/sound/ui/) | `tick`、`click`、`back`、`error`、`reward` 界面音效 | 同上 |

## 通用与旧版贴图（img/）

| 文件 | 描述与用途 | 来源 |
|---|---|---|
| `plane.png`、`blocks.png`、`star_bg_8x8.png` | 战机帧、方块与星空瓦片 | `df83d68` |
| `puff.png`、`puff_smooth.png`、`sparkle.png` | 烟雾、尾迹与火花粒子 | `df83d68` |
| `blue bullet sprite sheet .png`、`blue_bullet_frame0.png` | 蓝色弹体帧表与单帧 | `1863989`、`408736d` |
| `fuel.jpg`、`new_fuel.png` | 旧版与现用燃料道具 | `396c0fa`、`c25f7cf` |
| `rock_big.png`、`button_empty.png` | 岩石障碍与空白按钮 | `dafbf9c` |

## 外部着色器改编

- `shader/space/space_background.gdshader` 星云部分源自 flytrap 的 [2d Nebula Shader](https://godotshaders.com/shader/2d-nebula-shader/)，代码 [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/)，噪声由引擎生成，见 [THIRDPARTY.md](../THIRDPARTY.md)，2026-12-17。
- `shader/space/` 的 [planet.gdshader](https://godotshaders.com/shader/animated-pixel-art-planet/) 绘制行星，[star.gdshader](https://godotshaders.com/shader/lava-shader-animated/) 绘制恒星。链接为源码标注的原作。
- `shader/fx/electric_area.gdshader` 电场折射改自 [2D Water Reflection and Distortion](https://godotshaders.com/shader/2dwater-reflection-and-distortion-simulation-shader/)。

## 个人平板插画与图标

2026-12-17 使用用户提供的 `deep-space.zip`，由 GPT-6.3-astra 使用 SVG 代码绘制。十组静态和动态 SVG 源文件保留在 `resource/ui/tablet/sources/`，同包 PNG 位于 `resource/ui/tablet/art/`。游戏保留 PNG 作为编辑器预览，运行时使用 Godot 原生分层动画，未引入包内 JavaScript 运行时。

桌面以轨道、双星、事件视界为可切换背景，保留横幅比例并在上方叠加新绘制的星空与渐隐层。应用图标为本次按几何色块与航天印刷风格绘制的独立 SVG，保存在 `resource/ui/tablet/icons/`。

动态 SVG 的星空、流星、主体、前景与网点按原图层顺序分离，使用 Sharp 离线栅格化、裁剪和打包。图集与原稿坐标、运动组参数位于 `resource/ui/tablet/motion/`。按原作的 CSS 周期实现漂浮、旋转、扫描等动作。星群明暗、轨道虚线速度和部分光流以近似效果呈现。预览卡片仍为静态快照。

### 苏联航空风格平板图标

2026-12-19，OpenAI Codex 参考项目现有平板图标的配色与尺寸，用 SVG 代码绘制了 [35 枚独立图标](../resource/ui/tablet/aviation_icons/)，画布均为 128×128。平板应用、桌面快捷入口、底栏与 HUD 应用通知使用这套图标。状态栏信封和单色通知符号沿用原素材。

| 文件 | 对应功能 |
|---|---|
| [profile.svg](../resource/ui/tablet/aviation_icons/profile.svg) | 个人 |
| [contacts.svg](../resource/ui/tablet/aviation_icons/contacts.svg) | 通讯 |
| [quest.svg](../resource/ui/tablet/aviation_icons/quest.svg) | 待办 |
| [starmap.svg](../resource/ui/tablet/aviation_icons/starmap.svg) | 星图 |
| [refit.svg](../resource/ui/tablet/aviation_icons/refit.svg) | 机库 |
| [codex.svg](../resource/ui/tablet/aviation_icons/codex.svg) | 知识库 |
| [trade.svg](../resource/ui/tablet/aviation_icons/trade.svg) | 交易所 |
| [finance.svg](../resource/ui/tablet/aviation_icons/finance.svg) | 金融 |
| [enterprise.svg](../resource/ui/tablet/aviation_icons/enterprise.svg) | 企业管理 |
| [organization.svg](../resource/ui/tablet/aviation_icons/organization.svg) | 组织管理 |
| [governance.svg](../resource/ui/tablet/aviation_icons/governance.svg) | 区域治理 |
| [social.svg](../resource/ui/tablet/aviation_icons/social.svg) | 星际圈 |
| [intel.svg](../resource/ui/tablet/aviation_icons/intel.svg) | 情报 |
| [radar.svg](../resource/ui/tablet/aviation_icons/radar.svg) | 雷达 |
| [cargo.svg](../resource/ui/tablet/aviation_icons/cargo.svg) | 货舱 |
| [flight_log.svg](../resource/ui/tablet/aviation_icons/flight_log.svg) | 航行日志 |
| [medical.svg](../resource/ui/tablet/aviation_icons/medical.svg) | 医疗 |
| [research.svg](../resource/ui/tablet/aviation_icons/research.svg) | 科研 |
| [diplomacy.svg](../resource/ui/tablet/aviation_icons/diplomacy.svg) | 外交 |
| [bounty.svg](../resource/ui/tablet/aviation_icons/bounty.svg) | 悬赏 |
| [mail.svg](../resource/ui/tablet/aviation_icons/mail.svg) | 收件箱 |
| [fuel.svg](../resource/ui/tablet/aviation_icons/fuel.svg) | 燃料 |
| [distress.svg](../resource/ui/tablet/aviation_icons/distress.svg) | 紧急救援 |
| [settings.svg](../resource/ui/tablet/aviation_icons/settings.svg) | 系统设置 |
| [organization_power.svg](../resource/ui/tablet/aviation_icons/organization_power.svg) | 组织与权力 |
| [military.svg](../resource/ui/tablet/aviation_icons/military.svg) | 军事力量 |
| [covert_ops.svg](../resource/ui/tablet/aviation_icons/covert_ops.svg) | 秘密行动 |
| [appointments.svg](../resource/ui/tablet/aviation_icons/appointments.svg) | 人事任命 |
| [convoy.svg](../resource/ui/tablet/aviation_icons/convoy.svg) | 商队调度 |
| [supply.svg](../resource/ui/tablet/aviation_icons/supply.svg) | 后勤补给 |
| [escort.svg](../resource/ui/tablet/aviation_icons/escort.svg) | 护航 |
| [mining.svg](../resource/ui/tablet/aviation_icons/mining.svg) | 矿业开采 |
| [shipyard.svg](../resource/ui/tablet/aviation_icons/shipyard.svg) | 船坞维修 |
| [home.svg](../resource/ui/tablet/aviation_icons/home.svg) | 主页 |
| [tasks.svg](../resource/ui/tablet/aviation_icons/tasks.svg) | 多任务 |

## The Lost Voyager 游戏图标

暂用 39 号「最后进场」圆角版。Godot 使用 [icon.svg](../icon.svg)，Windows 导出使用由该 SVG 栅格化的 [512×512 PNG](../resource/icon/voyager/final_approach_icon.png)。

2026-12-23，OpenAI Codex（GPT-6，具体版本未记录）参考项目的[双塔空间站](../resource/sprite/station/station_twin_tower.png)绘制 SVG，以双塔、圆舱和进港飞船组成标志。独立许可未记录。

## The Lost Voyager 游戏标志备选

2026-12-19，OpenAI Codex（GPT-6，具体版本未记录）用 SVG 代码原创绘制，沿用平板航空图标的配色。未使用第三方图形，独立许可未记录。每款均为 512×512，透明底标志适合深色标题画面，深色圆角底图标用于启动图标选型。

| 方案 | 图形 | 透明底标志 | 方形图标 |
|---|---|---|---|
| 红移 | 孤舰斜穿红色星体 | [red_shift.svg](../resource/icon/voyager/red_shift.svg) | [red_shift_icon.svg](../resource/icon/voyager/red_shift_icon.svg) |
| 航翼 | 以双翼构成 Voyager 的首字母 V | [winged_v.svg](../resource/icon/voyager/winged_v.svg) | [winged_v_icon.svg](../resource/icon/voyager/winged_v_icon.svg) |
| 引力弹弓 | 绕行星加速的航迹 | [orbital_slingshot.svg](../resource/icon/voyager/orbital_slingshot.svg) | [orbital_slingshot_icon.svg](../resource/icon/voyager/orbital_slingshot_icon.svg) |
| 穿越星门 | 飞船穿过断开的环形星门 | [split_gate.svg](../resource/icon/voyager/split_gate.svg) | [split_gate_icon.svg](../resource/icon/voyager/split_gate_icon.svg) |
| 失航星 | 航迹切开红星，指向远方的导航星 | [lost_star.svg](../resource/icon/voyager/lost_star.svg) | [lost_star_icon.svg](../resource/icon/voyager/lost_star_icon.svg) |
| 越过地平线 | 飞船从弧形地平线上升 | [horizon.svg](../resource/icon/voyager/horizon.svg) | [horizon_icon.svg](../resource/icon/voyager/horizon_icon.svg) |
| 背月 | 飞船从月牙的暗面飞出 | [moon_flight.svg](../resource/icon/voyager/moon_flight.svg) | [moon_flight_icon.svg](../resource/icon/voyager/moon_flight_icon.svg) |
| 远征 | 红白双翼交汇成 V，长翼指向远星 | [vector_v.svg](../resource/icon/voyager/vector_v.svg) | [vector_v_icon.svg](../resource/icon/voyager/vector_v_icon.svg) |
| 日影 | 红日中心留出飞船的剪影 | [umbra.svg](../resource/icon/voyager/umbra.svg) | [umbra_icon.svg](../resource/icon/voyager/umbra_icon.svg) |
| 初讯 | 第一颗人造卫星与四根天线 | [first_signal.svg](../resource/icon/voyager/first_signal.svg) | [first_signal_icon.svg](../resource/icon/voyager/first_signal_icon.svg) |
| 极星 | 水平翼章托起中央导航星 | [polar_wings.svg](../resource/icon/voyager/polar_wings.svg) | [polar_wings_icon.svg](../resource/icon/voyager/polar_wings_icon.svg) |
| 晨轨 | 轨道站外升起的半轮红日 | [orbital_dawn.svg](../resource/icon/voyager/orbital_dawn.svg) | [orbital_dawn_icon.svg](../resource/icon/voyager/orbital_dawn_icon.svg) |
| 长航 | 三道尾迹逐渐汇入后掠翼 | [long_range.svg](../resource/icon/voyager/long_range.svg) | [long_range_icon.svg](../resource/icon/voyager/long_range_icon.svg) |
| 中继 | 两座相向的天线与红色信标 | [relay.svg](../resource/icon/voyager/relay.svg) | [relay_icon.svg](../resource/icon/voyager/relay_icon.svg) |
| 航标 | Lost 与 Voyager 的首字母连成航标 | [voyager_lv.svg](../resource/icon/voyager/voyager_lv.svg) | [voyager_lv_icon.svg](../resource/icon/voyager/voyager_lv_icon.svg) |
| 彗尾 | 红星拖着三条弧形航迹飞离母星 | [red_comet.svg](../resource/icon/voyager/red_comet.svg) | [red_comet_icon.svg](../resource/icon/voyager/red_comet_icon.svg) |
| 前哨 | 十字空间站与两侧太阳翼 | [outpost.svg](../resource/icon/voyager/outpost.svg) | [outpost_icon.svg](../resource/icon/voyager/outpost_icon.svg) |
| 归航 | 远星下的飞船掠过行星弧面 | [planetfall.svg](../resource/icon/voyager/planetfall.svg) | [planetfall_icon.svg](../resource/icon/voyager/planetfall_icon.svg) |
