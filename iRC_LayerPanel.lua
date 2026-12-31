local _, private = ...
local iRC = private and private.iRC
local reader = iRC and iRC.LocalLayerReader
if not reader then return end

local panel = { prefix = "iRCShardV1" }
iRC.LayerPanelActions = panel

local QUERY, REPLY, RESULT = "SHARD_CHECK_REQUEST", "SHARD_CHECK_REPLY", "SHARD_CHECK_RESULT"
local GROUP_CHECK_COOLDOWN, HOVER_CHECK_COOLDOWN, CHECK_WINDOW = 15, 3, 5
local PEER_CHECK_COOLDOWN = 30
local INVITE_WINDOW, SWAP_WINDOW = 10, 120
local POST_SWAP_DECLINE_WINDOW = 5
local ZONE_SWAP_LIMIT, ZONE_SWAP_WINDOW = 10, 3600
local HOME_PARTY = LE_PARTY_CATEGORY_HOME or 1
local layerSwapName = "|cff7fd4ffLayerSwap" .. iRC.Colors.Reset .. iRC.Colors.iRC
local nextGroupCheckAt, nextHoverCheckAt, nextRequest = 0, 0, 0
local pending, awaitingResult, nextPeerCheckAt = {}, {}, {}
local swapRequest, postSwap
local hostOffLoginScheduled, hostOffAfterShardPending, hostOffCheckQueued

local function readValue(callback, ...)
    if type(callback) ~= "function" then return nil end
    local ok, value = pcall(callback, ...)
    if ok and not iRC:IsSecretValue(value) then return value end
end

local function returnsTrue(callback, ...)
    return readValue(callback, ...) == true
end

local function isLayerSwapLoaded()
    return returnsTrue(C_AddOns and C_AddOns.IsAddOnLoaded, "LayerSwap")
end

local function layerSwapCommand()
    if not isLayerSwapLoaded() then return nil end
    local slash = _G.SlashCmdList and _G.SlashCmdList.LAYERSWAP
    return type(slash) == "function" and slash or nil
end

local function quietSwapCommand()
    local slash = layerSwapCommand()
    if not slash then return nil end

    -- Older LayerSwap builds used a chat request. The direct search in the
    -- verified build uses addon whispers when these Forever APIs are available.
    local metadata = C_AddOns.GetAddOnMetadata
    if type(metadata) ~= "function" then return nil end
    local ok, version = pcall(metadata, "LayerSwap", "Version")
    if not ok or iRC:IsSecretValue(version) or type(version) ~= "string" then return nil end
    local major, minor, patch = version:match("^v?(%d+)%.(%d+)%.(%d+)")
    major, minor, patch = tonumber(major), tonumber(minor), tonumber(patch)
    if not major or major < 1 or major == 1 and (minor < 14 or minor == 14 and patch < 83) then return nil end

    if not returnsTrue(C_ChatInfo and C_ChatInfo.AreOutgoingAddonChatMessagesRestricted)
        or type(C_ChatInfo.SendAddonMessage) ~= "function"
        or not C_FriendList or type(C_FriendList.SendWho) ~= "function"
        or type(C_FriendList.GetNumWhoResults) ~= "function"
        or type(C_FriendList.GetWhoInfo) ~= "function" then return nil end
    return slash, version
end

local function savedTable(value)
    if not iRC:IsSecretValue(value) and type(value) == "table" then return value end
end

local function savedTimestamp(value)
    if not iRC:IsSecretValue(value) and type(value) == "number" and value > 0 and value < math.huge then
        return value
    end
end

