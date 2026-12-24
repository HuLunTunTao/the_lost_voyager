# The Lost Voyager

Godot 4.8 2D 太空战斗项目。当前可玩核心是操作飞船进行战斗与观察NPC自主战斗。

当前正在着重优化228单位场景下的游戏性能，目的是优化FPS。

![测试场景截图](docs/images/image.png)

## 录屏演示

`space_showcase_test` 主测试场景实机录屏（228 单位混战）：

观战：

![主测试场景观战录屏](docs/images/space_showcase_demo_1.gif)

操作：

![ 玩家操作 ](docs/images/space_showcase_demo_2.gif)

# 当前主测试场景

主测试场景：[text](scene/test/space_showcase_test.tscn)

主测试场景下，分为三个阵营。每个阵营各只派一定数量的单位。
所有单位无限弹药。
飞船单位被击杀后立即在出生点重生。空间站被摧毁后40s重生，炮塔随空间站重生。

## 舰船（NPC）

| 项目 | 每队 | × 3 队 | 合计 |
|------|------|--------|------|
| 战机 `initial_fighters` | 48 | | 144 |
| 巡洋舰 `initial_cruisers` | 2 | | 6 |
| **舰船总数** | 50 | | **150** |

## 建筑与炮塔

| 项目 | 数值 |
|------|------|
| 阵营 `TEAM_COUNT` | 3 |
| 每队太空站 `STATIONS_PER_TEAM` | 2 |
| **太空站** | **6** |
| 每站炮塔（场景固定） | 12 |
| **炮塔** | **72** |

常见口径：**150 舰 + 72 炮塔 + 6 站 = 228**

## RPG 自动回归

[测试运行说明](tools/testing/README.md)区分快速热跑和冻结提交的完整发布门禁，包含真实存档夹具的准备方法。

## Mac mini 本机测试

本副本位于 Mac mini，Agent 在本机执行项目运行和验收；具体设备、隔离与清理约定见 [AGENTS.md](AGENTS.md) 和 [测试操作](AGENTS/remote_testing.md)。

测试临时程序、独立副本、导出应用及构建缓存用完即删；先保存必要的报告、日志和结果。不要删除正在使用的目录、用户数据或需留存的产物。
