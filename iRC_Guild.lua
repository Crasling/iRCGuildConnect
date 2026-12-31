local _, private = ...
local iRC = private and private.iRC
if not iRC then return end

-- Guild roster cache and verification state
--
-- The Blizzard roster is normalized once, then reused by management pages,
-- presence enforcement, race/class summaries, and member cards. Targeted
-- invalidation keeps large guilds from rebuilding every row on each refresh.

local AllianceRaces = { HUMAN = true, DWARF = true, NIGHTELF = true, GNOME = true, DRAENEI = true }
local HordeRaces = { ORC = true, SCOURGE = true, TAUREN = true, TROLL = true, BLOODELF = true }
local IRC_PRESENCE_TIMEOUT = 90
local reportedPresenceMismatches = {}
local pendingPresenceChecks = {}
local presenceConnection, reviewTicket, reviewAt, selectedOfficer
local PROBE_INTERVAL, PROBE_ATTEMPTS, CONFIRMATION_WINDOW, LOGIN_GRACE = 15, 3, 45, 60
local sessionStartedAt = time()
local guildRosterSnapshot, guildRosterSnapshotValid, guildRosterSnapshotKey = {}, false, nil
local nativeGuildRanks, nativeGuildRanksValid = {}, false
local confirmedRankChanges = {}
local CONFIRMED_RANK_OVERRIDE_LIFETIME = 15
local memberRows, memberRowsConnection, memberRowsIndex, memberRowsRoster, memberRowsExpiries
local memberRowsDirty = {}
local memberRowsRevision = 0
local rosterUpdateTicket
local lastVisibleRosterRefreshAt = 0

-- Cached display-row invalidation ------------------------------------------

local function bumpMemberRowsRevision()
    memberRowsRevision = memberRowsRevision + 1
end

function iRC:GetGuildRosterRevision()
    return memberRowsRevision
end

function iRC:InvalidateGuildMemberRows()
    memberRows, memberRowsConnection, memberRowsIndex, memberRowsRoster, memberRowsExpiries = nil, nil, nil, nil, nil
    memberRowsDirty = {}
    bumpMemberRowsRevision()
end

function iRC:InvalidateGuildMemberRow(name)
    if memberRows and name then
        local key = self:NormalizeName(name)
        if not memberRowsDirty[key] then
            memberRowsDirty[key] = true
            bumpMemberRowsRevision()
        end
    end
end

-- Presence enforcement scheduling -----------------------------------------

function iRC:ResetPresenceNotificationChecks()
    reportedPresenceMismatches, pendingPresenceChecks = {}, {}
    presenceConnection, reviewTicket, reviewAt, selectedOfficer = nil, nil, nil, nil
end

local function queuePresenceReview(delay)
    if not C_Timer or not C_Timer.After then return end
    local at = time() + math.max(1, delay)
    if reviewAt and reviewAt <= at then return end
    local ticket = {}
    reviewTicket, reviewAt = ticket, at
    C_Timer.After(math.max(1, delay), function()
        if reviewTicket ~= ticket then return end
        reviewTicket, reviewAt = nil, nil
        iRC:CheckPresenceMismatches()
    end)
end

local function memberKey(name, guid)
    if guid and guid ~= "" then return "guid:" .. guid end
    return "name:" .. iRC:NormalizeName(name)
end

-- Blizzard roster snapshots ------------------------------------------------

function iRC:InvalidateGuildRosterSnapshot()
    guildRosterSnapshotValid = false
    nativeGuildRanksValid = false
end

function iRC:GetCachedNativeGuildRank(wanted)
    if nativeGuildRanksValid and guildRosterSnapshotKey == self:GetGuildKey() then
        return nativeGuildRanks[wanted], true
    end
    return nil, false
end

local ROSTER_MEMBER_FIELDS = {
    "rankName", "rankIndex", "level", "className", "classFile", "online",
    "guid", "publicNote", "officerNote", "lastOnlineDays",
    "race", "rosterProfession1ID", "rosterProfession2ID",
}

local function sameRosterMember(left, right)
    if not left or not right or iRC:NormalizeName(left.name) ~= iRC:NormalizeName(right.name) then return false end
    for _, field in ipairs(ROSTER_MEMBER_FIELDS) do
        if left[field] ~= right[field] then return false end
    end
    return true
end

