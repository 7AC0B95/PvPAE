local addonName, ns = ...

local Theme = ns.Theme

local alertBanner
local alertTimer
local lockOnBanner
local lockOnTimer
local bloodDebtToast
local bloodDebtTimer
local npPreviewFrame
local targetKosOverlay
local ALERT_GLOBAL_COOLDOWN = 60          -- 1 minute global cooldown (local, partner, or different KOS player)
local SNOOZE_FIRST_DURATION = 5 * 60      -- 5 minutes on first snooze
local SNOOZE_SECOND_DURATION = 10 * 60    -- 10 minutes when snoozed a second time
local SNOOZE_ESCALATION_WINDOW = 15 * 60  -- Reset back to 5m if >15 min pass after previous snooze expires

local alertCooldownUntil = 0
local snoozeUntil = 0
local snoozeLevel = 0
local snoozeEscalationUntil = 0
local pendingHideBanner = false

local function IsKosAlertSuppressed(now)
    now = now or GetTime()
    return now < alertCooldownUntil or now < snoozeUntil
end

local function GetNextSnoozeInfo(now)
    now = now or GetTime()
    if snoozeLevel >= 1 and now <= snoozeEscalationUntil then
        return SNOOZE_SECOND_DURATION, 2
    end
    return SNOOZE_FIRST_DURATION, 1
end

local function HideAlertBannerSafely()
    if alertTimer then
        alertTimer:Cancel()
        alertTimer = nil
    end
    if not alertBanner then return end
    alertBanner:SetScript("OnUpdate", nil)
    if alertBanner.SnoozeBtn and GameTooltip:GetOwner() == alertBanner.SnoozeBtn then
        GameTooltip:Hide()
    end
    if InCombatLockdown() then
        pendingHideBanner = true
        alertBanner:SetAlpha(0)
    else
        pendingHideBanner = false
        alertBanner:Hide()
    end
end

local function SnoozeKosAlerts()
    local now = GetTime()
    local dur = alertBanner and alertBanner.nextSnoozeDuration
    local level = alertBanner and alertBanner.nextSnoozeLevel
    if not dur or not level then
        dur, level = GetNextSnoozeInfo(now)
    end
    snoozeLevel = level
    snoozeUntil = now + dur
    snoozeEscalationUntil = snoozeUntil + SNOOZE_ESCALATION_WINDOW
    HideAlertBannerSafely()
    ns.Print(string.format("KOS pop-over alerts snoozed for %d minutes (/pvpae unsnooze to resume).", math.floor(dur / 60 + 0.5)))
end

local function ClearSnooze()
    local wasSnoozed = (GetTime() < snoozeUntil)
    snoozeUntil = 0
    snoozeLevel = 0
    snoozeEscalationUntil = 0
    alertCooldownUntil = 0
    return wasSnoozed
end

ns.Alerts = {
    IsKosAlertSuppressed = IsKosAlertSuppressed,
    GetSnoozeRemaining = function()
        local rem = snoozeUntil - GetTime()
        return rem > 0 and rem or 0
    end,
    ClearSnooze = ClearSnooze,
}

local HUD_BASE_SCALE = 0.93 -- 100% in settings == 93% of the original size
local function GetHudScale()
    return ((ns.DB and ns.DB.GetSetting("hudScale")) or 1.0) * HUD_BASE_SCALE
end

local function IsOverlayEnabled(key)
    return not ns.DB or ns.DB.GetSetting(key) ~= false
end

