# ![The Lost Voyager · 星海浮生记](docs/images/voyager/title.svg)

一款使用 Godot 4.x 制作的 2D 像素风太空 RPG，目前仍在开发中。  
从启明港出发，穿过星门，在空间站之间运货、补给，或是迎战海盗。

**目标平台**　macOS · iOS · Windows · Linux · Android  
**主要在 macOS 上测试，优先适配 macOS 键鼠操作。**  
支持键鼠、触控和手柄。手柄优先支持 Sony DualSense。

![双潮湾，飞船从潮汐海上空驶向弦月星门，远处是冰蓝色的白汐](docs/images/voyager/twin-tide.webp)

## 在星域之间

| 长夏庭 · 日晷星门 | 烬门 · 第七码头 |
| :---: | :---: |
| ![长夏与带有行星环的牧神，日晷星门位于两者之间](docs/images/voyager/ever-summer.webp) | ![第七码头与布满熔岩裂隙的烬土](docs/images/voyager/ember-gate.webp) |
| **镜海 · 星网中心** | **碎星边缘 · 星门** |
| ![镜海星网中心与远处的冰蓝色卫星](docs/images/voyager/mirror-sea.webp) | ![小行星之间的蓝紫色星门](docs/images/voyager/shattered-rim.webp) |

从双潮湾可以直接前往琥珀炉。飞船靠近六角熔光门时，门内的金色涡流逐渐亮起。

![琥珀炉，飞船接近并激活六角熔光门](docs/images/voyager/amber-forge.webp)

## RPG 模式 · 船载平板

出发前，可以在平板上查看待办、消息和货舱余量，或查阅知识库。在星图上选中琥珀炉，就能看到从双潮湾出发需要跃迁几次，以及抵达后可以停靠的空间站。

| 平板桌面 | 星图 · 双潮湾 → 琥珀炉 |
| :---: | :---: |
| [![平板桌面上的应用、当前船只和消息中心](docs/images/voyager/tablet-home.webp)](docs/images/voyager/tablet-home.webp) | [![星图选中琥珀炉，右侧显示当地设施和星域信息](docs/images/voyager/tablet-map.webp)](docs/images/voyager/tablet-map.webp) |

经营企业时，可以在「企业管理」里购置货船、跟踪货运航次，查看公司的利润和分红。「金融」提供股票交易和股权查询，「资金与交易」则可以按笔核对个人收支，看看收入主要来自哪里。

| 企业管理 · 货运资产 | 金融 · 股票交易所 |
| :---: | :---: |
| [![双潮航运的货船、在途航次和调度选项](docs/images/voyager/tablet-enterprise.webp)](docs/images/voyager/tablet-enterprise.webp) | [![股票交易所的行情走势图和交易面板](docs/images/voyager/tablet-finance.webp)](docs/images/voyager/tablet-finance.webp) |

### 组织管理与股权穿透

| 组织管理 · 双潮航运 | 股东会 · 经理任命 |
| :---: | :---: |
| [![组织管理 · 双潮航运](docs/images/voyager/tablet-organization.webp)](docs/images/voyager/tablet-organization.webp) | [![股东会 · 经理任命](docs/images/voyager/tablet-meeting.webp)](docs/images/voyager/tablet-meeting.webp) |
| 查看股东各自的持股比例，以及谁在管理公司。 | 按持股比例表决，查看赞成、反对和未投票的份额。 |

一家公司的股东也可能是另一家公司。在「金融」的「星查查」里切换到穿透视图，可以沿着持股关系向上追溯，最多查看六层。

| 星穹物流 · 直接持股 | 星穹物流 · 股权穿透 |
| :---: | :---: |
| [![星穹物流 · 直接持股](docs/images/voyager/tablet-shareholders.webp)](docs/images/voyager/tablet-shareholders.webp) | [![星穹物流 · 股权穿透](docs/images/voyager/tablet-ownership.webp)](docs/images/voyager/tablet-ownership.webp) |
| 查看直接股东、控股方和公司的对外投资。 | 汇总不同路径下的有效持股比例，红色标记提示循环持股。 |

