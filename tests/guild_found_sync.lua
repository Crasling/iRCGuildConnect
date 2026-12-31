-- Guild Found verification trust-boundary and packet-splitting regressions.
local now, player = 1800000000, "Self-Realm"
local sent, printed = {}, {}
local localCanVerify = false
local db = { active = true, key = "guild", guildFoundRoster = {}, raceDeaths = {}, deathReports = {} }

function time() return now end
function GetTime() return now end
function GetMoney() return 0 end
function UnitLevel() return 60 end
function CreateFrame()
    return { RegisterEvent = function() end, SetScript = function(self, event, callback) self[event] = callback end }
end
C_Timer = {
    After = function(_, callback) callback() end,
    NewTicker = function() return { Cancel = function() end } end,
}
C_ChatInfo = { RegisterAddonMessagePrefix = function() end }

local function normalize(name)
    return tostring(name or ""):match("^([^-]+)"):lower()
end

local iRC = {
    Name = "iRC",
    ConnectionDashboard = nil,
    MainUI = nil,
    Identity = { IsPersonalBank = function() return false end },
    IsGuildConnectionActive = function() return true end,
    IsGuildFoundRequired = function() return true end,
    IsGuildFoundEconomyActive = function() return true end,
    GetProgressionMode = function() return "GUILD_FOUND" end,
    GetConnection = function() return db end,
    GetPlayerName = function() return player end,
    NormalizeName = function(_, name) return normalize(name) end,
    FormatPlayerName = function(_, name) return tostring(name or "") end,
    IsGuildMemberName = function(_, name) return type(name) == "string" and name ~= "" end,
    GetGuildMemberRankIndex = function(_, name) return normalize(name) == "officer" and 1 or 5 end,
    GuildMemberHasPermission = function(_, name, permission)
        return permission == "verification" and normalize(name) == "officer"
    end,
    HasGuildPermission = function(_, permission) return permission == "verification" and localCanVerify end,
    IsRulesetBroadcaster = function() return true end,
    IsRulesetBroadcasterName = function(_, name) return normalize(name) == "relay" end,
    DeferLowTraffic = function() return false end,
    SendAddonTraffic = function(_, prefix, payload, distribution, target)
        sent[#sent + 1] = { prefix = prefix, payload = payload, distribution = distribution, target = target }
        return true
    end,
    GetSettings = function() return { debugMode = false } end,
    DebugMsg = function() end,
    Print = function(_, message) printed[#printed + 1] = message end,
    Text = function(_, key) return key end,
    InvalidateGuildMemberRow = function() end,
    IsLowTrafficMode = function() return false end,
    GetSelfFoundState = function() return false end,
    GetStartupTrafficDelay = function() return 0 end,
    HasSecretValues = function() return false end,
    AcceptIncomingAddonTraffic = function() return true end,
    QueuePerformanceIncoming = function() return false end,
}

local private = { iRC = iRC }
assert(loadfile("iRC_RaceLockedSync.lua"))("iRC", private)
local sync = assert(iRC.RaceLockedSync)

sync:ReceiveRoster("S:Member,1,1,0,1,1,1800000000", "Member-Realm")
local member = assert(db.guildFoundRoster.member)
assert(member.verified == true and member.clean == true, "self-report keeps raw member evidence")
assert(member.gmVerified == nil and member.gmClean == nil and member.gmTimestamp == nil,
    "self-report cannot inject an officer verification override")

sync:ReceiveRoster("S:Member,1,0,1799999999,-,-,0,100,200,1799999900,1799999999,300,400,1799999900,1799999999,PLAYED_GAP", "Member-Realm")
assert(member.clean == false and member.tamperAt == 1799999999 and member.discrepancyReason == "PLAYED_GAP",
    "a reported monitoring discrepancy is retained with its evidence reason")
sync:ReceiveRoster("S:Member,1,1,0,-,-,0", "Member-Realm")
assert(member.clean == false and member.tamperAt == 1799999999,
    "a later clean self-report cannot erase discrepancy evidence already witnessed by another client")
sync:ReceiveRoster("W:Member,1800000000,,,,,,,,,TRADE_BLOCK_BYPASS", "Officer-Realm")
assert(member.discrepancyReason == "TRADE_BLOCK_BYPASS" and member.moneyBefore == nil and member.playedBefore == nil,
    "a newer witness event without samples cannot inherit the previous incident's values")
assert(member.discrepancyHistory[1].moneyBefore == 100 and member.discrepancyHistory[1].discrepancyReason == "PLAYED_GAP",
    "the previous witnessed incident is retained separately")

sync:ReceiveRoster("R:Member,1,1,1800000001,Officer-Realm", "Member-Realm")
assert(member.gmTimestamp == nil, "non-broadcaster cannot forge an authorized officer relay")
sync:ReceiveRoster("G:Member,1,1,1800000001", "Member-Realm")
sync:ReceiveRoster("O:Member,1,1,1800000001", "Officer-Realm")
sync:ReceiveRoster("R:Member,1,1,1800000001,Member-Realm", "Officer-Realm")
assert(member.gmTimestamp == nil,
    "legacy direct admin decisions and unattributed or unauthorized-author relays are rejected")
member.gmVerified, member.gmClean, member.gmTimestamp, member.overrideSource = true, true, now + 1, "Member-Realm"
assert(sync:GetStatus("Member").clean == false and not sync:GetStatus("Member").gmTimestamp,
    "a cached decision issued by an unauthorized legacy admin cannot clear observed evidence")
member.overrideSource = "iRC relay"
assert(sync:GetStatus("Member").clean == false, "an old anonymous cached verification decision cannot grant eligibility")
db.guildFoundMailHistory = db.guildFoundMailHistory or {}
db.guildFoundMailHistory.member = { since = now - 60, through = now + 60 }
assert(not sync:HasMailEligibilityAt("Member", now + 1, now + 30),
    "mail history cannot preserve eligibility caused by an unauthorized old decision")
sync:ReceiveRoster("R:Member,1,1,1800000001,Officer-Realm", "Relay-Realm")
assert(sync:GetStatus("Member").clean == false, "elected ordinary relay cannot grant verification using a claimed officer source")
sync:ReceiveRoster("R:Member,1,1,1800000001,Officer-Realm", "Officer-Realm")
assert(sync:GetStatus("Member").clean == true and member.gmTimestamp == 1800000001,
    "an authorized officer can relay a genuine verification decision")

localCanVerify, sent = true, {}
sync:ReceiveRoster("S:Member,1,0,1800000000,-,-,0", "Member-Realm")
for _, packet in ipairs(sent) do
    assert(packet.payload:sub(1, 2) ~= "A:", "reviewed evidence must not trigger another discrepancy acknowledgement")
end
iRCCharDB = { guildFoundHistory = { moneyDiscrepancyAt = now - 10 } }
db.guildFoundRoster.self = { name = "Self", gmVerified = true, gmClean = true, gmTimestamp = now - 5, overrideSource = "Officer-Realm" }
sync:ReceiveRoster("A:" .. (now - 10), "Officer-Realm")
assert(#printed == 0 and sync:GetStatus(player).clean == true,
    "a delayed acknowledgement cannot announce Unclean when a newer Clean decision applies")
now = now + 20
local newerAt = now - 1
iRCCharDB.guildFoundHistory.moneyDiscrepancyAt = newerAt
sync:ReceiveRoster("A:" .. newerAt, "Member-Realm")
sync:ReceiveRoster("A:" .. (newerAt - 1), "Officer-Realm")
assert(#printed == 0, "unauthorized and stale acknowledgements cannot trigger notices")
sync:ReceiveRoster("A:" .. newerAt, "Officer-Realm")
assert(#printed == 1 and sync:GetStatus(player).clean == false,
    "a genuinely newer discrepancy still requires review and produces its receipt notice")
sync:ReceiveRoster("A:" .. newerAt, "Officer-Realm")
assert(#printed == 1, "duplicate acknowledgements do not repeat the notice")
sync:ReceiveRoster("G:Self,1,1," .. now, "Officer-Realm")
sync:ReceiveRoster("A:" .. newerAt, "Officer-Realm")
assert(#printed == 1 and sync:GetStatus(player).clean == true,
    "a Clean decision arriving after the receipt is honored without repeating a status claim")
local silentAt = newerAt + 10
iRCCharDB.guildFoundHistory.moneyDiscrepancyAt = silentAt
iRCCharDB.guildFoundHistory.moneyDiscrepancySilentAt = silentAt
sync:ReceiveRoster("A:" .. silentAt, "Officer-Realm")
assert(#printed == 1 and sync:GetStatus(player).clean == false,
    "a paused-session discrepancy remains visible for review without a player-facing receipt notice")
sent = {}
sync:ReceiveRoster("S:Member,1,0," .. newerAt .. ",-,-,0", "Member-Realm")
local acknowledged = false
for _, packet in ipairs(sent) do if packet.payload == "A:" .. newerAt then acknowledged = true end end
assert(acknowledged, "a new discrepancy after a Clean decision is still acknowledged by an authorized reviewer")

sync:ReceiveRoster("W:Other,1799999998,100,100,1799999900,1799999998,300,400,1799999900,1799999998,PLAYED_GAP", "Officer-Realm")
local witnessed = assert(db.guildFoundRoster.other)
assert(witnessed.verified == nil and witnessed.clean == false and witnessed.tamperAt == 1799999998,
    "an officer witness preserves negative evidence without granting progression eligibility")
localCanVerify, sent = true, {}
assert(sync:RelayWitnesses("Officer-Realm"), "authorized officers replay witnessed discrepancies to another reviewer")
assert(sent[1] and sent[1].payload:sub(1, 2) == "W:" and sent[1].distribution == "WHISPER",
    "witness history uses its negative-only packet and targets the reviewing officer")

local from = now
sync:ReceiveRoster("S:Mail Friend,1,1,0", "Mail Friend-Realm")
assert(not sync:HasMailEligibilityAt("Mail Friend", from - 1, from), "history never authorizes mail before its first verification")
now = now + 86400
sync:ReceiveRoster("S:Mail Friend,1,1,0", "Mail Friend-Realm")
sync:ReconcileMailHistory(db, {}, {})
assert(sync:HasMailEligibilityAt("Mail Friend", from + 1, now - 1), "departed members retain dated eligibility")
assert(not sync:HasMailEligibilityAt("Mail Friend", from + 1, now + 1), "departed members receive no eligibility beyond the last proof")
sync:ReceiveRoster("S:Changed Friend,1,1,0", "Changed Friend-Realm")
sync:ReconcileMailHistory(db, { ["changed friend"] = true }, { ["changed friend"] = "Player-old" })
sync:ReconcileMailHistory(db, { ["changed friend"] = true }, { ["changed friend"] = "Player-new" })
assert(not sync:HasMailEligibilityAt("Changed Friend", now, now), "a replacement character cannot inherit previous mail eligibility")

local available = false
iRC.GetGuildRosterSnapshot = function() return { { name = "Mail Friend-Realm", online = available } } end
assert(not sync:RequestMailVerification("Mail Friend-Realm"), "an offline sender is not whispered")
available, sent = true, {}
assert(sync:RequestMailVerification("Mail Friend-Realm") and not sync:RequestMailVerification("Mail Friend-Realm"))
assert(#sent == 1 and sent[1].payload == "Q:" and sent[1].target == "Mail Friend-Realm"
    and sent[1].distribution == "WHISPER", "a verification request targets the online mail sender and is throttled")
local originalBroadcast, responseTo = sync.Broadcast, nil
sync.Broadcast = function(_, target) responseTo = target end
sync:ReceiveRoster("Q:", "Mail Friend-Realm", "GUILD")
assert(not responseTo, "a guild-wide packet cannot request personalized verification")
sync:ReceiveRoster("Q:", "Mail Friend-Realm", "WHISPER")
assert(responseTo == "Mail Friend-Realm")
sync.Broadcast = originalBroadcast

sync:ReceiveRoster("S:Evidence,1,1,0", "Evidence-Realm")
local evidence = table.concat({ "E:Evidence", "PLAYED_GAP", 600, 800, now - 1800, now, 1, 5, now - 1800, now,
    2, 4, now - 1700, now, "PLAYED_ROLLBACK", 900, 800, now - 90, now }, ",")
sync:ReceiveRoster(evidence, "Forged-Realm")
assert(not sync:GetStatus("Evidence").playtimeReview, "only the member may supply their own observations")
sync:ReceiveRoster(evidence, "Evidence-Realm")
local reviewed = assert(sync:GetStatus("Evidence"))
assert(reviewed.playtimeReviewPending and reviewed.playtimeObservation.kind == "PLAYED_ROLLBACK"
    and reviewed.verified and reviewed.clean and reviewed.tamperAt == 0,
    "playtime evidence can reach officers without changing effective eligibility")
assert(reviewed.auctionEvidence.listings.after == 5 and reviewed.auctionEvidence.purchases.before == 2,
    "both counters keep independent samples")
sync:ReceiveRoster(evidence:gsub(",1,5,", ",1,9,"), "Evidence-Realm")
assert(sync:GetStatus("Evidence").auctionEvidence.listings.after == 5, "duplicate timestamps cannot replace evidence")
function GetNumGuildMembers() return 1 end
function GetGuildRosterInfo() return "Evidence-Realm", "Member", 5, 60 end
assert(sync:SetGoldOverride("Evidence", true))
assert(not sync:GetStatus("Evidence").playtimeReviewPending and sync:GetStatus("Evidence").playtimeReview,
    "an officer can clear the review badge while retaining the evidence")

db.guildFoundRoster = {}
for index = 1, 20 do
    local name = string.format("Verylongmembername%02d", index)
    db.guildFoundRoster[normalize(name)] = {
        name = name, gmVerified = true, gmClean = true, gmTimestamp = now + index,
        overrideSource = "Officer-Realm",
    }
end
sent = {}
assert(sync:RelayOverrides("Target-Realm"), "override relay emits at least one packet")
assert(#sent > 1, "large override sets split across multiple packets")
for _, packet in ipairs(sent) do
    assert(packet.payload:sub(1, 2) == "R:", "every split override packet retains the relay schema")
    assert(#packet.payload <= 255, "split override packet respects WoW's payload limit")
end

print("Guild Found sync tests passed: self-report isolation, authenticated relays, and packet splitting.")
