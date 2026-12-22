-- Run from the addon directory. Exercise the real guild list and draft preview
-- with lightweight frames; no game, saved-variable, or network writes occur.
unpack = table.unpack
date = os.date
local now, created, methods = 1800000000, {}, {}
local function widget(kind, parent, template)
    local object = { kind = kind, parent = parent, template = template,
        children = {}, scripts = {}, hooks = {}, points = {}, shown = true, mouseEnabled = kind == "Button" }
    setmetatable(object, { __index = function(_, key)
        if methods[key] then return methods[key] end
        if key:match("^Set") or key:match("^Register") or key == "Raise" then return function() end end
    end })
    if parent then parent.children[#parent.children + 1] = object end
    created[#created + 1] = object
    return object
end
function methods:SetSize(width, height) self.width, self.height = width, height end
function methods:SetWidth(width) self.width = width end
function methods:SetHeight(height) self.height = height end
function methods:GetWidth() return self.width or self.parent and self.parent:GetWidth() or 675 end
function methods:GetHeight() return self.height or 1 end
function methods:SetParent(parent) self.parent = parent end
function methods:GetParent() return self.parent end
function methods:SetPoint(...) self.points[#self.points + 1] = { ... } end
function methods:ClearAllPoints() self.points = {} end
function methods:SetText(value)
    if self.fontString then self.fontString:SetText(value) else self.label = value end
end
function methods:SetTextColor(red, green, blue) self.textColor = { red, green, blue } end
function methods:GetTextColor() return table.unpack(self.textColor or { 1, 1, 1 }) end
function methods:GetText() return self.label or "" end
function methods:SetFormattedText(format, ...) self:SetText(string.format(format, ...)) end
function methods:SetFontString(fontString) self.fontString = fontString end
local function plainText(value)
    return tostring(value or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", "")
end
function methods:GetStringWidth() return #plainText(self:GetText()) * 7 end
function methods:GetStringHeight()
    local count, width = 0, math.max(1, self:GetWidth())
    for line in (plainText(self:GetText()) .. "\n"):gmatch("(.-)\n") do
        count = count + (self.wordWrap == false and 1 or math.max(1, math.ceil(#line * 7 / width)))
    end
    return count * 14
end
function methods:SetWordWrap(value) self.wordWrap = value end
function methods:CreateFontString(_, _, template) return widget("FontString", self, template) end
function methods:CreateTexture(_, layer)
    local texture = widget("Texture", self)
    texture.layer = layer
    return texture
end
function methods:SetColorTexture(...) self.colorTexture = { ... } end
function methods:CreateLine() return widget("Line", self) end
function methods:CreateAnimationGroup() return widget("AnimationGroup", self) end
function methods:CreateAnimation() return widget("Animation", self) end
function methods:Play() self.playing = true end
function methods:Stop() self.playing = false end
function methods:SetAlpha(value) self.alpha = value end
function methods:SetTexture(value) self.texture = value end
function methods:GetTexture() return self.texture end
function methods:RegisterEvent(event) self.events = self.events or {}; self.events[event] = true end
function methods:UnregisterAllEvents() self.events = {} end
function methods:SetScript(event, callback) self.scripts[event] = callback end
function methods:HookScript(event, callback)
    self.hooks[event] = self.hooks[event] or {}
    self.hooks[event][#self.hooks[event] + 1] = callback
end
function methods:Fire(event, ...)
    if self.scripts[event] then self.scripts[event](self, ...) end
    for _, callback in ipairs(self.hooks[event] or {}) do callback(self, ...) end
end
function methods:Show()
    if not self.shown then self.shown = true; self:Fire("OnShow") end
end
function methods:Hide()
    if self.shown then self.shown = false; self:Fire("OnHide") end
end
function methods:SetShown(value) if value == true then self:Show() else self:Hide() end end
function methods:IsShown() return self.shown end
function methods:IsVisible() return self.shown and (not self.parent or self.parent:IsVisible()) end
function methods:EnableMouse(value) self.mouseEnabled = value == true end
function methods:GetFrameLevel() return 1 end
function methods:GetVerticalScroll() return self.verticalScroll or 0 end
function methods:SetVerticalScroll(value) self.verticalScroll = value end
function CreateFrame(kind, _, parent, template) return widget(kind, parent, template) end
function GetTime() return now end
function time() return now end
function UnitFactionGroup() return "Alliance" end
UIParent = widget("Root")
C_Timer = { After = function(_, callback) callback() end }

local guildKey, rosterReads = "example guild", 0
local roster = {
    { name = "First Main", classFile = "MAGE", class = "Mage", level = 60, online = true },
    { name = "Second Main", classFile = "PALADIN", class = "Paladin", level = 60, online = true },
    { name = "Third Main", classFile = "MAGE", class = "Mage", level = 15, online = true },
    { name = "Fourth Main", classFile = "WARRIOR", class = "Warrior", level = 25, online = false },
    { name = " first-main ", classFile = "MAGE", class = "Mage", level = 60, online = true },
    { name = "THIRD MAIN", classFile = "MAGE", class = "Mage", level = 15, online = true },
    { name = "", classFile = "MAGE", class = "Mage", level = 60, online = true },
}
local rules = { raceLock = false, classLock = false, requireIRC = true, guildMapEnabled = true }
local live = { guildName = "Example Guild", name = "Reporter Main", guid = "Player-1-Reporter",
    race = "HUMAN", faction = "Alliance", timestamp = now - 120, members = 4,
    activeLevel60 = 2, activeMembers = 4, activePlayers = 3, rulesKnown = true, rules = rules,
    classes = { MAGE = 2, PALADIN = 1, WARRIOR = 1 }, guildDescription = "Saved guild description",
    guildDescriptionTimestamp = now - 3600, guildDescriptionEditedBy = "Editor Main",
    guildHomepageIcon = 1, guildHomepageTag = "PVE", guildContacts = "Saved Contact",
    classBreakdownMode = "ALL", classBreakdownMinLevel = 1, classBreakdownMaxLevel = 60,
}
local addon = { ColorValues = { Orange = { 1, .59, .09 }, Green = { .3, 1, .35 }, Yellow = { 1, 1, 0 }, Gray = { .5, .5, .5 } },
    Colors = setmetatable({}, { __index = function() return "" end }),
    GuildHomepageIcons = { "SavedIcon", "DraftIcon" } }
local private = { iRC = addon }
function addon:IsForeverClient() return false end
function addon:GetGuildDirectoryScope() return "s-18-3-10-0-pve" end
function addon:GetGuildDirectoryRulesetLabel(scope)
    return scope and scope:match("%-pvp$") and "PvP" or "PvE"
end
function addon:Text(key, ...)
    local value = self.L and self.L[key] or key
    return select("#", ...) > 0 and string.format(value, ...) or value
end
function addon:NormalizeName(name)
    return tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%-", " "):gsub("%s+", " "):lower()
end
function addon:FormatPlayerName(name) return name end
function addon:IsSecretValue() return false end
function addon:FormatInviteContactName(name) return name end
function addon:GetPlayerName() return "First Main" end
function addon:GetGuildKey() return guildKey end
function addon:GetGuildRosterSnapshot() rosterReads = rosterReads + 1; return roster end
function addon:GetGuildRosterRows() rosterReads = rosterReads + 1; return roster end
function addon:GetConnectionRules() return rules end
function addon:IsGuildConnectionActive() return true end
function addon:GetProgressionMode(value) return value and value.progression or "NONE" end
function addon:GetMaxLevelProgressionMode(value) return value and value.maximumProgression or "SELF_FOUND" end
function addon:NormalizeGuildClass(value) return value or "" end
function addon:GetClassDisplayName(value) return value end
function addon:GetSettings() return {} end
function addon:OpenWhisper() error("the preview must not contact players") end
addon.RaceGrid = { GetLocalReport = function() return live end }
assert(loadfile("Localization/enUS.lua"))("iRC", private)
local coreFile = assert(io.open("iRC_Core.lua", "r"))
local coreSource = coreFile:read("*a"); coreFile:close()
local paletteStart = assert(coreSource:find("local PANEL_BACKDROP", 1, true))
local paletteEnd = assert(coreSource:find("function iRC:StyleScrollFrame", paletteStart, true))
assert(load("local iRC = ...\n" .. coreSource:sub(paletteStart, paletteEnd - 1), "@iRC_Core.lua"))(addon)

do
    local window = widget("Frame")
    local tab = widget("Button", window)
    local label = tab:CreateFontString()
    addon:StylePanelNavigation(tab)
    addon:UpdatePanelNavigation(tab, label, true, false)
    assert(tab.panelAccent:IsShown() and tab.panelSelection:IsShown() and not tab.panelFace:IsShown(),
        "the active page has a selection marker")
    addon:UpdatePanelNavigation(tab, label, true, true)
    assert(not tab.panelAccent:IsShown() and tab.panelHover.alpha == 0 and tab.panelFace.alpha < 1,
        "locked pages look unavailable")
    addon:UpdatePanelNavigation(tab, label, false, false)
    assert(not tab.panelSelection:IsShown() and tab.panelHover.alpha == 1 and tab.panelFace:IsShown() and tab.panelFace.alpha == 1,
        "inactive available pages keep their button background and hover")
    local filter = addon:CreatePanelFilterButton(window, 76, 24, "Online")
    addon:UpdatePanelNavigation(filter, filter.text, true)
    assert(filter.text:GetText() == "Online" and filter.panelAccent:IsShown()
        and filter.panelAccent.points[1][1] == "BOTTOMLEFT" and filter.panelAccent.points[2][1] == "BOTTOMRIGHT",
        "toolbar filters show a bottom selection marker")
    local close = addon:CreatePanelCloseButton(window, function() window:Hide() end)
    close:Fire("OnClick")
    assert(not window:IsShown(), "the custom close button closes its window directly")
end

-- Loading only this real source prefix avoids unrelated Lua 5.1-only contact
-- loops later in the file when the standalone runner uses newer Lua syntax.
local sourceFile = assert(io.open("iRC_MainUI.lua", "r"))
local source = sourceFile:read("*a")
sourceFile:close()
local boundary = assert(source:find("-- Page refresh and window lifecycle", 1, true))
local render = assert(load(source:sub(1, boundary - 1)
    .. "\nreturn { create = makeRaceCard, set = setRaceCard, height = guildCardHeight, ui = UI, overview = updateGuildOverview,"
    .. " memberSearch = applyMemberSearch, memberSort = createMemberSortDropdown, progress = updateProgress, guildLog = updateGuildLog,"
    .. " createVerificationPulse = createVerificationAttentionPulse, createMemberMenu = createGuildMemberMenu,"
    .. " directory = function(frame, view, filter) guildStatsView, guildStatsFilter = view, filter; return updateRaceOverview(frame) end }",
    "@iRC_MainUI.lua"))("iRC", private)

do
    local window = widget("Frame")
    local tab = widget("Button", window)
    render.ui.frame = { tabs = { ["Verification Management"] = tab } }
    render.createVerificationPulse(tab)
    local count, reads, allowed, relevant = 1, 0, true, true
    addon.ConnectionDashboard = { GetNeedsAttentionCount = function()
        reads = reads + 1
        return count, relevant
    end }
    function addon:HasGuildPermission(permission) return allowed and permission == "verification" end
    render.ui:UpdateVerificationAttention()
    assert(tab.attentionTint:IsShown() and tab.attentionPulse.playing, "verification pulses while attention is needed")
    count = 0
    render.ui:UpdateVerificationAttention()
    assert(not tab.attentionTint:IsShown() and not tab.attentionPulse.playing, "resolving the last issue clears the pulse")
    count = 1
    render.ui:UpdateVerificationAttention()
    tab:Hide()
    tab:Fire("OnHide")
    local lastRead = reads
    render.ui:UpdateVerificationAttention()
    assert(not tab.attentionPulse.playing and reads == lastRead, "hidden tabs stop animating and skip attention checks")
    tab:Show()
    allowed = false
    render.ui:UpdateVerificationAttention()
    assert(not tab.attentionTint:IsShown() and reads == lastRead, "incident-only access does not expose verification alerts")
    allowed, relevant = true, false
    render.ui:UpdateVerificationAttention()
    assert(not tab.attentionTint:IsShown(), "a hidden Needs attention filter does not trigger a pulse")
    addon.ConnectionDashboard, addon.HasGuildPermission, render.ui.frame = nil, nil, nil
end

local function deepCopy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, entry in pairs(value) do result[key] = deepCopy(entry) end
    return result
end
local function equal(first, second)
    if type(first) ~= type(second) then return false end
    if type(first) ~= "table" then return first == second end
    for key, entry in pairs(first) do if not equal(entry, second[key]) then return false end end
    for key in pairs(second) do if first[key] == nil then return false end end
    return true
end
local function visibleText(root)
    local texts = {}
    local function append(object)
        if not object:IsVisible() then return end
        if object.kind == "FontString" then texts[#texts + 1] = object:GetText() end
        for _, child in ipairs(object.children) do append(child) end
    end
    append(root)
    return table.concat(texts, "\n")
end

local parent = widget("Container", UIParent)
parent:SetSize(675, 900)
local card = render.create(parent)
card:SetWidth(651)
for _, sample in ipairs({
    { age = 5 * 86400, color = addon.ColorValues.Green },
    { age = 5 * 86400 + 1, color = addon.ColorValues.Yellow },
    { age = 10 * 86400, color = addon.ColorValues.Yellow },
    { age = 10 * 86400 + 1, color = { 1, 0.32, 0.28 } },
    { age = 15 * 86400, color = { 1, 0.32, 0.28 } },
    { color = addon.PanelColors.muted },
}) do
    local snapshot = deepCopy(live)
    snapshot.timestamp = sample.age and now - sample.age or nil
    render.set(card, snapshot, true)
    assert(equal(card.rowAge.textColor, sample.color) and equal(card.freshness.textColor, sample.color),
        "the list and expanded update texts use the same freshness color and reset on row reuse")
end
render.set(card, live, false)
local compactHeight = render.height(live, false)
assert(compactHeight <= 44 and card:GetHeight() == compactHeight, "collapsed guilds occupy a slim single-line row")
assert(card.header and card.header.kind == "Button" and card.header:GetHeight() == compactHeight,
    "the clickable guild header retains the collapsed row height")
assert(card.details and not card.details:IsVisible(), "the detail panel starts hidden beneath the row")
assert(not card.groupOutline:IsVisible() and not card.groupBackground:IsVisible(),
    "collapsed rows do not retain expanded group styling")
assert(card.tag:IsVisible() and card.tag:GetText():find("PvE", 1, true), "keywords remain visible while collapsed")
assert(not card.classBar:IsVisible(), "class distribution belongs to expanded information")
assert(not visibleText(card):find("#1", 1, true), "the directory card never displays ranking")
assert(not visibleText(card):find(live.guildDescription, 1, true), "the compact list does not include the full description")

-- A saved numeric-string timestamp should show the same age and metadata as a
-- numeric timestamp, rather than crashing a card during report restoration.
local numericMetadata, numericFreshness = card.reportMetadata, card.freshness:GetText()
local stringTimestamp = deepCopy(live)
stringTimestamp.timestamp = tostring(stringTimestamp.timestamp)
render.set(card, stringTimestamp, false)
assert(card.reportMetadata == numericMetadata and card.freshness:GetText() == numericFreshness,
    "restored numeric-string report timestamps render consistently")

local unmeasuredCard = render.create(parent)
unmeasuredCard:SetWidth(0)
render.set(unmeasuredCard, live, false)
for _, stat in ipairs(unmeasuredCard.stats) do
    assert(stat:GetWidth() > 0 and stat:GetWidth() < 675, "newly anchored cards never create negative stat widths")
end

-- Resolve the anchors stored by the lightweight widgets so the regression
-- checks the actual visible columns, including at the narrower editor width.
local function anchorFraction(point)
    if point:find("LEFT", 1, true) then return 0 end
    if point:find("RIGHT", 1, true) then return 1 end
    return 0.5
end
local function horizontalBounds(object, root)
    if object == root then return 0, root:GetWidth() end
    local anchors = {}
    for _, point in ipairs(object.points) do
        local relative, relativePoint, offset
        if type(point[2]) == "table" then
            relative, relativePoint, offset = point[2], point[3] or point[1], point[4] or 0
        else
            relative, relativePoint, offset = object.parent, point[1], point[2] or 0
        end
        local left, right = horizontalBounds(relative, root)
        anchors[#anchors + 1] = { fraction = anchorFraction(point[1]),
            position = left + (right - left) * anchorFraction(relativePoint) + offset }
    end
    local width = object.width
    if not width then
        for _, first in ipairs(anchors) do
            for _, second in ipairs(anchors) do
                if second.fraction ~= first.fraction then
                    width = (second.position - first.position) / (second.fraction - first.fraction)
                end
            end
        end
    end
    width = width or object:GetWidth()
    local anchor = assert(anchors[1], "visible columns have an anchor")
    local left = anchor.position - width * anchor.fraction
    return left, left + width
end
local function assertRowColumns(row, width, statCount)
    assert(row:GetHeight() <= 44, "names and metrics stay in one slim row")
    assert(row.race.wordWrap == false and row.tag.wordWrap == false, "guild names and tags never wrap")
    local fields = { row.iconFrame, row.race, row.tag }
    for index, stat in ipairs(row.stats) do
        local visible = index <= (statCount or #row.stats)
        assert(not stat.label or not stat.label:IsVisible(), "metric labels belong to shared column headings")
        assert(stat.value:IsVisible() == visible, "the current view controls which metrics are visible")
        if visible then
            fields[#fields + 1] = stat
            assert(stat.value:GetStringWidth() <= stat:GetWidth(), "the metrics fit their aligned numeric columns")
        end
    end
    if row.rowAge:IsVisible() then fields[#fields + 1] = row.rowAge end
    fields[#fields + 1] = row.expandButton
    local previousRight = 0
    for _, field in ipairs(fields) do
        local left, right = horizontalBounds(field, row)
        assert(right > left and left >= previousRight and right <= width,
            "guild name, tag, metrics, age, and expansion control stay in nonoverlapping columns")
        previousRight = right
    end
end
local longName = deepCopy(live)
longName.guildName = string.rep("A long guild name ", 8)
longName.activeMembers, longName.activePlayers, longName.members = 987, 999, 1000
longName.rules = deepCopy(rules)
longName.rules.classLock, longName.rules.guildClass = true, "PALADIN"
for _, width in ipairs({ 651, 630, 629, 496 }) do
    card:SetWidth(width)
    render.set(card, longName, false)
    assertRowColumns(card, width)
    assert(card.tag:IsVisible() and card.tag:GetText():find("Class-Locked", 1, true),
        "narrow rows preserve mandatory classification beside long guild names")
    local tagLeft, tagRight = horizontalBounds(card.tag, card)
    assert(tagRight - tagLeft >= card.tag:GetStringWidth(), "mandatory tags retain enough room to stay readable")
    assert(card.rowAge:IsVisible() == (width >= 630), "the update-age column yields space in narrow previews")
end
card:SetWidth(651)
render.set(card, live, false)

card:SetWidth(496)
render.set(card, live, true)
assert(card.metaHit:IsVisible() and visibleText(card):find(numericFreshness, 1, true),
    "narrow rows keep the full report age in their expanded details")
card:SetWidth(651)
render.set(card, live, true)
assert(render.height(live, true) > compactHeight and card.classBar:IsVisible(), "expanding reveals more information")
assert(card.details:IsVisible() and card.header:GetHeight() == compactHeight,
    "expansion reveals a separate panel without stretching the clickable row")
assert(card.groupOutline:IsVisible() and card.groupBackground:IsVisible(),
    "one visible group joins the selected header to its expanded details")
assert(card.detailsGuildName:IsVisible() and card.detailsGuildName:GetText() == live.guildName,
    "the expanded details clearly identify their guild")
assert(visibleText(card):find(live.guildDescription, 1, true), "expanded information includes the guild description")
assert(visibleText(card):find("Saved Contact", 1, true), "expanded information includes published contacts")
local raidPreview = deepCopy(live)
raidPreview.progress = { PVE = { completed = 1, partial = 1, total = 3, raids = {
    { id = 684, count = 40, size = 40, state = "CLEARED" },
    { id = 62034, count = 10, size = 20, state = "YELLOW" },
    { id = 62035, count = 0, size = 10, state = "NONE" },
} } }
addon.Colors.Green, addon.Colors.Yellow, addon.Colors.Gray, addon.Colors.Reset =
    "|cFF00FF00", "|cFFFFFF00", "|cFF808080", "|r"
for _, width in ipairs({ 496, 651 }) do
    card:SetWidth(width)
    render.set(card, raidPreview, false, "PVE")
    assertRowColumns(card, width, 1)
    assert(card.stats[1].value:GetText() == "|cFF00FF001|r+|cFFFFFF001|r",
        "the leaderboard keeps full and half-team clears together")
end
render.set(card, raidPreview, true, "PVE")
local raidRichText = card.progressText:GetText()
local raidText = plainText(raidRichText)
assert(raidText:find("Onyxia's Lair: Cleared (1/1)", 1, true)
    and raidText:find("Hyjal Summit: Cleared (13/13)", 1, true)
    and raidText:find("Barrow Deeps: Not cleared (0/8)", 1, true)
    and not raidText:find("40/40", 1, true),
    "raid details show boss totals while member counts still decide clear status")
assert(raidRichText:find("|cFF00FF00Cleared (1/1)|r", 1, true)
    and raidRichText:find("|cFFFFFF00Cleared (13/13)|r", 1, true),
    "full guild clears are green and half-team clears remain yellow")
local barrow = raidPreview.progress.PVE.raids[3]
barrow.bossesFull, barrow.bossesHalf, barrow.bossesTotal = 1, 2, 8
render.set(card, raidPreview, true, "PVE")
assert(card.progressText:GetText():find("Barrow Deeps: |cFFFFFF00In progress (2/8)|r", 1, true),
    "partial raids display the actual number of bosses with guild credit")
barrow.bossesFull = 2
render.set(card, raidPreview, true, "PVE")
assert(card.progressText:GetText():find("Barrow Deeps: |cFF00FF00In progress (2/8)|r", 1, true),
    "bosses with a full team of guild members use green")
addon.Colors.Green, addon.Colors.Yellow, addon.Colors.Gray, addon.Colors.Reset = nil, nil, nil, nil
render.set(card, live, false)
assert(not card.classBar:IsVisible() and not visibleText(card):find("Saved Contact", 1, true), "collapsing hides expanded children")
assert(not card.details:IsVisible(), "collapsing hides the detail panel")
assert(not card.groupOutline:IsVisible() and not card.groupBackground:IsVisible(),
    "collapsing clears the selected group styling")

do
    local oldFrame, oldRefresh, oldProgress = render.ui.frame, render.ui.Refresh, addon.Progress
    local oldAchievementInfo, oldIsSecret = GetAchievementInfo, addon.IsSecretValue
    local savedGlobals = {}
    for _, key in ipairs({ "UnitName", "UnitIsVisible", "GetNumSubgroupMembers", "UnitIsPlayer", "UnitGUID",
        "UnitTokenFromGUID", "SetPortraitTexture" }) do savedGlobals[key] = { _G[key] } end
    local restrictedToken = {}
    addon.IsSecretValue = function(_, value) return rawequal(value, restrictedToken) end
    roster[1].guid, roster[2].guid, roster[3].guid, roster[3].race = "Player-First", "Player-Second", "Player-Third", "GNOME"
    local thirdVisible, unavailablePortrait = false, false
    function UnitName(unit)
        if unit == "player" then return "First Main" end
        if unit == "party1" then return "Third Main" end
    end
    function UnitIsVisible(unit) return unit == "player" or unit == "party1" and thirdVisible end
    function UnitIsPlayer(unit) return unit == "player" or unit == "party1" end
    function UnitGUID(unit) return unit == "player" and "Player-First" or unit == "party1" and "Player-Third" or nil end
    local tokens = { ["Player-First"] = "player", ["Player-Second"] = "player", ["Player-Third"] = "party1" }
    function UnitTokenFromGUID(guid) return tokens[guid] end
    function SetPortraitTexture(texture, unit)
        if not unavailablePortrait then texture:SetTexture("portrait:" .. UnitGUID(unit)) end
    end
    function GetNumSubgroupMembers() return 1 end
    function GetAchievementInfo(id)
        return id, "Challenge " .. id, 0, false, nil, nil, nil, "", nil, 1000 + id
    end
    local reports = {
        ["first main"] = { PVE = { { id = 1, earned = true }, { id = 2, earned = true } }, pvpRank = 8 },
        ["second main"] = { PVE = { { id = 1, earned = true } }, pvpRank = 11 },
        ["third main"] = { PVE = { { id = 1, earned = true }, { id = 2, earned = true }, { id = 3, earned = true } } },
        ["fourth main"] = { PVE = { { id = 1, earned = false } } },
    }
    addon.Progress = {
        GetReports = function() return reports end,
        GetReportedChallenges = function(_, report, bucket) return report and report[bucket] end,
        GetReportedPVPRank = function(_, report) return report and report.pvpRank end,
        GetPVPRankTitle = function(_, rank) if rank > 0 then return "Title " .. rank end end,
    }
    local frame = {
        category = "Progress", progressRows = {}, scroll = widget("ScrollFrame", parent),
        contentTitle = widget("FontString", parent), contentSubtitle = widget("FontString", parent),
    }
    frame.scroll:SetHeight(300)
    frame.scrollContent = widget("Frame", frame.scroll)
    frame.scrollContent:SetWidth(651)
    render.ui.frame = frame
    render.ui.Refresh = function() render.progress(frame) end

    render.progress(frame)
    local podium = frame.progressPodium
    assert(podium:IsShown() and podium.cards[1].entry.name == "Third Main"
        and podium.cards[2].entry.name == "First Main" and podium.cards[3].entry.name == "Second Main",
        "the PvE podium ranks the three leading guild characters by earned challenges")
    assert(#frame.progressEntries == 4 and frame.progressEntries[4].name == "Fourth Main",
        "the roster keeps zero-progress members and deduplicates aliases")
    assert(podium.cards[1].points[1][1] == "BOTTOM" and podium.cards[2].points[1][1] == "BOTTOMLEFT"
        and podium.cards[3].points[1][1] == "BOTTOMRIGHT"
        and podium.cards[1]:GetHeight() > podium.cards[2]:GetHeight(),
        "the lead card sits higher between the two runners-up")
    local thirdIcon = "Interface\\Icons\\Achievement_Character_Gnome_Male"
    local secondIcon = "Interface\\Icons\\Spell_Holy_HolyBolt"
    assert(podium.cards[2].icon.texture == "portrait:Player-First" and podium.cards[1].icon.texture == thirdIcon
        and podium.cards[3].icon.texture == secondIcon,
        "visible players use their portrait and unavailable players use a race or class icon")
    assert(podium.events.UNIT_PORTRAIT_UPDATE)
    thirdVisible = true
    podium:Fire("OnEvent", "UNIT_PORTRAIT_UPDATE", "party1")
    assert(podium.cards[1].icon.texture == "portrait:Player-Third", "a newly visible member gets their portrait")
    unavailablePortrait, tokens["Player-Third"] = true, restrictedToken
    podium:Fire("OnEvent", "UNIT_PORTRAIT_UPDATE", "player")
    assert(podium.cards[1].icon.texture == thirdIcon and podium.cards[2].icon.texture ~= "portrait:Player-First",
        "restricted tokens and silent native failures fall back without leaving an old portrait on the card")
    unavailablePortrait, tokens["Player-Third"] = false, "party1"
    podium:Fire("OnEvent", "UNIT_PORTRAIT_UPDATE", "player")
    frame.scroll:SetVerticalScroll(frame.progressRowsTop + 45)
    render.ui:RenderProgressRows()
    assert(frame.progressRows[1].entry.name == "First Main", "scrolling reuses rows below the podium")

    podium.cards[2]:Fire("OnClick")
    assert(frame.progressSelectedName == "First Main" and not podium:IsShown() and frame.progressRowsTop == 0,
        "selecting a podium member opens their challenge list at the top")
    assert(next(podium.events) == nil, "hidden podiums stop listening for portrait events")
    assert(frame.progressRows[1].name:GetText() == "Challenge 1" and frame.progressRows[1].icon.texture == 1001,
        "the detail list shows the achievement's name and icon")

    local oldPVE = reports["first main"].PVE
    reports["first main"].PVE = { { id = 62035, earned = false } }
    function addon.Progress:GetRaidBossProgress(_, id)
        if id ~= 62035 then return end
        return { { name = "Chillhowl", earned = true }, { name = "Elder Tangleclaw", earned = false },
            { name = "Amethrax", earned = true }, { name = "Sonya Darkhallow", earned = false },
            { name = "Well of Sorrow", earned = false }, { name = "Khalith the Dreadspinner", earned = false },
            { name = "Del'lynar Songwood", earned = false }, { name = "Ravus and Darlissa", earned = false } }
    end
    function addon.Progress:CountRaidBosses() return 2, 8 end
    render.progress(frame)
    assert(frame.contentSubtitle:GetText() == "2/8 bosses" and #frame.progressEntries == 9
        and frame.progressEntries[1].status == "2/8 bosses"
        and frame.progressEntries[2].status == "Defeated" and frame.progressEntries[3].status == "Unconfirmed",
        "a character's raid detail shows individual confirmed bosses and the partial clear count")
    reports["first main"].PVE = oldPVE
    addon.Progress.GetRaidBossProgress, addon.Progress.CountRaidBosses = nil, nil

    frame.progressSelectedName, frame.progressBucket = nil, "PVP"
    render.progress(frame)
    assert(podium:IsShown() and podium.cards[1].entry.name == "Second Main"
        and podium.cards[1].status:GetText() == "Title 11" and podium.cards[2].entry.name == "First Main"
        and not podium.cards[3]:IsShown(), "the PvP podium uses reported titles and hides unused places")
    assert(frame.progressEntries[3].status == "No report", "missing reports stay distinct from zero progress")
    podium.cards[2]:Fire("OnClick")
    reports["first main"].pvpRank = 12
    frame.progressSelectedName = nil
    render.progress(frame)
    local winner = podium.cards[1]
    assert(winner.icon.texture == "portrait:Player-First",
        "the portrait refreshes when the ranked character changes while the podium is hidden")
    reports = {}
    render.progress(frame)
    assert(not podium:IsShown() and frame.progressRowsTop == 0 and frame.progressRows[1]:IsShown(),
        "rosters without progress show normal member rows without a podium")
    render.ui.frame, render.ui.Refresh, addon.Progress = oldFrame, oldRefresh, oldProgress
    GetAchievementInfo, addon.IsSecretValue = oldAchievementInfo, oldIsSecret
    for key, value in pairs(savedGlobals) do _G[key] = value[1] end
    roster[1].guid, roster[2].guid, roster[3].guid, roster[3].race = nil, nil, nil, nil
    print("PASS: PvE and PvP podiums, native portraits, fallbacks, scrolling and challenge details")
end

local anotherGuild = deepCopy(live)
anotherGuild.guildName = "Another Guild"
local anotherCard = render.create(parent)
anotherCard:SetWidth(651)
render.set(card, live)
render.set(anotherCard, anotherGuild)
local oldRefresh = render.ui.Refresh
render.ui.Refresh = function() render.set(card, live); render.set(anotherCard, anotherGuild) end
card.header:Fire("OnClick")
assert(card.expanded and not anotherCard.expanded, "opening a guild expands its details")
anotherCard.expandButton:Fire("OnClick")
assert(anotherCard.expanded and not card.expanded and not card.details:IsVisible(),
    "opening another guild collapses the previously open guild")
anotherCard.header:Fire("OnClick")
assert(not anotherCard.expanded and not card.expanded, "clicking the open guild can still collapse all details")
render.ui.Refresh = oldRefresh
anotherCard:Hide()

local longProfile = deepCopy(live)
local contactNames = {}
for index = 1, 5 do contactNames[index] = "Long Contact " .. index .. " " .. string.rep("Lastname", 6) end
longProfile.guildContacts = table.concat(contactNames, ",")
longProfile.guildDescription = string.rep("Long guild description with wrapped text. ", 10) .. "\nAnother paragraph."
longProfile.guildName = string.rep("Long Guild Name ", 10)
render.set(card, longProfile, true)
assert(card.detailsGuildName:GetText() == longProfile.guildName
    and card.detailsGuildName:GetHeight() >= card.detailsGuildName:GetStringHeight(),
    "reused rows show the new guild identity and allow its full name to wrap")
local nameBottom = -card.detailsGuildName.points[1][5] + card.detailsGuildName:GetHeight()
assert(-card.metaHit.points[1][5] > nameBottom, "wrapped guild names do not overlap report metadata")
assert(#card.contactButtons == 5, "expanded information keeps all five published contacts")
assert(card.description:GetHeight() >= card.description:GetStringHeight(), "wrapped description fits its measured height")
for _, button in ipairs(card.contactButtons) do
    local point = assert(button.points[1], "contact has an anchor")
    assert(button:GetWidth() <= card:GetWidth() / 2, "long contact names stay in bounded columns")
    assert(point[4] + button:GetWidth() <= card:GetWidth() - 12, "contact columns stay inside the card")
    assert(-point[5] + button:GetHeight() <= card:GetHeight(), "all contact rows fit the expanded card")
end
render.set(card, live, false)

local before = deepCopy(live)
local preview = render.ui:CreateGuildHomepagePreview(parent)
preview:SetWidth(496)
local draft = { description = "Unsaved guild description", icon = 2, tag = "RP",
    classBreakdown = { mode = "MAX", minLevel = 60, maxLevel = 60 },
    contacts = { "First Draft Contact", "Second Draft Contact" },
    contactNotes = { ["first draft contact"] = "Private contact note" },
}
preview:Refresh(draft)
assertRowColumns(preview.card, 496)
assert(equal(live, before), "refreshing a draft never mutates the saved report or nested tables")
assert(preview.card.report.guildDescription == draft.description, "the preview shows the draft description")
assert(preview.card.report.guildHomepageTag == "RP" and preview.card.icon.texture == "DraftIcon", "draft appearance is previewed")
local draftContacts = tostring(preview.card.report.guildContacts or "")
assert(draftContacts:find("First Draft Contact", 1, true) and draftContacts:find("Second Draft Contact", 1, true)
    and not draftContacts:find("Saved Contact", 1, true), "the preview shows unsaved public contacts")
assert(preview.card.report.classBreakdownClasses.MAGE == 1 and preview.card.report.classBreakdownClasses.PALADIN == 1
    and not preview.card.report.classBreakdownClasses.WARRIOR, "MAX counts each normalized character once")
draft.classBreakdown = { mode = "RANGE", minLevel = 15, maxLevel = 15 }
preview:Refresh(draft)
assert(preview.card.report.classBreakdownClasses.MAGE == 1
    and not preview.card.report.classBreakdownClasses.PALADIN and not preview.card.report.classBreakdownClasses.WARRIOR,
    "RANGE includes both endpoints and counts normalized character aliases once")
draft.classBreakdown = { mode = "MAX", minLevel = 60, maxLevel = 60 }
preview:Refresh(draft)
assert(not visibleText(preview):find("Private contact note", 1, true), "private notes never appear in the public preview")
preview.card.header:Fire("OnClick", "LeftButton")
assert(preview.card.expanded and visibleText(preview):find(draft.description, 1, true),
    "clicking the preview row expands unsaved details")
preview.card.details:Fire("OnClick", "LeftButton")
preview.card.details:Fire("OnMouseUp", "LeftButton")
assert(preview.card.expanded, "clicking the expanded detail panel does not collapse the row")
preview.card.expandButton:Fire("OnClick", "LeftButton")
assert(not preview.card.expanded and not preview.card.details:IsVisible(), "the expansion control collapses the preview")
preview.card.expandButton:Fire("OnClick", "LeftButton")
assert(preview.card.expanded, "the expansion control can reopen the preview")
render.set(card, live)
assert(not card.expanded, "expanding the editor preview does not expand the public directory card")
for _, button in ipairs(preview.card.contactButtons or {}) do
    assert(not button.mouseEnabled or not button.scripts.OnClick, "preview contacts cannot open whispers")
end

rules.classLock, rules.guildClass = true, "PALADIN"
preview:Refresh(draft)
assert(preview.card.tag:GetText():find("Class-Locked", 1, true), "a draft tag cannot replace mandatory Class-Locked classification")
assert(preview.card.icon.texture ~= "DraftIcon", "Class-Locked retains its required class icon")
rules.classLock, rules.guildClass, rules.raceLock = false, nil, true
preview:Refresh(draft)
assert(preview.card.tag:GetText():find("Race-Locked", 1, true), "a draft tag cannot replace mandatory Race-Locked classification")
assert(preview.card.icon.texture ~= "DraftIcon", "Race-Locked retains its required race icon")
rules.raceLock = false

-- Repeated previews should reuse contacts/class segments, and must not grow a
-- new set of frames whenever a text field or appearance choice changes.
preview:Refresh(draft)
local frameCount = #created
local rosterReadsBeforeTyping = rosterReads
for index = 1, 100 do
    draft.description = "Unsaved edit " .. index
    preview:Refresh(draft)
end
assert(#created == frameCount, "draft updates reuse existing frames")
assert(rosterReads == rosterReadsBeforeTyping, "typing presentation text does not rescan class data")
preview:Refresh(nil)
assert(preview.card.report.guildDescription == before.guildDescription, "clearing the draft restores the saved report")
assert(equal(live, before), "draft interactions leave persistent data unchanged")
local expandedPreviewHeight, heightNotifications, notifiedHeight = preview:GetHeight(), 0, nil
assert(preview.expanded and expandedPreviewHeight > compactHeight, "exercise report loss from an expanded preview")
preview.onHeightChanged = function(self)
    heightNotifications = heightNotifications + 1
    notifiedHeight = self:GetHeight()
end
addon.RaceGrid.GetLocalReport = function() return nil end
guildKey = nil
preview:Refresh(draft)
assert(not preview.card:IsVisible() and preview.empty:IsVisible(), "an unavailable guild report shows the empty preview state")
assert(preview:GetHeight() < expandedPreviewHeight and heightNotifications == 1 and notifiedHeight == preview:GetHeight(),
    "an unavailable report shrinks the expanded preview and updates its parent layout")
preview:Refresh(draft)
assert(heightNotifications == 1, "an unchanged empty preview does not repeat layout notifications")
print("PASS: slim guild rows, nonoverlapping columns, header expansion, restored timestamps, isolated draft previews, unique class counts, and frame reuse")

-- Render the real compact roster with 1,000 cached profiles. Scrolling must
-- reuse its visible rows, including their labels, highlights and callbacks.
function addon:IsOfficialHardcoreRealm() return false end
function addon:IsGuildFoundProgressionApplicable() return false end
function addon:IsLiveAddonState(value) return value == "verified" end
addon.Identity = {
    GetIdentityLabel = function(_, name)
        if name == "First Main" then return "Main" end
        if name == "Second Alt" then return "Alt of First Main" end
    end,
    GetMainCharacterName = function() return "First Main" end,
    IsPersonalBank = function() return false end,
}
addon.Professions = {
    GetOptions = function() return { { 171, "Alchemy" }, { 182, "Herbalism" }, { 185, "Cooking" }, { 129, "First Aid" } } end,
    DescribeRecipes = function() return { "Alchemy", "Recipe details" } end,
}
local memberView = { category = "Guild Members", memberRows = {}, memberData = {},
    scroll = widget("ScrollFrame", parent), scrollContent = widget("Frame", parent) }
memberView.scroll:SetHeight(234)
memberView.scrollContent:SetWidth(675)
for index = 1, 1000 do
    memberView.memberData[index] = { name = index == 1 and "First Main" or index == 2 and "Second Alt" or "Member " .. index,
        race = "Human", class = "MAGE", level = 60, rankName = index == 1 and "Guild Master" or "Member",
        online = index % 2 == 1,
        verification = { state = "verified" }, lastOnlineDays = 1,
        professionData = { skills = { [171] = 300, [182] = 300, [185] = 150, [129] = 225 } } }
end
memberView.memberData[1].rosterProfession1ID = 171
memberView.memberData[3].professionData = nil
memberView.memberData[3].rosterProfession1ID = 171
local openedMember
memberView.showMemberProfile = function(value) openedMember = value end
render.ui.frame = memberView
local beforeRosterReads = rosterReads
render.ui:RenderMemberRows()
assert(#memberView.memberRows == 7, "a compact roster creates only visible rows plus one extra")
local mainRow, altRow = memberView.memberRows[1], memberView.memberRows[2]
assert(mainRow:GetHeight() == 36 and not mainRow.detail.wordWrap and mainRow.memberDivider:IsShown(),
    "roster rows are compact, separated, and keep details on one line")
assert(mainRow.tag:GetText() == "Main" and mainRow.memberTagBackground:IsShown() and not mainRow.identityDetail:IsShown(),
    "the Main badge does not repeat a second main-character label")
assert(altRow.tag:GetText() == "Alt" and altRow.identityDetail:GetText() == "Main: First Main",
    "alts keep their confirmed main visible")
assert(mainRow.onlineTag:GetText() == "Online · iRC" and altRow.onlineTag:GetText() == "Offline · 1d",
    "online addon presence and last-seen status stay readable")
assert(mainRow.name.textColor[1] == 0.25 and mainRow.name.textColor[2] == 0.78
    and mainRow.name.textColor[3] == 0.92, "the member name uses its class color")
assert(not plainText(mainRow.detail:GetText()):find("Human", 1, true)
    and not plainText(mainRow.detail:GetText()):find("MAGE", 1, true),
    "the visible row leaves race and class details to the member tooltip")
assert(plainText(mainRow.detail:GetText()):find("Guild Master · Alchemy 300", 1, true),
    "the visible summary includes guild rank before professions")
assert(mainRow.detail:GetText():find("Alchemy |cff", 1, true),
    "profession names stay neutral while known skill numbers keep their progress color")
assert(not plainText(mainRow.detail:GetText()):find("skill unavailable", 1, true)
    and plainText(memberView.memberRows[3].detail:GetText()):find("Alchemy", 1, true)
    and not plainText(memberView.memberRows[3].detail:GetText()):find("Alchemy ?", 1, true),
    "roster-only professions show their names without a false rank or question mark")
assert(mainRow.detail:GetText():find("|cff", 1, true), "the summary applies member colors")
assert(mainRow.detail.points[2][1] == "TOPRIGHT" and mainRow.detail.points[2][5] == -20
    and altRow.detail.points[2][1] == "TOPRIGHT" and altRow.detail.points[2][5] == 0,
    "both ends of the detail line align at the same height without compressing or clipping text")
local tooltipLines = {}
GameTooltip = widget("Tooltip", UIParent)
function GameTooltip:AddLine(value) tooltipLines[#tooltipLines + 1] = value end
mainRow:Fire("OnEnter")
assert(table.concat(tooltipLines, "\n"):find("First Aid 225", 1, true), "hover keeps full profession details available")
tooltipLines = {}
memberView.memberRows[3]:Fire("OnEnter")
assert(table.concat(tooltipLines, "\n"):find("Alchemy (skill unavailable)", 1, true),
    "the tooltip still explains why a roster-only profession has no skill number")
do
    local previousZoneReader, zone = GetRealZoneText, "Elwynn Forest"
    GetRealZoneText = function() return zone end
    memberView.memberData[2].zone = "Stormwind City"
    memberView.memberData[3].zone = "Elwynn Forest"
    memberView.memberData[5].zone = "Westfall"
    render.ui:RenderMemberRows()
    local green = "|cff4dff59"
    local nearby = memberView.memberRows[3]
    assert(nearby.detail:GetText():find(green .. "Elwynn Forest|r", 1, true),
        "a guildmate in the player's zone is highlighted green")
    assert(not altRow.detail:GetText():find("Stormwind City", 1, true),
        "offline guildmates do not display a zone")
    assert(memberView.memberRows[5].detail:GetText():find("Westfall", 1, true)
        and not memberView.memberRows[5].detail:GetText():find(green .. "Westfall", 1, true),
        "other online zones are visible in the standard detail color")
    tooltipLines = {}
    nearby:Fire("OnEnter")
    assert(table.concat(tooltipLines, "\n"):find("Elwynn Forest", 1, true), "hover shows the full zone name")
    zone = "Westfall"
    render.ui:RenderMemberRows()
    assert(mainRow.detail:GetText():find(green .. "Westfall|r", 1, true)
        and memberView.memberRows[5].detail:GetText():find(green .. "Westfall|r", 1, true)
        and not nearby.detail:GetText():find(green .. "Elwynn Forest", 1, true),
        "the player and nearby guildmates update when the player changes zone")
    GetRealZoneText = previousZoneReader
end
memberView.scroll:SetVerticalScroll(500 * 39)
render.ui:RenderMemberRows()
assert(#memberView.memberRows == 7 and mainRow.profileName == "Member 501" and not mainRow.memberTagBackground:IsShown(),
    "scrolling reuses compact row frames and clears the old badge")
mainRow:Fire("OnClick", "LeftButton")
assert(openedMember == memberView.memberData[501], "reused rows open the correct current member")
memberView.scroll:SetVerticalScroll(999 * 39)
render.ui:RenderMemberRows()
assert(mainRow.profileName == "Member 1000" and not altRow:IsShown(), "the last page hides unused rows")
assert(rosterReads == beforeRosterReads, "scrolling the compact roster does not rebuild guild data")
print("PASS: compact member rows, full profession hover, confirmed identities, live presence, and bounded scrolling for 1,000 members")

do
    local oldCursor, oldWhisper, oldIdentity, oldNotes = GetCursorPosition, addon.OpenWhisper, addon.Identity, addon.MemberNotes
    local oldPermission, oldGuildMaster, oldTestAdmin = addon.HasGuildPermission, addon.IsGuildMaster, addon.IsTestAdmin
    local oldPopup, oldDialogs = StaticPopup_Show, StaticPopupDialogs
    local selected, whispered, assigned, notes, cleared
    local authorized, notesAllowed = false, false
    local main, alt, other = { name = "First Main" }, { name = "Second Alt" }, { name = "Other Member" }
    GetCursorPosition = function() return 400, 300 end
    function addon:IsGuildMaster() return false end
    function addon:IsTestAdmin() return false end
    function addon:HasGuildPermission(permission) return authorized and permission == "identity" end
    function addon:OpenWhisper(name) whispered = name end
    addon.Identity = {
        IsPersonalCharacter = function(_, name) return name ~= other.name end,
        GetMainName = function() return main.name end,
        IsPersonalBank = function(_, name) return name == alt.name end,
        GetManagedAssignment = function(_, name) return name == alt.name and {} or nil end,
    }
    addon.MemberNotes = {
        CanView = function() return notesAllowed end,
        UI = { Open = function(_, name) notes = name end },
    }
    StaticPopupDialogs = {}
    StaticPopup_Show = function(key, _, _, data) cleared = { key = key, target = data.target } end
    local menu = render.createMemberMenu(parent, function(profile) selected = profile end,
        { Open = function(_, name) assigned = name end })
    function menu:GetEffectiveScale() return 2 end
    memberView.memberMenu = menu
    mainRow:Fire("OnClick", "RightButton")
    assert(menu.profile == memberView.memberData[1000],
        "right-clicking a reused row opens the menu for the visible member")
    menu:Hide()
    memberView.memberMenu = nil
    local function action(label)
        for _, child in ipairs(menu.children) do
            if child.kind == "Button" and child.text and child.text:GetText() == label then return child end
        end
        error("Missing action " .. label)
    end

    menu:Open(other)
    local compactHeight = menu:GetHeight()
    assert(menu:GetWidth() < 250 and compactHeight < 130 and menu.points[1][4] == 200 and menu.points[1][5] == 150,
        "the compact menu opens at the cursor with the effective UI scale")
    assert(not action("Member Notes"):IsShown() and not action("Assign Alt to Main..."):IsShown(),
        "notes and officer controls stay hidden without access")
    action("My characters"):Fire("OnClick")
    assert(menu:GetHeight() > compactHeight and action("Add to my characters"):IsShown()
        and not action("Remove Alt"):IsShown(), "available character actions expand inside the menu")
    local lastBottom = -29
    for _, child in ipairs(menu.children) do
        if child.kind == "Button" and child.text and child:IsShown() then
            local top = child.points[1][5]
            local bottom = top - child:GetHeight()
            assert(top <= lastBottom and -bottom < menu:GetHeight(), "visible action rows fit without overlap")
            for _, region in ipairs(child.children) do
                if region.kind == "Texture" and region.layer == "HIGHLIGHT" then
                    assert(region.colorTexture[4] > 0 and region.colorTexture[4] <= 0.15,
                        "hover highlights keep the member menu action text visible")
                end
            end
            lastBottom = bottom
        end
    end
    action("My characters"):Fire("OnClick")
    assert(menu:GetHeight() == compactHeight and not action("Add to my characters"):IsShown())
    action("View profile"):Fire("OnClick")
    assert(selected == other and not menu:IsShown() and menu.profile == nil)

    authorized, notesAllowed = true, true
    menu:Open(alt)
    assert(not action("Remove Personal Bank Alt"):IsShown(), "each member starts with character actions collapsed")
    action("My characters"):Fire("OnClick")
    assert(action("Remove Personal Bank Alt"):IsShown() and action("Remove Alt"):IsShown()
        and not action("Add to my characters"):IsShown())
    action("Whisper"):Fire("OnClick")
    assert(whispered == alt.name and not menu:IsShown())
    menu:Open(alt)
    action("Member Notes"):Fire("OnClick")
    assert(notes == alt.name)
    menu:Open(alt)
    action("Assign Alt to Main..."):Fire("OnClick")
    assert(assigned == alt.name)
    menu:Open(alt)
    action("Clear Link"):Fire("OnClick")
    assert(cleared.key == "IRC_CLEAR_MEMBER_IDENTITY" and cleared.target == alt.name,
        "clearing an officer-managed link still requires confirmation")
    menu:Open(main)
    assert(not action("My characters"):IsShown() and not action("Clear Link"):IsShown(),
        "a main without a managed assignment omits inapplicable actions")
    menu:Hide()

    GetCursorPosition, addon.OpenWhisper, addon.Identity, addon.MemberNotes = oldCursor, oldWhisper, oldIdentity, oldNotes
    addon.HasGuildPermission, addon.IsGuildMaster, addon.IsTestAdmin = oldPermission, oldGuildMaster, oldTestAdmin
    StaticPopup_Show, StaticPopupDialogs = oldPopup, oldDialogs
    print("PASS: compact member menu, inline character actions, permission checks, and action targets")
end

do
    local records = {
        { name = "First Main", eventType = "JOIN", text = "First Main joined the guild.", occurredAt = now },
        { name = "Second Main", eventType = "JOIN", text = "Second Main joined the guild.", occurredAt = now },
        { name = "Third Main", eventType = "LEAVE", text = "Third Main left the guild.", occurredAt = now - 86400 * 2 },
    }
    local getGuildLog, requestHistory = addon.Identity.GetGuildLog, addon.Identity.RequestGuildHistory
    addon.Identity.GetGuildLog = function() return records end
    addon.Identity.RequestGuildHistory = function() end
    local log = { category = "Guild Log", memberRows = {}, raceCards = {}, factionSections = {},
        scroll = widget("ScrollFrame", parent), scrollContent = widget("Frame", parent),
        contentTitle = widget("FontString", parent), contentSubtitle = widget("FontString", parent),
        guildLogSearch = widget("EditBox", parent), memberData = { memberView.memberData[1] } }
    log.scroll:SetHeight(80)
    log.scrollContent:SetWidth(675)
    render.ui.frame = log
    render.guildLog(log)
    local layout, first = log.guildLogLayout, log.memberRows[1]
    assert(layout[1].height == 20 and first:GetHeight() == 24 and first.logTagButton:GetHeight() == 22,
        "compact log rows, date headings, and click targets fit inside their allocated heights")
    assert(layout[2].offset == 23 and layout[3].offset == 49 and layout[4].offset == 75
        and log.scrollContent:GetHeight() == 124, "the compact layout uses the same dimensions for scrolling")
    log.scroll:SetVerticalScroll(70)
    log:UpdateGuildLogStickyDate()
    assert(log.guildLogStickyDate.points[1][5] == -15, "the following date section pushes the compact sticky date out")
    log.scroll:SetVerticalScroll(0)
    log.category = "Guild Members"
    render.ui:RenderMemberRows()
    assert(log.memberRows[1] == first and first.memberTagBackground:IsShown(), "a row created in the log can display a roster badge")
    log.category = "Guild Log"
    render.guildLog(log)
    assert(not first.memberTagBackground:IsShown() and first.logNameButton.searchText == "First Main",
        "reusing a roster row in the log clears its badge and keeps the event name action")
    addon.Identity.GetGuildLog, addon.Identity.RequestGuildHistory = getGuildLog, requestHistory
    render.ui.frame = memberView
end

-- Sort only the filtered references. Missing values stay last, alphabetical
-- ties are stable, and selecting a sort never rewrites the shared roster.
beforeRosterReads = rosterReads
local largeMemberRoster = memberView.memberData
memberView.allMemberData = {
    { name = "Zora", level = 10, class = "MAGE", rankIndex = 2, online = false, lastOnlineDays = 5 },
    { name = "Able", level = 10, class = "WARRIOR", rankIndex = 0, online = true },
    { name = "Cora", level = 60, class = "PRIEST", rankIndex = 1, online = false, lastOnlineDays = 1.9 },
    { name = "Bera", level = 60, class = "MAGE", rankIndex = 1, online = false, lastOnlineDays = 1.2 },
    { name = "Dora", online = false },
}
memberView.memberProfessionSearch = { edit = widget("EditBox", parent) }
local function memberNames(profiles)
    local result = {}
    for _, profile in ipairs(profiles) do result[#result + 1] = profile.name end
    return table.concat(result, ",")
end
local originalOrder = memberNames(memberView.allMemberData)
for _, option in ipairs({
    { "NAME", "Able,Bera,Cora,Dora,Zora" },
    { "LEVEL_HIGH", "Bera,Cora,Able,Zora,Dora" },
    { "LEVEL_LOW", "Able,Zora,Bera,Cora,Dora" },
    { "CLASS", "Bera,Zora,Cora,Able,Dora" },
    { "RANK", "Able,Bera,Cora,Zora,Dora" },
    { "LAST_ONLINE", "Able,Bera,Cora,Zora,Dora" },
    { "invalid", "Able,Bera,Cora,Dora,Zora" },
}) do
    memberView.memberSortKey = option[1]
    render.memberSearch(memberView)
    assert(memberNames(memberView.memberData) == option[2], "member sort: " .. option[1])
    assert(memberNames(memberView.allMemberData) == originalOrder, "sorting leaves the shared roster in place")
end
memberView.memberSortKey, memberView.memberOnlineFilter = "LEVEL_HIGH", "OFFLINE"
render.memberSearch(memberView)
assert(memberNames(memberView.memberData) == "Bera,Cora,Zora,Dora", "offline filtering retains the selected level sort")
memberView.memberOnlineFilter = "ONLINE"
render.memberSearch(memberView)
assert(memberNames(memberView.memberData) == "Able", "online filtering retains the selected sort")
memberView.memberOnlineFilter = "ALL"
memberView.memberProfessionSearch.edit:SetText("alchemy")
memberView.memberSearchIndex = { { lower = "alchemy", members = {
    [memberView.allMemberData[1]] = true, [memberView.allMemberData[4]] = true,
} } }
render.memberSearch(memberView)
assert(memberNames(memberView.memberData) == "Bera,Zora", "profession and recipe search results use the selected sort")
local originalMainLookup = addon.Identity.GetMainCharacterName
addon.Identity.GetMainCharacterName = function() return "Zora" end
memberView.allMemberData[1].level = 60
memberView.memberProfessionSearch.edit:SetText("Able")
memberView.memberSearchSelection = { kind = "name", label = "Able", members = {
    [memberView.allMemberData[1]] = true, [memberView.allMemberData[2]] = true,
} }
memberView.memberSortKey = "NAME"
render.memberSearch(memberView)
assert(memberNames(memberView.memberData) == "Zora,Able", "default name search keeps the linked main first")
memberView.memberSortKey = "LEVEL_LOW"
render.memberSearch(memberView)
assert(memberNames(memberView.memberData) == "Able,Zora", "explicit level sort takes precedence over linked-main ordering")
addon.Identity.GetMainCharacterName = originalMainLookup

local memberSettings, originalSettings = {}, addon.GetSettings
function addon:GetSettings() return memberSettings end
local memberSort = render.memberSort(parent, memberView)
memberSort:Show()
memberSort:Fire("OnClick")
assert(memberSort.menu:IsShown() and #memberSort.menu.buttons == 6, "sort dropdown exposes all standard choices")
memberSort.menu.buttons[2]:Fire("OnClick")
assert(memberView.memberSortKey == "LEVEL_HIGH" and memberSettings.memberListSort == "LEVEL_HIGH",
    "selecting a sort saves the personal preference")
assert(not memberSort.menu:IsShown() and memberView.scroll:GetVerticalScroll() == 0,
    "selecting a sort dismisses the menu and returns to the first result")
memberSort:Fire("OnClick")
memberSort:Fire("OnHide")
assert(not memberSort.menu:IsShown(), "hiding the sort control closes its menu")
addon.GetSettings = originalSettings
memberView.allMemberData, memberView.memberSearchSelection = largeMemberRoster, nil
memberView.memberProfessionSearch.edit:SetText("")
render.memberSearch(memberView)
assert(#memberView.memberData == 1000, "the sort covers the full large-guild result set")
local sortedLargeRoster = memberView.memberData
memberView.scroll:SetVerticalScroll(500 * 39)
render.ui:RenderMemberRows()
assert(memberView.memberData == sortedLargeRoster and mainRow.profileName == sortedLargeRoster[501].name,
    "scrolling a sorted large guild reuses the sorted data and binds the correct member")
assert(#memberView.memberRows == 7 and rosterReads == beforeRosterReads,
    "sorting and filtering reuse the visible row pool without requesting the roster")
print("PASS: member sorting, filters, linked-name search, personal preference, and visible-row reuse")

-- Race statistics follow the same confirmed main/alt scope as other totals.
local overviewSettings = { excludeAltsFromGuildSnapshot = true }
function addon:GetSettings() return overviewSettings end
function addon:NormalizeGuildRace(value)
    local token = tostring(value or ""):upper():gsub("%s+", "")
    if token == "UNDEAD" then token = "SCOURGE" end
    return ({ HUMAN = true, NIGHTELF = true, SKYBORNE = true, SCOURGE = true })[token] and token or ""
end
function addon:IsAddonResponseRequired() return false end
function addon:HasGuildPermission() return false end
function addon:IsTestAdminGuildMaster() return false end
function addon:GetConnection() return { guildName = "Example Guild" } end
addon.Identity.GetMainCharacterName = function(_, name)
    if name == "Main Human" or name == "Alt Undead" then return "Main Human" end
end
roster = {
    { name = "Main Human", race = "HUMAN", class = "MAGE", level = 60, lastOnlineDays = 20 },
    { name = "Alt Undead", race = "SCOURGE", class = "WARLOCK", level = 20, online = true },
    { name = "Elf Main", race = "NIGHTELF", class = "DRUID", level = 15, lastOnlineDays = 2 },
    { name = "Sky Main", race = "SKYBORNE", class = "MAGE", level = 40, online = true },
    { name = "Unknown Main", race = "Unknown", class = "PRIEST", level = 10 },
}
local overviewFrame = { raceCards = {}, factionSections = {}, memberRows = {},
    scrollContent = widget("Frame", parent), scroll = widget("ScrollFrame", parent),
    guildOverviewAltToggle = widget("Button", parent), contentTitle = widget("FontString", parent),
    contentSubtitle = widget("FontString", parent) }
overviewFrame.scroll:SetHeight(300)
overviewFrame.scroll:SetVerticalScroll(75)
render.overview(overviewFrame)
local overview = overviewFrame.guildOverview
assert(overview.exportData.total == 4 and #overview.exportData.races == 4)
local raceTotals, raceSum = {}, 0
for _, race in ipairs(overview.exportData.races) do
    raceTotals[race.race], raceSum = race.total, raceSum + race.total
    assert(race.percent == 25)
end
assert(raceSum == 4 and raceTotals.HUMAN == 1 and not raceTotals.SCOURGE and raceTotals.UNKNOWN == 1,
    "a linked alt uses the main's race; unavailable races remain explicit instead of being guessed")
assert(overviewFrame.scroll:GetVerticalScroll() == 75 and overviewFrame.scrollContent:GetHeight() > 462,
    "the expanded overview can scroll and refreshes preserve its position")
overviewSettings.excludeAltsFromGuildSnapshot = false
render.overview(overviewFrame)
assert(overview.exportData.total == 5 and #overview.exportData.races == 5)
local raceRows = #overview.races.rows
render.overview(overviewFrame)
assert(#overview.races.rows == raceRows, "overview refreshes reuse race rows")
local raceReport = deepCopy(live)
raceReport.races = { HUMAN = 2, SKYBORNE = 1, UNKNOWN = 1 }
render.set(card, raceReport, true)
assert(card.racesTitle:IsVisible() and card.raceBar:IsVisible() and #card.raceSegments == 3,
    "expanded guild previews display a segmented race bar")
assert(card.raceSegments[1].raceName == "Human" and card.raceSegments[1].count == 2
    and card.raceSegments[1].percent == 50 and card.raceSegments[3].raceName == "Unknown"
    and card.raceSegments[3].percent == 25, "race segments show the reported population shares")
tooltipLines = {}
card.raceSegments[1]:Fire("OnEnter")
assert(GameTooltip:GetText() == "Human" and table.concat(tooltipLines, " "):find("2 members", 1, true)
    and table.concat(tooltipLines, " "):find("50.0%", 1, true), "hovering a race shows its full name, count and share")
local raceSegmentCount = #card.raceSegments
render.set(card, raceReport, true)
assert(#card.raceSegments == raceSegmentCount, "race bars reuse their frames on refresh")
local partialRaces = deepCopy(raceReport)
partialRaces.races = { HUMAN = 2 }
render.set(card, partialRaces, true)
assert(card.raceSegments[1].percent == 50 and card.raceSegments[2].raceName == "Unknown"
    and card.raceSegments[2].count == 2 and not partialRaces.races.UNKNOWN,
    "partial race data keeps unreported members unknown without changing the report")
render.set(card, raceReport, true)
local raceWidth = 0
for _, segment in ipairs(card.raceSegments) do if segment:IsShown() then raceWidth = raceWidth + segment:GetWidth() end end
assert(raceWidth == card:GetWidth() - 36, "race segments fill the same bar width as classes")
render.set(card, live, true)
assert(card.racesText:GetText() == "No race data reported yet.", "older reports do not invent race populations")
for _, segment in ipairs(card.raceSegments) do assert(not segment:IsShown(), "reused bars hide stale race segments") end
render.set(card, raceReport, false)
assert(not card.raceBar:IsVisible(), "race details stay inside the expanded guild preview")
print("PASS: overview race counts, main/alt scope, unknown races, reusable rows and expanded guild previews")

-- Use the real shared search styling and dashboard input setup. Clearing a
-- typed/autofilled name must reset the search, suggestions, and scroll position.
function methods:GetRegions() end
function methods:HasFocus() return self.focused == true end
function methods:GetNumLetters() return #self:GetText() end
function methods:ClearFocus() self.focused = false; self:Fire("OnEditFocusLost") end
local previousSetText = methods.SetText
function methods:SetText(value)
    previousSetText(self, value)
    if self.kind == "EditBox" then self:Fire("OnTextChanged", false) end
end
local skinStart = assert(coreSource:find("function iRC:StyleSearchBox", 1, true))
local skinEnd = assert(coreSource:find("-- Safe values and identity normalization", skinStart, true))
assert(load("local iRC = ...\n" .. coreSource:sub(skinStart, skinEnd - 1), "@iRC_Core.lua"))(addon)
local dashboardFile = assert(io.open("iRC_ConnectionDashboard.lua", "r"))
local dashboardSource = dashboardFile:read("*a"); dashboardFile:close()
local inputStart = assert(dashboardSource:find("    frame.verificationSearch = CreateFrame", 1, true))
local inputEnd = assert(dashboardSource:find("    frame.summaryCards = {}", inputStart, true))
local searchFrame = { tab = "Verification", main = widget("Frame", parent), scroll = widget("ScrollFrame", parent) }
local searchRefreshes = 0
local dashboard = { Refresh = function() searchRefreshes = searchRefreshes + 1 end }
assert(load("local iRC, Dashboard, frame = ...\nlocal main = frame.main\nlocal function setBackdrop() end\n"
    .. dashboardSource:sub(inputStart, inputEnd - 1), "@iRC_ConnectionDashboard.lua"))(addon, dashboard, searchFrame)
local search = searchFrame.verificationSearch
assert(not search.iRCSearchClear:IsShown(), "an empty input hides its clear button")
search.focused = true
search:SetText("Main H")
assert(search.iRCSearchClear:IsShown() and searchFrame.verificationSuggestions:IsShown(),
    "typing a name reveals the clear button and roster suggestions")
search:Fire("OnTabPressed")
assert(search:GetText() == "Main Human" and search.iRCSearchClear:IsShown(), "autofilled names remain clearable")
searchFrame.scroll:SetVerticalScroll(500)
local beforeClear = searchRefreshes
search.iRCSearchClear:Fire("OnClick")
assert(search:GetText() == "" and not search:HasFocus() and not search.iRCSearchClear:IsShown())
assert(not searchFrame.verificationSuggestions:IsShown() and searchFrame.scroll:GetVerticalScroll() == 0
    and searchRefreshes == beforeClear + 1, "one clear click restores the unsearched list without extra refreshes")
print("PASS: real verification search styling, autocomplete, clear button, focus and scroll reset")

local home, abroad, locked = deepCopy(live), deepCopy(live), deepCopy(live)
home.serverRuleset, home.serverName = "s-18-3-10-0-pve", "Home Realm"
abroad.serverRuleset, abroad.serverName = "s-18-3-11-0-pvp", "Other Realm"
abroad.rules = { guildFoundOnly = true, progression = "GUILD_FOUND" }
locked.guildName, locked.serverRuleset, locked.serverName = "Locked Guild", home.serverRuleset, "Third Realm"
locked.rules = { classLock = true, guildClass = "MAGE" }
function addon:GetGuildDirectoryOverview() return { home, abroad, locked } end
local oldGuildInfo, oldRealm = GetGuildInfo, GetRealmName
GetGuildInfo = function() return home.guildName end
GetRealmName = function() return home.serverName end
local directory = { factionSections = {}, raceCards = {}, memberRows = {},
    scrollContent = widget("Frame", parent), scroll = widget("ScrollFrame", parent),
    guildStatsSearch = widget("EditBox", parent), contentTitle = widget("FontString", parent),
    contentSubtitle = widget("FontString", parent) }
assert(render.directory(directory, "ALL", "ALL") == 3)
assert(directory.factionSections.MyGuild and directory.factionSections.MyGuild.title:GetText():find("(1)", 1, true),
    "a foreign guild with the same name is not marked as the player's own guild")
local tags = {}
for _, row in ipairs(directory.raceCards) do if row:IsShown() then tags[row.origin:GetText()] = row.tag:GetText() end end
assert(tags["[Other Realm · PvP]"]:find("Guild-Found", 1, true), "origin and guild challenge use independent visible tags")
assert(render.directory(directory, "ALL", "pvp") == 1, "All filters by server ruleset")
assert(render.directory(directory, "CHALLENGES", "ALL") == 2, "Challenges excludes ordinary guilds")
assert(render.directory(directory, "CHALLENGES", "CLASS_LOCKED") == 1, "challenge filters do not depend on server ruleset")
directory.guildStatsSearch:SetText("other realm")
assert(render.directory(directory, "ALL", "ALL") == 1, "guild search also finds the report's realm")
GetGuildInfo, GetRealmName = oldGuildInfo, oldRealm
function addon:IsForeverClient() return true end
local sameForeverGuild = deepCopy(home)
sameForeverGuild.serverName = "CAMWOW EU4 Realm 6 PvE"
function addon:GetGuildDirectoryOverview() return { sameForeverGuild } end
GetGuildInfo = function() return sameForeverGuild.guildName end
GetRealmName = function() return "CAMWOW EU4 Realm 2 PvE" end
directory.guildStatsSearch:SetText("")
assert(render.directory(directory, "ALL", "ALL") == 1
    and directory.factionSections.MyGuild:IsShown(),
    "Forever's internal realm label must not hide the player's own guild")
GetGuildInfo, GetRealmName = oldGuildInfo, oldRealm
local internalRealm = deepCopy(abroad)
internalRealm.serverName = "CAMWOW EU4 Realm 6 PvP"
render.set(card, internalRealm, false)
assert(card.origin:GetText() == "[PvP]" and internalRealm.serverName == "CAMWOW EU4 Realm 6 PvP",
    "Forever tags hide internal realm names while preserving the report origin")
print("PASS: independent server/challenge browsing, origin tags, realm search, and same-name own-guild detection")
