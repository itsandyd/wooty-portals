-- A customer's session starts with a click. Only the selected mage can answer.
local _, ns = ...
local C, T, D = {}, ns.Transport, ns.Discovery
ns.Customer = C

local active, message, finder, settings, scanFeedback
local destination, preferredMode, page = nil, nil, 1
local withdrawalJobs = {}
local refresh -- redraw only a visible finder
local function prefs() return ns.char.customer end
local function status(text)
    scanFeedback = nil
    message = text ~= "" and text or nil
    refresh()
end

local function groupMember(c)
    for _, unit in ns.Shop.GroupUnits() do
        if UnitExists(unit) and T.Key(T.UnitIdentity(unit)) == c.key then return true end
    end
end

local function rowFor(key, dest)
    for _, row in ipairs(D.Rows(dest)) do
        if row.key == key then return row end
    end
end

local function rideMode(row, town, resting)
    if row.busy then return nil end
    if town ~= "" and town == ns.MageCalls.BookingTown(row.town) then return "local" end
    if resting and ns.MageCalls.IsRemoteTown(town) and row.remote and row.resting and row.scroll
        and ns.MageCalls.IsRemoteTown(row.town) then return "remote" end
end

local function sent(c)
    return c.job and c.job.state == "sent"
end

-- Only the private cancellation is durable. A saved record never authorizes
-- an invite, a rest update, or progress on a previous ride.
local function settleWithdrawal(key, record)
    local attempt = withdrawalJobs[key]
    if attempt and attempt.job and attempt.job.state == "sent" then
        withdrawalJobs[key], prefs().withdrawals[key] = nil, nil
        if record.reason == "cancelled" then
            prefs().retry[key] = math.max(prefs().retry[key] or 0, time() + 5)
        end
        return true
    end
end

local function sendWithdrawal(key, record)
    if settleWithdrawal(key, record) then return end
    local attempt = withdrawalJobs[key]
    local remaining = record.expires - time()
    if remaining <= 0 then
        if attempt and attempt.job then T.Cancel(attempt.job) end
        withdrawalJobs[key], prefs().withdrawals[key] = nil, nil
        return
    end
    if attempt and ((attempt.job and attempt.job.state == "queued") or GetTime() < attempt.retryAt) then return end
    local job = T.Send("X", { id = record.id, reason = record.reason }, "WHISPER", record.name, {
        ttl = math.min(120, remaining),
        valid = function() return prefs().withdrawals[key] == record and time() < record.expires end,
    })
    withdrawalJobs[key] = { job = job, retryAt = GetTime() + 8 }
end

local function saveWithdrawal(c, reason)
    -- A call expiring on our own timer can still send its final X.
    local remaining = reason == "expired" and 15 or math.ceil(c.untilTime - GetTime())
    local record = { name = c.name, id = c.id, reason = reason, expires = time() + remaining }
    prefs().withdrawals[c.key] = record
    return record
end

local function endCall(c, text, cancel, retry)
    if active ~= c then return end
    active = nil
    if c.job then T.Cancel(c.job) end
    if c.update then T.Cancel(c.update) end
    if c.receipt then T.Cancel(c.receipt) end
    if cancel and sent(c) then
        sendWithdrawal(c.key, saveWithdrawal(c, cancel))
    end
    if retry then prefs().retry[c.key] = time() + 120 end
    status(text)
end

local function expire(c)
    endCall(c, "Call expired. " .. c.name, "expired", true)
end

local progress = { accepted = 1, invited = 2, travelling = 3, arrived = 4, portal = 5 }
local descriptions = { accepted = "Call accepted", invited = "Invite issued", travelling = "Mage on the way",
    arrived = "Mage arrived", portal = "Portal open" }

local function complete(c)
    prefs().previous[c.key] = true
    endCall(c, "Ride complete. " .. c.name)
end

-- A zone event can beat all of the mage's queued progress. A joined buyer
-- at the agreed destination gets one minute for the mage to observe arrival
-- and dispatch its 30-second queued status. Pickup consent ends here.
local function observeLocation(c)
    local town = ns.MageCalls.PickupTown(true)
    if not c.joined then
        local here, rest = ns.MageCalls.Location()
        if here ~= c.town or (c.mode == "remote" and not rest) then
            endCall(c, "Pickup changed. Choose a ride from your current town.", "cancelled")
            return true
        end
    end
    if not c.atDestination and town == c.town then return false end
    if c.joined and ns.MageCalls.AtDestination(c.dest, town) then
        if c.mageDone then complete(c); return true end
        if not c.atDestination then
            c.atDestination = true
            c.finalUntil = c.finalUntil or GetTime() + 60
            status("At destination. Waiting for " .. c.name .. " to confirm the ride.")
        end
        -- The party unit may disappear before the mage samples our map. A
        -- private P/done from the buyer reports arrival for this booking.
        if not c.receipt or c.receipt.state == "dropped" then
            c.receipt = T.Send("P", { id = c.id, state = "done" }, "WHISPER", c.name, {
                ttl = 60, valid = function()
                    return active == c and GetTime() < math.min(c.finalUntil, c.untilTime)
                        and ns.MageCalls.AtDestination(c.dest, ns.MageCalls.PickupTown(true))
                end,
            })
        end
        return false
    end
    if c.mode ~= "remote" then return false end
    local _, resting = ns.MageCalls.Location()
    if town == "" and (not resting or c.stage >= progress.travelling) then return false end
    endCall(c, "Pickup changed. Book a new ride from your inn.", "cancelled")
    return true
end

local function timedOut(c)
    if GetTime() >= c.untilTime then
        if c.detached then endCall(c, "Group left. Ride completion unconfirmed.")
        else expire(c) end
        return true
    end
    if c.finalUntil and GetTime() >= c.finalUntil then
        endCall(c, "Ride completion unconfirmed. " .. c.name, "cancelled")
        return true
    end
end

