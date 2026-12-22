# 有资金约束的民用货运实验（可选 V3）

```sh
S=tools/testing/civil_sandbox
python3 "$S/network.py" --scenario "$S/examples/payroll.json" --output /tmp/payroll.json
python3 "$S/network.py" --replay /tmp/payroll.json --output /tmp/payroll-replayed.json
python3 "$S/authored_inputs.py" --scenario "$S/examples/payroll_authored.input.json" \
    --manifest /tmp/authored.json --output /tmp/authored-payroll.json
python3 "$S/network.py" --scenario /tmp/authored-payroll.json --output /tmp/authored-run.json
python3 "$S/test_payroll.py"
```

只在情景显式提供 `civil_payments` 时启用 V3。字段为 `escrow`（开局为零的专户）、`operations`（收运营费用的具名账户）、`captains`（每条航线独立的船长；空串表示未委任）及 `customers`（每项需求的具名付款人 `payer` 和每周期最大零售批量 `lot`）。普通 V2 不收航费，不需要零售选项；不要混用两版的审计或把 V2 的消费量解释为付费零售。重放须使用报告记录的源版本。

- 启运时货款和 30 Cr 航费托管一次过账；差 1 Cr 也不扣现金、不装货。到港只有买方付清并接货才从托管中结工资。正常有船长的有货航次发 20 Cr、剩下 10 Cr 给运营方，无船长则 30 Cr 全给运营方。买家付不起时，船保留货权、托管冻结，重新尝试不再扣款。每条线代表一艘实验船，不模拟返航空驶或真实排班。
- 零售消费者从自己账户按本地实际库存购买并立即耗用，使用 `StationMarketState` 逐件报价、`CivilSaleSettlement` 含税分账、`AccountLedger` 原子支付。批发到货和终端零售是两笔不同成交，不是同一笔税收两次；消费意愿与支付能力分别记录。零售批量为未满足量、可售库存与 lot 的较小者；整单付不起就保留库存和积压，不拆单垫资。无货则没有付款尝试。
- 同种子 47 的第一个示例为有限合成市场，船长从 0 Cr 起靠工资买了 13 份茶；货运账最终只有 18 Cr，无法继续支付货款加航费。它展示工资如何变成付费需求，不证明经营可持续。
- 第二个示例用游戏作者数据生成启明港/青穗行情、选定原料和青穗有限储备。测试显式假设：开局货运资本 2400、店铺 4000、其他为零；补库存目标 21；有人购买原浆；两周期直达。结果为两单各 6 件芯片：税后回款 1496/1091，产地采购 770/989，每单扣 30 航费，净收益 696/72。船长领 40 Cr，在目的站购买两份培养原浆花 37 Cr。之后补库目标已满，并非无限复购。这些是分析情景中的两单盈利，不代表正式游戏的自动选线、人物消费偏好或玩家开局余额，也不是银环两单实机证明。
