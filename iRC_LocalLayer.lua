local _, private = ...
local iRC = private and private.iRC
if not iRC or not iRC:IsForeverClient() then return end

-- Newer Forever builds obfuscate the realm field of NPC GUIDs. Nearby NPCs
-- can still establish a local reading, but only a shard event confirms a move.
local realmFieldsObscured = (tonumber(iRC.GameBuild) or math.huge) >= 71037
local SAMPLE_LIFETIME, MAX_SAMPLES = 8, 8
local LABEL_LIFETIME = 3600
local CHANGED_STATUS_SECONDS = 5
local reader = { samples = {}, stale = {}, labels = {} }
iRC.LocalLayerReader = reader

function reader:Reset(mapId, now, reason)
    if reason == "zone" and mapId and mapId == self.mapId then return end
    if reason ~= "transfer" and self.transferredAt and now - self.transferredAt < SAMPLE_LIFETIME
        and (not mapId or not self.mapId or mapId == self.mapId) then
        self.mapId = self.mapId or mapId
        return
    end
    local transferred = reason == "transfer" and (not mapId or not self.mapId or mapId == self.mapId)

    for guid, expiresAt in pairs(self.stale) do
        if expiresAt <= now then self.stale[guid] = nil end
    end
    for _, sample in ipairs(self.samples) do self.stale[sample.guid] = now + SAMPLE_LIFETIME end
    self.samples = {}
    self.mapId, self.reading = mapId or (transferred and self.mapId or nil), nil
    self.transferredAt = transferred and now or nil
    self.changedUntil = nil
    self.quietUntil = now + (self.transferredAt and 3 or 1)
    return true
end

function reader:NeedsEvidence(now)
    return (not realmFieldsObscured or not self.reading) and now >= (self.quietUntil or 0)
end

local function numberEntry(reader, mapId, key, now)
    local labels = reader.labels
    for zone, entries in pairs(labels) do
        for id, entry in pairs(entries) do
            if now - entry.seenAt >= LABEL_LIFETIME then entries[id] = nil end
        end
        if not next(entries) then labels[zone] = nil end
    end
    local zoneLabels = labels[mapId] or {}
    labels[mapId] = zoneLabels
    local entry = zoneLabels[key]
    if not entry then
        local used = {}
        for _, other in pairs(zoneLabels) do used[other.number] = true end
        local number = 1
        while used[number] do number = number + 1 end
        entry = { number = number }
        zoneLabels[key] = entry
    end
    entry.seenAt = now
    return entry
end

function reader:Observe(mapId, guid, realm, now, worldReference, layerSwapId)
    if mapId ~= self.mapId or not self:NeedsEvidence(now) or now < (self.stale[guid] or 0) then return false end
    if not realmFieldsObscured and realm <= 0 then return false end

    local key = realmFieldsObscured and 0 or realm
    local votes = 1
    for index = #self.samples, 1, -1 do
        local sample = self.samples[index]
        if now - sample.at > SAMPLE_LIFETIME then
            table.remove(self.samples, index)
        elseif sample.guid == guid then
            return false
        end
    end
    if #self.samples >= MAX_SAMPLES then table.remove(self.samples, 1) end
    for _, sample in ipairs(self.samples) do
        if sample.key == key then votes = votes + 1 end
    end
    self.samples[#self.samples + 1] = {
        guid = guid, key = key, at = now, worldReference = worldReference, layerSwapId = layerSwapId,
    }

    if votes < (self.reading and 3 or 2) then return false end
    local entry = numberEntry(self, mapId, realmFieldsObscured and {} or realm, now)
    -- References are local observations. Keep the samples together even if
    -- their public GUID fields differ on the same layer.
    entry.references = {}
    for _, sample in ipairs(self.samples) do
        if sample.key == key and sample.worldReference then
            local layerSwapIds = entry.references[sample.worldReference] or {}
            if sample.layerSwapId then layerSwapIds[sample.layerSwapId] = true end
            entry.references[sample.worldReference] = layerSwapIds
        end
    end
    if self.reading and self.reading.entry == entry then return false end
    if not self.reading and self.transferredAt then self.changedUntil = now + CHANGED_STATUS_SECONDS end
    self.reading = { entry = entry }
    return true
end

function reader:GetReading(mapId)
    return self.mapId == mapId and self.reading or nil
end

function reader:GetLayerReferenceRows(mapId, now)
    local rows, byReference = {}, {}
    for _, entry in pairs(self.labels[mapId] or {}) do
        if entry.references and next(entry.references) and now - entry.seenAt < LABEL_LIFETIME then
            local row = { number = entry.number, references = {}, matches = {} }
            for reference, layerSwapIds in pairs(entry.references) do
                local ids = {}
                for id in pairs(layerSwapIds) do ids[#ids + 1] = id end
                table.sort(ids)
                row.references[#row.references + 1] = { world = reference, layerSwapIds = ids }
                local peers = byReference[reference] or {}
                for _, peer in ipairs(peers) do
                    row.matches[peer.number] = true
                    peer.matches[row.number] = true
                end
                peers[#peers + 1] = row
                byReference[reference] = peers
            end
            table.sort(row.references, function(a, b) return a.world < b.world end)
            rows[#rows + 1] = row
        end
    end
    table.sort(rows, function(a, b) return a.number < b.number end)
    return rows
end

function reader:AgreeOnNumber(mapId, number)
    local reading = self:GetReading(mapId)
    if not reading then return nil end
    local entry = reading.entry
    -- Both peers can make the same choice without waiting for a group leader.
    -- A displaced local reading keeps the slot this reading just vacated.
    if number < entry.number then
        for _, other in pairs(self.labels[mapId]) do
            if other.number == number then
                other.number = entry.number
                break
            end
        end
        entry.number = number
    end
    reading.peerConfirmed = true
    return entry.number
end

function reader:GetStatus(mapId, now)
    if not mapId or (self.mapId and self.mapId ~= mapId) then return "waiting" end
    if self.reading then
        if self.changedUntil and now < self.changedUntil then
            return "new", self.reading.entry.number, self.changedUntil
        end
        return "current", self.reading.entry.number
    end
    if self.transferredAt then return "transfer" end
    return "waiting"
end
