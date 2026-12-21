local addonName, ns = ...

local Detector = {}
ns.Detector = Detector

local SIGHTING_COOLDOWN = 60
local GUILD_AUDIO_COOLDOWN = 10
local LOCK_ON_COOLDOWN = 12
local HOSTILE_CACHE_TTL = 30

local sightingCooldowns = {}   -- [guid] = GetTime()
local guildAudioCooldowns = {} -- [normGuildName] = GetTime()
local lockOnCooldowns = {}  -- [guid] = GetTime()
local recentHostiles = {}   -- [guid] = { info = info, seenAt = GetTime() }
local killCreditDedup = {}  -- [guid] = GetTime()
local lastPvpKillAt = 0
local pendingBloodDebt = nil

local function GetNamePlateUnit(plate)
    if not plate or plate:IsForbidden() then return nil end
    local unit = plate.unitToken or (plate.UnitFrame and plate.UnitFrame.unit)
    if unit and not ns.IsSecret(unit) then
        return unit
    end
    return nil
end

local function SweepHostileNamePlates()
    local hostiles = {}
    local plates = C_NamePlate.GetNamePlates()
    if not plates then return hostiles end
    for _, plate in ipairs(plates) do
        if plate and not plate:IsForbidden() then
            local unit = GetNamePlateUnit(plate)
            if unit then
                local info = ns.GetSafeUnitInfo(unit)
                if info and info.isPlayer and info.isEnemy and not info.isDead then
                    table.insert(hostiles, info)
                    recentHostiles[info.guid] = { info = info, seenAt = GetTime() }
                end
            end
        end
    end
    return hostiles
end

local function RecordHostile(info)
    if not info or not info.guid then return end
    local now = GetTime()
    recentHostiles[info.guid] = { info = info, seenAt = now }
    -- Opportunistic prune of entries older than 30s
    for g, entry in pairs(recentHostiles) do
        if (now - entry.seenAt) > HOSTILE_CACHE_TTL then
            recentHostiles[g] = nil
        end
    end
end

local function ResolveEnemyInfoByGUID(guid)
    if not guid or ns.IsSecret(guid) then return nil, nil end
    local now = GetTime()
    local cached = recentHostiles[guid]
    if cached and (now - cached.seenAt) <= HOSTILE_CACHE_TTL then
        local rec = ns.DB and ns.DB.GetTarget(guid, cached.info.normName, false)
        return cached.info, rec
    end

    local plates = C_NamePlate.GetNamePlates()
    if plates then
        for _, plate in ipairs(plates) do
            local unit = GetNamePlateUnit(plate)
            if unit then
                local info = ns.GetSafeUnitInfo(unit)
                if info and info.guid == guid and info.isPlayer and info.isEnemy then
                    RecordHostile(info)
                    local rec = ns.DB and ns.DB.GetTarget(guid, info.normName, false)
                    return info, rec
                end
            end
        end
    end

    for _, unit in ipairs({ "target", "mouseover", "softenemy" }) do
        local info = ns.GetSafeUnitInfo(unit)
        if info and info.guid == guid and info.isPlayer and info.isEnemy then
            RecordHostile(info)
            local rec = ns.DB and ns.DB.GetTarget(guid, info.normName, false)
            return info, rec
        end
    end

    local rec = ns.DB and ns.DB.GetTarget(guid, nil, false)
    if rec then
        return nil, rec
    end
    return nil, nil
end

function Detector.PlayGuildAlertSound(normGuildName)
    local now = GetTime()
    if normGuildName and guildAudioCooldowns[normGuildName] and (now - guildAudioCooldowns[normGuildName]) < GUILD_AUDIO_COOLDOWN then
        return false
    end
    if normGuildName then
        guildAudioCooldowns[normGuildName] = now
    end
    ns.PlayAlertSound(false)
    return true
end

