-- Pst.lua: someone who answers your advert with just "pst" or "me pls" (2.8.0).
-- A clear one is invited as if they'd whispered "inv" (2.9.0, Shop.OnChat). The
-- others ("yes"), and any that can't be invited just now, get a row on the bar
-- with an Invite button. Kept in memory only.
local ADDON, ns = ...
local Pst = {}
ns.Pst = Pst

local AFTER_AD, ROW_FOR, ROWS_MAX = 300, 180, 6 -- seconds after an advert or yell; seconds a row stays; rows at once
local CLASS_WAIT = 5 -- seconds a clear reply waits for the game to tell their class

local rows = {} -- [Shop.PeerKey] = ticket-shaped entry, pstOnly = true
Pst.rows = rows
local classes = {} -- [Shop.PeerKey, so per realm] = their class, once the game has told it; kept until logout
local advertAt = -math.huge -- GetTime() of your last advert, portal yell or food and water yell

local function refresh()
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
end

function Pst.Advertised()
    advertAt = GetTime()
end

local function set(words)
    local out = {}
    for word in words:gmatch("%S+") do out[word] = true end
    return out
end
-- Punctuation outside plain ASCII: long dots and dashes, and the full-width and
-- East Asian marks some keyboards type ("pst！", "yes。").
local MARKS = { "\226\128[\128-\191]", "\226\129[\128-\175]", "\239\188[\129-\143\154-\160\187-\191]", "\239\189[\128\155-\165]",
                "\227\128[\128-\131\136-\145\148-\159]", "\227\131\187", "\194[\160\161\171\183\187\191]", "\216[\140\155\159]" }

-- A short reply is only these words, with at least one that answers.
local ANSWER = set("pst psst interested intrested intersted interrested me yes yess yea yeah yep yup ye ya yah")
local YES = set("yes yess yea yeah yep yup ye ya yah") -- could be answering something else: a row, never an invite
local ONLY_FIRST = set("ye ya yah") -- "yes" as the first word, "you" anywhere else: "hey ya!", "would ya be interested?"
local ASKS = set("would still") -- with a "?" they ask you: "would be interested?", "still interested?"
local AROUND = set("i im am id be would very still too pls plz please ty thx thanks hi hey hello yo")
local WORDS_MAX = 5

-- Whether it's a short reply, and whether it's a clear one: no "yes" in it, no question.
function Pst.IsReply(text)
    local question = text:find("?", 1, true) or text:find("\239\188\159", 1, true) -- full-width too
        or text:find("\216\159", 1, true) or text:find("\226\129[\135-\137]") -- Arabic; doubled
    local count, answers, clear = 0, false, not question
    text = text:lower():gsub("\226\128[\152\153]", "") -- "i’m"
    for _, mark in ipairs(MARKS) do text = text:gsub(mark, " ") end
    text = text:gsub("['`]", ""):gsub("%p", " "):gsub("%f[%w]p s t%f[%W]", "pst")
    for word in text:gmatch("%S+") do
        count = count + 1
        answers = answers or ANSWER[word]
        clear = clear and not YES[word]
        if not (ANSWER[word] or AROUND[word]) or ONLY_FIRST[word] and count > 1 or question and ASKS[word] then return false end
    end
    return answers and count <= WORDS_MAX or false, clear
end

-- Whether Shop.OnChat reads this whisper as "inv": a clear short reply, soon enough after your advert.
function Pst.Invites(text)
    if not ns.db.pstInvite or GetTime() - advertAt > AFTER_AD then return false end
    local reply, clear = Pst.IsReply(text)
    return reply and clear
end

function Pst.ClassOf(key)
    return classes[key]
end

-- Someone who may have a row: not blocked, not a class you skip, not still in
-- the wait after declining an invite.
function Pst.Allowed(entry)
    local key = ns.Shop.PeerKey(entry.fullName)
    for id in pairs(entry.ids) do classes[key] = classes[key] or ns.Shop.SenderClass(id) end -- the game may only know it later
    entry.class = classes[key]
    return ns.db.pstRows and not ns.Shop.IsBlocked(entry.name) and not ns.Shop.HeldOff(entry.fullName)
        and not (entry.class and ns.db.skipClasses[entry.class])
end

-- Their row goes: they're a customer, waiting or in your group now, asked for
-- something, or you clicked its x.
function Pst.Drop(address)
    local key = ns.Shop.PeerKey(address)
    if rows[key] then
        rows[key] = nil
        refresh()
    end
end

