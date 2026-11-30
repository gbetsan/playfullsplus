# Data schema — `PlayfullsPlus/Data/Recipes.lua`

`PlayfullsPlus/Data/Recipes.lua` is **generated** by `tools/recipes_scrape.py`; do not hand-edit it. It is the static
recipe table that F2 (`Professions.lua`) and F3 (`Routes.lua`) read, because the client only exposes the
recipes of the profession window you currently have open, and never the tiers you have already passed.

```sh
python tools/recipes_scrape.py --out PlayfullsPlus/Data/Recipes.lua      # regenerate
python tools/lua_gate.py Data                                # syntax gate
```

The first run fetches one index page per profession plus one page per recipe (about 1,600 pages); pages
are cached in `tmp/recipe-cache/` so later runs are local and take a second. Delete that directory to
force a refetch. Exit code is non-zero when any configured profession produces 0 rows, so a broken source
fails CI instead of silently shipping an empty profession.

## Shape

```lua
local _, ns = ...
ns.Data = ns.Data or {}
ns.Data.recipes = {
  leatherworking = {
    name    = "Leatherworking",                              -- display name
    source  = "https://warcraftmaps.com/professions/leatherworking",
    fetched = "2026-11-30T06:53:25Z",                        -- UTC, ISO 8601, when scraped
    recipes = {
      { name = "Light Leather", skill = 1, item = 2318, count = 1,
        mats = { { id = 2934, n = 3 } }, trainer = true },
    },
  },
  alchemy = { ... },
}
```

### Profession entry

| Field | Type | Meaning |
|---|---|---|
| key | string | table key, lowercase, matches the client profession name lowercased: `alchemy`, `blacksmithing`, `cooking`, `enchanting`, `engineering`, `firstaid`, `leatherworking`, `mining`, `tailoring` |
| `name` | string | display name (`"First Aid"`) |
| `source` | string | the URL every recipe in this profession came from |
| `fetched` | string | UTC timestamp of the scrape, `YYYY-MM-DDTHH:MM:SSZ` |
| `recipes` | array | recipes sorted by `skill`, then name |

A profession with no data simply has no key. Consumers must treat `ns.Data.recipes[key] == nil` as "no data
for this profession" and degrade — never as an error. (Skinning, Herbalism and Fishing are deliberately
absent: the source has no craft rows for them.)

### Recipe entry

| Field | Type | Meaning |
|---|---|---|
| `name` | string | recipe name as shown in the profession window |
| `skill` | integer | the **orange** skill level: the level at which you can learn it / it always gives a skill-up. 1–300 |
| `item` | integer or nil | item id of what one craft produces. `nil` only when a craft produces no single item (multi-output crafts) |
| `count` | integer | units of `item` produced per craft (1 when `item` is nil) |
| `mats` | array | `{ { id = <itemID>, n = <units> }, ... }`, at least one element; `n` ≥ 1 |
| `trainer` | boolean, optional | present and `true` only when the source explicitly says the recipe is learned from a profession trainer / the profession itself. **Absent means unknown, not false** |

`mats[].id` is a plain item id, the same key `ns.Store.Price(marketKey, id)` takes, so F3 can cost a tier
by `price × n` without any name lookup.

## Provenance rules (enforced by the script)

1. Every recipe comes from the profession `source` URL above it, and is cross-checked against its own
   recipe page for the crafted item id and the reagent list. A page whose `Profession` does not match the
   index is discarded (`wrong-profession`).
2. **A row without a skill is dropped, never guessed** and counted in the script's report. The index page
   prints `—*` for recipes whose skill requirement is set on the server; those rows cannot be represented
   honestly in a `skill` field, so they do not appear.
3. A recipe with no reagents, or with a reagent that has no item id, is dropped and counted
   (`bad-reagent`). There are currently **0** such recipes in the output.
4. `item`/`count` come from the recipe page's "Makes" row. Item ids are verified to exist in the site's
   item sitemap (13,662 items) during review; the script itself only accepts ones the page links to.
5. Nothing is inferred from names, and no id is invented to fill a column. If the source does not say it,
   it is not in the file.

## What the file does **not** say

- It is a **Forever** snapshot, not Classic. Skill levels are the Forever client's colour table where the
  site publishes one; Classic guides disagree for some rows (e.g. bandages), and ForeverDB's own leveling
  guides use a different colour model. Do not splice Classic thresholds into this table.
- Recipes whose skill the source marks as server-set are missing (437 index rows across the nine
  professions, 27 of them First Aid). First Aid therefore has 3 rows, Mining 3 (smelting and custom
  structures): both are honest but thin, and F3 must show "no data / not in data" rather than assume the
  ladder is complete.
- Sell prices, vendors and drop rates are out of scope.

## Counts at generation time (2026-11-30)

| profession | recipes |
|---|---|
| alchemy | 139 |
| blacksmithing | 356 |
| cooking | 113 |
| enchanting | 45 |
| engineering | 158 |
| firstaid | 3 |
| leatherworking | 423 |
| mining | 3 |
| tailoring | 327 |
| **total** | **1567** |
