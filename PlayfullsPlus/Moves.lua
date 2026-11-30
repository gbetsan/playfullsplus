-- Moves: what changed between two whole scans, and the chat line that says so.
-- The point is the pattern that is easy to miss when looking at a price: a book half gone in
-- an hour, or a floor that jumped, is a sweep or a reset, and both are actionable.

local _, ns = ...

local M = {}
ns.Moves = M

M.PRICE_JUMP = 0.30   -- cheapest up by a third
M.QTY_GONE = 0.50     -- half the book gone
M.MIN_PRICE = 10000   -- 1g: below this, percentages are noise
M.MIN_QTY = 5         -- a three-unit pet leaving is not a move
M.NOTIFY_MAX = 3

-- The last two WHOLE scans: a partial capture between them must not hide the pair.
local function ScanOf(key, back)
  local scans = ns.Store.Wholes(ns.Store.Market(key).scans)
  return scans[#scans - (back or 0)]
end

-- -> list of { id, kind, p1, q1, p2, q2, t }
function M.Between(key)
  local a, b = ScanOf(key, 1), ScanOf(key, 0)
  if not (a and b) then return {} end
  if not (a.t and b.t and b.t > a.t) then return {} end
  local out = {}
  ns.Store.Each(a.s, function(id, p1, q1)
    local p2, q2 = ns.Store.Get(b.s, id)
    if not p2 then
      -- delisted entirely: worth knowing when the book was real
      if q1 and q1 >= M.MIN_QTY then
        out[#out + 1] = { id = id, kind = "gone", p1 = p1, q1 = q1, p2 = nil, q2 = 0, t = b.t }
      end
      return
    end
    if p1 >= M.MIN_PRICE and p2 >= p1 * (1 + M.PRICE_JUMP) then
      out[#out + 1] = { id = id, kind = "jump", p1 = p1, q1 = q1, p2 = p2, q2 = q2, t = b.t }
    elseif q1 >= M.MIN_QTY and (q2 or 0) <= q1 * (1 - M.QTY_GONE) then
      out[#out + 1] = { id = id, kind = "sweep", p1 = p1, q1 = q1, p2 = p2, q2 = q2, t = b.t }
    end
  end)
  table.sort(out, function(x, y)
    return (x.p1 or 0) * (x.q1 or 0) > (y.p1 or 0) * (y.q1 or 0)
  end)
  return out
end

local function Phrase(mv)
  if mv.kind == "jump" then
    return string.format("%s %s → %s (%+.0f%%)", ns.Link(mv.id), ns.Money(mv.p1), ns.Money(mv.p2), ((mv.p2 / mv.p1) - 1) * 100)
  elseif mv.kind == "sweep" then
    return string.format("%s %d listed → %d (book half gone)", ns.Link(mv.id), mv.q1, mv.q2 or 0)
  end
  return string.format("%s delisted (%d were listed)", ns.Link(mv.id), mv.q1)
end

-- The moves between the last two WHOLE scans, announced at most once per pair.
--
-- M.Between is deliberately not run on every save: a partial capture (a search the player did,
-- an own scan cut short) is not a scan, and pairing it with the older whole pair would re-announce
-- moves that are days old as "since the last scan", and duplicate them in the log. So the handler
-- below only runs when the record just written is a whole scan, and it stamps the pair it has
-- announced (by the two scans' t values) so the same pair is never recorded twice.
local function PairStamp(a, b)
  return tostring(a.t) .. ":" .. tostring(b.t)
end

ns.On("PFP_SCAN_SAVED", function(key, mk)
  mk = mk or ns.Store.Market(key)
  local scans = mk.scans or {}
  local b = scans[#scans]
  if not (b and b.whole) then return end       -- a partial save says nothing about moves
  -- and the record just written must BE the newest one: when the store is full of whole scans
  -- Store.Save's trim can drop the capture that triggered this event, leaving an older whole on
  -- top (mk.t is the record just written; b.t is that record's time).
  if (mk.t or 0) ~= (b.t or -1) then return end
  local a = ScanOf(key, 1)
  if not (a and a.t and b.t and b.t > a.t) then return end
  local stamp = PairStamp(a, b)
  if mk.mvPair == stamp then return end        -- this pair was already announced
  local list = M.Between(key)
  mk.mvPair = stamp
  if #list == 0 then return end
  for i = 1, math.min(#list, M.NOTIFY_MAX) do
    ns.Store.AddMove(key, list[i])
  end
  if #list >= 3 and not InCombatLockdown() then
    ns.Print(string.format("%d moves since the last scan on %s:", #list, ns.Market.Label(key)))
    for i = 1, math.min(#list, M.NOTIFY_MAX) do
      ns.Print("  " .. Phrase(list[i]))
    end
  end
end)

ns.Slash("moves", function()
  local key = ns.Market.Key()
  local mk = ns.Store.Market(key)
  local list = mk.moves or {}
  if #list == 0 then
    ns.Print("nothing recorded yet on " .. ns.Market.Label(key) .. " — two whole scans are needed.")
    return
  end
  ns.Print(#list .. " recorded moves on " .. ns.Market.Label(key) .. " (newest last):")
  for i = math.max(1, #list - 9), #list do
    ns.Print("  [" .. ns.Clock(list[i].t) .. "] " .. Phrase(list[i]))
  end
end, "what changed between scans")
