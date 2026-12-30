-- First-hand add-on traffic. See schemas below for the exact wire field order.
-- A consumer can register at file load:
--   ns.Transport.On("C", function(fields, sender) MageCalls.Receive(sender, fields) end)
-- local h = T.Send("C", {id="ride1", destination="Undercity", mode="local",
--     resting=true, town="Orgrimmar"}, "WHISPER", mage, {
--     ttl=60, valid=function() return pending == call end,
--     done=function(sent, reason) call.sendFailure = not sent and reason end })
-- T.Cancel(h) invalidates a queued send. "sent" means accepted by the local API.
-- On the CHANNEL route each data channel gets its own copy; handle.channels
-- lists those that accepted one. done(true, "partial") means some, not all.
-- opts.copied(label) runs as each copy is accepted.
-- Handlers get the sender suitable for replies (realm-qualified when available) and T.Key(sender) for
-- comparisons. Consumers own call correlation, location privacy and sharing consent.
local _, ns = ...
local T = {}
ns.Transport = T

local PREFIX, INTERVAL, MAX_QUEUE = "WOOTY", 1.25, 48
local registered, queue, nextSend, scheduled = false, {}, 0, false
local listeners, peers, peerCount = {}, {}, 0
-- Per data channel ("net" = hidden WootyNet, "visible" = WootyPortals):
-- the slot and time a peer was last heard there, and a server refusal.
local heard, refusedBy = {}, {}
-- Bumped when a data channel's peer evidence resets (rejoined or refused).
local epochs = {}
local function forget(key)
    heard[key], epochs[key] = nil, (epochs[key] or 0) + 1
end
-- The same packet heard again on another route within DUP_WINDOW seconds.
local recent, recentCount, duplicates, DUP_WINDOW = {}, 0, 0, 8
local senderSeq, senderCount = {}, 0 -- [sender key] = packets accepted, for duplicate()
local addonLockdown = false
local lastResult, receivedByRoute, selfEchoes = {}, {}, {}
-- Session counters only. The keys come from our routes, kinds and fixed
-- rejection reasons; no sender name or packet contents go into the report.
local boardTraffic, rowRejections, boardEchoes = {}, {}, 0
local PEER_TTL = 80 * 60

-- Player names can have a surname on Forever. Use the supplied realm when
-- present. A bare sender in a WoW chat event belongs to the local realm.
-- Only accept complete UTF-8 sequences, excluding controls and format marks.
local function safeText(s, max)
    if type(s) ~= "string" or #s > max or s:find("[%z\1-\31\127]") then return false end
    local i = 1
    while i <= #s do
        local b = s:byte(i)
        if b < 128 then
            i = i + 1
        else
            local length, cp
            if b >= 194 and b <= 223 then length, cp = 2, b - 192
            elseif b >= 224 and b <= 239 then length, cp = 3, b - 224
            elseif b >= 240 and b <= 244 then length, cp = 4, b - 240
            else return false end
            for j = 1, length - 1 do
                local part = s:byte(i + j)
                if not part or part < 128 or part > 191 then return false end
                cp = cp * 64 + part - 128
            end
            if cp < 160 or (length == 3 and cp < 2048) or (length == 4 and cp < 65536)
                or (cp >= 0xD800 and cp <= 0xDFFF) or cp > 0x10FFFF
                or cp == 0x00AD or cp == 0x061C or (cp >= 0x2000 and cp <= 0x206F and cp ~= 0x2019)
                or cp == 0xFEFF or (cp >= 0xFFF9 and cp <= 0xFFFF) or cp >= 0xE0000 then return false end
            i = i + length
        end
    end
    return true
end

local function localRealm()
    local realm
    if GetNormalizedRealmName then realm = GetNormalizedRealmName() end
    if not ns.IsSecret(realm) and type(realm) == "string" and realm ~= "" then return realm end
    if GetRealmName then
        local display = GetRealmName()
        if ns.IsSecret(display) or (display and display ~= "") then return display end
    end
    return realm
end

function T.Identity(name)
    if ns.IsSecret(name) then return nil, "secret name" end
    if type(name) ~= "string" or name == "" then return nil, "name missing" end
    if #name > 128 then return nil, "name too long" end
    if not safeText(name, 128) then return nil, "unsafe name text" end
    local player, realm = name:match("^([^%-]+)%-(.+)$")
    if not player then player = name end
    if not player:match("^[%a\128-\255][%a\128-\255 ']*$") or player:find("  ", 1, true)
        or player:sub(-1) == " " then return nil, "name pattern" end
    if not realm then
        realm = localRealm()
        if not ns.IsSecret(realm) and (realm == nil or realm == "") then
            -- Forever supplies full first name + surname without any realm.
            -- Keep the actual whisper/invite address, including its space.
            return player
        end
    end
    if ns.IsSecret(realm) then return nil, "secret realm" end
    if not safeText(realm, 80) then return nil, "unsafe or overlong realm" end
    if not realm:match("^[%w\128-\255][%w\128-\255 '%-]*$") or realm:sub(-1) == " " then
        return nil, "realm pattern"
    end
    local full = player .. "-" .. realm
    if #full > 128 then return nil, "address too long" end
    return full
end

function T.Key(name)
    local full = T.Identity(name)
    if not full then return nil end
    local player, realm = full:match("^([^%-]+)%-(.+)$")
    local lower = strlower or string.lower
    return lower(realm and (player .. "-" .. realm:gsub(" ", "")) or full)
end

-- For private saved data when a local name has no realm suffix.
function T.UnnamedRealmScope()
    local id = GetRealmID and GetRealmID()
    if not ns.IsSecret(id) and type(id) == "number" then return "#" .. tostring(id) end
    return ""
