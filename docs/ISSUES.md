# Turing Complete 桥接插件 —— 使用问题全清单（2026-12-01）

> 这份文档记录我在「用桥接把 3×3 矩阵单元接进沙盒」过程中**实际踩到的每一个问题**，大小都写。
> 目的：你照这份清单优化插件，后面再接 100 根线时不用再靠人肉试错。
> 每条包含：**现象 / 我怎么发现的 / 根因（已知或推测）/ 影响 / 建议改法**。
> 优先级：**P0 = 会卡死或直接浪费时间**，**P1 = 显著拖慢**，**P2 = 体验/可维护性**。

---

## 0. 结论先说：现在最该修的 5 件

| # | 问题 | 为什么最该修 |
|---|---|---|
| 1 | `custom_id` 被 JSON 转成 float，>2^53 的 uid 直接失效 | 不修 **任何自定义部件都放不下去**，这是硬阻塞 |
| 2 | 线几乎看不见（只看到两端圆点），`color` 参数还被忽略 | 你没法肉眼验收，我也没法截图给你看，全靠猜 |
| 3 | `wire` 失败时返回 `ok:true` 但什么都没建 | 静默失败最难查，我出现过「33 段成功、0 根线」 |
| 4 | 桥的工作目录在 `%APPDATA%` 与 `D:\deepseek\work1\bridge` 之间漂 | 表现成「游戏崩了」，实际桥活着，浪费大量重启 |
| 5 | 一条命令几百毫秒、每条都回传 55 KB board | 接 400 根线要几十分钟，token 也烧在这里 |

---

## 1. 桥接层 / 传输

### 1.1 【P0】工作目录漂移：桥写在 `%APPDATA%`，工具读 `D:\deepseek\work1\bridge`

- **现象**：`status` 一直 `bridge timeout`，看起来像游戏崩了；但进程其实活着。
- **发现**：`boot.log` 出现在 `%APPDATA%\Godot\app_userdata\Turing Complete\tcbridge\`，而工具盯的是 `D:\deepseek\work1\bridge\`。
- **根因**：`game.py` 只有在设置了 `TC_APPDATA` 时才往子进程传 `TC_BRIDGE`；没设时桥用 `user://tcbridge` 兜底。DETACHED 启动不继承我 shell 里的环境变量。
- **影响**：我为此重启了 6+ 次游戏、写了两轮排查脚本，约 40 分钟。
- **建议**：
  1. 桥启动时把**实际使用的目录**写到一个固定位置（例如 `%APPDATA%\...\tcbridge\WHERE`），工具读它自适应；
  2. 或 `game.py` 永远显式传 `TC_BRIDGE`（不要依赖 `TC_APPDATA`）；
  3. 或 `tc.py` 启动时自动探测两个候选目录，谁新用谁。

### 1.2 【P0】启动后要等 10~15 秒才挂桥

- **现象**：`--start` 后进程在、但命令全超时；`boot.log` 里 `added to root` 在 8.5~14 秒才出现。
- **发现**：`boot.log` 时间戳：`boot _ready pid=...` → `load res` → `new -> [Node]` → **`added to root`（+5~14 s）**。
- **影响**：我按 12 秒判断，误以为启动失败，反复杀进程 → “窗口一会开一会关”。
- **建议**：
  1. 桥在**挂上树的那一刻**写 `ready` 文件（现在 `boot.log` 是逐步写的，但工具不知道“何时可用”）；
  2. `game.py --start` 直接阻塞等到 ready 再返回；
  3. 提供 `wait_ready(timeout)`。

### 1.3 【P0】单实例锁：两个进程同时跑，后启动的会被立刻踢掉

- **现象**：连续两次 `--start`，第二个窗口闪一下就消失；`Get-Process` 计数在 0/1 之间跳。
- **建议**：`game.py` 启动前强制 `stop()` 并等进程真的退出（现在 stop 有 8 秒轮询，但 DETACHED 残留时不一定被杀干净）。

