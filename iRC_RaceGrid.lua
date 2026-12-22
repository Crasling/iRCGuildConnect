local _, private = ...
local iRC = private and private.iRC
if not iRC then return end

-- Public guild directory, cache exchange, admin probe, and layer routing
--
-- These data families share the hidden iRCComms channel but use independent
-- prefixes and wire versions. Updating one route therefore does not force an
-- unrelated protocol migration.

local RaceGrid = {}
iRC.RaceGrid = RaceGrid

local GRID_PREFIX = "iRCGridV1"
local LAYER_PREFIX = "iRCLayerV1"
local ADMIN_PREFIX = "iRCAdminV1"
local CHANNEL_NAME = "iRCCommsV1"
local WIRE_VERSION = tostring(iRC.GridWireVersion or "8")
local LAYER_WIRE_VERSION = tostring(iRC.LayerWireVersion or "8")
local ADMIN_WIRE_VERSION = tostring(iRC.AdminWireVersion or "6")
local PACKET_PROTOCOLS = {
    GUILD_REPORT = { prefix = GRID_PREFIX, version = WIRE_VERSION },
    GUILD_DESC = { prefix = GRID_PREFIX, version = WIRE_VERSION },
    GUILD_CLASS_BREAKDOWN = { prefix = GRID_PREFIX, version = WIRE_VERSION },
    CACHE_REQUEST = { prefix = GRID_PREFIX, version = WIRE_VERSION },
    CACHE_OFFER = { prefix = GRID_PREFIX, version = WIRE_VERSION },
    CACHE_GET = { prefix = GRID_PREFIX, version = WIRE_VERSION },
    CACHE_DATA = { prefix = GRID_PREFIX, version = WIRE_VERSION },
    ADMIN_PRESENCE_REQUEST = { prefix = ADMIN_PREFIX, version = ADMIN_WIRE_VERSION },
    ADMIN_PRESENCE_RESPONSE = { prefix = ADMIN_PREFIX, version = ADMIN_WIRE_VERSION },
    LAYER_STATE = { prefix = LAYER_PREFIX, version = LAYER_WIRE_VERSION },
    LAYER_QUERY = { prefix = LAYER_PREFIX, version = LAYER_WIRE_VERSION },
    LAYER_BOOK = { prefix = LAYER_PREFIX, version = LAYER_WIRE_VERSION },
    LAYER_MISSING = { prefix = LAYER_PREFIX, version = LAYER_WIRE_VERSION },
    LAYER_TRANSITION = { prefix = LAYER_PREFIX, version = LAYER_WIRE_VERSION },
}
local PREFIX_SCOPES = {
    [GRID_PREFIX] = "race-grid",
    [LAYER_PREFIX] = "race-layer",
    [ADMIN_PREFIX] = "race-admin",
}
if iRC.LayerDetectionUnavailable then PREFIX_SCOPES[LAYER_PREFIX] = nil end

-- Protocol validation and channel transport --------------------------------

local function validatePacketProtocol(prefix, message, sender, distribution)
    local packetKind, packetVersion = tostring(message or ""):match("^([A-Z][A-Z0-9_]*)\t([^\t]*)")
    local protocol = PACKET_PROTOCOLS[packetKind]
    if not protocol then return true end
    if prefix == protocol.prefix and packetVersion == protocol.version then
        if prefix ~= GRID_PREFIX or iRC:IsGuildDirectoryPacketSupported(message) then return true end
        iRC:DebugMsg("Ignored guild report traffic from " .. tostring(sender) .. ": origin is missing or belongs to another game/region.", 3)
        return false
    end
    iRC:DebugMsg(string.format("Ignored %s from %s via %s/%s: protocol %s, expected %s/%s.",
        tostring(packetKind), tostring(sender), tostring(distribution), tostring(prefix),
        tostring(packetVersion or "missing"), protocol.prefix, protocol.version), 3)
    return false
end
local REPORT_SCHEMA = 6
local REPORT_INTERVAL = 120
local REFRESH_COOLDOWN = 300
local STALE_AFTER = 900
local REPORT_MAX_AGE = 15 * 86400
-- Ignore repeat public broadcasts briefly after refreshing the same guild.
-- Cache selection no longer uses this window, but the live channel receiver does.
local RECENT_REPORT_WINDOW = 60
local CACHE_REQUEST_WINDOW = 5
local CACHE_OPEN_REQUEST_COOLDOWN = 30
local CACHE_TRANSFER_TIMEOUT = 15
local MAX_CACHE_REQUEST_LIFETIME = 300
local CACHE_CHUNK_SIZE = 100
local MAX_CHANNEL_PAYLOAD = 1024
local MAX_CACHE_PARTS = 32
local MAX_CACHE_PACKAGES = 32
local CHANNEL_PACKAGE_DEDUP_WINDOW = 60
local CHANNEL_PACKAGE_WAIT_NOTICE = 60
local CHANNEL_PACKAGE_LIFETIME = 300
local cacheUpdatingUntil = 0
local lastCacheOpenRequestAt
local channelJoinReady = false
local channelJoinStartedAt = 0
local channelJoinGeneration = 0

local function cacheTime()
    return GetTime()
end

local function setCacheUpdating(active)
    cacheUpdatingUntil = active and (cacheTime() + CACHE_TRANSFER_TIMEOUT) or 0
end

function RaceGrid:IsCacheUpdating()
    return cacheUpdatingUntil > cacheTime()
end
local SEP = "\t"
local ALLIANCE_RACES = { HUMAN = true, DWARF = true, NIGHTELF = true, GNOME = true, DRAENEI = true }
local HORDE_RACES = { ORC = true, SCOURGE = true, TAUREN = true, TROLL = true, BLOODELF = true }
local NEUTRAL_RACES = { SKYBORNE = true }
local VALID_RACES = {}
for race in pairs(ALLIANCE_RACES) do VALID_RACES[race] = true end
for race in pairs(HORDE_RACES) do VALID_RACES[race] = true end
for race in pairs(NEUTRAL_RACES) do VALID_RACES[race] = true end

local function normalizeRaceToken(race)
    local token = tostring(race or ""):upper():gsub("%s+", "")
    if token == "UNDEAD" then token = "SCOURGE" end
    return VALID_RACES[token] and token or nil
end

local function registerPrefix(prefix)
    if not (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) then return false end
    if C_ChatInfo.IsAddonMessagePrefixRegistered then
        local checked, registered = pcall(C_ChatInfo.IsAddonMessagePrefixRegistered, prefix)
        if checked and registered then return true end
    end
    local registered, result = pcall(C_ChatInfo.RegisterAddonMessagePrefix, prefix)
    return registered and result ~= false
end

local function bytesToHex(value)
    return tostring(value or ""):gsub(".", function(character)
        return string.format("%02x", string.byte(character))
    end)
end

