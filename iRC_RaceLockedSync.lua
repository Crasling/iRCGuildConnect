local _, private = ...
local iRC = private and private.iRC
if not iRC then return end

-- Race/Guild-Found verification snapshots
--
-- The sync records Self-Found history, money checkpoints, deaths, and explicit
-- officer overrides. Data is scoped to the connected guild and shared only
-- with guild members over the dedicated roster prefix.

local Sync = {}
iRC.RaceLockedSync = Sync
local IRC_ROSTER = "iRCGFRoster"
local lastBroadcast, pendingRelays, pendingWitnessRelays, lastWitnessUpload = {}, {}, {}, {}
local nextMailVerificationRequest = 0
local moneyReady = false
local moneyLeavingWorld = false
local moneyValidationAllowedAt
local moneyWatchdog
local playedTicker, playedRequestToken
local playedRequestSequence, playedLastRequestAt = 0, nil
local playedSampleGetTime
local playedContinuityEligible = false
local PLAYED_CHECK_INTERVAL = 5 * 60
local PLAYED_RESPONSE_TIMEOUT = 2 * 60
local PLAYED_GAP_TOLERANCE = 2 * 60
local playedLoginUptime, playedLoginAt
local AUCTION_STAT_IDS = { listings = 329, purchases = 330 }
local resumedMonitoring = false
local monitoringNoticeShown = false
local playedSuppressedChatFrames = {}
local localHistory
local sentDebugSummary = { count = 0 }
local EVIDENCE_FIELDS = { "moneyBefore", "moneyAfter", "moneyBeforeAt", "moneyAfterAt",
    "playedBefore", "playedAfter", "playedBeforeAt", "playedAfterAt", "discrepancyReason" }

