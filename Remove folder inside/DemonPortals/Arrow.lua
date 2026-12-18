-- Arrow.lua
-- The arrow that points at the closest open Demon Portal, the open-portal counter,
-- the "drained by the rift" timer and the slash commands.
-- Arrow maths/sprite-sheet handling extracted from AutoCallboard UI/RouteArrow.lua,
-- nearest-portal and drain logic from AutoCallboard Features/Portals.lua.

DemonPortals = DemonPortals or {}
local DP = DemonPortals

local ARROW_TEXTURE = [[Interface\AddOns\DemonPortals\Media\Arrow]]
local PORTAL_ICON = [[Interface\Icons\Spell_Shadow_SummonFelGuard]]
local DRAIN_SPELL_ID = 902052

-- sprite sheet layout
local SHEET_W, SHEET_H = 1024, 512
local COLUMNS, SHEET_FRAMES = 5, 15
local CELL_W, CELL_H = 200, 152
local STORED_FRAMES = 60
local ARROW_W, ARROW_H = 100, 76
local MODEL_W, MODEL_H = 142, 134

local WIDGET_W, BASE_FONT, LINE_PAD, TEXT_GAP = 176, 10, 6, 2
local REFRESH_INTERVAL = 0.05
local RETARGET_INTERVAL = 1
local ARRIVED_YARDS, ARRIVED_FLYING_YARDS = 12, 45
local TWO_PI = math.pi * 2

local defaults = {
  follow = true,    -- show the arrow
  count = true,     -- show the open-portal counter
  locked = false,
  scale = 1,
  font = BASE_FONT,
}

local db
local arrowFrame, countFrame
local target            -- { portal = entry, x = west, y = north, map = "<serverMap>:<region>" }
local drainExpires

local function print_(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cffb048f8Demon Portals|r: " .. msg)
end

----------------------------------------------------------------------
-- Maths
----------------------------------------------------------------------

local function distance2(ax, ay, bx, by)
  local dx, dy = ax - bx, ay - by
  return dx * dx + dy * dy
end

-- A portal's x is north and y is west; the player point uses x = west, y = north.
local function portalXY(portal)
  return tonumber(portal.y), tonumber(portal.x)
end

local function portalRegion(portal)
  return DP.AREA_REGION[tonumber(portal.area) or -1]
end

local function idBefore(a, b)
  local na, nb = tonumber(a), tonumber(b)
  if na and nb then return na < nb end
  return tostring(a) < tostring(b)
end

-- Closest open portal on the player's continent (and region); falls back to
-- the closest anywhere if there is none there.
function DP.NearestPortal(portals, px, py, continent, region)
  if type(portals) ~= "table" or not tonumber(px) or not tonumber(py) then return nil end

  local best, bestScore, bestSame

  for i = 1, #portals do
    local portal = portals[i]
    local ax, ay = portalXY(portal)

    if portal.id ~= nil and ax and ay then
      local same = (continent == nil or tonumber(portal.map) == continent)
        and ((portalRegion(portal) or false) == (region or false))
      local score = distance2(ax, ay, px, py)

      if not best or (same and not bestSame) or (same == bestSame
          and (score < bestScore or (score == bestScore and idBefore(portal.id, best.id)))) then
        best, bestScore, bestSame = portal, score, same
      end
    end
  end

  return best
end

local function bearing(fromX, fromY, toX, toY)
  local dx, dy = toX - fromX, toY - fromY
  if dx == 0 and dy == 0 then return nil, 0 end
  return math.atan2(-dx, dy), math.sqrt(dx * dx + dy * dy)
end

local function rotation(b, facing)
  local angle = math.fmod((b or 0) + (facing or 0), TWO_PI)
  if angle < 0 then angle = angle + TWO_PI end
  return angle
end

local function paintArrow(texture, angle)
  local turn = math.fmod(angle or 0, TWO_PI)
  if turn < 0 then turn = turn + TWO_PI end

  local mirrored = turn > math.pi
  local half = mirrored and (TWO_PI - turn) or turn
  local cell = math.floor(half / math.pi * (STORED_FRAMES - 1) + 0.5)
  if cell < 0 then cell = 0 end
  if cell > STORED_FRAMES - 1 then cell = STORED_FRAMES - 1 end

  local sheet = math.floor(cell / SHEET_FRAMES) + 1
  local frame = cell - (sheet - 1) * SHEET_FRAMES
  local column = math.fmod(frame, COLUMNS)
  local row = math.floor(frame / COLUMNS)

  if texture.sheet ~= sheet then
    texture.sheet = sheet
    texture:SetTexture(ARROW_TEXTURE .. sheet)
  end

  local left = (column * CELL_W) / SHEET_W
  local right = ((column + 1) * CELL_W) / SHEET_W
  local top = (row * CELL_H) / SHEET_H
  local bottom = ((row + 1) * CELL_H) / SHEET_H

  if mirrored then left, right = right, left end
  texture:SetTexCoord(left, right, top, bottom)
end

----------------------------------------------------------------------
-- Drain debuff ("Drained by the rift")
----------------------------------------------------------------------

local function readDrain()
  if not UnitAura then return nil end

  for i = 1, 40 do
    local name, _, _, _, _, _, expiration, _, _, _, spellId = UnitAura("player", i, "HARMFUL")
    if not name then return nil end
    if spellId == DRAIN_SPELL_ID then return expiration end
  end

  return nil
end

local function drainText()
  if not drainExpires or drainExpires <= 0 then return nil end

  local remaining = drainExpires - GetTime()
  if remaining <= 0 then return nil end

  remaining = math.ceil(remaining)
  return string.format("Drained by the rift: %d:%02d left", math.floor(remaining / 60), remaining % 60)
end

----------------------------------------------------------------------
-- Arrow window
----------------------------------------------------------------------

local function savePosition(frame, key)
  local point, _, relPoint, x, y = frame:GetPoint(1)
  db[key] = { point, relPoint, x, y }
end

local function restorePosition(frame, key, fallback)
  local saved = db[key]
  frame:ClearAllPoints()
  if saved then
    frame:SetPoint(saved[1], UIParent, saved[2], saved[3], saved[4])
  else
    frame:SetPoint(fallback[1], UIParent, fallback[2], fallback[3], fallback[4])
  end
end

local function makeMovable(frame, key)
  frame:SetMovable(true)
  frame:SetClampedToScreen(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", function(self)
    if not db.locked then self:StartMoving() end
  end)
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    savePosition(self, key)
  end)