-- 1. Wingman & Sighting Alert Banner
local function EnsureAlertBanner()
    if alertBanner then return alertBanner end

    alertBanner = CreateFrame("Button", nil, UIParent, "SecureActionButtonTemplate,BackdropTemplate")
    alertBanner:SetSize(440, 94)
    Theme.ApplyBackdrop(alertBanner, Theme.Colors.ObsidianDark, Theme.Colors.Crimson)
    alertBanner:SetPoint("TOP", 0, -120)
    alertBanner:SetFrameStrata("HIGH")
    alertBanner:EnableMouse(true)
    alertBanner:SetMovable(true)
    alertBanner:RegisterForDrag("LeftButton")
    alertBanner:SetScript("OnDragStart", alertBanner.StartMoving)
    alertBanner:SetScript("OnDragStop", alertBanner.StopMovingOrSizing)
    alertBanner:RegisterForClicks("AnyUp", "AnyDown")
    alertBanner:SetAttribute("type", "macro")
    alertBanner:SetScale(GetHudScale())
    alertBanner:Hide()

    local icon = alertBanner:CreateTexture(nil, "ARTWORK")
    icon:SetSize(40, 40)
    icon:SetPoint("TOPLEFT", 12, -14)
    alertBanner.Icon = icon

    local closeBtn = Theme.CreateButton(alertBanner, "X", 20, 20, "default")
    closeBtn:SetPoint("TOPRIGHT", -10, -11)
    closeBtn:SetFrameLevel(alertBanner:GetFrameLevel() + 2)
    closeBtn:SetScript("OnClick", HideAlertBannerSafely)

    local tierPill = Theme.CreateTierPill(alertBanner, 3)
    tierPill:SetPoint("RIGHT", closeBtn, "LEFT", -6, 0)
    alertBanner.TierPill = tierPill

    local guildBadge = Theme.CreatePanel(alertBanner, 84, 18, Theme.Colors.GoldMuted, Theme.Colors.Gold)
    guildBadge:SetPoint("RIGHT", tierPill, "LEFT", -6, 0)
    local guildFs = guildBadge:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    guildFs:SetPoint("CENTER")
    guildFs:SetText("[KOS GUILD]")
    guildFs:SetTextColor(1, 0.92, 0.65, 1)
    guildBadge:SetSize(math.max(78, math.ceil(guildFs:GetStringWidth() or 68) + 12), 18)
    guildBadge:Hide()
    alertBanner.GuildBadge = guildBadge

    local nameFs = alertBanner:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    nameFs:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, 2)
    nameFs:SetPoint("RIGHT", tierPill, "LEFT", -8, 0)
    nameFs:SetJustifyH("LEFT")
    nameFs:SetWordWrap(false)
    if nameFs.SetMaxLines then nameFs:SetMaxLines(1) end
    alertBanner.NameFs = nameFs

    local packBadge = Theme.CreatePanel(alertBanner, 108, 18, Theme.Colors.CrimsonMuted, Theme.Colors.Crimson)
    packBadge:SetPoint("TOPRIGHT", alertBanner, "TOPRIGHT", -10, -35)
    local packFs = packBadge:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    packFs:SetPoint("CENTER")
    packFs:SetText("PACK DETECTED")
    packFs:SetTextColor(1, 0.85, 0.85, 1)
    packBadge:SetSize(math.max(108, math.ceil(packFs:GetStringWidth() or 94) + 14), 18)
    packBadge:Hide()
    alertBanner.PackBadge = packBadge

    local subFs = alertBanner:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    subFs:SetPoint("TOPLEFT", nameFs, "BOTTOMLEFT", 0, -5)
    subFs:SetJustifyH("LEFT")
    subFs:SetWordWrap(false)
    if subFs.SetMaxLines then subFs:SetMaxLines(1) end
    subFs:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
    alertBanner.SubFs = subFs

    local locFs = alertBanner:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    locFs:SetPoint("TOPLEFT", subFs, "BOTTOMLEFT", 0, -4)
    locFs:SetJustifyH("LEFT")
    locFs:SetWordWrap(false)
    if locFs.SetMaxLines then locFs:SetMaxLines(1) end
    alertBanner.LocFs = locFs

    local reasonFs = alertBanner:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    reasonFs:SetPoint("TOPLEFT", locFs, "BOTTOMLEFT", 0, -5)
    reasonFs:SetPoint("RIGHT", alertBanner, "RIGHT", -12, 0)
    reasonFs:SetJustifyH("LEFT")
    reasonFs:SetWordWrap(false)
    if reasonFs.SetMaxLines then reasonFs:SetMaxLines(1) end
    reasonFs:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 0.95)
    reasonFs:Hide()
    alertBanner.ReasonFs = reasonFs

    local snoozeBtn = Theme.CreateButton(alertBanner, "Snooze 5m", 72, 18, "default")
    snoozeBtn:SetPoint("BOTTOMRIGHT", alertBanner, "BOTTOMRIGHT", -10, 9)
    snoozeBtn:SetFrameLevel(alertBanner:GetFrameLevel() + 2)
    snoozeBtn:SetScript("OnClick", SnoozeKosAlerts)
    snoozeBtn:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
        local dur = (alertBanner and alertBanner.nextSnoozeDuration) or SNOOZE_FIRST_DURATION
        local mins = math.floor(dur / 60 + 0.5)
        GameTooltip:AddLine(string.format("Snooze KOS Alerts (%d min)", mins), Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3])
        if dur <= SNOOZE_FIRST_DURATION then
            GameTooltip:AddLine("Hides KOS player & guild pop-over alerts for 5 minutes. Snoozing again escalates to 10 minutes.", 0.9, 0.92, 0.95, true)
        else
            GameTooltip:AddLine("Hides KOS player & guild pop-over alerts for 10 minutes.", 0.9, 0.92, 0.95, true)
        end
        GameTooltip:AddLine("Lock-On warnings and Blood Debt toasts remain active.", Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], true)
        GameTooltip:Show()
    end)
    snoozeBtn:HookScript("OnLeave", function(self)
        if GameTooltip:GetOwner() == self then
            GameTooltip:Hide()
        end
    end)
    alertBanner.SnoozeBtn = snoozeBtn

    return alertBanner
