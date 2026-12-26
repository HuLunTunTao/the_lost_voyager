# Combat GDExtension

三平台的统一入口、工具链和验收经验见 [构建与测试指南](TESTING.md)。设备配置和单次运行日志不放在公开文档中。

项目使用 Godot 4.8 运行和验收。扩展仍按 `dependency.json` 锁定的 4.7 API 构建，`combat.gdextension` 中的 4.7 表示扩展最低兼容版本。

本模块注册六个原生接口。所有平台都只走这些类；类不存在就是失败，没有脚本兜底。更新脚本后需要同步重建各目标库。iOS arm64 与 Intel Mac（x86_64）的 debug/release 库按 `combat.gdextension` 放在 `bin/`。没有做签名、真机或加载验收。

| 接口 | 职责 | 接入方式 |
|---|---|---|
| `ProjectileSimulation` | 动能弹状态、移动、命中及即时伤害桥接；`build_draw` 直接调用 `core/projectile_draw` | 唯一动能弹状态与绘制数据 |
| `MissileSimulation` | 齐射、追踪、扫线碰撞、近炸、寿命与三帧图集批绘 | `MissileWeapon` 处理锁定及触发，`missile_batch.gd` 接回伤害与特效 |
| `CombatCandidateQuery` | 保留空间桶顺序的数值 ID 索引 | 唯一候选查询 |
| `NpcController` | 完整 NPC 决策，输出 ShipCommand | 唯一 NPC 决策 |
| `CombatHull` | 形状距离、最近表面、射线和外接范围 | `NpcHull` 维护形状缓存，几何计算复用 `combat_support` |
| `LaserParticles` | 激光粒子推进、存活压缩、局部边界及实例缓冲 | `LaserVfxBatch` 负责发射、随机方向、绘制和上传 |

全场最近敌人查询直接读取名册，距离相同时按注册顺序选择。局部查询仍按空间桶顺序返回。弹丸批内只复用标准舰船、炮台的数值碰撞数据及建筑位置，每次命中后清空，候选通过数值筛选后仍走原有命中校验。

动能弹在批内首次需要时通过 `CombatRoster.prepare_candidate_batch()` 准备索引，命中后失效。每颗弹仍按自身行程查询，范围校验在核心索引执行。空间站每三物理帧用同一索引筛选覆盖圈，按 `ship_index` 恢复名册顺序；炮台从这份短名单按实时坐标、阵营和存活状态选择目标。

`NpcController` 在 `setup` 和配置资源 ID 或 `NpcProfile.revision` 变化时读取并验证完整配置。新增配置字段时需要同步维护 setter、原生读取和校验。修改无效时拒绝本次输入，保留上一次有效配置。

## 目录与模块边界

| 位置 | 内容 |
|---|---|
| `core/` | 不依赖 Godot 的候选索引、动能弹状态、绘制计算 |
| `godot/npc/` | NPC 控制、武器策略、转向及内部状态 |
| `godot/shared/` | 共用对象/几何适配（`combat_support.*`）与固定接口名称（`interface_names.*`） |
| `godot/projectile/` | 动能弹模拟和绘制适配 |
| `godot/candidate/` | 共用候选索引的 Godot 接口 |
| `godot/register_types.cpp` | 扩展初始化、类型注册与名称表清理 |
| `tests/` | 纯 C++ 核心测试；场景/接口回归仍在项目 `scripts/test/` |
| 根目录的 Python、SConstruct、JSON 与 `.gdextension` | 构建、依赖、检查及库加载入口 |
| `vendor/`、`build/`、`bin/`、`.cache/`、编译数据库 | 第三方依赖与生成内容，均不提交；`bin/` 同时是引擎加载库的位置 |

源码保持 `core/godot/tests` 分层，Godot 适配层按模块组织。SConstruct 显式枚举源码目录，check.py 递归检查自有源码，新增模块时须同步构建目录清单。

`shared/` 中辅助函数仍保留历史 `npc` 命名空间，供 NPC 与两类弹体共同调用；本轮目录整理不改 C++ 接口语义。Godot 扩展类名、`combat.gdextension` 和 `bin/` 路径保持稳定。

