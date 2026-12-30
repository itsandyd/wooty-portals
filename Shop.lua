-- Shop.lua: listens to chat, invites customers, tracks each one as a ticket,
-- thanks them when they tip and notices when they have gone through.
local ADDON, ns = ...
local Shop = {}
ns.Shop = Shop

local INVITE_EXPIRY = 120 -- seconds an unanswered invite stays alive
-- a buyer already in a group: invited again 5 s (busyLine.BUSY_FIRST) after the first answer, then every
-- BUSY_GAP seconds, up to Shop.BusyInvites() in all (2.2.4: was every 30 s); closed after BUSY_FOR
-- when those invites can't go out (no room, shop closed, blocked)
local BUSY_FOR, BUSY_GAP = 150, 10
local UNPAID_WAIT = 5 -- seconds after going through before the no-tip whisper, so a settling tip comes first
local BUSY_ANSWER = 3 -- seconds the game has to say "already in a group" again after a retry
local ASK_FOR = 180 -- someone who asked for a portal this recently counts as a buyer when they invite you
local WHISPER_RETRY = 5 -- a new line from a buyer in a group invites them again at most this often
local MANA_CLASSES = { MAGE = true, PRIEST = true, WARLOCK = true, DRUID = true, SHAMAN = true, PALADIN = true,
                       HUNTER = true }

ns.afkCount = 0
ns.portalOpenUntil = {} -- [cityKey] = GetTime() when the portal despawns
ns.paidAt = {} -- [block key] = time() they last paid you, this session (Shop.NotePaid)
ns.bnFriends = {} -- [block key] = true for Battle.net friends who whispered you, this session
local adFrom = 0 -- GetTime() the repeat advert counts from, with the last advert (see Shop.AdRepeatState)
local runesOutSaid = false -- "out of runes" was printed for a skipped invite; cleared once there are runes again

local function shopIntake()
    return ns.open and not ns.onCall and not (ns.MageCalls and ns.MageCalls.HasRide())
end

local function refreshUI()
    if ns.onCall then ns.MageCalls.OfferChanged() end
    if ns.UI and ns.UI.Refresh then
        ns.UI.Refresh()
    end
end

-- Forever characters can have first and last names, and realm names can
-- contain spaces too, so the only safe split is at the hyphen. Nothing here
-- may treat a space as a separator.
local function shortName(fullName)
    return (fullName:match("^([^%-]+)")) or fullName
end

-- Keep 1.x row names for display and table access. Events identify a player by
-- character and realm, including when the local realm is implicit.
local function peerKey(address)
    return ns.Transport.Key(address) or address -- ordinary shop names also work without a transport identity
end
Shop.PeerKey = peerKey

local rowSets = { ns.tickets, ns.queue, ns.orders }
local function entryFor(address, abbreviated)
    if not address then return end
    local key = peerKey(address)
    local first, realm
    if abbreviated then
        first, realm = key:match("^([^ %-]+)(%-.+)$")
        if not first then first = key:match("^([^ %-]+)$") end
    end
    local found
    for _, entries in ipairs(rowSets) do
        for _, entry in pairs(entries) do
            local candidate = entry.peerKey
            if not candidate then
                candidate = peerKey(entry.fullName or entry.name)
                entry.peerKey = candidate
            end
            if key == candidate or (first and candidate:match("^([^ ]+) ") == first
                and candidate:match("(%-.+)$") == realm) then
                if not first then return entry end
                if found then return nil, true end
                found = entry
            end
        end
    end
    return found
end
local function ticketFor(address)
    local entry = entryFor(address)
    return entry and ns.tickets[entry.name]
end
Shop.TicketFor = ticketFor

-- When the client supplies no realm for local players, the bare row key
-- belongs to the local namesake even if the remote buyer arrives first.
local function needsRealmSuffix(address)
    if not address:find("-", 1, true) then return false end
    local name = shortName(address)
    return ns.Transport.Identity(name) == name
end

local function rowName(address, preferred)
    local existing = entryFor(address)
    if existing then return existing.name end
    if needsRealmSuffix(address) then return address end
    local name = preferred or shortName(address)
    local held = ns.held[name] -- a where? row for a namesake on another realm
    if ns.tickets[name] or ns.orders[name] or Shop.Queued(name)
        or (held and peerKey(held.fullName or held.name) ~= peerKey(address)) then
        return ns.Transport.Identity(address) or address
    end
    return name
end

-- Realm-qualified for a connected realm, short on the player's own realm.
local function actionName(address)
    if not address:find("-", 1, true) then return address end
    local name = shortName(address)
    return peerKey(address) == peerKey(name) and name or address
end

function Shop.ActionName(entry)
    if entry.demo then return nil end -- a sample row (/wooty demo) names nobody
    return actionName(entry.fullName or entry.name)
end

-- Preserve local 1.x lookup keys. Realm spellings with and without spaces
-- from chat, the roster and the addon channel all share one remote history.
local function historyKey(address)
    local name = actionName(address)
    return name:find("-", 1, true) and peerKey(name) or name
end

local mergeOrder -- food and water orders: see that section
local onJoined -- a customer is in the group: see "Party"

---------------------------------------------------------------------------
-- Opening and closing
---------------------------------------------------------------------------
function Shop.SetOpen(open)
    if ns.customerMode ~= false then return end
    open = open and true or false
    if open == ns.open then
        return
    end
    local endedShift = open and ns.onCall
    if endedShift then
        ns.MageCalls.SetOnCall(false, true)
        ns.shiftNote = "Opening the shop ended On call."
    elseif not ns.onCall then
        ns.shiftNote = nil
    end
    ns.open = open
    if open and ns.UI and ns.UI.Demo then ns.UI.Demo(false, true) end -- real customers from now on
    if open then
        ns.afkCount = 0
        adFrom = GetTime() -- a repeat advert is never due the moment the shop opens
        ns.RefreshPortals()
        ns.Print((endedShift and "You're |cffff4040off call|r. " or "") .. "The portal shop is |cff40ff40open|r.")
        if IsInGroup() and not UnitIsGroupLeader("player") then
            ns.Print("You are in a group you don't lead, so invites will fail until you leave it.")
        end
        Shop.CheckRunesFree()
        if not Shop.CanPort() then
            ns.Print("You have no Rune of Portals, so nobody will be invited until you buy some." .. Shop.RUNES_FREE_HINT)
        end
        Shop.OnRoster()
    else
        -- forget invites nobody answered and the waiting list; keep customers who are still here
        -- Switching to calls pauses intake. Outstanding customers still own their rows.
        if not ns.onCall then
            for name, ticket in pairs(ns.tickets) do
                if not ticket.joined and not ticket.call and ticket.paid == 0 then
                    ns.tickets[name] = nil
                    if ticket.hadHeld then Shop.CountHeld(ticket) end
                    Shop.SettleBusyLine(ticket) -- no retry answer is coming for it now
                end
            end
            for index = #ns.queue, 1, -1 do ns.queue[index] = nil end
            for name in pairs(ns.orders) do ns.orders[name] = nil end
        end
        Shop.ClearHeld() -- where? rows go, counted as skipped
        ns.Pst.Clear()
        ns.recentAsk, ns.invitedBy, Shop.wants = {}, nil, {}
        ns.whoLevels = {}
        if not ns.onCall then ns.Print("The portal shop is |cffff4040closed|r.") end
    end
    refreshUI()
    if ns.Cities then
        ns.Cities.CheckShare() -- "Count me" (2.7.0)
        if open then ns.Cities.AskSoon()
        elseif ns.UI.HideCountNotice then ns.UI.HideCountNotice() end -- its words are about an open shop
    end
end

function Shop.Toggle()
    Shop.SetOpen(not ns.open)
end

---------------------------------------------------------------------------
-- Tickets
---------------------------------------------------------------------------
function Shop.NewTicket(name, fields)
    local ticket = {
        name = name,
        created = time(),
        joined = false,
        paid = 0,
        travelled = false,
    }
    for key, value in pairs(fields or {}) do
        ticket[key] = value
    end
    ns.tickets[name] = ticket
    local held = Shop.HeldFor(ticket.fullName or name)
    if held then
        Shop.SettleHeld(held) -- invited another way: their where? row goes
    end
    ns.Pst.Drop(ticket.fullName or name) -- and so does a short reply's
    -- however they got it, they're no longer waiting, and a food or water order they made comes along
    local waiting, row = Shop.Unqueue(name), ns.orders[name]
    ns.orders[name] = nil
    ticket.order = mergeOrder(mergeOrder(row and row.order, waiting and waiting.order), ticket.order)
    if not ticket.auto then -- let in for a short reply or a request to join: nothing older is carried along (2.9.0)
        ticket.portalSaid = ticket.portalSaid or waiting and waiting.portalSaid or Shop.SaidPortal(ticket.fullName or name)
    end
    if row and row.order then row.movedTo = ticket end
    if waiting then waiting.movedTo = ticket end
    return ticket
end

-- The same destination can have a live portal at the shop and another at a
-- remote pickup. Unrecognized subzones are only used as local lookup keys.
local portals = {}
local function portalOrigin()
    local town = ns.MageCalls and ns.MageCalls.PickupTown(true) or ""
    if town ~= "" then return town, town end
    local zone, sub = GetRealZoneText and GetRealZoneText(), GetSubZoneText and GetSubZoneText()
    if not ns.IsSecret(zone, sub) and zone and zone ~= "" then return zone .. "|" .. (sub or ""), "" end
end

local function recordPortal(key)
    local origin, town = portalOrigin()
    local now = GetTime()
    local sites = portals[key] or {}
    portals[key] = sites
    for place, cast in pairs(sites) do
        if cast.expires <= now then sites[place] = nil end
    end
    local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local cast = { destination = key, town = town, origin = origin, expires = now + 60 }
    if not ns.IsSecret(map) then cast.map = map end
    if origin then sites[origin] = cast end
    ns.portalOpenUntil[key] = cast.expires
    return cast
end

local function openPortal(key)
    local sites = portals[key]
    if sites and ns.portalOpenUntil[key] > GetTime() then
        local cast = sites[portalOrigin()]
        if cast and cast.expires > GetTime() then return cast end
    end
end

function Shop.PortalLeft(key)
    local cast = openPortal(key)
    return cast and cast.expires - GetTime() or 0
end

-- Customers in the party, leaving out anyone still waiting in another portal
-- city: they don't hold a slot until they get here.
function Shop.CountJoined()
    local count = 0
    for _, ticket in pairs(ns.tickets) do
        if ticket.joined and not ticket.otherCity then
            count = count + 1
        end
    end
    return count
end

-- The unit of everyone else in the group, for `for _, unit in groupUnits() do`:
-- raid1..N without yourself in a raid, party1..4 otherwise. Everything that
-- looks over the group goes through this, so a raid is seen whole.
local function nextUnit(raidSize, i)
    i = i + 1
    if not raidSize then
        return i <= 4 and i or nil, "party" .. i
    end
    while i <= raidSize do
        local unit = "raid" .. i
        if not UnitIsUnit(unit, "player") then
            return i, unit
        end
        i = i + 1
    end
end
local function groupUnits()
    return nextUnit, IsInRaid() and (GetNumGroupMembers() or 0) or nil, 0
end
Shop.GroupUnits = groupUnits

local function findUnit(address)
    local key = peerKey(address)
    if not key then return end
    for _, unit in groupUnits() do
        if UnitExists(unit) and peerKey(ns.Transport.UnitAddress(unit)) == key then return unit end
    end
end
Shop.FindUnit = findUnit

-- The chat everyone in the group reads: raid chat in a raid, party chat
-- otherwise. Every line to the group takes its chat type from here.
function Shop.GroupChat()
    return IsInRaid() and "RAID" or "PARTY"
end

-- Says something to a customer: in party chat (raid chat in a raid) while
-- they're in your group (whispers fail for some players, e.g. from another
-- realm), otherwise a whisper. Group chat is seen by everyone in the group, so
-- when several people join or tip at once the same line isn't repeated: `key`
-- (the text by default) is sent at most once every `gap` seconds. Returns true
-- if it went out.
local function hasCallTicket()
    for _, ticket in pairs(ns.tickets) do
        if ticket.src == "CALL" then return true end
    end
    return false
end

local function privateRideGroup()
    return GetNumGroupMembers() > 2 and hasCallTicket()
end

local partySaid = {}
local rideMessage = { invite = true, inviteOpen = true, inviteClosing = true, wrongCity = true,
    unpaid = true, farewell = true }
-- msg: the message's key in Settings; its Party or Whisper choice (db.via,
-- 1.1.9) can make it a whisper even to someone in your party.
local function tell(name, target, text, key, gap, msg)
    if not text or text == "" then
        return false -- a message emptied in Settings: nothing to send
    end
    local party = ns.db.replyInParty and not (msg and ns.db.via[msg] == "whisper")
        and not (rideMessage[msg] and privateRideGroup())
    if party and name and findUnit(target or name) then
        if ns.db.quietParty then
            key = key or text
            local now = GetTime()
            if partySaid[key] and now - partySaid[key] < (gap or 20) then
                return false
            end
        end
        local sent = ns.TrySendChat(text, Shop.GroupChat())
        if sent and ns.db.quietParty then partySaid[key] = GetTime() end
        return sent
    elseif target then
        return ns.TrySendChat(text, "WHISPER", target)
    end
    return false
end

-- Someone who said no, never answered, or left from another city isn't
-- invited again for db.declineCooldown seconds. Someone who was only in
-- another group never said no, so isn't held off (2.2.4). Kept in memory only,
-- like recentInvites ([name] = time() of the last invite).
ns.heldOff = {}
ns.recentInvites = {}
-- [name] = the recentInvites time when their ticket closed still in a group:
-- while that is still their last invite, asking again waits only WHISPER_RETRY
-- seconds, not db.inviteCooldown (2.2.4)
ns.busyClosed = {}
-- [name] = time() of the last invite tried, sent or not: new lines from a buyer
-- in a group try again at most every WHISPER_RETRY seconds, even when the game
-- refuses the invites (2.2.4)
ns.lastTry = {}
-- busyLine.sentTo[peerKey] = { at = GetTime(), retry = true for an invite again on a
-- ticket that has had "already in a group", pending = its answer still to come,
-- answered = GetTime() it came }: the game's own "X is already in a group."
-- answering a retry is hidden (Shop.HideBusyLine), so chat shows it once per
-- ticket (2.2.4); a new ticket's first answer shows, and so does the game's
-- answer to anything else, such as an invite by hand.
-- The 2.2.4 busy helpers share one local: Lua allows 200 in this file's main
-- chunk and it is close. BUSY_FIRST: seconds after the first "already in a
-- group" before the first retry; QUIET_FOR: seconds after a retry that its
-- answer, late ones too, is hidden.
local busyLine = { sentTo = {}, BUSY_FIRST = 5, QUIET_FOR = 30 }
function busyLine.answered(ticket)
    local entry = busyLine.sentTo[peerKey(ticket.fullName or ticket.name)]
    if entry and entry.pending then entry.pending, entry.answered = false, GetTime() end
end
-- Told once per ticket why the invites bounce: a whisperer (or a public asker
-- once they whisper, 2.2.4) always; someone who asked in Trade, General, LFG
-- and the like when that's ticked (off by default from 2.2.4)
function busyLine.tell(ticket)
    if ticket.busy and not ticket.busy.told and ns.db.send.busy and not Shop.IsBlocked(ticket.name)
        and (ticket.src == "WHISPER" or ticket.whispered or ns.db.busyPublic) then
        ticket.busy.told = true
        pcall(tell, ticket.name, ticket.fullName or ticket.name, ns.Format(ns.db.messages.busy, { name = ticket.name }))
    end
end
-- the ticket ended or they joined: no retry answer is coming any more
function busyLine.settled(ticket)
    local entry = busyLine.sentTo[peerKey(ticket.fullName or ticket.name)]
    if entry then entry.pending = false end
end
Shop.SettleBusyLine = busyLine.settled -- for closing the shop, above this local
-- Every portal request seen, by name: { name, fullName, class, dest, src,
-- message, at = time() }, so a buyer who then invites you can be invited
-- instead with what they asked for. Older than ASK_FOR is ignored and pruned.
ns.recentAsk = {}
function Shop.HoldOff(name)
    ns.heldOff[historyKey(name)] = time()
end

function Shop.HeldOff(name)
    local since = ns.heldOff[historyKey(name)]
    return since ~= nil and time() - since < (ns.db.declineCooldown or 0)
end

-- An invite went to them too recently to send another for a new request:
-- db.inviteCooldown, or WHISPER_RETRY after a ticket that closed in a group.
function busyLine.invitedRecently(history)
    local tried = ns.lastTry[history]
    if ns.busyClosed[history] and tried and time() - tried < WHISPER_RETRY then
        return true -- after a busy close, any try counts for the 5 s, refused or turned around
    end
    local last = ns.recentInvites[history]
    if not last then return false end
    if ns.busyClosed[history] == last then
        return time() - last < WHISPER_RETRY
    end
    return time() - last < ns.db.inviteCooldown
end

function Shop.CountNoShow(ticket)
    if ticket.paid == 0 and not ticket.travelled and not ticket.manual and not (ticket.forOrder and ticket.joined
        and not ticket.named) then -- named: 2.7.0 counted them
        ns.Stats.Funnel("noshow")
        -- AFK protection counts only customers who came and got nothing. An
        -- invite nobody took, or someone who stayed in another city, says
        -- nothing about whether you're at the keyboard.
        if ticket.joined and not ticket.otherCity and not ticket.away then
            ns.afkCount = ns.afkCount + 1
            if ns.open and ns.db.afkProtection and ns.afkCount >= ns.db.afkThreshold then
                ns.Print(ns.afkCount .. " customers in a row got nothing from you. Closing the shop in case you're AFK.")
                Shop.SetOpen(false)
            end
        end
    end
end

-- reason: expired, declined, busy (still in a group after their last invite, or BUSY_FOR), left, removed
function Shop.CloseTicket(ticket, reason)
    if ns.tickets[ticket.name] ~= ticket then
        return
    end
    local awaitingArrival = ticket.call and ns.MageCalls.TicketClosed(ticket, reason)
    ns.tickets[ticket.name] = nil
    if ticket.joined then Shop.ForgetPortal(ticket.fullName or ticket.name) end -- that visit is over
    busyLine.settled(ticket)

    if reason == "expired" or reason == "declined" or (reason == "left" and ticket.otherCity) then
        Shop.HoldOff(ticket.fullName or ticket.name)
    elseif reason == "busy" then -- never said no: invited again when they ask again (2.2.4)
        local history = historyKey(ticket.fullName or ticket.name)
        ns.busyClosed[history] = ns.recentInvites[history]
    end
    if not awaitingArrival then Shop.CountNoShow(ticket) end
    if ticket.auto and not ticket.joined and reason ~= "removed" then Shop.KeepOrder(ticket) end
    if ticket.joined and (ticket.travelled or ticket.portal or ticket.filled or ticket.paid > 0) then
        Shop.Served(ticket) -- they've had what they asked for
    elseif ticket.back and reason == "busy" then
        Shop.BackFailed(ticket)
    end
    if ticket.hadHeld then Shop.CountHeld(ticket) end
    if reason == "expired" then
        ns.Print(ticket.name .. " never accepted the invite.")
    elseif reason == "declined" then
        ns.Print(ticket.name .. " declined the invite.")
    elseif reason == "busy" then -- no ticket.busy: closed at the first "already in a group", nothing said yet
        ns.Print(ticket.name .. (ticket.busy and " is still in a group, so stopped inviting them."
            or " is already in a group, so wasn't invited again."))
    end
    refreshUI()
    if ns.queue[1] then
        -- a spot may be free for the waiting list; on the next frame, because the
        -- callers loop over ns.tickets, which mustn't gain a ticket mid-loop
        C_Timer.After(0, Shop.DrainQueue)
    end
end

-- People already in the party while someone else led it (you joined their
-- group, then the lead passed to you) aren't customers you invited, so the
-- roster makes no ticket for them (true); asking for a portal in a whisper or
-- the group's chat makes them one (Shop.OnChat). A customer you removed with
-- the x ("removed") isn't tracked again while they're still in it, whatever
-- they say. Forgotten once they leave.
local notMine = {}

-- The x on a customer's row: stop tracking them and, if they joined, remove
-- them from the party, right here in the click (the game blocks it from a
-- timer). Only the leader, or a raid assistant, can. If it can't be done, one
-- line says what to do instead, and notMine keeps the roster from making them
-- a hand-invite customer again while they're still in the party. Someone on
-- the waiting list is just taken off it, and a food and water order row dropped.
function Shop.Remove(ticket)
    if ticket.demo then -- the x on a sample row clears the demo
        ns.UI.Demo(false)
        return
    elseif ticket.queued then
        Shop.Unqueue(ticket.name)
        return
    elseif ticket.orderOnly then
        ns.orders[ticket.name] = nil
        refreshUI()
        return
    end
    if ticket.whereOnly then
        Shop.SettleHeld(ticket) -- also forgets a /who still waiting for its answer
        return
    elseif ticket.pstOnly then
        ns.Pst.Drop(ticket.fullName)
        return
    end
    if ticket.joined then
        notMine[peerKey(ticket.fullName or ticket.name)] = "removed"
        local allowed = UnitIsGroupLeader("player")
            or (IsInRaid() and UnitIsGroupAssistant and UnitIsGroupAssistant("player"))
        if not allowed then
            ns.Print("You aren't the party leader, so " .. ticket.name
                .. " wasn't removed. Ask the leader, or they can leave themselves.")
        elseif not ns.Uninvite(Shop.ActionName(ticket)) then
            ns.Print("Couldn't remove " .. ticket.name .. " from the party. Right-click their portrait and choose Remove.")
        end
    end
    Shop.CloseTicket(ticket, "removed")
end

-- Not on a food and water row, a where? row, a sample row, or a call: that's
-- for the destination the buyer chose.
function Shop.CanSetDestination(ticket)
    return ticket and not (ticket.call or ticket.demo or ticket.orderOnly or ticket.whereOnly) or false
end

function Shop.SetDestination(ticket, key)
    if ticket.call or ticket.demo then return end
    ticket.dest = key
    if key then ticket.portalRequested, ticket.forOrder = true, nil end
    refreshUI()
end

---------------------------------------------------------------------------
-- Block list: players never invited automatically (Match.Decide skips them)
---------------------------------------------------------------------------
function Shop.IsBlocked(name)
    local key = ns.BlockKey(name)
    return key ~= "" and ns.db.blocked[key] ~= nil
end