local function zoneSwapQuota(version, mapID)
    -- This record belongs to LayerSwap. Read only the layout verified for
    -- 1.14.83 and let newer builds handle their own cooldowns.
    if version ~= "1.14.83" or not savedTimestamp(mapID) then return nil end
    local db = savedTable(_G.LayerSwapDB)
    if not db or iRC:IsSecretValue(db.limit) then return nil end
    if db.limit == nil then return ZONE_SWAP_LIMIT end
    local limit = savedTable(db.limit)
    if not limit or iRC:IsSecretValue(limit.who) or type(limit.who) ~= "string" then return nil end

    local player = iRC:NormalizeName(readValue(iRC.GetPlayerName, iRC))
    if player == "" or player ~= iRC:NormalizeName(limit.who) then return nil end
    local zones = savedTable(limit.zones)
    if not zones then return nil end
    local key = tostring(mapID)
    if iRC:IsSecretValue(zones[key]) then return nil end
    if zones[key] == nil then return ZONE_SWAP_LIMIT end
    local record = savedTable(zones[key])
    if not record then return nil end
    local now = time()
    local start = savedTimestamp(record.start)
    local moves = savedTable(record.moves)
    if not start or start > now or not moves then return nil end
    local hold = savedTimestamp(record.hold)
    if hold and hold > now and hold - now <= ZONE_SWAP_WINDOW
        and not iRC:HasSecretValues(record.unsure, record.maybe) and not record.unsure and not record.maybe then
        return 0, math.ceil(hold - now)
    end

    if now - start >= ZONE_SWAP_WINDOW then return ZONE_SWAP_LIMIT end
    local used = 0
    for _, value in ipairs(moves) do
        local movedAt = savedTimestamp(value)
        if movedAt and movedAt >= start and movedAt <= now then
            used = used + 1
            if used == ZONE_SWAP_LIMIT then break end
        end
    end
    return ZONE_SWAP_LIMIT - used, used > 0 and math.ceil(start + ZONE_SWAP_WINDOW - now) or nil
end

local function zoneSwapCooldown(version, mapID)
    local remaining, seconds = zoneSwapQuota(version, mapID)
    if remaining == 0 then return seconds end
end

function panel:GetSwapQuota(mapID)
    if not isLayerSwapLoaded() then return nil end
    local version = readValue(C_AddOns.GetAddOnMetadata, "LayerSwap", "Version")
    if version ~= "1.14.83" then return nil end
    local remaining, seconds = zoneSwapQuota(version, mapID)
    return remaining, seconds, ZONE_SWAP_LIMIT
end

local function formatSwapCooldown(seconds)
    return iRC:Text("LAYER_SWAP_ZONE_COOLDOWN", math.floor(seconds / 60), seconds % 60)
end

function panel:GetSwapAvailability(mapID)
    local command, version = quietSwapCommand()
    if not command then return false end
    local seconds = zoneSwapCooldown(version, mapID)
    return true, seconds and formatSwapCooldown(seconds)
end

local function invitePopupVisible()
    local visible = readValue(StaticPopup_Visible, "PARTY_INVITE")
    return visible ~= nil and visible ~= false
end

local function printSwapStatus(key, ...)
    iRC:Print(iRC.Colors.iRC .. iRC:Text(key, ...) .. iRC.Colors.Reset)
end

function panel:RequestSwap(mapID)
    local command, version = quietSwapCommand()
    if not command then return false end
    if not iRC:CanOpenPanel() then return false end
    local seconds = zoneSwapCooldown(version, mapID)
    if seconds then
        iRC:Print(iRC.Colors.iRC .. formatSwapCooldown(seconds) .. iRC.Colors.Reset)
        return false
    end
    local now = GetTime()
    local canAccept = type(AcceptGroup) == "function" and type(StaticPopup_Visible) == "function"
        and C_Timer and C_Timer.After and readValue(IsInGroup) == false
        and readValue(IsInInstance) == false and not invitePopupVisible()
    local newRequest = canAccept and (not swapRequest or now > swapRequest.inviteUntil)
    if newRequest then printSwapStatus("LAYER_SWAP_REQUESTING", layerSwapName) end
    -- The swap command starts the native search. LayerSwap's button can
    -- instead offer General on a retry, and its guild command can draft chat.
    local ok = pcall(command, "swap")
    if ok and newRequest then
        postSwap = nil
        swapRequest = { inviteUntil = now + INVITE_WINDOW, transferUntil = now + SWAP_WINDOW }
    elseif not ok then
        printSwapStatus("LAYER_SWAP_FAILED", layerSwapName)
    end
    return ok
end

local function completeSwapLeave(cleanup)
    if postSwap ~= cleanup or cleanup.declineUntil then return end
    if GetTime() > cleanup.leaveUntil then
        postSwap = nil
        return
    end
    cleanup.declineUntil = GetTime() + POST_SWAP_DECLINE_WINDOW
end