### 1.4 【P1】每条命令都回传整块 board（约 55 KB）

- **现象**：单根 `wire` 往返 300~600 ms；9 根线要 5 秒；75 段要一分多钟。
- **建议**：
  1. `wire` / `place` 只返回 `{ok, id}`；
  2. `board` 默认不返回数据（文档已改成 `board=true` 才回，方向对，但 `place`/`wire` 还在夹带）；
  3. 支持 `fields=[id,kind,pos]` 过滤。

### 1.5 【P1】没有批量接口

- **现象**：接一组总线 = 20~30 次往返。
- **建议**：
  1. `wire` 接受 `segments=[[[x,y],[x,y]], ...]`，一次 commit；
  2. `place` 接受 `items=[{kind,pos,rot,custom_id}, ...]`；
  3. 我实测 `evals` 支持一次多表达式，说明批量通道是通的，只是没有对 wire/place 开放。

### 1.6 【P1】超时后不知道命令是否已执行

- **现象**：`bridge timeout` 后我重试，可能重复建线/重复放件。
- **建议**：请求带 `req_id`，响应回显；`wire` 做成幂等（同起止点去重）；`place` 同位置去重。

### 1.7 【P1】eval 沙箱能力太窄

- 不能写多语句（`var a=[]; for(...)`）→ 只能拼一长串表达式；
- `len()` 不可用，要 `.size()`；
- `OS` / `Engine` / `File` 等全局类不可见；
- `g.components[16].keys()` 直接报错（`exec: On call to 'keys'`）。
- **建议**：给一个 `run_script(code, timeout)` 端点（内部用 `GDScript.new()` + `reload()` 或 `Expression`），能写完整脚本，我这个项目的效率会直接翻倍。

### 1.8 【P0】桥会“卡死”，且没有看门狗

- **现象**：`load_level` 之后的下一条命令永远超时，但进程还在、日志也不再有新行。
- **推测**：`load_level` 会重建上千个子节点（9 个 lane 实例 = 9×24 子件），主线程被长时间占用；或仿真进入组合环反复迭代（见 3.1）。
- **建议**：桥加看门狗线程/定时器，主线程阻塞超过 N 秒写 `panic.txt`；工具侧据此判断“游戏忙”而不是“游戏死”。

---

## 2. 命令语义 / API

### 2.1 【P0】`custom_id` 精度丢失，自定义部件放不下

- **现象**：`place kind=Custom custom_id=5504552237293418089` → `cannot place Custom at [0,-260]`。但同一格 `place kind=Nand` 成功。
- **根因**（定位到代码）：`_cmd_place` 里
  ```gdscript
  var custom = op.get("custom_id", 0)
  if typeof(custom) != TYPE_INT: custom = 0
  ```
  uid `5504552237293418089` > 2^53，经 JSON 往返变 float → 被置 0 → 找不到部件。
- **影响**：**9 个 lane 全靠绕过脚本 [tools/place_custom.py] 才放下去**（把 uid 写成 GDScript 整数字面量）。
- **建议**：`custom_id` 一律走**字符串**传，桥里 `int(str)`；任何 uid/时间戳都不该走 JSON number。

### 2.2 【P0】线看不见：只看到两端圆点，中段几乎全黑；`color` 参数还被忽略

- **现象**：你多次说“只能看到线的首尾节点，看不到中间”。我截图确认：放完 418 根线，画面上只有零散小圆点。
- **另一个证据**：`wire color=5` 建线成功，读回 board 里仍是 `color: 0`。→ **color 根本没写进去**。
- **影响**：你无法验收、我无法自查，只能靠“线数变多”判断成功，风险极高。
- **建议**（任一都行）：
  1. `wire` 真正保存 color / width，并暴露 `set_wire_style`；
  2. 默认线色改成高对比（现在 8 位数据线在深蓝底上偏暗）；
  3. 提供 `render_netlist_png()`：桥侧直接把 board 画成一张图给我，就不用截图了；
  4. 或者 `board` 返回每根线的颜色/宽度，我本地自己画（现在能拿到 points，但没有 z 序/颜色语义）。

