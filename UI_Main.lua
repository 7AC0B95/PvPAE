local addonName, ns = ...

local Theme = ns.Theme
local UI = {}
ns.UI = UI

local mainFrame
local modalFrame
local guildModalFrame
local minimapBtn
local currentTab = 1
local currentTargetsSubView = "PLAYERS"
local currentFilter = "ALL"
local searchQuery = ""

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
            nameFs:SetPoint("RIGHT", tierPill, "LEFT", -8, 0)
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

            local memberCount = ns.DB.GetGuildKOSMemberCount(rec.normName)
            local countFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            countFs:SetPoint("RIGHT", row, "RIGHT", -120, 0)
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
            nameFs:SetPoint("RIGHT", row, "RIGHT", -240, 0)
            nameFs:SetJustifyH("LEFT")
            nameFs:SetWordWrap(false)
            if nameFs.SetMaxLines then nameFs:SetMaxLines(1) end
            nameFs:SetTextColor(Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], 1)
            nameFs:SetText("<" .. entry.name .. ">")

            local cntFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            cntFs:SetPoint("RIGHT", row, "RIGHT", -132, 0)
            cntFs:SetJustifyH("RIGHT")
            cntFs:SetText(string.format("%d KOS Members", entry.kosMemberCount))

            local promoteBtn = Theme.CreateButton(row, "Promote to KOS", 114, 22, "gold")
            promoteBtn:SetPoint("RIGHT", -10, 0)
            promoteBtn:SetScript("OnClick", function()
                UI.OpenGuildModal({
                    name = entry.name,
                    tier = 2,
                    reason = string.format("Guilt by Association (%d KOS members)", entry.kosMemberCount),
                })
            end)

            yOffset = yOffset + rowH
        end
    end

    return yOffset
end

local function RefreshTargetsTab()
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

    if not isPlayers then
        local yOffset = RefreshGuildsSubView(content)
        content:SetHeight(math.max(1, yOffset))
        panel.Scroll.UpdateScroll()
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
        tierPill:SetPoint("TOPRIGHT", row, "TOPRIGHT", -280, -7)

        local r, g, b = Theme.GetClassColor(rec.class)
        local nameFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        nameFs:SetPoint("TOPLEFT", row, "TOPLEFT", 50, -8)
        nameFs:SetPoint("RIGHT", tierPill, "LEFT", -8, 0)
        nameFs:SetJustifyH("LEFT")
        nameFs:SetWordWrap(false)
        if nameFs.SetMaxLines then nameFs:SetMaxLines(1) end
        nameFs:SetTextColor(r, g, b, 1)
        nameFs:SetText(rec.name)

        local hasGuild = (rec.guild and rec.guild ~= "")
        if hasGuild then
            local guildFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            guildFs:SetPoint("TOPLEFT", row, "TOPLEFT", 50, -25)
            guildFs:SetPoint("RIGHT", row, "RIGHT", -280, 0)
            guildFs:SetJustifyH("LEFT")
            guildFs:SetWordWrap(false)
            if guildFs.SetMaxLines then guildFs:SetMaxLines(1) end
            guildFs:SetTextColor(0.55, 0.59, 0.65, 1)
            guildFs:SetText("<" .. rec.guild .. ">")
        end

        local reasonFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        reasonFs:SetPoint("TOPLEFT", row, "TOPLEFT", 50, hasGuild and -41 or -28)
        reasonFs:SetPoint("RIGHT", row, "RIGHT", -280, 0)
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

        local statsFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        statsFs:SetPoint("RIGHT", row, "RIGHT", -120, 8)
        statsFs:SetJustifyH("RIGHT")
        statsFs:SetTextColor(Theme.Colors.TextPrimary[1], Theme.Colors.TextPrimary[2], Theme.Colors.TextPrimary[3], 1)
        statsFs:SetText(string.format("You: %d-%d | Partner: %d-%d", kSelf, dSelf, kPart, dPart))

        local assocFs = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        assocFs:SetPoint("RIGHT", row, "RIGHT", -120, -8)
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

        yOffset = yOffset + rowH
    end

    if #filtered == 0 then
        local empty = content:CreateFontString(nil, "OVERLAY", "GameFontDisable")
        empty:SetPoint("TOP", 0, -40)
        empty:SetText("No KOS targets match the current filter.")
        yOffset = 100
    end

    content:SetHeight(math.max(1, yOffset))
    panel.Scroll.UpdateScroll()
end

