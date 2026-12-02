# 更新记录

## 0.4.1 — 文档补充

- 手册新增三章：**2.9 沙盒模式**（playground 语义、默认只读、`dev`/`force` 逃逸、沙盒与架构电路共用一份 `circuit.data`）、**2.10 IO 组件**（20 个 `Level*` 原型、引脚偏移表、方向/扇出/交叉/120 点规则、位宽 `kind`）、**2.12 自定义组件与元件工坊**（64 位 id、`get_custom_pin_info` 的 `[标签, 种类]`、create/open/refresh 工作流、实例化与静默失效的坑）。
- 原 2.12 的 6 行薄节扩写为完整章节，其后编号顺延至 2.16。
- 打包内容同步手册。

## 0.4.0 — 整合版

- 合并上游 `JackLukeli/dsh-turing-complete` 0.3.2：新增 `tc_custom`（工坊元件 list/create/open/refresh）、`tc_observe`（引脚电平观测，保留 64 位精度）、`tc_configure`（批量改参数并重编译）、`tc_input`（按组件 id 设输入）、`lib/net-route.js`（多网络布线）、Node 版安装器 `game-patch/install.mjs`、回归测试 `plugin/test/`。
- 保留并整合本地能力：`ensure`（幂等切关）、`netlist`（网络/悬空末端）、`getcomp`（避免 `KeyError` 崩进程）、`script`（多行 GDScript）、完成关卡护栏（`clear`/`delete` 需 `force=true`）、连线 densify（修复"线看不见"）、颜色索引修正（`[kind, points, color, error_state, comment]`）、桥标记 `ready`/`busy`/`WHERE`、请求 id 匹配。
- 新增《手册-底层架构与使用》（`docs/手册-底层架构与使用.md`）：游戏底层架构、桥协议、命令参考、13 个工具、踩坑与排错。
- 插件改为自带 `defineTool` 适配层：`@deepseek-ai/dsh-tools` 只存在于应用归档内，profile 链接的插件无法解析该包。

## 0.3.2 — 纯插件发布包

- 提供 13 个 DSH 工具、游戏桥接脚本，以及 Node/Python 安装和卸载工具。
- 增加中文安装、使用和 GitHub 上传说明。
- 增加独立 Node 桥客户端、回归测试和 GitHub Actions 源码检查。
- 修正 Python 客户端的元件编号/请求编号冲突，并严格匹配回复编号。
- 本发布包不含游戏程序、游戏资源包、矩阵电路存档、本机缓存或运行时通信文件。

## 0.3.1

- 修正 `tc_board` 对完整工坊元件记录的读取。
- 修正沙盒中 `tc_run ticks=N` 提前停止的问题。

## 0.3.0

- 增加工坊元件管理、精确 64 位标识、参数批量更新、引脚观测和自动布线。
- 增加文件请求唯一编号、回复匹配和串行执行。

## 0.2.0

- 可移植化：不再内置任何本机路径，桥目录可由 `TC_BRIDGE` 指定。
- 修复截图：自动隐藏标题画面（CanvasLayer 遮罩）。
- `custom_id` 以十进制字符串传输，避免 64 位精度丢失。
- `wire` 校验落盘结果并报告 `stored/connected_ends`。
- 新增 `netlist`、`ensure`、`getcomp` 命令。

## 0.1.0

- pck 补丁 + 游戏内桥 + 9 个工具的最小闭环。
