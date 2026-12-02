/**
 * File-protocol client for the in-game Turing Complete bridge.
 *
 * The bridge node inside the game polls `<bridgeDir>/cmd.json` and answers in
 * `<bridgeDir>/res.json`; requests are serialized so a single command file is
 * never claimed twice.
 */
import fs from 'node:fs'
import path from 'node:path'
import { randomUUID } from 'node:crypto'

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))

/** Raised when the game does not answer; the caller turns it into a tool error. */
export class BridgeError extends Error {}

/** Serialized request/response channel to the running game. */
export class Bridge {
  /**
   * @param {object} options
   * @param {string} options.dir bridge directory shared with the game
   * @param {number} [options.timeoutMs] per-request timeout
   * @param {string} [options.gameDir] game installation directory
   * @param {string} [options.exe] executable name inside `gameDir`
   */
  constructor(options) {
    this.dir = options.dir
    this.timeoutMs = options.timeoutMs ?? 30000
    this.gameDir = options.gameDir
    this.exe = options.exe ?? 'Turing Complete.exe'
    this.chain = Promise.resolve()
  }

  get cmdPath() { return path.join(this.dir, 'cmd.json') }
  get resPath() { return path.join(this.dir, 'res.json') }

  /** True when the bridge files exist, i.e. the game was started at least once. */
  get present() { return fs.existsSync(this.dir) }

  /**
   * Send one bridge request and wait for its result.
   * @param {object} req bridge request object
   * @returns {Promise<any>} decoded result
   */
  request(req) {
    const run = () => this.#send(req)
    const next = this.chain.then(run, run)
    this.chain = next.catch(() => undefined)
    return next
  }

  /** Evaluate GDScript expressions inside the game (one round trip). */
  async eval(expressions) {
    const list = Array.isArray(expressions) ? expressions : [expressions]
    const res = await this.request({ ops: list.map(expr => ({ op: 'eval', expr })) })
    if (res?.ok === false) throw new BridgeError(res.error ?? 'eval failed')
    return (res.results ?? []).map(entry => {
      if (entry?.ok === false) throw new BridgeError(entry.error ?? 'eval failed')
      return entry?.value ?? entry
    })
  }

  /** Evaluate one expression and return its value. */
  async evalOne(expression) {
    const [value] = await this.eval([expression])
    return value
  }

  /** Run one high-level game command (`status`, `open`, `place`, ...). */
  async cmd(command, args = {}) {
    const res = await this.request({ ops: [{ ...args, op: 'cmd', cmd: command }] })
    const entry = res?.results?.[0] ?? res
    if (res?.ok === false || entry?.ok === false) throw new BridgeError(entry.error ?? res.error ?? `${command} failed`)
    return entry
  }

  /** Run several high-level commands in one round trip. */
  async batch(ops) {
    const res = await this.request({ ops })
    return res?.results ?? []
  }

  async #send(req) {
    fs.mkdirSync(this.dir, { recursive: true })
    try { fs.unlinkSync(this.resPath) } catch { /* no stale answer */ }
    const id = randomUUID()
    const tmp = `${this.cmdPath}.${process.pid}.tmp`
    fs.writeFileSync(tmp, JSON.stringify({ ...req, id }), 'utf8')
    fs.renameSync(tmp, this.cmdPath)

    const deadline = Date.now() + this.timeoutMs
    while (Date.now() < deadline) {
      if (fs.existsSync(this.resPath)) {
        let text
        try { text = fs.readFileSync(this.resPath, 'utf8') } catch { await sleep(15); continue }
        if (!text.trim()) { await sleep(15); continue }
        let result
        try { result = JSON.parse(text) } catch { await sleep(15); continue }
        if (result.id !== id) { await sleep(15); continue }
        try { fs.unlinkSync(this.resPath) } catch { /* the bridge already reaped it */ }
        return result
      }
      await sleep(20)
    }
    throw new BridgeError(
      `the game did not answer within ${this.timeoutMs} ms (${this.cmdPath}). `
      + 'Start the patched game first, and make sure it is not showing a blocking loading screen.',
    )
  }
}