-- True if they were added. The reason is optional.
function Shop.Block(name, reason)
    local key, typed = ns.BlockKey(name)
    if key == "" then
        return false
    end
    reason = (reason or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local entry = ns.db.blocked[key]
    if entry and entry.auto then -- blocked by the auto-block: now yours, so a later tip no longer lifts it
        entry.auto, entry.who, entry.at, entry.reason = nil, nil, time(), reason
        ns.Print("Blocked " .. tostring(entry.name) .. ". A tip won't lift this block. /wooty unblock " .. tostring(entry.name)
            .. " undoes it.")
        return true
    elseif entry then
        ns.Print(tostring(entry.name) .. " is already blocked.")
        return false
    end
    ns.db.blocked[key] = { name = typed, at = time(), reason = reason }
    if ns.MageCalls then ns.MageCalls.SettingsChanged() end
    ns.Print("Blocked " .. typed .. (reason ~= "" and (" (" .. reason .. ")") or "") .. ". /wooty unblock " .. typed
        .. " undoes it.")
    return true
end

-- True if they were on the list.
function Shop.Unblock(name)
    local key, typed = ns.BlockKey(name)
    local entry = key ~= "" and ns.db.blocked[key]
    if not entry then
        ns.Print(typed .. " isn't on your block list.")
        return false
    end
    ns.db.blocked[key] = nil
    ns.Print("Unblocked " .. tostring(entry.name) .. ".")
    return true
end

-- Every entry, sorted by name: { name, at, reason }
function Shop.BlockedList()
    local list = {}
    for _, entry in pairs(ns.db.blocked) do
        if type(entry) == "table" then
            list[#list + 1] = entry
        end
    end
    table.sort(list, function(a, b)
        return tostring(a.name):lower() < tostring(b.name):lower()
    end)
    return list
end

-- "Some Name, 02 Dec, begged"
function Shop.BlockedLine(entry)
    local reason = (entry.reason and entry.reason ~= "") and (", " .. entry.reason) or ""
    return tostring(entry.name) .. ", " .. date("%d %b", entry.at or time()) .. reason
end

---------------------------------------------------------------------------
-- Non-tippers: who went through without paying. Shown on their row and when
-- they're invited; it never blocks or skips anyone.
---------------------------------------------------------------------------
-- took: the ticket went through with nothing paid (counted once per ticket);
-- otherwise the ticket has just paid, so a ride it counted is taken back
local function freeRide(ticket, took)
    local key = historyKey(ticket.fullName or ticket.name):lower()
    local entry = ns.db.freeRides[key]
    if took then
        ticket.freeRide = { last = entry and entry.last } -- the date before this one, put back if they tip
        entry = entry or { name = ticket.name, n = 0 }
        entry.n, entry.last = (entry.n or 0) + 1, time()
        ns.db.freeRides[key] = entry
    elseif ticket.freeRide then
        local before = ticket.freeRide.last
        ticket.freeRide = nil
        if entry then
            entry.n, entry.last = (entry.n or 1) - 1, before
            if entry.n <= 0 or not before then
                ns.db.freeRides[key] = nil
            end
        end
    end
end

-- Portals they took without a tip before this ticket's own: how many, and when the last was.
function Shop.FreeRides(name, ticket)
    local address = ticket and ticket.fullName or name
    local entry = type(address) == "string" and ns.db.freeRides[historyKey(address):lower()]
    if not entry or ticket and Shop.Prepaid(ticket) or not ticket and Shop.PassOf(address) then
        return 0
    end
    local n, last = entry.n or 0, entry.last
    if ticket and ticket.freeRide then
        n, last = n - 1, ticket.freeRide.last
    end
    if n <= 0 then
        return 0
    end
    return n, last
end

-- Whether blocking this name would block someone prepaid: the block list goes by name alone.
function Shop.BlocksPass(name)
    local key = ns.BlockKey(name)
    for _, pass in pairs(ns.db.prepaid) do
        if Shop.PassRuns(pass) and ns.BlockKey(pass.who) == key then return true end
    end
    return false
end

-- Everyone who went through without tipping (the last 90 days), most recent
-- first: { name, n, last, blocked, spared = "Block non-tippers" leaves them
-- alone }. Not someone prepaid: a ride saved without a realm may be theirs from
-- another of your mages' realms. For the Stats page's "No tip" list.
function Shop.NonTippers()
    local list = {}
    for key, entry in pairs(ns.db.freeRides) do
        if type(entry) == "table" and (tonumber(entry.n) or 0) > 0 and not Shop.PassOf(key)
            and (key:find("-", 1, true) or not Shop.BlocksPass(key)) then
            list[#list + 1] = { name = tostring(entry.name or key), n = tonumber(entry.n), last = tonumber(entry.last) or 0,
                                blocked = ns.db.blocked[ns.BlockKey(tostring(entry.name or key))] ~= nil,
                                spared = Shop.BlocksPass(tostring(entry.name or key)) or nil }
        end
    end
    table.sort(list, function(a, b)
        if a.last ~= b.last then
            return a.last > b.last
        end
        return a.name < b.name
    end)
    return list
end

-- Blocks everyone on that list who isn't blocked yet, with one line for all of
-- them; /wooty unblock <name> undoes it for one. Returns how many.
function Shop.BlockNonTippers()
    local count = 0
    for _, entry in ipairs(Shop.NonTippers()) do
        local key, typed = ns.BlockKey(entry.name)
        if key ~= "" and not ns.db.blocked[key] and not entry.spared then
            ns.db.blocked[key] = { name = typed, at = time(), reason = "went through without tipping" }
            count = count + 1
        end
    end
    if count > 0 then
        if ns.MageCalls then ns.MageCalls.SettingsChanged() end
        ns.Print(string.format("Blocked %d player%s who went through without tipping. /wooty unblock <name> undoes it for one.",
            count, count == 1 and "" or "s"))
    end
    return count
end

-- "No tip on 2 earlier portals, last on 01 Dec", or nil
function Shop.FreeRideText(name, ticket)
    local n, last = Shop.FreeRides(name, ticket)
    if n == 0 then
        return nil
    end
    return string.format("No tip on %d earlier portal%s, last on %s", n, n == 1 and "" or "s",
        date("%d %b", last or time()))
end

---------------------------------------------------------------------------
-- Prepaid customers (2.10.0): people who paid you up front for unlimited
-- portals. ns.db.prepaid[Shop.PrepaidKey(name)] = { who = their full name,
-- gold = the copper you typed, start = time(), ends = time() it ends or false,
-- days = how long you typed or false, used = portals they've gone through, cost
-- = what those took in runes, told = you've been told it ended }. For every mage
-- on this computer; nothing about it goes into a message to other add-ons.
---------------------------------------------------------------------------
-- Their key, and their whole name with its realm. nil for only part of a name
-- (on Forever, no surname): they're an ordinary customer then.
function Shop.PrepaidKey(name)
    local who = not ns.IsSecret(name) and type(name) == "string" and ns.Transport.Identity(name)
    if not who or Shop.HasSurnames() and not who:match("^[^%-]+"):find("%S %S") then return nil end
    return Shop.PayerKey(who), who
end

function Shop.PassRuns(pass)
    return not pass.ends or time() < pass.ends
end

-- The pass this player has right now, or nil.
function Shop.PassOf(name)
    local key = next(ns.db.prepaid) and Shop.PrepaidKey(name)
    local pass = key and ns.db.prepaid[key]
    return pass and Shop.PassRuns(pass) and pass or nil
end

-- The pass that covers this row, or nil: one that runs now, or ran when they
-- joined and is still on your list. A Finder call is never covered.
function Shop.Prepaid(entry)
    if entry.demo or entry.call or entry.src == "CALL" or not next(ns.db.prepaid) then return nil end
    local address = entry.fullName or entry.name
    if entry.pass and ns.db.prepaid[Shop.PrepaidKey(address) or ""] == entry.pass then return entry.pass end
    return Shop.PassOf(address)
end

-- "Jan 28", with the year when it's far off
function Shop.PassDay(at)
    return (date(math.abs(at - time()) > 300 * 86400 and "%b %d, %Y" or "%b %d", at):gsub(" 0", " "))
end

function Shop.PassEnds(pass)
    return pass.ends and "until " .. Shop.PassDay(pass.ends - 1) or "with no end date"
end

function Shop.PassUsed(pass)
    return pass.used .. (pass.used == 1 and " portal" or " portals")
end

-- Whether this character can reach them: false for a name without a realm that was saved on another realm.
function Shop.PassHere(pass)
    return ns.db.prepaid[Shop.PrepaidKey(pass.who) or ""] == pass
end

function Shop.PassName(pass)
    return Shop.PassHere(pass) and actionName(pass.who) or pass.who
end

-- Saves what you typed in Settings: copper paid, and days or nil for no end
-- date. The last day counts whole. A pass that still runs keeps its start and its
-- portals, and so does the one you opened with Edit (its start is `editing`), even
-- if it has ended since. Any other that has ended starts again now. Your totals don't change: the
-- payment itself is a trade like any other. Returns true, or false and why not.
function Shop.SavePrepaid(name, gold, days, editing)
    local key, who = Shop.PrepaidKey(type(name) == "string" and name:gsub("^%s+", ""):gsub("%s+$", "") or nil)
    if not key then
        return false, Shop.HasSurnames() and "Type their first and last name." or "Type their name, with the realm if it isn't yours."
    end
    local now, pass = time(), ns.db.prepaid[key]
    local runs = pass ~= nil and (Shop.PassRuns(pass) or pass.start == editing)
    local start, ends = runs and pass.start or now, false
    if days then
        local day = date("*t", start)
        ends = time({ year = day.year, month = day.month, day = day.day + days + 1, hour = 0 }) -- midnight by the calendar, clock changes and all
        if ends <= now then return false, "Those days are already over. To end it now, click Remove." end
    end
    if not runs then
        pass = pass or { who = who }
        pass.start, pass.used, pass.cost = now, 0, 0
        ns.db.prepaid[key] = pass
    end
    pass.gold, pass.days, pass.ends, pass.told = gold, days or false, ends, nil
    for _, ticket in pairs(ns.tickets) do
        if ticket.joined then ticket.pass = Shop.Prepaid(ticket) end -- with you now: this ride is covered
    end
    refreshUI()
    return true
end

function Shop.RemovePrepaid(pass)
    for key, entry in pairs(ns.db.prepaid) do
        if entry == pass then ns.db.prepaid[key] = nil end
    end
    refreshUI()
end

-- Those running first, then by name.
function Shop.PrepaidList()
    local list = {}
    for _, pass in pairs(ns.db.prepaid) do list[#list + 1] = pass end
    table.sort(list, function(a, b)
        local x, y = Shop.PassRuns(a), Shop.PassRuns(b)
        if x ~= y then return x end
        if a.who ~= b.who then return a.who < b.who end
        return a.start < b.start
    end)
    return list
end

-- They've gone through: one portal used, and what its rune cost you.
Shop.charged = {} -- [Stats entry of a cast] = { [pass] = its start } for passes that took it, until its cost is settled
function Shop.PassRide(pass, cast)
    local sold = cast and cast.sold
    pass.used, pass.cost = pass.used + 1, pass.cost + (sold and sold.c or 0)
    if sold and Shop.charged[sold] then Shop.charged[sold][pass] = pass.start end
end

-- The bags have shown what a cast really cost: put right in your profit and, in
-- the same moment, for anyone prepaid who has already gone through it.
function Shop.CastCost(sold, cost)
    for pass, start in pairs(Shop.charged[sold] or {}) do
        if pass.start == start then pass.cost = pass.cost + cost - (sold.c or 0) end
    end
    sold.c = cost
end

-- Every second: says once that a pass has ended. It never renews by itself.
function Shop.EndPasses()
    local ended = false
    for _, pass in pairs(ns.db.prepaid) do
        if not pass.told and not Shop.PassRuns(pass) then
            pass.told, ended = true, true
            local riding = false
            for _, ticket in pairs(ns.tickets) do
                riding = riding or ticket.joined and not ticket.travelled and ticket.pass == pass
            end
            ns.Print(Shop.PassName(pass) .. "'s prepaid time has ended." .. (riding and " The ride they're on now is still covered." or "")
                .. " You can renew or remove it in Settings > Prepaid.")
        end
    end
    if ended then refreshUI() end
end

-- The Send status button, inside the click. Nothing else calls this.
function Shop.SendPassStatus(pass)
    local name = Shop.PassName(pass)
    local text = ns.Format(ns.db.messages.prepaidStatus or "", { name = name, ends = Shop.PassEnds(pass), count = Shop.PassUsed(pass) })
    if not Shop.PassHere(pass) or not Shop.PassRuns(pass) then
        ns.Print(name .. (Shop.PassHere(pass) and "'s prepaid time has ended, so nothing was sent." or " is on another realm, so nothing was sent."))
    elseif not text:find("%S") then
        ns.Print("Your status whisper is empty. Write one in Settings > Prepaid.")
    elseif ns.ChatLocked() then
        ns.Print("The game has locked chat for now, so nothing was sent. Try again in a moment.")
    else
        ns.SendChat(text, "WHISPER", name)
    end
end

---------------------------------------------------------------------------
-- Inviting: the checks every invite passes, the invite itself, and buyers
-- who are still in someone else's group
---------------------------------------------------------------------------
-- Customers at once: the raid's own number in any raid, however it became one
-- (2.12.2), and in a party too while Raid when full is on.
function Shop.Limit()
    if ns.db.raidWhenFull or IsInRaid() then
        return tonumber(ns.db.raidMax) or 10
    end
    return ns.db.maxTickets
end

-- Whether one more customer can be invited right now: true, or false with the
-- code and reason a skipped request is logged with. Runes come last, so the
-- out-of-runes line is said only when runes are all that's missing. seats:
-- invites out that nobody has answered, counted as taken (the waiting list
-- counts them; a request with nobody waiting doesn't). Someone whose request to
-- join was accepted, but who doesn't show in the group yet, always counts
-- (2.9.0), except but: the customer this is asked for.
function Shop.RoomFor(seats, but)
    seats = seats or 0
    if seats == 0 then
        for _, ticket in pairs(ns.tickets) do
            if ticket.accepted and not ticket.joined and ticket ~= but then seats = seats + 1 end
        end
    end
    local raid = IsInRaid()
    if IsInGroup() and not UnitIsGroupLeader("player") then
        return false, "notleader", "you are not the party leader"
    elseif math.max(GetNumGroupMembers() or 0, 1) + seats >= (raid and 40 or 5) then
        return false, "full", raid and "your raid is full" or "your party is full"
    elseif Shop.CountJoined() + seats >= Shop.Limit() then
        return false, "full", "you are at your customer limit"
    elseif not Shop.CanPort() then
        return false, "norunes", "you're out of Rune of Portals"
    end
    return true
end

-- Room to invite this ticket again: a water buyer (no portal asked) needs no
-- runes. One who named a city since does (ticket.named): 2.7.0 took it for a
-- destination, and its invites stay timed as they were.
local function roomForTicket(ticket)
    local room, code, says = Shop.RoomFor(0, ticket)
    if not room and code == "norunes" and ticket.forOrder and not ticket.dest and not ticket.named then
        return true
    end
    return room, code, says
end

-- Once, until there are runes again; nothing to the player.
local function runesOut(name)
    if not runesOutSaid then
        runesOutSaid = true
        ns.Print("Out of Rune of Portals, so " .. name .. " wasn't invited. Buy more and invites start again." .. Shop.RUNES_FREE_HINT)
    end
end

-- Invites a buyer. entry is ticket-shaped: { name, fullName, class, dest, src, message }.
-- A new ticket comes with the funnel count, the alert and the "Invited" line;
-- again: a retry for the ticket they already have, which says nothing.
-- ticket.invites counts every invite on the ticket, the first one included.
-- Returns the ticket, or nil when the game definitely didn't send the invite
-- (it errored or refused the call): then no new ticket, count or "Invited", and
-- a retry leaves the ticket as it was. A call the game took is only an invite
-- sent: it can still drop one to a player it can't invite, which the ticket's
-- expiry covers.
-- accepted: they asked to join your group and the game took your yes, so no
-- invite is sent; everything else is the same (Shop.CheckJoin, 2.9.0).
local function invite(entry, again, accepted)
    local address = entry.fullName or entry.name
    local key = historyKey(address)
    local lastInvite = ns.recentInvites[key]
    ns.recentInvites[key] = not accepted and time() or nil -- no invite sent, no cooldown
    local ticket = again and ns.tickets[entry.name]
    if ticket then
        ticket.invites = (ticket.invites or 0) + 1
    end
    local recipient = address
    if ns.db.stripRealm and not needsRealmSuffix(address) then
        recipient = entry.src == "CALL" and actionName(address) or shortName(address)
    end
    ns.lastTry[key] = time()
    if not accepted and not ns.Guarded(ns.Invite, recipient) then
        ns.recentInvites[key] = lastInvite
        if ticket then
            ticket.invites = ticket.invites - 1
        elseif not again then
            ns.Print("The game didn't send your invite to " .. entry.name .. (entry.pstOnly and ". Try again in a moment." or ", so they aren't on the bar."))
        end
        return nil
    end
    if not again then
        busyLine.sentTo[peerKey(address)] = { at = GetTime() } -- a new ticket: its first "already in a group" shows
        ns.busyClosed[key] = nil -- an ordinary invite now: the usual cooldowns again
        Shop.NewTicket(entry.name, { fullName = entry.fullName, class = entry.class, dest = entry.dest,
                                     src = entry.src, message = entry.message, order = entry.order, forOrder = entry.forOrder,
                                     named = entry.named, pst = entry.pst, portalRequested = entry.pst and entry.portalRequested or nil,
                                     whispered = entry.whispered, portalSaid = entry.portalSaid, auto = entry.auto })
        ns.tickets[entry.name].invites = 1
        if entry.queued or entry.pstOnly then entry.movedTo = ns.tickets[entry.name] end
    end
    if not again then
        ns.Stats.Funnel("invited")
        ns.PlayAlert()
        local rides = Shop.FreeRideText(address)
        ns.Print((accepted and "Accepted a request to join from " or "Invited ") .. entry.name .. (entry.dest and (" (" .. entry.dest .. ")") or "") .. "."
            .. (rides and (" " .. rides .. ".") or ""))
    end
    refreshUI()
    return ns.tickets[entry.name]
end

-- Called only by the Accept button after the call and available seats have been checked.
function Shop.InviteCall(call)
    return invite({ name = rowName(call.sender, call.name), fullName = call.sender, dest = call.destination, src = "CALL" })
end

-- Invites in all to a buyer already in a group, the first one included: Settings, 1 to 5 (3 for anything else).
function Shop.BusyInvites()
    local n = tonumber(ns.db.busyInvites)
    if not n or n ~= n then
        return 3
    end
    return math.max(1, math.min(5, math.floor(n)))
end

-- False once a buyer who has answered "already in a group" on this ticket has
-- had all their invites, even if the last one then reached them. auto: a short
-- reply or a request to join, answered once and never invited again (2.9.0).
local function canRetry(ticket)
    return ticket.src ~= "CALL" and not ticket.auto and (not ticket.busy or (ticket.invites or 1) < Shop.BusyInvites())
end

-- Invites a ticket's buyer again now: a busy retry, their whisper, or their own
-- invite to you. True if the game took it; if not, the ticket keeps its last
-- invite's timing and a busy buyer is tried again after the usual gap.
local function retry(ticket, now)
    local busy = ticket.busy and ticket.busy.on and ticket.busy
    local tried, invitedAt = busy and busy.tried, ticket.invitedAt
    if busy then
        busy.tried, busy.nextTry = now, now + BUSY_GAP
    else
        ticket.invitedAt = now -- a fresh invite, with its own 2 minutes
    end
    if invite(ticket, true) then
        if ticket.busy then -- the next timed try counts from this one, a turned-around invite too
            ticket.busy.nextTry = now + BUSY_GAP
            busyLine.sentTo[peerKey(ticket.fullName or ticket.name)] = { at = GetTime(), retry = true, pending = true }
        end
        return true
    end
    if busy then
        busy.tried = tried
    else
        ticket.invitedAt = invitedAt
    end
    return false
end

-- "X is already in a group." for an invite they haven't answered: the ticket
-- stays and busyTick tries again, until Shop.BusyInvites() invites have had
-- this answer, which closes it as busy. Said once; the buyer is told once to leave it.
local function inGroup(ticket)
    if ticket.src == "CALL" or ticket.auto then
        Shop.CloseTicket(ticket, "busy")
        return
    end
    local left = Shop.BusyInvites() - (ticket.invites or 1)
    if left <= 0 then
        Shop.CloseTicket(ticket, "busy")
        return
    end
    if ticket.busy then -- a retry got the same answer: still in a group
        ticket.busy.on, ticket.busy.tried, ticket.busy.answered = true, nil, time()
    else
        local now = time()
        ticket.busy = { since = now, nextTry = now + busyLine.BUSY_FIRST, on = true, answered = now }
        ns.Print(ticket.name .. " is already in a group. Will invite them " .. left
            .. (left == 1 and " more time." or " more times."))
    end
    busyLine.tell(ticket)
    refreshUI()
end

-- Every second for a buyer known to be in a group; true if anything changed.
-- After BUSY_FOR seconds (their retries couldn't go out) it closes as busy; asking again invites them again.
local function busyTick(ticket, now)
    local busy = ticket.busy
    if busy.tried and now - busy.tried >= BUSY_ANSWER then
        -- not "already in a group" this time: the invite reached them, so it's an ordinary one now
        ticket.invitedAt = busy.tried
        busy.on, busy.tried = false, nil
        return true
    elseif now - busy.since >= BUSY_FOR and not busy.tried then -- a retry's answer still to come waits for it
        Shop.CloseTicket(ticket, "busy")
        return true
    elseif now >= busy.nextTry then
        busy.nextTry = now + BUSY_GAP
        local room, code = roomForTicket(ticket)
        if room and shopIntake() and not Shop.IsBlocked(ticket.name) and canRetry(ticket) then
            Shop.DeclineTheirInvite(ticket.fullName or ticket.name) -- left up while an answer was due
            retry(ticket, now)
        elseif code == "norunes" then
            runesOut(ticket.name)
        end
    end
    return false
end

---------------------------------------------------------------------------
-- Waiting list: people who asked while the party was full, invited in order
-- as spots open. Entries are shaped like tickets (with queued = true), so the
-- rows, the destination click and the tooltip work on them unchanged.
---------------------------------------------------------------------------
local QUEUE_MAX, QUEUE_FOR = 10, 300 -- at most 10 waiting, each for at most 5 minutes

-- Invites out that nobody has answered yet.
function Shop.Pending()
    local count = 0
    for _, ticket in pairs(ns.tickets) do
        if not ticket.joined then
            count = count + 1
        end
    end
    return count
end

-- Their entry and place in line, or nil.
function Shop.Queued(name)
    for index, entry in ipairs(ns.queue) do
        if entry.name == name then
            return entry, index
        end
    end
end

-- Takes them off the list; their entry, or nil.
function Shop.Unqueue(name)
    local entry, index = Shop.Queued(name)
    if index then
        table.remove(ns.queue, index)
        refreshUI()
    end
    return entry
end

-- Puts someone at the end, from a ticket-shaped `from`, and returns their
-- entry. Someone already waiting keeps their place, with the new destination
-- if one is given. nil when the list is full.
local function enqueue(from)
    local waiting = Shop.Queued(from.name)
    if waiting then
        waiting.dest = from.dest or waiting.dest
        return waiting
    end
    if #ns.queue >= QUEUE_MAX then
        return nil
    end
    local entry = { name = from.name, fullName = from.fullName, class = from.class, dest = from.dest, src = from.src,
                    message = from.message, created = time(), paid = 0, joined = false, queued = true, forOrder = from.forOrder,
                    portalSaid = Shop.SaidPortal(from.fullName or from.name),
                    named = from.named, pst = from.pst, portalRequested = from.pst and from.portalRequested or nil,
                    order = ns.orders[from.name] and ns.orders[from.name].order } -- their order row comes along
    if entry.order then ns.orders[from.name].movedTo = entry end
    ns.orders[from.name] = nil
    local held = Shop.HeldFor(from.fullName or from.name)
    if held then
        Shop.SettleHeld(held) -- on the waiting list another way: their where? row goes, and its /who
    end
    ns.Pst.Drop(from.fullName or from.name)
    ns.queue[#ns.queue + 1] = entry
    refreshUI()
    return entry
end

-- Raid when full: a party of five you lead, with someone waiting, becomes a
-- raid, and the roster update that follows invites them. Runs from the
-- waiting list's events and tick, which the game allows for this. If the game
-- refuses or errors, or takes the call but no raid shows within RAID_WAIT
-- seconds: one line, no more tries this session, and the list carries on as
-- a plain waiting list. Never turned back into a party.
local RAID_WAIT = 5
local raidAsked, raidRefused -- GetTime() of the call the game took; it said no this session
local function toRaid()
    if not (ns.db.raidWhenFull and ns.open and ns.queue[1]) or raidRefused or IsInRaid()
        or not UnitIsGroupLeader("player") or (GetNumGroupMembers() or 0) < 5 then
        return
    elseif raidAsked then
        if GetTime() - raidAsked < RAID_WAIT then
            return -- asked: waiting for the roster to show the raid
        end
    else
        raidAsked = GetTime() -- first, in case the roster update comes inside the call
        if ns.Guarded((C_PartyInfo and C_PartyInfo.ConvertToRaid) or ConvertToRaid) then
            return
        end
    end
    raidAsked, raidRefused = nil, true
    ns.Print("Couldn't turn your party into a raid, so people wait for a spot as usual. Convert to a raid yourself: right-click your portrait.")
end

-- Invites from the front of the list while there's room, counting invites
-- nobody has answered as taken, so one free spot invites one person. Drops
-- anyone who has waited too long, got a ticket another way or was blocked.
function Shop.DrainQueue()
    local now, changed = time(), false
    for index = #ns.queue, 1, -1 do
        local entry = ns.queue[index]
        if ns.tickets[entry.name] or now - entry.created > QUEUE_FOR or Shop.IsBlocked(entry.name) then
            table.remove(ns.queue, index)
            changed = true
        end
    end
    while ns.queue[1] and shopIntake() do
        local room, code = Shop.RoomFor(Shop.Pending())
        if not room then
            if code == "norunes" then
                runesOut(ns.queue[1].name)
            elseif code == "full" then
                toRaid()
            end
            break
        end
        local entry = table.remove(ns.queue, 1)
        local activity = ns.Stats.Activity(entry.name, entry.src, entry.message, "invited from the waiting list")
        changed = true
        if not invite(entry) then
            -- the game didn't take it: off the list, and the others wait for the next spot
            if activity then
                activity.r = "skipped: the game didn't send the invite"
            end
            if entry.order and not ns.orders[entry.name] then -- they can still have food and water
                ns.orders[entry.name] = { name = entry.name, fullName = entry.fullName, class = entry.class,
                                          src = entry.src, message = entry.message, created = now, paid = 0,
                                          joined = false, orderOnly = true, order = entry.order }
                entry.movedTo = ns.orders[entry.name]
            end
            break
        end
    end
    if changed then
        refreshUI()
    end
end

---------------------------------------------------------------------------
-- A buyer who invites you to their group wants a portal, not a party: decline
-- it and invite them instead
---------------------------------------------------------------------------
-- The last group invite to you, { name, at = time() }, or nil: gone when it's
-- declined here, withdrawn (PARTY_INVITE_CANCEL), you're in a group, or after
-- INVITE_NOTE_FOR seconds. Only a note: someone who invites you, then asks
-- for a portal (Shop.OnChat), has it declined then.
ns.invitedBy = nil
local INVITE_NOTE_FOR = 60

-- Whether an invite from them is still up, as far as the note knows.
-- sender: their name as the chat line gave it; two realms that differ are two people.
local function invitedByThem(sender)
    local by = ns.invitedBy
    return by ~= nil and peerKey(by.fullName) == peerKey(sender)
        and time() - by.at <= INVITE_NOTE_FOR
end

-- Declines the invite on screen and closes its box.
local function declineInvite()
    ns.invitedBy = nil
    pcall(DeclineGroup)
    if StaticPopup_Hide then
        pcall(StaticPopup_Hide, "PARTY_INVITE")
    end
end
-- their invite to you, still up, is declined before Wooty's timed retry (2.2.4)
function Shop.DeclineTheirInvite(sender)
    if ns.db.turnInvites and DeclineGroup and invitedByThem(sender) then declineInvite() end
end

-- PARTY_INVITE_REQUEST. A buyer has a ticket, is on the waiting list, or asked
-- for a portal in the last ASK_FOR seconds. Anyone else's invite (friends,
-- guild, strangers) is left alone, as is a buyer's when they can't be invited
-- or listed instead (out of runes, a full list, in a group with all their
-- invites had) or the client has no DeclineGroup.
function Shop.OnPartyInvite(sender)
    if ns.IsSecret(sender) or type(sender) ~= "string" then
        return
    end
    if ns.onCall or ns.MageCalls and ns.MageCalls.HasRide() then return end
    local name = rowName(sender)
    ns.invitedBy = { name = name, fullName = sender, at = time() }
    if not (ns.open and ns.db.turnInvites and DeclineGroup) then
        return
    end
    local key = historyKey(sender)
    local ticket, queued, asked = ns.tickets[name], Shop.Queued(name), ns.recentAsk[key]
    if asked and (time() - asked.at > ASK_FOR
        or (asked.class and ns.db.skipClasses[asked.class] and not asked.buyer)) then
        asked = nil -- asked too long ago, or a class you never invite (but a mage under 40 is a buyer)
    end
    if asked then asked.name = name end -- a namesake may now occupy the old display name
    if (ticket and (ticket.joined or not canRetry(ticket))) or not (ticket or queued or asked) or Shop.IsBlocked(name) then
        return
    end
    local sent = ns.recentInvites[key] -- the last invite the game took (a refused one awaits no answer)
    if ticket and ((ticket.busy and ticket.busy.tried) or (sent and time() - sent < BUSY_ANSWER
        and not (ticket.busy and (ticket.busy.answered or 0) >= sent))) then
        return -- an invite's answer is still due (2.2.4): theirs is left alone, as when out of invites
    end
    -- the same checks as their request: a ticket already holds its spot; with
    -- people waiting anyone else goes on the list (or keeps their place), and
    -- the list invites whoever is first
    local room, code = Shop.RoomFor((not ticket and ns.queue[1]) and Shop.Pending() or 0)
    local listed = not ticket and ((room and ns.queue[1]) or (not room and code == "full"))
        and (queued or enqueue(asked))
    if not (listed or (room and (ticket or not ns.queue[1]))) then
        return -- out of runes, not the leader, or the list is full
    end
    declineInvite()
    ns.heldOff[key], ns.recentInvites[key] = nil, nil -- inviting you is a fresh ask
    if listed then
        if room then
            Shop.DrainQueue() -- the free spot goes to whoever is first in line
        end
        ns.Print(name .. " invited you. Declined, and "
            .. (ns.tickets[name] and "invited them instead." or Shop.Queued(name) and "they're on the waiting list."
                or "the game didn't send your invite."))
        return
    end
    local sent
    if ticket then
        sent = retry(ticket, time())
    else
        sent = invite(queued or asked)
    end
    -- a new invite the game refused has said so already (invite())
    ns.Print(name .. " invited you. Declined" .. (sent and ", and invited them instead."
        or ticket and ", and the game didn't send your invite." or "."))
end

---------------------------------------------------------------------------
-- Food and water
---------------------------------------------------------------------------
local CONJURED = {}
for _, id in ipairs({ 5349, 1113, 1114, 1487, 8075, 8076, 22895, 22019, 34062, -- food
                      5350, 2288, 2136, 3772, 8077, 8078, 8079, 22018, 30703, 34063, 231778 }) do -- water
    CONJURED[id] = true
end
local DRINK_WORDS = { "water", "juice", "milk", "nectar", "tea", "dew", "ale", "wine", "cider", "brew" }

local function itemClass(itemID)
    local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    if not instant then
        return nil
    end
    local _, _, _, _, icon, classID, subclassID = instant(itemID)
    return classID, subclassID, icon
end

local function itemName(itemID, info)
    if info and info.itemName then
        return info.itemName
    end
    if C_Item and C_Item.GetItemNameByID then
        local name = C_Item.GetItemNameByID(itemID)
        if name then
            return name
        end
    end
    local link = info and info.hyperlink
    return (link and link:match("%[(.-)%]")) or (GetItemInfo and (GetItemInfo(itemID))) or ("Item " .. itemID)
end

local function itemKind(itemID, name)
    for _, row in ipairs(Shop.RANKS) do -- a conjured rank: known by its ID, whatever the client's language
        if row[1] == itemID then
            return row[3]
        end
    end
    local getSpell = (C_Item and C_Item.GetItemSpell) or GetItemSpell
    local spell = getSpell and getSpell(itemID)
    if spell == "Drink" then
        return "water"
    elseif spell == "Food" then
        return "food"
    end
    local lowered = name:lower()
    for _, word in ipairs(DRINK_WORDS) do
        if lowered:find(word, 1, true) then
            return "water"
        end
    end
    return "food"
end

-- Everything edible or drinkable in the bags, most plentiful first. Reads the
-- bags directly instead of guessing from spell ranks, so any food or water the
-- character is carrying shows up.
-- Every rank a mage can conjure, lowest first, so the settings page can show
-- the ones you're out of as well.
Shop.RANKS = { -- item, name, kind, the spell that conjures it, level needed to use it
    { 5349, "Conjured Muffin", "food", 587, 1 },
    { 1113, "Conjured Bread", "food", 597, 5 },
    { 1114, "Conjured Rye", "food", 990, 15 },
    { 1487, "Conjured Pumpernickel", "food", 6129, 25 },
    { 8075, "Conjured Sourdough", "food", 10144, 35 },
    { 8076, "Conjured Sweet Roll", "food", 10145, 45 },
    { 22895, "Conjured Cinnamon Roll", "food", 28612, 55 },
    { 5350, "Conjured Water", "water", 5504, 1 },
    { 2288, "Conjured Fresh Water", "water", 5505, 5 },
    { 2136, "Conjured Purified Water", "water", 5506, 15 },
    { 3772, "Conjured Spring Water", "water", 6127, 25 },
    { 8077, "Conjured Mineral Water", "water", 10138, 35 },
    { 8078, "Conjured Sparkling Water", "water", 10139, 45 },
    { 8079, "Conjured Crystal Water", "water", 10140, 55 },
}

-- With `allRanks`, ranks you have none of are listed too, with a count of 0.
function Shop.ScanGoods(allRanks)
    local totals, order = {}, {}
    if not (C_Container and C_Container.GetContainerNumSlots) then
        return order
    end
    if allRanks then
        for rank, row in ipairs(Shop.RANKS) do
            local _, _, icon = itemClass(row[1])
            local entry = { itemID = row[1], name = row[2], icon = icon, count = 0, conjured = true, kind = row[3],
                            rank = rank, spellID = row[4], level = row[5] }
            totals[row[1]] = entry
            order[#order + 1] = entry
        end
    end
    for bag = 0, 4 do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local itemID = info and info.itemID
            if itemID then
                local entry = totals[itemID]
                if not entry then
                    local classID, subclassID, icon = itemClass(itemID)
                    local name = itemName(itemID, info)
                    local conjured = CONJURED[itemID] or name:find("^Conjured") ~= nil
                    if conjured or (classID == 0 and subclassID == 5) then
                        entry = { itemID = itemID, name = name, icon = info.iconFileID or icon, count = 0,
                                  conjured = conjured, kind = itemKind(itemID, name) }
                        totals[itemID] = entry
                        order[#order + 1] = entry
                    end
                end
                if entry then
                    entry.count = entry.count + (info.stackCount or 1)
                end
            end
        end
    end
    for _, entry in ipairs(order) do
        local saved = ns.db.goods[entry.itemID]
        if not saved then
            saved = { sell = entry.conjured and true or false, price = 0 }
            ns.db.goods[entry.itemID] = saved
        end
        entry.sell, entry.price = saved.sell, saved.price or 0
    end
    table.sort(order, function(a, b)
        if allRanks and (a.rank or b.rank) then -- ranks in order, anything else after them
            return (a.rank or 99) < (b.rank or 99)
        end
        if a.sell ~= b.sell then
            return a.sell
        end
        return a.count > b.count
    end)
    return order
end

local RANK_LEVEL = {}
for _, row in ipairs(Shop.RANKS) do
    RANK_LEVEL[row[1]] = row[5]
end

-- The level needed to eat or drink it. Customers know the level, not the item name.
local function itemLevelNeeded(itemID)
    if RANK_LEVEL[itemID] then
        return RANK_LEVEL[itemID]
    end
    local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local level = getInfo and select(5, getInfo(itemID))
    return type(level) == "number" and level > 0 and level or nil
end

-- "level 35 water (25s per 20)": the level, or the name when it isn't known, and the price if there is one.
function Shop.StockPart(kind, name, level, price)
    local text = level and level > 0 and ("level " .. level .. " " .. kind) or name
    return price > 0 and text .. " (" .. ns.Money(price) .. " per 20)" or text
end

-- "level 45 food and level 35 water (25s per 20)": only the best food and the best water.
-- kind: just that one of the two.
function Shop.StockText(class, kind)
    local list = {}
    for _, entry in ipairs(Shop.ScanGoods()) do
        if entry.sell and entry.count > 0 and (entry.kind == "food" or MANA_CLASSES[class or ""] or not class) then
            entry.level = itemLevelNeeded(entry.itemID)
            list[#list + 1] = entry
        end
    end
    table.sort(list, function(a, b)
        if (a.level or 0) ~= (b.level or 0) then
            return (a.level or 0) > (b.level or 0)
        end
        return a.kind < b.kind
    end)
    local parts, done = {}, {}
    for _, entry in ipairs(list) do
        if not done[entry.kind] then -- sorted best first: only the top food and the top water
            done[entry.kind] = true
            if not kind or kind == entry.kind then
                parts[#parts + 1] = Shop.StockPart(entry.kind, entry.name, entry.level, entry.price)
            end
        end
    end
    if #parts == 0 then
        return nil
    end
    return table.concat(parts, " and ")
end

---------------------------------------------------------------------------
-- Food and water orders ("wtb 2 stacks water"). A customer's order rides on
-- their ticket or waiting-list entry; anyone else's gets a row of its own in
-- ns.orders (ticket-shaped, orderOnly = true) and nobody is invited for it.
-- Only clicks on the order button fill one (Shop.FillOrder), two of them: the
-- first opens a trade, the second puts the stacks in. No event or timer puts
-- anything in; timers only drop old order rows.
---------------------------------------------------------------------------
local STACK = 20 -- orders count stacks of 20, the size prices are set for
local ORDERS_MAX = 10
local ORDER_FOR = { WHISPER = 600 } -- seconds an order row stays; anything asked in public 180
local ORDER_KINDS = { "water", "food" }

-- "2 stacks of water and 1 stack of food"
function Shop.OrderText(order)
    local parts = {}
    for _, kind in ipairs(ORDER_KINDS) do
        local n = order[kind]
        if n then
            parts[#parts + 1] = n .. (n == 1 and " stack of " or " stacks of ") .. kind
        end
    end
    return table.concat(parts, " and ")
end

-- The row button's few letters: "2 W", "1 F", "2 W+F", "2W 1F"
function Shop.OrderShort(order)
    local water, food = order.water, order.food
    if water and food then
        return water == food and (water .. " W+F") or (water .. "W " .. food .. "F")
    end
    return water and (water .. " W") or ((food or 0) .. " F")
end

-- An older order with a newer one on top: each kind asked for again takes the new count.
function mergeOrder(old, new) -- declared at the top, for NewTicket
    if not (old and new) then
        return new or old
    end
    local out, own = { level = new.level or old.level, told = old.told or new.told }, {}
    for _, kind in ipairs(ORDER_KINDS) do
        out[kind] = new[kind] or old[kind]
        -- each kind keeps the level it was last asked for at: "55 water", then "45 food too"
        own[kind] = new[kind] and ns.Match.OrderLevel(new, kind) or ns.Match.OrderLevel(old, kind) or out.level
    end
    if out.water and out.food and own.water and own.food and own.water ~= own.food then
        out.levels = { water = own.water, food = own.food }
    end
    return ns.Match.FinishOrder(out)
end

local function sameOrder(a, b)
    if a == b then return true end
    if not (a and b and a.water == b.water and a.food == b.food) then return false end
    for _, kind in ipairs(ORDER_KINDS) do
        if ns.Match.OrderLevel(a, kind) ~= ns.Match.OrderLevel(b, kind) then return false end
    end
    return true
end

local function targetIs(address)
    if not (UnitExists and UnitExists("target") and UnitIsPlayer and UnitIsPlayer("target"))
        or UnitIsUnit("target", "player") then return false end
    local known = ns.Transport.UnitAddress("target")
    if not known then return false end
    local entry, ambiguous = entryFor(known, true)
    return not ambiguous and peerKey(entry and (entry.fullName or entry.name) or known) == peerKey(address)
end

-- A level the game gave, or nil: a secret value, a non-number or 0 (the game doesn't say) is unknown.
local function knownLevel(level)
    if not ns.IsSecret(level) and type(level) == "number" and level > 0 then
        return level
    end
end

-- Their level when the game shows it (in the group, or targeted), or nil.
local function shownLevel(name)
    local unit = findUnit(name) or (targetIs(name) and "target")
    return knownLevel(unit and UnitLevel and UnitLevel(unit))
end

-- A buyer can request a lower rank than the character could use, per kind.
local function orderCap(entry, kind)
    local level = shownLevel(entry.fullName or entry.name)
    local requested = ns.Match.OrderLevel(entry.order, kind)
    if level and requested then return math.min(level, requested) end
    return level or requested
end

local function meetsOrderLevel(itemID, cap)
    return not cap or (itemLevelNeeded(itemID) or 0) <= cap
end

-- Levels from /who results this session, by short name (WHO_LIST_UPDATE);
-- cleared when the shop closes. The add-on never sends a /who itself.
ns.whoLevels = {}

-- A chat sender's level, or nil: in the group, targeted, or in a /who.
function Shop.LevelOf(name)
    return shownLevel(name) or ns.whoLevels[name and shortName(name)]
end

-- /who results the player asked for: levels for the mage rule (Match.MageVerdict)
-- and the answer to a where? row's /who
function Shop.OnWhoList()
    local list = C_FriendList
    if not (list and list.GetNumWhoResults and list.GetWhoInfo) then
        return
    end
    local ok, count = pcall(list.GetNumWhoResults)
    if not ok or ns.IsSecret(count) or type(count) ~= "number" then
        return
    end
    for i = 1, math.min(count, 50) do -- a /who shows 50 at most
        local fine, info = pcall(list.GetWhoInfo, i)
        local name = fine and type(info) == "table" and info.fullName
        if type(name) == "string" and not ns.IsSecret(name) then
            local class = info.filename
            if ns.IsSecret(class) or type(class) ~= "string" or class == "" then class = Shop.ClassToken(info.classStr) end
            Shop.NoteClass(name, nil, class)
        end
        if ns.open and type(name) == "string" and not ns.IsSecret(name) then
            ns.whoLevels[shortName(name)] = knownLevel(info.level)
        end
    end
    if ns.open and ns.ReadWhere then ns.ReadWhere() end -- a where? row's answer, with the levels already in
end

-- Bag slots with a full stack of this kind that's ticked to sell and that
-- someone of level cap can use, best first. Slots locked in a trade are left
-- out. Each: { bag, slot, itemID, name, level, price }.
local function stacksFor(kind, cap)
    local goods, list = {}, {}
    for _, entry in ipairs(Shop.ScanGoods()) do
        if entry.kind == kind and entry.sell then
            goods[entry.itemID] = entry
        end
    end
    if not (C_Container and C_Container.GetContainerNumSlots) then
        return list
    end
    for bag = 0, 4 do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local good = info and goods[info.itemID]
            if good and not info.isLocked and (info.stackCount or 1) >= STACK then
                local level = itemLevelNeeded(info.itemID) or 0
                if not cap or level <= cap then
                    list[#list + 1] = { bag = bag, slot = slot, itemID = info.itemID, name = good.name, level = level,
                                        price = good.price or 0 }
                end
            end
        end
    end
    table.sort(list, function(a, b)
        if a.level ~= b.level then
            return a.level > b.level
        end
        return a.bag < b.bag or (a.bag == b.bag and a.slot < b.slot)
    end)
    return list
end

-- What filling the order would give from the bags right now, per kind asked
-- for: { kind, want, cap, got, items = { { name, level, price, n } } }.
local function orderPlan(entry)
    local plan = {}
    for _, kind in ipairs(ORDER_KINDS) do
        local want = entry.order and entry.order[kind]
        local cap = want and orderCap(entry, kind)
        if want then
            local part = { kind = kind, want = want, cap = cap, got = 0, items = {} }
            local byID = {}
            for _, stack in ipairs(stacksFor(kind, cap)) do
                if part.got >= want then
                    break
                end
                part.got = part.got + 1
                local item = byID[stack.itemID]
                if not item then
                    item = { name = stack.name, level = stack.level, price = stack.price, n = 0 }
                    byID[stack.itemID] = item
                    part.items[#part.items + 1] = item
                end
                item.n = item.n + 1
            end
            plan[#plan + 1] = part
        end
    end
    return plan
end

-- "No level 45 water in your bags."
local function noneText(part)
    return "No " .. (part.cap and ("level " .. part.cap .. " ") or "") .. part.kind .. " in your bags."
end

-- For %stock% in the order whisper: "7 stacks of water, up to level 55 (30s per 20)";
-- the full stacks in the bags for each kind asked for (ticked to sell, not
-- locked, within the order's level), not the count asked for; nil when there's
-- nothing to give.
function Shop.OrderStock(entry)
    local parts = {}
    for _, kind in ipairs(ORDER_KINDS) do
        local stacks = entry.order and entry.order[kind] and stacksFor(kind, orderCap(entry, kind))
        local best = stacks and stacks[1]
        if best then
            local text = #stacks .. (#stacks == 1 and " stack of " or " stacks of ")
                .. (best.level > 0 and (kind .. ", up to level " .. best.level) or best.name)
            if best.price > 0 then
                text = text .. " (" .. ns.Money(best.price) .. " per 20)"
            end
            parts[#parts + 1] = text
        end
    end
    return #parts > 0 and table.concat(parts, " and ") or nil
end

-- "Order from Ann: 2 stacks of water. Your price: 30s a stack." The price is
-- only for you to see: customers still tip what they like.
local function orderLine(entry)
    local prices, none = {}, {}
    for _, part in ipairs(orderPlan(entry)) do
        local best = part.items[1]
        if not best then
            none[#none + 1] = part.kind
        elseif best.price > 0 then
            prices[#prices + 1] = ns.Money(best.price) .. " a stack" .. (entry.order.kind == "both" and (" of " .. part.kind) or "")
        end
    end
    local line = "Order from " .. entry.name .. ": " .. Shop.OrderText(entry.order) .. "."
    if #prices > 0 then
        line = line .. " Your price: " .. table.concat(prices, ", ") .. "."
    end
    if #none > 0 then
        line = line .. " You have no " .. table.concat(none, " or ") .. " in your bags to give."
    end
    return line
end

-- An order for a customer, someone waiting or an order row, on top of what
-- they asked before: a line when it's new or changed, and one whisper to
-- someone who whispered it (only once there's something to give).
Shop.ordered = {} -- [history key] = time() of their last order, whatever became of it (Shop.HasAsked)
local function takeOrder(entry, order, src)
    local before = entry.order
    Shop.ordered[historyKey(entry.fullName or entry.name)] = time()
    -- when and where they ordered (Shop.KeepOrder), as their order row would have it: a newer order joins the row
    -- while it would still be up, and starts a new one after that
    if not before or entry.back and (not entry.hadOrder or time() - entry.orderAt > (ORDER_FOR[entry.orderSrc] or 180)) then
        entry.orderAt, entry.orderSrc, entry.hadOrder = time(), src, true
    elseif src == "WHISPER" then
        entry.orderSrc = src
    end
    entry.order = mergeOrder(before, order)
    Shop.WantOrder(entry.fullName or entry.name, order, src)
    if not sameOrder(before, entry.order) then
        ns.Print(orderLine(entry))
        refreshUI()
    end
    if src == "WHISPER" and ns.db.send.order and not entry.order.told then
        local stock = Shop.OrderStock(entry)
        if stock then
            local ok, sent = pcall(tell, entry.name, entry.fullName or entry.name,
                ns.Format(ns.db.messages.order, { stock = stock, name = entry.name }))
            entry.order.told = ok and sent
            local want = Shop.wants[historyKey(entry.fullName or entry.name)]
            if want and want.order then want.order.told = entry.order.told end
        end
    end
end

-- Someone who isn't a customer orders: a row of its own, the alert, and
-- nobody invited. At most ORDERS_MAX rows.
local function orderRow(name, sender, class, src, text, order, quiet) -- quiet: the line already played its alert
    local entry = ns.orders[name]
    if not entry then
        local count = 0
        for _ in pairs(ns.orders) do
            count = count + 1
        end
        if count >= ORDERS_MAX then
            Shop.ordered[historyKey(sender)] = time()
            Shop.WantOrder(sender, order, src)
            return nil
        end
        entry = { name = name, fullName = sender, class = class, src = src, message = text, created = time(), paid = 0,
                  joined = false, orderOnly = true }
        ns.orders[name] = entry
        if not quiet then ns.PlayAlert() end
        ns.Stats.Activity(name, src, text, "food and water order")
    elseif src == "WHISPER" then
        entry.src = src -- asked in public, then whispered: kept as long as a whisper
    end
    takeOrder(entry, order, src)
    return entry
end

-- An automatic invite that came to nothing (2.9.0): what they ordered since is an
-- order row again, as old as the order. Not once they've paid, and never next to
-- a row they already have. It was taken already, so ORDERS_MAX doesn't drop it.
function Shop.KeepOrder(ticket)
    if not (ticket.order and ticket.orderAt) or ticket.paid > 0 or ns.orders[ticket.name] or entryFor(ticket.fullName or ticket.name)
        or time() - ticket.orderAt > (ORDER_FOR[ticket.orderSrc] or 180) then return end
    local row = { name = ticket.name, fullName = ticket.fullName, class = ticket.class, src = ticket.orderSrc, message = ticket.orderText,
                  created = ticket.orderAt, orderAt = ticket.orderAt, orderSrc = ticket.orderSrc, paid = 0, joined = false,
                  orderOnly = true, order = ticket.order }
    ns.orders[row.name], ticket.movedTo = row, row
end

-- The customer, waiting-list entry or order row with an order, by name.
function Shop.OrderEntry(name)
    local entry = ns.tickets[name] or Shop.Queued(name) or ns.orders[name]
    return entry and entry.order and entry or nil
end

-- Every second: order rows that have waited too long go, quietly.
function Shop.ExpireOrders()
    local now, changed = time(), false
    for name, entry in pairs(ns.orders) do
        if now - entry.created > (ORDER_FOR[entry.src] or 180) then
            ns.orders[name] = nil
            changed = true
        end
    end
    if changed then
        refreshUI()
    end
end

---------------------------------------------------------------------------
-- "Where?" rows (2.2.0, ideas from Khromium). With "skip requests that don't
-- say where they are" and its hold option on, such a request from Trade, LFG,
-- World or WootyPortals waits on the bar instead of being skipped. Nothing is
-- sent to them. Its /who button runs the game's /who from the click (the game
-- needs a click for it); the answer decides: in your town, the request goes
-- through the usual invite rules; somewhere else, the row goes; no answer,
-- skipped as before. Rows go after WHERE_FOR seconds.
---------------------------------------------------------------------------
local holdWhere -- below: a request held as a where? row
local whereHere = {} -- [row name] = true while a request the /who placed here is read again
do
    local WHERE_FOR, WHERE_MAX = 90, 6
    local WHO_WAIT, WHO_GAP = 6, 5 -- seconds to wait for an answer; between two /who clicks
    local whoAsk -- the /who a row's button sent: { entry, deadline }
    local lastWho = -math.huge

    -- Every held request is counted once, when its row goes: invited (counted
    -- by the request read again), somewhere else, or skipped as before.
    local function dropHeld(entry, code, line)
        if ns.held[entry.name] ~= entry then return end
        ns.held[entry.name] = nil
        -- a /who still out for this row stays reserved until its deadline, so
        -- its late answer can't settle a newer row for the same player
        if whoAsk and whoAsk.entry == entry then whoAsk.cancelled = true end
        if code then
            ns.Stats.Request({ src = entry.src, d = entry.dest, r = code, n = entry.name, c = entry.class })
        end
        if line then ns.Print(line) end
        refreshUI()
    end

    -- A row that goes without a /who answer (the x, a hand invite, the shop
    -- closing): counted as skipped, as without the option.
    -- Their where? row, by the full name: a namesake from another realm may
    -- hold the short name's row, or have left it free.
    function Shop.HeldFor(address)
        local key = peerKey(address)
        for _, entry in pairs(ns.held) do
            if peerKey(entry.fullName or entry.name) == key then return entry end
        end
    end

    function Shop.SettleHeld(entry)
        if entry then dropHeld(entry, "unknown_origin") end
    end

    -- Their row goes for an invite that may come to nothing (Shop.InvitedInGroup):
    -- the request is counted when that ticket ends, unless the row is put back.
    function Shop.TakeHeld(entry)
        ns.held[entry.name] = nil
        if whoAsk and whoAsk.entry == entry then whoAsk.cancelled = true end
    end
    function Shop.CountHeld(ticket)
        local entry = ticket.hadHeld
        ticket.hadHeld = nil
        if entry then
            ns.Stats.Request({ src = entry.src, d = entry.dest, r = "unknown_origin", n = entry.name, c = entry.class })
        end
    end

    function Shop.ClearHeld()
        for _, entry in pairs(ns.held) do dropHeld(entry, "unknown_origin") end
    end

    -- Nil when the rows are full: the request is then skipped as usual.
    function holdWhere(name, sender, class, src, text, dest, args)
        local entry = ns.held[name]
        if entry and peerKey(entry.fullName or entry.name) ~= peerKey(sender) then
            return nil -- a namesake from another realm: skipped as usual, never shares the row
        end
        if not entry then
            local count = 0
            for _ in pairs(ns.held) do count = count + 1 end
            if count >= WHERE_MAX then return nil end
            entry = { name = name, fullName = sender, class = class, src = src, paid = 0, joined = false,
                      whereOnly = true }
            ns.held[name] = entry
            ns.PlayAlert()
            ns.Stats.Activity(name, src, text, "held: didn't say where they are (where? row)")
        end
        entry.message, entry.dest, entry.args, entry.created = text, dest or entry.dest, args, time()
        refreshUI()
        return entry
    end

    -- Every second: rows nobody resolved go quietly, and a /who with no answer
    -- falls back to the skip.
    function Shop.ExpireWhere()
        local now = time()
        for _, entry in pairs(ns.held) do
            if now - entry.created > WHERE_FOR and not (whoAsk and whoAsk.entry == entry) then
                dropHeld(entry, "unknown_origin")
            end
        end
        if whoAsk and GetTime() >= whoAsk.deadline then
            local entry, cancelled = whoAsk.entry, whoAsk.cancelled
            whoAsk = nil
            if cancelled then return end
            dropHeld(entry, "unknown_origin", "No /who answer for " .. entry.name .. ", so they were skipped as before.")
        end
    end

    function Shop.WhoPending(entry)
        return whoAsk ~= nil and whoAsk.entry == entry and not whoAsk.cancelled
    end

    function Shop.WhoWait()
        return math.max(0, math.ceil(WHO_GAP - (GetTime() - lastWho)))
    end

    -- Sends the /who. Only ever called from a click on a row's button (or the
    -- chat menu's entry): the game refuses /who without one. Leaves the player's
    -- own Who routing alone. Returns true when it went out.
    function Shop.SendWhoFor(name)
        local api = C_FriendList
        if not (api and api.SendWho) or type(name) ~= "string" or name == "" then return false end
        if Shop.WhoWait() > 0 then
            ns.Print("Wait " .. Shop.WhoWait() .. "s before the next /who: the game limits how often it answers.")
            return false
        end
        local filter = 'n-"' .. shortName(name) .. '"'
        local origin = Enum and Enum.SocialWhoOrigin and Enum.SocialWhoOrigin.Chat
        local ok
        if origin then
            ok = ns.Guarded("SendWho", api.SendWho, filter, origin)
        else
            ok = ns.Guarded("SendWho", api.SendWho, filter)
        end
        if ok then lastWho = GetTime() end
        return ok and true or false
    end

    -- Two names are one player: the same realm-qualified name when both say a
    -- realm, otherwise the same character name (Forever names have no realm).
    local function samePlayer(a, b)
        if type(a) ~= "string" or type(b) ~= "string" or ns.IsSecret(a, b) then return false end
        return peerKey(a) == peerKey(b) -- a bare name is on the local realm (or Forever's no-realm names)
    end

    function Shop.WhereWho(entry)
        if not (entry and entry.whereOnly and not entry.demo and ns.held[entry.name] == entry) or Shop.WhoPending(entry) then return end
        if whoAsk or Shop.WhoWait() > 0 then -- the row stays; try again in a moment
            ns.Print("Wait " .. math.max(Shop.WhoWait(), 1) .. "s before the next /who: the game limits how often it answers.")
            return
        end
        if Shop.SendWhoFor(entry.fullName or entry.name) then
            whoAsk = { entry = entry, deadline = GetTime() + WHO_WAIT }
        else
            dropHeld(entry, "unknown_origin", "The game didn't send the /who for " .. entry.name .. ", so they were skipped as before.")
        end
        refreshUI()
    end

    local function hereZone(zone)
        if zone == ns.MyZone() then return true end
        local city = ns.CityForZone(zone)
        if city and city == ns.MyCity() then return true end
        local town = ns.MageCalls and ns.MageCalls.PickupTown(true)
        return town ~= nil and town ~= "" and zone == town
    end

    -- The /who answered for the asked row's player: in zone, at level. Only
    -- while that row is still on the bar and the answer is still awaited.
    local function whereAnswer(ask, zone, level)
        local entry = ask.entry
        if whoAsk ~= ask or ask.cancelled then return end -- a cancelled ask stays reserved until its deadline
        whoAsk = nil
        if ns.held[entry.name] ~= entry then return end
        if GetTime() > ask.deadline then -- too late: as the timeout would have
            dropHeld(entry, "unknown_origin", "No /who answer for " .. entry.name .. ", so they were skipped as before.")
            return
        end
        -- their level now, for the mage rule when the request is read again
        local known = knownLevel(level)
        if known then ns.whoLevels[shortName(entry.fullName or entry.name)] = known end
        if hereZone(zone) then
            ns.held[entry.name] = nil
            ns.Print(entry.name .. " is in " .. zone .. ".")
            whereHere[entry.name] = true
            local fine, problem = pcall(Shop.OnChat, unpack(entry.args, 1, entry.args.n))
            local counted = whereHere[entry.name] == "counted"
            whereHere[entry.name] = nil
            if not counted then -- read again but stopped before counting (blocked since, say)
                ns.Stats.Request({ src = entry.src, d = entry.dest, r = "unknown_origin", n = entry.name, c = entry.class })
            end
            refreshUI()
            if not fine then error(problem, 0) end
        else
            dropHeld(entry, "origin", entry.name .. " is in " .. zone .. ", so they weren't invited.")
        end
    end

    -- The answer in the Who list (WHO_LIST_UPDATE, or after the game's "N
    -- players total" line). Two rows that could be them: no answer.
    local function readWhoList()
        local api, ask = C_FriendList, whoAsk
        if not (ask and not ask.cancelled and api and api.GetNumWhoResults and api.GetWhoInfo) then return end
        local ok, count = pcall(api.GetNumWhoResults)
        if not ok or ns.IsSecret(count) or type(count) ~= "number" then return end
        local match
        for i = 1, math.min(count, 50) do
            local fine, info = pcall(api.GetWhoInfo, i)
            if fine and type(info) == "table" and not ns.IsSecret(info.fullName, info.area, info.level)
                and samePlayer(info.fullName, ask.entry.fullName or ask.entry.name)
                and type(info.area) == "string" and info.area ~= "" then
                if match then return end -- ambiguous: wait for the deadline
                match = info
            end
        end
        if match then whereAnswer(ask, match.area, match.level) end
    end
    ns.ReadWhere = readWhoList

    -- The game's "N players total" after a short /who answer in chat.
    -- The game's own /who line format (WHO_LIST_FORMAT, WHO_LIST_GUILD_FORMAT;
    -- localized, "|Hplayer:%s|h[%s]|h: Level %d %s %s - %s") as a pattern, with
    -- each capture's argument number: %s, %d and %1$s style, %% literal.
    local function linePattern(format)
        if type(format) ~= "string" or ns.IsSecret(format) then return nil end
        local order, n = {}, 0
        local text = format:gsub("%%%%", "\3"):gsub("%%(%d*)%$?([sd])", function(position, kind)
            n = n + 1
            order[n] = { index = tonumber(position) or n, kind = kind }
            return "\4" .. kind
        end)
        text = text:gsub("\3", "%%"):gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
        text = text:gsub("\4s", "(.-)"):gsub("\4d", "(%%d+)")
        return "^" .. text .. "%s*$", order
    end

    -- name, level, zone from one /who line, or nil
    local function readLine(message)
        for _, format in ipairs({ WHO_LIST_GUILD_FORMAT, WHO_LIST_FORMAT }) do
            local fine, pattern, order = pcall(linePattern, format)
            if fine and pattern then
                local caps = { pcall(string.match, message, pattern) }
                if caps[1] and caps[2] then
                    local args, last, level = {}, 0, nil
                    for i, slot in ipairs(order) do
                        args[slot.index] = caps[i + 1]
                        last = math.max(last, slot.index)
                        if slot.kind == "d" and (not level or slot.index < level) then level = slot.index end
                    end
                    return args[1], tonumber(level and args[level]), args[last]
                end
            end
        end
        -- without the client's formats: the English shape
        local who = message:match("^|Hplayer:([^:|]+)[^|]*|h%[[^%]]*%]|h%s*:")
        if who then
            return who, tonumber(message:match("|h%s*:%D*(%d+)")), message:match(" %- ([^|]-)%s*$")
        end
    end
    Shop.WhoLine = readLine -- for the tests

    -- A short /who answer comes as chat lines: "[Name]: Level 60 Orc Mage <Guild> - Orgrimmar".
    -- Only those lines answer here: the Who list may still hold an older
    -- search, so it's read only on WHO_LIST_UPDATE. Nothing else counts.
    function Shop.WhereSystem(message)
        local ask = whoAsk
        if not ask or ask.cancelled or ns.IsSecret(message) or type(message) ~= "string" then return end
        local who, level, zone = readLine(message)
        if type(who) == "string" and type(zone) == "string" and zone ~= ""
            and samePlayer(who, ask.entry.fullName or ask.entry.name) then
            whereAnswer(ask, zone, level)
        end
    end
end

---------------------------------------------------------------------------
-- Chat
---------------------------------------------------------------------------
local EVENT_SOURCE = {
    CHAT_MSG_WHISPER = "WHISPER",
    CHAT_MSG_SAY = "SAY",
    CHAT_MSG_YELL = "YELL",
    CHAT_MSG_PARTY = "PARTY",
    CHAT_MSG_PARTY_LEADER = "PARTY",
    CHAT_MSG_RAID = "PARTY", -- raid chat is read as party chat: the group's own talk
    CHAT_MSG_RAID_LEADER = "PARTY",
    CHAT_MSG_RAID_WARNING = "PARTY",
}

-- A whisper or the group's own chat: said to you, so a weak alias alone is a city (Match.Parse)
local function closeChat(src)
    return src == "WHISPER" or src == "PARTY"
end

local function channelSource(zoneChannelID, baseName)
    local name = (type(baseName) == "string" and baseName or ""):lower()
    if zoneChannelID == 1 or name:find("^general") then
        return "GENERAL"
    elseif zoneChannelID == 2 or zoneChannelID == 42 or zoneChannelID == 46 or name:find("trade", 1, true) then
        -- 42 and 46 are this client's extra trade channels (/4 and /5)
        return "TRADE"
    elseif zoneChannelID == 22 or name:find("^localdefense") then
        return "DEFENSE"
    elseif zoneChannelID == 26 or name:find("^lookingforgroup") then
        return "LFG"
    end
    return "OTHER"
end

local function environment(sender, message, class, level)
    local subzone = GetSubZoneText and GetSubZoneText()
    if ns.IsSecret(subzone) then subzone = nil end
    return {
        db = ns.db,
        myCity = ns.MyCity(),
        myTown = ns.MageCalls and ns.MageCalls.PickupTown(true),
        myZone = ns.MyZone(),
        mySubzone = subzone,
        destEnabled = ns.DestEnabled,
        sender = sender and (sender:match("^([^%-]+)") or sender), -- the block list is keyed by short name, realm or not
        message = message,
        class = class,
        level = level,
    }
end

-- The food and water order in a line from someone who isn't a customer, or
-- nil. A whisper, /say or a portal request needs only the item word, other
-- public chat a buy word too; nothing from a seller, a blocked line or one
-- with an ignored word; and a mage not known to be under 40 needs the buy word
-- outside whispers ("water" in /say is them talking about their own).
local function readOrder(text, src, isRequest, code, class, mage)
    if not ns.db.orders or code == "seller" or code == "blocked" or mage == "seller"
        or ns.Match.ListIn(ns.db.blockedWords, text) then
        return nil
    end
    local strict = class == "MAGE" and src ~= "WHISPER" and mage ~= "buyer"
    return ns.Match.ParseOrder(text, (isRequest or src == "WHISPER" or src == "SAY") and not strict)
end

-- The best level of food or water up to `wanted` you can hand over: your best
-- full stack to sell at or under it (what Fill would give), or the best rank you
-- know at or under it. nil when the game can't say which ranks you know.
local function bestLevel(kind, wanted)
    local best = stacksFor(kind, wanted)[1]
    best = best and best.level or 0
    for _, row in ipairs(Shop.RANKS) do
        if row[3] == kind and row[5] <= wanted then
            local known = ns.SpellKnownByID(row[4])
            if known == nil then
                return nil
            end
            if known then
                best = math.max(best, row[5])
            end
        end
    end
    return best
end

-- An order for a level you can't supply yet (level 55 water at 57 with rank 6):
-- nil when you can supply every kind it asks for at that level, else the note.
local function orderOutOfReach(name, order)
    local wanted, can, best1, top, levels = {}, {}, nil, 0, {}
    for _, kind in ipairs(ORDER_KINDS) do
        local level = order[kind] and ns.Match.OrderLevel(order, kind)
        local best = level and bestLevel(kind, level)
        if best and best < level then
            wanted[#wanted + 1] = "level " .. level .. " " .. kind
            levels[#levels + 1] = level
            best1, top = best1 or best, math.max(top, best)
            can[#can + 1] = best > 0 and ("level " .. best .. " " .. kind) or ("no " .. kind)
        end
    end
    if #wanted == 0 then
        return nil
    end
    local reach = "you can make " .. table.concat(can, " and ") -- "level 45 water and level 45 food"
    if top == 0 then
        reach = "you can't make any yet"
    elseif #can == 1 then -- "up to level 45"
        reach = "you can make up to level " .. best1
    end
    if levels[2] == levels[1] then -- one level for both: "level 55 water and food"
        wanted = { "level " .. levels[1] .. " " .. table.concat({ "water", "food" }, " and ") }
    end
    return string.format("%s wants %s; %s.", name, table.concat(wanted, " and "), reach)
end

-- /wooty test water [line]: what the food and water level check would do with
-- a buyer's line ("WTB 55 WATER" by default). Reads your bags and known ranks
-- only; nothing is sent, invited or added to the bar.
function Shop.TestOrder(text)
    text = (text and text ~= "") and text or "WTB 55 WATER"
    local order = ns.Match.ParseOrder(text, true)
    if not order then
        ns.Print("Test: \"" .. text .. "\" isn't read as a food or water order.")
        return
    end
    local parts = {}
    for _, kind in ipairs(ORDER_KINDS) do
        if order[kind] then
            local level = ns.Match.OrderLevel(order, kind)
            parts[#parts + 1] = order[kind] .. " stack" .. (order[kind] == 1 and "" or "s") .. " of "
                .. (level and ("level " .. level .. " ") or "") .. kind
        end
    end
    local note = orderOutOfReach("A buyer", order)
    ns.Print("Test: \"" .. text .. "\" reads as " .. table.concat(parts, " and ") .. ".")
    if note then
        ns.Print("Test: " .. note .. " They'd get an order row on the bar and no invite.")
    else
        ns.Print("Test: the level check passes (no level asked, or you can make it), so it wouldn't stop an invite."
            .. " Whether they're invited still depends on \"Invite food and water buyers\" and your other settings.")
    end
    ns.Print("Test only: nothing was sent, invited or added.")
end

local levelNotes = {} -- per buyer, the last out-of-reach note and when: each order is noted once

-- An order that says where they are ("wtb water in uc") and it isn't here,
-- with "Skip people who say they're somewhere else" on (2.4.5). Read by the
-- portal check itself (Match.Decide's "origin"), so city names, towns and
-- districts count as they do for a portal request.
local function orderElsewhere(origin, name, text)
    if not origin or not ns.db.skipOtherOrigin then
        return false
    end
    local env = environment(name, text)
    env.db = { skipOtherOrigin = true } -- only the place check: a plain request as far as the rest goes
    local _, code = ns.Match.Decide({ service = true, intent = true, origin = origin }, "WHISPER", env)
    return code == "origin"
end

-- One local for the helpers below, as this file is near Lua's limit of 200.
local waterBuyer = {}

-- Whether you're in this city or town now, by any way the game tells.
function Shop.InCity(city)
    local town = ns.MageCalls and ns.MageCalls.PickupTown(true) or ""
    return city == ns.MyCity() or town:find(city, 1, true) == 1 -- "Theramore", in Theramore Isle
        or ns.MageCalls and ns.MageCalls.AtDestination(city, town) or false
end

-- Where a food or water order's buyer is when they only name a city ("wtb mage
-- water org", 2.7.1), or nil. loose: as Match.ParseOrder's.
function Shop.OrderPlace(parsed, text, loose)
    local city = ns.db.orders and ns.Match.OrderCity(parsed, UnitFactionGroup("player"), text)
    return city and ns.Match.ParseOrder(text, loose) and city or nil
end

-- Where an order's buyer says they are, for orderElsewhere; nil when it's here
-- or they didn't say.
function waterBuyer.origin(parsed, text)
    local place = Shop.OrderPlace(parsed, text, true)
    if place then return not Shop.InCity(place) and place or nil end
    return parsed.origin
end

-- Your always-invite phrase in a line; the group's own chat never counts (Match.Decide)
function waterBuyer.always(text, src)
    return (src == "WHISPER" or not closeChat(src)) and ns.Match.ListIn(ns.db.alwaysPhrases, text)
end

-- Whether a portal request is really a water order from the city you're both in
-- ("wtb water uc" whispered in Undercity): invited all the same, for water.
function Shop.WaterHere(parsed, text, src)
    local place = not parsed.service and not waterBuyer.always(text, src) and Shop.OrderPlace(parsed, text, true)
    return place and Shop.InCity(place) or nil
end

-- A line in the group's chat that only lists food or water and a portal
-- ("water and a port", "port, 2 stacks water") is read as the same line with a
-- "pls", which was always taken as asking for both (2.8.1). Any other word
-- ("no port, just water", "thanks for the port, water?") leaves the line as it is.
do
    local LIST = {}
    for word in ([[port ports portal portals tele teleport tp prt water waters drink drinks food foods bread breads
        muffin muffins roll rolls sweet cinnamon conjured crystal mage lvl level lv stack stacks x of
        a an some one two three four five six more another and n plus then also too first both
        hi hey hello yo yes yeah yep ok okay sure]]):gmatch("%S+") do LIST[word] = true end
    function waterBuyer.partyLine(text)
        local shown = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|H.-|h(.-)|h", "%1"):gsub("|r", "") -- item links
        if shown:find("[\195-\225\227-\244]") then return text end -- letters outside English: not read here
        for word in shown:lower():gmatch("%a+") do
            if not LIST[word] then return text end
        end
        return ns.Match.Parse(text, true).service and ns.Match.ParseOrder(text, true) and text .. " pls" or text
    end
end

-- Buyers who asked for a portal, for the session: a portal word, or a portal
-- request that isn't itself just a food or water order ("inv for water pls";
-- "wtb water uc" in Undercity; "wtb water 50 silv"). A food and water buyer who
-- did, at any time, gets the portal messages after their tip, as before 2.7.1
-- (completeTrade).
waterBuyer.asked = {} -- [history key] = time() of the last such line

-- Whether someone is here for food or water only (2.8.2): the one place that
-- decides it for their row, its tooltip and the right-click, from what their
-- ticket holds. They've ordered some, have no city, and nothing they've said
-- names a portal. In doubt they may want one, so the row says "where to?".
-- Invites, whispers and sales don't use it: those go by ticket.forOrder.
function Shop.GoodsOnly(ticket)
    if ticket.orderOnly then return true end
    return not (ticket.dest or ticket.call or ticket.portalSaid) and (ticket.forOrder or ticket.order or ticket.filled) and true or false
end

local PORTAL_FOR = 600 -- seconds a portal asked for before they had a ticket still counts
waterBuyer.portalAt = {} -- [history key] = when they last named a portal
function Shop.ForgetPortal(address) waterBuyer.portalAt[historyKey(address)] = nil end
function Shop.SaidPortal(address)
    local at = waterBuyer.portalAt[historyKey(address)]
    return at ~= nil and time() - at < PORTAL_FOR or nil
end

-- "no port, just water", "don't need a portal", "water instead of a port", or
-- "just water" on its own. Not "no port yet?", nor "just some water too".
do
    local function set(words)
        local out = {}
        for word in words:gmatch("%S+") do out[word] = true end
        return out
    end
    local PORTAL, NEGATES = set("port ports portal portals tele teleport tp"), set("no not without instead dont")
    local BETWEEN, UNSURE = set("a an the any of for need want"), set("yet still too also and plus another more")
    function waterBuyer.takesBack(parsed, text)
        if text:find("?", 1, true) then return false end
        local negated, denied, only = false, false, false
        for word in text:lower():gsub("\226\128\153", ""):gsub("'", ""):gsub("[,.;:!]", " , "):gmatch("%S+") do
            if UNSURE[word] then return false end
            if PORTAL[word] and negated then denied = true end
            only = only or word == "just" or word == "only"
            negated = NEGATES[word] or negated and BETWEEN[word] or false -- "no, port please" doesn't
        end
        if parsed.service then return denied end
        return only and ns.Match.ParseOrder(text, true) ~= nil
    end
end

-- Every line read from someone, before anything is made of it.
function waterBuyer.hear(history, entry, parsed, text, src, asks)
    local said
    if waterBuyer.takesBack(parsed, text) then said = false
    elseif parsed.service or parsed.pickupOnly or asks and (parsed.dest or not parsed.invite or waterBuyer.always(text, src)) then said = true
    else return end -- a bare "inv pls" names nothing
    waterBuyer.portalAt[history] = said and time() or nil
    if entry and (entry.portalSaid or false) ~= said then
        entry.portalSaid = said or nil
        refreshUI()
    end
end

-- What someone asked for in the last ASK_FOR seconds, by history key, so that
-- inviting them back keeps it (Shop.InvitedInGroup, 2.9.1). Nothing else reads it.
-- { at = when they last asked for a portal, portal, dest, destAt, src, message,
-- order, orderAt, orderSrc, waterAt, foodAt, n = lines so far }. The newest line
-- counts, as it does on a customer's row.
Shop.wants = {}
function Shop.WantOrder(address, order, src)
    local history, now = historyKey(address), time()
    local want = Shop.wants[history] or {}
    Shop.wants[history] = want
    want.order = mergeOrder(Shop.WantedOrder(want) or order, order) -- a copy, whatever becomes of their row
    want.orderAt, want.orderSrc, want.n = now, src, (want.n or 0) + 1
    want.waterAt, want.foodAt = order.water and now or want.waterAt, order.food and now or want.foodAt
end
-- What they ordered in the last ASK_FOR seconds and haven't had, each kind by its own time, or nil.
function Shop.WantedOrder(want)
    local order = want.order
    if not order then return nil end
    for _, kind in ipairs(ORDER_KINDS) do
        if order[kind] and time() - (want[kind .. "At"] or 0) > ASK_FOR then order[kind] = nil end
    end
    want.order = (order.water or order.food) and ns.Match.FinishOrder(order) or nil
    return want.order
end
function Shop.WantFilled(entry, kind, left)
    local want = Shop.wants[historyKey(entry.fullName or entry.name)]
    if want and want.order and want.order[kind] then
        want.order[kind] = left
        want.order = (want.order.water or want.order.food) and ns.Match.FinishOrder(want.order) or nil
    end
end
-- Their visit is over and they've had what they asked for. Food or water they ordered after
-- their last tip or filled order, and didn't get, still counts (2.10.0).
function Shop.Served(ticket)
    local history, since = historyKey(ticket.fullName or ticket.name), ticket.tradedAt
    local want = Shop.wants[history]
    if want and since and want.order and (want.at or 0) <= since then
        for _, kind in ipairs(ORDER_KINDS) do
            if (want[kind .. "At"] or 0) <= since then want.order[kind] = nil end
        end
        want.at, want.portal, want.dest = nil, nil, nil
        if Shop.WantedOrder(want) then return end
    end
    Shop.wants[history] = nil
end
function waterBuyer.want(history, parsed, text, src, asks)
    if ns.Match.ListIn(ns.db.blockedWords, text) then return end
    local want = Shop.wants[history]
    if waterBuyer.takesBack(parsed, text) then
        if want then want.at, want.portal, want.dest, want.n = nil, nil, nil, (want.n or 0) + 1 end
    elseif asks and not Shop.WaterHere(parsed, text, src) then
        want = want or {}
        Shop.wants[history] = want
        if want.at and time() - want.at > ASK_FOR then want.portal, want.dest = nil, nil end
        want.at, want.src, want.message, want.n = time(), src, text, (want.n or 0) + 1
        want.portal = want.portal or parsed.service or parsed.dest ~= nil or waterBuyer.always(text, src) and true or nil
        if parsed.dest or parsed.placeDest or parsed.unknownDest then -- a city you don't sell, or are in: none
            want.dest, want.destAt = parsed.dest and ns.DestEnabled(parsed.dest) and parsed.dest ~= ns.MyCity() and parsed.dest or nil, time()
        end
    end
end
function Shop.AskedPortal(entry)
    return entry and waterBuyer.asked[historyKey(entry.fullName or entry.name)] or false
end
function Shop.NoteAsk(history, src, name, text, parsed, isRequest)
    local asks = parsed.service or isRequest and waterBuyer.always(text, src)
    if not asks then
        local plain, prices = text, 0 -- "50 silv", "a few silv": silver, not Silvermoon; but "silv pls" and "to silv" are
        local low = text:lower()
        if not (parsed.bare and not low:find("%d") and not low:find("%f[%a]a%s+silv")) and not low:find("%f[%a]to%s+silv%f[%A]") then
            plain, prices = text:gsub("%f[%a][Ss][Ii][Ll][Vv]%f[%A]", "silver")
        end
        if prices > 0 then
            parsed = ns.Match.Parse(plain, closeChat(src))
            isRequest = select(4, ns.Match.Decide(parsed, src, environment(name, plain)))
        end
        asks = isRequest
        local order = asks and ns.Match.ParseOrder(plain, true)
        if order then -- another city than here: "wtb water uc or org pls"
            asks = ns.Match.OtherCity(parsed, UnitFactionGroup("player"), Shop.InCity)
        elseif asks and parsed.dest and not parsed.invite then -- "is 50s ok?", with "50s" as your name for a city
            asks = not ns.Match.OnlyOrdinaryNames(parsed)
        end
    end
    if asks then waterBuyer.asked[history] = time() end
    return asks
end

-- Whether they've said what they want lately, or you've picked their city: a
-- food or water order, a where? row, or, in the last ASK_FOR seconds, a portal or
-- food or water asked for, whatever became of it. Then a short reply or a request to join is left to you (2.9.0).
function Shop.HasAsked(sender)
    local entry, asked, row = entryFor(sender), waterBuyer.asked[historyKey(sender)], ns.Pst.rows[peerKey(sender)]
    local ordered = Shop.ordered[historyKey(sender)]
    return entry ~= nil and entry.order ~= nil or ordered ~= nil and time() - ordered <= ASK_FOR or Shop.HeldFor(sender) ~= nil or row ~= nil and row.dest ~= nil
        or asked ~= nil and time() - asked <= ASK_FOR
end

-- Settings, "Invite food and water buyers": someone who orders food or water
-- without asking for a portal is invited as a portal buyer would be, with the
-- same skipped classes, cooldown and room (runes aside: water needs none). No
-- room, people waiting, somewhere else, or an invite the game didn't send:
-- false, and they get the order row as before. Returns the ticket.
local function inviteForOrder(name, sender, class, src, text, order, mage, origin)
    local history = historyKey(sender)
    if not ns.db.inviteOrders or (class and ns.db.skipClasses[class] and mage ~= "buyer") or Shop.HeldOff(sender)
        or busyLine.invitedRecently(history) or ns.queue[1] then
        return nil
    end
    local room, code = Shop.RoomFor(0)
    if not room and code ~= "norunes" then
        return nil
    end
    -- the whole order their ticket would carry: one they already have a row for, and this
    local pending = ns.orders[name]
    local note = orderOutOfReach(name, mergeOrder(pending and pending.order, order))
    if note then -- they'd join for nothing: the order row instead, and a note for you
        local last = levelNotes[history]
        if not (last and last.note == note and time() - last.at < ORDER_FOR.WHISPER) then
            ns.Print(note)
        end
        levelNotes[history] = { note = note, at = time() }
        return nil
    end
    if orderElsewhere(origin, name, text) then -- after the level note, which still shows (2.4.5)
        return nil
    end
    local ticket = invite({ name = name, fullName = sender, class = class, src = src, message = text })
    if ticket then
        ticket.forOrder = true -- no "where are you headed?" when they join
        ns.Stats.Activity(name, src, text, "invited for food and water")
        takeOrder(ticket, order, src)
    end
    return ticket
end

-- For /wooty test: what an order in this chat gets when nobody is invited for
-- it; true after it when Wooty doesn't read that chat.
function waterBuyer.rowWords(src)
    if not ns.db.channels[src] then
        return "Wooty isn't listening to that chat (Settings > Targeting), so nothing happens.", true
    end
    local rows = 0
    for _ in pairs(ns.orders) do rows = rows + 1 end
    return rows < ORDERS_MAX and "an order row, no invite." or "no invite, and no order row, as you have " .. rows .. " already."
end

-- For /wooty test: whether "Invite food and water buyers" would invite this
-- order (not a portal request), and the words that say so.
function waterBuyer.fate(src, origin, message, class, mage, order)
    local row, unread = waterBuyer.rowWords(src)
    if unread then
        return false, " " .. row
    elseif not ns.db.inviteOrders then
        return false, ""
    elseif orderElsewhere(origin, "Test", message) then
        return false, " They're in " .. origin .. ", not here: " .. row
    elseif class and ns.db.skipClasses[class] and mage ~= "buyer" then
        return false, " You skip that class: " .. row
    elseif orderOutOfReach("A buyer", order) then
        return false, " You can't make that level yet: " .. row
    end
    local room, code, says = Shop.RoomFor(0)
    if not room and code ~= "norunes" or ns.queue[1] then
        return false, " Right now " .. (ns.queue[1] and "others are waiting" or says) .. ": " .. row
    end
    return true, " Food and water buyers are invited while there's room."
end

-- For /wooty test: whether the line gets an invite, why, the order in it, the
-- city an order's buyer is in, and what becomes of an order.
function waterBuyer.verdict(parsed, message, src, class, level)
    local invite, code, reason, isRequest = ns.Match.Decide(parsed, src, environment("Test", message, class, level))
    local mage = ns.Match.MageVerdict(parsed, src, class, level)
    local order = readOrder(message, src, isRequest, code, class, mage)
    if not order then return invite, reason, nil, nil, "" end
    local place = (not isRequest or Shop.WaterHere(parsed, message, src)) and Shop.OrderPlace(parsed, message, true) or nil
    if not isRequest then
        local invited, what = waterBuyer.fate(src, waterBuyer.origin(parsed, message), message, class, mage, order)
        return invited, invited and "a food and water order" or reason, order, place, what
    elseif not place then
        return invite, reason, order, nil, ""
    end
    -- "wtb water uc" whispered in Undercity: 2.7.0's decision, for water
    local row, unread = waterBuyer.rowWords(src)
    if invite and not unread and not (class and ns.db.skipClasses[class] and mage ~= "buyer") then
        return true, reason, order, place, " Invited for it while there's room and you have runes."
    end
    return false, "a food and water order from your own city", order, place, " From your own city: " .. row
end

-- Runs a message through the matcher without inviting anyone: /wp test <text>.
-- With a player targeted, as if they had said it (their class and level).
function Shop.Explain(message, src)
    local class, level, as = nil, nil, ""
    if UnitExists and UnitExists("target") and UnitIsPlayer and UnitIsPlayer("target")
        and not UnitIsUnit("target", "player") and UnitClass then
        local _, token = UnitClass("target")
        class = not ns.IsSecret(token) and type(token) == "string" and token or nil
        level = knownLevel(UnitLevel and UnitLevel("target"))
        as = string.format(" (as your target: %s %s)", level and ("level " .. level) or "unknown level",
            (class or "unknown class"):lower())
    end
    local parsed = ns.Match.Parse(message, closeChat(src))
    local invite, reason, order, place, what = waterBuyer.verdict(parsed, message, src, class, level)
    if what ~= "" and not shopIntake() then what = what .. " Your shop is closed now, so that's for when it's open." end
    ns.Print(string.format("As %s%s: %s (%s). Destination: %s. They are in: %s.", src, as,
        invite and "|cff40ff40would invite|r" or "|cffff8040would skip|r", reason, not place and parsed.dest or "not given",
        place or parsed.origin or "not said"))
    local short, clear = ns.Pst.IsReply(message)
    if src == "WHISPER" and short and not invite and ns.db.channels.WHISPER and not ns.Match.ListIn(ns.db.blockedWords, message) then -- a short reply (2.9.0)
        ns.Print("As WHISPER, within 5 minutes of your advert or yell: " .. (clear and ns.db.pstInvite and not ns.db.requireDestination
            and "invited automatically if there's room, or a row with an Invite button." or ns.db.pstRows
            and "a row with an Invite button, no automatic invite." or "nothing, as those rows are turned off."))
    end
    if order then
        ns.Print("As " .. src .. ": an order for " .. Shop.OrderText(order) .. "." .. what)
    end
    -- your keywords (1.2.0): say which are in the line, and whether they decided it
    local mine = ns.Match.CustomWordsIn(message)
    local always = ns.Match.ListIn(ns.db.alwaysPhrases, message)
    if always then
        mine[#mine + 1] = always .. " (always invite)"
    end
    if #mine > 0 then
        local phrases = ns.db.alwaysPhrases
        ns.db.alwaysPhrases = ""
        ns.Match.SetCustom(nil)
        local fine, without = pcall(function()
            return (waterBuyer.verdict(ns.Match.Parse(message, closeChat(src)), message, src, class, level))
        end)
        ns.db.alwaysPhrases = phrases -- put back whatever happened
        ns.Match.SetCustom(ns.db)
        if not fine then
            error(without, 0)
        end
        ns.Print("As " .. src .. ": your keywords here: " .. table.concat(mine, ", ") .. ". "
            .. ((not without) ~= (not invite) and "They decided it: without them it " .. (without and "would invite." or "would skip.")
                or "Same result without them."))
    end
end

local function senderClass(guid)
    if guid and GetPlayerInfoByGUID and not ns.IsSecret(guid) then
        local ok, _, englishClass = pcall(GetPlayerInfoByGUID, guid)
        return ok and not ns.IsSecret(englishClass) and type(englishClass) == "string" and englishClass ~= "" and englishClass or nil
    end
end

Shop.SenderClass = senderClass

-- Every class the game has told Wooty since login: any chat line it hears, even
-- with the shop closed, a request to join, the group, the Who list. Only read
-- for someone who invites you while you're in a group (2.9.1).
Shop.classSeen = {} -- [peerKey] = class
-- "Mage", in the client's language, as the game's own word for the class, or nil.
function Shop.ClassToken(word)
    if ns.IsSecret(word) or type(word) ~= "string" then return nil end
    for _, names in ipairs({ LOCALIZED_CLASS_NAMES_MALE or {}, LOCALIZED_CLASS_NAMES_FEMALE or {} }) do
        for token, name in pairs(names) do
            if name == word then return token end
        end
    end
    local token = word:upper()
    return (MANA_CLASSES[token] or token == "WARRIOR" or token == "ROGUE") and token or nil
end
-- The class with this number (a Battle.net friend's character), or nil.
function Shop.ClassByID(id)
    if ns.IsSecret(id) or type(id) ~= "number" or not (C_CreatureInfo and C_CreatureInfo.GetClassInfo) then return nil end
    local ok, info = pcall(C_CreatureInfo.GetClassInfo, id)
    local class = ok and type(info) == "table" and info.classFile
    return not ns.IsSecret(class) and type(class) == "string" and class ~= "" and class or nil
end
function Shop.NoteClass(address, guid, class)
    if ns.IsSecret(address, class) or type(address) ~= "string" or address == "" then return end
    local key = peerKey(address)
    if not Shop.classSeen[key] then
        class = class or senderClass(guid)
        if type(class) == "string" and class ~= "" then Shop.classSeen[key] = class end
    end
end

-- Whether you skip any class, so that a player's matters.
function Shop.SkipsAny()
    for _, skipped in pairs(ns.db.skipClasses) do
        if skipped then return true end
    end
    return false
end

-- A visitor asks to spend their own scroll and may offer a tip in a second
-- whisper. Neither message is a sale. Scope the tip to that visitor and visit.
local landingVisits = {}
local function landingWhisper(key, text)
    local words = text:lower()
    if (words:find("scroll of liminal passage", 1, true) or words:find("|hitem:213548[:|]"))
        and (words:find("teleport to you", 1, true) or words:find("port to you", 1, true)
            or words:find("bring me to you", 1, true)) then
        local untilTime = GetTime() + 5
        landingVisits[key] = untilTime
        C_Timer.After(5, function()
            if landingVisits[key] == untilTime then landingVisits[key] = nil end
        end)
        return true
    end
    return landingVisits[key] and GetTime() < landingVisits[key]
        and words:find("happy to tip you a liminal scroll", 1, true) ~= nil
end

-- A line from a buyer who already has a ticket that would be a request on its
-- own: what the matcher would invite, judged by their class and level as known
-- now (a line that doesn't say where they are counts, as their ticket already
-- does); or, on a food and water ticket, a public order.
function busyLine.askedAgain(ticket, parsed, src, name, sender, text, guid)
    local class = senderClass(guid) or ticket.class
    local level = class == "MAGE" and Shop.LevelOf(sender) or nil
    local mage = ns.Match.MageVerdict(parsed, src, class, level)
    if class and ns.db.skipClasses[class] and mage ~= "buyer" then
        return false
    end
    local allow, code = ns.Match.Decide(parsed, src, environment(name, text, class, level))
    if allow or code == "unknown_origin" then
        return true
    end
    local order = ticket.forOrder and not ticket.named and ns.db.inviteOrders
        and readOrder(text, src, false, code, class, mage)
    return order and not orderOutOfReach(name, mergeOrder(ticket.order, order)) or false
end

function Shop.OnChat(event, text, sender, ...)
    local _, channelName, _, _, zoneChannelID, _, baseName, _, _, guid = ...
    local intake = shopIntake()
    if not intake and not ns.onCall then return end
    -- chat payloads are unreadable secret values during chat lockdown
    if ns.ChatLocked() or ns.IsSecret(text, sender) then
        return
    end
    if type(text) ~= "string" or type(sender) ~= "string" or ns.IsSecret(channelName, zoneChannelID, baseName) then
        return
    end

    -- the hidden WootyNet channel carries add-on data only; never read its chat
    if event == "CHAT_MSG_CHANNEL" and ns.Net.IsOurs(baseName, channelName) then
        return
    end
    -- players ask for portals in the community channel too; it has its own tick box
    local src = EVENT_SOURCE[event] or (ns.Channel.IsOurs(baseName, channelName) and "WOOTY")
        or channelSource(zoneChannelID, baseName or channelName)
    local name = rowName(sender)
    local key = peerKey(sender)
    local history = historyKey(sender)
    if key == peerKey(ns.Transport.UnitAddress("player")) then
        return
    end

    ns.Pst.Seen(key, guid)
    local ticket = ns.tickets[name] or Shop.Queued(name)
    if ns.onCall and event == "CHAT_MSG_CHANNEL" and #text <= 255 then
        local public = ns.Channel.RequestSource(zoneChannelID, baseName, channelName)
        if public and ns.db.channels[public] then ns.MageCalls.PublicPickup(text, sender, name) end
    end
    if not intake and (not ticket or ticket.src == "CALL" or Shop.IsBlocked(name)) then return end
    if src == "WHISPER" and landingWhisper(key, text) then return end
    if ticket and ticket.auto and not ticket.joined and ns.Match.ListIn(ns.db.blockedWords, text) then
        return -- let in automatically and not here yet: a line with an ignored word is still ignored (2.9.1)
    end
    local close = closeChat(src)
    local said = text -- as they typed it, for their row and the log
    if src == "PARTY" then text = waterBuyer.partyLine(text) end
    local parsed = ns.Match.Parse(text, close)
    if parsed.pickupOnly then -- a ride or portal wanted: not this shop's, but not only water either
        if ticket or ns.db.channels[src] then
            waterBuyer.asked[history] = time()
            waterBuyer.hear(history, ticket, parsed, text, src)
        end
        return
    end

    -- A customer we already have, or one on the waiting list: let a follow-up
    -- message set the destination, or order food and water (in any chat).
    if not ticket and notMine[key] == "removed" then
        return -- taken off the bar with the x while still in the group: not tracked again
    end
    if ticket then
        -- A hand invite starts without a known purchase. Preserve the buyer's
        -- request before a cast for someone else can suggest a destination.
        local wantedDest = parsed.dest and ns.DestEnabled(parsed.dest) and (parsed.destExplicit or not parsed.origin
            or parsed.routed and not (close or src == "SAY")) -- "wtb uc from tb" in public (2.8.3)
        local allow, _, _, isRequest = ns.Match.Decide(parsed, src, environment(name, text))
        -- a water buyer's "wtb water uc", from here or in public, is where they are, not a portal
        -- to there (2.7.1); from a portal customer it's a new destination, as before
        local unsaid = ticket.manual or ticket.pst -- invited without saying what for: by hand, or a short reply (2.8.0)
        local place = wantedDest and (ticket.forOrder or unsaid and not ticket.portalRequested)
            and not waterBuyer.always(text, src) and Shop.OrderPlace(parsed, text, true)
        if place and (Shop.InCity(place) or not (close or src == "SAY") and not isRequest) then
            wantedDest, ticket.named = false, true -- its invites go on as 2.7.0's did (roomForTicket)
        end
        waterBuyer.hear(history, ticket, parsed, text, src, Shop.NoteAsk(history, src, name, text, parsed, isRequest))
        waterBuyer.want(history, parsed, text, src, isRequest or wantedDest)
        if ticket.auto and not wantedDest and not ticket.travelled and waterBuyer.takesBack(parsed, text) then
            -- "water only pls", "no port, just water": no portal after all, whatever they said since they got in (2.9.0)
            ticket.portalRequested, ticket.dest, ticket.portal = nil, nil, nil
            ticket.forOrder = ticket.forOrder or ticket.order ~= nil or nil
            refreshUI()
        elseif (unsaid or ticket.forOrder) and (wantedDest or parsed.service and (allow or ticket.named)) then
            ticket.portalRequested, ticket.forOrder = true, nil
        end
        if wantedDest then
            if not ticket.call and ticket.dest ~= parsed.dest then
                ticket.dest = parsed.dest
                ns.Print(name .. " wants " .. parsed.dest .. ".")
                refreshUI()
            end
        end
        -- A city buyer still owns this ticket after switching modes. Their
        -- destination can change, but the closed shop cannot take new orders or retry invites.
        if not intake then return end
        local order = ns.db.orders and not Shop.IsBlocked(name) and ns.Match.ParseOrder(text, true)
        if order then
            if unsaid and not ticket.portalRequested then
                ticket.forOrder = true
                ticket.dest, ticket.portal = nil, nil -- a previously open portal was only inferred
            end
            if not ticket.order then ticket.orderText = said end
            takeOrder(ticket, order, src)
        end
        -- a whisper, or a new request in any chat (2.2.4), from a buyer stuck in a
        -- group: they may have left it, so try again now, unless an invite went to
        -- them in the last WHISPER_RETRY seconds or they've had them all
        -- (tried too: an invite the game refused counts for the 5 s)
        local busy = ticket.busy
        if src == "WHISPER" then -- told why their invites bounce, too (2.2.4), now if they're already in a group
            ticket.whispered = true
            if busy and busy.on and canRetry(ticket) then busyLine.tell(ticket) end
        end
        if busy and busy.on and roomForTicket(ticket) and not Shop.IsBlocked(name)
            and time() - math.max(ns.recentInvites[history] or 0, ns.lastTry[history] or 0) >= WHISPER_RETRY and canRetry(ticket)
            and (src == "WHISPER" or busyLine.askedAgain(ticket, parsed, src, name, sender, text, guid)) then
            if ns.db.turnInvites and DeclineGroup and invitedByThem(sender) then
                declineInvite() -- their own invite to you is still up (left alone earlier, e.g. no runes then)
            end
            retry(ticket, time())
        end
        return
    end
    -- In your group without a ticket (someone else's group, or there before
    -- you led): only a portal word or a city, whispered or in the group's
    -- chat, can make them a customer, and no invite is needed for it.
    local unit = close and findUnit(sender)
    local member = unit or notMine[key] == true
    if member then
        if not (close and (src == "PARTY" or ns.db.channels.WHISPER) and (parsed.service or parsed.dest)) then
            return -- anywhere else, or nothing about a portal: as before
        end
    elseif src == "PARTY" or not ns.db.channels[src] then
        return
    end

    -- another mage: their level says whether they sell or buy (Match.MageVerdict)
    local class = senderClass(guid)
    if not class and unit then -- the guid may not say yet; the group shows it
        local _, token = UnitClass(unit)
        class = not ns.IsSecret(token) and type(token) == "string" and token or nil
    end
    local level = class == "MAGE" and Shop.LevelOf(sender) or nil
    local mage = ns.Match.MageVerdict(parsed, src, class, level)
    local allow, code, reason, isRequest = ns.Match.Decide(parsed, src, environment(name, text, class, level))
    local asks = Shop.NoteAsk(history, src, name, text, parsed, isRequest)
    waterBuyer.hear(history, nil, parsed, text, src, asks)
    if not whereHere[name] then waterBuyer.want(history, parsed, text, src, isRequest) end -- a where? row's line read again isn't new
    if isRequest then ns.Pst.Drop(sender) end -- a real request now: its short reply's row goes
    -- just "pst" after your advert: from here on it's a whispered "inv" (2.9.0). Only a row when you need a
    -- destination, they've said what they want (Shop.HasAsked), you can't invite them right now (no room, others
    -- waiting, no runes: never the waiting list), or while the game can't say whether they're a class you skip.
    local short, again = src == "WHISPER" and not member and not isRequest and ns.Pst.Invites(text), nil
    if short then
        class = ns.Pst.ClassOf(key)
        allow, code, reason = ns.Match.Decide({ service = true }, src, environment(name, text, class))
        if allow and Shop.HasAsked(sender) then
            allow = false
        elseif allow and Shop.BackTried(history) then -- just invited for inviting you: never a second one for "pst" (2.9.1)
            allow, ns.heldOff[history] = false, nil
        elseif allow and not class and Shop.SkipsAny() then
            allow, again = false, { n = 3 + select("#", ...), event, text, sender, ... }
        elseif allow and (not Shop.RoomFor() or ns.queue[1]) then
            allow = false
            if not Shop.CanPort() then runesOut(name) end
        end
        short, isRequest = allow, allow
    end
    if code == "unknown_origin" and not member then
        if whereHere[name] then
            allow, code, reason = true, "invite", "invite" -- their /who put them here
        elseif ns.db.whereRows and holdWhere(name, sender, class, src, text, parsed.dest,
                { n = select("#", event, text, sender, ...), event, text, sender, ... }) then
            -- held; with every row taken it's skipped as usual below. Food or water
            -- in the same line is an order row, as when it's skipped: it joins
            -- their ticket if the /who invites them, or stays on its own
            local order = not Shop.IsBlocked(name) and readOrder(text, src, true, code, class, mage)
            if order then orderRow(name, sender, class, src, text, order, true) end
            return
        end
    end
    if not isRequest then
        if member then
            return -- the group's own talk ("the portal is up"), or a seller: nothing to do
        end
        -- no portal wanted, but maybe food or water
        local order = not Shop.IsBlocked(name) and readOrder(text, src, false, code, class, mage)
        if order and not inviteForOrder(name, sender, class, src, text, order, mage, waterBuyer.origin(parsed, text)) then
            orderRow(name, sender, class, src, text, order)
        end
        if order then
            ns.Pst.Drop(sender) -- a real request now
        elseif src == "WHISPER" then
            ns.Pst.Hear(name, sender, text, guid, again)
        end
        return
    end

    -- buyer: a mage under 40, whom the class tick doesn't skip (here or in Shop.OnPartyInvite)
    local waterHere = isRequest and readOrder(text, src, true, code, class, mage) and Shop.WaterHere(parsed, text, src) or nil
    local entry = { name = name, fullName = sender, class = class, dest = not waterHere and parsed.dest or nil,
                    forOrder = waterHere, named = waterHere, src = src, message = text,
                    at = time(), buyer = mage == "buyer" or nil }
    if short then entry.pst, entry.auto = true, true end -- they haven't said what for; one invite, no repeats
    if allow and not member and not short then -- a request the matcher would invite, should they invite you next (Shop.OnPartyInvite)
        ns.recentAsk[history] = entry
    end

    local behind -- there was room, but others are waiting: to the end of the list, which then invites its first
    if allow and src == "WHISPER" then -- a fresh whisper is a fresh ask: an earlier no or no-show is forgiven
        ns.heldOff[history] = nil
        if ns.busyClosed[history] ~= ns.recentInvites[history] then -- after a busy close the 5 s still applies
            ns.recentInvites[history] = nil
        end
    end
    if allow then
        if class and ns.db.skipClasses[class] and not entry.buyer then
            allow, code, reason = false, "class", "you skip that class (" .. class:lower() .. ")"
        elseif member then
            -- in your group already: no invite goes out, so no cooldown, room or waiting list
        elseif Shop.HeldOff(sender) then
            allow, code, reason = false, "cooldown", "they said no or never came a few minutes ago"
        elseif busyLine.invitedRecently(history) then
            allow, code, reason = false, "cooldown", "invited them a moment ago"
        else
            -- with people waiting, unanswered invites count as taken too, and a
            -- request with room still goes to the end of the list: nobody jumps it
            local room, why, says = Shop.RoomFor(ns.queue[1] and Shop.Pending() or 0)
            if not room then
                allow, code, reason = false, why, says
                if why == "norunes" then
                    runesOut(name)
                end
            elseif ns.queue[1] then
                allow, code, reason = false, "full", "others are waiting before them"
                behind = true
            end
        end
    end

    local waiting = not allow and code == "full" and enqueue(entry)
    -- they invited you, then asked: their invite is still up, so it's declined
    -- before they're invited or listed, as Shop.OnPartyInvite does
    local declined = not member and (allow or waiting) and ns.db.turnInvites and DeclineGroup and invitedByThem(sender)
    if declined then
        declineInvite()
    end
    local request = { src = src, o = parsed.origin, d = parsed.dest, r = code, n = name, c = class }
    ns.Stats.Request(request)
    if whereHere[name] then whereHere[name] = "counted" end -- a where? row's request, counted now
    local activity = ns.Stats.Activity(name, src, said, allow and (member and "added: already in your group" or "invited")
        or waiting and ("waiting list (" .. reason .. ")") or ("skipped: " .. reason))
    if waiting and behind then
        Shop.DrainQueue() -- the free spot goes to whoever is first in line
        if ns.tickets[name] or not Shop.Queued(name) then
            waiting = false -- they were first: invited from the list just now, or the game refused that invite
        end
    end

    -- food or water in the same line as a portal request: the item word is enough.
    -- Not when a where? row's request is read again: its order row was made when
    -- it was held, and what's left of it now (filled or changed since) comes along
    local order = not whereHere[name] and readOrder(text, src, true, code, class, mage)
    if member then -- on the bar now, or nothing at all: no invite, waiting list or order row
        if allow then
            notMine[key] = nil
            local ticket = Shop.NewTicket(name, { fullName = sender, class = class, dest = entry.dest, src = src,
                                                  message = said, manual = true, portalRequested = not waterHere, forOrder = waterHere,
                                                  named = waterHere }) -- counted as a hand invite
            ticket.unit = unit
            ns.Print(name .. " is in your group and wants " .. (waterHere and "food or water" or parsed.dest or "a portal") .. ". Added to the bar.")
            onJoined(ticket, unit)
            if order then
                takeOrder(ticket, order, src)
            end
            refreshUI()
        end
    elseif allow or ns.tickets[name] then
        local ticket = allow and invite(entry) or ns.tickets[name]
        if allow and not ticket then -- the game didn't send the invite: the records say so
            request.r = "refused"
            if activity then
                activity.r = "skipped: the game didn't send the invite"
            end
            if order then
                orderRow(name, sender, class, src, text, order) -- they can still have food and water
            end
        elseif order and ticket then
            takeOrder(ticket, order, src)
        end
    elseif waiting then
        if src == "WHISPER" and ns.db.send.queued then -- nothing to people who asked in public
            pcall(tell, name, sender, ns.Format(ns.db.messages.queued, { name = name, destination = entry.dest }))
        end
        if order then
            takeOrder(waiting, order, src)
        end
    elseif order then
        orderRow(name, sender, class, src, text, order) -- no portal for now, but they can have food and water
    elseif short then
        ns.Pst.Hear(name, sender, text, guid) -- can't be invited now (no runes, say): a row, for when you can
    end
    if declined then -- said after the invite was tried, so it says what happened
        ns.Print(name .. " invited you, then asked for a portal. Declined their invite, and "
            .. (ns.tickets[name] and "invited them instead." or Shop.Queued(name) and "they're on the waiting list."
                or "the game didn't send yours."))
    end
end

---------------------------------------------------------------------------
-- Whether a click on a short reply's row may still reach them, checked at the
-- click itself: the row is theirs, you're taking customers, and they aren't
-- blocked, skipped, in your group or in the wait after a no. If not, the row goes.
---------------------------------------------------------------------------
function Shop.PstState(entry) -- true, "paused" or "gone"; changes nothing
    if ns.Pst.rows[peerKey(entry.fullName)] ~= entry then return "gone" end
    return not shopIntake() and "paused" or (not ns.Pst.Allowed(entry) or findUnit(entry.fullName)) and "gone" or true
end
function Shop.PstReady(entry)
    local state = Shop.PstState(entry)
    if state == "paused" then
        ns.Print("Your shop isn't taking new customers right now, so nothing was sent to " .. entry.name .. ".")
    elseif state == "gone" and ns.Pst.rows[peerKey(entry.fullName)] == entry then
        ns.Pst.Drop(entry.fullName)
    end
    return state == true
end

-- Whether this is still a customer's, a waiting buyer's or a short reply's own row.
function Shop.OnBar(entry)
    return ns.tickets[entry.name] == entry or Shop.Queued(entry.name) == entry
        or entry.fullName ~= nil and ns.Pst.rows[peerKey(entry.fullName)] == entry
end

---------------------------------------------------------------------------
-- The Invite button on a short reply's row (Pst.lua), inside the click: the
-- usual rules, with every reason said, as you asked for it. With no room or
-- people waiting they go on the waiting list; if they can't, the row stays.
---------------------------------------------------------------------------
function Shop.InvitePst(entry)
    local address = entry.fullName
    if not Shop.PstReady(entry) then return end
    entry.name = rowName(address) -- a namesake may have taken the short name since
    local room, code, says = Shop.RoomFor(ns.queue[1] and Shop.Pending() or 0)
    if code == "norunes" then
        ns.Print("Out of Rune of Portals, so " .. entry.name .. " wasn't invited. Buy more, then click Invite again." .. Shop.RUNES_FREE_HINT)
        return
    elseif not room and code ~= "full" then
        ns.Print(entry.name .. " wasn't invited: " .. says .. ".")
        return
    end
    local waiting = (not room or ns.queue[1]) and enqueue(entry)
    if not waiting and (not room or ns.queue[1]) then
        ns.Print(entry.name .. " wasn't invited: " .. (says or "others are waiting before them") .. ", and the waiting list is full.")
        return
    end
    if ns.db.turnInvites and DeclineGroup and invitedByThem(address) then declineInvite() end
    if not waiting then
        if invite(entry) then ns.Stats.Activity(entry.name, "WHISPER", entry.message, "invited from the Invite button") end
        return
    end
    entry.movedTo = waiting
    ns.Stats.Activity(entry.name, "WHISPER", entry.message, "waiting list (Invite button)")
    if room then Shop.DrainQueue() end -- the free spot goes to whoever is first in line
    if Shop.Queued(entry.name) and ns.db.send.queued then
        pcall(tell, entry.name, address, ns.Format(ns.db.messages.queued, { name = entry.name, destination = entry.dest }))
    end
end

---------------------------------------------------------------------------
-- Battle.net whispers. A friend whispering from their WoW character is read
-- as a whisper from that character, so every rule above applies. Only a
-- character the friends list itself would invite counts: World of Warcraft,
-- this game, online, with realm information, your faction unless the game
-- allows mixed groups, your realm on a Classic game, your region and the same
-- game mode (FriendsFrame_GetInviteRestriction). The app, another game, an
-- account with no such character or with more than one (when the whisper
-- doesn't say which) is skipped. Their account name and BattleTag are never
-- kept or shown.
---------------------------------------------------------------------------
local function plain(value, kind)
    if value == nil or ns.IsSecret(value) or type(value) ~= kind then
        return nil
    end
    return value
end

local GAME_MODE_CLASS = { [14] = "Plunderstorm", [15] = "WoWHack" } -- as FriendsFrame's CanInviteByGameMode

local function sameRealm(game)
    if C_BattleNet.IsGameAccountOnSameRealm and plain(game.gameAccountID, "number") then
        return C_BattleNet.IsGameAccountOnSameRealm(game.gameAccountID) == true
    elseif GetRealmID and plain(game.realmID, "number") then
        return game.realmID == GetRealmID()
    end
    local realm = plain(game.realmName, "string")
    return realm ~= nil and GetRealmName and realm == GetRealmName()
end

-- Forever says hasRealmInfo; clients without that field give a realmID above 0
local function hasRealm(game)
    if game.hasRealmInfo ~= nil then
        return plain(game.hasRealmInfo, "boolean") == true
    end
    return (plain(game.realmID, "number") or 0) > 0
end

local function invitable(game)
    if type(game) ~= "table" or plain(game.clientProgram, "string") ~= (BNET_CLIENT_WOW or "WoW")
        or plain(game.isOnline, "boolean") ~= true or not hasRealm(game)
        or not plain(game.characterName, "string") or game.characterName == "" or not plain(game.playerGuid, "string")
        or plain(game.isInCurrentRegion, "boolean") == false then
        return false
    end
    if WOW_PROJECT_ID and plain(game.wowProjectID, "number") ~= WOW_PROJECT_ID then
        return false
    end
    local mixed = C_PartyInfo and C_PartyInfo.CanFormCrossFactionParties and C_PartyInfo.CanFormCrossFactionParties()
        and not (C_QuestSession and C_QuestSession.Exists and C_QuestSession.Exists())
    if not mixed and plain(game.factionName, "string") ~= UnitFactionGroup("player") then
        return false
    end
    if WOW_PROJECT_CLASSIC and WOW_PROJECT_ID == WOW_PROJECT_CLASSIC and not sameRealm(game) then
        return false
    end
    local otherMode = GAME_MODE_CLASS[plain(game.classID, "number") or 0]
    if C_GameRules and C_GameRules.GetActiveGameMode and Enum and Enum.GameMode then
        local active = C_GameRules.GetActiveGameMode()
        if active ~= (otherMode and Enum.GameMode[otherMode] or Enum.GameMode.Standard) then
            return false
        end
    elseif otherMode then
        return false
    end
    return true
end

-- The account's game accounts: from the friends list when it's there, which
-- lists them all, otherwise the one the account reports.
local function gameAccounts(accountID)
    local list = {}
    local count = BNGetNumFriends and plain(BNGetNumFriends(), "number")
    if count and C_BattleNet.GetFriendAccountInfo and C_BattleNet.GetFriendNumGameAccounts
        and C_BattleNet.GetFriendGameAccountInfo then
        for i = 1, count do
            local account = C_BattleNet.GetFriendAccountInfo(i)
            if account and account.bnetAccountID == accountID then
                for j = 1, plain(C_BattleNet.GetFriendNumGameAccounts(i), "number") or 0 do
                    list[#list + 1] = C_BattleNet.GetFriendGameAccountInfo(i, j)
                end
                return list
            end
        end
    end
    local account = C_BattleNet.GetAccountInfoByID and C_BattleNet.GetAccountInfoByID(accountID)
    list[1] = type(account) == "table" and account.gameAccountInfo or nil
    return list
end

-- The character behind a Battle.net whisper: name, full name to invite, guid, class as the game shows it and its number. nil if not exactly one.
local function battleNetCharacter(accountID, guid)
    local fits = {}
    for _, game in ipairs(gameAccounts(accountID)) do
        if invitable(game) then
            fits[#fits + 1] = game
        end
    end
    local chosen
    guid = plain(guid, "string")
    if guid and guid:find("^Player%-") then -- the whisper names the character: only that one
        for _, game in ipairs(fits) do
            if game.playerGuid == guid then
                chosen = game
            end
        end
    elseif #fits == 1 then
        chosen = fits[1]
    end
    if not chosen then
        return nil
    end
    local name = chosen.characterName
    if sameRealm(chosen) then
        return name, name, chosen.playerGuid, chosen.className, chosen.classID
    end
    local realm = plain(chosen.realmName, "string")
    if ns.db.stripRealm or not realm or realm == "" then
        return nil -- without the realm the invite would go to someone else
    end
    realm = realm:gsub("%s", "")
    return name, name .. "-" .. realm, chosen.playerGuid, chosen.className, chosen.classID
end

local bnSkipped = {} -- [account ID] = time() of the last "can't invite" line, this session only
function Shop.OnBattleNetWhisper(text, guid, accountID, isMobile)
    if ns.ChatLocked() or ns.IsSecret(text, guid, accountID, isMobile) or type(text) ~= "string"
        or type(accountID) ~= "number" or not C_BattleNet then
        return
    end
    local ok, name, fullName, playerGuid, className, classID = false, nil, nil, nil, nil, nil
    if isMobile ~= true then
        ok, name, fullName, playerGuid, className, classID = pcall(battleNetCharacter, accountID, guid)
    end
    -- a Battle.net friend is never auto-blocked, even one who whispered while the shop was closed
    if ok and name then
        ns.bnFriends[ns.BlockKey(fullName)] = true
        Shop.NoteClass(fullName, playerGuid, senderClass(playerGuid) or Shop.ClassToken(className) or Shop.ClassByID(classID))
    end
    local intake = shopIntake()
    if not intake and not (ns.onCall and (next(ns.tickets) or ns.queue[1])) then return end
    if ok and name then
        Shop.OnChat("CHAT_MSG_WHISPER", text, fullName, nil, nil, nil, nil, nil, nil, nil, nil, nil, playerGuid)
        return
    end
    -- nobody to invite; say so once a minute for a line that asks for a portal
    if intake and ns.db.channels.WHISPER and time() - (bnSkipped[accountID] or 0) >= 60
        and ns.Match.Decide(ns.Match.Parse(text, true), "WHISPER", environment(nil, text)) then
        bnSkipped[accountID] = time()
        ns.Print("A Battle.net friend asked for a portal, but not from a character you can invite here (in the game, "
            .. "on your realm and faction). Nobody was invited.")
    end
end

---------------------------------------------------------------------------
-- Requests to join your group (2.9.0). While the shop is open they're accepted
-- for you, under the rules every invite follows. Anything else is left to you,
-- in the game's own window: no room or others waiting, a suggestion from
-- someone in the group, a request Wooty wouldn't accept, someone who has said
-- what they want (Shop.HasAsked), or a player the game can't name.
---------------------------------------------------------------------------
do
    local WINDOW = "GROUP_INVITE_CONFIRMATION"
    local INFO_WAIT = 5 -- seconds the game has to say who they are
    -- the request looked at last: { id, at = GetTime(), state = nil while the game can't say who
    -- they are, "answered", or "left" to you }. Each is judged once.
    local seen
    local refused = false -- the game blocked an answer: none are tried again this session
    local answering = false -- inside our answer, where the game may already ask about the next one
    -- Requests came in, or were still waiting unseen behind another, while Wooty wasn't accepting any: whatever
    -- is pending is left to you until the game has none left.
    local leaveRest = false
    local function accepting()
        return not refused and shopIntake() and ns.db.joinRequests and not ns.db.requireDestination
    end

    local function pending()
        if not (GetNextPendingInviteConfirmation and GetInviteConfirmationInfo and RespondToInviteConfirmation
            and StaticPopupDialogs and StaticPopupDialogs[WINDOW]) then
            return nil
        end
        local id = GetNextPendingInviteConfirmation()
        return not ns.IsSecret(id) and id or nil
    end

    -- Only this request's window, never another's.
    local function closeWindow(id)
        if StaticPopup_Hide then pcall(StaticPopup_Hide, WINDOW, id) end
    end

    local function accept(id)
        answering = true
        local ok = ns.Guarded("RespondToInviteConfirmation", RespondToInviteConfirmation, id, true)
        answering = false
        if ok then return true end
        refused = true
        ns.Print("The game didn't let Wooty answer a request to join your group. Answer requests in the game's own window; "
            .. "Wooty won't try again until you next log in or /reload.")
        return false
    end

    local function blockedFirst(first)
        first = ns.BlockKey(first)
        for key in pairs(ns.db.blocked) do
            if key:match("^%S+") == first then return true end
        end
        return false
    end

    -- Whether every name here has a surname, as on Forever.
    function Shop.HasSurnames()
        return RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled() or WOW_PROJECT_CAMELOT and WOW_PROJECT_ID == WOW_PROJECT_CAMELOT
            or GetBuildInfo and select(4, GetBuildInfo()) == 16001
    end

    -- Who asks, as chat names them: name, class; nil until the game can say. On
    -- Forever every name has a surname, before any hyphen and realm ("First
    -- Last-Some Realm"), and the block list needs the whole name. If the
    -- request gives only the first name, the player's id has the surname in the
    -- realm's place. For someone from another realm that's their realm, so it's
    -- taken only when the request names no realm and nobody you've blocked has
    -- that first name. A name the id doesn't give is never made up.
    local function whoAsks(name, guid)
        if not guid or not GetPlayerInfoByGUID then return nil end
        local ok, _, class, _, _, _, first, second = pcall(GetPlayerInfoByGUID, guid)
        if not ok or ns.IsSecret(class, first, second) or type(class) ~= "string" or class == "" then return nil end
        first, second = plain(first, "string") or "", plain(second, "string") or ""
        local function squash(realm) return (realm:gsub("%s", "")) end
        local mine = GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName and GetRealmName() or ""
        if ns.IsSecret(mine) then return nil end
        local whole, realm = name:match("^([^%-]+)%-?(.*)$")
        if not whole then return nil end
        if second == "" or squash(second) == squash(mine) then second = nil end -- a realm that's yours says nothing
        if Shop.HasSurnames() then
            local both = first:find("%S %S")
            if whole:find("%S %S") then
                return not (both and first ~= whole) and name or nil, class -- the two disagree: not certain
            elseif both and first:match("^%S+") == whole then
                return first .. (realm ~= "" and "-" .. realm or second and "-" .. second or ""), class
            elseif first == whole and realm == "" and second and not second:find("[%s%-]") and not blockedFirst(first) then
                return first .. " " .. second, class
            end
            return nil -- half a name could be anyone's
        elseif realm ~= "" then
            return name, class
        elseif first == "" then
            return nil
        end
        return first .. (second and "-" .. second or ""), class
    end

    -- Accepting would take you out of a queue you're in (a battleground, say): the game's window warns of it.
    local function leavesQueue(id)
        local queues = C_PartyInfo and C_PartyInfo.GetInviteConfirmationInvalidQueues
        local ok, list = pcall(queues or function() end, id)
        return ok and type(list) == "table" and #list > 0
    end

    -- "answered", "left", or nil when the game can't say yet who they are.
    local function judge(id)
        local kind, given, guid, _, toRaid = GetInviteConfirmationInfo(id)
        if leaveRest or ns.IsSecret(kind, given, guid, toRaid) or kind ~= (LE_INVITE_CONFIRMATION_REQUEST or 1) then return "left" end
        if type(given) ~= "string" or given == "" then return nil end
        local sender, class = whoAsks(given, guid)
        if not sender then return nil end
        local name, key = rowName(sender), historyKey(sender)
        Shop.NoteClass(sender, nil, class)
        local ticket = ns.tickets[name]
        -- Only someone with no row, or invited automatically and with no city since: a row you've had a hand in
        -- is yours to finish. A ticket holds its own spot; nobody jumps the waiting list or is put on it.
        if Shop.IsBlocked(sender) or ns.db.skipClasses[class] or leavesQueue(id) or Shop.HasAsked(sender)
            or ns.Pst.rows[peerKey(sender)] or ticket and (ticket.joined or not ticket.auto or ticket.dest) or not ticket and ns.queue[1]
            or not Shop.RoomFor(0, ticket) or toRaid and not IsInRaid() or not accept(id) then
            return "left"
        end
        ns.heldOff[key], ns.recentInvites[key] = nil, nil -- asking to join is a fresh ask
        Shop.DeclineTheirInvite(sender)
        ns.Stats.Activity(name, "JOIN", "", "asked to join your group: accepted")
        if ticket then -- invited already: this is their answer
            ticket.invitedAt, ticket.busy = time(), nil
            busyLine.settled(ticket)
            ns.Print(name .. " asked to join. Accepted.")
            refreshUI()
        else
            ticket = invite({ name = name, fullName = sender, class = class, src = "JOIN", pst = true, auto = true }, nil, true)
        end
        ticket.accepted = true
        return "answered"
    end

    -- The request the game would ask you about next: on its event, and every
    -- second for one behind another. An answered one isn't answered again, and
    -- its window closes once the game has cleared it: before that, closing it
    -- would only bring it back.
    function Shop.CheckJoin()
        if answering then return end -- looked at right after
        local id = pending()
        if seen and seen.id ~= id and seen.state == "answered" then closeWindow(seen.id) end
        if not id then
            seen, leaveRest = nil, false
            return
        elseif not seen or seen.id ~= id then
            seen = { id = id, at = GetTime() }
        end
        if not accepting() then leaveRest = true end
        if seen.state then return end
        local state = judge(id)
        if not state and GetTime() - seen.at < INFO_WAIT then return end
        seen = { id = id, at = GetTime(), state = state or "left" }
        if state == "answered" then
            if pending() ~= id then closeWindow(id) end
            C_Timer.After(0, Shop.CheckJoin) -- the next one, or this one's window if it came up after our answer
        end
    end
end

---------------------------------------------------------------------------
-- Someone who invites you while you're in a group (2.9.1). The game only
-- prints a line. While the shop is open they get one invite back if they can
-- have it right then; otherwise nothing happens. Never someone you've blocked,
-- or in a class you skip: the line doesn't tell their class, so only if the game
-- has told Wooty since login. Players can't write this line: what they say
-- never comes as a system message.
---------------------------------------------------------------------------
do
    local AGAIN = 60 -- seconds from any invite Wooty sent them before inviting you gets them another
    local backAt = {} -- [history key] = time() of the last invite sent for this

    function Shop.BackTried(history)
        return backAt[history] ~= nil and time() - backAt[history] < AGAIN
    end

    -- Who the line names, from the client's own words, in any language: the
    -- link's name, with its realm if it says one. nil for only part of a name.
    local function whoInvited(message)
        local format = ERR_INVITED_ALREADY_IN_GROUP_SS
        if type(format) ~= "string" or not format:find("|Hplayer:%s|h[%s]|h", 1, true) then return end
        local pattern = format:gsub("[%^%$%(%)%.%[%]%*%+%-%?%%]", "%%%0"):gsub("%%%%s", "([^|%%[%%]]+)")
        local link, shown = message:match("^" .. pattern .. "$")
        if not link then return end
        local first, realm = link:match("^([^%-:]+)(%-?[^:]*)")
        if first and Shop.HasSurnames() and not first:find("%S %S") then -- maybe only what's shown has the surname
            first = shown:match("^([^ ]+) [^ %-]") == first and shown:match("^[^%-]+") or nil
        end
        return first and first .. (realm ~= "" and realm or shown:match("%-.*$") or "")
    end

    -- They're still in their own group: nothing more happens, so a "yes" or
    -- "where?" row they had before is back, unless they've asked for something since.
    function Shop.BackFailed(ticket)
        local history = historyKey(ticket.fullName)
        local want, row, held = Shop.wants[history], ticket.hadRow, ticket.hadHeld
        ns.busyClosed[history], ns.recentInvites[history] = nil, nil -- a real request in the next seconds isn't held up by it
        if (want and want.n or 0) ~= ticket.wantN then return end
        if row then ns.Pst.Restore(row) end
        if held and not ns.held[held.name] then ns.held[held.name], ticket.hadHeld = held, nil end
    end

    function Shop.InvitedInGroup(message, guid)
        if ns.ChatLocked() or ns.IsSecret(message) or type(message) ~= "string" then return end
        local sender = ns.db.inviteBack and shopIntake() and whoInvited(message)
        if not sender or peerKey(sender) == peerKey(ns.Transport.UnitAddress("player")) then return end
        local key, history, name, now = peerKey(sender), historyKey(sender), rowName(sender), time()
        Shop.NoteClass(sender, guid)
        local class, here = Shop.classSeen[key] or ns.Pst.ClassOf(key), peerKey(shortName(sender))
        local hereClass = ns.db.stripRealm and (Shop.classSeen[here] or ns.Pst.ClassOf(here)) -- the invite may go to that name here
        if hereClass and ns.db.skipClasses[hereClass] then return end
        class = class or hereClass or nil
        if Shop.IsBlocked(sender) or class and ns.db.skipClasses[class] or findUnit(sender)
            or ns.tickets[name] or ns.queue[1] or not Shop.RoomFor() or now - (ns.lastTry[history] or -AGAIN) < AGAIN then
            return
        end
        -- what they asked for lately, or the city you picked on their "yes" row
        local want, row, ordered = Shop.wants[history] or {}, ns.Pst.rows[key], ns.orders[name]
        local asked = want.at and now - want.at <= ASK_FOR
        local dest = row and row.dest or asked and want.dest and now - want.destAt <= ASK_FOR and want.dest or nil
        local portal = dest ~= nil or asked and want.portal or nil
        local order = Shop.WantedOrder(want)
        if ns.db.requireDestination and not dest then return end
        local held, wantN = Shop.HeldFor(sender), want.n or 0
        if held then Shop.TakeHeld(held) end
        local ticket = invite({ name = name, fullName = sender, class = class, dest = dest, src = asked and want.src or "BACK",
                                message = asked and want.message or nil, pst = true, auto = true, order = order,
                                forOrder = not portal and (order or ordered) and true or nil, portalRequested = portal, portalSaid = portal })
        if not ticket then
            if held then ns.held[held.name] = held end
            return
        end
        ns.heldOff[history], backAt[history] = nil, now -- inviting you is a fresh ask
        ticket.back, ticket.hadRow, ticket.hadHeld, ticket.wantN = true, row, held, wantN
        if ticket.order then -- a row again if this comes to nothing (Shop.KeepOrder)
            ticket.hadOrder = ordered ~= nil -- that row again, for as long as it had left
            ticket.orderAt, ticket.orderSrc = ordered and ordered.created or want.orderAt, ordered and ordered.src or want.orderSrc
            ticket.orderText = ordered and ordered.message
        end
        ns.Stats.Activity(name, "BACK", "", "invited you while you were in a group: invited")
    end
end

---------------------------------------------------------------------------
-- Party
---------------------------------------------------------------------------
local function sameArea(mapA, mapB)
    if mapA == mapB then
        return true
    end
    if not C_Map.GetMapInfo then return false end
    local infoA = C_Map.GetMapInfo(mapA)
    local infoB = C_Map.GetMapInfo(mapB)
    -- a district of a city counts as that city
    return (infoA and infoA.parentMapID == mapB) or (infoB and infoB.parentMapID == mapA) or false
end

-- The roster's zone for a party member, or nil. For someone who has only just
-- joined it can still be empty, a placeholder or where they were before.
local function rosterZone(unit)
    if not (GetRaidRosterInfo and GetNumGroupMembers) then
        return nil
    end
    local address = ns.Transport.UnitAddress(unit)
    if not address then return end
    local key, found, result = peerKey(address)
    for i = 1, GetNumGroupMembers() or 0 do
        local rosterName, _, _, _, _, _, zone = GetRaidRosterInfo(i)
        if not ns.IsSecret(rosterName, zone) and type(rosterName) == "string" then
            local entry, ambiguous = entryFor(rosterName, true)
            local owner = entry and (entry.fullName or entry.name) or rosterName
            if not ambiguous and peerKey(owner) == key then
                if found then return end -- the roster omitted the realm on two namesakes
                found = true
                if type(zone) == "string" and zone ~= "" and zone ~= UNKNOWNOBJECT and zone ~= UNKNOWN then
                    result = zone
                end
            end
        end
    end
    return result
end

-- Where a party member is right now: "here", the name of the zone they're in
-- elsewhere, or nil when the game doesn't say. In sight means here. The live
-- map comes next; the roster zone only counts when the map says nothing.
function Shop.WhereIs(unit, name)
    if not unit then
        return nil
    end
    local visible = UnitIsVisible(unit)
    if visible and not ns.IsSecret(visible) then
        return "here"
    end
    if C_Map and C_Map.GetBestMapForUnit and C_Map.GetMapInfo then
        local mine, theirs = C_Map.GetBestMapForUnit("player"), C_Map.GetBestMapForUnit(unit)
        if theirs and not ns.IsSecret(mine, theirs) then
            if mine and sameArea(mine, theirs) then
                return "here"
            end
            local info = C_Map.GetMapInfo(theirs)
            local zone = info and info.name
            if type(zone) == "string" and zone ~= "" and not ns.IsSecret(zone) then
                return (not mine and zone == ns.MyZone()) and "here" or zone
            end
        end
    end
    local zone = rosterZone(unit)
    if zone == ns.MyZone() then
        return "here"
    end
    return zone
end

local CONFIRM_GAP = 3 -- seconds between the two readings that must agree

-- Where a customer is gets checked once per ticket: settled as soon as one
-- reading says here, or once two readings CONFIRM_GAP seconds apart agree
-- they're somewhere else. Then anyone elsewhere is told where you are, once,
-- and someone in a portal city you aren't in stops holding a customer slot
-- until they get here (ticket.otherCity). Someone who has been in sight,
-- tipped or gone through is never checked. Nobody is removed for this.
local function zoneSettled(ticket)
    return ticket.zoneDone or ticket.seenNear or ticket.travelled or (ticket.paid or 0) > 0
end

local function checkZone(ticket, unit, now)
    if zoneSettled(ticket) or (ticket.call and ticket.call.mode == "remote") then
        return
    end
    local ok, where = pcall(Shop.WhereIs, unit, ticket.name)
    if not ok or not where then
        return -- unknown: ask again next second
    end
    if where == "here" then
        ticket.zoneDone, ticket.away = true, nil
        return
    end
    if not ticket.away or ticket.away.zone ~= where then
        ticket.away = { zone = where, at = now } -- first reading: wait for a second one
        return
    end
    if now - ticket.away.at < CONFIRM_GAP then
        return
    end
    ticket.zoneDone, ticket.away = true, nil
    local theirCity = ns.CityForZone(where)
    ticket.place = where
    ticket.otherCity = (theirCity and theirCity ~= ns.MyCity()) or nil
    if ticket.otherCity then
        ns.Print(ticket.name .. " is in " .. where .. ", so they don't count toward your customer limit until they get here.")
    end
    if ns.db.send.wrongCity then
        tell(ticket.name, ticket.fullName or ticket.name, ns.Format(ns.db.messages.wrongCity, { name = ticket.name }),
            "wrongCity:" .. ticket.name, nil, "wrongCity")
    end
end

-- In a group handling calls, attribute each portal to the buyers who can
-- reach that cast. The normal party welcome still works for ordinary sales.
local function canReachPortal(ticket, unit, cast)
    if ticket.src == "CALL" and not ticket.call then return false end
    if not hasCallTicket() and not (ns.MageCalls and ns.MageCalls.SettlementNames[cast.destination]) then return true end
    local visible = unit and UnitIsVisible(unit)
    if ns.IsSecret(visible) or not visible then return false end
    local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit(unit)
    if not ns.IsSecret(map) and map and cast.map and not sameArea(map, cast.map) then return false end
    return not ticket.call or ns.MageCalls.CanUsePortal(ticket.call, unit, cast)
end

-- Whether the portal they want is open here, for them to take (2.11.0).
function Shop.PortalUp(ticket)
    local cast = ticket.dest and openPortal(ticket.dest)
    return cast and canReachPortal(ticket, findUnit(ticket.fullName or ticket.name), cast) or false
end

local function observePortal(ticket, unit, cast)
    if not cast or ticket.travelled or ticket.forOrder and not ticket.dest then return end
    if not canReachPortal(ticket, unit, cast) then return end
    local seen = unit and UnitIsVisible(unit)
    if seen and not ns.IsSecret(seen) then ticket.nearAt = GetTime() end -- in sight as it opens (the auto-block's evidence)
    if ticket.portal ~= cast then
        ticket.portal = cast
        if ticket.call then ns.MageCalls.PortalOpened(ticket.call, cast) end
    end
    return true
end

-- A message without the sentences that quote your starting tip, for someone who has paid already.
function Shop.WithoutPrice(words)
    return (words:gsub("[^%.!%?]*%%[Pp][Rr][Ii][Cc][Ee]%%[^%.!%?]*[%.!%?]*", ""):gsub("%s+$", ""))
end

local function welcome(ticket)
    if not ticket.dest and not ticket.forOrder and not ticket.back then -- joined with one portal already up: that's the one they're taking
        local open, several
        for key in pairs(ns.portalOpenUntil) do
            local cast = openPortal(key)
            if cast and canReachPortal(ticket, ticket.unit, cast) then
                several = open ~= nil
                open = key
            end
        end
        if open and not several then
            ticket.dest = open
        end
    end

    local db = ns.db
    local messages = db.messages
    if Shop.Prepaid(ticket) then -- they've paid: the welcome leaves out the sentence with your starting tip
        local unpriced = Shop.WithoutPrice
        messages = setmetatable({}, { __index = function(_, key)
            local own = db.messages[key]
            local left = unpriced(own)
            return left == "" and own ~= "" and unpriced(ns.DefaultMessage(key)) or left -- yours was only that sentence
        end })
    end
    local target = ticket.fullName or ticket.name
    local cast = openPortal(ticket.dest)
    local left = observePortal(ticket, ticket.unit, cast) and cast.expires - GetTime() or 0
    if left > 30 and db.send.inviteOpen then -- their portal is already up with time to spare
        tell(ticket.name, target, ns.Format(messages.inviteOpen, { destination = ticket.dest, name = ticket.name }),
            "open:" .. ticket.dest, nil, "inviteOpen")
    elseif left >= 5 and left <= 30 and db.send.inviteClosing then -- up, but not for long
        tell(ticket.name, target, ns.Format(messages.inviteClosing,
            { destination = ticket.dest, name = ticket.name, seconds = math.floor(left / 5) * 5 }),
            "closing:" .. ticket.dest, nil, "inviteClosing")
    elseif ticket.dest and db.send.invite then
        tell(ticket.name, target, ns.Format(messages.invite, { destination = ticket.dest, name = ticket.name }), nil, nil, "invite")
    elseif not ticket.dest and not ticket.forOrder and db.send.inviteNoDest then
        tell(ticket.name, target, ns.Format(messages.inviteNoDest, { name = ticket.name }), nil, nil, "inviteNoDest")
    end
    if db.send.stock then
        local stock = Shop.StockText(ticket.class)
        if stock then
            tell(ticket.name, target, ns.Format(db.messages.stock, { stock = stock, name = ticket.name }), "stock", 180, "stock")
        end
    end
    if db.send.promo and db.messages.promo ~= "" then
        tell(ticket.name, target, ns.Format(db.messages.promo, { destination = ticket.dest, name = ticket.name }),
            "promo", 600, "promo")
    end
end

local WELCOME_WAIT = 6 -- longest a welcome waits on an unconfirmed "elsewhere"

-- Sends the welcome held back while the first reading said elsewhere: once
-- they turn out to be here or out in a zone, or after WELCOME_WAIT. Someone
-- confirmed in another city gets the heads-up instead.
local function pendingWelcome(ticket, now)
    if not ticket.welcomePending then
        return
    end
    if ticket.zoneDone or ticket.seenNear or now - (ticket.joinedAt or now) >= WELCOME_WAIT then
        ticket.welcomePending = nil
        if not ticket.otherCity then
            welcome(ticket)
        end
    end
end

function onJoined(ticket, unit) -- declared at the top, for Shop.OnChat
    busyLine.settled(ticket)
    ticket.joined = true
    ticket.joinedAt = time()
    ticket.pass = Shop.Prepaid(ticket) -- kept for this visit, even if it ends meanwhile
    ticket.busy = nil -- out of their old group after a retry: an ordinary customer from here
    -- hand invites are counted apart, or joins would outnumber invites
    ns.Stats.Funnel(ticket.manual and "handJoined" or "joined")
    ns.PlayAlert()
    if FlashClientIcon then
        FlashClientIcon()
    end
    if ticket.call and ns.MageCalls.Joined(ticket) then return end
    checkZone(ticket, unit, ticket.joinedAt)
    if ticket.away then
        ticket.welcomePending = true -- maybe in another city: "come on over" would be wrong
        return
    end
    welcome(ticket)
end

function Shop.OnRoster()
    local present = {}
    for _, unit in groupUnits() do
        if UnitExists(unit) then
            local address = ns.Transport.UnitAddress(unit)
            if address and address ~= UNKNOWNOBJECT then
                present[peerKey(address)] = { unit = unit, address = address }
            end
        end
    end
    if IsInGroup() then
        ns.invitedBy = nil -- in a group, nobody's invite is up any more
    end
    if raidAsked and IsInRaid() then -- Raid when full's conversion went through
        raidAsked = nil
        ns.Print("Your party is a raid now, so more people can come. Messages to customers go to raid chat.")
    end

    local leading = UnitIsGroupLeader("player")
    local otherLeads = false
    for name in pairs(notMine) do
        if not present[name] then
            notMine[name] = nil
        end
    end
    for _, unit in groupUnits() do -- by unit, so a leader whose name hasn't loaded still counts
        local isLeader = UnitExists(unit) and UnitIsGroupLeader(unit)
        if isLeader and not ns.IsSecret(isLeader) then
            otherLeads = true
        end
    end
    for key, member in pairs(present) do
        local unit, address = member.unit, member.address
        ns.Pst.Drop(address) -- in your group, however they got there
        Shop.NoteClass(address, nil, (select(2, UnitClass(unit))))
        local name = rowName(address)
        local ticket = ns.tickets[name]
        if not ticket and otherLeads then
            notMine[key] = notMine[key] or true -- "removed" stays
        end
        -- someone you invited by hand while the shop is open is a customer too
        if not ticket and shopIntake() and leading and not notMine[key] then
            local _, class = UnitClass(unit)
            local waiting = Shop.Queued(name) -- invited by hand off the waiting list: keep where they're going
            -- invited by hand off a food and water order row: a water buyer until they name a city,
            -- so a portal you cast doesn't become theirs (1.1.9 review)
            local waterOnly = ns.orders[name] and not (waiting and waiting.dest) or nil
            ticket = Shop.NewTicket(name, { fullName = address, class = class, src = "MANUAL", manual = true, dest = waiting and waiting.dest,
                                            forOrder = waterOnly or waiting and waiting.forOrder,
                                            portalRequested = waiting and not waiting.forOrder
                                                and (not waiting.pst or waiting.portalRequested) or nil,
                                            named = waiting and waiting.named })
        end
        if ticket then
            ticket.unit = unit
            if not ticket.joined then
                onJoined(ticket, unit)
            end
        end
    end

    for _, ticket in pairs(ns.tickets) do
        if ticket.joined and not present[peerKey(ticket.fullName or ticket.name)] then
            Shop.CloseTicket(ticket, "left")
        end
    end
    Shop.DrainQueue()
    refreshUI()
end

---------------------------------------------------------------------------
-- Noticing that a customer has gone through the portal
---------------------------------------------------------------------------
local function arrived(ticket)
    if ticket.otherCity then
        ticket.otherCity = nil
        ns.Print(ticket.name .. " has arrived.")
    end
end

-- sure: they were seen in the portal's own city while it was still open, the
-- only evidence the auto-block acts on
local function markTravelled(ticket, sure)
    ticket.travelled = true
    if ticket.call then ns.MageCalls.Travelled(ticket) end
    ns.Stats.Funnel("travelled")
    ns.afkCount = 0
    local pass = Shop.Prepaid(ticket)
    if pass then
        Shop.PassRide(pass, ticket.portal)
    elseif ticket.paid == 0 then
        freeRide(ticket, true)
        if sure and ns.db.autoBlockNonTippers then Shop.AutoBlockLater(ticket, findUnit(ticket.fullName or ticket.name)) end
    end
    if ticket.paid == 0 and not pass and ns.db.send.unpaid and not ticket.unpaidSent then -- went through without a tip (1.1.9)
        -- asked UNPAID_WAIT s later, still unpaid, so a trade still settling (its
        -- 1 s fallback) gets in first
        ticket.unpaidSent = true
        C_Timer.After(UNPAID_WAIT, function()
            if ticket.paid == 0 and ns.db.send.unpaid and not Shop.Prepaid(ticket) then
                tell(ticket.name, ticket.fullName or ticket.name,
                    ns.Format(ns.db.messages.unpaid, { destination = ticket.dest, name = ticket.name }), nil, nil, "unpaid")
            end
        end)
    end
    if ns.db.send.farewell then
        tell(ticket.name, ticket.fullName or ticket.name,
            ns.Format(ns.db.messages.farewell, { destination = ticket.dest, name = ticket.name }), nil, nil, "farewell")
    end
    ns.Print(ticket.name .. " went through" .. (pass and " (prepaid)." or ticket.paid > 0 and "." or " without tipping."))
end

-- A buyer receipt can settle a ticket between shop ticks or after disband.
function Shop.ConfirmArrival(ticket)
    if ticket.travelled then return end
    markTravelled(ticket)
    if ns.tickets[ticket.name] == ticket then refreshUI() end
end

local function watchTicket(ticket, now)
    local unit = findUnit(ticket.fullName or ticket.name)
    if not unit then
        return
    end
    local visible = UnitIsVisible(unit)
    if ns.IsSecret(visible) then
        return
    end
    checkZone(ticket, unit, now)
    pendingWelcome(ticket, now)
    -- someone who joined from another city counts as a customer again once here
    if ticket.otherCity and (visible or Shop.WhereIs(unit, ticket.name) == "here") then
        arrived(ticket)
    end
    local cast = ticket.portal
    local state = "ordinary"
    if cast and ns.MageCalls then state = ns.MageCalls.PortalState(ticket, unit, cast) end
    if cast and state ~= "ordinary" then
        if state == "arrived" then -- a settlement (Stonard, Theramore) or a Finder call
            markTravelled(ticket, not ticket.call and ticket.src ~= "CALL" and (ticket.nearAt or 0) >= cast.expires - 60)
            return
        end
        if state == "invalid" or visible and cast.origin ~= portalOrigin() then ticket.portal = nil end
    end
    if visible then
        if ticket.dest and (hasCallTicket() or ns.MageCalls and ns.MageCalls.SettlementNames[ticket.dest]) then
            observePortal(ticket, unit, openPortal(ticket.dest))
        end
        ticket.seenNear = true
        ticket.nearAt = GetTime() -- the auto-block needs them seen here after the portal opened
        ticket.awaySince = nil
        ticket.place = nil
        return
    end

    local elsewhere, placeName
    if C_Map and C_Map.GetBestMapForUnit then
        local mine = C_Map.GetBestMapForUnit("player")
        local theirs = C_Map.GetBestMapForUnit(unit)
        if mine and theirs and not ns.IsSecret(mine, theirs) then
            elsewhere = not sameArea(mine, theirs)
            local info = elsewhere and C_Map.GetMapInfo(theirs)
            placeName = info and info.name
        end
    end

    if ticket.seenNear then
        ticket.awaySince = ticket.awaySince or now
        if cast and state == "ordinary" and cast.origin == portalOrigin()
            and not (ticket.forOrder and not ticket.dest)
            and (elsewhere or (elsewhere == nil and now - ticket.awaySince > 20)) then
            local dest = cast.destination -- the portal they had, and still wanting that city
            markTravelled(ticket, elsewhere and cast.expires + 5 > GetTime() and dest ~= nil
                and (ticket.nearAt or 0) >= cast.expires - 60 and (ticket.dest == nil or ticket.dest == dest)
                and (placeName == dest or ns.CityForZone(placeName) == dest
                    or ns.MageCalls and ns.MageCalls.ArrivedAt(dest, unit)))
        end
    elseif elsewhere and ticket.place then
        ticket.place = placeName or ticket.place -- the heads-up is checkZone's job
    end
end

local tickCount = 0
-- With 30 seconds left on a portal, nudges anyone in the group who still
-- hasn't gone through. Says nothing if nobody is waiting on it.
local function portalNotice(key, cast, text, lastCall)
    local private = privateRideGroup()
    for _, ticket in pairs(ns.tickets) do
        local waiting = ticket.dest == key or lastCall and not ticket.dest and not ticket.forOrder
        if waiting and ticket.joined and not ticket.travelled and
            (not hasCallTicket() or ticket.portal == cast and canReachPortal(ticket, findUnit(ticket.fullName or ticket.name), cast)) then
            if private then
                local target = ticket.fullName or ticket.name
                ns.SendChat(text, "WHISPER", target, lastCall and ("lastCall:" .. target))
            else
                ns.SendChat(text, Shop.GroupChat(), nil, lastCall and ("lastCall:" .. Shop.GroupChat()))
                return
            end
        end
    end
end

function Shop.LastCall()
    if not ns.db.send.lastCall then return end
    for key in pairs(ns.portalOpenUntil) do
        local cast = openPortal(key)
        local left = cast and cast.expires - GetTime()
        if left and left <= 30 and left > 15 and not cast.lastCalled then
            cast.lastCalled = true
            portalNotice(key, cast, ns.Format(ns.db.messages.lastCall,
                { destination = key, seconds = math.floor(left / 5 + 0.5) * 5 }), true)
        end
    end
end

local function onTick()
    tickCount = tickCount + 1
    if ns.UI and ns.UI.PortalTimers then
        ns.UI.PortalTimers()
    end
    if ns.UI and ns.UI.AdState then
        ns.UI.AdState() -- the AD button's countdown; display only, a timer never posts
    end
    if ns.open and tickCount % 10 == 0 then
        ns.Stats.OpenTime(10)
    end
    if tickCount % 60 == 0 then
        for key, at in pairs(Shop.ordered) do
            if time() - at > ASK_FOR then Shop.ordered[key] = nil end
        end
        for key, want in pairs(Shop.wants) do
            if time() - math.max(want.at or 0, want.orderAt or 0) > ASK_FOR then Shop.wants[key] = nil end
        end
        for name, asked in pairs(ns.recentAsk) do
            if time() - asked.at > ASK_FOR then
                ns.recentAsk[name] = nil
            end
        end
    end
    if ns.MageCalls then ns.MageCalls.Tick() end
    Shop.EndPasses() -- before anything reads who's prepaid this second
    Shop.DrainQueue() -- also drops anyone who has waited too long
    Shop.ExpireOrders() -- old food and water order rows; nothing else about orders runs from a timer
    ns.Pst.Tick() -- short replies' rows
    Shop.CheckJoin() -- a request to join whose class came late, or that was behind another
    Shop.ExpireWhere() -- where? rows nobody resolved, and a /who with no answer
    if not next(ns.tickets) then
        return
    end
    Shop.LastCall()
    local now = time()
    local changed = false
    for _, ticket in pairs(ns.tickets) do
        if not ticket.joined then
            if ticket.busy and ticket.busy.on then -- in a group: their own clock, not INVITE_EXPIRY
                changed = busyTick(ticket, now) or changed
            elseif now - (ticket.invitedAt or ticket.created) > INVITE_EXPIRY then
                Shop.CloseTicket(ticket, "expired")
                changed = true
            end
        elseif not ticket.travelled then
            local before, beforePlace, beforeOther = ticket.seenNear, ticket.place, ticket.otherCity
            local ok = pcall(watchTicket, ticket, now)
            if ok and (ticket.travelled or ticket.seenNear ~= before or ticket.place ~= beforePlace
                or ticket.otherCity ~= beforeOther) then
                changed = true
            end
        end
    end
    if changed then
        refreshUI()
    end
end

---------------------------------------------------------------------------
-- Trades
---------------------------------------------------------------------------
local trade

---------------------------------------------------------------------------
-- Auto-block (2.4.0, off unless ticked in Settings > Messages): someone who
-- went through without tipping is blocked once UNPAID_WAIT s have passed
-- (longer while a trade is open or settling) if they still haven't paid.
-- These blocks are marked auto, and only they are lifted by a later tip.
---------------------------------------------------------------------------
-- Why no tip was expected from this ticket, or nil when one was: a sample
-- row, a Finder call or ride, a food and water order, someone you invited by
-- hand (or who was already in your group), a friend or a guildmate.
function Shop.TipExempt(ticket, unit)
    if ticket.demo then return "demo" end
    if ticket.call or ticket.src == "CALL" then return "call" end
    if ticket.forOrder then return "order" end
    if Shop.Prepaid(ticket) then return "prepaid" end
    if ticket.manual then return "manual" end
    if ns.bnFriends[ns.BlockKey(ticket.fullName or ticket.name)] then return "friend" end
    local function yes(fn, ...)
        if type(fn) ~= "function" then return false end
        local ok, result = pcall(fn, ...)
        return ok and result and not ns.IsSecret(result) and true or false
    end
    local guid = unit and yes(UnitGUID, unit) and UnitGUID(unit) or ticket.guidSeen
    ticket.guidSeen = guid or nil -- kept for the check just before the block, when they may have left
    if unit and yes(UnitIsInMyGuild, unit) or guid and yes(IsGuildMember, guid) then return "guild" end
    if guid and (C_FriendList and yes(C_FriendList.IsFriend, guid)
        or C_BattleNet and yes(C_BattleNet.GetAccountInfoByGUID, guid)) then
        return "friend"
    end
end

-- Anyone who paid you this session, by block key: a tip after their ticket
-- closed, one paid while waiting in the queue, or a trade that couldn't tell
-- two buyers apart all stop an auto-block.
function Shop.NotePaid(name)
    local key = ns.BlockKey(name)
    if key ~= "" then ns.paidAt[key] = time() end
end

-- When this block key last paid, counting a trade that named only their
-- first name ("First" for First Last, as Forever's trade window can).
function Shop.PaidAt(key)
    local first = key:match("^(%S+) ")
    return math.max(ns.paidAt[key] or 0, first and ns.paidAt[first] or 0)
end

-- Who an auto-block is for: the full address, with this realm's scope when
-- the client names no realm, so a namesake elsewhere can't lift it.
function Shop.PayerKey(name)
    local T = ns.Transport
    local key = T.Key(name) or ns.BlockKey(name)
    return key:find("-", 1, true) and key or key .. T.UnnamedRealmScope()
end

function Shop.AutoBlockLater(ticket, unit)
    if ticket.autoBlockAsked or Shop.TipExempt(ticket, unit) then return end
    ticket.autoBlockAsked = true
    local waits = 0
    local function check()
        local key = ns.BlockKey(ticket.fullName or ticket.name)
        if ticket.paid > 0 or not ns.db.autoBlockNonTippers or Shop.PaidAt(key) > 0 then return end
        if trade and waits < 12 then -- a trade is open or settling: give it time, a minute at most
            waits = waits + 1
            C_Timer.After(UNPAID_WAIT, check)
            return
        end
        if key == "" or ns.db.blocked[key] or Shop.TipExempt(ticket, findUnit(ticket.fullName or ticket.name)) then
            return
        end
        ns.db.blocked[key] = { name = ticket.name, at = time(), reason = "went through without tipping (auto-block)",
                               auto = true, who = Shop.PayerKey(ticket.fullName or ticket.name) }
        if ns.MageCalls then ns.MageCalls.SettingsChanged() end
        ns.Print(ticket.name .. " went through without tipping and is now blocked. /wooty unblock " .. ticket.name
            .. " undoes it.")
        refreshUI()
    end
    C_Timer.After(UNPAID_WAIT, check)
end

-- They tipped after all: an auto-block is lifted. A block you made stays, and
-- so does one for a namesake from another realm.
-- resolved: who the trade itself took a first-name-only payer to be, if anyone.
function Shop.TippedAfterBlock(name, resolved)
    Shop.NotePaid(name)
    local key = ns.BlockKey(name)
    local entry = key ~= "" and ns.db.blocked[key]
    local payer = Shop.PayerKey(name)
    if entry and key ~= "" then -- "First" is also how a First Snow trade can read: lift neither if both are blocked
        for other, candidate in pairs(ns.db.blocked) do
            if type(candidate) == "table" and candidate.auto and other:sub(1, #key + 1) == key .. " " then return end
        end
    elseif key ~= "" then -- only their first name: the one auto-block it can be, if just one
        local found
        for other, candidate in pairs(ns.db.blocked) do
            if type(candidate) == "table" and candidate.auto and other:sub(1, #key + 1) == key .. " " then
                if found then return end
                found, entry = other, candidate
            end
        end
        if not found then return end
        payer = found .. payer:sub(#key + 1) -- their full name, on the payer's own realm
        key = found
    end
    -- a trade that took "First" to be another First doesn't lift this one's block
    if resolved and ns.BlockKey(resolved) ~= key then return end
    if type(entry) ~= "table" or not entry.auto or entry.who and entry.who ~= payer then return end
    ns.db.blocked[key] = nil
    if ns.MageCalls then ns.MageCalls.SettingsChanged() end
    ns.Print(tostring(entry.name) .. " tipped you, so their auto-block is lifted.")
end

local function isGoodsSale(order)
    if order and not order.dest and (order.forOrder or order.orderOnly) then
        return true
    end
end

local function latestEntry(entry)
    while entry and entry.movedTo do entry = entry.movedTo end
    return entry
end

-- A roster update can detach this ticket before either trade event arrives.
-- Keep the same ride through settlement, including its paid and free-ride state.
local function associateTrade(current, entry)
    if current.ticket or current.ambiguous then return end
    local owner = latestEntry(current.entry)
    if owner and (current.accepted or not entry or not owner.orderOnly) then
        entry = owner
    else
        -- Only a Fill on a replacement order transfers a standalone purchase.
        -- A hand invite can create an unrelated ticket during the same trade.
        entry = latestEntry(entry or entryFor(current.target)) or owner
    end
    if not entry then return end
    current.entry = entry
    if not entry.orderOnly and not entry.queued then current.ticket = entry end
end

-- The seller can switch targets while the settlement timer is running.
-- Save even an unknown level at the last trade decision for this buyer.
local function snapshotFillLevels(current)
    for _, stack in pairs(current.fills) do
        stack.levelCap = orderCap(latestEntry(stack.entry), stack.kind)
    end
end

local function completeTrade(current)
    if current and current.ambiguous and not current.done and (current.money or 0) > 0 and current.name then
        current.done = true -- whoever paid, no auto-block for any buyer it could have been (Shop.PaidAt)
        Shop.NotePaid(current.name)
    end
    if not current or current.done or current.ambiguous then
        return
    end
    if not current.accepted and not current.closed then snapshotFillLevels(current) end
    current.done = true
    if current.entry or not current.accepted then associateTrade(current) end
    -- Each Fill belongs to the row clicked. Orders may expire, be replaced,
    -- or move onto the same ticket before the trade settles.
    local changed = {}
    for _, stack in pairs(current.fills) do
        local entry = latestEntry(stack.entry)
        local order = entry.order
        if stack.present and order and order[stack.kind] and meetsOrderLevel(stack.itemID, stack.levelCap) then
            local left = order[stack.kind] - 1
            order[stack.kind] = left > 0 and left or nil
            Shop.WantFilled(entry, stack.kind, order[stack.kind])
            changed[entry] = true
        end
    end
    for entry in pairs(changed) do
        local order = entry.order
        if order.water or order.food then
            ns.Match.FinishOrder(order)
            if entryFor(current.target) == entry then ns.Print(entry.name .. " still wants " .. Shop.OrderText(order) .. ".") end
        else
            entry.order, entry.filled = nil, true
            if entry.orderOnly and ns.orders[entry.name] == entry then
                ns.orders[entry.name] = nil
            end
        end
    end
    if next(changed) then refreshUI() end

    local name = current.name or "Unknown"
    local ticket = current.ticket
    local goodsOnly = current.goodsOnly
    if goodsOnly == nil then goodsOnly = isGoodsSale(current.entry) end
    local money = current.money or 0
    if money > 0 and current.raw then Shop.NotePaid(current.raw) end -- as the trade window named them
    -- a trade naming only "First" lifts an auto-block only if it can be just one First's
    local payer, resolved = current.target or current.name, nil
    if current.raw and ns.BlockKey(current.raw) ~= ns.BlockKey(payer or "") then
        payer, resolved = current.raw, current.entry and (current.target or current.name)
    end
    if money > 0 and payer then Shop.TippedAfterBlock(payer, resolved) end
    if not current.entry and not shopIntake() then
        -- An unrelated trade while intake is closed has no customer reservation.
        if money > 0 then
            ns.uncounted = { name = name, money = money, buyer = current.target or false, goodsOnly = goodsOnly }
            ns.Print(string.format(
                "%s gave you %s, but the shop is closed so it was not counted. Type |cff69ccf0/wooty count|r to log it as a tip.",
                name, ns.Money(money)))
            ns.Stats.Activity(name, "TRADE", ns.Money(money), "not counted: shop closed")
        end
        return
    end

    if ticket and (money > 0 or next(changed)) then ticket.tradedAt = time() end -- Shop.Served
    if ticket then -- a trade needs them right next to you
        ticket.zoneDone, ticket.away = true, nil
        arrived(ticket)
    end
    local target = current.target
    ns.Stats.Activity(name, "TRADE", ns.Money(money), money > 0 and "tip recorded" or "no money")
    if money > 0 then
        ns.afkCount = 0
        if ticket then
            if ticket.paid == 0 then
                ns.Stats.Funnel(ticket.manual and "handPaid" or "paid")
            end
            ticket.paid = ticket.paid + money
            freeRide(ticket, false)
        end
        local sale = { n = name, c = ticket and ticket.class, d = ticket and not goodsOnly and ticket.dest or nil, tip = money,
                       src = ticket and ticket.src, goodsOnly = goodsOnly or nil }
        ns.Stats.Sale(sale, current.target or false)
        if ticket then
            ticket.sale = sale -- so a portal cast after the tip can still fill in where they went
        end
        if ns.db.send.tip then
            local values = { destination = ticket and ticket.dest, name = name, tip = ns.Money(money) }
            local goodsText = goodsOnly and not Shop.AskedPortal(latestEntry(current.entry))
            local thanked = tell(name, target, ns.Format(ns.db.messages[goodsText and "tipGoods" or "tip"], values), nil, nil, "tip")
            if thanked and current.target then
                ns.Recruit.AfterTip(current.target, values, ticket, goodsText)
            end
        end
        ns.Print(string.format("%s tipped |cffffd100%s|r. Today: |cffffd100%s|r.", name, ns.Money(money),
            ns.Money((ns.Stats.Today()))))
    elseif ticket and ns.db.send.noTip and not ticket.noTipSent and not (ticket.forOrder and not ticket.dest)
        and not Shop.Prepaid(ticket) then
        ticket.noTipSent = tell(name, target, ns.Format(ns.db.messages.noTip, { destination = ticket.dest, name = name }), nil, nil, "noTip")
    end
    refreshUI()
end

local function readTradeMoney()
    if trade and GetTargetTradeMoney then
        local money = tonumber(GetTargetTradeMoney())
        -- the window reports 0 again once it closes, so the amount is frozen
        -- from the moment both sides accept
        if money and not ns.IsSecret(money) and not trade.accepted then
            trade.money = money
        end
    end
end

-- What a left-click on a supply slot should cast: that rank if you know it.
-- On a client with a single unranked Conjure spell, falls back to the name.
function Shop.ConjureSpell(item)
    if not item.spellID then
        return nil
    end
    if ns.SpellKnownByID(item.spellID) ~= false then
        return item.spellID
    end
    for _, row in ipairs(Shop.RANKS) do
        if row[3] == item.kind and ns.SpellKnownByID(row[4]) then
            return nil -- you know other ranks, just not this one
        end
    end
    return item.kind == "food" and "Conjure Food" or "Conjure Water"
end

-- The best rank of this kind you know (2.11.0), as a click on its slot would cast it.
function Shop.BestConjure(kind)
    for index = #Shop.RANKS, 1, -1 do
        local row = Shop.RANKS[index]
        local spell = row[3] == kind and Shop.ConjureSpell({ spellID = row[4], kind = kind })
        if spell then return spell end
    end
end

-- Wooty's own trade requests (2.2.2). One the other side never answers (they
-- were going through the portal, say) leaves the game holding a trade with no
-- window: anyone who trades you is told you're busy and you can't trade
-- anyone, until a reload. So a request of ours that no trade window follows
-- within WAIT seconds is cancelled: longer than the 60 seconds the
-- game's "Trade with ...?" box gives the other side to answer. Only ours: a
-- trade window, someone else's request, a trade that closed or one you asked
-- for yourself (the game's menus) in between leaves it alone, as does a
-- request the game wouldn't make. Nothing is saved, so a reload (which ends
-- the game's trade too) forgets it. Kept apart from the fill code below:
-- this timer only ever cancels.
-- One table, as this file is near Lua's limit of 200 locals. log: recent
-- trade events, oldest first ({ at = GetTime(), event, who }); last and
-- pending: requests ({ name, at, shown, other, cancelled, failed }).
local tradeAsk = { WAIT = 65, LOG = 12, log = {}, asking = false, hooked = false,
                   EVENTS = { TRADE_REQUEST = true, TRADE_REQUEST_CANCEL = true, TRADE_SHOW = true, TRADE_CLOSED = true } }

function tradeAsk.readable(who)
    if ns.IsSecret(who) or type(who) ~= "string" or who == "" then return nil end
    return who
end

function tradeAsk.note(event, who)
    local log = tradeAsk.log
    log[#log + 1] = { at = GetTime(), event = event, who = tradeAsk.readable(who) }
    if #log > tradeAsk.LOG then table.remove(log, 1) end
end

-- The trade ended or someone else's began: our request is no longer waiting.
-- who: the partner of a trade window that opened, if it did.
function tradeAsk.answered(opened, who)
    local ask = tradeAsk.pending
    tradeAsk.pending = nil
    if ask and opened then
        who = tradeAsk.readable(who)
        if who and peerKey(who) ~= peerKey(ask.address) then ask.other = who else ask.shown = true end
    end
end

function tradeAsk.boxUp()
    return StaticPopup_Visible and StaticPopup_Visible("TRADE") and true or false
end

-- Asks the game for a trade with them (inside the click) and, should no
-- window follow, cancels it. While one is waiting, another click only says
-- so and gives nil. name: as shown; address: their name-realm, if known.
-- Without the hook that sees requests you make yourself, nothing is
-- cancelled: Wooty couldn't tell yours from its own.
local function askTrade(unit, name, address)
    if tradeAsk.pending then
        ns.Print("Still waiting for " .. tradeAsk.pending.name .. " to answer your trade. Wooty cancels it "
            .. math.max(1, math.ceil(tradeAsk.pending.at + tradeAsk.WAIT - GetTime())) .. " s from now, or type"
            .. " |cff69ccf0/wooty trade cancel|r.")
        return
    end
    if tradeAsk.hooked == false and hooksecurefunc then
        tradeAsk.hooked = pcall(hooksecurefunc, "InitiateTrade", function(asked)
            -- anyone else's request (yours from the game's menus, another
            -- add-on's) is never Wooty's to cancel
            if tradeAsk.asking ~= asked then tradeAsk.answered() end
        end) and true or nil
    end
    local boxUp = tradeAsk.boxUp() -- someone's "Trade with ...?" is already waiting on you
    local ask = { name = name, address = address or name, at = GetTime() }
    tradeAsk.last = ask
    tradeAsk.note("Wooty asked", name)
    tradeAsk.pending, tradeAsk.asking = ask, unit -- before the call: a hook may ask for another trade within it
    local fine = pcall(InitiateTrade, unit)
    tradeAsk.asking = false
    if tradeAsk.pending ~= ask then
        return true -- someone else's request came within ours: never Wooty's to cancel
    elseif not fine or boxUp or not tradeAsk.hooked then
        tradeAsk.pending, ask.failed = nil, true -- nothing of ours for the game to hold, or no telling it from yours
        return true
    end
    C_Timer.After(tradeAsk.WAIT, function()
        if tradeAsk.pending ~= ask then return end
        tradeAsk.pending = nil
        if TradeFrame and TradeFrame:IsShown() then ask.shown = true; return end
        local cancelled = CancelTrade and pcall(CancelTrade)
        if cancelled then
            ask.cancelled = true -- not protected, so fine in combat too
            tradeAsk.note("Wooty cancelled", name)
            ns.Print("The trade with " .. name .. " never opened, so Wooty cancelled it. Try again when they're next"
                .. " to you.")
        else
            tradeAsk.note("Wooty couldn't cancel", name)
            ns.Print("The trade with " .. name .. " never opened and Wooty couldn't cancel it. If others are told you're"
                .. " busy, type /reload.")
        end
    end)
    return true
end

-- /wooty trade cancel: ends whatever trade or request the game is holding.
function Shop.CancelTrade()
    tradeAsk.pending = nil
    if CancelTrade and pcall(CancelTrade) then
        tradeAsk.note("You cancelled")
        ns.Print("Cancelled any trade or trade request you had open.")
    else
        ns.Print("Couldn't cancel the trade. If others are told you're busy, type /reload.")
    end
end

-- Every trade event goes in the log for /wooty debug trade, before the event
-- routing below, so it works for customers too.
function Shop.NoteTradeEvent(event, who)
    if not tradeAsk.EVENTS[event] then return end
    if event == "TRADE_SHOW" then who = ns.Transport.UnitAddress("NPC") end
    tradeAsk.note(event, event ~= "TRADE_CLOSED" and event ~= "TRADE_REQUEST_CANCEL" and who or nil)
end

local function tradeIsOpen()
    return TradeFrame and TradeFrame:IsShown()
end

-- Puts one stack of the item into the open trade window.
local function addToTrade(itemID)
    local bag, slot, best = nil, nil, 0
    for b = 0, 4 do
        for sl = 1, C_Container.GetContainerNumSlots(b) or 0 do
            local info = C_Container.GetContainerItemInfo(b, sl)
            if info and info.itemID == itemID and not info.isLocked and (info.stackCount or 1) > best then
                bag, slot, best = b, sl, info.stackCount or 1
            end
        end
    end
    if not bag then
        ns.Print("None of that left in your bags.")
        return
    end
    for index = 1, 6 do
        if not (GetTradePlayerItemInfo and GetTradePlayerItemInfo(index)) then
            ClearCursor()
            C_Container.PickupContainerItem(bag, slot)
            ClickTradeButton(index)
            return true
        end
    end
    ns.Print("The trade window is full.")
end

-- Right-click on a supply slot: add a stack to the open trade. With none
-- open, it only opens one with your target; a second right-click adds it.
function Shop.TradeItem(itemID)
    if tradeIsOpen() then
        pcall(addToTrade, itemID)
    elseif UnitExists("target") and UnitIsPlayer("target") and not UnitIsUnit("target", "player") then
        local address = ns.Transport.UnitAddress("target")
        if askTrade("target", address or "your target", address) then
            ns.Print("Opening a trade with your target. Right-click the item again to add it.")
        end
    else
        ns.Print("Target the customer (or open a trade with them) first, then right-click again.")
    end
end

-- Who the open trade is with, as the trade window knows them.
local function tradePartner()
    if trade and trade.name then
        return trade.name
    end
    return ns.Transport.UnitAddress("NPC")
end

-- Whether a trade with them is open, so a click on their order puts it in
-- (an order's button then says "Fill") rather than opening one.
function Shop.OrderReady(entry)
    return tradeIsOpen() and entry and trade and trade.target
        and peerKey(trade.target) == peerKey(entry.fullName or entry.name) or false
end

-- Return a full stack's item and name. A partial stack occupies a trade
-- slot but cannot fulfill an order.
local function tradeSlot(index)
    local name, _, quantity = GetTradePlayerItemInfo(index)
    if not name then return end
    local link = GetTradePlayerItemLink and GetTradePlayerItemLink(index)
    local itemID = type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
    return name, itemID, (tonumber(quantity) or 0) >= STACK
end

-- Some clients expose a slot's name before its link. Only a unique name
-- identifies a bag item well enough to use that item's level requirement.
local function tradeGoods(current)
    -- The last stack of a rank may leave the bags before settlement.
    local goods = current.goods or {}
    for _, good in ipairs(Shop.ScanGoods()) do
        goods[good.itemID] = good
        local named = goods[good.name]
        if named == nil then
            goods[good.name] = good
        elseif named and named.itemID ~= good.itemID then
            goods[good.name] = false
        end
    end
    current.goods = goods
    return goods
end

-- Keep a snapshot while the trade window can still identify its stacks.
-- Either mutual acceptance or the trade-complete message may arrive first.
local function checkFilledSlots(current, changedSlot)
    if not current or current.done or current.closed or not tradeIsOpen() or not GetTradePlayerItemInfo then return end
    local goods
    for index, stack in pairs(current.fills) do
        if not changedSlot or changedSlot == index then
            local name, id, full = tradeSlot(index)
            if full and not id then
                goods = goods or tradeGoods(current)
                local good = goods[name]
                id = good and good.itemID
            end
            stack.present = full and id == stack.itemID
        end
    end
end

-- The tooltip and Fill count the same usable stacks. A click assigns each
-- matching slot to this order, including a stack from an expired order.
local function tradeHolds(entry, claim)
    local goods = tradeGoods(trade)
    if claim then
        -- The buyer may have changed the quantity or level since the last Fill.
        for index, stack in pairs(trade.fills) do
            if latestEntry(stack.entry) == entry then trade.fills[index] = nil end
        end
    end
    local inTrade, free = { water = 0, food = 0 }, {}
    for index = 1, 6 do
        local name, itemID, full = tradeSlot(index)
        if not name then
            free[#free + 1] = index
        elseif full then
            local good = goods[itemID or name]
            local kind = good and good.kind
            local wanted = entry.order[kind] or 0
            if wanted > 0 and inTrade[kind] < wanted and meetsOrderLevel(good.itemID, orderCap(entry, kind)) then
                inTrade[kind] = inTrade[kind] + 1
                if claim then trade.fills[index] = { entry = entry, kind = kind, itemID = good.itemID, present = true } end
            end
        end
    end
    return inTrade, free
end

local MANUAL_FILL = "This client can't put items in a trade for you. Drag the stacks in yourself."
local function fillUnavailable()
    if trade.done or trade.closed then return "Trade finished." end
    if trade.accepted then return "Both players have accepted this trade." end
    if not (C_Container and C_Container.PickupContainerItem and ClickTradeButton and GetTradePlayerItemInfo and ClearCursor) then
        return MANUAL_FILL
    end
end

-- With their trade open: how many stacks a click would put in now, how many
-- the order is still missing from the trade, and how many trade slots are free.
local function fillCount(entry)
    local inTrade, free = tradeHolds(entry)
    local n, missingAll = 0, 0
    for _, kind in ipairs(ORDER_KINDS) do
        local missing = (entry.order[kind] or 0) - inTrade[kind]
        if missing > 0 then
            missingAll = missingAll + missing
            n = n + math.min(missing, #stacksFor(kind, orderCap(entry, kind)))
        end
    end
    return math.min(n, #free), missingAll, #free
end

-- Whether everything they ordered is ready to hand over (2.12.1): the full stacks
-- Fill would use from your bags, and those already in an open trade with them. One
-- trade holds six, so six are enough for a bigger order.
function Shop.OrderStocked(entry)
    if not (C_Container and C_Container.GetContainerNumSlots) then return true end -- can't count here
    local inTrade = GetTradePlayerItemInfo and Shop.OrderReady(entry) and tradeHolds(entry) or { water = 0, food = 0 }
    local want, have = 0, 0
    for _, kind in ipairs(ORDER_KINDS) do
        local n = entry.order[kind] or 0
        want = want + n
        have = have + math.min(n, inTrade[kind] + #stacksFor(kind, orderCap(entry, kind)))
    end
    return have >= math.min(want, 6)
end

-- The order button's tooltip, as { text, r, g, b } lines: what filling it
-- would give from the bags, your price each and in all, and what a click
-- does now: open a trade with them, or put in what's missing.
function Shop.OrderTooltip(entry)
    local lines = { { Shop.OrderText(entry.order) .. " for " .. entry.name } }
    if entry.byButton then -- not an order, so it doesn't read like one (2.12.1)
        lines = { { "Give " .. entry.name .. " water" },
            { "Not an order. This button is here for every customer in your group.", 0.6, 0.6, 0.6 } }
    end
    local total = 0
    for _, part in ipairs(orderPlan(entry)) do
        for _, item in ipairs(part.items) do
            local price = item.price > 0 and (", " .. ns.Money(item.price) .. " a stack") or ""
            total = total + item.price * item.n
            lines[#lines + 1] = { item.n .. " x " .. item.name .. (item.level > 0 and (" (level " .. item.level .. ")") or "")
                .. price, 0.8, 0.8, 0.8 }
        end
        if part.got == 0 then
            lines[#lines + 1] = { noneText(part), 1, 0.5, 0.3 }
        elseif part.got < part.want then
            lines[#lines + 1] = { "Only " .. part.got .. " of the " .. part.want .. " stacks of " .. part.kind .. " in your bags",
                                  1, 0.5, 0.3 }
        end
    end
    lines[#lines + 1] = total > 0 and { "Your price: " .. ns.Money(total) .. " in all", 1, 0.82, 0 }
        or { "No price set: they tip what they like", 0.6, 0.6, 0.6 }
    local action = "Click: open a trade with them"
    if Shop.OrderReady(entry) then
        action = fillUnavailable()
        if not action then
            local n, missing, free = fillCount(entry)
            action = n > 0 and ("Click: put in " .. n .. (n == 1 and " stack" or " stacks"))
                or missing == 0 and "Click: nothing more to put in, it's all in the trade"
                or free == 0 and "Click: nothing more to put in, the trade window is full"
                or "Click: nothing more to put in, none in your bags"
        end
    end
    lines[#lines + 1] = { action, 0.8, 0.8, 0.8 }
    lines[#lines + 1] = { "You still accept the trade yourself.", 0.6, 0.6, 0.6 }
    return lines
end

-- The water button on a customer's row (2.11.0), for anyone in your group whose
-- row has no order button: your own amount from Settings, as an order that
-- lives only for the click or the tooltip. Nothing about it is kept with the
-- customer or the trade, so their orders, sales and thanks stay as if you had
-- dragged the stacks in. nil where there's no such button.
function Shop.WaterButton(entry)
    if not entry or not entry.joined or ns.db.orders and entry.order then return nil end
    local n = tonumber(ns.db.waterButtonStacks) or 1
    return { name = entry.name, fullName = entry.fullName, demo = entry.demo, byButton = true,
             order = { water = math.max(1, math.min(6, math.floor(n))) } }
end

-- Puts what an order is still missing into the open trade, which the caller
-- has checked is with them. What the trade already holds counts, so a second
-- click adds only the rest. Bag and trade slots are each used once per fill
-- rather than trusting the game's lock flags, which can lag within a frame.
-- Never accepts the trade and never touches money: that stays with you.
local function fillTrade(entry)
    local reason = fillUnavailable()
    if reason then
        ns.Print(reason)
        return
    end
    local inTrade, free = tradeHolds(entry, not entry.byButton)
    local missingAll, full = 0, false
    for _, kind in ipairs(ORDER_KINDS) do
        local missing = (entry.order[kind] or 0) - inTrade[kind]
        local cap = orderCap(entry, kind)
        if missing > 0 then
            missingAll = missingAll + missing
            local stacks, put = stacksFor(kind, cap), 0
            if #stacks == 0 then
                ns.Print(noneText({ kind = kind, cap = cap }) .. " Conjure some, then click again.")
            end
            for _, stack in ipairs(stacks) do
                if put >= missing then
                    break
                elseif not free[1] then
                    full = true
                    break
                end
                ClearCursor()
                C_Container.PickupContainerItem(stack.bag, stack.slot)
                local index = table.remove(free, 1)
                ClickTradeButton(index)
                if not entry.byButton then trade.fills[index] = { entry = entry, kind = kind, itemID = stack.itemID } end
                put = put + 1
            end
            if #stacks > 0 and put < missing and not full then
                ns.Print("Put in " .. put .. " of the " .. missing .. " stacks of " .. kind .. ": that's all you have"
                    .. (cap and (" for level " .. cap) or "") .. ".")
            end
        end
    end
    if full then
        ns.Print("The trade window is full.")
    elseif missingAll == 0 then
        ns.Print(entry.byButton and "The water is already in the trade." or entry.name .. "'s order is already in the trade.")
    end
    checkFilledSlots(trade)
    for _, stack in pairs(trade.fills) do
        if stack.entry == entry then associateTrade(trade, entry); break end
    end
end

-- Whether the game says they're out of trade range: out of sight, or not
-- within trading distance. Anything else is "don't know" and the trade is
-- tried, so the game answers: a nil, a secret value, an error, a missing API,
-- or combat, when newer clients restrict the distance check.
local function tooFar(unit)
    local visible = UnitIsVisible and UnitIsVisible(unit)
    if not ns.IsSecret(visible) and visible == false then
        return true
    end
    if CheckInteractDistance and not InCombatLockdown() then
        local fine, near = pcall(CheckInteractDistance, unit, 2) -- 2: trade distance
        return fine and not ns.IsSecret(near) and near == false
    end
    return false
end

-- The order button's click, two of them. With no trade open, the first only
-- opens one with their group unit or your target (inside the click). With
-- their trade open (that one, or one they opened), a click puts the order in.
-- Nothing else opens a trade or moves an item for an order: no timer, no
-- event, TRADE_SHOW included.
function Shop.FillOrder(entry)
    if not (entry and entry.order and (ns.db.orders or entry.byButton)) or entry.demo then
        return
    end
    local again = entry.byButton and "Water again" or "their order again"
    if tradeIsOpen() then
        if not Shop.OrderReady(entry) then
            local partner = tradePartner()
            ns.Print(partner and ("You're trading with " .. partner .. ". Finish that trade, then click " .. (entry.byButton and again or entry.name
                .. "'s order again") .. ".") or "Couldn't tell who the trade is with, so nothing was put in.")
            return
        end
        local ok = pcall(fillTrade, entry)
        if not ok then
            ns.Print("Couldn't put the " .. (entry.byButton and "water" or "order") .. " in. Drag the stacks into the trade yourself.")
        end
        return
    end
    local address = entry.fullName or entry.name
    local unit = findUnit(address) or (targetIs(address) and "target")
    if not (unit and InitiateTrade) then
        ns.Print("Target " .. entry.name .. " (or ask them to open a trade with you), then click " .. again .. ".")
        return
    end
    if tooFar(unit) then
        ns.Print(entry.name .. " is too far away to trade.")
        return
    end
    if askTrade(unit, entry.name, address) then
        ns.Print("Opening a trade with " .. entry.name .. ". Click " .. again .. " to put it in.")
    end
end

-- Right-click on a row's name: opens a trade with them (their group unit or
-- your target), inside the click, once. Nothing else calls this: no timer,
-- no event.
function Shop.TradeWith(entry)
    if not entry or entry.demo then
        return
    end
    if tradeIsOpen() then
        local partner = tradePartner()
        ns.Print(partner and ("You already have a trade open with " .. partner .. ".")
            or "You already have a trade open.")
        return
    end
    local address = entry.fullName or entry.name
    local unit = findUnit(address) or (targetIs(address) and "target")
    if not (unit and InitiateTrade) then
        ns.Print(entry.name .. " isn't in your group or your target. Left-click their name to target them, then"
            .. " right-click again.")
        return
    end
    if tooFar(unit) then
        ns.Print(entry.name .. " is too far away to trade.")
        return
    end
    askTrade(unit, entry.name, address)
end

-- Shift + right-click on a row's name (2.11.0): the chat box, set to whisper them. You type and send it.
function Shop.WhisperTo(entry)
    local name = entry and Shop.ActionName(entry)
    if not name then return end
    name = shortName(name) .. (name:match("%-.*$") or ""):gsub("%s", "") -- the chat box would take a realm's second word for your message
    local open = ChatFrameUtil and ChatFrameUtil.SendTell or ChatFrame_SendTell
    if not (open and pcall(open, name)) then ns.Print("Couldn't open a whisper. Type /w " .. name .. " instead.") end
end

local function onTradeShow()
    local name = ns.Transport.UnitAddress("NPC")
    if not name and TradeFrameRecipientNameText then
        name = TradeFrameRecipientNameText:GetText()
        if type(name) ~= "string" or name == "" or ns.IsSecret(name) then
            name = nil
        end
    end
    if name == UNKNOWNOBJECT then name = nil end
    -- A bare unit address is on our own realm. Expand an abbreviated
    -- character name only within that realm; a shared first name is unknown.
    local entry, ambiguous = entryFor(name, true)
    local target = name
    if ambiguous then
        target = nil
    elseif entry then
        target = shortName(entry.fullName or entry.name) .. (name:match("(%-.+)$") or "")
    end
    tradeAsk.answered(true, name)
    trade = { name = entry and entry.name or (name and shortName(name)), target = target, raw = name,
              ambiguous = ambiguous, money = 0, fills = {} }
    associateTrade(trade, entry)
    readTradeMoney()
    refreshUI() -- their order button now says "Fill"; nothing goes in until it's clicked
end

local function onTradeAccept(playerAccepted, targetAccepted)
    if trade then
        -- the game may report these as 1/0 or true/false
        local both = (playerAccepted == 1 or playerAccepted == true) and (targetAccepted == 1 or targetAccepted == true)
        local before = trade.money
        local wasAccepted = trade.accepted
        trade.accepted = false
        readTradeMoney()
        -- money can't change without clearing both ticks, so a 0 read once
        -- both have accepted is the window emptying, not the real amount
        if both and trade.money == 0 then
            trade.money = before
        end
        -- The roster may remove this ticket between TRADE_CLOSED and the
        -- settlement timer. Freeze the accepted order along with the copper.
        if not both or not wasAccepted then checkFilledSlots(trade) end
        if not both then
            trade.goodsOnly = nil
        elseif not wasAccepted then
            if not trade.closed then snapshotFillLevels(trade) end
            associateTrade(trade)
            trade.goodsOnly = isGoodsSale(trade.entry) == true
        end
        trade.accepted = both
        if both ~= (wasAccepted == true) then refreshUI() end
    end
end

local function onTradeClosed()
    tradeAsk.answered()
    local current = trade
    if current and not current.closed then
        if not current.accepted and not current.done then snapshotFillLevels(current) end
        current.closed = true
    end
    -- TRADE_CLOSED also fires for cancelled trades; only a trade both sides
    -- accepted counts, and the "Trade complete" message usually gets there first.
    C_Timer.After(1, function()
        if current and current.accepted then
            completeTrade(current)
        end
        if trade == current then
            trade = nil
        end
    end)
    refreshUI() -- order buttons go back to what's ordered
end

-- /wooty debug trade: what the game and Wooty know about trades right now.
function Shop.DebugTrade()
    local function yes(value) return value and "yes" or "no" end
    local now = GetTime()
    local shown = tradeIsOpen() and true or false
    local visible = shown and TradeFrame.IsVisible and TradeFrame:IsVisible() and true or false
    local partner = ns.Transport.UnitAddress("NPC") or tradePartner()
    local popup = tradeAsk.boxUp()
    local lines = { ("Trade window shown: %s, visible: %s, with: %s. \"Trade with ...?\" box up: %s."):format(
        yes(shown), yes(visible), partner or "nobody", yes(popup)) }
    local ask = tradeAsk.last
    if ask then
        local state = ask.shown and "its window opened"
            or ask.other and ("a trade with " .. ask.other .. " opened instead")
            or ask.cancelled and "no window followed, so Wooty cancelled it"
            or ask.failed and "the game didn't take it (or someone's request was already up), so nothing to cancel"
            or tradeAsk.pending == ask and "waiting for the window"
            or "no window; the trade ended or another request came first"
        lines[#lines + 1] = ("Wooty's last trade request: %s, %ds ago, %s."):format(ask.name, math.floor(now - ask.at), state)
    else
        lines[#lines + 1] = "Wooty hasn't asked for a trade since the last reload."
    end
    if #tradeAsk.log == 0 then
        lines[#lines + 1] = "No trade events since the last reload."
    end
    for _, e in ipairs(tradeAsk.log) do
        lines[#lines + 1] = ("  %ds ago: %s%s"):format(math.floor(now - e.at), e.event, e.who and (" " .. e.who) or "")
    end
    return lines
end

---------------------------------------------------------------------------
-- Portals and announcements
---------------------------------------------------------------------------
local lastAnnounce = {}

-- What the yell says. A left-click is casting, so it's always "opening". A
-- right-click re-announces a portal that's already up: "is open" while it has
-- more than 30 seconds, "last call" after that.
function Shop.AnnounceText(city, reannounce)
    local left = reannounce and Shop.PortalLeft(city.key) or 0
    local key = "announce"
    if left > 30 then
        key = "announceOpen"
    elseif left >= 3 then
        key = "announceLast"
    end
    return ns.Format(ns.db.messages[key], { destination = city.key, seconds = math.max(5, math.floor(left / 5) * 5),
        short = true })
end

function Shop.Announce(city, force)
    if ns.onCall or ns.MageCalls and ns.MageCalls.HasRide() then return false end
    local now = GetTime()
    if not force and lastAnnounce[city.key] and now - lastAnnounce[city.key] < 8 then
        return false
    end
    local sent = ns.SendChat(Shop.AnnounceText(city, force), ns.db.announceChannel == "SAY" and "SAY" or "YELL")
    if sent then
        lastAnnounce[city.key] = now
        ns.Pst.Advertised()
    end
    return sent
end

do -- a block: this file is near Lua's limit of 200 locals
-- Chat's limit, ending on a whole word; nil when not even one fits.
local function fitChat(text)
    return #text <= 255 and text or text:sub(1, 256):match("^(.*%S)%s")
end

-- How many times words are in text, exactly as written.
local function times(text, words)
    local n, from = 0, 1
    while words ~= "" do -- an empty one is found everywhere, for ever
        local first, last = text:find(words, from, true)
        if not first then return n end
        n, from = n + 1, last + 1
    end
    return n
end

-- Whether another mage's Wooty could take this /yell or /say for a customer's:
-- a food or water order, a portal request, or a city that changes the ticket
-- they hold for you. As the least careful one reads it: a portal word or a
-- city is enough, "selling" doesn't excuse it, and who sent it isn't known.
-- Your own keywords are left out: other mages don't have them.
local function soundsLikeCustomer(text)
    ns.Match.SetCustom(nil)
    local fine, result = pcall(function()
        local parsed = ns.Match.Parse(text)
        return parsed.service or parsed.dest ~= nil or ns.Match.ParseOrder(text, true) ~= nil
    end)
    ns.Match.SetCustom(ns.db) -- put back whatever happened
    return not fine or result
end

-- The food or water yell (2.5.1): a right-click on the bar's Food or Water
-- button. Returns exactly what will be sent, and why if that isn't your own
-- wording; or nil and why nothing will be.
function Shop.SupplyText(kind)
    -- what the order button hands over and the reply to an order quotes: the
    -- best full stack. Without one, the best there is.
    local best = stacksFor(kind)[1]
    local stock = best and Shop.StockPart(kind, best.name, best.level, best.price) or Shop.StockText(nil, kind)
    if not stock then
        for _, entry in ipairs(Shop.ScanGoods()) do
            if entry.kind == kind and entry.count > 0 then
                return nil, "None of the " .. kind .. " in your bags is ticked for sale. Tick it in Settings > Food & Water."
            end
        end
        return nil, "You have no " .. kind .. " in your bags to sell. What you sell is ticked in Settings > Food & Water."
    end
    -- the game can leave an item's name blank for a moment: say "water", not nothing
    stock = stock:gsub("^%s*$", kind):gsub("^%s*%(", kind .. " (")
    -- or the place's: "Mage selling level 55 water!"
    local template, place = ns.db.messages.announceStock, ns.Where(true):gsub("^, ", ""):gsub(", $", "")
    if place == "" then template = template:gsub(" in %%location%%", "") end
    local full = ns.Format(template, { stock = stock, location = place, short = true })
    if not full:find("%S") then
        return nil, "Your food and water yell is empty. Write one in Settings > Messages."
    end
    local text, why = fitChat(full), nil
    if not text or times(text, stock) < times(full, stock) then -- the item or its price was cut
        why = "Your message is too long for chat, so this uses the standard wording."
    elseif place == "" and template:lower():find("%location%", 1, true) then
        why = "The game gives no name for this place right now, so this uses the standard wording."
    elseif soundsLikeCustomer(text) then
        why = "Other mages' Wooty could take your message or location for a customer's, so this uses the standard wording."
    else
        return text
    end
    -- the standard wording, with only the city or zone
    local city = ns.MyCity()
    place = city and ns.CityName(city, true) or ns.MyZone()
    local standard = ns.DefaultMessage("announceStock")
    if place == "" then standard = standard:gsub(" in %%location%%", "") end
    text = ns.Format(standard, { stock = stock, location = place })
    if #text > 255 or soundsLikeCustomer(text) then
        return nil, "Other mages' Wooty could take this for a customer's, even in the standard wording, so your " .. kind
            .. " can't be announced here."
    end
    return text, why
end

local SUPPLY_GAP = 3 -- seconds: a double-click yells once
local lastSupply = {}

-- What a right-click would do right now, for the click and the tooltip alike:
-- as Shop.SupplyText, but nil and why while yells are paused.
function Shop.SupplyNow(kind)
    if ns.UI.DemoOn and ns.UI.DemoOn() then
        return nil, "Demo is on, so the Food and Water buttons don't yell. Click Clear demo to use them."
    elseif ns.onCall or ns.MageCalls and ns.MageCalls.HasRide() then
        return nil, "Food and water yells are paused during On call and while finishing a ride."
    elseif ns.ChatLocked() then
        return nil, "The game has locked chat for now, so your " .. kind .. " can't be announced. Try again in a moment."
    end
    return Shop.SupplyText(kind)
end

function Shop.AnnounceSupply(kind)
    local now = GetTime()
    if lastSupply[kind] and now - lastSupply[kind] < SUPPLY_GAP then return false end
    local text, why = Shop.SupplyNow(kind)
    if not text then
        ns.Print(why)
        return false
    end
    local sent = ns.SendChat(text, ns.db.announceChannel == "SAY" and "SAY" or "YELL")
    if sent then
        lastSupply[kind] = now
        ns.Pst.Advertised()
        if why then ns.Print(why) end
    end
    return sent
end
end

-- Marking uses secure actions configured by UI.lua. Slash commands are
-- insecure Lua even when typed; they can open the shop but cannot set a
-- restricted marker. Explain the required click rather than attempting it.
function Shop.MarkSelf()
    if not ns.db.markSelf or not IsInGroup() then return end
    if IsInRaid() and not (UnitIsGroupLeader("player") or (UnitIsGroupAssistant and UnitIsGroupAssistant("player"))) then return end
    ns.Print("To mark yourself, click a portal button or close and reopen the shop from the bar (out of combat).")
end

-- The channel advert. Channel chat needs a key press or click, so this only
-- runs from the bar's AD button or, with the repeat ticked, from Shop.OnInput.
local AD_GAP = 30
local lastAd = -AD_GAP
local adRetryAt = 0 -- a repeat that posted nowhere waits until then

function Shop.AdText()
    local names = {}
    for _, city in ipairs(ns.myPortals or {}) do
        if ns.DestEnabled(city.key) and city.key ~= ns.MyCity() then
            names[#names + 1] = ns.CityName(city.key, true)
        end
    end
    local text = ns.Format(ns.db.messages.ad, { portals = table.concat(names, ", "), short = true })
    local stock = ns.db.adStock and Shop.StockText()
    if stock then
        local longer = text .. " " .. ns.Format(ns.db.messages.adStock, { stock = stock })
        if #longer <= 255 then -- chat's limit; drop the food line rather than cut it mid-word
            text = longer
        end
    end
    return text
end

function Shop.AdWait()
    return math.max(0, math.ceil(AD_GAP - (GetTime() - lastAd)))
end

-- Every chat channel you're in right now: { id, name, key }. The built-in ones
-- use fixed keys; anything else (World, a custom channel) is keyed by name.
-- Every chat channel you're in, by its /number. Each gets its own advert tick
-- box, keyed by name with any " - City" part dropped so it survives zoning.
-- includeHidden: count the hidden WootyNet data channel too (for the
-- game's channel limit). Adverts and channel lists never see it.
function Shop.JoinedChannels(includeHidden)
    local found, seen = {}, {}
    local function add(id, name)
        if type(id) ~= "number" or id <= 0 or type(name) ~= "string" or name == "" or seen[id] then
            return
        end
        if not includeHidden and ns.Net.IsOurs(nil, name) then
            return
        end
        seen[id] = true
        local base = name:gsub("%s+%-%s+.*$", "")
        local key = "c:" .. base:lower()
        if ns.db.adChannels[key] == nil then -- first sighting: carry over the old General/Trade/LFG/Defense ticks
            local legacy = channelSource(nil, base)
            ns.db.adChannels[key] = legacy ~= "OTHER" and ns.db.adChannels[legacy] or false
        end
        found[#found + 1] = { id = id, name = name, key = key }
    end
    if GetChannelList then
        local list = { GetChannelList() }
        for i = 1, #list - 1 do
            if type(list[i]) == "number" and type(list[i + 1]) == "string" then
                add(list[i], list[i + 1])
            end
        end
    end
    if GetChannelName then -- some channels are missing from the list above; ask slot by slot
        for slot = 1, ns.MAX_CHANNELS do
            local id, name = GetChannelName(slot)
            add(id, name)
        end
    end
    table.sort(found, function(x, y)
        return x.id < y.id
    end)
    return found
end

-- Returns how many places it posted to. quiet: the repeat on a key press,
-- which says nothing unless it posted.
function Shop.Advertise(quiet)
    if ns.customerMode ~= false then return 0 end
    if ns.onCall or ns.MageCalls and ns.MageCalls.HasRide() then
        if not quiet then ns.Print("Shop adverts are paused during On call and while finishing a ride.") end
        return 0
    end
    if Shop.AdWait() > 0 then
        if not quiet then
            ns.Print("Advert posted a moment ago. Wait " .. Shop.AdWait() .. "s so you don't get reported for spam.")
        end
        return 0
    end
    local want = ns.db.adChannels
    local text, posted, here = Shop.AdText(), {}, {}
    local selected = false
    local function post(label, key, kind, target)
        selected = true
        if ns.SendChat(text, kind, target, key, not quiet) then
            posted[#posted + 1] = label
        end
    end
    for _, channel in ipairs(Shop.JoinedChannels()) do
        here[channel.key] = true
        if want[channel.key] then
            post(channel.name, channel.key, "CHANNEL", channel.id)
        end
    end
    for _, kind in ipairs({ "YELL", "SAY" }) do
        if want[kind] then
            post("/" .. kind:lower(), kind, kind)
        end
    end
    local missing = {}
    for key, on in pairs(want) do
        if on and key:find("^c:") and not here[key] then
            missing[#missing + 1] = key:sub(3)
        end
    end
    if #posted > 0 then
        lastAd = GetTime()
        ns.Pst.Advertised()
        ns.Print((quiet and "Repeat advert" or "Advert") .. " posted to " .. table.concat(posted, ", ") .. ".")
    end
    if quiet then
        return #posted
    end
    if #missing > 0 then
        ns.Print("Not in " .. table.concat(missing, ", ") .. " here, so skipped.")
    elseif not selected then
        ns.Print("No advert channels ticked. See Settings > Messages.")
    end
    return #posted
end

---------------------------------------------------------------------------
-- Repeat advert (opt-in): once the gap has passed the advert is due, and the
-- player's next key press or click on the game world posts it. Timers and
-- events only ever show the countdown.
---------------------------------------------------------------------------
function Shop.AdRepeatGap()
    return math.max(60, AD_GAP, tonumber(ns.db.adRepeatEvery) or 90)
end

-- Why a due repeat should wait, or nil.
local function adPause()
    if not shopIntake() then return "finishing a call" end
    if InCombatLockdown() or (UnitAffectingCombat and UnitAffectingCombat("player")) then
        return "in combat"
    elseif UnitIsAFK and UnitIsAFK("player") then
        return "you're AFK"
    elseif UnitIsDeadOrGhost("player") then
        return "you're dead"
    end
    local now = GetTime()
    for _, untilTime in pairs(ns.portalOpenUntil) do
        if untilTime > now then
            return "a portal is open"
        end
    end
    for _, ticket in pairs(ns.tickets) do
        if ticket.joined then
            return "a customer is in your party"
        end
    end
    if next(notMine) then -- e.g. a customer whose x didn't remove them: still here until they leave
        return "a customer is in your party"
    end
    if (GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus())
        or (ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow()) then
        return "you're typing"
    end
end

local function adDueIn()
    return math.max(lastAd, adFrom) + Shop.AdRepeatGap() - GetTime()
end

-- "off", "closed", "waiting" + seconds, "paused" + reason, or "due".
function Shop.AdRepeatState()
    if not (ns.db and ns.db.adRepeat) then
        return "off"
    elseif not ns.open then
        return "closed"
    end
    local left = adDueIn()
    if left > 0 then
        return "waiting", math.ceil(left)
    end
    local reason = adPause()
    if reason then
        return "paused", reason
    end
    return "due"
end

-- Runs on every key press and world click, so the cheap checks go first.
-- The only place a repeat advert is posted.
function Shop.OnInput()
    if not (ns.db and ns.db.adRepeat and ns.open) or adDueIn() > 0 or GetTime() < adRetryAt then
        return
    end
    if Shop.AdRepeatState() == "due" and Shop.Advertise(true) == 0 then
        adRetryAt = GetTime() + AD_GAP -- nothing ticked or joined: don't try again on every key
    end
end

-- The game only lets add-ons post in channels during a key press or click.
-- Posting a due advert on the next key press is the approach the PortalShop
-- add-on (MIT) uses; this code is our own. Made only once the repeat is
-- ticked, so players who never tick it never get the frame.
local input, inputPending
function Shop.ListenForInput()
    if input then
        return
    end
    if InCombatLockdown() then
        inputPending = true -- SetPropagateKeyboardInput is blocked in combat; PLAYER_REGEN_ENABLED finishes this
        return
    end
    inputPending = nil
    input = CreateFrame("Frame", "WootyPortalsInput", UIParent)
    local function onInput()
        pcall(Shop.OnInput) -- still inside the key press; an error here must not break input
    end
    -- Every key goes on to the game. Without the propagate switch a keyboard
    -- frame would swallow every key, so old clients get world clicks only.
    if input.SetPropagateKeyboardInput then
        input:SetPropagateKeyboardInput(true)
        input:SetScript("OnKeyDown", onInput)
        input:EnableKeyboard(true)
    end
    if WorldFrame and WorldFrame.HookScript then
        WorldFrame:HookScript("OnMouseDown", onInput)
    end
end

-- The settings tick box.
function Shop.SetAdRepeat(on)
    if on then
        adFrom = GetTime() -- never due the moment it's ticked
        Shop.ListenForInput()
        if not ns.db.adRepeatWarned then
            ns.Print("Repeat advert is on: once the gap has passed, your next key press or click on the world posts it. Frequent adverts get players reported and silenced, so keep the gap long.")
            ns.db.adRepeatWarned = true
        end
    end
    refreshUI()
end

-- Whether clicking the portal button right now can start a cast. Checked so
-- the yell doesn't go out for a click that did nothing.
function Shop.CanCast(city)
    if not city.known or UnitIsDeadOrGhost("player") then
        return false
    end
    -- the speed is a secret value when the game restricts unit stats: then it
    -- can't be compared, and only the usability check below decides
    local speed = GetUnitSpeed and GetUnitSpeed("player")
    if not ns.IsSecret(speed) and type(speed) == "number" and speed > 0 then
        return false
    end
    local spell = city.castID or city.castName or city.spellName
    local usable
    if C_Spell and C_Spell.IsSpellUsable then
        usable = C_Spell.IsSpellUsable(spell)
    elseif IsUsableSpell then
        usable = IsUsableSpell(spell)
    else
        usable = true
    end
    if ns.IsSecret(usable) then
        return true
    end
    return usable and true or false
end

-- The city of a portal spell of mine, or nil: by spell ID (the one learned,
-- or either of the city's own), then by the client's own name for the spell,
-- which on a non-English client isn't "Portal: <city>", then by that English name.
local function portalCity(unit, spellID)
    if unit ~= "player" or spellID == nil or ns.IsSecret(spellID) then
        return nil
    end
    for _, city in ipairs(ns.CITIES) do
        if spellID == city.castID or spellID == city.spellID or spellID == city.hordeSpellID then
            return city.key
        end
    end
    local name = ns.SpellName(spellID)
    if ns.IsSecret(name) or type(name) ~= "string" then
        return nil
    end
    for _, city in ipairs(ns.CITIES) do
        if city.castName and name == city.castName then
            return city.key
        end
    end
    local key = name:match("^Portal: (.+)$")
    return key and ns.CityByKey[key] and key or nil
end

-- A portal cast begins: count the runes, to see afterwards whether it used one.
local function onSpellcastStart(unit, _, spellID)
    if portalCity(unit, spellID) then
        Shop.RunesBeforeCast()
    end
end

local function onSpellcast(unit, _, spellID)
    local key = portalCity(unit, spellID)
    if key then
        local cast
        if ns.open or next(ns.tickets) then
            cast = ns.Stats.Cast(key) -- a portal for yourself with the shop closed isn't a shop cost
        end
        Shop.RunesAfterCast(cast)
        local portal = recordPortal(key)
        portal.sold = cast -- what its rune cost, for a prepaid customer's list
        ns.afkCount = 0
        for _, ticket in pairs(ns.tickets) do
            if ticket.joined and (not ticket.dest or ticket.dest == key)
                and observePortal(ticket, findUnit(ticket.fullName or ticket.name), portal) then
                if not ticket.dest then
                    ticket.dest = key
                    if ticket.sale and not ticket.sale.d and not ticket.sale.goodsOnly then ticket.sale.d = key end
                end
            end
        end
        if ns.db.send.portalUp then
            portalNotice(key, portal, ns.Format(ns.db.messages.portalUp, { destination = key }))
        end
        if ns.UI and ns.UI.Refresh then
            ns.UI.Refresh()
        end
        if ns.UI and ns.UI.PortalCast then
            ns.UI.PortalCast(key)
        end
    end
end

---------------------------------------------------------------------------
-- Community channel: a temporary chat channel where players ask for portals
-- (invited like any other channel) and mages swap tips. On by default, per
-- character. Joined as temporary so nothing stays behind once the addon is
-- gone; the addon rejoins it at each login while the setting is on.
---------------------------------------------------------------------------
local Channel = { NAME = "WootyPortals", MAX = ns.MAX_CHANNELS }
ns.Channel = Channel
-- this session only: stopped = refused, left by hand, or kicked; no more automatic joins.
-- prompt = the one-time question is waiting for combat to end; wait and showing
-- number the newest pending ask and the newest showing; unseen = showings the
-- game closed before they could be read
local session = { stopped = false, needsClick = false, joining = false, retries = 0, prompt = false,
                  wait = 0, showing = 0, unseen = 0 }
local OFF_HINT = "Turn it off with /wooty channel off or the tick box in Settings."
-- notices meaning the server won't let us in; each is said once, then we stop
local REFUSED = {
    WRONG_PASSWORD = "The WootyPortals channel has a password now, so Wooty Portals can't join it.",
    BANNED = "You're banned from the WootyPortals channel, so Wooty Portals won't try to join it.",
    INVALID_NAME = "The game won't allow a channel named WootyPortals here.",
    NOT_ALLOWED_IN_CHANNEL = "The game won't let you into the WootyPortals channel.",
    TRIAL_RESTRICTED = "Trial accounts can't join custom channels like WootyPortals.",
}

function Channel.On()
    return ns.char and ns.char.channel and true or false
end

-- this channel's /number, or nil when we're not in it
function Channel.Id()
    local id = GetChannelName and GetChannelName(Channel.NAME)
    if ns.IsSecret(id) or type(id) ~= "number" or id <= 0 then
        return nil
    end
    return id
end

function Channel.IsOurs(baseName, channelName)
    if ns.IsSecret(baseName, channelName) then
        return false
    end
    local name = type(baseName) == "string" and baseName ~= "" and baseName
        or (type(channelName) == "string" and channelName:gsub("^%d+%.%s*", "")) or ""
    return name:lower() == Channel.NAME:lower()
end

-- The native request composer and the mage bar recognize the same public
-- channels. A custom channel containing "trade" may be private.
local requestSources = { general = "GENERAL", trade = "TRADE", lookingforgroup = "LFG" }
for key, source in pairs({ GENERAL = "GENERAL", TRADE = "TRADE", LOOKING_FOR_GROUP = "LFG" }) do
    local name = _G[key]
    if type(name) == "string" then requestSources[name:lower()] = source end
end
function Channel.RequestSource(id, baseName, channelName)
    if Channel.IsOurs(baseName, channelName) then return "WOOTY" end
    if id == 1 then return "GENERAL" end
    if id == 2 or id == 42 or id == 46 then return "TRADE" end
    if id == 26 then return "LFG" end
    local name = type(baseName) == "string" and baseName ~= "" and baseName or channelName
    if type(name) == "string" then
        return requestSources[name:gsub("^%d+%.%s*", ""):gsub("%s+%-%s+.*$", ""):lower()]
    end
end

local function stop(message)
    if session.stopped then
        return
    end
    session.stopped, session.needsClick = true, false
    if message then
        ns.Print(message .. " " .. OFF_HINT)
    end
end

local function generalJoined()
    for slot = 1, ns.MAX_CHANNELS do
        local id, name = GetChannelName(slot)
        if type(id) == "number" and id > 0 and type(name) == "string" and name:find("^General") then
            return true
        end
    end
    return false
end

-- Too early to take a number: /1 or /2 is still free, so General or Trade may be on
-- its way (2.12.1). Counts in ten channels or more, and after an On call click; a wait
-- of 90 seconds, as WootyNet's, ends it until both are taken again.
local function early()
    local free = false
    for slot = 1, 2 do
        local id = GetChannelName(slot)
        free = free or ns.IsSecret(id) or type(id) ~= "number" or id <= 0
    end
    if not free then session.waitedOut = false end
    return free and not session.waitedOut and (session.both or #Shop.JoinedChannels(true) >= 10)
end

-- does this chat frame's tab already hold our channel?
local function listed(chatFrame)
    if type(chatFrame.channelList) ~= "table" then
        return false
    end
    for _, name in pairs(chatFrame.channelList) do
        if type(name) == "string" and name:lower() == Channel.NAME:lower() then
            return true
        end
    end
    return false
end

-- is our channel among this chat window's saved channels (the tick boxes in the
-- tab's chat settings)? true or false, or nil when the client can't say
local function inWindow(chatFrame)
    if type(GetChatWindowChannels) ~= "function" or type(chatFrame.GetID) ~= "function" then
        return nil
    end
    local function find(...) -- name1, zone1, name2, zone2, ...
        for i = 1, select("#", ...), 2 do
            local name = select(i, ...)
            if not ns.IsSecret(name) and type(name) == "string" and name:lower() == Channel.NAME:lower() then
                return true
            end
        end
        return false
    end
    local fine, found = pcall(function()
        return find(GetChatWindowChannels(chatFrame:GetID()))
    end)
    if not fine then
        return nil
    end
    return found
end

-- Ways to add a channel to a chat tab, tried in turn: the global older clients
-- have, the frame method current ones have, and the saved setting that method
-- ticks. A missing or broken one just fails in its pcall and the next is tried.
local ADDERS = {
    function(chatFrame) return ChatFrame_AddChannel(chatFrame, Channel.NAME) end,
    function(chatFrame) return chatFrame:AddChannel(Channel.NAME) end,
    function(chatFrame) return AddChatWindowChannel(chatFrame:GetID(), Channel.NAME) end,
}

-- Joining doesn't put the channel in any chat tab, so add it to the main one,
-- once per character: the tab keeps it by name across logins, and a player who
-- removes it there keeps it removed. If the client can't, try again next join.
local function showInChat()
    if ns.char.channelShown or not Channel.On() or not Channel.Id() then
        return
    end
    local chatFrame = DEFAULT_CHAT_FRAME or ChatFrame1
    if type(chatFrame) ~= "table" then
        return
    end
    -- the tab's live list decides what is drawn, so it wins over the saved
    -- tick boxes; those only count on a client whose frames have no list
    local live = type(chatFrame.channelList) == "table"
    local function present()
        if live then
            return listed(chatFrame)
        end
        return inWindow(chatFrame) == true
    end
    local fine, result = pcall(function()
        if present() then
            return "present"
        end
        -- with nothing to look at afterwards, the call's own answer is all there is
        local blind = not live and inWindow(chatFrame) == nil
        for _, add in ipairs(ADDERS) do
            local called, answer = pcall(add, chatFrame)
            if (blind and called and answer) or (not blind and present()) then
                return "added"
            end
        end
        if inWindow(chatFrame) == true then -- ticked but not in the live list: it shows from the next reload
            return "added"
        end
    end)
    if not fine or not result then
        return -- quietly here; the retries end in one hint if it never shows
    end
    ns.char.channelShown = true
    if result == "added" and ns.char.channelWelcomed then -- new characters hear it in the welcome line
        ns.Print("The WootyPortals channel now shows in your main chat tab. Hide it there in the tab's chat settings, or leave with /wooty channel off.")
    end
end

local HINT = "Couldn't add the WootyPortals channel to your chat tab. To see it: right-click the General tab, Settings, Channels, and tick WootyPortals."

-- one look of the retry chain; session.retries > 0 exactly while one is pending
local function retryShow()
    session.retries = session.retries - 1
    if ns.char.channelShown or not Channel.On() then
        session.retries = 0
        return
    end
    showInChat()
    if ns.char.channelShown then
        session.retries = 0
    elseif session.retries > 0 then
        C_Timer.After(2, retryShow)
    elseif Channel.Id() and not ns.char.channelHinted then -- in the channel, still not shown: say how, once
        ns.char.channelHinted = true
        ns.Print(HINT)
    end
end

-- Show it now, or keep looking every 2 s for about 10 s: the /number can lag
-- the join notice. One chain at a time; a new reason to look refills it.
local function showSoon()
    showInChat()
    if ns.char.channelShown or not Channel.On() then
        return
    end
    local running = session.retries > 0
    session.retries = 5
    if not running then
        C_Timer.After(2, retryShow)
    end
end

-- fromClick: a click or typed command, the moment the game surely lets an addon join
function Channel.Join(fromClick)
    if not Channel.On() then
        return
    end
    if Channel.Id() then -- already in (a /reload, or joined by hand): just make sure it shows
        showSoon()
        return
    end
    -- A hardware click can retry an unconfirmed timer join. Other attempts
    -- share the current request until its result or five-second timeout.
    if session.stopped or session.joining and (not fromClick or session.joining.fromClick) then
        return
    end
    if early() then return end -- the wait below, or a later click, joins
    if #Shop.JoinedChannels(true) >= Channel.MAX then
        stop("You're in " .. Channel.MAX .. " chat channels, the game's limit, so Wooty Portals didn't join WootyPortals. Leave one and type /wooty channel on.")
        return
    end
    local join = JoinTemporaryChannel or JoinChannelByName
    if not join then
        return
    end
    local attempt = { fromClick = fromClick }
    session.joining, session.needsClick, session.askedAt = attempt, false, GetTime()
    pcall(join, Channel.NAME)
    C_Timer.After(5, function()
        if session.joining ~= attempt then return end
        session.joining = false
        if Channel.Id() then
            showSoon() -- the join notice may have come before the /number could be read
            return
        end
        if session.stopped or not Channel.On() then
            return
        end
        if fromClick then -- a click didn't get us in either: say so once
            stop("Couldn't join the WootyPortals channel.")
        else -- a timer may not be allowed to join; try again on the next click of the bar
            session.needsClick = true
        end
    end)
end

-- The channel is on and its join may still come (WootyNet waits for it,
-- so WootyPortals keeps its usual number).
function Channel.Waiting()
    if not Channel.On() or Channel.Id() or session.stopped then return false end
    -- An unanswered join can still land for up to 30 seconds after it was asked.
    if session.needsClick then return session.askedAt ~= nil and GetTime() - session.askedAt < 30 end
    return true
end

-- every bar click: finishes a join the login timer couldn't do
function Channel.OnClick()
    if session.needsClick then
        Channel.Join(true)
    end
    ns.Net.OnClick()
end

-- Going On call: join now, but never as /1 or /2 before General and Trade are there.
function Channel.ClickJoin()
    session.both = Channel.On() and not Channel.Id()
    if session.both and early() then
        if not session.needsClick then Channel.Schedule() else session.both = false end -- tried already: a later click
        return
    end
    session.both = false
    Channel.Join(true)
end

-- About 10 seconds after login, once General is there so General and Trade
-- keep /1 and /2. Out in the world without a General, join after a minute anyway.
function Channel.Schedule()
    if session.scheduled then return end
    session.scheduled = true
    local waited = 0
    local function try()
        if not Channel.On() or session.stopped then
            session.scheduled, session.both = false, false
            return
        end
        local wait = early()
        if waited >= 90 or not wait and (waited >= 60 or generalJoined()) then
            session.waitedOut = wait
            session.scheduled, session.both = false, false
            Channel.Join(false)
        else
            waited = waited + 2
            C_Timer.After(2, try)
        end
    end
    C_Timer.After(10, try)
end

-- the one-time question is settled for this character
local function markPrompted()
    ns.char.channelPrompted = true
    ns.char.channelPromptTries = nil -- so clearing channelPrompted by hand asks afresh
end

function Channel.Set(on)
    markPrompted() -- the player has decided, so don't ask later
    session.prompt = false
    ns.char.channel = on and true or false
    if on then
        session.stopped = false -- the player's own word, so try again
        ns.char.channelShown = false -- and show it in the main chat tab again
        ns.char.channelHinted = false -- with the how-to line again if that fails
        if generalJoined() and not early() then
            Channel.Join(true) -- if already in, this just shows it
        else -- just logged in: wait for General so it keeps /1
            showSoon() -- if already in, show it now
            Channel.Schedule()
        end
    elseif Channel.Id() and LeaveChannelByName then
        session.needsClick = false
        LeaveChannelByName(Channel.NAME)
    end
end

-- The one-time "join the channel?" question; never in combat, so then it
-- waits for the fight to end. It counts as asked once answered or after a
-- second on screen, so Escape after that leaves the setting on and it's never
-- shown again. The game closes every window at a loading screen: a showing
-- closed sooner wasn't seen, so it's shown once more this session, and again
-- at later logins until PROMPT_TRIES such showings.
local PROMPT_TRIES = 6
local ask -- below; a showing closed unseen asks again

-- ask 3 s after the newest call, so a run of loading screens shows it once
local function askSoon()
    session.prompt = false -- this wait owns the ask now, not the end of a fight
    session.wait = session.wait + 1
    local wait = session.wait
    C_Timer.After(3, function()
        if wait == session.wait then
            ask()
        end
    end)
end

-- closed without Join or Not now
local function dismissed()
    if ns.char.channelPrompted then
        return -- seen for a second (or decided elsewhere): Escape is an answer
    end
    ns.char.channelPromptTries = (ns.char.channelPromptTries or 0) + 1
    session.unseen = session.unseen + 1
    askSoon()
end

-- The tour (Options) takes the place of the question until it's finished or
-- skipped: once a session, at most TOUR_LOGINS logins, the channel left as it
-- is (on by default) and its tick on the tour's last page.
local TOUR_LOGINS = 3
local function tourDue()
    return ns.Options and ns.Options.TourDone and not ns.Options.TourDone() and not session.tourShown
end

-- What's new (Core's ns.WHATS_NEW): once per role after an update, when
-- the mage's channel question is settled. An upgrade gets release-specific
-- setup. A manual window already on screen takes priority. A second visible
-- counts as seen. A loading screen can close it sooner, so retry that showing.
local function newsDue()
    return ns.UnseenReleases() > 0
end

function ask()
    local channelSettled = ns.customerMode or ns.char.channelPrompted
    local update = newsDue()
    local tour = not update and tourDue()
    local news = update and channelSettled
    if ns.customerMode and ns.Customer.InUse() then return end
    if ns.UI.CountNoticeShown() then -- one window at a time: again once they've answered it
        askSoon()
        return
    end
    if ns.UI.WhatsNewShown() or ns.Options and ns.Options.InUse and ns.Options.InUse()
        or news and ns.UI.ChannelPromptVisible() then
        return
    end
    -- closed unseen twice this session: leave it for the next login
    if not tour and not news and (channelSettled or session.unseen >= 2 or ns.UI.ChannelPromptVisible()) then
        return
    end
    if InCombatLockdown() then
        session.prompt = true
        return
    end
    session.prompt = false
    if tour then
        if (ns.char.tour.shown or 0) >= TOUR_LOGINS then -- seen and closed unfinished that many times: leave it to them
            ns.char.tour.done = ns.Options.TOUR_VERSION
            ns.Board.TourEnded()
            ns.Print("New to Wooty Portals? |cff69ccf0/wooty tour|r walks you through the settings.")
            return
        end
        ns.Options.StartTour()
        -- a second on screen counts as this login's showing; closed sooner (a
        -- loading screen), the next one opens it again
        session.showing = session.showing + 1
        local showing = session.showing
        C_Timer.After(1, function()
            if showing == session.showing and not session.tourShown and ns.Options.TourVisible() then
                session.tourShown = true
                if not ns.customerMode then markPrompted() end
                ns.char.tour.shown = (ns.char.tour.shown or 0) + 1
            end
        end)
        return
    end
    if news then
        ns.UI.WhatsNew("update")
        session.showing = session.showing + 1
        local showing = session.showing
        local function check()
            if showing ~= session.showing or not ns.UI.WhatsNewShown() then
                return -- closed, or shown again (that showing counts)
            end
            if ns.UI.WhatsNewVisible() then
                ns.UI.ReadNews()
            else
                C_Timer.After(1, check) -- the UI is hidden: count it once it's back
            end
        end
        C_Timer.After(1, check)
        return
    end
    if (ns.char.channelPromptTries or 0) >= PROMPT_TRIES then
        markPrompted() -- never seen in all those logins: stop trying
        return
    end
    ns.UI.ChannelPrompt(function()
        Channel.Set(true)
    end, function()
        Channel.Set(false)
    end, dismissed, function() -- on screen (again, after the UI was hidden): a second of that is seen
        session.showing = session.showing + 1
        local showing = session.showing
        C_Timer.After(1, function()
            if showing == session.showing and ns.UI.ChannelPromptVisible() then
                markPrompted()
            end
        end)
    end)
end

-- PLAYER_ENTERING_WORLD and LOADING_SCREEN_DISABLED: the game closes every
-- window as the world appears, so ask a few seconds after the last of them
function Channel.EnteringWorld()
    if (not ns.customerMode and not ns.char.channelPrompted) or tourDue() or newsDue() then
        askSoon()
    end
end

-- PLAYER_REGEN_ENABLED: ask now if login came in combat
function Channel.AfterCombat()
    if session.prompt then
        ask()
    end
end

-- CHAT_MSG_CHANNEL_NOTICE(_USER): kind, ..., channelName, ..., zoneChannelID, index, baseName
function Channel.OnNotice(kind, _, _, channelName, _, _, _, index, baseName)
    if ns.IsSecret(kind, channelName, baseName) or not Channel.IsOurs(baseName, channelName) then
        return
    end
    if kind == "YOU_JOINED" or kind == "YOU_CHANGED" then
        session.needsClick = false
        showSoon()
        if not ns.char.channelWelcomed then
            ns.char.channelWelcomed = true
            ns.Print(string.format("Joined the WootyPortals channel (/%s).%s Leave any time with /wooty channel off.",
                tostring(Channel.Id() or index or "?"),
                ns.char.channelShown and " It shows in your main chat tab." or ""))
        end
    elseif kind == "YOU_LEFT" then
        stop() -- /leave or a kick: not again this session
    elseif REFUSED[kind] then
        stop(REFUSED[kind])
    end
end

function Channel.OnPasswordRequest(channelName)
    if type(channelName) == "string" and Channel.IsOurs(channelName) then
        stop(REFUSED.WRONG_PASSWORD)
        if StaticPopup_Hide then -- close the game's password box it may open for our join
            C_Timer.After(0, function()
                StaticPopup_Hide("CHAT_CHANNEL_PASSWORD")
            end)
        end
    end
end

function Channel.Status()
    local id = Channel.Id()
    ns.Print("Community channel: " .. (Channel.On() and "|cff40ff40on|r" or "|cffff8040off|r")
        .. (id and (", joined as /" .. id) or ", not joined") .. ". Use /wooty channel on, off or check.")
end

-- /wp channel check: what this client offers for putting the channel in a chat
-- tab, for bug reports. It only looks, and never stops partway with an error.
function Channel.Check()
    local lines = { "Channel check, Wooty Portals v" .. tostring(ns.VERSION) .. ":" }
    local fine, problem = pcall(function()
        local chatFrame = DEFAULT_CHAT_FRAME or ChatFrame1
        chatFrame = type(chatFrame) == "table" and chatFrame or nil
        local function has(fn)
            return type(fn) == "function" and "yes" or "no"
        end
        lines[#lines + 1] = "APIs: ChatFrame_AddChannel " .. has(ChatFrame_AddChannel)
            .. ", <frame>:AddChannel " .. has(chatFrame and chatFrame.AddChannel)
            .. ", AddChatWindowChannel " .. has(AddChatWindowChannel)
            .. ", GetChatWindowChannels " .. has(GetChatWindowChannels)
            .. ", C_ChatInfo.AddChatWindowChannel " .. has(type(C_ChatInfo) == "table" and C_ChatInfo.AddChatWindowChannel)
        local id = Channel.Id()
        lines[#lines + 1] = "Setting " .. (Channel.On() and "on" or "off") .. ", "
            .. (id and ("joined as /" .. id) or "not joined") .. "."
        if chatFrame then
            local gotID, frameID = false, nil
            if type(chatFrame.GetID) == "function" then
                gotID, frameID = pcall(chatFrame.GetID, chatFrame)
            end
            local window = inWindow(chatFrame)
            lines[#lines + 1] = string.format("Main chat frame %s: in the tab's list %s; in the window's saved channels %s.",
                gotID and tostring(frameID) or "?",
                type(chatFrame.channelList) ~= "table" and "no list" or listed(chatFrame) and "yes" or "no",
                window == nil and "unknown" or window and "yes" or "no")
        else
            lines[#lines + 1] = "No main chat frame found."
        end
        local char = ns.char or {}
        local function flag(key)
            return key .. " " .. tostring(char[key] and true or false)
        end
        lines[#lines + 1] = "Flags: " .. flag("channelShown") .. ", " .. flag("channelHinted") .. ", "
            .. flag("channelWelcomed") .. ", " .. flag("channelPrompted") .. "."
    end)
    for _, line in ipairs(lines) do
        ns.Print(line)
    end
    if not fine then
        ns.Print("The check stopped early: " .. tostring(problem))
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local frame = CreateFrame("Frame")
local handlers = {}

function handlers.ADDON_LOADED(name)
    -- If the player unit is not ready yet, PLAYER_LOGIN initializes the DB.
    if name == ADDON and select(2, UnitClass("player")) then
        ns.InitDB()
    end
end

function handlers.PLAYER_LOGOUT()
    ns.db.wasOpen = ns.open and not ns.onCall and not (ns.MageCalls and ns.MageCalls.HasRide()) and time() or nil
    ns.open, ns.onCall = false, false
end

function handlers.PLAYER_LOGIN()
    if not ns.db then
        ns.InitDB()
    end
    ns.customerMode = select(2, UnitClass("player")) ~= "MAGE"
    if ns.customerMode then
        ns.Customer.Login()
        return
    end
    ns.RefreshPortals()
    ns.UI.Build()
    C_Timer.NewTicker(1, onTick)
    local addFilter = ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter or ChatFrame_AddMessageEventFilter
    if type(addFilter) == "function" then pcall(addFilter, "CHAT_MSG_SYSTEM", Shop.HideBusyLine) end
    Channel.Schedule() -- the join; the question waits for the world (Channel.EnteringWorld)
    if ns.db.adRepeat then
        Shop.ListenForInput()
    end

    -- Keep the existing quick-reload convenience for a city shop. Calls and
    -- their invitation permissions belong only to the live session.
    local wasOpen = ns.db.wasOpen
    ns.db.wasOpen = nil
    if wasOpen and time() - wasOpen < 300 then
        Shop.SetOpen(true)
        C_Timer.After(3, Shop.OnRoster)
    end

    if Shop.SlashClash() then
        ns.Print("Another add-on also uses /wp, so /wp may open that one. Use /wooty for Wooty Portals.")
    end

    local loaded = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
    if loaded and loaded("ThicPortals") then
        StaticPopupDialogs["WOOTYPORTALS_CONFLICT"] = {
            text = "Wooty Portals replaces Thic-Portals. Running both would invite everyone twice.\n\nDisable Thic-Portals and reload?",
            button1 = "Disable and reload",
            button2 = "Not now",
            OnAccept = function()
                local disable = (C_AddOns and C_AddOns.DisableAddOn) or DisableAddOn
                disable("ThicPortals")
                ReloadUI()
            end,
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
        }
        StaticPopup_Show("WOOTYPORTALS_CONFLICT")
    end
end

local spellsPending = false
function handlers.SPELLS_CHANGED()
    if spellsPending or not ns.db then
        return
    end
    spellsPending = true
    C_Timer.After(1, function()
        spellsPending = false
        ns.RefreshPortals()
        Shop.CheckRunesFree() -- a portal just learnt may be one that uses no rune
        if ns.MageCalls and ns.onCall then ns.MageCalls.SettingsChanged() end
        if ns.UI and ns.UI.LayoutPortals then
            ns.UI.LayoutPortals()
        end
    end)
end

handlers.GROUP_ROSTER_UPDATE = function()
    Shop.OnRoster()
end

-- "%s declines your group invitation." as a match pattern, from the client's
-- own (localised) string, with the name captured.
local function namePattern(format)
    if type(format) ~= "string" or not format:find("%s", 1, true) then
        return nil
    end
    local escaped = format:gsub("[%^%$%(%)%.%[%]%*%+%-%?%%]", "%%%0")
    return "^" .. escaped:gsub("%%%%s", "(.+)", 1) .. "$"
end

local INVITE_FAILED = { ERR_DECLINE_GROUP_S = "declined", ERR_ALREADY_IN_GROUP_S = "busy" }

-- A chat filter on system lines: true hides the game's "X is already in a
-- group." when it answers one of Wooty's retries to X (within QUIET_FOR s),
-- so the line shows once per ticket, for the first invite (2.2.4). A name
-- without a realm counts only when one player invited lately has it.
function Shop.HideBusyLine(_, _, message)
    if ns.IsSecret(message) or type(message) ~= "string" then return false end
    local pattern = namePattern(ERR_ALREADY_IN_GROUP_S)
    local who = pattern and message:match(pattern)
    if not who then return false end
    who = who:match("|h%[(.-)%]|h") or who
    local now, sent = GetTime(), nil
    if who:find("-", 1, true) then
        sent = busyLine.sentTo[peerKey(who)]
    else
        local short = who:lower()
        for key, entry in pairs(busyLine.sentTo) do
            if now - entry.at <= busyLine.QUIET_FOR and shortName(key):lower() == short then
                if sent then return false end -- two players invited lately share the name: can't tell
                sent = entry
            end
        end
    end
    -- a retry whose answer is still to come, or this very line (other chat frames, either order)
    return sent ~= nil and sent.retry == true and now - sent.at <= busyLine.QUIET_FOR
        and (sent.pending or (sent.answered ~= nil and now - sent.answered <= 0.5))
end
function Shop.OnSystem(message)
    Shop.WhereSystem(message)
    if next(ns.Pst.rows) and not ns.IsSecret(message) and type(message) == "string" then
        local pattern = namePattern(ERR_INVITE_PLAYER_S) -- "You have invited X to join your group."
        local who = pattern and message:match(pattern)
        if who then ns.Pst.Invited(who:match("|h%[(.-)%]|h") or who) end
    end
    if not next(ns.tickets) or ns.IsSecret(message) or type(message) ~= "string" then
        return
    end
    for global, reason in pairs(INVITE_FAILED) do
        local pattern = namePattern(_G[global])
        local who = pattern and message:match(pattern)
        if who then
            who = who:match("|h%[(.-)%]|h") or who
            local ticket = ticketFor(who)
            -- Some localized invite failures omit the realm. Accept such a
            -- reply only when one unanswered invite could have produced it.
            if not who:find("-", 1, true) then
                ticket = nil
                for _, candidate in pairs(ns.tickets) do
                    if not candidate.joined and shortName(candidate.fullName or candidate.name) == who then
                        if ticket then return end
                        ticket = candidate
                    end
                end
            end
            if ticket and not ticket.joined then
                if reason == "busy" then
                    busyLine.answered(ticket) -- this line, in every chat frame, was the retry's answer
                    inGroup(ticket) -- kept and tried again, or closed after their last invite
                else
                    Shop.CloseTicket(ticket, reason)
                end
            end
            return
        end
    end
end
function handlers.CHAT_MSG_SYSTEM(message, ...)
    Shop.OnSystem(message)
    Shop.InvitedInGroup(message, (select(11, ...)))
end
handlers.PARTY_INVITE_REQUEST = Shop.OnPartyInvite
handlers.GROUP_INVITE_CONFIRMATION = function() Shop.CheckJoin() end
function handlers.PARTY_INVITE_CANCEL() -- they took their invite back, or it ran out
    ns.invitedBy = nil
end
handlers.TRADE_SHOW = onTradeShow
handlers.TRADE_MONEY_CHANGED = readTradeMoney
function handlers.TRADE_PLAYER_ITEM_CHANGED(index)
    if trade and not trade.accepted then checkFilledSlots(trade, index) end
end
handlers.TRADE_ACCEPT_UPDATE = onTradeAccept
handlers.TRADE_CLOSED = onTradeClosed
function handlers.TRADE_REQUEST() -- someone else's request: never ours to cancel
    tradeAsk.answered()
end
handlers.TRADE_REQUEST_CANCEL = function() tradeAsk.answered() end
handlers.UNIT_SPELLCAST_START = onSpellcastStart
handlers.UNIT_SPELLCAST_SUCCEEDED = onSpellcast
handlers.CHAT_MSG_CHANNEL_NOTICE = Channel.OnNotice
handlers.CHAT_MSG_CHANNEL_NOTICE_USER = Channel.OnNotice
handlers.CHANNEL_PASSWORD_REQUEST = Channel.OnPasswordRequest
handlers.PLAYER_ENTERING_WORLD = Channel.EnteringWorld
handlers.LOADING_SCREEN_DISABLED = Channel.EnteringWorld

function handlers.UI_INFO_MESSAGE(_, message)
    if message == ERR_TRADE_COMPLETE then
        if trade and not trade.accepted then checkFilledSlots(trade) end
        completeTrade(trade)
    end
end

---------------------------------------------------------------------------
-- Runes of Portals: how many are in the bags, purchases from a vendor,
-- whether portals use them at all, and running low
---------------------------------------------------------------------------
local RUNE_ID, RUNE_NAME = 17032, "Rune of Portals"
local lastRunes, atMerchant
local merchantAt = -math.huge -- GetTime() a vendor window last opened
local castRunes -- runes in the bags as the last portal cast began
local warnedAt -- the count the last "only N left" line was for
-- Portals that use no rune (2.2.3): bagsRead (a bag update has come in, so
-- an empty count is real), probed (the game said this session that a portal
-- casts with no rune), off (a portal used a rune this session: don't ask again
-- until the talents change), talents (talent changes, so a cast's late look at
-- the bags can tell), retry (a look once a cooldown is over is due), usableAt.
local R = { talents = 0, usableAt = -math.huge }

-- Added to the out-of-runes lines, for portals a talent makes free.
Shop.RUNES_FREE_HINT = " If your portals don't use runes (a talent), tick 'My portals don't use runes' in Settings › General."

function Shop.HasBags()
    return C_Container and C_Container.GetContainerNumSlots and true or false
end

function Shop.RuneCount()
    local count = 0
    if not (C_Container and C_Container.GetContainerNumSlots) then
        return count
    end
    for bag = 0, 4 do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and (info.itemID == RUNE_ID or info.itemName == RUNE_NAME) then
                count = count + (info.stackCount or 1)
            end
        end
    end
    return count
end

-- Portals use no rune: ticked by hand (or learnt from a cast, as before
-- 2.2.3), or found by asking the game this session.
function Shop.PortalsFree()
    return ns.db.runesFree or R.probed or false
end

-- Whether a portal can be cast for a customer: runes in the bags, or portals
-- that use none. True when the client can't read the bags.
function Shop.CanPort()
    return Shop.PortalsFree() or not Shop.HasBags() or Shop.RuneCount() > 0
end

-- Mage calls: a rune in the bags, or the game said this session that portals
-- need none. The tick box alone isn't enough here (as since 2.0.1).
function Shop.RunesReady()
    return R.probed or Shop.RuneCount() > 0
end

-- The game's answer to "could this spell be cast now?": true, false, or nil
-- when the client has no such call.
function R.spellUsable(spell)
    if C_Spell and C_Spell.IsSpellUsable then
        return C_Spell.IsSpellUsable(spell)
    elseif IsUsableSpell then
        return IsUsableSpell(spell)
    end
end

-- How long until the spell is ready (the global cooldown too): 0 when ready,
-- a number of seconds while it cools down, nil when the client can't say
-- (no cooldown call, no answer, or a value that can't be read). Only 0 lets
-- an answer about the spell count.
function R.cooldownLeft(spell)
    local start, duration
    if C_Spell and C_Spell.GetSpellCooldown then
        local info = C_Spell.GetSpellCooldown(spell)
        if type(info) == "table" then
            start, duration = info.startTime, info.duration
        end
    elseif GetSpellCooldown then
        start, duration = GetSpellCooldown(spell)
    end
    if ns.IsSecret(start) or ns.IsSecret(duration) or type(start) ~= "number" or type(duration) ~= "number" then
        return nil
    end
    if start <= 0 or duration <= 0 then
        return 0
    end
    return math.max(0, start + duration - GetTime()), duration
end

-- For the Evocation button (2.11.0): true when it's off cooldown, false when it isn't,
-- nil when the game won't say. The global cooldown doesn't count.
function Shop.SpellReady(spellID)
    local left, length = R.cooldownLeft(spellID)
    if left == nil then return nil end
    return left == 0 or length <= 1.5
end

-- Free or not changed: the bar, the settings box and the On call offer follow.
function R.changed()
    if ns.UI and ns.UI.RefreshSupply then
        ns.UI.RefreshSupply()
    end
    if ns.Options and ns.Options.RefreshRunes then
        ns.Options.RefreshRunes()
    end
    if ns.onCall and ns.MageCalls and ns.MageCalls.SettingsChanged then
        ns.MageCalls.SettingsChanged()
    end
end

-- The tick box, by hand. Unticking it also stops Wooty asking the game this
-- session and later ones, until it's ticked again.
function Shop.RunesFreeByHand(on)
    ns.db.runesFree = on and true or false
    ns.db.runesFreeAuto = on and true or false
    if not on then
        R.probed = nil
    end
    R.changed()
    if on then
        Shop.CheckRunesFree() -- calls need the game's own answer, not just the box
    end
end

-- Portals that use no rune, found without a cast (2.2.3). With no rune in the
-- bags nobody is invited, so no portal is cast and RunesAfterCast never gets
-- to look. So with none, ask the game whether a portal I know could be cast
-- now: if it says yes, it needs no rune (a talent that makes class spells
-- free). Only a plain yes counts: no is also the answer when out of mana,
-- moving or indoors. Nothing is decided in combat, before the bags are read,
-- while the spell cools down (it looks again once it's ready), on a client
-- without the calls, or once the player has unticked "My portals don't use
-- runes" by hand. The answer is kept for this session and this character
-- only: it is asked again after a reload, on another mage, and after a talent
-- change. A cast that uses a rune ends it (RunesAfterCast).
-- NOTE: needs an in-game check that Forever's IsUsableSpell / C_Spell.IsSpellUsable
-- really says no for a portal with no rune, and yes with the talent.
-- Checked as the shop opens, On call starts, the bags change, after combat,
-- after a talent change, as spells are learnt, and (at most every 5 s) as
-- spells become usable. Asked even with the box ticked: calls need the
-- game's own answer (Shop.RunesReady). retrying: the one look after a
-- cooldown, which doesn't set up another.
function Shop.CheckRunesFree(retrying)
    if R.probed or R.off or ns.db.runesFreeAuto == false or not R.bagsRead
        or not Shop.HasBags() or Shop.RuneCount() > 0 then
        return
    end
    if InCombatLockdown() or (UnitAffectingCombat and UnitAffectingCombat("player")) then
        return
    end
    local wait
    for _, city in ipairs(ns.CITIES) do
        local spell = city.known and city.castID
        if spell then
            local ok, usable, left = pcall(function()
                local left = R.cooldownLeft(spell)
                if left == 0 then
                    return (R.spellUsable(spell)) -- the first answer only: the second is "out of mana"
                end
                return nil, left
            end)
            if ok and not ns.IsSecret(usable) and usable == true then
                local was = Shop.PortalsFree()
                R.probed = true
                runesOutSaid = false
                if not was then
                    ns.Print("Your portals cast with no Rune of Portals, so invites go out and rune warnings and rune costs are off.")
                end
                R.changed()
                return
            elseif ok and type(left) == "number" and left > 0 then
                wait = math.min(wait or left, left)
            end
        end
    end
    if wait and not R.retry and not retrying then
        R.retry = true
        C_Timer.After(math.min(wait, 60) + 0.1, function()
            R.retry = nil
            Shop.CheckRunesFree(true)
        end)
    end
end

-- Talents changed: ask the game again.
function handlers.CHARACTER_POINTS_CHANGED()
    R.talents = R.talents + 1
    local was = R.probed
    R.probed, R.off = nil, nil
    if was then
        R.changed()
    end
    Shop.CheckRunesFree()
end

-- Spells became usable or not (mana back, say): with none in the bags while
-- selling, ask again, at most every 5 s; one that comes sooner is asked at the
-- end of the 5 s, so the last change isn't lost.
function handlers.SPELL_UPDATE_USABLE()
    if not (ns.open or ns.onCall) or R.probed or R.usableDue then
        return
    end
    local wait = 5 - (GetTime() - R.usableAt)
    if wait <= 0 then
        R.usableAt = GetTime()
        Shop.CheckRunesFree()
    else
        R.usableDue = true
        C_Timer.After(wait, function()
            R.usableDue = nil
            if (ns.open or ns.onCall) and not R.probed then
                R.usableAt = GetTime()
                Shop.CheckRunesFree()
            end
        end)
    end
end

function Shop.RunesBeforeCast()
    castRunes = Shop.HasBags() and Shop.RuneCount() or nil
end

-- Once per count: a second look at the same number says nothing.
local function warnRunes(count)
    if count >= (tonumber(ns.db.runeWarn) or 0) then
        warnedAt = nil
    elseif warnedAt ~= count then
        warnedAt = count
        ns.Print(count > 0 and ("Only " .. count .. " Rune of Portals left.")
            or "You're out of Rune of Portals. Nobody is invited until you buy more.")
    end
end

-- About 2 s after a portal went off the bags show whether it used a rune:
-- exactly as many as before means portals are free here, fewer means they
-- aren't (any more). More, or a vendor window open meanwhile, means runes were
-- bought, so nothing is decided this time. Reads the bags and prints; it acts
-- on nothing. cast: its Stats entry, if booked, whose cost is put right.
function Shop.RunesAfterCast(cast)
    local before = castRunes
    castRunes = nil
    if not before then
        return -- no start seen, or no bags to read
    end
    local castAt, shopping, talents = GetTime(), atMerchant, R.talents
    if cast then Shop.charged[cast] = {} end
    C_Timer.After(2, function()
        if cast then C_Timer.After(0, function() Shop.charged[cast] = nil end) end -- settled below, one way or the other
        local count = Shop.RuneCount()
        -- a talent change meanwhile: this cast says nothing about the talents
        -- now, so it can't make portals free, and a rune it used doesn't undo
        -- what the game said since (R.probed)
        local stale = talents ~= R.talents
        if count > before or shopping or atMerchant or merchantAt >= castAt then
            return -- bought some meanwhile: can't tell
        elseif count == before then
            if not stale and not ns.db.runesFree and ns.db.runesFreeAuto ~= false then
                local was = Shop.PortalsFree()
                ns.db.runesFree = true -- kept, as in 2.2.2, so a reload invites at once
                runesOutSaid = false
                if not was then
                    ns.Print("That portal used no rune, so rune warnings and rune costs are off.")
                end
                R.changed()
            end
            if cast then
                Shop.CastCost(cast, 0) -- no rune went, whatever the talents are now
            end
        else
            if not stale then
                R.off = true
            end
            if Shop.PortalsFree() then
                ns.db.runesFree = false
                if not stale then
                    R.probed = nil
                end
                if not Shop.PortalsFree() then
                    ns.Print("That portal used a rune, so rune warnings and rune costs are back on.")
                end
                if cast then
                    Shop.CastCost(cast, ns.db.runeCost or 0)
                end
                R.changed()
            end
            warnRunes(count)
        end
        if ns.UI and ns.UI.RefreshSupply then
            ns.UI.RefreshSupply()
        end
    end)
end

-- Reads the real price off the vendor so the cost setting doesn't drift.
local function readVendorPrice()
    if not GetMerchantNumItems then
        return
    end
    for index = 1, GetMerchantNumItems() or 0 do
        local id = GetMerchantItemID and GetMerchantItemID(index)
        local price, quantity
        if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
            local info = C_MerchantFrame.GetItemInfo(index)
            if info and (id == RUNE_ID or info.name == RUNE_NAME) then
                price, quantity = info.price, info.stackCount
            end
        elseif GetMerchantItemInfo then
            local name, _, cost, stack = GetMerchantItemInfo(index)
            if id == RUNE_ID or name == RUNE_NAME then
                price, quantity = cost, stack
            end
        end
        if type(price) == "number" and price > 0 then
            local each = math.floor(price / math.max(1, tonumber(quantity) or 1) + 0.5)
            if each ~= ns.db.runeCost then
                ns.db.runeCost = each
                ns.Print("Rune of Portals costs " .. ns.Money(each) .. " here. Rune cost updated.")
            end
            return
        end
    end
end

function handlers.MERCHANT_SHOW()
    atMerchant, merchantAt = true, GetTime()
    lastRunes = Shop.RuneCount()
    pcall(readVendorPrice)
end

function handlers.MERCHANT_CLOSED()
    atMerchant = false
end

function handlers.BAG_UPDATE_DELAYED()
    R.bagsRead = true
    local count = Shop.RuneCount()
    if atMerchant and lastRunes and count > lastRunes then
        ns.Stats.RunesBought(count - lastRunes, ns.db.runeCost or 0)
        ns.Print(string.format("Bought %d Rune of Portals for %s. You have %d.", count - lastRunes,
            ns.Money((count - lastRunes) * (ns.db.runeCost or 0)), count))
    end
    lastRunes = count
    if count > 0 then
        runesOutSaid = false -- the next time they run out is worth a line again
    end
    if warnedAt and count > warnedAt then
        warnedAt = nil -- bought some: the same count warns again on the way down
    end
    Shop.CheckRunesFree()
    if ns.UI and ns.UI.RefreshSupply then
        ns.UI.RefreshSupply()
    end
end

function handlers.PLAYER_REGEN_ENABLED()
    if ns.UI and ns.UI.AfterCombat then
        ns.UI.AfterCombat()
    end
    Shop.CheckRunesFree()
    Channel.AfterCombat()
    if inputPending and ns.db.adRepeat then
        Shop.ListenForInput()
    end
end

function handlers.ZONE_CHANGED_NEW_AREA()
    refreshUI()
end

handlers.WHO_LIST_UPDATE = Shop.OnWhoList

-- text, account name (never read), …, guid, Battle.net account ID, from the app
function handlers.CHAT_MSG_BN_WHISPER(text, _, _, _, _, _, _, _, _, _, _, guid, accountID, isMobile)
    Shop.OnBattleNetWhisper(text, guid, accountID, isMobile)
end

for _, event in ipairs({ "CHAT_MSG_WHISPER", "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_CHANNEL", "CHAT_MSG_PARTY",
                         "CHAT_MSG_PARTY_LEADER", "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER", "CHAT_MSG_RAID_WARNING" }) do
    handlers[event] = function(...)
        if not ns.ChatLocked() then Shop.NoteClass((select(2, ...)), (select(12, ...))) end
        Shop.OnChat(event, ...)
    end
end
for _, event in ipairs({ "CHAT_MSG_GUILD", "CHAT_MSG_OFFICER" }) do -- never read: only the speaker's class is kept (2.9.1)
    handlers[event] = function(...)
        if not ns.ChatLocked() then Shop.NoteClass((select(2, ...)), (select(12, ...))) end
    end
end

for event in pairs(handlers) do
    if event:find("^UNIT_SPELLCAST_") then
        frame:RegisterUnitEvent(event, "player")
    else
        -- a client without one of these events (LOADING_SCREEN_DISABLED?) errors; skip it, keep the rest
        pcall(frame.RegisterEvent, frame, event)
    end
end

frame:SetScript("OnEvent", function(_, event, ...)
    Shop.NoteTradeEvent(event, ...)
    -- Only the shared channel and initialization belong to both event routes.
    -- In particular, a buyer's logout must not clear a mage's resume flag.
    if event ~= "ADDON_LOADED" and event ~= "PLAYER_LOGIN" then
        if ns.customerMode == nil then return end
        if ns.customerMode and event == "PLAYER_REGEN_ENABLED" then
            Channel.AfterCombat()
            return
        end
        if ns.customerMode and event ~= "PLAYER_ENTERING_WORLD" and event ~= "LOADING_SCREEN_DISABLED"
            and event ~= "CHAT_MSG_CHANNEL_NOTICE" and event ~= "CHAT_MSG_CHANNEL_NOTICE_USER"
            and event ~= "CHANNEL_PASSWORD_REQUEST" then return end
    end
    local handler = handlers[event]
    if handler then
        handler(...)
    end
end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
SLASH_WOOTYPORTALS1 = "/wooty"
SLASH_WOOTYPORTALS2 = "/wp"

-- Another add-on's slash command that is also /wp (SLASH_<NAME><number> =
-- "/wp", any case): its global's name, or nil. Ours doesn't count. One pass
-- over the globals, at login only.
function Shop.SlashClash()
    local found
    pcall(function()
        for key, value in pairs(_G) do
            if type(key) == "string" and type(value) == "string" and value:lower() == "/wp" then
                local name = key:match("^SLASH_(.-)%d+$")
                if name and name ~= "WOOTYPORTALS" then
                    found = key
                    return
                end
            end
        end
    end)
    return found
end

SlashCmdList["WOOTYPORTALS"] = function(input)
    if ns.customerMode == nil then return end
    local command, rest = (input or ""):match("^(%S*)%s*(.-)$")
    command = command:lower()
    local sub, line = rest:match("^(%S+)%s*(.-)$")
    if command == "test" and sub and (sub:lower() == "water" or sub:lower() == "food") then
        Shop.TestOrder(line)
        return
    end
    if command == "debug" and rest:lower() == "trade" then
        for _, line in ipairs(Shop.DebugTrade()) do ns.Print(line) end
        return
    end
    if command == "trade" and rest:lower() == "cancel" then
        Shop.CancelTrade()
        return
    end
    if command == "debug" and rest:lower() == "board" then
        ns.Print(ns.Board.Debug())
        return
    end
    if command == "debug" and (rest:lower() == "who" or rest:lower() == "calls") then
        ns.Print(ns.Discovery.DebugWho())
        for _, line in ipairs(ns.Transport.DebugCalls()) do ns.Print(line) end
        return
    end
    if command == "new" or command == "news" or command == "whatsnew" then
        ns.UI.WhatsNew()
        return
    elseif command == "board" then
        ns.Board.Open()
        return
    elseif command == "net" then
        local word = rest:lower()
        ns.Net.justNoticed = false
        if word == "on" or word == "off" then ns.Net.Set(word == "on") end
        local state = ns.Net.State()
        if state == "full" then
            -- Net.Join's own limit line, if it just printed, already says this.
            if not ns.Net.justNoticed then
                ns.Print("WootyNet couldn't join: the game's " .. ns.Net.MAX .. "-channel limit was reached. If you're still at the limit, leave a channel. Then type /wooty net on.")
            end
        elseif state == "joined" then
            ns.Print("Sharing data with other Wooty players in the background (hidden WootyNet channel). /wooty net off stops it.")
        elseif state == "off" then
            ns.Print("Background sharing with other Wooty players is off. /wooty net on turns it back on."
                .. (ns.char.countMe and not ns.customerMode and " Count me is still ticked, so your open shop's city can still go to your guild and the WootyPortals channel. To stop that, type /wooty cities and untick it."
                    .. (ns.char.listMe and " List me is ticked too, so customers who get it can still see your name in Find a mage." or "") or ""))
        elseif state == "left" or state:find("^refused") then
            ns.Print("WootyNet isn't joined (" .. state .. "), and Wooty won't try again by itself this session. Type /wooty net on to try now.")
        else
            ns.Print("Background sharing with other Wooty players is on; the hidden WootyNet channel isn't joined yet (" .. state .. "). /wooty net off stops it.")
        end
        return
    elseif command == "share" and not ns.customerMode then
        local word = rest:lower()
        if word == "on" or word == "off" then ns.Board.SetSharing(word == "on") end
        ns.Print(ns.Board.Sharing()
            and "Your numbers are on the mage leaderboard. /wooty share off takes them off."
            or "Your numbers are not on the mage leaderboard. /wooty share on, or Settings › Stats, shares them.")
        return
    end
    if ns.customerMode and command ~= "channel" and command ~= "minimap" and command ~= "block" and command ~= "unblock" then
        ns.Customer.Slash(command)
        return
    end
    if command == "" or command == "config" or command == "options" then
        ns.Options.Toggle()
    elseif command == "open" or command == "on" then
        Shop.SetOpen(true)
        Shop.MarkSelf()
    elseif command == "close" or command == "off" then
        Shop.SetOpen(false)
    elseif command == "oncall" then
        if rest == "" then
            ns.MageCalls.SetOnCall(not ns.onCall)
        elseif rest == "on" or rest == "off" then
            ns.MageCalls.SetOnCall(rest == "on")
        else
            ns.Print("/wooty oncall on | off")
        end
    elseif command == "demo" then
        ns.UI.Demo(not ns.UI.DemoOn())
    elseif command == "bar" then
        ns.UI.ToggleBar()
    elseif command == "show" then
        ns.UI.ShowBar(true)
    elseif command == "hide" then
        ns.UI.ShowBar(false)
    elseif command == "reset" then
        ns.UI.ResetPosition()
    elseif command == "minimap" then
        ns.UI.ToggleMinimapButton()
    elseif command == "tour" then
        ns.Options.StartTour(true)
    elseif command == "stats" then
        ns.Options.Toggle("stats")
    elseif command == "cities" then
        ns.Options.Toggle("cities")
    elseif command == "tip" or command == "count" then
        local name, money, buyer, goodsOnly
        if command == "count" then
            if not ns.uncounted then
                ns.Print("No uncounted trade to log. Use /wooty tip <amount> [name], e.g. /wooty tip 30s Thrall")
                return
            end
            name, money, buyer = ns.uncounted.name, ns.uncounted.money, ns.uncounted.buyer
            goodsOnly = ns.uncounted.goodsOnly
            ns.uncounted = nil
        else
            -- the amount is the leading "1g 50s" part; whatever follows is the
            -- name, which may be two words
            local amount, who = "", rest
            while true do
                local piece, after = who:match("^(%d+%s*[gsc]?)%s+(.*)$")
                if not piece then
                    piece, after = who:match("^(%d+%s*[gsc]?)$"), ""
                end
                if not piece then
                    break
                end
                amount, who = amount .. " " .. piece, after
            end
            buyer = who ~= "" and who or false
            name, money = buyer or "Manual", ns.ParseMoney(amount)
        end
        if money <= 0 then
            ns.Print("Say how much, e.g. /wooty tip 30s or /wooty tip 1g 50s Thrall")
            return
        end
        local order = buyer and entryFor(buyer)
        local ticket = order and ns.tickets[order.name] == order and order
        if command == "tip" then
            goodsOnly = isGoodsSale(order)
        end
        ns.Stats.Sale({ n = name, c = ticket and ticket.class, d = ticket and ticket.dest, tip = money,
            src = "MANUAL", goodsOnly = goodsOnly }, buyer)
        if ticket then
            ticket.paid = ticket.paid + money
            freeRide(ticket, false)
        end
        if buyer and command == "tip" then Shop.TippedAfterBlock(buyer) end
        ns.Print(string.format("Logged %s from %s. Today: |cffffd100%s|r.", ns.Money(money), name,
            ns.Money((ns.Stats.Today()))))
        refreshUI()
    elseif command == "runes" then
        local count = math.floor(tonumber(rest:match("%d+")) or 0)
        if count <= 0 or count > 2000 then
            ns.Print("Say how many earlier portals to count, e.g. /wooty runes 40")
            return
        end
        ns.Stats.BackfillCasts(count)
        ns.Print(string.format("Added %d earlier portals at %s each (%s of runes). See the Stats tab.", count,
            ns.Money(ns.db.runeCost or 0), ns.Money(count * (ns.db.runeCost or 0))))
    elseif command == "channel" then
        local word = rest:lower()
        if word == "check" then
            Channel.Check()
            return
        end
        if word == "on" or word == "off" then
            Channel.Set(word == "on")
            if word == "off" then
                ns.Print("Community channel off. /wooty channel on brings it back.")
            end
        end
        Channel.Status()
    elseif command == "block" then
        -- /wp block Some Name, begged: a reason may follow a comma; alone, the list
        local name, reason = rest:match("^([^,]*),?(.*)$")
        if ns.BlockKey(name) ~= "" then
            Shop.Block(name, reason)
            return
        end
        local list = Shop.BlockedList()
        if #list == 0 then
            ns.Print("Nobody is blocked. Block someone with /wooty block <name>, or shift-click the x on their row.")
            return
        end
        ns.Print("Blocked players (" .. #list .. "):")
        for _, entry in ipairs(list) do
            print("  " .. Shop.BlockedLine(entry))
        end
    elseif command == "unblock" then
        local name = rest:match("^([^,]*)")
        if ns.BlockKey(name) == "" then
            ns.Print("Say who, e.g. /wooty unblock Some Name")
        else
            Shop.Unblock(name)
        end
    elseif command == "spot" then
        ns.SetSpot(rest)
        ns.Print("Customers will be told: " .. ns.Where())
    elseif command == "test" and rest ~= "" then
        Shop.Explain(rest, "TRADE")
        Shop.Explain(rest, "WHISPER")
    else
        ns.Print("Commands:")
        print("  /wooty - settings")
        print("  /wooty open | close - open or close the shop")
        print("  /wooty oncall on | off - offer rides or end your shift")
        print("  /wooty bar - show or hide the shop bar (also: right-click the gear)")
        print("  /wooty demo - fill the bar with sample customers to see how it looks (again to clear)")
    print("  /wooty test water [line] - what the food and water level check does with \"WTB 55 WATER\" or your line; nothing is sent")
        print("  /wooty show | hide | reset - the shop bar")
        print("  /wooty minimap - show or hide the minimap button")
        print("  /wooty stats - earnings report")
        print("  /wooty cities - buyers and Wooty mages in each city")
        print("  /wooty new - what's new in this version")
        print("  /wooty tip <amount> [name] - log a tip by hand, e.g. /wooty tip 30s Thrall")
        print("  /wooty runes <number> - count that many earlier portals' runes against your tips")
        print("  /wooty count - log the last trade that came in while the shop was closed")
        print("  /wooty channel on | off | check - join or leave the WootyPortals community channel, or see why it isn't in chat")
        print("  /wooty block <name>[, reason] - never invite them, e.g. /wooty block Some Name, begged; alone, lists who's blocked")
        print("  /wooty unblock <name> - take them off the block list")
        print("  /wooty spot <where> - exact spot added to your messages here, e.g. /wooty spot on top of the bank (empty clears it)")
        print("  /wooty test <message> - see whether a chat line would get an invite, and why (add your own words, or words to ignore, on the Targeting tab)")
        print("  /wp - a shortcut for /wooty; works unless another add-on also uses /wp")
    end
end