end

local function layoutArrow()
  if not arrowFrame then return end

  local font = tonumber(db.font) or BASE_FONT
  local scale = tonumber(db.scale) or 1
  local line = font + LINE_PAD
  local width = math.max(MODEL_W * scale, WIDGET_W * font / BASE_FONT)

  arrowFrame.shape:SetScale(scale)

  for _, text in ipairs({ arrowFrame.status, arrowFrame.label }) do
    text:SetFont(STANDARD_TEXT_FONT, font, "OUTLINE")
    text:SetWidth(width)
    text:SetHeight(line)
  end

  arrowFrame:SetWidth(width)
  arrowFrame:SetHeight(MODEL_H * scale + TEXT_GAP + 2 * line + 26)
end

local retarget

local function createArrow()
  if arrowFrame then return arrowFrame end

  arrowFrame = CreateFrame("Frame", "DemonPortalsArrow", UIParent)
  arrowFrame:SetFrameStrata("HIGH")
  makeMovable(arrowFrame, "arrowPos")
  arrowFrame:EnableMouse(true)

  arrowFrame.shape = CreateFrame("Frame", nil, arrowFrame)
  arrowFrame.shape:SetWidth(MODEL_W)
  arrowFrame.shape:SetHeight(MODEL_H)
  arrowFrame.shape:SetPoint("TOP", arrowFrame, "TOP", 0, 0)

  arrowFrame.texture = arrowFrame.shape:CreateTexture(nil, "ARTWORK")
  arrowFrame.texture:SetTexture(ARROW_TEXTURE .. 1)
  arrowFrame.texture:SetWidth(ARROW_W)
  arrowFrame.texture:SetHeight(ARROW_H)
  arrowFrame.texture:SetPoint("CENTER", arrowFrame.shape, "TOP", 0, -(MODEL_H / 2))
  arrowFrame.texture:SetVertexColor(0.75, 0.35, 1)

  local function line(anchor, gap, r, g, b)
    local fs = arrowFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("TOP", anchor, "BOTTOM", 0, -gap)
    fs:SetJustifyH("CENTER")
    fs:SetTextColor(r, g, b)
    return fs
  end

  arrowFrame.status = line(arrowFrame.shape, TEXT_GAP, 1, 0.82, 0)
  arrowFrame.label = line(arrowFrame.status, 0, 0.7, 0.7, 0.7)

  arrowFrame.refresh = CreateFrame("Button", "DemonPortalsRefresh", arrowFrame, "UIPanelButtonTemplate")
  arrowFrame.refresh:SetWidth(110)
  arrowFrame.refresh:SetHeight(20)
  arrowFrame.refresh:SetText("Refresh Portals")
  arrowFrame.refresh:SetPoint("TOP", arrowFrame.label, "BOTTOM", 0, -4)
  arrowFrame.refresh:SetScript("OnClick", function()
    DP.RequestPortals(true) -- ask the server again; the reply re-picks the closest
    target = nil
    retarget()              -- and re-pick right now from what we already have
  end)

  restorePosition(arrowFrame, "arrowPos", { "CENTER", "CENTER", 0, -160 })
  layoutArrow()
  arrowFrame:Hide()

  return arrowFrame
