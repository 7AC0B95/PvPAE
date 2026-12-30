local addonName, ns = ...

local DB = {}
ns.DB = DB

local MAX_SIGHTINGS = 100
local MAX_PVP_EVENTS = 1000
local MAX_TEST_PVP_EVENTS = 30
local PVP_EVENT_DEDUP_WINDOW = 8
local HEATMAP_TTL = 7 * 86400 -- 7 days
local DEFAULT_WORLD_MAP_PIN_MAX_AGE_DAYS = 7
local MAIN_WINDOW_SCALE_MIN = 0.70
local MAIN_WINDOW_SCALE_MAX = 1.30

local function ClampMainWindowScale(val)
    local n = tonumber(val)
    if not n then return 1.0 end
    n = math.floor(n * 100 + 0.5) / 100
    if n < MAIN_WINDOW_SCALE_MIN then return MAIN_WINDOW_SCALE_MIN end
    if n > MAIN_WINDOW_SCALE_MAX then return MAIN_WINDOW_SCALE_MAX end
    return n
end

local function SanitizeWindowPos(pos)
    if type(pos) ~= "table" then return nil end
    if type(pos.point) ~= "string" or type(pos.relativePoint) ~= "string" then return nil end
    if type(pos.x) ~= "number" or type(pos.y) ~= "number" then return nil end
    return pos
end

local function SanitizeWorldMapPinMaxAgeDays(val)
    local n = tonumber(val)
    if not n or n ~= n or n < 0 or n == math.huge then
        return DEFAULT_WORLD_MAP_PIN_MAX_AGE_DAYS
    end
    if n == 0 then
        return 0
    end
    return math.floor(n + 0.5)
end

DB.MAIN_WINDOW_SCALE_MIN = MAIN_WINDOW_SCALE_MIN
DB.MAIN_WINDOW_SCALE_MAX = MAIN_WINDOW_SCALE_MAX
DB.ClampMainWindowScale = ClampMainWindowScale
DB.DEFAULT_WORLD_MAP_PIN_MAX_AGE_DAYS = DEFAULT_WORLD_MAP_PIN_MAX_AGE_DAYS
DB.SanitizeWorldMapPinMaxAgeDays = SanitizeWorldMapPinMaxAgeDays

local DEFAULT_SETTINGS = {
    partnerName = "",
    soundKey = "RAID_WARNING",
    muteNeutralHubs = true,
    autoAddKiller = false,
    showWorldMapPins = true,
    worldMapPinMaxAgeDays = DEFAULT_WORLD_MAP_PIN_MAX_AGE_DAYS,
    autoGuildThreshold = 3,
    alertOnGuildMembers = true,
    showAlertBanner = true,
    showPartnerAlerts = true,
    showLockOnWarning = true,
    showBloodDebtToast = true,
    showNameplateBadges = true,
    showTargetFrameCrest = true,
    showUnitTooltips = true,
    hudScale = 1.0,
    mainWindowScale = 1.0,
    -- mainWindowPos = nil (optional { point, relativePoint, x, y } persisted on drag/scale)
    minimapAngle = 225,
    neutralHubs = {},
}

local nameIndex = {} -- normName -> guid
local testSightings = {} -- ephemeral test sightings for WorldMap/Radar preview
local testPvpEvents = {} -- ephemeral test PvP events for WorldMap preview

local function DeepCopy(src)
    if type(src) ~= "table" then return src end
    local dst = {}
    for k, v in pairs(src) do
        dst[k] = DeepCopy(v)
    end
    return dst
end

local function RebuildNameIndex()
    wipe(nameIndex)
    if not PVPAEDB or not PVPAEDB.targets then return end
    for guid, rec in pairs(PVPAEDB.targets) do
        if type(rec) == "table" and rec.normName then
            -- Prefer non-deleted or newer record in index
            local existingGuid = nameIndex[rec.normName]
            local existing = existingGuid and PVPAEDB.targets[existingGuid]
            if not existing or (rec.updatedAt or 0) > (existing.updatedAt or 0) then
                nameIndex[rec.normName] = guid
            end
        end
    end
end

local function PruneHeatmap()
    if not PVPAEDB or not PVPAEDB.heatmap then return end
    local cutoff = ns.Now() - HEATMAP_TTL
    for key, entry in pairs(PVPAEDB.heatmap) do
        if type(entry) ~= "table" or (entry.lastSeen or 0) < cutoff then
            PVPAEDB.heatmap[key] = nil
        elseif entry.timestamps then
            local kept = {}
            for _, ts in ipairs(entry.timestamps) do
                if ts >= cutoff then
                    table.insert(kept, ts)
                end
            end
            entry.timestamps = kept
            entry.count = #kept
            if entry.count == 0 then
                PVPAEDB.heatmap[key] = nil
            end
        end
    end
end

local function ReconcileTargetStatsFromHistory(rec)
    if type(rec) ~= "table" or not PVPAEDB or type(PVPAEDB.pvpEvents) ~= "table" then
        return false
    end

    local hasRealGuid = (type(rec.guid) == "string" and rec.guid ~= "" and not rec.guid:match("^name:"))
    local recNorm = rec.normName or (rec.name and ns.NormalizeName(rec.name)) or ""

    local histKS, histKP, histDS, histDP = 0, 0, 0, 0
    for _, ev in ipairs(PVPAEDB.pvpEvents) do
        if type(ev) == "table" and not ev.isTest then
            local guidMatch = hasRealGuid and ev.guid and ev.guid ~= "" and ev.guid == rec.guid
            local evNorm = ev.normName or (ev.name and ns.NormalizeName(ev.name)) or ""
            local nameMatch = (recNorm ~= "" and evNorm ~= "" and evNorm == recNorm)
            if guidMatch or nameMatch then
                local evType = ev.type or ev.eventType or "KILL"
                local actor = ev.actor or "self"
                if evType == "KILL" then
                    if actor == "self" or actor == "duo" then
                        histKS = histKS + 1
                    end
                    if actor == "partner" or actor == "duo" then
                        histKP = histKP + 1
                    end
                elseif evType == "DEATH" then
                    if actor == "self" or actor == "duo" then
                        histDS = histDS + 1
                    end
                    if actor == "partner" or actor == "duo" then
                        histDP = histDP + 1
                    end
                end
            end
        end
    end

    rec.kills = rec.kills or { self = 0, partner = 0 }
    rec.deaths = rec.deaths or { self = 0, partner = 0 }

    local oldKS = tonumber(rec.kills.self) or 0
    local oldKP = tonumber(rec.kills.partner) or 0
    local oldDS = tonumber(rec.deaths.self) or 0
    local oldDP = tonumber(rec.deaths.partner) or 0

    local newKS = math.max(oldKS, histKS)
    local newKP = math.max(oldKP, histKP)
    local newDS = math.max(oldDS, histDS)
    local newDP = math.max(oldDP, histDP)

    local changed = (newKS ~= oldKS) or (newKP ~= oldKP) or (newDS ~= oldDS) or (newDP ~= oldDP)
    if changed then
        rec.kills.self = newKS
        rec.kills.partner = newKP
        rec.deaths.self = newDS
        rec.deaths.partner = newDP
    end
    return changed