end

local function ShowAlertBanner(rec, sighting)
    local b = EnsureAlertBanner()
    b:SetScale(GetHudScale())
    pendingHideBanner = false

    local snoozeDur, nextLevel = GetNextSnoozeInfo(GetTime())
    b.nextSnoozeDuration = snoozeDur
    b.nextSnoozeLevel = nextLevel
    local snoozeMins = math.floor(snoozeDur / 60 + 0.5)
    b.SnoozeBtn.Text:SetText(string.format("Snooze %dm", snoozeMins))
    if nextLevel >= 2 then
        b.SnoozeBtn.Text:SetTextColor(Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], 1)
    else
        b.SnoozeBtn.Text:SetTextColor(Theme.Colors.TextPrimary[1], Theme.Colors.TextPrimary[2], Theme.Colors.TextPrimary[3], 1)
    end
    local snoozeW = math.max(70, math.ceil(b.SnoozeBtn.Text:GetStringWidth() or 56) + 12)
    b.SnoozeBtn:SetWidth(snoozeW)

    Theme.SetClassIcon(b.Icon, sighting.class or rec.class)
    local r, g, bl = Theme.GetClassColor(sighting.class or rec.class)
    b.NameFs:SetText(sighting.name or rec.name)
    b.NameFs:SetTextColor(r, g, bl, 1)
    b.TierPill:SetTier(rec.tier or sighting.tier or 2)

    local isGuildKos = (rec and rec.isGuildKos == true) or (sighting and sighting.isGuildKos == true)
    b.GuildBadge:SetShown(isGuildKos)
    b.NameFs:ClearAllPoints()
    b.NameFs:SetPoint("TOPLEFT", b.Icon, "TOPRIGHT", 10, 2)
    if isGuildKos then
        b.NameFs:SetPoint("RIGHT", b.GuildBadge, "LEFT", -6, 0)
    else
        b.NameFs:SetPoint("RIGHT", b.TierPill, "LEFT", -8, 0)
    end

    local guildName = (sighting.guild and sighting.guild ~= "" and sighting.guild) or (rec and rec.guild) or ""
    local guildStr
    if guildName ~= "" then
        guildStr = isGuildKos and ("|cffd4af37<" .. guildName .. ">|r") or ("<" .. guildName .. ">")
    else
        guildStr = "No Guild"
    end
    b.SubFs:SetText(string.format("Lvl %d  |  %s", sighting.level or 0, guildStr))
    local locText = string.format("%s - %s", sighting.zone or "Unknown", sighting.subzone or "")
    if sighting.reporter and sighting.reporter:find("(Partner)", 1, true) then
        locText = "|cffd4af37[Partner]|r " .. locText
    end
    b.LocFs:SetText(locText)

    local packShown = (sighting.packDetected == true)
    b.PackBadge:SetShown(packShown)
    local packW = packShown and (b.PackBadge:GetWidth() or 108) or 0

    local reason = (rec and rec.reason and rec.reason ~= "" and rec.reason) or (sighting and sighting.guildReason)
    local hasReason = (reason and reason ~= "")

    local subRightInset = packShown and -(packW + 18) or -12
    b.SubFs:ClearAllPoints()
    b.SubFs:SetPoint("TOPLEFT", b.NameFs, "BOTTOMLEFT", 0, -5)
    b.SubFs:SetPoint("RIGHT", b, "RIGHT", subRightInset, 0)

    local locBlockW = hasReason and packW or math.max(packW, snoozeW)
    local locRightInset = (locBlockW > 0) and -(locBlockW + 18) or -12
    b.LocFs:ClearAllPoints()
    b.LocFs:SetPoint("TOPLEFT", b.SubFs, "BOTTOMLEFT", 0, -4)
    b.LocFs:SetPoint("RIGHT", b, "RIGHT", locRightInset, 0)

    if hasReason then
        b.ReasonFs:ClearAllPoints()
        b.ReasonFs:SetPoint("TOPLEFT", b.LocFs, "BOTTOMLEFT", 0, -5)
        b.ReasonFs:SetPoint("RIGHT", b, "RIGHT", -(snoozeW + 18), 0)
        b.ReasonFs:SetText("Reason: " .. reason)
        b.ReasonFs:Show()
        b:SetHeight(94)
    else
        b.ReasonFs:Hide()
        b:SetHeight(84)
    end

    local targetName = sighting.name or rec.name
    if targetName and targetName ~= "" and not InCombatLockdown() then
        b:SetAttribute("macrotext", "/targetexact " .. targetName)
    end

    -- Smooth fade-in
    b:SetAlpha(0)
    b:Show()
    local elapsed = 0
    b:SetScript("OnUpdate", function(self, dt)
        elapsed = elapsed + dt
        local a = math.min(1, elapsed / 0.25)
        self:SetAlpha(a)
        if a >= 1 then
            self:SetScript("OnUpdate", nil)
        end
    end)

    if alertTimer then alertTimer:Cancel() end
    alertTimer = C_Timer.NewTimer(12, HideAlertBannerSafely)