end

local function setStatus(text, hideArrow)
  local drain = drainText()
  arrowFrame.status:SetText(drain and (text .. " - " .. drain) or text)
  if hideArrow then arrowFrame.texture:Hide() end
end

local function updateArrow()
  if not arrowFrame or not target then return end

  if IsInInstance and IsInInstance() then
    setStatus("In an instance", true)
    return
  end

  local here = DP.PlayerWorldPoint()
  if not here then
    setStatus("Position unreadable", true)
    return
  end

  if here.map ~= target.map then
    setStatus("Another continent", true)
    return
  end

  local b, distance = bearing(here.x, here.y, target.x, target.y)
  local yards = math.floor(distance + 0.5)
  local flying = IsFlying and IsFlying() and true or false
  local overhead = yards <= (flying and ARRIVED_FLYING_YARDS or ARRIVED_YARDS)

  if overhead and not flying then
    setStatus("You are there", true)
    return
  end

  local facing = GetPlayerFacing and GetPlayerFacing() or nil
  if not facing or not b then
    setStatus(flying and ("Descend: " .. yards .. " yd") or "Facing unreadable", true)
    return
  end

  setStatus(overhead and ("Descend: " .. yards .. " yd") or (yards .. " yd"))
  arrowFrame.texture:Show()
  paintArrow(arrowFrame.texture, rotation(b, facing))
end

----------------------------------------------------------------------
-- Choosing the target
----------------------------------------------------------------------

local function clearTarget()
  target = nil
  if arrowFrame then arrowFrame:Hide() end
end

retarget = function()
  if not db.follow then
    clearTarget()
    return
  end

  local portals = DP.OpenPortals()
  if not portals then
    DP.RequestPortals()
    clearTarget()
    return
  end

  local here = DP.PlayerWorldPoint()
  if not here then return end -- keep whatever we had

  local portal = DP.NearestPortal(portals, here.x, here.y, here.continent, here.region)
  if not portal then
    clearTarget()
    return
  end

  if target and target.portal.id == portal.id then return end

  local ax, ay = portalXY(portal)
  target = {
    portal = portal, x = ax, y = ay,
    map = tostring(portal.map) .. ":" .. (portalRegion(portal) or ""),
  }

  createArrow()
  arrowFrame.label:SetText("Nearest Demon Portal #" .. tostring(portal.id))
  arrowFrame:Show()
  updateArrow()
end

----------------------------------------------------------------------
-- Open-portal counter
----------------------------------------------------------------------

local CONTINENT_INDEX = { [1] = 1, [0] = 2, [530] = 3, [571] = 4 }

local function continentName(portals)
  local first = portals and portals[1]
  local idx = first and CONTINENT_INDEX[tonumber(first.map)]
  if not idx or not GetMapContinents then return nil end

  local name = select(idx, GetMapContinents())
  if type(name) == "string" and name ~= "" then return name end
  return nil
end

