# 实战复盘：用桥接插件在沙盒里搭一个电子万年历

> 本文是**使用者视角**的完整项目经验：如何用本桥接插件（文件协议 + 游戏内 `TCBridge`）在
> 《Turing Complete》沙盒里程序化搭建一个复杂数字电路，并完成仿真、物理键盘联调、截图验收与存档备份。
>
> - 命令参考见 [README](../README.md)，工具/接线细节见 [DETAIL.md](DETAIL.md)，插件缺陷与修复记录见 [ISSUES.md](ISSUES.md)。
> - 本案例实测环境：**Turing Complete Build 10363006（对应 0.1059 Beta 系列，Godot 3.4.2 导出包）** + 本桥补丁（0.4.x），Windows 10/11，Node.js ≥ 20。
> - 目标存档：沙盒 **`shizhong 2 2`**（目录名含空格）。最终规模 **57 个元件 / 82 条线 / 20 个七段数码管**。
> - 本文是**项目实战复盘**（怎么搭、怎么备份恢复、怎么截图验收、踩了哪些坑）；桥的底层架构、完整命令与排错表以 [手册-底层架构与使用.md](手册-底层架构与使用.md) 为准，命令速查见 [README](../README.md) 与 [DETAIL.md](DETAIL.md)。

---

## 1. 项目成果与总体架构

在沙盒 `shizhong 2 2` 中实现了一个上电即走时的电子万年历：

- **自动对齐系统时间**：内置 `Timing` 元件输出 64 位微秒计数，经 `CLK_TIME` 换算出时/分/秒/毫秒/微秒，经 `CLK_DATE` 换算出年/月/日。
- **20 个数码管两排显示**：上排 8 位 `YYYY-MM-DD`，下排 12 位 `HH:MM:SS.mmm.uuu`；分隔符 `-`、`:`、`.` 用数码管之间的布局间距表达，不额外占用数码管。
- **键盘模拟外部中断调时**：使用游戏 IO 分类的 **Keyboard** 组件，`Enter` 进入调节、`Tab` 循环选字段、`+/-` 加减、`R` 一键恢复系统时间并继续走时。
- **单次按压锁存**：键盘自动重复/抖动产生的重复沿由 `KEY_BUSY` 锁存屏蔽，只有键盘释放脉冲才解锁，按一次只改变一个单位。

### 1.1 数据流

```text
Timing(64位微秒) ──► CLK_CTRL.SYS_US
Keyboard.out1(键码) ─► CLK_CTRL.KEY
Keyboard.out0(事件) ─► CLK_CTRL.STROBE（内部保留，当前 FSM 未使用）
Keyboard.out2(释放) ─► CLK_CTRL.UP（清除单次锁存）
                         │
                         ├─► CLK_CTRL.DISP_US (64位) = SYS_US + offset
                         ▼
                     CLK_TIME.US ──► H / M / S / MS / USEC
                         │
                         └─► DAYS ──► CLK_DATE ──► YEAR / MONTH / DAY
                                                                  │
   8 个 CLK_BCD（年/月/日/时/分/秒/毫秒/微秒）◄───────────────────┘
                         │ 4 位 BCD
                         ▼
              20 个 CLK_SEG（BCD→8 位段码）──► 20 个 SegmentDisplay
```

### 1.2 五个自定义元件（工坊元件）

| 元件 | 职责 | 内部要点 |
|---|---|---|
| `CLK_SEG` | 4 位 BCD → 8 位共阴段码 | 译码门阵列，段码表见 §5.3 |
| `CLK_TIME` | 64 位微秒 → 时/分/秒/毫秒/微秒/天数 | Divider 分频与加法链；构建时固化本机时区偏移 |
| `CLK_DATE` | 天数 → 年/月/日 | Hinnant 公历日期算法（约百条线，含闰年/大小月） |
| `CLK_BCD` | 16 位二进制 → 4 个 BCD 数字 | 千/百/十/个分频链 |
| `CLK_CTRL` | 键盘中断 FSM + 64 位偏移寄存器 | RUN/ADJUST 状态机、`KEY_BUSY` 锁存、`UP` 释放解锁 |

> 自定义元件的工厂 id（uid）在每个环境里不同，复现时以 `customs list` 返回值为准，不要照抄本文或旧脚本里的数字。

### 1.3 关于“外部中断后继续运行”的实现语义（如实说明）

