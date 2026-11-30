-- Scan: a full browse of the open auction house, aggregated per item, plus a probe that
-- records exactly which fields this client hands out. The browse answer is one row per item
-- and — per the client's own API documentation — carries no auction count at all, so none is
-- stored. A row whose key carries a random suffix is a different good (see Absorb) and is kept
-- out of the plain item entirely. Depth for stackable items comes from the commodity search
-- results (see the ladder section), depth for the rest from the classic query when present.
--
-- Only an own scan that reached HasFullBrowseResults() is stored as a whole scan; a browse the
-- player did not start is a partial price capture, and a query that is not ours aborts an own
-- scan instead of being saved as one. See "whose results are these?" below.

local _, ns = ...

local Sc = {}
ns.Scan = Sc

local AH = C_AuctionHouse

Sc.state = nil        -- { map = {}, rows = 0, own = false, gen = 0, t = 0, last = 0, done = false }
Sc.QUIET = 3          -- seconds without a row event before a scan is taken as finished
Sc.MIN_ROWS = 25      -- fewer rows than this and nothing is saved
Sc.aborted = 0        -- own scans abandoned because someone else's query took the buffer

local function BattlePet(key)
  local s = key and key.battlePetSpeciesID
  return type(s) == "number" and s > 0
end

local function Fresh()
  return { map = {}, sx = {}, names = {}, rows = 0, own = false, gen = 0, t = time(), last = time(), done = false }
end

-- The client's own name for an item key, when it has one. The browse row already carries the
-- full key, so this is the only label that is not a guess: C_AuctionHouse.GetItemKeyInfo
-- returns an ItemKeyInfo with itemName. nil when the call or the field is absent.
local function KeyName(key)
  if type(AH) ~= "table" or type(AH.GetItemKeyInfo) ~= "function" then return nil end
  local ok, info = pcall(AH.GetItemKeyInfo, key)
  local name = ok and type(info) == "table" and info.itemName or nil
  if type(name) == "string" and name ~= "" then return name end
  return nil
end
Sc.KeyName = KeyName

local function Absorb(st)
  local results = AH.GetBrowseResults()
  if type(results) ~= "table" then return end
  -- GetBrowseResults hands back the whole list loaded so far, so each absorb rebuilds rather
  -- than adds: adding into the previous map would count every page again on the next event
  -- (and once more in Finish), inflating quantities and auctions.
  local map, sx, names = {}, {}, {}
  for i = 1, #results do
    local row = results[i]
    local key = row and row.itemKey
    local id = key and key.itemID
    local price = row and row.minPrice
    if type(id) == "number" and type(price) == "number" and price > 0 and not BattlePet(key) then
      local qty = tonumber(row.totalQuantity) or 1
      -- C_AuctionHouse.BrowseResultInfo documents itemKey, appearanceLink, totalQuantity,
      -- minPrice and containsOwnerItem — there is no auction count in the answer, so the old
      -- `row.numAuctions` read was always nil and every item got a made-up 1. The packed record
      -- keeps its fourth field for format stability; it is written as 0, meaning "not reported".
      -- A random-suffix row is a DIFFERENT GOOD ("of the Eagle" is not the plain chest), so it
      -- goes to the suffix map only. Folding it into map[id] made the "plain" price the cheapest
      -- variant and let Deals pair one suffix on one house with another suffix on the next.
      local sfx = tonumber(key.itemSuffix) or 0
      if sfx > 0 then
        local by = sx[id]
        if not by then
          by = {}
          sx[id] = by
        end
        local b = by[sfx]
        if not b then
          by[sfx] = { p = price, q = qty }
        else
          if price < b.p then b.p = price end
          b.q = b.q + qty
        end
        local nm = KeyName(key)
        if nm then names[id .. ":" .. sfx] = nm end
      else
        local a = map[id]
        if not a then
          map[id] = { p = price, q = qty, n = 0 }
        else
          if price < a.p then a.p = price end
          a.q = a.q + qty
        end
      end
    end
  end
  st.map, st.sx, st.names = map, sx, names
  st.rows = #results
  st.last = time()
