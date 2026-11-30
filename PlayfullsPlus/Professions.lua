-- Professions: every learned profession, whether or not its window is open.
-- Sources: GetProfessions() / GetProfessionInfo(i) for the live ranks, ns.Data.recipes (F1) for the
-- recipe counts. No profession window, no auction house, no scan, no other addon's tables.
--
-- The client is custom (Interface 16001), so every call is pcall-guarded and a field that is absent
-- degrades to "—" rather than a number we made up.

local _, ns = ...

local P = {}
ns.Professions = P

local TIER = 25          -- a tier is a 25-skill block, the same block Routes (F3) walks
local MOD_MAX = 30       -- a profession skill modifier is a small bonus; larger is another field
local DASH = "—"

-- pcall that keeps the multiple returns. nil for every one of them when the call raised or is absent.
local function Try(fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, a, b, c, d, e, f, g, h, i2 = pcall(fn, ...)
  if not ok then return nil end
  return a, b, c, d, e, f, g, h, i2
end

-- Every return of a call with the real count; `#` is undefined on a nil-holed return list.
local function Pack(...)
  return { n = select("#", ...), ... }
end

local function Num(v)
  if type(v) == "number" then return v end
  return nil
end

-- "First Aid" -> "firstaid", "Leatherworking" -> "leatherworking": the key F1 generates and the
-- only key this file trusts for a lookup.
local function KeyFor(name)
  if type(name) ~= "string" then return nil end
  local k = string.lower(name)
  k = string.gsub(k, "[^%w]", "")
  if k == "" then return nil end
  return k
end

local function AllRecipes()
  local d = ns.Data
  if type(d) ~= "table" or type(d.recipes) ~= "table" then return nil end
  return d.recipes
end

-- Exact key first; then any entry whose own name normalises to the same key, so a generator that
-- keys on "FirstAid" or "first_aid" still lines up. Never guesses: no match means no data.
local function DataEntry(key)
  local all = AllRecipes()
  if not all or not key then return nil end
  local hit = all[key]
  if type(hit) == "table" and type(hit.recipes) == "table" then return hit end
  for _, cand in pairs(all) do
    if type(cand) == "table" and type(cand.recipes) == "table" then
      if KeyFor(cand.name) == key then return cand end
    end
  end
  return nil
end

-- tiers ahead = 25-skill blocks whose top is above the effective skill. nil when max or the
-- effective skill is unreadable — an unknown is never printed as 0.
local function TiersAhead(max, eff)
  if type(max) ~= "number" or max <= 0 then return nil, nil end
  local total = math.ceil(max / TIER)
  if type(eff) ~= "number" then return nil, total end
  local ahead = 0
  for i = 1, total do
    local to = i * TIER
    if to > max then to = max end
    if to > eff then ahead = ahead + 1 end
  end
  return ahead, total
end

-- ------------------------------------------------------------------ data

-- Array of { key, name, rank, max, mod, recipes, tiersAhead } for every learned profession, in the
-- client's own slot order. Second return: slots GetProfessionInfo could not describe (reported, not
-- invented). `tiersAhead` is this module's addition to the documented row shape (the spec's
-- `cheapestTier` needs F3's prices); it is a count of 25-skill blocks, not a tier number.
function P.List()
  local out, skipped = {}, 0
  -- GetProfessions() answers with separate values on this client, not one table; ns.ProfessionSlots
  -- normalises either shape to slot indices and drops the nil holes.
  local slots = ns.ProfessionSlots()
  if #slots == 0 then return out, skipped end

  local seen = {}
  for _, slot in ipairs(slots) do
    if not seen[slot] then
      seen[slot] = true
      -- name, icon, rank, maxSkill, numAbilities, spellOffset, skillLine, skillModifier per the
      -- documented returns: the modifier is the 8th value, which is what Routes has always read.
      -- An earlier fix (0dd4210) moved this to the 9th, which is specializationIndex — any
      -- profession read as +0 or a wildly large modifier, so tiersAhead went unknown. Reverted.
      -- There is no fallback to another slot: a guessed number is worse than an em-dash
      -- (CONVENTIONS, "never invent a number").
      local name, _, rank, max, _, _, _, modRaw = Try(GetProfessionInfo, slot)
      if type(name) ~= "string" or name == "" then
        skipped = skipped + 1
      else
        -- Only a small non-negative number can be a skill modifier; anything else (a skill-line
        -- id, a count, a negative) is another field and is left unread rather than re-pointed.
        local mod = Num(modRaw)
        if mod ~= nil and (mod < 0 or mod > MOD_MAX) then mod = nil end
        rank = Num(rank)
        max = Num(max)
        -- no modifier means unknown, not zero: nil survives to the display as an em-dash.

        local key = KeyFor(name)
        local eff
        if rank ~= nil and mod ~= nil then eff = rank + mod end

        local entry = DataEntry(key)
        local count
        if entry then
          local list = entry.recipes
          if type(list) == "table" then count = #list end
        end

        local ahead = TiersAhead(max, eff)
        out[#out + 1] = {
          key = key,
          name = name,
          rank = rank,
          max = max,
          mod = mod,
          recipes = count,
          -- extra field, documented in the PR: tiers still ahead (25-skill blocks above the
          -- effective skill). Not `cheapestTier`, which needs prices from F3 and would otherwise
          -- be a count wearing a tier's name.
          tiersAhead = ahead,
        }
      end
    end
  end
  return out, skipped