local function reconcileMemberRowsWithSnapshot(previous, current)
    local membershipChanged = #previous ~= #current
    local zonesChanged = false
    local previousByName = {}
    for _, member in ipairs(previous) do previousByName[iRC:NormalizeName(member.name)] = member end
    local refreshedRoster, changedKeys = {}, {}
    for _, member in ipairs(current) do
        local key = iRC:NormalizeName(member.name)
        local oldMember = previousByName[key]
        if not oldMember then
            membershipChanged = true
        elseif not sameRosterMember(oldMember, member) then
            changedKeys[#changedKeys + 1] = key
        elseif oldMember.zone ~= member.zone then
            zonesChanged = true
            local index = memberRowsIndex and memberRowsIndex[key]
            if index then memberRows[index].zone = member.zone end
        end
        refreshedRoster[key] = member
    end
    if membershipChanged then
        iRC:InvalidateGuildMemberRows()
        return true
    end
    if memberRows and memberRowsRoster then
        for _, key in ipairs(changedKeys) do memberRowsDirty[key] = true end
    end
    if #changedKeys > 0 then bumpMemberRowsRevision() end
    memberRowsRoster = refreshedRoster
    return #changedKeys > 0, zonesChanged
end

local function getRankName(rankIndex)
    if GetNumGuildMembers and GetGuildRosterInfo then
        for index = 1, GetNumGuildMembers(true) do
            local _, rankName, memberRankIndex = GetGuildRosterInfo(index)
            if memberRankIndex == rankIndex and rankName and rankName ~= "" then return rankName end
        end
    end
    if GuildControlGetRankName then
        local ok, rankName = pcall(GuildControlGetRankName, rankIndex + 1)
        if ok and rankName and rankName ~= "" then return rankName end
    end
    return "Rank " .. tostring(rankIndex)
end

function iRC:RecordConfirmedGuildRankChange(name, rankIndex)
    rankIndex = tonumber(rankIndex)
    if not name or not rankIndex then return false end
    rankIndex = math.max(0, math.floor(rankIndex))
    confirmedRankChanges[self:NormalizeName(name)] = {
        guildKey = self:GetGuildKey(),
        rankIndex = rankIndex,
        rankName = getRankName(rankIndex),
        confirmedAt = GetTime and GetTime() or 0,
    }
    self:InvalidateGuildRosterSnapshot()
    return true
end

local function pruneDepartedMemberData(self, snapshot)
    local connection = self:GetConnection()
    if not connection or #snapshot < 1 then return end

    local currentNames, currentIds, currentGuids = {}, {}, {}
    for _, member in ipairs(snapshot) do
        local key = self:NormalizeName(member.name)
        currentNames[key] = true
        if not self:IsSecretValue(member.guid) and type(member.guid) == "string" and member.guid ~= "" then
            currentGuids[key] = member.guid
        end
        currentIds[memberKey(member.name, member.guid)] = true
    end
    if self.RaceLockedSync and self.RaceLockedSync.ReconcileMailHistory then
        self.RaceLockedSync:ReconcileMailHistory(connection, currentNames, currentGuids)
    end

    for _, field in ipairs({ "members", "guildFoundRoster", "professionMembers", "attentionSince", "memberPermissions" }) do
        local records = connection[field]
        if type(records) == "table" then
            for key in pairs(records) do
                if not currentNames[key] then records[key] = nil end
            end
        end
    end
    for _, field in ipairs({ "newMemberChecks", "newMemberWelcomeNotices" }) do
        local records = connection[field]
        if type(records) == "table" then
            for key in pairs(records) do
                if not currentIds[key] then records[key] = nil end
            end
        end
    end
end

function iRC:GetGuildRosterSnapshot()
    local guildKey = self:GetGuildKey()
    if guildRosterSnapshotValid and guildKey == guildRosterSnapshotKey then return guildRosterSnapshot, false end
    guildRosterSnapshotValid, nativeGuildRanksValid = false, false
    local previousSnapshot = guildKey == guildRosterSnapshotKey and guildRosterSnapshot or {}
    local snapshot, rankSnapshot = {}, {}
    local nativeMembers = self.RosterRaces and self.RosterRaces:GetNativeMembers(self:GetConnection())
    local count = GetNumGuildMembers and GetGuildRosterInfo and GetNumGuildMembers(true) or 0
    for index = 1, count do
        local name, rankName, rankIndex, level, className, zone, publicNote, officerNote, online, _, classFile,
            _, _, _, _, _, guid = GetGuildRosterInfo(index)
        if name then
            local nameKey = self:NormalizeName(name)
            -- Authorization uses only raw server ranks. Confirmed rank
            -- previews used by the roster UI must never grant permissions.
            if nameKey ~= "" and not self:IsSecretValue(rankIndex) and type(rankIndex) == "number" and rankIndex >= 0 then
                rankSnapshot[nameKey] = rankIndex
            end
            local native = nativeMembers and not self:IsSecretValue(guid) and nativeMembers.byGuid[guid]
            if not native and nativeMembers and not self:IsSecretValue(guid)
                and (guid == nil or guid == "") then native = nativeMembers.byName[nameKey] end
            if native then
                guid = native.guid
                className, classFile = native.className or className, native.classFile or classFile
            end
            local confirmedRank = confirmedRankChanges[nameKey]
            if confirmedRank then
                local confirmedAge = (GetTime and GetTime() or 0) - (tonumber(confirmedRank.confirmedAt) or 0)
                if confirmedRank.guildKey ~= self:GetGuildKey()
                    or rankIndex == confirmedRank.rankIndex
                    or confirmedAge >= CONFIRMED_RANK_OVERRIDE_LIFETIME then
                    confirmedRankChanges[nameKey] = nil
                else
                    -- WoW has already confirmed this exact command. Forever
                    -- can briefly return the old roster rank. Keep the confirmed
                    -- value during that short propagation window, then trust the
                    -- native roster again so later changes by another officer are
                    -- never hidden behind a permanent local override.
                    rankIndex, rankName = confirmedRank.rankIndex, confirmedRank.rankName
                end
            end
            local lastOnlineDays
            if not online and GetGuildRosterLastOnline then
                local years, months, days, hours = GetGuildRosterLastOnline(index)
                if years ~= nil then
                    lastOnlineDays = (tonumber(years) or 0) * 365 + (tonumber(months) or 0) * 30
                        + (tonumber(days) or 0) + (tonumber(hours) or 0) / 24
                end
            end
            snapshot[#snapshot + 1] = {
                name = name,
                rankName = rankName,
                rankIndex = rankIndex,
                level = level,
                className = className,
                classFile = classFile,
                race = native and native.race,
                rosterProfession1ID = native and native.profession1ID,
                rosterProfession2ID = native and native.profession2ID,
                online = online and true or false,
                zone = online and not self:IsSecretValue(zone) and type(zone) == "string" and zone ~= "" and zone or nil,
                guid = guid,
                publicNote = publicNote,
                officerNote = officerNote,
                lastOnlineDays = lastOnlineDays,
            }
        end
    end
    local inGuildConnection = self:IsInGuildConnection()
    local snapshotChanged, zonesChanged = false, false
    if #snapshot > 0 and #snapshot == count then
        pruneDepartedMemberData(self, snapshot)
        snapshotChanged, zonesChanged = reconcileMemberRowsWithSnapshot(previousSnapshot, snapshot)
    elseif not inGuildConnection then
        snapshotChanged = #previousSnapshot > 0
        self:InvalidateGuildMemberRows()
    else
        -- Forever can briefly return an empty roster while loading. Retain the
        -- last usable snapshot and retry instead of invalidating every derived
        -- row and making an open 1,000-member page flicker.
        return previousSnapshot, false
    end
    guildRosterSnapshot = snapshot
    guildRosterSnapshotKey = guildKey
    -- An empty result during initial guild loading is not authoritative; keep
    -- retrying until WoW supplies the roster or confirms that we have no guild.
    guildRosterSnapshotValid = #snapshot > 0 or not inGuildConnection
    nativeGuildRanks, nativeGuildRanksValid = rankSnapshot, guildRosterSnapshotValid
    if self.RosterRaces then self.RosterRaces:Reconcile(self:GetConnection(), snapshot) end
    return guildRosterSnapshot, snapshotChanged, zonesChanged
end

function iRC:IsGuildRosterReady()
    local roster = self:GetGuildRosterSnapshot()
    return guildRosterSnapshotValid and #roster > 0
end

-- Member verification and warning election --------------------------------

function iRC:GetMemberAttentionSince(name, verification, connection)
    if connection == nil then connection = self:GetConnection() end
    if not connection or connection.active ~= true then return nil end
    connection.attentionSince = connection.attentionSince or {}
    local key = self:NormalizeName(name)
    local state = verification and verification.state
    if state == "missing" or state == "stale" then
        local record = connection.attentionSince[key]
        if not record then
            record = { since = time(), state = state }
            connection.attentionSince[key] = record
        else
            record.state = state
        end
        return record.since
    end
    connection.attentionSince[key] = nil
    return nil
end

function iRC:FindConnectionProfile(name)
    local connection = self:GetConnection()
    return connection and connection.members[self:NormalizeName(name)] or nil
end

function iRC:RefreshGuildRoster()
    if GetTime then lastVisibleRosterRefreshAt = GetTime() end
    if SetGuildRosterShowOffline then SetGuildRosterShowOffline(true) end
    if C_GuildInfo and type(C_GuildInfo.GuildRoster) == "function" then
        C_GuildInfo.GuildRoster()
    elseif GuildRoster then
        GuildRoster()
    end
end

function iRC:GetMemberVerification(name, online, profile, context)
    if not online then return { state = "offline", label = "Offline" } end
    local connection
    if context then connection = context.connection else connection = self:GetConnection() end
    if not connection or connection.active ~= true then return { state = "inactive", label = self:Text("GUILD_VERIFICATION_INACTIVE") } end
    local key = self:NormalizeName(name)
    if key == (context and context.selfKey or self:NormalizeName(self:GetPlayerName())) then
        return { state = "verified", label = "This client" }
    end
    local sessionStartedAt = self.ConnectionSessionStartedAt or 0
    if profile and profile.lastSeen and profile.lastSeen >= sessionStartedAt then
        local profileAge = time() - profile.lastSeen
        if profileAge <= IRC_PRESENCE_TIMEOUT then
            return { state = "verified", label = "Verified " .. math.max(0, math.floor(profileAge)) .. "s ago" }
        end
    end
    if not self:IsAddonResponseRequired(connection) then
        return { state = "optional", label = self:Text("VERIFICATION_RESPONSE_OPTIONAL") }
    end
    if not profile or not profile.lastSeen then
        return { state = "missing", label = "Addon not detected" }
    end
    if profile.lastSeen < sessionStartedAt then
        return { state = "missing", label = "No live iRC response" }
    end
    local age = time() - profile.lastSeen
    return { state = "stale", label = "iRC response expired " .. math.max(0, math.floor(age)) .. "s ago" }
end

function iRC:IsPresenceNotificationLeader()
    local connection = self:GetConnection()
    if not connection or connection.active ~= true or connection.rulesBootstrap == true then return false end
    -- Officer notifications use native ranks, including when a roster row is
    -- displaying a recently confirmed rank change.
    local ownRankIndex = self:GetPlayerGuildRankIndex()
    local ownName = self:NormalizeName(self:GetPlayerName())
    local roster = self:GetGuildRosterSnapshot()
    -- Use the same verified guild permissions as every other officer action.
    local function canNotify(name, rankIndex)
        if type(rankIndex) ~= "number" or self:IsSecretValue(rankIndex) or rankIndex < 0 then return false end
        return self:GuildRankHasPermission(rankIndex, "presence", connection)
            or self:GetGuildMemberPermission(name, "presence", connection)
    end
    if not canNotify(self:GetPlayerName(), ownRankIndex) then return false end
    local candidate = { name = self:GetPlayerName(), rankIndex = ownRankIndex }
    local now, sessionStartedAt = time(), self.ConnectionSessionStartedAt or 0
    for _, member in ipairs(roster) do
        local name, online = member.name, member.online
        if name and online and self:NormalizeName(name) ~= ownName then
            local rankIndex = self:GetGuildMemberRankIndex(name)
            local profile = connection.members[self:NormalizeName(name)]
            local lastSeen = profile and tonumber(profile.lastSeen)
            -- Only direct, current-session iRC profiles can participate in
            -- notification leadership.
            if lastSeen and lastSeen >= sessionStartedAt and lastSeen <= now and now - lastSeen <= IRC_PRESENCE_TIMEOUT then
                if canNotify(name, rankIndex)
                    and (rankIndex < candidate.rankIndex or (rankIndex == candidate.rankIndex and self:NormalizeName(name) < self:NormalizeName(candidate.name))) then
                    candidate = { name = name, rankIndex = rankIndex }
                end
            end
        end
    end
    return self:NormalizeName(candidate.name) == ownName, candidate.name
end

local function announcePresenceMismatch(member, verification, escalated)
    if not iRC:IsAddonResponseRequired() then return true, true end
    -- Re-elect immediately before publishing, not just when the probes began.
    if not iRC:IsPresenceNotificationLeader() or not SendChatMessage then return false end
    -- The roster row passed into this function is a snapshot. An addon reply
    -- can arrive after that row was built but before the delayed warning runs,
    -- so always consult the live caches again at the final send boundary.
    local liveProfile = iRC:FindConnectionProfile(member.name)
    local liveVerification = iRC:GetMemberVerification(member.name, true, liveProfile)
    if iRC:IsLiveAddonState(liveVerification.state) then
        local key = iRC:NormalizeName(member.name)
        reportedPresenceMismatches[key], pendingPresenceChecks[key] = nil, nil
        iRC:DebugMsg(iRC:Text("PRESENCE_RECOVERED", iRC:FormatPlayerName(member.name)), 3)
        return true, true
    end
    verification = liveVerification
    local reason = verification.label or iRC:Text("PRESENCE_NO_LIVE_RESPONSE")
    local displayName = iRC:FormatPlayerName(member.name)
    local officerMessage = escalated
        and iRC:Text("PRESENCE_OFFICER_ESCALATION", displayName, reason)
        or iRC:Text("PRESENCE_OFFICER_NOTICE", displayName, reason)
    local whisperMessage = escalated
        and iRC:Text("PRESENCE_PLAYER_ESCALATION")
        or iRC:Text("PRESENCE_PLAYER_NOTICE")
    if SendChatMessage then
        if iRC:IsAutomaticWarningEnabled("OFFICER") then
            iRC:QueueEnforcementNotification("OFFICER", officerMessage, nil, displayName)
        end
        if iRC:IsAutomaticWarningEnabled("WHISPER") then
            iRC:QueueEnforcementNotification("WHISPER", whisperMessage, displayName, displayName)
        end
        if escalated then
            if iRC:IsAutomaticWarningEnabled("GUILD") then
                iRC:QueueEnforcementNotification("GUILD", iRC:Text("PRESENCE_GUILD_ESCALATION", displayName), nil, displayName)
            end
            local occurredAt = time()
            iRC:StoreOfficerIncident({
                id = "presence:" .. iRC:NormalizeName(member.name) .. ":" .. occurredAt,
                reporter = member.name,
                occurredAt = occurredAt,
                instanceName = iRC:Text("PRESENCE_INCIDENT_LOCATION"),
                players = reason,
                reason = iRC:Text("PRESENCE_INCIDENT_REASON", displayName, reason),
            })
        end
    end
    return true
end

function iRC:CheckPresenceMismatches()
    local connection = self:GetConnection()
    if not self:IsAddonResponseRequired(connection) then
        self:ResetPresenceNotificationChecks()
        if connection and connection.newMemberChecks then
            if wipe then wipe(connection.newMemberChecks) else connection.newMemberChecks = {} end
        end
        return
    end
    if presenceConnection ~= connection then
        self:ResetPresenceNotificationChecks()
        presenceConnection = connection
    end
    local isLeader, leaderName = self:IsPresenceNotificationLeader()
    local leaderKey = leaderName and self:NormalizeName(leaderName)
    if selectedOfficer ~= leaderKey then
        selectedOfficer, pendingPresenceChecks = leaderKey, {}
        if leaderName then self:DebugMsg(self:Text("PRESENCE_OFFICER_SELECTED", leaderName), 3) end
    end
    if not isLeader then
        pendingPresenceChecks, reviewTicket, reviewAt = {}, nil, nil
        self:DebugMsg(leaderName and self:Text("PRESENCE_NOTIFICATION_NOT_LEADER", leaderName)
            or self:Text("PRESENCE_NOTIFICATION_INELIGIBLE"), 3)
        return
    end
    self:DebugMsg(self:Text("PRESENCE_NOTIFICATION_LEADER"), 3)
    local now, probeBatch, currentMembers = time(), {}, {}
    local loginReadyAt = (self.ConnectionSessionStartedAt or sessionStartedAt) + LOGIN_GRACE
    connection.newMemberChecks = connection.newMemberChecks or {}
    connection.newMemberWelcomeNotices = connection.newMemberWelcomeNotices or {}
    connection.raceMismatchNotices = connection.raceMismatchNotices or {}
    connection.classMismatchNotices = connection.classMismatchNotices or {}
    for _, member in ipairs(self:GetGuildRosterRows()) do
        local key = self:NormalizeName(member.name)
        local id = memberKey(member.name, member.guid)
        currentMembers[key] = true
        local verification = member.verification or { state = "missing" }
        if member.raceMismatch and member.raceCheck then
            local signature = table.concat({ tostring(member.guid or ""), member.raceCheck.actual, member.raceCheck.expected }, ":")
            if connection.raceMismatchNotices[key] ~= signature and SendChatMessage and self:IsAutomaticWarningEnabled("OFFICER") then
                local actualRace = self:Text("GUILD_RACE_" .. member.raceCheck.actual)
                local expectedRace = self:Text("GUILD_RACE_" .. member.raceCheck.expected)
                local sent = self:QueueEnforcementNotification("OFFICER",
                    self:Text("RACE_MISMATCH_OFFICER_NOTICE", self:FormatPlayerName(member.name), actualRace, expectedRace),
                    nil, self:FormatPlayerName(member.name))
                if sent then
                    connection.raceMismatchNotices[key] = signature
                    self:DebugMsg(self:Text("RACE_MISMATCH_DETECTED", self:FormatPlayerName(member.name), actualRace, expectedRace), 2)
                end
            end
        else
            connection.raceMismatchNotices[key] = nil
        end
        if member.classMismatch and member.classCheck then
            local signature = table.concat({ tostring(member.guid or ""), member.classCheck.actual, member.classCheck.expected }, ":")
            if connection.classMismatchNotices[key] ~= signature and SendChatMessage
                and self:IsAutomaticWarningEnabled("OFFICER") then
                local actualClass = self:GetClassDisplayName(member.classCheck.actual)
                local expectedClass = self:GetClassDisplayName(member.classCheck.expected)
                local sent = self:QueueEnforcementNotification("OFFICER",
                    self:Text("CLASS_MISMATCH_OFFICER_NOTICE", self:FormatPlayerName(member.name), actualClass, expectedClass),
                    nil, self:FormatPlayerName(member.name))
                if sent then
                    connection.classMismatchNotices[key] = signature
                    self:DebugMsg(self:Text("CLASS_MISMATCH_DETECTED",
                        self:FormatPlayerName(member.name), actualClass, expectedClass), 2)
                end
            end
        else
            connection.classMismatchNotices[key] = nil
        end
        if not member.online then
            reportedPresenceMismatches[key], pendingPresenceChecks[key] = nil, nil
        elseif self:IsLiveAddonState(verification.state) then
            if reportedPresenceMismatches[key] then self:DebugMsg(self:Text("PRESENCE_RECOVERED", self:FormatPlayerName(member.name)), 3) end
            reportedPresenceMismatches[key], pendingPresenceChecks[key] = nil, nil
            connection.newMemberChecks[id] = nil
        elseif verification.state == "missing" or verification.state == "stale" then
            local report = reportedPresenceMismatches[key]
            -- Begin escalation confirmation early enough to complete a full
            -- response window without moving the five-minute escalation.
            local dueAt = report and report.reportedAt + 300 or nil
            if not report or (not report.escalated and now >= dueAt - CONFIRMATION_WINDOW) then
                local check = pendingPresenceChecks[key]
                if not check then
                    check = {
                        attempts = 0,
                        nextAt = now,
                        readyAt = report and dueAt or math.max(now + CONFIRMATION_WINDOW, loginReadyAt),
                    }
                    pendingPresenceChecks[key] = check
                    self:DebugMsg(self:Text("PRESENCE_CONFIRM_PENDING", self:FormatPlayerName(member.name)), 3)
                end
                if check.attempts < PROBE_ATTEMPTS then
                    if now >= check.nextAt then probeBatch[#probeBatch + 1] = check
                    else queuePresenceReview(check.nextAt - now) end
                else
                    local readyAt = math.max(check.nextAt, check.readyAt or 0, loginReadyAt)
                    if now < readyAt then queuePresenceReview(readyAt - now)
                    else
                        pendingPresenceChecks[key] = nil
                        if report then
                            local sent, recovered = announcePresenceMismatch(member, verification, true)
                            if not sent then queuePresenceReview(1); return end
                            if not recovered then report.escalated = true end
                        else
                            local sent, recovered = announcePresenceMismatch(member, verification, false)
                            if not sent then queuePresenceReview(1); return end
                            if not recovered then
                                reportedPresenceMismatches[key] = { reportedAt = now, escalated = false }
                                self:DebugMsg(self:Text("PRESENCE_MISMATCH", self:FormatPlayerName(member.name), verification.label or ""), 2)
                                if connection.newMemberChecks[id] and not connection.newMemberWelcomeNotices[id] and SendChatMessage
                                    and self:IsPresenceNotificationLeader()
                                    and self:IsNewMemberWelcomeEnabled() then
                                    connection.newMemberWelcomeNotices[id] = now
                                    self:QueueEnforcementNotification("GUILD",
                                        self:Text("NEW_MEMBER_WELCOME", self:FormatPlayerName(member.name)),
                                        nil, self:FormatPlayerName(member.name))
                                end
                                queuePresenceReview(300 - CONFIRMATION_WINDOW)
                            end
                            connection.newMemberChecks[id] = nil
                        end
                    end
                end
            elseif not report.escalated then
                queuePresenceReview(dueAt - CONFIRMATION_WINDOW - now)
            end
        end
    end
    for key in pairs(pendingPresenceChecks) do if not currentMembers[key] then pendingPresenceChecks[key] = nil end end
    for key in pairs(reportedPresenceMismatches) do if not currentMembers[key] then reportedPresenceMismatches[key] = nil end end
    for key in pairs(connection.raceMismatchNotices) do if not currentMembers[key] then connection.raceMismatchNotices[key] = nil end end
    for key in pairs(connection.classMismatchNotices) do if not currentMembers[key] then connection.classMismatchNotices[key] = nil end end
    if #probeBatch > 0 then
        -- One guild-wide batch covers all pending members. A poll merely
        -- received from another client is not evidence that we tried a probe.
        local ircSent = self:RequestGuildPresence(false)
        for _, check in ipairs(probeBatch) do
            if ircSent then check.attempts = check.attempts + 1 end
            check.nextAt = now + PROBE_INTERVAL
        end
        self:DebugMsg(self:Text(ircSent and "PRESENCE_CONFIRM_PROBE" or "PRESENCE_CONFIRM_UNAVAILABLE", #probeBatch), 3)
        queuePresenceReview(PROBE_INTERVAL)
    end
end

function iRC:CheckNewMemberAddon(memberId)
    if not self:IsGuildConnectionActive() or not self:IsAddonResponseRequired() then return true end
    local connection = self:GetConnection()
    if not connection then return true end
    if connection.newMemberWelcomeNotices and connection.newMemberWelcomeNotices[memberId] then return true end
    connection.newMemberChecks = connection.newMemberChecks or {}
    connection.newMemberChecks[memberId] = connection.newMemberChecks[memberId] or time()
    self:CheckPresenceMismatches()
    return connection.newMemberChecks[memberId] == nil
end

function iRC:ScheduleNewMemberAddonCheck(memberId)
    if not self:IsGuildConnectionActive() or not self:IsAddonResponseRequired() or not C_Timer or not C_Timer.After then return end
    local connection = self:GetConnection()
    if not connection then return end
    connection.newMemberChecks = connection.newMemberChecks or {}
    connection.newMemberChecks[memberId] = time()
    self:DebugMsg(self:Text("NEW_MEMBER_CHECK", memberId), 3)
    queuePresenceReview(2)
end

function iRC:CheckGuildRosterForNewMembers()
    if not self:IsGuildConnectionActive() then return end
    local connection = self:GetConnection()
    local roster = self:GetGuildRosterSnapshot()
    if not connection or #roster < 1 then return end
    local previous = connection.rosterMembers or {}
    local current, newMembers = {}, {}
    local hasBaseline = connection.rosterBaselineReady and true or false
    for _, member in ipairs(roster) do
        local id = memberKey(member.name, member.guid)
        current[id] = true
        if hasBaseline and not previous[id] then newMembers[#newMembers + 1] = id end
    end
    connection.rosterMembers = current
    connection.rosterBaselineReady = true
    for _, memberId in ipairs(newMembers) do self:ScheduleNewMemberAddonCheck(memberId) end
end

local function getRaceFromGuid(guid)
    if iRC:IsSecretValue(guid) or type(guid) ~= "string" or guid == "" or not GetPlayerInfoByGUID then return nil end
    local ok, _, _, localizedRace, raceFile = pcall(GetPlayerInfoByGUID, guid)
    if not ok then return nil end
    if not iRC:IsSecretValue(raceFile) and type(raceFile) == "string" and iRC:NormalizeGuildRace(raceFile) ~= "" then return raceFile end
    if not iRC:IsSecretValue(localizedRace) and type(localizedRace) == "string"
        and iRC:NormalizeGuildRace(localizedRace) ~= "" then return localizedRace end
end

local function resolveMemberRace(connection, name, guid, profileRace)
    if iRC.RosterRaces then
        local race = iRC.RosterRaces:Resolve(connection, name, guid, profileRace)
        return race and iRC:Text("GUILD_RACE_" .. race) or "Unknown"
    end
    if not iRC:IsSecretValue(profileRace) and type(profileRace) == "string"
        and iRC:NormalizeGuildRace(profileRace) ~= "" then return profileRace end
    return getRaceFromGuid(guid) or "Unknown"
end

function iRC:GetGuildMemberRaceCheck(race, connection)
    connection = connection or self:GetConnection()
    local expected = connection and connection.active == true and connection.rules and connection.rules.raceLock == true
        and self:NormalizeGuildRace(connection.rules and connection.rules.guildRace) or ""
    local actual = self:NormalizeGuildRace(race)
    return {
        expected = expected,
        actual = actual,
        known = expected ~= "" and actual ~= "",
        mismatch = expected ~= "" and actual ~= "" and actual ~= expected,
    }
end

function iRC:GetClassDisplayName(class)
    class = self:NormalizeGuildClass(class)
    return LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[class]
        or class:sub(1, 1) .. class:sub(2):lower()
end

function iRC:GetGuildMemberClassCheck(class, connection)
    connection = connection or self:GetConnection()
    local expected = connection and connection.active == true and connection.rules and connection.rules.classLock == true
        and self:NormalizeGuildClass(connection.rules.guildClass) or ""
    local actual = self:NormalizeGuildClass(class)
    return {
        expected = expected,
        actual = actual,
        known = expected ~= "" and actual ~= "",
        mismatch = expected ~= "" and actual ~= "" and actual ~= expected,
    }
end

-- UI-ready roster rows and summaries ---------------------------------------

local function buildGuildRosterRows(self, roster, connection)
    local now = time()
    local rows, expiries = {}, {}
    local selfName = self:GetPlayerName()
    -- Roster rows are rebuilt on roster/member updates and at the next live
    -- presence expiry; UI refreshes between those transitions reuse them.
    local active = connection and connection.active == true
    local profiles = connection and connection.members or {}
    local context = { connection = connection, selfKey = self:NormalizeName(selfName) }
    for _, rosterMember in ipairs(roster) do
        local name, rankIndex, level = rosterMember.name, rosterMember.rankIndex, rosterMember.level
        local className, classFile = rosterMember.className, rosterMember.classFile
        local online, guid = rosterMember.online, rosterMember.guid
        if name then
            local lastOnlineDays = rosterMember.lastOnlineDays
            local key = self:NormalizeName(name)
            local profile = profiles[key]
            local profileSeen = profile and tonumber(profile.lastSeen)
            local nextExpiry
            if online then
                if profileSeen and profileSeen <= now and now - profileSeen <= IRC_PRESENCE_TIMEOUT then
                    local expiry = profileSeen + IRC_PRESENCE_TIMEOUT + 1
                    nextExpiry = not nextExpiry and expiry or math.min(nextExpiry, expiry)
                end
            end
            expiries[key] = nextExpiry
            local profileGuid = profile and profile.guid
            if guid and guid ~= "" and profileGuid and profileGuid ~= "" and profileGuid ~= guid then
                profiles[key] = nil
                if connection.guildFoundRoster then connection.guildFoundRoster[key] = nil end
                if connection.guildFoundMailHistory then connection.guildFoundMailHistory[key] = nil end
                if connection.professionMembers then connection.professionMembers[key] = nil end
                if connection.attentionSince then connection.attentionSince[key] = nil end
                reportedPresenceMismatches[key], pendingPresenceChecks[key] = nil, nil
                connection.newMemberChecks = connection.newMemberChecks or {}
                connection.newMemberChecks[memberKey(name, guid)] = time()
                profile = nil
                self:DebugMsg(self:Text("ROSTER_IDENTITY_RESET", name), 2)
            end
            local syncedStatus = active and self.RaceLockedSync and self.RaceLockedSync:GetStatus(name, connection)
            local raceGuid = guid and guid ~= "" and guid or profileGuid
            local race = resolveMemberRace(connection, name, raceGuid, rosterMember.race or (profile and profile.race))
            if self:NormalizeName(name) == self:NormalizeName(selfName) then
                profile = self:GetLocalProfile()
                guid = profile.guid
                race = resolveMemberRace(connection, name, guid, profile.race)
            end
            local verification = self:GetMemberVerification(name, online and true or false, profile, context)
            local raceCheck = self:GetGuildMemberRaceCheck(race, connection)
            local memberClass = classFile or (profile and profile.class) or className or "UNKNOWN"
            local classCheck = self:GetGuildMemberClassCheck(memberClass, connection)
            local attentionSince = self:GetMemberAttentionSince(name, verification, connection or false)
            rows[#rows + 1] = {
                name = name, guid = guid or (profile and profile.guid) or "", rankIndex = rankIndex or 99,
                rankName = rosterMember.rankName,
                level = level or (profile and profile.level) or 1, class = memberClass,
                race = race, online = online and true or false, zone = rosterMember.zone, profile = profile,
                rosterProfession1ID = rosterMember.rosterProfession1ID,
                rosterProfession2ID = rosterMember.rosterProfession2ID,
                dead = profile and type(profile.deadGuid) == "string" and profile.deadGuid ~= ""
                    and profile.deadGuid == (guid and guid ~= "" and guid or profile.guid) or false,
                lastOnlineDays = lastOnlineDays,
                raceLockedStatus = syncedStatus or false,
                professionData = connection and connection.professionMembers and connection.professionMembers[key]
                    and (not guid or guid == "" or connection.professionMembers[key].guid == guid)
                    and connection.professionMembers[key] or nil,
                hasParticipationSnapshot = true,
                selfFound = profile and profile.selfFound or false,
                addonVersion = profile and profile.addonVersion or nil,
                source = profile and "iRC" or nil,
                verification = verification,
                raceCheck = raceCheck,
                raceMismatch = raceCheck.mismatch,
                classCheck = classCheck,
                classMismatch = classCheck.mismatch,
                attentionSince = attentionSince,
            }
        end
    end
    if #rows == 0 and self:IsInGuildConnection() then
        local profile = self:GetLocalProfile()
        local raceCheck = self:GetGuildMemberRaceCheck(profile.race)
        local classCheck = self:GetGuildMemberClassCheck(profile.class)
        rows[1] = { name = profile.name, guid = profile.guid, rankIndex = 0, level = profile.level, class = profile.class, race = profile.race, online = true, profile = profile, selfFound = profile.selfFound, addonVersion = profile.addonVersion, verification = self:GetMemberVerification(profile.name, true, profile), raceCheck = raceCheck, raceMismatch = raceCheck.mismatch, classCheck = classCheck, classMismatch = classCheck.mismatch }
    end
    table.sort(rows, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
    return rows, expiries
end

function iRC:GetGuildRosterRows()
    local roster = self:GetGuildRosterSnapshot()
    local connection = self:GetConnection()
    if memberRows and memberRowsConnection == connection and guildRosterSnapshotValid then
        local now = time()
        for key, expiresAt in pairs(memberRowsExpiries) do
            if expiresAt and now >= expiresAt and not memberRowsDirty[key] then
                memberRowsDirty[key] = true
                bumpMemberRowsRevision()
            end
        end
        for key in pairs(memberRowsDirty) do
            local index, rosterMember = memberRowsIndex[key], memberRowsRoster[key]
            if index and rosterMember then
                local updated, expiries = buildGuildRosterRows(self, { rosterMember }, connection)
                if updated[1] then
                    local row = memberRows[index]
                    for field in pairs(row) do row[field] = nil end
                    for field, value in pairs(updated[1]) do row[field] = value end
                end
                memberRowsExpiries[key] = expiries[key]
            end
            memberRowsDirty[key] = nil
        end
        return memberRows
    end
    local rows, expiries = buildGuildRosterRows(self, roster, connection)
    if guildRosterSnapshotValid then
        memberRows, memberRowsConnection, memberRowsExpiries = rows, connection, expiries
        memberRowsIndex, memberRowsRoster, memberRowsDirty = {}, {}, {}
        for index, row in ipairs(rows) do memberRowsIndex[self:NormalizeName(row.name)] = index end
        for _, rosterMember in ipairs(roster) do memberRowsRoster[self:NormalizeName(rosterMember.name)] = rosterMember end
    end
    return rows
end

function iRC:GetRaceOverview()
    local groups = {}
    local connection = self:GetConnection()
    for _, row in ipairs(self:GetGuildRosterRows()) do
        local race = row.race or "Unknown"
        local group = groups[race]
        if not group then
            group = {
                race = race,
                faction = AllianceRaces[race] and "Alliance" or (HordeRaces[race] and "Horde" or "Unknown"),
                guildName = connection and connection.guildName or "No guild",
                members = 0,
                totalLevel = 0,
                addonUsers = 0,
                selfFound = 0,
                classes = {},
            }
            groups[race] = group
        end
        group.members = group.members + 1
        group.totalLevel = group.totalLevel + (row.level or 1)
        if row.profile then group.addonUsers = group.addonUsers + 1 end
        if row.selfFound then group.selfFound = group.selfFound + 1 end
        group.classes[row.class or "UNKNOWN"] = (group.classes[row.class or "UNKNOWN"] or 0) + 1
    end
    local result = {}
    for _, group in pairs(groups) do
        group.averageLevel = group.members > 0 and math.floor((group.totalLevel / group.members) * 10 + 0.5) / 10 or 0
        result[#result + 1] = group
    end
    table.sort(result, function(a, b)
        if a.faction ~= b.faction then return a.faction < b.faction end
        return a.race < b.race
    end)
    return result
end

local function refreshVisibleMemberZones()
    local ui = iRC.MainUI
    local mainFrame = ui and ui.frame
    if mainFrame and mainFrame.category == "Guild Members" and mainFrame:IsShown() and ui.RenderMemberRows then
        ui:RenderMemberRows()
    end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("GUILD_ROSTER_UPDATE")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
for _, event in ipairs({ "CLUB_MEMBER_ADDED", "CLUB_MEMBER_REMOVED", "CLUB_MEMBER_UPDATED", "CLUB_MEMBERS_UPDATED" }) do
    if not C_EventUtils or C_EventUtils.IsEventValid(event) then frame:RegisterEvent(event) end
end
frame:SetScript("OnEvent", function(_, event, clubId)
    if event:match("^CLUB_MEMBER") and iRC.RosterRaces and not iRC.RosterRaces:IsGuildClub(clubId) then return end
    if event == "PLAYER_LOGIN" then
        C_Timer.After(3, function() iRC:RefreshGuildRoster() end)
        if C_Timer and C_Timer.NewTicker then
            C_Timer.NewTicker(15, function()
                local mainFrame = iRC.MainUI and iRC.MainUI.frame
                local category = mainFrame and mainFrame.category
                local now = GetTime and GetTime() or 0
                if mainFrame and mainFrame:IsShown()
                    and (category == "Guild Members" or category == "Guild Overview"
                        or category == "Guild Log" or category == "Member Management"
                        or category == "Race Overview")
                    and now - lastVisibleRosterRefreshAt >= 30 then
                    -- Forever does not reliably push another officer's roster
                    -- changes to every client. Request a current native roster
                    -- every 30 seconds while a roster-dependent page is viewed.
                    lastVisibleRosterRefreshAt = now
                    iRC:RefreshGuildRoster()
                end
                -- Detect expired iRC presence even if WoW still lists the
                -- previous notifier online (for example, addon disabled).
                if iRC:IsGuildConnectionActive() and iRC:HasGuildPermission("presence") then queuePresenceReview(1) end
            end)
        end
    elseif event == "ZONE_CHANGED_NEW_AREA" or event == "PLAYER_ENTERING_WORLD" then
        refreshVisibleMemberZones()
    elseif event == "GUILD_ROSTER_UPDATE" or event:match("^CLUB_MEMBER")
        or event == "PLAYER_REGEN_ENABLED" and iRC.RosterRaces and iRC.RosterRaces:NeedsNativeRefresh() then
        -- Revoke cached authorization immediately; the visual roster can
        -- still coalesce updates without granting a stale rank during that time.
        nativeGuildRanksValid = false
        if iRC.RosterRaces then iRC.RosterRaces:InvalidateNativeMembers() end
        if rosterUpdateTicket then return end
        local ticket = {}
        rosterUpdateTicket = ticket
        local function processRosterUpdate()
            if rosterUpdateTicket ~= ticket then return end
            rosterUpdateTicket = nil
            iRC:InvalidateGuildRosterSnapshot()
            local _, rosterChanged, zonesChanged = iRC:GetGuildRosterSnapshot()
            if iRC.Enforcement then iRC.Enforcement:OnGuildRosterRefreshed() end
            if rosterChanged and iRC.GuildMap then iRC.GuildMap:Cleanup() end
            iRC:CheckGuildRosterForNewMembers()
            if rosterChanged and iRC.RaceGrid and iRC.RaceGrid.MarkLocalReportDirty then
                iRC.RaceGrid:MarkLocalReportDirty()
            end
            if iRC.Identity and iRC.Identity.HandleRosterUpdate then iRC.Identity:HandleRosterUpdate() end
            if iRC:IsGuildConnectionActive() and iRC:HasGuildPermission("presence") then queuePresenceReview(1) end
            if rosterChanged and iRC.ConnectionDashboard then iRC.ConnectionDashboard:RefreshIfShown() end
            if zonesChanged and not rosterChanged then refreshVisibleMemberZones() end
            if rosterChanged and iRC.MainUI and iRC.MainUI.frame
                and (iRC.MainUI.frame.category == "Guild Members"
                    or iRC.MainUI.frame.category == "Guild Overview"
                    or iRC.MainUI.frame.category == "Guild Log"
                    or iRC.MainUI.frame.category == "Member Management"
                    or iRC.MainUI.frame.category == "Race Overview") then
                iRC.MainUI:RefreshIfShown()
            end
        end
        if C_Timer and C_Timer.After then C_Timer.After(0.75, processRosterUpdate) else processRosterUpdate() end
    end
end)