游戏沙盒没有 CPU 停机式中断，本工程采用 **offset 修正模型**：`Timing` 始终连续走时，`CLK_CTRL` 维护一个 64 位 `offset`，显示时间 `DISP_US = SYS_US + offset`。进入调节态后修改 offset，显示时间被偏移覆盖；按 `R` 清零 offset 即恢复真实系统时间，`MODE` 回到 0 后继续走时。

它在功能上满足“按键调节 → 恢复 → 继续运行”，但调节期间底层系统计数并未冻结，被修改的是显示用的偏移量。若需要真正的“冻结-修改-恢复”，可把 `CLK_CTRL` 改成维护年/月/日/时/分/秒字段的日历 FSM（可复用 `CLK_DATE` 的 Hinnant 转换）。

---

## 2. 环境准备与客户端封装

### 2.1 桥与目录

1. 按 [README](../README.md) 安装游戏侧补丁与插件，启动游戏进入任意沙盒。
2. 桥在 `%APPDATA%\Godot\app_userdata\Turing Complete\tcbridge\` 下维护 `cmd.json` / `res.json` / `ready` / `boot.log` / `tcbridge.log` / `shot.png`。
3. 桥是**文件协议**：客户端写 `cmd.json`，桥轮询执行后写 `res.json`。因此**同一存档同时只能跑一个控制客户端**，两个客户端会抢命令文件。

### 2.2 最小 Node 客户端

插件自带 `plugin/lib/bridge.js`（`Bridge` 类）与 `plugin/lib/route.js`（`absolutePins` / `pinDir` / `routeCells` / `blockedCells` / `bounds`）。一个可复用的封装大致如下（路径按自己的解压目录调整，ESM 导入 Windows 绝对路径要用 `file:///` URL）：

```js
import { Bridge } from 'file:///D:/<插件解压目录>/plugin/lib/bridge.js'
import { absolutePins, pinDir, routeCells, blockedCells, bounds } from 'file:///D:/<插件解压目录>/plugin/lib/route.js'

const BRIDGE_DIR = process.env.APPDATA + '/Godot/app_userdata/Turing Complete/tcbridge'
const bridge = new Bridge({ dir: BRIDGE_DIR, timeoutMs: 45000 })
const cmd = (name, args = {}) => bridge.cmd(name, args)
const sleep = ms => new Promise(r => setTimeout(r, ms))

const status = async () => (await cmd('status')).status
const board  = async () => (await cmd('board', { board: true })).board
const pins   = async () => (await cmd('pins')).pins
const evalOne = expr => bridge.evalOne(expr)
```

> `board` 默认不回完整数据，需要显式 `board:true`；`pins` 只返回当前板上的元件引脚（地图节点已过滤）。

### 2.3 只读侦察顺序（每次接手先做）

```js
console.log(await status())   // schematic / tick / components / wires / errors
console.log((await board()).components.map(c => [c.id, c.kind, c.pos, c.comment]))
console.log((await pins()).length)
```

先确认 `schematic` 是目标存档、`errors` 为空、元件/线数量与预期一致，再做任何写操作。重连或重开游戏后，元件 `id` 与引脚索引可能变化，**一律按 `comment` / `custom_name` / `custom_id` 匹配，不要硬编码 id 或端口序号**。

---

## 3. 推荐工作流

复杂电路不要一上来就全清重建。推荐顺序：

1. **备份**：关闭游戏或在游戏内保存后，整目录复制目标存档（见 §9.1）。
2. **只读侦察**：`status` / `board` / `pins`，摸清现有元件、坐标、引脚与接线。
3. **先做工坊元件**：在 `component_factory` 里逐个搭建并自测 `CLK_SEG / CLK_TIME / CLK_DATE / CLK_BCD / CLK_CTRL`，用 `customs refresh` 落盘。
4. **顶层总装**：在沙盒里放置元件、用 `wire`/自动布线连接，分批提交并随时 `save`。
5. **仿真验证**：停止态用 `tick` 逐拍推进 + `observe` 读引脚；运行态用 `run`/`press`。
6. **物理键盘联调**：用 `evalOne` 周期采样键盘与 FSM 引脚，配合手机闹钟对照系统时间。
7. **截图验收**：顶层总览 + 左上数码管特写 + 五个工坊元件内部总览（见 §8）。
8. **交付与迁移**：整理存档目录、工坊目录、脚本与截图，写清复现步骤。