end

function DB.Init()
    if type(PVPAEDB) ~= "table" then
        PVPAEDB = {}
    end
    if type(PVPAEDB.targets) ~= "table" then PVPAEDB.targets = {} end
    if type(PVPAEDB.guilds) ~= "table" then PVPAEDB.guilds = {} end
    if type(PVPAEDB.sightings) ~= "table" then PVPAEDB.sightings = {} end
    if type(PVPAEDB.pvpEvents) ~= "table" then PVPAEDB.pvpEvents = {} end
    if type(PVPAEDB.statsMeta) ~= "table" then
        PVPAEDB.statsMeta = { currentStreak = 0, bestStreak = 0 }
    end
    PVPAEDB.statsMeta.currentStreak = tonumber(PVPAEDB.statsMeta.currentStreak) or 0
    PVPAEDB.statsMeta.bestStreak = tonumber(PVPAEDB.statsMeta.bestStreak) or 0

    for idx, ev in ipairs(PVPAEDB.pvpEvents) do
        if type(ev) == "table" then
            ev.type = ev.type or ev.eventType or "KILL"
            ev.eventType = ev.eventType or ev.type
            ev.actor = ev.actor or "self"
            if ev.wasKOS == nil then ev.wasKOS = false end
            if not ev.normName and ev.name then
                ev.normName = ns.NormalizeName(ev.name)
            end
            ev.class = ev.class or "WARRIOR"
            ev.level = tonumber(ev.level) or 0
            ev.playerLevel = tonumber(ev.playerLevel) or 0
            ev.guild = ev.guild or ""
            ev.timestamp = tonumber(ev.timestamp) or 0
            if not ev.id then
                ev.id = string.format("%d-%d", ev.timestamp, idx)
            end
        end
    end
    if type(PVPAEDB.heatmap) ~= "table" then PVPAEDB.heatmap = {} end
    if type(PVPAEDB.settings) ~= "table" then PVPAEDB.settings = {} end

    for k, v in pairs(DEFAULT_SETTINGS) do
        if PVPAEDB.settings[k] == nil then
            PVPAEDB.settings[k] = DeepCopy(v)
        end
    end
    PVPAEDB.settings.mainWindowScale = ClampMainWindowScale(PVPAEDB.settings.mainWindowScale)
    PVPAEDB.settings.mainWindowPos = SanitizeWindowPos(PVPAEDB.settings.mainWindowPos)
    PVPAEDB.settings.worldMapPinMaxAgeDays = SanitizeWorldMapPinMaxAgeDays(PVPAEDB.settings.worldMapPinMaxAgeDays)

    PruneHeatmap()
    RebuildNameIndex()
    for _, rec in pairs(PVPAEDB.targets) do
        if type(rec) == "table" and not rec.deleted then
            if ReconcileTargetStatsFromHistory(rec) then
                rec.updatedAt = ns.Now()
            end
        end
    end
    ns.Fire("DB_INITIALIZED")
end

function DB.GetSetting(key)
    if key == "mainWindowScale" then
        return ClampMainWindowScale(PVPAEDB and PVPAEDB.settings and PVPAEDB.settings.mainWindowScale)
    elseif key == "worldMapPinMaxAgeDays" then
        return SanitizeWorldMapPinMaxAgeDays(PVPAEDB and PVPAEDB.settings and PVPAEDB.settings.worldMapPinMaxAgeDays)
    end
    if not PVPAEDB or not PVPAEDB.settings then
        return DEFAULT_SETTINGS[key]
    end
    return PVPAEDB.settings[key]
end

function DB.SetSetting(key, val)
    if not PVPAEDB then return end
    if key == "mainWindowScale" then
        val = ClampMainWindowScale(val)
    elseif key == "mainWindowPos" then
        val = SanitizeWindowPos(val)
    elseif key == "worldMapPinMaxAgeDays" then
        val = SanitizeWorldMapPinMaxAgeDays(val)
    end
    PVPAEDB.settings[key] = val
    ns.Fire("SETTING_CHANGED", key, val)
end

-- Lookup by GUID first, fallback to normalized "first last"
function DB.GetTarget(guid, normName, includeDeleted)
    if not PVPAEDB or not PVPAEDB.targets then return nil end
    local rec
    if guid and not ns.IsSecret(guid) then
        rec = PVPAEDB.targets[guid]
    end
    if not rec and normName and not ns.IsSecret(normName) then
        local norm = ns.NormalizeName(normName)
        local mappedGuid = norm and nameIndex[norm]
        if mappedGuid then
            rec = PVPAEDB.targets[mappedGuid]
        end
    end
    if rec and (includeDeleted or not rec.deleted) then
        return rec
    end
    return nil
end

function DB.GetAllTargets(includeDeleted)
    local out = {}
    if not PVPAEDB or not PVPAEDB.targets then return out end
    for _, rec in pairs(PVPAEDB.targets) do
        if type(rec) == "table" and (includeDeleted or not rec.deleted) then
            table.insert(out, rec)
        end
    end
    table.sort(out, function(a, b)
        if (a.tier or 1) ~= (b.tier or 1) then
            return (a.tier or 1) > (b.tier or 1)
        end
        return (a.updatedAt or 0) > (b.updatedAt or 0)
    end)
    return out