local function refreshCount()
  if not countFrame then return end

  if not db.count then
    countFrame:Hide()
    return
  end

  local portals = DP.OpenPortals()
  countFrame.text:SetText(string.format("|T%s:0|t %s", PORTAL_ICON, portals and #portals or "-"))
  countFrame:SetWidth(countFrame.text:GetStringWidth() + 16)
  countFrame:Show()
end

local function createCount()
  countFrame = CreateFrame("Button", "DemonPortalsCount", UIParent)
  countFrame:SetHeight(24)
  countFrame:SetFrameStrata("HIGH")
  countFrame:SetBackdrop({
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
  })
  countFrame:SetBackdropColor(0, 0, 0, 0.7)
  countFrame:SetBackdropBorderColor(0.69, 0.28, 0.97, 1)
  makeMovable(countFrame, "countPos")

  countFrame.text = countFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  countFrame.text:SetPoint("CENTER")

  countFrame:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("Demon Portals")

    local portals = DP.OpenPortals()
    if portals then
      local name = continentName(portals)
      GameTooltip:AddLine(name and string.format("%s: %d open", name, #portals)
        or string.format("%d open", #portals), 1, 1, 1)
    else
      GameTooltip:AddLine("List not received", 1, 1, 1)
    end

    GameTooltip:AddLine("Click: refresh the list", 0.8, 0.8, 0.8)
    GameTooltip:Show()
  end)
  countFrame:SetScript("OnLeave", function() GameTooltip:Hide() end)
  countFrame:SetScript("OnClick", function() DP.RequestPortals(true) end)

  restorePosition(countFrame, "countPos", { "TOP", "TOP", 0, -80 })
end

----------------------------------------------------------------------
-- Wiring
----------------------------------------------------------------------

DP.On("PORTALS", function()
  if not db then return end
  target = nil -- force a fresh pick
  retarget()
  refreshCount()
end)

DP.On("PORTAL_USED", function()
  if not db then return end
  retarget()
end)

local driver = CreateFrame("Frame")
driver:RegisterEvent("ADDON_LOADED")
driver:RegisterEvent("PLAYER_ENTERING_WORLD")
driver:RegisterEvent("UNIT_AURA")

local sinceArrow, sinceTarget = 0, 0
local enteredAt

driver:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" then
    if arg1 ~= "DemonPortals" then return end

    DemonPortalsDB = DemonPortalsDB or {}
    db = DemonPortalsDB
    for key, value in pairs(defaults) do
      if db[key] == nil then db[key] = value end
    end

    createCount()
    refreshCount()
  elseif event == "PLAYER_ENTERING_WORLD" then
    enteredAt = GetTime()
    target = nil
    if arrowFrame then arrowFrame:Hide() end
  elseif event == "UNIT_AURA" and arg1 == "player" then
    drainExpires = readDrain()
  end
end)

driver:SetScript("OnUpdate", function(_, elapsed)
  if not db then return end

  -- give the server a moment after loading screens, then ask for the list
  if enteredAt and GetTime() - enteredAt > 3 then
    enteredAt = nil
    DP.RequestPortals(true)
  end

  sinceTarget = sinceTarget + elapsed
  if sinceTarget >= RETARGET_INTERVAL then
    sinceTarget = 0
    drainExpires = drainExpires and (drainExpires > GetTime() and drainExpires or nil) or nil
    if db.follow then retarget() end
    refreshCount()
  end

  sinceArrow = sinceArrow + elapsed
  if sinceArrow >= REFRESH_INTERVAL then
    sinceArrow = 0
    if arrowFrame and arrowFrame:IsShown() then updateArrow() end
  end
end)

----------------------------------------------------------------------
-- Slash commands
----------------------------------------------------------------------

SLASH_DEMONPORTALS1 = "/demonportals"
SLASH_DEMONPORTALS2 = "/dportal"

SlashCmdList["DEMONPORTALS"] = function(msg)
  if not db then return end

  local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = cmd:lower()

  if cmd == "" or cmd == "arrow" then
    db.follow = not db.follow
    print_("arrow " .. (db.follow and "on" or "off"))
    if db.follow then target = nil; retarget() else clearTarget() end
  elseif cmd == "count" then
    db.count = not db.count
    print_("counter " .. (db.count and "on" or "off"))
    refreshCount()
  elseif cmd == "lock" then
    db.locked = true
    print_("locked")
  elseif cmd == "unlock" then
    db.locked = false
    print_("unlocked - drag the arrow or the counter to move them")
  elseif cmd == "scale" then
    local value = tonumber(rest)
    if value and value >= 0.5 and value <= 3 then
      db.scale = value
      layoutArrow()
      print_("arrow scale " .. value)
    else
      print_("usage: /dportal scale 0.5 - 3")
    end
  elseif cmd == "refresh" then
    DP.RequestPortals(true)
    print_("requested the portal list")
  elseif cmd == "reset" then
    db.arrowPos, db.countPos = nil, nil
    if arrowFrame then restorePosition(arrowFrame, "arrowPos", { "CENTER", "CENTER", 0, -160 }) end
    if countFrame then restorePosition(countFrame, "countPos", { "TOP", "TOP", 0, -80 }) end
    print_("positions reset")
  else
    print_("/dportal - toggle the arrow")
    print_("/dportal count - toggle the open-portal counter")
    print_("/dportal lock | unlock - lock or unlock dragging")
    print_("/dportal scale <0.5-3> - arrow size")
    print_("/dportal refresh - ask the server for the portal list")
    print_("/dportal reset - reset window positions")
  end
end
