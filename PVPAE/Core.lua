local addonName, ns = ...

ns.ADDON_NAME = addonName
ns.PREFIX = "PVPAE1"
ns.VERSION = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(addonName, "Version") or "1.0.0"

local isSecret = issecretvalue or function() return false end
ns.IsSecret = isSecret

-- Internal Pub/Sub Event Bus
local listeners = {}

function ns.On(event, fn)
    if type(event) ~= "string" or type(fn) ~= "function" then return end
    if not listeners[event] then
        listeners[event] = {}
    end
    table.insert(listeners[event], fn)
end

function ns.Fire(event, ...)
    local list = listeners[event]
    if not list then return end
    for i = 1, #list do
        local ok, err = pcall(list[i], ...)
        if not ok then
            local handler = geterrorhandler and geterrorhandler()
            if handler then
                handler(err)
            end
        end
    end
end

-- Chat Output
function ns.Print(msg)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cffd4af37[PVPAE]|r " .. tostring(msg or ""))
    end
end

-- Safe Value & Name Normalization ("First Last", never split on '-' or whitespace)
function ns.SafeVal(val)
    if val == nil or isSecret(val) then
        return nil
    end
    return val
end

function ns.NormalizeName(name)
    if not name or isSecret(name) or type(name) ~= "string" then
        return nil
    end
    local trimmed = name:match("^%s*(.-)%s*$")
    if not trimmed or trimmed == "" then
        return nil
    end
    return string.lower(trimmed)
end

-- Central Secret-Value-Safe Unit Reader
function ns.GetSafeUnitInfo(unit)
    if not unit or isSecret(unit) then return nil end

    local exists = UnitExists(unit)
    if isSecret(exists) or not exists then return nil end

    local guid = UnitGUID(unit)
    if not guid or isSecret(guid) then return nil end

    local name = (GetUnitName and GetUnitName(unit, false)) or UnitName(unit)
    if not name or isSecret(name) then return nil end

    local normName = ns.NormalizeName(name)
    if not normName then return nil end

    local className, classFile = UnitClass(unit)
    if isSecret(className) then className = nil end
    if isSecret(classFile) then classFile = nil end

    local level = UnitLevel(unit)
    if isSecret(level) or type(level) ~= "number" then level = 0 end

    local guild = GetGuildInfo(unit)
    if isSecret(guild) or type(guild) ~= "string" then guild = "" end

    local isPlayer = UnitIsPlayer(unit)
    if isSecret(isPlayer) then isPlayer = false end

    local isEnemy = UnitIsEnemy("player", unit)
    if isSecret(isEnemy) then isEnemy = false end

    local canAttack = UnitCanAttack("player", unit)
    if isSecret(canAttack) then canAttack = false end

    local isDead = UnitIsDeadOrGhost(unit)
    if isSecret(isDead) then isDead = false end

    local isConnected = UnitIsConnected(unit)
    if isSecret(isConnected) then isConnected = false end

    local faction = UnitFactionGroup(unit)
    if isSecret(faction) then faction = nil end

    return {
        unit = unit,
        guid = guid,
        name = name,
        normName = normName,
        class = classFile or "WARRIOR",
        className = className or "Unknown",
        level = level,
        guild = guild,
        isPlayer = (isPlayer == true),
        isEnemy = (isEnemy == true) or (canAttack == true),
        isDead = (isDead == true),
        isConnected = (isConnected == true),
        faction = faction,
    }
end

-- Nil-Safe Map & Zone Helpers
function ns.GetSafeZoneText()
    local subzone = GetSubZoneText()
    if isSecret(subzone) or type(subzone) ~= "string" then subzone = "" end
    local zone = GetRealZoneText()
    if isSecret(zone) or type(zone) ~= "string" then zone = "" end
    if zone == "" then
        local zt = GetZoneText()
        if not isSecret(zt) and type(zt) == "string" then zone = zt end
    end
    return subzone, zone
end

function ns.GetSafePlayerPosition()
    local mapID = C_Map.GetBestMapForUnit("player")
    if not mapID or isSecret(mapID) then
        return nil
    end

    local pos = C_Map.GetPlayerMapPosition(mapID, "player")
    if not pos then
        return nil
    end

    local x, y = pos:GetXY()
    if not x or not y or isSecret(x) or isSecret(y) or (x == 0 and y == 0) then
        return nil
    end

    local mapInfo = C_Map.GetMapInfo(mapID)
    local mapName = (mapInfo and not isSecret(mapInfo.name) and mapInfo.name) or ""
    local subzone, realZone = ns.GetSafeZoneText()

    return {
        mapID = mapID,
        x = x,
        y = y,
        zone = (realZone ~= "" and realZone) or mapName,
        subzone = (subzone ~= "" and subzone) or mapName,
    }
