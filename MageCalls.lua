-- Private calls on the mage's shop bar. Only Transport's event sender owns a call.
local _, ns = ...
local M, T, Shop = {}, ns.Transport, ns.Shop
ns.MageCalls = M
local calls, limits = {}, {}
local leads = {}
local activeRide, remoteRide, attempt, displayedUnit
local serial = 0
local SCROLL, PASSAGE = 213548, 434752
local REST_GRACE = 24 -- three of the customer's eight-second refresh intervals
M.RIDE_SECONDS = 600 -- measured from each client's first matching group join

local function refresh()
    displayedUnit = remoteRide and M.ScrollUnit(remoteRide)
    M.OfferChanged()
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
end

local function taking()
    return ns.onCall and not ns.open and ns.customerMode == false and not InCombatLockdown() and T.CanSendNow()
end

-- A rested wilderness subzone (for example a camp) isn't necessarily a town.
-- Only disclose recognized settlement names. Never use a saved shop spot.
-- Classic UiMapID -> AreaTable IDs. Area IDs identify the town in every locale.
local townAreas = {
    [1411] = { [362] = "Razor Hill" }, [1412] = { [222] = "Bloodhoof Village" },
    [1413] = { [392] = "Ratchet", [380] = "The Crossroads", [378] = "Camp Taurajo" },
    [1417] = { [321] = "Hammerfall", [320] = "Refuge Pointe" }, [1418] = { [340] = "Kargath" },
    [1420] = { [159] = "Brill", [2119] = "Brill" }, [1421] = { [228] = "The Sepulcher" },
    [1422] = { [3197] = "Chillwind Camp" }, [1423] = { [2268] = "Light's Hope Chapel" },
    [1424] = { [272] = "Tarren Mill", [271] = "Southshore" },
    [1425] = { [3317] = "Revantusk Village", [348] = "Aerie Peak" }, [1426] = { [131] = "Kharanos" },
    [1429] = { [87] = "Goldshire" }, [1431] = { [42] = "Darkshire" },
    [1432] = { [144] = "Thelsamar", [2101] = "Thelsamar" }, [1433] = { [69] = "Lakeshire" },
    [1434] = { [35] = "Booty Bay", [117] = "Grom'gol Base Camp" }, [1435] = { [75] = "Stonard" },
    [1436] = { [108] = "Sentinel Hill" }, [1437] = { [150] = "Menethil Harbor", [2104] = "Menethil Harbor" },
    [1438] = { [186] = "Dolanaar" }, [1439] = { [442] = "Auberdine" },
    [1440] = { [415] = "Astranaar", [431] = "Splintertree Post" }, [1441] = { [484] = "Freewind Post" },
    [1442] = { [460] = "Sun Rock Retreat" }, [1443] = { [2408] = "Shadowprey Village", [608] = "Nijel's Point" },
    [1444] = { [1116] = "Feathermoon Stronghold", [1099] = "Camp Mojache" },
    [1445] = { [513] = "Theramore Isle", [496] = "Brackenwall Village" }, [1446] = { [976] = "Gadgetzan" },
    [1451] = { [3425] = "Cenarion Hold" }, [1452] = { [2255] = "Everlook" },
}
local townZones, inns = {}, {
    Crossroads = "The Crossroads", ["The Salty Sailor Tavern"] = "Booty Bay",
    ["Salty Sailor Tavern"] = "Booty Bay", ["Lion's Pride Inn"] = "Goldshire",
    ["Stoutlager Inn"] = "Thelsamar", ["Deepwater Tavern"] = "Menethil Harbor", ["Gallows' End Tavern"] = "Brill",
}
for map, areas in pairs(townAreas) do
    for _, town in pairs(areas) do townZones[town], inns[town] = map, town end
end

local function namedInn(name, map)
    if ns.IsSecret(map) then map = nil end
    if ns.IsSecret(name) or type(name) ~= "string" or name == "" then return end
    local known = inns[name]
    if known and (not townAreas[map] or townZones[known] == map) then return known end
    local areaName = C_Map and C_Map.GetAreaInfo or GetAreaInfo
    if areaName and townAreas[map] then
        for id, town in pairs(townAreas[map]) do
            local localized = areaName(id)
            if not ns.IsSecret(localized) and localized == name then return town end
        end
    end
end

-- Older finders could send either English spelling as the booking town.
function M.BookingTown(town)
    return town == "Crossroads" and "The Crossroads" or town
end

-- Classic capital UiMapIDs are stable across client languages.
local capitals = { [1453] = "Stormwind", [1454] = "Orgrimmar", [1455] = "Ironforge",
    [1456] = "Thunder Bluff", [1457] = "Darnassus", [1458] = "Undercity",
    [1947] = "Exodar", [1954] = "Silvermoon", [1955] = "Shattrath" }