local function matching(data, sender)
    local c = active
    if not c or not sent(c) or data.id ~= c.id or T.Key(sender) ~= c.key then return end
    if timedOut(c) or observeLocation(c) then return end
    return c
end

local function onProgress(data, sender)
    local c = matching(data, sender)
    if not c then return end
    local state = data.state
    if state == "failed" then endCall(c, "Ride ended. " .. c.name); return end
    if state == "done" then
        -- A queued portal notice can expire before the later done packet.
        -- In that case we need our own destination observation on this ride.
        if c.joined then
            if c.stage == progress.portal or c.atDestination then complete(c)
            else
                c.mageDone = true
                c.finalUntil = c.finalUntil or GetTime() + 60
            end
        end
        return
    end
    local stage = progress[state]
    if stage <= c.stage
        or ((state == "travelling" or state == "arrived") and c.mode ~= "remote") then return end
    if stage >= progress.travelling and not c.joined then
        -- A portal may already be open when we join. The mage can see our
        -- group slot a moment before our own client gets its roster update.
        if not c.early or stage > progress[c.early] then c.early = state end
        return
    end
    c.stage = stage
    if state == "portal" and c.mageDone then complete(c); return end
    if stage <= progress.invited and not c.joined then
        -- A late acceptance gets a short invite window, never an indefinite one.
        c.untilTime = math.min(c.started + 90, GetTime() + 60)
    end
    if prefs().sound and (state == "accepted" or state == "portal") then ns.PlayAlert(true) end
    if not c.atDestination and (not c.joined or stage > progress.invited) then
        if state == "portal" then status("Portal open. Take " .. c.name .. "'s portal to " .. c.dest .. ".")
        elseif c.mode == "remote" and stage <= progress.travelling then status(c.name .. " is coming — stay resting.")
        else status(descriptions[state] .. " · " .. c.name) end
    end
end
T.On("A", onProgress)
T.On("P", onProgress)
T.On("D", function(data, sender)
    local c = matching(data, sender)
    if c and not c.joined then
        endCall(c, c.name .. " · " .. data.reason, nil,
            data.reason == "declined" or data.reason == "expired" or data.reason == "cooldown")
    end
end)

local function updateRest(c)
    if c.mode ~= "remote" or c.stage >= progress.travelling then return end
    local town, resting = ns.MageCalls.Location()
    resting = not c.atDestination and resting and town == c.town
    if c.update and c.update.state ~= "dropped" then
        -- A send can have left the queue before its completion callback runs.
        if resting == c.updateRest then return end
        T.Cancel(c.update)
    elseif c.lastRest == resting and GetTime() < c.nextRest then return end
    c.updateRest = resting
    local job
    job = T.Send("U", { id = c.id, resting = resting }, "WHISPER", c.name, {
        ttl = 8, valid = function()
            local here, rest = ns.MageCalls.Location()
            return active == c and not c.detached and GetTime() < c.untilTime and c.stage < progress.travelling
                and groupMember(c) and (not c.atDestination and rest and here == c.town) == resting
        end,
        done = function(ok)
            if c.update ~= job then return end
            c.update = nil
            if ok then c.lastRest, c.nextRest = resting, GetTime() + 8 end
        end,
    })
    c.update = job
end

local function observe()
    for key, record in pairs(prefs().withdrawals) do sendWithdrawal(key, record) end
    local c = active
    if not c then return end
    if timedOut(c) or observeLocation(c) then return
    elseif ns.Shop.IsBlocked(c.name) then
        endCall(c, "Mage blocked. Call closed.", "cancelled")
    elseif groupMember(c) and not c.detached and sent(c) then
        if not c.joined then
            c.joined, c.untilTime = true, GetTime() + ns.MageCalls.RIDE_SECONDS
            status(c.mode == "remote" and c.name .. " is coming — stay resting." or "Grouped with " .. c.name)
            if c.early then
                onProgress({ id = c.id, state = c.early }, c.name)
                c.early = nil
            end
        end
        updateRest(c)
    elseif c.joined and not c.detached then
        -- The game can disband the group before the mage's last P packets drain.
        c.detached = true
        c.finalUntil = c.finalUntil or GetTime() + 60
        status("Group left. Waiting for the mage's final status.")
    elseif not c.joined and IsInGroup() then
        endCall(c, "Joined another group. Call cancelled.", "cancelled")
    end
end

local function invite(sender, _, _, _, nativeRealm)
    local c = active
    if not c or c.joined or c.acceptTried or not sent(c) or GetTime() >= c.untilTime
        or IsInGroup() or ns.IsSecret(sender, nativeRealm) or T.Key(sender) ~= c.key or ns.Shop.IsBlocked(sender)
        or (nativeRealm == false and not sender:find("-", 1, true)) then return end
    if observeLocation(c) then return end
    c.acceptTried = true
    local accept = AcceptGroup or (C_PartyInfo and C_PartyInfo.AcceptInvite)
    if ns.Guarded(accept) then
        if StaticPopup_Hide then StaticPopup_Hide("PARTY_INVITE") end
        status("Accepting invite from " .. c.name)
    else
        status("Accept the invite from " .. c.name .. " in the game.")
    end
end