end

-- Time & Formatting Helpers
function ns.Now()
    return time()
end

function ns.FormatRelativeTime(ts)
    if not ts or ts <= 0 then return "Never" end
    local diff = time() - ts
    if diff < 0 then diff = 0 end
    if diff < 10 then return "just now"
    elseif diff < 60 then return string.format("%ds ago", diff)
    elseif diff < 3600 then return string.format("%dm ago", math.floor(diff / 60))
    elseif diff < 86400 then return string.format("%dh ago", math.floor(diff / 3600))
    else return string.format("%dd ago", math.floor(diff / 86400))
    end
end

function ns.GetCardinalDirection(dx, dy)
    -- Map coordinates: +x = East, +y = South (-y = North)
    if not dx or not dy then return "N/A" end
    if math.abs(dx) < 0.0005 and math.abs(dy) < 0.0005 then
        return "HERE"
    end
    local angle = math.atan2(-dy, dx) -- 0 = East, pi/2 = North
    local deg = math.deg(angle)
    if deg < 0 then deg = deg + 360 end
    -- Rotate so 0 = North, clockwise
    local compass = (450 - deg) % 360
    local dirs = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" }
    local idx = math.floor((compass + 22.5) / 45) % 8 + 1
    return dirs[idx]
end

-- Neutral-Hub Detection
ns.DEFAULT_NEUTRAL_HUBS = {
    ["gadgetzan"] = true,
    ["ratchet"] = true,
    ["booty bay"] = true,
    ["everlook"] = true,
    ["light's hope chapel"] = true,
    ["cenarion hold"] = true,
    ["shattrath city"] = true,
    ["dalaran"] = true,
    ["thorium point"] = true,
}

function ns.IsNeutralHub()
    local getPvpInfo = (C_PvP and C_PvP.GetZonePVPInfo) or GetZonePVPInfo
    local pvpType = getPvpInfo and getPvpInfo() or nil
    if pvpType and not isSecret(pvpType) and pvpType == "sanctuary" then
        return true
    end
    local subzone, zone = ns.GetSafeZoneText()
    local normSub = ns.NormalizeName(subzone)
    local normZone = ns.NormalizeName(zone)
    local customHubs = ns.DB and ns.DB.GetSetting and ns.DB.GetSetting("neutralHubs")
    if normSub and (ns.DEFAULT_NEUTRAL_HUBS[normSub] or (customHubs and customHubs[normSub])) then
        return true
    end
    if normZone and (ns.DEFAULT_NEUTRAL_HUBS[normZone] or (customHubs and customHubs[normZone])) then
        return true
    end
    return false
end

-- Sound System
ns.SOUND_OPTIONS = {
    { key = "RAID_WARNING", label = "Raid Warning", kit = SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959 },
    { key = "ALARM",        label = "Alarm Bell",   kit = SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_3 or 12867 },
    { key = "READY_CHECK",  label = "Ready Check",  kit = SOUNDKIT and SOUNDKIT.READY_CHECK or 8960 },
    { key = "PVP_QUEUE",    label = "PvP Horn",     kit = SOUNDKIT and SOUNDKIT.PVP_THROUGH_QUEUE or 8458 },
    { key = "WHISPER",      label = "Whisper Ping", kit = SOUNDKIT and SOUNDKIT.TELL_MESSAGE or 3081 },
    { key = "NONE",         label = "Silent (None)", kit = nil },
}

function ns.PlayAlertSound(forcePreview)
    local soundKey = (ns.DB and ns.DB.GetSetting and ns.DB.GetSetting("soundKey")) or "RAID_WARNING"
    if soundKey == "NONE" then return end

    if not forcePreview then
        local muteHubs = ns.DB and ns.DB.GetSetting and ns.DB.GetSetting("muteNeutralHubs")
        if muteHubs and ns.IsNeutralHub() then
            return
        end
    end

    for _, opt in ipairs(ns.SOUND_OPTIONS) do
        if opt.key == soundKey and opt.kit then
            PlaySound(opt.kit, "Master")
            return
        end
    end
end

