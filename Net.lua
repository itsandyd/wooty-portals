-- WootyNet: a hidden chat channel that carries only Wooty add-on messages
-- (leaderboard rows, On call offers and "Count me" shops), so Wooty players find each other
-- without joining the visible WootyPortals channel. It is joined after login,
-- kept out of every chat window, never sent visible chat, and left alone when
-- the game's channel limit is reached or the server refuses it; the
-- WootyPortals channel, guild and party routes keep working either way.
local _, ns = ...
local Net = { NAME = "WootyNet", MAX = ns.MAX_CHANNELS }
ns.Net = Net

-- state: why we are or aren't in it, for /wooty debug board and calls.
-- stopped: refused, left by hand or turned off; no more automatic joins this session.
local session = { state = "waiting", stopped = false, needsClick = false, joining = false, scheduled = false }

-- Channel APIs are off limits while chat messaging is locked down.
local function locked()
    return ns.ChatLocked() or (InChatMessagingLockdown and InChatMessagingLockdown()) or false
end

function Net.On()
    return ns.char ~= nil and ns.char.wootyNet ~= false
end

function Net.IsOurs(baseName, channelName)
    if ns.IsSecret(baseName, channelName) then return false end
    local name = type(baseName) == "string" and baseName ~= "" and baseName
        or (type(channelName) == "string" and channelName:gsub("^%d+%.%s*", "")) or ""
    return name:lower() == Net.NAME:lower()
end

-- Its /number while we're in it, whether or not the setting is on.
function Net.Slot()
    if locked() then return nil end
    local id = GetChannelName and GetChannelName(Net.NAME)
    if ns.IsSecret(id) or type(id) ~= "number" or id <= 0 then return nil end
    return id
end

-- The slot add-on messages may use: in it, and the setting on.
function Net.Id()
    if not Net.On() then return nil end
    return Net.Slot()
end

function Net.IsSlot(target)
    local id = Net.Slot()
    return id ~= nil and tonumber(target) == id
end

function Net.State()
    if not Net.On() then return "off" end
    if Net.Slot() then return "joined" end
    return session.state
end

-- Take it out of each chat window's channel list: the live list current
-- clients draw from, and the saved tick boxes older ones keep.
local REMOVERS = {
    function(chatFrame) return ChatFrame_RemoveChannel(chatFrame, Net.NAME) end,
    function(chatFrame) return chatFrame:RemoveChannel(Net.NAME) end,
    function(chatFrame) return RemoveChatWindowChannel(chatFrame:GetID(), Net.NAME) end,
}
function Net.Hide()
    if locked() then return end
    for i = 1, math.max(tonumber(NUM_CHAT_WINDOWS) or 10, 10) do
        local chatFrame = _G["ChatFrame" .. i]
        if type(chatFrame) == "table" then
            for _, remove in ipairs(REMOVERS) do pcall(remove, chatFrame) end
        end
    end
end

-- Chat frames never show its text or its join, leave and notice lines.
local function filter(_, _, ...)
    local channelName, baseName = select(4, ...), select(9, ...)
    return Net.IsOurs(baseName, channelName)
end
local FILTERED = { "CHAT_MSG_CHANNEL", "CHAT_MSG_CHANNEL_NOTICE", "CHAT_MSG_CHANNEL_NOTICE_USER",
    "CHAT_MSG_CHANNEL_JOIN", "CHAT_MSG_CHANNEL_LEAVE" }

local function joinedCount()
    return #ns.Shop.JoinedChannels(true)
end

local function stop(state)
    session.stopped, session.needsClick, session.state = true, false, state
end

-- The lowest free channel number: the one a join would get.
local function lowestFree()
    for slot = 1, Net.MAX do
        local id = GetChannelName(slot)
        if ns.IsSecret(id) or type(id) ~= "number" or id <= 0 then return slot end
    end
    return Net.MAX + 1
end

-- Time to take a slot: /1 and /2 are taken (General and Trade keep their
-- numbers, even if one drops out for a moment) and the WootyPortals channel
-- isn't still on its way (so it keeps its usual number). A wait that has
-- run 90 seconds without that (no Trade outside cities, no General in the
-- wild) joins anyway; it counts until /1 and /2 are both taken again.
local function ready(waited)
    if (waited or 0) >= 90 then return true end
    if lowestFree() <= 2 then return false end
    session.capReached = false
    return not ns.Channel.Waiting()
