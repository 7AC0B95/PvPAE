local addonName, ns = ...

local Theme = ns.Theme

local PIN_SIZE = 18
local MAX_MAP_PINS = 150
local SECONDS_PER_DAY = 86400
local DEFAULT_PIN_MAX_AGE_DAYS = 7
local KILL_COLOR = { 0.83, 0.69, 0.22 }   -- #D4AF37 Brushed Gold
local DEATH_COLOR = { 0.88, 0.24, 0.25 }  -- #E03C3E Crimson
local RING_BG_COLOR = { 0.05, 0.06, 0.09, 0.92 }

local pinPool = {}
local activePins = {}
local watcherFrame = CreateFrame("Frame")
local omCallbackOwner = {}
local omRegistered = false
local omToggleRegistered = false
local worldMapHooked = false

local lastEffScale = nil
local lastCanvasW = nil
local lastCanvasH = nil
local lastViewMapID = nil
local lastStitched = nil
local lastZoom = nil

local scratchVec = CreateVector2D and CreateVector2D(0, 0) or nil
local centerVec = CreateVector2D and CreateVector2D(0.5, 0.5) or nil

local RefreshWorldMap

local function GetOpenMapAPI()
    local om = _G.OpenMapAPI
    if type(om) == "table" and om.major == 1 then
        return om
    end
    return nil
end

local function IsPinsEnabled()
    if IsInInstance() then
        return false
    end
    if ns.DB and ns.DB.GetSetting then
        return ns.DB.GetSetting("showWorldMapPins") ~= false
    end
    return true
end

local function GetPinMaxAgeSeconds()
    local days = DEFAULT_PIN_MAX_AGE_DAYS
    if ns.DB and ns.DB.GetSetting then
        local val = tonumber(ns.DB.GetSetting("worldMapPinMaxAgeDays"))
        if val ~= nil and val == val and val >= 0 and val ~= math.huge then
            days = val
        end
    end
    if days <= 0 then
        return nil
    end
    return days * SECONDS_PER_DAY
end

local function IsEventWithinAgeLimit(ev, now, maxAgeSec)
    if not maxAgeSec then
        return true
    end
    local ts = type(ev) == "table" and ev.timestamp or nil
    if type(ts) ~= "number" or ns.IsSecret(ts) or ts <= 0 then
        return false
    end
    return (now - ts) <= maxAgeSec
end

local function HasAtlas(name)
    return C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(name) ~= nil
end

local function ApplyCircleTexture(tex)
    if HasAtlas("WhiteCircle-RaidBlips") then
        tex:SetAtlas("WhiteCircle-RaidBlips", false)
    else
        tex:SetTexture("Interface\\CHARACTERFRAME\\TempPortraitAlphaMask")
        tex:SetTexCoord(0, 1, 0, 1)
    end
end

local function ComputeRelCanvasScale(canvas)
    local uiScale = UIParent and UIParent:GetEffectiveScale() or 1
    local canvasEffScale = canvas:GetEffectiveScale() or 1
    local relCanvasScale = (uiScale > 0 and canvasEffScale > 0)
        and (canvasEffScale / uiScale)
        or (WorldMapFrame and WorldMapFrame.GetCanvasScale and WorldMapFrame:GetCanvasScale())
        or 1
    return relCanvasScale, canvasEffScale
end

local function GetDesiredScreenScale(OM, stitched, viewMapID)
    if stitched and OM and type(OM.GetView) == "function" then
        local _, _, zoom = OM.GetView()
        if type(zoom) == "number" and zoom > 0 then
            -- Gently taper from 0.72 at world zoom (<=1.2) up to 1.0 at zone/terrain zoom (>=5.0)
            local t = math.max(0, math.min(1, (zoom - 1.2) / 3.8))
            return 0.72 + 0.28 * t, zoom
        end
        return 0.85, nil
    end

    local desired = 1.0
    local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(viewMapID)
    local mt = info and info.mapType
    if Enum and Enum.UIMapType then
        if mt == Enum.UIMapType.Cosmic or mt == Enum.UIMapType.World then
            desired = 0.72
        elseif mt == Enum.UIMapType.Continent then
            desired = 0.78
        end
    end
    return desired, nil
end

local function GetTargetFrameLevel(OM, stitched)
    local baseLevel = (OM and OM.version and OM.version >= 2 and stitched and type(OM.ArtTopLevel) == "function" and OM.ArtTopLevel()) or 2000
    return math.max(2100, baseLevel + 15)
end

