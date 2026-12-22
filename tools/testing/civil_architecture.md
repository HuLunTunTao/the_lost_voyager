# 民事领域依赖门禁

把新的纯民事业务计算放在 `scripts/rpg/civil_domain/`（允许子目录）。它可以使用传入的数值、容器、同目录领域类型和已登记的历史纯业务记录；不能自己取全局游戏状态、打开存档、创建 UI 或查找场景节点。需要引擎/界面副作用时，由上层服务传入业务事实并消费结果。现有文件中纳入检查的精确路径见 `civil_architecture.py` 的 `PURE`；其他旧文件**没有**自动被认定为纯业务。

单跑：`python3 tools/testing/civil_architecture.py`。仓库的常规隔离 Python 快检 `python3 tools/testing/test_run_rpg.py` 和 unittest discovery 都会对**当前工作树**执行门禁；若仅跑冻结 `run_rpg.py gate` 或 `window`，不能据此声称已运行本快检。报告列出具体文件、行号、类型或依赖路径。

门禁识别 GDScript 的静态类型/类名、资源加载和继承路径、项目登记的 autoload 名称，以及常用的场景查询入口。普通字符串、注释不是依赖；无法静态确定目标的资源加载则不属于纯计算。未登记的大写外部标识会要求审阅，不靠不断扩大的 UI 黑名单。添加外部纯类型时，同时纳入其真实实现，不要只豁免名字。

通知索引的 ID 重连协议与打开请求已从平板 UI 迁到 `scripts/rpg/tablet/`（`tablet_open_request.gd`、`notification/tablet_notification_links.gd`），并纳入 `PURE` 一起审计；`civil_field_contract.gd` 只依赖这些已登记的纯类型，UI 例外已删除。纯域文件仍不能依赖 `scripts/ui/`、`scene/ui/` 下的任何资源。

这是架构回归，不是 Godot 解析器，也不是运行时沙箱。它不证明传入的 Variant、动态调用或服务本身无副作用，不扫描整个项目，也不替代真实整档和窗口门禁。

## 存档层的资源边检查

`audit()` 另有一条窄检查（`save_edges`）：递归枚举 `scripts/rpg/save/**/*.gd`（含目录本层与以后新增的文件），只检查资源边——字符串 `extends`、直接 `preload`/`load`、`ResourceLoader.load`。`res://` 从项目根算，相对路径从源文件目录算；规整 `.`、`..` 后按目录边界拒绝 `scripts/ui/` 与 `scene/ui/`。越出项目、`uid://` 等无法可靠解析的协议、转义、变量或拼接加载都报错。它不把整个目录交给 `PURE` 的 `inspect`，也不检查该层的全局类名归属（那由后续迁移处理）；普通注释、普通字符串和其他对象的 `.load()` 不算依赖。

`audit()` 还核对 `save_graph.gd::SCHEMA` 与 `save_store.gd::_refs/_restore_refs` 依赖的三个全局类名：`TabletOpenRequest`、`TabletSessionState`、`TabletNotificationStore` 必须分别由 `scripts/rpg/tablet/tablet_open_request.gd`、`scripts/rpg/tablet/tablet_session_state.gd`、`scripts/rpg/tablet/notification/tablet_notification_store.gd` 唯一 `class_name` 定义（`TYPE_OWNERS`）；缺失、移回 UI 或重复定义都报错。这条只承诺这三个类型的归属与 N03b 的直接资源边，不覆盖任意全局类、反射或传递依赖。
