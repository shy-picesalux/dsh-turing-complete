/**
 * Grid helpers for wiring Turing Complete components.
 *
 * Coordinates are integer grid cells. A component occupies the bounding box of
 * its pin cells, and a wire runs through adjacent cells from one pin to another.
 *
 * Rules learned from the game itself (see also tools/cmds_block.gd):
 *  - a wire must start on a pin cell and leave it away from the component body;
 *    a first step that points back into the body gets trimmed away by the
 *    backend and the wire ends up dangling
 *  - a wire must end on a pin cell, arriving from the outside of that pin
 *  - wires may cross each other; they only connect at pins
 */

const key = (x, y) => `${x},${y}`

/** Absolute pin cells of one board component (board pos + pin offset). */
export function absolutePins(component) {
  const [px, py] = component.pos
  const shift = list => list.map(pin => [px + pin.pos[0], py + pin.pos[1]])
  return { in: shift(component.in ?? []), out: shift(component.out ?? []) }
}

/** Pin cells covered by every component, i.e. cells a wire must not cross. */
export function blockedCells(components) {
  const blocked = new Set()
  for (const component of components) {
    const { in: ins, out: outs } = absolutePins(component)
    const area = (component.area ?? []).map(p => [component.pos[0]+p[0], component.pos[1]+p[1]])
    const cells = [...ins, ...outs, ...area, component.pos]
    const xs = cells.map(c => c[0])
    const ys = cells.map(c => c[1])
    for (let x = Math.min(...xs); x <= Math.max(...xs); x += 1) {
      for (let y = Math.min(...ys); y <= Math.max(...ys); y += 1) blocked.add(key(x, y))
    }
  }
  return blocked
}

/** Grid extent around the circuit, used as the routing playground. */
export function bounds(components, margin = 6) {
  const cells = components.flatMap(c => [...absolutePins(c).in, ...absolutePins(c).out])
  if (cells.length === 0) return { x0: -16, x1: 16, y0: -14, y1: 14 }
  const xs = cells.map(c => c[0])
  const ys = cells.map(c => c[1])
  return {
    x0: Math.min(...xs, -13) - margin, x1: Math.max(...xs, 13) + margin,
    y0: Math.min(...ys, 0) - margin, y1: Math.max(...ys, 0) + margin,
  }
}

/** Direction pointing from the component body out through `cell`. */
export function pinDir(component, cell) {
  const dx = cell[0] - component.pos[0], dy = cell[1] - component.pos[1]
  const adjacent = [[1,0],[-1,0],[0,1],[0,-1]].filter(([x,y]) => (component.area ?? []).some(p => p[0] === dx-x && p[1] === dy-y))
  if (adjacent.length === 1) return adjacent[0]
  const output = (component.out ?? []).some(p => p.pos[0] === dx && p.pos[1] === dy)
  const directions = [[1,0],[0,1],[-1,0],[0,-1]]
  const index = ((component.rot ?? 0) + (output ? 0 : 2)) % 4
  return directions[(index + 4) % 4]
}

/** The component that owns the given absolute pin cell. */
export function owner(components, cell) {
  for (const component of components) {
    const { in: ins, out: outs } = absolutePins(component)
    if ([...ins, ...outs].some(p => p[0] === cell[0] && p[1] === cell[1])) return component
  }
  return null
}

const DIRECTIONS = [[1, 0], [0, 1], [0, -1], [-1, 0]]

function walk(prev, goal) {
  const path = []
  let cur = goal
  while (cur !== undefined) {
    path.push(cur.split(',').map(Number))
    cur = prev.get(cur)
  }
  return path.reverse()
}

/**
 * Find an orthogonal wire path between two pin cells.
 *
 * @param {number[]} from          source pin cell
 * @param {number[]} to            target pin cell
 * @param {Set<string>} blocked    cells inside component bodies
 * @param {{x0:number,x1:number,y0:number,y1:number}} box
 * @param {object} [opts]
 * @param {number[][]} [opts.forbidFirst] directions the first step may not take
 * @param {number[]} [opts.enterFrom] direction of the final step into `to`
 * @returns {number[][]|null} path from `from` to `to`, or null when unreachable
 */
export function routeCells(from, to, blocked, box, opts = {}) {
  const forbidFirst = opts.forbidFirst ?? []
  const enterFrom = opts.enterFrom ?? null
  const start = key(from[0], from[1])
  const goal = enterFrom ? key(to[0] - enterFrom[0], to[1] - enterFrom[1]) : key(to[0], to[1])
  if (start === goal) return enterFrom ? [from, to] : [from]
  const prev = new Map([[start, undefined]])
  const queue = [start]
  while (queue.length > 0) {
    const cur = queue.shift()
    const [cx, cy] = cur.split(',').map(Number)
    for (const [dx, dy] of DIRECTIONS) {
      if (cur === start && forbidFirst.some(f => f[0] === dx && f[1] === dy)) continue
      const nx = cx + dx
      const ny = cy + dy
      const nk = key(nx, ny)
      if (prev.has(nk)) continue
      if (nx < box.x0 || nx > box.x1 || ny < box.y0 || ny > box.y1) continue
      if (blocked.has(nk) && nk !== goal) continue
      prev.set(nk, cur)
      if (nk === goal) {
        const path = walk(prev, goal)
        if (enterFrom) path.push([to[0], to[1]])
        return path
      }
      queue.push(nk)
    }
  }
  return null
}
