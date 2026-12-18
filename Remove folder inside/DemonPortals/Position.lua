-- Position.lua
-- Works out where the player is in server world coordinates, which server map
-- (0 / 1 / 530 / 571) they are on, and which "region" (the blood elf and
-- draenei starter zones share map 530 with Outland).
-- Extracted from EbonAPI Server/Ebonhold.lua (PlayerPosition) and
-- AutoCallboard Features/Travel.lua (RegionAt / PlayerWorldPoint).

DemonPortals = DemonPortals or {}
local DP = DemonPortals

local SERVER_MAP_TOLERANCE = 25
local serverMapKnown = nil
local mapForced = false

local LOCATION_ALIASES = {
  tirisfalglades = "tirisfal", elwynnforest = "elwynn", redridgemountains = "redridge",
  alteracmountains = "alterac", arathihighlands = "arathi", hillsbradfoothills = "hillsbrad",
  stranglethornvale = "stranglethorn", dustwallowmarsh = "dustwallow", azshara = "aszhara",
  stormwindcity = "stormwind", shattrathcity = "shattrath", silvermooncity = "silvermoon",
  darnassus = "darnassis", stockades = "stockade",
  tempestkeepnetherstorm = "tempestkeep",
  ogrimmar = "orgrimmar",
}

local function normalize(value)
  if type(value) ~= "string" then return "" end
  value = value:match("^%s*(.-)%s*$"):lower()
  value = value:gsub("[^%w]", "")
  value = value:gsub("^the", "")
  return LOCATION_ALIASES[value] or value
end

-- Zones that live on map 530 but in their own coordinate space.
local REGION_ZONES = {
  { "Azuremyst Isle", "draenei" },
  { "Bloodmyst Isle", "draenei" },
  { "The Exodar", "draenei" },
  { "Eversong Woods", "bloodelf" },
  { "Ghostlands", "bloodelf" },
  { "Isle of Quel'Danas", "bloodelf" },
  { "Silvermoon City", "bloodelf" },
}

-- Portal data is keyed by world-map area id; these are the regioned ones.
DP.AREA_REGION = {
  [465] = "draenei", [477] = "draenei", [472] = "draenei",
  [463] = "bloodelf", [464] = "bloodelf", [500] = "bloodelf", [481] = "bloodelf",
}

local function worldMapBounds()
  local pe = _G.ProjectEbonhold
  local bounds = type(pe) == "table" and pe.WorldMapBounds
  return type(bounds) == "table" and bounds or nil
end

-- WorldMapBounds, validated and keyed by normalized zone name.
local boundsSource, boundsCopy
local function clientBounds()
  local source = worldMapBounds()
  if not source then return nil end
  if source == boundsSource then return boundsCopy end

  local byName = {}
  for name, b in pairs(source) do
    if type(b) == "table" and type(b[1]) == "number" and type(b[2]) == "number"
        and type(b[3]) == "number" and type(b[4]) == "number" and type(b[5]) == "number"
        and b[1] > b[2] and b[3] > b[4] then
      byName[normalize(name)] = b
    end
  end

  boundsSource, boundsCopy = source, byName
  return byName
end

local function regionAt(serverMap, north, west)
  local bounds = clientBounds() or {}
  for _, zone in ipairs(REGION_ZONES) do
    local b = bounds[normalize(zone[1])]
    if b and b[5] == serverMap and west <= b[1] and west >= b[2] and north <= b[3] and north >= b[4] then
      return zone[2]
    end
  end
  return nil
end

local function worldFromMap(bounds, nx, ny)
  local north = bounds[3] + ny * (bounds[4] - bounds[3])
  local west = bounds[1] + nx * (bounds[2] - bounds[1])
  return north, west
end

local function clientPosition()
  if type(EbonholdGetPlayerPosition) ~= "function" then return nil, nil, "absent" end
  local x, y = EbonholdGetPlayerPosition()
  if type(x) ~= "number" or type(y) ~= "number" then return nil, nil, "no-numbers" end
  return x, y
end

local function mapPlaced()
  local nx, ny = GetPlayerMapPosition("player")
  return nx ~= nil and not (nx == 0 and ny == 0)
end

local function mapForcePossible()
  return not mapForced and not IsInInstance() and WorldMapFrame ~= nil
    and not WorldMapFrame:IsShown() and worldMapBounds() ~= nil
end

local function zoomToContinent()
  local continent = GetCurrentMapContinent()
  if type(continent) == "number" and continent > 0 then
    SetMapZoom(continent)
    return true
  end
  return false
end

local function forceSearch(read)
  mapForced = true
  SetMapToCurrentZone()

  local done, a, b, c, d = read()
  if not done and zoomToContinent() then
    done, a, b, c, d = read()
  end

  SetMapToCurrentZone()
  return done, a, b, c, d
end

local function displayedBounds()
  if not mapPlaced() then return nil, nil, nil, "no-position" end

  local nx, ny = GetPlayerMapPosition("player")
  local mapName = GetMapInfo()
  local wmb = worldMapBounds()
  local bounds = mapName and wmb and wmb[mapName]

  if not bounds then return nil, nil, nil, "no-bounds" end
  return nx, ny, bounds
end

local function confirmServerMap(north, west)
  local nx, ny, bounds = displayedBounds()
  if not bounds then return nil end

  local n, w = worldFromMap(bounds, nx, ny)
  if math.abs(n - north) > SERVER_MAP_TOLERANCE or math.abs(w - west) > SERVER_MAP_TOLERANCE then
    return nil
  end
  return bounds[5]
end

local function serverMapFor(north, west)
  local confirmed = confirmServerMap(north, west)
  if confirmed then
    serverMapKnown = confirmed
    return confirmed
  end

  if serverMapKnown then return serverMapKnown end

  if mapForcePossible() then
    local found, serverMap = forceSearch(function()
      local s = confirmServerMap(north, west)
      return s ~= nil, s
    end)
    if found then
      serverMapKnown = serverMap
      return serverMap
    end
  end

  return nil
end

local function mapPosition()
  if IsInInstance() then return nil, nil, nil, "indoors" end

  local nx, ny, bounds, why = displayedBounds()

  if not bounds and mapPlaced() and mapForcePossible() then
    nx, ny, bounds, why = select(2, forceSearch(function()
      local px, py, pb, reason = displayedBounds()
      return pb ~= nil, px, py, pb, reason
    end))
  end

  if not bounds then return nil, nil, nil, why end

  local north, west = worldFromMap(bounds, nx, ny)
  return north, west, bounds[5]
end

local function playerPosition()
  local x, y = clientPosition()
  if x then
    return { north = x, west = y, serverMap = serverMapFor(x, y) }
  end

  local north, west, mapID = mapPosition()
  if north then
    return { north = north, west = west, serverMap = mapID }
  end

  return nil
end

-- Returns { x = west, y = north, map = "<serverMap>:<region>", continent = serverMap, region = region }
-- or nil when the position can't be read (instances, unloaded map data...).
function DP.PlayerWorldPoint()
  local ok, position = pcall(playerPosition)
  if not ok or not position or position.serverMap == nil then return nil end

  local serverMap = tonumber(position.serverMap)
  local region = regionAt(serverMap, position.north, position.west)

  return {
    x = position.west, y = position.north,
    map = tostring(serverMap) .. ":" .. (region or ""),
    continent = serverMap, region = region,
  }
end

local reset = CreateFrame("Frame")
reset:RegisterEvent("PLAYER_ENTERING_WORLD")
reset:SetScript("OnEvent", function()
  serverMapKnown = nil
  mapForced = false
end)
