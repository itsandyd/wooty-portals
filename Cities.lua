-- Cities.lua: the Cities tab's numbers (2.6.0). How many people asked for a
-- portal in each city in the last hour, counted from this player's own chat,
-- and how many Wooty mages are there. Counting never invites, whispers, adds
-- a row, saves or sends anything. "Count me" (2.7.0; since 2.8.2 a
-- one-time notice asks, and OK or the x turns it on) is the one thing here that sends: see "Open shops".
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
local loading = {} -- [event pair] = true while either says a loading screen is up

local function locked()
    return ns.ChatLocked() or (InChatMessagingLockdown and InChatMessagingLockdown()) or false
end

-- The city on the list a town name belongs to, or nil. Offers and
-- MageCalls.PickupTown name Theramore by its settlement.
local function listedCity(town, cities)
    if not town then return nil end
    for _, city in ipairs(cities or ns.myPortals or {}) do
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

---------------------------------------------------------------------------
-- Open shops (2.7.0): the "L" message. A mage with "Count me" on tells the
-- guild, WootyNet and the WootyPortals channel which listed city their open
-- shop is in, then "" when it isn't there any more.
--
-- 2.12.0: a mage who said yes to "Let customers see you in Find a mage?" is marked
-- "may be listed", by one leading zero on the version: "02.12.0" for "2.12.0". It looks
-- odd, but 2.8.2 to 2.11.0 throw away a message with a field they don't know, and
-- would stop counting that mage. They read this one as before, and never use the
-- version. Mages' add-ons count both kinds alike; customers' keep only marked ones.
---------------------------------------------------------------------------
local SETTLE, SHOP_TTL, MAX_SHOPS, LATE, CLOSED_GAP = 60, 540, 256, 30, 45

local ROUTES = { "NET", "CHANNEL", "GUILD" } -- WootyNet, WootyPortals, guild

-- Other mages: [T.Key] = { name, place, at }, in memory only.
local shops = {}
-- [T.Key] = when they last said it isn't open. An older message can still come in
-- late on another route, so a city this soon after isn't news: a mage's own
-- add-on leaves longer than this between the two (CLOSED_GAP).
local ended = {}
-- Customers only: [T.Key] = { at, path } of the last message without the mark. A marked copy
-- soon after it on another route is an older one that came late.
local unlisted = {}

local function shopEnded(key)
    shops[key], ended[key] = nil, GetTime()
end

-- Exactly one leading zero on a version that's fine without it.
local function mayBeListed(version)
    local major, minor, patch = version:match("^0([1-9]%d*)%.(%d+)%.(%d+)$")
    return major ~= nil and (minor == "0" or minor:sub(1, 1) ~= "0") and (patch == "0" or patch:sub(1, 1) ~= "0")
end

local function forgetShops(now)
    for key, at in pairs(ended) do
        if now - at >= LATE then ended[key] = nil end
    end
    for key, last in pairs(unlisted) do
        if now - last.at >= LATE then unlisted[key] = nil end
    end
    for key, shop in pairs(shops) do
        if now - shop.at >= SHOP_TTL or ns.Shop.IsBlocked(shop.name) then shops[key] = nil end
    end
end

ns.Transport.On("L", function(fields, sender, _, _, path)
    local key, now = ns.Transport.Key(sender), GetTime()
    if fields.place == "" then shopEnded(key); return end
    if ended[key] and now - ended[key] < LATE then return end -- checks can pause for a loading screen
    if ns.customerMode then
        local last = unlisted[key]
        if not mayBeListed(fields.version) then
            shops[key], unlisted[key] = nil, { at = now, path = path }
            return
        end
        if last and now - last.at < LATE and last.path ~= path then return end
    end
    if not shops[key] then
        forgetShops(now)
        local oldest, count = nil, 0
        for k, shop in pairs(shops) do
            count = count + 1
            if not oldest or shop.at < shops[oldest].at then oldest = k end
        end
        if count >= MAX_SHOPS then shops[oldest] = nil end
    end
    shops[key] = { name = sender, place = fields.place, at = now }
    ns.Discovery.ShopSince(key)
end)
-- An On call offer, or the end of one, is from a mage whose open shop has
-- closed, even if the message saying so was lost.
for _, kind in ipairs({ "O", "F" }) do
    ns.Transport.On(kind, function(_, sender) shopEnded(ns.Transport.Key(sender)) end)
