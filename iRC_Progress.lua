local _, private = ...
local iRC = private and private.iRC
if not iRC then return end

-- Legacy rewards are account wide. Forever can also mark account completions
-- as earned by an alt, so PvP credit comes from character progress APIs.
local Progress = {}
iRC.Progress = Progress

local LEGACY_CURRENCY = 4225
local PVP_RANK_FACTION = 2800
-- Forever's Legacy rank milestones.
local PVP_RANK_ACHIEVEMENTS = {
    [62041] = 3, [62042] = 7, [62043] = 10, [62044] = 13, [62045] = 14,
}
local PVP_RANK_TITLES = {
    Horde = { "Scout", "Grunt", "Sergeant", "Senior Sergeant", "First Sergeant", "Stone Guard", "Blood Guard",
        "Legionnaire", "Centurion", "Champion", "Lieutenant General", "General", "Warlord", "High Warlord" },
    Alliance = { "Private", "Corporal", "Sergeant", "Master Sergeant", "Sergeant Major", "Knight", "Knight-Lieutenant",
        "Knight-Captain", "Knight-Champion", "Lieutenant Commander", "Commander", "Marshal", "Field Marshal", "Grand Marshal" },
}
local WIRE_VERSION = "2"
local PVP_CHARACTER_REPORT = "CHARACTER"
local RAID_CHARACTER_REPORT = "CHARACTER"
local BUCKETS = { "PVE", "PVP", "BOSSES" }
local MAX_CHUNK_BYTES = 160
local MAX_PARTS = 64
local MAX_ENTRIES = 1024
local RECEIVE_TIMEOUT = 120
-- Forever's launch raids: Onyxia's Lair (40), Hyjal Summit (20), Barrow Deeps (10).
-- The achievement ID is checked against the live Raids catalog before use.
local RAID_SIZES = { [684] = 40, [62034] = 20, [62035] = 10 }
local RAID_BOSS_COUNTS = { [684] = 1, [62034] = 13, [62035] = 8 }
local RAID_MIN_LEVEL = 60
local ONYXIA_RAID_ID = 684
local ONYXIA_MAP_ID = 249
local ONYXIA_ENCOUNTER_ID = 1084
local ONYXIA_KILL_STATISTIC = 1098
-- Some Legacy criteria use a creature ID and name while the lockout uses the
-- encounter's ID and title. These slots follow the actual raid lockout order.
local CREATURE_ENCOUNTER_IDS = {
    [249790] = 3337, -- Bandalar
    [257638] = 3340, -- Sylvestris Dusksong
    [249787] = 3341, -- Anara Chillwind
    [253861] = 3342, -- Elder Minderel
    [259905] = 3485, -- Ravus and Darlissa
}
local RAID_ENCOUNTER_ALIASES = {
    [3337] = { raidID = 62034, slot = 1, name = "Bandalar, Summit Guardian" },
    [3340] = { raidID = 62034, slot = 4, name = "Sylvestris and Stormwraith" },
    [3341] = { raidID = 62034, slot = 5, name = "Priestess of the Eclipse" },
    [3342] = { raidID = 62034, slot = 6, name = "The Restoration of Ala'ro" },
    [3485] = { raidID = 62035, slot = 6, name = "Torment of the Sayaad" },
}
local raidBossCatalog = {}
local raidEncounterNames = {}
local pvpReputationFactions = {}
local pvpQuestIDs = {}
local pendingSend
local sendSequence = 0
local pendingReceives = {}
local playerRaidGUID, playerRaidLevel

local function knownValue(value, valueType)
    return not iRC:IsSecretValue(value) and type(value) == valueType
end

local function validRank(rank)
    return knownValue(rank, "number") and rank >= 0 and rank <= 14 and rank % 1 == 0
end

local function highestRank(first, second)
    if not validRank(first) then first = nil end
    if validRank(second) and (first == nil or second > first) then return second end
    return first
end

function Progress:GetReportedPVPRank(report)
    if report and report.pvpCharacterVerified and validRank(report.pvpRank) then return report.pvpRank end
end

function Progress:GetReportedChallenges(report, bucket)
    if not report or (bucket == "PVP" and not report.pvpCharacterVerified) then return end
    if bucket == "PVE" and not report.pveCharacterVerified then return end
    if bucket == "BOSSES" and not report.bossesCharacterVerified then return end
    return report[bucket]
end

local function readCurrentPVPRank()
    -- Forever's PvP progression uses its own major-faction rank track.
    if C_MajorFactions and type(C_MajorFactions.GetMajorFactionProgressionInfo) == "function" then
        local ok, info = pcall(C_MajorFactions.GetMajorFactionProgressionInfo, PVP_RANK_FACTION)
        if ok and knownValue(info, "table") then
            local read, rank = pcall(function() return info.renownLevel end)
            if read and validRank(rank) then return rank end
        end
        return nil
    end
    -- Older clients still expose the highest honor rank as an internal ID.
    if type(GetPVPLifetimeStats) == "function" and type(GetPVPRankInfo) == "function" then
        local ok, _, rankID = pcall(GetPVPLifetimeStats)
        if ok and knownValue(rankID, "number") and rankID >= 0 then
            if rankID == 0 then return 0 end
            local infoOK, _, rank = pcall(GetPVPRankInfo, rankID)
            if infoOK and validRank(rank) then return rank end
        end
    end