end

local function Probe(st)
  local results = AH.GetBrowseResults and AH.GetBrowseResults() or nil
  local row = type(results) == "table" and results[1] or nil
  local keys, keyKeys = {}, {}
  if type(row) == "table" then
    for k, v in pairs(row) do keys[#keys + 1] = k .. "=" .. type(v) end
    table.sort(keys)
    if type(row.itemKey) == "table" then
      for k, v in pairs(row.itemKey) do keyKeys[#keyKeys + 1] = k .. "=" .. type(v) end
      table.sort(keyKeys)
    end
  end
  local probe = {
    t = time(),
    rows = st and st.rows or 0,
    rowFields = keys,
    itemKeyFields = keyKeys,
    has = {
      GetBrowseResults = type(AH.GetBrowseResults) == "function",
      HasFullBrowseResults = type(AH.HasFullBrowseResults) == "function",
      RequestMoreBrowseResults = type(AH.RequestMoreBrowseResults) == "function",
      IsThrottledMessageSystemReady = type(AH.IsThrottledMessageSystemReady) == "function",
      SendBrowseQuery = type(AH.SendBrowseQuery) == "function",
      SendSearchQuery = type(AH.SendSearchQuery) == "function",
      SearchForFavorites = type(AH.SearchForFavorites) == "function",
      SearchForItemKeys = type(AH.SearchForItemKeys) == "function",
      GetItemKeyInfo = type(AH.GetItemKeyInfo) == "function",
      MakeItemKey = type(AH.MakeItemKey) == "function",
      hooksecurefunc = type(hooksecurefunc) == "function",
      GetCommoditySearchResultInfo = type(AH.GetCommoditySearchResultInfo) == "function",
      GetNumCommoditySearchResults = type(AH.GetNumCommoditySearchResults) == "function",
      GetCommoditySearchResultsQuantity = type(AH.GetCommoditySearchResultsQuantity) == "function",
      QueryAuctionItems = type(QueryAuctionItems) == "function",
      GetAuctionItemInfo = type(GetAuctionItemInfo) == "function",
      GetNumAuctionItems = type(GetNumAuctionItems) == "function",
      GetAllAuctionItems = type(GetAllAuctionItems) == "function",
      GetItemInfo = type(rawget(_G, "GetItemInfo")) == "function",
      C_Item_GetItemInfo = type(type(C_Item) == "table" and C_Item.GetItemInfo or nil) == "function",
    },
  }
  -- #1/#4: the two shapes that only a login can settle — where the item query lives, and what
  -- GetProfessions() actually answers. Types, not booleans: "nil" is the answer that matters.
  probe.itemInfo = string.format("GetItemInfo=%s, C_Item.GetItemInfo=%s, shim=%s",
    type(rawget(_G, "GetItemInfo")),
    type(type(C_Item) == "table" and C_Item.GetItemInfo or nil),
    type(ns.GetItem) == "function" and "present" or "absent")
  probe.professionsShape = ns.ProfessionShape and ns.ProfessionShape() or "not reported"
  ns.db.opts.probe = probe
  -- bonus: the key names C_TradeSkillUI.GetProfessionInfoBySkillLineID actually returns —
  -- the API dump names ProfessionInfo but does not define its fields
  if ns.Professions and ns.Professions.ProbeInfo then
    probe.professions = ns.Professions.ProbeInfo()
  end
  return probe
end

-- ---------------------------------------------------------------- whose results are these?
-- GetBrowseResults() is ONE client-wide buffer, rebuilt by whoever asked last: the default UI,
-- Playfulls, the client on open, or another addon. A browse event therefore says "the buffer
-- changed", not "our query answered". The three calls documented to start a browse query are
-- hooked to stamp a generation. An own scan remembers the generation its own query got; any
-- later stamp means the buffer now answers someone else, so the scan is abandoned and NOTHING
-- is saved — a 30-item search must never be stored as the house's whole scan.
--
-- Residual client-only unknowns (see prs/fix-truth.md): whether the default UI sends a browse
-- on open, and whether SearchForFavorites / SearchForItemKeys really replace GetBrowseResults()
-- (the reference documents them, not what they write). Both are treated as foreign here, which
-- fails closed: a scan may be abandoned, never trusted.
local Q = { gen = 0, own = 0 }
local expecting = false

local AbortOwn -- forward: WatchQueries calls it

local function Stamp(mine)
  Q.gen = Q.gen + 1
  if mine then Q.own = Q.gen end
  return Q.gen
end

local function WatchQueries()
  if type(hooksecurefunc) ~= "function" or type(AH) ~= "table" then return end
  local function OnQuery()
    local mine = expecting
    expecting = false
    Stamp(mine)
    if not mine then AbortOwn() end
  end
  local names = { "SendBrowseQuery", "SearchForFavorites", "SearchForItemKeys" }
  for i = 1, #names do
    if type(AH[names[i]]) == "function" then pcall(hooksecurefunc, AH, names[i], OnQuery) end
  end
end

AbortOwn = function()
  local st = Sc.state
  if not (st and st.own and not st.done) then return end
  Sc.state = nil
  Sc.aborted = (Sc.aborted or 0) + 1
  ns.Print("scan aborted: another browse query replaced the results — nothing was saved. Run /pp scan again and leave the auction house alone while it runs.")
end

WatchQueries()

-- The generation the current buffer answers, for /pp probe and the harness.
function Sc.Generation() return Q.gen, Q.own end

local function Finish(how)
  local st = Sc.state
  if not st or st.done then return end
  if st.own and Q.gen ~= st.gen then
    st.done = true
    Sc.state = nil
    -- an abort caught at close is an abort too: /pp probe counts both paths
    Sc.aborted = (Sc.aborted or 0) + 1
    ns.Print("scan aborted: the browse results were replaced by another query — nothing was saved.")
    return
  end
  st.done = true
  Absorb(st) -- the whole list has the last word over the pages we counted
  local items = 0
  for _ in pairs(st.map) do items = items + 1 end
  -- only an own scan that reached the client's own "full results" answer is a whole scan
  local whole = st.own and how == "complete"
  if st.rows >= Sc.MIN_ROWS and items > 0 then
    local key = ns.Market.Key()
    local n, keptWhole, prevItems = ns.Store.Save(key, st.map, st.t, st.rows, st.own, whole, st.sx, st.names)
    -- Store.Save's trim drops the oldest non-whole scan first, which can be the record just
    -- written when whole scans already fill the slots. Then nothing of this capture survived, so
    -- it must not claim a price was kept (it used to say "a price for those items only").
    local kept = ns.Store.Last(key)
    local dropped = not (kept and kept.t == st.t and (kept.items or 0) == n)
    if dropped then
      -- silent: the store is full of whole scans and this capture was worth less than them
    elseif keptWhole then
      ns.Print(string.format("Scan saved: %d rows, %d items on %s.", st.rows, n, ns.Market.Label(key)))
    elseif st.own then
      local why = prevItems
        and string.format(" (%d items is under half the previous whole scan's %d, so it is not a whole scan)", n, prevItems)
        or ""
      ns.Print(string.format("Partial scan saved: %d rows, %d items on %s%s.", st.rows, n, ns.Market.Label(key), why))
    end
    -- A passive capture is silent by design: the player did not ask for a scan, so a pause in
    -- browsing must not produce a chat line. And only a whole scan rebuilds the deal list —
    -- a partial changes a few prices and is not worth a full Deals.Rebuild on the browsing path.
    if keptWhole then ns.Fire("PFP_SCAN_FINISHED", key, st) end
  elseif st.own then
    ns.Print("scan found nothing worth saving (" .. tostring(st.rows) .. " rows).")
  end
  Sc.state = nil
end

local idle = CreateFrame("Frame")
local acc = 0
idle:SetScript("OnUpdate", function(_, dt)
  acc = acc + dt
  if acc < 0.5 then return end
  acc = 0
  if Sc.Tick then Sc.Tick() end
end)

-- The documented AuctionHouseBrowseQuery has no nilable `searchString` or `sorts`: the sort list
-- is required even for an empty search. AuctionHouseSortType is { sortOrder, reverseSort } and
-- sortOrder is an AuctionHouseSortOrder. The dump names that enum as a type but does not publish
-- its numeric members, so the value is read from the client's own Enum table at runtime — never
-- guessed here.
local function DefaultSorts()
  local enum = type(Enum) == "table" and Enum.AuctionHouseSortOrder or nil
  local order = type(enum) == "table" and (enum.Price or enum.UnitPrice) or nil
  if type(order) ~= "number" then return nil end
  return { { sortOrder = order, reverseSort = false } }
end
Sc.DefaultSorts = DefaultSorts

function Sc.Start()
  if type(AH) ~= "table" or type(AH.SendBrowseQuery) ~= "function" then
    ns.Print("this client has no C_AuctionHouse browse API.")
    return
  end
  if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
    ns.Print("open an auction house first.")
    return
  end
  -- a passive capture is not a scan: it is whatever the player last searched for, so a scan
  -- replaces it instead of waiting for the auction house to close
  if Sc.state and Sc.state.own and not Sc.state.done then
    ns.Print("a scan is already running.")
    return
  end
  local sorts = DefaultSorts()
  if not sorts then
    -- sending a query without the required `sorts` is the failure this guard exists for
    ns.Print("browse query not sent: Enum.AuctionHouseSortOrder is missing, so the required sorts table cannot be built honestly.")
    return
  end
  local before = Q.gen
  local st = Fresh()
  st.own = true
  expecting = true
  local ok, err = pcall(AH.SendBrowseQuery, { searchString = "", sorts = sorts })
  if not ok then
    expecting = false
    ns.Print("browse query failed: " .. tostring(err))
    return
  end
  -- the hook stamps our own query; without hooksecurefunc the stamp is made here
  expecting = false
  if Q.gen == before then Stamp(true) end
  st.gen = Q.gen
  Sc.state = st
  ns.Print("scanning " .. ns.Market.Label() .. " — leave the window open until it finishes.")
end

function Sc.Running()
  return Sc.state ~= nil and not Sc.state.done
end

-- Listening to any browse the player (or another addon) starts: the events are broadcast, so a
-- Playfulls scan is captured too. ours is false, so it never seeds the sales pairs and is never
-- marked whole. A passive capture is superseded by the next one and by /pp scan.
local function Heard()
  local st = Sc.state
  if st and not st.done then return st end
  st = Fresh()
  st.own = false
  st.gen = Q.gen
  Sc.state = st
  return st
end

local function OnResults()
  local st = Sc.state
  if st and not st.done and st.own and Q.gen ~= st.gen then
    AbortOwn()
    st = nil
  end
  if not st or st.done then st = Heard() end
  Absorb(st)
  if st.own then Sc.MaybePage() end
end

ns.On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", OnResults)
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", OnResults)

ns.On("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", function()
  local st = Sc.state
  if not (st and st.own and not st.done) then return end
  if Q.gen ~= st.gen then AbortOwn(); return end
  pcall(AH.RequestMoreBrowseResults)
end)

ns.On("AUCTION_HOUSE_CLOSED", function()
  if Sc.state and not Sc.state.done then Finish("partial") end
end)

function Sc.MaybePage()
  local st = Sc.state
  if not st or not st.own or st.done then return end
  if Q.gen ~= st.gen then AbortOwn(); return end
  if type(AH.HasFullBrowseResults) == "function" and AH.HasFullBrowseResults() then
    Finish("complete")
    return
  end
  local ready = true
  if type(AH.IsThrottledMessageSystemReady) == "function" then
    ready = AH.IsThrottledMessageSystemReady()
  end
  if ready then pcall(AH.RequestMoreBrowseResults) end
end

ns.Slash("scan", function()
  Sc.Start()
end, "scan the open auction house")

ns.Slash("probe", function()
  local probe = Probe(Sc.state)
  ns.Print("probe saved. row fields: " .. table.concat(probe.rowFields, ", "))
  ns.Print("itemKey fields: " .. table.concat(probe.itemKeyFields, ", "))
  local has, list = probe.has, {}
  for k, v in pairs(has) do if v then list[#list + 1] = k end end
  table.sort(list)
  ns.Print("available: " .. table.concat(list, ", "))
  ns.Print("item info: " .. tostring(probe.itemInfo))
  ns.Print("professions: " .. tostring(probe.professionsShape))
  ns.Print(string.format("browse generation %d (own query %s), own scans aborted so far: %d",
    Q.gen, Q.own > 0 and tostring(Q.own) or "none", Sc.aborted or 0))
  local pf = probe.professions
  if pf then
    if not pf.hasAllLines then
      ns.Print("profession Info probe: C_TradeSkillUI.GetAllProfessionTradeSkillLines is absent.")
    else
      local keys = #pf.fields > 0 and table.concat(pf.fields, ", ") or "the call returned no table"
      ns.Print(string.format("profession Info probe: %d skill line(s); keys: %s", #pf.lines, keys))
    end
    for i = 1, #(pf.slots or {}) do ns.Print("  GetProfessionInfo " .. pf.slots[i]) end
  end
  ns.Print("run this right after a scan so the fields are real.")
end, "record which auction-house fields this client hands out")

-- ---------------------------------------------------------------- ladder
-- Two documented paths, and the command says which one answered.
--
-- Commodity path (stackable items). C_AuctionHouse.GetCommoditySearchResultInfo(itemID, index)
-- returns CommoditySearchResultInfo { itemID, quantity, unitPrice, auctionID, owners,
-- totalNumberOfOwners, timeLeftSeconds, numOwnerItems, containsOwnerItem, containsAccountItem } —
-- one row per listing. C_AuctionHouse.GetNumCommoditySearchResults(itemID) is the documented row
-- count (it returns `numSearchResults`). C_AuctionHouse.GetCommoditySearchResultsQuantity(itemID)
-- returns `totalQuantity`, i.e. units listed, so it is printed as units and never used as a bound.
--
-- The documented API has no SendCommoditiesSearch: a search starts with
-- C_AuctionHouse.SendSearchQuery(itemKey, sorts, separateOwnerItems, minLevelFilter,
-- maxLevelFilter) — capped at 100 calls a minute by its own documentation — and the rows arrive on
-- COMMODITY_SEARCH_RESULTS_ADDED / _UPDATED carrying the itemID.
--
-- Classic path (stackless items): QueryAuctionItems + GetAuctionItemInfo, unchanged; used when the
-- item does not stack, when the commodity answer is empty, or when there is no commodity API.

local ladderItem -- itemID waiting on the classic AUCTION_ITEM_LIST_UPDATE
local pending    -- { id = itemID, t = time() } waiting on the commodity answer

Sc.LADDER_ROWS = 10 -- rungs printed per ladder
Sc.LADDER_WAIT = 3  -- seconds to wait for COMMODITY_SEARCH_RESULTS_* before saying so

function Sc.ClassicAvailable()
  return type(QueryAuctionItems) == "function" and type(GetAuctionItemInfo) == "function" and type(GetNumAuctionItems) == "function"
end

function Sc.CommodityAvailable()
  return type(AH) == "table"
    and type(AH.GetCommoditySearchResultInfo) == "function"
    and type(AH.GetNumCommoditySearchResults) == "function"
end

-- The client's own maxStack (8th return of the item query); a commodity is a stackable by definition.
local function MaxStack(id)
  local _, _, _, _, _, _, _, stack = ns.GetItem(id)
  return tonumber(stack)
end

-- First Sc.LADDER_ROWS commodity rows -> { { p = unitPrice, q = quantity }, ... }, plus the row count.
local function CommodityRungs(id)
  local rows = 0
  local ok, count = pcall(AH.GetNumCommoditySearchResults, id)
  if ok and type(count) == "number" and count > 0 then rows = count end
  local rungs = {}
  for i = 1, math.min(rows, Sc.LADDER_ROWS) do
    local ok2, row = pcall(AH.GetCommoditySearchResultInfo, id, i)
    if not ok2 or type(row) ~= "table" then break end
    local price, qty = tonumber(row.unitPrice), tonumber(row.quantity)
    if price and price > 0 and qty and qty > 0 then
      rungs[#rungs + 1] = { p = price, q = qty }
    end
  end
  -- the client's commodity rows come cheapest first; sorted anyway so the ladder never goes down
  table.sort(rungs, function(a, b) return a.p < b.p end)
  return rungs, rows
end

local function CommodityUnits(id)
  if type(AH.GetCommoditySearchResultsQuantity) ~= "function" then return nil end
  local ok, total = pcall(AH.GetCommoditySearchResultsQuantity, id)
  if ok and type(total) == "number" then return total end
  return nil
end

-- countText says what the number means: "37 row(s)" for commodities, "42 auction(s)" for the
-- classic query. `more` is rows held back by Sc.LADDER_ROWS (commodity path only).
local function PrintRungs(id, path, rungs, countText, units, more)
  local head = "ladder for " .. ns.Link(id) .. " — " .. path .. ", " .. countText
  if units then head = head .. ", " .. units .. " units listed" end
  local lines = { head .. ":" }
  local cum = 0
  for i = 1, #rungs do
    cum = cum + rungs[i].q
    lines[#lines + 1] = string.format("  %s x%d  (cumulative %d)", ns.Money(rungs[i].p), rungs[i].q, cum)
  end
  if more and more > 0 then
    lines[#lines + 1] = string.format("  (+%d more row(s) not shown)", more)
  end
  ns.Print(table.concat(lines, "\n"))
  ns.Fire("PFP_LADDER", id, rungs)
end

-- Print the ladder from whatever the client already holds for this item. false = no rows yet.
local function CommodityDone(id)
  local rungs, rows = CommodityRungs(id)
  if #rungs == 0 then return false end
  PrintRungs(id, "commodity path (C_AuctionHouse.GetCommoditySearchResultInfo)",
    rungs, rows .. " row(s)", CommodityUnits(id), rows - #rungs)
  return true
end

-- Classic path: one row per auction, read when AUCTION_ITEM_LIST_UPDATE lands.
local function ClassicLadder(id, why)
  if not Sc.ClassicAvailable() then
    ns.Print(why .. " — and this client has no classic QueryAuctionItems either, so no depth can be read for item " .. id .. ".")
    return
  end
  local name = ns.GetItem(id)
  if not name then
    ns.Print("client does not know item " .. id .. " yet.")
    return
  end
  ladderItem = id
  local ok = pcall(QueryAuctionItems, name, 0, 0, 0, false, nil, nil, nil)
  if not ok then
    ladderItem = nil
    ns.Print("classic query failed — this client takes a different QueryAuctionItems signature; /pp probe records what it has.")
    return
  end
  ns.Print(why .. " — asking the classic per-auction query for " .. name .. ".")
end

local function CommodityStart(id)
  local sorts = DefaultSorts()
  if not sorts then
    ns.Print("commodity query not sent: Enum.AuctionHouseSortOrder is missing, so the required sorts table cannot be built honestly.")
    ClassicLadder(id, "no sort order is available")
    return
  end
  local key
  if type(AH.MakeItemKey) == "function" then
    local ok, made = pcall(AH.MakeItemKey, id)
    if ok then key = made end
  end
  -- the documented ItemKey fields, used only when MakeItemKey is absent
  if type(key) ~= "table" then
    key = { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
  end
  local ok, err = pcall(AH.SendSearchQuery, key, sorts, false, 0, 0)
  if not ok then
    ns.Print("commodity search failed: " .. tostring(err))
    ClassicLadder(id, "the commodity search errored")
    return
  end
  pending = { id = id, t = time() }
  ns.Print("asked the house for " .. tostring(ns.GetItem(id) or id) .. " — waiting for the commodity rows.")
end

ns.On("AUCTION_ITEM_LIST_UPDATE", function()
  if not ladderItem then return end
  local id = ladderItem
  ladderItem = nil
  local n = GetNumAuctionItems("list") or 0
  local rungs, order = {}, {}
  for i = 1, n do
    local name, _, count, _, _, _, _, _, buyout = GetAuctionItemInfo("list", i)
    if name and buyout and buyout > 0 and count and count > 0 then
      local unit = buyout / count
      local r = rungs[unit]
      if not r then
        rungs[unit] = { p = unit, q = 0 }
        order[#order + 1] = unit
      end
      rungs[unit].q = rungs[unit].q + count
    end
  end
  table.sort(order)
  if #order == 0 then
    ns.Print("classic path (QueryAuctionItems/GetAuctionItemInfo) returned no auctions for " .. id .. ".")
    return
  end
  local list = {}
  for i = 1, math.min(#order, Sc.LADDER_ROWS) do list[i] = rungs[order[i]] end
  PrintRungs(id, "classic path (QueryAuctionItems/GetAuctionItemInfo)", list, n .. " auction(s)", nil, #order - #list)
end)

-- A commodity answer for the item we asked about; other items' events are ignored.
local function CommodityHeard(itemID)
  local p = pending
  if not p or (type(itemID) == "number" and itemID ~= p.id) then return end
  if CommodityDone(p.id) then pending = nil end
end

ns.On("COMMODITY_SEARCH_RESULTS_ADDED", CommodityHeard)
ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", CommodityHeard)

function Sc.Tick()
  local p = pending
  if p and time() - p.t >= Sc.LADDER_WAIT then
    pending = nil
    if not CommodityDone(p.id) then
      ns.Print(string.format("no commodity rows for item %d after %ds — nothing listed, or the house does not sell it as a commodity.", p.id, Sc.LADDER_WAIT))
      ClassicLadder(p.id, "the commodity answer was empty")
    end
  end
  local st = Sc.state
  if not st or st.done then return end
  if st.own and Q.gen ~= st.gen then AbortOwn(); return end
  -- Silence ends an OWN scan (it has a driver and a page it is waiting for), but it must not end
  -- a passive capture: the 3 s timeout used to save a record, print a line and rebuild the deal
  -- list on every pause in manual browsing. A capture the player did not start writes nothing
  -- while the house is open — it is saved once, silently, when the house closes.
  if st.own and time() - st.last >= Sc.QUIET then
    Finish("partial")
  end
end

ns.Slash("ladder", function(rest)
  local id = tonumber(string.match(rest or "", "^(%d+)"))
  if not id then
    ns.Print("usage: /pp ladder <itemID>   (find an id with /pp find <name>)")
    return
  end
  if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
    ns.Print("open an auction house first.")
    return
  end
  if not ns.GetItem(id) then
    ns.Print("client does not know item " .. id .. " yet.")
    return
  end
  local stack = MaxStack(id)
  if Sc.CommodityAvailable() and (stack == nil or stack > 1) then
    -- always ask: the client's rows may be from an older query, and a ladder printed without a
    -- request could be stale. Rows already held are what the wait below falls back to.
    if type(AH.SendSearchQuery) == "function" then
      CommodityStart(id)
    elseif CommodityDone(id) then
      return
    else
      ClassicLadder(id, "this client can neither start a commodity search nor hold its rows")
    end
    return
  end
  ClassicLadder(id, "this item does not stack, so it has no commodity answer")
end, "price ladder for one item — commodity rows where the client has them, classic per-auction query otherwise")