end

-- Off but still in it (a join answered late, or a leave blocked by lockdown): leave.
local leaving = false
local function reconcile()
    if not ns.char or Net.On() or leaving then return end
    if locked() then
        leaving = true
        C_Timer.After(2, function()
            leaving = false
            reconcile()
        end)
        return
    end
    if Net.Slot() and LeaveChannelByName then
        -- Our own leave; its YOU_LEFT (within 15 s) isn't a /leave by hand.
        session.leaving = GetTime()
        if not pcall(LeaveChannelByName, Net.NAME) then session.leaving = nil end
    end
end

-- In it: hide it, and let the leaderboard use it if login's round went out without it.
local function joined()
    if not Net.On() then
        session.joining = false
        reconcile()
        return
    end
    local fresh = session.state ~= "joined"
    session.state, session.needsClick, session.joining = "joined", false, false
    Net.Hide()
    if fresh and ns.Board and ns.Board.ChannelReady then ns.Board.ChannelReady() end
end

-- fromClick: a click or typed command, when the game surely lets an add-on join.
-- force: the readiness wait is already done. After a refusal or a /leave only
-- Net.Set(true) (the setting or /wooty net on) tries again.
function Net.Join(fromClick, force)
    if not Net.On() then return end
    if locked() then
        if not session.stopped then Net.Schedule() end -- the wait retries once chat unlocks
        return
    end
    if Net.Slot() then
        joined()
        return
    end
    if session.stopped then return end
    -- A click got no answer with ten or more channels: the server may allow fewer than
    -- the game says. Not again by itself until they're in fewer than ten.
    if session.state == "no answer" and joinedCount() >= 10 then return end
    if session.joining and (not fromClick or session.joining.fromClick) then return end
    if not force and not ready() then
        -- A timer's try got no answer with ten or more channels: only a click tries again.
        if session.needsClick and joinedCount() >= 10 then return end
        Net.Schedule() -- too early to take a slot; the wait joins when it's time
        return
    end
    -- At the game's limit: say so once a session (a silent miss left boards
    -- stale for days) and keep the other routes. The next login, or
    -- /wooty net on after leaving a channel, tries again.
    if joinedCount() >= Net.MAX then
        session.state = "full"
        if not session.fullNoticed then
            session.fullNoticed, Net.justNoticed = true, true
            ns.Print("You're in " .. Net.MAX .. " chat channels, the game's limit, so Wooty Portals couldn't join its hidden channel, WootyNet."
                .. " The leaderboard and On call may miss other mages. Leave a channel, then type /wooty net on.")
        end
        return
    end
    local join = JoinTemporaryChannel or JoinChannelByName
    if not join then
        session.state = "unsupported"
        return
    end
    local attempt = { fromClick = fromClick }
    session.joining, session.needsClick, session.state = attempt, false, "joining"
    pcall(join, Net.NAME)
    C_Timer.After(5, function()
        if session.joining ~= attempt then return end
        session.joining = false
        if Net.Slot() then
            joined()
        elseif session.state == "joining" then
            -- A timer may not be allowed to join; the next bar click tries again.
            session.state, session.needsClick = fromClick and "no answer" or "needs a click", not fromClick
        end
    end)
end

-- A click retries a join a timer couldn't make, still after General and
-- Trade unless the 90-second wait already ran out.
function Net.OnClick()
    if session.needsClick then Net.Join(true, session.capReached) end
end

-- A deliberate click (On call): join now if it's time, honouring an expired wait.
function Net.ClickJoin()
    Net.Join(true, session.capReached)
end

-- One wait at a time, from login or from a join asked for too early.
function Net.Schedule(delay)
    if session.scheduled then return end
    session.scheduled = true
    local waited = 0
    local function try()
        if not Net.On() or session.stopped or Net.Slot() then
            session.scheduled = false
            reconcile() -- off but still in it from an earlier session
            return
        end
        if locked() then
            C_Timer.After(2, try)
            return
        end
        if ready(waited) then
            session.scheduled = false
            -- Only a wait that ran out with /1 or /2 still free counts as expired.
            if waited >= 90 and lowestFree() <= 2 then session.capReached = true end
            Net.Join(false, true)
        else
            waited = waited + 2
            C_Timer.After(2, try)
        end
    end
    C_Timer.After(delay or 2, try)
