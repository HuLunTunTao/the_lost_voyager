# 民用经济沙盘：无场景的生产、承运、销售、消费

需要多条采购线共用原料、多个工厂竞争电池，再向终端有偿交付？见 [多站生产网络（V2）](NETWORK.md)。以下是保留独立报告格式的单线工具（V1）。

用于回答「在**这些明确的资源、运力、买方资金和需求**下，能否重复成交？卡在哪里？」需要 Python 3.11+、Godot 4.8。启动器只把列明的民用 GDScript 复制到新的临时工程：不加载游戏场景、autoload、存档或原生扩展，不构建游戏二进制。

```bash
python3 tools/testing/civil_sandbox/run.py --output /tmp/tea.json
python3 tools/testing/civil_sandbox/run.py --replay /tmp/tea.json --output /tmp/repeat.json
python3 tools/testing/civil_sandbox/run.py --scenario tools/testing/civil_sandbox/examples/pier_chips.json --output /tmp/chips.json
python3 tools/testing/civil_sandbox/run.py --scenario tools/testing/civil_sandbox/examples/buyer_cash_short.json --output /tmp/stranded.json
python3 tools/testing/civil_sandbox/run.py --seed 47 --cycles 36 --tax-bps 300 --capacity 2 --delay 4 --output /tmp/slower.json
python3 tools/testing/civil_sandbox/verify.py
```

**真实业务和假设分开。** 有限原料释放与工厂状态机来自 `CivilProvisioningModel`、`IndustryOrder`；分段报价和库存成交来自 `StationMarketState`；资金转移用 `AccountLedger`，到港税额和付款分录用游戏共用的 `CivilSaleSettlement`。情景显式定义起点、终点、商品、初始货架、目标库存、基价/偏好、经营资金、购买需求、税率、运输容量及航程。库中原生配方不能由情景改写。当前支持**一条成品运输线、两地市场、一个活跃配方、一份在途货**，不是全图 AI、航路可达性或真实买家自动决策；没有返程、工资、运营费、融资、补贴。

**每周期固定顺序：** 登记新需求 → 生产一步 → 检查到期交付 → 买家消耗已拥有库存 → 承运商采购并发货。未满足需求结转。承运商只按有需求、现货、舱位和目的仓位可容纳的整单提货，按起点报价从自己的账户付给生产者；买家到港时按目的地行情支付含税总额，税经同一账本批次到财政账户。买不起整批则不拆单、不垫款、不入库，不消除未交货的在途物料。出发时不保证买家未来有钱，这条情景规则刻意能暴露滞货。始发地的初始原料属于生产者，视作期初已有实物（不追溯其采购成本）；终点的初始成品属于买家，可消费但不算承运商本期交付。若资金不足支付本次整批报价，承运商拒绝整单，不缩量重试。初始库存和外部注资单独显示在 `opening`；途中不从账外生成原料或现金，消费是明确的物料流出。期末在途和在制品保留，不提前算成可用存货。承运商账上现金变化包含未交割货物的采购支出，不能直接当作已实现利润；已交割行程的税后销售收入减对应购货支出只是运输毛差，也不是整家企业的净利润。

**换假设：** 复制 `examples/baseline.json`，编辑 `route`、两端 `markets` 或 `recipe`。`examples/pier_chips.json` 演示同一执行器运行第七码头的另一条真实配方。每行商品写明 `stock / target / base_price / bias`；始发地必须与生产配方一致。气源等未建模的上游不能凭空补给；没有该配方需要的物料就停产。运行 `--help` 查看可覆盖的整数参数（如 `--buyer-cash`、`--carrier-cash`、`--demand-every`、`--demand-jitter`）。税率和运力的实验范围不是游戏 UI 允许选择的范围。留空 `demand_events` 时在第 1 周期及随后每个间隔，按种子和抖动产生需求；非空时完全改用严格递增的 `[{"cycle":2,"qty":1},{"cycle":9,"qty":5}]`。不得给重放命令覆盖参数。

**读报告：** `scenario` 是覆盖参数后的完整输入；`scenario_sha256`、`model_sha256`、`driver_sha256` 和 `engine` 固定输入与代码来源。`periods` 是每周期末的库存、有限储量、在途、在制品、累计需求/消费、资金与账本序号。`events` 逐条记录原料释放、投产/完工、受阻原因、运输与消费；每个 `dispatch / delivery` 含唯一行程号、业务引用与真实账本 `legs`。重放是启动另一个独立进程重新执行、逐字段核对整个报告，不会把旧结果当作输入。`verify.py` 还刻意篡改回放结果以确认拒绝。对照实验应保留相同的种子、引擎和业务脚本版本，只更改被研究的参数。

以当前默认 18 周期为例：青穗出 6 批、8 次采购发运、7 次到港交割，满足 29 份需求中的 18 份，收税 30 Cr；还有 2 件在途。这说明该参数组通过了连续有偿成交，不表示该公司能在普通存档中自行跑通此线。

[参数对照与逐期对账](ANALYZE.md)：运行 `python3 tools/testing/civil_sandbox/analyze.py --variant tax_bps=1000 --csv periods.csv`，可复跑基线并比较同种子下的税收、交付与承运人已实现毛利。
