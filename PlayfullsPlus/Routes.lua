-- Routes: the whole leveling ladder for one profession — every 25-skill block from 1 to the
-- profession's cap, including the blocks already passed, priced from the player's own last
-- scan on the house he is standing at.
--
-- The client exposes nothing about recipes for a profession you have not opened, and nothing
-- about the tiers you have already passed, so the ladder comes from Data/Recipes.lua (F1).
-- That file may be an empty placeholder: then the tab says so instead of showing an empty list.
--
-- The one rule that matters: a tier's cost is a real total or nothing at all. If any mat of any
-- chosen recipe has no price in the current scan, the tier's cost is nil and the tier is
-- labelled unknown. A partial sum that looks like a total is worse than the word "unknown".

local _, ns = ...

local R = {}
ns.Routes = R

R.TIER = 25
R.STEP = 5
-- A recipe counts as levelling-grade for the 25 skill points after it becomes learnable; past
-- that the client greys it out and it stops giving skill-ups. This window is what keeps a
-- level-1 recipe out of a skill-250 step when the data has a hole there.
R.WINDOW = 25
R.CAP = 300 -- classic profession cap, used only when this character has not learned the profession

local floor, min, max = math.floor, math.min, math.max

-- ------------------------------------------------------------------ data

local function Data()
  local all = ns.Data and ns.Data.recipes
  if type(all) ~= "table" or next(all) == nil then return nil end
  return all
end

local function Entry(key)
  local all = Data()
  local e = all and all[key]
  if type(e) ~= "table" or type(e.recipes) ~= "table" or #e.recipes == 0 then return nil end
  return e
end

function R.DataMissing()
  return Data() == nil
end

-- ------------------------------------------------------------------ the character

-- "First Aid" and "firstaid" are the same profession; data keys are the compact form.
local function Norm(s)
  if type(s) ~= "string" then return "" end
  return (string.lower((string.gsub(s, "[^%a]", ""))))
end

local function ProfessionInfo(key)
  if type(GetProfessionInfo) ~= "function" then return nil end
  -- GetProfessions() answers with separate values on this client, not one table; ns.ProfessionSlots
  -- accepts either shape and drops the nil holes.
  local slots = ns.ProfessionSlots()
  for _, idx in ipairs(slots) do
    local ok2, name, _, rank, maxSkill, _, _, _, mod = pcall(GetProfessionInfo, idx)
    if ok2 and Norm(name) == key then
      local m = tonumber(mod) or 0
      return (tonumber(rank) or 0) + m, tonumber(maxSkill) or 0, name
    end
  end
  return nil
end

-- Effective rank (rank + skill modifier, e.g. enchanting gloves) and the character's cap.
function R.Rank(key)
  local rank, cap, name = ProfessionInfo(key)
  if not rank then return 0, 0, nil end
  return rank, cap, name
end

-- The character's cap when the profession is learned (75/150/225/300 as trained), otherwise
-- the data's own ceiling rounded up to a whole tier, otherwise the classic cap.
function R.Max(key)
  local _, cap = R.Rank(key)
  if cap and cap > 0 then return cap end
  local e = Entry(key)
  local top = 0
  if e then
    for i = 1, #e.recipes do
      local s = tonumber(e.recipes[i].skill) or 0
      if s > top then top = s end
    end
  end
  if top > 0 then
    local rounded = floor((top + R.TIER - 1) / R.TIER) * R.TIER
    return max(R.TIER, min(R.CAP, rounded))
  end
  return R.CAP
end

-- ------------------------------------------------------------------ costing

local function Priced(market, id)
  local p = ns.Store.Price(market, tonumber(id) or 0)
  if type(p) ~= "number" or p <= 0 then return nil end
  return p
end

-- One recipe -> copper, or nil plus how many of its mats have no price.
-- A recipe with no mats is unknown, not free: no data is not the same as no cost.
local function RecipeCost(market, recipe)
  local mats = recipe.mats
  if type(mats) ~= "table" or #mats == 0 then return nil, 1 end
  local total, missing = 0, 0
  for i = 1, #mats do
    local m = mats[i]
    local n = tonumber(m.n) or 1
    local p = Priced(market, m.id)
    if p then
      total = total + p * n
    else
      missing = missing + 1
    end
  end
  if missing > 0 then return nil, missing end
  return total, 0
end