local function handleExtraSwapInvite(questSession)
    local cleanup = postSwap
    if not cleanup then return false end
    if not cleanup.declineUntil and readValue(IsInGroup) == false then completeSwapLeave(cleanup) end
    if postSwap ~= cleanup or not cleanup.declineUntil or GetTime() > cleanup.declineUntil then
        if cleanup.declineUntil or GetTime() > cleanup.leaveUntil then postSwap = nil end
        return false
    end

    -- DeclineGroup operates on the current invitation. Replace the token when
    -- another invite arrives, or clear it if the new invite is for quest sync.
    cleanup.pendingInvite = nil
    if iRC:IsSecretValue(questSession) or questSession == true then return true end
    if type(DeclineGroup) ~= "function" or not (C_Timer and C_Timer.After) then return true end
    local invite = {}
    cleanup.pendingInvite = invite
    C_Timer.After(0, function()
        if postSwap ~= cleanup or cleanup.pendingInvite ~= invite then return end
        cleanup.pendingInvite = nil
        if GetTime() > cleanup.declineUntil or readValue(IsInGroup) ~= false
            or readValue(IsInInstance) ~= false or iRC:IsCombatTrafficBlocked()
            or not invitePopupVisible() then return end

        local ok, declined = pcall(DeclineGroup)
        if not ok or iRC:IsSecretValue(declined) or declined == false then return end
        if postSwap == cleanup and not cleanup.pendingInvite and type(StaticPopup_Hide) == "function" then
            pcall(StaticPopup_Hide, "PARTY_INVITE")
        end
        if not cleanup.reported then
            cleanup.reported = true
            printSwapStatus("LAYER_SWAP_DECLINED_EXTRA")
        end
    end)
    return true
end

function panel:OnPartyInvite(name, guid, questSession)
    if handleExtraSwapInvite(questSession) then return end
    local request = swapRequest
    if not request or request.inviter or GetTime() > request.inviteUntil then return end
    if request.pendingInvite then
        -- AcceptGroup acts on the current invite, so a replacement makes the
        -- deferred acceptance ambiguous.
        request.pendingInvite = nil
        return
    end
    if iRC:IsSecretValue(questSession) or questSession == true then return end
    local key = iRC:NormalizeName(name)
    if iRC:IsSecretValue(guid) or type(guid) ~= "string" or guid == "" then guid = nil end
    if key == "" and not guid then return end

    local invite = { name = key, guid = guid }
    request.pendingInvite = invite
    -- Check after Blizzard shows the invite and LayerSwap handles any decline.
    C_Timer.After(0, function()
        if swapRequest ~= request or request.pendingInvite ~= invite then return end
        request.pendingInvite = nil
        if GetTime() > request.inviteUntil or readValue(IsInGroup) ~= false
            or readValue(IsInInstance) ~= false or iRC:IsCombatTrafficBlocked()
            or not invitePopupVisible() then return end

        request.inviter, request.joinUntil = invite, GetTime() + INVITE_WINDOW
        printSwapStatus("LAYER_SWAP_ACCEPTING")
        if not pcall(AcceptGroup) then swapRequest = nil end
    end)
end

function panel:OnPartyInviteCancelled()
    if swapRequest then swapRequest.pendingInvite = nil end
    if postSwap then postSwap.pendingInvite = nil end
end

local function inviterIsInParty(inviter)
    if inviter.guid then
        local inParty = readValue(C_PartyInfo and C_PartyInfo.IsGUIDInGroup, inviter.guid, HOME_PARTY)
        if inParty ~= nil then return inParty == true end
    end
    return inviter.name ~= "" and iRC.GuildMap:HasLayerSwapInviter(inviter.name)
end

function panel:OnGroupJoined(category)
    postSwap = nil
    local request = swapRequest
    if not request then return end
    if not request.inviter or request.joined or GetTime() > request.joinUntil
        or iRC:IsSecretValue(category) or category ~= HOME_PARTY then
        swapRequest = nil
        return
    end
    request.joined = true
    C_Timer.After(0, function()
        if swapRequest == request and invitePopupVisible()
            and inviterIsInParty(request.inviter) then
            pcall(StaticPopup_Hide, "PARTY_INVITE")
        end
    end)
end

function panel:OnGroupLeft(category)
    if postSwap and not iRC:IsSecretValue(category) and category == HOME_PARTY then
        completeSwapLeave(postSwap)
    end
    swapRequest = nil
    self:RecheckHostOffAfterShard()
end