### 区域治理与贸易

| 组织与权力 · 行政概况 | 区域治理 · 启明港 |
| :---: | :---: |
| [![组织与权力 · 行政概况](docs/images/voyager/tablet-government.webp)](docs/images/voyager/tablet-government.webp) | [![区域治理 · 启明港](docs/images/voyager/tablet-governance.webp)](docs/images/voyager/tablet-governance.webp) |
| 查看启明星域政府的辖区，以及直属和下属的军事力量。 | 查看税率、公共金库余额和近期税收变化。 |

| 大宗行情 · 跑商比价 | 货运航次 · 盈亏明细 |
| :---: | :---: |
| [![大宗行情 · 跑商比价](docs/images/voyager/tablet-commodities.webp)](docs/images/voyager/tablet-commodities.webp) | [![货运航次 · 盈亏明细](docs/images/voyager/tablet-voyages.webp)](docs/images/voyager/tablet-voyages.webp) |
| 每类商品列出最佳价差路线，可查看选中商品在所有行情站的买入价、税后卖价和库存。 | 按船名、航线或货物查找航次，核对每趟运输的收入、成本和利润。 |

## RPG 模式 · 太空战斗

在碎星边缘，海盗会在星门附近出没。展开武器迎战，击毁海盗船后可以回收残骸，获得信用点（游戏中的货币）。

![碎星边缘，玩家战机在星门旁转向追击海盗，激光命中后敌舰爆炸](docs/images/voyager/rpg-combat.webp)

## 街机模式 · 三分钟挑战

驾驶巡洋舰，在三分钟内迎战五波敌舰。清空一波后，从三项强化中选一项，再投入下一场战斗。

![街机模式，第四波交战结束后选择强化，迎接第五波敌舰](docs/images/voyager/arcade.webp)

## 性能测试 · 三阵营混战

「三阵营混战」是专门用于测试大规模战斗性能的场景，从主菜单的「开发者工具」进入「三阵营混战」。可以选中一架战机，跟随它观察战局，也可以接手驾驶。

![接管一架绿色战机，在交叉火力中追击敌舰](docs/images/voyager/combat.webp)

开场有 **150 艘舰船、6 座空间站和 72 座炮塔**，共 228 个单位。舰船被击毁后，所属阵营会在基地补充新舰。

![三阵营混战全景，左上角实时显示帧率、单位数和弹幕统计](docs/images/voyager/fleet.webp)

画面中的帧率是录制时的即时读数。正式测试的配置和结果见[测试方法](docs/performance/README.md)与[性能记录](docs/performance/roster_review.md)。

## 运行项目

1. 按[构建指南](native/combat/TESTING.md)准备依赖，编译本机平台的 C++ 战斗扩展。
2. 用 Godot 4.8 导入 [project.godot](project.godot)，按 F5 进入主菜单。

开发与测试可参阅[战斗模块](native/combat/README.md)、[混战场景](scene/test/space_showcase_test.tscn)和 [RPG 回归测试](tools/testing/README.md)。

### 在 Godot 中编辑菜单

- [主页](scene/ui/page/start_page.tscn)和[开发者工具](scene/ui/page/developer_page.tscn)继承自 [menu_base.tscn](scene/ui/page/menu_base.tscn)。在基场景调整两页的布局、蓝条和 `Transition` 转场动画。单页标题在对应场景的 `Content/Stage/Branding` 下修改。
- 修改片头时，在主页选中 `Content/Prologue`，编辑检查器中的 `Text`。该节点默认隐藏，可在 `AnimationPlayer` 中预览 `intro`。
- 新增工具时，在开发者工具的 `Content/Stage/MenuScroll/MenuList` 下复制一个[菜单项](scene/ui/component/menu_entry.tscn)，修改节点名、`Title`、`Description` 和 `Target Scene`。目标填写 `SceneManager` 已注册的场景名。列表超出可见范围时自动滚动。

---

[第三方许可与致谢](THIRDPARTY.md) · [素材来源](docs/asset_sources.md)
