local _, private = ...
local iRC = private and private.iRC
if not iRC then return end

-- Verification and incident dashboard
--
-- The dashboard presents cached roster/profile state through virtualized rows.
-- It does not own verification data; Guild, Identity, and RaceLockedSync remain
-- the sources of truth.

local Dashboard = {}
iRC.ConnectionDashboard = Dashboard

local ORANGE = iRC.ColorValues.Orange
local GREEN = iRC.ColorValues.Green
local GRAY = iRC.ColorValues.Gray
local RED = { 1, 0.25, 0.18 }
local LIST_ROW_HEIGHT, LIST_ROW_SPACING = 44, 48
local COLUMN_X = { 14, 139, 254, 309, 499, 624 }
local COLUMN_WIDTH = { 115, 105, 45, 180, 115, 75 }
local VERIFICATION_COLUMN_X = { 12, 244, 292, 462, 610 }
local VERIFICATION_COLUMN_WIDTH = { 220, 38, 158, 136, 100 }
local VERIFICATION_SIMPLE_X = { 12, 310, 370 }
local VERIFICATION_SIMPLE_WIDTH = { 286, 45, 340 }
local OVERVIEW_COLUMN_X = { 14, 164, 324, 484 }
local OVERVIEW_COLUMN_WIDTH = { 136, 146, 146, 224 }

local function listRowMetrics(frame)
    if frame.tab == "Verification" then return 40, 42 end
    return LIST_ROW_HEIGHT, LIST_ROW_SPACING
end

-- Member-state presentation helpers ----------------------------------------

local function displayMemberName(name)
    if type(name) ~= "string" then return "Unknown" end
    return iRC:FormatPlayerName(name)
end

local function memberGuildFoundStatus(member, connection)
    if member.hasParticipationSnapshot then return member.raceLockedStatus end
    return member.raceLockedStatus
        or (iRC.RaceLockedSync and iRC.RaceLockedSync:GetStatus(member.name, connection))
end

local function ruleViolationWhisper(member)
    if not member or not member.name then return nil end
    if not iRC:IsAddonResponseRequired() then return nil end
    local connection = iRC:GetConnection()
    local verification = member.verification or {}
    local liveState = verification.state
    local hasLiveAddon = iRC:IsLiveAddonState(liveState)
    if not hasLiveAddon and liveState ~= "offline" and liveState ~= "inactive" then
        return iRC:Text("MEMBER_WHISPER_RULE_VIOLATION", iRC:Text("MEMBER_WHISPER_VIOLATION_ADDON"))
    end

    local reasons = {}
    local rules = iRC:GetConnectionRules()
    local progressionMode = iRC:GetProgressionMode(rules)
    local level = tonumber(member.level) or 0
    local personalBank = iRC.Identity and iRC.Identity:IsPersonalBank(member.name)
    local guildFoundStatus = memberGuildFoundStatus(member, connection)
    local guildFoundApplies = progressionMode ~= "NONE" and (personalBank
        or iRC:IsGuildFoundProgressionApplicable(level, member.selfFound, rules))
    if member.raceMismatch and member.raceCheck then
        reasons[#reasons + 1] = iRC:Text("MEMBER_WHISPER_VIOLATION_RACE",
            iRC:Text("GUILD_RACE_" .. member.raceCheck.expected))
    end
    if member.classMismatch and member.classCheck then
        reasons[#reasons + 1] = iRC:Text("MEMBER_WHISPER_VIOLATION_CLASS",
            iRC:GetClassDisplayName(member.classCheck.expected))
    end
    if hasLiveAddon and not personalBank then
        local selfFoundRequired = progressionMode == "SELF_FOUND" and level < 60
        local needsSelfFoundOrGuildFound = iRC:IsGuildFoundProgressionApplicable(level, member.selfFound, rules)
            and not (guildFoundStatus and guildFoundStatus.verified == true)
        if (selfFoundRequired and member.selfFound ~= true) or needsSelfFoundOrGuildFound then
            reasons[#reasons + 1] = iRC:Text(needsSelfFoundOrGuildFound
                and "MEMBER_WHISPER_VIOLATION_PROGRESSION" or "MEMBER_WHISPER_VIOLATION_SELF_FOUND")
        end
    end
    if hasLiveAddon and guildFoundApplies and guildFoundStatus and guildFoundStatus.clean == false then
        reasons[#reasons + 1] = iRC:Text("MEMBER_WHISPER_VIOLATION_GOLD")
    end
    if #reasons == 0 then return nil end
    local message = iRC:Text("MEMBER_WHISPER_RULE_VIOLATION", table.concat(reasons, "; "))
    return #message <= 255 and message or message:sub(1, 252) .. "..."
end

local function formatAttentionTimer(startedAt)
    if not startedAt then return nil end
    local elapsed = math.max(0, time() - startedAt)
    local hours = math.floor(elapsed / 3600)
    local minutes = math.floor((elapsed % 3600) / 60)
    local duration = hours > 0 and (hours .. "h " .. minutes .. "m") or (minutes .. "m")
    return "Since " .. date("%H:%M", startedAt) .. " · " .. duration
end

local function setBackdrop(frame, background, border)
    iRC:StylePanelSurface(frame, background, border)
end

local function makeRow(parent, index)
    local row = CreateFrame("Button", nil, parent, "BackdropTemplate")
    row:EnableMouse(true)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetHeight(LIST_ROW_HEIGHT)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -((index - 1) * LIST_ROW_SPACING))
    row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -((index - 1) * LIST_ROW_SPACING))
    setBackdrop(row, { 0.08, 0.07, 0.06, 0.96 }, { 0.32, 0.27, 0.18, 1 })
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    row.columns = {}
    local columnX = parent.columnX or COLUMN_X
    local columnWidth = parent.columnWidth or COLUMN_WIDTH
    for column = 1, #COLUMN_X do
        local text = row:CreateFontString(nil, "OVERLAY", column == 1 and "GameFontHighlight" or "GameFontHighlightSmall")
        text:SetPoint("LEFT", row, "LEFT", columnX[column] or COLUMN_X[column], 0)
        text:SetWidth(columnWidth[column] or COLUMN_WIDTH[column])
        text:SetJustifyH(column == 1 and "LEFT" or "CENTER")
        row.columns[column] = text
    end
    row.memberDetail = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.memberDetail:SetJustifyH("LEFT")
    row.memberDetail:SetWordWrap(false)
    row.memberDetail:Hide()
    row.statusAccent = row:CreateTexture(nil, "ARTWORK")
    row.statusAccent:SetPoint("TOPLEFT", 1, -3)
    row.statusAccent:SetPoint("BOTTOMLEFT", 1, 3)
    row.statusAccent:SetWidth(2)
    row.statusAccent:Hide()
    row.divider = row:CreateTexture(nil, "ARTWORK")
    row.divider:SetPoint("BOTTOMLEFT", 10, 0)
    row.divider:SetPoint("BOTTOMRIGHT", -10, 0)
    row.divider:SetHeight(1)
    row.divider:SetColorTexture(unpack(iRC.PanelColors.rule))
    row.divider:Hide()
    return row
end

local function makeSummaryCard(parent)
    local card = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    setBackdrop(card, { 0.075, 0.06, 0.045, 0.98 }, { 0.42, 0.33, 0.18, 1 })
    card.label = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    card.label:SetPoint("TOPLEFT", 10, -8)
    card.label:SetPoint("TOPRIGHT", -10, -8)
    card.label:SetJustifyH("CENTER")
    card.label:SetTextColor(unpack(GRAY))
    card.value = card:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    card.value:SetPoint("BOTTOM", 0, 8)
    return card
end

-- Frame construction --------------------------------------------------------

