-- The game supplies each row's owner. Buyer identities and open time stay on
-- this character; only the fields in rowForPlayer ever leave the client.
local _, ns = ...
local Board, T = {}, ns.Transport
ns.Board = Board

local DAY, EXPIRY, MAX_PEERS = 86400, 30 * 86400, 500
-- Generous outer limits for a first sample with no previous observation.
local WOW_LAUNCH, MAX_TIP_COPPER = 1101168000, 100000000000
local board, cache, realm
local generation, nextSale, salePending, publishedTips = 0, 0, false, nil
local nextRequest, pending = 0, {}
local latestPublication
local started, changes = false, 0

-- Counts sharing changes this session, so a stale tour draft can't undo a later one.
function Board.Changes() return changes end

-- Said once per mage whose sharing was switched on by default (2.1.1).
Board.NOTICE = "Leaderboard sharing is now on for this mage. Other Wooty players see your character name, level, Wooty version, gold tipped and paid rides this week and all time, and how many customers you've had. Never customer names or chat. To turn it off, untick Share my numbers in Settings › Stats, or type /wooty share off."

local function now()
    return GetServerTime and GetServerTime() or time()
end

-- ISO week in UTC. The Thursday belongs to the ISO week-year even when
-- Monday is in December. Avoid local time zones and platform-specific %V.
local function weekAt(stamp)
    local day = math.floor(stamp / DAY)
    local monday = day - (day + 3) % 7
    local thursday = date("!*t", (monday + 3) * DAY)
    return ("%04d-%02d"):format(thursday.year, 1 + math.floor((thursday.yday - 1) / 7)), monday * DAY
end

local function isMage()
    return select(2, UnitClass("player")) == "MAGE"
end

local function realmOf(key)
    return key and (key:match("^[^%-]+%-(.+)$") or "")
end

local function rollWeek()
    local week = weekAt(now())
    if board.week ~= week then
        board.week, board.weekCopper, board.weekTips = week, 0, 0
    end
end

local function validTip(copper)
    return type(copper) == "number" and copper > 0 and copper <= MAX_TIP_COPPER and copper == math.floor(copper)
end

local function countTip(copper, buyer, week)
    board.lifeCopper = board.lifeCopper + copper
    board.lifeTips = board.lifeTips + 1
    if week == board.week then
        board.weekCopper = board.weekCopper + copper
        board.weekTips = board.weekTips + 1
    end
    local key = T.Key(buyer)
    if key and not board.seenBuyers[key] then
        board.seenBuyers[key] = true
        board.buyers = board.buyers + 1
    end
end

local function initialize()
    local self = T.Key(T.UnitIdentity("player"))
    realm = realmOf(self)
    local faction = UnitFactionGroup("player")
    if not ns.char or not realm or not faction then return end
    if not ns.char.board then
        -- Sharing is on by default from 2.1.1; sharingDefaulted marks it done.
        board = { sharing = true, sharingDefaulted = true, lifeCopper = 0, lifeTips = 0, buyers = 0,
            seenBuyers = {}, openSeconds = 0 }
        -- Nothing goes out until the chat notice or the tour's leaderboard page.
        board.noticeDue = isMage() or nil
        ns.char.board = board
        rollWeek()
        -- Stock 1.x ledgers have no seller. Never infer one from the buyer,
        -- currently logged-in toon, or the contents of a shared account DB.
        if isMage() then
            for _, sale in ipairs(ns.db.stats.sales) do
                if not sale.goodsOnly and type(sale.seller) == "string" and sale.seller:find("-", 1, true)
                    and T.Key(sale.seller) == self and validTip(sale.tip)
                    and type(sale.t) == "number" and sale.t <= now() then
                    countTip(sale.tip, sale.n, weekAt(sale.t))
                end
            end
        end
    end
    board = ns.char.board
    -- Once only: a mage who had sharing off before 2.1.1 is switched on and
    -- told how to turn it off. A later opt-out is never undone.
    if not board.sharingDefaulted then
        board.sharingDefaulted = true
        if isMage() and not board.sharing then
            board.sharing, board.noticeDue = true, true
        end
    end
    -- The cache is per character. If its realm has no name, a native realm ID
    -- can still distinguish a transfer without inventing a whisper suffix.
    local scopeRealm = realm == "" and T.UnnamedRealmScope() or realm
    local scope = scopeRealm .. "/" .. faction
    if not board.cache or board.cache.scope ~= scope then
        board.cache = { scope = scope, rows = {}, hidden = {} }
    end
    cache = board.cache
    -- A 2.1.0 save marks a channel row with channelRowUntil only: keep
    -- repeating its withdrawal until that row could have expired.
    if cache.channelRowUntil and cache.channelRowUntil > now() and not cache.recallUntil then
        cache.recallUntil = cache.channelRowUntil
    end
    rollWeek()
