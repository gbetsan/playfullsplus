-- Fees: what the house takes and what it makes you risk.
-- Cut: 5% at a faction house, 15% on Blackwater.
-- Deposit: a share of the stack's vendor value, by auction length — 5/20/60% at a faction
-- house, 25/100/300% on Blackwater — and it comes back only if the item sells. An expiry or
-- a cancel forfeits it, which is why a slow mover's margin has to clear it before it counts.

local _, ns = ...

local F = {}
ns.Fees = F

F.CUT = { faction = 0.05, neutral = 0.15 }
F.DEPOSIT = {
  faction = { [12] = 0.05, [24] = 0.20, [48] = 0.60 },
  neutral = { [12] = 0.25, [24] = 1.00, [48] = 3.00 },
}
F.HOURS = { 12, 24, 48 }

local function SideOf(side)
  if side == "neutral" or side == "blackwater" then return "neutral" end
  return "faction"
end
F.Side = SideOf

-- "neutral"/"blackwater" for the 15% house, anything else for the player's own faction house.
-- Lowercased, because "Neutral" is what a player types and the tables are case-sensitive.
function F.SideName(side)
  return SideOf(side) == "neutral" and "Blackwater (neutral house)" or "your faction house"
end

function F.Cut(side)
  return F.CUT[SideOf(side)]
end

function F.DepositRate(side, hours)
  local tiers = F.DEPOSIT[SideOf(side)]
  return tiers[hours] or tiers[24]
end

-- Is this an auction length the deposit table actually prices? Compare.Best validates its
-- opts.hours with this, so a caller cannot be quietly handed the 24h rate for a length the
-- client does not sell (it sells 12, 24 or 48, never 36).
function F.Priced(hours)
  hours = tonumber(hours)
  if not hours then return nil end
  if F.DEPOSIT.faction[hours] == nil then return nil end
  return hours
end

-- Vendor price of one unit, copper. 0 when the client has not cached the item yet.
function F.Vendor(id)
  local _, _, _, _, _, _, _, _, _, _, sell = ns.GetItem(id)
  return tonumber(sell) or 0
end

-- What listing qty units at price costs up front -> deposit in copper.
function F.Deposit(side, id, price, qty, hours)
  local vendor = F.Vendor(id)
  qty = math.max(1, tonumber(qty) or 1)
  if vendor <= 0 then return nil end -- unknown: better to say so than to invent a number
  return vendor * qty * F.DepositRate(side, hours)
end

-- Everything a flip needs, for one unit:
--   cost      what you pay now
--   cut       the house's share of the sale
--   deposit   what is at risk while it sits (nil when vendor price is unknown)
--   net       proceeds after the cut
--   profit    net - cost - deposit (the honest figure: the deposit is spent unless it sells)
--   need      the list price that breaks even including the deposit
function F.Breakdown(cost, side, id, qty, hours)
  local cut = F.Cut(side)
  qty = math.max(1, tonumber(qty) or 1)
  local deposit = id and F.Deposit(side, id, cost, qty, hours) or nil
  local dep = deposit or 0
  local net = cost * (1 - cut)
  return {
    cost = cost,
    cut = cost * cut,
    deposit = deposit,
    net = net,
    profit = net - cost - dep / qty,
    need = (cost + dep / qty) / (1 - cut),
    hours = hours or 24,
    side = SideOf(side),
  }
end

-- Flipping instead of crafting: buy at buyPrice, sell at sellPrice.
function F.Flip(buyPrice, sellPrice, side, id, qty, hours)
  local b = F.Breakdown(buyPrice, side, id, qty, hours)
  local netSell = sellPrice * (1 - F.Cut(side))
  return {
    buy = buyPrice,
    sell = sellPrice,
    netSell = netSell,
    profit = netSell - buyPrice - (b.deposit or 0) / math.max(1, tonumber(qty) or 1),
    margin = (netSell - buyPrice) / math.max(1, buyPrice) * 100,
    deposit = b.deposit,
    breakEven = b.need,
  }
end

ns.Slash("fee", function(rest)
  local price, qty, hours, side = string.match(rest or "", "^(%d+)%s*(%d*)%s*(%d*)%s*(%a*)")
  price = tonumber(price)
  if not price then
    ns.Print("usage: /pp fee <copper> [qty] [12|24|48] [faction|neutral]")
    return
  end
  qty = tonumber(qty) or 1
  hours = tonumber(hours) or 24
  local priced = F.Priced(hours)
  if not priced then
    ns.Print(string.format("fee: %sh is not an auction length the house sells — it sells 12, 24 or 48h, and the deposit table only prices those. Nothing was printed, because the alternative is billing a length it never charges.", tostring(hours)))
    return
  end
  hours = priced
  -- a player types "Neutral"; the tables are lowercase and SideOf was case-sensitive
  side = string.lower(side or "")
  if side == "" then side = ns.Market.Side() end
  local b = F.Breakdown(price, side, nil, qty, hours)
  -- label the side that was actually used, not the house the character happens to be at
  ns.Print(string.format("%s on %s for %dh:", ns.Money(price), F.SideName(side), hours))
  ns.Print(string.format("  cut %.0f%% (%s) → you keep %s", F.Cut(side) * 100, ns.Money(b.cut), ns.Money(b.net)))
  ns.Print("  deposit depends on the item's vendor price — /pp feeitem <itemID> <copper> checks a real one")
end, "fee maths for a price: /pp fee 37900 1 24 neutral")

ns.Slash("feeitem", function(rest)
  local id, price, qty, hours = string.match(rest or "", "^(%d+)%s+(%d+)%s*(%d*)%s*(%d*)")
  id, price = tonumber(id), tonumber(price)
  if not id or not price then
    ns.Print("usage: /pp feeitem <itemID> <copper> [qty] [hours]")
    return
  end
  qty = tonumber(qty) or 1
  hours = tonumber(hours) or 24
  local priced = F.Priced(hours)
  if not priced then
    ns.Print(string.format("feeitem: %sh is not an auction length the house sells — it sells 12, 24 or 48h. Nothing was printed rather than billing the 24h rate.", tostring(hours)))
    return
  end
  hours = priced
  local side = ns.Market.Side()
  local b = F.Breakdown(price, side, id, qty, hours)
  ns.Print(ns.Link(id) .. " — " .. F.SideName(side))
  ns.Print(string.format("  vendor %s each · deposit %s for %d at %dh",
    ns.Money(F.Vendor(id)), b.deposit and ns.Money(b.deposit) or "unknown", qty, hours))
  ns.Print(string.format("  sells at %s → keep %s · break-even price %s",
    ns.Money(price * qty), ns.Money(b.net * qty), ns.Money(b.need)))
end, "deposit and break-even for a real item: /pp feeitem 7076 37900 10")