end

function Progress:ReadLocalPVPRank()
    iRCCharDB = iRCCharDB or {}
    local rank = highestRank(iRCCharDB.confirmedPVPRank, readCurrentPVPRank())
    iRCCharDB.confirmedPVPRank = rank
    return rank
end

local function hasExaltedReputation(factionID)
    local reaction
    if C_Reputation and type(C_Reputation.GetFactionDataByID) == "function" then
        local ok, info = pcall(C_Reputation.GetFactionDataByID, factionID)
        if ok and knownValue(info, "table") then
            local read, value = pcall(function() return info.reaction end)
            if read then reaction = value end
        end
    elseif type(GetFactionInfoByID) == "function" then
        local ok, _, _, standing = pcall(GetFactionInfoByID, factionID)
        if ok then reaction = standing end
    end
    return knownValue(reaction, "number") and reaction >= 8
end

local function hasCompletedQuest(questID)
    local check = C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted or IsQuestFlaggedCompleted
    if type(check) ~= "function" then return false end
    local ok, completed = pcall(check, questID)
    return ok and knownValue(completed, "boolean") and completed
end

local function earnedPVPChallenge(id, rank, ownKey)
    local requiredRank = PVP_RANK_ACHIEVEMENTS[id]
    if requiredRank then return rank ~= nil and rank >= requiredRank end
    if not GetAchievementNumCriteria or not GetAchievementCriteriaInfo then return false end
    local ok, count = pcall(GetAchievementNumCriteria, id)
    if not ok or not knownValue(count, "number") or count < 1 then return false end
    for index = 1, count do
        local read, _, kind, completed, _, required, character, _, asset = pcall(GetAchievementCriteriaInfo, id, index)
        if not read then return false end
        local earnedHere
        if knownValue(kind, "number") and knownValue(asset, "number") and asset > 0 then
            if kind == 46 and knownValue(required, "number") and required == 42000 then
                pvpReputationFactions[id] = asset
                earnedHere = hasExaltedReputation(asset)
            elseif kind == 27 then
                pvpQuestIDs[asset] = true
                earnedHere = hasCompletedQuest(asset)
            end
        end
        if earnedHere == nil then
            earnedHere = knownValue(completed, "boolean") and completed and ownKey ~= ""
                and knownValue(character, "string") and iRC:NormalizeName(character) == ownKey
        end
        if not earnedHere then return false end
    end
    return true
end

function Progress:GetPVPRankTitle(rank, faction)
    if not validRank(rank) or rank == 0 then return nil end
    if not knownValue(faction, "string") then faction = nil end
    if faction ~= "Alliance" and faction ~= "Horde" and type(UnitFactionGroup) == "function" then
        local ok, playerFaction = pcall(UnitFactionGroup, "player")
        if ok and knownValue(playerFaction, "string") then faction = playerFaction end
    end
    local factionID = faction == "Alliance" and 1 or faction == "Horde" and 0 or nil
    local firstRank = Enum and Enum.PvPRanks and Enum.PvPRanks.Rank_1
    local rankID = knownValue(firstRank, "number") and firstRank + rank - 1 or rank + 4
    if factionID ~= nil then
        local key = "PVP_RANK_" .. rankID .. "_" .. factionID
        if type(GetText) == "function" then
            local sex = 2
            if type(UnitSex) == "function" then
                local ok, value = pcall(UnitSex, "player")
                if ok and knownValue(value, "number") then sex = value end
            end
            local ok, title = pcall(GetText, key, sex)
            if ok and knownValue(title, "string") and title ~= "" and title ~= key then return title end
        end
        local title = _G[key]
        if knownValue(title, "string") and title ~= "" then return title end
    end
    if type(GetPVPRankInfo) == "function" then
        local ok, name = pcall(GetPVPRankInfo, rankID, factionID)
        if ok and knownValue(name, "string") and name ~= "" then return name end
    end
    return PVP_RANK_TITLES[faction] and PVP_RANK_TITLES[faction][rank] or "Rank " .. rank
end

function Progress:GetRaidSize(id)
    return RAID_SIZES[tonumber(id)]
end

function Progress:GetRaidBossCount(id)
    return RAID_BOSS_COUNTS[tonumber(id)]
end

local function knownLevel(level)
    return knownValue(level, "number") and level > 0 and level % 1 == 0
end

local function revalidateRaidReport(report, level)
    if not report or not knownLevel(level) or level >= RAID_MIN_LEVEL then return end
    for _, entry in ipairs(report.PVE or {}) do entry.earned = false end
    for _, entry in ipairs(report.BOSSES or {}) do entry.earned = false end
    report.pveCharacterVerified = report.PVE ~= nil
    report.bossesCharacterVerified = report.BOSSES ~= nil
end

local function readRaidCharacter()
    if UnitGUID then
        local ok, guid = pcall(UnitGUID, "player")
        if ok and knownValue(guid, "string") and guid ~= "" then
            if playerRaidGUID ~= guid then playerRaidLevel = nil end
            playerRaidGUID = guid
        end
    end
    if UnitLevel then
        local ok, level = pcall(UnitLevel, "player")
        if ok and knownLevel(level) then playerRaidLevel = level end
    end
    return playerRaidGUID, playerRaidLevel
end

