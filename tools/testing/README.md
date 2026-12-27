# RPG 自动测试：macOS 热反馈、窗口验收和发布门禁

**本项目优先支持 macOS，正式验收在 Mac mini 的独立测试工作树执行。** 需要 Python 3.11+、Git、与项目版本相符的 Godot（目前 4.8），以及此源码已有的 macOS arm64 debug 原生运行库。运行库按 [原项目说明](../../native/combat/README.md) 准备；本工具不安装依赖、不重新构建、不触碰日常存档。

Linux 仍可使用同一工具运行 headless 门禁，但不再作为 macOS 发布依据。运行器在 macOS 同时隔离 XDG 和 `HOME`，因为 Godot 的 macOS 用户目录位于 `Library/Application Support`；Linux 仅隔离 XDG。

## 不启动主游戏的民用回归

有 Python 3.11+、Git 和 Godot 4.8 的 Linux/macOS 可直接运行：

    python3 tools/testing/civil_baseline.py --jobs 2
    python3 tools/testing/civil_baseline.py --jobs 1 --gut-archive /path/to/pinned-gut.zip
    python3 tools/testing/civil_baseline.py --include-sandbox --jobs 2 --output /tmp/voyager-civil-new-run

默认 8 项：原有 GUT、民用供给回放、时钟、通知 HUD、目录依赖、静态架构、Python 架构和调度测试。另有 10 项可选检查：V1/V2 沙盘验证、V1 账务审计与参数扫描、V2 作者数据与网络分析，以及 V3 工资驱动的消费、逐笔有偿账务审计、跨方案比较和同品连续补货。调度器不重写测试逻辑；新加入当前 GUT 或 Python 套件的测试自动纳入。GUT 仍校验固定版本的上游归档与关键用例。离线时提供相同的归档。

`--jobs 1..4` 限制同时运行的**套件命令数**，不是 Godot 进程或操作系统线程数；部分沙盘套件自身也有并行。输出使用新的仓库外目录，路径在启动时打印。每项的日志、命令、耗时、退出码、日志与入口文件摘要都保留在 `report.json`；另附 GUT JUnit。非零退出、超时、标记缺失/重复、少跑或替换单测，都不能得到通过结果。默认要求开跑前工作树干净，结束时再次核对提交和状态；不要在运行期间切换分支或编辑源码。开发中可加 `--allow-dirty` 获取反馈，但报告始终标识 `frozen: false`，不能只凭提交号复现。

这是民用反馈入口，不加载整游戏、不读取玩家存档；不会尝试安装或构建运行库。未运行的发布门禁、历史迁移和真实窗口不算通过，本节不可替代下方的冷门禁。

## 日常改动：一次准备，重复针对性检查

    python3 tools/testing/run_rpg.py prepare
    python3 tools/testing/run_rpg.py warm --scope smoke
    python3 tools/testing/run_rpg.py warm --case funds,tablet --jobs 2
    python3 tools/testing/run_rpg.py warm --case person_identity,person_identity_guards
    python3 tools/testing/run_rpg.py list
    python3 tools/testing/run_rpg.py hint --from HEAD

- **prepare** 复用已有的编辑器导入；已有缓存时只增量工作。随后只用 **warm**，不再打开编辑器。引擎、原生库／源码、脚本类名与继承头、新增或删除脚本，以及场景、资源和配置变化会让准备标记失效，需要再执行一次 **prepare**。普通热跑不宣布生成目录是最新；需要时用 **prepare --check-catalog** 或 **warm --scope world** 做真实目录验证。不要同时用别的编辑器进程写这个测试工作树的导入缓存。
- **smoke** 是资金、平板、民用生产、知识库索引、企业 UI、税务六组。还可选 **economy / ui / story / world** 或用固定组名逐项选择；**hint** 只给建议，不替代发布验收，不自动过滤发布门禁。带历史档案的场景显式传 **--fixtures**。
- 同次运行的独立组有完全独立的用户目录，写档／续档的流水线按顺序共用其组自己的桌面数据；运行前不会读日常存档。出现前置失败时后续依赖项记为阻塞，不当作通过。短组默认两个工作者，并受主机 CPU 配额限制。热跑仍沿用原调度，重型组固定串行；发布门禁单独采用下述策略。没有隐式时间倍速或固定帧率。别把原先的计时器微实验当作游戏流程的加速证明。
- 每次创建新的报告目录，终端只显示组结果和用时，**summary.json** 保留每一步的真实计数、日志路径、实测时间、夹具摘要和失败原因。没有报断言数的既有 MVP 和空间网络检查只认各自原始成功标记，不编造计数；经济检查单独输出实际断言数，不把试航数当作断言。