舰船、武器、导航与编队继续使用现有系统。参数来自 NpcProfile、ShipLoadout 和 WeaponLoadout。NPC 决策、动能弹、绘制和候选查询没有脚本实现。制导导弹只使用原生批量模拟。

## 构建

需要 Python 3.9+、SCons 4+。以下 `python3` 指安装了构建依赖的选定解释器。macOS 使用 Apple Clang，Windows 使用 Visual Studio 开发者终端中的 MSVC，Linux 使用 GCC/G++ 或 Clang，iOS 需要 Xcode SDK。

```sh
python3 native/combat/bootstrap.py
python3 native/combat/build.py --label debug platform=macos arch=arm64 target=template_debug compiledb=yes
python3 native/combat/build.py --label release platform=macos arch=arm64 target=template_release
```

Windows 参数为 `platform=windows arch=x86_64`。iOS 真机参数为 `platform=ios arch=arm64 ios_simulator=no`，模拟器设 `ios_simulator=yes`；真机与模拟器产物不能互换。发布构建使用 `target=template_release`。Godot 不会自动编译扩展，打开或导出前需生成对应平台的库。

绑定 commit、目标 API 和格式工具版本锁在 `dependency.json`，构建 profile 裁剪至模块所需的类。统一 C++17、single precision，关闭异常、fast-math 和浮点融合；纯核心禁用 RTTI，绑定层保留 godot-cpp 所需支持。平台、架构、target 与 sanitizer 的对象缓存分开。

库在 `bin/`，加载路径由 `combat.gdextension` 决定。iOS 构建同时生成 combat 与 godot-cpp 两份静态归档，两者均需参与链接；模拟器打包、Xcode 导出、签名和真机运行需单独验收。

库、vendor、对象与生成的编译数据库不提交。`build.py` 将完整命令、日志和墙钟耗时写入 `.godot/perf_runs/cpp_draw/builds/`；耗时包括 SCons 扫描、编译和链接，不含 bootstrap 下载。SCons 不在解释器搜索路径时可传 `--scons-path /path/to/site-packages`。

## 失败契约

战斗计算只走原生类。类缺失时 `push_error` 并以退出码 2 结束；运行中的故障隔离该驾驶员或弹池，留下中性命令或停止模拟，不改走脚本。active backend 在隔离后返回 `disabled`，类尚未创建时返回 `unavailable`。

NPC 入口拒绝不修改命令、配置缓存、时钟或 RNG。晚期拒绝不留下原生写入的部分命令，但已推进的状态、RNG 与脚本回调世界副作用不回滚；不能直接脚本重试。`get_last_error()` 区分 `invalid_input`、`not_ready`、`output_changed`、`output_failure`，成功返回空串。

NPC 热路径的固定属性、方法和类型名称由 `npc::Symbols` 复用 `StringName`。名称表在扩展 SCENE 初始化时创建、终止时显式释放；只供主线程模块内部使用。新增接口直接添加具名字段及其原始名称，不维护平行的枚举/数组下标。属性值、脚本继承链和对象存活仍按原顺序即时读取；不得把名称复用扩成未定义失效规则的世界状态缓存。

候选查询区分 `not_ready`、`invalid_input`、`unsupported_range` 和 `output_failure`；增量更新另区分输入协议错误与 `index_error`。协议外范围直接失败，不扫描脚本网格，也不因此永久禁用索引。非法输入停止本次操作。索引故障隔离原生查询。

## 数据与生命周期

纯核心位于 `core/`，Godot 适配位于 `godot/`，核心测试位于 `tests/`。保持现有数值精度、更新时钟、随机流、候选顺序、即时伤害与死亡可见性。

对象访问在主线程执行。跨帧保存 ObjectID，使用前解析并检查类型、存活及待删除状态；Variant 对象使用 validated 转换，脚本回调后重新解析。临时 Resource/RefCounted 在借用期间保留 Variant/Ref；不持久缓存场景节点裸指针。原生私有状态通过 NpcPilot.native_inspect() 读取。

