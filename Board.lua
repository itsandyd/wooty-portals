-- The game supplies each row's owner. Buyer identities and open time stay on
-- this character; only the fields in rowForPlayer ever leave the client.
local _, ns = ...
local Board, T = {}, ns.Transport
ns.Board = Board

local DAY, EXPIRY, MAX_PEERS = 86400, 30 * 86400, 500
-- Relays (2.2.0): rows heard first-hand in the last week are passed on to
-- someone who asks, a few at a time; see the V and Z handlers for the rules.
local RELAY_AGE, RELAY_BUNDLE, RELAY_PER_VIA, MAX_RELAYED = 7 * DAY, 6, 25, 250
-- Generous outer limits for a first sample with no previous observation.
local WOW_LAUNCH, MAX_TIP_COPPER = 1101168000, 100000000000
local board, cache, realm
local generation, nextSale, salePending, publishedTips = 0, 0, false, nil
local nextRequest, pending = 0, {}
local askedAt, relayCounts = nil, {}
local latestPublication
local started, changes = false, 0

-- Counts sharing changes this session, so a stale tour draft can't undo a later one.
function Board.Changes() return changes end

-- Said once per mage whose sharing was switched on by default (2.1.1).
Board.NOTICE = "Leaderboard sharing is now on for this mage. Other Wooty players see your character name, level, Wooty version, gold tipped and paid rides this week and all time, and how many customers you've had. Never customer names or chat. Wooty players who see your row may pass it on to other Wooty players on your realm. To turn it off, untick Share my numbers in Settings › Stats, or type /wooty share off."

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
    -- relayed: rows passed on by others; withdrawn: who we heard turn sharing
    -- off, and when; passed: withdrawals passed on by others.
    cache.relayed, cache.withdrawn, cache.passed = cache.relayed or {}, cache.withdrawn or {}, cache.passed or {}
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
    for key, row in pairs(cache.relayed) do
        if stamp - row.seen >= EXPIRY then cache.relayed[key] = nil end
    end
    for key, gone in pairs(cache.withdrawn) do
        if stamp - gone.seen >= EXPIRY then cache.withdrawn[key] = nil end
    end
    for key, gone in pairs(cache.passed) do
        if stamp - gone.seen >= EXPIRY then cache.passed[key] = nil end
    end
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

-- Totals that could be true of a row heard at stamp.
local function plausible(row, stamp)
    local _, start = weekAt(stamp)
    local priorTips, priorCopper = row.lifeTips - row.weekTips, row.lifeCopper - row.weekCopper
    return not (priorTips < 0 or row.buyers > row.lifeTips or priorCopper < priorTips
        or (priorTips == 0 and priorCopper ~= 0) or row.weekCopper < row.weekTips
        or row.weekCopper > row.weekTips * MAX_TIP_COPPER or priorCopper > priorTips * MAX_TIP_COPPER
        or row.lifeTips > (stamp - WOW_LAUNCH) / 60 + 60
        or row.weekTips > math.max(60, math.ceil((stamp - start) / 60)))
end