end

-- Nothing is shared until a mage switched on by default has seen the notice.
function Board.Sharing()
    return board and board.sharing and not board.noticeDue and isMage() and T.Available() or false
end

function Board.Debug()
    return ("Board %s ready=%s sharing=%s %s"):format(ns.VERSION, tostring(cache ~= nil),
        tostring(Board.Sharing()), T.DebugBoard())
end

local function rowForPlayer()
    rollWeek()
    return { level = UnitLevel("player"), week = board.week, weekCopper = board.weekCopper,
        weekTips = board.weekTips, lifeCopper = board.lifeCopper, lifeTips = board.lifeTips,
        buyers = board.buyers, version = ns.VERSION }
end

local function localPeer(name)
    return realm and realmOf(T.Key(name)) == realm
end

-- Private viewers can remain online after the publisher reloads. Keep the
-- addresses that actually received a row for as long as that row can live.
local function rememberRecipient(handle)
    local peer = pending[handle]
    if type(peer) ~= "string" or handle.state ~= "sent" then return end
    local recipients = cache.recipients or {}
    cache.recipients = recipients
    local key, stamp = T.Key(peer), now()
    local count, oldest = 0, nil
    for id, recipient in pairs(recipients) do
        if recipient.expires <= stamp then
            recipients[id] = nil
        else
            count = count + 1
            if not oldest or recipient.expires < recipients[oldest].expires then oldest = id end
        end
    end
    if not recipients[key] and count >= MAX_PEERS then recipients[oldest] = nil end
    recipients[key] = { name = peer, expires = stamp + EXPIRY }
end

-- Keep queued sends owned by this consent decision. Retry the latest
-- publication through a long instance; individual replies simply expire.
local function send(kind, data, route, peer, valid, done, ttl, skip, onCopy)
    if not valid() then return end
    local durable = kind == "R" and data == latestPublication
    local handle, reason
    local function retry(carried)
        send(kind, data, route, peer, valid, done, ttl, carried or skip)
    end
    handle, reason = T.Send(kind, data, route, peer, { ttl = ttl or 120, valid = valid, skip = skip, copied = onCopy, done = function(sent, why)
        if handle then
            rememberRecipient(handle)
            pending[handle] = nil
        end
        if durable and why == "partial" and handle then
            -- Some data channels took it; send only the rest again.
            local carried = {}
            for label in pairs(skip or {}) do carried[label] = true end
            for label in pairs(handle.channels or {}) do carried[label] = true end
            retry(carried)
            if done then done(sent, why, handle) end
        elseif durable and (why == "expired" or why == "evicted") then retry()
        elseif done then done(sent, why, handle) end
    end })
    if handle and kind ~= "B" then
        pending[handle] = kind == "R" and route == "WHISPER" and peer or true
    end
    if not handle and durable and reason == "full" then
        C_Timer.After(5, retry)
        return true
    end
    return handle, reason
end