end

-- Lock-On Early Warning
local function ShowLockOnWarning(attacker, isPartner)
    if not lockOnBanner then
        lockOnBanner = Theme.CreatePanel(UIParent, 280, 32, Theme.Colors.ObsidianDark, Theme.Colors.Amber)
        lockOnBanner:SetPoint("TOP", 0, -76)
        lockOnBanner:SetFrameStrata("HIGH")
        local fs = lockOnBanner:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("CENTER")
        lockOnBanner.Text = fs
    end
    lockOnBanner:SetScale(GetHudScale())
    local who = isPartner and "PARTNER" or "YOU"
    lockOnBanner.Text:SetText(string.format("|cfff0a82eLOCK-ON:|r %s is targeting %s!", attacker.name, who))
    lockOnBanner:SetWidth(math.max(280, math.ceil(lockOnBanner.Text:GetStringWidth() or 0) + 28))
    lockOnBanner:Show()

    if lockOnTimer then lockOnTimer:Cancel() end
    lockOnTimer = C_Timer.NewTimer(4, function()
        if lockOnBanner then lockOnBanner:Hide() end
    end)
end

-- 2. Blood Debt Revenge Toast
local function ShowBloodDebtToast(killer, existingRec, autoAdded)
    if not killer then return end
    if not bloodDebtToast then
        bloodDebtToast = Theme.CreatePanel(UIParent, 340, 74, Theme.Colors.ObsidianDark, Theme.Colors.Crimson)
        bloodDebtToast:SetPoint("BOTTOM", 0, 170)
        bloodDebtToast:SetFrameStrata("HIGH")
        bloodDebtToast:Hide()

        local title = bloodDebtToast:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        title:SetPoint("TOPLEFT", 12, -10)
        title:SetTextColor(Theme.Colors.Crimson[1], Theme.Colors.Crimson[2], Theme.Colors.Crimson[3], 1)
        title:SetText("BLOOD DEBT")

        local body = bloodDebtToast:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        body:SetPoint("TOPLEFT", 12, -28)
        bloodDebtToast.Body = body

        local addBtn = Theme.CreateButton(bloodDebtToast, "+ Add to KOS", 104, 22, "gold")
        addBtn:SetPoint("BOTTOMLEFT", 12, 8)
        bloodDebtToast.AddBtn = addBtn

        local disBtn = Theme.CreateButton(bloodDebtToast, "Dismiss", 76, 22, "default")
        disBtn:SetPoint("LEFT", addBtn, "RIGHT", 8, 0)
        disBtn:SetScript("OnClick", function() bloodDebtToast:Hide() end)
        bloodDebtToast.DisBtn = disBtn
    end

    bloodDebtToast:SetScale(GetHudScale())
    if autoAdded then
        bloodDebtToast.Body:SetText(string.format("Killed by %s (Lvl %d %s) - Auto-added to KOS", killer.name, killer.level or 0, killer.className or "Player"))
    else
        bloodDebtToast.Body:SetText(string.format("Killed by %s (Lvl %d %s)", killer.name, killer.level or 0, killer.className or "Player"))
    end
    bloodDebtToast:SetWidth(math.max(340, math.ceil(bloodDebtToast.Body:GetStringWidth() or 0) + 24))

    if existingRec then
        bloodDebtToast.AddBtn:Hide()
        bloodDebtToast.DisBtn:ClearAllPoints()
        bloodDebtToast.DisBtn:SetPoint("BOTTOMLEFT", 12, 8)
    else
        bloodDebtToast.AddBtn:Show()
        bloodDebtToast.DisBtn:ClearAllPoints()
        bloodDebtToast.DisBtn:SetPoint("LEFT", bloodDebtToast.AddBtn, "RIGHT", 8, 0)
        bloodDebtToast.AddBtn:SetScript("OnClick", function()
            bloodDebtToast:Hide()
            ns.Fire("UI_OPEN_QUICK_ADD", {
                guid = killer.guid,
                name = killer.name,
                class = killer.class,
                guild = killer.guild,
                tier = 2,
                reason = "Blood Debt",
            })
        end)
    end

    bloodDebtToast:Show()
    if bloodDebtTimer then bloodDebtTimer:Cancel() end
    bloodDebtTimer = C_Timer.NewTimer(15, function()
        if bloodDebtToast then bloodDebtToast:Hide() end
    end)