-- Count increases whose entire observation interval lies in the last
-- hour. After a longer absence, allow a minute per newly reported ride.
-- At most 60 positive increments can be retained, independent of pings.
-- Returns the increase and the rises still inside the hour; old is untouched.
local function growth(old, row, stamp)
    local delta = math.max(0, row.lifeTips - old.lifeTips)
    if old.week == weekAt(stamp) then delta = math.max(delta, row.weekTips - old.weekTips) end
    local elapsed = math.max(0, stamp - old.seen)
    if delta > math.max(60, math.ceil(elapsed / 60)) then return nil end
    local total, kept = delta, {}
    for _, rise in ipairs(old.rises or {}) do
        if stamp - rise.start < 3600 then
            kept[#kept + 1], total = rise, total + rise.tips
        end
    end
    if elapsed < 3600 and delta > 0 and total > 60 then return nil end
    return delta, kept, elapsed
end

T.On("R", function(row, sender)
    if not cache then return T.RejectBoardRow("uninitialized") end
    if not localPeer(sender) then return T.RejectBoardRow("realm") end
    local key, stamp = T.Key(sender), now()
    local week = weekAt(stamp)
    if cache.hidden[key] then return T.RejectBoardRow("hidden") end
    if row.week ~= week then return T.RejectBoardRow("week") end
    if not plausible(row, stamp) then return T.RejectBoardRow("totals") end
    local count, oldest = prune(stamp)
    local old = cache.rows[key]
    local rises = {}
    if old then
        local delta, kept, elapsed = growth(old, row, stamp)
        if not delta then return T.RejectBoardRow("growth") end
        rises = kept
        if elapsed < 3600 and delta > 0 then rises[#rises + 1] = { start = old.seen, tips = delta } end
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
    -- First-hand beats anything passed on, and sharing is back on.
    cache.relayed[key], cache.withdrawn[key], cache.passed[key] = nil, nil, nil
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

-- A withdrawal at or after seen, unless whoever passed it on is now blocked.
local function covers(gone, seen)
    return gone ~= nil and gone.seen >= seen and not (gone.via and ns.Shop.IsBlocked(gone.via))
end

-- Remember a withdrawal for 30 days, so no relay older than it brings the row
-- back. via: who passed it on (nil: heard from the mage). The two kinds are
-- kept apart: passed-on ones can't replace or push out ones heard first-hand,
-- and only those are passed on again. A marker pushed out while a row from
-- before it could still be relayed leaves a cutoff no relay may be older than.
local function tombstone(key, name, seen, via)
    local list = via and cache.passed or cache.withdrawn
    local gone = list[key]
    if covers(gone, seen) then return end
    if not gone then
        local count, oldest = 0, nil
        for k, g in pairs(list) do
            count = count + 1
            if not oldest or g.seen < list[oldest].seen then oldest = k end
        end
        if count >= (via and MAX_RELAYED or MAX_PEERS) then
            local evicted = list[oldest].seen
            if now() - evicted < RELAY_AGE then cache.relayFloor = math.max(cache.relayFloor or 0, evicted) end
            list[oldest] = nil
        end
    end
    list[key] = { name = name, seen = seen, via = via, viaKey = via and T.Key(via) }
end

-- A row heard first-hand before a later withdrawal isn't shown or passed on,
-- but stays as the yardstick for relays (totals that can't go down). The row
-- keeps its own mark, so it stays hidden even if the marker list drops it.
local function withdrawnSince(key, row)
    return covers(cache.withdrawn[key], row.seen) or covers(cache.passed[key], row.seen)
        or covers(row.withdrawn, row.seen)
end

T.On("W", function(_, sender)
    if not cache or not localPeer(sender) then return end
    local key = T.Key(sender)
    cache.rows[key], cache.relayed[key] = nil, nil
    tombstone(key, sender, now())
end)

-- Relays (V rows, Z withdrawals). Anyone can claim anything about a mage who
-- isn't here, so: only by whisper, only just after our own request, a few
-- per relayer; never about us, the relayer itself, or a hidden or blocked
-- mage; never older than what we heard first-hand (direct rows win, and
-- totals we saw can't go down); shown grey with the relayer's name.
local function rejectRelay(why) T.RejectBoardRow("relay-" .. why) end

local function relayGate(data, sender)
    if not cache then return nil, "uninitialized" end
    if not localPeer(sender) then return nil, "realm" end
    local via = T.Key(sender)
    if cache.hidden[via] then return nil, "hidden" end
    if not askedAt or GetTime() - askedAt > 120 then return nil, "unasked" end
    relayCounts[via] = (relayCounts[via] or 0) + 1
    if relayCounts[via] > RELAY_BUNDLE + 2 then return nil, "rate" end
    local key = T.Key(data.subject)
    if not key or not localPeer(data.subject) or key == via or key == T.Key(T.UnitIdentity("player"))
        or cache.hidden[key] or ns.Shop.IsBlocked(data.subject) then return nil, "subject" end
    local stamp = now()
    if data.seen > stamp + 60 then return nil, "age" end
    return key, nil, via, stamp
end

-- A cached relay counts only while its relayer isn't blocked.
local function liveRelay(key)
    local held = cache.relayed[key]
    return held and not ns.Shop.IsBlocked(held.via) and held or nil
end

T.On("V", function(row, sender)
    local key, why, via, stamp = relayGate(row, sender)
    if not key then return rejectRelay(why) end
    local seen = row.seen
    if stamp - seen >= RELAY_AGE then return rejectRelay("age") end
    if row.week ~= weekAt(seen) or not plausible(row, seen) then return rejectRelay("totals") end
    local direct = cache.rows[key]
    if seen <= (cache.relayFloor or 0) or covers(cache.withdrawn[key], seen) or covers(cache.passed[key], seen)
        or (direct and covers(direct.withdrawn, seen)) then
        return rejectRelay("withdrawn")
    end
    if direct then
        if direct.seen >= seen then return rejectRelay("older") end
        -- Not below the highest totals we've seen first-hand (so a mage whose
        -- counters went backwards can't regain a rank through a relay).
        local high = direct.high or direct
        for _, field in ipairs({ "lifeTips", "lifeCopper", "buyers", "weekTips", "weekCopper" }) do
            local weekly = field == "weekTips" or field == "weekCopper"
            if (not weekly or direct.week == row.week) and row[field] < (high[field] or direct[field]) then
                return rejectRelay("backwards")
            end
        end
        if not growth(direct, row, seen) then return rejectRelay("growth") end
    end
    local held = liveRelay(key)
    if held and held.seen >= seen then return rejectRelay("older") end
    local mine, total, oldest = 0, 0, nil
    for k, r in pairs(cache.relayed) do
        total = total + 1
        if r.viaKey == via and k ~= key then mine = mine + 1 end
        if not oldest or r.seen < cache.relayed[oldest].seen then oldest = k end
    end
    if mine >= RELAY_PER_VIA then return rejectRelay("cap") end
    if not cache.relayed[key] and total >= MAX_RELAYED then cache.relayed[oldest] = nil end
    local saved = {}
    for field, value in pairs(row) do saved[field] = value end
    saved.subject, saved.name, saved.via, saved.viaKey = nil, T.Identity(row.subject), sender, via
    cache.relayed[key] = saved
end)

-- A withdrawal passed on hides every row heard before it. A false one can
-- only hide a mage until they're next heard first-hand. It isn't passed on
-- again: only withdrawals heard from the mage are.
T.On("Z", function(data, sender)
    local key, why, via, stamp = relayGate(data, sender)
    if not key then return rejectRelay(why) end
    if stamp - data.seen >= EXPIRY then return rejectRelay("age") end
    local direct, held = cache.rows[key], cache.relayed[key]
    -- A withdrawal heard the same second as a row wins, as for relayed rows.
    if direct and direct.seen > data.seen then return rejectRelay("older") end
    if held and held.seen <= data.seen then cache.relayed[key] = nil end
    if direct and not covers(direct.withdrawn, data.seen) then
        direct.withdrawn = { seen = data.seen, via = sender, viaKey = via }
    end
    tombstone(key, T.Identity(data.subject), data.seen, sender)
end)

local function relayAware(version)
    local major, minor = tostring(version or ""):match("^(%d+)%.(%d+)%.")
    return not major or tonumber(major) > 2 or (tonumber(major) == 2 and tonumber(minor) >= 2)
end

-- Answering someone's request: pass on a few withdrawals and rows we heard
-- first-hand (rows from the last week), at most once per asker per 30
-- minutes and to two askers a minute. Nothing passed on to us goes further,
-- so a made-up row or withdrawal never travels past whom its maker sends it.
local relayBundles, relayedTo, forwarded = {}, {}, {}
local function relay(asker, token)
    local key, tick, stamp = T.Key(asker), GetTime(), now()
    for k, untilAt in pairs(relayedTo) do
        if untilAt <= tick then relayedTo[k] = nil end
    end
    if relayedTo[key] then return end
    for i = #relayBundles, 1, -1 do
        if tick - relayBundles[i] >= 60 then table.remove(relayBundles, i) end
    end
    if #relayBundles >= 2 or not relayAware(cache.rows[key] and cache.rows[key].version) then return end
    local tombs, rows = {}, {}
    for k in pairs(forwarded) do
        if not cache.withdrawn[k] then forwarded[k] = nil end
    end
    for k, gone in pairs(cache.withdrawn) do
        if k ~= key and stamp - gone.seen < EXPIRY then tombs[#tombs + 1] = { key = k, gone = gone } end
    end
    -- The withdrawals passed on longest ago (or never) first, newest among those.
    table.sort(tombs, function(a, b)
        local x, y = forwarded[a.key] or -1, forwarded[b.key] or -1
        if x ~= y then return x < y end
        if a.gone.seen ~= b.gone.seen then return a.gone.seen > b.gone.seen end
        return a.key < b.key
    end)
    for k, row in pairs(cache.rows) do
        if k ~= key and stamp - row.seen < RELAY_AGE and not row.reset and not ns.Shop.IsBlocked(row.name)
            and not withdrawnSince(k, row) then
            rows[#rows + 1] = { key = k, row = row }
        end
    end
    -- A random few, so several answers to the same request cover more mages.
    table.sort(rows, function(a, b) return a.key < b.key end)
    for i = #rows, 2, -1 do
        local j = math.random(i)
        rows[i], rows[j] = rows[j], rows[i]
    end
    local outgoing = {}
    for i = 1, math.min(2, #tombs) do
        local item = tombs[i]
        outgoing[#outgoing + 1] = { "Z", { subject = item.gone.name, seen = item.gone.seen },
            function() return cache.withdrawn[item.key] == item.gone end,
            function() forwarded[item.key] = GetTime() end }
    end
    for i = 1, math.min(RELAY_BUNDLE - #outgoing, #rows) do
        local item, r = rows[i], rows[i].row
        outgoing[#outgoing + 1] = { "V", { subject = r.name, seen = r.seen, level = r.level, week = r.week,
            weekCopper = r.weekCopper, weekTips = r.weekTips, lifeCopper = r.lifeCopper, lifeTips = r.lifeTips,
            buyers = r.buyers, version = r.version },
            function() return cache.rows[item.key] == r and not withdrawnSince(item.key, r) end }
    end
    if #outgoing == 0 then return end
    relayedTo[key], relayBundles[#relayBundles + 1] = tick + 1800, tick
    -- The server saying they've logged off ends the rest of the bundle.
    local offline = false
    for _, packet in ipairs(outgoing) do
        local still, went = packet[3], packet[4]
        send(packet[1], packet[2], "WHISPER", asker, function()
            return not offline and token == generation and Board.Sharing() and T.Reachable(asker) and still()
        end, function(sent, why)
            if why == "offline" then offline = true end
            if sent and went then went() end
        end, 60)
    end
end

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
        -- Relays follow only once the answer itself went out (so not to someone
        -- the server says has logged off).
        send("R", row, "WHISPER", sender, function()
            return token == generation and Board.Sharing() and T.Reachable(sender) and row.week == weekAt(now())
        end, function(sent) if sent then relay(sender, token) end end, 30)
    end)
end)

function Board.Request()
    if not cache or not T.Available() or GetTime() < nextRequest then return end
    nextRequest = GetTime() + 60
    askedAt, relayCounts = GetTime(), {}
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

-- Hiding a mage also drops every row they passed on, and ignores their relays.
function Board.Hide(name)
    local key = T.Key(name)
    if cache and key and (cache.rows[key] or cache.relayed[key]) then
        cache.hidden[key], cache.rows[key], cache.relayed[key] = true, nil, nil
        for k, row in pairs(cache.relayed) do
            if row.viaKey == key then cache.relayed[k] = nil end
        end
        for k, gone in pairs(cache.passed) do
            if gone.viaKey == key then cache.passed[k] = nil end
        end
        for _, row in pairs(cache.rows) do
            if row.withdrawn and row.withdrawn.viaKey == key then row.withdrawn = nil end
        end
    end
end

function Board.Rows(field, ascending, period)
    local list = {}
    if not cache then return list end
    local stamp = now()
    local week = weekAt(stamp)
    prune(stamp)
    -- A row passed on is newer than the one heard first-hand (or there's none),
    -- unless we've since blocked whoever passed it on.
    local function passedOn(key)
        local saved = cache.relayed[key]
        return saved and not ns.Shop.IsBlocked(saved.via) and saved or nil
    end
    for _, from in ipairs({ cache.rows, cache.relayed }) do
        for key, saved in pairs(from) do
            local show
            if from == cache.relayed then show = passedOn(key) ~= nil
            else show = not passedOn(key) and not withdrawnSince(key, saved) end
            if show and not ns.Shop.IsBlocked(saved.name) then
                local row = { name = saved.name, seen = saved.seen, level = saved.level, version = saved.version,
                    reset = saved.reset, lifeCopper = saved.lifeCopper, lifeTips = saved.lifeTips, buyers = saved.buyers,
                    weekCopper = saved.week == week and saved.weekCopper or 0, weekTips = saved.week == week and saved.weekTips or 0,
                    via = saved.via }
                list[#list + 1] = row
            end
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