local function PositionPin(pin, canvas, canvasW, canvasH, mx, my, pinScale)
    pin:SetScale(pinScale)
    pin:ClearAllPoints()
    pin:SetPoint("CENTER", canvas, "TOPLEFT", (canvasW * mx) / pinScale, -(canvasH * my) / pinScale)
end

local function PinOnEnter(self)
    local ev = self.pvpEvent
    if not ev then return end

    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")

    local evType = ev.type or ev.eventType or "KILL"
    local isKill = (evType == "KILL")
    local actor = ev.actor or "self"
    local header
    if actor == "duo" then
        header = isKill and "Duo Kill" or "Duo Death"
    elseif actor == "partner" then
        header = isKill and "Partner Kill" or "Partner Death"
    else
        header = isKill and "PvP Kill" or "PvP Death"
    end
    if ev.isTest then
        header = header .. " (Test)"
    end
    local hdrColor = isKill and KILL_COLOR or DEATH_COLOR
    GameTooltip:AddLine(header, hdrColor[1], hdrColor[2], hdrColor[3])

    local r, g, b = Theme.GetClassColor(ev.class)
    GameTooltip:AddLine(ev.name or "Unknown", r, g, b)

    local hasGuild = (ev.guild and ev.guild ~= "")
    local hasLevel = (type(ev.level) == "number" and ev.level > 0)
    if hasGuild and hasLevel then
        GameTooltip:AddLine(string.format("Level %d  <%s>", ev.level, ev.guild), 0.75, 0.78, 0.84)
    elseif hasLevel then
        GameTooltip:AddLine(string.format("Level %d", ev.level), 0.75, 0.78, 0.84)
    elseif hasGuild then
        GameTooltip:AddLine("<" .. ev.guild .. ">", 0.75, 0.78, 0.84)
    end

    local locText = (ev.subzone and ev.subzone ~= "" and ev.subzone) or (ev.zone and ev.zone ~= "" and ev.zone) or "Unknown"
    GameTooltip:AddDoubleLine("Subzone:", locText, 0.7, 0.7, 0.7, 1, 1, 1)
    GameTooltip:AddDoubleLine("When:", ns.FormatRelativeTime(ev.timestamp), 0.7, 0.7, 0.7, 1, 0.82, 0.3)
    GameTooltip:Show()
end

local function PinOnLeave(self)
    if GameTooltip:GetOwner() == self then
        GameTooltip:Hide()
    end
end

local function GetPooledPin(canvas)
    local pin = table.remove(pinPool)
    if not pin then
        pin = CreateFrame("Button", nil, canvas)
        pin:SetSize(PIN_SIZE, PIN_SIZE)
        pin:EnableMouse(true)

        local ring = pin:CreateTexture(nil, "BACKGROUND", nil, 0)
        ring:SetSize(PIN_SIZE, PIN_SIZE)
        ring:SetPoint("CENTER")
        ApplyCircleTexture(ring)
        pin.Ring = ring

        local backdrop = pin:CreateTexture(nil, "BACKGROUND", nil, 1)
        backdrop:SetSize(14, 14)
        backdrop:SetPoint("CENTER")
        ApplyCircleTexture(backdrop)
        backdrop:SetVertexColor(RING_BG_COLOR[1], RING_BG_COLOR[2], RING_BG_COLOR[3], RING_BG_COLOR[4])
        pin.Backdrop = backdrop

        local icon = pin:CreateTexture(nil, "ARTWORK", nil, 2)
        icon:SetSize(11, 11)
        icon:SetPoint("CENTER")
        pin.Icon = icon

        pin:SetScript("OnEnter", PinOnEnter)
        pin:SetScript("OnLeave", PinOnLeave)
    else
        pin:SetParent(canvas)
        pin:SetSize(PIN_SIZE, PIN_SIZE)
    end
    table.insert(activePins, pin)
    return pin
end

local function ClearPins()
    for i = 1, #activePins do
        local pin = activePins[i]
        if GameTooltip:GetOwner() == pin then
            GameTooltip:Hide()
        end
        pin:Hide()
        pin.pvpEvent = nil
        pin.mx = nil
        pin.my = nil
        table.insert(pinPool, pin)
    end
    wipe(activePins)
end

local function StopWatcher()
    watcherFrame:SetScript("OnUpdate", nil)
    lastEffScale = nil
    lastCanvasW = nil
    lastCanvasH = nil
    lastViewMapID = nil
    lastStitched = nil
    lastZoom = nil
end

