local addonName, ns = ...

local Theme = {}
ns.Theme = Theme

Theme.Colors = {
    Obsidian      = { 0.05, 0.06, 0.08, 0.94 },
    ObsidianDark  = { 0.03, 0.04, 0.06, 0.97 },
    ObsidianRow   = { 0.08, 0.09, 0.13, 0.90 },
    ObsidianHover = { 0.12, 0.14, 0.19, 0.95 },
    SlateBorder   = { 0.16, 0.18, 0.24, 1.00 },
    Gold          = { 0.83, 0.69, 0.22, 1.00 },
    GoldMuted     = { 0.83, 0.69, 0.22, 0.25 },
    Crimson       = { 0.88, 0.24, 0.25, 1.00 },
    CrimsonMuted  = { 0.88, 0.24, 0.25, 0.25 },
    Amber         = { 0.94, 0.66, 0.18, 1.00 },
    Emerald       = { 0.22, 0.80, 0.48, 1.00 },
    Violet        = { 0.62, 0.44, 0.88, 1.00 },
    TextPrimary   = { 0.93, 0.94, 0.96, 1.00 },
    TextMuted     = { 0.58, 0.62, 0.70, 1.00 },
}

Theme.TIER_INFO = {
    [1] = { label = "T1: Petty",        short = "T1", color = { 0.62, 0.72, 0.88, 1.00 }, bg = { 0.58, 0.68, 0.85, 0.20 } },
    [2] = { label = "T2: Ganker",       short = "T2", color = { 0.96, 0.68, 0.18, 1.00 }, bg = { 0.98, 0.68, 0.16, 0.22 } },
    [3] = { label = "T3: Arch-Nemesis", short = "T3", color = { 0.95, 0.22, 0.24, 1.00 }, bg = { 0.95, 0.18, 0.22, 0.24 } },
}

Theme.TIER_GRADIENTS = {
    [1] = { c1 = { 0.58, 0.68, 0.85, 0.70 }, c2 = { 0.30, 0.36, 0.48, 0.20 }, border = { 0.62, 0.72, 0.88, 0.90 } },
    [2] = { c1 = { 0.98, 0.68, 0.16, 0.80 }, c2 = { 0.82, 0.35, 0.06, 0.25 }, border = { 0.96, 0.68, 0.18, 0.95 } },
    [3] = { c1 = { 0.95, 0.18, 0.22, 0.90 }, c2 = { 0.58, 0.04, 0.10, 0.30 }, border = { 0.95, 0.22, 0.24, 1.00 } },
}

local SOLID_BACKDROP = {
    bgFile = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Buttons\\WHITE8X8",
    tile = false,
    tileSize = 0,
    edgeSize = 1,
    insets = { left = 1, right = 1, top = 1, bottom = 1 },
}

function Theme.ApplyBackdrop(frame, bg, border)
    if not frame or not frame.SetBackdrop then return end
    bg = bg or Theme.Colors.Obsidian
    border = border or Theme.Colors.SlateBorder
    frame:SetBackdrop(SOLID_BACKDROP)
    frame:SetBackdropColor(bg[1], bg[2], bg[3], bg[4] or 1)
    frame:SetBackdropBorderColor(border[1], border[2], border[3], border[4] or 1)
end

function Theme.GetClassColor(classFile)
    if classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile] then
        local c = RAID_CLASS_COLORS[classFile]
        return c.r, c.g, c.b, c.colorStr or string.format("ff%02x%02x%02x", c.r * 255, c.g * 255, c.b * 255)
    end
    return 0.85, 0.85, 0.85, "ffd9d9d9"
end

function Theme.SetClassIcon(tex, classFile)
    if not tex then return end
    tex:SetTexture("Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES")
    local coords = CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[classFile or "WARRIOR"]
    if coords then
        tex:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
    else
        tex:SetTexCoord(0, 0.25, 0, 0.25)
    end
end

function Theme.CreatePanel(parent, w, h, bg, border)
    local f = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    if w and h then f:SetSize(w, h) end
    Theme.ApplyBackdrop(f, bg, border)
    return f
end

