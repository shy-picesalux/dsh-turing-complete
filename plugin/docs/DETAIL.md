# Turing Complete control

Drive the game from the agent instead of the mouse: read the open level and its
circuit, place components, draw wires, and run the level's own test ticks until
it completes.

## What it talks to

The tools speak to a small bridge node injected into the game's main scene. The
bridge keeps polling a command file, so it survives level changes, popups, and
the title screen. Nothing is read from the screen: every value comes from the
game's own board and level API, and every edit goes through the same calls the
editor uses, so a circuit built here behaves exactly like one built by hand.

## Tools

| Tool | Purpose |
| --- | --- |
| `tc_status` | Open level, tick, inputs/outputs, completion, component budget |
| `tc_levels` | Level catalogue with completion, unlock state, and unlocked components |
| `tc_open` | Open a level (editor, objective, and starting board switch together) |
| `tc_board` | Components with grid position, rotation and absolute pin cells, plus wires |
| `tc_build` | Batched circuit edits: place, wire, route, configure, delete, clear |
| `tc_custom` | List/create/open/refresh component-factory schematics |
| `tc_configure` | Batch parameters, save and reopen; read component IDs again |
| `tc_observe` | Read settled pin values as decimal strings |
| `tc_input` | Set factory inputs by component ID, resolving actual input indices |
| `tc_run` | Press the game's next-tick button, or tick until the level completes |
| `tc_eval` | Evaluate a GDScript expression inside the game |
| `tc_process` | Start, stop, restart, inspect the game process; install a rebuilt patch |
| `tc_save` | Save progress, optionally capturing a screenshot |

## Working with a circuit

1. `tc_open` the level and read `tc_status` for the budget; the budget shows
   which component kinds that level allows.
2. `tc_board` gives every component's pin cells. Wire endpoints must be pin
   cells, not component centres.
3. `tc_build` with `route` operations lets the plugin find the shortest wire
   between two pins; explicit `wire` points stay available for exact layouts.
4. `tc_run` until complete returns the pass/fail sequence, so a wrong truth
   table is visible immediately.

## Limits

- Only the level's own component budget applies; placing a kind the level does
  not offer fails with the budget in the message.
- The bridge needs the patched game files. `tc_process install` copies a freshly
  built patch into the game directory and keeps the previous pack as
  `Turing Complete.pck.orig`.
- Editing a circuit while the game is paused on the completion popup is fine;
  the next tick closes it.

## Factory and numeric details (0.3.0)

Use `tc_custom` to get the exact decimal string `custom_id`; pass it unchanged to `tc_build` place with kind `Custom`. Never convert this 64-bit identifier to a JavaScript number. Board and pin positions use grid cells; `area` lists actual occupied body cells. Camera positions use world pixels and zoom can be fractional. Wire paths may contain up to 1024 points. Different nets must not share collinear segments; straight perpendicular crossings are supported.

Use `tc_configure` for sandbox Constant8 inputs. It batches changes, saves, and reopens the schematic to finish runtime compilation. Component IDs can change on reload. `tc_input` is for factory Input components and resolves global input ordering rather than assuming placement order.

For sandbox execution, use one tick at a time or `tc_run` with `untilComplete=false`: sandbox completion is not necessarily the completion signal of a circuit under test. Read the circuit's actual outputs with `tc_observe`.