end

function T.UnitAddress(unit)
    -- On Forever the second UnitFullName result can be a surname. Elsewhere
    -- it is the realm, including a remote party member's realm.
    if WOW_PROJECT_CAMELOT and WOW_PROJECT_ID == WOW_PROJECT_CAMELOT
        or GetBuildInfo and select(4, GetBuildInfo()) == 16001 then
        local name = ns.UnitName(unit)
        -- GetUnitName(unit, true) can supply the realm separately from the
        -- surname. Keep both when the client exposes a qualified address.
        local address = name and GetUnitName and GetUnitName(unit, true)
        if not ns.IsSecret(address) and type(address) == "string" and not name:find("-", 1, true) then
            local first, realm = address:match("^([^%-]+)%-(.+)$")
            if first and (first == name or first == name:match("^%S+")) then
                return name .. "-" .. realm
            end
            -- Some Forever unit APIs return only the first name, while the
            -- display API supplies the surname. Preserve it for matching.
            if (first or address):match("^([^ ]+) ") == name then return address end
        end
        return name
    end
    local first, realm
    if UnitFullName then first, realm = UnitFullName(unit) end
    if ns.IsSecret(first, realm) then return nil end
    if not first and UnitName then first, realm = UnitName(unit) end
    if ns.IsSecret(first, realm) or type(first) ~= "string" or first == "" then return nil end
    if realm and realm ~= "" and not first:find("-", 1, true) then first = first .. "-" .. realm end
    return first
end

function T.UnitIdentity(unit)
    return T.Identity(T.UnitAddress(unit))
end

-- A field codec maps a named Lua value to one wire string and back.
local function textField(check)
    local function convert(v)
        if type(v) == "string" and check(v) then return v end
    end
    return { read = convert, write = convert }
end
local function choice(words)
    local set = {}
    for word in words:gmatch("%S+") do set[word] = true end
    return textField(function(v) return set[v] end)
end
local function integer(min, max)
    return {
        read = function(s)
            if not s:match("^%d+$") or #s > 13 or (#s > 1 and s:sub(1, 1) == "0") then return nil end
            local n = tonumber(s)
            if n >= min and n <= max then return n end
        end,
        write = function(n)
            if type(n) == "number" and n >= min and n <= max and n == math.floor(n) then return ("%.0f"):format(n) end
        end,
    }
