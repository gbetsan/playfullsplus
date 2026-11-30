-- Market: which auction house a scan belongs to. Keys are "<region>/<ruleset>/<side>",
-- the same shape the trackers use, so a price can never leak between houses.

local _, ns = ...

local M = {}
ns.Market = M

local function Try(fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, v = pcall(fn, ...)
  if ok then return v end
  return nil
end

function M.Region()
  local name = Try(GetCurrentRegionName)
  if type(name) == "string" and name ~= "" then return name end
  local id = Try(GetCurrentRegion)
  if type(id) == "number" and id > 0 then return "r" .. id end
  return "?"
end

local function RuleOn(name)
  local E = Enum and Enum.GameRule
  if not (E and E[name] and C_GameRules and C_GameRules.IsGameRuleActive) then return nil end
  local ok, on = pcall(C_GameRules.IsGameRuleActive, E[name])
  if ok then return on end
  return nil
end

function M.Ruleset()
  if Try(RegionalUniqueNamesEnabled) then
    local pvp, rp, hc = RuleOn("PvPRuleset"), RuleOn("RPRuleset"), RuleOn("HardcoreRuleset")
    if pvp == true and rp == true then return "RPPvP" end
    if pvp == true then return "PvP" end
    if rp == true then return "RP" end
    if hc == true then return "HC" end
    if pvp == false and rp == false and hc == false then return "PvE" end
    return "?"
  end
  return Try(GetNormalizedRealmName) or Try(GetRealmName) or "?"
end

function M.Faction()
  local f = Try(UnitFactionGroup, "player")
  if f == "Horde" or f == "Alliance" then return string.lower(f) end
  return "?"
end

-- The neutral (Blackwater) house stands in three zones; anywhere else is the player's own faction house.
-- Overridable, because a client build may add locations: /pp house neutral
local NEUTRAL_ZONES = {
  ["Stranglethorn Vale"] = true,
  ["Tanaris"] = true,
  ["Winterspring"] = true,
}

function M.ZoneSide()
  local zone = Try(GetZoneText)
  if type(zone) == "string" and NEUTRAL_ZONES[zone] then return "neutral" end
  return nil
end

M.override = nil

function M.Side()
  if M.override then return M.override end
  return M.ZoneSide() or M.Faction()
end

function M.Key()
  return M.Region() .. "/" .. M.Ruleset() .. "/" .. M.Side()
end

function M.NeutralKey()
  return M.Region() .. "/" .. M.Ruleset() .. "/neutral"
end

function M.FactionKey()
  return M.Region() .. "/" .. M.Ruleset() .. "/" .. M.Faction()
end

function M.Label(key)
  key = key or M.Key()
  local side = string.match(key, "/([^/]+)$") or key
  if side == "neutral" then side = "Blackwater" end
  side = string.upper(string.sub(side, 1, 1)) .. string.sub(side, 2)
  local region, ruleset = string.match(key, "^([^/]+)/([^/]+)/")
  return side .. (region and (" · " .. region .. " " .. (ruleset or "")) or "")
end

ns.Slash("house", function(rest)
  local word = string.lower(string.match(rest or "", "^(%S*)"))
  if word == "" then
    ns.Print("house: " .. M.Key() .. " (zone says " .. tostring(M.ZoneSide() or "nothing") .. ")")
  elseif word == "neutral" or word == "faction" or word == "alliance" or word == "horde" then
    M.override = (word == "faction") and nil or word
    ns.Print("house override: " .. M.Key())
  elseif word == "clear" then
    M.override = nil
    ns.Print("house override cleared: " .. M.Key())
  else
    ns.Print("usage: /pp house [neutral|alliance|horde|faction|clear]")
  end
end, "show or override which house this character is standing at")
