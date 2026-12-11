-- Run from the addon directory. All unit data, clocks, and transports are mocked.
local root = ""
local now, combat, lockdown, identitySecret = 100, false, false, false
local guidReads, requests, broadcasts, transitions = 0, {}, {}, 0
local guids, timers, frames = {}, {}, {}
local ready = true
local secretValue = {}
local settings = { showLayerPanel = true }
local addon = { LayerWireVersion = "8", Prefix = "iRCConnV1" }

function issecretvalue(value) return value == secretValue end
function GetTime() return now end
function time() return 1800000000 + now end
function UnitAffectingCombat()
    if combat == "error" then error("combat state unavailable") end
    if combat == "secret" then return secretValue end
    return combat
end
function InCombatLockdown() return lockdown end
function strsplit(separator, value)
    local fields = {}
    for field in value:gmatch("[^" .. separator .. "]+") do fields[#fields + 1] = field end
    return table.unpack(fields)
end
function UnitPlayerControlled() return false end
function UnitName() return "Local", "Paladin" end
function UnitGUID(unit)
    guidReads = guidReads + 1
    return guids[unit]
end
C_Secrets = { ShouldUnitIdentityBeSecret = function() return identitySecret end }
C_Map = {
    GetBestMapForUnit = function() return 1415 end,
    GetMapInfo = function() return { mapType = 3 } end,
}
function CreateFrame()
    local frame = { scripts = {}, events = {} }
    function frame:RegisterEvent(event) self.events[event] = true end
    function frame:SetScript(event, callback) self.scripts[event] = callback end
    frames[#frames + 1] = frame
    return frame
end
local createEventFrame = CreateFrame
C_Timer = { After = function(delay, callback)
    timers[#timers + 1] = { at = now + delay, callback = callback }
end }
function GetBuildInfo() return "1.60.1", "70374", "", 16001 end
function LibStub(name)
    if name == "AceAddon-3.0" then return { NewAddon = function() return addon end } end
end
local private = {}
assert(loadfile(root .. "iRC_Core.lua"))("iRC", private)
assert(addon.LayerDetectionUnavailable, "Forever disables layer detection at startup")
addon.LayerDetectionUnavailable = false -- Exercise the legacy path with readable layer identifiers.
addon.LayerWireVersion = "8"

function addon:GetSettings() return settings end
function addon:GetGuildDirectoryScope() return "s-18-3-10-0-pve" end
function addon:IsForeverClient() return true end
function addon:IsSecretValue(value) return issecretvalue(value) end
function addon:NormalizeName(name) return (name or ""):lower() end
function addon:GetGuildKey() return "test guild" end
function addon:DebugMsg() end
addon.RaceGrid = {
    IsLayerChannelReady = function() return ready end,
    RequestLayerAssignment = function(_, candidate)
        requests[#requests + 1] = candidate.identityKey
        return true
    end,
    BroadcastLayerState = function(_, layer)
        broadcasts[#broadcasts + 1] = layer.layerSwapId
        return true
    end,
    BroadcastLayerTransition = function()
        transitions = transitions + 1
        return true
    end,
}

assert(loadfile(root .. "iRC_LayerRegistry.lua"))("iRC", { iRC = addon })
assert(loadfile(root .. "iRC_GuildMap.lua"))("iRC", { iRC = addon })
local map, events = addon.GuildMap, frames[#frames]

local function advance(seconds)
    local target = now + seconds
    while true do
        local first
        for index, timer in ipairs(timers) do
            if timer.at <= target and (not first or timer.at < timers[first].at) then first = index end
        end
        if not first then break end
        local timer = table.remove(timers, first)
        now = timer.at
        timer.callback()
    end
    now = target
end
local function observe(route, npc)
    guids.target = "Creature-0-4621-" .. route .. "-2-100-" .. npc
    return map:ObserveLocalLayer("target", "target")
end
local function evidence(route)
    assert(not observe(route, 1), "one NPC must not confirm a layer")
    assert(not observe(route, 2), "two NPCs must not confirm a layer")
    assert(observe(route, 3), "three public NPCs must start layer assignment outside combat")
end

evidence(111)
assert(#requests == 1 and requests[1] == "4621-111-1415", "confirmed evidence requests a world reference assignment")
assert(not map:GetLocalLayer(), "wait for the assignment lookup before showing a layer")
advance(2)
local layer = assert(map:GetLocalLayer(), "finish assigning the detected layer outside combat")
assert(layer.instanceId == 111 and layer.number == 1, "the detected world reference receives a display number")
assert(layer.provisional == true, "an unanswered bounded lookup remains a local estimate")
assert(#broadcasts == 1, "the detected layer is shared")
assert(map:BroadcastLocalLayer(true), "layer sharing is allowed outside combat")

local function assertBlocked(value, locked)
    combat, lockdown = value, locked or false
    local readsBefore, sendsBefore = guidReads, #broadcasts
    assert(not observe(222, 1), "combat or unknown combat state must block observation")
    assert(guidReads == readsBefore, "blocked scans must not read unit GUIDs")
    assert(not map:BroadcastLocalLayer(true), "blocked state must not share a layer")
    assert(#broadcasts == sendsBefore, "blocked state must not reach the layer transport")
end
assertBlocked(true)
assertBlocked(false, true)
assertBlocked("secret")
assertBlocked("error")
combat, lockdown = false, false
local combatHelper = addon.IsCombatTrafficBlocked
addon.IsCombatTrafficBlocked = nil
local readsBefore = guidReads
assert(not observe(222, 1) and guidReads == readsBefore, "a missing combat helper blocks safely")
addon.IsCombatTrafficBlocked = combatHelper

map:ClearLocalLayer()
evidence(222)
combat = true
advance(2)
assert(not map:GetLocalLayer(), "an assignment that reaches combat must wait")
combat = false
events.scripts.OnEvent(events, "PLAYER_REGEN_ENABLED")
assert(map:GetLocalLayer().instanceId == 222, "pending assignment resumes after combat")

map:ClearLocalLayer()
ready = false
local requestsBefore = #requests
evidence(333)
assert(#requests == requestsBefore and not map:GetLocalLayer(), "wait while the layer channel is unavailable")
ready = true
advance(3)
assert(map:GetLocalLayer().instanceId == 333, "channel readiness resumes assignment and sharing")

map:ClearLocalLayer()
requestsBefore = #requests
assert(not observe(444, 1) and not observe(444, 1) and not observe(444, 1), "repeated NPCs are one vote")
assert(#requests == requestsBefore, "one repeated NPC cannot trigger assignment")
assert(not observe(444, 2) and observe(444, 3), "two additional unique NPCs complete the evidence")
advance(2)
assert(map:GetLocalLayer().instanceId == 444, "unique evidence still completes normally")

identitySecret = true
readsBefore = guidReads
assert(not observe(555, 1) and guidReads == readsBefore, "secret unit identity is skipped before UnitGUID")
identitySecret = false
settings.showLayerPanel = false
map:ClearLocalLayer()
requestsBefore = #requests
local broadcastsBefore = #broadcasts
evidence(555)
advance(2)
assert(#requests == requestsBefore + 1 and map:GetLocalLayer().instanceId == 555
    and #broadcasts > broadcastsBefore, "hidden panels still detect, assign, and share world references")

events.scripts.OnEvent(events, "SHARD_TRANSFER")
assert(transitions == 1 and not map:GetLocalLayer(), "a shard transfer clears the old layer and is shared")
combat = true
events.scripts.OnEvent(events, "SHARD_TRANSFER")
assert(transitions == 1, "a combat-time transfer announcement waits")
combat = false
events.scripts.OnEvent(events, "PLAYER_REGEN_ENABLED")
assert(transitions == 2, "the deferred transfer announcement resumes after combat")

map.UpdatePins = function() end
addon.LayerRegistry:Merge(4621, 1415, {
    { identityKey = "4621-111-1415", preferredNumber = 1, owner = "local paladin", createdAt = time() - 20, observedAt = time() },
})
map:OnLayerRegistryMerged(4621, 1415)
assert(map:ReceiveLayerState({ "LAYER_STATE", "8", "2", "4621", "111", "1415", "4", "", "4621-2" }, "Guild Peer One"))
assert(map:ReceiveLayerState({ "LAYER_STATE", "8", "4", "4621", "111", "1415", "7", "", "4621-4" }, "Guild Peer Two"))
local firstPeer, secondPeer = assert(map:GetUserLayer("Guild Peer One")), assert(map:GetUserLayer("Guild Peer Two"))
assert(firstPeer.number == secondPeer.number and firstPeer.zoneUID ~= secondPeer.zoneUID,
    "shared world references agree despite client-local ZoneUID and reported numbers")

print("PASS: local detection, bounded-lookup fallback, raw guild normalization, sharing, combat/secret guards, channel readiness, unique NPC votes, and transfers")

-- Bind the actual panel and visibility setter to lightweight UI widgets.
local panel, insideInstance
local function widget()
    local item = { scripts = {} }
    function item:SetScript(event, callback) self.scripts[event] = callback end
    function item:SetShown(value) self.shown = value end
    function item:CreateFontString() return widget() end
    function item:EnableMouse() end
    function item:RegisterForDrag() end
    function item:ClearAllPoints() end
    return setmetatable(item, { __index = function(_, method)
        if method:match("^Set") then return function() end end
    end })
end
function CreateFrame(_, name)
    local item = widget()
    if name == "iRCLocalLayerPanel" then panel = item end
    return item
end
function IsInInstance() return insideInstance == true end
readsBefore, requestsBefore, broadcastsBefore = guidReads, #requests, #broadcasts
map:SetLayerPanelShown(true)
assert(panel and panel.shown, "enabling the panel shows the actual layer frame")
map:SetLayerPanelShown(false)
assert(not panel.shown, "disabling the panel hides the actual layer frame")
assert(guidReads == readsBefore and #requests == requestsBefore and #broadcasts == broadcastsBefore,
    "the visibility toggle does not start or stop scans, lookups, or broadcasts")
map:SetLayerPanelShown(true)
insideInstance = true
map:UpdateLocalLayerDisplay()
assert(not panel.shown, "the visible panel remains automatically hidden inside instances")
print("PASS: panel visibility is independent of background world-data collection")

addon.LayerDetectionUnavailable = true
addon.LayerRegistry, addon.LayerPeers, addon.LayerSync = nil, nil, nil
function CreateFrame(_, name)
    assert(name ~= "iRCLocalLayerPanel", "Forever does not create the floating layer panel")
    return createEventFrame()
end
for _, module in ipairs({ "iRC_LayerRegistry.lua", "iRC_LayerPeers.lua", "iRC_LayerSync.lua", "iRC_GuildMap.lua" }) do
    assert(loadfile(root .. module))("iRC", private)
end
assert(not addon.LayerRegistry and not addon.LayerPeers and not addon.LayerSync, "Forever skips layer sharing modules")
map, events = addon.GuildMap, frames[#frames]
assert(not events.events.UPDATE_MOUSEOVER_UNIT and not events.events.NAME_PLATE_UNIT_ADDED
    and not events.events.PLAYER_TARGET_CHANGED and not events.events.SHARD_TRANSFER,
    "Forever does not subscribe to layer-only events")
insideInstance = false
events.scripts.OnEvent(events, "PLAYER_LOGIN")
readsBefore, requestsBefore, broadcastsBefore = guidReads, #requests, #broadcasts
for index, realm in ipairs({ 9321, 2326, 53031, 4312 }) do
    guids.mouseover = "Creature-0-" .. realm .. "-1-100-100-" .. index
    assert(not map:ObserveLocalLayer("mouseover", "mouseover"))
end
assert(not map:RefreshLocalLayerEvidence() and not map:GetLocalLayer() and guidReads == readsBefore
    and #requests == requestsBefore and #broadcasts == broadcastsBefore,
    "obfuscated NPC GUIDs produce no scans, estimates, or network requests")
map:SetLayerPanelShown(false)
assert(settings.showLayerPanel == true, "unsupported controls preserve prior player settings")

function addon:IsGuildConnectionActive() return true end
function addon:GetConnectionRules() return { guildMapEnabled = true } end
function addon:IsGuildMemberName(name) return name == "Guild Peer" end
function addon:AcceptIncomingAddonTraffic() return true end
function addon:IsLowTrafficMode() return false end
function GetInstanceInfo() return "World", "none" end
C_Map.GetPlayerMapPosition = function() return { GetXY = function() return 0.4, 0.5 end } end
local mapPackets = {}
function addon:SendAddonTraffic(_, message)
    mapPackets[#mapPackets + 1] = message
    return true
end
assert(map:BroadcastPosition(true) and #mapPackets == 1 and mapPackets[1] == "MAP_POS\t1\t1415\t4000\t5000",
    "Forever still shares normal guild map positions")
events.scripts.OnEvent(events, "CHAT_MSG_ADDON", addon.Prefix, "MAP_LAYER\t2\t1415\t7\t9321\t1", "GUILD", "Guild Peer")
assert(not map:GetUserLayer("Guild Peer"), "an older client's layer report cannot repopulate the disabled display")
events.scripts.OnEvent(events, "CHAT_MSG_ADDON", addon.Prefix, "MAP_POS\t1\t1415\t4000\t5000", "GUILD", "Guild Peer")
assert(map.positions["guild peer"].x == 0.4, "Forever still receives normal guild map positions")
print("PASS: Forever disables layer scans and estimates while preserving guild position sharing")