end

-- This mage. spot: the listed city the open shop is in with the box ticked, or
-- nil, and since when.
local spot, spotAt
local closedAt -- when a "closed" last went out, on any route
local refusedAt -- when one was last refused; it may have arrived all the same
-- What each route's listeners were last told: [route] = { city, on, sure, at, untilAt, again, guild, listed }.
-- on: they may be counting you, in this city, until untilAt. sure: the game took
-- the last message, at that time. again: when to repeat it. guild: which one.
-- city "?": a new city was refused, so they may have that one or the one before it.
-- listed: customers may be showing you in Find a mage (true or nil).
local told = {}
local jobs = {} -- [route] = the one message in the queue
local failed = {} -- [route] = { place, listed, untilAt }: it didn't go out; when to try it again
local lost = {} -- [route] = how often the channel was lost, so a late answer about a message is known to be old

-- What others may still be counting is kept for a /reload, for this character, and
-- dropped at login unless Count me is on (ns.InitDB).
local function save(route)
    if type(ns.char.counted) ~= "table" then ns.char.counted = {} end
    local last = told[route]
    ns.char.counted[route] = last and last.on and { city = last.city, guild = last.guild, listed = last.listed,
        untilAt = time() + math.ceil(last.untilAt - GetTime()) } or nil
end

-- Only a whole record counts: a damaged one mustn't send anything.
local function restore()
    local all = type(ns.char.counted) == "table" and ns.char.counted or {}
    ns.char.counted = nil
    for _, route in ipairs(ROUTES) do
        local saved = type(all[route]) == "table" and all[route] or {}
        local left = type(saved.untilAt) == "number" and saved.untilAt - time() or 0
        if left > 0 and left <= SHOP_TTL + 1 and type(saved.city) == "string" and (ns.CityByKey[saved.city] or saved.city == "?")
            and (route ~= "GUILD" or type(saved.guild) == "string") then
            told[route] = { city = saved.city, guild = saved.guild, listed = saved.listed and true or nil, on = true, at = 0, untilAt = GetTime() + left, again = 0 }
            save(route)
        end
    end
end

-- Brings spot up to date. False while the game can't say where you are.
local function look()
    local place
    if ns.customerMode == false and ns.char and ns.char.countMe == true and ns.open and not ns.onCall then
        local town
        if not next(loading) then town = here("SAY") end
        if town == nil then return false end
        place = listedCity(town or nil)
    end
    if place ~= spot then
        spot, spotAt = place, GetTime()
        for _, last in pairs(told) do last.again = 0 end -- say it afresh next time: On call may have ended the last one
    end
    return not next(loading)
end

-- Your guild's name, or nil when you have none or the game hasn't said yet.
local function guildName()
    local name = GetGuildInfo and GetGuildInfo("player")
    return not ns.IsSecret(name) and type(name) == "string" and name ~= "" and name or nil
end

-- What this route's listeners were last told. Another guild's record is kept, in
-- case you go back, but says nothing about this one.
local function lastTold(route)
    local last = told[route]
    if last and route == "GUILD" and last.guild ~= guildName() then return nil end
    return last
end

-- What this route's listeners should hear now: a city, "" to stop counting you,
-- or nil for nothing. Then whether customers may list you there: only after
-- "Yes, list me". Asked again just before each message goes out.
local function wanted(route)
    if not look() then return nil end
    if route == "GUILD" and not guildName() then return nil end -- which guild would hear it?
    local last, now = lastTold(route), GetTime()
    local listed = ns.char and ns.char.listMe == true or nil
    if spot and now - spotAt >= SETTLE and now - (closedAt or -CLOSED_GAP) >= CLOSED_GAP then return spot, listed end
    if not last or not last.on or now >= last.untilAt then return nil end
    if spot and last.city == spot and (listed or not last.listed) then return nil end -- back within the minute, or just reloaded: still right
    return ""
