local _, private = ...
local iRC = private and private.iRC
if not iRC then return end

local L = iRC.L
local Guide = {}
iRC.Guide = Guide

local WIDTH, HEIGHT = 752, 470
local TOPIC_WIDTH, TOPIC_HEIGHT = 172, 28
local ARTICLE_WIDTH = WIDTH - 227
local topicForPage = {
    ["Race Overview"] = "directory",
    ["Guild Overview"] = "rules",
    ["Guild Rules"] = "rules",
    ["Guild Members"] = "members",
    ["Progress"] = "progress",
    ["Guild Log"] = "progress",
    ["Guild-Found Management"] = "economy",
    ["Verification Management"] = "verification",
    ["Member Management"] = "memberTools",
    ["Permission Management"] = "officerTools",
    ["Recruitment Management"] = "officerTools",
    ["Notification Management"] = "officerTools",
    ["Homepage Management"] = "officerTools",
    ["Personal Settings"] = "personal",
}

local function CreateGuideWindow()
    local frame = CreateFrame("Frame", "iRCGuideFrame", UIParent, "BackdropTemplate")
    frame:SetSize(WIDTH, HEIGHT)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("FULLSCREEN_DIALOG")
    frame:SetToplevel(true)
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetScript("OnHide", frame.StopMovingOrSizing)
    frame:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    frame:SetBackdropColor(0.055, 0.045, 0.035, 0.98)
    frame:SetBackdropBorderColor(0.55, 0.41, 0.17, 1)
    frame:Hide()
    table.insert(UISpecialFrames, frame:GetName())

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -4, -4)
    close:SetScript("OnClick", function() frame:Hide() end)

    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 20, -17)
    title:SetText(L.GUIDE_TITLE)

    local rule = frame:CreateTexture(nil, "ARTWORK")
    rule:SetPoint("TOPLEFT", 19, -46)
    rule:SetPoint("TOPRIGHT", -19, -46)
    rule:SetHeight(1)
    rule:SetColorTexture(0.55, 0.41, 0.17, 0.8)

    local heading = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    heading:SetPoint("TOPLEFT", 206, -63)

    local scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 206, -98)
    scroll:SetPoint("BOTTOMRIGHT", -21, 20)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        local position = self:GetVerticalScroll() - delta * 30
        self:SetVerticalScroll(math.max(0, math.min(self:GetVerticalScrollRange(), position)))
    end)
    iRC:StyleScrollFrame(scroll)
    local article = CreateFrame("Frame", nil, scroll)
    article:SetSize(ARTICLE_WIDTH, 1)
    scroll:SetScrollChild(article)

    local buttons, sections = {}, {}
    function frame:ShowTopic(key)
        local button = buttons[key] or buttons.start
        if self.selected then
            self.selected.background:SetColorTexture(0.11, 0.085, 0.06, 1)
            self.selected.label:SetTextColor(0.84, 0.77, 0.65)
        end
        self.selected = button
        button.background:SetColorTexture(0.24, 0.16, 0.06, 1)
        button.label:SetTextColor(1, 0.79, 0.37)
        heading:SetText(button.topic.title)

        local y = 0
        for index, section in ipairs(button.topic.sections) do
            local row = sections[index]
            if not row then
                local label = article:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                local body = article:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                body:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -6)
                body:SetWidth(ARTICLE_WIDTH - 8)
                body:SetJustifyH("LEFT")
                body:SetWordWrap(true)
                row = { label = label, body = body }
                sections[index] = row
            end
            row.label:SetPoint("TOPLEFT", article, "TOPLEFT", 0, -y)
            row.label:SetText(section[1])
            row.body:SetText(section[2])
            row.label:Show()
            row.body:Show()
            y = y + row.label:GetStringHeight() + row.body:GetStringHeight() + 23
        end
        for index = #button.topic.sections + 1, #sections do
            sections[index].label:Hide()
            sections[index].body:Hide()
        end
        article:SetHeight(math.max(1, y - 10))
        scroll:UpdateScrollChildRect()
        scroll:SetVerticalScroll(0)
    end

    for index, topic in ipairs(L.GUIDE_TOPICS) do
        local button = CreateFrame("Button", nil, frame)
        button:SetPoint("TOPLEFT", 19, -60 - (index - 1) * (TOPIC_HEIGHT + 5))
        button:SetSize(TOPIC_WIDTH, TOPIC_HEIGHT)
        button:EnableMouse(true)
        button.background = button:CreateTexture(nil, "BACKGROUND")
        button.background:SetAllPoints()
        button.background:SetColorTexture(0.11, 0.085, 0.06, 1)
        button.label = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        button.label:SetPoint("LEFT", 9, 0)
        button.label:SetText(topic.title)
        button.label:SetTextColor(0.84, 0.77, 0.65)
        button:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        button.topic = topic
        button:SetScript("OnClick", function(self) frame:ShowTopic(self.topic.key) end)
        buttons[topic.key] = button
    end
    return frame
end

function Guide:Open(page)
    if not iRC:CanOpenPanel() then return false end
    if not self.frame then self.frame = CreateGuideWindow() end
    local frame = self.frame
    local main = iRC.MainUI and iRC.MainUI.frame
    if not main or not main:IsShown() then iRC:CloseWindowsExcept(frame) end
    iRC:CloseOtherAddonMenus()
    frame:SetScale(math.min(1, (UIParent:GetWidth() - 24) / WIDTH, (UIParent:GetHeight() - 24) / HEIGHT))
    frame:Show()
    frame:ShowTopic(topicForPage[page] or "start")
    frame:Raise()
    return true
end