end

-- ------------------------------------------------------------------ text

local function SkillText(row)
  if type(row.rank) ~= "number" then return DASH end
  local text = tostring(math.floor(row.rank))
  if type(row.mod) == "number" then
    if row.mod ~= 0 then text = text .. string.format(" (%+d)", math.floor(row.mod)) end
  else
    -- modifier unreadable: say so rather than print a 0 we did not read
    text = text .. " (" .. DASH .. ")"
  end
  if type(row.max) == "number" then
    return text .. "/" .. tostring(math.floor(row.max))
  end
  return text .. "/" .. DASH
end

local function RecipeText(row)
  if type(row.recipes) == "number" then return row.recipes .. " rec" end
  return DASH .. " rec"
end

local function AheadText(row)
  if type(row.tiersAhead) == "number" then return row.tiersAhead .. " ahead" end
  return DASH .. " ahead"
end

function P.Columns(row)
  return RecipeText(row), AheadText(row)
end

-- One chat line, words spelled out so it reads without the window's column headers.
function P.Line(row)
  local parts = { row.name .. "  " .. SkillText(row) }
  if type(row.recipes) == "number" then
    parts[#parts + 1] = row.recipes .. (row.recipes == 1 and " recipe in data" or " recipes in data")
  else
    parts[#parts + 1] = "no recipe data"
  end
  if type(row.tiersAhead) == "number" then
    parts[#parts + 1] = row.tiersAhead .. (row.tiersAhead == 1 and " tier ahead" or " tiers ahead")
  else
    parts[#parts + 1] = "tiers ahead unknown"
  end
  return table.concat(parts, " — ")
end

-- Rows for the window; the parent wires this as U.Tabs.Professions after merge.
function P.Rows()
  local list, skipped = P.List()
  local rows = {}
  for _, row in ipairs(list) do
    local recipes, ahead = P.Columns(row)
    rows[#rows + 1] = {
      left = row.name .. "  " .. SkillText(row),
      right = recipes .. " · " .. ahead,
      text = P.Line(row),
    }
  end
  if #rows == 0 then
    rows[1] = { left = "no professions learned on this character", right = "" }
  end
  -- A slot that would not describe itself is a different claim from "nothing learned"; the tab
  -- says so too, not just chat.
  if skipped > 0 then
    rows[#rows + 1] = {
      left = skipped .. " profession slot(s) did not answer GetProfessionInfo",
      right = "",
    }
  end
  return rows
end

-- ------------------------------------------------------------------ probe (bonus)
-- The documented API names C_TradeSkillUI.GetAllProfessionTradeSkillLines() -> number[] and
-- C_TradeSkillUI.GetProfessionInfoBySkillLineID(skillLineID) -> ProfessionInfo, but the API
-- documentation carries no ProfessionInfo table, so its field names cannot be known from the
-- dump. This probe records the key names the client actually returns and nothing else; the
-- positional GetProfessionInfo path above stays until a probe shows real names.

local TS = C_TradeSkillUI

function P.ProbeInfo()
  local probe = {
    hasAllLines = type(TS) == "table" and type(TS.GetAllProfessionTradeSkillLines) == "function",
    hasByLine = type(TS) == "table" and type(TS.GetProfessionInfoBySkillLineID) == "function",
    lines = {},
    fields = {},
    slots = {},
  }
  -- #4/#9: every return of GetProfessionInfo(i) per learned slot, positionally. This is what
  -- settles the 8th-vs-9th question in one login instead of from the documentation alone.
  if type(GetProfessionInfo) == "function" then
    local slots = ns.ProfessionSlots()
    for i = 1, #slots do
      local ok, r = pcall(function() return Pack(GetProfessionInfo(slots[i])) end)
      local line = "slot " .. slots[i] .. ": "
      if not ok then
        line = line .. "raised " .. tostring(r)
      else
        local parts = {}
        for j = 1, r.n do
          local v = r[j]
          local shown = type(v) == "string" and string.format("%q", v) or tostring(v)
          parts[#parts + 1] = j .. "=" .. type(v) .. ":" .. shown
        end
        line = line .. table.concat(parts, " | ")
      end
      probe.slots[#probe.slots + 1] = line
    end
  end
  if not probe.hasAllLines then return probe end
  local ok, ids = pcall(TS.GetAllProfessionTradeSkillLines)
  if not ok or type(ids) ~= "table" then return probe end
  local seen = {}
  for i = 1, #ids do
    local kind = type(ids[i])
    probe.lines[#probe.lines + 1] = tostring(ids[i]) .. " (" .. kind .. ")"
    if probe.hasByLine and kind == "number" then
      local ok2, info = pcall(TS.GetProfessionInfoBySkillLineID, ids[i])
      if ok2 and type(info) == "table" then
        for k, v in pairs(info) do
          local name = tostring(k)
          if not seen[name] then
            seen[name] = true
            probe.fields[#probe.fields + 1] = name .. "=" .. type(v)
          end
        end
      end
    end
  end
  table.sort(probe.fields)
  return probe
end

-- ------------------------------------------------------------------ slash

function P.Report(filter)
  local list, skipped = P.List()
  filter = string.lower(filter or "")
  local shown = 0
  for _, row in ipairs(list) do
    if filter == "" or (row.key and string.find(row.key, filter, 1, true)) then
      if shown == 0 then ns.Print("professions —") end
      shown = shown + 1
      ns.Print("  " .. P.Line(row))
    end
  end
  if shown == 0 then
    if #list == 0 then
      ns.Print("no professions learned on this character")
    else
      ns.Print("no profession matches " .. filter)
    end
  end
  if skipped > 0 then
    ns.Print("  (" .. skipped .. " profession slot(s) did not answer GetProfessionInfo)")
  end
  local all = AllRecipes()
  local any = false
  if all then
    for _ in pairs(all) do any = true; break end
  end
  if not any then
    ns.Print("recipe columns read " .. DASH .. " because Data/Recipes.lua has no entries yet (F1 generates it)")
  end
end

ns.Slash("prof", function(rest)
  P.Report(string.match(rest or "", "^(%S*)"))
end, "list every learned profession, with recipe and tier counts")
