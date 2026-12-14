-- Run from the addon directory. No game, network or saved-variable writes.
local now, player = 1800000000, "Crasjin"
local roster = {
    { name = "Crasjin", rank = 5, online = true },
    { name = "Aleader", rank = 0, online = true },
    { name = "Aofficer", rank = 1, online = true },
    { name = "Zofficer", rank = 1, online = true },
    { name = "Member", rank = 2, online = true },
    { name = "Jujukhan", rank = 5, online = true },
}
local frames, messages, debugMessages = {}, {}, {}
function time() return now end
function GetTime() return now end
function GetBuildInfo() return "1.15.9", "1", "", 11509 end
function GetRealmName() return "Soulseeker" end
function GetUnitName() return player .. "-Soulseeker" end
function UnitName() return player end
function UnitGUID() return "Player-1-" .. player end
function UnitLevel() return 10 end
function UnitRace() return "Troll", "Troll" end
function UnitClass() return "Warrior", "WARRIOR" end
function GetNumGuildMembers() return #roster end
function GetGuildRosterInfo(index)
    local row = roster[index]
    return row.name .. "-Soulseeker", "Rank", row.rank, row.level or 10, "Warrior", row.zone, nil, nil, row.online, nil, "WARRIOR", nil, nil, nil, nil, nil, row.guid or ("Player-1-" .. row.name)
end
function GetGuildInfo()
    for _, row in ipairs(roster) do if row.name == player then return "Darkspear Tribe", "Rank", row.rank end end
