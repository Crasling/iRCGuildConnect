local _, private = ...
local iRC = private and private.iRC
if not iRC then return end

-- Guild world-map pins and layer discovery
--
-- Positions use guild addon messages. Estimated layer names use the shared
-- server/instance/map reference where sharing is supported. Forever has a
-- separate local reading that never enters the shared registry.

local GuildMap = { positions = {}, pins = {}, pool = {} }
iRC.GuildMap = GuildMap
local foreverReader = iRC.LocalLayerReader
local foreverActions = iRC.LayerPanelActions
local layerPanelAvailable = foreverReader ~= nil or not iRC.LayerDetectionUnavailable

local POSITION_VERSION = "1"
local MAP_LAYER_VERSION = "2"
local LAYER_WIRE_VERSION = tostring(iRC.LayerWireVersion or "8")
local POSITION_LIFETIME = 90
local POSITION_UPDATE_INTERVAL = 5
local POSITION_HEARTBEAT = 20
local DEFAULT_PIN_SIZE = 12
local PIN_OUTLINE_SIZE = 2
local CLUSTER_MINIMUM_DISTANCE = 18
local MAX_CLUSTER_TOOLTIP_MEMBERS = 5
local OPEN_MAP_REFRESH_INTERVAL = 0.05
local LOCAL_LAYER_LIFETIME = 300
local LAYER_TRANSITION_LIFETIME = 15
local LAYER_ID_LIFETIME = 3600
local MAX_LAYER_IDS = 99
local LAYER_VOTE_WINDOW = 5
local LAYER_VOTE_MAJORITY = 3
local LAYER_ASSIGNMENT_WAIT = 1.5
local LAYERSWAP_DEDUP_WINDOW = 2
local LAYERSWAP_BURST_WINDOW = 10
local LAYERSWAP_BURST_LIMIT = 20
local LAYER_PANEL_WIDTH = foreverReader and 142 or 112
local LAYER_PANEL_HEIGHT = 36
local LAYER_PANEL_QUOTA_HEIGHT = 51
local initialized, mapInitialized, mapInitializationArmed, mapInitializationPending, positionSendPending
local mapTicker
local layerPanelTicker, layerStatusRefreshAt
local pinMenu

-- Layer observation and persistent registry --------------------------------
local mapControls
local layerPanel
local groupMemberTooltipHooked
local openMapCallbacksRegistered
local lastSentMapId, lastSentXWire, lastSentYWire, lastPositionSentAt
local positionStatus = { state = "No position update attempted yet." }
local lastSentMapLayerSignature, lastMapLayerSentAt
local positionDeferredDuringCombat
local positionDeferredGeneration = 0
local postCombatPositionSent
local lastDisplayedMapId
local lastOpenMapCanvasScale
local lastOpenMapRefreshAt = 0
local lastGroupedMembers = {}
local localLayer
local pendingLocalLayer
local layerTransitioning = false
local layerTransitionBroadcastPending = false
local layerVotes, layerVotedGuids = {}, {}
local knownLayerIds = {}
local layerSwapZoneIds, importedLayerSwapZones = {}, {}
local layerSwapMessageThrottle = {}
local lastLayerSwapThrottleCleanup = 0
local layerUsers = {}
local guildRosterLookup, guildRosterLookupSource = {}, nil
local lastLayerBroadcastSignature
local lastLayerBroadcastAt = 0
local layerGroup = { members = {}, valid = false }
local layerGroupRefreshPending, layerGroupQueryPending = false, false
local layerGroupUpdateDeferred

local function layerScanBlockedByCombat()
    -- A false result allows scanning; only a missing helper blocks by default.
    if not iRC.IsCombatTrafficBlocked then return true end
    return iRC:IsCombatTrafficBlocked()
end

function GuildMap:GetLayerGroupDistribution()
    return layerGroup.valid and layerGroup.distribution or nil
end

function GuildMap:IsLayerGroupMember(name)
    if not layerGroup.valid or iRC:IsSecretValue(name) or type(name) ~= "string" then return false end
    return layerGroup.members[iRC:NormalizeName(name)] == true
end

local function safeGroupValue(callback, ...)
    if type(callback) ~= "function" then return nil, false end
    local ok, value = pcall(callback, ...)
    if not ok or iRC:IsSecretValue(value) then return nil, false end
    return value, true
end

local function layerGroupUnitName(unit)
    local secretChecker = C_Secrets and C_Secrets.ShouldUnitIdentityBeSecret
    if type(secretChecker) == "function" then
        local secret, readable = safeGroupValue(secretChecker, unit)
        if not readable or secret == true then return nil end
    end
    if iRC:IsForeverClient() and type(UnitName) == "function" then
        local ok, firstName, lastName = pcall(UnitName, unit)
        if not ok or iRC:HasSecretValues(firstName, lastName)
            or type(firstName) ~= "string" or firstName == "" then return nil end
        if type(lastName) == "string" and lastName ~= "" and not firstName:find(" ", 1, true) then
            return firstName .. " " .. lastName
        end
        return firstName
    end
    local name, readable = safeGroupValue(GetUnitName, unit, true)
    return readable and type(name) == "string" and name ~= "" and name or nil
end

function GuildMap:HasLayerSwapInviter(key)
    if safeGroupValue(IsInRaid) ~= false then return false end
    local count = safeGroupValue(GetNumSubgroupMembers)
    if type(count) ~= "number" then return false end
    for index = 1, count do
        local name = layerGroupUnitName("party" .. index)
        if name and iRC:NormalizeName(name) == key then return true end
    end
    return false
end

