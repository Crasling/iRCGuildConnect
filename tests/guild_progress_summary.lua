-- Guild raid progress counts distinct linked players, not account-wide credit.
local addon = {}
local connection = { progressReports = {} }
local scope = "test-pve"
function CreateFrame()
    return { RegisterEvent = function() end, SetScript = function() end }
end
function time() return 1800000000 end
function addon:GetConnection() return connection end
function addon:GetGuildDirectoryScope() return scope end
function addon:NormalizeName(name) return tostring(name or ""):lower() end
function addon:IsSecretValue() return false end
addon.Identity = { GetMainCharacterName = function(_, name)
    if name == "Alt One" then return "Member One" end
end }
local private = { iRC = addon }
assert(loadfile("iRC_Progress.lua"))("iRC", private)
local progress = addon.Progress
local readLocal = progress.ReadLocal
local readLocalRank = progress.ReadLocalPVPRank
function progress:ReadLocal()
    return { PVE = { { id = 684 }, { id = 62034 }, { id = 62035 } },
        PVP = { { id = 900 } } }
end
local reports = {}
connection.progressReports[scope] = reports
local roster = {}
for index = 1, 20 do
    local name = "Member " .. (index == 1 and "One" or index)
    roster[#roster + 1] = { name = name }
    reports[addon:NormalizeName(name)] = { PVE = {
        { id = 62035, earned = index <= 10 },
        { id = 62034, earned = index <= 10 },
        { id = 684, earned = index <= 20 },
    }, PVP = { { id = 900, earned = index == 1 } }, pvpRank = index <= 3 and index or 0, pvpCharacterVerified = true }
end
local function summary(count)
    local subset = {}
    for index = 1, count do subset[index] = roster[index] end
    return progress:GetGuildSummary(subset)
end
assert(summary(4).PVE.raids[3].state == "NONE", "four of ten is not a yellow clear")
assert(summary(5).PVE.raids[3].state == "YELLOW", "five of ten is a yellow clear")
assert(summary(10).PVE.raids[3].state == "CLEARED", "ten of ten is a full clear")
assert(summary(10).PVE.raids[2].state == "YELLOW", "ten of twenty is a yellow clear")
assert(summary(20).PVE.raids[1].state == "YELLOW", "twenty of forty is a yellow clear")
assert(summary(20).PVE.raids[3].count == 10, "only ten characters reported clearing this raid")
roster[#roster + 1] = { name = "Alt One" }
local mainReport = reports[addon:NormalizeName("Member One")]
local altReport = { PVE = mainReport.PVE, PVP = mainReport.PVP, pvpRank = mainReport.pvpRank, pvpCharacterVerified = true }
reports[addon:NormalizeName("Alt One")] = altReport
assert(progress:GetGuildSummary(roster).PVE.raids[3].count == 10,
    "a linked alt cannot add another player to a raid count")
local pvp = progress:GetGuildSummary(roster).PVP
assert(pvp.highestRank == 3 and pvp.score == 6 and pvp.rankedMembers == 3,
    "guild score sums each distinct player's highest lifetime PvP rank")
altReport.pvpRank = 7
pvp = progress:GetGuildSummary(roster).PVP
assert(pvp.highestRank == 7 and pvp.score == 12,
    "linked alts contribute only their highest rank")
print("PASS: raid clear thresholds and linked-player deduplication")

-- Older Forever reports used account-wide achievements to infer character rank.
do
    local old = connection.progressReports[scope]
    local legacyReports = {
        ["ranked member"] = { PVP = { { id = 62041, earned = true }, { id = 62042, earned = false } } },
        ["reputation member"] = { PVP = { { id = 62046, earned = true }, { id = 63340, earned = true } } },
    }
    connection.progressReports[scope] = legacyReports
    local savedCatalog = progress.ReadLocal
    function progress:ReadLocal()
        return { PVE = {}, PVP = { { id = 62041 }, { id = 62042 }, { id = 62046 }, { id = 63340 } } }
    end
    local legacyRoster = { { name = "Ranked Member" }, { name = "Reputation Member" } }
    assert(progress:GetGuildSummary(legacyRoster) == nil,
        "unverified historical PvP reports cannot contribute inherited Legacy achievements or rank")
    assert(progress:GetReportedChallenges(legacyReports["ranked member"], "PVP") == nil)
    assert(progress:GetReportedPVPRank({ pvpRank = 3, PVP = legacyReports["ranked member"].PVP }) == nil)
    legacyReports["ranked member"].pvpCharacterVerified = true
    legacyReports["ranked member"].pvpRank = 3
    legacyReports["reputation member"].pvpCharacterVerified = true
    legacyReports["reputation member"].pvpRank = 0
    local summary = progress:GetGuildSummary(legacyRoster).PVP
    assert(summary.highestRank == 3 and summary.score == 3 and summary.completed == 3 and summary.rankedMembers == 1,
        "verified rank, reputation and journey achievements retain their correct score")
    assert(progress:GetReportedPVPRank(legacyReports["reputation member"]) == 0)
    assert(progress:GetReportedPVPRank({ pvpCharacterVerified = true, pvpRank = 5, PVP = legacyReports["ranked member"].PVP }) == 5,
        "intermediate ranks use the confirmed rank")
    progress.ReadLocal = savedCatalog
    connection.progressReports[scope] = old
end
print("PASS: stale PvP reports cannot contribute unverified rank or account Legacy progress")

-- A larger Legacy catalog must fit the addon transport and only replace a
-- member's previous report once every packet has arrived.
addon.Prefix = "iRCConnV1"
function addon:IsGuildConnectionActive() return true end
function addon:IsGuildMemberName() return true end
function addon:GetPlayerName() return "Self" end
function addon:DebugMsg() end
function addon:FormatPlayerName(name) return name end
local packets = {}
function addon:SendAddonTraffic(_, message)
    assert(#message <= 255, "progress packet exceeds WoW's addon-message limit")
    packets[#packets + 1] = message
    return true
end
function progress:ReadLocal()
    local entries = {}
    for id = 1, 60 do entries[id] = { id = 62000 + id, earned = id % 2 == 0 } end
    return { PVE = entries, PVP = {} }
end
function progress:ReadLocalPVPRank() return nil end
progress:Send(true)
assert(#packets > 1, "the larger achievement catalog is split into packets")
local function fields(packet)
    local result = {}
    for field in (packet .. "\t"):gmatch("(.-)\t") do result[#result + 1] = field end
    return result
end
reports.other = { PVE = { { id = 1, earned = true } } }
progress:Receive(fields(packets[1]), "Other", "GUILD")
assert(reports.other.PVE[1].id == 1, "an incomplete transfer preserves the old report")
for index = #packets, 2, -1 do
    progress:Receive(fields(packets[index]), "Other", "GUILD")
end
assert(#reports.other.PVE == 60 and reports.other.PVE[60].id == 62060,
    "out-of-order packets assemble the full character report")
print("PASS: progress packets fit the wire and assemble before replacing a report")

-- Live Barrow Deeps criteria: the account may already have kills, even when
-- the logged-in character has never entered the raid.
progress.ReadLocal = readLocal
local currentCharacter, fullClear, inRaid, locked = "Self", false, false, false
local secret = {}
function addon:IsSecretValue(value) return value == secret end
function addon:GetPlayerName() return currentCharacter end
function GetCategoryList() return { 1 } end
function GetCategoryInfo() return "Raids", 0 end
function GetCategoryNumAchievements() return 1 end
function GetAchievementInfo()
    return 62035, "Conqueror of the Deeps", 0, true, nil, nil, nil, nil, nil, nil, nil, false, fullClear
end
C_Traits = { GetTraitCurrencyForAchievement = function() return 1 end }
local bosses = {
    { "Chillhowl", 0, 259867, 116067, true },
    { "Elder Tangleclaw", 0, 259904, 116062, false },
    { "Khalith the Dreadspinner", 0, 259902, 116063, false },
    { "Well of Sorrow", 0, 259866, 116065, false },
    { "Amethrax", 0, 259907, 116064, true },
    { "Del'lynar Songwood", 165, 3487, 119838, false },
    { "Ravus and Darlissa", 0, 259905, 116068, false },
    { "Sonya Darkhallow", 165, 3490, 119840, false },
}
function GetAchievementNumCriteria(id) return id == 62035 and #bosses or 0 end
function GetAchievementCriteriaInfo(_, index)
    local boss = bosses[index]
    return boss[1], boss[2], boss[5], boss[5] and 1 or 0, 1, boss[6], 0, boss[3], nil, boss[4]
end
-- The live lockout has a different boss order and uses the encounter title
-- Torment of the Sayaad for the Ravus and Darlissa criterion.
local encounters = {
    { "Chillhowl", true }, { "Well of Sorrow", false }, { "Amethrax", true },
    { "Khalith the Dreadspinner", false }, { "Elder Tangleclaw", false },
    { "Torment of the Sayaad", false }, { "Del'lynar Songwood", false }, { "Sonya Darkhallow", false },
}
function GetNumSavedInstances() return locked and 1 or 0 end
function GetSavedInstanceInfo() return "The Barrow Deeps", 123, 70000, 1, true, false, 1, true, 10, "Raid", #encounters, 2 end
function GetSavedInstanceEncounterInfo(_, index) return encounters[index][1], nil, encounters[index][2] end
function IsInInstance() return inRaid, inRaid and "raid" or "none" end
local function bossCount(catalog) return progress:CountRaidBosses(catalog) end
local mainDB = {}
iRCCharDB = mainDB
local catalog = progress:ReadLocal()
assert(#catalog.BOSSES == 8 and bossCount(catalog) == 0, "unnamed account-wide criteria never credit the character")
locked = true
catalog = progress:ReadLocal()
assert(bossCount(catalog) == 2, "current character lockouts confirm the two actual Barrow Deeps kills")
locked = false
assert(bossCount(progress:ReadLocal()) == 2, "confirmed character kills survive raid resets")
currentCharacter, iRCCharDB = "Alt One", {}
assert(bossCount(progress:ReadLocal()) == 0, "an alt cannot inherit the main's saved boss history")
fullClear = true
catalog = progress:ReadLocal()
assert(bossCount(catalog) == 0 and not catalog.PVE[1].earned,
    "an account completion cannot credit individual bosses or the legacy full-clear report")
for _, boss in ipairs(bosses) do iRCCharDB.raidBossKills[boss[4]] = true end
catalog = progress:ReadLocal()
assert(bossCount(catalog) == 8 and catalog.PVE[1].earned,
    "a character's confirmed kills complete both the boss report and full-clear report")
iRCCharDB.raidBossKills = {}
fullClear = false
bosses[1][6] = "Self"
assert(bossCount(progress:ReadLocal()) == 0, "a criterion attributed to a different character is ignored")
bosses[1][6] = secret
assert(bossCount(progress:ReadLocal()) == 0, "a restricted criterion attribution is ignored")
assert(not progress:RecordRaidBossKill(3487, "Del'lynar Songwood"), "boss events outside raids are ignored")
inRaid = true
assert(progress:RecordRaidBossKill(3487, nil), "a successful live raid encounter credits its stable criteria ID")
catalog = progress:ReadLocal()
assert(bossCount(catalog) == 1 and iRCCharDB.raidBossKills[119838], "live raid kills belong to this character")
assert(progress:RecordRaidBossKill(nil, "Torment of the Sayaad") and iRCCharDB.raidBossKills[116068],
    "a live kill using the matched lockout encounter title credits the correct Legacy criterion")
iRCCharDB.raidBossKills[116068] = nil
assert(progress:RecordRaidBossKill(3485, nil) and iRCCharDB.raidBossKills[116068],
    "the encounter ID also credits the Ravus and Darlissa criterion without relying on names")
currentCharacter, iRCCharDB = "Self", mainDB
assert(bossCount(progress:ReadLocal()) == 2, "the main retains only its own kills")
bosses[2][5], bosses[2][6] = true, "Self"
assert(bossCount(progress:ReadLocal()) == 3, "a completed criterion explicitly attributed to this character is also accepted")

packets = {}
local deferredSend
function addon:DeferLowTraffic(key, callback)
    assert(key == "traffic:legacy-progress")
    deferredSend = callback
    return true
end
progress:Send(true)
assert(deferredSend and #packets == 0, "progress sharing waits until the low-traffic queue allows it")
addon.DeferLowTraffic = nil
deferredSend()
assert(#packets >= 2, "queued progress is sent when permitted")
packets = {}
progress:Send(true)
assert(#packets >= 2, "boss reports use a separate compatible progress bucket")
for _, packet in ipairs(packets) do progress:Receive(fields(packet), "Other", "GUILD") end
assert(bossCount(reports.other) == 3, "individual raid boss progress survives guild synchronization")

local aliasDB = {}
currentCharacter, iRCCharDB = "Another Alt", aliasDB
encounters[6][2], locked = true, true
assert(bossCount(progress:ReadLocal()) == 3 and aliasDB.raidBossKills[116068],
    "the differently named encounter seeds current-character history only after it is defeated")
locked, encounters[6][2] = false, false
currentCharacter, iRCCharDB = "Self", mainDB

local partialRoster = {}
for index = 1, 10 do
    local name = "Member " .. (index == 1 and "One" or index)
    partialRoster[index] = { name = name }
    reports[addon:NormalizeName(name)] = { PVE = { { id = 62035, earned = false } }, BOSSES = {
        { id = 116067, earned = true }, { id = 116064, earned = index <= 5 },
        { id = 116062, earned = index <= 4 },
    } }
end
partialRoster[#partialRoster + 1] = { name = "Alt One" }
reports["alt one"] = reports["member one"]
reports["member one"].PVE[1].earned = true
local partialRaid = progress:GetGuildSummary(partialRoster).PVE.raids[1]
assert(partialRaid.id == 62035 and partialRaid.bossesFull == 1 and partialRaid.bossesHalf == 2
    and partialRaid.bossesTotal == 8 and partialRaid.state == "NONE",
    "boss thresholds count distinct linked players and report partial raids without a full clear")
print("PASS: character-specific Legacy boss history, lockout recovery, isolated alts, live kills and synchronized boss progress")

-- Reproduce the three saved raid lists from the live client. The Hyjal
-- fixture uses distinct local criterion IDs and the known creature IDs for
-- the four bosses whose encounter titles differ from the Legacy names.
local hyjalCriteria = {
    { "Bandalar", 0, 249790 }, { "Time-Lost Battalion", 0, 1 }, { "Old Gloomlurker", 0, 2 },
    { "Kathris the Haunted", 0, 3 }, { "Elder Minderel", 0, 253861 }, { "Council of Thorns", 0, 4 },
    { "The Wild King", 0, 5 }, { "Ancient of Decay", 0, 6 }, { "Sylvestris Dusksong", 0, 257638 },
    { "Gharalis the Abyssal", 0, 7 }, { "Anara Chillwind", 0, 249787 }, { "Tracker Stillwind", 0, 8 },
    { "Nythus the Dreambound", 0, 9 },
}
for index, boss in ipairs(hyjalCriteria) do boss[4] = 200000 + index end
local raidIDs = { 684, 62034, 62035 }
local criteria = { [684] = { { "Onyxia", 0, 10184, 200100 } }, [62034] = hyjalCriteria, [62035] = bosses }
local raidNames = { "Onyxia's Lair", "Hyjal Summit", "The Barrow Deeps" }
local savedEncounters = {
    { { "Onyxia", true } },
    { { "Bandalar, Summit Guardian", true }, { "Old Gloomlurker", true }, { "Time-Lost Battalion", false },
        { "Sylvestris and Stormwraith", false }, { "Priestess of the Eclipse", false }, { "The Restoration of Ala'ro", false },
        { "Tracker Stillwind", false }, { "Ancient of Decay", false }, { "Gharalis the Abyssal", true },
        { "Kathris the Haunted", false }, { "Council of Thorns", false }, { "Nythus the Dreambound", false },
        { "The Wild King", false } },
    encounters,
}
function GetCategoryNumAchievements() return #raidIDs end
function GetAchievementInfo(_, index) return raidIDs[index], raidNames[index], 0, false end
function GetAchievementNumCriteria(id) return #(criteria[id] or {}) end
function GetAchievementCriteriaInfo(id, index)
    local boss = criteria[id][index]
    return boss[1], boss[2], false, 0, 1, nil, 0, boss[3], nil, boss[4]
end
function GetNumSavedInstances() return #savedEncounters end
function GetSavedInstanceInfo(index) return raidNames[index], index, 70000, 1, true, false, 1, true, 10, "Raid", #savedEncounters[index] end
function GetSavedInstanceEncounterInfo(instance, index)
    local boss = savedEncounters[instance][index]
    return boss[1], nil, boss[2]
end
local function countRaid(catalog, id)
    local count = 0
    for _, boss in ipairs(progress:GetRaidBossProgress(catalog, id)) do
        if boss.earned then count = count + 1 end
    end
    return count
end
currentCharacter, iRCCharDB = "Live Example", {}
catalog = progress:ReadLocal()
local defeated, total = bossCount(catalog)
assert(defeated == 6 and total == 22 and countRaid(catalog, 684) == 1
    and countRaid(catalog, 62034) == 3 and countRaid(catalog, 62035) == 2,
    "the live 1/1, 3/13 and 2/8 lockout counts are recovered per raid")
for _, index in ipairs({ 1, 4, 5, 6 }) do savedEncounters[2][index][1] = "Localized encounter " .. index end
currentCharacter, iRCCharDB = "Localized Example", {}
catalog = progress:ReadLocal()
assert(countRaid(catalog, 62034) == 3 and iRCCharDB.raidBossKills[200001],
    "verified encounter positions support localized lockout titles when the remaining names agree")
assert(progress:RecordRaidBossKill(3341, nil) and iRCCharDB.raidBossKills[200011],
    "a live Anara encounter ID resolves the correct Legacy criterion across languages")
savedEncounters[3][9] = { "Umbrinoth", true }
currentCharacter, iRCCharDB = "Optional Boss Example", {}
catalog = progress:ReadLocal()
assert(countRaid(catalog, 62035) == 2, "an optional boss outside Legacy neither blocks nor increases Barrow Deeps progress")
print("PASS: live raid lockout counts, differing encounter titles, localized matches and encounter IDs")

-- Forever's live rank track is character-specific, unlike the achievement flags.
progress.ReadLocalPVPRank = readLocalRank
local liveRank = 5
C_MajorFactions = { GetMajorFactionProgressionInfo = function(id)
    assert(id == 2800, "read the Forever PvP progression track")
    return { renownLevel = liveRank }
end }
function GetPVPLifetimeStats() error("legacy rank API must not be used when the Forever rank is available") end
iRCCharDB = {}
local rankedCharacterDB = iRCCharDB
assert(progress:ReadLocalPVPRank() == 5, "the current rank can be higher than its Legacy milestone")
liveRank = 0
assert(progress:ReadLocalPVPRank() == 5, "a previously verified character rank is retained")
iRCCharDB = {}
local altCharacterDB = iRCCharDB
assert(progress:ReadLocalPVPRank() == 0, "an alt has its own confirmed rank")
liveRank = secret
assert(progress:ReadLocalPVPRank() == 0, "secret rank information uses only this character's saved rank")
iRCCharDB = {}
assert(progress:ReadLocalPVPRank() == nil, "a character with no confirmed rank remains unknown")
assert(progress:GetPVPRankTitle(3, "Horde") == "Sergeant", "a missing native title still has a useful fallback")
Enum = { PvPRanks = { Rank_1 = 5 } }
function GetText(key)
    assert(key == "PVP_RANK_7_0")
    return "Localized Sergeant"
end
assert(progress:GetPVPRankTitle(3, "Horde") == "Localized Sergeant", "the native localized title takes priority")
GetText = nil

-- Reproduce the alt's live API results: the account achievement reports both
-- completed and wasEarnedByMe even though the actual rank is zero.
progress.ReadLocal = readLocal
function GetCategoryInfo() return "Player vs. Player", 0 end
local pvpIDs = { 62041, 62042, 62043, 62044, 62045, 62046, 62047, 62048, 62049, 63340, 63341, 63342 }
local pvpCriteria = {
    [62046] = { 46, 729, 42000 }, [62047] = { 46, 510, 42000 },
    [62048] = { 46, 889, 42000 }, [62049] = { 46, 2798, 42000 },
    [63340] = { 27, 96915, 1 }, [63341] = { 27, 96918, 1 }, [63342] = { 27, 96921, 1 },
}
function GetCategoryNumAchievements() return #pvpIDs end
function GetAchievementInfo(_, index)
    return pvpIDs[index], "PvP challenge", 0, true, nil, nil, nil, nil, nil, nil, nil, false, true, nil
end
function GetAchievementNumCriteria(id) return pvpCriteria[id] and 1 or 0 end
function GetAchievementCriteriaInfo(id)
    local criterion = pvpCriteria[id]
    return "PvP criterion", criterion[1], true, criterion[3], criterion[3], nil, nil, criterion[2]
end
local exalted, completedQuests = {}, {}
C_Reputation = { GetFactionDataByID = function(id) return { reaction = exalted[id] or 4 } end }
C_QuestLog = { IsQuestFlaggedCompleted = function(id) return completedQuests[id] == true end }
local function earnedIDs(catalog)
    local earned = {}
    for _, entry in ipairs(catalog.PVP) do if entry.earned then earned[entry.id] = true end end
    return earned
end
currentCharacter, iRCCharDB, liveRank = "Rank Test", rankedCharacterDB, 5
exalted[729], completedQuests[96915] = 8, true
local mainEarned = earnedIDs(progress:ReadLocal())
assert(mainEarned[62041] and mainEarned[62046] and mainEarned[63340] and not mainEarned[62042]
    and not mainEarned[62047] and not mainEarned[63341], "only actual rank, reputation and quest credit counts")
packets = {}
progress:Send(true)
assert(#packets == 1 and fields(packets[1])[7] == "5" and fields(packets[1])[9] == "CHARACTER",
    "publish the actual Forever rank with character-verified credit on the compatible wire format")
assert(progress:GetReport("Rank Test").pvpRank == 5)
currentCharacter, iRCCharDB, liveRank = "Rank Test Alt", altCharacterDB, 0
exalted, completedQuests = {}, {}
local altCatalog = progress:ReadLocal()
assert(#altCatalog.PVP == #pvpIDs and next(earnedIDs(altCatalog)) == nil and altCatalog.pvpRank == 0,
    "account-wide completion and wasEarnedByMe cannot supply PvP credit to an alt")
reports["rank test alt"] = { pvpRank = 5, PVP = { { id = 62041, earned = true } } }
packets = {}
progress:Send(true)
local corrected = progress:GetReport("Rank Test Alt")
assert(progress:GetReportedPVPRank(corrected) == 0 and next(earnedIDs(corrected)) == nil,
    "a fresh character report replaces the inaccurate saved rank and challenges")
progress:Receive(fields(packets[1]), "Other Alt", "GUILD")
assert(progress:GetReportedPVPRank(progress:GetReport("Other Alt")) == 0,
    "verified zero rank survives guild synchronization")
progress:Receive({ "PROGRESS", "2", "PVP", "1800000000-11", "1", "1", "3", "62041+" }, "Other Alt", "GUILD")
assert(progress:GetReportedPVPRank(progress:GetReport("Other Alt")) == 0,
    "an outdated sender cannot restore inherited progress")
local guild = progress:GetGuildSummary({ { name = "Rank Test" }, { name = "Rank Test Alt" }, { name = "Other Alt" } }).PVP
assert(guild.score == 5 and guild.highestRank == 5 and guild.rankedMembers == 1 and guild.completed == 3,
    "alts with zero actual progress cannot inflate the guild PvP score or Legacy count")
print("PASS: Forever character ranks, localized titles, verified rank history, reputation, quests and corrected guild reports")