function panel:OnShardTransfer()
    local request = swapRequest
    if not request then return end
    if not request.inviter then
        swapRequest = nil
        return
    end
    -- The next frame lets both addons finish receiving the transfer event.
    C_Timer.After(0, function()
        if swapRequest ~= request then return end
        swapRequest = nil
        if not request.joined or GetTime() > request.transferUntil
            or readValue(IsInGroup, HOME_PARTY) ~= true
            or readValue(IsInInstance) ~= false or not inviterIsInParty(request.inviter) then return end

        printSwapStatus("LAYER_SWAP_CONFIRMED")
        local leaveParty = C_PartyInfo and C_PartyInfo.LeaveParty or LeaveParty
        if type(leaveParty) == "function" then
            printSwapStatus("LAYER_SWAP_LEAVING")
            local cleanup = { leaveUntil = GetTime() + POST_SWAP_DECLINE_WINDOW }
            postSwap = cleanup
            local ok, left = pcall(leaveParty, HOME_PARTY)
            if not ok or iRC:IsSecretValue(left) or left == false then
                if postSwap == cleanup then postSwap = nil end
            elseif readValue(IsInGroup) == false then
                completeSwapLeave(cleanup)
            end
        end
    end)
end

local function tryHostOff()
    if iRC:GetSettings().disableLayerSwapHostOnLogin ~= true then return true end
    if not isLayerSwapLoaded() or type(IsInGroup) ~= "function" then return true end
    if iRC:IsCombatTrafficBlocked() then return false end
    local ok, grouped = pcall(IsInGroup)
    if not ok or iRC:IsSecretValue(grouped) or grouped ~= false then return false end

    -- The Host checkbox applies the native setting without the status report
    -- that LayerSwap appends to its slash command.
    local hostOption = _G.LayerSwapOptionHost
    if not hostOption or not returnsTrue(hostOption.get) then return true end
    local onClick = hostOption:GetScript("OnClick")
    if not onClick then return true end
    hostOption:SetChecked(false)
    if not pcall(onClick, hostOption) then
        hostOption:SetChecked(returnsTrue(hostOption.get))
    end
    return true
end

local function queueHostOffCheck()
    if hostOffCheckQueued or not (C_Timer and C_Timer.After) then return end
    hostOffCheckQueued = true
    -- Let LayerSwap finish processing the login, transfer, or group event.
    C_Timer.After(0, function()
        hostOffCheckQueued = false
        if tryHostOff() then hostOffAfterShardPending = false end
    end)
end

function panel:ScheduleHostOffAtLogin(isInitialLogin)
    if iRC:IsSecretValue(isInitialLogin) or isInitialLogin ~= true or hostOffLoginScheduled
        or iRC:GetSettings().disableLayerSwapHostOnLogin ~= true then return end
    hostOffLoginScheduled = true
    queueHostOffCheck()
end

function panel:ScheduleHostOffAfterShard()
    if iRC:GetSettings().disableLayerSwapHostOnLogin ~= true or not isLayerSwapLoaded() then return end
    hostOffAfterShardPending = true
    queueHostOffCheck()
end

function panel:RecheckHostOffAfterShard()
    if hostOffAfterShardPending then queueHostOffCheck() end
end

function panel:PruneExpired(now)
    local current = reader.reading
    for _, checks in ipairs({ nextPeerCheckAt, awaitingResult }) do
        for key, check in pairs(checks) do
            if check.reading ~= current or now >= check.expiresAt then checks[key] = nil end
        end
    end
    for key, check in pairs(pending) do
        if check.reading ~= current then pending[key] = nil end
    end
    if swapRequest and (now >= swapRequest.transferUntil or (not swapRequest.inviter and now >= swapRequest.inviteUntil)) then
        swapRequest = nil
    end
    if postSwap and now >= (postSwap.declineUntil or postSwap.leaveUntil) then postSwap = nil end
end

local function send(kind, distribution, mapId, request, number, recipient, target)
    if iRC:IsChatMessagingLocked() then return false end
    local message = table.concat({ kind, mapId, request, number, recipient or "" }, "\t")
    return iRC:SendAddonTraffic(panel.prefix, message, distribution, target and iRC:GetWhisperTargetName(target))
end

local function startComparison(mapId, distribution, target)
    local reading = reader:GetReading(mapId)
    if not reading then return false end
    nextRequest = nextRequest + 1
    local check = {
        mapId = mapId, reading = reading, targetKey = target and iRC:NormalizeName(target),
        id = nextRequest, peers = {},
    }
    if not send(QUERY, distribution, mapId, check.id, reading.entry.number, nil, target) then return false end
    pending[distribution] = check
    C_Timer.After(1, function()
        if pending[distribution] ~= check then return end
        pending[distribution] = nil
        local currentMap, currentDistribution = iRC.GuildMap:GetLayerComparisonContext(target, distribution)
        if check.mapId ~= currentMap or distribution ~= currentDistribution
            or reader:GetReading(currentMap) ~= check.reading then return end
        local number
        for key, suggestion in pairs(check.peers) do
            if target or iRC.GuildMap:GetLayerComparisonContext(key, distribution) == currentMap then
                number = math.min(number or check.reading.entry.number, suggestion)
            end
        end
        if not number then return end
        if not send(RESULT, currentDistribution, currentMap, check.id, number, nil, target) then return end
        reader:AgreeOnNumber(currentMap, number)
        iRC.GuildMap:UpdateLocalLayerDisplay()
    end)
    return true
