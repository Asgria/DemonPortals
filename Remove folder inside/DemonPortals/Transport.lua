-- Transport.lua
-- Receives the server's addon messages (prefix AAM0x9, whispered to yourself)
-- and hands each decoded body to whoever registered for that opcode.
-- Extracted/simplified from EbonAPI Server/Bridge.lua.

DemonPortals = DemonPortals or {}
local DP = DemonPortals

local PREFIX = "AAM0x9"
local STREAM_TIMEOUT = 20
local ECHO_TTL = 30

local handlers = {}
local streams = {}
local echoes = {}

local match, byte = string.match, string.byte
local AT = 64 -- "@"

function DP.OnOpcode(opcode, fn)
  handlers[opcode] = fn
end

-- tiny event bus for the rest of the addon
local listeners = {}

function DP.On(event, fn)
  listeners[event] = listeners[event] or {}
  table.insert(listeners[event], fn)
end

function DP.Fire(event, ...)
  local list = listeners[event]
  if not list then return end
  for i = 1, #list do
    list[i](...)
  end
end

-- Sending: same channel the server expects (whisper to yourself).
function DP.Send(opcode, body)
  if not SendAddonMessage or not UnitName then return false end
  local me = UnitName("player")
  if not me or me == "" then return false end

  local payload = (body and body ~= "") and (opcode .. "\t" .. body) or tostring(opcode)
  SendAddonMessage(PREFIX, payload, "WHISPER", me)
  return true
end

-- Whispering yourself echoes your own request back; remember what we sent so
-- the echo can be thrown away instead of being decoded as a server reply.
if hooksecurefunc and SendAddonMessage then
  hooksecurefunc("SendAddonMessage", function(prefix, payload, kind, target)
    if prefix == PREFIX and kind == "WHISPER" and type(payload) == "string"
        and target and target == UnitName("player") then
      local list = echoes[payload]
      if not list then list = {}; echoes[payload] = list end
      list[#list + 1] = GetTime()
    end
  end)
end

local function takeEcho(payload)
  local list = echoes[payload]
  if not list then return false end

  local now = GetTime()
  while list[1] and now - list[1] > ECHO_TTL do
    table.remove(list, 1)
  end

  if not list[1] then
    echoes[payload] = nil
    return false
  end

  table.remove(list, 1)
  if not list[1] then echoes[payload] = nil end
  return true
end

local function complete(opcode, body)
  local fn = handlers[opcode]
  if fn then
    local ok, err = pcall(fn, body)
    if not ok then
      DEFAULT_CHAT_FRAME:AddMessage("|cffb048f8DemonPortals|r error: " .. tostring(err))
    end
  end
end

local function ingest(payload)
  local opcodeText, rest = match(payload, "^(%d+)\t?(.*)$")
  if not opcodeText then return end

  local opcode = tonumber(opcodeText)

  if byte(rest, 1) ~= AT then
    complete(opcode, rest)
    return
  end

  -- chunked message: @ID<TAB>index/total<TAB>slice  (index/total in hex)
  local id, indexText, totalText, slice = match(rest, "^@(%x+)\t(%x+)/(%x+)\t?(.*)$")
  if not id then
    complete(opcode, rest)
    return
  end

  local index, total = tonumber(indexText, 16), tonumber(totalText, 16)
  if not index or not total or total < 1 or total > 400 or index < 1 or index > total then return end

  local key = opcode .. ":" .. id
  local record = streams[key]
  if not record or record.total ~= total then
    record = { total = total, count = 0, parts = {} }
    streams[key] = record
  end

  record.at = GetTime()
  if not record.parts[index] then
    record.parts[index] = slice
    record.count = record.count + 1
  end

  if record.count == record.total then
    streams[key] = nil
    complete(opcode, table.concat(record.parts))
  end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:SetScript("OnEvent", function(_, _, prefix, payload, distribution, sender)
  if prefix ~= PREFIX or type(payload) ~= "string" then return end

  -- only accept what the server whispers to us
  local me = UnitName("player")
  if (distribution and distribution ~= "WHISPER") or (me and sender and sender ~= me) then return end

  if takeEcho(payload) then return end

  ingest(payload)
end)

-- drop half-received streams
local sweep = 0
frame:SetScript("OnUpdate", function(_, elapsed)
  sweep = sweep + elapsed
  if sweep < 2 then return end
  sweep = 0

  local now = GetTime()
  for key, record in pairs(streams) do
    if now - record.at > STREAM_TIMEOUT then
      streams[key] = nil
    end
  end
end)
