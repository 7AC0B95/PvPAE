local addonName, ns = ...

local Sync = {}
ns.Sync = Sync

local CHUNK_DATA_LIMIT = 210 -- Keeps "MSG_ID|INDEX|TOTAL|DATA" well under 255 bytes
local CHUNK_TTL = 10         -- 10s stale-chunk cleanup
local FLUSH_INTERVAL = 0.08  -- Paced send cadence to avoid Blizzard throttle
local CHUNKS_PER_TICK = 4
local HEARTBEAT_INTERVAL = 45
local SIGHTING_PUSH_COOLDOWN = 30

local msgSeq = 0
local reassembly = {}       -- [sender..":"..msgId] = { parts = {}, total = n, received = 0, ts = GetTime() }
local outboundQueue = {}    -- { packet, channel, target }
local flushTicker = nil
local lastPartnerSync = 0
local lastPartnerAttempt = 0
local partnerSightCooldown = {} -- [guid] = GetTime()
local partnerPresence = "UNCONFIGURED" -- "UNCONFIGURED" | "ONLINE" | "OFFLINE"
local wasPartnerOnline = false
local lastAutoManifestTime = 0
local lastAutoSendTime = 0
local offlineOverrideUntil = 0

local function EscapeStr(s)
    if s == nil then return "" end
    s = tostring(s)
    s = s:gsub("%%", "%%25")
    s = s:gsub("|", "%%7C")
    s = s:gsub("%^", "%%5E")
    s = s:gsub("~", "%%7E")
    s = s:gsub("=", "%%3D")
    s = s:gsub("\n", "%%0A")
    s = s:gsub("\r", "%%0D")
    return s
end

local function UnescapeStr(s)
    if not s or s == "" then return "" end
    s = s:gsub("%%0D", "\r")
    s = s:gsub("%%0A", "\n")
    s = s:gsub("%%3D", "=")
    s = s:gsub("%%7E", "~")
    s = s:gsub("%%5E", "^")
    s = s:gsub("%%7C", "|")
    s = s:gsub("%%25", "%%")
    return s
end

local function Split(str, sep)
    local out = {}
    local start = 1
    while true do
        local idx = string.find(str, sep, start, true)
        if not idx then
            table.insert(out, string.sub(str, start))
            break
        end
        table.insert(out, string.sub(str, start, idx - 1))
        start = idx + #sep
    end
    return out
end