### 2.3 【P0】`wire` 静默失败：返回 `ok:true`，但一根线都没建

- **现象**：某次 33 段“全部成功”，`wires` 计数纹丝不动。
- **根因**（推测）：端点没落在引脚上 / 会在空中悬空时，`add_wire` 内部丢弃但不报错。
- **建议**：返回 `{ok, created: true|false, reason}`；或者在 `add_wire` 前先校验两端是否命中引脚/已存在线段，不命中直接报错。

### 2.4 【P1】`delete` 只认 `pos`，不认 `ids`

- **现象**：`delete ids=[50,51,52]` → `ok:false`；我必须逐个算出器件中心格坐标去删。
- **现状**：文档说已加 `delete_ids ids=[...]` ✓（我验证可用），但 `delete` 的命名歧义仍在。
- **建议**：`delete` 同时接受 `ids` 与 `pos`；文档里把两个命令合并成一条。

### 2.5 【P1】`pins` 返回混入关卡地图节点

- **现象**：`pins` 里有 id 60..81、kind `LevelGate`、坐标 `[300,-5280]` 之类的条目——那是**关卡地图**的节点，坐标已被 ×20。
- **影响**：我第一版脚本把它当当前板引脚表，算出天文数字坐标，wire 全失败。
- **建议**：`pins` 增加 `scope=board|campaign`，默认只给当前板；或在响应里分组 `{board:[...], map:[...]}`。

### 2.6 【P1】拿不到组件的自定义名 / uuid

- **现象**：`g.components[i].get("custom_id")` → `Null`；`g.components[i].keys()` → 报错。
- **影响**：CPU 里 17 个自定义件（ALU / DEC / RegisterPlus / 4-16 …）我无法按名字识别，只能靠坐标和引脚形状猜。
- **建议**：`board` 的每个 component 增加 `custom_name`、`custom_uuid`、`pin_count`。

### 2.7 【P1】引脚顺序/偏移不可靠，且和 `.v` 端口序不一致

- 实例：
  - `Add8` 的 `input_pins` 顺序是 `[ci, in0, in1]`（ci 在 `(-1,-1)`），而 `TC_Add.v` 的端口序是 `(in0,in1,ci,...)`；
  - `Register8` 的 `clk/rst` 是 global 引脚，**不在** `input_pins` 里（我一开始以为丢了两个脚）；
  - 1 位输入 `Input1` 的 out 偏移，`pins` 报 `(1,0)`，但实际接线只认 `pos+(0,1)`（我用两种都试出来的）。
- **建议**：`pins` 每项直接给 `{name, kind, dir, offset}`，别让我从索引推。

### 2.8 【P1】自定义部件设计存盘会**丢弃多折线**

- **现象**：`wire points=[A,B,C,D]`（4 点折线）当场 `ok`，board 里也有 4 个点；但 `save` → 重新 `open` 后**那根线消失**。2 点直线不会丢。
- **影响**：我第一版 lane 布局（55 段折线）重载后全没，白干一轮。
- **建议**：保存时把折线规范化成线段集合（`[A,B],[B,C],[C,D]`）；或至少明确报错/丢弃时回 `ok:false`。

### 2.9 【P1】自定义部件“引脚重叠”会让整个元件静默作废