end

local function retryLater(route, place, listed)
    failed[route] = { place = place, listed = listed, untilAt = GetTime() + 15 }
end

local function send(route, place, listed)
    local job = { place = place, listed = listed }
    local before, guild -- lost[route] and the guild as it went out
    jobs[route] = job
    job.handle = ns.Transport.Send("L", { place = place, version = (listed and "0" or "") .. ns.VERSION }, route == "GUILD" and "GUILD" or "CHANNEL", nil, {
        skip = route ~= "GUILD" and { [route == "NET" and "CHANNEL" or "NET"] = true } or nil,
        sync = true,
        valid = function()
            before, guild = lost[route], route == "GUILD" and guildName() or nil
            local now, may = wanted(route)
            return now == place and may == listed
        end,
        done = function(sent, reason)
            if jobs[route] == job then jobs[route] = nil end
            local now, last = GetTime(), told[route]
            if sent and place == "" then closedAt = now end
            if reason == "refused" and place == "" then refusedAt = now end
            if sent and lost[route] ~= before then sent, reason = false, "refused" end -- the channel went as it was sent
            if sent then failed[route] = nil end -- an earlier refusal is over
            if place == "" then
                if sent and last then
                    last.on, last.sure, last.at = false, true, now
                    save(route)
                end
            elseif sent or reason == "refused" then -- a refusal isn't proof that nobody got it
                local had = not sent and last and last.guild == guild and last.on and last -- what they may still have
                local mixed = had and had.city ~= place
                -- too soon after a "closed" that may have arrived, it may not have counted: say it again early
                local early = now - (refusedAt or -CLOSED_GAP) < CLOSED_GAP
                told[route] = { city = mixed and "?" or place, guild = guild, listed = listed or had and had.listed or nil, on = true, sure = sent, at = now,
                    untilAt = now + SHOP_TTL, again = now + (early and CLOSED_GAP or 225 + math.random(0, 25)) }
                save(route)
            end
            -- "route": it went away first, and is told as soon as it's back
            if not sent and reason ~= "cancelled" and reason ~= "stale" and reason ~= "route" then retryLater(route, place, listed) end
        end,
    })
    if not job.handle then
        jobs[route] = nil
        retryLater(route, place, listed)
    end
end

-- Every few seconds, and at once when the shop opens or closes or the box changes.
function Cities.CheckShare()
    local routes, now = nil, GetTime()
    for _, route in ipairs(ROUTES) do
        if told[route] and now >= told[route].untilAt then -- nobody counts you from it any more
            told[route] = nil
            save(route)
        end
        local place, listed = wanted(route)
        local job, last, miss = jobs[route], lastTold(route), failed[route]
        if job and (job.place ~= place or job.listed ~= listed) then
            jobs[route] = nil
            ns.Transport.Cancel(job.handle)
            job = nil
        end
        if place and not job and not (miss and miss.place == place and miss.listed == listed and now < miss.untilAt)
            and not (last and last.on and last.sure and last.city == place and last.listed == listed and now < last.again) and ns.Transport.CanSendNow() then
            if not routes then
                routes = ns.Transport.ChannelLabels()
                routes.GUILD = IsInGuild and IsInGuild() or nil
            end
            if routes[route] then send(route, place, listed) end
        end
    end
end

-- Left or refused, perhaps just after a message seemed to go out: tell them again once it's back.
ns.Transport.OnChannelLost(function(route)
    lost[route] = (lost[route] or 0) + 1
    local last = told[route]
    if last and (last.on or GetTime() - last.at < 10) then
        last.on, last.sure = true, false
        save(route)
    end
end)