end

function DB.GetActiveTargetCount()
    if not PVPAEDB or not PVPAEDB.targets then return 0 end
    local count = 0
    for _, rec in pairs(PVPAEDB.targets) do
        if type(rec) == "table" and not rec.deleted then
            count = count + 1
        end
    end
    return count
end

function DB.UpsertTarget(data, skipSync)
    if not PVPAEDB or type(data) ~= "table" then return nil end
    local name = data.name
    if not name or ns.IsSecret(name) or name == "" then return nil end
    local normName = ns.NormalizeName(name)
    if not normName then return nil end

    local guid = data.guid
    if not guid or ns.IsSecret(guid) or guid == "" then
        guid = nameIndex[normName] or ("name:" .. normName)
    else
        -- Migrate placeholder "name:..." record if a real GUID arrives
        local oldKey = "name:" .. normName
        if PVPAEDB.targets[oldKey] and oldKey ~= guid then
            local oldRec = PVPAEDB.targets[oldKey]
            PVPAEDB.targets[oldKey] = nil
            oldRec.guid = guid
            PVPAEDB.targets[guid] = oldRec
        end
    end

    local now = ns.Now()
    local existing = PVPAEDB.targets[guid]
    local playerInfo = ns.GetSafeUnitInfo("player")
    local selfName = (playerInfo and playerInfo.name) or "Self"

    local rec = existing or {
        guid = guid,
        name = name,
        normName = normName,
        class = data.class or "WARRIOR",
        guild = data.guild or "",
        tier = data.tier or 2,
        reason = data.reason or "Kill on Sight",
        addedBy = data.addedBy or selfName,
        kills = { self = 0, partner = 0 },
        deaths = { self = 0, partner = 0 },
        associates = {},
        updatedAt = now,
        deleted = false,
    }

    rec.guid = guid
    rec.name = name
    rec.normName = normName
    if data.class and data.class ~= "" then rec.class = data.class end
    if data.guild ~= nil then rec.guild = data.guild end
    if data.tier then rec.tier = math.max(1, math.min(3, tonumber(data.tier) or 2)) end
    if data.reason ~= nil then rec.reason = data.reason end
    if data.addedBy and not existing then rec.addedBy = data.addedBy end
    rec.deleted = false
    rec.updatedAt = now

    ReconcileTargetStatsFromHistory(rec)

    PVPAEDB.targets[guid] = rec
    nameIndex[normName] = guid

    ns.Fire("TARGET_UPDATED", rec, skipSync)
    return rec
end

function DB.DeleteTarget(guid, normName, skipSync)
    local rec = DB.GetTarget(guid, normName, false)
    if not rec then return false end

    rec.deleted = true
    rec.updatedAt = ns.Now()

    ns.Fire("TARGET_DELETED", rec, skipSync)
    return true
end

function DB.RecordKill(guid, normName, isPartner)
    local rec = DB.GetTarget(guid, normName, false)
    if not rec then return nil end
    rec.kills = rec.kills or { self = 0, partner = 0 }
    if isPartner then
        rec.kills.partner = (rec.kills.partner or 0) + 1
    else
        rec.kills.self = (rec.kills.self or 0) + 1
    end
    rec.updatedAt = ns.Now()
    ns.Fire("TARGET_UPDATED", rec, isPartner)
    return rec
end

function DB.RecordDeath(guid, normName, isPartner)
    local rec = DB.GetTarget(guid, normName, false)
    if not rec then return nil end
    rec.deaths = rec.deaths or { self = 0, partner = 0 }
    if isPartner then
        rec.deaths.partner = (rec.deaths.partner or 0) + 1
    else
        rec.deaths.self = (rec.deaths.self or 0) + 1
    end
    rec.updatedAt = ns.Now()
    ns.Fire("TARGET_UPDATED", rec, isPartner)
    return rec
end

function DB.AddAssociate(targetGuid, assocGuid, assocName)
    local rec = DB.GetTarget(targetGuid, nil, false)
    if not rec or not assocGuid or not assocName then return false end
    if ns.IsSecret(assocGuid) or ns.IsSecret(assocName) then return false end
    if assocGuid == rec.guid then return false end

    rec.associates = rec.associates or {}
    if rec.associates[assocGuid] == assocName then
        return false
    end
    rec.associates[assocGuid] = assocName
    rec.updatedAt = ns.Now()
    ns.Fire("TARGET_UPDATED", rec, false)
    return true
end

function DB.IsKnownAssociate(guid)
    if not guid or ns.IsSecret(guid) or not PVPAEDB or not PVPAEDB.targets then
        return false, nil
    end
    for _, rec in pairs(PVPAEDB.targets) do
        if type(rec) == "table" and not rec.deleted and rec.associates and rec.associates[guid] then
            return true, rec
        end
    end
    return false, nil
end

function DB.GetAssociateCount(rec)
    if not rec or not rec.associates then return 0 end
    local c = 0
    for _ in pairs(rec.associates) do
        c = c + 1
    end
    return c
end

