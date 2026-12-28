-- The optional extra line after a paid ride. The H exchange is silent and
-- works on both character modes, including a customer who never opens a shop.
local _, ns = ...
local T = ns.Transport
local Recruit = {}
ns.Recruit = Recruit

local members = {} -- one record for each continuous stay in our party/subgroup
local queuedQuery
local REPLY_TTL = 5

local function readParty()
    local current, count, expected = {}, 0, 0
    if IsInGroup() then
        for i = 1, 4 do
            local name = T.UnitIdentity("party" .. i)
            local key = T.Key(name)
            if key and not current[key] then
                current[key] = members[key] or { name = name }
                count = count + 1
            end
        end
        expected = GetNumSubgroupMembers and GetNumSubgroupMembers()
            or (not IsInRaid() and GetNumGroupMembers() - 1) or count
    end
    members = current
    return count >= expected
end

local function historyKey(key)
    if key:find("-", 1, true) then return key end
    return key .. T.UnnamedRealmScope()
end

-- The line for this sale, or nil when it or its thank-you is emptied. A sale
-- of only food or water has its own two texts (2.7.1).
local function lineFor(goodsOnly)
    local messages = ns.db.messages
    local thanks, line = messages.tip, messages.recruit
    if goodsOnly then thanks, line = messages.tipGoods, messages.recruitGoods end
    return thanks ~= "" and line ~= "" and line or nil
end

-- goodsOnly nil: not known yet (they just joined), so either line will do
local function eligible(target, key, goodsOnly)
    return ns.db and ns.db.send.tip and ns.db.send.recruit
        and (lineFor(goodsOnly) or goodsOnly == nil and lineFor(true))
        -- Older bare records have no recoverable realm. Honor those previous sends.
        and not ns.db.recruited[key] and not ns.db.recruited[historyKey(key)]
        and not ns.Shop.IsBlocked(target) and not T.Known(target)
end

-- Coalesce new members into a single query while it waits for the transport.
-- Start the reply window only once that query actually left the send queue.
local function ask(member)
    local previous = member.query
    if previous and not previous.failed and (not previous.ready or GetTime() - previous.ready < 60) then return end
    member.query = nil -- an expired probe cannot authorize a send if the new probe is refused
    local query = queuedQuery
    if not query or query.handle.state ~= "queued" then
        query = {}
        query.handle = T.Send("H", { state = "query" }, "PARTY", nil, {
            ttl = 10,
            valid = function()
                readParty()
                for key, peer in pairs(members) do
                    if peer.query == query and (ns.open or peer.afterReply) and eligible(peer.name, key) then return true end
                end
                return false
            end,
            done = function(sent)
                if queuedQuery == query then queuedQuery = nil end
                query.failed = not sent
                if not sent then
                    for _, peer in pairs(members) do
                        if peer.query == query then peer.afterReply = nil end
                    end
                    return
                end
                C_Timer.After(REPLY_TTL + 2, function()
                    query.ready = GetTime()
                    readParty()
                    for _, peer in pairs(members) do
                        if peer.query == query and peer.afterReply then
                            local deliver = peer.afterReply
                            peer.afterReply = nil
                            deliver()
                        end
                    end
                end)
            end,
        })
        if not query.handle then return end
        queuedQuery = query
    end
    member.query = query
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("GROUP_ROSTER_UPDATE")
frame:SetScript("OnEvent", function()
    readParty()
    if ns.open and select(2, UnitClass("player")) == "MAGE" then
        for key, peer in pairs(members) do
            if not peer.query and eligible(peer.name, key) then ask(peer) end
        end
    end
end)

T.On("H", function(fields, sender)
    if fields.state ~= "query" then return end
    readParty()
    local key = T.Key(sender)
    local peer = members[key]
    if not peer or (peer.reply and peer.reply.state == "queued") then return end
    peer.reply = T.Send("H", { state = "reply" }, "PARTY", nil, {
        ttl = REPLY_TTL,
        valid = function()
            readParty()
            return members[key] == peer and not ns.Shop.IsBlocked(sender)
        end,
    })
end)

function Recruit.AfterTip(target, values, ticket, goodsOnly)
    goodsOnly = goodsOnly == true
    local key = T.Key(target)
    if not key or not eligible(target, key, goodsOnly) then return end
    local complete = readParty()
    local peer = members[key]
    if not peer and not complete then return end -- membership still loading, so a handshake could be missed
    local wasOpen = ns.open
    local function deliver()
        if not eligible(target, key, goodsOnly) or ns.ChatLocked() or (wasOpen and not ns.open)
            or (ticket and ns.tickets[ticket.name] ~= ticket) then return end
        local text = ns.Format(lineFor(goodsOnly), values)
        if text == "" then return end
        -- Group size includes the mage. Never route this through raid chat,
        -- even in a two-player raid or with only one visible party unit.
        local sent
        if peer and members[key] == peer and not IsInRaid() and GetNumGroupMembers() == 2
            and ns.db.replyInParty and ns.db.via.recruit ~= "whisper" then
            sent = ns.TrySendChat(text, ns.Shop.GroupChat())
        else
            sent = ns.TrySendChat(text, "WHISPER", target)
        end
        if sent then ns.db.recruited[historyKey(key)] = true end
    end
    if not peer then deliver(); return end
    ask(peer) -- also covers a fast trade before the roster event, or reopening in a party
    local query = peer.query
    if not query or query.failed then return end
    if query.ready then deliver() else peer.afterReply = deliver end
end