候选快照使用唯一非零 int64 ID 和交错 int32 格子 x/y。格长为 256，原生查询 cell radius ≤64，按 dy/dx/桶内顺序返回整桶，不额外裁剪距离或阵营。脚本是实体和空间桶的权威所有者，按实际 REMOVE/APPEND 顺序同步变更；C++ 校验整批后提交，拒绝不会产生半更新或幽灵候选。

高频查询可用 `query_into(from, radius, out: Array[int])` 复用调用者输出，返回整数状态：0 成功、1 未初始化、2 非法输入、3 超范围、4 输出不可写或扩容失败。成功覆盖输出（空结果也会清空），拒绝保留原内容；只读数组或其他元素类型不接受。`query()` 保留原 Dictionary/PackedInt64Array 快照接口，旧库仍可使用。CombatRoster 解析对象存活期间若脚本重入查询，会使用独立快照，避免覆盖外层借用的缓冲；候选顺序及即时死亡可见性保持不变。

未查询期间更新日志达到 `max(4096, 4×当前成员数)` 时释放缓存，下次查询从权威桶初始化，不限制实体或命中数量。超出原生 cell radius 的查询直接拒绝。

## 检查

`check.py` 默认只运行静态检查。clang-format/clang-tidy 固定 22.1.7，格式配置在 `.clang-format`；tidy 使用生成的 compile_commands.json，只检查自有源码。

```sh
python3 native/combat/check.py --checks static
python3 native/combat/check.py --checks core --device-label test-device
python3 native/combat/check.py --checks core --sanitizers --device-label test-device
python3 native/combat/check.py --checks godot window --device-label test-device --godot /path/to/godot
```

工具不在 PATH 时用 `--clang-format`、`--clang-tidy` 或 `--compiler` 指定。`--checks build` 使用当前 Python 调用构建器，`--build-target` 选择 target。工具缺失为 UNAVAILABLE，总状态 INCOMPLETE 并非零退出；保留告警为 PASS_WITH_FINDINGS。结果 manifest 记录设备、源码/库 SHA、命令、耗时、退出码和诊断。

核心测试在 NDEBUG 下仍执行，并验证故意失败的退出 1。Godot 套件覆盖同输入命令/状态/选槽/RNG 差分、非法边界、对象释放及回调释放、失败隔离、名册、动能弹、三种子护航/编队和严格故障退出。

自动入口使用 deferred_check_runner.gd，在 autoload 初始化后加载测试，避免 Global 提前解析。单项通过 `CPP_DRAW_TEST_SCRIPT=res://scripts/test/<check>.gd` 选择；护航/编队确定性入口传 `NPC_CHECK_SEED=1/2/3` 和 `--fixed-fps 60`。护航按模拟秒计量，清场覆盖护盾和 HP 并检查真实死亡，不放宽距离、挡弹与脱队阈值。`station_guard_navigation_check` 同样按模拟秒计量，单跑不传 `--fixed-fps 60` 时仍按 20/8/14 秒模拟时间判定，不会因帧率更高而提前结束。

扩展 sanitizer 验收需先构建插桩产物，在独立副本将其放到加载清单入口，再传 `--checks godot --sanitizers --asan-runtime /path/to/asan-runtime`。工具不自动交换库，NPC_REQUIRE_SANITIZERS 标记会检查实际插桩能力。macOS 官方宿主还需在导入和运行时预加载对应 ASan runtime；具体设置取决于工具链。仅自有扩展受插桩，不代表宿主和预编译绑定全部被检测。关闭泄漏检测不构成无泄漏证明；sanitizer/debug 数据不能用于正式性能成绩。Windows 的核心 ASan+UBSan 组合及 sanitizer 窗口尚未配置，入口明确标记不可用。

## 性能测量

正式协议见 [性能说明](../../docs/performance/README.md)。脚本与原生在同一设备、同配置下交错运行；使用 template_release，并核实宿主实际加载库的 SHA，不以文件名推断优化级别。窗口失焦或零绘制帧拒绝计分。

测量入口：

