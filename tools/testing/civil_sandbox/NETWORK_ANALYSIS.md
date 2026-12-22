# 多产业民用网络：先算硬上界，再看实际成交

从仓库根目录运行。单线路 v1 仍使用 [analyze.py](ANALYZE.md)；这里核对的是 v2 整张网络，不启动主游戏。

```sh
# 数学预检，只读场景，无须运行 Godot
python3 tools/testing/civil_sandbox/network_analyze.py --bounds-only
# 同一输入、同一种子：每个 --case 单独对照基线，不累加；可重复 --seed
python3 tools/testing/civil_sandbox/network_analyze.py --seed 47 \
  --case routes.cells_east.capacity=0 --case sites.shepherd.goods.fusion_feedstock.stock=2 \
  --output network-analysis.json --csv network-pairs.csv
# 单份冻结报告的账物核查，不冒充重新运行
python3 tools/testing/civil_sandbox/network_analyze.py --report network-report.json
python3 tools/testing/civil_sandbox/test_network_analysis.py
```

**上界能证明什么？** 从各地期初存货起步，按真实配方的投入产出比例、每批至少三周期、有限原料最多释放量，依赖顺序计算每种货物的乐观可用量。每条空载起步的线路有一个槽位；在 T1 发运、到港当期即可再发的最乐观情况下，T 周期最多到货 `capacity × floor((T−1)/delay)` 件。再用本地库存、这段时间可到的货、所需投入限制当地生产。对每个终端需求分别列出全球物料、当地/进口与需求上限，另列最低需求必然无法满足的部分。

**单项最大值不能相加。** 在示例中把上游气料从 32 减到 2，最多只可造一批、3 节电池。若全给饮料，最多 12 杯；全给芯片，最多 9 枚。若同时索取 12 杯和 9 枚就需要 6 节，当前不可能。`joint_minimum_demand_input_shortfall` 列出即使只满足最低请求也不够的**投入**，不是未交付的终端件数。多个终端消费同一种货，需求先按货种合计再算批次数；已有成品不重复计材料。该检查是必要条件，不是求解最优计划。它忽略买家支付能力、竞争分配、排队和航程的具体先后，只能判定某些目标不可能，不能保证其余目标达成。

**怎样读账？** 原始报告给真实有序的现金分录、批次、库存、运单和消费。审计按所有者、站点、物料与线路独立逐期重建状态，包括同一承运人多条路线的在途成本、目的地占位和税款，且区分期初注资与运行期外部流。CSV 对每个终端单列消费和积压，不把电池、芯片和饮料相加。承运已实现毛利只扣已售批次的购入成本；不是工厂或全公司的净利润。stockout_periods 是**各线路缺货周期数之和**，不是不同订单数。对照仅说明声明的场景（含有限初始存货、指定需求与运输规则），不代表全部游戏经济、普通存档或市场均衡。