local function ScanUnit(unit)
    if IsInInstance() then return end
    local info = ns.GetSafeUnitInfo(unit)
    if not info or not info.isPlayer then return end

    if info.isEnemy then
        RecordHostile(info)
    end

    -- Priority 1: Individual KOS Target
    local rec = ns.DB and ns.DB.GetTarget(info.guid, info.normName, false)
    if rec then
        -- Migrate placeholder key if target was added by name only
        if rec.guid ~= info.guid then
            rec = ns.DB.UpsertTarget({
                guid = info.guid,
                name = info.name,
                class = info.class,
                guild = info.guild,
                tier = rec.tier,
                reason = rec.reason,
                addedBy = rec.addedBy,
            }, false)
        end

        -- Decouple per-GUID sighting logging throttle from global KOS alert cooldown/snooze
        local now = GetTime()
        local shouldRecordSighting = (not sightingCooldowns[info.guid]) or ((now - sightingCooldowns[info.guid]) >= SIGHTING_COOLDOWN)
        local canAlert = not (ns.Alerts and ns.Alerts.IsKosAlertSuppressed and ns.Alerts.IsKosAlertSuppressed(now))
        if not shouldRecordSighting and not canAlert then
            return
        end

        -- Pack Detection via C_NamePlate sweep
        local hostiles = SweepHostileNamePlates()
        local packCount = #hostiles
        local packDetected = packCount >= 2

        local pos = ns.GetSafePlayerPosition()
        local subzone, zone = ns.GetSafeZoneText()
        local sighting = {
            guid = rec.guid,
            name = info.name,
            class = info.class,
            level = info.level,
            guild = info.guild,
            tier = rec.tier or 2,
            mapID = pos and pos.mapID or 0,
            x = pos and pos.x or 0,
            y = pos and pos.y or 0,
            zone = (pos and pos.zone) or zone,
            subzone = (pos and pos.subzone) or subzone,
            packDetected = packDetected,
            packCount = packCount,
            reporter = "Self",
            timestamp = ns.Now(),
        }

        if shouldRecordSighting then
            sightingCooldowns[info.guid] = now
            if packDetected then
                for _, other in ipairs(hostiles) do
                    if other.guid ~= info.guid then
                        ns.DB.AddAssociate(rec.guid, other.guid, other.name)
                    end
                end
            end
            ns.DB.AddSighting(sighting)
            if ns.Sync and ns.Sync.PushSighting then
                ns.Sync.PushSighting(sighting)
            end
        end

        if canAlert then
            ns.Fire("KOS_DETECTED", rec, sighting, info)
        end
        return
    end

    -- Priority 2: Manual KOS Guild Member (respects Friendly-Player KOS Testing Mode)
    if info.guild and info.guild ~= "" and ns.DB and ns.DB.GetGuildThreat then
        local guildThreat = ns.DB.GetGuildThreat(info.guild)
        if guildThreat and guildThreat.isManual then
            if ns.DB.GetSetting("alertOnGuildMembers") == false then
                return
            end

            -- Decouple per-GUID sighting logging throttle from global KOS alert cooldown/snooze
            local now = GetTime()
            local shouldRecordSighting = (not sightingCooldowns[info.guid]) or ((now - sightingCooldowns[info.guid]) >= SIGHTING_COOLDOWN)
            local canAlert = not (ns.Alerts and ns.Alerts.IsKosAlertSuppressed and ns.Alerts.IsKosAlertSuppressed(now))
            if not shouldRecordSighting and not canAlert then
                return
            end

            local hostiles = SweepHostileNamePlates()
            local packCount = #hostiles
            local packDetected = packCount >= 2

            local manualRec = guildThreat.manualRecord
            local pos = ns.GetSafePlayerPosition()
            local subzone, zone = ns.GetSafeZoneText()
            local sighting = {
                guid = info.guid,
                name = info.name,
                class = info.class,
                level = info.level,
                guild = info.guild,
                tier = manualRec.tier or 2,
                mapID = pos and pos.mapID or 0,
                x = pos and pos.x or 0,
                y = pos and pos.y or 0,
                zone = (pos and pos.zone) or zone,
                subzone = (pos and pos.subzone) or subzone,
                packDetected = packDetected,
                packCount = packCount,
                reporter = "Self",
                timestamp = ns.Now(),
                isGuildKos = true,
                guildName = manualRec.name or info.guild,
                guildNormName = guildThreat.normName,
                guildReason = manualRec.reason or "",
            }

            if shouldRecordSighting then
                sightingCooldowns[info.guid] = now
                ns.DB.AddSighting(sighting)
                if ns.Sync and ns.Sync.PushSighting then
                    ns.Sync.PushSighting(sighting)
                end
            end

            if canAlert then
                local guildAlertRec = {
                    guid = info.guid,
                    name = info.name,
                    class = info.class,
                    guild = manualRec.name or info.guild,
                    tier = manualRec.tier or 2,
                    reason = manualRec.reason or "",
                    isGuildKos = true,
                    guildRecord = manualRec,
                    kosMemberCount = guildThreat.kosMemberCount or 0,
                }
                ns.Fire("KOS_DETECTED", guildAlertRec, sighting, info)
            end
            return
        end
    end
    -- Priority 3 (Auto-Flagged Hostile Guild) & Priority 4 (Known Associate):
    -- Do not fire full alert banners or audio alarms; handled silently by nameplates & tooltips.
