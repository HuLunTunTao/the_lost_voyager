# 民用生产与财政 GUT 单元测试

在仓库根目录运行，依赖 Python 3.10+ 和与游戏同版的 **Godot 4.8**：

```sh
python3 tools/testing/gut/run.py
# 自选 Godot、使用离线 ZIP，或保留 JUnit XML：
python3 tools/testing/gut/run.py --godot /path/to/godot --gut-archive /path/to/Gut.zip --junit /path/to/gut-results.xml
```

固定依赖为 [官方 GUT 9.7.1（MIT）](https://github.com/bitwes/Gut/releases/tag/v9.7.1)，Git 提交
`aeb5d4f3f7f0a6c9b5e178876d6c99b791fda605`。未指定离线包时，每次从
[固定提交 ZIP](https://codeload.github.com/bitwes/Gut/zip/aeb5d4f3f7f0a6c9b5e178876d6c99b791fda605)
下载，也可提前保存同一个 ZIP 供离线运行。无论来源都检查完整包 SHA-256
`840382c1f3170ad9f039f4bbbcf94c922547792ea290227ec09c7b509e899d58`，不会以标签或版本近似替代。
只有上游 `addons/gut`（包括许可证）进入临时工程。

- `IndustryOrder`：领料缺口、原料不可部分扣减、无库存/输出空间时不开始，建造/验收/交付的周期边界和同一批次不可重放。
- `StationMarketState`：批量逐件报价、按库存夹紧、不修改库存、价格上下限与买卖点差；与实际成交复用同源代码。

- `RegionalState`、`AccountLedger`、`FundsJournal`：公费/个人付款归属、跨期开账、明确的费用分类、历史缺省与连续拒绝不会重复扣款。

脚本从当前工作树复制显式允许的**真实生产脚本**到每次新建的临时 Godot 工程，不维护替代实现或测试影子代码。没有游戏 autoload、场景、原生扩展、存档和导入缓存依赖；XDG 位置也隔离。向临时工程添加生产代码依赖时须显式更新 `SOURCES`。游戏扫描跳过本目录，发包配置也显式排除。不把 GUT 安装进游戏的 `addons/`。

进程非零、引擎错误、没有运行断言、挂起/跳过或失败，命令都报失败。此入口适合快速检查小逻辑，**不替代**既有的 [RPG 端到端与发布门禁](../README.md)；原端到端用例数量和调度方式不变。

### 新增民事存档类型或字段

1. 先确定**读档后谁重建这个值**。必须恢复的事实（例如余额、运输剩余距离）列入 [字段契约](../../../scripts/rpg/save/civil_field_contract.gd) 的 `PERSISTED`。作者资源引用按稳定 ID 重连（`AUTHOR_REFERENCES`）；独立写入顶层载荷的值归 `ENVELOPE`；能重算的归 `DERIVED`；场景持有的临时驱动权归 `RUNTIME`。同一个实例字段只能出现一次。
2. 新类型在 [存档编解码器](../../../scripts/rpg/save/save_graph.gd) 注册稳定的记录标识和脚本，让编解码器引用该契约，不另写字段串。需要自定义构造或 ID 重连时，同时实现读写两侧；分类表本身不会自动实现序列化。不要把新民事类型丢进 `OTHER_RECORDS` 来消除报错。
3. **声明所有权不等于完成旧档迁移。** 对已发布的记录新增、删除、换名或改变持久字段类型时，必须设计并测试版本升级；保留原始历史夹具。先跑上面的隔离 GUT，再运行真实历史存档与跨进程保存/读取门禁。GUT 绿灯不证明兼容全部旧档。

### 平板与世界状态的边界

平板会话、打开请求、任务和通知正文沿用现有记录格式。三个待办索引另存通知 ID：恢复时先验证所有 ID，再一次性替换整个索引组，正文始终来自条目列表。不要把相同通知复制成三条可独立修改的记录。对应的真实通知对象回归可单独运行：

```sh
python3 tools/testing/run_notice_clock_isolated.py
```

根对象仍是混合协议。目前只检查四个民事投影不能成为第二份持久数据：玩家余额读取账本、两个站点索引按世界目录重建、知识库服务按需创建（收藏与最近访问有单独的存档条目）。这不是对其余根字段的整体迁移。
