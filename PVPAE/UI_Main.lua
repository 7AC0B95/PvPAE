local addonName, ns = ...

local Theme = ns.Theme
local UI = {}
ns.UI = UI

local MAIN_W = 920
local MAIN_H = 560
local MAIN_PAD = 14
local MAIN_INNER_W = MAIN_W - (MAIN_PAD * 2) -- 892
local MAIN_SCROLL_W = MAIN_INNER_W - 10      -- 882
local MAIN_INNER_H = MAIN_H - 84 - MAIN_PAD  -- 462

local mainFrame
local modalFrame
local guildModalFrame
local minimapBtn
local currentTab = 1
local currentTargetsSubView = "PLAYERS"
local currentFilter = "ALL"
local searchQuery = ""
local currentHistorySubView = "STATS"
local currentHistoryScope = "all"
local currentFeedFilter = "ALL"
local expandedSightingGroups = {}
local RefreshHistoryTab

local function SyncScrollContentWidth(scrollContainer)
    if not scrollContainer or not scrollContainer.ScrollFrame or not scrollContainer.Content then
        return MAIN_SCROLL_W
    end
    local w = scrollContainer.ScrollFrame:GetWidth()
    local targetW = (w and w > 100) and math.floor(w + 0.5) or MAIN_SCROLL_W
    if math.abs((scrollContainer.Content:GetWidth() or 0) - targetW) > 0.5 then
        scrollContainer.Content:SetWidth(targetW)
    end
    return targetW
end

local function SaveMainWindowPos()
    if not mainFrame or not ns.DB then return end
    local point, _, relativePoint, x, y = mainFrame:GetPoint(1)
    if point and relativePoint and type(x) == "number" and type(y) == "number" then
        ns.DB.SetSetting("mainWindowPos", {
            point = point,
            relativePoint = relativePoint,
            x = math.floor(x * 10 + 0.5) / 10,
            y = math.floor(y * 10 + 0.5) / 10,
        })
    end
end

local function ApplyMainWindowScale(newScale)
    if not mainFrame then return end
    local clamped
    if ns.DB and ns.DB.ClampMainWindowScale then
        clamped = ns.DB.ClampMainWindowScale(newScale)
    else
        clamped = tonumber(newScale) or 1.0
        clamped = math.floor(clamped * 100 + 0.5) / 100
        if clamped < 0.70 then clamped = 0.70 elseif clamped > 1.30 then clamped = 1.30 end
    end
    local oldScale = mainFrame:GetScale() or 1
    if math.abs(oldScale - clamped) < 0.001 then
        return
    end
    local cx, cy = mainFrame:GetCenter()
    mainFrame:SetScale(clamped)
    if cx and cy and oldScale > 0 then
        local ratio = oldScale / clamped
        mainFrame:ClearAllPoints()
        mainFrame:SetPoint("CENTER", UIParent, "BOTTOMLEFT", cx * ratio, cy * ratio)
    end
end

local function CommitMainWindowScale(newScale)
    local clamped
    if ns.DB and ns.DB.ClampMainWindowScale then
        clamped = ns.DB.ClampMainWindowScale(newScale)
    else
        clamped = tonumber(newScale) or 1.0
        clamped = math.floor(clamped * 100 + 0.5) / 100
        if clamped < 0.70 then clamped = 0.70 elseif clamped > 1.30 then clamped = 1.30 end
    end
    ApplyMainWindowScale(clamped)
    if ns.DB then
        ns.DB.SetSetting("mainWindowScale", clamped)
    end
    SaveMainWindowPos()
end

local tabButtons = {}
local tabPanels = {}
local syncDot, syncLabel
local soundMenuFrame

-- Helper to clear pooled children and fontstring regions
local function ClearRows(content)
    for _, child in ipairs({ content:GetChildren() }) do
        child:Hide()
        child:SetParent(nil)
    end
    for _, region in ipairs({ content:GetRegions() }) do
        region:Hide()
        if region.SetText then
            region:SetText("")
        end
    end
end

-- Format Sync State for Tooltips
local function FormatSyncStateLabel(state)
    if state == "ONLINE" then return "Online"
    elseif state == "ONLINE_WAIT" then return "Online (Pending Sync)"
    elseif state == "IDLE" then return "Idle"
    elseif state == "OFFLINE" then return "Offline"
    elseif state == "UNCONFIGURED" then return "Unconfigured"
    else return tostring(state or "Unknown")
    end
end

-- Update Live Partner Sync Pill
local function RefreshSyncPill()
    if not syncDot or not syncLabel or not ns.Sync then return end
    local state, partner, ts = ns.Sync.GetStatus()
    if state == "UNCONFIGURED" then
        syncDot:SetColorTexture(0.45, 0.48, 0.54, 1)
        syncLabel:SetText("Partner: Not Set")
    elseif state == "ONLINE" then
        syncDot:SetColorTexture(Theme.Colors.Emerald[1], Theme.Colors.Emerald[2], Theme.Colors.Emerald[3], 1)
        syncLabel:SetText(string.format("%s (%s)", partner, ns.FormatRelativeTime(ts)))
    elseif state == "IDLE" then
        syncDot:SetColorTexture(Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], 1)
        syncLabel:SetText(string.format("%s (%s)", partner, ns.FormatRelativeTime(ts)))
    elseif state == "ONLINE_WAIT" then
        syncDot:SetColorTexture(Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], 1)
        syncLabel:SetText(string.format("%s (Online)", partner))
    else
        syncDot:SetColorTexture(0.45, 0.48, 0.54, 1)
        local rel = (ts and ts > 0) and ns.FormatRelativeTime(ts) or "Offline"
        syncLabel:SetText(string.format("%s (%s)", partner, rel))
    end
end

-- Quick-Add / Edit Modal
local function EnsureModal()
    if modalFrame then return modalFrame end

    modalFrame = Theme.CreatePanel(UIParent, 360, 276, Theme.Colors.ObsidianDark, Theme.Colors.Gold)
    modalFrame:SetPoint("CENTER")
    modalFrame:SetFrameStrata("DIALOG")
    modalFrame:SetClampedToScreen(true)
    modalFrame:EnableMouse(true)
    modalFrame:SetMovable(true)
    modalFrame:RegisterForDrag("LeftButton")
    modalFrame:SetScript("OnDragStart", modalFrame.StartMoving)
    modalFrame:SetScript("OnDragStop", modalFrame.StopMovingOrSizing)
    modalFrame:Hide()

    local title = modalFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -14)
    title:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    title:SetText("Add KOS Target")
    modalFrame.Title = title

    local nameLbl = modalFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    nameLbl:SetPoint("TOPLEFT", 16, -46)
    nameLbl:SetText("Character Name (First Last):")
    local nameBox = Theme.CreateEditBox(modalFrame, 328, 24, "e.g. Jaina Proudmoore")
    nameBox:SetPoint("TOPLEFT", 16, -62)
    modalFrame.NameBox = nameBox

    local guildLbl = modalFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    guildLbl:SetPoint("TOPLEFT", 16, -94)
    guildLbl:SetText("Guild (optional):")
    local guildBox = Theme.CreateEditBox(modalFrame, 328, 24, "Guild name")
    guildBox:SetPoint("TOPLEFT", 16, -110)
    modalFrame.GuildBox = guildBox

    local tierLbl = modalFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    tierLbl:SetPoint("TOPLEFT", 16, -142)
    tierLbl:SetText("Threat Tier:")

    local tierPills = {}
    modalFrame.selectedTier = 2
    local function SelectTier(t)
        modalFrame.selectedTier = t
        for idx, p in ipairs(tierPills) do
            local active = (idx == t)
            local cfg = Theme.TIER_GRADIENTS[idx] or Theme.TIER_GRADIENTS[2]
            p.isActive = active
            if active then
                p:SetBackdropBorderColor(cfg.border[1], cfg.border[2], cfg.border[3], 1)
                p.Text:SetTextColor(1, 1, 1, 1)
                if p.GradTex then
                    if p.GradTex.SetGradient and CreateColor then
                        p.GradTex:SetGradient("HORIZONTAL",
                            CreateColor(cfg.c1[1], cfg.c1[2], cfg.c1[3], 0.65),
                            CreateColor(cfg.c2[1], cfg.c2[2], cfg.c2[3], 0.25))
                    else
                        p.GradTex:SetColorTexture(cfg.c1[1], cfg.c1[2], cfg.c1[3], 0.45)
                    end
                    p.GradTex:Show()
                end
            else
                p:SetBackdropBorderColor(Theme.Colors.SlateBorder[1], Theme.Colors.SlateBorder[2], Theme.Colors.SlateBorder[3], 1)
                p.Text:SetTextColor(cfg.border[1] * 0.8, cfg.border[2] * 0.8, cfg.border[3] * 0.8, 0.85)
                if p.GradTex then
                    p.GradTex:Hide()
                end
            end
        end
    end
    for t = 1, 3 do
        local p = Theme.CreatePill(modalFrame, Theme.TIER_INFO[t].label, function() SelectTier(t) end)
        p:SetPoint("TOPLEFT", 16 + (t - 1) * 110, -158)
        p:SetWidth(104)
        local grad = p:CreateTexture(nil, "BACKGROUND")
        grad:SetPoint("TOPLEFT", 1, -1)
        grad:SetPoint("BOTTOMRIGHT", -1, 1)
        grad:SetTexture("Interface\\Buttons\\WHITE8X8")
        grad:Hide()
        p.GradTex = grad
        tierPills[t] = p
    end
    modalFrame.SelectTier = SelectTier

    local reasonLbl = modalFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    reasonLbl:SetPoint("TOPLEFT", 16, -190)
    reasonLbl:SetText("Reason:")
    local reasonBox = Theme.CreateEditBox(modalFrame, 328, 24, "Corpse camping, ambush, etc.")
    reasonBox:SetPoint("TOPLEFT", 16, -206)
    modalFrame.ReasonBox = reasonBox

    local saveBtn = Theme.CreateButton(modalFrame, "Save Target", 110, 26, "gold")
    saveBtn:SetPoint("BOTTOMRIGHT", -16, 14)
    saveBtn:SetScript("OnClick", function()
        local name = nameBox:GetText():match("^%s*(.-)%s*$")
        if not name or name == "" then
            ns.Print("Please enter a character name.")
            return
        end

        ns.DB.UpsertTarget({
            guid = modalFrame.editGuid,
            name = name,
            class = modalFrame.editClass or "WARRIOR",
            guild = guildBox:GetText():match("^%s*(.-)%s*$") or "",
            tier = modalFrame.selectedTier or 2,
            reason = reasonBox:GetText():match("^%s*(.-)%s*$") or "Kill on Sight",
        }, false)

        modalFrame:Hide()
        ns.Print("Saved KOS target: " .. name)
    end)

    local cancelBtn = Theme.CreateButton(modalFrame, "Cancel", 90, 26, "default")
    cancelBtn:SetPoint("RIGHT", saveBtn, "LEFT", -8, 0)
    cancelBtn:SetScript("OnClick", function() modalFrame:Hide() end)

    return modalFrame
end

function UI.OpenQuickAddModal(prefill)
    local m = EnsureModal()
    m.editGuid = nil
    m.editClass = "WARRIOR"
    m.Title:SetText("Add KOS Target")

    local data = prefill
    if type(data) ~= "table" then
        local reasonText = type(prefill) == "string" and prefill or ""
        local tInfo = ns.GetSafeUnitInfo("target")
        if tInfo and tInfo.isPlayer then
            data = {
                guid = tInfo.guid,
                name = tInfo.name,
                class = tInfo.class,
                guild = tInfo.guild,
                reason = reasonText,
                tier = 2,
            }
        else
            data = { reason = reasonText, tier = 2 }
        end
    else
        m.Title:SetText(data.isEdit and "Edit KOS Target" or "Add KOS Target")
    end

    m.editGuid = data.guid
    m.editClass = data.class or "WARRIOR"
    m.NameBox:SetText(data.name or "")
    m.GuildBox:SetText(data.guild or "")
    m.ReasonBox:SetText(data.reason or "")
    m.SelectTier(data.tier or 2)
    m:Show()
end