- **现象**：游戏 UI 黄字「同一个方格内有两个输入/输出端口。由于引脚重叠，当前元件将无法使用。」但**API 完全无感**（`place` 成功、`get_custom_pin_info` 正常返回）。
- **根因**：原型坐标 = 设计坐标 `/8` 且用**截断除法**（`x_p=(x_d+23)/8-2`、`y_p=(y_d+22)/8-1`），两个间距 <8 格的设计引脚会落到同一原型格。
- **影响**：我搭了两版 lane，都是“接好了但元件不可用”，直到你截图指出。
- **建议**：
  1. `get_custom_pin_info` 顺带返回 `overlaps: true`；
  2. `save` 自定义设计时校验原型引脚唯一性，冲突就 `ok:false` + 说出哪两个脚；
  3. 文档里把“暴露引脚间距必须 ≥8 格”写成硬约束。

### 2.10 【P1】坐标边界是硬编码的，且不同画布不一样

- 实测：沙盒板 `x −220..200`、`y −140..−240`；`architecture/new` `x −200..200`、`y −100..−200`；`component_factory` `x/y ∈ [−100,100]`。
- **影响**：我一开始以为 `cannot place at [0,-260]` 是「关卡已完成、只读」，白查了一轮。
- **建议**：
  1. `status` 里给 `bounds: {x0,x1,y0,y1}`；
  2. 越界时报 `out_of_bounds`，不要和「不可放置」共用一句话。

### 2.11 【P1】`can_place_components` 的 `campaign` 参数语义不明

- 签名 `can_place_components(dev, items, campaign)`，游戏自己传 `g.is_campaign`。实测 camp=true/false 对边界判定无影响，但文档没说它到底控制什么。
- **建议**：文档写清；或改成 `can_place_components(items)`，内部自己读 `g`。

### 2.12 【P1】没有「创建/编辑自定义部件」的 API

- 现状：必须先 `f.load_level("component_factory", "<名字>")` 才能进设计画布，且**新部件只能在 UI 里点创建**。
- 影响：我只能复用你已有的 `lane` / `a-in` / `a-read`；想新建 `col-sel` / `row-sel` 就只能到父级用 Mux8 拼（多花 12 个器件）。
- **建议**：`new_custom_component(name)`、`set_custom_pins(uuid, [...])`、`clone_component(id)`（#7 那项）。

### 2.13 【P2】`load_level` 之后偶发自动跳回 `level_map`

- **现象**：`f.load_level("sandbox","new 2")` 后 `status` 报 sandbox；下一个进程再连，已经在 level_map。
- **影响**：工具误判“没加载”，我加了 `ensure_sandbox()` 重试 4 次才稳。
- **建议**：`load_level` 返回 `entered:true`；或提供 `ensure_level(level, schematic)` 幂等命令。

### 2.14 【P2】相机不能稳定设置

- `get_node("/root/level/camera").position` 每帧被覆盖；`backend.set_camera_position` 无效；`g.camera_position` 有时生效有时不。
- 这轮 `tcb.setprop("g","zoom",3.0)` + `camera_position` **生效了一次**，前两次没生效。
- **建议**：官方 `cam(pos, zoom)` 命令（文档说有，实测不稳定），并给 `cam(fit=bbox)` 自动取景。

### 2.15 【P2】截图取的是旧帧 / 被标题挡

- 窗口最小化或失焦时 `get_viewport().get_texture().get_data()` 拿到的是旧画面（sha256 一样）。
- 需要外部 `ShowWindow(9)` + `SetForegroundWindow` 才刷新。
- 标题栏会盖住右上角，必须手动 `hide_title()`。
- **建议**：`shot` 内部先 show+focus+hide_title；或改成 offscreen 渲染（`Viewport` + `set_update_mode`）。

### 2.16 【P2】`delete` 没有撤销，误删只能靠备份文件

- 我误在沙盒跑 `--clear` → 31 器件删到 5 个。游戏自己的 `circuit_backup_0..4.data` 那时**全是删后状态**（都被覆盖了），最后是从 `architecture/new/circuit_backup_0.data` 手工拷回来的。
- **建议**：
  1. 破坏性命令（clear/delete 批量）前**强制**写一份 `circuit_pre_<timestamp>.data`，并保留 N 份不被轮转；
  2. 提供 `snapshot name` / `restore name`。

