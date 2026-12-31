-- Run from the addon directory. All unit data, clocks, and transports are mocked.
unpack = unpack or table.unpack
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
    function item:SetText(value) self.text = value end
    function item:SetFont(_, size) self.fontSize = size end
    function item:CreateFontString() return widget() end
    function item:EnableMouse() end
    function item:RegisterForDrag() end
    function item:StartMoving() end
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
local sentTo, sentVia
function addon:SendAddonTraffic(_, message, distribution, target)
    mapPackets[#mapPackets + 1] = message
    sentTo, sentVia = target, distribution
    return true
end
assert(map:BroadcastPosition(true) and #mapPackets == 1 and mapPackets[1] == "MAP_POS\t1\t1415\t4000\t5000",
    "Forever still shares normal guild map positions")
events.scripts.OnEvent(events, "CHAT_MSG_ADDON", addon.Prefix, "MAP_LAYER\t2\t1415\t7\t9321\t1", "GUILD", "Guild Peer")
assert(not map:GetUserLayer("Guild Peer"), "an older client's layer report cannot repopulate the disabled display")
events.scripts.OnEvent(events, "CHAT_MSG_ADDON", addon.Prefix, "MAP_POS\t1\t1415\t4000\t5000", "GUILD", "Guild Peer")
assert(map.positions["guild peer"].x == 0.4, "Forever still receives normal guild map positions")
print("PASS: Forever skips the old shared layer reader and preserves guild position sharing")

-- Enable the new local reader on the same client with sharing still disabled.
addon.GameBuild = "71091"
assert(loadfile(root .. "Localization/enUS.lua"))("iRC", private)
assert(loadfile(root .. "iRC_LocalLayer.lua"))("iRC", private)
assert(loadfile(root .. "iRC_LayerPanel.lua"))("iRC", private)
GameFontNormalLarge = { GetFont = function() return "Fonts\\FRIZQT__.TTF" end }
function CreateFrame(kind, name)
    if kind == "Frame" and not name then return createEventFrame() end
    local item = widget()
    if name == "iRCLocalLayerPanel" then panel = item end
    return item
end
local worldMap, otherZoneUnit = 1415, nil
C_Map.GetBestMapForUnit = function(unit) return unit == otherZoneUnit and 1416 or worldMap end
C_ChatInfo = { RegisterAddonMessagePrefix = function() return 0 end }
local layerPoll, initialQuotaTicker
C_Timer.NewTicker = function(delay, callback)
    local ticker = { run = callback, Cancel = function(self) self.cancelled = true end }
    if delay == 20 then layerPoll = callback else
        assert(delay == 1)
        initialQuotaTicker = ticker
    end
    return ticker
end
timers, guids = {}, {}
assert(loadfile(root .. "iRC_GuildMap.lua"))("iRC", private)
map, events = addon.GuildMap, frames[#frames]
local function fire(event, ...)
    assert(events.events[event], event .. " must be registered")
    events.scripts.OnEvent(events, event, ...)
end
fire("PLAYER_LOGIN")
fire("ADDON_LOADED", addon.Name)
fire("PLAYER_ENTERING_WORLD")
assert(panel.value.text == "Layer 1?" and panel.value.fontSize == 14,
    "login immediately shows a compact provisional visit without an NPC")
advance(1.3)
assert(panel.shown and panel.value.text == "Layer 1?" and #addon.LocalLayerReader:GetReading(worldMap).entry.guidOrder == 0)
guids.mouseover = secretValue
fire("UPDATE_MOUSEOVER_UNIT")
guids.softfriend = "Player-0-123"
fire("PLAYER_SOFT_FRIEND_CHANGED")
guids.softfriend = "Creature-0-9321-1-8001-100-1"
otherZoneUnit = "softfriend"
fire("PLAYER_SOFT_FRIEND_CHANGED")
assert(#addon.LocalLayerReader:GetReading(worldMap).entry.guidOrder == 0, "secret, player, and neighboring zone GUIDs provide no evidence")
otherZoneUnit = nil
function UnitPlayerControlled() return true end
fire("PLAYER_SOFT_FRIEND_CHANGED")
assert(#addon.LocalLayerReader:GetReading(worldMap).entry.guidOrder == 0, "a player-controlled NPC cannot establish the layer")
function UnitPlayerControlled() return false end
fire("PLAYER_SOFT_FRIEND_CHANGED")
assert(panel.value.text == "Layer 1?", "one valid NPC establishes a provisional local visit")
guids.target = guids.softfriend
guids.mouseover = guids.target
assert(not map:GetLocalLayer() and not map:BroadcastLocalLayer(true),
    "local readings remain separate from shareable world references")
readsBefore, requestsBefore, broadcastsBefore = guidReads, #requests, #broadcasts
fire("PLAYER_TARGET_CHANGED")
fire("UPDATE_MOUSEOVER_UNIT")
assert(guidReads > readsBefore and #addon.LocalLayerReader:GetReading(worldMap).entry.guidOrder == 1,
    "duplicate observations cannot add a second NPC to the current visit")

fire("SHARD_TRANSFER")
fire("PLAYER_ENTERING_WORLD")
assert(panel.value.text == "Layer 2 · New", "a transfer immediately advances the visit without an NPC")
advance(3.3)
assert(panel.value.text == "Layer 2 · New" and #addon.LocalLayerReader:GetReading(worldMap).entry.guidOrder == 0,
    "pre-transfer NPCs cannot confirm the new reading")
guids.nameplate1 = "Vehicle-0-9321-1-8003-100-3"
C_NamePlate = { GetNamePlates = function() return {{ namePlateUnitToken = "nameplate1" }} end }
assert(map:RefreshLocalLayerEvidence() and panel.value.text == "Layer 2 · New",
    "one fresh nameplate confirms the post-transfer reading")
advance(1.6)
assert(panel.value.text == "Layer 2 · New", "the status stays for five seconds after the transfer")
advance(0.15)
assert(panel.value.text == "Layer 2?", "the panel returns to the provisional number without a new unit event")
assert(#requests == requestsBefore and #broadcasts == broadcastsBefore and transitions == 2,
    "the new reader sends no layer queries, observations, or transitions")
local rows = addon.LocalLayerReader:GetLayerReferenceRows(worldMap, now)
assert(#rows == 2 and rows[1].number == 1 and rows[2].number == 2 and rows[1].matches[2] and rows[2].matches[1],
    "references link potential matches even when the LayerSwap IDs differ")
assert(#addon.LocalLayerReader:GetLayerReferenceRows(worldMap + 1, now) == 0
    and #addon.LocalLayerReader:GetLayerReferenceRows(worldMap, now + 3601) == 0,
    "comparison includes only recent references from the requested zone")

local swapActions = {}
local layerSwapLoaded, layerSwapVersion, restricted = false, "1.14.83", true
C_AddOns = {
    IsAddOnLoaded = function(name) return name == "LayerSwap" and layerSwapLoaded end,
    GetAddOnMetadata = function() return layerSwapVersion end,
}
C_ChatInfo.AreOutgoingAddonChatMessagesRestricted = function() return restricted end
C_ChatInfo.SendAddonMessage = function() error("iRC must not send LayerSwap requests itself") end
C_FriendList = {
    SendWho = function() error("LayerSwap owns the player search") end,
    GetNumWhoResults = function() return 0 end,
    GetWhoInfo = function() end,
}
function LayerSwap_SwapKey() error("The swap binding can open General chat on a retry") end
SlashCmdList = { LAYERSWAP = function(action) swapActions[#swapActions + 1] = action end }
assert(loadfile(root .. "iRC_Commands.lua"))("iRC", private)
local report, originalPrint = {}, addon.Print
function addon:Print(message) report[#report + 1] = message end
SlashCmdList.IRC("layers")
addon.Print = originalPrint
assert(report[1] == addon.L.LAYER_WORLD_REFERENCES_ZONE
    and report[2] == "Layer 1 - 9321-1-1415 [LayerSwap 9321-8001] (1 NPC observations) (shared reference with Layer 2)"
    and report[3] == "Layer 2 - 9321-1-1415 [LayerSwap 9321-8003] (1 NPC observations) (shared reference with Layer 1)"
    and report[4] == addon.L.LAYER_WORLD_REFERENCE_LIMIT and #report == 4,
    "the layers command shows both references from each NPC and explains possible matches")
local function clickSwap()
    panel.scripts.OnMouseDown(panel, "LeftButton")
    panel.scripts.OnMouseUp(panel, "LeftButton")
end
local tooltipLines, tooltipLineCount = {}, 0
GameTooltip = {
    SetOwner = function() tooltipLines, tooltipLineCount = {}, 0 end,
    SetText = function() end,
    AddLine = function(_, line)
        tooltipLineCount = tooltipLineCount + 1
        tooltipLines[line] = tooltipLineCount
    end,
    Show = function() end,
}
panel.scripts.OnEnter(panel)
clickSwap()
assert(tooltipLines[addon.L.LAYER_SWAP_REQUIRES_ADDON] and not tooltipLines[addon.L.LAYER_SWAP_CLICK]
    and not tooltipLines[addon.L.LAYER_SWAP_AUTOMATION_DESC] and #swapActions == 0 and not panel.swapQuota.shown,
    "without LayerSwap, the tooltip shows only the swap requirement and clicking does nothing")
layerSwapLoaded, layerSwapVersion = true, "1.11"
clickSwap()
assert(#swapActions == 0, "an older chat-based version cannot request a swap from iRC")
layerSwapVersion, restricted = "1.14.83", false
clickSwap()
assert(#swapActions == 0, "clients without LayerSwap's quiet search route cannot open a draft")
restricted = true
panel.scripts.OnEnter(panel)
clickSwap()
assert(tooltipLines[addon.L.LAYER_SWAP_CLICK] and not tooltipLines[addon.L.LAYER_SWAP_REQUIRES_ADDON]
    and table.concat(swapActions, ",") == "swap",
    "a compatible loaded addon offers the quiet swap command only")
assert(tooltipLines[addon.L.LAYER_LOCAL_READING_DESC] < tooltipLines[addon.L.LAYER_SWAP_TOOLTIP_HEADER]
    and tooltipLines[addon.L.LAYER_WORLD_DATA_HEADER] < tooltipLines["9321-1-1415"]
    and tooltipLines["9321-1-1415"] < tooltipLines[addon.L.LAYER_WORLD_COMPARE_COMMAND]
    and tooltipLines[addon.L.LAYER_SWAP_TOOLTIP_HEADER] < tooltipLines[addon.L.LAYER_SWAP_CLICK]
    and tooltipLines[addon.L.LAYER_SWAP_CLICK] < tooltipLines[addon.L.LAYER_SWAP_AUTOMATION_DESC]
    and tooltipLines[addon.L.LAYER_SWAP_AUTOMATION_DESC] < tooltipLines[addon.L.LAYER_LOCAL_COMPARE_HEADER]
    and tooltipLines[addon.L.LAYER_LOCAL_COMPARE_DESC] < tooltipLines[addon.L.LAYER_PANEL_CONTROLS_HEADER]
    and tooltipLines[addon.L.LAYER_PANEL_CONTROLS_HEADER] < tooltipLines[addon.L.LAYER_PANEL_VISIBILITY],
    "the tooltip groups swap, matching, and panel controls below the current reading")
local zoneRecord = { start = time() - 747, moves = {} }
for index = 1, 7 do zoneRecord.moves[index] = zoneRecord.start + index - 1 end
LayerSwapDB = { limit = { who = addon:GetPlayerName(), zones = { [tostring(worldMap)] = zoneRecord } } }
local ticker = initialQuotaTicker
C_Timer.NewTicker = function(delay, callback)
    assert(delay == 1)
    ticker = { run = callback, Cancel = function(self) self.cancelled = true end }
    return ticker
end
local tooltipOwned = true
GameTooltip.IsOwned = function(_, owner) return tooltipOwned and owner == panel end
function panel:IsShown() return self.shown end
panel.scripts.OnEnter(panel)
assert(panel.swapQuota.shown and panel.swapQuota.text == addon.L.LAYER_SWAP_QUOTA_TIMER:format(3, 10, 47, 33)
    and tooltipLines[addon.L.LAYER_SWAP_QUOTA_RESET:format(47, 33)],
    "partial usage shows the available swaps and reset")
tooltipOwned = false
advance(1)
ticker.run()
assert(panel.swapQuota.text == addon.L.LAYER_SWAP_QUOTA_TIMER:format(3, 10, 47, 32),
    "the panel countdown runs without hovering")
for index = 8, 10 do zoneRecord.moves[index] = time() end
ticker.run()
assert(panel.swapQuota.text == addon.L.LAYER_SWAP_QUOTA_TIMER:format(0, 10, 47, 32),
    "new recorded swaps immediately reduce the available count")
tooltipOwned = true
panel.scripts.OnEnter(panel)
assert(tooltipLines[addon.L.LAYER_SWAP_ZONE_COOLDOWN:format(47, 32)]
    and not tooltipLines[addon.L.LAYER_SWAP_CLICK], "the tooltip shows the current zone's recorded cooldown")
clickSwap()
assert(#swapActions == 1, "an exhausted zone does not send another LayerSwap request")
advance(1)
ticker.run()
assert(tooltipLines[addon.L.LAYER_SWAP_ZONE_COOLDOWN:format(47, 31)], "the countdown updates while hovering")
local compatible, otherZoneCooldown = addon.LayerPanelActions:GetSwapAvailability(worldMap + 1)
assert(compatible and not otherZoneCooldown, "another zone has its own swap limit")
local otherQuota, otherReset = addon.LayerPanelActions:GetSwapQuota(worldMap + 1)
assert(otherQuota == 10 and not otherReset, "unused zones have all ten swaps available")
layerSwapVersion = "1.14.84"
assert(select(2, addon.LayerPanelActions:GetSwapAvailability(worldMap)) == nil,
    "an unverified LayerSwap version keeps control of its cooldown")
assert(addon.LayerPanelActions:GetSwapQuota(worldMap) == nil,
    "an unverified version cannot provide the verified quota")
layerSwapVersion = "1.14.83"
zoneRecord.start = time() - 3599
advance(1)
ticker.run()
assert(not ticker.cancelled and tooltipLines[addon.L.LAYER_SWAP_CLICK]
    and panel.swapQuota.text == addon.L.LAYER_SWAP_QUOTA:format(10, 10),
    "after the cooldown all ten swaps return and the panel continues monitoring")
zoneRecord.hold = time() + 135
assert(select(2, addon.LayerPanelActions:GetSwapAvailability(worldMap)) == addon.L.LAYER_SWAP_ZONE_COOLDOWN:format(2, 15),
    "a confirmed LayerSwap hold also shows its remaining time")
ticker.run()
assert(panel.swapQuota.text == addon.L.LAYER_SWAP_QUOTA_TIMER:format(0, 10, 2, 15),
    "a confirmed hold supplies the panel countdown")
zoneRecord.unsure = true
assert(select(2, addon.LayerPanelActions:GetSwapAvailability(worldMap)) == nil,
    "an uncertain LayerSwap hold does not block requests")
local oldTicker = ticker
map:SetLayerPanelShown(false)
assert(oldTicker.cancelled, "hiding the panel stops its quota ticker")
map:SetLayerPanelShown(true)
assert(ticker ~= oldTicker and not ticker.cancelled, "showing the panel restarts the quota ticker")
LayerSwapDB, C_Timer.NewTicker = nil, nil
map:SetLayerPanelShown(false)
map:SetLayerPanelShown(true)
assert(not panel.swapQuota.shown, "the panel hides the quota while its saved data is unavailable")
GameTooltip = nil
panel.scripts.OnMouseDown(panel, "LeftButton")
panel.scripts.OnDragStart(panel)
panel.scripts.OnMouseUp(panel, "LeftButton")
assert(#swapActions == 1, "dragging the panel never requests a swap")

local phase, peerShard, partySize = nil, false, 1
function IsInRaid() return false end
function GetNumSubgroupMembers() return partySize end
function UnitIsVisible(unit) return unit == "party1" end
function UnitInPartyShard(unit) return unit == "player" or peerShard end
function UnitPhaseReason() return phase end
function UnitName(unit)
    if unit == "party1" then return "Nearby", "Peer" end
    return "Local", "Paladin"
end
assert(map:RefreshLayerGroup())
local function confirmation(kind, request, number, recipient)
    fire("CHAT_MSG_ADDON", "iRCShardV1",
        table.concat({ kind, worldMap, request, number, recipient or "" }, "\t"), "PARTY", "Nearby Peer")
end
local own = addon:NormalizeName(addon:GetPlayerName())
local messagesBefore = #mapPackets
panel.scripts.OnEnter(panel)
panel.scripts.OnEnter(panel)
assert(#mapPackets == messagesBefore + 1 and mapPackets[#mapPackets]:match("^SHARD_CHECK_REQUEST"),
    "hover asks the group once per cooldown")
confirmation("SHARD_CHECK_REPLY", 1, 1, own)
advance(1.1)
assert(panel.value.text == "Layer 2?" and addon.LocalLayerReader:GetReading(worldMap).entry.number == 2
    and #mapPackets == messagesBefore + 1,
    "a reply from another shard cannot change the layer number")
advance(15)
panel.scripts.OnEnter(panel)
peerShard, phase = true, 1
confirmation("SHARD_CHECK_REPLY", 2, 1, own)
phase = nil
confirmation("SHARD_CHECK_REPLY", 1, 1, own)
assert(not addon.LocalLayerReader:GetReading(worldMap).peerConfirmed)
confirmation("SHARD_CHECK_REPLY", 2, 1, own)
advance(1.1)
assert(panel.value.text == "Layer 1" and addon.LocalLayerReader:GetReading(worldMap).entry.number == 1
    and addon.LocalLayerReader:GetReading(worldMap).peerConfirmed
    and mapPackets[#mapPackets]:match("^SHARD_CHECK_RESULT"),
    "same-layer iRC peers agree on a number and distribute it back to participants")

worldMap = 1416
fire("ZONE_CHANGED_NEW_AREA")
assert(panel.value.text == "Layer 1?", "a different zone begins a new provisional visit")
combat = true
readsBefore = guidReads
advance(1.3)
fire("PLAYER_TARGET_CHANGED")
assert(guidReads == readsBefore, "no layer GUIDs are read in combat")
combat, insideInstance = false, true
map:UpdateLocalLayerDisplay()
assert(not panel.shown and not map:RefreshLocalLayerEvidence(), "the local reader is hidden in instances")
insideInstance = false
map:SetLayerPanelShown(false)
assert(not panel.shown and not map:RefreshLocalLayerEvidence(), "a hidden Forever panel does not scan")
map:SetLayerPanelShown(true)
assert(panel.shown, "the personal visibility toggle restores the local panel")

local lateMapReader = addon.LocalLayerReader
lateMapReader:Reset(nil, now, "world")
lateMapReader:Reset(nil, now, "transfer")
lateMapReader:Reset(1416, now + 2, "zone")
assert(lateMapReader:GetStatus(1416, now + 2) == "new", "a delayed player map creates the provisional transfer visit")
assert(lateMapReader:Observe(1416, "late1", 1, now + 4) and lateMapReader:GetStatus(1416, now + 4) == "new")

partySize = 0
assert(map:RefreshLayerGroup())
local visibleUnit = "mouseover"
local friendly, attackable = true, false
function UnitIsPlayer(unit) return unit == visibleUnit end
function UnitIsVisible(unit) return unit == visibleUnit end
function UnitIsFriend(player, unit) return player == "player" and unit == visibleUnit and friendly end
function UnitCanAttack(player, unit) return player == "player" and unit == visibleUnit and attackable end
local unitName = UnitName
function UnitName(unit)
    if unit == visibleUnit then return "Nearby", "Peer" end
    return unitName(unit)
end
local function whisperConfirmation(kind, request, number, sender, recipient)
    fire("CHAT_MSG_ADDON", "iRCShardV1",
        table.concat({ kind, worldMap, request, number, recipient or "" }, "\t"), "WHISPER", sender)
end

local packetsBefore = #mapPackets
friendly = false
fire("UPDATE_MOUSEOVER_UNIT")
whisperConfirmation("SHARD_CHECK_REQUEST", 19, 1, "Nearby Peer")
assert(#mapPackets == packetsBefore, "iRC neither asks nor replies to a non-friendly player")
friendly, attackable = true, true
fire("UPDATE_MOUSEOVER_UNIT")
assert(#mapPackets == packetsBefore, "an attackable player cannot be asked even if friendly")
attackable = secretValue
fire("UPDATE_MOUSEOVER_UNIT")
assert(#mapPackets == packetsBefore, "unreadable hostility cannot open a comparison")
attackable = false
fire("UPDATE_MOUSEOVER_UNIT")
local checkID = tonumber(mapPackets[#mapPackets]:match("^SHARD_CHECK_REQUEST\t%d+\t(%d+)"))
assert(checkID and sentVia == "WHISPER" and sentTo == "Nearby-Peer" and #mapPackets == packetsBefore + 1,
    "hovering an ungrouped player uses a directed addon message to the visible character")
fire("UPDATE_MOUSEOVER_UNIT")
whisperConfirmation("SHARD_CHECK_REPLY", checkID, 1, "Different Player", own)
advance(1.1)
assert(#mapPackets == packetsBefore + 1 and not lateMapReader:GetReading(worldMap).peerConfirmed,
    "an unrelated sender cannot confirm the check and repeated hovers are throttled")

visibleUnit = "nameplate1"
packetsBefore = #mapPackets
whisperConfirmation("SHARD_CHECK_REQUEST", 20, 1, "Nearby Peer")
assert(#mapPackets == packetsBefore + 1 and sentTo == "Nearby-Peer"
    and mapPackets[#mapPackets]:match("^SHARD_CHECK_REPLY"), "an ungrouped player can answer through a visible nameplate")
friendly = false
whisperConfirmation("SHARD_CHECK_RESULT", 20, 1, "Nearby Peer")
assert(not lateMapReader:GetReading(worldMap).peerConfirmed, "a peer must still be friendly when the result arrives")
friendly, visibleUnit = true, nil
whisperConfirmation("SHARD_CHECK_RESULT", 20, 1, "Nearby Peer")
assert(not lateMapReader:GetReading(worldMap).peerConfirmed, "a peer must still be visible when the result arrives")
visibleUnit = "nameplate1"
whisperConfirmation("SHARD_CHECK_RESULT", 20, 1, "Nearby Peer")
assert(lateMapReader:GetReading(worldMap).peerConfirmed, "a completed exchange marks the layer number as matched")

advance(30)
guids = {}
fire("SHARD_TRANSFER")
advance(3.2)
assert(lateMapReader:Observe(worldMap, "afterMove1", 1, now))
visibleUnit = "target"
fire("PLAYER_TARGET_CHANGED")
checkID = tonumber(mapPackets[#mapPackets]:match("^SHARD_CHECK_REQUEST\t%d+\t(%d+)"))
whisperConfirmation("SHARD_CHECK_REPLY", checkID, 1, "Nearby Peer", own)
advance(1.1)
assert(panel.value.text == "Layer 1 · New" and lateMapReader:GetReading(worldMap).entry.number == 1
    and sentTo == "Nearby-Peer"
    and mapPackets[#mapPackets]:match("^SHARD_CHECK_RESULT"),
    "targeting a visible player matches the lower layer number and sends the agreement back")
visibleUnit = nil

addon.GameBuild = "70959"
assert(loadfile(root .. "iRC_LocalLayer.lua"))("iRC", private)
local reader = addon.LocalLayerReader
reader:Reset(1415, 0, "world")
assert(reader:Observe(1415, "a", 9, 1, "9-1-1415", "9-8002"))
assert(not reader:Observe(1415, "a", 9, 2))
assert(not reader:Observe(1415, "b", 9, 2, "9-1-1415", "9-8001"))
local status, number = reader:GetStatus(1415, 2)
assert(status == "current" and number == 1, "older readable builds assign a local number from one NPC")
local pairedReferences = reader:GetLayerReferenceRows(1415, 2)[1].references
assert(#pairedReferences == 1 and pairedReferences[1].world == "9-1-1415"
    and table.concat(pairedReferences[1].layerSwapIds, ", ") == "9-8001, 9-8002",
    "multiple LayerSwap IDs are grouped under their shared world reference")
reader:Reset(1415, 3, "transfer")
assert(not reader:Observe(1415, "b", 9, 6), "old NPC evidence is ignored during a move")
assert(reader:Observe(1415, "c", 20, 6))
assert(select(2, reader:GetStatus(1415, 6)) == 2, "a different readable reference receives the next local number")
assert(reader:GetStatus(1415, 11) == "current", "the changed status expires five seconds after the fresh reading")
reader:Reset(1416, 8, "zone")
assert(reader:Observe(1416, "e", 20, 9))
assert(select(2, reader:GetStatus(1416, 9)) == 1, "local numbers are scoped to the zone")
print("PASS: Forever reads layer changes, delegates swaps, and matches layer numbers with visible iRC peers")

local grouped, hosting, hostOptionClicks = false, true, 0
function IsInGroup() return grouped end
LayerSwapOptionHost = {
    get = function() return hosting end,
    SetChecked = function(self, checked) self.checked = checked end,
    GetScript = function(_, event)
        assert(event == "OnClick")
        return function(self)
            hostOptionClicks = hostOptionClicks + 1
            hosting = self.checked
        end
    end,
}
fire("PLAYER_ENTERING_WORLD", true, false)
advance(0)
assert(hostOptionClicks == 0, "hosting is opted in per account")
settings.disableLayerSwapHostOnLogin = true
fire("PLAYER_ENTERING_WORLD", false, true)
advance(0)
assert(hostOptionClicks == 0, "a reload does not change hosting")
fire("PLAYER_ENTERING_WORLD", true, false)
assert(hostOptionClicks == 0, "wait until login handlers finish")
advance(0)
assert(hostOptionClicks == 1 and not hosting and #swapActions == 1,
    "an opted-in solo login uses the Host checkbox without the slash command's status report")
fire("PLAYER_ENTERING_WORLD", true, false)
advance(0)
assert(hostOptionClicks == 1, "hosting is changed only once per login")

grouped, hosting = true, true
fire("SHARD_TRANSFER")
advance(0)
assert(hostOptionClicks == 1 and hosting, "a shard jump cannot change hosting while in the swap group")
grouped, combat = false, true
fire("GROUP_LEFT")
advance(0)
assert(hostOptionClicks == 1 and hosting, "leaving the group in combat defers the shard check")
combat = false
fire("PLAYER_REGEN_ENABLED")
advance(0)
assert(hostOptionClicks == 2 and not hosting, "a pending shard check runs once when solo and out of combat")
fire("GROUP_LEFT")
advance(0)
assert(hostOptionClicks == 2, "an unrelated group exit does not repeat the command")
fire("SHARD_TRANSFER")
advance(0)
assert(hostOptionClicks == 2, "a solo shard jump skips the Host checkbox while hosting is already off")
hosting = true
fire("SHARD_TRANSFER")
advance(0)
assert(hostOptionClicks == 3 and not hosting, "a solo shard jump turns hosting off after the event")

grouped, hosting = true, true
fire("SHARD_TRANSFER")
advance(0)
settings.disableLayerSwapHostOnLogin = false
grouped = false
fire("GROUP_LEFT")
advance(0)
assert(hostOptionClicks == 3 and hosting, "disabling the setting clears a pending shard check")

assert(loadfile(root .. "iRC_LayerPanel.lua"))("iRC", private)
settings.disableLayerSwapHostOnLogin = true
grouped = true
addon.LayerPanelActions:ScheduleHostOffAtLogin(true)
advance(0)
assert(hostOptionClicks == 3 and hosting, "a grouped login does not remove any LayerSwap guests")
assert(#swapActions == 1, "only requesting the swap calls a LayerSwap slash command")
print("PASS: LayerSwap hosting switches off quietly after opted-in solo logins and shard jumps")

local popup, groupedGUID, accepts, leaves, declines = false, nil, 0, 0, 0
local swapMessages = {}
function addon:Print(message) swapMessages[#swapMessages + 1] = message end
local chatColor, resetColor = addon.Colors.iRC, addon.Colors.Reset
local requestMessage = chatColor .. "Requesting a new layer through |cff7fd4ffLayerSwap"
    .. resetColor .. chatColor .. "." .. resetColor
local swapCommand = SlashCmdList.LAYERSWAP
local messageAtSearch
SlashCmdList.LAYERSWAP = function(action)
    messageAtSearch = swapMessages[#swapMessages]
    swapCommand(action)
end
local inviterGUID = "Player-1-0000ABCD"
local otherGUID = "Player-1-0000EF01"
function StaticPopup_Visible(which)
    if which == "PARTY_INVITE" and popup then return 1 end
end
function StaticPopup_Hide(which)
    assert(which == "PARTY_INVITE")
    popup = false
end
function AcceptGroup() accepts = accepts + 1 end
function DeclineGroup()
    declines = declines + 1
    fire("PARTY_INVITE_CANCEL")
end
C_PartyInfo = {
    IsGUIDInGroup = function(guid, category)
        assert(category == 1)
        return guid == groupedGUID
    end,
    LeaveParty = function(category)
        assert(category == 1 and grouped)
        leaves = leaves + 1
        grouped, groupedGUID = false, nil
        fire("GROUP_LEFT", 1)
    end,
}
local function invite(guid, questSession)
    popup = true
    fire("PARTY_INVITE_REQUEST", "Nearby Peer", false, false, false, true, true, false, guid, questSession == true)
end
local function join(guid, category)
    grouped, groupedGUID = true, guid
    fire("GROUP_JOINED", category or 1)
end
local function resetParty()
    popup, grouped, groupedGUID = false, false, nil
    fire("GROUP_LEFT", 1)
    advance(0)
end

resetParty()
invite(inviterGUID)
advance(0)
join(inviterGUID)
fire("SHARD_TRANSFER")
advance(0)
assert(accepts == 0 and leaves == 0 and declines == 0, "ordinary invites and shard changes do not automate grouping")
assert(#swapMessages == 0, "ordinary grouping does not print swap messages")

resetParty()
clickSwap()
assert(#swapMessages == 1 and messageAtSearch == requestMessage,
    "iRC announces the request in its own color, with LayerSwap in blue, before the search starts")
advance(9.9)
invite(inviterGUID)
advance(0)
assert(accepts == 1 and leaves == 0, "one invite is accepted inside the ten-second window")
assert(#swapMessages == 2 and swapMessages[2] == chatColor .. addon.L.LAYER_SWAP_ACCEPTING .. resetColor)
join(inviterGUID)
advance(0)
assert(not popup and leaves == 0, "joining clears the invite popup and waits for the transfer")
fire("SHARD_TRANSFER")
fire("SHARD_TRANSFER")
advance(0)
assert(leaves == 1 and not grouped, "the matching swap party is left once on the same tick as the confirmed transfer")
assert(#swapMessages == 4 and swapMessages[3] == chatColor .. addon.L.LAYER_SWAP_CONFIRMED .. resetColor
    and swapMessages[4] == chatColor .. addon.L.LAYER_SWAP_LEAVING .. resetColor,
    "the confirmed swap prints each stage in order, once, in iRC's chat color")

invite(otherGUID)
advance(0)
assert(declines == 1 and not popup and accepts == 1, "an extra invite after the automatic leave is declined and hidden")
invite(inviterGUID)
advance(0)
assert(declines == 2 and not popup and #swapMessages == 5
    and swapMessages[5] == chatColor .. addon.L.LAYER_SWAP_DECLINED_EXTRA .. resetColor,
    "multiple extra invites are declined with one status message")
invite(otherGUID)
invite(inviterGUID, true)
advance(0)
assert(declines == 2 and popup, "a replacement quest-sync invite is left alone")
popup = false
fire("PARTY_INVITE_CANCEL")
invite(otherGUID)
popup = false
fire("PARTY_INVITE_CANCEL")
advance(0)
assert(declines == 2, "cancelled extra invites cannot be declined later")

clickSwap()
advance(10.1)
invite(inviterGUID)
advance(0)
join(inviterGUID)
fire("SHARD_TRANSFER")
advance(0)
assert(accepts == 1 and leaves == 1, "late invites and their manually joined groups stay manual")
assert(#swapMessages == 6 and swapMessages[6] == requestMessage,
    "a late invite does not add messages after the request")

resetParty()
clickSwap()
invite(inviterGUID)
popup = false
fire("PARTY_INVITE_CANCEL")
advance(0)
assert(accepts == 1, "a withdrawn or declined invite cannot be accepted")
invite(inviterGUID)
advance(0)
join(otherGUID)
fire("SHARD_TRANSFER")
advance(0)
assert(accepts == 2 and leaves == 1 and grouped, "a different party is never left")

resetParty()
clickSwap()
invite(inviterGUID)
advance(0)
join(inviterGUID)
resetParty()
join(inviterGUID)
fire("SHARD_TRANSFER")
advance(0)
assert(accepts == 3 and leaves == 1 and grouped, "rejoining the same player later does not reuse an old swap")

resetParty()
invite(inviterGUID)
clickSwap()
advance(0)
assert(accepts == 3, "a swap click does not accept an invite that was already open")

resetParty()
advance(10.1)
clickSwap()
invite(inviterGUID)
advance(0)
join(inviterGUID)
fire("SHARD_TRANSFER")
advance(0)
assert(accepts == 4 and leaves == 2)
clickSwap()
invite(otherGUID)
advance(0)
assert(accepts == 5 and declines == 2, "a new swap request immediately overrides the decline window")
join(otherGUID)
fire("SHARD_TRANSFER")
advance(0)
assert(leaves == 3)
advance(5.1)
invite(inviterGUID)
advance(0)
assert(declines == 2 and popup, "invites after the five-second cleanup window remain manual")
resetParty()

print("PASS: only a recent Layer Panel request accepts an invite and leaves its swap party on transfer")
print("PASS: the post-swap decline window handles extra, replacement, cancelled and expired invites without blocking a new swap request.")

do
    -- Exercise the production panel with two different visit histories and a
    -- return to the first, using the same reader instance as the Guild Map.
    worldMap = 15000
    lateMapReader:Reset(worldMap, now, "zone")
    advance(1.1)
    local firstNPC, secondNPC = "Creature-0-135-1-42-200-100", "Creature-0-246-1-84-201-101"
    lateMapReader:Observe(worldMap, firstNPC, 135, now, "135-1-15000")
    lateMapReader:Observe(worldMap, secondNPC, 246, now, "246-1-15000")
    map:UpdateLocalLayerDisplay()
    assert(panel.value.text == "Layer 1?")
    lateMapReader:Reset(worldMap, now, "transfer")
    advance(3.2)
    lateMapReader:Observe(worldMap, "Creature-0-135-1-42-200-300", 135, now, "135-1-15000")
    map:UpdateLocalLayerDisplay()
    assert(panel.value.text == "Layer 2 · New")
    advance(9)
    lateMapReader:Reset(worldMap, now, "transfer")
    advance(3.2)
    lateMapReader:Observe(worldMap, firstNPC, 135, now, "135-1-15000")
    lateMapReader:Observe(worldMap, secondNPC, 246, now, "246-1-15000")
    map:UpdateLocalLayerDisplay()
    assert(panel.value.text == "Layer 1 · Back", "the recognized visit displays the original number")
    advance(5.1)
    assert(panel.value.text == "Layer 1", "the return announcement expires without another NPC event")
end

do
    worldMap, guids, C_NamePlate = 15001, {}, nil
    fire("ZONE_CHANGED_NEW_AREA")
    assert(panel.value.text == "Layer 1?" and #lateMapReader:GetReading(worldMap).entry.guidOrder == 0)
    fire("SHARD_TRANSFER")
    assert(panel.value.text == "Layer 2 · New")
    advance(25)
    assert(layerPoll, "the low-frequency fallback scan starts at login")
    layerPoll()
    assert(panel.value.text == "Layer 2?" and #lateMapReader:GetReading(worldMap).entry.guidOrder == 0,
        "no nameplates or NPCs cannot stall a provisional visit")
    fire("SHARD_TRANSFER")
    assert(panel.value.text == "Layer 3 · New")
    local entries = lateMapReader:GetLayerReferenceRows(worldMap, now)
    assert(#entries == 3 and entries[3].npcCount == 0 and #entries[3].references == 0,
        "unobserved visits retain independent provisional numbers")

    worldMap = nil
    fire("SHARD_TRANSFER")
    assert(panel.value.text == "Layer changed", "a transfer with an unavailable map still shows its status")
    advance(25)
    assert(panel.value.text == "Layer ?", "the missing-map fallback does not get stuck detecting")
    worldMap = 15002
    layerPoll()
    assert(panel.value.text == "Layer 1?" and #lateMapReader:GetReading(worldMap).entry.guidOrder == 0,
        "a map becoming readable after the scheduled scans recovers through the fallback ticker")
    visibleUnit = "target"
    guids.target = "Creature-0-357-1-12-500-001"
    advance(1.1)
    assert(map:RefreshLocalLayerEvidence() and #lateMapReader:GetReading(worldMap).entry.guidOrder == 1,
        "a later target can add evidence even without nameplates")
    visibleUnit = nil
    print("PASS: provisional visits advance without NPCs, nameplates or an immediately available map.")
end

do
    -- A single successful swap may emit multiple shard/world/zone events,
    -- and the map can temporarily report a continent or no map at all.
    worldMap, guids, C_NamePlate = 15003, {}, nil
    fire("ZONE_CHANGED_NEW_AREA")
    local zone = worldMap
    local first = assert(lateMapReader:GetReading(zone))
    assert(first.entry.number == 1)
    advance(1.2)
    lateMapReader:Observe(zone, "azshara-npc-1", 1, now)
    lateMapReader:Observe(zone, "azshara-npc-2", 1, now)
    fire("SHARD_TRANSFER")
    local second = assert(lateMapReader:GetReading(zone))
    assert(second.entry.number == 2)
    fire("SHARD_TRANSFER")
    advance(0.2)
    fire("SHARD_TRANSFER")
    assert(lateMapReader:GetReading(zone) == second, "duplicate transfers must keep the original visit")
    advance(12)
    fire("PLAYER_ENTERING_WORLD")
    assert(lateMapReader:GetReading(zone) == second, "even a delayed same-zone world event must keep the visit")

    worldMap = nil
    fire("ZONE_CHANGED_NEW_AREA")
    fire("PLAYER_ENTERING_WORLD")
    assert(lateMapReader:GetReading(zone) == second, "temporarily unavailable map must preserve session history")
    local getMapInfo = C_Map.GetMapInfo
    C_Map.GetMapInfo = function(id)
        if id == 13 then return { mapType = 2 } end
        return getMapInfo(id)
    end
    worldMap = 13
    fire("ZONE_CHANGED_NEW_AREA")
    assert(lateMapReader:GetReading(zone) == second, "a temporary continent map cannot start a visit")
    worldMap = zone
    fire("ZONE_CHANGED_NEW_AREA")
    C_Map.GetMapInfo = getMapInfo
    assert(lateMapReader:GetReading(zone) == second and #lateMapReader:GetLayerReferenceRows(zone, now) == 2)

    fire("SHARD_TRANSFER")
    local third = assert(lateMapReader:GetReading(zone))
    assert(third.entry.number == 3, "the second actual swap must allocate the third local visit")
    fire("SHARD_TRANSFER")
    advance(12)
    fire("PLAYER_ENTERING_WORLD")
    assert(lateMapReader:GetReading(zone) == third and #lateMapReader:GetLayerReferenceRows(zone, now) == 3)
    print("PASS: duplicate shard notifications, delayed world events and transient map readings cannot inflate layer numbers.")
end

do
    local reader = lateMapReader
    local firstZone, secondZone = 1447, 1452 -- Azshara and Winterspring
    worldMap = firstZone
    reader:Reset(firstZone, now, "zone")
    advance(1.2)
    reader:Observe(firstZone, "azshara-border-npc-a", 1, now)
    reader:Observe(firstZone, "azshara-border-npc-b", 1, now)
    assert(reader:GetReading(firstZone).entry.number == 1)

    -- A transfer can arrive while the client still reports Azshara, even
    -- though the next valid map reading belongs to Winterspring.
    reader:Reset(firstZone, now, "transfer")
    assert(reader:GetReading(firstZone).entry.number == 2)
    advance(0.5)
    worldMap = secondZone
    reader:Reset(secondZone, now, "zone")
    assert(#reader:GetLayerReferenceRows(firstZone, now) == 1,
        "a boundary transfer must not inflate the old zone's history")
    assert(reader:GetReading(secondZone).entry.number == 1 and not reader:GetReading(firstZone),
        "the destination starts its own independent sequence")

    advance(12)
    reader:Reset(secondZone, now, "transfer")
    assert(reader:GetReading(secondZone).entry.number == 2)
    advance(12)
    worldMap = firstZone
    reader:Reset(firstZone, now, "zone")
    advance(1.2)
    reader:Observe(firstZone, "azshara-border-npc-a", 1, now)
    reader:Observe(firstZone, "azshara-border-npc-b", 1, now)
    assert(reader:GetReading(firstZone).entry.number == 1 and reader:GetReading(firstZone).returned,
        "returning to Azshara can recover its own earlier number")
    assert(#reader:GetLayerReferenceRows(secondZone, now) == 2,
        "a separate confirmed transfer remains in Winterspring even without NPC observations")
    print("PASS: zone-boundary transfers keep each zone's layer records and numbering separate.")
end

do
    local oldTaxi = UnitOnTaxi
    local travelling = true
    UnitOnTaxi = function() return travelling end
    worldMap, guids, C_NamePlate = 15004, {}, nil
    for _ = 1, 7 do
        fire("ZONE_CHANGED_NEW_AREA")
        fire("SHARD_TRANSFER")
        advance(4)
    end
    assert(not lateMapReader:GetReading(worldMap) and #lateMapReader:GetLayerReferenceRows(worldMap, now) == 0,
        "flight path updates cannot allocate phantom visits")
    travelling = false
    fire("PLAYER_CONTROL_GAINED")
    assert(lateMapReader:GetReading(worldMap).entry.number == 1 and panel.value.text == "Layer 1?",
        "the first ground visit starts at layer one")
    map:SetLayerPanelShown(false)
    local departedZone = worldMap
    worldMap = 15005
    fire("ZONE_CHANGED_NEW_AREA")
    assert(not lateMapReader:GetReading(departedZone),
        "leaving a zone while the panel is hidden closes the active visit")
    map:SetLayerPanelShown(true)
    assert(lateMapReader:GetReading(worldMap).entry.number == 1)
    UnitOnTaxi = oldTaxi
    print("PASS: flight paths and hidden panels cannot accumulate or retain false zone allocations")
end

do
    addon.GameBuild = "71091"
    assert(loadfile(root .. "iRC_LocalLayer.lua"))("iRC", private)
    local session = addon.LocalLayerReader
    local a1, a2, a3 = "Creature-0-123-1-45-100-001", "Creature-0-456-1-12-101-002", "Creature-0-789-1-34-102-003"
    local b1, b2, b3 = "Creature-0-123-1-45-100-004", "Creature-0-456-1-12-101-005", "Creature-0-789-1-34-102-006"
    local function sample(guid, at)
        return session:Observe(1415, guid, 123, at, "123-1-1415", "123-45")
    end

    session:Reset(1415, 0, "world")
    assert(sample(a1, 1) and session:GetReading(1415).provisional)
    assert(not sample(a1, 2))
    sample(a2, 2); sample(a3, 3)
    local first = session:GetReading(1415).entry
    assert(first.number == 1 and #first.guidOrder == 3 and not session:GetReading(1415).provisional)

    session:Reset(1415, 20, "transfer")
    assert(not sample(a1, 23) and not sample(a2, 31), "departed NPCs cannot contaminate the new visit after settling")
    sample(b1, 23); sample(b2, 24); sample(b3, 25)
    local second = session:GetReading(1415).entry
    assert(second.number == 2 and second ~= first and #second.guidOrder == 3,
        "equal partial world references never merge two visits")

    session:Reset(1415, 40, "transfer")
    sample(a1, 43)
    assert(not session:GetReading(1415).returned and session:GetReading(1415).entry.number == 3)
    assert(not sample(a1, 44), "the same NPC cannot count twice towards a return")
    assert(sample(a2, 44))
    local returned = session:GetReading(1415)
    assert(returned.returned and returned.entry == first and returned.returnedAfter == 24)
    assert(session:GetStatus(1415, 44) == "returned" and session:GetStatus(1415, 49) == "current")
    assert(#session:GetLayerReferenceRows(1415, 45) == 2, "return discards the provisional extra number")
    for index = 1, 250 do sample("Creature-0-1-1-1-100-" .. (100 + index), 50 + index) end
    assert(#first.guidOrder <= 200, "the NPC history remains bounded")

    session:Reset(1416, 310, "zone")
    session:Observe(1416, b1, 123, 320)
    session:Observe(1416, b2, 123, 321)
    assert(not session:GetReading(1416).returned, "NPC history is scoped to the current zone")

    session:Reset(1415, 4000, "zone")
    sample(b1, 4010); sample(b2, 4011)
    assert(not session:GetReading(1415).returned, "old observations expire instead of claiming a return")
    assert(loadfile(root .. "iRC_LocalLayer.lua"))("iRC", private)
    local fresh = addon.LocalLayerReader
    fresh:Reset(1415, 0, "world")
    fresh:Observe(1415, a1, 123, 1); fresh:Observe(1415, a2, 123, 2)
    assert(not fresh:GetReading(1415).returned and fresh:GetReading(1415).entry.number == 1,
        "all world recognition data is session-local")
    print("PASS: exact distinct NPC GUID matches recognize returned layers; stale, duplicate, cross-zone and expired evidence cannot.")
end

do
    assert(loadfile(root .. "iRC_LocalLayer.lua"))("iRC", private)
    local reader = addon.LocalLayerReader
    local zone = 1447
    reader:Reset(zone, 0, "world")
    reader:Observe(zone, "azshara-history-a", 1, 1)
    reader:Observe(zone, "azshara-history-b", 1, 2)
    local first = reader:GetReading(zone)
    reader:Reset(zone, 20, "transfer")
    local second = reader:GetReading(zone)
    reader:Observe(zone, "azshara-history-c", 2, 23)
    reader:Reset(zone, 40, "transfer")
    local current = reader:GetReading(zone)
    reader:Observe(zone, "azshara-history-a", 1, 43)
    assert(current.matches[first.entry] and reader.departed == second.entry)

    reader:PruneHistory(3700)
    assert(not reader.labels[zone][first.id] and not reader.labels[zone][second.id],
        "historical records must be removed even when the player does not change zones again")
    assert(reader.labels[zone][current.id] == current.entry and reader:GetReading(zone) == current,
        "the active visit is preserved even after an hour without NPC observations")
    assert(current.entry.number == 1, "expired lower allocations release their numbers to the current zone")
    assert(not current.matches[first.entry] and not reader.departed and not next(reader.stale),
        "expired NPC evidence and historical references are released")
    reader:Observe(zone, "azshara-history-new", 3, 3701)
    reader:Reset(zone, 3710, "transfer")
    assert(reader:GetReading(zone).entry.number == 2, "the next transfer follows the compacted active number")
    print("PASS: inactive layer records and their evidence expire after one hour while the active visit remains valid.")
end

do
    assert(loadfile(root .. "iRC_LocalLayer.lua"))("iRC", private)
    local reader = addon.LocalLayerReader
    local azshara, nearby = 1447, 1452
    for index = 1, 7 do
        reader:Reset(azshara, index * 2, "zone")
        reader:Reset(nearby, index * 2 + 1, "zone")
    end
    reader:Reset(azshara, 16, "zone")
    assert(reader:GetReading(azshara).entry.number == 1 and #reader:GetLayerReferenceRows(azshara, 16) == 1,
        "seven transient zone arrivals cannot turn the first real visit into Layer 8")

    assert(loadfile(root .. "iRC_LocalLayer.lua"))("iRC", private)
    reader = addon.LocalLayerReader
    reader:Reset(nearby, 0, "world")
    reader:Reset(azshara, 5, "transfer")
    local arrival = reader:GetReading(azshara)
    reader:Reset(azshara, 6.5, "transfer")
    reader:Reset(azshara, 8, "transfer")
    assert(reader:GetReading(azshara) == arrival and arrival.entry.number == 1,
        "repeated shard notifications after a new map arrives keep its original layer number")
    reader:Reset(azshara, 20, "transfer")
    assert(reader:GetReading(azshara).entry.number == 2, "a later genuine transfer still advances")
    for number = 3, 8 do reader:Reset(azshara, number * 20, "transfer") end
    assert(reader:GetReading(azshara).entry.number == 8)
    local oldVisit = reader:GetReading(azshara)
    local longGap = 15 * 3600
    reader:Reset(azshara, longGap, "zone")
    assert(reader:GetReading(azshara) ~= oldVisit and reader:GetReading(azshara).provisional
        and reader:GetReading(azshara).entry.number == 1
        and #reader:GetLayerReferenceRows(azshara, longGap) == 1,
        "a long gap clears expired allocations even when the previous active map never changed")
    reader:Reset(nearby, longGap + 2, "zone")
    reader:Reset(azshara, longGap * 2, "zone")
    assert(reader:GetReading(azshara).entry.number == 1,
        "re-entering Azshara more than 15 hours later begins a fresh local sequence")
    print("PASS: transient arrivals, duplicate boundary transfers and fifteen-hour-old layer allocations")
end