end

local function CheckLockOn(unit)
    if IsInInstance() then return end
    if not unit or ns.IsSecret(unit) then return end
    -- Only check units in nameplate/nearby range
    if not unit:match("^nameplate") and unit ~= "target" and unit ~= "mouseover" then
        return
    end

    local attacker = ns.GetSafeUnitInfo(unit)
    if not attacker or not attacker.isPlayer or not attacker.isEnemy or attacker.isDead then
        return
    end
    RecordHostile(attacker)

    local targetOfAttacker = ns.GetSafeUnitInfo(unit .. "target")
    if not targetOfAttacker then return end
    if targetOfAttacker.isPlayer and targetOfAttacker.isEnemy then
        RecordHostile(targetOfAttacker)
    end

    local playerInfo = ns.GetSafeUnitInfo("player")
    local partnerNorm = ns.Sync and ns.NormalizeName and ns.NormalizeName(ns.Sync.GetPartnerName())
    local isTargetingSelf = playerInfo and (targetOfAttacker.guid == playerInfo.guid)
    local isTargetingPartner = partnerNorm and partnerNorm ~= "" and (targetOfAttacker.normName == partnerNorm)

    if not isTargetingSelf and not isTargetingPartner then return end

    local now = GetTime()
    if lockOnCooldowns[attacker.guid] and (now - lockOnCooldowns[attacker.guid]) < LOCK_ON_COOLDOWN then
        return
    end
    lockOnCooldowns[attacker.guid] = now

    ns.Fire("LOCK_ON_WARNING", attacker, isTargetingPartner and not isTargetingSelf)
end

local function ConfirmKill(guid, normName, victimInfo)
    if not guid or ns.IsSecret(guid) then return end
    local now = GetTime()
    if killCreditDedup[guid] and (now - killCreditDedup[guid]) < 10 then
        return
    end
    killCreditDedup[guid] = now

    local cached = (recentHostiles[guid] and recentHostiles[guid].info) or victimInfo
    local resolvedNorm = normName or (cached and cached.normName)
    local rec = ns.DB and ns.DB.RecordKill(guid, resolvedNorm, false)
    local wasKOS = (rec ~= nil)
    if rec then
        ns.Print(string.format("Kill confirmed on KOS target %s!", rec.name))
    end

    if ns.DB and ns.DB.RecordPvPEvent then
        local pLevel = UnitLevel("player")
        if ns.IsSecret(pLevel) or type(pLevel) ~= "number" then pLevel = 0 end
        local pos = ns.GetSafePlayerPosition()
        local subzone, zone = ns.GetSafeZoneText()
        local savedEv = ns.DB.RecordPvPEvent({
            type = "KILL",
            eventType = "KILL",
            actor = "self",
            guid = (rec and rec.guid) or guid,
            name = (rec and rec.name) or (cached and cached.name) or "Unknown",
            normName = (rec and rec.normName) or resolvedNorm or "",
            class = (rec and rec.class) or (cached and cached.class) or "WARRIOR",
            level = (cached and cached.level) or 0,
            guild = (rec and rec.guild and rec.guild ~= "" and rec.guild) or (cached and cached.guild) or "",
            playerLevel = pLevel,
            wasKOS = wasKOS,
            tier = rec and rec.tier or nil,
            mapID = pos and pos.mapID or 0,
            x = pos and pos.x or 0,
            y = pos and pos.y or 0,
            zone = (pos and pos.zone) or zone,
            subzone = (pos and pos.subzone) or subzone,
            timestamp = ns.Now(),
        })
        if savedEv and ns.Sync and ns.Sync.PushPvPEvent then
            ns.Sync.PushPvPEvent(savedEv, "KILL")
        end
    end
