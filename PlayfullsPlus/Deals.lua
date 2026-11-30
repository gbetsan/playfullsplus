-- Deals: the other half of the auction-house question. Compare answers "what is this one
-- item worth on each house"; this answers "which items are worth buying right now", ranked,
-- with the two facts that decide whether the trade is real — how fast the sell side moves,
-- and whether the deposit eats the margin.
--
-- The ranked list is built off the render path: once per scan, on PFP_SCAN_FINISHED, and
-- once on login. List()/Tab() only filter and copy that already-ranked table — no Compare,
-- no Fees, no Store lookup and no GetItemInfo runs while a frame is being drawn.
--
-- Build() reads each market's packed scan ONCE into an id -> {p,q} index and prices every
-- candidate pair from those indexes, so the cost is O(items), not O(ids x book). Pairs are the
-- same tradeable pairs Compare.Best allows (same region/ruleset; own faction house with
-- Blackwater only); ids whose houses cannot trade with each other are counted, not ranked.
-- maths mirrors ns.Compare.Best (see Leg below); the numbers are identical and the harness
-- checks that for every id. The listing assumption — how many units and how many hours the
-- sell-leg deposit is priced for — is NOT repeated here: it is read from Compare's constants,
-- so changing it in one place changes both.

local _, ns = ... -- Lua 5.1 as the client runs it: no goto, no //, no table.unpack

local D = {}
ns.Deals = D

local max, min = math.max, math.min

-- ns.Short lives in Core.lua, which this pass must not edit. It prints fractional copper
-- ("37.55c") for profits that carry the 5%/15% cut. Copper is whole, so the value is floored
-- before it is formatted: a tab row must not claim a fraction of a copper.
local Short0 = ns.Short
if type(Short0) == "function" then
  ns.Short = function(c) return Short0(math.floor(tonumber(c) or 0)) end
end

D.DEFAULT_MIN_PROFIT = 10000 -- 1g: below this the flip is not worth the walk
D.DEFAULT_COUNT = 15
D.MIN_UNITS = 5             -- fewer units than this on the buy side is "thin"
D.STALE_AFTER = 86400       -- either side older than a day
D.MAX_IDS = 40000           -- hard cap on candidates, so a huge pair of scans cannot stall
D.LIST_LIMIT = 200          -- rows one List() copies; the tab shows 16 of them per screen
D.CHAT_LIMIT = 100          -- rows /pp deals prints at most; the tab footer counts from it

local function Now() -- milliseconds, for the build's own timing; nil when there is no profiler
  if type(debugprofilestop) == "function" then return debugprofilestop() end
  return nil
end

-- ---------------------------------------------------------------- stored-data universe