```sh
python3 scripts/test/run_cpp_draw_experiments.py --suite checks
python3 scripts/test/run_cpp_draw_experiments.py --suite micro
python3 scripts/test/run_cpp_draw_experiments.py --suite scale
python3 scripts/test/run_cpp_collision_experiments.py --suite checks
python3 scripts/test/run_cpp_collision_experiments.py --suite interface --targets 150,600,2400
python3 scripts/test/run_cpp_collision_experiments.py --suite battle --span short --launch-services
python3 scripts/test/run_cpp_collision_experiments.py --suite npc-battle --span short --launch-services
python3 native/combat/measure_builds.py
```

窗口驱动目前面向 macOS；`--launch-services` 适用于碰撞/NPC 驱动，经 LaunchServices 启动并传递环境变量。其他平台需使用对应窗口启动方式。候选 A/B 固定绘制后端，NPC A/B 固定绘制和候选后端，仅切换待测模块。

微测包含跨语言传参、结果回传及索引维护。细分探针只用于归因，不能替代正式战场成绩；探针本身有开销。

## 应用与自动检查退出

RuntimeCleanup.cleanup_tree 取消预热、关闭池和音频创建入口，释放脱树爆炸实例及缓存，然后按帧尾删除场景。等待音频播放对象弱引用失效，最多 2 秒；超时按失败处理。窗口关闭由 SceneManager.request_quit 接入，普通换场景不调用应用级 shutdown。

SceneTree 自动检查继承 automated_check_tree.gd，通过 finish_check(code) 结束，结束前断开持续采样回调。strict native 故障保持立即退出 2。Agent 启动测试时传 AUTOMATED_TEST_MUTE_AUDIO=1，只静音 Master，不改变音频驱动；编辑器/F6 不传此标记时仍有声音。

正常用例必须同时满足业务成功标记、runtime_cleanup: OK 和无 ObjectDB/资源/RID 残留，单数及复数诊断均计入。故意失败用例单独验收预期退出码，不将退出 0 等同于成功。窗口验收验证左右瞄准，并持续检查失焦及最小化；必须在实际交互桌面运行，不能仅凭启动时的 focus 标记判断前台状态。

Agent 的设备选择、SSH 地址、解释器路径、独立副本位置和验收证据由根 AGENTS.md 及 AGENTS/remote_testing.md 管理，不在本文件维护。


## 动能弹

`ProjectileSimulation` 持有唯一弹体状态，接管寿命、分段移动、候选筛选、几何命中、即时伤害桥接与交换回收，并直接从同一状态构建绘制输出。`ProjectilePool` 保留发射和统计，并把原生实例数与包围盒提交给 MultiMesh。联机时权威端把这份状态快照发给 Join，Join 写入自己的原生弹池后只提交绘制，不在本地再结算命中。类缺失时退出 2。运行故障隔离后停止模拟与绘制，不把同一半帧交给脚本。索引准备失败返回 -1。节点和目标跨回调通过 ObjectID 重新解析。

检查用 kinetic_state 返回数值副本。set_kinetic_lifetime 和 clear_kinetic 是明确修改入口。发射参数包提供位置、方向、阵营、伤害、颜色、速度、发射者句柄与寿命。模拟不因绘制容量截断弹体数量。

## 制导导弹

巡洋舰 W 按住瞄准，松开锁敌，再点按发射六枚。锁定后按住至少 0.16 秒重新瞄准。NPC 用当前目标位置对准，发射时同样检查机头射线。单次齐射消耗一组弹药。

每个战场首次发射时创建一个 MissileSimulation，物理帧按发射顺序推进。相邻同目标导弹复用目标位置，引爆后立即失效。目标消失后沿原方向飞到碰撞或寿命结束。爆炸通过战场名册查询附近目标，由权威端按阵营过滤并调用 CombatDamage。三帧图集各用一个 MultiMesh，空闲时停掉物理处理。

混战 benchmark 的 summary.json 中，missile_motion 记录采样段发射枚数 launched、引爆枚数 detonated、在飞峰值 peak 及存储容量 capacity。预热期发射的弹体可能在采样期引爆。

隔离飞行成本可运行 `AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/missile_step_benchmark.gd godot --headless -s res://scripts/test/deferred_check_runner.gd`。测试按 60 Hz 步长推进，分别统计 0、18、36、144 枚导弹的单步耗时，不包含命中结算与 GPU 渲染。