end

-- Event Frame
local detFrame = CreateFrame("Frame")
detFrame:RegisterEvent("NAME_PLATE_UNIT_ADDED")
detFrame:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
detFrame:RegisterEvent("PLAYER_TARGET_CHANGED")
detFrame:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
detFrame:RegisterEvent("UNIT_TARGET")
detFrame:RegisterEvent("PLAYER_SOFT_ENEMY_CHANGED")
detFrame:RegisterEvent("PARTY_KILL")
detFrame:RegisterEvent("PLAYER_PVP_KILLS_CHANGED")
detFrame:RegisterEvent("CHAT_MSG_COMBAT_HONOR_GAIN")
detFrame:RegisterEvent("UNIT_DIED")
detFrame:RegisterEvent("PLAYER_DEAD")
detFrame:RegisterEvent("PLAYER_ALIVE")
detFrame:RegisterEvent("PLAYER_UNGHOST")

detFrame:SetScript("OnEvent", function(self, event, arg1, arg2)
    if event == "NAME_PLATE_UNIT_REMOVED" then
        if arg1 and not ns.IsSecret(arg1) then
            local plate = C_NamePlate.GetNamePlateForUnit(arg1)
            if plate and not plate:IsForbidden() then
                ns.Fire("NAMEPLATE_DETACH", plate, arg1)
            end
        end
        return
    end

    if IsInInstance() then return end

    if event == "NAME_PLATE_UNIT_ADDED" then
        if arg1 and not ns.IsSecret(arg1) then
            local plate = C_NamePlate.GetNamePlateForUnit(arg1)
            if plate and not plate:IsForbidden() then
                local info = ns.GetSafeUnitInfo(arg1)
                ns.Fire("NAMEPLATE_ATTACH", plate, arg1, info)
                ScanUnit(arg1)
            end
        end
    elseif event == "PLAYER_TARGET_CHANGED" then
        ScanUnit("target")
    elseif event == "UPDATE_MOUSEOVER_UNIT" then
        ScanUnit("mouseover")
    elseif event == "PLAYER_SOFT_ENEMY_CHANGED" then
        ScanUnit("softenemy")
    elseif event == "UNIT_TARGET" then
        CheckLockOn(arg1)
    elseif event == "PARTY_KILL" then
        if arg1 and ns.IsSecret(arg1) then
            arg1 = nil
        end
        if arg2 and not ns.IsSecret(arg2) then
            local victimInfo, rec = ResolveEnemyInfoByGUID(arg2)
            if victimInfo or rec then
                ConfirmKill((rec and rec.guid) or arg2, (rec and rec.normName) or (victimInfo and victimInfo.normName), victimInfo)
            end
        end
    elseif event == "PLAYER_PVP_KILLS_CHANGED" or event == "CHAT_MSG_COMBAT_HONOR_GAIN" then
        lastPvpKillAt = GetTime()
    elseif event == "UNIT_DIED" then
        if arg1 and not ns.IsSecret(arg1) then
            local info = ns.GetSafeUnitInfo(arg1)
            if info and info.isPlayer and info.isEnemy then
                RecordHostile(info)
                local rec = ns.DB and ns.DB.GetTarget(info.guid, info.normName, false)
                local capturedGuid = (rec and rec.guid) or info.guid
                local capturedNorm = (rec and rec.normName) or info.normName
                local capturedInfo = info
                -- Delay 4s to filter Hunter Feign Death
                C_Timer.After(4, function()
                    if IsInInstance() then return end
                    local honorRecent = (GetTime() - lastPvpKillAt) <= 8
                    local stillDead = false
                    local plate = C_NamePlate.GetNamePlateForUnit(arg1)
                    if plate and not plate:IsForbidden() then
                        local checkInfo = ns.GetSafeUnitInfo(arg1)
                        if checkInfo and checkInfo.guid == capturedGuid and checkInfo.isDead then
                            stillDead = true
                        end
                    end
                    if honorRecent or stillDead then
                        ConfirmKill(capturedGuid, capturedNorm, capturedInfo)
                    end
                end)
            end
        end
    elseif event == "PLAYER_DEAD" then
        -- Cache most recent hostile player within last 15s for Blood Debt toast on release
        local candidate = nil
        local tInfo = ns.GetSafeUnitInfo("target")
        if tInfo and tInfo.isPlayer and tInfo.isEnemy then
            candidate = tInfo
        end
        if not candidate then
            local mInfo = ns.GetSafeUnitInfo("mouseover")
            if mInfo and mInfo.isPlayer and mInfo.isEnemy then
                candidate = mInfo
            end
        end
        if not candidate then
            local plates = SweepHostileNamePlates()
            if #plates > 0 then
                candidate = plates[1]
            end
        end
        if not candidate then
            local bestTs = 0
            local now = GetTime()
            for guid, entry in pairs(recentHostiles) do
                if (now - entry.seenAt) <= HOSTILE_CACHE_TTL and entry.seenAt > bestTs then
                    bestTs = entry.seenAt
                    candidate = entry.info
                end
            end
        end
        pendingBloodDebt = candidate
    elseif event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then
        if pendingBloodDebt and not UnitIsDeadOrGhost("player") then
            local killer = pendingBloodDebt
            pendingBloodDebt = nil
            local existing = ns.DB and ns.DB.GetTarget(killer.guid, killer.normName, false)
            local wasKOS = (existing ~= nil)
            local autoAdded = false
            if existing then
                ns.DB.RecordDeath(existing.guid, existing.normName, false)
            elseif ns.DB and ns.DB.GetSetting("autoAddKiller") then
                existing = ns.DB.UpsertTarget({
                    guid = killer.guid,
                    name = killer.name,
                    class = killer.class,
                    guild = killer.guild,
                    tier = 2,
                    reason = "Blood Debt",
                }, false)
                if existing then
                    ns.DB.RecordDeath(existing.guid, existing.normName, false)
                    autoAdded = true
                    ns.Print("Auto-added killer to KOS: " .. killer.name)
                end
            end
            if ns.DB and ns.DB.RecordPvPEvent then
                local pLevel = UnitLevel("player")
                if ns.IsSecret(pLevel) or type(pLevel) ~= "number" then pLevel = 0 end
                local pos = ns.GetSafePlayerPosition()
                local subzone, zone = ns.GetSafeZoneText()
                local savedEv = ns.DB.RecordPvPEvent({
                    type = "DEATH",
                    eventType = "DEATH",
                    actor = "self",
                    guid = killer.guid,
                    name = killer.name,
                    normName = killer.normName or ns.NormalizeName(killer.name) or "",
                    class = killer.class,
                    level = killer.level or 0,
                    guild = killer.guild or "",
                    playerLevel = pLevel,
                    wasKOS = wasKOS,
                    tier = (existing and existing.tier) or nil,
                    mapID = pos and pos.mapID or 0,
                    x = pos and pos.x or 0,
                    y = pos and pos.y or 0,
                    zone = (pos and pos.zone) or zone,
                    subzone = (pos and pos.subzone) or subzone,
                    timestamp = ns.Now(),
                })
                if savedEv and ns.Sync and ns.Sync.PushPvPEvent then
                    ns.Sync.PushPvPEvent(savedEv, "DEATH")
                end
            end
            ns.Fire("BLOOD_DEBT_TRIGGERED", killer, existing, autoAdded)
        end
    end
end)