-- Self-Test Routine (/pvpae test or /kos test)
function ns.RunSelfTest()
    if IsInInstance() then
        ns.Print("Test skipped: currently inside an instance.")
        return
    end

    local pos = ns.GetSafePlayerPosition()
    local mapID = pos and pos.mapID or 1453
    local x = pos and pos.x or 0.52
    local y = pos and pos.y or 0.48
    local zone = pos and pos.zone or "Test Zone"
    local subzone = pos and pos.subzone or "Test Subzone"

    local mockTarget = {
        guid = "Player-0000-TEST0001",
        name = "Vaelen Shadowstep",
        normName = "vaelen shadowstep",
        class = "ROGUE",
        className = "Rogue",
        level = 60,
        guild = "Crimson Syndicate",
        tier = 3,
        reason = "Test Arch-Nemesis (Simulated Ambush)",
        addedBy = "Self",
        kills = { self = 3, partner = 2 },
        deaths = { self = 1, partner = 0 },
        associates = { ["Player-0000-TEST0002"] = "Mirella Frost" },
        updatedAt = ns.Now(),
        deleted = false,
    }

    local mockSighting = {
        guid = mockTarget.guid,
        name = mockTarget.name,
        class = mockTarget.class,
        level = mockTarget.level,
        guild = mockTarget.guild,
        tier = mockTarget.tier,
        mapID = mapID,
        x = x,
        y = y,
        zone = zone,
        subzone = subzone,
        packDetected = true,
        packCount = 3,
        reporter = "Test",
        timestamp = ns.Now(),
        isTest = true,
    }

    -- Add a second historical point slightly offset so WorldMap vector arrow renders
    local prevSighting = {
        guid = mockTarget.guid,
        name = mockTarget.name,
        class = mockTarget.class,
        level = mockTarget.level,
        guild = mockTarget.guild,
        tier = mockTarget.tier,
        mapID = mapID,
        x = math.max(0.05, x - 0.04),
        y = math.max(0.05, y - 0.03),
        zone = zone,
        subzone = subzone,
        packDetected = false,
        packCount = 1,
        reporter = "Test",
        timestamp = ns.Now() - 180,
        isTest = true,
    }

    local pLevel = UnitLevel("player")
    if isSecret(pLevel) or type(pLevel) ~= "number" or pLevel <= 0 then pLevel = 60 end

    local mockPvpEvent = {
        type = "KILL",
        eventType = "KILL",
        actor = "self",
        guid = mockTarget.guid,
        name = mockTarget.name,
        normName = mockTarget.normName,
        class = mockTarget.class,
        level = mockTarget.level,
        guild = mockTarget.guild,
        playerLevel = pLevel,
        wasKOS = true,
        tier = mockTarget.tier,
        mapID = mapID,
        x = x,
        y = y,
        zone = zone,
        subzone = subzone,
        timestamp = ns.Now(),
        isTest = true,
    }

    if ns.DB and ns.DB.RecordPvPEvent then
        local now = ns.Now()
        local sampleEvents = {
            {
                type = "KILL", actor = "duo", guid = "Player-0000-TEST0002",
                name = "Mirella Frost", class = "MAGE", level = 60, guild = "Crimson Syndicate",
                playerLevel = pLevel, wasKOS = false, mapID = mapID,
                x = math.min(0.95, x + 0.03), y = math.max(0.05, y - 0.02),
                zone = zone, subzone = subzone, timestamp = now - 120, isTest = true,
            },
            {
                type = "KILL", actor = "self", guid = "Player-0000-TEST0002",
                name = "Mirella Frost", class = "MAGE", level = 60, guild = "Crimson Syndicate",
                playerLevel = pLevel, wasKOS = false, mapID = mapID,
                x = math.min(0.95, x + 0.02), y = math.min(0.95, y + 0.02),
                zone = zone, subzone = subzone, timestamp = now - 360, isTest = true,
            },
            {
                type = "DEATH", actor = "self", guid = "Player-0000-TEST0003",
                name = "Kaelen Sunfire", class = "PALADIN", level = 60, guild = "Silver Dawn",
                playerLevel = pLevel, wasKOS = false, mapID = mapID,
                x = math.max(0.05, x - 0.03), y = math.min(0.95, y + 0.03),
                zone = zone, subzone = "Crossroads", timestamp = now - 600, isTest = true,
            },
            {
                type = "DEATH", actor = "partner", guid = "Player-0000-TEST0003",
                name = "Kaelen Sunfire", class = "PALADIN", level = 60, guild = "Silver Dawn",
                playerLevel = pLevel, wasKOS = false, mapID = mapID,
                x = math.max(0.05, x - 0.02), y = math.min(0.95, y + 0.02),
                zone = zone, subzone = "Crossroads", timestamp = now - 900, isTest = true,
            },
            {
                type = "KILL", actor = "partner", guid = "Player-0000-TEST0004",
                name = "Gorak Ironjaw", class = "WARRIOR", level = 59, guild = "Bloodfist Clan",
                playerLevel = pLevel, wasKOS = false, mapID = mapID,
                x = math.min(0.95, x + 0.04), y = math.min(0.95, y + 0.01),
                zone = zone, subzone = subzone, timestamp = now - 1500, isTest = true,
            },
            {
                type = "KILL", actor = "duo", guid = "Player-0000-TEST0001",
                name = mockTarget.name, class = mockTarget.class, level = 60, guild = mockTarget.guild,
                playerLevel = pLevel, wasKOS = true, mapID = mapID,
                x = math.max(0.05, x - 0.01), y = math.max(0.05, y - 0.03),
                zone = zone, subzone = subzone, timestamp = now - 2400, isTest = true,
            },
        }
        for i = #sampleEvents, 1, -1 do
            ns.DB.RecordPvPEvent(sampleEvents[i])
        end
    end

    ns.Fire("TEST_TRIGGERED", mockTarget, mockSighting, prevSighting, mockPvpEvent)
    ns.Print("Self-test triggered: Alert Banner, Nameplate Preview, World Map Pin, and PvP History test data.")