-- Delta Merge: newer updatedAt wins (including tombstones), stats/associates always merge
function DB.MergeTarget(incoming, fromPartner)
    if not PVPAEDB or type(incoming) ~= "table" then return false end
    local guid = incoming.guid
    local name = incoming.name
    if not guid or ns.IsSecret(guid) or not name or ns.IsSecret(name) then return false end
    local normName = incoming.normName or ns.NormalizeName(name)
    if not normName then return false end

    -- Deduplicate placeholder "name:<normName>" vs real Player GUID
    local placeholderKey = "name:" .. normName
    if not guid:match("^name:") then
        local placeholder = PVPAEDB.targets[placeholderKey]
        if placeholder and placeholderKey ~= guid then
            PVPAEDB.targets[placeholderKey] = nil
            if not PVPAEDB.targets[guid] then
                placeholder.guid = guid
                PVPAEDB.targets[guid] = placeholder
            else
                -- Merge placeholder stats/associates into existing real-GUID record
                local realRec = PVPAEDB.targets[guid]
                realRec.kills = realRec.kills or { self = 0, partner = 0 }
                realRec.deaths = realRec.deaths or { self = 0, partner = 0 }
                if placeholder.kills then
                    realRec.kills.self = math.max(realRec.kills.self or 0, placeholder.kills.self or 0)
                    realRec.kills.partner = math.max(realRec.kills.partner or 0, placeholder.kills.partner or 0)
                end
                if placeholder.deaths then
                    realRec.deaths.self = math.max(realRec.deaths.self or 0, placeholder.deaths.self or 0)
                    realRec.deaths.partner = math.max(realRec.deaths.partner or 0, placeholder.deaths.partner or 0)
                end
                if placeholder.associates then
                    realRec.associates = realRec.associates or {}
                    for k, v in pairs(placeholder.associates) do
                        realRec.associates[k] = v
                    end
                end
            end
            nameIndex[normName] = guid
        end
    else
        local mappedGuid = nameIndex[normName]
        if mappedGuid and not mappedGuid:match("^name:") and PVPAEDB.targets[mappedGuid] then
            guid = mappedGuid
        end
    end

    local existing = PVPAEDB.targets[guid]
    local inTs = tonumber(incoming.updatedAt) or 0
    local exTs = (existing and tonumber(existing.updatedAt)) or 0

    local oldKS = (existing and existing.kills and existing.kills.self) or 0
    local oldKP = (existing and existing.kills and existing.kills.partner) or 0
    local oldDS = (existing and existing.deaths and existing.deaths.self) or 0
    local oldDP = (existing and existing.deaths and existing.deaths.partner) or 0

    local mergedKills = { self = oldKS, partner = oldKP }
    local mergedDeaths = { self = oldDS, partner = oldDP }

    if incoming.kills then
        if fromPartner then
            mergedKills.self = math.max(mergedKills.self, tonumber(incoming.kills.partner) or 0)
            mergedKills.partner = math.max(mergedKills.partner, tonumber(incoming.kills.self) or 0)
        else
            mergedKills.self = math.max(mergedKills.self, tonumber(incoming.kills.self) or 0)
            mergedKills.partner = math.max(mergedKills.partner, tonumber(incoming.kills.partner) or 0)
        end
    end

    if incoming.deaths then
        if fromPartner then
            mergedDeaths.self = math.max(mergedDeaths.self, tonumber(incoming.deaths.partner) or 0)
            mergedDeaths.partner = math.max(mergedDeaths.partner, tonumber(incoming.deaths.self) or 0)
        else
            mergedDeaths.self = math.max(mergedDeaths.self, tonumber(incoming.deaths.self) or 0)
            mergedDeaths.partner = math.max(mergedDeaths.partner, tonumber(incoming.deaths.partner) or 0)
        end
    end

    local mergedAssoc = {}
    local assocAdded = false
    if existing and existing.associates then
        for k, v in pairs(existing.associates) do mergedAssoc[k] = v end
    end
    if incoming.associates then
        for k, v in pairs(incoming.associates) do
            if not mergedAssoc[k] then
                assocAdded = true
            end
            mergedAssoc[k] = v
        end
    end

    local statsChanged = assocAdded
        or (mergedKills.self ~= oldKS) or (mergedKills.partner ~= oldKP)
        or (mergedDeaths.self ~= oldDS) or (mergedDeaths.partner ~= oldDP)

    if existing and inTs <= exTs then
        if not statsChanged then
            return false
        end
        existing.kills = mergedKills
        existing.deaths = mergedDeaths
        existing.associates = mergedAssoc
        ns.Fire("TARGET_MERGED", existing)
        return true
    end

    local rec = {
        guid = guid,
        name = name,
        normName = normName,
        class = incoming.class or (existing and existing.class) or "WARRIOR",
        guild = incoming.guild or (existing and existing.guild) or "",
        tier = tonumber(incoming.tier) or 2,
        reason = incoming.reason or "",
        addedBy = incoming.addedBy or (existing and existing.addedBy) or "Partner",
        kills = mergedKills,
        deaths = mergedDeaths,
        associates = mergedAssoc,
        updatedAt = inTs,
        deleted = (incoming.deleted == true),
    }

    if not rec.deleted then
        ReconcileTargetStatsFromHistory(rec)
    end

    PVPAEDB.targets[guid] = rec
    nameIndex[normName] = guid

    ns.Fire("TARGET_MERGED", rec)
    return true
end

-- Manual KOS Guilds & Guilt by Association
function DB.GetGuild(guildName, includeDeleted)
    if not PVPAEDB or not PVPAEDB.guilds then return nil end
    local norm = ns.NormalizeName(guildName)
    if not norm then return nil end
    local rec = PVPAEDB.guilds[norm]
    if rec and (includeDeleted or not rec.deleted) then
        return rec
    end
    return nil
end

function DB.GetAllGuilds(includeDeleted)
    local out = {}
    if not PVPAEDB or not PVPAEDB.guilds then return out end
    for _, rec in pairs(PVPAEDB.guilds) do
        if type(rec) == "table" and (includeDeleted or not rec.deleted) then
            table.insert(out, rec)
        end
    end
    table.sort(out, function(a, b)
        if (a.tier or 1) ~= (b.tier or 1) then
            return (a.tier or 1) > (b.tier or 1)
        end
        return (a.updatedAt or 0) > (b.updatedAt or 0)
    end)
    return out
end

function DB.GetActiveGuildCount()
    if not PVPAEDB or not PVPAEDB.guilds then return 0 end
    local count = 0
    for _, rec in pairs(PVPAEDB.guilds) do
        if type(rec) == "table" and not rec.deleted then
            count = count + 1
        end
    end
    return count
end

