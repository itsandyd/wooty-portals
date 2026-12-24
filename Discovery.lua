-- The finder lists session-only offers from the mages who sent them.
local _, ns = ...
local T, D = ns.Transport, {}
ns.Discovery = D

local OFFER_TTL, MAX_OFFERS = 90, 128
local QUERY_COOLDOWN, REPLY_WINDOW, CHECK_SECONDS = 10, 10, 5
local offers, listeners = {}, {}
local notifyPending = false

function D.OnChanged(fn)
    listeners[#listeners + 1] = fn
end

local function changed()
    if notifyPending or #listeners == 0 then return end
    notifyPending = true
    C_Timer.After(0, function()
        notifyPending = false
        for _, fn in ipairs(listeners) do fn() end
    end)
end

local function prune()
    local now = GetTime()
    for key, row in pairs(offers) do
        if now >= row.expires or ns.Shop.IsBlocked(row.name) then
            offers[key] = nil
            changed()
        end
    end
end

local function copy(fields)
    local result = {}
    for k, v in pairs(fields) do result[k] = v end
    result.destinations = { unpack(fields.destinations) }
    return result
end

local function sells(row, destination)
    if not destination then return true end
    for _, city in ipairs(row.destinations) do
        if city == destination then return true end
    end
    return false
end

function D.Rows(destination)
    prune()
    local rows = {}
    if not T.Available() then return rows end
    for _, row in pairs(offers) do
        if sells(row, destination) then rows[#rows + 1] = copy(row) end
    end
    table.sort(rows, function(a, b)
        if a.busy ~= b.busy then return not a.busy end
        return a.key < b.key
    end)
    return rows
end

-- How many mages have a live offer from each town, for the Cities tab. Read only:
-- it asks nobody, and changes nothing in the list.
function D.TownCounts()
    local counts, now = {}, GetTime()
    if not T.Available() then return counts end
    for _, row in pairs(offers) do
        if now < row.expires and not row.busy and not row.shopSince and not ns.Shop.IsBlocked(row.name) then
            counts[row.town] = (counts[row.town] or 0) + 1
        end
    end
    return counts
end

-- This mage has since said their ordinary shop is open ("Count me"), so an offer
-- still held is an old one whose end was missed. It stops counting for the
-- Cities tab until they send a new one.
function D.ShopSince(key)
    if offers[key] then offers[key].shopSince = true end
end

T.On("O", function(fields, sender, route)
    if not T.Available() then return end
    local key, now = T.Key(sender), GetTime()
    if not offers[key] then
        prune()
        local oldest, count = nil, 0
        for k, row in pairs(offers) do
            if not oldest or row.seenAt < offers[oldest].seenAt then oldest = k end
            count = count + 1
        end
        if count >= MAX_OFFERS then offers[oldest] = nil end
    end
    local row = copy(fields)
    row.key, row.name, row.source, row.confirmed = key, sender, route, true
    row.status, row.seenAt, row.expires = row.busy and "busy" or "open", now, now + OFFER_TTL
    offers[key] = row
    changed()
end)

T.On("F", function(_, sender)
    local key = T.Key(sender)
    if offers[key] then
        offers[key] = nil
        changed()
    end
end)

local function localPresence()
    return ns.MageCalls.Presence()
end

local generation, advertised, lastPublish = 0, false, -math.huge
local function sameOffer(snapshot)
    local current = localPresence()
    if not current then return false end
    for k, v in pairs(snapshot) do
        if k ~= "destinations" and current[k] ~= v then return false end
    end
    if #current.destinations ~= #snapshot.destinations then return false end
    for i, city in ipairs(snapshot.destinations) do
        if current.destinations[i] ~= city then return false end
    end
    return true
end

local function sendOffer(kind, fields, route, target, queryRoute, queryPath)
    local snapshot, shift = copy(fields), generation
    local job = T.Send(kind, snapshot, route, target, { ttl = 15, valid = function()
        if shift ~= generation then return false end
        -- A private reply to a public query still belongs to its original route.
        if queryRoute == "CHANNEL" or queryRoute == "GUILD" then
            local channel, guild = T.OfferRoutes()
            if queryRoute == "CHANNEL" and not channel or queryRoute == "GUILD" and not guild then return false end
            -- Asked on a data channel: answer only while that same channel is
            -- still on and joined (WootyNet "NET", WootyPortals "CHANNEL").
            if (queryPath == "NET" or queryPath == "CHANNEL") and not T.ChannelLabels()[queryPath] then return false end
        end
        return sameOffer(snapshot)
    end })
    if job then advertised = true end
    return job
end

local publicJobs = {}
local function publish()
    local fields = localPresence()
    if not fields and not advertised then return end
    for _, job in ipairs(publicJobs) do T.Cancel(job) end
    publicJobs = {}
    for _, route in ipairs({ "CHANNEL", "GUILD" }) do
        local job
        if fields then
            job = sendOffer("O", fields, route)
        else
            job = T.Send("F", {}, route, nil, { ttl = 20, valid = function()
                return not localPresence()
            end })
        end
        if job then publicJobs[#publicJobs + 1] = job end
    end
    if not fields then advertised = false end
    lastPublish = GetTime()
    return #publicJobs > 0
end

-- A public chat lead can prompt a fresh first-hand listing. It never
-- supplies a private target or contributes any fields to that listing.
function D.SharePickupOffer()
    local fields = localPresence()
    if fields and fields.remote then return publish() end
end

function D.ShiftChanged()
    generation = generation + 1
    publish()
end

local function heartbeat()
    if GetTime() - lastPublish >= 30 then publish() end
    C_Timer.After(38 + math.random(0, 4), heartbeat)
end

-- Modern finders refresh every ten seconds. Legacy Q keeps its minute limit.
-- Six admissions per ten seconds also bounds this short-lived name table.
local replied, windowStart, count = {}, 0, 0
local function answer(kind, sender, route, path)
    local now, key = GetTime(), T.Key(sender)
    if now - windowStart >= REPLY_WINDOW then
        windowStart, count = now, 0
        for k, at in pairs(replied) do
            if now - at >= 60 then replied[k] = nil end
        end
    end
    if count >= 6 or replied[key] and now - replied[key] < (kind == "S" and 60 or QUERY_COOLDOWN) then return end
    local fields = localPresence()
    if not fields then return end
    if sendOffer(kind, fields, "WHISPER", sender, route, path) then
        replied[key], count = now, count + 1
    end
end

T.On("N", function(_, sender, route, _, path) answer("O", sender, route, path) end)
T.On("Q", function(_, sender, route, _, path) answer("S", sender, route, path) end)

local nextQuery, scanState, queried = 0, "idle", nil
local lastAttempt = "none"

local function finishScan(scan)
    if queried ~= scan then return end
    queried = nil
    scanState = scan.sent and "complete" or "unavailable"
    if not scan.sent then
        for _, job in ipairs(scan.jobs) do
            if job.throttled then scanState = "throttled" end
        end
    end
    lastAttempt = scanState
    changed()
end

function D.CloseScan()
    local scan = queried
    queried, scanState = nil, "idle"
    if scan then
        for _, job in ipairs(scan.jobs) do T.Cancel(job) end
    end
end

function D.ScanStatus()
    if queried and GetTime() >= queried.deadline then finishScan(queried) end
    local channel, guild, reason, gate = T.OfferRoutes()
    local wait = math.max(0, math.ceil(nextQuery - GetTime()))
    if reason then return reason, wait, gate end
    if scanState == "complete" and channel and not guild and not next(offers) and not T.ChannelConfirmed() then
        return "unconfirmed", wait
    end
    return scanState, wait
end

function D.Scan()
    ns.Net.OnClick() -- Refresh offers is a click: finish a WootyNet join a timer couldn't do
    local channel, guild, reason, gate = T.OfferRoutes()
    if reason then
        lastAttempt = gate or reason
        return false, reason, gate
    end
    if GetTime() < nextQuery then
        lastAttempt = "cooldown"
        return false, "cooldown"
    end
    local scan = { jobs = {}, pending = 0, deadline = GetTime() + CHECK_SECONDS }
    local function done(sent)
        if queried ~= scan then return end
        scan.sent = scan.sent or sent
        scan.pending = scan.pending - 1
        if scan.pending == 0 and not scan.sent then finishScan(scan) end
    end
    local opts = { ttl = CHECK_SECONDS, done = done }
    if channel then scan.jobs[#scan.jobs + 1] = T.Send("N", {}, "CHANNEL", nil, opts) end
    if guild then scan.jobs[#scan.jobs + 1] = T.Send("N", {}, "GUILD", nil, opts) end
    scan.pending = #scan.jobs
    if scan.pending == 0 then
        scanState = "unavailable"
        lastAttempt = scanState
        changed()
        return false, scanState
    end
    queried, scanState, nextQuery = scan, "searching", GetTime() + QUERY_COOLDOWN
    lastAttempt = "checking"
    C_Timer.After(CHECK_SECONDS, function() finishScan(scan) end)
    changed()
    return true
end

-- Both slash aliases share this local, read-only summary.
function D.DebugWho()
    local state, wait = D.ScanStatus()
    return ("Finder %s · %s · %d offers · refresh in %ds · last refresh: %s"):format(ns.VERSION, state, #D.Rows(), wait, lastAttempt)
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_GUILD_UPDATE")
frame:RegisterEvent("CHAT_MSG_CHANNEL_NOTICE")
frame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" then
        C_Timer.After(10 + math.random(0, 10), heartbeat)
        C_Timer.NewTicker(5, prune)
    else
        changed()
    end
end)