end
function CreateFrame()
    local frame = { RegisterEvent = function() end, SetScript = function(self, event, callback) self[event] = callback end }
    frames[#frames + 1] = frame
    return frame
end
local addon = {}
function LibStub() return { NewAddon = function() return addon end } end
C_ChatInfo = { SendAddonMessage = function(...) messages[#messages + 1] = { ... }; return 0 end }
local private = {}
assert(loadfile("iRC_Core.lua"))("iRC", private)
assert(loadfile("Localization/enUS.lua"))("iRC", private)
assert(loadfile("iRC_Guild.lua"))("iRC", private)
local guildFrame = frames[#frames]
assert(loadfile("iRC_Connection.lua"))("iRC", private)
local connectionFrame, iRC = frames[#frames], private.iRC
local originalSecretChecker = issecretvalue
local originalUnitAffectingCombat, originalInCombatLockdown = UnitAffectingCombat, InCombatLockdown
local secretCombatState = {}
issecretvalue = function(value) return value == secretCombatState end
UnitAffectingCombat, InCombatLockdown = function() return false end, function() return false end
assert(not iRC:IsCombatTrafficBlocked(), "clear combat APIs allow normal traffic")
UnitAffectingCombat = function() return secretCombatState end
assert(iRC:IsCombatTrafficBlocked(), "a secret combat result blocks protected traffic")
UnitAffectingCombat = function() error("protected combat API") end
assert(iRC:IsCombatTrafficBlocked(), "a failed combat query blocks protected traffic")
issecretvalue = originalSecretChecker
UnitAffectingCombat, InCombatLockdown = originalUnitAffectingCombat, originalInCombatLockdown
local originalGameTocVersion = iRC.GameTocVersion
iRC.GameTocVersion = 16001
assert(iRC:IsTestAdminName("Crasling Mordaine"), "the configured full character name is a test admin")
assert(iRC:IsTestAdminName("Crasling-Mordaine"), "Forever's transported full-name form is accepted")
assert(iRC:IsTestAdminName("Crasling Veyrath"), "the second configured full character name is a test admin")
assert(iRC:IsTestAdminName("Crasling-Veyrath"), "the second Forever transport name is accepted")
assert(iRC:IsTestAdminName("Crasling Vaelanar"), "the third configured full character name is a test admin")
assert(iRC:IsTestAdminName("Crasling-Vaelanar"), "the third Forever transport name is accepted")
assert(iRC:IsTestAdminName("Crasling Moohorn"), "the fourth configured full character name is a test admin")
assert(iRC:IsTestAdminName("Crasling-Moohorn"), "the fourth Forever transport name is accepted")
assert(not iRC:IsTestAdminName("Someone Moohorn"), "the new last name does not grant another first name access")
assert(not iRC:IsTestAdminName("Crasling Mawthorne"), "the previous full character name is not a test admin")
assert(not iRC:IsTestAdminName("Crasling Soulseeker"), "another Crasling last name is not a test admin")
assert(not iRC:IsTestAdminName("Someone Mordaine"), "another Mordaine first name is not a test admin")
assert(not iRC:IsTestAdminName("Crasling *"), "wildcard syntax does not grant test-admin access")
iRC.GameTocVersion = originalGameTocVersion
iRC.TestAdminName = "Crasjin-Soulseeker"
iRCDB, iRCCharDB = {}, {}
iRC.Frame.OnEvent(nil, "ADDON_LOADED", "iRC")
local db = iRC:GetConnection()
db.active = true
db.rulesBootstrap, db.rulesEstablished = nil, true
db.activationTimestamp, db.activationSource = now, "Aleader-Soulseeker"
iRC.ConnectionSessionStartedAt = now - 1000
db.rules.raceLock = true
function iRC:DebugMsg(message) debugMessages[#debugMessages + 1] = message end
function iRC:GetSelfFoundEvidence() return { status = "UNVERIFIED" } end

local beforeOversizedSend = #messages
assert(not iRC:SendAddonTraffic(iRC.Prefix, string.rep("x", 256), "GUILD"), "oversized addon traffic is rejected")
assert(#messages == beforeOversizedSend, "oversized addon traffic never reaches the WoW API")

-- A newly installed inactive client must receive a direct bootstrap response.
player = "Aleader"
local beforeBootstrap = #messages
connectionFrame.OnEvent(nil, "CHAT_MSG_ADDON", iRC.Prefix, "GUILD_ACTIVATION_REQUEST\t10", "GUILD", "Member-Soulseeker")
assert(#messages == beforeBootstrap + 12, "GM sends activation, rules, contacts, current permission packets and a presence request")
assert(messages[beforeBootstrap + 1][2] == "GUILD_ACTIVATION\t10\t1\t" .. now .. "\tAleader-Soulseeker", "bootstrap carries the activation timestamp and author")
assert(messages[beforeBootstrap + 1][3] == "WHISPER" and messages[beforeBootstrap + 1][4] == "Member-Soulseeker", "activation targets requester")
assert(messages[beforeBootstrap + 2][2]:match("^RULES\t10\t"), "bootstrap includes current rules")
assert(messages[beforeBootstrap + 2][3] == "WHISPER" and messages[beforeBootstrap + 2][4] == "Member-Soulseeker", "rules target requester")
assert(#messages[beforeBootstrap + 2][2] <= 255, "core rules fit WoW's addon-message limit")
local ruleParts = {}
for value in (messages[beforeBootstrap + 2][2] .. "\t"):gmatch("(.-)\t") do ruleParts[#ruleParts + 1] = value end
local gmRulesTimestamp, gmRulesSource = ruleParts[14], ruleParts[15]
assert(gmRulesTimestamp and gmRulesSource == "Aleader-Soulseeker", "GM authors the rules timestamp and source")
assert(ruleParts[13] == "", "core rules leave guild contacts to their dedicated packet")
assert(messages[beforeBootstrap + 3][2]:match("^GUILD_CONTACTS\t10\t"), "guild contacts use their dedicated packet")
for offset, kind in ipairs({ "GUILD_MASTER_RANK", "RANK_PERMISSIONS", "ROSTER_HISTORY_PERMISSION",
    "MEMBER_REMOVAL_PERMISSION", "IDENTITY_PERMISSION", "RANK_MANAGEMENT_PERMISSION", "RECRUITMENT_PERMISSION" }) do
    assert(messages[beforeBootstrap + 3 + offset][2]:match("^" .. kind .. "\t10\t"), "bootstrap includes " .. kind)
end
assert(messages[beforeBootstrap + 12][2] == "PRESENCE_REQUEST\t10\tREQUEST", "bootstrap asks the member to return HELLO")
for index = beforeBootstrap + 1, #messages do
    assert(messages[index][3] == "WHISPER" and messages[index][4] == "Member-Soulseeker", "every bootstrap packet targets its requester")
end
local beforeImmediateRule = #messages
iRC.LowTrafficMode = true
assert(iRC:SetConnectionRule("guildMapEnabled", true), "Guild Master can change an active rule")
iRC.LowTrafficMode = false
assert(#messages > beforeImmediateRule and messages[beforeImmediateRule + 1][2]:match("^RULES\t10\t"),
    "an active rule change broadcasts immediately during low-traffic mode")
local latestRuleParts = {}
for value in (messages[beforeImmediateRule + 1][2] .. "\t"):gmatch("(.-)\t") do latestRuleParts[#latestRuleParts + 1] = value end
gmRulesTimestamp, gmRulesSource = latestRuleParts[14], latestRuleParts[15]
local beforeDirectHello = #messages
connectionFrame.OnEvent(nil, "CHAT_MSG_ADDON", iRC.Prefix, "PRESENCE_REQUEST\t10\tREQUEST", "WHISPER", "Member-Soulseeker")
assert(#messages == beforeDirectHello + 1 and messages[#messages][2]:match("^HELLO\t10\t"), "presence request returns HELLO")
assert(messages[#messages][3] == "WHISPER" and messages[#messages][4] == "Member-Soulseeker", "presence response targets the requester directly")

local acknowledgedViolation
function iRC:MarkGroupViolationReported(violationId) acknowledgedViolation = violationId end
connectionFrame.OnEvent(nil, "CHAT_MSG_ADDON", iRC.Prefix,
    "GROUP_VIOLATION_ACK\t10\tordinary-member-ack", "WHISPER", "Member-Soulseeker")
assert(acknowledgedViolation == nil, "ordinary guild members cannot acknowledge officer incidents")
connectionFrame.OnEvent(nil, "CHAT_MSG_ADDON", iRC.Prefix,
    "GROUP_VIOLATION_ACK\t10\tauthorized-officer-ack", "WHISPER", "Aofficer-Soulseeker")
assert(acknowledgedViolation == "authorized-officer-ack", "presence-authorized officers can acknowledge incidents")

-- Rules and activation bootstrap fall through every guild rank. The lowest
-- online rank index with a fresh iRC client is authoritative.
roster[2].online = false
iRC:InvalidateGuildRosterSnapshot()
player = "Aofficer"
assert(iRC:IsRulesetBroadcaster(), "rank 1 takes over rules while the GM client is unavailable")
roster[3].online, roster[4].online = false, false
iRC:InvalidateGuildRosterSnapshot()
player = "Member"
assert(iRC:IsRulesetBroadcaster(), "an ordinary member relays rules when no higher-rank iRC client is available")
-- The relay holds the exact rules previously authored by the Guild Master.
connectionFrame.OnEvent(nil, "CHAT_MSG_ADDON", iRC.Prefix,
    messages[beforeImmediateRule + 1][2], "WHISPER", "Aleader-Soulseeker")
local beforeMemberBootstrap = #messages
connectionFrame.OnEvent(nil, "CHAT_MSG_ADDON", iRC.Prefix, "GUILD_ACTIVATION_REQUEST\t10", "GUILD", "Jujukhan-Soulseeker")
assert(#messages == beforeMemberBootstrap + 3, "highest available ordinary rank bootstraps a new member with activation, rules and presence")
local relayedParts = {}
for value in (messages[beforeMemberBootstrap + 2][2] .. "\t"):gmatch("(.-)\t") do relayedParts[#relayedParts + 1] = value end
local relayedTimestamp, relayedSource = relayedParts[14], relayedParts[15]
assert(relayedTimestamp == gmRulesTimestamp and relayedSource == gmRulesSource, "lower ranks relay the original GM timestamp and source unchanged")
roster[2].online, roster[3].online, roster[4].online = true, true, true
iRC:InvalidateGuildRosterSnapshot()
player = "Crasjin"

local function profile(name, age, override)
    db.members[iRC:NormalizeName(name)] = { name = name, addonVersion = "0.2.4", lastSeen = now - (age or 0), testGuildMasterOverride = override }
end
local function expectLeader(name)
    iRC:InvalidateGuildRosterSnapshot()
    local elected, actual = iRC:IsPresenceNotificationLeader()
    assert(actual == name .. "-Soulseeker", "unexpected leader: " .. tostring(actual))
    assert(elected == (player == name), "clients must agree on the same winner")
end

assert(not iRC:IsPresenceNotificationLeader(), "ordinary member cannot notify")
local selfPermissionKey = iRC:NormalizeName(iRC:GetPlayerName())
local permissionTestProfiles = db.members
db.members = {}
db.memberPermissions[selfPermissionKey] = { permissions = { presence = true } }
assert(iRC:IsPresenceNotificationLeader(), "an explicit guild permission still allows a lower-rank notifier")
local nativeGuildInfo = GetGuildInfo
function GetGuildInfo() local guild, rank = nativeGuildInfo(); return guild, rank, nil end
assert(iRC:IsPresenceNotificationLeader(), "a missing native rank falls back to the real roster rank")
GetGuildInfo = nativeGuildInfo
db.memberPermissions[selfPermissionKey] = nil
db.members = permissionTestProfiles
iRC:CheckPresenceMismatches()
assert(debugMessages[#debugMessages] == iRC:Text("PRESENCE_NOTIFICATION_INELIGIBLE"), "do not claim another leader when local rank is ineligible")
iRC:GetSettings().testGuildMasterOverride = true
assert(iRC:IsTestAdminGuildMaster())
iRC:GetSettings().suppressPresenceWarnings = true
local debugBeforeSuppressedCheck = #debugMessages
iRC:CheckPresenceMismatches()
assert(#debugMessages == debugBeforeSuppressedCheck, "suppressed test clients stop presence checks without misleading debug output")
iRC:GetSettings().suppressPresenceWarnings = false
assert(not iRC:IsPresenceNotificationLeader(), "test GM cannot become the officer notification leader")
profile("Member", 0, true)
assert(not iRC:IsPresenceNotificationLeader(), "a member cannot elect another fake officer")
profile("Aleader")
assert(not iRC:IsPresenceNotificationLeader(), "ordinary members never send officer notifications")
iRC:CheckPresenceMismatches()
assert(debugMessages[#debugMessages] == iRC:Text("PRESENCE_NOTIFICATION_INELIGIBLE"), "test GM remains ineligible for officer notifications")
now = now + 200
profile("Aleader", 136)
assert(not iRC:IsPresenceNotificationLeader()) -- Expired iRC profile cannot qualify.
profile("Aleader", 201)
assert(not iRC:IsPresenceNotificationLeader()) -- Previous-session profile must not qualify.
profile("Aleader", -1)
assert(not iRC:IsPresenceNotificationLeader()) -- Future timestamps cannot qualify.
profile("Aleader")
roster[2].online = false
assert(not iRC:IsPresenceNotificationLeader()) -- Offline GM cannot qualify even with fresh iRC data.
roster[2].online = true
db.members.aleader = nil

-- Actual HELLO serialization/deserialization conveys enabled AND disabled
-- test admin state, so peers use the same effective role as the test client.
iRC:SendHello()
local packet = messages[#messages]
db.members.crasjin = nil
connectionFrame.OnEvent(nil, "CHAT_MSG_ADDON", packet[1], packet[2], "GUILD", "Crasjin-Soulseeker")
assert(db.members.crasjin == nil, "self-sent guild packets are ignored")
player = "Zofficer"
connectionFrame.OnEvent(nil, "CHAT_MSG_ADDON", packet[1], packet[2], "GUILD", "Crasjin-Soulseeker")
assert(db.members.crasjin.testGuildMasterOverride == true)
expectLeader("Zofficer") -- Test GM data never displaces a real officer.
player = "Crasjin"
iRC:GetSettings().testGuildMasterOverride = false
iRC:SendHello()
packet = messages[#messages]
db.members.crasjin = nil
player = "Zofficer"
connectionFrame.OnEvent(nil, "CHAT_MSG_ADDON", packet[1], packet[2], "GUILD", "Crasjin-Soulseeker")
assert(db.members.crasjin.testGuildMasterOverride == false)
expectLeader("Zofficer")
profile("Jujukhan")
expectLeader("Zofficer") -- An ordinary member cannot gain authority by name.
roster[6].online = false
expectLeader("Zofficer")
profile("Aofficer"); profile("Zofficer")
expectLeader("Aofficer")
player = "Aofficer"
expectLeader("Aofficer") -- Exactly the same result on the other officer client.
local beforeRoutinePoll = #messages
player = "Zofficer"
assert(not iRC:PollGuildPresence() and #messages == beforeRoutinePoll,
    "another eligible officer does not start a duplicate automatic presence poll")
assert(iRC:RequestGuildPresence(false) and #messages == beforeRoutinePoll + 1,
    "a non-leading officer can still request profiles explicitly")
player = "Aofficer"
assert(iRC:PollGuildPresence() and #messages == beforeRoutinePoll + 2,
    "the elected officer sends the routine guild presence poll")
assert(messages[#messages][3] == "GUILD" and messages[#messages][2] == "PRESENCE_REQUEST\t10\tOFFICER_POLL\t",
    "routine polling retains the established guild packet format")
assert(not iRC:PollGuildPresence() and #messages == beforeRoutinePoll + 2,
    "the elected officer still observes the existing polling cooldown")

db.active = false
assert(not iRC:IsPresenceNotificationLeader(), "inactive guild never elects a notifier")

-- Exercise actual guild roster -> Race Overview with offline characters whose
-- races are unavailable, duplicate rows and a departed member.
function iRC:GetGuildDirectoryScope() return "s-18-3-10-0-pve" end
function wipe(value) for key in pairs(value) do value[key] = nil end; return value end
assert(loadfile("iRC_RaceGrid.lua"))("iRC", private)
db.active, player = true, "Crasjin"
roster[2].online, roster[3].online, roster[6].online = false, false, false
db.members = {
    aleader = { name = "Aleader", lastSeen = now - 5000 },
    departed = { name = "Departed", lastSeen = now },
}
roster[#roster + 1] = roster[2] -- Same character must still only count once.
iRC:InvalidateGuildRosterSnapshot()
iRC:InvalidateGuildMemberRows()
local group = assert(iRC.RaceGrid:BuildOwnGuildReports()[1])
assert(group.members == 6 and group.activePlayers == 3 and group.verifiedMembers == 1,
    string.format("guild snapshot totals: %s/%s/%s", group.members, group.activePlayers, group.verifiedMembers))
assert(group.averageLevel == 10, "averages use the same participant population")
local classTotal = 0; for _, count in pairs(group.classes) do classTotal = classTotal + count end
assert(classTotal == 6, "class breakdown uses the full guild roster")
local raceTotal = 0; for _, count in pairs(group.races) do raceTotal = raceTotal + count end
assert(raceTotal == group.members and (group.races.UNKNOWN or 0) > 0,
    "race counts use unique roster members and retain unavailable races as unknown")
roster[1].level, roster[5].level = 60, 59
iRC:InvalidateGuildRosterSnapshot()
iRC:InvalidateGuildMemberRows()
iRC.RaceGrid:MarkLocalReportDirty()
local maxLevelGroup = assert(iRC.RaceGrid:BuildOwnGuildReports()[1])
assert(maxLevelGroup.membersLevel60 == 1 and maxLevelGroup.activeLevel60 == 1,
    "leaderboard max-level activity counts level 60 and excludes level 59")
assert(iRC:GetMemberVerification("Aofficer", false).state == "offline", "live verification behavior remains unchanged")
db.members.member = { name = "Member", guid = "Player-1-Member", race = "Troll", lastSeen = now, addonVersion = "0.2.4" }
iRC:InvalidateGuildMemberRows("Member")
local sourceRows = iRC:GetGuildRosterRows()
local sourced
for _, row in ipairs(sourceRows) do if iRC:NormalizeName(row.name) == "member" then sourced = row break end end
assert(sourced and sourced.profile and sourced.source == "iRC", "fresh iRC is the member's only addon source")
db.members.member.lastSeen = now - 91
iRC:InvalidateGuildMemberRows()
sourceRows = iRC:GetGuildRosterRows()
for _, row in ipairs(sourceRows) do if iRC:NormalizeName(row.name) == "member" then sourced = row break end end
assert(sourced and sourced.profile and sourced.source == "iRC" and sourced.verification.state == "stale",
    "expired iRC presence remains stale until another iRC response arrives")
db.members.member = { name = "Member", guid = "Player-OLD-Member", race = "Troll", lastSeen = now }
db.guildFoundRoster = { member = { source = "RaceLocked", lastSeen = now } }
iRC:InvalidateGuildMemberRows()
local identityRows = iRC:GetGuildRosterRows()
local recreated
for _, row in ipairs(identityRows) do if iRC:NormalizeName(row.name) == "member" then recreated = row break end end
assert(recreated and not recreated.profile and recreated.verification.state == "missing", "same-name character with a new GUID cannot inherit cached verification")
assert(db.members.member == nil and db.guildFoundRoster.member == nil, "all name-keyed identity caches are cleared after a GUID change")
assert(db.newMemberChecks["guid:Player-1-Member"], "a recreated character receives a new GUID-scoped confirmation check")
print("Race Overview population tests passed: iRC verification, offline/unknown race, duplicate rows, departed members and identity reset protection.")
print("Presence leader tests passed: iRC-only officers, test overrides, fresh/session/offline checks, deterministic election and profile wire round trip.")

-- Large-guild regression: one roster read per member, constant connection
-- lookups, and explicit invalidation when incoming member data changes.
assert(loadfile("iRC_RaceLockedSync.lua"))("iRC", private)
roster, db.members, db.guildFoundRoster = {}, {}, {}
iRC:InvalidateGuildRosterSnapshot()
for index = 1, 1000 do
    local name = index == 1 and "Crasjin" or string.format("Member%04d", index)
    local key = iRC:NormalizeName(name)
    roster[index] = { name = name, rank = 5, online = index % 2 == 0 or index == 1 }
    if index % 3 == 0 then db.members[key] = { name = name, race = "Troll", lastSeen = now } end
    if index % 7 == 0 then db.guildFoundRoster[key] = { source = "RaceLocked", lastSeen = now, verified = true, clean = true } end
end
local getConnection, getRoster = iRC.GetConnection, GetGuildRosterInfo
local connectionReads, rosterReads = 0, 0
function iRC:GetConnection() connectionReads = connectionReads + 1; return getConnection(self) end
function GetGuildRosterInfo(index) rosterReads = rosterReads + 1; return getRoster(index) end
local rosterRows = iRC:GetGuildRosterRows()
assert(#rosterRows == 1000 and rosterReads == 1000 and connectionReads <= 3, "large roster must use constant connection lookups")
assert(iRC:GetGuildRosterRows() == rosterRows and rosterReads == 1000, "unchanged guild rows are reused without another roster pass")
local connectionReadsBeforeRefresh = connectionReads
iRC:InvalidateGuildRosterSnapshot()
assert(iRC:GetGuildRosterRows() == rosterRows and rosterReads == 2000
    and connectionReads <= connectionReadsBeforeRefresh + 3,
    "an identical native roster refresh reuses all enriched member rows")
local priorChangedRow, priorUntouchedRow = rosterRows[2], rosterRows[3]
db.members.member0002 = { name = "Member0002", race = "Troll", lastSeen = now }
iRC:InvalidateGuildMemberRow("Member0002")
local refreshed = iRC:GetGuildRosterRows()
assert(refreshed[2].verification.state == "verified", "next pass sees newly received iRC presence immediately")
assert(refreshed == rosterRows and refreshed[2] == priorChangedRow and refreshed[3] == priorUntouchedRow,
    "a member update overwrites its existing row without replacing other rows")
local expiringRow = refreshed[6]
assert(expiringRow.verification.state == "verified", "fresh iRC member starts verified")
now = now + 91
local expiredRows = iRC:GetGuildRosterRows()
assert(expiredRows == rosterRows and expiredRows[6] == expiringRow and expiredRows[6].verification.state == "stale",
    "presence expiry updates the affected row in place")
assert(rosterReads == 2000 and expiredRows[3] == priorUntouchedRow,
    "presence expiry does not rebuild the roster or unrelated offline rows")
print("Large-guild test passed: 1000 members, " .. (connectionReads / 2) .. " connection lookup(s) per pass.")

do
    local revision = iRC:GetGuildRosterRevision()
    roster[2].zone, roster[3].zone = "Durotar", "Orgrimmar"
    iRC:InvalidateGuildRosterSnapshot()
    local snapshot, rosterChanged, zonesChanged = iRC:GetGuildRosterSnapshot()
    assert(snapshot[2].zone == "Durotar" and snapshot[3].zone == nil,
        "only online members expose their current zone")
    assert(zonesChanged and not rosterChanged and iRC:GetGuildRosterRevision() == revision
        and iRC:GetGuildRosterRows() == rosterRows and priorChangedRow.zone == "Durotar",
        "a zone-only roster change updates the cached row without invalidating the roster")

    local restrictedZone, oldSecretChecker = {}, issecretvalue
    issecretvalue = function(value) return rawequal(value, restrictedZone) end
    roster[2].zone = restrictedZone
    iRC:InvalidateGuildRosterSnapshot()
    assert(iRC:GetGuildRosterRows()[2].zone == nil, "restricted roster zones are never shown or cached")
    issecretvalue = oldSecretChecker

    local renders, uiBefore = 0, iRC.MainUI
    iRC.MainUI = {
        frame = { category = "Guild Members", IsShown = function() return true end },
        RenderMemberRows = function() renders = renders + 1 end,
    }
    local readsBefore = rosterReads
    guildFrame:OnEvent("ZONE_CHANGED_NEW_AREA")
    iRC.MainUI.frame.category = "Guild Overview"
    guildFrame:OnEvent("ZONE_CHANGED_NEW_AREA")
    assert(renders == 1 and rosterReads == readsBefore,
        "changing zone refreshes the visible member list without rereading the roster")
    iRC.MainUI = uiBefore
end

-- Test the real visible-row renderer with lightweight WoW frame mocks.
unpack = table.unpack
local methods = {}
local function widget()
    return setmetatable({}, { __index = function(_, key)
        if methods[key] then return methods[key] end
        if key:match("^[A-Z]") and not key:match("^On") then return function() end end
    end })
end
function methods:CreateFontString() return widget() end
function methods:CreateTexture() return widget() end
function methods:SetText(value) self.text = value end
function methods:SetHeight(value) self.height = value end
function methods:GetText() return self.text or "" end
function methods:Show() self.shown = true end
function methods:Hide() self.shown = false end
function methods:SetScript(event, callback) self[event] = callback end
function CreateFrame() return widget() end
assert(loadfile("iRC_ConnectionDashboard.lua"))("iRC", private)
local dashboard, offset, shown = iRC.ConnectionDashboard, 0, true
local view = { rows = {}, rowData = {}, content = widget(), scroll = {
    GetVerticalScroll = function() return offset end, GetHeight = function() return 360 end,
}, IsShown = function() return shown end }
setmetatable(view.scroll, getmetatable(widget()))
dashboard.frame = view
for index = 1, 1000 do view.rowData[index] = { values = { tostring(index), "", "", "", "" } } end
dashboard:RenderVisibleRows()
assert(#view.rows == 9 and view.rows[1].columns[1].text == "1", "only visible rows plus one overscan row are created")
offset = 500 * 48
dashboard:RenderVisibleRows()
assert(#view.rows == 9 and view.rows[1].columns[1].text == "501", "scrolling reuses row frames with the correct data")
offset = 999 * 48
dashboard:RenderVisibleRows()
assert(view.rows[1].columns[1].text == "1000" and not view.rows[2].shown, "last page hides unused pooled rows")
local readsBefore = rosterReads
for _ = 1, 10 do dashboard:RenderVisibleRows() end
assert(rosterReads == readsBefore, "timer/scroll rendering never rebuilds the guild roster")

-- Exercise the full Verification Refresh, not just the renderer in isolation.
date = os.date
view.tab, view.tabs, view.filters, view.filterButtons = "Verification", {}, {}, {}
view.verificationSearch, view.verificationSuggestions = widget(), widget()
view.memberReport, view.memberMenu = widget(), widget()
db.memberPermissions = { [iRC:NormalizeName(iRC:GetPlayerName())] = { permissions = { verification = true } } }
view.status, view.title, view.subtitle = widget(), widget(), widget()
view.headers, view.summaryCards = {}, {}
for index = 1, 6 do view.headers[index] = widget(); view.headers[index].text = widget() end
for index = 1, 4 do
    view.summaryCards[index] = widget()
    view.summaryCards[index].label, view.summaryCards[index].value = widget(), widget()
end
function view.scroll:SetVerticalScroll(value) offset = value end
local connectionBefore, rowsBefore = connectionReads, rosterReads
offset = 0
dashboard:Refresh()
assert(#view.rowData == 1000 and #view.rows == 10, "full verification refresh retains all data with bounded compact rows")
assert(rosterReads == rowsBefore and connectionReads - connectionBefore <= 20,
    "verification refresh reuses the cached roster without per-row connection lookups")
assert(view.rows[1].OnClick == view.rowData[1].onClick, "pooled row receives current click handler")
assert(view.rowData[1].values and view.rowData[11].verificationMember and not view.rowData[11].values,
    "verification details are built only for rows inside the visible pool")
local verificationCache = dashboard.verificationCache
local attention, relevant = dashboard:GetNeedsAttentionCount()
assert(relevant and attention == verificationCache.attention and dashboard.verificationCache == verificationCache,
    "the sidebar count reuses the verification model")
offset = 499 * 42
dashboard:RenderVisibleRows()
assert(view.rowData[500].values and not view.rowData[500].verificationMember,
    "a verification row is materialized when it scrolls into view")
offset = 0
dashboard:Refresh()
assert(dashboard.verificationCache == verificationCache,
    "unchanged verification refreshes reuse the prepared member model")
view.filters.Verification = "offline"
dashboard:Refresh()
assert(#view.rowData == dashboard.verificationCache.offline,
    "the Offline filter includes both offline and inactive members counted in its badge")
view.filters.Verification = "attention"
dashboard:Refresh()
assert(#view.rowData > 0 and #view.rowData < 1000, "filters still work with pooled rows")
local timerBefore, previousRosterReads = view.rows[1].columns[3].text, rosterReads
local hoverText
GameTooltip = { SetOwner = function() end, Show = function() end,
    SetText = function(_, value) hoverText = value end }
view.rows[1].OnEnter(view.rows[1])
local hoverBefore = hoverText
now = now + 60
dashboard:RenderVisibleRows()
view.rows[1].OnEnter(view.rows[1])
assert(view.rows[1].columns[3].text == timerBefore and hoverText ~= hoverBefore and rosterReads == previousRosterReads,
    "attention timing advances only in the hover, keeping the iRC column stable without roster rebuilds")

-- The pooled frames must lose verification-only details when reused by Incidents.
db.memberPermissions[iRC:NormalizeName(iRC:GetPlayerName())].permissions.incidents = true
db.officerIncidents = { { reporter = "Member0002", occurredAt = now, receivedAt = now,
    instanceName = "Test Instance", players = "Member0002", reason = "Test incident" } }
view.tab = "Incidents"
dashboard:Refresh()
assert(#view.rowData == 1 and view.rows[1].height == 44
    and not view.rows[1].memberDetail.shown and not view.rows[1].statusAccent.shown,
    "switching to Incidents restores its row style and hides verification-only labels")
view.tab = "Verification"
dashboard:Refresh()
assert(view.rows[1].height == 40 and view.rows[1].memberDetail.shown and view.rows[1].statusAccent.shown,
    "switching back restores compact verification rows")

local callbacks, refreshes = {}, 0
-- Attention reminders have their own one-second job; count only redraw timers.
C_Timer = { After = function(delay, callback)
    if delay == 0.2 then callbacks[#callbacks + 1] = callback end
end }
function dashboard:Refresh() self.pendingRefresh = nil; refreshes = refreshes + 1 end
for _ = 1, 100 do dashboard:RefreshIfShown() end
assert(#callbacks == 1)
callbacks[1]()
assert(refreshes == 1, "100 rapid updates produce one dashboard redraw")
dashboard:RefreshIfShown(); dashboard:Refresh(); callbacks[2]()
assert(refreshes == 2, "manual refresh cancels the pending redraw")
dashboard:RefreshIfShown(); shown = false; callbacks[3]()
assert(refreshes == 2, "hidden windows skip queued work")
local sidebarUpdates = 0
iRC.MainUI = {
    frame = { tabs = { ["Verification Management"] = { IsVisible = function() return true end } } },
    UpdateVerificationAttention = function() sidebarUpdates = sidebarUpdates + 1 end,
}
dashboard:RefreshIfShown()
dashboard:RefreshIfShown()
assert(#callbacks == 4, "a visible sidebar shares one queued refresh even off the verification page")
callbacks[4]()
assert(sidebarUpdates == 1 and refreshes == 2, "only the alert updates while the verification page is closed")
print("Dashboard performance tests passed: bounded row pool, scrolling, timer isolation and redraw coalescing.")
