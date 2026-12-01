# dsh-turing-complete

让 AI 助手（DeepSeek Harness）**直接接管《Turing Complete》**：读关卡状态、看/改电路、自动跑测试直到通关。
不需要截屏、不需要模拟鼠标键盘，所有操作都走游戏自己的电路 API，效果和手动搭的电路完全一致。

> An agent plugin + in-game bridge that lets DeepSeek Harness read and operate *Turing Complete*:
> place components, route wires, tick the level's own tests, and check completion — all through the
> game's own board API, no screen scraping and no synthetic mouse input.

```
        ┌──────────────┐   cmd.json    ┌──────────────────────────┐
        │ DSH 插件      │ ───────────▶ │ 游戏内 TCBridge (GDScript) │
        │ tc_* 工具     │ ◀─────────── │ 轮询文件、调用后端 API      │
        └──────────────┘   res.json    └──────────────────────────┘
                                             │  backend.dll (Nim GDNative)
                                             ▼  游戏自己的电路/关卡接口
```

## 特性

- **读状态**：当前关卡、tick、输入/输出、是否通关、错误信息、元件预算、关卡目录（84 关，含中文标题）
- **改电路**：放置/删除元件、画导线（含自动布线 `route`）、批量 `tc_build`
- **跑测试**：按游戏自己的“下一 tick”按钮推进，自动等到 0.5 s 的结算计时器，识别通关/失败
- **可观测**：`tc_board` 打印元件与引脚坐标，`tc_eval` 可在游戏内执行任意 GDScript 表达式
- **不碰内存、不注入 DLL**：只给 `.pck` 加两个脚本文件，随时可 `uninstall.py` 还原

## 目录

```
turing-complete/
├── plugin/                 # DSH 插件（9 个工具）
│   ├── index.js lib/ locale/ docs/ icon.svg
│   ├── package.json
│   └── cordis.patch.yml    # 插件行配置（gameDir 需要你填）
├── game-patch/             # 游戏侧补丁
│   ├── install.py          # 给 .pck 打补丁（自动备份 .pck.orig）
│   ├── uninstall.py        # 还原原始 .pck
│   ├── pck.py              # Godot v1 pck 读写（无第三方依赖）
│   └── bridge/tcboot.gd, tcbridge.gd
├── examples/
│   ├── tccmd_client.py     # 不装插件也能用的命令行客户端
│   └── solve_not_gate.py   # 完整示例：自动搭出非门并跑通关（需要一个未完成的门级关卡）
├── docs/DETAIL.md          # 工具/命令细节
├── docs/ISSUES.md          # 已知问题全清单 + 修复状态（实测记录）
├── LICENSE
└── README.md
```

## 环境要求

| 项目 | 要求 |
|---|---|
| 游戏 | Turing Complete（Steam 版 / 0.1059 Beta 已验证），**Godot 3.4.2 导出包** |
| 系统 | Windows 10/11（桥用 GDScript，理论上其他平台也可，但安装脚本按 Windows 路径写） |
| 插件 | DeepSeek Harness（DSH），Node.js ≥ 20 |
| 存档 | 建议先备份 `%APPDATA%\Godot\app_userdata\Turing Complete` |

> 补丁只改 **本地 pck 文件**，不改 exe、不改存档格式；卸载后游戏与正版完全一致。请使用自己拥有的游戏副本。

## 一、安装游戏侧补丁

```bat
cd game-patch
python install.py --game "D:\Steam\steamapps\common\Turing Complete"
```

- 第一次运行会把原始包备份成 `Turing Complete.pck.orig`（约 267 MB），之后的修改都以它为准；
- 安装完成后启动游戏，桥会在
  `%APPDATA%\Godot\app_userdata\Turing Complete\tcbridge\` 下创建 `cmd.json/res.json/boot.log`；
- 不填 `--game` 时会尝试几个常见 Steam/开发路径；
- 想先看会做什么：加 `--dry-run`；
- 还原：`python uninstall.py --game "…\Turing Complete"`。

安装脚本做三件事：给 `res://level scene.tscn` 加一个 `TCBoot` 节点、把 `tc/tcboot.gd` 与 `tc/tcbridge.gd`
写进包、重新计算目录与校验。原包中其他 3969 个文件字节不变。

## 二、安装 DSH 插件

1. 把本仓库的 `plugin/` 目录复制成 `<你的工作区>/plugins/turing-complete/`
2. 在 DSH 里启用这行插件（两种方式任选）：
   - 用 `plugin_manager` 的 `install_bundle`，target 指向该目录；或
   - 手动确认 `plugins/turing-complete/cordis.patch.yml` 已经被 profile 的 `cordis.yml` 引用
3. 修改配置里的 `gameDir`（必填）：

```yaml
- insert:
    - id: turing-complete
      name: dsh-turing-complete
      config:
        gameDir: D:/Steam/steamapps/common/Turing Complete   # ← 改成你的路径
        bridgeDir: ""        # 留空 = %APPDATA%/Godot/app_userdata/Turing Complete/tcbridge
        exe: Turing Complete.exe
        timeoutMs: 30000
```

4. 改完配置后重载插件（关掉再打开一次该插件行），工具列表里会出现 `tc_status` 等 9 个工具。
5. `tc_process start` 启动游戏，然后 `tc_status` 应该能读到关卡。

