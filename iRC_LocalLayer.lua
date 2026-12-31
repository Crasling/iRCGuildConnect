local _, private = ...
local iRC = private and private.iRC
if not iRC or not iRC:IsForeverClient() then return end

-- GUIDs are unique within the current client session. Keep complete NPC
-- identities in memory to recognize previous visits, never compare the
-- obfuscated fields across clients or persist them in saved variables.
local realmFieldsObscured = (tonumber(iRC.GameBuild) or math.huge) >= 71037
local SAMPLE_LIFETIME, MAX_SAMPLES = 8, 8
local LABEL_LIFETIME = 3600
local MAX_LAYER_GUIDS, MAX_LAYER_RECORDS, MAX_ZONE_RECORDS = 200, 80, 24
local RETURN_MATCHES, SETTLE_SAMPLES = 2, 3
local MAX_REFERENCES, MAX_REFERENCE_IDS = 12, 8
local CHANGED_STATUS_SECONDS = 5
local TRANSFER_DEBOUNCE = 3
local reader = { samples = {}, stale = {}, labels = {} }
iRC.LocalLayerReader = reader

function reader:NeedsEvidence(now)
    return now >= (self.quietUntil or 0)
end

function reader:UsesSessionRecognition()
    return realmFieldsObscured
end

local function forgetLabel(reader, entries, id, entry)
    entries[id] = nil
    if reader.reading and reader.reading.matches then reader.reading.matches[entry] = nil end
    if reader.departed == entry then reader.departed = nil end
end