for id, town in pairs(capitals) do townZones[town] = id end
ns.Match.SetPickupTowns(inns)
function M.IsRemoteTown(town)
    return townZones[M.BookingTown(town)] ~= nil
end

local function cityFromMap(id, info)
    if not ns.IsSecret(id) and capitals[id] then return capitals[id] end
    if not ns.IsSecret(info) and info and not ns.IsSecret(info.parentMapID, info.name) then
        return capitals[info.parentMapID] or ns.CityForZone(info.name)
    end
end

local function mapCity(id)
    if not ns.IsSecret(id) and id then
        return capitals[id] or cityFromMap(id, C_Map.GetMapInfo and C_Map.GetMapInfo(id))
    end
end

local dalaranState -- also verifies arrival at a Dalaran portal

-- A cast stays in the same town when the mage steps outside the rested inn.
-- Presence and requests include inn towns only while the player is resting.
function M.PickupTown(includeInns)
    local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    if ns.IsSecret(map) then map = nil end
    local capital = mapCity(map)
    if capital then return capital end
    local zone = GetRealZoneText and GetRealZoneText()
    if not ns.IsSecret(zone) and (zone == nil or zone == "") then zone = GetZoneText and GetZoneText() end
    if not ns.IsSecret(zone) and (zone == "Dalaran" or zone == "Dalaran City" or map == 1416 or map == 125 or map == 126)
        and dalaranState("player", map) == "arrived" then return "Dalaran" end
    if not ns.IsSecret(zone) and not townAreas[map] then
        local city = ns.CityForZone(zone) or capitals[townZones[zone]]
        if city then return city end
    end
    if includeInns then
        local sub = GetSubZoneText and GetSubZoneText()
        local town = namedInn(sub, map) or namedInn(GetMinimapZoneText and GetMinimapZoneText(), map)
        if town then return town end
    end
    return ""
end

function M.Location()
    local rest = IsResting and IsResting()
    local resting = not ns.IsSecret(rest) and (rest == true or rest == 1)
    return M.PickupTown(resting), resting
end

local function hasScroll()
    local count = (C_Item and C_Item.GetItemCount) or GetItemCount
    local n = count and count(SCROLL, false)
    return not ns.IsSecret(n) and type(n) == "number" and n > 0
end

local function pendingCount()
    local n = 0
    for _, c in pairs(calls) do if not c.ticket then n = n + 1 end end
    return n
end

function M.HasRide()
    return activeRide ~= nil
end

-- An unanswered inquiry is not a reservation. The first accepted ticket wins.
local function reserved()
    if activeRide or ns.queue[1] or next(ns.orders) then return true end
    for _, ticket in pairs(ns.tickets) do
        if ticket.src ~= "CALL" or ticket.call then return true end
    end
    return false
end

local function remoteRoom()
    -- Raid capacity can exceed the five-person party accepted by the item.
    if not IsInRaid() then return true end
    for i = 1, 4 do if not UnitExists("party" .. i) then return true end end
    return false
end