local function characterBossKills(owner, level)
    if not owner or not knownLevel(level) then return end
    iRCCharDB = iRCCharDB or {}
    if type(iRCCharDB.raidBossKills) ~= "table" then iRCCharDB.raidBossKills = {} end
    if iRCCharDB.raidBossKillsOwner ~= owner or level < RAID_MIN_LEVEL then
        -- Earlier records have no identity attached to them. Keep them for
        -- recovery, but rebuild the confirmed list for this character.
        if next(iRCCharDB.raidBossKills) then
            iRCCharDB.unverifiedRaidBossKills = iRCCharDB.raidBossKills
            iRCCharDB.raidBossKills = {}
        end
        iRCCharDB.raidBossKillsOwner = owner
    end
    return iRCCharDB.raidBossKills
end

-- Legacy exposes encounter metadata. Completion flags can belong to the account.
function Progress:GetRaidBossCatalog(raidID, refresh)
    local cached = raidBossCatalog[raidID]
    if cached ~= nil and not refresh then return cached or nil end
    if raidID == ONYXIA_RAID_ID then
        -- Onyxia has a single-boss Legacy challenge, but the live criteria
        -- metadata can be absent or lack a usable ID. Use the raid achievement
        -- ID as a stable boss key across clients, keeping any older criteria ID
        -- for compatibility with existing character records and reports.
        local previous = cached and cached[1]
        local boss = {
            id = ONYXIA_RAID_ID, name = previous and previous.name or "Onyxia",
            encounterID = ONYXIA_ENCOUNTER_ID, lockoutName = "Onyxia", lockoutIndex = 1,
            legacyID = previous and previous.legacyID,
        }
        if GetAchievementNumCriteria and GetAchievementCriteriaInfo then
            local readable, count = pcall(GetAchievementNumCriteria, raidID)
            if readable and knownValue(count, "number") and count == 1 then
                local ok, name, _, _, _, _, _, _, _, _, legacyID = pcall(GetAchievementCriteriaInfo, raidID, 1)
                if ok and knownValue(name, "string") and name ~= "" then boss.name = name end
                if ok and knownValue(legacyID, "number") and legacyID > 0 and legacyID ~= boss.id then
                    boss.legacyID = legacyID
                end
            end
        end
        raidBossCatalog[raidID] = { boss }
        return raidBossCatalog[raidID]
    end
    if not self:GetRaidBossCount(raidID) or not GetAchievementNumCriteria or not GetAchievementCriteriaInfo then return end
    local ok, count = pcall(GetAchievementNumCriteria, raidID)
    if not ok or not knownValue(count, "number") or count ~= self:GetRaidBossCount(raidID) then
        raidBossCatalog[raidID] = cached or false
        return cached or nil
    end
    local metadata, seen = {}, {}
    for index = 1, count do
        local read, name, kind, _, _, _, _, _, asset, _, id = pcall(GetAchievementCriteriaInfo, raidID, index)
        if not read or not knownValue(name, "string") or name == "" or not knownValue(id, "number")
            or id <= 0 or seen[id] then return cached or nil end
        seen[id] = true
        local encounterID
        if knownValue(kind, "number") and knownValue(asset, "number") then
            if kind == 165 then encounterID = asset
            elseif kind == 0 then encounterID = CREATURE_ENCOUNTER_IDS[asset] end
        end
        local alias = RAID_ENCOUNTER_ALIASES[encounterID]
        if alias and alias.raidID ~= raidID then alias = nil end
        metadata[#metadata + 1] = { id = id, name = name, encounterID = encounterID,
            lockoutName = alias and alias.name, lockoutIndex = alias and alias.slot }
    end
    raidBossCatalog[raidID] = metadata
    return metadata
end