end
local flag = {
    read = function(s) if s == "0" then return false elseif s == "1" then return true end end,
    write = function(v) if v == false then return "0" elseif v == true then return "1" end end,
}
local city = textField(function(v) return ns.CityByKey[v] end)
local place = textField(function(v) return v == "" or ns.CityByKey[v] end) -- "": not in one, or closed
local destinations = {
    read = function(s)
        local result, seen = {}, {}
        if s == "" then return result end
        for v in (s .. ","):gmatch("(.-),") do
            if not ns.CityByKey[v] or seen[v] then return nil end
            result[#result + 1], seen[v] = v, true
        end
        return result
    end,
    write = function(list)
        if type(list) ~= "table" then return nil end
        local count, seen = 0, {}
        for i, v in pairs(list) do
            if type(i) ~= "number" or i < 1 or i > #ns.CITIES or i ~= math.floor(i)
                or not ns.CityByKey[v] or seen[v] then return nil end
            seen[v], count = true, count + 1
        end
        for i = 1, count do if not list[i] then return nil end end
        return table.concat(list, ",", 1, count)
    end,
}
local money, count = integer(0, 9999999999999), integer(0, 999999999)
local types = {
    id = textField(function(v) return #v <= 24 and v:match("^[%w_%-]+$") end),
    mode = choice("local remote"), destination = city, destinations = destinations, place = place,
    town = textField(function(v)
        return safeText(v, 64) and (v == "" or v:match("^[%a\128-\255][%a\128-\255 '%-]*$"))
    end),
    resting = flag, busy = flag, scroll = flag, remote = flag, queue = integer(0, 99),
    version = textField(function(v) return #v <= 16 and v:match("^%d+%.%d+%.%d+$") end),
    level = integer(1, 100), week = textField(function(v)
        local year, week = v:match("^(%d%d%d%d)%-(%d%d)$")
        return year and tonumber(year) >= 2000 and tonumber(week) <= 53
    end),
    weekCopper = money, lifeCopper = money, weekTips = count, lifeTips = count, buyers = count,
    -- A relayed row's mage, and when the relayer heard that mage's own row (server time).
    subject = textField(function(v) return T.Identity(v) ~= nil end), seen = integer(1101168000, 4102444800),
}
local private = { WHISPER = true }
local presence = { WHISPER = true, GUILD = true, CHANNEL = true }
local board = { WHISPER = true, GUILD = true, PARTY = true, RAID = true, CHANNEL = true }

-- Format 1|kind|field... . No sender or customer name in any schema. Only V and Z
-- (2.2.0) name someone else: a mage whose shared row or withdrawal is passed on.
-- Priority 1 is serviced first. Same-priority packets retain admission order.
local schemas = {}
local function schema(kind, routes, priority, fields, states)
    local s = { routes = routes, priority = priority, order = {}, codecs = {} }
    for key in fields:gmatch("%S+") do
        s.order[#s.order + 1] = key
        s.codecs[key] = types[key] or choice(states)
    end
    schemas[kind] = s
end
local directory = { GUILD = true, CHANNEL = true }
local offerFields = "busy destinations town resting scroll queue remote version"
schema("Q", presence, 3, "") -- 2.0.0/2.0.1 finder query
schema("S", presence, 3, offerFields) -- understood by the legacy finder
schema("N", directory, 3, "") -- request current On call offers
schema("O", presence, 3, offerFields)
schema("F", directory, 2, "") -- end this sender's offer
schema("C", private, 1, "id destination mode resting town")
schema("A", private, 1, "id state", "accepted")
schema("D", private, 1, "id reason", "declined busy closed expired cooldown unavailable")
schema("X", private, 1, "id reason", "cancelled expired")
schema("P", private, 1, "id state", "invited travelling arrived portal done failed")
schema("U", private, 1, "id resting") -- current remote customer's private update
schema("H", { PARTY = true }, 2, "state", "query reply")
schema("R", board, 3, "level week weekCopper weekTips lifeCopper lifeTips buyers version")
schema("B", board, 3, "") -- board row request
schema("W", board, 2, "") -- withdraw the sender's row
-- 2.2.0: another mage's row or withdrawal, passed on to someone who asked (B).
-- Older clients have no schema for these kinds and drop them unread.
schema("V", private, 3, "subject seen level week weekCopper weekTips lifeCopper lifeTips buyers version")
schema("Z", private, 2, "subject seen")
-- 2.7.0: the portal city this mage's open shop is in, or "" once it isn't
-- ("Count me", Cities.lua). It waits behind everything else. quiet: hearing one
-- only reaches its handler. It doesn't make the sender a known peer, who would
-- be sent leaderboard rows and remembered. Customers hear them since 2.12.0, for the
-- open shops in Find a mage; Cities.lua says how a mage who may be listed is marked.
schema("L", directory, 4, "place version")
schemas.L.quiet = true

local function encode(kind, data)
    local s = schemas[kind]
    if not s or type(data) ~= "table" then return nil end
    for k in pairs(data) do if not s.codecs[k] then return nil end end
    local parts = { "1", kind }
    for _, k in ipairs(s.order) do
        if ns.IsSecret(data[k]) then return nil end
        local v = s.codecs[k].write(data[k])
        if not v then return nil end
        parts[#parts + 1] = v
    end
    local wire = table.concat(parts, "|")
    if #wire <= 255 then return wire end
end

local function decode(wire, kind)
    local data, start = {}, 4
    for _, k in ipairs(schemas[kind].order) do
        if start > #wire or wire:sub(start, start) ~= "|" then return nil end
        local stop = wire:find("|", start + 1, true) or (#wire + 1)
        local v = schemas[kind].codecs[k].read(wire:sub(start + 1, stop - 1))
        if v == nil then return nil end
        data[k], start = v, stop
    end
    if start == #wire + 1 then return data end
end

function T.On(kind, fn)
    assert(schemas[kind] and type(fn) == "function", "Unknown WOOTY kind or handler")
    listeners[kind] = listeners[kind] or {}
    table.insert(listeners[kind], fn)
end

local function api(name)
    return (C_ChatInfo and C_ChatInfo[name]) or _G[name]
end

function T.Available()
    if (IsTrialAccount and IsTrialAccount()) or (IsVeteranTrialAccount and IsVeteranTrialAccount())
        or (IsRestrictedAccount and IsRestrictedAccount()) then return false, "account" end
    if not registered or not api("SendAddonMessage") then return false, "unsupported" end
    if addonLockdown then return false, "addon-lockdown" end
    return true
end

local function chatLocked()
    return ns.ChatLocked() or (InChatMessagingLockdown and InChatMessagingLockdown())
end

local function locked()
    if chatLocked() then return "lockdown" end
    if IsInInstance and IsInInstance() then return "instance" end
end

-- A queued update may wait out a restriction. A new booking needs to send now.
function T.CanSendNow()
    return T.Available() and not locked()
end

-- The Wooty data channels add-on messages can use now, WootyNet first. Old
-- clients only listen on WootyPortals, so a player in both sends to both.
local function dataChannels()
    local list = {}
    local interface = GetBuildInfo and select(4, GetBuildInfo())
    if interface and interface >= 11500 and interface < 11600 then return list end
    local ok, net = pcall(ns.Net.Id)
    net = ok and net or nil
    if net and not refusedBy.net then list[#list + 1] = { key = "net", id = net, ours = ns.Net.IsOurs } end
    if ns.Channel.On() and not refusedBy.visible then
        local fine, id = pcall(ns.Channel.Id)
        if fine and id and id ~= net then list[#list + 1] = { key = "visible", id = id, ours = ns.Channel.IsOurs } end
    end
    return list
end

local function channelId()
    local first = dataChannels()[1]
    return first and first.id
end

-- Either data channel is switched on (joined or not).
function T.ChannelOn()
    return ns.Net.On() or ns.Channel.On()
end

local function channelLabel(c)
    return c.key == "net" and "NET" or "CHANNEL"
end

-- Inspect the routes the finder can actually use, without joining a channel.
function T.OfferRoutes()
    local available, reason = T.Available()
    if not available then return false, false, reason end
    local gate = locked()
    if gate then return false, false, "restricted", gate end
    local guild = IsInGuild and IsInGuild()
    local channel = channelId() ~= nil
    if guild or channel then return channel, guild end
    if refusedBy.visible and ns.Channel.On() and ns.Channel.Id() then
        return false, false, "channel-unavailable", "channel-refused"
    end
    return false, false, T.ChannelOn() and "channel-unavailable" or "channel-off"
end

local function recentlyHeard(c)
    local h = heard[c.key]
    return h ~= nil and h.id == c.id and GetTime() - h.at < PEER_TTL
end

-- A peer was heard recently on a data channel we're still in.
function T.ChannelConfirmed()
    if chatLocked() then return false end
    for _, c in ipairs(dataChannels()) do
        if recentlyHeard(c) then return true end
    end
    return false
end

-- In WootyNet now. Rows go there without waiting for a peer: it exists
-- only to carry them, unlike the visible channel.
function T.NetReady()
    if chatLocked() then return false end
    local first = dataChannels()[1]
    return first ~= nil and first.key == "net"
end

-- Local diagnostics only. Distinguish an absent API from a false response.
local function inspect(fn)
    if not fn then return "missing" end
    local ok, value = pcall(fn)
    if not ok then return "error" end
    if ns.IsSecret(value) then return "private" end
    return tostring(value)
end

function T.DebugCalls()
    local chat = C_ChatInfo or {}
    local channel, guild, reason, gate = T.OfferRoutes()
    local lines = {
        "IsTrialAccount=" .. inspect(IsTrialAccount) .. " IsVeteranTrialAccount=" .. inspect(IsVeteranTrialAccount)
            .. " IsRestrictedAccount=" .. inspect(IsRestrictedAccount),
        "C_ChatInfo.InChatMessagingLockdown=" .. inspect(chat.InChatMessagingLockdown)
            .. " global.InChatMessagingLockdown=" .. inspect(InChatMessagingLockdown) .. " IsInInstance=" .. inspect(IsInInstance),
        "C_ChatInfo.AreOutgoingAddonChatMessagesRestricted=" .. inspect(chat.AreOutgoingAddonChatMessagesRestricted)
            .. " global.AreOutgoingAddonChatMessagesRestricted=" .. inspect(AreOutgoingAddonChatMessagesRestricted),
        "WOOTY prefix registered=" .. tostring(registered) .. " SendAddonMessage=" .. type(api("SendAddonMessage"))
            .. " guild member=" .. inspect(IsInGuild),
        "WootyPortals enabled=" .. inspect(ns.Channel.On) .. " channel ID=" .. (chatLocked() and "locked" or inspect(ns.Channel.Id))
            .. " refused=" .. tostring(refusedBy.visible == true) .. " peer confirmed=" .. inspect(T.ChannelConfirmed),
        (chatLocked() and "WootyNet locked" or ns.Net.Debug()) .. " refused=" .. tostring(refusedBy.net == true)
            .. " duplicates dropped=" .. duplicates,
        "Offer routes: channel=" .. tostring(channel == true) .. " guild=" .. tostring(guild == true)
            .. " result=" .. (gate or reason or "available"),
    }
    for _, route in ipairs({"NET", "CHANNEL", "WHISPER", "GUILD", "PARTY", "RAID"}) do
        lines[#lines + 1] = ("%s last send=%s · peer packets received=%d · self echoes=%d"):format(
            route, lastResult[route] or "none", receivedByRoute[route] or 0, selfEchoes[route] or 0)
    end
    return lines
end

local function blocked(peer)
    return not ns.db or ns.Shop.IsBlocked(peer)
end

function T.Known(name)
    local key = T.Key(name)
    local peer = key and peers[key]
    return peer ~= nil and GetTime() - peer.last < PEER_TTL and not blocked(name)
end

-- Known, and not found only through WootyNet while WootyNet isn't usable
-- (turned off or left by hand): background sharing stops reaching people
-- it alone found. A whisper exchange that began there doesn't count as
-- another route; a shared channel, guild or group does.
function T.Reachable(name)
    if not T.Known(name) then return false end
    local via = peers[T.Key(name)].via or {}
    if not via.NET or T.ChannelLabels().NET then return true end
    for path in pairs(via) do
        if path ~= "NET" and path ~= "WHISPER" then return true end
    end
    return false
end

-- The data channels ("NET", "CHANNEL") usable right now.
function T.ChannelLabels()
    local labels = {}
    if chatLocked() then return labels end
    for _, c in ipairs(dataChannels()) do labels[channelLabel(c)] = true end
    return labels
end

-- Most recently heard first, with stable ties. Each entry is a whisperable
-- full name, irrespective of the distribution on which we heard that peer.
function T.RecentPeers(limit)
    local fresh = {}
    for _, peer in pairs(peers) do
        if GetTime() - peer.last < PEER_TTL and not blocked(peer.name) then
            fresh[#fresh + 1] = peer
        end
    end
    table.sort(fresh, function(a, b)
        if a.last == b.last then return a.name < b.name end
        return a.last > b.last
    end)
    local names = {}
    for i = 1, math.min(limit or #fresh, #fresh) do names[i] = fresh[i].name end
    return names
end

local function countBoardPacket(kind, route, direction)
    if kind ~= "B" and kind ~= "R" then return end
    local counts = boardTraffic[route]
    if not counts then counts = {}; boardTraffic[route] = counts end
    local key = kind .. direction
    counts[key] = (counts[key] or 0) + 1
end

function T.RejectBoardRow(reason)
    rowRejections[reason] = (rowRejections[reason] or 0) + 1
end

function T.DebugBoard()
    local _, reason = T.Available()
    local function state(key, on, slot, refusal)
        if chatLocked() then return "locked" end
        if refusedBy[key] then return "refused" end
        if not on() then return "off" end
        local ok, id = pcall(slot)
        id = ok and id or nil
        if not id then return refusal and refusal() or "unavailable" end
        return recentlyHeard({ key = key, id = id }) and "confirmed" or "joined"
    end
    local channel = state("visible", ns.Channel.On, ns.Channel.Id)
    local net = state("net", ns.Net.On, ns.Net.Id, ns.Net.State)
    local fields = { ("prefix=%s send=%s net=%s channel=%s peers=%d B,R sent/peer"):format(
        tostring(registered), reason or locked() or "ready", net, channel, #T.RecentPeers()) }
    for _, route in ipairs({"NET", "CHANNEL", "PARTY", "RAID", "GUILD", "WHISPER"}) do
        local counts = boardTraffic[route] or {}
        fields[#fields + 1] = ("%s B%d/%d R%d/%d"):format(route, counts.Bsent or 0,
            counts.Breceived or 0, counts.Rsent or 0, counts.Rreceived or 0)
    end
    local rejected, reasons = 0, {}
    for why, count in pairs(rowRejections) do
        rejected = rejected + count
        reasons[#reasons + 1] = why .. "=" .. count
    end
    table.sort(reasons)
    fields[#fields + 1] = ("selfEcho=%d dup=%d rejected=%d"):format(boardEchoes, duplicates, rejected)
    if rejected > 0 then fields[#fields + 1] = table.concat(reasons, ",") end
    return table.concat(fields, " ")
end

local function routeAllowed(route)
    if route == "GUILD" then return IsInGuild and IsInGuild() end
    if route == "PARTY" then return IsInGroup and IsInGroup() end
    if route == "RAID" then return IsInRaid and IsInRaid() end
    return true
end

-- Heard recently on a data channel we're still in, which carries requests
-- and rows to them: a whisper too would only repeat it, or reach someone
-- who has logged off. Withdrawals don't use this: they whisper everyone
-- who may hold the row, since a peer can leave a channel and stay online.
-- Only evidence from the channel's current join counts, and only for 35
-- minutes: a peer in it asks or publishes there every 30. accepted: the
-- labels ("NET", "CHANNEL") that took a copy, when only those count.
local ON_CHANNEL = 35 * 60
function T.OnDataChannel(name, accepted)
    if not T.Known(name) or chatLocked() then return false end
    local on = peers[T.Key(name)].on or {}
    for _, c in ipairs(dataChannels()) do
        local h = on[c.key]
        -- Rows go on WootyPortals only once a peer has been heard there.
        if h and h.id == c.id and h.epoch == (epochs[c.key] or 0) and GetTime() - h.at < ON_CHANNEL
            and (c.key == "net" or recentlyHeard(c)) and (not accepted or accepted[channelLabel(c)]) then
            return true
        end
    end
    return false
end

-- The game answers a whisper to someone who has logged off with "No player
-- named '%s' is currently playing." Hide that line for Wooty's own add-on
-- whispers of the last few seconds, but never for a name the player (or
-- Wooty's chat on their behalf) whispered in that time too.
local NOT_FOUND_WINDOW, addonWhispers, chatWhispers = 10, {}, {}
local function stamp(list, name)
    local key, now = T.Key(name), GetTime()
    if not key then return end
    for k, at in pairs(list) do
        if now - at >= NOT_FOUND_WINDOW then list[k] = nil end
    end
    list[key] = now
end

local function within(list, key)
    return list[key] ~= nil and GetTime() - list[key] < NOT_FOUND_WINDOW
end

local function notFoundPattern()
    local format = ERR_CHAT_PLAYER_NOT_FOUND_S
    if ns.IsSecret(format) or type(format) ~= "string" or not format:find("%s", 1, true) then
        format = "No player named '%s' is currently playing."
    end
    local escaped = format:gsub("[%^%$%(%)%.%[%]%*%+%-%?%%]", "%%%0")
    return "^" .. escaped:gsub("%%%%s", "(.+)", 1) .. "$"
end

function T.HideNotFound(_, _, message)
    if ns.IsSecret(message) or type(message) ~= "string" then return false end
    local who = message:match(notFoundPattern())
    local key = who and T.Key(who)
    return key ~= nil and within(addonWhispers, key) and not within(chatWhispers, key)
end

local function chatSent(_, chatType, _, target)
    if not ns.IsSecret(chatType, target) and chatType == "WHISPER" then stamp(chatWhispers, target) end
end

-- A quiet kind has its own limits, so it can't use up the room rides need: 120
-- packets, and 10 from one sender, in ten seconds, all forgotten after them. A copy
-- on another route is the same news.
local quiet
local function admitQuiet(key, wire)
    local now = GetTime()
    if not quiet or now >= quiet.till then -- timers can be late, after a loading screen
        local window = { count = 0, from = {}, till = now + 10 }
        quiet = window
        C_Timer.After(10, function() if quiet == window then quiet = nil end end)
    end
    local from = quiet.from[key] or { count = 0 }
    if from.wire == wire or from.count >= 10 or quiet.count >= 120 then return false end
    from.wire, from.count, quiet.count = wire, from.count + 1, quiet.count + 1
    quiet.from[key] = from
    return true
end

local rateStart, received = 0, 0
local function remember(key, name)
    local now = GetTime()
    if now - rateStart >= 10 then rateStart, received = now, 0 end
    if received >= 120 then return false end
    local peer = peers[key]
    if not peer then
        if peerCount == 500 then
            local oldest
            for k, p in pairs(peers) do
                if not oldest or p.last < peers[oldest].last then oldest = k end
            end
            peers[oldest] = nil
        else
            peerCount = peerCount + 1
        end
        peer = { start = now, count = 0, name = name }
        peers[key] = peer
    end
    if now - peer.start >= 10 then peer.start, peer.count = now, 0 end
    if peer.count >= 10 then return false end
    received, peer.count, peer.last = received + 1, peer.count + 1, now
    return true
end

-- Keep a faulty subscriber or send predicate from stopping other modules.
local function invoke(fn, ...)
    local ok, value = pcall(fn, ...)
    if not ok and geterrorhandler then geterrorhandler()(value) end
    return ok, value
end

local function rejectPacket(kind, why)
    if kind == "R" then T.RejectBoardRow(why) end
end

-- One sender's identical packet on a second route (WootyNet, WootyPortals,
-- guild, group, whisper) is the same news: handlers see it once. Only while
-- nothing else from that sender came in between, so a row sent again after
-- a withdrawal still counts.
local function duplicate(key, wire, path)
    local now, id, seq = GetTime(), key .. "\n" .. wire, senderSeq[key] or 0
    local seen = recent[id]
    if seen and seen.seq == seq and seen.path ~= path and now - seen.at < DUP_WINDOW then return true end
    if not seen then
        if recentCount >= 512 then
            recentCount = 0
            for k, v in pairs(recent) do
                if now - v.at >= DUP_WINDOW then recent[k] = nil else recentCount = recentCount + 1 end
            end
            if recentCount >= 512 then recent, recentCount, senderSeq, senderCount = {}, 0, {}, 0 end
        end
        recentCount = recentCount + 1
    end
    if not senderSeq[key] then
        senderCount = senderCount + 1
        if senderCount > 2048 then recent, recentCount, senderSeq, senderCount = {}, 1, {}, 1 end
    end
    seq = (senderSeq[key] or 0) + 1
    senderSeq[key] = seq
    recent[id] = { at = now, path = path, seq = seq }
    return false
end

local function receive(prefix, wire, route, raw, _, _, localID, channelName)
    if ns.IsSecret(prefix, wire, route, raw) or prefix ~= PREFIX or not registered or chatLocked()
        or type(wire) ~= "string" or wire:sub(1, 2) ~= "1|" then return end
    local kind = wire:sub(3, 3)
    if #wire > 255 then return rejectPacket(kind, "schema") end
    local s = schemas[kind]
    if not s or not s.routes[route] or not routeAllowed(route) then return rejectPacket(kind, "route") end
    local sender, self = T.Identity(raw), T.UnitIdentity("player")
    if not sender or not self then return rejectPacket(kind, "identity") end
    local key = T.Key(sender)
    if key == T.Key(self) then
        selfEchoes[route] = (selfEchoes[route] or 0) + 1
        if kind == "R" or kind == "B" then boardEchoes = boardEchoes + 1 end
        return
    end
    if blocked(sender) then return rejectPacket(kind, "blocked") end
    local channel, path = nil, route
    if route == "CHANNEL" then
        if ns.IsSecret(localID, channelName) then return rejectPacket(kind, "channel") end
        -- Either metadata field can be absent on older clients. Any supplied
        -- identifier must agree, and at least one must identify a data channel.
        local indexed = localID ~= nil and localID ~= 0
        local named = channelName ~= nil and channelName ~= ""
        if not indexed and not named then return rejectPacket(kind, "channel") end
        for _, c in ipairs(dataChannels()) do
            if (not indexed or localID == c.id) and (not named or c.ours(nil, channelName)) then
                channel = c
                break
            end
        end
        if not channel then return rejectPacket(kind, "channel") end
        path = channelLabel(channel)
    elseif kind == "H" then
        local inParty = false
        for i = 1, 4 do
            if key == T.Key(T.UnitIdentity("party" .. i)) then inParty = true; break end
        end
        if not inParty then return end
    end
    local data = decode(wire, kind)
    if not data then return rejectPacket(kind, "schema") end
    if s.quiet then
        if ns.customerMode == nil or not admitQuiet(key, wire) then return end
        receivedByRoute[path] = (receivedByRoute[path] or 0) + 1
        for _, fn in ipairs(listeners[kind] or {}) do invoke(fn, data, sender, route, raw, path) end
        return
    end
    local function heardOn(peer)
        if channel and peer then
            peer.on = peer.on or {}
            peer.on[channel.key] = { id = channel.id, at = GetTime(), epoch = epochs[channel.key] or 0 }
        end
    end
    if duplicate(key, wire, path) then
        if channel then heard[channel.key] = { id = channel.id, at = GetTime() } end
        heardOn(peers[key])
        -- The copy still shows this route reaches them (T.Reachable).
        if peers[key] then
            peers[key].via = peers[key].via or {}
            peers[key].via[path] = true
        end
        duplicates = duplicates + 1
        return
    end
    if not remember(key, sender) then return rejectPacket(kind, "rate") end
    local peer = peers[key]
    peer.via = peer.via or {}
    peer.via[path] = true
    heardOn(peer)
    countBoardPacket(kind, path, "received")
    receivedByRoute[path] = (receivedByRoute[path] or 0) + 1
    if channel then heard[channel.key] = { id = channel.id, at = GetTime() } end
    -- path: the route it came by, with "NET" for WootyNet and "CHANNEL" for WootyPortals.
    for _, fn in ipairs(listeners[kind] or {}) do invoke(fn, data, sender, route, raw, path) end
end

local function finish(job, ok, reason)
    job.handle.state = ok and "sent" or "dropped"
    job.handle.reason = reason
    if job.sync then invoke(job.done, ok, reason)
    elseif job.done then C_Timer.After(0, function() job.done(ok, reason) end) end
end

function T.Cancel(handle)
    for i, job in ipairs(queue) do
        if job.handle == handle then
            table.remove(queue, i)
            finish(job, next(job.handle.channels) ~= nil, "cancelled")
            return true
        end
    end
    return false
end

local pump
-- One wake-up at a time; a job that can go sooner brings it forward.
local scheduledAt, wake
local function schedule(delay)
    if #queue == 0 then return end
    local at = GetTime() + delay
    if scheduled and scheduledAt <= at then return end
    local token = {}
    scheduled, scheduledAt, wake = true, at, token
    C_Timer.After(delay, function()
        if wake ~= token then return end
        scheduled = false
        pump()
    end)
end

local function targetFor(job)
    if job.route == "WHISPER" then
        if blocked(job.target) or T.Key(job.target) == T.Key(T.UnitIdentity("player")) then return false end
        return true, job.target
    end
    if job.route == "CHANNEL" then
        -- Rows wait for a heard peer on the visible channel, not on WootyNet.
        -- Each channel gets one copy: skip those already done for this job.
        local list = {}
        for _, c in ipairs(dataChannels()) do
            if not job.copied[c.key] and not (job.skipFn and job.skipFn(channelLabel(c)))
                and (job.kind ~= "R" or c.key == "net" or recentlyHeard(c)) then list[#list + 1] = c end
        end
        return #list > 0, list
    end
    return routeAllowed(job.route)
end

-- One SendAddonMessage. c is the data channel for the CHANNEL route.
local function sendOnce(job, target, c)
    local label = c and channelLabel(c) or job.route
    if job.route == "WHISPER" then stamp(addonWhispers, target) end
    local send = api("SendAddonMessage")
    local ok, result = ns.Guarded(send, PREFIX, job.wire, job.route, target)
    nextSend = math.max(nextSend, GetTime() + INTERVAL) -- even a refused attempt costs a slot
    if ns.IsSecret(result) then
        lastResult[label] = "private"
        return false, "refused"
    end
    if not ok and (type(result) ~= "number" or result == 0) then
        lastResult[label] = "error/refused"
        return false, "refused"
    end
    lastResult[label] = tostring(result)
    -- Legacy clients return nothing or a boolean. Modern clients return an
    -- Enum.SendAddonMessageResult, whose Success value is zero.
    if result == nil or result == true or result == 0 then
        countBoardPacket(job.kind, label, "sent")
        return true
    end
    if result == 11 then
        addonLockdown = true
        return false, "addon-lockdown"
    end
    if result == 3 or result == 8 then
        job.handle.throttled = true
        job.backoff = math.min(8, (job.backoff or INTERVAL / 2) * 2)
        -- A channel copy's throttle is that job's own wait (job.wait), not everyone's.
        -- Nor is a quiet kind's: nothing else waits for it.
        local waits = schemas[job.kind].quiet
        nextSend = GetTime() + ((c or waits) and INTERVAL or job.backoff)
        if waits and not c then job.readyAt = GetTime() + math.max(4, job.backoff) end
        return false, "retry"
    end
    if result == 12 and job.route == "WHISPER" then return false, "offline" end
    if c then
        forget(c.key)
        if result == 4 or result == 7 then refusedBy[c.key] = true end
    end
    return false, "refused"
end

local attemptOnce
-- A copy already accepted on one data channel makes the job a send, even if
-- the rest can no longer go.
local function attempt(job)
    local ok, why = attemptOnce(job)
    if not ok and why ~= "retry" and why ~= "more" and job.handle.channels and next(job.handle.channels) then return true end
    return ok, why
end

attemptOnce = function(job)
    local ready, target = targetFor(job)
    if not ready then return false, "route" end
    if job.valid then
        local ok, valid = invoke(job.valid)
        if not ok or not valid then return false, "stale" end
    end
    if job.route ~= "CHANNEL" then return sendOnce(job, target) end
    -- One data channel per send slot. A throttled copy waits and retries
    -- alone; a refused one is skipped. handle.channels lists the channels
    -- ("NET", "CHANNEL") that accepted a copy; one accepted copy is a send.
    -- Each channel keeps its own throttle wait, so one throttled channel
    -- never holds back a copy the other could send now.
    local stamp, c, soonest = GetTime(), nil, nil
    for _, candidate in ipairs(target) do
        local wait = job.wait[candidate.key] or 0
        if wait <= stamp then c = candidate; break end
        soonest = math.min(soonest or wait, wait)
    end
    if not c then
        job.readyAt = soonest
        return false, "retry"
    end
    job.readyAt = nil
    local ok, reason = sendOnce(job, tostring(c.id), c)
    if reason == "addon-lockdown" then return false, reason end
    if reason == "retry" then
        job.wait[c.key] = GetTime() + math.max(4, job.backoff) -- long enough for other jobs to go
        if #target > 1 then
            nextSend = GetTime() + INTERVAL -- the other channel's turn
            return false, "more"
        end
        return false, "retry"
    end
    job.copied[c.key] = true
    if ok then
        job.handle.channels[channelLabel(c)] = true
        if job.copied_cb then invoke(job.copied_cb, channelLabel(c)) end
    end
    job.why = job.why or reason
    if #target > 1 then return false, "more" end
    if next(job.handle.channels) then return true end
    return false, job.why
end

pump = function()
    local now = GetTime()
    local available, reason = T.Available()
    for i = #queue, 1, -1 do
        if not available or now >= queue[i].expires then
            local job = table.remove(queue, i)
            -- A copy already went out on another data channel: a send, but partial.
            if next(job.handle.channels) then finish(job, true, "partial") else finish(job, false, reason or "expired") end
        end
    end
    if #queue == 0 then return end
    if locked() then schedule(INTERVAL); return end
    if now < nextSend then schedule(nextSend - now); return end
    while #queue > 0 do
        -- Highest priority among jobs that can go now; a job whose data
        -- channels are all waiting out a throttle doesn't hold up the rest.
        local best, soonest = nil, nil
        for i = 1, #queue do
            local ready = queue[i].readyAt or 0
            if ready <= now then
                if not best or queue[i].priority < queue[best].priority then best = i end
            else
                soonest = math.min(soonest or ready, ready)
            end
        end
        if not best then
            schedule(math.max(0, math.max(nextSend, soonest) - now))
            return
        end
        local job = table.remove(queue, best)
        local ok, why = attempt(job)
        if why == "retry" or why == "more" then table.insert(queue, best, job)
        else finish(job, ok, why) end
        if nextSend > now then break end
    end
    schedule(math.max(0, nextSend - now))
end

-- All sends are asynchronous. Return a handle or nil, reason for admission
-- failure. ttl is seconds (default 30, maximum 120). A pure valid() predicate
-- checks the owning feature's current consent, roster, pending ID etc. before
-- each real attempt. done(ok, reason) runs after completion, including eviction.
-- opts.sync: it runs at once instead, so a /reload can't come in between. It mustn't call back in here.
function T.Send(kind, fields, route, target, opts)
    if ns.IsSecret(kind, fields, route, target) then return nil, "schema" end
    local s = schemas[kind]
    if not s or not s.routes[route] then return nil, "route" end
    local wire = encode(kind, fields)
    if not wire then return nil, "schema" end
    local available, reason = T.Available()
    if not available then return nil, reason end
    if route == "WHISPER" then
        target = T.Identity(target)
        if not target or blocked(target) or T.Key(target) == T.Key(T.UnitIdentity("player")) then return nil, "target" end
    elseif target ~= nil or not routeAllowed(route) then return nil, "route" end
    -- Never call channel APIs under chat lockdown. Resolve the actual channel
    -- slot at dispatch, even when the request was admitted before lockdown.
    if route == "CHANNEL" and (not T.ChannelOn() or (not locked() and not channelId())) then return nil, "route" end
    opts = opts or {}
    if type(opts) ~= "table" then return nil, "options" end
    local ttl = opts.ttl or 30
    if type(ttl) ~= "number" or not (ttl > 0 and ttl <= 120)
        or (opts.valid ~= nil and type(opts.valid) ~= "function")
        or (opts.done ~= nil and type(opts.done) ~= "function")
        or (opts.skip ~= nil and type(opts.skip) ~= "table" and type(opts.skip) ~= "function")
        or (opts.copied ~= nil and type(opts.copied) ~= "function") then return nil, "options" end
    if #queue == MAX_QUEUE then
        local worst = #queue
        for i = #queue - 1, 1, -1 do
            if queue[i].priority > queue[worst].priority then worst = i end
        end
        if queue[worst].priority <= s.priority then return nil, "full" end
        local evicted = table.remove(queue, worst)
        if next(evicted.handle.channels) then finish(evicted, true, "partial") else finish(evicted, false, "evicted") end
    end
    local handle = { state = "queued", channels = {} }
    -- opts.skip: data channels ("NET", "CHANNEL") that already carry this
    -- packet, or a function(label) asked as each copy is about to go.
    local copied, skipFn = {}, type(opts.skip) == "function" and opts.skip or nil
    if not skipFn then
        for label in pairs(opts.skip or {}) do copied[label == "NET" and "net" or "visible"] = true end
    end
    queue[#queue + 1] = { kind = kind, wire = wire, route = route, target = target, priority = s.priority, copied = copied, skipFn = skipFn, wait = {}, copied_cb = opts.copied,
        expires = GetTime() + ttl, valid = opts.valid, done = opts.done, sync = opts.sync and opts.done ~= nil, handle = handle }
    schedule(math.max(0, nextSend - GetTime()))
    return handle
end

-- fn(label, kind): a data channel ("NET" or "CHANNEL") was refused or left,
-- possibly after its sends reported success. Owners can resend elsewhere.
local lostListeners = {}
function T.OnChannelLost(fn) lostListeners[#lostListeners + 1] = fn end

local refusals = { YOU_LEFT = true, BANNED = true, WRONG_PASSWORD = true, INVALID_NAME = true,
    NOT_ALLOWED_IN_CHANNEL = true, TRIAL_RESTRICTED = true }
local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:RegisterEvent("CHAT_MSG_CHANNEL_NOTICE")
frame:RegisterEvent("CHAT_MSG_CHANNEL_NOTICE_USER")
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "CHAT_MSG_ADDON" then receive(...); return end
    if event == "PLAYER_LOGIN" then
        -- Newer Classic clients keep this in ChatFrameUtil and may drop the old global.
        local addFilter = ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter or ChatFrame_AddMessageEventFilter
        if type(addFilter) == "function" then pcall(addFilter, "CHAT_MSG_SYSTEM", T.HideNotFound) end
        if hooksecurefunc then
            if C_ChatInfo and type(C_ChatInfo.SendChatMessage) == "function" then
                pcall(hooksecurefunc, C_ChatInfo, "SendChatMessage", chatSent)
            end
            if type(SendChatMessage) == "function" then pcall(hooksecurefunc, "SendChatMessage", chatSent) end
        end
        local register = api("RegisterAddonMessagePrefix")
        if register then
            local ok, result = pcall(register, PREFIX)
            registered = ok and not ns.IsSecret(result) and (result == true or result == 0 or result == 1)
            local check = api("IsAddonMessagePrefixRegistered")
            if not registered and check then
                local checked, yes = pcall(check, PREFIX)
                registered = checked and yes == true
            end
        end
        return
    end
    local kind, _, _, name, _, _, _, _, base = ...
    if ns.IsSecret(kind, name, base) then return end
    local key = ns.Net.IsOurs(base, name) and "net" or ns.Channel.IsOurs(base, name) and "visible"
    if key and (refusals[kind] or kind == "YOU_JOINED" or kind == "YOU_CHANGED") then
        refusedBy[key] = refusals[kind] == true or nil
        forget(key)
        if refusals[kind] then
            for _, fn in ipairs(lostListeners) do invoke(fn, key == "net" and "NET" or "CHANNEL", kind) end
        end
    end
end)