function Theme.CreateButton(parent, text, w, h, variant)
    local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
    btn:SetSize(w or 90, h or 24)

    local bg = Theme.Colors.ObsidianRow
    local border = Theme.Colors.SlateBorder
    local textCol = Theme.Colors.TextPrimary
    local hoverBorder = Theme.Colors.Gold

    if variant == "gold" then
        bg = { 0.18, 0.15, 0.06, 0.95 }
        border = Theme.Colors.Gold
        textCol = Theme.Colors.Gold
    elseif variant == "crimson" then
        bg = { 0.22, 0.06, 0.07, 0.95 }
        border = Theme.Colors.Crimson
        textCol = { 1, 0.82, 0.82, 1 }
        hoverBorder = { 1, 0.38, 0.38, 1 }
    elseif variant == "emerald" then
        bg = { 0.06, 0.17, 0.11, 0.95 }
        border = Theme.Colors.Emerald
        textCol = { 0.45, 0.90, 0.64, 1 }
        hoverBorder = { 0.36, 0.92, 0.60, 1 }
    end

    Theme.ApplyBackdrop(btn, bg, border)

    local fs = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("CENTER")
    fs:SetText(text or "")
    fs:SetTextColor(textCol[1], textCol[2], textCol[3], 1)
    btn.Text = fs

    btn:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(hoverBorder[1], hoverBorder[2], hoverBorder[3], 1)
        self:SetBackdropColor(
            math.min(1, bg[1] + 0.05),
            math.min(1, bg[2] + 0.05),
            math.min(1, bg[3] + 0.05),
            bg[4] or 1
        )
    end)
    btn:SetScript("OnLeave", function(self)
        self:SetBackdropBorderColor(border[1], border[2], border[3], border[4] or 1)
        self:SetBackdropColor(bg[1], bg[2], bg[3], bg[4] or 1)
    end)

    return btn
end

function Theme.CreateEditBox(parent, w, h, placeholder)
    local box = CreateFrame("EditBox", nil, parent, "BackdropTemplate")
    box:SetSize(w or 180, h or 24)
    box:SetAutoFocus(false)
    box:SetFontObject(GameFontHighlightSmall)
    box:SetTextInsets(8, 8, 2, 2)
    Theme.ApplyBackdrop(box, Theme.Colors.ObsidianDark, Theme.Colors.SlateBorder)

    if placeholder then
        local ph = box:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        ph:SetPoint("LEFT", 8, 0)
        ph:SetText(placeholder)
        box.Placeholder = ph
        box:SetScript("OnTextChanged", function(self)
            if self.Placeholder then
                self.Placeholder:SetShown(self:GetText() == "")
            end
        end)
    end

    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEditFocusGained", function(self)
        self:SetBackdropBorderColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    end)
    box:SetScript("OnEditFocusLost", function(self)
        self:SetBackdropBorderColor(Theme.Colors.SlateBorder[1], Theme.Colors.SlateBorder[2], Theme.Colors.SlateBorder[3], 1)
    end)

    return box
end

function Theme.CreatePill(parent, text, onClick)
    local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
    btn:SetHeight(22)
    Theme.ApplyBackdrop(btn, Theme.Colors.ObsidianRow, Theme.Colors.SlateBorder)

    local fs = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("CENTER")
    fs:SetText(text or "")
    btn.Text = fs
    btn:SetWidth(math.max(54, fs:GetStringWidth() + 18))

    btn.SetActive = function(self, active)
        self.isActive = active
        if active then
            self:SetBackdropColor(Theme.Colors.GoldMuted[1], Theme.Colors.GoldMuted[2], Theme.Colors.GoldMuted[3], 0.30)
            self:SetBackdropBorderColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
            self.Text:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
        else
            self:SetBackdropColor(Theme.Colors.ObsidianRow[1], Theme.Colors.ObsidianRow[2], Theme.Colors.ObsidianRow[3], 0.90)
            self:SetBackdropBorderColor(Theme.Colors.SlateBorder[1], Theme.Colors.SlateBorder[2], Theme.Colors.SlateBorder[3], 1)
            self.Text:SetTextColor(Theme.Colors.TextMuted[1], Theme.Colors.TextMuted[2], Theme.Colors.TextMuted[3], 1)
        end
    end
    btn:SetActive(false)

    if onClick then
        btn:SetScript("OnClick", onClick)
    end
    return btn
end

function Theme.CreateTierPill(parent, tier)
    local info = Theme.TIER_INFO[tier] or Theme.TIER_INFO[2]
    local pill = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    pill:SetHeight(18)
    Theme.ApplyBackdrop(pill, info.bg, info.color)

    local fs = pill:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("CENTER")
    fs:SetText(info.label)
    fs:SetTextColor(info.color[1], info.color[2], info.color[3], 1)
    pill:SetWidth(math.max(66, fs:GetStringWidth() + 12))
    pill.Text = fs

    pill.SetTier = function(self, t)
        local ti = Theme.TIER_INFO[t] or Theme.TIER_INFO[2]
        Theme.ApplyBackdrop(self, ti.bg, ti.color)
        self.Text:SetText(ti.label)
        self.Text:SetTextColor(ti.color[1], ti.color[2], ti.color[3], 1)
        self:SetWidth(math.max(66, self.Text:GetStringWidth() + 12))
    end

    return pill
