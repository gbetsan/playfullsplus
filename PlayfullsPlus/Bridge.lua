-- Bridge: read Playfulls' saved history, read-only.
--
-- Playfulls keeps one string per day per market: ";<itemID>,<price>,<qty>" in base 36, newest whole
-- scan in .last.s, suffix rows in .last.x (see its History.lua header for the full shape). That
-- history is 30 days deep where ours is six scans, so our fee and tradeability maths can lean on it
-- without a second scan.
--
-- This module NEVER writes to PlayfullsDB and never calls into the Playfulls addon: its module table
-- is private and has no public API, so the saved variable is the only contract between us. If
-- Playfulls is absent, or its shape is not what we expect, every function here answers nil and the
-- rest of the addon behaves exactly as it does without it.
--
-- Licence note: reading the player's own saved variables is interoperability, not reuse. No code,
-- text or asset from Playfulls is copied here.

local _, ns = ...

local B = {}
ns.Bridge = B

B.ADDON = "Playfulls"

local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"
local sub, find, match, floor = string.sub, string.find, string.match, math.floor

-- base 36, the same encoding Playfulls writes; long numbers are two parts because tonumber(s, 36)
-- stops at 2^32 on the client.
local function B36(n)
  n = floor(n)
  if n <= 0 then return "0" end
  local s = ""
  while n > 0 do
    local d = n % 36
    s = sub(DIGITS, d + 1, d + 1) .. s
    n = (n - d) / 36
  end
  return s
end

local function Num(s)
  if type(s) ~= "string" or s == "" then return nil end
  local n = #s
  if n <= 6 then return tonumber(s, 36) end
  local hi, lo = tonumber(sub(s, 1, n - 6), 36), tonumber(sub(s, n - 5), 36)
  if not hi or not lo then return nil end
  return hi * 2176782336 + lo
end

local function Needle(id)
  return ";" .. B36(id) .. ","
end

-- The saved variable, if this client has one and it looks like the shape we know.
function B.DB()
  local db = rawget(_G, "PlayfullsDB")
  if type(db) ~= "table" then return nil end
  if type(db.hist) ~= "table" then return nil end
  return db
end

function B.Has()
  return B.DB() ~= nil
end

-- One market's record, only when it has the two fields we read.
local function Market(key)
  local db = B.DB()
  if not db or type(key) ~= "string" then return nil end
  local mk = db.hist[key]
  if type(mk) ~= "table" then return nil end
  if type(mk.d) ~= "table" and type(mk.last) ~= "table" then return nil end
  return mk
end

-- Which Playfulls market this addon's own key means. Exact key first; then the same region and
-- side with any ruleset, because a client that cannot answer the ruleset question gives us
-- "US/?/alliance" while Playfulls (loaded first) may have resolved it. "?" matches anything.
local function Resolve(key)
  if type(key) == "string" then return key end
  local k = ns.Market.Key()
  if Market(k) then return k end
  local region, ruleset, side = string.match(k, "^([^/]+)/([^/]+)/([^/]+)$")
  if not region then return k end
  local function fit(have, want) return want == "?" or have == want end
  for _, other in ipairs(B.Markets()) do
    local r2, _, s2 = string.match(other, "^([^/]+)/([^/]+)/([^/]+)$")
    if r2 and fit(r2, region) and fit(s2, side) then
      if ruleset ~= "?" and fit(select(2, string.match(other, "^([^/]+)/([^/]+)/([^/]+)$")), ruleset) then return other end
    end
  end
  for _, other in ipairs(B.Markets()) do
    local r2, _, s2 = string.match(other, "^([^/]+)/([^/]+)/([^/]+)$")
    if r2 and fit(r2, region) and fit(s2, side) then return other end
  end
  return k
end