local function StylePin(pin, ev, now)
    local evType = ev.type or ev.eventType or "KILL"
    local isKill = (evType == "KILL")

    if isKill then
        pin.Ring:SetVertexColor(KILL_COLOR[1], KILL_COLOR[2], KILL_COLOR[3], 0.95)
        if HasAtlas("pvptalents-warmode-swords") then
            pin.Icon:SetAtlas("pvptalents-warmode-swords", false)
        else
            pin.Icon:SetTexture("Interface\\GossipFrame\\BattleMasterGossipIcon")
            pin.Icon:SetTexCoord(0, 1, 0, 1)
        end
        pin.Icon:SetVertexColor(KILL_COLOR[1], KILL_COLOR[2], KILL_COLOR[3], 1)
    else
        pin.Ring:SetVertexColor(DEATH_COLOR[1], DEATH_COLOR[2], DEATH_COLOR[3], 0.95)
        pin.Icon:SetTexture("Interface\\TargetingFrame\\UI-TargetingFrame-Skull")
        pin.Icon:SetTexCoord(0, 1, 0, 1)
        pin.Icon:SetVertexColor(DEATH_COLOR[1], DEATH_COLOR[2], DEATH_COLOR[3], 1)
    end

    local age = now - (ev.timestamp or now)
    if age < 7200 then
        pin:SetAlpha(1.0)
    elseif age < 86400 then
        pin:SetAlpha(0.85)
    else
        pin:SetAlpha(0.60)
    end
end

local function ProjectEvent(ev, viewMapID, OM, stitched, isContinentView, viewContinentID)
    if type(ev) ~= "table" then return nil end
    local mapID = ev.mapID
    local x = ev.x
    local y = ev.y
    if type(mapID) ~= "number" or mapID <= 0 or ns.IsSecret(mapID) then return nil end
    if type(x) ~= "number" or type(y) ~= "number" or ns.IsSecret(x) or ns.IsSecret(y) then return nil end
    if x == 0 and y == 0 then return nil end

    if stitched and OM and type(OM.WorldFromMap) == "function" and type(OM.MapFromWorld) == "function" then
        local u, v = OM.WorldFromMap(mapID, x, y)
        if type(u) ~= "number" or type(v) ~= "number" then
            return nil
        end
        local mx, my = OM.MapFromWorld(viewMapID, u, v)
        if type(mx) ~= "number" or type(my) ~= "number" or mx ~= mx or my ~= my then
            return nil
        end
        -- Keep coordinates outside 0..1 on OpenMap's stitched canvas
        return mx, my
    end

    -- Stock Blizzard Map fallback
    if mapID == viewMapID then
        if x >= 0 and x <= 1 and y >= 0 and y <= 1 then
            return x, y
        end
        return nil
    elseif isContinentView and viewContinentID and scratchVec and C_Map and C_Map.GetWorldPosFromMapPos and C_Map.GetMapPosFromWorldPos then
        scratchVec:SetXY(x, y)
        local ok1, contID, worldPos = pcall(C_Map.GetWorldPosFromMapPos, mapID, scratchVec)
        if ok1 and contID == viewContinentID and worldPos then
            local ok2, _, mapPos = pcall(C_Map.GetMapPosFromWorldPos, contID, worldPos, viewMapID)
            if ok2 and mapPos then
                local mx, my = mapPos:GetXY()
                if type(mx) == "number" and type(my) == "number"
                    and not ns.IsSecret(mx) and not ns.IsSecret(my)
                    and mx >= 0 and mx <= 1 and my >= 0 and my <= 1 then
                    return mx, my
                end
            end
        end
    end

    return nil
end

local function RescaleActivePins(canvas, canvasW, canvasH, viewMapID, OM, stitched)
    if #activePins == 0 then return end
    local relCanvasScale = ComputeRelCanvasScale(canvas)
    local desiredScreenScale = GetDesiredScreenScale(OM, stitched, viewMapID)
    local pinScale = math.max(0.005, desiredScreenScale / relCanvasScale)
    local targetLevel = GetTargetFrameLevel(OM, stitched)

    for i = 1, #activePins do
        local pin = activePins[i]
        if pin.mx and pin.my then
            pin:SetFrameLevel(targetLevel)
            PositionPin(pin, canvas, canvasW, canvasH, pin.mx, pin.my, pinScale)
        end
    end
end