---

## 4. 桥命令与客户端函数速查

| 桥命令 `cmd(name, args)` | 作用 | 封装/注意 |
|---|---|---|
| `status` | 当前关卡、schematic、tick、元件/线数、errors | 每次接手先调 |
| `board` `{board:true}` | 元件（id/kind/pos/comment/custom_id）与导线 | 默认不回完整 board |
| `pins` | 每个元件的引脚绝对坐标、方向、偏移 | 接线端点必须取自这里 |
| `open` `{level:'sandbox', schematic:'名'}` | 打开沙盒存档（不保存） | 封装 `openSandbox(name)`，后接 sleep |
| `place` `{kind,pos:[x,y],comment,dev:true,custom_id}` | 放元件 | `custom_id` 用**字符串**（>2^53 精度）；`dev:true` 强制可编辑 |
| `wire` `{points:[[x,y],…]}` | 画导线（自动补点 densify，≤120 点） | 端点必须落在引脚格；失败看 `ok/reason/connected` |
| `route` `{from:[x,y],to:[x,y]}` | 桥侧自动绕线 | 复杂拓扑建议客户端 BFS 路由（见 §5.2） |
| `delete` `{ids:[…],force:true}` / `{pos:[x,y]}` | 按 id 或坐标删元件/线 | **删元件不级联删线**，见 §9.2 |
| `clear` `{force:true}` | 清空电路（保留关卡固定元件） | 对 Custom 链可能空转，见 §9.3 |
| `tick` / `run` `{max_ticks}` | 离散推进 / 连续跑到上限 | 停止态 `tick` 可靠；`run` 走游戏按钮 |
| `reset` | `f.reset_level(true)` 仿真复位 | **只复位仿真状态，不删电路、不写盘** |
| `press` `{path:'/root/…'}` | 调 UI 节点 `_pressed()` | 运行/停止按钮用它 |
| `observe` `{ids:[…]}` | 读元件引脚当前值 | 封装 `observe(ids)` |
| `save` | 保存当前 schematic | 客户端 `wires()` 末尾会自动 save |
| `cam` `{pos:[x,y],zoom:[z,z]}` / `{clear:true}` | 强制相机 / 解除强制 | 每帧生效、返回滞后一帧，见 §8.1 |
| `shot` `{path}` | 截 viewport（内部 flip_y） | 窗口最小化时会得到黑图，见 §8.2 |
| `customs` `{action:'list'|'open'|'create'|'refresh',name}` | 工坊元件列表/打开/新建/刷新 | 截图只 `open`，不要用会 `clear` 的封装，见 §6 |
| `snapshot` | 快照 schematics 目录 | 破坏性操作前可先打快照 |
| `eval` / `call` / `script` | 游戏内表达式 / 调用 / 多行 GDScript | `evalOne` 走 Expression，不支持 JS `JSON` 全局与多语句 |

> 0.4.x 还提供 `configure`（批量改元件参数并重编译）、`input`（按组件 id 设输入）、`net-route`（客户端网络路由）等命令，详见 [手册-底层架构与使用.md](手册-底层架构与使用.md) 与 `plugin/lib/net-route.js`。

> 客户端批量：`bridge.batch(ops)` 可一次提交多条命令，但**桥内一次 tick 连续 commit 两根线可能触发 `NilAccessDefect` 崩游戏**，因此批量接线在客户端串行分批（例如每批 12 条）更稳。

---

## 5. 坐标、引脚与自动布线

### 5.1 网格坐标与世界像素

- 元件 `pos` 与引脚偏移使用**网格坐标**；相机 `cam.pos` 使用**世界像素 = 网格坐标 × 20**。
- `pins()` 返回的引脚 `pos` 是元件局部偏移，需用 `absolutePins(pin)` 换算成板上绝对格坐标；导线端点必须是**引脚格**，不是元件中心。
- 引脚方向用 `pinDir(pin, absPos)` 判断，路由首步要沿引脚朝外方向离开，末步反向进入。

### 5.2 客户端 BFS 路由（推荐）

插件 `route.js` 提供 `blockedCells(pins)`（元件本体为障碍）、`bounds(pins, margin)`（画布边界）、`routeCells(a,b,blocked,box,opts)`。本项目的做法是：