-- Every market Playfulls has figures for, sorted, as "<region>/<ruleset>/<side>".
function B.Markets()
  local db, out = B.DB(), {}
  if not db then return out end
  for key in pairs(db.hist) do
    if type(key) == "string" and Market(key) then out[#out + 1] = key end
  end
  table.sort(out)
  return out
end

-- The newest whole scan as Playfulls recorded it: time, listings, items, whether it was theirs.
function B.Last(key)
  local mk = Market(key)
  if not mk or type(mk.last) ~= "table" then return nil end
  local l = mk.last
  return { t = tonumber(l.t), rows = tonumber(l.rows), items = tonumber(l.items), own = l.own and true or false }
end

-- One item in a day's string: price, quantity. nil when it was not listed that day.
local function InString(s, id)
  if type(s) ~= "string" then return nil end
  local _, stop = find(s, Needle(id), 1, true)
  if not stop then return nil end
  local p, q = match(s, "^(%w+),(%w+)", stop + 1)
  if not p then return nil end
  return Num(p), Num(q)
end

-- Price and quantity from the newest whole scan (this is the current price; a day's string keeps
-- items an earlier scan that day listed and this one did not).
function B.Price(id, key)
  local mk = Market(Resolve(key))
  if not mk or type(mk.last) ~= "table" then return nil end
  local p, q = InString(mk.last.s, id)
  if not p then return nil end
  return p, q, tonumber(mk.last.t)
end

-- Price and quantity from one day's figures, day = floor(time / 86400).
function B.Day(id, day, key)
  local mk = Market(Resolve(key))
  if not mk or type(mk.d) ~= "table" then return nil end
  local p, q = InString(mk.d[day], id)
  if not p then return nil end
  return p, q
end

-- The days it has, newest first.
function B.Days(key, n)
  local mk = Market(Resolve(key))
  local out = {}
  if not mk or type(mk.d) ~= "table" then return out end
  for day in pairs(mk.d) do
    if type(day) == "number" then out[#out + 1] = day end
  end
  table.sort(out, function(a, b) return a > b end)
  while n and #out > n do table.remove(out) end
  return out
end

-- Units that left the book per day, from consecutive days' quantities: only drops count, because a
-- rise is stock being listed and cannot be told from a sale. Two days are the minimum, and a gap of
-- more than three days is not a pair (the book may have emptied and refilled between them).
function B.Sold(id, key, maxDays)
  local days = B.Days(key, maxDays or 14)
  if #days < 2 then return nil, 0 end
  local gone, span, pairs_ = 0, 0, 0
  for i = 1, #days - 1 do
    local newer, older = days[i], days[i + 1]
    if newer - older <= 3 then
      local _, qNew = B.Day(id, newer, key)
      local _, qOld = B.Day(id, older, key)
      if qNew and qOld then
        pairs_ = pairs_ + 1
        span = span + (newer - older)
        if qOld > qNew then gone = gone + (qOld - qNew) end
      end
    end
  end
  if pairs_ == 0 or span == 0 then return nil, 0 end
  return gone / span, pairs_
end

-- Suffix rows from the newest whole scan: price, quantity for one item+suffix id.
function B.SuffixPrice(id, suffix, key)
  local mk = Market(Resolve(key))
  if not mk or type(mk.last) ~= "table" or type(mk.last.x) ~= "string" then return nil end
  local needle = ";" .. B36(id) .. ":" .. B36(suffix) .. ","
  local _, stop = find(mk.last.x, needle, 1, true)
  if not stop then return nil end
  local p, q = match(mk.last.x, "^(%w+),(%w+)", stop + 1)
  if not p then return nil end
  return Num(p), Num(q)
end

-- One line for /pp probe and the Status tab: whether it found Playfulls and what it can see.
function B.Note()
  local db = B.DB()
  if not db then return "Playfulls: not installed, or it has saved no history yet" end
  local marks = B.Markets()
  local key = Resolve(nil)
  local mine = Market(key)
  local days = mine and #B.Days(key) or 0
  local out = string.format("Playfulls: %d market(s), %d day(s) for %s", #marks, days, key)
  if not mine then
    local first = marks[1]
    out = out .. (first and (" (it has " .. first .. ")") or "")
  end
  local l = B.Last(key)
  if l and l.t then out = out .. ", newest scan " .. tostring(ns.Clock and ns.Clock(l.t) or l.t) end
  return out
end

ns.Slash("bridge", function()
  ns.Print(B.Note())
  for _, key in ipairs(B.Markets()) do
    local l = B.Last(key)
    ns.Print(string.format("  %-26s %4d day(s)%s%s", key, #B.Days(key),
      l and l.t and ("  last " .. tostring(ns.Clock and ns.Clock(l.t) or l.t)) or "",
      l and l.items and ("  " .. l.items .. " items") or ""))
  end
end, "what Playfulls' saved history offers this addon")
