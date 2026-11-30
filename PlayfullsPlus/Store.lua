-- Store: the compact scan records, the previous-scan snapshot that makes sales measurable,
-- and the movement log.
--
-- A packed scan is one string:   v1;<id36>,<price36>,<qty36>,<auctions36>;...
-- Prices are copper per unit, qty is total units listed. The fourth field stays for format
-- stability with saved v1 data but is always 0: the documented browse answer
-- (C_AuctionHouse.BrowseResultInfo) has no auction count, so 0 means "not reported" and no
-- reader may print it as a real count.
-- One scan string per entry, the newest six kept per market: the older pairs give a
-- per-scan sales rate instead of a per-day one, which is what hides refills.
--
-- `rows` is the browse row count (one row per item key), not auctions — the answer carries no
-- auction count. `whole` marks a scan that reached the client's full-result answer; only whole
-- scans seed sales pairs, and only a whole scan is a house's price source (see S.Price).

local _, ns = ...

local S = {}
ns.Store = S

S.KEEP_SCANS = 6
S.KEEP_MOVES = 200
-- Two passive captures closer together than this are one browsing session (see the trim below).
S.PASSIVE_COOLDOWN = 300
-- A whole scan that holds fewer than this share of the previous whole scan's items is not that
-- house's dump: it is a filtered query, or a run cut short. It is stored as a partial.
S.WHOLE_SHARE = 0.5

local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"
local TWO32 = 2176782336 -- 36 ^ 6
local floor, sub, find, match, gmatch, concat = math.floor, string.sub, string.find, string.match, string.gmatch, table.concat

-- tonumber(s, 36) stops at 2^32 on the client: longer numbers are rejoined in two parts.
local function B36(n)
  n = floor(tonumber(n) or 0)
  if n <= 0 then return "0" end
  local out = ""
  while n > 0 do
    local d = n % 36
    out = sub(DIGITS, d + 1, d + 1) .. out
    n = (n - d) / 36
  end
  return out
end
S.B36 = B36

local function Num(s)
  local n = #s
  if n <= 6 then return tonumber(s, 36) or 0 end
  return (tonumber(sub(s, 1, n - 6), 36) or 0) * TWO32 + (tonumber(sub(s, n - 5), 36) or 0)
end
S.Num = Num

function S.Pack(map)
  local ids, n = {}, 0
  for id in pairs(map) do
    n = n + 1
    ids[n] = id
  end
  table.sort(ids)
  local parts, k = { "v1" }, 1
  for i = 1, n do
    local id = ids[i]
    local a = map[id]
    k = k + 1
    parts[k] = ";" .. B36(id) .. "," .. B36(a.p) .. "," .. B36(a.q) .. "," .. B36(a.n or 0)
  end
  return concat(parts)
end

function S.Each(str, fn)
  if type(str) ~= "string" then return end
  for id, p, q, n in gmatch(str, ";(%w+),(%w+),(%w+),(%w+)") do
    fn(Num(id), Num(p), Num(q), Num(n))
  end
end

-- One item out of a packed scan -> price, qty, and the fourth field (always 0 = not reported).
-- Linear scan, but the string is
-- searched with plain find, so a 2,000-item scan costs a few hundred microseconds.
function S.Get(str, id)
  if type(str) ~= "string" then return nil end
  local needle = ";" .. B36(id) .. ","
  local _, stop = find(str, needle, 1, true)
  if not stop then return nil end
  local p, q, n = match(str, "^(%w+),(%w+),(%w+)", stop + 1)
  if not p then return nil end
  return Num(p), Num(q), Num(n)
end

function S.Count(str)
  local n = 0
  for _ in gmatch(str or "", ";%w+,%w+,%w+,%w+") do n = n + 1 end
  return n
end

-- ---------------------------------------------------------------- suffix rows
-- "x1;<id36>:<suffix36>,<price36>,<qty36>;..." — the random-suffix listings kept apart
-- from the plain item, because "of the Eagle" is a different good with a different price.