local function archiveDiscrepancy(owner, evidence)
    if not evidence.tamperAt or evidence.tamperAt <= 0 then return end
    local records = owner.discrepancyHistory or {}
    owner.discrepancyHistory = records
    local previous = records[#records]
    if previous and previous.tamperAt == evidence.tamperAt then return end
    local record = { tamperAt = evidence.tamperAt }
    for _, field in ipairs(EVIDENCE_FIELDS) do record[field] = evidence[field] end
    records[#records + 1] = record
    while #records > 10 do table.remove(records, 1) end
end

-- Hidden /played capture ----------------------------------------------------

local function restorePlayedChatFrames()
    for chatFrame in pairs(playedSuppressedChatFrames) do
        if chatFrame and chatFrame.RegisterEvent then chatFrame:RegisterEvent("TIME_PLAYED_MSG") end
        playedSuppressedChatFrames[chatFrame] = nil
    end
end

local function suppressPlayedChatFrames()
    local function suppress(chatFrame)
        if chatFrame and chatFrame.IsEventRegistered and chatFrame:IsEventRegistered("TIME_PLAYED_MSG") then
            playedSuppressedChatFrames[chatFrame] = true
            chatFrame:UnregisterEvent("TIME_PLAYED_MSG")
        end
    end
    -- CHAT_FRAMES includes temporary windows beyond NUM_CHAT_WINDOWS.
    if type(CHAT_FRAMES) == "table" then
        for _, name in pairs(CHAT_FRAMES) do suppress(_G[name]) end
    end
    for index = 1, tonumber(NUM_CHAT_WINDOWS) or 10 do
        suppress(_G["ChatFrame" .. index])
    end
end

local function keepPlayedChatFramesSuppressed(token)
    if playedRequestToken ~= token then return end
    suppressPlayedChatFrames()
    C_Timer.After(5, function() keepPlayedChatFramesSuppressed(token) end)
end

local function playedRequestAge(token)
    if not token or not token.sentAt or not GetTime then return "unknown" end
    return tostring(math.max(0, math.floor(GetTime() - token.sentAt)))
end

function Sync:RequestHiddenTimePlayed()
    if not self:IsMoneyMonitoringActive() or not moneyReady or moneyLeavingWorld
        or playedRequestToken or not RequestTimePlayed then return false end
    playedRequestSequence = playedRequestSequence + 1
    local token = { id = playedRequestSequence, sentAt = GetTime and GetTime() or nil }
    playedRequestToken = token
    playedLastRequestAt = token.sentAt
    suppressPlayedChatFrames()
    iRC:DebugMsg("iRC /played request #" .. token.id .. " sent for active Guild Found monitoring.", 3)

    RequestTimePlayed()
    C_Timer.After(5, function() keepPlayedChatFramesSuppressed(token) end)
    C_Timer.After(PLAYED_RESPONSE_TIMEOUT, function()
        if playedRequestToken ~= token then return end
        iRC:DebugMsg("iRC /played request #" .. token.id .. " timed out after "
            .. playedRequestAge(token) .. " seconds; chat display restored.", 3)

        playedRequestToken = nil
        restorePlayedChatFrames()
        if token.stopped then
            C_Timer.After(0, function() Sync:RequestHiddenTimePlayed() end)
        end
    end)
    return true
end

-- Wire validation and status lookup ----------------------------------------

local function shortName(name)
    return type(name) == "string" and name:match("^([^-]+)") or nil
end

local function number(value, maximum)
    value = tonumber(value)
    if not value or value ~= value or value < 0 or value > maximum or value % 1 ~= 0 then return nil end
    return value
end

local function wireBool(value)
    if value == true then return "1" end
    if value == false then return "0" end
    return "-"
end

local function readBool(value)
    if value == "1" then return true end
    if value == "0" then return false end
end

local function validBool(value)
    return value == "1" or value == "0" or value == "-"
end

local function connection()
    if not iRC:IsGuildConnectionActive() then return nil end
    local db = iRC:GetConnection()
    db.guildFoundRoster = db.guildFoundRoster or {}
    db.raceDeaths = db.raceDeaths or {}
    db.deathReports = db.deathReports or {}
    return db
end

local function refresh()
    if iRC.ConnectionDashboard then iRC.ConnectionDashboard:RefreshIfShown() end
    if iRC.MainUI then iRC.MainUI:RefreshIfShown() end
    if iRC.Enforcement and MailFrame and MailFrame.IsShown and MailFrame:IsShown() then
        iRC.Enforcement:UpdateMailRestriction()
        iRC.Enforcement:UpdateInboxRestriction()
    end
end

local function send(prefix, payload, target)
    if not connection() or #payload > 255 then return false end
    if not iRC:SendAddonTraffic(prefix, payload, target and "WHISPER" or "GUILD", target) then return false end
    if iRC:GetSettings().debugMode and prefix == IRC_ROSTER and C_Timer and C_Timer.After then
        sentDebugSummary.count = sentDebugSummary.count + 1
        local token = {}
        sentDebugSummary.token = token
        C_Timer.After(2, function()
            if sentDebugSummary.token ~= token then return end
            local count = sentDebugSummary.count
            sentDebugSummary = { count = 0 }
            if count > 0 then iRC:DebugMsg(iRC:Text("IRC_GF_SYNC_SENT_SUMMARY", count), 3) end
        end)
    else
        iRC:DebugMsg(iRC:Text(prefix == IRC_ROSTER and "IRC_GF_SYNC_SENT" or "RL_SYNC_SENT", prefix), 3)
    end
    return true
end

local function entryFor(name)
    local db = connection()
    if not db or not iRC:IsGuildMemberName(name) then return nil end
    local key = iRC:NormalizeName(name)
    local entry = db.guildFoundRoster[key]
    if not entry then
        entry = { name = shortName(name) }
        db.guildFoundRoster[key] = entry
    end
    return entry
end

local function rememberOverrideApproval(entry)
    entry.overrideApproval = {
        timestamp = entry.gmTimestamp, source = entry.overrideSource,
        verified = entry.gmVerified, clean = entry.gmClean,
    }
end

local function hasAuthorizedOverride(entry, db)
    if not entry or (tonumber(entry.gmTimestamp) or 0) <= 0 then return false end
    local proof = entry.overrideApproval
    if type(proof) == "table" then
        return proof.timestamp == entry.gmTimestamp and proof.source == entry.overrideSource
            and proof.verified == entry.gmVerified and proof.clean == entry.gmClean
    end
    -- Previously saved decisions only become effective after checking their
    -- original author's live verification permission. Anonymous decisions
    -- and decisions from former test-only administrators require a new review.
    if not iRC:GuildMemberHasPermission(entry.overrideSource, "verification", db) then return false end
    rememberOverrideApproval(entry)
    return true
end

local function effectiveStatus(entry, db)
    local verified, clean
    local authorized = hasAuthorizedOverride(entry, db)
    if authorized then verified, clean = entry.gmVerified, entry.gmClean end
    if verified == nil then verified = entry.verified end
    local issueAt = tonumber(entry.tamperAt) or 0
    if clean == nil or issueAt > 0 and (tonumber(entry.gmTimestamp) or 0) <= issueAt then clean = entry.clean end
    return verified, clean, authorized
end

local function rememberMailEligibility(entry)
    local db = connection()
    if not db then return end
    db.guildFoundMailHistory = db.guildFoundMailHistory or {}
    local key = iRC:NormalizeName(entry.name)
    local history = db.guildFoundMailHistory
    local record = history[key]
    local verified, clean = effectiveStatus(entry, db)
    if verified == true and clean == true then
        local now = time()
        if not record or record.closed or now - record.through > 172800 or now < record.through then
            record = { since = now }
            history[key] = record
        end
        record.through = now
    elseif record then
        record.closed = true
        -- A delayed discrepancy can invalidate part of a previously clean interval.
        local issueAt = tonumber(entry.tamperAt) or 0
        if issueAt > 0 then record.through = math.min(record.through, issueAt - 1) end
    end
end

function Sync:ReconcileMailHistory(db, currentNames, currentGuids)
    for key, record in pairs(db.guildFoundMailHistory or {}) do
        local guid = currentGuids[key]
        if record.through < time() - 32 * 86400 or (guid and record.guid and guid ~= record.guid) then
            db.guildFoundMailHistory[key] = nil
        elseif not currentNames[key] then
            record.closed = true
        elseif guid then
            record.guid = guid
        end
    end
end

function Sync:HasMailEligibilityAt(name, earliest, latest)
    local db = connection()
    local key = iRC:NormalizeName(name)
    local record = db and db.guildFoundMailHistory and db.guildFoundMailHistory[key]
    local entry = db and db.guildFoundRoster and db.guildFoundRoster[key]
    local decisionAt = tonumber(entry and entry.gmTimestamp) or 0
    if decisionAt > 0 and not hasAuthorizedOverride(entry, db)
        and latest >= decisionAt and (entry.verified ~= true or entry.clean ~= true) then return false end
    return record ~= nil and record.since <= earliest and record.through >= latest
end

function Sync:GetStatus(name, snapshot)
    local db = snapshot
    if db == nil then db = connection() end
    local entry = db and db.active == true and db.guildFoundRoster and db.guildFoundRoster[iRC:NormalizeName(name)]
    if not entry then return nil end
    if iRC:NormalizeName(name) == iRC:NormalizeName(iRC:GetPlayerName()) then
        entry.verified, entry.clean, entry.tamperAt = self:GetLocalRawStatus()
        local history = localHistory and localHistory()
        if history then
            entry.moneyBefore = history.moneyBeforeDiscrepancy
            entry.moneyAfter = history.moneyAfterDiscrepancy
            entry.moneyBeforeAt = history.moneyBeforeDiscrepancyAt
            entry.moneyAfterAt = history.moneyAfterDiscrepancyAt
            entry.playedBefore = history.playedBeforeDiscrepancy
            entry.playedAfter = history.playedAfterDiscrepancy
            entry.playedBeforeAt = history.playedBeforeDiscrepancyAt
            entry.playedAfterAt = history.playedAfterDiscrepancyAt
            entry.discrepancyReason = history.discrepancyReason
            local samePlaytimeScope = history.playtimeGuildKey == db.key
            entry.playtimeReview = samePlaytimeScope and history.playtimeReview or nil
            entry.playtimeObservation = samePlaytimeScope and history.playtimeObservation or nil
            entry.auctionEvidence = history.auctionGuildKey == db.key and history.auctionEvidence or nil
        end
    end
    local effectiveVerified, effectiveClean, authorized = effectiveStatus(entry, db)
    local gmVerified, gmClean, gmTimestamp, overrideSource, directOverride
    if authorized then
        gmVerified, gmClean, gmTimestamp = entry.gmVerified, entry.gmClean, entry.gmTimestamp
        overrideSource, directOverride = entry.overrideSource, entry.directOverride
    end
    -- A decision only clears evidence that existed before it. A later
    -- monitoring discrepancy requires a fresh review instead of inheriting
    -- an older Clean override.
    local discrepancyAt = tonumber(entry.tamperAt) or 0
    local decisionAt = tonumber(gmTimestamp) or 0
    local playtimeReview = entry.playtimeReview
    return {
        -- Keep the member report as audit metadata, but use an explicit Guild
        -- Master decision as the effective Guild Found result. Addon presence
        -- is evaluated separately, so an override cannot hide a missing client.
        verified = effectiveVerified, clean = effectiveClean, source = entry.source,
        lastSeen = entry.lastSeen, gmTimestamp = gmTimestamp,
        overrideSource = overrideSource, directOverride = directOverride,
        tamperAt = entry.tamperAt, rawVerified = entry.verified, rawClean = entry.clean,
        moneyBefore = entry.moneyBefore, moneyAfter = entry.moneyAfter,
        moneyBeforeAt = entry.moneyBeforeAt, moneyAfterAt = entry.moneyAfterAt,
        playedBefore = entry.playedBefore, playedAfter = entry.playedAfter,
        playedBeforeAt = entry.playedBeforeAt, playedAfterAt = entry.playedAfterAt,
        discrepancyReason = entry.discrepancyReason,
        previousDiscrepancies = iRC:NormalizeName(name) == iRC:NormalizeName(iRC:GetPlayerName())
            and localHistory().discrepancyHistory or entry.discrepancyHistory,
        witnessedBy = entry.witnessedBy, witnessedAt = entry.witnessedAt,
        gmVerified = gmVerified, gmClean = gmClean,
        playtimeReview = playtimeReview, playtimeObservation = entry.playtimeObservation, auctionEvidence = entry.auctionEvidence,
        playtimeReviewPending = playtimeReview ~= nil and playtimeReview.kind == "PLAYED_GAP"
            and (gmClean ~= true or playtimeReview.at >= decisionAt),
        cleanDecisionSuperseded = gmClean ~= nil and discrepancyAt > 0 and decisionAt <= discrepancyAt,
    }
end

localHistory = function()
    iRCCharDB = iRCCharDB or {}
    iRCCharDB.guildFoundHistory = iRCCharDB.guildFoundHistory or {}
    return iRCCharDB.guildFoundHistory
end

local function readAuctionCount(id)
    local ok, value = pcall(GetStatistic, id)
    if not ok or iRC:HasSecretValues(value) then return nil end
    if type(value) == "string" then
        value = value:gsub("\194\160", " "):gsub("\226\128\175", " ")
        value = value:match("^%s*(.-)%s*$")
        if value == "--" then value = "0" end
        local separator = value:match("^%d+([,. ])")
        if separator then
            value = value:gsub("([,. ])(%d+)", function(found, group)
                return found == separator and #group == 3 and group or "!"
            end)
        end
        if not value:match("^%d+$") then return nil end
    end
    local count = number(value, 2147483647)
    -- An empty statistics cache can look like zero during login or reload.
    if count == 0 and (not playedLoginUptime or GetTime() - playedLoginUptime < PLAYED_CHECK_INTERVAL) then return nil end
    return count
end

local function sampleAuctionEvidence()
    local db = connection()
    if not db or not Sync:IsMoneyMonitoringActive() or type(GetStatistic) ~= "function" then return false end
    local history = localHistory()
    if history.auctionGuildKey ~= db.key then
        history.auctionGuildKey, history.auctionEvidence = db.key, nil
    end
    history.auctionEvidence = history.auctionEvidence or {}
    local changed, now = false, time()
    for kind, id in pairs(AUCTION_STAT_IDS) do
        local value = readAuctionCount(id)
        if value ~= nil then
            local sample = history.auctionEvidence[kind]
            if not sample then
                sample = { before = value, since = now }
                history.auctionEvidence[kind] = sample
                changed = true
            elseif now >= sample.at and sample.after ~= value then
                changed = true
            end
            if not sample.at or now >= sample.at then sample.after, sample.at = value, now end
        end
    end
    return changed
end

local function sendReviewEvidence(name, history, guildKey, target)
    local samePlaytimeScope = history.playtimeGuildKey == guildKey
    local review = samePlaytimeScope and history.playtimeReview or {}
    local observation = samePlaytimeScope and history.playtimeObservation or {}
    local auction = history.auctionGuildKey == guildKey and history.auctionEvidence or {}
    local listings, purchases = auction.listings or {}, auction.purchases or {}
    if not review.at and not observation.at and not listings.at and not purchases.at then return end
    local function encode(value) return tostring(value or "") end
    send(IRC_ROSTER, table.concat({
        "E:" .. name, encode(review.kind), encode(review.expected), encode(review.actual),
        encode(review.referenceAt), encode(review.at),
        encode(listings.before), encode(listings.after), encode(listings.since), encode(listings.at),
        encode(purchases.before), encode(purchases.after), encode(purchases.since), encode(purchases.at),
        encode(observation.kind), encode(observation.expected), encode(observation.actual),
        encode(observation.referenceAt), encode(observation.at),
    }, ","), target)
end

local function readPlaytimeEvidence(fields, offset, maximumDate)
    local kind = fields[offset]
    local expected, actual = number(fields[offset + 1], 1000000000), number(fields[offset + 2], 1000000000)
    local referenceAt, sampledAt = number(fields[offset + 3], maximumDate), number(fields[offset + 4], maximumDate)
    if not expected or not actual or not referenceAt or referenceAt == 0 or not sampledAt or sampledAt < referenceAt then return end
    return { kind = kind, expected = expected, actual = actual, referenceAt = referenceAt, at = sampledAt }
end

local function receiveReviewEvidence(fields, sender)
    if #fields ~= 19 or iRC:NormalizeName(fields[1]) ~= iRC:NormalizeName(sender) then return false end
    local entry = entryFor(sender)
    if not entry then return false end
    local maximumDate = time() + 300
    local changed = false
    local review = readPlaytimeEvidence(fields, 2, maximumDate)
    if review and review.kind == "PLAYED_GAP" and review.actual > review.expected + PLAYED_GAP_TOLERANCE
        and (not entry.playtimeReview or review.at > entry.playtimeReview.at) then
        entry.playtimeReview = review
        changed = true
    end
    local observation = readPlaytimeEvidence(fields, 15, maximumDate)
    if observation and (observation.kind == "PLAYED_STALE"
        or observation.kind == "PLAYED_ROLLBACK" and observation.actual + 5 < observation.expected)
        and (not entry.playtimeObservation or observation.at > entry.playtimeObservation.at) then
        entry.playtimeObservation = observation
        changed = true
    end
    for kind, offset in pairs({ listings = 7, purchases = 11 }) do
        local before, after = number(fields[offset], 2147483647), number(fields[offset + 1], 2147483647)
        local since, at = number(fields[offset + 2], maximumDate), number(fields[offset + 3], maximumDate)
        local sample = entry.auctionEvidence and entry.auctionEvidence[kind]
        if before and after and since and since > 0 and at and at >= since and (not sample or at > sample.at) then
            entry.auctionEvidence = entry.auctionEvidence or {}
            entry.auctionEvidence[kind] = { before = before, after = after, since = since, at = at }
            changed = true
        end
    end
    if changed and iRC.InvalidateGuildMemberRow then iRC:InvalidateGuildMemberRow(sender) end
    return changed
end

function Sync:RequestMailVerification(name)
    local now = GetTime()
    if now < nextMailVerificationRequest or not connection() or not iRC:IsGuildMemberName(name) then return false end
    if iRC.GetGuildRosterSnapshot then
        local key, online = iRC:NormalizeName(name), false
        for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
            if iRC:NormalizeName(member.name) == key and member.online then online = true; break end
        end
        if not online then return false end
    end
    nextMailVerificationRequest = now + 2
    return send(IRC_ROSTER, "Q:", name)
end

-- Keep a second, lightly sealed copy under an intentionally generic key. This
-- is not cryptographic protection (SavedVariables are player-owned), but it
-- detects casual edits that only change the plainly readable snapshot.
-- Local money evidence ------------------------------------------------------

local function snapshotSalt()
    local identity = iRC:NormalizeName(iRC:GetPlayerName()) or ""
    local value = 7919
    for index = 1, #identity do
        value = (value * 33 + identity:byte(index)) % 1048573
    end
    return value
end

local function sealSnapshot(value)
    value = tonumber(value)
    if not value or value < 0 or value % 1 ~= 0 then return nil end
    return string.format("%X", value * 257 + snapshotSalt())
end

local function unsealSnapshot(value)
    if type(value) ~= "string" or value == "" or value:find("[^0-9A-Fa-f]") then return nil end
    local encoded = tonumber(value, 16)
    if not encoded then return nil end
    local decoded = (encoded - snapshotSalt()) / 257
    if decoded < 0 or decoded % 1 ~= 0 then return nil end
    return decoded
end

local function writeMoneySnapshot(history, value)
    history.money = value
    history.rk = sealSnapshot(value)
end

local function readCurrentMoney(reason)
    if moneyLeavingWorld then
        iRC:DebugMsg(iRC:Text("GF_AUDIT_EXIT_READ_SKIPPED", reason), 3)
        return nil
    end
    local value = GetMoney and GetMoney()
    -- Do not inspect restricted values or replace a checkpoint with a failed read.
    if iRC:HasSecretValues(value) or type(value) ~= "number" then
        iRC:DebugMsg(iRC:Text("GF_AUDIT_READ_SKIPPED", reason), 3)
        return nil
    end
    if value ~= value or value < 0 or value == math.huge or value % 1 ~= 0 then
        iRC:DebugMsg(iRC:Text("GF_AUDIT_READ_SKIPPED", reason), 3)
        return nil
    end
    return value
end

local function discrepancyReason(value)
    if type(value) ~= "string" then return nil end
    value = value:upper():gsub("[^A-Z0-9_]", ""):sub(1, 32)
    return value ~= "" and value or nil
end

local function markDiscrepancy(history, reason, moneyBefore, moneyAfter, moneyBeforeAt)
    local now = time()
    local previousAt = tonumber(history.moneyDiscrepancyAt) or 0
    local beforeValue, afterValue = tonumber(moneyBefore), tonumber(moneyAfter)
    archiveDiscrepancy(history, {
        tamperAt = previousAt, discrepancyReason = history.discrepancyReason,
        moneyBefore = history.moneyBeforeDiscrepancy, moneyAfter = history.moneyAfterDiscrepancy,
        moneyBeforeAt = history.moneyBeforeDiscrepancyAt, moneyAfterAt = history.moneyAfterDiscrepancyAt,
        playedBefore = history.playedBeforeDiscrepancy, playedAfter = history.playedAfterDiscrepancy,
        playedBeforeAt = history.playedBeforeDiscrepancyAt, playedAfterAt = history.playedAfterDiscrepancyAt,
    })
    history.moneyDiscrepancyAt = math.max(now, previousAt + 1)
    -- Amounts, reason, and sample times belong to the same incident. Keep an
    -- older delta in history instead of presenting it as evidence for this one.
    history.moneyBeforeDiscrepancy = beforeValue
    history.moneyAfterDiscrepancy = afterValue
    history.moneyBeforeDiscrepancyAt = tonumber(moneyBeforeAt) or tonumber(history.moneyLastLoggedAt) or 0
    history.moneyAfterDiscrepancyAt = now
    history.playedBeforeDiscrepancy, history.playedAfterDiscrepancy = nil, nil
    history.playedBeforeDiscrepancyAt, history.playedAfterDiscrepancyAt = nil, nil
    history.playedDiscrepancyAt = nil
    history.discrepancyReason = discrepancyReason(reason) or "MONEY_MISMATCH"
    history.moneyDiscrepancyNoticeAt = nil
    history.moneyDiscrepancySilentAt = nil
    return history.moneyDiscrepancyAt
end

function Sync:FlagMonitoringDiscrepancy(reason, moneyBefore, moneyAfter, moneyBeforeAt)
    if not self:IsMoneyMonitoringActive() then return false end
    local history = localHistory()
    local current = readCurrentMoney("MONITORING_DISCREPANCY")
    markDiscrepancy(history, reason, moneyBefore ~= nil and moneyBefore or current,
        moneyAfter ~= nil and moneyAfter or current, moneyBeforeAt)
    self:SaveCurrentMoney("MONITORING_DISCREPANCY_" .. (discrepancyReason(reason) or "UNKNOWN"))
    self:Broadcast()
    if C_Timer and C_Timer.After then C_Timer.After(6, function() Sync:Broadcast() end) end
    return true
end

function Sync:ObserveSelfFound()
    local history = localHistory()
    if iRC:GetSelfFoundState() then
        if (UnitLevel("player") or 0) >= 60 then history.maxLevelSelfFound = true end
    end
end

function Sync:IsGuildFoundSubject()
    return iRC:IsGuildFoundEconomyActive()
end

function Sync:IsMoneyMonitoringActive()
    return self:IsGuildFoundSubject()
end

function Sync:StopMoneyMonitoring()
    if moneyWatchdog and moneyWatchdog.Cancel then moneyWatchdog:Cancel() end
    if playedTicker and playedTicker.Cancel then playedTicker:Cancel() end
    moneyWatchdog, playedTicker = nil, nil
    -- A /played reply already in flight can arrive after Guild Found ends.
    -- Keep it hidden until that reply arrives or the request times out.
    if playedRequestToken then
        if not playedRequestToken.stopped then
            iRC:DebugMsg("Guild Found stopped while iRC /played request #"
                .. playedRequestToken.id .. " was pending; waiting to hide its reply.", 3)
        end
        playedRequestToken.stopped = true
    else
        restorePlayedChatFrames()
    end
    -- Pause collection without discarding the last protected snapshot. It is
    -- evidence if this same character enters the Guild Found economy again.
    local history = iRCCharDB and iRCCharDB.guildFoundHistory
    -- UI refreshes can run before login has resolved the player's guild. They
    -- must not erase the previous monitored-session marker or its continuity.
    local loginSettled = moneyValidationAllowedAt and (not GetTime or GetTime() >= moneyValidationAllowedAt)
    if history and loginSettled then
        if history.moneyMonitoringActive == true then history.moneyMonitoringEverActive = true end
        if history.moneyMonitoringEverActive then
            history.moneyMonitoringPausedAt = history.moneyMonitoringPausedAt or time()
            if playedSampleGetTime and GetTime and tonumber(history.playedTotal) then
                history.playedExpectedAtExit = math.max(0, math.floor(history.playedTotal
                    + math.max(0, GetTime() - playedSampleGetTime)))
                history.playedExpectedAtExitAt = time()
            end
        end
        history.moneyMonitoringActive = false
    end
    moneyReady, playedContinuityEligible, playedSampleGetTime, resumedMonitoring = false, false, nil, false
    monitoringNoticeShown = false
    return false
end

function Sync:RefreshMoneyMonitoring()
    if not self:IsMoneyMonitoringActive() then return self:StopMoneyMonitoring() end
    if not moneyValidationAllowedAt or moneyLeavingWorld or not GetMoney then return end
    if not moneyWatchdog and C_Timer.NewTicker then
        moneyWatchdog = C_Timer.NewTicker(15, function() Sync:CheckLocalMoneySnapshot() end)
    end
    if not moneyReady then return self:ValidateMoney() end
    if localHistory().moneyMonitoringActive ~= true then
        self:SaveCurrentMoney("MONITORING_STATE_CHANGED")
    end
end

function Sync:SaveCurrentMoney(reason)
    if not self:IsMoneyMonitoringActive() then return self:StopMoneyMonitoring() end
    reason = tostring(reason or "UPDATE")
    if not moneyReady then
        iRC:DebugMsg(iRC:Text("GF_AUDIT_WAITING", reason), 3)
        return false
    end
    local current = readCurrentMoney(reason)
    if current == nil then return false end
    local history = localHistory()
    local previous = history.money
    writeMoneySnapshot(history, current)
    history.moneyMonitoringActive = self:IsMoneyMonitoringActive()
    history.moneyMonitoringEverActive = true
    history.moneyLastLoggedAt = time()
    history.moneyLastLogReason = reason
    iRC:DebugMsg(iRC:Text("GF_AUDIT_CHECKPOINT", reason, tostring(previous), tostring(current)), 3)
    return true
end

function Sync:CheckLocalMoneySnapshot()
    if not self:IsMoneyMonitoringActive() then return self:StopMoneyMonitoring() end
    if moneyLeavingWorld or iRC:IsLowTrafficMode() then return false end
    if not moneyReady then return self:ValidateMoney() end
    if not GetMoney then return false end
    local history = localHistory()
    local openSnapshot = tonumber(history.money)
    local sealedSnapshot = unsealSnapshot(history.rk)
    -- Never repair a mismatched saved snapshot here; login validation owns
    -- tamper detection. This only catches a missed in-game money event.
    if sealedSnapshot == nil or openSnapshot ~= sealedSnapshot then return false end
    local current = readCurrentMoney("LOCAL_MONEY_WATCHDOG")
    if current == nil then return false end
    if current == sealedSnapshot then return false end
    return self:SaveCurrentMoney("LOCAL_MONEY_WATCHDOG")
end

function Sync:ValidateMoney()
    if not self:IsMoneyMonitoringActive() then return self:StopMoneyMonitoring() end
    if moneyReady then return end
    -- Early PLAYER_MONEY events must not bypass the login settling period.
    if not moneyValidationAllowedAt or GetTime and GetTime() < moneyValidationAllowedAt then return end
    if not monitoringNoticeShown then
        monitoringNoticeShown = true
        iRC:Print(iRC:Text("GUILD_FOUND_MONITORING_NOTICE"))
    end
    local current = readCurrentMoney("LOGIN_VALIDATION")
    if current == nil then return end
    local history = localHistory()
    local previouslyMonitored = history.moneyMonitoringActive == true or history.moneyMonitoringEverActive == true
    playedContinuityEligible = previouslyMonitored
    resumedMonitoring = previouslyMonitored and (history.moneyMonitoringActive ~= true or history.moneyMonitoringPausedAt ~= nil)
    local openSnapshot = tonumber(history.money)
    local sealedExists = history.rk ~= nil
    local sealedSnapshot = unsealSnapshot(history.rk)
    local snapshotMismatch = sealedExists
        and (sealedSnapshot == nil or openSnapshot == nil or sealedSnapshot ~= openSnapshot)
    local baseline = sealedSnapshot or openSnapshot
    if history.moneyMonitoringActive == true and not resumedMonitoring then
        iRC:DebugMsg(iRC:Text("GF_AUDIT_VALIDATION", tostring(baseline), tostring(current),
            tostring(history.moneyLastLogReason or "NONE"), tostring(history.moneyLastLoggedAt or 0),
            "true", tostring(snapshotMismatch)), 3)
    end
    if previouslyMonitored and baseline ~= nil
        and (snapshotMismatch or baseline ~= current) then
        markDiscrepancy(history, snapshotMismatch and "SNAPSHOT_MISMATCH" or "MONEY_MISMATCH",
            baseline, current, history.moneyLastLoggedAt)
        if resumedMonitoring then history.moneyDiscrepancySilentAt = history.moneyDiscrepancyAt end
    end
    -- Existing installations have no sealed value yet. The first login after
    -- upgrading establishes it without treating the migration as tampering.
    writeMoneySnapshot(history, current)
    history.moneyMonitoringActive = true
    history.moneyMonitoringEverActive = true
    history.moneyLastLoggedAt = time()
    history.moneyLastLogReason = "LOGIN_VALIDATION"
    moneyReady = true
    sampleAuctionEvidence()
    self:ObserveSelfFound()
    if not playedTicker and C_Timer.NewTicker then
        playedTicker = C_Timer.NewTicker(PLAYED_CHECK_INTERVAL, function() Sync:RequestHiddenTimePlayed() end)
    end
    C_Timer.After(1, function() Sync:RequestHiddenTimePlayed() end)
    return true
end

function Sync:GetLocalRawStatus()
    self:ObserveSelfFound()
    local history = localHistory()
    -- A confirmed Personal Bank Alt enters the Guild-Found economy as soon as
    -- that role is active. It does not need to complete Self-Found progression
    -- first, but it still uses the normal money audit below.
    local personalBank = iRC.Identity and iRC.Identity:IsPersonalBank(iRC:GetPlayerName())
    local verified = personalBank or history.maxLevelSelfFound == true
    local clean, tamperAt = history.moneyDiscrepancyAt == nil, history.moneyDiscrepancyAt or 0
    return verified, clean, tamperAt
end

-- Stored member state and officer overrides --------------------------------

local function storeSelf(name, verified, clean, tamperAt, source, moneyBefore, moneyAfter, moneyBeforeAt, moneyAfterAt,
    playedBefore, playedAfter, playedBeforeAt, playedAfterAt, reason)
    local entry = entryFor(name)
    if not entry then return end
    local incomingAt = tonumber(tamperAt) or 0
    local retainedAt = tonumber(entry.tamperAt) or 0
    entry.verified = verified
    -- Raw discrepancy evidence is monotonic. A later clean self-report may
    -- update progression evidence, but only an authorized officer decision
    -- can resolve a discrepancy already witnessed by another client.
    if incomingAt > 0 and incomingAt >= retainedAt then
        if incomingAt > retainedAt then archiveDiscrepancy(entry, entry) end
        entry.clean, entry.tamperAt = false, incomingAt
        entry.moneyBefore, entry.moneyAfter = tonumber(moneyBefore), tonumber(moneyAfter)
        entry.moneyBeforeAt, entry.moneyAfterAt = tonumber(moneyBeforeAt), tonumber(moneyAfterAt)
        entry.playedBefore, entry.playedAfter = tonumber(playedBefore), tonumber(playedAfter)
        entry.playedBeforeAt, entry.playedAfterAt = tonumber(playedBeforeAt), tonumber(playedAfterAt)
        entry.discrepancyReason = discrepancyReason(reason) or entry.discrepancyReason
    elseif retainedAt <= 0 then
        entry.clean, entry.tamperAt = clean, incomingAt
        entry.moneyBefore, entry.moneyAfter = nil, nil
        entry.moneyBeforeAt, entry.moneyAfterAt = nil, nil
        entry.playedBefore, entry.playedAfter = nil, nil
        entry.playedBeforeAt, entry.playedAfterAt = nil, nil
        entry.discrepancyReason = nil
    end
    entry.source, entry.lastSeen = source, time()
    rememberMailEligibility(entry)
    if iRC.InvalidateGuildMemberRow then iRC:InvalidateGuildMemberRow(name) end
end

local function storeWitness(name, tamperAt, witness, moneyBefore, moneyAfter, moneyBeforeAt, moneyAfterAt,
    playedBefore, playedAfter, playedBeforeAt, playedAfterAt, reason)
    local entry = entryFor(name)
    local incomingAt = tonumber(tamperAt) or 0
    if not entry or incomingAt <= 0 or incomingAt < (tonumber(entry.tamperAt) or 0) then return false end
    if incomingAt > (tonumber(entry.tamperAt) or 0) then
        archiveDiscrepancy(entry, entry)
        for _, field in ipairs(EVIDENCE_FIELDS) do entry[field] = nil end
    end
    -- Witness packets are negative evidence only. They never change progression
    -- eligibility and can never make a member clean or verified.
    entry.clean, entry.tamperAt = false, incomingAt
    entry.moneyBefore = tonumber(moneyBefore) or entry.moneyBefore
    entry.moneyAfter = tonumber(moneyAfter) or entry.moneyAfter
    entry.moneyBeforeAt = tonumber(moneyBeforeAt) or entry.moneyBeforeAt
    entry.moneyAfterAt = tonumber(moneyAfterAt) or entry.moneyAfterAt
    entry.playedBefore = tonumber(playedBefore) or entry.playedBefore
    entry.playedAfter = tonumber(playedAfter) or entry.playedAfter
    entry.playedBeforeAt = tonumber(playedBeforeAt) or entry.playedBeforeAt
    entry.playedAfterAt = tonumber(playedAfterAt) or entry.playedAfterAt
    entry.discrepancyReason = discrepancyReason(reason) or entry.discrepancyReason
    entry.witnessedBy, entry.witnessedAt = shortName(witness), time()
    rememberMailEligibility(entry)
    if iRC.InvalidateGuildMemberRow then iRC:InvalidateGuildMemberRow(name) end
    return true
end

local function storeOverride(name, verified, clean, stamp, source, direct)
    local entry = entryFor(name)
    if not entry or not stamp or stamp < 1 or stamp > time() + 300 then return false end
    local previous = hasAuthorizedOverride(entry) and entry.gmTimestamp or 0
    if stamp < previous then return false end
    if stamp == previous then
        if entry.gmVerified ~= verified or entry.gmClean ~= clean then return false end
        if direct then entry.directOverride, entry.overrideSource = true, source end
        rememberOverrideApproval(entry)
        if iRC.InvalidateGuildMemberRow then iRC:InvalidateGuildMemberRow(name) end
        return true
    end
    entry.gmVerified, entry.gmClean, entry.gmTimestamp = verified, clean, stamp
    entry.overrideSource, entry.directOverride = source, direct == true
    rememberOverrideApproval(entry)
    rememberMailEligibility(entry)
    if iRC.InvalidateGuildMemberRow then iRC:InvalidateGuildMemberRow(name) end
    return true
end

local function overridePayload(marker, entry)
    return marker .. entry.name .. "," .. wireBool(entry.gmVerified) .. "," .. wireBool(entry.gmClean) .. "," .. tostring(entry.gmTimestamp)
end

local function relayPayload(entry)
    return "R:" .. entry.name .. "," .. wireBool(entry.gmVerified) .. "," .. wireBool(entry.gmClean)
        .. "," .. tostring(entry.gmTimestamp) .. "," .. tostring(entry.overrideSource or "")
end

local function witnessPayload(entry)
    return table.concat({
        "W:" .. tostring(entry.name or ""), tostring(entry.tamperAt or 0),
        tostring(entry.moneyBefore or ""), tostring(entry.moneyAfter or ""),
        tostring(entry.moneyBeforeAt or ""), tostring(entry.moneyAfterAt or ""),
        tostring(entry.playedBefore or ""), tostring(entry.playedAfter or ""),
        tostring(entry.playedBeforeAt or ""), tostring(entry.playedAfterAt or ""),
        tostring(discrepancyReason(entry.discrepancyReason) or ""),
    }, ",")
end

local function discrepancyIsUnresolved(entry)
    local discrepancyAt = tonumber(entry and entry.tamperAt) or 0
    local decisionAt = tonumber(entry and entry.gmTimestamp) or 0
    return discrepancyAt > 0 and not (hasAuthorizedOverride(entry) and entry.gmClean == true and decisionAt > discrepancyAt)
end

local function queueWitnessRelay(name)
    if not iRC:HasGuildPermission("verification") or not iRC:IsRulesetBroadcaster() then return end
    local key = iRC:NormalizeName(name)
    if pendingWitnessRelays[key] then return end
    local token = {}
    pendingWitnessRelays[key] = token
    C_Timer.After(1.5 + math.random() * 2, function()
        if pendingWitnessRelays[key] ~= token then return end
        pendingWitnessRelays[key] = nil
        local entry = entryFor(name)
        if entry and discrepancyIsUnresolved(entry) then send(IRC_ROSTER, witnessPayload(entry)) end
    end)
end

local function queueRelay(name)
    local db, entry = connection(), entryFor(name)
    if not db or not entry or not entry.gmTimestamp then return end
    local key, guildKey = iRC:NormalizeName(name), db.key
    if pendingRelays[key] then return end
    local token = {}
    pendingRelays[key] = token
    C_Timer.After(1.5 + math.random() * 2, function()
        if pendingRelays[key] ~= token then return end
        pendingRelays[key] = nil
        local current = connection()
        if not current or current.key ~= guildKey then return end
        local row = current.guildFoundRoster[key]
        if row and hasAuthorizedOverride(row, current) and iRC:IsRulesetBroadcaster()
            and iRC:HasGuildPermission("verification")
            and iRC:GuildMemberHasPermission(row.overrideSource, "verification", current) then
            send(IRC_ROSTER, relayPayload(row))
        end
    end)
end

function Sync:RelayOverrides(targetName)
    if iRC:DeferLowTraffic("traffic:verification-overrides:" .. tostring(targetName or "guild"), function() Sync:RelayOverrides(targetName) end) then return false end
    local db = connection()
    if not db or not iRC:IsRulesetBroadcaster() or not iRC:HasGuildPermission("verification") then return false end
    local payload, sent = "R:", false
    local function flush()
        if #payload <= 2 then return end
        if send(IRC_ROSTER, payload, targetName) then sent = true end
        -- Relayed rows include their original source as a fifth field, so
        -- every chunk must retain the R: schema after a 255-byte split.
        payload = "R:"
    end
    local rows = {}
    for _, entry in pairs(db.guildFoundRoster or {}) do
        -- Legacy anonymous decisions cannot be republished as a new decision.
        if type(entry) == "table" and entry.name and hasAuthorizedOverride(entry, db)
            and iRC:GuildMemberHasPermission(entry.overrideSource, "verification", db)
            and iRC:IsGuildMemberName(entry.name) then
            rows[#rows + 1] = entry
        end
    end
    table.sort(rows, function(a, b) return iRC:NormalizeName(a.name) < iRC:NormalizeName(b.name) end)
    for _, entry in ipairs(rows) do
        local row = entry.name .. "," .. wireBool(entry.gmVerified) .. ","
            .. wireBool(entry.gmClean) .. "," .. tostring(entry.gmTimestamp) .. "," .. entry.overrideSource
        if #payload > 2 and #payload + #row + 1 > 255 then flush() end
        if #payload + #row + (#payload > 2 and 1 or 0) <= 255 then
            payload = payload .. (#payload > 2 and "," or "") .. row
        end
    end
    flush()
    return sent
end

function Sync:RelayWitnesses(targetName)
    if not targetName or not iRC:HasGuildPermission("verification")
        or not iRC:GuildMemberHasPermission(targetName, "verification") then return false end
    local localBroadcaster = iRC:IsRulesetBroadcaster()
    local targetBroadcaster = iRC.IsRulesetBroadcasterName and iRC:IsRulesetBroadcasterName(targetName)
    -- Ordinary officers upload to the elected broadcaster; the broadcaster
    -- then becomes the single source that hydrates other reviewing officers.
    if not localBroadcaster and not targetBroadcaster then return false end
    if iRC:DeferLowTraffic("traffic:verification-witnesses:" .. iRC:NormalizeName(targetName),
        function() Sync:RelayWitnesses(targetName) end) then return false end
    local db = connection()
    if not db then return false end
    local targetKey, now = iRC:NormalizeName(targetName), GetTime()
    if lastWitnessUpload[targetKey] and now - lastWitnessUpload[targetKey] < 60 then return false end
    lastWitnessUpload[targetKey] = now
    local rows = {}
    for _, entry in pairs(db.guildFoundRoster or {}) do
        if type(entry) == "table" and entry.name and discrepancyIsUnresolved(entry)
            and iRC:IsGuildMemberName(entry.name) then
            rows[#rows + 1] = entry
        end
    end
    table.sort(rows, function(a, b) return (tonumber(a.tamperAt) or 0) > (tonumber(b.tamperAt) or 0) end)
    local sent = false
    for index = 1, math.min(20, #rows) do
        if send(IRC_ROSTER, witnessPayload(rows[index]), targetName) then sent = true end
    end
    return sent
end

function Sync:SetOverride(name, verified, clean, goldOnly)
    if not iRC:HasGuildPermission("verification") or not connection() or not iRC:IsGuildMemberName(name) then return false end
    local memberLevel
    if GetNumGuildMembers and GetGuildRosterInfo then
        for index = 1, GetNumGuildMembers(true) do
            local memberName, _, _, level = GetGuildRosterInfo(index)
            if iRC:NormalizeName(memberName) == iRC:NormalizeName(name) then
                memberLevel = tonumber(level) or 0
                break
            end
        end
    end
    local progression = iRC:GetProgressionMode()
    local allowsEarlyVerification = progression == "GUILD_FOUND" or progression == "SELF_FOUND_OR_GUILD_FOUND"
    if not memberLevel or (not goldOnly and verified ~= nil and memberLevel < 60 and not allowsEarlyVerification) then
        iRC:Print(iRC:Text("RL_OVERRIDE_LEVEL_60_ONLY"))
        return false
    end
    if verified ~= nil and type(verified) ~= "boolean" or clean ~= nil and type(clean) ~= "boolean" then return false end
    local entry = entryFor(name)
    local review = clean == true and self:GetStatus(name)
    local reviewAt = review and review.playtimeReview and review.playtimeReview.at or 0
    local stamp = math.max(time(), (entry.gmTimestamp or 0) + 1, (entry.tamperAt or 0) + 1, reviewAt + 1)
    if not storeOverride(name, verified, clean, stamp, iRC:GetPlayerName(), true) then return false end
    send(IRC_ROSTER, overridePayload("G:", entry))
    iRC:Print(iRC:Text("RL_OVERRIDE_SAVED", entry.name))
    refresh()
    return true
end

function Sync:SetGoldOverride(name, clean)
    if clean ~= nil and type(clean) ~= "boolean" then return false end
    local entry = entryFor(name)
    if not entry then return false end
    -- A monitoring review must not alter an existing eligibility decision.
    local verified
    if hasAuthorizedOverride(entry) then verified = entry.gmVerified end
    return self:SetOverride(name, verified, clean, true)
end

function Sync:DescribeStatus(name, compact, status, goldOnly)
    if status == nil then status = self:GetStatus(name) end
    if not status then return iRC:Text("RL_STATUS_UNKNOWN") end
    local verified = status.verified == nil and "RL_STATUS_UNKNOWN" or (status.verified and "RL_VERIFIED" or "RL_UNVERIFIED")
    local clean = status.clean == nil and "RL_STATUS_UNKNOWN" or (status.clean and "RL_CLEAN" or "RL_FLAGGED")
    local text = goldOnly and iRC:Text("VERIFICATION_GOLD", iRC:Text(clean))
        or (iRC:Text(verified) .. " / " .. iRC:Text(clean))
    if not compact then
        local details = {}
        if status.source and status.source ~= "" then details[#details + 1] = iRC:Text("RL_REPORT_SOURCE", status.source) end
        if status.lastSeen and status.lastSeen > 0 then details[#details + 1] = iRC:Text("RL_LAST_REPORT", date("%Y-%m-%d %H:%M", status.lastSeen)) end
        if status.tamperAt and status.tamperAt > 0 then details[#details + 1] = iRC:Text("RL_DISCREPANCY_SEEN", date("%Y-%m-%d %H:%M", status.tamperAt)) end
        if status.discrepancyReason then details[#details + 1] = iRC:Text("RL_DISCREPANCY_REASON", status.discrepancyReason) end
        if status.witnessedBy then
            details[#details + 1] = iRC:Text("RL_DISCREPANCY_WITNESS", status.witnessedBy)
        end
        if status.gmTimestamp then
            details[#details + 1] = iRC:Text(status.directOverride and "RL_GM_DIRECT" or "RL_GM_RELAY")
            details[#details + 1] = iRC:Text("RL_DECISION_TIME", date("%Y-%m-%d %H:%M", status.gmTimestamp))
        end
        if #details > 0 then text = text .. "\n" .. table.concat(details, "\n") end
    end
    return text
end

-- Incoming and outgoing roster sync ----------------------------------------

function Sync:ReceiveRoster(message, sender, channel)
    if not connection() or not iRC:IsGuildMemberName(sender) or type(message) ~= "string" or #message > 255 then return end
    local marker, payload = message:sub(1, 2), message:sub(3)
    local fields = {}
    for value in (payload .. ","):gmatch("(.-),") do fields[#fields + 1] = value end
    if marker == "Q:" then
        if channel == "WHISPER" and payload == "" then self:Broadcast(sender) end
        return
    elseif marker == "E:" then
        if not receiveReviewEvidence(fields, sender) then return end
        if iRC.RecordRelayReceipt then iRC:RecordRelayReceipt("verificationEvidence", sender, sender) end
    elseif marker == "S:" then
        local name = fields[1]
        if iRC:NormalizeName(name) ~= iRC:NormalizeName(sender) then return end
        if (fields[2] ~= "0" and fields[2] ~= "1") or (fields[3] ~= "0" and fields[3] ~= "1") then return end
        local tamperAt = number(fields[4], time() + 300)
        if not tamperAt then return end
        local moneyBefore = number(fields[8], 1000000000000000)
        local moneyAfter = number(fields[9], 1000000000000000)
        local moneyBeforeAt = number(fields[10], time() + 300)
        local moneyAfterAt = number(fields[11], time() + 300)
        local playedBefore = number(fields[12], 1000000000)
        local playedAfter = number(fields[13], 1000000000)
        local playedBeforeAt = number(fields[14], time() + 300)
        local playedAfterAt = number(fields[15], time() + 300)
        storeSelf(name, readBool(fields[2]), readBool(fields[3]), tamperAt, "iRC", moneyBefore, moneyAfter,
            moneyBeforeAt, moneyAfterAt, playedBefore, playedAfter, playedBeforeAt, playedAfterAt, fields[16])
        if iRC.RecordRelayReceipt then iRC:RecordRelayReceipt("verification", sender, sender) end
        -- Confirm receipt only from a rank authorized to review verification.
        -- The reporting player does not see the discrepancy notice until this
        -- acknowledgement proves that an officer actually received the report.
        if tamperAt > 0 and iRC:HasGuildPermission("verification") and discrepancyIsUnresolved(entryFor(name)) then
            send(IRC_ROSTER, "A:" .. tostring(tamperAt), sender)
            queueWitnessRelay(name)
        end
        -- A member self-report is authoritative only for its raw evidence.
        -- Never accept embedded officer decisions from the subject itself;
        -- request the saved decision from the elected ruleset broadcaster.
        local embeddedStamp = number(fields[7], time() + 300)
        if embeddedStamp and embeddedStamp > 0 then
            iRC:DebugMsg("Ignored officer decision embedded in Guild Found self-report from "
                .. iRC:FormatPlayerName(sender) .. ".", 2)
        end
        queueRelay(name)
    elseif marker == "A:" then
        local acknowledgedAt = number(fields[1], time() + 300)
        local history = localHistory()
        local discrepancyAt = tonumber(history.moneyDiscrepancyAt) or 0
        if acknowledgedAt and acknowledgedAt > 0 and acknowledgedAt == discrepancyAt
            and iRC:GuildMemberHasPermission(sender, "verification")
            and tonumber(history.moneyDiscrepancySilentAt) ~= discrepancyAt
            and tonumber(history.moneyDiscrepancyNoticeAt) ~= discrepancyAt then
            local status = self:GetStatus(iRC:GetPlayerName())
            if not status or status.clean ~= true then
                history.moneyDiscrepancyNoticeAt = discrepancyAt
                -- The review decision can arrive after this receipt. A receipt
                -- confirms delivery, not the member's final monitoring status.
                iRC:Print(iRC:Text("RL_MONEY_DISCREPANCY"))
            end
        end
    elseif marker == "G:" then
        -- Direct decisions require live verification permission. The old
        -- anonymous O: relay cannot establish who originally made a decision.
        if not iRC:GuildMemberHasPermission(sender, "verification") then return end
        if #fields % 4 ~= 0 then return end
        for index = 1, #fields, 4 do
            local name, stamp = fields[index], number(fields[index + 3], time() + 300)
            if validBool(fields[index + 1]) and validBool(fields[index + 2]) and stamp
                and storeOverride(name, readBool(fields[index + 1]), readBool(fields[index + 2]), stamp,
                    sender, true) then
                pendingRelays[iRC:NormalizeName(name)] = nil
                if iRC.RecordRelayReceipt then
                    iRC:RecordRelayReceipt("verificationDecisions", sender, sender, stamp)
                end
            end
        end
    elseif marker == "R:" then
        -- The source field is only attribution. The actual sender needs
        -- verification permission even when elected to relay guild data.
        local authorizedSender = iRC:GuildMemberHasPermission(sender, "verification")
        if not authorizedSender then
            iRC:DebugMsg("Rejected Guild Found override relay from unauthorized member "
                .. iRC:FormatPlayerName(sender) .. ".", 2)
            return
        end
        if #fields % 5 ~= 0 then return end
        for index = 1, #fields, 5 do
            local name, stamp, source = fields[index], number(fields[index + 3], time() + 300), fields[index + 4]
            if validBool(fields[index + 1]) and validBool(fields[index + 2]) and stamp
                and iRC:GuildMemberHasPermission(source, "verification")
                and storeOverride(name, readBool(fields[index + 1]), readBool(fields[index + 2]), stamp, source, false) then
                pendingRelays[iRC:NormalizeName(name)] = nil
                if iRC.RecordRelayReceipt then iRC:RecordRelayReceipt("verificationDecisions", sender, source, stamp) end
            end
        end
    elseif marker == "W:" then
        -- An authorized officer may preserve evidence they already witnessed,
        -- but this packet cannot grant eligibility or clear a discrepancy.
        if not iRC:GuildMemberHasPermission(sender, "verification") or #fields ~= 11 then return end
        local name, tamperAt = fields[1], number(fields[2], time() + 300)
        if not tamperAt or tamperAt <= 0 then return end
        local stored = storeWitness(name, tamperAt, sender,
            number(fields[3], 1000000000000000), number(fields[4], 1000000000000000),
            number(fields[5], time() + 300), number(fields[6], time() + 300),
            number(fields[7], 1000000000), number(fields[8], 1000000000),
            number(fields[9], time() + 300), number(fields[10], time() + 300), fields[11])
        if stored and iRC.RecordRelayReceipt then iRC:RecordRelayReceipt("verificationWitness", sender, nil, tamperAt) end
        if stored and iRC:IsRulesetBroadcaster() then queueWitnessRelay(name) end
    else return end
    iRC:DebugMsg(iRC:Text("IRC_GF_SYNC_RECEIVED", IRC_ROSTER, sender), 3)
    refresh()
end

function Sync:RecordDeath(name)
    local db = connection()
    if not db or not iRC:IsGuildMemberName(name) then return false end
    local key, now = iRC:NormalizeName(name), time()
    if db.deathReports[key] and now - db.deathReports[key] < 30 then return false end
    db.deathReports[key] = now
    local race = iRC:GetGuildRace()
    if race == "" then local _, token = UnitRace("player"); race = iRC:NormalizeGuildRace(token) end
    db.raceDeaths[race] = (db.raceDeaths[race] or 0) + 1
    iRC:DebugMsg(iRC:Text("RL_DEATH_RECEIVED", name), 3)
    refresh()
    return true
end

function Sync:Broadcast(targetName)
    if iRC:DeferLowTraffic("traffic:guild-found-profile:" .. tostring(targetName or "guild"),
        function() Sync:Broadcast(targetName) end) then return false end
    local db = connection()
    if not db or not moneyReady then return end
    self:RefreshMoneyMonitoring()
    local now = GetTime()
    local broadcastKey = db.key .. ":" .. (targetName and iRC:NormalizeName(targetName) or "guild")
    if lastBroadcast[broadcastKey] and now - lastBroadcast[broadcastKey] < 5 then return end
    lastBroadcast[broadcastKey] = now
    local name = shortName(iRC:GetPlayerName())
    local verified, clean, tamperAt = self:GetLocalRawStatus()
    local history = localHistory()
    storeSelf(name, verified, clean, tamperAt, "iRC", history.moneyBeforeDiscrepancy, history.moneyAfterDiscrepancy,
        history.moneyBeforeDiscrepancyAt, history.moneyAfterDiscrepancyAt,
        history.playedBeforeDiscrepancy, history.playedAfterDiscrepancy,
        history.playedBeforeDiscrepancyAt, history.playedAfterDiscrepancyAt, history.discrepancyReason)
    if self:IsMoneyMonitoringActive() then
        local entry = entryFor(name)
        local msg = "S:" .. name .. "," .. wireBool(verified) .. "," .. wireBool(clean) .. "," .. tostring(tamperAt)
        if entry.gmTimestamp or entry.moneyBefore ~= nil or entry.moneyAfter ~= nil then
            -- Reserve the legacy override fields so older clients can still
            -- parse the following evidence, but never relay officer authority
            -- through a member-owned self-report.
            msg = msg .. ",-,-,0"
                .. "," .. tostring(entry.moneyBefore or "") .. "," .. tostring(entry.moneyAfter or "")
                .. "," .. tostring(entry.moneyBeforeAt or "") .. "," .. tostring(entry.moneyAfterAt or "")
                .. "," .. tostring(entry.playedBefore or "") .. "," .. tostring(entry.playedAfter or "")
                .. "," .. tostring(entry.playedBeforeAt or "") .. "," .. tostring(entry.playedAfterAt or "")
                .. "," .. tostring(discrepancyReason(entry.discrepancyReason) or "")
        end
        send(IRC_ROSTER, msg, targetName)
        sendReviewEvidence(name, history, db.key, targetName)
    end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_LEAVING_WORLD")
frame:RegisterEvent("PLAYER_GUILD_UPDATE")
frame:RegisterEvent("PLAYER_MONEY")
frame:RegisterEvent("PLAYER_LOGOUT")
frame:RegisterEvent("PLAYER_LEVEL_UP")
frame:RegisterEvent("UNIT_AURA")
frame:RegisterEvent("PLAYER_DEAD")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:RegisterEvent("MAIL_SHOW")
frame:RegisterEvent("MAIL_CLOSED")
frame:RegisterEvent("MERCHANT_SHOW")
frame:RegisterEvent("MERCHANT_CLOSED")
frame:RegisterEvent("TRADE_SHOW")
frame:RegisterEvent("TRADE_CLOSED")
frame:RegisterEvent("LOOT_OPENED")
frame:RegisterEvent("LOOT_CLOSED")
frame:RegisterEvent("QUEST_TURNED_IN")
frame:RegisterEvent("TIME_PLAYED_MSG")
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= iRC.Name then return end
        if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
            C_ChatInfo.RegisterAddonMessagePrefix(IRC_ROSTER)
        end
    elseif event == "PLAYER_LOGIN" then
        -- GetMoney can briefly expose an incomplete value while the character
        -- enters the world. Comparing at PLAYER_LOGIN produced a false gold
        -- discrepancy on every login for some clients.
        playedLoginUptime, playedLoginAt = GetTime and GetTime() or 0, time()
        moneyValidationAllowedAt = playedLoginUptime + 5
        Sync:RefreshMoneyMonitoring()
        C_Timer.After(5, function() Sync:RefreshMoneyMonitoring() end)
        C_Timer.After(iRC:GetStartupTrafficDelay(), function() Sync:Broadcast() end)
    elseif event == "PLAYER_ENTERING_WORLD" then
        moneyLeavingWorld = false
    elseif event == "PLAYER_LEAVING_WORLD" then
        -- The wallet can already be cleared during world teardown. Keep the
        -- last in-world checkpoint, including its original timestamp and seal.
        moneyLeavingWorld = true
    elseif event == "PLAYER_GUILD_UPDATE" then
        if ... ~= "player" then return end
        -- The connection module invalidates the old guild cache on this event.
        C_Timer.After(0, function() Sync:RefreshMoneyMonitoring() end)
    elseif event == "PLAYER_MONEY" then
        if not Sync:IsMoneyMonitoringActive() then Sync:StopMoneyMonitoring(); return end
        if moneyReady then
            Sync:SaveCurrentMoney(event)
        else
            iRC:DebugMsg(iRC:Text("GF_AUDIT_WAITING", event), 3)
            Sync:ValidateMoney()
        end
    elseif event == "PLAYER_LOGOUT" then
        moneyLeavingWorld = true
        if not Sync:IsMoneyMonitoringActive() then Sync:StopMoneyMonitoring(); return end
        local history = localHistory()
        if playedSampleGetTime and GetTime and tonumber(history.playedTotal) then
            history.playedExpectedAtExit = math.max(0, math.floor(history.playedTotal
                + math.max(0, GetTime() - playedSampleGetTime)))
            history.playedExpectedAtExitAt = time()
        end
        -- PLAYER_MONEY and the settled action handlers have already saved the
        -- balance. Reading GetMoney here can replace it with a teardown zero.
        iRC:DebugMsg(iRC:Text("GF_AUDIT_LOGOUT_KEPT", tostring(history.money),
            tostring(history.moneyLastLogReason or "NONE"), tostring(history.moneyLastLoggedAt or 0)), 3)
    elseif event == "MAIL_SHOW" or event == "MAIL_CLOSED"
        or event == "MERCHANT_SHOW" or event == "MERCHANT_CLOSED"
        or event == "TRADE_SHOW" or event == "TRADE_CLOSED"
        or event == "LOOT_OPENED" or event == "LOOT_CLOSED" then
        Sync:SaveCurrentMoney(event)
        if event == "MAIL_CLOSED" or event == "MERCHANT_CLOSED" or event == "TRADE_CLOSED"
            or event == "LOOT_CLOSED" then
            C_Timer.After(0.5, function() Sync:SaveCurrentMoney(event .. "_SETTLED") end)
        end
    elseif event == "QUEST_TURNED_IN" then
        Sync:SaveCurrentMoney(event)
        C_Timer.After(1, function() Sync:SaveCurrentMoney("QUEST_TURNED_IN_SETTLED") end)
    elseif event == "TIME_PLAYED_MSG" then
        if not playedRequestToken then
            local age = playedLastRequestAt and GetTime and math.max(0, math.floor(GetTime() - playedLastRequestAt))
            iRC:DebugMsg("/played reply arrived without a pending iRC request; last iRC request: "
                .. (age and (age .. " seconds ago") or "none this session") .. ".", 3)
            return
        end
        local token = playedRequestToken
        local monitoringActive = Sync:IsMoneyMonitoringActive()
        iRC:DebugMsg("/played reply arrived while iRC request #" .. token.id .. " was pending ("
            .. playedRequestAge(token) .. " seconds; monitoring "
            .. (monitoringActive and "active" or "inactive") .. ").", 3)

        if token.stopped or not monitoringActive or not moneyReady then
            local retryAfterStoppedRequest = token.stopped and monitoringActive and moneyReady
            if not monitoringActive then Sync:StopMoneyMonitoring() end
            playedRequestToken = nil
            C_Timer.After(0, function()
                if not playedRequestToken then restorePlayedChatFrames() end
                if retryAfterStoppedRequest then Sync:RequestHiddenTimePlayed() end
            end)
            return
        end
        local totalPlayed, levelPlayed = ...
        local currentPlayed = not iRC:HasSecretValues(totalPlayed, levelPlayed) and number(totalPlayed, 1000000000)
        if not currentPlayed then
            playedRequestToken = nil
            C_Timer.After(0, function() if not playedRequestToken then restorePlayedChatFrames() end end)
            return
        end
        local history, now = localHistory(), time()
        local db = connection()
        local guildKey = db and db.key
        if history.playtimeGuildKey ~= guildKey then
            history.playtimeGuildKey, history.playtimeReview, history.playtimeObservation = guildKey, nil, nil
        end
        local expected = tonumber(history.playedExpectedAtExit)
        local referenceAt = tonumber(history.playedExpectedAtExitAt)
        local previousPlayed = tonumber(history.playedTotal)
        local previousAt = tonumber(history.playedRecordedAt)
        local uptime = GetTime()
        if playedSampleGetTime and previousPlayed and previousAt and previousAt <= now then
            expected, referenceAt = previousPlayed + math.floor(math.max(0, uptime - playedSampleGetTime)), previousAt
        elseif expected and referenceAt and playedLoginAt and referenceAt <= playedLoginAt then
            expected = expected + math.floor(math.max(0, uptime - playedLoginUptime))
        else
            expected, referenceAt = nil, nil
        end
        local reviewRecorded = false
        local rollback = playedContinuityEligible and previousPlayed and previousAt and previousAt <= now
            and currentPlayed + 5 < previousPlayed
        if playedContinuityEligible and expected and currentPlayed > expected + PLAYED_GAP_TOLERANCE then
            history.playtimeReview = { kind = "PLAYED_GAP", expected = expected, actual = currentPlayed,
                referenceAt = referenceAt, at = now }
            reviewRecorded = true
        end
        if playedContinuityEligible and previousPlayed and previousAt and previousAt <= now then
            local observation
            if rollback then
                observation = "PLAYED_ROLLBACK"
            elseif not expected and now - previousAt > PLAYED_CHECK_INTERVAL then
                observation = "PLAYED_STALE"
            end
            if observation then
                history.playtimeObservation = { kind = observation, expected = previousPlayed, actual = currentPlayed,
                    referenceAt = previousAt, at = now }
                reviewRecorded = true
            end
        end
        -- Keep the last good baseline so a normal reading after a rollback
        -- cannot look like unexplained playtime gained from the lower value.
        if not rollback then
            history.playedExpectedAtExit, history.playedExpectedAtExitAt = nil, nil
            history.playedTotal = currentPlayed
            history.playedLevel = math.max(0, math.floor(tonumber(levelPlayed) or 0))
            history.playedRecordedAt = now
            playedSampleGetTime = uptime
        end
        history.moneyMonitoringPausedAt = nil
        playedContinuityEligible = true
        resumedMonitoring = false
        playedRequestToken = nil
        C_Timer.After(0, function() if not playedRequestToken then restorePlayedChatFrames() end end)
        if sampleAuctionEvidence() or reviewRecorded then
            Sync:Broadcast()
            C_Timer.After(6, function() Sync:Broadcast() end)
        end
    elseif event == "UNIT_AURA" or event == "PLAYER_LEVEL_UP" then
        if event == "UNIT_AURA" and ... ~= "player" then return end
        Sync:ObserveSelfFound()
        Sync:RefreshMoneyMonitoring()
    elseif event == "PLAYER_DEAD" then
        Sync:RecordDeath(iRC:GetPlayerName())
    elseif event == "CHAT_MSG_ADDON" then
        local prefix, msg, channel, sender = ...
        if iRC:HasSecretValues(prefix, msg, channel, sender) then return end
        if (channel ~= "GUILD" and channel ~= "WHISPER") or type(msg) ~= "string" or #msg > 255 then return end
        if iRC:NormalizeName(sender) == iRC:NormalizeName(iRC:GetPlayerName()) then return end
        if prefix == IRC_ROSTER then
            if not iRC:AcceptIncomingAddonTraffic(prefix, msg, channel, sender, "race-locked") then return end
            if iRC:QueuePerformanceIncoming(msg, function() Sync:ReceiveRoster(msg, sender, channel) end) then return end
            Sync:ReceiveRoster(msg, sender, channel)
        end
    end
end)