## 发布：冻结源码并完整运行

    python3 tools/testing/run_rpg.py gate --commit HEAD --fixtures /absolute/path/to/fixtures

**gate** 只从指定提交创建新工程副本，绝不把当前未提交文件当发布候选；日志记录完整提交与代码树、Godot 版本、原生制品摘要。首次冷导入和实际目录校验后，运行固定清单中的全部短用例阶段、快进专项、公共交货专项、长期分区以及历史存档兼容矩阵。没有只测若干组、用 warm 结果替代冷门禁或按改动跳过整门禁的选项。

发布门禁在冷导入和目录校验完成后，先按原 `--jobs` 预算给出短组反馈，再用同一并发预算运行四个固定企业长分区和一个固定政府长分区；两批不会重叠。民用长分区按同一版 Mac 基线的已测耗时由长到短提交：政府、企业 47、9、131、固定种子；该优先级不代表并行实测。历史存档、完整世界目录夹具和未列入许可范围的重型组各自独占。组内写盘／续盘顺序和隔离目录不变，`summary.json` 保留旧的确定组顺序，不随完成时间重排。用 `--jobs 1` 可按单工作者对照。并发调度本身不保证 Mac 实际提速，需在同一台主机、相同提交与夹具上复测。

原生运行库必须与冻结提交的原生输入一致；原生源码变化后应为所测提交重新构建，再执行门禁。摘要只记录输入与制品，不证明二进制的构建来历。历史夹具复制到每次运行的隔离目录，源文件不写回。

夹具目录用 **list** 查所需组或按下表备齐。应使用历史版本可执行文件实际写出的游戏档，而不是改现有档头假装历史版本；文件头只用于核对预期版本，不是历史来源证明。解包到专用临时目录并保留供应记录与摘要，**不要放自己的日常存档**。缺文件、版本不符或执行中改动复制件，门禁失败而不是悄悄跳过。

| 夹具用途 | 文件 |
|---|---|
| 历史场景（v5 已有旧船占岗） | fixture-v1.sav 至 fixture-v9.sav |
| v5 无旧船占岗 | fixture-v5-unoccupied.sav |
| v10 已在建／已交付物流 | fixture-v10-in-build.sav、fixture-v10-fulfilled.sav |
| v11 在途／已交付 | fixture-v11-held.sav、fixture-v11-delivered.sav |
| v14 原私有批次 | fixture-v14-forge-processing.sav、fixture-v14-forge-two-sales.sav |
| 特意拒绝的原 v15 草案 | fixture-v15-reject.sav |
| 原版人物、关系和任务续档 | fixture-v16-person-prior.sav |

## macOS 真实窗口：macOS 发布必需

    python3 tools/testing/run_rpg.py window --commit HEAD \
        --size 2200x1200 --size 1280x720 \
        --screenshots /absolute/path/to/window-shots

**window** 冻结同一提交，准备冷导入，通过 LaunchServices 启动真实 Godot 窗口。每个尺寸运行 `rpg_macos_window_check.gd`：

- 打开平板首页、治理、企业资产、证券和资金页面；
- 实际发送鼠标、键盘和手柄输入，验证点击、确认与返回；
- 每个代表页面保存 PNG，并核对像素尺寸和实际显示后端；
- 扫描可见界面文字中的像素字体缺字；
- 使用独立 `HOME` 和用户目录，不读写日常存档；
- 必须取得前台焦点后才发送输入；
- `summary.json` 记录坐标尺寸、前台焦点、已连接手柄、截图路径、断言数和失败原因；手柄列表为空时只代表合成事件验收，不代表真实硬件验收。

headless 门禁不替代该项。发布候选需要 **gate** 与 **window** 均通过。

## macOS 导出包

项目提供 `macOS` arm64 导出预设。arm64 导出要求启用 ETC2 ASTC 导入，且必须放入与提交原生输入相符的 release 扩展库：

    /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . \
        --export-release macOS /absolute/path/to/TheLostVoyager.app
    codesign --force --sign - --deep /absolute/path/to/TheLostVoyager.app
    codesign --verify --deep --strict /absolute/path/to/TheLostVoyager.app

这里的临时签名只保证本机包可验证和启动。对外分发仍需开发者身份、正式签名和公证；没有身份时不得把临时签名产物标成发行包。

导出后的本地冒烟应使用独立 `HOME`，避免读写开发版用户目录：

    HOME=/absolute/path/to/clean-home TMPDIR=/absolute/path/to/tmp \
        /absolute/path/to/TheLostVoyager.app/Contents/MacOS/<exported-binary> \
        --quit-after 600 --log-file /absolute/path/to/export.log