end

function Net.Set(on)
    ns.char.wootyNet = on and true or false
    if on then
        -- A fresh try: drop an old off, left, refused or full state; a join
        -- still in flight keeps "joining" so its timeout settles it.
        session.stopped, session.needsClick = false, false
        -- Already joined stays joined (in lockdown Slot() can't check).
        if session.state ~= "joined" then session.state = session.joining and "joining" or "waiting" end
        Net.Join(true, session.capReached)
    else
        session.needsClick, session.state = false, "off"
        reconcile()
    end
end

-- CHANNEL_PASSWORD_REQUEST: a password on WootyNet means it isn't ours to use.
local function passwordRequest(channelName)
    if type(channelName) ~= "string" or ns.IsSecret(channelName) or not Net.IsOurs(nil, channelName) then return end
    stop("refused: password")
    session.joining = false
    if StaticPopup_Hide then C_Timer.After(0, function() StaticPopup_Hide("CHAT_CHANNEL_PASSWORD") end) end
end

local REFUSED = { WRONG_PASSWORD = "password", BANNED = "banned", INVALID_NAME = "invalid name",
    NOT_ALLOWED_IN_CHANNEL = "not allowed", TRIAL_RESTRICTED = "trial account" }

-- CHAT_MSG_CHANNEL_NOTICE(_USER): kind, ..., channelName, ..., index, baseName
local function notice(kind, _, _, channelName, _, _, _, _, baseName)
    if ns.IsSecret(kind, channelName, baseName) or not Net.IsOurs(baseName, channelName) then return end
    if kind == "YOU_JOINED" or kind == "YOU_CHANGED" then
        joined()
    elseif kind == "YOU_LEFT" then
        local ours = session.leaving and GetTime() - session.leaving < 15
        session.leaving = nil
        if ours and Net.On() then -- turned back on before the leave landed: join again
            session.state = "waiting"
            Net.Join(false) -- automatic and through the usual wait, so a click can still finish it
            return
        end
        -- Turned off, /leave or a kick: not again this session.
        stop(Net.On() and "left" or "off")
    elseif REFUSED[kind] then
        session.joining = false -- settled: /wooty net on can try again at once
        stop("refused: " .. REFUSED[kind])
    end
end

function Net.Debug()
    if locked() then return "WootyNet locked" end
    local id = Net.Slot()
    return ("WootyNet setting=%s state=%s slot=%s channels=%d/%d"):format(Net.On() and "on" or "off",
        Net.State(), id and tostring(id) or "none", joinedCount(), Net.MAX)
end

local hooked = false
local frame = CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_LOGIN", "CHANNEL_PASSWORD_REQUEST", "CHAT_MSG_CHANNEL_NOTICE", "CHAT_MSG_CHANNEL_NOTICE_USER",
    "CHANNEL_UI_UPDATE", "UPDATE_CHAT_WINDOWS", "UPDATE_FLOATING_CHAT_WINDOWS" }) do
    frame:RegisterEvent(event)
end
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        if not hooked then
            hooked = true
            if ChatFrame_AddMessageEventFilter then
                for _, name in ipairs(FILTERED) do pcall(ChatFrame_AddMessageEventFilter, name, filter) end
            end
            if hooksecurefunc then
                for _, name in ipairs({ "FCF_OpenNewWindow", "FCF_OpenTemporaryWindow", "FCF_DockFrame" }) do
                    if type(_G[name]) == "function" then pcall(hooksecurefunc, name, function() Net.Hide() end) end
                end
            end
        end
        Net.Schedule(12)
    elseif event == "CHANNEL_PASSWORD_REQUEST" then
        passwordRequest(...)
    elseif event == "CHAT_MSG_CHANNEL_NOTICE" or event == "CHAT_MSG_CHANNEL_NOTICE_USER" then
        notice(...)
    elseif not Net.On() then
        reconcile()
    else
        if Net.Slot() then Net.Hide() end
    end
    -- Back where /1 and /2 are taken (setting on or off): an earlier expired wait no longer counts.
    if event ~= "PLAYER_LOGIN" and not locked() and lowestFree() > 2 then session.capReached = false end
end)
