-- UI: one window, five lists. Everything here is a view over the modules above; no maths
-- lives in this file, so a slash command and a row always say the same thing.

local _, ns = ...

local U = {}
ns.UI = U

local ROWS = 16
local ROW_H = 20

local frame, list, tabButtons, current, offset = nil, nil, {}, "Status", 0
local rowPool = {}

local function Rows()
  return U.Tabs[current] and U.Tabs[current]() or {}
end

-- Draw the window's rows. One bad tab must not raise out of a scroll notch: a builder that
-- throws, or data a row cannot render, becomes a single error row instead of a Lua error dialog
-- on every redraw.
local function Fill(rows)
  for i = 1, ROWS do
    local row = rowPool[i]
    local data = rows[i + offset]
    if data then
      local left = data.left or ""
      if data.id then
        left = ns.Link(data.id) .. (data.left and ("  " .. data.left) or "")
      end
      row.left:SetText(left)
      row.right:SetText(data.right or "")
      row.data = data
      row:Show()
    else
      row.left:SetText("")
      row.right:SetText("")
      row.data = nil
      row:Hide()
    end
  end
end

local function Render()
  local ok, rows = pcall(Rows)
  if not ok or type(rows) ~= "table" then
    rows = { { left = "tab " .. tostring(current) .. " could not be built: " .. tostring(ok and "no rows" or rows), right = "" } }
  end
  local maxOffset = math.max(0, #rows - ROWS)
  if offset > maxOffset then offset = maxOffset end
  if not pcall(Fill, rows) then
    pcall(Fill, { { left = "tab " .. tostring(current) .. " could not be drawn", right = "" } })
  end
end

local function SelectTab(name)
  current = name
  offset = 0
  for label, b in pairs(tabButtons) do
    if label == name then
      b:SetButtonState("PUSHED", true)
    else
      b:SetButtonState("NORMAL")
    end
  end
  Render()
end

local function BuildRows(root)
  local scroll = CreateFrame("ScrollFrame", "PlayfullsPlusScroll", root)
  scroll:SetPoint("TOPLEFT", 10, -90)
  scroll:SetPoint("BOTTOMRIGHT", -10, 10)

  list = CreateFrame("Frame", nil, scroll)
  list:SetHeight(ROWS * ROW_H)
  scroll:SetScrollChild(list)

  -- Every row is anchored to `list`, so the child's width is what makes a row wide. It used to be
  -- SetSize(1, …) and nothing widened it: rows were 1 px, `row.left` had a negative width and the
  -- right-hand column landed outside the clip. The scroll child does not lay out until the frame
  -- does, so the width is taken from scroll:GetWidth() whenever that changes (OnSizeChanged fires
  -- on first layout too), never guessed at build time.
  local function FitChild()
    local w = scroll:GetWidth()
    if type(w) == "number" and w > 1 then list:SetWidth(w) end
  end
  scroll:SetScript("OnSizeChanged", FitChild)
  scroll:SetScript("OnShow", FitChild)
  FitChild()

  for i = 1, ROWS do
    local row = CreateFrame("Button", nil, list)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
    row:SetPoint("TOPRIGHT", list, "TOPRIGHT", 0, -(i - 1) * ROW_H)

    row.left = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.left:SetPoint("LEFT", 2, 0)
    row.left:SetPoint("RIGHT", row, "RIGHT", -140, 0)
    row.left:SetJustifyH("LEFT")
    row.left:SetWordWrap(false)

    row.right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.right:SetPoint("RIGHT", -4, 0)
    row.right:SetWidth(130)
    row.right:SetJustifyH("RIGHT")

    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    row:SetScript("OnClick", function(self)
      local d = self.data
      if not d then return end
      if d.id and ns.Compare and ns.Compare.Report then
        ns.Compare.Report(d.id)
      elseif d.text then
        ns.Print(d.text)
      end
    end)
    rowPool[i] = row
  end

  scroll:EnableMouseWheel(true)
  scroll:SetScript("OnMouseWheel", function(_, delta)
    offset = math.max(0, offset - delta * 2)
    Render()
  end)
end

function U.Toggle()
  if not frame then U.Build() end
  if frame:IsShown() then frame:Hide() else frame:Show(); Render() end
end

function U.Build()
  if frame then return frame end
  frame = CreateFrame("Frame", "PlayfullsPlusFrame", UIParent, "BasicFrameTemplateWithInset")
  frame:SetSize(560, 450)
  frame:SetPoint("CENTER")
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.title:SetPoint("TOPLEFT", 14, -6)
  frame.title:SetText("Playfulls+ " .. ns.version)

  tinsert(UISpecialFrames, "PlayfullsPlusFrame")

  local names = { "Status", "Deals", "Compare", "Routes", "Professions", "Suffix", "Moves", "Fees" }
  local last, perRow, row = nil, 0, 0
  for _, name in ipairs(names) do
    -- a tab appears only when its module shipped a builder, so a missing file is never a dead button
    if U.Tabs[name] then
      local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
      b:SetSize(84, 20)
      b:SetText(name)
      b:SetScript("OnClick", function() SelectTab(name) end)
      if perRow >= 6 then
        row = row + 1
        perRow = 0
        b:SetPoint("TOPLEFT", 12, -34 - row * 24)
      elseif last then
        b:SetPoint("LEFT", last, "RIGHT", 4, 0)
      else
        b:SetPoint("TOPLEFT", 12, -34)
      end
      tabButtons[name] = b
      last = b
      perRow = perRow + 1
    end
  end

  BuildRows(frame)
  SelectTab("Status")
  return frame
end

-- ------------------------------------------------------------------ tabs

U.Tabs = {}

U.Tabs.Status = function()
  local rows = {}
  local key = ns.Market.Key()
  rows[#rows + 1] = { left = "house", right = ns.Market.Label(key), text = key }
  rows[#rows + 1] = { left = "scans", right = tostring(#ns.Store.Market(key).scans) }
  local last = ns.Store.Last(key)
  rows[#rows + 1] = { left = "last scan", right = last and ns.Clock(last.t) or "never" }
  rows[#rows + 1] = { left = "rows / items", right = last and (tostring(last.rows) .. " / " .. tostring(last.items)) or "-" }
  local marks = ns.Store.Markets()
  rows[#rows + 1] = { left = "markets with data", right = tostring(#marks) }
  for _, m in ipairs(marks) do
    rows[#rows + 1] = { left = "  " .. ns.Market.Label(m), right = ns.Store.Summary(m) }
  end
  local probe = ns.db.opts.probe
  if probe then
    rows[#rows + 1] = { left = "probe row fields", right = tostring(#probe.rowFields) .. " fields" }
    rows[#rows + 1] = { left = "  " .. table.concat(probe.rowFields or {}, ", ") }
    rows[#rows + 1] = { left = "probe itemKey fields", right = tostring(#probe.itemKeyFields) .. " fields" }
  else
    rows[#rows + 1] = { left = "probe", right = "run /pp probe after a scan" }
  end
  rows[#rows + 1] = { left = "commands", right = "/pp help" }
  return rows
end

U.Tabs.Compare = function()
  local rows = {}
  local list2 = ns.Compare.Spreads(60)
  if #list2 == 0 then
    return { { left = "no item is on two houses yet — scan your house, then scan Blackwater", right = "" } }
  end
  for _, r in ipairs(list2) do
    rows[#rows + 1] = {
      id = r.id,
      left = string.format("%s → %s", ns.Money(r.buy.price), ns.Money(r.sell.price)),
      right = "+" .. ns.Money(r.profit),
    }
  end
  return rows
end

U.Tabs.Suffix = function()
  local rows = {}
  for _, e in ipairs(ns.Suffix.Items()) do
    rows[#rows + 1] = { id = e.id, left = string.format("%d suffixes", #e.rows), right = ns.Money(e.spread) }
  end
  if #rows == 0 then rows[1] = { left = "no suffix rows in the newest scan", right = "" } end
  return rows
end

U.Tabs.Moves = function()
  local rows = {}
  local mk = ns.Store.Market(ns.Market.Key())
  local moves = mk.moves or {}
  if #moves == 0 then return { { left = "nothing recorded — two whole scans needed", right = "" } } end
  for i = #moves, math.max(1, #moves - 59), -1 do
    local mv = moves[i]
    local what = mv.kind == "jump" and "price up" or (mv.kind == "sweep" and "book gone" or "delisted")
    rows[#rows + 1] = {
      id = mv.id,
      left = string.format("%s %s → %s", what, ns.Money(mv.p1 or 0), ns.Money(mv.p2 or 0)),
      right = ns.Clock(mv.t),
    }
  end
  return rows
end

U.Tabs.Fees = function()
  local side = ns.Market.Side()
  local rows = {
    { left = "cut on " .. ns.Market.Label(), right = string.format("%.0f%%", ns.Fees.Cut(side) * 100) },
  }
  for _, h in ipairs(ns.Fees.HOURS) do
    rows[#rows + 1] = {
      left = string.format("deposit at %dh (of vendor value)", h),
      right = string.format("%.0f%%", ns.Fees.DepositRate(side, h) * 100),
    }
  end
  rows[#rows + 1] = { left = "deposit is refunded only when the item sells", right = "" }
  rows[#rows + 1] = { left = "/pp feeitem <id> <copper>", right = "real item" }
  rows[#rows + 1] = { left = "5% faction · 15% Blackwater", right = "" }
  return rows
end

-- Module tabs: the parent wires them here because this file assigns U.Tabs last.
if ns.Deals and ns.Deals.Tab then U.Tabs.Deals = ns.Deals.Tab end
if ns.Routes and ns.Routes.Rows then U.Tabs.Routes = function() return ns.Routes.Rows() end end
if ns.Professions and ns.Professions.Rows then U.Tabs.Professions = function() return ns.Professions.Rows() end end

ns.Slash("ui", function() U.Toggle() end, "open the window")
