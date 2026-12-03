# dsh-turing-complete

让 AI（DeepSeek Harness）直接读懂并操作 **Turing Complete** 的插件：读关卡/电路状态、摆元件、画线、跑测试、保存、截图 —— 全部走游戏自己的 API，和玩家操作等价。

> **完整手册（强烈建议先读）**：[docs/手册-底层架构与使用.md](docs/手册-底层架构与使用.md) —— 游戏底层架构（pck / backend.dll / 场景树 / 存档 / 判题 / 时序 / **沙盒 / IO 组件 / 元件工坊**）、桥协议、全部命令、13 个工具、踩坑清单与排错表。
>
> 版本 0.4.0：整合了上游 `JackLukeli/dsh-turing-complete` 0.3.2（工坊元件、引脚观测、Node 安装器、回归测试）与本地全部能力。
>
> **实战案例**：[docs/PRACTICE-electronic-calendar.md](docs/PRACTICE-electronic-calendar.md) —— 用桥在沙盒里程序化搭建电子万年历（20 个数码管两排显示、IO Keyboard 中断调时、系统时间对齐、备份恢复与相机截图验收），含完整工作流与实测踩坑清单。

```
┌───────────────┐   tools    ┌────────────────┐  cmd.json   ┌─────────────────────┐
│ AI / DSH      │ ─────────► │ plugin/        │ ──────────► │ 游戏进程             │
│ tc_* 工具      │ ◄───────── │ index.js+bridge│ ◄────────── │ tcbridge.gd (桥节点) │
└───────────────┘   res.json └────────────────┘  50ms 轮询   │  └ backend.dll      │
                                                              └─────────────────────┘
```

## 安装

1. 退出游戏，备份 `%APPDATA%\Godot\app_userdata\Turing Complete`。
2. 给游戏打补丁（生成 `Turing Complete.pck`，原包留成 `.pck.orig`）：

```powershell
node game-patch/install.mjs --game "D:\Steam\steamapps\common\Turing Complete"
# 或
python game-patch/install.py --game "D:\Steam\steamapps\common\Turing Complete"
```

3. 把 `plugin/` 复制到 DSH 工作区的 `plugins/turing-complete`，并在插件配置里填 `gameDir`：

```yaml
- id: turing-complete
  config:
    gameDir: "D:/Steam/steamapps/common/Turing Complete"
```

4. 启动游戏，调用 `tc_status`：能返回关卡与 tick 即成功。

卸载：`python game-patch/uninstall.py --game "游戏目录"`（用 `.pck.orig` 还原）。

## 13 个工具

| 工具 | 作用 |
|---|---|
| `tc_status` | 关卡、tick、输入输出、完成态、预算、连通性 |
| `tc_levels` | 关卡清单（all / incomplete / complete） |
| `tc_open` | 切换到某关（等价点击关卡） |
| `tc_board` | 组件 + 绝对引脚 + 连线 |
| `tc_build` | 批量 `place` / `wire` / `route` / `configure` / `delete` / `clear` |
| `tc_run` | 按游戏按钮推进 tick，支持 `untilComplete` |
| `tc_eval` | 游戏内 GDScript 表达式 |
| `tc_input` | 按组件 id 设输入 |
| `tc_configure` | 批量改组件参数并重编译 |
| `tc_custom` | 工坊元件 list / create / open / refresh |
| `tc_observe` | 读每个引脚的电平（保留 64 位精度） |
| `tc_process` | start / stop / restart / status / install |
| `tc_save` | 保存进度 + 可选截图 |

## 不用 DSH 也能直接用桥

```powershell
node examples/tccmd.mjs status
node examples/tccmd.mjs open --level nand_gate
python examples/tccmd_client.py eval --expr "g.tick"
```

桥目录：默认 `%APPDATA%/Godot/app_userdata/Turing Complete/tcbridge`，可用 `TC_BRIDGE` 覆盖（隔离副本必备）。

## 目录

```
plugin/            DSH 插件（index.js、lib/bridge.js、lib/route.js、lib/net-route.js、locale、docs）
game-patch/        游戏补丁：bridge/*.gd、install.py、install.mjs、uninstall.py、pck.py
examples/          独立客户端示例（Node / Python）与门级关示例
docs/              手册、DETAIL、问题清单处理说明、GitHub 上传说明
```

## 必须知道的三条

1. **不要改 pck 里的 `application/config/name`**：Godot 会换 user data 目录，玩家存档等于"消失"，后端还会直接崩。
2. **给 `backend.*` 传点坐标要传 `[x, y]` 数组**，不要传 Vector2（会 FATAL 退出）。
3. **已通关关卡是只读的**（放元件/删元件被拒），但删线会被允许 —— 所以 `clear`/`delete` 默认要求 `force=true` 才会在完成关卡上执行。

更多坑与原理见手册第 2、3、7 节。

## License

MIT