end

function panel:Compare()
    if not self.registered or not (C_Timer and C_Timer.After) then return false end
    local now = GetTime()
    if now < nextGroupCheckAt then return false end
    local mapId, distribution = iRC.GuildMap:GetLayerComparisonContext()
    if not mapId then return false end
    nextGroupCheckAt = now + GROUP_CHECK_COOLDOWN
    return startComparison(mapId, distribution)
end

function panel:CompareHover(unit)
    if not self.registered or not (C_Timer and C_Timer.After) then return false end
    local now = GetTime()
    if now < nextHoverCheckAt then return false end
    local mapId, target = iRC.GuildMap:GetLayerHoverPeer(unit)
    if not target then return false end
    local reading = reader:GetReading(mapId)
    if not reading then return false end
    local key = iRC:NormalizeName(target)
    if key == "" or key == iRC:NormalizeName(iRC:GetPlayerName()) then return false end
    local previous = nextPeerCheckAt[key]
    if previous and previous.reading == reading and now < previous.expiresAt then return false end
    nextHoverCheckAt = now + HOVER_CHECK_COOLDOWN
    for peer, check in pairs(nextPeerCheckAt) do
        if check.reading ~= reading or now >= check.expiresAt then nextPeerCheckAt[peer] = nil end
    end
    nextPeerCheckAt[key] = { reading = reading, expiresAt = now + PEER_CHECK_COOLDOWN }
    return startComparison(mapId, "WHISPER", target)
end

function panel:Receive(message, distribution, sender)
    if not iRC:AcceptIncomingAddonTraffic(self.prefix, message, distribution, sender, "layer-confirmation") then return end
    local kind, map, request, number, recipient = message:match("^(%u[%u_]+)\t(%d+)\t(%d+)\t(%d+)\t([^\t]*)$")
    map, request, number = tonumber(map), tonumber(request), tonumber(number)
    if not map or not request or request < 1 or request > 2147483647 or not number or number < 1 or number > 99 then return end
    local currentMap, currentDistribution = iRC.GuildMap:GetLayerComparisonContext(sender, distribution)
    if map ~= currentMap or distribution ~= currentDistribution then return end
    local reading = reader:GetReading(currentMap)
    if not reading then return end
    local key = iRC:NormalizeName(sender)
    local resultKey = distribution .. "\t" .. key
    local target = distribution == "WHISPER" and sender or nil
    local now = GetTime()

    if kind == QUERY and recipient == "" then
        for peer, check in pairs(awaitingResult) do
            if now > check.expiresAt then awaitingResult[peer] = nil end
        end
        if send(REPLY, distribution, map, request, reading.entry.number, key, target) then
            awaitingResult[resultKey] = { id = request, reading = reading, expiresAt = now + CHECK_WINDOW }
        end
    elseif kind == REPLY and recipient == iRC:NormalizeName(iRC:GetPlayerName()) then
        local check = pending[distribution]
        if check and check.id == request and check.mapId == map and check.reading == reading
            and (not target or check.targetKey == key) then
            check.peers[key] = number
            if iRC.RecordRelayReceipt then iRC:RecordRelayReceipt("layers", sender, sender, nil, true) end
        end
    elseif kind == RESULT and recipient == "" then
        local check = awaitingResult[resultKey]
        if not check or request ~= check.id or check.reading ~= reading or now > check.expiresAt then return end
        awaitingResult[resultKey] = nil
        reader:AgreeOnNumber(map, number)
        if iRC.RecordRelayReceipt then iRC:RecordRelayReceipt("layers", sender, sender, nil, true) end
        iRC.GuildMap:UpdateLocalLayerDisplay()
    end
end

function panel:RegisterPrefix()
    local register = C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix
    if not register then return end
    local ok, result = pcall(register, self.prefix)
    if ok and not iRC:IsSecretValue(result) then
        local results = Enum and Enum.RegisterAddonMessagePrefixResult
        self.registered = result == true or (type(result) == "number"
            and (result == (results and results.Success or 0) or (results and result == results.DuplicatePrefix)))
    end
end
