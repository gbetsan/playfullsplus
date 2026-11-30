-- Compare: the same item on every house we have a scan for. This is the trade the addon
-- could always see and never showed: buy on the cheap house, sell on the dear one, and pay
-- the right cut on each leg — but only between houses a character can actually trade between.

local _, ns = ... -- Lua 5.1 as the client runs it: no goto, no //, no table.unpack

local C = {}
ns.Compare = C

-- Every market that has this item -> { key, label, price, qty, auct, t }. This lists every
-- house on purpose: /pp compare is a lookup, and seeing the other faction's price is useful.
-- Pairing is what gets filtered, in C.Tradeable below.
function C.Houses(id)
  local out = {}
  for _, key in ipairs(ns.Store.Markets()) do
    local p, t, q, n = ns.Store.Price(key, id)
    if p then
      out[#out + 1] = { key = key, label = ns.Market.Label(key), price = p, qty = q or 0, auct = n or 0, t = t }
    end
  end
  table.sort(out, function(a, b)
    if a.price == b.price then return a.key < b.key end
    return a.price < b.price
  end)
  return out
end

-- ---------------------------------------------------------------- tradeable houses
-- A market key is "<region>/<ruleset>/<side>". Goods never cross a region or a realm, so two
-- keys can only be a trade if they share the first two fields. Within one realm the player can
-- sell on their own faction's house and on Blackwater; the other faction's house is reachable
-- only through Blackwater with two listings, two 15% cuts and an alt, which is not one flip.
-- Cross-faction pairs are therefore excluded, not half-priced.

local function Prefix(key)
  local region, ruleset = string.match(key or "", "^([^/]+)/([^/]+)/")
  if region and ruleset then return region .. "/" .. ruleset end
  return key or ""
end

local function SideOf(key)
  return string.match(key or "", "/([^/]+)$") or key or ""
end
C.Side = SideOf

C.NEUTRAL = "neutral"

-- Can goods go from house `a` to house `b`? Same region and ruleset, and each side is either
-- the player's own faction house or the neutral one. Returns ok, and a short reason when not.
-- `faction` is passed in so a caller pricing many ids resolves the player's faction once.
local function CanTrade(a, b, faction)
  if a == b then return false, "the same house" end
  if Prefix(a) ~= Prefix(b) then return false, "another realm" end
  if faction ~= "horde" and faction ~= "alliance" then
    return false, "the player's faction is unknown"
  end
  local sa, sb = SideOf(a), SideOf(b)
  if sa ~= C.NEUTRAL and sa ~= faction then return false, "another faction's house" end
  if sb ~= C.NEUTRAL and sb ~= faction then return false, "another faction's house" end
  if sa == sb then return false, "the same side of one house" end
  return true
end
C.CanTrade = CanTrade

function C.Tradeable(a, b)
  return CanTrade(a, b, ns.Market.Faction())
end

-- Is this one house a place the player can trade at all (own faction, or Blackwater)?
function C.Reachable(key)
  local s = SideOf(key)
  if s == C.NEUTRAL then return true end
  return s == ns.Market.Faction()
end

-- The listing assumption every sell-leg deposit is priced at, in one place: Deals reads the
-- same two values, so its mirrored pair maths and this function cannot drift apart.
C.DEFAULT_QTY = 1
C.DEFAULT_HOURS = 24

-- Best pair: cheapest to buy, dearest net proceeds. Deposit is subtracted once, on the sell
-- leg, because that is where it is risked. The deposit is a share of the stack's vendor value
-- by auction length, not a flat fee: a 48h Blackwater listing risks 300% of vendor value, so
-- pricing every sell leg at 24h understates the risk threefold. Hence opts.
--
--   opts.qty    units listed at once (default C.DEFAULT_QTY) — the deposit covers the stack
--   opts.hours  auction length, one Fees prices (default C.DEFAULT_HOURS: 12, 24 or 48)
--
-- Returns the pair, plus `deposit` (the whole stack's, nil when the vendor price is unknown),
-- and the `qty`/`hours` it was priced for. `profit` stays per unit and carries only the
-- deposit's per-unit share — the same arithmetic as Fees.Breakdown — so the risk of a stack
-- is `deposit`, while `profit` remains comparable between one unit and ten.
function C.Best(id, opts)
  opts = opts or {}
  local qty = math.max(1, tonumber(opts.qty) or C.DEFAULT_QTY)
  local hours = ns.Fees.Priced(opts.hours == nil and C.DEFAULT_HOURS or opts.hours)
  if not hours then
    error("Compare.Best: " .. tostring(opts.hours) .. " is not an auction length Fees prices (12, 24 or 48)", 2)
  end
  local houses = C.Houses(id)
  if #houses < 2 then return nil, houses end
  -- Every tradeable ordered pair, not "cheapest here, dearest there": the cheapest house may be
  -- one the goods cannot leave (the other faction), and then the best real pair starts from a
  -- dearer one. Houses are price-then-key sorted, so the first maximum is the cheapest buy.
  local faction = ns.Market.Faction()
  local best, bestBuy, bestSell, bestDep
  for i = 1, #houses do
    local b = houses[i]
    for j = 1, #houses do
      if i ~= j and CanTrade(b.key, houses[j].key, faction) then
        local h = houses[j]
        local side = SideOf(h.key)
        local netSell = h.price * (1 - ns.Fees.Cut(side))
        local dep = ns.Fees.Deposit(side, id, h.price, qty, hours)
        local profit = netSell - b.price - (dep or 0) / qty
        if best == nil or profit > best then
          best, bestBuy, bestSell, bestDep = profit, b, h, dep
        end
      end
    end
  end
  if not bestBuy then return nil, houses end
  return {
    id = id,
    buy = bestBuy,
    sell = bestSell,
    profit = best,
    margin = (best / math.max(1, bestBuy.price)) * 100,
    stale = math.max(time() - (bestBuy.t or 0), time() - (bestSell.t or 0)),
    deposit = bestDep,
    qty = qty,
    hours = hours,
  }, houses
end

-- The scan a house's ids are taken from: its newest whole scan (a partial only knows the items
-- its query returned), else its newest scan at all.
local function Source(key)
  local scans = ns.Store.Market(key).scans
  for i = #scans, 1, -1 do
    if scans[i].whole then return scans[i] end
  end
  return scans[#scans]
end

-- Every item on two or more tradeable markets, ranked by profit per unit. Capped so a big pair
-- of scans does not build a table of ninety thousand rows every redraw.
function C.Spreads(limit)
  limit = limit or 40
  local markets = ns.Store.Markets()
  if #markets < 2 then return {} end
  local seen, rows = {}, {}
  -- iterate the smallest book first
  local smallest = 1
  for i = 2, #markets do
    local a, b = Source(markets[i]), Source(markets[smallest])
    local ca = a and a.items or 0
    local cb = b and b.items or 0
    if ca < cb then smallest = i end
  end
  local last = Source(markets[smallest])
  if not last then return {} end
  local count = 0
  ns.Store.Each(last.s, function(id, p, q, n)
    if seen[id] then return end
    seen[id] = true
    if count >= 40000 then return end
    count = count + 1
    local best = C.Best(id)
    if best and best.profit > 0 then
      rows[#rows + 1] = best
    end
  end)
  table.sort(rows, function(a, b) return a.profit > b.profit end)
  local out = {}
  for i = 1, math.min(limit, #rows) do out[i] = rows[i] end
  return out, count
end

local function Report(id)
  local best, houses = C.Best(id)
  ns.Print(ns.Link(id) .. " — " .. #houses .. " house(s) with a price")
  for _, h in ipairs(houses) do
    local note = C.Reachable(h.key) and "" or "  — another faction's house: cannot buy or sell there"
    ns.Print(string.format("  %-22s %10s  %5.0fh old  %d listed%s", h.label, ns.Money(h.price), (time() - (h.t or 0)) / 3600, h.qty, note))
  end
  if best then
    local cutB = ns.Fees.Cut(SideOf(best.sell.key))
    local depUnit = (best.deposit or 0) / best.qty
    -- profit already has the deposit's per-unit share taken out (Fees.Breakdown does the same),
    -- so the "sells" case adds it back: a sale refunds the deposit, an expiry forfeits it.
    local sold = best.profit + depUnit
    ns.Print(string.format("  buy %s on %s → sell %s on %s", ns.Money(best.buy.price), best.buy.label, ns.Money(best.sell.price), best.sell.label))
    ns.Print(string.format("  if it sells: %s each (%+.0f%%) after the %.0f%% cut — the deposit comes back",
      ns.Money(sold), (sold / math.max(1, best.buy.price)) * 100, cutB * 100))
    if best.deposit then
      ns.Print(string.format("  if it expires: %s deposit lost (%s each, %d listed together), and you still hold the item",
        ns.Money(best.deposit), ns.Money(depUnit), best.qty))
    else
      ns.Print("  if it expires: the deposit is unknown — the client has not cached this item's vendor price")
    end
    if best.stale > 86400 then ns.Print("  warning: one side is over a day old — rescan before acting.") end
  elseif #houses < 2 then
    -- one price is not a pair: say that, rather than describing a journey that was never possible
    ns.Print("  listed on one house only — nothing to compare yet. Scan the other house (Blackwater needs a visit to Booty Bay, Gadgetzan or Everlook).")
  else
    ns.Print("  no tradeable pair: goods cannot travel between the houses that list it (other faction, or another realm).")
    ns.Print("  /pp compare lists every house's price even when a flip between them is impossible.")
  end
end

ns.Slash("compare", function(rest)
  local id = tonumber(string.match(rest or "", "^(%d+)"))
  if not id then
    ns.Print("usage: /pp compare <itemID>")
    return
  end
  Report(id)
end, "one item across every scanned house")

C.Report = Report

ns.Slash("spreads", function(rest)
  local n = tonumber(string.match(rest or "", "^(%d+)")) or 15
  local rows, seen = C.Spreads(n)
  if #rows == 0 then
    ns.Print("no profitable gap between houses you can trade between — scan your own house and Blackwater on one realm.")
    return
  end
  ns.Print(string.format("top %d of %d items seen on more than one house:", #rows, seen or #rows))
  for _, r in ipairs(rows) do
    ns.Print(string.format("  %s  %s → %s  +%s", ns.Link(r.id), ns.Money(r.buy.price), ns.Money(r.sell.price), ns.Money(r.profit)))
  end
end, "cheapest cross-house gaps from your own scans")