end

-- Slash Commands (/pvpae and /kos)
SLASH_PVPAE1 = "/pvpae"
SLASH_PVPAE2 = "/kos"
SlashCmdList["PVPAE"] = function(msg)
    local raw = (msg or ""):match("^%s*(.-)%s*$")
    local cmd, rest = raw:match("^(%S+)%s*(.-)$")
    cmd = cmd and string.lower(cmd) or ""

    if cmd == "" then
        ns.Fire("UI_TOGGLE_MAIN")
    elseif cmd == "add" then
        ns.Fire("UI_OPEN_QUICK_ADD", rest ~= "" and rest or nil)
    elseif cmd == "addguild" then
        local guildPrefill = rest ~= "" and rest or nil
        if not guildPrefill then
            local tInfo = ns.GetSafeUnitInfo("target")
            if tInfo and tInfo.isPlayer and tInfo.guild and tInfo.guild ~= "" then
                guildPrefill = tInfo.guild
            end
        end
        ns.Fire("UI_OPEN_GUILD_MODAL", guildPrefill and { name = guildPrefill } or nil)
    elseif cmd == "remove" then
        local info = ns.GetSafeUnitInfo("target")
        if info and ns.DB then
            local ok = ns.DB.DeleteTarget(info.guid, info.normName)
            if ok then
                ns.Print("Removed " .. info.name .. " from KOS list.")
            else
                ns.Print(info.name .. " is not on your KOS list.")
            end
        else
            ns.Print("Target a player to remove, or use the main window (/pvpae).")
        end
    elseif cmd == "sync" then
        ns.Fire("SYNC_REQUEST_NOW")
    elseif cmd == "unsnooze" then
        if ns.Alerts and ns.Alerts.ClearSnooze then
            if ns.Alerts.ClearSnooze() then
                ns.Print("KOS pop-over alert snooze cleared.")
            else
                ns.Print("KOS pop-over alerts are not currently snoozed.")
            end
        end
    elseif cmd == "test" or cmd == "teststats" then
        ns.RunSelfTest()
    else
        ns.Print("Commands: /pvpae (toggle), /pvpae add [reason], /pvpae addguild [Guild Name], /pvpae remove, /pvpae sync, /pvpae unsnooze, /pvpae test")
    end
end

-- Core Lifecycle Frame
local coreFrame = CreateFrame("Frame")
coreFrame:RegisterEvent("ADDON_LOADED")
coreFrame:RegisterEvent("PLAYER_LOGIN")
coreFrame:RegisterEvent("PLAYER_ENTERING_WORLD")

coreFrame:SetScript("OnEvent", function(self, event, arg1, ...)
    if event == "ADDON_LOADED" then
        if arg1 == addonName then
            C_ChatInfo.RegisterAddonMessagePrefix(ns.PREFIX)
            ns.Fire("ADDON_LOADED_PVPAE")
        end
    elseif event == "PLAYER_LOGIN" then
        ns.Fire("PLAYER_LOGIN")
    elseif event == "PLAYER_ENTERING_WORLD" then
        ns.Fire("PLAYER_ENTERING_WORLD", arg1, ...)
    end
end)