local function call(button)
    local pressed = button.pressed
    button.pressed = nil
    if pressed and (pressed.key ~= button.key or pressed.dest ~= destination or pressed.mode ~= button.mode or pressed.shop
        or pressed.town ~= button.town or pressed.origin ~= button.origin) then
        status("The listing changed. Choose the mage again.")
        return
    end
    if active or IsInGroup() or not destination or not button.key then return end
    local row = rowFor(button.key, destination)
    if not row or ns.Shop.IsBlocked(row.name) then status("That mage is no longer listed."); return end
    if not T.Available() or D.ScanStatus() == "restricted" then status("Private calls are unavailable here."); return end
    if prefs().withdrawals[row.key] then status("Waiting for the previous cancellation to send."); return end
    local wait = (prefs().retry[row.key] or 0) - time()
    if wait > 0 then status(("Try this mage again in %ds."):format(wait)); return end
    local town, resting = ns.MageCalls.Location()
    local mode = rideMode(row, town, resting)
    if ns.MageCalls.AtDestination(destination, town) or not mode or mode ~= button.mode or town ~= button.origin or row.town ~= button.town then
        status("The ride changed. Choose the mage again.")
        return
    end
    local c = { key = row.key, name = row.name, dest = destination, mode = mode, town = town,
        stage = 0, started = GetTime(), untilTime = GetTime() + 60 }
    active = c
    -- Persist just the counter so a reload in the same second cannot reuse an ID.
    prefs().serial = (prefs().serial or 0) % 1000000000 + 1
    c.id = ("%x-%x"):format(time(), prefs().serial)
    c.job = T.Send("C", { id = c.id, destination = c.dest, mode = mode, resting = resting, town = town },
        "WHISPER", c.name, { ttl = 60, valid = function()
            if active ~= c or GetTime() >= c.untilTime or IsInGroup() then return false end
            local current = rowFor(c.key, c.dest)
            local here, rest = ns.MageCalls.Location()
            return current and current.town == row.town and here == town and not ns.MageCalls.AtDestination(c.dest, here) and (mode == "local" or rest)
                and rideMode(current, here, rest) == mode
        end, done = function(ok, why)
            if active ~= c then return end
            if not ok then
                if why == "expired" then expire(c) else endCall(c, "Call could not be sent. Refresh the listing.") end
            elseif c.stage == 0 and not c.acceptTried and not c.joined then status("Call sent to " .. c.name) end
        end })
    if c.job then status("Call queued for " .. c.name)
    else endCall(c, "Cannot queue the call. Try again shortly.") end
end

-- Whisper, beside an open shop (2.12.0): the chat box, set to that mage, with a
-- request in it. The player can edit it and sends it with Enter.
local function openWhisper(name, text)
    local open = (ChatFrameUtil and ChatFrameUtil.OpenChat) or ChatFrame_OpenChat
    if type(open) ~= "function" or not DEFAULT_CHAT_FRAME then return false end
    local ok, box = pcall(open, nil, DEFAULT_CHAT_FRAME)
    if not ok or not box then return false end
    -- The words go in last, so they're never in a box that would say them somewhere else. The box is told who it's for. From "/w First Last Hi" the game would have to guess where the name ends.
    local player, realm = name:match("^([^%-]+)(%-.+)$")
    local target = realm and player .. realm:gsub("%s", "") or name
    local set, right = pcall(function()
        box:SetAttribute("tellTarget", target)
        box:SetAttribute("chatType", "WHISPER")
        if box.UpdateHeader then box:UpdateHeader() elseif ChatEdit_UpdateHeader then ChatEdit_UpdateHeader(box) end
        return box:GetAttribute("tellTarget") == target and box:GetAttribute("chatType") == "WHISPER"
    end)
    if not (set and right) then
        box:Hide()
        return false
    end
    box.setText = 0 -- nothing else is waiting to go in
    box:SetText(text)
    return true
end

-- What came of a Whisper click. A call that's going keeps its own line.
local function whisperStatus(text)
    if active then refresh() else status(text) end
end

local function whisper(button)
    local pressed = button.pressed
    button.pressed = nil
    if not destination or not button.key then return end
    if pressed and (pressed.key ~= button.key or pressed.dest ~= destination or not pressed.shop) then
        whisperStatus("The list changed. Choose the mage again.")
        return
    end
    for _, shop in ipairs(ns.Cities.OpenShops()) do
        if shop.key == button.key then
            if not openWhisper(shop.name, "Hi! Could you sell me a portal to " .. destination .. "?") then
                whisperStatus("Couldn’t open the chat box. Try Whisper again.")
            else whisperStatus("Edit your whisper in chat, then press Enter to send.") end
            return
        end
    end
    whisperStatus("That mage is no longer listed.")
end

-- A row's button now stands for this mage and action, or nobody. If that's a change
-- under the mouse, its tooltip was about someone else and so may be the click on its
-- way: the button does nothing until the mouse has left it (or it was hidden). A press
-- already held is for nobody now, even if the mouse leaves and comes back with it.
local function bind(b, key, shop)
    -- a button that's off doesn't notice the mouse arriving, so ask too
    if (b.key ~= key or b.shop ~= shop) and (b.over or b:IsVisible() and b:IsMouseOver()) then
        b.moved = true
        if b.pressed then b.pressed.key = nil end
        if GameTooltip:IsOwned(b) then GameTooltip:Hide() end
    end
    b.key, b.shop = key, shop
end

-- Who's listed here now, to see whether the finder still shows it.
local function shopKeys()
    local keys = {}
    for i, shop in ipairs(ns.Cities.OpenShops()) do keys[i] = shop.key .. shop.place end
    return table.concat(keys, "\n")
end

local function cancel()
    if active then endCall(active, "Call cancelled.", "cancelled") end
end

local function leave()
    if not IsInGroup() then return end
    local fn = C_PartyInfo and C_PartyInfo.LeaveParty or LeaveParty
    if not ns.Guarded(fn) then status("Use the game's Leave Party control.") end
end

local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, event, ...)
    if event == "PARTY_INVITE_REQUEST" then invite(...); return end
    if event == "PLAYER_LOGOUT" then
        -- Do not restore invite permission after a reload. Release a sent call
        -- privately on return, if still fresh, so the mage can take other calls.
        for key, record in pairs(prefs().withdrawals) do settleWithdrawal(key, record) end
        if active and sent(active) then
            saveWithdrawal(active, "cancelled")
        end
        return
    end
    observe()
    refresh()
end)

