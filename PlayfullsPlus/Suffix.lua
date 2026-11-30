-- Suffix: random-suffix listings kept apart from the plain item.
-- "of the Eagle" is a different good from the plain chest: the suffix carries the stats, and
-- the two are listed side by side at wildly different prices. The modern browse answer gives
-- each suffix its own row, so the split already exists in a scan — this reads it back.
--
-- A scan now records the CLIENT'S OWN name for every suffix row it saw
-- (C_AuctionHouse.GetItemKeyInfo(itemKey).itemName, in the reference), and that name is what is
-- printed. S.NAMES below is only a fallback for a row whose name the client would not give: it is
-- an unsourced table of 78 contiguous ids from 14300 whose labels do not come from this client,
-- so anything printed from it is explicitly marked "(unverified label)" — see prs/fix-truth.md.

local _, ns = ...

local S = {}
ns.Suffix = S

-- Fallback labels only. NOT authoritative: the ids are contiguous, the names are not verified
-- against this client, and an id missing here prints as "suffix #id", which is still enough to
-- see that it trades apart from the plain item.
S.NAMES = {
  [14300] = "of the Eagle",
  [14301] = "of the Bear",
  [14302] = "of the Boar",
  [14303] = "of the Whale",
  [14304] = "of the Monkey",
  [14305] = "of the Falcon",
  [14306] = "of the Wolf",
  [14307] = "of the Tiger",
  [14308] = "of the Gorilla",
  [14309] = "of the Owl",
  [14310] = "of the Fox",
  [14311] = "of the Bandit",
  [14312] = "of the Prophet",
  [14313] = "of the Soldier",
  [14314] = "of the Vision",
  [14315] = "of the Sage",
  [14316] = "of the Spirit",
  [14317] = "of the Champion",
  [14318] = "of the Stamina",
  [14319] = "of the Power",
  [14320] = "of the Strength",
  [14321] = "of the Intellect",
  [14322] = "of the Agility",
  [14323] = "of the Arcane",
  [14324] = "of the Warding",
  [14325] = "of the Regeneration",
  [14326] = "of the Beast",
  [14327] = "of the Elements",
  [14328] = "of the Nightmare",
  [14329] = "of the Sun",
  [14330] = "of the Moon",
  [14331] = "of the Shadows",
  [14332] = "of the Light",
  [14333] = "of the Shield",
  [14334] = "of the Blade",
  [14335] = "of the Hammer",
  [14336] = "of the Mountain",
  [14337] = "of the Wild",
  [14338] = "of the Sea",
  [14339] = "of the Sky",
  [14340] = "of the Flame",
  [14341] = "of the Frost",
  [14342] = "of the Earth",
  [14343] = "of the Compass",
  [14344] = "of the Scales",
  [14345] = "of the Tides",
  [14346] = "of the Depths",
  [14347] = "of the Hunt",
  [14348] = "of the Beast Slayer",
  [14349] = "of the Magi",
  [14350] = "of the Foreseer",
  [14351] = "of the Elder",
  [14352] = "of the Chief",
  [14353] = "of the Warlord",
  [14354] = "of the General",
  [14355] = "of the Knight",
  [14356] = "of the Rogue",
  [14357] = "of the Assassin",
  [14358] = "of the Arcane Wrath",
  [14359] = "of the Fire Wrath",
  [14360] = "of the Ice Wrath",
  [14361] = "of the Shadow Wrath",
  [14362] = "of the Nature Wrath",
  [14363] = "of the Holy Wrath",
  [14364] = "of the Healing",
  [14365] = "of the Restoration",
  [14366] = "of the Nimbleness",
  [14367] = "of the Quickness",
  [14368] = "of the Swiftness",
  [14369] = "of the Bear's Strength",
  [14370] = "of the Hawk",
  [14371] = "of the Panther",
  [14372] = "of the Grove",
  [14373] = "of the Spirit's Power",
  [14374] = "of the Marksman",
  [14375] = "of the Invoker",
  [14376] = "of the Battle",
  [14377] = "of the War",
}

-- The fallback label, kept for compatibility. Prefer S.Label(scan, id, sfx), which prints the
-- client's own name when the scan recorded one.
function S.Name(sfx)
  return S.NAMES[sfx] or ("suffix " .. tostring(sfx))
end