local function send(prefix, message, distribution, target)
    if iRC.IsChatMessagingLocked and iRC:IsChatMessagingLocked() then return false end
    if prefix == LAYER_PREFIX and distribution == "CHANNEL" then return false end
    if prefix == GRID_PREFIX then
        local scope = iRC:GetGuildDirectoryScope()
        if not scope then return false end
        local tagged = message:match("\t@([%w%-]+)$")
        if tagged and tagged ~= scope then return false end
        if not tagged then message = message .. SEP .. "@" .. scope end
    end
    if distribution == "CHANNEL" then
        local id = GetChannelName and GetChannelName(target)
        if iRC:IsSecretValue(id) or type(id) ~= "number" or id <= 0
            or #message > MAX_CHANNEL_PAYLOAD then return false end
        if not SendChatMessage then return false end
        local hex = bytesToHex(message)
        local single = prefix .. ":" .. hex
        if #single <= 255 then
            local called = pcall(SendChatMessage, single, "CHANNEL", nil, id)
            if called then iRC:RecordTrafficBytes("out", #single, prefix, "CHANNEL") end
            if called and message:match("^GUILD_REPORT") then iRC:DebugMsg(iRC:Text("RACEGRID_PACKAGE_SENDING", 1, 1), 3) end
            return called
        end

        local messageId = string.format("%x", math.floor(GetTime() * 1000) % 0xFFFFFF)
        local chunkSize = 210
        local total = math.ceil(#hex / chunkSize)
        for part = 1, total do
            local chunk = hex:sub((part - 1) * chunkSize + 1, part * chunkSize)
            local wire = table.concat({ prefix, "C", messageId, part, total, chunk }, ":")
            local called = pcall(SendChatMessage, wire, "CHANNEL", nil, id)
            if not called then return false end
            iRC:RecordTrafficBytes("out", #wire, prefix, "CHANNEL")
            iRC:DebugMsg(iRC:Text("RACEGRID_PACKAGE_SENDING", part, total), 3)
        end
        return true
    end
    if #message > 255 then return false end
    return iRC:SendAddonTraffic(prefix, message, distribution, target)
end

local function split(message)
    local fields = {}
    for value in (tostring(message or "") .. SEP):gmatch("(.-)" .. SEP) do fields[#fields + 1] = value end
    local protocol = PACKET_PROTOCOLS[fields[1]]
    if protocol and protocol.prefix == GRID_PREFIX then
        local scope = fields[#fields]:match("^@([%w%-]+)$")
        if scope then fields.serverRuleset = scope; table.remove(fields) end
    end
    return fields
end

local function fullNameKey(name)
    return iRC:NormalizeName(name)
end

local ownGuildRoster, ownGuildKey, ownGuildSenders = nil, nil, {}
local function isOwnGuildSender(sender)
    if not iRC.GetGuildRosterSnapshot or not iRC.GetGuildKey then return false end
    local guildKey = iRC:GetGuildKey()
    if not guildKey then return false end
    local roster = iRC:GetGuildRosterSnapshot()
    if roster ~= ownGuildRoster or guildKey ~= ownGuildKey then
        ownGuildRoster, ownGuildKey, ownGuildSenders = roster, guildKey, {}
        for _, member in ipairs(roster) do
            if member.name then ownGuildSenders[iRC:NormalizeName(member.name)] = true end
        end
    end
    return ownGuildSenders[iRC:NormalizeName(sender)] == true
end

function RaceGrid:IsOwnGuildMember(name)
    return isOwnGuildSender(name)
end

local function validNumber(value, minimum, maximum, preserveFraction)
    value = tonumber(value)
    if not value or value ~= value or value < minimum or value > maximum then return nil end
    return preserveFraction and value or math.floor(value)
end

-- Optional report detail. A missing field means the sender has not reported
-- races; UNKNOWN accounts for roster members whose race is unavailable.
local REPORT_RACES = { "HUMAN", "DWARF", "NIGHTELF", "GNOME", "ORC", "SCOURGE", "TAUREN", "TROLL",
    "SKYBORNE", "DRAENEI", "BLOODELF", "UNKNOWN" }
local function serializeRaces(counts)
    if type(counts) ~= "table" then return "" end
    local fields = {}
    for _, race in ipairs(REPORT_RACES) do fields[#fields + 1] = tostring(counts[race] or 0) end
    return table.concat(fields, ",")
end

local function parseRaces(value, members)
    if value == nil or value == "" then return nil, true end
    if type(value) ~= "string" or #value > 100 then return nil, false end
    local counts, total, index = {}, 0, 0
    for field in (value .. ","):gmatch("(.-),") do
        index = index + 1
        local count = tonumber(field)
        if not REPORT_RACES[index] or not count or count ~= count or count < 0
            or count > members or count % 1 ~= 0 then return nil, false end
        counts[REPORT_RACES[index]], total = count, total + count
    end
    if index ~= #REPORT_RACES or total ~= members then return nil, false end
    return counts, true
end

local function normalizeGuildName(name)
    return string.lower((tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")))
end

local function isOlympusMuteAddonLoaded()
    if not C_AddOns or not C_AddOns.IsAddOnLoaded then return false end
    -- OlympusMute is the published addon name. Keep the development aliases
    -- accepted as well; the lookup is repeated so either addon may load later.
    return C_AddOns.IsAddOnLoaded("OlympusMute") == true
        or C_AddOns.IsAddOnLoaded("olumpysmuteaddon") == true
        or C_AddOns.IsAddOnLoaded("OlympusMuteAddon") == true
end

local function isMutedOlympusGuild(guildName)
    return isOlympusMuteAddonLoaded() and normalizeGuildName(guildName):find("olympus", 1, true) ~= nil
end

local function payloadChecksum(value)
    local first, second = 1, 0
    for index = 1, #value do
        first = (first + value:byte(index)) % 65521
        second = (second + first) % 65521
    end
    return string.format("%04x%04x", second, first)
end

-- Server-wide report cache and activity samples ----------------------------

local function getServerStore(origin)
    local scope = origin
    if not scope then
        if RaceGrid.CheckRuleset then scope = RaceGrid:CheckRuleset() else scope = iRC:GetGuildDirectoryScope() end
    end
    local realm
    if iRC:IsForeverClient() then
        realm = "Forever"
    else
        realm = GetNormalizedRealmName and GetNormalizedRealmName() or (GetRealmName and GetRealmName()) or "Unknown"
    end
    local serverKey = string.lower(tostring(realm):gsub("%s+", ""))
    if not scope then return { guildReports = {}, guildActivity = {} } end
    -- Old unlabelled caches may contain several rulesets. Preserve them under
    -- their old key, but never guess which ruleset should inherit those guilds.
    serverKey = serverKey .. ":" .. scope
    iRCDB = iRCDB or {}
    iRCDB.globalRaceGrid = iRCDB.globalRaceGrid or {}
    iRCDB.globalRaceGrid.servers = iRCDB.globalRaceGrid.servers or {}
    local store = iRCDB.globalRaceGrid.servers[serverKey]
    if not store then
        store = { guildReports = {} }
        iRCDB.globalRaceGrid.servers[serverKey] = store
    end
    -- Cached reports are user data gathered from other guilds. A schema bump
    -- must never erase the complete cache; older records are validated and
    -- filled with safe defaults by the normal read/render path instead.
    store.reportSchema = REPORT_SCHEMA
    store.guildReports = store.guildReports or {}
    store.guildActivity = store.guildActivity or {}
    return store
end

local function reportKey(guildName, serverName)
    local key = normalizeGuildName(guildName)
    -- Forever exposes internal realm labels that can differ between members
    -- of one guild. Its server ruleset scope supplies the shared context.
    if iRC:IsForeverClient() then return key end
    return serverName and serverName ~= "" and key .. "@" .. serverName:lower() or key
end

function RaceGrid:GetReportIdentity(report)
    return tostring(report.serverRuleset or "") .. ":" .. reportKey(report.guildName, report.serverName)
end

local function preserveKnownGuildRules(report, known)
    if not known or known.rulesKnown ~= true or type(known.rules) ~= "table" then return end
    local knownAt = tonumber(known.rulesSnapshotAt) or tonumber(known.timestamp) or 0
    local currentAt = tonumber(report.rulesSnapshotAt) or tonumber(report.timestamp) or 0
    if report.rulesKnown == true and (not report.rulesInherited or knownAt <= currentAt) then return end
    report.rules = {}
    for key, value in pairs(known.rules) do report.rules[key] = value end
    report.rulesKnown, report.rulesInherited, report.rulesSnapshotAt = true, true, knownAt
    if report.rules.raceLock == true then report.race = known.race end
end

local function directoryReports()
    local currentScope = iRC:GetGuildDirectoryContext()
    if not currentScope then return {} end
    getServerStore()
    local reports, seen = {}, {}
    local stores = iRCDB and iRCDB.globalRaceGrid and iRCDB.globalRaceGrid.servers or {}
    for _, store in pairs(stores) do
        for _, report in pairs(store.guildReports or {}) do
            if type(report) == "table" and iRC:IsGuildDirectoryScopeSupported(report.serverRuleset, currentScope) then
                local key = RaceGrid:GetReportIdentity(report)
                if not seen[key] or (tonumber(report.timestamp) or 0) > (tonumber(seen[key].timestamp) or 0) then
                    preserveKnownGuildRules(report, seen[key])
                    seen[key] = report
                else
                    preserveKnownGuildRules(seen[key], report)
                end
            end
        end
    end
    for _, report in pairs(seen) do reports[#reports + 1] = report end
    return reports
end

local function recordGuildActivity(guildName, onlinePlayers, scope, serverName)
    local activity = getServerStore(scope).guildActivity
    local key, now = reportKey(guildName, serverName), time()
    local samples = activity[key]
    if type(samples) ~= "table" then
        samples = {}
        activity[key] = samples
    end
    local retained, bucketIndex = {}, {}
    local cutoff = now - 86400
    for _, sample in ipairs(samples) do
        local timestamp = type(sample) == "table" and tonumber(sample.timestamp) or 0
        if timestamp >= cutoff then
            local bucket = math.floor(timestamp / 3600) * 3600
            local existing = bucketIndex[bucket]
            if existing then
                existing.players = math.max(tonumber(existing.players) or 0, tonumber(sample.players) or 0)
                existing.timestamp = math.max(tonumber(existing.timestamp) or 0, timestamp)
            else
                existing = { timestamp = timestamp, players = math.max(0, math.floor(tonumber(sample.players) or 0)) }
                retained[#retained + 1] = existing
                bucketIndex[bucket] = existing
            end
        end
    end
    samples = retained
    activity[key] = samples
    local current = math.max(0, math.floor(tonumber(onlinePlayers) or 0))
    local currentBucket = math.floor(now / 3600) * 3600
    local latest = bucketIndex[currentBucket]
    if latest then
        latest.players = math.max(tonumber(latest.players) or 0, current)
        latest.timestamp = now
    else
        latest = { timestamp = now, players = current }
        samples[#samples + 1] = latest
    end
    local peak = 0
    for _, sample in ipairs(samples) do peak = math.max(peak, tonumber(sample.players) or 0) end
    return peak
end

local function hexToBytes(value)
    if type(value) ~= "string" or value == "" or #value % 2 ~= 0 then return nil end
    local bytes = {}
    for index = 1, #value, 2 do
        local byte = tonumber(value:sub(index, index + 1), 16)
        if not byte then return nil end
        bytes[#bytes + 1] = string.char(byte)
    end
    return table.concat(bytes)
end

local incomingChunks = {}
local completedChannelPackages = {}
local MAX_PENDING_PACKAGES = 32

local function reportIncompletePackage(entry, key, level)
    if entry.prefix ~= GRID_PREFIX then return end
    local missing = {}
    for index = 1, entry.total do if not entry.parts[index] then missing[#missing + 1] = tostring(index) end end
    iRC:DebugMsg(iRC:Text(key, entry.sender, entry.received or 0, entry.total, table.concat(missing, ", ")), level)
end

local function expireIncomingPackage(key, entry)
    if incomingChunks[key] ~= entry then return end
    incomingChunks[key] = nil
    reportIncompletePackage(entry, "RACEGRID_PACKAGE_EXPIRED", 2)
    entry.parts = nil
end

local function watchIncomingPackage(key, entry)
    if not (C_Timer and C_Timer.After) then return end
    if entry.prefix ~= GRID_PREFIX then
        C_Timer.After(15, function() expireIncomingPackage(key, entry) end)
        return
    end
    local function waitingNotice()
        if incomingChunks[key] ~= entry or GetTime() - entry.startedAt >= CHANNEL_PACKAGE_LIFETIME then return end
        local remaining = CHANNEL_PACKAGE_WAIT_NOTICE - (GetTime() - entry.lastProgressAt)
        if remaining > 0 then
            C_Timer.After(remaining, waitingNotice)
        else
            reportIncompletePackage(entry, "RACEGRID_PACKAGE_WAITING", 3)
        end
    end
    C_Timer.After(CHANNEL_PACKAGE_WAIT_NOTICE, waitingNotice)
    C_Timer.After(CHANNEL_PACKAGE_LIFETIME, function() expireIncomingPackage(key, entry) end)
end

local function cleanIncomingChunks(now)
    for key, entry in pairs(incomingChunks) do
        if type(entry) ~= "table" or not entry.startedAt then
            incomingChunks[key] = nil
        elseif now - entry.startedAt >= (entry.prefix == GRID_PREFIX and CHANNEL_PACKAGE_LIFETIME or 15) then
            expireIncomingPackage(key, entry)
        end
    end
    for key, completedAt in pairs(completedChannelPackages) do
        if type(completedAt) ~= "number" or now - completedAt > CHANNEL_PACKAGE_DEDUP_WINDOW then
            completedChannelPackages[key] = nil
        end
    end
end

local function decodeChannelWire(prefix, message, sender)
    local direct = message:match("^" .. prefix .. ":([0-9a-fA-F]+)$")
    if direct then
        local decoded = hexToBytes(direct)
        if not decoded or #decoded > MAX_CHANNEL_PAYLOAD then return nil end
        local now = GetTime()
        cleanIncomingChunks(now)
        local payloadKey = prefix .. ":" .. fullNameKey(sender) .. ":payload:" .. payloadChecksum(decoded)
        if completedChannelPackages[payloadKey] then
            iRC:DebugMsg("Ignored replayed guild report package from " .. tostring(sender) .. ".", 3)
            return nil
        end
        completedChannelPackages[payloadKey] = now
        if decoded and decoded:match("^GUILD_REPORT") then iRC:DebugMsg(iRC:Text("RACEGRID_PACKAGE_RECEIVING", 1, 1, sender), 3) end
        return decoded
    end
    local messageId, part, total, chunk = message:match("^" .. prefix .. ":C:([0-9a-fA-F]+):(%d+):(%d+):([0-9a-fA-F]+)$")
    part, total = tonumber(part), tonumber(total)
    if not messageId or not part or not total or total < 2 or total > math.ceil(MAX_CHANNEL_PAYLOAD * 2 / 210)
        or part < 1 or part > total then return nil end
    cleanIncomingChunks(GetTime())
    local key = prefix .. ":" .. fullNameKey(sender) .. ":" .. messageId
    if completedChannelPackages[key] then return nil end
    local entry = incomingChunks[key]
    if entry and entry.total ~= total then return nil end
    if not entry then
        -- Existing transfers keep their slot when another piece arrives.
        -- Only a new package can require evicting the oldest pending one.
        local count, oldestKey, oldestAt = 0, nil, math.huge
        for pendingKey, pending in pairs(incomingChunks) do
            count = count + 1
            if pending.startedAt < oldestAt then oldestKey, oldestAt = pendingKey, pending.startedAt end
        end
        if count >= MAX_PENDING_PACKAGES and oldestKey then
            local evicted = incomingChunks[oldestKey]
            incomingChunks[oldestKey] = nil
            reportIncompletePackage(evicted, "RACEGRID_PACKAGE_EVICTED", 2)
            evicted.parts = nil
        end
        entry = { total = total, startedAt = GetTime(), lastProgressAt = GetTime(), parts = {},
            received = 0, prefix = prefix, sender = sender }
        incomingChunks[key] = entry
        watchIncomingPackage(key, entry)
    end
    if entry.parts[part] then return nil end
    entry.parts[part] = chunk
    entry.received = entry.received + 1
    entry.lastProgressAt = GetTime()
    iRC:DebugMsg(iRC:Text("RACEGRID_PACKAGE_RECEIVING", part, total, sender), 3)
    if entry.received < total then return nil end
    incomingChunks[key] = nil
    local decoded = hexToBytes(table.concat(entry.parts))
    entry.parts = nil
    if not decoded or #decoded > MAX_CHANNEL_PAYLOAD then
        if prefix == GRID_PREFIX then iRC:DebugMsg(iRC:Text("RACEGRID_PACKAGE_INVALID", sender), 2) end
        return nil
    end
    local now = GetTime()
    local payloadKey = prefix .. ":" .. fullNameKey(sender) .. ":payload:" .. payloadChecksum(decoded)
    completedChannelPackages[key] = now
    if completedChannelPackages[payloadKey] then
        iRC:DebugMsg("Ignored replayed guild report package from " .. tostring(sender) .. ".", 3)
        return nil
    end
    completedChannelPackages[payloadKey] = now
    return decoded
end

local function getChannelId(channelName)
    local channelId = GetChannelName and GetChannelName(channelName or CHANNEL_NAME)
    if iRC:IsSecretValue(channelId) then return nil end
    return type(channelId) == "number" and channelId > 0 and channelId or nil
end

-- Session-only roster used by the test-admin diagnostics page. The server's
-- channel roster is authoritative for who is online; version replies merely
-- enrich those rows and never add an offline character to the displayed list.
local ADMIN_PROBE_RETRY_DELAY = 15
local ADMIN_PROBE_RESPONSE_LIFETIME = 300
local ADMIN_PROBE_REQUEST_LIMIT = 16
local adminPresence = {
    users = {}, versions = {}, requestedAt = 0, requestedMonoAt = 0,
    requestId = nil, requestIds = {},
}
local adminProbeBySender = {}
local channelMemberKeys, channelMemberKeysAt = {}, -math.huge

local function invalidateChannelRoster()
    adminPresence.displayIndex = nil
    channelMemberKeys, channelMemberKeysAt = {}, -math.huge
end

local function rememberAdminRequestId(requestId)
    local now = GetTime and GetTime() or 0
    local count, oldestId, oldestAt = 0, nil, math.huge
    for id, requestedAt in pairs(adminPresence.requestIds) do
        if now - requestedAt > ADMIN_PROBE_RESPONSE_LIFETIME then
            adminPresence.requestIds[id] = nil
        else
            count = count + 1
            if requestedAt < oldestAt then oldestId, oldestAt = id, requestedAt end
        end
    end
    if count >= ADMIN_PROBE_REQUEST_LIMIT and oldestId then adminPresence.requestIds[oldestId] = nil end
    adminPresence.requestIds[requestId] = now
end

local function isRecentAdminRequestId(requestId)
    local requestedAt = adminPresence.requestIds[tostring(requestId or "")]
    local now = GetTime and GetTime() or 0
    if type(requestedAt) ~= "number" then return false end
    local age = now - requestedAt
    return age <= ADMIN_PROBE_RESPONSE_LIFETIME, math.max(0, age)
end

local function rememberAdminVersion(name, version, guildName, confirmedProbe)
    local key = fullNameKey(name)
    if key == "" then return end
    version = tostring(version or ""):gsub("[%c%s]", "")
    if version == "" or #version > 32 then return end
    adminPresence.versions[key] = {
        version = version,
        guildName = tostring(guildName or ""):gsub("[%c]", " "):sub(1, 80),
        seenAt = time(),
    }
    if confirmedProbe or (adminPresence.requestedAt > 0 and time() - adminPresence.requestedAt <= 10) then
        adminPresence.users[key] = name
    end
end

-- Admin online-user probe ---------------------------------------------------

local function getAdminRosterAPI()
    if C_ChatInfo and C_ChatInfo.GetChannelRosterInfo then return C_ChatInfo.GetChannelRosterInfo end
    return GetChannelRosterInfo
end

local function isIrcChannelDisplayIndex(index)
    if type(GetChannelDisplayInfo) ~= "function" or iRC:IsSecretValue(index)
        or type(index) ~= "number" or index < 1 or index ~= math.floor(index) then return false end
    local ok, displayName = pcall(GetChannelDisplayInfo, index)
    return ok and not iRC:IsSecretValue(displayName) and type(displayName) == "string"
        and displayName:lower() == CHANNEL_NAME:lower()
end

local function findAdminChannelDisplayIndex()
    if not getChannelId() then invalidateChannelRoster(); return nil end
    if isIrcChannelDisplayIndex(adminPresence.displayIndex) then return adminPresence.displayIndex end
    -- Display indexes move when channels are joined, left, or reordered.
    -- Never reuse members from the channel that inherited an old index.
    invalidateChannelRoster()
    if type(GetChannelDisplayInfo) ~= "function" then return nil end
    for index = 1, 50 do
        if isIrcChannelDisplayIndex(index) then
            adminPresence.displayIndex = index
            return index
        end
    end
end

local function refreshAdminChannelRoster(displayIndex, rosterCount)
    if not iRC:IsTestAdmin() then return false end
    if iRC:IsSecretValue(displayIndex) or iRC:IsSecretValue(rosterCount) then return false end
    local getRosterInfo = getAdminRosterAPI()
    if not getRosterInfo or not getChannelId() then return false end
    displayIndex = tonumber(displayIndex) or findAdminChannelDisplayIndex()
    if not displayIndex then return false end
    if not isIrcChannelDisplayIndex(displayIndex) then
        if displayIndex == adminPresence.displayIndex then invalidateChannelRoster() end
        return false
    end
    adminPresence.displayIndex = displayIndex
    local count = math.max(0, math.floor(tonumber(rosterCount) or 0))
    if count == 0 then count = 500 end
    for index = 1, count do
        local rosterOK, name = pcall(getRosterInfo, displayIndex, index)
        if rosterOK and not iRC:IsSecretValue(name) and type(name) == "string" and name ~= "" then
            adminPresence.users[fullNameKey(name)] = name
        elseif rosterCount == nil then
            break
        end
    end
    local ownName = iRC:GetPlayerName()
    if ownName and ownName ~= "" then adminPresence.users[fullNameKey(ownName)] = ownName end
    return true
end

local function captureAdminChannelList(message, sender)
    if not iRC:IsTestAdmin() or adminPresence.requestedAt <= 0
        or time() - adminPresence.requestedAt > 10 then return end
    if iRC:IsSecretValue(message) or iRC:IsSecretValue(sender) then return end
    local captured = false
    message = tostring(message or "")
    local function addName(name, allowSpaces)
        name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
            :gsub("^%*+", ""):gsub("^%s+", ""):gsub("%s+$", "")
            :gsub("^%[", ""):gsub("%]$", ""):gsub("[%.;]$", "")
        name = name:gsub("%s+", " ")
        local lowerName = name:lower()
        if name == "" or #name > 80 or name:find("[%c%[%],:|]")
            or (not allowSpaces and name:find("%s"))
            or lowerName == CHANNEL_NAME:lower() or lowerName == "channel"
            or lowerName == "players" or lowerName == "list" or lowerName == "owner"
            or lowerName == "moderator" then return false end
        adminPresence.users[fullNameKey(name)] = name
        return true
    end
    for name in message:gmatch("|Hplayer:([^:|]+)") do
        if addName(name, true) then captured = true end
    end
    if not captured then
        -- Forever may deliver /chatlist as CHAT_MSG_SYSTEM rather than
        -- CHAT_MSG_CHANNEL_LIST. Accept either one-name lines or the comma-
        -- separated tail of the channel header while the scan window is open.
        local plain = message:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
            :gsub("|H.-|h", ""):gsub("|h", "")
        local listedChannel, listedUsers = plain:match("^%[%d+%.%s*([^%]]+)%]%s*(.*)$")
        if listedChannel and listedChannel:lower() == CHANNEL_NAME:lower() then
            for candidate in tostring(listedUsers or ""):gmatch("[^,]+") do
                if addName(candidate, true) then captured = true end
            end
        elseif #plain <= 80 and addName(plain) then
            captured = true
        elseif plain:lower():find(CHANNEL_NAME:lower(), 1, true) then
            local tail = plain:match(":%s*(.+)$")
            for candidate in tostring(tail or ""):gmatch("[^,]+") do
                if addName(candidate, true) then captured = true end
            end
        end
    end
    if not captured and type(sender) == "string" and sender ~= ""
        and sender:lower() ~= CHANNEL_NAME:lower() and not sender:find("[%s:%[%]]") then
        adminPresence.users[fullNameKey(sender)] = sender
    end
end

function RaceGrid:RequestAdminOnlineUsers()
    if not iRC:IsTestAdmin() then return false end
    self:EnsureChannel()
    local channelId = getChannelId()
    if not channelId then return false end
    local now = GetTime and GetTime() or 0
    if adminPresence.requestId and now - (adminPresence.requestedMonoAt or 0) < ADMIN_PROBE_RETRY_DELAY then
        refreshAdminChannelRoster()
        iRC:DebugMsg(string.format("Admin probe %s is still waiting for delayed replies; no duplicate request sent.",
            tostring(adminPresence.requestId)), 3)
        return true
    end
    local prefixReady = registerPrefix(ADMIN_PREFIX)
    adminPresence.requestedAt = time()
    adminPresence.requestedMonoAt = now
    adminPresence.requestId = string.format("%x%x", time() % 0xFFFFFF, math.floor(GetTime() * 1000) % 0xFFFF)
    rememberAdminRequestId(adminPresence.requestId)
    adminPresence.users = {}
    invalidateChannelRoster()
    if ListChannelByName then
        pcall(ListChannelByName, CHANNEL_NAME)
    elseif SlashCmdList and SlashCmdList.CHATLIST then
        pcall(SlashCmdList.CHATLIST, CHANNEL_NAME)
    end
    refreshAdminChannelRoster()
    local requestMessage = table.concat({ "ADMIN_PRESENCE_REQUEST", ADMIN_WIRE_VERSION,
        adminPresence.requestId, tostring(iRC:GetPlayerName() or "") }, SEP)
    local publicSent = send(ADMIN_PREFIX, requestMessage, "CHANNEL", CHANNEL_NAME)
    iRC:DebugMsg(string.format("Admin probe %s sent (protocol %s): prefix=%s, channel=%d, public call=%s.",
        adminPresence.requestId, ADMIN_WIRE_VERSION,
        tostring(prefixReady == true), channelId, tostring(publicSent == true)), 3)
    if C_Timer and C_Timer.After then
        C_Timer.After(0.5, refreshAdminChannelRoster)
        C_Timer.After(1.5, refreshAdminChannelRoster)
    end
    return true
end

function RaceGrid:GetAdminOnlineUsers()
    if not iRC:IsTestAdmin() then return {}, { total = 0, known = 0, versions = {} } end
    refreshAdminChannelRoster()
    local rows, versionCounts, known = {}, {}, 0
    for key, name in pairs(adminPresence.users) do
        local observed = adminPresence.versions[key]
        local version = observed and observed.version or nil
        if key == fullNameKey(iRC:GetPlayerName()) then
            version = tostring(iRC.Version or "Unknown")
            observed = observed or { guildName = GetGuildInfo and GetGuildInfo("player") or "" }
        end
        if version and version ~= "" then
            known = known + 1
            versionCounts[version] = (versionCounts[version] or 0) + 1
        end
        rows[#rows + 1] = { name = name, version = version, guildName = observed and observed.guildName or "" }
    end
    table.sort(rows, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
    return rows, {
        total = #rows,
        known = known,
        versions = versionCounts,
        requestedAt = adminPresence.requestedAt,
    }
end

local function hideChannelFromChatWindows(channelName)
    if not ChatFrame_RemoveChannel or not NUM_CHAT_WINDOWS then return end
    for index = 1, NUM_CHAT_WINDOWS do
        local chatFrame = _G["ChatFrame" .. index]
        if chatFrame then ChatFrame_RemoveChannel(chatFrame, channelName) end
    end
end

local function hasRestoredServerChannel()
    if not GetChannelList then return false end
    local channels = { GetChannelList() }
    for index = 1, #channels, 3 do
        local rawChannelId = channels[index]
        local rawChannelName = channels[index + 1]
        local channelId = not iRC:IsSecretValue(rawChannelId) and tonumber(rawChannelId) or nil
        local channelName = not iRC:IsSecretValue(rawChannelName) and tostring(rawChannelName or "") or ""
        if channelId and channelId > 0 and channelName ~= ""
            and channelName:lower() ~= CHANNEL_NAME:lower() then return true end
    end
    return false
end

-- Channel membership and layer messages ------------------------------------

function RaceGrid:IsEnabled()
    return true
end

function RaceGrid:IsLayerChannelReady()
    if iRC.LayerDetectionUnavailable then return false end
    if iRC.LayerSync and iRC.LayerRegistry then return true end
    if iRC.GetGuildKey and iRC:GetGuildKey() ~= nil or getChannelId() ~= nil then return true end
    return iRC.GuildMap and iRC.GuildMap.GetLayerGroupDistribution
        and iRC.GuildMap:GetLayerGroupDistribution() ~= nil or false
end

function RaceGrid:GetLayerChannelTarget()
    local id = getChannelId()
    return id and tostring(id) or nil
end

local function getChannelMemberNames()
    local getRosterInfo = getAdminRosterAPI()
    local displayIndex = findAdminChannelDisplayIndex()
    if not getRosterInfo or not displayIndex then return {} end

    local ownKey = fullNameKey(iRC:GetPlayerName())
    local seen, names = {}, {}
    for index = 1, 500 do
        local ok, name = pcall(getRosterInfo, displayIndex, index)
        if not ok or iRC:IsSecretValue(name) then break end
        if type(name) ~= "string" or name == "" then break end
        local key = fullNameKey(name)
        if key ~= "" and key ~= ownKey and not seen[key] then
            seen[key] = true
            names[#names + 1] = name
        end
    end
    return names
end

function RaceGrid:IsKnownChannelMember(name)
    if not findAdminChannelDisplayIndex() then return false end
    local now = GetTime and GetTime() or 0
    if now - channelMemberKeysAt >= 5 then
        local refreshed = {}
        for _, memberName in ipairs(getChannelMemberNames()) do refreshed[fullNameKey(memberName)] = true end
        channelMemberKeys, channelMemberKeysAt = refreshed, now
    end
    return channelMemberKeys[fullNameKey(name)] == true
end

local function sendSharedLayer(payload)
    local guildSent = iRC.GetGuildKey and iRC:GetGuildKey() ~= nil and send(LAYER_PREFIX, payload, "GUILD") == true or false
    local groupDistribution
    if iRC.GuildMap and type(iRC.GuildMap.GetLayerGroupDistribution) == "function" then
        local ok, value = pcall(iRC.GuildMap.GetLayerGroupDistribution, iRC.GuildMap)
        if ok and not iRC:IsSecretValue(value) and (value == "PARTY" or value == "RAID") then groupDistribution = value end
    end
    local groupSent = groupDistribution and send(LAYER_PREFIX, payload, groupDistribution) == true or false
    return guildSent or groupSent, guildSent, groupSent
end

function RaceGrid:BroadcastLayerState(layer)
    if iRC.LayerDetectionUnavailable or type(layer) ~= "table" then return false end
    local zoneUID = math.floor(tonumber(layer.zoneUID) or 0)
    local serverId = math.floor(tonumber(layer.serverId) or -1)
    local instanceId = math.floor(tonumber(layer.instanceId) or -1)
    local mapId = math.floor(tonumber(layer.mapId) or 0)
    local number = math.max(1, math.min(99, math.floor(tonumber(layer.number) or 1)))
    local layerSwapId = tostring(layer.layerSwapId or (tostring(serverId) .. "-" .. tostring(zoneUID)))
    if zoneUID < 0 or serverId < 0 or instanceId < 0 or mapId <= 0 then return false end
    if layerSwapId ~= tostring(serverId) .. "-" .. tostring(zoneUID) then return false end
    self:EnsureChannel()

    -- Routine observations belong on shared guild/group transports. Incoming
    -- cross-guild observations are still readable, but never echoed by whisper.
    local payload = table.concat({
        "LAYER_STATE", LAYER_WIRE_VERSION, tostring(zoneUID), tostring(serverId), tostring(instanceId),
        tostring(mapId), tostring(number), "", layerSwapId,
    }, SEP)
    local sent, guildSent, groupSent = sendSharedLayer(payload)
    if iRC.LayerSync then iRC.LayerSync:Publish(layer) end
    iRC:DebugMsg("Layer state shared: guild=" .. tostring(guildSent) .. ", group=" .. tostring(groupSent) .. ".", 3)
    return sent
end

function RaceGrid:RequestLayerAssignment(layer)
    return iRC.LayerSync and iRC.LayerSync:Request(layer) or false
end

function RaceGrid:BroadcastLayerTransition(mapId)
    if iRC.LayerDetectionUnavailable then return false end
    mapId = math.floor(tonumber(mapId) or 0)
    if mapId <= 0 then return false end
    local payload = table.concat({ "LAYER_TRANSITION", LAYER_WIRE_VERSION, tostring(mapId) }, SEP)
    local sent, guildSent, groupSent = sendSharedLayer(payload)
    iRC:DebugMsg("Layer transition shared: guild=" .. tostring(guildSent) .. ", group=" .. tostring(groupSent) .. ".", 3)
    return sent
end

function RaceGrid:EnsureChannel()
    if not self:IsEnabled() then return end
    -- Joining before Blizzard restores General/Trade makes the hidden addon
    -- channel claim channel 1 and shifts the player's normal global channels.
    if not channelJoinReady then return end
    if getChannelId() then
        hideChannelFromChatWindows(CHANNEL_NAME)
        return
    end
    if JoinChannelByName then
        invalidateChannelRoster()
        iRC:DebugMsg(iRC:Text("RACEGRID_OWN_CHANNEL_JOIN"), 3)
        JoinChannelByName(CHANNEL_NAME)
    end
end

function RaceGrid:ScheduleChannelJoin(delay)
    if channelJoinReady or not C_Timer or not C_Timer.After then return end
    if channelJoinStartedAt <= 0 then channelJoinStartedAt = GetTime and GetTime() or 0 end
    channelJoinGeneration = channelJoinGeneration + 1
    local generation = channelJoinGeneration
    C_Timer.After(math.max(0, tonumber(delay) or 3), function()
        if generation ~= channelJoinGeneration or channelJoinReady then return end
        local now = GetTime and GetTime() or channelJoinStartedAt
        if hasRestoredServerChannel() or now - channelJoinStartedAt >= 30 then
            channelJoinReady = true
            RaceGrid:EnsureChannel()
            -- The channel ID is assigned asynchronously. Hide it and resume the
            -- initial local-report build once the join has completed.
            C_Timer.After(1, function()
                RaceGrid:EnsureChannel()
                RaceGrid:BroadcastReport()
            end)
        else
            RaceGrid:ScheduleChannelJoin(3)
        end
    end)
end

-- Local guild report construction ------------------------------------------

local function cleanGuildLanguage(value)
    value = tostring(value or ""):gsub("[%c|]", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if value == "" or value == "-" then return "" end
    return value:sub(1, 32)
end

function RaceGrid:GetLocalReport()
    local profile = iRC:GetLocalProfile()
    local reports = self:BuildOwnGuildReports()
    local guild = reports[1]
    if not guild then return {} end
    return {
        name = profile.name,
        serverRuleset = guild.serverRuleset, serverName = guild.serverName,
        guid = profile.guid,
        guildName = guild.guildName, race = guild.race, faction = guild.faction,
        members = guild.members, activePlayers = guild.activePlayers,
        membersLevel60 = guild.membersLevel60, activeLevel60 = guild.activeLevel60,
        activeMembers = guild.activeMembers, averageLevel = guild.averageLevel,
        classes = guild.classes, classBreakdownClasses = guild.classBreakdownClasses, races = guild.races,
        progress = guild.progress,
        guildDeaths = guild.guildDeaths,
        rules = guild.rules, rulesKnown = guild.rulesKnown,
        guildContacts = guild.guildContacts,
        guildContactsOnlineMask = guild.guildContactsOnlineMask,
        guildDescription = guild.guildDescription, guildDescriptionTimestamp = guild.guildDescriptionTimestamp,
        guildDescriptionEditedBy = guild.guildDescriptionEditedBy,
        guildHomepageIcon = guild.guildHomepageIcon,
        guildHomepageTag = guild.guildHomepageTag,
        guildPreferredLanguage = guild.guildPreferredLanguage,
        classBreakdownMode = guild.classBreakdownMode,
        classBreakdownMinLevel = guild.classBreakdownMinLevel,
        classBreakdownMaxLevel = guild.classBreakdownMaxLevel,
        source = "iRC guild report", timestamp = time(), lastSeen = time(),
    }
end

function RaceGrid:StoreGuildReport(report, silent, received)
    if type(report) ~= "table" or type(report.guildName) ~= "string" or report.guildName == "" then return false end
    local scope = report.serverRuleset or (not received and iRC:GetGuildDirectoryScope())
    if not iRC:IsGuildDirectoryScopeSupported(scope) then return false end
    report.serverRuleset = scope
    if report.serverName ~= nil and (type(report.serverName) ~= "string" or #report.serverName > 80
        or report.serverName:find("[%c|]")) then return false end
    if isMutedOlympusGuild(report.guildName) then return false end
    -- Received reports only contain validated saved fields. Rebuilding our
    -- own live roster remains separate and can still wait for a safe moment.
    if iRC:IsLowTrafficMode() and not received then return false end
    if iRC:ContainsProfanity(report.guildDescription) then return false end
    report.race = normalizeRaceToken(report.race)
    if not report.race then return false end
    if report.races ~= nil then
        local valid
        report.races, valid = parseRaces(serializeRaces(report.races), tonumber(report.members) or 0)
        if not valid then return false end
    end
    if report.classBreakdownMode ~= "RANGE" and report.classBreakdownMode ~= "MAX" then
        report.classBreakdownMode = "ALL"
    end
    if report.guildHomepageTag ~= "PVE" and report.guildHomepageTag ~= "PVP"
        and report.guildHomepageTag ~= "RP" then
        report.guildHomepageTag = "NORMAL"
    end
    report.guildPreferredLanguage = cleanGuildLanguage(report.guildPreferredLanguage)
    report.classBreakdownMinLevel = math.max(1,
        math.min(60, math.floor(tonumber(report.classBreakdownMinLevel) or 1)))
    report.classBreakdownMaxLevel = math.max(report.classBreakdownMinLevel,
        math.min(60, math.floor(tonumber(report.classBreakdownMaxLevel) or 60)))
    if report.classBreakdownMode == "ALL" then
        report.classBreakdownMinLevel, report.classBreakdownMaxLevel = 1, 60
    elseif report.classBreakdownMode == "MAX" then
        report.classBreakdownMinLevel, report.classBreakdownMaxLevel = 60, 60
    end
    local reports = getServerStore(scope).guildReports
    if not report.serverName or report.serverName == "" then
        for _, known in pairs(reports) do
            if known.guid == report.guid and normalizeGuildName(known.guildName) == normalizeGuildName(report.guildName)
                and known.serverName and known.serverName ~= "" then report.serverName = known.serverName; break end
        end
    end
    local key = reportKey(report.guildName, report.serverName)
    -- An older packet may omit the realm. Replace that record only when the
    -- reporter GUID confirms it is the same guild, never just by guild name.
    local legacyKey = normalizeGuildName(report.guildName)
    local legacy = reports[legacyKey]
    if key ~= legacyKey and legacy and legacy.guid == report.guid then
        if not reports[key] then reports[key] = legacy end
        reports[legacyKey] = nil
        local activity = getServerStore(scope).guildActivity
        activity[key] = activity[key] or activity[legacyKey]
        activity[legacyKey] = nil
    end
    local old = reports[key]
    -- Read existing realm-labelled cache entries through the same identity.
    -- Keep their data; no cache wipe is needed to repair older duplicates.
    if iRC:IsForeverClient() then
        for _, known in pairs(reports) do
            if known.serverRuleset == scope and normalizeGuildName(known.guildName) == normalizeGuildName(report.guildName) then
                preserveKnownGuildRules(report, known)
                if not old or (tonumber(known.timestamp) or 0) > (tonumber(old.timestamp) or 0) then old = known end
            end
        end
    end
    local oldTimestamp, newTimestamp = old and (tonumber(old.timestamp) or 0) or 0, tonumber(report.timestamp) or 0
    if old and (oldTimestamp > newTimestamp
        or (oldTimestamp == newTimestamp and (tonumber(old.cacheHop) or 0) < (tonumber(report.cacheHop) or 0))) then return false end
    preserveKnownGuildRules(report, old)
    if old and (tonumber(old.guildDescriptionTimestamp) or 0) > (tonumber(report.guildDescriptionTimestamp) or 0) then
        report.guildDescription = old.guildDescription
        report.guildDescriptionTimestamp = old.guildDescriptionTimestamp
        report.guildDescriptionEditedBy = old.guildDescriptionEditedBy
    end
    if old and report.guildPreferredLanguage == "" then
        report.guildPreferredLanguage = cleanGuildLanguage(old.guildPreferredLanguage)
    end
    if old and oldTimestamp == newTimestamp and old.members == report.members and not report.races then
        report.races = old.races
    end
    if iRC:ContainsProfanity(report.guildDescription) then return false end
    report.activePlayers = recordGuildActivity(report.guildName, report.activePlayers, scope, report.serverName)
    if report.faction ~= "Alliance" and report.faction ~= "Horde" then
        report.faction = ALLIANCE_RACES[report.race] and "Alliance" or "Horde"
    end
    report.lastSeen = time()
    reports[key] = report
    if not silent and iRC.MainUI then
        local function refreshGuildStats() iRC.MainUI:RefreshIfShown() end
        if not iRC:DeferLowTraffic("ui:guild-statistics", refreshGuildStats) then refreshGuildStats() end
    end
    return true
end

local externalReady = false
local localReportDirty = true
local cachedOwnGuildReports, cachedOwnGuildConnection

function RaceGrid:MarkLocalReportDirty()
    localReportDirty = true
    cachedOwnGuildReports, cachedOwnGuildConnection = nil, nil
end

-- Forever does not expose Preferred Online Language through its guild APIs.
-- Read the visible Blizzard dropdown when its panel has been loaded, then keep
-- the last observed value with the guild connection for future reports.
function RaceGrid:ObserveGuildPreferredLanguage()
    local connection = iRC:GetConnection()
    if not connection then return "" end
    local settingsFrame = _G.CommunitiesFrameGuildPreferredPlaySettingsFrame
        or (_G.CommunitiesFrame and _G.CommunitiesFrame.GuildPreferredPlaySettingsFrame)
    local dropdown = settingsFrame and settingsFrame.LocaleDropdown
    local language = ""
    if dropdown then
        local textRegions = {
            dropdown.Text, dropdown.text, dropdown.SelectedText,
            _G.CommunitiesFrameGuildPreferredPlaySettingsFrameText,
        }
        for _, textRegion in pairs(textRegions) do
            if language == "" and textRegion and type(textRegion.GetText) == "function" then
                local ok, value = pcall(textRegion.GetText, textRegion)
                if ok then language = cleanGuildLanguage(value) end
            end
        end
        if language == "" and type(dropdown.GetText) == "function" then
            local ok, value = pcall(dropdown.GetText, dropdown)
            if ok then language = cleanGuildLanguage(value) end
        end
        if language == "" and type(dropdown.GetRegions) == "function" then
            local ok, regions = pcall(function() return { dropdown:GetRegions() } end)
            if ok then
                for _, region in ipairs(regions) do
                    if language == "" and region and type(region.GetText) == "function" then
                        local textOk, value = pcall(region.GetText, region)
                        if textOk then language = cleanGuildLanguage(value) end
                    end
                end
            end
        end
    end
    if language ~= "" and language ~= connection.guildPreferredLanguage then
        connection.guildPreferredLanguage = language
        self:MarkLocalReportDirty()
        iRC:DebugMsg("Guild Preferred Online Language detected: " .. language .. ".", 3)
    end
    return cleanGuildLanguage(connection.guildPreferredLanguage)
end

-- Verification participation remains useful metadata, but guild statistics
-- themselves count the complete current roster.
function RaceGrid:GetRosterParticipation(member)
    if iRC:NormalizeName(member.name) == iRC:NormalizeName(iRC:GetPlayerName()) then return "verified" end
    local state = member.verification and member.verification.state
    if iRC:IsLiveAddonState(state) then return state end
end

function RaceGrid:BuildOwnGuildReports()
    local scope = iRC:GetGuildDirectoryScope()
    if not scope then return {} end
    local connection = iRC:GetConnection()
    if not connection or not iRC:IsGuildConnectionActive() then return {} end
    local guildPreferredLanguage = self:ObserveGuildPreferredLanguage()
    if cachedOwnGuildReports and cachedOwnGuildConnection == connection
        and cachedOwnGuildReports[1].serverRuleset == scope then return cachedOwnGuildReports end
    local profile = iRC:GetLocalProfile()
    -- Ordinary members do not know the Guild Master's selected guild race
    -- during bootstrap. The report still needs a valid legacy race token;
    -- faction is carried separately and remains authoritative.
    local guildRace = normalizeRaceToken(iRC:GetGuildRace()) or normalizeRaceToken(profile.race)
    local guildName = tostring(connection.guildName or (GetGuildInfo and GetGuildInfo("player")) or "")
    if not guildRace or guildName == "" then return {} end
    local rules = iRC:GetConnectionRules() or {}
    local classBreakdown = iRC:GetGuildHomepageClassBreakdown()
    local classBreakdownMode = classBreakdown.mode == "RANGE" and "RANGE"
        or classBreakdown.mode == "MAX" and "MAX" or "ALL"
    local classBreakdownMinLevel = classBreakdownMode == "MAX" and 60
        or classBreakdownMode == "RANGE" and math.max(1, math.min(60, math.floor(tonumber(classBreakdown.minLevel) or 1))) or 1
    local classBreakdownMaxLevel = classBreakdownMode == "MAX" and 60
        or classBreakdownMode == "RANGE" and math.max(classBreakdownMinLevel,
            math.min(60, math.floor(tonumber(classBreakdown.maxLevel) or 60))) or 60
    local realmOK, realm = pcall(GetRealmName or function() end)
    if not realmOK or iRC:IsSecretValue(realm) or type(realm) ~= "string" then realm = "" end
    local group = {
        serverRuleset = scope,
        serverName = realm:gsub("[%c|]", ""):sub(1, 80),
        name = profile.name, guid = profile.guid, addonVersion = iRC.Version,
        race = guildRace, faction = UnitFactionGroup and UnitFactionGroup("player")
            or (ALLIANCE_RACES[guildRace] and "Alliance" or "Horde"),
        guildName = guildName, members = 0, activePlayers = 0, activeMembers = 0, totalLevel = 0,
        classes = {}, classBreakdownClasses = {}, classTotals = {}, classAverageLevels = {}, races = {},
        membersLevel60 = 0, activeLevel60 = 0,
        verifiedMembers = 0, populationSource = "irc_guild_roster",
        guildDeaths = (connection.raceDeaths or {})[guildRace] or 0, timestamp = time(), source = "iRC",
        rulesKnown = connection.rulesBootstrap ~= true,
        rules = {
            requireIRC = rules.requireIRC == true,
            raceLock = rules.raceLock == true,
            classLock = rules.classLock == true,
            guildClass = iRC:NormalizeGuildClass(rules.guildClass),
            nativeTongueOnly = rules.nativeTongueOnly and true or false,
            selfFoundOnly = rules.selfFoundOnly and true or false,
            guildFoundOnly = rules.guildFoundOnly and true or false,
            level60GuildFound = rules.level60GuildFound and true or false,
            allowLevel60WithoutSelfFound = rules.allowLevel60WithoutSelfFound and true or false,
            sameRaceGroupsOnly = rules.sameRaceGroupsOnly and true or false,
            allowLevel60MixedRaceGroups = rules.allowLevel60MixedRaceGroups and true or false,
            guildGroupsOnly = rules.guildGroupsOnly and true or false,
            sameRaceMinimumLevel = tonumber(rules.sameRaceMinimumLevel) or 1,
            guildGroupsMinimumLevel = tonumber(rules.guildGroupsMinimumLevel) or 1,
        },
        guildContacts = tostring(rules.guildContacts or ""):sub(1, 140),
        guildDescription = tostring(connection.guildHomepageDescription.text or ""):sub(1, iRC.GuildHomepageDescriptionMaxLength),
        guildDescriptionTimestamp = math.floor(tonumber(connection.guildHomepageDescription.timestamp) or 0),
        guildDescriptionEditedBy = tostring(connection.guildHomepageDescription.editedBy or ""):sub(1, 80),
        guildHomepageIcon = math.max(0, math.min(#iRC.GuildHomepageIcons,
            math.floor(tonumber(connection.guildHomepageIcon.icon) or 0))),
        guildHomepageTag = iRC:GetGuildHomepageTag(),
        guildPreferredLanguage = guildPreferredLanguage,
        classBreakdownMode = classBreakdownMode,
        classBreakdownMinLevel = classBreakdownMinLevel,
        classBreakdownMaxLevel = classBreakdownMaxLevel,
    }
    local counted, contactIndexes = {}, {}
    local contactIndex = 0
    for name in group.guildContacts:gmatch("[^,]+") do
        contactIndex = contactIndex + 1
        if contactIndex <= 5 then
            contactIndexes[iRC:NormalizeName(name:gsub("^%s+", ""):gsub("%s+$", ""))] = contactIndex
        end
    end
    group.guildContactsOnlineMask = 0
    local roster = iRC:GetGuildRosterRows()
    for _, member in ipairs(roster) do
        local participation = self:GetRosterParticipation(member)
        local key = iRC:NormalizeName(member.name)
        if key ~= "" and not counted[key] then
            counted[key] = true
            local level, class = member.level or 1, member.class or "UNKNOWN"
            local recentlyOnline = member.online == true
                or member.lastOnlineDays ~= nil and member.lastOnlineDays <= 30
            local recentlyOnlineFiveDays = member.online == true
                or member.lastOnlineDays ~= nil and member.lastOnlineDays <= 5
            group.members, group.totalLevel = group.members + 1, group.totalLevel + level
            if member.online then group.activePlayers = group.activePlayers + 1 end
            local inviteIndex = contactIndexes[key]
            if member.online and inviteIndex then
                group.guildContactsOnlineMask = group.guildContactsOnlineMask + 2 ^ (inviteIndex - 1)
            end
            if recentlyOnline then group.activeMembers = group.activeMembers + 1 end
            if participation == "verified" then group.verifiedMembers = group.verifiedMembers + 1 end
            group.classes[class] = (group.classes[class] or 0) + 1
            local memberRace = normalizeRaceToken(member.race) or "UNKNOWN"
            group.races[memberRace] = (group.races[memberRace] or 0) + 1
            group.classTotals[class] = (group.classTotals[class] or 0) + level
            if level >= classBreakdownMinLevel and level <= classBreakdownMaxLevel then
                group.classBreakdownClasses[class] = (group.classBreakdownClasses[class] or 0) + 1
            end
            if level >= 60 then
                group.membersLevel60 = group.membersLevel60 + 1
                if recentlyOnlineFiveDays then group.activeLevel60 = group.activeLevel60 + 1 end
            end
        end
    end
    if group.members == 0 then return {} end
    group.progress = iRC.Progress and iRC.Progress:GetGuildSummary(roster) or nil
    group.activePlayers = recordGuildActivity(guildName, group.activePlayers, scope, group.serverName)
    group.averageLevel = group.totalLevel / group.members
    for class, count in pairs(group.classes) do group.classAverageLevels[class] = group.classTotals[class] / count end
    group.totalLevel, group.classTotals = nil, nil
    cachedOwnGuildReports, cachedOwnGuildConnection = { group }, connection
    return cachedOwnGuildReports
end

function RaceGrid:IsExternalBroadcaster()
    if not self:IsEnabled() or not iRC:IsGuildConnectionActive() then return false end
    local ownName = iRC:NormalizeName(iRC:GetPlayerName())
    for _, member in ipairs(iRC:GetGuildRosterRows()) do
        local profile = member.profile
        if member.online and profile and profile.shareGlobalRaceGrid and profile.lastSeen
            and time() - profile.lastSeen <= 135 and iRC:NormalizeName(member.name) < ownName then return false end
    end
    return true
end

-- Report serialization and publication ------------------------------------

local function serializeRaidProgress(progress)
    local fields = {}
    for _, raid in ipairs(progress and progress.PVE and progress.PVE.raids or {}) do
        fields[#fields + 1] = tostring(raid.id) .. ":" .. tostring(raid.count)
    end
    return table.concat(fields, ",")
end

local function serializeRaidBossProgress(progress)
    local fields = {}
    for _, raid in ipairs(progress and progress.PVE and progress.PVE.raids or {}) do
        if raid.bossesTotal then
            fields[#fields + 1] = table.concat({ raid.id, raid.bossesFull, raid.bossesHalf, raid.bossesTotal }, ":")
        end
    end
    return table.concat(fields, ",")
end

local function serializeGuildReport(report, includeDescription)
    local scope = report.serverRuleset or iRC:GetGuildDirectoryScope()
    if not iRC:IsGuildDirectoryScopeSupported(scope) then return nil end
    local fields = {
        "GUILD_REPORT", WIRE_VERSION, tostring(report.name or ""), tostring(report.guid or ""),
        tostring(report.guildName or ""), tostring(report.race or ""),
        tostring(report.membersLevel60 or 0), tostring(report.activePlayers or 0), tostring(report.members or 0),
        tostring(report.averageLevel or 0), tostring(report.timestamp or time()), tostring(report.guildDeaths or 0),
    }
    for _, class in ipairs({ "DRUID", "ROGUE", "HUNTER", "WARRIOR", "MAGE", "PRIEST", "WARLOCK", "PALADIN", "SHAMAN" }) do
        fields[#fields + 1] = tostring((report.classes or {})[class] or 0)
    end
    local rulesKnown = report.rulesKnown == true and type(report.rules) == "table"
    local rules, ruleMask = report.rules or {}, rulesKnown and 0 or 256
    for _, entry in ipairs({
        { "nativeTongueOnly", 1 }, { "selfFoundOnly", 2 }, { "level60GuildFound", 4 },
        { "allowLevel60WithoutSelfFound", 8 }, { "sameRaceGroupsOnly", 16 },
        { "allowLevel60MixedRaceGroups", 32 }, { "guildGroupsOnly", 64 },
        { "guildFoundTradeExceptions", 128 },
    }) do
        local raceOnly = entry[1] == "nativeTongueOnly" or entry[1] == "sameRaceGroupsOnly"
            or entry[1] == "allowLevel60MixedRaceGroups"
        if rulesKnown and rules[entry[1]]
            and (not raceOnly or rules.raceLock == true) then ruleMask = ruleMask + entry[2] end
    end
    -- Class-Locked must be present in the base report. The optional details
    -- packet supplies the class name, but may arrive before or after this one.
    if rulesKnown and rules.classLock == true then ruleMask = ruleMask + 512 end
    fields[#fields + 1] = tostring(ruleMask)
    fields[#fields + 1] = tostring(math.max(1, math.min(60, tonumber(rules.sameRaceMinimumLevel) or 1)))
    fields[#fields + 1] = tostring(math.max(1, math.min(60, tonumber(rules.guildGroupsMinimumLevel) or 1)))
    fields[#fields + 1] = tostring(report.guildContacts or ""):gsub("[%c]", " "):sub(1, 140)
    fields[#fields + 1] = tostring(report.addonVersion or iRC.Version or "")
    fields[#fields + 1] = report.activeLevel60 ~= nil and tostring(report.activeLevel60) or ""
    fields[#fields + 1] = report.activeMembers ~= nil and tostring(report.activeMembers) or ""
    fields[#fields + 1] = rules.guildMapEnabled and "1" or "0"
    fields[#fields + 1] = rules.raceLock == true and "1" or "0"
    fields[#fields + 1] = tostring(math.max(0, math.min(31, math.floor(tonumber(report.guildContactsOnlineMask) or 0))))
    fields[#fields + 1] = rules.guildFoundOnly and "1" or "0"
    fields[#fields + 1] = tostring(math.max(0, math.min(#iRC.GuildHomepageIcons, math.floor(tonumber(report.guildHomepageIcon) or 0))))
    fields[#fields + 1] = report.faction == "Alliance" and "Alliance" or "Horde"
    do
        -- Compact broadcasts omit the description, but still carry origin
        -- and challenge fields so the base report is useful on its own.
        fields[#fields + 1] = includeDescription and tostring(report.guildDescription or ""):gsub("[%c]", " "):sub(1, iRC.GuildHomepageDescriptionMaxLength) or ""
        fields[#fields + 1] = includeDescription and tostring(math.floor(tonumber(report.guildDescriptionTimestamp) or 0)) or "0"
        fields[#fields + 1] = includeDescription and tostring(report.guildDescriptionEditedBy or ""):gsub("[%c]", ""):sub(1, 80) or ""
        fields[#fields + 1] = report.classBreakdownMode == "RANGE" and "RANGE"
            or report.classBreakdownMode == "MAX" and "MAX" or "ALL"
        fields[#fields + 1] = tostring(math.max(1, math.min(60,
            math.floor(tonumber(report.classBreakdownMinLevel) or 1))))
        fields[#fields + 1] = tostring(math.max(1, math.min(60,
            math.floor(tonumber(report.classBreakdownMaxLevel) or 60))))
        for _, class in ipairs({ "DRUID", "ROGUE", "HUNTER", "WARRIOR", "MAGE", "PRIEST", "WARLOCK", "PALADIN", "SHAMAN" }) do
            fields[#fields + 1] = tostring((report.classBreakdownClasses or report.classes or {})[class] or 0)
        end
        fields[#fields + 1] = report.guildHomepageTag == "PVE" and "PVE"
            or report.guildHomepageTag == "PVP" and "PVP" or report.guildHomepageTag == "RP" and "RP" or "NORMAL"
        fields[#fields + 1] = rules.classLock == true and "1" or "0"
        fields[#fields + 1] = iRC:NormalizeGuildClass(rules.guildClass)
        fields[#fields + 1] = cleanGuildLanguage(report.guildPreferredLanguage)
        fields[#fields + 1] = serializeRaces(report.races)
        fields[#fields + 1] = tostring(report.serverName or ""):gsub("[%c|]", ""):sub(1, 80)
        for _, bucket in ipairs({ "PVE", "PVP" }) do
            local progress = report.progress and report.progress[bucket]
            fields[#fields + 1] = progress and tostring(progress.completed) or ""
            fields[#fields + 1] = progress and tostring(progress.total) or ""
        end
        fields[#fields + 1] = serializeRaidProgress(report.progress)
        local pvp = report.progress and report.progress.PVP
        fields[#fields + 1] = pvp and pvp.highestRank ~= nil and tostring(pvp.highestRank) or ""
        fields[#fields + 1] = pvp and pvp.score ~= nil and tostring(pvp.score) or ""
        fields[#fields + 1] = serializeRaidBossProgress(report.progress)
    end
    return table.concat(fields, SEP) .. SEP .. "@" .. scope
end

function RaceGrid:BroadcastReport(fromClick)
    if iRC:DeferLowTraffic("traffic:guild-statistics", function() RaceGrid:BroadcastReport(false) end) then return false end
    if not self:IsEnabled() then return false end
    self:ObserveGuildPreferredLanguage()
    if fromClick ~= true and not localReportDirty then return false end
    self:EnsureChannel()
    if not getChannelId() then
        iRC:DebugMsg(iRC:Text("RACEGRID_OWN_CHANNEL_UNAVAILABLE"), 2)
        return false
    end
    local report = self:GetLocalReport()
    if not report.name or report.name == "" or not report.guid or report.guid == "" or not report.race then return false end
    if isMutedOlympusGuild(report.guildName) then return false end
    -- Keep the hardware-authorized public-channel burst as small as possible.
    -- Current clients already understand the extended report used by cache
    -- transfer, so description and class details can normally ride together.
    local payload = serializeGuildReport(report, true)
    if not payload then return false end
    local combinedPayload = #payload <= MAX_CHANNEL_PAYLOAD
    if not combinedPayload then payload = serializeGuildReport(report) end
    if #payload > MAX_CHANNEL_PAYLOAD then return false end
    if self:StoreGuildReport(report) then localReportDirty = false end
    -- Public custom-channel sends require a hardware event on Classic. Startup
    -- and ticker refreshes update the local cache only and are not failures.
    if fromClick ~= true then return false end
    if not send(GRID_PREFIX, payload, "CHANNEL", CHANNEL_NAME) then
        iRC:DebugMsg(iRC:Text("RACEGRID_REPORT_SEND_FAILED", report.guildName, #payload), 1)
        return false
    end
    if combinedPayload then
        iRC:DebugMsg(iRC:Text("RACEGRID_GUILD_REPORT_SENT", report.guildName, report.activeLevel60,
            report.activeMembers, report.activePlayers, report.members), 3)
        return true
    end
    local description = tostring(report.guildDescription or ""):gsub("[%c]", " "):sub(1, iRC.GuildHomepageDescriptionMaxLength)
    local descriptionTimestamp = math.floor(tonumber(report.guildDescriptionTimestamp) or 0)
    local descriptionEditor = tostring(report.guildDescriptionEditedBy or ""):gsub("[%c]", ""):sub(1, 40)
    if descriptionTimestamp > 0 and descriptionEditor ~= "" then
        send(GRID_PREFIX, table.concat({ "GUILD_DESC", WIRE_VERSION, tostring(descriptionTimestamp), descriptionEditor, description }, SEP), "CHANNEL", CHANNEL_NAME)
    end
    local classBreakdownFields = { "GUILD_CLASS_BREAKDOWN", WIRE_VERSION, tostring(report.timestamp or 0),
        report.classBreakdownMode == "RANGE" and "RANGE" or report.classBreakdownMode == "MAX" and "MAX" or "ALL",
        tostring(report.classBreakdownMinLevel or 1), tostring(report.classBreakdownMaxLevel or 60) }
    for _, class in ipairs({ "DRUID", "ROGUE", "HUNTER", "WARRIOR", "MAGE", "PRIEST", "WARLOCK", "PALADIN", "SHAMAN" }) do
        classBreakdownFields[#classBreakdownFields + 1] = tostring((report.classBreakdownClasses or report.classes or {})[class] or 0)
    end
    classBreakdownFields[#classBreakdownFields + 1] = report.guildHomepageTag == "PVE" and "PVE"
        or report.guildHomepageTag == "PVP" and "PVP" or report.guildHomepageTag == "RP" and "RP" or "NORMAL"
    classBreakdownFields[#classBreakdownFields + 1] = report.rules and report.rules.classLock == true and "1" or "0"
    classBreakdownFields[#classBreakdownFields + 1] = iRC:NormalizeGuildClass(report.rules and report.rules.guildClass)
    classBreakdownFields[#classBreakdownFields + 1] = cleanGuildLanguage(report.guildPreferredLanguage)
    classBreakdownFields[#classBreakdownFields + 1] = serializeRaces(report.races)
    classBreakdownFields[#classBreakdownFields + 1] = tostring(report.serverName or ""):gsub("[%c|]", ""):sub(1, 80)
    for _, bucket in ipairs({ "PVE", "PVP" }) do
        local progress = report.progress and report.progress[bucket]
        classBreakdownFields[#classBreakdownFields + 1] = progress and tostring(progress.completed) or ""
        classBreakdownFields[#classBreakdownFields + 1] = progress and tostring(progress.total) or ""
    end
    classBreakdownFields[#classBreakdownFields + 1] = serializeRaidProgress(report.progress)
    local pvp = report.progress and report.progress.PVP
    classBreakdownFields[#classBreakdownFields + 1] = pvp and pvp.highestRank ~= nil and tostring(pvp.highestRank) or ""
    classBreakdownFields[#classBreakdownFields + 1] = pvp and pvp.score ~= nil and tostring(pvp.score) or ""
    classBreakdownFields[#classBreakdownFields + 1] = serializeRaidBossProgress(report.progress)
    send(GRID_PREFIX, table.concat(classBreakdownFields, SEP), "CHANNEL", CHANNEL_NAME)
    iRC:DebugMsg(iRC:Text("RACEGRID_GUILD_REPORT_SENT", report.guildName, report.activeLevel60,
        report.activeMembers, report.activePlayers, report.members), 3)
    return true
end

local lastRefreshActivityAt

function RaceGrid:GetRefreshCooldownRemaining()
    if not lastRefreshActivityAt then return 0 end
    return math.max(0, REFRESH_COOLDOWN - (GetTime() - lastRefreshActivityAt))
end

-- Only call synchronously from an actual UI OnClick handler.
function RaceGrid:PublishFromClick()
    if not self:IsEnabled() then return false end
    local remaining = self:GetRefreshCooldownRemaining()
    if remaining > 0 then
        iRC:DebugMsg(iRC:Text("RACEGRID_REFRESH_COOLDOWN_ACTIVE", math.ceil(remaining)), 3)
        return false
    end
    lastRefreshActivityAt = GetTime()
    self:BroadcastReport(true)
    return true
end

function RaceGrid:Refresh()
    if iRC:DeferLowTraffic("traffic:guild-statistics-refresh", function() RaceGrid:Refresh() end) then return end
    iRC:DebugMsg(iRC:Text("RACEGRID_INITIALIZED", iRC:Text(self:IsEnabled() and "RACEGRID_SHARING_ENABLED" or "RACEGRID_SHARING_DISABLED")), 3)
    if not self:IsEnabled() then return end
    self:EnsureChannel()
    if C_Timer and C_Timer.After then
        C_Timer.After(2, function()
            RaceGrid:BroadcastReport()
        end)
    end
end

-- Incoming report parsing and deferred work --------------------------------

local function parseProgressSummary(parts, first, members)
    local progress = {}
    for index, bucket in ipairs({ "PVE", "PVP" }) do
        local completedValue, totalValue = parts[first + (index - 1) * 2], parts[first + (index - 1) * 2 + 1]
        if completedValue ~= nil and completedValue ~= "" or totalValue ~= nil and totalValue ~= "" then
            local completed = validNumber(completedValue, 0, 32)
            local total = validNumber(totalValue, bucket == "PVP" and 0 or 1, 32)
            if not completed or not total or completed > total then return nil, false end
            progress[bucket] = { completed = completed, total = total }
        end
    end
    local raidCounts = tostring(parts[first + 4] or "")
    if #raidCounts > 80 then return nil, false end
    if raidCounts ~= "" then
        if not progress.PVE or not iRC.Progress then return nil, false end
        local raids, seen, completed, partial = {}, {}, 0, 0
        for token in raidCounts:gmatch("[^,]+") do
            local idText, countText = token:match("^(%d+):(%d+)$")
            local id, count = tonumber(idText), tonumber(countText)
            local size = iRC.Progress:GetRaidSize(id)
            if not size or not count or count > members or seen[id] then return nil, false end
            seen[id] = true
            local state = count >= size and "CLEARED" or count >= size / 2 and "YELLOW" or "NONE"
            if state == "CLEARED" then completed = completed + 1
            elseif state == "YELLOW" then partial = partial + 1 end
            raids[#raids + 1] = { id = id, count = count, size = size, state = state }
        end
        if #raids ~= progress.PVE.total or completed ~= progress.PVE.completed then return nil, false end
        table.sort(raids, function(a, b) return a.id < b.id end)
        progress.PVE.raids, progress.PVE.partial = raids, partial
    end
    local rankValue, scoreValue = parts[first + 5], parts[first + 6]
    if rankValue ~= nil and rankValue ~= "" or scoreValue ~= nil and scoreValue ~= "" then
        local rank = validNumber(rankValue, 0, 14)
        local score = validNumber(scoreValue, 0, members * 14)
        if not progress.PVP or not rank or not score or score < rank
            or (rank == 0 and score ~= 0) then return nil, false end
        progress.PVP.highestRank, progress.PVP.score = rank, score
    end
    local bossCounts = tostring(parts[first + 7] or "")
    if bossCounts ~= "" then
        if #bossCounts > 100 or not progress.PVE or not progress.PVE.raids then return nil, false end
        local byID = {}
        for _, raid in ipairs(progress.PVE.raids) do byID[raid.id] = raid end
        for token in bossCounts:gmatch("[^,]+") do
            local idText, fullText, halfText, totalText = token:match("^(%d+):(%d+):(%d+):(%d+)$")
            local raid = byID[tonumber(idText)]
            local full, half, total = tonumber(fullText), tonumber(halfText), tonumber(totalText)
            if not raid or raid.bossesTotal or not full or not half or not total
                or not iRC.Progress.GetRaidBossCount or total ~= iRC.Progress:GetRaidBossCount(raid.id)
                or full > half or half > total
                or (full == total) ~= (raid.state == "CLEARED")
                or (half == total) ~= (raid.state ~= "NONE") then return nil, false end
            raid.bossesFull, raid.bossesHalf, raid.bossesTotal = full, half, total
        end
    end
    return progress, true
end

local function parseGuildReport(parts)
    if parts[1] ~= "GUILD_REPORT" or parts[2] ~= WIRE_VERSION then return nil end
    if not iRC:IsGuildDirectoryScopeSupported(parts.serverRuleset) then return nil end
    local name, guid, guildName, race = parts[3], parts[4], parts[5], normalizeRaceToken(parts[6])
    local level60 = validNumber(parts[7], 0, 10000)
    local active = validNumber(parts[8], 0, 10000)
    local members = validNumber(parts[9], 1, 10000)
    local averageLevel = validNumber(parts[10], 1, 100, true)
    local timestamp = validNumber(parts[11], 0, time() + 300)
    local deaths = validNumber(parts[12], 0, 10000000)
    if not name or name == "" or #name > 80 or not guid or guid == "" or #guid > 80 then return nil end
    if not guildName or guildName == "" or #guildName > 80 or not race or not level60 or not active or not members or not averageLevel or not timestamp or not deaths then return nil end
    if level60 > members or active > members then return nil end
    local classes, classTotal = {}, 0
    for index, class in ipairs({ "DRUID", "ROGUE", "HUNTER", "WARRIOR", "MAGE", "PRIEST", "WARLOCK", "PALADIN", "SHAMAN" }) do
        local count = validNumber(parts[12 + index], 0, members)
        if not count then return nil end
        classes[class], classTotal = count, classTotal + count
    end
    if classTotal > members then return nil end
    local rules, rulesKnown = nil, false
    if parts[22] ~= nil then
        -- Mask 256 means the guild report was assembled during first-start
        -- bootstrap and intentionally does not claim authoritative rules.
        local mask = validNumber(parts[22], 0, 767)
        local sameRaceLevel = validNumber(parts[23], 1, 60)
        local guildGroupsLevel = validNumber(parts[24], 1, 60)
        if not mask or not sameRaceLevel or not guildGroupsLevel then return nil end
        if mask ~= 256 then
            local function enabled(flag) return math.floor(mask / flag) % 2 == 1 end
            rulesKnown = true
            rules = {
                nativeTongueOnly = enabled(1), selfFoundOnly = enabled(2),
                level60GuildFound = enabled(4), allowLevel60WithoutSelfFound = enabled(8),
                sameRaceGroupsOnly = enabled(16), allowLevel60MixedRaceGroups = enabled(32),
                guildGroupsOnly = enabled(64), sameRaceMinimumLevel = sameRaceLevel,
                guildFoundTradeExceptions = enabled(128),
                classLock = enabled(512),
                guildMapEnabled = parts[29] == "1",
                raceLock = parts[30] == "1",
                guildGroupsMinimumLevel = guildGroupsLevel,
            }
        end
    end
    local guildContacts = tostring(parts[25] or "")
    if #guildContacts > 140 or guildContacts:find("[%c]") then return nil end
    local addonVersion = parts[26]
    local activeLevel60, activeMembers
    if parts[27] ~= nil and parts[27] ~= "" or parts[28] ~= nil and parts[28] ~= "" then
        activeLevel60 = validNumber(parts[27], 0, members)
        activeMembers = validNumber(parts[28], 0, members)
        if not activeLevel60 or not activeMembers or activeLevel60 > activeMembers then return nil end
    end
    local rawOnlineMask = parts[31]
    local guildContactsOnlineMask = validNumber(rawOnlineMask or "0", 0, 31)
    local pureGuildFoundPresent = guildContactsOnlineMask ~= nil and (parts[32] == "0" or parts[32] == "1")
    if rules then rules.guildFoundOnly = pureGuildFoundPresent and parts[32] == "1" or false end
    local iconField = pureGuildFoundPresent and validNumber(parts[33] or "", 0, #iRC.GuildHomepageIcons) or nil
    local guildHomepageIcon = iconField and math.floor(iconField) or 0
    local faction = tostring(parts[34] or "")
    if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    local descriptionStart = 35
    guildContactsOnlineMask = guildContactsOnlineMask or 0
    local guildDescription = tostring(parts[descriptionStart] or "")
    local guildDescriptionTimestamp = tonumber(parts[descriptionStart + 1]) or 0
    local guildDescriptionEditedBy = tostring(parts[descriptionStart + 2] or "")
    if #guildDescription > iRC.GuildHomepageDescriptionMaxLength or guildDescription:find("[%c]")
        or iRC:ContainsProfanity(guildDescription)
        or #guildDescriptionEditedBy > 80 or guildDescriptionEditedBy:find("[%c]") then return nil end
    local classBreakdownMode = tostring(parts[descriptionStart + 3] or "ALL")
    if classBreakdownMode ~= "RANGE" and classBreakdownMode ~= "MAX" then classBreakdownMode = "ALL" end
    local classBreakdownMinLevel = validNumber(parts[descriptionStart + 4] or "1", 1, 60) or 1
    local classBreakdownMaxLevel = validNumber(parts[descriptionStart + 5] or "60", classBreakdownMinLevel, 60) or 60
    if classBreakdownMode == "ALL" then classBreakdownMinLevel, classBreakdownMaxLevel = 1, 60
    elseif classBreakdownMode == "MAX" then classBreakdownMinLevel, classBreakdownMaxLevel = 60, 60 end
    local classBreakdownClasses, classBreakdownTotal = {}, 0
    for index, class in ipairs({ "DRUID", "ROGUE", "HUNTER", "WARRIOR", "MAGE", "PRIEST", "WARLOCK", "PALADIN", "SHAMAN" }) do
        local count = validNumber(parts[descriptionStart + 5 + index] or tostring(classes[class] or 0), 0, members)
        if not count then return nil end
        classBreakdownClasses[class], classBreakdownTotal = count, classBreakdownTotal + count
    end
    if classBreakdownTotal > members then return nil end
    local guildHomepageTag = tostring(parts[descriptionStart + 15] or "NORMAL")
    if guildHomepageTag ~= "PVE" and guildHomepageTag ~= "PVP" and guildHomepageTag ~= "RP" then
        guildHomepageTag = "NORMAL"
    end
    if rules then
        local rawClassLockFlag = parts[descriptionStart + 16]
        if rawClassLockFlag ~= nil then
            local classLockFlag = tostring(rawClassLockFlag)
            local guildClass = iRC:NormalizeGuildClass(parts[descriptionStart + 17])
            if classLockFlag ~= "0" and classLockFlag ~= "1" then return nil end
            if classLockFlag == "1" and guildClass == "" then return nil end
            rules.classLock = classLockFlag == "1"
            rules.guildClass = guildClass
        else
            rules.guildClass = iRC:NormalizeGuildClass(rules.guildClass)
        end
        if rules.classLock and rules.raceLock then return nil end
    end
    local guildPreferredLanguage = cleanGuildLanguage(parts[descriptionStart + 18])
    local races, validRaces = parseRaces(parts[descriptionStart + 19], members)
    if not validRaces then return nil end
    local serverName = tostring(parts[descriptionStart + 20] or "")
    if #serverName > 80 or serverName:find("[%c|]") then return nil end
    local progress, validProgress = parseProgressSummary(parts, descriptionStart + 21, members)
    if not validProgress then return nil end
    return {
        serverRuleset = parts.serverRuleset, serverName = serverName,
        name = name, guid = guid, guildName = guildName, race = race,
        membersLevel60 = level60, activePlayers = active, members = members,
        activeLevel60 = activeLevel60, activeMembers = activeMembers,
        averageLevel = averageLevel, timestamp = timestamp, guildDeaths = deaths,
        classes = classes, classBreakdownClasses = classBreakdownClasses, races = races,
        rules = rules, rulesKnown = rulesKnown,
        guildContacts = guildContacts,
        guildContactsOnlineMask = guildContactsOnlineMask,
        guildDescription = guildDescription, guildDescriptionTimestamp = guildDescriptionTimestamp,
        guildDescriptionEditedBy = guildDescriptionEditedBy,
        guildHomepageIcon = guildHomepageIcon,
        guildHomepageTag = guildHomepageTag,
        guildPreferredLanguage = guildPreferredLanguage,
        classBreakdownMode = classBreakdownMode,
        classBreakdownMinLevel = classBreakdownMinLevel,
        classBreakdownMaxLevel = classBreakdownMaxLevel,
        progress = progress,
        faction = faction,
        addonVersion = addonVersion,
        source = "iRC guild report",
    }
end

local cacheRequests, observedCacheOffers, offeredCachePayloads, incomingCacheTransfers = {}, {}, {}, {}
local cacheRequestBySender = {}
local CACHE_REQUEST_SENDER_COOLDOWN = 10

local reportWorkQueue, reportWorkHead, reportWorkTail, reportWorkByKey = {}, 1, 0, {}
local reportWorkScheduled, reportWorkDirty = false, false
local REPORT_WORK_SPACING = 0.2
local MAX_REPORT_WORK = 64
local handleMessage
local cacheChunkWorkQueue, cacheChunkWorkHead, cacheChunkWorkTail = {}, 1, 0
local cacheChunkWorkScheduled = false
local MAX_CACHE_CHUNK_WORK = MAX_CACHE_PACKAGES * MAX_CACHE_PARTS
local reportWorkPaused = false
local pendingPublicDetails = {}
local PUBLIC_DETAILS_LIFETIME, MAX_PUBLIC_DETAIL_SENDERS = 120, 64
local cacheSendQueue, cacheSendHead, cacheSendTail = {}, 1, 0
local cacheSendScheduled = false

local function processNextCacheSend()
    local packet = cacheSendQueue[cacheSendHead]
    if not packet then cacheSendScheduled = false; return end
    local status = iRC:GetPerformanceQueueStatus()
    if status.outgoing >= 32 or iRC:IsChatMessagingLocked() then
        C_Timer.After(0.5, processNextCacheSend)
        return
    end
    cacheSendQueue[cacheSendHead] = nil
    cacheSendHead = cacheSendHead + 1
    if packet.guildKey == iRC:GetGuildKey() and packet.serverRuleset == iRC:GetGuildDirectoryScope() then
        if send(GRID_PREFIX, packet.message, "WHISPER", packet.target) == false then
            iRC:DebugMsg("Cached guild report packet send was not confirmed for " .. tostring(packet.target) .. ".", 2)
        end
    end
    if cacheSendHead <= cacheSendTail then C_Timer.After(0.35, processNextCacheSend)
    else cacheSendQueue, cacheSendHead, cacheSendTail, cacheSendScheduled = {}, 1, 0, false end
end

local function queueCachePayload(requestId, guildName, checksum, payload, target)
    local scope = iRC:GetGuildDirectoryScope()
    if not scope or not iRC:IsGuildDirectoryPacketSupported(payload) then return false end
    local hex = bytesToHex(payload)
    local header = table.concat({ "CACHE_DATA", WIRE_VERSION, requestId, guildName,
        MAX_CACHE_PARTS, MAX_CACHE_PARTS, checksum, "" }, SEP) .. "@" .. scope
    local chunkSize = math.min(CACHE_CHUNK_SIZE, 255 - #header - 1)
    if chunkSize < 1 then return false end
    local total = math.ceil(#hex / chunkSize)
    if total < 1 or total > MAX_CACHE_PARTS then return false end
    if cacheSendTail - cacheSendHead + 1 + total > MAX_CACHE_PACKAGES * MAX_CACHE_PARTS then
        iRC:DebugMsg("Cached guild report send buffer is full; the transfer can be requested again.", 2)
        return false
    end
    local guildKey = iRC:GetGuildKey()
    for part = 1, total do
        local chunk = hex:sub((part - 1) * chunkSize + 1, part * chunkSize)
        local message = table.concat({ "CACHE_DATA", WIRE_VERSION, requestId, guildName, part, total, checksum, chunk }, SEP)
        cacheSendTail = cacheSendTail + 1
        cacheSendQueue[cacheSendTail] = { message = message, target = target, guildKey = guildKey, serverRuleset = scope }
    end
    -- Saved packets contain no live unit data. Send them steadily, including
    -- in combat, without filling the shared addon-message queue in one burst.
    if not cacheSendScheduled then
        cacheSendScheduled = true
        C_Timer.After(0, processNextCacheSend)
    end
    iRC:DebugMsg("Queued " .. tostring(total) .. " cached guild report packet(s) for " .. tostring(guildName) .. ".", 3)
    return true
end

local function cacheChunkQueueSize()
    return math.max(0, cacheChunkWorkTail - cacheChunkWorkHead + 1)
end

local function processNextCacheChunks()
    -- Keep complete packet sequences in this bounded buffer, rather than putting
    -- every chunk into the small shared queue where other chunks could replace it.
    local combat = iRC:IsCombatTrafficBlocked()
    for _ = 1, 2 do
        local work = cacheChunkWorkQueue[cacheChunkWorkHead]
        if not work then break end
        cacheChunkWorkQueue[cacheChunkWorkHead] = nil
        cacheChunkWorkHead = cacheChunkWorkHead + 1
        local ok, err = pcall(handleMessage, work.prefix, work.message, work.sender, work.distribution, true)
        if not ok and geterrorhandler then geterrorhandler()(err) end
    end
    cacheChunkWorkScheduled = false
    if cacheChunkWorkHead <= cacheChunkWorkTail then
        cacheChunkWorkScheduled = true
        C_Timer.After(combat and 0.1 or 0.03, processNextCacheChunks)
    else
        cacheChunkWorkQueue, cacheChunkWorkHead, cacheChunkWorkTail = {}, 1, 0
    end
end

local function queueCacheChunk(prefix, message, sender, distribution)
    if cacheChunkQueueSize() >= MAX_CACHE_CHUNK_WORK then return end
    cacheChunkWorkTail = cacheChunkWorkTail + 1
    cacheChunkWorkQueue[cacheChunkWorkTail] = {
        prefix = prefix, message = message, sender = sender, distribution = distribution,
    }
    if not cacheChunkWorkScheduled then
        cacheChunkWorkScheduled = true
        C_Timer.After(0.03, processNextCacheChunks)
    end
end

local function processNextReportWork()
    if reportWorkHead > reportWorkTail then reportWorkScheduled = false; return end
    local workIndex = reportWorkHead
    local paused = iRC:IsLowTrafficMode()
    if paused then
        -- Received reports and cached replies only use saved fields. Let these
        -- small jobs run while live roster reads and UI work remain paused.
        while workIndex <= reportWorkTail and not reportWorkQueue[workIndex].combatSafe do
            workIndex = workIndex + 1
        end
    end
    if paused and workIndex > reportWorkTail then
        if not reportWorkPaused then iRC:DebugMsg("Guild report processing paused until combat traffic resumes.", 3) end
        reportWorkPaused = true
        C_Timer.After(0.5, processNextReportWork)
        return
    end
    if not paused then
        if reportWorkPaused then iRC:DebugMsg("Guild report processing resumed after combat.", 3) end
        reportWorkPaused = false
    end
    local work = reportWorkQueue[workIndex]
    if workIndex == reportWorkHead then
        reportWorkQueue[reportWorkHead] = nil
        reportWorkHead = reportWorkHead + 1
    else
        -- This queue has at most 64 entries. Close the gap so paused jobs keep
        -- their order and completed cached replies do not consume queue slots.
        for index = workIndex, reportWorkTail - 1 do reportWorkQueue[index] = reportWorkQueue[index + 1] end
        reportWorkQueue[reportWorkTail] = nil
        reportWorkTail = reportWorkTail - 1
    end
    if work then
        reportWorkByKey[work.key] = nil
        local ok, err = true, nil
        if work.serverRuleset == iRC:GetGuildDirectoryScope() then ok, err = pcall(work.run) end
        if not ok and geterrorhandler then geterrorhandler()(err) end
    end
    reportWorkScheduled = false
    if reportWorkHead <= reportWorkTail and C_Timer and C_Timer.After then
        reportWorkScheduled = true
        C_Timer.After(REPORT_WORK_SPACING, processNextReportWork)
    else
        reportWorkQueue, reportWorkHead, reportWorkTail = {}, 1, 0
        if reportWorkDirty then
            reportWorkDirty = false
            if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
        end
    end
end

local function queueReportWork(key, callback, timestamp, combatSafe)
    if not C_Timer or not C_Timer.After then
        callback()
        return
    end
    local existing = reportWorkByKey[key]
    if existing then
        if not timestamp or not existing.timestamp or timestamp >= existing.timestamp then
            existing.run, existing.timestamp = callback, timestamp
        end
        return
    end
    if reportWorkTail - reportWorkHead + 1 >= MAX_REPORT_WORK then
        local dropped = reportWorkQueue[reportWorkHead]
        reportWorkQueue[reportWorkHead] = nil
        reportWorkHead = reportWorkHead + 1
        if dropped then reportWorkByKey[dropped.key] = nil end
    end
    local work = { key = key, run = callback, timestamp = timestamp, combatSafe = combatSafe == true,
        serverRuleset = iRC:GetGuildDirectoryScope() }
    reportWorkTail = reportWorkTail + 1
    reportWorkQueue[reportWorkTail] = work
    reportWorkByKey[key] = work
    if not reportWorkScheduled then
        reportWorkScheduled = true
        C_Timer.After(REPORT_WORK_SPACING, processNextReportWork)
    end
end

local function holdPublicDetail(parts, sender)
    local now, count, oldestKey, oldestAt = cacheTime(), 0, nil, math.huge
    for key, entry in pairs(pendingPublicDetails) do
        if now - entry.seenAt > PUBLIC_DETAILS_LIFETIME then pendingPublicDetails[key] = nil
        else
            count = count + 1
            if entry.seenAt < oldestAt then oldestKey, oldestAt = key, entry.seenAt end
        end
    end
    local key, kind = tostring(parts.serverRuleset) .. ":" .. fullNameKey(sender), parts[1]
    local entry = pendingPublicDetails[key]
    if not entry then
        if count >= MAX_PUBLIC_DETAIL_SENDERS then pendingPublicDetails[oldestKey] = nil end
        entry = { seenAt = now, packets = {} }
        pendingPublicDetails[key] = entry
    end
    local previous, timestamp = entry.packets[kind], tonumber(parts[3]) or 0
    if previous and timestamp <= previous.timestamp then return end
    entry.seenAt = now
    entry.packets[kind] = { timestamp = timestamp, sender = sender,
        message = table.concat(parts, SEP) .. SEP .. "@" .. tostring(parts.serverRuleset or "") }
    iRC:DebugMsg("Guild report details saved until the base report arrives from " .. tostring(sender) .. ".", 3)
end

local function storeIncomingReport(report)
    local lowCpu = iRC:IsPerformanceMode() and C_Timer and C_Timer.After
    local stored = RaceGrid:StoreGuildReport(report, lowCpu, true)
    if stored then
        if iRC.RecordRelayReceipt then
            iRC:RecordRelayReceipt(report.relayedBy and "directoryCache" or "directory", report.relayedBy or report.name,
                report.name, report.timestamp, true)
        end
        local key = tostring(report.serverRuleset) .. ":" .. fullNameKey(report.name)
        local pending = pendingPublicDetails[key]
        pendingPublicDetails[key] = nil
        if pending and cacheTime() - pending.seenAt <= PUBLIC_DETAILS_LIFETIME then
            -- Use the normal validation again, now that the matching base exists.
            -- Class details for a newer snapshot can wait for that snapshot too.
            for _, kind in ipairs({ "GUILD_DESC", "GUILD_CLASS_BREAKDOWN" }) do
                local packet = pending.packets[kind]
                if packet then handleMessage(GRID_PREFIX, packet.message, packet.sender, "CHANNEL", true) end
            end
        end
    end
    if stored and lowCpu then reportWorkDirty = true end
    return stored
end

function RaceGrid:ClearCachedReportsForTesting()
    if not iRC:IsTestAdmin() then return nil end
    local servers = iRCDB and iRCDB.globalRaceGrid and iRCDB.globalRaceGrid.servers
    local removed = 0
    if type(servers) == "table" then
        for _, serverStore in pairs(servers) do
            if type(serverStore) == "table" then
                if type(serverStore.guildReports) == "table" then
                    for _ in pairs(serverStore.guildReports) do removed = removed + 1 end
                end
                serverStore.guildReports = {}
                serverStore.guildActivity = {}
            end
        end
    end
    wipe(reportWorkQueue)
    reportWorkHead, reportWorkTail = 1, 0
    wipe(reportWorkByKey)
    reportWorkDirty = false
    wipe(cacheChunkWorkQueue)
    cacheChunkWorkHead, cacheChunkWorkTail = 1, 0
    wipe(cacheSendQueue)
    cacheSendHead, cacheSendTail = 1, 0
    wipe(incomingChunks)
    wipe(completedChannelPackages)
    wipe(incomingCacheTransfers)
    wipe(cacheRequests)
    wipe(cacheRequestBySender)
    wipe(pendingPublicDetails)
    setCacheUpdating(false)
    if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
    return removed
end

-- Cached-report offer/request protocol -------------------------------------

local activeDirectoryScope
function RaceGrid:CheckRuleset()
    local scope = iRC:GetGuildDirectoryScope()
    if scope == activeDirectoryScope then return scope end
    activeDirectoryScope = scope
    -- Only transient directory work is discarded. Each saved ruleset cache
    -- remains intact, and unrelated layer/admin routes keep their versions.
    for _, queue in ipairs({ reportWorkQueue, reportWorkByKey, cacheChunkWorkQueue, cacheSendQueue,
        cacheRequests, observedCacheOffers, offeredCachePayloads, incomingCacheTransfers,
        cacheRequestBySender, pendingPublicDetails }) do wipe(queue) end
    for _, packets in ipairs({ incomingChunks, completedChannelPackages }) do
        for key in pairs(packets) do
            if key:sub(1, #GRID_PREFIX + 1) == GRID_PREFIX .. ":" then packets[key] = nil end
        end
    end
    reportWorkHead, reportWorkTail, cacheChunkWorkHead, cacheChunkWorkTail, cacheSendHead, cacheSendTail = 1, 0, 1, 0, 1, 0
    reportWorkDirty = false
    lastCacheOpenRequestAt, lastRefreshActivityAt = nil, nil
    setCacheUpdating(false)
    self:MarkLocalReportDirty()
    return scope
end

-- Peers advertise timestamps first. The requester chooses only newer data and
-- asks one sender for the payload, avoiding repeated copies of the same report.
local function cleanCacheState()
    local now = cacheTime()
    local wallTime = GetTime()
    for sender, request in pairs(cacheRequestBySender) do
        if type(request) ~= "table" or wallTime - (request.receivedAt or 0) > CACHE_TRANSFER_TIMEOUT then
            cacheRequestBySender[sender] = nil
        end
    end
    for requestId, request in pairs(cacheRequests) do
        if type(request) ~= "table"
            or now - (request.lastActivityAt or request.startedAt or 0) > CACHE_TRANSFER_TIMEOUT
            or now - (request.startedAt or 0) > MAX_CACHE_REQUEST_LIFETIME then cacheRequests[requestId] = nil end
    end
    for requestId, observed in pairs(observedCacheOffers) do
        if type(observed) ~= "table" or wallTime - (observed.lastActivityAt or observed.startedAt or 0) > CACHE_TRANSFER_TIMEOUT then observedCacheOffers[requestId] = nil end
    end
    for requestId, offered in pairs(offeredCachePayloads) do
        if type(offered) ~= "table" or wallTime - (offered.lastActivityAt or offered.startedAt or 0) > CACHE_TRANSFER_TIMEOUT then offeredCachePayloads[requestId] = nil end
    end
    local count, oldestKey, oldestAt = 0, nil, nil
    for key, transfer in pairs(incomingCacheTransfers) do
        if type(transfer) ~= "table" or now - (transfer.lastActivityAt or transfer.startedAt or 0) > CACHE_TRANSFER_TIMEOUT then
            incomingCacheTransfers[key] = nil
        else
            count = count + 1
            if not oldestAt or transfer.startedAt < oldestAt then oldestKey, oldestAt = key, transfer.startedAt end
        end
    end
    return count, oldestKey
end

local function sendCacheOffers(requestId, requester, allRulesets)
    local now = time()
    local scope = iRC:GetGuildDirectoryScope()
    observedCacheOffers[requestId] = observedCacheOffers[requestId] or { startedAt = GetTime(), guilds = {} }
    for _, report in ipairs(directoryReports()) do
        local timestamp = type(report) == "table" and tonumber(report.timestamp) or 0
        local hasSenderIdentity = type(report) == "table" and type(report.name) == "string" and report.name ~= ""
            and type(report.guid) == "string" and report.guid ~= ""
        if hasSenderIdentity and (allRulesets or report.serverRuleset == scope)
            and report.activeLevel60 ~= nil and not isMutedOlympusGuild(report.guildName)
            and timestamp > 0 and now - timestamp <= REPORT_MAX_AGE then
            local snapshot, guildName = report, report.guildName
            local function offer()
                if not iRC:IsGuildConnectionActive() or not iRC:IsGuildMemberName(requester) then return end
                local observed = observedCacheOffers[requestId]
                if not observed or GetTime() - (observed.lastActivityAt or observed.startedAt or 0) > CACHE_TRANSFER_TIMEOUT then return end
                observed.lastActivityAt = GetTime()
                local payload = serializeGuildReport(snapshot, true)
                if not payload then return end
                local checksum = payloadChecksum(payload)
                local guildKey = normalizeGuildName(guildName) .. ":" .. checksum
                local cacheHop = math.max(0, math.min(1, math.floor(tonumber(snapshot.cacheHop) or 0)))
                local reportTimestamp = tonumber(snapshot.timestamp) or 0
                local identityKey = allRulesets and snapshot.serverRuleset .. ":" .. normalizeGuildName(guildName) .. ":#" .. payloadChecksum(RaceGrid:GetReportIdentity(snapshot))
                    or snapshot.serverRuleset .. ":" .. normalizeGuildName(guildName)
                local best = observed.guilds[identityKey]
                if best and (best.timestamp > reportTimestamp
                    or (best.timestamp == reportTimestamp and (best.cacheHop or 1) < cacheHop)
                    or (best.timestamp == reportTimestamp and (best.cacheHop or 1) == cacheHop
                        and fullNameKey(best.sender) < fullNameKey(iRC:GetPlayerName()))) then return end
                -- Retain the payload before advertising it. Forever may deliver
                -- SendAddonMessage successfully without a truthy return value;
                -- tying retention to that value created offers that could not
                -- answer the requester's subsequent CACHE_GET.
                local offered = offeredCachePayloads[requestId]
                    or { startedAt = GetTime(), requester = requester, guilds = {} }
                offeredCachePayloads[requestId] = offered
                offered.requester = requester
                offered.lastActivityAt = GetTime()
                offered.guilds[guildKey] = {
                    payload = payload, timestamp = reportTimestamp, checksum = checksum, cacheHop = cacheHop,
                }
                -- The identity digest keeps offers bounded even with long
                -- character, guild and realm names. The payload retains the
                -- complete origin; receivers verify it against this digest.
                local fields = { "CACHE_OFFER", WIRE_VERSION, requestId, allRulesets and "*" or requester,
                    guildName, reportTimestamp, checksum, cacheHop }
                if allRulesets then
                    fields[#fields + 1] = snapshot.serverRuleset
                    fields[#fields + 1] = "#" .. payloadChecksum(RaceGrid:GetReportIdentity(snapshot))
                end
                if send(GRID_PREFIX, table.concat(fields, SEP), "GUILD") then
                    iRC:DebugMsg(iRC:Text("RACEGRID_CACHE_OFFER_SENT", guildName, requester), 3)
                end
            end
            queueReportWork("cache-offer:" .. requestId .. ":" .. RaceGrid:GetReportIdentity(snapshot), offer, timestamp, true)
        end
    end
end

local function requestBestCacheOffers(requestId)
    local request = cacheRequests[requestId]
    if not request then return end
    -- A delayed discovery may outlive the other clients' retained offers.
    -- Ask again rather than requesting a snapshot they have already discarded.
    if GetTime() - (request.lastOfferAtWall or request.createdAt) > CACHE_TRANSFER_TIMEOUT then
        cacheRequests[requestId] = nil
        iRC:DebugMsg("Cached guild report offers expired; requesting fresh offers.", 3)
        RaceGrid:RequestGuildCache()
        return
    end
    if not request.discoveryDone then
        local quietFor = cacheTime() - (request.lastOfferAt or request.startedAt)
        if quietFor < CACHE_REQUEST_WINDOW then
            C_Timer.After(CACHE_REQUEST_WINDOW - quietFor, function() requestBestCacheOffers(requestId) end)
            return
        end
        request.discoveryDone = true
    end
    local requested, knownIdentities, unlabelledSnapshots = 0, {}, nil
    local knownReports = directoryReports()
    for _, report in ipairs(knownReports) do
        knownIdentities[report.serverRuleset .. ":" .. normalizeGuildName(report.guildName) .. ":#"
            .. payloadChecksum(RaceGrid:GetReportIdentity(report))] = report
    end
    for guildKey, offer in pairs(request.offers) do
        local localReport
        if offer.identityHash then
            localReport = knownIdentities[guildKey]
        else
            localReport = getServerStore(offer.serverRuleset).guildReports[reportKey(offer.guildName, offer.serverName)]
        end
        if not localReport then
            -- Older peers can offer the same saved snapshot without a realm.
            -- Compare its full payload, including reporter GUID and origin,
            -- rather than treating a shared guild name as proof of identity.
            if not unlabelledSnapshots then
                unlabelledSnapshots = {}
                for _, report in ipairs(knownReports) do
                    local payload = serializeGuildReport(report, true)
                    if payload then
                        local older = payload:gsub("\t[^\t]*(\t@[%w%-]+)$", "%1")
                        local unlabelled = older:gsub("(\t@[%w%-]+)$", "\t%1")
                        local key = report.serverRuleset .. ":" .. normalizeGuildName(report.guildName) .. ":"
                        unlabelledSnapshots[key .. payloadChecksum(older)] = report
                        unlabelledSnapshots[key .. payloadChecksum(unlabelled)] = report
                    end
                end
            end
            localReport = unlabelledSnapshots[offer.serverRuleset .. ":" .. normalizeGuildName(offer.guildName) .. ":" .. offer.checksum]
        end
        local localTimestamp = localReport and localReport.activeLevel60 ~= nil
            and (tonumber(localReport.timestamp) or 0) or 0
        -- A report timestamp identifies the snapshot. A lower cache hop does
        -- not make the same snapshot newer and previously caused it to be
        -- downloaded again whenever the short recent-receive window expired.
        local shouldRequest = offer.timestamp > localTimestamp
        local selectionKey = normalizeGuildName(offer.guildName) .. ":" .. offer.checksum
        if shouldRequest and not request.selected[selectionKey] then
            request.selected[selectionKey] = offer
            requested = requested + 1
            send(GRID_PREFIX, table.concat({ "CACHE_GET", WIRE_VERSION, requestId, offer.guildName,
                offer.timestamp, offer.checksum }, SEP), "WHISPER", offer.sender)
            iRC:DebugMsg(iRC:Text("RACEGRID_CACHE_REQUEST_SENT", offer.guildName, offer.sender), 3)
        end
    end
    if requested > 0 then request.lastActivityAt = cacheTime(); setCacheUpdating(true) end
    if requested == 0 then
        if next(request.selected) == nil and next(request.offers) ~= nil then
            request.complete = true
            setCacheUpdating(false)
        end
    end
end

function RaceGrid:RequestGuildCache()
    if not self:CheckRuleset() then return false end
    if iRC:DeferLowTraffic("traffic:guild-cache-request", function() RaceGrid:RequestGuildCache() end) then return false end
    if not self:IsEnabled() or not iRC:IsGuildConnectionActive() then return false end
    cleanCacheState()
    for _, request in pairs(cacheRequests) do
        if type(request) == "table" and not request.complete then
            iRC:DebugMsg("Cached Guild List request skipped because another request is still active.", 3)
            return false
        end
    end
    local requestId = string.format("%x%x", time() % 0xFFFFFF, math.floor(GetTime() * 1000) % 0xFFFF)
        .. payloadChecksum(iRC:GetPlayerName())
    cacheRequests[requestId] = { startedAt = cacheTime(), createdAt = GetTime(), offers = {}, selected = {} }
    if not send(GRID_PREFIX, table.concat({ "CACHE_REQUEST", WIRE_VERSION, requestId, "ALL" }, SEP), "GUILD") then
        cacheRequests[requestId] = nil
        return false
    end
    setCacheUpdating(true)
    iRC:DebugMsg(iRC:Text("RACEGRID_CACHE_DISCOVERY_SENT"), 3)
    if C_Timer and C_Timer.After then C_Timer.After(CACHE_REQUEST_WINDOW, function() requestBestCacheOffers(requestId) end) end
    return true
end

function RaceGrid:RequestGuildCacheFromOpen()
    local now = GetTime and GetTime() or 0
    if lastCacheOpenRequestAt and now - lastCacheOpenRequestAt < CACHE_OPEN_REQUEST_COOLDOWN then return false end
    if not self:RequestGuildCache() then return false end
    lastCacheOpenRequestAt = now
    return true
end

local function handleCacheMessage(parts, sender, distribution)
    local kind, requestId = parts[1], parts[3]
    if parts[2] ~= WIRE_VERSION or type(requestId) ~= "string" or not requestId:match("^[0-9a-f]+$")
        or #requestId > 24 or not iRC:IsGuildConnectionActive() or not iRC:IsGuildMemberName(sender) then return true end
    local transferCount, oldestTransfer = cleanCacheState()
    if kind == "CACHE_REQUEST" and distribution == "GUILD" then
        local senderKey, now = fullNameKey(sender), GetTime()
        local previous = cacheRequestBySender[senderKey]
        if previous and (previous.requestId == requestId
            or now - previous.receivedAt < CACHE_REQUEST_SENDER_COOLDOWN) then return true end
        cacheRequestBySender[senderKey] = { requestId = requestId, receivedAt = now }
        sendCacheOffers(requestId, sender, parts[4] == "ALL")
        iRC:DebugMsg(iRC:Text("RACEGRID_CACHE_DISCOVERY_RECEIVED", sender), 3)
        return true
    elseif kind == "CACHE_OFFER" and distribution == "GUILD" then
        if not cacheRequests[requestId] and not observedCacheOffers[requestId] then return true end
        local requester, guildName = parts[4], tostring(parts[5] or "")
        local timestamp, checksum = validNumber(parts[6], 0, time() + 300), tostring(parts[7] or ""):lower()
        local cacheHop = validNumber(parts[8] or "0", 0, 1)
        if guildName == "" or #guildName > 80 or isMutedOlympusGuild(guildName) or not timestamp or not cacheHop
            or #checksum ~= 8 or not checksum:match("^[0-9a-f]+$") then return true end
        local origin = parts[9] or parts.serverRuleset
        local serverName = tostring(parts[10] or "")
        local identityHash = serverName:match("^#([0-9a-f]+)$")
        if identityHash and #identityHash ~= 8 then return true end
        if identityHash then serverName = "" end
        if not iRC:IsGuildDirectoryScopeSupported(origin) or #serverName > 80 or serverName:find("[%c|]") then return true end
        local guildKey = identityHash and origin .. ":" .. normalizeGuildName(guildName) .. ":#" .. identityHash
            or origin .. ":" .. reportKey(guildName, serverName)
        local observed = observedCacheOffers[requestId] or { startedAt = GetTime(), guilds = {} }
        observedCacheOffers[requestId] = observed
        observed.lastActivityAt = GetTime()
        local current = observed.guilds[guildKey]
        if not current or timestamp > current.timestamp
            or (timestamp == current.timestamp and cacheHop < (current.cacheHop or 1))
            or (timestamp == current.timestamp and cacheHop == (current.cacheHop or 1)
                and fullNameKey(sender) < fullNameKey(current.sender)) then
            observed.guilds[guildKey] = { timestamp = timestamp, cacheHop = cacheHop, sender = sender }
        end
        if requester == "*" or iRC:NormalizeName(requester) == iRC:NormalizeName(iRC:GetPlayerName()) then
            local request = cacheRequests[requestId]
            if request then
                local offer = request.offers[guildKey]
                if not offer or timestamp > offer.timestamp
                    or (timestamp == offer.timestamp and cacheHop < (offer.cacheHop or 1))
                    or (timestamp == offer.timestamp and cacheHop == (offer.cacheHop or 1)
                        and fullNameKey(sender) < fullNameKey(offer.sender)) then
                    request.offers[guildKey] = {
                        guildName = guildName, timestamp = timestamp, checksum = checksum,
                        serverRuleset = origin, serverName = serverName,
                        identityHash = identityHash,
                        cacheHop = cacheHop, sender = sender,
                    }
                    request.lastOfferAt, request.lastActivityAt = cacheTime(), cacheTime()
                    request.lastOfferAtWall, request.complete = GetTime(), nil
                    setCacheUpdating(true)
                    if request.discoveryDone then requestBestCacheOffers(requestId) end
                end
            end
        end
        return true
    elseif kind == "CACHE_GET" and distribution == "WHISPER" then
        local guildName, timestamp, checksum = tostring(parts[4] or ""), tonumber(parts[5]), tostring(parts[6] or ""):lower()
        if isMutedOlympusGuild(guildName) then return true end
        local offered = offeredCachePayloads[requestId]
        if not offered or iRC:NormalizeName(offered.requester) ~= iRC:NormalizeName(sender) then return true end
        local snapshot = offered and offered.guilds[normalizeGuildName(guildName) .. ":" .. checksum]
        if not snapshot or snapshot.timestamp ~= timestamp or snapshot.checksum ~= checksum then return true end
        if not parts.cacheSendQueued then
            parts.cacheSendQueued = true
            queueReportWork("cache-send:" .. fullNameKey(sender) .. ":" .. requestId .. ":"
                .. normalizeGuildName(guildName) .. ":" .. checksum,
                function() handleCacheMessage(parts, sender, distribution) end, nil, true)
            return true
        end
        local now = GetTime()
        if snapshot.servedAt and now - snapshot.servedAt <= CACHE_TRANSFER_TIMEOUT then
            iRC:DebugMsg("Duplicate cached Guild List transfer request ignored for "
                .. guildName .. " from " .. iRC:FormatPlayerName(sender) .. ".", 3)
            return true
        end
        if queueCachePayload(requestId, guildName, checksum, snapshot.payload, sender) then
            snapshot.servedAt = now
            offered.lastActivityAt = now
        end
        return true
    elseif kind == "CACHE_DATA" and distribution == "WHISPER" then
        local guildName = tostring(parts[4] or "")
        if isMutedOlympusGuild(guildName) then return true end
        local part, total = tonumber(parts[5]), tonumber(parts[6])
        local checksum, chunk = tostring(parts[7] or ""):lower(), tostring(parts[8] or "")
        local request = cacheRequests[requestId]
        local selectionKey = normalizeGuildName(guildName) .. ":" .. checksum
        local selected = request and request.selected[selectionKey]
        if not request or not selected or iRC:NormalizeName(selected.sender) ~= iRC:NormalizeName(sender)
            or normalizeGuildName(selected.guildName) ~= normalizeGuildName(guildName)
            or selected.checksum ~= checksum
            or not part or not total or total < 1 or total > MAX_CACHE_PARTS or part < 1 or part > total
            or #checksum ~= 8 or not checksum:match("^[0-9a-f]+$") or not chunk:match("^[0-9a-fA-F]+$") then return true end
        setCacheUpdating(true)
        local key = fullNameKey(sender) .. ":" .. requestId .. ":" .. normalizeGuildName(guildName) .. ":" .. checksum
        local transfer = incomingCacheTransfers[key]
        if not transfer or transfer.total ~= total then
            if not transfer and transferCount >= MAX_CACHE_PACKAGES and oldestTransfer then
                incomingCacheTransfers[oldestTransfer] = nil
            end
            transfer = { startedAt = cacheTime(), total = total, parts = {}, guildName = guildName, checksum = checksum }
            incomingCacheTransfers[key] = transfer
        end
        if not transfer.parts[part] then
            request.lastActivityAt = cacheTime()
            transfer.lastActivityAt = cacheTime()
        end
        transfer.parts[part] = chunk
        iRC:DebugMsg(iRC:Text("RACEGRID_CACHE_PACKAGE_RECEIVED", part, total, guildName, sender), 3)
        for index = 1, total do if not transfer.parts[index] then return true end end
        incomingCacheTransfers[key] = nil
        local payload = hexToBytes(table.concat(transfer.parts))
        if not payload or payloadChecksum(payload) ~= checksum then return true end
        queueReportWork("cache:" .. selectionKey, function()
            local report = parseGuildReport(split(payload))
            if not report or normalizeGuildName(report.guildName) ~= normalizeGuildName(guildName)
                or report.serverRuleset ~= selected.serverRuleset
                or selected.identityHash and payloadChecksum(RaceGrid:GetReportIdentity(report)) ~= selected.identityHash
                or not selected.identityHash and (report.serverName or "") ~= selected.serverName
                or tonumber(report.timestamp) ~= selected.timestamp
                or time() - (tonumber(report.timestamp) or 0) > REPORT_MAX_AGE then return end
            report.cacheHop, report.relayedBy = 1, sender
            if storeIncomingReport(report) then
                iRC:CheckForNewVersion(report.addonVersion)
                iRC:DebugMsg(iRC:Text("RACEGRID_CACHE_REPORT_RECEIVED", report.guildName, sender), 3)
            end
        end, selected.timestamp, true)
        request.selected[selectionKey] = nil
        local pending
        for _ in pairs(request.selected) do pending = true; break end
        if not pending then
            request.complete = true
            setCacheUpdating(false)
        end
        return true
    end
    return false
end

handleMessage = function(prefix, message, sender, distribution, queued, channelTarget)
    if not PREFIX_SCOPES[prefix] or not RaceGrid:IsEnabled() then return end
    if prefix == GRID_PREFIX then RaceGrid:CheckRuleset() end
    if iRC:NormalizeName(sender) == iRC:NormalizeName(iRC:GetPlayerName()) then return end
    if not validatePacketProtocol(prefix, message, sender, distribution) then return end
    if (distribution == "CHANNEL" or distribution == "WHISPER" or distribution == "GUILD"
        or distribution == "PARTY" or distribution == "RAID")
        and message:match("^LAYER_") then
        local ownGuild = isOwnGuildSender(sender)
        local groupMessage = distribution == "PARTY" or distribution == "RAID"
        local groupMember = groupMessage and iRC.GuildMap and iRC.GuildMap.IsLayerGroupMember
            and iRC.GuildMap:IsLayerGroupMember(sender)
        local expectedReply = distribution == "WHISPER" and iRC.LayerSync and iRC.LayerSync:IsExpectedReply(message, sender)
        local friend = distribution == "WHISPER" and iRC.LayerPeers and iRC.LayerPeers:IsKnownFriend(sender)
        local trusted = distribution == "GUILD" and ownGuild
            or groupMessage and groupMember
            or not groupMessage and distribution ~= "GUILD"
                and (distribution == "CHANNEL" or ownGuild or expectedReply or friend or RaceGrid:IsKnownChannelMember(sender))
        if not trusted or not iRC.GuildMap then return end
        local layerParts = split(message)
        if tostring(layerParts[2] or "") ~= LAYER_WIRE_VERSION then return end
        if iRC.LayerSync and iRC.LayerSync:IsMessage(layerParts[1]) then
            return iRC.LayerSync:Receive(message, distribution, sender, channelTarget)
        end
        if layerParts[1] == "LAYER_STATE" then
            iRC.GuildMap:ReceiveLayerState(layerParts, sender)
        elseif layerParts[1] == "LAYER_TRANSITION" and (distribution == "WHISPER" or distribution == "GUILD" or groupMessage) then
            iRC.GuildMap:ReceiveLayerTransition(layerParts, sender)
        end
        return
    end
    if distribution == "CHANNEL" and isOwnGuildSender(sender) and message:match("^GUILD_") then return end
    if not queued and distribution == "WHISPER" and message:match("^CACHE_DATA\t")
        and C_Timer and C_Timer.After then
        queueCacheChunk(prefix, message, sender, distribution)
        return
    end
    local publicParts
    if distribution == "CHANNEL" and message:match("^GUILD_REPORT\t") then
        publicParts = split(message)
        if isMutedOlympusGuild(publicParts[5]) then return end
        local guildKey = reportKey(publicParts[5], publicParts[55])
        if guildKey ~= "" then
            local existing = getServerStore(publicParts.serverRuleset).guildReports[guildKey]
            if existing and (tonumber(existing.lastSeen) or 0) > time() - RECENT_REPORT_WINDOW then return end
            if not queued and C_Timer and C_Timer.After then
                queueReportWork("public:" .. publicParts.serverRuleset .. ":" .. guildKey .. ":" .. tostring(publicParts[4]), function()
                    handleMessage(prefix, message, sender, distribution, true)
                end, tonumber(publicParts[11]) or 0, true)
                return
            end
        end
    end
    if not queued and distribution == "CHANNEL" and message:match("^GUILD_DESC\t")
        and C_Timer and C_Timer.After then
        queueReportWork("public-description:" .. fullNameKey(sender), function()
            handleMessage(prefix, message, sender, distribution, true)
        end, tonumber((split(message))[3]) or 0, true)
        return
    end
    local reportKind = message:match("^([A-Z_]+)\t")
    if (reportKind == "GUILD_REPORT" or reportKind == "GUILD_DESC" or reportKind == "GUILD_CLASS_BREAKDOWN")
        and not queued and C_Timer and C_Timer.After then
        -- Base reports and their extra details must keep separate queue entries.
        local fields = publicParts or split(message)
        local key = "public:" .. reportKind .. ":" .. tostring(fields.serverRuleset) .. ":" .. fullNameKey(sender)
        if reportKind == "GUILD_REPORT" then key = key .. ":" .. normalizeGuildName(fields[5]) end
        queueReportWork(key, function() handleMessage(prefix, message, sender, distribution, true) end,
            tonumber(fields[reportKind == "GUILD_REPORT" and 11 or 3]) or 0, true)
        return
    end
    local parts = publicParts or split(message)
    if parts[1] == "ADMIN_PRESENCE_REQUEST" and distribution == "CHANNEL" then
        local requestId, requester = tostring(parts[3] or ""), tostring(parts[4] or "")
        local requestVersion = tostring(parts[2] or "")
        iRC:DebugMsg(string.format("Admin probe request received from %s (protocol %s, request %s, via %s).",
            tostring(sender), requestVersion, requestId, tostring(distribution)), 3)
        if requestVersion == ADMIN_WIRE_VERSION
            and requestId:match("^[0-9a-f]+$") and #requestId <= 24
            and iRC:NormalizeName(requester) == iRC:NormalizeName(sender) then
            local senderKey, now = fullNameKey(sender), GetTime and GetTime() or 0
            if not adminProbeBySender[senderKey] or now - adminProbeBySender[senderKey] >= 30 then
                adminProbeBySender[senderKey] = now
                local guildName = GetGuildInfo and GetGuildInfo("player") or ""
                local responseSent = send(ADMIN_PREFIX, table.concat({ "ADMIN_PRESENCE_RESPONSE", requestVersion, requestId,
                    tostring(iRC.Version or "Unknown"), tostring(guildName or ""):gsub("[%c]", " "):sub(1, 80) }, SEP),
                    "WHISPER", sender)
                iRC:DebugMsg(string.format("Admin probe response to %s for request %s: %s.",
                    tostring(sender), requestId, responseSent and "sent" or "failed"), 3)
            else
                iRC:DebugMsg(string.format("Admin probe request %s from %s ignored by the response cooldown.",
                    requestId, tostring(sender)), 3)
            end
        else
            iRC:DebugMsg(string.format("Admin probe request from %s rejected (protocol=%s, requester=%s).",
                tostring(sender), requestVersion, requester), 3)
        end
        return
    elseif parts[1] == "ADMIN_PRESENCE_RESPONSE" and distribution == "WHISPER" then
        local recentRequest, responseAge = isRecentAdminRequestId(parts[3])
        if iRC:IsTestAdmin() and tostring(parts[2] or "") == ADMIN_WIRE_VERSION
            and recentRequest then
            rememberAdminVersion(sender, parts[4], parts[5], true)
            iRC:DebugMsg(string.format("Admin probe response accepted from %s: iRC %s, request %s, %.1fs delay.",
                tostring(sender), tostring(parts[4] or "Unknown"), tostring(parts[3] or ""), responseAge or 0), 3)
        elseif iRC:IsTestAdmin() then
            iRC:DebugMsg(string.format("Admin probe response from %s rejected (protocol=%s, stale request=%s, latest=%s).",
                tostring(sender), tostring(parts[2] or ""), tostring(parts[3] or ""),
                tostring(adminPresence.requestId or "")), 3)
        end
        return
    end
    if parts[1] and parts[1]:match("^CACHE_") and handleCacheMessage(parts, sender, distribution) then return end
    if parts[1] == "GUILD_DESC" and parts[2] == WIRE_VERSION then
        local timestamp, editedBy, value = tonumber(parts[3]), tostring(parts[4] or ""), tostring(parts[5] or "")
        if timestamp and timestamp > 0 and timestamp <= time() + 300 and #editedBy <= 40 and not editedBy:find("[%c]")
            and #value <= iRC.GuildHomepageDescriptionMaxLength and not value:find("[%c]")
            and not iRC:ContainsProfanity(value) then
            local hasBase = false
            for _, report in pairs(getServerStore(parts.serverRuleset).guildReports) do
                if iRC:NormalizeName(report.name) == iRC:NormalizeName(sender) then hasBase = true end
                if iRC:NormalizeName(report.name) == iRC:NormalizeName(sender)
                    and timestamp > math.floor(tonumber(report.guildDescriptionTimestamp) or 0) then
                    report.guildDescription, report.guildDescriptionTimestamp, report.guildDescriptionEditedBy = value, timestamp, editedBy
                    if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
                    break
                end
            end
            if not hasBase then holdPublicDetail(parts, sender) end
        end
        return
    elseif parts[1] == "GUILD_CLASS_BREAKDOWN" and parts[2] == WIRE_VERSION then
        local reportTimestamp = tonumber(parts[3])
        local mode = tostring(parts[4] or "")
        local minLevel, maxLevel = tonumber(parts[5]), tonumber(parts[6])
        local filteredClasses, filteredTotal = {}, 0
        local validClasses = true
        for index, class in ipairs({ "DRUID", "ROGUE", "HUNTER", "WARRIOR", "MAGE", "PRIEST", "WARLOCK", "PALADIN", "SHAMAN" }) do
            local count = tonumber(parts[6 + index])
            if not count or count ~= math.floor(count) or count < 0 then validClasses = false break end
            filteredClasses[class], filteredTotal = count, filteredTotal + count
        end
        local classLockFlag = tostring(parts[17] or "0")
        local guildClass = iRC:NormalizeGuildClass(parts[18])
        local guildPreferredLanguage = cleanGuildLanguage(parts[19])
        local progress, validProgress = parseProgressSummary(parts, 22, 10000)
        local validClassLock = (classLockFlag == "0" or classLockFlag == "1")
            and (classLockFlag ~= "1" or guildClass ~= "")
        if reportTimestamp and reportTimestamp > 0 and reportTimestamp <= time() + 300
            and (mode == "ALL" or mode == "RANGE" or mode == "MAX")
            and minLevel and minLevel == math.floor(minLevel) and minLevel >= 1 and minLevel <= 60
            and maxLevel and maxLevel == math.floor(maxLevel) and maxLevel >= minLevel and maxLevel <= 60
            and validClasses and validClassLock and validProgress then
            local needsBase = true
            for key, report in pairs(getServerStore(parts.serverRuleset).guildReports) do
                if iRC:NormalizeName(report.name) == iRC:NormalizeName(sender)
                    and (tonumber(report.timestamp) or 0) >= reportTimestamp then needsBase = false end
                if iRC:NormalizeName(report.name) == iRC:NormalizeName(sender)
                    and tonumber(report.timestamp) == reportTimestamp and filteredTotal <= (tonumber(report.members) or 0)
                    and not (classLockFlag == "1" and report.rules and report.rules.raceLock == true) then
                    for _, raid in ipairs(progress.PVE and progress.PVE.raids or {}) do
                        if raid.count > (tonumber(report.members) or 0) then return end
                    end
                    local races, validRaces = parseRaces(parts[20], tonumber(report.members) or 0)
                    if not validRaces then return end
                    report.classBreakdownMode = mode
                    report.classBreakdownMinLevel = mode == "MAX" and 60 or mode == "ALL" and 1 or minLevel
                    report.classBreakdownMaxLevel = mode == "MAX" and 60 or mode == "ALL" and 60 or maxLevel
                    report.classBreakdownClasses = filteredClasses
                    if next(progress) then report.progress = progress end
                    if races then report.races = races end
                    local serverName = tostring(parts[21] or "")
                    if #serverName > 80 or serverName:find("[%c|]") then return end
                    if serverName ~= "" then
                        report.serverName = serverName
                        local reports = getServerStore(parts.serverRuleset).guildReports
                        reports[key] = nil
                        reports[reportKey(report.guildName, serverName)] = report
                    end
                    local guildHomepageTag = tostring(parts[16] or "NORMAL")
                    report.guildHomepageTag = guildHomepageTag == "PVE" and "PVE"
                        or guildHomepageTag == "PVP" and "PVP" or guildHomepageTag == "RP" and "RP" or "NORMAL"
                    if not report.rulesInherited then
                        report.rules = report.rules or {}
                        report.rules.classLock = classLockFlag == "1" and guildClass ~= ""
                        report.rules.guildClass = guildClass
                    end
                    if guildPreferredLanguage ~= "" then
                        report.guildPreferredLanguage = guildPreferredLanguage
                    end
                    if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
                    break
                end
            end
            if needsBase then holdPublicDetail(parts, sender) end
        end
        return
    end
    local report = parseGuildReport(parts)
    -- WoW may qualify the channel sender with its realm while the profile in
    -- the payload uses the character's short name. Compare them using iRC's
    -- canonical character-name form without weakening the sender check.
    if not report or isMutedOlympusGuild(report.guildName)
        or iRC:NormalizeName(report.name) ~= iRC:NormalizeName(sender) then return end
    rememberAdminVersion(sender, report.addonVersion, report.guildName)
    if distribution == "CHANNEL" then
        local ownGuildName = GetGuildInfo and GetGuildInfo("player")
        if ownGuildName and normalizeGuildName(report.guildName) == normalizeGuildName(ownGuildName)
            and report.serverRuleset == iRC:GetGuildDirectoryScope()
            and (not report.serverName or report.serverName == "" or GetRealmName and report.serverName == GetRealmName()) then return end
    end
    iRC:CheckForNewVersion(report.addonVersion)
    storeIncomingReport(report)
    iRC:DebugMsg(iRC:Text("RACEGRID_GUILD_REPORT_RECEIVED", report.guildName, report.activeLevel60 or 0,
        report.activeMembers or 0, report.activePlayers, report.members), 3)
end

-- Leaderboard aggregation ---------------------------------------------------

function iRC:GetGlobalRaceOverview()
    local result = {}
    local now = time()
    for _, report in ipairs(directoryReports()) do
        local timestamp = type(report) == "table" and tonumber(report.timestamp) or nil
        if not timestamp or timestamp <= 0 or now - timestamp > REPORT_MAX_AGE or isMutedOlympusGuild(report.guildName)
            or (not iRC:IsLowTrafficMode() and iRC:ContainsProfanity(report.guildDescription)) then
            local store = getServerStore(report.serverRuleset)
            local key = reportKey(report.guildName, report.serverName)
            store.guildReports[key], store.guildActivity[key] = nil, nil
        elseif normalizeRaceToken(report.race) and (tonumber(report.members) or 0) > 0 then
            report.cached = (tonumber(report.cacheHop) or 0) > 0 or now - timestamp > STALE_AFTER
            result[#result + 1] = report
        end
    end
    return result
end

local DIRECTORY_SORT_FIELDS = {
    MEMBERS = { "members" },
    NAME = {},
}

local function guildDirectoryOrder(a, b, sortKey)
    -- PvP uses the sum of reported lifetime ranks; PvE uses raid clears.
    -- Max-level counts remain report statistics and do not affect ordering.
    if sortKey == "PVE" or sortKey == "PVP" then
        local first = a.progress and a.progress[sortKey]
        local second = b.progress and b.progress[sortKey]
        if sortKey == "PVP" then
            local firstScore, secondScore = first and tonumber(first.score), second and tonumber(second.score)
            if (firstScore ~= nil) ~= (secondScore ~= nil) then return firstScore ~= nil end
            if firstScore ~= nil then
                if firstScore ~= secondScore then return firstScore > secondScore end
                local firstRank, secondRank = tonumber(first.highestRank) or 0, tonumber(second.highestRank) or 0
                if firstRank ~= secondRank then return firstRank > secondRank end
            end
        else
        local firstTotal, secondTotal = first and tonumber(first.total), second and tonumber(second.total)
        local firstKnown = firstTotal ~= nil and firstTotal > 0
        local secondKnown = secondTotal ~= nil and secondTotal > 0
        if firstKnown ~= secondKnown then return firstKnown end
        if firstKnown then
            local firstCount, secondCount = tonumber(first.completed) or 0, tonumber(second.completed) or 0
            local proportion = firstCount * secondTotal - secondCount * firstTotal
            if proportion ~= 0 then return proportion > 0 end
            if firstCount ~= secondCount then return firstCount > secondCount end
            local firstPartial, secondPartial = tonumber(first.partial) or 0, tonumber(second.partial) or 0
            if firstPartial ~= secondPartial then return firstPartial > secondPartial end
            local firstFull, firstHalf, secondFull, secondHalf = 0, 0, 0, 0
            for _, raid in ipairs(first.raids or {}) do
                firstFull = firstFull + (tonumber(raid.bossesFull) or 0)
                firstHalf = firstHalf + (tonumber(raid.bossesHalf) or 0)
            end
            for _, raid in ipairs(second.raids or {}) do
                secondFull = secondFull + (tonumber(raid.bossesFull) or 0)
                secondHalf = secondHalf + (tonumber(raid.bossesHalf) or 0)
            end
            if firstFull ~= secondFull then return firstFull > secondFull end
            if firstHalf ~= secondHalf then return firstHalf > secondHalf end
        end
        end
    end
    for _, field in ipairs(DIRECTORY_SORT_FIELDS[sortKey] or {}) do
        -- Older reports can lack activity fields; unknown follows known zero.
        local first, second = tonumber(a[field]) or -1, tonumber(b[field]) or -1
        if first ~= second then return first > second end
    end
    local first, second = normalizeGuildName(a.guildName), normalizeGuildName(b.guildName)
    if first ~= second then return first < second end
    return RaceGrid:GetReportIdentity(a) < RaceGrid:GetReportIdentity(b)
end

function iRC:GetGuildDirectoryOverview(sortKey)
    if sortKey ~= "MEMBERS" and sortKey ~= "NAME" and sortKey ~= "PVP" then sortKey = "PVE" end
    local groups = {}
    if RaceGrid:IsEnabled() then
        for _, report in ipairs(self:GetGlobalRaceOverview()) do groups[RaceGrid:GetReportIdentity(report)] = report end
    end
    for _, report in ipairs(RaceGrid:BuildOwnGuildReports()) do
        if not isMutedOlympusGuild(report.guildName) then
            RaceGrid:StoreGuildReport(report, true)
            groups[RaceGrid:GetReportIdentity(report)] = report
        end
    end

    local result = {}
    for _, group in pairs(groups) do
        if group.faction ~= "Alliance" and group.faction ~= "Horde" then
            group.faction = ALLIANCE_RACES[group.race] and "Alliance" or "Horde"
        end
        result[#result + 1] = group
    end
    table.sort(result, function(a, b) return guildDirectoryOrder(a, b, sortKey) end)
    self:DebugMsg(self:Text("RACEGRID_SUMMARY", #result), 3)
    return result, "irc_guilds"
end

-- Existing callers can continue using the previous overview entry point.
-- Both names expose the same directory without competitive placements.
function iRC:GetRaceGridOverview(sortKey)
    return self:GetGuildDirectoryOverview(sortKey)
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
for _, event in ipairs({ "ACTIVE_GAME_MODE_UPDATED", "GAME_RULES_CHANGED" }) do
    if not C_EventUtils or not C_EventUtils.IsEventValid or C_EventUtils.IsEventValid(event) then frame:RegisterEvent(event) end
end
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:RegisterEvent("CHAT_MSG_CHANNEL")
frame:RegisterEvent("CHAT_MSG_SYSTEM")
if not C_EventUtils or not C_EventUtils.IsEventValid or C_EventUtils.IsEventValid("CHANNEL_ROSTER_UPDATE") then
    frame:RegisterEvent("CHANNEL_ROSTER_UPDATE")
end
if not C_EventUtils or not C_EventUtils.IsEventValid or C_EventUtils.IsEventValid("CHAT_MSG_CHANNEL_LIST") then
    frame:RegisterEvent("CHAT_MSG_CHANNEL_LIST")
end
if not C_EventUtils or not C_EventUtils.IsEventValid or C_EventUtils.IsEventValid("CHANNEL_UI_UPDATE") then
    frame:RegisterEvent("CHANNEL_UI_UPDATE")
end
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= iRC.Name then return end
        local gridReady = registerPrefix(GRID_PREFIX)
        local adminReady = registerPrefix(ADMIN_PREFIX)
        local layerReady
        if not iRC.LayerDetectionUnavailable then
            layerReady = registerPrefix(LAYER_PREFIX)
            registerPrefix("LayerSwap")
        end
        iRC:DebugMsg(string.format("Comms initialized: %s/%s=%s, %s/%s=%s, %s/%s=%s.",
            GRID_PREFIX, WIRE_VERSION, tostring(gridReady == true),
            LAYER_PREFIX, LAYER_WIRE_VERSION, tostring(layerReady == true),
            ADMIN_PREFIX, ADMIN_WIRE_VERSION, tostring(adminReady == true)), 3)
    elseif event == "PLAYER_LOGIN" then
        invalidateChannelRoster()
        channelJoinStartedAt = GetTime and GetTime() or 0
        -- Reuse the channel if WoW restored it. The delayed join handles
        -- sessions that still need a channel slot.
        if getChannelId() then hideChannelFromChatWindows(CHANNEL_NAME) end
        RaceGrid:ScheduleChannelJoin(10)
        -- Let WoW finish restoring the player's normal chat channels before
        -- adding any hidden data channels.
        if C_Timer and C_Timer.After then
            C_Timer.After(iRC:GetStartupTrafficDelay(), function()
                externalReady = true
                RaceGrid:Refresh()
            end)
        else
            externalReady = true
            RaceGrid:Refresh()
        end
        if C_Timer and C_Timer.NewTicker then C_Timer.NewTicker(REPORT_INTERVAL, function()
            RaceGrid:BroadcastReport()
        end) end
    elseif event == "PLAYER_ENTERING_WORLD" or event == "ACTIVE_GAME_MODE_UPDATED" or event == "GAME_RULES_CHANGED" then
        RaceGrid:CheckRuleset()
    elseif event == "CHANNEL_UI_UPDATE" then
        invalidateChannelRoster()
        if getChannelId() then
            hideChannelFromChatWindows(CHANNEL_NAME)
            if iRC.LayerSync then iRC.LayerSync:OnChannelReady() end
        elseif not channelJoinReady and channelJoinStartedAt > 0 and hasRestoredServerChannel() then
            -- Wait for the rest of Blizzard's auto-joined channels to settle.
            RaceGrid:ScheduleChannelJoin(3)
        end
    elseif event == "CHANNEL_ROSTER_UPDATE" then
        local displayIndex, rosterCount = ...
        invalidateChannelRoster()
        if iRC.LayerSync then iRC.LayerSync:OnChannelReady() end
        if adminPresence.requestedAt > 0 and time() - adminPresence.requestedAt <= 10 then
            refreshAdminChannelRoster(displayIndex, rosterCount)
        end
    elseif event == "CHAT_MSG_ADDON" then
        local prefix, message, distribution, sender = ...
        if iRC:HasSecretValues(prefix, message, distribution, sender) then return end
        if prefix == "LayerSwap" then
            if not iRC.LayerDetectionUnavailable and iRC:AcceptIncomingAddonTraffic(prefix, message, distribution, sender, "layerswap")
                and iRC.GuildMap then iRC.GuildMap:ReceiveLayerSwapMessage(message, sender, distribution) end
            return
        end
        local scope = PREFIX_SCOPES[prefix]
        if not scope then return end
        local channelTarget
        if prefix == LAYER_PREFIX and distribution == "CHANNEL" then
            channelTarget = select(7, ...)
            if not iRC.LayerSync or not iRC.LayerSync:IsChannelTarget(channelTarget)
                or not iRC:IsGuildDirectoryPacketCurrent(message) then return end
        end
        if not validatePacketProtocol(prefix, message, sender, distribution) then return end
        if not iRC:AcceptIncomingAddonTraffic(prefix, message, distribution, sender, scope) then return end
        handleMessage(prefix, message, sender, distribution, nil, channelTarget)
    elseif event == "CHAT_MSG_CHANNEL_LIST" or event == "CHAT_MSG_SYSTEM" then
        captureAdminChannelList(...)
    elseif event == "CHAT_MSG_CHANNEL" then
        local message, sender = ...
        local channelName = select(9, ...)
        -- Forever can mark channel-event values as secret during encounters.
        -- Secret values cannot be compared or passed through Lua string APIs.
        if iRC:IsSecretValue(message) or iRC:IsSecretValue(sender)
            or iRC:IsSecretValue(channelName) then return end
        if iRC:NormalizeName(sender) == iRC:NormalizeName(iRC:GetPlayerName()) then return end
        local publicPrefix = type(message) == "string" and message:match("^(iRC[%w]+):") or nil
        local scope = publicPrefix and PREFIX_SCOPES[publicPrefix] or nil
        if channelName == CHANNEL_NAME and scope then
            if publicPrefix == GRID_PREFIX then RaceGrid:CheckRuleset() end
            if not iRC:AcceptIncomingAddonTraffic(publicPrefix, message, "CHANNEL", sender, scope .. "-wire") then return end
            local decoded = decodeChannelWire(publicPrefix, message, sender)
            -- Same-guild reports are already assembled locally. Admin
            -- presence probes still need to reach every channel member.
            if decoded and validatePacketProtocol(publicPrefix, decoded, sender, "CHANNEL")
                and iRC:AcceptIncomingAddonTraffic(publicPrefix, decoded, "CHANNEL", sender, scope .. "-channel")
                and (not isOwnGuildSender(sender) or not decoded:match("^GUILD_")) then
                handleMessage(publicPrefix, decoded, sender, "CHANNEL")
            end
        end
    end
end)