local function OnMapUpdate()
    if not WorldMapFrame or not WorldMapFrame:IsShown() or not IsPinsEnabled() then
        ClearPins()
        StopWatcher()
        return
    end

    local canvas = WorldMapFrame.GetCanvas and WorldMapFrame:GetCanvas()
    if not canvas then return end

    local canvasW = canvas:GetWidth() or 0
    local canvasH = canvas:GetHeight() or 0
    if canvasW <= 0 or canvasH <= 0 then return end

    local viewMapID = WorldMapFrame.GetMapID and WorldMapFrame:GetMapID()
    if not viewMapID or ns.IsSecret(viewMapID) then return end

    local OM = GetOpenMapAPI()
    local stitched = (OM and type(OM.IsStitched) == "function" and OM.IsStitched()) and true or false

    if viewMapID ~= lastViewMapID or stitched ~= lastStitched then
        RefreshWorldMap()
        return
    end

    local canvasEffScale = canvas:GetEffectiveScale() or 1
    local zoom = nil
    if stitched and OM and type(OM.GetView) == "function" then
        local _, _, z = OM.GetView()
        if type(z) == "number" then
            zoom = z
        end
    end

    local scaleChanged = not lastEffScale or math.abs(canvasEffScale - lastEffScale) > 1e-5
    local sizeChanged = not lastCanvasW or not lastCanvasH
        or math.abs(canvasW - lastCanvasW) > 1e-3
        or math.abs(canvasH - lastCanvasH) > 1e-3
    local zoomChanged = (zoom ~= lastZoom)
        and (not zoom or not lastZoom or math.abs(zoom - lastZoom) > 1e-4)

    if scaleChanged or sizeChanged or zoomChanged then
        lastEffScale = canvasEffScale
        lastCanvasW = canvasW
        lastCanvasH = canvasH
        lastZoom = zoom
        RescaleActivePins(canvas, canvasW, canvasH, viewMapID, OM, stitched)
    end
end

local function StartWatcher()
    if WorldMapFrame and WorldMapFrame:IsShown() and IsPinsEnabled() then
        watcherFrame:SetScript("OnUpdate", OnMapUpdate)
    else
        StopWatcher()
    end
end

RefreshWorldMap = function()
    ClearPins()

    if not WorldMapFrame or not WorldMapFrame:IsShown() or not IsPinsEnabled() then
        StopWatcher()
        return
    end

    local canvas = WorldMapFrame.GetCanvas and WorldMapFrame:GetCanvas()
    if not canvas then
        StopWatcher()
        return
    end

    local canvasW = canvas:GetWidth() or 0
    local canvasH = canvas:GetHeight() or 0
    if canvasW <= 0 or canvasH <= 0 then
        StartWatcher()
        return
    end

    local viewMapID = WorldMapFrame.GetMapID and WorldMapFrame:GetMapID()
    if not viewMapID or ns.IsSecret(viewMapID) then
        StopWatcher()
        return
    end

    local OM = GetOpenMapAPI()
    local stitched = (OM and type(OM.IsStitched) == "function" and OM.IsStitched()) and true or false

    local relCanvasScale, canvasEffScale = ComputeRelCanvasScale(canvas)
    local desiredScreenScale, zoom = GetDesiredScreenScale(OM, stitched, viewMapID)
    local pinScale = math.max(0.005, desiredScreenScale / relCanvasScale)
    local targetLevel = GetTargetFrameLevel(OM, stitched)

    lastEffScale = canvasEffScale
    lastCanvasW = canvasW
    lastCanvasH = canvasH
    lastViewMapID = viewMapID
    lastStitched = stitched
    lastZoom = zoom

    local isContinentView = false
    local viewContinentID = nil
    if not stitched and C_Map and C_Map.GetMapInfo and Enum and Enum.UIMapType then
        local mapInfo = C_Map.GetMapInfo(viewMapID)
        if mapInfo and mapInfo.mapType == Enum.UIMapType.Continent then
            isContinentView = true
            if centerVec and C_Map.GetWorldPosFromMapPos then
                local ok, contID = pcall(C_Map.GetWorldPosFromMapPos, viewMapID, centerVec)
                if ok and type(contID) == "number" then
                    viewContinentID = contID
                end
            end
        end
    end

    local events = ns.DB and ns.DB.GetPvpEvents and ns.DB.GetPvpEvents(true) or {}
    local now = ns.Now()
    local maxAgeSec = GetPinMaxAgeSeconds()

    for _, ev in ipairs(events) do
        if #activePins >= MAX_MAP_PINS then
            break
        end
        if IsEventWithinAgeLimit(ev, now, maxAgeSec) then
            local mx, my = ProjectEvent(ev, viewMapID, OM, stitched, isContinentView, viewContinentID)
            if mx and my then
                local pin = GetPooledPin(canvas)
                pin.pvpEvent = ev
                pin.mx = mx
                pin.my = my
                pin:SetFrameLevel(targetLevel)
                StylePin(pin, ev, now)
                PositionPin(pin, canvas, canvasW, canvasH, mx, my, pinScale)
                pin:Show()
            end
        end
    end

    StartWatcher()