### 2.17 【P2】`backend.get_component(已删 id)` 直接 KeyError 杀进程

- **建议**：包装成返回 `null`。

### 2.18 【P2】没有 `netlist` 端点

- 我现在用本地脚本解析 `board` 的 418 根线自建网表，慢（一次解析 3~5 秒）且要自己处理“端点才接引脚”的规则。
- **建议**：桥侧直接回 `nets: [{id, pins:[{comp,pin}], wires:[...]}, ...]`，这是自检接线的刚需。

---

## 3. 仿真 / 建模层

### 3.1 【P0(推测)】组合环会让主线程卡死

- **现象**：带反馈的段接上后，`load_level` 之后的下一条命令再也不回。
- **推测**：仿真对组合环反复迭代求稳定值，不收敛。
- **建议**：仿真加迭代上限（例如 100 次）并标记 `oscillating:true`；桥侧对 `status` 做超时保护。

### 3.2 【P1】`tick` 必须走 `button_next._pressed()`

- 直接调 `f.tick()` 无效。文档已记，但建议给 `step(n)` 命令封装。

### 3.3 【P2】门数量会随连线增长，但 `budget` 全 -1

- 沙盒从 8184 → 20119 门；`budget` 返回 -1（无限），没法预判关卡上限。
- **建议**：给 `cost`（当前门数/延迟），文档说明沙盒无限。

---

## 4. 现在还能正常用的（别改坏）

- `status` / `board` / `pins` / `place`（内置件）/ `wire`（2 点段）/ `save` / `delete_ids` / `shot` / `load_level` / `evals` 批量表达式 —— 都稳定可用。
- `place_custom.py` 那条绕过路径（GDScript 字面量 uid）稳定可用。

---

## 5. 我现在的固定工作流（供你参考优化方向）

```bash
# 1. 保活 + 自动载入沙盒（解决 1.1 / 1.2 / 2.13）
python tools/tc_up.py

# 2. 分组接线（每组内部自动重试，解决 1.6）
python tools/mu_wire.py b_out | a_fb | sel_a | sel_b

# 3. 存档
python tools/tccmd.py save
```

如果插件能提供：**批量 wire + 稳定 color + 明确失败 + 自动探测目录 + ready 阻塞**，我这套本地脚本可以全部删掉，直接调插件。

---

## 6. 附：这次为绕过问题写下的本地工具（都可删）

| 文件 | 作用 | 对应绕过的问题 |
|---|---|---|
| `tools/tc_up.py` | 保活/重启/载入沙盒 | 1.1 1.2 1.3 2.13 |
| `tools/place_custom.py` | 用 GDScript 字面量 uid 放自定义件 | 2.1 |
| `tools/mu_wire.py` | 分组接线 + 每段重试 | 1.4 2.3 |
| `tools/netlist_tc.py` | 本地建网表 | 2.18 |
| `tools/design_report.py` | 打印设计内引脚/网表/悬空脚 | 2.18 |
| `tools/clear_wires.py` | 逐根删线（避开器件体） | 2.4 |
| `tools/lane_rebuild3.py` | 重建自定义部件（只用 2 点段） | 2.8 2.9 |

---

## 7. 处理结果（2026-12-01 修复轮）

> 以下改动已实现并做了针对性验证；未验证的会明确写「待验证」。验证环境=隔离副本 `tcdev5`（你的存档副本 + 打过补丁的 pck）。

