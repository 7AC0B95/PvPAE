local addonName, ns = ...

local DB = {}
ns.DB = DB

local MAX_SIGHTINGS = 100
local HEATMAP_TTL = 7 * 86400 -- 7 days

local DEFAULT_SETTINGS = {
    partnerName = "",
    soundKey = "RAID_WARNING",
    muteNeutralHubs = true,
    autoAddKiller = false,
    showWorldMapPins = true,
    autoGuildThreshold = 3,
    alertOnGuildMembers = true,
    hudScale = 1.0,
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

function DB.Init()
    if type(PVPAEDB) ~= "table" then
        PVPAEDB = {}
    end
    if type(PVPAEDB.targets) ~= "table" then PVPAEDB.targets = {} end
    if type(PVPAEDB.guilds) ~= "table" then PVPAEDB.guilds = {} end
    if type(PVPAEDB.sightings) ~= "table" then PVPAEDB.sightings = {} end
    if type(PVPAEDB.pvpEvents) ~= "table" then PVPAEDB.pvpEvents = {} end
    for _, ev in ipairs(PVPAEDB.pvpEvents) do
        if type(ev) == "table" then
            ev.type = ev.type or ev.eventType or "KILL"
            ev.eventType = ev.eventType or ev.type
        end
    end
    if type(PVPAEDB.heatmap) ~= "table" then PVPAEDB.heatmap = {} end
    if type(PVPAEDB.settings) ~= "table" then PVPAEDB.settings = {} end

    for k, v in pairs(DEFAULT_SETTINGS) do
        if PVPAEDB.settings[k] == nil then
            PVPAEDB.settings[k] = DeepCopy(v)
        end
    end

    PruneHeatmap()
    RebuildNameIndex()
    ns.Fire("DB_INITIALIZED")
end

function DB.GetSetting(key)
    if not PVPAEDB or not PVPAEDB.settings then
        return DEFAULT_SETTINGS[key]
    end
    return PVPAEDB.settings[key]
end

function DB.SetSetting(key, val)
    if not PVPAEDB then return end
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

function DB.AddPvpEvent(evt)
    if not PVPAEDB or type(evt) ~= "table" then return end
    evt.type = evt.type or evt.eventType or "KILL"
    evt.eventType = evt.eventType or evt.type

    if evt.isTest then
        for i = #testPvpEvents, 1, -1 do
            local existing = testPvpEvents[i]
            if existing.guid == evt.guid
                and existing.mapID == evt.mapID
                and existing.x and evt.x and math.abs(existing.x - evt.x) < 0.002
                and existing.y and evt.y and math.abs(existing.y - evt.y) < 0.002 then
                table.remove(testPvpEvents, i)
            end
        end
        table.insert(testPvpEvents, 1, evt)
        while #testPvpEvents > 10 do
            table.remove(testPvpEvents)
        end
        ns.Fire("PVP_EVENT_ADDED", evt)
        return
    end

    PVPAEDB.pvpEvents = PVPAEDB.pvpEvents or {}
    table.insert(PVPAEDB.pvpEvents, 1, evt)
    while #PVPAEDB.pvpEvents > 200 do
        table.remove(PVPAEDB.pvpEvents)
    end
    ns.Fire("PVP_EVENT_ADDED", evt)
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
