local addonName, private = ...
local iRC = LibStub("AceAddon-3.0"):NewAddon("iRCGuildConnect")
private.iRC = iRC

-- Shared addon foundation
--
-- Core owns persistent state, connection lookup, permission checks, common
-- formatting, and the central traffic queues. Feature modules attach
-- themselves to this single iRC object as they load.

iRC.Name = addonName or "iRC"
iRC.LDBroker = LibStub("LibDataBroker-1.1", true)
iRC.LDBIcon = LibStub("LibDBIcon-1.0", true)

local getAddOnInfo = C_AddOns and C_AddOns.GetAddOnInfo
local getAddOnMetadata = C_AddOns and C_AddOns.GetAddOnMetadata
local addOnTitle
if getAddOnInfo then
    local ok, _, title = pcall(getAddOnInfo, iRC.Name)
    if ok then addOnTitle = title end
end
iRC.Title = tostring(addOnTitle or "iRC: Guild Connect")
    :gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("%s*v?[%d%.]+$", "")
iRC.Version = getAddOnMetadata and getAddOnMetadata(iRC.Name, "Version") or "Unknown"
iRC.Author = getAddOnMetadata and getAddOnMetadata(iRC.Name, "Author") or "Crasling"
iRC.DisplayName = "iRC"
iRC.IconPath = "Interface\\AddOns\\iRC\\Images\\Logo_iRC"
-- Dedicated iRC prefix for guild connection traffic.
iRC.Prefix = "iRCConnV1"
-- Independent versions for the public cross-guild transports. Third-party
-- LayerSwap packets and the separate guild-map position schema are independent.
iRC.GridWireVersion = "8"
iRC.LayerWireVersion = "8"
iRC.Frame = CreateFrame("Frame")
iRC.GameVersion, iRC.GameBuild, iRC.GameBuildDate, iRC.GameTocVersion = GetBuildInfo()
-- Client and runtime compatibility -----------------------------------------

function iRC:IsOfficialHardcoreRealm()
    local hardcoreRule = Enum and Enum.GameRule and Enum.GameRule.HardcoreRuleset
    return hardcoreRule ~= nil and C_GameRules and C_GameRules.IsGameRuleActive
        and C_GameRules.IsGameRuleActive(hardcoreRule) == true or false
end

function iRC:GetGuildDirectoryScope()
    local function read(callback, ...)
        if type(callback) ~= "function" then return nil end
        local ok, value = pcall(callback, ...)
        if not ok or self:IsSecretValue(value) then return nil end
        return value
    end
    local function integer(value)
        return not self:IsSecretValue(value) and type(value) == "number"
            and value >= 0 and value < 2147483647 and value % 1 == 0
    end
    if not C_GameRules or not Enum or not Enum.GameRule then return nil end
    local mode, record = read(C_GameRules.GetActiveGameMode), read(C_GameRules.GetCurrentGameModeRecordID)
    local region = read(GetCurrentRegion)
    local function rule(name)
        local id = Enum.GameRule[name]
        if not integer(id) then return nil end
        return read(C_GameRules.IsGameRuleActive, id)
    end
    local hardcore, pvp, rp = rule("HardcoreRuleset"), rule("PvPRuleset"), rule("RPRuleset")
    if not integer(mode) or not integer(record) or not integer(region) or not integer(WOW_PROJECT_ID)
        or type(hardcore) ~= "boolean" or type(pvp) ~= "boolean" or type(rp) ~= "boolean" then return nil end
    local category = hardcore and "hc" or rp and (pvp and "rppvp" or "rppve") or pvp and "pvp" or "pve"
    return table.concat({ "s", WOW_PROJECT_ID, region, record, mode, category }, "-")
end

function iRC:IsGuildDirectoryPacketCurrent(message)
    local scope = self:GetGuildDirectoryScope()
    return scope ~= nil and type(message) == "string" and message:match("\t@([%w%-]+)$") == scope
end

function iRC:GetGuildDirectoryContext()
    if type(GetCurrentRegion) ~= "function" or self:IsSecretValue(WOW_PROJECT_ID)
        or type(WOW_PROJECT_ID) ~= "number" then return nil end
    local ok, region = pcall(GetCurrentRegion)
    if not ok or self:IsSecretValue(region) or type(region) ~= "number" or region < 1 or region % 1 ~= 0 then return nil end
    return "s-" .. WOW_PROJECT_ID .. "-" .. region .. "-"
end

function iRC:IsGuildDirectoryScopeSupported(scope, current)
    -- Public reports describe their own server. Reading one does not require
    -- the current character's game-mode APIs to be available.
    current = current or self:GetGuildDirectoryContext()
    if not current or type(scope) ~= "string" or #scope > 80 then return false end
    local project, region, record, mode, category = scope:match("^s%-(%d+)%-(%d+)%-(%d+)%-(%d+)%-(%a+)$")
    local localProject, localRegion = current:match("^s%-(%d+)%-(%d+)%-")
    return project == localProject and region == localRegion and record ~= nil and mode ~= nil
        and ({ pve = true, pvp = true, hc = true, rppve = true, rppvp = true })[category] == true
end

function iRC:GetGuildDirectoryRulesetLabel(scope)
    return ({ pve = "PvE", pvp = "PvP", hc = "Hardcore", rppve = "RP-PvE", rppvp = "RP-PvP" })
        [type(scope) == "string" and scope:match("%-(%a+)$") or ""] or "Unknown ruleset"
end

function iRC:IsGuildDirectoryPacketSupported(message)
    return type(message) == "string" and self:IsGuildDirectoryScopeSupported(message:match("\t@([%w%-]+)$"))
end
local gameTocNumber = tonumber(iRC.GameTocVersion) or 0
if gameTocNumber >= 120000 then
    iRC.GameVersionName = "Retail WoW"
elseif gameTocNumber > 50000 and gameTocNumber < 59999 then
    iRC.GameVersionName = "Classic MoP"
elseif gameTocNumber > 40000 and gameTocNumber < 49999 then
    iRC.GameVersionName = "Classic Cata"
elseif gameTocNumber > 30000 and gameTocNumber < 39999 then
    iRC.GameVersionName = "Classic WotLK"
elseif gameTocNumber >= 20500 and gameTocNumber < 30000 then
    iRC.GameVersionName = "Anniversary TBC"
elseif gameTocNumber >= 20000 and gameTocNumber < 20500 then
    iRC.GameVersionName = "Classic TBC"
elseif gameTocNumber >= 16000 and gameTocNumber < 20000 then
    iRC.GameVersionName = "Forever"
elseif gameTocNumber > 10000 and gameTocNumber < 15999 then
    iRC.GameVersionName = "Classic Era"
else
    iRC.GameVersionName = "Unknown Version"
end
iRC.Colors = {
    iRC = "|cffff9716",
    White = "|cFFFFFFFF",
    Red = "|cFFFF0000",
    LightRed = "|cFFFF8080",
    Green = "|cFF00FF00",
    Yellow = "|cFFFFFF00",
    Orange = "|cFFFFA500",
    Gray = "|cFF808080",
    Reset = "|r",
}
iRC.ColorValues = {
    Orange = { 1, 0.59, 0.09 },
    Green = { 0, 1, 0 },
    Yellow = { 1, 1, 0 },
    Gray = { 0.50, 0.50, 0.50 },
}

if not iRCDB then
    iRCDB = {}
end
if not iRCCharDB then
    iRCCharDB = {}
end

-- Keep automatic addon traffic away from the busy login frame. Each caller
-- gets its own delay so independent startup packets do not form a new burst.
-- Low-traffic and window behavior ------------------------------------------

function iRC:GetStartupTrafficDelay()
    return 3 + math.random() * 5
end

function iRC:EnableIdleWindowFade(frame)
    if not frame or frame.idleFadeEnabled then return end
    frame.idleFadeEnabled = true
    frame.idleFadeOutsideFor = 0
    frame:HookScript("OnUpdate", function(self, elapsed)
        local mouseOver = self.IsMouseOver and self:IsMouseOver()
        if mouseOver then
            self.idleFadeOutsideFor = 0
            if self:GetAlpha() ~= 1 then self:SetAlpha(1) end
            return
        end
        self.idleFadeOutsideFor = (self.idleFadeOutsideFor or 0) + elapsed
        if self.idleFadeOutsideFor < 2 then return end
        local alpha = self:GetAlpha()
        if alpha > 0.45 then self:SetAlpha(math.max(0.45, alpha - elapsed * 0.9)) end
    end)
    frame:HookScript("OnShow", function(self)
        self.idleFadeOutsideFor = 0
        self:SetAlpha(1)
    end)
end

function iRC:IsMouseOverFrame(frame)
    return frame and frame.IsMouseOver and frame:IsMouseOver() or false
end

function iRC:GetSpellName(spellID)
    if not C_Spell then return nil end
    if C_Spell.GetSpellName then return C_Spell.GetSpellName(spellID) end
    if C_Spell.GetSpellInfo then
        local info = C_Spell.GetSpellInfo(spellID)
        return info and info.name
    end
end

function iRC:GetItemInfo(itemID)
    if C_Item and C_Item.GetItemInfo then return C_Item.GetItemInfo(itemID) end
end

local pvpRosterChecks, pvpRosterCheckScheduled = {}, false

-- One fixed window combines all roster handlers without waiting for the raid to stop changing.
function iRC:DeferPvPRosterCheck(key, callback)
    local ok, inside, instanceType = pcall(IsInInstance)
    if not ok or self:HasSecretValues(inside, instanceType) or inside ~= true
        or (instanceType ~= "pvp" and instanceType ~= "arena") or not (C_Timer and C_Timer.After) then
        pvpRosterChecks[key] = nil
        return false
    end
    pvpRosterChecks[key] = callback
    if not pvpRosterCheckScheduled then
        pvpRosterCheckScheduled = true
        C_Timer.After(2, function()
            local checks = pvpRosterChecks
            pvpRosterChecks, pvpRosterCheckScheduled = {}, false
            for _, check in pairs(checks) do
                local success, err = pcall(check)
                if not success then
                    if geterrorhandler then geterrorhandler()(err)
                    else iRC:DebugMsg(tostring(err), 1) end
                end
            end
        end)
    end
    return true
end

local lowTrafficPending, lowTrafficPendingCount, lowTrafficOrder = {}, 0, 0
local LOW_TRAFFIC_QUEUE_LIMIT = 32
local lowTrafficWake, lowTrafficRunning, lowTrafficExecutingKey, lowTrafficExecutingSafe
local lowTrafficOverflowWarned = false

-- These jobs only relay saved guild state or send small control requests.
-- Live positions, Guild Found measurements, and UI actions are not on this list.
local COMBAT_SAFE_TRAFFIC = {
    activation = true, ["activation-request"] = true,
    ["member-permissions"] = true, ["rank-permissions"] = true,
    ["management-conflict"] = true, management = true,
    ["contact-metadata"] = true, contacts = true,
    ["homepage-description"] = true, ["homepage-description-receive"] = true,
    ["homepage-icon"] = true, ["homepage-tag"] = true, ["homepage-classes"] = true,
    ["trade-exceptions"] = true, rules = true, ["rules-request"] = true,
    ["guild-cache-request"] = true,
}

local function combatStateBlocksTraffic()
    local secretChecker = _G and _G.issecretvalue
    local function blockedBy(callback, ...)
        if type(secretChecker) == "function" and secretChecker(callback) == true then return true end
        if type(callback) ~= "function" then return false end
        local ok, value = pcall(callback, ...)
        if not ok then return true end
        if type(secretChecker) == "function" and secretChecker(value) == true then return true end
        return value == true
    end
    return blockedBy(UnitAffectingCombat, "player") or blockedBy(InCombatLockdown)
end

function iRC:IsCombatTrafficBlocked()
    return combatStateBlocksTraffic()
end

function iRC:IsLowTrafficMode()
    return self.LowTrafficMode == true or combatStateBlocksTraffic()
end

function iRC:CanOpenPanel()
    if self:IsCombatTrafficBlocked() then
        self:Print(self.Colors.iRC .. self:Text("PANEL_CANNOT_USE_IN_COMBAT") .. self.Colors.Reset)
        return false
    end
    return true
end

local drainLowTrafficQueue
local function scheduleLowTrafficQueue(delay)
    if lowTrafficWake or lowTrafficRunning then return end
    if not C_Timer or not C_Timer.After then
        if not combatStateBlocksTraffic() then drainLowTrafficQueue() end
        return
    end
    local ticket = {}
    lowTrafficWake = ticket
    C_Timer.After(delay, function()
        if lowTrafficWake ~= ticket then return end
        lowTrafficWake = nil
        drainLowTrafficQueue()
    end)
end

drainLowTrafficQueue = function()
    if lowTrafficRunning then return end
    local blocked = combatStateBlocksTraffic()
    if not blocked and iRC.LowTrafficMode then
        iRC.LowTrafficMode = false
        iRC:DebugMsg("Combat ended: queued work resumes without another cooldown.", 3)
    end
    local selected
    for _, entry in pairs(lowTrafficPending) do
        if (not blocked or entry.combatSafe) and (not selected or entry.order < selected.order) then selected = entry end
    end
    if not selected then
        if lowTrafficPendingCount > 0 or iRC.LowTrafficMode then scheduleLowTrafficQueue(0.35) end
        return
    end
    -- Read the current callback only when it runs. Nothing is detached into
    -- delayed closures that could later overwrite a newer update for this key.
    lowTrafficPending[selected.key] = nil
    lowTrafficPendingCount = lowTrafficPendingCount - 1
    lowTrafficOverflowWarned = false
    lowTrafficRunning, lowTrafficExecutingKey, lowTrafficExecutingSafe = true, selected.key, selected.combatSafe
    local ok, err = pcall(selected.callback)
    lowTrafficRunning, lowTrafficExecutingKey, lowTrafficExecutingSafe = false, nil, nil
    if lowTrafficPendingCount > 0 then scheduleLowTrafficQueue(0.35) end
    if not ok then
        iRC:DebugMsg("Queued work failed for " .. selected.key .. ": " .. tostring(err), 1)
        if geterrorhandler then geterrorhandler()(err) end
    end
end

function iRC:DeferLowTraffic(key, callback)
    -- A paced saved-data job may pass its own entry guard during combat.
    -- This never bypasses the combat check for a different or protected job.
    if key == lowTrafficExecutingKey and lowTrafficExecutingSafe then return false end
    if not self:IsLowTrafficMode() then
        -- A live update supersedes an older copy still waiting between ticks.
        if lowTrafficPending[key] then
            lowTrafficPending[key] = nil
            lowTrafficPendingCount = lowTrafficPendingCount - 1
        end
        return false
    end
    if type(key) ~= "string" or type(callback) ~= "function" then return true end
    local entry = lowTrafficPending[key]
    if entry then
        entry.callback = callback
    else
        if lowTrafficPendingCount >= LOW_TRAFFIC_QUEUE_LIMIT then
            if not lowTrafficOverflowWarned then self:DebugMsg("Deferred work queue is full; new work was not queued.", 2) end
            lowTrafficOverflowWarned = true
            return true
        end
        lowTrafficOrder = lowTrafficOrder + 1
        local family = key:match("^traffic:([^:]+)")
        lowTrafficPending[key] = {
            key = key, callback = callback, order = lowTrafficOrder,
            combatSafe = COMBAT_SAFE_TRAFFIC[family] == true,
        }
        lowTrafficPendingCount = lowTrafficPendingCount + 1
    end
    scheduleLowTrafficQueue(0.35)
    return true
end

function iRC:EnterLowTrafficMode()
    self.LowTrafficMode = true
    if lowTrafficPendingCount > 0 then scheduleLowTrafficQueue(0.35) end
    self:DebugMsg("Low Traffic Mode enabled: combat started.", 3)
end

function iRC:LeaveLowTrafficMode()
    -- Run the oldest eligible job in this event, so even a very short safe
    -- gap makes progress. Other jobs remain paced and recheck combat each time.
    lowTrafficWake = nil
    drainLowTrafficQueue()
end

-- Addon-message traffic queues ---------------------------------------------

-- Performance mode serializes bursts and replaces stale state packets with
-- newer ones. Urgent presence and control messages retain higher priority.
function iRC:IsPerformanceMode()
    return true
end

local PERFORMANCE_QUEUE_LIMIT = 256
local INCOMING_PACKET_SPACING = 0.05
local OUTGOING_PACKET_SPACING = 0.08
local OUTGOING_BYTES_PER_SECOND = 800
local OUTGOING_BURST_BYTES = 1200
local CHAT_LOCKDOWN_RETRY_DELAY = 0.5
local OUTGOING_RETRY_LIFETIME = 30

-- Head/tail queues avoid table.remove(queue, 1), which copies every remaining
-- entry and can itself create a CPU spike when a large sync arrives.
local incomingPerformanceQueue, incomingPerformanceHead, incomingPerformanceTail = {}, 1, 0
local outgoingPerformanceQueues = {
    ALERT = { entries = {}, head = 1, tail = 0 },
    NORMAL = { entries = {}, head = 1, tail = 0 },
    BULK = { entries = {}, head = 1, tail = 0 },
}
local outgoingPerformanceCount = 0
local outgoingReplaceable = {}
local outgoingTokens = OUTGOING_BURST_BYTES
local outgoingTokenUpdatedAt = GetTime and GetTime() or 0

local function queueSize(head, tail)
    return math.max(0, tail - head + 1)
end

local function trafficPriority(kind, message)
    if kind == "RULES_ACK" or kind == "GROUP_VIOLATION_ACK"
        or kind == "GUILD_ACTIVATION" or kind == "GUILD_ACTIVATION_REQUEST" then return "ALERT" end
    -- Let other layer responders see that a snapshot has started before its
    -- remaining chunks wait behind ordinary bulk traffic.
    if kind == "LAYER_BOOK" and message and message:match("^LAYER_BOOK\t[^\t]+\t[^\t]+\t[^\t]+\t[^\t]+\t1\t") then return "NORMAL" end
    if kind == "MAP_POS" or kind == "LAYER_STATE" or kind == "LAYER_BOOK" or kind == "CACHE_DATA"
        or kind == "GUILD_REPORT" or kind == "GUILD_CLASS_BREAKDOWN" then return "BULK" end
    return "NORMAL"
end

local function replaceableTrafficLifetime(kind)
    if kind == "MAP_POS" then return 10 end
    if kind == "LAYER_STATE" then return 20 end
    if kind == "LAYER_REQUEST" or kind == "LAYER_ASSIGN" or kind:match("^SHARD_CHECK_") then return 5 end
    if kind == "LAYER_QUERY" then return 8 end
    if kind == "LAYER_BOOK" or kind == "LAYER_MISSING" then return 300 end
    if kind == "LAYER_TRANSITION" or kind == "ICON_REQ" then return 15 end
    if kind == "HELLO" then return 30 end
end

local function replaceableTrafficKey(prefix, kind, distribution, target)
    if kind ~= "MAP_POS" and kind ~= "LAYER_STATE" and kind ~= "HELLO" then return nil end
    return table.concat({ tostring(prefix or ""), kind, tostring(distribution or ""), tostring(target or "") }, "\031")
end

local incomingPerformanceScheduled = false
local function drainIncomingPerformanceQueue()
    local packet = incomingPerformanceQueue[incomingPerformanceHead]
    incomingPerformanceQueue[incomingPerformanceHead] = nil
    incomingPerformanceHead = incomingPerformanceHead + 1
    if packet and packet.guildKey == iRC:GetGuildKey() then
        local ok, err = pcall(packet.callback)
        if not ok and geterrorhandler then geterrorhandler()(err) end
    elseif packet and iRC.Diagnostics then
        iRC.Diagnostics:Trace("QUEUE_DROP", "stale incoming", packet.kind or "other")
    end
    if incomingPerformanceHead <= incomingPerformanceTail then
        C_Timer.After(INCOMING_PACKET_SPACING, drainIncomingPerformanceQueue)
    else
        incomingPerformanceQueue, incomingPerformanceHead, incomingPerformanceTail = {}, 1, 0
        incomingPerformanceScheduled = false
    end
