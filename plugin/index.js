/**
 * Turing Complete game control tools.
 *
 * Every tool talks to the running game through the injected bridge node, which
 * polls a command file and answers in a result file. Circuit edits use the
 * game's own board API, so results are identical to a player's actions.
 */
import fs from 'node:fs'
import path from 'node:path'
import { spawn } from 'node:child_process'
import { defineTool, ToolArgsError } from '@deepseek-ai/dsh-tools'
import { Bridge, BridgeError } from './lib/bridge.js'
import { absolutePins, blockedCells, bounds, routeCells } from './lib/route.js'

export const name = 'turing-complete'
export const inject = ['tools']

const DEFAULT_GAME_DIR = process.env.TC_GAME_DIR ?? ''
const DEFAULT_PCK = process.env.TC_PCK ?? ''

/** Default bridge dir: <APPDATA>/Godot/app_userdata/Turing Complete/tcbridge. */
function defaultBridgeDir() {
  if (process.env.TC_BRIDGE) return process.env.TC_BRIDGE
  const appdata = process.env.APPDATA ?? path.join(process.env.HOME ?? process.env.USERPROFILE ?? '.', 'AppData', 'Roaming')
  return path.join(appdata, 'Godot', 'app_userdata', 'Turing Complete', 'tcbridge')
}

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
const point = value => (Array.isArray(value) && value.length === 2 ? `(${value[0]},${value[1]})` : String(value))

/** Resolve the plugin configuration against the shipped defaults. */
function resolveConfig(config = {}) {
  return {
    gameDir: config.gameDir || DEFAULT_GAME_DIR,
    bridgeDir: config.bridgeDir || defaultBridgeDir(),
    exe: config.exe ?? 'Turing Complete.exe',
    timeoutMs: config.timeoutMs ?? 30000,
    pckSource: config.pckSource || DEFAULT_PCK,
  }
}

/** Render a one-line status summary used by several tools. */
function statusLine(status) {
  const inputs = (status.inputs ?? []).join(',')
  const outputs = (status.outputs ?? []).join(',')
  const flags = [status.complete ? 'complete' : 'in progress']
  if (status.code_level) flags.push('code level')
  if (status.playground) flags.push('playground')
  return `${status.level} (${status.title ?? '?'}) tick ${status.tick} in [${inputs}] out [${outputs}] ${flags.join(', ')}`
}

/** Press the game's next-tick button once and wait for the result to settle. */
async function tickOnce(bridge) {
  await bridge.cmd('tick')
  let status = (await bridge.cmd('status')).status
  // A winning tick completes through a 0.5 s in-game timer.
  for (let attempt = 0; attempt < 8 && !status.complete; attempt += 1) {
    await sleep(80)
    status = (await bridge.cmd('status')).status
  }
  return status
}