---------------------------------------------------------------------------
-- The notice (2.8.2): "Count me" goes on when a mage clicks OK or the x, once per
-- character, the first time they open their shop. Until they answer nothing is
-- sent. Closed without an answer, it's back the next time the shop opens; put
-- away by Wooty itself, for a fight or another of its windows, once that's over.
--
-- The question (2.12.0): "Let customers see you in Find a mage?", also once per
-- character and only once the notice is answered. Yes, list me is the only yes.
-- No thanks, the x, Escape and anything else that closes it are no.
---------------------------------------------------------------------------
local askWanted = false -- the notice, or the question after it
local askFrom = math.huge -- GetTime(): the game closes every window as the world appears, and What's new comes 3 s after that

local function answered() return ns.char.countMeAsked and ns.char.listMeAsked end

local function tryAsk()
    if not askWanted then return end
    if answered() or not ns.open then askWanted = false; return end
    local UI = ns.UI
    if not UI.CountNotice or GetTime() < askFrom or next(loading) or InCombatLockdown() or not UIParent:IsShown()
        or UI.WhatsNewShown() or UI.ChannelPromptVisible() or ns.Options.InUse and ns.Options.InUse() then return end -- one window at a time
    askWanted = false
    if ns.char.countMeAsked then UI.ListQuestion() else UI.CountNotice() end
end

function Cities.AskSoon()
    if ns.customerMode ~= false or not ns.char or answered() or not ns.open then return end
    askWanted = true
    tryAsk()
end

-- A fight, or another Wooty window: the notice goes, unanswered, and is back after it.
function Cities.StandAside()
    if ns.UI.CountNoticeShown and ns.UI.CountNoticeShown() then
        ns.UI.HideCountNotice()
        Cities.AskSoon()
    end
end

local function decided()
    askWanted = false
    if ns.UI.HideCountNotice then ns.UI.HideCountNotice() end
    Cities.CheckShare()
    if Cities.OnDecided then Cities.OnDecided() end -- the Cities tab, if it's been opened
end

-- Their answer: the notice's, or the tick box's. Not counted is not listed either:
-- it's the same message.
function Cities.Decide(on)
    ns.char.countMe, ns.char.countMeAsked = on, true
    if not on then ns.char.listMe = false end
    decided()
    if answered() or not ns.open then return end
    askFrom = math.max(askFrom, GetTime() + 2) -- the question comes next, but not under a double click
    askWanted = true
end

-- The question's answer, or its tick box's. Yes counts them too, as the question says.
function Cities.DecideListing(on)
    ns.char.listMe, ns.char.listMeAsked = on, true
    if on then ns.char.countMe, ns.char.countMeAsked = true, true end
    decided()
end

-- The question closed without a click. The game closes every window around a
-- loading screen, which isn't an answer; anything else is a no.
function Cities.QuestionClosed()
    if next(loading) or GetTime() < askFrom then askWanted = true
    else Cities.DecideListing(false) end
end

-- In Trade now? It's only joined in cities. The channel's ID, where the game
-- gives it, works in every language.
local function inTrade()
    if not GetChannelName then return false end
    local info = C_ChatInfo and C_ChatInfo.GetChannelInfoFromIdentifier
    for slot = 1, ns.MAX_CHANNELS do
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

