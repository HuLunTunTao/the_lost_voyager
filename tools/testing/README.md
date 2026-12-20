# RPG 自动测试：热反馈和发布门禁

**在 Linux 测试工作树执行。** 需要 Python 3.12+、Git、与项目版本相符的 Godot（目前 4.8），以及此源码已有的 Linux debug 原生运行库。运行库按 [原项目说明](../../native/combat/README.md) 准备；本工具不安装依赖、不重新构建、不触碰 Mac 或其他系统的本机存档，不打开图形窗口。

## 日常改动：一次准备，重复针对性检查

    python3 tools/testing/run_rpg.py prepare
    python3 tools/testing/run_rpg.py warm --scope smoke
    python3 tools/testing/run_rpg.py warm --case funds,tablet --jobs 2
    python3 tools/testing/run_rpg.py warm --case person_identity,person_identity_guards
    python3 tools/testing/run_rpg.py list
    python3 tools/testing/run_rpg.py hint --from HEAD

- **prepare** 复用已有的编辑器导入；已有缓存时只增量工作。随后只用 **warm**，不再打开编辑器。已有脚本正文从原文件实时加载。引擎、原生库／源码、脚本类名与继承头、新增或删除脚本，以及场景、资源和配置变化会让准备标记失效，需要再执行一次 **prepare**。普通热跑不宣布生成目录是最新；需要时用 **prepare --check-catalog** 或 **warm --scope world** 做真实目录验证。不要同时用别的编辑器进程写这个测试工作树的导入缓存。
- **smoke** 是资金、平板、民用生产、知识库索引、企业 UI、税务六组。还可选 **economy / ui / story / world** 或用固定组名逐项选择；**hint** 只给建议，不替代发布验收，不自动过滤发布门禁。带历史档案的场景显式传 **--fixtures**。
- 同次运行的独立组有完全独立的 XDG 目录，写档／续档的流水线按顺序共用其组自己的桌面数据；运行前不会读日常 XDG 路径。出现前置失败时后续依赖项记为阻塞，不当作通过。短组默认两个工作者，并受主机 CPU 配额限制；完整目录夹具和长分区仍固定串行。没有隐式时间倍速或固定帧率。别把原先的计时器微实验当作游戏流程的加速证明。
- 每次创建新的报告目录，终端只显示组结果和用时，**summary.json** 保留每一步的真实计数、日志路径、实测时间、夹具摘要和失败原因。没有报断言数的既有 MVP 和空间网络检查只认各自原始成功标记，不编造计数；经济检查单独输出实际断言数，不把试航数当作断言。要对比速度，用同一份导入、同一个提交、相同测试和顺序，分别运行 **--jobs 1** 与 **--jobs 2**。时间只代表被测主机及负载。

## 发布：冻结源码并完整运行

    python3 tools/testing/run_rpg.py gate --commit HEAD --fixtures /absolute/path/to/fixtures

**gate** 只从指定提交创建新工程副本，绝不把当前未提交文件当发布候选；日志记录完整提交与代码树、Godot 版本、原生制品摘要。首次冷导入和实际目录校验后，运行**原 84 个短用例阶段、2 步快进专项、3 步公共交货专项及同样的 5 个长期分区（自然状态保持双跑）以及历史存档兼容矩阵**。没有只测若干组、用 warm 结果替代冷门禁或按改动跳过整门禁的选项。原生运行库需已构建：复制准确登记的 Linux debug 制品，不复用 .godot，新提交和当前运行库所在源码的原生输入必须一致。摘要只记录输入与制品，不证明二进制的构建来历；原生源码变化后应为所测提交重新构建，再执行 prepare。历史夹具复制到每次运行的隔离目录，源文件不写回。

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

可选的 [原生与项目双层快进](FAST_FORWARD.md) 提供原速／加速对照和独立读档、以及驻港 F10 操作；不更改此发布门禁的正常帧速。门禁另在通常速度下运行两步快进专项（推进、独立读档）。

公共交货的单独热跑：`python3 tools/testing/run_rpg.py warm --case parts_delivery_intent`。同一组验证已托管订单竞争、真成交及独立续档；对照普通交易，不会借公共托管结算现货。
