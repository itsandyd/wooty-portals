-- Cities.lua: the Cities tab's numbers (2.6.0). How many people asked for a
-- portal in each city in the last hour, counted from this player's own chat,
-- and how many On call mages are there. It only counts, with the shop open or
-- closed: it never invites, whispers, adds a row, saves or sends anything.
local _, ns = ...
local Cities = {}
ns.Cities = Cities

local HOUR, MAX_ASKERS = 3600, 500
local TICK = 5

-- [player key] = { name, at = last asked, place, placeAt }, for an hour and in
-- memory only. place: the city or place name, on the list or not (learning a
-- portal can add it later), or false for somewhere without one.
local askers = {}
local listened = {} -- { start, stop } times spent in Trade with chat readable, oldest first
local lastTick -- the last check, if it was listening then
local loading = false -- a loading screen is up

local function locked()
    return ns.ChatLocked() or (InChatMessagingLockdown and InChatMessagingLockdown()) or false
end

-- The city on the list a town name belongs to, or nil. Offers and
-- MageCalls.PickupTown name Theramore by its settlement.
local function listedCity(town)
    if not town then return nil end
    for _, city in ipairs(ns.myPortals or {}) do
        if town == city.key or town == ns.MageCalls.SettlementNames[city.key] then return city.key end
    end
end

-- Where someone heard nearby is: your town, false out in the world, or nil when
-- the game doesn't say. General covers the zone, so a small town isn't enough.
local function here(src)
    local town = ns.MageCalls.PickupTown(src ~= "GENERAL")
    if town ~= "" then return town end
    -- no name it knows (another language, or none given): towns with a portal
    -- can still be told by where you stand, as when a ride arrives there
    for _, city in ipairs(ns.CITIES) do
        if city.maybe and (src ~= "GENERAL" or not ns.MageCalls.SettlementNames[city.key])
            and ns.MageCalls.AtDestination(city.key, town) then return city.key end
    end
    -- without a map, an unknown zone name could be any city in another language
    local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    if ns.IsSecret(map) or not map then return nil end
    return false
end

-- The player's settings, except that sellers, talk about portals and a city
-- name on its own never count as buyers, whatever the invite settings say.
local settings = setmetatable({ skipSellers = true, strictPublic = true, destinationOnly = false }, { __index = function(_, key) return ns.db[key] end })

local function classOf(guid)
    if ns.IsSecret(guid) or not guid or not GetPlayerInfoByGUID then return end
    local ok, _, class = pcall(GetPlayerInfoByGUID, guid)
    return ok and not ns.IsSecret(class) and type(class) == "string" and class or nil
end

local function isRequest(parsed, src, sender, text, guid)
    local class = classOf(guid)
    local _, _, _, request = ns.Match.Decide(parsed, src, {
        db = settings, destEnabled = ns.DestEnabled, sender = sender:match("^([^%-]+)") or sender, message = text,
        class = class, level = class == "MAGE" and ns.Shop.LevelOf(sender) or nil,
    })
    return request
end

local function forgetOld(now)
    for key, asker in pairs(askers) do
        if now - asker.at >= HOUR then askers[key] = nil end
    end
end

local function makeRoom()
    local oldest, count = nil, 0
    for key, asker in pairs(askers) do
        count = count + 1
        if not oldest or asker.at < askers[oldest].at then oldest = key end
    end
    if count >= MAX_ASKERS then askers[oldest] = nil end
end

local LOCAL = { CHAT_MSG_SAY = "SAY", CHAT_MSG_YELL = "YELL" }
local function onChat(event, text, sender, _, channelName, _, _, zoneChannelID, _, baseName, _, _, guid)
    if ns.customerMode ~= false or locked() or ns.IsSecret(text, sender, channelName, zoneChannelID, baseName)
        or type(text) ~= "string" or type(sender) ~= "string" then return end
    local src = LOCAL[event]
    if not src then
        if ns.Net.IsOurs(baseName, channelName) or zoneChannelID == 22 then return end -- WootyNet, LocalDefense
        src = ns.Channel.RequestSource(zoneChannelID, baseName, channelName) or "OTHER"
        local name = type(baseName) == "string" and baseName ~= "" and baseName or channelName
        if type(name) == "string" and name:gsub("^%d+%.%s*", ""):gsub("%s+%-%s+.*$", ""):lower() == "localdefense" then return end
    end
    local key = ns.Shop.PeerKey(sender)
    if key == ns.Shop.PeerKey(ns.Transport.UnitAddress("player")) then return end
    local parsed = ns.Match.Parse(text)
    if not isRequest(parsed, src, sender, text, guid) then return end

    local place = parsed.origin
    if (LOCAL[event] or src == "GENERAL") and not listedCity(place) then
        local nearby = here(src) -- they're here, even if they named a bank or a district
        if nearby ~= nil then place = nearby end
    end
    local now = GetTime()
    local asker = askers[key]
    if not asker then
        makeRoom()
        asker = {}
        askers[key] = asker
    end
    asker.name, asker.at = sender, now
    if place ~= nil then asker.place, asker.placeAt = place, now end