end

function iRC:GetPerformanceQueueStatus()
    return {
        incoming = queueSize(incomingPerformanceHead, incomingPerformanceTail),
        outgoing = outgoingPerformanceCount,
    }
end

function iRC:QueuePerformanceIncoming(message, callback)
    if self:IsSecretValue(message) then return true end
    if not self:IsPerformanceMode() or not C_Timer or not C_Timer.After then return false end
    local kind = type(message) == "string" and message:match("^([A-Z][A-Z0-9_]*)") or ""
    local queued = queueSize(incomingPerformanceHead, incomingPerformanceTail)
    if queued >= PERFORMANCE_QUEUE_LIMIT then
        if self.Diagnostics then self.Diagnostics:Trace("QUEUE_DROP", "incoming", kind, queued) end
        -- The packet was deliberately handled by dropping it. Returning false
        -- would make the caller process it synchronously and defeat throttling.
        return true
    end
    incomingPerformanceTail = incomingPerformanceTail + 1
    incomingPerformanceQueue[incomingPerformanceTail] = {
        callback = callback, guildKey = self:GetGuildKey(), kind = kind,
    }
    if self.Diagnostics then self.Diagnostics:Trace("QUEUE_IN", kind, #message, queued + 1) end
    if not incomingPerformanceScheduled then
        incomingPerformanceScheduled = true
        C_Timer.After(INCOMING_PACKET_SPACING, drainIncomingPerformanceQueue)
    end
    return true
end

local outgoingPerformanceScheduled = false
local function chatMessagingLocked()
    local checker = C_ChatInfo and C_ChatInfo.InChatMessagingLockdown
    if type(checker) ~= "function" then return false end
    local ok, locked = pcall(checker)
    if not ok then return false end
    local secretChecker = _G and _G.issecretvalue
    if type(secretChecker) == "function" and secretChecker(locked) == true then return true end
    return locked == true
end

local WHISPER_OFFLINE_COOLDOWN = 300
local ADDON_PEER_FRESHNESS = 30
local whisperTargets, whisperTargetCount = {}, 0
local recentAddonPeers, recentPeerOrder, recentPeerCursor = {}, {}, 0

local function whisperTargetKey(target)
    if iRC:IsSecretValue(target) or type(target) ~= "string" then return "" end
    if iRC:IsForeverClient() then return iRC:NormalizeName(target) end
    -- Keep realm suffixes intact; two realms can have the same character name.
    return target:match("^%s*(.-)%s*$"):lower()
end

local function whisperTargetState(target)
    local key = whisperTargetKey(target)
    if key == "" then return end
    local state = whisperTargets[key]
    if not state then
        if whisperTargetCount >= 512 then
            local oldestKey, oldestAt
            for oldKey, entry in pairs(whisperTargets) do
                local activeAt = math.max(entry.at or -math.huge, entry.onlineAt or -math.huge)
                if not oldestAt or activeAt < oldestAt then oldestKey, oldestAt = oldKey, activeAt end
            end
            if oldestKey then whisperTargets[oldestKey] = nil; whisperTargetCount = whisperTargetCount - 1 end
        end
        state = {}
        whisperTargets[key], whisperTargetCount = state, whisperTargetCount + 1
    end
    return state
end

local function rememberWhisperAttempt(prefix, kind, target)
    local state = whisperTargetState(target)
    if not state then return end
    local now = GetTime and GetTime() or 0
    state.at, state.prefix, state.kind, state.target = now, prefix, kind, target
end

function iRC:IsAddonWhisperTargetUnavailable(target)
    local state = whisperTargets[whisperTargetKey(target)]
    return state ~= nil and (state.unavailableUntil or 0) > (GetTime and GetTime() or 0)
end

function iRC:IsRecentAddonPeer(target)
    local seenAt = recentAddonPeers[whisperTargetKey(target)]
    local now = GetTime and GetTime() or 0
    return seenAt ~= nil and now >= seenAt and now - seenAt <= ADDON_PEER_FRESHNESS
        and not self:IsAddonWhisperTargetUnavailable(target)
end

local lastWhisperSkipAt
local function skipBackgroundWhisper(prefix, kind, target)
    local reason
    if prefix == "iRCLayerV1" and (kind == "LAYER_STATE" or kind == "LAYER_TRANSITION") then
        reason = "routine layer updates use guild/group channels"
    elseif (prefix == "iRCLayerV1" and (kind == "LAYER_REQUEST" or kind == "LAYER_ASSIGN")
        or prefix == "iRCIconV1" and kind == "ICON_REQ") and not iRC:IsRecentAddonPeer(target) then
        reason = "no recent iRC contact"
    end
    if not reason then return false end
    if iRC.Diagnostics then iRC.Diagnostics:Trace("WHISPER_SKIP", prefix, kind, target or "", reason) end
    local key, now = tostring(prefix) .. "/" .. tostring(kind) .. ": " .. reason, GetTime and GetTime() or 0
    if not lastWhisperSkipAt or now - lastWhisperSkipAt >= 10 then
        lastWhisperSkipAt = now
        iRC:DebugMsg("Skipped addon whisper for " .. key .. ".", 3)
    end
    return true
end

local function skipLayerExchange(prefix, kind, message, distribution, target)
    if prefix ~= "iRCLayerV1" or kind ~= "LAYER_QUERY" and kind ~= "LAYER_BOOK" and kind ~= "LAYER_MISSING" then return false end
    return not (iRC.LayerSync and iRC.LayerSync:AllowsPacket(kind, message, distribution, target))
end

local function markWhisperTargetOffline(target)
    local state = whisperTargets[whisperTargetKey(target)]
    local now = GetTime and GetTime() or 0
    -- Only correlate errors with our own recent addon sends. Ordinary whispers
    -- remain untouched, and the original system error stays visible.
    if not state or not state.at or now - state.at > WHISPER_OFFLINE_COOLDOWN or (state.unavailableUntil or 0) > now
        or (state.onlineAt or -1) > state.at then return end
    state.unavailableUntil = now + WHISPER_OFFLINE_COOLDOWN
    if iRC.Diagnostics then iRC.Diagnostics:Trace("WHISPER_OFFLINE", state.prefix, state.kind, state.target) end
    iRC:DebugMsg("Paused addon whispers to " .. tostring(state.target) .. " for 5 minutes after an offline reply ("
        .. tostring(state.prefix) .. "/" .. tostring(state.kind) .. ").", 3)
end

local function readWhisperOfflineError(message)
    if iRC:IsSecretValue(message) or type(message) ~= "string" then return end
    local template = ERR_CHAT_PLAYER_NOT_FOUND_S
    if type(template) ~= "string" then return end
    local first, last = template:find("%s", 1, true)
    if not first then first, last = template:find("%1$s", 1, true) end
    if not first then return end
    local before, after = template:sub(1, first - 1), template:sub(last + 1)
    if #message <= #before + #after or message:sub(1, #before) ~= before
        or (#after > 0 and message:sub(-#after) ~= after) then return end
    markWhisperTargetOffline(message:sub(#before + 1, #message - #after))
end

local function rememberWhisperTargetOnline(sender)
    local key = whisperTargetKey(sender)
    if key == "" then return end
    local now = GetTime and GetTime() or 0
    -- Keep frequent incoming position/profile updates constant-time, even in
    -- large guilds. Evicting an old peer simply makes discovery wait for it.
    if recentAddonPeers[key] == nil then
        recentPeerCursor = recentPeerCursor % 1024 + 1
        local previous = recentPeerOrder[recentPeerCursor]
        if previous then recentAddonPeers[previous] = nil end
        recentPeerOrder[recentPeerCursor] = key
    end
    recentAddonPeers[key] = now
    local state = whisperTargets[key]
    if state then
        state.unavailableUntil = nil
        state.onlineAt = now
    end
end

local lastSendFailure, lastSendFailureAt
local function sendAddonTrafficNow(prefix, message, distribution, target)
    if prefix == "iRCNotesV1" and not (iRC.MemberNotes
        and iRC.MemberNotes:CanSendPacket(message, distribution, target)) then return false end
    if prefix == "iRCLayerV1" and distribution == "CHANNEL"
        and not (iRC.LayerSync and iRC.LayerSync:GetChannelTarget() and iRC.LayerSync:IsChannelTarget(target)
            and iRC:IsGuildDirectoryPacketCurrent(message)) then return false end
    if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return false end
    if prefix == "iRCGridV1" and not iRC:IsGuildDirectoryPacketCurrent(message) then return false end
    if chatMessagingLocked() then return false, true end
    local kind = message:match("^([A-Z][A-Z0-9_]*)") or "other"
    if skipLayerExchange(prefix, kind, message, distribution, target) then return false end
    if prefix == "iRCShardV1" and distribution == "WHISPER" then
        local mapId = iRC.GuildMap and iRC.GuildMap:GetLayerComparisonContext(target, distribution)
        if not mapId or tonumber(message:match("^[A-Z_]+\t(%d+)\t")) ~= mapId then return false end
    end
    if distribution == "WHISPER" then
        if iRC:IsAddonWhisperTargetUnavailable(target) then return false end
        if skipBackgroundWhisper(prefix, kind, target) then return false end
        rememberWhisperAttempt(prefix, kind, target)
    end
    local ok, result = pcall(C_ChatInfo.SendAddonMessage, prefix, message, distribution, target)
    local readable = not iRC:IsSecretValue(result)
    local results = Enum and Enum.SendAddonMessageResult or {}
    -- WoW returns an enum, not a boolean. Nonzero error codes are truthy in
    -- Lua, so testing only the return value silently discarded failed sends.
    local sent = ok and readable and (result == true or result == (results.Success or 0))
    if prefix == "iRCLayerV1" and distribution == "CHANNEL" and iRC.LayerSync then
        iRC.LayerSync:OnChannelSendResult(sent, readable and result or nil, kind)
    end
    if sent and prefix == "iRCLayerV1" and iRC.LayerSync and iRC.LayerSync.OnPacketSent then
        iRC.LayerSync:OnPacketSent(kind, message, distribution, target)
    end
    local retryable = ok and readable and (result == (results.AddonMessageThrottle or 3)
        or result == (results.ChannelThrottle or 8) or result == (results.AddOnMessageLockdown or 11))
    if distribution == "WHISPER" and ok and readable and result == (results.TargetOffline or 12) then
        markWhisperTargetOffline(target)
    end
    local detail = readable and tostring(result):sub(1, 160) or "<secret>"
    if sent and iRC.TrafficMonitorEnabled then iRC:RecordTrafficBytes("out", #tostring(prefix or "") + #message, prefix, message) end
    if iRC.Diagnostics then iRC.Diagnostics:Trace(sent and "SEND" or "SEND_FAIL", prefix, kind, #message, distribution, target or "", detail) end
    if not sent then
        local failure = tostring(prefix) .. "/" .. kind .. ": " .. detail
        local now = GetTime and GetTime() or 0
        if failure ~= lastSendFailure or not lastSendFailureAt or now - lastSendFailureAt >= 10 then
            lastSendFailure, lastSendFailureAt = failure, now
            if retryable then
                iRC:DebugMsg("Addon send delayed for " .. failure .. "; queued for retry.", 3)
            else
                iRC:DebugMsg("Addon send failed for " .. failure .. ".", 2)
            end
        end
    end
    return sent == true, retryable == true
end

local function updateOutgoingTokens(now)
    now = tonumber(now) or 0
    local elapsed = math.max(0, now - outgoingTokenUpdatedAt)
    outgoingTokenUpdatedAt = now
    outgoingTokens = math.min(OUTGOING_BURST_BYTES, outgoingTokens + elapsed * OUTGOING_BYTES_PER_SECOND)
end

local function outgoingPacketCost(packet)
    return #tostring(packet.prefix or "") + #tostring(packet.message or "")
        + #tostring(packet.target or "") + 40
end

local function peekOutgoingPacket()
    for _, priority in ipairs({ "ALERT", "NORMAL", "BULK" }) do
        local queue = outgoingPerformanceQueues[priority]
        if queue.head <= queue.tail then return queue.entries[queue.head], queue end
    end
end

local function removeOutgoingPacket(packet, queue)
    queue.entries[queue.head] = nil
    queue.head = queue.head + 1
    outgoingPerformanceCount = math.max(0, outgoingPerformanceCount - 1)
    if packet and packet.replaceKey and outgoingReplaceable[packet.replaceKey] == packet then
        outgoingReplaceable[packet.replaceKey] = nil
    end
    if queue.head > queue.tail then queue.entries, queue.head, queue.tail = {}, 1, 0 end
end

local function drainOutgoingPerformanceQueue()
    local packet, queue = peekOutgoingPacket()
    if not packet then outgoingPerformanceScheduled = false; return end
    local now = GetTime and GetTime() or 0
    local expired = packet.expiresAt and now > packet.expiresAt
    local retryExpired = packet.retryStartedAt and now - packet.retryStartedAt >= OUTGOING_RETRY_LIFETIME
    if expired or retryExpired or packet.guildKey ~= iRC:GetGuildKey() then
        removeOutgoingPacket(packet, queue)
        if iRC.Diagnostics then
            iRC.Diagnostics:Trace("QUEUE_DROP", expired and "expired outgoing"
                or retryExpired and "send retry timeout" or "stale outgoing", packet.prefix, packet.kind or "other")
        end
        if retryExpired then iRC:DebugMsg("Addon send retry timed out for " .. tostring(packet.prefix) .. "/" .. tostring(packet.kind) .. ".", 2) end
    else
        if chatMessagingLocked() then
            C_Timer.After(CHAT_LOCKDOWN_RETRY_DELAY, drainOutgoingPerformanceQueue)
            return
        end
        local cost = outgoingPacketCost(packet)
        updateOutgoingTokens(now)
        if outgoingTokens < cost then
            C_Timer.After(math.max(OUTGOING_PACKET_SPACING, (cost - outgoingTokens) / OUTGOING_BYTES_PER_SECOND), drainOutgoingPerformanceQueue)
            return
        end
        outgoingTokens = math.max(0, outgoingTokens - cost)
        local ok, sent, retryable = pcall(sendAddonTrafficNow, packet.prefix, packet.message, packet.distribution, packet.target)
        if ok and not sent and retryable then
            packet.retryStartedAt = packet.retryStartedAt or now
            C_Timer.After(CHAT_LOCKDOWN_RETRY_DELAY, drainOutgoingPerformanceQueue)
            return
        end
        removeOutgoingPacket(packet, queue)
        if ok and sent and packet.retryStartedAt then
            if iRC.Diagnostics then iRC.Diagnostics:Trace("SEND_RECOVERED", packet.prefix, packet.kind) end
            iRC:DebugMsg("Addon send retry accepted for " .. tostring(packet.prefix) .. "/" .. tostring(packet.kind) .. ".", 3)
        end
        if not ok and geterrorhandler then geterrorhandler()(sent) end
    end
    if outgoingPerformanceCount > 0 then C_Timer.After(OUTGOING_PACKET_SPACING, drainOutgoingPerformanceQueue)
    else outgoingPerformanceScheduled = false end
end

function iRC:SendAddonTraffic(prefix, message, distribution, target)
    if self:IsSecretValue(prefix) or self:IsSecretValue(message)
        or self:IsSecretValue(distribution) or self:IsSecretValue(target) then return false end
    if prefix == "iRCNotesV1" and not (self.MemberNotes
        and self.MemberNotes:CanSendPacket(message, distribution, target)) then return false end
    -- Layer traffic on the existing channel uses only the addon-message API.
    -- Recheck its destination and server ruleset when queued packets are sent.
    if prefix == "iRCLayerV1" and distribution == "CHANNEL"
        and not (self.LayerSync and self.LayerSync:GetChannelTarget() and self.LayerSync:IsChannelTarget(target)
            and self:IsGuildDirectoryPacketCurrent(message)) then return false end
    if distribution == "WHISPER" and self:IsAddonWhisperTargetUnavailable(target) then return false end
    message = tostring(message or "")
    if #message > 255 then
        self:DebugMsg("Blocked oversized addon message (" .. tostring(#message) .. " bytes) for " .. tostring(prefix or "?"), 1)
        if self.Diagnostics then self.Diagnostics:Trace("OVERSIZED", prefix, #message, distribution, target or "") end
        return false
    end
    local kind = message:match("^([A-Z][A-Z0-9_]*)") or ""
    if skipLayerExchange(prefix, kind, message, distribution, target) then return false end
    if distribution == "WHISPER" and skipBackgroundWhisper(prefix, kind, target) then return false end
    local now = GetTime and GetTime() or 0
    local guildKey = self:GetGuildKey()
    local readyAt = tonumber(self.StartupTrafficReadyAt) or 0
    if readyAt > now and C_Timer and C_Timer.After then
        C_Timer.After(readyAt - now, function()
            if iRC:GetGuildKey() == guildKey then iRC:SendAddonTraffic(prefix, message, distribution, target) end
        end)
        return true
    end
    if self:IsPerformanceMode() and C_Timer and C_Timer.After then
        local priority = trafficPriority(kind, message)
        local immediatePacket = { prefix = prefix, message = message, distribution = distribution, target = target }
        local immediateCost = outgoingPacketCost(immediatePacket)
        local retryStartedAt
        updateOutgoingTokens(now)
        if outgoingPerformanceCount == 0 and not chatMessagingLocked() and outgoingTokens >= immediateCost then
            outgoingTokens = outgoingTokens - immediateCost
            local sent, retryable = sendAddonTrafficNow(prefix, message, distribution, target)
            if sent or not retryable then return sent end
            retryStartedAt = now
        end
        local replaceKey = replaceableTrafficKey(prefix, kind, distribution, target)
        local existing = replaceKey and outgoingReplaceable[replaceKey]
        local lifetime = replaceableTrafficLifetime(kind)
        if existing then
            existing.message, existing.guildKey = message, guildKey
            existing.expiresAt = lifetime and (now + lifetime) or nil
            if self.Diagnostics then self.Diagnostics:Trace("QUEUE_COALESCE", prefix, kind, #message, priority) end
            return true
        end
        if outgoingPerformanceCount >= PERFORMANCE_QUEUE_LIMIT then
            if self.Diagnostics then self.Diagnostics:Trace("QUEUE_DROP", "outgoing", prefix, kind, outgoingPerformanceCount) end
            return false
        end
        local packet = {
            prefix = prefix, message = message, distribution = distribution, target = target,
            guildKey = guildKey, kind = kind, replaceKey = replaceKey,
            expiresAt = lifetime and (now + lifetime) or nil,
            retryStartedAt = retryStartedAt,
        }
        local queue = outgoingPerformanceQueues[priority]
        queue.tail = queue.tail + 1
        queue.entries[queue.tail] = packet
        outgoingPerformanceCount = outgoingPerformanceCount + 1
        if replaceKey then outgoingReplaceable[replaceKey] = packet end
        if self.Diagnostics then self.Diagnostics:Trace("QUEUE_OUT", prefix, kind, #message, outgoingPerformanceCount, priority) end
        if not outgoingPerformanceScheduled then
            outgoingPerformanceScheduled = true
            C_Timer.After(retryStartedAt and CHAT_LOCKDOWN_RETRY_DELAY or OUTGOING_PACKET_SPACING, drainOutgoingPerformanceQueue)
        end
        return true
    end
    return sendAddonTrafficNow(prefix, message, distribution, target)
end

function iRC:IsChatMessagingLocked()
    return chatMessagingLocked()
end

local incomingTrafficStates = {}
local incomingTrafficLastCleanup = 0
local INCOMING_SENDER_STATE_LIMIT = 256
local INCOMING_PREFIX_POLICIES = {
    [iRC.Prefix] = { distributions = { GUILD = true, WHISPER = true }, guildWhispers = true },
    iRCGFRoster = { distributions = { GUILD = true, WHISPER = true }, guildWhispers = true },
    iRCGridV1 = { distributions = { GUILD = true, WHISPER = true, CHANNEL = true } },
    iRCLayerV1 = { distributions = { GUILD = true, PARTY = true, RAID = true, WHISPER = true, CHANNEL = true } },
    iRCShardV1 = { distributions = { PARTY = true, RAID = true, WHISPER = true } },
    iRCIconV1 = { distributions = { WHISPER = true } },
    iRCNotesV1 = { distributions = { GUILD = true, WHISPER = true }, guildWhispers = true },
    LayerSwap = { distributions = { GUILD = true, WHISPER = true, CHANNEL = true } },
}
local INCOMING_SCOPE_KINDS = {
    connection = {
        GF_AUDIT = true, GF_TRADE_EXCEPTIONS = true, GROUP_VIOLATION = true, GROUP_VIOLATION_ACK = true,
        GUILD_ACTIVATION = true, GUILD_ACTIVATION_REQUEST = true, GUILD_CONTACT_NOTE = true,
        GUILD_CONTACTS = true, GUILD_HOMEPAGE_CLASSES = true, GUILD_HOMEPAGE_DESC = true,
        GUILD_HOMEPAGE_ICON = true, GUILD_HOMEPAGE_TAG = true, GUILD_MASTER_RANK = true,
        GUILD_SETTINGS = true, HELLO = true, IDENT_ADMIN_MEMBER = true, IDENT_EVENT = true,
        IDENT_LINK_DECLINE = true, IDENT_LINK_REQUEST = true, IDENT_MEMBER = true, IDENT_REQUEST = true,
        IDENTITY_PERMISSION = true, INCIDENT_UPLOAD = true, MEMBER_PERMISSIONS = true,
        MEMBER_REMOVAL_PERMISSION = true, MGMT_CONFLICT = true, PRESENCE_REQUEST = true,
        PROF_REC = true, PROF_SUM = true, PROGRESS = true, RANK_MANAGEMENT_PERMISSION = true, RANK_PERMISSIONS = true,
        RECRUIT_REQUEST = true, RECRUIT_STATUS = true, RECRUITMENT_PERMISSION = true,
        ROSTER_HISTORY_PERMISSION = true, RULES = true, RULES_ACK = true, RULES_REQUEST = true,
    },
    ["race-locked"] = { Q = true, E = true, S = true, A = true, G = true, R = true, W = true },
    ["guild-map"] = { MAP_LAYER = true, MAP_POS = true },
    ["chat-icons"] = { ICON_REQ = true, ICON_STATUS = true },
    ["member-notes"] = { NOTES_HELLO = true, NOTES_PERMS = true, NOTES_GRANTS = true,
        NOTES_LIST = true, NOTES_WANT = true, NOTES_CHUNK = true, NOTES_END = true, NOTES_PAGE = true },
    ["race-grid"] = {
        CACHE_DATA = true, CACHE_GET = true, CACHE_OFFER = true, CACHE_REQUEST = true, GUILD_CLASS_BREAKDOWN = true,
        GUILD_DESC = true, GUILD_REPORT = true,
    },
    ["race-grid-channel"] = {
        GUILD_CLASS_BREAKDOWN = true, GUILD_DESC = true, GUILD_REPORT = true,
    },
    ["race-layer"] = { LAYER_STATE = true, LAYER_TRANSITION = true, LAYER_QUERY = true, LAYER_BOOK = true, LAYER_MISSING = true },
    ["race-layer-channel"] = { LAYER_STATE = true },
    ["layer-confirmation"] = { SHARD_CHECK_REQUEST = true, SHARD_CHECK_REPLY = true, SHARD_CHECK_RESULT = true },
}

-- Incoming traffic filtering ------------------------------------------------

local function incomingTrafficPolicy(kind)
    if kind == "NOTES_CHUNK" then return 512, 10, 0 end
    if kind == "NOTES_LIST" then return 128, 10, 0 end
    if kind == "NOTES_WANT" then return 32, 10, 0 end
    if kind == "NOTES_PAGE" or kind == "NOTES_END" then return 32, 10, 0 end
    if kind == "LAYER_BOOK" then return 240, 10, 0 end
    if kind:find("_REQUEST$", 1, false) then return 3, 10, 1 end
    if kind == "HELLO" or kind == "MAP_POS" or kind == "LAYER_STATE" then return 10, 10, 0.5 end
    if kind == "CACHE_DATA" then return 80, 10, 0 end
    if kind == "RULES" or kind == "GUILD_ACTIVATION" or kind:find("^GUILD_") then return 12, 10, 1 end
    return 40, 10, 0.25
end

function iRC:AcceptIncomingAddonTraffic(prefix, message, distribution, sender, scope)
    if self:HasSecretValues(prefix, message, distribution, sender) or type(prefix) ~= "string"
        or type(message) ~= "string" or type(distribution) ~= "string" or type(sender) ~= "string"
        or sender == "" or #message > 1024 then return false end
    local ownName = self:NormalizeName(self:GetPlayerName())
    local senderKey = self:NormalizeName(sender)
    if senderKey == "" or senderKey == ownName then return false end
    local prefixPolicy = INCOMING_PREFIX_POLICIES[prefix]
    if not prefixPolicy or not prefixPolicy.distributions[distribution] then return false end
    if prefixPolicy.guildWhispers and distribution == "WHISPER" and not self:IsGuildMemberName(sender) then return false end

    local now = GetTime and GetTime() or 0
    if now - incomingTrafficLastCleanup >= 60 then
        local count, oldestKey, oldestSeen = 0, nil, math.huge
        for key, state in pairs(incomingTrafficStates) do
            if now - (state.lastSeen or 0) > 60 then incomingTrafficStates[key] = nil
            else
                count = count + 1
                if state.lastSeen < oldestSeen then oldestKey, oldestSeen = key, state.lastSeen end
            end
        end
        if count >= INCOMING_SENDER_STATE_LIMIT and oldestKey then incomingTrafficStates[oldestKey] = nil end
        incomingTrafficLastCleanup = now
    end
    local kind = message:match("^([A-Z][A-Z0-9_]*)") or "OTHER"
    local allowedKinds = INCOMING_SCOPE_KINDS[scope]
    if allowedKinds and not allowedKinds[kind] then return false end
    local limit, window, duplicateWindow = incomingTrafficPolicy(kind)
    local key = table.concat({ tostring(scope or prefix), senderKey, kind }, "\031")
    local state = incomingTrafficStates[key]
    if not state or now - (state.windowStartedAt or 0) >= window then
        if not state then
            local count, oldestKey, oldestSeen = 0, nil, math.huge
            for existingKey, existingState in pairs(incomingTrafficStates) do
                count = count + 1
                if (existingState.lastSeen or 0) < oldestSeen then
                    oldestKey, oldestSeen = existingKey, existingState.lastSeen or 0
                end
            end
            if count >= INCOMING_SENDER_STATE_LIMIT and oldestKey then incomingTrafficStates[oldestKey] = nil end
        end
        state = { windowStartedAt = now, count = 0, duplicates = {} }
        incomingTrafficStates[key] = state
    end
    state.lastSeen = now
    local previous = state.duplicates[message]
    if duplicateWindow > 0 and previous and now - previous < duplicateWindow then
        if self.Diagnostics then self.Diagnostics:Trace("RATE_DROP", "duplicate", prefix, kind, sender) end
        return false
    end
    if state.count >= limit then
        if self.Diagnostics then self.Diagnostics:Trace("RATE_DROP", "incoming", prefix, kind, sender, state.count) end
        return false
    end
    state.count = state.count + 1
    if duplicateWindow > 0 then state.duplicates[message] = now end
    -- A chat name or channel roster alone does not prove that an iRC client
    -- answered. Only packets accepted by a feature's message filter count.
    if allowedKinds and prefix ~= "LayerSwap" then rememberWhisperTargetOnline(sender) end
    return true
end

local trafficBuckets = { incoming = {}, outgoing = {} }
local trafficTypeBuckets = {}
local trafficFrame
local monitoredPrefixes = {
    iRCConnV1 = true, iRCGridV1 = true, iRCLayerV1 = true,
    iRCIconV1 = true, iRCGFRoster = true,
    iRCNotesV1 = true,
}

-- Lightweight diagnostics --------------------------------------------------

function iRC:RecordTrafficBytes(direction, bytes, prefix, message)
    if not self.TrafficMonitorEnabled then return end
    bytes = tonumber(bytes) or 0
    local buckets = direction == "in" and trafficBuckets.incoming or trafficBuckets.outgoing
    local second = math.floor(GetTime and GetTime() or 0)
    local slot = second % 60 + 1
    local bucket = buckets[slot]
    if not bucket or bucket.second ~= second then
        bucket = { second = second, bytes = 0 }
        buckets[slot] = bucket
    end
    bucket.bytes = bucket.bytes + bytes
    local kind = type(message) == "string" and message:match("^([A-Z][A-Z0-9_]*)") or nil
    local label = tostring(prefix or "?") .. "/" .. (kind or "other")
    local typeBuckets = trafficTypeBuckets[label]
    if not typeBuckets then typeBuckets = {}; trafficTypeBuckets[label] = typeBuckets end
    local typeBucket = typeBuckets[slot]
    if not typeBucket or typeBucket.second ~= second then
        typeBucket = { second = second, incoming = 0, outgoing = 0 }
        typeBuckets[slot] = typeBucket
    end
    if direction == "in" then typeBucket.incoming = typeBucket.incoming + bytes
    else typeBucket.outgoing = typeBucket.outgoing + bytes end
end

function iRC:GetTrafficBytesLastMinute()
    local now = math.floor(GetTime and GetTime() or 0)
    local function total(buckets)
        local bytes = 0
        for _, bucket in pairs(buckets) do
            if bucket.second > now - 60 and bucket.second <= now then bytes = bytes + bucket.bytes end
        end
        return bytes
    end
    return total(trafficBuckets.incoming), total(trafficBuckets.outgoing)
end

function iRC:GetTrafficHotspots()
    local now, rows = math.floor(GetTime and GetTime() or 0), {}
    for label, buckets in pairs(trafficTypeBuckets) do
        local incoming, outgoing = 0, 0
        for _, bucket in pairs(buckets) do
            if bucket.second > now - 60 and bucket.second <= now then
                incoming = incoming + bucket.incoming
                outgoing = outgoing + bucket.outgoing
            end
        end
        if incoming + outgoing > 0 then
            rows[#rows + 1] = { label = label, incoming = incoming, outgoing = outgoing, bytes = incoming + outgoing }
        end
    end
    table.sort(rows, function(a, b) return a.bytes > b.bytes end)
    return rows
end

function iRC:SetTrafficMonitorEnabled(enabled)
    enabled = enabled == true and (self.Diagnostics and self.Diagnostics.enabled)
    self.TrafficMonitorEnabled = enabled
    if not enabled then
        if trafficFrame then trafficFrame:UnregisterAllEvents() end
        wipe(trafficBuckets.incoming)
        wipe(trafficBuckets.outgoing)
        wipe(trafficTypeBuckets)
        return
    end
    if not trafficFrame then
        trafficFrame = CreateFrame("Frame")
        trafficFrame:SetScript("OnEvent", function(_, event, ...)
            if event == "CHAT_MSG_ADDON" then
                local prefix, message, _, sender = ...
                if not iRC:HasSecretValues(prefix, message, sender) and monitoredPrefixes[prefix]
                    and type(prefix) == "string" and type(message) == "string"
                    and iRC:NormalizeName(sender) ~= iRC:NormalizeName(iRC:GetPlayerName()) then
                    iRC:RecordTrafficBytes("in", #prefix + #(message or ""), prefix, message)
                end
            elseif event == "CHAT_MSG_CHANNEL" then
                local message, sender = ...
                local channelName = select(9, ...)
                if not iRC:IsSecretValue(message) and not iRC:IsSecretValue(sender)
                    and not iRC:IsSecretValue(channelName)
                    and type(message) == "string" and channelName == "iRCCommsV1"
                    and iRC:NormalizeName(sender) ~= iRC:NormalizeName(iRC:GetPlayerName()) then
                    local publicPrefix = message:match("^(iRC[%w]+):")
                    if monitoredPrefixes[publicPrefix] then
                        iRC:RecordTrafficBytes("in", #message, publicPrefix, "CHANNEL")
                    end
                end
            end
        end)
    end
    trafficFrame:RegisterEvent("CHAT_MSG_ADDON")
    trafficFrame:RegisterEvent("CHAT_MSG_CHANNEL")
end

local functionProfileBuckets = {}
local wrappedFunctions = {}
local functionProfileTargets = {
    { "GetConnection" }, { "GetConnectionRules" }, { "IsGuildFoundRequired" },
    { "GetGuildFoundTradeStatus" }, { "GetGuildRosterSnapshot" }, { "GetGuildRosterRows" },
    { "GetMemberVerification" }, { "FindConnectionProfile" }, { "CheckPresenceMismatches" },
    { "GetRaceOverview" }, { "GetGlobalRaceOverview" },
    { "ConnectionDashboard", "Refresh" }, { "ConnectionDashboard", "RenderVisibleRows" },
    { "GuildMap", "UpdatePins" }, { "GuildMap", "Cleanup" },
    { "RaceGrid", "Refresh" }, { "RaceGrid", "BuildOwnGuildReports" },
    { "RaceLockedSync", "GetStatus" }, { "RaceLockedSync", "DescribeStatus" },
    { "Professions", "CollectSkills" }, { "Professions", "CollectOpenRecipes" },
    { "Enforcement", "CheckGroup" }, { "Enforcement", "CheckTradeRestriction" },
}

function iRC:RecordFunctionTime(label, elapsed)
    local second = math.floor(GetTime and GetTime() or 0)
    local buckets = functionProfileBuckets[label]
    if not buckets then buckets = {}; functionProfileBuckets[label] = buckets end
    local slot = second % 60 + 1
    local bucket = buckets[slot]
    if not bucket or bucket.second ~= second then
        bucket = { second = second, ms = 0, calls = 0, peak = 0 }
        buckets[slot] = bucket
    end
    bucket.ms = bucket.ms + math.max(0, elapsed)
    bucket.calls = bucket.calls + 1
    bucket.peak = math.max(bucket.peak or 0, elapsed)
    if self.Diagnostics then self.Diagnostics:RecordSlowOperation(label, elapsed) end
end

function iRC:GetFunctionHotspots()
    local now, rows = math.floor(GetTime and GetTime() or 0), {}
    for label, buckets in pairs(functionProfileBuckets) do
        local ms, calls, peak = 0, 0, 0
        for _, bucket in pairs(buckets) do
            if bucket.second > now - 60 and bucket.second <= now then
                ms, calls, peak = ms + bucket.ms, calls + bucket.calls, math.max(peak, bucket.peak or 0)
            end
        end
        if calls > 0 then rows[#rows + 1] = { label = label, ms = ms, calls = calls, peak = peak } end
    end
    table.sort(rows, function(a, b) return a.ms > b.ms end)
    return rows
end

function iRC:SetFunctionProfilerEnabled(enabled)
    enabled = enabled == true and (self.Diagnostics and self.Diagnostics.enabled)
        and type(debugprofilestop) == "function"
    if enabled == self.FunctionProfilerEnabled then return end
    self.FunctionProfilerEnabled = enabled
    if not enabled then
        for _, entry in ipairs(wrappedFunctions) do
            if entry.owner[entry.method] == entry.wrapper then entry.owner[entry.method] = entry.original end
        end
        wipe(wrappedFunctions)
        wipe(functionProfileBuckets)
        return
    end
    wipe(functionProfileBuckets)
    for _, target in ipairs(functionProfileTargets) do
        local owner = target[2] and self[target[1]] or self
        local method = target[2] or target[1]
        local original = owner and owner[method]
        if type(original) == "function" then
            local label = target[2] and (target[1] .. ":" .. method) or ("iRC:" .. method)
            local function finish(startedAt, ...)
                self:RecordFunctionTime(label, debugprofilestop() - startedAt)
                return ...
            end
            local wrapper = function(...) return finish(debugprofilestop(), original(...)) end
            owner[method] = wrapper
            wrappedFunctions[#wrappedFunctions + 1] = { owner = owner, method = method, original = original, wrapper = wrapper }
        end
    end
end

local DEFAULT_SETTINGS = {
    mainWindowScale = 1,
    mainPanelDefaultTab = "__LAST__",
    memberListSort = "NAME",
    shareGlobalRaceGrid = true,
    debugMode = false,
    showAttentionReminders = true,
    excludeAltsFromGuildSnapshot = true,
    showGuildMap = true,
    guildMapPinSize = 12,
    shareGuildMapPosition = true,
    showLayerPanel = true,
    layerPanelPoint = "TOP",
    layerPanelRelativePoint = "TOP",
    layerPanelX = 0,
    layerPanelY = -90,
    layerPanelScale = 1,
    layerPanelLocked = false,
    disableLayerSwapHostOnLogin = false,
}
local savedVariablesReady = false
local startupSettings = {}

iRC.DefaultConnectionRules = {
    guildRace = "",
    guildClass = "",
    requireIRC = false,
    raceLock = false,
    classLock = false,
    nativeTongueOnly = false,
    selfFoundOnly = false,
    guildFoundOnly = false,
    level60GuildFound = false,
    allowLevel60WithoutSelfFound = false,
    sameRaceGroupsOnly = false,
    sameRaceMinimumLevel = 1,
    allowLevel60MixedRaceGroups = false,
    guildGroupsOnly = false,
    guildGroupsMinimumLevel = 1,
    guildFoundTradeExceptions = false,
    guildMapEnabled = false,
    enableGuildLevel60Message = true,
    guildLevelAnnouncementMinimum = 60,
    enableGuildProfessionMessage = false,
    guildProfessionAnnouncementSkill = 300,
    enableGuildDeathMessage = true,
    guildContacts = "",
}

-- Defaults and rules normalization -----------------------------------------

local function normalizeProgressionRules(rules)
    if rules.guildFoundOnly == true then
        rules.selfFoundOnly = false
        rules.level60GuildFound = false
        rules.allowLevel60WithoutSelfFound = false
    elseif rules.selfFoundOnly == true then
        -- level60GuildFound is the optional "Self-Found, then Guild-Found at
        -- 60" sub-rule. It may coexist with Self-Found, but never with the
        -- alternative unrestricted-at-60 setting.
        if rules.level60GuildFound == true then rules.allowLevel60WithoutSelfFound = false end
    elseif rules.level60GuildFound == true then
        -- Without Self-Found this flag represents the combined
        -- Self-Found-or-Guild-Found progression choice.
        rules.allowLevel60WithoutSelfFound = false
    else
        rules.allowLevel60WithoutSelfFound = false
    end
end

iRC.DefaultRankPermissions = {
    verification = 1, presence = 1, incidents = 1,
    tradeExceptions = 1, notifications = 1, homepage = 1, rosterHistory = 1,
    identity = 1, memberRemoval = 1, rankManagement = 1, recruitment = 1,
    notesView = 1, notesAdd = 1, notesManage = 1,
}
iRC.PermissionOrder = {
    "verification", "presence", "incidents", "tradeExceptions", "notifications",
    "homepage", "rosterHistory", "identity", "memberRemoval",
    "rankManagement", "recruitment", "notesView", "notesAdd", "notesManage",
}
iRC.GuildHomepageDescriptionMaxLength = 160
iRC.GuildHomepageIcons = {
    "Interface\\Icons\\INV_Misc_QuestionMark", "Interface\\Icons\\INV_BannerPVP_01", "Interface\\Icons\\INV_BannerPVP_02",
    "Interface\\Icons\\INV_Shield_05", "Interface\\Icons\\INV_Shield_06", "Interface\\Icons\\INV_Shield_09",
    "Interface\\Icons\\INV_Sword_27", "Interface\\Icons\\INV_Axe_09", "Interface\\Icons\\INV_Hammer_04",
    "Interface\\Icons\\INV_Helmet_06", "Interface\\Icons\\INV_Helmet_24", "Interface\\Icons\\INV_Crown_01",
    "Interface\\Icons\\Spell_Holy_PrayerOfHealing", "Interface\\Icons\\Spell_Shadow_RaiseDead", "Interface\\Icons\\Spell_Nature_ProtectionformNature",
    "Interface\\Icons\\Ability_Warrior_BattleShout", "Interface\\Icons\\Ability_Rogue_MasterOfSubtlety", "Interface\\Icons\\Ability_Hunter_BeastCall",
    "Interface\\Icons\\Achievement_GuildPerk_EverybodysFriend", "Interface\\Icons\\Achievement_GuildPerk_HastyHearth",
    "Interface\\Icons\\INV_Sword_39", "Interface\\Icons\\INV_Axe_04", "Interface\\Icons\\INV_Hammer_05",
    "Interface\\Icons\\INV_Staff_13", "Interface\\Icons\\INV_Misc_TabardPVP_02", "Interface\\Icons\\INV_Helmet_01",
    "Interface\\Icons\\INV_Helmet_08", "Interface\\Icons\\INV_Misc_Gem_Ruby_02", "Interface\\Icons\\INV_Misc_Orb_01",
    "Interface\\Icons\\INV_Misc_Book_09", "Interface\\Icons\\INV_Misc_Map_01", "Interface\\Icons\\INV_Misc_Key_03",
    "Interface\\Icons\\Spell_Holy_HolyProtection", "Interface\\Icons\\Spell_Nature_StoneClawTotem",
    "Interface\\Icons\\Spell_Fire_Fire", "Interface\\Icons\\Spell_Frost_FrostBolt02",
}

iRC.DefaultGuildFoundTradeExceptions = {
    outgoingMail = false,
    conjured = false, healthstones = false, questItems = false,
    customItems = false, lockpickOutgoing = false, lockpickIncoming = false,
    warlockSummons = false, magePortals = false,
}

local LOCKPICK_ITEMS = { 16882, 16883, 16884, 16885, 4632, 4633, 4634, 4636, 4637, 4638, 5758, 5759, 5760, 6354, 6355, 6712, 12033, 13875, 13918 }
iRC.GuildFoundTradeExceptionItems = {
    conjured = { 5350, 2288, 2136, 3772, 8077, 8078, 8079, 5349, 1113, 1114, 1487, 8075, 8076, 22895 },
    healthstones = { 5512, 19004, 19005, 5511, 19006, 19007, 5509, 19008, 19009, 5510, 19010, 19011, 9421, 19012, 19013 },
    questItems = { 7740, 7741 },
    lockpickOutgoing = LOCKPICK_ITEMS,
    lockpickIncoming = LOCKPICK_ITEMS,
}
-- Both directions offer the same item catalogue, but keep independent
-- selections because giving a lockbox to a rogue and returning it are
-- different trade permissions.

iRC.GuildFoundTradeExceptionItemNames = {
    [5350] = "Conjured Water", [2288] = "Conjured Fresh Water", [2136] = "Conjured Purified Water",
    [3772] = "Conjured Spring Water", [8077] = "Conjured Mineral Water", [8078] = "Conjured Sparkling Water",
    [8079] = "Conjured Crystal Water", [5349] = "Conjured Muffin", [1113] = "Conjured Bread",
    [1114] = "Conjured Rye", [1487] = "Conjured Pumpernickel", [8075] = "Conjured Sourdough",
    [8076] = "Conjured Sweet Roll", [22895] = "Conjured Cinnamon Roll",
    [5512] = "Minor Healthstone", [19004] = "Minor Healthstone", [19005] = "Minor Healthstone",
    [5511] = "Lesser Healthstone", [19006] = "Lesser Healthstone", [19007] = "Lesser Healthstone",
    [5509] = "Healthstone", [19008] = "Healthstone", [19009] = "Healthstone", [5510] = "Greater Healthstone",
    [19010] = "Greater Healthstone", [19011] = "Greater Healthstone", [9421] = "Major Healthstone",
    [19012] = "Major Healthstone", [19013] = "Major Healthstone",
    [7740] = "Gni'kiv Medallion", [7741] = "The Shaft of Tsol",
    [16882] = "Battered Junkbox", [16883] = "Worn Junkbox", [16884] = "Sturdy Junkbox",
    [16885] = "Heavy Junkbox", [4632] = "Ornate Bronze Lockbox", [4633] = "Heavy Bronze Lockbox",
    [4634] = "Iron Lockbox", [4636] = "Strong Iron Lockbox", [4637] = "Steel Lockbox",
    [4638] = "Reinforced Steel Lockbox", [5758] = "Mithril Lockbox", [5759] = "Thorium Lockbox",
    [5760] = "Eternium Lockbox", [6354] = "Small Locked Chest", [6355] = "Sturdy Locked Chest",
    [6712] = "Clockwork Box", [12033] = "Thaurissan Family Jewels", [13875] = "Ironbound Locked Chest",
    [13918] = "Reinforced Locked Chest",
}

iRC.GuildRaceOrder = { "HUMAN", "DWARF", "NIGHTELF", "GNOME", "ORC", "SCOURGE", "TAUREN", "TROLL", "SKYBORNE" }
iRC.GuildRaceTBCOrder = { "DRAENEI", "BLOODELF" }
local GuildRaceLookup = {}
for _, race in ipairs(iRC.GuildRaceOrder) do GuildRaceLookup[race] = true end
for _, race in ipairs(iRC.GuildRaceTBCOrder) do GuildRaceLookup[race] = true end
iRC.GuildClassOrder = { "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID" }
local GuildClassLookup = {}
for _, class in ipairs(iRC.GuildClassOrder) do GuildClassLookup[class] = true end

-- Messages, localization, and shared UI helpers ----------------------------

function iRC:Print(message)
    print(self.Colors.iRC .. "[iRC]: " .. self.Colors.Reset .. tostring(message))
end

function iRC:DebugMsg(message, level)
    if not self:GetSettings().debugMode then return end
    local L = self.L or {}
    local prefix = level == 3 and L.DEBUG_INFO or (level == 2 and L.DEBUG_WARNING or L.DEBUG_ERROR)
    print((prefix or "") .. tostring(message) .. (L.DEBUG_RESET or ""))
end

function iRC:Text(key, ...)
    local value = self.L and self.L[key] or key
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end

function iRC:GetDisplayVersion()
    return self.Version
end

local newestVersionSeen

local function versionParts(version)
    local parts = {}
    for value in tostring(version or ""):gmatch("%d+") do
        parts[#parts + 1] = tonumber(value) or 0
        if #parts == 3 then break end
    end
    return #parts == 3 and parts or nil
end

local function isNewerVersion(candidate, current)
    local candidateParts, currentParts = versionParts(candidate), versionParts(current)
    if not candidateParts or not currentParts then return false end
    for index = 1, 3 do
        if candidateParts[index] ~= currentParts[index] then
            return candidateParts[index] > currentParts[index]
        end
    end
    return false
end

local function isTestRevision(version)
    local count = 0
    for _ in tostring(version or ""):gmatch("%d+") do count = count + 1 end
    return count > 3
end

function iRC:CheckForNewVersion(version)
    -- Test revisions are shared for compatibility diagnostics, but must never
    -- advertise themselves as public updates or show update notices locally.
    if isTestRevision(self.Version) or isTestRevision(version) then return false end
    if not isNewerVersion(version, self.Version) then return false end
    if newestVersionSeen and not isNewerVersion(version, newestVersionSeen) then return false end
    local settings = self:GetSettings()
    local lastVersion = tostring(settings.newVersionNoticeVersion or "")
    local lastAt = math.floor(tonumber(settings.newVersionNoticeAt) or 0)
    if not isNewerVersion(version, lastVersion) and time() - lastAt < 86400 then
        newestVersionSeen = version
        return false
    end
    newestVersionSeen = version
    settings.newVersionNoticeVersion = version
    settings.newVersionNoticeAt = time()
    self:Print(self.Colors.Yellow .. self:Text("NEW_VERSION_AVAILABLE", version) .. self.Colors.Reset)
    return true
end

function iRC:PrintLoaded()
    print(self:Text("ADDON_PREFIX") .. self:Text("LOADED", self.Title,
        self.GameVersionName, self:GetDisplayVersion()))
end

function iRC:CloseWindowsExcept(keptFrame)
    local windows = {
        self.SettingsFrame,
        self.MainUI and self.MainUI.frame,
        self.ConnectionDashboard and self.ConnectionDashboard.frame,
        self.Guide and self.Guide.frame,
    }
    for _, window in pairs(windows) do
        if window and window ~= keptFrame and window.IsShown and window:IsShown() then window:Hide() end
    end
end

function iRC:CloseOtherAddonMenus()
    local iWR = _G.iWR
    local windows = {
        _G.iNIFSettingsFrame, _G.iNIFRollTracker,
        _G.iSTSettingsFrame, _G.iSTQuickMacroFrame,
        iWR and iWR.SettingsFrame, _G.iWRDatabaseFrame,
    }
    for _, window in pairs(windows) do
        if window:IsShown() then window:Hide() end
    end
    if iWR and iWR.HideNoteEditorForAddonMenu then
        iWR:HideNoteEditorForAddonMenu()
    end
end

function iRC:CloseAllWindows()
    self:CloseWindowsExcept(nil)
end

local PANEL_BACKDROP = {
    bgFile = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Buttons\\WHITE8X8",
    edgeSize = 1,
}

local panelColors = {
    window = { 0.023, 0.020, 0.017, 0.98 },
    header = { 0.048, 0.039, 0.030, 0.98 },
    sidebar = { 0.039, 0.033, 0.027, 0.98 },
    content = { 0.027, 0.024, 0.021, 0.98 },
    raised = { 0.057, 0.048, 0.038, 0.98 },
    control = { 0.075, 0.061, 0.044, 0.98 },
    controlBorder = { 0.36, 0.29, 0.20, 1 },
    selected = { 0.15, 0.10, 0.047, 1 },
    edge = { 0.38, 0.29, 0.18, 1 },
    rule = { 0.26, 0.21, 0.15, 0.90 },
    clear = { 0, 0, 0, 0 },
    category = { 0.93, 0.75, 0.48 },
    text = { 0.97, 0.92, 0.83 },
    muted = { 0.77, 0.71, 0.62 },
    disabled = { 0.51, 0.48, 0.43 },
}
iRC.PanelColors = panelColors

function iRC:StylePanelSurface(frame, color, border)
    frame:SetBackdrop(PANEL_BACKDROP)
    frame:SetBackdropColor(unpack(color))
    frame:SetBackdropBorderColor(unpack(border or panelColors.rule))
end

function iRC:StylePanelNavigation(button, horizontal)
    button.panelFace = button:CreateTexture(nil, "BACKGROUND")
    button.panelFace:SetAllPoints(button)
    button.panelFace:SetColorTexture(unpack(panelColors.control))

    button.panelSelection = button:CreateTexture(nil, "BACKGROUND")
    button.panelSelection:SetAllPoints(button)
    button.panelSelection:SetColorTexture(unpack(panelColors.selected))
    button.panelSelection:Hide()

    button.panelAccent = button:CreateTexture(nil, "ARTWORK")
    if horizontal then
        button.panelAccent:SetPoint("BOTTOMLEFT", 3, 0)
        button.panelAccent:SetPoint("BOTTOMRIGHT", -3, 0)
        button.panelAccent:SetHeight(2)
    else
        button.panelAccent:SetPoint("TOPLEFT", 0, -4)
        button.panelAccent:SetPoint("BOTTOMLEFT", 0, 4)
        button.panelAccent:SetWidth(2)
    end
    button.panelAccent:SetColorTexture(unpack(self.ColorValues.Orange))
    button.panelAccent:Hide()

    button.panelHover = button:CreateTexture(nil, "HIGHLIGHT")
    button.panelHover:SetAllPoints(button)
    button.panelHover:SetColorTexture(1, 0.78, 0.48, 0.08)
end

function iRC:UpdatePanelNavigation(button, label, active, unavailable)
    local selected = active and not unavailable
    button.panelFace:SetShown(not selected)
    button.panelFace:SetAlpha(unavailable and 0.4 or 1)
    button.panelSelection:SetShown(selected)
    button.panelAccent:SetShown(selected)
    button.panelHover:SetAlpha(unavailable and 0 or 1)
    label:SetTextColor(unpack(unavailable and panelColors.disabled or selected and panelColors.text or panelColors.muted))
end

function iRC:CreatePanelFilterButton(parent, width, height, text)
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(width, height)
    self:StylePanelNavigation(button, true)
    button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    button.text:SetPoint("LEFT", 5, 0)
    button.text:SetPoint("RIGHT", -5, 0)
    button.text:SetJustifyH("CENTER")
    button.text:SetWordWrap(false)
    button.text:SetText(text)
    self:UpdatePanelNavigation(button, button.text, false)
    return button
end

function iRC:CreatePanelCloseButton(parent, onClick)
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(28, 28)
    local hover = button:CreateTexture(nil, "HIGHLIGHT")
    hover:SetAllPoints(button)
    hover:SetColorTexture(1, 0.72, 0.35, 0.12)
    for _, direction in ipairs({ -1, 1 }) do
        local line = button:CreateLine(nil, "ARTWORK")
        line:SetStartPoint("CENTER", button, -4, direction * 4)
        line:SetEndPoint("CENTER", button, 4, -direction * 4)
        line:SetThickness(1.5)
        line:SetColorTexture(unpack(panelColors.text))
    end
    button:SetScript("OnClick", onClick)
    return button
end

function iRC:CreatePanelHeader(frame, height)
    local header = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    header:SetPoint("TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", -1, -1)
    header:SetHeight(height)
    self:StylePanelSurface(header, panelColors.header, panelColors.clear)
    local rule = header:CreateTexture(nil, "ARTWORK")
    rule:SetPoint("BOTTOMLEFT", 0, 0)
    rule:SetPoint("BOTTOMRIGHT", 0, 0)
    rule:SetHeight(1)
    rule:SetColorTexture(unpack(panelColors.rule))
    local close = self:CreatePanelCloseButton(header, function() frame:Hide() end)
    close:SetPoint("RIGHT", -9, 0)
    header.CloseButton = close
    return header
end

function iRC:CreateAppHeader(frame, context)
    local header = self:CreatePanelHeader(frame, 57)
    local logo = header:CreateTexture(nil, "ARTWORK")
    logo:SetSize(30, 30)
    logo:SetPoint("LEFT", 17, 0)
    logo:SetTexture(self.IconPath)

    local title = header:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 57, -10)
    title:SetText(self.Title or self.DisplayName)
    header.title = title

    local subtitle = header:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -5)
    subtitle:SetJustifyH("LEFT")
    subtitle:SetWordWrap(false)
    subtitle:SetTextColor(unpack(panelColors.muted))
    if context then subtitle:SetText(context .. " · v" .. self:GetDisplayVersion()) end
    header.subtitle = subtitle

    return header
end

function iRC:StyleScrollFrame(scrollFrame)
    if not scrollFrame then return end
    local scrollBar = scrollFrame.ScrollBar
    if not scrollBar and scrollFrame.GetName then
        local name = scrollFrame:GetName()
        scrollBar = name and _G[name .. "ScrollBar"] or nil
    end
    if not scrollBar or scrollBar.iRCStyled then return end
    scrollBar.iRCStyled = true

    local function hideArrow(button)
        if button then
            button:SetAlpha(0)
            button:EnableMouse(false)
            button:SetSize(1, 1)
        end
    end
    hideArrow(scrollBar.ScrollUpButton or scrollBar.UpButton)
    hideArrow(scrollBar.ScrollDownButton or scrollBar.DownButton)

    local thumb = scrollBar.GetThumbTexture and scrollBar:GetThumbTexture()
        or scrollBar.ThumbTexture or scrollBar.ScrollThumb
    for _, region in ipairs({ scrollBar:GetRegions() }) do
        if region ~= thumb and region.SetAlpha then region:SetAlpha(0) end
    end

    scrollBar:ClearAllPoints()
    scrollBar:SetPoint("TOPRIGHT", scrollFrame, "TOPRIGHT", 13, -3)
    scrollBar:SetPoint("BOTTOMRIGHT", scrollFrame, "BOTTOMRIGHT", 13, 3)
    scrollBar:SetWidth(8)
    scrollBar.iRCTrack = scrollBar:CreateTexture(nil, "BACKGROUND")
    scrollBar.iRCTrack:SetAllPoints()
    scrollBar.iRCTrack:SetColorTexture(0.035, 0.03, 0.025, 0.82)

    if thumb and thumb.SetTexture then
        thumb:SetTexture("Interface\\BUTTONS\\WHITE8X8")
        thumb:SetVertexColor(1, 0.56, 0.08, 0.92)
        thumb:SetWidth(6)
    else
        scrollBar:SetAlpha(0)
    end
end

-- Apply compact search styling with a dark field, a search icon, and a clear
-- button that only appears while a query is present.
function iRC:StyleSearchBox(editBox, placeholder)
    if not editBox or editBox.iRCSearchStyled then return editBox end
    editBox.iRCSearchStyled = true

    for _, region in ipairs({ editBox:GetRegions() }) do
        if region.IsObjectType and region:IsObjectType("Texture") then region:SetAlpha(0) end
    end

    local backdrop = editBox
    if not editBox.SetBackdrop then
        local parent = editBox:GetParent()
        local parentLevel = parent and parent:GetFrameLevel() or 0
        if editBox:GetFrameLevel() <= parentLevel then editBox:SetFrameLevel(parentLevel + 1) end
        backdrop = CreateFrame("Frame", nil, parent, "BackdropTemplate")
        backdrop:SetAllPoints(editBox)
        backdrop:SetFrameStrata(editBox:GetFrameStrata())
        backdrop:SetFrameLevel(math.max(0, editBox:GetFrameLevel() - 1))
        backdrop:EnableMouse(false)
        editBox:HookScript("OnShow", function() backdrop:Show() end)
        editBox:HookScript("OnHide", function() backdrop:Hide() end)
        -- IsShown() ignores hidden ancestors. During panel construction that
        -- left the sibling backdrop visible even after the edit box itself was
        -- hidden, so it later appeared behind unrelated page controls.
        backdrop:SetShown(editBox:IsShown() and (not editBox.IsVisible or editBox:IsVisible()))
    end
    backdrop:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })
    backdrop:SetBackdropColor(0.034, 0.030, 0.025, 1)
    backdrop:SetBackdropBorderColor(0.28, 0.23, 0.17, 1)
    editBox.iRCSearchBackdrop = backdrop
    editBox:SetHeight(24)
    editBox:SetTextInsets(31, 28, 0, 0)
    if editBox.SetHighlightColor then editBox:SetHighlightColor(1, 0.59, 0.09, 0.28) end

    local icon = editBox:CreateTexture(nil, "ARTWORK")
    icon:SetSize(15, 15)
    icon:SetPoint("LEFT", editBox, "LEFT", 9, 0)
    icon:SetTexture("Interface\\Icons\\INV_Misc_Spyglass_03")
    icon:SetDesaturated(true)
    icon:SetVertexColor(0.78, 0.66, 0.43)
    editBox.iRCSearchIcon = icon

    if placeholder then
        placeholder:ClearAllPoints()
        placeholder:SetPoint("LEFT", editBox, "LEFT", 31, 0)
        placeholder:SetPoint("RIGHT", editBox, "RIGHT", -28, 0)
        placeholder:SetJustifyH("LEFT")
    end

    local clear = CreateFrame("Button", nil, editBox)
    clear:SetSize(22, 20)
    clear:SetPoint("RIGHT", editBox, "RIGHT", -2, 0)
    clear:SetFrameLevel(editBox:GetFrameLevel() + 2)
    clear.text = clear:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    clear.text:SetPoint("CENTER", 0, 1)
    clear.text:SetText("x")
    clear.text:SetTextColor(0.72, 0.58, 0.36)
    clear:SetScript("OnEnter", function(self) self.text:SetTextColor(1, 0.59, 0.09) end)
    clear:SetScript("OnLeave", function(self) self.text:SetTextColor(0.72, 0.58, 0.36) end)
    clear:SetScript("OnClick", function()
        editBox:SetText("")
        editBox:ClearFocus()
    end)
    clear:SetShown(editBox:GetText() ~= "")
    editBox.iRCSearchClear = clear

    editBox:HookScript("OnTextChanged", function(self)
        self.iRCSearchClear:SetShown(self:GetText() ~= "")
    end)
    editBox:HookScript("OnEditFocusGained", function(self)
        self.iRCSearchBackdrop:SetBackdropColor(0.045, 0.038, 0.030, 1)
        self.iRCSearchBackdrop:SetBackdropBorderColor(1, 0.59, 0.09, 1)
    end)
    editBox:HookScript("OnEditFocusLost", function(self)
        self.iRCSearchBackdrop:SetBackdropColor(0.034, 0.030, 0.025, 1)
        self.iRCSearchBackdrop:SetBackdropBorderColor(0.28, 0.23, 0.17, 1)
    end)
    return editBox
end

-- Safe values and identity normalization -----------------------------------

function iRC:IsSecretValue(value)
    local checker = _G and _G.issecretvalue
    return type(checker) == "function" and checker(value) == true
end

function iRC:HasSecretValues(...)
    for index = 1, select("#", ...) do
        if self:IsSecretValue(select(index, ...)) then return true end
    end
    return false
end

function iRC:NormalizeName(name)
    if self:IsSecretValue(name) then return "" end
    if type(name) ~= "string" or name == "" then return "" end
    name = name:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    if self:IsForeverClient() then
        name = name:gsub("%-", " "):gsub("%s+", " ")
        return string.lower(name)
    end
    return string.lower((name:match("^([^-]+)") or name))
end

function iRC:IsForeverClient()
    local toc = tonumber(self.GameTocVersion) or 0
    return toc >= 16000 and toc < 20000
end

-- Forever's NPC identifiers are unsuitable for sharing a world reference.
-- The local reader is independent of this network and registry guard.
iRC.LayerDetectionUnavailable = iRC:IsForeverClient()

function iRC:SupportsTBCPlayableRaces()
    return self:IsForeverClient() or (tonumber(self.GameTocVersion) or 0) >= 20000
end

-- Only a current iRC reply proves that a member has the required addon.
function iRC:IsLiveAddonState(state)
    return state == "verified"
end

function iRC:IsAttentionVerificationState(state)
    return not self:IsLiveAddonState(state)
        and state ~= "offline"
        and state ~= "inactive"
        and state ~= "optional"
end

-- Local Self-Found evidence -------------------------------------------------

function iRC:GetSelfFoundState()
    iRCCharDB = iRCCharDB or {}
    local history = iRCCharDB.selfFoundHistory
    local cached = iRCCharDB.selfFoundLastKnown
    if cached == nil and type(history) == "table" and history.currentlyActive ~= nil then
        cached = history.currentlyActive and true or false
    end

    -- Forever makes aura data secret while combat restrictions are active.
    -- Calling any aura enumeration API from tainted addon code can raise an
    -- error, so retain the last safe out-of-combat observation instead.
    if self:IsForeverClient() and self:IsCombatTrafficBlocked() then
        return cached == true
    end

    if not C_UnitAuras then return cached == true end

    local ok, aura
    if type(C_UnitAuras.GetPlayerAuraBySpellID) == "function" then
        ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, 431567)
        if ok then
            local active = aura ~= nil
            iRCCharDB.selfFoundLastKnown = active
            return active
        end
    end

    -- Never fall back to aura enumeration on Forever. Its aura indices may be
    -- secret even when the caller cannot determine that ahead of time.
    if self:IsForeverClient() then return cached == true end

    -- Older clients do not provide the direct spell lookup. Only enumerate
    -- outside restricted combat, and protect against a restriction changing
    -- between the combat check above and the API call.
    if type(C_UnitAuras.GetBuffDataByIndex) == "function" then
        for index = 1, 40 do
            ok, aura = pcall(C_UnitAuras.GetBuffDataByIndex, "player", index, "HELPFUL")
            if not ok then return cached == true end
            if not aura then
                iRCCharDB.selfFoundLastKnown = false
                return false
            end
            local spellId = aura.spellId
            if (not issecretvalue or not issecretvalue(spellId)) and spellId == 431567 then
                iRCCharDB.selfFoundLastKnown = true
                return true
            end
        end
        iRCCharDB.selfFoundLastKnown = false
        return false
    end

    return cached == true
end

function iRC:GetSelfFoundHistory()
    iRCCharDB = iRCCharDB or {}
    iRCCharDB.selfFoundHistory = iRCCharDB.selfFoundHistory or {}
    return iRCCharDB.selfFoundHistory
end

function iRC:RecordSelfFoundState()
    local history = self:GetSelfFoundHistory()
    local now, level = time(), UnitLevel("player") or 1
    local active = self:GetSelfFoundState()
    history.firstObservedAt = history.firstObservedAt or now
    history.firstObservedLevel = history.firstObservedLevel or level
    history.lastObservedAt = now
    history.lastObservedLevel = level
    history.currentlyActive = active and true or false

    if active then
        -- Self-Found cannot be restored after it is genuinely removed.  An
        -- active aura therefore proves an older Broken record was a transient
        -- load-screen read and can safely be repaired.
        history.firstEndedAt = nil
        history.firstEndedLevel = nil
        history.endedWithLevel60Exception = nil
        history.pendingEndAt = nil
        history.firstSelfFoundAt = history.firstSelfFoundAt or now
        history.firstSelfFoundLevel = history.firstSelfFoundLevel or level
        history.lastSelfFoundAt = now
    elseif history.firstSelfFoundAt and not history.firstEndedAt and self.SelfFoundAuraReady and not history.pendingEndAt then
        -- Aura data can briefly be incomplete while entering
        -- the world.  Require a delayed, second absent reading before the
        -- irreversible history flag is written.
        history.pendingEndAt = now
        if C_Timer and C_Timer.After then
            C_Timer.After(3, function() iRC:ConfirmSelfFoundEnded(now) end)
        end
    end
    return history
end

function iRC:ConfirmSelfFoundEnded(expectedAt)
    local history = self:GetSelfFoundHistory()
    if history.pendingEndAt ~= expectedAt then return end
    history.pendingEndAt = nil
    if not self.SelfFoundAuraReady or self:GetSelfFoundState() then return end
    if history.firstSelfFoundAt and not history.firstEndedAt then
        local now, level = time(), UnitLevel("player") or 1
        local rules = self:GetConnectionRules()
        local allowedAtMaxLevel = rules and self:GetProgressionMode(rules) == "SELF_FOUND_OR_GUILD_FOUND"
            or (level >= 60 and rules and (rules.level60GuildFound or rules.allowLevel60WithoutSelfFound))
        history.firstEndedAt = now
        history.firstEndedLevel = level
        history.endedWithLevel60Exception = allowedAtMaxLevel and true or false
    end
end

function iRC:GetSelfFoundEvidence()
    local history = self:RecordSelfFoundState()
    local active = history.currentlyActive and true or false
    local evidence = {
        active = active,
        firstObservedAt = history.firstObservedAt,
        firstObservedLevel = history.firstObservedLevel,
        firstSelfFoundAt = history.firstSelfFoundAt,
        firstSelfFoundLevel = history.firstSelfFoundLevel,
        endedAt = history.firstEndedAt,
        endedAtLevel = history.firstEndedLevel,
        endedWithLevel60Exception = history.endedWithLevel60Exception and true or false,
    }
    if history.firstEndedAt and not history.endedWithLevel60Exception then
        evidence.status = "BROKEN"
    elseif history.firstSelfFoundAt and history.firstSelfFoundLevel == 1 then
        evidence.status = active and "VERIFIED" or "LEVEL_60_EXCEPTION"
    elseif history.firstSelfFoundAt then
        evidence.status = active and "TRACKED" or "LEVEL_60_EXCEPTION"
    else
        evidence.status = "UNVERIFIED"
    end
    return evidence
end

-- Saved variables and guild connection lookup ------------------------------

function iRC:GetPlayerName()
    if self:IsForeverClient() and UnitName then
        local firstName, lastName = UnitName("player")
        if type(firstName) == "string" and firstName ~= "" then
            if type(lastName) == "string" and lastName ~= "" and not firstName:find(" ", 1, true) then
                return firstName .. " " .. lastName
            end
            return firstName
        end
    end
    if GetUnitName then return GetUnitName("player", true) or UnitName("player") end
    return UnitName("player")
end

function iRC:GetGuildKey()
    local guildName = GetGuildInfo and GetGuildInfo("player")
    if type(guildName) ~= "string" or guildName == "" then return nil end
    if self:IsForeverClient() then return string.lower(guildName) end
    local realmName = GetRealmName and GetRealmName() or ""
    return string.lower(guildName .. "@" .. realmName)
end

function iRC:IsInGuildConnection()
    return self:GetGuildKey() ~= nil
end

local function ensureAccountSettingsStore()
    iRCDB = iRCDB or {}
    iRCDB.settings = type(iRCDB.settings) == "table" and iRCDB.settings or {}
    return iRCDB.settings
end

local function ensureAccountConnectionStore()
    iRCDB = iRCDB or {}
    iRCDB.connections = type(iRCDB.connections) == "table" and iRCDB.connections or {}
    return iRCDB.connections
end

function iRC:GetSettings()
    -- UI construction can read defaults before ADDON_LOADED. Persistent
    -- account settings are initialized after SavedVariables are ready.
    if not savedVariablesReady then
        for key, value in pairs(DEFAULT_SETTINGS) do
            if startupSettings[key] == nil then startupSettings[key] = value end
        end
        startupSettings.shareGlobalRaceGrid = true
        startupSettings.minimapButton = startupSettings.minimapButton
            or { hide = false, minimapPos = -30, showInCompartment = true }
        startupSettings.minimapButton.showInCompartment = true
        return startupSettings
    end
    local settings = ensureAccountSettingsStore()
    for key, value in pairs(DEFAULT_SETTINGS) do
        if settings[key] == nil then
            settings[key] = value
        end
    end
    -- Public guild discovery is a core connection feature, not an optional
    -- preference. Migrate previously disabled profiles immediately.
    settings.shareGlobalRaceGrid = true
    settings.minimapButton = settings.minimapButton or {}
    if settings.minimapButton.hide == nil then
        settings.minimapButton.hide = settings.showMinimapButton == false
    end
    if settings.minimapButton.minimapPos == nil then
        settings.minimapButton.minimapPos = -30
    end
    -- Keep iRC available from Blizzard's shared AddOns button even when the
    -- separate movable minimap icon is hidden.
    settings.minimapButton.showInCompartment = true
    return settings
end

local function decodeRulesTimestamp(value)
    value = tostring(value or ""):lower()
    if value == "" or #value > 12 or not value:match("^[0-9a-f]+$") then return 0 end
    return tonumber(value, 16) or 0
end

function iRC:StampConnectionRules(connection)
    if not self:IsGuildMaster() then return false end
    connection = connection or self:GetConnection()
    if not connection then return false end
    -- Any deliberate Guild Master edit turns the local bootstrap defaults into
    -- a real ruleset. From this point normal timestamp protection applies.
    connection.rulesBootstrap = nil
    connection.rulesAutomaticallyEstablished = nil
    connection.rulesLocallyConfigured = true
    connection.rulesEstablished = true
    local stamp = math.max(time(), decodeRulesTimestamp(connection.rulesTimestampHex) + 1)
    connection.rulesTimestampHex = string.format("%x", stamp)
    connection.rulesTimestampSource = self:GetPlayerName()
    connection.rulesRelayedBy = self:GetPlayerName()
    connection.rulesReceivedAt = stamp
    return true
end

function iRC:EnsureConnectionRulesTimestamp(connection)
    connection = connection or self:GetConnection()
    if not connection then return "0", "" end
    if (not connection.rulesTimestampHex or connection.rulesTimestampHex == "") and self:IsGuildMaster() then
        self:StampConnectionRules(connection)
    end
    return connection.rulesTimestampHex or "0", connection.rulesTimestampSource or ""
end

local initializedConnections = setmetatable({}, { __mode = "k" })
local pendingAutomaticActivation = setmetatable({}, { __mode = "k" })
local savedConnectionKeysAtLoad = {}
local currentConnectionCache, currentConnectionRoot

function iRC:InvalidateConnectionCache()
    currentConnectionCache, currentConnectionRoot = nil, nil
end

local function normalizedGuildName(value)
    return tostring(value or ""):match("^%s*(.-)%s*$"):lower()
end

local function isEstablishedConnection(connection)
    return type(connection) == "table" and (connection.rulesEstablished == true
        or connection.rulesLocallyConfigured == true
        or connection.rulesBootstrap ~= true
        or decodeRulesTimestamp(connection.rulesTimestampHex) > 0
        or type(connection.receivedRulesBackup) == "string"
        or (tonumber(connection.activationTimestamp) or 0) > 0)
end

local function findStoredGuildConnection(connections, currentKey, guildName, current)
    local wanted = normalizedGuildName(guildName)
    if wanted == "" then return current end
    local best = current
    for storedKey, candidate in pairs(connections) do
        local candidateGuildName = type(candidate) == "table" and candidate.guildName or nil
        if normalizedGuildName(candidateGuildName) == "" then
            candidateGuildName = tostring(storedKey):match("^(.-)@") or storedKey
        end
        if storedKey ~= currentKey and type(candidate) == "table"
            and normalizedGuildName(candidateGuildName) == wanted
            and (not best or isEstablishedConnection(candidate) and not isEstablishedConnection(best)) then
            best = candidate
        end
    end
    if best and best ~= current then connections[currentKey] = best end
    return best
end

function iRC:GetConnection()
    -- Dropdown initialization can read rules before ADDON_LOADED restores the DB.
    -- Let callers use defaults until then, without creating early saved state.
    if not savedVariablesReady or not iRCDB then return nil end
    local key = self:GetGuildKey()
    if not key then
        self:InvalidateConnectionCache()
        return nil
    end
    -- The guild can change before PLAYER_GUILD_UPDATE clears the cache.
    if currentConnectionCache and currentConnectionRoot == iRCDB
        and currentConnectionCache.key == key then return currentConnectionCache end
    local connections = ensureAccountConnectionStore()
    local guildName = GetGuildInfo("player")
    local connection = findStoredGuildConnection(connections, key, guildName, connections[key])
    if not connection then
        connection = { key = key, guildName = guildName, rulesVersion = 1, active = false,
            rulesBootstrap = true, members = {} }
        connections[key] = connection
        if savedConnectionKeysAtLoad[key] ~= true then pendingAutomaticActivation[connection] = true end
    end
    connection.key = key
    connection.guildName = connection.guildName or guildName
    if initializedConnections[connection] then
        currentConnectionCache, currentConnectionRoot = connection, iRCDB
        return connection
    end
    connection.active = connection.active == true
    if connection.activationTimestamp == nil then
        connection.activationTimestamp = decodeRulesTimestamp(connection.rulesTimestampHex)
    else
        connection.activationTimestamp = math.max(0, math.floor(tonumber(connection.activationTimestamp) or 0))
    end
    connection.activationSource = tostring(connection.activationSource or connection.rulesTimestampSource or "")
    connection.guildNotifications = connection.guildNotifications or {
        welcomeNewMembers = false,
        enableOfficerWarnings = true,
        enableWhisperWarnings = false,
        enableGuildWarnings = false,
    }
    if connection.guildNotifications.welcomeNewMembers == nil then
        connection.guildNotifications.welcomeNewMembers = false
    end
    if connection.guildNotifications.enableOfficerWarnings == nil then
        connection.guildNotifications.enableOfficerWarnings = true
    end
    if connection.guildNotifications.enableWhisperWarnings == nil then
        connection.guildNotifications.enableWhisperWarnings = false
    end
    if connection.guildNotifications.enableGuildWarnings == nil then
        connection.guildNotifications.enableGuildWarnings = false
    end
    connection.guildFoundTradeExceptionSettings = connection.guildFoundTradeExceptionSettings or {}
    for key, value in pairs(self.DefaultGuildFoundTradeExceptions) do
        if connection.guildFoundTradeExceptionSettings[key] == nil then
            connection.guildFoundTradeExceptionSettings[key] = value
        end
    end
    connection.guildFoundTradeExceptionSettings.items = connection.guildFoundTradeExceptionSettings.items or {}
    local exceptionItems = connection.guildFoundTradeExceptionSettings.items
    for category in pairs(self.GuildFoundTradeExceptionItems) do
        exceptionItems[category] = exceptionItems[category] or {}
    end
    connection.guildContactDetails = connection.guildContactDetails or {}
    connection.guildContactsTimestamp = tonumber(connection.guildContactsTimestamp) or 0
    connection.guildHomepageDescription = connection.guildHomepageDescription or { text = "", timestamp = 0, editedBy = "" }
    connection.guildHomepageDescription.text = tostring(connection.guildHomepageDescription.text or ""):sub(1, self.GuildHomepageDescriptionMaxLength)
    connection.guildHomepageDescription.timestamp = tonumber(connection.guildHomepageDescription.timestamp) or 0
    connection.guildHomepageDescription.editedBy = tostring(connection.guildHomepageDescription.editedBy or "")
    connection.guildHomepageIcon = connection.guildHomepageIcon or { icon = 0, timestamp = 0, editedBy = "" }
    connection.guildHomepageIcon.icon = math.max(0, math.min(#self.GuildHomepageIcons, math.floor(tonumber(connection.guildHomepageIcon.icon) or 0)))
    connection.guildHomepageIcon.timestamp = tonumber(connection.guildHomepageIcon.timestamp) or 0
    connection.guildHomepageIcon.editedBy = tostring(connection.guildHomepageIcon.editedBy or "")
    connection.guildHomepageTag = connection.guildHomepageTag
        or { tag = "NORMAL", timestamp = 0, editedBy = "" }
    if connection.guildHomepageTag.tag ~= "PVE" and connection.guildHomepageTag.tag ~= "PVP"
        and connection.guildHomepageTag.tag ~= "RP" then connection.guildHomepageTag.tag = "NORMAL" end
    connection.guildHomepageTag.timestamp = math.max(0,
        math.floor(tonumber(connection.guildHomepageTag.timestamp) or 0))
    connection.guildHomepageTag.editedBy = tostring(connection.guildHomepageTag.editedBy or "")
    connection.guildPreferredLanguage = tostring(connection.guildPreferredLanguage or "")
        :gsub("[%c|]", " "):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 32)
    connection.guildHomepageClassBreakdown = connection.guildHomepageClassBreakdown
        or { mode = "ALL", minLevel = 1, maxLevel = 60, timestamp = 0, editedBy = "" }
    local classBreakdown = connection.guildHomepageClassBreakdown
    if classBreakdown.mode ~= "RANGE" and classBreakdown.mode ~= "MAX" then classBreakdown.mode = "ALL" end
    classBreakdown.minLevel = math.max(1, math.min(60, math.floor(tonumber(classBreakdown.minLevel) or 1)))
    classBreakdown.maxLevel = math.max(classBreakdown.minLevel,
        math.min(60, math.floor(tonumber(classBreakdown.maxLevel) or 60)))
    classBreakdown.timestamp = math.max(0, math.floor(tonumber(classBreakdown.timestamp) or 0))
    classBreakdown.editedBy = tostring(classBreakdown.editedBy or "")
    connection.rankPermissions = connection.rankPermissions or {}
    connection.rankPermissionAuthors = type(connection.rankPermissionAuthors) == "table" and connection.rankPermissionAuthors or {}
    connection.memberPermissions = connection.memberPermissions or {}
    connection.guildMasterRank = math.max(0, math.min(9,
        math.floor(tonumber(connection.guildMasterRank) or 0)))
    connection.guildMasterRankTimestamp = math.max(0,
        math.floor(tonumber(connection.guildMasterRankTimestamp) or 0))
    for permission, rankIndex in pairs(self.DefaultRankPermissions) do
        if connection.rankPermissions[permission] == nil then connection.rankPermissions[permission] = rankIndex end
    end
    for key, entry in pairs(connection.memberPermissions) do
        if type(entry) ~= "table" then
            connection.memberPermissions[key] = nil
        else
            entry.name = tostring(entry.name or key):gsub("[%c]", ""):sub(1, 80)
            entry.permissions = type(entry.permissions) == "table" and entry.permissions or {}
            for permission in pairs(entry.permissions) do
                if self.DefaultRankPermissions[permission] == nil or entry.permissions[permission] ~= true then
                    entry.permissions[permission] = nil
                end
            end
            entry.timestamp = math.max(0, math.floor(tonumber(entry.timestamp) or 0))
            entry.source = tostring(entry.source or ""):gsub("[%c]", ""):sub(1, 80)
        end
    end
    connection.members = connection.members or {}
    -- Compatibility presence was removed; discard legacy cached profiles.
    connection.compatibilityMembers = nil
    connection.rules = connection.rules or {}
    for key, value in pairs(self.DefaultConnectionRules) do
        if connection.rules[key] == nil then connection.rules[key] = value end
    end
    connection.rules.guildLevelAnnouncementMinimum = math.max(10,
        math.min(60, math.floor((tonumber(connection.rules.guildLevelAnnouncementMinimum) or 60) / 10) * 10))
    connection.rules.guildProfessionAnnouncementSkill = math.max(75,
        math.min(300, math.floor((tonumber(connection.rules.guildProfessionAnnouncementSkill) or 300) / 75) * 75))
    connection.rules.guildClass = self:NormalizeGuildClass(connection.rules.guildClass)
    -- Rulesets saved before 0.5.15 cannot contain Require iRC. Preserve that
    -- known-false extension separately so non-GM relays cannot alter it while
    -- retaining the older base rules fingerprint.
    if connection.receivedRulesBackupVersion == 1 and type(connection.receivedRulesBackup) == "string"
        and connection.receivedRulesRequireIRC == nil then
        connection.receivedRulesRequireIRC = false
    end
    if connection.receivedRulesBackupVersion == 1 and type(connection.receivedRulesBackup) == "string"
        and connection.receivedRulesAnnouncementSettings == nil then
        connection.receivedRulesAnnouncementSettings = table.concat({
            connection.rules.guildLevelAnnouncementMinimum,
            connection.rules.enableGuildProfessionMessage and "1" or "0",
            connection.rules.guildProfessionAnnouncementSkill,
        }, ",")
    end
    if connection.receivedRulesBackupVersion == 1 and type(connection.receivedRulesBackup) == "string"
        and connection.receivedRulesClassLock == nil then
        connection.receivedRulesClassLock = table.concat({
            connection.rules.classLock and "1" or "0", connection.rules.guildClass,
        }, ",")
    end
    if not self:IsOfficialHardcoreRealm() then connection.rules.enableGuildDeathMessage = false end
    normalizeProgressionRules(connection.rules)
    if connection.rules.guildRace == "" and self:IsGuildMaster() then
        local _, raceFile = UnitRace("player")
        connection.rules.guildRace = self:NormalizeGuildRace(raceFile)
        if connection.rulesBootstrap ~= true then self:StampConnectionRules(connection) end
    end
    if connection.rules.classLock == true and self:IsNativeGuildMaster() then
        local _, classFile = UnitClass("player")
        local guildClass = self:NormalizeGuildClass(classFile)
        if guildClass ~= "" and connection.rules.guildClass ~= guildClass then
            connection.rules.guildClass = guildClass
            if connection.rulesBootstrap ~= true then self:StampConnectionRules(connection) end
        end
    end
    initializedConnections[connection] = true
    currentConnectionCache, currentConnectionRoot = connection, iRCDB
    return connection
end

-- Guild permissions and authority ------------------------------------------

local function latestManagementRelay(store, package, metadata)
    local current = store[package]
    if not current or metadata.createdAt >= (tonumber(current.createdAt) or 0) then
        store[package] = metadata
    end
end

function iRC:RecordManagementConnectionStatus(category, createdBy, createdAt, relayedBy, receivedAt, package)
    local connection = self:GetConnection()
    if not connection or type(category) ~= "string" then return end
    local metadata = {
        createdBy = tostring(createdBy or ""), createdAt = math.floor(tonumber(createdAt) or 0),
        relayedBy = tostring(relayedBy or ""), receivedAt = math.floor(tonumber(receivedAt) or time()),
    }
    connection.managementConnectionStatus = connection.managementConnectionStatus or {}
    latestManagementRelay(connection.managementConnectionStatus, category, metadata)
    if package then latestManagementRelay(connection.managementConnectionStatus, package, metadata) end
end

local relayReceipts = setmetatable({}, { __mode = "k" })
local publicRelayReceipts = {}

function iRC:GetRelayReceipts(connection)
    return connection and relayReceipts[connection], publicRelayReceipts
end

function iRC:RecordRelayReceipt(package, sender, createdBy, createdAt, public)
    local connection = not public and self:GetConnection()
    if not public and not connection then return end
    local receipts = publicRelayReceipts
    if connection then
        relayReceipts[connection] = relayReceipts[connection] or {}
        receipts = relayReceipts[connection]
    end
    local record = receipts[package] or {}
    record.createdBy, record.createdAt = createdBy, createdAt
    record.relayedBy, record.receivedAt = sender, time()
    receipts[package] = record
end

function iRC:GetPlayerGuildRankIndex()
    -- Guild roster data must only grant a rank while the character is in a guild.
    if not self:IsInGuildConnection() then return nil end
    local rankIndex
    if GetGuildInfo then
        local _, _, playerRankIndex = GetGuildInfo("player")
        rankIndex = playerRankIndex
    end
    if self:IsSecretValue(rankIndex) or type(rankIndex) ~= "number" then
        rankIndex = self:GetGuildMemberRankIndex(self:GetPlayerName())
    end
    return not self:IsSecretValue(rankIndex) and type(rankIndex) == "number" and rankIndex >= 0 and rankIndex or nil
end

function iRC:GetGuildMemberRankIndex(name)
    local wanted = self:NormalizeName(name)
    if wanted == "" or not GetNumGuildMembers or not GetGuildRosterInfo then return nil end
    if self.GetCachedNativeGuildRank then
        local rank, valid = self:GetCachedNativeGuildRank(wanted)
        if valid then return rank end
    end
    for index = 1, GetNumGuildMembers(true) do
        local memberName, _, rankIndex = GetGuildRosterInfo(index)
        if self:NormalizeName(memberName) == wanted then
            return not self:IsSecretValue(rankIndex) and type(rankIndex) == "number" and rankIndex >= 0 and rankIndex or nil
        end
    end
    return nil
end

function iRC:HasGuildPermission(permission)
    if self.DefaultRankPermissions[permission] == nil then return false end
    local connection = self:GetConnection()
    if not connection or connection.active ~= true or connection.rulesBootstrap == true then return false end
    local rankIndex = self:GetPlayerGuildRankIndex()
    if rankIndex == nil then return false end
    return self:GuildRankHasPermission(rankIndex, permission, connection)
        or self:GetGuildMemberPermission(self:GetPlayerName(), permission, connection)
end

function iRC:GuildMemberHasPermission(name, permission, connection)
    if self.DefaultRankPermissions[permission] == nil then return false end
    local rankIndex = self:GetGuildMemberRankIndex(name)
    if rankIndex == nil then return false end
    connection = connection or self:GetConnection()
    if not connection then return false end
    return self:GuildRankHasPermission(rankIndex, permission, connection)
        or self:GetGuildMemberPermission(name, permission, connection)
end

function iRC:GetGuildMemberPermission(name, permission, connection)
    if self.DefaultRankPermissions[permission] == nil or self:NormalizeName(name) == "" then return false end
    connection = connection or self:GetConnection()
    local entry = connection and connection.memberPermissions and connection.memberPermissions[self:NormalizeName(name)]
    if not entry then return false end

    local isNotePermission = permission:sub(1, 5) == "notes"
    if isNotePermission and entry.notePermissionsTimestamp and entry.notePermissionsTimestamp > 0 then
        -- Only values actually approved by a verified note-permission sender
        -- may grant access, even if an old client later edits the raw grant.
        return type(entry.notePermissionProof) == "table" and entry.notePermissionProof[permission] == true
            and self:IsGuildMasterName(entry.notePermissionsSource, connection)
    end
    local permissions = type(entry.permissionProof) == "table" and entry.permissionProof or entry.permissions
    if not permissions or permissions[permission] ~= true then return false end
    local sender = entry.permissionSender
    if not sender then
        local receipt = connection.managementConnectionStatus and connection.managementConnectionStatus.memberPermissions
        if type(receipt) == "table" and tonumber(receipt.createdAt) == tonumber(entry.timestamp)
            and self:NormalizeName(receipt.createdBy) == self:NormalizeName(entry.source) then
            sender = receipt.relayedBy
        end
    end
    return self:IsGuildMasterName(entry.source, connection) and self:IsGuildMasterName(sender, connection)
end

function iRC:GetGuildMemberPermissionEntries()
    local connection = self:GetConnection()
    local result = {}
    for _, entry in pairs(connection and connection.memberPermissions or {}) do
        if self:GetGuildMemberRankIndex(entry.name) ~= nil then
            local permissions, count = {}, 0
            for _, permission in ipairs(self.PermissionOrder) do
                if self:GetGuildMemberPermission(entry.name, permission, connection) then
                    permissions[permission], count = true, count + 1
                end
            end
            if count > 0 then result[#result + 1] = { name = entry.name, permissions = permissions, count = count } end
        end
    end
    table.sort(result, function(a, b) return self:NormalizeName(a.name) < self:NormalizeName(b.name) end)
    return result
end

function iRC:SetGuildMemberPermission(name, permission, enabled)
    if not self:IsGuildMaster() or self.DefaultRankPermissions[permission] == nil then return false end
    local fullName = self:ResolveGuildMemberFullName(name) or name
    if not self:IsGuildMemberName(fullName) then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    connection.memberPermissions = connection.memberPermissions or {}
    local key = self:NormalizeName(fullName)
    local entry = connection.memberPermissions[key] or { permissions = {}, timestamp = 0 }
    entry.name = self:FormatPlayerName(fullName)
    -- Saving one permission must never confer the current GM's authority on
    -- unrelated grants left in the database by an old test administrator.
    local permissions = {}
    for _, existing in ipairs(self.PermissionOrder) do
        if self:GetGuildMemberPermission(fullName, existing, connection) then permissions[existing] = true end
    end
    entry.permissions = permissions
    entry.permissions[permission] = enabled == true and true or nil
    entry.timestamp = math.max(time(), (tonumber(entry.timestamp) or 0) + 1, (tonumber(entry.notePermissionsTimestamp) or 0) + 1)
    entry.source = self:GetPlayerName()
    entry.permissionSender = entry.source
    -- Record precisely which grants the authorized editor just published.
    entry.permissionProof, entry.notePermissionProof = {}, {}
    for allowed in pairs(entry.permissions) do
        if allowed:sub(1, 5) == "notes" then
            entry.notePermissionProof[allowed] = true
        else
            entry.permissionProof[allowed] = true
        end
    end
    entry.notePermissionsTimestamp, entry.notePermissionsSource = entry.timestamp, entry.source
    connection.memberPermissions[key] = entry
    self:RecordManagementConnectionStatus("permissions", entry.source, entry.timestamp,
        entry.source, entry.timestamp, "memberPermissions")
    if self.SendMemberPermissions then self:SendMemberPermissions(entry.name, nil, true) end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    if self.MainUI then self.MainUI:RefreshIfShown() end
    return true
end

local BASE_RANK_PERMISSIONS = {
    verification = true, presence = true, incidents = true,
    tradeExceptions = true, notifications = true, homepage = true,
}

function iRC:GetGuildRankPermission(permission, connection)
    local defaultRank = self.DefaultRankPermissions[permission]
    if defaultRank == nil then return 0 end
    connection = connection or self:GetConnection()
    local value = connection and connection.rankPermissions and tonumber(connection.rankPermissions[permission])
    local proof = connection and connection.rankPermissionAuthors and connection.rankPermissionAuthors[permission]
    if type(proof) == "table" then
        local approved = tonumber(proof.rank)
        if approved and approved >= 0 and approved <= 9 and approved == math.floor(approved)
            and self:IsGuildMasterName(proof.source, connection) then return approved end
        return 0
    end
    if value == nil then return defaultRank end
    value = math.max(0, math.min(9, math.floor(value)))
    if value == 0 then return 0 end
    local source
    if BASE_RANK_PERMISSIONS[permission] then
        local receipt = connection.managementConnectionStatus and connection.managementConnectionStatus.rankPermissions
        if type(receipt) == "table" and tonumber(receipt.createdAt) == tonumber(connection.rankPermissionsTimestamp) then
            if self:NormalizeName(receipt.createdBy) ~= self:NormalizeName(receipt.relayedBy) then return 0 end
            source = receipt.relayedBy
        end
    end
    -- Defaults need no delegation, but old custom thresholds and any value
    -- attributed to an unauthorized author must not widen access.
    if not source then return value <= defaultRank and value or 0 end
    return self:IsGuildMasterName(source, connection) and value or 0
end

function iRC:GuildRankHasPermission(rankIndex, permission, connection)
    if self:IsSecretValue(rankIndex) or type(rankIndex) ~= "number" or rankIndex < 0
        or self.DefaultRankPermissions[permission] == nil then return false end
    if rankIndex == 0 then return true end
    local guildMasterRank = self:GetGuildMasterRank(connection)
    if guildMasterRank > 0 and rankIndex <= guildMasterRank then return true end
    return rankIndex <= self:GetGuildRankPermission(permission, connection)
end

function iRC:HasAnyManagementPermission()
    if not self:GetConnection() then return false end
    for permission in pairs(self.DefaultRankPermissions) do
        if self:HasGuildPermission(permission) then return true end
    end
    return false
end

function iRC:CanAutomaticallyEstablishGuildRules()
    local connection = self:GetConnection()
    local rankIndex = self:GetPlayerGuildRankIndex()
    if not connection or rankIndex == nil then return false end
    if self:IsGuildMaster() then return true end
    for permission in pairs(self.DefaultRankPermissions) do
        if permission:sub(1, 5) ~= "notes"
            and (self:GuildRankHasPermission(rankIndex, permission, connection)
                or self:GetGuildMemberPermission(self:GetPlayerName(), permission, connection)) then return true end
    end
    return false
end

function iRC:GetGuildRankOptions()
    local found, options = {}, {}
    local rankCount = 0
    if GuildControlGetNumRanks then
        local ok, value = pcall(GuildControlGetNumRanks)
        if ok then rankCount = tonumber(value) or 0 end
    end
    if rankCount > 0 then
        for rankPosition = 1, math.floor(rankCount) do
            local rankName
            if GuildControlGetRankName then
                local ok, value = pcall(GuildControlGetRankName, rankPosition)
                if ok then rankName = value end
            end
            local rankIndex = rankPosition - 1
            found[rankIndex] = rankName and rankName ~= "" and rankName or ("Rank " .. rankIndex)
        end
    end
    if GetNumGuildMembers and GetGuildRosterInfo then
        for index = 1, GetNumGuildMembers(true) do
            local _, rankName, rankIndex = GetGuildRosterInfo(index)
            if type(rankIndex) == "number" and (not found[rankIndex]
                or found[rankIndex] == "Rank " .. rankIndex) then
                found[rankIndex] = rankName or ("Rank " .. rankIndex)
            end
        end
    end
    for rankIndex, rankName in pairs(found) do options[#options + 1] = { index = rankIndex, name = rankName } end
    table.sort(options, function(a, b) return a.index < b.index end)
    return options
end

function iRC:SetGuildRankPermission(permission, rankIndex)
    if not self:IsGuildMaster() or self.DefaultRankPermissions[permission] == nil then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    connection.rankPermissions = connection.rankPermissions or {}
    -- Publishing one new selection must not revive older unverified values.
    for key in pairs(self.DefaultRankPermissions) do
        connection.rankPermissions[key] = self:GetGuildRankPermission(key, connection)
    end
    rankIndex = math.max(0, math.min(9, math.floor(tonumber(rankIndex) or 0)))
    connection.rankPermissions[permission] = rankIndex
    connection.rankPermissionAuthors = connection.rankPermissionAuthors or {}
    connection.rankPermissionAuthors[permission] = { source = self:GetPlayerName(), rank = rankIndex }
    connection.rankPermissionsTimestamp = math.max(time(), (tonumber(connection.rankPermissionsTimestamp) or 0) + 1)
    self:RecordManagementConnectionStatus("permissions", self:GetPlayerName(), connection.rankPermissionsTimestamp,
        self:GetPlayerName(), connection.rankPermissionsTimestamp, "rankPermissions")
    if self.SendRankPermissions then self:SendRankPermissions(nil, true) end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

function iRC:IsNativeGuildMaster()
    if not self:IsInGuildConnection() then return false end
    return self:GetPlayerGuildRankIndex() == 0
end

function iRC:GetGuildMasterRank(connection)
    connection = connection or self:GetConnection()
    local rank = math.max(0, math.min(9, math.floor(tonumber(connection and
        (connection.guildMasterRankConfirmedValue or connection.guildMasterRank)) or 0)))
    if rank == 0 then return 0 end

    -- The recorded author must still be the native guild master. Old cached
    -- rank overrides cannot turn a non-GM into an iRC Guild Master.
    local receipt = connection.managementConnectionStatus and connection.managementConnectionStatus.guildMasterRank
    if type(receipt) ~= "table" or tonumber(receipt.createdAt) ~= tonumber(connection.guildMasterRankTimestamp)
        or self:NormalizeName(receipt.createdBy) ~= self:NormalizeName(receipt.relayedBy) then return 0 end
    local author = receipt.createdBy
    if self:NormalizeName(author) ~= "" and self:NormalizeName(author) == self:NormalizeName(self:GetPlayerName()) then
        return self:GetPlayerGuildRankIndex() == 0 and rank or 0
    end
    return self:GetGuildMemberRankIndex(author) == 0 and rank or 0
end

function iRC:SetGuildMasterRank(rankIndex)
    if not self:IsNativeGuildMaster() then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    connection.guildMasterRank = math.max(0, math.min(9, math.floor(tonumber(rankIndex) or 0)))
    connection.guildMasterRankConfirmedValue = connection.guildMasterRank
    connection.guildMasterRankTimestamp = math.max(time(),
        (tonumber(connection.guildMasterRankTimestamp) or 0) + 1)
    self:RecordManagementConnectionStatus("permissions", self:GetPlayerName(), connection.guildMasterRankTimestamp,
        self:GetPlayerName(), connection.guildMasterRankTimestamp, "guildMasterRank")
    if self.SendRankPermissions then self:SendRankPermissions(nil, true) end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

function iRC:IsGuildMaster()
    if not self:IsInGuildConnection() then return false end
    local rankIndex = self:GetPlayerGuildRankIndex()
    if rankIndex == 0 then return true end
    -- Avoid re-entering GetConnection while a newly discovered guild is being
    -- initialized; native rank zero above remains authoritative during setup.
    if self.checkingDelegatedGuildMaster then return false end
    self.checkingDelegatedGuildMaster = true
    local connection = self:GetConnection()
    self.checkingDelegatedGuildMaster = nil
    local delegatedRank = connection and self:GetGuildMasterRank(connection) or 0
    return rankIndex ~= nil and delegatedRank > 0 and rankIndex <= delegatedRank
end

function iRC:IsGuildMasterName(name, connection)
    local key = self:NormalizeName(name)
    if key == "" then return false end
    local rankIndex = key == self:NormalizeName(self:GetPlayerName())
        and self:GetPlayerGuildRankIndex() or self:GetGuildMemberRankIndex(name)
    if rankIndex == nil then return false end
    if rankIndex == 0 then return true end
    local delegatedRank = self:GetGuildMasterRank(connection)
    return rankIndex ~= nil and delegatedRank > 0 and rankIndex <= delegatedRank
end

function iRC:IsGuildMemberName(name)
    local wanted = self:NormalizeName(name)
    if wanted == "" or not GetNumGuildMembers or not GetGuildRosterInfo then return false end
    for index = 1, GetNumGuildMembers(true) do
        local memberName = GetGuildRosterInfo(index)
        if self:NormalizeName(memberName) == wanted then return true end
    end
    return false
end

function iRC:GetGuildFoundTradeStatus(name, allowOfflineGuildMember, mailSentFrom, mailSentThrough)
    if type(name) ~= "string" or name == "" then return false, "Choose a guild member first." end
    local inGuild = self:IsGuildMemberName(name)
    local historicalMail = allowOfflineGuildMember and mailSentFrom and mailSentThrough and self.RaceLockedSync
        and self.RaceLockedSync.HasMailEligibilityAt
        and self.RaceLockedSync:HasMailEligibilityAt(name, mailSentFrom, mailSentThrough)
    if not inGuild and not historicalMail then
        return false, name .. " is not in your guild.", "OUTSIDE_GUILD"
    end

    local ownName = self:GetPlayerName()
    local ownIsPersonalBank = self.Identity and self.Identity:IsPersonalBank(ownName)
    local targetIsPersonalBank = self.Identity and self.Identity:IsPersonalBank(name)
    local targetIsPersonalCharacter = self.Identity and self.Identity:IsPersonalCharacter(name)
    local personalBankInteraction = (ownIsPersonalBank and targetIsPersonalCharacter)
        or (targetIsPersonalBank and self.Identity:IsPersonalCharacter(ownName))

    if self.RaceLockedSync and not personalBankInteraction then
        local ownVerified, ownClean = self.RaceLockedSync:GetLocalRawStatus()
        local own = self.RaceLockedSync:GetStatus(self:GetPlayerName())
        if own then
            if own.verified ~= nil then ownVerified = own.verified end
            if own.clean ~= nil then ownClean = own.clean end
        end
        if not ownVerified or not ownClean then
            return false, self:Text("RL_LOCAL_INELIGIBLE_DETAIL",
                self:Text(ownVerified and "RL_VERIFIED" or "RL_UNVERIFIED"),
                self:Text(ownClean and "RL_CLEAN" or "RL_FLAGGED"))
        end
    end

    -- Personal bank alts are account-local storage characters. They may only
    -- exchange with another character in the same personal character group.
    if personalBankInteraction then return true end
    if historicalMail then return true end

    local profile = self:FindConnectionProfile(name)
    if not allowOfflineGuildMember then
        local verification = self.GetMemberVerification and self:GetMemberVerification(name, true, profile) or nil
        if not profile or not verification or verification.state ~= "verified" then
            return false, name .. " does not have a current iRC response."
        end
    end

    -- Offline mail cannot require live presence, but it must still use a saved
    -- Guild Found decision. A roster entry alone is never sufficient.
    if self.RaceLockedSync then
        local status = self.RaceLockedSync:GetStatus(name)
        if status and (status.lastSeen or status.gmTimestamp) then
            if status.verified == true and status.clean == true then return true end
            return false, self:Text("RL_MEMBER_INELIGIBLE_DETAIL", name,
                self:Text(status.verified and "RL_VERIFIED" or "RL_UNVERIFIED"),
                self:Text(status.clean and "RL_CLEAN" or "RL_FLAGGED"))
        end
        if allowOfflineGuildMember then
            return false, self:Text("RL_MEMBER_NO_SAVED_VERIFICATION", name), "NO_SAVED_VERIFICATION"
        end
    elseif allowOfflineGuildMember then
        return false, self:Text("RL_MEMBER_NO_SAVED_VERIFICATION", name), "NO_SAVED_VERIFICATION"
    end

    local evidence = profile and profile.selfFoundEvidence or nil
    local status = evidence and evidence.status or "UNVERIFIED"
    if status == "VERIFIED" or status == "LEVEL_60_EXCEPTION" then return true end
    return false, name .. " does not have verified Self-Found history (" .. string.lower(status) .. ")."
end

function iRC:IsGuildOnlyGroup()
    if not self:IsGuildConnectionActive() then return false end
    local inRaid = IsInRaid and IsInRaid()
    local memberCount = inRaid and (GetNumGroupMembers and GetNumGroupMembers() or 0) or (GetNumSubgroupMembers and GetNumSubgroupMembers() or 0)
    if memberCount < 1 then return false end
    for index = 1, memberCount do
        local unit = inRaid and "raid" .. index or "party" .. index
        if (not UnitIsUnit or not UnitIsUnit(unit, "player")) and not self:IsGuildMemberName(UnitName(unit)) then return false end
    end
    return true
end

function iRC:NormalizeGuildRace(race)
    local token = tostring(race or ""):upper():gsub("%s+", "")
    if token == "UNDEAD" then token = "SCOURGE" end
    return GuildRaceLookup[token] and token or ""
end

function iRC:NormalizeGuildClass(class)
    local token = tostring(class or ""):upper():gsub("%s+", "")
    return GuildClassLookup[token] and token or ""
end

function iRC:GetGuildClass()
    return self:NormalizeGuildClass(self:GetConnectionRules().guildClass)
end

function iRC:GetGuildMasterClass()
    for _, member in ipairs(self:GetGuildRosterSnapshot()) do
        if tonumber(member.rankIndex) == 0 then
            local class = self:NormalizeGuildClass(member.classFile or member.className)
            if class ~= "" then return class end
        end
    end
    if self:IsNativeGuildMaster() then
        local _, classFile = UnitClass("player")
        return self:NormalizeGuildClass(classFile)
    end
    return ""
end

function iRC:GetAvailableGuildRaces()
    local races = {}
    for _, race in ipairs(self.GuildRaceOrder) do races[#races + 1] = race end
    if self:SupportsTBCPlayableRaces() then
        for _, race in ipairs(self.GuildRaceTBCOrder) do races[#races + 1] = race end
    end
    return races
end

function iRC:GetGuildRace()
    return self:NormalizeGuildRace(self:GetConnectionRules().guildRace)
end

function iRC:SetGuildRace(race)
    if not self:IsGuildMaster() then return false end
    local normalizedRace = self:NormalizeGuildRace(race)
    if normalizedRace == "" then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    if connection.rules.raceLock ~= true then return false end
    connection.rules.guildRace = normalizedRace
    if self.InvalidateGuildMemberRows then self:InvalidateGuildMemberRows() end
    self:StampConnectionRules(connection)
    if self.ScheduleConnectionRulesBroadcast then self:ScheduleConnectionRulesBroadcast() end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

-- Connection activation and guild homepage state ---------------------------

function iRC:IsGuildConnectionActive()
    local connection = self:GetConnection()
    return connection and connection.active == true or false
end

function iRC:IsGuildConnectionBootstrap()
    local connection = self:GetConnection()
    return connection and connection.active == true and connection.rulesBootstrap == true or false
end

function iRC:SetGuildConnectionActive(active, receivedFromGuild, activationTimestamp, activationSource, automaticRules)
    automaticRules = automaticRules == true
    if not receivedFromGuild and not self:IsGuildMaster()
        and not (automaticRules and self:CanAutomaticallyEstablishGuildRules()) then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    active = active and true or false
    if not receivedFromGuild then
        if automaticRules and isEstablishedConnection(connection) then return false end
        connection.rulesBootstrap = nil
        connection.rulesAutomaticallyEstablished = automaticRules and true or nil
        connection.rulesLocallyConfigured = automaticRules and nil or true
        connection.rulesEstablished = true
        if automaticRules then
            -- Automatic activation is immediately usable as a real ruleset,
            -- but its zero timestamp keeps it replaceable by any previously
            -- established guild rules received after login.
            connection.rulesTimestampHex = "0"
            connection.rulesTimestampSource = self:GetPlayerName()
            connection.rulesRelayedBy = self:GetPlayerName()
            connection.rulesReceivedAt = time()
        end
    end
    if connection.active == active and not automaticRules then
        if receivedFromGuild and tonumber(activationTimestamp)
            and tonumber(activationTimestamp) > (tonumber(connection.activationTimestamp) or 0) then
            connection.activationTimestamp = math.floor(tonumber(activationTimestamp))
            connection.activationSource = tostring(activationSource or "")
            connection.activationBootstrap = nil
        end
        return false
    end
    connection.active = active
    if receivedFromGuild then
        connection.activationTimestamp = math.max(0, math.floor(tonumber(activationTimestamp) or 0))
        connection.activationSource = tostring(activationSource or "")
        if connection.activationTimestamp > 0 then connection.activationBootstrap = nil end
    else
        connection.activationTimestamp = math.max(time(), (tonumber(connection.activationTimestamp) or 0) + 1)
        connection.activationSource = self:GetPlayerName()
        self:RecordManagementConnectionStatus("activation", connection.activationSource, connection.activationTimestamp,
            connection.activationSource)
    end
    if self.InvalidateGuildMemberRows then self:InvalidateGuildMemberRows() end
    if active and not receivedFromGuild then
        local rulesChanged = false
        if self:GetGuildRace() == "" then
            local _, raceFile = UnitRace("player")
            connection.rules.guildRace = self:NormalizeGuildRace(raceFile)
            rulesChanged = true
        end
        if connection.rules.guildMapEnabled ~= true then
            connection.rules.guildMapEnabled = true
            rulesChanged = true
        end
        if rulesChanged and not automaticRules then self:StampConnectionRules(connection) end
    end
    if not active then
        if self.ResetPresenceNotificationChecks then self:ResetPresenceNotificationChecks() end
        connection.attentionSince = {}
        connection.newMemberChecks = {}
    end
    if not receivedFromGuild and self.SendGuildActivation then self:SendGuildActivation(nil, true) end
    if active and not receivedFromGuild then
        if self.SendConnectionRules then self:SendConnectionRules(nil, true) end
        if self.SendHello then self:SendHello() end
    end
    if active and self.RaceLockedSync then self.RaceLockedSync:Broadcast() end
    if active and self.RefreshGuildRoster then self:RefreshGuildRoster() end
    if self.Enforcement then self.Enforcement:Refresh() end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

function iRC:ActivateNewGuildConnection()
    local connection = self:GetConnection()
    if not connection then return false end
    local canEstablishRules = self:CanAutomaticallyEstablishGuildRules()
    local canPromoteSavedBootstrap = canEstablishRules and not isEstablishedConnection(connection)
    if not pendingAutomaticActivation[connection] and not canPromoteSavedBootstrap then return false end
    pendingAutomaticActivation[connection] = nil

    -- The three-second first-use activation can still be pending while a test
    -- Guild Master configures the guild. A deliberate edit stamps the rules and
    -- makes them authoritative; never turn that saved ruleset back into
    -- replaceable bootstrap defaults when the delayed callback finally runs.
    if isEstablishedConnection(connection) then return false end

    local changed
    if canEstablishRules then
        connection.activationBootstrap = nil
        changed = self:SetGuildConnectionActive(true, false, nil, nil, true)
    else
        connection.activationBootstrap = true
        changed = self:SetGuildConnectionActive(true, true, 0, "")
    end
    if self.SendHello then self:SendHello() end
    if self.RequestGuildActivation then self:RequestGuildActivation(true) end
    if self.RequestConnectionRules then self:RequestConnectionRules() end
    if self.RaceGrid and self.RaceGrid.Refresh then self.RaceGrid:Refresh() end
    return changed
end

local automaticActivationToken
function iRC:ScheduleNewGuildActivation(delay)
    if not C_Timer or not C_Timer.After then return false end
    local token = {}
    automaticActivationToken = token
    local expectedGuildKey = self:GetGuildKey()
    local attempts = 0
    local function activateWhenReady()
        if automaticActivationToken ~= token then return end
        attempts = attempts + 1
        local currentGuildKey = iRC:GetGuildKey()
        if expectedGuildKey and currentGuildKey and currentGuildKey ~= expectedGuildKey then return end
        if not expectedGuildKey then expectedGuildKey = currentGuildKey end
        local connection = iRC:GetConnection()
        if not connection then
            if attempts < 5 then C_Timer.After(3, activateWhenReady) end
            return
        end
        if pendingAutomaticActivation[connection]
            or (connection.rulesBootstrap == true and iRC:CanAutomaticallyEstablishGuildRules()) then
            iRC:ActivateNewGuildConnection()
        end
    end
    C_Timer.After(math.max(0, tonumber(delay) or 3), activateWhenReady)
    return true
end

function iRC:SetGuildHomepageDescription(value)
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("homepage") then return false end
    if self:IsLowTrafficMode() then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    value = tostring(value or ""):gsub("[%c]", " "):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s%s+", " ")
    value = value:sub(1, self.GuildHomepageDescriptionMaxLength)
    if self:ContainsProfanity(value) then
        self:Print(self.Colors.Red .. self:Text("GUILD_DESCRIPTION_PROFANITY") .. self.Colors.Reset)
        return false
    end
    local data = connection.guildHomepageDescription
    local now = GetServerTime and GetServerTime() or time()
    data.text = value
    data.timestamp = math.max(now, math.floor(tonumber(data.timestamp) or 0) + 1)
    data.editedBy = self:GetPlayerName()
    self:RecordManagementConnectionStatus("homepage", data.editedBy, data.timestamp,
        self:GetPlayerName(), data.timestamp, "homepageDescription")
    if self.SendGuildHomepageDescription then self:SendGuildHomepageDescription(nil, true) end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    if self.RaceGrid then
        if self.RaceGrid.MarkLocalReportDirty then self.RaceGrid:MarkLocalReportDirty() end
        self.RaceGrid:BroadcastReport(false)
    end
    return true
end

function iRC:GetGuildHomepageClassBreakdown()
    local connection = self:GetConnection()
    return connection and connection.guildHomepageClassBreakdown
        or { mode = "ALL", minLevel = 1, maxLevel = 60, timestamp = 0, editedBy = "" }
end

function iRC:SetGuildHomepageClassBreakdown(mode, minLevel, maxLevel)
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("homepage") then return false end
    mode = tostring(mode or "ALL"):upper()
    if mode ~= "ALL" and mode ~= "RANGE" and mode ~= "MAX" then return false end
    minLevel = math.max(1, math.min(60, math.floor(tonumber(minLevel) or 1)))
    maxLevel = math.max(minLevel, math.min(60, math.floor(tonumber(maxLevel) or 60)))
    if mode == "ALL" then minLevel, maxLevel = 1, 60
    elseif mode == "MAX" then minLevel, maxLevel = 60, 60 end
    local data = self:GetConnection().guildHomepageClassBreakdown
    local now = GetServerTime and GetServerTime() or time()
    data.mode, data.minLevel, data.maxLevel = mode, minLevel, maxLevel
    data.timestamp = math.max(now, (tonumber(data.timestamp) or 0) + 1)
    data.editedBy = self:GetPlayerName()
    self:RecordManagementConnectionStatus("homepage", data.editedBy, data.timestamp,
        self:GetPlayerName(), data.timestamp, "homepageClasses")
    if self.SendGuildHomepageClassBreakdown then self:SendGuildHomepageClassBreakdown(nil, true) end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    if self.RaceGrid then
        if self.RaceGrid.MarkLocalReportDirty then self.RaceGrid:MarkLocalReportDirty() end
        self.RaceGrid:BroadcastReport(false)
    end
    return true
end

function iRC:SetGuildHomepageIcon(icon)
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("homepage") then return false end
    local connection = self:GetConnection()
    icon = math.floor(tonumber(icon) or 0)
    if not connection or icon < 1 or icon > #self.GuildHomepageIcons then return false end
    local data = connection.guildHomepageIcon
    local now = GetServerTime and GetServerTime() or time()
    data.icon = icon
    data.timestamp = math.max(now, math.floor(tonumber(data.timestamp) or 0) + 1)
    data.editedBy = self:GetPlayerName()
    self:RecordManagementConnectionStatus("homepage", data.editedBy, data.timestamp,
        self:GetPlayerName(), data.timestamp, "homepageIcon")
    if self.SendGuildHomepageIcon then self:SendGuildHomepageIcon(nil, true) end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    if self.RaceGrid then
        if self.RaceGrid.MarkLocalReportDirty then self.RaceGrid:MarkLocalReportDirty() end
        self.RaceGrid:BroadcastReport(false)
    end
    return true
end

function iRC:GetGuildHomepageTag()
    local connection = self:GetConnection()
    local tag = connection and connection.guildHomepageTag and connection.guildHomepageTag.tag or "NORMAL"
    if tag == "PVE" or tag == "PVP" or tag == "RP" then return tag end
    return "NORMAL"
end

function iRC:SetGuildHomepageTag(tag)
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("homepage") then return false end
    tag = tostring(tag or "NORMAL"):upper()
    if tag ~= "NORMAL" and tag ~= "PVE" and tag ~= "PVP" and tag ~= "RP" then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    local data = connection.guildHomepageTag
    local now = GetServerTime and GetServerTime() or time()
    data.tag = tag
    data.timestamp = math.max(now, math.floor(tonumber(data.timestamp) or 0) + 1)
    data.editedBy = self:GetPlayerName()
    self:RecordManagementConnectionStatus("homepage", data.editedBy, data.timestamp,
        self:GetPlayerName(), data.timestamp, "homepageTag")
    if self.SendGuildHomepageTag then self:SendGuildHomepageTag(nil, true) end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    if self.RaceGrid then
        if self.RaceGrid.MarkLocalReportDirty then self.RaceGrid:MarkLocalReportDirty() end
        self.RaceGrid:BroadcastReport(false)
    end
    return true
end

-- Rules, notification batching, and player-name helpers --------------------

function iRC:GetConnectionRules()
    local connection = self:GetConnection()
    return connection and connection.rules or self.DefaultConnectionRules
end

function iRC:IsAddonResponseRequired(connection)
    connection = connection or self:GetConnection()
    if not connection or connection.active ~= true or connection.rulesBootstrap == true then return false end
    local rules = connection.rules or self.DefaultConnectionRules
    return rules.requireIRC == true or rules.raceLock == true or rules.classLock == true or rules.nativeTongueOnly == true
        or rules.selfFoundOnly == true or rules.guildFoundOnly == true or rules.level60GuildFound == true
        or rules.sameRaceGroupsOnly == true or rules.guildGroupsOnly == true
end

function iRC:IsNewMemberWelcomeEnabled()
    local connection = self:GetConnection()
    return connection and connection.guildNotifications
        and connection.guildNotifications.welcomeNewMembers == true or false
end

function iRC:IsAutomaticWarningEnabled(channel)
    local connection = self:GetConnection()
    local settings = connection and connection.guildNotifications
    local key = ({ OFFICER = "enableOfficerWarnings", WHISPER = "enableWhisperWarnings", GUILD = "enableGuildWarnings" })[channel]
    return key and settings and settings[key] == true or false
end

local enforcementNotificationQueue = {}
local enforcementNotificationFlushPending = false
local ENFORCEMENT_BUNDLE_THRESHOLD, ENFORCEMENT_BUNDLE_NAME_LIMIT = 3, 6

local function enforcementSubjectList(rows)
    local names, seen = {}, {}
    for _, row in ipairs(rows) do
        local name = tostring(row.subject or "")
        local key = name:lower()
        if name ~= "" and not seen[key] then
            seen[key] = true
            names[#names + 1] = name
        end
    end
    table.sort(names)
    local visible = {}
    for index = 1, math.min(#names, ENFORCEMENT_BUNDLE_NAME_LIMIT) do visible[index] = names[index] end
    local label = #visible > 0 and table.concat(visible, ", ") or iRC:Text("ENFORCEMENT_WARNING_MULTIPLE_MEMBERS")
    if #names > ENFORCEMENT_BUNDLE_NAME_LIMIT then
        label = iRC:Text("ENFORCEMENT_WARNING_MORE", label, #names - ENFORCEMENT_BUNDLE_NAME_LIMIT)
    end
    return label
end

local function flushEnforcementNotifications()
    enforcementNotificationFlushPending = false
    local queued = enforcementNotificationQueue
    enforcementNotificationQueue = {}
    if not SendChatMessage then return end
    local channels = { OFFICER = {}, GUILD = {}, WHISPER = {} }
    for _, row in ipairs(queued) do
        local group = channels[row.channel]
        if group then group[#group + 1] = row end
    end
    local suppressedWhispers = #channels.WHISPER > ENFORCEMENT_BUNDLE_THRESHOLD and #channels.WHISPER or 0
    for _, channel in ipairs({ "OFFICER", "GUILD", "WHISPER" }) do
        local rows = channels[channel]
        if #rows <= ENFORCEMENT_BUNDLE_THRESHOLD then
            for _, row in ipairs(rows) do pcall(SendChatMessage, row.message, channel, nil, row.target) end
        elseif channel ~= "WHISPER" then
            local suffix = suppressedWhispers > 0
                and iRC:Text("ENFORCEMENT_WARNING_WHISPERS_SUPPRESSED", suppressedWhispers) or ""
            pcall(SendChatMessage, iRC:Text("ENFORCEMENT_WARNING_BUNDLE", #rows,
                enforcementSubjectList(rows), suffix), channel)
            iRC:DebugMsg(iRC:Text("ENFORCEMENT_WARNING_BUNDLED_DEBUG", #rows, channel), 3)
        end
    end
    if suppressedWhispers > 0 then
        iRC:DebugMsg(iRC:Text("ENFORCEMENT_WARNING_WHISPERS_DEBUG", suppressedWhispers), 2)
    end
end

function iRC:QueueEnforcementNotification(channel, message, target, subject)
    channel = tostring(channel or ""):upper()
    if not SendChatMessage or message == nil
        or channel ~= "OFFICER" and channel ~= "GUILD" and channel ~= "WHISPER" then return false end
    enforcementNotificationQueue[#enforcementNotificationQueue + 1] = {
        channel = channel, message = tostring(message), target = target, subject = subject,
    }
    if not enforcementNotificationFlushPending then
        enforcementNotificationFlushPending = true
        if C_Timer and C_Timer.After then C_Timer.After(0, flushEnforcementNotifications)
        else flushEnforcementNotifications() end
    end
    return true
end

local function normalizeFullPlayerName(name, defaultRealm)
    name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then return "" end
    if iRC:IsForeverClient() then return iRC:NormalizeName(name) end
    local character, realm = name:match("^([^-]+)%-(.+)$")
    character = character or name
    realm = realm or defaultRealm
    if not realm or realm == "" then return string.lower(character) end
    return string.lower(character .. "-" .. tostring(realm):gsub("%s+", ""))
end

function iRC:ResolveGuildMemberFullName(name)
    if type(name) ~= "string" or name == "" or not GetNumGuildMembers or not GetGuildRosterInfo then return nil end
    local hasRealm = not self:IsForeverClient() and name:find("-", 1, true) ~= nil
    local wantedFull = normalizeFullPlayerName(name, GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName and GetRealmName())
    local wantedShort, match
    if not hasRealm then wantedShort = self:NormalizeName(name) end
    for index = 1, GetNumGuildMembers(true) do
        local rosterName = GetGuildRosterInfo(index)
        if rosterName then
            local rosterFull = normalizeFullPlayerName(rosterName, GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName and GetRealmName())
            local matches = hasRealm and rosterFull == wantedFull or (wantedShort and self:NormalizeName(rosterName) == wantedShort)
            if matches then
                if match and match ~= rosterFull then return nil end
                match = rosterFull
            end
        end
    end
    return match
end

function iRC:FormatPlayerName(name)
    name = tostring(name or "")
    if self:IsForeverClient() then
        return (name:gsub("%-", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
    end
    local character, realm = name:match("^([^-]+)%-(.+)$")
    if character then
        local currentRealm = GetNormalizedRealmName and GetNormalizedRealmName() or ""
        if currentRealm == "" then currentRealm = GetRealmName and GetRealmName() or "" end
        local normalizedRealm = tostring(realm):gsub("%s+", ""):lower()
        local normalizedCurrent = tostring(currentRealm):gsub("%s+", ""):lower()
        if normalizedRealm == normalizedCurrent then return character end
        return name
    end
    return name
end

function iRC:FormatInviteContactName(name)
    local formatted = self:FormatPlayerName(name)
    formatted = formatted:gsub("^%l", string.upper)
    return (formatted:gsub("([%s%-])(%l)", function(separator, letter)
        return separator .. letter:upper()
    end))
end

function iRC:GetWhisperTargetName(name)
    local target = self:FormatPlayerName(name)
    if self:IsForeverClient() then
        -- Forever exposes UnitName as "First Last", while chat addresses the
        -- same character using the visible "First-Last" form.
        target = target:gsub("%s+", "-")
    end
    return target
end

function iRC:OpenWhisper(name, initialMessage)
    local target = self:GetWhisperTargetName(name)
    if target == "" then return false end
    if ChatFrame_OpenChat then
        ChatFrame_OpenChat("/w " .. target .. " " .. tostring(initialMessage or ""), DEFAULT_CHAT_FRAME)
        return true
    end
    if ChatFrame_SendTell then
        ChatFrame_SendTell(target)
        return true
    end
    return false
end

-- Progression-mode rules ----------------------------------------------------

function iRC:MarkGuildFoundRequired(connection)
    connection = connection or self:GetConnection()
    if not connection then return false end
    connection.guildFoundEverActive = true
    return true
end

function iRC:IsGuildFoundRequired(connection)
    connection = connection or self:GetConnection()
    if not connection then return false end
    local rules = connection.rules or self.DefaultConnectionRules
    if rules.guildFoundOnly == true or rules.level60GuildFound == true then
        self:MarkGuildFoundRequired(connection)
        return true
    end
    return connection.guildFoundEverActive == true
end

function iRC:GetProgressionMode(rules)
    rules = rules or self:GetConnectionRules() or self.DefaultConnectionRules
    if rules.selfFoundOnly then return "SELF_FOUND" end
    if rules.guildFoundOnly then return "GUILD_FOUND" end
    if rules.level60GuildFound then return "SELF_FOUND_OR_GUILD_FOUND" end
    return "NONE"
end

function iRC:GetMaxLevelProgressionMode(rules)
    rules = rules or self:GetConnectionRules() or self.DefaultConnectionRules
    if rules.level60GuildFound then return "GUILD_FOUND" end
    if rules.allowLevel60WithoutSelfFound then return "UNRESTRICTED" end
    return "SELF_FOUND"
end

function iRC:IsGuildFoundProgressionApplicable(level, selfFound, rules)
    rules = rules or self:GetConnectionRules() or self.DefaultConnectionRules
    local progression = self:GetProgressionMode(rules)
    if progression == "GUILD_FOUND" then return true end
    if progression == "SELF_FOUND_OR_GUILD_FOUND" then return selfFound ~= true end
    return progression == "SELF_FOUND" and (tonumber(level) or 0) >= 60
        and self:GetMaxLevelProgressionMode(rules) == "GUILD_FOUND"
end

-- Keep every Guild-Found subsystem on the same applicability decision. The
-- hybrid rule protects characters that are not currently Self-Found, while a
-- confirmed Personal Bank is protected immediately at any level.
function iRC:IsGuildFoundEconomyActive(level, selfFound, rules)
    if not self:IsGuildConnectionActive() then return false end
    rules = rules or self:GetConnectionRules() or self.DefaultConnectionRules
    if rules.guildFoundOnly ~= true and rules.level60GuildFound ~= true then return false end
    if self.Identity and self.Identity:IsPersonalBank(self:GetPlayerName()) then return true end
    if level == nil then level = UnitLevel and UnitLevel("player") or 0 end
    if selfFound == nil then selfFound = self:GetSelfFoundState() end
    return self:IsGuildFoundProgressionApplicable(level, selfFound, rules)
end

function iRC:SetProgressionMode(mode)
    if not self:IsGuildMaster() then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    if mode == "SELF_FOUND" then
        connection.rules.selfFoundOnly = true
        connection.rules.guildFoundOnly = false
        connection.rules.level60GuildFound = false
        connection.rules.allowLevel60WithoutSelfFound = false
    elseif mode == "SELF_FOUND_OR_GUILD_FOUND" then
        connection.rules.selfFoundOnly = false
        connection.rules.guildFoundOnly = false
        connection.rules.level60GuildFound = true
        connection.rules.allowLevel60WithoutSelfFound = false
        self:MarkGuildFoundRequired(connection)
    elseif mode == "GUILD_FOUND" then
        connection.rules.selfFoundOnly = false
        connection.rules.guildFoundOnly = true
        connection.rules.level60GuildFound = false
        connection.rules.allowLevel60WithoutSelfFound = false
        self:MarkGuildFoundRequired(connection)
    else
        connection.rules.selfFoundOnly = false
        connection.rules.guildFoundOnly = false
        connection.rules.level60GuildFound = false
        connection.rules.allowLevel60WithoutSelfFound = false
    end
    if not connection.rules.guildFoundOnly and not connection.rules.level60GuildFound then
        connection.rules.guildFoundTradeExceptions = false
    end
    if self.InvalidateGuildMemberRows then self:InvalidateGuildMemberRows() end
    self:StampConnectionRules(connection)
    if self.ScheduleConnectionRulesBroadcast then self:ScheduleConnectionRulesBroadcast() end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    if self.Enforcement then self.Enforcement:Refresh() end
    return true
end

function iRC:SetMaxLevelProgressionMode(mode)
    if not self:IsGuildMaster() or self:GetProgressionMode() ~= "SELF_FOUND" then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    connection.rules.level60GuildFound = mode == "GUILD_FOUND"
    connection.rules.allowLevel60WithoutSelfFound = mode == "UNRESTRICTED"
    if not connection.rules.level60GuildFound and not connection.rules.guildFoundOnly then
        connection.rules.guildFoundTradeExceptions = false
    end
    if self.InvalidateGuildMemberRows then self:InvalidateGuildMemberRows() end
    if connection.rules.level60GuildFound then self:MarkGuildFoundRequired(connection) end
    self:StampConnectionRules(connection)
    if self.ScheduleConnectionRulesBroadcast then self:ScheduleConnectionRulesBroadcast() end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    if self.Enforcement then self.Enforcement:Refresh() end
    return true
end

function iRC:SetConnectionRule(key, value)
    if not self:IsGuildMaster() or self.DefaultConnectionRules[key] == nil then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    value = value and true or false
    if value and (key == "nativeTongueOnly" or key == "sameRaceGroupsOnly" or key == "allowLevel60MixedRaceGroups")
        and connection.rules.raceLock ~= true then return false end
    if value and key == "guildFoundTradeExceptions"
        and connection.rules.guildFoundOnly ~= true and connection.rules.level60GuildFound ~= true then return false end
    if value and key == "enableGuildDeathMessage" and not self:IsOfficialHardcoreRealm() then return false end
    if value and key == "classLock" then
        local guildClass = self:GetGuildMasterClass()
        if guildClass == "" then
            self:DebugMsg("Class Lock could not be enabled because the native Guild Master's class is not available in the roster.", 1)
            return false
        end
        connection.rules.guildClass = guildClass
        self:DebugMsg("Class Lock master class set to " .. guildClass .. ".", 3)
        connection.rules.raceLock = false
        connection.rules.nativeTongueOnly = false
        connection.rules.sameRaceGroupsOnly = false
        connection.rules.allowLevel60MixedRaceGroups = false
    elseif value and key == "raceLock" then
        connection.rules.classLock = false
    end
    connection.rules[key] = value
    if key == "selfFoundOnly" or key == "guildFoundOnly" or key == "level60GuildFound"
        or key == "allowLevel60WithoutSelfFound" then
        normalizeProgressionRules(connection.rules)
    end
    if self.InvalidateGuildMemberRows then self:InvalidateGuildMemberRows() end
    if key == "raceLock" and not value then
        connection.rules.nativeTongueOnly = false
        connection.rules.sameRaceGroupsOnly = false
        connection.rules.allowLevel60MixedRaceGroups = false
    end
    if value and key == "level60GuildFound" then
        connection.rules.allowLevel60WithoutSelfFound = false
    elseif value and key == "allowLevel60WithoutSelfFound" then
        connection.rules.level60GuildFound = false
    end
    if connection.rules.selfFoundOnly and connection.rules.level60GuildFound then self:MarkGuildFoundRequired(connection) end
    self:StampConnectionRules(connection)
    if self.ScheduleConnectionRulesBroadcast then self:ScheduleConnectionRulesBroadcast() end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    if self.Enforcement then self.Enforcement:Refresh() end
    if self.GuildMap then
        if self.GuildMap.UpdateToggle then self.GuildMap.UpdateToggle() end
        self.GuildMap:UpdatePins()
        if key == "guildMapEnabled" and value then self.GuildMap:SchedulePosition(3) end
    end
    return true
end

function iRC:SetGuildAnnouncementTarget(key, value)
    if not self:IsGuildMaster() then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    if key == "guildLevelAnnouncementMinimum" then
        value = math.max(10, math.min(60, math.floor((tonumber(value) or 60) / 10) * 10))
    elseif key == "guildProfessionAnnouncementSkill" then
        value = math.max(75, math.min(300, math.floor((tonumber(value) or 300) / 75) * 75))
    else
        return false
    end
    connection.rules[key] = value
    self:StampConnectionRules(connection)
    if self.ScheduleConnectionRulesBroadcast then self:ScheduleConnectionRulesBroadcast() end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

function iRC:SetSameRaceMinimumLevel(value)
    if not self:IsGuildMaster() then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    connection.rules.sameRaceMinimumLevel = math.max(1, math.min(60, math.floor(tonumber(value) or 1)))
    self:StampConnectionRules(connection)
    if self.ScheduleConnectionRulesBroadcast then self:ScheduleConnectionRulesBroadcast() end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    if self.Enforcement then self.Enforcement:Refresh() end
    return true
end

function iRC:SetGuildGroupsMinimumLevel(value)
    if not self:IsGuildMaster() then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    connection.rules.guildGroupsMinimumLevel = math.max(1, math.min(60, math.floor(tonumber(value) or 1)))
    self:StampConnectionRules(connection)
    if self.ScheduleConnectionRulesBroadcast then self:ScheduleConnectionRulesBroadcast() end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    if self.Enforcement then self.Enforcement:Refresh() end
    return true
end

function iRC:SetGuildContacts(value)
    if not self:HasGuildPermission("homepage") then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    value = tostring(value or ""):gsub("[%c]", " "):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s%s+", " ")
    if #value > 140 then
        self:Print(self.Colors.Red .. self:Text("GUILD_CONTACTS_TOO_LONG") .. self.Colors.Reset)
        return false
    end
    local previous = {}
    for name in tostring(connection.rules.guildContacts or ""):gmatch("[^,]+") do
        local fullName = self:ResolveGuildMemberFullName(name:gsub("^%s+", ""):gsub("%s+$", ""))
        if fullName then previous[fullName] = true end
    end
    local now = GetServerTime and GetServerTime() or time()
    local normalized, details, count = {}, {}, 0
    for name in value:gmatch("[^,]+") do
        local fullName = self:ResolveGuildMemberFullName(name:gsub("^%s+", ""):gsub("%s+$", ""))
        if not fullName then return false end
        count = count + 1
        if count > 5 then
            self:Print(self.Colors.Red .. self:Text("GUILD_CONTACTS_TOO_LONG") .. self.Colors.Reset)
            return false
        end
        normalized[#normalized + 1] = fullName
        details[fullName] = connection.guildContactDetails[fullName]
        if not details[fullName] and not previous[fullName] then
            details[fullName] = { addedAt = now, addedBy = self:GetPlayerName(), updatedAt = now, note = "" }
        end
    end
    value = table.concat(normalized, ", ")
    if #value > 140 then
        self:Print(self.Colors.Red .. self:Text("GUILD_CONTACTS_TOO_LONG") .. self.Colors.Reset)
        return false
    end
    connection.guildContactDetails = details
    connection.rules.guildContacts = value
    connection.guildContactsTimestamp = math.max(time(), connection.guildContactsTimestamp + 1)
    connection.guildContactsSource = self:GetPlayerName()
    self:RecordManagementConnectionStatus("homepage", connection.guildContactsSource, connection.guildContactsTimestamp,
        self:GetPlayerName(), connection.guildContactsTimestamp, "guildContacts")
    if self:IsGuildMaster() then
        self:StampConnectionRules(connection)
        if self.ScheduleConnectionRulesBroadcast then self:ScheduleConnectionRulesBroadcast() end
    elseif self.SendGuildContacts then
        self:SendGuildContacts(nil, true)
    end
    if self.SendGuildContactMetadata then self:SendGuildContactMetadata(nil, nil, true) end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    if self.RaceGrid then
        if self.RaceGrid.MarkLocalReportDirty then self.RaceGrid:MarkLocalReportDirty() end
        self.RaceGrid:BroadcastReport(false)
    end
    return true
end

function iRC:GetGuildContactDetails(name)
    local connection = self:GetConnection()
    local fullName = self:ResolveGuildMemberFullName(name) or name
    return connection and connection.guildContactDetails and connection.guildContactDetails[fullName] or nil
end

iRC.Frame:RegisterEvent("ADDON_LOADED")
iRC.Frame:RegisterEvent("PLAYER_LOGIN")
iRC.Frame:RegisterEvent("PLAYER_REGEN_DISABLED")
iRC.Frame:RegisterEvent("PLAYER_REGEN_ENABLED")
iRC.Frame:RegisterEvent("CHAT_MSG_SYSTEM")
iRC.Frame:SetScript("OnEvent", function(_, event, loadedName)
    if event == "ADDON_LOADED" then
        if loadedName ~= iRC.Name then return end
        savedVariablesReady = true
        local savedConnections = ensureAccountConnectionStore()
        if iRC.LayerRegistry then iRC.LayerRegistry:AttachStore(iRCDB) end
        for key, connection in pairs(savedConnections) do
            if type(connection) == "table" then
                savedConnectionKeysAtLoad[key] = true
                if type(connection.members) == "table" then
                    for _, profile in pairs(connection.members) do
                        if type(profile) == "table" then profile.testGuildMasterOverride = nil end
                    end
                end
            end
        end
        iRCCharDB = iRCCharDB or {}
        iRCCharDB.settings = nil
        iRCCharDB.connections = nil
        iRCCharDB.guildConnectionActive = nil
        iRCCharDB.guildFoundGuilds = nil
        iRCCharDB.persistenceVersion = nil
        local settings = iRC:GetSettings()
        -- Discard the retired developer-only settings from existing accounts.
        settings.testGuildMasterOverride = nil
        settings.suppressPresenceWarnings = nil
        settings.suppressRuleSending = nil
        settings.showTrafficMonitorForTesting = nil
        settings.showFunctionProfilerForTesting = nil
        settings.showOfficerSettingsForTesting = nil
        iRCDB.adminFeedbackHistory = nil
    elseif event == "PLAYER_LOGIN" then
        iRC.StartupTrafficReadyAt = (GetTime and GetTime() or 0) + 3
        iRC:DebugMsg(iRC:Text("DEBUG_MODE"), 3)
        iRC:PrintLoaded()
        iRC:ScheduleNewGuildActivation(3)
    elseif event == "PLAYER_REGEN_DISABLED" then
        iRC:EnterLowTrafficMode()
        iRC:CloseAllWindows()
    elseif event == "PLAYER_REGEN_ENABLED" then
        iRC:LeaveLowTrafficMode()
    elseif event == "CHAT_MSG_SYSTEM" then
        readWhisperOfflineError(loadedName)
    end
end)