function DB.AddOrUpdateGuild(guildName, tier, reason, addedBy, skipSync)
    if not PVPAEDB or not guildName or ns.IsSecret(guildName) or type(guildName) ~= "string" then
        return nil
    end
    local trimmed = guildName:match("^%s*(.-)%s*$")
    local normName = ns.NormalizeName(trimmed)
    if not normName then return nil end

    PVPAEDB.guilds = PVPAEDB.guilds or {}
    local existing = PVPAEDB.guilds[normName]
    local isFresh = (not existing) or (existing.deleted == true)
    local now = ns.Now()
    local playerInfo = ns.GetSafeUnitInfo("player")
    local selfName = (playerInfo and playerInfo.name) or "Self"

    local rec = existing or {
        name = trimmed,
        normName = normName,
        tier = 2,
        reason = "KOS Guild",
        addedBy = addedBy or selfName,
        updatedAt = now,
        deleted = false,
    }

    rec.name = trimmed
    rec.normName = normName
    if tier ~= nil then
        rec.tier = math.max(1, math.min(3, tonumber(tier) or (existing and existing.tier) or 2))
    else
        rec.tier = math.max(1, math.min(3, tonumber(rec.tier) or 2))
    end
    if reason ~= nil then
        rec.reason = reason
    elseif not rec.reason then
        rec.reason = "KOS Guild"
    end
    if isFresh then
        rec.addedBy = addedBy or selfName
    elseif not rec.addedBy or rec.addedBy == "" then
        rec.addedBy = addedBy or selfName
    end
    rec.deleted = false
    rec.updatedAt = now

    PVPAEDB.guilds[normName] = rec
    ns.Fire("GUILD_UPDATED", rec, skipSync)
    return rec
end

function DB.DeleteGuild(normName, skipSync)
    if not PVPAEDB or not PVPAEDB.guilds then return false end
    local norm = ns.NormalizeName(normName)
    if not norm then return false end
    local rec = PVPAEDB.guilds[norm]
    if not rec or rec.deleted then return false end

    rec.deleted = true
    rec.updatedAt = ns.Now()
    ns.Fire("GUILD_DELETED", rec, skipSync)
    return true
end

function DB.MergeGuild(incomingRec)
    if not PVPAEDB or type(incomingRec) ~= "table" then return false end
    local name = incomingRec.name
    local normName = incomingRec.normName or ns.NormalizeName(name)
    if not normName or ns.IsSecret(normName) then return false end
    if not name or ns.IsSecret(name) or name == "" then
        name = normName
    end

    PVPAEDB.guilds = PVPAEDB.guilds or {}
    local existing = PVPAEDB.guilds[normName]
    local inTs = tonumber(incomingRec.updatedAt) or 0
    local exTs = (existing and tonumber(existing.updatedAt)) or 0

    if existing and inTs <= exTs then
        return false
    end

    local rec = {
        name = name,
        normName = normName,
        tier = math.max(1, math.min(3, tonumber(incomingRec.tier) or (existing and existing.tier) or 2)),
        reason = incomingRec.reason or "",
        addedBy = incomingRec.addedBy or (existing and existing.addedBy) or "Partner",
        updatedAt = inTs,
        deleted = (incomingRec.deleted == true),
    }

    PVPAEDB.guilds[normName] = rec
    ns.Fire("GUILD_MERGED", rec)
    return true
end

function DB.GetGuildKOSMemberCount(guildName)
    local norm = ns.NormalizeName(guildName)
    if not norm or not PVPAEDB or not PVPAEDB.targets then return 0 end
    local count = 0
    for _, rec in pairs(PVPAEDB.targets) do
        if type(rec) == "table" and not rec.deleted and rec.guild and rec.guild ~= "" then
            if ns.NormalizeName(rec.guild) == norm then
                count = count + 1
            end
        end
    end
    return count
end

function DB.GetGuildThreat(guildName)
    local norm = ns.NormalizeName(guildName)
    if not norm then return nil end

    local manualRec = DB.GetGuild(norm, false)
    local kosMemberCount = DB.GetGuildKOSMemberCount(norm)
    local threshold = tonumber(DB.GetSetting("autoGuildThreshold"))
    if threshold == nil then
        threshold = DEFAULT_SETTINGS.autoGuildThreshold
    end

    local isManual = (manualRec ~= nil)
    local isAutoHostile = (not isManual) and (threshold > 0) and (kosMemberCount >= threshold)
    local effectiveTier = isManual and (manualRec.tier or 2) or (isAutoHostile and 1 or nil)
    local displayName = (manualRec and manualRec.name) or (type(guildName) == "string" and guildName:match("^%s*(.-)%s*$")) or norm

    return {
        name = displayName,
        normName = norm,
        manualRecord = manualRec,
        kosMemberCount = kosMemberCount,
        isManual = isManual,
        isAutoHostile = isAutoHostile,
        effectiveTier = effectiveTier,
    }
end

function DB.GetAutoFlaggedGuilds()
    local threshold = tonumber(DB.GetSetting("autoGuildThreshold"))
    if threshold == nil then
        threshold = DEFAULT_SETTINGS.autoGuildThreshold
    end
    if threshold <= 0 or not PVPAEDB or not PVPAEDB.targets then
        return {}
    end

    local tallies = {}
    for _, rec in pairs(PVPAEDB.targets) do
        if type(rec) == "table" and not rec.deleted and rec.guild and rec.guild ~= "" then
            local normGuild = ns.NormalizeName(rec.guild)
            if normGuild then
                local entry = tallies[normGuild]
                if not entry then
                    entry = {
                        name = rec.guild:match("^%s*(.-)%s*$") or rec.guild,
                        normName = normGuild,
                        kosMemberCount = 0,
                        latestAt = rec.updatedAt or 0,
                    }
                    tallies[normGuild] = entry
                elseif (rec.updatedAt or 0) > entry.latestAt then
                    entry.name = rec.guild:match("^%s*(.-)%s*$") or rec.guild
                    entry.latestAt = rec.updatedAt or 0
                end
                entry.kosMemberCount = entry.kosMemberCount + 1
            end
        end
    end

    local out = {}
    for normGuild, entry in pairs(tallies) do
        if entry.kosMemberCount >= threshold and not DB.GetGuild(normGuild, false) then
            table.insert(out, {
                name = entry.name,
                normName = entry.normName,
                kosMemberCount = entry.kosMemberCount,
            })
        end
    end

    table.sort(out, function(a, b)
        if a.kosMemberCount ~= b.kosMemberCount then
            return a.kosMemberCount > b.kosMemberCount
        end
        return a.normName < b.normName
    end)

    return out
end