end

local function TryRegisterOpenMap()
    local OM = GetOpenMapAPI()
    if not OM then return end

    if not omRegistered and type(OM.RegisterCallback) == "function" then
        OM.RegisterCallback(omCallbackOwner, "OpenMap_ViewChanged", function()
            if not WorldMapFrame or not WorldMapFrame:IsShown() or not IsPinsEnabled() then
                return
            end
            local canvas = WorldMapFrame.GetCanvas and WorldMapFrame:GetCanvas()
            local viewMapID = WorldMapFrame.GetMapID and WorldMapFrame:GetMapID()
            local stitched = (type(OM.IsStitched) == "function" and OM.IsStitched()) and true or false
            if viewMapID ~= lastViewMapID or stitched ~= lastStitched then
                RefreshWorldMap()
            elseif canvas then
                local cw = canvas:GetWidth() or 0
                local ch = canvas:GetHeight() or 0
                if cw > 0 and ch > 0 and viewMapID and not ns.IsSecret(viewMapID) then
                    RescaleActivePins(canvas, cw, ch, viewMapID, OM, stitched)
                end
            end
        end)

        OM.RegisterCallback(omCallbackOwner, "OpenMap_StitchedChanged", function()
            if WorldMapFrame and WorldMapFrame:IsShown() then
                RefreshWorldMap()
            end
        end)

        omRegistered = true
    end

    if not omToggleRegistered and OM.version and OM.version >= 5 and type(OM.RegisterMenuToggle) == "function" then
        pcall(OM.RegisterMenuToggle, "PVPAE", {
            id = "pvpae_pvp_events",
            label = "PVPAE PvP Events",
            icon = "Interface\\Icons\\Ability_Hunter_SniperShot",
            tab = "show",
            section = "PVPAE",
            get = function()
                return not ns.DB or ns.DB.GetSetting("showWorldMapPins") ~= false
            end,
            set = function(val)
                if ns.DB then
                    ns.DB.SetSetting("showWorldMapPins", val == true)
                end
                ns.Fire("MAP_SETTINGS_CHANGED")
            end,
        })
        omToggleRegistered = true
    end
end

local function InitWorldMapIntegration()
    if worldMapHooked or not WorldMapFrame then return end
    worldMapHooked = true

    WorldMapFrame:HookScript("OnShow", function()
        TryRegisterOpenMap()
        RefreshWorldMap()
    end)

    WorldMapFrame:HookScript("OnHide", function()
        ClearPins()
        StopWatcher()
    end)

    if WorldMapFrame.SetMapID then
        hooksecurefunc(WorldMapFrame, "SetMapID", function()
            if WorldMapFrame:IsShown() then
                RefreshWorldMap()
            end
        end)
    end

    TryRegisterOpenMap()
end

ns.On("PLAYER_LOGIN", InitWorldMapIntegration)

ns.On("PLAYER_ENTERING_WORLD", function()
    if IsInInstance() then
        ClearPins()
        StopWatcher()
    elseif WorldMapFrame and WorldMapFrame:IsShown() then
        RefreshWorldMap()
    end
end)

ns.On("MAP_SETTINGS_CHANGED", function()
    if not IsPinsEnabled() then
        ClearPins()
        StopWatcher()
    elseif WorldMapFrame and WorldMapFrame:IsShown() then
        RefreshWorldMap()
    end
end)

ns.On("SETTING_CHANGED", function(key)
    if key == "worldMapPinMaxAgeDays" then
        if WorldMapFrame and WorldMapFrame:IsShown() and IsPinsEnabled() then
            RefreshWorldMap()
        end
    end
end)

ns.On("PVP_EVENT_ADDED", function()
    if WorldMapFrame and WorldMapFrame:IsShown() then
        RefreshWorldMap()
    end
end)

ns.On("INTEL_CLEARED", function()
    if WorldMapFrame and WorldMapFrame:IsShown() then
        RefreshWorldMap()
    end
end)

ns.On("PVP_HISTORY_CHANGED", function()
    if WorldMapFrame and WorldMapFrame:IsShown() then
        RefreshWorldMap()
    end
end)

ns.On("TEST_TRIGGERED", function()
    if WorldMapFrame and WorldMapFrame:IsShown() then
        RefreshWorldMap()
    end
end)