function S.PackX(sx)
  local ids, n = {}, 0
  for id in pairs(sx or {}) do
    n = n + 1
    ids[n] = id
  end
  if n == 0 then return nil end
  table.sort(ids)
  local parts, k = { "x1" }, 1
  for i = 1, n do
    local id = ids[i]
    local by, sfxs = sx[id], {}
    for sfx in pairs(by) do sfxs[#sfxs + 1] = sfx end
    table.sort(sfxs)
    for j = 1, #sfxs do
      local a = by[sfxs[j]]
      k = k + 1
      parts[k] = ";" .. B36(id) .. ":" .. B36(sfxs[j]) .. "," .. B36(a.p) .. "," .. B36(a.q)
    end
  end
  return concat(parts)
end

function S.EachX(str, fn)
  if type(str) ~= "string" then return end
  for id, sfx, p, q in gmatch(str, ";(%w+):(%w+),(%w+),(%w+)") do
    fn(Num(id), Num(sfx), Num(p), Num(q))
  end
end

-- One item's suffix rows -> { {sfx=, p=, q=}, ... } sorted cheapest first.
function S.Suffixes(str, id)
  local out, needle = {}, ";" .. B36(id) .. ":"
  local pos = 1
  while true do
    local start, stop = find(str or "", needle, pos, true)
    if not start then break end
    local sfx, p, q = match(str, "^(%w+),(%w+),(%w+)", stop + 1)
    if sfx then out[#out + 1] = { sfx = Num(sfx), p = Num(p), q = Num(q) } end
    pos = stop + 1
  end
  table.sort(out, function(a, b) return a.p < b.p end)
  return out
end

local function Market(key)
  local h = ns.db.hist
  local mk = h[key]
  if not mk then
    mk = { scans = {}, moves = {} }
    h[key] = mk
  end
  if type(mk.scans) ~= "table" then mk.scans = {} end
  if type(mk.moves) ~= "table" then mk.moves = {} end
  return mk
end

function S.Market(key)
  return Market(key or ns.Market.Key())
end

-- Record one scan. map = { [itemID] = { p = min price, q = total units, n = 0 = not reported } }
-- Returns items, whether it was stored as a whole scan, and (when a whole scan was refused for
-- being too small) the previous whole scan's item count.
function S.Save(key, map, when, rows, own, whole, sx, names)
  local mk = Market(key)
  local scans = mk.scans
  local packed = S.Pack(map)
  local items = S.Count(packed)

  whole = whole and true or false
  local prevItems
  if whole then
    local prev
    for i = #scans, 1, -1 do
      if scans[i].whole then prev = scans[i]; break end
    end
    if prev and (prev.items or 0) > 0 and items < prev.items * S.WHOLE_SHARE then
      whole, prevItems = false, prev.items
    end
  end

  -- a scan that stopped early still counts for today's price, but never seeds the sales pairs
  scans[#scans + 1] = {
    t = when, s = packed, x = S.PackX(sx), nm = names, rows = rows or 0, items = items,
    own = own and true or false, whole = whole,
  }
  -- A passive capture taken within the cooldown of the previous one, covering at least as many
  -- browse rows, is the same browse seen deeper (a player paging through results and closing the
  -- house between pages). It replaces that record instead of spending a slot on a near-duplicate;
  -- a narrower capture (a different search) is a different price book and is kept.
  local prev = scans[#scans - 1]
  if not own and prev and not prev.whole and not prev.own
     and (when or 0) - (prev.t or 0) <= S.PASSIVE_COOLDOWN
     and (rows or 0) >= (prev.rows or 0) then
    table.remove(scans, #scans - 1)
  end

  while #scans > S.KEEP_SCANS do
    -- drop the oldest partial first: a capture worth less than a whole dump must not push one
    -- of the six whole-scan slots out
    local drop = 1
    for i = 1, #scans do
      if not scans[i].whole then drop = i; break end
    end
    table.remove(scans, drop)
  end

  mk.t = when
  mk.items = items
  mk.rows = rows or 0
  ns.Fire("PFP_SCAN_SAVED", key, mk)
  return items, whole, prevItems
end

function S.Last(key)
  local mk = Market(key)
  local scans = mk.scans
  return scans[#scans]
end

function S.Previous(key)
  local mk = Market(key)
  local scans = mk.scans
  return scans[#scans - 1]
end

-- Units that left the book per day, measured scan to scan: max(0, qty before - qty now) / days.
-- Median over the pairs, so one refill between two scans cannot wreck the figure. Only whole
-- scans take part — and consecutive WHOLES are paired, so a partial capture that landed between
-- them (an own scan cut short, or someone else's search) cannot hide a real pair.
local function Wholes(scans)
  local out = {}
  for i = 1, #scans do
    if scans[i].whole then out[#out + 1] = scans[i] end
  end
  return out
end
S.Wholes = Wholes

function S.SalesPerDay(key, id)
  local mk = Market(key)
  local scans = Wholes(mk.scans)
  local rates = {}
  for i = #scans, 2, -1 do
    local a, b = scans[i], scans[i - 1]
    if a.t and b.t and a.t > b.t then
      local dt = (a.t - b.t) / 86400
      if dt >= 0.02 and dt <= 7 then
        local _, q1 = S.Get(b.s, id)
        local _, q2 = S.Get(a.s, id)
        if q1 then
          rates[#rates + 1] = math.max(0, q1 - (q2 or 0)) / dt
        end
      end
    end
  end
  local n = #rates
  if n == 0 then return nil end
  table.sort(rates)
  if n % 2 == 1 then return rates[(n + 1) / 2] end
  return (rates[n / 2] + rates[n / 2 + 1]) / 2
end

-- Price of an item on a market -> copper, scan time, listed qty.
-- The newest WHOLE scan is the house's price source. A newer partial — an own scan cut short,
-- or a browse someone else started — is trusted only for the items it actually contains: its
-- prices are real, but its absence of everything else says nothing. An older scan than the
-- newest whole one is never consulted, because an item missing from the newest whole scan is
-- simply not listed.
function S.Price(key, id)
  local scans = Market(key).scans
  local newestWhole = 0
  for i = #scans, 1, -1 do
    if scans[i].whole then newestWhole = i; break end
  end
  for i = #scans, 1, -1 do
    if i < newestWhole then break end
    local s = scans[i]
    if s.whole or i > newestWhole then
      local p, q, n = S.Get(s.s, id)
      if p then return p, s.t, q, n end
    end
  end
  return nil
end

function S.AddMove(key, mv)
  local mk = Market(key)
  mk.moves[#mk.moves + 1] = mv
  while #mk.moves > S.KEEP_MOVES do table.remove(mk.moves, 1) end
end

function S.Markets()
  local out = {}
  for key in pairs(ns.db.hist) do out[#out + 1] = key end
  table.sort(out)
  return out
end

function S.Summary(key)
  local mk = Market(key)
  local last = S.Last(key)
  if not last then return "no scans" end
  return string.format("%d scans, %d items, last %s (%d browse rows)", #mk.scans, last.items or 0, ns.Clock(last.t), last.rows or 0)
end

local function Prune()
  local keep = (ns.db.opts and ns.db.opts.keepDays) or 30
  local cut = time() - keep * 86400
  local h = ns.db.hist
  for key, mk in pairs(h) do
    local scans, kept = mk.scans or {}, {}
    for i = 1, #scans do
      if (scans[i].t or 0) >= cut then kept[#kept + 1] = scans[i] end
    end
    mk.scans = kept
    if #kept == 0 and #(mk.moves or {}) == 0 then h[key] = nil end
  end
end

ns.On("PLAYER_LOGOUT", Prune)
ns.On("PLAYER_LOGIN", Prune)