-- You invited them by hand: the game says so with or without their realm.
function Pst.Invited(who)
    local exact = ns.Shop.PeerKey(who)
    local known = rows[exact] ~= nil
    for key, entry in pairs(rows) do
        if key == exact or not known and not who:find("-", 1, true) and entry.fullName:match("^[^%-]+") == who then rows[key] = nil end
    end
    refresh()
end

-- Their invite came to nothing: the row they had before it is back, as old as it was (2.9.1).
function Pst.Restore(entry)
    local key = ns.Shop.PeerKey(entry.fullName)
    if not rows[key] and Pst.Allowed(entry) then
        rows[key], entry.movedTo = entry, nil
        refresh()
    end
end

function Pst.Clear()
    if next(rows) then
        for key in pairs(rows) do rows[key] = nil end
        refresh()
    end
end

-- Every line Wooty reads: a class it tells is remembered, and no later line
-- undoes it. From someone with a row, an id that tells none yet is kept to ask again.
function Pst.Seen(key, id)
    if not classes[key] then classes[key] = ns.Shop.SenderClass(id) end
    local entry = rows[key]
    if entry then
        if type(id) == "string" and not ns.IsSecret(id) then entry.ids[id] = true end
        if not Pst.Allowed(entry) then Pst.Drop(entry.fullName) end
    end
end

-- A whisper that asks for nothing, from someone who isn't on the bar or in
-- your group (Shop.OnChat checks all that but the order and where? rows).
-- again: the chat event, to read once more if only their class, still unknown, keeps them from an invite.
function Pst.Hear(name, sender, text, guid, again)
    local key = ns.Shop.PeerKey(sender)
    if rows[key] or GetTime() - advertAt > AFTER_AD or not Pst.IsReply(text)
        or ns.orders[name] or ns.Shop.HeldFor(sender)
        or ns.Match.ListIn(ns.db.blockedWords, text) then
        return
    end
    local entry = { name = name, fullName = sender, src = "WHISPER", message = text, created = time(),
                    paid = 0, joined = false, pstOnly = true, pst = true, ids = {}, again = again }
    if type(guid) == "string" and not ns.IsSecret(guid) then entry.ids[guid] = true end
    if not Pst.Allowed(entry) then return end
    local count = 0
    for _ in pairs(rows) do count = count + 1 end
    if count >= ROWS_MAX then return end
    rows[key] = entry
    ns.PlayAlert()
    ns.Stats.Activity(name, "WHISPER", text, "a short reply to your advert: a row with an Invite button")
    refresh()
end

