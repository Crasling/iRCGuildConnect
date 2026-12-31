local _, private = ...
local iRC = private and private.iRC
if not iRC then return end

-- Guild connection protocol
--
-- This module owns the shared guild state carried on iRC's main addon prefix:
-- activation, live member profiles, rules, permissions, homepage settings,
-- enforcement incidents, and their startup/periodic synchronization. Feature
-- modules such as Recruitment, Identity, and Professions parse their own
-- packets after this file routes the message to them.

-- Wire format and short-lived session state ---------------------------------

local SEP = "\t"
local WIRE_VERSION = "10"
-- Warning bits changed from "disabled" to "enabled" in 0.5.9. Keep this
-- package on its own version so mixed clients cannot silently invert settings.
local GUILD_SETTINGS_VERSION = "2"
local SECONDS_PER_DAY = 86400
local lastPresencePollAt = 0
local ACTIVATION_REQUEST_COOLDOWN = 10
local lastActivationRequestAt, lastActivationRequestGuild
local guildUpdatePending = false
local ignoreGuildUpdatesUntil = 0
local seenGroupViolations = {}
local RULE_AUTHORITY_TIMEOUT = 90
local RULE_AUTHORITY_STARTUP_GRACE = 15
local incidentUploadAt = {}
local guildFoundAuditUploadAt = {}
local profileUIRefreshPending = false
local pendingHello = {}
local pendingRulesBroadcast
local profileDebugSummary = { count = 0, names = {}, scheduled = false }
local rulesAckSummaries = {}
iRC.ConnectionSessionStartedAt = time()

-- Small transport and scheduling helpers -----------------------------------

local function displayPlayerList(names)
    return (tostring(names or ""):gsub("[^,]+", function(name)
        local leading, player, trailing = name:match("^(%s*)(.-)(%s*)$")
        return leading .. iRC:FormatPlayerName(player) .. trailing
    end))
end

local function registerPrefix(prefix)
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then return C_ChatInfo.RegisterAddonMessagePrefix(prefix) end
end

local function send(prefix, message, distribution, target)
    return iRC:SendAddonTraffic(prefix, message, distribution, target)
end

local function schedulePresenceReview()
    if not C_Timer or not C_Timer.After then return end
    C_Timer.After(5, function()
        if iRC.CheckPresenceMismatches then iRC:CheckPresenceMismatches() end
    end)
end

