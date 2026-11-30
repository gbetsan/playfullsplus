# Conventions — the contract every module follows

Lua 5.1, exactly as the WoW client runs it: **no `goto`, no integer division `//`, no `table.unpack`** (use
`unpack`), no `#` on a table with holes, no `os.*`, no `io.*`, no `require`.

## Namespace

Every file starts with `local _, ns = ...` and hangs its module off `ns`:

```lua
local P = {}
ns.Professions = P
```

Module files are listed in `PlayfullsPlus.toc` in dependency order. `Core.lua` loads first and is the only
file that touches SavedVariables.

## Helpers you must use instead of rolling your own

| Helper | Does |
|---|---|
| `ns.Print(text)` | one prefixed chat line |
| `ns.Money(copper)` | `"3g 79s 12c"` |
| `ns.Short(copper)` | `"3.8g"` for dense columns |
| `ns.Clock(t)` | `"14m ago"` / `"never"` |
| `ns.Link(itemID)` | quality-coloured item link, or `item 1234` when not cached |
| `ns.Slash(word, fn, help)` | registers `/pp <word>`; `help` shows in `/pp help` |
| `ns.On(event, fn)` / `ns.Fire(event, ...)` | event registry, pcall-wrapped |

## Data

- Account-wide store: `ns.db` (that is `PlayfullsPlusDB`), shape owned by `Core.lua`, with a `v` field.
- Prices are **copper per unit**. Quantities are units. Never store gold.
- A scan record is the only place prices come from: `ns.Store.Last(key)`, `ns.Store.Price(key, id)`,
  `ns.Store.SalesPerDay(key, id)`. Do not re-scan inside a render path.
- Unknown is `nil`, and it is printed as `"unknown"`. **Never invent a number** to fill a column.

## Events

Fire namespaced events rather than calling another module directly when the caller does not own the callee:
`PFP_SCAN_SAVED`, `PFP_SCAN_FINISHED`, `PFP_LADDER`.

## UI

A tab is one function that returns rows; the window in `UI.lua` renders them:

```lua
U.Tabs.Professions = function()
  return {
    { left = "Leatherworking 215/225", right = "12 recipes", text = "optional chat line on click" },
    { id = 2318, left = "extra text", right = "+1g" },  -- id makes the row clickable → /pp compare
  }
end
```

Add the tab name to the `names` table in `UI.Build()` and nothing else. Rows are plain data; no frames.

## Housekeeping

- Every file must pass the syntax gate (`tools/lua_gate.py`, lupa). Report the command's output in the PR.
- A feature branch touches **only its own files** plus `prs/<slug>.md`. The `.toc` is edited by the parent,
  not by feature branches, so parallel work never conflicts.
- Commits are authored `Greg Betsan <g.betsan@gmail.com>`.
- No file may read another addon's saved variables or namespace.