-- Cheapest fully priced recipe a character at skill `at` could still level with.
-- Returns recipe, cost, candidates, short (unpriced mats of the best unpriced candidate).
local function Pick(list, market, at)
  local best, bestCost, bestSkill, candidates, short = nil, nil, nil, 0, nil
  local lo = at - R.WINDOW
  for i = 1, #list do
    local r = list[i]
    local sk = tonumber(r.skill)
    if sk and sk <= at and sk > lo then
      candidates = candidates + 1
      local cost, missing = RecipeCost(market, r)
      if cost then
        if not bestCost or cost < bestCost or (cost == bestCost and sk > bestSkill) then
          best, bestCost, bestSkill = r, cost, sk
        end
      elseif short == nil or missing < short then
        short = missing
      end
    end
  end
  return best, bestCost, candidates, short
end

-- Distinct mats in this tier's window that have no price, for the "N mats unpriced" note.
local function UnknownMats(list, market, from, to)
  local seen, n = {}, 0
  local lo = from - R.WINDOW
  for i = 1, #list do
    local r = list[i]
    local sk = tonumber(r.skill)
    if sk and sk > lo and sk <= to and type(r.mats) == "table" then
      for j = 1, #r.mats do
        local id = tonumber(r.mats[j].id)
        if id and not seen[id] and not Priced(market, id) then
          seen[id] = true
          n = n + 1
        end
      end
    end
  end
  return n
end