-- allPeers: withdrawals may go to anyone heard; rows only to peers still
-- reachable by the player's own settings (T.Reachable). onChannel: the data
-- channels took this message, so skip peers heard there (T.OnDataChannel)
-- and list them in skipped. Skipped peers keep their place among the five,
-- so a catch-up whisper never goes past the five most recent.
local function currentPeers(saved, allPeers, onChannel, skipped)
    local peers, seen = {}, {}
    local function add(name)
        local key = T.Key(name)
        if realmOf(key) == realm and not seen[key] and not ns.Shop.IsBlocked(name)
            and (allPeers or T.Reachable(name)) then
            seen[key] = true
            if onChannel and T.OnDataChannel(name) then
                skipped[#skipped + 1] = name
            else
                peers[#peers + 1] = name
            end
        end
    end
    for _, candidates in ipairs({ T.RecentPeers(), saved or {} }) do
        for _, name in ipairs(candidates) do
            add(name)
            if #peers + (skipped and #skipped or 0) == 5 then return peers end
        end
    end
    return peers
end

local function fallbackRoutes(peers, visit)
    if IsInGuild and IsInGuild() then visit("GUILD") end
    if IsInGroup and IsInGroup() then visit(IsInRaid() and "RAID" or "PARTY") end
    for _, peer in ipairs(peers) do visit("WHISPER", peer) end
end

local function chatLocked()
    return ns.ChatLocked() or (InChatMessagingLockdown and InChatMessagingLockdown())
end

local function distribute(kind, data, valid)
    if not valid() then return end
    local admitted, whispers = {}, 0
    local function sendTo(route, peer)
        local key = peer and ("WHISPER " .. peer) or route
        -- At most five whispers per request or row, whatever the fallbacks.
        if peer and not admitted[key] then
            if whispers >= 5 then return end
            whispers = whispers + 1
        end
        if not admitted[key] then
            admitted[key] = send(kind, data, route, peer, function() return valid() and (not peer or T.Reachable(peer)) end)
        end
    end
    -- skipped: peers left to the data channels. accepted: every channel
    -- ("NET", "CHANNEL") that took a copy so far, across retries.
    local skipped, accepted = {}, {}
    local function channelDone(sent, why, handle)
        for label in pairs(handle and handle.channels or {}) do accepted[label] = true end
        if not valid() then return end
        if next(accepted) and (sent or why ~= "stale") then
            -- One data channel refused while another took it: whisper the
            -- skipped peers heard only on the one that refused.
            for _, peer in ipairs(skipped) do
                if not T.OnDataChannel(peer, accepted) then sendTo("WHISPER", peer) end
            end
        elseif not sent and (why == "route" or why == "refused" or why == "expired" or why == "evicted") then
            -- Group membership and the set of known peers may have changed while queued.
            fallbackRoutes(currentPeers(), sendTo)
        end
    end
    local queued
    -- Rows go on WootyNet straight away; the visible channel waits for a peer.
    if T.ChannelOn() and (kind == "B" or T.ChannelConfirmed() or T.NetReady() or chatLocked()) then
        queued = send(kind, data, "CHANNEL", nil, valid, channelDone)
        -- A receive-only viewer cannot identify itself for a private withdrawal.
        if queued and kind == "R" then cache.channelRowUntil, cache.recallUntil = now() + EXPIRY, now() + EXPIRY end
    end
    -- A confirmed channel can still miss guildmates and group members. Ask
    -- recent peers too; unsolicited private totals remain a fallback, also
    -- while no peer has been heard on WootyNet yet.
    local unproven = queued and kind == "R" and not chatLocked() and not T.ChannelConfirmed()
    local peers = (kind == "B" or not queued or unproven) and currentPeers(nil, false, queued ~= nil, skipped) or {}
    fallbackRoutes(peers, sendTo)
end

-- The transport queue and its peer list disappear on reload. Save the
-- withdrawal and the prior private recipients until the
-- current routes finish. A local send is the strongest receipt WoW supplies.
-- Every usable data channel just took a repeated withdrawal (recall): the
-- provisional channel withdrawal would only repeat it.
local function recentlyRecalled()
    local labels, stamp = T.ChannelLabels(), now()
    if not next(labels) or not cache.recallNext then return false end
    for label in pairs(labels) do
        if (cache.recallNext[label] or 0) <= stamp then return false end
    end
    return true
end

local function withdraw(intent, delay)
    if cache.withdrawal ~= intent then return end
    if board.sharing or now() >= intent.expires then
        cache.withdrawal = nil
        return
    end
    local function valid()
        return cache.withdrawal == intent and not board.sharing and now() < intent.expires
    end
    local waiting, retry, refused = 0, false, false
    local freshWaiting = false
    local function finishRound()
        if waiting > 0 or cache.withdrawal ~= intent then return end
        local channelOwed = cache.channelRowUntil and now() < cache.channelRowUntil and not intent.sent.CHANNEL
        if next(intent.sent) and not retry and not channelOwed then
            cache.withdrawal = nil
        else
            local nextDelay = math.min(delay * 2, refused and 1800 or 60)
            C_Timer.After(freshWaiting and 5 or delay, function() withdraw(intent, nextDelay) end)
        end
    end
    local function enqueue(route, peer, provisional)
        local key = peer or route
        if intent.sent[key] or (provisional and intent.triedChannel) then return end
        if peer then intent.attempted[T.Key(peer)] = now() end
        local handle, reason = send("W", {}, route, peer, valid, function(sent, why)
            if cache.withdrawal ~= intent then return end
            if sent and provisional then
                intent.triedChannel = true
            elseif sent or (peer and why == "offline") then
                -- Only a confirmed offline recipient ends a failed private
                -- delivery. A local refusal can clear while the viewer stays online.
                intent.sent[key] = true
                if route == "CHANNEL" then cache.channelRowUntil = nil end
                if peer and cache.recipients then cache.recipients[T.Key(peer)] = nil end
            end
            if not sent and why ~= "offline" then retry = true end
            if why == "refused" then refused = true end
            waiting = waiting - 1
            finishRound()
        end, nil, provisional and function(label)
            -- A channel that took a withdrawal in the last 25 minutes (even
            -- before a reload) needn't take the provisional one too.
            return (cache.recallNext and cache.recallNext[label] or 0) > now()
        end or nil, route == "CHANNEL" and function(label)
            -- A withdrawal copy counts as that channel's repeat too (recall).
            cache.recallNext = cache.recallNext or {}
            cache.recallNext[label] = now() + 1500
        end or nil)
        if handle then waiting = waiting + 1
        elseif reason == "full" or reason == "account" or reason == "unsupported" then retry = true end
    end
    if T.ChannelConfirmed() then
        enqueue("CHANNEL")
    elseif cache.channelRowUntil and cache.channelRowUntil > now() and T.ChannelOn() then
        -- Receive-only viewers cannot answer probes. Withdraw once on the
        -- joined channel, with one more attempt if a peer later confirms it.
        -- A recall that just went on every usable channel counts as that once.
        if recentlyRecalled() then intent.triedChannel = true else enqueue("CHANNEL", nil, true) end
    end
    fallbackRoutes({}, enqueue)
    -- Try every viewer before retrying a refused target. Keep the attempt
    -- times across reload so the first five cannot monopolize later batches.
    local previous = intent.attempted or {}
    local peers, attempted = {}, {}
    local function add(peer)
        local key = T.Key(peer)
        if attempted[key] or intent.sent[peer] or ns.Shop.IsBlocked(peer) then return end
        attempted[key] = previous[key] or 0
        peers[#peers + 1] = { name = peer, last = attempted[key] }
    end
    intent.peers = currentPeers(intent.peers, true)
    for _, peer in ipairs(intent.peers) do add(peer) end
    local stamp = now()
    for key, recipient in pairs(cache.recipients or {}) do
        if recipient.expires <= stamp then cache.recipients[key] = nil
        else add(recipient.name) end
    end
    intent.attempted = attempted
    table.sort(peers, function(a, b)
        if a.last == b.last then return a.name < b.name end
        return a.last < b.last
    end)
    if #peers > 5 then retry, freshWaiting = true, peers[6].last == 0 end
    for i = 1, math.min(5, #peers) do enqueue("WHISPER", peers[i].name) end
    finishRound()
end

-- A row sent on a data channel can sit in viewers' saves for 30 days, and
-- a withdrawal there can be missed (one channel refused, a copy dropped, a
-- viewer offline). While that's possible and sharing stays off, repeat the
-- empty withdrawal on the data channels at login and every 30 minutes.
local function recall()
    if not cache.recallUntil then return end
    -- A fresh withdrawal round sends its own; one that waits on a silent
    -- channel (receive-only viewers never confirm it) gets the repeats too.
    local intent = cache.withdrawal
    if intent and now() - (intent.started or 0) < 1500 then return end
    if board.sharing or cache.recallUntil <= now() then
        cache.recallUntil = board.sharing and cache.recallUntil or nil
        return
    end
    if not T.ChannelOn() then return end
    -- At most one repeat per data channel per 25 minutes, across reloads; a
    -- channel joined later gets its turn then (Board.ChannelReady).
    cache.recallNext = cache.recallNext or {}
    local function waiting(label) return (cache.recallNext[label] or 0) > now() end
    if waiting("NET") and waiting("CHANNEL") then return end
    -- Each channel's wait is checked as its copy is about to go and saved as
    -- it goes, so neither a reload nor a second withdrawal repeats it early.
    send("W", {}, "CHANNEL", nil, function() return not board.sharing end, nil, 60, waiting, function(label)
        cache.recallNext[label] = now() + 1500
    end)
end

local function publish()
    if not Board.Sharing() then return end
    local token, row = generation, rowForPlayer()
    latestPublication = row
    distribute("R", row, function()
        return token == generation and latestPublication == row and Board.Sharing() and weekAt(now()) == row.week
    end)
    nextSale, publishedTips = GetTime() + 300, row.lifeTips
end

-- Replaced at login while a notice is due.
function Board.TourEnded() end

-- The tour's leaderboard page showed what is shared: no chat notice needed.
function Board.DisclosureShown()
    -- A view-only account can't share yet: the notice waits for when it can.
    if not board or not board.noticeDue or not T.Available() then return end
    board.noticeDue = nil
    if started then publish() end
end

function Board.SetSharing(on)
    if not board or not isMage() then return end
    on = on == true
    if on and not T.Available() then return end
    ns.char.tour.suggestSharing = nil
    local held = board.noticeDue
    board.noticeDue = nil -- the player chose; the notice has nothing to add
    changes = changes + 1
    if board.sharing == on then
        if on and held then publish() end -- confirmed: the held row can go now
        return
    end
    generation, salePending = generation + 1, false
    board.sharing = on
    cache.withdrawal = nil
    for handle in pairs(pending) do
        rememberRecipient(handle)
        T.Cancel(handle)
        pending[handle] = nil
    end
    if on then
        cache.recallNext = nil -- recallUntil stays: an older row may still be cached somewhere
        publish()
    else
        cache.withdrawal = { expires = now() + EXPIRY, sent = {}, started = now() }
        withdraw(cache.withdrawal, 5)
    end
end

function Board.RecordSale(entry, buyer)
    if entry.goodsOnly or not board or not isMage() or not validTip(entry.tip) then return end
    rollWeek()
    countTip(entry.tip, buyer, board.week)
    if not Board.Sharing() or salePending then return end
    salePending = true
    local token = generation
    local function update()
        if token ~= generation then return end
        if publishedTips ~= board.lifeTips and GetTime() < nextSale then
            C_Timer.After(nextSale - GetTime(), update)
            return
        end
        salePending = false
        if publishedTips ~= board.lifeTips then publish() end
    end
    C_Timer.After(math.max(1, nextSale - GetTime()), update)
end

function Board.OpenTime(seconds)
    if board and isMage() then board.openSeconds = board.openSeconds + seconds end
end

-- Bound stored peers independent of UI or sharing. Expired rows cannot veto
-- a fresh sample after a long absence or survive the next login indefinitely.
local function prune(stamp)
    local count, oldest = 0, nil
    for key, row in pairs(cache.rows) do
        if stamp - row.seen >= EXPIRY then
            cache.rows[key] = nil
        else
            count = count + 1
            if not oldest or row.seen < cache.rows[oldest].seen then oldest = key end
        end
    end
    return count, oldest
end

T.On("R", function(row, sender)
    if not cache then return T.RejectBoardRow("uninitialized") end
    if not localPeer(sender) then return T.RejectBoardRow("realm") end
    local key, stamp = T.Key(sender), now()
    local week, start = weekAt(stamp)
    if cache.hidden[key] then return T.RejectBoardRow("hidden") end
    if row.week ~= week then return T.RejectBoardRow("week") end
    local priorTips, priorCopper = row.lifeTips - row.weekTips, row.lifeCopper - row.weekCopper
    if priorTips < 0 or row.buyers > row.lifeTips or priorCopper < priorTips
        or (priorTips == 0 and priorCopper ~= 0) or row.weekCopper < row.weekTips
        or row.weekCopper > row.weekTips * MAX_TIP_COPPER or priorCopper > priorTips * MAX_TIP_COPPER
        or row.lifeTips > (stamp - WOW_LAUNCH) / 60 + 60
        or row.weekTips > math.max(60, math.ceil((stamp - start) / 60)) then return T.RejectBoardRow("totals") end
    local count, oldest = prune(stamp)
    local old = cache.rows[key]
    -- Count increases whose entire observation interval lies in the last
    -- hour. After a longer absence, allow a minute per newly reported ride.
    -- At most 60 positive increments can be retained, independent of pings.
    local rises = old and old.rises or {}
    if old then
        local delta = math.max(0, row.lifeTips - old.lifeTips)
        if old.week == week then delta = math.max(delta, row.weekTips - old.weekTips) end
        local elapsed = math.max(0, stamp - old.seen)
        if delta > math.max(60, math.ceil(elapsed / 60)) then return T.RejectBoardRow("growth") end
        local total = delta
        for i = #rises, 1, -1 do
            if stamp - rises[i].start >= 3600 then table.remove(rises, i)
            else total = total + rises[i].tips end
        end
        if elapsed < 3600 and delta > 0 then
            if total > 60 then return T.RejectBoardRow("growth") end
            rises[#rises + 1] = { start = old.seen, tips = delta }
        end
    elseif count >= MAX_PEERS then
        cache.rows[oldest] = nil
    end
    local high = old and old.high or {}
    local reset = false
    for _, field in ipairs({ "lifeTips", "lifeCopper", "buyers", "weekTips", "weekCopper" }) do
        local peak = high[field] or 0
        if old and old.week ~= week and (field == "weekTips" or field == "weekCopper") then peak = 0 end
        if row[field] < peak then reset = true end
        high[field] = math.max(peak, row[field])
    end
    -- Keep transport fields immutable for other listeners.
    local saved = {}
    for field, value in pairs(row) do saved[field] = value end
    saved.name, saved.seen, saved.high = sender, stamp, high
    saved.rises, saved.reset = rises, reset
    cache.rows[key] = saved
end)

-- A channel refused after its sends looked fine (Forever can answer
-- NOT_ALLOWED_IN_CHANNEL later): send the current row again by the routes
-- that remain. A withdrawal is covered by recall() below.
T.OnChannelLost(function()
    if not cache then return end
    local token = generation
    C_Timer.After(2, function()
        if token ~= generation then return end
        if Board.Sharing() then publish() end
    end)
    if ns.MageCalls and ns.MageCalls.OfferChanged then ns.MageCalls.OfferChanged() end
end)

T.On("W", function(_, sender)
    if cache and localPeer(sender) then cache.rows[T.Key(sender)] = nil end
end)

-- At most five randomized replies per minute, one per asker. Replies go to
-- the requester alone and include only this sharing character's own counters.
local replies = {}
T.On("B", function(_, sender)
    if not Board.Sharing() or not localPeer(sender) then return end
    local tick, key = GetTime(), T.Key(sender)
    for i = #replies, 1, -1 do
        if tick >= replies[i].expires then table.remove(replies, i)
        elseif replies[i].key == key then return end
    end
    if #replies >= 5 then return end
    local heard, stamp = 0, now()
    for _, row in pairs(cache.rows) do
        if stamp - row.seen < 80 * 60 then heard = heard + 1 end
    end
    if heard > 5 and math.random(heard) > 5 then return end
    replies[#replies + 1] = { key = key, expires = tick + 60 }
    local token = generation
    C_Timer.After(math.random(2, 6), function()
        if token ~= generation or not Board.Sharing() then return end
        local row = rowForPlayer()
        send("R", row, "WHISPER", sender, function()
            return token == generation and Board.Sharing() and T.Reachable(sender) and row.week == weekAt(now())
        end, nil, 30)
    end)
end)

function Board.Request()
    if not cache or not T.Available() or GetTime() < nextRequest then return end
    nextRequest = GetTime() + 60
    local expires = nextRequest
    distribute("B", {}, function() return GetTime() < expires and T.Available() end)
end

local login = CreateFrame("Frame")
login:RegisterEvent("PLAYER_LOGIN")
login:RegisterEvent("PLAYER_ENTERING_WORLD")
login:RegisterEvent("PLAYER_LOGOUT")
login:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGOUT" then
        -- A successful send's deferred callback can still be waiting at logout.
        for handle in pairs(pending) do rememberRecipient(handle) end
        return
    end
    if cache then return end
    initialize()
    if not cache then return end
    prune(now())
    if cache.withdrawal then withdraw(cache.withdrawal, 5) end
    if board.noticeDue then
        -- Rows wait for this (Board.Sharing), so nothing goes out before it.
        -- While the tour is open its leaderboard page tells them instead.
        local function tell(closed)
            if not board.noticeDue then return end
            -- An unfinished first tour discloses it on its leaderboard page,
            -- or Board.TourEnded tells them when it's skipped or closed.
            if not closed and ns.char.tour and ns.char.tour.done == 0 then return end
            -- A view-only account sends nothing: keep the notice for when it can.
            if not T.Available() then return end
            board.noticeDue = nil
            if board.sharing then
                ns.Print(Board.NOTICE)
                publish()
            end
        end
        Board.TourEnded = function()
            C_Timer.After(1, function()
                if not (ns.Options and ns.Options.TourVisible and ns.Options.TourVisible()) then tell(true) end
            end)
        end
        C_Timer.After(8, tell)
    end
    local token = generation
    C_Timer.After(math.random(20, 40), function()
        started = true
        if token == generation then publish() end
        recall()
        Board.Request()
    end)
    local function heartbeat()
        publish()
        recall()
        if T.ChannelOn() then Board.Request() end
        C_Timer.After(1800, heartbeat)
    end
    C_Timer.After(1800, heartbeat)
end)

-- WootyNet joined after the login round went out (a late General, a click):
-- publish and ask there too, with the usual random delay.
function Board.ChannelReady()
    if not started or not cache then return end
    recall()
    local token = generation
    C_Timer.After(math.max(math.random(2, 6), nextRequest - GetTime() + 1), function()
        if token == generation then publish() end
        Board.Request()
    end)
end

function Board.Hide(name)
    local key = T.Key(name)
    if cache and key and cache.rows[key] then
        cache.hidden[key], cache.rows[key] = true, nil
    end
end

function Board.Rows(field, ascending, period)
    local list = {}
    if not cache then return list end
    local stamp = now()
    local week = weekAt(stamp)
    prune(stamp)
    for _, saved in pairs(cache.rows) do
        if not ns.Shop.IsBlocked(saved.name) then
            local row = { name = saved.name, seen = saved.seen, level = saved.level, version = saved.version,
                reset = saved.reset, lifeCopper = saved.lifeCopper, lifeTips = saved.lifeTips, buyers = saved.buyers,
                weekCopper = saved.week == week and saved.weekCopper or 0, weekTips = saved.week == week and saved.weekTips or 0 }
            list[#list + 1] = row
        end
    end
    if Board.Sharing() then
        local row = rowForPlayer()
        row.name, row.seen, row.self = T.UnitIdentity("player"), stamp, true
        row.openSeconds = board.openSeconds
        list[#list + 1] = row
    end
    -- Rank remains the gold rank for the chosen period when a reader sorts
    -- the table alphabetically or by portals, customers, or last seen.
    period = period or "weekCopper"
    local function sort(key, asc)
        table.sort(list, function(a, b)
            if (a.reset == true) ~= (b.reset == true) then return not a.reset end
            if a[key] == b[key] then return a.name < b.name end
            if asc then return a[key] < b[key] end
            return a[key] > b[key]
        end)
    end
    sort(period, false)
    local rank
    for index, row in ipairs(list) do
        if row.reset then break end
        if index == 1 or row[period] ~= list[index - 1][period] then rank = index end
        row.rank = rank
    end
    if ascending or (field and field ~= period) then sort(field or period, ascending) end
    return list
end

function Board.Open()
    ns.Net.OnClick() -- a click: finish a WootyNet join a timer couldn't do
    if isMage() then ns.Options.Toggle("board") else ns.Options.OpenCustomerBoard() end
end