1. 用 `link(si, sp, ti, tp)` 登记“源元件 id + 源引脚序号 → 目标元件 id + 目标引脚序号”；
2. `wires()` 内对每条链接取 `absolutePins` 端点与 `pinDir`，调用 `routeCells` 求路径；
3. 每 12 条一批 `bridge.batch` 提交 `wire`，任一失败即抛错；
4. 全部成功后 `cmd('save')`。

游戏允许导线交叉，路由只需绕开元件本体；首/末步通过 `forbidFirst` 与 `enterFrom` 强制从引脚向外/向内。

### 5.3 数码管段码与引脚语义

`SegmentDisplay`：`pin0` = 1 位使能，`pin1` = 8 位段码总线；共阴接法 `bit0=a … bit6=g、bit7=dp`，段码表：

```js
export const SEG = [0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07, 0x7F, 0x6F]
//                   0     1     2     3     4     5     6     7     8     9
```

20 个数码管紧凑放在左上角两排，20 个 `CLK_SEG` 解码器稀疏排在下方 5×4 网格；**数码管与解码器不要求位置一一对应**，只要电气连接正确即可。

---

## 6. 自定义元件（工坊）流程

1. `customs list` 查看已有元件与 uid。
2. 新建用 `customs create name`，打开已有用 `customs open name`；`customs refresh name` 保存并返回最新 uid。
3. 工坊画布坐标范围与沙盒不同（实测约 `x/y ∈ [-100,100]`），取景要按当前 `pins()` 动态计算，不能套用沙盒边界。
4. 实例化到顶层后，用 `customPorts(instanceId, customId)` 把引脚序号映射成端口标签（内部用 `backend.get_custom_pin_info(uid)` 读标签），避免硬编码索引：

```js
const ps = (await cmd('pins')).pins.find(p => p.id === instanceId)
const info = await bridge.evalOne('backend.get_custom_pin_info(' + customId + ')')
// 对 in/out 逐脚用 (pos[0]+15):(pos[1]+15) 作为 key 取 info.pins[key][0] 标签
```

5. **uid 一律按字符串传递**：超过 2^53 的整数经 JSON 数字会丢精度，导致 `place Custom` 失败。
6. 工坊内两个输入/输出引脚若落在同一原型格会“引脚重叠”，元件静默作废（API 不报错）；设计引脚间距要足够（经验上设计坐标间距 ≥ 8 格）。
7. 工坊内多折线保存后可能丢失，优先用两点段或依赖桥的自动补点（densify）；保存后重开校验线数。
8. **截图/查看工坊时只发 `customs open` + `cam` + `shot`，不要调用会执行 `clear` 的封装**（例如某些 `factoryStart` 封装对已存在元件会先 `clear` 画布）。拍完务必 `openSandbox('shizhong 2 2')` 回到顶层，避免后续命令落在工坊画布。

---

## 7. 仿真、键盘联调与验收

### 7.1 仿真推进

- 停止态：`tick` 离散推进最稳定，配合 `observe` 读引脚值做逐拍断言。
- 运行态：`run {max_ticks}` 或 `press` 点运行按钮；`reset` 只复位仿真，不删电路。
- 沙盒没有 `Register1` 元件类型，`place kind=Register1` 会让后端抛未处理异常并退出游戏；1 位延迟请用合法类型、`Register8` 或组合逻辑实现。

### 7.2 IO Keyboard 扫描码（未勾“字符模式”，本机实测）

| 按键 | 扫描码 | 功能 |
|---|---|---|
| Enter | 53 | 进入调节态 `MODE=1` |
| Tab | 27 | 循环选择字段 0→7 |
| `+` / `=` | 95 | 当前字段加 1 个单位（仅调节态） |
| `-` / `_` | 93 | 当前字段减 1 个单位（仅调节态） |
| R | 31 | offset 清零、回到 `MODE=0` 正常走时 |
| Esc | 0 | **不绑定**：连点会退回标题界面 |

释放码 = 扫描码 + 256。Keyboard 组件引脚：`in0`（Read next，接常高使能）、`out0`（事件）、`out1`（键码）、`out2`（按键释放脉冲）。

### 7.3 单次按压锁存（KEY_BUSY + UP）

`out1` 在一次物理按压期间可能因自动重复、抖动或脉冲间隙回 0 产生多个有效沿。`CLK_CTRL` 内用一个 `Register8 KEY_BUSY` 锁存：

