-- Core: namespace, saved variables, events, slash commands, small helpers.
-- Lua 5.1 as WoW runs it: no goto, no table.unpack (use unpack), no integer division.

local addonName, ns = ...

ns.name = addonName
ns.version = "0.3.0"
ns.PREFIX = "|cff66ccffPlayfulls+|r "

-- ------------------------------------------------------------------ client API shims
-- This client (Interface 16001) has no `GetItemInfo` global: the item query lives in
-- `C_Item.GetItemInfo`, with the same 18 returns in the same order (itemStackCount 8th,
-- sellPrice 11th) and the same argument (an ItemInfo, which may be a bare itemID). A build
-- that still has the old global is honoured. One accessor, used by every module, so a
-- missing client function cannot raise in eleven places.
local function ResolveGetItem()
  local c = C_Item
  if type(c) == "table" and type(c.GetItemInfo) == "function" then return c.GetItemInfo end
  local g = rawget(_G, "GetItemInfo")
  if type(g) == "function" then return g end
  return nil
end

local getItem = ResolveGetItem()

-- All the returns of the client's item query, or nil when the client has neither form.
-- Resolved again on a miss: if the addon loaded before the namespace existed, the first
-- call in the client still finds it.
function ns.GetItem(item)
  if getItem == nil then getItem = ResolveGetItem() end
  if getItem == nil then return nil end
  return getItem(item)
end

-- Keep every return of a call, holes included, with the real count: `#` is undefined on a
-- table built from a nil-holed return list.
local function Pack(...)
  return { n = select("#", ...), ... }
end

