# 民用沙盘：对账、重放和参数对照

从仓库根目录运行；只需要 Python 标准库和可运行的 Godot。不会启动主项目或加载场景/扩展。

```sh
# 基线跑两遍，验证完整轨迹一致，再只改税率；差值均为“对照 − 基线”
python3 tools/testing/civil_sandbox/analyze.py --variant tax_bps=1000 --csv periods.csv --output comparison.json
# 另一条真实产线；对比相同种子、需求和周期的运力变化
python3 tools/testing/civil_sandbox/analyze.py --scenario tools/testing/civil_sandbox/examples/pier_chips.json --variant capacity=3
# 只对已有原始报告核账，不称为重新运行；如生成时覆写了种子、周期，也要提供它们
python3 tools/testing/civil_sandbox/analyze.py --report raw.json
python3 tools/testing/civil_sandbox/test_audit.py
```

命令默认复跑基线。可用 `--godot` 指定解释器；测试脚本支持 `GODOT` 环境变量。可叠加 `--variant tax_bps=N`、`demand=N`、`capacity=N`，但每个参数只允许一次。对多个变量同时改动的对照不能归因于其中一个。显式需求事件优先于周期需求，此时改周期参数不会改变该事件序列。

**如何读结果：**

- `assumptions` 是输入，不是发现。报告列出种子、引擎版本、模型和驱动指纹、输入和完整轨迹指纹；读取已有报告要求当前源码指纹匹配。不接受历史版本的旧报告冒充本次结果。
- `consumed` 是终端实际耗用；`unmet` 是期末未满足单位，**不要把每期积压相加**。`stockout_periods` 仅计有待发需求、有运力、无在途占位、产地成品库存为零的独立周期。现金不足或目的地无库位另列在 `blocked_events`；同一运单可连续多期被阻塞，次数不是不同订单数。
- `carrier_cash_change` 是钱包变化；`carrier_realized_margin` 是已交割净收入减这些批次的购货成本，不把尚未卖出的在途货物当亏损。它不是整家公司的净利润，未建模折旧、工资或返程。产地收款不等于生产利润。
- 当前仅有期初资本金；`opening_external_cash` 与运行时外部流量分开。逐期用真实有序分录、税拆分、库存、有限物料库、在制品和在途货核对。生产转化按配方分品种计，不假定不同物品件数之和守恒。原料开库是系统内转移，不是外部收入。新配方须补充独立核对标准，不能直接相信同一条产出事件。
- CSV 是期初及逐周期的需求、消费、积压、产地和目的成品库存、在途和现金；其余明细看 JSON 或原始报告。参数变化只是这个单产线、单运力槽、有限买家场景的结果，不证明全游戏均衡、真实玩家持续成交或发布就绪。

## 批量单因素实验

```sh
python3 tools/testing/civil_sandbox/sweep.py --seed 47 --seed 48 \
  --case tax_bps=1000 --case capacity=2 --case demand=8 --cycles 18 \
  --output sweep.json --csv sweep.csv
python3 tools/testing/civil_sandbox/test_sweep.py
```

每个种子只生成一份基线并独立重放一次；每个 `--case` 都只改变一个变量，不与上一项叠加。上例是 2 × (2 + 3) = 10 次真实模拟。逐行看与**同种子**基线的差值，别把相同需求的多组参数当作独立样本。JSON 保留参数和代码来源，CSV 每种子每方案一行，含基线及轨迹指纹。最多 32 次模拟、总计 16,000 周期；重复或等于基线的方案、固定事件覆盖需求参数等无效计划会在启动 Godot 前被拒绝。组合因素仍使用上方的 `analyze.py`。

多站点、多公司与多配方的联合上界、核账和对照实验见[民用网络分析](NETWORK_ANALYSIS.md)。
