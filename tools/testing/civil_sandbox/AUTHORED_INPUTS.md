# 从游戏作者数据建立民用网络开局

从仓库根目录运行（Python 3、Godot 4.8；不需要原生扩展、图形窗口或玩家存档）：

```sh
S=tools/testing/civil_sandbox
python3 "$S/authored_inputs.py" --manifest /tmp/civil-market.json \
  --scenario "$S/examples/network.json" --replace-site depot=silent_eye \
  --output /tmp/civil-opening.json
python3 "$S/network.py" --scenario /tmp/civil-opening.json --output /tmp/civil-trace.json
python3 "$S/test_authored_inputs.py"
```

只传 `--manifest` 可列全表，无须提供账户或航线。清单包括站点、各商品的开局库存/目标/基价/偏置、有限库藏及配方，记录输入文件 SHA-256、隔离探针指纹与引擎版本。价格是作者设定的**基价**，不是成交价。修改商品资源或民用市场配置后重新生成，不要手改生成的清单。

**哪些数据取自游戏？** 站点 ID 来自已提交世界索引的 `station/` 键；七种民用生产物资从已注册商品资源读取。仅在独立临时 Godot 项目运行实际的市场构建方法、三组民用配置方法和 `StationMarketState`，读取生产模型的储备与配方。无需实例化玩家世界、加载场景、打开存档或启动 GDExtension。库存是这些配置方法运行完的作者开局，不是玩家存档，也不反映后续政策、企业、设施、结算。站点名称和所属公司不参与这一步，不从探针推断。范围不含货运构件、公务项目或其他工业系统。

**哪些是实验假设？** 选择哪些站和商品参与、所有者及资本、税率、运力/延迟、需求和实验时长仍由输入场景明确提供，不从游戏伪造。上例将测试仓明确换为游戏已有的 `silent_eye`，同步调整航线端点及需求位置，不变更账户身份；对选中站点提取真实市场行，公开列在清单的 `composition` 中。若有意保留原例的虚构市场，改用 `--assume-site depot`；该站所有行保留原值并标记为假设。未声明的虚构站、无法导出的商品、缺少原料的已启用原生配方等均报错，而不是填零。失败的提取不是“无库存”。通过配置与网络校验只说明实验可以运行，并不证明正式玩法自然有买家或经济平衡。