-- Sightings Ring Buffer (max 100) + Heatmap
function DB.AddSighting(sighting)
    if not PVPAEDB or type(sighting) ~= "table" then return end
    if sighting.isTest then
        table.insert(testSightings, 1, sighting)
        if #testSightings > 20 then
            table.remove(testSightings)
        end
        ns.Fire("SIGHTING_ADDED", sighting)
        return
    end

    table.insert(PVPAEDB.sightings, 1, sighting)
    while #PVPAEDB.sightings > MAX_SIGHTINGS do
        table.remove(PVPAEDB.sightings)
    end

    -- Update Heatmap
    local subzone = sighting.subzone or sighting.zone or "Unknown"
    if subzone ~= "" then
        local key = (sighting.zone or "") .. "::" .. subzone
        local entry = PVPAEDB.heatmap[key]
        if not entry then
            entry = {
                mapID = sighting.mapID,
                zone = sighting.zone or "",
                subzone = subzone,
                count = 0,
                lastSeen = sighting.timestamp or ns.Now(),
                timestamps = {},
            }
            PVPAEDB.heatmap[key] = entry
        end
        local ts = sighting.timestamp or ns.Now()
        table.insert(entry.timestamps, ts)
        entry.count = #entry.timestamps
        entry.lastSeen = math.max(entry.lastSeen or 0, ts)
        if sighting.mapID then entry.mapID = sighting.mapID end
    end

    ns.Fire("SIGHTING_ADDED", sighting)
end

function DB.GetSightings(includeTest)
    local out = {}
    if includeTest then
        for _, s in ipairs(testSightings) do
            table.insert(out, s)
        end
    end
    if PVPAEDB and PVPAEDB.sightings then
        for _, s in ipairs(PVPAEDB.sightings) do
            table.insert(out, s)
        end
    end
    return out
end

function DB.GetHotspots()
    PruneHeatmap()
    local out = {}
    if not PVPAEDB or not PVPAEDB.heatmap then return out end
    for _, entry in pairs(PVPAEDB.heatmap) do
        table.insert(out, entry)
    end
    table.sort(out, function(a, b)
        if (a.count or 0) ~= (b.count or 0) then
            return (a.count or 0) > (b.count or 0)
        end
        return (a.lastSeen or 0) > (b.lastSeen or 0)
    end)
    return out
end

local eventSeq = 0

local function NormalizePvPEvent(evt)
    local now = ns.Now()
    local evType = evt.type or evt.eventType or "KILL"
    local actor = evt.actor or "self"
    local name = evt.name or "Unknown"
    local normName = evt.normName or ns.NormalizeName(name) or ""
    local ts = tonumber(evt.timestamp) or now
    eventSeq = eventSeq + 1
    return {
        id = evt.id or string.format("%d-%d", ts, eventSeq),
        type = evType,
        eventType = evType,
        actor = actor,
        guid = evt.guid or "",
        name = name,
        normName = normName,
        class = evt.class or "WARRIOR",
        level = tonumber(evt.level) or 0,
        guild = evt.guild or "",
        playerLevel = tonumber(evt.playerLevel) or 0,
        wasKOS = (evt.wasKOS == true),
        tier = evt.tier,
        mapID = tonumber(evt.mapID) or 0,
        x = tonumber(evt.x) or 0,
        y = tonumber(evt.y) or 0,
        zone = evt.zone or "",
        subzone = evt.subzone or "",
        timestamp = ts,
        isTest = evt.isTest and true or nil,
    }
end

local function UpdateStatsMetaForLocalEvent(evType)
    if not PVPAEDB then return end
    PVPAEDB.statsMeta = PVPAEDB.statsMeta or { currentStreak = 0, bestStreak = 0 }
    if evType == "KILL" then
        PVPAEDB.statsMeta.currentStreak = (PVPAEDB.statsMeta.currentStreak or 0) + 1
        if PVPAEDB.statsMeta.currentStreak > (PVPAEDB.statsMeta.bestStreak or 0) then
            PVPAEDB.statsMeta.bestStreak = PVPAEDB.statsMeta.currentStreak
        end
    elseif evType == "DEATH" then
        PVPAEDB.statsMeta.currentStreak = 0
    end
end

function DB.RecordPvPEvent(evt)
    if not PVPAEDB or type(evt) ~= "table" then return nil, false end
    local ev = NormalizePvPEvent(evt)

    if ev.isTest then
        for i = #testPvpEvents, 1, -1 do
            local existing = testPvpEvents[i]
            if existing.guid == ev.guid
                and existing.type == ev.type
                and existing.mapID == ev.mapID
                and existing.x and ev.x and math.abs(existing.x - ev.x) < 0.002
                and existing.y and ev.y and math.abs(existing.y - ev.y) < 0.002 then
                table.remove(testPvpEvents, i)
            end
        end
        table.insert(testPvpEvents, 1, ev)
        while #testPvpEvents > MAX_TEST_PVP_EVENTS do
            table.remove(testPvpEvents)
        end
        ns.Fire("PVP_EVENT_ADDED", ev)
        ns.Fire("PVP_HISTORY_CHANGED")
        return ev, false
    end

    PVPAEDB.pvpEvents = PVPAEDB.pvpEvents or {}

    -- 8-second deduplication & duo-kill/death merge check
    for i = 1, #PVPAEDB.pvpEvents do
        local existing = PVPAEDB.pvpEvents[i]
        local timeDiff = math.abs((existing.timestamp or 0) - ev.timestamp)
        if timeDiff <= PVP_EVENT_DEDUP_WINDOW and existing.type == ev.type then
            local sameGuid = (ev.guid ~= "" and existing.guid == ev.guid)
            local sameName = (ev.normName ~= "" and existing.normName == ev.normName)
            if sameGuid or sameName then
                local isOpposite = (existing.actor == "self" and ev.actor == "partner")
                    or (existing.actor == "partner" and ev.actor == "self")
                if isOpposite then
                    local wasPartnerOnly = (existing.actor == "partner")
                    existing.actor = "duo"
                    if (existing.level or 0) <= 0 and ev.level > 0 then existing.level = ev.level end
                    if (existing.playerLevel or 0) <= 0 and ev.playerLevel > 0 then existing.playerLevel = ev.playerLevel end
                    if (existing.guild or "") == "" and ev.guild ~= "" then existing.guild = ev.guild end
                    if not existing.wasKOS and ev.wasKOS then existing.wasKOS = true end
                    if (existing.mapID or 0) <= 0 and ev.mapID > 0 then
                        existing.mapID = ev.mapID
                        existing.x = ev.x
                        existing.y = ev.y
                        existing.zone = ev.zone
                        existing.subzone = ev.subzone
                    end
                    if wasPartnerOnly and ev.actor == "self" then
                        UpdateStatsMetaForLocalEvent(existing.type)
                    end
                    ns.Fire("PVP_EVENT_ADDED", existing)
                    ns.Fire("PVP_HISTORY_CHANGED")
                    return existing, true
                elseif existing.actor == ev.actor or existing.actor == "duo" then
                    return existing, false
                end
            end
        elseif (existing.timestamp or 0) < (ev.timestamp - PVP_EVENT_DEDUP_WINDOW - 5) then
            break
        end
    end

    table.insert(PVPAEDB.pvpEvents, 1, ev)
    while #PVPAEDB.pvpEvents > MAX_PVP_EVENTS do
        table.remove(PVPAEDB.pvpEvents)
    end

    if ev.actor == "self" or ev.actor == "duo" then
        UpdateStatsMetaForLocalEvent(ev.type)
    end

    ns.Fire("PVP_EVENT_ADDED", ev)
    ns.Fire("PVP_HISTORY_CHANGED")
    return ev, false