end

-- 3. Nameplate Badges (strict IsForbidden & recycle-safe cleanup)
local function ClearNameplateBadge(plate)
    if not plate or plate:IsForbidden() then return end
    if plate.PVPAEBadge then
        plate.PVPAEBadge:Hide()
        plate.PVPAEBadge.guid = nil
        plate.PVPAEBadge.badgeType = nil
    end
end

local function UpdateNameplateBadge(plate, unit, info)
    if not plate or plate:IsForbidden() then return end
    if not IsOverlayEnabled("showNameplateBadges") then
        ClearNameplateBadge(plate)
        return
    end
    if IsInInstance() or not info or not info.isPlayer then
        ClearNameplateBadge(plate)
        return
    end

    -- Strict threat precedence: 1. Individual KOS -> 2. Manual KOS Guild -> 3. Auto-Flagged Guild -> 4. Known Associate
    local rec = ns.DB and ns.DB.GetTarget(info.guid, info.normName, false)
    local guildThreat = nil
    if not rec and info.guild and info.guild ~= "" and ns.DB and ns.DB.GetGuildThreat then
        guildThreat = ns.DB.GetGuildThreat(info.guild)
    end
    local isManualGuild = (guildThreat and guildThreat.isManual == true)
    local isAutoGuild = (guildThreat and guildThreat.isAutoHostile == true)
    local isAssoc = false
    if not rec and not isManualGuild and not isAutoGuild and ns.DB then
        isAssoc = ns.DB.IsKnownAssociate(info.guid)
    end

    if not rec and not isManualGuild and not isAutoGuild and not isAssoc then
        ClearNameplateBadge(plate)
        return
    end

    local badge = plate.PVPAEBadge
    if not badge then
        badge = CreateFrame("Frame", nil, plate, "BackdropTemplate")
        badge:SetSize(22, 22)
        badge:SetPoint("BOTTOM", plate, "TOP", 0, 4)
        Theme.ApplyBackdrop(badge, Theme.Colors.ObsidianDark, Theme.Colors.Crimson)

        local tex = badge:CreateTexture(nil, "ARTWORK")
        tex:SetSize(16, 16)
        tex:SetPoint("CENTER")
        badge.Icon = tex
        plate.PVPAEBadge = badge
    end

    if rec then
        local ti = Theme.TIER_INFO[rec.tier or 2] or Theme.TIER_INFO[2]
        badge:SetBackdropBorderColor(ti.color[1], ti.color[2], ti.color[3], 1)
        badge.Icon:SetTexture("Interface\\TargetingFrame\\UI-TargetingFrame-Skull")
        badge.Icon:SetTexCoord(0, 1, 0, 1)
        badge.Icon:SetVertexColor(1, 0.3, 0.3, 1)
        badge.badgeType = "KOS"
    elseif isManualGuild then
        local ti = Theme.TIER_INFO[guildThreat.effectiveTier or 2] or Theme.TIER_INFO[2]
        badge:SetBackdropBorderColor(ti.color[1], ti.color[2], ti.color[3], 1)
        badge.Icon:SetTexture("Interface\\Icons\\INV_Shirt_GuildTabard_01")
        badge.Icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        badge.Icon:SetVertexColor(ti.color[1], ti.color[2], ti.color[3], 1)
        badge.badgeType = "MANUAL_GUILD"
    elseif isAutoGuild then
        badge:SetBackdropBorderColor(Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], 1)
        badge.Icon:SetTexture("Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew")
        badge.Icon:SetTexCoord(0, 1, 0, 1)
        badge.Icon:SetVertexColor(1, 0.85, 0.25, 1)
        badge.badgeType = "AUTO_GUILD"
    else
        badge:SetBackdropBorderColor(Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], 1)
        badge.Icon:SetTexture("Interface\\Icons\\Ability_Hunter_MarkedForDeath")
        badge.Icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        badge.Icon:SetVertexColor(1, 0.85, 0.3, 1)
        badge.badgeType = "ASSOCIATE"
    end

    badge.guid = info.guid
    badge:Show()
end

local function RefreshAllNameplates()
    local plates = C_NamePlate and C_NamePlate.GetNamePlates and C_NamePlate.GetNamePlates()
    if not plates then return end
    for _, plate in ipairs(plates) do
        if plate and not plate:IsForbidden() then
            local unit = plate.unitToken or (plate.UnitFrame and plate.UnitFrame.unit)
            if unit and not ns.IsSecret(unit) then
                local info = ns.GetSafeUnitInfo(unit)
                UpdateNameplateBadge(plate, unit, info)
            else
                ClearNameplateBadge(plate)
            end
        end
    end
end