function C.Login()
    local p = ns.char.customer
    if type(p) ~= "table" then p = {}; ns.char.customer = p end
    if p.sound == nil then p.sound = ns.db.sound end
    if p.minimapButton == nil then p.minimapButton = ns.db.minimapButton end
    p.minimapAngle = p.minimapAngle or ns.db.minimapAngle
    p.previous, p.retry = p.previous or {}, p.retry or {}
    for key, deadline in pairs(p.retry) do if deadline <= time() then p.retry[key] = nil end end
    p.withdrawals = p.withdrawals or {}
    local old = p.interrupted
    p.interrupted = nil
    -- Earlier builds saved only logout time, even for an already grouped ride.
    if old and old.at + ns.MageCalls.RIDE_SECONDS > time() and T.Key(old.name) then
        p.withdrawals[T.Key(old.name)] = { name = old.name, id = old.id,
            reason = "cancelled", expires = old.at + ns.MageCalls.RIDE_SECONDS }
    end
    for key, record in pairs(p.withdrawals) do
        sendWithdrawal(key, record)
        message = "Previous call closed after reload."
    end
    for _, event in ipairs({"PARTY_INVITE_REQUEST", "GROUP_ROSTER_UPDATE", "PLAYER_UPDATE_RESTING",
        "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "ZONE_CHANGED_NEW_AREA", "PLAYER_ENTERING_WORLD", "PLAYER_LOGOUT"}) do
        events:RegisterEvent(event)
    end
    C_Timer.NewTicker(1, function()
        observe()
        if finder and finder:IsShown() then
            local state, wait, gate = D.ScanStatus()
            if state ~= finder.scanState or wait ~= finder.scanWait or gate ~= finder.scanGate or shopKeys() ~= finder.shopKeys then refresh() end
        end
    end)
    ns.UI.MinimapButton()
    if ns.Channel.On() then ns.Channel.Schedule() end
end

local function button(parent, text, x, y, width, action, anchor, primary)
    local b = ns.UI.CustomerButton(parent, text, primary)
    b:SetPoint(anchor or "TOPLEFT", x, anchor and y or -y)
    b:SetSize(width, 24)
    b:SetScript("OnClick", action)
    return b
end

local function label(parent, x, y, width, font, anchor)
    local text = ns.UI.Label(parent, ns.UI.CustomerFont(font or "GameFontHighlightSmall"))
    text:SetPoint(anchor or "TOPLEFT", x, anchor and y or -y)
    text:SetWidth(width)
    text:SetJustifyV("TOP")
    return text
end

local function placeAt(frame, x, top)
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", x, -top)
end

local function controlWidth(minimum, text)
    return math.max(minimum, ns.UI.Measure(ns.UI.CustomerFont("GameFontHighlight"), text) + 20)
end

local function window(name, heading, w, h)
    local f, header, title = ns.UI.Dialog(name)
    f:SetSize(w, h)
    title:SetFontObject(ns.UI.CustomerFont("GameFontNormalLarge"))
    title:SetText(heading)
    button(header, "X", -8, -5, 30, function() f:Hide() end, "TOPRIGHT")
    return f
end

local function cities()
    local offers = {}
    for _, row in ipairs(D.Rows()) do
        for _, key in ipairs(row.destinations or {}) do offers[key] = true end
    end
    local choices = {}
    local town = ns.MageCalls.Location()
    local faction = UnitFactionGroup("player")
    for _, city in ipairs(ns.CITIES) do
        if not city.later and (city.faction == faction or city.faction == "Both")
            and (not city.maybe or offers[city.key]) and not ns.MageCalls.AtDestination(city.key, town) then choices[#choices + 1] = city.key end
    end
    return choices
end

local PER_PAGE = 4
local scanHints = {
    account = "Calls are unavailable on this account.",
    lockdown = "The game has temporarily locked chat messaging.",
    instance = "Calls are unavailable while the game reports you are in an instance.",
    ["addon-lockdown"] = "The game blocked add-on messages for this session (code 11).",
    unsupported = "Private calls are unavailable on this client.",
    ["channel-off"] = "Community discovery is off. Type /wooty net on, enable WootyPortals or join a guild to see offers.",
    ["channel-unavailable"] = "Not connected to other Wooty players yet. Join the WootyPortals channel or a guild to see offers.",
    ["channel-refused"] = "The game refused add-on messages in WootyPortals.",
    throttled = "The game is limiting offer requests. Try again shortly.",
    unavailable = "Offer discovery is unavailable right now.",
}

local function zoneName()
    local zone = GetRealZoneText and GetRealZoneText()
    if not ns.IsSecret(zone) and (not zone or zone == "") then zone = GetZoneText and GetZoneText() end
    if not ns.IsSecret(zone) and type(zone) == "string" and zone ~= "" then return zone end
end

local function publicChannels()
    local channels, community = {}, nil
    if not GetChannelName then return channels end
    for slot = 1, ns.MAX_CHANNELS do
        local ok, id, name = pcall(GetChannelName, slot)
        if ok and not ns.IsSecret(id, name) and id == slot and type(name) == "string" then
            local source = ns.Channel.RequestSource(nil, name)
            if source == "WOOTY" then
                community = { id = id, name = name }
                channels[#channels + 1] = community
            elseif source then
                channels[#channels + 1] = { id = id, name = name }
            end
        end
    end
    return channels, community
end

local function closeDraft(f)
    f.draft = nil
    f.form:Hide()
end

local function selectChannel(f, channel)
    f.draft.channel = channel
    f.channel:SetText(channel and ("Channel: /" .. channel.id .. " " .. channel.name .. "  >") or "Choose a public channel  >")
end

local function requestLocation()
    local town, resting = ns.MageCalls.Location()
    local place = town ~= "" and town or ns.MageCalls.PickupTown(true)
    if place == "" then place = zoneName() end
    if resting and town ~= "" then
        local inn = ns.MageCalls.PickupTown(false) == ""
        return place, "resting at " .. place .. (inn and " inn" or "")
    end
    return place, place and ("at " .. place) or "location unknown"
end

-- The portal city this place is, for a request an open shop there invites for.
-- Nil anywhere else, and in the other faction's cities: nobody could sell there.
local function requestCity(place)
    local city = ns.CityByKey[place]
    if city and not city.later and not city.maybe
        and (city.faction == "Both" or city.faction == UnitFactionGroup("player")) then return city.key end
end

local function writeRequest(f)
    if not destination or active or f.draft or not f.write:IsShown() then return end
    local location = requestLocation()
    if ns.MageCalls.AtDestination(destination, location) then refresh(); return end
    f.draft = { location = location, dest = destination }
    local channels, community = publicChannels()
    selectChannel(f, community)
    status(#channels == 0 and "No joined public channel is available." or "")
end

local function chooseChannel(f)
    if not f.draft then return end
    local channels = publicChannels()
    local nextIndex = 1
    for i, channel in ipairs(channels) do
        if f.draft.channel and channel.id == f.draft.channel.id and channel.name == f.draft.channel.name then
            nextIndex = i % #channels + 1
            break
        end
    end
    if channels[nextIndex] then selectChannel(f, channels[nextIndex]) end
    status(channels[nextIndex] and "" or "No joined public channel is available.")
end

local function openRequestInChat(f)
    local draft = f.draft
    if not draft or active or not draft.channel then return end
    local place, description = requestLocation()
    if place ~= draft.location or destination ~= draft.dest or ns.MageCalls.AtDestination(draft.dest, place) then
        status("Your location or destination changed. Close this draft and write a new request.")
        return
    end
    for _, channel in ipairs(publicChannels()) do
        if channel.id == draft.channel.id and channel.name == draft.channel.name then
            local city = requestCity(place)
            local text = city and ("/%d WTB port to %s from %s"):format(channel.id, draft.dest, city)
                or ("/%d LF mage pickup (Liminal Passage): %s, need a ride to %s."):format(
                    channel.id, description, draft.dest)
            local openChat = (ChatFrameUtil and ChatFrameUtil.OpenChat) or ChatFrame_OpenChat
            -- The explicit frame keeps a focused non-chat text box from intercepting the draft.
            local ok, box
            if DEFAULT_CHAT_FRAME and type(openChat) == "function" then
                ok, box = pcall(openChat, text, DEFAULT_CHAT_FRAME)
            end
            if ok and box then
                closeDraft(f)
                status("Edit your request in chat, then press Enter to send.")
            else
                status("Couldn’t open the chat box. Try Open in chat again.")
            end
            return
        end
    end
    status("That channel changed. Choose a public channel again.")
end

local function buildFinder()
    local f = window("WootyPortalsFinder", "Find a mage", 486, 210)
    f.location = label(f, 14, 43, 460, "GameFontHighlight")
    f.location:SetTextColor(unpack(ns.UI.COLOR.dim))
    f.destination = button(f, "", 12, 67, 220, function()
        if f.draft then return end
        local choices = cities()
        for i, key in ipairs(choices) do
            if key == destination then
                destination, preferredMode, page = choices[i % #choices + 1], nil, 1
                break
            end
        end
        refresh()
    end)
    f.scan = button(f, "Refresh offers", 238, 67, 122, function()
        D.Scan()
        if not active and not f.draft then message = nil end
        local attempt = { checking = true }
        scanFeedback = attempt
        C_Timer.After(0.4, function()
            if scanFeedback == attempt then
                attempt.checking = false
                refresh()
            end
        end)
        page = 1
        refresh()
    end)
    f.settings = button(f, "Settings", 366, 67, 108, function() C.Settings() end)
    f.meet = button(f, "Meet in town", 12, 99, 143, function()
        preferredMode, page = "local", 1
        refresh()
    end)
    f.pickup = button(f, "Pick me up", 162, 99, 143, function()
        preferredMode, page = "remote", 1
        refresh()
    end)
    f.hint = label(f, 14, 132, 458)
    f.hint:SetWordWrap(true)
    f.rows = {}
    for i = 1, PER_PAGE do
        local row = CreateFrame("Frame", nil, f, "BackdropTemplate")
        row:SetSize(462, 47)
        ns.UI.Skin(row, ns.UI.COLOR.panel)
        row.name = label(row, 6, 3, 345, "GameFontHighlight")
        row.name:SetTextColor(unpack(ns.UI.COLOR.accent))
        row.info = label(row, 6, 22, 345)
        row.info:SetWordWrap(true)
        row.call = button(row, "Call", -6, 0, 98, function(b)
            if b.moved then return end
            if b.shop then whisper(b) else call(b) end
        end, "RIGHT", true)
        row.call:SetScript("OnMouseDown", function(b)
            b.pressed = { key = not b.moved and b.key or nil, dest = destination, mode = b.mode, town = b.town, origin = b.origin, shop = b.shop }
        end)
        ns.UI.Tooltip(row.call, function(tip)
            tip:SetText(row.name:GetText())
            tip:AddLine(row.info:GetText(), 1, 1, 1, true)
            if row.call.shop then tip:AddLine("Opens a whisper you can edit. Nothing is sent until you press Enter.", 1, 1, 1, true) end
            if prefs().previous[row.call.key] then tip:AddLine("Previous ride") end
        end)
        for script, over in pairs({ OnEnter = true, OnLeave = false, OnHide = false }) do
            row.call:HookScript(script, function(b) b.over, b.moved = over, false end)
        end
        f.rows[i] = row
    end
    f.empty = label(f, 14, 103, 458, "GameFontHighlight")
    f.empty:SetWordWrap(true)
    f.write = button(f, "Write a request", 12, 128, 194, function() writeRequest(f) end, nil, true)
    f.form = CreateFrame("Frame", nil, f, "BackdropTemplate")
    ns.UI.Skin(f.form, ns.UI.COLOR.panel)
    f.form:SetPoint("TOPLEFT", 12, -103)
    local help = label(f.form, 10, 10, 440, "GameFontHighlight")
    f.form.help = help
    help:SetWordWrap(true)
    help:SetText("Choose a channel, then open your request in chat. Edit it there and press Enter to send.")
    f.channel = button(f.form, "", 0, 0, 440, function() chooseChannel(f) end)
    f.channel:ClearAllPoints()
    f.channel:SetPoint("TOPLEFT", help, "BOTTOMLEFT", 0, -8)
    f.openChat = button(f.form, "Open in chat", 0, 0, 172, function() openRequestInChat(f) end)
    f.openChat:ClearAllPoints()
    f.openChat:SetPoint("TOPLEFT", f.channel, "BOTTOMLEFT", 0, -6)
    local close = button(f.form, "Close draft", 0, 0, 140, function() closeDraft(f); status("") end)
    f.form.close = close
    close:ClearAllPoints()
    close:SetPoint("LEFT", f.openChat, "RIGHT", 6, 0)
    f:SetScript("OnHide", function()
        closeDraft(f)
        scanFeedback = nil
        D.CloseScan()
    end)
    f.prev = button(f, "<", 12, 10, 36, function() page = page - 1; refresh() end, "BOTTOMLEFT")
    f.page = ns.UI.Label(f, ns.UI.CustomerFont("GameFontHighlightSmall"))
    f.page:SetPoint("LEFT", f.prev, "RIGHT", 8, 0)
    f.next = ns.UI.CustomerButton(f, ">")
    f.next:SetPoint("LEFT", f.page, "RIGHT", 8, 0)
    f.next:SetScript("OnClick", function() page = page + 1; refresh() end)
    f.board = button(f, "Leaderboard", -12, 10, 112, function()
        f:Hide()
        ns.Board.Open()
    end, "BOTTOMRIGHT")
    f.status = label(f, 14, 76, 456, "GameFontHighlight", "BOTTOMLEFT")
    f.status:SetWordWrap(true)
    f.cancel = button(f, "Cancel call", 12, 43, 106, cancel, "BOTTOMLEFT")
    f.leave = button(f, "Leave group", 124, 43, 112, leave, "BOTTOMLEFT")
    return f
end

refresh = function()
    if not finder or not finder:IsShown() then return end
    local f, choices = finder, cities()
    local found
    for _, city in ipairs(choices) do if city == destination then found = true end end
    if not found and not f.draft then destination, preferredMode, page = choices[1], nil, 1 end
    f.destination:SetText("Where to?  " .. (destination or "—") .. "  >")
    f.destination:SetEnabled(not f.draft)
    local town, resting = ns.MageCalls.Location()
    local zone = zoneName() or "Zone unknown"
    f.location:SetText(zone .. (town ~= "" and town ~= zone and " · " .. town or "")
        .. (resting and " · Resting" or ""))
    local available, why = T.Available()
    local state, wait, gate = D.ScanStatus()
    f.scan:SetEnabled(wait == 0)
    local checking = scanFeedback and scanFeedback.checking or state == "searching"
    f.scan:SetText(checking and "Checking…" or wait > 0 and ("Refresh in %ds"):format(wait) or "Refresh offers")
    f.scanState, f.scanWait, f.scanGate, f.shopKeys = state, wait, gate, shopKeys()
    local height = math.max(24, f.location:GetStringHeight() + 8)
    local controlsTop = 43 + f.location:GetStringHeight() + 8
    local destWidth = controlWidth(220, f.destination:GetText())
    local scanWidth = math.max(controlWidth(122, "Refresh offers"), controlWidth(122, "Refresh in 10s"))
    local settingsWidth = controlWidth(108, "Settings")
    local width = destWidth + scanWidth + settingsWidth + 36
    f:SetWidth(width)
    placeAt(f.destination, 12, controlsTop)
    placeAt(f.scan, destWidth + 18, controlsTop)
    placeAt(f.settings, destWidth + scanWidth + 24, controlsTop)
    f.destination:SetSize(destWidth, height)
    f.scan:SetSize(scanWidth, height)
    f.settings:SetSize(settingsWidth, height)
    local modes = { ["local"] = {}, remote = {} }
    if available and state ~= "restricted" then
        for _, row in ipairs(D.Rows(destination)) do
            local mode = rideMode(row, town, resting)
            if mode then table.insert(modes[mode], row) end
        end
    end
    local mode = preferredMode
    if not mode or #modes[mode] == 0 then
        mode = #modes["local"] > 0 and "local" or "remote"
        preferredMode = nil
    end
    local rows = f.draft and {} or modes[mode]
    -- On call offers first, then the open shops here (2.12.0). Nobody appears twice.
    local shown, onCall, shops = {}, {}, 0
    for _, row in ipairs(rows) do shown[#shown + 1] = row end
    for _, list in pairs(modes) do for _, row in ipairs(list) do onCall[row.key] = true end end
    for _, shop in ipairs(f.draft and {} or ns.Cities.OpenShops()) do
        if not onCall[shop.key] then shown[#shown + 1], shops = { key = shop.key, name = shop.name, town = shop.place, shop = true }, shops + 1 end
    end
    f.meet:SetShown(not f.draft and #modes["local"] > 0)
    f.pickup:SetShown(not f.draft and #modes.remote > 0)
    f.meet:SetSelected(mode == "local")
    f.pickup:SetSelected(mode == "remote")
    f.form:SetShown(f.draft ~= nil)
    f.openChat:SetEnabled(f.draft and f.draft.channel ~= nil or false)
    local empty = #shown == 0 and not f.draft and not active
    local reason = scanHints[why] or scanHints[gate or state]
    if #shown > 0 and (state == "unavailable" or state == "throttled") then reason = nil end
    local venue
    if empty then
        local body = destination and ("No mage is on call for " .. destination .. " right now.") or "No matching offer yet."
        -- shops tell others where they are every few minutes, so an early empty list isn't "nobody"
        if not reason then body = body .. " No open shop is listed here either. After you log in, the list can take a few minutes to fill." end
        f.empty:SetText(checking and "Checking…" or body)
        if not reason and not checking and (not resting or not ns.MageCalls.IsRemoteTown(town)) then
            if ns.MageCalls.AtDestination("Dalaran", town) then venue = "Pickup in Dalaran is unavailable."
            else venue = "For pickup, rest at a recognized inn or capital." end
        end
    end
    f.empty:SetShown(empty)
    f.write:SetShown(empty and not active and destination ~= nil)
    f.hint:SetText(#rows > 0 and (mode == "remote" and ("Pickup at " .. town)
        or ("Meet in " .. town)) or shops > 0 and ("Open shops in " .. shown[1].town) or venue or "")
    local pages = math.max(1, math.ceil(#shown / PER_PAGE))
    page = math.max(1, math.min(pages, page))
    f.prev:SetSize(36, height)
    f.next:SetSize(36, height)
    f.page:SetText(("Page %d of %d"):format(page, pages))
    f.prev:SetShown(pages > 1)
    f.page:SetShown(pages > 1)
    f.next:SetShown(pages > 1)
    f.prev:SetEnabled(page > 1)
    f.next:SetEnabled(page < pages)
    local rowsEnd = controlsTop + height + 12
    local innerWidth = width - 24
    f.empty:SetWidth(innerWidth - 4)
    f.hint:SetWidth(innerWidth - 4)
    if #shown > 0 then
        local meetWidth = controlWidth(143, "Meet in town")
        f.meet:SetSize(meetWidth, height)
        f.pickup:SetSize(controlWidth(143, "Pick me up"), height)
        placeAt(f.meet, 12, rowsEnd)
        placeAt(f.pickup, f.meet:IsShown() and 18 + meetWidth or 12, rowsEnd)
        if #rows > 0 then rowsEnd = rowsEnd + height + 8 end
        placeAt(f.hint, 14, rowsEnd)
        rowsEnd = rowsEnd + f.hint:GetStringHeight() + 8
    end
    for i, frame in ipairs(f.rows) do
        local row = shown[(page - 1) * PER_PAGE + i]
        bind(frame.call, row and row.key, row and row.shop) -- before it hides, which counts as the mouse leaving
        frame:SetShown(row ~= nil)
        if row then
            placeAt(frame, 12, rowsEnd)
            frame:SetWidth(innerWidth)
            local callWidth = row.shop and controlWidth(98, "Whisper") or 98
            frame.call:SetSize(callWidth, height)
            frame.name:SetWidth(innerWidth - callWidth - 24)
            frame.info:SetWidth(innerWidth - callWidth - 24)
            frame.name:SetText((prefs().previous[row.key] and "✓ " or "") .. row.name)
            frame.info:SetText(row.shop and "Open shop in " .. row.town .. " · may not sell every portal"
                or "On call in " .. row.town .. " · " .. destination)
            frame.call:SetText(row.shop and "Whisper" or "Call")
            local nameHeight = frame.name:GetStringHeight()
            frame.info:ClearAllPoints()
            frame.info:SetPoint("TOPLEFT", 6, -nameHeight - 6)
            frame:SetHeight(math.max(47, nameHeight + frame.info:GetStringHeight() + 10))
            rowsEnd = rowsEnd + frame:GetHeight() + 2
            frame.call.mode, frame.call.town, frame.call.origin = not row.shop and mode or nil, row.town, town
            frame.call:SetEnabled(row.shop or not active and not IsInGroup())
        end
    end
    if empty then
        placeAt(f.empty, 14, rowsEnd)
        rowsEnd = rowsEnd + f.empty:GetStringHeight()
        if f.write:IsShown() then
            placeAt(f.write, 12, rowsEnd + 8)
            f.write:SetSize(controlWidth(194, "Write a request"), height)
            rowsEnd = rowsEnd + 8 + height
        end
        if venue then
            placeAt(f.hint, 14, rowsEnd + 8)
            rowsEnd = rowsEnd + 8 + f.hint:GetStringHeight()
        end
    elseif f.draft then
        placeAt(f.form, 12, rowsEnd)
        f.form.help:SetWidth(innerWidth - 20)
        f.channel:SetSize(innerWidth - 20, height)
        f.openChat:SetSize(controlWidth(172, "Open in chat"), height)
        f.form.close:SetSize(controlWidth(140, "Close draft"), height)
        f.form:SetSize(innerWidth, 20 + f.form.help:GetStringHeight() + 14 + height * 2)
        rowsEnd = rowsEnd + f.form:GetHeight()
    end
    local grouped = IsInGroup()
    local statusText = message or (not checking and reason) or (grouped and (#rows > 0 or shops == 0) and "Leave your current group before calling a mage." or "")
    f.status:SetWidth(innerWidth - 4)
    f.status:SetText(statusText)
    f.status:SetShown(statusText ~= "")
    if active then f.status:SetTextColor(unpack(ns.UI.COLOR.accent))
    else f.status:SetTextColor(unpack(ns.UI.COLOR.dim)) end
    local actionsBottom = 10 + height + 8
    local statusBottom = (active or grouped) and actionsBottom + height + 8 or actionsBottom
    f.cancel:SetSize(controlWidth(106, "Cancel call"), height)
    f.leave:SetSize(controlWidth(112, "Leave group"), height)
    f.cancel:ClearAllPoints()
    f.cancel:SetPoint("BOTTOMLEFT", 12, actionsBottom)
    f.leave:ClearAllPoints()
    f.leave:SetPoint("BOTTOMLEFT", active and 18 + f.cancel:GetWidth() or 12, actionsBottom)
    f.status:ClearAllPoints()
    f.status:SetPoint("BOTTOMLEFT", 14, statusBottom)
    local statusHeight = statusText ~= "" and f.status:GetStringHeight() + 8 or 0
    f:SetHeight(rowsEnd + 10 + statusHeight + statusBottom)
    f.board:SetSize(controlWidth(112, "Leaderboard"), height)
    f.cancel:SetShown(active ~= nil)
    f.leave:SetShown(grouped)
end

D.OnChanged(refresh)
if ns.UI and ns.UI.OnFontsChanged then ns.UI.OnFontsChanged(refresh) end

function C.InUse()
    return (finder and finder:IsShown()) or (settings and settings:IsShown())
end

function C.Open()
    if not ns.customerMode then return end
    ns.Net.OnClick() -- opening the finder is a click: finish a WootyNet join a timer couldn't do
    if settings then settings:Hide() end
    if not finder then finder = buildFinder() end
    finder:Show()
    refresh()
end

local function buildSettings()
    local f = window("WootyPortalsCustomerSettings", "Finder settings", 384, 278)
    local entries, index = {}, 1
    local function draw()
        entries = ns.Shop.BlockedList()
        index = math.max(1, math.min(index, #entries))
        f.channel:SetText("Community channel: " .. (ns.Channel.On() and "on" or "off"))
        f.channel:SetSelected(ns.Channel.On())
        f.sound:SetText("Ride sounds: " .. (prefs().sound and "on" or "off"))
        f.sound:SetSelected(prefs().sound)
        f.minimap:SetText("Minimap button: " .. (prefs().minimapButton and "shown" or "hidden"))
        f.minimap:SetSelected(prefs().minimapButton)
        f.entry:SetText(entries[index] and (index .. "/" .. #entries .. "  " .. entries[index].name) or "Nobody blocked")
        f.remove:SetEnabled(entries[index] ~= nil)
    end
    f.channel = button(f, "", 12, 44, 188, function() ns.Channel.Set(not ns.Channel.On()); draw() end)
    f.sound = button(f, "", 206, 44, 165, function() prefs().sound = not prefs().sound; draw() end)
    f.minimap = button(f, "", 12, 75, 188, function() ns.UI.ToggleMinimapButton(); draw() end)
    local blocked = label(f, 14, 117, 350, "GameFontNormal")
    blocked:SetText("Blocked players")
    blocked:SetTextColor(unpack(ns.UI.COLOR.accent))
    f.box = CreateFrame("EditBox", nil, f, "BackdropTemplate")
    f.box:SetPoint("TOPLEFT", 18, -140)
    f.box:SetSize(237, 23)
    ns.UI.StyleEditBox(f.box)
    f.box:SetTextInsets(7, 7, 0, 0)
    f.box:SetMaxLetters(128)
    local function block()
        local name = (f.box:GetText() or ""):match("^%s*(.-)%s*$")
        if T.Identity(name) then
            ns.Shop.Block(name)
            f.box:SetText("")
            f.box:ClearFocus()
            observe()
            draw()
        else ns.Print("Enter a player name to block.") end
    end
    f.box:SetScript("OnEnterPressed", block)
    local add = button(f, "Block name", 260, 139, 111, block)
    local prev = button(f, "<", 12, 175, 30, function() index = index - 1; draw() end)
    f.entry = label(f, 48, 181, 167)
    local nextEntry = button(f, ">", 221, 175, 30, function() index = index + 1; draw() end)
    f.remove = button(f, "Unblock", 260, 175, 111, function()
        if entries[index] then ns.Shop.Unblock(entries[index].name); draw() end
    end)
    local find = button(f, "Find a mage", 12, 236, 120, function() C.Open() end)
    local tour = button(f, "Take the tour", 138, 236, 120, function() ns.Options.StartTour(true) end)
    local function layout()
        local height = math.max(24, blocked:GetStringHeight() + 8)
        local left = math.max(controlWidth(188, "Community channel: off"), controlWidth(188, "Minimap button: hidden"))
        local right = controlWidth(165, "Ride sounds: off")
        local inner = left + 6 + right
        f.channel:SetSize(left, height)
        f.sound:SetSize(right, height)
        placeAt(f.sound, 18 + left, 44)
        f.minimap:SetSize(left, height)
        placeAt(f.minimap, 12, 50 + height)
        local headingTop = 66 + 2 * height
        placeAt(blocked, 14, headingTop)
        local fieldTop = headingTop + blocked:GetStringHeight() + 8
        local fieldWidth = inner - controlWidth(111, "Block name") - 6
        placeAt(f.box, 12, fieldTop)
        f.box:SetSize(fieldWidth, height)
        placeAt(add, 18 + fieldWidth, fieldTop)
        add:SetSize(inner - fieldWidth - 6, height)
        local listTop = fieldTop + height + 8
        placeAt(prev, 12, listTop)
        placeAt(f.entry, 48, listTop + 4)
        f.entry:SetWidth(fieldWidth - 72)
        placeAt(nextEntry, fieldWidth - 18, listTop)
        placeAt(f.remove, 18 + fieldWidth, listTop)
        f.remove:SetSize(add:GetWidth(), height)
        prev:SetHeight(height)
        nextEntry:SetHeight(height)
        local footerTop = listTop + height + 16
        placeAt(find, 12, footerTop)
        find:SetSize(controlWidth(120, "Find a mage"), height)
        placeAt(tour, 18 + find:GetWidth(), footerTop)
        tour:SetSize(controlWidth(120, "Take the tour"), height)
        f:SetSize(inner + 24, footerTop + height + 12)
    end
    layout()
    ns.UI.OnFontsChanged(layout)
    f.draw = draw
    return f
end

function C.Settings()
    if not ns.customerMode then return end
    if finder then finder:Hide() end
    if not settings then settings = buildSettings() end
    settings:Show()
    settings.draw()
end

local mageCommands = {open=true, on=true, close=true, off=true, oncall=true, bar=true,
    reset=true, stats=true, cities=true, tip=true, count=true, runes=true, spot=true}
function C.Slash(command)
    if command == "" or command == "find" or command == "show" then C.Open()
    elseif command == "options" or command == "config" or command == "settings" then C.Settings()
    elseif command == "tour" then ns.Options.StartTour(true)
    elseif command == "cancel" then cancel()
    elseif command == "leave" then leave()
    elseif command == "test" then ns.Print("/wooty test is for mages. It shows whether your shop would invite someone who wrote that line.")
    elseif mageCommands[command] then ns.Print("/wooty " .. command .. " is for mages.")
    elseif command == "hide" then
        if finder then finder:Hide() end
        if settings then settings:Hide() end
    else ns.Print("Use /wooty to find a mage, /wooty settings for finder options, or /wooty board for the leaderboard.") end
end