end

function DB.AddPvpEvent(evt)
    return DB.RecordPvPEvent(evt)
end

function DB.GetPvpEvents(includeTest)
    if includeTest then
        local out = {}
        for _, ev in ipairs(testPvpEvents) do
            table.insert(out, ev)
        end
        if PVPAEDB and PVPAEDB.pvpEvents then
            for _, ev in ipairs(PVPAEDB.pvpEvents) do
                table.insert(out, ev)
            end
        end
        return out
    end
    return (PVPAEDB and PVPAEDB.pvpEvents) or {}
end

function DB.ClearPvPHistory()
    if PVPAEDB then
        if PVPAEDB.pvpEvents then wipe(PVPAEDB.pvpEvents) end
        PVPAEDB.statsMeta = { currentStreak = 0, bestStreak = 0 }
    end
    wipe(testPvpEvents)
    ns.Fire("PVP_HISTORY_CHANGED")
end

function DB.ComputePvPStats(scope)
    scope = scope or "all"
    local events = DB.GetPvpEvents(true)

    local kills, deaths = 0, 0
    local duoKills, kosKills, openWorldKills = 0, 0, 0
    local killDiffSum, killDiffCount = 0, 0
    local deathDiffSum, deathDiffCount = 0, 0

    local players = {}
    local guilds = {}
    local classes = {}
    local subzones = {}
    local scopedEvents = {}

    for _, ev in ipairs(events) do
        local actor = ev.actor or "self"
        local match = (scope == "all")
            or (scope == "self" and (actor == "self" or actor == "duo"))
            or (scope == "partner" and (actor == "partner" or actor == "duo"))

        if match then
            table.insert(scopedEvents, ev)
            local isKill = ((ev.type or ev.eventType) == "KILL")
            if isKill then
                kills = kills + 1
                if actor == "duo" then duoKills = duoKills + 1 end
                if ev.wasKOS then
                    kosKills = kosKills + 1
                else
                    openWorldKills = openWorldKills + 1
                end
                if (ev.level or 0) > 0 and (ev.playerLevel or 0) > 0 then
                    killDiffSum = killDiffSum + (ev.level - ev.playerLevel)
                    killDiffCount = killDiffCount + 1
                end
            else
                deaths = deaths + 1
                if (ev.level or 0) > 0 and (ev.playerLevel or 0) > 0 then
                    deathDiffSum = deathDiffSum + (ev.level - ev.playerLevel)
                    deathDiffCount = deathDiffCount + 1
                end
            end

            -- Per-player tally
            local pKey = (ev.normName and ev.normName ~= "" and ev.normName)
                or (ev.guid and ev.guid ~= "" and ev.guid)
                or (ev.name or "unknown")
            local pEntry = players[pKey]
            if not pEntry then
                pEntry = {
                    name = ev.name or "Unknown",
                    normName = ev.normName or "",
                    guid = ev.guid or "",
                    class = ev.class or "WARRIOR",
                    guild = ev.guild or "",
                    kills = 0,
                    deaths = 0,
                    lastTs = ev.timestamp or 0,
                }
                players[pKey] = pEntry
            else
                if (ev.timestamp or 0) > pEntry.lastTs then
                    pEntry.lastTs = ev.timestamp or 0
                    if ev.guild and ev.guild ~= "" then pEntry.guild = ev.guild end
                    if ev.class and ev.class ~= "" then pEntry.class = ev.class end
                end
            end
            if isKill then pEntry.kills = pEntry.kills + 1 else pEntry.deaths = pEntry.deaths + 1 end

            -- Per-guild tally
            if ev.guild and ev.guild ~= "" then
                local gKey = ns.NormalizeName(ev.guild)
                if gKey then
                    local gEntry = guilds[gKey]
                    if not gEntry then
                        gEntry = { name = ev.guild, kills = 0, deaths = 0, total = 0 }
                        guilds[gKey] = gEntry
                    end
                    if isKill then gEntry.kills = gEntry.kills + 1 else gEntry.deaths = gEntry.deaths + 1 end
                    gEntry.total = gEntry.total + 1
                end
            end

            -- Per-class tally
            local cls = ev.class or "WARRIOR"
            local cEntry = classes[cls]
            if not cEntry then
                cEntry = { class = cls, kills = 0, deaths = 0, total = 0, winRate = 0 }
                classes[cls] = cEntry
            end
            if isKill then cEntry.kills = cEntry.kills + 1 else cEntry.deaths = cEntry.deaths + 1 end
            cEntry.total = cEntry.total + 1

            -- Per-subzone tally
            local sub = (ev.subzone and ev.subzone ~= "" and ev.subzone)
                or (ev.zone and ev.zone ~= "" and ev.zone)
                or "Unknown"
            local zone = ev.zone or ""
            local szKey = zone .. "::" .. sub
            local szEntry = subzones[szKey]
            if not szEntry then
                local hm = PVPAEDB and PVPAEDB.heatmap and PVPAEDB.heatmap[szKey]
                szEntry = {
                    subzone = sub,
                    zone = zone,
                    kills = 0,
                    deaths = 0,
                    total = 0,
                    sightings = (hm and hm.count) or 0,
                }
                subzones[szKey] = szEntry
            end
            if isKill then szEntry.kills = szEntry.kills + 1 else szEntry.deaths = szEntry.deaths + 1 end
            szEntry.total = szEntry.total + 1
        end
    end

    local totalFights = kills + deaths
    local winRate = totalFights > 0 and ((kills / totalFights) * 100) or 0
    local kdRatio = deaths > 0 and (kills / deaths) or kills

    -- Streaks
    local currentStreak, bestStreak = 0, 0
    local hasRealEvents = PVPAEDB and PVPAEDB.pvpEvents and #PVPAEDB.pvpEvents > 0
    if scope ~= "partner" and hasRealEvents and PVPAEDB.statsMeta then
        currentStreak = PVPAEDB.statsMeta.currentStreak or 0
        bestStreak = PVPAEDB.statsMeta.bestStreak or 0
    else
        local run = 0
        for i = #scopedEvents, 1, -1 do
            local ev = scopedEvents[i]
            if (ev.type or ev.eventType) == "KILL" then
                run = run + 1
                if run > bestStreak then bestStreak = run end
            else
                run = 0
            end
        end
        currentStreak = run
    end

    -- Most Killed Player & Most Killed By
    local mostKilledPlayer = nil
    local mostKilledBy = nil
    for _, p in pairs(players) do
        if p.kills > 0 then
            if not mostKilledPlayer
                or p.kills > mostKilledPlayer.kills
                or (p.kills == mostKilledPlayer.kills and p.deaths < mostKilledPlayer.deaths)
                or (p.kills == mostKilledPlayer.kills and p.deaths == mostKilledPlayer.deaths and p.lastTs > mostKilledPlayer.lastTs) then
                mostKilledPlayer = p
            end
        end
        if p.deaths > 0 then
            if not mostKilledBy
                or p.deaths > mostKilledBy.deaths
                or (p.deaths == mostKilledBy.deaths and p.lastTs > mostKilledBy.lastTs) then
                mostKilledBy = p
            end
        end
    end

    -- Top Guild
    local topGuild = nil
    for _, g in pairs(guilds) do
        if not topGuild
            or g.total > topGuild.total
            or (g.total == topGuild.total and g.kills > topGuild.kills) then
            topGuild = g
        end
    end

    -- Class Matchups
    local classMatchups = {}
    for _, c in pairs(classes) do
        c.winRate = c.total > 0 and ((c.kills / c.total) * 100) or 0
        table.insert(classMatchups, c)
    end
    table.sort(classMatchups, function(a, b)
        if math.abs(a.winRate - b.winRate) > 0.01 then
            return a.winRate > b.winRate
        end
        if a.total ~= b.total then
            return a.total > b.total
        end
        return a.class < b.class
    end)

    local function PickMatchup(minTotal, pickBest)
        local chosen = nil
        for _, c in ipairs(classMatchups) do
            if c.total >= minTotal then
                if not chosen then
                    chosen = c
                elseif pickBest then
                    if c.winRate > chosen.winRate or (c.winRate == chosen.winRate and c.total > chosen.total) then
                        chosen = c
                    end
                else
                    if c.winRate < chosen.winRate or (c.winRate == chosen.winRate and c.total > chosen.total) then
                        chosen = c
                    end
                end
            end
        end
        return chosen
    end

    local bestMatchup = PickMatchup(2, true) or PickMatchup(1, true)
    local worstMatchup = PickMatchup(2, false) or PickMatchup(1, false)

    -- Top 5 Subzones
    local subzoneList = {}
    for _, sz in pairs(subzones) do
        table.insert(subzoneList, sz)
    end
    table.sort(subzoneList, function(a, b)
        if a.total ~= b.total then return a.total > b.total end
        return a.kills > b.kills
    end)
    local topSubzones = {}
    for i = 1, math.min(5, #subzoneList) do
        table.insert(topSubzones, subzoneList[i])
    end

    return {
        scope = scope,
        totalEvents = #scopedEvents,
        kills = kills,
        deaths = deaths,
        winRate = winRate,
        kdRatio = kdRatio,
        currentStreak = currentStreak,
        bestStreak = bestStreak,
        duoKills = duoKills,
        kosKills = kosKills,
        openWorldKills = openWorldKills,
        avgKillLevelDiff = killDiffCount > 0 and (killDiffSum / killDiffCount) or nil,
        avgDeathLevelDiff = deathDiffCount > 0 and (deathDiffSum / deathDiffCount) or nil,
        mostKilledPlayer = mostKilledPlayer,
        mostKilledBy = mostKilledBy,
        topGuild = topGuild,
        classMatchups = classMatchups,
        bestMatchup = bestMatchup,
        worstMatchup = worstMatchup,
        topSubzones = topSubzones,
    }
end

function DB.ClearAllIntel()
    if PVPAEDB then
        if PVPAEDB.sightings then wipe(PVPAEDB.sightings) end
        if PVPAEDB.heatmap then wipe(PVPAEDB.heatmap) end
    end
    wipe(testSightings)
    wipe(testPvpEvents)
    ns.Fire("INTEL_CLEARED")
end

function DB.ClearPlayerIntel(guid, normName)
    local function FilterList(list)
        if not list then return end
        for i = #list, 1, -1 do
            local s = list[i]
            local matchGuid = guid and s.guid == guid
            local matchName = normName and s.name and ns.NormalizeName(s.name) == normName
            if matchGuid or matchName then
                table.remove(list, i)
            end
        end
    end
    if PVPAEDB and PVPAEDB.sightings then
        FilterList(PVPAEDB.sightings)
    end
    FilterList(testSightings)
    FilterList(testPvpEvents)
    ns.Fire("INTEL_CLEARED")
end

ns.On("ADDON_LOADED_PVPAE", function()
    DB.Init()
end)

ns.On("TEST_TRIGGERED", function(mockTarget, mockSighting, prevSighting, mockPvpEvent)
    if prevSighting then DB.AddSighting(prevSighting) end
    if mockSighting then DB.AddSighting(mockSighting) end
    if mockPvpEvent then DB.AddPvpEvent(mockPvpEvent) end
end)