local function Build(entry, market, from, to, rank)
  local steps, recipes = {}, {}
  local total, unknown, gaps = 0, 0, 0
  local at, n = from, 0
  while at < to do
    n = n + 1
    local recipe, cost, candidates, short = Pick(entry.recipes, market, at)
    steps[n] = { at = at, recipe = recipe, cost = cost, candidates = candidates, short = short }
    if not recipe then
      -- no candidate at all is a hole in the data; a candidate whose mats are unpriced is
      -- only a missing price. Both make the tier unknown, but they are not the same thing.
      if candidates == 0 then gaps = gaps + 1 end
      unknown = unknown + 1
    elseif cost then
      total = total + cost
      recipes[#recipes + 1] = recipe
    else
      unknown = unknown + 1
    end
    at = at + R.STEP
  end
  return {
    from = from,
    to = to,
    passed = to <= rank,
    steps = steps,
    recipes = recipes,
    -- never a partial sum: one unpriced (or missing) step makes the whole tier unknown
    cost = (unknown == 0) and total or nil,
    unknown = unknown,
    gaps = gaps,
    unknownMats = UnknownMats(entry.recipes, market, from, to),
  }
end

-- ------------------------------------------------------------------ the ladder

-- Tiers for one profession, 25 skill points each, from 1 to the character's cap.
-- `rank` defaults to this character's effective rank for that profession.
function R.Tiers(key, rank)
  key = string.lower(tostring(key or ""))
  local entry = Entry(key)
  if not entry then return {} end
  if rank == nil then rank = (R.Rank(key)) end
  local market = ns.Market.Key()
  local top = R.Max(key)
  local out, from = {}, 1
  while from <= top do
    local to = min(from + R.TIER - 1, top)
    out[#out + 1] = Build(entry, market, from, to, rank)
    from = to + 1
  end
  return out
end

function R.Keys()
  local all, out = Data(), {}
  if all then
    for k in pairs(all) do out[#out + 1] = k end
    table.sort(out)
  end
  return out
end

function R.Select(word)
  word = string.lower(tostring(word or ""))
  if word == "" then return nil end
  local all = Data()
  if all and all[word] then return word end
  local target = Norm(word)
  if target == "" then return nil end
  if all then
    for k, e in pairs(all) do
      if Norm(k) == target or Norm(e.name) == target then return k end
    end
  end
  -- a learned profession with no recipe data still selects: the tab then explains the gap
  local slots = ns.ProfessionSlots()
  for _, idx in ipairs(slots) do
    local ok2, name = pcall(GetProfessionInfo, idx)
    if ok2 and Norm(name) == target and Norm(name) ~= "" then return Norm(name) end
  end
  return nil
end

-- ------------------------------------------------------------------ rendering

local GREY, RESET = "|cff808080", "|r"

local function Summary(t)
  local names, extra = {}, 0
  for i = 1, #t.recipes do
    if i <= 3 then
      names[#names + 1] = t.recipes[i].name or ("item " .. tostring(t.recipes[i].item or "?"))
    else
      extra = extra + 1
    end
  end
  local what = table.concat(names, ", ")
  if extra > 0 then what = what .. string.format(" +%d more", extra) end
  local cost = t.cost and ns.Money(t.cost) or "unknown"
  local tail = t.passed and " (passed)" or ""
  if not t.cost then
    tail = tail .. string.format(" — %d of %d steps unpriced", t.unknown, #t.steps)
  end
  return string.format("%s-%d %s%s — %s", t.from, t.to, cost, tail, what ~= "" and what or "no recipe data for this tier")
end

local function TierRow(t)
  local range = string.format("%d-%d", t.from, t.to)
  local cost = t.cost and ns.Money(t.cost) or "unknown"
  local left, right
  if t.passed then
    left = GREY .. range .. "  passed" .. (t.cost and "" or " (unknown)") .. RESET
    right = GREY .. cost .. RESET
  elseif t.cost then
    left, right = range, cost
  else
    left = string.format("%s  unknown (%d of %d steps unpriced)", range, t.unknown, #t.steps)
    right = "unknown"
  end
  return { left = left, right = right, text = Summary(t) }
end

-- Rows for the Routes tab. The window in UI.lua only renders these; no frames here.
function R.Rows()
  if R.DataMissing() then
    return {
      { left = "recipe data missing — run: python tools/recipes_scrape.py --out Data/Recipes.lua", right = "" },
      { left = "every tier stays unknown until that file is generated", right = "" },
    }
  end
  local key = R.current
  if not key then
    local rows = { { left = "no profession chosen — /pp route <profession>", right = "" } }
    local all = Data()
    for _, k in ipairs(R.Keys()) do
      local e = all[k]
      local rank = R.Rank(k)
      rows[#rows + 1] = {
        left = string.format("%s — %d recipes", k, #e.recipes),
        right = string.format("%d/%d", rank, R.Max(k)),
        text = "/pp route " .. k,
      }
    end
    return rows
  end
  local entry = Entry(key)
  local rank = R.Rank(key)
  if not entry then
    return {
      { left = string.format("no recipe data for %s — nothing to price", key), right = "—" },
      { left = "generate it: python tools/recipes_scrape.py --out Data/Recipes.lua", right = "" },
    }
  end
  local market = ns.Market.Key()
  local rows = {
    { left = string.format("%s  %d/%d", entry.name or key, rank, R.Max(key)), right = ns.Market.Label(market) },
  }
  if not ns.Store.Last(market) then
    rows[#rows + 1] = { left = "no scan on this house — every cost is unknown until /pp scan", right = "" }
  end
  local tiers = R.Tiers(key, rank)
  for i = 1, #tiers do
    rows[#rows + 1] = TierRow(tiers[i])
  end
  return rows
end

function R.List()
  local all = Data()
  if not all then
    ns.Print("recipe data missing — run: python tools/recipes_scrape.py --out Data/Recipes.lua")
    return
  end
  local keys = R.Keys()
  if #keys == 0 then
    ns.Print("recipe data is empty")
    return
  end
  ns.Print("professions with recipe data —")
  for _, k in ipairs(keys) do
    local e = all[k]
    local rank = R.Rank(k)
    local tiers = R.Tiers(k, rank)
    local unknown = 0
    for i = 1, #tiers do
      if not tiers[i].cost then unknown = unknown + 1 end
    end
    ns.Print(string.format("  %s — %s %d/%d · %d recipes · %d tiers (%d unknown)%s",
      k, e.name or k, rank, R.Max(k), #e.recipes, #tiers, unknown,
      (R.current == k) and "  <- selected" or ""))
  end
  -- learned professions the data does not cover (gathering skills, mostly)
  local slots = ns.ProfessionSlots()
  for _, idx in ipairs(slots) do
    local ok2, name = pcall(GetProfessionInfo, idx)
    local k = Norm(name)
    if ok2 and k ~= "" and not all[k] then
      ns.Print("  " .. k .. " — no recipe data (nothing to price)")
    end
  end
end

ns.Slash("route", function(rest)
  local word = string.lower(string.match(rest or "", "^(%S*)"))
  if word == "" or word == "list" then
    R.List()
    return
  end
  local key = R.Select(word)
  if not key then
    ns.Print("no profession called " .. word .. " — /pp route list")
    return
  end
  R.current = key
  local entry = Entry(key)
  if not entry then
    ns.Print(string.format("%s selected, but there is no recipe data for it — nothing to price", key))
    return
  end
  local rank = R.Rank(key)
  local tiers = R.Tiers(key, rank)
  local passed, unknown = 0, 0
  for i = 1, #tiers do
    if tiers[i].passed then passed = passed + 1 end
    if not tiers[i].cost then unknown = unknown + 1 end
  end
  ns.Print(string.format("%s %d/%d — %d tiers, %d passed, %d unknown. Open /pp and pick Routes.",
    entry.name or key, rank, R.Max(key), #tiers, passed, unknown))
end, "leveling ladder per profession — /pp route <profession|list>")
