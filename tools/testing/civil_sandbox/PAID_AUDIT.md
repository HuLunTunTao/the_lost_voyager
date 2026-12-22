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

## 单因素比较与离线预检

先按 `PAID_NETWORK.md` 将作者行情与显式情景组合成 `/tmp/authored-payroll.json`，再比较。默认分析器只接受 V2；V3 必须显式加 `--paid`。

```sh
lab=tools/testing/civil_sandbox
python3 "$lab/network_analyze.py" --paid --scenario /tmp/authored-payroll.json --bounds-only
python3 "$lab/network_analyze.py" --paid --scenario /tmp/authored-payroll.json --seed 47 \
  --case routes.chip_haul.capacity=0 --case accounts.shop=0 \
  --output /tmp/paid-comparison.json --csv /tmp/paid-comparison.csv
```

每个种子重新运行一次基线并比对完整轨迹。每个 case 相对同一基线只改一个整数；两项不会叠加。不改变需求参数时，逐期实际需求也须相同。JSON 保留已完成航次的实际税后回款、含航费投入与净收益；CSV 给出同种子差值、具名需求的实购与欠单、库存、在途、工资及未释放托管。冻结账本模型下：

| 18期，其他参数相同 | 完成交付 | 航次净收益 | 工资 / 实付零售 | 原浆欠单 | 期末在途 / 托管 |
|---|---:|---|---|---:|---|
| 作者行情 + 声明的路线与资本 | 2 | 696、72 | 40 / 37 | 16 | 0 / 0 |
| 仅关闭路线运力 | 0 | 无已结算航次 | 0 / 0 | 18 | 0 / 0 |
| 仅将批发买方开局资金设为0 | 0 | 无已结算航次 | 0 / 0 | 18 | 6件 / 30 |

静态物料/运力界忽略现金和竞争。新资金界则利用 V3 的明确规则：消费者只可能从开局现金和已完成航次工资得到购买力；航线延迟和容量限定理论最多完工次数。用整站最高允许库存时的最低单价折算单品消费上限，并与物料和购物批量上限取小。**它是必要条件，不是保底销量；同一钱包被多个品类共享，各品类上限不能相加。** 例中理论最多可买10份、实购2份。运力为零时理论上限就是0，不必模拟才知道；批发买方资金为零时则要用在途与托管数据诊断。不涉及补贴或隐含注资。