local function listen(now)
    while listened[1] and listened[1].stop <= now - HOUR do table.remove(listened, 1) end
    if next(loading) or locked() or not inTrade() then lastTick = nil; return end
    if lastTick and now - lastTick <= TICK * 3 then
        listened[#listened].stop = now
    else -- just started, or back from a loading screen or another long gap
        listened[#listened + 1] = { start = now, stop = now }
    end
    lastTick = now
end

local function tick()
    local now = GetTime()
    if ns.customerMode then forgetShops(now) end
    if ns.customerMode ~= false then return end
    forgetOld(now)
    forgetShops(now)
    Cities.CheckShare()
    listen(now)
    tryAsk()
end

-- Two pairs of events mark a loading screen. It's over when both have ended.
local LOADING = { PLAYER_LEAVING_WORLD = { "world", true }, PLAYER_ENTERING_WORLD = { "world" },
    LOADING_SCREEN_ENABLED = { "screen", true }, LOADING_SCREEN_DISABLED = { "screen" } }
local function onLoading(pair, started)
    if started and lastTick then listen(GetTime()) end -- up to the loading screen, not through it
    loading[pair] = started
    if started then lastTick = nil end
    look() -- where it ended, in case you move again before the next check
    askFrom = GetTime() + 4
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

-- Why other mages can't be seen, or nil when they can.
local WHY = {
    account = "this account can't use add-on messages.",
    unsupported = "this client doesn't support add-on messages.",
    ["addon-lockdown"] = "the game blocked add-on messages for this session.",
    instance = "Wooty pauses sending add-on messages while the game says you're in an instance.",
    lockdown = "the game has locked chat for now.",
    ["channel-off"] = "you're not connected to other Wooty players. Type /wooty net on, or join a guild.",
}
local function noMages()
    local channel, guild, reason, detail = ns.Transport.OfferRoutes()
    if channel or guild then return nil end
    return WHY[detail] or WHY[reason] or "you're not connected to other Wooty players yet."
end

-- For Find a mage: the open shops in the city this customer is in now whose mage
-- may be listed, by name, as { key, name, place }.
function Cities.OpenShops()
    local list, city = {}, listedCity(here("SAY"), ns.CITIES)
    if not ns.customerMode or not city or noMages() then return list end
    local now = GetTime()
    forgetShops(now)
    for key, shop in pairs(shops) do
        -- 2 s early: the finder looks once a second, and 9 minutes is the most a name may stay
        if shop.place == city and now - shop.at < SHOP_TTL - 2 then list[#list + 1] = { key = key, name = shop.name, place = city } end
    end
    table.sort(list, function(a, b) return a.key < b.key end)
    return list
end

-- What the tab shows: cities = { { key, mages (others, each once), you, buyers } } in the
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
    local function add(town, count)
        local city = listedCity(town)
        if city then mages[city] = (mages[city] or 0) + count end
    end
    if not why then
        forgetShops(now)
        for _, shop in pairs(shops) do add(shop.place, 1) end
        for town, count in pairs(ns.Discovery.TownCounts()) do add(town, count) end
    end
    local offer = ns.MageCalls.Presence() -- what other players are told: nothing while you're busy
    local mine = offer and listedCity(offer.town) or look() and spot
    local report = { cities = {}, unknown = unknown, minutes = Cities.ListenedMinutes(), noMages = why }
    for _, city in ipairs(ns.myPortals or {}) do
        report.cities[#report.cities + 1] = { key = city.key, mages = mages[city.key] or 0, you = mine == city.key,
            buyers = buyers[city.key] or 0 }
    end
    return report
end

local frame = CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_LOGIN", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "CHAT_MSG_CHANNEL", "CHAT_MSG_SAY", "CHAT_MSG_YELL" }) do
    frame:RegisterEvent(event)
end
for event in pairs(LOADING) do pcall(frame.RegisterEvent, frame, event) end -- a client without one of these errors
-- Leaving the city, even for a moment between two checks, starts "Count me"'s minute again.
local MOVED = { ZONE_CHANGED = true, ZONE_CHANGED_INDOORS = true, ZONE_CHANGED_NEW_AREA = true }
for event in pairs(MOVED) do frame:RegisterEvent(event) end
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        C_Timer.NewTicker(TICK, tick)
        if ns.customerMode == false then restore() end
        askFrom = GetTime() + 4
    elseif event == "PLAYER_REGEN_DISABLED" then
        Cities.StandAside()
    elseif event == "PLAYER_REGEN_ENABLED" then
        tryAsk()
    elseif LOADING[event] then
        onLoading(unpack(LOADING[event]))
    elseif MOVED[event] then
        Cities.CheckShare()
    else
        onChat(event, ...)
    end
end)