local function split(message)
    local values = {}
    message = tostring(message or "") .. SEP
    for value in message:gmatch("(.-)" .. SEP) do values[#values + 1] = value end
    return values
end

-- Live member profiles ------------------------------------------------------

-- Profiles use fixed field positions for wire compatibility. Some retired
-- fields remain as zeroes/placeholders so released clients keep reading all
-- later fields at the same indexes.
local function profileWireParts(profile)
    local evidence = profile.selfFoundEvidence or {}
    return {
        iRC.Version, profile.name or "Unknown", profile.guid or "", profile.race or "Unknown", profile.class or "UNKNOWN",
        tostring(profile.level or 1), "0", profile.selfFound and "1" or "0",
        "0", "0", "0",
        "@", "",
        evidence.status or "UNVERIFIED",
        tostring(math.floor((tonumber(evidence.firstSelfFoundAt) or 0) / SECONDS_PER_DAY)),
        tostring(math.floor((tonumber(evidence.endedAt) or 0) / SECONDS_PER_DAY)),
        "0",
        profile.shareGlobalRaceGrid and "1" or "0",
        "0", -- Reserved former test-admin field; keep the wire layout compatible.
        profile.hideChatIcon and "1" or "0",
        profile.currentGroupRuleViolation and "1" or "0",
        profile.deadGuid or "",
        "1", -- Current death/ghost state is authoritative.
    }
end

local function addProfileParts(parts, profile)
    for _, value in ipairs(profileWireParts(profile)) do parts[#parts + 1] = value end
    return table.concat(parts, SEP)
end

local function profileFromWire(parts, startIndex)
    local name = parts[startIndex + 1]
    if not name or name == "" then return nil end
    return {
        addonVersion = parts[startIndex] or "Unknown", name = name, guid = parts[startIndex + 2] or "",
        race = parts[startIndex + 3] or "Unknown", class = parts[startIndex + 4] or "UNKNOWN",
        level = tonumber(parts[startIndex + 5]) or 1,
        selfFound = parts[startIndex + 7] == "1",
        selfFoundEvidence = {
            status = parts[startIndex + 13] or "UNVERIFIED",
            firstSelfFoundAt = (tonumber(parts[startIndex + 14]) or 0) * SECONDS_PER_DAY,
            endedAt = (tonumber(parts[startIndex + 15]) or 0) * SECONDS_PER_DAY,
        },
        lastSeen = time(),
        shareGlobalRaceGrid = parts[startIndex + 17] == "1",
        hideChatIcon = parts[startIndex + 19] == "1",
        currentGroupRuleViolation = parts[startIndex + 20] == "1",
        deadGuid = parts[startIndex + 21] or "",
        deathStateKnown = parts[startIndex + 22] == "1",
    }
end

local function scheduleProfileUIRefresh()
    -- Several HELLO replies can arrive together. Coalesce their UI work into
    -- one refresh instead of rebuilding visible lists for every packet.
    if iRC:DeferLowTraffic("ui:profiles", scheduleProfileUIRefresh) then return end
    if profileUIRefreshPending then return end
    if not C_Timer or not C_Timer.After then
        if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
        if iRC.ConnectionDashboard then iRC.ConnectionDashboard:RefreshIfShown() end
        return
    end
    profileUIRefreshPending = true
    C_Timer.After(0.25, function()
        profileUIRefreshPending = false
        if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
        if iRC.ConnectionDashboard then iRC.ConnectionDashboard:RefreshIfShown() end
    end)
end

local function summarizeProfileDebug(sender)
    -- Debug mode reports a useful total instead of printing one line per guild
    -- member during a presence poll in a large guild.
    if not iRC:GetSettings().debugMode then return end
    local key = iRC:NormalizeName(sender)
    if not profileDebugSummary.names[key] then
        profileDebugSummary.names[key] = true
        profileDebugSummary.count = profileDebugSummary.count + 1
    end
    if profileDebugSummary.scheduled or not C_Timer or not C_Timer.After then return end
    profileDebugSummary.scheduled = true
    C_Timer.After(2, function()
        local count = profileDebugSummary.count
        profileDebugSummary = { count = 0, names = {}, scheduled = false }
        if count > 0 then iRC:DebugMsg(iRC:Text("PROFILES_RECEIVED_SUMMARY", count), 3) end
    end)
end

local function summarizeRulesAck(sender, timestampHex)
    if not iRC:GetSettings().debugMode or not C_Timer or not C_Timer.After then return end
    local key = tostring(timestampHex or "0"):lower()
    local summary = rulesAckSummaries[key]
    if not summary then
        summary = { count = 0, names = {} }
        rulesAckSummaries[key] = summary
        C_Timer.After(2, function()
            local completed = rulesAckSummaries[key]
            rulesAckSummaries[key] = nil
            if completed and completed.count > 0 then
                iRC:DebugMsg(iRC:Text("RULES_CHECKSUM_VERIFIED_SUMMARY", completed.count, key), 3)
            end
        end)
    end
    local senderKey = iRC:NormalizeName(sender)
    if not summary.names[senderKey] then
        summary.names[senderKey] = true
        summary.count = summary.count + 1
    end
end

function iRC:GetLocalProfile()
    local raceName, raceFile = UnitRace("player")
    local _, classFile = UnitClass("player")
    -- Ordinary deaths are temporary gameplay state. Only Hardcore characters
    -- publish death/ghost state as part of their persistent guild identity.
    local deadGuid = ""
    if self:IsOfficialHardcoreRealm() and UnitIsDeadOrGhost and UnitIsDeadOrGhost("player") then
        deadGuid = UnitGUID("player") or ""
    end
    return {
        addonVersion = self.Version, name = self:GetPlayerName() or "Unknown", guid = UnitGUID("player") or "",
        race = raceFile or raceName or "Unknown", class = classFile or "UNKNOWN", level = UnitLevel("player") or 1,
        selfFound = self:GetSelfFoundState(), selfFoundEvidence = self:GetSelfFoundEvidence(),
        shareGlobalRaceGrid = true,
        hideChatIcon = iRCCharDB and iRCCharDB.hideChatIcon == true,
        deadGuid = deadGuid,
        deathStateKnown = true,
        currentGroupRuleViolation = self.Enforcement and self.Enforcement.IsCurrentGroupViolation
            and self.Enforcement:IsCurrentGroupViolation() or false,
        lastSeen = time(),
    }
end

function iRC:StoreMemberProfile(profile)
    if type(profile) ~= "table" or not profile.name or not self:IsGuildConnectionActive() then return end
    self:CheckForNewVersion(profile.addonVersion)
    local connection = self:GetConnection()
    if not connection then return end
    local key = self:NormalizeName(profile.name)
    local stored = connection.members[key]
    -- Older clients do not report current resurrection state. Preserve their
    -- known death badge, but let updated clients explicitly clear it.
    if stored and type(profile.guid) == "string" and profile.guid ~= ""
        and stored.guid == profile.guid and stored.deadGuid == profile.guid
        and profile.deadGuid ~= profile.guid and not profile.deathStateKnown then
        profile.deadGuid = profile.guid
    end
    if stored and stored ~= profile then
        for field in pairs(stored) do stored[field] = nil end
        for field, value in pairs(profile) do stored[field] = value end
    else
        connection.members[key] = profile
    end
    if self.InvalidateGuildMemberRow then self:InvalidateGuildMemberRow(profile.name) end
    if self.RosterRaces then self.RosterRaces:LearnProfile(connection, profile) end
    if self.ConnectionDashboard and self.ConnectionDashboard.ScheduleAttentionReminderCheck then
        self.ConnectionDashboard:ScheduleAttentionReminderCheck()
    end
    scheduleProfileUIRefresh()
end

function iRC:SendHello(targetName)
    if not self:IsGuildConnectionActive() then return end
    local profile = self:GetLocalProfile()
    self:StoreMemberProfile(profile)
    send(self.Prefix, addProfileParts({ "HELLO", WIRE_VERSION }, profile), targetName and "WHISPER" or "GUILD", targetName)
    self:DebugMsg(self:Text("PROFILE_SENT"), 3)
end

local function scheduleHello(targetName, maximumDelay)
    -- Randomized replies prevent every online member from answering a guild
    -- presence request in the same frame. The key also collapses duplicates.
    local key = targetName and ("whisper:" .. iRC:NormalizeName(targetName)) or "guild"
    if pendingHello[key] then return false end
    if not C_Timer or not C_Timer.After then iRC:SendHello(targetName); return true end
    pendingHello[key] = true
    local delay = 0.2 + math.random() * math.max(0, (tonumber(maximumDelay) or 5) - 0.2)
    C_Timer.After(delay, function()
        pendingHello[key] = nil
        iRC:SendHello(targetName)
    end)
    return true
end

function iRC:SendGuildActivation(targetName, force)
    if not force and self:DeferLowTraffic("traffic:activation:" .. tostring(targetName or "guild"), function() iRC:SendGuildActivation(targetName, force) end) then return false end
    if not self:IsInGuildConnection() then return end
    if self:IsGuildConnectionBootstrap() then return false end
    local isBroadcaster = self:IsRulesetBroadcaster()
    if not self:IsGuildMaster() and not isBroadcaster then return end
    local distribution = targetName and "WHISPER" or "GUILD"
    local connection = self:GetConnection()
    local timestamp = math.max(0, math.floor(tonumber(connection and connection.activationTimestamp) or 0))
    local source = tostring(connection and connection.activationSource or self:GetPlayerName() or ""):gsub("[%c]", ""):sub(1, 80)
    send(self.Prefix, table.concat({ "GUILD_ACTIVATION", WIRE_VERSION,
        self:IsGuildConnectionActive() and "1" or "0", timestamp, source }, SEP), distribution, targetName)
    self:DebugMsg(self:Text("GUILD_ACTIVATION_SENT", self:IsGuildConnectionActive() and self:Text("GUILD_ACTIVE") or self:Text("GUILD_INACTIVE")), 3)
end

function iRC:RequestGuildActivation(force)
    -- An inactive new client must be able to bootstrap during combat; otherwise
    -- it cannot answer presence checks until Low Traffic Mode ends.
    if self:IsGuildConnectionActive()
        and self:DeferLowTraffic("traffic:activation-request", function() iRC:RequestGuildActivation(force) end) then return false end
    if not self:IsInGuildConnection() or (not force and (self:IsGuildConnectionActive() or self:IsGuildMaster())) then return false end
    local guildKey, now = self:GetGuildKey(), GetTime()
    if not force and lastActivationRequestGuild == guildKey and lastActivationRequestAt
        and now - lastActivationRequestAt < ACTIVATION_REQUEST_COOLDOWN then return false end
    lastActivationRequestGuild, lastActivationRequestAt = guildKey, now
    send(self.Prefix, table.concat({ "GUILD_ACTIVATION_REQUEST", WIRE_VERSION }, SEP), "GUILD")
    self:DebugMsg(self:Text("GUILD_ACTIVATION_REQUESTED"), 3)
    return true
end

-- Rule authority ------------------------------------------------------------

-- Rule authority comes exclusively from the live guild roster.
local function getRulesRank(name)
    return iRC:GetGuildMemberRankIndex(name)
end

local function rankHasGuildMasterAuthority(rankIndex, connection)
    if type(rankIndex) ~= "number" then return false end
    if rankIndex == 0 then return true end
    local delegatedRank = iRC:GetGuildMasterRank(connection)
    return delegatedRank > 0 and rankIndex <= delegatedRank
end

local function rankHasDelegatedPermission(rankIndex, connection, memberName)
    if type(rankIndex) ~= "number" or not connection then return false end
    if rankHasGuildMasterAuthority(rankIndex, connection) then return true end
    for permission in pairs(iRC.DefaultRankPermissions) do
        if permission:sub(1, 5) ~= "notes"
            and (iRC:GuildRankHasPermission(rankIndex, permission, connection)
                or iRC:GetGuildMemberPermission(memberName, permission, connection)) then return true end
    end
    return false
end

local function getRulesAuthority()
    -- Elect the highest-authority recently seen iRC user. Equal ranks use the
    -- normalized character name as a stable tie-breaker, ensuring only one
    -- client performs routine relays.
    local connection = iRC:GetConnection()
    if not connection or connection.active ~= true then return nil end
    local ownName, now = iRC:GetPlayerName(), time()
    local bestName, bestRank = nil, nil
    local function consider(name, rank)
        if rank and (not bestRank or rank < bestRank
            or (rank == bestRank and iRC:NormalizeName(name) < iRC:NormalizeName(bestName))) then
            bestName, bestRank = name, rank
        end
    end
    consider(ownName, getRulesRank(ownName))
    local count = GetNumGuildMembers and GetGuildRosterInfo and GetNumGuildMembers(true) or 0
    for index = 1, count do
        local name, _, _, _, _, _, _, _, online = GetGuildRosterInfo(index)
        if name and online and iRC:NormalizeName(name) ~= iRC:NormalizeName(ownName) then
            local profile = connection.members[iRC:NormalizeName(name)]
            local lastSeen = profile and tonumber(profile.lastSeen)
            if lastSeen and lastSeen >= (iRC.ConnectionSessionStartedAt or 0)
                and lastSeen <= now and now - lastSeen <= RULE_AUTHORITY_TIMEOUT then
                consider(name, getRulesRank(name))
            end
        end
    end
    return bestName, bestRank
end

-- Packet fingerprints and compact settings ---------------------------------

local function rulesBackupFingerprint(rules, timestampHex, timestampSource)
    rules = rules or {}
    return table.concat({
        rules.nativeTongueOnly and "1" or "0",
        rules.selfFoundOnly and "1" or "0",
        rules.level60GuildFound and "1" or "0",
        rules.allowLevel60WithoutSelfFound and "1" or "0",
        rules.sameRaceGroupsOnly and "1" or "0",
        rules.allowLevel60MixedRaceGroups and "1" or "0",
        iRC:NormalizeGuildRace(rules.guildRace),
        tostring(math.max(1, math.min(60, math.floor(tonumber(rules.sameRaceMinimumLevel) or 1)))),
        rules.guildGroupsOnly and "1" or "0",
        tostring(math.max(1, math.min(60, math.floor(tonumber(rules.guildGroupsMinimumLevel) or 1)))),
        "",
        tostring(timestampHex or "0"):lower(),
        tostring(timestampSource or ""):gsub("[%c]", " "):sub(1, 80),
    }, SEP)
end

local function rulesBackupChecksum(value)
    -- This Adler-style checksum detects damaged or mismatched packet contents.
    -- It is an integrity fingerprint, not authentication; sender rank and guild
    -- membership checks provide the protocol's trust boundary.
    local first, second = 1, 0
    for index = 1, #value do
        first = (first + value:byte(index)) % 65521
        second = (second + first) % 65521
    end
    return string.format("%04x%04x", second, first)
end

local function announcementSettingsWire(rules)
    rules = rules or {}
    local level = math.max(10, math.min(60,
        math.floor((tonumber(rules.guildLevelAnnouncementMinimum) or 60) / 10) * 10))
    local profession = math.max(75, math.min(300,
        math.floor((tonumber(rules.guildProfessionAnnouncementSkill) or 300) / 75) * 75))
    return table.concat({ level, rules.enableGuildProfessionMessage and "1" or "0", profession }, ",")
end

local function classLockWire(rules)
    rules = rules or {}
    return table.concat({ rules.classLock and "1" or "0", iRC:NormalizeGuildClass(rules.guildClass) }, ",")
end

function iRC:GetConnectionRulesFingerprint(connection)
    connection = connection or self:GetConnection()
    if not connection then return nil end
    local rules = connection.rules or self:GetConnectionRules()
    return rulesBackupChecksum(rulesBackupFingerprint(
        rules, connection.rulesTimestampHex, connection.rulesTimestampSource))
end

local function guildSettingsChecksum(enabled, timestamp, source, warningMask)
    local values = { enabled and "1" or "0", tostring(timestamp or 0), tostring(source or "") }
    if warningMask ~= nil then values[#values + 1] = tostring(warningMask) end
    return rulesBackupChecksum(table.concat(values, SEP))
end

local TRADE_EXCEPTION_KEYS = {
    "conjured", "healthstones", "questItems", "customItems",
    "lockpickOutgoing", "lockpickIncoming", "warlockSummons", "magePortals",
}

local function tradeExceptionsMask(settings)
    -- Booleans are packed into a bit mask to keep addon messages comfortably
    -- below WoW's payload limit.
    local mask = 0
    for index, key in ipairs(TRADE_EXCEPTION_KEYS) do
        if settings and settings[key] == true then mask = mask + (2 ^ (index - 1)) end
    end
    return math.floor(mask)
end

local TRADE_ITEM_CATEGORIES = { "conjured", "healthstones", "questItems", "lockpickOutgoing", "lockpickIncoming" }

local function tradeItemMask(settings, category)
    local mask, selected = 0, settings and settings.items and settings.items[category] or {}
    for index, itemId in ipairs(iRC.GuildFoundTradeExceptionItems[category] or {}) do
        if selected[itemId] == true then mask = mask + (2 ^ (index - 1)) end
    end
    return math.floor(mask)
end

local function tradeItemMasks(settings)
    local masks = {}
    for _, category in ipairs(TRADE_ITEM_CATEGORIES) do
        masks[#masks + 1] = tostring(tradeItemMask(settings, category))
    end
    return table.concat(masks, ",")
end

local function applyTradeItemMask(settings, category, mask)
    settings.items[category] = {}
    for itemIndex, itemId in ipairs(iRC.GuildFoundTradeExceptionItems[category] or {}) do
        if math.floor(mask / (2 ^ (itemIndex - 1))) % 2 == 1 then
            settings.items[category][itemId] = true
        end
    end
end

local function applyTradeItemMasks(settings, itemMaskValues)
    for categoryIndex, category in ipairs(TRADE_ITEM_CATEGORIES) do
        applyTradeItemMask(settings, category, itemMaskValues[categoryIndex] or 0)
    end
end

local function tradeExceptionsChecksum(mask, itemMasks, timestamp, source)
    return rulesBackupChecksum(table.concat({ tostring(mask), tostring(itemMasks or "0,0,0,0,0"), tostring(timestamp or 0), tostring(source or "") }, SEP))
end

local function mailExceptionChecksum(mask, itemMasks, timestamp, source, outgoingMail)
    return rulesBackupChecksum(tradeExceptionsChecksum(mask, itemMasks, timestamp, source) .. SEP .. outgoingMail)
end

local function validMailException(parts, mask, itemMasks, timestamp, source)
    -- Older clients only send the item settings. Keep their eight-bit mask
    -- intact and leave the mail choice alone when that extension is absent.
    if parts[8] == nil and parts[9] == nil then return true end
    return (parts[8] == "0" or parts[8] == "1")
        and tostring(parts[9] or ""):lower() == mailExceptionChecksum(mask, itemMasks, timestamp, source, parts[8])
end

local function rankPermissionsWire(values)
    local fields = {}
    -- Keep the original six-field packet stable for released clients. New permissions
    -- use their own packet so adding one cannot invalidate every older setting.
    for _, key in ipairs({ "verification", "presence", "incidents", "tradeExceptions", "notifications", "homepage" }) do
        fields[#fields + 1] = tostring(math.max(0, math.min(9, math.floor(tonumber(values and values[key]) or iRC.DefaultRankPermissions[key]))))
    end
    return table.concat(fields, ",")
end

local function memberPermissionsMask(permissions)
    local mask = 0
    for index, permission in ipairs(iRC.PermissionOrder or {}) do
        -- Additional note permissions use their own route; keep this mask's
        -- original eleven bits readable by released clients.
        if index <= 11 and permissions and permissions[permission] == true then mask = mask + 2 ^ (index - 1) end
    end
    return mask
end

local function memberPermissionsChecksum(name, mask, timestamp, source)
    return rulesBackupChecksum(table.concat({ tostring(name or ""), tostring(mask or 0),
        tostring(timestamp or 0), tostring(source or "") }, SEP))
end

-- Permission broadcasts -----------------------------------------------------

function iRC:SendMemberPermissions(memberName, targetName, force)
    if not force and self:DeferLowTraffic("traffic:member-permissions:" .. tostring(memberName or "all"),
        function() iRC:SendMemberPermissions(memberName, targetName, force) end) then return false end
    if not self:IsGuildConnectionActive() or not self:IsGuildMaster() then return false end
    local connection = self:GetConnection()
    local entries = connection and connection.memberPermissions or {}
    local wanted = memberName and self:NormalizeName(memberName) or nil
    local sentAny = false
    for key, entry in pairs(entries) do
        if not wanted or key == wanted then
            local name = tostring(entry.name or memberName or ""):gsub("[%c]", ""):sub(1, 80)
            local timestamp = math.floor(tonumber(entry.timestamp) or 0)
            if timestamp <= 0 then timestamp = time(); entry.timestamp = timestamp end
            local source = self:IsGuildMasterName(entry.source, connection) and entry.source or self:GetPlayerName()
            source = tostring(source):gsub("[%c]", ""):sub(1, 80)
            local permissions = {}
            for _, permission in ipairs(self.PermissionOrder) do
                if self:GetGuildMemberPermission(name, permission, connection) then permissions[permission] = true end
            end
            local mask = memberPermissionsMask(permissions)
            local payload = table.concat({ "MEMBER_PERMISSIONS", WIRE_VERSION, name, tostring(mask),
                tostring(timestamp), source, memberPermissionsChecksum(name, mask, timestamp, source) }, SEP)
            if send(self.Prefix, payload, targetName and "WHISPER" or "GUILD", targetName) then sentAny = true end
        end
    end
    if self.MemberNotes then self.MemberNotes:SendGrants(memberName, targetName) end
    return sentAny
end

function iRC:SendRankPermissions(targetName, force)
    if not force and self:DeferLowTraffic("traffic:rank-permissions:" .. tostring(targetName or "guild"), function() iRC:SendRankPermissions(targetName, force) end) then return false end
    if not self:IsGuildConnectionActive() or not self:IsGuildMaster() then return false end
    local connection = self:GetConnection()
    if self:IsNativeGuildMaster() then
        local guildMasterRank = tostring(self:GetGuildMasterRank())
        local guildMasterTimestamp = math.floor(tonumber(connection.guildMasterRankTimestamp) or 0)
        if guildMasterTimestamp <= 0 then
            guildMasterTimestamp = time()
            connection.guildMasterRankTimestamp = guildMasterTimestamp
        end
        send(self.Prefix, table.concat({ "GUILD_MASTER_RANK", WIRE_VERSION, guildMasterRank,
            tostring(guildMasterTimestamp), rulesBackupChecksum(guildMasterRank .. SEP .. guildMasterTimestamp) }, SEP),
            targetName and "WHISPER" or "GUILD", targetName)
    end
    local timestamp = math.floor(tonumber(connection.rankPermissionsTimestamp) or 0)
    if timestamp <= 0 then
        timestamp = time(); connection.rankPermissionsTimestamp = timestamp
    end
    local permissions = {}
    for _, permission in ipairs(self.PermissionOrder) do
        permissions[permission] = self:GetGuildRankPermission(permission, connection)
    end
    local wire = rankPermissionsWire(permissions)
    send(self.Prefix, table.concat({ "RANK_PERMISSIONS", WIRE_VERSION, wire, tostring(timestamp),
        rulesBackupChecksum(wire .. SEP .. timestamp) }, SEP), targetName and "WHISPER" or "GUILD", targetName)
    local rosterHistory = tostring(math.max(0, math.min(9, math.floor(tonumber(permissions.rosterHistory)
        or self.DefaultRankPermissions.rosterHistory))))
    send(self.Prefix, table.concat({ "ROSTER_HISTORY_PERMISSION", WIRE_VERSION, rosterHistory, tostring(timestamp),
        rulesBackupChecksum(rosterHistory .. SEP .. timestamp) }, SEP), targetName and "WHISPER" or "GUILD", targetName)
    local memberRemoval = tostring(math.max(0, math.min(9, math.floor(tonumber(permissions.memberRemoval)
        or self.DefaultRankPermissions.memberRemoval))))
    send(self.Prefix, table.concat({ "MEMBER_REMOVAL_PERMISSION", WIRE_VERSION, memberRemoval, tostring(timestamp),
        rulesBackupChecksum(memberRemoval .. SEP .. timestamp) }, SEP), targetName and "WHISPER" or "GUILD", targetName)
    local identity = tostring(math.max(0, math.min(9, math.floor(tonumber(permissions.identity)
        or self.DefaultRankPermissions.identity))))
    send(self.Prefix, table.concat({ "IDENTITY_PERMISSION", WIRE_VERSION, identity, tostring(timestamp),
        rulesBackupChecksum(identity .. SEP .. timestamp) }, SEP), targetName and "WHISPER" or "GUILD", targetName)
    local rankManagement = tostring(math.max(0, math.min(9,
        math.floor(tonumber(permissions.rankManagement)
            or self.DefaultRankPermissions.rankManagement))))
    send(self.Prefix, table.concat({ "RANK_MANAGEMENT_PERMISSION", WIRE_VERSION, rankManagement, tostring(timestamp),
        rulesBackupChecksum(rankManagement .. SEP .. timestamp) }, SEP),
        targetName and "WHISPER" or "GUILD", targetName)
    local recruitment = tostring(math.max(0, math.min(9,
        math.floor(tonumber(permissions.recruitment)
            or self.DefaultRankPermissions.recruitment))))
    send(self.Prefix, table.concat({ "RECRUITMENT_PERMISSION", WIRE_VERSION, recruitment, tostring(timestamp),
        rulesBackupChecksum(recruitment .. SEP .. timestamp) }, SEP),
        targetName and "WHISPER" or "GUILD", targetName)
    self:SendMemberPermissions(nil, targetName, true)
    if self.MemberNotes then self.MemberNotes:SendPermissions(targetName) end
    return true
end

-- Management conflict tracking ---------------------------------------------

-- Management packets are last-write-wins by timestamp. These helpers handle
-- the exceptional case where two different values share the same timestamp,
-- allowing the Guild Master to choose rather than silently discarding a side.
local function validBranchChecksum(value)
    value = tostring(value or ""):lower()
    return value == "root" or value:match("^[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]$") ~= nil
end

local function resolutionContains(resolutions, checksum)
    checksum = tostring(checksum or "root"):lower()
    for value in tostring(resolutions or ""):lower():gmatch("[^,]+") do
        if value == checksum then return true end
    end
    return false
end

local function validResolutions(resolutions)
    resolutions = tostring(resolutions or ""):lower()
    if #resolutions > 17 then return false end
    if resolutions == "" then return true end
    local count = 0
    for value in resolutions:gmatch("[^,]+") do
        if not validBranchChecksum(value) then return false end
        count = count + 1
    end
    return count > 0 and count <= 2
end

local function resolvedPair(first, second)
    local values = { tostring(first or "root"):lower(), tostring(second or "root"):lower() }
    table.sort(values)
    return table.concat(values, ",")
end

local function showManagementConflict(kind, incomingSource, acceptIncoming, keepCurrent, mergeValues, conflictId, currentValue, incomingValue, mergedValue)
    iRC.PendingManagementConflicts = iRC.PendingManagementConflicts or {}
    local existing = iRC.PendingManagementConflicts[kind]
    if existing and conflictId and existing.id == conflictId then return false end
    iRC.PendingManagementConflicts[kind] = {
        id = conflictId,
        source = incomingSource,
        acceptIncoming = acceptIncoming,
        keepCurrent = keepCurrent,
        mergeValues = mergeValues,
        currentValue = currentValue,
        incomingValue = incomingValue,
        mergedValue = mergedValue,
    }
    local label = iRC:Text("MANAGEMENT_CONFLICT_WELCOME")
    iRC:Print(iRC.Colors.Yellow .. iRC:Text("MANAGEMENT_CONFLICT_CHAT", label, incomingSource) .. iRC.Colors.Reset)
    if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
    return true
end

function iRC:GetPendingManagementConflict(kind)
    return self.PendingManagementConflicts and self.PendingManagementConflicts[kind] or nil
end

function iRC:ResolveManagementConflict(kind, action)
    local conflicts = self.PendingManagementConflicts
    local conflict = conflicts and conflicts[kind]
    if not conflict then return false end
    local callback = action == "merge" and conflict.mergeValues
        or (action == true or action == "incoming") and conflict.acceptIncoming
        or conflict.keepCurrent
    if not callback or callback() == false then return false end
    conflicts[kind] = nil
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

local function sendManagementConflict(target, kind, value, timestamp, source, checksum, parentChecksum, resolutions)
    if iRC:DeferLowTraffic("traffic:management-conflict:" .. tostring(target or "") .. ":" .. tostring(kind or ""), function()
        sendManagementConflict(target, kind, value, timestamp, source, checksum, parentChecksum, resolutions)
    end) then return false end
    timestamp = tonumber(timestamp)
    source = tostring(source or "")
    checksum = tostring(checksum or "")
    if not target or target == "" or not timestamp or timestamp <= 0 or source == "" or checksum == "" then
        return false
    end
    return send(iRC.Prefix, table.concat({
        "MGMT_CONFLICT", WIRE_VERSION, kind, tostring(value or ""), tostring(timestamp or 0),
        tostring(source or ""), tostring(checksum or ""), tostring(parentChecksum or ""), tostring(resolutions or ""),
    }, SEP), "WHISPER", target)
end

-- Outgoing guild-management data -------------------------------------------

-- A target name changes a normal guild broadcast into a direct bootstrap
-- whisper. Unless force is true, low-traffic mode and broadcaster election
-- spread these larger, non-urgent updates out.
function iRC:SendGuildManagementSettings(targetName, force)
    if not force and self:DeferLowTraffic("traffic:management:" .. tostring(targetName or "guild"), function() iRC:SendGuildManagementSettings(targetName, force) end) then return false end
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("notifications") then return false end
    if not force and not self:IsRulesetBroadcaster() then return false end
    local connection = self:GetConnection()
    local settings = connection and connection.guildNotifications
    if not settings then return false end
    local timestamp = math.floor(tonumber(settings.timestamp) or 0)
    local source = tostring(settings.source or ""):gsub("[%c]", ""):sub(1, 80)
    -- No officer may invent a timestamp for the default. An authorized
    -- management change creates the first package; afterwards an authorized rank may
    -- relay the exact newest value it has received.
    if timestamp <= 0 or source == "" then
        return false
    end
    local enabled = settings.welcomeNewMembers ~= false
    local warningMask = (settings.enableOfficerWarnings and 1 or 0) + (settings.enableWhisperWarnings and 2 or 0) + (settings.enableGuildWarnings and 4 or 0)
    local distribution = targetName and "WHISPER" or "GUILD"
    send(self.Prefix, table.concat({
        "GUILD_SETTINGS", GUILD_SETTINGS_VERSION, enabled and "1" or "0", tostring(timestamp), source,
        guildSettingsChecksum(enabled, timestamp, source, warningMask), tostring(warningMask),
    }, SEP), distribution, targetName)
    self:DebugMsg(self:Text("GUILD_SETTINGS_SENT"), 3)
    return true
end

function iRC:SendGuildContactMetadata(targetName, onlyName, force)
    if not force and self:DeferLowTraffic("traffic:contact-metadata:" .. tostring(targetName or "guild"), function() iRC:SendGuildContactMetadata(targetName, onlyName, force) end) then return false end
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("homepage") then return false end
    local connection = self:GetConnection()
    local contacts = tostring(connection.rules.guildContacts or "")
    local active = {}
    for name in contacts:gmatch("[^,]+") do active[name:gsub("^%s+", ""):gsub("%s+$", "")] = true end
    local sentAny = false
    for name, detail in pairs(connection.guildContactDetails or {}) do
        if active[name] and (not onlyName or name == onlyName) then
            send(self.Prefix, table.concat({ "GUILD_CONTACT_NOTE", WIRE_VERSION, name,
                tostring(math.floor(tonumber(detail.addedAt) or 0)),
                tostring(detail.addedBy or ""):gsub("[%c]", " "):sub(1, 40),
                tostring(math.floor(tonumber(detail.updatedAt) or detail.addedAt or 0)),
                tostring(detail.note or ""):gsub("[%c]", " "):sub(1, 80),
            }, SEP), targetName and "WHISPER" or "GUILD", targetName)
            sentAny = true
        end
    end
    return sentAny
end

function iRC:SendGuildContacts(targetName, force)
    if not force and self:DeferLowTraffic("traffic:contacts:" .. tostring(targetName or "guild"), function() iRC:SendGuildContacts(targetName, force) end) then return false end
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("homepage") then return false end
    local connection = self:GetConnection()
    local contacts = tostring(connection.rules.guildContacts or ""):gsub("[%c]", " "):sub(1, 140)
    local timestamp = math.floor(tonumber(connection.guildContactsTimestamp) or 0)
    local source = tostring(connection.guildContactsSource or self:GetPlayerName()):gsub("[%c]", ""):sub(1, 40)
    if timestamp <= 0 then timestamp = time(); connection.guildContactsTimestamp = timestamp end
    local checksum = rulesBackupChecksum(contacts .. SEP .. timestamp .. SEP .. source)
    send(self.Prefix, table.concat({ "GUILD_CONTACTS", WIRE_VERSION, contacts, tostring(timestamp), source, checksum }, SEP),
        targetName and "WHISPER" or "GUILD", targetName)
    self:SendGuildContactMetadata(targetName, nil, force)
    return true
end

function iRC:SendGuildHomepageDescription(targetName, force)
    if not force and self:DeferLowTraffic("traffic:homepage-description:" .. tostring(targetName or "guild"), function()
        iRC:SendGuildHomepageDescription(targetName, force)
    end) then return false end
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("homepage") then return false end
    if not force and not self:IsRulesetBroadcaster() then return false end
    local data = self:GetConnection().guildHomepageDescription
    local timestamp = math.floor(tonumber(data.timestamp) or 0)
    local editedBy = tostring(data.editedBy or ""):gsub("[%c]", ""):sub(1, 40)
    if timestamp <= 0 or editedBy == "" then return false end
    local value = tostring(data.text or ""):gsub("[%c]", " "):sub(1, self.GuildHomepageDescriptionMaxLength)
    if self:ContainsProfanity(value) then return false end
    local checksum = rulesBackupChecksum(value .. SEP .. timestamp .. SEP .. editedBy)
    send(self.Prefix, table.concat({ "GUILD_HOMEPAGE_DESC", WIRE_VERSION, value, tostring(timestamp), editedBy, checksum }, SEP),
        targetName and "WHISPER" or "GUILD", targetName)
    return true
end

function iRC:SendGuildHomepageIcon(targetName, force)
    if not force and self:DeferLowTraffic("traffic:homepage-icon:" .. tostring(targetName or "guild"), function()
        iRC:SendGuildHomepageIcon(targetName, force)
    end) then return false end
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("homepage") then return false end
    if not force and not self:IsRulesetBroadcaster() then return false end
    local data = self:GetConnection().guildHomepageIcon
    local icon, timestamp = math.floor(tonumber(data.icon) or 0), math.floor(tonumber(data.timestamp) or 0)
    local editedBy = tostring(data.editedBy or ""):gsub("[%c]", ""):sub(1, 80)
    if icon < 1 or icon > #self.GuildHomepageIcons or timestamp <= 0 or editedBy == "" then return false end
    local checksum = rulesBackupChecksum(table.concat({ icon, timestamp, editedBy }, SEP))
    send(self.Prefix, table.concat({ "GUILD_HOMEPAGE_ICON", WIRE_VERSION, icon, timestamp, editedBy, checksum }, SEP),
        targetName and "WHISPER" or "GUILD", targetName)
    return true
end

function iRC:SendGuildHomepageTag(targetName, force)
    if not force and self:DeferLowTraffic("traffic:homepage-tag:" .. tostring(targetName or "guild"), function()
        iRC:SendGuildHomepageTag(targetName, force)
    end) then return false end
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("homepage") then return false end
    if not force and not self:IsRulesetBroadcaster() then return false end
    local data = self:GetConnection().guildHomepageTag
    local tag = data.tag == "PVE" and "PVE" or data.tag == "PVP" and "PVP" or data.tag == "RP" and "RP" or "NORMAL"
    local timestamp = math.max(0, math.floor(tonumber(data.timestamp) or 0))
    local editedBy = tostring(data.editedBy or ""):gsub("[%c]", ""):sub(1, 80)
    if timestamp <= 0 or editedBy == "" then return false end
    local fingerprint = table.concat({ tag, timestamp, editedBy }, SEP)
    send(self.Prefix, table.concat({ "GUILD_HOMEPAGE_TAG", WIRE_VERSION, tag, timestamp, editedBy,
        rulesBackupChecksum(fingerprint) }, SEP), targetName and "WHISPER" or "GUILD", targetName)
    return true
end

function iRC:SendGuildHomepageClassBreakdown(targetName, force)
    if not force and self:DeferLowTraffic("traffic:homepage-classes:" .. tostring(targetName or "guild"), function()
        iRC:SendGuildHomepageClassBreakdown(targetName, force)
    end) then return false end
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("homepage") then return false end
    if not force and not self:IsRulesetBroadcaster() then return false end
    local data = self:GetGuildHomepageClassBreakdown()
    local mode = data.mode == "RANGE" and "RANGE" or data.mode == "MAX" and "MAX" or "ALL"
    local minLevel = math.max(1, math.min(60, math.floor(tonumber(data.minLevel) or 1)))
    local maxLevel = math.max(minLevel, math.min(60, math.floor(tonumber(data.maxLevel) or 60)))
    local timestamp = math.max(0, math.floor(tonumber(data.timestamp) or 0))
    local editedBy = tostring(data.editedBy or ""):gsub("[%c]", ""):sub(1, 80)
    if timestamp <= 0 or editedBy == "" then return false end
    local fingerprint = table.concat({ mode, minLevel, maxLevel, timestamp, editedBy }, SEP)
    send(self.Prefix, table.concat({ "GUILD_HOMEPAGE_CLASSES", WIRE_VERSION, mode, minLevel, maxLevel,
        timestamp, editedBy, rulesBackupChecksum(fingerprint) }, SEP), targetName and "WHISPER" or "GUILD", targetName)
    return true
end

function iRC:SetGuildContactNote(name, note)
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("homepage") then return false end
    local connection = self:GetConnection()
    local fullName = self:ResolveGuildMemberFullName(name)
    if not fullName or not tostring(connection.rules.guildContacts or ""):find(fullName, 1, true) then return false end
    local now = GetServerTime and GetServerTime() or time()
    local detail = connection.guildContactDetails[fullName] or { addedAt = now, addedBy = self:GetPlayerName() }
    detail.note = tostring(note or ""):gsub("[%c]", " "):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 80)
    detail.updatedAt = math.max(math.floor(tonumber(detail.updatedAt) or 0) + 1, now)
    connection.guildContactDetails[fullName] = detail
    self:RecordManagementConnectionStatus("homepage", self:GetPlayerName(), detail.updatedAt,
        self:GetPlayerName(), detail.updatedAt, "guildContactNotes")
    self:SendGuildContactMetadata(nil, fullName, true)
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

-- Local notification and Guild-Found settings ------------------------------

function iRC:SetNewMemberWelcomeEnabled(enabled)
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("notifications") then return false end
    local connection = self:GetConnection()
    local settings = connection.guildNotifications
    local now = GetServerTime and GetServerTime() or time()
    settings.welcomeNewMembers = enabled and true or false
    settings.timestamp = math.max(math.floor(tonumber(settings.timestamp) or 0) + 1, now)
    settings.source = self:GetPlayerName()
    self:RecordManagementConnectionStatus("notifications", settings.source, settings.timestamp, self:GetPlayerName(), settings.timestamp)
    self:SendGuildManagementSettings(nil, true)
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

function iRC:SetAutomaticWarningEnabled(channel, enabled)
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("notifications") then return false end
    local settings = self:GetConnection().guildNotifications
    local key = ({ OFFICER = "enableOfficerWarnings", WHISPER = "enableWhisperWarnings", GUILD = "enableGuildWarnings" })[channel]
    if not key then return false end
    settings[key] = enabled and true or false
    local now = GetServerTime and GetServerTime() or time()
    settings.timestamp = math.max(math.floor(tonumber(settings.timestamp) or 0) + 1, now)
    settings.source = self:GetPlayerName()
    self:RecordManagementConnectionStatus("notifications", settings.source, settings.timestamp, self:GetPlayerName(), settings.timestamp)
    self:SendGuildManagementSettings(nil, true)
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

function iRC:GetGuildFoundTradeExceptionSettings()
    local connection = self:GetConnection()
    return connection and connection.guildFoundTradeExceptionSettings or self.DefaultGuildFoundTradeExceptions
end

function iRC:SetGuildFoundTradeException(key, enabled)
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("tradeExceptions")
        or not self:GetConnectionRules().guildFoundTradeExceptions
        or self.DefaultGuildFoundTradeExceptions[key] == nil then return false end
    local connection = self:GetConnection()
    local settings = connection.guildFoundTradeExceptionSettings
    local wasEnabled = settings[key] == true
    local itemCategory = ({
        conjured = "conjured",
        healthstones = "healthstones",
        questItems = "questItems",
        lockpickOutgoing = "lockpickOutgoing",
        lockpickIncoming = "lockpickIncoming",
    })[key]
    local categoryWasEnabled = wasEnabled
    settings[key] = enabled and true or false
    if enabled and not categoryWasEnabled and itemCategory then
        settings.items = settings.items or {}
        settings.items[itemCategory] = {}
        for _, itemId in ipairs(self.GuildFoundTradeExceptionItems[itemCategory] or {}) do
            settings.items[itemCategory][itemId] = true
        end
    elseif not enabled and itemCategory then
        -- Item choices have no effect without their parent exception. Clear
        -- them instead of leaving hidden selections that reappear later.
        settings.items = settings.items or {}
        settings.items[itemCategory] = {}
    end
    settings.timestamp = math.max(time(), math.floor(tonumber(settings.timestamp) or 0) + 1)
    settings.source = self:GetPlayerName()
    self:RecordManagementConnectionStatus("guildFound", settings.source, settings.timestamp, self:GetPlayerName(), settings.timestamp)
    self:SendGuildFoundTradeExceptions(nil, true)
    if self.Enforcement then self.Enforcement:UpdateMailRestriction() end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

function iRC:SetGuildFoundTradeExceptionItem(category, itemId, enabled)
    local presets = self.GuildFoundTradeExceptionItems[category]
    itemId = tonumber(itemId)
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("tradeExceptions")
        or not self:GetConnectionRules().guildFoundTradeExceptions or not presets or not itemId then return false end
    local known
    for _, presetId in ipairs(presets) do if presetId == itemId then known = true break end end
    if not known then return false end
    local settings = self:GetGuildFoundTradeExceptionSettings()
    settings.items = settings.items or {}
    settings.items[category] = settings.items[category] or {}
    settings.items[category][itemId] = enabled and true or nil
    settings.timestamp = math.max(time(), math.floor(tonumber(settings.timestamp) or 0) + 1)
    settings.source = self:GetPlayerName()
    self:RecordManagementConnectionStatus("guildFound", settings.source, settings.timestamp, self:GetPlayerName(), settings.timestamp)
    self:SendGuildFoundTradeExceptions(nil, true)
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

function iRC:SendGuildFoundTradeExceptions(targetName, force)
    if not force and self:DeferLowTraffic("traffic:trade-exceptions:" .. tostring(targetName or "guild"), function() iRC:SendGuildFoundTradeExceptions(targetName, force) end) then return false end
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("tradeExceptions") then return false end
    if not force and not self:IsRulesetBroadcaster() then return false end
    local settings = self:GetGuildFoundTradeExceptionSettings()
    local timestamp = math.floor(tonumber(settings.timestamp) or 0)
    local source = tostring(settings.source or ""):gsub("[%c]", ""):sub(1, 80)
    if timestamp <= 0 or source == "" then return false end
    local mask = tradeExceptionsMask(settings)
    local itemMasks = tradeItemMasks(settings)
    local outgoingMail = settings.outgoingMail == true and "1" or "0"
    send(self.Prefix, table.concat({ "GF_TRADE_EXCEPTIONS", WIRE_VERSION, tostring(mask),
        tostring(timestamp), source, tradeExceptionsChecksum(mask, itemMasks, timestamp, source), itemMasks,
        outgoingMail, mailExceptionChecksum(mask, itemMasks, timestamp, source, outgoingMail) }, SEP),
        targetName and "WHISPER" or "GUILD", targetName)
    return true
end

function iRC:IsRulesetBroadcasterName(candidateName)
    if self:IsGuildConnectionBootstrap() then return false end
    local name, rank = getRulesAuthority()
    local isCandidate = name ~= nil and candidateName ~= nil
        and self:NormalizeName(name) == self:NormalizeName(candidateName)
    return isCandidate, name, rank
end

function iRC:IsRulesetBroadcaster()
    local isSelf, name, rank = self:IsRulesetBroadcasterName(self:GetPlayerName())
    -- A newly loaded officer has not received the other clients' profiles yet.
    -- Give the actual active authority time to answer before permitting a
    -- non-Guild-Master fallback broadcaster to elect itself.
    if isSelf and not self:IsGuildMaster()
        and time() - (self.ConnectionSessionStartedAt or time()) < RULE_AUTHORITY_STARTUP_GRACE then
        return false, name, rank
    end
    return isSelf, name, rank
end

-- Ruleset synchronization ---------------------------------------------------

function iRC:ScheduleConnectionRulesBroadcast()
    if not C_Timer or not C_Timer.After then return self:SendConnectionRules(nil, true) end
    local guildKey = self:GetGuildKey()
    if not guildKey then return false end
    local token = {}
    pendingRulesBroadcast = { token = token, guildKey = guildKey }
    C_Timer.After(5, function()
        if not pendingRulesBroadcast or pendingRulesBroadcast.token ~= token then return end
        pendingRulesBroadcast = nil
        if iRC:GetGuildKey() == guildKey then iRC:SendConnectionRules(nil, true) end
    end)
    return true
end

function iRC:SendConnectionRules(targetName, force)
    -- Rule edits are published only after five quiet seconds. A direct force
    -- sync remains immediate, while routine relays wait for the final edit.
    if pendingRulesBroadcast and not force then return false end
    if not force and self:DeferLowTraffic("traffic:rules:" .. tostring(targetName or "guild"), function() iRC:SendConnectionRules(targetName, force) end) then return false end
    local isBroadcaster = self:IsRulesetBroadcaster()
    if not self:IsGuildConnectionActive() or not isBroadcaster then return end
    local rules = self:GetConnectionRules()
    local connection = self:GetConnection()
    -- First-start defaults exist only to let every guild member connect and
    -- request the real guild state. They must never become an authoritative
    -- ruleset merely because this client was elected as a relay.
    if connection and connection.rulesBootstrap == true then return false end
    local automaticRules = connection and connection.rulesAutomaticallyEstablished == true
    local timestampHex, timestampSource
    if automaticRules then
        timestampHex, timestampSource = "0", self:GetPlayerName()
    else
        timestampHex, timestampSource = self:EnsureConnectionRulesTimestamp(connection)
    end
    -- A non-GM client may only relay the exact ruleset it previously received.
    -- This prevents a same-rank elected broadcaster from propagating locally
    -- edited values while retaining the Guild Master's timestamp and source.
    if not self:IsGuildMaster() and not automaticRules
        and (connection.receivedRulesBackupVersion ~= 1
            or connection.receivedRulesBackup ~= rulesBackupFingerprint(rules, timestampHex, timestampSource)
            or connection.receivedRulesRequireIRC ~= (rules.requireIRC == true)
            or connection.receivedRulesAnnouncementSettings ~= announcementSettingsWire(rules)
            or connection.receivedRulesClassLock ~= classLockWire(rules)) then
        self:DebugMsg(self:Text("RULES_RELAY_BLOCKED_BACKUP"), 2)
        return false
    end
    local distribution = targetName and "WHISPER" or "GUILD"
    local backup = rulesBackupFingerprint(rules, timestampHex, timestampSource)
    if force and not targetName then pendingRulesBroadcast = nil end
    send(self.Prefix, table.concat({
        "RULES", WIRE_VERSION,
        rules.nativeTongueOnly and "1" or "0",
        rules.selfFoundOnly and "1" or "0",
        rules.level60GuildFound and "1" or "0",
        rules.allowLevel60WithoutSelfFound and "1" or "0",
        rules.sameRaceGroupsOnly and "1" or "0",
        rules.allowLevel60MixedRaceGroups and "1" or "0",
        iRC:NormalizeGuildRace(rules.guildRace),
        tostring(math.max(1, math.min(60, math.floor(tonumber(rules.sameRaceMinimumLevel) or 1)))),
        rules.guildGroupsOnly and "1" or "0",
        tostring(math.max(1, math.min(60, math.floor(tonumber(rules.guildGroupsMinimumLevel) or 1)))),
        "",
        timestampHex,
        tostring(timestampSource or ""):gsub("[%c]", " "):sub(1, 80),
        rulesBackupChecksum(backup),
        rules.guildFoundTradeExceptions and "1" or "0",
        rulesBackupChecksum(table.concat({ rules.guildFoundTradeExceptions and "1" or "0", timestampHex, tostring(timestampSource or "") }, SEP)),
        self.Version,
        rules.guildMapEnabled and "1" or "0",
        rulesBackupChecksum(table.concat({ rules.guildMapEnabled and "1" or "0", timestampHex, tostring(timestampSource or "") }, SEP)),
        rules.raceLock == true and "1" or "0",
        rulesBackupChecksum(table.concat({ rules.raceLock == true and "1" or "0", timestampHex, tostring(timestampSource or "") }, SEP)),
        rules.guildFoundOnly and "1" or "0",
        rulesBackupChecksum(table.concat({ rules.guildFoundOnly and "1" or "0", timestampHex, tostring(timestampSource or "") }, SEP)),
        (rules.enableGuildLevel60Message and "1" or "0") .. (rules.enableGuildDeathMessage and "1" or "0"),
        rulesBackupChecksum(table.concat({
            rules.enableGuildLevel60Message and "1" or "0", rules.enableGuildDeathMessage and "1" or "0",
            timestampHex, tostring(timestampSource or ""),
        }, SEP)),
        automaticRules and "1" or "0",
        rules.requireIRC and "1" or "0",
        rulesBackupChecksum(table.concat({
            rules.requireIRC and "1" or "0", timestampHex, tostring(timestampSource or ""),
        }, SEP)),
        announcementSettingsWire(rules),
        rulesBackupChecksum(table.concat({
            announcementSettingsWire(rules), timestampHex, tostring(timestampSource or ""),
        }, SEP)),
        classLockWire(rules),
        rulesBackupChecksum(table.concat({
            classLockWire(rules), timestampHex, tostring(timestampSource or ""),
        }, SEP)),
    }, SEP), distribution, targetName)
    if self:IsGuildMaster() and self.SendGuildContacts then self:SendGuildContacts(targetName, force) end
    if self:IsGuildMaster() and self.SendRankPermissions then self:SendRankPermissions(targetName, force) end
    self:DebugMsg(self:Text("RULES_SENT"), 3)
end

function iRC:RequestConnectionRules()
    if self:DeferLowTraffic("traffic:rules-request", function() iRC:RequestConnectionRules() end) then return false end
    if not self:IsInGuildConnection() then return false end
    local connection = self:GetConnection()
    local timestampHex = tostring(connection and connection.rulesTimestampHex or "0"):lower()
    if #timestampHex > 12 or not timestampHex:match("^[0-9a-f]+$") then timestampHex = "0" end
    return send(self.Prefix, table.concat({ "RULES_REQUEST", WIRE_VERSION, timestampHex }, SEP), "GUILD") and true or false
end

function iRC:ForceGuildSync()
    -- Manual sync intentionally touches every connection data family. Routine
    -- traffic uses staggered timers below; this path is the explicit recovery
    -- tool and therefore sends immediately outside combat.
    if self:IsLowTrafficMode() then
        self:Print(self.Colors.Yellow .. self:Text("FORCE_GUILD_SYNC_COMBAT") .. self.Colors.Reset)
        return false
    end
    if not self:IsInGuildConnection() then return false end
    self:RequestGuildActivation(true)
    self:RequestConnectionRules()
    self:SendHello()
    if self:IsGuildConnectionActive() then self:RequestGuildPresence(false) end
    if self:IsRulesetBroadcaster() then
        self:SendGuildActivation(nil, true)
        self:SendConnectionRules(nil, true)
        self:SendGuildManagementSettings(nil, true)
        self:SendGuildFoundTradeExceptions(nil, true)
        self:SendGuildHomepageDescription(nil, true)
        self:SendGuildHomepageIcon(nil, true)
        self:SendGuildHomepageTag(nil, true)
        self:SendGuildHomepageClassBreakdown(nil, true)
    end
    if self.RaceLockedSync then self.RaceLockedSync:Broadcast() end
    self:Print(self.Colors.Green .. self:Text("FORCE_GUILD_SYNC_DONE") .. self.Colors.Reset)
    return true
end

function iRC:RequestGuildPresence(isOfficerPoll, isStartup)
    -- Presence probes and their small HELLO replies remain live in combat;
    -- deferring either side would make an active client appear missing.
    if not self:IsGuildConnectionActive() then return false end
    if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return false end
    local result = send(self.Prefix, table.concat({ "PRESENCE_REQUEST", WIRE_VERSION,
        isOfficerPoll and "OFFICER_POLL" or "REQUEST", isStartup and "STARTUP" or "" }, SEP), "GUILD")
    if result == false or type(result) == "number" and result ~= 0 then return false end
    if isOfficerPoll then lastPresencePollAt = time() end
    self:DebugMsg(self:Text("PRESENCE_POLL_SENT"), 3)
    if isOfficerPoll then schedulePresenceReview() end
    return true
end

function iRC:PollGuildPresence()
    -- Every officer receives guild profiles, but only the elected officer
    -- needs routine polls. Otherwise each member whispers every officer.
    if not self:IsGuildConnectionActive() or not self:HasGuildPermission("presence")
        or not self:IsPresenceNotificationLeader() or time() - lastPresencePollAt < 55 then return false end
    return self:RequestGuildPresence(true)
end

-- Enforcement audit and incident relay -------------------------------------

local function cleanWireText(value, limit)
    return tostring(value or ""):gsub("[%c]", " "):sub(1, limit)
end

local GUILD_FOUND_AUDIT_ACTIONS = {
    TRADE_BLOCKED = true,
    TRADE_EXCEPTION_APPROVED = true,
    MAIL_EXCEPTION_APPROVED = true,
    MAIL_BLOCKED = true,
    INBOX_BLOCKED = true,
    AUCTION_HOUSE_BLOCKED = true,
}

function iRC:StoreGuildFoundAudit(record)
    if type(record) ~= "table" or not GUILD_FOUND_AUDIT_ACTIONS[record.action] then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    connection.guildFoundAudit = connection.guildFoundAudit or {}
    local id = cleanWireText(record.id, 100)
    if id == "" then return false end
    for _, existing in ipairs(connection.guildFoundAudit) do
        if existing.id == id then return false end
    end
    connection.guildFoundAudit[#connection.guildFoundAudit + 1] = {
        id = id,
        player = cleanWireText(record.player, 80),
        occurredAt = math.floor(tonumber(record.occurredAt) or time()),
        action = record.action,
        target = cleanWireText(record.target, 80),
        receivedAt = time(),
    }
    while #connection.guildFoundAudit > 200 do table.remove(connection.guildFoundAudit, 1) end
    if self.RefreshOptionsIfShown then self:RefreshOptionsIfShown() end
    return true
end

function iRC:GetGuildFoundAuditRecords()
    local connection = self:GetConnection()
    return connection and connection.guildFoundAudit or {}
end

function iRC:RecordGuildFoundAudit(action, target)
    if not self:IsGuildFoundEconomyActive() or not GUILD_FOUND_AUDIT_ACTIONS[action] then return false end
    local occurredAt = time()
    local player = self:GetPlayerName()
    local id = table.concat({ self:NormalizeName(player), occurredAt, action, cleanWireText(target, 40) }, ":")
    self:StoreGuildFoundAudit({ id = id, player = player, occurredAt = occurredAt, action = action, target = target })
    send(self.Prefix, table.concat({ "GF_AUDIT", WIRE_VERSION, id, tostring(occurredAt), action, cleanWireText(target, 80) }, SEP), "GUILD")
    self:DebugMsg(self:Text("GUILDFOUND_AUDIT_SENT", action), 3)
    return true
end

function iRC:UploadGuildFoundAudit(targetName)
    -- Only recent records created by this character are replayed. Uploads are
    -- capped and rate-limited so officer login does not flood whispers.
    if not self:GuildMemberHasPermission(targetName, "incidents") then return false end
    local key, now = self:NormalizeName(targetName), time()
    if guildFoundAuditUploadAt[key] and now - guildFoundAuditUploadAt[key] < 300 then return false end
    guildFoundAuditUploadAt[key] = now
    local records, sentCount = self:GetGuildFoundAuditRecords(), 0
    for index = #records, 1, -1 do
        local record = records[index]
        if record.player and self:NormalizeName(record.player) == self:NormalizeName(self:GetPlayerName())
            and now - (tonumber(record.occurredAt) or 0) <= 604800 then
            send(self.Prefix, table.concat({
                "GF_AUDIT", WIRE_VERSION, cleanWireText(record.id, 100), tostring(record.occurredAt),
                record.action, cleanWireText(record.target, 80),
            }, SEP), "WHISPER", targetName)
            sentCount = sentCount + 1
            if sentCount >= 20 then break end
        end
    end
    if sentCount > 0 then self:DebugMsg(self:Text("GUILDFOUND_AUDIT_HISTORY_SENT", sentCount, self:FormatPlayerName(targetName)), 3) end
    return sentCount > 0
end

function iRC:SendGroupViolation(record)
    if not self:IsGuildConnectionActive() or type(record) ~= "table" then return false end
    local occurredAt = math.floor(tonumber(record.occurredAt) or time())
    local instanceName = cleanWireText(record.instanceName, 40)
    local players = cleanWireText(table.concat(record.players or {}, ", "), 80)
    local violationId = cleanWireText(record.id or (self:NormalizeName(self:GetPlayerName()) .. ":" .. occurredAt), 60)
    record.id = violationId
    send(self.Prefix, table.concat({ "GROUP_VIOLATION", WIRE_VERSION, violationId, tostring(occurredAt), instanceName, players }, SEP), "GUILD")
    local locallyReported = false
    if self:IsPresenceNotificationLeader() and SendChatMessage and not seenGroupViolations[violationId] then
        seenGroupViolations[violationId] = true
        record.reporter = record.reporter or self:GetPlayerName()
        self:StoreOfficerIncident(record)
        if self:IsAutomaticWarningEnabled("OFFICER") then
            self:QueueEnforcementNotification("OFFICER",
                self:Text("GROUP_VIOLATION_OFFICER", self:FormatPlayerName(self:GetPlayerName()), instanceName, displayPlayerList(players)),
                nil, self:FormatPlayerName(self:GetPlayerName()))
        end
        locallyReported = true
    end
    return locallyReported
end

function iRC:StoreOfficerIncident(record)
    if type(record) ~= "table" or not record.id then return false end
    local connection = self:GetConnection()
    if not connection then return false end
    connection.officerIncidents = connection.officerIncidents or {}
    for _, existing in ipairs(connection.officerIncidents) do
        if existing.id == record.id then return false end
    end
    connection.officerIncidents[#connection.officerIncidents + 1] = {
        id = record.id,
        reporter = cleanWireText(record.reporter, 80),
        occurredAt = math.floor(tonumber(record.occurredAt) or time()),
        instanceName = cleanWireText(record.instanceName, 60),
        players = type(record.players) == "table" and cleanWireText(table.concat(record.players, ", "), 100)
            or cleanWireText(record.players, 100),
        reason = cleanWireText(record.reason, 160),
        relayedBy = record.relayedBy,
        receivedAt = time(),
    }
    while #connection.officerIncidents > 100 do table.remove(connection.officerIncidents, 1) end
    if self.ConnectionDashboard then self.ConnectionDashboard:RefreshIfShown() end
    return true
end

function iRC:UploadOfficerIncidentsToGM(targetName)
    -- Rank 1 acts as the incident collector when the Guild Master is offline;
    -- those records are handed directly to rank 0 when they next appear.
    local ownRankIndex
    if GetGuildInfo then
        local _, _, playerRankIndex = GetGuildInfo("player")
        ownRankIndex = playerRankIndex
    end
    if ownRankIndex ~= 1 or getRulesRank(targetName) ~= 0 then return false end
    local targetKey, now = self:NormalizeName(targetName), time()
    if incidentUploadAt[targetKey] and now - incidentUploadAt[targetKey] < 300 then return false end
    incidentUploadAt[targetKey] = now
    local connection = self:GetConnection()
    local uploaded = false
    for _, record in ipairs(connection and connection.officerIncidents or {}) do
        if now - (tonumber(record.occurredAt) or 0) <= 86400 then
            send(self.Prefix, table.concat({
                "INCIDENT_UPLOAD", WIRE_VERSION,
                cleanWireText(record.id, 60), cleanWireText(record.reporter, 50),
                tostring(math.floor(tonumber(record.occurredAt) or now)),
                cleanWireText(record.instanceName, 40), cleanWireText(record.players, 60),
            }, SEP), "WHISPER", targetName)
            uploaded = true
        end
    end
    if uploaded then self:DebugMsg(self:Text("INCIDENTS_UPLOADED_TO_GM", self:FormatPlayerName(targetName)), 3) end
    return uploaded
end

local function senderIsKnown(sender)
    local connection = iRC:GetConnection()
    return connection and connection.members[iRC:NormalizeName(sender)] ~= nil
end

-- Incoming packet dispatcher -----------------------------------------------

local function isUnchangedManagementPacket(parts)
    -- Periodic relays commonly repeat data already stored locally. Recognizing
    -- exact repeats here avoids checksum work, writes, and unnecessary UI
    -- refreshes farther down the dispatcher.
    local kind = parts[1]
    if kind ~= "GUILD_SETTINGS" and kind ~= "GF_TRADE_EXCEPTIONS"
        and kind ~= "GUILD_HOMEPAGE_DESC" then return false end
    if parts[2] ~= (kind == "GUILD_SETTINGS" and GUILD_SETTINGS_VERSION or WIRE_VERSION) then return false end
    local connection = iRC:GetConnection()
    if not connection then return false end
    if kind == "GUILD_SETTINGS" then
        local saved = connection.guildNotifications
        local timestamp, source = tonumber(parts[4]), tostring(parts[5] or "")
        if not saved or not timestamp or timestamp <= 0 then return false end
        local enabled = parts[3] == "1"
        local mask = (saved.enableOfficerWarnings and 1 or 0) + (saved.enableWhisperWarnings and 2 or 0)
            + (saved.enableGuildWarnings and 4 or 0)
        return saved and timestamp == tonumber(saved.timestamp) and source == saved.source
            and enabled == (saved.welcomeNewMembers == true) and tonumber(parts[7]) == mask
            and tostring(parts[6] or ""):lower() == guildSettingsChecksum(enabled, timestamp, source, tonumber(parts[7]))
    elseif kind == "GF_TRADE_EXCEPTIONS" then
        local saved = connection.guildFoundTradeExceptionSettings
        if not saved or tonumber(parts[4]) ~= tonumber(saved.timestamp)
            or tostring(parts[5] or "") ~= tostring(saved.source or "") then return false end
        local mask, itemMasks = tradeExceptionsMask(saved), tradeItemMasks(saved)
        return tonumber(parts[3]) == mask and tostring(parts[7] or "") == itemMasks
            and tostring(parts[6] or ""):lower() == tradeExceptionsChecksum(mask, itemMasks, saved.timestamp, saved.source)
            and validMailException(parts, mask, itemMasks, saved.timestamp, saved.source)
            and (parts[8] == nil or (parts[8] == "1") == (saved.outgoingMail == true))
    else
        local saved = connection.guildHomepageDescription
        return saved and tonumber(parts[4]) and tonumber(parts[4]) <= tonumber(saved.timestamp or 0)
    end
end

local managementUIRefreshPending
local function scheduleReceivedManagementUIRefresh()
    if managementUIRefreshPending then return end
    if not C_Timer or not C_Timer.After then
        if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
        return
    end
    managementUIRefreshPending = true
    C_Timer.After(0.4, function()
        managementUIRefreshPending = nil
        if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
    end)
end

local function handleMessage(prefix, message, distribution, sender)
    -- Every branch below is a trust boundary. A packet must match its version,
    -- expected channel, guild membership, permission/authority, timestamp, and
    -- checksum requirements before it can change saved state.
    if prefix ~= iRC.Prefix or not iRC:IsInGuildConnection() then return end
    if iRC:NormalizeName(sender) == iRC:NormalizeName(iRC:GetPlayerName()) then return end
    local parts, kind = split(message), nil
    kind = parts[1]

    -- These feature modules share the main prefix but own their schemas and
    -- storage. Route them early so this already-large dispatcher stays focused
    -- on connection state.
    if kind == "RECRUIT_STATUS" or kind == "RECRUIT_REQUEST" then
        if iRC.Recruitment and iRC:IsGuildMemberName(sender) and iRC.Recruitment:ReceiveSync(parts, sender)
            and kind == "RECRUIT_STATUS" and iRC.RecordRelayReceipt then
            local source = cleanWireText(parts[6], 80)
            iRC:RecordRelayReceipt("recruitment", sender, source ~= "" and source or sender, tonumber(parts[5]))
        end
        return
    end
    if kind == "PROGRESS" then
        if iRC.Progress and iRC:IsGuildConnectionActive() then
            iRC.Progress:Receive(parts, sender, distribution)
        end
        return
    end
    if kind == "IDENT_EVENT" or kind == "IDENT_REQUEST" or kind == "IDENT_MEMBER" or kind == "IDENT_ADMIN_MEMBER"
        or kind == "IDENT_LINK_REQUEST" or kind == "IDENT_LINK_DECLINE" then
        if iRC.Identity and iRC:IsGuildMemberName(sender) and iRC.Identity:ReceiveSync(parts, sender)
            and iRC.RecordRelayReceipt then
            if kind == "IDENT_EVENT" then
                iRC:RecordRelayReceipt("guildLog", sender, nil, tonumber(parts[4]))
            elseif kind == "IDENT_MEMBER" or kind == "IDENT_ADMIN_MEMBER" then
                iRC:RecordRelayReceipt("identity", sender, sender, tonumber(parts[3]))
            end
        end
        return
    end
    if isUnchangedManagementPacket(parts) then return end
    if kind == "PROF_SUM" or kind == "PROF_REC" then
        if distribution == "GUILD" and iRC.Professions then iRC.Professions:Receive(message, sender) end
        return
    end
    if kind == "GUILD_ACTIVATION" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        if parts[3] ~= "0" and parts[3] ~= "1" then return end
        local active = parts[3] == "1"
        local connection = iRC:GetConnection()
        if not connection then return end
        local savedTimestamp = math.max(0, math.floor(tonumber(connection.activationTimestamp) or 0))
        local incomingTimestamp = tonumber(parts[4])
        local source = tostring(parts[5] or sender):gsub("[%c]", ""):sub(1, 80)
        local senderRank, sourceRank = getRulesRank(sender), getRulesRank(source)
        local sourceIsSender = iRC:NormalizeName(source) == iRC:NormalizeName(sender)
        local sourceIsGuildMaster = rankHasGuildMasterAuthority(sourceRank, connection)

        -- A relay cannot legitimize an activation created by an old test admin.
        -- A real delegated officer can establish a new connection through the
        -- automatic bootstrap path; established inactive guilds need a GM.
        if not senderRank or not sourceRank then return end
        if active then
            if not sourceIsGuildMaster and (not rankHasDelegatedPermission(sourceRank, connection, source)
                or savedTimestamp > 0) then return end
            if not sourceIsSender and not rankHasGuildMasterAuthority(senderRank, connection) then return end
        elseif not sourceIsGuildMaster or not rankHasGuildMasterAuthority(senderRank, connection) then
            return
        end
        -- Old activation packets carried no timestamp. They may bootstrap a
        -- completely new guild, but can never disable or overwrite saved state.
        if not incomingTimestamp then
            if not active or savedTimestamp > 0 or iRC:IsGuildConnectionActive() then return end
            incomingTimestamp = 1
        end
        incomingTimestamp = math.floor(incomingTimestamp)
        if incomingTimestamp <= savedTimestamp or incomingTimestamp > time() + 300 or source == "" then return end
        local changed = iRC:SetGuildConnectionActive(active, true, incomingTimestamp, source)
        iRC:RecordManagementConnectionStatus("activation", source, incomingTimestamp, sender)
        if active and changed then scheduleHello(nil, 3) end
        iRC:DebugMsg(iRC:Text("GUILD_ACTIVATION_RECEIVED", sender, active and iRC:Text("GUILD_ACTIVE") or iRC:Text("GUILD_INACTIVE")), 3)
        return
    elseif kind == "GUILD_ACTIVATION_REQUEST" and parts[2] == WIRE_VERSION and iRC:IsRulesetBroadcaster()
        and (distribution == "GUILD" or iRC:IsGuildMemberName(sender)) then
        -- Bootstrap the requesting client directly. A guild broadcast can be
        -- missed while its roster and addon-message state are still loading,
        -- leaving that client inactive and therefore unable to send HELLO.
        iRC:SendGuildActivation(sender, true)
        if iRC:IsGuildConnectionActive() then
            iRC:SendConnectionRules(sender)
            iRC:SendGuildManagementSettings(sender)
            iRC:SendGuildContacts(sender)
            iRC:SendGuildFoundTradeExceptions(sender)
            iRC:SendGuildHomepageDescription(sender)
            iRC:SendGuildHomepageIcon(sender)
            iRC:SendGuildHomepageTag(sender)
            iRC:SendGuildHomepageClassBreakdown(sender)
            send(iRC.Prefix, table.concat({ "PRESENCE_REQUEST", WIRE_VERSION, "REQUEST" }, SEP), "WHISPER", sender)
        end
        return
    elseif kind == "RULES_REQUEST" and parts[2] == WIRE_VERSION and distribution == "GUILD"
        and iRC:IsGuildMemberName(sender) and iRC:IsRulesetBroadcaster() and iRC:IsGuildConnectionActive() then
        local requestedHex = tostring(parts[3] or "0"):lower()
        local requestedTimestamp = #requestedHex <= 12 and requestedHex:match("^[0-9a-f]+$")
            and (tonumber(requestedHex, 16) or 0) or -1
        local connection = iRC:GetConnection()
        local localHex = tostring(connection and connection.rulesTimestampHex or "0"):lower()
        local localTimestamp = localHex:match("^[0-9a-f]+$") and (tonumber(localHex, 16) or 0) or 0
        if requestedTimestamp >= 0 and localTimestamp > requestedTimestamp then iRC:SendConnectionRules(sender) end
        return
    end
    if not iRC:IsGuildConnectionActive() then return end

    -- Presence, enforcement, and audit packets ------------------------------

    if kind == "HELLO" and parts[2] == WIRE_VERSION then
        local profile = profileFromWire(parts, 3)
        if profile and iRC:NormalizeName(profile.name) == iRC:NormalizeName(sender) then
            iRC:StoreMemberProfile(profile)
            if iRC.RecordRelayReceipt then iRC:RecordRelayReceipt("presence", sender, sender) end
            summarizeProfileDebug(sender)
            iRC:UploadOfficerIncidentsToGM(sender)
            iRC:UploadGuildFoundAudit(sender)
            if iRC.RaceLockedSync then
                iRC.RaceLockedSync:RelayOverrides(sender)
                if iRC.RaceLockedSync.RelayWitnesses then iRC.RaceLockedSync:RelayWitnesses(sender) end
            end
        end
    elseif kind == "PRESENCE_REQUEST" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        if parts[3] == "OFFICER_POLL" then
            -- Replies are whispered to the polling officer, not to everyone
            -- who heard the request. Never postpone our own poll here.
            schedulePresenceReview()
        end
        iRC:DebugMsg(iRC:Text("PRESENCE_POLL_RECEIVED", sender), 3)
        scheduleHello(sender, 5)
        if parts[4] == "STARTUP" and iRC.RaceLockedSync then
            C_Timer.After(0.5 + math.random() * 5, function()
                if iRC:IsGuildMemberName(sender) then iRC.RaceLockedSync:Broadcast(sender) end
            end)
        end
    elseif kind == "GROUP_VIOLATION" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local violationId, occurredAt = parts[3], tonumber(parts[4])
        local instanceName, players = cleanWireText(parts[5], 60), cleanWireText(parts[6], 100)
        if violationId and violationId ~= "" and #violationId <= 100 and occurredAt
            and occurredAt <= time() + 300 and occurredAt >= time() - 86400
            and iRC:IsPresenceNotificationLeader() and SendChatMessage then
            if not seenGroupViolations[violationId] then
                seenGroupViolations[violationId] = true
                iRC:StoreOfficerIncident({
                    id = violationId, reporter = sender, relayedBy = sender, occurredAt = occurredAt,
                    instanceName = instanceName, players = players,
                })
                if iRC:IsAutomaticWarningEnabled("OFFICER") then
                    iRC:QueueEnforcementNotification("OFFICER",
                        iRC:Text("GROUP_VIOLATION_OFFICER", iRC:FormatPlayerName(sender), instanceName, displayPlayerList(players)),
                        nil, iRC:FormatPlayerName(sender))
                end
            end
            -- Always acknowledge a valid repeat. The first acknowledgement may
            -- have been lost even though the officer notice was already sent.
            send(iRC.Prefix, table.concat({ "GROUP_VIOLATION_ACK", WIRE_VERSION, violationId }, SEP), "WHISPER", sender)
        end
    elseif kind == "GROUP_VIOLATION_ACK" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        if iRC:GuildMemberHasPermission(sender, "presence") then
            if iRC.MarkGroupViolationReported then iRC:MarkGroupViolationReported(parts[3]) end
        else
            iRC:DebugMsg("Rejected group-violation acknowledgement from unauthorized member "
                .. iRC:FormatPlayerName(sender) .. ".", 2)
        end
    elseif kind == "GF_AUDIT" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) and iRC:HasGuildPermission("incidents") then
        local occurredAt, action = tonumber(parts[4]), parts[5]
        if occurredAt and occurredAt <= time() + 300 and occurredAt >= time() - 604800
            and GUILD_FOUND_AUDIT_ACTIONS[action] then
            iRC:StoreGuildFoundAudit({
                id = cleanWireText(parts[3], 100), player = sender, occurredAt = occurredAt,
                action = action, target = cleanWireText(parts[6], 80),
            })
            iRC:DebugMsg(iRC:Text("GUILDFOUND_AUDIT_RECEIVED", action, sender), 3)
        end
    elseif kind == "INCIDENT_UPLOAD" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local ownRankIndex
        if GetGuildInfo then
            local _, _, playerRankIndex = GetGuildInfo("player")
            ownRankIndex = playerRankIndex
        end
        local occurredAt = tonumber(parts[5])
        if ownRankIndex == 0 and getRulesRank(sender) == 1 and parts[3] and parts[3] ~= "" and occurredAt
            and occurredAt <= time() + 300 and occurredAt >= time() - 86400 then
            iRC:StoreOfficerIncident({
                id = cleanWireText(parts[3], 70), reporter = cleanWireText(parts[4], 60),
                relayedBy = sender,
                occurredAt = occurredAt, instanceName = cleanWireText(parts[6], 45),
                players = cleanWireText(parts[7], 60),
            })
        end
    elseif kind == "GUILD_MASTER_RANK" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        -- Permission packets are accepted only from the appropriate authority.
        -- Each value is range-checked and tied to its timestamp by a checksum.
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local value, timestamp, checksum = tonumber(parts[3]), tonumber(parts[4]), tostring(parts[5] or ""):lower()
        local now = time()
        local unverifiedRank = (tonumber(connection.guildMasterRank) or 0) > 0 and iRC:GetGuildMasterRank(connection) == 0
        if senderRank == 0 and value and value >= 0 and value <= 9 and value == math.floor(value) and timestamp and timestamp > 0
            and timestamp <= now + 300 and checksum == rulesBackupChecksum(tostring(parts[3]) .. SEP .. timestamp)
            and (unverifiedRank or timestamp >= math.floor(tonumber(connection.guildMasterRankTimestamp) or 0)) then
            if unverifiedRank and connection.managementConnectionStatus then
                connection.managementConnectionStatus.guildMasterRank = nil
            end
            connection.guildMasterRank = value
            connection.guildMasterRankConfirmedValue = value
            connection.guildMasterRankTimestamp = math.floor(timestamp)
            iRC:RecordManagementConnectionStatus("permissions", sender, timestamp, sender, now, "guildMasterRank")
            if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
            if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
        end
    elseif kind == "RANK_PERMISSIONS" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local wire, timestamp, checksum = tostring(parts[3] or ""), tonumber(parts[4]), tostring(parts[5] or ""):lower()
        local now = time()
        if rankHasGuildMasterAuthority(senderRank, connection) and timestamp and timestamp > 0 and timestamp <= now + 300
            and checksum == rulesBackupChecksum(wire .. SEP .. timestamp)
            and timestamp >= math.floor(tonumber(connection.rankPermissionsTimestamp) or 0) then
            local values, count = {}, 0
            for value in wire:gmatch("[^,]+") do
                local parsedValue = tonumber(value)
                if not parsedValue or parsedValue < 0 or parsedValue > 9 then count = -99; break end
                count = count + 1; values[count] = math.floor(parsedValue)
            end
            if count == 6 then
                connection.rankPermissionAuthors = connection.rankPermissionAuthors or {}
                for index, key in ipairs({ "verification", "presence", "incidents", "tradeExceptions", "notifications", "homepage" }) do
                    connection.rankPermissions[key] = values[index]
                    connection.rankPermissionAuthors[key] = { source = sender, rank = values[index] }
                end
                connection.rankPermissionsTimestamp = math.floor(timestamp)
                iRC:RecordManagementConnectionStatus("permissions", sender, timestamp, sender, now, "rankPermissions")
                if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
                if iRC.ConnectionDashboard then iRC.ConnectionDashboard:RefreshIfShown() end
            end
        end
    elseif kind == "ROSTER_HISTORY_PERMISSION" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local value, timestamp, checksum = tonumber(parts[3]), tonumber(parts[4]), tostring(parts[5] or ""):lower()
        local now = time()
        if rankHasGuildMasterAuthority(senderRank, connection) and value and value >= 0 and value <= 9 and timestamp and timestamp > 0
            and timestamp <= now + 300 and checksum == rulesBackupChecksum(tostring(parts[3]) .. SEP .. timestamp)
            and timestamp >= math.floor(tonumber(connection.rankPermissionsTimestamp) or 0) then
            connection.rankPermissions.rosterHistory = math.floor(value)
            connection.rankPermissionAuthors = connection.rankPermissionAuthors or {}
            connection.rankPermissionAuthors.rosterHistory = { source = sender, rank = connection.rankPermissions.rosterHistory }
            if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
            if iRC.ConnectionDashboard then iRC.ConnectionDashboard:RefreshIfShown() end
        end
    elseif kind == "MEMBER_REMOVAL_PERMISSION" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local value, timestamp, checksum = tonumber(parts[3]), tonumber(parts[4]), tostring(parts[5] or ""):lower()
        local now = time()
        if rankHasGuildMasterAuthority(senderRank, connection) and value and value >= 0 and value <= 9 and timestamp and timestamp > 0
            and timestamp <= now + 300 and checksum == rulesBackupChecksum(tostring(parts[3]) .. SEP .. timestamp)
            and timestamp >= math.floor(tonumber(connection.rankPermissionsTimestamp) or 0) then
            connection.rankPermissions.memberRemoval = math.floor(value)
            connection.rankPermissionAuthors = connection.rankPermissionAuthors or {}
            connection.rankPermissionAuthors.memberRemoval = { source = sender, rank = connection.rankPermissions.memberRemoval }
            if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
            if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
        end
    elseif kind == "IDENTITY_PERMISSION" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local value, timestamp, checksum = tonumber(parts[3]), tonumber(parts[4]), tostring(parts[5] or ""):lower()
        local now = time()
        if rankHasGuildMasterAuthority(senderRank, connection) and value and value >= 0 and value <= 9 and timestamp and timestamp > 0
            and timestamp <= now + 300 and checksum == rulesBackupChecksum(tostring(parts[3]) .. SEP .. timestamp)
            and timestamp >= math.floor(tonumber(connection.rankPermissionsTimestamp) or 0) then
            connection.rankPermissions.identity = math.floor(value)
            connection.rankPermissionAuthors = connection.rankPermissionAuthors or {}
            connection.rankPermissionAuthors.identity = { source = sender, rank = connection.rankPermissions.identity }
            if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
            if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
        end
    elseif kind == "RANK_MANAGEMENT_PERMISSION" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local value, timestamp, checksum = tonumber(parts[3]), tonumber(parts[4]), tostring(parts[5] or ""):lower()
        local now = time()
        if rankHasGuildMasterAuthority(senderRank, connection) and value and value >= 0 and value <= 9
            and value == math.floor(value) and timestamp and timestamp > 0 and timestamp <= now + 300
            and checksum == rulesBackupChecksum(tostring(parts[3]) .. SEP .. timestamp)
            and timestamp >= math.floor(tonumber(connection.rankPermissionsTimestamp) or 0) then
            connection.rankPermissions.rankManagement = value
            connection.rankPermissionAuthors = connection.rankPermissionAuthors or {}
            connection.rankPermissionAuthors.rankManagement = { source = sender, rank = connection.rankPermissions.rankManagement }
            if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
            if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
        end
    elseif kind == "RECRUITMENT_PERMISSION" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local value, timestamp, checksum = tonumber(parts[3]), tonumber(parts[4]), tostring(parts[5] or ""):lower()
        local now = time()
        if rankHasGuildMasterAuthority(senderRank, connection) and value and value >= 0 and value <= 9
            and value == math.floor(value) and timestamp and timestamp > 0 and timestamp <= now + 300
            and checksum == rulesBackupChecksum(tostring(parts[3]) .. SEP .. timestamp)
            and timestamp >= math.floor(tonumber(connection.rankPermissionsTimestamp) or 0) then
            connection.rankPermissions.recruitment = value
            connection.rankPermissionAuthors = connection.rankPermissionAuthors or {}
            connection.rankPermissionAuthors.recruitment = { source = sender, rank = connection.rankPermissions.recruitment }
            if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
            if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
        end
    elseif kind == "MEMBER_PERMISSIONS" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local name = cleanWireText(parts[3], 80)
        local mask, timestamp = tonumber(parts[4]), tonumber(parts[5])
        local source, checksum = cleanWireText(parts[6], 80), tostring(parts[7] or ""):lower()
        local now = time()
        local key = iRC:NormalizeName(name)
        local current = connection and connection.memberPermissions and connection.memberPermissions[key]
        if connection and rankHasGuildMasterAuthority(senderRank, connection) and name ~= ""
            and iRC:IsGuildMemberName(name) and mask and mask == math.floor(mask) and mask >= 0 and mask <= 2047
            and timestamp and timestamp > 0 and timestamp <= now + 300
            and iRC:IsGuildMasterName(source)
            and checksum == memberPermissionsChecksum(name, math.floor(mask), math.floor(timestamp), source)
            and timestamp >= math.floor(tonumber(current and current.timestamp) or 0) then
            local permissions, permissionProof = {}, {}
            -- The note grants have an independent timestamp and can arrive
            -- before this older packet. Do not erase them on reordering.
            for _, permission in ipairs({ "notesView", "notesAdd", "notesManage" }) do
                permissions[permission] = current and current.permissions and current.permissions[permission] or nil
            end
            for index, permission in ipairs(iRC.PermissionOrder or {}) do
                if index <= 11 and math.floor(mask / (2 ^ (index - 1))) % 2 == 1 then
                    permissions[permission], permissionProof[permission] = true, true
                end
            end
            connection.memberPermissions[key] = {
                name = iRC:FormatPlayerName(name), permissions = permissions,
                timestamp = math.floor(timestamp), source = source, permissionSender = sender,
                permissionProof = permissionProof,
                notePermissionsTimestamp = current and current.notePermissionsTimestamp,
                notePermissionsSource = current and current.notePermissionsSource,
                notePermissionProof = current and current.notePermissionProof,
            }
            iRC:RecordManagementConnectionStatus("permissions", source, timestamp, sender, now, "memberPermissions")
            if key == iRC:NormalizeName(iRC:GetPlayerName()) and connection.rulesBootstrap == true
                and iRC:CanAutomaticallyEstablishGuildRules() and iRC.ScheduleNewGuildActivation then
                iRC:ScheduleNewGuildActivation(0)
            end
            if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
            if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
            if iRC.ConnectionDashboard then iRC.ConnectionDashboard:RefreshIfShown() end
        end
    elseif kind == "GUILD_SETTINGS" and parts[2] == GUILD_SETTINGS_VERSION and iRC:IsGuildMemberName(sender) then
        -- Notification settings have their own wire version because the mask's
        -- meaning changed in an older release and cannot be guessed safely.
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local senderIsGuildMaster = rankHasGuildMasterAuthority(senderRank, connection)
        local receiverIsGuildMaster = iRC:IsGuildMaster()
        local enabled = parts[3] == "1"
        local timestamp = tonumber(parts[4])
        local source = tostring(parts[5] or ""):gsub("[%c]", ""):sub(1, 80)
        local checksum = tostring(parts[6] or ""):lower()
        local warningMask = parts[7] and math.max(0, math.min(7, math.floor(tonumber(parts[7]) or 0))) or nil
        local now = GetServerTime and GetServerTime() or time()
        if iRC:GuildMemberHasPermission(sender, "notifications") and timestamp and timestamp > 0 and timestamp <= now + 300
            and warningMask ~= nil and iRC:GuildMemberHasPermission(source, "notifications")
            and checksum == guildSettingsChecksum(enabled, timestamp, source, warningMask) then
            local connection = iRC:GetConnection()
            local settings = connection.guildNotifications
            local savedTimestamp = math.floor(tonumber(settings.timestamp) or 0)
            local savedSource = tostring(settings.source or "")
            local currentEnabled = settings.welcomeNewMembers == true
            if timestamp < savedTimestamp then return end
            local function applyWarningSettings()
                if warningMask == nil then return end
                settings.enableOfficerWarnings = warningMask % 2 >= 1
                settings.enableWhisperWarnings = math.floor(warningMask / 2) % 2 >= 1
                settings.enableGuildWarnings = math.floor(warningMask / 4) % 2 >= 1
            end
            if senderIsGuildMaster then
                settings.welcomeNewMembers = enabled
                applyWarningSettings()
                settings.timestamp = math.floor(timestamp)
                settings.source = source
                iRC:RecordManagementConnectionStatus("notifications", source, timestamp, sender, now)
                if iRC.PendingManagementConflicts then iRC.PendingManagementConflicts.WELCOME = nil end
                iRC:DebugMsg(iRC:Text("GUILD_SETTINGS_RECEIVED", sender), 3)
                scheduleReceivedManagementUIRefresh()
            elseif receiverIsGuildMaster and (timestamp > savedTimestamp or enabled ~= currentEnabled) then
                -- The Guild Master confirms a delegated change by saving and
                -- broadcasting a fresh GM-authored package.
                applyWarningSettings()
                iRC:SetNewMemberWelcomeEnabled(enabled)
                if iRC.PendingManagementConflicts then iRC.PendingManagementConflicts.WELCOME = nil end
            elseif timestamp == savedTimestamp and enabled ~= currentEnabled then
                local currentChecksum = guildSettingsChecksum(currentEnabled, savedTimestamp, savedSource)
                sendManagementConflict(sender, "WELCOME", currentEnabled and "1" or "0", savedTimestamp, savedSource, currentChecksum)
                showManagementConflict("WELCOME", source, function()
                    iRC:SetNewMemberWelcomeEnabled(enabled)
                end, function()
                    iRC:SetNewMemberWelcomeEnabled(currentEnabled)
                end)
            elseif timestamp > savedTimestamp then
                settings.welcomeNewMembers = enabled
                applyWarningSettings()
                settings.timestamp = math.floor(timestamp)
                settings.source = source
                iRC:RecordManagementConnectionStatus("notifications", source, timestamp, sender, now)
                iRC:DebugMsg(iRC:Text("GUILD_SETTINGS_RECEIVED", sender), 3)
                scheduleReceivedManagementUIRefresh()
            end
        end
    elseif kind == "GUILD_HOMEPAGE_DESC" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        -- Homepage/contact packets form one management family. Newer valid
        -- timestamps replace older values and trigger one deferred UI refresh.
        if iRC:DeferLowTraffic("traffic:homepage-description-receive:" .. iRC:NormalizeName(sender), function()
            handleMessage(prefix, message, distribution, sender)
        end) then return end
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local value, timestamp = tostring(parts[3] or ""), tonumber(parts[4])
        local editedBy = tostring(parts[5] or ""):gsub("[%c]", ""):sub(1, 80)
        local checksum = tostring(parts[6] or ""):lower()
        local saved = connection.guildHomepageDescription
        if #value <= iRC.GuildHomepageDescriptionMaxLength and not value:find("[%c]")
            and not iRC:ContainsProfanity(value)
            and iRC:GuildMemberHasPermission(sender, "homepage")
            and timestamp and timestamp > math.floor(tonumber(saved.timestamp) or 0) and timestamp <= time() + 300
            and iRC:GuildMemberHasPermission(editedBy, "homepage") and checksum == rulesBackupChecksum(value .. SEP .. timestamp .. SEP .. editedBy) then
            saved.text, saved.timestamp, saved.editedBy = value, math.floor(timestamp), editedBy
            iRC:RecordManagementConnectionStatus("homepage", editedBy, timestamp, sender, time(), "homepageDescription")
            scheduleReceivedManagementUIRefresh()
            if iRC.RaceGrid then
                if iRC.RaceGrid.MarkLocalReportDirty then iRC.RaceGrid:MarkLocalReportDirty() end
                iRC.RaceGrid:BroadcastReport(false)
            end
        end
    elseif kind == "GUILD_HOMEPAGE_ICON" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local icon, timestamp = tonumber(parts[3]), tonumber(parts[4])
        local editedBy, checksum = tostring(parts[5] or ""):gsub("[%c]", ""):sub(1, 80), tostring(parts[6] or ""):lower()
        local saved = connection.guildHomepageIcon
        if icon and icon == math.floor(icon) and icon >= 1 and icon <= #iRC.GuildHomepageIcons
            and iRC:GuildMemberHasPermission(sender, "homepage")
            and timestamp and timestamp > math.floor(tonumber(saved.timestamp) or 0) and timestamp <= time() + 300
            and iRC:GuildMemberHasPermission(editedBy, "homepage") and checksum == rulesBackupChecksum(table.concat({ icon, timestamp, editedBy }, SEP)) then
            saved.icon, saved.timestamp, saved.editedBy = icon, math.floor(timestamp), editedBy
            iRC:RecordManagementConnectionStatus("homepage", editedBy, timestamp, sender, time(), "homepageIcon")
            if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
            if iRC.RaceGrid then
                if iRC.RaceGrid.MarkLocalReportDirty then iRC.RaceGrid:MarkLocalReportDirty() end
                iRC.RaceGrid:BroadcastReport(false)
            end
        end
    elseif kind == "GUILD_HOMEPAGE_CLASSES" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local mode = tostring(parts[3] or "")
        local minLevel, maxLevel, timestamp = tonumber(parts[4]), tonumber(parts[5]), tonumber(parts[6])
        local editedBy = tostring(parts[7] or ""):gsub("[%c]", ""):sub(1, 80)
        local checksum = tostring(parts[8] or ""):lower()
        local saved = connection.guildHomepageClassBreakdown
        local validMode = mode == "ALL" or mode == "RANGE" or mode == "MAX"
        local fingerprint = table.concat({ mode, parts[4] or "", parts[5] or "", parts[6] or "", editedBy }, SEP)
        if validMode and minLevel and minLevel == math.floor(minLevel) and minLevel >= 1 and minLevel <= 60
            and maxLevel and maxLevel == math.floor(maxLevel) and maxLevel >= minLevel and maxLevel <= 60
            and iRC:GuildMemberHasPermission(sender, "homepage")
            and timestamp and timestamp > math.floor(tonumber(saved.timestamp) or 0) and timestamp <= time() + 300
            and iRC:GuildMemberHasPermission(editedBy, "homepage") and checksum == rulesBackupChecksum(fingerprint) then
            saved.mode, saved.minLevel, saved.maxLevel = mode, minLevel, maxLevel
            saved.timestamp, saved.editedBy = math.floor(timestamp), editedBy
            iRC:RecordManagementConnectionStatus("homepage", editedBy, timestamp, sender, time(), "homepageClasses")
            scheduleReceivedManagementUIRefresh()
            if iRC.RaceGrid then
                if iRC.RaceGrid.MarkLocalReportDirty then iRC.RaceGrid:MarkLocalReportDirty() end
                iRC.RaceGrid:BroadcastReport(false)
            end
        end
    elseif kind == "GUILD_HOMEPAGE_TAG" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local tag, timestamp = tostring(parts[3] or ""), tonumber(parts[4])
        local editedBy = tostring(parts[5] or ""):gsub("[%c]", ""):sub(1, 80)
        local checksum = tostring(parts[6] or ""):lower()
        local saved = connection.guildHomepageTag
        local fingerprint = table.concat({ tag, parts[4] or "", editedBy }, SEP)
        if (tag == "NORMAL" or tag == "PVE" or tag == "PVP" or tag == "RP")
            and iRC:GuildMemberHasPermission(sender, "homepage")
            and timestamp and timestamp > math.floor(tonumber(saved.timestamp) or 0) and timestamp <= time() + 300
            and iRC:GuildMemberHasPermission(editedBy, "homepage") and checksum == rulesBackupChecksum(fingerprint) then
            saved.tag, saved.timestamp, saved.editedBy = tag, math.floor(timestamp), editedBy
            iRC:RecordManagementConnectionStatus("homepage", editedBy, timestamp, sender, time(), "homepageTag")
            scheduleReceivedManagementUIRefresh()
            if iRC.RaceGrid then
                if iRC.RaceGrid.MarkLocalReportDirty then iRC.RaceGrid:MarkLocalReportDirty() end
                iRC.RaceGrid:BroadcastReport(false)
            end
        end
    elseif kind == "GUILD_CONTACTS" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local contacts, timestamp = tostring(parts[3] or ""), tonumber(parts[4])
        local source, checksum = tostring(parts[5] or ""):gsub("[%c]", ""):sub(1, 40), tostring(parts[6] or ""):lower()
        local valid, count = #contacts <= 140, 0
        for name in contacts:gmatch("[^,]+") do
            count = count + 1
            if count > 5 or not iRC:ResolveGuildMemberFullName(name:gsub("^%s+", ""):gsub("%s+$", "")) then valid = false end
        end
        if valid and iRC:GuildMemberHasPermission(sender, "homepage")
            and timestamp and timestamp > math.floor(tonumber(connection.guildContactsTimestamp) or 0) and timestamp <= time() + 300
            and iRC:GuildMemberHasPermission(source, "homepage")
            and checksum == rulesBackupChecksum(contacts .. SEP .. timestamp .. SEP .. source) then
            connection.rules.guildContacts = contacts
            connection.guildContactsTimestamp, connection.guildContactsSource = math.floor(timestamp), source
            iRC:RecordManagementConnectionStatus("homepage", source, timestamp, sender, time(), "guildContacts")
            if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
            if iRC.RaceGrid then
                if iRC.RaceGrid.MarkLocalReportDirty then iRC.RaceGrid:MarkLocalReportDirty() end
                iRC.RaceGrid:BroadcastReport(false)
            end
        end
    elseif kind == "GUILD_CONTACT_NOTE" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local name, addedAt = tostring(parts[3] or ""), tonumber(parts[4])
        local addedBy = tostring(parts[5] or ""):gsub("[%c]", ""):sub(1, 40)
        local updatedAt, note = tonumber(parts[6]), tostring(parts[7] or "")
        local fullName = iRC:ResolveGuildMemberFullName(name)
        local now = GetServerTime and GetServerTime() or time()
        if iRC:GuildMemberHasPermission(sender, "homepage") and fullName == name
            and addedAt and addedAt > 0 and addedAt <= now + 300
            and updatedAt and updatedAt >= addedAt and updatedAt <= now + 300 and addedBy ~= ""
            and #note <= 80 and not note:find("[%c]") then
            connection.guildContactDetails = connection.guildContactDetails or {}
            local current = connection.guildContactDetails[name]
            if not current or updatedAt > math.floor(tonumber(current.updatedAt) or 0) then
                connection.guildContactDetails[name] = { addedAt = math.floor(addedAt), addedBy = addedBy,
                    updatedAt = math.floor(updatedAt), note = note }
                iRC:RecordManagementConnectionStatus("homepage", sender, updatedAt, sender, now, "guildContactNotes")
                if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
            end
        end
    elseif kind == "GF_TRADE_EXCEPTIONS" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        local senderRank = getRulesRank(sender)
        local senderIsGuildMaster = rankHasGuildMasterAuthority(senderRank, connection)
        local receiverIsGuildMaster = iRC:IsGuildMaster()
        local mask, timestamp = tonumber(parts[3]), tonumber(parts[4])
        local source = tostring(parts[5] or ""):gsub("[%c]", ""):sub(1, 80)
        local checksum = tostring(parts[6] or ""):lower()
        local itemMasks = tostring(parts[7] or "")
        local now = GetServerTime and GetServerTime() or time()
        if iRC:GuildMemberHasPermission(sender, "tradeExceptions")
            and mask and mask >= 0 and mask <= 255 and mask == math.floor(mask)
            and timestamp and timestamp > 0 and timestamp <= now + 300
            and iRC:GuildMemberHasPermission(source, "tradeExceptions")
            and itemMasks:match("^%d+,%d+,%d+,%d+,%d+$") and #itemMasks <= 45
            and checksum == tradeExceptionsChecksum(mask, itemMasks, timestamp, source)
            and validMailException(parts, mask, itemMasks, timestamp, source) then
            local settings = connection.guildFoundTradeExceptionSettings
            local savedTimestamp = math.floor(tonumber(settings.timestamp) or 0)
            if timestamp < savedTimestamp then return end
            if senderIsGuildMaster or timestamp > savedTimestamp then
                for index, key in ipairs(TRADE_EXCEPTION_KEYS) do
                    settings[key] = math.floor(mask / (2 ^ (index - 1))) % 2 == 1
                end
                settings.items = settings.items or {}
                local itemMaskValues = {}
                for value in itemMasks:gmatch("%d+") do itemMaskValues[#itemMaskValues + 1] = tonumber(value) or 0 end
                applyTradeItemMasks(settings, itemMaskValues)
                if parts[8] ~= nil then settings.outgoingMail = parts[8] == "1" end
                settings.timestamp, settings.source = math.floor(timestamp), source
                if iRC.Enforcement then iRC.Enforcement:UpdateMailRestriction() end
                iRC:RecordManagementConnectionStatus("guildFound", source, timestamp, sender, now)
                if receiverIsGuildMaster and not senderIsGuildMaster then
                    settings.timestamp = math.max(now, settings.timestamp + 1)
                    settings.source = iRC:GetPlayerName()
                    iRC:SendGuildFoundTradeExceptions(nil, true)
                end
                scheduleReceivedManagementUIRefresh()
            end
        end
    elseif kind == "MGMT_CONFLICT" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        local connection = iRC:GetConnection()
        if not connection then return end
        local senderRank = getRulesRank(sender)
        local settingKind, value = parts[3], tostring(parts[4] or "")
        local timestamp, source = tonumber(parts[5]), tostring(parts[6] or ""):gsub("[%c]", ""):sub(1, 80)
        local checksum = tostring(parts[7] or ""):lower()
        local now = GetServerTime and GetServerTime() or time()
        local permission = settingKind == "WELCOME" and "notifications" or nil
        local allowedRank = permission and iRC:GetGuildRankPermission(permission)
        if allowedRank and iRC:GuildMemberHasPermission(sender, permission)
            and timestamp and timestamp > 0 and timestamp <= now + 300
            and iRC:GuildMemberHasPermission(source, permission) then
            if settingKind == "WELCOME" and (value == "0" or value == "1")
                and checksum == guildSettingsChecksum(value == "1", timestamp, source) then
                local settings, incoming = connection.guildNotifications, value == "1"
                local current = settings.welcomeNewMembers == true
                if timestamp == math.floor(tonumber(settings.timestamp) or 0) and incoming ~= current then
                    showManagementConflict("WELCOME", source, function()
                        iRC:SetNewMemberWelcomeEnabled(incoming)
                    end, function() iRC:SetNewMemberWelcomeEnabled(current) end)
                end
            end
        end
    elseif kind == "RULES_ACK" and parts[2] == WIRE_VERSION and iRC:IsGuildMemberName(sender) then
        -- An acknowledgement repeats the checksums for every rules extension.
        -- This confirms that the receiver interpreted the exact same ruleset.
        local connection = iRC:GetConnection()
        local timestampHex, timestampSource = iRC:EnsureConnectionRulesTimestamp(connection)
        local expected = rulesBackupChecksum(rulesBackupFingerprint(iRC:GetConnectionRules(), timestampHex, timestampSource))
        local expectedExtension = rulesBackupChecksum(table.concat({
            iRC:GetConnectionRules().guildFoundTradeExceptions and "1" or "0", timestampHex, tostring(timestampSource or ""),
        }, SEP))
        local expectedMapExtension = rulesBackupChecksum(table.concat({
            iRC:GetConnectionRules().guildMapEnabled and "1" or "0", timestampHex, tostring(timestampSource or ""),
        }, SEP))
        local expectedRaceLockExtension = rulesBackupChecksum(table.concat({
            iRC:GetConnectionRules().raceLock == true and "1" or "0", timestampHex, tostring(timestampSource or ""),
        }, SEP))
        local expectedGuildFoundExtension = rulesBackupChecksum(table.concat({
            iRC:GetConnectionRules().guildFoundOnly and "1" or "0", timestampHex, tostring(timestampSource or ""),
        }, SEP))
        local expectedAnnouncementExtension = rulesBackupChecksum(table.concat({
            iRC:GetConnectionRules().enableGuildLevel60Message and "1" or "0",
            iRC:GetConnectionRules().enableGuildDeathMessage and "1" or "0", timestampHex, tostring(timestampSource or ""),
        }, SEP))
        local expectedRequireIRCExtension = rulesBackupChecksum(table.concat({
            iRC:GetConnectionRules().requireIRC and "1" or "0", timestampHex, tostring(timestampSource or ""),
        }, SEP))
        local expectedAnnouncementSettingsExtension = rulesBackupChecksum(table.concat({
            announcementSettingsWire(iRC:GetConnectionRules()), timestampHex, tostring(timestampSource or ""),
        }, SEP))
        local expectedClassLockExtension = rulesBackupChecksum(table.concat({
            classLockWire(iRC:GetConnectionRules()), timestampHex, tostring(timestampSource or ""),
        }, SEP))
        if tostring(parts[3] or ""):lower() == tostring(timestampHex):lower()
            and tostring(parts[4] or ""):lower() == expected then
            if tostring(parts[5] or ""):lower() == expectedExtension
                and tostring(parts[6] or ""):lower() == expectedMapExtension
                and tostring(parts[7] or ""):lower() == expectedRaceLockExtension
                and tostring(parts[8] or ""):lower() == expectedGuildFoundExtension
                and tostring(parts[9] or ""):lower() == expectedAnnouncementExtension
                and tostring(parts[10] or ""):lower() == expectedRequireIRCExtension
                and (parts[11] == nil or tostring(parts[11] or ""):lower() == expectedAnnouncementSettingsExtension)
                and (parts[12] == nil or tostring(parts[12] or ""):lower() == expectedClassLockExtension) then
                summarizeRulesAck(sender, timestampHex)
            else
                if iRC.Diagnostics then
                    iRC.Diagnostics:Trace("RULES_ACK_REJECT", sender, timestampHex, expected,
                        tostring(parts[4] or ""), "extension mismatch")
                end
                iRC:DebugMsg(iRC:Text("RULES_CHECKSUM_ACK_MISMATCH", sender), 1)
            end
        else
            if iRC.Diagnostics then
                iRC.Diagnostics:Trace("RULES_ACK_REJECT", sender, tostring(parts[3] or ""), timestampHex,
                    expected, tostring(parts[4] or ""), "timestamp or base mismatch")
            end
            iRC:DebugMsg(iRC:Text("RULES_CHECKSUM_ACK_MISMATCH", sender), 1)
        end
    elseif kind == "RULES" and parts[2] == WIRE_VERSION then
        -- Rules reception has four phases: decode the base packet and optional
        -- extensions, validate every checksum, decide timestamp/authority, then
        -- commit atomically and acknowledge the accepted fingerprint.
        iRC:CheckForNewVersion(parts[19])
        local connection = iRC:GetConnection()
        local timestampHex = tostring(parts[14] or "0"):lower()
        local timestampSource = tostring(parts[15] or ""):sub(1, 80)
        local validTimestamp = #timestampHex <= 12 and timestampHex:match("^[0-9a-f]+$") ~= nil
        local incomingTimestamp = validTimestamp and (tonumber(timestampHex, 16) or 0) or -1
        local savedHex = tostring(connection and connection.rulesTimestampHex or "0"):lower()
        local savedTimestamp = savedHex:match("^[0-9a-f]+$") and (tonumber(savedHex, 16) or 0) or 0
        local senderRank = getRulesRank(sender)
        -- Native and explicitly delegated iRC Guild Masters have final rules
        -- authority; the timestamp gate still protects a newer local ruleset.
        local senderIsGuildMaster = rankHasGuildMasterAuthority(senderRank, connection)
        if senderIsGuildMaster then
            timestampSource = sender
            if not validTimestamp or incomingTimestamp > time() + 300 then
                incomingTimestamp = time()
                timestampHex = string.format("%x", incomingTimestamp)
                validTimestamp = true
            end
        end
        local incomingAutomaticRules = parts[28] == "1" and incomingTimestamp == 0
        local requireIRCExtensionAbsent = parts[29] == nil
        local requireIRCFlagPresent = parts[29] == "0" or parts[29] == "1"
        local incomingRequireIRC = requireIRCFlagPresent and parts[29] == "1"
        if not requireIRCFlagPresent and incomingTimestamp == savedTimestamp
            and connection and connection.rules and connection.rules.requireIRC == true then
            -- An older relay omits this extension. Preserve an already-known
            -- value at the same rules timestamp instead of silently clearing it.
            incomingRequireIRC = true
        end
        local announcementSettingsExtensionAbsent = parts[31] == nil
        local announcementSettings = tostring(parts[31] or "")
        local incomingLevelMinimum, incomingProfessionEnabled, incomingProfessionSkill = 60, false, 300
        local levelText, professionFlag, professionText = announcementSettings:match("^(%d+),([01]),(%d+)$")
        local announcementSettingsPresent = levelText ~= nil
        if announcementSettingsPresent then
            incomingLevelMinimum = tonumber(levelText) or 60
            incomingProfessionEnabled = professionFlag == "1"
            incomingProfessionSkill = tonumber(professionText) or 300
        elseif announcementSettingsExtensionAbsent and incomingTimestamp == savedTimestamp
            and connection and connection.rules then
            incomingLevelMinimum = tonumber(connection.rules.guildLevelAnnouncementMinimum) or 60
            incomingProfessionEnabled = connection.rules.enableGuildProfessionMessage == true
            incomingProfessionSkill = tonumber(connection.rules.guildProfessionAnnouncementSkill) or 300
        end
        incomingLevelMinimum = math.max(10, math.min(60, math.floor(incomingLevelMinimum / 10) * 10))
        incomingProfessionSkill = math.max(75, math.min(300, math.floor(incomingProfessionSkill / 75) * 75))
        local classLockExtensionAbsent = parts[33] == nil
        local classLockSettings = tostring(parts[33] or "")
        local incomingClassLock, incomingGuildClass = false, ""
        local classLockFlag, guildClassText = classLockSettings:match("^([01]),([A-Z]*)$")
        local classLockSettingsPresent = classLockFlag ~= nil
        if classLockSettingsPresent then
            incomingClassLock = classLockFlag == "1"
            incomingGuildClass = iRC:NormalizeGuildClass(guildClassText)
        elseif classLockExtensionAbsent and incomingTimestamp == savedTimestamp
            and connection and connection.rules then
            incomingClassLock = connection.rules.classLock == true
            incomingGuildClass = iRC:NormalizeGuildClass(connection.rules.guildClass)
        end
        local timestampSourceValid = timestampSource ~= "" and iRC:IsGuildMasterName(timestampSource)
        if incomingAutomaticRules then
            timestampSourceValid = iRC:NormalizeName(timestampSource) == iRC:NormalizeName(sender)
                and rankHasDelegatedPermission(senderRank, connection, sender)
        end
        local incomingRules = {
            nativeTongueOnly = parts[3] == "1",
            selfFoundOnly = parts[4] == "1",
            level60GuildFound = parts[5] == "1",
            allowLevel60WithoutSelfFound = parts[6] == "1",
            sameRaceGroupsOnly = parts[7] == "1",
            allowLevel60MixedRaceGroups = parts[8] == "1",
            guildRace = iRC:NormalizeGuildRace(parts[9]),
            sameRaceMinimumLevel = math.max(1, math.min(60, math.floor(tonumber(parts[10]) or 1))),
            guildGroupsOnly = parts[11] == "1",
            guildGroupsMinimumLevel = math.max(1, math.min(60, math.floor(tonumber(parts[12]) or 1))),
            guildFoundTradeExceptions = parts[17] == "1",
            guildMapEnabled = parts[20] == "1",
            raceLock = parts[22] == "1",
            classLock = incomingClassLock,
            guildClass = incomingGuildClass,
            guildFoundOnly = parts[24] == "1",
            enableGuildLevel60Message = tostring(parts[26] or ""):sub(1, 1) == "1",
            guildLevelAnnouncementMinimum = incomingLevelMinimum,
            enableGuildProfessionMessage = incomingProfessionEnabled,
            guildProfessionAnnouncementSkill = incomingProfessionSkill,
            enableGuildDeathMessage = tostring(parts[26] or ""):sub(2, 2) == "1",
            requireIRC = incomingRequireIRC,
        }
        if not iRC:IsOfficialHardcoreRealm() then incomingRules.enableGuildDeathMessage = false end
        if not incomingRules.raceLock then
            incomingRules.nativeTongueOnly = false
            incomingRules.sameRaceGroupsOnly = false
            incomingRules.allowLevel60MixedRaceGroups = false
        end
        local incomingBackup = rulesBackupFingerprint(incomingRules, timestampHex, timestampSource)
        local progressionIsExclusive = not (incomingRules.level60GuildFound and incomingRules.allowLevel60WithoutSelfFound)
            and not (incomingRules.guildFoundOnly and (incomingRules.selfFoundOnly or incomingRules.level60GuildFound))
            and (incomingRules.selfFoundOnly or not incomingRules.allowLevel60WithoutSelfFound)
        local incomingChecksum = tostring(parts[16] or ""):lower()
        local checksumValid = incomingChecksum == rulesBackupChecksum(incomingBackup)
        local exceptionFlagPresent = parts[17] == "0" or parts[17] == "1"
        local exceptionChecksum = tostring(parts[18] or ""):lower()
        local exceptionChecksumValid = exceptionFlagPresent and exceptionChecksum == rulesBackupChecksum(table.concat({
            incomingRules.guildFoundTradeExceptions and "1" or "0", timestampHex, timestampSource,
        }, SEP))
        local mapFlagPresent = parts[20] == "0" or parts[20] == "1"
        local mapChecksum = tostring(parts[21] or ""):lower()
        local mapChecksumValid = mapFlagPresent and mapChecksum == rulesBackupChecksum(table.concat({
            incomingRules.guildMapEnabled and "1" or "0", timestampHex, timestampSource,
        }, SEP))
        local raceLockFlagPresent = parts[22] == "0" or parts[22] == "1"
        local raceLockChecksum = tostring(parts[23] or ""):lower()
        local raceLockChecksumValid = raceLockFlagPresent and raceLockChecksum == rulesBackupChecksum(table.concat({
            incomingRules.raceLock and "1" or "0", timestampHex, timestampSource,
        }, SEP))
        local guildFoundFlagPresent = parts[24] == "0" or parts[24] == "1"
        local guildFoundChecksum = tostring(parts[25] or ""):lower()
        local guildFoundChecksumValid = guildFoundFlagPresent and guildFoundChecksum == rulesBackupChecksum(table.concat({
            incomingRules.guildFoundOnly and "1" or "0", timestampHex, timestampSource,
        }, SEP))
        local announcementFlags = tostring(parts[26] or "")
        local announcementFlagsPresent = announcementFlags:match("^[01][01]$") ~= nil
        local announcementChecksum = tostring(parts[27] or ""):lower()
        local announcementChecksumValid = announcementFlagsPresent
            and announcementChecksum == rulesBackupChecksum(table.concat({
            incomingRules.enableGuildLevel60Message and "1" or "0",
            incomingRules.enableGuildDeathMessage and "1" or "0", timestampHex, timestampSource,
        }, SEP))
        -- Appended extensions are optional so released clients remain compatible.
        -- When present, their checksum must validate before the ruleset is accepted.
        local requireIRCChecksum = tostring(parts[30] or ""):lower()
        local requireIRCChecksumValid = requireIRCExtensionAbsent
            or requireIRCFlagPresent and requireIRCChecksum == rulesBackupChecksum(table.concat({
                incomingRules.requireIRC and "1" or "0", timestampHex, timestampSource,
            }, SEP))
        local normalizedAnnouncementSettings = announcementSettingsWire(incomingRules)
        local announcementSettingsChecksum = tostring(parts[32] or ""):lower()
        local announcementSettingsChecksumValid = announcementSettingsExtensionAbsent
            or announcementSettingsPresent and announcementSettings == normalizedAnnouncementSettings
            and announcementSettingsChecksum == rulesBackupChecksum(table.concat({
                normalizedAnnouncementSettings, timestampHex, timestampSource,
            }, SEP))
        local normalizedClassLockSettings = classLockWire(incomingRules)
        local classLockChecksum = tostring(parts[34] or ""):lower()
        local classLockChecksumValid = classLockExtensionAbsent
            or classLockSettingsPresent and classLockSettings == normalizedClassLockSettings
            and (not incomingRules.classLock or incomingRules.guildClass ~= "")
            and classLockChecksum == rulesBackupChecksum(table.concat({
                normalizedClassLockSettings, timestampHex, timestampSource,
            }, SEP))
        local rulesSchemaSupported = exceptionFlagPresent and mapFlagPresent and raceLockFlagPresent
            and guildFoundFlagPresent and announcementFlagsPresent
            and exceptionChecksumValid and mapChecksumValid and raceLockChecksumValid
            and guildFoundChecksumValid and announcementChecksumValid and requireIRCChecksumValid
            and announcementSettingsChecksumValid and classLockChecksumValid
        -- A local GM edit advances rulesTimestampHex before any received
        -- backup exists for that new timestamp. Never compare a newer stamp
        -- against a backup that still describes the previous ruleset.
        local sameStampReference = connection and connection.receivedRulesBackup
        local staleBackup = sameStampReference and split(sameStampReference)[12] ~= savedHex
        if staleBackup then
            sameStampReference = rulesBackupFingerprint(connection.rules, savedHex, connection.rulesTimestampSource)
        end
        -- A locally configured or previously relayed ruleset always wins over
        -- bootstrap. Even if stale state retains the bootstrap flag, it must
        -- not grant an incoming packet the bootstrap replacement exception.
        local bootstrapRules = connection and connection.rulesBootstrap == true
            and connection.rulesLocallyConfigured ~= true
            and connection.rulesEstablished ~= true
            and savedTimestamp == 0
            and type(connection.receivedRulesBackup) ~= "string"
        local automaticLocalRules = connection and connection.rulesAutomaticallyEstablished == true
            and savedTimestamp == 0
        local replaceableRules = bootstrapRules or automaticLocalRules
        local sameStampMatches = replaceableRules or incomingTimestamp ~= savedTimestamp or not connection
            or connection.receivedRulesBackupVersion ~= 1 or not connection.receivedRulesBackup
            or sameStampReference == incomingBackup
        local sameStampRequireIRCMatches = replaceableRules or incomingTimestamp ~= savedTimestamp or not connection
            or connection.receivedRulesRequireIRC == nil
            or connection.receivedRulesRequireIRC == incomingRequireIRC
        local sameStampAnnouncementSettingsMatches = replaceableRules or incomingTimestamp ~= savedTimestamp or not connection
            or connection.receivedRulesAnnouncementSettings == nil
            or connection.receivedRulesAnnouncementSettings == normalizedAnnouncementSettings
        local sameStampClassLockMatches = replaceableRules or incomingTimestamp ~= savedTimestamp or not connection
            or connection.receivedRulesClassLock == nil
            or connection.receivedRulesClassLock == normalizedClassLockSettings
        local senderIsAuthority = senderIsGuildMaster
            or incomingAutomaticRules and rankHasDelegatedPermission(senderRank, connection, sender)
        local timestampAccepted = validTimestamp and (incomingAutomaticRules and replaceableRules
            or replaceableRules and incomingTimestamp > 0
            or not replaceableRules and incomingTimestamp >= savedTimestamp)
        local contentAccepted = checksumValid and exceptionChecksumValid and mapChecksumValid
            and raceLockChecksumValid and guildFoundChecksumValid and announcementChecksumValid
            and requireIRCChecksumValid and announcementSettingsChecksumValid and sameStampMatches
            and classLockChecksumValid and sameStampRequireIRCMatches and sameStampAnnouncementSettingsMatches
            and sameStampClassLockMatches
        local acceptRules = rulesSchemaSupported and contentAccepted and progressionIsExclusive and timestampAccepted
            and validTimestamp and incomingTimestamp <= time() + 300 and timestampSourceValid
            and (senderIsGuildMaster or senderIsAuthority)
            and (not incomingAutomaticRules or replaceableRules)
            and not (incomingRules.raceLock and incomingRules.classLock)
        if connection and acceptRules then
            for key, value in pairs(incomingRules) do connection.rules[key] = value end
            if iRC.InvalidateGuildMemberRows then iRC:InvalidateGuildMemberRows() end
            connection.rulesTimestampHex = timestampHex
            connection.rulesTimestampSource = timestampSource
            connection.rulesRelayedBy = sender
            connection.rulesReceivedAt = time()
            connection.rulesBootstrap = nil
            connection.rulesAutomaticallyEstablished = incomingAutomaticRules and true or nil
            connection.rulesEstablished = true
            connection.receivedRulesBackup = incomingBackup
            connection.receivedRulesBackupVersion = 1
            connection.receivedRulesRequireIRC = incomingRules.requireIRC == true
            connection.receivedRulesAnnouncementSettings = normalizedAnnouncementSettings
            connection.receivedRulesClassLock = normalizedClassLockSettings
            connection.receivedRulesChecksum = rulesBackupChecksum(incomingBackup)
            if iRC.Diagnostics then
                iRC.Diagnostics:Trace("RULES_ACCEPT", sender, timestampHex, connection.receivedRulesChecksum,
                    senderIsGuildMaster and "guild master" or "relay")
            end
            if incomingRules.level60GuildFound or incomingRules.guildFoundOnly then iRC:MarkGuildFoundRequired(connection) end
            if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
            if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
            if iRC.Enforcement then iRC.Enforcement:Refresh() end
            if iRC.GuildMap then
                if iRC.GuildMap.UpdateToggle then iRC.GuildMap.UpdateToggle() end
                iRC.GuildMap:UpdatePins()
                if incomingRules.guildMapEnabled then iRC.GuildMap:SchedulePosition(5) end
            end
            iRC:DebugMsg(iRC:Text("RULES_RECEIVED", sender), 3)
            local receivedExtensionChecksum = rulesBackupChecksum(table.concat({
                incomingRules.guildFoundTradeExceptions and "1" or "0", timestampHex, timestampSource,
            }, SEP))
            local receivedMapChecksum = rulesBackupChecksum(table.concat({
                incomingRules.guildMapEnabled and "1" or "0", timestampHex, timestampSource,
            }, SEP))
            local receivedRaceLockChecksum = rulesBackupChecksum(table.concat({
                incomingRules.raceLock and "1" or "0", timestampHex, timestampSource,
            }, SEP))
            local receivedGuildFoundChecksum = rulesBackupChecksum(table.concat({
                incomingRules.guildFoundOnly and "1" or "0", timestampHex, timestampSource,
            }, SEP))
            local receivedAnnouncementChecksum = rulesBackupChecksum(table.concat({
                incomingRules.enableGuildLevel60Message and "1" or "0",
                incomingRules.enableGuildDeathMessage and "1" or "0", timestampHex, timestampSource,
            }, SEP))
            local receivedRequireIRCChecksum = rulesBackupChecksum(table.concat({
                incomingRules.requireIRC and "1" or "0", timestampHex, timestampSource,
            }, SEP))
            local receivedAnnouncementSettingsChecksum = rulesBackupChecksum(table.concat({
                normalizedAnnouncementSettings, timestampHex, timestampSource,
            }, SEP))
            local receivedClassLockChecksum = rulesBackupChecksum(table.concat({
                normalizedClassLockSettings, timestampHex, timestampSource,
            }, SEP))
            send(iRC.Prefix, table.concat({ "RULES_ACK", WIRE_VERSION, timestampHex,
                connection.receivedRulesChecksum, receivedExtensionChecksum, receivedMapChecksum, receivedRaceLockChecksum,
                receivedGuildFoundChecksum, receivedAnnouncementChecksum, receivedRequireIRCChecksum,
                receivedAnnouncementSettingsChecksum, receivedClassLockChecksum }, SEP), "WHISPER", sender)
        elseif connection and senderRank ~= nil then
            if iRC.Diagnostics then
                local rejectReason = not rulesSchemaSupported and "unsupported schema"
                    or not timestampAccepted and "older timestamp"
                    or not senderIsAuthority and "lower authority"
                    or not progressionIsExclusive and "invalid progression combination"
                    or not timestampSourceValid and "invalid timestamp source"
                    or not contentAccepted and "checksum or same-timestamp content mismatch"
                    or "validation failed"
                iRC.Diagnostics:Trace("RULES_REJECT", sender, timestampHex,
                    rulesBackupChecksum(incomingBackup), rejectReason)
            end
            if senderIsAuthority and not senderIsGuildMaster and (not checksumValid or not sameStampMatches) then
                local localBackup = sameStampReference or rulesBackupFingerprint(
                    connection.rules, savedHex, connection.rulesTimestampSource)
                local reasons = { "local " .. rulesBackupChecksum(localBackup)
                    .. " / received " .. rulesBackupChecksum(incomingBackup) }
                if not checksumValid then
                    reasons[#reasons + 1] = "base checksum received " .. (incomingChecksum ~= "" and incomingChecksum or "(missing)")
                        .. ", expected " .. rulesBackupChecksum(incomingBackup)
                end
                if not sameStampMatches then
                    local savedFields, incomingFields = split(sameStampReference), split(incomingBackup)
                    local fieldNames = {
                        "native language", "Self-Found", "level-60 Guild Found", "level-60 exception",
                        "same-race groups", "mixed-race level 60", "guild race", "same-race minimum level",
                        "guild-only groups", "guild-group minimum level", "reserved field", "timestamp", "creator",
                    }
                    for index, fieldName in ipairs(fieldNames) do
                        if savedFields[index] ~= incomingFields[index] then
                            reasons[#reasons + 1] = "same timestamp, " .. fieldName .. (staleBackup and " local " or " saved ")
                                .. tostring(savedFields[index]) .. " / received " .. tostring(incomingFields[index])
                            break
                        end
                    end
                    if #reasons == 0 then reasons[#reasons + 1] = "saved rules fingerprint differs" end
                end
                iRC:DebugMsg(iRC:Text("RULES_CHECKSUM_MISMATCH", sender, timestampHex, table.concat(reasons, "; ")), 1)
            end
            if not senderIsAuthority then iRC:DebugMsg(iRC:Text("RULES_IGNORED_LOWER_AUTHORITY", sender), 3) end
        end
    end
end

-- Login, guild-change, and periodic synchronization -------------------------

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_GUILD_UPDATE")
frame:RegisterEvent("CHAT_MSG_ADDON")
local startupSyncScheduled = false
local routineManagementRelayUntil = 0
local routineManagementRelayGuildKey
local function scheduleRoutineManagementRelays()
    -- Management families are staggered five seconds apart. This keeps a login
    -- or guild update from creating one large burst on the addon-message queue.
    local guildKey = iRC:GetGuildKey()
    if not guildKey or (guildKey == routineManagementRelayGuildKey and GetTime() < routineManagementRelayUntil) then return end
    routineManagementRelayGuildKey = guildKey
    routineManagementRelayUntil = GetTime() + 18
    local sends = {
        function() if iRC:GetGuildKey() == guildKey then iRC:SendGuildManagementSettings() end end,
        function() if iRC:GetGuildKey() == guildKey then iRC:SendGuildFoundTradeExceptions() end end,
        function() if iRC:GetGuildKey() == guildKey then iRC:SendGuildHomepageDescription() end end,
        function() if iRC:GetGuildKey() == guildKey then iRC:SendGuildContacts() end end,
        function() if iRC:GetGuildKey() == guildKey then iRC:SendGuildHomepageTag() end end,
        function() if iRC:GetGuildKey() == guildKey then iRC:SendGuildHomepageClassBreakdown() end end,
    }
    for index, sendUpdate in ipairs(sends) do
        C_Timer.After((index - 1) * 5 + math.random() * 2, sendUpdate)
    end
end
local function scheduleStartupSync()
    -- Startup waits for the shared traffic delay and retries briefly while the
    -- Blizzard guild APIs finish populating after login or reload.
    if startupSyncScheduled then return end
    startupSyncScheduled = true
    C_Timer.After(iRC:GetStartupTrafficDelay(), function()
        local function sendStartupSync(attempt)
            if not iRC:IsInGuildConnection() then
                if attempt < 4 then C_Timer.After(3, function() sendStartupSync(attempt + 1) end) end
                return
            end
            iRC:SendGuildActivation()
            iRC:RequestGuildActivation()
            scheduleHello(nil, 5)
            if iRC:HasGuildPermission("presence") then
                iRC:RequestGuildPresence(true, true)
            else
                iRC:RequestGuildPresence(false, true)
            end
            iRC:RequestConnectionRules()
            scheduleRoutineManagementRelays()
        end
        sendStartupSync(1)
    end)
end
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        registerPrefix(iRC.Prefix)
        ignoreGuildUpdatesUntil = GetTime() + 8
        scheduleStartupSync()
        if C_Timer and C_Timer.NewTicker then
            C_Timer.NewTicker(60, function()
                iRC:SendGuildActivation()
                iRC:RequestGuildActivation()
                scheduleHello(nil, 15)
            end)
            C_Timer.NewTicker(120, function()
                iRC:SendConnectionRules()
            end)
            C_Timer.NewTicker(300, function()
                scheduleRoutineManagementRelays()
            end)
            C_Timer.NewTicker(60, function()
                iRC:PollGuildPresence()
            end)
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        local _, isReloading = ...
        if isReloading then scheduleStartupSync() end
    elseif event == "PLAYER_GUILD_UPDATE" then
        local unit = ...
        if unit ~= "player" then return end
        if iRC.InvalidateConnectionCache then iRC:InvalidateConnectionCache() end
        -- Re-evaluate visible navigation and embedded management panels as soon
        -- as the player joins or leaves a guild. RefreshIfShown is delayed, so
        -- Blizzard has time to publish the new guild state first.
        if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
        if iRC.RefreshOptionsIfShown then iRC:RefreshOptionsIfShown() end
        -- PLAYER_LOGIN cannot bootstrap a player who was guildless at login.
        -- Schedule the same guarded first-guild activation when they join later.
        if iRC.ScheduleNewGuildActivation then iRC:ScheduleNewGuildActivation(3) end
        if guildUpdatePending or GetTime() < ignoreGuildUpdatesUntil then return end
        guildUpdatePending = true
        C_Timer.After(1, function()
            guildUpdatePending = false
            iRC:SendGuildActivation()
            iRC:RequestGuildActivation()
            scheduleHello(nil, 5)
            if iRC:HasGuildPermission("presence") then iRC:PollGuildPresence() else iRC:RequestGuildPresence() end
            iRC:SendConnectionRules()
            scheduleRoutineManagementRelays()
        end)
    elseif event == "CHAT_MSG_ADDON" then
        local prefix, message, distribution, sender = ...
        if iRC:HasSecretValues(prefix, message, distribution, sender) then return end
        -- Guild-map positions have their own lean receiver. Do not enqueue and
        -- parse them a second time through the connection protocol dispatcher.
        if prefix == iRC.Prefix and type(message) == "string" and message:match("^MAP_POS\t") then return end
        if prefix == iRC.Prefix
            and not iRC:AcceptIncomingAddonTraffic(prefix, message, distribution, sender, "connection") then return end
        if prefix == iRC.Prefix and iRC:QueuePerformanceIncoming(message, function()
            handleMessage(prefix, message, distribution, sender)
        end) then return end
        handleMessage(prefix, message, distribution, sender)
    end
end)