end

-- In Trade now? It's only joined in cities. The channel's ID, where the game
-- gives it, works in every language.
local function inTrade()
    if not GetChannelName then return false end
    local info = C_ChatInfo and C_ChatInfo.GetChannelInfoFromIdentifier
    for slot = 1, 20 do
        local ok, id, name = pcall(GetChannelName, slot)
        if ok and not ns.IsSecret(id, name) and type(id) == "number" and id > 0 and type(name) == "string" then
            local zoneID
            if info then
                local fine, channel = pcall(info, tostring(id))
                if fine and not ns.IsSecret(channel) and type(channel) == "table" then zoneID = channel.zoneChannelID end
                if ns.IsSecret(zoneID) or type(zoneID) ~= "number" then zoneID = nil end
            end
            if ns.Channel.RequestSource(zoneID, name) == "TRADE" then return true end
        end
    end
    return false
end

local function tick()
    if ns.customerMode ~= false then return end
    local now = GetTime()
    forgetOld(now)
    while listened[1] and listened[1].stop <= now - HOUR do table.remove(listened, 1) end
    if loading or locked() or not inTrade() then lastTick = nil; return end
    if lastTick and now - lastTick <= TICK * 3 then
        listened[#listened].stop = now
    else -- just started, or back from a loading screen or another long gap
        listened[#listened + 1] = { start = now, stop = now }
    end
    lastTick = now
end

local LOADING = { PLAYER_LEAVING_WORLD = true, LOADING_SCREEN_ENABLED = true,
    PLAYER_ENTERING_WORLD = false, LOADING_SCREEN_DISABLED = false }
local function onLoading(started)
    if started and lastTick then tick() end -- up to the loading screen, not through it
    loading, lastTick = started, not started and lastTick or nil
end

function Cities.ListenedMinutes()
    local now, seconds = GetTime(), 0
    for i, span in ipairs(listened) do
        local stop = span.stop
        if i == #listened and lastTick and now - lastTick <= TICK * 3 then stop = now end -- since the last check
        seconds = seconds + math.max(0, stop - math.max(span.start, now - HOUR))
    end
    return math.floor(seconds / 60)
end

-- Why On call mages can't be seen, or nil when they can.
local WHY = {
    account = "this account can't use add-on messages.",
    unsupported = "this client doesn't support add-on messages.",
    ["addon-lockdown"] = "the game blocked add-on messages for this session.",
    instance = "calls are paused while the game says you're in an instance.",
    lockdown = "the game has locked chat for now.",
    ["channel-off"] = "you're not connected to other Wooty players. Type /wooty net on, or join a guild.",
}
local function noMages()
    local channel, guild, reason, detail = ns.Transport.OfferRoutes()
    if channel or guild then return nil end
    return WHY[detail] or WHY[reason] or "you're not connected to other Wooty players yet."
end

-- What the tab shows: cities = { { key, mages (others), you, buyers } } in the
-- usual order, unknown (buyers who didn't say where), minutes, noMages.
function Cities.Report()
    local now, buyers, unknown = GetTime(), {}, 0
    for _, asker in pairs(askers) do
        if now - asker.at < HOUR and not ns.Shop.IsBlocked(asker.name) then
            local place = asker.place
            if place == nil or now - asker.placeAt >= HOUR then
                unknown = unknown + 1
            else
                local city = listedCity(place)
                if city then buyers[city] = (buyers[city] or 0) + 1 end
            end
        end
    end
    local why, mages = noMages(), {}
    for town, count in pairs(why and {} or ns.Discovery.TownCounts()) do
        local city = listedCity(town)
        if city then mages[city] = (mages[city] or 0) + count end
    end
    local offer = ns.MageCalls.Presence() -- what other players are told: nothing while you're busy
    local mine = offer and listedCity(offer.town)
    local report = { cities = {}, unknown = unknown, minutes = Cities.ListenedMinutes(), noMages = why }
    for _, city in ipairs(ns.myPortals or {}) do
        report.cities[#report.cities + 1] = { key = city.key, mages = mages[city.key] or 0, you = mine == city.key,
            buyers = buyers[city.key] or 0 }
    end
    return report
end

local frame = CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_LOGIN", "CHAT_MSG_CHANNEL", "CHAT_MSG_SAY", "CHAT_MSG_YELL" }) do
    frame:RegisterEvent(event)
end
for event in pairs(LOADING) do pcall(frame.RegisterEvent, frame, event) end -- a client without one of these errors
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        C_Timer.NewTicker(TICK, tick)
    elseif LOADING[event] ~= nil then
        onLoading(LOADING[event])
    else
        onChat(event, ...)
    end
end)