-- Houses that actually have a scan. Two are needed before any deal exists.
function D.Scanned(markets)
  local out = {}
  for _, key in ipairs(markets or ns.Store.Markets()) do
    if ns.Store.Last(key) then out[#out + 1] = key end
  end
  return out
end

-- One packed scan folded into [id] = { p = price, q = units, t = scan time }, collecting the
-- ids in scan order so the candidate union below is deterministic. The packed fourth field is
-- not a real auction count (BrowseResultInfo has none), so it is not read here.
local function Overlay(scan, map, ids)
  local t = scan.t
  ns.Store.Each(scan.s, function(id, p, q)
    if not map[id] then ids[#ids + 1] = id end
    map[id] = { p = p, q = q, t = t }
  end)
end

-- The prices a house can be priced from, exactly as Store.Price reads them: its newest whole
-- scan is the source, and a newer partial overrides only the items it actually contains (its
-- prices are real; its silence about everything else is not a fact about the market).
local function Book(key)
  local scans = ns.Store.Market(key).scans
  local wholeAt = 0
  for i = #scans, 1, -1 do
    if scans[i].whole then wholeAt = i; break end
  end
  local map, ids = {}, {}
  local from = wholeAt > 0 and wholeAt or 1
  for i = from, #scans do Overlay(scans[i], map, ids) end
  return map, ids
end

-- The scan pairs Store.SalesPerDay would use, resolved once per market: the per-item rate
-- then costs one hash lookup per pair instead of two linear searches of a packed string.
-- This mirrors Store.SalesPerDay exactly (consecutive WHOLE scans only, same 0.02..7 day
-- gates), so a partial capture landing between two wholes hides no pair; the build harness
-- checks the two agree for every id it produces.
local function SalesPairs(mk)
  local scans = ns.Store.Wholes(mk.scans or {})
  local out = {}
  for i = #scans, 2, -1 do
    local a, b = scans[i], scans[i - 1]
    if a.t and b.t and a.t > b.t then
      local dt = (a.t - b.t) / 86400
      if dt >= 0.02 and dt <= 7 then
        out[#out + 1] = { older = b, newer = a, dt = dt }
      end
    end
  end
  return out
end

-- Laid out units per item in one scan: [id] = qty. Built once per scan, then reused for
-- every candidate that was in it.
local function QtyIndex(scan, cache)
  local m = cache[scan]
  if not m then
    m = {}
    ns.Store.Each(scan.s, function(id, p, q) m[id] = q end)
    cache[scan] = m
  end
  return m
end

-- Store.SalesPerDay's median over the same pairs, from the qty indexes. Rates is a scratch
-- table the caller reuses; it is emptied before returning.
local function SalesPerDay(pairsList, id, cache, rates)
  local n = 0
  for i = 1, #pairsList do
    local pr = pairsList[i]
    local q1 = QtyIndex(pr.older, cache)[id]
    if q1 then
      local q2 = QtyIndex(pr.newer, cache)[id]
      n = n + 1
      rates[n] = max(0, q1 - (q2 or 0)) / pr.dt
    end
  end
  local spd
  if n > 0 then
    table.sort(rates)
    if n % 2 == 1 then
      spd = rates[(n + 1) / 2]
    else
      spd = (rates[n / 2] + rates[n / 2 + 1]) / 2
    end
  end
  for i = 1, n do rates[i] = nil end
  return spd
end

-- ---------------------------------------------------------------- build (off the render path)

-- The sell-leg maths Compare.Best uses, per unit: the sale less the house's cut, the buy, and
-- the deposit's per-unit share (Fees.Breakdown charges it the same way). Returns the profit
-- and the whole stack's deposit. The qty/hours come from Compare's constants, never from a
-- literal here, so the two copies of this formula cannot drift.
local function Leg(price, side, id, buyPrice, qty, hours)
  local dep = ns.Fees.Deposit(side, id, price, qty, hours)
  return price * (1 - ns.Fees.Cut(side)) - buyPrice - (dep or 0) / qty, dep
end

-- Rows are ordered measured-first, then profit descending, then id — the order Build sorts
-- into and List's binary searches rely on. One definition, used by the build and the repair.
local function Before(a, b)
  local am, bm = a.salesPerDay ~= nil, b.salesPerDay ~= nil
  if am ~= bm then return am end
  if a.profit ~= b.profit then return a.profit > b.profit end
  return a.id < b.id
end

-- Walks the newest scan of every house once, then every candidate id once. Nothing here is
-- called from List()/Tab(): the render path only reads the result.
local function Build()
  local out = { rows = {}, byId = {}, considered = 0, missingDeposit = 0, missingIds = {}, untradeable = 0, ms = 0 }
  if not (ns.db and ns.Store and ns.Fees and ns.Market) then return out end

  local markets = D.Scanned()
  if #markets < 2 then return out end

  local started = Now()

  local houses = {}
  for i = 1, #markets do
    local key = markets[i]
    local map, ids = Book(key)
    if next(map) then
      houses[#houses + 1] = {
        key = key,
        label = ns.Market.Label(key),
        -- the same side string Compare passes to Fees (nil for a slashless key), not the
        -- whole key: Compare.lua asks Fees about the side, so the row must too
        side = string.match(key, "/([^/]+)$"),
        map = map,
        ids = ids,
        pairs = SalesPairs(ns.Store.Market(key)),
      }
    end
  end
  local nH = #houses
  if nH < 2 then return out end

  -- Which ordered house pairs a character can actually trade between, resolved ONCE for the
  -- whole build: same region/ruleset, own faction house <-> Blackwater. A per-id check would
  -- ask the client for the player's faction tens of thousands of times.
  local faction = ns.Market.Faction()
  local okPair = {}
  for i = 1, nH do
    okPair[i] = {}
    for j = 1, nH do
      okPair[i][j] = i ~= j and ns.Compare.CanTrade(houses[i].key, houses[j].key, faction) or false
    end
  end

  -- Candidate union, capped. Union, not one book: with three houses the smallest can miss
  -- a pair that exists between the two larger ones.
  local seen, ids = {}, {}
  for h = 1, nH do
    local list = houses[h].ids
    for i = 1, #list do
      local id = list[i]
      if not seen[id] then
        seen[id] = true
        if #ids < D.MAX_IDS then ids[#ids + 1] = id end
      end
    end
  end
  out.considered = #ids

  local rows = out.rows
  local missing = out.missingIds
  local qcache, rates = {}, {}
  -- the one listing assumption, owned by Compare
  local qty, hours = ns.Compare.DEFAULT_QTY, ns.Compare.DEFAULT_HOURS
  local sH, sP = {}, {} -- houses that carry one id, cheapest first (scratch, reused per id)

  for i = 1, #ids do
    local id = ids[i]

    -- Insertion sort of the houses that list this id: price ascending, then key ascending —
    -- the order Compare.Houses produces, which decides buy = [1] and the sell tie-break.
    local n = 0
    for h = 1, nH do
      local e = houses[h].map[id]
      if e then
        local j = n
        while j >= 1 do
          local pj = sP[j]
          if pj > e.p or (pj == e.p and houses[sH[j]].key > houses[h].key) then
            sH[j + 1] = sH[j]
            sP[j + 1] = pj
            j = j - 1
          else
            break
          end
        end
        sH[j + 1] = h
        sP[j + 1] = e.p
        n = n + 1
      end
    end

    if n >= 2 then
      -- Every tradeable ordered pair, the same enumeration Compare.Best does. Only same
      -- region/ruleset pairs, and only the player's own faction house with Blackwater: the
      -- other faction's house is not reachable in one flip.
      local buySlot, sellSlot, gain, dep
      for a = 1, n do
        local ha = sH[a]
        for b = 1, n do
          if okPair[ha][sH[b]] then
            local h = houses[sH[b]]
            local profit, d = Leg(sP[b], h.side, id, sP[a], qty, hours)
            if gain == nil or profit > gain then
              buySlot, sellSlot, gain, dep = a, b, profit, d
            end
          end
        end
      end

      if not buySlot then
        out.untradeable = out.untradeable + 1
      elseif gain > 0 then
        local buyHouse = houses[sH[buySlot]]
        local buy = buyHouse.map[id]
        local buyPrice = sP[buySlot]
        local sellHouse = houses[sH[sellSlot]]
        local flags = {}
        -- The sell side is where the units have to move, so that is the side we measure.
        local spd = SalesPerDay(sellHouse.pairs, id, qcache, rates)
        if not spd then flags[#flags + 1] = "no-demand" end
        if dep and dep > gain then flags[#flags + 1] = "deposit-eats-it" end
        if buy.q ~= nil and buy.q < D.MIN_UNITS then flags[#flags + 1] = "thin" end
        if not dep then
          -- vendor price was not cached when we asked: the row shows "deposit unknown" and
          -- the flag cannot fire yet. Remember the id so the client's own GET_ITEM_INFO_RECEIVED
          -- can rebuild later instead of leaving it frozen for the scan cycle.
          out.missingDeposit = out.missingDeposit + 1
          missing[id] = true
        end
        local row = {
          id = id,
          buyKey = buyHouse.key,
          buyLabel = buyHouse.label,
          buyPrice = buyPrice,
          buyQty = buy.q,
          sellKey = sellHouse.key,
          sellLabel = sellHouse.label,
          sellPrice = sP[sellSlot],
          profit = gain,
          margin = (gain / max(1, buyPrice)) * 100,
          salesPerDay = spd,
          deposit = dep,
          flags = flags,
          buyT = buy.t,
          sellT = sellHouse.map[id] and sellHouse.map[id].t,
        }
        rows[#rows + 1] = row
        out.byId[id] = row -- the repair path finds a row by id without walking 40,000 of them
      end
    end
  end

  -- measured rows first, then profit: an unmeasured item is not a dead item, it is an
  -- unproven one, and it must not outrank a trade with a sales history.
  table.sort(rows, Before)

  -- rows is measured-block then unmeasured-block, each by profit descending; List() uses
  -- this boundary to filter by floor without walking the whole table on every redraw.
  local measured = 0
  for i = 1, #rows do
    if rows[i].salesPerDay ~= nil then measured = i else break end
  end
  out.measured = measured

  local stopped = Now()
  if started and stopped then out.ms = stopped - started end
  return out
end

-- ---------------------------------------------------------------- cache

local cache = nil

local EMPTY = { rows = {}, byId = {}, considered = 0, missingDeposit = 0, missingIds = {}, untradeable = 0 }

-- A failed build is NOT an empty market: the error is kept on the cache and printed by Tab()
-- and /pp deals, because "no profitable flip in 0 scanned item(s)" would be a lie about the
-- market when the truth is a Lua error.
local function Failed(err)
  return { rows = {}, byId = {}, considered = 0, missingDeposit = 0, missingIds = {}, untradeable = 0, err = tostring(err) }
end

-- ---------------------------------------------------------------- deposit repair (D4, N1)

-- Ids the client has just learned that a cached row is waiting on, and whether a flush is
-- already queued. Coalescing lives in ONE timer, so a storm of GET_ITEM_INFO_RECEIVED costs
-- one pass over the ids it named — never a rebuild.
local repairSet, repairCount, repairPending = {}, 0, false

-- Re-price one cached row from the vendor value the client now has. The sell house is not
-- re-picked: the pair was chosen at build time and re-ranking it would need every house's
-- price and sales rate, which the row does not carry. What was wrong with the row is its
-- deposit, so that — and the profit, margin and flags that follow from it — is what is fixed.
local function Relearn(row, qty, hours)
  local side = string.match(row.sellKey, "/([^/]+)$")
  local profit, dep = Leg(row.sellPrice, side, row.id, row.buyPrice, qty, hours)
  if dep == nil then return false end -- still not cached: leave the row as it is
  row.profit, row.deposit = profit, dep
  row.margin = (profit / max(1, row.buyPrice)) * 100
  local flags = {}
  if row.salesPerDay == nil then flags[#flags + 1] = "no-demand" end
  if dep > profit then flags[#flags + 1] = "deposit-eats-it" end
  if row.buyQty ~= nil and row.buyQty < D.MIN_UNITS then flags[#flags + 1] = "thin" end
  row.flags = flags
  return true
end

-- Lift one repaired row out and binary-search it back into its own block, so the list stays
-- ordered (measured first, then profit descending, then id) without re-sorting forty thousand
-- rows for one changed profit.
local function Relocate(c, row)
  local rows = c.rows
  local n = #rows
  local at
  for i = 1, n do
    if rows[i] == row then at = i; break end
  end
  if not at then return end
  -- measured is a COUNT of measured rows, not an index, and the row comes back after the
  -- search: removing it shifts the block down by one for the search only.
  local count = c.measured or 0
  table.remove(rows, at)
  local lo, hi = 1, count - 1
  if row.salesPerDay == nil then lo, hi = count + 1, n - 1 end
  local a, b = lo, hi
  while a <= b do
    local mid = math.floor((a + b) / 2)
    local m = rows[mid]
    if m.profit > row.profit or (m.profit == row.profit and m.id < row.id) then
      a = mid + 1
    else
      b = mid - 1
    end
  end
  table.insert(rows, a, row)
  c.measured = count
end

-- One pass over the ids the client has just learned. Returns how many rows were re-priced.
local function Repair(ids)
  local c = cache
  if not (c and c.rows) then return 0 end
  local qty, hours = ns.Compare.DEFAULT_QTY, ns.Compare.DEFAULT_HOURS
  local changed = 0
  for i = 1, #ids do
    local id = ids[i]
    local row = c.byId[id]
    if row and row.deposit == nil then
      if Relearn(row, qty, hours) then
        Relocate(c, row)
        c.missingIds[id] = nil
        c.missingDeposit = max(0, c.missingDeposit - 1)
        changed = changed + 1
      end
    end
  end
  return changed
end

local function FlushRepair()
  repairPending = false
  local ids, n = {}, repairCount
  for id in pairs(repairSet) do ids[#ids + 1] = id end
  repairSet, repairCount = {}, 0
  if n > 0 then Repair(ids) end
end

-- A deposit that was unknown because the client had not cached the item yet must not stay
-- unknown for the rest of the scan cycle — and must not cost a rebuild per item either (N1:
-- 50 events used to be 50 full rebuilds). Queue the id behind one timer; the flush repairs
-- the whole queue in a single pass over it.
local function ScheduleRepair(id)
  if not repairSet[id] then
    repairSet[id] = true
    repairCount = repairCount + 1
  end
  if repairPending then return end
  if C_Timer and type(C_Timer.After) == "function" then
    repairPending = true
    C_Timer.After(2, FlushRepair)
  end
  -- no scheduler here: the ids stay queued and the next scan's rebuild covers them
end

function D.Rebuild()
  cache = nil
  repairSet, repairCount, repairPending = {}, 0, false
  if not (ns.db and ns.Store and ns.Fees and ns.Compare) then return end
  local ok, result = pcall(Build)
  if not ok then
    cache = Failed(result)
    ns.Print("deals: could not build the list — " .. tostring(result))
    return
  end
  cache = result
end

-- What the last build cost: rows ranked, ids considered, deposits unknown, milliseconds.
function D.LastBuild() return cache end

-- The only things that build: a whole scan (fires once per scan, after the final Store.Save in
-- Scan.Finish) and login. A partial capture — an own scan cut short, or a browse the player did
-- not start — builds nothing: rebuilding the whole list on every pause in manual browsing is what
-- the 3 s passive timeout used to cost. Logout is an invalidator only.
ns.On("PFP_SCAN_FINISHED", function(key)
  local last = key and ns.Store and ns.Store.Last(key)
  -- a partial capture leaves the ranked list as it was: blanking the cache here would empty the
  -- tab until the next whole scan, and rebuilding on every browsing pause is the cost this pass
  -- removes. A whole scan is the only thing that ranks the book again.
  if last and last.whole then D.Rebuild() end
end)
ns.On("PLAYER_LOGIN", D.Rebuild)
ns.On("PLAYER_LOGOUT", function() cache = nil end)
-- PFP_SCAN_SAVED is deliberately not an invalidator: every save would blank the list until the
-- next whole scan. Rows already ranked keep their own age flags (STALE_AFTER) until then.

ns.On("GET_ITEM_INFO_RECEIVED", function(id)
  local m = cache and cache.missingIds
  if m and m[id] then ScheduleRepair(id) end
end)

local function Current()
  return cache or EMPTY
end

-- ---------------------------------------------------------------- public list

local function Copy(b, now)
  local flags = {}
  local age = max(now - (b.buyT or 0), now - (b.sellT or 0))
  if age > D.STALE_AFTER then flags[#flags + 1] = "stale" end
  for i = 1, #b.flags do flags[#flags + 1] = b.flags[i] end
  return {
    id = b.id,
    buyKey = b.buyKey,
    buyLabel = b.buyLabel,
    buyPrice = b.buyPrice,
    buyQty = b.buyQty,
    sellKey = b.sellKey,
    sellLabel = b.sellLabel,
    sellPrice = b.sellPrice,
    profit = b.profit,
    margin = b.margin,
    salesPerDay = b.salesPerDay,
    deposit = b.deposit,
    flags = flags,
    age = age,
  }
end

-- The last index in rows[lo..hi] whose profit still clears the floor. A block is sorted by
-- profit descending, so a binary search finds it without touching every row: a redraw must
-- not walk 40,000 entries to show 16.
local function LastAbove(rows, lo, hi, floor)
  local a, b, found = lo, hi, lo - 1
  while a <= b do
    local mid = math.floor((a + b) / 2)
    if rows[mid].profit >= floor then
      found = mid
      a = mid + 1
    else
      b = mid - 1
    end
  end
  return found
end

-- ns.Deals.List(opts) -> rows, positiveProfitCount, matchedCount, unmeasuredMatchedCount
--   opts.minProfit  copper floor, default 1g (D.DEFAULT_MIN_PROFIT)
--   opts.minSales   units/day floor for measured rows only
--   opts.limit      rows to copy, default D.LIST_LIMIT (200); counts are not limited by it
-- Rows: { id, buyKey, buyLabel, buyPrice, buyQty, sellKey, sellLabel, sellPrice, profit,
--         margin, salesPerDay, deposit, flags, age }
-- profit <= 0 is never listed, whatever the filter. A row with no sales measurement is
-- kept (flagged "no-demand") even when opts.minSales is set: unmeasured is not dead.
-- Pure reads of the table Build() ranked: no Compare, no Fees, no Store, no GetItemInfo.
function D.List(opts)
  opts = opts or {}
  local minProfit = tonumber(opts.minProfit)
  if minProfit == nil then minProfit = D.DEFAULT_MIN_PROFIT end
  local minSales = tonumber(opts.minSales)
  local limit = tonumber(opts.limit)
  if limit == nil then limit = D.LIST_LIMIT end

  local cur = Current()
  local base = cur.rows
  local n = #base
  local now = time()
  local out = {}

  if minSales == nil then
    -- no per-row filter beyond the floor: two binary searches, then copy at most `limit`
    local cut = cur.measured or 0
    if cut > n then cut = n end
    local m1 = LastAbove(base, 1, cut, minProfit)
    local m2 = LastAbove(base, cut + 1, n, minProfit)
    local i = 1
    while i <= m1 and #out < limit do
      out[#out + 1] = Copy(base[i], now)
      i = i + 1
    end
    local j = cut + 1
    while j <= m2 and #out < limit do
      out[#out + 1] = Copy(base[j], now)
      j = j + 1
    end
    -- the unmeasured block is all matched, so its matched count is its unmeasured count
    return out, n, m1 + (m2 - cut), m2 - cut
  end

  local matched, unmeasured = 0, 0
  for i = 1, n do
    local b = base[i]
    if b.profit > 0 and b.profit >= minProfit then
      local keep = true
      if minSales and b.salesPerDay and b.salesPerDay < minSales then keep = false end
      if keep then
        matched = matched + 1
        if b.salesPerDay == nil then unmeasured = unmeasured + 1 end
        if #out < limit then out[#out + 1] = Copy(b, now) end
      end
    end
  end
  return out, n, matched, unmeasured
end

-- ---------------------------------------------------------------- text

local function FlagsText(flags)
  if #flags == 0 then return "" end
  return " [" .. table.concat(flags, ", ") .. "]"
end

-- 0 units/day is a measurement (the book did not move); nil is not. Never print 0 for nil,
-- and print "unknown" rather than inventing a synonym for it.
local function Rate(spd)
  if spd == nil then return "unknown" end
  if spd < 0.1 then return string.format("%.2f/d", spd) end
  return string.format("%.1f/d", spd)
end

local function MarginPct(m)
  if m == nil then return "unknown" end
  return string.format("%.0f%%", m)
end

-- "Alliance · eu PvE" -> "Alliance": the tab row has space for the house, not the realm.
local function House(key)
  local label = ns.Market.Label(key)
  local cut = string.find(label, " · ", 1, true)
  if cut then return string.sub(label, 1, cut - 1) end
  return label
end

-- ---------------------------------------------------------------- tab (plain data for UI.lua)

function D.Tab()
  local cur = Current()
  if cur.err then
    return {
      { left = "deals: the list could not be built — " .. cur.err, right = "" },
      { left = "this is a Lua error, not an empty market — /pp deals prints the same", right = "" },
    }
  end
  local houses = D.Scanned()
  if #houses == 0 then
    return { { left = "no house scanned yet — scan your house, then Blackwater, to rank deals", right = "" } }
  end
  if #houses < 2 then
    return { { left = "only one house scanned — scan a second house (Blackwater) to rank deals", right = "" } }
  end
  local rows, total, matched, unmeasured = D.List()
  if matched == 0 then
    local out = {
      { left = "no flip above " .. ns.Money(D.DEFAULT_MIN_PROFIT) .. " in the current scans",
        right = string.format("%d profitable", total) },
      { left = "lower the floor: /pp deals 20 0", right = "min profit 0" },
    }
    if (cur.untradeable or 0) > 0 then
      out[#out + 1] = {
        left = string.format("%d item(s) skipped: their houses cannot trade with each other (another faction, or another realm)", cur.untradeable),
        right = "",
      }
    end
    return out
  end
  local out = {}
  out[1] = {
    left = string.format("%d flips · %d without sales data · floor %s", matched, unmeasured, ns.Money(D.DEFAULT_MIN_PROFIT)),
    right = "click = breakdown",
  }
  for i = 1, #rows do
    local r = rows[i]
    out[#out + 1] = {
      id = r.id,
      left = string.format("%s %s→%s %s · %s%s", House(r.buyKey), ns.Short(r.buyPrice),
        ns.Short(r.sellPrice), House(r.sellKey), Rate(r.salesPerDay), FlagsText(r.flags)),
      right = string.format("+%s %s", ns.Short(r.profit), MarginPct(r.margin)),
    }
  end
  -- The footer counts from the page the tab actually copied AND from the count the command
  -- can actually print: /pp deals clamps at D.CHAT_LIMIT, so recommending more than that
  -- would point at rows it silently drops (N2).
  local more = matched - #rows
  if more > 0 then
    local reach = min(D.CHAT_LIMIT, matched)
    out[#out + 1] = { left = string.format("… %d more in the scans — /pp deals %d shows the top %d", more, reach, reach), right = "" }
  end
  return out
end

-- ---------------------------------------------------------------- chat

local function PrintRow(r)
  ns.Print(string.format("  %s  buy %s on %s → sell %s on %s",
    ns.Link(r.id), ns.Money(r.buyPrice), r.buyLabel or r.buyKey,
    ns.Money(r.sellPrice), r.sellLabel or r.sellKey))
  local deposit = r.deposit and ("deposit " .. ns.Money(r.deposit)) or "deposit unknown"
  ns.Print(string.format("     +%s net (%s) · %s · %s%s",
    ns.Money(r.profit), MarginPct(r.margin), Rate(r.salesPerDay), deposit, FlagsText(r.flags)))
end

ns.Slash("deals", function(rest)
  local count, floor = string.match(rest or "", "^%s*(%d*)%s*(%d*)")
  local n = tonumber(count) or D.DEFAULT_COUNT
  local minProfit = tonumber(floor)
  n = max(1, min(D.CHAT_LIMIT, n))

  local cur = Current()
  if cur.err then
    ns.Print("deals: the list could not be built — " .. cur.err)
    ns.Print("deals: this is an error, not an empty market — nothing about the scans has changed.")
    return
  end

  local houses = D.Scanned()
  if #houses < 2 then
    ns.Print(#houses == 0
      and "deals: no house scanned yet — scan your house, then Blackwater."
      or "deals: only one house scanned — scan a second house (Blackwater) to rank cross-house flips.")
    return
  end

  local rows, total, matched = D.List({ minProfit = minProfit })
  local floorCopper = minProfit or D.DEFAULT_MIN_PROFIT
  local considered = cur.considered
  if matched == 0 then
    local tail = minProfit and "" or " — try /pp deals 20 0 for sub-1g rows"
    if total > 0 then
      -- total is the profitable-row count, not the scanned-item count; label both.
      ns.Print(string.format("deals: no flip above %s — %d profitable flip(s) below that floor in %d scanned item(s)%s",
        ns.Money(floorCopper), total, considered, tail))
    else
      ns.Print(string.format("deals: no profitable flip in %d scanned item(s)%s", considered, tail))
    end
    if (cur.untradeable or 0) > 0 then
      ns.Print(string.format("  %d item(s) skipped: their houses cannot trade with each other (another faction, or another realm)", cur.untradeable))
    end
    return
  end
  local shown = min(n, #rows)
  ns.Print(string.format("deals — %d positive-profit flip(s) in %d scanned item(s), showing top %d, floor %s",
    matched, considered, shown, ns.Money(floorCopper)))
  for i = 1, shown do PrintRow(rows[i]) end
  local more = matched - shown
  if more > 0 then
    local ask = min(D.CHAT_LIMIT, matched)
    if ask > shown then
      ns.Print(string.format("  … %d more: /pp deals %d", more, ask))
    else
      -- the command clamps n at 100; never recommend a count it would silently cut
      ns.Print(string.format("  … %d more (chat shows at most %d — see the Deals tab)", more, D.CHAT_LIMIT))
    end
  end
end, "ranked cross-house flips: /pp deals [n] [min profit in copper]")