-- The client's name for one suffix row, asked live through GetItemKeyInfo. nil when the call is
-- absent, errors, or has no name for the key.
function S.KeyName(id, sfx)
  local AH = C_AuctionHouse
  if type(AH) ~= "table" or type(AH.GetItemKeyInfo) ~= "function" then return nil end
  local key
  if type(AH.MakeItemKey) == "function" then
    local ok, made = pcall(AH.MakeItemKey, id, 0, sfx, 0)
    if ok and type(made) == "table" then key = made end
  end
  if type(key) ~= "table" then
    key = { itemID = id, itemLevel = 0, itemSuffix = sfx, battlePetSpeciesID = 0 }
  end
  local ok, info = pcall(AH.GetItemKeyInfo, key)
  local name = ok and type(info) == "table" and info.itemName or nil
  if type(name) == "string" and name ~= "" then return name end
  return nil
end

-- What to print for one suffix row: the name the scan recorded from the client, else the client's
-- answer now, else the fallback table MARKED as unverified, else "suffix #id".
function S.Label(scan, id, sfx)
  local recorded = scan and scan.nm and scan.nm[id .. ":" .. sfx]
  if type(recorded) == "string" and recorded ~= "" then return recorded end
  local live = S.KeyName(id, sfx)
  if live then return live end
  local fallback = S.NAMES[sfx]
  if fallback then return fallback .. " (unverified label)" end
  return "suffix #" .. tostring(sfx)
end

-- The newest scan on this market that carries suffix rows: a later passive capture of materials
-- must not hide the armour scan that actually has them.
local function Newest(key)
  local scans = ns.Store.Market(key).scans
  for i = #scans, 1, -1 do
    if scans[i].x then return scans[i] end
  end
  return scans[#scans]
end

-- Items in this market's newest scan that carry suffix rows -> { {id=, rows=, spread=}, ... }
function S.Items(key)
  key = key or ns.Market.Key()
  local last = Newest(key)
  if not last or not last.x then return {} end
  local seen, out = {}, {}
  ns.Store.EachX(last.x, function(id)
    if seen[id] then return end
    seen[id] = true
    local rows = ns.Store.Suffixes(last.x, id)
    if #rows >= 2 then
      out[#out + 1] = { id = id, rows = rows, spread = rows[#rows].p - rows[1].p }
    end
  end)
  table.sort(out, function(a, b) return a.spread > b.spread end)
  return out
end

-- The plain item's own price, and each suffix against it.
function S.Report(id)
  local key = ns.Market.Key()
  local scan = Newest(key)
  local rows = scan and scan.x and ns.Store.Suffixes(scan.x, id) or {}
  local plain = ns.Store.Price(key, id)
  ns.Print(ns.Link(id) .. " — suffix rows from the scan of " .. (scan and ns.Clock(scan.t) or "never"))
  if plain then
    ns.Print(string.format("  plain (suffix 0 only, from the house's own scan): %s", ns.Money(plain)))
  else
    ns.Print("  plain: no suffix-0 listing on this house — a random-suffix item is its own good, so there may be nothing plain to compare with")
  end
  if #rows == 0 then
    ns.Print("  no suffix rows in this scan (the suffix market is mostly armour and weapons, not materials).")
    return
  end
  for _, r in ipairs(rows) do
    local vs = plain and plain > 0 and ((r.p / plain) - 1) * 100 or nil
    ns.Print(string.format("  %-26s %8s  %3d listed%s", S.Label(scan, id, r.sfx), ns.Money(r.p), r.q,
      vs and string.format("  (%+.0f%% vs plain)", vs) or ""))
  end
end

ns.Slash("suffix", function(rest)
  local id = tonumber(string.match(rest or "", "^(%d+)"))
  if id then
    S.Report(id)
    return
  end
  local list = S.Items()
  if #list == 0 then
    ns.Print("no suffix rows in the newest scan on " .. ns.Market.Label() .. ". Run /pp scan at the auction house.")
    return
  end
  local scan = Newest(ns.Market.Key())
  ns.Print("suffix spreads in the newest scan with suffix rows (widest first):")
  for i = 1, math.min(#list, 10) do
    local e = list[i]
    local first, lastRow = e.rows[1], e.rows[#e.rows]
    ns.Print(string.format("  %s  %s (%s) → %s (%s)  %s",
      ns.Link(e.id), ns.Money(first.p), S.Label(scan, e.id, first.sfx), ns.Money(lastRow.p), S.Label(scan, e.id, lastRow.sfx), ns.Money(e.spread)))
  end
end, "suffix vs plain prices: /pp suffix or /pp suffix <itemID>")