-- Nameplate Badge Preview for /pvpae test
local function ShowNameplatePreview(mockTarget)
    if not npPreviewFrame then
        npPreviewFrame = Theme.CreatePanel(UIParent, 220, 34, Theme.Colors.ObsidianDark, Theme.Colors.Crimson)
        npPreviewFrame:SetPoint("TOP", alertBanner or UIParent, "BOTTOM", 0, -10)
        npPreviewFrame:SetFrameStrata("HIGH")

        local skull = npPreviewFrame:CreateTexture(nil, "ARTWORK")
        skull:SetSize(18, 18)
        skull:SetPoint("LEFT", 10, 0)
        skull:SetTexture("Interface\\TargetingFrame\\UI-TargetingFrame-Skull")

        local fs = npPreviewFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("LEFT", skull, "RIGHT", 8, 0)
        fs:SetWordWrap(false)
        npPreviewFrame.Text = fs
    end
    npPreviewFrame:SetScale(GetHudScale())
    npPreviewFrame.Text:SetText("Nameplate Badge: " .. (mockTarget.name or "Test"))
    npPreviewFrame:ClearAllPoints()
    npPreviewFrame:SetPoint("TOP", alertBanner or UIParent, "BOTTOM", 0, -10)
    local textW = npPreviewFrame.Text:GetStringWidth() or 160
    npPreviewFrame:SetWidth(math.max(220, math.ceil(textW) + 48))
    npPreviewFrame:Show()
    C_Timer.After(10, function()
        if npPreviewFrame then npPreviewFrame:Hide() end
    end)
end

-- 4. Unit Tooltips (TooltipDataProcessor)
if TooltipDataProcessor and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Unit then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, function(tooltip)
        if not tooltip or tooltip ~= GameTooltip then return end
        if IsInInstance() then return end
        if not IsOverlayEnabled("showUnitTooltips") then return end

        local _, unit = tooltip:GetUnit()
        if not unit or ns.IsSecret(unit) then return end

        local info = ns.GetSafeUnitInfo(unit)
        if not info or not info.isPlayer then return end

        local rec = ns.DB and ns.DB.GetTarget(info.guid, info.normName, false)
        local guildThreat = (info.guild and info.guild ~= "" and ns.DB and ns.DB.GetGuildThreat)
            and ns.DB.GetGuildThreat(info.guild) or nil
        local hasGuildIntel = guildThreat and (guildThreat.isManual or guildThreat.isAutoHostile)
        local isAssoc, parentRec = false, nil
        if not rec and not hasGuildIntel and ns.DB then
            isAssoc, parentRec = ns.DB.IsKnownAssociate(info.guid)
        end

        if not rec and not hasGuildIntel and not (isAssoc and parentRec) then
            return
        end

        tooltip:AddLine(" ")

        if rec then
            local ti = Theme.TIER_INFO[rec.tier or 2] or Theme.TIER_INFO[2]
            tooltip:AddDoubleLine("PVPAE KOS:", ti.label, Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], ti.color[1], ti.color[2], ti.color[3])
            if rec.reason and rec.reason ~= "" then
                tooltip:AddDoubleLine("Reason:", rec.reason, 0.7, 0.7, 0.7, 1, 1, 1)
            end
            tooltip:AddDoubleLine("Added By:", rec.addedBy or "Self", 0.7, 0.7, 0.7, 0.85, 0.85, 0.85)
            local kS = (rec.kills and rec.kills.self) or 0
            local dS = (rec.deaths and rec.deaths.self) or 0
            local kP = (rec.kills and rec.kills.partner) or 0
            local dP = (rec.deaths and rec.deaths.partner) or 0
            tooltip:AddDoubleLine("Combined K/D:", string.format("You %d-%d | Partner %d-%d", kS, dS, kP, dP), 0.7, 0.7, 0.7, 1, 0.82, 0.3)
            tooltip:AddDoubleLine("Known Associates:", tostring(ns.DB.GetAssociateCount(rec)), 0.7, 0.7, 0.7, 1, 1, 1)
        end

        if hasGuildIntel then
            if guildThreat.isManual then
                local gRec = guildThreat.manualRecord
                local gti = Theme.TIER_INFO[gRec.tier or 2] or Theme.TIER_INFO[2]
                tooltip:AddDoubleLine(
                    string.format("PVPAE KOS Guild [%s]:", gti.label),
                    "<" .. (gRec.name or info.guild) .. ">",
                    Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3],
                    gti.color[1], gti.color[2], gti.color[3]
                )
                if gRec.reason and gRec.reason ~= "" then
                    tooltip:AddDoubleLine("Reason:", gRec.reason, 0.7, 0.7, 0.7, 1, 1, 1)
                end
                if guildThreat.kosMemberCount and guildThreat.kosMemberCount > 0 then
                    tooltip:AddLine(
                        string.format("(%d individual KOS %s)", guildThreat.kosMemberCount, guildThreat.kosMemberCount == 1 and "member" or "members"),
                        0.75, 0.75, 0.75
                    )
                end
            elseif guildThreat.isAutoHostile then
                tooltip:AddLine(
                    string.format("Guilt by Association: %d members of <%s> are on your KOS list", guildThreat.kosMemberCount, guildThreat.name or info.guild),
                    Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], true
                )
            end
        elseif not rec and isAssoc and parentRec then
            tooltip:AddDoubleLine("PVPAE Associate of:", parentRec.name, Theme.Colors.Amber[1], Theme.Colors.Amber[2], Theme.Colors.Amber[3], 1, 1, 1)
        end
    end)