export function apply(ctx, rawConfig) {
  const config = resolveConfig(rawConfig)
  const bridge = new Bridge({
    dir: config.bridgeDir,
    timeoutMs: config.timeoutMs,
    gameDir: config.gameDir,
    exe: config.exe,
  })

  const connected = () => bridge.evalOne('1').then(() => true, () => false)

  ctx.tools.register(defineTool({
    name: 'tc_status',
    description: 'Read the Turing Complete session: open level, tick counter, current inputs and outputs, '
      + 'completion state, component budget, and whether the game is reachable. Start with this tool '
      + 'before editing a circuit.',
    parameters: {},
    output: {
      schema: {
        type: 'object', additionalProperties: true,
        properties: {
          connected: { type: 'boolean', required: true },
          summary: { type: 'string', required: true },
        },
      },
      render: (_args, value) => [{ type: 'text', text: value.summary }],
    },
    async execute() {
      const up = await connected()
      if (!up) {
        return {
          connected: false,
          summary: 'The game is not running (or the bridge did not answer). Start it with tc_process action "start".',
        }
      }
      const res = await bridge.cmd('status')
      const budget = await bridge.cmd('budget')
      const status = res.status
      const budgetText = JSON.stringify(budget.budget ?? {})
      return {
        connected: true,
        status,
        budget: budget.budget,
        summary: `${statusLine(status)}\nvisible level nodes: ${(status.visible ?? []).join(', ') || 'none'}\n`
          + `budget: ${budgetText}\nobjective: ${status.objective ?? ''}`,
      }
    },
  }))

  ctx.tools.register(defineTool({
    name: 'tc_levels',
    description: 'List Turing Complete levels with title, completion and unlock state, plus the components '
      + 'each level unlocks. Use it to choose the next level to open.',
    parameters: {
      filter: {
        type: 'string',
        description: 'all (default), incomplete, or complete.',
      },
    },
    output: {
      schema: {
        type: 'object', additionalProperties: true,
        properties: { total: { type: 'integer', required: true }, levels: { type: 'array', required: true } },
      },
      render: (_args, value) => [{
        type: 'text',
        text: value.levels.map(l => `${l.complete ? '[x]' : '[ ]'} ${l.id} — ${l.title}`
          + `${l.unlocked ? '' : ' (locked)'}${l.playground ? ' (playground)' : ''}`).join('\n')
          + `\n${value.total} levels`,
      }],
    },
    async execute(args) {
      const filter = args.filter ?? 'all'
      const res = await bridge.cmd('levels')
      let levels = res.levels ?? []
      if (filter === 'incomplete') levels = levels.filter(l => !l.complete)
      else if (filter === 'complete') levels = levels.filter(l => l.complete)
      return { total: levels.length, levels }
    },
  }))

  ctx.tools.register(defineTool({
    name: 'tc_open',
    description: 'Open a level by id, exactly as clicking it in the level map does: the editor, the level '
      + 'objective and the starting board all switch together. Returns the new board.',
    parameters: {
      level: { type: 'string', required: true, description: 'Level id from tc_levels, such as "nand_gate".' },
      schematic: { type: 'string', description: 'Schematic name to load instead of the default board.' },
    },
    output: {
      schema: {
        type: 'object', additionalProperties: true,
        properties: {
          summary: { type: 'string', required: true },
          components: { type: 'array', required: true },
          wires: { type: 'array', required: true },
        },
      },
      render: (_args, value) => [{
        type: 'text',
        text: `${value.summary}\ncomponents: ${value.components.map(c => `${c.id}:${c.kind}@${point(c.pos)}`).join(', ') || 'none'}\n`
          + `wires: ${value.wires.map(w => `${w.id}(${w.points.length} pts)`).join(', ') || 'none'}`,
      }],
    },
    async execute(args) {
      const res = await bridge.cmd('open', { level: args.level, ...(args.schematic ? { schematic: args.schematic } : {}) })
      const board = res.board ?? (await bridge.cmd('board')).board
      const status = (await bridge.cmd('status')).status
      return {
        summary: `opened ${args.level}\n${statusLine(status)}\nobjective: ${status.objective ?? ''}`,
        components: board.components ?? [],
        wires: board.wires ?? [],
      }
    },
  }))

  ctx.tools.register(defineTool({
    name: 'tc_board',
    description: 'Read the current circuit: every component with its grid position, rotation and absolute pin '
      + 'cells, plus every wire path. Wire endpoints must be component pin cells.',
    parameters: {},
    output: {
      schema: {
        type: 'object', additionalProperties: true,
        properties: {
          components: { type: 'array', required: true },
          wires: { type: 'array', required: true },
        },
      },
      render: (_args, value) => [{
        type: 'text',
        text: `components:\n${value.components.map((c) => {
          const pins = absolutePins(c)
          const ins = pins.in.map(point).join(' ')
          const outs = pins.out.map(point).join(' ')
          return `  ${c.id} ${c.kind} @${point(c.pos)} rot ${c.rot} — in [${ins}] out [${outs}]${c.comment ? ` "${c.comment}"` : ''}`
        }).join('\n') || '  none'}\nwires:\n${value.wires.map(w => `  ${w.id} ${w.points.map(point).join('→')}`).join('\n') || '  none'}`,
      }],
    },
    async execute() {
      const board = (await bridge.cmd('board')).board
      const pins = (await bridge.cmd('pins')).pins
      const merged = (board.components ?? []).map((component) => {
        const entry = pins.find(p => p.id === component.id)
        return {
          ...component,
          in: entry?.in ?? [],
          out: entry?.out ?? [],
          absolute: absolutePins({ ...component, in: entry?.in ?? [], out: entry?.out ?? [] }),
        }
      })
      return { components: merged, wires: board.wires ?? [] }
    },
  }))

  ctx.tools.register(defineTool({
    name: 'tc_build',
    description: 'Edit the circuit in one batch. Operations run in order and stop at the first failure. '
      + 'Use place to add a component, wire to draw a wire through explicit grid points, route to draw the '
      + 'shortest wire between two pins automatically, delete to remove whatever is at a point, and clear to '
      + 'remove every non-level component and wire. Check available kinds with tc_status budget.',
    parameters: {
      clear: { type: 'boolean', description: 'Clear the board before applying the operations.' },
      ops: {
        type: 'array',
        required: true,
        description: 'Ordered operations.',
        items: {
          type: 'object', additionalProperties: true,
          properties: {
            op: { type: 'string', required: true, description: 'place, wire, route, delete, or clear.' },
            kind: { type: 'string', description: 'Component kind for place, such as "Nand" or "Not".' },
            pos: { type: 'array', description: 'Grid cell for place, for example [0,0].', items: { type: 'integer' } },
            rot: { type: 'integer', description: 'Rotation in quarter turns for place, 0 to 3.' },
            points: { type: 'array', description: 'Explicit wire path in grid cells for wire.', items: { type: 'array', items: { type: 'integer' } } },
            from: { type: 'array', description: 'Start pin cell for route.', items: { type: 'integer' } },
            to: { type: 'array', description: 'End pin cell for route.', items: { type: 'integer' } },
            point: { type: 'array', description: 'Grid cell for delete.', items: { type: 'integer' } },
            color: { type: 'integer', description: 'Wire colour index for wire and route.' },
            comment: { type: 'string', description: 'Wire label for wire and route.' },
          },
        },
      },
      includeBoard: { type: 'boolean', description: 'Return the full board after the batch.' },
    },
    output: {
      schema: {
        type: 'object', additionalProperties: true,
        properties: { summary: { type: 'string', required: true }, log: { type: 'array', required: true } },
      },
      render: (_args, value) => [{ type: 'text', text: `${value.log.join('\n')}\n${value.summary}` }],
    },
    async execute(args) {
      const log = []
      if (args.clear) {
        const res = await bridge.cmd('clear')
        log.push(`cleared ${res.deleted ?? 0} items`)
      }
      const ops = args.ops ?? []
      for (const [index, op] of ops.entries()) {
        try {
          if (op.op === 'place') {
            const res = await bridge.cmd('place', {
              kind: op.kind, pos: op.pos ?? [0, 0], rot: op.rot ?? 0, comment: op.comment ?? '',
            })
            log.push(`place ${op.kind}@${point(op.pos ?? [0, 0])} → id ${res.id}`)
          } else if (op.op === 'wire') {
            const res = await bridge.cmd('wire', {
              points: op.points ?? [], color: op.color ?? 0, comment: op.comment ?? '',
            })
            log.push(`wire ${(op.points ?? []).map(point).join('→')} → id ${res.id}`)
          } else if (op.op === 'route') {
            const pins = (await bridge.cmd('pins')).pins
            const blocked = blockedCells(pins)
            const box = bounds(pins)
            const path = routeCells(op.from, op.to, blocked, box)
            if (path === null) throw new Error(`no route from ${point(op.from)} to ${point(op.to)}`)
            const res = await bridge.cmd('wire', { points: path, color: op.color ?? 0, comment: op.comment ?? '' })
            log.push(`route ${point(op.from)}→${point(op.to)} via ${path.length} cells → id ${res.id}`)
          } else if (op.op === 'delete') {
            const res = await bridge.cmd('delete', { point: op.point })
            log.push(`delete ${point(op.point)} → ${JSON.stringify(res.deleted ?? res)}`)
          } else if (op.op === 'clear') {
            const res = await bridge.cmd('clear')
            log.push(`clear → ${res.deleted ?? 0} items`)
          } else {
            throw new Error(`unknown op "${op.op}"`)
          }
        } catch (error) {
          const reason = error instanceof BridgeError ? error.message : error.message
          throw new ToolArgsError([`op ${index} (${op.op ?? '?'}) failed: ${reason}; completed: ${log.join(' | ') || 'nothing'}`])
        }
      }
      const board = (await bridge.cmd('board')).board
      const summary = `components: ${board.components.map(c => `${c.id}:${c.kind}@${point(c.pos)}`).join(', ') || 'none'}\n`
        + `wires: ${board.wires.map(w => `${w.id}(${w.points.length} pts)`).join(', ') || 'none'}`
      return { summary, log, ...(args.includeBoard ? { board } : {}) }
    },
  }))

  ctx.tools.register(defineTool({
    name: 'tc_run',
    description: 'Advance the level by pressing the game\'s own next-tick button, which runs one test tick and '
      + 'reports the pass/fail result. With untilComplete it keeps ticking until the level is solved or the level '
      + 'resets. A solved level completes on its own right after the winning tick.',
    parameters: {
      ticks: { type: 'integer', description: 'Number of ticks to run when untilComplete is false. Defaults to 1.' },
      untilComplete: { type: 'boolean', description: 'Keep ticking until the level is complete.' },
      maxTicks: { type: 'integer', description: 'Safety limit for untilComplete. Defaults to 64.' },
    },
    output: {
      schema: {
        type: 'object', additionalProperties: true,
        properties: { summary: { type: 'string', required: true }, status: { type: 'object', required: true } },
      },
      render: (_args, value) => [{ type: 'text', text: value.summary }],
    },
    async execute(args) {
      const untilComplete = args.untilComplete ?? false
      const limit = untilComplete ? Math.max(1, args.maxTicks ?? 64) : Math.max(1, args.ticks ?? 1)
      const trace = []
      let status
      for (let index = 0; index < limit; index += 1) {
        status = await tickOnce(bridge)
        trace.push(`tick ${status.tick} in [${(status.inputs ?? []).join(',')}] out [${(status.outputs ?? []).join(',')}]`
          + `${status.complete ? ' complete' : ''}`)
        if (status.complete) break
      }
      return {
        status,
        completed: Boolean(status?.complete),
        summary: `${trace.join('\n')}\n${statusLine(status)}`,
      }
    },
  }))

  ctx.tools.register(defineTool({
    name: 'tc_eval',
    description: 'Evaluate GDScript expressions inside the running game and return their values. Inputs backend, '
      + 'g, f, arch, tree, root and tcb are in scope. Use it for game state the other tools do not expose.',
    parameters: {
      expr: { type: 'string', description: 'GDScript expression, for example "backend.get_level_trials(\'nand_gate\')".' },
      code: { type: 'string', description: 'Multi-line GDScript body instead of expr; runs as func run(ctx) and may return a value. ctx._o("backend") etc. give the game singletons.' },
    },
    output: {
      schema: {
        type: 'object', additionalProperties: true,
        properties: { value: {}, text: { type: 'string', required: true } },
      },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    async execute(args) {
      if (args.code) {
        const res = await bridge.cmd('script', { code: args.code })
        if (!res.ok) throw new Error(res.error ?? 'script failed')
        return { value: res.result, text: JSON.stringify(res.result) }
      }
      const value = await bridge.evalOne(args.expr)
      return { value, text: JSON.stringify(value) }
    },
  }))

  ctx.tools.register(defineTool({
    name: 'tc_process',
    description: 'Start, stop, restart, or inspect the patched game process, and check whether the bridge answers. '
      + 'start waits until the bridge is live; install copies a freshly built patch into the game directory.',
    parameters: {
      action: { type: 'string', required: true, description: 'start, stop, restart, status, or install.' },
    },
    output: {
      schema: {
        type: 'object', additionalProperties: true,
        properties: { summary: { type: 'string', required: true }, running: { type: 'boolean', required: true } },
      },
      render: (_args, value) => [{ type: 'text', text: value.summary }],
    },
    async execute(args) {
      const exePath = path.join(config.gameDir, config.exe)
      const running = async () => (await connected())

      if (args.action === 'install') {
        if (!fs.existsSync(config.pckSource)) throw new Error(`patch not found: ${config.pckSource}`)
        const target = path.join(config.gameDir, 'Turing Complete.pck')
        const backup = `${target}.orig`
        if (!fs.existsSync(backup)) fs.copyFileSync(target, backup)
        fs.copyFileSync(config.pckSource, target)
        return { running: await running(), summary: `installed ${config.pckSource} to ${target}` }
      }
      if (args.action === 'stop') {
        spawn('taskkill', ['/F', '/IM', config.exe], { stdio: 'ignore' }).unref()
        await sleep(1500)
        return { running: await running(), summary: `stop requested for ${config.exe}` }
      }
      if (args.action === 'status') {
        const up = await running()
        return { running: up, summary: up ? 'the game answers on the bridge' : 'the game does not answer' }
      }
      if (args.action === 'restart') {
        spawn('taskkill', ['/F', '/IM', config.exe], { stdio: 'ignore' }).unref()
        await sleep(2000)
      }
      if (!config.gameDir) {
        throw new Error('the plugin config has no gameDir yet - set it to the folder that holds "Turing Complete.exe"')
      }
      if (!fs.existsSync(exePath)) throw new Error(`game executable not found: ${exePath}`)
      const child = spawn(exePath, [], {
        cwd: config.gameDir, detached: true, stdio: 'ignore', windowsHide: false,
        env: { ...process.env, TC_BRIDGE: config.bridgeDir },
      })
      child.unref()
      for (let attempt = 0; attempt < 90; attempt += 1) {
        await sleep(1000)
        if (await running()) {
          return { running: true, pid: child.pid, summary: `game started (pid ${child.pid}) and the bridge answers` }
        }
      }
      return { running: false, pid: child.pid, summary: `game started (pid ${child.pid}) but the bridge did not answer within 90 s` }
    },
  }))

  ctx.tools.register(defineTool({
    name: 'tc_save',
    description: 'Save the current circuit into the game\'s progress database, and optionally capture a '
      + 'screenshot of the game window for visual checks.',
    parameters: {
      screenshot: { type: 'boolean', description: 'Also write a screenshot to the game state directory.' },
    },
    output: {
      schema: {
        type: 'object', additionalProperties: true,
        properties: { summary: { type: 'string', required: true } },
      },
      render: (_args, value) => [{ type: 'text', text: value.summary }],
    },
    async execute(args) {
      await bridge.cmd('save')
      const parts = ['progress saved']
      if (args.screenshot) {
        const res = await bridge.cmd('shot')
        parts.push(`screenshot ${res.path ?? JSON.stringify(res)}`)
      }
      return { summary: parts.join('; ') }
    },
  }))
}