function GuildMap:RefreshLayerGroup()
    if layerGroupUpdateDeferred then return false end
    -- Membership is read outside combat and cached for receive-side trust.
    -- A deferred roster change invalidates the old cache until it is readable.
    if layerScanBlockedByCombat() then
        layerGroup.valid, layerGroupRefreshPending = false, true
        return false
    end
    local inRaid, raidReadable = safeGroupValue(IsInRaid)
    if type(IsInRaid) == "function" and not raidReadable then
        layerGroup.valid, layerGroupRefreshPending = false, true
        return false
    end
    local count, countReadable = safeGroupValue(inRaid and GetNumGroupMembers or GetNumSubgroupMembers)
    if not countReadable then
        if type(GetNumGroupMembers) == "function" or type(GetNumSubgroupMembers) == "function" then
            layerGroup.valid, layerGroupRefreshPending = false, true
            return false
        end
        count = 0
    end
    if type(count) ~= "number" or count ~= count or count < 0 or count == math.huge then
        layerGroup.valid, layerGroupRefreshPending = false, true
        return false
    end
    count = math.min(inRaid and 40 or 4, math.floor(count))
    local members, keys, units = {}, {}, {}
    if count > 0 then
        for index = 1, count do
            local unit = (inRaid and "raid" or "party") .. index
            local name = layerGroupUnitName(unit)
            local key = name and iRC:NormalizeName(name)
            if not key or key == "" then
                layerGroup.valid, layerGroupRefreshPending = false, true
                return false
            end
            if not members[key] then members[key], keys[#keys + 1] = true, key end
            units[key] = unit
        end
    end
    table.sort(keys)
    local distribution = count > 0 and (inRaid and "RAID" or "PARTY") or nil
    local signature = tostring(distribution) .. ":" .. table.concat(keys, ",")
    local changed = signature ~= layerGroup.signature
    layerGroup = { members = members, units = units, distribution = distribution, signature = signature, valid = true }
    layerGroupRefreshPending = false
    if changed and distribution then layerGroupQueryPending = true end
    return true
end

local function savedLayerUsers()
    iRCCharDB = iRCCharDB or {}
    if type(iRCCharDB.guildMapWorldUsers) ~= "table" then iRCCharDB.guildMapWorldUsers = {} end
    return iRCCharDB.guildMapWorldUsers
end

local function saveLayerUser(senderKey, entry)
    if senderKey == "" or type(entry) ~= "table" then return end
    savedLayerUsers()[senderKey] = {
        name = entry.name,
        zoneUID = entry.zoneUID,
        number = entry.number,
        layerSwapId = entry.layerSwapId,
        serverId = entry.serverId,
        instanceId = entry.instanceId,
        mapId = entry.mapId,
        guildKey = iRC:GetGuildKey(),
        savedAt = time and time() or 0,
    }
end

local function parseWorldLayerGuid(guid)
    if iRC:IsSecretValue(guid) or type(guid) ~= "string" or guid == "" then return nil end
    local unitType, _, serverId, instanceId, zoneUID = strsplit("-", guid)
    -- Player-controlled pets can retain an owner-specific GUID context and are
    -- not reliable evidence of the world instance occupied by the player.
    if unitType ~= "Creature" and unitType ~= "Vehicle" then return nil end
    serverId, instanceId, zoneUID = tonumber(serverId), tonumber(instanceId), tonumber(zoneUID)
    if not serverId or not instanceId or not zoneUID or zoneUID < 0 then return nil end
    return zoneUID, serverId, instanceId, unitType
end

local function safeUnitGuid(unit)
    local secretChecker = C_Secrets and C_Secrets.ShouldUnitIdentityBeSecret
    if type(secretChecker) == "function" then
        local checked, secret = pcall(secretChecker, unit)
        if not checked or iRC:IsSecretValue(secret) or secret == true then return nil end
    end
    if type(UnitGUID) ~= "function" then return nil end
    local ok, guid = pcall(UnitGUID, unit)
    if not ok or iRC:IsSecretValue(guid) then return nil end
    return guid
end

local function zoneMapIdForUnit(unit, requireZone)
    if not C_Map or type(C_Map.GetBestMapForUnit) ~= "function" then return nil end
    if type(unit) ~= "string" or unit == "" then return nil end
    local ok, mapId = pcall(C_Map.GetBestMapForUnit, unit)
    if not ok or iRC:IsSecretValue(mapId) or type(mapId) ~= "number" or mapId <= 0 then return nil end
    local zoneMapType = Enum and Enum.UIMapType and Enum.UIMapType.Zone or 3
    if type(C_Map.GetMapInfo) == "function" then
        for _ = 1, 6 do
            local found, info = pcall(C_Map.GetMapInfo, mapId)
            if not found or iRC:IsSecretValue(info) or type(info) ~= "table"
                or (canaccesstable and not canaccesstable(info)) or iRC:IsSecretValue(info.mapType)
                or type(info.mapType) ~= "number" then break end
            if info.mapType == zoneMapType then return mapId end
            local parentMapId = info.parentMapID
            if info.mapType < zoneMapType or iRC:IsSecretValue(parentMapId)
                or type(parentMapId) ~= "number" or parentMapId <= 0 then break end
            mapId = parentMapId
        end
        if requireZone then return nil end
    end
    return mapId
end

local function currentPlayerMapId()
    return zoneMapIdForUnit("player", foreverReader and foreverReader:UsesSessionRecognition())
end

local function layerComparisonMapId()
    if not foreverActions or layerScanBlockedByCombat() or iRC:IsChatMessagingLocked()
        or safeGroupValue(IsInInstance) ~= false then return nil end
    return currentPlayerMapId()
end

local function visibleLayerPeerName(unit, mapId)
    if safeGroupValue(UnitIsPlayer, unit) ~= true or safeGroupValue(UnitIsVisible, unit) ~= true
        or safeGroupValue(UnitIsUnit, unit, "player") == true
        or safeGroupValue(UnitIsFriend, "player", unit) ~= true then return nil end
    local attackable, attackReadable = safeGroupValue(UnitCanAttack, "player", unit)
    if not attackReadable or attackable then return nil end
    local phase, readable = safeGroupValue(UnitPhaseReason, unit)
    if not readable or phase ~= nil then return nil end
    local unitMap = zoneMapIdForUnit(unit)
    if unitMap and unitMap ~= mapId then return nil end
    return layerGroupUnitName(unit)
end

local function namePlateUnit(plate)
    return plate.namePlateUnitToken
end

local layerPeerUnits = { "mouseover", "target", "softfriend", "focus" }
local function canSeeLayerPeer(sender, mapId)
    local key = iRC:NormalizeName(sender)
    if key == "" then return false end
    for _, unit in ipairs(layerPeerUnits) do
        local name = visibleLayerPeerName(unit, mapId)
        if name and iRC:NormalizeName(name) == key then return true end
    end
    local plates = safeGroupValue(C_NamePlate and C_NamePlate.GetNamePlates)
    if type(plates) ~= "table" then return false end
    for _, plate in ipairs(plates) do
        local unit = safeGroupValue(namePlateUnit, plate)
        local name = unit and visibleLayerPeerName(unit, mapId)
        if name and iRC:NormalizeName(name) == key then return true end
    end
    return false
end

function GuildMap:GetLayerHoverPeer(unit)
    if iRC:GetSettings().showLayerPanel ~= true or safeGroupValue(UnitIsPlayer, unit) ~= true then return nil end
    local mapId = layerComparisonMapId()
    if mapId then return mapId, visibleLayerPeerName(unit, mapId) end
end

function GuildMap:GetLayerComparisonContext(sender, distribution)
    if distribution ~= "WHISPER" and (not layerGroup.valid or not layerGroup.distribution) then return nil end
    local mapId = layerComparisonMapId()
    if not mapId then return nil end
    if distribution == "WHISPER" then
        if iRC:GetSettings().showLayerPanel == true and canSeeLayerPeer(sender, mapId) then
            return mapId, distribution
        end
        return nil
    end
    if safeGroupValue(UnitInPartyShard, "player") ~= true then return nil end
    if sender then
        local key = iRC:NormalizeName(sender)
        local unit = layerGroup.units[key]
        if not unit or safeGroupValue(UnitIsVisible, unit) ~= true
            or safeGroupValue(UnitInPartyShard, unit) ~= true then return nil end
        local name = layerGroupUnitName(unit)
        if not name or iRC:NormalizeName(name) ~= key then return nil end
        local phase, readable = safeGroupValue(UnitPhaseReason, unit)
        if not readable or phase ~= nil then return nil end
        local unitMap = zoneMapIdForUnit(unit)
        if unitMap and unitMap ~= mapId then return nil end
    end
    return mapId, layerGroup.distribution
end

local function unitBelongsToZoneMap(unit, mapId)
    local unitMapId = zoneMapIdForUnit(unit)
    if unitMapId then return unitMapId == mapId end
    if not UnitPosition or not CreateVector2D or not C_Map
        or type(C_Map.GetPlayerMapPosition) ~= "function"
        or type(C_Map.GetWorldPosFromMapPos) ~= "function"
        or type(C_Map.GetMapPosFromWorldPos) ~= "function" then return nil end

    local playerMapOK, playerMapPosition = pcall(C_Map.GetPlayerMapPosition, mapId, "player")
    if not playerMapOK or iRC:IsSecretValue(playerMapPosition) or not playerMapPosition then return nil end
    local worldOK, continentId, playerWorld = pcall(C_Map.GetWorldPosFromMapPos, mapId, playerMapPosition)
    if not worldOK or iRC:HasSecretValues(continentId, playerWorld) or not continentId or not playerWorld then return nil end
    local playerWorldOK, worldX, worldY = pcall(function() return playerWorld:GetXY() end)
    local playerOK, playerA, playerB, _, playerInstance = pcall(UnitPosition, "player")
    local unitOK, unitA, unitB, _, unitInstance = pcall(UnitPosition, unit)
    if not playerWorldOK or not playerOK or not unitOK
        or iRC:HasSecretValues(worldX, worldY, playerA, playerB, playerInstance, unitA, unitB, unitInstance)
        or type(worldX) ~= "number" or type(worldY) ~= "number"
        or type(playerA) ~= "number" or type(playerB) ~= "number"
        or type(unitA) ~= "number" or type(unitB) ~= "number"
        or type(playerInstance) ~= "number" or type(unitInstance) ~= "number"
        or playerInstance ~= unitInstance then return nil end

    -- UnitPosition's axes vary between client branches. Match them against
    -- the player's known world-map position before converting the NPC.
    local directError = math.abs(playerA - worldX) + math.abs(playerB - worldY)
    local swappedError = math.abs(playerB - worldX) + math.abs(playerA - worldY)
    local npcWorld = directError <= swappedError and CreateVector2D(unitA, unitB)
        or CreateVector2D(unitB, unitA)
    local convertedOK, _, npcMapPosition = pcall(C_Map.GetMapPosFromWorldPos, continentId, npcWorld, mapId)
    if not convertedOK or iRC:IsSecretValue(npcMapPosition) or not npcMapPosition then return nil end
    local positionOK, x, y = pcall(function() return npcMapPosition:GetXY() end)
    if not positionOK or iRC:HasSecretValues(x, y) or type(x) ~= "number" or type(y) ~= "number" then return nil end
    return x >= 0 and x <= 1 and y >= 0 and y <= 1
end

local function getLayerSwapId(serverId, zoneUID)
    serverId, zoneUID = tonumber(serverId), tonumber(zoneUID)
    if not serverId or not zoneUID then return nil end
    return tostring(math.floor(serverId)) .. "-" .. tostring(math.floor(zoneUID))
end

function GuildMap:GetLayerSwapIdentity()
    local layer = self:GetLocalLayer()
    if not layer then return nil end
    return getLayerSwapId(layer.serverId, layer.zoneUID), layer.number
end

local function registryNow()
    return time and time() or (GetTime and GetTime() or 0)
end

local function pruneLayerIds(ids)
    local now = registryNow()
    for zoneUID, seenAt in pairs(ids or {}) do
        if type(seenAt) ~= "number" or now - seenAt > LAYER_ID_LIFETIME then ids[zoneUID] = nil end
    end
end

local function rememberLayerId(ids, zoneUID, seenAt)
    pruneLayerIds(ids)
    local existed = ids[zoneUID] ~= nil
    if not existed then
        local count, oldestId, oldestSeenAt = 0, nil, math.huge
        for knownId, knownSeenAt in pairs(ids) do
            count = count + 1
            if knownSeenAt < oldestSeenAt then oldestId, oldestSeenAt = knownId, knownSeenAt end
        end
        if count >= MAX_LAYER_IDS and oldestId then ids[oldestId] = nil end
    end
    seenAt = tonumber(seenAt) or registryNow()
    if not ids[zoneUID] or seenAt > ids[zoneUID] then ids[zoneUID] = seenAt end
    return not existed
end

local function layerScope(serverId, _, mapId)
    -- These are local diagnostic sightings, separate from the shared numbers.
    return tostring(serverId or 0) .. ":" .. tostring(mapId or 0)
end

local function getAssignedLayerNumber(_, serverId, instanceId, mapId)
    local registry = iRC.LayerRegistry
    local identity = registry and registry:MakeKey(serverId, instanceId, mapId)
    return identity and registry:GetNumber(identity, serverId, mapId) or nil
end

local function claimLayerNumber(_, serverId, instanceId, mapId, preferredNumber, owner)
    if not iRC.LayerRegistry then return nil end
    local identity = iRC.LayerRegistry:MakeKey(serverId, instanceId, mapId)
    local row = iRC.LayerRegistry:Claim(identity, serverId, mapId, preferredNumber, owner)
    if GuildMap.OnLayerRegistryMerged then GuildMap:OnLayerRegistryMerged(serverId, mapId, false) end
    return row and row.number or getAssignedLayerNumber(nil, serverId, instanceId, mapId)
end

local function normalizeLayerUsers(_, serverId, instanceId, mapId, number)
    local changed = false
    for senderKey, entry in pairs(layerUsers) do
        if entry.instanceId == instanceId and entry.serverId == serverId
            and entry.mapId == mapId
            and entry.number ~= number then
            entry.number = number
            saveLayerUser(senderKey, entry)
            changed = true
        end
    end
    return changed
end

local function getLayerNumber(zoneUID, serverId, instanceId, mapId)
    return getAssignedLayerNumber(zoneUID, serverId, instanceId, mapId)
end

function GuildMap:GetAssignedLayerNumber(zoneUID, serverId, instanceId, mapId)
    return getAssignedLayerNumber(zoneUID, serverId, instanceId, mapId)
end

function GuildMap:IsLayerLookupCurrent(request)
    local layer = pendingLocalLayer or localLayer
    return layer ~= nil and layer.serverId == request.serverId and layer.mapId == request.mapId
        and iRC.LayerRegistry:MakeKey(layer.serverId, layer.instanceId, layer.mapId) == request.identityKey
end

function GuildMap:OnLayerRegistryMerged(serverId, mapId, confirmed)
    -- One shared book drives the player's panel and all peer aliases. A
    -- collision repair can renumber several raw IDs, so refresh the scope.
    local changed = false
    local function shared(entry)
        local identity = iRC.LayerRegistry:MakeKey(entry.serverId, entry.instanceId, entry.mapId)
        return identity ~= nil and confirmed ~= false and (type(confirmed) ~= "table" or confirmed[identity] == true)
    end
    for senderKey, entry in pairs(layerUsers) do
        if entry.mapId == mapId then
            local number = getAssignedLayerNumber(entry.zoneUID, entry.serverId, entry.instanceId, mapId)
            if number and number ~= entry.number then
                entry.number, changed = number, true
                saveLayerUser(senderKey, entry)
            end
            if number and shared(entry) and entry.provisional then
                entry.provisional, changed = false, true
            end
        end
    end
    if localLayer and localLayer.mapId == mapId then
        local number = getAssignedLayerNumber(localLayer.zoneUID, localLayer.serverId, localLayer.instanceId, mapId)
        if number and number ~= localLayer.number then
            iRC:DebugMsg("Layer registry updated " .. tostring(localLayer.layerSwapId) .. ": Layer "
                .. tostring(localLayer.number) .. " -> " .. tostring(number) .. ".", 3)
            localLayer.number, changed = number, true
        end
        if number and shared(localLayer) then
            if localLayer.provisional then changed = true end
            localLayer.provisional = false
        end
    end
    if pendingLocalLayer and shared(pendingLocalLayer) and pendingLocalLayer.mapId == mapId
        and getAssignedLayerNumber(pendingLocalLayer.zoneUID, pendingLocalLayer.serverId, pendingLocalLayer.instanceId, mapId) then
        pendingLocalLayer.registryConfirmed = true
    end
    if changed then
        self:UpdateLocalLayerDisplay()
        self:UpdatePins(true)
    end
    return changed
end

local function layerSwapZoneKey(mapId, serverId)
    mapId, serverId = tonumber(mapId), tonumber(serverId)
    if not mapId or mapId <= 0 or not serverId or serverId <= 0 then return nil end
    return tostring(math.floor(mapId)) .. ":" .. tostring(math.floor(serverId))
end

local function rememberLayerSwapZoneId(mapId, serverId, zoneUID, seenAt)
    local key = layerSwapZoneKey(mapId, serverId)
    zoneUID = tonumber(zoneUID)
    if not key or not zoneUID or zoneUID <= 0 then return false end
    local ids = layerSwapZoneIds[key]
    if not ids then ids = {}; layerSwapZoneIds[key] = ids end
    return rememberLayerId(ids, zoneUID, seenAt)
end

local function mergeLayerSwapZoneIds(mapId, serverId, instanceId)
    local source = layerSwapZoneIds[layerSwapZoneKey(mapId, serverId) or ""]
    if not source then return false end
    pruneLayerIds(source)
    local scope = layerScope(serverId, instanceId, mapId)
    local destination = knownLayerIds[scope]
    if not destination then destination = {}; knownLayerIds[scope] = destination end
    pruneLayerIds(destination)
    local changed = false
    for zoneUID, seenAt in pairs(source) do
        if not destination[zoneUID] then changed = true end
        rememberLayerId(destination, zoneUID, seenAt)
    end
    return changed
end

local function importLayerSwapZoneData(mapId)
    local zoneName = GetRealZoneText and GetRealZoneText()
    if type(zoneName) ~= "string" or zoneName == "" then return false end
    local importKey = tostring(mapId or 0) .. ":" .. zoneName
    local now = registryNow()
    if importedLayerSwapZones[importKey] and now - importedLayerSwapZones[importKey] < 60 then return false end
    local db = _G and _G.LayerSwapDB
    local layers = type(db) == "table" and db.layers
    if type(layers) ~= "table" then return false end
    importedLayerSwapZones[importKey] = now
    local changed = false
    for routeId, entry in pairs(layers) do
        local lastSeen = type(entry) == "table" and tonumber(entry.last)
        if lastSeen and (now == 0 or now - lastSeen <= 3600) and entry.zone == zoneName then
            local serverId, zoneUID = tostring(routeId):match("^(%d+)%-(%d+)$")
            if rememberLayerSwapZoneId(mapId, tonumber(serverId), tonumber(zoneUID), lastSeen) then changed = true end
        end
    end
    return changed
end

function GuildMap:GetLayerRegistryWire(serverId, instanceId, mapId)
    local wire = {}
    local rows = iRC.LayerRegistry and iRC.LayerRegistry:Export(serverId, mapId) or {}
    for index, row in ipairs(rows) do wire[index] = row.identityKey end
    return table.concat(wire, ",")
end

function GuildMap:BroadcastLocalLayer(force)
    local layer = self:GetLocalLayer()
    if not layer or not iRC.RaceGrid or not iRC.RaceGrid.BroadcastLayerState then return false end
    if layerScanBlockedByCombat()
        or (iRC.IsChatMessagingLocked and iRC:IsChatMessagingLocked()) then return false end
    local registry = self:GetLayerRegistryWire(layer.serverId, layer.instanceId, layer.mapId)
    local signature = tostring(layer.identityKey) .. ":" .. tostring(layer.number) .. ":" .. registry
    local now = GetTime and GetTime() or 0
    if not force and signature == lastLayerBroadcastSignature
        and now - lastLayerBroadcastAt < 60 then return false end
    layer.registryWire = registry
    if not iRC.RaceGrid:BroadcastLayerState(layer) then return false end
    lastLayerBroadcastSignature = signature
    lastLayerBroadcastAt = now
    return true
end

local function queryNewLayerGroup()
    if not layerGroupQueryPending or layerScanBlockedByCombat()
        or not GuildMap:GetLayerGroupDistribution() then return false end
    local layer = GuildMap:GetLocalLayer()
    if not layer or not iRC.RaceGrid or not iRC.RaceGrid.RequestLayerAssignment then return false end
    -- A membership change is one opportunity to compare the existing books.
    -- Incoming replies update the cache; they never schedule another query.
    layerGroupQueryPending = false
    return iRC.RaceGrid:RequestLayerAssignment(layer)
end

-- Movable current-layer panel ----------------------------------------------

local function saveLayerPanelPosition()
    if not layerPanel then return end
    local point, _, relativePoint, x, y = layerPanel:GetPoint(1)
    local settings = iRC:GetSettings()
    settings.layerPanelPoint = point or "TOP"
    settings.layerPanelRelativePoint = relativePoint or point or "TOP"
    settings.layerPanelX = math.floor((tonumber(x) or 0) + 0.5)
    settings.layerPanelY = math.floor((tonumber(y) or -90) + 0.5)
end

local function localLayerPresentation(mapID)
    local phase, number, changedUntil = foreverReader:GetStatus(mapID, GetTime())
    if foreverReader:UsesSessionRecognition() and number then
        local reading = foreverReader:GetReading(mapID)
        local label = phase == "returned" and "LAYER_LOCAL_RETURNED"
            or phase == "new" and "LAYER_LOCAL_NEW_VISIT"
            or reading and reading.provisional and not reading.peerConfirmed and "LAYER_LOCAL_PROVISIONAL"
            or "LAYER_LOCAL_LABEL"
        return iRC:Text(label, number), phase, changedUntil
    end
    if foreverReader:UsesSessionRecognition() then
        return iRC:Text(phase == "transfer" and "LAYER_LOCAL_CHANGED" or "LAYER_LOCAL_UNVERIFIED"), phase, changedUntil
    end
    local label = phase == "current" and "LAYER_LOCAL_CURRENT"
        or phase == "new" and "LAYER_LOCAL_CHANGED" or "LAYER_LOCAL_DETECTING"
    return iRC:Text(label), phase, changedUntil
end

local function initializeLayerPanel()
    if layerPanel then return end
    local settings = iRC:GetSettings()
    layerPanel = CreateFrame("Frame", "iRCLocalLayerPanel", UIParent, "BackdropTemplate")
    layerPanel:SetSize(LAYER_PANEL_WIDTH, LAYER_PANEL_HEIGHT)
    layerPanel:SetScale(1)
    layerPanel:SetFrameStrata("MEDIUM")
    layerPanel:SetFrameLevel(60)
    layerPanel:SetClampedToScreen(true)
    layerPanel:SetMovable(true)
    layerPanel:EnableMouse(true)
    layerPanel:RegisterForDrag("LeftButton")
    local colors = iRC.PanelColors
    iRC:StylePanelSurface(layerPanel, colors.window, colors.edge)
    layerPanel:SetBackdropColor(colors.window[1], colors.window[2], colors.window[3], 0.88)
    layerPanel.value = layerPanel:CreateFontString(nil, "OVERLAY",
        foreverReader and "GameFontNormalSmall" or "GameFontNormalLarge")
    layerPanel.value:SetJustifyH("CENTER")
    layerPanel.value:SetJustifyV("MIDDLE")
    layerPanel.value:SetWordWrap(false)
    layerPanel.value:SetText(foreverReader and iRC:Text("LAYER_LOCAL_DETECTING") or "Layer --")
    layerPanel.value:SetTextColor(0.72, 0.72, 0.72)
    layerPanel.value:SetShadowColor(0, 0, 0, 0.9)
    if foreverActions then
        layerPanel.swapQuota = layerPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        layerPanel.swapQuota:SetJustifyH("CENTER")
        layerPanel.swapQuota:SetJustifyV("MIDDLE")
        layerPanel.swapQuota:SetWordWrap(false)
        layerPanel.swapQuota:SetShadowColor(0, 0, 0, 0.9)
        layerPanel.swapQuota:SetShown(false)
    end
    local valueFont = GameFontNormalLarge and GameFontNormalLarge:GetFont()
    local fontSize = foreverReader and 14 or 18

    local resize
    local function applyPanelScale(scale)
        scale = math.max(0.75, math.min(2.5, tonumber(scale) or 1))
        layerPanel.displayScale = scale
        local showQuota = layerPanel.swapQuotaVisible
        local height = showQuota and LAYER_PANEL_QUOTA_HEIGHT or LAYER_PANEL_HEIGHT
        layerPanel:SetSize(LAYER_PANEL_WIDTH * scale, height * scale)
        layerPanel.value:ClearAllPoints()
        if showQuota then
            layerPanel.value:SetPoint("TOP", layerPanel, "TOP", 0, -4 * scale)
        else
            layerPanel.value:SetPoint("CENTER", layerPanel, "CENTER", 0, 0)
        end
        layerPanel.value:SetSize((LAYER_PANEL_WIDTH - 20) * scale, 26 * scale)
        layerPanel.value:SetShadowOffset(scale, -scale)
        if valueFont then layerPanel.value:SetFont(valueFont, fontSize * scale, "") end
        if layerPanel.swapQuota then
            local quota = layerPanel.swapQuota
            quota:ClearAllPoints()
            quota:SetPoint("BOTTOM", layerPanel, "BOTTOM", 0, 5 * scale)
            quota:SetSize((LAYER_PANEL_WIDTH - 20) * scale, 15 * scale)
            quota:SetShadowOffset(scale, -scale)
            if valueFont then quota:SetFont(valueFont, 11 * scale, "") end
        end
        if resize then
            resize:SetSize(12 * scale, 12 * scale)
            resize:ClearAllPoints()
            resize:SetPoint("BOTTOMRIGHT", layerPanel, "BOTTOMRIGHT", -2 * scale, 2 * scale)
        end
    end

    resize = CreateFrame("Button", nil, layerPanel)
    resize:SetSize(18, 18)
    resize:SetPoint("BOTTOMRIGHT", layerPanel, "BOTTOMRIGHT", -2, 2)
    resize:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    resize:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    resize:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    resize:SetScript("OnMouseDown", function(self, button)
        if button ~= "LeftButton" or settings.layerPanelLocked == true then return end
        -- Resizing around TOPLEFT keeps the opposite corner stationary. The
        -- frame itself stays at scale 1 so WoW cannot scale its anchor offsets.
        local left, top = layerPanel:GetLeft(), layerPanel:GetTop()
        if left and top then
            layerPanel:ClearAllPoints()
            layerPanel:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
        end
        local x, y = GetCursorPosition()
        self.dragging, self.startX, self.startY = true, x, y
        self.startScale = layerPanel.displayScale or 1
        self.startHeight = layerPanel.swapQuotaVisible and LAYER_PANEL_QUOTA_HEIGHT or LAYER_PANEL_HEIGHT
    end)
    resize:SetScript("OnUpdate", function(self)
        if not self.dragging then return end
        local x, y = GetCursorPosition()
        local parentScale = UIParent:GetEffectiveScale() or 1
        local deltaX = (x - self.startX) / parentScale
        local deltaY = (self.startY - y) / parentScale
        local height = self.startHeight or LAYER_PANEL_HEIGHT
        local scaleDelta = (deltaX * LAYER_PANEL_WIDTH + deltaY * height)
            / (LAYER_PANEL_WIDTH * LAYER_PANEL_WIDTH + height * height)
        applyPanelScale(self.startScale + scaleDelta)
    end)
    resize:SetScript("OnMouseUp", function(self)
        if not self.dragging then return end
        self.dragging = nil
        settings.layerPanelScale = math.floor((layerPanel.displayScale or 1) * 20 + 0.5) / 20
        applyPanelScale(settings.layerPanelScale)
        saveLayerPanelPosition()
    end)
    applyPanelScale(settings.layerPanelScale)
    layerPanel.resizeHandle = resize
    local function updateLockState()
        local locked = settings.layerPanelLocked == true
        resize:SetShown(not locked)
        if locked then resize.dragging = nil end
    end
    layerPanel:SetScript("OnDragStart", function(self)
        if settings.layerPanelLocked ~= true then
            self.layerDragged = true
            self:StartMoving()
        end
    end)
    layerPanel:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        saveLayerPanelPosition()
    end)
    local function addTooltipSection(tooltip, key)
        tooltip:AddLine(" ")
        tooltip:AddLine(iRC:Text(key), 1, 0.82, 0.35)
    end
    local function showLayerTooltip(self)
        self:SetBackdropBorderColor(0.9, 0.65, 0.25, 1)
        local tooltip = GameTooltip
        if not tooltip then return end
        tooltip:SetOwner(self, "ANCHOR_BOTTOM")
        local swapCooldown
        if foreverReader then
            local mapID = currentPlayerMapId()
            local label, phase = localLayerPresentation(mapID)
            tooltip:SetText(label)
            if phase == "unverified" then
                tooltip:AddLine(iRC:Text("LAYER_LOCAL_UNVERIFIED_DESC"), 0.78, 0.78, 0.78, true)
            elseif phase == "waiting" then
                tooltip:AddLine(iRC:Text("LAYER_LOCAL_WAITING_DESC"), 0.78, 0.78, 0.78, true)
            elseif phase == "transfer" then
                tooltip:AddLine(iRC:Text("LAYER_LOCAL_TRANSFER_DESC"), 0.78, 0.78, 0.78, true)
            else
                local reading = foreverReader:GetReading(mapID)
                local description = reading and reading.peerConfirmed and "LAYER_LOCAL_MATCHED_DESC" or "LAYER_LOCAL_READING_DESC"
                tooltip:AddLine(iRC:Text(description), 0.78, 0.78, 0.78, true)
                if reading and foreverReader:UsesSessionRecognition() then
                    if reading.returned then
                        local away = math.floor(reading.returnedAfter or 0)
                        tooltip:AddLine(iRC:Text("LAYER_LOCAL_RETURNED_DESC", math.floor(away / 60), away % 60), 0.48, 0.90, 0.54, true)
                    elseif reading.provisional then
                        tooltip:AddLine(iRC:Text("LAYER_LOCAL_PROVISIONAL_DESC"), 0.78, 0.78, 0.78, true)
                    end
                    tooltip:AddLine(iRC:Text("LAYER_LOCAL_NPC_COUNT", #(reading.entry.guidOrder or {})), 0.78, 0.78, 0.78)
                end
                if reading and reading.entry.references and next(reading.entry.references) then
                    local references = {}
                    for reference in pairs(reading.entry.references) do references[#references + 1] = reference end
                    table.sort(references)
                    addTooltipSection(tooltip, "LAYER_WORLD_DATA_HEADER")
                    tooltip:AddLine(table.concat(references, ", "), 1, 1, 1, true)
                    tooltip:AddLine(iRC:Text("LAYER_WORLD_COMPARE_COMMAND"), 0.78, 0.78, 0.78, true)
                end
            end
            if foreverActions then
                addTooltipSection(tooltip, "LAYER_SWAP_TOOLTIP_HEADER")
                if self.swapRemaining ~= nil then
                    tooltip:AddLine(iRC:Text("LAYER_SWAP_QUOTA", self.swapRemaining, self.swapMaximum), 1, 1, 1)
                    if self.swapResetSeconds and self.swapRemaining > 0 then
                        tooltip:AddLine(iRC:Text("LAYER_SWAP_QUOTA_RESET",
                            math.floor(self.swapResetSeconds / 60), self.swapResetSeconds % 60), 1, 0.82, 0.35)
                    end
                    tooltip:AddLine(iRC:Text("LAYER_SWAP_QUOTA_SOURCE"), 0.78, 0.78, 0.78, true)
                end
                local compatible
                compatible, swapCooldown = foreverActions:GetSwapAvailability(mapID)
                if swapCooldown then
                    tooltip:AddLine(swapCooldown, 1, 0.82, 0.35, true)
                elseif compatible then
                    tooltip:AddLine(iRC:Text("LAYER_SWAP_CLICK"), 1, 1, 1, true)
                    tooltip:AddLine(iRC:Text("LAYER_SWAP_AUTOMATION_DESC"), 0.78, 0.78, 0.78, true)
                else
                    tooltip:AddLine(iRC:Text("LAYER_SWAP_REQUIRES_ADDON"), 0.78, 0.78, 0.78, true)
                end
                addTooltipSection(tooltip, "LAYER_LOCAL_COMPARE_HEADER")
                tooltip:AddLine(iRC:Text("LAYER_LOCAL_COMPARE_DESC"), 1, 1, 1, true)
                tooltip:AddLine(iRC:Text("LAYER_LOCAL_COMPARE_GROUP"), 0.78, 0.78, 0.78, true)
            end
        else
            local layer = GuildMap:GetLocalLayer()
            tooltip:SetText(layer and ("Estimated Layer %d"):format(layer.number) or "Estimated Zone Layer")
            if layer then
                tooltip:AddLine(layer.provisional and "Local estimate. Waiting for confirmation."
                    or "Estimated from shared world data.", 0.78, 0.78, 0.78, true)
                addTooltipSection(tooltip, "LAYER_WORLD_DATA_HEADER")
                tooltip:AddLine("World reference: " .. tostring(layer.identityKey), 1, 1, 1)
                tooltip:AddLine("Separate layers can share this reference.", 0.78, 0.78, 0.78, true)
                local rows = iRC.LayerRegistry and iRC.LayerRegistry:Export(layer.serverId, layer.mapId) or {}
                if #rows > 0 then
                    tooltip:AddLine("World references observed in this zone: " .. #rows, 0.78, 0.78, 0.78)
                end
            elseif pendingLocalLayer then
                tooltip:AddLine(pendingLocalLayer.waitingForCombat and "Layer detection resumes after combat."
                    or pendingLocalLayer.waitingForChannel and "Waiting for layer sharing."
                    or "Checking this zone's layer number with other iRC players.", 0.78, 0.78, 0.78, true)
            else
                tooltip:AddLine(layerTransitioning and iRC:Text("LAYER_LOCAL_TRANSFER_DESC")
                    or iRC:Text("LAYER_LOCAL_WAITING_DESC"), 0.78, 0.78, 0.78, true)
            end
        end

        addTooltipSection(tooltip, "LAYER_PANEL_CONTROLS_HEADER")
        local locked = settings.layerPanelLocked == true
        tooltip:AddLine(iRC:Text(locked and "LAYER_PANEL_UNLOCK" or "LAYER_PANEL_LOCK"), 1, 1, 1, true)
        if not locked then
            tooltip:AddLine(iRC:Text("LAYER_PANEL_MOVE_RESIZE"), 1, 1, 1, true)
        end
        tooltip:AddLine(iRC:Text("LAYER_PANEL_VISIBILITY"), 0.78, 0.78, 0.78, true)
        tooltip:Show()
    end
    local quotaTicker
    local function stopQuotaTicker()
        if quotaTicker then quotaTicker:Cancel(); quotaTicker = nil end
    end
    local function updateQuota(self, mapID)
        local remaining, seconds, maximum = foreverActions:GetSwapQuota(mapID)
        local visible = remaining ~= nil
        local changed = remaining ~= self.swapRemaining or seconds ~= self.swapResetSeconds or maximum ~= self.swapMaximum
        self.swapRemaining, self.swapResetSeconds, self.swapMaximum = remaining, seconds, maximum
        if visible ~= self.swapQuotaVisible then
            self.swapQuotaVisible = visible
            self.swapQuota:SetShown(visible)
            applyPanelScale(self.displayScale)
        end
        if visible and changed then
            local label = seconds and iRC:Text("LAYER_SWAP_QUOTA_TIMER", remaining, maximum, math.floor(seconds / 60), seconds % 60)
                or iRC:Text("LAYER_SWAP_QUOTA", remaining, maximum)
            self.swapQuota:SetText(label)
            if remaining == 0 then self.swapQuota:SetTextColor(1, 0.35, 0.3)
            elseif remaining <= 3 then self.swapQuota:SetTextColor(1, 0.72, 0.28)
            else self.swapQuota:SetTextColor(0.88, 0.85, 0.77) end
        end
        return changed
    end
    if foreverActions then
        function layerPanel:RefreshSwapQuota(visible, mapID)
            if not visible then stopQuotaTicker(); return end
            updateQuota(self, mapID or currentPlayerMapId())
            if not self.swapMaximum then stopQuotaTicker(); return end
            if not quotaTicker and C_Timer and C_Timer.NewTicker then
                quotaTicker = C_Timer.NewTicker(1, function()
                    if not self:IsShown() then stopQuotaTicker(); return end
                    local changed = updateQuota(self, currentPlayerMapId())
                    if changed and GameTooltip and GameTooltip.IsOwned and GameTooltip:IsOwned(self) then
                        showLayerTooltip(self)
                    end
                    if not self.swapMaximum then stopQuotaTicker() end
                end)
            end
        end
        layerPanel:SetScript("OnShow", function(self) self:RefreshSwapQuota(true) end)
        layerPanel:SetScript("OnHide", stopQuotaTicker)
    end
    layerPanel.RefreshLayerTooltip = showLayerTooltip
    layerPanel:SetScript("OnEnter", function(self)
        if foreverActions then foreverActions:Compare() end
        if self.RefreshSwapQuota then self:RefreshSwapQuota(true) end
        showLayerTooltip(self)
    end)
    layerPanel:SetScript("OnLeave", function(self)
        self:SetBackdropBorderColor(unpack(colors.edge))
        if GameTooltip then GameTooltip:Hide() end
    end)
    layerPanel:SetScript("OnMouseDown", function(self, button)
        if button == "LeftButton" then self.layerLeftPressed, self.layerDragged = true, false end
    end)
    layerPanel:SetScript("OnMouseUp", function(self, button)
        if button == "RightButton" then
            settings.layerPanelLocked = settings.layerPanelLocked ~= true
            updateLockState()
            iRC:Print(settings.layerPanelLocked and "Layer panel locked." or "Layer panel unlocked.")
            if GameTooltip then GameTooltip:Hide() end
        elseif button == "LeftButton" then
            local clicked = self.layerLeftPressed and not self.layerDragged
            self.layerLeftPressed = nil
            if foreverActions and clicked and (not self.IsMouseOver or self:IsMouseOver()) then
                foreverActions:RequestSwap(currentPlayerMapId())
            end
        end
    end)
    updateLockState()
    layerPanel:ClearAllPoints()
    layerPanel:SetPoint(settings.layerPanelPoint or "TOP", UIParent,
        settings.layerPanelRelativePoint or settings.layerPanelPoint or "TOP",
        tonumber(settings.layerPanelX) or 0, tonumber(settings.layerPanelY) or -90)
end

function GuildMap:GetLocalLayer()
    if iRC.LayerDetectionUnavailable or not localLayer then return nil end
    local now = GetTime and GetTime() or 0
    if now - (localLayer.seenAt or 0) > LOCAL_LAYER_LIFETIME then
        localLayer = nil
        layerVotes, layerVotedGuids = {}, {}
        return nil
    end
    local mapId = currentPlayerMapId()
    if mapId and localLayer.mapId ~= mapId then return nil end
    -- Expiring another claim can renumber this reference without a new NPC.
    localLayer.number = getAssignedLayerNumber(nil, localLayer.serverId, localLayer.instanceId, localLayer.mapId) or localLayer.number
    return localLayer
end

function GuildMap:PrintWorldReferences()
    local mapID = currentPlayerMapId()
    local rows = foreverReader and mapID and foreverReader:GetLayerReferenceRows(mapID, GetTime())
    if not rows or #rows == 0 then
        iRC:Print(iRC:Text("LAYER_WORLD_NO_REFERENCES"))
        return
    end
    iRC:Print(iRC:Text("LAYER_WORLD_REFERENCES_ZONE"))
    for _, row in ipairs(rows) do
        local references = {}
        for _, reference in ipairs(row.references) do
            local text = reference.world
            if #reference.layerSwapIds > 0 then
                text = iRC:Text("LAYER_WORLD_REFERENCE_WITH_SWAP", text, table.concat(reference.layerSwapIds, ", "))
            end
            references[#references + 1] = text
        end
        local description = #references > 0 and table.concat(references, ", ") or iRC:Text("LAYER_WORLD_NO_NPC_OBSERVATIONS")
        local line = iRC:Text("LAYER_WORLD_REFERENCE_LINE", row.number, description)
        if row.npcCount then line = line .. iRC:Text("LAYER_WORLD_NPC_COUNT", row.npcCount) end
        local matches = {}
        for _, other in ipairs(rows) do
            if row.matches[other.number] then
                matches[#matches + 1] = iRC:Text("LAYER_LOCAL_LABEL", other.number)
            end
        end
        if #matches > 0 then line = line .. iRC:Text("LAYER_WORLD_POSSIBLE_MATCH", table.concat(matches, ", ")) end
        iRC:Print(line)
    end
    iRC:Print(iRC:Text("LAYER_WORLD_REFERENCE_LIMIT"))
end

local function shouldShowLayerPanel()
    if iRC:GetSettings().showLayerPanel ~= true then return false end
    local insideInstance, readable = safeGroupValue(IsInInstance)
    return not IsInInstance or (readable and insideInstance ~= true)
end

function GuildMap:UpdateLocalLayerDisplay()
    if not layerPanelAvailable then return end
    if foreverReader then
        local visible = shouldShowLayerPanel()
        local value, phase, changedUntil, mapID
        if visible then
            mapID = currentPlayerMapId()
            local travelling = foreverReader:UsesSessionRecognition() and safeGroupValue(UnitOnTaxi, "player") == true
            if foreverReader:UsesSessionRecognition() and mapID and not travelling then
                foreverReader:Reset(mapID, GetTime(), "zone")
            end
            value, phase, changedUntil = localLayerPresentation(not travelling and mapID or nil)
        end
        if changedUntil ~= layerStatusRefreshAt then
            layerStatusRefreshAt = changedUntil
            if changedUntil and C_Timer and C_Timer.After then
                C_Timer.After(math.max(0, changedUntil - GetTime()), function()
                    if layerStatusRefreshAt ~= changedUntil then return end
                    layerStatusRefreshAt = nil
                    self:UpdateLocalLayerDisplay()
                end)
            end
        end
        for _, text in pairs({ mapControls and mapControls.layerLabel, layerPanel and layerPanel.value }) do
            if visible then
                text:SetText(value)
                if phase == "waiting" or phase == "transfer" or phase == "unverified" then text:SetTextColor(0.72, 0.72, 0.72)
                else text:SetTextColor(1, 0.82, 0.35) end
            end
        end
        if mapControls and mapControls.layerLabel then mapControls.layerLabel:SetShown(visible) end
        if layerPanel then
            layerPanel:SetShown(visible)
            if layerPanel.RefreshSwapQuota then layerPanel:RefreshSwapQuota(visible, mapID) end
            if visible and GameTooltip and GameTooltip.IsOwned and GameTooltip:IsOwned(layerPanel) then
                layerPanel:RefreshLayerTooltip()
            end
        end
        return
    end
    local layer = self:GetLocalLayer()
    if mapControls and mapControls.layerLabel then
        mapControls.layerLabel:SetShown(shouldShowLayerPanel())
        if layer then
            mapControls.layerLabel:SetText("Estimated zone layer: " .. tostring(layer.number))
            mapControls.layerLabel:SetTextColor(1, 0.82, 0.35, 1)
        elseif pendingLocalLayer then
            mapControls.layerLabel:SetText(pendingLocalLayer.waitingForCombat
                and "Current zone layer: paused during combat"
                or (pendingLocalLayer.waitingForChannel
                    and "Current zone layer: waiting for sharing..."
                    or "Current zone layer: checking other clients..."))
            mapControls.layerLabel:SetTextColor(1, 0.82, 0.35, 1)
        elseif layerTransitioning then
            mapControls.layerLabel:SetText("Current zone layer: transitioning...")
            mapControls.layerLabel:SetTextColor(1, 0.82, 0.35, 1)
        else
            mapControls.layerLabel:SetText("Current zone layer: waiting for nearby NPCs")
            mapControls.layerLabel:SetTextColor(0.72, 0.72, 0.72, 1)
        end
    end
    if layerPanel then
        local waiting = pendingLocalLayer or layerTransitioning
        layerPanel.value:SetText("Layer " .. (layer and tostring(layer.number) or (waiting and "..." or "--")))
        if layer or waiting then
            layerPanel.value:SetTextColor(1, 0.82, 0.35)
        else
            layerPanel.value:SetTextColor(0.72, 0.72, 0.72)
        end
        layerPanel:SetShown(shouldShowLayerPanel())
    end
end

-- Layer-number agreement ----------------------------------------------------

-- A candidate is assigned only after local evidence and the short shared
-- lookup complete. Tokens make callbacks from an older scan harmless.
local function finalizeLocalLayerAssignment(token)
    local candidate = pendingLocalLayer
    if not candidate or candidate.token ~= token then return false end
    if layerScanBlockedByCombat() then
        candidate.waitingForCombat = true
        GuildMap:UpdateLocalLayerDisplay()
        return false
    end
    local now = GetTime and GetTime() or 0
    if candidate.assignmentReadyAt and now < candidate.assignmentReadyAt then
        if C_Timer and C_Timer.After then
            C_Timer.After(candidate.assignmentReadyAt - now, function() finalizeLocalLayerAssignment(token) end)
        end
        return false
    end
    if currentPlayerMapId() ~= candidate.mapId then return false end
    local number = getAssignedLayerNumber(candidate.zoneUID, candidate.serverId, candidate.instanceId, candidate.mapId)
    if not number then
        local owner, readable = safeGroupValue(iRC.GetPlayerName, iRC)
        if not readable or type(owner) ~= "string" or owner == "" then return false end
        number = claimLayerNumber(candidate.zoneUID, candidate.serverId, candidate.instanceId, candidate.mapId, nil, iRC:NormalizeName(owner))
    end
    if not number then
        if iRC.GetGuildDirectoryScope and not iRC:GetGuildDirectoryScope() and C_Timer and C_Timer.After then
            C_Timer.After(1, function() finalizeLocalLayerAssignment(token) end)
        end
        return false
    end
    pendingLocalLayer = nil
    normalizeLayerUsers(candidate.zoneUID, candidate.serverId, candidate.instanceId, candidate.mapId, number)
    localLayer = {
        zoneUID = candidate.zoneUID,
        identityKey = candidate.identityKey,
        layerSwapId = candidate.layerSwapId,
        number = number,
        serverId = candidate.serverId,
        instanceId = candidate.instanceId,
        unitType = candidate.unitType,
        mapId = candidate.mapId,
        source = candidate.source,
        seenAt = candidate.seenAt,
        provisional = not candidate.registryConfirmed,
    }
    iRC:DebugMsg("Local layer assigned after registry lookup: route=" .. tostring(candidate.layerSwapId)
        .. ", world=" .. tostring(candidate.identityKey)
        .. ", layer=" .. tostring(number) .. ", registry confirmed=" .. tostring(candidate.registryConfirmed == true)
        .. (localLayer.provisional and "; using a local estimate." or "."), 3)
    GuildMap:UpdateLocalLayerDisplay()
    GuildMap:BroadcastLocalLayer(true)
    return true
end

local function continueLocalLayerAssignment(token)
    local candidate = pendingLocalLayer
    if not candidate or candidate.token ~= token then return false end
    if currentPlayerMapId() ~= candidate.mapId then
        pendingLocalLayer = nil
        GuildMap:UpdateLocalLayerDisplay()
        return false
    end
    if layerScanBlockedByCombat() then
        candidate.waitingForCombat = true
        candidate.waitingForChannel = nil
        GuildMap:UpdateLocalLayerDisplay()
        return false
    end
    candidate.waitingForCombat = nil
    local channelReady = iRC.RaceGrid and iRC.RaceGrid.IsLayerChannelReady
        and iRC.RaceGrid:IsLayerChannelReady()
    if not channelReady then
        candidate.waitingForChannel = true
        GuildMap:UpdateLocalLayerDisplay()
        if C_Timer and C_Timer.After then
            C_Timer.After(1, function() continueLocalLayerAssignment(token) end)
        end
        return false
    end
    candidate.waitingForChannel = nil
    if candidate.requestedAssignment then return finalizeLocalLayerAssignment(token) end
    GuildMap:UpdateLocalLayerDisplay()
    if iRC.RaceGrid.RequestLayerAssignment then iRC.RaceGrid:RequestLayerAssignment(candidate) end
    layerGroupQueryPending = false
    candidate.requestedAssignment = true
    candidate.assignmentReadyAt = (GetTime and GetTime() or 0) + LAYER_ASSIGNMENT_WAIT
    if C_Timer and C_Timer.After then
        C_Timer.After(LAYER_ASSIGNMENT_WAIT, function() finalizeLocalLayerAssignment(token) end)
    end
    return true
end

local function beginLocalLayerAssignment(candidate)
    if pendingLocalLayer and pendingLocalLayer.identityKey == candidate.identityKey
        and pendingLocalLayer.mapId == candidate.mapId then
        pendingLocalLayer.seenAt = candidate.seenAt
        return false
    end
    local token = {}
    candidate.token = token
    pendingLocalLayer = candidate
    layerTransitioning = false
    layerTransitionBroadcastPending = false
    localLayer = nil
    GuildMap:UpdateLocalLayerDisplay()
    continueLocalLayerAssignment(token)
    return true
end

local function readLayerGuid(unit)
    if iRC:IsSecretValue(unit) or type(unit) ~= "string" then return nil end
    -- A summoned pet can keep the GUID layer identity from where it was
    -- created even after following its owner elsewhere. Never use a
    -- player-controlled unit as evidence for the player's current layer.
    if UnitPlayerControlled then
        local controlled, readable = safeGroupValue(UnitPlayerControlled, unit)
        if not readable or controlled then return nil end
    end
    return safeUnitGuid(unit)
end

local function canReadForeverLayer()
    if layerScanBlockedByCombat() or not shouldShowLayerPanel() then return false end
    if not UnitOnTaxi then return true end
    local onTaxi, readable = safeGroupValue(UnitOnTaxi, "player")
    return readable and not onTaxi
end

local function observeForeverLayer(unit, mapId, now)
    if iRC:IsSecretValue(unit) or type(unit) ~= "string" then return false end
    if foreverReader:UsesSessionRecognition() then
        if UnitIsVisible then
            local visible, readable = safeGroupValue(UnitIsVisible, unit)
            if not readable or visible ~= true then return false end
        end
        if UnitPhaseReason then
            local phase, readable = safeGroupValue(UnitPhaseReason, unit)
            if not readable or phase ~= nil then return false end
        end
    end
    local guid = readLayerGuid(unit)
    local zoneUID, serverId, instanceId = parseWorldLayerGuid(guid)
    if not serverId then return false end
    local unitMap = zoneMapIdForUnit(unit)
    if unitMap and unitMap ~= mapId then return false end
    local reference = serverId .. "-" .. instanceId .. "-" .. mapId
    return foreverReader:Observe(mapId, guid, serverId, now, reference, getLayerSwapId(serverId, zoneUID))
end

function GuildMap:ObserveLocalLayer(unit, source)
    if foreverReader then
        local now = GetTime()
        if not foreverReader:NeedsEvidence(now) or not canReadForeverLayer() then return false end
        local mapId = currentPlayerMapId()
        if not mapId then return false end
        if foreverReader:Reset(mapId, now, "zone") then self:UpdateLocalLayerDisplay() end
        if observeForeverLayer(unit, mapId, now) then
            self:UpdateLocalLayerDisplay()
            return true
        end
        return false
    end
    if iRC.LayerDetectionUnavailable or layerScanBlockedByCombat() then return false end
    if iRC.IsForeverClient and not iRC:IsForeverClient() then return false end
    local guid = readLayerGuid(unit)
    if not guid then return false end
    local zoneUID, serverId, instanceId, unitType = parseWorldLayerGuid(guid)
    if not zoneUID then return false end
    local mapId = currentPlayerMapId()
    if not mapId then return false end
    if unitBelongsToZoneMap(unit, mapId) == false then return false end
    importLayerSwapZoneData(mapId)
    mergeLayerSwapZoneIds(mapId, serverId, instanceId)

    local routeId = getLayerSwapId(serverId, zoneUID)
    if not routeId then return false end
    local identity = iRC.LayerRegistry and iRC.LayerRegistry:MakeKey(serverId, instanceId, mapId)
    if not identity then return false end
    local observedAt = GetTime and GetTime() or 0
    if localLayer and localLayer.identityKey == identity and localLayer.mapId == mapId then
        localLayer.seenAt = observedAt
        localLayer.zoneUID, localLayer.layerSwapId = zoneUID, routeId
        local owner, readable = safeGroupValue(iRC.GetPlayerName, iRC)
        if readable and type(owner) == "string" and owner ~= "" then
            claimLayerNumber(zoneUID, serverId, instanceId, mapId, localLayer.number, iRC:NormalizeName(owner))
        end
        localLayer.number = getLayerNumber(zoneUID, serverId, instanceId, mapId) or localLayer.number
        return true
    end
    if pendingLocalLayer and pendingLocalLayer.identityKey == identity
        and pendingLocalLayer.mapId == mapId then
        pendingLocalLayer.seenAt = observedAt
        return true
    end
    if layerVotedGuids[guid] then
        return false
    end
    layerVotedGuids[guid] = true
    layerVotes[#layerVotes + 1] = identity
    if #layerVotes > LAYER_VOTE_WINDOW then table.remove(layerVotes, 1) end

    local confirmations = 0
    for _, observedId in ipairs(layerVotes) do
        if observedId == identity then confirmations = confirmations + 1 end
    end
    local required = LAYER_VOTE_MAJORITY
    if confirmations < required then
        iRC:DebugMsg("Estimated layer candidate: world=" .. identity .. ", NPC route=" .. routeId
            .. ", votes=" .. tostring(confirmations) .. "/" .. tostring(required)
            .. ", source=" .. tostring(source or unit), 3)
        return false
    end

    local changed = not localLayer or localLayer.zoneUID ~= zoneUID
        or localLayer.serverId ~= serverId or localLayer.instanceId ~= instanceId
        or localLayer.mapId ~= mapId
    local started = beginLocalLayerAssignment({
        zoneUID = zoneUID,
        identityKey = identity,
        layerSwapId = routeId,
        serverId = serverId,
        instanceId = instanceId,
        unitType = unitType,
        mapId = mapId,
        source = source or unit,
        seenAt = observedAt,
    })
    if started and changed then
        iRC:DebugMsg("Estimated layer reference detected: world=" .. identity .. ", NPC ZoneUID=" .. tostring(zoneUID)
            .. ", map=" .. tostring(mapId) .. ", source=" .. tostring(source or unit), 3)
    end
    return started == true
end

local foreverScanUnits = { "target", "mouseover", "softinteract", "softfriend", "softenemy", "npc" }

local function scanForeverLayer(mapId, now)
    local changed, multiple = false, foreverReader:UsesSessionRecognition()
    for _, unit in ipairs(foreverScanUnits) do
        if observeForeverLayer(unit, mapId, now) then
            changed = true
            if not multiple then return true end
        end
    end
    local plates, readable = safeGroupValue(C_NamePlate and C_NamePlate.GetNamePlates)
    if not readable or type(plates) ~= "table" then return changed end
    for _, plate in ipairs(plates) do
        local unit = safeGroupValue(namePlateUnit, plate)
        if unit and observeForeverLayer(unit, mapId, now) then
            changed = true
            if not multiple then return true end
        end
    end
    return changed
end

function GuildMap:RefreshLocalLayerEvidence()
    if foreverReader then
        local now = GetTime()
        if not canReadForeverLayer() then return false end
        local mapId = currentPlayerMapId()
        if not mapId then return false end
        if foreverReader:Reset(mapId, now, "zone") then self:UpdateLocalLayerDisplay() end
        if not foreverReader:NeedsEvidence(now) or not scanForeverLayer(mapId, now) then return false end
        self:UpdateLocalLayerDisplay()
        return true
    end
    if iRC.LayerDetectionUnavailable then return false end
    if layerScanBlockedByCombat() then return false end
    local observed = self:ObserveLocalLayer("target", "target")
    if self:ObserveLocalLayer("mouseover", "mouseover") then observed = true end
    if C_NamePlate and type(C_NamePlate.GetNamePlates) == "function" then
        local ok, plates = pcall(C_NamePlate.GetNamePlates)
        if ok and type(plates) == "table" then
            for _, plate in ipairs(plates) do
                local unit = type(plate) == "table" and plate.namePlateUnitToken
                if type(unit) == "string" and self:ObserveLocalLayer(unit, "nameplate") then observed = true end
            end
        end
    end
    return observed == true
end

function GuildMap:ClearLocalLayer(transitioning)
    if iRC.LayerDetectionUnavailable then return end
    localLayer = nil
    pendingLocalLayer = nil
    layerTransitioning = transitioning == true
    if not layerTransitioning then layerTransitionBroadcastPending = false end
    layerVotes, layerVotedGuids = {}, {}
    self:UpdateLocalLayerDisplay()
end

local function broadcastLayerTransition()
    if not layerTransitioning or not layerTransitionBroadcastPending or layerScanBlockedByCombat()
        or not iRC.RaceGrid or not iRC.RaceGrid.BroadcastLayerTransition then return false end
    if iRC.RaceGrid:BroadcastLayerTransition(currentPlayerMapId()) then
        layerTransitionBroadcastPending = false
        return true
    end
    return false
end

function GuildMap:SetLayerPanelShown(enabledValue)
    if not layerPanelAvailable then return end
    iRC:GetSettings().showLayerPanel = enabledValue and true or false
    initializeLayerPanel()
    self:UpdateLocalLayerDisplay()
    if foreverReader and enabledValue then self:RefreshLocalLayerEvidence() end
end

function GuildMap:ReceiveLayerState(parts, sender)
    if iRC.LayerDetectionUnavailable then return false end
    if type(parts) ~= "table" or tostring(parts[2] or "") ~= LAYER_WIRE_VERSION then return false end
    local zoneUID = tonumber(parts[3])
    local serverId = tonumber(parts[4])
    local instanceId = tonumber(parts[5])
    local mapId = tonumber(parts[6])
    local reportedNumber = tonumber(parts[7])
    local expectedLayerSwapId = getLayerSwapId(serverId, zoneUID)
    local identity = iRC.LayerRegistry and iRC.LayerRegistry:MakeKey(serverId, instanceId, mapId)
    local layerSwapId = tostring(parts[9] or "")
    if layerSwapId == "" then layerSwapId = expectedLayerSwapId end
    if not identity or not zoneUID or zoneUID < 0 or not serverId or serverId < 0
        or not instanceId or instanceId < 0 or not mapId or mapId <= 0
        or not reportedNumber or reportedNumber < 1 or reportedNumber > 99
        or reportedNumber ~= math.floor(reportedNumber)
        or layerSwapId ~= expectedLayerSwapId then return false end
    local scope = layerScope(serverId, instanceId, mapId)
    local ids = knownLayerIds[scope]
    if not ids then ids = {}; knownLayerIds[scope] = ids end
    pruneLayerIds(ids)
    rememberLayerId(ids, zoneUID)
    -- A bare state locates this peer, but is not an assignment claim. Only a
    -- registry snapshot carries the original owner and observation times.
    local senderKey = iRC:NormalizeName(sender)
    if senderKey == "" then return false end
    local canonicalNumber = getAssignedLayerNumber(zoneUID, serverId, instanceId, mapId)
    if senderKey ~= "" then
        layerUsers[senderKey] = {
            -- The shared world reference supplies an estimated display
            -- number; it does not confirm the player's physical layer.
            name = sender, zoneUID = zoneUID, number = canonicalNumber or reportedNumber,
            identityKey = identity,
            reportedNumber = reportedNumber, provisional = canonicalNumber == nil,
            layerSwapId = layerSwapId,
            serverId = serverId, instanceId = instanceId, mapId = mapId,
            seenAt = GetTime and GetTime() or 0,
        }
        saveLayerUser(senderKey, layerUsers[senderKey])
        if canonicalNumber then normalizeLayerUsers(zoneUID, serverId, instanceId, mapId, canonicalNumber) end
        if canonicalNumber and canonicalNumber ~= reportedNumber then
            iRC:DebugMsg("Normalized " .. iRC:FormatPlayerName(sender) .. " from reported Layer "
                .. tostring(reportedNumber) .. " to Layer " .. tostring(canonicalNumber)
                .. " because the shared world reference matches.", 3)
        end
        self:UpdatePins(true)
    end
    self:OnLayerRegistryMerged(serverId, mapId, false)
    return true
end

local layerSwapZones = {}
-- LayerSwap-compatible receive path ----------------------------------------

local function throttleLayerSwapMessage(senderKey, messageKey)
    local now = GetTime and GetTime() or 0
    if now - lastLayerSwapThrottleCleanup >= 60 then
        for key, state in pairs(layerSwapMessageThrottle) do
            if now - (state.lastSeen or 0) > 60 then layerSwapMessageThrottle[key] = nil end
        end
        lastLayerSwapThrottleCleanup = now
    end
    local state = layerSwapMessageThrottle[senderKey]
    if not state or now - (state.windowStartedAt or 0) >= LAYERSWAP_BURST_WINDOW then
        state = { windowStartedAt = now, count = 0, messages = {} }
        layerSwapMessageThrottle[senderKey] = state
    end
    state.lastSeen = now
    local previous = state.messages[messageKey]
    if previous and now - previous < LAYERSWAP_DEDUP_WINDOW then return true end
    if state.count >= LAYERSWAP_BURST_LIMIT then return true end
    state.count = state.count + 1
    state.messages[messageKey] = now
    return false
end

function GuildMap:ReceiveLayerSwapMessage(message, sender, distribution)
    if iRC.LayerDetectionUnavailable then return false end
    if iRC:HasSecretValues(message, sender, distribution) then return false end
    if distribution ~= "GUILD" and distribution ~= "WHISPER" and distribution ~= "CHANNEL" then return false end
    message, sender = tostring(message or ""), tostring(sender or "")
    local senderKey = iRC:NormalizeName(sender)
    if senderKey == "" or senderKey == iRC:NormalizeName(iRC:GetPlayerName()) then return false end
    local zone = message:match("^zone%s+(%d+)$")
    if zone then
        if throttleLayerSwapMessage(senderKey, "zone:" .. zone) then return false end
        layerSwapZones[senderKey] = { mapId = tonumber(zone), seenAt = GetTime and GetTime() or 0 }
        return true
    end
    local _, routeId, heardZone = message:match("^heard%s+(.-)|([^|]+)|([^|]+)|[^|]*$")
    if not routeId then routeId = message:match("^not%s+(%d+%-%d+)$") end
    if not routeId then routeId = message:match("^want%s+(%d+%-%d+)$") end
    local serverId, zoneUID = tostring(routeId or ""):match("^(%d+)%-(%d+)$")
    serverId, zoneUID = tonumber(serverId), tonumber(zoneUID)
    if not serverId or serverId <= 0 or not zoneUID or zoneUID <= 0 then return false end
    if throttleLayerSwapMessage(senderKey, message) then return false end
    local rememberedZone = layerSwapZones[senderKey]
    if rememberedZone and GetTime() - rememberedZone.seenAt > 10 then
        layerSwapZones[senderKey], rememberedZone = nil, nil
    end
    local mapId = tonumber(heardZone)
        or (rememberedZone and (GetTime() - rememberedZone.seenAt <= 10) and rememberedZone.mapId)
    -- Old LayerSwap notes contain no instance field. Keep them as diagnostic
    -- observations; they cannot establish the new shared world reference.
    local playerMapId = currentPlayerMapId()
    if not mapId then return false end
    rememberLayerSwapZoneId(mapId, serverId, zoneUID)
    if playerMapId and mapId == playerMapId and localLayer
        and localLayer.mapId == playerMapId and localLayer.serverId == serverId then
        mergeLayerSwapZoneIds(mapId, serverId, localLayer.instanceId)
        localLayer.number = getLayerNumber(localLayer.zoneUID, serverId, localLayer.instanceId, playerMapId, false)
        self:UpdateLocalLayerDisplay()
    end
    return true
end

function GuildMap:GetUserLayer(name)
    if iRC.LayerDetectionUnavailable then return nil end
    local senderKey = iRC:NormalizeName(name)
    local entry = layerUsers[senderKey]
    if not entry and senderKey ~= "" then
        local saved = savedLayerUsers()[senderKey]
        local nowEpoch = time and time() or 0
        local savedAt = type(saved) == "table" and tonumber(saved.savedAt) or nil
        local age = nowEpoch > 0 and savedAt and math.max(0, nowEpoch - savedAt) or math.huge
        if type(saved) == "table" and saved.guildKey == iRC:GetGuildKey()
            and age <= LOCAL_LAYER_LIFETIME and tonumber(saved.serverId) and tonumber(saved.instanceId)
            and tonumber(saved.number) and tonumber(saved.number) >= 1 and tonumber(saved.number) <= 99
            and tonumber(saved.mapId) and tonumber(saved.mapId) > 0 then
            entry = {
                name = saved.name, zoneUID = tonumber(saved.zoneUID), number = tonumber(saved.number),
                layerSwapId = saved.layerSwapId, serverId = tonumber(saved.serverId),
                instanceId = tonumber(saved.instanceId), mapId = tonumber(saved.mapId),
                seenAt = (GetTime and GetTime() or 0) - age,
            }
            layerUsers[senderKey] = entry
        elseif saved then
            savedLayerUsers()[senderKey] = nil
        end
    end
    if not entry then return nil end
    local now = GetTime and GetTime() or 0
    if entry.transitioning and now >= (entry.transitioningUntil or 0) then
        entry.transitioning, entry.transitioningUntil, entry.stale = nil, nil, true
    end
    if now - (entry.seenAt or 0) > LOCAL_LAYER_LIFETIME then
        layerUsers[senderKey] = nil
        savedLayerUsers()[senderKey] = nil
        return nil
    end
    if entry.serverId and entry.instanceId and entry.mapId then
        -- A saved viewer alias is not a new wire claim.
        local canonicalNumber = getAssignedLayerNumber(entry.zoneUID, entry.serverId,
            entry.instanceId, entry.mapId)
        if canonicalNumber and entry.number ~= canonicalNumber then
            entry.number = canonicalNumber
            saveLayerUser(senderKey, entry)
        end
    end
    return entry
end

function GuildMap:ReceiveLayerTransition(parts, sender)
    if iRC.LayerDetectionUnavailable then return false end
    if type(parts) ~= "table"
        or tostring(parts[2] or "") ~= LAYER_WIRE_VERSION then return false end
    local mapId = tonumber(parts[3])
    local senderKey = iRC:NormalizeName(sender)
    if not mapId or mapId <= 0 or mapId ~= math.floor(mapId) or senderKey == "" then return false end
    local entry = self:GetUserLayer(sender) or { name = sender, mapId = mapId }
    entry.name, entry.mapId = sender, mapId
    entry.zoneUID, entry.serverId, entry.instanceId, entry.layerSwapId, entry.number = nil, nil, nil, nil, nil
    savedLayerUsers()[senderKey] = nil
    entry.transitioning, entry.stale = true, nil
    entry.transitioningUntil = (GetTime and GetTime() or 0) + LAYER_TRANSITION_LIFETIME
    entry.seenAt = GetTime and GetTime() or 0
    layerUsers[senderKey] = entry
    self:UpdatePins(true)
    return true
end

-- Pin tooltips and context menu --------------------------------------------

local function hidePinMenu()
    if pinMenu then pinMenu:Hide() end
end

local function classColoredName(name, classFile)
    local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile or ""]
    if not color then return name end
    return string.format("|cff%02x%02x%02x%s|r",
        math.floor(color.r * 255 + 0.5),
        math.floor(color.g * 255 + 0.5),
        math.floor(color.b * 255 + 0.5), name)
end

local function findGuildRosterMember(name)
    local wanted = iRC:NormalizeName(name)
    if wanted == "" or not iRC.GetGuildRosterSnapshot then return nil end
    local snapshot = iRC:GetGuildRosterSnapshot()
    if snapshot ~= guildRosterLookupSource then
        guildRosterLookup, guildRosterLookupSource = {}, snapshot
        for _, member in ipairs(snapshot) do
            guildRosterLookup[iRC:NormalizeName(member.name)] = member
        end
    end
    return guildRosterLookup[wanted]
end

local function addGuildMemberTooltip(tooltip, name, unit, member)
    member = member or findGuildRosterMember(name)
    local className, classFile, level
    if member then
        className, classFile, level = member.className, member.classFile, member.level
    elseif unit then
        local okClass, localizedClass, classToken = pcall(UnitClass, unit)
        local okLevel, unitLevel = pcall(UnitLevel, unit)
        if okClass then className, classFile = localizedClass, classToken end
        if okLevel then level = unitLevel end
    end
    local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile or ""]
    local displayName = iRC:FormatPlayerName(name or "Unknown")
    if color then
        tooltip:AddLine(displayName, color.r, color.g, color.b)
    else
        tooltip:AddLine(displayName, 1, 0.82, 0)
    end
    local details = {}
    if member and member.rankName and member.rankName ~= "" then details[#details + 1] = member.rankName end
    if tonumber(level) and tonumber(level) > 0 then details[#details + 1] = "Level " .. tostring(level) end
    if className and className ~= "" then details[#details + 1] = className end
    tooltip:AddLine(#details > 0 and table.concat(details, "  |  ") or "Guild member", 0.68, 0.68, 0.68)
    local identityLabel = iRC.Identity and iRC.Identity.GetIdentityLabel
        and iRC.Identity:GetIdentityLabel(name) or nil
    if identityLabel and identityLabel ~= "" then
        tooltip:AddLine(identityLabel, 0.72, 0.48, 1)
    end
end

local function replaceGroupMemberTooltip(pin)
    if not GameTooltip or GameTooltip:GetOwner() ~= pin
        or type(pin.GetCurrentMouseOverUnits) ~= "function" then return end
    local ok, mouseOverUnits = pcall(pin.GetCurrentMouseOverUnits, pin)
    if not ok or type(mouseOverUnits) ~= "table" then return end
    local guildMembers = {}
    for unit in pairs(mouseOverUnits) do
        local name
        local nameOk, unitName, realmName = pcall(UnitName, unit)
        if nameOk and not iRC:HasSecretValues(unitName, realmName) and unitName and unitName ~= "" then
            name = realmName and realmName ~= "" and (unitName .. "-" .. realmName) or unitName
        end
        local member = name and findGuildRosterMember(name) or nil
        local unitIsGuildMember = false
        if not member and name and type(UnitIsInMyGuild) == "function" then
            local guildOk, guildResult = pcall(UnitIsInMyGuild, unit)
            unitIsGuildMember = guildOk and not iRC:IsSecretValue(guildResult) and guildResult == true
        end
        if member or unitIsGuildMember then
            guildMembers[#guildMembers + 1] = { name = name, unit = unit, member = member }
        end
    end
    if #guildMembers == 0 then return end
    table.sort(guildMembers, function(a, b)
        return iRC:NormalizeName(a.name) < iRC:NormalizeName(b.name)
    end)
    GameTooltip:ClearLines()
    if #guildMembers > 1 then
        GameTooltip:AddLine("Guild party members (" .. tostring(#guildMembers) .. ")", 1, 0.82, 0)
    end
    for index, entry in ipairs(guildMembers) do
        if index > 1 then GameTooltip:AddLine(" ") end
        addGuildMemberTooltip(GameTooltip, entry.name, entry.unit, entry.member)
    end
    GameTooltip:Show()
end

local function hookGroupMemberTooltip()
    if groupMemberTooltipHooked or type(GroupMembersPinMixin) ~= "table"
        or type(GroupMembersPinMixin.Refresh) ~= "function" or not hooksecurefunc then return end
    local ok = pcall(hooksecurefunc, GroupMembersPinMixin, "Refresh", function(pin)
        replaceGroupMemberTooltip(pin)
    end)
    if ok then groupMemberTooltipHooked = true end
end

local function showPinMenu(pin)
    if not pin.playerName or (pin.clusterMembers and #pin.clusterMembers > 1) then return end
    if not pinMenu then
        pinMenu = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
        pinMenu:SetSize(120, 58)
        pinMenu:SetFrameStrata("FULLSCREEN_DIALOG")
        pinMenu:SetClampedToScreen(true)
        local colors = iRC.PanelColors
        iRC:StylePanelSurface(pinMenu, colors.raised, colors.edge)
        pinMenu:EnableMouse(true)
        local function addAction(offset, prefix, action)
            local button = CreateFrame("Button", nil, pinMenu, "BackdropTemplate")
            button:SetHeight(23)
            button:SetPoint("TOPLEFT", 5, offset)
            button:SetPoint("TOPRIGHT", -5, offset)
            iRC:StylePanelSurface(button, colors.control, colors.controlBorder)
            local hover = button:CreateTexture(nil, "HIGHLIGHT")
            hover:SetAllPoints(button)
            hover:SetColorTexture(1, 0.78, 0.48, 0.08)
            button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            button.text:SetPoint("LEFT", 8, 0)
            button:SetScript("OnClick", function()
                local name = pinMenu.playerName
                hidePinMenu()
                if name then action(name) end
            end)
            button.prefix = prefix
            return button
        end
        pinMenu.whisper = addAction(-5, "Whisper ", function(name)
            iRC:OpenWhisper(name)
        end)
        pinMenu.invite = addAction(-30, "Invite ", function(name)
            if C_PartyInfo and C_PartyInfo.InviteUnit then
                C_PartyInfo.InviteUnit(name)
            end
        end)
        pinMenu:Hide()
        local outsideClickWatcher = CreateFrame("Frame")
        outsideClickWatcher:RegisterEvent("GLOBAL_MOUSE_DOWN")
        outsideClickWatcher:SetScript("OnEvent", function()
            if pinMenu:IsShown() and not iRC:IsMouseOverFrame(pinMenu) then hidePinMenu() end
        end)
    end
    pinMenu.playerName = pin.playerName
    local shortName = iRC:FormatPlayerName(pin.playerName)
    local coloredName = classColoredName(shortName, pin.classFile)
    pinMenu.whisper.text:SetText(pinMenu.whisper.prefix .. coloredName)
    pinMenu.invite.text:SetText(pinMenu.invite.prefix .. coloredName)
    pinMenu:SetWidth(math.max(100, math.ceil(math.max(pinMenu.whisper.text:GetStringWidth(), pinMenu.invite.text:GetStringWidth())) + 26))
    local x, y = GetCursorPosition()
    local scale = UIParent:GetEffectiveScale()
    pinMenu:ClearAllPoints()
    pinMenu:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x / scale, y / scale)
    pinMenu:Show()
end

-- Pin pool and rendering ----------------------------------------------------

local function enabled()
    return iRC:IsGuildConnectionActive() and iRC:GetConnectionRules().guildMapEnabled == true
end

function GuildMap:IsVisible()
    return enabled() and iRC:GetSettings().showGuildMap ~= false
end

local function clearPin(name)
    local pin = GuildMap.pins[name]
    if not pin then return end
    if pinMenu and pinMenu:IsShown() and pinMenu.playerName == pin.playerName then hidePinMenu() end
    pin:Hide()
    pin:SetScale(1)
    if pin.mapAnchor then
        pin.mapAnchor:Hide()
        pin.mapAnchor:ClearAllPoints()
    end
    pin.playerName, pin.classFile, pin.level = nil, nil, nil
    pin.className, pin.clusterMembers = nil, nil
    if pin.count then pin.count:Hide() end
    if pin.clusterDots then
        for _, dot in ipairs(pin.clusterDots) do
            dot.border:Hide()
            dot.center:Hide()
        end
    end
    GuildMap.pins[name] = nil
    GuildMap.pool[#GuildMap.pool + 1] = pin
end

function GuildMap:Clear()
    for name in pairs(self.pins) do clearPin(name) end
    wipe(self.positions)
end

local cleanupRosterSnapshot
local cleanupRosterOnline = {}

function GuildMap:Cleanup()
    if not enabled() then self:Clear(); return end
    local now = GetTime()
    if iRC.GetGuildRosterSnapshot then
        local snapshot = iRC:GetGuildRosterSnapshot()
        if snapshot ~= cleanupRosterSnapshot then
            cleanupRosterSnapshot = snapshot
            wipe(cleanupRosterOnline)
            for _, member in ipairs(snapshot) do
                cleanupRosterOnline[iRC:NormalizeName(member.name)] = member.online == true
            end
        end
    end
    for name, position in pairs(self.positions) do
        if now - (position.receivedAt or 0) > POSITION_LIFETIME or cleanupRosterOnline[name] == false then
            self.positions[name] = nil
            clearPin(name)
        end
    end
end

local function acquirePin(parent)
    local pin = table.remove(GuildMap.pool)
    if not pin then
        pin = CreateFrame("Frame", nil, parent)
        pin.standardFrameLevel = pin:GetFrameLevel()
        local size = math.max(5, math.min(15, math.floor(tonumber(iRC:GetSettings().guildMapPinSize) or DEFAULT_PIN_SIZE)))
        pin:SetSize(size, size)
        pin:SetFrameStrata("HIGH")
        pin.border = pin:CreateTexture(nil, "BACKGROUND")
        pin.border:SetAllPoints()
        pin.border:SetTexture("Interface\\CHARACTERFRAME\\TempPortraitAlphaMask")
        pin.border:SetVertexColor(0, 0, 0, 1)
        pin.center = pin:CreateTexture(nil, "ARTWORK")
        pin.center:SetPoint("TOPLEFT", 2, -2)
        pin.center:SetPoint("BOTTOMRIGHT", -2, 2)
        pin.center:SetTexture("Interface\\CHARACTERFRAME\\TempPortraitAlphaMask")
        pin.clusterDots = {}
        for index = 1, 3 do
            local border = pin:CreateTexture(nil, "BACKGROUND")
            border:SetTexture("Interface\\CHARACTERFRAME\\TempPortraitAlphaMask")
            border:SetVertexColor(0, 0, 0, 1)
            border:Hide()
            local center = pin:CreateTexture(nil, "ARTWORK")
            center:SetTexture("Interface\\CHARACTERFRAME\\TempPortraitAlphaMask")
            center:Hide()
            pin.clusterDots[index] = { border = border, center = center }
        end
        pin.count = pin:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        local fontFile, fontSize = pin.count:GetFont()
        if fontFile and fontSize then pin.count:SetFont(fontFile, math.max(9, fontSize), "THICKOUTLINE") end
        pin.count:SetTextColor(1, 0.82, 0, 1)
        pin.count:SetPoint("BOTTOMRIGHT", pin, "BOTTOMRIGHT", 4, -3)
        pin.count:Hide()
        pin:EnableMouse(true)
        pin:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if self.clusterMembers and #self.clusterMembers > 1 then
                GameTooltip:AddLine("Nearby guild members (" .. tostring(#self.clusterMembers) .. ")", 1, 0.82, 0)
                local visibleCount = math.min(#self.clusterMembers, MAX_CLUSTER_TOOLTIP_MEMBERS)
                for index = 1, visibleCount do
                    local member = self.clusterMembers[index]
                    local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS[member.classFile or ""]
                    local details = "Level " .. tostring(member.level or 0) .. " " .. tostring(member.className or member.classFile or "Unknown")
                    if color then
                        GameTooltip:AddDoubleLine(iRC:FormatPlayerName(member.playerName or "Unknown"), details, color.r, color.g, color.b, 0.65, 0.65, 0.65)
                    else
                        GameTooltip:AddDoubleLine(iRC:FormatPlayerName(member.playerName or "Unknown"), details, 1, 1, 1, 0.65, 0.65, 0.65)
                    end
                end
                local remaining = #self.clusterMembers - visibleCount
                if remaining > 0 then
                    GameTooltip:AddLine("+ " .. tostring(remaining) .. " more nearby", 0.72, 0.72, 0.72)
                end
                GameTooltip:Show()
                return
            end
            local shortName = iRC:FormatPlayerName(self.playerName or "Unknown")
            local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS[self.classFile or ""]
            if color then GameTooltip:AddLine(shortName, color.r, color.g, color.b) else GameTooltip:AddLine(shortName) end
            GameTooltip:AddLine("Level " .. tostring(self.level or 0) .. " " .. tostring(self.className or self.classFile or "Unknown"), 0.65, 0.65, 0.65)
            GameTooltip:Show()
        end)
        pin:SetScript("OnLeave", function() GameTooltip:Hide() end)
        pin:SetScript("OnMouseUp", function(self, button)
            if button == "RightButton" then
                GameTooltip:Hide()
                showPinMenu(self)
            end
        end)
    end
    pin:SetParent(parent)
    pin:SetScale(1)
    local size = math.max(5, math.min(15, math.floor(tonumber(iRC:GetSettings().guildMapPinSize) or DEFAULT_PIN_SIZE)))
    pin:SetSize(size, size)
    pin:Show()
    return pin
end

local function memberDetails(name, position)
    local profile = iRC:FindConnectionProfile(name)
    local classFile = profile and profile.class or ""
    return {
        key = name,
        playerName = position.name or name,
        classFile = classFile,
        level = profile and profile.level or 0,
        className = classFile ~= "" and classFile:sub(1, 1) .. classFile:sub(2):lower() or "Unknown",
    }
end

local function configureSinglePin(pin, member, size)
    pin:SetSize(size, size)
    pin.border:Show()
    pin.center:Show()
    pin.center:ClearAllPoints()
    local inset = math.min(PIN_OUTLINE_SIZE, math.max(1, math.floor((size - 1) / 2)))
    pin.center:SetPoint("TOPLEFT", inset, -inset)
    pin.center:SetPoint("BOTTOMRIGHT", -inset, inset)
    local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS[member.classFile or ""]
    pin.center:SetVertexColor(color and color.r or 1, color and color.g or 1, color and color.b or 1, 1)
    pin.playerName, pin.classFile, pin.level = member.playerName, member.classFile, member.level
    pin.className, pin.clusterMembers = member.className, { member }
    pin.count:Hide()
    for _, dot in ipairs(pin.clusterDots) do
        dot.border:Hide()
        dot.center:Hide()
    end
end

local function configureClusterPin(pin, members, size)
    local width, height = math.ceil(size * 1.75), math.ceil(size * 1.55)
    pin:SetSize(width, height)
    pin.border:Hide()
    pin.center:Hide()
    pin.playerName, pin.classFile, pin.level, pin.className = nil, nil, nil, nil
    pin.clusterMembers = members
    local offsets = {
        { 0, math.floor(size * 0.28) },
        { -math.floor(size * 0.38), -math.floor(size * 0.27) },
        { math.floor(size * 0.38), -math.floor(size * 0.27) },
    }
    for index, dot in ipairs(pin.clusterDots) do
        local member = members[index]
        if member then
            dot.border:ClearAllPoints()
            dot.border:SetSize(size, size)
            dot.border:SetPoint("CENTER", pin, "CENTER", offsets[index][1], offsets[index][2])
            dot.border:Show()
            dot.center:ClearAllPoints()
            local innerSize = math.max(1, size - PIN_OUTLINE_SIZE * 2)
            dot.center:SetSize(innerSize, innerSize)
            dot.center:SetPoint("CENTER", dot.border, "CENTER")
            local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS[member.classFile or ""]
            dot.center:SetVertexColor(color and color.r or 1, color and color.g or 1, color and color.b or 1, 1)
            dot.center:Show()
        else
            dot.border:Hide()
            dot.center:Hide()
        end
    end
    pin.count:SetText(tostring(#members))
    pin.count:Show()
end

local function activeOpenMapAPI()
    local api = _G.OpenMapAPI
    if type(api) ~= "table" or (tonumber(api.version) or 0) < 2
        or type(api.IsStitched) ~= "function" then return nil end
    local ok, stitched = pcall(api.IsStitched)
    return ok and stitched == true and api or nil
end

local function openMapPosition(api, mapId, x, y)
    if type(api.CanvasFromWorldPos) ~= "function" or not CreateVector2D
        or not C_Map or not C_Map.GetWorldPosFromMapPos then return nil end
    local ok, canvasX, canvasY = pcall(function()
        local continent, worldPosition = C_Map.GetWorldPosFromMapPos(mapId, CreateVector2D(x, y))
        if not continent or not worldPosition or type(worldPosition.GetXY) ~= "function" then return nil end
        local worldX, worldY = worldPosition:GetXY()
        if not worldX or not worldY then return nil end
        return api.CanvasFromWorldPos(continent, worldX, worldY)
    end)
    if not ok or type(canvasX) ~= "number" or type(canvasY) ~= "number" then return nil end
    return canvasX, canvasY
end

local function mapPosition(mapId, x, y, displayedMapId)
    local openMapAPI = activeOpenMapAPI()
    if openMapAPI then
        -- Open Map keeps a full stitched-world coordinate space at every zoom
        -- level. Pin anchors stay in that space; only their visible size is
        -- adjusted as the canvas zoom changes.
        return openMapPosition(openMapAPI, mapId, x, y)
    end
    if mapId == displayedMapId then return x, y end
    if not CreateVector2D or not C_Map or not C_Map.GetWorldPosFromMapPos or not C_Map.GetMapPosFromWorldPos then return nil end
    local ok, convertedX, convertedY = pcall(function()
        local continent, world = C_Map.GetWorldPosFromMapPos(mapId, CreateVector2D(x, y))
        if not continent or not world then return nil end
        local _, position = C_Map.GetMapPosFromWorldPos(continent, world, displayedMapId)
        if not position then return nil end
        return position:GetXY()
    end)
    if not ok or not convertedX or not convertedY or convertedX < 0 or convertedX > 1 or convertedY < 0 or convertedY > 1 then return nil end
    return convertedX, convertedY
end

local function groupedMembers()
    local members = {}
    if not layerGroup.valid then GuildMap:RefreshLayerGroup() end
    local source = layerGroup.valid and layerGroup.members or lastGroupedMembers
    for name in pairs(source) do members[name] = true end
    return members
end

local function openMapIsStitched()
    return activeOpenMapAPI() ~= nil
end

local function openMapCanvasScale()
    if not openMapIsStitched() then return nil end
    local scrollContainer = WorldMapFrame and WorldMapFrame.ScrollContainer
    if not scrollContainer or type(scrollContainer.GetCanvasScale) ~= "function" then return nil end
    local ok, scale = pcall(scrollContainer.GetCanvasScale, scrollContainer)
    if not ok or type(scale) ~= "number" or scale <= 0 then return nil end
    return math.max(0.01, scale)
end

local function placePin(pin, child, x, y, openMapScale)
    pin:ClearAllPoints()
    if not openMapScale then
        if pin.mapAnchor then
            pin.mapAnchor:Hide()
            pin.mapAnchor:ClearAllPoints()
        end
        pin:SetParent(child)
        pin:SetScale(1)
        if pin.standardFrameLevel then pin:SetFrameLevel(pin.standardFrameLevel) end
        pin:SetPoint("CENTER", child, "TOPLEFT", x, -y)
        return
    end

    -- Open Map animates the map canvas scale. Keep an unmodified anchor on
    -- that canvas so the location follows its zoom and pan, then counter-scale
    -- only the visible pin inside it so the icon remains a usable size.
    local anchor = pin.mapAnchor
    if not anchor then
        anchor = CreateFrame("Frame", nil, child)
        anchor:SetSize(1, 1)
        pin.mapAnchor = anchor
    end
    anchor:SetParent(child)
    anchor:SetScale(1)
    anchor:ClearAllPoints()
    anchor:SetPoint("CENTER", child, "TOPLEFT", x, -y)
    local api = _G.OpenMapAPI
    local artTop
    if type(api) == "table" and type(api.ArtTopLevel) == "function" then
        local ok, level = pcall(api.ArtTopLevel)
        if ok then artTop = tonumber(level) end
    end
    anchor:SetFrameLevel(math.min(9900, artTop and artTop + 4 or (child:GetFrameLevel() or 0) + 20))
    anchor:Show()
    pin:SetParent(anchor)
    pin:SetFrameLevel(math.min(9900, anchor:GetFrameLevel() + 1))
    pin:SetScale(1 / openMapScale)
    pin:SetPoint("CENTER", anchor, "CENTER")
end

function GuildMap:UpdatePins(cachedOnly)
    -- Cached map positions are safe local data and must redraw immediately
    -- when the displayed map changes, including during startup/combat traffic
    -- throttling. Native roster cleanup remains deferred until it is safe.
    if not cachedOnly and iRC:DeferLowTraffic("ui:guild-map", function() GuildMap:UpdatePins() end) then return end
    if not cachedOnly then self:Cleanup() end
    if not WorldMapFrame or not WorldMapFrame:IsShown() or not self:IsVisible() then
        for name in pairs(self.pins) do clearPin(name) end
        return
    end
    local mapId = WorldMapFrame:GetMapID()
    local child = WorldMapFrame.ScrollContainer and WorldMapFrame.ScrollContainer.Child
    if not mapId or not child or child:GetWidth() <= 0 or child:GetHeight() <= 0 then return end
    local openMapScale = openMapCanvasScale()
    local shown = {}
    local grouped
    if cachedOnly then
        grouped = lastGroupedMembers
    else
        grouped = groupedMembers()
        lastGroupedMembers = grouped
    end
    local visible = {}
    for name, position in pairs(self.positions) do
        -- Blizzard already draws party and raid members. Suppress our guild
        -- pin so one character cannot appear at both a cached and live spot.
        local x, y
        if not grouped[name] then x, y = mapPosition(position.mapId, position.x, position.y, mapId) end
        if x and y then
            visible[#visible + 1] = { x = x, y = y, px = x * child:GetWidth(), py = y * child:GetHeight(), member = memberDetails(name, position) }
        end
    end
    table.sort(visible, function(a, b) return a.member.key < b.member.key end)
    local size = math.max(5, math.min(15, math.floor(tonumber(iRC:GetSettings().guildMapPinSize) or DEFAULT_PIN_SIZE)))
    local distance = math.max(CLUSTER_MINIMUM_DISTANCE, size * 1.75)
    if openMapScale then distance = distance / openMapScale end
    local distanceSquared = distance * distance
    local clusters = {}
    local clusterGrid = {}
    local function gridKey(cellX, cellY)
        return tostring(cellX) .. ":" .. tostring(cellY)
    end
    for _, entry in ipairs(visible) do
        local cellX, cellY = math.floor(entry.px / distance), math.floor(entry.py / distance)
        local closest, closestDistance
        for offsetX = -1, 1 do
            for offsetY = -1, 1 do
                local candidates = clusterGrid[gridKey(cellX + offsetX, cellY + offsetY)]
                for _, cluster in ipairs(candidates or {}) do
                    local dx, dy = entry.px - cluster.anchorX, entry.py - cluster.anchorY
                    local squared = dx * dx + dy * dy
                    if squared <= distanceSquared and (not closestDistance or squared < closestDistance) then
                        closest, closestDistance = cluster, squared
                    end
                end
            end
        end
        if closest then
            closest.entries[#closest.entries + 1] = entry
        else
            local cluster = { entries = { entry }, anchorX = entry.px, anchorY = entry.py }
            clusters[#clusters + 1] = cluster
            local key = gridKey(cellX, cellY)
            clusterGrid[key] = clusterGrid[key] or {}
            clusterGrid[key][#clusterGrid[key] + 1] = cluster
        end
    end
    for _, cluster in ipairs(clusters) do
        table.sort(cluster.entries, function(a, b) return a.member.key < b.member.key end)
        local members, keys, xTotal, yTotal = {}, {}, 0, 0
        for _, entry in ipairs(cluster.entries) do
            members[#members + 1], keys[#keys + 1] = entry.member, entry.member.key
            xTotal, yTotal = xTotal + entry.px, yTotal + entry.py
        end
        local key = #members == 1 and keys[1] or "cluster:" .. table.concat(keys, ",")
        shown[key] = true
        local pin = self.pins[key] or acquirePin(child)
        self.pins[key] = pin
        placePin(pin, child, xTotal / #members, yTotal / #members, openMapScale)
        if #members == 1 then configureSinglePin(pin, members[1], size) else configureClusterPin(pin, members, size) end
    end
    for name in pairs(self.pins) do if not shown[name] then clearPin(name) end end
end

-- Position transmission ----------------------------------------------------

local function recordPositionResult(state, accepted)
    local now = GetTime()
    if positionStatus.state ~= state and iRC.Diagnostics then
        iRC.Diagnostics:Trace("MAP_POSITION", state)
    end
    positionStatus.state, positionStatus.checkedAt = state, now
    if accepted then positionStatus.acceptedAt = now end
    return accepted and true or false
end

-- These reports only use settings and already stored state. They never read
-- live coordinates and can also explain a failed update during combat.
function GuildMap:GetPositionDebugLines(name)
    local now = GetTime()
    local function age(timestamp)
        return timestamp and string.format("%.1fs ago", math.max(0, now - timestamp)) or "Never"
    end
    if name then
        local key = iRC:NormalizeName(name)
        local position = self.positions[key]
        return {
            "Cached map position: " .. tostring(position ~= nil),
            "Last position received: " .. age(position and position.receivedAt),
            "Cached map ID: " .. tostring(position and position.mapId or "Unknown"),
            "Replaced by party/raid pin at last map refresh: " .. tostring(lastGroupedMembers[key] == true),
        }
    end
    return {
        "Position sharing enabled: " .. tostring(iRC:GetSettings().shareGuildMapPosition ~= false),
        "Map markers enabled: " .. tostring(iRC:GetSettings().showGuildMap ~= false),
        "Last position check: " .. age(positionStatus.checkedAt),
        "Position status: " .. positionStatus.state,
        "Last position accepted by transport: " .. age(positionStatus.acceptedAt),
        "Last safe map ID: " .. tostring(lastSentMapId or "Unknown"),
    }
end

local function isOutdoorPositionReadable()
    if iRC:IsSecretValue(GetInstanceInfo) or type(GetInstanceInfo) ~= "function" then return false, "Instance information unavailable." end
    local ok, _, instanceType = pcall(GetInstanceInfo)
    if not ok or iRC:IsSecretValue(instanceType) then return false, "Instance information unavailable." end
    return not instanceType or instanceType == "none", "Position sharing pauses inside instances."
end

local function broadcastCachedCombatPosition(force)
    if not enabled() then return recordPositionResult("Guild Map is disabled for this guild.") end
    if iRC:GetSettings().shareGuildMapPosition == false then return recordPositionResult("Personal position sharing is disabled.") end
    if not lastSentMapId or not lastSentXWire or not lastSentYWire then
        return recordPositionResult("Combat: waiting for the first safe position.")
    end
    local outdoor, reason = isOutdoorPositionReadable()
    if not outdoor then return recordPositionResult(reason) end
    local now = GetTime and GetTime() or 0
    if not force and now - (lastPositionSentAt or 0) < POSITION_HEARTBEAT then
        return recordPositionResult("Combat: cached position heartbeat is not due yet.")
    end
    -- Forever can protect live map coordinates during combat. Repeating the
    -- last successfully read position keeps the existing pin alive without
    -- accessing any protected map or unit-position values.
    local message = table.concat({
        "MAP_POS", POSITION_VERSION, tostring(lastSentMapId),
        tostring(lastSentXWire), tostring(lastSentYWire),
    }, "\t")
    local sent = iRC:SendAddonTraffic(iRC.Prefix, message, "GUILD")
    if sent then lastPositionSentAt = now end
    return recordPositionResult(sent and "Cached combat position accepted by transport." or "Cached combat position rejected by transport.", sent)
end

local function readCurrentPositionWire()
    if iRC:IsSecretValue(C_Map) or type(C_Map) ~= "table" then return nil, "Map API unavailable." end
    local getBestMap = C_Map.GetBestMapForUnit
    local getMapPosition = C_Map.GetPlayerMapPosition
    if iRC:IsSecretValue(getBestMap) or type(getBestMap) ~= "function"
        or iRC:IsSecretValue(getMapPosition) or type(getMapPosition) ~= "function" then return nil, "Map API unavailable." end
    local mapOK, mapId = pcall(getBestMap, "player")
    if not mapOK or iRC:IsSecretValue(mapId) or type(mapId) ~= "number" or mapId <= 0 then return nil, "Live map ID unavailable." end
    local positionOK, position = pcall(getMapPosition, mapId, "player")
    if not positionOK or iRC:IsSecretValue(position) or not position then return nil, "Live map position unavailable." end
    local getXY = position.GetXY
    if iRC:IsSecretValue(getXY) or type(getXY) ~= "function" then return nil, "Live coordinates unavailable." end
    local coordinatesOK, x, y = pcall(getXY, position)
    if not coordinatesOK or iRC:HasSecretValues(x, y)
        or type(x) ~= "number" or type(y) ~= "number"
        or x < 0 or x > 1 or y < 0 or y > 1 or (x == 0 and y == 0) then return nil, "Live coordinates unavailable." end
    return mapId, math.floor(x * 10000 + 0.5), math.floor(y * 10000 + 0.5)
end

function GuildMap:BroadcastPosition(force, postCombat)
    -- Keep the last safe position alive during combat, then read and send the
    -- current position once low-traffic mode ends.
    local protectedCombat = iRC:IsCombatTrafficBlocked()
    if iRC:IsLowTrafficMode() and not (postCombat and not protectedCombat) then
        if protectedCombat then
            positionDeferredDuringCombat = true
            postCombatPositionSent = nil
        elseif postCombatPositionSent then
            return false
        end
        positionDeferredGeneration = positionDeferredGeneration + 1
        local deferredGeneration = positionDeferredGeneration
        -- The eventual fallback is always forced so a long delay cannot be
        -- suppressed by the normal unchanged-position heartbeat window.
        iRC:DeferLowTraffic("traffic:guild-map-position", function()
            if deferredGeneration == positionDeferredGeneration then GuildMap:BroadcastPosition(true) end
        end)
        return broadcastCachedCombatPosition(force)
    end
    if not iRC:IsLowTrafficMode() then postCombatPositionSent = nil end
    if not enabled() then return recordPositionResult("Guild Map is disabled for this guild.") end
    if iRC:GetSettings().shareGuildMapPosition == false then return recordPositionResult("Personal position sharing is disabled.") end
    local outdoor, reason = isOutdoorPositionReadable()
    if not outdoor then return recordPositionResult(reason) end
    local mapId, xWire, yWire = readCurrentPositionWire()
    if not mapId then return recordPositionResult(xWire) end
    local now = GetTime and GetTime() or 0
    local unchanged = lastSentMapId == mapId and lastSentXWire == xWire and lastSentYWire == yWire
    if not force and unchanged and now - (lastPositionSentAt or 0) < POSITION_HEARTBEAT then
        return recordPositionResult("Position unchanged; heartbeat is not due yet.")
    end
    local message = table.concat({ "MAP_POS", POSITION_VERSION, tostring(mapId), tostring(xWire), tostring(yWire) }, "\t")
    local sent = iRC:SendAddonTraffic(iRC.Prefix, message, "GUILD")
    if sent then
        lastSentMapId, lastSentXWire, lastSentYWire = mapId, xWire, yWire
        lastPositionSentAt = now
        local layer = self:GetLocalLayer()
        if layer and layer.mapId == mapId then
            local layerSignature = tostring(layer.identityKey) .. ":" .. tostring(layer.number)
            if force or layerSignature ~= lastSentMapLayerSignature
                or now - (lastMapLayerSentAt or 0) >= 60 then
                local layerMessage = table.concat({
                    "MAP_LAYER", MAP_LAYER_VERSION, tostring(mapId), tostring(layer.number),
                    tostring(layer.serverId), tostring(layer.instanceId),
                }, "\t")
                if iRC:SendAddonTraffic(iRC.Prefix, layerMessage, "GUILD") then
                    lastSentMapLayerSignature, lastMapLayerSentAt = layerSignature, now
                end
            end
        end
    end
    return recordPositionResult(sent and "Current position accepted by transport." or "Current position rejected by transport.", sent)
end

function GuildMap:SchedulePosition(maximumDelay, minimumDelay, force)
    if positionSendPending then return false end
    if not C_Timer or not C_Timer.After then return self:BroadcastPosition() end
    positionSendPending = true
    minimumDelay = math.max(0, tonumber(minimumDelay) or 0)
    maximumDelay = math.max(minimumDelay, tonumber(maximumDelay) or 3)
    C_Timer.After(minimumDelay + math.random() * (maximumDelay - minimumDelay), function()
        positionSendPending = false
        GuildMap:BroadcastPosition(force)
    end)
    return true
end

local function scheduleNextPosition()
    if not C_Timer or not C_Timer.After then return end
    C_Timer.After(POSITION_UPDATE_INTERVAL, function()
        GuildMap:BroadcastPosition()
        GuildMap:Cleanup()
        scheduleNextPosition()
    end)
end

-- Blizzard map integration and lifecycle ----------------------------------

local function initializeMap()
    if mapInitialized or not WorldMapFrame or not WorldMapFrame.ScrollContainer
        or type(WorldMapFrame.GetMapID) ~= "function"
        or type(WorldMapFrame.HookScript) ~= "function"
        or type(WorldMapFrame.ScrollContainer.HookScript) ~= "function" then return end
    mapInitialized = true
    hookGroupMemberTooltip()
    local openMapAPI = _G.OpenMapAPI
    if not openMapCallbacksRegistered and type(openMapAPI) == "table"
        and type(openMapAPI.RegisterCallback) == "function" then
        local function refreshOpenMapPins()
            lastOpenMapCanvasScale = nil
            GuildMap:UpdatePins(true)
        end
        local stitchedOK = pcall(openMapAPI.RegisterCallback, GuildMap,
            "OpenMap_StitchedChanged", refreshOpenMapPins)
        local viewOK = pcall(openMapAPI.RegisterCallback, GuildMap,
            "OpenMap_ViewChanged", refreshOpenMapPins)
        openMapCallbacksRegistered = stitchedOK and viewOK
    end
    local function addLabelOutline(label)
        local fontFile, fontSize = label:GetFont()
        if fontFile and fontSize then label:SetFont(fontFile, fontSize, "OUTLINE") end
    end
    -- Forever's WorldMapFrame is a MapCanvas and must be allowed to finish
    -- building its own children without addon-owned controls being attached to
    -- it. Keep iRC's settings in an independent overlay anchored to the map.
    mapControls = CreateFrame("Frame", "iRCGuildMapControls", UIParent)
    mapControls:SetSize(280, 70)
    mapControls:SetPoint("TOPRIGHT", WorldMapFrame.ScrollContainer, "TOPRIGHT", -12, -12)
    mapControls:SetFrameStrata("FULLSCREEN_DIALOG")
    mapControls:SetFrameLevel((WorldMapFrame:GetFrameLevel() or 0) + 30)
    mapControls:SetClampedToScreen(true)
    mapControls:Hide()

    local toggle = CreateFrame("CheckButton", "iRCGuildMapToggle", mapControls, "UICheckButtonTemplate")
    toggle:SetSize(22, 22)
    toggle:SetPoint("TOPRIGHT", mapControls, "TOPRIGHT", 0, 0)
    toggle.label = toggle:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    toggle.label:SetPoint("RIGHT", toggle, "LEFT", -2, 0)
    toggle.label:SetText("iRC: Share my Pos.")
    addLabelOutline(toggle.label)
    toggle:SetScript("OnClick", function(self)
        iRC:GetSettings().shareGuildMapPosition = self:GetChecked() and true or false
        if self:GetChecked() then GuildMap:SchedulePosition(0.5, 0, true) end
        if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
    end)
    local showToggle = CreateFrame("CheckButton", "iRCGuildMapShowToggle", mapControls, "UICheckButtonTemplate")
    showToggle:SetSize(22, 22)
    showToggle:SetPoint("TOPRIGHT", toggle, "BOTTOMRIGHT", 0, -2)
    showToggle.label = showToggle:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    showToggle.label:SetPoint("RIGHT", showToggle, "LEFT", -2, 0)
    showToggle.label:SetText("iRC: Show Guild Members")
    addLabelOutline(showToggle.label)
    showToggle:SetScript("OnClick", function(self)
        GuildMap:SetShown(self:GetChecked() and true or false)
        if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
    end)
    if layerPanelAvailable then
        mapControls.layerLabel = mapControls:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        mapControls.layerLabel:SetPoint("TOPRIGHT", showToggle, "BOTTOMRIGHT", 0, -3)
        mapControls.layerLabel:SetWidth(270)
        mapControls.layerLabel:SetJustifyH("RIGHT")
        mapControls.layerLabel:SetWordWrap(false)
        addLabelOutline(mapControls.layerLabel)
    end
    local function updateToggle()
        local visible = enabled() and WorldMapFrame:IsShown()
        mapControls:SetShown(visible)
        toggle:SetShown(visible)
        toggle:SetChecked(iRC:GetSettings().shareGuildMapPosition ~= false)
        showToggle:SetShown(visible)
        showToggle:SetChecked(iRC:GetSettings().showGuildMap ~= false)
        GuildMap:UpdateLocalLayerDisplay()
    end
    GuildMap.UpdateToggle = updateToggle
    WorldMapFrame.ScrollContainer:HookScript("OnMouseWheel", function() GuildMap:UpdatePins(true) end)
    WorldMapFrame:HookScript("OnUpdate", function(self)
        local displayedMapId = self:GetMapID()
        if displayedMapId ~= lastDisplayedMapId then
            lastDisplayedMapId = displayedMapId
            GuildMap:UpdatePins(true)
        end
        local scale = openMapCanvasScale()
        if not scale then
            lastOpenMapCanvasScale = nil
            return
        end
        if lastOpenMapCanvasScale and math.abs(scale - lastOpenMapCanvasScale) <= 0.0001 then return end
        local now = GetTime and GetTime() or 0
        if now - lastOpenMapRefreshAt < OPEN_MAP_REFRESH_INTERVAL then return end
        lastOpenMapCanvasScale = scale
        lastOpenMapRefreshAt = now
        GuildMap:UpdatePins(true)
    end)
    WorldMapFrame:HookScript("OnShow", function()
        updateToggle()
        GuildMap:RefreshLocalLayerEvidence()
        -- Incoming positions update pins immediately. This slower ticker
        -- expires stale pins and stale local layer observations while open.
        if not mapTicker and C_Timer and C_Timer.NewTicker then
            mapTicker = C_Timer.NewTicker(15, function()
                GuildMap:UpdatePins()
                GuildMap:UpdateLocalLayerDisplay()
            end)
        end
        lastDisplayedMapId = WorldMapFrame:GetMapID()
        GuildMap:UpdatePins(true)
        GuildMap:UpdatePins()
        GuildMap:SchedulePosition(0.5, 0, true)
    end)
    WorldMapFrame:HookScript("OnHide", function()
        hidePinMenu()
        if mapControls then mapControls:Hide() end
        if mapTicker then mapTicker:Cancel(); mapTicker = nil end
        lastOpenMapCanvasScale = nil
        for name in pairs(GuildMap.pins) do clearPin(name) end
    end)
    updateToggle()
    -- When initialization was deferred from the first OnShow, the normal
    -- OnShow hook above was not installed in time for that same opening.
    if WorldMapFrame:IsShown() then
        GuildMap:RefreshLocalLayerEvidence()
        if not mapTicker and C_Timer and C_Timer.NewTicker then
            mapTicker = C_Timer.NewTicker(15, function()
                GuildMap:UpdatePins()
                GuildMap:UpdateLocalLayerDisplay()
            end)
        end
        lastDisplayedMapId = WorldMapFrame:GetMapID()
        GuildMap:UpdatePins(true)
        GuildMap:UpdatePins()
        GuildMap:SchedulePosition(0.5, 0, true)
    end
end

local function scheduleMapInitialization()
    if mapInitialized or mapInitializationPending then return end
    mapInitializationPending = true
    local function finish()
        mapInitializationPending = false
        initializeMap()
    end
    -- Forever loads the map canvas lazily. Waiting one frame prevents iRC from
    -- touching WorldMapFrame while Blizzard is still applying its mixins.
    if C_Timer and C_Timer.After then
        C_Timer.After(0, finish)
    else
        finish()
    end
end

local function armMapInitialization()
    if mapInitialized or mapInitializationArmed or not WorldMapFrame
        or type(WorldMapFrame.HookScript) ~= "function" then return end
    mapInitializationArmed = true
    -- Do not build iRC's map controls during PLAYER_LOGIN on a UI reload.
    -- At that point Forever has created WorldMapFrame but may not have
    -- completed its internal map-canvas state. OnShow runs only after
    -- Blizzard has safely finished opening the map.
    WorldMapFrame:HookScript("OnShow", function()
        scheduleMapInitialization()
    end)
end

function GuildMap:SetShown(enabledValue)
    iRC:GetSettings().showGuildMap = enabledValue and true or false
    if self.UpdateToggle then self.UpdateToggle() end
    self:UpdatePins(true)
end

function GuildMap:SetPinSize(value)
    value = math.max(5, math.min(15, math.floor(tonumber(value) or DEFAULT_PIN_SIZE)))
    iRC:GetSettings().guildMapPinSize = value
    self:UpdatePins(true)
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("GROUP_ROSTER_UPDATE")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
if layerPanelAvailable then
    frame:RegisterEvent("PLAYER_TARGET_CHANGED")
    frame:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
    frame:RegisterEvent("NAME_PLATE_UNIT_ADDED")
    if not C_EventUtils or not C_EventUtils.IsEventValid or C_EventUtils.IsEventValid("SHARD_TRANSFER") then
        frame:RegisterEvent("SHARD_TRANSFER")
    end
end
local foreverUnitEvents = {
    PLAYER_SOFT_INTERACT_CHANGED = "softinteract",
    PLAYER_SOFT_FRIEND_CHANGED = "softfriend",
    PLAYER_SOFT_ENEMY_CHANGED = "softenemy",
    GOSSIP_SHOW = "npc",
    MERCHANT_SHOW = "npc",
}
if foreverActions then
    for _, event in ipairs({ "GROUP_LEFT", "GROUP_JOINED", "PARTY_INVITE_REQUEST", "PARTY_INVITE_CANCEL" }) do
        if not C_EventUtils or not C_EventUtils.IsEventValid or C_EventUtils.IsEventValid(event) then
            frame:RegisterEvent(event)
        end
    end
end
if foreverReader then
    if not C_EventUtils or not C_EventUtils.IsEventValid or C_EventUtils.IsEventValid("PLAYER_CONTROL_GAINED") then
        frame:RegisterEvent("PLAYER_CONTROL_GAINED")
    end
    for event in pairs(foreverUnitEvents) do
        if not C_EventUtils or not C_EventUtils.IsEventValid or C_EventUtils.IsEventValid(event) then
            frame:RegisterEvent(event)
        end
    end
end
frame:RegisterEvent("CHAT_MSG_ADDON")
local layerScanGeneration = 0
local function scheduleLayerEvidenceRefresh(delay)
    if not layerPanelAvailable then return end
    if not C_Timer or not C_Timer.After then
        GuildMap:RefreshLocalLayerEvidence()
        return
    end
    local generation = layerScanGeneration
    C_Timer.After(delay or 0, function()
        if generation == layerScanGeneration then GuildMap:RefreshLocalLayerEvidence() end
    end)
end

local function restartForeverLayerReading(reason)
    local visible = shouldShowLayerPanel()
    local mapID = currentPlayerMapId()
    local now = GetTime()
    if foreverReader:UsesSessionRecognition() then
        local inInstance = safeGroupValue(IsInInstance) == true
        local travelling = safeGroupValue(UnitOnTaxi, "player") == true
        if inInstance or not visible or travelling then
            -- End the previous visit even when the display is hidden or the
            -- player is flying. Do not allocate numbers for passing maps.
            if inInstance or (mapID and foreverReader.mapId and mapID ~= foreverReader.mapId) then
                foreverReader:Reset(nil, now, "leave")
            end
        else
            foreverReader:Reset(mapID, now, reason)
        end
    else
        foreverReader:Reset(visible and mapID or nil, now, reason)
    end
    GuildMap:UpdateLocalLayerDisplay()
    layerScanGeneration = layerScanGeneration + 1
    if shouldShowLayerPanel() then
        scheduleLayerEvidenceRefresh(reason == "transfer" and 3.2 or 1.2)
        scheduleLayerEvidenceRefresh(8.2)
        if foreverReader:UsesSessionRecognition() then scheduleLayerEvidenceRefresh(12.2) end
    end
end

local function refreshGroupRoster()
    layerGroupUpdateDeferred = nil
    GuildMap:RefreshLayerGroup()
    queryNewLayerGroup()
    if not iRC:IsForeverClient() or not layerScanBlockedByCombat() then
        for name in pairs(groupedMembers()) do clearPin(name) end
    end
    GuildMap:UpdatePins()
end

frame:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        if initialized then return end
        initialized = true
        GuildMap:RefreshLayerGroup()
        if layerPanelAvailable then
            initializeLayerPanel()
            GuildMap:UpdateLocalLayerDisplay()
            if foreverReader and foreverReader:UsesSessionRecognition() and not layerPanelTicker and C_Timer and C_Timer.NewTicker then
                layerPanelTicker = C_Timer.NewTicker(20, function()
                    local now = GetTime()
                    local changed = foreverReader:PruneHistory(now)
                    if foreverActions then foreverActions:PruneExpired(now) end
                    if not canReadForeverLayer() then
                        if shouldShowLayerPanel() and layerScanBlockedByCombat()
                            and safeGroupValue(UnitOnTaxi, "player") ~= true then
                            -- Retain the current visit during long fights without reading NPCs.
                            local mapID = currentPlayerMapId()
                            if mapID and mapID == foreverReader.mapId then
                                changed = foreverReader:Reset(mapID, now, "zone") or changed
                            end
                        end
                        if changed and shouldShowLayerPanel() then GuildMap:UpdateLocalLayerDisplay() end
                        return
                    end
                    local mapID = currentPlayerMapId()
                    local mapChanged = foreverReader:Reset(mapID, now, "zone")
                    local reading = foreverReader:GetReading(mapID)
                    if changed or mapChanged or not reading then GuildMap:UpdateLocalLayerDisplay() end
                    if not reading or reading.provisional then GuildMap:RefreshLocalLayerEvidence() end
                end)
            elseif not foreverReader and not layerPanelTicker and C_Timer and C_Timer.NewTicker then
                layerPanelTicker = C_Timer.NewTicker(15, function()
                    broadcastLayerTransition()
                    GuildMap:UpdateLocalLayerDisplay()
                end)
            end
        end
        if C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded("Blizzard_WorldMap") then armMapInitialization() end
        GuildMap:SchedulePosition(1.5, 0.5, true)
        scheduleNextPosition()
    elseif event == "ADDON_LOADED" then
        local loadedAddon = ...
        if loadedAddon == "Blizzard_WorldMap" then armMapInitialization() end
        if foreverActions and loadedAddon == iRC.Name then foreverActions:RegisterPrefix() end
        if foreverActions and loadedAddon == "LayerSwap" and layerPanel then GuildMap:UpdateLocalLayerDisplay() end
    elseif event == "PLAYER_ENTERING_WORLD" then
        if foreverActions then foreverActions:ScheduleHostOffAtLogin(...) end
        if foreverReader then
            restartForeverLayerReading("world")
        else
            GuildMap:ClearLocalLayer()
            scheduleLayerEvidenceRefresh(0.5)
            scheduleLayerEvidenceRefresh(1.5)
        end
    elseif event == "PLAYER_CONTROL_GAINED" then
        if foreverReader then restartForeverLayerReading("zone") end
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        if foreverReader then
            restartForeverLayerReading("zone")
        else
            GuildMap:ClearLocalLayer()
            scheduleLayerEvidenceRefresh(0.5)
            scheduleLayerEvidenceRefresh(1.5)
        end
        -- If the map is open, swap to already cached locations immediately;
        -- the outgoing live-position update remains separately throttled.
        GuildMap:UpdatePins(true)
        GuildMap:SchedulePosition(0.5, 0, true)
    elseif event == "SHARD_TRANSFER" then
        if foreverActions then
            foreverActions:OnShardTransfer()
            foreverActions:ScheduleHostOffAfterShard()
        end
        if foreverReader then
            restartForeverLayerReading("transfer")
        else
            GuildMap:ClearLocalLayer(true)
            layerTransitionBroadcastPending = true
            broadcastLayerTransition()
            scheduleLayerEvidenceRefresh(0.5)
            scheduleLayerEvidenceRefresh(1.5)
            scheduleLayerEvidenceRefresh(3)
        end
    elseif event == "PLAYER_TARGET_CHANGED" then
        GuildMap:ObserveLocalLayer("target", "target")
        if foreverActions then foreverActions:CompareHover("target") end
    elseif event == "UPDATE_MOUSEOVER_UNIT" then
        GuildMap:ObserveLocalLayer("mouseover", "mouseover")
        if foreverActions then foreverActions:CompareHover("mouseover") end
    elseif event == "NAME_PLATE_UNIT_ADDED" then
        local unit = ...
        GuildMap:ObserveLocalLayer(unit, "nameplate")
    elseif foreverReader and foreverUnitEvents[event] then
        GuildMap:ObserveLocalLayer(foreverUnitEvents[event], event)
    elseif event == "PLAYER_REGEN_ENABLED" then
        if foreverActions then foreverActions:RecheckHostOffAfterShard() end
        if layerGroupRefreshPending then GuildMap:RefreshLayerGroup() end
        if positionDeferredDuringCombat then
            positionDeferredDuringCombat = nil
            -- Combat is over, so live map coordinates are safe again. Bypass
            -- the short low-traffic cooldown and immediately replace the
            -- cached combat heartbeat with the player's current position.
            local function sendFreshPosition()
                if GuildMap:BroadcastPosition(true, true) then
                    iRC:DebugMsg("Guild map sent the delayed position immediately after combat.", 3)
                    -- The immediate send succeeded; invalidate the delayed
                    -- fallback so it cannot send the same position twice.
                    postCombatPositionSent = true
                    positionDeferredGeneration = positionDeferredGeneration + 1
                else
                    iRC:DebugMsg("Guild map position was not ready after combat; the delayed retry remains queued.", 3)
                end
            end
            if C_Timer and C_Timer.After then
                C_Timer.After(0, sendFreshPosition)
            else
                sendFreshPosition()
            end
        end
        broadcastLayerTransition()
        if pendingLocalLayer then
            local candidate = pendingLocalLayer
            candidate.waitingForCombat = nil
            if candidate.requestedAssignment then
                finalizeLocalLayerAssignment(candidate.token)
            else
                continueLocalLayerAssignment(candidate.token)
            end
        else
            GuildMap:RefreshLocalLayerEvidence()
        end
        queryNewLayerGroup()
    elseif event == "PARTY_INVITE_REQUEST" and foreverActions then
        local name = ...
        local guid, questSession = select(8, ...)
        foreverActions:OnPartyInvite(name, guid, questSession)
    elseif event == "PARTY_INVITE_CANCEL" and foreverActions then
        foreverActions:OnPartyInviteCancelled()
    elseif event == "GROUP_JOINED" and foreverActions then
        foreverActions:OnGroupJoined(...)
    elseif event == "GROUP_LEFT" and foreverActions then
        foreverActions:OnGroupLeft(...)
    elseif event == "GROUP_ROSTER_UPDATE" then
        if foreverActions then foreverActions:RecheckHostOffAfterShard() end
        if iRC.DeferPvPRosterCheck and iRC:DeferPvPRosterCheck("guild-map", refreshGroupRoster) then
            -- Trust the refreshed roster only after inspecting its current membership.
            layerGroupUpdateDeferred, layerGroup.valid = true, false
        else
            refreshGroupRoster()
        end
    elseif event == "CHAT_MSG_ADDON" then
        local prefix, message, distribution, sender = ...
        if iRC:HasSecretValues(prefix, message, distribution, sender) then return end
        if foreverActions and prefix == foreverActions.prefix then
            foreverActions:Receive(message, distribution, sender)
            return
        end
        if prefix ~= iRC.Prefix or not enabled() or not iRC:IsGuildMemberName(sender)
            or iRC:NormalizeName(sender) == iRC:NormalizeName(iRC:GetPlayerName()) then return end
        if not iRC:AcceptIncomingAddonTraffic(prefix, message, distribution, sender, "guild-map") then return end
        local layerVersion, layerMapId, layerNumber, layerServerId, layerInstanceId = tostring(message or "")
            :match("^MAP_LAYER\t([^\t]+)\t(%d+)\t(%d+)\t(%d+)\t(%d+)$")
        if layerVersion then
            if iRC.LayerDetectionUnavailable then return end
            layerMapId, layerNumber = tonumber(layerMapId), tonumber(layerNumber)
            layerServerId, layerInstanceId = tonumber(layerServerId), tonumber(layerInstanceId)
            local identity = iRC.LayerRegistry:MakeKey(layerServerId, layerInstanceId, layerMapId)
            if layerVersion ~= MAP_LAYER_VERSION or not identity
                or not layerNumber or layerNumber < 1 or layerNumber > 99 then return end
            local senderKey = iRC:NormalizeName(sender)
            local entry = layerUsers[senderKey] or {}
            if entry.mapId ~= layerMapId or entry.serverId ~= layerServerId or entry.instanceId ~= layerInstanceId
                or entry.transitioning or entry.stale then
                entry.zoneUID, entry.serverId, entry.instanceId, entry.layerSwapId = nil, nil, nil, nil
                savedLayerUsers()[senderKey] = nil
            end
            entry.serverId, entry.instanceId, entry.identityKey = layerServerId, layerInstanceId, identity
            local canonicalNumber = getAssignedLayerNumber(nil, layerServerId, layerInstanceId, layerMapId)
            entry.name, entry.mapId, entry.number = sender, layerMapId, canonicalNumber or layerNumber
            entry.seenAt = GetTime and GetTime() or 0
            entry.transitioning, entry.transitioningUntil, entry.stale = nil, nil, nil
            layerUsers[senderKey] = entry
            saveLayerUser(senderKey, entry)
            if canonicalNumber then
                normalizeLayerUsers(entry.zoneUID, entry.serverId, entry.instanceId, layerMapId, canonicalNumber)
            end
            GuildMap:UpdatePins(true)
            return
        end
        local version, mapId, xWire, yWire = tostring(message or ""):match("^MAP_POS\t([^\t]+)\t(%d+)\t(%d+)\t(%d+)$")
        mapId, xWire, yWire = tonumber(mapId), tonumber(xWire), tonumber(yWire)
        if version ~= POSITION_VERSION or not mapId or not xWire or not yWire or xWire > 10000 or yWire > 10000 then return end
        GuildMap.positions[iRC:NormalizeName(sender)] = {
            name = sender, mapId = mapId, x = xWire / 10000, y = yWire / 10000, receivedAt = GetTime(),
        }
        if iRC.RecordRelayReceipt then iRC:RecordRelayReceipt("guildMap", sender, sender) end
        GuildMap:UpdatePins()
    end
end)