日志应出现 Godot 与 macOS Metal/Compatibility 初始化，且没有脚本、原生库或资源错误。

可选的 [原生与项目双层快进](FAST_FORWARD.md) 提供原速／加速对照和独立读档、以及驻港 F10 操作；不更改发布门禁的正常帧速。门禁另在通常速度下运行快进专项（推进、独立读档）。

### 时钟与通知回归

有现成游戏测试环境时，执行 `python3 tools/testing/run_rpg.py warm --case game_clock`；发布门禁也会执行同组。
只验证民用时钟、回执与跨周期通知时，在仓库根目录执行：

    python3 tools/testing/run_notice_clock_isolated.py

这个入口只需 Godot 4.8 和 Python 3，不会导入游戏工程或读取原生扩展。它在临时工程执行与门禁相同的断言，
使用真实世界时钟、通知库及世界时钟回调，经济等外层服务用民用测试替身；不能替代完整游戏门禁。


公共交货的单独热跑：`python3 tools/testing/run_rpg.py warm --case parts_delivery_intent`。同一组验证已托管订单竞争、真成交及独立续档；对照普通交易，不会借公共托管结算现货。

## 存档槽位目录

游戏存档分布在 `user://voyager_rpg_saves/`：3 个自动档（`auto_01` ~ `auto_03`，到站、离港、任务完成、救援和返回标题前写入，按序号轮换）、15 个手动档（`manual_01` ~ `manual_15`）。每个槽位由主体 `.sav`、上个有效版本 `.sav.bak`、列表信息 `.json` 和预览图 `.png` 组成；旧版单文件存档仍是 `user://voyager_rpg_v1.sav`，只读不覆盖；音量与全屏设置在 `user://settings.cfg`。

街机模式历史排名与留言保存在 `user://arcade_leaderboard.json`（附 `.bak` 备份）。

`save_slot_catalog`、`external_ui`、`rpg_camera_zoom`、`arcade_leaderboard_check` 与 `recruitment_run_check` 会清空或改写这些文件。运行器只在隔离 `HOME` 下置 `VOYAGER_TEST_USER_DIR_ISOLATED=1`，缺少该变量时这些检查直接失败而不去动日常存档；不要在编辑器里直接 F6 跑它们。

## 门禁契约 v1

| 层级 | 入口 | 通过意味着 |
|---|---|---|
| 隔离快检 | `python3 tools/testing/gut/run.py`、`python3 tools/testing/test_run_rpg.py` | 固定版本 GUT 实际执行有断言的关键用例；Python 验证报告及调度拒错，不启动游戏。 |
| 日常热跑 | `prepare` 后执行 `warm` | 当前工作树所选阶段通过，不是发布证明。 |
| macOS 发布 | 对同一提交运行 `gate` 和 `window` | 完整冷跑、真实历史存档、长测与窗口输入均通过；不得用前两层替代。 |

GUT 用例 ID 是「测试文件相对路径 + 函数名」；调整关键契约时同步更新 `gut/run.py` 的 `REQUIRED_CASES`，普通测试不必登记。RPG 运行器同时核对退出状态和当前阶段的成功报告：非旧式阶段须恰有一条带非零断言、零失败且身份匹配的 `COMPLETE`。旧式 MVP 与空间网络仍认各自精确标记；目录检查仍认自己的校验标记。

### 世界目录的共享依赖检查

`python3 tools/testing/world_catalog/run.py --godot /path/to/godot` 在临时空项目中用实际依赖索引检查：共享资源只读一次、各井保留自己的闭包、改动资源在下一批次立即可见。它不取代完整门禁的 `world_catalog` 生成/发布、错误输入和资源变动测试。

需要定位瓶颈时，给现有世界目录构建或检查命令设置 `VOYAGER_CATALOG_PROFILE=1`。每次生成在控制台输出一行 `world_catalog_profile`，包括发现/提取/校验、依赖扫描、序列化、检查或发布各阶段的微秒数，以及唯一文件和避免重复读取的次数。清单不记录计时；比较改动前后请固定机器、缓存状态与井集合。

### 无场景民用经济沙盘

`python3 tools/testing/civil_sandbox/run.py --output /tmp/civil.json` 在独立进程跑有限原料、真实市场、承运商与买家付款、到港税收和消费。支持冻结报告重放；参数、样例和假设见[民用经济沙盘](civil_sandbox/README.md)。这是经济参数实验，不是正常玩法或发布验收。