-- Quick-Add / Edit Guild Modal
local function EnsureGuildModal()
    if guildModalFrame then return guildModalFrame end

    guildModalFrame = Theme.CreatePanel(UIParent, 360, 238, Theme.Colors.ObsidianDark, Theme.Colors.Gold)
    guildModalFrame:SetPoint("CENTER")
    guildModalFrame:SetFrameStrata("DIALOG")
    guildModalFrame:SetClampedToScreen(true)
    guildModalFrame:EnableMouse(true)
    guildModalFrame:SetMovable(true)
    guildModalFrame:RegisterForDrag("LeftButton")
    guildModalFrame:SetScript("OnDragStart", guildModalFrame.StartMoving)
    guildModalFrame:SetScript("OnDragStop", guildModalFrame.StopMovingOrSizing)
    guildModalFrame:Hide()

    local title = guildModalFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -14)
    title:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    title:SetText("Add KOS Guild")
    guildModalFrame.Title = title

    local nameLbl = guildModalFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    nameLbl:SetPoint("TOPLEFT", 16, -46)
    nameLbl:SetText("Guild Name:")

    local useTargetGuildBtn = Theme.CreateButton(guildModalFrame, "Use Target's Guild", 118, 18, "default")
    useTargetGuildBtn:SetPoint("TOPRIGHT", -16, -42)
    useTargetGuildBtn:Hide()
    guildModalFrame.UseTargetGuildBtn = useTargetGuildBtn

    local nameBox = Theme.CreateEditBox(guildModalFrame, 328, 24, "e.g. Crimson Syndicate")
    nameBox:SetPoint("TOPLEFT", 16, -62)
    guildModalFrame.NameBox = nameBox

    useTargetGuildBtn:SetScript("OnClick", function()
        local tInfo = ns.GetSafeUnitInfo("target")
        if tInfo and tInfo.isPlayer and tInfo.guild and tInfo.guild ~= "" then
            nameBox:SetText(tInfo.guild)
        else
            ns.Print("Current target has no guild.")
        end
    end)

    local tierLbl = guildModalFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    tierLbl:SetPoint("TOPLEFT", 16, -94)
    tierLbl:SetText("Threat Tier:")

    local tierPills = {}
    guildModalFrame.selectedTier = 2
    local function SelectTier(t)
        guildModalFrame.selectedTier = t
        for idx, p in ipairs(tierPills) do
            local active = (idx == t)
            local cfg = Theme.TIER_GRADIENTS[idx] or Theme.TIER_GRADIENTS[2]
            p.isActive = active
            if active then
                p:SetBackdropBorderColor(cfg.border[1], cfg.border[2], cfg.border[3], 1)
                p.Text:SetTextColor(1, 1, 1, 1)
                if p.GradTex then
                    if p.GradTex.SetGradient and CreateColor then
                        p.GradTex:SetGradient("HORIZONTAL",
                            CreateColor(cfg.c1[1], cfg.c1[2], cfg.c1[3], 0.65),
                            CreateColor(cfg.c2[1], cfg.c2[2], cfg.c2[3], 0.25))
                    else
                        p.GradTex:SetColorTexture(cfg.c1[1], cfg.c1[2], cfg.c1[3], 0.45)
                    end
                    p.GradTex:Show()
                end
            else
                p:SetBackdropBorderColor(Theme.Colors.SlateBorder[1], Theme.Colors.SlateBorder[2], Theme.Colors.SlateBorder[3], 1)
                p.Text:SetTextColor(cfg.border[1] * 0.8, cfg.border[2] * 0.8, cfg.border[3] * 0.8, 0.85)
                if p.GradTex then
                    p.GradTex:Hide()
                end
            end
        end
    end
    for t = 1, 3 do
        local p = Theme.CreatePill(guildModalFrame, Theme.TIER_INFO[t].label, function() SelectTier(t) end)
        p:SetPoint("TOPLEFT", 16 + (t - 1) * 110, -110)
        p:SetWidth(104)
        local grad = p:CreateTexture(nil, "BACKGROUND")
        grad:SetPoint("TOPLEFT", 1, -1)
        grad:SetPoint("BOTTOMRIGHT", -1, 1)
        grad:SetTexture("Interface\\Buttons\\WHITE8X8")
        grad:Hide()
        p.GradTex = grad
        tierPills[t] = p
    end
    guildModalFrame.SelectTier = SelectTier

    local reasonLbl = guildModalFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    reasonLbl:SetPoint("TOPLEFT", 16, -142)
    reasonLbl:SetText("Reason:")
    local reasonBox = Theme.CreateEditBox(guildModalFrame, 328, 24, "Guild ganking, raid griefing, etc.")
    reasonBox:SetPoint("TOPLEFT", 16, -158)
    guildModalFrame.ReasonBox = reasonBox

    local saveBtn = Theme.CreateButton(guildModalFrame, "Save Guild", 110, 26, "gold")
    saveBtn:SetPoint("BOTTOMRIGHT", -16, 14)
    saveBtn:SetScript("OnClick", function()
        local name = nameBox:GetText():match("^%s*(.-)%s*$")
        if not name or name == "" then
            ns.Print("Please enter a guild name.")
            return
        end

        local newNorm = ns.NormalizeName(name)
        if guildModalFrame.editNormName and newNorm and guildModalFrame.editNormName ~= newNorm then
            ns.DB.DeleteGuild(guildModalFrame.editNormName, false)
        end

        local reason = reasonBox:GetText():match("^%s*(.-)%s*$") or ""
        if reason == "" then
            reason = "KOS Guild"
        end
        ns.DB.AddOrUpdateGuild(name, guildModalFrame.selectedTier or 2, reason, nil, false)
        guildModalFrame:Hide()
        ns.Print("Saved KOS guild: <" .. name .. ">")
    end)

    local cancelBtn = Theme.CreateButton(guildModalFrame, "Cancel", 90, 26, "default")
    cancelBtn:SetPoint("RIGHT", saveBtn, "LEFT", -8, 0)
    cancelBtn:SetScript("OnClick", function() guildModalFrame:Hide() end)

    return guildModalFrame
end

function UI.OpenGuildModal(prefill)
    local m = EnsureGuildModal()
    m.editNormName = nil
    m.Title:SetText("Add KOS Guild")

    local data = prefill
    if type(data) == "string" then
        data = { name = data, tier = 2, reason = "" }
    elseif type(data) ~= "table" then
        data = { name = "", tier = 2, reason = "" }
    end

    if data.name and data.name ~= "" and not data.isEdit and ns.DB and ns.DB.GetGuild then
        local existing = ns.DB.GetGuild(data.name, false)
        if existing then
            m.editNormName = existing.normName
            m.Title:SetText("Edit KOS Guild")
            if data.tier == nil then data.tier = existing.tier end
            if data.reason == nil or data.reason == "" then data.reason = existing.reason end
        end
    elseif data.isEdit then
        m.editNormName = data.normName or (data.name and ns.NormalizeName(data.name))
        m.Title:SetText("Edit KOS Guild")
    end

    local tInfo = ns.GetSafeUnitInfo("target")
    local hasTargetGuild = (tInfo ~= nil and tInfo.isPlayer and tInfo.guild ~= nil and tInfo.guild ~= "")
    m.UseTargetGuildBtn:SetShown(hasTargetGuild)

    m.NameBox:SetText(data.name or "")
    m.ReasonBox:SetText(data.reason or "")
    m.SelectTier(data.tier or 2)
    m:Show()
end

-- Tab 1: KOS Targets (Players & Guilds Sub-Views)
local function UpdateGuildsSubTabLabel()
    local panel = tabPanels[1]
    if not panel or not panel.GuildsViewPill or not ns.DB then return end
    local manualCount = ns.DB.GetActiveGuildCount()
    local autoCount = #ns.DB.GetAutoFlaggedGuilds()
    local total = manualCount + autoCount
    panel.GuildsViewPill.Text:SetText(string.format("Guilds (%d)", total))
    panel.GuildsViewPill:SetWidth(math.max(84, math.ceil(panel.GuildsViewPill.Text:GetStringWidth() or 66) + 18))
end

local function RefreshGuildsSubView(content)
    local yOffset = 0

    -- Section 1: Manual KOS Guilds
    local manHdr = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    manHdr:SetPoint("TOPLEFT", 4, -yOffset)
    manHdr:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    manHdr:SetText("Manual KOS Guilds")
    yOffset = yOffset + 22

    local guilds = ns.DB.GetAllGuilds(false)
    if #guilds == 0 then
        local empty = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        empty:SetPoint("TOPLEFT", 8, -yOffset)
        empty:SetText("No manual KOS guilds added. Click '+ Add Guild' or use /pvpae addguild [Guild Name].")
        yOffset = yOffset + 28
    else
        local rowH = 60
        for _, rec in ipairs(guilds) do
            local row = Theme.CreatePanel(content, 100, rowH - 4, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
            row:SetPoint("TOPLEFT", 0, -yOffset)
            row:SetPoint("TOPRIGHT", 0, -yOffset)

            local icon = row:CreateTexture(nil, "ARTWORK")
            icon:SetSize(28, 28)
            icon:SetPoint("LEFT", 10, 0)
            icon:SetTexture("Interface\\Icons\\INV_Shirt_GuildTabard_01")
            icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

            local tierPill = Theme.CreateTierPill(row, rec.tier or 2)
            tierPill:SetPoint("TOPRIGHT", row, "TOPRIGHT", -250, -7)

            local nameFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            nameFs:SetPoint("TOPLEFT", row, "TOPLEFT", 46, -8)
            nameFs:SetPoint("RIGHT", tierPill, "LEFT", -10, 0)
            nameFs:SetJustifyH("LEFT")
            nameFs:SetWordWrap(false)
            if nameFs.SetMaxLines then nameFs:SetMaxLines(1) end
            nameFs:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
            nameFs:SetText("<" .. (rec.name or rec.normName) .. ">")

            local reasonFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            reasonFs:SetPoint("TOPLEFT", row, "TOPLEFT", 46, -29)
            reasonFs:SetPoint("RIGHT", row, "RIGHT", -250, 0)
            reasonFs:SetJustifyH("LEFT")
            reasonFs:SetWordWrap(false)
            if reasonFs.SetMaxLines then reasonFs:SetMaxLines(1) end
            reasonFs:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
            reasonFs:SetText((rec.reason and rec.reason ~= "") and rec.reason or "KOS Guild")

            local delBtn = Theme.CreateButton(row, "Del", 46, 22, "crimson")
            delBtn:SetPoint("RIGHT", -10, 0)
            delBtn.pendingConfirm = false
            delBtn:SetScript("OnClick", function(self)
                if not self.pendingConfirm then
                    self.pendingConfirm = true
                    self.Text:SetText("Sure?")
                    if self.confirmTimer then self.confirmTimer:Cancel() end
                    self.confirmTimer = C_Timer.NewTimer(3, function()
                        self.pendingConfirm = false
                        if self.Text then
                            self.Text:SetText("Del")
                        end
                    end)
                else
                    if self.confirmTimer then self.confirmTimer:Cancel() end
                    self.pendingConfirm = false
                    ns.DB.DeleteGuild(rec.normName, false)
                end
            end)

            local editBtn = Theme.CreateButton(row, "Edit", 48, 22, "default")
            editBtn:SetPoint("RIGHT", delBtn, "LEFT", -6, 0)
            editBtn:SetScript("OnClick", function()
                UI.OpenGuildModal({
                    isEdit = true,
                    name = rec.name,
                    normName = rec.normName,
                    tier = rec.tier,
                    reason = rec.reason,
                })
            end)

            local memberCount = ns.DB.GetGuildKOSMemberCount(rec.normName)
            local countFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            countFs:SetPoint("RIGHT", editBtn, "LEFT", -16, 0)
            countFs:SetJustifyH("RIGHT")
            if memberCount > 0 then
                countFs:SetTextColor(Theme.Colors.TextPrimary[1], Theme.Colors.TextPrimary[2], Theme.Colors.TextPrimary[3], 1)
            else
                countFs:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
            end
            countFs:SetText(string.format("%d KOS %s", memberCount, memberCount == 1 and "Member" or "Members"))

            row:EnableMouse(true)
            row:SetScript("OnEnter", function(self)
                local ti = Theme.TIER_INFO[rec.tier or 2] or Theme.TIER_INFO[2]
                GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
                GameTooltip:AddLine("<" .. (rec.name or rec.normName) .. ">", Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3])
                GameTooltip:AddDoubleLine("Threat Tier:", ti.label, 0.7, 0.7, 0.7, ti.color[1], ti.color[2], ti.color[3])
                GameTooltip:AddDoubleLine("Reason:", (rec.reason and rec.reason ~= "") and rec.reason or "KOS Guild", 0.7, 0.7, 0.7, 1, 1, 1)
                GameTooltip:AddDoubleLine("Added By:", rec.addedBy or "Self", 0.7, 0.7, 0.7, 0.85, 0.85, 0.85)
                GameTooltip:AddDoubleLine("Tracked KOS Members:", tostring(memberCount), 0.7, 0.7, 0.7, 1, 0.82, 0.3)
                GameTooltip:Show()
            end)
            row:SetScript("OnLeave", function() GameTooltip:Hide() end)

            yOffset = yOffset + rowH
        end
    end

    -- Section 2: Guilt by Association (Auto-Flagged)
    yOffset = yOffset + 12
    local threshold = tonumber(ns.DB.GetSetting("autoGuildThreshold"))
    if threshold == nil then threshold = 3 end

    local autoHdr = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    autoHdr:SetPoint("TOPLEFT", 4, -yOffset)
    autoHdr:SetTextColor(Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], 1)
    if threshold > 0 then
        autoHdr:SetText(string.format("Guilt by Association (Auto-Flagged — %d+ KOS Members)", threshold))
    else
        autoHdr:SetText("Guilt by Association (Auto-Flagged — Disabled)")
    end
    yOffset = yOffset + 22

    local autoGuilds = ns.DB.GetAutoFlaggedGuilds()
    if threshold <= 0 then
        local offTxt = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        offTxt:SetPoint("TOPLEFT", 8, -yOffset)
        offTxt:SetText("Auto-flagging is turned off. Enable it in Sync & Settings.")
        yOffset = yOffset + 26
    elseif #autoGuilds == 0 then
        local noneTxt = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        noneTxt:SetPoint("TOPLEFT", 8, -yOffset)
        noneTxt:SetText(string.format("No guilds currently have %d or more individual KOS members.", threshold))
        yOffset = yOffset + 26
    else
        local rowH = 48
        for _, entry in ipairs(autoGuilds) do
            local row = Theme.CreatePanel(content, 100, rowH - 4, Theme.Colors.ObsidianRow, Theme.Colors.Amber)
            row:SetPoint("TOPLEFT", 0, -yOffset)
            row:SetPoint("TOPRIGHT", 0, -yOffset)

            local nameFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            nameFs:SetPoint("LEFT", 12, 0)
            nameFs:SetPoint("RIGHT", row, "RIGHT", -260, 0)
            nameFs:SetJustifyH("LEFT")
            nameFs:SetWordWrap(false)
            if nameFs.SetMaxLines then nameFs:SetMaxLines(1) end
            nameFs:SetTextColor(Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], 1)
            nameFs:SetText("<" .. entry.name .. ">")

            local promoteBtn = Theme.CreateButton(row, "Promote to KOS", 114, 22, "gold")
            promoteBtn:SetPoint("RIGHT", -10, 0)
            promoteBtn:SetScript("OnClick", function()
                UI.OpenGuildModal({
                    name = entry.name,
                    tier = 2,
                    reason = string.format("Guilt by Association (%d KOS members)", entry.kosMemberCount),
                })
            end)

            local cntFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            cntFs:SetPoint("RIGHT", promoteBtn, "LEFT", -16, 0)
            cntFs:SetJustifyH("RIGHT")
            cntFs:SetText(string.format("%d KOS Members", entry.kosMemberCount))

            yOffset = yOffset + rowH
        end
    end

    return yOffset
end