1. 有效键码白名单经边沿检测得到 `keyRise`；
2. `trigPulse = keyRise AND (KEY_BUSY==0)`，首次按下触发一次写操作并把 `KEY_BUSY` 置 1；
3. 按住期间后续重复沿被屏蔽；
4. 只有释放脉冲 `out2 -> UP` 把 `KEY_BUSY` 清 0，下一次按压才会再次触发。

### 7.4 字段与单位

`Tab` 循环 field 0..7，对应微秒单位：

| field | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 |
|---|---|---|---|---|---|---|---|---|
| 字段 | 微秒 | 毫秒 | 秒 | 分 | 时 | 日 | 月 | 年 |
| 单位(us) | 1 | 1000 | 1e6 | 60e6 | 3.6e9 | 86.4e9 | 2.592e12 | 31.536e12 |

### 7.5 验收方法

- **走时对照**：手机闹钟/系统时钟对照数码管，确认年月日时分秒毫秒微秒一致（时区在构建 `CLK_TIME` 时固化为本机 UTC 偏移，换时区需重建该工坊元件）。
- **调时步进**：物理键盘逐字段 `+/-`，每次精确变化 1 个单位；`Tab` 循环；`R` 恢复后继续走时。
- **只读健康检查**：重开存档后核对元件/线数、`CLK_CTRL` 端口标签、`MODE=0` 时 `DISP_US` 直通 `SYS_US`。
- **事件采样**：用 `evalOne` 周期批量读取键盘与 FSM 引脚，信号变化时打印 JSON 行并落盘，再离线解析按键/offset 变化帧。采样期间不要同时跑第二个控制客户端。

---

## 8. 相机与截图

### 8.1 相机强制与取景公式

- 桥的 `cam` 命令每帧强制 `/root/level/camera` 的 `position/zoom`，**命令返回值滞后一帧**；稳妥做法是同一组 `pos/zoom` 发两次，中间 `sleep` 约 0.8–1.5 s 再 `shot`。
- 本 Build 实测相机语义与 Godot 默认相反：**`z` 越大视野越广**（`z=0.13` 会放大到空白，`z≈8–12` 才能拍全板）。经验可见网格宽约 `96*z`、高约 `54*z`（基于 16:9 视口，窗口比例不同需重新校准）。
- 全板取景不要一次赌一个值：先按 `pins()` 动态算所有引脚/元件面积的包围盒中心 `cx,cy`，再拍两档候选 `z`（例如 9.8 / 11.5），`Read` 图片确认无裁切后定稿。
- 拍完发 `cam {clear:true}` 解除强制，避免相机停在极端值。

### 8.2 窗口最小化会截到纯黑图

游戏窗口最小化或失焦时，`get_viewport().get_texture().get_data()` 可能返回纯黑 PNG（实测三张黑图都是 5049 字节），但桥 `status` 正常、相机参数也正确。排查顺序：

1. `Get-Process Turing Complete` 看 `MainWindowHandle` 与 `Responding`；
2. 用 Win32 `IsIconic(hWnd)` 判断是否最小化；
3. 最小化时 `ShowWindowAsync(hWnd, 9)`（`SW_RESTORE`）+ `SetForegroundWindow(hWnd)`，等待 1–2 s 再拍；
4. `shot` 前确保桥已 `hide_title()`，否则标题栏会遮挡右上角。

### 8.3 工厂内部总览

对五个工坊元件逐个 `customs open name` → `sleep` 等待加载 → 用当前 `pins()` 包围盒取景（工厂画布 `z` 通常 2.5–4.5）→ 二次 `cam` + `shot`。**全部拍完必须 `openSandbox('shizhong 2 2')` 回到顶层**，否则下一条命令仍落在最后打开的工坊画布。

### 8.4 本项目截图清单

- `ov-top.png`：顶层全板总览（z≈11.5，含全部元件与布线）。
- `ov-displays-left.png`：左上角两排数码管紧凑特写（z≈1.15，pos 对准左上簇）。
- `ov-seg.png` / `ov-time.png` / `ov-date.png` / `ov-bcd.png` / `ov-ctrl.png`：五个工坊元件内部总览。

---

## 9. 踩坑与红线清单（使用者视角）

### 9.1 写操作限定目标存档，操作前先备份

- 所有 `open/clear/save/delete` 只允许作用于目标存档 `shizhong 2 2`；**绝不 `open/clear/save` 同名近似存档 `shizhong 2`**，也不要动 `shizhong 2 2 2`、`shizhong 2.polluted-*` 等副本。
- 备份用整目录复制（Windows `robocopy`，退出码 0/1 为成功，≥8 才是失败）：

