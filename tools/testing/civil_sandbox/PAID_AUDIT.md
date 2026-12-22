# 有偿民用沙盘的独立对账（schema 3）

在仓库根目录运行。只有普通经营，不需要主游戏、图形窗口、原生扩展或旧存档。

```sh
lab=tools/testing/civil_sandbox
python3 "$lab/network.py" --scenario "$lab/examples/payroll.json" --output /tmp/paid-run.json
python3 "$lab/network.py" --replay /tmp/paid-run.json --output /tmp/paid-rerun.json
python3 "$lab/paid_audit.py" "$lab/examples/payroll.json" /tmp/paid-run.json --replay /tmp/paid-rerun.json
```

- 逐期复核有限储备、原料消耗与在制品、各站库存、货物在途归属、需求和实际消费。沿用 V2 的库存重放，不把 V3 伪装成 V2。
- 根据结算前库存独立计算逐件买卖报价及整单税。发船先付货价并托管 30；完成时才从托管中付船长 20、运营 10；无人航次运营收 30。失败不得付款或扣货，期末托管必须等于在途航次数 × 30。
- 每个真实账户按序核对来源、收款方、金额、业务引用与事由；每期余额、外部资金来源与账序必须一致。生活消费从具名买家的可用余额付款，支付失败保留库存、欠单。报告区分批发税与含零售税的总税，以及实际毛利和未结算航次成本。
- 列出有效配置、引擎标识、运行器与模型指纹；可选的第二份报告比对整份轨迹，必须由另一次执行产生才是重跑证据。审计不是认证服务。
- 工资样例 18 期：零起始资金的船长收入 260、消费 247、结余 13；茶消费 13/36，承运商亏 242。**可结算不等于可持续盈利。** 余额表和工资消费证明仅针对声明的模型与期限，不证明普通存档中的航线连通、工资水平合适或长期均衡。

回归：在本目录执行 `python3 -m unittest test_paid_audit test_network_analysis`。包含有限原料驱动的两种付费终端消费、被篡改的报告，以及实际把工资从 20 改成 19、让运营多收 1 的隔离负对照；最后一种即使全账守恒、源文件指纹也正确，依然必须被抓到。