local function RefreshTargetsTab(resetScroll)
    local panel = tabPanels[1]
    if not panel or not panel.Scroll then return end

    UpdateGuildsSubTabLabel()
    local isPlayers = (currentTargetsSubView == "PLAYERS")
    if panel.PlayersViewPill then panel.PlayersViewPill:SetActive(isPlayers) end
    if panel.GuildsViewPill then panel.GuildsViewPill:SetActive(not isPlayers) end
    if panel.PlayerControls then panel.PlayerControls:SetShown(isPlayers) end
    if panel.AddGuildBtn then panel.AddGuildBtn:SetShown(not isPlayers) end

    panel.Scroll:ClearAllPoints()
    panel.Scroll:SetPoint("TOPLEFT", 0, isPlayers and -60 or -30)
    panel.Scroll:SetPoint("BOTTOMRIGHT", 0, 0)

    local content = panel.Scroll.Content
    ClearRows(content)
    SyncScrollContentWidth(panel.Scroll)

    if not isPlayers then
        local yOffset = RefreshGuildsSubView(content)
        content:SetHeight(math.max(1, yOffset))
        if resetScroll and panel.Scroll.ScrollToTop then
            panel.Scroll.ScrollToTop()
        else
            panel.Scroll.UpdateScroll()
        end
        return
    end

    local targets = ns.DB.GetAllTargets(false)
    local recentGuids = {}
    local now = ns.Now()
    for _, s in ipairs(ns.DB.GetSightings(true)) do
        if (now - (s.timestamp or 0)) <= 1800 and s.guid then
            recentGuids[s.guid] = true
        end
    end

    local q = ns.NormalizeName(searchQuery)
    local filtered = {}
    for _, rec in ipairs(targets) do
        local passFilter = true
        if currentFilter == "RECENT" then
            passFilter = recentGuids[rec.guid] == true
        elseif currentFilter == "NEMESIS" then
            passFilter = (rec.tier == 3)
        end

        local passSearch = true
        if q and q ~= "" then
            local nMatch = rec.normName and string.find(rec.normName, q, 1, true)
            local gMatch = rec.guild and string.find(string.lower(rec.guild), q, 1, true)
            local rMatch = rec.reason and string.find(string.lower(rec.reason), q, 1, true)
            passSearch = (nMatch ~= nil) or (gMatch ~= nil) or (rMatch ~= nil)
        end

        if passFilter and passSearch then
            table.insert(filtered, rec)
        end
    end

    local yOffset = 0
    local rowH = 64
    for _, rec in ipairs(filtered) do
        local row = Theme.CreatePanel(content, 100, rowH - 4, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
        row:SetPoint("TOPLEFT", 0, -yOffset)
        row:SetPoint("TOPRIGHT", 0, -yOffset)

        local icon = row:CreateTexture(nil, "ARTWORK")
        icon:SetSize(32, 32)
        icon:SetPoint("LEFT", 10, 0)
        Theme.SetClassIcon(icon, rec.class)

        local tierPill = Theme.CreateTierPill(row, rec.tier or 2)
        tierPill:SetPoint("TOPRIGHT", row, "TOPRIGHT", -310, -6)

        local r, g, b = Theme.GetClassColor(rec.class)
        local nameFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        nameFs:SetPoint("TOPLEFT", row, "TOPLEFT", 50, -7)
        nameFs:SetPoint("RIGHT", tierPill, "LEFT", -12, 0)
        nameFs:SetJustifyH("LEFT")
        nameFs:SetWordWrap(false)
        if nameFs.SetMaxLines then nameFs:SetMaxLines(1) end
        nameFs:SetTextColor(r, g, b, 1)
        nameFs:SetText(rec.name)

        local hasGuild = (rec.guild and rec.guild ~= "")
        if hasGuild then
            local guildFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            guildFs:SetPoint("TOPLEFT", row, "TOPLEFT", 50, -26)
            guildFs:SetPoint("RIGHT", row, "RIGHT", -310, 0)
            guildFs:SetJustifyH("LEFT")
            guildFs:SetWordWrap(false)
            if guildFs.SetMaxLines then guildFs:SetMaxLines(1) end
            guildFs:SetTextColor(0.55, 0.59, 0.65, 1)
            guildFs:SetText("<" .. rec.guild .. ">")
        end

        local reasonFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        reasonFs:SetPoint("TOPLEFT", row, "TOPLEFT", 50, hasGuild and -42 or -28)
        reasonFs:SetPoint("RIGHT", row, "RIGHT", -310, 0)
        reasonFs:SetJustifyH("LEFT")
        reasonFs:SetWordWrap(false)
        if reasonFs.SetMaxLines then reasonFs:SetMaxLines(1) end
        reasonFs:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
        reasonFs:SetText(rec.reason or "Kill on Sight")

        local kSelf = (rec.kills and rec.kills.self) or 0
        local dSelf = (rec.deaths and rec.deaths.self) or 0
        local kPart = (rec.kills and rec.kills.partner) or 0
        local dPart = (rec.deaths and rec.deaths.partner) or 0
        local assocCount = ns.DB.GetAssociateCount(rec)

        local delBtn = Theme.CreateButton(row, "Del", 46, 22, "crimson")
        delBtn:SetPoint("RIGHT", -10, 0)
        delBtn.pendingConfirm = false
        delBtn:SetScript("OnClick", function(self)
            if not self.pendingConfirm then
                self.pendingConfirm = true
                self.Text:SetText("Sure?")
                if self.confirmTimer then self.confirmTimer:Cancel() end
                self.confirmTimer = C_Timer.NewTimer(3, function()
                    self.pendingConfirm = false
                    if self.Text then
                        self.Text:SetText("Del")
                    end
                end)
            else
                if self.confirmTimer then self.confirmTimer:Cancel() end
                self.pendingConfirm = false
                ns.DB.DeleteTarget(rec.guid, rec.normName, false)
            end
        end)

        local editBtn = Theme.CreateButton(row, "Edit", 48, 22, "default")
        editBtn:SetPoint("RIGHT", delBtn, "LEFT", -6, 0)
        editBtn:SetScript("OnClick", function()
            local copy = {
                isEdit = true,
                guid = rec.guid,
                name = rec.name,
                class = rec.class,
                guild = rec.guild,
                tier = rec.tier,
                reason = rec.reason,
            }
            UI.OpenQuickAddModal(copy)
        end)

        local statsFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        statsFs:SetPoint("RIGHT", editBtn, "LEFT", -16, 8)
        statsFs:SetJustifyH("RIGHT")
        statsFs:SetTextColor(Theme.Colors.TextPrimary[1], Theme.Colors.TextPrimary[2], Theme.Colors.TextPrimary[3], 1)
        statsFs:SetText(string.format("You: %d-%d | Partner: %d-%d", kSelf, dSelf, kPart, dPart))

        local assocFs = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        assocFs:SetPoint("RIGHT", editBtn, "LEFT", -16, -8)
        assocFs:SetText(string.format("Associates: %d", assocCount))

        row:EnableMouse(true)
        row:SetScript("OnEnter", function(self)
            local ti = Theme.TIER_INFO[rec.tier or 2] or Theme.TIER_INFO[2]
            GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
            GameTooltip:AddLine(rec.name, r, g, b)
            if hasGuild then
                GameTooltip:AddLine("<" .. rec.guild .. ">", 0.55, 0.59, 0.65)
            end
            GameTooltip:AddDoubleLine("Threat Tier:", ti.label, 0.7, 0.7, 0.7, ti.color[1], ti.color[2], ti.color[3])
            GameTooltip:AddDoubleLine("Reason:", rec.reason or "Kill on Sight", 0.7, 0.7, 0.7, 1, 1, 1)
            GameTooltip:AddDoubleLine("Added By:", rec.addedBy or "Self", 0.7, 0.7, 0.7, 0.85, 0.85, 0.85)
            GameTooltip:AddDoubleLine("Combined K/D:", string.format("You %d-%d | Partner %d-%d", kSelf, dSelf, kPart, dPart), 0.7, 0.7, 0.7, 1, 0.82, 0.3)
            GameTooltip:Show()
        end)
        row:SetScript("OnLeave", function() GameTooltip:Hide() end)

        yOffset = yOffset + rowH
    end

    if #filtered == 0 then
        local empty = content:CreateFontString(nil, "OVERLAY", "GameFontDisable")
        empty:SetPoint("TOP", 0, -40)
        empty:SetText("No KOS targets match the current filter.")
        yOffset = 100
    end

    content:SetHeight(math.max(1, yOffset))
    if resetScroll and panel.Scroll.ScrollToTop then
        panel.Scroll.ScrollToTop()
    else
        panel.Scroll.UpdateScroll()
    end
end

-- Tab 2: PvP History (Stats & Matchups + Event Feed)
local function FormatClassDisplayName(classFile)
    if LOCALIZED_CLASS_NAMES_MALE and classFile and LOCALIZED_CLASS_NAMES_MALE[classFile] then
        return LOCALIZED_CLASS_NAMES_MALE[classFile]
    end
    if classFile and classFile ~= "" then
        return classFile:sub(1, 1):upper() .. classFile:sub(2):lower()
    end
    return "Unknown"
end

local function FormatLevelDiff(diff)
    if diff == nil then return "N/A" end
    if diff >= 0 then
        return string.format("+%.1f", diff)
    end
    return string.format("%.1f", diff)
end

local function RefreshStatsSubView(content, totalW)
    local stats = ns.DB.ComputePvPStats(currentHistoryScope)
    if not stats or stats.totalEvents == 0 then
        local emptyCard = Theme.CreatePanel(content, 100, 72, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
        emptyCard:SetPoint("TOPLEFT", 0, 0)
        emptyCard:SetPoint("TOPRIGHT", 0, 0)
        local empty = emptyCard:CreateFontString(nil, "OVERLAY", "GameFontDisable")
        empty:SetPoint("CENTER")
        empty:SetText("No PvP fights recorded yet. Run /pvpae test to preview.")
        return 90
    end

    local yOffset = 0
    totalW = math.floor((totalW and totalW > 100) and totalW or MAIN_SCROLL_W)

    -- Row 1: KPI Summary Strip (4 compact cards)
    local kpiGap = 10
    local kpiW = math.floor((totalW - kpiGap * 3) / 4)
    local kpiH = 68

    local function MakeKpiCard(idx, titleText, mainText, mainColor, subText, subColor)
        local cardW = (idx == 4) and (totalW - 3 * (kpiW + kpiGap)) or kpiW
        local card = Theme.CreatePanel(content, cardW, kpiH, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
        card:SetPoint("TOPLEFT", (idx - 1) * (kpiW + kpiGap), -yOffset)

        local tFs = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        tFs:SetPoint("TOPLEFT", 12, -8)
        tFs:SetText(titleText)

        local mFs = card:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        mFs:SetPoint("TOPLEFT", 12, -26)
        mFs:SetPoint("RIGHT", -10, 0)
        mFs:SetJustifyH("LEFT")
        mFs:SetWordWrap(false)
        if mFs.SetMaxLines then mFs:SetMaxLines(1) end
        mFs:SetText(mainText)
        if mainColor then
            mFs:SetTextColor(mainColor[1], mainColor[2], mainColor[3], 1)
        end

        local sFs = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        sFs:SetPoint("TOPLEFT", 12, -46)
        sFs:SetPoint("RIGHT", -10, 0)
        sFs:SetJustifyH("LEFT")
        sFs:SetWordWrap(false)
        if sFs.SetMaxLines then sFs:SetMaxLines(1) end
        sFs:SetText(subText)
        local sc = subColor or Theme.Colors.TextMuted
        sFs:SetTextColor(sc[1], sc[2], sc[3], 1)
        return card
    end

    local wrColor = stats.winRate >= 50 and Theme.Colors.Emerald or Theme.Colors.Crimson
    MakeKpiCard(1, "K/D & Win Rate",
        string.format("%d - %d  (%.0f%%)", stats.kills, stats.deaths, stats.winRate), wrColor,
        string.format("K/D Ratio: %.2f", stats.kdRatio))

    MakeKpiCard(2, "Killstreak",
        string.format("Current: %d", stats.currentStreak), Theme.Colors.Gold,
        string.format("Best Streak: %d", stats.bestStreak))

    MakeKpiCard(3, "Breakdown",
        string.format("Duo: %d  |  KOS: %d", stats.duoKills, stats.kosKills), Theme.Colors.TextPrimary,
        string.format("Open World: %d", stats.openWorldKills))

    MakeKpiCard(4, "Avg Level Diff",
        string.format("Kills: %s", FormatLevelDiff(stats.avgKillLevelDiff)), Theme.Colors.TextPrimary,
        string.format("Deaths: %s", FormatLevelDiff(stats.avgDeathLevelDiff)))

    yOffset = yOffset + kpiH + 12

    -- Row 2: Rival Spotlights (2x2 compact cards)
    local spotHdr = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    spotHdr:SetPoint("TOPLEFT", 2, -yOffset)
    spotHdr:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    spotHdr:SetText("Rival Spotlights")
    yOffset = yOffset + 20

    local spotGap = 10
    local spotW = math.floor((totalW - spotGap) / 2)
    local spotH = 66

    local function MakeSpotlightCard(col, rowIdx, headerText, headerCol)
        local cardW = (col == 2) and (totalW - (spotW + spotGap)) or spotW
        local card = Theme.CreatePanel(content, cardW, spotH, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
        card:SetPoint("TOPLEFT", (col - 1) * (spotW + spotGap), -(yOffset + (rowIdx - 1) * (spotH + spotGap)))
        local hFs = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        hFs:SetPoint("TOPLEFT", 12, -8)
        hFs:SetText(headerText)
        if headerCol then
            hFs:SetTextColor(headerCol[1], headerCol[2], headerCol[3], 1)
        end
        return card
    end

    -- Card 1: Most Farmed Victim
    local cVictim = MakeSpotlightCard(1, 1, "MOST FARMED VICTIM", Theme.Colors.Emerald)
    if stats.mostKilledPlayer then
        local p = stats.mostKilledPlayer
        local r, g, b = Theme.GetClassColor(p.class)
        local nFs = cVictim:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        nFs:SetPoint("TOPLEFT", 12, -25)
        nFs:SetPoint("RIGHT", -86, 0)
        nFs:SetJustifyH("LEFT")
        nFs:SetWordWrap(false)
        if nFs.SetMaxLines then nFs:SetMaxLines(1) end
        nFs:SetTextColor(r, g, b, 1)
        nFs:SetText(p.name)

        local gFs = cVictim:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        gFs:SetPoint("TOPLEFT", 12, -44)
        gFs:SetPoint("RIGHT", -86, 0)
        gFs:SetJustifyH("LEFT")
        gFs:SetWordWrap(false)
        if gFs.SetMaxLines then gFs:SetMaxLines(1) end
        gFs:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
        gFs:SetText((p.guild and p.guild ~= "") and ("<" .. p.guild .. ">") or "No Guild")

        local rFs = cVictim:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        rFs:SetPoint("RIGHT", -12, -4)
        rFs:SetTextColor(Theme.Colors.Emerald[1], Theme.Colors.Emerald[2], Theme.Colors.Emerald[3], 1)
        rFs:SetText(string.format("%d - %d", p.kills, p.deaths))
    else
        local eFs = cVictim:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        eFs:SetPoint("TOPLEFT", 12, -31)
        eFs:SetText("No kills recorded yet.")
    end

    -- Card 2: Deadliest Nemesis
    local cNemesis = MakeSpotlightCard(2, 1, "DEADLIEST NEMESIS", Theme.Colors.Crimson)
    if stats.mostKilledBy then
        local p = stats.mostKilledBy
        local r, g, b = Theme.GetClassColor(p.class)
        local isKOS = ns.DB.GetTarget(p.guid, p.normName, false) ~= nil
        local rightPad = isKOS and -86 or -136

        local nFs = cNemesis:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        nFs:SetPoint("TOPLEFT", 12, -25)
        nFs:SetPoint("RIGHT", rightPad, 0)
        nFs:SetJustifyH("LEFT")
        nFs:SetWordWrap(false)
        if nFs.SetMaxLines then nFs:SetMaxLines(1) end
        nFs:SetTextColor(r, g, b, 1)
        nFs:SetText(p.name)

        local gFs = cNemesis:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        gFs:SetPoint("TOPLEFT", 12, -44)
        gFs:SetPoint("RIGHT", rightPad, 0)
        gFs:SetJustifyH("LEFT")
        gFs:SetWordWrap(false)
        if gFs.SetMaxLines then gFs:SetMaxLines(1) end
        gFs:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
        gFs:SetText((p.guild and p.guild ~= "") and ("<" .. p.guild .. ">") or "No Guild")

        local rFs = cNemesis:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        rFs:SetPoint("TOPRIGHT", -12, -23)
        rFs:SetTextColor(Theme.Colors.Crimson[1], Theme.Colors.Crimson[2], Theme.Colors.Crimson[3], 1)
        rFs:SetText(string.format("%d - %d", p.kills, p.deaths))

        if not isKOS then
            local addKosBtn = Theme.CreateButton(cNemesis, "+ KOS", 50, 18, "emerald")
            addKosBtn:SetPoint("BOTTOMRIGHT", -12, 8)
            addKosBtn:SetScript("OnClick", function()
                UI.OpenQuickAddModal({
                    guid = p.guid,
                    name = p.name,
                    class = p.class,
                    guild = p.guild,
                    tier = 2,
                    reason = "Deadliest Nemesis",
                })
            end)
        end
    else
        local eFs = cNemesis:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        eFs:SetPoint("TOPLEFT", 12, -31)
        eFs:SetText("No deaths recorded yet.")
    end

    -- Card 3: Most Fought Guild
    local cGuild = MakeSpotlightCard(1, 2, "MOST FOUGHT GUILD", Theme.Colors.Gold)
    if stats.topGuild then
        local g = stats.topGuild
        local gFs = cGuild:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        gFs:SetPoint("TOPLEFT", 12, -25)
        gFs:SetPoint("RIGHT", -96, 0)
        gFs:SetJustifyH("LEFT")
        gFs:SetWordWrap(false)
        if gFs.SetMaxLines then gFs:SetMaxLines(1) end
        gFs:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
        gFs:SetText("<" .. g.name .. ">")

        local sFs = cGuild:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        sFs:SetPoint("TOPLEFT", 12, -44)
        sFs:SetPoint("RIGHT", -96, 0)
        sFs:SetJustifyH("LEFT")
        sFs:SetWordWrap(false)
        if sFs.SetMaxLines then sFs:SetMaxLines(1) end
        sFs:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
        sFs:SetText(string.format("%d total encounters", g.total))

        local rFs = cGuild:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        rFs:SetPoint("RIGHT", -12, -4)
        rFs:SetText(string.format("%d - %d", g.kills, g.deaths))
    else
        local eFs = cGuild:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        eFs:SetPoint("TOPLEFT", 12, -31)
        eFs:SetText("No guild encounters recorded.")
    end

    -- Card 4: Best Prey / Kryptonite
    local cMatch = MakeSpotlightCard(2, 2, "BEST PREY / KRYPTONITE", Theme.Colors.Amber)
    if stats.bestMatchup then
        local bm = stats.bestMatchup
        local _, _, _, bHex = Theme.GetClassColor(bm.class)
        local bFs = cMatch:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        bFs:SetPoint("TOPLEFT", 12, -25)
        bFs:SetPoint("RIGHT", -12, 0)
        bFs:SetJustifyH("LEFT")
        bFs:SetWordWrap(false)
        if bFs.SetMaxLines then bFs:SetMaxLines(1) end
        bFs:SetText(string.format("Best: |c%s%s|r  |cff38cc7a%.0f%%|r (%d-%d)",
            bHex, FormatClassDisplayName(bm.class), bm.winRate, bm.kills, bm.deaths))

        local wm = stats.worstMatchup
        if wm then
            local _, _, _, wHex = Theme.GetClassColor(wm.class)
            local wFs = cMatch:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            wFs:SetPoint("TOPLEFT", 12, -44)
            wFs:SetPoint("RIGHT", -12, 0)
            wFs:SetJustifyH("LEFT")
            wFs:SetWordWrap(false)
            if wFs.SetMaxLines then wFs:SetMaxLines(1) end
            wFs:SetText(string.format("Worst: |c%s%s|r  |cffe03d40%.0f%%|r (%d-%d)",
                wHex, FormatClassDisplayName(wm.class), wm.winRate, wm.kills, wm.deaths))
        end
    else
        local eFs = cMatch:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        eFs:SetPoint("TOPLEFT", 12, -31)
        eFs:SetText("No class matchups recorded.")
    end

    yOffset = yOffset + (spotH * 2) + spotGap + 14

    -- Row 3: Class Matchups
    local cmHdr = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    cmHdr:SetPoint("TOPLEFT", 2, -yOffset)
    cmHdr:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    cmHdr:SetText("Class Matchups")
    yOffset = yOffset + 20

    if #stats.classMatchups == 0 then
        local none = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        none:SetPoint("TOPLEFT", 8, -yOffset)
        none:SetText("No class matchups recorded yet.")
        yOffset = yOffset + 24
    else
        local barW = math.max(200, totalW - 280)
        for _, cm in ipairs(stats.classMatchups) do
            local row = Theme.CreatePanel(content, totalW, 28, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
            row:SetPoint("TOPLEFT", 0, -yOffset)
            row:SetPoint("TOPRIGHT", 0, -yOffset)

            local icon = row:CreateTexture(nil, "ARTWORK")
            icon:SetSize(16, 16)
            icon:SetPoint("LEFT", 10, 0)
            Theme.SetClassIcon(icon, cm.class)

            local r, g, b = Theme.GetClassColor(cm.class)
            local clsFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            clsFs:SetPoint("LEFT", icon, "RIGHT", 8, 0)
            clsFs:SetWidth(110)
            clsFs:SetJustifyH("LEFT")
            clsFs:SetWordWrap(false)
            clsFs:SetTextColor(r, g, b, 1)
            clsFs:SetText(FormatClassDisplayName(cm.class))

            local fillCol = cm.winRate >= 50 and Theme.Colors.Emerald or Theme.Colors.Crimson
            local bar = Theme.CreateProgressBar(row, barW, 12, cm.winRate / 100, fillCol, Theme.Colors.ObsidianDark)
            bar:SetPoint("LEFT", clsFs, "RIGHT", 8, 0)

            local statFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            statFs:SetPoint("RIGHT", -12, 0)
            statFs:SetJustifyH("RIGHT")
            statFs:SetTextColor(fillCol[1], fillCol[2], fillCol[3], 1)
            statFs:SetText(string.format("%d-%d  (%.0f%%)", cm.kills, cm.deaths, cm.winRate))

            yOffset = yOffset + 32
        end
    end

    yOffset = yOffset + 10

    -- Row 4: Bloodiest Subzones (Top 5 Hotspots)
    local szHdr = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    szHdr:SetPoint("TOPLEFT", 2, -yOffset)
    szHdr:SetTextColor(Theme.Colors.Crimson[1], Theme.Colors.Crimson[2], Theme.Colors.Crimson[3], 1)
    szHdr:SetText("Bloodiest Subzones (Top 5)")
    yOffset = yOffset + 20

    if #stats.topSubzones == 0 then
        local none = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        none:SetPoint("TOPLEFT", 8, -yOffset)
        none:SetText("No contested subzones recorded yet.")
        yOffset = yOffset + 24
    else
        for idx, sz in ipairs(stats.topSubzones) do
            local row = Theme.CreatePanel(content, totalW, 30, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
            row:SetPoint("TOPLEFT", 0, -yOffset)
            row:SetPoint("TOPRIGHT", 0, -yOffset)

            local lbl = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            lbl:SetPoint("LEFT", 10, 0)
            lbl:SetPoint("RIGHT", row, "RIGHT", -230, 0)
            lbl:SetJustifyH("LEFT")
            lbl:SetWordWrap(false)
            if lbl.SetMaxLines then lbl:SetMaxLines(1) end
            local zonePart = (sz.zone and sz.zone ~= "" and sz.zone ~= sz.subzone) and (" (" .. sz.zone .. ")") or ""
            lbl:SetText(string.format("#%d  %s%s", idx, sz.subzone or "Unknown", zonePart))

            local cnt = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            cnt:SetPoint("RIGHT", -12, 0)
            cnt:SetTextColor(Theme.Colors.TextPrimary[1], Theme.Colors.TextPrimary[2], Theme.Colors.TextPrimary[3], 1)
            cnt:SetText(string.format("|cff38cc7a%dK|r / |cffe03d40%dD|r  |  %d sightings",
                sz.kills, sz.deaths, sz.sightings or 0))

            yOffset = yOffset + 34
        end
    end

    return yOffset
end

local function RenderSightingRow(content, s, yOffset, rowH, leftIndent)
    leftIndent = leftIndent or 0
    local border = s.packDetected and Theme.Colors.Crimson or Theme.Colors.SlateBorder
    local row = Theme.CreatePanel(content, 100, rowH - 4, Theme.Colors.ObsidianRow, border)
    row:SetPoint("TOPLEFT", leftIndent, -yOffset)
    row:SetPoint("TOPRIGHT", 0, -yOffset)

    if leftIndent > 0 then
        local accent = row:CreateTexture(nil, "ARTWORK")
        accent:SetWidth(2)
        accent:SetPoint("TOPLEFT", -9, 2)
        accent:SetPoint("BOTTOMLEFT", -9, -2)
        accent:SetColorTexture(Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], 0.55)
    end

    local badge = Theme.CreateBadge(row, "SIGHTING", { 0.16, 0.13, 0.06, 0.95 }, Theme.Colors.Amber, Theme.Colors.Amber)
    badge:SetWidth(74)
    badge:SetPoint("LEFT", 10, 0)

    local icon = row:CreateTexture(nil, "ARTWORK")
    icon:SetSize(26, 26)
    icon:SetPoint("LEFT", badge, "RIGHT", 10, 0)
    Theme.SetClassIcon(icon, s.class)

    local r, g, b = Theme.GetClassColor(s.class)
    local titleFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    titleFs:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, 4)
    titleFs:SetPoint("RIGHT", row, "RIGHT", -152, 0)
    titleFs:SetJustifyH("LEFT")
    titleFs:SetWordWrap(false)
    if titleFs.SetMaxLines then titleFs:SetMaxLines(1) end
    titleFs:SetTextColor(r, g, b, 1)
    local packTag = s.packDetected and ("  |cffe03d40[PACK x" .. (s.packCount or 2) .. "]|r") or ""
    local guildTag = s.isGuildKos and "  |cffd4af37[KOS GUILD]|r" or ""
    local lvlPart = (s.level and s.level > 0) and string.format(" |cff9aa2b0Lvl %d|r", s.level) or ""
    titleFs:SetText((s.name or "Unknown") .. lvlPart .. guildTag .. packTag)

    local locFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    locFs:SetPoint("BOTTOMLEFT", icon, "BOTTOMRIGHT", 10, -2)
    locFs:SetPoint("RIGHT", row, "RIGHT", -152, 0)
    locFs:SetJustifyH("LEFT")
    locFs:SetWordWrap(false)
    if locFs.SetMaxLines then locFs:SetMaxLines(1) end
    locFs:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
    locFs:SetText(string.format("%s - %s (%.1f, %.1f)", s.zone or "?", s.subzone or "?", (s.x or 0) * 100, (s.y or 0) * 100))

    local clrBtn = Theme.CreateButton(row, "Clear", 54, 22, "default")
    clrBtn:SetPoint("RIGHT", -10, 0)
    clrBtn:SetScript("OnClick", function()
        ns.DB.ClearPlayerIntel(s.guid, ns.NormalizeName(s.name))
    end)

    local timeFs = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    timeFs:SetPoint("RIGHT", clrBtn, "LEFT", -12, 0)
    timeFs:SetJustifyH("RIGHT")
    timeFs:SetText(ns.FormatRelativeTime(s.timestamp))

    row:EnableMouse(true)
    row:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
        GameTooltip:AddLine("KOS Sighting", Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3])
        GameTooltip:AddLine(s.name or "Unknown", r, g, b)
        if s.guild and s.guild ~= "" then
            GameTooltip:AddLine("<" .. s.guild .. ">", 0.55, 0.59, 0.65)
        end
        GameTooltip:AddDoubleLine("Location:", string.format("%s - %s (%.1f, %.1f)",
            s.zone or "?", s.subzone or "?", (s.x or 0) * 100, (s.y or 0) * 100), 0.7, 0.7, 0.7, 1, 1, 1)
        GameTooltip:AddDoubleLine("Reporter:", s.reporter or "Self", 0.7, 0.7, 0.7, 1, 0.82, 0.3)
        GameTooltip:AddDoubleLine("When:", ns.FormatRelativeTime(s.timestamp), 0.7, 0.7, 0.7, 0.85, 0.85, 0.85)
        GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local function RefreshFeedSubView(content)
    local items = {}

    if currentFeedFilter ~= "SIGHTING" then
        local events = ns.DB.GetPvpEvents(true)
        for _, ev in ipairs(events) do
            local evType = ev.type or ev.eventType or "KILL"
            local actor = ev.actor or "self"
            local scopeOk = (currentHistoryScope == "all")
                or (currentHistoryScope == "self" and (actor == "self" or actor == "duo"))
                or (currentHistoryScope == "partner" and (actor == "partner" or actor == "duo"))
            local filterOk = (currentFeedFilter == "ALL") or (currentFeedFilter == evType)
            if scopeOk and filterOk then
                table.insert(items, {
                    kind = "EVENT",
                    timestamp = ev.timestamp or 0,
                    data = ev,
                })
            end
        end
    end

    if currentFeedFilter == "ALL" or currentFeedFilter == "SIGHTING" then
        local sightings = ns.DB.GetSightings(true)
        for _, s in ipairs(sightings) do
            local isPartnerSight = s.reporter and string.find(s.reporter, "Partner", 1, true) ~= nil
            local scopeOk = (currentHistoryScope == "all")
                or (currentHistoryScope == "self" and not isPartnerSight)
                or (currentHistoryScope == "partner" and isPartnerSight)
            if scopeOk then
                table.insert(items, {
                    kind = "SIGHTING",
                    timestamp = s.timestamp or 0,
                    data = s,
                })
            end
        end
    end

    table.sort(items, function(a, b)
        return (a.timestamp or 0) > (b.timestamp or 0)
    end)

    local MAX_BLOCKS = 150
    local blocks = {}
    local idx = 1
    while idx <= #items and #blocks < MAX_BLOCKS do
        if currentFeedFilter == "ALL" and items[idx].kind == "SIGHTING" then
            local run = {}
            while idx <= #items and items[idx].kind == "SIGHTING" do
                table.insert(run, items[idx])
                idx = idx + 1
            end
            if #run == 1 then
                table.insert(blocks, { kind = "SIGHTING", data = run[1].data })
            else
                local newestTs = tonumber(run[1].timestamp) or 0
                local oldestTs = tonumber(run[#run].timestamp) or 0
                table.insert(blocks, {
                    kind = "SIGHTING_GROUP",
                    items = run,
                    key = string.format("%d:%d", newestTs, oldestTs),
                })
            end
        else
            table.insert(blocks, { kind = items[idx].kind, data = items[idx].data })
            idx = idx + 1
        end
    end

    local yOffset = 0
    local rowH = 56
    local groupH = 46

    for _, block in ipairs(blocks) do
        if block.kind == "EVENT" then
            local ev = block.data
            local evType = ev.type or ev.eventType or "KILL"
            local isKill = (evType == "KILL")
            local isDuo = (ev.actor == "duo")
            local isPartner = (ev.actor == "partner")

            local badgeText, badgeBg, badgeBorder, badgeTextCol
            if isKill and isDuo then
                badgeText = "DUO KILL"
                badgeBg = { 0.20, 0.16, 0.05, 0.95 }
                badgeBorder = Theme.Colors.Gold
                badgeTextCol = Theme.Colors.Gold
            elseif isKill then
                badgeText = "KILL"
                badgeBg = { 0.06, 0.17, 0.11, 0.95 }
                badgeBorder = Theme.Colors.Emerald
                badgeTextCol = Theme.Colors.Emerald
            else
                badgeText = "DEATH"
                badgeBg = { 0.22, 0.06, 0.07, 0.95 }
                badgeBorder = Theme.Colors.Crimson
                badgeTextCol = Theme.Colors.Crimson
            end

            local row = Theme.CreatePanel(content, 100, rowH - 4, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
            row:SetPoint("TOPLEFT", 0, -yOffset)
            row:SetPoint("TOPRIGHT", 0, -yOffset)

            local badge = Theme.CreateBadge(row, badgeText, badgeBg, badgeBorder, badgeTextCol)
            badge:SetWidth(74)
            badge:SetPoint("LEFT", 10, 0)

            local icon = row:CreateTexture(nil, "ARTWORK")
            icon:SetSize(26, 26)
            icon:SetPoint("LEFT", badge, "RIGHT", 10, 0)
            Theme.SetClassIcon(icon, ev.class)

            local isKOS = ns.DB.GetTarget(ev.guid, ev.normName or ns.NormalizeName(ev.name), false) ~= nil
            local rightBtnSpace = isKOS and -92 or -152

            local r, g, b = Theme.GetClassColor(ev.class)
            local titleFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            titleFs:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, 4)
            titleFs:SetPoint("RIGHT", row, "RIGHT", rightBtnSpace, 0)
            titleFs:SetJustifyH("LEFT")
            titleFs:SetWordWrap(false)
            if titleFs.SetMaxLines then titleFs:SetMaxLines(1) end
            titleFs:SetTextColor(r, g, b, 1)

            local lvlPart = (ev.level and ev.level > 0) and string.format(" |cff9aa2b0Lvl %d|r", ev.level) or ""
            local kosPart = ev.wasKOS and "  |cffd4af37[KOS]|r" or ""
            local actorPart = isDuo and "  |cffd4af37[Duo]|r" or (isPartner and "  |cff9aa2b0[Partner]|r" or "")
            local testPart = ev.isTest and "  |cff9aa2b0[Test]|r" or ""
            titleFs:SetText((ev.name or "Unknown") .. lvlPart .. kosPart .. actorPart .. testPart)

            local subFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            subFs:SetPoint("BOTTOMLEFT", icon, "BOTTOMRIGHT", 10, -2)
            subFs:SetPoint("RIGHT", row, "RIGHT", rightBtnSpace, 0)
            subFs:SetJustifyH("LEFT")
            subFs:SetWordWrap(false)
            if subFs.SetMaxLines then subFs:SetMaxLines(1) end
            subFs:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)

            local guildTxt = (ev.guild and ev.guild ~= "") and ("<" .. ev.guild .. ">  |  ") or ""
            local locTxt = (ev.subzone and ev.subzone ~= "" and ev.subzone) or (ev.zone and ev.zone ~= "" and ev.zone) or "Unknown"
            subFs:SetText(guildTxt .. locTxt)

            local timeFs = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            timeFs:SetJustifyH("RIGHT")
            timeFs:SetText(ns.FormatRelativeTime(ev.timestamp))

            if not isKOS then
                local addBtn = Theme.CreateButton(row, "+ KOS", 54, 22, "emerald")
                addBtn:SetPoint("RIGHT", -10, 0)
                addBtn:SetScript("OnClick", function()
                    UI.OpenQuickAddModal({
                        guid = ev.guid,
                        name = ev.name,
                        class = ev.class,
                        guild = ev.guild,
                        tier = 2,
                        reason = "",
                    })
                end)
                timeFs:SetPoint("RIGHT", addBtn, "LEFT", -12, 0)
            else
                timeFs:SetPoint("RIGHT", -12, 0)
            end

            row:EnableMouse(true)
            row:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
                GameTooltip:AddLine(badgeText .. (ev.isTest and " (Test)" or ""), badgeTextCol[1], badgeTextCol[2], badgeTextCol[3])
                GameTooltip:AddLine(ev.name or "Unknown", r, g, b)
                if ev.guild and ev.guild ~= "" then
                    GameTooltip:AddLine("<" .. ev.guild .. ">", 0.55, 0.59, 0.65)
                end
                local eLvl = (ev.level and ev.level > 0) and tostring(ev.level) or "?"
                local pLvl = (ev.playerLevel and ev.playerLevel > 0) and tostring(ev.playerLevel) or "?"
                GameTooltip:AddDoubleLine("Levels:", string.format("Enemy %s vs You %s", eLvl, pLvl), 0.7, 0.7, 0.7, 1, 1, 1)
                GameTooltip:AddDoubleLine("Location:", string.format("%s - %s (%.1f, %.1f)",
                    ev.zone or "?", ev.subzone or "?", (ev.x or 0) * 100, (ev.y or 0) * 100), 0.7, 0.7, 0.7, 1, 1, 1)
                GameTooltip:AddDoubleLine("Actor:", isDuo and "Duo (Self + Partner)" or (isPartner and "Partner" or "Self"), 0.7, 0.7, 0.7, 1, 0.82, 0.3)
                local tsStr = ev.timestamp and date("%Y-%m-%d %H:%M:%S", ev.timestamp) or "?"
                GameTooltip:AddDoubleLine("Time:", tsStr .. " (" .. ns.FormatRelativeTime(ev.timestamp) .. ")", 0.7, 0.7, 0.7, 0.85, 0.85, 0.85)
                GameTooltip:Show()
            end)
            row:SetScript("OnLeave", function() GameTooltip:Hide() end)
            yOffset = yOffset + rowH

        elseif block.kind == "SIGHTING" then
            RenderSightingRow(content, block.data, yOffset, rowH, 0)
            yOffset = yOffset + rowH

        elseif block.kind == "SIGHTING_GROUP" then
            local count = #block.items
            local isExpanded = (expandedSightingGroups[block.key] == true)
            local hasPack = false
            local uniqueNames = {}
            local seenNames = {}
            local uniqueZones = {}
            local seenZones = {}
            for _, entry in ipairs(block.items) do
                local s = entry.data
                if s.packDetected then hasPack = true end
                local n = s.name or "Unknown"
                if not seenNames[n] then
                    seenNames[n] = true
                    table.insert(uniqueNames, n)
                end
                local z = s.zone or "Unknown"
                if not seenZones[z] then
                    seenZones[z] = true
                    table.insert(uniqueZones, z)
                end
            end

            local first = block.items[1].data
            local newestTs = block.items[1].timestamp
            local _, _, _, firstHex = Theme.GetClassColor(first.class)

            local baseBg = { 0.10, 0.09, 0.06, 0.94 }
            local baseBorder = hasPack and Theme.Colors.Crimson or { 0.94, 0.66, 0.18, 0.70 }
            local hoverBorder = hasPack and Theme.Colors.Crimson or Theme.Colors.Gold

            local grpBtn = CreateFrame("Button", nil, content, "BackdropTemplate")
            grpBtn:SetHeight(groupH - 4)
            grpBtn:SetPoint("TOPLEFT", 0, -yOffset)
            grpBtn:SetPoint("TOPRIGHT", 0, -yOffset)
            Theme.ApplyBackdrop(grpBtn, baseBg, baseBorder)

            local badgeText = string.format("%s x%d", isExpanded and "[-]" or "[+]", count)
            local badge = Theme.CreateBadge(grpBtn, badgeText, { 0.18, 0.14, 0.05, 0.95 }, Theme.Colors.Amber, Theme.Colors.Amber)
            badge:SetWidth(74)
            badge:SetPoint("LEFT", 10, 0)

            local packTag = hasPack and "  |cffe03d40[PACK]|r" or ""
            local titleFs = grpBtn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            titleFs:SetPoint("TOPLEFT", badge, "TOPRIGHT", 10, 5)
            titleFs:SetPoint("RIGHT", grpBtn, "RIGHT", -160, 0)
            titleFs:SetJustifyH("LEFT")
            titleFs:SetWordWrap(false)
            if titleFs.SetMaxLines then titleFs:SetMaxLines(1) end
            titleFs:SetTextColor(Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], 1)
            if #uniqueNames == 1 then
                titleFs:SetText(string.format("%d Sightings  —  |c%s%s|r%s", count, firstHex, uniqueNames[1], packTag))
            else
                titleFs:SetText(string.format("%d Consecutive Sightings (%d Targets)%s", count, #uniqueNames, packTag))
            end

            local subFs = grpBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            subFs:SetPoint("BOTTOMLEFT", badge, "BOTTOMRIGHT", 10, -4)
            subFs:SetPoint("RIGHT", grpBtn, "RIGHT", -160, 0)
            subFs:SetJustifyH("LEFT")
            subFs:SetWordWrap(false)
            if subFs.SetMaxLines then subFs:SetMaxLines(1) end
            subFs:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
            if #uniqueNames == 1 then
                if #uniqueZones == 1 then
                    subFs:SetText(string.format("%s - %s", first.zone or "?", first.subzone or "?"))
                else
                    subFs:SetText(string.format("%d zones (latest: %s)", #uniqueZones, first.zone or "?"))
                end
            else
                local preview = {}
                for pIdx = 1, math.min(3, #uniqueNames) do
                    table.insert(preview, uniqueNames[pIdx])
                end
                local namesStr = table.concat(preview, ", ")
                if #uniqueNames > 3 then
                    namesStr = namesStr .. string.format(", +%d more", #uniqueNames - 3)
                end
                subFs:SetText(namesStr .. "  |  " .. (first.zone or "?"))
            end

            local timeFs = grpBtn:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            timeFs:SetPoint("RIGHT", -82, 0)
            timeFs:SetJustifyH("RIGHT")
            timeFs:SetText(ns.FormatRelativeTime(newestTs))

            local toggleFs = grpBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            toggleFs:SetPoint("RIGHT", -12, 0)
            toggleFs:SetJustifyH("RIGHT")
            toggleFs:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
            toggleFs:SetText(isExpanded and "Collapse" or "Expand")

            grpBtn:SetScript("OnClick", function()
                expandedSightingGroups[block.key] = not isExpanded
                RefreshHistoryTab(false)
            end)

            grpBtn:SetScript("OnEnter", function(self)
                self:SetBackdropBorderColor(hoverBorder[1], hoverBorder[2], hoverBorder[3], 1)
                GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
                GameTooltip:AddLine(string.format("Sighting Group (%d consecutive sightings)", count),
                    Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3])
                local limit = math.min(8, count)
                for j = 1, limit do
                    local s = block.items[j].data
                    local _, _, _, cHex = Theme.GetClassColor(s.class)
                    local loc = (s.subzone and s.subzone ~= "" and s.subzone) or (s.zone or "?")
                    GameTooltip:AddDoubleLine(
                        string.format("|c%s%s|r (%s)", cHex, s.name or "Unknown", loc),
                        ns.FormatRelativeTime(s.timestamp),
                        0.9, 0.9, 0.9, 0.7, 0.7, 0.7
                    )
                end
                if count > 8 then
                    GameTooltip:AddLine(string.format("+ %d more...", count - 8), 0.65, 0.68, 0.74)
                end
                GameTooltip:AddLine(isExpanded and "Click to collapse" or "Click to expand",
                    Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3])
                GameTooltip:Show()
            end)
            grpBtn:SetScript("OnLeave", function(self)
                self:SetBackdropBorderColor(baseBorder[1], baseBorder[2], baseBorder[3], baseBorder[4] or 1)
                GameTooltip:Hide()
            end)

            yOffset = yOffset + groupH

            if isExpanded then
                for _, entry in ipairs(block.items) do
                    RenderSightingRow(content, entry.data, yOffset, rowH, 16)
                    yOffset = yOffset + rowH
                end
            end
        end
    end

    if #items == 0 then
        local empty = content:CreateFontString(nil, "OVERLAY", "GameFontDisable")
        empty:SetPoint("TOP", 0, -40)
        empty:SetText("No events match the current filter. Run /pvpae test to preview.")
        yOffset = 100
    end

    return yOffset
end

RefreshHistoryTab = function(resetScroll)
    local panel = tabPanels[2]
    if not panel or not panel.Scroll then return end

    local isStats = (currentHistorySubView == "STATS")
    if panel.StatsViewPill then panel.StatsViewPill:SetActive(isStats) end
    if panel.FeedViewPill then panel.FeedViewPill:SetActive(not isStats) end
    if panel.ScopePills then
        for k, pill in pairs(panel.ScopePills) do
            pill:SetActive(k == currentHistoryScope)
        end
    end
    if panel.FeedControls then
        panel.FeedControls:SetShown(not isStats)
    end
    if panel.FeedFilterPills then
        for k, pill in pairs(panel.FeedFilterPills) do
            pill:SetActive(k == currentFeedFilter)
        end
    end

    panel.Scroll:ClearAllPoints()
    panel.Scroll:SetPoint("TOPLEFT", 0, isStats and -30 or -58)
    panel.Scroll:SetPoint("BOTTOMRIGHT", 0, 0)

    local content = panel.Scroll.Content
    ClearRows(content)
    local totalW = SyncScrollContentWidth(panel.Scroll)

    local yOffset
    if isStats then
        yOffset = RefreshStatsSubView(content, totalW)
    else
        yOffset = RefreshFeedSubView(content)
    end

    content:SetHeight(math.max(1, yOffset))
    if resetScroll and panel.Scroll.ScrollToTop then
        panel.Scroll.ScrollToTop()
    else
        panel.Scroll.UpdateScroll()
    end
end

-- Tab 3: Sync & Settings
local function AttachSettingTooltip(widget, titleText, descText)
    widget:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(titleText, Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3])
        GameTooltip:AddLine(descText, 0.9, 0.92, 0.95, true)
        GameTooltip:Show()
    end)
    widget:SetScript("OnLeave", function()
        if GameTooltip:GetOwner() == widget then
            GameTooltip:Hide()
        end
    end)
end

local function NotifyWorldMapSettingChanged()
    ns.Fire("MAP_SETTINGS_CHANGED")
    local OM = _G.OpenMapAPI
    if OM and OM.major == 1 and OM.version and OM.version >= 5 and OM.RefreshMenuToggles then
        OM.RefreshMenuToggles()
    end
end

local WARNING_TOGGLES = {
    {
        section = "POP-UP ALERTS & TOASTS",
        headerY = -42,
        items = {
            {
                key = "showAlertBanner",
                label = "KOS Sighting Banner",
                y = -62,
                tooltip = "Shows the top-center clickable alert banner when a KOS player or KOS guild member is detected (1 min global cooldown; can be snoozed from the banner for 5m / 10m).",
            },
            {
                key = "showPartnerAlerts",
                label = "Partner Sighting Alerts",
                y = -92,
                tooltip = "Alerts you (banner & sound) when your sync partner spots a KOS target, sharing the 1 min global KOS alert cooldown and snooze. Sightings are still logged to history.",
            },
            {
                key = "alertOnGuildMembers",
                label = "KOS Guild Member Alerts",
                y = -122,
                tooltip = "Triggers alert banner and sound when spotting members of manually added KOS guilds.",
            },
            {
                key = "showLockOnWarning",
                label = "Lock-On Early Warning",
                y = -152,
                tooltip = "Shows the amber warning bar when a nearby enemy player targets you or your sync partner (unaffected by KOS alert cooldown or snooze).",
            },
            {
                key = "showBloodDebtToast",
                label = "Blood Debt Revenge Toast",
                y = -182,
                tooltip = "Shows the bottom-center revenge pop-up after reviving from a PvP death.",
            },
        },
    },
    {
        section = "WORLD & FRAME OVERLAYS",
        headerY = -236,
        items = {
            {
                key = "showNameplateBadges",
                label = "Nameplate Threat Badges",
                y = -256,
                tooltip = "Displays skull, tabard, alert, and associate icons above player nameplates.",
            },
            {
                key = "showTargetFrameCrest",
                label = "Target Frame KOS Crest",
                y = -286,
                tooltip = "Shows the threat-colored skull crest (and pulsing effect for Tier 3) on your Target Frame.",
            },
            {
                key = "showUnitTooltips",
                label = "Unit Tooltip Threat Info",
                y = -316,
                tooltip = "Appends KOS tier, reason, K/D, guild threat, and associate info to player hover tooltips.",
            },
            {
                key = "showWorldMapPins",
                label = "World Map PvP Event Pins",
                y = -346,
                isWorldMap = true,
                tooltip = "Displays PvP kill and death icons on the World Map (filtered by the age limit below).",
            },
        },
    },
}

local function UpdateMapPinAgeControls(panel)
    if not panel then return end
    local maxDays = ns.DB and ns.DB.GetSetting("worldMapPinMaxAgeDays")
    if maxDays == nil then maxDays = 7 end
    if panel.MapPinAgePills then
        for v, pill in pairs(panel.MapPinAgePills) do
            pill:SetActive(v == maxDays)
        end
    end
    if panel.MapPinAgeGroup then
        local pinsEnabled = (not ns.DB) or (ns.DB.GetSetting("showWorldMapPins") ~= false)
        panel.MapPinAgeGroup:SetAlpha(pinsEnabled and 1.0 or 0.45)
    end
end

local function BuildSettingsTab(panel)
    -- Balanced 2-column layout filling 892 x 462
    local colW = 438

    -- Left Column: Partner Sync & Behavior (438 x 174)
    local syncCard = Theme.CreatePanel(panel, colW, 174, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
    syncCard:SetPoint("TOPLEFT", 0, 0)

    local syncHdr = syncCard:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    syncHdr:SetPoint("TOPLEFT", 14, -10)
    syncHdr:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    syncHdr:SetText("Partner Sync & Behavior")

    local pLbl = syncCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    pLbl:SetPoint("TOPLEFT", 14, -32)
    pLbl:SetText("Sync Partner Character Name (First Last):")

    local partnerBox = Theme.CreateEditBox(syncCard, 300, 24, "e.g. Thrall Doomhammer")
    partnerBox:SetPoint("TOPLEFT", 14, -50)
    panel.PartnerBox = partnerBox

    local savePartnerBtn = Theme.CreateButton(syncCard, "Save Partner", 102, 24, "gold")
    savePartnerBtn:SetPoint("LEFT", partnerBox, "RIGHT", 8, 0)
    savePartnerBtn:SetScript("OnClick", function()
        local val = partnerBox:GetText():match("^%s*(.-)%s*$") or ""
        ns.DB.SetSetting("partnerName", val)
        RefreshSyncPill()
        ns.Print(val ~= "" and ("Sync partner set to: " .. val) or "Sync partner cleared.")
    end)

    local autoAddKillerCheck = Theme.CreateCheckBox(syncCard, "Auto-Add Killers to KOS on PvP Death", function(checked)
        ns.DB.SetSetting("autoAddKiller", checked)
    end)
    autoAddKillerCheck:SetWidth(410)
    autoAddKillerCheck:SetPoint("TOPLEFT", 14, -84)
    AttachSettingTooltip(
        autoAddKillerCheck,
        "Auto-Add Killers to KOS",
        "Automatically adds players who kill you in World PvP to Tier 2 KOS, skipping the manual add prompt."
    )
    panel.AutoAddKillerCheck = autoAddKillerCheck

    local threshLbl = syncCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    threshLbl:SetPoint("TOPLEFT", 14, -116)
    threshLbl:SetText("Auto-Flag Guild Threshold (KOS Members):")

    local threshOptions = {
        { val = 0, label = "Off" },
        { val = 2, label = "2" },
        { val = 3, label = "3" },
        { val = 4, label = "4" },
        { val = 5, label = "5" },
    }
    panel.GuildThresholdPills = {}
    local prevThresh
    for _, opt in ipairs(threshOptions) do
        local tp = Theme.CreatePill(syncCard, opt.label, function()
            ns.DB.SetSetting("autoGuildThreshold", opt.val)
            for v, pill in pairs(panel.GuildThresholdPills) do
                pill:SetActive(v == opt.val)
            end
        end)
        tp:SetWidth(54)
        if prevThresh then
            tp:SetPoint("LEFT", prevThresh, "RIGHT", 8, 0)
        else
            tp:SetPoint("TOPLEFT", 14, -136)
        end
        panel.GuildThresholdPills[opt.val] = tp
        prevThresh = tp
    end

    -- Left Column: Audio & Scaling (438 x 276)
    local audioCard = Theme.CreatePanel(panel, colW, MAIN_INNER_H - 186, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
    audioCard:SetPoint("TOPLEFT", 0, -186)

    local audioHdr = audioCard:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    audioHdr:SetPoint("TOPLEFT", 14, -10)
    audioHdr:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    audioHdr:SetText("Audio & Scaling")

    local soundLbl = audioCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    soundLbl:SetPoint("TOPLEFT", 14, -32)
    soundLbl:SetText("Alert Sound:")

    local soundDropBtn = Theme.CreateButton(audioCard, "Select Sound", 300, 24, "default")
    soundDropBtn:SetPoint("TOPLEFT", 14, -50)
    panel.SoundDropBtn = soundDropBtn

    local previewBtn = Theme.CreateButton(audioCard, "Preview", 102, 24, "gold")
    previewBtn:SetPoint("LEFT", soundDropBtn, "RIGHT", 8, 0)
    previewBtn:SetScript("OnClick", function()
        ns.PlayAlertSound(true)
    end)

    soundMenuFrame = Theme.CreatePanel(panel, 300, #ns.SOUND_OPTIONS * 24 + 8, Theme.Colors.ObsidianDark, Theme.Colors.Gold)
    soundMenuFrame:SetPoint("BOTTOMLEFT", soundDropBtn, "TOPLEFT", 0, 2)
    soundMenuFrame:SetFrameStrata("DIALOG")
    soundMenuFrame:Hide()

    for idx, opt in ipairs(ns.SOUND_OPTIONS) do
        local item = Theme.CreateButton(soundMenuFrame, opt.label, 292, 22, "default")
        item:SetPoint("TOPLEFT", 4, -4 - (idx - 1) * 24)
        item:SetScript("OnClick", function()
            ns.DB.SetSetting("soundKey", opt.key)
            soundDropBtn.Text:SetText(opt.label)
            soundMenuFrame:Hide()
            ns.PlayAlertSound(true)
        end)
    end

    soundDropBtn:SetScript("OnClick", function()
        soundMenuFrame:SetShown(not soundMenuFrame:IsShown())
    end)

    local muteHubCheck = Theme.CreateCheckBox(audioCard, "Auto-Mute Audio in Neutral Hubs / Sanctuaries", function(checked)
        ns.DB.SetSetting("muteNeutralHubs", checked)
    end)
    muteHubCheck:SetWidth(410)
    muteHubCheck:SetPoint("TOPLEFT", 14, -84)
    AttachSettingTooltip(
        muteHubCheck,
        "Auto-Mute in Neutral Hubs",
        "Silences alert sounds while you are in sanctuary zones or neutral hubs like Gadgetzan and Booty Bay."
    )
    panel.MuteHubCheck = muteHubCheck

    local scaleDivider = audioCard:CreateTexture(nil, "ARTWORK")
    scaleDivider:SetHeight(1)
    scaleDivider:SetPoint("TOPLEFT", 14, -114)
    scaleDivider:SetPoint("TOPRIGHT", -14, -114)
    scaleDivider:SetColorTexture(Theme.Colors.SlateBorder[1], Theme.Colors.SlateBorder[2], Theme.Colors.SlateBorder[3], 0.9)

    local minMainScale = (ns.DB and ns.DB.MAIN_WINDOW_SCALE_MIN) or 0.70
    local maxMainScale = (ns.DB and ns.DB.MAIN_WINDOW_SCALE_MAX) or 1.30
    local mainScaleSlider = Theme.CreateSlider(audioCard, "Main Window Scale", minMainScale, maxMainScale, 0.05, nil, {
        formatValue = function(v)
            return string.format("%d%%", math.floor(v * 100 + 0.5))
        end,
        onCommit = function(val)
            CommitMainWindowScale(val)
        end,
    })
    mainScaleSlider:SetWidth(410)
    mainScaleSlider:SetPoint("TOPLEFT", 14, -124)

    local resetScaleBtn = Theme.CreateButton(mainScaleSlider, "Reset", 52, 18, "default")
    resetScaleBtn:SetPoint("TOPRIGHT", 0, 3)
    resetScaleBtn:SetScript("OnClick", function()
        mainScaleSlider:SetValue(1.0)
        CommitMainWindowScale(1.0)
    end)

    mainScaleSlider.ValueText:ClearAllPoints()
    mainScaleSlider.ValueText:SetPoint("RIGHT", resetScaleBtn, "LEFT", -8, 0)

    AttachSettingTooltip(
        mainScaleSlider.Slider,
        "Main Window Scale",
        "Resizes only the PVPAE Command Window (70%–130%). Preview updates live while dragging and applies cleanly when you release the mouse button. Does not affect floating HUD overlays."
    )
    panel.MainScaleSlider = mainScaleSlider

    local mainScaleHint = audioCard:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    mainScaleHint:SetPoint("TOPLEFT", 14, -162)
    mainScaleHint:SetText("Applies on release — scales only the main command window.")

    local hudSlider = Theme.CreateSlider(audioCard, "Tactical HUD Scale", 0.70, 1.50, 0.05, function(val)
        ns.DB.SetSetting("hudScale", val)
    end)
    hudSlider:SetWidth(410)
    hudSlider:SetPoint("TOPLEFT", 14, -186)
    AttachSettingTooltip(
        hudSlider.Slider,
        "Tactical HUD Scale",
        "Scales floating alert banners, Lock-On warnings, Blood Debt toasts, and nameplate preview overlays independently from the main command window."
    )
    panel.HudSlider = hudSlider

    local hudScaleHint = audioCard:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hudScaleHint:SetPoint("TOPLEFT", 14, -224)
    hudScaleHint:SetText("Scales floating alert banners, toasts, and overlays only.")

    local audioNote = audioCard:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    audioNote:SetPoint("BOTTOMLEFT", 14, 12)
    audioNote:SetText("Hover any setting or warning toggle for details.")

    -- Right Column: Warnings & Pop-ups (438 x 462)
    local alertsCard = Theme.CreatePanel(panel, colW, MAIN_INNER_H, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
    alertsCard:SetPoint("TOPRIGHT", 0, 0)

    local alertsHdr = alertsCard:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    alertsHdr:SetPoint("TOPLEFT", 14, -10)
    alertsHdr:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    alertsHdr:SetText("Warnings & Pop-ups")

    local allOffBtn = Theme.CreateButton(alertsCard, "All Off", 56, 20, "default")
    allOffBtn:SetPoint("TOPRIGHT", -12, -8)

    local allOnBtn = Theme.CreateButton(alertsCard, "All On", 54, 20, "default")
    allOnBtn:SetPoint("RIGHT", allOffBtn, "LEFT", -6, 0)

    panel.WarningChecks = {}

    local function SetAllWarnings(enabled)
        local mapChanged = false
        for _, group in ipairs(WARNING_TOGGLES) do
            for _, def in ipairs(group.items) do
                ns.DB.SetSetting(def.key, enabled)
                local cb = panel.WarningChecks[def.key]
                if cb then
                    cb:SetChecked(enabled)
                end
                if def.isWorldMap then
                    mapChanged = true
                end
            end
        end
        if mapChanged then
            NotifyWorldMapSettingChanged()
        end
    end

    allOnBtn:SetScript("OnClick", function() SetAllWarnings(true) end)
    allOffBtn:SetScript("OnClick", function() SetAllWarnings(false) end)

    local divider = alertsCard:CreateTexture(nil, "ARTWORK")
    divider:SetHeight(1)
    divider:SetPoint("TOPLEFT", 14, -220)
    divider:SetPoint("TOPRIGHT", -14, -220)
    divider:SetColorTexture(Theme.Colors.SlateBorder[1], Theme.Colors.SlateBorder[2], Theme.Colors.SlateBorder[3], 0.9)

    for _, group in ipairs(WARNING_TOGGLES) do
        local subHdr = alertsCard:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        subHdr:SetPoint("TOPLEFT", 14, group.headerY)
        subHdr:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
        subHdr:SetText(group.section)

        for _, def in ipairs(group.items) do
            local cb = Theme.CreateCheckBox(alertsCard, def.label, function(checked)
                ns.DB.SetSetting(def.key, checked)
                if def.isWorldMap then
                    NotifyWorldMapSettingChanged()
                end
            end)
            cb:SetWidth(410)
            cb:SetPoint("TOPLEFT", 14, def.y)
            AttachSettingTooltip(cb, def.label, def.tooltip)
            panel.WarningChecks[def.key] = cb
        end
    end

    panel.ShowWorldMapPinsCheck = panel.WarningChecks.showWorldMapPins
    panel.AlertGuildCheck = panel.WarningChecks.alertOnGuildMembers

    local pinAgeGroup = CreateFrame("Frame", nil, alertsCard)
    pinAgeGroup:SetSize(386, 42)
    pinAgeGroup:SetPoint("TOPLEFT", 38, -374)
    panel.MapPinAgeGroup = pinAgeGroup

    local pinAgeLbl = pinAgeGroup:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    pinAgeLbl:SetPoint("TOPLEFT", 0, 0)
    pinAgeLbl:SetText("Hide Map Pins Older Than:")

    local pinAgeOptions = {
        { val = 1,  label = "1d",    width = 54 },
        { val = 3,  label = "3d",    width = 54 },
        { val = 7,  label = "7d",    width = 54 },
        { val = 30, label = "30d",   width = 54 },
        { val = 0,  label = "Never", width = 60 },
    }
    panel.MapPinAgePills = {}
    local prevPinAge
    for _, opt in ipairs(pinAgeOptions) do
        local pp = Theme.CreatePill(pinAgeGroup, opt.label, function()
            ns.DB.SetSetting("worldMapPinMaxAgeDays", opt.val)
        end)
        pp:SetWidth(opt.width)
        if prevPinAge then
            pp:SetPoint("LEFT", prevPinAge, "RIGHT", 8, 0)
        else
            pp:SetPoint("TOPLEFT", 0, -18)
        end
        AttachSettingTooltip(
            pp,
            "Hide Old World Map Pins",
            "Hides World PvP kill and death markers older than the selected age from the World Map (default: 7 days). Choose Never to show all markers. Does not delete PvP History."
        )
        panel.MapPinAgePills[opt.val] = pp
        prevPinAge = pp
    end

    local alertsNote = alertsCard:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    alertsNote:SetPoint("BOTTOMLEFT", 14, 12)
    alertsNote:SetText("Disabling pop-ups does not stop PvP history tracking.")
end

local function RefreshSettingsTab()
    local panel = tabPanels[3]
    if not panel then return end
    panel.PartnerBox:SetText(ns.DB.GetSetting("partnerName") or "")
    panel.MuteHubCheck:SetChecked(ns.DB.GetSetting("muteNeutralHubs"))
    panel.AutoAddKillerCheck:SetChecked(ns.DB.GetSetting("autoAddKiller"))
    if panel.WarningChecks then
        for key, cb in pairs(panel.WarningChecks) do
            cb:SetChecked(ns.DB.GetSetting(key) ~= false)
        end
    end
    local thresh = tonumber(ns.DB.GetSetting("autoGuildThreshold"))
    if thresh == nil then thresh = 3 end
    if panel.GuildThresholdPills then
        for v, pill in pairs(panel.GuildThresholdPills) do
            pill:SetActive(v == thresh)
        end
    end
    if panel.MainScaleSlider then
        panel.MainScaleSlider:SetValue(ns.DB.GetSetting("mainWindowScale") or 1.0)
    end
    UpdateMapPinAgeControls(panel)
    panel.HudSlider:SetValue(ns.DB.GetSetting("hudScale") or 1.0)

    local sKey = ns.DB.GetSetting("soundKey") or "RAID_WARNING"
    for _, opt in ipairs(ns.SOUND_OPTIONS) do
        if opt.key == sKey then
            panel.SoundDropBtn.Text:SetText(opt.label)
            break
        end
    end
end

local function SelectTab(idx)
    if soundMenuFrame then soundMenuFrame:Hide() end
    currentTab = idx
    for i, btn in ipairs(tabButtons) do
        btn:SetActive(i == idx)
        tabPanels[i]:SetShown(i == idx)
    end
    if idx == 1 then RefreshTargetsTab()
    elseif idx == 2 then RefreshHistoryTab()
    elseif idx == 3 then RefreshSettingsTab()
    end
end

local function BuildMainWindow()
    if mainFrame then return mainFrame end

    mainFrame = Theme.CreatePanel(UIParent, MAIN_W, MAIN_H, Theme.Colors.Obsidian, Theme.Colors.SlateBorder)
    mainFrame:SetFrameStrata("HIGH")
    mainFrame:SetToplevel(true)
    mainFrame:SetClampedToScreen(true)
    mainFrame:EnableMouse(true)
    mainFrame:SetMovable(true)
    mainFrame:RegisterForDrag("LeftButton")
    mainFrame:SetScript("OnDragStart", mainFrame.StartMoving)
    mainFrame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SaveMainWindowPos()
    end)
    mainFrame:SetScript("OnHide", function()
        if soundMenuFrame then soundMenuFrame:Hide() end
    end)

    local savedScale = (ns.DB and ns.DB.GetSetting("mainWindowScale")) or 1.0
    mainFrame:SetScale(savedScale)

    local savedPos = ns.DB and ns.DB.GetSetting("mainWindowPos")
    if type(savedPos) == "table" and savedPos.point and savedPos.relativePoint and type(savedPos.x) == "number" and type(savedPos.y) == "number" then
        mainFrame:SetPoint(savedPos.point, UIParent, savedPos.relativePoint, savedPos.x, savedPos.y)
    else
        mainFrame:SetPoint("CENTER")
    end

    mainFrame:Hide()
    table.insert(UISpecialFrames, "PVPAEMainFrame")
    -- Assign global name only for UISpecialFrames Esc-close support
    _G["PVPAEMainFrame"] = mainFrame

    -- Header Bar
    local header = Theme.CreatePanel(mainFrame, MAIN_W, 44, Theme.Colors.ObsidianDark, Theme.Colors.SlateBorder)
    header:SetPoint("TOPLEFT", 0, 0)
    header:SetPoint("TOPRIGHT", 0, 0)

    local title = header:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("LEFT", 14, 0)
    title:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    title:SetText("PVPAE")

    -- Live Partner Sync Pill
    local syncPill = Theme.CreatePanel(header, 250, 24, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
    syncPill:SetPoint("LEFT", title, "RIGHT", 16, 0)
    syncDot = syncPill:CreateTexture(nil, "OVERLAY")
    syncDot:SetSize(8, 8)
    syncDot:SetPoint("LEFT", 8, 0)
    syncLabel = syncPill:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    syncLabel:SetPoint("LEFT", syncDot, "RIGHT", 6, 0)
    syncLabel:SetPoint("RIGHT", -6, 0)
    syncLabel:SetJustifyH("LEFT")

    local closeBtn = Theme.CreateButton(header, "X", 26, 24, "crimson")
    closeBtn:SetPoint("RIGHT", -10, 0)
    closeBtn:SetScript("OnClick", function() mainFrame:Hide() end)

    local addBtn = Theme.CreateButton(header, "+ Add Target", 104, 24, "emerald")
    addBtn:SetPoint("RIGHT", closeBtn, "LEFT", -6, 0)
    addBtn:SetScript("OnClick", function() UI.OpenQuickAddModal() end)

    local syncBtn = Theme.CreateButton(header, "Sync Now", 84, 24, "default")
    syncBtn:SetPoint("RIGHT", addBtn, "LEFT", -6, 0)
    syncBtn:SetScript("OnClick", function() ns.Fire("SYNC_REQUEST_NOW") end)

    -- Tab Bar (3 tabs * 292 + 2 * 8 = 892 = MAIN_INNER_W)
    local tabNames = { "KOS Targets", "PvP History", "Sync & Settings" }
    local tabW = 292
    for i, name in ipairs(tabNames) do
        local tb = Theme.CreatePill(mainFrame, name, function() SelectTab(i) end)
        tb:SetHeight(26)
        tb:SetWidth(tabW)
        tb:SetPoint("TOPLEFT", MAIN_PAD + (i - 1) * (tabW + 8), -52)
        tabButtons[i] = tb

        local p = CreateFrame("Frame", nil, mainFrame)
        p:SetPoint("TOPLEFT", MAIN_PAD, -84)
        p:SetPoint("BOTTOMRIGHT", -MAIN_PAD, MAIN_PAD)
        p:Hide()
        tabPanels[i] = p
    end

    -- Tab 1 Controls: Sub-view toggle pill bar (Players | Guilds (N)) + Add Guild button
    local p1 = tabPanels[1]
    local playersViewPill = Theme.CreatePill(p1, "Players", function()
        currentTargetsSubView = "PLAYERS"
        RefreshTargetsTab(true)
    end)
    playersViewPill:SetWidth(76)
    playersViewPill:SetPoint("TOPLEFT", 0, 0)
    p1.PlayersViewPill = playersViewPill

    local guildsViewPill = Theme.CreatePill(p1, "Guilds (0)", function()
        currentTargetsSubView = "GUILDS"
        RefreshTargetsTab(true)
    end)
    guildsViewPill:SetWidth(84)
    guildsViewPill:SetPoint("LEFT", playersViewPill, "RIGHT", 6, 0)
    p1.GuildsViewPill = guildsViewPill

    local addGuildBtn = Theme.CreateButton(p1, "+ Add Guild", 100, 22, "emerald")
    addGuildBtn:SetPoint("TOPRIGHT", 0, 0)
    addGuildBtn:SetScript("OnClick", function() UI.OpenGuildModal() end)
    addGuildBtn:Hide()
    p1.AddGuildBtn = addGuildBtn

    local playerControls = CreateFrame("Frame", nil, p1)
    playerControls:SetPoint("TOPLEFT", 0, -30)
    playerControls:SetPoint("TOPRIGHT", 0, -30)
    playerControls:SetHeight(24)
    p1.PlayerControls = playerControls

    local filters = {
        { key = "ALL", label = "All" },
        { key = "RECENT", label = "Nearby/Recent" },
        { key = "NEMESIS", label = "Arch-Nemesis" },
    }
    local filterPills = {}
    local prevPill
    for i = #filters, 1, -1 do
        local fInfo = filters[i]
        local fp = Theme.CreatePill(playerControls, fInfo.label, function()
            currentFilter = fInfo.key
            for k, pill in pairs(filterPills) do
                pill:SetActive(k == currentFilter)
            end
            RefreshTargetsTab(true)
        end)
        if prevPill then
            fp:SetPoint("RIGHT", prevPill, "LEFT", -6, 0)
        else
            fp:SetPoint("TOPRIGHT", 0, 0)
        end
        fp:SetActive(fInfo.key == currentFilter)
        filterPills[fInfo.key] = fp
        prevPill = fp
    end

    local searchBox = Theme.CreateEditBox(playerControls, 220, 24, "Search name, guild, reason...")
    searchBox:SetPoint("TOPLEFT", 0, 0)
    searchBox:SetPoint("RIGHT", prevPill, "LEFT", -12, 0)
    searchBox:SetScript("OnTextChanged", function(self)
        if self.Placeholder then self.Placeholder:SetShown(self:GetText() == "") end
        searchQuery = self:GetText() or ""
        RefreshTargetsTab(true)
    end)

    p1.Scroll = Theme.CreateScrollFrame(p1)
    p1.Scroll:SetPoint("TOPLEFT", 0, -60)
    p1.Scroll:SetPoint("BOTTOMRIGHT", 0, 0)
    p1.Scroll.Content:SetWidth(MAIN_SCROLL_W)

    -- Tab 2 Controls & Scroll (PvP History)
    local p2 = tabPanels[2]
    local statsViewPill = Theme.CreatePill(p2, "Stats & Matchups", function()
        currentHistorySubView = "STATS"
        RefreshHistoryTab(true)
    end)
    statsViewPill:SetWidth(116)
    statsViewPill:SetPoint("TOPLEFT", 0, 0)
    p2.StatsViewPill = statsViewPill

    local feedViewPill = Theme.CreatePill(p2, "Event Feed", function()
        currentHistorySubView = "FEED"
        RefreshHistoryTab(true)
    end)
    feedViewPill:SetWidth(88)
    feedViewPill:SetPoint("LEFT", statsViewPill, "RIGHT", 6, 0)
    p2.FeedViewPill = feedViewPill

    local scopeDefs = {
        { key = "partner", label = "Partner" },
        { key = "self",    label = "Mine" },
        { key = "all",     label = "All" },
    }
    p2.ScopePills = {}
    local prevScope
    for _, sc in ipairs(scopeDefs) do
        local sp = Theme.CreatePill(p2, sc.label, function()
            currentHistoryScope = sc.key
            wipe(expandedSightingGroups)
            RefreshHistoryTab(true)
        end)
        if prevScope then
            sp:SetPoint("RIGHT", prevScope, "LEFT", -6, 0)
        else
            sp:SetPoint("TOPRIGHT", 0, 0)
        end
        p2.ScopePills[sc.key] = sp
        prevScope = sp
    end

    local feedControls = CreateFrame("Frame", nil, p2)
    feedControls:SetPoint("TOPLEFT", 0, -28)
    feedControls:SetPoint("TOPRIGHT", 0, -28)
    feedControls:SetHeight(24)
    p2.FeedControls = feedControls

    local feedFilterDefs = {
        { key = "ALL",      label = "All" },
        { key = "KILL",     label = "Kills" },
        { key = "DEATH",    label = "Deaths" },
        { key = "SIGHTING", label = "KOS Sightings" },
    }
    p2.FeedFilterPills = {}
    local prevFeedFilter
    for _, ff in ipairs(feedFilterDefs) do
        local fp = Theme.CreatePill(feedControls, ff.label, function()
            currentFeedFilter = ff.key
            wipe(expandedSightingGroups)
            RefreshHistoryTab(true)
        end)
        if prevFeedFilter then
            fp:SetPoint("LEFT", prevFeedFilter, "RIGHT", 6, 0)
        else
            fp:SetPoint("TOPLEFT", 0, 0)
        end
        p2.FeedFilterPills[ff.key] = fp
        prevFeedFilter = fp
    end

    local clearHistBtn = Theme.CreateButton(feedControls, "Clear History", 98, 22, "crimson")
    clearHistBtn:SetPoint("TOPRIGHT", 0, 0)
    clearHistBtn.pendingConfirm = false
    clearHistBtn:SetScript("OnClick", function(self)
        if not self.pendingConfirm then
            self.pendingConfirm = true
            self.Text:SetText("Sure?")
            if self.confirmTimer then self.confirmTimer:Cancel() end
            self.confirmTimer = C_Timer.NewTimer(3, function()
                self.pendingConfirm = false
                if self.Text then
                    self.Text:SetText("Clear History")
                end
            end)
        else
            if self.confirmTimer then self.confirmTimer:Cancel() end
            self.pendingConfirm = false
            self.Text:SetText("Clear History")
            ns.DB.ClearPvPHistory()
        end
    end)

    local clearSightingsBtn = Theme.CreateButton(feedControls, "Clear Sightings", 104, 22, "default")
    clearSightingsBtn:SetPoint("RIGHT", clearHistBtn, "LEFT", -6, 0)
    clearSightingsBtn:SetScript("OnClick", function()
        ns.DB.ClearAllIntel()
    end)

    p2.Scroll = Theme.CreateScrollFrame(p2)
    p2.Scroll:SetPoint("TOPLEFT", 0, -30)
    p2.Scroll:SetPoint("BOTTOMRIGHT", 0, 0)
    p2.Scroll.Content:SetWidth(MAIN_SCROLL_W)

    -- Tab 3 Settings
    BuildSettingsTab(tabPanels[3])

    RefreshSyncPill()
    SelectTab(1)
    return mainFrame
end

-- Minimap Button (uses GetMinimapShape, no LibDBIcon)
local function UpdateMinimapPos(btn)
    local angle = math.rad((ns.DB and ns.DB.GetSetting("minimapAngle")) or 225)
    local radius = 80
    local x = math.cos(angle) * radius
    local y = math.sin(angle) * radius
    local shape = GetMinimapShape and GetMinimapShape() or "ROUND"
    if shape == "SQUARE" then
        x = math.max(-80, math.min(80, x * 1.1))
        y = math.max(-80, math.min(80, y * 1.1))
    end
    btn:ClearAllPoints()
    btn:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

local function CreateMinimapButton()
    if minimapBtn or not Minimap then return end
    minimapBtn = CreateFrame("Button", "PVPAEMinimapButton", Minimap)
    minimapBtn:SetSize(31, 31)
    minimapBtn:SetFrameStrata("MEDIUM")
    minimapBtn:SetFrameLevel(8)
    minimapBtn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local bg = minimapBtn:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(20, 20)
    bg:SetPoint("CENTER", 0, 0)
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

    local icon = minimapBtn:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetPoint("CENTER", 0, 1)
    icon:SetTexture("Interface\\Icons\\Ability_Hunter_SniperShot")
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    local border = minimapBtn:CreateTexture(nil, "OVERLAY")
    border:SetSize(52, 52)
    border:SetPoint("TOPLEFT", 0, 0)
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    minimapBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    minimapBtn:RegisterForDrag("LeftButton")
    minimapBtn:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            cx, cy = cx / scale, cy / scale
            local deg = math.deg(math.atan2(cy - my, cx - mx))
            ns.DB.SetSetting("minimapAngle", deg)
            UpdateMinimapPos(self)
        end)
    end)
    minimapBtn:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    minimapBtn:SetScript("OnClick", function(_, button)
        if button == "RightButton" then
            ns.Fire("SYNC_REQUEST_NOW")
        else
            ns.Fire("UI_TOGGLE_MAIN")
        end
    end)
    minimapBtn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("PVPAE Tactical Intel", Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3])
        local state, partner = ns.Sync.GetStatus()
        GameTooltip:AddDoubleLine("Partner Sync:", partner ~= "" and (partner .. " (" .. FormatSyncStateLabel(state) .. ")") or "Unconfigured", 0.7, 0.7, 0.7, 1, 1, 1)
        GameTooltip:AddDoubleLine("Active KOS:", tostring(ns.DB.GetActiveTargetCount()), 0.7, 0.7, 0.7, 1, 1, 1)
        GameTooltip:AddLine("Left-Click: Toggle Window | Right-Click: Sync", 0.5, 0.5, 0.5)
        GameTooltip:Show()
    end)
    minimapBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

    UpdateMinimapPos(minimapBtn)
end

-- Addon Compartment Registration
local function RegisterCompartment()
    if AddonCompartmentFrame and AddonCompartmentFrame.RegisterAddon then
        AddonCompartmentFrame:RegisterAddon({
            text = "PVPAE",
            icon = "Interface\\Icons\\Ability_Hunter_SniperShot",
            notCheckable = true,
            func = function()
                ns.Fire("UI_TOGGLE_MAIN")
            end,
            funcOnEnter = function(menuButton)
                if not menuButton or not menuButton.GetObjectType then return end
                GameTooltip:SetOwner(menuButton, "ANCHOR_LEFT")
                GameTooltip:AddLine("PVPAE", Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3])
                local state, partner = ns.Sync.GetStatus()
                GameTooltip:AddDoubleLine("Partner:", partner ~= "" and (partner .. " (" .. FormatSyncStateLabel(state) .. ")") or "None", 0.7, 0.7, 0.7, 1, 1, 1)
                GameTooltip:AddDoubleLine("KOS Targets:", tostring(ns.DB.GetActiveTargetCount()), 0.7, 0.7, 0.7, 1, 1, 1)
                GameTooltip:Show()
            end,
            funcOnLeave = function()
                GameTooltip:Hide()
            end,
        })
    end
end

-- Unit Right-Click Context Menu (12.0 Menu.ModifyMenu)
local function RegisterUnitContextMenu()
    if not Menu or not Menu.ModifyMenu then return end

    local function AddKosMenuEntry(owner, rootDescription, contextData)
        if IsInInstance() then return end
        local unit = contextData and contextData.unit
        if not unit or ns.IsSecret(unit) then return end
        local info = ns.GetSafeUnitInfo(unit)
        if not info or not info.isPlayer then return end

        rootDescription:CreateDivider()
        local existing = ns.DB and ns.DB.GetTarget(info.guid, info.normName, false)
        if existing then
            rootDescription:CreateButton("Remove from PVPAE KOS", function()
                ns.DB.DeleteTarget(info.guid, info.normName, false)
                ns.Print("Removed " .. info.name .. " from KOS list.")
            end)
        else
            rootDescription:CreateButton("Add to PVPAE KOS", function()
                UI.OpenQuickAddModal({
                    guid = info.guid,
                    name = info.name,
                    class = info.class,
                    guild = info.guild,
                    tier = 2,
                    reason = "",
                })
            end)
        end

        if info.guild and info.guild ~= "" then
            local existingGuild = ns.DB and ns.DB.GetGuild(info.guild, false)
            if existingGuild then
                rootDescription:CreateButton("Remove guild from PVPAE KOS", function()
                    ns.DB.DeleteGuild(info.guild, false)
                    ns.Print("Removed guild <" .. info.guild .. "> from KOS list.")
                end)
            else
                rootDescription:CreateButton("Add guild to PVPAE KOS", function()
                    UI.OpenGuildModal({
                        name = info.guild,
                        tier = 2,
                        reason = "",
                    })
                end)
            end
        end
    end

    Menu.ModifyMenu("MENU_UNIT_PLAYER", AddKosMenuEntry)
    Menu.ModifyMenu("MENU_UNIT_ENEMY_PLAYER", AddKosMenuEntry)
    Menu.ModifyMenu("MENU_UNIT_TARGET", AddKosMenuEntry)
end

-- Event Subscriptions
ns.On("PLAYER_LOGIN", function()
    BuildMainWindow()
    CreateMinimapButton()
    RegisterCompartment()
    RegisterUnitContextMenu()
end)

ns.On("UI_TOGGLE_MAIN", function()
    local f = BuildMainWindow()
    if f:IsShown() then
        f:Hide()
    else
        ApplyMainWindowScale((ns.DB and ns.DB.GetSetting("mainWindowScale")) or 1.0)
        RefreshSyncPill()
        f:Show()
        SelectTab(currentTab)
    end
end)

ns.On("UI_OPEN_QUICK_ADD", function(arg)
    UI.OpenQuickAddModal(arg)
end)

ns.On("UI_OPEN_GUILD_MODAL", function(arg)
    UI.OpenGuildModal(arg)
end)

local function RefreshIfVisible()
    if mainFrame and mainFrame:IsShown() then
        RefreshSyncPill()
        SelectTab(currentTab)
    end
end

ns.On("TARGET_UPDATED", RefreshIfVisible)
ns.On("TARGET_DELETED", RefreshIfVisible)
ns.On("TARGET_MERGED", RefreshIfVisible)
ns.On("GUILD_UPDATED", RefreshIfVisible)
ns.On("GUILD_DELETED", RefreshIfVisible)
ns.On("GUILD_MERGED", RefreshIfVisible)
ns.On("SIGHTING_ADDED", RefreshIfVisible)
ns.On("INTEL_CLEARED", function()
    wipe(expandedSightingGroups)
    RefreshIfVisible()
end)
ns.On("PVP_EVENT_ADDED", RefreshIfVisible)
ns.On("PVP_HISTORY_CHANGED", RefreshIfVisible)
ns.On("SETTING_CHANGED", function(key, val)
    if key == "autoGuildThreshold" or key == "alertOnGuildMembers" then
        RefreshIfVisible()
    elseif key == "worldMapPinMaxAgeDays" then
        if tabPanels[3] then
            UpdateMapPinAgeControls(tabPanels[3])
        end
    elseif key == "mainWindowScale" then
        ApplyMainWindowScale(val)
        if tabPanels[3] and tabPanels[3].MainScaleSlider then
            tabPanels[3].MainScaleSlider:SetValue(val)
        end
    end
end)
ns.On("MAP_SETTINGS_CHANGED", function()
    if tabPanels[3] and tabPanels[3].ShowWorldMapPinsCheck then
        tabPanels[3].ShowWorldMapPinsCheck:SetChecked(ns.DB.GetSetting("showWorldMapPins") ~= false)
    end
    if tabPanels[3] then
        UpdateMapPinAgeControls(tabPanels[3])
    end
end)
ns.On("SYNC_STATUS_CHANGED", function()
    if mainFrame and mainFrame:IsShown() then
        RefreshSyncPill()
    end
end)