-- Every second: rows that have been up long enough go, quietly, and so does
-- anyone blocked or skipped since.
function Pst.Tick()
    local now, known = time(), {}
    for _, entry in pairs(rows) do
        if now - entry.created >= ROW_FOR or not Pst.Allowed(entry) then
            Pst.Drop(entry.fullName)
        elseif entry.again and (entry.class or now - entry.created >= CLASS_WAIT) then
            if entry.class then known[#known + 1] = entry.again end
            entry.again = nil
        end
    end
    for _, event in ipairs(known) do ns.Shop.OnChat(unpack(event, 1, event.n)) end
end

-- Oldest first, for the bar.
function Pst.List()
    local list = {}
    for _, entry in pairs(rows) do list[#list + 1] = entry end
    table.sort(list, function(a, b)
        if a.created ~= b.created then return a.created < b.created end
        return a.name < b.name
    end)
    return list
end

---------------------------------------------------------------------------
-- Right-click on "where to?" (2.8.0): whispers them your question, from the click
---------------------------------------------------------------------------
local ASK_GAP, SENT_FOR = 10, 2 -- seconds between two asks of one player; seconds the row says "sent"
local askedAt = {} -- [Shop.PeerKey] = GetTime() the whisper went out

local function sinceAsked(entry)
    local at = askedAt[ns.Shop.PeerKey(entry.fullName or entry.name)]
    return at and GetTime() - at or math.huge
end

function Pst.JustAsked(entry)
    return not entry.demo and sinceAsked(entry) < SENT_FOR
end

-- What a right-click on this row's destination would do right now, for the click
-- and the tooltip alike: "send" and the words, why not ("asked", "blocked",
-- "empty", "locked", "paused", "gone"), or nil where there's nothing to ask.
function Pst.AskState(entry)
    if not (entry and ns.Shop.CanSetDestination(entry)) or entry.dest or ns.Shop.GoodsOnly(entry) then return nil end
    if not ns.Shop.OnBar(entry) then return "gone" end
    local state = entry.pstOnly and ns.Shop.PstState(entry)
    if state and state ~= true then return state end
    if ns.Shop.IsBlocked(entry.name) then return "blocked" end
    if sinceAsked(entry) < ASK_GAP then return "asked" end
    local text = ns.Format(ns.db.messages.whereTo, { name = entry.name })
    if not text:find("%S") then return "empty" end
    if ns.ChatLocked() then return "locked" end
    return "send", text
end

-- could: whether it could be sent when the button went down
function Pst.AskWhere(entry, could)
    local state, text = Pst.AskState(entry)
    if state == "blocked" then
        ns.Print(entry.name .. " is on your block list, so nothing was sent.")
    elseif state == "empty" then
        ns.Print("Your \"Where to?\" whisper is empty. Write one in Settings > Messages.")
    elseif state == "locked" then
        ns.Print("The game has locked chat for now, so nothing was sent. Try again in a moment.")
    elseif entry and entry.pstOnly and (state == "paused" or state == "gone") then
        ns.Shop.PstReady(entry) -- says why, or takes the row off
    elseif state == "send" and could and ns.SendChat(text, "WHISPER", entry.fullName or entry.name) then
        askedAt[ns.Shop.PeerKey(entry.fullName or entry.name)] = GetTime()
        C_Timer.After(SENT_FOR, refresh)
        C_Timer.After(ASK_GAP, refresh) -- the tooltip says when another click sends again
        refresh()
    end
end

---------------------------------------------------------------------------
-- Right-click on a customer's status (2.11.0): whispers them the message that
-- fits where they stand, from the click. Only what their row already knows
-- decides it, never what they've said in chat.
---------------------------------------------------------------------------
-- [Shop.PeerKey] = { [message key, and "say:" .. its words] = GetTime() it went out, last = GetTime() of any }:
-- by its words too, as you may have given two of them the same
local quickAt = {}

-- Which message fits: its key in db.messages, or nil where none does.
local function quickKey(entry)
    if entry.queued then return "quickWait" end
    if not entry.joined or entry.travelled then return nil end
    if entry.place then return "quickWhere" end
    if not entry.seenNear then return nil end -- not with you yet, as far as the game says
    if ns.Shop.PortalUp(entry) then return "quickUp" end
    if ns.db.orders and entry.order then return ns.Shop.OrderStocked(entry) and "quickTrade" or "quickWait" end
    return not ns.Shop.GoodsOnly(entry) and "quickWait" or nil
end

local function quickSince(entry, key)
    local sent = quickAt[ns.Shop.PeerKey(entry.fullName or entry.name)]
    return sent and sent[key] and GetTime() - sent[key] or math.huge
end

-- At most 255 bytes, as the game sends, without cutting a letter in half.
local function fit(text)
    if #text <= 255 then return text end
    local last = 255
    while last > 0 and (text:byte(last + 1) or 0) >= 128 and text:byte(last + 1) < 192 do last = last - 1 end
    return text:sub(1, last)
end

function Pst.JustSent(entry)
    return not entry.demo and quickSince(entry, "last") < SENT_FOR
end

-- What a right-click would do right now, for the click and the tooltip alike:
-- "send", the exact words and their key, or why not ("asked", "blocked",
-- "empty", "locked"), or nil where no message fits.
function Pst.QuickState(entry)
    local key = entry and not entry.demo and ns.Shop.OnBar(entry) and quickKey(entry)
    if not key then return nil end
    if ns.Shop.IsBlocked(entry.name) then return "blocked" end
    local words = ns.db.messages[key]
    if ns.Shop.Prepaid(entry) then words = ns.Shop.WithoutPrice(words) end
    local text = fit(ns.Format(words, { name = entry.name, destination = entry.dest }))
    if quickSince(entry, key) < ASK_GAP or quickSince(entry, "say:" .. text) < ASK_GAP then return "asked" end
    if not text:find("%S") then return "empty" end
    if ns.ChatLocked() then return "locked" end
    return "send", text, key
end

-- seen: the words it would have sent when the button went down. If that has
-- changed since, nothing goes out: the tooltip shows the new ones first.
function Pst.QuickSend(entry, seen)
    local state, text, key = Pst.QuickState(entry)
    if state == "locked" then
        ns.Print("The game has locked chat for now, so nothing was sent. Try again in a moment.")
    elseif state == "send" and text == seen and ns.SendChat(text, "WHISPER", entry.fullName or entry.name) then
        local who = ns.Shop.PeerKey(entry.fullName or entry.name)
        local sent, now = quickAt[who] or {}, GetTime()
        quickAt[who] = sent
        for what, at in pairs(sent) do if now - at >= ASK_GAP then sent[what] = nil end end
        sent[key], sent["say:" .. text], sent.last = now, now, now
        C_Timer.After(SENT_FOR, refresh)
        refresh()
    end
end