end

-- 5. TargetFrame KOS Rare/Elite Gradient Effect
local TIER_GRADIENTS = Theme.TIER_GRADIENTS

local function EnsureTargetKosOverlay()
    if targetKosOverlay or not TargetFrame then return targetKosOverlay end

    local anchor = TargetFrame.TargetFrameContainer or TargetFrame
    local f = CreateFrame("Frame", nil, TargetFrame)
    f:SetPoint("TOPLEFT", anchor, "TOPLEFT", 14, -10)
    f:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT", -14, 12)
    f:SetFrameStrata("MEDIUM")
    f:SetFrameLevel(TargetFrame:GetFrameLevel() + 5)
    f:EnableMouse(false)
    f:Hide()

    -- Threat-colored skull crest at top-right corner
    local crest = f:CreateTexture(nil, "OVERLAY")
    crest:SetSize(32, 32)
    crest:SetPoint("TOPRIGHT", f, "TOPRIGHT", 10, 10)
    crest:SetTexture("Interface\\TargetingFrame\\UI-TargetingFrame-Skull")
    f.Crest = crest

    -- Pulse animation for Arch-Nemesis (Tier 3)
    local ag = f:CreateAnimationGroup()
    ag:SetLooping("REPEAT")
    local a1 = ag:CreateAnimation("Alpha")
    a1:SetFromAlpha(1.0)
    a1:SetToAlpha(0.55)
    a1:SetDuration(0.8)
    a1:SetOrder(1)
    local a2 = ag:CreateAnimation("Alpha")
    a2:SetFromAlpha(0.55)
    a2:SetToAlpha(1.0)
    a2:SetDuration(0.8)
    a2:SetOrder(2)
    f.Pulse = ag

    targetKosOverlay = f
    return f
end

local function RefreshTargetFrameEffect()
    local f = EnsureTargetKosOverlay()
    if not f then return end

    if IsInInstance() or not IsOverlayEnabled("showTargetFrameCrest") then
        f.Pulse:Stop()
        f:Hide()
        return
    end

    local info = ns.GetSafeUnitInfo("target")
    if not info or not info.isPlayer then
        f.Pulse:Stop()
        f:Hide()
        return
    end

    local tier = nil
    local rec = ns.DB and ns.DB.GetTarget(info.guid, info.normName, false)
    if rec then
        tier = rec.tier or 2
    elseif info.guild and info.guild ~= "" and ns.DB and ns.DB.GetGuildThreat then
        local gt = ns.DB.GetGuildThreat(info.guild)
        if gt and gt.isManual then
            tier = gt.effectiveTier or 2
        end
    end

    if not tier then
        f.Pulse:Stop()
        f:Hide()
        return
    end

    local cfg = TIER_GRADIENTS[tier] or TIER_GRADIENTS[2]

    f.Crest:SetVertexColor(cfg.border[1], cfg.border[2], cfg.border[3], 1)

    f:Show()
    if tier == 3 then
        f.Pulse:Play()
    else
        f.Pulse:Stop()
        f:SetAlpha(1)
    end
end

local targetEffectFrame = CreateFrame("Frame")
targetEffectFrame:RegisterEvent("PLAYER_TARGET_CHANGED")
targetEffectFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
targetEffectFrame:SetScript("OnEvent", function(self, event)
    if event == "PLAYER_REGEN_ENABLED" then
        if pendingHideBanner and alertBanner then
            pendingHideBanner = false
            alertBanner:Hide()
            alertBanner:SetAlpha(1)
        end
    else
        RefreshTargetFrameEffect()
    end
end)

-- Event Bus Subscriptions
local function TriggerKosAlert(rec, sighting, isGuildKos, guildNormName)
    local now = GetTime()
    if IsKosAlertSuppressed(now) then
        return false
    end

    alertCooldownUntil = now + ALERT_GLOBAL_COOLDOWN

    if isGuildKos and ns.Detector and ns.Detector.PlayGuildAlertSound then
        ns.Detector.PlayGuildAlertSound(guildNormName)
    else
        ns.PlayAlertSound(false)
    end

    if IsOverlayEnabled("showAlertBanner") then
        ShowAlertBanner(rec, sighting)
    end
    return true