function Dashboard:Create()
    if self.frame then return self.frame end
    local palette = iRC.PanelColors
    local frame = CreateFrame("Frame", "iRCConnectionFrame", UIParent, "BackdropTemplate")
    frame:SetSize(1020, 650)
    frame:SetScale(1)
    frame:SetPoint("CENTER")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetFrameStrata("HIGH")
    frame:SetClampedToScreen(true)
    setBackdrop(frame, palette.window, palette.edge)
    frame:Hide()
    frame:HookScript("OnShow", function() iRC:CloseOtherAddonMenus() end)
    frame.attentionTimerElapsed = 0
    frame:SetScript("OnUpdate", function(self, elapsed)
        if (not self:IsShown() and not self.embedded)
            or (self.tab ~= "Verification" and self.tab ~= "Incidents") then return end
        self.attentionTimerElapsed = self.attentionTimerElapsed + elapsed
        if self.attentionTimerElapsed >= 1 then
            self.attentionTimerElapsed = 0
            Dashboard:RenderVisibleRows()
        end
    end)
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
        frame:SetScale(math.max(0.6, math.min(1.2, self.startScale + delta / 835)))
    end)
    resize:SetScript("OnMouseUp", function(self)
        self.dragging = false
        frame:SetScale(math.floor(frame:GetScale() * 20 + 0.5) / 20)
    end)
    frame.resizeHandle = resize
    iRC:EnableIdleWindowFade(frame)

    local titleBar = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    titleBar:SetPoint("TOPLEFT", 12, -12)
    titleBar:SetPoint("TOPRIGHT", -12, -12)
    titleBar:SetHeight(54)
    setBackdrop(titleBar, palette.header, palette.clear)
    local title = titleBar:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -11)
    title:SetText(iRC.DisplayName)
    title:SetTextColor(unpack(ORANGE))
    frame.status = titleBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.status:SetPoint("BOTTOM", 0, 9)
    frame.close = iRC:CreatePanelCloseButton(titleBar, function() frame:Hide() end)
    frame.close:SetPoint("RIGHT", -8, 0)

    local sidebar = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    sidebar:SetPoint("TOPLEFT", 15, -77)
    sidebar:SetPoint("BOTTOMLEFT", 15, 16)
    sidebar:SetWidth(194)
    frame.sidebar = sidebar
    setBackdrop(sidebar, palette.sidebar, palette.clear)
    local sideTitle = sidebar:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    sideTitle:SetPoint("TOPLEFT", 14, -14)
    sideTitle:SetText(iRC:Text("DASHBOARD_VERIFICATION_TITLE"))
    sideTitle:SetTextColor(unpack(ORANGE))
    frame.tabs, frame.tabOrder = {}, {}
    local labels = {
        { name = "Verification" },
        { name = "Incidents", label = iRC:Text("INCIDENT_TAB"), adminOnly = true },
    }
    for index, item in ipairs(labels) do
        local label = item.name
        local tab = CreateFrame("Button", nil, sidebar, "BackdropTemplate")
        tab:SetSize(item.adminOnly and 156 or 166, 34)
        tab:SetPoint("TOPLEFT", item.adminOnly and 24 or 14, -((index - 1) * 36 + 43))
        setBackdrop(tab, { 0.08, 0.06, 0.04, 0.96 }, { 0.32, 0.25, 0.16, 1 })
        tab.label = tab:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        tab.label:SetPoint("LEFT", 10, 0)
        tab.label:SetText((item.adminOnly and "- " or "") .. (item.label or label))
        tab.tabName = label
        tab.adminOnly = item.adminOnly
        tab.displayLabel = item.label or label
        tab:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        tab:SetScript("OnClick", function(button)
            if frame.memberMenu then frame.memberMenu:Hide() end
            if frame.memberReport then frame.memberReport:Hide() end
            if frame.tab ~= button.tabName then frame.sortKey = nil end
            frame.tab = button.tabName
            Dashboard:Refresh()
        end)
        frame.tabs[label] = tab
        frame.tabOrder[#frame.tabOrder + 1] = tab
    end
    local refreshButton = CreateFrame("Button", nil, sidebar, "BackdropTemplate")
    refreshButton:SetSize(166, 27)
    refreshButton:SetPoint("BOTTOM", 0, 16)
    setBackdrop(refreshButton, { 0.08, 0.06, 0.035, 0.98 }, { 0.52, 0.38, 0.17, 1 })
    refreshButton.text = refreshButton:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    refreshButton.text:SetPoint("CENTER")
    refreshButton.text:SetText("Refresh verification")
    refreshButton.text:SetTextColor(ORANGE[1], ORANGE[2], ORANGE[3])
    refreshButton:SetFontString(refreshButton.text)
    refreshButton:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    frame.refreshButton = refreshButton
    refreshButton:SetScript("OnClick", function()
        iRC:RefreshGuildRoster()
        iRC:SendHello()
        iRC:RequestGuildPresence()
        Dashboard:InvalidateDataCache()
        Dashboard:Refresh()
    end)

    local main = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    main:SetPoint("TOPLEFT", sidebar, "TOPRIGHT", 12, 0)
    main:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -15, 16)
    setBackdrop(main, palette.content)
    frame.main = main
    frame.title = main:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    frame.title:SetPoint("TOPLEFT", 15, -9)
    frame.title:SetTextColor(unpack(palette.text))
    frame.subtitle = main:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.subtitle:SetPoint("TOPLEFT", frame.title, "BOTTOMLEFT", 0, -5)
    frame.subtitle:SetPoint("RIGHT", main, "RIGHT", -20, 0)
    frame.subtitle:SetJustifyH("LEFT")
    frame.subtitle:SetWordWrap(true)
    frame.subtitle:SetTextColor(unpack(palette.muted))
    local headingRule = main:CreateTexture(nil, "ARTWORK")
    headingRule:SetPoint("TOPLEFT", 15, -43)
    headingRule:SetPoint("TOPRIGHT", -16, -43)
    headingRule:SetHeight(1)
    headingRule:SetColorTexture(unpack(palette.rule))
    frame.verificationSearch = CreateFrame("EditBox", nil, main, "InputBoxTemplate")
    frame.verificationSearch:SetSize(220, 24)
    frame.verificationSearch:SetPoint("TOPRIGHT", main, "TOPRIGHT", -16, -13)
    frame.verificationSearch:SetAutoFocus(false)
    frame.verificationSearch:SetMaxLetters(80)
    frame.verificationSearch.hint = frame.verificationSearch:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    frame.verificationSearch.hint:SetPoint("LEFT", frame.verificationSearch, "LEFT", 7, 0)
    frame.verificationSearch.hint:SetText(iRC:Text("VERIFICATION_SEARCH_PLACEHOLDER"))
    frame.verificationSearch:Hide()

    frame.verificationSuggestions = CreateFrame("Frame", nil, main, "BackdropTemplate")
    frame.verificationSuggestions:SetPoint("TOPLEFT", frame.verificationSearch, "BOTTOMLEFT", 0, -3)
    frame.verificationSuggestions:SetPoint("TOPRIGHT", frame.verificationSearch, "BOTTOMRIGHT", 0, -3)
    frame.verificationSuggestions:SetHeight(1)
    frame.verificationSuggestions:SetFrameLevel(main:GetFrameLevel() + 30)
    setBackdrop(frame.verificationSuggestions, { 0.025, 0.022, 0.018, 1 }, { 0.54, 0.40, 0.16, 1 })
    frame.verificationSuggestionButtons = {}

    local function selectVerificationSuggestion(member)
        if not member then return end
        frame.verificationSearch.settingSelection = true
        frame.verificationSearch:SetText(iRC:FormatPlayerName(member.name))
        frame.verificationSearch:SetCursorPosition(frame.verificationSearch:GetNumLetters())
        frame.verificationSearch.settingSelection = nil
        frame.verificationSuggestions:Hide()
        Dashboard:Refresh()
    end

    local function updateVerificationSuggestions()
        local search = frame.verificationSearch
        local query = search:GetText():lower():gsub("^%s+", ""):gsub("%s+$", "")
        local matches, seen = {}, {}
        if frame.tab == "Verification" and query ~= "" and search:HasFocus() then
            for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
                local displayName = iRC:FormatPlayerName(member.name)
                local key = iRC:NormalizeName(member.name)
                local position = displayName:lower():find(query, 1, true)
                if position and key ~= "" and not seen[key] then
                    seen[key] = true
                    matches[#matches + 1] = { member = member, starts = position == 1, name = displayName }
                end
            end
            table.sort(matches, function(a, b)
                if a.starts ~= b.starts then return a.starts end
                return a.name:lower() < b.name:lower()
            end)
        end
        frame.verificationFirstSuggestion = matches[1] and matches[1].member or nil
        for index, button in ipairs(frame.verificationSuggestionButtons) do
            local match = matches[index]
            button.member = match and match.member or nil
            button:SetShown(match ~= nil)
            if match then
                local member = match.member
                button.text:SetText(match.name .. "  |cFF888888" .. tostring(member.rankName or "Guild member") .. "|r")
            end
        end
        local visible = math.min(5, #matches)
        frame.verificationSuggestions:SetHeight(math.max(1, 10 + visible * 23))
        frame.verificationSuggestions:SetShown(visible > 0)
    end
    frame.UpdateVerificationSuggestions = updateVerificationSuggestions

    for index = 1, 5 do
        local button = CreateFrame("Button", nil, frame.verificationSuggestions)
        button:SetPoint("TOPLEFT", frame.verificationSuggestions, "TOPLEFT", 5, -5 - (index - 1) * 23)
        button:SetPoint("TOPRIGHT", frame.verificationSuggestions, "TOPRIGHT", -5, -5 - (index - 1) * 23)
        button:SetHeight(23)
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        button.text:SetPoint("LEFT", button, "LEFT", 6, 0)
        button.text:SetPoint("RIGHT", button, "RIGHT", -6, 0)
        button.text:SetJustifyH("LEFT")
        button.text:SetWordWrap(false)
        button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
        button.highlight:SetAllPoints()
        button.highlight:SetColorTexture(1, 0.58, 0.09, 0.18)
        button:SetScript("OnClick", function(self) selectVerificationSuggestion(self.member) end)
        frame.verificationSuggestionButtons[index] = button
    end
    frame.verificationSuggestions:Hide()
    frame.verificationSearch:SetScript("OnTextChanged", function(self)
        self.hint:SetShown(self:GetText() == "")
        if self.iRCSearchClear then self.iRCSearchClear:SetShown(self:GetText() ~= "") end
        updateVerificationSuggestions()
        if not self.settingSelection and frame.tab == "Verification" then
            if frame.scroll then frame.scroll:SetVerticalScroll(0) end
            Dashboard:Refresh()
        end
    end)
    frame.verificationSearch:SetScript("OnEditFocusGained", updateVerificationSuggestions)
    frame.verificationSearch:SetScript("OnEditFocusLost", function()
        if C_Timer and C_Timer.After then
            C_Timer.After(0.1, function()
                if not frame.verificationSearch:HasFocus() then frame.verificationSuggestions:Hide() end
            end)
        else
            frame.verificationSuggestions:Hide()
        end
    end)
    frame.verificationSearch:SetScript("OnEnterPressed", function(self)
        if frame.verificationFirstSuggestion then selectVerificationSuggestion(frame.verificationFirstSuggestion)
        else self:ClearFocus() end
    end)
    frame.verificationSearch:SetScript("OnTabPressed", function(self)
        if frame.verificationFirstSuggestion then selectVerificationSuggestion(frame.verificationFirstSuggestion)
        else self:ClearFocus() end
    end)
    frame.verificationSearch:SetScript("OnEscapePressed", function(self)
        frame.verificationSuggestions:Hide()
        self:ClearFocus()
    end)
    -- Install the shared search styling after our scripts so its clear button
    -- and focus hooks remain attached to the finished input.
    iRC:StyleSearchBox(frame.verificationSearch, frame.verificationSearch.hint)
    frame.verificationSearch.hint:SetWordWrap(false)
    local clearSearch = frame.verificationSearch.iRCSearchClear
    clearSearch.text:SetText("X")
    clearSearch:SetScript("OnClick", function()
        frame.verificationFirstSuggestion = nil
        frame.verificationSuggestions:Hide()
        if frame.scroll then frame.scroll:SetVerticalScroll(0) end
        frame.verificationSearch:SetText("")
        frame.verificationSearch:ClearFocus()
        clearSearch:Hide()
    end)
    frame.summaryCards = {}
    for index = 1, 5 do
        local card = makeSummaryCard(main)
        card:SetSize(172, 46)
        card:SetPoint("TOPLEFT", main, "TOPLEFT", 15 + (index - 1) * 178, -66)
        frame.summaryCards[index] = card
    end
    frame.filterButtons, frame.filters, frame.headers = {}, {}, {}
    for index = 1, 5 do
        local button = iRC:CreatePanelFilterButton(main, 160, 27, "")
        button:SetPoint("TOPLEFT", main, "TOPLEFT", 15 + (index - 1) * 166, -116)
        button.attentionGlow = button:CreateTexture(nil, "ARTWORK")
        button.attentionGlow:SetPoint("TOPLEFT", button, "TOPLEFT", 3, -1)
        button.attentionGlow:SetPoint("TOPRIGHT", button, "TOPRIGHT", -3, -1)
        button.attentionGlow:SetHeight(2)
        button.attentionGlow:SetColorTexture(1, 0.08, 0.02, 1)
        button.attentionGlow:SetAlpha(0)
        button.attentionAnimation = button.attentionGlow:CreateAnimationGroup()
        button.attentionAnimation:SetLooping("BOUNCE")
        local pulse = button.attentionAnimation:CreateAnimation("Alpha")
        pulse:SetFromAlpha(0.12)
        pulse:SetToAlpha(0.72)
        pulse:SetDuration(0.65)
        pulse:SetSmoothing("IN_OUT")
        button:Hide()
        frame.filterButtons[index] = button
    end
    for column = 1, #COLUMN_X do
        local button = CreateFrame("Button", nil, main)
        button:SetSize(COLUMN_WIDTH[column], 18)
        button:SetPoint("TOPLEFT", main, "TOPLEFT", COLUMN_X[column] + 1, -148)
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        button.text:SetAllPoints(button)
        button.text:SetJustifyH(column == 1 and "LEFT" or "CENTER")
        button.text:SetTextColor(unpack(ORANGE))
        button:SetScript("OnClick", function(self)
            if not self.sortKey then return end
            if frame.sortKey == self.sortKey then
                frame.sortAscending = not frame.sortAscending
            else
                frame.sortKey = self.sortKey
                frame.sortAscending = self.alphabetical and true or false
            end
            Dashboard:Refresh()
        end)
        frame.headers[column] = button
    end
    local scroll = CreateFrame("ScrollFrame", nil, main, "UIPanelScrollFrameTemplate")
    iRC:StyleScrollFrame(scroll)
    scroll:SetPoint("TOPLEFT", main, "TOPLEFT", 14, -168)
    scroll:SetPoint("BOTTOMRIGHT", main, "BOTTOMRIGHT", -31, 14)
    frame.scroll = scroll
    local columnBand = main:CreateTexture(nil, "BACKGROUND")
    columnBand:SetPoint("BOTTOMLEFT", scroll, "TOPLEFT", 0, 1)
    columnBand:SetPoint("BOTTOMRIGHT", scroll, "TOPRIGHT", 0, 1)
    columnBand:SetHeight(18)
    columnBand:SetColorTexture(unpack(palette.raised))
    frame.content = CreateFrame("Frame", nil, scroll)
    frame.content:SetWidth(722)
    frame.content:SetHeight(1)
    scroll:SetScrollChild(frame.content)
    frame.rows = {}
    frame.rowData = {}
    frame.emptyText = frame.content:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    frame.emptyText:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 12, -18)
    frame.emptyText:SetPoint("TOPRIGHT", frame.content, "TOPRIGHT", -12, -18)
    frame.emptyText:SetText(iRC:Text("VERIFICATION_EMPTY_LIST"))
    frame.emptyText:Hide()
    frame.memberMenu = CreateFrame("Frame", "iRCMemberManagementMenu", frame, "BackdropTemplate")
    frame.memberMenu:SetSize(336, 160)
    frame.memberMenu:SetFrameStrata("FULLSCREEN_DIALOG")
    frame.memberMenu:SetToplevel(true)
    frame.memberMenu:SetClampedToScreen(true)
    setBackdrop(frame.memberMenu, { 0.035, 0.028, 0.02, 0.99 }, { ORANGE[1], ORANGE[2], ORANGE[3], 1 })
    frame.memberMenu:Hide()
    frame:HookScript("OnHide", function()
        frame.memberMenu:Hide()
        if frame.memberReport then frame.memberReport:Hide() end
    end)
    local outsideClickWatcher = CreateFrame("Frame")
    outsideClickWatcher:RegisterEvent("GLOBAL_MOUSE_DOWN")
    outsideClickWatcher:SetScript("OnEvent", function()
        if frame.memberMenu:IsShown() and not iRC:IsMouseOverFrame(frame.memberMenu) then
            frame.memberMenu:Hide()
        end
        if frame.memberReport and frame.memberReport:IsShown() and not iRC:IsMouseOverFrame(frame.memberReport) then
            frame.memberReport:Hide()
        end
    end)
    local menuTitle = frame.memberMenu:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    menuTitle:SetPoint("TOPLEFT", 16, -12)
    menuTitle:SetPoint("TOPRIGHT", -34, -12)
    menuTitle:SetJustifyH("LEFT")
    frame.memberMenu.title = menuTitle
    local menuHint = frame.memberMenu:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    menuHint:SetPoint("TOPLEFT", menuTitle, "BOTTOMLEFT", 0, -3)
    menuHint:SetText(iRC:Text("MEMBER_MENU_ACTION_HINT"))
    frame.memberMenu.hint = menuHint
    local menuClose = iRC:CreatePanelCloseButton(frame.memberMenu, function() frame.memberMenu:Hide() end)
    menuClose:SetPoint("TOPRIGHT", -4, -4)

    frame.memberReport = iRC.VerificationReport:Create(frame)
    local function showGuildFoundReport(targetName)
        local progression = iRC:GetProgressionMode()
        if progression == "NONE" then
            frame.memberReport:Hide()
            return
        end
        local status = iRC.RaceLockedSync and iRC.RaceLockedSync:GetStatus(targetName)
        local member
        for _, row in ipairs(iRC:GetGuildRosterRows()) do
            if iRC:NormalizeName(row.name) == iRC:NormalizeName(targetName) then
                member = row
                break
            end
        end
        iRC.VerificationReport:Show(frame.memberReport, targetName, member, status, progression)
    end
    frame.showMemberReport = showGuildFoundReport

    local menuActions = {
        { group = "MEMBER_MENU_GROUP_DETAILS", label = "MEMBER_MENU_VIEW_REPORT", run = showGuildFoundReport },
        { group = "MEMBER_MENU_GROUP_DETAILS", label = "MEMBER_MENU_NOTES", permission = "notesView", run = function(targetName)
            if iRC.MemberNotes and iRC.MemberNotes.UI then iRC.MemberNotes.UI:Open(targetName) end
        end },
        { group = "MEMBER_MENU_GROUP_CONTACT", label = "MEMBER_MENU_WHISPER_RULE_VIOLATION", violationOnly = true, run = function(targetName, member)
            local message = ruleViolationWhisper(member)
            if message and SendChatMessage then SendChatMessage(message, "WHISPER", nil, displayMemberName(targetName)) end
        end },
        { group = "MEMBER_MENU_GROUP_DECISIONS", label = "MEMBER_MENU_APPROVE", gmOnly = true, maxLevelOnly = true, tone = "approve", run = function(targetName)
            iRC.RaceLockedSync:SetOverride(targetName, true, true)
        end },
        { group = "MEMBER_MENU_GROUP_DECISIONS", label = "MEMBER_MENU_MARK_CLEAN", gmOnly = true, tone = "approve", run = function(targetName)
            iRC.RaceLockedSync:SetGoldOverride(targetName, true)
        end },
        { group = "MEMBER_MENU_GROUP_DECISIONS", label = "MEMBER_MENU_UNVERIFY", gmOnly = true, maxLevelOnly = true, tone = "danger", run = function(targetName)
            iRC.RaceLockedSync:SetOverride(targetName, false, nil)
        end },
        { group = "MEMBER_MENU_GROUP_DECISIONS", label = "MEMBER_MENU_FLAG", gmOnly = true, tone = "danger", run = function(targetName)
            iRC.RaceLockedSync:SetGoldOverride(targetName, false)
        end },
        { group = "MEMBER_MENU_GROUP_DECISIONS", label = "MEMBER_MENU_RESET", gmOnly = true, tone = "reset", run = function(targetName)
            iRC.RaceLockedSync:SetOverride(targetName, nil, nil)
        end },
    }
    frame.memberMenu.actionButtons = {}
    frame.memberMenu.groupLabels = {}
    for _, action in ipairs(menuActions) do
        if not frame.memberMenu.groupLabels[action.group] then
            local groupLabel = frame.memberMenu:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            groupLabel:SetText(iRC:Text(action.group))
            groupLabel:SetTextColor(unpack(ORANGE))
            frame.memberMenu.groupLabels[action.group] = groupLabel
        end
        local button = CreateFrame("Button", nil, frame.memberMenu, "BackdropTemplate")
        button:SetSize(304, 28)
        setBackdrop(button, { 0.07, 0.055, 0.04, 0.98 }, { 0.30, 0.24, 0.16, 1 })
        button.text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        button.text:SetPoint("LEFT", 12, 0)
        button.text:SetPoint("RIGHT", -10, 0)
        button.text:SetJustifyH("LEFT")
        button.text:SetText(iRC:Text(action.label))
        local highlight = button:CreateTexture(nil, "HIGHLIGHT")
        highlight:SetPoint("TOPLEFT", 3, -3)
        highlight:SetPoint("BOTTOMRIGHT", -3, 3)
        highlight:SetColorTexture(ORANGE[1], ORANGE[2], ORANGE[3], 0.16)
        button.runAction = action.run
        button.gmOnly = action.gmOnly
        button.maxLevelOnly = action.maxLevelOnly
        button.violationOnly = action.violationOnly
        button.permission = action.permission
        button.group = action.group
        button.tone = action.tone
        button:SetScript("OnClick", function(self)
            local targetName = frame.memberMenu.targetName
            frame.memberMenu:Hide()
            if targetName then self.runAction(targetName, frame.memberMenu.targetMember) end
        end)
        frame.memberMenu.actionButtons[#frame.memberMenu.actionButtons + 1] = button
    end
    scroll:HookScript("OnVerticalScroll", function() Dashboard:RenderVisibleRows() end)
    frame.tab = "Verification"
    return frame
end

-- Sorting, filtering, and virtualized rows ---------------------------------

local function setHeaders(frame, values, sortKeys, defaultKey, columnX, columnWidth, headerY)
    columnX, columnWidth = columnX or COLUMN_X, columnWidth or COLUMN_WIDTH
    if frame.embedded then
        local availableWidth = math.max(520, (frame.main:GetWidth() or 700) - 46)
        local finalIndex = #columnX
        local sourceWidth = (columnX[finalIndex] or 0) + (columnWidth[finalIndex] or 0)
        local scale = sourceWidth > 0 and math.min(1, availableWidth / sourceWidth) or 1
        local scaledX, scaledWidth = {}, {}
        for index = 1, #columnX do
            scaledX[index] = math.floor((columnX[index] or 0) * scale + 0.5)
            scaledWidth[index] = math.max(35, math.floor((columnWidth[index] or 0) * scale + 0.5))
        end
        columnX, columnWidth = scaledX, scaledWidth
        frame.content:SetWidth(availableWidth)
    else
        frame.content:SetWidth(722)
    end
    headerY = headerY or (frame.embedded and -172 or -156)
    if frame.tab == "Verification" then headerY = frame.embedded and -157 or -122 end
    frame.content.columnX, frame.content.columnWidth = columnX, columnWidth
    frame.scroll:ClearAllPoints()
    frame.scroll:SetPoint("TOPLEFT", frame.main, "TOPLEFT", 14, headerY - 20)
    frame.scroll:SetPoint("BOTTOMRIGHT", frame.main, "BOTTOMRIGHT", -31, 14)
    if not frame.sortKey or frame.sortTab ~= frame.tab then
        frame.sortTab, frame.sortKey = frame.tab, defaultKey
        frame.sortAscending = defaultKey == "name" or defaultKey == "race" or defaultKey == "class" or defaultKey == "source"
    end
    for index = 1, #COLUMN_X do
        local header = frame.headers[index]
        header:ClearAllPoints()
        -- Use the list's origin for both headers and cells; anchoring headers
        -- to the main panel omitted the scroll frame's horizontal inset.
        header:SetPoint("TOPLEFT", frame.scroll, "TOPLEFT", columnX[index] or COLUMN_X[index], 20)
        header:SetWidth(columnWidth[index] or COLUMN_WIDTH[index])
        header.text:SetJustifyH(index == 1 and "LEFT" or "CENTER")
        header.text:SetWordWrap(false)
        for _, row in ipairs(frame.rows) do
            local columnText = row.columns[index]
            columnText:ClearAllPoints()
            columnText:SetPoint("LEFT", row, "LEFT", columnX[index] or COLUMN_X[index], 0)
            columnText:SetWidth(columnWidth[index] or COLUMN_WIDTH[index])
            columnText:SetJustifyH(index == 1 and "LEFT" or "CENTER")
            columnText:SetWordWrap(frame.tab ~= "Verification")
        end
        local key = sortKeys and sortKeys[index]
        header.sortKey = key
        header.alphabetical = key == "name" or key == "race" or key == "class" or key == "source"
        local sorted = key and key == frame.sortKey
        local indicator = sorted and (frame.sortAscending and " ^" or " v") or ""
        header.text:SetText((values[index] or "") .. indicator)
        header.text:SetTextColor(unpack(sorted and iRC.PanelColors.category or iRC.PanelColors.muted))
        header:SetShown(key ~= nil)
    end
end

local function setFilters(frame, choices)
    if #choices == 0 then
        for _, button in ipairs(frame.filterButtons) do
            button.attentionAnimation:Stop()
            button.attentionGlow:SetAlpha(0)
            button:Hide()
        end
        return "all"
    end
    local selected = frame.filters[frame.tab]
    local available = false
    for _, choice in ipairs(choices) do if choice.id == selected then available = true break end end
    if not available then selected = choices[1].id; frame.filters[frame.tab] = selected end
    for index, button in ipairs(frame.filterButtons) do
        local choice = choices[index]
        if choice then
            local five = #choices == 5
            local verification = frame.tab == "Verification"
            local availableWidth = (frame.main and frame.main:GetWidth() or 752) - 31
            local width = verification and math.max(80, math.floor((availableWidth - (#choices - 1) * 6) / #choices))
                or (five and 130 or 160)
            button:SetSize(width, verification and 26 or 27)
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", frame.main, "TOPLEFT", 15 + (index - 1) * (verification and width + 6 or (five and 136 or 166)),
                verification and (frame.embedded and -118 or -83) or (frame.embedded and -140 or -124))
            local active = choice.id == selected
            button.text:SetText(choice.label .. (choice.count ~= nil and (" (" .. choice.count .. ")") or ""))
            iRC:UpdatePanelNavigation(button, button.text, active)
            if choice.flash then
                if not button.attentionAnimation:IsPlaying() then button.attentionAnimation:Play() end
            else
                button.attentionAnimation:Stop()
                button.attentionGlow:SetAlpha(0)
            end
            button:SetScript("OnClick", function()
                frame.filters[frame.tab] = choice.id
                frame.scroll:SetVerticalScroll(0)
                Dashboard:Refresh()
            end)
            button:Show()
        else
            button.attentionAnimation:Stop()
            button.attentionGlow:SetAlpha(0)
            button:Hide()
        end
    end
    return selected
end

local function openMemberManagementMenu(frame, member)
    if not iRC:HasGuildPermission("verification") or not member or not member.name then return end
    local menu = frame.memberMenu
    local cursorX, cursorY = GetCursorPosition()
    menu.targetName = member.name
    menu.targetMember = member
    menu.title:SetText(displayMemberName(member.name))
    local menuProgression = iRC:GetProgressionMode()
    local guildFoundDecisionAllowed = (tonumber(member.level) or 0) >= 60
        or menuProgression == "SELF_FOUND_OR_GUILD_FOUND" or menuProgression == "GUILD_FOUND"
    local yOffset, currentGroup = 54, nil
    for _, groupLabel in pairs(menu.groupLabels) do groupLabel:Hide() end
    for _, button in ipairs(menu.actionButtons) do
        local hasViolationMessage = not button.violationOnly or ruleViolationWhisper(member) ~= nil
        local shown = hasViolationMessage and (not button.permission or iRC:HasGuildPermission(button.permission))
            and (not button.gmOnly or iRC:HasGuildPermission("verification"))
            and (not button.maxLevelOnly or guildFoundDecisionAllowed or iRC:IsTestAdminGuildMaster())
        button:SetShown(shown)
        if shown then
            local eligible = not button.maxLevelOnly or guildFoundDecisionAllowed
            button:SetEnabled(eligible)
            if currentGroup ~= button.group then
                currentGroup = button.group
                local groupLabel = menu.groupLabels[currentGroup]
                groupLabel:ClearAllPoints()
                groupLabel:SetPoint("TOPLEFT", 18, -yOffset)
                groupLabel:Show()
                yOffset = yOffset + 19
            end
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", 16, -yOffset)
            local border = not eligible and GRAY or (button.tone == "approve" and GREEN or (button.tone == "danger" and RED or (button.tone == "reset" and GRAY or ORANGE)))
            button:SetBackdropBorderColor(border[1], border[2], border[3], button.tone and 0.9 or 0.45)
            button.text:SetTextColor(border[1], border[2], border[3])
            yOffset = yOffset + 31
        end
    end
    menu:SetHeight(yOffset + 12)
    menu:ClearAllPoints()
    -- The menu inherits the verification window's scale. Cursor coordinates
    -- are physical pixels, so convert them using the menu's effective scale.
    local menuScale = menu:GetEffectiveScale()
    if not menuScale or menuScale <= 0 then menuScale = UIParent:GetEffectiveScale() or 1 end
    menu:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", cursorX / menuScale, cursorY / menuScale)
    menu:Show()
    menu:Raise()
end

local function filterAndSort(frame, items, shouldInclude, valueFor)
    local filtered = {}
    for _, item in ipairs(items) do if shouldInclude(item) then filtered[#filtered + 1] = item end end
    table.sort(filtered, function(a, b)
        local first, second = valueFor(a, frame.sortKey), valueFor(b, frame.sortKey)
        if type(first) == "string" then first, second = string.lower(first), string.lower(tostring(second or "")) end
        if first == second then return tostring(a.name or a.race or "") < tostring(b.name or b.race or "") end
        if frame.sortAscending then return first < second end
        return first > second
    end)
    return filtered
end

local function memberMatchesIdentitySearch(member, query)
    if query == "" then return true end
    if iRC:FormatPlayerName(member.name):lower():find(query, 1, true) then return true end
    if not iRC.Identity then return false end
    for _, linkedName in ipairs(iRC.Identity:GetLinkedCharacters(member.name)) do
        if iRC:FormatPlayerName(linkedName):lower():find(query, 1, true) then return true end
    end
    return false
end

local function setSummaryCards(frame, cards)
    for index, card in ipairs(frame.summaryCards) do
        local item = cards[index] or {}
        if not item.label then card:Hide() else
        local five = #cards == 5
        card:SetSize(five and 135 or 172, 46)
        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", frame.main, "TOPLEFT", 15 + (index - 1) * (five and 141 or 178),
            frame.embedded and -82 or -66)
        card.label:SetText(item.label or "")
        card.value:SetText(item.value or "")
        local color = item.color or ORANGE
        card.value:SetTextColor(unpack(color))
        card:SetBackdropBorderColor(color[1], color[2], color[3], 0.72)
        card:Show()
        end
    end
end

local function setRow(frame, index, values, color, onClick, tooltip)
    local data = { values = values, color = color, onClick = onClick, tooltip = tooltip }
    frame.rowData[index] = data
    return data
end

local materializeVerificationRow

local function renderRow(row, data)
    if data.verificationMember then materializeVerificationRow(data) end
    local values, color, onClick, tooltip = data.values, data.color, data.onClick, data.tooltip
    for column = 1, #COLUMN_X do
        row.columns[column]:SetText(values[column] or "")
        row.columns[column]:SetWordWrap(not data.verificationList)
        local columnColor = data.columnColors and data.columnColors[column]
        row.columns[column]:SetTextColor(unpack(columnColor or (column == 1 and (color or ORANGE) or GRAY)))
    end
    local border = color or ORANGE
    row.divider:SetShown(data.verificationList == true)
    if data.verificationList then
        local x, width = data.columnX or VERIFICATION_COLUMN_X, data.columnWidth or VERIFICATION_COLUMN_WIDTH
        row:SetBackdropColor(unpack(data.stripe and iRC.PanelColors.raised or iRC.PanelColors.content))
        row:SetBackdropBorderColor(0, 0, 0, 0)
        row.statusAccent:SetColorTexture(border[1], border[2], border[3], 0.85)
        row.statusAccent:Show()
        row.columns[1]:ClearAllPoints()
        row.columns[1]:SetPoint("TOPLEFT", row, "TOPLEFT", x[1], -4)
        row.columns[1]:SetWidth(width[1])
        row.columns[1]:SetWordWrap(false)
        row.memberDetail:ClearAllPoints()
        row.memberDetail:SetPoint("TOPLEFT", row, "TOPLEFT", x[1], -23)
        row.memberDetail:SetWidth(width[1])
        row.memberDetail:SetText(data.memberDetail)
        row.memberDetail:Show()
    else
        row:SetBackdropColor(0.08, 0.07, 0.06, 0.96)
        row:SetBackdropBorderColor(border[1], border[2], border[3], 0.62)
        row.memberDetail:Hide()
        row.statusAccent:Hide()
    end
    row:SetScript("OnClick", onClick)
    row:SetScript("OnEnter", tooltip and function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        local hoverText = data.attentionSince and (tooltip .. "\n" .. formatAttentionTimer(data.attentionSince)) or tooltip
        GameTooltip:SetText(hoverText, 1, 1, 1, 1, true)
        GameTooltip:Show()
    end or nil)
    row:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    row:Show()
end

function Dashboard:RenderVisibleRows()
    local frame = self.frame
    if not frame or not frame.rowData then return end
    local rowHeight, rowSpacing = listRowMetrics(frame)
    local first = math.floor(frame.scroll:GetVerticalScroll() / rowSpacing) + 1
    local visible = math.max(0, math.min(#frame.rowData - first + 1, math.ceil(frame.scroll:GetHeight() / rowSpacing) + 1))
    for slot = 1, visible do
        local index = first + slot - 1
        local row = frame.rows[slot]
        if not row then row = makeRow(frame.content, index); frame.rows[slot] = row end
        row:ClearAllPoints()
        row:SetHeight(rowHeight)
        row:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -((index - 1) * rowSpacing))
        row:SetPoint("TOPRIGHT", frame.content, "TOPRIGHT", 0, -((index - 1) * rowSpacing))
        frame.rowData[index].stripe = index % 2 == 0
        frame.rowData[index].columnX, frame.rowData[index].columnWidth = frame.content.columnX, frame.content.columnWidth
        renderRow(row, frame.rowData[index])
    end
    for slot = visible + 1, #frame.rows do frame.rows[slot]:Hide() end
end

local function classSummary(classes)
    local list = {}
    for class, count in pairs(classes or {}) do list[#list + 1] = class .. " " .. count end
    table.sort(list)
    return table.concat(list, ", ")
end

local function getEffectiveVerificationState(member, progressionMode, usesGuildFound, connection)
    if member.raceMismatch or member.classMismatch then return "attention" end
    local state = member.verification and member.verification.state or "missing"
    if state == "optional" then return state end
    local hasLiveAddon = iRC:IsLiveAddonState(state)
    local guildFoundStatus = memberGuildFoundStatus(member, connection)
    local personalBank = iRC.Identity and iRC.Identity:IsPersonalBank(member.name)
    local progressionRulesActive = progressionMode ~= "NONE"
    local guildFoundApplies = progressionRulesActive and (personalBank or (usesGuildFound
        and iRC:IsGuildFoundProgressionApplicable(member.level, member.selfFound, connection and connection.rules)))
    if guildFoundApplies and guildFoundStatus and guildFoundStatus.playtimeReviewPending then return "attention" end
    if state == "verified" and guildFoundApplies and guildFoundStatus and guildFoundStatus.clean == false then
        return "attention"
    end
    if not personalBank and progressionMode == "SELF_FOUND" and (member.level or 0) < 60
        and hasLiveAddon and member.selfFound ~= true then
        return "attention"
    end
    local needsGuildFoundVerification = hasLiveAddon and guildFoundApplies
    if needsGuildFoundVerification
        and not (guildFoundStatus and guildFoundStatus.verified == true and guildFoundStatus.clean == true) then
        return "attention"
    end
    return state
end

materializeVerificationRow = function(data)
    local member, context, frame = data.verificationMember, data.verificationContext, data.frame
    local progressionMode, progressionRulesActive = context.progressionMode, context.progressionRulesActive
    local usesSelfFound, usesGuildFound = context.usesSelfFound, context.usesGuildFound
    local verification = member.verification or { state = "missing", label = "Addon not detected" }
    local addon = member.profile and (iRC.Colors.Green .. "iRC" .. iRC.Colors.Reset
            .. " v" .. (member.addonVersion or "?"))
        or verification.label
    local raceWarning, classWarning
    if member.raceMismatch and member.raceCheck then
        local actualRace = iRC:Text("GUILD_RACE_" .. member.raceCheck.actual)
        local expectedRace = iRC:Text("GUILD_RACE_" .. member.raceCheck.expected)
        raceWarning = iRC:Text("VERIFICATION_WRONG_RACE", actualRace, expectedRace)
    end
    if member.classMismatch and member.classCheck then
        classWarning = iRC:Text("VERIFICATION_WRONG_CLASS",
            iRC:GetClassDisplayName(member.classCheck.actual), iRC:GetClassDisplayName(member.classCheck.expected))
    end
    local liveState = verification.state
    local hasLiveAddon = iRC:IsLiveAddonState(liveState)
    local guildFoundStatus = memberGuildFoundStatus(member, context.connection)
    local progressText, progressColor
    local personalBank = iRC.Identity and iRC.Identity:IsPersonalBank(member.name)
    if personalBank and progressionRulesActive then
        local verified = guildFoundStatus and guildFoundStatus.verified == true
        progressText = iRC:Text("VERIFICATION_GUILD_FOUND",
            iRC:Text(hasLiveAddon and verified and "RL_VERIFIED" or "RL_UNVERIFIED"))
        progressColor = hasLiveAddon and verified and GREEN or RED
    elseif progressionMode == "SELF_FOUND_OR_GUILD_FOUND" then
        if member.selfFound then
            progressText, progressColor = iRC:Text("VERIFICATION_SELF_FOUND", iRC:Text("SELF_FOUND_ACTIVE")), GREEN
        elseif guildFoundStatus and guildFoundStatus.verified == true then
            progressText, progressColor = iRC:Text("VERIFICATION_GUILD_FOUND", iRC:Text("RL_VERIFIED")), GREEN
        else
            progressText, progressColor = iRC:Text("VERIFICATION_GUILD_FOUND", iRC:Text("RL_UNVERIFIED")), RED
        end
    elseif progressionMode == "GUILD_FOUND" then
        local verified = guildFoundStatus and guildFoundStatus.verified == true
        progressText = iRC:Text("VERIFICATION_GUILD_FOUND", iRC:Text(hasLiveAddon and verified and "RL_VERIFIED" or "RL_UNVERIFIED"))
        progressColor = hasLiveAddon and verified and GREEN or RED
    elseif usesSelfFound and (member.level or 0) < 60 then
        progressText = hasLiveAddon and iRC:Text("VERIFICATION_SELF_FOUND",
            iRC:Text(member.selfFound and "SELF_FOUND_ACTIVE" or "SELF_FOUND_INACTIVE"))
            or iRC:Text("VERIFICATION_SELF_FOUND_UNKNOWN")
        progressColor = hasLiveAddon and (member.selfFound and GREEN or RED) or GRAY
    elseif usesGuildFound and (member.level or 0) >= 60 then
        local verified = guildFoundStatus and guildFoundStatus.verified == true
        progressText = iRC:Text("VERIFICATION_GUILD_FOUND", iRC:Text(hasLiveAddon and verified and "RL_VERIFIED" or "RL_UNVERIFIED"))
        progressColor = hasLiveAddon and verified and GREEN or RED
    else
        progressText = iRC:Text(hasLiveAddon and "RL_VERIFIED" or "RL_UNVERIFIED")
        progressColor = hasLiveAddon and GREEN or RED
    end
    local belowMaxLevel = (member.level or 0) < 60
    local lowerLevelStatusOK = hasLiveAddon
    local lowerLevelOffline = liveState == "offline" or liveState == "inactive"
    local selfFoundViolation = not personalBank and progressionMode == "SELF_FOUND" and belowMaxLevel
        and lowerLevelStatusOK and member.selfFound ~= true
    local guildFoundApplies = progressionRulesActive and (personalBank or usesGuildFound
        and iRC:IsGuildFoundProgressionApplicable(member.level, member.selfFound, context.connection and context.connection.rules))
    local monitoringUnknown = guildFoundApplies
        and not (guildFoundStatus and guildFoundStatus.clean ~= nil)
    local cleanText = selfFoundViolation and iRC:Text("VERIFICATION_SELF_FOUND_INACTIVE_STATUS")
        or (belowMaxLevel and iRC:Text(lowerLevelStatusOK and "VERIFICATION_OK"
        or (lowerLevelOffline and "VERIFICATION_OFFLINE" or "RL_UNVERIFIED")) or iRC:Text("RL_STATUS_UNKNOWN"))
    if not lowerLevelStatusOK then
        cleanText = iRC:Text(lowerLevelOffline and "VERIFICATION_OFFLINE" or "RL_UNVERIFIED")
    elseif monitoringUnknown then
        cleanText = iRC:Text("VERIFICATION_GOLD", iRC:Text("RL_STATUS_UNKNOWN"))
    elseif guildFoundApplies and guildFoundStatus and guildFoundStatus.clean == false then
        cleanText = iRC:Text("VERIFICATION_GOLD", iRC:Text("RL_FLAGGED"))
    elseif guildFoundApplies and guildFoundStatus and guildFoundStatus.playtimeReviewPending then
        cleanText = iRC:Text("GF_REPORT_PLAYED_REVIEW")
    elseif guildFoundApplies
        and guildFoundStatus and guildFoundStatus.clean ~= nil then
        cleanText = iRC:Text("VERIFICATION_GOLD", iRC:Text(guildFoundStatus.clean and "RL_CLEAN" or "RL_FLAGGED"))
    end
    if not hasLiveAddon then
        progressText, progressColor = "", GRAY
        cleanText = guildFoundApplies and guildFoundStatus and guildFoundStatus.playtimeReviewPending
            and iRC:Text("GF_REPORT_PLAYED_REVIEW") or ""
    end
    -- Keep the hover aligned with the current row. Historical evidence and
    -- review timestamps belong in the full report, even after a clean review.
    local tooltipLines = { displayMemberName(member.name), verification.label }
    if progressionRulesActive and progressText ~= "" then tooltipLines[#tooltipLines + 1] = progressText end
    if progressionRulesActive and cleanText ~= "" then tooltipLines[#tooltipLines + 1] = cleanText end
    if raceWarning then tooltipLines[#tooltipLines + 1] = raceWarning end
    if classWarning then tooltipLines[#tooltipLines + 1] = classWarning end
    if progressionRulesActive and frame.showMemberReport then
        tooltipLines[#tooltipLines + 1] = "\n" .. iRC:Text("VERIFICATION_REPORT_HINT")
    end
    if progressionRulesActive and context.canVerify then
        tooltipLines[#tooltipLines + 1] = iRC:Text("MEMBER_MENU_HINT")
    end
    local statusTooltip = table.concat(tooltipLines, "\n")
    local effectiveState = context.verificationStates[member]
    local color = effectiveState == "attention" and RED
        or (verification.state == "verified" and GREEN
        or ((verification.state == "offline" or verification.state == "inactive" or verification.state == "optional") and GRAY or RED))
    local rowValues = { displayMemberName(member.name), tostring(member.level), addon }
    if progressionRulesActive then
        -- The column already supplies the context. Keep only the short result
        -- in the cell; the hover retains the full progression/monitoring label.
        rowValues[4] = progressText:gsub("^[^:]+:%s*", "")
        rowValues[5] = cleanText:gsub("^[^:]+:%s*", "")
    end
    local selectedMember = member
    local rowClick = progressionRulesActive and function(_, mouseButton)
        if mouseButton == "RightButton" then openMemberManagementMenu(frame, selectedMember)
        elseif frame.showMemberReport then frame.showMemberReport(selectedMember.name) end
    end or nil
    data.values, data.color, data.onClick, data.tooltip = rowValues, color, rowClick, statusTooltip
    data.verificationList = true
    data.memberDetail = (member.race or "Unknown") .. " · " .. iRC:GetClassDisplayName(member.class or "UNKNOWN")
    data.attentionSince = member.attentionSince
    data.columnColors = { [3] = (member.raceMismatch or member.classMismatch) and RED or nil }
    if progressionRulesActive then
        data.columnColors[4] = progressColor
        data.columnColors[5] = (selfFoundViolation
            or (hasLiveAddon and guildFoundApplies and guildFoundStatus and guildFoundStatus.clean == false)) and RED
            or (guildFoundApplies and guildFoundStatus and guildFoundStatus.playtimeReviewPending and ORANGE)
            or (monitoringUnknown and GRAY)
            or (not lowerLevelStatusOK and (lowerLevelOffline and GRAY or RED)
            or (belowMaxLevel and GREEN
            or (guildFoundApplies and guildFoundStatus and guildFoundStatus.clean ~= nil and (guildFoundStatus.clean and GREEN or RED) or GRAY)))
    end
    data.verificationMember, data.verificationContext, data.frame = nil, nil, nil
end

-- Attention reminders -------------------------------------------------------

local function getVerificationModel(dashboard, connection)
    local rules = iRC:GetConnectionRules() or {}
    local progressionMode = iRC:GetProgressionMode(rules)
    local responseRequired = iRC:IsAddonResponseRequired(connection)
    local usesGuildFound = progressionMode == "SELF_FOUND_OR_GUILD_FOUND" or progressionMode == "GUILD_FOUND"
        or (progressionMode == "SELF_FOUND" and iRC:GetMaxLevelProgressionMode(rules) == "GUILD_FOUND")
    local members = iRC:GetGuildRosterRows()
    local rosterRevision = iRC.GetGuildRosterRevision and iRC:GetGuildRosterRevision()
    local cache = dashboard.verificationCache
    if rosterRevision and cache and cache.rosterRevision == rosterRevision and cache.members == members
        and cache.connection == connection and cache.progressionMode == progressionMode
        and cache.usesGuildFound == usesGuildFound and cache.responseRequired == responseRequired then
        return cache
    end

    cache = {
        rosterRevision = rosterRevision, members = members, connection = connection,
        progressionMode = progressionMode, usesGuildFound = usesGuildFound, responseRequired = responseRequired,
        verificationStates = {}, views = {}, verified = 0, optional = 0, attention = 0, offline = 0,
    }
    for _, member in ipairs(members) do
        local state = getEffectiveVerificationState(member, progressionMode, usesGuildFound, connection)
        cache.verificationStates[member] = state
        if state == "verified" then cache.verified = cache.verified + 1
        elseif state == "optional" then cache.optional = cache.optional + 1
        elseif state == "offline" or state == "inactive" then cache.offline = cache.offline + 1
        elseif iRC:IsAttentionVerificationState(state) then cache.attention = cache.attention + 1 end
    end
    dashboard.verificationCache = cache
    return cache
end

function Dashboard:GetNeedsAttentionCount()
    if not iRC:IsGuildConnectionActive() then return 0, false end
    local model = getVerificationModel(self, iRC:GetConnection())
    return model.attention, model.responseRequired or model.progressionMode ~= "NONE"
end

local attentionReminderMembers = {}
local attentionReminderPending = false
local attentionReminderToken = 0
local attentionCheckPending = false
local attentionReminderLastAt = 0
local ATTENTION_REMINDER_COOLDOWN = 300

function Dashboard:CheckAttentionReminder(periodic)
    if not iRC:GetSettings().showAttentionReminders
        or not iRC:HasGuildPermission("verification") or not iRC:IsGuildConnectionActive() then
        attentionReminderMembers = {}
        attentionReminderPending = false
        attentionReminderToken = attentionReminderToken + 1
        return 0
    end
    local rules = iRC:GetConnectionRules() or {}
    local connection = iRC:GetConnection()
    local progressionMode = iRC:GetProgressionMode(rules)
    local usesGuildFound = progressionMode == "SELF_FOUND_OR_GUILD_FOUND" or progressionMode == "GUILD_FOUND"
        or (progressionMode == "SELF_FOUND" and iRC:GetMaxLevelProgressionMode(rules) == "GUILD_FOUND")
    local current, count, added = {}, 0, false
    for _, member in ipairs(iRC:GetGuildRosterRows()) do
        local state = getEffectiveVerificationState(member, progressionMode, usesGuildFound, connection)
        if iRC:IsAttentionVerificationState(state) then
            local key = iRC:NormalizeName(member.name)
            current[key] = true
            count = count + 1
            if not attentionReminderMembers[key] then added = true end
        end
    end
    attentionReminderMembers = current
    local reminderReady = time() - attentionReminderLastAt >= ATTENTION_REMINDER_COOLDOWN
    if count > 0 and reminderReady and (periodic == true or periodic == "delayed") then
        if periodic == true and attentionReminderPending then
            attentionReminderPending = false
            attentionReminderToken = attentionReminderToken + 1
        end
        attentionReminderLastAt = time()
        iRC:Print(iRC.Colors.Yellow .. iRC:Text("VERIFICATION_ATTENTION_REMINDER", count) .. iRC.Colors.Reset)
    elseif count > 0 and reminderReady and added and not attentionReminderPending then
        attentionReminderPending = true
        attentionReminderToken = attentionReminderToken + 1
        local token = attentionReminderToken
        C_Timer.After(15, function()
            if not attentionReminderPending or token ~= attentionReminderToken then return end
            attentionReminderPending = false
            Dashboard:CheckAttentionReminder("delayed")
        end)
    end
    return count
end

function Dashboard:ScheduleAttentionReminderCheck()
    if attentionCheckPending then return end
    if not C_Timer or not C_Timer.After then self:CheckAttentionReminder(false); return end
    attentionCheckPending = true
    C_Timer.After(1, function()
        attentionCheckPending = false
        Dashboard:CheckAttentionReminder(false)
    end)
end

-- Data refresh and view selection ------------------------------------------

function Dashboard:Refresh()
    self.pendingRefresh = nil
    local frame = self:Create()
    frame.rowData = {}
    local connection = iRC:GetConnection()
    if frame.tab ~= "Verification" and frame.memberMenu then frame.memberMenu:Hide() end
    if frame.tab == "Champions" or frame.tab == "Leaderboard" then frame.tab = "Verification" end
    local canVerify = iRC:HasGuildPermission("verification")
    local canViewIncidents = iRC:HasGuildPermission("incidents")
    if frame.tabs.Verification then frame.tabs.Verification:SetShown(canVerify) end
    if frame.tabs.Incidents then frame.tabs.Incidents:SetShown(canViewIncidents) end
    if frame.tab == "Incidents" and not canViewIncidents then
        frame.tab = canVerify and "Verification" or "Incidents"
    elseif frame.tab == "Verification" and not canVerify then
        frame.tab = canViewIncidents and "Incidents" or "Verification"
    end
    frame.verificationSearch:SetShown(frame.tab == "Verification")
    if frame.tab == "Verification" then
        local searchTop = frame.embedded and -84 or -49
        frame.verificationSearch:ClearAllPoints()
        frame.verificationSearch:SetPoint("TOPLEFT", frame.main, "TOPLEFT", 15, searchTop)
        frame.verificationSearch:SetPoint("TOPRIGHT", frame.main, "TOPRIGHT", -16, searchTop)
        if frame.UpdateVerificationSuggestions then frame.UpdateVerificationSuggestions() end
    else
        frame.verificationSuggestions:Hide()
    end
    local visibleTabIndex, embeddedTabX = 0, 15
    for _, tab in ipairs(frame.tabOrder or {}) do
        if tab:IsShown() then
            visibleTabIndex = visibleTabIndex + 1
            tab:ClearAllPoints()
            tab.label:ClearAllPoints()
            tab.label:SetText(tab.displayLabel or tab.tabName)
            if frame.embedded then
                tab:SetSize(112, 26)
                tab:SetPoint("TOPLEFT", frame.main, "TOPLEFT", embeddedTabX, -47)
                embeddedTabX = embeddedTabX + tab:GetWidth() + 8
                tab.label:SetPoint("CENTER")
            else
                tab:SetSize(tab.adminOnly and 156 or 166, 34)
                tab:SetPoint("TOPLEFT", frame.sidebar, "TOPLEFT", tab.adminOnly and 24 or 14,
                    -((visibleTabIndex - 1) * 36 + 43))
                tab.label:SetPoint("LEFT", 10, 0)
                tab.label:SetText((tab.adminOnly and "- " or "") .. (tab.displayLabel or tab.tabName))
            end
        end
    end
    frame.status:SetText(connection and (iRC:IsGuildConnectionActive() and (iRC.Colors.Green .. "Connected: " .. iRC.Colors.Reset .. connection.guildName) or (iRC.Colors.Yellow .. iRC:Text("DASHBOARD_STATUS_INACTIVE") .. " " .. iRC.Colors.Reset .. connection.guildName)) or (iRC.Colors.Red .. "No guild connection" .. iRC.Colors.Reset))
    for name, tab in pairs(frame.tabs) do
        local active = name == frame.tab
        if frame.embedded then
            tab:SetBackdropColor(active and 0.18 or 0.055, active and 0.09 or 0.045,
                active and 0.025 or 0.035, 0.96)
            tab:SetBackdropBorderColor(active and ORANGE[1] or 0.28,
                active and ORANGE[2] or 0.23, active and ORANGE[3] or 0.16, active and 1 or 0.9)
            tab.label:SetTextColor(active and 1 or 0.78, active and 0.82 or 0.72,
                active and 0.36 or 0.62)
        else
            tab:SetBackdropColor(active and 0.24 or 0.08, active and 0.16 or 0.06,
                active and 0.04 or 0.04, 0.96)
            tab.label:SetTextColor(unpack(active and ORANGE or GRAY))
        end
    end
    local count = 0
    if frame.tab == "Overview" then
        local groups = iRC:GetRaceOverview()
        local members, addonUsers, selfFound, factions = 0, 0, 0, 0
        for _, group in ipairs(groups) do
            members = members + (group.members or 0)
            addonUsers = addonUsers + (group.addonUsers or 0)
            selfFound = selfFound + (group.selfFound or 0)
            factions = factions + 1
        end
        setSummaryCards(frame, {
            { label = "Guild members", value = tostring(members), color = ORANGE },
            { label = "Live addon users", value = tostring(addonUsers), color = GREEN },
            { label = "Self-Found active", value = tostring(selfFound), color = GREEN },
            { label = "Races represented", value = tostring(factions), color = ORANGE },
        })
        setFilters(frame, {})
        frame.title:SetText("Faction race overview")
        frame.subtitle:SetText("A guild-level snapshot of each race represented in your guild connection.")
        setHeaders(frame, { "Race", "Members / Avg. level", "Addon / Self-Found", "Class mix" }, { "race", "members", "addonUsers", "classes" }, "members", OVERVIEW_COLUMN_X, OVERVIEW_COLUMN_WIDTH, -130)
        groups = filterAndSort(frame, groups, function() return true end, function(group, key)
            if key == "race" then return group.race or "" end
            if key == "addonUsers" then return group.addonUsers or 0 end
            if key == "classes" then return classSummary(group.classes) end
            return group.members or 0
        end)
        for _, group in ipairs(groups) do
            count = count + 1
            setRow(frame, count, { group.race, group.members .. " / " .. group.averageLevel, group.addonUsers .. " / " .. group.selfFound, classSummary(group.classes) }, ORANGE)
        end
    elseif frame.tab == "Verification" then
        local verificationCache = getVerificationModel(self, connection)
        local members = verificationCache.members
        local responseRequired = verificationCache.responseRequired
        local progressionMode = verificationCache.progressionMode
        local progressionRulesActive = progressionMode ~= "NONE"
        local attentionRelevant = responseRequired or progressionRulesActive
        if not progressionRulesActive then
            frame.memberReport:Hide()
            frame.memberMenu:Hide()
        end
        local usesSelfFound = progressionMode == "SELF_FOUND" or progressionMode == "SELF_FOUND_OR_GUILD_FOUND"
        local usesGuildFound = verificationCache.usesGuildFound
        local verified, optional = verificationCache.verified, verificationCache.optional
        local attention, offline = verificationCache.attention, verificationCache.offline
        local verificationStates = verificationCache.verificationStates
        local function effectiveVerificationState(member)
            return verificationStates[member]
        end
        local canVerify = iRC:HasGuildPermission("verification")
        -- The filter counts replace the separate summary cards on this page.
        setSummaryCards(frame, {})
        local filters
        if attentionRelevant then
            filters = { { id = "all", label = "All members", count = #members },
                { id = "attention", label = "Needs attention", count = attention, flash = attention > 0 },
                { id = "verified", label = "Verified", count = verified } }
            if not responseRequired then
                filters[#filters + 1] = { id = "optional", label = iRC:Text("VERIFICATION_OPTIONAL_CARD"), count = optional }
            end
        else
            filters = {
                { id = "all", label = "All members", count = #members },
                { id = "verified", label = "Verified", count = verified },
                { id = "optional", label = iRC:Text("VERIFICATION_OPTIONAL_CARD"), count = optional },
            }
        end
        filters[#filters + 1] = { id = "offline", label = iRC:Text("VERIFICATION_OFFLINE"), count = offline }
        local filter = setFilters(frame, filters)
        frame.title:SetText("Guild verification")
        frame.subtitle:SetText(iRC:Text("VERIFICATION_LIST_DESC"))
        if progressionRulesActive then
            setHeaders(frame,
                { "Member", "Lvl", "iRC status", "Progression", "Status" },
                { "name", "level", "status", "progress", "clean" }, "name", VERIFICATION_COLUMN_X, VERIFICATION_COLUMN_WIDTH)
        else
            setHeaders(frame,
                { "Member", "Level", "iRC status" },
                { "name", "level", "status" }, "name", VERIFICATION_SIMPLE_X, VERIFICATION_SIMPLE_WIDTH)
        end
        local searchQuery = frame.verificationSearch:GetText():lower():gsub("^%s+", ""):gsub("%s+$", "")
        local viewKey = table.concat({ filter, searchQuery, tostring(frame.sortKey),
            frame.sortAscending and "1" or "0" }, "\31")
        local cachedView = verificationCache.views[viewKey]
        if cachedView then
            members = cachedView
        else
            members = filterAndSort(frame, members, function(member)
                local state = effectiveVerificationState(member)
                local matchesFilter = filter == "all" or state == filter
                    or (filter == "attention" and iRC:IsAttentionVerificationState(state))
                    or (filter == "offline" and state == "inactive")
                return matchesFilter and memberMatchesIdentitySearch(member, searchQuery)
            end, function(member, key)
                if key == "name" then return member.name or "" end
                if key == "race" then return (member.race or "") .. (member.class or "") end
                if key == "status" then return effectiveVerificationState(member) end
                local guildFoundStatus = memberGuildFoundStatus(member, connection)
                if key == "progress" then
                    if progressionMode == "GUILD_FOUND" then
                        return guildFoundStatus and guildFoundStatus.verified == true and 1 or 0
                    elseif progressionMode == "SELF_FOUND_OR_GUILD_FOUND" then
                        if member.selfFound then return 2 end
                        return guildFoundStatus and guildFoundStatus.verified == true and 1 or 0
                    end
                    if progressionMode == "SELF_FOUND" and (member.level or 0) < 60 then return member.selfFound and 1 or 0 end
                    if usesGuildFound and (member.level or 0) >= 60 then
                        return guildFoundStatus and (guildFoundStatus.verified and 1 or 0) or 0
                    end
                    local state = member.verification and member.verification.state
                    return iRC:IsLiveAddonState(state) and 1 or 0
                end
                if key == "clean" then return guildFoundStatus and (guildFoundStatus.clean and 1 or 0) or -1 end
                return member.level or 0
            end)
            verificationCache.views[viewKey] = members
        end
        local verificationContext = {
            frame = frame, connection = connection, progressionMode = progressionMode,
            progressionRulesActive = progressionRulesActive, usesSelfFound = usesSelfFound,
            usesGuildFound = usesGuildFound, canVerify = canVerify,
            verificationStates = verificationStates,
        }
        for _, member in ipairs(members) do
            count = count + 1
            frame.rowData[count] = {
                verificationMember = member,
                verificationContext = verificationContext,
                frame = frame,
            }
        end
    elseif frame.tab == "Incidents" then
        local incidents = connection and connection.officerIncidents or {}
        local reporters, locations, recent = {}, {}, 0
        for _, incident in ipairs(incidents) do
            reporters[iRC:NormalizeName(incident.reporter)] = true
            locations[incident.instanceName or ""] = true
            if time() - (tonumber(incident.occurredAt) or 0) <= 86400 then recent = recent + 1 end
        end
        local function tableCount(values) local total = 0; for _ in pairs(values) do total = total + 1 end; return total end
        setSummaryCards(frame, {
            { label = iRC:Text("INCIDENT_TOTAL"), value = tostring(#incidents), color = RED },
            { label = iRC:Text("INCIDENT_LAST_24H"), value = tostring(recent), color = ORANGE },
            { label = iRC:Text("INCIDENT_REPORTERS"), value = tostring(tableCount(reporters)), color = ORANGE },
            { label = iRC:Text("INCIDENT_LOCATIONS"), value = tostring(tableCount(locations)), color = ORANGE },
        })
        local filter = setFilters(frame, {
            { id = "all", label = iRC:Text("INCIDENT_FILTER_ALL") },
            { id = "hour", label = iRC:Text("INCIDENT_FILTER_HOUR") },
            { id = "day", label = iRC:Text("INCIDENT_FILTER_DAY") },
        })
        frame.title:SetText(iRC:Text("INCIDENT_TITLE"))
        frame.subtitle:SetText(iRC:Text("INCIDENT_DESC"))
        setHeaders(frame,
            { iRC:Text("INCIDENT_PLAYER"), iRC:Text("INCIDENT_TIME"), iRC:Text("INCIDENT_LOCATION"), iRC:Text("INCIDENT_MEMBERS"), iRC:Text("INCIDENT_STATUS") },
            { "name", "time", "location", "members", "status" }, "time")
        incidents = filterAndSort(frame, incidents, function(incident)
            local age = time() - (tonumber(incident.occurredAt) or 0)
            return filter == "all" or (filter == "hour" and age <= 3600) or (filter == "day" and age <= 86400)
        end, function(incident, key)
            if key == "name" then return incident.reporter or "" end
            if key == "location" then return incident.instanceName or "" end
            if key == "members" then return incident.players or "" end
            if key == "status" then return incident.receivedAt or 0 end
            return incident.occurredAt or 0
        end)
        for _, incident in ipairs(incidents) do
            count = count + 1
            local selectedIncident = incident
            local canNote = iRC.MemberNotes and (iRC.MemberNotes:Can("notesAdd") or iRC.MemberNotes:Can("notesManage"))
            setRow(frame, count, {
                displayMemberName(incident.reporter),
                date("%Y-%m-%d %H:%M", tonumber(incident.occurredAt) or 0),
                incident.instanceName or iRC:Text("GROUP_VIOLATION_UNKNOWN_LOCATION"),
                incident.players or iRC:Text("GROUP_VIOLATION_UNKNOWN_PLAYER"),
                iRC:Text("INCIDENT_UPLOADED"),
            }, RED, canNote and function()
                if iRC.MemberNotes.UI then iRC.MemberNotes.UI:OpenFromIncident(selectedIncident) end
            end or nil, (incident.reason or "") .. (canNote and "\nClick to create a member note from this violation." or ""))
        end
    end
    local _, rowSpacing = listRowMetrics(frame)
    frame.content:SetHeight(math.max(1, count * rowSpacing))
    frame.scroll:SetVerticalScroll(math.min(frame.scroll:GetVerticalScroll(), math.max(0, count * rowSpacing - frame.scroll:GetHeight())))
    if frame.emptyText then frame.emptyText:SetShown(frame.tab == "Verification" and count == 0) end
    self:RenderVisibleRows()
    if iRC.MainUI and iRC.MainUI.UpdateVerificationAttention then iRC.MainUI:UpdateVerificationAttention() end
end

-- Standalone and embedded lifecycle ----------------------------------------

function Dashboard:Open()
    if not iRC:CanOpenPanel() then return false end
    if iRC.MainUI and iRC.MainUI.OpenCategory then
        return iRC.MainUI:OpenCategory("Verification Management")
    end
    local frame = self:Create()
    if iRC.CloseWindowsExcept then iRC:CloseWindowsExcept(frame) end
    iRC:RefreshGuildRoster()
    self:Refresh()
    frame.sidebar:Show()
    frame.main:Show()
    frame:Show()
    self:RequestStalePresenceIfShown()
    return true
end

function Dashboard:ShowEmbedded(parent, overlayParent, tabName)
    local frame = self:Create()
    local sameHost = self.embedded and frame.main:GetParent() == parent
    self.embedded = true
    frame.embedded = true
    if tabName == "Incidents" then
        frame.tab = "Incidents"
    elseif not sameHost or (frame.tab ~= "Verification" and frame.tab ~= "Incidents") then
        frame.tab = "Verification"
    end
    frame.sidebar:Hide()
    frame.main:SetParent(parent)
    frame.main:ClearAllPoints()
    frame.main:SetAllPoints(parent)
    frame.main:SetFrameLevel(parent:GetFrameLevel() + 2)
    for _, tab in ipairs(frame.tabOrder or {}) do tab:SetParent(frame.main) end
    frame.refreshButton:SetParent(frame.main)
    frame.refreshButton:ClearAllPoints()
    frame.refreshButton:SetSize(150, 26)
    frame.refreshButton:SetPoint("TOPRIGHT", frame.main, "TOPRIGHT", -16, -47)
    frame.verificationSuggestions:SetFrameLevel(frame.main:GetFrameLevel() + 30)
    frame.memberMenu:SetParent(overlayParent or parent)
    frame.memberReport:SetParent(overlayParent or parent)
    local overlayLevel = (overlayParent or parent):GetFrameLevel() + 50
    frame.memberMenu:SetFrameLevel(overlayLevel)
    frame.memberReport:SetFrameLevel(overlayLevel + 1)
    frame.memberReport:ClearAllPoints()
    frame.memberReport:SetPoint("CENTER", overlayParent or parent, "CENTER", 0, 0)
    frame.main:Show()
    self:Refresh()
    self:RequestStalePresenceIfShown()
end

function Dashboard:HideEmbedded()
    if not self.frame or not self.embedded then return end
    local frame = self.frame
    self.embedded = nil
    frame.embedded = nil
    for _, tab in ipairs(frame.tabOrder or {}) do tab:SetParent(frame.sidebar) end
    frame.refreshButton:SetParent(frame.sidebar)
    frame.refreshButton:ClearAllPoints()
    frame.refreshButton:SetSize(166, 27)
    frame.refreshButton:SetPoint("BOTTOM", frame.sidebar, "BOTTOM", 0, 16)
    frame.sidebar:Hide()
    frame.main:Hide()
    frame.main:SetParent(frame)
    frame.main:ClearAllPoints()
    frame.main:SetPoint("TOPLEFT", frame.sidebar, "TOPRIGHT", 12, 0)
    frame.main:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -15, 16)
    frame.memberMenu:Hide()
    frame.memberReport:Hide()
end

function Dashboard:Toggle()
    local frame = self.frame
    if frame and frame:IsShown() then
        frame:Hide()
    else
        return self:Open()
    end
end

function Dashboard:InvalidateDataCache()
    self.verificationCache = nil
end

function Dashboard:RefreshIfShown()
    self:InvalidateDataCache()
    self:ScheduleAttentionReminderCheck()
    if self.pendingRefresh then return end
    local main = iRC.MainUI
    local sidebar = main and main.frame and main.frame.tabs and main.frame.tabs["Verification Management"]
    local dashboardVisible = self.frame and (self.frame:IsShown() or self.embedded)
    local sidebarVisible = sidebar and sidebar:IsVisible() and not sidebar.unavailable
        and iRC:HasGuildPermission("verification")
    if not dashboardVisible and not sidebarVisible then return end

    local function refresh()
        self.pendingRefresh = nil
        if self.frame and (self.frame:IsShown() or self.embedded) then
            self:Refresh()
        elseif main and main.UpdateVerificationAttention then
            main:UpdateVerificationAttention()
        end
    end
    if not C_Timer or not C_Timer.After then refresh(); return end
    local ticket = {}
    self.pendingRefresh = ticket
    C_Timer.After(0.2, function()
        if self.pendingRefresh == ticket then refresh() end
    end)
end

function Dashboard:RequestStalePresenceIfShown()
    local frame = self.frame
    if not frame or (not frame:IsShown() and not self.embedded) or frame.tab ~= "Verification"
        or not iRC:IsGuildConnectionActive() then return false end
    local rosterRevision = iRC.GetGuildRosterRevision and iRC:GetGuildRosterRevision() or 0
    iRC:GetGuildRosterRows()
    if iRC.GetGuildRosterRevision and iRC:GetGuildRosterRevision() ~= rosterRevision then
        -- Presence expiry dirties only the affected enriched rows. Rebuild the
        -- visible model when that happens, without restoring the old periodic
        -- full-dashboard redraw.
        self:RefreshIfShown()
    end
    if not iRC:IsAddonResponseRequired() then return false end
    local now = time()
    if now - (self.lastVisiblePresenceRequestAt or 0) < 60 then return false end
    local connection = iRC:GetConnection()
    local selfKey = iRC:NormalizeName(iRC:GetPlayerName())
    for _, member in ipairs(iRC:GetGuildRosterSnapshot()) do
        if member.online and iRC:NormalizeName(member.name) ~= selfKey then
            local profile = connection and connection.members[iRC:NormalizeName(member.name)]
            local lastSeen = profile and tonumber(profile.lastSeen)
            if not lastSeen or lastSeen < (iRC.ConnectionSessionStartedAt or 0)
                or now - lastSeen >= 65 then
                -- One guild request elicits whispered replies only from online
                -- iRC clients. Ask only while this panel needs fresher data.
                if iRC:RequestGuildPresence(false) then
                    self.lastVisiblePresenceRequestAt = now
                    return true
                end
                return false
            end
        end
    end
    return false
end

function iRC:OpenConnectionDashboard()
    Dashboard:Open()
end

if C_Timer and C_Timer.NewTicker then
    C_Timer.NewTicker(20, function()
        Dashboard:RequestStalePresenceIfShown()
    end)
    C_Timer.NewTicker(300, function()
        Dashboard:CheckAttentionReminder(true)
    end)
end