end

function Theme.CreateCheckBox(parent, label, onChange)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(220, 22)

    local box = CreateFrame("Frame", nil, btn, "BackdropTemplate")
    box:SetSize(16, 16)
    box:SetPoint("LEFT", 0, 0)
    Theme.ApplyBackdrop(box, Theme.Colors.ObsidianDark, Theme.Colors.SlateBorder)

    local check = box:CreateTexture(nil, "OVERLAY")
    check:SetSize(10, 10)
    check:SetPoint("CENTER")
    check:SetColorTexture(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    check:Hide()

    local fs = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("LEFT", box, "RIGHT", 8, 0)
    fs:SetText(label or "")

    btn.checked = false
    btn.SetChecked = function(self, val)
        self.checked = (val == true)
        check:SetShown(self.checked)
        if self.checked then
            box:SetBackdropBorderColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
        else
            box:SetBackdropBorderColor(Theme.Colors.SlateBorder[1], Theme.Colors.SlateBorder[2], Theme.Colors.SlateBorder[3], 1)
        end
    end
    btn.GetChecked = function(self) return self.checked end

    btn:SetScript("OnClick", function(self)
        self:SetChecked(not self.checked)
        if onChange then onChange(self.checked) end
    end)

    return btn
end

function Theme.CreateSlider(parent, label, minVal, maxVal, step, onChange, opts)
    local stepVal = step or 0.05
    local formatValue = (opts and opts.formatValue) or function(v)
        return string.format("%.2fx", v)
    end
    local onCommit = opts and opts.onCommit

    local function SnapValue(value)
        local n = tonumber(value)
        if not n then n = minVal end
        if stepVal > 0 then
            n = minVal + math.floor((n - minVal) / stepVal + 0.5) * stepVal
        end
        n = math.floor(n * 100 + 0.5) / 100
        if n < minVal then n = minVal end
        if n > maxVal then n = maxVal end
        return n
    end

    local container = CreateFrame("Frame", nil, parent)
    container:SetSize(260, 40)

    local title = container:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    title:SetPoint("TOPLEFT", 0, 0)
    title:SetText(label or "")

    local valText = container:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    valText:SetPoint("TOPRIGHT", 0, 0)
    valText:SetTextColor(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)

    local slider = CreateFrame("Slider", nil, container, "BackdropTemplate")
    slider:SetPoint("TOPLEFT", 0, -18)
    slider:SetPoint("TOPRIGHT", 0, -18)
    slider:SetHeight(14)
    slider:SetOrientation("HORIZONTAL")
    slider:SetMinMaxValues(minVal, maxVal)
    slider:SetValueStep(stepVal)
    slider:SetObeyStepOnDrag(true)
    Theme.ApplyBackdrop(slider, Theme.Colors.ObsidianDark, Theme.Colors.SlateBorder)

    local thumb = slider:CreateTexture(nil, "OVERLAY")
    thumb:SetSize(12, 16)
    thumb:SetColorTexture(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 1)
    slider:SetThumbTexture(thumb)

    local suppressChange = false

    slider:SetScript("OnValueChanged", function(self, value, userInput)
        local rounded = SnapValue(value)
        valText:SetText(formatValue(rounded))
        if not suppressChange and onChange then
            onChange(rounded, userInput)
        end
    end)

    if onCommit then
        slider:SetScript("OnMouseUp", function(self, button)
            if button and button ~= "LeftButton" then return end
            local rounded = SnapValue(self:GetValue())
            suppressChange = true
            self:SetValue(rounded)
            suppressChange = false
            valText:SetText(formatValue(rounded))
            onCommit(rounded)
        end)
    end

    container.Slider = slider
    container.Title = title
    container.ValueText = valText
    container.SetValue = function(self, v)
        local rounded = SnapValue(v)
        suppressChange = true
        slider:SetValue(rounded)
        suppressChange = false
        valText:SetText(formatValue(rounded))
    end
    container.GetValue = function()
        return SnapValue(slider:GetValue())
    end
    return container
end

function Theme.CreateScrollFrame(parent)
    local container = CreateFrame("Frame", nil, parent)
    local sf = CreateFrame("ScrollFrame", nil, container)
    sf:SetPoint("TOPLEFT", 0, 0)
    sf:SetPoint("BOTTOMRIGHT", -10, 0)
    sf:EnableMouseWheel(true)

    local content = CreateFrame("Frame", nil, sf)
    content:SetSize(1, 1)
    sf:SetScrollChild(content)

    -- Thin custom scrollbar track
    local track = CreateFrame("Frame", nil, container, "BackdropTemplate")
    track:SetWidth(6)
    track:SetPoint("TOPRIGHT", 0, 0)
    track:SetPoint("BOTTOMRIGHT", 0, 0)
    Theme.ApplyBackdrop(track, Theme.Colors.ObsidianDark, Theme.Colors.SlateBorder)

    local thumb = track:CreateTexture(nil, "OVERLAY")
    thumb:SetWidth(4)
    thumb:SetPoint("TOP", 0, -1)
    thumb:SetColorTexture(Theme.Colors.Gold[1], Theme.Colors.Gold[2], Theme.Colors.Gold[3], 0.75)
    thumb:SetHeight(30)

    local updatingThumb = false
    local function UpdateThumb()
        if updatingThumb then return end
        updatingThumb = true

        local sfW = sf:GetWidth()
        if sfW and sfW > 1 and math.abs((content:GetWidth() or 0) - sfW) > 0.5 then
            content:SetWidth(sfW)
        end
        if sf.UpdateScrollChildRect then
            sf:UpdateScrollChildRect()
        end
        local maxScroll = sf:GetVerticalScrollRange()
        local viewH = sf:GetHeight()
        local totalH = content:GetHeight()
        if maxScroll <= 0 or totalH <= viewH then
            if sf:GetVerticalScroll() ~= 0 then
                sf:SetVerticalScroll(0)
            end
            thumb:Hide()
            updatingThumb = false
            return
        end

        local cur = sf:GetVerticalScroll()
        if cur > maxScroll then
            cur = maxScroll
            sf:SetVerticalScroll(cur)
        elseif cur < 0 then
            cur = 0
            sf:SetVerticalScroll(0)
        end

        thumb:Show()
        local ratio = viewH / totalH
        local thumbH = math.max(20, track:GetHeight() * ratio)
        thumb:SetHeight(thumbH)
        local travel = track:GetHeight() - thumbH - 2
        local offset = (cur / maxScroll) * travel
        thumb:ClearAllPoints()
        thumb:SetPoint("TOP", track, "TOP", 0, -1 - offset)
        updatingThumb = false
    end

    local function ScrollToTop()
        sf:SetVerticalScroll(0)
        UpdateThumb()
    end

    sf:SetScript("OnMouseWheel", function(self, delta)
        local cur = self:GetVerticalScroll()
        local maxS = self:GetVerticalScrollRange()
        local nextS = math.max(0, math.min(maxS, cur - delta * 36))
        self:SetVerticalScroll(nextS)
        UpdateThumb()
    end)

    sf:SetScript("OnScrollRangeChanged", function() UpdateThumb() end)
    sf:SetScript("OnSizeChanged", function(self, w)
        content:SetWidth(w)
        UpdateThumb()
    end)

    container.ScrollFrame = sf
    container.Content = content
    container.UpdateScroll = UpdateThumb
    container.ScrollToTop = ScrollToTop
    return container
end

function Theme.CreateBadge(parent, text, bg, border, textColor)
    local badge = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    badge:SetHeight(18)
    Theme.ApplyBackdrop(badge, bg or Theme.Colors.ObsidianRow, border or Theme.Colors.SlateBorder)

    local fs = badge:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("CENTER")
    fs:SetText(text or "")
    if textColor then
        fs:SetTextColor(textColor[1], textColor[2], textColor[3], textColor[4] or 1)
    end
    badge:SetWidth(math.max(46, (fs:GetStringWidth() or 34) + 12))
    badge.Text = fs
    return badge
end

function Theme.CreateProgressBar(parent, width, height, pct, fillCol, bgCol)
    local bar = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    bar:SetSize(width or 200, height or 12)
    Theme.ApplyBackdrop(bar, bgCol or Theme.Colors.ObsidianDark, Theme.Colors.SlateBorder)

    local clamped = math.max(0, math.min(1, pct or 0))
    local fill = bar:CreateTexture(nil, "ARTWORK")
    fill:SetPoint("TOPLEFT", 1, -1)
    fill:SetPoint("BOTTOMLEFT", 1, 1)
    local innerW = math.max(0, (width or 200) - 2)
    fill:SetWidth(math.max(clamped > 0 and 2 or 0, innerW * clamped))
    local col = fillCol or Theme.Colors.Emerald
    fill:SetColorTexture(col[1], col[2], col[3], col[4] or 0.85)
    bar.Fill = fill
    return bar
end
