local _, private = ...
local iRC = private and private.iRC
if not iRC then return end

-- Main iRC window
--
-- This module builds the shared shell and its roster, log, management, guild
-- overview, and public guild pages. Most long lists use reusable visible rows;
-- their data continues to live in the feature modules that produce it.

local UI = {}
iRC.MainUI = UI
local expandedGuildCards = {}
local pendingGuildScrollKey
local guildStatsFilter = "ALL"
local guildStatsView = "ALL"
local collapsedFactionSections = {}
local MEMBER_SEARCH_PRIORITY = { name = 1, profession = 2, recipe = 3 }
local GUILD_MEMBER_ROW_HEIGHT = 36
local GUILD_MEMBER_ROW_SPACING = 39
local MEMBER_SORT_OPTIONS = {
    { key = "NAME", label = "GUILD_MEMBERS_SORT_NAME" },
    { key = "LEVEL_HIGH", label = "GUILD_MEMBERS_SORT_LEVEL_HIGH" },
    { key = "LEVEL_LOW", label = "GUILD_MEMBERS_SORT_LEVEL_LOW" },
    { key = "CLASS", label = "GUILD_MEMBERS_SORT_CLASS" },
    { key = "RANK", label = "GUILD_MEMBERS_SORT_RANK" },
    { key = "LAST_ONLINE", label = "GUILD_MEMBERS_SORT_LAST_ONLINE" },
}
local MEMBER_MANAGEMENT_ROW_HEIGHT = 44
local MEMBER_MANAGEMENT_ROW_SPACING = 48
local GUILD_DIRECTORY_ROW_HEIGHT = 40

-- Guild-card and shared presentation helpers -------------------------------

-- A Self-Found journey that transitions at the level cap is ultimately a
-- Guild-Found ruleset, so present and filter it consistently as Guild-Found.
local function isGuildFoundRules(rules)
    if not rules then return false end
    local progression = iRC:GetProgressionMode(rules)
    return progression == "GUILD_FOUND"
        or progression == "SELF_FOUND_OR_GUILD_FOUND"
        or (progression == "SELF_FOUND" and iRC:GetMaxLevelProgressionMode(rules) == "GUILD_FOUND")
end

local function getGuildCardTag(group)
    local rules = group and group.rulesKnown and group.rules
    if not rules then return nil end
    if rules.classLock == true then
        local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS[iRC:NormalizeGuildClass(rules.guildClass)]
        return "Class-Locked", color and { color.r or color[1], color.g or color[2], color.b or color[3] }
            or { 0.72, 0.55, 1.00 }
    end
    if rules.raceLock == true then return "Race-Locked", { 0.25, 0.85, 1 } end
    local progression = iRC:GetProgressionMode(rules)
    if isGuildFoundRules(rules) then
        return "Guild-Found", { 0.30, 1, 0.35 }
    end
    if progression == "SELF_FOUND" and iRC:GetMaxLevelProgressionMode(rules) == "SELF_FOUND" then
        return "Self-Found", { 1.00, 0.55, 0.55 }
    end
    local homepageTag = tostring(group.guildHomepageTag or "NORMAL")
    if homepageTag == "PVE" then return "PvE", { 0.38, 0.85, 0.45 } end
    if homepageTag == "PVP" then return "PvP", { 1.00, 0.38, 0.32 } end
    if homepageTag == "RP" then return "RP", { 0.72, 0.55, 1.00 } end
    return "Normal", { 0.72, 0.72, 0.72 }
end

local function coloredGuildTag(label, color)
    if not label or label == "" then return nil end
    color = color or { 0.72, 0.72, 0.72 }
    local function channel(value)
        return math.max(0, math.min(255, math.floor((tonumber(value) or 1) * 255 + 0.5)))
    end
    return string.format("|cff%02x%02x%02x[%s]|r", channel(color[1]), channel(color[2]),
        channel(color[3]), tostring(label))
end

local function getGuildCardTags(group, includePrimary)
    local tags = {}
    if includePrimary ~= false then
        local tag, color = getGuildCardTag(group)
        local formatted = coloredGuildTag(tag, color)
        if formatted then tags[#tags + 1] = formatted end
    end
    return table.concat(tags, " ")
end

local COLORS = {
    gold = iRC.ColorValues.Orange,
    green = iRC.ColorValues.Green,
    red = { 1, 0.32, 0.28 },
    gray = iRC.ColorValues.Gray,
    muted = iRC.ColorValues.Gray,
    parchment = iRC.ColorValues.Orange,
}

local function clearOwnedKeyboardFocus(root, hiddenOnly)
    if not root or type(GetCurrentKeyBoardFocus) ~= "function" then return false end
    local focus = GetCurrentKeyBoardFocus()
    if not focus then return false end
    local owner = focus
    while owner do
        if owner == root then
            if not hiddenOnly or not focus.IsVisible or not focus:IsVisible() then
                if focus.ClearFocus then focus:ClearFocus() end
                return true
            end
            return false
        end
        owner = owner.GetParent and owner:GetParent() or nil
    end
    return false
end

local function infoSection(title, first)
    return (first and "" or "\n") .. iRC.Colors.Orange
        .. string.upper(tostring(title or "")) .. iRC.Colors.Reset
end

local function infoLine(label, value, valueColor)
    return iRC.Colors.Gray .. tostring(label or "") .. ": " .. iRC.Colors.Reset
        .. (valueColor or "|cffffffff") .. tostring((value == nil or value == "") and "Unknown" or value)
        .. iRC.Colors.Reset
end

local RACE_ICONS = {
    HUMAN = "Interface\\Icons\\Achievement_Character_Human_Male",
    DWARF = "Interface\\Icons\\Achievement_Character_Dwarf_Male",
    NIGHTELF = "Interface\\Icons\\Achievement_Character_Nightelf_Male",
    GNOME = "Interface\\Icons\\Achievement_Character_Gnome_Male",
    DRAENEI = "Interface\\Icons\\Achievement_Character_Draenei_Male",
    ORC = "Interface\\Icons\\Achievement_Character_Orc_Male",
    SCOURGE = "Interface\\Icons\\Achievement_Character_Undead_Male",
    TAUREN = "Interface\\Icons\\Achievement_Character_Tauren_Male",
    TROLL = "Interface\\Icons\\Achievement_Character_Troll_Male",
    BLOODELF = "Interface\\Icons\\Achievement_Character_Bloodelf_Male",
}
local CLASS_ICONS = {
    WARRIOR = "Interface\\Icons\\Ability_Warrior_BattleShout",
    PALADIN = "Interface\\Icons\\Spell_Holy_HolyBolt",
    HUNTER = "Interface\\Icons\\Ability_Hunter_BeastTaming",
    ROGUE = "Interface\\Icons\\Ability_Stealth",
    PRIEST = "Interface\\Icons\\Spell_Holy_PowerWordShield",
    SHAMAN = "Interface\\Icons\\Spell_Nature_BloodLust",
    MAGE = "Interface\\Icons\\Spell_Frost_FrostBolt02",
    WARLOCK = "Interface\\Icons\\Spell_Nature_FaerieFire",
    DRUID = "Interface\\Icons\\Ability_Druid_Maul",
}
local NO_DATA_ICON = "Interface\\Icons\\Achievement_General"

local function getGuildCardIcon(group)
    local rules = group and group.rulesKnown and group.rules
    if rules and rules.classLock == true then
        local guildClass = iRC:NormalizeGuildClass(rules.guildClass)
        local coords = CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[guildClass]
        if coords then return "Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES", coords end
        return CLASS_ICONS[guildClass] or NO_DATA_ICON
    end
    if rules and rules.raceLock == true then return RACE_ICONS[group.race] or NO_DATA_ICON end
    local index = math.floor(tonumber(group and group.guildHomepageIcon) or 0)
    return iRC.GuildHomepageIcons[index] or NO_DATA_ICON
end

local function setGuildCardIcon(texture, group)
    local path, coords = getGuildCardIcon(group)
    texture:SetTexture(path)
    if coords then texture:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
    else texture:SetTexCoord(0, 1, 0, 1) end
end

local RACE_COLORS = {
    HUMAN = { 0.82, 0.62, 0.25 }, DWARF = { 0.74, 0.43, 0.18 }, NIGHTELF = { 0.56, 0.30, 0.78 }, GNOME = { 0.35, 0.68, 0.95 }, DRAENEI = { 0.45, 0.46, 0.90 },
    ORC = { 0.62, 0.18, 0.14 }, SCOURGE = { 0.43, 0.63, 0.50 }, TAUREN = { 0.56, 0.32, 0.18 }, TROLL = { 0.12, 0.62, 0.88 }, BLOODELF = { 0.84, 0.22, 0.24 },
    Unknown = { 0.45, 0.45, 0.45 },
    SKYBORNE = { 0.65, 0.75, 0.95 },
}

local RACE_LABELS = {
    HUMAN = "Human", DWARF = "Dwarf", NIGHTELF = "Night Elf", GNOME = "Gnome", DRAENEI = "Draenei",
    ORC = "Orc", SCOURGE = "Undead", TAUREN = "Tauren", TROLL = "Troll", BLOODELF = "Blood Elf",
    SKYBORNE = "Skyborne", UNKNOWN = "Unknown",
}

local function guildRaceDistribution(counts, total)
    local rows = {}
    for race, count in pairs(type(counts) == "table" and counts or {}) do
        if type(count) == "number" and count > 0 then
            rows[#rows + 1] = { race = race, label = RACE_LABELS[race] or race, total = count,
                percent = total > 0 and math.floor(count / total * 100 + 0.5) or 0 }
        end
    end
    table.sort(rows, function(a, b)
        if (a.race == "UNKNOWN") ~= (b.race == "UNKNOWN") then return b.race == "UNKNOWN" end
        if a.total ~= b.total then return a.total > b.total end
        return a.label < b.label
    end)
    return rows
end

local function guildRaceSummary(counts, total)
    local lines = {}
    for _, row in ipairs(guildRaceDistribution(counts, tonumber(total) or 0)) do
        lines[#lines + 1] = row.label .. ": " .. row.total .. " (" .. row.percent .. "%)"
    end
    return #lines > 0 and table.concat(lines, "   |   ") or "No race data reported yet."
end

local FACTION_STYLES = {
    Horde = { border = { 0.72, 0.18, 0.15, 1 }, background = { 0.13, 0.035, 0.03, 0.92 } },
    Alliance = { border = { 0.18, 0.42, 0.80, 1 }, background = { 0.025, 0.07, 0.16, 0.92 } },
    MyGuild = { border = { 0.92, 0.62, 0.12, 1 }, background = { 0.12, 0.075, 0.02, 0.92 } },
}

local FALLBACK_CLASS_COLORS = {
    WARRIOR = { 0.78, 0.61, 0.43 }, PALADIN = { 0.96, 0.55, 0.73 }, HUNTER = { 0.67, 0.83, 0.45 }, ROGUE = { 1, 0.96, 0.41 },
    PRIEST = { 0.95, 0.95, 0.95 }, SHAMAN = { 0, 0.44, 0.87 }, MAGE = { 0.25, 0.78, 0.92 }, WARLOCK = { 0.53, 0.53, 0.93 }, DRUID = { 1, 0.49, 0.04 },
}

local function memberColoredText(value, color)
    color = color or RACE_COLORS.Unknown
    local function channel(number)
        return math.max(0, math.min(255, math.floor((tonumber(number) or 1) * 255 + 0.5)))
    end
    return string.format("|cff%02x%02x%02x%s|r", channel(color.r or color[1]),
        channel(color.g or color[2]), channel(color.b or color[3]), tostring(value))
end

local function memberProgressColor(value, maximum)
    value = math.max(1, math.min(maximum, tonumber(value) or 1))
    if value >= maximum then return COLORS.gold end
    local progress = (value - 1) / (maximum - 1)
    return { 0.66 + 0.13 * progress, 0.69 + 0.20 * progress, 0.72 - 0.13 * progress }
end

local function rosterProfessionHints(member, skills)
    -- Only fill gaps left by iRC reports or imported profession links.
    local first, second = member.rosterProfession1ID, member.rosterProfession2ID
    if not first and not second then return {} end
    local hints = {}
    for _, option in ipairs(iRC.Professions:GetOptions()) do
        local id = option[1]
        if (id == first or id == second) and not (skills and tonumber(skills[id]) and tonumber(skills[id]) > 0) then
            hints[#hints + 1] = option
        end
    end
    return hints
end

local function createBackdrop(frame, color, border)
    frame:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true,
        tileSize = 16,
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    frame:SetBackdropColor(unpack(color))
    frame:SetBackdropBorderColor(unpack(border))
end

-- Reusable controls and row templates --------------------------------------

local function makeIRCActionButton(parent, width, height, text, destructive)
    local button = CreateFrame("Button", nil, parent, "BackdropTemplate")
    button:SetSize(width, height)
    createBackdrop(button, destructive and { 0.16, 0.035, 0.025, 0.98 } or { 0.08, 0.06, 0.035, 0.98 },
        destructive and { 0.72, 0.20, 0.12, 1 } or { 0.52, 0.38, 0.17, 1 })
    button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    button.text:SetPoint("CENTER", 0, 0)
    button.text:SetText(text)
    button.text:SetTextColor(destructive and 1 or COLORS.gold[1],
        destructive and 0.55 or COLORS.gold[2], destructive and 0.40 or COLORS.gold[3])
    button:SetFontString(button.text)
    button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
    button.highlight:SetPoint("TOPLEFT", 3, -3)
    button.highlight:SetPoint("BOTTOMRIGHT", -3, 3)
    button.highlight:SetColorTexture(destructive and 1 or COLORS.gold[1],
        destructive and 0.24 or COLORS.gold[2], destructive and 0.16 or COLORS.gold[3], 0.15)
    return button
end

local function makeMemberRow(parent, index)
    local row = CreateFrame("Button", nil, parent, "BackdropTemplate")
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetHeight(44)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -((index - 1) * 48))
    row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -((index - 1) * 48))
    createBackdrop(row, { 0.10, 0.085, 0.07, 0.96 }, { 0.28, 0.25, 0.20, 1 })
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.name:SetPoint("TOPLEFT", 14, -6)
    row.name:SetWidth(220)
    row.name:SetJustifyH("LEFT")
    row.onlineTag = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.onlineTag:SetPoint("TOPRIGHT", row, "TOPRIGHT", -14, -7)
    row.onlineTag:SetWidth(150)
    row.onlineTag:SetJustifyH("RIGHT")
    row.onlineTag:SetText("ONLINE")
    row.onlineTag:SetTextColor(0.30, 1, 0.35)
    row.tag = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.tag:SetPoint("LEFT", row.name, "RIGHT", 8, 0)
    row.detail = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.detail:SetPoint("TOPLEFT", row.name, "BOTTOMLEFT", 0, -2)
    row.detail:SetPoint("RIGHT", row, "RIGHT", -14, 0)
    row.detail:SetJustifyH("LEFT")
    row.identityDetail = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.identityDetail:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -14, 7)
    row.identityDetail:SetWidth(250)
    row.identityDetail:SetJustifyH("RIGHT")
    row.identityDetail:Hide()
    return row
end

local function setMemberRowDensity(row, compact)
    row:EnableMouse(true)
    if row.logTagButton then row.logTagButton:Hide() end
    if row.logNameButton then row.logNameButton:Hide() end
    if row.logSuffix then row.logSuffix:Hide() end
    if row.rankAccent then row.rankAccent:Hide() end
    if row.rankIdentity then row.rankIdentity:Hide() end
    if row.rankActions then row.rankActions:Hide() end
    if row.identityDetail then row.identityDetail:Hide() end
    if row.memberDivider then row.memberDivider:Hide() end
    row.onlineTag:ClearAllPoints()
    row.onlineTag:SetPoint("TOPRIGHT", row, "TOPRIGHT", -14, -7)
    row.onlineTag:SetWidth(150)
    row.identityDetail:SetWidth(250)
    row:SetBackdropColor(0.10, 0.085, 0.07, 0.96)
    row:SetBackdropBorderColor(0.28, 0.25, 0.20, 1)
    row:SetHeight(compact and 40 or 44)
    row.name:ClearAllPoints()
    row.name:SetPoint("TOPLEFT", 14, -6)
    row.name:SetJustifyH("LEFT")
    row.detail:ClearAllPoints()
    row.detail:SetPoint("TOPLEFT", row.name, "BOTTOMLEFT", 0, -2)
    row.detail:SetPoint("RIGHT", row, "RIGHT", -14, 0)
    row.detail:SetWordWrap(true)
end

local function rankIdentityPresentation(name)
    if not iRC.Identity then return nil end
    local label = iRC.Identity:GetIdentityLabel(name)
    if not label then return nil end
    if label == "Main" then return "Main", { 0.30, 1.00, 0.35 }, "Main character" end
    local mainName = iRC.Identity:GetMainCharacterName(name)
        or label:match("[Aa]lt of (.+)$") or "Unknown"
    mainName = iRC:FormatPlayerName(mainName)
    if label:find("Personal Bank Alt", 1, true) then
        return "Personal Bank", { 0.40, 0.80, 1.00 }, "Personal Bank Alt of " .. mainName
    end
    return "Alt", { 0.70, 0.55, 1.00 }, "Alt of " .. mainName
end

local function prepareRankCard(row)
    if not row.rankAccent then
        row.rankAccent = row:CreateTexture(nil, "ARTWORK")
        row.rankAccent:SetWidth(4)
        row.rankAccent:SetPoint("TOPLEFT", row, "TOPLEFT", 4, -4)
        row.rankAccent:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 4, 4)
        row.rankIdentity = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.rankIdentity:SetJustifyH("LEFT")
        row.rankIdentity:SetWordWrap(false)
        row.rankActions = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.rankActions:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -14, 9)
        row.rankActions:SetWidth(245)
        row.rankActions:SetJustifyH("RIGHT")
        row.rankActions:SetWordWrap(false)
    end
    row.rankAccent:Show()
    row.rankActions:Show()
end

local function memberIdentityTag(name)
    if not (iRC.Identity and iRC.Identity.GetIdentityLabel) then return "" end
    local label = iRC.Identity:GetIdentityLabel(name)
    if type(label) ~= "string" or label == "" then return "" end
    if label == "Main" then return " |cffffb347[Main]|r" end
    if label:find("Personal Bank Alt", 1, true) then return " |cff66b3ff[Bank Alt]|r" end
    if label:find("Alt of", 1, true) then return " |cff80c080[Alt]|r" end
    return ""
end

local function resetInactiveMemberView(frame)
    if not frame then return end
    frame.inactiveMemberDays = 30
    frame.inactiveExcludedRank = nil
    frame.inactiveExcludeAlts = false
    if frame.inactiveThreshold and frame.inactiveThreshold.input then
        frame.inactiveThreshold.input:SetText("30")
        frame.inactiveThreshold.input:ClearFocus()
    end
    if frame.RefreshInactiveRankExclude then frame:RefreshInactiveRankExclude() end
    if frame.RefreshInactiveAltExclude then frame:RefreshInactiveAltExclude() end
    for _, row in ipairs(frame.memberRows or {}) do row:SetAlpha(1) end
end

local function makeGuildRuleRow(parent, index)
    local row = CreateFrame("Button", nil, parent, "BackdropTemplate")
    row:SetHeight(44)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -((index - 1) * 48))
    row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -((index - 1) * 48))
    createBackdrop(row, { 0.075, 0.065, 0.05, 0.96 }, { 0.30, 0.26, 0.19, 1 })
    row.accent = row:CreateTexture(nil, "ARTWORK")
    row.accent:SetWidth(3)
    row.accent:SetPoint("TOPLEFT", row, "TOPLEFT", 4, -5)
    row.accent:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 4, 5)
    row.title = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.title:SetPoint("TOPLEFT", 15, -5)
    row.title:SetPoint("RIGHT", row, "RIGHT", -127, 0)
    row.title:SetJustifyH("LEFT")
    row.description = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.description:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -1)
    row.description:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -127, 4)
    row.description:SetJustifyH("LEFT")
    row.description:SetJustifyV("TOP")
    row.description:SetWordWrap(true)
    row.stateBackground = row:CreateTexture(nil, "ARTWORK")
    row.stateBackground:SetSize(102, 24)
    row.stateBackground:SetPoint("RIGHT", row, "RIGHT", -9, 0)
    row.state = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    row.state:SetPoint("CENTER", row.stateBackground, "CENTER", 0, 0)
    row.state:SetWidth(96)
    row.state:SetJustifyH("CENTER")
    row.setting = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.setting:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 15, 8)
    row.setting:SetPoint("RIGHT", row, "RIGHT", -73, 0)
    row.setting:SetJustifyH("LEFT")
    row.settingPrevious = makeIRCActionButton(row, 26, 20, "<", false)
    row.settingPrevious:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -40, 5)
    row.settingNext = makeIRCActionButton(row, 26, 20, ">", false)
    row.settingNext:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -9, 5)
    row.setting:Hide()
    row.settingPrevious:Hide()
    row.settingNext:Hide()
    row.dependencyVertical = row:CreateTexture(nil, "ARTWORK")
    row.dependencyVertical:SetColorTexture(0.72, 0.48, 0.18, 0.85)
    row.dependencyVertical:SetWidth(2)
    row.dependencyHorizontal = row:CreateTexture(nil, "ARTWORK")
    row.dependencyHorizontal:SetColorTexture(0.72, 0.48, 0.18, 0.85)
    row.dependencyHorizontal:SetHeight(2)
    row.dependencyVertical:Hide()
    row.dependencyHorizontal:Hide()
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    return row
end

local function guildDirectoryRowColumns(width, sortKey)
    width = tonumber(width) or 0
    if width <= 0 then width = 651 end
    local right = width - 44
    local updated = width >= 630 and { left = right - 76, width = 76 } or nil
    if updated then right = updated.left - 12 end
    local statCount, statStep = sortKey == "PVE" and 1 or 3, sortKey == "PVE" and 70 or 54
    local firstStat = right - statCount * statStep
    local tagRight = firstStat - 12
    return { width = width, nameLeft = 46, nameWidth = math.max(60, tagRight - 112 - 12 - 46),
        tagLeft = tagRight - 112, tagWidth = 112, firstStat = firstStat,
        statStep = statStep, statWidth = sortKey == "PVE" and 64 or 48,
        updated = updated }
end

local function makeRaceCard(parent)
    local card = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    card:SetHeight(GUILD_DIRECTORY_ROW_HEIGHT)
    card.groupBackground = card:CreateTexture(nil, "BACKGROUND")
    card.groupBackground:SetAllPoints()
    card.groupBackground:SetColorTexture(0.065, 0.047, 0.018, 0.98)
    card.groupBackground:Hide()
    -- Keep one outline above the row and its details without blocking clicks.
    card.groupOutline = CreateFrame("Frame", nil, card, "BackdropTemplate")
    card.groupOutline:SetAllPoints()
    card.groupOutline:SetFrameLevel(card:GetFrameLevel() + 5)
    card.groupOutline:SetBackdrop({ edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    card.groupOutline:SetBackdropBorderColor(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.8)
    card.groupOutline:EnableMouse(false)
    card.groupOutline:Hide()
    card.header = CreateFrame("Button", nil, card)
    card.header:SetPoint("TOPLEFT")
    card.header:SetPoint("TOPRIGHT")
    card.header:SetHeight(GUILD_DIRECTORY_ROW_HEIGHT)
    card.header:RegisterForClicks("LeftButtonUp")
    card.header.background = card.header:CreateTexture(nil, "BACKGROUND")
    card.header.background:SetAllPoints()
    card.header.background:SetColorTexture(0.035, 0.032, 0.026, 0.9)
    card.header.highlight = card.header:CreateTexture(nil, "HIGHLIGHT")
    card.header.highlight:SetAllPoints()
    card.header.highlight:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.08)
    card.divider = card.header:CreateTexture(nil, "ARTWORK")
    card.divider:SetPoint("BOTTOMLEFT")
    card.divider:SetPoint("BOTTOMRIGHT")
    card.divider:SetHeight(1)
    card.divider:SetColorTexture(0.4, 0.34, 0.22, 0.25)
    card.details = CreateFrame("Frame", nil, card, "BackdropTemplate")
    card.details:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -GUILD_DIRECTORY_ROW_HEIGHT)
    card.details:SetPoint("TOPRIGHT", card, "TOPRIGHT", 0, -GUILD_DIRECTORY_ROW_HEIGHT)
    card.details:Hide()
    card.accent = card.groupOutline:CreateTexture(nil, "ARTWORK")
    card.accent:SetWidth(2)
    card.accent:SetPoint("TOPLEFT", 0, -4)
    card.accent:SetPoint("BOTTOMLEFT", 0, 4)
    card.rowAccent = card.header:CreateTexture(nil, "ARTWORK")
    card.rowAccent:SetWidth(2)
    card.rowAccent:SetPoint("TOPLEFT", 0, -4)
    card.rowAccent:SetPoint("BOTTOMLEFT", 0, 4)
    card.iconFrame = CreateFrame("Frame", nil, card.header, "BackdropTemplate")
    card.iconFrame:SetSize(26, 26)
    card.iconFrame:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -7)
    createBackdrop(card.iconFrame, { 0.02, 0.02, 0.02, 1 }, { 0.58, 0.43, 0.20, 1 })
    card.icon = card.iconFrame:CreateTexture(nil, "ARTWORK")
    card.icon:SetPoint("CENTER")
    card.icon:SetSize(22, 22)
    card.race = card.header:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    card.race:SetJustifyH("LEFT")
    card.race:SetWordWrap(false)
    card.race:SetTextColor(unpack(COLORS.gold))
    card.origin = card.header:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    card.origin:SetJustifyH("LEFT")
    card.origin:SetWordWrap(false)
    card.tag = card.header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    card.tag:SetJustifyH("LEFT")
    card.tag:SetWordWrap(false)
    card.expandButton = makeIRCActionButton(card.header, 24, 24, "+", false)
    card.expandButton:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -8)
    function card:ToggleExpanded()
        if self.onToggle then self.onToggle(); return end
        if not self.guildKey then return end
        local expand = not expandedGuildCards[self.guildKey]
        expandedGuildCards = {}
        if expand then expandedGuildCards[self.guildKey] = true end
        pendingGuildScrollKey = expand and self.guildKey or nil
        if GameTooltip then GameTooltip:Hide() end
        if UI.frame and UI.frame.scroll then UI.preservedRaceScroll = UI.frame.scroll:GetVerticalScroll() end
        UI:Refresh()
    end
    card.expandButton:SetScript("OnClick", function() card:ToggleExpanded() end)
    card.expandButton:SetScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(iRC:Text(card.expanded and "GUILD_DIRECTORY_LESS" or "GUILD_DIRECTORY_MORE"))
        GameTooltip:Show()
    end)
    card.expandButton:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    card.header:SetScript("OnClick", function() card:ToggleExpanded() end)
    card.header:SetScript("OnEnter", function(self)
        if not GameTooltip or not card.report then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(card.report.guildName or "")
        GameTooltip:AddLine(card.origin:GetText(), 0.78, 0.78, 0.78, true)
        GameTooltip:AddLine(card.tag:GetText(), 1, 1, 1, true)
        GameTooltip:Show()
    end)
    card.header:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    card.stats = {}
    for index, key in ipairs({ "GUILD_DIRECTORY_ACTIVE", "GUILD_DIRECTORY_PEAK", "GUILD_DIRECTORY_MEMBERS" }) do
        local stat = CreateFrame("Button", nil, card.header)
        stat:SetHeight(GUILD_DIRECTORY_ROW_HEIGHT)
        stat.label = stat:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        stat.label:SetPoint("LEFT")
        stat.label:SetText(iRC:Text(key))
        stat.label:Hide()
        stat.value = stat:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        stat.value:SetAllPoints()
        stat.value:SetJustifyH("RIGHT")
        stat:SetScript("OnClick", function() card:ToggleExpanded() end)
        stat:SetScript("OnEnter", function(self)
            if not GameTooltip then return end
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(self.label:GetText())
            GameTooltip:AddLine(self.tooltipValue or self.value:GetText(), 1, 1, 1)
            GameTooltip:Show()
        end)
        stat:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
        card.stats[index] = stat
    end
    card.rowAge = card.header:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    card.rowAge:SetJustifyH("RIGHT")
    card.rowAge:SetWordWrap(false)
    card.metaHit = CreateFrame("Frame", nil, card.details)
    card.metaHit:SetPoint("TOPLEFT", card, "TOPLEFT", 20, -GUILD_DIRECTORY_ROW_HEIGHT - 10)
    card.metaHit:SetPoint("TOPRIGHT", card, "TOPRIGHT", -20, -GUILD_DIRECTORY_ROW_HEIGHT - 10)
    card.metaHit:SetHeight(15)
    card.metaHit:EnableMouse(true)
    card.freshness = card.metaHit:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    card.freshness:SetAllPoints()
    card.freshness:SetJustifyH("LEFT")
    card.metaHit:SetScript("OnEnter", function(self)
        if not GameTooltip or not card.report then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(card.report.guildName or "")
        GameTooltip:AddLine(card.reportMetadata or "", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    card.metaHit:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    card.header:SetScript("OnEnter", function(self)
        if not GameTooltip or not card.report then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(card.report.guildName or "")
        GameTooltip:AddLine(card.tag:GetText(), 1, 1, 1)
        GameTooltip:AddLine(card.freshness:GetText(), 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    card.header:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    card.rulesSeparator = card.details:CreateTexture(nil, "ARTWORK")
    card.rulesSeparator:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -GUILD_DIRECTORY_ROW_HEIGHT)
    card.rulesSeparator:SetPoint("TOPRIGHT", card, "TOPRIGHT", 0, -GUILD_DIRECTORY_ROW_HEIGHT)
    card.rulesSeparator:SetHeight(1)
    card.rulesSeparator:SetColorTexture(0.6, 0.42, 0.16, 0.35)
    local function title()
        local text = card.details:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        text:SetTextColor(unpack(COLORS.gold))
        text:SetJustifyH("LEFT")
        return text
    end
    local function body()
        local text = card.details:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        text:SetJustifyH("LEFT")
        text:SetJustifyV("TOP")
        text:SetWordWrap(true)
        return text
    end
    card.detailsGuildName = card.details:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    card.detailsGuildName:SetJustifyH("LEFT")
    card.detailsGuildName:SetJustifyV("TOP")
    card.detailsGuildName:SetWordWrap(true)
    card.detailsGuildName:SetTextColor(unpack(COLORS.gold))
    card.descriptionTitle, card.description = title(), body()
    card.rulesTitle, card.rulesText = title(), body()
    card.progressTitle, card.progressText = title(), body()
    card.progressTitle:SetText("Progress PvE / PvP")
    card.descriptionTitle:SetText(iRC:Text("GUILD_DIRECTORY_DESCRIPTION"))
    card.rulesTitle:SetText(iRC:Text("GUILD_STATS_ACTIVE_RULES"))
    card.classesTitle, card.detailStats = title(), body()
    card.racesTitle, card.racesText = title(), body()
    card.racesTitle:SetText("Race Distribution (all characters)")
    card.racesText:SetJustifyH("CENTER")
    card.raceBar = CreateFrame("Frame", nil, card.details, "BackdropTemplate")
    card.raceBar:SetHeight(12)
    createBackdrop(card.raceBar, { 0.015, 0.015, 0.015, 1 }, { 0.48, 0.42, 0.30, 1 })
    card.raceSegments, card.raceLabels = {}, {}
    card.classText = body()
    card.classText:SetJustifyH("CENTER")
    card.classBar = CreateFrame("Frame", nil, card.details, "BackdropTemplate")
    card.classBar:SetHeight(12)
    createBackdrop(card.classBar, { 0.015, 0.015, 0.015, 1 }, { 0.48, 0.42, 0.30, 1 })
    card.classSegments, card.classLabels = {}, {}
    card.contactsLabel, card.noContacts = title(), body()
    card.contactsLabel:SetText(iRC:Text("GUILD_CONTACTS_LABEL"))
    card.noContacts:SetText(iRC:Text("GUILD_STATS_NO_CONTACTS"))
    card.contactButtons = {}
    return card
end

local function makeFactionSection(parent, sectionKey, title)
    local style = FACTION_STYLES[sectionKey]
    local section = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    createBackdrop(section, style.background, style.border)
    section.header = CreateFrame("Button", nil, section)
    section.header:SetPoint("TOPLEFT", 1, -1)
    section.header:SetPoint("TOPRIGHT", -1, -1)
    section.header:SetHeight(34)
    section.header:RegisterForClicks("LeftButtonUp")
    section.title = section.header:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    section.title:SetPoint("LEFT", 13, 0)
    section.title:SetText(title or sectionKey)
    section.title:SetTextColor(unpack(style.border))
    section.title:SetWordWrap(false)
    section.columnLabels = {}
    for _, key in ipairs({ "TAGS", "ACTIVE", "PEAK", "MEMBERS", "UPDATED" }) do
        local label = section.header:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        label:SetText(iRC:Text("GUILD_DIRECTORY_COLUMN_" .. key))
        label:SetWordWrap(false)
        label:SetJustifyH(key == "TAGS" and "LEFT" or "RIGHT")
        section.columnLabels[key] = label
    end
    section.header:SetScript("OnClick", function()
        collapsedFactionSections[sectionKey] = not collapsedFactionSections[sectionKey]
        if UI.frame and UI.frame.scroll then UI.preservedRaceScroll = UI.frame.scroll:GetVerticalScroll() end
        UI:Refresh()
    end)
    section.header:SetScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(iRC:Text(collapsedFactionSections[sectionKey] and "GUILD_STATS_EXPAND_FACTION" or "GUILD_STATS_COLLAPSE_FACTION", title or sectionKey))
        GameTooltip:Show()
    end)
    section.header:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    return section
end

local MAIN_NAVIGATION = {
    { id = "Current Server", header = true },
    { id = "Race Overview", label = iRC:Text("GUILD_STATS_TITLE") },
    { id = "Current Guild", header = true },
    { id = "Guild Overview", label = "Guild Overview", child = true },
    { id = "Guild Rules", label = "Guild Rules", child = true },
    { id = "Guild Members", label = "Guild Members", child = true },
    { id = "Progress", label = "Progress", child = true, requiresGuild = true },
    { id = "Guild Log", label = "Guild Log", child = true, requiresGuild = true },
    { id = "Personal", header = true },
    { id = "Personal Settings", label = "Personal Settings", child = true },
    { id = "Management", header = true, managementHeader = true },
    { id = "Permission Management", label = "Permissions", child = true, guildMasterOnly = true, panelKey = "permissions", requiresConnection = true },
    { id = "Member Management", label = "Member Management", child = true, memberManagement = true, requiresGuild = true },
    { id = "Recruitment Management", label = "Recruitment", child = true, permission = "recruitment", requiresGuild = true },
    { id = "Verification Management", label = iRC:Text("DASHBOARD_VERIFICATION_TITLE"), child = true, verificationManagement = true, dashboardTab = "Verification", requiresConnection = true },
    { id = "Notification Management", label = iRC:Text("GUILD_NOTIFICATIONS_TAB"), child = true, permission = "notifications", panelKey = "notifications", requiresConnection = true, requiresEnforcement = true },
    { id = "Homepage Management", label = iRC:Text("GUILD_HOMEPAGE_TAB"), child = true, permission = "homepage", panelKey = "homepage", requiresConnection = true },
    { id = "Guild-Found Management", label = iRC:Text("GUILDFOUND_TOOLS_TAB"), child = true, permission = "tradeExceptions", panelKey = "guildFound", requiresGuildFound = true },
}

local NAVIGATION_HEADERS, NAVIGATION_PAGES = {}, {}
do
    local section
    for _, item in ipairs(MAIN_NAVIGATION) do
        if item.header then
            section = item.id
            NAVIGATION_HEADERS[#NAVIGATION_HEADERS + 1] = item
        else
            item.navigationSection = section
            NAVIGATION_PAGES[#NAVIGATION_PAGES + 1] = item
        end
    end
end

-- Account-wide navigation customization -----------------------------------

local function getAccountNavigationSettings()
    iRCDB = iRCDB or {}
    iRCCharDB = iRCCharDB or {}
    if type(iRCDB.navigationMenu) ~= "table" then
        -- v0.5.27 stored this layout per character. The first character opened
        -- after upgrading supplies the initial account-wide layout.
        iRCDB.navigationMenu = type(iRCCharDB.navigationMenu) == "table"
            and iRCCharDB.navigationMenu or {}
    end
    -- Access remains character-specific; only presentation preferences move.
    iRCCharDB.navigationMenu = nil
    local settings = iRCDB.navigationMenu
    if type(settings.order) ~= "table" then settings.order = {} end
    if type(settings.hidden) ~= "table" then settings.hidden = {} end
    return settings
end

local function getNavigationPageOrder()
    local settings = getAccountNavigationSettings()
    local known, order = {}, {}
    for _, item in ipairs(NAVIGATION_PAGES) do known[item.id] = item end
    for _, id in ipairs(settings.order) do
        if known[id] and not order[id] then
            order[#order + 1], order[id] = id, true
        end
    end
    for _, item in ipairs(NAVIGATION_PAGES) do
        if not order[item.id] then order[#order + 1], order[item.id] = item.id, true end
    end
    for id in pairs(known) do order[id] = nil end
    settings.order = order
    return order
end

local function getOrderedNavigationItems()
    local pagesById, pagesBySection = {}, {}
    for _, item in ipairs(NAVIGATION_PAGES) do
        pagesById[item.id] = item
        pagesBySection[item.navigationSection] = pagesBySection[item.navigationSection] or {}
    end
    for _, id in ipairs(getNavigationPageOrder()) do
        local item = pagesById[id]
        if item then pagesBySection[item.navigationSection][#pagesBySection[item.navigationSection] + 1] = item end
    end
    local ordered = {}
    for _, header in ipairs(NAVIGATION_HEADERS) do
        ordered[#ordered + 1] = header
        for _, item in ipairs(pagesBySection[header.id] or {}) do ordered[#ordered + 1] = item end
    end
    return ordered
end

local function isNavigationPageHidden(id)
    return getAccountNavigationSettings().hidden[id] == true
end

local function setNavigationPageHidden(id, hidden)
    getAccountNavigationSettings().hidden[id] = hidden and true or nil
end

local function moveNavigationPage(id, direction, eligible)
    local order, pagesById = getNavigationPageOrder(), {}
    for _, item in ipairs(NAVIGATION_PAGES) do pagesById[item.id] = item end
    local index
    for current, pageId in ipairs(order) do if pageId == id then index = current break end end
    if not index then return false end
    local section = pagesById[id] and pagesById[id].navigationSection
    local target = index + direction
    while target >= 1 and target <= #order do
        local targetItem = pagesById[order[target]]
        if targetItem and targetItem.navigationSection == section
            and (not eligible or eligible(targetItem)) then
            order[index], order[target] = order[target], order[index]
            getAccountNavigationSettings().order = order
            return true
        end
        target = target + direction
    end
    return false
end

local DEFAULT_OPEN_LAST = "__LAST__"

local function getNavigationLabel(category)
    if category == DEFAULT_OPEN_LAST then return "Last viewed page" end
    for _, item in ipairs(MAIN_NAVIGATION) do
        if not item.header and item.id == category then return item.label end
    end
    return nil
end

local MANAGEMENT_PANEL_KEYS = {
    ["Permission Management"] = "permissions",
    ["Notification Management"] = "notifications",
    ["Homepage Management"] = "homepage",
    ["Guild-Found Management"] = "guildFound",
}

local DASHBOARD_PANEL_TABS = {
    ["Verification Management"] = "Verification",
}

local function currentServerNavigationName()
    if iRC:IsForeverClient() then
        return iRC.GameVersionName or "Forever"
    end
    local name = GetRealmName and GetRealmName()
    if not name or name == "" then return "Current Server" end
    return #name > 24 and (name:sub(1, 21) .. "...") or name
end

local function currentGuildNavigationName()
    local name = GetGuildInfo and GetGuildInfo("player")
    if not name or name == "" then return "Current Guild" end
    return #name > 24 and (name:sub(1, 21) .. "...") or name
end

-- Roster management helpers -------------------------------------------------

local function getProfile(frame)
    if not frame.subjectName or iRC:NormalizeName(frame.subjectName) == iRC:NormalizeName(iRC:GetPlayerName()) then
        return iRC:GetLocalProfile()
    end
    local connection = iRC:GetConnection()
    local profile = connection and connection.members[iRC:NormalizeName(frame.subjectName)]
    return profile
end

local function getNativeGuildRank()
    local ownRank
    if GetGuildInfo then
        local _, _, guildInfoRank = GetGuildInfo("player")
        ownRank = guildInfoRank
    end
    if type(ownRank) ~= "number" then
        ownRank = iRC:GetGuildMemberRankIndex(iRC:GetPlayerName())
    end
    return ownRank
end

local function cleanSystemMessage(message)
    return tostring(message or "")
        :gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
        :gsub("|H.-|h(.-)|h", "%1"):match("^%s*(.-)%s*$")
end

local function isNativePermissionDeniedMessage(message)
    local plain = cleanSystemMessage(message):lower()
    local localized = tostring(_G.ERR_GUILD_PERMISSIONS or ""):lower():match("^%s*(.-)%s*$")
    if localized ~= "" and plain == localized then return true end
    return plain:find("you do not have permission", 1, true) ~= nil
        or plain:find("you don't have permission", 1, true) ~= nil
        or plain:find("you dont have permission", 1, true) ~= nil
end

local function getGuildRankCount()
    local count = GuildControlGetNumRanks and tonumber(GuildControlGetNumRanks()) or 0
    if count and count > 0 then return math.floor(count) end
    local highest = 0
    for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
        if type(member.rankIndex) == "number" then highest = math.max(highest, member.rankIndex) end
    end
    return highest + 1
end

local function isRankActionEligible(member, action, testAdminPreview)
    if not member or type(member.rankIndex) ~= "number"
        or iRC:NormalizeName(member.name) == iRC:NormalizeName(iRC:GetPlayerName()) then return false end
    if testAdminPreview == true and iRC:IsTestAdminGuildMaster() then
        return action == "PROMOTE" and member.rankIndex > 0
            or action == "DEMOTE" and member.rankIndex < getGuildRankCount() - 1
    end
    local ownRank = getNativeGuildRank()
    if type(ownRank) ~= "number" or member.rankIndex <= ownRank then return false end
    if action == "PROMOTE" then return member.rankIndex > ownRank + 1 end
    if action == "DEMOTE" then return member.rankIndex < getGuildRankCount() - 1 end
    return false
end

local function getRankActionMembers(rankIndex, action, testAdminPreview)
    local members = {}
    for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
        if member.rankIndex == rankIndex and isRankActionEligible(member, action, testAdminPreview) then
            members[#members + 1] = member
        end
    end
    table.sort(members, function(a, b) return iRC:NormalizeName(a.name) < iRC:NormalizeName(b.name) end)
    return members
end

local function getEligibleInactiveMembers(threshold, testAdminPreview, excludedRank, excludeAlts)
    threshold = math.max(0, math.min(9999, math.floor(tonumber(threshold) or 30)))
    excludedRank = type(excludedRank) == "number" and excludedRank or nil
    local members = {}
    local selfKey = iRC:NormalizeName(iRC:GetPlayerName())
    local ownRank = getNativeGuildRank()
    local preview = testAdminPreview == true and iRC:IsTestAdminGuildMaster()
    if not preview and type(ownRank) ~= "number" then return members end
    for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
        if not member.online and tonumber(member.lastOnlineDays) and member.lastOnlineDays >= threshold
            and iRC:NormalizeName(member.name) ~= selfKey
            and not (excludedRank and type(member.rankIndex) == "number" and member.rankIndex <= excludedRank)
            and not (excludeAlts == true and iRC.Identity and iRC.Identity:IsAlt(member.name))
            and (preview or type(member.rankIndex) == "number" and member.rankIndex > ownRank) then
            members[#members + 1] = member
        end
    end
    table.sort(members, function(a, b)
        if a.lastOnlineDays ~= b.lastOnlineDays then return a.lastOnlineDays > b.lastOnlineDays end
        return iRC:NormalizeName(a.name) < iRC:NormalizeName(b.name)
    end)
    return members
end

local function setTabAppearance(button, active)
    if button.unavailable then
        button:SetBackdropColor(0.045, 0.045, 0.045, 0.78)
        button:SetBackdropBorderColor(0.18, 0.18, 0.18, 0.72)
        button.label:SetTextColor(0.42, 0.42, 0.42)
        return
    end
    button:SetBackdropColor(active and 0.24 or 0.08, active and 0.16 or 0.065, active and 0.04 or 0.05, 0.96)
    button:SetBackdropBorderColor(active and 1 or 0.34, active and 0.72 or 0.28, active and 0.18 or 0.20, 1)
    button.label:SetTextColor(unpack(active and COLORS.gold or COLORS.parchment))
end

local function getNavigationUnavailableReason(item)
    if item.requiresConnection and not iRC:IsGuildConnectionActive() then
        return iRC:Text("MANAGEMENT_REQUIRES_CONNECTION")
    end
    if item.requiresEnforcement and not iRC:IsAddonResponseRequired() then
        return iRC:Text("MANAGEMENT_REQUIRES_ENFORCEMENT")
    end
    if item.requiresGuildFound then
        if not iRC:IsGuildConnectionActive() then return iRC:Text("MANAGEMENT_REQUIRES_CONNECTION") end
        local rules = iRC:GetConnectionRules()
        if not rules or (rules.guildFoundOnly ~= true and rules.level60GuildFound ~= true) then
            return iRC:Text("MANAGEMENT_REQUIRES_GUILD_FOUND")
        end
    end
end

local applyMemberSearch

local function memberSortOption(key)
    for _, option in ipairs(MEMBER_SORT_OPTIONS) do
        if option.key == key then return option end
    end
    return MEMBER_SORT_OPTIONS[1]
end

local function sortMemberProfiles(profiles, key, mainKey, searchedKey)
    key = memberSortOption(key).key
    -- Calculate keys once per filtered roster, not while comparing rows or
    -- scrolling. Never reorder the cached roster shared by other pages.
    local sorted = {}
    for _, profile in ipairs(profiles) do
        local name = iRC:NormalizeName(profile.name)
        local value
        if key == "LEVEL_HIGH" or key == "LEVEL_LOW" then value = tonumber(profile.level)
        elseif key == "CLASS" then
            local class = profile.classFile or profile.class
            if class and class ~= "UNKNOWN" then value = iRC:GetClassDisplayName(class):lower() end
        elseif key == "RANK" then value = tonumber(profile.rankIndex)
        elseif key == "LAST_ONLINE" then
            value = profile.online and -1 or tonumber(profile.lastOnlineDays)
            if value and value >= 0 then value = math.floor(value) end
        else value = name end
        local priority = key == "NAME" and mainKey
            and (name == mainKey and 1 or (name == searchedKey and 2 or 3)) or 1
        sorted[#sorted + 1] = { profile = profile, name = name, value = value, priority = priority }
    end
    table.sort(sorted, function(a, b)
        if a.priority ~= b.priority then return a.priority < b.priority end
        if (a.value == nil) ~= (b.value == nil) then return b.value == nil end
        if a.value ~= b.value then
            if key == "LEVEL_HIGH" then return a.value > b.value end
            return a.value < b.value
        end
        return a.name < b.name
    end)
    for index, entry in ipairs(sorted) do profiles[index] = entry.profile end
end

local function createMemberSortDropdown(parent, frame)
    local dropdown = makeIRCActionButton(parent, 190, 25, "", false)
    dropdown.text:ClearAllPoints()
    dropdown.text:SetPoint("LEFT", 9, 0)
    dropdown.text:SetPoint("RIGHT", -22, 0)
    dropdown.text:SetFontObject(GameFontHighlightSmall)
    dropdown.text:SetJustifyH("LEFT")
    dropdown.arrow = dropdown:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    dropdown.arrow:SetPoint("RIGHT", -9, 0)
    dropdown.arrow:SetText("v")
    local menu = CreateFrame("Frame", nil, dropdown, "BackdropTemplate")
    dropdown.menu = menu
    menu:SetPoint("TOPLEFT", dropdown, "BOTTOMLEFT", 0, -2)
    menu:SetPoint("TOPRIGHT", dropdown, "BOTTOMRIGHT", 0, -2)
    menu:SetHeight(#MEMBER_SORT_OPTIONS * 26 + 8)
    menu:SetFrameStrata("FULLSCREEN_DIALOG")
    menu:SetFrameLevel(parent:GetFrameLevel() + 30)
    menu:SetClampedToScreen(true)
    menu:EnableMouse(true)
    menu:SetScript("OnMouseDown", function() end)
    createBackdrop(menu, { 0.025, 0.022, 0.018, 0.995 }, { 0.72, 0.45, 0.16, 1 })
    menu.buttons = {}
    for index, option in ipairs(MEMBER_SORT_OPTIONS) do
        local button = makeIRCActionButton(menu, 180, 24, iRC:Text(option.label), false)
        button:SetPoint("TOPLEFT", menu, "TOPLEFT", 4, -4 - (index - 1) * 26)
        button:SetPoint("TOPRIGHT", menu, "TOPRIGHT", -4, -4 - (index - 1) * 26)
        button.text:ClearAllPoints()
        button.text:SetPoint("LEFT", 8, 0)
        button.text:SetJustifyH("LEFT")
        button.text:SetFontObject(GameFontHighlightSmall)
        button.sortKey = option.key
        button:SetScript("OnClick", function(self)
            frame.memberSortKey = self.sortKey
            iRC:GetSettings().memberListSort = self.sortKey
            menu:Hide()
            dropdown:Refresh()
            applyMemberSearch(frame)
        end)
        menu.buttons[index] = button
    end
    function dropdown:Refresh()
        local option = memberSortOption(frame.memberSortKey)
        frame.memberSortKey = option.key
        self.text:SetText(iRC:Text("GUILD_MEMBERS_SORT", iRC:Text(option.label)))
        for _, button in ipairs(menu.buttons) do
            local selected = button.sortKey == option.key
            button:SetBackdropColor(selected and 0.18 or 0.08, selected and 0.09 or 0.06, 0.035, 0.98)
            button:SetBackdropBorderColor(unpack(selected and COLORS.gold or { 0.52, 0.38, 0.17, 1 }))
        end
    end
    dropdown:SetScript("OnClick", function(self)
        self:Refresh()
        menu:SetShown(not menu:IsShown())
        if menu:IsShown() then menu:Raise() end
    end)
    dropdown:SetScript("OnHide", function() menu:Hide() end)
    menu:Hide()
    dropdown:Refresh()
    dropdown:Hide()
    return dropdown
end

local function updateMemberSuggestions(frame)
    local search = frame.memberProfessionSearch
    if not search then return end
    local query = search.edit:GetText():lower():gsub("^%s+", ""):gsub("%s+$", "")
    local matches = {}
    if query ~= "" then
        for _, entry in ipairs(frame.memberSearchIndex or {}) do
            local position = entry.lower:find(query, 1, true)
            if position then
                matches[#matches + 1] = { entry = entry, starts = position == 1 }
            end
        end
        table.sort(matches, function(a, b)
            if a.entry.kind ~= b.entry.kind then
                return (MEMBER_SEARCH_PRIORITY[a.entry.kind] or 9) < (MEMBER_SEARCH_PRIORITY[b.entry.kind] or 9)
            end
            if a.starts ~= b.starts then return a.starts end
            return a.entry.lower < b.entry.lower
        end)
    end
    for index, button in ipairs(search.buttons) do
        local match = matches[index]
        button.entry = match and match.entry or nil
        button:SetShown(match ~= nil)
        if match then button.text:SetText(match.entry.label) end
    end
    search.suggestions:SetHeight(12 + math.min(5, #matches) * 23)
    search.suggestions:SetShown(query ~= "" and matches[1] ~= nil and search.edit:HasFocus())
end

local function createMemberProfessionSearch(main, frame)
    local search = CreateFrame("Frame", nil, main)
    search:SetSize(355, 28)
    search:SetPoint("TOPRIGHT", main, "TOPRIGHT", -18, -11)
    search.edit = CreateFrame("EditBox", nil, search, "InputBoxTemplate")
    search.edit:SetSize(342, 22)
    search.edit:SetPoint("RIGHT", search, "RIGHT", 0, 0)
    search.edit:SetAutoFocus(false)
    search.edit:SetMaxLetters(80)
    search.edit:SetTextInsets(5, 5, 0, 0)
    search.edit:SetText("")
    search.hint = search:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    search.hint:SetPoint("LEFT", search.edit, "LEFT", 6, 0)
    search.hint:SetText("Search names, linked alts, professions & recipes...")
    search.hint:SetTextColor(0.76, 0.72, 0.64)
    search.suggestions = CreateFrame("Frame", nil, search, "BackdropTemplate")
    search.suggestions:SetSize(355, 128)
    search.suggestions:SetPoint("TOPLEFT", search.edit, "BOTTOMLEFT", 0, -2)
    search.suggestions:SetFrameStrata("DIALOG")
    search.suggestions:SetFrameLevel(main:GetFrameLevel() + 20)
    search.suggestions:SetBackdrop({ bgFile = "Interface\\BUTTONS\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 10,
        insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    search.suggestions:SetBackdropColor(0.03, 0.03, 0.03, 0.98)
    search.suggestions:SetBackdropBorderColor(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.85)
    search.buttons = {}
    for index = 1, 5 do
        local button = CreateFrame("Button", nil, search.suggestions)
        button:SetSize(337, 23)
        button:SetPoint("TOPLEFT", search.suggestions, "TOPLEFT", 7, -6 - (index - 1) * 23)
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        button.text:SetPoint("LEFT", button, "LEFT", 7, 0)
        button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
        button.highlight:SetAllPoints()
        button.highlight:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.18)
        button:SetScript("OnClick", function(self)
            if not self.entry then return end
            frame.memberSearchSelection = self.entry
            search.edit.settingSelection = true
            search.edit:SetText(self.entry.label)
            search.edit.settingSelection = nil
            search.edit:ClearFocus()
            search.suggestions:Hide()
            applyMemberSearch(frame)
        end)
        search.buttons[index] = button
    end
    search.edit:SetScript("OnTextChanged", function(self)
        search.hint:SetShown(self:GetText() == "")
        if self.settingSelection then return end
        frame.memberSearchSelection = nil
        updateMemberSuggestions(frame)
        if frame.allMemberData then applyMemberSearch(frame) end
    end)
    search.edit:SetScript("OnEditFocusGained", function() updateMemberSuggestions(frame) end)
    search.edit:SetScript("OnEditFocusLost", function(self)
        C_Timer.After(0, function()
            if not self:HasFocus() and not iRC:IsMouseOverFrame(search.suggestions) then
                search.suggestions:Hide()
            end
        end)
    end)
    search.edit:SetScript("OnEscapePressed", function(self) self:ClearFocus(); search.suggestions:Hide() end)
    search.edit:SetScript("OnEnterPressed", function(self)
        local first = search.buttons[1]
        if first.entry and search.suggestions:IsShown() then first:Click() else self:ClearFocus() end
    end)
    iRC:StyleSearchBox(search.edit, search.hint)
    search:Hide()
    search.suggestions:Hide()
    return search
end

-- One-time frame construction ----------------------------------------------

-- Create builds every page once. The update functions below populate only the
-- active page, while virtualized lists render just the rows inside the viewport.
function UI:Create()
    if self.frame then return self.frame end

    local frame = CreateFrame("Frame", "iRCMainFrame", UIParent, "BackdropTemplate")
    local settings = iRC:GetSettings()
    frame:SetSize(980, 650)
    frame:SetScale(settings.mainWindowScale or 1)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("DIALOG")
    frame:SetToplevel(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:EnableMouseWheel(true)
    frame:SetScript("OnMouseWheel", function() end)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    createBackdrop(frame, { 0.025, 0.022, 0.018, 0.98 }, { 0.42, 0.35, 0.19, 1 })
    frame:Hide()
    frame:HookScript("OnShow", function() iRC:CloseOtherAddonMenus() end)
    tinsert(UISpecialFrames, frame:GetName())
    self.frame = frame

    local resize = CreateFrame("Button", nil, frame)
    resize:SetSize(20, 20); resize:SetPoint("BOTTOMRIGHT", -3, 3)
    resize:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    resize:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    resize:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    resize:SetScript("OnMouseDown", function(self, button)
        if button ~= "LeftButton" then return end
        local x, y = GetCursorPosition()
        self.dragging, self.startX, self.startY, self.startScale = true, x, y, frame:GetScale()
    end)
    resize:SetScript("OnUpdate", function(self)
        if not self.dragging then return end
        local x, y = GetCursorPosition()
        local delta = ((x - self.startX) - (y - self.startY)) / (2 * (UIParent:GetEffectiveScale() or 1))
        frame:SetScale(math.max(0.6, math.min(2.0, self.startScale + delta / 815)))
    end)
    resize:SetScript("OnMouseUp", function(self)
        self.dragging = false
        settings.mainWindowScale = math.floor(frame:GetScale() * 20 + 0.5) / 20
        frame:SetScale(settings.mainWindowScale)
        if frame.RefreshScaleSettingControl then frame:RefreshScaleSettingControl() end
    end)
    frame.resizeHandle = resize
    iRC:EnableIdleWindowFade(frame)

    frame.close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    frame.close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 4, 4)
    -- UIPanelCloseButton's default handler routes through Blizzard's panel
    -- manager, which can refuse a close while in combat. This is a normal
    -- addon frame, so hiding it directly is safe in and out of combat.
    frame.close:SetScript("OnClick", function() frame:Hide() end)

    local disableConfirm = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    disableConfirm:SetSize(510, 190)
    disableConfirm:SetPoint("CENTER", frame, "CENTER", 0, 20)
    disableConfirm:SetFrameStrata("FULLSCREEN_DIALOG")
    disableConfirm:SetToplevel(true)
    disableConfirm:EnableMouse(true)
    createBackdrop(disableConfirm, { 0.025, 0.022, 0.018, 1 }, { 0.72, 0.30, 0.16, 1 })
    disableConfirm.title = disableConfirm:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    disableConfirm.title:SetPoint("TOPLEFT", 22, -20)
    disableConfirm.title:SetText(iRC:Text("GUILD_CONNECTION_DISABLE_CONFIRM_TITLE"))
    disableConfirm.title:SetTextColor(unpack(COLORS.gold))
    disableConfirm.body = disableConfirm:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    disableConfirm.body:SetPoint("TOPLEFT", disableConfirm.title, "BOTTOMLEFT", 0, -14)
    disableConfirm.body:SetPoint("TOPRIGHT", disableConfirm, "TOPRIGHT", -22, -52)
    disableConfirm.body:SetJustifyH("LEFT")
    disableConfirm.body:SetJustifyV("TOP")
    disableConfirm.body:SetWordWrap(true)
    disableConfirm.body:SetText(iRC:Text("GUILD_CONNECTION_DISABLE_CONFIRM"))
    local function makeConfirmButton(text, width)
        local button = CreateFrame("Button", nil, disableConfirm, "BackdropTemplate")
        button:SetSize(width, 28)
        createBackdrop(button, { 0.08, 0.06, 0.04, 1 }, { 0.48, 0.35, 0.16, 1 })
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        button.text:SetPoint("CENTER")
        button.text:SetText(text)
        button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
        button.highlight:SetAllPoints()
        button.highlight:SetColorTexture(1, 0.72, 0.22, 0.12)
        return button
    end
    disableConfirm.cancel = makeConfirmButton(iRC:Text("GUILD_CONNECTION_KEEP_ENABLED"), 130)
    disableConfirm.cancel:SetPoint("BOTTOMRIGHT", disableConfirm, "BOTTOMRIGHT", -22, 18)
    disableConfirm.cancel:SetScript("OnClick", function() disableConfirm:Hide() end)
    disableConfirm.accept = makeConfirmButton(iRC:Text("GUILD_CONNECTION_DISABLE"), 130)
    disableConfirm.accept:SetPoint("RIGHT", disableConfirm.cancel, "LEFT", -10, 0)
    disableConfirm.accept:SetBackdropColor(0.20, 0.035, 0.025, 1)
    disableConfirm.accept:SetBackdropBorderColor(0.85, 0.20, 0.12, 1)
    disableConfirm.accept:SetScript("OnClick", function()
        disableConfirm:Hide()
        if iRC:SetGuildConnectionActive(false) ~= false then UI:Refresh() end
    end)
    disableConfirm:Hide()
    frame.disableConfirm = disableConfirm

    local removeMemberConfirm = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    removeMemberConfirm:SetSize(510, 205)
    removeMemberConfirm:SetPoint("CENTER", frame, "CENTER", 0, 20)
    removeMemberConfirm:SetFrameStrata("FULLSCREEN_DIALOG")
    removeMemberConfirm:SetToplevel(true)
    removeMemberConfirm:EnableMouse(true)
    createBackdrop(removeMemberConfirm, { 0.025, 0.022, 0.018, 1 }, { 0.72, 0.30, 0.16, 1 })
    removeMemberConfirm.title = removeMemberConfirm:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    removeMemberConfirm.title:SetPoint("TOPLEFT", 22, -20)
    removeMemberConfirm.title:SetText("Remove inactive guild member?")
    removeMemberConfirm.title:SetTextColor(unpack(COLORS.gold))
    removeMemberConfirm.body = removeMemberConfirm:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    removeMemberConfirm.body:SetPoint("TOPLEFT", removeMemberConfirm.title, "BOTTOMLEFT", 0, -14)
    removeMemberConfirm.body:SetPoint("TOPRIGHT", removeMemberConfirm, "TOPRIGHT", -22, -52)
    removeMemberConfirm.body:SetJustifyH("LEFT")
    removeMemberConfirm.body:SetJustifyV("TOP")
    removeMemberConfirm.body:SetWordWrap(true)
    local function makeRemoveConfirmButton(text, width)
        local button = CreateFrame("Button", nil, removeMemberConfirm, "BackdropTemplate")
        button:SetSize(width, 28)
        createBackdrop(button, { 0.08, 0.06, 0.04, 1 }, { 0.48, 0.35, 0.16, 1 })
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        button.text:SetPoint("CENTER")
        button.text:SetText(text)
        button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
        button.highlight:SetAllPoints()
        button.highlight:SetColorTexture(1, 0.72, 0.22, 0.12)
        return button
    end
    removeMemberConfirm.cancel = makeRemoveConfirmButton("Cancel", 120)
    removeMemberConfirm.cancel:SetPoint("BOTTOMRIGHT", removeMemberConfirm, "BOTTOMRIGHT", -22, 18)
    removeMemberConfirm.cancel:SetScript("OnClick", function()
        removeMemberConfirm.rankAction = nil
        removeMemberConfirm.sourceRank = nil
        removeMemberConfirm.targetRank = nil
        removeMemberConfirm.removeAll = nil
        removeMemberConfirm.linkedRemoval = nil
        removeMemberConfirm.testPreview = nil
        removeMemberConfirm:Hide()
    end)
    removeMemberConfirm.accept = makeRemoveConfirmButton("Remove member", 190)
    removeMemberConfirm.accept:SetPoint("RIGHT", removeMemberConfirm.cancel, "LEFT", -10, 0)
    removeMemberConfirm.accept:SetBackdropColor(0.20, 0.035, 0.025, 1)
    removeMemberConfirm.accept:SetBackdropBorderColor(0.85, 0.20, 0.12, 1)

    removeMemberConfirm.rankTargetLabel = removeMemberConfirm:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    removeMemberConfirm.rankTargetLabel:SetPoint("TOPLEFT", removeMemberConfirm, "TOPLEFT", 22, -142)
    removeMemberConfirm.rankTargetLabel:SetText("Change to")
    removeMemberConfirm.rankTargetDropdown = CreateFrame("Button", nil, removeMemberConfirm, "BackdropTemplate")
    local rankTargetDropdown = removeMemberConfirm.rankTargetDropdown
    rankTargetDropdown:SetSize(300, 26)
    rankTargetDropdown:SetPoint("LEFT", removeMemberConfirm.rankTargetLabel, "RIGHT", 14, 0)
    createBackdrop(rankTargetDropdown, { 0.055, 0.045, 0.032, 0.99 }, { 0.46, 0.35, 0.18, 1 })
    rankTargetDropdown.text = rankTargetDropdown:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    rankTargetDropdown.text:SetPoint("LEFT", 10, 0)
    rankTargetDropdown.text:SetPoint("RIGHT", -30, 0)
    rankTargetDropdown.text:SetJustifyH("LEFT")
    rankTargetDropdown.arrow = rankTargetDropdown:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    rankTargetDropdown.arrow:SetPoint("RIGHT", -10, 0)
    rankTargetDropdown.arrow:SetText("v")
    rankTargetDropdown:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    rankTargetDropdown.menu = CreateFrame("Frame", nil, rankTargetDropdown, "BackdropTemplate")
    rankTargetDropdown.menu:SetPoint("TOPLEFT", rankTargetDropdown, "BOTTOMLEFT", 0, -2)
    rankTargetDropdown.menu:SetPoint("TOPRIGHT", rankTargetDropdown, "BOTTOMRIGHT", 0, -2)
    rankTargetDropdown.menu:SetHeight(12)
    rankTargetDropdown.menu:SetFrameStrata("FULLSCREEN_DIALOG")
    rankTargetDropdown.menu:SetFrameLevel(removeMemberConfirm:GetFrameLevel() + 30)
    rankTargetDropdown.menu:SetClampedToScreen(true)
    rankTargetDropdown.menu:SetToplevel(true)
    rankTargetDropdown.menu:EnableMouse(true)
    rankTargetDropdown.menu:SetScript("OnMouseDown", function() end)
    createBackdrop(rankTargetDropdown.menu, { 0.025, 0.022, 0.018, 0.995 }, { 0.72, 0.45, 0.16, 1 })
    rankTargetDropdown.menu.buttons = {}
    rankTargetDropdown.menu:Hide()

    function rankTargetDropdown:Refresh(options)
        options = options or {}
        self.menu:SetHeight(math.max(12, #options * 28 + 8))
        for index, option in ipairs(options) do
            local button = self.menu.buttons[index]
            if not button then
                button = CreateFrame("Button", nil, self.menu, "BackdropTemplate")
                button:SetHeight(25)
                button:SetPoint("TOPLEFT", self.menu, "TOPLEFT", 5, -5 - (index - 1) * 28)
                button:SetPoint("TOPRIGHT", self.menu, "TOPRIGHT", -5, -5 - (index - 1) * 28)
                createBackdrop(button, { 0.06, 0.05, 0.038, 0.98 }, { 0.28, 0.23, 0.16, 0.9 })
                button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                button.text:SetPoint("LEFT", 9, 0)
                button.text:SetPoint("RIGHT", -9, 0)
                button.text:SetJustifyH("LEFT")
                button:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
                self.menu.buttons[index] = button
            end
            button.rankIndex, button.rankLabel = option.index, option.label
            button.text:SetText(option.label)
            local selected = removeMemberConfirm.targetRank == option.index
            button:SetBackdropColor(selected and 0.19 or 0.06, selected and 0.11 or 0.05,
                selected and 0.035 or 0.038, 0.98)
            button:SetBackdropBorderColor(selected and COLORS.gold[1] or 0.28,
                selected and COLORS.gold[2] or 0.23, selected and COLORS.gold[3] or 0.16, 1)
            button:SetScript("OnClick", function(self)
                removeMemberConfirm.targetRank = self.rankIndex
                rankTargetDropdown.text:SetText(self.rankLabel)
                rankTargetDropdown.menu:Hide()
                rankTargetDropdown:Refresh(removeMemberConfirm.rankTargetOptions)
            end)
            button:Show()
            if selected then self.text:SetText(option.label) end
        end
        for index = #options + 1, #self.menu.buttons do self.menu.buttons[index]:Hide() end
    end
    rankTargetDropdown:SetScript("OnClick", function(self)
        self.menu:SetShown(not self.menu:IsShown())
        if self.menu:IsShown() then self.menu:Raise() end
    end)
    function removeMemberConfirm:SetRankTargets(sourceRank, action, testPreview)
        local minimumRank, maximumRank = 0, getGuildRankCount() - 1
        if action == "PROMOTE" and not testPreview then
            local ownRank = getNativeGuildRank()
            minimumRank = type(ownRank) == "number" and ownRank + 1 or sourceRank - 1
        end
        local options = {}
        for _, rank in ipairs(iRC:GetGuildRankOptions()) do
            local validTarget = type(rank.index) == "number" and (action == "PROMOTE"
                and rank.index < sourceRank and rank.index >= minimumRank
                or action == "DEMOTE" and rank.index > sourceRank and rank.index <= maximumRank)
            if validTarget then
                options[#options + 1] = {
                    index = rank.index,
                    label = tostring(rank.name or ("Rank " .. rank.index)) .. " (Rank " .. rank.index .. ")",
                }
            end
        end
        self.rankTargetOptions = options
        self.targetRank = action == "PROMOTE" and sourceRank - 1 or sourceRank + 1
        self.rankTargetLabel:SetText(action == "PROMOTE" and "Promote to" or "Demote to")
        rankTargetDropdown:Refresh(options)
    end
    removeMemberConfirm.rankTargetLabel:Hide()
    rankTargetDropdown:Hide()

    removeMemberConfirm.bulkList = CreateFrame("Frame", nil, removeMemberConfirm, "BackdropTemplate")
    removeMemberConfirm.bulkList:SetPoint("TOPLEFT", removeMemberConfirm, "TOPLEFT", 22, -157)
    removeMemberConfirm.bulkList:SetPoint("BOTTOMRIGHT", removeMemberConfirm, "BOTTOMRIGHT", -22, 58)
    createBackdrop(removeMemberConfirm.bulkList, { 0.04, 0.032, 0.025, 0.98 }, { 0.42, 0.31, 0.15, 0.95 })
    local bulkScroll = CreateFrame("ScrollFrame", nil, removeMemberConfirm.bulkList, "UIPanelScrollFrameTemplate")
    iRC:StyleScrollFrame(bulkScroll)
    bulkScroll:SetPoint("TOPLEFT", removeMemberConfirm.bulkList, "TOPLEFT", 7, -7)
    bulkScroll:SetPoint("BOTTOMRIGHT", removeMemberConfirm.bulkList, "BOTTOMRIGHT", -28, 7)
    local bulkChild = CreateFrame("Frame", nil, bulkScroll)
    bulkChild:SetSize(492, 1)
    bulkScroll:SetScrollChild(bulkChild)
    removeMemberConfirm.bulkRows = {}
    local function refreshBulkSelection()
        local selected = 0
        for _, candidate in ipairs(removeMemberConfirm.bulkCandidates or {}) do
            if candidate.selected then selected = selected + 1 end
        end
        if removeMemberConfirm.rankAction then
            removeMemberConfirm.accept.text:SetText((removeMemberConfirm.rankAction == "PROMOTE" and "Promote" or "Demote")
                .. " selected (" .. selected .. ")")
        else
            removeMemberConfirm.accept.text:SetText(iRC:Text("INACTIVE_MEMBERS_REMOVE_SELECTED", selected))
        end
        removeMemberConfirm.accept:SetEnabled(selected > 0)
        removeMemberConfirm.accept:SetAlpha(selected > 0 and 1 or 0.42)
    end
    local function renderBulkCandidates()
        local candidates = removeMemberConfirm.bulkCandidates or {}
        local first = math.floor((bulkScroll:GetVerticalScroll() or 0) / 36) + 1
        local scrollHeight = bulkScroll:GetHeight() or 0
        if scrollHeight < 1 then scrollHeight = 300 end
        local visible = math.max(0, math.min(#candidates - first + 1,
            math.ceil(scrollHeight / 36) + 1))
        for slot = 1, visible do
            local index = first + slot - 1
            local candidate = candidates[index]
            local row = removeMemberConfirm.bulkRows[slot]
            if not row then
                row = CreateFrame("Button", nil, bulkChild, "BackdropTemplate")
                row:SetHeight(34)
                createBackdrop(row, { 0.075, 0.06, 0.04, 0.96 }, { 0.27, 0.22, 0.13, 0.9 })
                row.check = CreateFrame("Frame", nil, row, "BackdropTemplate")
                row.check:SetSize(20, 20)
                row.check:SetPoint("LEFT", row, "LEFT", 8, 0)
                createBackdrop(row.check, { 0.035, 0.03, 0.02, 1 }, { 0.68, 0.46, 0.16, 1 })
                row.mark = row.check:CreateTexture(nil, "OVERLAY")
                row.mark:SetSize(24, 24)
                row.mark:SetPoint("CENTER", 0, 0)
                row.mark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
                row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                row.name:SetPoint("LEFT", row.check, "RIGHT", 10, 0)
                row.name:SetWidth(140)
                row.name:SetJustifyH("LEFT")
                row.identity = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
                row.identity:SetPoint("LEFT", row.name, "RIGHT", 6, 0)
                row.identity:SetWidth(165)
                row.identity:SetJustifyH("LEFT")
                row.identity:SetWordWrap(false)
                row.detail = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
                row.detail:SetPoint("RIGHT", row, "RIGHT", -10, 0)
                row.detail:SetWidth(125)
                row.detail:SetJustifyH("RIGHT")
                row.highlight = row:CreateTexture(nil, "HIGHLIGHT")
                row.highlight:SetPoint("TOPLEFT", 3, -3)
                row.highlight:SetPoint("BOTTOMRIGHT", -3, 3)
                row.highlight:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.12)
                row:SetScript("OnClick", function(self)
                    if not self.candidate or self.candidate.locked then return end
                    self.candidate.selected = not self.candidate.selected
                    self.mark:SetShown(self.candidate.selected)
                    self:SetAlpha(self.candidate.selected and 1 or 0.52)
                    refreshBulkSelection()
                end)
                removeMemberConfirm.bulkRows[slot] = row
            end
            row.candidate = candidate
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", bulkChild, "TOPLEFT", 0, -((index - 1) * 36))
            row:SetPoint("TOPRIGHT", bulkChild, "TOPRIGHT", 0, -((index - 1) * 36))
            row.name:SetText(iRC:FormatPlayerName(candidate.name))
            local identityText, identityColor = rankIdentityPresentation(candidate.name)
            row.identity:SetText(identityText and ("[" .. identityText .. "]") or "")
            row.identity:SetTextColor(unpack(identityColor or COLORS.gray))
            row.identity:SetShown(identityText ~= nil)
            row.detail:SetText(candidate.detail or (math.floor(candidate.lastOnlineDays + 0.5) .. " days · "
                .. tostring(candidate.rankName or "Unknown rank")))
            row.mark:SetShown(candidate.selected)
            row:SetAlpha(candidate.selected and 1 or 0.52)
            row:Show()
        end
        for slot = visible + 1, #removeMemberConfirm.bulkRows do removeMemberConfirm.bulkRows[slot]:Hide() end
    end
    local function setBulkCandidates(candidates)
        removeMemberConfirm.bulkCandidates = {}
        for index, member in ipairs(candidates or {}) do
            removeMemberConfirm.bulkCandidates[index] = {
                name = member.name,
                lastOnlineDays = tonumber(member.lastOnlineDays) or 0,
                rankName = member.rankName,
                rankIndex = member.rankIndex,
                detail = member.detail,
                selected = member.selected ~= false,
                locked = member.locked == true,
            }
        end
        bulkChild:SetHeight(math.max(1, #(candidates or {}) * 36))
        bulkScroll:SetVerticalScroll(0)
        renderBulkCandidates()
        refreshBulkSelection()
    end
    bulkScroll:HookScript("OnVerticalScroll", renderBulkCandidates)
    removeMemberConfirm.setBulkCandidates = setBulkCandidates
    function removeMemberConfirm:SetBulkLayout(showPromotionTarget)
        self:SetSize(570, showPromotionTarget and 530 or 490)
        self.bulkList:ClearAllPoints()
        self.bulkList:SetPoint("TOPLEFT", self, "TOPLEFT", 22, showPromotionTarget and -185 or -157)
        self.bulkList:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT", -22, 58)
        self.rankTargetLabel:SetShown(showPromotionTarget == true)
        self.rankTargetDropdown:SetShown(showPromotionTarget == true)
        if not showPromotionTarget then
            self.rankTargetDropdown.menu:Hide()
            self.targetRank, self.rankTargetOptions = nil, nil
        end
    end
    removeMemberConfirm.bulkList:Hide()
    removeMemberConfirm:HookScript("OnHide", function(self) self.linkedRemoval = nil end)

    local function addQueueMemberList(queue)
        queue:SetSize(590, 420)
        queue.batchList = CreateFrame("Frame", nil, queue, "BackdropTemplate")
        queue.batchList:SetPoint("TOPLEFT", queue, "TOPLEFT", 22, -122)
        queue.batchList:SetPoint("BOTTOMRIGHT", queue, "BOTTOMRIGHT", -22, 62)
        queue.batchList:EnableMouse(true)
        createBackdrop(queue.batchList, { 0.04, 0.032, 0.025, 0.99 }, { 0.42, 0.31, 0.15, 0.95 })
        queue.batchList.title = queue.batchList:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        queue.batchList.title:SetPoint("TOPLEFT", queue.batchList, "TOPLEFT", 11, -9)
        queue.batchList.title:SetTextColor(unpack(COLORS.gold))

        local scroll = CreateFrame("ScrollFrame", nil, queue.batchList, "UIPanelScrollFrameTemplate")
        iRC:StyleScrollFrame(scroll)
        scroll:SetPoint("TOPLEFT", queue.batchList, "TOPLEFT", 8, -29)
        scroll:SetPoint("BOTTOMRIGHT", queue.batchList, "BOTTOMRIGHT", -28, 7)
        local child = CreateFrame("Frame", nil, scroll)
        child:SetSize(500, 1)
        scroll:SetScrollChild(child)
        queue.batchList.rows = {}

        local function renderBatchMembers()
            local entries = queue.batchList.entries or {}
            local first = math.floor((scroll:GetVerticalScroll() or 0) / 46) + 1
            local scrollHeight = scroll:GetHeight() or 0
            if scrollHeight < 1 then scrollHeight = 260 end
            local visible = math.max(0, math.min(#entries - first + 1,
                math.ceil(scrollHeight / 46) + 1))
            for slot = 1, visible do
                local index = first + slot - 1
                local entry = entries[index]
                local name, member = entry.name, entry.member
                local row = queue.batchList.rows[slot]
                if not row then
                    row = CreateFrame("Frame", nil, child, "BackdropTemplate")
                    row:SetHeight(42)
                    createBackdrop(row, { 0.055, 0.045, 0.035, 0.98 }, { 0.28, 0.23, 0.16, 0.9 })
                    row.accent = row:CreateTexture(nil, "ARTWORK")
                    row.accent:SetPoint("TOPLEFT", row, "TOPLEFT", 3, -3)
                    row.accent:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 3, 3)
                    row.accent:SetWidth(3)
                    row.number = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
                    row.number:SetPoint("LEFT", row, "LEFT", 11, 0)
                    row.number:SetWidth(24)
                    row.number:SetJustifyH("LEFT")
                    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                    row.name:SetPoint("TOPLEFT", row, "TOPLEFT", 36, -6)
                    row.name:SetWidth(210)
                    row.name:SetJustifyH("LEFT")
                    row.identity = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
                    row.identity:SetPoint("TOPLEFT", row.name, "TOPRIGHT", 8, 0)
                    row.identity:SetPoint("RIGHT", row, "RIGHT", -10, 0)
                    row.identity:SetJustifyH("LEFT")
                    row.identity:SetWordWrap(false)
                    row.detail = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
                    row.detail:SetPoint("BOTTOMLEFT", row.name, "BOTTOMLEFT", 0, -16)
                    row.detail:SetPoint("RIGHT", row, "RIGHT", -10, 0)
                    row.detail:SetJustifyH("LEFT")
                    queue.batchList.rows[slot] = row
                end
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", child, "TOPLEFT", 2, -((index - 1) * 46))
                row:SetPoint("TOPRIGHT", child, "TOPRIGHT", -2, -((index - 1) * 46))
                local identityText, identityColor = rankIdentityPresentation(name)
                local classColor = member and member.classFile and RAID_CLASS_COLORS
                    and RAID_CLASS_COLORS[member.classFile]
                local accent = identityColor or (classColor and { classColor.r, classColor.g, classColor.b })
                    or COLORS.gold
                row.accent:SetColorTexture(accent[1], accent[2], accent[3], 0.95)
                row.number:SetText(tostring(index) .. ".")
                row.name:SetText(iRC:FormatPlayerName(name))
                if classColor then row.name:SetTextColor(classColor.r, classColor.g, classColor.b)
                else row.name:SetTextColor(unpack(COLORS.gold)) end
                row.identity:SetText(identityText and ("[" .. identityText .. "]") or "[UNLINKED]")
                row.identity:SetTextColor(unpack(identityColor or COLORS.gray))
                row.detail:SetText(member and ("Level " .. tostring(member.level or "?") .. " "
                    .. tostring(member.className or member.class or "Unknown class") .. "  ·  "
                    .. tostring(member.rankName or "Unknown rank")) or "Guild roster details unavailable")
                row:Show()
            end
            for slot = visible + 1, #queue.batchList.rows do queue.batchList.rows[slot]:Hide() end
        end
        scroll:HookScript("OnVerticalScroll", renderBatchMembers)

        function queue:SetBatchMembers(names)
            names = names or {}
            self.batchList.title:SetText("Members in this batch (" .. #names .. ")")
            local rosterByName = {}
            for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
                rosterByName[iRC:NormalizeName(member.name)] = member
            end
            self.batchList.entries = {}
            for index, name in ipairs(names) do
                self.batchList.entries[index] = {
                    name = name,
                    member = rosterByName[iRC:NormalizeName(name)],
                }
            end
            child:SetHeight(math.max(1, #names * 46))
            scroll:SetVerticalScroll(0)
            renderBatchMembers()
        end
    end

    local removalQueue = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    removalQueue:SetSize(590, 420)
    removalQueue:SetPoint("CENTER", frame, "CENTER", 0, 20)
    removalQueue:SetFrameStrata("FULLSCREEN_DIALOG")
    removalQueue:SetToplevel(true)
    removalQueue:EnableMouse(true)
    createBackdrop(removalQueue, { 0.025, 0.022, 0.018, 1 }, { 0.72, 0.30, 0.16, 1 })
    removalQueue.title = removalQueue:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    removalQueue.title:SetPoint("TOPLEFT", 22, -20)
    removalQueue.title:SetText(iRC:Text("INACTIVE_MEMBERS_QUEUE_TITLE"))
    removalQueue.title:SetTextColor(unpack(COLORS.gold))
    removalQueue.progress = removalQueue:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    removalQueue.progress:SetPoint("TOPRIGHT", -22, -23)
    removalQueue.body = removalQueue:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    removalQueue.body:SetPoint("TOPLEFT", removalQueue.title, "BOTTOMLEFT", 0, -20)
    removalQueue.body:SetPoint("TOPRIGHT", removalQueue, "TOPRIGHT", -22, -58)
    removalQueue.body:SetJustifyH("LEFT")
    removalQueue.body:SetJustifyV("TOP")
    removalQueue.body:SetWordWrap(true)

    local function makeQueueButton(text, width, secure)
        local template = secure and "SecureActionButtonTemplate,BackdropTemplate" or "BackdropTemplate"
        local button = CreateFrame("Button", nil, removalQueue, template)
        button:SetSize(width, 30)
        createBackdrop(button, { 0.08, 0.06, 0.04, 1 }, { 0.48, 0.35, 0.16, 1 })
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        button.text:SetPoint("CENTER")
        button.text:SetText(text)
        button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
        button.highlight:SetAllPoints()
        button.highlight:SetColorTexture(1, 0.72, 0.22, 0.12)
        return button
    end

    removalQueue.cancel = makeQueueButton(iRC:Text("INACTIVE_MEMBERS_QUEUE_CANCEL"), 140, false)
    removalQueue.cancel:SetPoint("BOTTOMRIGHT", removalQueue, "BOTTOMRIGHT", -22, 18)
    removalQueue.skip = makeQueueButton(iRC:Text("INACTIVE_MEMBERS_QUEUE_SKIP"), 90, false)
    removalQueue.skip:SetPoint("RIGHT", removalQueue.cancel, "LEFT", -10, 0)
    removalQueue.remove = makeQueueButton("Remove member", 245, true)
    removalQueue.remove:SetPoint("RIGHT", removalQueue.skip, "LEFT", -10, 0)
    removalQueue.remove:SetBackdropColor(0.20, 0.035, 0.025, 1)
    removalQueue.remove:SetBackdropBorderColor(0.85, 0.20, 0.12, 1)
    removalQueue.remove:RegisterForClicks("AnyUp")
    removalQueue.remove:SetAttribute("useOnKeyDown", false)
    removalQueue.combatBlocker = makeQueueButton(iRC:Text("INACTIVE_MEMBERS_QUEUE_COMBAT_BUTTON"), 245, false)
    removalQueue.combatBlocker:SetPoint("CENTER", removalQueue.remove, "CENTER", 0, 0)
    removalQueue.combatBlocker:SetFrameLevel(removalQueue.remove:GetFrameLevel() + 10)
    removalQueue.combatBlocker:Hide()
    removalQueue.testRemove = makeQueueButton("Simulate removal", 245, false)
    removalQueue.testRemove:SetPoint("CENTER", removalQueue.remove, "CENTER", 0, 0)
    removalQueue.testRemove:SetFrameLevel(removalQueue.remove:GetFrameLevel() + 20)
    removalQueue.testRemove:SetBackdropColor(0.12, 0.075, 0.025, 1)
    removalQueue.testRemove:SetBackdropBorderColor(0.85, 0.58, 0.16, 1)
    removalQueue.testRemove:Hide()
    addQueueMemberList(removalQueue)

    local advanceRemovalQueue
    local removalMacroName = "iRC_KickQueue"
    local function removalDebug(message, level)
        iRC:DebugMsg("Inactive removal: " .. tostring(message), level or 3)
        if iRC.Diagnostics then iRC.Diagnostics:Trace("INACTIVE_REMOVE", tostring(message)) end
    end

    local function prepareRemovalMacro(memberNames)
        if InCombatLockdown and InCombatLockdown() then
            removalDebug("macro preparation blocked by combat", 2)
            return false
        end
        if not GetMacroIndexByName or not CreateMacro or not EditMacro then
            removalDebug("macro API unavailable", 1)
            return false
        end

        local commands = {}
        for _, memberName in ipairs(memberNames or {}) do
            commands[#commands + 1] = "/gremove " .. tostring(memberName):gsub("[\r\n]", "")
        end
        local command = table.concat(commands, "\n")
        if command == "" or #command > 255 then
            removalDebug("invalid batch macro length=" .. tostring(#command), 1)
            return false
        end
        local index = GetMacroIndexByName(removalMacroName)
        removalDebug("preparing " .. removalMacroName .. " as '" .. command .. "'; existing index="
            .. tostring(index))
        local ok, result
        if index and index > 0 then
            ok, result = pcall(EditMacro, index, removalMacroName, "INV_MISC_QUESTIONMARK", command)
            removalDebug("EditMacro returned ok=" .. tostring(ok) .. ", result=" .. tostring(result), ok and 3 or 1)
        else
            ok, result = pcall(CreateMacro, removalMacroName, "INV_MISC_QUESTIONMARK", command)
            removalDebug("CreateMacro returned ok=" .. tostring(ok) .. ", result=" .. tostring(result), ok and 3 or 1)
        end
        if not ok then return false end

        index = GetMacroIndexByName(removalMacroName)
        if not index or index <= 0 then
            removalDebug("macro lookup failed after write", 1)
            return false
        end
        local actualBody = GetMacroBody and GetMacroBody(index) or nil
        removalDebug("macro ready at index=" .. tostring(index) .. ", body='" .. tostring(actualBody) .. "'"
            .. ", exact=" .. tostring(actualBody == command))
        if actualBody and actualBody ~= command then
            removalDebug("macro body was truncated or changed by WoW", 1)
            return false
        end
        removalQueue.remove:SetAttribute("type1", "macro")
        removalQueue.remove:SetAttribute("macro1", index)
        removalQueue.remove:SetAttribute("macrotext1", nil)
        removalQueue.removeCommand = command
        removalDebug("secure button bound: type1=macro, macro1=" .. tostring(index)
            .. ", useOnKeyDown=" .. tostring(removalQueue.remove:GetAttribute("useOnKeyDown")))
        return true
    end

    local function findQueueCandidate(name, threshold, testPreview, excludedRank, excludeAlts, allowLinkedRemoval)
        if iRC.InvalidateGuildRosterSnapshot then iRC:InvalidateGuildRosterSnapshot() end
        if allowLinkedRemoval then
            local ownRank = getNativeGuildRank()
            for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
                if iRC:NormalizeName(member.name) == iRC:NormalizeName(name)
                    and iRC:NormalizeName(member.name) ~= iRC:NormalizeName(iRC:GetPlayerName())
                    and type(ownRank) == "number" and type(member.rankIndex) == "number"
                    and member.rankIndex > ownRank then
                    return member
                end
            end
            return nil
        end
        for _, member in ipairs(getEligibleInactiveMembers(threshold, testPreview, excludedRank, excludeAlts)) do
            if iRC:NormalizeName(member.name) == iRC:NormalizeName(name) then return member end
        end
        return nil
    end

    local function finishRemovalQueue()
        if not removalQueue.active then return end
        local removed = removalQueue.removed or 0
        local skipped = removalQueue.skipped or 0
        local failed = removalQueue.failed or 0
        removalQueue.active = nil
        removalQueue.waitingNames = nil
        removalQueue.timerTicket = nil
        removalQueue:Hide()
        if removalQueue.testPreview then
            iRC:Print(iRC:Text("INACTIVE_MEMBERS_QUEUE_TEST_COMPLETE", removed, skipped))
        else
            iRC:Print(iRC:Text("INACTIVE_MEMBERS_QUEUE_COMPLETE", removed, skipped, failed))
            iRC:RefreshGuildRoster()
        end
        removalQueue.testPreview = nil
        removalQueue.allowLinkedRemoval = nil
        UI:RefreshIfShown()
    end

    local function abortRemovalQueueForNativePermission()
        if not removalQueue.active or not removalQueue.waitingNames then return false end
        local remaining = math.max(1, (removalQueue.total or 1) - (removalQueue.index or 1) + 1)
        removalQueue.failed = (removalQueue.failed or 0) + remaining
        removalDebug("WoW denied native guild permission; cancelling " .. tostring(remaining)
            .. " queued action(s)", 1)
        removalQueue.active, removalQueue.currentNames, removalQueue.waitingNames = nil, nil, nil
        removalQueue.timerTicket, removalQueue.macroReady, removalQueue.testPreview = nil, nil, nil
        removalQueue.allowLinkedRemoval = nil
        removalQueue:Hide()
        iRC:Print(iRC.Colors.Red .. "Removal queue stopped: WoW says this character does not have native "
            .. "guild permission. " .. tostring(remaining) .. " queued action(s) were cancelled."
            .. iRC.Colors.Reset)
        iRC:RefreshGuildRoster()
        UI:RefreshIfShown()
        return true
    end

    local function resolvePendingRemoval(finalCheck)
        local names = removalQueue.waitingNames
        if not removalQueue.active or not names then return end
        if iRC:DeferLowTraffic("ui:removal-queue-confirm", function()
            resolvePendingRemoval(finalCheck)
        end) then return end
        if iRC.InvalidateGuildRosterSnapshot then iRC:InvalidateGuildRosterSnapshot() end
        local present = {}
        for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
            present[iRC:NormalizeName(member.name)] = true
        end
        local remaining = 0
        for _, name in ipairs(names) do
            if present[iRC:NormalizeName(name)] then remaining = remaining + 1 end
        end
        removalDebug("batch roster check: remaining=" .. tostring(remaining) .. "/" .. tostring(#names)
            .. ", final=" .. tostring(finalCheck == true))
        if remaining > 0 and not finalCheck then return end

        removalQueue.waitingNames = nil
        removalQueue.timerTicket = nil
        for _, name in ipairs(names) do
            if present[iRC:NormalizeName(name)] then
                removalQueue.failed = (removalQueue.failed or 0) + 1
                iRC:Print(iRC.Colors.Red .. iRC:Text("INACTIVE_MEMBERS_QUEUE_FAILED", iRC:FormatPlayerName(name))
                    .. iRC.Colors.Reset)
            else
                removalQueue.removed = (removalQueue.removed or 0) + 1
                if iRC.Identity and iRC.Identity.RecordKnownGuildKick then
                    iRC.Identity:RecordKnownGuildKick(name, iRC:GetPlayerName())
                end
                iRC:Print(iRC:Text("INACTIVE_MEMBERS_QUEUE_CONFIRMED", iRC:FormatPlayerName(name)))
            end
        end
        removalQueue.index = removalQueue.batchNextIndex or ((removalQueue.index or 1) + #names)
        removalQueue.currentNames, removalQueue.batchNextIndex = nil, nil
        advanceRemovalQueue()
        UI:RefreshIfShown()
    end

    advanceRemovalQueue = function()
        if not removalQueue.active or removalQueue.waitingNames then return end
        if not iRC:HasGuildPermission("memberRemoval") then
            iRC:Print(iRC.Colors.Red .. "The removal queue stopped because your delegated permission is no longer active."
                .. iRC.Colors.Reset)
            removalQueue.active = nil
            removalQueue:Hide()
            return
        end

        while removalQueue.index <= removalQueue.total do
            local batchNames, commands = {}, {}
            local cursor = removalQueue.index
            while cursor <= removalQueue.total do
                local requestedName = removalQueue.items[cursor]
                local candidate = findQueueCandidate(requestedName, removalQueue.threshold,
                    removalQueue.testPreview, removalQueue.excludedRank, removalQueue.excludeAlts,
                    removalQueue.allowLinkedRemoval)
                if candidate then
                    local line = "/gremove " .. tostring(candidate.name):gsub("[\r\n]", "")
                    local body = table.concat(commands, "\n")
                    local nextLength = #body + (#commands > 0 and 1 or 0) + #line
                    if nextLength > 255 then break end
                    commands[#commands + 1] = line
                    batchNames[#batchNames + 1] = candidate.name
                else
                    removalQueue.skipped = (removalQueue.skipped or 0) + 1
                    iRC:Print(iRC.Colors.Yellow .. iRC:Text("INACTIVE_MEMBERS_QUEUE_SKIPPED",
                        iRC:FormatPlayerName(requestedName)) .. iRC.Colors.Reset)
                end
                cursor = cursor + 1
            end
            if #batchNames == 0 then
                if cursor <= removalQueue.total then
                    removalQueue.failed = (removalQueue.failed or 0) + 1
                    iRC:Print(iRC.Colors.Red .. "A removal command exceeds WoW's 255-byte macro limit."
                        .. iRC.Colors.Reset)
                    cursor = cursor + 1
                end
                removalQueue.index = cursor
            else
                removalQueue.currentNames = batchNames
                removalQueue.batchNextIndex = cursor
                removalQueue:SetBatchMembers(batchNames)
                local batchEnd = cursor - 1
                removalQueue.progress:SetText(tostring(removalQueue.index) .. "-" .. tostring(batchEnd)
                    .. " / " .. tostring(removalQueue.total))
                if removalQueue.testPreview then
                    removalQueue.macroReady = nil
                    removalQueue.testRemove.text:SetText("Simulate removal batch (" .. #batchNames .. ")")
                    removalQueue.testRemove:Show()
                    removalQueue.combatBlocker:Hide()
                    removalQueue.body:SetText("Test-admin preview: one click simulates removing " .. #batchNames
                        .. " selected members. No guild roster changes will be made.")
                elseif InCombatLockdown and InCombatLockdown() then
                    removalQueue.macroReady = nil
                    removalQueue.testRemove:Hide()
                    removalQueue.body:SetText(iRC:Text("INACTIVE_MEMBERS_QUEUE_COMBAT"))
                    removalQueue.combatBlocker:Show()
                else
                    removalQueue.testRemove:Hide()
                    removalQueue.remove.text:SetText("Remove batch (" .. #batchNames .. ")")
                    removalQueue.macroReady = prepareRemovalMacro(batchNames)
                    removalDebug("popup batch=" .. tostring(#batchNames) .. ", macroReady="
                        .. tostring(removalQueue.macroReady == true))
                    removalQueue.remove:SetEnabled(removalQueue.macroReady == true)
                    removalQueue.remove:SetAlpha(removalQueue.macroReady and 1 or 0.42)
                    removalQueue.combatBlocker:Hide()
                    removalQueue.body:SetText(removalQueue.macroReady
                        and ("Click once to remove this batch of " .. #batchNames
                            .. " members. iRC will verify every removal before continuing.")
                        or "iRC could not create or update its iRC_KickQueue macro. Free a general macro slot, leave combat, and reopen this removal queue.")
                end
                removalQueue.skip:SetEnabled(true)
                removalQueue.skip:SetAlpha(1)
                removalQueue:Show()
                removalQueue:Raise()
                return
            end
        end
        finishRemovalQueue()
    end

    local function startRemovalQueue(names, threshold, testPreview, excludedRank, excludeAlts, allowLinkedRemoval)
        if type(names) ~= "table" or #names == 0 then return false end
        removalQueue.items = names
        removalQueue.total = #names
        removalQueue.index = 1
        removalQueue.threshold = threshold
        removalQueue.excludedRank = type(excludedRank) == "number" and excludedRank or nil
        removalQueue.excludeAlts = excludeAlts == true
        removalQueue.removed = 0
        removalQueue.skipped = 0
        removalQueue.failed = 0
        removalQueue.currentNames = nil
        removalQueue.waitingNames = nil
        removalQueue.batchNextIndex = nil
        removalQueue.timerTicket = nil
        removalQueue.macroReady = nil
        removalQueue.testPreview = testPreview == true
        removalQueue.allowLinkedRemoval = allowLinkedRemoval == true
        removalQueue.active = true
        advanceRemovalQueue()
        return true
    end

    function removalQueue:Cancel()
        self.active = nil
        self.currentNames = nil
        self.waitingNames = nil
        self.batchNextIndex = nil
        self.timerTicket = nil
        self.testPreview = nil
        self.excludedRank = nil
        self.excludeAlts = nil
        self.allowLinkedRemoval = nil
        self:Hide()
    end

    removalQueue.cancel:SetScript("OnClick", function() removalQueue:Cancel() end)
    removalQueue.skip:SetScript("OnClick", function()
        if not removalQueue.active or removalQueue.waitingNames then return end
        local count = #(removalQueue.currentNames or {})
        removalQueue.skipped = (removalQueue.skipped or 0) + count
        removalQueue.index = removalQueue.batchNextIndex or ((removalQueue.index or 1) + math.max(1, count))
        removalQueue.currentNames, removalQueue.batchNextIndex = nil, nil
        advanceRemovalQueue()
    end)
    removalQueue.testRemove:SetScript("OnClick", function()
        if not removalQueue.active or not removalQueue.testPreview or removalQueue.waitingNames
            or not removalQueue.currentNames then return end
        for _, name in ipairs(removalQueue.currentNames) do
            iRC:Print(iRC:Text("INACTIVE_MEMBERS_TEST_REMOVE", iRC:FormatPlayerName(name)))
            removalQueue.removed = (removalQueue.removed or 0) + 1
        end
        removalQueue.index = removalQueue.batchNextIndex or removalQueue.index
        removalQueue.currentNames, removalQueue.batchNextIndex = nil, nil
        advanceRemovalQueue()
    end)
    removalQueue.remove:SetScript("PostClick", function(_, mouseButton)
        removalDebug("secure button PostClick: button=" .. tostring(mouseButton) .. ", active="
            .. tostring(removalQueue.active == true) .. ", macroReady="
            .. tostring(removalQueue.macroReady == true) .. ", command='"
            .. tostring(removalQueue.removeCommand) .. "'")
        if mouseButton ~= "LeftButton" then return end
        if not removalQueue.active or removalQueue.waitingNames or not removalQueue.currentNames then return end
        if InCombatLockdown and InCombatLockdown() then
            removalQueue.body:SetText(iRC:Text("INACTIVE_MEMBERS_QUEUE_COMBAT"))
            removalQueue.combatBlocker:Show()
            return
        end
        if not removalQueue.macroReady then return end
        removalQueue.waitingNames = removalQueue.currentNames
        removalDebug("waiting for roster confirmation of batch size " .. tostring(#removalQueue.waitingNames))
        removalQueue.body:SetText("Waiting for the guild roster to confirm " .. #removalQueue.waitingNames
            .. " removals...")
        removalQueue.remove:SetEnabled(false)
        removalQueue.remove:SetAlpha(0.42)
        removalQueue.skip:SetEnabled(false)
        removalQueue.skip:SetAlpha(0.42)
        iRC:RefreshGuildRoster()
        if C_Timer and C_Timer.After then
            local ticket = {}
            removalQueue.timerTicket = ticket
            C_Timer.After(8, function()
                if removalQueue.timerTicket == ticket then
                    removalDebug("confirmation timeout reached for removal batch", 2)
                    resolvePendingRemoval(true)
                end
            end)
        else
            resolvePendingRemoval(true)
        end
    end)
    removalQueue:RegisterEvent("GUILD_ROSTER_UPDATE")
    removalQueue:RegisterEvent("CHAT_MSG_SYSTEM")
    removalQueue:RegisterEvent("PLAYER_REGEN_DISABLED")
    removalQueue:RegisterEvent("PLAYER_REGEN_ENABLED")
    removalQueue:SetScript("OnEvent", function(_, event, message)
        if not removalQueue.active then return end
        if event == "CHAT_MSG_SYSTEM" and iRC:IsSecretValue(message) then return end
        removalDebug("event=" .. tostring(event) .. ", waiting=" .. tostring(removalQueue.waitingNames ~= nil))
        if event == "CHAT_MSG_SYSTEM" and removalQueue.waitingNames
            and isNativePermissionDeniedMessage(message) then
            abortRemovalQueueForNativePermission()
        elseif event == "GUILD_ROSTER_UPDATE" and removalQueue.waitingNames then
            if C_Timer and C_Timer.After then
                C_Timer.After(0, function() resolvePendingRemoval(false) end)
            else
                resolvePendingRemoval(false)
            end
        elseif event == "PLAYER_REGEN_DISABLED" then
            -- Do not rebuild the queue from native guild-roster data in
            -- combat. Cover the still-bound secure action until regeneration.
            removalQueue.cancel:SetEnabled(false)
            removalQueue.cancel:SetAlpha(0.42)
            removalQueue.skip:SetEnabled(false)
            removalQueue.skip:SetAlpha(0.42)
            if not removalQueue.waitingNames then
                removalQueue.macroReady = nil
                removalQueue.testRemove:Hide()
                removalQueue.body:SetText(iRC:Text("INACTIVE_MEMBERS_QUEUE_COMBAT"))
            end
            removalQueue.combatBlocker:Show()
        elseif event == "PLAYER_REGEN_ENABLED" then
            removalQueue.cancel:SetEnabled(true)
            removalQueue.cancel:SetAlpha(1)
            removalQueue.combatBlocker:Hide()
            if not removalQueue.waitingNames then advanceRemovalQueue() end
        end
    end)
    removalQueue:Hide()
    frame.removalQueue = removalQueue

    local rankQueue = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    rankQueue:SetSize(590, 420)
    rankQueue:SetPoint("CENTER", frame, "CENTER", 0, 20)
    rankQueue:SetFrameStrata("FULLSCREEN_DIALOG")
    rankQueue:SetToplevel(true)
    rankQueue:EnableMouse(true)
    createBackdrop(rankQueue, { 0.025, 0.022, 0.018, 1 }, { 0.72, 0.45, 0.16, 1 })
    rankQueue.title = rankQueue:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    rankQueue.title:SetPoint("TOPLEFT", 22, -20)
    rankQueue.title:SetTextColor(unpack(COLORS.gold))
    rankQueue.progress = rankQueue:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    rankQueue.progress:SetPoint("TOPRIGHT", -22, -23)
    rankQueue.body = rankQueue:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    rankQueue.body:SetPoint("TOPLEFT", rankQueue.title, "BOTTOMLEFT", 0, -20)
    rankQueue.body:SetPoint("TOPRIGHT", rankQueue, "TOPRIGHT", -22, -58)
    rankQueue.body:SetJustifyH("LEFT")
    rankQueue.body:SetJustifyV("TOP")
    rankQueue.body:SetWordWrap(true)

    local function makeRankQueueButton(text, width, secure)
        local template = secure and "SecureActionButtonTemplate,BackdropTemplate" or "BackdropTemplate"
        local button = CreateFrame("Button", nil, rankQueue, template)
        button:SetSize(width, 30)
        createBackdrop(button, { 0.08, 0.06, 0.04, 1 }, { 0.48, 0.35, 0.16, 1 })
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        button.text:SetPoint("CENTER")
        button.text:SetText(text)
        button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
        button.highlight:SetAllPoints()
        button.highlight:SetColorTexture(1, 0.72, 0.22, 0.12)
        return button
    end

    rankQueue.cancel = makeRankQueueButton("Cancel remaining", 140, false)
    rankQueue.cancel:SetPoint("BOTTOMRIGHT", rankQueue, "BOTTOMRIGHT", -22, 18)
    rankQueue.skip = makeRankQueueButton("Skip", 90, false)
    rankQueue.skip:SetPoint("RIGHT", rankQueue.cancel, "LEFT", -10, 0)
    rankQueue.apply = makeRankQueueButton("Change rank", 245, true)
    rankQueue.apply:SetPoint("RIGHT", rankQueue.skip, "LEFT", -10, 0)
    rankQueue.apply:RegisterForClicks("AnyUp")
    rankQueue.apply:SetAttribute("useOnKeyDown", false)
    rankQueue.simulate = makeRankQueueButton("Simulate rank change", 245, false)
    rankQueue.simulate:SetPoint("CENTER", rankQueue.apply, "CENTER", 0, 0)
    rankQueue.simulate:SetFrameLevel(rankQueue.apply:GetFrameLevel() + 20)
    rankQueue.simulate:Hide()
    rankQueue.combatBlocker = makeRankQueueButton("Leave combat to continue", 245, false)
    rankQueue.combatBlocker:SetPoint("CENTER", rankQueue.apply, "CENTER", 0, 0)
    rankQueue.combatBlocker:SetFrameLevel(rankQueue.apply:GetFrameLevel() + 10)
    rankQueue.combatBlocker:Hide()
    addQueueMemberList(rankQueue)

    local advanceRankQueue
    local scheduleRankConfirmationPoll
    local rankMacroName = "iRC_RankQueue"
    local function rankQueueDebug(message, level)
        iRC:DebugMsg("Rank management: " .. tostring(message), level or 3)
        if iRC.Diagnostics then iRC.Diagnostics:Trace("RANK_MANAGEMENT", tostring(message)) end
    end

    local function prepareRankMacro(calls)
        if InCombatLockdown and InCombatLockdown() then return false end
        if not GetMacroIndexByName or not CreateMacro or not EditMacro then return false end
        -- SetGuildRankOrder is Blizzard-only and produces ForceTaint_Strong
        -- from addon Lua, including /run macros. Native guild slash commands
        -- are the supported secure path and move one rank per hardware click.
        local command = table.concat(calls or {}, "\n")
        if command == "" or #command > 255 then return false end
        local index = GetMacroIndexByName(rankMacroName)
        local ok
        if index and index > 0 then
            ok = pcall(EditMacro, index, rankMacroName, "INV_MISC_QUESTIONMARK", command)
        else
            ok = pcall(CreateMacro, rankMacroName, "INV_MISC_QUESTIONMARK", command)
        end
        if not ok then return false end
        index = GetMacroIndexByName(rankMacroName)
        if not index or index <= 0 then return false end
        local actualBody = GetMacroBody and GetMacroBody(index) or nil
        if actualBody and actualBody ~= command then
            rankQueueDebug("macro body was truncated or changed by WoW", 1)
            return false
        end
        rankQueue.apply:SetAttribute("type1", "macro")
        rankQueue.apply:SetAttribute("macro1", index)
        rankQueue.apply:SetAttribute("macrotext1", nil)
        rankQueue.command = command
        rankQueueDebug("prepared '" .. command .. "' at macro index " .. tostring(index))
        return true
    end

    local function getCurrentRank(name)
        if iRC.InvalidateGuildRosterSnapshot then iRC:InvalidateGuildRosterSnapshot() end
        for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
            if iRC:NormalizeName(member.name) == iRC:NormalizeName(name) then
                return member.rankIndex, member
            end
        end
        return nil, nil
    end

    local function finishRankQueue()
        if not rankQueue.active then return end
        local changed, skipped, failed = rankQueue.changed or 0, rankQueue.skipped or 0, rankQueue.failed or 0
        local simulated = rankQueue.testPreview == true
        rankQueue.active, rankQueue.waitingNames, rankQueue.waitingByKey, rankQueue.timerTicket = nil, nil, nil, nil
        rankQueue:Hide()
        if simulated then
            iRC:Print("Rank-management simulation complete: " .. changed .. " change(s), " .. skipped .. " skipped.")
        else
            iRC:Print("Rank-management queue complete: " .. changed .. " rank change(s), " .. skipped
                .. " skipped, " .. failed .. " failed.")
            iRC:RefreshGuildRoster()
        end
        rankQueue.testPreview, rankQueue.targetRank, rankQueue.stageTargetRank = nil, nil, nil
        rankQueue.simulatedRanks = nil
        UI:RefreshIfShown()
    end

    local function abortRankQueueForNativePermission()
        if not rankQueue.active or not rankQueue.waitingNames then return false end
        local remaining = math.max(1, (rankQueue.total or 1) - (rankQueue.index or 1) + 1)
        rankQueue.failed = (rankQueue.failed or 0) + remaining
        rankQueueDebug("WoW denied native guild permission; cancelling " .. tostring(remaining)
            .. " queued action(s)", 1)
        rankQueue.active, rankQueue.currentNames, rankQueue.waitingNames, rankQueue.waitingByKey = nil, nil, nil, nil
        rankQueue.timerTicket, rankQueue.macroReady, rankQueue.testPreview = nil, nil, nil
        rankQueue.targetRank, rankQueue.stageTargetRank, rankQueue.simulatedRanks = nil, nil, nil
        rankQueue:Hide()
        iRC:Print(iRC.Colors.Red .. "Rank-management queue stopped: WoW says this character does not have native "
            .. "guild permission. " .. tostring(remaining) .. " queued action(s) were cancelled."
            .. iRC.Colors.Reset)
        iRC:RefreshGuildRoster()
        UI:RefreshIfShown()
        return true
    end

    local function completeRankBatch()
        if not rankQueue.active or not rankQueue.waitingNames then return false end
        for _ in pairs(rankQueue.waitingByKey or {}) do return false end
        rankQueue.waitingNames, rankQueue.waitingByKey, rankQueue.timerTicket = nil, nil, nil
        rankQueue.index = rankQueue.batchNextIndex or rankQueue.index
        rankQueue.currentNames, rankQueue.batchNextIndex = nil, nil
        iRC:RefreshGuildRoster()
        advanceRankQueue()
        if frame:IsShown() and frame.category == "Member Management"
            and frame.memberManagementView == "RANK" then UI:Refresh()
        else UI:RefreshIfShown() end
        return true
    end

    local function confirmPendingRankMember(name, source)
        if not rankQueue.active or not rankQueue.waitingByKey then return false end
        local key = iRC:NormalizeName(name)
        local confirmedName = rankQueue.waitingByKey[key]
        if not confirmedName then return false end
        local confirmedRank = rankQueue.stageTargetRank
        rankQueueDebug((source or "WoW") .. " confirmed " .. tostring(rankQueue.action)
            .. " for " .. tostring(confirmedName))
        if iRC.RecordConfirmedGuildRankChange then
            iRC:RecordConfirmedGuildRankChange(confirmedName, confirmedRank)
        end
        if iRC.Identity and iRC.Identity.RecordKnownGuildRankChange then
            iRC.Identity:RecordKnownGuildRankChange(confirmedName, rankQueue.action, iRC:GetPlayerName())
        end
        rankQueue.waitingByKey[key] = nil
        rankQueue.changed = (rankQueue.changed or 0) + 1
        iRC:Print((rankQueue.action == "PROMOTE" and "Promoted " or "Demoted ")
            .. iRC:FormatPlayerName(confirmedName) .. ".")
        completeRankBatch()
        return true
    end

    local function rankNameFromConfirmationMessage(message)
        if not rankQueue.active or not rankQueue.waitingByKey then return nil end
        local plain = cleanSystemMessage(message)
        local action = rankQueue.action == "PROMOTE" and "promoted" or "demoted"
        local reportedName = plain:lower():match(" has " .. action .. " (.-) to ")
            or plain:lower():match(" have " .. action .. " (.-) to ")
        if not reportedName then return nil end
        reportedName = reportedName:gsub("^%[", ""):gsub("%]$", "")
        return rankQueue.waitingByKey[iRC:NormalizeName(reportedName)]
    end

    local function resolvePendingRankChange(finalCheck)
        if not rankQueue.active or not rankQueue.waitingNames then return end
        if iRC:DeferLowTraffic("ui:rank-queue-confirm", function()
            resolvePendingRankChange(finalCheck)
        end) then return end
        local wantedRank = rankQueue.stageTargetRank
        local pending = {}
        for _, name in ipairs(rankQueue.waitingNames) do
            if rankQueue.waitingByKey[iRC:NormalizeName(name)] then pending[#pending + 1] = name end
        end
        for _, name in ipairs(pending) do
            local currentRank = getCurrentRank(name)
            rankQueueDebug("batch roster check for " .. tostring(name) .. ": expected=" .. tostring(wantedRank)
                .. ", current=" .. tostring(currentRank) .. ", final=" .. tostring(finalCheck == true))
            if currentRank == wantedRank then confirmPendingRankMember(name, "guild roster") end
            if not rankQueue.waitingNames then return end
        end
        if not finalCheck then return end
        for _, name in ipairs(rankQueue.waitingNames) do
            local key = iRC:NormalizeName(name)
            if rankQueue.waitingByKey[key] then
                rankQueue.waitingByKey[key] = nil
                rankQueue.failed = (rankQueue.failed or 0) + 1
                iRC:Print(iRC.Colors.Red .. "WoW did not confirm the rank change for "
                    .. iRC:FormatPlayerName(name) .. "." .. iRC.Colors.Reset)
            end
        end
        completeRankBatch()
    end

    scheduleRankConfirmationPoll = function(ticket, attempt)
        if iRC:DeferLowTraffic("ui:rank-queue-poll", function()
            scheduleRankConfirmationPoll(ticket, attempt)
        end) then return end
        if not C_Timer or not C_Timer.After then
            resolvePendingRankChange(true)
            return
        end
        C_Timer.After(1.5, function()
            if rankQueue.timerTicket ~= ticket or not rankQueue.waitingNames then return end
            resolvePendingRankChange(attempt >= 8)
            if rankQueue.timerTicket ~= ticket or not rankQueue.waitingNames then return end
            rankQueueDebug("requesting a fresh roster for confirmation attempt " .. tostring(attempt + 1))
            iRC:RefreshGuildRoster()
            scheduleRankConfirmationPoll(ticket, attempt + 1)
        end)
    end

    advanceRankQueue = function()
        if not rankQueue.active or rankQueue.waitingNames then return end
        if not iRC:HasGuildPermission("rankManagement") and not rankQueue.testPreview then
            iRC:Print(iRC.Colors.Red .. "The rank queue stopped because your delegated permission is no longer active."
                .. iRC.Colors.Reset)
            rankQueue.active = nil
            rankQueue:Hide()
            return
        end
        if rankQueue.index > rankQueue.total then
            rankQueue.expectedRank = rankQueue.stageTargetRank
            if rankQueue.expectedRank == rankQueue.targetRank then
                finishRankQueue()
                return
            end
            rankQueue.index = 1
        end
        rankQueue.stageTargetRank = rankQueue.expectedRank
            + (rankQueue.action == "PROMOTE" and -1 or 1)
        while rankQueue.index <= rankQueue.total do
            local batchNames, calls = {}, {}
            local cursor = rankQueue.index
            while cursor <= rankQueue.total do
                local name = rankQueue.items[cursor]
                local currentRank, member = getCurrentRank(name)
                if rankQueue.testPreview then
                    currentRank = rankQueue.simulatedRanks[iRC:NormalizeName(name)] or currentRank
                end
                local valid = currentRank == rankQueue.expectedRank
                    and (rankQueue.testPreview or isRankActionEligible(member, rankQueue.action, false))
                    and (rankQueue.testPreview or member and type(member.name) == "string"
                        and member.name ~= "" and not member.name:find("[/%c]"))
                if valid then
                    local call = rankQueue.testPreview and ""
                        or ((rankQueue.action == "PROMOTE" and "/gpromote " or "/gdemote ") .. member.name)
                    local body = table.concat(calls, "\n")
                    local nextLength = #body + (#calls > 0 and 1 or 0) + #call
                    if nextLength > 255 then break end
                    calls[#calls + 1] = call
                    batchNames[#batchNames + 1] = member.name
                else
                    rankQueue.skipped = rankQueue.skipped + 1
                    iRC:Print(iRC.Colors.Yellow .. "Skipped " .. iRC:FormatPlayerName(name)
                        .. " because their current rank or eligibility changed." .. iRC.Colors.Reset)
                end
                cursor = cursor + 1
            end
            if #batchNames == 0 then
                if cursor <= rankQueue.total then
                    rankQueue.failed = rankQueue.failed + 1
                    iRC:Print(iRC.Colors.Red .. "A rank command exceeds WoW's 255-byte macro limit."
                        .. iRC.Colors.Reset)
                    cursor = cursor + 1
                end
                rankQueue.index = cursor
            else
                rankQueue.currentNames = batchNames
                rankQueue.batchNextIndex = cursor
                rankQueue:SetBatchMembers(batchNames)
                rankQueue.progress:SetText(rankQueue.index .. "-" .. (cursor - 1) .. " / " .. rankQueue.total)
                local verb = rankQueue.action == "PROMOTE" and "Promote" or "Demote"
                local stageDetail = " This step moves Rank " .. rankQueue.expectedRank .. " to Rank "
                    .. rankQueue.stageTargetRank .. "; selected target is Rank " .. rankQueue.targetRank .. "."
                rankQueue.title:SetText(verb .. " guild members")
                if rankQueue.testPreview then
                    rankQueue.macroReady = nil
                    rankQueue.simulate.text:SetText("Simulate " .. verb:lower() .. " batch (" .. #batchNames .. ")")
                    rankQueue.simulate:Show()
                    rankQueue.combatBlocker:Hide()
                    rankQueue.body:SetText("Test-admin preview: one click simulates " .. verb:lower() .. "ing "
                        .. #batchNames .. " members." .. stageDetail .. " No guild rank will be changed.")
                elseif InCombatLockdown and InCombatLockdown() then
                    rankQueue.macroReady = nil
                    rankQueue.simulate:Hide()
                    rankQueue.body:SetText("Rank commands cannot be prepared during combat.")
                    rankQueue.combatBlocker:Show()
                else
                    rankQueue.simulate:Hide()
                    rankQueue.apply.text:SetText(verb .. " batch (" .. #batchNames .. ")")
                    rankQueue.macroReady = prepareRankMacro(calls)
                    rankQueue.apply:SetEnabled(rankQueue.macroReady == true)
                    rankQueue.apply:SetAlpha(rankQueue.macroReady and 1 or 0.42)
                    rankQueue.combatBlocker:Hide()
                    rankQueue.body:SetText(rankQueue.macroReady
                        and ("Click once to move this batch of " .. #batchNames .. " members by one rank."
                            .. stageDetail .. " iRC verifies the result before preparing the next step.")
                        or "iRC could not create or update its iRC_RankQueue macro. Free a general macro slot and reopen the queue.")
                end
                rankQueue.skip:SetEnabled(true)
                rankQueue.skip:SetAlpha(1)
                rankQueue:Show()
                rankQueue:Raise()
                return
            end
        end
        finishRankQueue()
    end

    local function startRankQueue(names, action, expectedRank, testPreview, targetRank)
        if type(names) ~= "table" or #names == 0 or (action ~= "PROMOTE" and action ~= "DEMOTE") then return false end
        targetRank = math.floor(tonumber(targetRank)
            or (action == "PROMOTE" and expectedRank - 1 or expectedRank + 1))
        if action == "PROMOTE" then
            if targetRank < 0 or targetRank >= expectedRank then return false end
            if not testPreview then
                local ownRank = getNativeGuildRank()
                if type(ownRank) ~= "number" or targetRank <= ownRank then return false end
            end
        elseif targetRank <= expectedRank or targetRank >= getGuildRankCount() then
            return false
        end
        rankQueue.items, rankQueue.total, rankQueue.index = names, #names, 1
        rankQueue.action, rankQueue.expectedRank = action, expectedRank
        rankQueue.targetRank = targetRank
        rankQueue.stageTargetRank = expectedRank
        rankQueue.changed, rankQueue.skipped, rankQueue.failed = 0, 0, 0
        rankQueue.simulatedRanks = {}
        for _, name in ipairs(names) do
            rankQueue.simulatedRanks[iRC:NormalizeName(name)] = expectedRank
        end
        rankQueue.currentNames, rankQueue.waitingNames, rankQueue.waitingByKey = nil, nil, nil
        rankQueue.batchNextIndex, rankQueue.timerTicket = nil, nil
        rankQueue.macroReady = nil
        rankQueue.testPreview = testPreview == true
        rankQueue.active = true
        advanceRankQueue()
        return true
    end

    function rankQueue:Cancel()
        self.active, self.currentNames, self.waitingNames, self.waitingByKey = nil, nil, nil, nil
        self.batchNextIndex, self.timerTicket = nil, nil
        self.testPreview, self.targetRank, self.stageTargetRank, self.simulatedRanks = nil, nil, nil, nil
        self:Hide()
    end
    rankQueue.cancel:SetScript("OnClick", function() rankQueue:Cancel() end)
    rankQueue.skip:SetScript("OnClick", function()
        if not rankQueue.active or rankQueue.waitingNames then return end
        local count = #(rankQueue.currentNames or {})
        rankQueue.skipped = rankQueue.skipped + count
        rankQueue.index = rankQueue.batchNextIndex or (rankQueue.index + math.max(1, count))
        rankQueue.currentNames, rankQueue.batchNextIndex = nil, nil
        advanceRankQueue()
    end)
    rankQueue.simulate:SetScript("OnClick", function()
        if not rankQueue.active or not rankQueue.testPreview or not rankQueue.currentNames then return end
        for _, name in ipairs(rankQueue.currentNames) do
            iRC:Print("Test: would " .. rankQueue.action:lower() .. " " .. iRC:FormatPlayerName(name) .. ".")
            rankQueue.changed = rankQueue.changed + 1
            rankQueue.simulatedRanks[iRC:NormalizeName(name)] = rankQueue.stageTargetRank
        end
        rankQueue.index = rankQueue.batchNextIndex or rankQueue.index
        rankQueue.currentNames, rankQueue.batchNextIndex = nil, nil
        advanceRankQueue()
    end)
    rankQueue.apply:SetScript("PostClick", function(_, mouseButton)
        if mouseButton ~= "LeftButton" or not rankQueue.active or rankQueue.waitingNames
            or not rankQueue.currentNames or not rankQueue.macroReady then return end
        if InCombatLockdown and InCombatLockdown() then return end
        rankQueue.waitingNames = rankQueue.currentNames
        rankQueue.waitingByKey = {}
        for _, name in ipairs(rankQueue.waitingNames) do
            rankQueue.waitingByKey[iRC:NormalizeName(name)] = name
            if iRC.Identity and iRC.Identity.RecordKnownGuildRankChange then
                iRC.Identity:RecordKnownGuildRankChange(name, rankQueue.action, iRC:GetPlayerName())
            end
        end
        rankQueue.body:SetText("Waiting for WoW to confirm " .. #rankQueue.waitingNames .. " rank changes...")
        rankQueue.apply:SetEnabled(false)
        rankQueue.apply:SetAlpha(0.42)
        rankQueue.skip:SetEnabled(false)
        rankQueue.skip:SetAlpha(0.42)
        iRC:RefreshGuildRoster()
        if C_Timer and C_Timer.After then
            local ticket = {}
            rankQueue.timerTicket = ticket
            scheduleRankConfirmationPoll(ticket, 1)
        else
            resolvePendingRankChange(true)
        end
    end)
    rankQueue:RegisterEvent("GUILD_ROSTER_UPDATE")
    rankQueue:RegisterEvent("CHAT_MSG_SYSTEM")
    rankQueue:RegisterEvent("PLAYER_REGEN_DISABLED")
    rankQueue:RegisterEvent("PLAYER_REGEN_ENABLED")
    rankQueue:SetScript("OnEvent", function(_, event, message)
        if not rankQueue.active then return end
        if event == "CHAT_MSG_SYSTEM" and iRC:IsSecretValue(message) then return end
        if event == "CHAT_MSG_SYSTEM" and rankQueue.waitingNames
            and isNativePermissionDeniedMessage(message) then
            abortRankQueueForNativePermission()
        elseif event == "CHAT_MSG_SYSTEM" then
            local confirmedName = rankNameFromConfirmationMessage(message)
            if confirmedName then confirmPendingRankMember(confirmedName, "system message") end
        elseif event == "GUILD_ROSTER_UPDATE" and rankQueue.waitingNames then
            if C_Timer and C_Timer.After then C_Timer.After(0, function() resolvePendingRankChange(false) end)
            else resolvePendingRankChange(false) end
        elseif event == "PLAYER_REGEN_DISABLED" then
            -- The secure macro attributes cannot be changed during combat.
            -- Cover the bound button with the non-secure blocker so the old
            -- command cannot be clicked until it is rebuilt after combat.
            rankQueue.cancel:SetEnabled(false)
            rankQueue.cancel:SetAlpha(0.42)
            rankQueue.skip:SetEnabled(false)
            rankQueue.skip:SetAlpha(0.42)
            if not rankQueue.waitingNames then
                rankQueue.macroReady = nil
                rankQueue.simulate:Hide()
                rankQueue.body:SetText("Rank commands cannot be used during combat.")
            end
            rankQueue.combatBlocker:Show()
        elseif event == "PLAYER_REGEN_ENABLED" then
            rankQueue.cancel:SetEnabled(true)
            rankQueue.cancel:SetAlpha(1)
            rankQueue.combatBlocker:Hide()
            if not rankQueue.waitingNames then advanceRankQueue() end
        end
    end)
    rankQueue:Hide()
    frame.rankQueue = rankQueue

    removeMemberConfirm.accept:SetScript("OnClick", function()
        local rankAction = removeMemberConfirm.rankAction
        local sourceRank = removeMemberConfirm.sourceRank
        local targetRank = removeMemberConfirm.targetRank
        local removeAll = removeMemberConfirm.removeAll == true
        local linkedRemoval = removeMemberConfirm.linkedRemoval == true
        local testPreview = removeMemberConfirm.testPreview == true
        local excludedRank = removeMemberConfirm.excludedRank
        local excludeAlts = removeMemberConfirm.excludeAlts == true
        local selectedNames, selectedOrder = {}, {}
        if removeAll then
            for _, candidate in ipairs(removeMemberConfirm.bulkCandidates or {}) do
                if candidate.selected then
                    selectedNames[iRC:NormalizeName(candidate.name)] = candidate.name
                    selectedOrder[#selectedOrder + 1] = candidate.name
                end
            end
        end
        local targetName = removeMemberConfirm.targetName
        local threshold = math.max(0, math.min(9999,
            math.floor(tonumber(removeMemberConfirm.threshold) or 30)))
        removeMemberConfirm:Hide()
        removeMemberConfirm.removeAll = nil
        removeMemberConfirm.linkedRemoval = nil
        removeMemberConfirm.testPreview = nil
        removeMemberConfirm.targetName = nil
        removeMemberConfirm.rankAction = nil
        removeMemberConfirm.sourceRank = nil
        removeMemberConfirm.targetRank = nil
        removeMemberConfirm.excludedRank = nil
        removeMemberConfirm.excludeAlts = nil
        if rankAction then
            if not iRC:HasGuildPermission("rankManagement") and not testPreview then return end
            startRankQueue(selectedOrder, rankAction, sourceRank, testPreview, targetRank)
            return
        end
        if linkedRemoval then
            if not iRC:HasGuildPermission("memberRemoval") then return end
            local ownRank = getNativeGuildRank()
            local rosterByName = {}
            for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
                rosterByName[iRC:NormalizeName(member.name)] = member
            end
            local removals = {}
            for _, name in ipairs(selectedOrder) do
                local member = rosterByName[iRC:NormalizeName(name)]
                if member and iRC:NormalizeName(member.name) ~= iRC:NormalizeName(iRC:GetPlayerName())
                    and type(ownRank) == "number" and type(member.rankIndex) == "number"
                    and member.rankIndex > ownRank then
                    removals[#removals + 1] = member.name
                end
            end
            if #removals == 0 then
                iRC:Print(iRC.Colors.Yellow .. "None of the selected linked characters can be removed by your WoW guild rank."
                    .. iRC.Colors.Reset)
                return
            end
            startRemovalQueue(removals, threshold, false, nil, false, true)
            return
        end
        if removeAll then
            if not iRC:HasGuildPermission("memberRemoval") then return end
            if testPreview then
                startRemovalQueue(selectedOrder, threshold, true, excludedRank, excludeAlts)
                return
            end
            local eligible = getEligibleInactiveMembers(threshold, false, excludedRank, excludeAlts)
            if #eligible == 0 then
                if testPreview then return end
                iRC:Print(iRC.Colors.Yellow .. iRC:Text("INACTIVE_MEMBERS_REMOVE_ALL_NONE") .. iRC.Colors.Reset)
                return
            end
            local removals = {}
            for _, member in ipairs(eligible) do
                if selectedNames[iRC:NormalizeName(member.name)] then removals[#removals + 1] = member.name end
            end
            if #removals == 0 then
                iRC:Print(iRC.Colors.Yellow .. iRC:Text("INACTIVE_MEMBERS_REMOVE_ALL_NONE") .. iRC.Colors.Reset)
                return
            end
            startRemovalQueue(removals, threshold, false, excludedRank, excludeAlts)
            return
        end
        if not targetName or not iRC:HasGuildPermission("memberRemoval") then return end
        local candidate
        for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
            if iRC:NormalizeName(member.name) == iRC:NormalizeName(targetName) then candidate = member break end
        end
        if not candidate or candidate.online or not candidate.lastOnlineDays
            or candidate.lastOnlineDays < threshold or iRC:NormalizeName(candidate.name) == iRC:NormalizeName(iRC:GetPlayerName()) then
            iRC:Print(iRC.Colors.Yellow .. "That member is no longer eligible for inactive-member removal." .. iRC.Colors.Reset)
            return
        end
        local ownRank = getNativeGuildRank()
        if type(ownRank) ~= "number" or type(candidate.rankIndex) ~= "number" or candidate.rankIndex <= ownRank then
            iRC:Print(iRC.Colors.Red .. "Your WoW guild rank cannot remove that member." .. iRC.Colors.Reset)
            return
        end
        startRemovalQueue({ candidate.name }, threshold)
    end)
    removeMemberConfirm:Hide()
    frame.removeMemberConfirm = removeMemberConfirm

    function frame:OpenMemberRemoval(member, source)
        if not member or not member.name or not iRC:HasGuildPermission("memberRemoval") then return false end
        local ownRank = getNativeGuildRank()
        if iRC:NormalizeName(member.name) == iRC:NormalizeName(iRC:GetPlayerName())
            or type(ownRank) ~= "number" or type(member.rankIndex) ~= "number"
            or member.rankIndex <= ownRank then
            iRC:Print(iRC.Colors.Red .. "Your WoW guild rank cannot remove that member." .. iRC.Colors.Reset)
            return false
        end

        local confirm = self.removeMemberConfirm
        confirm.removeAll = true
        confirm.linkedRemoval = true
        confirm.rankAction = nil
        confirm.sourceRank = nil
        confirm.targetRank = nil
        confirm.testPreview = nil
        confirm.targetName = member.name
        confirm.threshold = math.max(0, math.min(9999,
            math.floor(tonumber(self.inactiveMemberDays) or 30)))
        confirm.excludedRank = nil
        confirm.excludeAlts = nil

        local candidates, seen = {}, {}
        local selectedKey = iRC:NormalizeName(member.name)
        local function addCandidate(candidate, selected, locked)
            local key = candidate and iRC:NormalizeName(candidate.name)
            if not key or key == "" or seen[key]
                or key == iRC:NormalizeName(iRC:GetPlayerName())
                or type(candidate.rankIndex) ~= "number" or candidate.rankIndex <= ownRank then return end
            seen[key] = true
            candidates[#candidates + 1] = {
                name = candidate.name,
                rankName = candidate.rankName,
                rankIndex = candidate.rankIndex,
                lastOnlineDays = candidate.lastOnlineDays,
                selected = selected,
                locked = locked,
                detail = candidate.online and "Online" or (candidate.lastOnlineDays
                    and (math.floor(candidate.lastOnlineDays + 0.5) .. " days offline") or "Offline"),
            }
        end
        addCandidate(member, true, true)
        if iRC.Identity then
            local rosterByName = {}
            for _, rosterMember in ipairs(iRC:GetGuildRosterSnapshot()) do
                rosterByName[iRC:NormalizeName(rosterMember.name)] = rosterMember
            end
            for _, linkedName in ipairs(iRC.Identity:GetLinkedCharacters(member.name)) do
                local linkedMember = rosterByName[iRC:NormalizeName(linkedName)]
                if linkedMember and iRC:NormalizeName(linkedMember.name) ~= selectedKey then
                    addCandidate(linkedMember, false, false)
                end
            end
        end

        confirm:SetBulkLayout(false)
        confirm.bulkList:Show()
        confirm.title:SetText(#candidates > 1 and "Remove linked guild characters?" or "Remove guild member?")
        if source == "inactive" then
            local days = math.floor((tonumber(member.lastOnlineDays) or 0) + 0.5)
            confirm.body:SetText(#candidates > 1
                and ("Select which linked characters to remove with " .. iRC:FormatPlayerName(member.name)
                    .. ". The inactive character remains included; linked Mains, Alts, and Bank Alts are optional.")
                or (iRC:FormatPlayerName(member.name) .. " has been offline for approximately " .. days
                    .. " days. Confirm this guild removal below."))
        else
            confirm.body:SetText(#candidates > 1
                and ("Select which characters to remove with " .. iRC:FormatPlayerName(member.name)
                    .. ". The chosen character remains included; linked Mains, Alts, and Bank Alts are optional.")
                or ("Remove " .. iRC:FormatPlayerName(member.name)
                    .. " from the guild? WoW will require a secure click and verify the result."))
        end
        confirm.setBulkCandidates(candidates)
        confirm:Show()
        confirm:Raise()
        return true
    end

    local header = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    header:SetPoint("TOPLEFT", 15, -10)
    header:SetPoint("TOPRIGHT", -15, -10)
    header:SetHeight(52)
    createBackdrop(header, { 0.10, 0.07, 0.035, 0.98 }, { 0.55, 0.41, 0.17, 1 })

    frame.title = header:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    frame.title:SetPoint("TOPLEFT", header, "TOPLEFT", 16, -7)
    frame.title:SetText(iRC.Title or iRC.DisplayName)
    frame.title:SetTextColor(unpack(COLORS.gold))
    frame.player = header:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.player:SetPoint("BOTTOMLEFT", header, "BOTTOMLEFT", 16, 8)
    frame.player:SetWidth(440)
    frame.player:SetJustifyH("LEFT")
    frame.guideButton = makeIRCActionButton(header, 74, 26, iRC:Text("GUIDE_BUTTON"))
    frame.guideButton:SetPoint("RIGHT", header, "RIGHT", -19, 0)
    frame.guideButton:SetScript("OnClick", function() iRC.Guide:Open(frame.category) end)
    frame.connectionStatus = header:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.connectionStatus:SetPoint("TOPRIGHT", header, "TOPRIGHT", -105, -8)
    frame.connectionStatus:SetJustifyH("RIGHT")
    frame.connectionGuild = header:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    frame.connectionGuild:SetPoint("BOTTOMRIGHT", header, "BOTTOMRIGHT", -105, 8)
    frame.connectionGuild:SetWidth(310)
    frame.connectionGuild:SetJustifyH("RIGHT")
    local sidebar = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    sidebar:SetPoint("TOPLEFT", frame, "TOPLEFT", 16, -73)
    sidebar:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 16, 17)
    sidebar:SetWidth(210)
    createBackdrop(sidebar, { 0.18, 0.11, 0.045, 0.98 }, { 0.58, 0.43, 0.18, 1 })
    frame.sidebar = sidebar
    local sidebarScroll = CreateFrame("ScrollFrame", nil, sidebar, "UIPanelScrollFrameTemplate")
    iRC:StyleScrollFrame(sidebarScroll)
    sidebarScroll:SetPoint("TOPLEFT", sidebar, "TOPLEFT", 3, -5)
    sidebarScroll:SetPoint("BOTTOMRIGHT", sidebar, "BOTTOMRIGHT", -23, 5)
    local navigationContent = CreateFrame("Frame", nil, sidebarScroll)
    navigationContent:SetSize(178, 1)
    sidebarScroll:SetScrollChild(navigationContent)
    sidebar:EnableMouseWheel(true)
    sidebar:SetScript("OnMouseWheel", function(_, delta)
        local maximum = math.max(0, navigationContent:GetHeight() - sidebarScroll:GetHeight())
        sidebarScroll:SetVerticalScroll(math.max(0,
            math.min(maximum, sidebarScroll:GetVerticalScroll() - delta * 36)))
    end)
    frame.sidebarScroll = sidebarScroll

    frame.tabs = {}
    for itemIndex, item in ipairs(MAIN_NAVIGATION) do
        if not item.hidden then
            local y = -((itemIndex - 1) * 28 + 10)
            if item.header then
                local heading = navigationContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
                heading:SetPoint("TOPLEFT", navigationContent, "TOPLEFT", 12, y - 4)
                heading:SetWidth(160)
                heading:SetJustifyH("LEFT")
                heading:SetWordWrap(false)
                heading:SetTextColor(unpack(COLORS.gold))
                if item.id == "Current Server" then
                    heading:SetText(currentServerNavigationName())
                    heading:SetWidth(128)
                    frame.serverNameHeader = heading
                    local navigationEdit = makeIRCActionButton(navigationContent, 24, 20, "...", false)
                    navigationEdit:SetPoint("LEFT", heading, "RIGHT", 5, 0)
                    navigationEdit:SetScript("OnClick", function()
                        if not frame.navigationEditor then return end
                        frame.navigationEditor:Refresh()
                        frame.navigationEditor:Show()
                        frame.navigationEditor:Raise()
                    end)
                    navigationEdit:SetScript("OnEnter", function(self)
                        if not GameTooltip then return end
                        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                        GameTooltip:SetText("Edit Menu", unpack(COLORS.gold))
                        GameTooltip:AddLine("Reorder or hide pages for this character.", 0.72, 0.72, 0.72, true)
                        GameTooltip:Show()
                    end)
                    navigationEdit:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
                    frame.navigationEdit = navigationEdit
                elseif item.managementHeader then
                    heading:SetText("Management")
                elseif item.id == "Personal" then
                    heading:SetText("Personal")
                else
                    heading:SetText(currentGuildNavigationName())
                    frame.guildNameHeader = heading
                end
                item.widget = heading
            else
                local tab = CreateFrame("Button", nil, navigationContent, "BackdropTemplate")
                tab:SetSize(item.grandchild and 142 or (item.child and 152 or 166), 25)
                tab:SetPoint("TOPLEFT", item.grandchild and 30 or (item.child and 20 or 10), y)
                createBackdrop(tab, { 0.08, 0.065, 0.05, 0.96 }, { 0.34, 0.28, 0.20, 1 })
                tab:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
                tab.label = tab:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                tab.label:SetPoint("LEFT", 10, 0)
                tab.label:SetText((item.child or item.grandchild) and "- " .. item.label or item.label)
                tab.category = item.id
                tab:SetScript("OnClick", function(self)
                    if self.unavailable then return end
                    local previousCategory = frame.category
                    if previousCategory ~= self.category
                        and (previousCategory == "Member Management"
                            or self.category == "Member Management") then
                        resetInactiveMemberView(frame)
                    end
                    frame.category = self.category
                    if (self.category == "Guild Overview" or self.category == "Guild Rules"
                        or (self.category == "Personal Settings" and previousCategory ~= self.category))
                        and frame.scroll then
                        frame.scroll:SetVerticalScroll(0)
                    end
                    if self.category == "Race Overview" then
                        guildStatsFilter = "ALL"
                        UI.preservedRaceScroll = 0
                        if previousCategory ~= self.category and iRC.RaceGrid then
                            iRC.RaceGrid:RequestGuildCacheFromOpen()
                        end
                    end
                    if self.category ~= "Guild Members" and self.category ~= "Race Overview" then frame.subjectName = iRC:GetPlayerName() end
                    UI:Refresh()
                end)
                tab:SetScript("OnEnter", function(self)
                    if not self.unavailable or not self.unavailableReason or not GameTooltip then return end
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:SetText(self.unavailableReason, 0.75, 0.75, 0.75, 1, true)
                    GameTooltip:Show()
                end)
                tab:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
                frame.tabs[item.id] = tab
                item.widget = tab
            end
        end
    end
    frame.LayoutNavigation = function()
        local testAdminGuildMaster = iRC:IsTestAdminGuildMaster()
        local function hasNavigationPermission(item)
            if item.requiresGuild and not iRC:IsInGuildConnection() then return false end
            if item.guildMasterOnly then return iRC:IsGuildMaster() end
            if item.memberManagement then
                return testAdminGuildMaster or iRC:HasGuildPermission("memberRemoval")
                    or iRC:HasGuildPermission("rankManagement") or iRC:HasGuildPermission("notesView")
            end
            if item.verificationManagement then
                return iRC:HasGuildPermission("verification") or iRC:HasGuildPermission("incidents")
            end
            if not item.permission then return true end
            return iRC:HasGuildPermission(item.permission)
        end
        local showManagement = iRC:HasAnyManagementPermission()
        for _, navigationItem in ipairs(MAIN_NAVIGATION) do
            if (navigationItem.permission or navigationItem.memberManagement or navigationItem.verificationManagement)
                and hasNavigationPermission(navigationItem) then
                showManagement = true
                break
            end
        end
        local visibleIndex = 0
        local orderedNavigation = getOrderedNavigationItems()
        local pageVisible, sectionVisible = {}, {}
        for _, item in ipairs(orderedNavigation) do
            if not item.header then
                local accessible = not item.hidden and hasNavigationPermission(item)
                    and (not item.anyPermission or showManagement)
                local visible = accessible and not isNavigationPageHidden(item.id)
                if item.widget then item.widget.navigationAccessible = accessible end
                pageVisible[item.id] = visible
                if visible then sectionVisible[item.navigationSection] = true end
            end
        end
        for _, item in ipairs(orderedNavigation) do
            local visible = item.header and sectionVisible[item.id] == true or pageVisible[item.id] == true
            local widget = item.widget
            if widget then
                widget:SetShown(visible)
                if visible then
                    if not item.header then
                        widget.unavailableReason = getNavigationUnavailableReason(item)
                        widget.unavailable = widget.unavailableReason ~= nil
                        local highlight = widget.GetHighlightTexture and widget:GetHighlightTexture()
                        if highlight then highlight:SetAlpha(widget.unavailable and 0 or 1) end
                    end
                    visibleIndex = visibleIndex + 1
                    local y = -((visibleIndex - 1) * 28 + 10)
                    widget:ClearAllPoints()
                    widget:SetPoint("TOPLEFT", navigationContent, "TOPLEFT",
                        item.header and 12 or (item.grandchild and 30 or (item.child and 20 or 10)), item.header and y - 4 or y)
                end
            end
        end
        navigationContent:SetHeight(math.max(sidebarScroll:GetHeight(), visibleIndex * 28 + 12))
        for _, item in ipairs(MAIN_NAVIGATION) do
            if item.id == frame.category and ((item.permission and not hasNavigationPermission(item))
                or (item.memberManagement and not hasNavigationPermission(item))
                or (item.verificationManagement and not hasNavigationPermission(item))
                or (item.anyPermission and not showManagement) or getNavigationUnavailableReason(item)) then
                if frame.category == "Member Management" then resetInactiveMemberView(frame) end
                frame.category = "Guild Members"
                break
            end
        end
    end
    frame.LayoutNavigation()

    local main = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    main:SetPoint("TOPLEFT", sidebar, "TOPRIGHT", 13, 0)
    main:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -16, 17)
    createBackdrop(main, { 0.055, 0.047, 0.038, 0.98 }, { 0.46, 0.37, 0.21, 1 })
    frame.main = main
    main:EnableMouse(true)
    main:EnableMouseWheel(true)
    main:SetScript("OnMouseWheel", function() end)

    -- Only block the iRC window beneath a popup. A UIParent-sized shield can
    -- lock unrelated Blizzard UI and the game world if frame ordering changes.
    local modalShield = CreateFrame("Frame", nil, frame)
    modalShield:SetAllPoints(frame)
    modalShield:SetFrameStrata("DIALOG")
    modalShield:SetFrameLevel(frame:GetFrameLevel() + 60)
    modalShield:EnableMouse(true)
    modalShield:EnableMouseWheel(true)
    modalShield:SetScript("OnMouseDown", function() end)
    modalShield:SetScript("OnMouseUp", function() end)
    modalShield:SetScript("OnMouseWheel", function() end)
    modalShield:Hide()
    frame.modalShield = modalShield
    local modalDragHandle = CreateFrame("Frame", nil, frame)
    modalDragHandle:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    modalDragHandle:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -34, 0)
    modalDragHandle:SetHeight(42)
    modalDragHandle:SetFrameStrata("DIALOG")
    modalDragHandle:SetFrameLevel(modalShield:GetFrameLevel() + 1)
    modalDragHandle:EnableMouse(true)
    modalDragHandle:RegisterForDrag("LeftButton")
    modalDragHandle:SetScript("OnDragStart", function() frame:StartMoving() end)
    modalDragHandle:SetScript("OnDragStop", function() frame:StopMovingOrSizing() end)
    modalDragHandle:Hide()
    frame.modalDragHandle = modalDragHandle
    frame.modalPopups = {}
    function frame:RefreshModalShield()
        local visible = false
        for popup in pairs(self.modalPopups) do
            if popup:IsShown() then visible = true; break end
        end
        self.modalShield:SetShown(visible)
        self.modalDragHandle:SetShown(visible)
    end
    function frame:RegisterModalPopup(popup)
        if not popup or self.modalPopups[popup] then return end
        self.modalPopups[popup] = true
        popup:SetFrameStrata("FULLSCREEN_DIALOG")
        popup:SetFrameLevel(self.modalShield:GetFrameLevel() + 5)
        popup:SetToplevel(true)
        popup:EnableMouse(true)
        popup:EnableMouseWheel(true)
        popup:SetScript("OnMouseWheel", function() end)
        popup:HookScript("OnShow", function() self:RefreshModalShield() end)
        popup:HookScript("OnHide", function() self:RefreshModalShield() end)
    end
    frame:RegisterModalPopup(disableConfirm)
    frame:RegisterModalPopup(removeMemberConfirm)
    frame:RegisterModalPopup(removalQueue)
    frame:RegisterModalPopup(rankQueue)

    local navigationEditor = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    navigationEditor:SetSize(560, 560)
    navigationEditor:SetPoint("CENTER", frame, "CENTER", 0, 0)
    navigationEditor:SetClampedToScreen(true)
    createBackdrop(navigationEditor, { 0.025, 0.022, 0.018, 1 }, { 0.75, 0.48, 0.13, 1 })
    navigationEditor.title = navigationEditor:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    navigationEditor.title:SetPoint("TOPLEFT", 20, -17)
    navigationEditor.title:SetText("Edit Left Menu")
    navigationEditor.title:SetTextColor(unpack(COLORS.gold))
    navigationEditor.description = navigationEditor:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    navigationEditor.description:SetPoint("TOPLEFT", navigationEditor.title, "BOTTOMLEFT", 0, -7)
    navigationEditor.description:SetPoint("TOPRIGHT", navigationEditor, "TOPRIGHT", -48, -42)
    navigationEditor.description:SetJustifyH("LEFT")
    navigationEditor.description:SetTextColor(unpack(COLORS.gray))
    navigationEditor.description:SetText("Account-wide layout. Show or hide pages and move them within their section.")

    local navigationEditorList = CreateFrame("Frame", nil, navigationEditor, "BackdropTemplate")
    navigationEditorList:SetPoint("TOPLEFT", navigationEditor, "TOPLEFT", 18, -74)
    navigationEditorList:SetPoint("BOTTOMRIGHT", navigationEditor, "BOTTOMRIGHT", -18, 58)
    createBackdrop(navigationEditorList, { 0.012, 0.012, 0.012, 0.98 }, { 0.34, 0.28, 0.20, 0.95 })
    local navigationEditorScroll = CreateFrame("ScrollFrame", nil, navigationEditorList, "UIPanelScrollFrameTemplate")
    iRC:StyleScrollFrame(navigationEditorScroll)
    navigationEditorScroll:SetPoint("TOPLEFT", navigationEditorList, "TOPLEFT", 8, -8)
    navigationEditorScroll:SetPoint("BOTTOMRIGHT", navigationEditorList, "BOTTOMRIGHT", -28, 8)
    local navigationEditorContent = CreateFrame("Frame", nil, navigationEditorScroll)
    navigationEditorContent:SetSize(490, 1)
    navigationEditorScroll:SetScrollChild(navigationEditorContent)
    navigationEditor.headers, navigationEditor.rows = {}, {}

    local function editorHeaderLabel(item)
        if item.id == "Current Server" then return currentServerNavigationName() end
        if item.id == "Current Guild" then return currentGuildNavigationName() end
        if item.id == "Personal" then return "Personal" end
        return "Management"
    end

    local function editorPageAccessible(item)
        return item and item.widget and item.widget.navigationAccessible == true
    end

    for _, item in ipairs(MAIN_NAVIGATION) do
        if item.header then
            local label = navigationEditorContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            label:SetWidth(470)
            label:SetJustifyH("LEFT")
            label:SetText(editorHeaderLabel(item))
            label:SetTextColor(unpack(COLORS.gold))
            navigationEditor.headers[item.id] = label
        else
            local navigationItem = item
            local row = CreateFrame("Frame", nil, navigationEditorContent, "BackdropTemplate")
            row:SetHeight(34)
            createBackdrop(row, { 0.055, 0.045, 0.035, 0.98 }, { 0.28, 0.23, 0.16, 0.9 })
            row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            row.label:SetPoint("LEFT", row, "LEFT", 11, 0)
            row.label:SetWidth(245)
            row.label:SetJustifyH("LEFT")
            row.label:SetWordWrap(false)
            row.label:SetText(navigationItem.label)
            row.visibility = makeIRCActionButton(row, 76, 24, "Shown", false)
            row.visibility:SetPoint("RIGHT", row, "RIGHT", -128, 0)
            row.visibility:SetScript("OnClick", function()
                setNavigationPageHidden(navigationItem.id, not isNavigationPageHidden(navigationItem.id))
                navigationEditor:Refresh()
                frame.LayoutNavigation()
            end)
            row.up = makeIRCActionButton(row, 54, 24, "Up", false)
            row.up:SetPoint("LEFT", row.visibility, "RIGHT", 6, 0)
            row.up:SetScript("OnClick", function()
                if moveNavigationPage(navigationItem.id, -1, editorPageAccessible) then
                    navigationEditor:Refresh()
                    frame.LayoutNavigation()
                end
            end)
            row.down = makeIRCActionButton(row, 54, 24, "Down", false)
            row.down:SetPoint("LEFT", row.up, "RIGHT", 6, 0)
            row.down:SetScript("OnClick", function()
                if moveNavigationPage(navigationItem.id, 1, editorPageAccessible) then
                    navigationEditor:Refresh()
                    frame.LayoutNavigation()
                end
            end)
            navigationEditor.rows[navigationItem.id] = row
        end
    end

    function navigationEditor:Refresh()
        frame.LayoutNavigation()
        local order, positions, sections, pagesById = getNavigationPageOrder(), {}, {}, {}
        for _, item in ipairs(NAVIGATION_PAGES) do pagesById[item.id] = item end
        for index, id in ipairs(order) do
            positions[id] = index
            for _, item in ipairs(NAVIGATION_PAGES) do
                if item.id == id then sections[id] = item.navigationSection break end
            end
        end
        local editableSections = {}
        for _, item in ipairs(NAVIGATION_PAGES) do
            if editorPageAccessible(item) then editableSections[item.navigationSection] = true end
        end
        for _, label in pairs(self.headers) do label:Hide() end
        for _, row in pairs(self.rows) do row:Hide() end
        local y = 4
        for _, item in ipairs(getOrderedNavigationItems()) do
            if item.header and editableSections[item.id] then
                local label = self.headers[item.id]
                label:ClearAllPoints()
                label:SetPoint("TOPLEFT", navigationEditorContent, "TOPLEFT", 4, -y)
                label:SetText(editorHeaderLabel(item))
                label:Show()
                y = y + 24
            elseif not item.header and editorPageAccessible(item) then
                local row = self.rows[item.id]
                local hidden = isNavigationPageHidden(item.id)
                local position = positions[item.id]
                local canUp, canDown = false, false
                if position then
                    for index = position - 1, 1, -1 do
                        local candidate = pagesById[order[index]]
                        if sections[order[index]] == item.navigationSection and editorPageAccessible(candidate) then
                            canUp = true
                            break
                        end
                    end
                    for index = position + 1, #order do
                        local candidate = pagesById[order[index]]
                        if sections[order[index]] == item.navigationSection and editorPageAccessible(candidate) then
                            canDown = true
                            break
                        end
                    end
                end
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", navigationEditorContent, "TOPLEFT", 2, -y)
                row:SetPoint("TOPRIGHT", navigationEditorContent, "TOPRIGHT", -2, -y)
                row.label:SetTextColor(unpack(hidden and COLORS.gray or COLORS.parchment))
                row.visibility:SetText(hidden and "Hidden" or "Shown")
                row.visibility:SetBackdropColor(hidden and 0.045 or 0.12, hidden and 0.045 or 0.10,
                    hidden and 0.045 or 0.035, 0.98)
                row.visibility:SetBackdropBorderColor(hidden and 0.22 or COLORS.gold[1],
                    hidden and 0.22 or COLORS.gold[2], hidden and 0.22 or COLORS.gold[3], 1)
                row.up:SetEnabled(canUp)
                row.up:SetAlpha(canUp and 1 or 0.38)
                row.down:SetEnabled(canDown)
                row.down:SetAlpha(canDown and 1 or 0.38)
                row:Show()
                y = y + 38
            end
        end
        navigationEditorContent:SetHeight(math.max(1, y + 4))
        navigationEditorScroll:UpdateScrollChildRect()
    end

    local function finishNavigationEditing()
        navigationEditor:Hide()
        frame.LayoutNavigation()
        local currentTab = frame.tabs[frame.category]
        if not currentTab or not currentTab:IsShown() then
            for _, item in ipairs(getOrderedNavigationItems()) do
                local tab = not item.header and frame.tabs[item.id]
                if tab and tab:IsShown() and not tab.unavailable then
                    frame.category = item.id
                    break
                end
            end
        end
        UI:Refresh()
    end

    local navigationEditorClose = CreateFrame("Button", nil, navigationEditor, "UIPanelCloseButton")
    navigationEditorClose:SetPoint("TOPRIGHT", 3, 3)
    navigationEditorClose:SetScript("OnClick", finishNavigationEditing)
    local navigationEditorDone = makeIRCActionButton(navigationEditor, 105, 28, "Done", false)
    navigationEditorDone:SetPoint("BOTTOMRIGHT", navigationEditor, "BOTTOMRIGHT", -18, 17)
    navigationEditorDone:SetScript("OnClick", finishNavigationEditing)
    local navigationEditorReset = makeIRCActionButton(navigationEditor, 145, 28, "Reset to Default", false)
    navigationEditorReset:SetPoint("RIGHT", navigationEditorDone, "LEFT", -8, 0)
    navigationEditorReset:SetScript("OnClick", function()
        iRCDB = iRCDB or {}
        iRCDB.navigationMenu = nil
        navigationEditor:Refresh()
        frame.LayoutNavigation()
    end)
    navigationEditor:Hide()
    frame.navigationEditor = navigationEditor
    frame:RegisterModalPopup(navigationEditor)

    frame.contentTitle = main:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    frame.contentTitle:SetPoint("TOPLEFT", 15, -14)
    frame.contentTitle:SetTextColor(unpack(COLORS.gold))
    frame.raceRefresh = makeIRCActionButton(main, 125, 25, iRC:Text("RL_GRID_REFRESH"), false)
    frame.raceRefresh:SetPoint("TOPRIGHT", -14, -9)
    frame.raceRefresh:SetScript("OnClick", function()
        if frame.category == "Race Overview" and frame.scroll then
            UI.preservedRaceScroll = frame.scroll:GetVerticalScroll()
        end
        if iRC.RaceGrid then iRC.RaceGrid:PublishFromClick() end
        UI:Refresh()
    end)
    frame.raceRefresh:SetScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(iRC:Text("RL_GRID_REFRESH"))
        GameTooltip:AddLine(iRC:Text("RL_GRID_REFRESH_TIP"), 1, 1, 1, true)
        GameTooltip:Show()
    end)
    frame.raceRefresh:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    frame.raceRefresh:SetScript("OnUpdate", function(self, elapsed)
        self.cooldownElapsed = (self.cooldownElapsed or 0) + elapsed
        if frame.cacheUpdating then
            local updating = iRC.RaceGrid and iRC.RaceGrid:IsCacheUpdating()
            frame.cacheUpdating:SetShown(updating and true or false)
            if updating then
                frame.cacheUpdating.rotation = ((frame.cacheUpdating.rotation or 0) + elapsed * 5) % (math.pi * 2)
                if frame.cacheUpdating.spinner.SetRotation then
                    frame.cacheUpdating.spinner:SetRotation(frame.cacheUpdating.rotation)
                end
            end
        end
        if self.cooldownElapsed < 0.25 then return end
        self.cooldownElapsed = 0
        local remaining = iRC.RaceGrid and iRC.RaceGrid:GetRefreshCooldownRemaining() or 0
        self:SetEnabled(remaining <= 0)
        self:SetAlpha(remaining <= 0 and 1 or 0.42)
        self:SetText(remaining > 0 and iRC:Text("RL_GRID_REFRESH_COOLDOWN", math.ceil(remaining)) or iRC:Text("RL_GRID_REFRESH"))
    end)
    frame.raceRefresh:Hide()
    frame.guildOverviewRefresh = makeIRCActionButton(main, 105, 25, "Refresh", false)
    frame.guildOverviewRefresh:SetPoint("TOPRIGHT", -14, -9)
    frame.guildOverviewRefresh:SetScript("OnClick", function()
        if iRC.InvalidateGuildRosterSnapshot then iRC:InvalidateGuildRosterSnapshot() end
        iRC:RefreshGuildRoster()
        UI:Refresh()
    end)
    frame.guildOverviewRefresh:Hide()
    frame.guildOverviewAltToggle = makeIRCActionButton(main, 170, 25, "Main characters only: ON", false)
    frame.guildOverviewAltToggle:SetPoint("RIGHT", frame.guildOverviewRefresh, "LEFT", -8, 0)
    frame.guildOverviewAltToggle:SetScript("OnClick", function()
        local settings = iRC:GetSettings()
        settings.excludeAltsFromGuildSnapshot = settings.excludeAltsFromGuildSnapshot == false
        UI:Refresh()
    end)
    frame.guildOverviewAltToggle:SetScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Guild Overview roster scope")
        GameTooltip:AddLine("Count each linked main and alt group as one player. If an alt is online or recently active, that activity is credited to the main player.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    frame.guildOverviewAltToggle:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    frame.guildOverviewAltToggle:Hide()
    frame.guildOverviewExport = makeIRCActionButton(main, 112, 25, "Export CSV", false)
    frame.guildOverviewExport:SetPoint("RIGHT", frame.guildOverviewAltToggle, "LEFT", -8, 0)
    frame.guildOverviewExport:Hide()
    frame.rulesViewToggle = CreateFrame("Button", nil, main, "BackdropTemplate")
    frame.rulesViewToggle:SetSize(150, 27)
    frame.rulesViewToggle:SetPoint("TOPRIGHT", main, "TOPRIGHT", -14, -9)
    createBackdrop(frame.rulesViewToggle, { 0.055, 0.045, 0.035, 0.98 }, { 0.28, 0.23, 0.16, 0.9 })
    frame.rulesViewToggle.activeGlow = frame.rulesViewToggle:CreateTexture(nil, "BACKGROUND")
    frame.rulesViewToggle.activeGlow:SetPoint("TOPLEFT", 3, -3)
    frame.rulesViewToggle.activeGlow:SetPoint("BOTTOMRIGHT", -3, 3)
    frame.rulesViewToggle.activeGlow:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.18)
    frame.rulesViewToggle.text = frame.rulesViewToggle:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.rulesViewToggle.text:SetPoint("CENTER")
    frame.rulesViewToggle.highlight = frame.rulesViewToggle:CreateTexture(nil, "HIGHLIGHT")
    frame.rulesViewToggle.highlight:SetAllPoints()
    frame.rulesViewToggle.highlight:SetColorTexture(1, 0.72, 0.22, 0.10)
    frame.rulesViewToggle:SetScript("OnClick", function()
        frame.rulesViewAsMember = not frame.rulesViewAsMember
        UI:Refresh()
    end)
    frame.rulesViewToggle:Hide()
    frame.rulesExceptions = makeIRCActionButton(main, 160, 27, iRC:Text("RULES_TRADE_EXCEPTIONS_OPEN"), false)
    frame.rulesExceptions:SetScript("OnClick", function() iRC:ShowGuildFoundExceptions() end)
    frame.rulesExceptions:Hide()
    frame.cacheUpdating = CreateFrame("Frame", nil, main)
    frame.cacheUpdating:SetSize(130, 20)
    frame.cacheUpdating:SetPoint("RIGHT", frame.raceRefresh, "LEFT", -10, 0)
    frame.cacheUpdating.spinner = frame.cacheUpdating:CreateTexture(nil, "ARTWORK")
    frame.cacheUpdating.spinner:SetSize(16, 16)
    frame.cacheUpdating.spinner:SetPoint("LEFT", 0, 0)
    frame.cacheUpdating.spinner:SetTexture("Interface\\COMMON\\Indicator-Yellow")
    frame.cacheUpdating.text = frame.cacheUpdating:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.cacheUpdating.text:SetPoint("LEFT", frame.cacheUpdating.spinner, "RIGHT", 5, 0)
    frame.cacheUpdating.text:SetText(iRC:Text("RACEGRID_CACHE_UPDATING"))
    frame.cacheUpdating:Hide()
    frame.contentSubtitle = main:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    frame.contentSubtitle:SetPoint("TOPLEFT", frame.contentTitle, "BOTTOMLEFT", 0, -5)
    frame.contentSubtitle:SetPoint("RIGHT", main, "RIGHT", -22, 0)
    frame.contentSubtitle:SetJustifyH("LEFT")
    frame.contentSubtitle:SetWordWrap(true)
    frame.memberProfessionSearch = createMemberProfessionSearch(main, frame)
    frame.memberOnlineFilter = frame.memberOnlineFilter or "ALL"
    frame.memberOnlineFilters = {}
    for index, option in ipairs({
        { key = "ALL", label = "All" },
        { key = "ONLINE", label = "Online" },
        { key = "OFFLINE", label = "Offline" },
    }) do
        local button = CreateFrame("Button", nil, main, "BackdropTemplate")
        button:SetSize(92, 24)
        button:SetPoint("TOPLEFT", main, "TOPLEFT", 15 + (index - 1) * 98, -48)
        createBackdrop(button, { 0.055, 0.045, 0.035, 0.96 }, { 0.28, 0.23, 0.16, 0.9 })
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        button.text:SetPoint("CENTER")
        button.text:SetText(option.label)
        button:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        button.filterKey = option.key
        button:SetScript("OnClick", function(self)
            frame.memberOnlineFilter = self.filterKey
            applyMemberSearch(frame)
            UI:Refresh()
        end)
        frame.memberOnlineFilters[index] = button
    end
    frame.memberExport = makeIRCActionButton(main, 126, 25, "Export CSV", false)
    frame.memberExport:SetPoint("TOPRIGHT", main, "TOPRIGHT", -18, -47)
    frame.memberExport:Hide()
    frame.memberSortKey = memberSortOption(settings.memberListSort).key
    frame.memberSort = createMemberSortDropdown(main, frame)
    frame.memberSort:SetPoint("LEFT", frame.memberOnlineFilters[3], "RIGHT", 12, 0)

    frame.progressBucket = "PVE"
    frame.progressTabs = {}
    for index, bucket in ipairs({ "PVE", "PVP" }) do
        local button = makeIRCActionButton(main, 112, 25, bucket == "PVE" and "PvE" or "PvP", false)
        button:SetPoint("TOPLEFT", main, "TOPLEFT", 15 + (index - 1) * 120, -48)
        button:SetScript("OnClick", function()
            frame.progressBucket = bucket
            frame.scroll:SetVerticalScroll(0)
            UI:Refresh()
        end)
        frame.progressTabs[index] = button
        button:Hide()
    end
    frame.progressBack = makeIRCActionButton(main, 116, 25, "All members", false)
    frame.progressBack:SetPoint("TOPRIGHT", main, "TOPRIGHT", -15, -48)
    frame.progressBack:SetScript("OnClick", function()
        frame.progressSelectedName = nil
        frame.scroll:SetVerticalScroll(0)
        UI:Refresh()
    end)
    frame.progressBack:Hide()
    frame.progressRows = {}

    frame.guildStatsFilters = {}
    for index, view in ipairs({ { "ALL", "All" }, { "CHALLENGES", "Challenges" } }) do
        local key = view[1]
        local button = makeIRCActionButton(main, 128, 27, view[2], false)
        button:SetPoint("TOPLEFT", main, "TOPLEFT", 15 + (index - 1) * 133, -50)
        button.viewKey = key
        button:SetScript("OnClick", function()
            guildStatsView, guildStatsFilter = key, "ALL"
            UI.preservedRaceScroll = 0
            UI:Refresh()
        end)
        frame.guildStatsFilters[#frame.guildStatsFilters + 1] = button
    end
    for _, filter in ipairs({
        { key = "ALL", label = "All rulesets", view = "ALL", slot = 1 },
        { key = "pve", label = "PvE", view = "ALL", slot = 2 },
        { key = "pvp", label = "PvP", view = "ALL", slot = 3 },
        { key = "hc", label = "Hardcore", view = "ALL", slot = 4 },
        { key = "rppve", label = "RP-PvE", view = "ALL", slot = 5 },
        { key = "rppvp", label = "RP-PvP", view = "ALL", slot = 6 },
        { key = "ALL", label = "All challenges", view = "CHALLENGES", slot = 1 },
        { key = "RACE_LOCKED", label = "Race-Locked", view = "CHALLENGES", slot = 2 },
        { key = "CLASS_LOCKED", label = "Class-Locked", view = "CHALLENGES", slot = 3 },
        { key = "GUILD_FOUND", label = "Guild-Found", view = "CHALLENGES", slot = 4 },
        { key = "SELF_FOUND", label = "Self-Found", view = "CHALLENGES", slot = 5 },
    }) do
        local filterKey, filterLabel = filter.key, filter.label
        local button = CreateFrame("Button", nil, main, "BackdropTemplate")
        button:SetSize(106, 27)
        button:SetPoint("TOPLEFT", main, "TOPLEFT", 15 + (filter.slot - 1) * 111, -83)
        button.filterView = filter.view
        createBackdrop(button, { 0.055, 0.045, 0.035, 0.96 }, { 0.28, 0.23, 0.16, 0.9 })
        button.activeGlow = button:CreateTexture(nil, "BACKGROUND")
        button.activeGlow:SetPoint("TOPLEFT", button, "TOPLEFT", 3, -3)
        button.activeGlow:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -3, 3)
        button.activeGlow:SetColorTexture(0, 0, 0, 0)
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        button.text:SetPoint("CENTER")
        button.text:SetText(filterLabel)
        button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
        button.highlight:SetAllPoints(button)
        button.highlight:SetColorTexture(1, 0.72, 0.22, 0.10)
        button:SetScript("OnClick", function()
            guildStatsFilter = filterKey
            UI.preservedRaceScroll = 0
            UI:Refresh()
        end)
        button.filterKey = filterKey
        frame.guildStatsFilters[#frame.guildStatsFilters + 1] = button
    end

    frame.guildStatsSearch = CreateFrame("EditBox", nil, main, "InputBoxTemplate")
    frame.guildStatsSearch:SetSize(255, 22)
    frame.guildStatsSearch:SetPoint("TOPLEFT", main, "TOPLEFT", 20, -118)
    frame.guildStatsSearch:SetAutoFocus(false)
    frame.guildStatsSearch:SetMaxLetters(80)
    frame.guildStatsSearch:SetTextInsets(5, 5, 0, 0)
    frame.guildStatsSearch:SetFontObject(GameFontHighlight)
    frame.guildStatsSearch:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    frame.guildStatsSearch:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    frame.guildStatsSearch:SetScript("OnTextChanged", function(self)
        self.hint:SetShown(self:GetText() == "")
        if self.suppressRefresh then return end
        UI.preservedRaceScroll = 0
        UI:Refresh()
    end)
    frame.guildStatsSearch.hint = frame.guildStatsSearch:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    frame.guildStatsSearch.hint:SetPoint("LEFT", 7, 0)
    frame.guildStatsSearch.hint:SetText(iRC:Text("GUILD_STATS_SEARCH_HINT"))
    frame.guildDirectorySortButtons = {}
    for index, sort in ipairs({ { "PVE", "GUILD_DIRECTORY_SORT_PVE" },
        { "PVP", "GUILD_DIRECTORY_SORT_PVP" },
        { "MEMBERS", "GUILD_DIRECTORY_SORT_MEMBERS" }, { "NAME", "GUILD_DIRECTORY_SORT_NAME" } }) do
        local key, label = sort[1], iRC:Text(sort[2])
        local button = makeIRCActionButton(main, 98, 24, label, false)
        button:SetPoint("TOPLEFT", main, "TOPLEFT", 285 + (index - 1) * 103, -117)
        button.sortKey = key
        button:SetScript("OnClick", function()
            frame.guildDirectorySort = key
            UI.preservedRaceScroll = 0
            UI:Refresh()
        end)
        button:SetScript("OnEnter", function(self)
            if not GameTooltip then return end
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(iRC:Text("GUILD_DIRECTORY_SORT_TIP", label:lower()))
            GameTooltip:Show()
        end)
        button:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
        button:Hide()
        frame.guildDirectorySortButtons[index] = button
    end
    frame.guildStatsSearch.hint:SetTextColor(0.55, 0.55, 0.55)
    iRC:StyleSearchBox(frame.guildStatsSearch, frame.guildStatsSearch.hint)
    frame.guildStatsSearch:Hide()

    frame.guildLogSearch = CreateFrame("EditBox", nil, main, "InputBoxTemplate")
    frame.guildLogSearch:SetSize(300, 22)
    frame.guildLogSearch:SetPoint("TOPLEFT", main, "TOPLEFT", 20, -50)
    frame.guildLogSearch:SetAutoFocus(false)
    frame.guildLogSearch:SetMaxLetters(80)
    frame.guildLogSearch:SetTextInsets(5, 5, 0, 0)
    frame.guildLogSearch:SetFontObject(GameFontHighlight)
    frame.guildLogSearch:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    frame.guildLogSearch:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    frame.guildLogSearch:SetScript("OnTextChanged", function(self)
        self.hint:SetShown(self:GetText() == "")
        if self.updateSuggestions then self.updateSuggestions() end
        if frame.scroll then frame.scroll:SetVerticalScroll(0) end
        UI:Refresh()
    end)
    frame.guildLogSearch.hint = frame.guildLogSearch:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    frame.guildLogSearch.hint:SetPoint("LEFT", 7, 0)
    frame.guildLogSearch.hint:SetText(iRC:Text("GUILD_LOG_SEARCH_HINT"))
    frame.guildLogSearch.hint:SetTextColor(0.55, 0.55, 0.55)
    frame.guildLogSearch.suggestions = CreateFrame("Frame", nil, frame.guildLogSearch, "BackdropTemplate")
    frame.guildLogSearch.suggestions:SetSize(300, 128)
    frame.guildLogSearch.suggestions:SetPoint("TOPLEFT", frame.guildLogSearch, "BOTTOMLEFT", 0, -2)
    frame.guildLogSearch.suggestions:SetFrameStrata("FULLSCREEN_DIALOG")
    frame.guildLogSearch.suggestions:SetFrameLevel(main:GetFrameLevel() + 50)
    frame.guildLogSearch.suggestions:SetBackdrop({
        bgFile = "Interface\\BUTTONS\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 10,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    frame.guildLogSearch.suggestions:SetBackdropColor(0.03, 0.03, 0.03, 0.98)
    frame.guildLogSearch.suggestions:SetBackdropBorderColor(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.85)
    frame.guildLogSearch.buttons = {}
    local function updateGuildLogSuggestions()
        local search = frame.guildLogSearch
        local query = search:GetText():match("^%s*(.-)%s*$"):lower()
        local entries, seen = {}, {}
        local function add(label, priority, formatEvent)
            label = tostring(label or "")
            if formatEvent then
                label = label:gsub("_", " "):gsub("(%a)([%w']*)", function(first, rest)
                    return first:upper() .. rest:lower()
                end)
            end
            local key = label:lower()
            if label ~= "" and not seen[key] and key:find(query, 1, true) then
                seen[key] = true
                entries[#entries + 1] = { label = label, lower = key, priority = priority }
            end
        end
        if query ~= "" then
            for _, record in ipairs(iRC.Identity and iRC.Identity:GetGuildLog() or {}) do
                add(record.name, 1)
                add(record.eventType, 2, true)
            end
            table.sort(entries, function(a, b)
                local aStarts, bStarts = a.lower:find(query, 1, true) == 1, b.lower:find(query, 1, true) == 1
                if aStarts ~= bStarts then return aStarts end
                if a.priority ~= b.priority then return a.priority < b.priority end
                return a.lower < b.lower
            end)
        end
        for index, button in ipairs(search.buttons) do
            button.value = entries[index] and entries[index].label or nil
            button:SetShown(button.value ~= nil)
            if button.value then button.text:SetText(button.value) end
        end
        search.suggestions:SetHeight(12 + math.min(5, #entries) * 23)
        search.suggestions:SetShown(query ~= "" and entries[1] ~= nil and search:HasFocus())
    end
    frame.guildLogSearch.updateSuggestions = updateGuildLogSuggestions
    for index = 1, 5 do
        local button = CreateFrame("Button", nil, frame.guildLogSearch.suggestions)
        button:SetSize(282, 23)
        button:SetPoint("TOPLEFT", frame.guildLogSearch.suggestions, "TOPLEFT", 7, -6 - (index - 1) * 23)
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        button.text:SetPoint("LEFT", button, "LEFT", 7, 0)
        button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
        button.highlight:SetAllPoints()
        button.highlight:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.18)
        button:SetScript("OnClick", function(self)
            if not self.value then return end
            frame.guildLogSearch:SetText(self.value)
            frame.guildLogSearch:ClearFocus()
            frame.guildLogSearch.suggestions:Hide()
        end)
        frame.guildLogSearch.buttons[index] = button
    end
    frame.guildLogSearch:SetScript("OnEditFocusGained", updateGuildLogSuggestions)
    frame.guildLogSearch:SetScript("OnEditFocusLost", function(self)
        C_Timer.After(0, function()
            if not self:HasFocus() and not iRC:IsMouseOverFrame(self.suggestions) then self.suggestions:Hide() end
        end)
    end)
    frame.guildLogSearch:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
        self.suggestions:Hide()
    end)
    frame.guildLogSearch:SetScript("OnEnterPressed", function(self)
        local first = self.buttons[1]
        if first.value and self.suggestions:IsShown() then first:Click() else self:ClearFocus() end
    end)
    iRC:StyleSearchBox(frame.guildLogSearch, frame.guildLogSearch.hint)
    frame.guildLogSearch:Hide()
    frame.guildLogSearch.suggestions:Hide()

    frame.memberManagementView = frame.memberManagementView or "INACTIVE"
    frame.memberManagementTabs = {}
    for index, option in ipairs({
        { key = "INACTIVE", label = "Inactive" },
        { key = "RANK", label = "Rank" },
        { key = "KICK", label = "Kick Specific" },
        { key = "NOTES", label = "Member Notes" },
    }) do
        local button = CreateFrame("Button", nil, main, "BackdropTemplate")
        button:SetSize((option.key == "KICK" or option.key == "NOTES") and 132 or 110, 26)
        button:SetPoint("TOPLEFT", main, "TOPLEFT", 18 + (index - 1) * 118, -47)
        createBackdrop(button, { 0.055, 0.045, 0.035, 0.96 }, { 0.28, 0.23, 0.16, 0.9 })
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        button.text:SetPoint("CENTER")
        button.text:SetText(option.label)
        button.viewKey = option.key
        button:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        button:SetScript("OnClick", function(self)
            frame.memberManagementView = self.viewKey
            if frame.rankMemberMenu then frame.rankMemberMenu:Hide() end
            if frame.scroll then frame.scroll:SetVerticalScroll(0) end
            UI:Refresh()
        end)
        button:Hide()
        frame.memberManagementTabs[index] = button
    end
    function frame:EnsureMemberManagementView()
        local canRemove = iRC:IsTestAdminGuildMaster() or iRC:HasGuildPermission("memberRemoval")
        local canRank = iRC:IsTestAdminGuildMaster() or iRC:HasGuildPermission("rankManagement")
        local canNotes = iRC.MemberNotes and iRC.MemberNotes:CanView()
        if self.memberManagementView == "NOTES" and not canNotes then self.memberManagementView = canRemove and "INACTIVE" or "RANK" end
        if self.memberManagementView == "RANK" and not canRank then
            self.memberManagementView = canRemove and "INACTIVE" or "RANK"
        elseif (self.memberManagementView == "INACTIVE" or self.memberManagementView == "KICK") and not canRemove then
            self.memberManagementView = canRank and "RANK" or "INACTIVE"
        end
        if not canRemove and not canRank and canNotes then self.memberManagementView = "NOTES" end
        return canRemove, canRank, canNotes
    end

    frame.memberKickSearch = CreateFrame("EditBox", nil, main, "InputBoxTemplate")
    frame.memberKickSearch:SetSize(360, 24)
    frame.memberKickSearch:SetPoint("TOPLEFT", main, "TOPLEFT", 18, -84)
    frame.memberKickSearch:SetAutoFocus(false)
    frame.memberKickSearch:SetMaxLetters(80)
    frame.memberKickSearch:SetTextInsets(6, 6, 0, 0)
    frame.memberKickSearch:SetFontObject(GameFontHighlight)
    frame.memberKickSearch.hint = frame.memberKickSearch:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    frame.memberKickSearch.hint:SetPoint("LEFT", 7, 0)
    frame.memberKickSearch.hint:SetText("Search guild members")
    frame.memberKickSearch.hint:SetTextColor(0.55, 0.55, 0.55)
    frame.memberKickSearch:SetScript("OnTextChanged", function(self)
        self.hint:SetShown(self:GetText() == "")
        if frame.category == "Member Management" and (frame.memberManagementView == "KICK" or frame.memberManagementView == "NOTES") then
            if frame.scroll then frame.scroll:SetVerticalScroll(0) end
            UI:Refresh()
        end
    end)
    frame.memberKickSearch:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    frame.memberKickSearch:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    iRC:StyleSearchBox(frame.memberKickSearch, frame.memberKickSearch.hint)
    if iRC.MemberNotes and iRC.MemberNotes.UI then
        iRC.MemberNotes.UI:AttachSearchSuggestions(frame.memberKickSearch, main, function()
            return frame.category == "Member Management" and frame.memberManagementView == "NOTES"
        end)
    end
    frame.memberKickSearch:Hide()

    frame.inactiveThreshold = CreateFrame("Frame", nil, main)
    frame.inactiveThreshold:SetSize(620, 62)
    frame.inactiveThreshold:SetPoint("TOPLEFT", main, "TOPLEFT", 20, -82)
    frame.inactiveThreshold.label = frame.inactiveThreshold:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.inactiveThreshold.label:SetPoint("TOPLEFT", frame.inactiveThreshold, "TOPLEFT", 0, -3)
    frame.inactiveThreshold.label:SetText(iRC:Text("INACTIVE_MEMBERS_THRESHOLD"))
    frame.inactiveThreshold.input = CreateFrame("EditBox", nil, frame.inactiveThreshold, "InputBoxTemplate")
    frame.inactiveThreshold.input:SetSize(58, 22)
    frame.inactiveThreshold.input:SetPoint("LEFT", frame.inactiveThreshold.label, "RIGHT", 10, 0)
    frame.inactiveThreshold.input:SetAutoFocus(false)
    frame.inactiveThreshold.input:SetNumeric(true)
    frame.inactiveThreshold.input:SetMaxLetters(4)
    frame.inactiveThreshold.input:SetTextInsets(5, 5, 0, 0)
    frame.inactiveThreshold.days = frame.inactiveThreshold:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.inactiveThreshold.days:SetPoint("LEFT", frame.inactiveThreshold.input, "RIGHT", 8, 0)
    frame.inactiveThreshold.days:SetText(iRC:Text("INACTIVE_MEMBERS_DAYS"))
    frame.inactiveThreshold.apply = makeIRCActionButton(frame.inactiveThreshold, 82, 25,
        iRC:Text("INACTIVE_MEMBERS_APPLY"), false)
    frame.inactiveThreshold.apply:SetPoint("LEFT", frame.inactiveThreshold.days, "RIGHT", 12, 0)
    local function applyInactiveThreshold()
        local days = math.max(0, math.min(9999,
            math.floor(tonumber(frame.inactiveThreshold.input:GetText()) or frame.inactiveMemberDays or 30)))
        frame.inactiveMemberDays = days
        frame.inactiveThreshold.input:SetText(tostring(days))
        frame.inactiveThreshold.input:ClearFocus()
        if frame.scroll then frame.scroll:SetVerticalScroll(0) end
        iRC:RefreshGuildRoster()
        UI:Refresh()
    end
    frame.inactiveThreshold.apply:SetScript("OnClick", applyInactiveThreshold)
    frame.inactiveThreshold.input:SetScript("OnEnterPressed", applyInactiveThreshold)
    frame.inactiveThreshold.input:SetScript("OnEscapePressed", function(self)
        self:SetText(tostring(frame.inactiveMemberDays or 30))
        self:ClearFocus()
    end)
    frame.inactiveThreshold.excludeLabel = frame.inactiveThreshold:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.inactiveThreshold.excludeLabel:SetPoint("TOPLEFT", frame.inactiveThreshold, "TOPLEFT", 0, -38)
    frame.inactiveThreshold.excludeLabel:SetText("Exclude ranks above this")
    frame.inactiveThreshold.excludeRank = CreateFrame("Button", nil,
        frame.inactiveThreshold, "BackdropTemplate")
    local excludeRankDropdown = frame.inactiveThreshold.excludeRank
    excludeRankDropdown:SetSize(300, 25)
    excludeRankDropdown:SetPoint("LEFT", frame.inactiveThreshold.excludeLabel, "RIGHT", 14, -1)
    createBackdrop(excludeRankDropdown, { 0.055, 0.045, 0.032, 0.98 }, { 0.46, 0.35, 0.18, 1 })
    excludeRankDropdown.text = excludeRankDropdown:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    excludeRankDropdown.text:SetPoint("LEFT", 10, 0)
    excludeRankDropdown.text:SetPoint("RIGHT", -30, 0)
    excludeRankDropdown.text:SetJustifyH("LEFT")
    excludeRankDropdown.arrow = excludeRankDropdown:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    excludeRankDropdown.arrow:SetPoint("RIGHT", -10, 0)
    excludeRankDropdown.arrow:SetText("v")
    excludeRankDropdown:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    excludeRankDropdown.menu = CreateFrame("Frame", nil, excludeRankDropdown, "BackdropTemplate")
    excludeRankDropdown.menu:SetPoint("TOPLEFT", excludeRankDropdown, "BOTTOMLEFT", 0, -2)
    excludeRankDropdown.menu:SetPoint("TOPRIGHT", excludeRankDropdown, "BOTTOMRIGHT", 0, -2)
    excludeRankDropdown.menu:SetHeight(12)
    excludeRankDropdown.menu:SetFrameStrata("FULLSCREEN_DIALOG")
    excludeRankDropdown.menu:SetFrameLevel(frame:GetFrameLevel() + 45)
    excludeRankDropdown.menu:SetClampedToScreen(true)
    excludeRankDropdown.menu:SetToplevel(true)
    excludeRankDropdown.menu:EnableMouse(true)
    excludeRankDropdown.menu:EnableMouseWheel(true)
    excludeRankDropdown.menu:SetScript("OnMouseDown", function() end)
    excludeRankDropdown.menu:SetScript("OnMouseWheel", function() end)
    createBackdrop(excludeRankDropdown.menu, { 0.025, 0.022, 0.018, 0.995 }, { 0.72, 0.45, 0.16, 1 })
    excludeRankDropdown.menu.buttons = {}
    excludeRankDropdown.menu:Hide()

    function excludeRankDropdown:Refresh()
        local options = { { value = -1, label = "Do not exclude ranks" } }
        for _, rank in ipairs(iRC:GetGuildRankOptions()) do
            options[#options + 1] = {
                value = rank.index,
                label = tostring(rank.name or ("Rank " .. rank.index)) .. " (Rank " .. rank.index .. ") and above",
            }
        end
        local selected = type(frame.inactiveExcludedRank) == "number" and frame.inactiveExcludedRank or -1
        self.menu:SetHeight(math.max(12, #options * 28 + 8))
        for index, option in ipairs(options) do
            local button = self.menu.buttons[index]
            if not button then
                button = CreateFrame("Button", nil, self.menu, "BackdropTemplate")
                button:SetHeight(25)
                button:SetPoint("TOPLEFT", self.menu, "TOPLEFT", 5, -5 - (index - 1) * 28)
                button:SetPoint("TOPRIGHT", self.menu, "TOPRIGHT", -5, -5 - (index - 1) * 28)
                createBackdrop(button, { 0.06, 0.05, 0.038, 0.98 }, { 0.28, 0.23, 0.16, 0.9 })
                button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                button.text:SetPoint("LEFT", 9, 0)
                button.text:SetPoint("RIGHT", -9, 0)
                button.text:SetJustifyH("LEFT")
                button:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
                self.menu.buttons[index] = button
            end
            button.value = option.value
            button.label = option.label
            button.text:SetText(option.label)
            local isSelected = selected == option.value
            button:SetBackdropColor(isSelected and 0.19 or 0.06, isSelected and 0.11 or 0.05,
                isSelected and 0.035 or 0.038, 0.98)
            button:SetBackdropBorderColor(isSelected and COLORS.gold[1] or 0.28,
                isSelected and COLORS.gold[2] or 0.23, isSelected and COLORS.gold[3] or 0.16, 1)
            button:SetScript("OnClick", function(self)
                frame.inactiveExcludedRank = self.value >= 0 and self.value or nil
                excludeRankDropdown.menu:Hide()
                frame:RefreshInactiveRankExclude()
                if frame.scroll then frame.scroll:SetVerticalScroll(0) end
                UI:Refresh()
            end)
            button:Show()
            if isSelected then excludeRankDropdown.text:SetText(option.label) end
        end
        for index = #options + 1, #self.menu.buttons do self.menu.buttons[index]:Hide() end
    end
    function frame:RefreshInactiveRankExclude()
        excludeRankDropdown:Refresh()
    end
    excludeRankDropdown:SetScript("OnClick", function(self)
        self.menu:SetShown(not self.menu:IsShown())
        if self.menu:IsShown() then self.menu:Raise() end
    end)
    frame:RefreshInactiveRankExclude()
    frame.inactiveThreshold.excludeAlts = makeIRCActionButton(frame.inactiveThreshold, 135, 25,
        "Exclude alts: OFF", false)
    frame.inactiveThreshold.excludeAlts:SetPoint("LEFT", excludeRankDropdown, "RIGHT", 10, 0)
    function frame:RefreshInactiveAltExclude()
        local enabled = frame.inactiveExcludeAlts == true
        frame.inactiveThreshold.excludeAlts:SetText(enabled and "Exclude alts: ON" or "Exclude alts: OFF")
        frame.inactiveThreshold.excludeAlts:SetBackdropColor(enabled and 0.18 or 0.055,
            enabled and 0.09 or 0.045, enabled and 0.025 or 0.035, 0.98)
        frame.inactiveThreshold.excludeAlts:SetBackdropBorderColor(enabled and COLORS.gold[1] or 0.28,
            enabled and COLORS.gold[2] or 0.23, enabled and COLORS.gold[3] or 0.16, enabled and 1 or 0.9)
    end
    frame.inactiveThreshold.excludeAlts:SetScript("OnClick", function()
        frame.inactiveExcludeAlts = frame.inactiveExcludeAlts ~= true
        frame:RefreshInactiveAltExclude()
        if frame.scroll then frame.scroll:SetVerticalScroll(0) end
        UI:Refresh()
    end)
    frame:RefreshInactiveAltExclude()
    frame.inactiveThreshold:Hide()
    frame.inactiveRemoveAll = makeIRCActionButton(main, 190, 25,
        iRC:Text("INACTIVE_MEMBERS_REMOVE_ALL", 0), true)
    frame.inactiveRemoveAll:SetPoint("TOPRIGHT", main, "TOPRIGHT", -18, -83)
    frame.inactiveRemoveAll:SetScript("OnClick", function()
        local threshold = math.max(0, math.min(9999,
            math.floor(tonumber(frame.inactiveMemberDays) or 30)))
        local excludedRank = frame.inactiveExcludedRank
        local excludeAlts = frame.inactiveExcludeAlts == true
        local eligible = getEligibleInactiveMembers(threshold, false, excludedRank, excludeAlts)
        local testPreview = false
        if #eligible == 0 and iRC:IsTestAdminGuildMaster() then
            eligible = getEligibleInactiveMembers(threshold, true, excludedRank, excludeAlts)
            testPreview = true
        end
        if #eligible == 0 and not testPreview then
            iRC:Print(iRC.Colors.Yellow .. iRC:Text("INACTIVE_MEMBERS_REMOVE_ALL_NONE") .. iRC.Colors.Reset)
            return
        end
        local confirm = frame.removeMemberConfirm
        confirm.removeAll = true
        confirm.linkedRemoval = nil
        confirm.rankAction = nil
        confirm.sourceRank = nil
        confirm.targetName = nil
        confirm.threshold = threshold
        confirm.excludedRank = excludedRank
        confirm.excludeAlts = excludeAlts
        confirm.testPreview = testPreview
        confirm:SetBulkLayout(false)
        confirm.bulkList:Show()
        confirm.title:SetText(iRC:Text("INACTIVE_MEMBERS_REMOVE_ALL_TITLE"))
        local body = iRC:Text("INACTIVE_MEMBERS_REMOVE_ALL_BODY", #eligible, threshold)
        if testPreview then body = body .. "\n\n" .. iRC:Text("INACTIVE_MEMBERS_REMOVE_ALL_TEST_PREVIEW") end
        confirm.body:SetText(body)
        confirm.setBulkCandidates(eligible)
        confirm:Show()
        confirm:Raise()
    end)
    frame.inactiveRemoveAll:Hide()

    frame.rankManagementControls = CreateFrame("Frame", nil, main)
    frame.rankManagementControls:SetPoint("TOPLEFT", main, "TOPLEFT", 18, -82)
    frame.rankManagementControls:SetPoint("TOPRIGHT", main, "TOPRIGHT", -18, -82)
    frame.rankManagementControls:SetHeight(32)
    frame.rankManagementControls.label = frame.rankManagementControls:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.rankManagementControls.label:SetPoint("LEFT", 0, 0)
    frame.rankManagementControls.label:SetText("Current rank")
    frame.rankManagementControls.dropdown = CreateFrame("Button", nil,
        frame.rankManagementControls, "BackdropTemplate")
    local rankDropdown = frame.rankManagementControls.dropdown
    rankDropdown:SetHeight(27)
    rankDropdown:SetPoint("LEFT", frame.rankManagementControls.label, "RIGHT", 10, 0)
    createBackdrop(rankDropdown, { 0.055, 0.045, 0.032, 0.98 }, { 0.46, 0.35, 0.18, 1 })
    rankDropdown.text = rankDropdown:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    rankDropdown.text:SetPoint("LEFT", 10, 0)
    rankDropdown.text:SetPoint("RIGHT", -30, 0)
    rankDropdown.text:SetJustifyH("LEFT")
    rankDropdown.arrow = rankDropdown:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    rankDropdown.arrow:SetPoint("RIGHT", -10, 0)
    rankDropdown.arrow:SetText("v")
    rankDropdown:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    rankDropdown.menu = CreateFrame("Frame", nil, rankDropdown, "BackdropTemplate")
    rankDropdown.menu:SetPoint("TOPLEFT", rankDropdown, "BOTTOMLEFT", 0, -2)
    rankDropdown.menu:SetPoint("TOPRIGHT", rankDropdown, "BOTTOMRIGHT", 0, -2)
    rankDropdown.menu:SetHeight(12)
    rankDropdown.menu:SetFrameStrata("FULLSCREEN_DIALOG")
    rankDropdown.menu:SetFrameLevel(frame:GetFrameLevel() + 45)
    rankDropdown.menu:SetClampedToScreen(true)
    rankDropdown.menu:SetToplevel(true)
    rankDropdown.menu:EnableMouse(true)
    rankDropdown.menu:EnableMouseWheel(true)
    rankDropdown.menu:SetScript("OnMouseDown", function() end)
    rankDropdown.menu:SetScript("OnMouseWheel", function() end)
    createBackdrop(rankDropdown.menu, { 0.025, 0.022, 0.018, 0.995 }, { 0.72, 0.45, 0.16, 1 })
    rankDropdown.menu.buttons = {}
    rankDropdown.menu:Hide()

    function rankDropdown:SetDisplay(text)
        self.text:SetText(text or "Choose a current rank")
    end

    function rankDropdown:Refresh(rankOptions, rankCounts)
        rankOptions, rankCounts = rankOptions or {}, rankCounts or {}
        self.menu:SetHeight(math.max(12, #rankOptions * 28 + 8))
        for index, rank in ipairs(rankOptions) do
            local button = self.menu.buttons[index]
            if not button then
                button = CreateFrame("Button", nil, self.menu, "BackdropTemplate")
                button:SetHeight(25)
                button:SetPoint("TOPLEFT", self.menu, "TOPLEFT", 5, -5 - (index - 1) * 28)
                button:SetPoint("TOPRIGHT", self.menu, "TOPRIGHT", -5, -5 - (index - 1) * 28)
                createBackdrop(button, { 0.06, 0.05, 0.038, 0.98 }, { 0.28, 0.23, 0.16, 0.9 })
                button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                button.text:SetPoint("LEFT", 9, 0)
                button.text:SetPoint("RIGHT", -9, 0)
                button.text:SetJustifyH("LEFT")
                button:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
                self.menu.buttons[index] = button
            end
            local rankIndex, rankName = rank.index, rank.name
            local count = tonumber(rankCounts[rankIndex]) or 0
            local rankLabel = rankName .. " (Rank " .. rankIndex .. ") - " .. count
                .. (count == 1 and " member" or " members")
            button.rankIndex = rankIndex
            button.rankLabel = rankLabel
            button.text:SetText(rankLabel)
            local selected = frame.rankManagementRank == rankIndex
            button:SetBackdropColor(selected and 0.19 or 0.06, selected and 0.11 or 0.05,
                selected and 0.035 or 0.038, 0.98)
            button:SetBackdropBorderColor(selected and COLORS.gold[1] or 0.28,
                selected and COLORS.gold[2] or 0.23, selected and COLORS.gold[3] or 0.16, 1)
            button:SetScript("OnClick", function(self)
                frame.rankManagementRank = self.rankIndex
                rankDropdown:SetDisplay(self.rankLabel)
                rankDropdown.menu:Hide()
                if frame.scroll then frame.scroll:SetVerticalScroll(0) end
                UI:Refresh()
            end)
            button:Show()
        end
        for index = #rankOptions + 1, #self.menu.buttons do self.menu.buttons[index]:Hide() end
    end

    rankDropdown:SetDisplay()
    rankDropdown:SetScript("OnClick", function(self)
        self.menu:SetShown(not self.menu:IsShown())
        if self.menu:IsShown() then self.menu:Raise() end
    end)
    frame.rankManagementControls.demote = makeIRCActionButton(frame.rankManagementControls, 145, 27,
        "Demote selected...", true)
    frame.rankManagementControls.demote:SetPoint("RIGHT", frame.rankManagementControls, "RIGHT", 0, 0)
    frame.rankManagementControls.promote = makeIRCActionButton(frame.rankManagementControls, 145, 27,
        "Promote selected...", false)
    frame.rankManagementControls.promote:SetPoint("RIGHT", frame.rankManagementControls.demote, "LEFT", -8, 0)
    rankDropdown:SetPoint("RIGHT", frame.rankManagementControls.promote, "LEFT", -12, 0)

    local function openRankManagementConfirm(action, onlyName)
        local rankIndex = frame.rankManagementRank
        if type(rankIndex) ~= "number" then
            iRC:Print(iRC.Colors.Yellow .. "Choose the current guild rank to manage first." .. iRC.Colors.Reset)
            return
        end
        local onlyKey = onlyName and iRC:NormalizeName(onlyName)
        local function findCandidates(testPreview)
            local result = getRankActionMembers(rankIndex, action, testPreview)
            if not onlyKey then return result end
            local filtered = {}
            for _, member in ipairs(result) do
                if iRC:NormalizeName(member.name) == onlyKey then filtered[1] = member break end
            end
            return filtered
        end
        local testPreview = iRC:IsTestAdminGuildMaster() and not iRC:HasGuildPermission("rankManagement")
        local candidates = findCandidates(testPreview)
        if #candidates == 0 and iRC:IsTestAdminGuildMaster() and not testPreview then
            testPreview = true
            candidates = findCandidates(true)
        end
        if #candidates == 0 then
            iRC:Print(iRC.Colors.Yellow .. (onlyName and "That member is no longer eligible for this action."
                or "No members at that rank are eligible for this action.") .. iRC.Colors.Reset)
            return
        end
        local verb = action == "PROMOTE" and "Promote" or "Demote"
        local decorated = {}
        for index, member in ipairs(candidates) do
            decorated[index] = {
                name = member.name, rankName = member.rankName, rankIndex = member.rankIndex,
                detail = tostring(member.rankName or ("Rank " .. rankIndex)) .. " · Level "
                    .. tostring(member.level or "?") .. " " .. tostring(member.className or ""),
            }
        end
        local confirm = frame.removeMemberConfirm
        confirm.removeAll = true
        confirm.linkedRemoval = nil
        confirm.rankAction = action
        confirm.sourceRank = rankIndex
        confirm.targetName = nil
        confirm.testPreview = testPreview
        confirm:SetBulkLayout(true)
        confirm:SetRankTargets(rankIndex, action, testPreview)
        confirm.bulkList:Show()
        confirm.title:SetText(onlyName and (verb .. " " .. iRC:FormatPlayerName(candidates[1].name) .. "?")
            or (verb .. " selected guild members?"))
        local body
        local actionWord = action == "PROMOTE" and "promotes" or "demotes"
        body = onlyName and ("Choose a target rank. Each secure click " .. actionWord
                .. " this member by one rank until the target is reached.")
            or ("Choose a target rank. Each secure click " .. actionWord
                .. " the confirmed members by one rank until the target is reached.")
        if testPreview then body = body .. "\n\nTest-admin preview: no guild ranks will be changed." end
        confirm.body:SetText(body)
        confirm.setBulkCandidates(decorated)
        confirm:Show()
        confirm:Raise()
    end
    frame.rankManagementControls.promote:SetScript("OnClick", function() openRankManagementConfirm("PROMOTE") end)
    frame.rankManagementControls.demote:SetScript("OnClick", function() openRankManagementConfirm("DEMOTE") end)
    frame.rankManagementControls:Hide()

    local rankMemberMenu = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    rankMemberMenu:SetSize(330, 166)
    rankMemberMenu:SetFrameStrata("DIALOG")
    rankMemberMenu:SetFrameLevel(frame:GetFrameLevel() + 35)
    rankMemberMenu:SetClampedToScreen(true)
    rankMemberMenu:SetMovable(true)
    rankMemberMenu:EnableMouse(true)
    rankMemberMenu:RegisterForDrag("LeftButton")
    rankMemberMenu:SetScript("OnDragStart", rankMemberMenu.StartMoving)
    rankMemberMenu:SetScript("OnDragStop", rankMemberMenu.StopMovingOrSizing)
    createBackdrop(rankMemberMenu, { 0.035, 0.028, 0.02, 0.99 },
        { COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 1 })
    rankMemberMenu.title = rankMemberMenu:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    rankMemberMenu.title:SetPoint("TOPLEFT", 14, -12)
    rankMemberMenu.title:SetPoint("TOPRIGHT", -34, -12)
    rankMemberMenu.title:SetJustifyH("LEFT")
    rankMemberMenu.detail = rankMemberMenu:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    rankMemberMenu.detail:SetPoint("TOPLEFT", rankMemberMenu.title, "BOTTOMLEFT", 0, -9)
    rankMemberMenu.detail:SetPoint("TOPRIGHT", rankMemberMenu, "TOPRIGHT", -16, -36)
    rankMemberMenu.detail:SetJustifyH("LEFT")
    rankMemberMenu.detail:SetTextColor(0.72, 0.72, 0.72)
    local rankMenuClose = CreateFrame("Button", nil, rankMemberMenu, "UIPanelCloseButton")
    rankMenuClose:SetPoint("TOPRIGHT", 4, 4)
    rankMemberMenu.promote = makeIRCActionButton(rankMemberMenu, 132, 29, "Promote", false)
    rankMemberMenu.promote:SetPoint("BOTTOMLEFT", rankMemberMenu, "BOTTOMLEFT", 14, 14)
    rankMemberMenu.demote = makeIRCActionButton(rankMemberMenu, 132, 29, "Demote", true)
    rankMemberMenu.demote:SetPoint("BOTTOMRIGHT", rankMemberMenu, "BOTTOMRIGHT", -14, 14)
    rankMemberMenu.promote:SetScript("OnClick", function()
        local name = rankMemberMenu.memberName
        rankMemberMenu:Hide()
        if name then openRankManagementConfirm("PROMOTE", name) end
    end)
    rankMemberMenu.demote:SetScript("OnClick", function()
        local name = rankMemberMenu.memberName
        rankMemberMenu:Hide()
        if name then openRankManagementConfirm("DEMOTE", name) end
    end)
    function rankMemberMenu:Open(member, owner, canPromote, canDemote, promotePreview, demotePreview)
        self.memberName = member and member.name
        self.title:SetText(iRC:FormatPlayerName(self.memberName or ""))
        local identityLabel = iRC.Identity and iRC.Identity:GetIdentityLabel(self.memberName)
        self.detail:SetText(infoLine("Current rank", member and member.rankName or "Unknown") .. "\n"
            .. infoLine("Character", "Level " .. tostring(member and member.level or "?") .. " "
                .. tostring(member and (member.className or member.class) or "Unknown")) .. "\n"
            .. infoLine("Identity", identityLabel or "Unlinked"))
        self.promote:SetText(promotePreview and "Preview promote" or "Promote")
        self.demote:SetText(demotePreview and "Preview demote" or "Demote")
        self.promote:SetEnabled(canPromote == true)
        self.promote:SetAlpha(canPromote and 1 or 0.42)
        self.demote:SetEnabled(canDemote == true)
        self.demote:SetAlpha(canDemote and 1 or 0.42)
        self:ClearAllPoints()
        self:SetPoint("TOP", frame.main, "TOP", 0, -72)
        self:Show()
        self:Raise()
    end
    rankMemberMenu:Hide()
    frame.rankMemberMenu = rankMemberMenu
    frame:RegisterModalPopup(rankMemberMenu)

    local scroll = CreateFrame("ScrollFrame", nil, main, "UIPanelScrollFrameTemplate")
    iRC:StyleScrollFrame(scroll)
    scroll:SetPoint("TOPLEFT", main, "TOPLEFT", 15, -78)
    scroll:SetPoint("BOTTOMRIGHT", main, "BOTTOMRIGHT", -31, 14)
    frame.scroll = scroll
    local content = CreateFrame("Frame", nil, scroll)
    content:SetWidth(675)
    content:SetHeight(1)
    scroll:SetScrollChild(content)
    scroll:HookScript("OnVerticalScroll", function()
        if frame.category == "Guild Members" then
            UI:RenderMemberRows()
        elseif frame.category == "Progress" then
            UI:RenderProgressRows()
        elseif frame.category == "Member Management" then
            UI:RenderMemberManagementRows()
        elseif frame.category == "Guild Log" and UI.RenderGuildLogRows then
            UI:RenderGuildLogRows()
        end
    end)
    frame.scrollContent = content
    local professionReport = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    professionReport:SetSize(550, 540)
    professionReport:SetPoint("CENTER", frame, "CENTER", 0, 0)
    professionReport:SetFrameLevel(frame:GetFrameLevel() + 20)
    professionReport:SetClampedToScreen(true)
    professionReport:SetMovable(true)
    professionReport:EnableMouse(true)
    professionReport:RegisterForDrag("LeftButton")
    professionReport:SetScript("OnDragStart", professionReport.StartMoving)
    professionReport:SetScript("OnDragStop", professionReport.StopMovingOrSizing)
    createBackdrop(professionReport, { 0.025, 0.022, 0.018, 1 }, { 0.75, 0.48, 0.13, 1 })
    professionReport.title = professionReport:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    professionReport.title:SetPoint("TOPLEFT", 16, -15)
    professionReport.subtitle = professionReport:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    professionReport.subtitle:SetPoint("TOPLEFT", professionReport.title, "BOTTOMLEFT", 0, -6)
    professionReport.subtitle:SetPoint("TOPRIGHT", professionReport, "TOPRIGHT", -42, -36)
    professionReport.subtitle:SetJustifyH("LEFT")
    professionReport.subtitle:SetTextColor(0.72, 0.72, 0.72)
    professionReport.divider = professionReport:CreateTexture(nil, "ARTWORK")
    professionReport.divider:SetPoint("TOPLEFT", professionReport, "TOPLEFT", 16, -62)
    professionReport.divider:SetPoint("TOPRIGHT", professionReport, "TOPRIGHT", -16, -62)
    professionReport.divider:SetHeight(1)
    professionReport.divider:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.5)
    local reportClose = CreateFrame("Button", nil, professionReport, "UIPanelCloseButton")
    reportClose:SetPoint("TOPRIGHT", 2, 2)
    reportClose:SetScript("OnClick", function() professionReport:Hide() end)
    local reportScroll = CreateFrame("ScrollFrame", nil, professionReport, "UIPanelScrollFrameTemplate")
    iRC:StyleScrollFrame(reportScroll)
    reportScroll:SetPoint("TOPLEFT", 17, -76)
    reportScroll:SetPoint("BOTTOMRIGHT", -31, 17)
    local reportContent = CreateFrame("Frame", nil, reportScroll)
    reportContent:SetWidth(480)
    reportContent:SetHeight(1)
    reportScroll:SetScrollChild(reportContent)
    professionReport.text = reportContent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    professionReport.text:SetPoint("TOPLEFT", 0, 0)
    professionReport.text:SetWidth(480)
    professionReport.text:SetJustifyH("LEFT")
    professionReport.text:SetJustifyV("TOP")
    professionReport.content = reportContent
    professionReport.scroll = reportScroll
    professionReport:Hide()
    frame.professionReport = professionReport
    frame:RegisterModalPopup(professionReport)

    local exportReport = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    -- Assign this immediately so asynchronous refreshes during frame creation
    -- can safely find and hide the popup before all of its controls exist.
    frame.memberExportReport = exportReport
    exportReport:SetSize(700, 520)
    exportReport:SetPoint("CENTER", frame, "CENTER", 0, 0)
    exportReport:SetClampedToScreen(true)
    exportReport:SetMovable(true)
    exportReport:EnableMouse(true)
    exportReport:RegisterForDrag("LeftButton")
    exportReport:SetScript("OnDragStart", exportReport.StartMoving)
    exportReport:SetScript("OnDragStop", exportReport.StopMovingOrSizing)
    createBackdrop(exportReport, { 0.025, 0.022, 0.018, 1 }, { 0.75, 0.48, 0.13, 1 })
    exportReport.title = exportReport:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    exportReport.title:SetPoint("TOPLEFT", 18, -16)
    exportReport.title:SetText("Guild Member CSV Export")
    exportReport.title:SetTextColor(unpack(COLORS.gold))
    exportReport.subtitle = exportReport:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    exportReport.subtitle:SetPoint("TOPLEFT", exportReport.title, "BOTTOMLEFT", 0, -7)
    exportReport.subtitle:SetPoint("TOPRIGHT", exportReport, "TOPRIGHT", -46, -39)
    exportReport.subtitle:SetJustifyH("LEFT")
    exportReport.subtitle:SetTextColor(0.72, 0.72, 0.72)
    local exportClose = CreateFrame("Button", nil, exportReport, "UIPanelCloseButton")
    exportClose:SetPoint("TOPRIGHT", 3, 3)
    exportClose:SetScript("OnClick", function() exportReport:Hide() end)
    local exportDivider = exportReport:CreateTexture(nil, "ARTWORK")
    exportDivider:SetPoint("TOPLEFT", exportReport, "TOPLEFT", 18, -67)
    exportDivider:SetPoint("TOPRIGHT", exportReport, "TOPRIGHT", -18, -67)
    exportDivider:SetHeight(1)
    exportDivider:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.5)

    local exportBox = CreateFrame("Frame", nil, exportReport, "BackdropTemplate")
    exportBox:SetPoint("TOPLEFT", exportReport, "TOPLEFT", 18, -80)
    exportBox:SetPoint("BOTTOMRIGHT", exportReport, "BOTTOMRIGHT", -18, 58)
    createBackdrop(exportBox, { 0.012, 0.012, 0.012, 0.98 }, { 0.34, 0.28, 0.20, 0.95 })
    local exportScroll = CreateFrame("ScrollFrame", nil, exportBox, "UIPanelScrollFrameTemplate")
    iRC:StyleScrollFrame(exportScroll)
    exportScroll:SetPoint("TOPLEFT", exportBox, "TOPLEFT", 9, -9)
    exportScroll:SetPoint("BOTTOMRIGHT", exportBox, "BOTTOMRIGHT", -28, 9)
    exportReport.output = CreateFrame("EditBox", nil, exportScroll)
    exportReport.output:SetMultiLine(true)
    exportReport.output:SetAutoFocus(false)
    -- Inherit the chat font first to preserve the client's multilingual glyph
    -- coverage. Forever clients do not all expose FontObject:GetFont(), but
    -- FontInstance:SetFontHeight() can enlarge the inherited font safely.
    local fontObjectApplied = pcall(exportReport.output.SetFontObject, exportReport.output,
        ChatFontNormal or "ChatFontNormal")
    if not fontObjectApplied then exportReport.output:SetFontObject("GameFontHighlight") end
    local fontHeightApplied = type(exportReport.output.SetFontHeight) == "function"
        and pcall(exportReport.output.SetFontHeight, exportReport.output, 16)
    if not fontHeightApplied and ChatFontNormal then
        local fontRead, fontPath, _, fontFlags = pcall(function() return ChatFontNormal:GetFont() end)
        if fontRead and type(fontPath) == "string" and fontPath ~= "" then
            pcall(exportReport.output.SetFont, exportReport.output, fontPath, 16, fontFlags)
        end
    end
    exportReport.output:SetWidth(600)
    exportReport.output:SetHeight(360)
    exportReport.output:SetTextInsets(4, 4, 4, 4)
    exportReport.output:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
        exportReport:Hide()
    end)
    exportReport.output:SetScript("OnTextChanged", function(self)
        local lineCount = 1
        for _ in tostring(self:GetText() or ""):gmatch("\n") do lineCount = lineCount + 1 end
        self:SetHeight(math.max(360, lineCount * 20 + 20))
        exportScroll:UpdateScrollChildRect()
    end)
    exportScroll:SetScrollChild(exportReport.output)

    exportReport.copy = makeIRCActionButton(exportReport, 150, 28, "Select All", false)
    exportReport.copy:SetPoint("BOTTOMRIGHT", exportReport, "BOTTOMRIGHT", -18, 17)
    exportReport.copy:SetScript("OnClick", function()
        exportReport.output:SetFocus()
        exportReport.output:HighlightText()
    end)
    exportReport.hint = exportReport:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    exportReport.hint:SetPoint("RIGHT", exportReport.copy, "LEFT", -12, 0)
    exportReport.hint:SetText("Select All, then press Ctrl+C to copy")

    local function csvField(value)
        local text = tostring(value == nil and "" or value)
        if text:find('[,"\r\n]') then text = '"' .. text:gsub('"', '""') .. '"' end
        return text
    end
    local function csvDocument(lines)
        -- A UTF-8 BOM makes Excel and similar programs detect copied CSV
        -- files correctly instead of decoding non-Latin names as ANSI text.
        return "\239\187\191" .. table.concat(lines, "\r\n")
    end
    local function lastOnlineText(member)
        if member.online then return "Online now", "0" end
        local days = tonumber(member.lastOnlineDays)
        if not days then return "Unknown", "" end
        if days < (1 / 24) then return "Less than 1 hour ago", string.format("%.2f", days) end
        if days < 1 then
            return tostring(math.max(1, math.floor(days * 24 + 0.5))) .. " hours ago", string.format("%.2f", days)
        end
        return tostring(math.floor(days + 0.5)) .. " days ago", string.format("%.2f", days)
    end
    local function cleanExportText(value)
        return tostring(value or ""):gsub("[%c]+", " "):gsub("%s+", " "):match("^%s*(.-)%s*$")
    end
    local function professionExportFields(member, professionMembers)
        local data = professionMembers and professionMembers[iRC:NormalizeName(member.name)]
        if data and member.guid and member.guid ~= "" and data.guid and data.guid ~= ""
            and data.guid ~= member.guid then data = nil end
        local professions, recipeGroups = {}, {}
        for _, option in ipairs(iRC.Professions:GetOptions()) do
            local professionID, professionName = option[1], option[2]
            local rank = data and type(data.skills) == "table" and tonumber(data.skills[professionID])
            if rank then
                professions[#professions + 1] = professionName .. " " .. tostring(math.floor(rank))
                local recipeNames, seen = {}, {}
                local professionRecipes = type(data.recipes) == "table"
                    and type(data.recipes[professionID]) == "table" and data.recipes[professionID] or {}
                for _, recipe in ipairs(professionRecipes) do
                    local token = tostring(recipe or "")
                    local recipeName
                    if token:sub(1, 1) == "S" then
                        local spellID = tonumber(token:sub(2))
                        recipeName = spellID and iRC:GetSpellName(spellID) or nil
                        if not recipeName and spellID then recipeName = "Spell #" .. tostring(spellID) end
                    elseif token:sub(1, 1) == "N" then
                        recipeName = token:sub(2)
                    else
                        recipeName = token
                    end
                    recipeName = cleanExportText(recipeName)
                    if recipeName ~= "" and not seen[recipeName] then
                        seen[recipeName] = true
                        recipeNames[#recipeNames + 1] = recipeName
                    end
                end
                if #recipeNames > 0 then
                    table.sort(recipeNames, function(a, b) return a:lower() < b:lower() end)
                    recipeGroups[#recipeGroups + 1] = professionName .. ": " .. table.concat(recipeNames, " | ")
                end
            end
        end
        for _, option in ipairs(rosterProfessionHints(member, data and data.skills)) do
            professions[#professions + 1] = option[2] .. " (skill unavailable)"
        end
        return table.concat(professions, "; "), table.concat(recipeGroups, "; ")
    end
    function exportReport:Generate()
        self.title:SetText("Guild Member CSV Export")
        local connection = iRC:GetConnection()
        local professionMembers = connection and connection.professionMembers or nil
        local roster = {}
        for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do roster[#roster + 1] = member end
        table.sort(roster, function(a, b)
            return iRC:NormalizeName(a.name) < iRC:NormalizeName(b.name)
        end)
        local lines = {
            "Name,Class,Level,Rank,Status,Last Online,Last Online Days,Identity,Main Character,Professions,Known Recipes",
        }
        for _, member in ipairs(roster) do
            local lastOnline, lastOnlineDays = lastOnlineText(member)
            local identity = iRC.Identity and iRC.Identity:GetIdentityLabel(member.name) or ""
            local mainName = iRC.Identity and iRC.Identity:GetMainCharacterName(member.name) or ""
            if identity == "Main" then mainName = member.name end
            local professions, recipes = professionExportFields(member, professionMembers)
            lines[#lines + 1] = table.concat({
                csvField(iRC:FormatPlayerName(member.name)),
                csvField(member.className or member.classFile or "Unknown"),
                csvField(member.level or ""),
                csvField(member.rankName or "Unknown"),
                csvField(member.online and "Online" or "Offline"),
                csvField(lastOnline),
                csvField(lastOnlineDays),
                csvField(identity),
                csvField(mainName ~= "" and iRC:FormatPlayerName(mainName) or ""),
                csvField(professions),
                csvField(recipes),
            }, ",")
        end
        self.output:SetText(csvDocument(lines))
        self.output:SetCursorPosition(0)
        self.output:HighlightText(0, 0)
        exportScroll:SetVerticalScroll(0)
        local guildName = GetGuildInfo and GetGuildInfo("player") or nil
        self.subtitle:SetText(tostring(guildName or "Current guild") .. "  ·  " .. tostring(#roster)
            .. " members  ·  Last-online times are approximate roster values")
    end
    function exportReport:GenerateOverview()
        local data = frame.guildOverview and frame.guildOverview.exportData
        if not data then return false end
        self.title:SetText("Guild Overview CSV Export")
        local lines = { "Guild,Section,Metric,Value,Total,Percent,Notes" }
        local function add(section, metric, value, total, notes)
            local numericValue, numericTotal = tonumber(value), tonumber(total)
            local percent = numericValue and numericTotal and numericTotal > 0
                and string.format("%.1f%%", numericValue / numericTotal * 100) or ""
            lines[#lines + 1] = table.concat({
                csvField(data.guildName), csvField(section), csvField(metric), csvField(value),
                csvField(total), csvField(percent), csvField(notes),
            }, ",")
        end
        add("Summary", "Guild Members", data.total, "", data.scope)
        add("Summary", "Online Now", data.online, data.total,
            data.onlineViaAlt > 0 and (tostring(data.onlineViaAlt) .. " online via alt") or "")
        add("Summary", "Active This Month", data.active30, data.total, "")
        add("Summary", "Needs Attention", data.attention, data.total, data.attentionNote)
        add("Summary", "Guild Activity Score", data.vitality, 100, "Weighted from known last-online values")
        add("Summary", "Online Using iRC", data.verifiedOnline, data.online, "")
        add("Summary", "Inactive 30+ Days", data.inactive30, data.total, "")
        for index, label in ipairs(data.levelLabels) do
            add("Level Distribution", label, data.levelCounts[index] or 0, data.total, "")
        end
        for _, class in ipairs(data.classes) do
            add("Class Distribution", class.label, class.total, data.total,
                tostring(class.active) .. " active this month")
        end
        for _, race in ipairs(data.races or {}) do
            add("Race Distribution", race.label, race.total, data.total, tostring(race.percent) .. "% of counted players")
        end
        for index, label in ipairs(data.retentionLabels) do
            add("Member Activity", label, data.retention[index] or 0, data.total, "")
        end
        self.output:SetText(csvDocument(lines))
        self.output:SetCursorPosition(0)
        self.output:HighlightText(0, 0)
        exportScroll:SetVerticalScroll(0)
        self.subtitle:SetText(data.guildName .. "  ·  " .. data.scope .. "  ·  Generated " .. data.generatedAt)
        return true
    end
    exportReport:Hide()
    frame:RegisterModalPopup(exportReport)
    frame.memberExport:SetScript("OnClick", function()
        exportReport:Generate()
        exportReport:Show()
        exportReport:Raise()
    end)
    frame.guildOverviewExport:SetScript("OnClick", function()
        if not exportReport:GenerateOverview() then return end
        exportReport:Show()
        exportReport:Raise()
    end)

    local function showMemberProfile(profile)
        if not profile then return end
        local normalizedName = iRC:NormalizeName(profile.name)
        local rosterMember
        for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
            if iRC:NormalizeName(member.name) == normalizedName then rosterMember = member; break end
        end
        local history = iRC.Identity and iRC.Identity:GetMemberHistory(profile.name)
        local identityLabel = iRC.Identity and iRC.Identity:GetIdentityLabel(profile.name)
        local classFile = rosterMember and rosterMember.classFile or profile.class
        local classColor = classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
        professionReport.title:SetText(iRC:FormatPlayerName(profile.name))
        if classColor then
            professionReport.title:SetTextColor(classColor.r, classColor.g, classColor.b)
        else
            professionReport.title:SetTextColor(unpack(COLORS.gold))
        end
        local status = profile.online and "Online"
            or (profile.lastOnlineDays and string.format("Offline · last seen %.1f days ago", profile.lastOnlineDays)
                or "Offline · last seen unknown")
        professionReport.subtitle:SetText("Level " .. tostring(profile.level or "?") .. " · "
            .. tostring(profile.race or "Unknown") .. " · "
            .. tostring(rosterMember and rosterMember.className or profile.class or "Unknown") .. "   "
            .. (profile.online and iRC.Colors.Green or iRC.Colors.Gray) .. status .. iRC.Colors.Reset)
        local lines = { infoSection("Character", true) }
        lines[#lines + 1] = infoLine("Guild rank", rosterMember and rosterMember.rankName or "Unknown")
        lines[#lines + 1] = infoLine("Status", status, profile.online and iRC.Colors.Green or iRC.Colors.Gray)
        lines[#lines + 1] = infoLine("Identity", identityLabel or "Unlinked")
        if iRC.Identity then
            local linked = iRC.Identity:GetLinkedCharacters(profile.name)
            local otherLinked = {}
            for _, linkedName in ipairs(linked) do
                if iRC:NormalizeName(linkedName) ~= normalizedName then
                    otherLinked[#otherLinked + 1] = iRC:FormatPlayerName(linkedName)
                end
            end
            lines[#lines + 1] = infoLine("Linked characters",
                #otherLinked > 0 and table.concat(otherLinked, ", ") or "None")
        end
        lines[#lines + 1] = infoSection("Membership")
        lines[#lines + 1] = infoLine("First observed", history and history.firstSeenAt
            and date("%Y-%m-%d %H:%M", history.firstSeenAt) or "Not recorded")
        lines[#lines + 1] = infoLine("Joined", history and history.joinedAt
            and date("%Y-%m-%d %H:%M", history.joinedAt) or "Not recorded")
        if history and history.rejoinedAt then
            lines[#lines + 1] = infoLine("Last rejoined", date("%Y-%m-%d %H:%M", history.rejoinedAt))
        end
        lines[#lines + 1] = infoLine("Public note",
            (rosterMember and rosterMember.publicNote ~= "" and rosterMember.publicNote) or "None")
        lines[#lines + 1] = infoLine("Officer note",
            (rosterMember and rosterMember.officerNote ~= "" and rosterMember.officerNote) or "None or unavailable")
        local rankHistory = history and history.rankHistory or {}
        if #rankHistory > 0 then
            lines[#lines + 1] = infoSection("Rank history")
            for index = #rankHistory, math.max(1, #rankHistory - 7), -1 do
                local change = rankHistory[index]
                lines[#lines + 1] = iRC.Colors.Gray .. date("%Y-%m-%d %H:%M", change.changedAt)
                    .. iRC.Colors.Reset .. "   " .. tostring(change.fromRank) .. "  to  " .. tostring(change.toRank)
            end
        end
        lines[#lines + 1] = infoSection("Professions")
        local professionLines = {}
        for _, option in ipairs(iRC.Professions:GetOptions()) do
            local rank = profile.professionData and profile.professionData.skills
                and profile.professionData.skills[option[1]]
            if rank then professionLines[#professionLines + 1] = option[2] .. " (" .. tostring(rank) .. ")" end
        end
        local professionHints = rosterProfessionHints(profile,
            profile.professionData and profile.professionData.skills)
        if #professionLines > 0 then
            for _, profession in ipairs(professionLines) do lines[#lines + 1] = "• " .. profession end
            if profile.professionData and type(profile.professionData.linkSources) == "table"
                and next(profile.professionData.linkSources) then
                local latest
                for _, importedAt in pairs(profile.professionData.linkSources) do
                    latest = math.max(tonumber(latest) or 0, tonumber(importedAt) or 0)
                end
                lines[#lines + 1] = iRC.Colors.Gray .. "Imported from a profession link"
                    .. (latest and latest > 0 and (" · " .. date("%Y-%m-%d %H:%M", latest)) or "")
                    .. iRC.Colors.Reset
            end
        end
        if #professionHints > 0 then
            for _, option in ipairs(professionHints) do
                lines[#lines + 1] = "• " .. option[2] .. " (skill unavailable from guild roster)"
            end
        end
        if #professionLines == 0 and #professionHints == 0 then
            lines[#lines + 1] = iRC.Colors.Gray .. "No profession data received." .. iRC.Colors.Reset
        end
        if iRC:IsInGuildConnection() then
            local activity = iRC.Identity and iRC.Identity:GetMemberActivity(profile.name, 8) or {}
            lines[#lines + 1] = infoSection("Recent guild activity")
            if #activity > 0 then
                for _, record in ipairs(activity) do
                    lines[#lines + 1] = iRC.Colors.Gray .. date("%Y-%m-%d %H:%M", record.occurredAt)
                        .. iRC.Colors.Reset .. "  " .. iRC.Colors.Orange .. "["
                        .. tostring(record.eventType):gsub("_", " ") .. "]" .. iRC.Colors.Reset
                        .. "  " .. tostring(record.text or "")
                end
            else
                lines[#lines + 1] = iRC.Colors.Gray .. "No recorded guild activity." .. iRC.Colors.Reset
            end
        end
        professionReport.text:SetText(table.concat(lines, "\n"))
        professionReport.content:SetHeight(math.max(1, professionReport.text:GetStringHeight() + 12))
        professionReport.scroll:SetVerticalScroll(0)
        professionReport:Show()
        professionReport:Raise()
    end
    frame.showMemberProfile = showMemberProfile

    local guildReport = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    guildReport:SetSize(550, 520)
    guildReport:SetPoint("CENTER", frame, "CENTER", 0, 0)
    guildReport:SetClampedToScreen(true)
    guildReport:SetMovable(true)
    guildReport:EnableMouse(true)
    guildReport:RegisterForDrag("LeftButton")
    guildReport:SetScript("OnDragStart", guildReport.StartMoving)
    guildReport:SetScript("OnDragStop", guildReport.StopMovingOrSizing)
    createBackdrop(guildReport, { 0.025, 0.022, 0.018, 1 }, { 0.75, 0.48, 0.13, 1 })
    guildReport.title = guildReport:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    guildReport.title:SetPoint("TOPLEFT", 16, -15)
    guildReport.title:SetTextColor(unpack(COLORS.gold))
    guildReport.subtitle = guildReport:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    guildReport.subtitle:SetPoint("TOPLEFT", guildReport.title, "BOTTOMLEFT", 0, -6)
    guildReport.subtitle:SetPoint("TOPRIGHT", guildReport, "TOPRIGHT", -42, -36)
    guildReport.subtitle:SetJustifyH("LEFT")
    guildReport.subtitle:SetTextColor(0.72, 0.72, 0.72)
    guildReport.divider = guildReport:CreateTexture(nil, "ARTWORK")
    guildReport.divider:SetPoint("TOPLEFT", guildReport, "TOPLEFT", 16, -62)
    guildReport.divider:SetPoint("TOPRIGHT", guildReport, "TOPRIGHT", -16, -62)
    guildReport.divider:SetHeight(1)
    guildReport.divider:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.5)
    local guildReportClose = CreateFrame("Button", nil, guildReport, "UIPanelCloseButton")
    guildReportClose:SetPoint("TOPRIGHT", 2, 2)
    guildReportClose:SetScript("OnClick", function() guildReport:Hide() end)
    local guildReportScroll = CreateFrame("ScrollFrame", nil, guildReport, "UIPanelScrollFrameTemplate")
    iRC:StyleScrollFrame(guildReportScroll)
    guildReportScroll:SetPoint("TOPLEFT", 17, -76)
    guildReportScroll:SetPoint("BOTTOMRIGHT", -31, 17)
    local guildReportContent = CreateFrame("Frame", nil, guildReportScroll)
    guildReportContent:SetSize(480, 1)
    guildReportScroll:SetScrollChild(guildReportContent)
    guildReport.text = guildReportContent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    guildReport.text:SetPoint("TOPLEFT", 0, 0)
    guildReport.text:SetWidth(480)
    guildReport.text:SetJustifyH("LEFT")
    guildReport.text:SetJustifyV("TOP")
    guildReport.content = guildReportContent
    guildReport.scroll = guildReportScroll
    guildReport:Hide()
    frame.guildReport = guildReport
    frame:RegisterModalPopup(guildReport)
    frame.showGuildDetails = function(group)
        if type(group) ~= "table" then return end
        guildReport.title:SetText(tostring(group.guildName or "Unknown guild"))
        local tag = getGuildCardTag(group)
        guildReport.subtitle:SetText(tostring(group.faction or "Unknown") .. "   ·   " .. tostring(tag or "Normal"))
        local lines = { infoSection("Guild summary", true) }
        if group.rulesKnown and type(group.rules) == "table" and group.rules.raceLock == true then
            lines[#lines + 1] = infoLine("Guild race", RACE_LABELS[group.race] or group.race or "Unknown")
        end
        if group.rulesKnown and type(group.rules) == "table" and group.rules.classLock == true then
            lines[#lines + 1] = infoLine("Guild class", iRC:GetClassDisplayName(group.rules.guildClass))
        end
        lines[#lines + 1] = infoLine("Members", group.members or 0)
        lines[#lines + 1] = infoLine("Active players", group.activePlayers or group.activeMembers or 0,
            iRC.Colors.Green)
        lines[#lines + 1] = infoLine("Average level", string.format("%.1f", tonumber(group.averageLevel) or 0))
        lines[#lines + 1] = infoLine("Guild deaths", group.guildDeaths or 0)
        if tostring(group.guildPreferredLanguage or "") ~= "" then
            lines[#lines + 1] = infoLine("Preferred language", group.guildPreferredLanguage)
        end
        if group.rulesKnown and type(group.rules) == "table" then
            local progression = tostring(iRC:GetProgressionMode(group.rules) or "Standard")
                :gsub("_", " "):lower():gsub("^%l", string.upper)
            lines[#lines + 1] = infoSection("Guild rules")
            lines[#lines + 1] = infoLine("Progression", progression)
            lines[#lines + 1] = infoLine("Race-Locked", group.rules.raceLock == true and "Required" or "No")
            lines[#lines + 1] = infoLine("Class-Locked", group.rules.classLock == true and "Required" or "No")
        end
        lines[#lines + 1] = infoSection("Class distribution")
        local classData = type(group.classBreakdownClasses) == "table" and next(group.classBreakdownClasses)
            and group.classBreakdownClasses or group.classes or {}
        local classNames = {}
        for className, count in pairs(classData) do
            if tonumber(count) and tonumber(count) > 0 then classNames[#classNames + 1] = tostring(className) end
        end
        table.sort(classNames)
        if #classNames == 0 then
            lines[#lines + 1] = iRC.Colors.Gray .. "No class data reported." .. iRC.Colors.Reset
        else
            for _, className in ipairs(classNames) do
                local displayClass = className:sub(1, 1):upper() .. className:sub(2):lower()
                lines[#lines + 1] = infoLine(displayClass:gsub("_", " "), classData[className])
            end
        end
        lines[#lines + 1] = infoSection("Race distribution (all characters)")
        lines[#lines + 1] = guildRaceSummary(group.races, group.members)
        lines[#lines + 1] = infoSection("Guild information")
        lines[#lines + 1] = iRC.Colors.Gray .. tostring(group.guildDescription and group.guildDescription ~= ""
            and group.guildDescription or "No guild description reported.") .. iRC.Colors.Reset
        if type(group.guildContacts) == "table" and next(group.guildContacts) then
            local contacts = {}
            for _, contact in pairs(group.guildContacts) do
                contacts[#contacts + 1] = tostring(type(contact) == "table" and (contact.name or contact[1]) or contact)
            end
            table.sort(contacts)
            lines[#lines + 1] = infoLine("Contacts", table.concat(contacts, ", "))
        end
        lines[#lines + 1] = infoSection("Report details")
        lines[#lines + 1] = infoLine("Reported by", group.name or group.source or "Unknown")
        lines[#lines + 1] = infoLine("Last report", tonumber(group.timestamp)
            and date("%Y-%m-%d %H:%M", group.timestamp) or "Unknown")
        guildReport.text:SetText(table.concat(lines, "\n"))
        guildReport.content:SetHeight(math.max(1, guildReport.text:GetStringHeight() + 12))
        guildReport.scroll:SetVerticalScroll(0)
        guildReport:Show()
        guildReport:Raise()
    end
    local MEMBER_MENU_TONES = {
        detail = COLORS.gold,
        contact = { 0.35, 0.72, 1.00 },
        character = COLORS.green,
        bank = { 0.40, 0.80, 1.00 },
        danger = { 1.00, 0.50, 0.50 },
        disabled = { 0.45, 0.45, 0.45 },
    }
    local function styleMemberMenuButton(button, tone, enabled)
        enabled = enabled ~= false
        local color = enabled and (MEMBER_MENU_TONES[tone] or COLORS.gold) or MEMBER_MENU_TONES.disabled
        button:SetEnabled(enabled)
        button:SetAlpha(enabled and 1 or 0.48)
        button:SetBackdropColor(enabled and 0.07 or 0.035, enabled and 0.055 or 0.035, enabled and 0.04 or 0.035, 0.98)
        button:SetBackdropBorderColor(color[1], color[2], color[3], enabled and 0.90 or 0.55)
        button.text:SetTextColor(color[1], color[2], color[3])
        if button.arrow then button.arrow:SetTextColor(color[1], color[2], color[3]) end
    end
    frame.styleMemberMenuButton = styleMemberMenuButton

    local assignAltPopup = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    assignAltPopup:SetSize(440, 330)
    assignAltPopup:SetPoint("CENTER", frame, "CENTER", 0, 20)
    assignAltPopup:SetFrameStrata("FULLSCREEN_DIALOG")
    assignAltPopup:SetToplevel(true)
    assignAltPopup:EnableMouse(true)
    createBackdrop(assignAltPopup, { 0.025, 0.022, 0.018, 1 }, { COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 1 })

    assignAltPopup.title = assignAltPopup:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    assignAltPopup.title:SetPoint("TOPLEFT", 22, -20)
    assignAltPopup.title:SetText("Assign Alt to Main")
    assignAltPopup.title:SetTextColor(unpack(COLORS.gold))
    assignAltPopup.body = assignAltPopup:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    assignAltPopup.body:SetPoint("TOPLEFT", assignAltPopup.title, "BOTTOMLEFT", 0, -13)
    assignAltPopup.body:SetPoint("TOPRIGHT", assignAltPopup, "TOPRIGHT", -22, -52)
    assignAltPopup.body:SetJustifyH("LEFT")
    assignAltPopup.body:SetWordWrap(true)

    assignAltPopup.searchLabel = assignAltPopup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    assignAltPopup.searchLabel:SetPoint("TOPLEFT", assignAltPopup, "TOPLEFT", 22, -91)
    assignAltPopup.searchLabel:SetText("Search guild roster")
    assignAltPopup.searchLabel:SetTextColor(unpack(COLORS.gold))
    assignAltPopup.search = CreateFrame("EditBox", nil, assignAltPopup, "BackdropTemplate")
    assignAltPopup.search:SetPoint("TOPLEFT", assignAltPopup, "TOPLEFT", 22, -107)
    assignAltPopup.search:SetPoint("TOPRIGHT", assignAltPopup, "TOPRIGHT", -22, -107)
    assignAltPopup.search:SetHeight(30)
    assignAltPopup.search:SetAutoFocus(false)
    assignAltPopup.search:SetMaxLetters(80)
    assignAltPopup.search:SetFontObject(GameFontHighlight)
    assignAltPopup.search:SetTextInsets(9, 9, 0, 0)
    createBackdrop(assignAltPopup.search, { 0.025, 0.025, 0.025, 1 }, { 0.48, 0.35, 0.16, 1 })
    assignAltPopup.searchHint = assignAltPopup.search:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    assignAltPopup.searchHint:SetPoint("LEFT", assignAltPopup.search, "LEFT", 9, 0)
    assignAltPopup.searchHint:SetText("Type a character name...")

    assignAltPopup.suggestions = CreateFrame("Frame", nil, assignAltPopup, "BackdropTemplate")
    assignAltPopup.suggestions:SetPoint("TOPLEFT", assignAltPopup.search, "BOTTOMLEFT", 0, -3)
    assignAltPopup.suggestions:SetPoint("TOPRIGHT", assignAltPopup.search, "BOTTOMRIGHT", 0, -3)
    assignAltPopup.suggestions:SetHeight(128)
    assignAltPopup.suggestions:SetFrameStrata("FULLSCREEN_DIALOG")
    assignAltPopup.suggestions:SetFrameLevel(assignAltPopup:GetFrameLevel() + 10)
    createBackdrop(assignAltPopup.suggestions, { 0.025, 0.022, 0.018, 1 }, { COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.9 })
    assignAltPopup.suggestionButtons = {}

    local function selectAssignCandidate(member)
        if not member then return end
        assignAltPopup.selectedMain = member.name
        assignAltPopup.search.settingSelection = true
        assignAltPopup.search:SetText(iRC:FormatPlayerName(member.name))
        assignAltPopup.search.settingSelection = nil
        assignAltPopup.searchHint:Hide()
        assignAltPopup.suggestions:Hide()
        assignAltPopup.accept:SetEnabled(true)
        assignAltPopup.accept:SetAlpha(1)
    end

    local function updateAssignSuggestions()
        local query = assignAltPopup.search:GetText():lower():gsub("^%s+", ""):gsub("%s+$", "")
        local matches = {}
        if query ~= "" then
            for _, member in ipairs(assignAltPopup.candidates or {}) do
                local displayName = iRC:FormatPlayerName(member.name)
                local position = displayName:lower():find(query, 1, true)
                if position then matches[#matches + 1] = { member = member, starts = position == 1 } end
            end
            table.sort(matches, function(a, b)
                if a.starts ~= b.starts then return a.starts end
                return iRC:NormalizeName(a.member.name) < iRC:NormalizeName(b.member.name)
            end)
        end
        for index, button in ipairs(assignAltPopup.suggestionButtons) do
            local match = matches[index]
            button.member = match and match.member or nil
            button:SetShown(match ~= nil)
            if match then
                local member = match.member
                local detail = tostring(member.rankName or "Guild member")
                    .. " - Level " .. tostring(member.level or "?") .. " " .. tostring(member.className or member.class or "")
                button.text:SetText(iRC:FormatPlayerName(member.name) .. "  |cFF888888" .. detail .. "|r")
            end
        end
        assignAltPopup.suggestions:SetHeight(12 + math.min(5, #matches) * 23)
        assignAltPopup.suggestions:SetShown(query ~= "" and matches[1] ~= nil and assignAltPopup.search:HasFocus())
    end

    for index = 1, 5 do
        local button = CreateFrame("Button", nil, assignAltPopup.suggestions)
        button:SetPoint("TOPLEFT", assignAltPopup.suggestions, "TOPLEFT", 7, -6 - (index - 1) * 23)
        button:SetPoint("TOPRIGHT", assignAltPopup.suggestions, "TOPRIGHT", -7, -6 - (index - 1) * 23)
        button:SetHeight(23)
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        button.text:SetPoint("LEFT", button, "LEFT", 7, 0)
        button.text:SetPoint("RIGHT", button, "RIGHT", -7, 0)
        button.text:SetJustifyH("LEFT")
        button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
        button.highlight:SetAllPoints()
        button.highlight:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.18)
        button:SetScript("OnClick", function(self) selectAssignCandidate(self.member) end)
        assignAltPopup.suggestionButtons[index] = button
    end

    local function makeAssignPopupButton(text, width)
        local button = CreateFrame("Button", nil, assignAltPopup, "BackdropTemplate")
        button:SetSize(width, 28)
        createBackdrop(button, { 0.08, 0.06, 0.04, 1 }, { 0.48, 0.35, 0.16, 1 })
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        button.text:SetPoint("CENTER")
        button.text:SetText(text)
        button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
        button.highlight:SetAllPoints()
        button.highlight:SetColorTexture(1, 0.72, 0.22, 0.12)
        return button
    end

    assignAltPopup.cancel = makeAssignPopupButton("Cancel", 110)
    assignAltPopup.cancel:SetPoint("BOTTOMRIGHT", assignAltPopup, "BOTTOMRIGHT", -22, 18)
    assignAltPopup.cancel:SetScript("OnClick", function() assignAltPopup:Hide() end)
    assignAltPopup.accept = makeAssignPopupButton("Assign Alt", 130)
    assignAltPopup.accept:SetPoint("RIGHT", assignAltPopup.cancel, "LEFT", -10, 0)
    assignAltPopup.accept:SetScript("OnClick", function()
        local targetName, mainName = assignAltPopup.targetName, assignAltPopup.selectedMain
        if not targetName or not mainName or not iRC.Identity
            or not iRC.Identity:AssignGuildCharacter(targetName, mainName, "ALT") then
            iRC:Print("Could not assign the Alt. Both characters must be current guild members.")
            return
        end
        assignAltPopup:Hide()
        iRC:Print(iRC:FormatPlayerName(targetName) .. " assigned as an Alt of " .. iRC:FormatPlayerName(mainName) .. ".")
        UI:RefreshIfShown()
    end)

    assignAltPopup.search:SetScript("OnTextChanged", function(self)
        assignAltPopup.searchHint:SetShown(self:GetText() == "")
        if self.settingSelection then return end
        assignAltPopup.selectedMain = nil
        local queryKey = iRC:NormalizeName(self:GetText())
        if queryKey ~= "" then
            for _, member in ipairs(assignAltPopup.candidates or {}) do
                if iRC:NormalizeName(member.name) == queryKey then
                    assignAltPopup.selectedMain = member.name
                    break
                end
            end
        end
        assignAltPopup.accept:SetEnabled(assignAltPopup.selectedMain ~= nil)
        assignAltPopup.accept:SetAlpha(assignAltPopup.selectedMain and 1 or 0.42)
        updateAssignSuggestions()
    end)
    assignAltPopup.search:SetScript("OnEditFocusGained", updateAssignSuggestions)
    assignAltPopup.search:SetScript("OnEditFocusLost", function(self)
        C_Timer.After(0, function()
            if not self:HasFocus() and not iRC:IsMouseOverFrame(assignAltPopup.suggestions) then
                assignAltPopup.suggestions:Hide()
            end
        end)
    end)
    assignAltPopup.search:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
        assignAltPopup.suggestions:Hide()
    end)
    assignAltPopup.search:SetScript("OnEnterPressed", function(self)
        local first = assignAltPopup.suggestionButtons[1]
        if first.member and assignAltPopup.suggestions:IsShown() then
            first:Click()
        elseif assignAltPopup.selectedMain then
            self:ClearFocus()
        end
    end)
    iRC:StyleSearchBox(assignAltPopup.search, assignAltPopup.searchHint)

    function assignAltPopup:Open(targetName)
        self.targetName = targetName
        self.selectedMain = nil
        self.candidates = {}
        local targetKey = iRC:NormalizeName(targetName)
        for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
            if iRC:NormalizeName(member.name) ~= targetKey then
                self.candidates[#self.candidates + 1] = member
            end
        end
        table.sort(self.candidates, function(a, b)
            return iRC:NormalizeName(a.name) < iRC:NormalizeName(b.name)
        end)
        local existing = iRC.Identity and iRC.Identity:GetManagedAssignment(targetName)
        if existing and existing.mainName and iRC:IsGuildMemberName(existing.mainName) then
            self.selectedMain = existing.mainName
        end
        self.body:SetText("Choose the Main character for " .. iRC:FormatPlayerName(targetName) .. ".")
        self.search.settingSelection = true
        self.search:SetText(self.selectedMain and iRC:FormatPlayerName(self.selectedMain) or "")
        self.search.settingSelection = nil
        self.searchHint:SetShown(self.selectedMain == nil)
        self.suggestions:Hide()
        self.accept:SetEnabled(self.selectedMain ~= nil)
        self.accept:SetAlpha(self.selectedMain and 1 or 0.42)
        self:Show()
        self:Raise()
        self.search:SetFocus()
    end

    assignAltPopup:SetScript("OnHide", function(self)
        self.search:ClearFocus()
        self.suggestions:Hide()
    end)
    assignAltPopup:Hide()
    frame.assignAltPopup = assignAltPopup
    frame:RegisterModalPopup(assignAltPopup)
    local memberMenu = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    memberMenu:SetSize(270, 214)
    memberMenu:SetFrameStrata("DIALOG")
    memberMenu:SetFrameLevel(frame:GetFrameLevel() + 30)
    memberMenu:SetClampedToScreen(true)
    createBackdrop(memberMenu, { 0.035, 0.028, 0.02, 0.99 }, { COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 1 })
    memberMenu.title = memberMenu:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    memberMenu.title:SetPoint("TOPLEFT", 14, -10)
    memberMenu.title:SetPoint("TOPRIGHT", -34, -10)
    memberMenu.title:SetJustifyH("LEFT")
    local menuClose = CreateFrame("Button", nil, memberMenu, "UIPanelCloseButton")
    menuClose:SetPoint("TOPRIGHT", 4, 4)
    memberMenu.detailLabel = memberMenu:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    memberMenu.detailLabel:SetPoint("TOPLEFT", 18, -43)
    memberMenu.detailLabel:SetText("Details")
    memberMenu.detailLabel:SetTextColor(unpack(COLORS.gold))
    memberMenu.view = CreateFrame("Button", nil, memberMenu, "BackdropTemplate")
    memberMenu.view:SetSize(238, 29)
    memberMenu.view:SetPoint("TOPLEFT", 16, -59)
    createBackdrop(memberMenu.view, { 0.07, 0.055, 0.04, 0.98 }, { 0.30, 0.24, 0.16, 1 })
    memberMenu.view.text = memberMenu.view:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    memberMenu.view.text:SetPoint("LEFT", 12, 0)
    memberMenu.view.text:SetText("View member profile")
    memberMenu.view:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    styleMemberMenuButton(memberMenu.view, "detail", true)
    memberMenu.view:SetScript("OnClick", function()
        local profile = memberMenu.profile
        memberMenu:Hide()
        if not profile then return end
        showMemberProfile(profile)
    end)
    memberMenu.whisper = CreateFrame("Button", nil, memberMenu, "BackdropTemplate")
    memberMenu.contactLabel = memberMenu:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    memberMenu.contactLabel:SetPoint("TOPLEFT", 18, -96)
    memberMenu.contactLabel:SetText("Contact")
    memberMenu.contactLabel:SetTextColor(unpack(COLORS.gold))
    memberMenu.whisper:SetSize(238, 29)
    memberMenu.whisper:SetPoint("TOPLEFT", 16, -112)
    createBackdrop(memberMenu.whisper, { 0.07, 0.055, 0.04, 0.98 }, { 0.30, 0.24, 0.16, 1 })
    memberMenu.whisper.text = memberMenu.whisper:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    memberMenu.whisper.text:SetPoint("LEFT", 12, 0)
    memberMenu.whisper.text:SetText("Whisper")
    memberMenu.whisper:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    styleMemberMenuButton(memberMenu.whisper, "contact", true)
    memberMenu.whisper:SetScript("OnClick", function()
        local profile = memberMenu.profile
        memberMenu:Hide()
        if profile then iRC:OpenWhisper(profile.name) end
    end)
    memberMenu.alts = CreateFrame("Button", nil, memberMenu, "BackdropTemplate")
    memberMenu.characterLabel = memberMenu:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    memberMenu.characterLabel:SetPoint("TOPLEFT", 18, -149)
    memberMenu.characterLabel:SetText("My characters")
    memberMenu.characterLabel:SetTextColor(unpack(COLORS.gold))
    memberMenu.alts:SetSize(238, 29)
    memberMenu.alts:SetPoint("TOPLEFT", 16, -165)
    createBackdrop(memberMenu.alts, { 0.07, 0.055, 0.04, 0.98 }, { 0.30, 0.24, 0.16, 1 })
    memberMenu.alts.text = memberMenu.alts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    memberMenu.alts.text:SetPoint("LEFT", 12, 0)
    memberMenu.alts.text:SetText("Main, Alts & Personal Bank")
    memberMenu.alts.arrow = memberMenu.alts:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    memberMenu.alts.arrow:SetPoint("RIGHT", -12, 0)
    memberMenu.alts.arrow:SetText(">")
    memberMenu.alts:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    styleMemberMenuButton(memberMenu.alts, "character", true)

    memberMenu.altMenu = CreateFrame("Frame", nil, memberMenu, "BackdropTemplate")
    memberMenu.altMenu:SetSize(220, 148)
    memberMenu.altMenu:SetPoint("TOPLEFT", memberMenu, "TOPRIGHT", 3, -149)
    memberMenu.altMenu:SetFrameLevel(memberMenu:GetFrameLevel() + 5)
    memberMenu.altMenu:SetClampedToScreen(true)
    createBackdrop(memberMenu.altMenu, { 0.035, 0.028, 0.02, 0.99 }, { COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 1 })
    memberMenu.altMenu.add = CreateFrame("Button", nil, memberMenu.altMenu, "BackdropTemplate")
    memberMenu.altMenu.add:SetSize(194, 29)
    memberMenu.altMenu.add:SetPoint("TOPLEFT", 13, -10)
    createBackdrop(memberMenu.altMenu.add, { 0.07, 0.055, 0.04, 0.98 }, { 0.30, 0.24, 0.16, 1 })
    memberMenu.altMenu.add.text = memberMenu.altMenu.add:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    memberMenu.altMenu.add.text:SetPoint("LEFT", 10, 0)
    memberMenu.altMenu.add.text:SetText("Add to my characters")
    memberMenu.altMenu.add:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    styleMemberMenuButton(memberMenu.altMenu.add, "character", true)
    memberMenu.altMenu.add:SetScript("OnClick", function()
        local profile = memberMenu.profile
        memberMenu:Hide()
        if not profile or not iRC.Identity then return end
        iRC.Identity:RegisterCharacter(profile.name)
        UI:RefreshIfShown()
    end)
    memberMenu.altMenu.main = CreateFrame("Button", nil, memberMenu.altMenu, "BackdropTemplate")
    memberMenu.altMenu.main:SetSize(194, 29)
    memberMenu.altMenu.main:SetPoint("TOPLEFT", 13, -43)
    createBackdrop(memberMenu.altMenu.main, { 0.07, 0.055, 0.04, 0.98 }, { 0.30, 0.24, 0.16, 1 })
    memberMenu.altMenu.main.text = memberMenu.altMenu.main:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    memberMenu.altMenu.main.text:SetPoint("LEFT", 10, 0)
    memberMenu.altMenu.main.text:SetText("Set as my Main")
    memberMenu.altMenu.main:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    styleMemberMenuButton(memberMenu.altMenu.main, "detail", true)
    memberMenu.altMenu.main:SetScript("OnClick", function()
        local profile = memberMenu.profile
        memberMenu:Hide()
        if profile and iRC.Identity then
            iRC.Identity:ConfirmCurrentCharacterForMain(profile.name)
            UI:RefreshIfShown()
        end
    end)
    memberMenu.altMenu.bank = CreateFrame("Button", nil, memberMenu.altMenu, "BackdropTemplate")
    memberMenu.altMenu.bank:SetSize(194, 29)
    memberMenu.altMenu.bank:SetPoint("TOPLEFT", 13, -76)
    createBackdrop(memberMenu.altMenu.bank, { 0.07, 0.055, 0.04, 0.98 }, { 0.30, 0.24, 0.16, 1 })
    memberMenu.altMenu.bank.text = memberMenu.altMenu.bank:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    memberMenu.altMenu.bank.text:SetPoint("LEFT", 10, 0)
    memberMenu.altMenu.bank:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    styleMemberMenuButton(memberMenu.altMenu.bank, "bank", true)
    memberMenu.altMenu.bank:SetScript("OnClick", function()
        local profile = memberMenu.profile
        memberMenu:Hide()
        if profile and iRC.Identity then
            local enabled = not iRC.Identity:IsPersonalBank(profile.name)
            iRC.Identity:RegisterCharacter(profile.name, enabled and "BANK" or "ALT")
            iRC.Identity:SetPersonalBank(profile.name, enabled)
            UI:RefreshIfShown()
        end
    end)
    memberMenu.altMenu.remove = CreateFrame("Button", nil, memberMenu.altMenu, "BackdropTemplate")
    memberMenu.altMenu.remove:SetSize(194, 29)
    memberMenu.altMenu.remove:SetPoint("TOPLEFT", 13, -109)
    createBackdrop(memberMenu.altMenu.remove, { 0.07, 0.055, 0.04, 0.98 }, { 0.30, 0.24, 0.16, 1 })
    memberMenu.altMenu.remove.text = memberMenu.altMenu.remove:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    memberMenu.altMenu.remove.text:SetPoint("LEFT", 10, 0)
    memberMenu.altMenu.remove.text:SetText("Remove Alt")
    memberMenu.altMenu.remove:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    styleMemberMenuButton(memberMenu.altMenu.remove, "danger", true)
    memberMenu.altMenu.remove:SetScript("OnClick", function()
        local profile = memberMenu.profile
        memberMenu:Hide()
        if profile and iRC.Identity then
            iRC.Identity:RemoveCharacter(profile.name)
            UI:RefreshIfShown()
        end
    end)
    memberMenu.altMenu:Hide()
    memberMenu.alts:SetScript("OnClick", function()
        memberMenu.altMenu:SetShown(not memberMenu.altMenu:IsShown())
    end)

    memberMenu.identityLabel = memberMenu:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    memberMenu.identityLabel:SetPoint("TOPLEFT", 18, -202)
    memberMenu.identityLabel:SetText("Guild identity management")
    memberMenu.identityLabel:SetTextColor(unpack(COLORS.gold))

    memberMenu.assignAlt = CreateFrame("Button", nil, memberMenu, "BackdropTemplate")
    memberMenu.assignAlt:SetSize(154, 29)
    memberMenu.assignAlt:SetPoint("TOPLEFT", 16, -218)
    createBackdrop(memberMenu.assignAlt, { 0.07, 0.055, 0.04, 0.98 }, { 0.30, 0.24, 0.16, 1 })
    memberMenu.assignAlt.text = memberMenu.assignAlt:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    memberMenu.assignAlt.text:SetPoint("CENTER")
    memberMenu.assignAlt.text:SetText("Assign Alt to Main...")
    memberMenu.assignAlt:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    styleMemberMenuButton(memberMenu.assignAlt, "character", true)
    memberMenu.assignAlt:SetScript("OnClick", function()
        local profile = memberMenu.profile
        memberMenu:Hide()
        if not profile or not iRC.Identity then return end
        assignAltPopup:Open(profile.name)
    end)

    memberMenu.clearIdentity = CreateFrame("Button", nil, memberMenu, "BackdropTemplate")
    memberMenu.clearIdentity:SetSize(80, 29)
    memberMenu.clearIdentity:SetPoint("LEFT", memberMenu.assignAlt, "RIGHT", 4, 0)
    createBackdrop(memberMenu.clearIdentity, { 0.07, 0.055, 0.04, 0.98 }, { 0.30, 0.24, 0.16, 1 })
    memberMenu.clearIdentity.text = memberMenu.clearIdentity:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    memberMenu.clearIdentity.text:SetPoint("CENTER")
    memberMenu.clearIdentity.text:SetText("Clear Link")
    memberMenu.clearIdentity:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    styleMemberMenuButton(memberMenu.clearIdentity, "danger", false)
    memberMenu.clearIdentity:SetScript("OnClick", function()
        local profile = memberMenu.profile
        memberMenu:Hide()
        if not profile or not iRC.Identity then return end
        StaticPopupDialogs.IRC_CLEAR_MEMBER_IDENTITY = StaticPopupDialogs.IRC_CLEAR_MEMBER_IDENTITY or {
            text = "Clear the managed Main/Alt link for %s?",
            button1 = YES or "Yes", button2 = NO or "No",
            timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
            OnAccept = function(_, data)
                if data and iRC.Identity:AssignGuildCharacter(data.target, nil, "REMOVE") then
                    iRC:Print("Cleared the managed identity link for " .. iRC:FormatPlayerName(data.target) .. ".")
                end
            end,
        }
        StaticPopup_Show("IRC_CLEAR_MEMBER_IDENTITY", iRC:FormatPlayerName(profile.name), nil, { target = profile.name })
    end)
    memberMenu.identityLabel:Hide()
    memberMenu.assignAlt:Hide()
    memberMenu.clearIdentity:Hide()
    memberMenu:Hide()
    frame.memberMenu = memberMenu
    memberMenu.notes = makeIRCActionButton(memberMenu, 238, 29, "Member Notes")
    memberMenu.notes:SetPoint("TOPLEFT", 16, -94)
    memberMenu.notes.text:ClearAllPoints()
    memberMenu.notes.text:SetPoint("LEFT", 12, 0)
    memberMenu.notes.text:SetJustifyH("LEFT")
    memberMenu.notes:SetScript("OnClick", function()
        local profile = memberMenu.profile
        memberMenu:Hide()
        if profile and iRC.MemberNotes and iRC.MemberNotes.UI then iRC.MemberNotes.UI:Open(profile.name) end
    end)
    memberMenu.notes:Hide()
    frame.notesOpenButton = makeIRCActionButton(main, 148, 26, "Open Member Notes")
    frame.notesOpenButton:SetPoint("TOPRIGHT", main, "TOPRIGHT", -18, -84)
    frame.notesOpenButton:SetScript("OnClick", function() if iRC.MemberNotes and iRC.MemberNotes.UI then iRC.MemberNotes.UI:Open() end end)
    frame.notesOpenButton:Hide()
    function frame:CloseModalPopups()
        rankMemberMenu:Hide()
        professionReport:Hide()
        exportReport:Hide()
        guildReport:Hide()
        disableConfirm:Hide()
        assignAltPopup:Hide()
        removeMemberConfirm:Hide()
        if removalQueue.active then removalQueue:Cancel() else removalQueue:Hide() end
        if rankQueue.active then rankQueue:Cancel() else rankQueue:Hide() end
        self.modalShield:Hide()
        self.modalDragHandle:Hide()
        self:RefreshModalShield()
    end
    frame:HookScript("OnHide", function()
        clearOwnedKeyboardFocus(frame, false)
        resetInactiveMemberView(frame)
        memberMenu:Hide()
        frame:CloseModalPopups()
        if iRC.ConnectionDashboard and iRC.ConnectionDashboard.HideEmbedded then
            iRC.ConnectionDashboard:HideEmbedded()
        end
    end)
    local outsideClickWatcher = CreateFrame("Frame")
    outsideClickWatcher:RegisterEvent("GLOBAL_MOUSE_DOWN")
    outsideClickWatcher:SetScript("OnEvent", function()
        if frame.memberSort.menu:IsShown() and not iRC:IsMouseOverFrame(frame.memberSort)
            and not iRC:IsMouseOverFrame(frame.memberSort.menu) then frame.memberSort.menu:Hide() end
        local professionSearch = frame.memberProfessionSearch
        if frame:IsShown() and frame.category == "Guild Members" and professionSearch.edit:HasFocus()
            and not iRC:IsMouseOverFrame(professionSearch.edit) and not iRC:IsMouseOverFrame(professionSearch.suggestions) then
            professionSearch.edit:ClearFocus()
        end
        if frame:IsShown() and frame.category == "Guild Log" and frame.guildLogSearch:HasFocus()
            and not iRC:IsMouseOverFrame(frame.guildLogSearch)
            and not iRC:IsMouseOverFrame(frame.guildLogSearch.suggestions) then
            frame.guildLogSearch:ClearFocus()
        end
        if memberMenu:IsShown() and not iRC:IsMouseOverFrame(memberMenu) and not iRC:IsMouseOverFrame(memberMenu.altMenu) then memberMenu:Hide() end
        if rankDropdown.menu:IsShown() and not iRC:IsMouseOverFrame(rankDropdown)
            and not iRC:IsMouseOverFrame(rankDropdown.menu) then rankDropdown.menu:Hide() end
        if excludeRankDropdown.menu:IsShown() and not iRC:IsMouseOverFrame(excludeRankDropdown)
            and not iRC:IsMouseOverFrame(excludeRankDropdown.menu) then excludeRankDropdown.menu:Hide() end
        if rankTargetDropdown.menu:IsShown() and not iRC:IsMouseOverFrame(rankTargetDropdown)
            and not iRC:IsMouseOverFrame(rankTargetDropdown.menu) then rankTargetDropdown.menu:Hide() end
        local personalSettings = frame.personalSettings
        for _, dropdown in ipairs(personalSettings and personalSettings.customDropdowns or {}) do
            if dropdown.menu:IsShown() and not iRC:IsMouseOverFrame(dropdown)
                and not iRC:IsMouseOverFrame(dropdown.menu) then dropdown.menu:Hide() end
        end
    end)
    frame.memberRows, frame.memberData, frame.raceCards, frame.factionSections = {}, {}, {}, {}
    frame.category = "Race Overview"
    return frame
end

-- Personal settings page ----------------------------------------------------

local function ensurePersonalSettings(frame)
    if frame.personalSettings then return frame.personalSettings end

    local page = CreateFrame("Frame", nil, frame.scrollContent)
    page:SetSize(675, 1)
    page:SetPoint("TOPLEFT")
    page.controls, page.sections, page.sectionOrder = {}, {}, {}

    local function makeSection(key, label, description)
        local section = CreateFrame("Frame", nil, page)
        section:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -62)
        section:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -62)
        section:SetHeight(1)
        section.cards, section.key, section.description = {}, key, description
        section.tab = makeIRCActionButton(page, 160, 29, label, false)
        section.tab:SetScript("OnClick", function() page:ShowSection(key, true) end)
        section:Hide()
        page.sections[key] = section
        page.sectionOrder[#page.sectionOrder + 1] = section
        return section
    end

    page.sectionDescription = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    page.sectionDescription:SetPoint("TOPLEFT", 4, -39)
    page.sectionDescription:SetPoint("TOPRIGHT", -4, -39)
    page.sectionDescription:SetJustifyH("LEFT")
    local windowSection = makeSection("window", iRC:Text("PERSONAL_WINDOW_TAB"), iRC:Text("PERSONAL_WINDOW_DESC"))
    local chatSection = makeSection("chat", iRC:Text("PERSONAL_CHAT_TAB"), iRC:Text("PERSONAL_CHAT_DESC"))
    local mapSection = makeSection("map", iRC:Text("PERSONAL_MAP_TAB"), iRC:Text("PERSONAL_MAP_DESC"))
    local characterSection = makeSection("character", iRC:Text("PERSONAL_CHARACTERS_TAB"), iRC:Text("PERSONAL_CHARACTERS_DESC"))

    local function makeCard(section, title)
        local card = CreateFrame("Frame", nil, section, "BackdropTemplate")
        card:SetHeight(1)
        card.rows = {}
        createBackdrop(card, { 0.035, 0.030, 0.023, 0.96 }, { 0.34, 0.27, 0.17, 1 })
        card.title = card:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        card.title:SetPoint("TOPLEFT", 16, -12)
        card.title:SetText(title)
        card.title:SetTextColor(unpack(COLORS.gold))
        local line = card:CreateTexture(nil, "ARTWORK")
        line:SetPoint("TOPLEFT", 15, -33)
        line:SetPoint("TOPRIGHT", -15, -33)
        line:SetHeight(1)
        line:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.22)
        section.cards[#section.cards + 1] = card
        return card
    end

    local function makeRow(card, label, description, minimumHeight, available)
        local row = CreateFrame("Frame", nil, card)
        row.minimumHeight, row.available = minimumHeight or 58, available
        row.title = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        row.title:SetPoint("TOPLEFT", 12, -11)
        row.title:SetJustifyH("LEFT")
        row.title:SetWordWrap(true)
        row.title:SetText(label)
        row.detail = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        row.detail:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -4)
        row.detail:SetJustifyH("LEFT")
        row.detail:SetWordWrap(true)
        row.detail:SetText(description or "")
        row.line = row:CreateTexture(nil, "ARTWORK")
        row.line:SetPoint("BOTTOMLEFT", 12, 0)
        row.line:SetPoint("BOTTOMRIGHT", -12, 0)
        row.line:SetHeight(1)
        row.line:SetColorTexture(1, 0.83, 0.55, 0.06)
        card.rows[#card.rows + 1] = row
        return row
    end

    local function makeToggle(card, label, description, getter, setter, available)
        local row = makeRow(card, label, description, 58, available)
        local button = makeIRCActionButton(row, 110, 27, "", false)
        button:SetPoint("RIGHT", row, "RIGHT", -12, 0)
        button:SetScript("OnClick", function()
            setter(not getter())
            button:Refresh()
        end)
        button.Refresh = function(self)
            local enabled = getter() == true
            self:SetText(iRC:Text(enabled and "PERSONAL_ENABLED" or "PERSONAL_DISABLED"))
            self:SetBackdropColor(enabled and 0.045 or 0.055, enabled and 0.10 or 0.045, 0.035, 0.98)
            self:SetBackdropBorderColor(enabled and 0.25 or 0.28,
                enabled and 0.70 or 0.23, enabled and 0.32 or 0.16, 1)
            self.text:SetTextColor(unpack(enabled and COLORS.green or COLORS.muted))
        end
        page.controls[#page.controls + 1] = button
        return button
    end

    local function makeAction(card, label, description, buttonLabel, callback)
        local row = makeRow(card, label, description)
        local button = makeIRCActionButton(row, 180, 27, buttonLabel, false)
        button:SetPoint("RIGHT", row, "RIGHT", -12, 0)
        button:SetScript("OnClick", callback)
        return button
    end

    function page:Layout()
        local width = self:GetWidth()
        local tabWidth = (width - 24) / 4
        for index, section in ipairs(self.sectionOrder) do
            section.tab:ClearAllPoints()
            section.tab:SetPoint("TOPLEFT", self, "TOPLEFT", (index - 1) * (tabWidth + 8), 0)
            section.tab:SetWidth(tabWidth)
            local cardOffset = 0
            for _, card in ipairs(section.cards) do
                card:ClearAllPoints()
                card:SetPoint("TOPLEFT", section, "TOPLEFT", 0, -cardOffset)
                card:SetPoint("TOPRIGHT", section, "TOPRIGHT", 0, -cardOffset)
                local rowOffset, lastRow = 38, nil
                for _, row in ipairs(card.rows) do
                    local available = not row.available or row.available() == true
                    row:SetShown(available)
                    if available then
                        row:ClearAllPoints()
                        row:SetPoint("TOPLEFT", card, "TOPLEFT", 6, -rowOffset)
                        row:SetPoint("TOPRIGHT", card, "TOPRIGHT", -6, -rowOffset)
                        -- Reserve the same right-hand column for every control.
                        -- Wrapped descriptions determine the row height.
                        row.title:SetWidth(width - 300)
                        row.detail:SetWidth(width - 300)
                        local textHeight = row.title:GetStringHeight() + row.detail:GetStringHeight() + 4
                        local height = math.max(row.minimumHeight, textHeight + 24)
                        row:SetHeight(height)
                        row.line:Show()
                        rowOffset, lastRow = rowOffset + height, row
                    end
                end
                if lastRow then lastRow.line:Hide() end
                card:SetHeight(rowOffset + 6)
                cardOffset = cardOffset + card:GetHeight() + 12
            end
            section:SetHeight(math.max(1, cardOffset - 12))
        end
        local active = self.sections[self.activeSection or "window"]
        self:SetHeight(62 + active:GetHeight() + 8)
        frame.scrollContent:SetHeight(self:GetHeight())
    end

    function page:ShowSection(key, resetScroll)
        if not self.sections[key] then key = "window" end
        self.activeSection = key
        for _, dropdown in ipairs(self.customDropdowns or {}) do dropdown.menu:Hide() end
        for _, section in ipairs(self.sectionOrder) do
            local selected = section.key == key
            section:SetShown(selected)
            section.tab:SetBackdropColor(selected and 0.16 or 0.055, selected and 0.09 or 0.045, 0.025, 0.98)
            section.tab:SetBackdropBorderColor(selected and COLORS.gold[1] or 0.28,
                selected and COLORS.gold[2] or 0.23, selected and COLORS.gold[3] or 0.16, 1)
            section.tab.text:SetTextColor(unpack(selected and COLORS.gold or COLORS.muted))
        end
        self.sectionDescription:SetText(self.sections[key].description)
        self:Layout()
        if resetScroll and frame.scroll then frame.scroll:SetVerticalScroll(0) end
    end

    page.customDropdowns = {}
    local function makePersonalDropdown(parent, width, getOptions, getValue, setValue)
        local dropdown = CreateFrame("Button", nil, parent, "BackdropTemplate")
        dropdown:SetSize(width, 30)
        createBackdrop(dropdown, { 0.035, 0.030, 0.022, 0.99 }, { 0.62, 0.39, 0.10, 1 })
        dropdown:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        dropdown.text = dropdown:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        dropdown.text:SetPoint("LEFT", dropdown, "LEFT", 11, 0)
        dropdown.text:SetPoint("RIGHT", dropdown, "RIGHT", -30, 0)
        dropdown.text:SetJustifyH("LEFT")
        dropdown.text:SetWordWrap(false)
        dropdown.arrow = dropdown:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        dropdown.arrow:SetPoint("RIGHT", dropdown, "RIGHT", -10, 0)
        dropdown.arrow:SetText("v")
        dropdown.arrow:SetTextColor(unpack(COLORS.gold))
        dropdown.menu = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
        dropdown.menu:SetWidth(width)
        dropdown.menu:SetFrameStrata("FULLSCREEN_DIALOG")
        dropdown.menu:SetFrameLevel(frame:GetFrameLevel() + 100)
        dropdown.menu:SetClampedToScreen(true)
        dropdown.menu:SetToplevel(true)
        dropdown.menu:EnableMouse(true)
        createBackdrop(dropdown.menu, { 0.018, 0.016, 0.012, 0.995 }, { 0.78, 0.48, 0.12, 1 })
        dropdown.menu.buttons = {}
        dropdown.menu:Hide()

        function dropdown:Refresh()
            local currentValue, label = getValue(), iRC:Text("PERSONAL_SELECT")
            for _, option in ipairs(getOptions() or {}) do
                if option.value == currentValue then label = option.label break end
            end
            self.text:SetText(label)
        end

        function dropdown:RefreshMenu()
            local options, currentValue = getOptions() or {}, getValue()
            self.menu:SetHeight(math.max(12, #options * 27 + 10))
            for index, option in ipairs(options) do
                local selectedOption = option
                local button = self.menu.buttons[index]
                if not button then
                    button = CreateFrame("Button", nil, self.menu, "BackdropTemplate")
                    button:SetHeight(25)
                    createBackdrop(button, { 0.05, 0.042, 0.032, 0.98 }, { 0.25, 0.21, 0.15, 0.85 })
                    button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                    button.text:SetPoint("LEFT", button, "LEFT", 12, 0)
                    button.text:SetPoint("RIGHT", button, "RIGHT", -10, 0)
                    button.text:SetJustifyH("LEFT")
                    button.text:SetWordWrap(false)
                    button.check = button:CreateTexture(nil, "ARTWORK")
                    button.check:SetPoint("TOPLEFT", button, "TOPLEFT", 3, -3)
                    button.check:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 3, 3)
                    button.check:SetWidth(3)
                    button.check:SetColorTexture(0.25, 1, 0.35, 1)
                    button:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
                    self.menu.buttons[index] = button
                end
                local selected = selectedOption.value == currentValue
                button:ClearAllPoints()
                button:SetPoint("TOPLEFT", self.menu, "TOPLEFT", 5, -5 - (index - 1) * 27)
                button:SetPoint("TOPRIGHT", self.menu, "TOPRIGHT", -5, -5 - (index - 1) * 27)
                button.text:SetText(selectedOption.label)
                button.text:SetTextColor(selected and 0.35 or 0.92,
                    selected and 1 or 0.92, selected and 0.42 or 0.92)
                button.check:SetShown(selected)
                button:SetBackdropColor(selected and 0.10 or 0.05, selected and 0.08 or 0.042,
                    selected and 0.025 or 0.032, 0.98)
                button:SetBackdropBorderColor(selected and COLORS.gold[1] or 0.25,
                    selected and COLORS.gold[2] or 0.21, selected and COLORS.gold[3] or 0.15, 0.9)
                button:SetScript("OnClick", function()
                    setValue(selectedOption.value)
                    dropdown:Refresh()
                    dropdown.menu:Hide()
                end)
                button:Show()
            end
            for index = #options + 1, #self.menu.buttons do self.menu.buttons[index]:Hide() end
        end

        dropdown:SetScript("OnClick", function(self)
            for _, other in ipairs(page.customDropdowns) do
                if other ~= self then other.menu:Hide() end
            end
            self:RefreshMenu()
            self.menu:ClearAllPoints()
            self.menu:SetPoint("TOPLEFT", self, "BOTTOMLEFT", 0, -2)
            self.menu:SetShown(not self.menu:IsShown())
            if self.menu:IsShown() then self.menu:Raise() end
        end)
        page.customDropdowns[#page.customDropdowns + 1] = dropdown
        return dropdown
    end

    local function makePersonalSlider(parent, width, minimum, maximum, step, lowText, highText)
        local slider = CreateFrame("Slider", nil, parent, "BackdropTemplate")
        slider:SetSize(width, 18)
        slider:SetOrientation("HORIZONTAL")
        slider:SetMinMaxValues(minimum, maximum)
        slider:SetValueStep(step)
        if slider.SetObeyStepOnDrag then slider:SetObeyStepOnDrag(true) end
        createBackdrop(slider, { 0.025, 0.022, 0.018, 0.99 }, { 0.46, 0.35, 0.18, 1 })
        slider.track = slider:CreateTexture(nil, "ARTWORK")
        slider.track:SetPoint("LEFT", slider, "LEFT", 7, 0)
        slider.track:SetPoint("RIGHT", slider, "RIGHT", -7, 0)
        slider.track:SetHeight(4)
        slider.track:SetColorTexture(0.22, 0.16, 0.07, 1)
        slider.fill = slider:CreateTexture(nil, "ARTWORK", nil, 1)
        slider.fill:SetPoint("LEFT", slider.track, "LEFT", 0, 0)
        slider.fill:SetHeight(4)
        slider.fill:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.95)
        slider:SetThumbTexture("Interface\\BUTTONS\\WHITE8X8")
        local thumb = slider:GetThumbTexture()
        if thumb then
            thumb:SetSize(12, 22)
            thumb:SetVertexColor(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 1)
        end
        slider.low = slider:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        slider.low:SetPoint("TOPLEFT", slider, "BOTTOMLEFT", 1, -4)
        slider.low:SetText(lowText)
        slider.high = slider:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        slider.high:SetPoint("TOPRIGHT", slider, "BOTTOMRIGHT", -1, -4)
        slider.high:SetText(highText)
        slider:HookScript("OnValueChanged", function(self, value)
            local fraction = maximum > minimum and (value - minimum) / (maximum - minimum) or 0
            self.fill:SetWidth(math.max(1, (width - 14) * math.max(0, math.min(1, fraction))))
        end)
        return slider
    end

    local windowCard = makeCard(windowSection, iRC:Text("PERSONAL_WINDOW_HEADER"))
    local startupRow = makeRow(windowCard, iRC:Text("PERSONAL_OPENING_PAGE"), iRC:Text("PERSONAL_OPENING_PAGE_DESC"))
    local startupDropdown = makePersonalDropdown(startupRow, 248, function()
        local options = { { value = DEFAULT_OPEN_LAST, label = getNavigationLabel(DEFAULT_OPEN_LAST) } }
        for _, item in ipairs(getOrderedNavigationItems()) do
            local tab = not item.header and frame.tabs[item.id]
            if tab and tab:IsShown() and not tab.unavailable then
                options[#options + 1] = { value = item.id, label = item.label }
            end
        end
        return options
    end, function()
        return iRC:GetSettings().mainPanelDefaultTab or DEFAULT_OPEN_LAST
    end, function(value)
        iRC:GetSettings().mainPanelDefaultTab = value
    end)
    startupDropdown:SetPoint("RIGHT", startupRow, "RIGHT", -12, 0)
    page.startupDropdown = startupDropdown

    local function makeSliderRow(card, label, description, minimum, maximum, step, lowText, highText)
        local row = makeRow(card, label, description, 80)
        local control = CreateFrame("Frame", nil, row)
        control:SetSize(248, 50)
        control:SetPoint("RIGHT", row, "RIGHT", -12, 0)
        local value = control:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        value:SetPoint("TOPRIGHT", 0, 0)
        value:SetTextColor(unpack(COLORS.gold))
        local slider = makePersonalSlider(control, 248, minimum, maximum, step, lowText, highText)
        slider:SetPoint("TOPLEFT", control, "TOPLEFT", 0, -17)
        return slider, value
    end

    local scaleSlider, scaleValue = makeSliderRow(windowCard, iRC:Text("IRC_MAIN_WINDOW_SCALE"),
        iRC:Text("IRC_MAIN_WINDOW_SCALE_DESC"), 0.6, 2.0, 0.05, "60%", "200%")
    local function applyScaleSliderValue()
        if page.refreshing then return end
        local value = scaleSlider.pendingValue
        if not value then return end
        scaleSlider.pendingValue = nil
        iRC:GetSettings().mainWindowScale = value
        frame:SetScale(value)
    end
    scaleSlider:SetScript("OnValueChanged", function(_, value)
        value = math.floor(value * 20 + 0.5) / 20
        scaleValue:SetText(math.floor(value * 100 + 0.5) .. "%")
        if page.refreshing then return end
        scaleSlider.pendingValue = value
        if not scaleSlider.dragging then applyScaleSliderValue() end
    end)
    scaleSlider:HookScript("OnMouseDown", function() scaleSlider.dragging = true end)
    local function finishScaleSliderDrag()
        scaleSlider.dragging = nil
        if C_Timer and C_Timer.After then C_Timer.After(0, applyScaleSliderValue)
        else applyScaleSliderValue() end
    end
    scaleSlider:HookScript("OnMouseUp", finishScaleSliderDrag)
    page.scaleSlider, page.scaleValue = scaleSlider, scaleValue
    function frame:RefreshScaleSettingControl()
        local scale = math.max(0.6, math.min(2, tonumber(iRC:GetSettings().mainWindowScale) or 1))
        local wasRefreshing = page.refreshing
        page.refreshing = true
        scaleSlider:SetValue(scale)
        scaleValue:SetText(math.floor(scale * 100 + 0.5) .. "%")
        page.refreshing = wasRefreshing
    end

    makeAction(windowCard, iRC:Text("PERSONAL_WINDOW_POSITION"), iRC:Text("IRC_MAIN_WINDOW_RESET_DESC"), iRC:Text("PERSONAL_CENTER_WINDOW"), function()
        frame:ClearAllPoints()
        frame:SetPoint("CENTER")
        iRC:Print(iRC:Text("MAIN_WINDOW_RESET_DONE"))
    end)

    local accessCard = makeCard(windowSection, iRC:Text("PERSONAL_ACCESS_HEADER"))
    makeToggle(accessCard, iRC:Text("PERSONAL_MINIMAP_BUTTON"), iRC:Text("PERSONAL_MINIMAP_BUTTON_DESC"),
        function() return not iRC:GetSettings().minimapButton.hide end,
        function(value)
            iRC:GetSettings().minimapButton.hide = not value
            if iRC.Minimap then iRC.Minimap:UpdateVisibility() end
        end)
    makeAction(accessCard, iRC:Text("PERSONAL_MENU_PAGES"), iRC:Text("PERSONAL_MENU_PAGES_DESC"), iRC:Text("PERSONAL_EDIT_MENU"), function()
        if frame.navigationEditor then
            frame.navigationEditor:Refresh()
            frame.navigationEditor:Show()
            frame.navigationEditor:Raise()
        end
    end)

    local chatCard = makeCard(chatSection, iRC:Text("PERSONAL_CHAT_HEADER"))
    makeToggle(chatCard, iRC:Text("PERSONAL_SHOW_MY_ICON"), iRC:Text("PERSONAL_SHOW_MY_ICON_DESC"),
        function() return not iRCCharDB or iRCCharDB.hideChatIcon ~= true end,
        function(value)
            if iRC.GuildAnnouncements then iRC.GuildAnnouncements:SetHidden(not value) end
        end)
    makeToggle(chatCard, iRC:Text("PERSONAL_SHOW_ICONS"), iRC:Text("PERSONAL_SHOW_ICONS_DESC"),
        function() return not iRCCharDB or iRCCharDB.hideAllChatIcons ~= true end,
        function(value)
            iRCCharDB = iRCCharDB or {}
            iRCCharDB.hideAllChatIcons = not value
        end)
    makeToggle(chatCard, iRC:Text("PERSONAL_LINKED_MAINS"), iRC:Text("PERSONAL_LINKED_MAINS_DESC"),
        function() return not iRCCharDB or iRCCharDB.showLinkedMainsInChat ~= false end,
        function(value)
            iRCCharDB = iRCCharDB or {}
            iRCCharDB.showLinkedMainsInChat = value and true or false
        end)

    local mapCard = makeCard(mapSection, iRC:Text("PERSONAL_MAP_HEADER"))
    if iRC.LayerDetectionUnavailable then
        makeRow(mapCard, iRC:Text("LAYER_PANEL_UNAVAILABLE"), iRC:Text("LAYER_PANEL_UNAVAILABLE_DESC"))
    else
        makeToggle(mapCard, iRC:Text("LAYER_PANEL_SHOW"), iRC:Text("PERSONAL_LAYER_PANEL_DESC"),
            function() return iRC:GetSettings().showLayerPanel == true end,
            function(value)
                if iRC.GuildMap then iRC.GuildMap:SetLayerPanelShown(value)
                else iRC:GetSettings().showLayerPanel = value and true or false end
            end)
    end
    local pinSlider, pinValue = makeSliderRow(mapCard, iRC:Text("GUILD_MAP_PIN_SIZE"),
        iRC:Text("PERSONAL_MAP_PIN_DESC"), 5, 15, 1, "5", "15")
    pinSlider:SetScript("OnValueChanged", function(_, value)
        value = math.floor(value + 0.5)
        pinValue:SetText(tostring(value))
        if page.refreshing then return end
        if iRC.GuildMap then iRC.GuildMap:SetPinSize(value) else iRC:GetSettings().guildMapPinSize = value end
    end)
    page.pinSlider, page.pinValue = pinSlider, pinValue

    local identityCard = makeCard(characterSection, iRC:Text("PERSONAL_MAIN_HEADER"))
    local mainRow = makeRow(identityCard, iRC:Text("PERSONAL_MAIN_CHARACTER"), iRC:Text("PERSONAL_MAIN_CHARACTER_DESC"))
    local mainDropdown = makePersonalDropdown(mainRow, 248, function()
        if iRC.Identity then iRC.Identity:RegisterCharacter(iRC:GetPlayerName()) end
        local options = {}
        for _, character in ipairs(iRC.Identity and iRC.Identity:GetCharacters() or {}) do
            options[#options + 1] = { value = character.name, label = iRC:FormatPlayerName(character.name) }
        end
        return options
    end, function()
        return iRC.Identity and iRC.Identity:GetMainName() or ""
    end, function(value)
        if iRC.Identity then iRC.Identity:SetMain(value) end
        UI:Refresh()
    end)
    mainDropdown:SetPoint("RIGHT", mainRow, "RIGHT", -12, 0)
    page.mainDropdown = mainDropdown

    local roleplayCard = makeCard(characterSection, iRC:Text("PERSONAL_SPEECH_HEADER"))
    local function addRoleplayToggle(label, description, settingKey, available)
        makeToggle(roleplayCard, label, description,
            function()
                local settings = iRC.Roleplay and iRC.Roleplay:GetPlayerSettings()
                return settings and settings[settingKey] == true
            end,
            function(value)
                local settings = iRC.Roleplay and iRC.Roleplay:GetPlayerSettings()
                if settings then settings[settingKey] = value and true or false end
            end, available)
    end
    addRoleplayToggle(iRC:Text("PERSONAL_TROLL_TALK"), iRC:Text("PERSONAL_TROLL_TALK_DESC"),
        "trollTalk", function() return iRC.Roleplay and iRC.Roleplay:IsTroll() end)
    addRoleplayToggle(iRC:Text("TAUREN_TALK_ENABLE"), iRC:Text("TAUREN_TALK_DESC"),
        "taurenTalk", function() return iRC.Roleplay and iRC.Roleplay:IsTauren() end)
    addRoleplayToggle(iRC:Text("NIGHT_ELF_TALK_ENABLE"), iRC:Text("NIGHT_ELF_TALK_DESC"),
        "nightElfTalk", function() return iRC.Roleplay and iRC.Roleplay:IsNightElf() end)
    addRoleplayToggle(iRC:Text("UNDEAD_SPEAK_ENABLE"), iRC:Text("UNDEAD_SPEAK_DESC"),
        "undeadSpeak", function() return iRC.Roleplay and iRC.Roleplay:IsUndead() end)
    makeRow(roleplayCard, iRC:Text("PERSONAL_SPEECH_UNAVAILABLE"), iRC:Text("PERSONAL_SPEECH_UNAVAILABLE_DESC"), 58, function()
        return not iRC.Roleplay or not (iRC.Roleplay:IsTroll() or iRC.Roleplay:IsTauren()
            or iRC.Roleplay:IsNightElf() or iRC.Roleplay:IsUndead())
    end)

    page:HookScript("OnHide", function(self)
        for _, dropdown in ipairs(self.customDropdowns or {}) do dropdown.menu:Hide() end
    end)
    page:Hide()
    frame.personalSettings = page
    return page
end

local function updatePersonalSettings(frame)
    local page = ensurePersonalSettings(frame)
    for _, row in ipairs(frame.memberRows or {}) do row:Hide() end
    for _, card in ipairs(frame.raceCards or {}) do card:Hide() end
    for _, section in pairs(frame.factionSections or {}) do section:Hide() end
    page.refreshing = true
    if iRC.Identity then iRC.Identity:RegisterCharacter(iRC:GetPlayerName()) end
    page.mainDropdown:Refresh()
    local defaultTab = iRC:GetSettings().mainPanelDefaultTab or DEFAULT_OPEN_LAST
    if not getNavigationLabel(defaultTab) then
        defaultTab = DEFAULT_OPEN_LAST
        iRC:GetSettings().mainPanelDefaultTab = defaultTab
    end
    page.startupDropdown:Refresh()
    for _, control in ipairs(page.controls) do control:Refresh() end
    local pinSize = math.max(5, math.min(15, math.floor(tonumber(iRC:GetSettings().guildMapPinSize) or 12)))
    page.pinSlider:SetValue(pinSize)
    page.pinValue:SetText(tostring(pinSize))
    local scale = math.max(0.6, math.min(2, tonumber(iRC:GetSettings().mainWindowScale) or 1))
    page.scaleSlider:SetValue(scale)
    page.scaleValue:SetText(math.floor(scale * 100 + 0.5) .. "%")
    page.refreshing = nil
    page:ShowSection(page.activeSection or "window")
    page:Show()
    frame.scrollContent:SetHeight(page:GetHeight())
    frame.contentTitle:SetText(iRC:Text("PERSONAL_SETTINGS_TITLE"))
    frame.contentSubtitle:SetText(iRC:Text("PERSONAL_SETTINGS_DESC"))
end

function UI:ConfirmDisableGuildConnection()
    local frame = self:Create()
    frame.disableConfirm:Show()
    frame.disableConfirm:Raise()
end

-- Guild-member list ---------------------------------------------------------

function UI:RenderMemberRows()
    local frame = self.frame
    if not frame or frame.category ~= "Guild Members" then return end
    local profiles = frame.memberData or {}
    local first = math.floor((frame.scroll:GetVerticalScroll() or 0) / GUILD_MEMBER_ROW_SPACING) + 1
    local scrollHeight = frame.scroll:GetHeight() or 0
    if scrollHeight < 1 then scrollHeight = 480 end
    local visible = math.max(0, math.min(#profiles - first + 1,
        math.ceil(scrollHeight / GUILD_MEMBER_ROW_SPACING) + 1))
    for slot = 1, visible do
        local index, profile = first + slot - 1, profiles[first + slot - 1]
        local row = frame.memberRows[slot]
        if not row then
            row = makeMemberRow(frame.scrollContent, index)
            frame.memberRows[slot] = row
        end
        setMemberRowDensity(row, false)
        row:SetHeight(GUILD_MEMBER_ROW_HEIGHT)
        row:SetBackdropColor(0.075, 0.062, 0.043, index % 2 == 0 and 0.60 or 0.28)
        row:SetBackdropBorderColor(0, 0, 0, 0)
        if not row.memberDivider then
            row.memberDivider = row:CreateTexture(nil, "BACKGROUND")
            row.memberDivider:SetPoint("BOTTOMLEFT", 10, 0)
            row.memberDivider:SetPoint("BOTTOMRIGHT", -10, 0)
            row.memberDivider:SetHeight(1)
            row.memberDivider:SetColorTexture(1, 0.72, 0.22, 0.12)
        end
        row.memberDivider:Show()
        row:ClearAllPoints()
        row:SetAlpha(1)
        row:SetPoint("TOPLEFT", frame.scrollContent, "TOPLEFT", 0,
            -((index - 1) * GUILD_MEMBER_ROW_SPACING))
        row:SetPoint("TOPRIGHT", frame.scrollContent, "TOPRIGHT", 0,
            -((index - 1) * GUILD_MEMBER_ROW_SPACING))
        local memberTag, tagColor
        local identityLabel = iRC.Identity and iRC.Identity:GetIdentityLabel(profile.name)
        row.name:SetFontObject(GameFontHighlight)
        if iRC:IsOfficialHardcoreRealm() and profile.dead == true then
            memberTag, tagColor = "Dead", { 1.00, 0.50, 0.50 }
        elseif iRC.Identity and iRC.Identity:IsPersonalBank(profile.name) then
            memberTag, tagColor = "Personal Bank", { 0.40, 0.80, 1.00 }
        elseif identityLabel == "Main" then
            memberTag, tagColor = "Main", { 0.30, 1.00, 0.35 }
        elseif identityLabel then
            memberTag, tagColor = "Alt", { 0.70, 0.55, 1.00 }
        elseif profile.selfFound == true then
            memberTag, tagColor = "Self-Found", { 1.00, 0.55, 0.55 }
        elseif iRC:IsGuildFoundProgressionApplicable(profile.level, profile.selfFound)
            and profile.raceLockedStatus and profile.raceLockedStatus.verified == true then
            memberTag, tagColor = "Guild-Found", { 0.30, 1, 0.35 }
        end
        row.name:SetText(iRC:FormatPlayerName(profile.name))
        row.name:SetWordWrap(false)
        row.name:ClearAllPoints()
        row.name:SetPoint("TOPLEFT", 12, -4)
        row.onlineTag:ClearAllPoints()
        row.onlineTag:SetPoint("TOPRIGHT", row, "TOPRIGHT", -12, -5)
        row.onlineTag:SetWidth(130)
        row.onlineTag:SetWordWrap(false)
        if profile.online == true then
            local hasLiveIRC = profile.verification
                and iRC:IsLiveAddonState(profile.verification.state)
            row.onlineTag:SetText(hasLiveIRC and "ONLINE  |  iRC" or "ONLINE")
            row.onlineTag:SetTextColor(0.30, 1, 0.35)
        else
            local days = tonumber(profile.lastOnlineDays)
            row.onlineTag:SetText(days and ("OFFLINE  ·  " .. tostring(math.floor(days + 0.5)) .. "d") or "OFFLINE")
            row.onlineTag:SetTextColor(0.58, 0.58, 0.58)
        end
        row.onlineTag:Show()
        row.tag:ClearAllPoints()
        row.tag:SetPoint("LEFT", row.name, "RIGHT", 8, 0)
        row.tag:SetText(memberTag and ("[" .. memberTag .. "]") or "")
        row.tag:SetWordWrap(false)
        if tagColor then row.tag:SetTextColor(tagColor[1], tagColor[2], tagColor[3]) end
        row.tag:SetShown(memberTag ~= nil)
        -- Reserve the status column before sizing a long full name and tag.
        local nameWidth = row.name.GetUnboundedStringWidth and row.name:GetUnboundedStringWidth() or row.name:GetStringWidth()
        row.name:SetWidth(math.max(40, math.min(300, nameWidth + 3,
            (row:GetWidth() or 600) - 166 - (memberTag and row.tag:GetStringWidth() + 8 or 0))))
        local classFile = tostring(profile.classFile or profile.class or "UNKNOWN"):upper()
        local classColor = (RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]) or FALLBACK_CLASS_COLORS[classFile]
        if classColor then
            row.name:SetTextColor(classColor.r or classColor[1], classColor.g or classColor[2], classColor.b or classColor[3])
        else
            row.name:SetTextColor(unpack(COLORS.gold))
        end
        row.detail:ClearAllPoints()
        row.detail:SetPoint("TOPLEFT", row, "TOPLEFT", 12, -20)
        row.detail:SetWordWrap(false)
        local level = tonumber(profile.level) or 1
        local race = tostring(profile.race or "Unknown")
        local raceKey = race:upper():gsub("[^A-Z]", "")
        if raceKey == "UNDEAD" then raceKey = "SCOURGE" end
        local raceLabel = RACE_LABELS[raceKey] or race
        local classLabel = iRC:GetClassDisplayName(classFile)
        local rankName = type(profile.rankName) == "string" and profile.rankName ~= "" and profile.rankName or nil
        local characterDetail = "Level " .. level .. " · " .. raceLabel .. " " .. classLabel
            .. (rankName and " · " .. rankName or "")
        local coloredDetail = "Level " .. memberColoredText(level, memberProgressColor(level, 60))
            .. (rankName and " · " .. memberColoredText(rankName, COLORS.parchment) or "")
        row.detail:SetText(coloredDetail)
        row.identityDetail:ClearAllPoints()
        row.identityDetail:SetPoint("TOPRIGHT", row, "TOPRIGHT", -12, -20)
        row.identityDetail:SetWidth(180)
        row.identityDetail:SetWordWrap(false)
        if identityLabel and identityLabel ~= "Main" then
            row.detail:SetPoint("TOPRIGHT", row.identityDetail, "TOPLEFT", -12, 0)
            local mainName = iRC.Identity:GetMainCharacterName(profile.name)
            row.identityDetail:SetText(mainName and "Main: " .. iRC:FormatPlayerName(mainName) or identityLabel)
            row.identityDetail:SetTextColor(0.58, 0.58, 0.58)
            row.identityDetail:Show()
        else
            row.detail:SetPoint("TOPRIGHT", row, "TOPRIGHT", -12, -20)
            row.identityDetail:Hide()
        end
        row.profileName = profile.name
        local professionData = profile.professionData
        local professionNames, coloredProfessions, knownRecipes = {}, {}, 0
        local professionHints = rosterProfessionHints(profile, professionData and professionData.skills)
        local hintIDs = {}
        for _, option in ipairs(professionHints) do hintIDs[option[1]] = true end
        for _, option in ipairs(iRC.Professions:GetOptions()) do
            local rank = professionData and professionData.skills and professionData.skills[option[1]]
            if rank then
                professionNames[#professionNames + 1] = option[2] .. " " .. rank
                coloredProfessions[#coloredProfessions + 1] = option[2] .. " "
                    .. memberColoredText(rank, memberProgressColor(rank, 300))
                local recipes = professionData.recipes and professionData.recipes[option[1]]
                if type(recipes) == "table" then knownRecipes = knownRecipes + #recipes end
            elseif hintIDs[option[1]] then
                professionNames[#professionNames + 1] = option[2] .. " (skill unavailable)"
                coloredProfessions[#coloredProfessions + 1] = option[2]
            end
        end
        if #professionNames > 0 then
            row.detail:SetText(coloredDetail .. " | " .. table.concat(coloredProfessions, ", "))
        end
        row:SetScript("OnClick", nil)
        row:SetScript("OnEnter", function(self)
            if not GameTooltip then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(iRC:FormatPlayerName(profile.name), 1, 0.82, 0)
            GameTooltip:AddLine(characterDetail, 0.75, 0.75, 0.75)
            if profile.rankName and profile.rankName ~= "" then
                GameTooltip:AddLine("Guild rank: " .. profile.rankName, 0.85, 0.85, 0.85)
            end
            if identityLabel then GameTooltip:AddLine(identityLabel == "Main" and "Main character" or identityLabel, 0.8, 0.7, 1, true) end
            if profile.online then
                local liveIRC = profile.verification and iRC:IsLiveAddonState(profile.verification.state)
                local status = liveIRC and ("Online | iRC" .. (profile.addonVersion and " v" .. profile.addonVersion or "")) or "Online"
                GameTooltip:AddLine(status, 0.30, 1, 0.35)
            else
                local days = tonumber(profile.lastOnlineDays)
                local lastOnline = "Last online unknown"
                if days and days >= 0 then
                    local fullDays, hours = math.floor(days), math.floor(days * 24) % 24
                    lastOnline = fullDays > 0 and (fullDays .. "d " .. hours .. "h ago")
                        or hours > 0 and (hours .. "h ago") or "Less than an hour ago"
                end
                GameTooltip:AddLine("Offline | " .. lastOnline, 0.65, 0.65, 0.65)
            end
            GameTooltip:AddLine(" ")
            if #professionNames > 0 then
                GameTooltip:AddLine(table.concat(professionNames, ", "), 0.85, 0.85, 0.85, true)
                if knownRecipes > 0 then GameTooltip:AddLine("Known recipes: " .. knownRecipes, 0.65, 0.65, 0.65) end
                if #professionHints > 0 then
                    GameTooltip:AddLine("Guild roster confirms the profession, but its reported skill is unreliable.",
                        0.65, 0.65, 0.65, true)
                end
            else
                GameTooltip:AddLine("No profession data available.", 0.65, 0.65, 0.65)
            end
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("Left-click for profile and recipes.", 1, 0.72, 0.22)
            GameTooltip:AddLine("Right-click for member options.", 1, 0.72, 0.22)
            GameTooltip:Show()
        end)
        row:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
        row:SetScript("OnClick", function(clickedRow, mouseButton)
            if mouseButton == "LeftButton" then
                frame.showMemberProfile(profile)
                return
            end
            if mouseButton ~= "RightButton" then return end
            local menu = frame.memberMenu
            menu.profile = profile
            menu.title:SetText(iRC:FormatPlayerName(profile.name))
            local registered = iRC.Identity and iRC.Identity:IsPersonalCharacter(profile.name)
            local isMain = registered and iRC.Identity:GetMainName() == iRC:FormatPlayerName(profile.name)
            local personalBank = registered and iRC.Identity:IsPersonalBank(profile.name)
            menu.altMenu.bank.text:SetText(personalBank and "Remove Personal Bank Alt" or "Set as Personal Bank Alt")
            frame.styleMemberMenuButton(menu.view, "detail", true)
            frame.styleMemberMenuButton(menu.whisper, "contact", true)
            frame.styleMemberMenuButton(menu.alts, "character", true)
            frame.styleMemberMenuButton(menu.altMenu.add, "character", not registered)
            frame.styleMemberMenuButton(menu.altMenu.main, "detail", not isMain)
            frame.styleMemberMenuButton(menu.altMenu.bank, "bank", not isMain)
            frame.styleMemberMenuButton(menu.altMenu.remove, "danger", registered and not isMain)
            local canManageIdentity = iRC:IsTestAdmin() == true or iRC:IsGuildMaster() == true
                or (iRC:IsGuildConnectionActive() == true and iRC:HasGuildPermission("identity") == true)
            menu.identityLabel:SetShown(canManageIdentity)
            menu.assignAlt:SetShown(canManageIdentity)
            menu.clearIdentity:SetShown(canManageIdentity)
            if canManageIdentity then
                local managedAssignment = iRC.Identity and iRC.Identity:GetManagedAssignment(profile.name)
                frame.styleMemberMenuButton(menu.assignAlt, "character", true)
                frame.styleMemberMenuButton(menu.clearIdentity, "danger", managedAssignment ~= nil)
            end
            menu.altMenu:Hide()
            local showNotes = iRC.MemberNotes and iRC.MemberNotes:CanView()
            menu.notes:SetShown(showNotes)
            local shift = showNotes and 34 or 0
            menu.altMenu:ClearAllPoints()
            menu.altMenu:SetPoint("TOPLEFT", menu, "TOPRIGHT", 3, -149 - shift)
            for _, anchor in ipairs({ {menu.contactLabel, 18, 96}, {menu.whisper, 16, 112},
                {menu.characterLabel, 18, 149}, {menu.alts, 16, 165},
                {menu.identityLabel, 18, 202}, {menu.assignAlt, 16, 218} }) do
                anchor[1]:ClearAllPoints()
                anchor[1]:SetPoint("TOPLEFT", menu, "TOPLEFT", anchor[2], -anchor[3] - shift)
            end
            menu:SetHeight((canManageIdentity and 260 or 214) + shift)
            local cursorX, cursorY = GetCursorPosition()
            menu:ClearAllPoints()
            -- Match the Verification popup: convert physical cursor pixels to
            -- this scaled menu's coordinate space before anchoring to UIParent.
            local menuScale = menu:GetEffectiveScale()
            if not menuScale or menuScale <= 0 then menuScale = UIParent:GetEffectiveScale() or 1 end
            menu:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", cursorX / menuScale, cursorY / menuScale)
            menu:Show()
            menu:Raise()
        end)
        row:Show()
    end
    for slot = visible + 1, #frame.memberRows do frame.memberRows[slot]:Hide() end
end

local function memberManagementRowClick(row, button)
    if button ~= "LeftButton" or not row.managementMember or not row.managementEnabled then return end
    local frame = UI.frame
    if not frame then return end
    if row.managementAction == "notes" then
        if iRC.MemberNotes and iRC.MemberNotes.UI then iRC.MemberNotes.UI:Open(row.managementMember.name, row.managementMember.noteID) end
    elseif row.managementAction == "rank" then
        if frame.rankMemberMenu then
            frame.rankMemberMenu:Open(row.managementMember, row, row.managementCanPromote,
                row.managementCanDemote, row.managementPreviewPromote, row.managementPreviewDemote)
        end
    elseif row.managementAction == "inactive" or row.managementAction == "specific" then
        frame:OpenMemberRemoval(row.managementMember, row.managementAction)
    end
end

-- Member-management lists ---------------------------------------------------

function UI:RenderMemberManagementRows()
    local frame = self.frame
    if not frame or frame.category ~= "Member Management" then return end
    local entries = frame.memberManagementData or {}
    local renderer = frame.memberManagementRowRenderer
    if type(renderer) ~= "function" then return end
    local first = math.floor((frame.scroll:GetVerticalScroll() or 0) / MEMBER_MANAGEMENT_ROW_SPACING) + 1
    local scrollHeight = frame.scroll:GetHeight() or 0
    if scrollHeight < 1 then scrollHeight = 480 end
    local visible = math.max(0, math.min(#entries - first + 1,
        math.ceil(scrollHeight / MEMBER_MANAGEMENT_ROW_SPACING) + 1))
    for slot = 1, visible do
        local index = first + slot - 1
        local row = frame.memberRows[slot]
        if not row then
            row = makeMemberRow(frame.scrollContent, slot)
            frame.memberRows[slot] = row
        end
        setMemberRowDensity(row, false)
        prepareRankCard(row)
        row:SetHeight(MEMBER_MANAGEMENT_ROW_HEIGHT)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", frame.scrollContent, "TOPLEFT", 0,
            -((index - 1) * MEMBER_MANAGEMENT_ROW_SPACING))
        row:SetPoint("TOPRIGHT", frame.scrollContent, "TOPRIGHT", 0,
            -((index - 1) * MEMBER_MANAGEMENT_ROW_SPACING))
        row:SetBackdropColor(0.035, 0.031, 0.027, 0.98)
        row:SetBackdropBorderColor(0.30, 0.25, 0.17, 0.95)
        renderer(row, entries[index], index)
        row:SetScript("OnClick", memberManagementRowClick)
        row:Show()
    end
    for slot = visible + 1, #frame.memberRows do
        frame.memberRows[slot]:SetAlpha(1)
        frame.memberRows[slot]:Hide()
    end
end

local function setMemberManagementRows(frame, entries, renderer)
    frame.memberManagementData = entries
    frame.memberManagementRowRenderer = renderer
    frame.scrollContent:SetHeight(math.max(1, #entries * MEMBER_MANAGEMENT_ROW_SPACING))
    local maximum = math.max(0, #entries * MEMBER_MANAGEMENT_ROW_SPACING - (frame.scroll:GetHeight() or 0))
    if (frame.scroll:GetVerticalScroll() or 0) > maximum then frame.scroll:SetVerticalScroll(maximum) end
    UI:RenderMemberManagementRows()
end

local function updateMemberNotesOverview(frame)
    for _, card in ipairs(frame.raceCards) do card:Hide() end
    for _, section in pairs(frame.factionSections) do section:Hide() end
    local notes = iRC.MemberNotes
    local records, query = {}, frame.memberKickSearch:GetText():lower()
    for _, record in ipairs(notes and notes:GetRecords() or {}) do
        if query == "" or (iRC:FormatInviteContactName(record.member) .. " " .. record.title):lower():find(query, 1, true) then records[#records + 1] = record end
    end
    setMemberManagementRows(frame, records, function(row, record)
        row.name:ClearAllPoints()
        row.name:SetPoint("TOPLEFT", 18, -6)
        row.name:SetWidth(270)
        row.name:SetText(iRC:FormatInviteContactName(record.member))
        row.name:SetTextColor(unpack(COLORS.gold))
        row.rankAccent:SetColorTexture(unpack(record.strike and record.status == "ACTIVE" and COLORS.red or COLORS.gold))
        row.rankIdentity:Hide()
        row.onlineTag:Hide()
        row.tag:ClearAllPoints()
        row.tag:SetPoint("TOPRIGHT", -14, -6)
        row.tag:SetText(record.strike and (record.status == "ACTIVE" and "Active strike" or record.status == "RESOLVED" and "Resolved strike" or "Revoked strike") or "Note")
        row.tag:SetTextColor(unpack(record.strike and record.status == "ACTIVE" and COLORS.red or COLORS.gray))
        row.tag:Show()
        row.detail:ClearAllPoints()
        row.detail:SetPoint("BOTTOMLEFT", 18, 7)
        row.detail:SetPoint("RIGHT", -18, 0)
        row.detail:SetText(record.title:gsub("|", "||") .. "  ·  " .. date("%d %b %Y", record.at))
        row.rankActions:Hide()
        row.managementAction, row.managementEnabled = "notes", true
        row.managementMember = { name = record.member, noteID = record.noteID }
        row:SetScript("OnEnter", nil); row:SetScript("OnLeave", nil)
    end)
    frame.contentTitle:SetText("Member Notes")
    frame.contentSubtitle:SetText(#records .. " notes · Open a note to read its history or manage strikes.")
end

applyMemberSearch = function(frame)
    local profiles = {}
    local searchedKey, mainKey
    local onlineFilter = frame.memberOnlineFilter or "ALL"
    for _, profile in ipairs(frame.allMemberData or {}) do
        if onlineFilter == "ALL" or (onlineFilter == "ONLINE" and profile.online)
            or (onlineFilter == "OFFLINE" and not profile.online) then
            profiles[#profiles + 1] = profile
        end
    end
    local selection = frame.memberSearchSelection
    local query = frame.memberProfessionSearch.edit:GetText():lower():gsub("^%s+", ""):gsub("%s+$", "")
    if selection or query ~= "" then
        local members = {}
        if selection then
            for profile in pairs(selection.members) do members[profile] = true end
        else
            for _, entry in ipairs(frame.memberSearchIndex or {}) do
                if entry.lower:find(query, 1, true) then
                    for profile in pairs(entry.members) do members[profile] = true end
                end
            end
        end
        local filtered = {}
        for _, profile in ipairs(profiles) do
            if members[profile] then filtered[#filtered + 1] = profile end
        end
        profiles = filtered
        local searchedLabel = selection and selection.kind == "name" and selection.label or query
        if searchedLabel and searchedLabel ~= "" and iRC.Identity then
            for _, profile in ipairs(profiles) do
                local display = iRC:FormatPlayerName(profile.name)
                if display:lower() == tostring(searchedLabel):lower()
                    or (not selection and display:lower():find(query, 1, true)) then
                    searchedKey = iRC:NormalizeName(profile.name)
                    local mainName = iRC.Identity:GetMainCharacterName(profile.name)
                    mainKey = mainName and iRC:NormalizeName(mainName) or searchedKey
                    break
                end
            end
        end
    end
    sortMemberProfiles(profiles, frame.memberSortKey, mainKey, searchedKey)
    frame.memberData = profiles
    frame.scrollContent:SetHeight(math.max(1, #profiles * GUILD_MEMBER_ROW_SPACING))
    frame.scroll:SetVerticalScroll(0)
    UI:RenderMemberRows()
end

local function updateMemberRows(frame)
    -- Index the current roster once per refresh; typing only filters these rows.
    local profiles = iRC:GetGuildRosterRows()
    local entries, byKey, profilesByName = {}, {}, {}
    local function add(kind, label, profile)
        if not label or label == "" then return end
        local key = kind .. ":" .. label:lower()
        local entry = byKey[key]
        if not entry then
            entry = { kind = kind, label = label, lower = label:lower(), members = {} }
            byKey[key] = entry
            entries[#entries + 1] = entry
        end
        entry.members[profile] = true
    end
    for _, profile in ipairs(profiles) do
        profilesByName[iRC:NormalizeName(profile.name)] = profile
    end
    for _, profile in ipairs(profiles) do
        local linkedNames = iRC.Identity and iRC.Identity:GetLinkedCharacters(profile.name) or {}
        if #linkedNames == 0 then
            add("name", iRC:FormatPlayerName(profile.name), profile)
        else
            -- Every character name in an identity group points at every group
            -- member currently in the roster. Searching a main therefore also
            -- finds its Alts and Personal Bank Alts, and vice versa.
            local linkedProfiles = {}
            for _, linkedName in ipairs(linkedNames) do
                local linkedProfile = profilesByName[iRC:NormalizeName(linkedName)]
                if linkedProfile then linkedProfiles[#linkedProfiles + 1] = linkedProfile end
            end
            for _, linkedName in ipairs(linkedNames) do
                local displayName = iRC:FormatPlayerName(linkedName)
                for _, linkedProfile in ipairs(linkedProfiles) do add("name", displayName, linkedProfile) end
            end
        end
        local data = profile.professionData
        if data then
            for _, option in ipairs(iRC.Professions:GetOptions()) do
                if data.skills and data.skills[option[1]] then add("profession", option[2], profile) end
            end
            for _, recipes in pairs(data.recipes or {}) do
                for _, recipe in ipairs(recipes) do
                    if type(recipe) == "string" then
                        local name = recipe:sub(1, 1) == "S" and iRC:GetSpellName(tonumber(recipe:sub(2))) or recipe:sub(2)
                        add("recipe", name, profile)
                    end
                end
            end
        end
        for _, option in ipairs(rosterProfessionHints(profile, data and data.skills)) do
            add("profession", option[2], profile)
        end
    end
    frame.allMemberData, frame.memberSearchIndex = profiles, entries
    -- A selected suggestion may have been rebuilt with new roster data.
    local selection = frame.memberSearchSelection
    if selection then frame.memberSearchSelection = byKey[selection.kind .. ":" .. selection.lower] end
    for _, card in ipairs(frame.raceCards) do card:Hide() end
    for _, section in pairs(frame.factionSections) do section:Hide() end
    applyMemberSearch(frame)
    updateMemberSuggestions(frame)
    frame.contentTitle:SetText("Guild Members")
    frame.contentSubtitle:SetText(tostring(#profiles) .. " members · Search names, linked alts, professions and recipes.")
end

-- Character progress from the Legacy challenge categories -----------------

local PROGRESS_ROW_SPACING = 45
local PROGRESS_PODIUM_HEIGHT = 178
local PROGRESS_PLACES = {
    { anchor = "BOTTOM", height = 166, color = { 0.96, 0.74, 0.33, 1 } },
    { anchor = "BOTTOMLEFT", height = 147, color = { 0.72, 0.82, 0.91, 1 } },
    { anchor = "BOTTOMRIGHT", height = 147, color = { 0.81, 0.56, 0.38, 1 } },
}

local function setProgressIcon(texture, class, achievementIcon)
    local coords = class and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[class]
    if achievementIcon then
        texture:SetTexture(achievementIcon)
        texture:SetTexCoord(0.06, 0.94, 0.06, 0.94)
    elseif coords then
        texture:SetTexture("Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES")
        texture:SetTexCoord(unpack(coords))
    else
        texture:SetTexture(CLASS_ICONS[class] or NO_DATA_ICON)
        texture:SetTexCoord(0.06, 0.94, 0.06, 0.94)
    end
end

local function setProgressEntryHandlers(button, frame)
    button:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    button:SetScript("OnClick", function(self)
        if self.entry and self.entry.kind == "member" then
            if GameTooltip then GameTooltip:Hide() end
            frame.progressSelectedName = self.entry.name
            frame.scroll:SetVerticalScroll(0)
            UI:Refresh()
        end
    end)
    button:SetScript("OnEnter", function(self)
        local entry = self.entry
        if not GameTooltip or not entry then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(entry.label)
        GameTooltip:AddLine(entry.detail or entry.status, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
end

local function makeProgressPlace(podium, frame, rank, place)
    local card = CreateFrame("Button", nil, podium, "BackdropTemplate")
    card:SetHeight(place.height)
    createBackdrop(card, { 0.055, 0.063, 0.078, 0.98 }, place.color)
    setProgressEntryHandlers(card, frame)

    local crest = card:CreateTexture(nil, "BACKGROUND")
    crest:SetPoint("TOPLEFT", 5, -4)
    crest:SetPoint("TOPRIGHT", -5, -4)
    crest:SetHeight(3)
    crest:SetColorTexture(unpack(place.color))

    local number = card:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    number:SetPoint("TOPLEFT", 13, -12)
    number:SetText(rank)
    number:SetTextColor(unpack(place.color))

    card.icon = card:CreateTexture(nil, "ARTWORK")
    local iconSize = rank == 1 and 61 or 50
    card.icon:SetSize(iconSize, iconSize)
    card.icon:SetPoint("CENTER", card, "CENTER", 0, 15)

    local base = card:CreateTexture(nil, "BORDER")
    base:SetPoint("BOTTOMLEFT", 4, 4)
    base:SetPoint("BOTTOMRIGHT", -4, 4)
    base:SetHeight(49)
    base:SetColorTexture(0.035, 0.038, 0.049, 0.97)

    card.name = card:CreateFontString(nil, "OVERLAY", rank == 1 and "GameFontNormalLarge" or "GameFontHighlight")
    card.name:SetPoint("BOTTOMLEFT", 10, 28)
    card.name:SetPoint("BOTTOMRIGHT", -10, 28)
    card.name:SetJustifyH("CENTER")
    card.name:SetWordWrap(false)
    card.status = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    card.status:SetPoint("BOTTOMLEFT", 10, 10)
    card.status:SetPoint("BOTTOMRIGHT", -10, 10)
    card.status:SetJustifyH("CENTER")
    card.status:SetWordWrap(false)
    card.status:SetTextColor(unpack(place.color))
    return card
end

local function progressModelUnits()
    local units = {}
    local function remember(unit)
        if UnitIsVisible then
            local ok, visible = pcall(UnitIsVisible, unit)
            if not ok or iRC:IsSecretValue(visible) or not visible then return end
        end
        local ok, value = pcall(UnitName, unit)
        local name = ok and iRC:NormalizeName(value) or ""
        if name ~= "" then units[name] = unit end
    end
    local inRaid = IsInRaid and IsInRaid()
    if not iRC:IsSecretValue(inRaid) then
        local ok, count = pcall(inRaid and GetNumGroupMembers or GetNumSubgroupMembers)
        if ok and not iRC:IsSecretValue(count) and type(count) == "number" then
            local prefix = inRaid and "raid" or "party"
            for index = 1, count do remember(prefix .. index) end
        end
    end
    remember("player")
    return units
end

local function setProgressModel(card, unit)
    if unit and not card.model and not card.modelUnavailable then
        local ok, model = pcall(CreateFrame, "PlayerModel", nil, card)
        if ok and model and model.SetUnit then
            model:SetPoint("TOPLEFT", 16, -14)
            model:SetPoint("BOTTOMRIGHT", -16, 51)
            model:EnableMouse(false)
            -- The podium can still be hidden while returning from character details.
            if model.SetKeepModelOnHide then pcall(model.SetKeepModelOnHide, model, true) end
            if model.SetPortraitZoom then pcall(model.SetPortraitZoom, model, 0.55) end
            card.model = model
        else
            if ok and model then model:Hide() end
            card.modelUnavailable = true
        end
    end
    if card.model and (card.modelUnit ~= unit or card.modelName ~= card.entry.key) then
        local ok, result = false, false
        if unit then ok, result = pcall(card.model.SetUnit, card.model, unit) end
        card.modelUnit = ok and result ~= false and unit or nil
        card.modelName = card.entry.key
    end
    if card.model then card.model:SetShown(card.modelUnit ~= nil) end
    card.icon:SetShown(card.modelUnit == nil)
end

local function updateProgressPodium(frame, entries, selected)
    local count = 0
    if not selected then
        for rank = 1, math.min(#PROGRESS_PLACES, #entries) do
            local entry = entries[rank]
            if entry.earnedCount == 0 and (entry.pvpRank or 0) == 0 then break end
            count = rank
        end
    end
    if count == 0 then
        if frame.progressPodium then frame.progressPodium:Hide() end
        return 0
    end
    local podium = frame.progressPodium
    if not podium then
        podium = CreateFrame("Frame", nil, frame.scrollContent)
        podium:SetPoint("TOPLEFT", 0, 0)
        podium:SetPoint("TOPRIGHT", 0, 0)
        podium:SetHeight(PROGRESS_PODIUM_HEIGHT)
        podium.cards = {}
        frame.progressPodium = podium
    end
    local units = progressModelUnits()
    local width = frame.scrollContent:GetWidth()
    local sideWidth = math.floor((width - 22) * 0.30)
    for rank, place in ipairs(PROGRESS_PLACES) do
        local card = podium.cards[rank]
        if rank <= count then
            if not card then
                card = makeProgressPlace(podium, frame, rank, place)
                podium.cards[rank] = card
            end
            local entry = entries[rank]
            card.entry = entry
            card:SetWidth(rank == 1 and math.min(width - 2 * sideWidth - 22, 240) or sideWidth)
            card:ClearAllPoints()
            card:SetPoint(place.anchor, podium, place.anchor, 0, 0)
            card.name:SetText(entry.label)
            card.status:SetText(entry.status)
            setProgressIcon(card.icon, entry.class)
            setProgressModel(card, units[entry.key])
            card:Show()
        elseif card then
            card:Hide()
        end
    end
    podium:Show()
    return PROGRESS_PODIUM_HEIGHT + 12
end

function UI:RenderProgressRows()
    local frame = self.frame
    if not frame or frame.category ~= "Progress" then return end
    local entries = frame.progressEntries or {}
    local offset = frame.progressRowsTop or 0
    local scroll = frame.scroll:GetVerticalScroll() or 0
    local first = math.floor(math.max(0, scroll - offset) / PROGRESS_ROW_SPACING) + 1
    local height = frame.scroll:GetHeight() - math.max(0, offset - scroll)
    local visible = height > 0 and math.max(0, math.min(#entries - first + 1,
        math.ceil(height / PROGRESS_ROW_SPACING) + 1)) or 0
    for slot = 1, visible do
        local index = first + slot - 1
        local entry = entries[index]
        local row = frame.progressRows[slot]
        if not row then
            row = CreateFrame("Button", nil, frame.scrollContent, "BackdropTemplate")
            createBackdrop(row, { 0.045, 0.048, 0.06, 0.75 }, { 0.22, 0.25, 0.29, 0.85 })
            row.icon = row:CreateTexture(nil, "ARTWORK")
            row.icon:SetSize(25, 25)
            row.icon:SetPoint("LEFT", 11, 0)
            row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            row.name:SetPoint("LEFT", row.icon, "RIGHT", 10, 0)
            row.name:SetPoint("RIGHT", row, "RIGHT", -174, 0)
            row.name:SetJustifyH("LEFT")
            row.name:SetWordWrap(false)
            row.status = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.status:SetPoint("RIGHT", -12, 0)
            row.status:SetWidth(154)
            row.status:SetJustifyH("RIGHT")
            row.status:SetWordWrap(false)
            setProgressEntryHandlers(row, frame)
            frame.progressRows[slot] = row
        end
        row.entry = entry
        row:SetHeight(40)
        row:ClearAllPoints()
        local top = offset + (index - 1) * PROGRESS_ROW_SPACING
        row:SetPoint("TOPLEFT", frame.scrollContent, "TOPLEFT", 0, -top)
        row:SetPoint("TOPRIGHT", frame.scrollContent, "TOPRIGHT", 0, -top)
        row:SetBackdropColor(0.045, 0.048, 0.06, index % 2 == 0 and 0.85 or 0.55)
        setProgressIcon(row.icon, entry.class, entry.icon)
        local classColor = RAID_CLASS_COLORS and RAID_CLASS_COLORS[entry.class] or FALLBACK_CLASS_COLORS[entry.class]
        row.name:SetText(classColor and memberColoredText(entry.label, classColor) or entry.label)
        row.name:SetTextColor(0.94, 0.93, 0.90)
        row.status:SetText(entry.status or "")
        row.status:SetTextColor(unpack(entry.earned and COLORS.green or COLORS.muted))
        row:Show()
    end
    for slot = visible + 1, #frame.progressRows do frame.progressRows[slot]:Hide() end
end

local function updateProgress(frame)
    local bucket = frame.progressBucket or "PVE"
    local categoryName = bucket == "PVP" and "PvP" or "PvE"
    local entries = {}
    local selected = frame.progressSelectedName
    local progress = iRC.Progress
    local reports = progress and progress:GetReports() or {}
    local faction = bucket == "PVP" and UnitFactionGroup("player")
    for _, row in ipairs(frame.memberRows or {}) do row:Hide() end
    for _, row in ipairs(frame.guildLogRows or {}) do row:Hide() end
    for _, card in ipairs(frame.raceCards or {}) do card:Hide() end
    for _, section in pairs(frame.factionSections or {}) do section:Hide() end
    if selected then
        local report = reports[iRC:NormalizeName(selected)]
        local challenges = report and report[bucket]
        local earnedCount = 0
        for _, challenge in ipairs(challenges or {}) do
            local ok, _, name, _, _, _, _, _, _, _, icon = pcall(GetAchievementInfo, challenge.id)
            if not ok or iRC:IsSecretValue(name) then name = nil end
            if not ok or iRC:IsSecretValue(icon) then icon = nil end
            local earned = challenge.earned == true
            if earned then earnedCount = earnedCount + 1 end
            entries[#entries + 1] = {
                kind = "challenge", label = name or iRC:Text("PROGRESS_UNKNOWN_CHALLENGE", challenge.id),
                icon = icon, earned = earned,
                status = iRC:Text(earned and "PROGRESS_EARNED_HERE" or "PROGRESS_NOT_EARNED_HERE"),
            }
        end
        table.sort(entries, function(a, b)
            if a.earned ~= b.earned then return a.earned end
            return a.label < b.label
        end)
        frame.contentTitle:SetText(iRC:Text("PROGRESS_TITLE", iRC:FormatPlayerName(selected), categoryName))
        local rankTitle = bucket == "PVP" and report and report.pvpRank ~= nil
            and (progress:GetPVPRankTitle(report.pvpRank, faction) or iRC:Text("PROGRESS_NO_TITLE"))
        local subtitle = #entries > 0 and iRC:Text("PROGRESS_EARNED_COUNT", earnedCount, #entries)
            or iRC:Text("PROGRESS_NO_CHALLENGE_REPORT")
        frame.contentSubtitle:SetText(rankTitle and (rankTitle .. "  ·  " .. subtitle) or subtitle)
    else
        local seen, reported = {}, 0
        for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
            local key = iRC:NormalizeName(member.name)
            if key ~= "" and not seen[key] then
                seen[key] = true
                local report = reports[key]
                local challenges = report and report[bucket] or {}
                local earnedCount = 0
                for _, challenge in ipairs(challenges) do
                    if challenge.earned then earnedCount = earnedCount + 1 end
                end
                local rank = bucket == "PVP" and report and report.pvpRank or nil
                local known = #challenges > 0 or rank ~= nil
                if known then reported = reported + 1 end
                local rankTitle = rank and progress:GetPVPRankTitle(rank, faction)
                local challengeCount = #challenges > 0 and iRC:Text("PROGRESS_EARNED_COUNT", earnedCount, #challenges)
                local class = not iRC:IsSecretValue(member.classFile) and member.classFile or nil
                entries[#entries + 1] = {
                    kind = "member", name = member.name, key = key, label = iRC:FormatPlayerName(member.name),
                    class = class, earned = earnedCount > 0 or (rank or 0) > 0,
                    earnedCount = earnedCount, pvpRank = rank, known = known,
                    status = rankTitle or challengeCount or iRC:Text(known and "PROGRESS_NO_TITLE" or "PROGRESS_NO_REPORT"),
                    detail = challengeCount or iRC:Text("PROGRESS_NO_CHALLENGE_REPORT"),
                }
            end
        end
        table.sort(entries, function(a, b)
            if a.known ~= b.known then return a.known end
            if (a.pvpRank or 0) ~= (b.pvpRank or 0) then return (a.pvpRank or 0) > (b.pvpRank or 0) end
            if a.earnedCount ~= b.earnedCount then return a.earnedCount > b.earnedCount end
            return a.key < b.key
        end)
        frame.contentTitle:SetText(iRC:Text("PROGRESS_TITLE", iRC:Text("PROGRESS_GUILD"), categoryName))
        frame.contentSubtitle:SetText(reported > 0 and iRC:Text("PROGRESS_REPORT_COUNT", reported, #entries)
            or iRC:Text("PROGRESS_WAITING_FOR_REPORTS"))
    end
    frame.progressEntries = entries
    frame.progressRowsTop = updateProgressPodium(frame, entries, selected)
    frame.scrollContent:SetHeight(math.max(1, frame.progressRowsTop + #entries * PROGRESS_ROW_SPACING))
    frame.scroll:SetVerticalScroll(math.min(frame.scroll:GetVerticalScroll() or 0,
        math.max(0, frame.scrollContent:GetHeight() - frame.scroll:GetHeight())))
    UI:RenderProgressRows()
end

local GUILD_LOG_COLORS = {
    JOIN = COLORS.green, REJOIN = COLORS.green, PROMOTE = COLORS.gold,
    DEMOTE = { 1.00, 0.55, 0.20 }, LEAVE = { 1.00, 0.50, 0.50 }, KICK = { 1.00, 0.25, 0.20 }, NAME = COLORS.gold,
    LEVEL = COLORS.green, RETURN = COLORS.green, NOTE = COLORS.parchment, OFFICER_NOTE = COLORS.parchment,
}

-- Guild activity log --------------------------------------------------------

local function formatGuildLogDate(timestamp)
    if not timestamp then return "Date unknown" end
    return date("%A, %B ", timestamp) .. tostring(tonumber(date("%d", timestamp)) or date("%d", timestamp))
        .. date(", %Y", timestamp)
end

local function createGuildLogDateMarker(parent)
    local marker = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    marker:SetHeight(26)
    marker.background = marker:CreateTexture(nil, "BACKGROUND")
    marker.background:SetAllPoints()
    marker.label = marker:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    marker.label:SetPoint("CENTER", marker, "CENTER", 0, 0)
    marker.leftLine = marker:CreateTexture(nil, "ARTWORK")
    marker.leftLine:SetPoint("LEFT", marker, "LEFT", 8, 0)
    marker.leftLine:SetPoint("RIGHT", marker.label, "LEFT", -12, 0)
    marker.leftLine:SetHeight(1)
    marker.rightLine = marker:CreateTexture(nil, "ARTWORK")
    marker.rightLine:SetPoint("LEFT", marker.label, "RIGHT", 12, 0)
    marker.rightLine:SetPoint("RIGHT", marker, "RIGHT", -8, 0)
    marker.rightLine:SetHeight(1)
    return marker
end

local function styleGuildLogDateMarker(marker, label, isToday)
    marker:SetBackdrop(nil)
    marker.background:SetColorTexture(isToday and 0.10 or 0.035,
        isToday and 0.06 or 0.03, isToday and 0.015 or 0.025, 0.92)
    marker.label:SetText(label)
    marker.label:SetTextColor(unpack(isToday and COLORS.gold or COLORS.parchment))
    local lineColor = isToday and COLORS.gold or { 0.38, 0.32, 0.23 }
    marker.leftLine:SetColorTexture(lineColor[1], lineColor[2], lineColor[3], isToday and 0.85 or 0.65)
    marker.rightLine:SetColorTexture(lineColor[1], lineColor[2], lineColor[3], isToday and 0.85 or 0.65)
end

local function renderGuildLogEventRow(frame, row, entry)
    local record = entry.record
    setMemberRowDensity(row, true)
    row:SetHeight(34)
    row:SetAlpha(1)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", frame.scrollContent, "TOPLEFT", 0, -entry.offset)
    row:SetPoint("TOPRIGHT", frame.scrollContent, "TOPRIGHT", 0, -entry.offset)

    local timestamp = tonumber(record.occurredAt)
    row.name:ClearAllPoints()
    row.name:SetPoint("RIGHT", row, "RIGHT", -14, 0)
    row.name:SetWidth(75)
    row.name:SetJustifyH("RIGHT")
    row.name:SetFontObject(GameFontDisableSmall)
    row.name:SetText(timestamp and date("%H:%M", timestamp) or "Unknown time")
    row.name:SetTextColor(0.55, 0.55, 0.55)

    local classFile = record.classFile or (frame.guildLogClasses or {})[iRC:NormalizeName(record.name)]
    local classColor = classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
    row.onlineTag:Hide()
    local eventType = tostring(record.eventType or "CHANGE")
    local eventLabel = eventType:gsub("_", " ")
    row.tag:ClearAllPoints()
    row.tag:SetPoint("LEFT", row, "LEFT", 14, 0)
    row.tag:SetText("[" .. eventLabel .. "]")
    row.tag:SetTextColor(unpack(GUILD_LOG_COLORS[record.eventType] or COLORS.parchment))
    row.tag:Show()

    if not row.logTagButton then
        local tagButton = CreateFrame("Button", nil, row)
        tagButton:SetHeight(28)
        tagButton:EnableMouse(true)
        tagButton:RegisterForClicks("LeftButtonUp")
        tagButton:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        tagButton:SetScript("OnClick", function(self)
            if not self.searchText or self.searchText == "" then return end
            frame.guildLogSearch:SetText(self.searchText)
            frame.guildLogSearch:ClearFocus()
            if frame.guildLogSearch.suggestions then frame.guildLogSearch.suggestions:Hide() end
        end)
        row.logTagButton = tagButton
    end
    row.logTagButton:ClearAllPoints()
    row.logTagButton:SetPoint("LEFT", row.tag, "LEFT", -6, 0)
    row.logTagButton:SetWidth(math.max(44, row.tag:GetStringWidth() + 12))
    row.logTagButton.searchText = eventLabel
    row.logTagButton:Show()

    local eventText = record.text or "Guild roster changed."
    local eventName = tostring(record.name or "")
    local nameStart = eventName ~= "" and eventText:find(eventName, 1, true) or nil
    if not row.logNameButton then
        local nameButton = CreateFrame("Button", nil, row)
        nameButton:SetHeight(28)
        nameButton:RegisterForClicks("LeftButtonUp")
        nameButton:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        nameButton.text = nameButton:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        nameButton.text:SetPoint("CENTER")
        nameButton:SetScript("OnClick", function(self)
            if not self.searchText or self.searchText == "" then return end
            frame.guildLogSearch:SetText(self.searchText)
            frame.guildLogSearch:ClearFocus()
            frame.guildLogSearch.suggestions:Hide()
        end)
        row.logNameButton = nameButton
        row.logSuffix = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.logSuffix:SetJustifyH("LEFT")
        row.logSuffix:SetWordWrap(false)
    end

    row.detail:ClearAllPoints()
    row.detail:SetPoint("LEFT", row.tag, "RIGHT", 10, 0)
    row.detail:SetWordWrap(false)
    if nameStart then
        local nameEnd = nameStart + #eventName - 1
        row.detail:SetText(eventText:sub(1, nameStart - 1))
        row.detail:SetWidth(math.max(1, row.detail:GetStringWidth()))
        row.logNameButton:ClearAllPoints()
        row.logNameButton:SetPoint("LEFT", row.detail, "RIGHT", 0, 0)
        row.logNameButton.text:SetText(eventName)
        local nameColor = classColor or COLORS.gold
        row.logNameButton.text:SetTextColor(nameColor.r or nameColor[1] or 1,
            nameColor.g or nameColor[2] or 0.67, nameColor.b or nameColor[3] or 0.15)
        row.logNameButton:SetWidth(math.max(8, row.logNameButton.text:GetStringWidth() + 4))
        row.logNameButton.searchText = eventName
        row.logNameButton:Show()
        row.logSuffix:ClearAllPoints()
        row.logSuffix:SetPoint("LEFT", row.logNameButton, "RIGHT", 0, 0)
        row.logSuffix:SetPoint("RIGHT", row.name, "LEFT", -12, 0)
        row.logSuffix:SetText(eventText:sub(nameEnd + 1))
        row.logSuffix:Show()
    else
        row.detail:SetPoint("RIGHT", row.name, "LEFT", -12, 0)
        row.detail:SetText(eventText)
        row.logNameButton:Hide()
        row.logSuffix:Hide()
    end
    row:SetScript("OnClick", nil)
    row:SetScript("OnEnter", nil)
    row:SetScript("OnLeave", nil)
    row:EnableMouse(false)
    row:Show()
end

function UI:RenderGuildLogRows()
    local frame = self.frame
    if not frame or frame.category ~= "Guild Log" then return end
    local entries = frame.guildLogLayout or {}
    frame.guildLogDateMarkers = frame.guildLogDateMarkers or {}
    local scrollTop = frame.scroll:GetVerticalScroll() or 0
    local scrollHeight = frame.scroll:GetHeight() or 0
    if scrollHeight < 1 then scrollHeight = 480 end
    local visibleTop = math.max(0, scrollTop - 40)
    local visibleBottom = scrollTop + scrollHeight + 40
    local rowSlot, markerSlot = 0, 0

    for _, entry in ipairs(entries) do
        if entry.offset > visibleBottom then break end
        if entry.offset + entry.height >= visibleTop then
            if entry.kind == "DATE" then
                markerSlot = markerSlot + 1
                local marker = frame.guildLogDateMarkers[markerSlot]
                if not marker then
                    marker = createGuildLogDateMarker(frame.scrollContent)
                    frame.guildLogDateMarkers[markerSlot] = marker
                end
                marker:ClearAllPoints()
                marker:SetPoint("TOPLEFT", frame.scrollContent, "TOPLEFT", 0, -entry.offset)
                marker:SetPoint("TOPRIGHT", frame.scrollContent, "TOPRIGHT", 0, -entry.offset)
                styleGuildLogDateMarker(marker, entry.label, entry.isToday)
                marker:Show()
            else
                rowSlot = rowSlot + 1
                local row = frame.memberRows[rowSlot]
                if not row then
                    row = makeMemberRow(frame.scrollContent, rowSlot)
                    frame.memberRows[rowSlot] = row
                end
                renderGuildLogEventRow(frame, row, entry)
            end
        end
    end
    for slot = rowSlot + 1, #frame.memberRows do frame.memberRows[slot]:Hide() end
    for slot = markerSlot + 1, #frame.guildLogDateMarkers do frame.guildLogDateMarkers[slot]:Hide() end
end

local function updateGuildLog(frame)
    if iRC.Identity then iRC.Identity:RequestGuildHistory() end
    for _, card in ipairs(frame.raceCards) do card:Hide() end
    for _, section in pairs(frame.factionSections) do section:Hide() end

    local records = iRC.Identity and iRC.Identity:GetGuildLog() or {}
    local query = frame.guildLogSearch and frame.guildLogSearch:GetText() or ""
    query = query:match("^%s*(.-)%s*$"):lower()
    if query ~= "" then
        local filtered = {}
        for _, record in ipairs(records) do
            local eventType = tostring(record.eventType or "")
            local searchable = table.concat({
                record.name or "", eventType, eventType:gsub("_", " "), record.text or "",
            }, " "):lower()
            if searchable:find(query, 1, true) then filtered[#filtered + 1] = record end
        end
        records = filtered
    end

    local currentClasses = {}
    for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
        currentClasses[iRC:NormalizeName(member.name)] = member.classFile
    end
    frame.guildLogClasses = currentClasses
    frame.guildLogDateMarkers = frame.guildLogDateMarkers or {}

    local todayKey = date("%Y-%m-%d")
    local previousDateKey
    local yOffset = 0
    local layout, dateSections = {}, {}
    for _, record in ipairs(records) do
        local timestamp = tonumber(record.occurredAt)
        local dateKey = timestamp and date("%Y-%m-%d", timestamp) or "unknown"
        if dateKey ~= previousDateKey then
            local isToday = dateKey == todayKey
            local label = (isToday and "TODAY  -  " or "") .. formatGuildLogDate(timestamp)
            layout[#layout + 1] = {
                kind = "DATE", offset = yOffset, height = 28, label = label, isToday = isToday,
            }
            dateSections[#dateSections + 1] = { offset = yOffset, label = label, isToday = isToday }
            yOffset = yOffset + 32
            previousDateKey = dateKey
        end
        layout[#layout + 1] = { kind = "EVENT", offset = yOffset, height = 34, record = record }
        yOffset = yOffset + 38
    end

    frame.guildLogLayout = layout
    frame.guildLogDateSections = dateSections
    frame.scrollContent:SetHeight(math.max(1, yOffset))
    local scrollHeight = frame.scroll:GetHeight() or 0
    local maximumScroll = math.max(0, yOffset - scrollHeight)
    if (frame.scroll:GetVerticalScroll() or 0) > maximumScroll then
        frame.scroll:SetVerticalScroll(maximumScroll)
    end
    UI:RenderGuildLogRows()

    if not frame.guildLogStickyDate then
        local sticky = createGuildLogDateMarker(frame.scroll)
        sticky:SetFrameStrata("DIALOG")
        sticky:SetFrameLevel(100)
        sticky:EnableMouse(false)
        frame.guildLogStickyDate = sticky
    end
    function frame:UpdateGuildLogStickyDate()
        local sticky = self.guildLogStickyDate
        local sections = self.guildLogDateSections or {}
        if self.category ~= "Guild Log" or #sections == 0 then
            sticky:Hide()
            return
        end
        local scrollOffset = self.scroll:GetVerticalScroll() or 0
        local activeIndex = 1
        for index = 2, #sections do
            if sections[index].offset > scrollOffset then break end
            activeIndex = index
        end
        local active = sections[activeIndex]
        local nextSection = sections[activeIndex + 1]
        local pushOffset = nextSection and math.min(0, nextSection.offset - scrollOffset - 28) or 0
        sticky:ClearAllPoints()
        sticky:SetPoint("TOPLEFT", self.scroll, "TOPLEFT", 0, pushOffset)
        sticky:SetPoint("TOPRIGHT", self.scroll, "TOPRIGHT", 0, pushOffset)
        styleGuildLogDateMarker(sticky, active.label, active.isToday)
        sticky:Show()
    end
    if not frame.guildLogStickyHooked then
        frame.scroll:HookScript("OnVerticalScroll", function()
            if frame.UpdateGuildLogStickyDate then frame:UpdateGuildLogStickyDate() end
        end)
        frame.guildLogStickyHooked = true
    end
    frame:UpdateGuildLogStickyDate()
    frame.contentTitle:SetText("Guild Log")
    frame.contentSubtitle:SetText(#records > 0 and iRC:Text("GUILD_LOG_DESCRIPTION")
        or (query ~= "" and iRC:Text("GUILD_LOG_NO_SEARCH_RESULTS") or iRC:Text("GUILD_LOG_EMPTY")))
end

-- Rank and removal management ----------------------------------------------

local function updateInactiveMembers(frame)
    for _, card in ipairs(frame.raceCards) do card:Hide() end
    for _, section in pairs(frame.factionSections) do section:Hide() end

    local threshold = math.max(0, math.min(9999,
        math.floor(tonumber(frame.inactiveMemberDays) or 30)))
    frame.inactiveMemberDays = threshold
    if frame.inactiveThreshold and not frame.inactiveThreshold.input:HasFocus() then
        frame.inactiveThreshold.input:SetText(tostring(threshold))
    end
    if frame.RefreshInactiveRankExclude then frame:RefreshInactiveRankExclude() end
    if frame.RefreshInactiveAltExclude then frame:RefreshInactiveAltExclude() end
    local members = {}
    local selfKey = iRC:NormalizeName(iRC:GetPlayerName())
    local excludedRank = frame.inactiveExcludedRank
    local excludeAlts = frame.inactiveExcludeAlts == true
    for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
        if not member.online and tonumber(member.lastOnlineDays) and member.lastOnlineDays >= threshold
            and iRC:NormalizeName(member.name) ~= selfKey
            and not (excludedRank and type(member.rankIndex) == "number" and member.rankIndex <= excludedRank)
            and not (excludeAlts and iRC.Identity and iRC.Identity:IsAlt(member.name)) then
            members[#members + 1] = member
        end
    end
    table.sort(members, function(a, b)
        if a.lastOnlineDays ~= b.lastOnlineDays then return a.lastOnlineDays > b.lastOnlineDays end
        return iRC:NormalizeName(a.name) < iRC:NormalizeName(b.name)
    end)

    local ownRank = getNativeGuildRank()
    local eligibleCount = 0
    for _, member in ipairs(members) do
        if type(ownRank) == "number" and type(member.rankIndex) == "number"
            and member.rankIndex > ownRank then eligibleCount = eligibleCount + 1 end
    end
    setMemberManagementRows(frame, members, function(row, member)
        row.name:ClearAllPoints()
        row.name:SetPoint("TOPLEFT", row, "TOPLEFT", 18, -6)
        row.name:SetFontObject(GameFontHighlight)
        row.name:SetText(iRC:FormatPlayerName(member.name))
        row.name:SetWidth(math.min(270, row.name:GetStringWidth() + 3))
        local classColor = member.classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[member.classFile]
        if classColor then row.name:SetTextColor(classColor.r, classColor.g, classColor.b)
        else row.name:SetTextColor(unpack(COLORS.gold)) end
        local accent = classColor and { classColor.r, classColor.g, classColor.b } or COLORS.gold
        row.rankAccent:SetColorTexture(accent[1], accent[2], accent[3], 0.95)
        local identityText, identityColor, identityDetail = rankIdentityPresentation(member.name)
        row.rankIdentity:ClearAllPoints()
        row.rankIdentity:SetPoint("LEFT", row.name, "RIGHT", 10, 0)
        row.rankIdentity:SetPoint("RIGHT", row, "RIGHT", -170, 0)
        row.rankIdentity:SetText(identityText and ("[" .. identityText .. "]") or "")
        row.rankIdentity:SetTextColor(unpack(identityColor or COLORS.gray))
        row.rankIdentity:SetShown(identityText ~= nil)
        row.onlineTag:Hide()
        local canRemove = type(ownRank) == "number" and type(member.rankIndex) == "number"
            and member.rankIndex > ownRank
        row.tag:ClearAllPoints()
        row.tag:SetPoint("TOPRIGHT", row, "TOPRIGHT", -14, -6)
        row.tag:SetText(canRemove and "REMOVE..." or "EQUAL/HIGHER RANK")
        row.tag:SetTextColor(unpack(canRemove and COLORS.red or COLORS.gray))
        row.tag:Show()
        local days = math.floor(member.lastOnlineDays + 0.5)
        row.detail:ClearAllPoints()
        row.detail:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 18, 7)
        row.detail:SetPoint("RIGHT", row, "RIGHT", -16, 0)
        row.detail:SetText(tostring(days) .. " days offline  ·  "
            .. tostring(member.rankName or "Unknown rank") .. "  ·  Level " .. tostring(member.level or "?")
            .. " " .. tostring(member.className or "")
            .. (identityDetail and ("  ·  " .. identityDetail) or ""))
        row.rankActions:Hide()
        row:SetAlpha(canRemove and 1 or 0.58)
        row.managementAction = "inactive"
        row.managementMember = member
        row.managementEnabled = canRemove
        row:SetScript("OnEnter", nil)
        row:SetScript("OnLeave", nil)
    end)
    if eligibleCount == 0 and iRC:IsTestAdminGuildMaster() then
        eligibleCount = #getEligibleInactiveMembers(threshold, true, excludedRank, excludeAlts)
    end
    frame.inactiveRemoveAll:SetText(iRC:Text("INACTIVE_MEMBERS_REMOVE_ALL", eligibleCount))
    local bulkEnabled = eligibleCount > 0 or iRC:IsTestAdminGuildMaster()
    frame.inactiveRemoveAll:SetEnabled(bulkEnabled)
    frame.inactiveRemoveAll:SetAlpha(bulkEnabled and 1 or 0.42)
    frame.contentTitle:SetText("Inactive Member Management")
    frame.contentSubtitle:SetText(#members > 0
        and (tostring(#members) .. " offline member(s) at or above " .. tostring(threshold)
            .. " days. Click an eligible member to review a single removal.")
        or ("No offline members have reached " .. tostring(threshold) .. " days."))
end

local function updateRankManagement(frame)
    for _, card in ipairs(frame.raceCards) do card:Hide() end
    for _, section in pairs(frame.factionSections) do section:Hide() end
    local options = iRC:GetGuildRankOptions()
    local roster = iRC:GetGuildRosterSnapshot()
    local rankCounts = {}
    for _, member in ipairs(roster) do
        if type(member.rankIndex) == "number" then
            rankCounts[member.rankIndex] = (rankCounts[member.rankIndex] or 0) + 1
        end
    end
    local selectedRankExists = false
    for _, rank in ipairs(options) do
        if rank.index == frame.rankManagementRank then selectedRankExists = true break end
    end
    if not selectedRankExists then frame.rankManagementRank = nil end
    local rankName
    for _, rank in ipairs(options) do
        if rank.index == frame.rankManagementRank then rankName = rank.name break end
    end
    if rankName then
        local count = rankCounts[frame.rankManagementRank] or 0
        frame.rankManagementControls.dropdown:SetDisplay(rankName .. " (Rank " .. frame.rankManagementRank
            .. ") - " .. count .. (count == 1 and " member" or " members"))
    else
        frame.rankManagementControls.dropdown:SetDisplay()
    end
    frame.rankManagementControls.dropdown:Refresh(options, rankCounts)

    local members, promoteCount, demoteCount = {}, 0, 0
    if type(frame.rankManagementRank) == "number" then
        for _, member in ipairs(roster) do
            if member.rankIndex == frame.rankManagementRank then
                members[#members + 1] = member
            end
        end
        table.sort(members, function(a, b) return iRC:NormalizeName(a.name) < iRC:NormalizeName(b.name) end)
    end
    local entries = {}
    for _, member in ipairs(members) do
        local isSelf = iRC:NormalizeName(member.name) == iRC:NormalizeName(iRC:GetPlayerName())
        local nativePromote = not isSelf and isRankActionEligible(member, "PROMOTE", false)
        local nativeDemote = not isSelf and isRankActionEligible(member, "DEMOTE", false)
        local previewPromote = not isSelf and not nativePromote and iRC:IsTestAdminGuildMaster()
            and isRankActionEligible(member, "PROMOTE", true)
        local previewDemote = not isSelf and not nativeDemote and iRC:IsTestAdminGuildMaster()
            and isRankActionEligible(member, "DEMOTE", true)
        local canPromote, canDemote = nativePromote or previewPromote, nativeDemote or previewDemote
        if canPromote then promoteCount = promoteCount + 1 end
        if canDemote then demoteCount = demoteCount + 1 end
        entries[#entries + 1] = {
            member = member, isSelf = isSelf,
            nativePromote = nativePromote, nativeDemote = nativeDemote,
            previewPromote = previewPromote, previewDemote = previewDemote,
            canPromote = canPromote, canDemote = canDemote,
        }
    end
    setMemberManagementRows(frame, entries, function(row, entry)
        local member = entry.member
        local isSelf = entry.isSelf
        local nativePromote, nativeDemote = entry.nativePromote, entry.nativeDemote
        local previewPromote, previewDemote = entry.previewPromote, entry.previewDemote
        local canPromote, canDemote = entry.canPromote, entry.canDemote
        row.name:ClearAllPoints()
        row.name:SetPoint("TOPLEFT", row, "TOPLEFT", 18, -6)
        row.name:SetFontObject(GameFontHighlight)
        row.name:SetText(iRC:FormatPlayerName(member.name))
        row.name:SetWidth(math.min(270, row.name:GetStringWidth() + 3))
        local classColor = member.classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[member.classFile]
        if isSelf then row.name:SetTextColor(unpack(COLORS.gray))
        elseif classColor then row.name:SetTextColor(classColor.r, classColor.g, classColor.b)
        else row.name:SetTextColor(unpack(COLORS.gold)) end
        local accentColor = classColor and { classColor.r, classColor.g, classColor.b } or COLORS.gold
        row.rankAccent:SetColorTexture(accentColor[1], accentColor[2], accentColor[3], isSelf and 0.45 or 0.95)
        local identityText, identityColor, identityDetail = rankIdentityPresentation(member.name)
        row.rankIdentity:ClearAllPoints()
        row.rankIdentity:SetPoint("LEFT", row.name, "RIGHT", 10, 0)
        row.rankIdentity:SetPoint("RIGHT", row, "RIGHT", -170, 0)
        row.rankIdentity:SetText(identityText and ("[" .. identityText .. "]") or "")
        if identityColor then
            row.rankIdentity:SetTextColor(identityColor[1], identityColor[2], identityColor[3])
        end
        row.rankIdentity:SetShown(identityText ~= nil)
        row.onlineTag:Hide()
        row.tag:ClearAllPoints()
        row.tag:SetPoint("TOPRIGHT", row, "TOPRIGHT", -14, -6)
        local previewOnly = not nativePromote and not nativeDemote and (previewPromote or previewDemote)
        local tagText = isSelf and "YOUR CHARACTER"
            or ((nativePromote or nativeDemote) and "MANAGE"
                or (previewOnly and "PREVIEW" or "LOCKED"))
        row.tag:SetText(tagText)
        row.tag:SetTextColor(unpack((canPromote or canDemote) and COLORS.green or COLORS.gray))
        row.tag:Show()
        row.detail:ClearAllPoints()
        row.detail:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 18, 7)
        row.detail:SetPoint("RIGHT", row.rankActions, "LEFT", -12, 0)
        local activity = member.online and iRC.Colors.Green .. "Online" .. iRC.Colors.Reset
            or (member.lastOnlineDays and (math.floor(member.lastOnlineDays + 0.5) .. " days offline") or "Offline")
        row.detail:SetText(activity .. "  ·  Level " .. tostring(member.level or "?") .. " "
            .. tostring(member.className or "Unknown class") .. "  ·  "
            .. tostring(member.rankName or "Unknown rank")
            .. (identityDetail and ("  ·  " .. identityDetail) or ""))
        row.rankActions:SetText((canPromote and iRC.Colors.Green or iRC.Colors.Gray) .. "Promote"
            .. iRC.Colors.Reset .. "   " .. (canDemote and iRC.Colors.Green or iRC.Colors.Gray)
            .. "Demote" .. iRC.Colors.Reset)
        row:SetAlpha(isSelf and 0.42 or ((canPromote or canDemote) and 1 or 0.58))
        row.managementAction = "rank"
        row.managementMember = member
        row.managementEnabled = canPromote or canDemote
        row.managementCanPromote, row.managementCanDemote = canPromote, canDemote
        row.managementPreviewPromote, row.managementPreviewDemote = previewPromote, previewDemote
        row:SetScript("OnEnter", nil)
        row:SetScript("OnLeave", nil)
    end)
    frame.rankManagementControls.promote.text:SetText("Promote selected... (" .. promoteCount .. ")")
    frame.rankManagementControls.demote.text:SetText("Demote selected... (" .. demoteCount .. ")")
    frame.rankManagementControls.promote:SetEnabled(promoteCount > 0)
    frame.rankManagementControls.promote:SetAlpha(promoteCount > 0 and 1 or 0.42)
    frame.rankManagementControls.demote:SetEnabled(demoteCount > 0)
    frame.rankManagementControls.demote:SetAlpha(demoteCount > 0 and 1 or 0.42)
    frame.contentTitle:SetText("Guild Rank Management")
    frame.contentSubtitle:SetText(type(frame.rankManagementRank) == "number"
        and (#members .. " member(s) currently hold " .. tostring(rankName or ("Rank " .. frame.rankManagementRank))
            .. ". Click one member to choose a target rank, or use the buttons above for a selected batch.")
        or "Choose a current guild rank, then move members toward another eligible rank through verified secure steps.")
end

local function updateSpecificMemberRemoval(frame)
    for _, card in ipairs(frame.raceCards) do card:Hide() end
    for _, section in pairs(frame.factionSections) do section:Hide() end

    local query = tostring(frame.memberKickSearch and frame.memberKickSearch:GetText() or ""):lower()
        :match("^%s*(.-)%s*$")
    local selfKey = iRC:NormalizeName(iRC:GetPlayerName())
    local ownRank = getNativeGuildRank()
    local members = {}
    for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
        local key = iRC:NormalizeName(member.name)
        local identity = iRC.Identity and iRC.Identity:GetIdentityLabel(member.name) or ""
        local haystack = (tostring(member.name or "") .. " " .. tostring(member.rankName or "")
            .. " " .. tostring(member.className or "") .. " " .. tostring(identity or "")):lower()
        if key ~= selfKey and (query == "" or haystack:find(query, 1, true)) then
            members[#members + 1] = member
        end
    end
    table.sort(members, function(a, b)
        if a.online ~= b.online then return a.online == true end
        return iRC:NormalizeName(a.name) < iRC:NormalizeName(b.name)
    end)

    local eligibleCount = 0
    for _, member in ipairs(members) do
        if type(ownRank) == "number" and type(member.rankIndex) == "number"
            and member.rankIndex > ownRank then eligibleCount = eligibleCount + 1 end
    end
    setMemberManagementRows(frame, members, function(row, member)
        local canRemove = type(ownRank) == "number" and type(member.rankIndex) == "number"
            and member.rankIndex > ownRank
        row.name:ClearAllPoints()
        row.name:SetPoint("TOPLEFT", row, "TOPLEFT", 18, -6)
        row.name:SetFontObject(GameFontHighlight)
        row.name:SetText(iRC:FormatPlayerName(member.name))
        row.name:SetWidth(math.min(270, row.name:GetStringWidth() + 3))
        local classColor = member.classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[member.classFile]
        if classColor then row.name:SetTextColor(classColor.r, classColor.g, classColor.b)
        else row.name:SetTextColor(unpack(COLORS.gold)) end
        local accent = classColor and { classColor.r, classColor.g, classColor.b } or COLORS.gold
        row.rankAccent:SetColorTexture(accent[1], accent[2], accent[3], canRemove and 0.95 or 0.4)
        local identityText, identityColor, identityDetail = rankIdentityPresentation(member.name)
        row.rankIdentity:ClearAllPoints()
        row.rankIdentity:SetPoint("LEFT", row.name, "RIGHT", 10, 0)
        row.rankIdentity:SetPoint("RIGHT", row, "RIGHT", -170, 0)
        row.rankIdentity:SetText(identityText and ("[" .. identityText .. "]") or "")
        row.rankIdentity:SetTextColor(unpack(identityColor or COLORS.gray))
        row.rankIdentity:SetShown(identityText ~= nil)
        row.onlineTag:Hide()
        row.tag:ClearAllPoints()
        row.tag:SetPoint("TOPRIGHT", row, "TOPRIGHT", -14, -6)
        row.tag:SetText(canRemove and "REMOVE..." or "EQUAL/HIGHER RANK")
        row.tag:SetTextColor(unpack(canRemove and COLORS.red or COLORS.gray))
        row.tag:Show()
        row.detail:ClearAllPoints()
        row.detail:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 18, 9)
        row.detail:SetPoint("RIGHT", row, "RIGHT", -16, 0)
        local activity = member.online and iRC.Colors.Green .. "Online" .. iRC.Colors.Reset
            or (member.lastOnlineDays and (math.floor(member.lastOnlineDays + 0.5) .. " days offline") or "Offline")
        row.detail:SetText(activity .. "  ·  " .. tostring(member.rankName or "Unknown rank")
            .. "  ·  Level " .. tostring(member.level or "?") .. " " .. tostring(member.className or "")
            .. (identityDetail and ("  ·  " .. identityDetail) or ""))
        row.rankActions:Hide()
        row:SetAlpha(canRemove and 1 or 0.55)
        row.managementAction = "specific"
        row.managementMember = member
        row.managementEnabled = canRemove
        row:SetScript("OnEnter", nil)
        row:SetScript("OnLeave", nil)
    end)
    frame.contentTitle:SetText("Kick Specific Member")
    if #members == 0 then
        frame.contentSubtitle:SetText(query ~= "" and "No guild members match this search."
            or "No guild members are available.")
    else
        frame.contentSubtitle:SetText(#members .. " matching member(s), " .. eligibleCount
            .. " removable by your current WoW guild rank. Select a member to review the removal.")
    end
end

local GUILD_HEALTH_CLASS_ORDER = {
    "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID",
}

-- Guild overview and rules --------------------------------------------------

local function makeGuildHealthPanel(parent, title, width, height)
    local panel = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    panel:SetSize(width, height)
    createBackdrop(panel, { 0.04, 0.038, 0.035, 0.98 }, { 0.30, 0.26, 0.19, 1 })
    panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    panel.title:SetPoint("TOPLEFT", 11, -10)
    panel.title:SetText(title)
    panel.title:SetTextColor(unpack(COLORS.gold))
    panel.subtitle = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    panel.subtitle:SetPoint("TOPLEFT", panel.title, "BOTTOMLEFT", 0, -3)
    panel.subtitle:SetPoint("RIGHT", panel, "RIGHT", -10, 0)
    panel.subtitle:SetJustifyH("LEFT")
    return panel
end

local function makeGuildHealthBarRow(parent, y, labelWidth, trackWidth)
    local row = CreateFrame("Frame", nil, parent)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 10, y)
    row:SetPoint("RIGHT", parent, "RIGHT", -10, 0)
    row:SetHeight(16)
    row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.label:SetPoint("LEFT", 0, 0)
    row.label:SetWidth(labelWidth)
    row.label:SetJustifyH("LEFT")
    row.track = row:CreateTexture(nil, "BACKGROUND")
    row.track:SetPoint("LEFT", row.label, "RIGHT", 5, 0)
    row.track:SetSize(trackWidth, 8)
    row.track:SetColorTexture(0.16, 0.15, 0.14, 1)
    row.fill = row:CreateTexture(nil, "ARTWORK")
    row.fill:SetPoint("LEFT", row.track, "LEFT", 0, 0)
    row.fill:SetHeight(8)
    row.value = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.value:SetPoint("LEFT", row.track, "RIGHT", 7, 0)
    row.value:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    row.value:SetJustifyH("RIGHT")
    row.highlight = row:CreateTexture(nil, "HIGHLIGHT")
    row.highlight:SetAllPoints()
    row.highlight:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 0.12)
    return row
end

local function setGuildHealthBar(row, label, value, maximum, color, valueText)
    row.label:SetText(label)
    row.value:SetText(valueText or tostring(value))
    local fraction = maximum > 0 and math.max(0, math.min(1, value / maximum)) or 0
    row.fill:SetWidth(math.max(1, row.track:GetWidth() * fraction))
    row.fill:SetColorTexture(color[1], color[2], color[3], 0.95)
    row.fill:SetShown(value > 0)
end

local updateGuildOverview

local function ensureGuildOverview(frame)
    if frame.guildOverview then return frame.guildOverview end
    local root = CreateFrame("Frame", nil, frame.scrollContent)
    root:SetPoint("TOPLEFT", frame.scrollContent, "TOPLEFT", 0, 0)
    root:SetPoint("TOPRIGHT", frame.scrollContent, "TOPRIGHT", 0, 0)
    root:SetHeight(462)
    root.metrics = {}
    for index, label in ipairs({ "Guild Members", "Online Now", "Active This Month", "Needs Attention" }) do
        local card = CreateFrame("Frame", nil, root, "BackdropTemplate")
        card:SetSize(160, 66)
        card:SetPoint("TOPLEFT", root, "TOPLEFT", (index - 1) * 170, 0)
        createBackdrop(card, { 0.055, 0.05, 0.043, 0.98 }, { 0.34, 0.29, 0.20, 1 })
        card.accent = card:CreateTexture(nil, "ARTWORK")
        card.accent:SetPoint("TOPLEFT", 4, -4)
        card.accent:SetPoint("BOTTOMLEFT", 4, 4)
        card.accent:SetWidth(3)
        card.label = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        card.label:SetPoint("TOPLEFT", 12, -10)
        card.label:SetText(label)
        card.value = card:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        card.value:SetPoint("TOPLEFT", 12, -25)
        card.detail = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        card.detail:SetPoint("BOTTOMLEFT", 12, 7)
        card.detail:SetPoint("RIGHT", card, "RIGHT", -8, 0)
        card.detail:SetJustifyH("LEFT")
        root.metrics[index] = card
    end

    root.levels = makeGuildHealthPanel(root, "Level Distribution", 330, 188)
    root.levels:SetPoint("TOPLEFT", root, "TOPLEFT", 0, -272)
    root.levels.rows = {}
    for index = 1, 7 do root.levels.rows[index] = makeGuildHealthBarRow(root.levels, -45 - (index - 1) * 20, 82, 160) end

    root.classes = makeGuildHealthPanel(root, "Class Distribution", 330, 188)
    root.classes:SetPoint("TOPLEFT", root, "TOPLEFT", 0, -76)
    root.classes.rows = {}
    for index = 1, #GUILD_HEALTH_CLASS_ORDER do
        root.classes.rows[index] = makeGuildHealthBarRow(root.classes, -41 - (index - 1) * 16, 72, 155)
    end

    root.races = makeGuildHealthPanel(root, "Race Distribution", 340, 188)
    root.races:SetPoint("TOPRIGHT", root, "TOPRIGHT", 0, -76)
    root.races.rows = {}

    root.retention = makeGuildHealthPanel(root, "Member Activity", 340, 190)
    root.retention:SetPoint("TOPRIGHT", root, "TOPRIGHT", 0, -272)
    root.retention.rows = {}
    for index = 1, 6 do root.retention.rows[index] = makeGuildHealthBarRow(root.retention, -45 - (index - 1) * 24, 108, 134) end

    root.vitality = makeGuildHealthPanel(root, "Guild Activity Score", 670, 128)
    root.vitality:SetPoint("TOPLEFT", root, "TOPLEFT", 0, -470)
    root.vitality.score = root.vitality:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
    root.vitality.score:SetPoint("TOPLEFT", root.vitality, "TOPLEFT", 20, -43)
    root.vitality.explanation = root.vitality:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    root.vitality.explanation:SetPoint("TOPLEFT", root.vitality, "TOPLEFT", 20, -86)
    root.vitality.explanation:SetWidth(250)
    root.vitality.explanation:SetJustifyH("LEFT")
    root.vitality.separator = root.vitality:CreateTexture(nil, "ARTWORK")
    root.vitality.separator:SetPoint("TOPLEFT", 290, -40)
    root.vitality.separator:SetPoint("BOTTOMLEFT", 290, 12)
    root.vitality.separator:SetWidth(1)
    root.vitality.separator:SetColorTexture(0.30, 0.26, 0.19, 0.8)
    root.vitality.activity = root.vitality:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    root.vitality.activity:SetPoint("TOPLEFT", 315, -46)
    root.vitality.coverage = root.vitality:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    root.vitality.coverage:SetPoint("TOPLEFT", 315, -72)
    root.vitality.risk = root.vitality:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    root.vitality.risk:SetPoint("TOPLEFT", 315, -98)
    frame.guildOverview = root
    return root
end

updateGuildOverview = function(frame)
    for _, card in ipairs(frame.raceCards) do card:Hide() end
    for _, section in pairs(frame.factionSections) do section:Hide() end
    for _, row in ipairs(frame.memberRows) do row:Hide() end

    local overview = ensureGuildOverview(frame)
    local excludeAlts = iRC:GetSettings().excludeAltsFromGuildSnapshot ~= false
    frame.guildOverviewAltToggle:SetText(excludeAlts and "Main characters only: ON" or "Main characters only: OFF")
    frame.guildOverviewAltToggle:SetBackdropColor(excludeAlts and 0.18 or 0.055,
        excludeAlts and 0.09 or 0.045, excludeAlts and 0.025 or 0.035, 0.98)
    frame.guildOverviewAltToggle:SetBackdropBorderColor(excludeAlts and COLORS.gold[1] or 0.28,
        excludeAlts and COLORS.gold[2] or 0.23, excludeAlts and COLORS.gold[3] or 0.16, excludeAlts and 1 or 0.9)
    local rosterMembers, members = iRC:GetGuildRosterRows(), {}
    local identityActivity = {}
    if excludeAlts and iRC.Identity then
        local representatives, groupOrder = {}, {}
        for _, member in ipairs(rosterMembers) do
            local mainName = iRC.Identity:GetMainCharacterName(member.name)
            local groupKey = iRC:NormalizeName(mainName or member.name)
            local memberKey = iRC:NormalizeName(member.name)
            if not representatives[groupKey] then
                representatives[groupKey] = member
                groupOrder[#groupOrder + 1] = groupKey
            elseif memberKey == groupKey then
                -- Prefer the registered main's level and class for overview
                -- distribution, even when an alt supplied the online state.
                representatives[groupKey] = member
            end
            local activity = identityActivity[groupKey] or {
                online = false,
                mainOnline = false,
                altOnline = false,
                verifiedOnline = false,
            }
            activity.online = activity.online or member.online == true
            if member.online then
                if mainName and memberKey ~= groupKey then
                    activity.altOnline = true
                else
                    activity.mainOnline = true
                end
            end
            activity.verifiedOnline = activity.verifiedOnline
                or member.online == true and member.verification and member.verification.state == "verified"
            local days = member.online and 0 or tonumber(member.lastOnlineDays)
            if days ~= nil and (activity.lastOnlineDays == nil or days < activity.lastOnlineDays) then
                activity.lastOnlineDays = days
            end
            identityActivity[groupKey] = activity
        end
        for _, groupKey in ipairs(groupOrder) do members[#members + 1] = representatives[groupKey] end
    else
        for _, member in ipairs(rosterMembers) do members[#members + 1] = member end
    end
    local total, online, onlineViaAlt, active30, verifiedOnline, attention = #members, 0, 0, 0, 0, 0
    local levelCounts = { 0, 0, 0, 0, 0, 0, 0 }
    local classTotals, classActive, raceTotals = {}, {}, {}
    local retention = { 0, 0, 0, 0, 0, 0 }
    local retentionPoints, knownActivity, recencyTotal = 0, 0, 0
    local responseRequired = iRC:IsAddonResponseRequired()

    for _, member in ipairs(members) do
        local mainName = excludeAlts and iRC.Identity and iRC.Identity:GetMainCharacterName(member.name)
        local activity = excludeAlts and identityActivity[iRC:NormalizeName(mainName or member.name)] or nil
        local memberOnline = activity and activity.online or member.online == true
        local memberVerifiedOnline = activity and activity.verifiedOnline
            or member.online == true and member.verification and member.verification.state == "verified"
        local level = math.max(1, math.min(60, math.floor(tonumber(member.level) or 1)))
        local levelBucket = level == 60 and 7 or level <= 9 and 1 or math.floor(level / 10) + 1
        levelCounts[levelBucket] = levelCounts[levelBucket] + 1
        local class = tostring(member.class or "UNKNOWN"):upper():gsub("[^A-Z]", "")
        classTotals[class] = (classTotals[class] or 0) + 1
        local race = iRC:NormalizeGuildRace(member.race)
        if race == "" then race = "UNKNOWN" end
        raceTotals[race] = (raceTotals[race] or 0) + 1
        if memberOnline then
            online = online + 1
            if activity and activity.altOnline and not activity.mainOnline then onlineViaAlt = onlineViaAlt + 1 end
        end
        if memberVerifiedOnline then verifiedOnline = verifiedOnline + 1 end

        local recencyAttention = false
        recencyTotal = recencyTotal + 1
        local bucket, weight
        local days = activity and activity.lastOnlineDays or tonumber(member.lastOnlineDays)
        -- Use completed days here, matching the thresholds used when a
        -- retention row opens Inactive Members. The roster also supplies an
        -- hour component, which must not move a 29-day member into 30-59.
        local fullDays = days and math.floor(math.max(0, days)) or nil
        if memberOnline or fullDays and fullDays <= 7 then bucket, weight = 1, 1
        elseif fullDays and fullDays <= 13 then bucket, weight = 2, 0.8
        elseif fullDays and fullDays <= 29 then bucket, weight = 3, 0.5
        elseif fullDays and fullDays <= 59 then bucket, weight = 4, 0.2
        elseif fullDays then bucket, weight = 5, 0
        else bucket = 6 end
        retention[bucket] = retention[bucket] + 1
        if bucket <= 3 then
            active30 = active30 + 1
            classActive[class] = (classActive[class] or 0) + 1
        end
        if weight then
            retentionPoints = retentionPoints + weight
            knownActivity = knownActivity + 1
        end
        recencyAttention = bucket == 4 or bucket == 5
        local needsIRC = responseRequired and memberOnline and not memberVerifiedOnline
        if recencyAttention or needsIRC then attention = attention + 1 end
    end

    local onlineDetail = total > 0 and (math.floor(online / total * 100 + 0.5) .. "% of counted players")
        or "No players counted"
    if excludeAlts and onlineViaAlt > 0 then
        onlineDetail = onlineDetail .. " - " .. tostring(onlineViaAlt) .. " via "
            .. (onlineViaAlt == 1 and "alt" or "alts")
    end
    local metricValues = {
        { total, excludeAlts and "linked characters count as one player" or "characters counted", COLORS.gold },
        { online, onlineDetail, COLORS.green },
        { active30, recencyTotal > 0 and (math.floor(active30 / recencyTotal * 100 + 0.5)
            .. "% active this month") or "No activity data", { 0.32, 0.75, 1 } },
        { attention, responseRequired and "inactive or missing iRC" or "inactive-member review", attention > 0 and COLORS.red or COLORS.green },
    }
    for index, values in ipairs(metricValues) do
        local card, color = overview.metrics[index], values[3]
        card.value:SetText(tostring(values[1]))
        card.value:SetTextColor(color[1], color[2], color[3])
        card.detail:SetText(values[2])
        card.accent:SetColorTexture(color[1], color[2], color[3], 0.95)
    end

    overview.levels.subtitle:SetText(tostring(total) .. (excludeAlts and " counted players grouped by main level"
        or " counted characters grouped by level"))
    local maxLevelCount = 0
    for _, count in ipairs(levelCounts) do maxLevelCount = math.max(maxLevelCount, count) end
    local levelLabels = {
        "Level 1-9", "Level 10-19", "Level 20-29", "Level 30-39",
        "Level 40-49", "Level 50-59", "Level 60",
    }
    for index, count in ipairs(levelCounts) do
        setGuildHealthBar(overview.levels.rows[index], levelLabels[index],
            count, maxLevelCount, { 0.32, 0.66, 1 })
    end

    overview.classes.subtitle:SetText("Active this month / total counted")
    local maxClassTotal = 0
    for _, class in ipairs(GUILD_HEALTH_CLASS_ORDER) do
        maxClassTotal = math.max(maxClassTotal, classTotals[class] or 0)
    end
    local exportClasses = {}
    for index, class in ipairs(GUILD_HEALTH_CLASS_ORDER) do
        local totalClass, activeClass = classTotals[class] or 0, classActive[class] or 0
        local rawColor = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class] or FALLBACK_CLASS_COLORS[class] or COLORS.gray
        local color = { rawColor.r or rawColor[1], rawColor.g or rawColor[2], rawColor.b or rawColor[3] }
        local label = _G.LOCALIZED_CLASS_NAMES_MALE and _G.LOCALIZED_CLASS_NAMES_MALE[class]
            or class:sub(1, 1) .. class:sub(2):lower()
        setGuildHealthBar(overview.classes.rows[index], label, totalClass, maxClassTotal, color,
            tostring(activeClass) .. " / " .. tostring(totalClass))
        overview.classes.rows[index].label:SetTextColor(color[1], color[2], color[3])
        exportClasses[#exportClasses + 1] = { label = label, total = totalClass, active = activeClass }
    end

    local exportRaces = guildRaceDistribution(raceTotals, total)
    overview.races.subtitle:SetText("Count and share of counted players")
    local distributionHeight = math.max(188, 48 + #exportRaces * 16)
    overview.races:SetHeight(distributionHeight)
    overview.classes:SetHeight(distributionHeight)
    for index, race in ipairs(exportRaces) do
        local row = overview.races.rows[index]
        if not row then
            row = makeGuildHealthBarRow(overview.races, -41 - (index - 1) * 16, 88, 140)
            overview.races.rows[index] = row
        end
        setGuildHealthBar(row, race.label, race.total, math.max(1, total),
            RACE_COLORS[race.race] or RACE_COLORS.Unknown, race.total .. " (" .. race.percent .. "%)")
        row:Show()
    end
    for index = #exportRaces + 1, #overview.races.rows do overview.races.rows[index]:Hide() end
    local activityTop = 76 + distributionHeight + 8
    overview.levels:ClearAllPoints()
    overview.levels:SetPoint("TOPLEFT", overview, "TOPLEFT", 0, -activityTop)
    overview.retention:ClearAllPoints()
    overview.retention:SetPoint("TOPRIGHT", overview, "TOPRIGHT", 0, -activityTop)
    overview.vitality:ClearAllPoints()
    overview.vitality:SetPoint("TOPLEFT", overview, "TOPLEFT", 0, -activityTop - 198)
    local overviewHeight = activityTop + 198 + 128
    overview:SetHeight(overviewHeight)

    overview.retention.subtitle:SetText("Last seen by the guild roster - "
        .. (excludeAlts and "alt activity included with mains" or "all characters"))
    local retentionLabels = { "Seen this week", "Seen last week", "Seen this month", "Inactive 30-59 days", "Inactive 60+ days", "Activity unknown" }
    local retentionColors = { { 0.30, 0.85, 0.48 }, { 1, 0.67, 0.25 }, { 1, 0.47, 0.18 }, { 0.95, 0.25, 0.18 }, { 0.50, 0.18, 0.16 }, COLORS.gray }
    local retentionThresholds = { 0, 8, 14, 30, 60 }
    local canReviewInactive = iRC:HasGuildPermission("memberRemoval") or iRC:IsTestAdminGuildMaster()
    for index, count in ipairs(retention) do
        local row = overview.retention.rows[index]
        setGuildHealthBar(row, retentionLabels[index], count, math.max(1, recencyTotal), retentionColors[index])
        local threshold = retentionThresholds[index]
        local clickable = canReviewInactive and threshold ~= nil and count > 0
        row:EnableMouse(clickable)
        row:SetScript("OnMouseUp", clickable and function(_, button)
            if button == "LeftButton" then UI:OpenInactiveMembers(threshold) end
        end or nil)
        row:SetScript("OnEnter", clickable and function(self)
            if not GameTooltip then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText("Open Inactive Members")
            GameTooltip:AddLine("Review offline members from " .. tostring(threshold) .. " days onward.", 1, 1, 1, true)
            GameTooltip:Show()
        end or nil)
        row:SetScript("OnLeave", clickable and function() if GameTooltip then GameTooltip:Hide() end end or nil)
    end

    local vitality = knownActivity > 0 and math.floor(retentionPoints / knownActivity * 100 + 0.5) or 0
    local vitalityColor = vitality >= 70 and COLORS.green or vitality >= 40 and COLORS.gold or COLORS.red
    overview.vitality.subtitle:SetText("Weighted from each member's last-seen time")
    overview.vitality.score:SetText(tostring(vitality) .. " / 100")
    overview.vitality.score:SetTextColor(vitalityColor[1], vitalityColor[2], vitalityColor[3])
    overview.vitality.explanation:SetText(knownActivity > 0
        and ("Based on " .. tostring(knownActivity) .. " members with known activity") or "No activity history is available yet")
    overview.vitality.activity:SetText("Active this month:  " .. tostring(active30) .. " / " .. tostring(recencyTotal))
    overview.vitality.coverage:SetText("Online using iRC:  " .. tostring(verifiedOnline) .. " / " .. tostring(online))
    overview.vitality.risk:SetText("Inactive 30+ days:  " .. tostring(retention[4] + retention[5]))

    local connection = iRC:GetConnection()
    overview.exportData = {
        guildName = tostring(connection and connection.guildName
            or (GetGuildInfo and GetGuildInfo("player")) or "Current guild"),
        generatedAt = date and date("%Y-%m-%d %H:%M") or "now",
        scope = excludeAlts and "Linked characters count as one player" or "All characters counted",
        total = total,
        online = online,
        onlineViaAlt = onlineViaAlt,
        active30 = active30,
        attention = attention,
        attentionNote = responseRequired and "Inactive or missing iRC" or "Inactive-member review",
        vitality = vitality,
        verifiedOnline = verifiedOnline,
        inactive30 = retention[4] + retention[5],
        levelLabels = levelLabels,
        levelCounts = levelCounts,
        classes = exportClasses,
        races = exportRaces,
        retentionLabels = retentionLabels,
        retention = retention,
    }

    overview:Show()
    frame.scrollContent:SetHeight(overviewHeight)
    local maximumScroll = math.max(0, overviewHeight - frame.scroll:GetHeight())
    if frame.scroll:GetVerticalScroll() > maximumScroll then frame.scroll:SetVerticalScroll(maximumScroll) end
    frame.contentTitle:SetText("Guild Overview")
    local updated = date and date("%H:%M") or "now"
    frame.contentSubtitle:SetText("Members, classes, races, levels and activity. Updated "
        .. updated .. ".")
end

local function updateGuildRules(frame)
    for _, card in ipairs(frame.raceCards) do card:Hide() end
    for _, section in pairs(frame.factionSections) do section:Hide() end
    for _, row in ipairs(frame.memberRows) do row:Hide() end

    local connection = iRC:GetConnection()
    local rules = iRC:GetConnectionRules()
    local isGuildMaster = iRC:IsGuildMaster()
    local viewAsMember = isGuildMaster and frame.rulesViewAsMember == true
    local canEdit = isGuildMaster and not viewAsMember
    local connectionActive = connection and connection.active == true
    local progression = iRC:GetProgressionMode(rules)
    local maxLevelProgression = iRC:GetMaxLevelProgressionMode(rules)
    local enforcementRequiresIRC = progression ~= "NONE" or rules.raceLock == true or rules.classLock == true
        or rules.nativeTongueOnly == true or rules.sameRaceGroupsOnly == true or rules.guildGroupsOnly == true
    local guildFoundRuleActive = rules.guildFoundOnly == true or rules.level60GuildFound == true
    local entries = {
        {
            section = "Guild Connection",
            title = "iRC Guild Connection",
            description = "Controls whether this guild uses iRC rules, enforcement, verification, roster sharing, and community synchronization.",
            active = connectionActive,
            activeLabel = "ENABLED",
            inactiveLabel = iRC:Text("GUILD_CONNECTION_REQUIRED"),
            requiredWhenInactive = true,
            activation = true,
            set = function(value) return iRC:SetGuildConnectionActive(value) end,
        },
        {
            section = "Guild Connection",
            title = enforcementRequiresIRC and "iRC AddOn Required by Enforcement" or "Require iRC AddOn",
            description = enforcementRequiresIRC
                and "Automatically required while progression, Race-Locked, Class-Locked, or group enforcement rules are active."
                or "Requires every online guild member to run and respond with iRC, even when no progression or group rule is active.",
            active = enforcementRequiresIRC or rules.requireIRC == true,
            activeLabel = "REQUIRED",
            inactiveLabel = "OPTIONAL",
            locked = enforcementRequiresIRC,
            set = function(value) return iRC:SetConnectionRule("requireIRC", value) end,
        },
        {
            section = "Class-Locked",
            title = "Class-Locked Guild",
            description = "Requires every guild member to match the native Guild Master's class"
                .. (iRC:GetGuildClass() ~= "" and " (" .. iRC:GetClassDisplayName(iRC:GetGuildClass()) .. ")" or "")
                .. ". Enabling this disables Race-Locked.",
            active = rules.classLock == true,
            activeLabel = "ENFORCED",
            inactiveLabel = "NOT REQUIRED",
            set = function(value) return iRC:SetConnectionRule("classLock", value) end,
        },
        {
            section = "Race-Locked",
            title = "Race-Locked Guild",
            description = "Defines the guild as Race-Locked at every level and makes the dependent race and language rules available.",
            active = rules.raceLock == true,
            activeLabel = "ENFORCED",
            inactiveLabel = "NOT REQUIRED",
            set = function(value) return iRC:SetConnectionRule("raceLock", value) end,
        },
        {
            section = "Race-Locked",
            title = "Native Language Chat",
            description = "At levels 1–60, outgoing supported chat uses the character's native racial language while Race-Locked is enforced.",
            active = rules.raceLock == true and rules.nativeTongueOnly == true,
            activeLabel = "ENABLED",
            inactiveLabel = "DISABLED",
            available = rules.raceLock == true,
            dependencyDepth = 1,
            set = function(value) return iRC:SetConnectionRule("nativeTongueOnly", value) end,
        },
        {
            section = "Race-Locked",
            title = "Same-Race Groups",
            description = "From level " .. tostring(rules.sameRaceMinimumLevel or 1)
                .. (rules.allowLevel60MixedRaceGroups and " through level 59" or " through level 60")
                .. ", parties and raids may contain only characters of the guild's selected race.",
            active = rules.raceLock == true and rules.sameRaceGroupsOnly == true,
            activeLabel = "REQUIRED",
            inactiveLabel = "NOT REQUIRED",
            available = rules.raceLock == true,
            dependencyDepth = 1,
            set = function(value) return iRC:SetConnectionRule("sameRaceGroupsOnly", value) end,
        },
        {
            section = "Race-Locked",
            title = "Level 60 Mixed-Race Exception",
            description = "At level 60, mixed-race parties and raids are allowed; the same-race requirement still applies below level 60.",
            active = rules.raceLock == true and rules.sameRaceGroupsOnly == true
                and rules.allowLevel60MixedRaceGroups == true,
            available = rules.raceLock == true and rules.sameRaceGroupsOnly == true,
            activeLabel = "ALLOWED",
            inactiveLabel = "NOT ALLOWED",
            dependencyDepth = 2,
            set = function(value) return iRC:SetConnectionRule("allowLevel60MixedRaceGroups", value) end,
        },
        {
            section = "Self-Found",
            title = "Self-Found Progression",
            description = maxLevelProgression == "GUILD_FOUND"
                and "Characters must remain Self-Found from levels 1–59 and then follow the configured level 60 Guild-Found rule."
                or maxLevelProgression == "UNRESTRICTED"
                    and "Characters must remain Self-Found from levels 1–59; progression becomes unrestricted at level 60."
                or "Characters must remain Self-Found throughout levels 1–60.",
            active = progression == "SELF_FOUND",
            activeLabel = "REQUIRED",
            inactiveLabel = "NOT REQUIRED",
            set = function(value) return iRC:SetProgressionMode(value and "SELF_FOUND" or "NONE") end,
        },
        {
            section = "Self-Found",
            title = "Level 60 Guild-Found Transition",
            description = "Characters must be Self-Found during levels 1–59. Upon reaching level 60, Guild-Found rules replace the Self-Found requirement.",
            active = progression == "SELF_FOUND" and maxLevelProgression == "GUILD_FOUND",
            available = progression == "SELF_FOUND",
            activeLabel = "ENABLED",
            inactiveLabel = "DISABLED",
            dependencyDepth = 1,
            set = function(value) return iRC:SetMaxLevelProgressionMode(value and "GUILD_FOUND" or "SELF_FOUND") end,
        },
        {
            section = "Self-Found",
            title = "Level 60 Unrestricted Transition",
            description = "Characters must be Self-Found during levels 1–59. At level 60, the progression restriction is removed.",
            active = progression == "SELF_FOUND" and maxLevelProgression == "UNRESTRICTED",
            available = progression == "SELF_FOUND",
            dependencyDepth = 1,
            activeLabel = "ENABLED",
            inactiveLabel = "DISABLED",
            set = function(value) return iRC:SetMaxLevelProgressionMode(value and "UNRESTRICTED" or "SELF_FOUND") end,
        },
        {
            section = "Guild-Found",
            title = "Guild-Found Progression",
            description = "Characters must follow Guild-Found item, money, and trade restrictions throughout levels 1–60.",
            active = progression == "GUILD_FOUND",
            activeLabel = "REQUIRED",
            inactiveLabel = "NOT REQUIRED",
            set = function(value) return iRC:SetProgressionMode(value and "GUILD_FOUND" or "NONE") end,
        },
        {
            section = "Guild-Found",
            title = "Self-Found or Guild-Found Progression",
            description = "Throughout levels 1–60, each character may qualify through either verified Self-Found or verified Guild-Found progression.",
            active = progression == "SELF_FOUND_OR_GUILD_FOUND",
            activeLabel = "REQUIRED",
            inactiveLabel = "NOT REQUIRED",
            set = function(value) return iRC:SetProgressionMode(value and "SELF_FOUND_OR_GUILD_FOUND" or "NONE") end,
        },
        {
            section = "Group Rules",
            title = "Guild-Only Groups",
            description = "From level " .. tostring(rules.guildGroupsMinimumLevel or 1)
                .. " through level 60, parties and raids may contain only members of this guild.",
            active = rules.guildGroupsOnly == true,
            activeLabel = "REQUIRED",
            inactiveLabel = "NOT REQUIRED",
            set = function(value) return iRC:SetConnectionRule("guildGroupsOnly", value) end,
        },
        {
            section = "Guild-Found",
            title = "Approved Guild-Found Exceptions",
            description = "Allow the guild's selected trade and outgoing-mail exceptions. Incoming mail still requires a verified guild sender.",
            active = guildFoundRuleActive and rules.guildFoundTradeExceptions == true,
            available = guildFoundRuleActive,
            activeLabel = "ALLOWED",
            inactiveLabel = "NOT ALLOWED",
            dependencyDepth = 1,
            set = function(value) return iRC:SetConnectionRule("guildFoundTradeExceptions", value) end,
        },
        {
            section = "Guild Features",
            title = "Guild Member Map",
            description = "At every level, participating guild members may share their current position and appear as pins on the world map.",
            active = rules.guildMapEnabled == true,
            activeLabel = "ENABLED",
            inactiveLabel = "DISABLED",
            set = function(value) return iRC:SetConnectionRule("guildMapEnabled", value) end,
        },
        {
            section = "Announcements",
            title = "Level Announcements",
            description = "Announce every 10-level milestone from the selected starting level.",
            active = rules.enableGuildLevel60Message == true,
            activeLabel = "ENABLED",
            inactiveLabel = "DISABLED",
            set = function(value) return iRC:SetConnectionRule("enableGuildLevel60Message", value) end,
            settingOptions = { 10, 20, 30, 40, 50, 60 },
            settingValue = tonumber(rules.guildLevelAnnouncementMinimum) or 60,
            settingText = function(value) return "First announced milestone: Level " .. tostring(value) end,
            setTarget = function(value) return iRC:SetGuildAnnouncementTarget("guildLevelAnnouncementMinimum", value) end,
        },
        {
            section = "Announcements",
            title = "Profession Announcements",
            description = "Announce every 75-skill milestone from the selected starting skill.",
            active = rules.enableGuildProfessionMessage == true,
            activeLabel = "ENABLED",
            inactiveLabel = "DISABLED",
            set = function(value) return iRC:SetConnectionRule("enableGuildProfessionMessage", value) end,
            settingOptions = { 75, 150, 225, 300 },
            settingValue = tonumber(rules.guildProfessionAnnouncementSkill) or 300,
            settingText = function(value) return "First announced milestone: " .. tostring(value) end,
            setTarget = function(value) return iRC:SetGuildAnnouncementTarget("guildProfessionAnnouncementSkill", value) end,
        },
        {
            section = "Announcements",
            title = "Hardcore Death Guild Announcements",
            description = iRC:IsOfficialHardcoreRealm()
                and "On this official Hardcore realm, send a guild-chat announcement when a character permanently dies at any level."
                or "Available only on official Hardcore realms. Death announcements remain disabled on this realm.",
            active = iRC:IsOfficialHardcoreRealm() and rules.enableGuildDeathMessage == true,
            available = iRC:IsOfficialHardcoreRealm(),
            activeLabel = "ENABLED",
            inactiveLabel = "DISABLED",
            set = function(value) return iRC:SetConnectionRule("enableGuildDeathMessage", value) end,
        },
    }

    local visible = {}
    for sourceIndex, entry in ipairs(entries) do
        entry.sourceIndex = sourceIndex
        -- Preserve the configured rules while the connection is disabled,
        -- but do not present any of them as currently enforced.
        if not entry.activation and not connectionActive then entry.active = false end
        if canEdit or entry.active or entry.activation then visible[#visible + 1] = entry end
    end
    local sectionOrder = {
        ["Guild Connection"] = 1, ["Guild Features"] = 2, Announcements = 3,
        ["Class-Locked"] = 4, ["Race-Locked"] = 5, ["Group Rules"] = 6,
        ["Self-Found"] = 7, ["Guild-Found"] = 8,
    }
    table.sort(visible, function(a, b)
        local aOrder, bOrder = sectionOrder[a.section] or 99, sectionOrder[b.section] or 99
        if aOrder ~= bOrder then return aOrder < bOrder end
        return a.sourceIndex < b.sourceIndex
    end)
    if not frame.rulesEmpty then
        frame.rulesEmpty = frame.scrollContent:CreateFontString(nil, "OVERLAY", "GameFontDisable")
        frame.rulesEmpty:SetPoint("TOPLEFT", frame.scrollContent, "TOPLEFT", 14, -14)
        frame.rulesEmpty:SetPoint("RIGHT", frame.scrollContent, "RIGHT", -14, 0)
        frame.rulesEmpty:SetJustifyH("LEFT")
        frame.rulesEmpty:SetText("No active guild rules have been published.")
    end
    frame.rulesEmpty:SetShown(#visible == 0)
    frame.ruleRows = frame.ruleRows or {}
    frame.ruleSectionHeaders = frame.ruleSectionHeaders or {}
    local sectionIndex, yOffset, lastSection = 0, 0, nil
    for index, entry in ipairs(visible) do
        if entry.section ~= lastSection then
            sectionIndex = sectionIndex + 1
            local header = frame.ruleSectionHeaders[sectionIndex]
            if not header then
                header = CreateFrame("Frame", nil, frame.scrollContent, "BackdropTemplate")
                header:SetHeight(22)
                createBackdrop(header, { 0.13, 0.085, 0.035, 0.96 }, { 0.48, 0.35, 0.16, 1 })
                header.text = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                header.text:SetPoint("LEFT", header, "LEFT", 12, 0)
                header.text:SetTextColor(unpack(COLORS.gold))
                frame.ruleSectionHeaders[sectionIndex] = header
            end
            header:ClearAllPoints()
            header:SetPoint("TOPLEFT", frame.scrollContent, "TOPLEFT", 0, -yOffset)
            header:SetPoint("TOPRIGHT", frame.scrollContent, "TOPRIGHT", 0, -yOffset)
            header.text:SetText(entry.section)
            header:Show()
            yOffset = yOffset + 27
            lastSection = entry.section
        end
        local row = frame.ruleRows[index]
        if not row then
            row = makeGuildRuleRow(frame.scrollContent, index)
            frame.ruleRows[index] = row
        end
        local dependencyDepth = tonumber(entry.dependencyDepth) or 0
        local leftInset = 10 + dependencyDepth * 18
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", frame.scrollContent, "TOPLEFT", leftInset, -yOffset)
        row:SetPoint("TOPRIGHT", frame.scrollContent, "TOPRIGHT", -10, -yOffset)
        row.dependencyVertical:ClearAllPoints()
        row.dependencyHorizontal:ClearAllPoints()
        if dependencyDepth > 0 then
            -- Draw an L from the dependency branch above into this rule card.
            row.dependencyVertical:SetPoint("TOPLEFT", row, "TOPLEFT", -10, 7)
            row.dependencyVertical:SetPoint("BOTTOMLEFT", row, "LEFT", -10, 0)
            row.dependencyHorizontal:SetPoint("LEFT", row.dependencyVertical, "BOTTOMLEFT", 0, 0)
            row.dependencyHorizontal:SetPoint("RIGHT", row, "LEFT", 1, 0)
            row.dependencyVertical:Show()
            row.dependencyHorizontal:Show()
        else
            row.dependencyVertical:Hide()
            row.dependencyHorizontal:Hide()
        end
        row.title:SetText(entry.title)
        row.description:SetText(entry.description)
        local hasSetting = type(entry.settingOptions) == "table" and #entry.settingOptions > 0
        local rowHeight = hasSetting and 56 or 44
        row:SetHeight(rowHeight)
        row.description:ClearAllPoints()
        row.description:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -1)
        row.description:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -127, hasSetting and 21 or 4)
        row.stateBackground:ClearAllPoints()
        row.stateBackground:SetPoint("RIGHT", row, "RIGHT", -9, hasSetting and 8 or 0)
        if hasSetting then
            local settingEditable = canEdit and connectionActive and entry.available ~= false and entry.active == true
            local currentEntry = entry
            local selected = 1
            for optionIndex, option in ipairs(currentEntry.settingOptions) do
                if option == currentEntry.settingValue then selected = optionIndex break end
            end
            row.setting:SetText(entry.settingText and entry.settingText(entry.settingValue) or tostring(entry.settingValue))
            row.setting:SetTextColor(settingEditable and 0.78 or 0.42, settingEditable and 0.78 or 0.42,
                settingEditable and 0.78 or 0.42)
            row.setting:Show()
            local function styleSettingArrow(button, enabled)
                button:SetEnabled(enabled)
                button:SetAlpha(enabled and 1 or 0.65)
                button.text:SetTextColor(enabled and COLORS.gold[1] or 0.42,
                    enabled and COLORS.gold[2] or 0.42, enabled and COLORS.gold[3] or 0.42)
                button:SetBackdropColor(enabled and 0.08 or 0.045, enabled and 0.06 or 0.045,
                    enabled and 0.035 or 0.045, enabled and 0.98 or 0.72)
                button:SetBackdropBorderColor(enabled and 0.52 or 0.22, enabled and 0.38 or 0.22,
                    enabled and 0.17 or 0.22, enabled and 1 or 0.72)
            end
            local previousEnabled = settingEditable and selected > 1
            local nextEnabled = settingEditable and selected < #currentEntry.settingOptions
            styleSettingArrow(row.settingPrevious, previousEnabled)
            styleSettingArrow(row.settingNext, nextEnabled)
            local function changeSetting(direction)
                if not settingEditable or direction < 0 and not previousEnabled
                    or direction > 0 and not nextEnabled then return end
                local targetIndex = selected + direction
                if currentEntry.setTarget(currentEntry.settingOptions[targetIndex]) ~= false then UI:Refresh() end
            end
            row.settingPrevious:SetScript("OnClick", function() changeSetting(-1) end)
            row.settingNext:SetScript("OnClick", function() changeSetting(1) end)
            row.settingPrevious:Show()
            row.settingNext:Show()
        else
            row.setting:Hide()
            row.settingPrevious:Hide()
            row.settingNext:Hide()
        end
        row.state:SetText(entry.active and (entry.activeLabel or "ACTIVE") or (entry.inactiveLabel or "INACTIVE"))
        local locked = entry.locked == true
        local editable = canEdit and (entry.activation or connectionActive) and entry.available ~= false and not locked
        local blocked = canEdit and not editable and not locked
        local currentEntry, currentEditable = entry, editable
        row:SetEnabled(editable and true or false)
        row:SetAlpha(blocked and 0.45 or 1)
        row.title:SetTextColor(blocked and 0.62 or 1, blocked and 0.62 or 1, blocked and 0.62 or 1)
        row.description:SetTextColor(blocked and 0.42 or 0.62, blocked and 0.42 or 0.62, blocked and 0.42 or 0.62)
        local requiredWarning = entry.requiredWhenInactive and not entry.active
        row.state:SetTextColor(requiredWarning and 1 or (blocked and 0.50 or (entry.active and 0.25 or 0.62)),
            requiredWarning and 0.18 or (blocked and 0.50 or (entry.active and 1 or 0.62)),
            requiredWarning and 0.12 or (blocked and 0.50 or (entry.active and 0.35 or 0.62)))
        row.stateBackground:SetColorTexture(requiredWarning and 0.24 or (entry.active and 0.04 or 0.10),
            requiredWarning and 0.025 or (entry.active and 0.24 or 0.085),
            requiredWarning and 0.02 or (entry.active and 0.08 or 0.06), blocked and 0.32 or 0.82)
        row.accent:SetColorTexture(blocked and 0.35 or (entry.active and 0.20 or 0.62),
            blocked and 0.35 or (entry.active and 0.86 or 0.42),
            blocked and 0.35 or (entry.active and 0.30 or 0.18), 1)
        row:SetBackdropColor(entry.active and 0.045 or 0.075, entry.active and 0.12 or 0.065,
            entry.active and 0.055 or 0.05, editable and 0.98 or 0.72)
        row:SetBackdropBorderColor(requiredWarning and 0.85 or (entry.active and 0.20 or 0.30),
            requiredWarning and 0.12 or (entry.active and 0.72 or 0.26),
            requiredWarning and 0.08 or (entry.active and 0.27 or 0.19), 1)
        row:SetScript("OnClick", function()
            if not currentEditable then return end
            if currentEntry.activation and currentEntry.active then
                UI:ConfirmDisableGuildConnection()
                return
            end
            if currentEntry.set(not currentEntry.active) ~= false then UI:Refresh() end
        end)
        row:Show()
        yOffset = yOffset + rowHeight + 4
    end
    for index = #visible + 1, #frame.ruleRows do frame.ruleRows[index]:Hide() end
    for index = sectionIndex + 1, #frame.ruleSectionHeaders do frame.ruleSectionHeaders[index]:Hide() end

    frame.scrollContent:SetHeight(math.max(1, yOffset))
    frame.contentTitle:SetText("Guild Rules")
    if viewAsMember then
        frame.contentSubtitle:SetText("Member preview: only active guild rules are shown.")
    elseif canEdit then
        frame.contentSubtitle:SetText(connectionActive
            and "Click a rule to activate or deactivate it. Race-Locked can be combined with Self-Found or Guild-Found progression."
            or "Enable iRC for this guild to configure and synchronize guild rules.")
    else
        frame.contentSubtitle:SetText(connectionActive
            and "Active guild rules. Only the Guild Master can change this ruleset."
            or iRC:Text("CONNECTION_DETAIL_INACTIVE",
                connection and connection.guildName or (GetGuildInfo and GetGuildInfo("player")) or "this guild"))
    end
end

-- Public guild directory --------------------------------------------------

local function formatNumber(value)
    local number = math.floor(tonumber(value) or 0)
    local sign = number < 0 and "-" or ""
    local digits = tostring(math.abs(number)):reverse():gsub("(%d%d%d)", "%1,")
    return sign .. digits:reverse():gsub("^,", "")
end

local function getClassColor(class)
    local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class] or FALLBACK_CLASS_COLORS[class]
    if not color then color = FALLBACK_CLASS_COLORS[class] or { 0.50, 0.50, 0.50 } end
    return color.r or color[1], color.g or color[2], color.b or color[3]
end

local CLASS_SHORT_NAMES = {
    WARRIOR = "War", PALADIN = "Pal", HUNTER = "Hun", ROGUE = "Rog", PRIEST = "Pri", SHAMAN = "Sha", MAGE = "Mag", WARLOCK = "Lock", DRUID = "Dru",
}
local CLASS_BREAKDOWN_ORDER = {
    "WARRIOR", "HUNTER", "MAGE", "ROGUE", "PRIEST", "WARLOCK", "PALADIN", "DRUID", "SHAMAN",
}

local function classBreakdownTitle(group)
    local mode = group and group.classBreakdownMode or "ALL"
    if mode == "MAX" then return iRC:Text("GUILD_STATS_CLASS_BREAKDOWN_MAX") end
    if mode == "RANGE" then
        return iRC:Text("GUILD_STATS_CLASS_BREAKDOWN_RANGE",
            tonumber(group.classBreakdownMinLevel) or 1, tonumber(group.classBreakdownMaxLevel) or 60)
    end
    return iRC:Text("GUILD_STATS_CLASS_BREAKDOWN")
end

local function updateClassBreakdown(card, classes, totalMembers)
    local classGroups = {}
    totalMembers = 0
    for _, class in ipairs(CLASS_BREAKDOWN_ORDER) do
        local count = tonumber((classes or {})[class]) or 0
        if count > 0 then
            classGroups[#classGroups + 1] = { class = class, count = count }
            totalMembers = totalMembers + count
        end
    end
    local usedWidth = 0
    local availableWidth = math.max(1, (card:GetWidth() or 651) - 36)
    for index, group in ipairs(classGroups) do
        local share = totalMembers > 0 and group.count / totalMembers or 0
        local percent = math.floor(share * 100 + 0.5)
        local segment = card.classSegments[index]
        if not segment then
            segment = CreateFrame("Frame", nil, card.classBar, "BackdropTemplate")
            segment:SetHeight(10)
            segment:SetBackdrop({
                bgFile = "Interface\\Buttons\\WHITE8X8",
                edgeFile = "Interface\\Buttons\\WHITE8X8",
                edgeSize = 1,
            })
            segment:EnableMouse(true)
            segment:SetScript("OnEnter", function(self)
                if not GameTooltip or not self.className then return end
                GameTooltip:SetOwner(self, "ANCHOR_TOP")
                GameTooltip:SetText(self.className, self.red or 1, self.green or 1, self.blue or 1)
                GameTooltip:AddLine(iRC:Text("GUILD_STATS_CLASS_MEMBERS", self.count or 0), 1, 1, 1)
                GameTooltip:AddLine(iRC:Text("GUILD_STATS_CLASS_SHARE", self.percent or 0), 0.75, 0.75, 0.75)
                GameTooltip:Show()
            end)
            segment:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
            card.classSegments[index] = segment
        end
        segment:ClearAllPoints()
        segment:SetPoint("LEFT", card.classBar, "LEFT", 2 + usedWidth, 0)
        local width = index == #classGroups and availableWidth - usedWidth or math.floor(availableWidth * share)
        segment:SetWidth(math.max(1, width))
        local red, green, blue = getClassColor(group.class)
        segment:SetBackdropColor(red, green, blue, 1)
        segment:SetBackdropBorderColor(0.02, 0.02, 0.02, 1)
        segment.className = _G["LOCALIZED_CLASS_NAMES_MALE"] and _G["LOCALIZED_CLASS_NAMES_MALE"][group.class]
            or group.class:sub(1, 1) .. group.class:sub(2):lower()
        segment.count = group.count
        segment.percent = share * 100
        segment.red, segment.green, segment.blue = red, green, blue
        segment:Show()
        local label = card.classLabels[index]
        if not label then
            label = (card.details or card):CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            label:SetJustifyH("CENTER")
            card.classLabels[index] = label
        end
        label:ClearAllPoints()
        label:SetPoint("BOTTOMLEFT", card.classBar, "TOPLEFT", 2 + usedWidth, 2)
        label:SetWidth(math.max(1, width))
        label:SetText((CLASS_SHORT_NAMES[group.class] or group.class) .. " " .. (percent == 0 and "<1" or percent) .. "%")
        label:SetTextColor(red, green, blue)
        label:SetShown(share >= 0.10)
        usedWidth = usedWidth + width
    end
    for index = #classGroups + 1, #card.classSegments do card.classSegments[index]:Hide() end
    for index = #classGroups + 1, #card.classLabels do card.classLabels[index]:Hide() end
    card.classText:SetText(#classGroups == 0 and iRC:Text("GUILD_STATS_NO_DATA") or "")
end

local function updateRaceBreakdown(card, races, totalMembers)
    local counts, reported = {}, 0
    for race, count in pairs(type(races) == "table" and races or {}) do
        if type(count) == "number" and count > 0 then counts[race], reported = count, reported + count end
    end
    local total = math.max(reported, tonumber(totalMembers) or 0)
    -- Unreported members stay unknown instead of inflating the known races.
    if reported > 0 and total > reported then counts.UNKNOWN = (counts.UNKNOWN or 0) + total - reported end
    local groups = guildRaceDistribution(counts, total)
    local availableWidth = math.max(1, (card:GetWidth() or 651) - 36)
    local usedWidth = 0
    for index, group in ipairs(groups) do
        local share = group.total / total
        local width = index == #groups and availableWidth - usedWidth or math.floor(availableWidth * share)
        local color = RACE_COLORS[group.race] or RACE_COLORS.Unknown
        local segment = card.raceSegments[index]
        if not segment then
            segment = CreateFrame("Frame", nil, card.raceBar, "BackdropTemplate")
            segment:SetHeight(10)
            segment:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8",
                edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
            segment:EnableMouse(true)
            segment:SetScript("OnEnter", function(self)
                if not GameTooltip then return end
                GameTooltip:SetOwner(self, "ANCHOR_TOP")
                GameTooltip:SetText(self.raceName, unpack(self.color))
                GameTooltip:AddLine(iRC:Text("GUILD_STATS_CLASS_MEMBERS", self.count), 1, 1, 1)
                GameTooltip:AddLine(iRC:Text("GUILD_STATS_CLASS_SHARE", self.percent), 0.75, 0.75, 0.75)
                GameTooltip:Show()
            end)
            segment:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
            card.raceSegments[index] = segment
        end
        segment:ClearAllPoints()
        segment:SetPoint("LEFT", card.raceBar, "LEFT", 2 + usedWidth, 0)
        segment:SetWidth(math.max(1, width))
        segment:SetBackdropColor(color[1], color[2], color[3], 1)
        segment:SetBackdropBorderColor(0.02, 0.02, 0.02, 1)
        segment.raceName, segment.count, segment.percent, segment.color = group.label, group.total, share * 100, color
        segment:Show()
        local label = card.raceLabels[index]
        if not label then
            label = card.details:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            label:SetJustifyH("CENTER")
            label:SetWordWrap(false)
            card.raceLabels[index] = label
        end
        label:ClearAllPoints()
        label:SetPoint("BOTTOMLEFT", card.raceBar, "TOPLEFT", 2 + usedWidth, 2)
        label:SetWidth(math.max(1, width))
        label:SetText(group.label .. " " .. (group.percent == 0 and "<1" or group.percent) .. "%")
        label:SetTextColor(unpack(color))
        label:SetShown(share >= 0.10 and label:GetStringWidth() <= width - 4)
        usedWidth = usedWidth + width
    end
    for index = #groups + 1, #card.raceSegments do card.raceSegments[index]:Hide() end
    for index = #groups + 1, #card.raceLabels do card.raceLabels[index]:Hide() end
    card.racesText:SetText(#groups == 0 and "No race data reported yet." or "")
end

local function guildCardKey(group)
    local realm = not iRC:IsForeverClient() and tostring(group.serverName or ""):lower() or ""
    return tostring(group.serverRuleset or "") .. ":" .. realm
        .. ":" .. string.lower(tostring(group.guildName or "")) .. "@" .. tostring(group.race or "")
end

local function getActiveRuleLines(group)
    if not group.rulesKnown or type(group.rules) ~= "table" then return { iRC:Text("GUILD_STATS_RULES_UNKNOWN") } end
    local rules, lines = group.rules, {}
    if rules.requireIRC then lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_REQUIRE_IRC") end
    if rules.classLock then lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_CLASS_LOCK", iRC:GetClassDisplayName(rules.guildClass)) end
    if rules.raceLock then lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_RACE_LOCK") end
    if rules.raceLock and rules.nativeTongueOnly then lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_NATIVE_TONGUE") end
    local progressionMode = iRC:GetProgressionMode(rules)
    if progressionMode == "GUILD_FOUND" then
        lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_GUILD_FOUND")
    elseif progressionMode == "SELF_FOUND_OR_GUILD_FOUND" then
        lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_HYBRID")
    elseif progressionMode == "SELF_FOUND" then
        local maxMode = iRC:GetMaxLevelProgressionMode(rules)
        if maxMode == "GUILD_FOUND" then lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_SELF_FOUND_TO_GF")
        elseif maxMode == "UNRESTRICTED" then lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_SELF_FOUND_TO_FREE")
        else lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_SELF_FOUND_REMAIN") end
    else
        lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_NO_PROGRESSION")
    end
    if rules.raceLock and rules.sameRaceGroupsOnly then lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_SAME_RACE", rules.sameRaceMinimumLevel or 1) end
    if rules.raceLock and rules.allowLevel60MixedRaceGroups then lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_MIXED_RACE_60") end
    if rules.guildGroupsOnly then lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_GUILD_ONLY", rules.guildGroupsMinimumLevel or 1) end
    if rules.guildFoundTradeExceptions then lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_TRADE_EXCEPTIONS") end
    if rules.guildMapEnabled then lines[#lines + 1] = iRC:Text("GUILD_STATS_RULE_GUILD_MAP") end
    if #lines == 0 then lines[1] = iRC:Text("GUILD_STATS_NO_ACTIVE_RULES") end
    for index, line in ipairs(lines) do lines[index] = "- " .. line end
    return lines
end

local function guildCardContacts(group)
    local contacts, index = {}, 0
    local onlineMask = math.floor(tonumber(group.guildContactsOnlineMask) or 0)
    local fresh = tonumber(group.timestamp) and time() - tonumber(group.timestamp) <= 1800
    for rawName in tostring(group.guildContacts or ""):gmatch("[^,]+") do
        local name = rawName:match("^%s*(.-)%s*$")
        if name ~= "" and #contacts < 5 then
            index = index + 1
            contacts[#contacts + 1] = { name = name, order = index,
                online = fresh == true and math.floor(onlineMask / (2 ^ (index - 1))) % 2 == 1 }
        end
    end
    table.sort(contacts, function(a, b)
        if a.online ~= b.online then return a.online end
        return a.order < b.order
    end)
    return contacts
end

local function measureGuildText(text, width, fontObject)
    if not UI.guildTextMeasure then
        UI.guildTextMeasure = UIParent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        UI.guildTextMeasure:SetWordWrap(true)
        UI.guildTextMeasure:Hide()
    end
    local measure = UI.guildTextMeasure
    measure:SetFontObject(fontObject or "GameFontHighlightSmall")
    measure:SetWidth(math.max(1, width))
    measure:SetText(text)
    return math.max(14, measure:GetStringHeight())
end

-- Legacy reports a full-clear challenge for each raid, not individual boss kills.
local RAID_PROGRESS_INFO = {
    [62035] = { name = "Barrow Deeps", bosses = 8 },
    [62034] = { name = "Hyjal Summit", bosses = 13 },
    [684] = { name = "Onyxia's Lair", bosses = 1 },
}

local function guildProgressText(group)
    local lines = {}
    local pve = group.progress and group.progress.PVE
    if pve and pve.raids and #pve.raids > 0 then
        for _, raid in ipairs(pve.raids) do
            local info = RAID_PROGRESS_INFO[raid.id]
            local bosses = info and info.bosses or 1
            local clearedBosses = raid.state == "NONE" and 0 or bosses
            local color = raid.state == "CLEARED" and iRC.Colors.Green
                or raid.state == "YELLOW" and iRC.Colors.Yellow or iRC.Colors.Gray
            local state = raid.state == "NONE" and "Not cleared" or "Cleared"
            lines[#lines + 1] = (info and info.name or "Raid") .. ": "
                .. color .. state .. " (" .. clearedBosses .. "/" .. bosses .. ")" .. iRC.Colors.Reset
        end
    else
        lines[#lines + 1] = iRC.Colors.Gray .. "PvE: No raid progress reported." .. iRC.Colors.Reset
    end
    local pvp = group.progress and group.progress.PVP
    if pvp and pvp.score ~= nil then
        local title = pvp.highestRank > 0 and iRC.Progress
            and iRC.Progress:GetPVPRankTitle(pvp.highestRank, group.faction) or nil
        lines[#lines + 1] = "PvP: " .. (title or "No title")
            .. (pvp.highestRank > 0 and " (Rank " .. pvp.highestRank .. ")" or "")
            .. "  |  Guild score: " .. pvp.score
        lines[#lines + 1] = "Score adds each member's highest rank once."
        if pvp.total > 0 then
            lines[#lines + 1] = "Legacy challenges: " .. pvp.completed .. "/" .. pvp.total
        end
    else
        lines[#lines + 1] = iRC.Colors.Gray .. "PvP: No rank reported." .. iRC.Colors.Reset
    end
    return table.concat(lines, "\n")
end

local function guildCardLayout(group, expanded, width)
    if not expanded then return { height = GUILD_DIRECTORY_ROW_HEIGHT } end
    width = tonumber(width) or 0
    width = width > 0 and width or 651
    local innerWidth = width - 40
    local columnGap = 20
    local columnWidth = math.max(1, (innerWidth - columnGap) / 2)
    local description = tostring(group.guildDescription or ""):match("^%s*(.-)%s*$")
    if description == "" then description = iRC:Text("GUILD_STATS_NO_DESCRIPTION") end
    local rules = table.concat(getActiveRuleLines(group), "\n")
    local layout = { description = description, rules = rules, guildNameTop = GUILD_DIRECTORY_ROW_HEIGHT + 12,
        columnWidth = columnWidth, rightX = 20 + columnWidth + columnGap }
    layout.guildNameHeight = measureGuildText(group.guildName or iRC:Text("GUILD_STATS_UNKNOWN_GUILD"), innerWidth, "GameFontNormalLarge")
    layout.metadataTop = layout.guildNameTop + layout.guildNameHeight + 6
    local columnsTop = layout.metadataTop + 27
    layout.descriptionTitle = columnsTop
    layout.descriptionTop = layout.descriptionTitle + 19
    layout.descriptionHeight = measureGuildText(description, columnWidth)
    layout.rulesTitle = columnsTop
    layout.rulesTop = layout.rulesTitle + 19
    layout.rulesHeight = measureGuildText(rules, columnWidth)
    layout.progress = guildProgressText(group)
    layout.progressTitle = layout.descriptionTop + layout.descriptionHeight + 12
    layout.progressTop = layout.progressTitle + 19
    layout.progressHeight = measureGuildText(layout.progress, columnWidth)
    layout.contacts = guildCardContacts(group)
    layout.contactsTitle = layout.rulesTop + layout.rulesHeight + 12
    layout.contactsTop = layout.contactsTitle + 19
    layout.contactsHeight = #layout.contacts > 0 and #layout.contacts * 23
        or measureGuildText(iRC:Text("GUILD_STATS_NO_CONTACTS"), columnWidth)
    local columnsBottom = math.max(layout.progressTop + layout.progressHeight,
        layout.contactsTop + layout.contactsHeight)
    layout.classesTitle = columnsBottom + 17
    layout.statsTop = layout.classesTitle + 20
    layout.stats = iRC:Text("GUILD_DIRECTORY_LEVEL_STATS", formatNumber(group.membersLevel60 or 0),
        group.activeLevel60 ~= nil and formatNumber(group.activeLevel60) or "?",
        string.format("%.1f", tonumber(group.averageLevel) or 0))
    layout.statsHeight = measureGuildText(layout.stats, innerWidth)
    layout.classText = layout.statsTop + layout.statsHeight + 5
    layout.classBar = layout.classText + 18
    layout.racesTitle = layout.classBar + 26
    layout.racesTop = layout.racesTitle + 19
    layout.raceBar = layout.racesTop + 18
    layout.height = layout.raceBar + 27
    return layout
end

local function guildCardHeight(group, forceExpanded, width)
    local expanded = forceExpanded
    if expanded == nil then expanded = expandedGuildCards[guildCardKey(group)] == true end
    return guildCardLayout(group, expanded, width).height
end

local function guildCardGap(group)
    return expandedGuildCards[guildCardKey(group)] == true and 8 or 1
end

local function guildReportAge(group)
    local timestamp = tonumber(group.timestamp)
    if not timestamp or timestamp <= 0 then return iRC:Text("RULESET_METADATA_UNKNOWN") end
    local elapsed = math.max(0, time() - timestamp)
    if elapsed < 60 then return iRC:Text("GUILD_DIRECTORY_UPDATED_NOW") end
    if elapsed < 3600 then return iRC:Text("GUILD_DIRECTORY_UPDATED_MINUTES", math.floor(elapsed / 60)) end
    if elapsed < 86400 then return iRC:Text("GUILD_DIRECTORY_UPDATED_HOURS", math.floor(elapsed / 3600)) end
    return iRC:Text("GUILD_DIRECTORY_UPDATED_DATE", date("%Y-%m-%d", timestamp))
end

local function guildRowReportAge(group)
    local timestamp = tonumber(group.timestamp)
    if not timestamp or timestamp <= 0 then return "?" end
    local elapsed = math.max(0, time() - timestamp)
    if elapsed < 60 then return iRC:Text("GUILD_DIRECTORY_AGE_NOW") end
    if elapsed < 3600 then return iRC:Text("GUILD_DIRECTORY_AGE_MINUTES", math.floor(elapsed / 60)) end
    if elapsed < 86400 then return iRC:Text("GUILD_DIRECTORY_AGE_HOURS", math.floor(elapsed / 3600)) end
    return iRC:Text("GUILD_DIRECTORY_AGE_DAYS", math.floor(elapsed / 86400))
end

local function guildDirectoryStatLabels(sortKey)
    if sortKey == "PVE" then
        return { { "Cleared", "Green: full clear. Yellow: at least half the required team." } }
    elseif sortKey == "PVP" then
        return { { "Rank", "Highest PvP title reached" }, { "Score", "Sum of members' highest PvP ranks" },
            { "Legacy", "PvP Legacy challenges earned" } }
    end
    return { { iRC:Text("GUILD_DIRECTORY_COLUMN_ACTIVE"), iRC:Text("GUILD_DIRECTORY_ACTIVE") },
        { iRC:Text("GUILD_DIRECTORY_COLUMN_PEAK"), iRC:Text("GUILD_DIRECTORY_PEAK") },
        { iRC:Text("GUILD_DIRECTORY_COLUMN_MEMBERS"), iRC:Text("GUILD_DIRECTORY_MEMBERS") } }
end

local function guildDirectoryStatValues(group, sortKey)
    if sortKey == "PVE" then
        local progress = group.progress and group.progress.PVE
        return { progress and progress.completed }
    elseif sortKey == "PVP" then
        local progress = group.progress and group.progress.PVP
        return { progress and progress.highestRank, progress and progress.score, progress and progress.completed }
    end
    return { group.activeMembers, group.activePlayers, group.members }
end

local function setRaceCard(card, group, forceExpanded, sortKey)
    local rules = group and group.rulesKnown and group.rules
    local rawClassColor = rules and rules.classLock == true
        and (RAID_CLASS_COLORS and RAID_CLASS_COLORS[iRC:NormalizeGuildClass(rules.guildClass)]
            or FALLBACK_CLASS_COLORS[iRC:NormalizeGuildClass(rules.guildClass)])
    local classColor = rawClassColor and {
        rawClassColor.r or rawClassColor[1], rawClassColor.g or rawClassColor[2], rawClassColor.b or rawClassColor[3],
    }
    local accent = classColor or rules and rules.raceLock == true and (RACE_COLORS[group.race] or RACE_COLORS.Unknown)
        or isGuildFoundRules(rules) and { 0.30, 1, 0.35 } or RACE_COLORS.Unknown
    card.rowAccent:SetColorTexture(accent[1], accent[2], accent[3], 1)
    card.accent:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], 1)
    setGuildCardIcon(card.icon, group)
    card.race:SetText(group.guildName or iRC:Text("GUILD_STATS_UNKNOWN_GUILD"))
    card.tag:SetText(getGuildCardTags(group, true))
    card.tag:SetTextColor(1, 1, 1)
    card.tag:Show()
    local values = guildDirectoryStatValues(group, sortKey)
    local statLabels = guildDirectoryStatLabels(sortKey)
    local columns = guildDirectoryRowColumns(card:GetWidth(), sortKey)
    local width = columns.width
    card.race:ClearAllPoints()
    card.race:SetPoint("TOPLEFT", card, "TOPLEFT", columns.nameLeft, -5)
    card.race:SetWidth(columns.nameWidth)
    card.origin:ClearAllPoints()
    card.origin:SetPoint("TOPLEFT", card, "TOPLEFT", columns.nameLeft, -22)
    card.origin:SetWidth(columns.nameWidth)
    local origin = iRC:GetGuildDirectoryRulesetLabel(group.serverRuleset)
    if not iRC:IsForeverClient() and group.serverName and group.serverName ~= "" then
        origin = group.serverName .. " · " .. origin
    end
    card.origin:SetText("[" .. origin .. "]")
    card.tag:ClearAllPoints()
    card.tag:SetPoint("TOPLEFT", card, "TOPLEFT", columns.tagLeft, -14)
    card.tag:SetWidth(columns.tagWidth)
    for index, stat in ipairs(card.stats) do
        local label = statLabels[index]
        stat:SetShown(label ~= nil)
        if label then
            stat:ClearAllPoints()
            stat:SetPoint("TOPLEFT", card, "TOPLEFT", columns.firstStat + (index - 1) * columns.statStep, 0)
            stat:SetWidth(columns.statWidth)
            stat.label:SetText(label[2])
            stat.value:SetText(values[index] ~= nil and formatNumber(values[index]) or "-")
            stat.tooltipValue = nil
            if sortKey == "PVE" and index == 1 and values[index] ~= nil then
                local full = tonumber(values[index]) or 0
                local half = tonumber(group.progress.PVE.partial) or 0
                stat.value:SetText((full > 0 and (iRC.Colors.Green .. full .. iRC.Colors.Reset) or "")
                    .. (full > 0 and half > 0 and "+" or "")
                    .. (half > 0 and (iRC.Colors.Yellow .. half .. iRC.Colors.Reset) or "")
                    .. (full == 0 and half == 0 and "0" or ""))
                stat.tooltipValue = full .. " full clear(s), " .. half .. " half clear(s)"
            elseif sortKey == "PVP" and index == 1 and values[index] ~= nil then
                stat.tooltipValue = values[index] > 0 and iRC.Progress
                    and iRC.Progress:GetPVPRankTitle(values[index], group.faction) or "No title"
            end
        end
    end
    card.rowAge:ClearAllPoints()
    card.rowAge:SetShown(columns.updated ~= nil)
    if columns.updated then
        card.rowAge:SetPoint("TOPLEFT", card, "TOPLEFT", columns.updated.left, -14)
        card.rowAge:SetWidth(columns.updated.width)
        card.rowAge:SetText(guildRowReportAge(group))
    end
    card.report, card.guildKey = group, guildCardKey(group)
    local expanded = forceExpanded
    if expanded == nil then expanded = expandedGuildCards[card.guildKey] == true end
    card.expanded = expanded
    local layout = guildCardLayout(group, expanded, width)
    card:SetHeight(layout.height)
    card.details:SetHeight(math.max(1, layout.height - GUILD_DIRECTORY_ROW_HEIGHT))
    card.details:SetShown(expanded)
    card.groupBackground:SetShown(expanded)
    card.groupOutline:SetShown(expanded)
    card.groupOutline:SetFrameLevel(card:GetFrameLevel() + 5)
    card.rowAccent:SetShown(not expanded)
    local shade = card.rowShade or 0.025
    if expanded then
        card.header.background:SetColorTexture(0.18, 0.115, 0.025, 0.98)
    else
        card.header.background:SetColorTexture(shade, shade, shade, 0.9)
    end
    local reportTimestamp = tonumber(group.timestamp) or 0
    local reportTime = reportTimestamp > 0
        and date("%Y-%m-%d %H:%M", reportTimestamp) or iRC:Text("RULESET_METADATA_UNKNOWN")
    local reportSender = iRC:FormatPlayerName(group.relayedBy or group.name or iRC:Text("RULESET_METADATA_UNKNOWN"))
    card.reportMetadata = iRC:Text("GUILD_STATS_REPORT_META", reportTime, reportSender)
    card.freshness:SetText(guildReportAge(group) .. (group.cached and (" · " .. iRC:Text("RL_GRID_CACHED")) or ""))
    card.expandButton:SetText(expanded and "-" or "+")
    for _, field in ipairs({ card.rulesSeparator, card.detailsGuildName, card.descriptionTitle, card.description, card.rulesTitle,
        card.rulesText, card.progressTitle, card.progressText, card.classesTitle, card.detailStats, card.classText, card.classBar,
        card.racesTitle, card.racesText, card.contactsLabel }) do
        field:SetShown(expanded)
    end
    if expanded then
        local function place(field, top, column)
            field:ClearAllPoints()
            field:SetPoint("TOPLEFT", card, "TOPLEFT", column == "right" and layout.rightX or 20, -top)
            field:SetWidth(math.max(1, column and layout.columnWidth or width - 40))
        end
        place(card.detailsGuildName, layout.guildNameTop)
        card.detailsGuildName:SetText(group.guildName or iRC:Text("GUILD_STATS_UNKNOWN_GUILD"))
        card.detailsGuildName:SetHeight(layout.guildNameHeight)
        card.metaHit:ClearAllPoints()
        card.metaHit:SetPoint("TOPLEFT", card, "TOPLEFT", 20, -layout.metadataTop)
        card.metaHit:SetPoint("TOPRIGHT", card, "TOPRIGHT", -20, -layout.metadataTop)
        place(card.descriptionTitle, layout.descriptionTitle, "left")
        place(card.description, layout.descriptionTop, "left")
        card.description:SetText(layout.description)
        card.description:SetHeight(layout.descriptionHeight)
        place(card.rulesTitle, layout.rulesTitle, "right")
        place(card.rulesText, layout.rulesTop, "right")
        card.rulesText:SetText(layout.rules)
        card.rulesText:SetHeight(layout.rulesHeight)
        place(card.progressTitle, layout.progressTitle, "left")
        place(card.progressText, layout.progressTop, "left")
        card.progressText:SetText(layout.progress)
        card.progressText:SetHeight(layout.progressHeight)
        place(card.classesTitle, layout.classesTitle)
        card.classesTitle:SetText(classBreakdownTitle(group))
        place(card.detailStats, layout.statsTop)
        card.detailStats:SetText(layout.stats)
        card.detailStats:SetHeight(layout.statsHeight)
        place(card.classText, layout.classText)
        card.classBar:ClearAllPoints()
        card.classBar:SetPoint("TOPLEFT", card, "TOPLEFT", 16, -layout.classBar)
        card.classBar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -16, -layout.classBar)
        updateClassBreakdown(card, group.classBreakdownClasses or group.classes, group.members)
        place(card.racesTitle, layout.racesTitle)
        place(card.racesText, layout.racesTop)
        card.racesText:SetHeight(14)
        card.raceBar:ClearAllPoints()
        card.raceBar:SetPoint("TOPLEFT", card, "TOPLEFT", 16, -layout.raceBar)
        card.raceBar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -16, -layout.raceBar)
        updateRaceBreakdown(card, group.races, group.members)
        place(card.contactsLabel, layout.contactsTitle, "right")
        place(card.noContacts, layout.contactsTop, "right")
        card.noContacts:SetHeight(layout.contactsHeight)
        card.noContacts:SetShown(#layout.contacts == 0)
        for index, contact in ipairs(layout.contacts) do
            local button = card.contactButtons[index]
            if not button then
                button = CreateFrame("Button", nil, card.details)
                button:SetHeight(21)
                button.onlineIcon = button:CreateTexture(nil, "OVERLAY")
                button.onlineIcon:SetTexture("Interface\\FriendsFrame\\StatusIcon-Online")
                button.onlineIcon:SetSize(10, 10)
                button.onlineIcon:SetPoint("LEFT", button, "LEFT", 0, 0)
                button.text = button:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                button.text:SetPoint("LEFT", button, "LEFT", 17, 0)
                button.text:SetPoint("RIGHT", button, "RIGHT", -4, 0)
                button.text:SetJustifyH("LEFT")
                button.text:SetWordWrap(false)
                button:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
                card.contactButtons[index] = button
            end
            local name = contact.name
            local displayName = iRC:FormatInviteContactName(name)
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", card, "TOPLEFT", layout.rightX,
                -layout.contactsTop - (index - 1) * 23)
            button:SetWidth(layout.columnWidth)
            button.text:SetText(displayName)
            button.onlineIcon:SetShown(contact.online)
            button:SetScript("OnClick", function()
                local faction = UnitFactionGroup and UnitFactionGroup("player")
                if faction and group.faction and faction ~= group.faction then
                    iRC:Print(iRC:Text("GUILD_CONTACT_CROSS_FACTION")); return
                end
                iRC:OpenWhisper(name)
            end)
            button:SetScript("OnEnter", function(self)
                if not GameTooltip then return end
                GameTooltip:SetOwner(self, "ANCHOR_TOP")
                GameTooltip:SetText(iRC:Text("GUILD_CONTACT_WHISPER", displayName))
                GameTooltip:Show()
            end)
            button:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
            button:Show()
        end
        for index = #layout.contacts + 1, #card.contactButtons do card.contactButtons[index]:Hide() end
    else
        card.noContacts:Hide()
        for _, label in ipairs(card.classLabels) do label:Hide() end
        for _, label in ipairs(card.raceLabels) do label:Hide() end
        for _, button in ipairs(card.contactButtons) do button:Hide() end
    end
    card:Show()
end

function UI:CreateGuildHomepagePreview(parent)
    local preview = CreateFrame("Frame", nil, parent)
    preview:SetHeight(GUILD_DIRECTORY_ROW_HEIGHT + 28)
    preview.expanded = false
    preview.title = preview:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    preview.title:SetPoint("TOPLEFT", 2, 0)
    preview.title:SetText(iRC:Text("GUILD_HOMEPAGE_PREVIEW"))
    preview.title:SetTextColor(unpack(COLORS.gold))
    preview.card = makeRaceCard(preview)
    preview.card:SetPoint("TOPLEFT", preview, "TOPLEFT", 0, -22)
    preview.card:SetPoint("TOPRIGHT", preview, "TOPRIGHT", 0, -22)
    preview.empty = preview:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    preview.empty:SetPoint("TOPLEFT", 16, -48)
    preview.empty:SetPoint("TOPRIGHT", -16, -48)
    preview.empty:SetJustifyH("CENTER")
    preview.empty:SetText(iRC:Text("GUILD_HOMEPAGE_PREVIEW_UNAVAILABLE"))

    function preview:Refresh(draft)
        self.draft = draft
        local now = GetTime and GetTime() or 0
        local guildKey = iRC:GetGuildKey()
        if not self.baseReport or self.baseGuildKey ~= guildKey or now - (self.baseAt or 0) >= 1 then
            self.baseReport = iRC.RaceGrid and iRC.RaceGrid:GetLocalReport()
            self.baseGuildKey, self.baseAt = guildKey, now
        end
        local base = self.baseReport
        if type(base) ~= "table" or not base.guildName or base.guildName == "" then
            self.card:Hide()
            self.empty:Show()
            if self:GetHeight() ~= 100 then
                self:SetHeight(100)
                if self.onHeightChanged then self.onHeightChanged(self) end
            end
            return
        end
        -- Keep edits entirely in a preview copy; stored reports and published
        -- settings remain untouched until the editor's shared Save action.
        local group = {}
        for key, value in pairs(base) do group[key] = value end
        if type(draft) == "table" then
            if draft.description ~= nil then group.guildDescription = draft.description end
            if draft.icon ~= nil then group.guildHomepageIcon = draft.icon end
            if draft.tag ~= nil then group.guildHomepageTag = draft.tag end
            if type(draft.contacts) == "table" then
                group.guildContacts = table.concat(draft.contacts, ",")
                group.guildContactsOnlineMask = 0
            end
            local selection = draft.classBreakdown
            if type(selection) == "table" then
                local mode = selection.mode == "MAX" and "MAX" or selection.mode == "RANGE" and "RANGE" or "ALL"
                local minimum = mode == "MAX" and 60 or mode == "RANGE"
                    and math.max(1, math.min(60, math.floor(tonumber(selection.minLevel) or 1))) or 1
                local maximum = mode == "RANGE"
                    and math.max(minimum, math.min(60, math.floor(tonumber(selection.maxLevel) or 60))) or 60
                group.classBreakdownMode, group.classBreakdownMinLevel, group.classBreakdownMaxLevel = mode, minimum, maximum
                local cacheKey = mode .. ":" .. minimum .. ":" .. maximum
                if self.classBase ~= base or self.classKey ~= cacheKey then
                    local counts = {}
                    if mode == "ALL" then
                        for class, count in pairs(base.classes or {}) do counts[class] = count end
                    else
                        local roster = iRC.GetGuildRosterRows and iRC:GetGuildRosterRows()
                            or iRC.GetGuildRosterSnapshot and iRC:GetGuildRosterSnapshot() or {}
                        local seen = {}
                        for _, member in ipairs(roster) do
                            local level = tonumber(member.level) or 0
                            local key = iRC:NormalizeName(member.name)
                            local class = iRC:NormalizeGuildClass(member.classFile)
                            if class == "" then class = iRC:NormalizeGuildClass(member.class or member.className) end
                            if key ~= "" and not seen[key] then
                                seen[key] = true
                                if level >= minimum and level <= maximum and class ~= "" then
                                    counts[class] = (counts[class] or 0) + 1
                                end
                            end
                        end
                    end
                    self.classBase, self.classKey, self.classCounts = base, cacheKey, counts
                end
                group.classBreakdownClasses = self.classCounts
            end
        end
        setRaceCard(self.card, group, self.expanded)
        for _, button in ipairs(self.card.contactButtons) do button:EnableMouse(false) end
        self.empty:Hide()
        local height = self.card:GetHeight() + 28
        if self:GetHeight() ~= height then
            self:SetHeight(height)
            if self.onHeightChanged then self.onHeightChanged(self) end
        end
    end
    preview.card.onToggle = function()
        preview.expanded = not preview.expanded
        preview:Refresh(preview.draft)
    end
    preview:HookScript("OnSizeChanged", function(self, width)
        if width and width > 0 and self.layoutWidth ~= width then
            self.layoutWidth = width
            self:Refresh(self.draft)
        end
    end)
    preview:Refresh()
    return preview
end

local function updateRaceOverview(frame)
    local allGroups = iRC:GetGuildDirectoryOverview(frame.guildDirectorySort or "PVE")
    local visible = {}
    for _, group in ipairs(allGroups) do
        local rules = group.rules or {}
        local challenge = group.rulesKnown and (rules.raceLock == true or rules.classLock == true
            or isGuildFoundRules(rules) or iRC:GetProgressionMode(rules) == "SELF_FOUND"
                and iRC:GetMaxLevelProgressionMode(rules) == "SELF_FOUND")
        local category = tostring(group.serverRuleset or ""):match("%-(%a+)$")
        if guildStatsView == "CHALLENGES" and challenge
            or guildStatsView == "ALL" and (guildStatsFilter == "ALL" or guildStatsFilter == category) then
            visible[#visible + 1] = group
        end
    end
    allGroups = visible
    if guildStatsFilter == "RACE_LOCKED" then
        local filtered = {}
        for _, group in ipairs(allGroups) do
            if group.rulesKnown and group.rules and group.rules.raceLock == true then filtered[#filtered + 1] = group end
        end
        allGroups = filtered
    elseif guildStatsFilter == "CLASS_LOCKED" then
        local filtered = {}
        for _, group in ipairs(allGroups) do
            if group.rulesKnown and group.rules and group.rules.classLock == true then filtered[#filtered + 1] = group end
        end
        allGroups = filtered
    elseif guildStatsFilter == "GUILD_FOUND" then
        local filtered = {}
        for _, group in ipairs(allGroups) do
            if group.rulesKnown and group.rules and group.rules.raceLock == false and group.rules.classLock ~= true
                and isGuildFoundRules(group.rules) then
                filtered[#filtered + 1] = group
            end
        end
        allGroups = filtered
    elseif guildStatsFilter == "SELF_FOUND" then
        local filtered = {}
        for _, group in ipairs(allGroups) do
            if group.rulesKnown and group.rules and group.rules.raceLock ~= true and group.rules.classLock ~= true
                and iRC:GetProgressionMode(group.rules) == "SELF_FOUND"
                and iRC:GetMaxLevelProgressionMode(group.rules) == "SELF_FOUND" then
                filtered[#filtered + 1] = group
            end
        end
        allGroups = filtered
    end
    local searchText = frame.guildStatsSearch and frame.guildStatsSearch:GetText() or ""
    searchText = searchText:match("^%s*(.-)%s*$"):lower()
    if searchText ~= "" then
        local filtered = {}
        for _, group in ipairs(allGroups) do
            local searchable = tostring(group.guildName or "") .. " " .. tostring(group.serverName or "")
                .. " " .. iRC:GetGuildDirectoryRulesetLabel(group.serverRuleset)
            if searchable:lower():find(searchText, 1, true) then
                filtered[#filtered + 1] = group
            end
        end
        allGroups = filtered
    end
    local gap, contentWidth = 9, 675
    local usedCards, yOffset, expandedTop = 0, 0, nil

    local playerFaction = UnitFactionGroup and UnitFactionGroup("player") or "Horde"
    local factionOrder = playerFaction == "Alliance" and { "Alliance", "Horde" } or { "Horde", "Alliance" }
    local ownGuildName = GetGuildInfo and GetGuildInfo("player") or ""
    local ownGuildKey = ownGuildName:match("^%s*(.-)%s*$"):lower()
    local ownGuilds = {}
    if ownGuildKey ~= "" then
        for _, group in ipairs(allGroups) do
            if tostring(group.guildName or ""):match("^%s*(.-)%s*$"):lower() == ownGuildKey
                and group.serverRuleset == iRC:GetGuildDirectoryScope()
                and (iRC:IsForeverClient() or not group.serverName or group.serverName == ""
                    or GetRealmName and group.serverName == GetRealmName()) then
                ownGuilds[1] = group
                break
            end
        end
    end

    local function renderGuildSection(sectionKey, title, guilds)
        local section = frame.factionSections[sectionKey]
        if not section then
            section = makeFactionSection(frame.scrollContent, sectionKey, title)
            frame.factionSections[sectionKey] = section
        end
        local collapsed = collapsedFactionSections[sectionKey] == true
        section.title:SetText((collapsed and "+ " or "- ") .. title .. " (" .. #guilds .. ")")
        local cardsHeight = 0
        if not collapsed then
            for index, group in ipairs(guilds) do
                cardsHeight = cardsHeight + guildCardHeight(group, nil, contentWidth - 24)
                    + (index > 1 and guildCardGap(guilds[index - 1]) or 0)
            end
        end
        local sectionHeight = collapsed and 36 or (36 + cardsHeight + 8)
        section:ClearAllPoints()
        section:SetSize(contentWidth, sectionHeight)
        section:SetPoint("TOPLEFT", frame.scrollContent, "TOPLEFT", 0, -yOffset)
        section:Show()
        local cardWidth = contentWidth - 24
        local sortKey = frame.guildDirectorySort or "PVE"
        local columns = guildDirectoryRowColumns(cardWidth, sortKey)
        local statLabels = guildDirectoryStatLabels(frame.guildDirectorySort or "PVE")
        section.title:SetWidth(math.max(1, columns.tagLeft - 16))
        local function heading(key, left, width)
            local label = section.columnLabels[key]
            label:ClearAllPoints()
            label:SetPoint("TOPLEFT", section, "TOPLEFT", 12 + left, -12)
            label:SetWidth(width)
            label:SetShown(not collapsed)
        end
        heading("TAGS", columns.tagLeft, columns.tagWidth)
        for index, key in ipairs({ "ACTIVE", "PEAK", "MEMBERS" }) do
            if statLabels[index] then
                section.columnLabels[key]:SetText(statLabels[index][1])
                heading(key, columns.firstStat + (index - 1) * columns.statStep, columns.statWidth)
            else
                section.columnLabels[key]:Hide()
            end
        end
        if columns.updated then
            heading("UPDATED", columns.updated.left, columns.updated.width)
        else
            section.columnLabels.UPDATED:Hide()
        end
        local cardOffset = 36
        for guildIndex, group in ipairs(collapsed and {} or guilds) do
            usedCards = usedCards + 1
            local card = frame.raceCards[usedCards]
            if not card then
                card = makeRaceCard(section)
                frame.raceCards[usedCards] = card
            elseif card:GetParent() ~= section then
                card:SetParent(section)
            end
            local cardHeight = guildCardHeight(group, nil, cardWidth)
            if pendingGuildScrollKey == guildCardKey(group) then
                expandedTop = yOffset + cardOffset
            end
            card:ClearAllPoints()
            card:SetSize(cardWidth, cardHeight)
            card:SetPoint("TOPLEFT", section, "TOPLEFT", 12, -cardOffset)
            card.rowShade = guildIndex % 2 == 0 and 0.045 or 0.025
            setRaceCard(card, group, nil, frame.guildDirectorySort or "PVE")
            cardOffset = cardOffset + cardHeight + guildCardGap(group)
        end
        yOffset = yOffset + sectionHeight + gap
    end

    if #ownGuilds > 0 then
        renderGuildSection("MyGuild", iRC:Text("GUILD_STATS_MY_GUILD"), ownGuilds)
    elseif frame.factionSections.MyGuild then
        frame.factionSections.MyGuild:Hide()
    end
    for _, faction in ipairs(factionOrder) do
        local guilds = {}
        for _, group in ipairs(allGroups) do
            if group.faction == faction and group ~= ownGuilds[1] then guilds[#guilds + 1] = group end
        end
        renderGuildSection(faction, faction, guilds)
    end
    for index = usedCards + 1, #frame.raceCards do frame.raceCards[index]:Hide() end
    for _, row in ipairs(frame.memberRows) do row:Hide() end
    frame.scrollContent:SetHeight(math.max(1, yOffset - gap))
    local targetScroll = expandedTop and expandedTop - 8 or UI.preservedRaceScroll or 0
    local targetGuildKey = expandedTop and pendingGuildScrollKey or nil
    local function scrollToGuild()
        if frame.category ~= "Race Overview"
            or (targetGuildKey and not expandedGuildCards[targetGuildKey]) then return end
        local maximumScroll = math.max(0, frame.scrollContent:GetHeight() - frame.scroll:GetHeight())
        frame.scroll:SetVerticalScroll(math.min(maximumScroll, math.max(0, targetScroll)))
    end
    scrollToGuild()
    -- The scroll child grows after its new height is laid out. Reapply the
    -- target on the next frame so an expanded guild at the bottom can scroll up.
    if expandedTop and C_Timer and C_Timer.After then C_Timer.After(0, scrollToGuild) end
    pendingGuildScrollKey = nil
    UI.preservedRaceScroll = nil
    frame.contentTitle:SetText(iRC:Text("GUILD_STATS_TITLE"))
    frame.contentSubtitle:SetText(iRC:Text("RL_GRID_OVERVIEW_DESC"))
    return #allGroups
end

-- Page refresh and window lifecycle ----------------------------------------

function UI:Refresh()
    self.pendingRefresh = nil
    local frame = self:Create()
    local preservedGuildRulesScroll = frame.category == "Guild Rules" and frame.scroll
        and frame.scroll:GetVerticalScroll() or nil
    local preservedMemberScroll = frame.category == "Guild Members" and frame.scroll
        and frame.scroll:GetVerticalScroll() or nil
    local preservedPersonalSettingsScroll = frame.category == "Personal Settings" and frame.scroll
        and frame.scroll:GetVerticalScroll() or nil
    if frame.LayoutNavigation then frame.LayoutNavigation() end
    local managementPanelKey = MANAGEMENT_PANEL_KEYS[frame.category]
    local dashboardTab = DASHBOARD_PANEL_TABS[frame.category]
    local recruitmentPanel = frame.category == "Recruitment Management"
    if managementPanelKey then
        if iRC.Recruitment then iRC.Recruitment:Hide() end
        if iRC.ConnectionDashboard and iRC.ConnectionDashboard.HideEmbedded then iRC.ConnectionDashboard:HideEmbedded() end
        if iRC.ShowManagementPanel then iRC:ShowManagementPanel(managementPanelKey, frame.main) end
    elseif dashboardTab then
        if iRC.Recruitment then iRC.Recruitment:Hide() end
        if iRC.HideManagementPanels then iRC:HideManagementPanels() end
        if iRC.ConnectionDashboard and iRC.ConnectionDashboard.ShowEmbedded then
            iRC.ConnectionDashboard:ShowEmbedded(frame.main, frame, frame.dashboardRequestedTab or dashboardTab)
            frame.dashboardRequestedTab = nil
        end
    elseif recruitmentPanel then
        if iRC.HideManagementPanels then iRC:HideManagementPanels() end
        if iRC.ConnectionDashboard and iRC.ConnectionDashboard.HideEmbedded then iRC.ConnectionDashboard:HideEmbedded() end
        if iRC.Recruitment then iRC.Recruitment:Show(frame.main) end
    elseif iRC.HideManagementPanels then
        if iRC.Recruitment then iRC.Recruitment:Hide() end
        iRC:HideManagementPanels()
        if iRC.ConnectionDashboard and iRC.ConnectionDashboard.HideEmbedded then iRC.ConnectionDashboard:HideEmbedded() end
    end
    if frame.category ~= "Guild Members" and frame.category ~= "Guild Overview" then
        frame.professionReport:Hide()
        if frame.memberExportReport then frame.memberExportReport:Hide() end
        frame.memberMenu:Hide()
    elseif frame.category ~= "Guild Members" then
        frame.professionReport:Hide()
        frame.memberMenu:Hide()
    end
    if frame.category ~= "Race Overview" and frame.guildReport then frame.guildReport:Hide() end
    frame.serverNameHeader:SetText(currentServerNavigationName())
    frame.guildNameHeader:SetText(currentGuildNavigationName())
    local embeddedManagement = managementPanelKey or dashboardTab or recruitmentPanel
    frame.raceRefresh:SetShown(not embeddedManagement and frame.category == "Race Overview")
    frame.guildOverviewRefresh:SetShown(not embeddedManagement and frame.category == "Guild Overview")
    frame.guildOverviewAltToggle:SetShown(not embeddedManagement and frame.category == "Guild Overview")
    frame.guildOverviewExport:SetShown(not embeddedManagement and frame.category == "Guild Overview")
    local showRulesViewToggle = frame.category == "Guild Rules" and iRC:IsGuildMaster()
    frame.rulesViewToggle:SetShown(showRulesViewToggle)
    local exceptionRules = iRC:GetConnectionRules()
    frame.rulesExceptions:SetShown(frame.category == "Guild Rules" and iRC:IsGuildConnectionActive()
        and (exceptionRules.guildFoundOnly == true or exceptionRules.level60GuildFound == true)
        and exceptionRules.guildFoundTradeExceptions == true)
    frame.rulesExceptions:ClearAllPoints()
    if showRulesViewToggle then
        frame.rulesExceptions:SetPoint("RIGHT", frame.rulesViewToggle, "LEFT", -8, 0)
    else
        frame.rulesExceptions:SetPoint("TOPRIGHT", frame.main, "TOPRIGHT", -14, -9)
    end
    if showRulesViewToggle then
        frame.rulesViewToggle.text:SetText(frame.rulesViewAsMember and "Back to edit" or "View as member")
        frame.rulesViewToggle:SetBackdropColor(frame.rulesViewAsMember and 0.18 or 0.055,
            frame.rulesViewAsMember and 0.09 or 0.045, frame.rulesViewAsMember and 0.025 or 0.035, 0.98)
        frame.rulesViewToggle:SetBackdropBorderColor(frame.rulesViewAsMember and COLORS.gold[1] or 0.28,
            frame.rulesViewAsMember and COLORS.gold[2] or 0.23, frame.rulesViewAsMember and COLORS.gold[3] or 0.16,
            frame.rulesViewAsMember and 1 or 0.9)
    end
    frame.memberProfessionSearch:SetShown(not embeddedManagement and frame.category == "Guild Members")
    frame.memberExport:SetShown(not embeddedManagement and frame.category == "Guild Members")
    frame.memberSort:SetShown(not embeddedManagement and frame.category == "Guild Members")
    frame.memberSort:Refresh()
    for _, button in ipairs(frame.progressTabs or {}) do
        local shown = not embeddedManagement and frame.category == "Progress"
        button:SetShown(shown)
        if shown then
            local active = (frame.progressBucket or "PVE") == (button == frame.progressTabs[1] and "PVE" or "PVP")
            button:SetBackdropColor(active and 0.18 or 0.055, active and 0.09 or 0.045,
                active and 0.025 or 0.035, 0.96)
            button:SetBackdropBorderColor(active and COLORS.gold[1] or 0.28,
                active and COLORS.gold[2] or 0.23, active and COLORS.gold[3] or 0.16, 1)
        end
    end
    frame.progressBack:SetShown(frame.category == "Progress" and frame.progressSelectedName ~= nil)
    if frame.category ~= "Progress" then
        if frame.progressPodium then frame.progressPodium:Hide() end
        for _, row in ipairs(frame.progressRows or {}) do row:Hide() end
    end
    if frame.category ~= "Guild Members" then frame.memberProfessionSearch.suggestions:Hide() end
    for _, button in ipairs(frame.memberOnlineFilters or {}) do
        local shown = not embeddedManagement and frame.category == "Guild Members"
        button:SetShown(shown)
        if shown then
            local active = button.filterKey == (frame.memberOnlineFilter or "ALL")
            button:SetBackdropColor(active and 0.18 or 0.055, active and 0.09 or 0.045,
                active and 0.025 or 0.035, 0.96)
            button:SetBackdropBorderColor(active and COLORS.gold[1] or 0.28,
                active and COLORS.gold[2] or 0.23, active and COLORS.gold[3] or 0.16, active and 1 or 0.9)
            button.text:SetTextColor(active and 1 or 0.78, active and 0.82 or 0.72, active and 0.36 or 0.62)
        end
    end
    frame.guildStatsSearch:SetShown(not embeddedManagement and frame.category == "Race Overview")
    frame.guildLogSearch:SetShown(not embeddedManagement and frame.category == "Guild Log")
    local memberManagement = not embeddedManagement and frame.category == "Member Management"
    local canRemove, canRank, canNotes = false, false, false
    if memberManagement then canRemove, canRank, canNotes = frame:EnsureMemberManagementView() end
    local memberTabX = 18
    for _, button in ipairs(frame.memberManagementTabs or {}) do
        local allowed = button.viewKey == "NOTES" and canNotes or button.viewKey == "RANK" and canRank
            or (button.viewKey == "INACTIVE" or button.viewKey == "KICK") and canRemove
        button:SetShown(memberManagement and allowed)
        if memberManagement and allowed then
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", frame.main, "TOPLEFT", memberTabX, -47)
            memberTabX = memberTabX + button:GetWidth() + 8
            local active = button.viewKey == frame.memberManagementView
            button:SetBackdropColor(active and 0.18 or 0.055, active and 0.09 or 0.045,
                active and 0.025 or 0.035, 0.96)
            button:SetBackdropBorderColor(active and COLORS.gold[1] or 0.28,
                active and COLORS.gold[2] or 0.23, active and COLORS.gold[3] or 0.16, active and 1 or 0.9)
            button.text:SetTextColor(active and 1 or 0.78, active and 0.82 or 0.72, active and 0.36 or 0.62)
        end
    end
    local showInactiveControls = memberManagement and frame.memberManagementView == "INACTIVE"
    frame.inactiveThreshold:SetShown(showInactiveControls)
    frame.inactiveRemoveAll:SetShown(showInactiveControls)
    frame.rankManagementControls:SetShown(memberManagement and frame.memberManagementView == "RANK")
    frame.memberKickSearch:SetShown(memberManagement and (frame.memberManagementView == "KICK" or frame.memberManagementView == "NOTES"))
    if frame.memberKickSearch.noteSuggestions then frame.memberKickSearch.noteSuggestions:Refresh() end
    frame.notesOpenButton:SetShown(memberManagement and frame.memberManagementView == "NOTES" and canNotes)
    if not memberManagement or frame.memberManagementView ~= "RANK" then
        if frame.rankMemberMenu then frame.rankMemberMenu:Hide() end
    end
    if frame.category ~= "Guild Log" then frame.guildLogSearch.suggestions:Hide() end
    if frame.category ~= "Guild Log" then
        for _, marker in ipairs(frame.guildLogDateMarkers or {}) do marker:Hide() end
        if frame.guildLogStickyDate then frame.guildLogStickyDate:Hide() end
    end
    if frame.category ~= "Guild Rules" then
        for _, row in ipairs(frame.ruleRows or {}) do row:Hide() end
        for _, header in ipairs(frame.ruleSectionHeaders or {}) do header:Hide() end
        if frame.rulesEmpty then frame.rulesEmpty:Hide() end
    end
    if frame.category ~= "Guild Overview" and frame.guildOverview then frame.guildOverview:Hide() end
    if frame.category ~= "Personal Settings" and frame.personalSettings then frame.personalSettings:Hide() end
    for _, button in ipairs(frame.guildStatsFilters or {}) do
        local shown = frame.category == "Race Overview" and (button.viewKey ~= nil or button.filterView == guildStatsView)
        button:SetShown(shown)
        if shown then
            local active = button.viewKey and button.viewKey == guildStatsView or button.filterKey == guildStatsFilter
            if button.activeGlow then button.activeGlow:SetColorTexture(COLORS.gold[1], COLORS.gold[2], COLORS.gold[3], active and 0.18 or 0) end
            button:SetBackdropColor(active and 0.18 or 0.055, active and 0.09 or 0.045, active and 0.025 or 0.035, 0.98)
            button:SetBackdropBorderColor(active and COLORS.gold[1] or 0.28, active and COLORS.gold[2] or 0.23,
                active and COLORS.gold[3] or 0.16, active and 1 or 0.9)
            button.text:SetFontObject(active and GameFontHighlight or GameFontNormal)
            button.text:SetTextColor(active and 1 or 0.78, active and 0.82 or 0.72, active and 0.36 or 0.62)
        end
    end
    for _, button in ipairs(frame.guildDirectorySortButtons or {}) do
        button:SetShown(frame.category == "Race Overview")
        local sort = frame.guildDirectorySort or "PVE"
        local selected = button.sortKey == sort
        button:SetBackdropColor(selected and 0.16 or 0.055, selected and 0.09 or 0.045, 0.025, 0.98)
        button:SetBackdropBorderColor(selected and COLORS.gold[1] or 0.28,
            selected and COLORS.gold[2] or 0.23, selected and COLORS.gold[3] or 0.16, 1)
        button.text:SetTextColor(unpack(selected and COLORS.gold or COLORS.muted))
    end
    frame.scroll:ClearAllPoints()
    local usesSearchHeader = frame.category == "Race Overview" or frame.category == "Guild Log"
        or frame.category == "Guild Members"
        or frame.category == "Progress"
        or frame.category == "Member Management"
    local scrollTop = memberManagement and -150 or ((frame.category == "Guild Members" or frame.category == "Progress")
        and -82 or (usesSearchHeader and -112 or -78))
    if frame.category == "Race Overview" then scrollTop = -146 end
    frame.scroll:SetPoint("TOPLEFT", frame.main, "TOPLEFT", 15, scrollTop)
    frame.scroll:SetPoint("BOTTOMRIGHT", frame.main, "BOTTOMRIGHT", -31, 14)
    frame.scroll:SetShown(not embeddedManagement)
    if frame.scroll.ScrollBar then
        frame.scroll.ScrollBar:Show()
    end
    frame.contentTitle:SetShown(not embeddedManagement)
    frame.contentSubtitle:SetShown(not embeddedManagement)
    frame.cacheUpdating:SetShown(frame.category == "Race Overview" and iRC.RaceGrid and iRC.RaceGrid:IsCacheUpdating())
    local connection = iRC:GetConnection()
    if connection and iRC:IsGuildConnectionActive() then
        frame.connectionStatus:SetText(iRC.Colors.Green .. "Connected" .. iRC.Colors.Reset)
        frame.connectionGuild:SetText(connection.guildName or (GetGuildInfo and GetGuildInfo("player")) or "")
    elseif connection then
        frame.connectionStatus:SetText(iRC.Colors.Yellow .. "iRC disabled" .. iRC.Colors.Reset)
        frame.connectionGuild:SetText((connection.guildName or "Guild") .. " · Shared rules and sync are inactive")
    else
        frame.connectionStatus:SetText(iRC.Colors.Red .. "Not connected" .. iRC.Colors.Reset)
        frame.connectionGuild:SetText("Join a guild to use guild sync")
    end
    local profile = getProfile(frame)
    local name = iRC:FormatPlayerName(profile and profile.name or frame.subjectName or iRC:GetPlayerName())
    local race, class, level = profile and profile.race or "Unknown", profile and profile.class or "Unknown", profile and profile.level or 1
    frame.player:SetText(name .. "  " .. iRC.Colors.Gray .. race .. " " .. class .. " · Level " .. level .. iRC.Colors.Reset)
    for category, tab in pairs(frame.tabs) do setTabAppearance(tab, frame.category == category) end
    if frame.category == "Guild Overview" then
        frame.player:SetText((connection and connection.guildName or "No guild") .. iRC.Colors.Gray
            .. "  Membership, activity, and iRC adoption" .. iRC.Colors.Reset)
        updateGuildOverview(frame)
    elseif frame.category == "Guild Members" then
        updateMemberRows(frame)
    elseif frame.category == "Progress" then
        frame.player:SetText((connection and connection.guildName or "No guild") .. iRC.Colors.Gray
            .. "  Character progress" .. iRC.Colors.Reset)
        updateProgress(frame)
    elseif frame.category == "Guild Log" then
        updateGuildLog(frame)
    elseif frame.category == "Member Management" then
        if frame.memberManagementView == "NOTES" then
            updateMemberNotesOverview(frame)
        elseif frame.memberManagementView == "RANK" then
            updateRankManagement(frame)
        elseif frame.memberManagementView == "KICK" then
            updateSpecificMemberRemoval(frame)
        else
            updateInactiveMembers(frame)
        end
    elseif frame.category == "Guild Rules" then
        frame.player:SetText((connection and connection.guildName or "No guild") .. iRC.Colors.Gray
            .. "  Guild connection and shared rules" .. iRC.Colors.Reset)
        updateGuildRules(frame)
    elseif frame.category == "Personal Settings" then
        frame.player:SetText(iRC:FormatPlayerName(iRC:GetPlayerName()) .. iRC.Colors.Gray
            .. "  Personal iRC preferences" .. iRC.Colors.Reset)
        updatePersonalSettings(frame)
    elseif embeddedManagement then
        frame.player:SetText((connection and connection.guildName or "No guild") .. iRC.Colors.Gray
            .. "  Delegated guild management" .. iRC.Colors.Reset)
    elseif frame.category == "Race Overview" then
        frame.player:SetText((connection and connection.guildName or "No guild") .. iRC.Colors.Gray .. "  " .. iRC:Text("GUILD_STATS_HEADER_DESC") .. iRC.Colors.Reset)
        updateRaceOverview(frame)
    end
    if preservedGuildRulesScroll ~= nil and frame.category == "Guild Rules" and frame.scroll then
        local function restoreGuildRulesScroll()
            if frame.category ~= "Guild Rules" then return end
            local maximum = math.max(0, frame.scrollContent:GetHeight() - frame.scroll:GetHeight())
            frame.scroll:SetVerticalScroll(math.max(0, math.min(maximum, preservedGuildRulesScroll)))
        end
        restoreGuildRulesScroll()
        if C_Timer and C_Timer.After then C_Timer.After(0, restoreGuildRulesScroll) end
    end
    if preservedMemberScroll ~= nil and frame.category == "Guild Members" and frame.scroll then
        local function restoreMemberScroll()
            if frame.category ~= "Guild Members" then return end
            local maximum = math.max(0, frame.scrollContent:GetHeight() - frame.scroll:GetHeight())
            frame.scroll:SetVerticalScroll(math.max(0, math.min(maximum, preservedMemberScroll)))
            UI:RenderMemberRows()
        end
        restoreMemberScroll()
        if C_Timer and C_Timer.After then C_Timer.After(0, restoreMemberScroll) end
    end
    if preservedPersonalSettingsScroll ~= nil and frame.category == "Personal Settings" and frame.scroll then
        local function restorePersonalSettingsScroll()
            if frame.category ~= "Personal Settings" then return end
            local maximum = math.max(0, frame.scrollContent:GetHeight() - frame.scroll:GetHeight())
            frame.scroll:SetVerticalScroll(math.max(0,
                math.min(maximum, preservedPersonalSettingsScroll)))
        end
        restorePersonalSettingsScroll()
        if C_Timer and C_Timer.After then C_Timer.After(0, restorePersonalSettingsScroll) end
    end
    clearOwnedKeyboardFocus(frame, true)
end

function UI:OpenCategory(category)
    local frame = self:Create()
    if category == "Incident Management" then
        category = "Verification Management"
        frame.dashboardRequestedTab = "Incidents"
    elseif category == "Inactive Member Management" then
        category = "Member Management"
        frame.memberManagementView = "INACTIVE"
    elseif category == "Rank Management" then
        category = "Member Management"
        frame.memberManagementView = "RANK"
    end
    if frame.tabs[category] then
        if frame.category ~= category and (frame.category == "Member Management"
            or category == "Member Management") then
            resetInactiveMemberView(frame)
        end
        frame.category = category
    end
    return self:Open(nil, category == "Race Overview", category)
end

function UI:OpenInactiveMembers(days)
    if not iRC:HasGuildPermission("memberRemoval") and not iRC:IsTestAdminGuildMaster() then
        iRC:Print(iRC.Colors.Red .. "You do not have the delegated inactive-member management permission." .. iRC.Colors.Reset)
        return false
    end
    local frame = self:Create()
    frame.inactiveMemberDays = math.max(0, math.min(9999,
        math.floor(tonumber(days) or 30)))
    frame.category = "Member Management"
    frame.memberManagementView = "INACTIVE"
    iRC:RefreshGuildRoster()
    return self:Open(nil, false, "Member Management")
end

function UI:Open(subjectName, requestCacheFromOpen, requestedCategory)
    if not iRC:CanOpenPanel() then return false end
    local frame = self:Create()
    local opening = not frame:IsShown()
    if iRC.CloseWindowsExcept then iRC:CloseWindowsExcept(frame) end
    frame.subjectName = subjectName or iRC:GetPlayerName()
    if requestedCategory == "Incident Management" then
        requestedCategory = "Verification Management"
        frame.dashboardRequestedTab = "Incidents"
    elseif requestedCategory == "Inactive Member Management" then
        requestedCategory = "Member Management"
        frame.memberManagementView = "INACTIVE"
    elseif requestedCategory == "Rank Management" then
        requestedCategory = "Member Management"
        frame.memberManagementView = "RANK"
    end
    if requestedCategory and frame.tabs[requestedCategory] then
        frame.category = requestedCategory
    elseif opening then
        local defaultTab = iRC:GetSettings().mainPanelDefaultTab or DEFAULT_OPEN_LAST
        if defaultTab == "Incident Management" then
            defaultTab = "Verification Management"
            frame.dashboardRequestedTab = "Incidents"
        elseif defaultTab == "Inactive Member Management" then
            defaultTab = "Member Management"
            frame.memberManagementView = "INACTIVE"
        elseif defaultTab == "Rank Management" then
            defaultTab = "Member Management"
            frame.memberManagementView = "RANK"
        end
        local defaultTabButton = frame.tabs[defaultTab]
        if defaultTab ~= DEFAULT_OPEN_LAST and defaultTabButton and defaultTabButton:IsShown()
            and not defaultTabButton.unavailable then frame.category = defaultTab end
    end
    if not frame.category or not frame.tabs[frame.category] then frame.category = "Race Overview" end
    if frame.category == "Race Overview" then
        guildStatsFilter = "ALL"
        self.preservedRaceScroll = 0
    end
    if opening and (frame.category == "Guild Overview" or frame.category == "Guild Members"
        or frame.category == "Member Management") then
        iRC:RefreshGuildRoster()
    end
    frame:SetScale(iRC:GetSettings().mainWindowScale or 1)
    self:Refresh()
    frame:Show()
    frame:Raise()
    clearOwnedKeyboardFocus(frame, false)
    -- A normal panel launch should refresh shared guild data even when
    -- the user's preferred opening page is elsewhere in the panel.
    if requestCacheFromOpen and iRC.RaceGrid then
        iRC.RaceGrid:RequestGuildCacheFromOpen()
    end
    return true
end

function UI:Toggle(requestCacheFromOpen)
    local frame = self.frame
    if frame and frame:IsShown() then
        frame:Hide()
    else
        return self:Open(nil, requestCacheFromOpen)
    end
end

function UI:RefreshIfShown()
    if not self.frame or not self.frame:IsShown() or self.pendingRefresh then return end
    if not C_Timer or not C_Timer.After then
        if self.frame.category == "Race Overview" and self.frame.scroll then
            self.preservedRaceScroll = self.frame.scroll:GetVerticalScroll()
        end
        self:Refresh()
        return
    end
    local ticket = {}
    self.pendingRefresh = ticket
    C_Timer.After(0.2, function()
        if UI.pendingRefresh ~= ticket then return end
        UI.pendingRefresh = nil
        if UI.frame and UI.frame:IsShown() then
            if UI.frame.category == "Race Overview" and UI.frame.scroll then
                UI.preservedRaceScroll = UI.frame.scroll:GetVerticalScroll()
            end
            UI:Refresh()
        end
    end)
end
