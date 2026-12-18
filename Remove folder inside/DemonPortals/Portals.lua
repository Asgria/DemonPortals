-- Portals.lua
-- Keeps the list of open Demon Portals up to date from the server packets.
-- Extracted from EbonAPI Server/Decoders/Portals.lua.
--
--   1294  full list for the current map   "<map>|open|id,id,..."  or  "<map>|id:secs,id:secs"
--   1295  state changes                   "<map>|id:secs,..."      (secs > 0 = closed for that long)
--   1296  a portal was seen / reopened    "<map>|id"
--   1297  a portal was used               "<map>|id"
--
-- The portal positions come from the Ebonhold client addon:
--   ProjectEbonhold.PortalData[area] = { map = <serverMap>, portals = { {id=, x=, y=}, ... } }

DemonPortals = DemonPortals or {}
local DP = DemonPortals

local OP_LIST, OP_STATE, OP_SEEN, OP_USED = 1294, 1295, 1296, 1297

local match, gmatch = string.match, string.gmatch

local mapId, openSet, closedUntil = nil, nil, {}
local cache, cacheData, cacheUntil = nil, nil, nil
local index, indexData = nil, nil

local function portalData()
  local pe = _G.ProjectEbonhold
  if type(pe) == "table" and type(pe.PortalData) == "table" then return pe.PortalData end
  return nil
end

local function indexOf(data)
  if index and indexData == data then return index end

  index, indexData = {}, data

  for area, zone in pairs(data) do
    if type(zone) == "table" and type(zone.portals) == "table" then
      for _, portal in ipairs(zone.portals) do
        index[portal.id] = { id = portal.id, map = zone.map, area = area, x = portal.x, y = portal.y }
      end
    end
  end

  return index
end

local function byId(a, b) return a.id < b.id end

local function build()
  local data = portalData()
  local list = {}
  local nextExpiry = nil

  cacheData = data

  if data then
    local entries = indexOf(data)

    if openSet then
      for id in pairs(openSet) do
        local entry = entries[id]
        if entry then list[#list + 1] = entry end
      end
    else
      local now = GetTime()

      for id, entry in pairs(entries) do
        local deadline = closedUntil[id]

        if entry.map == mapId then
          if deadline and now < deadline then
            if not nextExpiry or deadline < nextExpiry then nextExpiry = deadline end
          else
            list[#list + 1] = entry
          end
        end
      end
    end

    table.sort(list, byId)
  end

  cache, cacheUntil = list, nextExpiry
end

-- Returns the open portals { {id, map, area, x, y}, ... } and the map id they are on,
-- or nil if the server hasn't sent the list yet.
function DP.OpenPortals()
  if mapId == nil then return nil end

  if not cache or cacheData ~= portalData() or (cacheUntil and GetTime() >= cacheUntil) then
    build()
  end

  return cache, mapId
end

-- Ask the server for the list (throttled to once per 30s).
local requestedAt
function DP.RequestPortals(force)
  local now = GetTime()
  if not force and requestedAt and now - requestedAt < 30 then return end
  requestedAt = now
  DP.Send(OP_LIST)
end

local function touch()
  cache = nil
  DP.Fire("PORTALS")
end

local function parseEntries(text)
  local out = {}
  for raw in gmatch(text, "[^,]+") do
    local id, secs = match(raw, "^(%d+):(%d+)$")
    if id then out[#out + 1] = { tonumber(id), tonumber(secs) } end
  end
  return out
end

DP.OnOpcode(OP_LIST, function(body)
  local map, list = match(body or "", "^(%d+)|(.*)$")
  if not map then return end

  mapId = tonumber(map)
  closedUntil = {}
  openSet = nil

  local ids = match(list, "^open|(.*)$")

  if ids then
    openSet = {}
    for id in gmatch(ids, "%d+") do openSet[tonumber(id)] = true end
  else
    local now = GetTime()
    for _, pair in ipairs(parseEntries(list)) do
      if pair[2] > 0 then closedUntil[pair[1]] = now + pair[2] end
    end
  end

  touch()
end)

DP.OnOpcode(OP_STATE, function(body)
  local map, list = match(body or "", "^(%d+)|(.*)$")
  if not map or mapId == nil or tonumber(map) ~= mapId then return end

  local now = GetTime()

  for _, pair in ipairs(parseEntries(list)) do
    local id, secs = pair[1], pair[2]
    local shut = secs > 0

    closedUntil[id] = shut and (now + secs) or nil
    if openSet then openSet[id] = (not shut) or nil end
  end

  touch()
end)

DP.OnOpcode(OP_SEEN, function(body)
  local map, id = match(body or "", "^(%d+)|(%d+)$")
  if not id or mapId == nil then return end

  id = tonumber(id)
  closedUntil[id] = nil
  if openSet then openSet[id] = true end

  touch()
end)

DP.OnOpcode(OP_USED, function(body)
  local map, id = match(body or "", "^(%d+)|(%d+)$")
  if not id then return end

  map, id = tonumber(map), tonumber(id)
  local own = mapId ~= nil and map == mapId

  if own then
    if openSet then
      openSet[id] = nil
    else
      closedUntil[id] = math.huge
    end
    cache = nil
  end

  DP.Fire("PORTAL_USED", id)
  if own then DP.Fire("PORTALS") end
end)