local function offer()
    if not ns.onCall then return "Off call" end
    if not taking() or reserved() or pendingCount() >= 3 then return "Busy" end
    if not Shop.RunesReady() then return "Need a portal rune" end
    local room, why = Shop.RoomFor(Shop.Pending())
    if not room then return why == "notleader" and "Party leader required" or "Busy" end
    local town, resting = M.Location()
    if town == "" then return "Rest at an inn" end
    local destinations = {}
    for _, city in ipairs(ns.CITIES) do
        if ns.DestEnabled(city.key) then destinations[#destinations + 1] = city.key end
    end
    if #destinations == 0 then return "Busy" end
    local scroll = hasScroll()
    local remote = ns.char.remoteCalls == true and resting and M.IsRemoteTown(town) and scroll and remoteRoom()
    local reason = "Ready"
    if ns.char.remoteCalls and not remote then
        if not resting or not M.IsRemoteTown(town) then reason = "Rest at an inn"
        elseif not scroll then reason = "Need a scroll"
        else reason = "Busy" end
    end
    if reason == "Ready" then
        local channel, guild = T.OfferRoutes()
        if not channel and not guild then reason = "Finder unavailable" end
    end
    return reason, { busy = false, destinations = destinations, town = town, resting = resting, scroll = scroll,
        queue = 0, version = ns.VERSION, remote = remote }
end

function M.Presence()
    local _, presence = offer()
    return presence
end

function M.ShiftState()
    local state = offer()
    return state
end

local function readinessMessage(state)
    if state == "Ready" then return "Wooty customers can find and call you." end
    if state == "Finder unavailable" then
        local _, _, reason, detail = T.OfferRoutes()
        if detail == "channel-refused" then return "The game refused add-on messages in WootyPortals. A guild can carry your offers." end
        if reason == "channel-off" then return "Type /wooty net on, enable WootyPortals or join a guild to list your offers." end
        return "Join WootyPortals or a guild to list your offers."
    end
    if state == "Party leader required" then return "New calls are paused because you are not the party leader." end
    if state == "Rest at an inn" then return "Rest at an inn to take pickups." end
    if state == "Need a scroll" then return "You need a Scroll of Liminal Passage to take pickups." end
    if state == "Need a portal rune" then return "You need a Rune of Portals to take calls." end
    if InCombatLockdown() then return "New calls are paused during combat." end
    if not T.CanSendNow() then return "Private calls are unavailable right now." end
    return "You're busy. New bookings will wait."
end

local lastOffer, lastReadiness
function M.OfferChanged()
    local state, s = offer()
    if lastReadiness and ns.onCall then
        local reason = readinessMessage(state)
        if reason ~= lastReadiness then
            lastReadiness = reason
            ns.Print(reason)
        end
    end
    local signature = s and table.concat({ state, s.town, s.resting and "1" or "0", s.scroll and "1" or "0",
        s.remote and "1" or "0", table.concat(s.destinations, ",") }, "|")
    if signature ~= lastOffer then
        lastOffer = signature
        if ns.Discovery and ns.Discovery.ShiftChanged then ns.Discovery.ShiftChanged() end
    end
end

-- Saturation drops new askers instead of evicting a live minute/retry limit.
local function allowance(key)
    if limits[key] then return limits[key] end
    local now, count = GetTime(), 0
    for k, v in pairs(limits) do
        if v.untilTime <= now and not calls[k] then limits[k] = nil else count = count + 1 end
    end
    if count >= 512 then return nil end
    limits[key] = { untilTime = now }
    return limits[key]
end

local function limitUntil(v, field, seconds)
    v[field] = GetTime() + seconds
    v.untilTime = math.max(v.untilTime, v[field])
end

-- Leave space in the transport queue for an accepted ride even when many
-- different names request a full shop at the same time.
local replyStart, replyCount = 0, 0
local function canRefuse()
    local now = GetTime()
    if now - replyStart >= 10 then replyStart, replyCount = now, 0 end
    if replyCount >= 4 then return false end
    replyCount = replyCount + 1
    return true
end

local function partyUnit(c)
    for i = 1, 4 do
        local unit = "party" .. i
        if UnitExists(unit) and T.Key(T.UnitIdentity(unit)) == c.key then return unit end
    end
end

local function connected(unit)
    if not unit then return false end
    local online = UnitIsConnected and UnitIsConnected(unit)
    return not ns.IsSecret(online) and (online == true or online == 1)
end

-- A slot can survive a disconnect. Rest and a pending hardware action belong
-- to the current connection and must be established again after reconnect.
local function scrollParty(c)
    local unit = partyUnit(c)
    if connected(unit) then return unit end
    c.restAt, attempt = nil, nil
end

-- Positions are sampled locally, never stored or sent. A general exploration
-- overlay can cover several places; only an identifiable town contradicts a booking.
local function positionTown(unit, map, booked)
    local position = C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(map, unit)
    if ns.IsSecret(position) or not position or ns.IsSecret(position.x, position.y) then return end
    if C_Map.GetMapInfoAtPosition then
        local x, y
        if position.GetXY then x, y = position:GetXY() else x, y = position.x, position.y end
        if not ns.IsSecret(x, y) and type(x) == "number" and type(y) == "number" then
            local info = C_Map.GetMapInfoAtPosition(map, x, y)
            if not ns.IsSecret(info) and info then
                local town = cityFromMap(info.mapID, info) or namedInn(info.name, map)
                if town then return town end
            end
        end
    end
    local areasAt = C_MapExplorationInfo and C_MapExplorationInfo.GetExploredAreaIDsAtPosition
    local areas = areasAt and areasAt(map, position)
    local known = townAreas[map]
    local areaName = C_Map.GetAreaInfo or GetAreaInfo
    local exploredTown
    if not ns.IsSecret(areas) and type(areas) == "table" then
        for _, id in ipairs(areas) do
            if not ns.IsSecret(id) and type(id) == "number" then
                local town = known and known[id]
                if not town and areaName then town = namedInn(areaName(id), map) end
                if town and exploredTown ~= booked then exploredTown = town end
            end
        end
    end
    return exploredTown
end

local function pickupConflict(c, unit)
    if not C_Map then return false end
    local bookedMap = townZones[c.town]
    local map = C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit(unit)
    if ns.IsSecret(map) then map = nil end
    if type(map) == "number" then
        local outdoors = map >= 1411 and map <= 1452 and map ~= 1414 and map ~= 1415
        if outdoors and map ~= bookedMap then return true end
        local info = C_Map.GetMapInfo and C_Map.GetMapInfo(map)
        local town = cityFromMap(map, info)
        if not town and not ns.IsSecret(info) and info then
            town = namedInn(info.name, info.parentMapID)
            -- A different zone outside the Classic outdoor map range is
            -- also decisive. A town can have its own child map inside its zone.
            if not town and not ns.IsSecret(info.mapType, info.parentMapID) and info.mapType == 3
                and map ~= bookedMap and info.parentMapID ~= bookedMap then return true end
        end
        town = town or positionTown(unit, map, c.town)
        if town then return town ~= c.town end
    end
    -- A coarse or unavailable best map need not prevent querying the booked
    -- zone directly. If the server provides neither the new town nor the
    -- buyer's withdrawal, the last private rest update is all we have; its
    -- age limit bounds that unavoidable window. Coordinates never go on the wire.
    if map ~= bookedMap then
        local town = positionTown(unit, bookedMap, c.town)
        return town and town ~= c.town
    end
end

local function pickupParty(c)
    local unit = scrollParty(c)
    if not unit then return end
    if pickupConflict(c, unit) then
        c.restAt = nil
        return
    end
    return unit
end

local function member(c)
    for _, unit in Shop.GroupUnits() do
        if UnitExists(unit) and T.Key(T.UnitIdentity(unit)) == c.key then return unit end
    end
end

local function unavailable(c)
    if not taking() or Shop.IsBlocked(c.sender) then return "closed" end
    local arrival = M.SettlementNames[c.destination] or c.destination
    if arrival == c.town or not ns.DestEnabled(c.destination) or not Shop.RunesReady() then return "unavailable" end
    if reserved() or not Shop.RoomFor(Shop.Pending()) or Shop.TicketFor(c.sender) or member(c) then return "busy" end
    if Shop.HeldOff(c.sender) then return "cooldown" end
    local town, rest = M.Location()
    if c.origin and c.origin ~= town then return "unavailable" end
    if c.mode == "remote" then
        if remoteRide or not remoteRoom() then return "busy" end
        if not (ns.char.remoteCalls and rest and town ~= c.town and M.IsRemoteTown(town) and c.resting and M.IsRemoteTown(c.town) and hasScroll()) then return "unavailable" end
    elseif town == "" or town ~= c.town then
        return "unavailable"
    end
end

-- Public text can point a mage to a pickup. Only a private C from the
-- customer creates a call, and only that call can be accepted.
local function canOfferPickup(lead)
    if lead.hidden or lead.expires <= GetTime() or calls[lead.key] or pendingCount() >= 3 then return false end
    local v = limits[lead.key]
    if v and ((v.retry or 0) > GetTime() or (v.cancelled or 0) > GetTime()) then return false end
    if unavailable(lead) then return false end
    local channel, guild = T.OfferRoutes()
    return channel or guild
end

function M.PublicPickup(text, sender, name)
    if not ns.char.remoteCalls then return end
    local pickup = ns.Match.ParsePublicPickup(text)
    if not pickup and not next(leads) then return end
    local key = T.Key(sender)
    if not key then return end
    if not pickup then
        local old = leads[key]
        if old and not old.hidden and ns.Match.Parse(text).pickupOnly then
            old.hidden = true
            refresh()
        end
        return
    end
    local now, count = GetTime(), 0
    for k, lead in pairs(leads) do
        if lead.expires <= now then leads[k] = nil else count = count + 1 end
    end
    local existing = leads[key]
    if existing then
        if not existing.hidden and (not pickup.resting or pickup.town ~= existing.town or pickup.dest ~= existing.destination) then
            existing.hidden = true
            refresh()
        end
        return
    end
    if count >= 3 or not pickup.resting or not pickup.town or not pickup.dest then return end
    local lead = { publicLead = true, mode = "remote", sender = sender, name = name, key = key,
        town = pickup.town, destination = pickup.dest, resting = true, expires = now + 60 }
    if not canOfferPickup(lead) then return end
    serial = serial + 1
    lead.order, lead.origin = serial, M.Location()
    leads[key] = lead
    refresh()
end

function M.OfferPickup(lead)
    if not lead or leads[lead.key] ~= lead or lead.hidden then return end
    if canOfferPickup(lead) and ns.Discovery.SharePickupOffer() then
        ns.Print("Pickup offer queued. Waiting for a customer to call.")
    end
    lead.hidden = true
    refresh()
end

local function send(c, kind, data, valid)
    data.id = c.id
    return T.Send(kind, data, "WHISPER", c.sender, { valid = valid })
end

local function current(c)
    local v = limits[c.key]
    return not c.cancelled and v and v.latest == c.order and (c.terminal or calls[c.key] == c and GetTime() < c.expires)
end

local function progress(c, state)
    if c.state == state then return end
    c.state = state
    send(c, "P", { state = state }, function() return current(c) end)
end

local function observePickup()
    local c = remoteRide
    if c and c.passageCast and not c.away and M.PickupTown(true) == c.town and pickupParty(c) then
        c.away = true
        progress(c, "arrived")
        refresh()
    end
end

local function forget(c)
    calls[c.key] = nil
    if activeRide == c then activeRide = nil end
    if remoteRide == c then remoteRide, attempt = nil, nil end
    if c.ticket then c.ticket.call = nil end
    if c.detached then Shop.CountNoShow(c.ticket) end
end

local function finish(c, success)
    if calls[c.key] ~= c then return end
    local v = allowance(c.key) -- hold generation while ordered status packets drain
    v.untilTime = math.max(v.untilTime, GetTime() + 30)
    c.terminal = true
    if not success then c.cancelled = true end
    if success then progress(c, "done")
    else send(c, "P", { state = "failed" }, function() return not calls[c.key] end) end
    forget(c)
    refresh()
end

local function decline(c, reason)
    forget(c)
    if reason == "expired" or reason == "declined" then limitUntil(allowance(c.key), "retry", 120) end
    send(c, "D", { reason = reason }, function() return not calls[c.key] end)
    refresh()
end

T.On("C", function(data, sender)
    if not taking() then return end
    local key, now = T.Key(sender), GetTime()
    local existing = calls[key]
    if existing and existing.id == data.id then return end
    local v = allowance(key)
    if not v or (v.cancelled or 0) > now then return end
    local name = sender:match("^([^%-]+)")
    if T.Key(name) ~= key then name = sender end
    local c = { key = key, sender = sender, name = name, id = data.id, mode = data.mode,
        destination = data.destination, resting = data.resting, town = M.BookingTown(data.town), expires = now + 60 }
    local reason
    if existing or pendingCount() >= 3 then reason = "busy"
    elseif (v.retry or 0) > now then reason = "cooldown"
    else reason = unavailable(c) end
    if reason then
        if (v.answer or 0) > now or not canRefuse() then return end
        limitUntil(v, "answer", 5)
        send(c, "D", { reason = reason }, function() return taking() and calls[key] == existing end)
        return
    end
    if v.lastID == c.id and (v.replay or 0) > now then return end
    serial = serial + 1
    c.order, calls[key], v.latest, v.lastID = serial, c, serial, c.id
    limitUntil(v, "replay", 120)
    c.origin = M.Location()
    if leads[key] then leads[key].hidden = true end
    refresh()
end)

-- Row callbacks keep the actual call object, so a stale click cannot answer a replacement.
function M.Accept(c)
    if not c or calls[c.key] ~= c or c.ticket then return end
    local reason = c.expires <= GetTime() and "expired" or unavailable(c)
    if reason then decline(c, reason); return end
    local function live() return current(c) end
    if not send(c, "A", { state = "accepted" }, live) then decline(c, "busy"); return end
    activeRide = c -- reserve before InviteUnit can trigger a roster or chat event
    local ticket = Shop.InviteCall(c)
    if not ticket then decline(c, "unavailable"); return end
    c.ticket, ticket.call = ticket, c
    c.expires = GetTime() + 90 -- accepted invite, before the customer appears in the group
    if c.mode == "remote" then remoteRide = c end
    progress(c, "invited")
    for _, other in pairs(calls) do
        if other ~= c and not other.ticket then decline(other, "busy") end
    end
    refresh()
end

function M.Decline(c)
    if c and calls[c.key] == c and not c.ticket then
        decline(c, c.expires <= GetTime() and "expired" or "declined")
    end
end

function M.Block(c)
    if c and (calls[c.key] == c or leads[c.key] == c) then Shop.Block(c.sender, "blocked from a call") end
end

local function stop(c)
    if c.ticket then
        local ticket = c.ticket
        finish(c, false)
        if not ticket.joined then Shop.CloseTicket(ticket, "cancelled") end
    else
        decline(c, "closed")
    end
end

function M.SettingsChanged()
    for _, c in pairs(calls) do
        if Shop.IsBlocked(c.sender) or not c.ticket and
            (not taking() or c.mode == "remote" and not ns.char.remoteCalls) then stop(c) end
    end
    refresh()
end

local lastChannel, lastGuild, lastRouteReason, lastRouteDetail
local function sampleRoutes()
    local channel, guild, reason, detail = T.OfferRoutes()
    local changed = channel ~= lastChannel or guild ~= lastGuild or reason ~= lastRouteReason or detail ~= lastRouteDetail
    lastChannel, lastGuild, lastRouteReason, lastRouteDetail = channel, guild, reason, detail
    return changed
end

function M.SetOnCall(on, openingShop)
    if ns.customerMode ~= false then return end
    on = on == true
    if on == ns.onCall then return end
    local closedShop = on and ns.open
    lastReadiness = nil
    ns.onCall, ns.shiftNote = on, nil
    if not on then leads = {} end
    if closedShop then
        ns.shiftNote = "Starting On call closed the shop."
        Shop.SetOpen(false)
    end
    if on then
        ns.Channel.ClickJoin() -- use the shift click for the character’s enabled channel
        ns.Net.ClickJoin() -- and for the hidden data channel, if a timer couldn't join it
        ns.recentAsk, ns.invitedBy = {}, nil
        ns.RefreshPortals()
        Shop.CheckRunesFree() -- portals that use no rune, for a mage with none in the bags (2.2.3)
    end
    M.SettingsChanged()
    if on then
        sampleRoutes()
        local state = M.ShiftState()
        lastReadiness = readinessMessage(state)
        local notice = (closedShop and "The portal shop is |cffff4040closed|r. " or "") .. "You're |cff40ff40on call|r."
        if not closedShop or state ~= "Ready" then notice = notice .. " " .. lastReadiness end
        ns.Print(notice)
    elseif not openingShop then
        ns.Print("You're |cffff4040off call|r.")
    end
end

T.On("X", function(data, sender)
    local c = calls[T.Key(sender)]
    if not c or c.id ~= data.id then return end
    local v = allowance(c.key)
    if data.reason == "expired" then limitUntil(v, "retry", 120) else limitUntil(v, "cancelled", 5) end
    c.cancelled = true
    forget(c)
    if c.ticket and not c.ticket.joined then Shop.CloseTicket(c.ticket, "cancelled") end
    refresh()
end)

T.On("U", function(data, sender)
    local c = remoteRide
    if c and c.key == T.Key(sender) and c.id == data.id then
        c.restAt = data.resting and not c.away and pickupParty(c) and GetTime() or nil
        refresh()
    end
end)

function M.Joined(ticket)
    local c = ticket.call
    if not member(c) then return false end
    if c.expires <= GetTime() then
        stop(c)
        return true
    end
    c.expires = GetTime() + M.RIDE_SECONDS
    if c.mode == "remote" then
        -- The buyer is waiting in their inn. The ordinary "come to me" welcome is misleading.
        if ns.db.send.invite then ns.Whisper(c.sender, "Stay at the inn for Liminal Passage.") end
        refresh()
        return true
    end
    return false
end

-- Only the exact grouped buyer in sight at the pickup can use this cast.
-- A remote call also needs a successful Passage before it can use a portal.
function M.CanUsePortal(c, unit, portal)
    if c == remoteRide then observePickup() end
    return GetTime() < c.expires and connected(unit) and T.Key(T.UnitIdentity(unit)) == c.key and
        (c.mode == "local" or c.away) and (c.town == "" or portal.town == c.town)
end

-- Compare the buyer's live map with the cast itself. The mage can hearth
-- away while the buyer stands still, or follow them through the portal.
M.SettlementNames = { Stonard = "Stonard", Theramore = "Theramore Isle" }

local function settlementState(unit, map, town)
    if not map then return end
    local zone = townZones[town]
    local info = C_Map.GetMapInfo and C_Map.GetMapInfo(map)
    if map ~= zone then
        if ns.IsSecret(info) or not info or ns.IsSecret(info.parentMapID) then return end
        if info.parentMapID ~= zone then return "invalid" end
    end
    local observed = not ns.IsSecret(info) and info and namedInn(info.name, zone)
        or positionTown(unit, zone, town)
    if observed then return observed == town and "arrived" or "invalid" end
end

function dalaranState(unit, map)
    -- UnitPosition's fourth result is a world ID, distinct from a UiMapID.
    if UnitPosition then
        local _, _, _, world = UnitPosition(unit)
        if not ns.IsSecret(world) then
            if world == 2980 then return "arrived" end -- Forever's Dalaran City
            if world == 2959 then return "invalid" end -- City of Dalaran dungeon
        end
    end
    if not map then return end
    if map == 125 or map == 126 then return "arrived" end -- Wrath Classic city maps
    local info = C_Map.GetMapInfo and C_Map.GetMapInfo(map)
    if info and not ns.IsSecret(info.name) and (info.name == "Dalaran" or info.name == "Dalaran City") then return "arrived" end
    if map ~= 1416 then return "invalid" end
    -- In Forever's open world, Dalaran is area 279 within Alterac Mountains.
    -- The party map can change before the unit position becomes available.
    local position = C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(map, unit)
    local areasAt = C_MapExplorationInfo and C_MapExplorationInfo.GetExploredAreaIDsAtPosition
    if not ns.IsSecret(position) and position and areasAt then
        local areas = areasAt(map, position)
        if not ns.IsSecret(areas) and areas and #areas > 0 then
            for _, id in ipairs(areas) do if not ns.IsSecret(id) and id == 279 then return "arrived" end end
            return "invalid"
        end
    end
end

-- The buyer can identify an outdoor portal town even outside its rested area.
-- Dalaran also has Forever-specific world and area IDs shared with the mage.
function M.AtDestination(destination, town)
    if destination == "Dalaran" then
        local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
        if ns.IsSecret(map) then map = nil end
        return dalaranState("player", map) == "arrived"
    end
    local settlement = M.SettlementNames[destination]
    if settlement then
        if town == settlement or M.PickupTown(true) == settlement then return true end
        local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
        return not ns.IsSecret(map) and settlementState("player", map, settlement) == "arrived"
    end
    return town == destination
end

-- Ordinary shop tickets keep their distance-based check except for portals
-- into a settlement. Those share a zone with places the portal never reaches.
function M.PortalState(ticket, unit, cast)
    local c = ticket.call
    local settlement = M.SettlementNames[ticket.dest]
    if not c and ticket.src ~= "CALL" and not settlement then return "ordinary" end
    if not connected(unit) or cast.expires <= GetTime() or cast.destination ~= ticket.dest then return "invalid" end
    if c then
        if c.expires <= GetTime() or T.Key(T.UnitIdentity(unit)) ~= c.key then return "invalid" end
    elseif ticket.src == "CALL" then
        return "invalid"
    end
    local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit(unit)
    if ns.IsSecret(map) then return end
    if settlement then
        if cast.town == settlement then return end
        local state = settlementState(unit, map, settlement)
        -- Two settlements may share the cast's map. Seeing the buyer still
        -- at pickup is inconclusive while the destination detail loads.
        if state == "arrived" or map ~= cast.map then return state end
        return
    end
    if map and map == cast.map then return end
    local city = mapCity(map)
    if city and city == cast.town then return end
    if ticket.dest == "Dalaran" then return dalaranState(unit, map) end
    if not map then return end
    if city == ticket.dest then return "arrived" end
    return "invalid"
end

-- Whether this party member is at a portal city, by map ID rather than its
-- name, so any client language works (the auto-block's evidence, 2.4.0).
function M.ArrivedAt(destination, unit)
    local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit(unit)
    if ns.IsSecret(map) or not map then return false end
    if destination == "Dalaran" then return dalaranState(unit, map) == "arrived" end
    local settlement = M.SettlementNames[destination]
    if settlement then return settlementState(unit, map, settlement) == "arrived" end
    return mapCity(map) == destination
end

function M.PortalOpened(c, cast)
    c.state = "portal"
    send(c, "P", { state = "portal" }, function()
        if not current(c) or c.ticket.portal ~= cast then return false end
        if c.terminal then return true end -- buyer may have already used this portal
        return M.PortalState(c.ticket, member(c), cast) ~= "invalid"
    end)
end

function M.Travelled(ticket)
    local c = ticket.call
    if c and c.state == "portal" then finish(c, true) end
end

-- The customer's P/done is their own destination observation. Only a cast
-- already assigned to this joined buyer can be confirmed by that observation.
T.On("P", function(data, sender)
    local c = calls[T.Key(sender)]
    if data.state ~= "done" or not c or c.id ~= data.id or c.state ~= "portal" or not current(c) then return end
    local ticket = c.ticket
    local cast = ticket.portal
    if ticket.joined and cast and cast.destination == c.destination and GetTime() < cast.expires then
        Shop.ConfirmArrival(ticket)
    end
end)

function M.TicketClosed(ticket, reason)
    local c = ticket.call
    if not c then return end
    if reason == "declined" or reason == "expired" then limitUntil(allowance(c.key), "retry", 120) end
    if reason == "left" and c.state == "portal" and ticket.portal then
        c.expires = math.min(c.expires, ticket.portal.expires)
        if GetTime() < c.expires then
            -- Release the shop row and scroll slot immediately. Keep just
            -- this booking eligible for its buyer's delayed arrival receipt.
            c.detached = true
            if activeRide == c then activeRide = nil end
            if remoteRide == c then remoteRide, attempt = nil, nil end
            refresh()
            return true
        end
    end
    finish(c, false)
end

function M.Rows()
    local list = {}
    for _, c in pairs(calls) do
        if not c.ticket then list[#list + 1] = c end
    end
    table.sort(list, function(a, b) return a.order < b.order end)
    local visible = {}
    for _, lead in pairs(leads) do
        if canOfferPickup(lead) then visible[#visible + 1] = lead else lead.hidden = true end
    end
    table.sort(visible, function(a, b) return a.order < b.order end)
    for _, lead in ipairs(visible) do list[#list + 1] = lead end
    return list, remoteRide
end

function M.ScrollUnit(c)
    if not c or c ~= remoteRide or InCombatLockdown()
        or c.passageCast or c.away or attempt or not c.ticket.joined or not c.restAt or GetTime() - c.restAt >= REST_GRACE
        or GetTime() >= c.expires or Shop.IsBlocked(c.sender)
        or not ns.DestEnabled(c.destination) or not Shop.RunesReady() or not hasScroll() then return end
    local town, resting = M.Location()
    if resting and town == c.origin and M.IsRemoteTown(town) then return pickupParty(c) end
end

-- PreClick pins the owner for this one hardware action. Spell events, never a click
-- or timer, report travel. A failed/interrupted cast ends the remote call.
function M.PrepareScroll(c)
    local unit = M.ScrollUnit(c)
    if unit then attempt = { call = c, at = GetTime() } end
    return unit
end

-- On clients that supply the target in SENT, discard an unrelated manual
-- scroll before its START can be mistaken for the button's spell.
local function spellSent(unit, target, guid, id)
    if ns.IsSecret(unit, target, guid, id) or unit ~= "player" or id ~= PASSAGE or not attempt then return end
    if attempt.guid and attempt.guid ~= guid then return end
    local c = attempt.call
    if target and target ~= "" then
        local matches = T.Key(target) == c.key
        if not target:find("-", 1, true) then
            local short = T.Key(c.sender:match("^([^%-]+)"))
            matches = T.Key(target) == short
            -- A bare target is only enough if its name is unique in the group.
            for _, slot in Shop.GroupUnits() do
                local full = T.UnitIdentity(slot)
                if full and T.Key(full) ~= c.key and T.Key(full:match("^([^%-]+)")) == short then
                    matches = false
                    break
                end
            end
        end
        if not matches then attempt = nil; refresh(); return end
    end
    attempt.guid = guid
end

local function spell(event, unit, guid, id)
    if ns.IsSecret(unit, guid, id) or unit ~= "player" or id ~= PASSAGE or not attempt then return end
    local c = attempt.call
    if c ~= remoteRide or GetTime() >= c.expires or not scrollParty(c) then attempt = nil; return end
    if event == "UNIT_SPELLCAST_START" then
        if GetTime() - attempt.at > 3 or not guid then attempt = nil; return end
        if attempt.guid and attempt.guid ~= guid then return end
        attempt.guid, attempt.started = guid, true
        progress(c, "travelling")
    elseif guid and guid == attempt.guid then
        if event == "UNIT_SPELLCAST_SUCCEEDED" then
            if not attempt.started then return end
            c.passageCast = true
            observePickup()
        else
            finish(c, false)
        end
        attempt = nil
        refresh()
    end
end

function M.Tick()
    local leadsChanged = false
    for key, lead in pairs(leads) do
        if lead.expires <= GetTime() then
            leads[key] = nil
            if not lead.hidden then leadsChanged = true end
        elseif not lead.hidden and not canOfferPickup(lead) then
            lead.hidden, leadsChanged = true, true
        end
    end
    if leadsChanged then refresh() end
    if ns.onCall and sampleRoutes() then refresh() end
    observePickup()
    for _, c in pairs(calls) do
        if c.expires <= GetTime() then
            if not c.ticket then decline(c, "expired")
            elseif not c.ticket.joined then Shop.CloseTicket(c.ticket, "expired")
            else stop(c) end
        end
    end
    if attempt and GetTime() - attempt.at > 8 then attempt = nil; refresh() end
    if remoteRide and displayedUnit ~= M.ScrollUnit(remoteRide) then refresh() end
end

local frame = CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_UPDATE_RESTING", "GROUP_ROSTER_UPDATE", "UNIT_CONNECTION", "BAG_UPDATE_DELAYED",
    "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "SPELLS_CHANGED", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "ZONE_CHANGED_NEW_AREA" }) do
    frame:RegisterEvent(event)
end
for _, event in ipairs({ "UNIT_SPELLCAST_SENT", "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_FAILED",
    "UNIT_SPELLCAST_INTERRUPTED" }) do frame:RegisterUnitEvent(event, "player") end
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "UNIT_SPELLCAST_SENT" then spellSent(...); return end
    if event:find("^UNIT_SPELLCAST") then spell(event, ...); return end
    if event == "UNIT_CONNECTION" then
        local unit, online = ...
        if not ns.IsSecret(unit, online) and not online then
            local c = calls[T.Key(T.UnitIdentity(unit))]
            if c and c.ticket then
                c.ticket.portal = nil
                if c == remoteRide then c.restAt, attempt = nil, nil end
            end
        end
    end
    if remoteRide then
        scrollParty(remoteRide)
        observePickup()
    end
    if remoteRide or ns.onCall then refresh() end
end)