-- Strip trailing "-<OwnRealm>" suffix without splitting on '-' or whitespace ("First Last" safe)
local function StripOwnRealm(name)
    local norm = ns.NormalizeName(name)
    if not norm then return nil end

    local candidates = {}
    if GetRealmName then
        local r = GetRealmName()
        if r and not ns.IsSecret(r) and type(r) == "string" and r ~= "" then
            local rn = string.lower(r)
            table.insert(candidates, rn)
            local noSpace = rn:gsub("%s+", "")
            if noSpace ~= rn then
                table.insert(candidates, noSpace)
            end
        end
    end
    if GetNormalizedRealmName then
        local nr = GetNormalizedRealmName()
        if nr and not ns.IsSecret(nr) and type(nr) == "string" and nr ~= "" then
            table.insert(candidates, string.lower(nr))
        end
    end

    for _, realmNorm in ipairs(candidates) do
        local suffix = "-" .. realmNorm
        local sLen = #suffix
        if #norm > sLen and string.sub(norm, -sLen) == suffix then
            return string.sub(norm, 1, #norm - sLen)
        end
    end
    return norm
end

-- Serialize a target record into a compact string
local function SerializeTarget(rec)
    local assocParts = {}
    if rec.associates then
        for aguid, aname in pairs(rec.associates) do
            table.insert(assocParts, EscapeStr(aguid) .. "=" .. EscapeStr(aname))
        end
    end
    local assocStr = table.concat(assocParts, ",")

    local fields = {
        "REC",
        EscapeStr(rec.guid),
        EscapeStr(rec.name),
        EscapeStr(rec.class),
        EscapeStr(rec.guild),
        tostring(rec.tier or 2),
        EscapeStr(rec.reason),
        EscapeStr(rec.addedBy),
        tostring((rec.kills and rec.kills.self) or 0),
        tostring((rec.kills and rec.kills.partner) or 0),
        tostring((rec.deaths and rec.deaths.self) or 0),
        tostring((rec.deaths and rec.deaths.partner) or 0),
        EscapeStr(assocStr),
        tostring(rec.updatedAt or 0),
        rec.deleted and "1" or "0",
    }
    return table.concat(fields, "^")
end

local function DeserializeTarget(payload)
    local f = Split(payload, "^")
    if f[1] ~= "REC" or #f < 15 then return nil end

    local assoc = {}
    local assocRaw = UnescapeStr(f[13])
    if assocRaw ~= "" then
        for _, pair in ipairs(Split(assocRaw, ",")) do
            local k, v = pair:match("^(.-)=(.*)$")
            if k and k ~= "" then
                assoc[UnescapeStr(k)] = UnescapeStr(v)
            end
        end
    end

    return {
        guid = UnescapeStr(f[2]),
        name = UnescapeStr(f[3]),
        class = UnescapeStr(f[4]),
        guild = UnescapeStr(f[5]),
        tier = tonumber(f[6]) or 2,
        reason = UnescapeStr(f[7]),
        addedBy = UnescapeStr(f[8]),
        kills = {
            self = tonumber(f[9]) or 0,
            partner = tonumber(f[10]) or 0,
        },
        deaths = {
            self = tonumber(f[11]) or 0,
            partner = tonumber(f[12]) or 0,
        },
        associates = assoc,
        updatedAt = tonumber(f[14]) or 0,
        deleted = (f[15] == "1"),
    }
end

local function SerializeGuild(rec)
    local fields = {
        "GREC",
        EscapeStr(rec.normName),
        EscapeStr(rec.name),
        tostring(rec.tier or 2),
        EscapeStr(rec.reason),
        EscapeStr(rec.addedBy),
        tostring(rec.updatedAt or 0),
        rec.deleted and "1" or "0",
    }
    return table.concat(fields, "^")
end

local function DeserializeGuild(payload)
    local f = Split(payload, "^")
    if f[1] ~= "GREC" or #f < 8 then return nil end
    return {
        normName = UnescapeStr(f[2]),
        name = UnescapeStr(f[3]),
        tier = tonumber(f[4]) or 2,
        reason = UnescapeStr(f[5]),
        addedBy = UnescapeStr(f[6]),
        updatedAt = tonumber(f[7]) or 0,
        deleted = (f[8] == "1"),
    }
end

-- Paced Outbound Chunked Sender (strictly <= 255 bytes per SendAddonMessage)
local function ClearOutboundQueue()
    wipe(outboundQueue)
    if flushTicker then
        flushTicker:Cancel()
        flushTicker = nil
    end
end

local function FlushOutboundQueue()
    if IsInInstance() then
        ClearOutboundQueue()
        return
    end

    local sent = 0
    while sent < CHUNKS_PER_TICK and #outboundQueue > 0 do
        local item = table.remove(outboundQueue, 1)
        C_ChatInfo.SendAddonMessage(ns.PREFIX, item.packet, item.channel, item.target)
        sent = sent + 1
    end

    if #outboundQueue == 0 and flushTicker then
        flushTicker:Cancel()
        flushTicker = nil
    end
end

local function SendChunked(payload, channel, target, isAuto)
    if IsInInstance() then return end
    if not payload or payload == "" then return end
    if channel == "WHISPER" and (not target or target == "") then return end

    if isAuto then
        lastAutoSendTime = GetTime()
    end

    msgSeq = msgSeq + 1
    local msgId = string.format("M%x", msgSeq)
    local len = #payload
    local total = math.max(1, math.ceil(len / CHUNK_DATA_LIMIT))

    for i = 1, total do
        local sIdx = (i - 1) * CHUNK_DATA_LIMIT + 1
        local eIdx = math.min(len, i * CHUNK_DATA_LIMIT)
        local slice = string.sub(payload, sIdx, eIdx)
        local packet = string.format("%s|%d|%d|%s", msgId, i, total, slice)
        if #packet <= 255 then
            table.insert(outboundQueue, {
                packet = packet,
                channel = channel,
                target = target,
            })
        end
    end

    if #outboundQueue > 0 and not flushTicker then
        FlushOutboundQueue()
        if #outboundQueue > 0 then
            flushTicker = C_Timer.NewTicker(FLUSH_INTERVAL, FlushOutboundQueue)
        end
    end
end

-- Stale Chunk Cleanup
local function CleanupStaleChunks()
    local now = GetTime()
    for key, entry in pairs(reassembly) do
        if (now - entry.ts) > CHUNK_TTL then
            reassembly[key] = nil
        end
    end
end

C_Timer.NewTicker(5, CleanupStaleChunks)

-- Partner Helpers
function Sync.GetPartnerName()
    local p = ns.DB and ns.DB.GetSetting("partnerName")
    if not p or ns.IsSecret(p) then return "" end
    return p:match("^%s*(.-)%s*$") or ""
end

local function ComputePartnerPresence()
    local partner = Sync.GetPartnerName()
    if partner == "" then
        return "UNCONFIGURED"
    end

    local partnerNorm = StripOwnRealm(partner)
    if not partnerNorm then
        return "UNCONFIGURED"
    end

    -- Check Party / Raid membership (via ns.GetSafeUnitInfo)
    if IsInGroup and IsInGroup() then
        local isRaid = IsInRaid and IsInRaid()
        local prefix = isRaid and "raid" or "party"
        local maxIdx = isRaid and (GetNumGroupMembers() or 0)
            or (GetNumSubgroupMembers and GetNumSubgroupMembers() or math.max(0, (GetNumGroupMembers() or 1) - 1))
        for i = 1, maxIdx do
            local info = ns.GetSafeUnitInfo(prefix .. i)
            if info and StripOwnRealm(info.name) == partnerNorm then
                return info.isConnected and "ONLINE" or "OFFLINE"
            end
        end
    end

    return "OFFLINE"
end

function Sync.GetPresence()
    return partnerPresence
end

function Sync.IsPartnerOnline()
    return partnerPresence == "ONLINE" and GetTime() >= offlineOverrideUntil
end

local function RefreshPresence(allowAutoSync)
    local newPresence = ComputePartnerPresence()
    local changed = (newPresence ~= partnerPresence)
    partnerPresence = newPresence

    if newPresence == "ONLINE" and GetTime() >= offlineOverrideUntil then
        if not wasPartnerOnline then
            wasPartnerOnline = true
            if allowAutoSync and not IsInInstance() then
                if (GetTime() - lastAutoManifestTime) >= 5 then
                    lastAutoManifestTime = GetTime()
                    Sync.SendManifest(nil, false)
                end
            end
        end
    else
        wasPartnerOnline = false
        if changed and newPresence ~= "ONLINE" then
            ClearOutboundQueue()
        end
    end

    if changed then
        ns.Fire("SYNC_STATUS_CHANGED")
    end
end

function Sync.GetStatus()
    local partner = Sync.GetPartnerName()
    if partner == "" then
        return "UNCONFIGURED", "", 0
    end

    local diff = (lastPartnerSync > 0) and (ns.Now() - lastPartnerSync) or nil
    if partnerPresence == "OFFLINE" or GetTime() < offlineOverrideUntil then
        return "OFFLINE", partner, lastPartnerSync
    elseif diff and diff < 60 then
        return "ONLINE", partner, lastPartnerSync
    elseif diff and diff < 600 then
        return "IDLE", partner, lastPartnerSync
    elseif partnerPresence == "ONLINE" then
        return "ONLINE_WAIT", partner, lastPartnerSync
    else
        return "OFFLINE", partner, lastPartnerSync
    end
end

function Sync.SendGuildManifest(target, force)
    if IsInInstance() then return end
    if not force and not Sync.IsPartnerOnline() then return end
    local partner = target or Sync.GetPartnerName()
    if partner == "" then return end

    local guilds = ns.DB.GetAllGuilds(true)
    local entries = {}
    for _, rec in ipairs(guilds) do
        table.insert(entries, EscapeStr(rec.normName) .. "=" .. tostring(rec.updatedAt or 0))
    end
    local payload = "GMAN^" .. table.concat(entries, "~")
    SendChunked(payload, "WHISPER", partner, not force)
end

function Sync.SendManifest(target, force)
    if IsInInstance() then return end
    if not force and not Sync.IsPartnerOnline() then return end
    local partner = target or Sync.GetPartnerName()
    if partner == "" then return end

    if force then
        lastAutoSendTime = 0
    end

    lastPartnerAttempt = ns.Now()
    local targets = ns.DB.GetAllTargets(true)
    local entries = {}
    for _, rec in ipairs(targets) do
        table.insert(entries, EscapeStr(rec.guid) .. "=" .. tostring(rec.updatedAt or 0))
    end
    local payload = "MAN^" .. table.concat(entries, ",")
    SendChunked(payload, "WHISPER", partner, not force)
    Sync.SendGuildManifest(partner, force)
    ns.Fire("SYNC_STATUS_CHANGED")
end

function Sync.PushTarget(rec)
    if IsInInstance() or not rec then return end
    if not Sync.IsPartnerOnline() then return end
    local partner = Sync.GetPartnerName()
    if partner == "" then return end
    SendChunked(SerializeTarget(rec), "WHISPER", partner, true)
end

function Sync.PushGuild(rec)
    if IsInInstance() or not rec then return end
    if not Sync.IsPartnerOnline() then return end
    local partner = Sync.GetPartnerName()
    if partner == "" then return end
    SendChunked(SerializeGuild(rec), "WHISPER", partner, true)
end

function Sync.PushSighting(sighting)
    if IsInInstance() or not sighting or not sighting.guid or sighting.isTest then return end
    if not Sync.IsPartnerOnline() then return end
    local partner = Sync.GetPartnerName()
    if partner == "" then return end

    local now = GetTime()
    if partnerSightCooldown[sighting.guid] and (now - partnerSightCooldown[sighting.guid]) < SIGHTING_PUSH_COOLDOWN then
        return
    end
    partnerSightCooldown[sighting.guid] = now

    local fields = {
        "SIGHT",
        EscapeStr(sighting.guid),
        EscapeStr(sighting.name),
        EscapeStr(sighting.class),
        tostring(sighting.level or 0),
        EscapeStr(sighting.guild),
        tostring(sighting.tier or 2),
        tostring(sighting.mapID or 0),
        string.format("%.4f", sighting.x or 0),
        string.format("%.4f", sighting.y or 0),
        EscapeStr(sighting.zone),
        EscapeStr(sighting.subzone),
        sighting.packDetected and "1" or "0",
        tostring(sighting.packCount or 1),
        sighting.isGuildKos and "1" or "0",
        EscapeStr(sighting.guildReason or ""),
    }
    SendChunked(table.concat(fields, "^"), "WHISPER", partner, true)
end

function Sync.PushPvPEvent(ev)
    if IsInInstance() or not ev or ev.isTest then return end
    if not Sync.IsPartnerOnline() then return end
    local partner = Sync.GetPartnerName()
    if partner == "" then return end

    local evType = ev.type or ev.eventType or "KILL"
    local fields = {
        "EVT",
        EscapeStr(evType),
        EscapeStr(ev.guid or ""),
        EscapeStr(ev.name or "Unknown"),
        EscapeStr(ev.class or "WARRIOR"),
        tostring(ev.level or 0),
        EscapeStr(ev.guild or ""),
        tostring(ev.playerLevel or 0),
        ev.wasKOS and "1" or "0",
        tostring(ev.mapID or 0),
        string.format("%.4f", ev.x or 0),
        string.format("%.4f", ev.y or 0),
        EscapeStr(ev.zone or ""),
        EscapeStr(ev.subzone or ""),
        tostring(ev.timestamp or ns.Now()),
    }
    SendChunked(table.concat(fields, "^"), "WHISPER", partner, true)
end

-- Periodic Heartbeat (keeps Live Partner Sync Pill accurate & auto-heals missed syncs)
C_Timer.NewTicker(HEARTBEAT_INTERVAL, function()
    if IsInInstance() then return end
    local partner = Sync.GetPartnerName()
    if partner == "" then return end

    RefreshPresence(false)
    if not Sync.IsPartnerOnline() then
        ns.Fire("SYNC_STATUS_CHANGED")
        return
    end

    if lastPartnerSync == 0 or (ns.Now() - lastPartnerSync) > 180 then
        Sync.SendManifest(partner, false)
    else
        SendChunked("PING", "WHISPER", partner, true)
    end
    ns.Fire("SYNC_STATUS_CHANGED")
end)

-- Message Handlers
local function HandleCompleteMessage(payload, channel, sender)
    local normSender = StripOwnRealm(sender)
    local partnerNorm = StripOwnRealm(Sync.GetPartnerName())
    local isFromPartner = (channel == "WHISPER" and partnerNorm and normSender == partnerNorm)

    if isFromPartner then
        offlineOverrideUntil = 0
    end

    local f = Split(payload, "^")
    local kind = f[1]

    if kind == "MAN" and isFromPartner then
        lastPartnerSync = ns.Now()
        local remoteMap = {}
        if f[2] and f[2] ~= "" then
            for _, pair in ipairs(Split(f[2], ",")) do
                local g, ts = pair:match("^(.-)=(%d+)$")
                if g then
                    remoteMap[UnescapeStr(g)] = tonumber(ts) or 0
                end
            end
        end

        local wantGuids = {}
        local allLocal = ns.DB.GetAllTargets(true)
        local localMap = {}
        for _, rec in ipairs(allLocal) do
            localMap[rec.guid] = rec
            local rTs = remoteMap[rec.guid] or 0
            if (rec.updatedAt or 0) > rTs then
                SendChunked(SerializeTarget(rec), "WHISPER", sender)
            end
        end

        for rGuid, rTs in pairs(remoteMap) do
            local lRec = localMap[rGuid]
            if not lRec or rTs > (lRec.updatedAt or 0) then
                table.insert(wantGuids, EscapeStr(rGuid))
            end
        end

        if #wantGuids > 0 then
            SendChunked("REQ^" .. table.concat(wantGuids, ","), "WHISPER", sender)
        end
        ns.Fire("SYNC_STATUS_CHANGED")

    elseif kind == "REQ" and isFromPartner then
        lastPartnerSync = ns.Now()
        if f[2] and f[2] ~= "" then
            for _, g in ipairs(Split(f[2], ",")) do
                local guid = UnescapeStr(g)
                local rec = ns.DB.GetTarget(guid, nil, true)
                if rec then
                    SendChunked(SerializeTarget(rec), "WHISPER", sender)
                end
            end
        end
        ns.Fire("SYNC_STATUS_CHANGED")

    elseif kind == "REC" and isFromPartner then
        lastPartnerSync = ns.Now()
        local incoming = DeserializeTarget(payload)
        if incoming then
            ns.DB.MergeTarget(incoming, true)
        end
        ns.Fire("SYNC_STATUS_CHANGED")

    elseif kind == "GMAN" and isFromPartner then
        lastPartnerSync = ns.Now()
        local remoteMap = {}
        if f[2] and f[2] ~= "" then
            for _, pair in ipairs(Split(f[2], "~")) do
                local g, ts = pair:match("^(.-)=(%d+)$")
                if g then
                    remoteMap[UnescapeStr(g)] = tonumber(ts) or 0
                end
            end
        end

        local wantGuilds = {}
        local allLocal = ns.DB.GetAllGuilds(true)
        local localMap = {}
        for _, rec in ipairs(allLocal) do
            localMap[rec.normName] = rec
            local rTs = remoteMap[rec.normName] or 0
            if (rec.updatedAt or 0) > rTs then
                SendChunked(SerializeGuild(rec), "WHISPER", sender)
            end
        end

        for rNorm, rTs in pairs(remoteMap) do
            local lRec = localMap[rNorm]
            if not lRec or rTs > (lRec.updatedAt or 0) then
                table.insert(wantGuilds, EscapeStr(rNorm))
            end
        end

        if #wantGuilds > 0 then
            SendChunked("GREQ^" .. table.concat(wantGuilds, "~"), "WHISPER", sender)
        end
        ns.Fire("SYNC_STATUS_CHANGED")

    elseif kind == "GREQ" and isFromPartner then
        lastPartnerSync = ns.Now()
        if f[2] and f[2] ~= "" then
            for _, g in ipairs(Split(f[2], "~")) do
                local normName = UnescapeStr(g)
                local rec = ns.DB.GetGuild(normName, true)
                if rec then
                    SendChunked(SerializeGuild(rec), "WHISPER", sender)
                end
            end
        end
        ns.Fire("SYNC_STATUS_CHANGED")

    elseif kind == "GREC" and isFromPartner then
        lastPartnerSync = ns.Now()
        local incoming = DeserializeGuild(payload)
        if incoming then
            ns.DB.MergeGuild(incoming)
        end
        ns.Fire("SYNC_STATUS_CHANGED")

    elseif kind == "SIGHT" and isFromPartner then
        lastPartnerSync = ns.Now()
        if #f >= 14 then
            local sighting = {
                guid = UnescapeStr(f[2]),
                name = UnescapeStr(f[3]),
                class = UnescapeStr(f[4]),
                level = tonumber(f[5]) or 0,
                guild = UnescapeStr(f[6]),
                tier = tonumber(f[7]) or 2,
                mapID = tonumber(f[8]) or 0,
                x = tonumber(f[9]) or 0,
                y = tonumber(f[10]) or 0,
                zone = UnescapeStr(f[11]),
                subzone = UnescapeStr(f[12]),
                packDetected = (f[13] == "1"),
                packCount = tonumber(f[14]) or 1,
                isGuildKos = (f[15] == "1"),
                guildReason = (f[16] and UnescapeStr(f[16])) or "",
                reporter = sender .. " (Partner)",
                timestamp = ns.Now(),
            }
            if sighting.guid ~= "" and sighting.name ~= "" then
                ns.DB.AddSighting(sighting)
                ns.Fire("PARTNER_SIGHTING_RECEIVED", sighting)
            end
        end
        ns.Fire("SYNC_STATUS_CHANGED")

    elseif kind == "EVT" and isFromPartner then
        lastPartnerSync = ns.Now()
        if #f >= 15 then
            local evType = UnescapeStr(f[2])
            if evType ~= "KILL" and evType ~= "DEATH" then
                evType = "KILL"
            end
            local name = UnescapeStr(f[4])
            if name ~= "" then
                local incomingEv = {
                    type = evType,
                    eventType = evType,
                    actor = "partner",
                    guid = UnescapeStr(f[3]),
                    name = name,
                    normName = ns.NormalizeName(name) or "",
                    class = UnescapeStr(f[5]),
                    level = tonumber(f[6]) or 0,
                    guild = UnescapeStr(f[7]),
                    playerLevel = tonumber(f[8]) or 0,
                    wasKOS = (f[9] == "1"),
                    mapID = tonumber(f[10]) or 0,
                    x = tonumber(f[11]) or 0,
                    y = tonumber(f[12]) or 0,
                    zone = UnescapeStr(f[13]),
                    subzone = UnescapeStr(f[14]),
                    timestamp = tonumber(f[15]) or ns.Now(),
                }
                if ns.DB and ns.DB.RecordPvPEvent then
                    ns.DB.RecordPvPEvent(incomingEv)
                end
            end
        end
        ns.Fire("SYNC_STATUS_CHANGED")

    elseif kind == "PING" and isFromPartner then
        lastPartnerSync = ns.Now()
        SendChunked("PONG", "WHISPER", sender)
        ns.Fire("SYNC_STATUS_CHANGED")

    elseif kind == "PONG" and isFromPartner then
        lastPartnerSync = ns.Now()
        ns.Fire("SYNC_STATUS_CHANGED")
    end
end

-- Addon Message & Presence Receiver
local syncFrame = CreateFrame("Frame")
syncFrame:RegisterEvent("CHAT_MSG_ADDON")
syncFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
syncFrame:RegisterEvent("UNIT_CONNECTION")
syncFrame:SetScript("OnEvent", function(self, event, arg1, arg2, arg3, arg4)
    if event == "GROUP_ROSTER_UPDATE" then
        if ComputePartnerPresence() == "ONLINE" then
            offlineOverrideUntil = 0
        end
        RefreshPresence(true)
        return
    elseif event == "UNIT_CONNECTION" then
        local unit = arg1
        if unit and not ns.IsSecret(unit) and type(unit) == "string" and (unit:match("^party") or unit:match("^raid")) then
            if ComputePartnerPresence() == "ONLINE" then
                offlineOverrideUntil = 0
            end
            RefreshPresence(true)
        end
        return
    end

    local prefix, message, channel, sender = arg1, arg2, arg3, arg4
    if IsInInstance() then return end
    if ns.IsSecret(prefix) or ns.IsSecret(message) or ns.IsSecret(channel) or ns.IsSecret(sender) then
        return
    end
    if prefix ~= ns.PREFIX then return end
    if type(message) ~= "string" then return end

    local msgId, idxStr, totalStr, data = message:match("^([^|]+)|(%d+)|(%d+)|(.*)$")
    if not msgId then return end

    local idx = tonumber(idxStr)
    local total = tonumber(totalStr)
    if not idx or not total or idx < 1 or idx > total then return end

    if total == 1 then
        HandleCompleteMessage(data, channel, sender)
        return
    end

    local key = sender .. ":" .. msgId
    local entry = reassembly[key]
    if not entry then
        entry = { parts = {}, total = total, received = 0, ts = GetTime() }
        reassembly[key] = entry
    end
    if not entry.parts[idx] then
        entry.parts[idx] = data
        entry.received = entry.received + 1
    end
    entry.ts = GetTime()

    if entry.received >= entry.total then
        local full = table.concat(entry.parts)
        reassembly[key] = nil
        HandleCompleteMessage(full, channel, sender)
    end
end)

-- Narrow Race-Window Filter for Automatic Whisper Errors
if ChatFrame_AddMessageEventFilter and ERR_CHAT_PLAYER_NOT_FOUND_S then
    ChatFrame_AddMessageEventFilter("CHAT_MSG_SYSTEM", function(_, _, msg)
        if IsInInstance() then return false end
        if ns.IsSecret(msg) or type(msg) ~= "string" then return false end
        if (GetTime() - lastAutoSendTime) > 3 then return false end

        local partner = Sync.GetPartnerName()
        if partner == "" then return false end

        local expected = string.format(ERR_CHAT_PLAYER_NOT_FOUND_S, partner)
        if msg == expected then
            ClearOutboundQueue()
            offlineOverrideUntil = GetTime() + 15
            wasPartnerOnline = false
            ns.Fire("SYNC_STATUS_CHANGED")
            return true
        end
        return false
    end)
end

-- Event Bus Subscriptions
ns.On("PLAYER_ENTERING_WORLD", function()
    if IsInInstance() then return end
    RefreshPresence(false)
    C_Timer.After(2, function()
        RefreshPresence(true)
    end)
end)

ns.On("SETTING_CHANGED", function(key)
    if key == "partnerName" then
        lastPartnerSync = 0
        wasPartnerOnline = false
        offlineOverrideUntil = 0
        lastAutoManifestTime = 0
        ClearOutboundQueue()
        RefreshPresence(true)
        ns.Fire("SYNC_STATUS_CHANGED")
    end
end)

ns.On("SYNC_REQUEST_NOW", function()
    local partner = Sync.GetPartnerName()
    if partner == "" then
        ns.Print("No sync partner configured. Set one in Sync & Settings.")
        return
    end
    if IsInInstance() then
        ns.Print("Sync disabled while inside an instance.")
        return
    end
    Sync.SendManifest(partner, true)
    ns.Print("Sync handshake sent to " .. partner .. ".")
end)

ns.On("TARGET_UPDATED", function(rec, skipSync)
    if not skipSync then
        Sync.PushTarget(rec)
    end
end)

ns.On("TARGET_DELETED", function(rec, skipSync)
    if not skipSync then
        Sync.PushTarget(rec)
    end
end)

ns.On("GUILD_UPDATED", function(rec, skipSync)
    if not skipSync then
        Sync.PushGuild(rec)
    end
end)

ns.On("GUILD_DELETED", function(rec, skipSync)
    if not skipSync then
        Sync.PushGuild(rec)
    end
end)