| 编号 | 问题 | 处理 |
|---|---|---|
| 0-1 / 2.1 | `custom_id` 经 JSON 变 float，>2^53 失效 | ✅ **已修**：`place` 的 `custom_id` 现在接受**字符串**（`"5504552237293418089"`），桥内 `_uid()` 转 int；实测 `tcb._uid("5504…089")` 正确 |
| 0-2 / 2.2 | 线看不见、`color` 被忽略 | ✅ **已修（真因找到）**：`wire` 收到的折线若是「稀疏拐点」，后端算出的 render path 会退化成一个点 → 电线电气上通了但画不出来。现在桥内自动按格补点（densify），实测 `render_path = [[-9,0],[-4,0],[-4,10],[-9,10]]` 并正常显示；颜色取值 **0..11**（≥12 会让 `f.add_wire` 在 `g.pin_textures` 越界中断，线永久不可见），越界会直接报错 |
| 0-3 / 2.3 | `wire` 静默成功 | ✅ **已修**：建线后回读 schematic，未落盘返回 `{ok:false, reason:"not_stored"}`；端点不在引脚上返回 `connected:false`（线仍在，但提醒你没接上） |
| 0-4 / 1.1 | 桥目录在 `%APPDATA%` 与工作区之间漂 | ✅ **已修**：桥启动写 `WHERE`（实际目录）、`ready`（pid+时间）、`busy`（正在执行哪条命令）；`tc.py` 自动探测候选目录并读 `WHERE`；`game.py` 永远显式传 `TC_BRIDGE` |
| 0-5 / 1.4 | 每条命令回 55 KB board | ✅ 已修（上一轮）：board 默认不回，`board=true` 才回；`place`/`wire` 不再夹带 |
| 1.2 | 启动后 10~15 秒才挂桥 | ✅ **已修**：`ready` 不再在 `_ready()` 立刻写，而是等「backend/g/level 都存在 + 启动 4 秒后」由 `_process` 发布；`game.py --start` 阻塞到 `ready` 且 pid 匹配才返回 |
| 1.3 | 双实例互踢 | ✅ `--start` 先 `stop()` 并等进程真的退出（最多 8 秒） |
| 1.5 | 没有批量接口 | ✅ **客户端批量**：`tc.place_many(items)` / `tc.wire_many(segments)`。**注意**：桥内一次 tick 连续 commit 两根线会 `NilAccessDefect` 崩游戏，所以批量必须在客户端串行（这就是为什么不放进桥） |
| 1.6 | 超时不知是否执行 | ✅ 每个请求带 uuid，桥按 id 去重；`wire` 明确回 `created`；`busy` 文件告诉你是「游戏忙」还是「没启动」 |
| 1.7 | eval 能力窄 | ✅ **已修**：新增 `script` 命令 + 插件 `tc_eval` 的 `code` 参数，可在游戏内跑多行 GDScript（`func run(ctx)` 形式，可 `return` 值），语法错误只回 `parse error` 不崩游戏 |
| 1.8 | 卡死无看门狗 | ⚠️ 有 `busy` 标记 + 超时提示，没有真正的看门狗线程（GDScript 单线程） |
| 2.4 | delete 只认 pos | ✅ `delete` 现在同时接受 `pos` / `id` / `ids`，`delete_ids` 保留 |
| 2.5 | `pins` 混入地图节点 | ✅ **已修**：只返回当前板 schematic 里存在的组件（地图节点 `LevelGate` 已过滤） |
| 2.6 | 拿不到自定义件名字/uuid | ✅ **已实现**：`board` 里 `Custom` 组件新增 `custom_id`（字符串）与 `custom_name`（来自 `get_custom_components()`）。**待验证**（当前副本无自定义件） |
| 2.10 | 边界硬编码、报错含糊 | ✅ `status.bounds = {x0,y0,x1,y1}`（取关卡 `size`）；越界 `place` 返回 `reason:"out_of_bounds"`，与 `cannot_place` 分开 |
| 2.13 | `load_level` 会跳回地图 | ✅ 新增幂等命令 `ensure level=… schematic=…`（校验+重试，回 `entered/already`） |
| 2.17 | `get_component(已删 id)` 杀进程 | ✅ 新增 `getcomp id=…`：先查 schematic，不存在回 `{ok:false}`，不调 backend |
| 2.18 | 没有 netlist | ✅ 新增 `netlist`：按共享格子把线并成 net，回 `{nets:[{wires,pins}], net_count, dangling_ends}`；**引脚格用的是「板坐标+引脚偏移」**（之前用像素坐标算错过一次） |
| 2.7 / 2.8 / 2.9 / 2.11 / 2.12 / 2.14 / 2.16 | 引脚顺序、折线存盘丢失、引脚重叠、campaign 语义、自定义件 API、相机稳定、undo | ⏳ 未改代码：2.8/2.9 属于游戏自身行为（建议按文档规避）；2.14 `cam` 已有但未做 `fit=bbox`；2.16 有 `snapshot`（整目录快照），没有 `restore` |
| 3.1 / 3.2 / 3.3 | 组合环卡死、tick 走按钮、budget 全 -1 | 📄 已写进文档；未改代码 |