-- The profession slots this character has, whatever shape GetProfessions() answers in.
-- The documented shape on this client is separate values (prof1, prof2, archaeology,
-- fishing, cooking[, firstAid]) with nil holes; a table-shaped answer is accepted too.
-- Slots are numbers and nil holes are skipped: no slot is ever invented.
function ns.ProfessionSlots()
  local out = {}
  if type(GetProfessions) ~= "function" then return out, 0 end
  local ok, r = pcall(function() return Pack(GetProfessions()) end)
  if not ok or type(r) ~= "table" then return out, 0 end
  local n = r.n or 0
  local seen = {}
  local function take(slot)
    if type(slot) == "number" and not seen[slot] then
      seen[slot] = true
      out[#out + 1] = slot
    end
  end
  for i = 1, n do
    local v = r[i]
    if type(v) == "table" then
      for _, slot in pairs(v) do take(slot) end
    else
      take(v)
    end
  end
  table.sort(out)
  return out, n
end

-- What GetProfessions() actually answered, for /pp probe: the count and one type per return.
-- A sentence, not a number, because a shape nobody has seen yet is exactly what is unknown.
function ns.ProfessionShape()
  if type(GetProfessions) ~= "function" then return "GetProfessions is not a function" end
  local ok, r = pcall(function() return Pack(GetProfessions()) end)
  if not ok then return "GetProfessions raised: " .. tostring(r) end
  local n = (type(r) == "table" and r.n) or 0
  local types = {}
  for i = 1, n do types[#types + 1] = i .. "=" .. type(r[i]) end
  return string.format("select('#')=%d: %s", n, table.concat(types, ", "))
end

local frame = CreateFrame("Frame")
local handlers = {}

function ns.On(event, fn)
  local list = handlers[event]
  if not list then
    list = {}
    handlers[event] = list
    pcall(frame.RegisterEvent, frame, event)
  end
  list[#list + 1] = fn
end

function ns.Fire(event, ...)
  local list = handlers[event]
  if not list then return end
  for i = 1, #list do
    local ok, err = pcall(list[i], ...)
    if not ok then ns.Print("error in " .. tostring(event) .. ": " .. tostring(err)) end
  end
end

frame:SetScript("OnEvent", function(_, event, ...)
  ns.Fire(event, ...)
end)

function ns.Print(text)
  DEFAULT_CHAT_FRAME:AddMessage(ns.PREFIX .. tostring(text))
end

-- ------------------------------------------------------------------ saved variables
local DEFAULTS = {
  v = 1,
  hist = {},          -- [marketKey] = { cur = {[day]=packed}, last = {...}, prev = {...}, moves = {...} }
  opts = { keepDays = 30, probe = nil },
}

local function CopyDefaults(src, dst)
  for k, v in pairs(src) do
    if type(v) == "table" then
      if type(dst[k]) ~= "table" then dst[k] = {} end
      CopyDefaults(v, dst[k])
    elseif dst[k] == nil then
      dst[k] = v
    end
  end
end

ns.db = nil

ns.On("ADDON_LOADED", function(name)
  if name ~= addonName then return end
  if type(PlayfullsPlusDB) ~= "table" then PlayfullsPlusDB = {} end
  -- a saved file from a different shape fails loudly instead of mispricing silently
  if PlayfullsPlusDB.v ~= nil and PlayfullsPlusDB.v ~= DEFAULTS.v then
    ns.Print("saved data is version " .. tostring(PlayfullsPlusDB.v) .. ", this build expects " .. DEFAULTS.v .. " — starting a fresh table, old one kept as PlayfullsPlusDB_old")
    PlayfullsPlusDB_old = PlayfullsPlusDB
    PlayfullsPlusDB = {}
  end
  CopyDefaults(DEFAULTS, PlayfullsPlusDB)
  ns.db = PlayfullsPlusDB
  ns.Print("loaded — /pp for commands")
end)

-- ------------------------------------------------------------------ helpers
function ns.Money(c)
  c = math.floor(tonumber(c) or 0)
  local neg = c < 0
  if neg then c = -c end
  local g = math.floor(c / 10000)
  local s = math.floor((c % 10000) / 100)
  local p = c % 100
  local out
  if g > 0 then
    out = g .. "g " .. s .. "s " .. p .. "c"
  elseif s > 0 then
    out = s .. "s " .. p .. "c"
  else
    out = p .. "c"
  end
  if neg then return "-" .. out end
  return out
end

function ns.Short(c)
  c = tonumber(c) or 0
  if c >= 10000 then return string.format("%.1fg", c / 10000) end
  if c >= 100 then return string.format("%ds", math.floor(c / 100)) end
  return c .. "c"
end

function ns.Clock(t)
  if type(t) ~= "number" or t <= 0 then return "never" end
  local age = time() - t
  if age < 90 then return math.floor(age) .. "s ago" end
  if age < 5400 then return math.floor(age / 60) .. "m ago" end
  if age < 172800 then return math.floor(age / 3600) .. "h ago" end
  return math.floor(age / 86400) .. "d ago"
end

-- Class colour for an item link, falls back to quality colour.
function ns.ItemName(id)
  local name = ns.GetItem(id)
  return name or ("item " .. tostring(id))
end

function ns.Link(id)
  local name, _, rarity = ns.GetItem(id)
  if not name then return "|cff9d9d9ditem " .. tostring(id) .. "|r" end
  local colors = { "9d9d9d", "ffffff", "1eff00", "0070dd", "a335ee", "ff8000" }
  local c = colors[(rarity or 1) + 1] or "ffffff"
  return "|cff" .. c .. "[" .. name .. "]|r"
end

-- ------------------------------------------------------------------ slash
local words = {}

function ns.Slash(word, fn, help)
  words[word] = { fn = fn, help = help }
end

local function Help()
  ns.Print("commands —")
  local keys = {}
  for k in pairs(words) do keys[#keys + 1] = k end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local h = words[k].help
    if h then ns.Print("  /pp " .. k .. " — " .. h) end
  end
end

SLASH_PLAYFULLSPLUS1 = "/pp"
SLASH_PLAYFULLSPLUS2 = "/playfullsplus"
SlashCmdList["PLAYFULLSPLUS"] = function(msg)
  local word, rest = string.match(msg or "", "^(%S*)%s*(.-)$")
  word = string.lower(word or "")
  if word == "" then
    if ns.UI then ns.UI.Toggle() else Help() end
    return
  end
  local w = words[word]
  if w then
    local ok, err = pcall(w.fn, rest)
    if not ok then ns.Print("error: " .. tostring(err)) end
  else
    Help()
  end
end

ns.Slash("help", function() Help() end, "this list")