> 如果游戏已经用别的方式启动，只要它带着补丁（有桥），插件同样能连上。

## 三、工具一览

| 工具 | 作用 |
|---|---|
| `tc_status` | 关卡、tick、输入/输出、通关、预算、是否连上 |
| `tc_levels` | 关卡目录（all / incomplete / complete），含解锁元件 |
| `tc_open` | 打开关卡（可指定电路图名） |
| `tc_board` | 读元件、引脚绝对坐标、导线 |
| `tc_build` | 批量操作：clear / place / wire / route / delete |
| `tc_run` | 连续 tick，直到通关或失败 |
| `tc_eval` | 在游戏内执行 GDScript 表达式（调试用） |
| `tc_process` | start / stop / restart / status / install（重装 pck） |
| `tc_save` | 保存进度，可选截图 |

典型流程：

```
tc_status                     # 现在在哪个关卡
tc_open    level=not_gate     # 切关卡
tc_build   clear=true ops=[{op:"place",kind:"Nand",pos:[-1,0]},
                           {op:"route",from:[-12,0],to:[-2,-1]},
                           {op:"route",from:[-2,1],to:[-2,-1]},
                           {op:"route",from:[1,0],to:[12,0]}]
tc_run     untilComplete=true
```

## 四、不用插件也能用（脚本/CI）

`examples/tccmd_client.py` 只需要 Python 3，直接读写桥的命令文件：

```bat
python examples\tccmd_client.py status
python examples\tccmd_client.py open level=not_gate
python examples\tccmd_client.py place kind=Nand pos=[-1,0]
python examples\tccmd_client.py wire points=[[-12,0],[-11,0],[-2,-1]]
python examples\tccmd_client.py eval "g.tick"
```

桥目录可用环境变量 `TC_BRIDGE` 覆盖（多开/隔离存档时很有用）。

## 五、桥命令参考（cmd 协议）

请求：`{"op":"cmd","cmd":"board"}`，回复：`{"ok":true,"results":[…]}`。
另外还有 `{"op":"eval","expr":"…"}`、`{"op":"call",…}` 和批量 `{"ops":[…]}`。

| cmd | 说明 |
|---|---|
| `status` / `levels` / `board` / `pins` / `budget` | 读状态 |
| `open level=… schematic=…` | 打开关卡 |
| `place kind=… pos=[x,y] rot=0 [custom_id=…]` | 放元件 |
| `wire points=[[x,y],…]` | 画导线（≤120 点，自动刷新） |
| `route from=[x,y] to=[x,y]` | 自动绕线 |
| `delete pos=…` / `delete_ids ids=[…]` | 删除 |
| `clear` | 清空电路（保留关卡固定元件） |
| `tick` / `run max_ticks=…` | 推进测试 |
| `reset` / `complete` / `save` | 重置 / 强制通关 / 存档 |
| `press path=/root/…` | 调用按钮的 `_pressed()` |
| `cam pos=[x,y] zoom=[z,z]` / `shot path=…` | 相机与截图 |
| `snapshot` | 快照存档里的 schematics 目录 |

## 六、已知限制（重要）

1. **已通关关卡默认只读**（游戏自身的 campaign 规则）：`place`/`delete` 会被拒绝。
   做实验可以传 `dev=true`（`place`/`tc_build` 的 ops 里都支持），桥会临时把该关卡当 playground 处理；
   这会让关卡状态不再计入正常流程，用完重开游戏即可恢复。
2. **导线最多 120 个点**，超出的尾部会被后端静默截断。
3. **同一个存档同时只开一个游戏实例**（桥是文件协议，多开会抢命令文件）；做实验请复制一份游戏目录 + `APPDATA`。
4. 不要在游戏崩溃后直接重开：可能留下半写入的 `circuit.data`，导致读档卡死；删掉该关卡的 `schematics/<关卡>` 目录即可恢复。
5. 极少数操作会让 Nim 后端抛异常并退出（例如对已删除的元件调用 `get_component`）；插件已规避这些调用。
6. 目前按 **Godot 3.4.2 / 0.1059 Beta** 的 pck 与场景结构验证；其他版本需要改 `install.py` 里的锚点字符串。

## 七、开发

改桥脚本 `game-patch/bridge/tcbridge.gd` 后重新打包：

```
python game-patch/install.py --game "D:\…\Turing Complete"
```

该脚本总是从 `Turing Complete.pck.orig` 重建，所以可以反复运行。
调试时建议复制整份游戏到另一个目录（exe + 所有 dll + pck），并用环境变量隔离存档：

```
set APPDATA=D:\tcdev\appdata
set TC_BRIDGE=D:\tcdev\bridge
```

`tcbridge.gd` 支持 `TC_DEV_SRC` 环境变量：指向一个 `.gd` 文件即可让游戏启动时
**直接编译该文件**，改脚本后只重启游戏、不必重打包（仅开发用，正式包不要设置）。

`docs/DETAIL.md` 里有完整的工具参数、接线规则（引脚方向、交叉、扇出）、以及踩坑记录。

## 八、卸载

```bat
cd game-patch
python uninstall.py --game "D:\Steam\steamapps\common\Turing Complete"
```

再把 `plugins/turing-complete` 目录删掉即可。存档不受影响。

## License

MIT。仅用于个人学习与自动化实验；请支持正版。本项目不包含任何游戏文件。