### 新增/变化命令速查

| 命令 | 变化 |
|---|---|
| `status` | + `bounds` |
| `place` | `custom_id` 支持字符串；越界回 `out_of_bounds`；`dev=true` 可改已通关关卡 |
| `wire` | 回 `created/sent/stored/connected_ends/connected`；失败给 `reason` |
| `delete` | 接受 `pos` / `id` / `ids` |
| `pins` | 只含当前板 |
| `board` | `Custom` 组件多了 `custom_id` / `custom_name` |
| `ensure` | 新：幂等载入关卡 |
| `netlist` | 新：网表 + 悬空端计数 |
| `getcomp` | 新：安全读组件（不存在不崩） |

### 客户端

- `tc.wait_ready()`、`tc.place_many()`、`tc.wire_many()`
- `game.py --start` 现在**等到桥真的可用**才返回；`--ready` 可单独检查
- 超时报错会区分：`game is busy with: …` / `bridge not ready - is the game running and patched?`

### 补充（同轮后续修复）

- **`wire` 的补点/densify**：传入拐点即可，桥会自动展开成逐格路径；斜线（同时改 x/y）直接报错。
- **颜色**：`color` 合法范围 `0..11`；越界立即返回 `{"ok":false,"error":"color must be 0..11"}`，不再静默产生「看不见但通着」的线。
- **多行脚本**：`tc.game('script', code='...')` 或插件 `tc_eval{code}`；代码以 `func run(ctx)` 执行，`ctx` 是桥节点（`ctx._o("backend")`、`ctx._board()`、`ctx._jsonify(x)`）。
- **客户端**：`tc.py` 现在每个请求带 uuid 并严格匹配响应 id，彻底消除「读到上一条 `res.json`」的错乱（这也是之前 `wire` 看起来时不生效的原因之一）。

### 颜色读回为 0 的真因（补充）

`schematic` 里一条线的布局是 **`[kind, points, color, error_state, comment]`**（`src/gd/main_scripts/input.gd` 的 `update_wires` 就是按这个顺序读的）。
写入一直是对的（`backend.add_wire(path, kind, color, error_state)` 把颜色存到 index 2），但 `board` 之前把 **`w[0]`（kind）当成 color** 报出来，所以读回永远是 0。
现在 `board` 的每根线返回 `{id, kind, points, color, error_state, comment}`；实测你那块沙盒的 60 根线颜色分布是 `9×15, 0×15, 8×12, 7×8, 5×5, 10×4, 1×1`，说明颜色本来就存住了。

### 新增安全护栏

`clear` / `delete` / `delete_ids` 在**已通关关卡**上默认拒绝执行：
```json
{"ok": false, "error": "clear on a completed level is permanent; pass force=true to allow it"}
```
原因：后端在已通关关卡上会拒绝删组件、却**允许删线**，于是 `clear` 会静默把线全删掉而组件还在。确实要清空就显式传 `force=true`。
