-- Run from the addon directory. No game, network or saved-variable writes.
local rosterRank = 0
local frames = {}

function GetBuildInfo() return "1.15.9", "1", "", 11509 end
function GetGuildInfo() return "Guild", "Guild Master", nil end
function GetNumGuildMembers() return 3 end
function GetGuildRosterInfo(index)
    if index == 1 then return "Player-Realm", "Rank", rosterRank end
    if index == 2 then return "GuildLeader-Realm", "Guild Master", 0 end
    if index == 3 then return "OldAdmin-Realm", "Member", 5 end
end
function GetUnitName() return "Player-Realm" end
function UnitName() return "Player" end
function GetRealmName() return "Realm" end
function CreateFrame()
    local frame = { RegisterEvent = function() end, SetScript = function() end }
    frames[#frames + 1] = frame
    return frame
end
function LibStub(name)
    if name ~= "AceAddon-3.0" then return nil end
    return { NewAddon = function() return {} end }
end

local private = {}
assert(loadfile("iRC_Core.lua"))("iRC", private)
iRCDB, iRCCharDB = {}, {}

assert(private.iRC:IsGuildMaster(), "roster rank 0 retains Guild Master authority when GetGuildInfo has no rank")
rosterRank = 1
assert(not private.iRC:IsGuildMaster(), "nonzero roster ranks do not receive Guild Master authority")

local addon = private.iRC
local connection = {
    active = true, guildMasterRank = 9, guildMasterRankTimestamp = 100,
    rankPermissions = {}, memberPermissions = {}, managementConnectionStatus = {},
}
addon.GetConnection = function() return connection end
assert(not addon:IsGuildMaster(), "an unattributed cached master rank cannot elevate anyone")
connection.managementConnectionStatus.guildMasterRank = { createdBy = "OldAdmin-Realm", relayedBy = "OldAdmin-Realm", createdAt = 100 }
assert(not addon:IsGuildMaster() and not addon:IsGuildMasterName("OldAdmin-Realm"),
    "a saved delegation issued by a former test admin is rejected")
connection.managementConnectionStatus.guildMasterRank = { createdBy = "GuildLeader-Realm", relayedBy = "OldAdmin-Realm", createdAt = 100 }
assert(not addon:IsGuildMaster(), "a claimed native author cannot legitimize an unauthorized relay")
connection.guildMasterRank = 1
connection.managementConnectionStatus.guildMasterRank = { createdBy = "GuildLeader-Realm", relayedBy = "GuildLeader-Realm", createdAt = 100 }
assert(addon:IsGuildMaster(), "the delegation genuinely issued by the native guild master remains usable")
assert(not addon:SetGuildMasterRank(9), "even a delegated guild master cannot grant native master authority")
rosterRank = 2
assert(not addon:IsGuildMaster(), "ranks below the approved guild master rank remain regular members")
connection.guildMasterRankConfirmedValue = 1
connection.guildMasterRank = 9
assert(not addon:IsGuildMaster(), "a raw legacy rank edit cannot replace the last native-approved value")

connection.guildMasterRank = 0
connection.guildMasterRankConfirmedValue = 0
connection.rankPermissions.notesView = 9
assert(not addon:HasGuildPermission("notesView"), "unattributed above-default rank grants are denied")
connection.rankPermissionAuthors = { notesView = { source = "OldAdmin-Realm", rank = 9 } }
assert(not addon:HasGuildPermission("notesView"), "an old administrator cannot grant an expanded rank threshold")
connection.rankPermissionAuthors.notesView = { source = "GuildLeader-Realm", rank = 9 }
assert(addon:HasGuildPermission("notesView"), "a lower rank can receive read access to notes from the real guild master")
connection.rankPermissionAuthors.notesView.rank = 1
assert(not addon:HasGuildPermission("notesView"), "an altered raw rank value cannot exceed its recorded authorization")
connection.rankPermissions.notesView = nil
assert(not addon:HasGuildPermission("notesView"), "removing a raw threshold cannot increase the confirmed permission")
connection.rankPermissionAuthors.notesView.rank = 9
assert(not addon:HasGuildPermission("verification") and not addon:CanAutomaticallyEstablishGuildRules(),
    "reading notes does not grant verification or guild-rule authority")

local key = addon:NormalizeName(addon:GetPlayerName())
connection.memberPermissions[key] = { permissions = { notesManage = true }, source = "GuildLeader-Realm", permissionSender = "OldAdmin-Realm" }
assert(not addon:HasGuildPermission("notesManage"), "a forged source on an old individual permission cannot elevate the member")
connection.memberPermissions[key].permissionSender = "GuildLeader-Realm"
assert(addon:HasGuildPermission("notesManage") and not addon:CanAutomaticallyEstablishGuildRules(),
    "an authorized individual note-management grant remains limited to notes")
connection.memberPermissions[key].notePermissionsTimestamp = 100
assert(not addon:HasGuildPermission("notesManage"), "anonymous cached note permissions cannot grant access")
connection.memberPermissions[key].notePermissionsSource = "GuildLeader-Realm"
connection.memberPermissions[key].notePermissionProof = { notesManage = true }
assert(addon:HasGuildPermission("notesManage"), "a note grant confirmed by the real guild master is accepted")
connection.memberPermissions[key].permissions.notesAdd = true
assert(not addon:HasGuildPermission("notesAdd"), "an old raw note grant cannot expand the confirmed permission mask")
local file = assert(io.open("iRC_Connection.lua"))
local source = file:read("*a"); file:close()
local first = assert(source:find("local function rankHasGuildMasterAuthority(", 1, true))
local last = assert(source:find("local function getRulesAuthority(", first, true))
local relayPermission = assert(load("local iRC = ...\n" .. source:sub(first, last - 1)
    .. "\nreturn rankHasDelegatedPermission", "rule relay permission"))(addon)
assert(not relayPermission(2, connection, addon:GetPlayerName()), "notes-only delegates cannot relay guild rules")
connection.memberPermissions[key].permissions.identity = true
assert(addon:CanAutomaticallyEstablishGuildRules() and relayPermission(2, connection, addon:GetPlayerName()),
    "existing management permissions retain their rule-relay behaviour")

local secretRank = {}
issecretvalue = function(value) return value == secretRank end
rosterRank = secretRank
assert(not addon:IsGuildMasterName("Player-Realm") and not addon:GuildMemberHasPermission("Player-Realm", "identity") and not addon:HasGuildPermission("identity"),
    "unreadable roster authority cannot be replaced by a cached permission")
assert(addon:GetGuildMemberRankIndex("") == nil, "empty sender and author names never resolve to a rank")
issecretvalue = nil

print("Guild Master authority tests passed: native, delegated, lower-rank and unreadable roster handling.")