local function compactNumbers(entries)
    local ordered = {}
    for _, entry in pairs(entries) do ordered[#ordered + 1] = entry end
    table.sort(ordered, function(a, b) return a.number < b.number end)
    local changed = false
    for number, entry in ipairs(ordered) do
        if entry.number ~= number then
            entry.number = number
            changed = true
        end
    end
    return changed
end

local function pruneLabels(reader, now, mapId, reserveSlot)
    local total, inZone = 0, 0
    local changed = false
    local oldest, oldestInZone
    local active = reader.reading and reader.reading.entry
    for zone, entries in pairs(reader.labels) do
        for id, entry in pairs(entries) do
            if entry ~= active and now - entry.seenAt >= LABEL_LIFETIME then
                forgetLabel(reader, entries, id, entry)
                changed = true
            else
                total = total + 1
                if entry ~= active and (not oldest or entry.seenAt < oldest.entry.seenAt) then
                    oldest = { zone = zone, id = id, entry = entry }
                end
                if zone == mapId then
                    inZone = inZone + 1
                    if entry ~= active and (not oldestInZone or entry.seenAt < oldestInZone.entry.seenAt) then
                        oldestInZone = { zone = zone, id = id, entry = entry }
                    end
                end
            end
        end
        if not next(entries) then reader.labels[zone] = nil
        elseif realmFieldsObscured and compactNumbers(entries) then changed = true end
    end
    if not realmFieldsObscured or not reserveSlot then return changed end
    local evict = inZone >= MAX_ZONE_RECORDS and oldestInZone or total >= MAX_LAYER_RECORDS and oldest
    if evict then
        local entries = reader.labels[evict.zone]
        forgetLabel(reader, entries, evict.id, evict.entry)
        if not next(entries) then reader.labels[evict.zone] = nil else compactNumbers(entries) end
        changed = true
    end
    return changed
end

function reader:PruneHistory(now)
    if now < (self.nextHistoryPrune or 0) then return end
    self.nextHistoryPrune = now + 60
    local changed = pruneLabels(self, now)
    for guid, expiresAt in pairs(self.stale) do
        if expiresAt <= now then self.stale[guid] = nil end
    end
    for index = #self.samples, 1, -1 do
        if now - self.samples[index].at >= SAMPLE_LIFETIME then table.remove(self.samples, index) end
    end
    return changed
end

local function numberEntry(reader, mapId, key, now)
    pruneLabels(reader, now, mapId, true)
    local labels = reader.labels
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

local function ensureSessionVisit(reader, now)
    if not realmFieldsObscured or not reader.mapId or reader.reading then return false end
    local id = {}
    local entry = numberEntry(reader, reader.mapId, id, now)
    entry.guids, entry.guidOrder = {}, {}
    entry.transferVisit = reader.transferredAt ~= nil
    reader.reading = { entry = entry, id = id, matches = {}, provisional = true }
    if iRC.DebugMsg then
        iRC:DebugMsg(("Local layer visit %d in zone %d."):format(entry.number, reader.mapId), 3)
    end
    return true
end

function reader:Reset(mapId, now, reason)
    local leaving = reason == "instance" or reason == "leave"
    if realmFieldsObscured then
        -- World and zone notifications can arrive repeatedly during a shard
        -- swap, and the map may temporarily be unavailable. Only a genuine
        -- zone change or a confirmed transfer starts another visit.
        if reason == "zone" or reason == "world" then
            if not mapId then return false end
            if mapId == self.mapId then
                local reading = self.reading
                -- A map that was not observed for an entire history lifetime
                -- must start a fresh visit, even if its ID matches the last one.
                if reading and now - reading.entry.seenAt >= LABEL_LIFETIME then
                    local entries = self.labels[mapId]
                    if entries then forgetLabel(self, entries, reading.id, reading.entry) end
                    self.reading, self.departed = nil, nil
                    self.samples, self.stale = {}, {}
                    self.transferredAt, self.changedUntil = nil, nil
                    self.lastTransferEventAt, self.lastTransferEventMap = nil, nil
                    self.quietUntil = now + 1
                end
                local changed = self:PruneHistory(now)
                if self.reading then self.reading.entry.seenAt = now end
                return ensureSessionVisit(self, now) or changed
            end
        elseif reason == "transfer" then
            local elapsed = self.lastTransferEventAt and now - self.lastTransferEventAt
            if elapsed and elapsed >= 0 and elapsed < TRANSFER_DEBOUNCE
                and (not mapId or not self.mapId or mapId == self.mapId)
                and (not mapId or not self.lastTransferEventMap or mapId == self.lastTransferEventMap)
                and (not self.reading or (#self.reading.entry.guidOrder == 0 and not self.reading.peerConfirmed)) then
                self.lastTransferEventAt = now
                self.mapId = self.mapId or mapId
                return ensureSessionVisit(self, now)
            end
            -- A transfer reported after the zone MapID changes can be followed
            -- by another event for the same arrival. Track both event orders.
            self.lastTransferEventAt = now
            self.lastTransferEventMap = mapId or self.mapId
        elseif leaving and not self.mapId and not self.reading then
            return false
        end
    end
    if reason == "zone" and mapId and mapId == self.mapId then
        return ensureSessionVisit(self, now)
    end
    if reason ~= "transfer" and not leaving and self.transferredAt and now - self.transferredAt < SAMPLE_LIFETIME
        and (not mapId or not self.mapId or mapId == self.mapId) then
        self.mapId = self.mapId or mapId
        return ensureSessionVisit(self, now)
    end
    local transferred = reason == "transfer" and (not mapId or not self.mapId or mapId == self.mapId)

    -- Map readings can briefly alternate at zone boundaries. An ordinary
    -- arrival that never observed an NPC or peer cannot establish a separate
    -- layer. Likewise, an empty transfer immediately before a boundary
    -- belongs to the destination zone. Keep actual same-zone swap history.
    if realmFieldsObscured and self.mapId and (leaving or (mapId and mapId ~= self.mapId)) then
        local reading = self.reading
        local boundaryTransfer = self.transferredAt and now >= self.transferredAt
            and now - self.transferredAt < SAMPLE_LIFETIME
        if reading and reading.provisional and not reading.peerConfirmed and #reading.entry.guidOrder == 0
            and (not reading.entry.transferVisit or boundaryTransfer) then
            local entries = self.labels[self.mapId]
            if entries then
                forgetLabel(self, entries, reading.id, reading.entry)
                if not next(entries) then self.labels[self.mapId] = nil end
            end
            self.reading = nil
            if boundaryTransfer and mapId then self.lastTransferEventMap = mapId end
        end
    end

    for guid, expiresAt in pairs(self.stale) do
        if expiresAt <= now then self.stale[guid] = nil end
    end
    for _, sample in ipairs(self.samples) do self.stale[sample.guid] = now + SAMPLE_LIFETIME end
    local previous = self.reading and self.reading.entry
    if realmFieldsObscured and previous then
        previous.leftAt = now
        -- A long-unobserved active label must not become fresh again just
        -- because the next readable map finally shows that we left.
        if now - previous.seenAt < LABEL_LIFETIME then previous.seenAt = now end
        -- Nearby units can remain loaded briefly after crossing a boundary.
        for guid in pairs(previous.guids or {}) do self.stale[guid] = now + SAMPLE_LIFETIME end
    end
    self.departed = transferred and previous or nil
    self.samples = {}
    if realmFieldsObscured then self.mapId = mapId
    else self.mapId = mapId or (transferred and self.mapId or nil) end
    self.reading = nil
    self.transferredAt = transferred and now or nil
    self.changedUntil = realmFieldsObscured and transferred and (now + CHANGED_STATUS_SECONDS) or nil
    self.quietUntil = now + (self.transferredAt and 3 or 1)
    -- A zone or transfer establishes a provisional visit immediately. NPCs
    -- refine that visit when they become available.
    ensureSessionVisit(self, now)
    return true
end

local function rememberReference(entry, reference, layerSwapId)
    if not reference then return end
    entry.references = entry.references or {}
    entry.referenceOrder = entry.referenceOrder or {}
    local ids = entry.references[reference]
    if not ids then
        if #entry.referenceOrder >= MAX_REFERENCES then
            entry.references[table.remove(entry.referenceOrder, 1)] = nil
        end
        ids = {}
        entry.references[reference] = ids
        entry.referenceOrder[#entry.referenceOrder + 1] = reference
    end
    if layerSwapId and not ids[layerSwapId] then
        local count = 0
        for _ in pairs(ids) do count = count + 1 end
        if count < MAX_REFERENCE_IDS then ids[layerSwapId] = true end
    end
end

local function rememberGuid(entry, guid, worldReference, layerSwapId, now)
    if not entry.guids then entry.guids, entry.guidOrder = {}, {} end
    entry.seenAt = now
    if entry.guids[guid] then return false end
    if #entry.guidOrder >= MAX_LAYER_GUIDS then
        entry.guids[table.remove(entry.guidOrder, 1)] = nil
    end
    entry.guids[guid] = { world = worldReference, route = layerSwapId }
    entry.guidOrder[#entry.guidOrder + 1] = guid
    rememberReference(entry, worldReference, layerSwapId)
    return true
end

local function observeSession(reader, mapId, guid, now, worldReference, layerSwapId)
    local created = ensureSessionVisit(reader, now)
    local reading = reader.reading
    if not reading then return false end
    local entry = reading.entry
    local firstObservation = #entry.guidOrder == 0
    if not rememberGuid(entry, guid, worldReference, layerSwapId, now) then return created end
    local changed = created or firstObservation
    if reading.provisional and #entry.guidOrder >= SETTLE_SAMPLES then
        reading.provisional, changed = false, true
    end
    if reading.returned then return changed end

    -- Matching two distinct complete GUIDs is positive evidence of a return.
    -- A missing match is inconclusive, since creatures respawn and move.
    local matched, ambiguous
    for id, previous in pairs(reader.labels[mapId]) do
        if id ~= reading.id and previous.guids and now - previous.seenAt < LABEL_LIFETIME then
            local evidence = reading.matches[previous]
            if previous.guids[guid] then
                if not evidence then
                    evidence = { first = guid, count = 1 }
                    reading.matches[previous] = evidence
                elseif evidence.first ~= guid then
                    evidence.count = RETURN_MATCHES
                end
            end
            if evidence and evidence.count >= RETURN_MATCHES then
                if matched then ambiguous = true else matched = { id = id, entry = previous } end
            end
        end
    end
    if not matched or ambiguous then return changed end

    local previous = matched.entry
    local away = previous.leftAt and math.max(0, now - previous.leftAt) or nil
    for _, observed in ipairs(entry.guidOrder) do
        local sample = entry.guids[observed]
        rememberGuid(previous, observed, sample.world, sample.route, now)
    end
    reader.labels[mapId][reading.id] = nil
    previous.leftAt = nil
    reader.reading = { entry = previous, id = matched.id, returned = true, returnedAfter = away, provisional = false }
    reader.changedUntil = now + CHANGED_STATUS_SECONDS
    return true
end

function reader:Observe(mapId, guid, realm, now, worldReference, layerSwapId)
    if iRC:IsSecretValue(guid) or type(guid) ~= "string" or guid == "" then return false end
    if mapId ~= self.mapId or not self:NeedsEvidence(now) or now < (self.stale[guid] or 0) then return false end
    if realmFieldsObscured then
        -- A confirmed transfer moved us away from this visit. A lingering
        -- creature from it cannot re-establish that visit on its own.
        if self.departed and self.departed.guids and self.departed.guids[guid] then return false end
        return observeSession(self, mapId, guid, now, worldReference, layerSwapId)
    end
    if not realmFieldsObscured and realm <= 0 then return false end

    local key = realm
    for index = #self.samples, 1, -1 do
        local sample = self.samples[index]
        if now - sample.at > SAMPLE_LIFETIME then
            table.remove(self.samples, index)
        elseif sample.guid == guid then
            return false
        end
    end
    if #self.samples >= MAX_SAMPLES then table.remove(self.samples, 1) end
    self.samples[#self.samples + 1] = {
        guid = guid, key = key, at = now, worldReference = worldReference, layerSwapId = layerSwapId,
    }

    local entry = numberEntry(self, mapId, realm, now)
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
        if (entry.guidOrder or entry.references and next(entry.references)) and now - entry.seenAt < LABEL_LIFETIME then
            local row = { number = entry.number, references = {}, matches = {}, npcCount = entry.guidOrder and #entry.guidOrder }
            for reference, layerSwapIds in pairs(entry.references or {}) do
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
    if realmFieldsObscured and (not mapId or self.mapId ~= mapId) then
        if self.transferredAt and self.changedUntil and now < self.changedUntil then
            return "transfer", nil, self.changedUntil
        end
        return "unverified"
    end
    if not mapId or (self.mapId and self.mapId ~= mapId) then return "waiting" end
    if self.reading then
        if self.changedUntil and now < self.changedUntil then
            return self.reading.returned and "returned" or "new", self.reading.entry.number, self.changedUntil
        end
        return "current", self.reading.entry.number
    end
    if self.transferredAt then return "transfer" end
    return "waiting"
end