-- Raid lockouts belong to the currently logged-in character. Remember them
-- across resets, using the Legacy criteria IDs rather than localized names.
local function readSavedRaidEncounters()
    local lockouts = {}
    if iRC.IsCombatTrafficBlocked and iRC:IsCombatTrafficBlocked() then return lockouts end
    if not GetNumSavedInstances or not GetSavedInstanceInfo or not GetSavedInstanceEncounterInfo then return lockouts end
    local ok, count = pcall(GetNumSavedInstances)
    if not ok or not knownValue(count, "number") then return lockouts end
    for index = 1, math.min(count, 100) do
        local read, name, _, _, _, locked, _, _, raid, _, _, encounters, progress, _, instanceID =
            pcall(GetSavedInstanceInfo, index)
        if read and knownValue(locked, "boolean") and locked and knownValue(raid, "boolean") and raid
            and knownValue(encounters, "number") then
            local lockout = {
                name = knownValue(name, "string") and name or nil,
                instanceID = knownValue(instanceID, "number") and instanceID or nil,
                count = encounters, progress = knownValue(progress, "number") and progress or nil,
                names = {}, positions = {},
            }
            for encounter = 1, math.min(encounters, 100) do
                local found, name, _, dead = pcall(GetSavedInstanceEncounterInfo, index, encounter)
                if found and knownValue(name, "string") and knownValue(dead, "boolean") then
                    lockout.names[name], lockout.positions[encounter] = dead, name
                end
            end
            lockouts[#lockouts + 1] = lockout
        end
    end
    return lockouts
end

local function rememberOnyxiaKill(boss, lockouts, kills)
    if kills[boss.id] then return end
    if boss.legacyID and kills[boss.legacyID] then
        -- Only this character's already-confirmed history is passed here.
        kills[boss.id] = true
        return
    end
    if GetStatistic then
        -- This is a character boss-kill statistic, separate from the
        -- account-wide Conqueror of the Lair achievement.
        local ok, value = pcall(GetStatistic, ONYXIA_KILL_STATISTIC)
        if ok and not iRC:IsSecretValue(value) then
            local count = (type(value) == "string" or type(value) == "number") and tonumber(value)
            if count and count >= 1 and count % 1 == 0 then
                kills[boss.id] = true
                return
            end
        end
    end

    local raidName = "Onyxia's Lair"
    if GetRealZoneText then
        local ok, name = pcall(GetRealZoneText, ONYXIA_MAP_ID)
        if ok and knownValue(name, "string") and name ~= "" then raidName = name end
    end
    for _, lockout in ipairs(lockouts) do
        if lockout.count == 1 and (lockout.instanceID == ONYXIA_MAP_ID or lockout.name == raidName
            or lockout.name == "Onyxia's Lair") then
            local name = lockout.positions[1]
            if name then raidEncounterNames[ONYXIA_RAID_ID] = { [name] = boss.id } end
            if lockout.progress == 1 or name and lockout.names[name] == true then
                kills[boss.id] = true
                return
            end
        end
    end
end

local function rememberSavedRaidKills(raidID, bosses, lockouts, kills)
    if #bosses == 0 then return end
    if raidID == ONYXIA_RAID_ID then rememberOnyxiaKill(bosses[1], lockouts, kills) end
    for _, lockout in ipairs(lockouts) do
        -- Barrow Deeps can also contain an optional encounter outside Legacy.
        if lockout.count == #bosses or (raidID == 62035 and lockout.count == #bosses + 1) then
            local matched, matchedCount, unmatched = {}, 0, {}
            local slotsAgree = true
            for _, boss in ipairs(bosses) do
                local name = lockout.names[boss.name] ~= nil and boss.name or boss.lockoutName
                if name and lockout.names[name] ~= nil and not matched[name] then
                    matched[name] = boss.id
                    matchedCount = matchedCount + 1
                    if boss.lockoutIndex and lockout.positions[boss.lockoutIndex] ~= name then slotsAgree = false end
                else
                    unmatched[#unmatched + 1] = boss
                end
            end
            -- A majority of matching names establishes which raid this lockout
            -- belongs to. Prefer explicit names before checking known slots.
            if matchedCount >= math.ceil(#bosses / 2) then
                local aliases = raidEncounterNames[raidID] or {}
                raidEncounterNames[raidID] = aliases
                for name, id in pairs(matched) do
                    aliases[name] = id
                    if lockout.names[name] then kills[id] = true end
                end
                if #unmatched > 0 and slotsAgree and lockout.count == #bosses then
                    -- On localized clients more than one encounter can have a
                    -- different title. Use the verified slots only if all the
                    -- unmatched encounters map to distinct remaining entries.
                    local resolved, valid = {}, true
                    for _, boss in ipairs(unmatched) do
                        local name = boss.lockoutIndex and lockout.positions[boss.lockoutIndex]
                        if not name or matched[name] or resolved[name] then valid = false break end
                        resolved[name] = boss.id
                    end
                    if valid then
                        for name, id in pairs(resolved) do
                            aliases[name] = id
                            if lockout.names[name] then kills[id] = true end
                        end
                    end
                end
            end
        end
    end
end

function Progress:RecordRaidBossKill(encounterID, encounterName)
    if not IsInInstance then return false end
    local ok, inside, instanceType = pcall(IsInInstance)
    if not ok or not knownValue(inside, "boolean") or not inside
        or not knownValue(instanceType, "string") or instanceType ~= "raid" then return false end
    local owner, level = readRaidCharacter()
    if not owner or not level or level < RAID_MIN_LEVEL then return false end
    local kills = characterBossKills(owner, level)
    local id = knownValue(encounterID, "number") and encounterID or nil
    local name = knownValue(encounterName, "string") and encounterName or nil
    if not id and not name then return false, true end
    for raidID in pairs(RAID_SIZES) do
        local aliasID = name and raidEncounterNames[raidID] and raidEncounterNames[raidID][name]
        for _, boss in ipairs(self:GetRaidBossCatalog(raidID) or {}) do
            if (id and boss.encounterID == id) or (name and (boss.name == name or boss.lockoutName == name)) or aliasID == boss.id then
                kills[boss.id] = true
                return true, true
            end
        end
    end
    return false, true
end

function Progress:GetRaidBossProgress(report, raidID)
    local entries = self:GetReportedChallenges(report, "BOSSES")
    if not entries then return end
    local earned, known = {}, false
    local catalog = self:GetRaidBossCatalog(raidID)
    if not catalog then return end
    for _, entry in ipairs(entries) do earned[entry.id] = entry.earned == true end
    local bosses = {}
    for _, boss in ipairs(catalog) do
        local defeated = earned[boss.id]
        if defeated == nil and boss.legacyID then defeated = earned[boss.legacyID] end
        if defeated ~= nil then known = true end
        bosses[#bosses + 1] = { id = boss.id, name = boss.name, earned = defeated == true }
    end
    if not known then return end
    return bosses
end

function Progress:CountRaidBosses(report)
    local total, earned = 0, 0
    for _, entry in ipairs(self:GetReportedChallenges(report, "PVE") or {}) do
        local count = self:GetRaidBossCount(entry.id)
        if count then
            total = total + count
            local bosses = self:GetRaidBossProgress(report, entry.id)
            if bosses then
                for _, boss in ipairs(bosses) do
                    if boss.earned then earned = earned + 1 end
                end
            elseif entry.earned then
                earned = earned + count
            end
        end
    end
    if total > 0 then return earned, total end
end

local function categoryBucket(categoryID)
    local visited = {}
    while categoryID and categoryID > 0 and not visited[categoryID] do
        visited[categoryID] = true
        local name, parentID = GetCategoryInfo(categoryID)
        local lower = type(name) == "string" and name:lower() or ""
        if lower:find("player vs. player", 1, true) or lower:find("pvp", 1, true)
            or (type(PVP) == "string" and name == PVP) then return "PVP" end
        if lower:find("dungeon", 1, true) or (type(DUNGEONS) == "string" and name == DUNGEONS) then return end
        if lower:find("raid", 1, true) or (type(RAIDS) == "string" and name == RAIDS) then return "PVE" end
        categoryID = tonumber(parentID)
    end
end

function Progress:ReadLocal()
    local result = { PVE = {}, PVP = {}, BOSSES = {}, pvpRank = self:ReadLocalPVPRank() }
    local owner, level = readRaidCharacter()
    local kills = characterBossKills(owner, level)
    result.pveCharacterVerified = kills ~= nil
    result.bossesCharacterVerified = kills ~= nil
    local canRaid = kills ~= nil and level >= RAID_MIN_LEVEL
    if not GetCategoryList or not GetCategoryInfo or not GetCategoryNumAchievements
        or not GetAchievementInfo or not C_Traits or not C_Traits.GetTraitCurrencyForAchievement then
        return result
    end
    local readable, own = pcall(iRC.GetPlayerName, iRC)
    local ownKey = readable and knownValue(own, "string") and iRC:NormalizeName(own) or ""
    iRCCharDB.pvpLegacyEarned = iRCCharDB.pvpLegacyEarned or {}
    local pvpEarned = iRCCharDB.pvpLegacyEarned
    local seen = {}
    for _, categoryID in ipairs(GetCategoryList() or {}) do
        local bucket = categoryBucket(categoryID)
        if bucket then
            for index = 1, GetCategoryNumAchievements(categoryID) or 0 do
                local id, name = GetAchievementInfo(categoryID, index)
                if not iRC:IsSecretValue(id) and not iRC:IsSecretValue(name)
                    and type(id) == "number" and type(name) == "string" and not seen[id] then
                    seen[id] = true
                    local ok, points = pcall(C_Traits.GetTraitCurrencyForAchievement, LEGACY_CURRENCY, id)
                    if ok and not iRC:IsSecretValue(points) and type(points) == "number" and points > 0 then
                        local earned = false
                        if bucket == "PVP" then
                            if not pvpEarned[id] and earnedPVPChallenge(id, result.pvpRank, ownKey) then pvpEarned[id] = true end
                            earned = pvpEarned[id] == true
                        end
                        result[bucket][#result[bucket] + 1] = {
                            id = id, name = name, earned = earned,
                        }
                    end
                end
            end
        end
    end
    local lockouts = canRaid and readSavedRaidEncounters() or {}
    for _, entry in ipairs(result.PVE) do
        local bosses = self:GetRaidBossCatalog(entry.id, true) or {}
        if canRaid then rememberSavedRaidKills(entry.id, bosses, lockouts, kills) end
        local defeated = 0
        for _, boss in ipairs(bosses) do
            local earned = canRaid and kills[boss.id] == true or false
            if earned then defeated = defeated + 1 end
            result.BOSSES[#result.BOSSES + 1] = { id = boss.id, earned = earned }
        end
        -- Send the same character-specific result in both report formats.
        -- The account's completed flag cannot fill in missing boss kills.
        if #bosses > 0 then entry.earned = defeated == #bosses end
    end
    for _, bucket in ipairs(BUCKETS) do
        table.sort(result[bucket], function(a, b) return a.id < b.id end)
    end
    return result
end

local function encode(entries)
    local values = {}
    for _, entry in ipairs(entries or {}) do
        values[#values + 1] = tostring(entry.id) .. (entry.earned and "+" or "-")
    end
    return table.concat(values, ",")
end

local function encodeChunks(entries)
    if #entries > MAX_ENTRIES then return nil end
    local chunks, chunk = {}, ""
    for _, entry in ipairs(entries or {}) do
        local token = tostring(entry.id) .. (entry.earned and "+" or "-")
        if #token > MAX_CHUNK_BYTES then return nil end
        if chunk ~= "" and #chunk + #token + 1 > MAX_CHUNK_BYTES then
            chunks[#chunks + 1], chunk = chunk, ""
        end
        chunk = chunk == "" and token or chunk .. "," .. token
    end
    chunks[#chunks + 1] = chunk
    if #chunks > MAX_PARTS then return nil end
    return chunks
end

local function store(sender, bucket, entries, pvpRank)
    local connection = iRC:GetConnection()
    if not connection then return end
    connection.progressReports = connection.progressReports or {}
    local scope = (iRC.GetGuildDirectoryScope and iRC:GetGuildDirectoryScope()) or ""
    connection.progressReports[scope] = connection.progressReports[scope] or {}
    local key = iRC:NormalizeName(sender)
    local reports = connection.progressReports[scope]
    local report = reports[key] or {}
    if bucket == "PVP" then
        report.pvpRank = validRank(pvpRank) and pvpRank or nil
        report.pvpCharacterVerified = true
    elseif bucket == "PVE" then
        report.pveCharacterVerified = true
    elseif bucket == "BOSSES" then
        report.bossesCharacterVerified = true
    end
    report[bucket] = entries
    if iRC.GetGuildRosterSnapshot then
        for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
            if iRC:NormalizeName(member.name) == key then
                revalidateRaidReport(report, member.level)
                break
            end
        end
    end
    report.receivedAt = time()
    reports[key] = report
    if iRC.RecordRelayReceipt then iRC:RecordRelayReceipt("progress" .. (bucket == "BOSSES" and "PVE" or bucket), sender, sender) end
    if iRC.RaceGrid then iRC.RaceGrid:MarkLocalReportDirty() end
    if iRC.MainUI and iRC.MainUI.frame and iRC.MainUI.frame.category == "Progress" then
        iRC.MainUI:RefreshIfShown()
    end
end

function Progress:Send(force)
    if iRC.DeferLowTraffic and iRC:DeferLowTraffic("traffic:legacy-progress", function() Progress:Send(force) end) then return end
    if not iRC:IsGuildConnectionActive() then return end
    local catalog = self:ReadLocal()
    local playerName = iRC:GetPlayerName()
    local sent = 0
    for _, bucket in ipairs(BUCKETS) do
        local entries = catalog[bucket] or {}
        local rank = bucket == "PVP" and catalog.pvpRank or nil
        local verified = bucket == "PVP" or (bucket == "PVE" and catalog.pveCharacterVerified)
            or (bucket == "BOSSES" and catalog.bossesCharacterVerified)
        if verified and (#entries > 0 or rank ~= nil) then
            local payload = encode(entries)
            local signature = payload .. ":" .. tostring(rank or "")
            if force or self.lastSent == nil or self.lastSent[bucket] ~= signature then
                local chunks = encodeChunks(entries)
                if chunks then
                    sendSequence = sendSequence + 1
                    local transferID = tostring(time()) .. "-" .. tostring(sendSequence)
                    local accepted = true
                    for index, chunk in ipairs(chunks) do
                        local fields = { "PROGRESS", WIRE_VERSION, bucket,
                            transferID, tostring(index), tostring(#chunks),
                            bucket == "PVP" and rank ~= nil and tostring(rank) or "", chunk }
                        fields[#fields + 1] = bucket == "PVP" and PVP_CHARACTER_REPORT or RAID_CHARACTER_REPORT
                        local message = table.concat(fields, "\t")
                        if not iRC:SendAddonTraffic(iRC.Prefix, message, "GUILD") then
                            accepted = false
                            break
                        end
                        sent = sent + 1
                    end
                    if accepted then
                        self.lastSent = self.lastSent or {}
                        self.lastSent[bucket] = signature
                    else
                        self:ScheduleSend(30, true)
                    end
                else
                    iRC:DebugMsg("Character Legacy progress is too large to share.", 2)
                end
            end
            store(playerName, bucket, entries, rank)
        end
    end
    if sent > 0 then iRC:DebugMsg("Character Legacy progress shared (" .. sent .. " categories).", 3) end
end

function Progress:ScheduleSend(delay, force)
    if pendingSend then return end
    pendingSend = true
    C_Timer.After(delay or 2, function()
        pendingSend = nil
        Progress:Send(force)
    end)
end

function Progress:Receive(parts, sender, distribution)
    if distribution ~= "GUILD" or parts[2] ~= WIRE_VERSION
        or (parts[3] ~= "PVE" and parts[3] ~= "PVP" and parts[3] ~= "BOSSES")
        or not iRC:IsGuildMemberName(sender) then return end
    -- Older senders could report account-wide rank or unverified boss history.
    local marker = parts[3] == "PVP" and PVP_CHARACTER_REPORT or RAID_CHARACTER_REPORT
    if parts[9] ~= marker then return end
    local transferID = parts[4]
    local index, total = tonumber(parts[5]), tonumber(parts[6])
    if type(transferID) ~= "string" or not transferID:match("^%d+%-%d+$")
        or not index or index < 1 or index % 1 ~= 0
        or not total or total < 1 or total > MAX_PARTS or total % 1 ~= 0
        or index > total then return end
    local rank
    if parts[3] == "PVP" and parts[7] ~= nil and parts[7] ~= "" then
        rank = tonumber(parts[7])
        if not rank or rank < 0 or rank > 14 or rank % 1 ~= 0 then return end
    end
    local chunk = parts[8] or ""
    if #chunk > MAX_CHUNK_BYTES then return end
    local scope = (iRC.GetGuildDirectoryScope and iRC:GetGuildDirectoryScope()) or ""
    local key = scope .. "\031" .. iRC:NormalizeName(sender) .. "\031" .. parts[3]
    local now = time()
    local transfer = pendingReceives[key]
    if not transfer or transfer.id ~= transferID or now - transfer.startedAt > RECEIVE_TIMEOUT then
        transfer = { id = transferID, total = total, rank = rank, startedAt = now,
            chunks = {}, count = 0 }
        pendingReceives[key] = transfer
    end
    if transfer.total ~= total or transfer.rank ~= rank then return end
    if transfer.chunks[index] then
        if transfer.chunks[index] ~= chunk then pendingReceives[key] = nil end
        return
    end
    transfer.chunks[index] = chunk
    transfer.count = transfer.count + 1
    if transfer.count < total then return end
    pendingReceives[key] = nil
    local entries, seen = {}, {}
    for partIndex = 1, total do
        local part = transfer.chunks[partIndex]
        if not part then return end
        for token in part:gmatch("[^,]+") do
            local id, state = token:match("^(%d+)([+%-])$")
            id = tonumber(id)
            if not id or id < 1 or id > 1000000 or seen[id] or #entries >= MAX_ENTRIES then return end
            seen[id] = true
            entries[#entries + 1] = { id = id, earned = state == "+" }
        end
    end
    if #entries == 0 and rank == nil then return end
    store(sender, parts[3], entries, rank)
    iRC:DebugMsg("Character Legacy " .. parts[3] .. " progress received from "
        .. iRC:FormatPlayerName(sender) .. " (" .. #entries .. " challenges).", 3)
end

function Progress:GetReports(roster)
    local connection = iRC:GetConnection()
    local scope = (iRC.GetGuildDirectoryScope and iRC:GetGuildDirectoryScope()) or ""
    local reports = connection and connection.progressReports and connection.progressReports[scope] or {}
    if not next(reports) then return reports end
    -- The native guild roster can invalidate impossible progress immediately,
    -- even if the affected character is offline or still using an older addon.
    roster = roster or (iRC.GetGuildRosterSnapshot and iRC:GetGuildRosterSnapshot())
    for _, member in ipairs(roster or {}) do
        if knownLevel(member.level) and member.level < RAID_MIN_LEVEL then
            revalidateRaidReport(reports[iRC:NormalizeName(member.name)], member.level)
        end
    end
    return reports
end

function Progress:GetReport(name)
    return self:GetReports()[iRC:NormalizeName(name)]
end

-- Count distinct challenges completed by characters currently in this guild.
-- A missing character report stays unknown; it is never counted as a failure.
function Progress:GetGuildSummary(roster)
    local reports = self:GetReports(roster)
    if not next(reports) then return nil end
    local knownMembers, earned, knownByBucket = 0, { PVE = {}, PVP = {}, BOSSES = {} }, { PVE = 0, PVP = 0, BOSSES = 0 }
    local catalog = self:ReadLocal()
    local raidForBoss, canonicalBossID = {}, {}
    for _, entry in ipairs(catalog.PVE) do
        for _, boss in ipairs(self:GetRaidBossCatalog(entry.id) or {}) do
            raidForBoss[boss.id] = entry.id
            if boss.legacyID then
                raidForBoss[boss.legacyID] = entry.id
                canonicalBossID[boss.legacyID] = boss.id
            end
        end
    end
    local counted = {}
    local playerRanks = {}
    for _, member in ipairs(roster or {}) do
        local key = iRC:NormalizeName(member.name)
        if key ~= "" and not counted[key] then
            counted[key] = true
            local mainName = iRC.Identity and iRC.Identity:GetMainCharacterName(member.name)
            local playerKey = iRC:NormalizeName(mainName or member.name)
            local report = reports[key]
            local rank = self:GetReportedPVPRank(report)
            local pve = self:GetReportedChallenges(report, "PVE")
            local bosses = self:GetReportedChallenges(report, "BOSSES")
            if report and (pve or self:GetReportedChallenges(report, "PVP") or bosses or rank ~= nil) then
                knownMembers = knownMembers + 1
                local reportedRaids, reportedBossIDs = {}, {}
                for _, boss in ipairs(bosses or {}) do
                    reportedBossIDs[boss.id] = true
                    local raidID = raidForBoss[boss.id]
                    if raidID then reportedRaids[raidID] = true end
                end
                if rank ~= nil then
                    playerRanks[playerKey] = math.max(playerRanks[playerKey] or 0, rank)
                end
                for _, bucket in ipairs(BUCKETS) do
                    local challenges = self:GetReportedChallenges(report, bucket)
                    if challenges then knownByBucket[bucket] = knownByBucket[bucket] + 1 end
                    for _, entry in ipairs(challenges or {}) do
                        -- Older clients only report character achievement completion.
                        -- When an individual boss report exists, use its confirmed kills.
                        local canonical = bucket == "BOSSES" and canonicalBossID[entry.id]
                        if entry.earned and (bucket ~= "PVE" or not reportedRaids[entry.id])
                            and not (canonical and reportedBossIDs[canonical]) then
                            local id = canonical or entry.id
                            earned[bucket][id] = earned[bucket][id] or {}
                            earned[bucket][id][playerKey] = true
                        end
                    end
                end
            end
        end
    end
    if knownMembers == 0 then return nil end
    local summary = { knownMembers = knownMembers }
    if knownByBucket.PVE > 0 or knownByBucket.BOSSES > 0 then
        local raids, completed, partial = {}, 0, 0
        for _, entry in ipairs(catalog.PVE) do
            local size = RAID_SIZES[entry.id]
            if size then
                local clearPlayers = earned.PVE[entry.id] or {}
                local count = 0
                for _ in pairs(clearPlayers) do count = count + 1 end
                local raid = { id = entry.id, size = size }
                local bosses = self:GetRaidBossCatalog(entry.id)
                if bosses then
                    local full, half, minimum = 0, 0, nil
                    for _, boss in ipairs(bosses) do
                        local bossCount = count
                        for player in pairs(earned.BOSSES[boss.id] or {}) do
                            if not clearPlayers[player] then bossCount = bossCount + 1 end
                        end
                        if bossCount >= size then full = full + 1 end
                        if bossCount >= size / 2 then half = half + 1 end
                        minimum = minimum and math.min(minimum, bossCount) or bossCount
                    end
                    raid.bossesFull, raid.bossesHalf, raid.bossesTotal = full, half, #bosses
                    count = minimum or count
                end
                local state = count >= size and "CLEARED" or count >= size / 2 and "YELLOW" or "NONE"
                if state == "CLEARED" then completed = completed + 1
                elseif state == "YELLOW" then partial = partial + 1 end
                raid.count, raid.state = count, state
                raids[#raids + 1] = raid
            end
        end
        if #raids > 0 then summary.PVE = { completed = completed, partial = partial, total = #raids, raids = raids } end
    end
    if knownByBucket.PVP > 0 or next(playerRanks) then
        local completed = 0
        for _, entry in ipairs(catalog.PVP) do
            if earned.PVP[entry.id] then completed = completed + 1 end
        end
        local score, highestRank, rankedMembers, knownRanks = 0, 0, 0, 0
        for _, rank in pairs(playerRanks) do
            knownRanks = knownRanks + 1
            if rank > 0 then rankedMembers = rankedMembers + 1 end
            score = score + rank
            highestRank = math.max(highestRank, rank)
        end
        summary.PVP = { completed = completed, total = #catalog.PVP,
            score = knownRanks > 0 and score or nil,
            highestRank = knownRanks > 0 and highestRank or nil,
            rankedMembers = rankedMembers }
    end
    return (summary.PVE or summary.PVP) and summary or nil
end

local events = CreateFrame("Frame")
local lockoutRefreshPending, lockoutRefreshScheduled
local function requestRaidLockouts()
    if not RequestRaidInfo then return end
    if iRC.IsCombatTrafficBlocked and iRC:IsCombatTrafficBlocked() then
        lockoutRefreshPending = true
        return
    end
    lockoutRefreshPending = false
    pcall(RequestRaidInfo)
end

local function scheduleRaidLockoutRefresh()
    if lockoutRefreshScheduled then return end
    lockoutRefreshScheduled = true
    C_Timer.After(1, function()
        lockoutRefreshScheduled = false
        requestRaidLockouts()
    end)
end

events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_LEVEL_UP")
events:RegisterEvent("PLAYER_GUILD_UPDATE")
events:RegisterEvent("ACHIEVEMENT_EARNED")
events:RegisterEvent("RECEIVED_ACHIEVEMENT_LIST")
events:RegisterEvent("BOSS_KILL")
events:RegisterEvent("ENCOUNTER_END")
events:RegisterEvent("UPDATE_INSTANCE_INFO")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
for _, event in ipairs({ "MAJOR_FACTION_RENOWN_LEVEL_CHANGED", "PLAYER_PVP_RANK_CHANGED", "UPDATE_FACTION", "QUEST_TURNED_IN" }) do
    if not C_EventUtils or not C_EventUtils.IsEventValid or C_EventUtils.IsEventValid(event) then
        events:RegisterEvent(event)
    end
end
events:SetScript("OnEvent", function(_, event, unit, encounterName, _, _, success)
    if event == "BOSS_KILL" or event == "ENCOUNTER_END" then
        if event == "ENCOUNTER_END" and (not knownValue(success, "number") or success ~= 1) then return end
        local _, inRaid = Progress:RecordRaidBossKill(unit, encounterName)
        if not inRaid then return end
        scheduleRaidLockoutRefresh()
    elseif event == "PLAYER_LOGIN" then
        readRaidCharacter()
        requestRaidLockouts()
    elseif event == "PLAYER_REGEN_ENABLED" then
        if lockoutRefreshPending then requestRaidLockouts() end
        return
    elseif event == "MAJOR_FACTION_RENOWN_LEVEL_CHANGED" and knownValue(unit, "number") and unit ~= PVP_RANK_FACTION then
        return
    elseif event == "QUEST_TURNED_IN" and (not knownValue(unit, "number") or not pvpQuestIDs[unit]) then
        return
    elseif event == "UPDATE_FACTION" then
        if not pendingSend then
            local earned = iRCCharDB and iRCCharDB.pvpLegacyEarned or {}
            for achievementID, factionID in pairs(pvpReputationFactions) do
                if not earned[achievementID] and hasExaltedReputation(factionID) then
                    Progress:ScheduleSend(3)
                    break
                end
            end
        end
        return
    end
    if event ~= "PLAYER_GUILD_UPDATE" or unit == "player" then
        Progress:ScheduleSend(event == "PLAYER_LOGIN" and (10 + math.random(0, 30)) or 3,
            event == "PLAYER_LOGIN" or event == "PLAYER_GUILD_UPDATE")
    end
end)
if C_Timer and C_Timer.After then
    C_Timer.After(60, function() Progress:ScheduleSend(math.random(0, 30), true) end)
end
if C_Timer and C_Timer.NewTicker then
    C_Timer.NewTicker(1800, function() Progress:ScheduleSend(math.random(0, 60), true) end)
end