-- Tab 2: Live Radar & Intel
local function RefreshRadarTab()
    local panel = tabPanels[2]
    if not panel or not panel.Scroll then return end
    local content = panel.Scroll.Content
    ClearRows(content)

    local sightings = ns.DB.GetSightings(true)

    local yOffset = 0
    local rowH = 54
    for _, s in ipairs(sightings) do
        local border = s.packDetected and Theme.Colors.Crimson or Theme.Colors.SlateBorder
        local row = Theme.CreatePanel(content, 100, rowH - 4, Theme.Colors.ObsidianRow, border)
        row:SetPoint("TOPLEFT", 0, -yOffset)
        row:SetPoint("TOPRIGHT", 0, -yOffset)

        local icon = row:CreateTexture(nil, "ARTWORK")
        icon:SetSize(28, 28)
        icon:SetPoint("LEFT", 10, 0)
        Theme.SetClassIcon(icon, s.class)

        local r, g, b = Theme.GetClassColor(s.class)
        local titleFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        titleFs:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, 4)
        titleFs:SetTextColor(r, g, b, 1)
        local packTag = s.packDetected and ("  |cffe03d40[PACK x" .. (s.packCount or 2) .. "]|r") or ""
        local guildTag = s.isGuildKos and "  |cffd4af37[KOS GUILD]|r" or ""
        titleFs:SetText(string.format("%s (Lvl %d)%s%s", s.name or "Unknown", s.level or 0, guildTag, packTag))

        local locFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        locFs:SetPoint("BOTTOMLEFT", icon, "BOTTOMRIGHT", 10, -2)
        locFs:SetPoint("RIGHT", row, "RIGHT", -68, 0)
        locFs:SetJustifyH("LEFT")
        locFs:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
        locFs:SetText(string.format("%s - %s (%.1f, %.1f) | %s",
            s.zone or "?", s.subzone or "?", (s.x or 0) * 100, (s.y or 0) * 100, ns.FormatRelativeTime(s.timestamp)))

        local clrBtn = Theme.CreateButton(row, "Clear", 52, 22, "default")
        clrBtn:SetPoint("RIGHT", -10, 0)
        clrBtn:SetScript("OnClick", function()
            ns.DB.ClearPlayerIntel(s.guid, ns.NormalizeName(s.name))
        end)

        yOffset = yOffset + rowH
    end

    if #sightings == 0 then
        local empty = content:CreateFontString(nil, "OVERLAY", "GameFontDisable")
        empty:SetPoint("TOPLEFT", 8, -yOffset - 6)
        empty:SetText("No sightings recorded yet. Run /pvpae test to simulate.")
        yOffset = yOffset + 32
    end

    -- Contested Subzone Hotspots (7-Day Rolling)
    yOffset = yOffset + 12
    local hdr = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    hdr:SetPoint("TOPLEFT", 4, -yOffset)
    hdr:SetTextColor(Theme.Colors.Crimson[1], Theme.Colors.Crimson[2], Theme.Colors.Crimson[3], 1)
    hdr:SetText("Contested Subzone Hotspots (7-Day Rolling)")
    yOffset = yOffset + 22

    local hotspots = ns.DB.GetHotspots()
    if #hotspots == 0 then
        local none = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        none:SetPoint("TOPLEFT", 8, -yOffset)
        none:SetText("No hotspot activity recorded yet.")
        yOffset = yOffset + 26
    else
        for idx, h in ipairs(hotspots) do
            if idx > 15 then break end
            local row = Theme.CreatePanel(content, 100, 34, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
            row:SetPoint("TOPLEFT", 0, -yOffset)
            row:SetPoint("TOPRIGHT", 0, -yOffset)

            local lbl = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            lbl:SetPoint("LEFT", 12, 0)
            lbl:SetText(string.format("#%d  %s (%s)", idx, h.subzone or "Unknown", h.zone or ""))

            local cnt = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            cnt:SetPoint("RIGHT", -12, 0)
            cnt:SetTextColor(Theme.Colors.Crimson[1], Theme.Colors.Crimson[2], Theme.Colors.Crimson[3], 1)
            cnt:SetText(string.format("%d sightings (%s)", h.count or 0, ns.FormatRelativeTime(h.lastSeen)))

            yOffset = yOffset + 38
        end
    end

    content:SetHeight(math.max(1, yOffset))
    panel.Scroll.UpdateScroll()
end

-- Tab 3: Sync & Settings
local function BuildSettingsTab(panel)
    local pLbl = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    pLbl:SetPoint("TOPLEFT", 16, -16)
    pLbl:SetText("Sync Partner Character Name (First Last):")

    local partnerBox = Theme.CreateEditBox(panel, 220, 24, "e.g. Thrall Doomhammer")
    partnerBox:SetPoint("TOPLEFT", 16, -34)
    panel.PartnerBox = partnerBox

    local savePartnerBtn = Theme.CreateButton(panel, "Save Partner", 100, 24, "gold")
    savePartnerBtn:SetPoint("LEFT", partnerBox, "RIGHT", 8, 0)
    savePartnerBtn:SetScript("OnClick", function()
        local val = partnerBox:GetText():match("^%s*(.-)%s*$") or ""
        ns.DB.SetSetting("partnerName", val)
        RefreshSyncPill()
        ns.Print(val ~= "" and ("Sync partner set to: " .. val) or "Sync partner cleared.")
        if val ~= "" then
            ns.Fire("SYNC_REQUEST_NOW")
        end
    end)

    local muteHubCheck = Theme.CreateCheckBox(panel, "Auto-Mute Audio Alerts in Neutral Hubs / Sanctuaries", function(checked)
        ns.DB.SetSetting("muteNeutralHubs", checked)
    end)
    muteHubCheck:SetWidth(360)
    muteHubCheck:SetPoint("TOPLEFT", 16, -76)
    panel.MuteHubCheck = muteHubCheck

    local autoAddKillerCheck = Theme.CreateCheckBox(panel, "Auto-Add Killers to KOS on PvP Death (Skipping the dialog window)", function(checked)
        ns.DB.SetSetting("autoAddKiller", checked)
    end)
    autoAddKillerCheck:SetWidth(420)
    autoAddKillerCheck:SetPoint("TOPLEFT", 16, -104)
    panel.AutoAddKillerCheck = autoAddKillerCheck

    local showWorldMapPinsCheck = Theme.CreateCheckBox(panel, "Show PvP Event Icons on World Map", function(checked)
        ns.DB.SetSetting("showWorldMapPins", checked)
        ns.Fire("MAP_SETTINGS_CHANGED")
        local OM = _G.OpenMapAPI
        if OM and OM.major == 1 and OM.version and OM.version >= 5 and OM.RefreshMenuToggles then
            OM.RefreshMenuToggles()
        end
    end)
    showWorldMapPinsCheck:SetWidth(360)
    showWorldMapPinsCheck:SetPoint("TOPLEFT", 16, -132)
    panel.ShowWorldMapPinsCheck = showWorldMapPinsCheck

    local alertGuildCheck = Theme.CreateCheckBox(panel, "Show Alert Banner & Sound for Manual KOS Guild Members", function(checked)
        ns.DB.SetSetting("alertOnGuildMembers", checked)
    end)
    alertGuildCheck:SetWidth(420)
    alertGuildCheck:SetPoint("TOPLEFT", 16, -160)
    panel.AlertGuildCheck = alertGuildCheck

    local threshLbl = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    threshLbl:SetPoint("TOPLEFT", 16, -194)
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
        local tp = Theme.CreatePill(panel, opt.label, function()
            ns.DB.SetSetting("autoGuildThreshold", opt.val)
            for v, pill in pairs(panel.GuildThresholdPills) do
                pill:SetActive(v == opt.val)
            end
        end)
        tp:SetWidth(48)
        if prevThresh then
            tp:SetPoint("LEFT", prevThresh, "RIGHT", 6, 0)
        else
            tp:SetPoint("TOPLEFT", 16, -212)
        end
        panel.GuildThresholdPills[opt.val] = tp
        prevThresh = tp
    end

    local soundLbl = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    soundLbl:SetPoint("TOPLEFT", 16, -248)
    soundLbl:SetText("Alert Sound:")

    local soundDropBtn = Theme.CreateButton(panel, "Select Sound", 180, 24, "default")
    soundDropBtn:SetPoint("TOPLEFT", 16, -266)
    panel.SoundDropBtn = soundDropBtn

    local previewBtn = Theme.CreateButton(panel, "Preview", 80, 24, "gold")
    previewBtn:SetPoint("LEFT", soundDropBtn, "RIGHT", 8, 0)
    previewBtn:SetScript("OnClick", function()
        ns.PlayAlertSound(true)
    end)

    soundMenuFrame = Theme.CreatePanel(panel, 180, #ns.SOUND_OPTIONS * 24 + 8, Theme.Colors.ObsidianDark, Theme.Colors.Gold)
    soundMenuFrame:SetPoint("BOTTOMLEFT", soundDropBtn, "TOPLEFT", 0, 2)
    soundMenuFrame:SetFrameStrata("DIALOG")
    soundMenuFrame:Hide()

    for idx, opt in ipairs(ns.SOUND_OPTIONS) do
        local item = Theme.CreateButton(soundMenuFrame, opt.label, 172, 22, "default")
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

    local hudSlider = Theme.CreateSlider(panel, "Tactical HUD Scale", 0.70, 1.50, 0.05, function(val)
        ns.DB.SetSetting("hudScale", val)
    end)
    hudSlider:SetPoint("TOPLEFT", 16, -306)
    panel.HudSlider = hudSlider
end

local function RefreshSettingsTab()
    local panel = tabPanels[3]
    if not panel then return end
    panel.PartnerBox:SetText(ns.DB.GetSetting("partnerName") or "")
    panel.MuteHubCheck:SetChecked(ns.DB.GetSetting("muteNeutralHubs"))
    panel.AutoAddKillerCheck:SetChecked(ns.DB.GetSetting("autoAddKiller"))
    panel.ShowWorldMapPinsCheck:SetChecked(ns.DB.GetSetting("showWorldMapPins") ~= false)
    panel.AlertGuildCheck:SetChecked(ns.DB.GetSetting("alertOnGuildMembers") ~= false)
    local thresh = tonumber(ns.DB.GetSetting("autoGuildThreshold"))
    if thresh == nil then thresh = 3 end
    if panel.GuildThresholdPills then
        for v, pill in pairs(panel.GuildThresholdPills) do
            pill:SetActive(v == thresh)
        end
    end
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
    currentTab = idx
    for i, btn in ipairs(tabButtons) do
        btn:SetActive(i == idx)
        tabPanels[i]:SetShown(i == idx)
    end
    if idx == 1 then RefreshTargetsTab()
    elseif idx == 2 then RefreshRadarTab()
    elseif idx == 3 then RefreshSettingsTab()
    end
end

local function BuildMainWindow()
    if mainFrame then return mainFrame end

    mainFrame = Theme.CreatePanel(UIParent, 700, 480, Theme.Colors.Obsidian, Theme.Colors.SlateBorder)
    mainFrame:SetPoint("CENTER")
    mainFrame:SetFrameStrata("HIGH")
    mainFrame:SetToplevel(true)
    mainFrame:EnableMouse(true)
    mainFrame:SetMovable(true)
    mainFrame:RegisterForDrag("LeftButton")
    mainFrame:SetScript("OnDragStart", mainFrame.StartMoving)
    mainFrame:SetScript("OnDragStop", mainFrame.StopMovingOrSizing)
    mainFrame:Hide()
    table.insert(UISpecialFrames, "PVPAEMainFrame")
    -- Assign global name only for UISpecialFrames Esc-close support
    _G["PVPAEMainFrame"] = mainFrame

    -- Header Bar
    local header = Theme.CreatePanel(mainFrame, 700, 44, Theme.Colors.ObsidianDark, Theme.Colors.SlateBorder)
    header:SetPoint("TOPLEFT", 0, 0)
    header:SetPoint("TOPRIGHT", 0, 0)

    local title = header:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("LEFT", 14, 0)
    title:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    title:SetText("PVPAE")

    -- Live Partner Sync Pill
    local syncPill = Theme.CreatePanel(header, 210, 24, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)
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

    local addBtn = Theme.CreateButton(header, "+ Add Target", 98, 24, "emerald")
    addBtn:SetPoint("RIGHT", closeBtn, "LEFT", -6, 0)
    addBtn:SetScript("OnClick", function() UI.OpenQuickAddModal() end)

    local syncBtn = Theme.CreateButton(header, "Sync Now", 80, 24, "default")
    syncBtn:SetPoint("RIGHT", addBtn, "LEFT", -6, 0)
    syncBtn:SetScript("OnClick", function() ns.Fire("SYNC_REQUEST_NOW") end)

    -- Tab Bar
    local tabNames = { "KOS Targets", "Live Radar & Intel", "Sync & Settings" }
    for i, name in ipairs(tabNames) do
        local tb = Theme.CreatePill(mainFrame, name, function() SelectTab(i) end)
        tb:SetHeight(26)
        tb:SetWidth(216)
        tb:SetPoint("TOPLEFT", 14 + (i - 1) * 224, -52)
        tabButtons[i] = tb

        local p = CreateFrame("Frame", nil, mainFrame)
        p:SetPoint("TOPLEFT", 14, -84)
        p:SetPoint("BOTTOMRIGHT", -14, 14)
        p:Hide()
        tabPanels[i] = p
    end

    -- Tab 1 Controls: Sub-view toggle pill bar (Players | Guilds (N)) + Add Guild button
    local p1 = tabPanels[1]
    local playersViewPill = Theme.CreatePill(p1, "Players", function()
        currentTargetsSubView = "PLAYERS"
        RefreshTargetsTab()
    end)
    playersViewPill:SetWidth(76)
    playersViewPill:SetPoint("TOPLEFT", 0, 0)
    p1.PlayersViewPill = playersViewPill

    local guildsViewPill = Theme.CreatePill(p1, "Guilds (0)", function()
        currentTargetsSubView = "GUILDS"
        RefreshTargetsTab()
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

    local searchBox = Theme.CreateEditBox(playerControls, 220, 24, "Search name, guild, reason...")
    searchBox:SetPoint("TOPLEFT", 0, 0)
    searchBox:SetScript("OnTextChanged", function(self)
        if self.Placeholder then self.Placeholder:SetShown(self:GetText() == "") end
        searchQuery = self:GetText() or ""
        RefreshTargetsTab()
    end)

    local filters = {
        { key = "ALL", label = "All" },
        { key = "RECENT", label = "Nearby/Recent" },
        { key = "NEMESIS", label = "Arch-Nemesis" },
    }
    local filterPills = {}
    local prevPill
    for _, fInfo in ipairs(filters) do
        local fp = Theme.CreatePill(playerControls, fInfo.label, function()
            currentFilter = fInfo.key
            for k, pill in pairs(filterPills) do
                pill:SetActive(k == currentFilter)
            end
            RefreshTargetsTab()
        end)
        if prevPill then
            fp:SetPoint("LEFT", prevPill, "RIGHT", 6, 0)
        else
            fp:SetPoint("LEFT", searchBox, "RIGHT", 12, 0)
        end
        fp:SetActive(fInfo.key == currentFilter)
        filterPills[fInfo.key] = fp
        prevPill = fp
    end

    p1.Scroll = Theme.CreateScrollFrame(p1)
    p1.Scroll:SetPoint("TOPLEFT", 0, -60)
    p1.Scroll:SetPoint("BOTTOMRIGHT", 0, 0)

    -- Tab 2 Controls & Scroll
    local p2 = tabPanels[2]
    local clearAllBtn = Theme.CreateButton(p2, "Clear All Intel", 116, 22, "crimson")
    clearAllBtn:SetPoint("TOPRIGHT", 0, 0)
    clearAllBtn:SetScript("OnClick", function()
        ns.DB.ClearAllIntel()
    end)

    p2.Scroll = Theme.CreateScrollFrame(p2)
    p2.Scroll:SetPoint("TOPLEFT", 0, -28)
    p2.Scroll:SetPoint("BOTTOMRIGHT", 0, 0)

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
        local state, partner, ts = ns.Sync.GetStatus()
        GameTooltip:AddDoubleLine("Partner Sync:", partner ~= "" and (partner .. " (" .. state .. ")") or "Unconfigured", 0.7, 0.7, 0.7, 1, 1, 1)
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
                GameTooltip:AddDoubleLine("Partner:", partner ~= "" and (partner .. " (" .. state .. ")") or "None", 0.7, 0.7, 0.7, 1, 1, 1)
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
                rootDescription:CreateButton("Remove Guild <" .. info.guild .. "> from PVPAE KOS", function()
                    ns.DB.DeleteGuild(info.guild, false)
                    ns.Print("Removed guild <" .. info.guild .. "> from KOS list.")
                end)
            else
                rootDescription:CreateButton("Add Guild <" .. info.guild .. "> to PVPAE KOS", function()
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
        RefreshSyncPill()
        SelectTab(currentTab)
        f:Show()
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
ns.On("INTEL_CLEARED", RefreshIfVisible)
ns.On("SETTING_CHANGED", function(key)
    if key == "autoGuildThreshold" or key == "alertOnGuildMembers" then
        RefreshIfVisible()
    end
end)
ns.On("MAP_SETTINGS_CHANGED", function()
    if tabPanels[3] and tabPanels[3].ShowWorldMapPinsCheck then
        tabPanels[3].ShowWorldMapPinsCheck:SetChecked(ns.DB.GetSetting("showWorldMapPins") ~= false)
    end
end)
ns.On("SYNC_STATUS_CHANGED", function()
    if mainFrame and mainFrame:IsShown() then
        RefreshSyncPill()
    end
end)
