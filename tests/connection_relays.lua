local function slice(path, first, last)
    local file = assert(io.open(path, "rb"))
    local source = file:read("*a"):gsub("\r\n", "\n")
    file:close()
    local start = assert(source:find(first, 1, true))
    return source:sub(start, assert(source:find(last, start, true)) - 1)
end

local now = 1800000000
local guild = { guildName = "Example Guild", active = true,
    rulesTimestampHex = string.format("%x", now - 60), rulesTimestampSource = "Original Officer",
    rulesRelayedBy = "Rules Relay", rulesReceivedAt = now,
    guildHomepageIcon = { timestamp = now - 120, editedBy = "Saved Editor" } }
local connection, canReview = guild, false
local iRC = { Colors = setmetatable({}, { __index = function() return "" end }), ColorValues = { Green = { 0, 1, 0 } } }
function iRC:GetConnection() return connection end
function iRC:GetPlayerName() return "Local Player" end
function iRC:NormalizeName(name) return string.lower(name or "") end
function iRC:FormatPlayerName(name) return name end
function iRC:IsGuildConnectionActive() return connection and connection.active == true end
function iRC:IsGuildConnectionBootstrap() return connection and connection.rulesBootstrap == true end
function iRC:IsRulesetBroadcaster() return false, "Elected Relay" end
function iRC:HasGuildPermission(permission) return permission == "verification" and canReview end
function iRC:StylePanelSurface() end
function iRC:Text(key, ...) return string.format(self.L[key], ...) end
assert(loadfile("Localization/enUS.lua"))("iRC", { iRC = iRC })

local function widget(parent)
    local frame = { children = {} }
    if parent then parent.children[#parent.children + 1] = frame end
    function frame:CreateFontString() return widget(self) end
    function frame:SetText(text) self.text = text end
    function frame:SetShown(value) self.shown = value end
    function frame:SetHeight(value) self.height = value end
    function frame:GetHeight() return self.height end
    function frame:SetScript(name, callback) self[name] = callback end
    function frame:SetEnabled(value) self.enabled = value end
    function frame:SetPoint() end
    function frame:SetWidth() end
    function frame:SetTextColor() end
    function frame:SetJustifyH() end
    function frame:SetWordWrap() end
    return frame
end

local content, container, status, detail = widget(), widget(), widget(), widget()
local env = setmetatable({ iRC = iRC, L = iRC.L, time = function() return now end, date = os.date,
    unpack = table.unpack or unpack, connectionContent = content, connectionContainer = container, y = -100, connectionActionsY = -30,
    connectionCard = { status = status, detail = detail }, broadcastButton = widget(), dashboardButton = widget(),
    PALETTE = { muted = { 0.6, 0.6, 0.6 }, text = { 1, 1, 1 } },
    CreateSectionHeader = function(parent) return widget(parent) end,
    CreateSettingsButton = function() return widget() end,
    CreateFrame = function(_, _, parent) return widget(parent) end,
}, { __index = _G })

assert(load(slice("iRC_Core.lua", "local function latestManagementRelay", "function iRC:GetPlayerGuildRankIndex"), "relay storage", "t", env))()
local metadata = slice("iRC_Options.lua", "local function FormatRulesetTime", "settingsFrame = CreateFrame")
local ui = slice("iRC_Options.lua", "local forceSyncButton = CreateSettingsButton", "local homepageDescriptionUI")
assert(load(metadata .. ui, "relay page", "t", env))()

iRC:RecordManagementConnectionStatus("homepage", "Description Author", now - 10, "Description Relay", now, "homepageDescription")
iRC:RecordManagementConnectionStatus("homepage", "Tag Author", now - 20, "Tag Relay", now, "homepageTag")
iRC:RecordManagementConnectionStatus("homepage", "Older Editor", now - 21, "Older Relay", now, "homepageTag")
iRC:RecordRelayReceipt("progressPVE", "PvE Sender", "PvE Sender")
iRC:RecordRelayReceipt("verificationEvidence", "Review Sender", "Review Sender")
iRC:RecordRelayReceipt("directoryCache", "Directory Relay", "Directory Author", now - 90, true)
assert(guild.managementConnectionStatus.homepage.createdBy == "Description Author"
    and guild.managementConnectionStatus.homepageTag.createdBy == "Tag Author",
    "an older update for a different package keeps its own relay without replacing the management summary")

local function row(title)
    for _, frame in ipairs(content.children) do
        if frame.children[1] and frame.children[1].text == title then return frame end
    end
    error("missing relay row " .. title)
end

env.refreshRelayOverview()
assert(detail.text:find("Elected Relay", 1, true))
assert(row("Guild rules package").children[5].text == "Received from: Rules Relay")
assert(row("Guild activity tag").children[3].text == "Source: Tag Author")
assert(row("Guild icon").children[2].text == "Saved" and row("Guild icon").children[3].text == "Source: Saved Editor")
assert(row("PvE progress").children[5].text == "Received from: PvE Sender")
assert(row("Verification reports").shown == false, "private receipts are hidden without permission")
canReview = true
container:OnUpdate(5)
assert(row("Verification reports").shown and row("Verification reports").children[5].text == "Received from: Review Sender")

connection = { guildName = "Next Guild", active = true, rulesBootstrap = true }
env.refreshRelayOverview()
assert(status.text == "Waiting for guild authority" and not detail.text:find("Elected Relay", 1, true))
assert(row("PvE progress").children[2].text == "No relay data", "guild switches cannot leak prior receipts")
assert(row("Relayed guild directory reports").children[5].text == "Received from: Directory Relay")
connection = nil
env.refreshRelayOverview()
assert(row("Guild rules package").shown == false and row("Relayed guild directory reports").shown,
    "unguilded clients can still inspect public relays")
print("PASS: separate relay metadata, legacy fallback, live receipt refresh, permissions and guild switches")