```powershell
robocopy "<live>\schematics\architecture\shizhong 2 2" `
         "<backup>\shizhong 2 2" /E /NFL /NDL /NJH /NJS /NP
```

- 恢复时反向 `robocopy` 备份目录覆盖 live，再 `openSandbox` 重载并做只读核对（元件/线数、`errors`、关键端口）。

### 9.2 `delete_ids` 删元件不级联删线

`delete_ids` 删除数码管/元件后，旧导线会残留在原引脚位置形成悬空端点（本项目曾因此从 76 条线涨到 124 条，含大量重复/悬空端点）。安全顺序：

1. 先 `delete_ids` 删除元件；
2. 再在悬空导线末端用 `delete {pos:[x,y]}` 逐段清线；
3. 每删一条都用返回结果里的 `wires` 白名单校验，若命中非目标主干立即停止并 `throw`，避免误删共线主干（按路径点 `delete` 可能一次簇删整根共线总线）；
4. 清完再放置新元件、重接导线。

### 9.3 `clear` 对 Custom 链可能空转并污染存档

全清重建时，`clear` 可能在一批 Custom 元件上反复计数却删不掉，且 `clear` 自动保存会把干净的 `circuit.data` 覆盖成很小的污染文件。遇到 `deleted` 计数跑满但元件仍在，**不要反复重跑全清**：立即用 §9.1 的 `robocopy` 备份恢复，`openSandbox` 重载回到已知干净基线，再改用增量脚本（先删元件、再清悬空线、再放置接线）。

### 9.4 重开后 id 与引脚索引会变

重开/重连后元件 `id`、Custom 端口序号可能重新排列。脚本里不要硬编码 `id` 或端口下标；用 `comment`（如 `CLK_CTRL`、`D_year_THOUSANDS`）、`custom_name`、`custom_id` 匹配元件，用 `customPorts` 实时映射端口标签。

### 9.5 非法元件类型会崩游戏

游戏没有 `Register1` 类型，`place kind=Register1` 会让 Nim 后端抛未处理异常并退出游戏。放置前先确认 `status`/`budget` 允许的类型；1 位存储用 `Register8` 或组合逻辑替代。

### 9.6 不要并发两个控制客户端

桥是文件协议，两个 Node 客户端同时写 `cmd.json` 会互相抢命令、读到上一条 `res.json`。桥超时先按顺序排查：游戏进程是否存活（`Get-Process *Turing*`）、`tcbridge.log` 末尾、`ready`/`busy` 文件；确认上一条写操作是否已生效后再决定是否重试，避免重复建线/重复放件。

### 9.7 键盘必须用 IO Keyboard 组件

普通按键/输入元件不能替代 IO 分类的 **Keyboard**。未勾字符模式时输出扫描码（见 §7.2），释放脉冲在 `out2`；用 `KEY_BUSY + UP` 锁存屏蔽自动重复。`Esc`（扫描码 0）连点会退回标题界面，不要绑定。

### 9.8 数码管布局与段码

- `SegmentDisplay` 使能接 `pin0`、段码接 `pin1`；共阴段码表见 §5.3。
- 数码管紧凑放左上角、`CLK_SEG` 稀疏排布即可，位置不必一一对应；分隔符靠间距表达，本项目未驱动小数点 `dp`。

### 9.9 时间与时区的固有局限

- `Timing` 输出 64 位微秒，`CLK_TIME` 在**构建工坊元件时**按本机 UTC 偏移固化；更换时区后需重建 `CLK_TIME` 工厂。
- 月固定按 30 天、年固定按 365 天的微秒线性 offset 实现，不是日历精确的 28–31 天/闰年加减；精确日历加减需字段级 FSM（可复用 `CLK_DATE` 的 Hinnant 转换）。
- `MODE=0` 正常运行时 `+/-` 被门控，须先按 `Enter` 进入调节态；`R` 恢复后回到 RUN。
- 微秒/毫秒字段（field 0/1）建议在物理键盘上再做一次单独步进验证。

### 9.10 公开仓库与凭据安全

- 推送前 `git status` 确认只暂存目标文档，**不要夹带本地调试改动**（例如 `game-patch/bridge/tcbridge.gd` 的未提交修改）。
- **不要把访问令牌（PAT）写进 `remote URL`、`.git/config`、任何文件、日志或文档**；优先使用系统凭据管理器里已有的 GitHub 凭据。
- 若必须用令牌一次性推送，用 `git -c http.extraHeader="Authorization: Bearer <token>"` 临时传入，或用一次性 `GIT_ASKPASS`，推送后立即在 GitHub 撤销/轮换该令牌（令牌若出现在聊天记录里应视为已泄露）。

---

## 10. 可复现脚本与构建顺序（项目本地模板）

下列脚本是本项目工作目录里的 Node ESM 工具，可作为模板按自己的路径与存档名调整；它们通过 `plugin/lib/bridge.js` 与桥通信。

```powershell
# 工作目录：项目脚本目录（含 clock-lib.mjs）
node build_seg.mjs          # CLK_SEG 工坊
node build_time.mjs         # CLK_TIME 工坊（构建时读本机 UTC 偏移）
node build_date.mjs         # CLK_DATE 工坊（Hinnant 公历算法）
node build_bcd.mjs          # CLK_BCD 工坊
node build_ctrl.mjs build   # CLK_CTRL 工坊（含 UP 释放锁存）；严禁 test，test 会操作 shizhong 2
node build_top.mjs          # 打开并清空重建目标沙盒，总装并保存（重跑前先备份）
```

只读验证与采样：

```powershell
node list_board.mjs         # 列出元件 id/kind/pos/comment/custom_id 与线数
node health_copy.mjs        # 打开副本核对元件/线数、CTRL 端口、MODE=0 直通
node kb_sample5.mjs 240000  # 后台采样 240000 ms（参数单位毫秒），自动确保运行并聚焦键盘
node parse_kb_events.mjs <采样输出 txt>   # 提取按键/offset 变化帧
node verify_relayout3.mjs   # 终检悬空线、每个数码管端点计数与坐标
```

截图：

```powershell
node shot_left_final.mjs    # 左上两排数码管特写（z≈1.15）
node shot_final_top.mjs     # 顶层全板候选 zoom（z≈9.8 / 11.5）
node shot_factory_all.mjs   # 五个工坊内部总览，拍完回到目标沙盒
```

> `build_top.mjs` 会 `clearBoard` 重建副本，重跑前务必按 §9.1 备份；`build_ctrl.mjs test` 这类历史测试入口可能操作错误存档，禁止在目标存档上使用。

---

## 11. 存档迁移与交付物

- 顶层存档：`%APPDATA%\Godot\app_userdata\Turing Complete\schematics\architecture\shizhong 2 2\`（`circuit.data`、`sandbox/`、`circuit_backup_*.data`）。
- 五个工坊元件：`schematics\component_factory\CLK_SEG`、`CLK_TIME`、`CLK_DATE`、`CLK_BCD`、`CLK_CTRL`。
- 迁移：关闭游戏，把 `shizhong 2 2` 复制到目标机器的 `schematics\architecture\`，把五个 `CLK_*` 复制到 `schematics\component_factory\`；工坊 uid 与本机存档绑定，若目标机器已存在同名元件，以 `customs list` 为准重新关联。
- 交付物建议包含：顶层存档 + 五个工坊存档、构建/验证/截图脚本、本说明文档、顶层与工坊截图、键盘联调事件记录。

---

## 12. 参考

- 仓库 README（安装、13 个插件工具、桥命令协议、三条必知）：[README.md](../README.md)
- 深度手册（游戏底层架构、桥协议、全部命令、排错表）：[手册-底层架构与使用.md](手册-底层架构与使用.md)
- 工具与接线细节：[DETAIL.md](DETAIL.md)
- 插件缺陷与修复状态（矩阵项目实测）：[ISSUES.md](ISSUES.md)
- 纯插件包上传 GitHub 的注意事项：[GITHUB_UPLOAD_CN.md](GITHUB_UPLOAD_CN.md)
- 不装 DSH 也能用的命令行客户端：`examples/tccmd_client.py`
- 完整自动搭建示例：`examples/solve_not_gate.py`
- 桥命令的最终行为以游戏内 `game-patch/bridge/tcbridge.gd` 实现为准；本文记录的是 Build 10363006（0.1059 Beta 系列）/ Godot 3.4.2 上的实测结果，不同版本的命令与相机语义可能有差异，复现时以 `status` / `pins` 实测为准。