end

ns.On("KOS_DETECTED", function(rec, sighting)
    if not rec or not sighting then return end
    local isGuildKos = (rec.isGuildKos == true) or (sighting.isGuildKos == true)
    local guildNorm = sighting.guildNormName or (sighting.guild and ns.NormalizeName(sighting.guild))
    TriggerKosAlert(rec, sighting, isGuildKos, guildNorm)
end)

ns.On("PARTNER_SIGHTING_RECEIVED", function(sighting)
    if not sighting or not sighting.guid then return end
    if not IsOverlayEnabled("showPartnerAlerts") then return end
    if IsKosAlertSuppressed() then
        return
    end
    local rec = ns.DB and ns.DB.GetTarget(sighting.guid, sighting.name, false)
    if rec then
        TriggerKosAlert(rec, sighting, false, nil)
        return
    end

    local gt = (sighting.guild and sighting.guild ~= "" and ns.DB and ns.DB.GetGuildThreat)
        and ns.DB.GetGuildThreat(sighting.guild) or nil
    if sighting.isGuildKos or (gt and gt.isManual) then
        if not IsOverlayEnabled("alertOnGuildMembers") then
            return
        end
        local gRec = gt and gt.manualRecord
        local guildAlertRec = {
            guid = sighting.guid,
            name = sighting.name,
            class = sighting.class,
            guild = (gRec and gRec.name) or sighting.guild,
            tier = (gRec and gRec.tier) or sighting.tier or 2,
            reason = (gRec and gRec.reason) or sighting.guildReason or "",
            isGuildKos = true,
        }
        local guildNorm = (gt and gt.normName) or ns.NormalizeName(sighting.guild)
        TriggerKosAlert(guildAlertRec, sighting, true, guildNorm)
        return
    end

    TriggerKosAlert({ tier = sighting.tier or 2, reason = "" }, sighting, false, nil)
end)

ns.On("LOCK_ON_WARNING", function(attacker, isPartner)
    if not IsOverlayEnabled("showLockOnWarning") then return end
    ShowLockOnWarning(attacker, isPartner)
end)

ns.On("BLOOD_DEBT_TRIGGERED", function(killer, existingRec, autoAdded)
    if not IsOverlayEnabled("showBloodDebtToast") then return end
    ShowBloodDebtToast(killer, existingRec, autoAdded)
end)

ns.On("NAMEPLATE_ATTACH", function(plate, unit, info)
    UpdateNameplateBadge(plate, unit, info)
end)

ns.On("NAMEPLATE_DETACH", function(plate)
    ClearNameplateBadge(plate)
end)

ns.On("TEST_TRIGGERED", function(mockTarget, mockSighting)
    ShowAlertBanner(mockTarget, mockSighting)
    ShowNameplatePreview(mockTarget)
end)

local function RefreshTargetAndPlates()
    RefreshTargetFrameEffect()
    RefreshAllNameplates()
end

ns.On("TARGET_UPDATED", RefreshTargetAndPlates)
ns.On("TARGET_DELETED", RefreshTargetAndPlates)
ns.On("TARGET_MERGED", RefreshTargetAndPlates)
ns.On("GUILD_UPDATED", RefreshTargetAndPlates)
ns.On("GUILD_DELETED", RefreshTargetAndPlates)
ns.On("GUILD_MERGED", RefreshTargetAndPlates)

ns.On("SETTING_CHANGED", function(key, val)
    if key == "hudScale" then
        val = (val or 1.0) * HUD_BASE_SCALE
        if alertBanner then alertBanner:SetScale(val) end
        if lockOnBanner then lockOnBanner:SetScale(val) end
        if bloodDebtToast then bloodDebtToast:SetScale(val) end
        if npPreviewFrame then npPreviewFrame:SetScale(val) end
    elseif key == "autoGuildThreshold" or key == "showNameplateBadges" then
        RefreshAllNameplates()
    elseif key == "showTargetFrameCrest" then
        RefreshTargetFrameEffect()
    elseif key == "showAlertBanner" and val == false then
        HideAlertBannerSafely()
    elseif key == "showLockOnWarning" and val == false then
        if lockOnTimer then lockOnTimer:Cancel(); lockOnTimer = nil end
        if lockOnBanner then lockOnBanner:Hide() end
    elseif key == "showBloodDebtToast" and val == false then
        if bloodDebtTimer then bloodDebtTimer:Cancel(); bloodDebtTimer = nil end
        if bloodDebtToast then bloodDebtToast:Hide() end
    end
end)
