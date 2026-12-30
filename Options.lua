-- Options.lua: the settings window. A flat dark panel with a sidebar, drawn
-- with its own small widget set so it matches the shop bar.
local ADDON, ns = ...
local Options = {}
ns.Options = Options

local UI = ns.UI
local C, skin, tooltip = UI.COLOR, UI.Skin, UI.Tooltip
local measure = UI.Measure

local WIDTH, HEIGHT = 680, 560
local SIDEBAR, TITLE, PAD = 156, 34, 18
local PAGE_WIDTH = WIDTH - SIDEBAR - PAD * 2 - 8
local FIELD = C.field
local HOVER = UI.HOVER -- shared with the bar and dialogs (2.3.0)

local window, scrollFrame
local pages, navButtons = {}, {}
local currentTab = "targeting"
local runesBox -- "My portals don't use runes" on the General page (Options.RefreshRunes)

---------------------------------------------------------------------------
-- Layout: widgets are placed left to right and wrap like words in a line.
---------------------------------------------------------------------------
local function newPage(parent)
    local frame = CreateFrame("Frame", nil, parent or scrollFrame)
    frame:SetSize(PAGE_WIDTH, 10)
    return { frame = frame, width = PAGE_WIDTH, x = 0, y = 0, rowHeight = 0, refreshers = {}, layout = {} }
end

local function advance(page, gap)
    if page.x > 0 then
        page.y = page.y + page.rowHeight + (gap or 8)
        page.x, page.rowHeight = 0, 0
    end
end

local function newLine(page, gap)
    page.layout[#page.layout + 1] = { gap = gap or 8 }
    advance(page, gap)
end

local function columnWidth(page, fraction)
    return math.floor(page.width * (fraction or 1)) - 8
end

local function position(page, item)
    local frame, fraction = item.frame, item.fraction
    local span = math.floor(page.width * fraction)
    if frame.minWidth and frame.minWidth() > span - 8 then span = page.width end
    if page.x + span > page.width + 1 then advance(page) end
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", page.frame, "TOPLEFT", page.x, -page.y)
    frame.layoutTop = page.y
    frame:SetWidth(span - 8)
    local height = frame.measure and frame.measure(span - 8) or item.height
    frame:SetHeight(height)
    page.x = page.x + span
    page.rowHeight = math.max(page.rowHeight, height)
end

local function place(page, frame, fraction, height)
    local item = { frame = frame, fraction = fraction or 1, height = height }
    page.layout[#page.layout + 1] = item
    position(page, item)
end

local function reflow(page)
    page.x, page.y, page.rowHeight = 0, 0, 0
    for _, item in ipairs(page.layout) do
        if item.frame then position(page, item)
        elseif item.space then page.y = page.y + item.space
        else advance(page, item.gap) end
    end
    advance(page)
    page.frame:SetHeight(page.y + (page.extra or 24))
end

local function finish(page, extra)
    page.extra = extra
    newLine(page)
    reflow(page)
end

local function onRefresh(page, fn)
    page.refreshers[#page.refreshers + 1] = fn
    fn()
end

local function text(parent, font, r, g, b)
    local fontString = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
    fontString:SetJustifyH("LEFT")
    fontString:SetJustifyV("TOP")
    fontString:SetNonSpaceWrap(true)
    if r then
        fontString:SetTextColor(r, g, b)
    end
    return fontString
end

---------------------------------------------------------------------------
-- Widgets
---------------------------------------------------------------------------
local function heading(page, title)
    newLine(page)
    if page.y > 0 then
        page.layout[#page.layout + 1] = { space = 14 }
        page.y = page.y + 14 -- breathing room above every section but the first
    end
    local frame = CreateFrame("Frame", nil, page.frame)
    local label = text(frame, page.headingFont or "GameFontNormal", C.accent[1], C.accent[2], C.accent[3])
    label:SetPoint("BOTTOMLEFT", 0, 7)
    label:SetText(title)
    local line = frame:CreateTexture(nil, "ARTWORK")
    line:SetPoint("BOTTOMLEFT", 0, 0)
    line:SetPoint("BOTTOMRIGHT", 0, 0)
    line:SetHeight(1)
    line:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 0.3)
    label:SetWordWrap(true)
    frame.measure = function(width)
        label:SetWidth(width)
        return math.max(24, label:GetStringHeight() + 7)
    end
    place(page, frame, 1, 24)
    newLine(page, 10)
end

local function note(page, body, dim)
    newLine(page, 6)
    local frame = CreateFrame("Frame", nil, page.frame)
    local label = text(frame, page.smallFont or "GameFontHighlightSmall")
    if dim then
        label:SetTextColor(C.dim[1], C.dim[2], C.dim[3])
    end
    label:SetPoint("TOPLEFT")
    label:SetWidth(page.width - 8)
    label:SetWordWrap(true)
    label:SetSpacing(2)
    label:SetText(body)
    frame.measure = function(width)
        label:SetWidth(width)
        return math.max(12, label:GetStringHeight())
    end
    place(page, frame, 1, 12)
    newLine(page, 8)
    return label, frame
end

-- A checkbox bound to tbl[key]. fraction is the share of the row it takes.
local function check(page, title, tbl, key, fraction, hint, onChange)
    local width = columnWidth(page, fraction)
    local frame = CreateFrame("Button", nil, page.frame)

    local box = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    box:SetSize(14, 14)
    box:SetPoint("TOPLEFT", 0, -3)
    skin(box, FIELD)
    local fill = box:CreateTexture(nil, "ARTWORK")
    fill:SetPoint("TOPLEFT", 3, -3)
    fill:SetPoint("BOTTOMRIGHT", -3, 3)
    fill:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)

    local icon = frame:CreateTexture(nil, "ARTWORK")
    icon:SetSize(16, 16)
    icon:SetPoint("TOPLEFT", 22, -2)
    icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    icon:Hide()

    local label = text(frame, page.labelFont or "GameFontHighlight")
    label:SetPoint("TOPLEFT", 22, -3)
    label:SetWidth(width - 24)
    label:SetWordWrap(true)
    label:SetText(title)

    local height = 20
    local hintText
    if hint then
        hintText = text(frame, page.smallFont or "GameFontHighlightSmall", C.dim[1], C.dim[2], C.dim[3])
        hintText:SetPoint("TOPLEFT", 22, -21)
        hintText:SetWidth(width - 24)
        hintText:SetWordWrap(true)
        hintText:SetSpacing(2)
        hintText:SetText(hint)
        height = 24 + hintText:GetStringHeight()
    end

    local disabled = false
    local function update()
        fill:SetShown(tbl[key] and true or false)
        local shade = disabled and 0.45 or 1
        label:SetTextColor(shade, shade, shade)
    end
    frame:SetScript("OnClick", function()
        if disabled then
            return
        end
        tbl[key] = not tbl[key]
        update()
        if onChange then
            onChange(tbl[key])
        end
    end)
    frame:SetScript("OnEnter", function()
        if not disabled then
            box:SetBackdropBorderColor(C.accent[1], C.accent[2], C.accent[3], 1)
        end
    end)
    frame:SetScript("OnLeave", function()
        box:SetBackdropBorderColor(0, 0, 0, 1)
    end)

    function frame.SetDisabled(_, value)
        disabled = value and true or false
        update()
    end
    local hasIcon = false
    function frame.SetIcon(_, texture)
        hasIcon = true
        icon:SetTexture(texture)
        icon:Show()
        label:SetPoint("TOPLEFT", 44, -3)
        label:SetWidth(width - 46)
    end

    frame.measure = function(width)
        local inset = hasIcon and 44 or 22
        label:SetWidth(width - inset - 2)
        local h = math.max(20, label:GetStringHeight() + 6)
        if hintText then
            hintText:ClearAllPoints()
            hintText:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -5)
            hintText:SetWidth(width - inset - 2)
            h = h + 5 + hintText:GetStringHeight()
        end
        return h
    end
    place(page, frame, fraction, height)
    onRefresh(page, update)
    frame.Refresh = update
    return frame
end

local function slider(page, title, tbl, key, low, high, step, fraction, onChange)
    local frame = CreateFrame("Frame", nil, page.frame)
    local label = text(frame, "GameFontHighlightSmall", C.dim[1], C.dim[2], C.dim[3])
    label:SetPoint("TOPLEFT", 0, 0)
    label:SetText(title)
    local value = text(frame, "GameFontHighlightSmall", C.gold[1], C.gold[2], C.gold[3])
    value:SetPoint("TOPRIGHT", -2, 0)

    local bar = CreateFrame("Slider", nil, frame, "BackdropTemplate")
    bar:SetOrientation("HORIZONTAL")
    bar:SetPoint("BOTTOMLEFT", 0, 4)
    bar:SetPoint("BOTTOMRIGHT", -2, 4)
    bar:SetHeight(10)
    skin(bar, FIELD)
    local thumb = bar:CreateTexture(nil, "OVERLAY")
    thumb:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)
    thumb:SetSize(10, 14)
    bar:SetThumbTexture(thumb)
    bar:SetMinMaxValues(low, high)
    bar:SetValueStep(step)
    if bar.SetObeyStepOnDrag then
        bar:SetObeyStepOnDrag(true)
    end

    local pattern = step < 1 and "%.2f" or "%d"
    local loading = false
    bar:SetScript("OnValueChanged", function(_, raw)
        local snapped = math.floor(raw / step + 0.5) * step
        value:SetText(string.format(pattern, snapped))
        if loading or tbl[key] == snapped then
            return
        end
        tbl[key] = snapped
        if onChange then
            onChange(snapped)
        end
    end)

    label:SetWordWrap(true)
    frame.minWidth = function() return measure("GameFontHighlightSmall", title) + measure("GameFontHighlightSmall", string.format(pattern, high)) + 14 end
    frame.measure = function(width)
        local valueWidth, valueHeight = measure("GameFontHighlightSmall", string.format(pattern, high))
        label:SetWidth(math.max(20, width - valueWidth - 12))
        return math.max(36, math.max(label:GetStringHeight(), valueHeight) + 22)
    end
    place(page, frame, fraction or 0.5, 36)
    onRefresh(page, function()
        loading = true
        bar:SetValue(tbl[key] or low)
        value:SetText(string.format(pattern, tbl[key] or low))
        loading = false
    end)
    return frame
end

-- A one-line text field. read() supplies the text to show; write(text, box)
-- runs as the user types (live) or when they press Enter.
local function field(page, title, fraction, read, write, live)
    local frame = CreateFrame("Frame", nil, page.frame)
    local label = text(frame, "GameFontHighlightSmall", C.dim[1], C.dim[2], C.dim[3])
    label:SetPoint("TOPLEFT", 0, 0)
    label:SetText(title)

    local box = CreateFrame("EditBox", nil, frame, "BackdropTemplate")
    box:SetPoint("BOTTOMLEFT", 0, 0)
    box:SetPoint("BOTTOMRIGHT", -2, 0)
    box:SetHeight(24)
    box:SetTextInsets(7, 7, 0, 0)
    UI.StyleEditBox(box)
    box:SetScript("OnTextChanged", function(self, userInput)
        if live and userInput then
            write(self:GetText(), self)
        end
    end)
    box:SetScript("OnEnterPressed", function(self)
        if not live then
            write(self:GetText(), self)
        end
        self:ClearFocus()
    end)

    label:SetWordWrap(true)
    frame.measure = function(width)
        label:SetWidth(width)
        local _, inputHeight = measure("ChatFontNormal")
        box:SetHeight(math.max(24, inputHeight + 10))
        return label:GetStringHeight() + 6 + math.max(24, inputHeight + 10)
    end
    place(page, frame, fraction, 42)
    onRefresh(page, function()
        box:SetText(read() or "")
        box:SetCursorPosition(0)
    end)
    return box
end

-- A taller field for chat messages (255 characters, no line breaks).
local function messageField(page, key)
    newLine(page, 4)
    local frame = CreateFrame("Frame", nil, page.frame, "BackdropTemplate")
    skin(frame, FIELD)
    frame:EnableMouse(true)

    local box = CreateFrame("EditBox", nil, frame)
    box:SetPoint("TOPLEFT", 7, -6)
    box:SetPoint("BOTTOMRIGHT", -7, 6)
    box:SetMultiLine(true)
    box:SetMaxLetters(255)
    box:SetAutoFocus(false)
    box:SetFontObject(ChatFontNormal)
    box:SetScript("OnEscapePressed", box.ClearFocus)
    box:SetScript("OnEnterPressed", box.ClearFocus)
    box:SetScript("OnEditFocusGained", function()
        frame:SetBackdropBorderColor(C.accent[1], C.accent[2], C.accent[3], 1)
    end)
    box:SetScript("OnEditFocusLost", function()
        frame:SetBackdropBorderColor(0, 0, 0, 1)
    end)
    box:SetScript("OnTextChanged", function(self, userInput)
        if userInput then
            ns.db.messages[key] = (self:GetText():gsub("[\r\n]+", " "))
            reflow(page)
        end
    end)
    frame:SetScript("OnMouseDown", function()
        box:SetFocus()
    end)

    frame.measure = function(width)
        local _, h = measure("ChatFontNormal", box:GetText() or ns.db.messages[key] or "", width - 14)
        return math.max(46, h + 16)
    end
    place(page, frame, 1, 46)
    newLine(page, 12)
    onRefresh(page, function()
        box:SetText(ns.db.messages[key] or "")
    end)
end

local function button(page, title, width, onClick)
    local frame = CreateFrame("Button", nil, page.frame, "BackdropTemplate")
    skin(frame, C.panel)
    local label = text(frame, "GameFontHighlightSmall")
    label:SetPoint("CENTER")
    label:SetText(title)
    frame:SetScript("OnEnter", function(self)
        self:SetBackdropColor(unpack(HOVER))
    end)
    frame:SetScript("OnLeave", function(self)
        self:SetBackdropColor(unpack(C.panel))
    end)
    frame:SetScript("OnClick", onClick)
    label:SetWordWrap(true)
    frame.minWidth = function() return measure("GameFontHighlightSmall", title) + 16 end
    frame.measure = function(available)
        label:SetWidth(available - 12)
        return math.max(24, label:GetStringHeight() + 10)
    end
    place(page, frame, (width + 8) / page.width, 24)
    return frame
end

-- A row of buttons where exactly one is selected.
local function choice(page, title, options, tbl, key, fraction, itemWidth, onChange)
    local font = page.smallFont or "GameFontHighlightSmall"
    itemWidth = itemWidth or 64
    local frame = CreateFrame("Frame", nil, page.frame)
    local label = text(frame, font, C.dim[1], C.dim[2], C.dim[3])
    label:SetPoint("TOPLEFT", 0, 0)
    label:SetText(title)

    local buttons = {}
    local function update()
        for _, option in ipairs(buttons) do
            local selected = tbl[key] == option.value
            option:SetBackdropColor(unpack(selected and { C.accent[1] * 0.45, C.accent[2] * 0.45, C.accent[3] * 0.45, 1 }
                                               or C.panel))
            option.label:SetTextColor(selected and 1 or 0.7, selected and 1 or 0.7, selected and 1 or 0.7)
        end
    end
    for index, option in ipairs(options) do
        local item = CreateFrame("Button", nil, frame, "BackdropTemplate")
        item:SetSize(itemWidth, 24)
        item:SetPoint("BOTTOMLEFT", (index - 1) * (itemWidth - 1), 0)
        skin(item, C.panel)
        item.value = option[1]
        item.label = text(item, font)
        item.label:SetPoint("CENTER")
        item.label:SetText(option[2])
        item:SetScript("OnClick", function()
            tbl[key] = option[1]
            update()
            if onChange then
                onChange(option[1])
            end
        end)
        buttons[index] = item
    end

    label:SetWordWrap(true)
    frame.measure = function(width)
        label:SetWidth(width)
        local x, y, rowHeight = 0, label:GetStringHeight() + 6, 0
        for _, item in ipairs(buttons) do
            local natural = measure(font, item.label:GetText()) + 16
            local w = math.min(width, math.max(itemWidth, natural))
            item.label:SetWidth(w - 12)
            item.label:SetWordWrap(true)
            local h = math.max(24, item.label:GetStringHeight() + 10)
            if x > 0 and x + w > width then y, x, rowHeight = y + rowHeight + 4, 0, 0 end
            item:ClearAllPoints()
            item:SetPoint("TOPLEFT", x, -y)
            item:SetSize(w, h)
            x, rowHeight = x + w + 4, math.max(rowHeight, h)
        end
        return y + rowHeight
    end
    place(page, frame, fraction, 42)
    onRefresh(page, update)
end

---------------------------------------------------------------------------
-- Targeting
---------------------------------------------------------------------------
local CHANNELS = {
    { "WHISPER", "Whispers" }, { "SAY", "/say" }, { "YELL", "/yell" }, { "GENERAL", "General (/1)" },
    { "TRADE", "Trade (/2)" }, { "LFG", "LookingForGroup" }, { "DEFENSE", "LocalDefense" },
    { "WOOTY", "WootyPortals channel" }, { "OTHER", "Other channels" },
}

local function buildTargeting(page)
    local db = ns.db

    heading(page, "Where to listen")
    for _, channel in ipairs(CHANNELS) do
        check(page, channel[2], db.channels, channel[1], 0.33)
    end

    check(page, "Invite people who answer my ad with just \"pst\"", db, "pstInvite", 1,
        "Someone who whispers only \"pst\", \"interested\" or \"me pls\" within 5 minutes of your advert, portal yell or food and water yell is invited as if they'd whispered \"inv\". They get one invite, with no repeats if they're in another group. When there's no room, others are waiting, you're out of runes or they asked for a portal, food or water in the last 3 minutes, they get a row instead. \"Yes\" could be about something else, so it only gets a row. With those rows turned off below, nobody gets one: they're invited, or nothing happens. Only adverts and yells sent by Wooty count. Needs Whispers ticked above.")
    check(page, "Accept requests to join my group", db, "joinRequests", 1,
        "While your shop is open, someone who asks to join your group is accepted if there's room and nobody is waiting. Never someone you've blocked or a class you skip, or someone who has ordered food or water or asked for a portal in the last 3 minutes. When a group member suggests someone, or Wooty won't accept, the game's window stays up for you to answer.")
    check(page, "Invite people who invite me while I'm in a group", db, "inviteBack", 1,
        "While your shop is open and you're in a group, someone who tries to invite you gets one invite back. Never someone you've blocked, or a class you skip if Wooty has already seen theirs. Nothing happens when there's no room, others are waiting, you're out of runes, you aren't the leader, Wooty sent them an invite in the last minute, or you need a destination and they haven't named one.")
    check(page, "Show a row when someone answers my advert with just \"pst\"", db, "pstRows", 1,
        "Someone who whispers a short reply within 5 minutes of your advert or yell and isn't invited, such as \"yes\", gets a row with an Invite button. The row goes after 3 minutes. Needs Whispers ticked above.",
        function() ns.Pst.Tick() end)

    heading(page, "Portals I sell")
    local cities = ns.myPortals or {}
    for _, city in ipairs(cities) do
        local proxy = {}
        local box = check(page, city.key, proxy, "on", 0.33, nil, function(value)
            db.destinations[city.key] = value
            ns.UI.Refresh()
        end)
        onRefresh(page, function()
            proxy.on = city.known and db.destinations[city.key] ~= false
            box:SetDisabled(not city.known)
        end)
    end
    if #cities == 0 then
        note(page, "|cffff8040No portal spells found. Log in on your mage, or /reload after training.|r")
    else
        note(page, "Greyed-out cities are portals this character hasn't learned.", true)
    end

    heading(page, "Who to skip")
    check(page, "Skip people who say they're somewhere else", db, "skipOtherOrigin", 1,
        "\"LF portal from Thunder Bluff to Undercity\" is ignored unless you are standing in Thunder Bluff.")
    check(page, "Skip requests for a portal to the city I'm standing in", db, "skipMyCityDestination", 1,
        "Someone asking for a portal to your city is, by definition, not in it.")
    check(page, "Trade, LFG, World and WootyPortals: skip requests that don't say where they are", db, "skipUnknownOrigin", 1,
        "Those channels are shared between cities. Leave off to invite anyway and let them come to you.")
    check(page, "Instead of skipping them, hold them on the bar as \"where?\" with a /who button", db, "whereRows", 1,
        "Needs the box above. Nothing is sent to them. Click /who: in your town they're invited as usual, somewhere else the row goes. Rows go after 90 seconds. Idea from Khromium.")
    check(page, "Only invite when they name a destination", db, "requireDestination", 1)
    check(page, "Skip other mages advertising portals", db, "skipSellers", 1)

    heading(page, "Classes to never invite")
    for _, class in ipairs({ "Mage", "Warrior", "Rogue", "Hunter", "Priest", "Warlock", "Druid", "Shaman", "Paladin" }) do
        check(page, class, db.skipClasses, class:upper(), 0.33)
    end
    note(page, "Only stops automatic invites. Anyone you invite by hand is still treated as a customer. A mage known to be under level 40 (in your group, targeted or seen in /who) can't make portals, so is still invited.", true)

    heading(page, "How picky to be")
    check(page, "Public chat needs a portal word plus a buy word or a destination, or \"wtb TB to UC\"", db, "strictPublic", 1,
        "On: \"LF portal\", \"wtb port UC\" and \"any mage port to TB?\" match. Off: any line containing \"portal\" matches. Either way, \"wtb TB to UC\" matches when the city they're in is yours.")
    check(page, "Whispers and /say: a city name on its own is enough", db, "destinationOnly", 1,
        "Someone whispering just \"UC\" or \"inv\" gets an invite.")
    newLine(page, 12)
    slider(page, "Customers at once in a party", db, "maxTickets", 1, 4, 1, 0.5)
    slider(page, "Customers at once in a raid", db, "raidMax", 5, 39, 1, 0.5)
    check(page, "Turn my party into a raid when it's full and people are waiting", db, "raidWhenFull", 1,
        "|cffff8040In a raid, customers can't complete most quests, and your messages go to raid chat instead of party chat.|r The raid number above is used in any raid you lead. Tick this and it's used in your party too, instead of the party number. You need to lead the party. Off by default.")
    newLine(page, 12)
    slider(page, "Seconds before re-inviting the same player", db, "inviteCooldown", 0, 600, 10, 0.5)
    slider(page, "Seconds to wait after a no or no-show", db, "declineCooldown", 0, 1800, 30, 0.5)
    note(page, "After someone declines or never answers an invite, or joins from another city and leaves, they aren't invited again for this long. Someone still in another city doesn't count toward Customers at once, and nobody is removed from your party for it.", true)
    slider(page, "Invites to someone already in a group", db, "busyInvites", 1, 5, 1, 0.5)
    note(page, "Counts the first invite, so 1 never invites them again. The next one goes 5 seconds after the game says they're in a group, then every 10 seconds, or at once when they ask again, whisper you or invite you. If they're still in a group after the last one, Wooty stops, but invites them again if they ask again.", true)
    check(page, "Also tell buyers from Trade, General and LFG that they're in a group", db, "busyPublic", 1,
        "Someone who whispered you is always told once to leave their group (Settings > Messages), except someone who whispered just \"pst\" or the like: they get one invite and no message. With this on, so is someone who asked in public chat, so they know why your invite bounced. Off by default (on before 2.2.4).")

    heading(page, "Your keywords")
    note(page, "Words Wooty should also understand, comma separated, on top of the ones it knows. Single words or phrases, two letters or more. Check a line with |cff69ccf0/wooty test <message>|r.", true)
    local function keywords(title, key)
        field(page, title, 1, function()
            return db[key]
        end, function(value)
            db[key] = value
            ns.Match.SetCustom(db)
        end, true)
        newLine(page, 4)
    end
    keywords("Extra portal words (like port, tele)", "extraService")
    keywords("Extra buy words (like wtb, lf, want to buy)", "extraIntent")
    for _, city in ipairs(ns.myPortals or {}) do
        if city.known then
            field(page, "Other names for " .. city.key, 0.5, function()
                return db.cityWords[city.key]
            end, function(value)
                db.cityWords[city.key] = value
                ns.Match.SetCustom(db)
            end, true)
        end
    end
    newLine(page, 4)
    note(page, "A city name that's also an everyday asking word (to, me, pls) is ignored.", true)
    keywords("Always invite lines containing (use with care)", "alwaysPhrases")
    note(page, "A line with one of these counts as a portal request even when Wooty wouldn't read it as one. Other mages' adverts, your block list, ignored words and the city checks still apply. Empty: off.", true)

    heading(page, "Block lists")
    field(page, "Ignore messages containing (comma separated)", 1, function()
        return db.blockedWords
    end, function(value)
        db.blockedWords = value
    end, true)
    note(page, "Whole words or phrases, so tb doesn't block wtb. Put * around one to match it anywhere, even inside a word: *tb*. Words saved before 1.2.0 were given * so they work as before.", true)
    newLine(page)
    -- blocked players: the list is laid out once, so a change rebuilds the page (page.stale)
    local function listText()
        local lines = {}
        for _, entry in ipairs(ns.Shop.BlockedList()) do
            lines[#lines + 1] = ns.Shop.BlockedLine(entry)
        end
        return table.concat(lines, "\n")
    end
    local shown = listText()
    page.stale = function()
        return listText() ~= shown
    end
    field(page, "Block a player (press Enter; a reason can follow a comma)", 0.5, function()
        return ""
    end, function(value)
        local name, reason = value:match("^([^,]*),?(.*)$")
        if ns.Shop.Block(name, reason) then
            Options.Select("targeting", true)
        end
    end)
    field(page, "Unblock a player (press Enter)", 0.5, function()
        return ""
    end, function(value)
        if ns.BlockKey(value) ~= "" and ns.Shop.Unblock(value) then
            Options.Select("targeting", true)
        end
    end)
    if shown == "" then
        note(page, "Nobody blocked. Shift-click the x on a customer's row to block them, or type /wooty block <name>.", true)
    else
        note(page, "Blocked players: name, date, reason", true)
        note(page, shown)
    end

    heading(page, "Test a message")
    local result
    field(page, "Type a chat line and press Enter to see what would happen", 1, function()
        return ""
    end, function(message)
        local lines = {}
        for _, src in ipairs({ "TRADE", "GENERAL", "WHISPER" }) do
            local parsed = ns.Match.Parse(message)
            local invite, _, reason, isRequest = ns.Match.Decide(parsed, src, {
                db = db, myCity = ns.MyCity(), myTown = ns.MageCalls and ns.MageCalls.PickupTown(true), destEnabled = ns.DestEnabled, sender = "Test", message = message,
            })
            local place = not isRequest and ns.Shop.OrderPlace(parsed, message, src == "WHISPER") -- a water buyer's city is where they are
            lines[#lines + 1] = string.format("%s: %s|r   |cff9d9d9ddestination: %s, they are in: %s|r", src,
                invite and "|cff40ff40invite" or ("|cffff8040skip, " .. reason), not place and parsed.dest or "not given",
                place or parsed.origin or "not said")
        end
        result:SetText(table.concat(lines, "\n"))
        reflow(page)
    end)
    result = note(page, " ")
    finish(page, 70)
end

---------------------------------------------------------------------------
-- Messages
---------------------------------------------------------------------------
-- How a message reaches a customer who's in your party (db.via).
local VIA = { { "party", "Party" }, { "whisper", "Whisper" } }
local MESSAGES = {
    { "invite", "When they join and I know where they're going" },
    { "portalUp", "When my portal opens and customers are waiting in the party" },
    { "inviteOpen", "When they join and their portal is already open" },
    { "inviteClosing", "When they join and their portal has 30 seconds or less left" },
    { "lastCall", "Last call: 30 seconds left and someone still hasn't gone through" },
    { "inviteNoDest", "When they join and haven't said where" },
    { "wrongCity", "When they join from a different city than me" },
    { "busy", "When a buyer is already in a group and will be invited again" },
    { "queued", "When a whisperer goes on the waiting list because my party is full" },
    { "stock", "Food and water offer (only when something is ticked)" },
    { "order", "When someone whispers a food or water order (only when I have some)" },
    { "promo", "My website plug, once per customer after they join" },
    { "tip", "When a trade with a tip completes" },
    { "recruit", "Tell a new customer about Wooty Portals once, after the tip thank-you" },
    { "noTip", "When a trade with no money completes" },
    { "farewell", "After they go through the portal" },
    { "unpaid", "After they go through the portal without tipping (off by default)" },
}

-- a second text under these two, for a sale of only food or water (2.7.1)
local GOODS_TEXT = { tip = "tipGoods", recruit = "recruitGoods" }

local function buildMessages(page)
    local db = ns.db

    heading(page, "Rune cost")
    field(page, "One Rune of Portals costs me (press Enter)", 0.4, function()
        return ns.Money(db.runeCost or 0)
    end, function(value, box)
        db.runeCost = ns.ParseMoney(value)
        box:SetText(ns.Money(db.runeCost))
    end)
    note(page, "Taken off your tips on the Stats tab to show profit. Each portal cast while the shop is open counts as one rune.", true)
    slider(page, "Warn me when runes drop below (0: never)", db, "runeWarn", 0, 20, 1, 0.5, function()
        ns.UI.RefreshSupply()
    end)
    note(page, "Portals that use no runes (a talent): tick My portals don't use runes in General.", true)

    heading(page, "Starting price")
    field(page, "Portal tips start at (press Enter)", 0.4, function()
        return ns.Money(db.portalPrice or 0)
    end, function(value, box)
        db.portalPrice = ns.ParseMoney(value)
        box:SetText(ns.Money(db.portalPrice))
    end)
    note(page,
        "A suggestion, not a charge: customers still pay what they like. It appears wherever a message uses %price%. A Rune of Portals costs about 18s.",
        true)

    heading(page, "Where I'm standing")
    local preview
    field(page, "Exact spot, e.g. \"on top of the bank\" (remembered for the place you're in now)", 1, function()
        return (db.spots and db.spots[ns.MyCity() or ns.MyZone()]) or ""
    end, function(value)
        ns.SetSpot(value)
        if preview then
            preview()
        end
    end, true)
    local previewLabel = note(page, " ", true)
    preview = function()
        previewLabel:SetText("Customers are told: |cff69ccf0" .. ns.Where() .. "|r")
    end
    onRefresh(page, preview)
    note(page,
        "Outside a portal city the town is added automatically (\"Kargath, Badlands\"). Leave the spot empty to say only that. You can also type /wooty spot on top of the bank.",
        true)

    heading(page, "Portal announcement")
    check(page, "Short city names in the announcements and the advert (ORG, UC, TB, SW, IF, DARN)", db, "shortCityNames", 1,
        "Shorter lines in /yell and the channels. Whispers and party chat keep the full names. Idea from Khromium.")
    check(page, "Announce when I click a portal button on the bar", db, "announceOnCast", 0.62)
    choice(page, "Announce in", { { "YELL", "/yell" }, { "SAY", "/say" } }, db, "announceChannel", 0.38)
    messageField(page, "announce")
    messageField(page, "announceOpen")
    messageField(page, "announceLast")
    note(page,
        "The game only lets addons /yell on a click. The first goes out when you left-click a portal button, as the cast starts. Right-click the button while the portal is up to yell again without casting: the second while it has more than 30 seconds left, the third (last call) after that.",
        true)

    heading(page, "Food and water announcement")
    messageField(page, "announceStock")
    note(page,
        "Right-click Food or Water on the bar to announce the best you have ticked on the Food & Water tab, full stacks first, in the same chat as the portal announcements. |cff69ccf0%stock%|r is its level, and your price if you set one. A message too long for chat is shortened at a whole word. The standard wording goes out instead, with just your city or zone, if the item or its price wouldn't fit, or if other mages' Wooty could take you for a customer (say your message or exact spot mentions a portal, or sounds like an order). This is what a right-click would say now:",
        true)
    local yells, yellFrame = note(page, " ")
    local function showYells()
        local lines = {}
        for _, kind in ipairs({ "food", "water" }) do
            local words, why = ns.Shop.SupplyNow(kind)
            lines[#lines + 1] = (kind == "food" and "Food: " or "Water: ") .. (words and "|cff69ccf0" .. words .. "|r" or "nothing to send.")
                .. (why and " |cffff8040" .. why .. "|r" or "")
        end
        local all = table.concat(lines, "\n")
        if yells:GetText() ~= all then
            yells:SetText(all)
            reflow(page)
        end
    end
    onRefresh(page, showYells)
    local sinceYells = 0
    yellFrame:SetScript("OnUpdate", function(_, elapsed) -- follows your typing, spot, prices, bags and pauses
        sinceYells = sinceYells + elapsed
        if sinceYells >= 0.5 then
            sinceYells = 0
            showYells()
        end
    end)

    heading(page, "Channel advert (the AD button on the bar)")
    -- one tick box per channel you're in, plus ones ticked earlier that aren't joined right now
    local extra, seen = {}, {}
    for _, channel in ipairs(ns.Shop.JoinedChannels()) do
        if not seen[channel.key] then
            seen[channel.key] = true
            extra[#extra + 1] = { channel.key, "/" .. channel.id .. " " .. channel.name }
        end
    end
    for key, on in pairs(db.adChannels) do
        if on and key:find("^c:") and not seen[key] then
            extra[#extra + 1] = { key, key:sub(3) .. " (not joined)" }
        end
    end
    if #extra == 0 then
        note(page, "|cffff8040No chat channels found.|r Click the Messages tab again once you're fully logged in.")
    end
    for _, entry in ipairs(extra) do
        check(page, entry[2], db.adChannels, entry[1], 0.5)
    end
    newLine(page, 4)
    check(page, "/yell", db.adChannels, "YELL", 0.25)
    check(page, "/say", db.adChannels, "SAY", 0.25)
    note(page,
        "Every channel you're in is listed by its /number. After joining a new one, click the Messages tab again to see it.",
        true)
    messageField(page, "ad")
    check(page, "Add the food and water I've ticked on the Food & Water tab", db, "adStock", 1)
    messageField(page, "adStock")
    check(page, "Repeat the advert on my next key press", db, "adRepeat", 1,
        "Off unless you tick it. Once the gap below has passed, your next key press or click on the game world posts the advert. |cffff8040Frequent adverts get players reported and silenced.|r",
        ns.Shop.SetAdRepeat)
    slider(page, "Seconds between repeated adverts", db, "adRepeatEvery", 60, 600, 10, 0.5)
    -- beside the slider: when the next repeat goes out, kept current while the page is shown
    local nextFrame = CreateFrame("Frame", nil, page.frame)
    local nextLabel = text(nextFrame, "GameFontHighlightSmall", C.dim[1], C.dim[2], C.dim[3])
    nextLabel:SetPoint("BOTTOMLEFT", 8, 2)
    nextLabel:SetWidth(columnWidth(page, 0.5) - 8)
    nextLabel:SetWordWrap(true) -- the longest reason takes two lines
    nextFrame.measure = function(width)
        nextLabel:SetWidth(width - 8)
        return math.max(36, nextLabel:GetStringHeight() + 4)
    end
    place(page, nextFrame, 0.5, 36)
    local function showNext()
        local state, detail = ns.Shop.AdRepeatState()
        local words = state == "off" and "off" or state == "closed" and "shop closed"
            or state == "waiting" and "due in " .. detail .. "s" or state == "paused" and "paused, " .. detail
            or "due on your next key press"
        words = "Next advert: " .. words
        if nextLabel:GetText() ~= words then
            nextLabel:SetText(words)
            if nextFrame.measure(nextFrame:GetWidth()) ~= nextFrame:GetHeight() then reflow(page) end
        end
    end
    local waited = 0
    nextFrame:SetScript("OnUpdate", function(_, elapsed)
        waited = waited + elapsed
        if waited >= 1 then
            waited = 0
            showNext()
        end
    end)
    onRefresh(page, showNext)
    note(page,
        "|cff69ccf0%portals%|r lists the portals you sell and |cff69ccf0%stock%|r your food and water. The game only lets addons post in channels on a click or key press, so adverts can't post on a timer: press AD when you want one out, or tick the repeat box and your next key press posts it once it's due. It waits 30s between posts.",
        true)

    heading(page, "Messages to customers")
    check(page, "Use party chat once they've joined my party (whispers otherwise)", db, "replyInParty", 1,
        "Whispers can fail with \"no player found\" for some players. Party chat (raid chat in a raid) always reaches them. A message set to Whisper below is always whispered.")
    check(page, "Don't repeat myself in party chat when several people join or tip at once", db, "quietParty", 1,
        "The same line goes out at most once every 20 seconds. The food and water offer goes out at most once every 3 minutes. The one-time Wooty message is whispered if anyone else could hear it.")
    note(page,
        "|cff69ccf0%destination%|r where they're going    |cff69ccf0%location%|r where you are    |cff69ccf0%subzone%|r your district    |cff69ccf0%price%|r starting price\n|cff69ccf0%name%|r their name    |cff69ccf0%tip%|r what they tipped    |cff69ccf0%stock%|r your food and water    |cff69ccf0%seconds%|r seconds left on an open portal")
    note(page, "The whisper when you right-click \"where to?\" on a row. Only a click sends it.", true)
    messageField(page, "whereTo")
    note(page, "Quick messages: right-click a customer's status on the bar to whisper them the first of these that fits. The status tooltip shows it first. Only a click sends one, and the same words go to a person at most once every 10 seconds. %name%, %destination%, %location% and %price% work here; a sentence with %price% is left out for prepaid customers.", true)
    for _, quick in ipairs({ { "quickWait", "They're on the waiting list, or with you and waiting for a portal or their order" }, { "quickWhere", "They're in your group, but somewhere else" },
                             { "quickUp", "They're with you and their portal is open" }, { "quickTrade", "They're with you and all the food and water they ordered is ready" } }) do
        note(page, quick[2] .. ":", true)
        messageField(page, quick[1])
    end
    for _, entry in ipairs(MESSAGES) do
        check(page, entry[2], db.send, entry[1], db.via[entry[1]] and 0.62 or 1)
        if db.via[entry[1]] then -- sent to one customer: party chat or a whisper
            choice(page, "", VIA, db.via, entry[1], 0.38, 64)
        end
        messageField(page, entry[1])
        if GOODS_TEXT[entry[1]] then
            note(page, "The same, when they only bought food or water:", true)
            messageField(page, GOODS_TEXT[entry[1]])
        end
    end
    check(page, "Block players who go through without tipping", db, "autoBlockNonTippers", 1,
        "Off unless you tick it. A few seconds after someone goes through your portal without a tip, they go on your block list (Targeting) and aren't invited again. They aren't told. Food and water orders, players you invited by hand, friends, guildmates and Finder calls are left alone. If they tip you later, the block is lifted. /wooty unblock <name> undoes it.")

    button(page, "Restore default messages", 190, function()
        for key in pairs(db.messages) do
            db.messages[key] = ns.DefaultMessage(key)
        end
        Options.Select("messages")
    end)
    finish(page)
end

---------------------------------------------------------------------------
-- Food and water
---------------------------------------------------------------------------
local function buildGoods(page)
    note(page,
        "Every rank of conjured food and water, with how many you're carrying. Tick what you want to offer: customers only hear about ticked items you actually have. Leave the price at 0 to let them pay what they like, or set one per stack of 20 if you want to quote it.",
        true)

    local goods = ns.Shop.ScanGoods(true)
    local function section(title, want)
        local shown, total = false, 0
        for _, item in ipairs(goods) do
            if want(item) then
                total = total + item.count
            end
        end
        for _, item in ipairs(goods) do
            if want(item) then
                if not shown then
                    heading(page, string.format("%s  |cff9d9d9d(%d in bags)|r", title, total))
                    shown = true
                end
                local saved = ns.db.goods[item.itemID]
                local count = item.count > 0 and ("|cff40ff40x" .. item.count .. "|r") or "|cff808080x0|r"
                local level = item.level and ("|cffffd100Lv " .. item.level .. "|r  ") or ""
                local box = check(page, level .. item.name .. "  " .. count, saved, "sell", 0.7)
                if item.icon then
                    box:SetIcon(item.icon)
                end
                field(page, "Price per 20", 0.3, function()
                    return (saved.price or 0) > 0 and ns.Money(saved.price) or "0"
                end, function(value, edit)
                    saved.price = ns.ParseMoney(value)
                    edit:SetText(saved.price > 0 and ns.Money(saved.price) or "0")
                end)
                newLine(page, 4)
            end
        end
    end
    section("Conjured food", function(item) return item.rank and item.kind == "food" end)
    section("Conjured water", function(item) return item.rank and item.kind == "water" end)
    section("Other food and drink in your bags", function(item) return not item.rank end)

    newLine(page, 14)
    button(page, "Rescan bags", 120, function()
        Options.Select("goods")
    end)
    button(page, "Preview whisper", 130, function()
        local stock = ns.Shop.StockText("MAGE")
        ns.Print(stock and ns.Format(ns.db.messages.stock, { stock = stock }) or "Nothing ticked is in your bags.")
    end)
    newLine(page, 14)
    check(page, "Send the food and water whisper when a customer joins", ns.db.send, "stock", 1)
    check(page, "Take food and water orders from chat", ns.db, "orders", 1,
        "Someone who asks for food or water (\"wtb 2 stacks water\") gets a button on their row, and a row of their own if they didn't ask for a portal. Click it once to open a trade with them and again to put the stacks in; you still accept the trade yourself. In Trade and other public chat they need to say they're buying; a whisper needs only the item.",
        function()
            ns.UI.Refresh()
        end)
    slider(page, "Water button: stacks it puts in", ns.db, "waterButtonStacks", 1, 6, 1, 0.5)
    note(page, "Every customer in your group has a Water button on their row. Click it once to open a trade with them and again to put the water in; you still accept the trade yourself. Someone with an order has their order button instead. This number is only for the button: it doesn't change what \"wtb water\" means.", true)
    check(page, "Invite food and water buyers", ns.db, "inviteOrders", 1,
        "Someone who orders food or water without asking for a portal is invited like a portal buyer, from the same chats and with the same skipped classes, cooldown and customer limit. With no room, or people already waiting, they get a row of their own instead. Needs \"Take food and water orders from chat\".")
    finish(page)
end

---------------------------------------------------------------------------
-- Prepaid customers (2.10.0): marking one, and how each deal is going
---------------------------------------------------------------------------
local draft = {} -- what's typed so far: name, gold and days as text, forever; editing = the start of the pass being edited

-- From a customer's row: the page with their name, and their pass if they have one, filled in.
function Options.Prepaid(entry)
    local pass = ns.Shop.Prepaid(entry)
    draft = Options.PassDraft(pass, entry.fullName or entry.name, true)
    Options.Toggle("prepaid")
end

function Options.PassDraft(pass, name, editing)
    if not pass then return { name = name, days = "30" } end
    return { name = ns.Shop.PassName(pass), gold = ns.Money(pass.gold), days = tostring(pass.days or 30), forever = not pass.days,
        editing = editing and pass.start or nil }
end

-- "500", "1,500g" or "1g 50s" -> copper; a bare number is gold here. nil for anything
-- else, and for what could be read two ways: "1,50", or "1.500" for fifteen hundred.
function Options.GoldTyped(words)
    words = (words or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
    local whole, unit = words:match("^(%d%d?%d?[%s,]%d%d%d[%d%s,]*)(%s*g?)$")
    if whole then
        whole = whole:gsub("%s+$", "")
        for group in whole:gsub("^%d+", "", 1):gmatch("[%s,]+%d*") do
            if not group:match("^[%s,]%d%d%d$") then return nil end
        end
        words = whole:gsub("[%s,]", "") .. unit
    end
    if words:find(",", 1, true) or words:find("%d%s+%d") or words:find("%.%d%d%d") then return nil end
    words = words:gsub("%s", "")
    local gold = tonumber(words:match("^(%d+%.?%d*)g?$"))
    if gold then
        gold = math.floor(gold * 10000 + 0.5)
    elseif words ~= "" and words:gsub("%d+[gsc]", "") == "" then
        gold = ns.ParseMoney(words)
    end
    return gold and gold <= 1e11 and gold or nil
end

local function buildPrepaid(page)
    local Shop = ns.Shop
    if not draft.days then draft.days = "30" end

    heading(page, "Mark someone as prepaid")
    note(page, "For someone who paid you up front for unlimited portals. They get no tip reminders and aren't counted as non-tippers. Your block list, runes, room and waiting list apply as usual, and they still have to ask. It covers that one character, on all your mages on this computer, and not On call rides. Other players' add-ons are never told.", true)
    field(page, Shop.HasSurnames() and "Their first and last name" or "Their name (with -Realm if it isn't yours)", 0.5, function() return draft.name end,
        function(value) draft.name = value end, true)
    field(page, "Gold they paid", 0.25, function() return draft.gold end, function(value) draft.gold = value end, true)
    field(page, "Days it lasts", 0.25, function() return draft.days end, function(value) draft.days = value end, true)
    check(page, "No end date", draft, "forever", 0.5)
    local said
    button(page, "Save", 100, function()
        local gold, days = Options.GoldTyped(draft.gold), tonumber((draft.days or ""):match("^%s*(%d+)%s*$"))
        local problem
        if not gold then
            problem = "Type the gold they paid, like 500 or 1,500."
        elseif not draft.forever and not (days and days >= 1 and days <= 3650) then
            problem = "Type how many days it lasts, like 30, or tick No end date."
        else
            local saved, why = Shop.SavePrepaid(draft.name, gold, not draft.forever and days or nil, draft.editing)
            problem = not saved and why
        end
        if problem then
            said:SetText("|cffff8040" .. problem .. "|r")
            reflow(page)
            return
        end
        draft = {}
        Options.Select("prepaid", true)
    end)
    button(page, "Clear", 80, function()
        draft = {}
        Options.Select("prepaid", true)
    end)
    said = note(page, " ")
    note(page, "The gold is only for the list below. It isn't added to your tips or the leaderboard: a trade is saved when it happens, as usual while your shop is open, and a payment by mail isn't.", true)

    heading(page, "Your prepaid customers")
    local list = Shop.PrepaidList()
    if #list == 0 then
        note(page, "Nobody yet. Fill in the boxes above, or left-click where someone in your group is going on the bar and choose Mark as prepaid.", true)
    end
    for _, pass in ipairs(list) do
        local runs, here = Shop.PassRuns(pass), Shop.PassHere(pass)
        local left = pass.gold - pass.cost
        note(page, string.format("|cffffffff%s|r  %s%s\nPaid |cffffd100%s|r. %s used, runes cost %s, |cffffd100%s%s|r left after runes.", Shop.PassName(pass),
            Shop.PassDay(pass.start) .. (pass.ends and " to " .. Shop.PassDay(pass.ends - 1) or ", no end date"),
            not runs and "  |cffff8040ended|r" or here and "" or "  |cff9d9d9don another realm|r",
            ns.Money(pass.gold), Shop.PassUsed(pass), ns.Money(pass.cost), left < 0 and "-" or "", ns.Money(math.abs(left))))
        if here then
            button(page, runs and "Edit" or "Renew", 70, function()
                draft = Options.PassDraft(pass, nil, runs)
                Options.Select("prepaid")
            end)
        end
        if here and runs then
            button(page, "Send status", 100, function() Shop.SendPassStatus(pass) end)
        end
        button(page, "Remove", 80, function()
            StaticPopupDialogs["WOOTYPORTALS_PREPAID"] = {
                text = "Remove %s from your prepaid list? They're an ordinary customer from now on, and their count is deleted.",
                button1 = "Remove",
                button2 = "Cancel",
                OnAccept = function()
                    Shop.RemovePrepaid(pass)
                    Options.Select("prepaid", true)
                end,
                timeout = 0,
                whileDead = true,
                hideOnEscape = true,
            }
            StaticPopup_Show("WOOTYPORTALS_PREPAID", Shop.PassName(pass))
        end)
        newLine(page, 14)
    end
    if #list > 0 then
        note(page, "A portal counts once they've gone through it, at what its rune cost you. Edit keeps the start date and the count. Renew starts again from today at 0. If they pay again before it ends, click Edit and add the new gold and days to the old ones. Nothing renews by itself.", true)
    end

    heading(page, "Send status")
    note(page, "The whisper a click on Send status sends them. |cff69ccf0%ends%|r is \"until Jan 28\" or \"with no end date\", |cff69ccf0%count%|r is \"14 portals\" and |cff69ccf0%name%|r is their name.", true)
    messageField(page, "prepaidStatus")
    finish(page)
end

---------------------------------------------------------------------------
-- Stats and activity: one block of text each, rewritten whenever shown
---------------------------------------------------------------------------
local function textPage(page, render, buttons)
    for _, entry in ipairs(buttons) do
        button(page, entry[1], entry[2], entry[3])
    end
    newLine(page, 14)
    local holder = CreateFrame("Frame", nil, page.frame)
    local label = text(holder, "GameFontHighlight")
    label:SetPoint("TOPLEFT")
    label:SetWidth(page.width - 8)
    label:SetWordWrap(true)
    label:SetSpacing(4)
    holder.measure = function(width)
        label:SetWidth(width)
        return label:GetStringHeight()
    end
    place(page, holder, 1, 12)
    onRefresh(page, function()
        label:SetText(render())
        reflow(page)
    end)
end

-- A box of text to copy out of the game (addons can't write files themselves).
local exportFrame
local function showExport(title, body, count)
    if not exportFrame then
        local frame = CreateFrame("Frame", "WootyPortalsExport", UIParent, "BackdropTemplate")
        frame:SetSize(560, 380)
        frame:SetPoint("CENTER")
        frame:SetFrameStrata("DIALOG")
        frame:EnableMouse(true)
        frame:SetMovable(true)
        frame:RegisterForDrag("LeftButton")
        frame:SetScript("OnDragStart", frame.StartMoving)
        frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
        skin(frame, C.bg)

        frame.title = text(frame, "GameFontNormal")
        frame.title:SetPoint("TOPLEFT", 12, -10)
        frame.hint = text(frame, "GameFontHighlightSmall", C.dim[1], C.dim[2], C.dim[3])
        frame.hint:SetPoint("TOPLEFT", 12, -30)

        local close = CreateFrame("Button", nil, frame)
        close:SetSize(20, 20)
        close:SetPoint("TOPRIGHT", -6, -6)
        local x = text(close, "GameFontNormal")
        x:SetPoint("CENTER")
        x:SetText("x")
        close:SetScript("OnClick", function()
            frame:Hide()
        end)

        local scroll = CreateFrame("ScrollFrame", nil, frame, "BackdropTemplate")
        scroll:SetPoint("TOPLEFT", 12, -52)
        scroll:SetPoint("BOTTOMRIGHT", -12, 12)
        skin(scroll, FIELD)
        scroll:EnableMouseWheel(true)
        scroll:SetScript("OnMouseWheel", function(self, delta)
            local limit = math.max(0, self:GetVerticalScrollRange() or 0)
            self:SetVerticalScroll(math.min(limit, math.max(0, (self:GetVerticalScroll() or 0) - delta * 40)))
        end)

        local box = CreateFrame("EditBox", nil, scroll)
        box:SetMultiLine(true)
        box:SetAutoFocus(false)
        box:SetFontObject(ChatFontNormal)
        box:SetWidth(520)
        box:SetTextInsets(6, 6, 6, 6)
        box:SetScript("OnEscapePressed", function()
            frame:Hide()
        end)
        -- typing would only spoil the export, so put the text back
        box:SetScript("OnTextChanged", function(self, userInput)
            if userInput then
                self:SetText(frame.body or "")
                self:HighlightText()
            end
        end)
        scroll:SetScrollChild(box)
        scroll:SetScript("OnMouseDown", function()
            box:SetFocus()
            box:HighlightText()
        end)
        frame.box = box
        frame.Reflow = function()
            local titleW = measure("GameFontNormal", frame.title:GetText())
            local width = math.max(560, titleW + 70)
            local closeSize = math.max(20, select(2, measure("GameFontNormal")) + 8)
            close:SetSize(closeSize, closeSize)
            frame:SetWidth(width)
            frame.title:SetWidth(width - closeSize - 36)
            frame.title:SetWordWrap(true)
            frame.hint:ClearAllPoints()
            frame.hint:SetPoint("TOPLEFT", frame.title, "BOTTOMLEFT", 0, -8)
            frame.hint:SetWidth(width - 24)
            frame.hint:SetWordWrap(true)
            local top = 10 + frame.title:GetStringHeight() + 8 + frame.hint:GetStringHeight() + 12
            scroll:ClearAllPoints()
            scroll:SetPoint("TOPLEFT", 12, -top)
            scroll:SetPoint("BOTTOMRIGHT", -12, 12)
            box:SetWidth(width - 40)
            local _, bodyH = measure("ChatFontNormal", frame.body or "", width - 52)
            box:SetHeight(math.max(30, bodyH + 12))
            frame:SetHeight(math.max(380, top + 120))
        end
        exportFrame = frame
    end
    exportFrame.body = body
    exportFrame.title:SetText(title)
    exportFrame.hint:SetText(count
        and count .. " rows, all selected. Press Ctrl+C (Cmd+C on a Mac) to copy, then paste into a spreadsheet or a .csv file."
        or "All selected. Press Ctrl+C (Cmd+C on a Mac) to copy, then paste it anywhere.")
    exportFrame.box:SetText(body)
    exportFrame.Reflow()
    exportFrame:Show()
    exportFrame.box:SetFocus()
    exportFrame.box:HighlightText()
end

-- The same wheel behaviour and position indicator on settings and the customer's board.
local function pageScroll(parent)
    local scroll = CreateFrame("ScrollFrame", nil, parent)
    local thumb = parent:CreateTexture(nil, "OVERLAY")
    thumb:SetWidth(3)
    thumb:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 0.6)
    function scroll.UpdateThumb()
        local range, view = scroll:GetVerticalScrollRange() or 0, scroll:GetHeight()
        if range <= 0 or view <= 0 then thumb:Hide(); return end
        local height = math.min(view, math.max(24, view * view / (view + range)))
        thumb:SetHeight(height)
        thumb:SetPoint("TOPRIGHT", scroll, "TOPRIGHT", 8, -(view - height) * scroll:GetVerticalScroll() / range)
        thumb:Show()
    end
    thumb:Hide()
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        local range = self:GetVerticalScrollRange() or 0
        self:SetVerticalScroll(math.max(0, math.min(range, self:GetVerticalScroll() - delta * 48)))
    end)
    scroll:SetScript("OnVerticalScroll", scroll.UpdateThumb)
    scroll:SetScript("OnScrollRangeChanged", scroll.UpdateThumb)
    scroll:SetScript("OnSizeChanged", scroll.UpdateThumb)
    return scroll
end

-- Both windows use this paged table. Ten reusable rows keep opening a full
-- board as cheap as opening an empty one.
local function buildBoard(page, closeBoard)
    local scroll = page.frame:GetParent()
    page.headingFont = UI.CustomerFont("GameFontNormal")
    page.smallFont = UI.CustomerFont("GameFontHighlightSmall")
    local period = { value = "week" }
    local field, ascending, number = "weekCopper", false, 1
    local refresh
    local function primary() return period.value == "week" and "weekCopper" or "lifeCopper" end
    heading(page, "Mage leaderboard")
    choice(page, "Period", { { "week", "Week" }, { "life", "All-time" } }, period, "value", 1, 78, function()
        field, ascending, number = primary(), false, 1
        scroll:SetVerticalScroll(0)
        refresh()
    end)
    newLine(page)
    note(page, "Weeks start Monday at 00:00 UTC. Select a heading to sort. Hover for exact amounts. Grey rows were passed on by another Wooty player.", true)

    local columns = {
        { "#", "rank", .07 }, { "Mage", "name", .24 }, { "Week gold", "weekCopper", .15 },
        { "Portals", "tips", .13 }, { "All gold", "lifeCopper", .15 }, { "Buyers", "buyers", .13 },
        { "Seen", "seen", .13 },
    }
    local function sortBy(key)
        if key == "rank" then key = primary()
        elseif key == "tips" then key = period.value == "week" and "weekTips" or "lifeTips" end
        if field == key then ascending = not ascending else ascending = key == "name" end
        field, number = key, 1
        scroll:SetVerticalScroll(0)
        refresh()
    end
    local width = page.width - 8
    local header = CreateFrame("Frame", nil, page.frame)
    local function cells(holder, titles)
        local labels, offset = {}, 0
        for i, col in ipairs(columns) do
            local span = math.floor(width * col[3])
            local cell = holder
            if titles then
                cell = CreateFrame("Button", nil, holder)
                cell:SetPoint("TOPLEFT", offset, 0)
                cell:SetSize(span, 24)
                cell:SetScript("OnClick", function() sortBy(col[2]) end)
            end
            local label = UI.Label(cell, page.smallFont)
            label:SetWidth(span - 3)
            label:SetPoint("LEFT", titles and 0 or offset, 0)
            -- Names and gold amounts (between g, s and c) wrap at large text sizes.
            label:SetWordWrap(titles or col[2] == "name" or col[2]:find("Copper") ~= nil)
            if titles then
                label:SetText(col[1])
                label:SetTextColor(unpack(C.accent))
            end
            labels[i], offset = label, offset + span
        end
        return labels
    end
    local headerLabels = cells(header, true)
    header.measure = function()
        local height = 24
        for _, label in ipairs(headerLabels) do height = math.max(height, label:GetStringHeight() + 6) end
        for _, label in ipairs(headerLabels) do label:GetParent():SetHeight(height) end
        return height
    end
    place(page, header, 1, 24)
    newLine(page, 2)

    local pageSize, buttons = 10, {}
    -- Normal WoW money: 57g 40s, 44g 60s 69c, 30s; nothing is "0".
    local function gold(copper)
        return (copper or 0) >= 1 and ns.Money(copper) or "0"
    end
    local function age(stamp)
        local elapsed = math.max(0, (GetServerTime and GetServerTime() or time()) - stamp)
        if elapsed < 60 then return "now" end
        if elapsed < 3600 then return math.floor(elapsed / 60) .. "m" end
        if elapsed < 86400 then return math.floor(elapsed / 3600) .. "h" end
        return math.floor(elapsed / 86400) .. "d"
    end
    local rowHolder = CreateFrame("Frame", nil, page.frame)
    local visibleRows = 0
    -- Each row is as tall as its tallest cell (a wrapped name or amount).
    local function rowHeight(row)
        local _, height = measure(page.smallFont)
        for _, label in ipairs(row.labels) do height = math.max(height, label:GetStringHeight()) end
        return math.max(17, height + 4)
    end
    local function layoutKey()
        local key = {}
        for i = 1, visibleRows do key[i] = rowHeight(buttons[i]) end
        return table.concat(key, ",")
    end
    local laidOut
    rowHolder.measure = function()
        laidOut = layoutKey()
        local y = 0
        for i, row in ipairs(buttons) do
            local height = rowHeight(row)
            row:SetSize(width, height)
            row:SetPoint("TOPLEFT", 0, -y)
            if i <= visibleRows then y = y + height + 2 end
        end
        return math.max(1, y - 2)
    end
    local function makeRow(i)
        local row = CreateFrame("Button", nil, rowHolder)
        row.labels = cells(row)
        tooltip(row, function(tip)
            local mage = row.mage
            if not mage then return end
            tip:AddLine(mage.name .. (mage.self and " (you)" or ""))
            tip:AddLine("Level " .. tostring(mage.level or "?") .. " · Wooty " .. tostring(mage.version or "?"))
            if mage.alt then tip:AddLine("One of your characters", 0.6, 0.8, 1) end
            if mage.heardBy then tip:AddLine("Heard on " .. tostring(mage.heardBy):match("^[^%-]+"), 0.6, 0.8, 1) end
            tip:AddLine("This week: " .. gold(mage.weekCopper) .. " · " .. mage.weekTips .. " paid portals")
            tip:AddLine("All time: " .. gold(mage.lifeCopper) .. " · " .. mage.lifeTips .. " paid portals")
            tip:AddLine("Distinct buyers: " .. mage.buyers)
            if mage.lifeTips > 0 then tip:AddLine("Average tip: " .. gold(mage.lifeCopper / mage.lifeTips)) end
            if mage.openSeconds and mage.openSeconds > 0 then
                tip:AddLine("Per hour open (private): " .. gold(mage.lifeCopper * 3600 / mage.openSeconds))
            end
            if mage.reset then tip:AddLine("Unranked: reported counters went backwards.", 1, 0.6, 0.2) end
            if mage.via then
                local when = age(mage.seen)
                tip:AddLine("Passed on by " .. mage.via:match("^[^%-]+") .. ", who saw it "
                    .. (when == "now" and "just now" or when .. " ago") .. ". Not seen by you yet.", unpack(C.dim))
            end
        end)
        buttons[i] = row
    end
    for i = 1, pageSize do makeRow(i) end
    local function values(mage)
        return { tostring(mage.rank or "!"), mage.name:match("^[^%-]+"), gold(mage.weekCopper),
            tostring(period.value == "week" and mage.weekTips or mage.lifeTips),
            gold(mage.lifeCopper), tostring(mage.buyers), age(mage.seen) }
    end
    -- A hidden row that measures how tall each mage's row would be.
    local probe = CreateFrame("Frame", nil, rowHolder)
    probe.labels = cells(probe)
    probe:Hide()
    -- As many rows as fit between the table heading and the Previous/Next
    -- bar, sized for the tallest row in the list so a wrapped name or amount
    -- never runs below it. Ten until the window has a size. spare: height
    -- the Previous/Next buttons would give back if one page were enough.
    local function fitRows(rows, spare)
        local view, top = scroll:GetHeight() or 0, rowHolder.layoutTop
        if view <= 0 or not top then return pageSize end
        local tallest = 0
        for _, mage in ipairs(rows) do
            local text = values(mage)
            for col, label in ipairs(probe.labels) do label:SetText(text[col]) end
            tallest = math.max(tallest, rowHeight(probe))
        end
        if tallest == 0 then tallest = rowHeight(probe) end
        local function fit(height) return math.max(1, math.floor((height - top + 2) / (tallest + 2))) end
        if spare > 0 and #rows <= fit(view + spare) then return math.max(#rows, 1) end
        return fit(view)
    end
    place(page, rowHolder, 1, 1)
    finish(page, 0)

    -- Keep the whole footer outside the clipped scroll child. Its actual text
    -- height sets the lower edge of the viewport, including at Gigantic.
    local footer = CreateFrame("Frame", nil, scroll:GetParent())
    page.footer = footer
    local summary = text(footer, page.smallFont, unpack(C.dim))
    summary:SetPoint("BOTTOMLEFT")
    summary:SetWidth(width)
    summary:SetWordWrap(true)
    summary:SetSpacing(2)
    local function action(title, click)
        local item = UI.CustomerButton(footer, title)
        item:SetScript("OnClick", click)
        return item
    end
    local function move(delta)
        number = number + delta
        scroll:SetVerticalScroll(0)
        refresh()
    end
    local prev = action("Previous", function() move(-1) end)
    local nextPage = action("Next", function() move(1) end)
    local close = closeBoard and action("Close", closeBoard)
    prev:SetPoint("TOPLEFT")
    nextPage:SetPoint("TOPLEFT", prev, "TOPRIGHT", 8, 0)
    if close then close:SetPoint("TOPRIGHT", -8, 0) end
    function footer.Reflow()
        local font = UI.CustomerFont("GameFontHighlight")
        local _, labelHeight = measure(font)
        local height = math.max(24, labelHeight + 10)
        for _, item in ipairs({prev, nextPage, close}) do
            item:SetSize(math.max(64, measure(font, item:GetText()) + 20), height)
        end
        local actionsHeight = (prev:IsShown() or close) and height + 6 or 0
        footer:SetSize(page.width, summary:GetStringHeight() + actionsHeight)
    end
    refresh = function()
        local rows = ns.Board.Rows(field, ascending, primary())
        local fit = fitRows(rows, (prev:IsShown() and not close) and prev:GetHeight() + 6 or 0)
        if fit ~= pageSize then
            -- Keep the first row on show on the page that now holds it.
            local first = (number - 1) * pageSize + 1
            pageSize = fit
            number = math.floor((first - 1) / pageSize) + 1
            for i = #buttons + 1, pageSize do makeRow(i) end
        end
        local last = math.max(1, math.ceil(#rows / pageSize))
        local oldPage = number
        number = math.max(1, math.min(number, last))
        if oldPage ~= number then scroll:SetVerticalScroll(0) end
        for i, button in ipairs(buttons) do
            local mage = i <= pageSize and rows[(number - 1) * pageSize + i] or nil
            button.mage = mage
            button:SetShown(mage ~= nil)
            if mage then
                local text = values(mage)
                for col, label in ipairs(button.labels) do
                    label:SetText(text[col])
                    if mage.self then label:SetTextColor(unpack(C.gold))
                    elseif mage.reset then label:SetTextColor(1, 0.65, 0.35)
                    elseif mage.via then label:SetTextColor(unpack(C.dim))
                    else label:SetTextColor(1, 1, 1) end
                end
            end
        end
        local count = math.min(pageSize, #rows - (number - 1) * pageSize)
        if visibleRows ~= count then
            visibleRows = count
            reflow(page)
        elseif laidOut ~= layoutKey() then
            reflow(page) -- an amount now wraps to more or fewer lines
        end
        prev:SetShown(last > 1)
        nextPage:SetShown(last > 1)
        prev:SetEnabled(number > 1)
        nextPage:SetEnabled(number < last)
        local message = ("%d %s sharing · page %d/%d\nMages your characters have met. Only Wooty users who turned sharing on. Numbers are self-reported."):format(
            #rows, #rows == 1 and "mage" or "mages", number, last)
        -- WootyNet was refused a slot at the channel limit and no other data
        -- channel is usable. Never during chat lockdown: channel APIs are off limits.
        local lockdown = ns.ChatLocked() or (InChatMessagingLockdown and InChatMessagingLockdown())
        if not lockdown and ns.Net.State() == "full" and not ns.Transport.ChannelLabels().CHANNEL then
            message = message .. "\nWootyNet couldn't join (the game's " .. ns.Net.MAX .. "-channel limit), so you may miss updates. If you're still at the limit, leave a channel. Then type /wooty net on."
        end
        if summary:GetText() ~= message then
            summary:SetText(message)
            footer.Reflow()
        end
    end
    onRefresh(page, refresh)
    -- A taller or shorter window holds more or fewer rows per page.
    -- Only while the board is on show: the mage window's other tabs share it.
    scroll:HookScript("OnSizeChanged", function() if page.frame:IsVisible() then refresh() end end)
    local elapsed = 0
    page.frame:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed >= 5 then elapsed = 0; refresh() end
    end)
end

-- Finder entry: a dedicated, read-only window with no mage navigation.
local customerBoard
function Options.OpenCustomerBoard()
    if not customerBoard then
        customerBoard = CreateFrame("Frame", "WootyPortalsCustomerBoard", UIParent, "BackdropTemplate")
        customerBoard:SetFrameStrata("DIALOG")
        customerBoard:SetPoint("CENTER")
        customerBoard:SetClampedToScreen(true)
        customerBoard:EnableMouse(true)
        skin(customerBoard, C.bg)
        tinsert(UISpecialFrames, "WootyPortalsCustomerBoard")
        local scroll = pageScroll(customerBoard)
        local page = newPage(scroll)
        buildBoard(page, function() customerBoard:Hide() end)
        page.footer:SetPoint("BOTTOMLEFT", PAD, PAD)
        scroll:SetPoint("TOPLEFT", PAD, -PAD)
        scroll:SetPoint("BOTTOMRIGHT", page.footer, "TOPRIGHT", 0, 8)
        scroll:SetScrollChild(page.frame)
        local function resize()
            reflow(page)
            page.footer.Reflow()
            customerBoard:SetSize(page.width + PAD * 2, math.min(HEIGHT, UIParent:GetHeight() * 0.95))
        end
        resize()
        UI.OnFontsChanged(resize)
        UIParent:HookScript("OnSizeChanged", resize)
        customerBoard:SetScript("OnShow", function() for _, refresh in ipairs(page.refreshers) do refresh() end end)
    end
    customerBoard:Show()
    ns.Board.Request()
end

local function buildStats(page)
    if ns.Board and ns.char.board then
        local setting = { sharing = ns.char.board.sharing }
        local available, reason = ns.Transport.Available()
        local hint = "Totals start with tips recorded on this character. Older account totals stay in Stats. Buyer names stay private. Wooty players who see your row may pass it on to other Wooty players on your realm; turning sharing off asks them to drop it."
        if not available then
            hint = hint .. (reason == "account" and " This account can view the board but cannot send rows."
                or " Sharing is unavailable on this client.")
        end
        local tick = check(page, "Share my numbers on the mage leaderboard", setting, "sharing", 1, hint, function(on)
            ns.Board.SetSharing(on)
        end)
        onRefresh(page, function()
            setting.sharing = ns.char.board.sharing
            tick:SetDisabled(not ns.Transport.Available() and not setting.sharing)
        end)
        newLine(page)
    end
    textPage(page, function()
        return table.concat(ns.Stats.Report(), "\n")
    end, {
        { "Refresh", 80, function()
            Options.Select("stats")
        end },
        { "Export tips", 110, function()
            local body, count = ns.Stats.Export("sales")
            showExport("Tips", body, count)
        end },
        { "Export requests", 130, function()
            local body, count = ns.Stats.Export("requests")
            showExport("Portal requests seen", body, count)
        end },
        { "Export report", 110, function()
            showExport("Stats report", ns.Stats.ExportReport())
        end },
        { "Block non-tippers", 140, function()
            local waiting = 0
            for _, entry in ipairs(ns.Shop.NonTippers()) do
                if not entry.blocked and not entry.spared then
                    waiting = waiting + 1
                end
            end
            if waiting == 0 then
                ns.Print("Nobody to block: everyone who went through without tipping is blocked already, or there's nobody.")
                return
            end
            StaticPopupDialogs["WOOTYPORTALS_BLOCK_NONTIPPERS"] = {
                text = "Block the %d player(s) who went through without tipping? They won't be invited again until you unblock them.",
                button1 = "Block",
                button2 = "Cancel",
                OnAccept = function()
                    ns.Shop.BlockNonTippers()
                    Options.Select("stats")
                end,
                timeout = 0,
                whileDead = true,
                hideOnEscape = true,
            }
            StaticPopup_Show("WOOTYPORTALS_BLOCK_NONTIPPERS", waiting)
        end },
        { "Reset all stats", 130, function()
            StaticPopupDialogs["WOOTYPORTALS_RESET"] = {
                text = "Delete the account’s earnings and request history? Your character’s leaderboard totals are kept.",
                button1 = "Delete",
                button2 = "Cancel",
                OnAccept = function()
                    ns.Stats.Reset()
                    ns.UI.Refresh()
                    Options.Select("stats")
                end,
                timeout = 0,
                whileDead = true,
                hideOnEscape = true,
            }
            StaticPopup_Show("WOOTYPORTALS_RESET")
        end },
    })
end

-- Buyers and Wooty mages by city (2.6.0, Cities.lua). It only shows counts,
-- and opening it sends nothing; only "Count me" (2.7.0) does, while the shop is open.
local function buildCities(page)
    page.headingFont = UI.CustomerFont("GameFontNormal")
    page.smallFont = UI.CustomerFont("GameFontHighlightSmall")
    page.labelFont = UI.CustomerFont("GameFontHighlight")
    heading(page, "Where to set up")
    local columns = { .4, .3, .3 }
    local function row(color)
        local frame = CreateFrame("Frame", nil, page.frame)
        local labels, offset = {}, 0
        for i, share in ipairs(columns) do
            local span = math.floor((page.width - 8) * share)
            local label = text(frame, page.smallFont, unpack(color or { 1, 1, 1 }))
            label:SetPoint("TOPLEFT", offset, -3)
            label:SetWidth(span - 6)
            label:SetWordWrap(true)
            labels[i], offset = label, offset + span
        end
        frame.measure = function()
            local height = 12
            for _, label in ipairs(labels) do height = math.max(height, label:GetStringHeight()) end
            return height + 6
        end
        place(page, frame, 1, 18)
        newLine(page, 2)
        return labels
    end
    local function set(labels, ...)
        local changed = false
        for i, value in ipairs({ ... }) do
            if labels[i]:GetText() ~= value then
                labels[i]:SetText(value)
                changed = true
            end
        end
        return changed
    end
    local function seen(count) return count > 0 and tostring(count) or "none seen" end

    set(row(C.accent), "City", "Wooty mages", "Buyers, last hour")
    local function listed()
        local keys = {}
        for i, city in ipairs(ns.myPortals or {}) do keys[i] = city.key end
        return table.concat(keys, ",")
    end
    local built, rows = listed(), {}
    page.stale = function() return listed() ~= built end -- a new portal can add a city
    for _, city in ipairs(ns.myPortals or {}) do rows[city.key] = row() end
    local unknown = row(C.dim)
    newLine(page, 8)
    local refresh
    local box = check(page, "Count me: show other Wooty mages which city my open shop is in", ns.char, "countMe", 1, nil, ns.Cities.Decide)
    local listBox
    ns.Cities.OnDecided = function()
        box.Refresh()
        listBox.Refresh()
        refresh()
    end
    note(page, "A notice asks about it when you open your shop: OK or its x turns this on. Nothing is sent until then, or until you tick this or List me yourself. To turn it off, untick it. Other Wooty players' add-ons receive your character name, the city your shop is open in and your Wooty version, while it's open. The list only shows a number. It's sent as hidden add-on messages to your guild, WootyNet and the WootyPortals channel (those you're in): once your shop has been open with this ticked for a minute in a city on this list, then about every 4 minutes. When you close it, go On call, leave the city or untick this, they're told to stop counting you. If that doesn't reach them, or you log out, they can go on counting you for up to 9 minutes. This character only.", true) -- not part of the box, so a click on it changes nothing
    newLine(page, 8)
    listBox = check(page, "List me: show customers in the same city my open shop, by name, in Find a mage", ns.char, "listMe", 1, nil, ns.Cities.DecideListing)
    note(page, "Wooty asks about it once when you open your shop, and only Yes, list me or ticking this turns it on. It adds a \"may be listed\" mark to the Count me message above, so ticking this ticks Count me too, and unticking Count me unticks this. Customers see your name while they're in the same city as your open shop, if it's a city on this list, but not which portals you sell. Untick it and the next message takes you off their list, while Count me goes on. If a message doesn't reach them, or you log out, your name can stay for up to 9 minutes. This character only.", true)
    newLine(page, 8)
    note(page, "Buyers: people Wooty heard ask for a portal in the last hour, counted once each. It listens to /say, /yell and the channels you've joined, except LocalDefense, even ones hidden from your chat window. Whispers, party, raid and guild chat, pickup requests and players you've blocked don't count. If they say they're in a city on this list, they count there. Otherwise people in General, /say and /yell count for the city you're in, if any, and people in other channels who name another place are left out.", true)
    local listened = { (note(page, "", true)) }
    local mages = { (note(page, "", true)) }
    finish(page)

    refresh = function()
        local report = ns.Cities.Report()
        local changed = set(unknown, "Didn't say where", "", seen(report.unknown))
        for _, city in ipairs(report.cities) do
            local count = seen(city.mages)
            if report.noMages then count = "not available"
            elseif city.you then count = city.mages > 0 and city.mages .. " (and you)" or "just you" end
            if rows[city.key] then changed = set(rows[city.key], city.key, count, seen(city.buyers)) or changed end
        end
        changed = set(listened, "Listened for " .. report.minutes .. " of the last 60 minutes. Only time you were in Trade counts.") or changed
        changed = set(mages, report.noMages and "Wooty mages can't be shown: " .. report.noMages
            or "Wooty mages: other mages you've heard from there, counted once each. That's On call mages whose offer you got in the last 90 seconds, and open shops with Count me on that you heard from in the last 9 minutes. Some may have just left. Players you've blocked don't count. Open shops with it off, or on a Wooty version older than 2.8.2 that never ticked it, aren't counted either, so the real number may be higher, and \"none seen\" doesn't mean nobody is there. You're added while you're On call and ready, or while your shop is open there with Count me on, even if others haven't been told yet.") or changed
        if changed then reflow(page) end
    end
    onRefresh(page, refresh)
    local elapsed = 0
    page.frame:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed < 5 then return end
        elapsed = 0
        if page.stale() then Options.Select("cities", true) else refresh() end
    end)
end

local function buildActivity(page)
    textPage(page, function()
        local activity = ns.db.stats.activity
        if #activity == 0 then
            return "|cff9d9d9dNothing yet. Portal requests appear here while the shop is open, with the reason for every skip.|r"
        end
        local lines = {}
        for index = #activity, 1, -1 do
            local entry = activity[index]
            lines[#lines + 1] = string.format("|cff9d9d9d%s  %s|r  |cffffffff%s|r: %s\n      %s%s|r", date("%H:%M", entry.t),
                entry.src or "?", entry.n or "?", entry.m or "", entry.r == "invited" and "|cff40ff40" or "|cffff8040",
                entry.r or "")
        end
        return table.concat(lines, "\n")
    end, {
        { "Refresh", 100, function()
            Options.Select("activity")
        end },
    })
end

---------------------------------------------------------------------------
-- General
---------------------------------------------------------------------------
local MARKERS = { { 1, "Star" }, { 2, "Circle" }, { 3, "Diamond" }, { 4, "Triangle" }, { 5, "Moon" }, { 6, "Square" },
                  { 7, "Cross" }, { 8, "Skull" } }

---------------------------------------------------------------------------
-- Tour: a walk through the main settings, one step at a time, shown once
-- (Shop's login question) and any time with /wooty tour or the General page.
-- Each step holds the real controls, so whatever is set here is set.
---------------------------------------------------------------------------
Options.TOUR_VERSION = 1 -- raise when the tour gains steps everyone should see
Options.DISCORD = "https://discord.gg/kUDCVyyY2u" -- the GuidesForGamers Discord invite (empty hides its boxes)
Options.YOUTUBE = "https://www.youtube.com/channel/UChDpX4gfvDFT9qeEeaC6VMg"
local tourStep = 1
local sharingDraft

function Options.TourDone()
    return (ns.char.tour.done or 0) >= Options.TOUR_VERSION
end

-- Keep the complete address selected for the game's normal copy shortcut.
local function selectLink(box, url)
    box:SetText(url)
    box:HighlightText()
end

local function linkBox(page, title, url)
    local box = field(page, title, 1, function()
        return url
    end, function(_, self)
        self:SetText(url)
    end)
    box:SetScript("OnEditFocusGained", function(self)
        selectLink(self, url)
    end)
    box:SetScript("OnTextChanged", function(self, userInput)
        if userInput then -- read only: put it back and keep it selected
            selectLink(self, url)
        end
    end)
    return box
end

local function createLinkButton(parent, anchor, name, url, atlas)
    if url == "" then return anchor end
    local button = CreateFrame("Button", "WootyPortals" .. name .. "Link", parent)
    button:SetSize(30, 30)
    button:SetPoint("RIGHT", anchor, "LEFT", -4, 0)
    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetSize(24, 24)
    icon:SetPoint("CENTER")
    if not atlas then
        icon:SetTexture("Interface\\AddOns\\WootyPortals\\Media\\video-play.tga")
    elseif C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas) then
        icon:SetAtlas(atlas)
    else
        -- Other client versions can lack Forever's Discord atlas.
        local caption = UI.Label(button, UI.CustomerFont("GameFontHighlightSmall"), "CENTER")
        caption:SetPoint("CENTER")
        button:SetFontString(caption)
        button:SetText(name)
        local function fitCaption() button:SetWidth(caption:GetStringWidth() + 12) end
        fitCaption()
        UI.OnFontsChanged(fitCaption)
    end
    local highlight = button:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.12)
    button:SetHighlightTexture(highlight)
    local label = "Copy " .. name .. " link"
    function button:NarrationGetName() return label end
    tooltip(button, function(tip) tip:SetText(label) end, "ANCHOR_BOTTOM")
    button:SetScript("OnClick", function()
        StaticPopup_Show("WOOTYPORTALS_LINKS", name, nil, url)
    end)
    return button
end

local remoteStep = { "Remote rides", function(page)
    note(page, "For a remote pickup, both players must be resting at a supported inn or in a capital city. Join the same party. The mage uses a Scroll of Liminal Passage to reach the customer, then opens the portal.")
    if not ns.customerMode then
        note(page, "In General, tick Take remote rides with Liminal Passage. Rest with a scroll and a portal rune. After the customer joins, click Liminal Passage on the shop bar.")
    end
end }

local TOUR = {
    { "Welcome", function(page)
        note(page, "Wooty Portals invites people who ask for a portal in chat, tells them where you are, and thanks them for their tip. This tour shows the settings that matter most. It takes about two minutes, and everything here is also on the other tabs.")
        note(page, "Use Next and Back below. Skip tour ends it now; |cff69ccf0/wooty tour|r brings it back any time.", true)
    end },
    { "The bar", function(page)
        note(page, "Click Open shop in town to invite players who ask for a portal in the chat channels you selected. Click On call to take bookings instead. Turning either on turns the other off. Click the active switch again to stop.")
        check(page, "Show the shop bar", ns.db, "barShown", 0.5, nil, function(value)
            ns.UI.ShowBar(value)
        end)
        check(page, "Show the minimap button", ns.db, "minimapButton", 0.5, nil, function()
            ns.UI.MinimapButton()
        end)
    end },
    { "Where it listens", function(page)
        note(page, "Requests in the chats ticked here get an invite. Untick any you'd rather it ignored.")
        for _, channel in ipairs(CHANNELS) do
            check(page, channel[2], ns.db.channels, channel[1], 0.33)
        end
    end },
    { "Customers", function(page)
        note(page, "How many people to have in your party at once. Anyone else who asks waits in line and is invited when a spot opens.")
        slider(page, "Customers at once", ns.db, "maxTickets", 1, 4, 1, 0.5)
        newLine(page, 12)
        slider(page, "Invites to someone already in a group", ns.db, "busyInvites", 1, 5, 1, 0.5)
        check(page, "Also tell buyers from Trade, General and LFG that they're in a group", ns.db, "busyPublic", 1)
    end },
    { "Tips and messages", function(page)
        note(page, "Customers pay what they like. A starting price only shows in messages that use %price%.")
        field(page, "Portal tips start at (press Enter)", 0.4, function()
            return ns.Money(ns.db.portalPrice or 0)
        end, function(value, box)
            ns.db.portalPrice = ns.ParseMoney(value)
            box:SetText(ns.Money(ns.db.portalPrice))
        end)
        newLine(page, 8)
        note(page, "The whisper they get with the invite:", true)
        messageField(page, "invite")
        note(page, "The thank-you after a tip:", true)
        messageField(page, "tip")
        note(page, "Every other message is on the Messages tab.", true)
    end },
    { "Food and water sales", function(page)
        note(page, "Wooty can read food and water orders from chat and put a button on the buyer's row: one click opens the trade, a second puts the stacks in. Tick what you sell on the Food & Water tab.")
        check(page, "Take food and water orders from chat", ns.db, "orders", 1, nil, function()
            ns.UI.Refresh()
        end)
        note(page, "Lots of buyers ask for water in Trade, /say and /yell without wanting a portal. Tick this to invite them like portal buyers, so you don't miss those sales:")
        check(page, "Invite food and water buyers", ns.db, "inviteOrders", 1)
        check(page, "Send the food and water whisper when a customer joins", ns.db.send, "stock", 1)
    end },
    { "Who to skip", function(page)
        check(page, "Skip other mages advertising portals", ns.db, "skipSellers", 1)
        check(page, "Skip people who say they're somewhere else", ns.db, "skipOtherOrigin", 1)
        newLine(page, 8)
        note(page, "|cff69ccf0/wooty block <name>|r keeps someone from ever being invited, and |cff69ccf0/wooty unblock <name>|r undoes it. The Stats tab lists everyone who went through without tipping, with a button to block them all. Classes to never invite are on the Targeting tab.")
        note(page, "Wooty missing some buyers, or inviting lines it shouldn't? On the Targeting tab, Your keywords adds your own portal words, buy words and city names, and Ignore messages containing stops any line with a word you list. Try a line with |cff69ccf0/wooty test <message>|r.")
    end },
    { "Taking calls", function(page)
        note(page, "Click On call on the mage bar so Wooty players can see your service town and destinations. On a public request, click Offer pickup to list your ride. When the customer calls, click Accept to invite them or Decline to pass. Once they join you, click their destination on the bar to open the portal. Your shift ends at logout or reload.")
    end },
    remoteStep,
    { "Stats", function(page)
        note(page, "The Stats tab shows your tips, profit after runes, top customers, and your best portal, place and hour. It can copy everything out to a spreadsheet. The Activity tab shows what Wooty did with each chat line, which helps when someone wasn't invited.")
    end },
    { "Join the community", function(page)
        note(page, "You're set up. Questions, ideas or a bug? Tell us on the GuidesForGamers Discord. Want more WoW: Forever tips and gold guides? They're on the GuidesForGamers YouTube channel.")
        note(page, "Click a link and press Ctrl+C to copy it, then paste it in your browser.", true)
        if Options.DISCORD ~= "" then
            linkBox(page, "Discord", Options.DISCORD)
        end
        linkBox(page, "YouTube", Options.YOUTUBE)
        newLine(page, 8)
        check(page, "Join the WootyPortals chat channel in game", ns.char, "channel", 1,
            "Players post there looking for a portal. This character only. Same as /wooty channel on | off.", function(value)
                ns.Channel.Set(value)
            end)
    end },
}
-- Back and Next preserve the selection while this tour is open.
-- Only that page's Finish handler can commit the value the mage actually saw.
TOUR[#TOUR + 1] = { "Mage leaderboard", function(page)
    note(page, "Open Leaderboard in settings or type /wooty board. Change sharing any time in Stats.")
    note(page, "Other Wooty players can see your character name and level, Wooty version, gold tipped and paid rides this week and all time, and your all-time customer count. Customer names and chat stay private. Wooty players who see your row may pass it on to other Wooty players on your realm; turning sharing off asks them to drop it.")
    local saved = ns.char.board
    local available = ns.Transport.Available()
    if not sharingDraft then
        sharingDraft = { sharing = saved and (saved.sharing or (available and ns.char.tour.suggestSharing)) or false }
    end
    -- This page is the disclosure for a new mage, so sharing may start now.
    ns.Board.DisclosureShown()
    local draft = sharingDraft
    local box = check(page, "Share my stats on the leaderboard", draft, "sharing", 1,
        "Click Finish to save this choice. Closing the tour keeps your current setting.", function()
            draft.changes = ns.Board.Changes() -- a click; a later change elsewhere outranks it
        end)
    box:SetDisabled(not saved or (not available and not saved.sharing))
    if not available then note(page, "This client can view the board. Sending totals is unavailable.", true) end
    -- Finish saves only a tick the mage clicked, and only if nothing changed sharing since.
    return function()
        if draft.changes and draft.changes == ns.Board.Changes() then ns.Board.SetSharing(draft.sharing) end
    end
end }

local CUSTOMER_TOUR = {
    { "Find a mage", function(page)
        note(page, "Type /wooty and choose your destination. Choose Meet in town or Pick me up, then click Call beside a mage. Pick me up shares your pickup town. Stay resting until the mage arrives and opens your portal. If there are no offers, click Refresh offers to check again. To ask in public, click Write a request, choose a channel and click Open in chat. Edit your message and press Enter to send. When an offer appears, click Call.")
    end },
    remoteStep,
    { "Mage leaderboard", function(page)
        note(page, "Click Leaderboard at the bottom of the finder or type /wooty board to see mage totals. Mages choose whether to share in their Stats settings. You can view the board as a customer.")
        note(page, "Use /wooty tour to replay this tour any time.", true)
    end },
}
Options.TOUR_STEPS = #TOUR

-- Ends the tour: finished or skipped, it isn't shown at login again.
local function endTour(how)
    ns.char.tour.done, ns.char.tour.step = Options.TOUR_VERSION, nil
    tourStep, sharingDraft = 1, nil
    ns.char.tour.suggestSharing = nil
    ns.Board.TourEnded() -- skipped before the leaderboard page: the chat notice says it instead
    if how == "skip" then
        ns.Print("Tour skipped. |cff69ccf0/wooty tour|r takes it any time.")
    end
    if ns.customerMode then
        window:Hide()
        ns.Customer.Open()
    else
        Options.Select("general")
    end
end

local function buildTour(page)
    local steps = ns.customerMode and CUSTOMER_TOUR or TOUR
    local step = steps[tourStep]
    heading(page, string.format("%s  |cff9d9d9d(step %d of %d)|r", step[1], tourStep, #steps))
    local confirm = step[2](page)
    newLine(page, 18)
    if tourStep > 1 then
        button(page, "Back", 80, function()
            tourStep = tourStep - 1
            ns.char.tour.step = tourStep
            Options.Select("tour")
        end)
    end
    button(page, tourStep < #steps and "Next" or "Finish", 80, function()
        if tourStep < #steps then
            tourStep = tourStep + 1
            ns.char.tour.step = tourStep
            Options.Select("tour")
        else
            if confirm then confirm() end
            endTour("finish")
        end
    end)
    if tourStep < #steps then
        button(page, "Skip tour", 100, function()
            endTour("skip")
        end)
    end
    finish(page)
end

-- Opens the settings window on the tour, where it was left (fromStart: step 1).
function Options.StartTour(fromStart)
    sharingDraft = nil
    local steps = ns.customerMode and CUSTOMER_TOUR or TOUR
    if ns.customerMode then ns.Customer.Slash("hide") end
    tourStep = (not fromStart and ns.char.tour.step) or 1
    if tourStep < 1 or tourStep > #steps then tourStep = 1 end
    ns.char.tour.step = tourStep -- a restart from step 1 resumes there, not at an older step
    Options.Toggle("tour")
end

function Options.InUse()
    return (window and window:IsShown()) or (customerBoard and customerBoard:IsShown())
end

function Options.TourVisible()
    return window ~= nil and window:IsShown() and currentTab == "tour"
end

local function buildGeneral(page)
    local db = ns.db

    heading(page, "Shop")
    check(page, "Close the shop if I look AFK", db, "afkProtection", 1,
        "Closes after several customers in a row join, get no portal and leave without tipping. Invites nobody accepts, and people who stay in another city, don't count.")
    check(page, "Leave the realm name off invites", db, "stripRealm", 1,
        "Needed on single-realm servers. Turn off if invites to players from other realms fail.")
    check(page, "When a customer invites me to their group, decline it and invite them instead", db, "turnInvites", 1,
        "Only someone you've invited, who is on your waiting list, or who asked for a portal in the last 3 minutes. Invites from anyone else are left alone.")
    check(page, "Play a sound for invites and joins", db, "sound", 1)
    newLine(page, 6)
    choice(page, "Alert sound (click one to hear it)", ns.SOUNDS, db, "alertSound", 1, 92, function()
        ns.PlayAlert(true)
    end)
    newLine(page, 12)
    slider(page, "Customers in a row before closing", db, "afkThreshold", 2, 10, 1, 0.5)
    newLine(page, 10)
    -- shows whether portals are free now (ticked by hand or found by itself);
    -- a click is a choice by hand (Shop.RunesFreeByHand)
    local runes = setmetatable({}, {
        __index = function() return ns.Shop.PortalsFree() end,
        __newindex = function(_, _, on) ns.Shop.RunesFreeByHand(on) end,
    })
    runesBox = check(page, "My portals don't use runes", runes, "runesFree", 1,
        "For portals a talent makes free. Ticked by itself when your portals cast with no rune in your bags, or a portal leaves your runes untouched, and unticked when one uses a rune. While it's ticked, portals cost nothing on the Stats tab and there are no rune warnings. With it off, nobody is invited once you're out of runes, and Wooty stops checking by itself.")

    local function markerChanged(previousKey, previous)
        if InCombatLockdown() then
            db[previousKey] = previous
            ns.Print("Raid marker settings can only change out of combat.")
            Options.Select("general", true)
            return
        end
        ns.UI.ConfigureMarker()
    end
    heading(page, "Mage calls")
    note(page, "Click On call on the mage bar to offer rides. Open shop switches back to chat buyers.")
    check(page, "Take remote rides with Liminal Passage", ns.char, "remoteCalls", 1,
        "Invite the customer, then use a scroll when both of you are resting.", ns.MageCalls.SettingsChanged)

    heading(page, "Raid marker")
    check(page, "Put a raid marker on myself", db, "markSelf", 1,
        "While grouped, click a portal, use a portal key, or open the shop from the bar outside combat. In a raid you need leader or assistant. An attempted marker can be retried after combat. /wooty open explains the click. Change these settings outside combat.", function(value)
            markerChanged("markSelf", not value)
        end)
    newLine(page, 6)
    local previousIcon = db.markIcon
    choice(page, "Marker", MARKERS, db, "markIcon", 1, 58, function(value)
        markerChanged("markIcon", previousIcon)
        previousIcon = db.markIcon
    end)

    heading(page, "Community")
    note(page, "Questions, ideas or a bug? Tell us on the GuidesForGamers Discord. More WoW: Forever tips are on the GuidesForGamers YouTube channel. Click a link and press Ctrl+C to copy it.", true)
    if Options.DISCORD ~= "" then
        linkBox(page, "Discord", Options.DISCORD)
    end
    linkBox(page, "YouTube", Options.YOUTUBE)
    newLine(page, 8)
    check(page, "Join the WootyPortals community channel", ns.char, "channel", 1,
        "Players post there looking for a portal, and mages swap tips. Requests there are invited like any other channel (see Targeting). Shown in your main chat tab. This character only. Same as /wooty channel on | off.", function(value)
            ns.Channel.Set(value)
        end)
    check(page, "Share data with other Wooty players in the background (hidden channel)", ns.char, "wootyNet", 1,
        "Lets the leaderboard, On call and the Cities tab find other Wooty players through a hidden channel, WootyNet. It never shows in your chat windows and carries no chat. Turning it off doesn't turn off Count me: with that on, while your shop is open, other Wooty players' add-ons still receive your character name, city and Wooty version through your guild and the WootyPortals channel, and can count you for up to 9 minutes after you close. To turn that off, untick Count me on the Cities tab. This character only. Same as /wooty net on | off.", function(value)
            ns.Net.Set(value)
        end)

    heading(page, "Bar")
    check(page, "Show the shop bar", db, "barShown", 0.5, nil, function(value)
        ns.UI.ShowBar(value)
    end)
    check(page, "Lock the bar in place", db, "locked", 0.5)
    check(page, "Show the minimap button", db, "minimapButton", 1,
        "Left-click it to show or hide the bar, right-click it for settings, drag it to move it round the minimap. Same as /wooty minimap.",
        function()
            ns.UI.MinimapButton()
        end)
    choice(page, "Minimap button icon", { { "portal", "Portal" }, { "wooty", "Wooty" } }, db, "minimapIcon", 0.5, 80,
        function()
            ns.UI.MinimapButton()
        end)
    newLine(page, 12)
    slider(page, "Bar size", db, "scale", 0.7, 1.6, 0.05, 0.5, function()
        ns.UI.ApplyScale()
    end)
    slider(page, "Background opacity", db, "barAlpha", 0.2, 1, 0.05, 0.5, function()
        ns.UI.ApplyAlpha()
    end)
    newLine(page, 12)
    button(page, "Reset bar position", 150, function()
        ns.UI.ResetPosition()
    end)
    button(page, "Show sample customers", 170, function()
        ns.UI.Demo(not ns.UI.DemoOn())
    end)
    note(page, "With your shop closed, fills the bar with made-up customers so you can see how it looks. Nothing is sent, invited or traded. Click again, Clear demo on the bar, or /wooty demo to clear them. Idea from Khromium.", true)

    heading(page, "Key bindings")
    note(page,
        "Set keys in the game's own key bindings: Escape > Options > Keybindings, then AddOns > Wooty Portals. There is a key for each portal, one for the portal most of your customers are waiting for (white border on the bar), and one that posts the channel advert.")

    heading(page, "Tour")
    note(page, "A step-by-step walk through the main settings.", true)
    button(page, "Take the tour", 120, function()
        Options.StartTour(true)
    end)

    heading(page, "Commands")
    note(page,
        "|cff69ccf0/wooty|r  settings\n|cff69ccf0/wooty open|r, |cff69ccf0/wooty close|r  open or close the shop\n|cff69ccf0/wooty show|r, |cff69ccf0/wooty hide|r, |cff69ccf0/wooty reset|r  the bar\n|cff69ccf0/wooty minimap|r  show or hide the minimap button\n|cff69ccf0/wooty stats|r  earnings report\n|cff69ccf0/wooty cities|r  buyers and Wooty mages in each city\n|cff69ccf0/wooty board|r  mage leaderboard\n|cff69ccf0/wooty tour|r  the step-by-step tour of the settings\n|cff69ccf0/wooty new|r  what's new in this version\n|cff69ccf0/wooty channel on|r, |cff69ccf0/wooty channel off|r  the community channel\n|cff69ccf0/wooty net on|r, |cff69ccf0/wooty net off|r  background sharing with other Wooty players (hidden channel)\n|cff69ccf0/wooty share on|r, |cff69ccf0/wooty share off|r  your numbers on the mage leaderboard\n|cff69ccf0/wooty block <name>, reason|r, |cff69ccf0/wooty unblock <name>|r  the block list (|cff69ccf0/wooty block|r alone lists it)\n|cff69ccf0/wooty test <message>|r  check whether a chat line would get an invite (your own words and ignored words: Settings > Targeting)\n|cff69ccf0/wp|r  a shortcut for /wooty; works unless another add-on also uses /wp")
    finish(page)
end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------
local TABS = {
    { "tour", "Tour", buildTour, true }, -- rebuilt each time: one step at a time
    { "targeting", "Targeting", buildTargeting },
    { "messages", "Messages", buildMessages, true }, -- rebuilt each time: lists the channels you are in
    { "goods", "Food & Water", buildGoods, true }, -- rebuilt each time: depends on the bags
    { "prepaid", "Prepaid", buildPrepaid, true }, -- rebuilt each time: one block per customer
    { "cities", "Cities", buildCities },
    { "stats", "Stats", buildStats },
    { "board", "Leaderboard", buildBoard },
    { "activity", "Activity", buildActivity },
    { "general", "General", buildGeneral },
}

local customerTabs = { TABS[1] }
local function roleTabs()
    return ns.customerMode and customerTabs or TABS
end

local function create()
    local windowName = ns.customerMode and "WootyPortalsCustomerTour" or "WootyPortalsOptions"
    local tabs = roleTabs()
    window = CreateFrame("Frame", windowName, UIParent, "BackdropTemplate")
    window:SetSize(WIDTH, HEIGHT)
    window:SetPoint("CENTER")
    window:SetFrameStrata("HIGH")
    window:SetClampedToScreen(true)
    skin(window, { C.bg[1], C.bg[2], C.bg[3], 0.97 })
    window:EnableMouse(true)
    window:SetMovable(true)
    window:Hide()
    window:SetScript("OnHide", function()
        sharingDraft = nil
        ns.Board.TourEnded() -- closed before the leaderboard page: the chat notice tells them
    end)
    tinsert(UISpecialFrames, windowName)

    -- title bar, which is also the drag handle
    local titleBar = CreateFrame("Frame", nil, window)
    titleBar:SetPoint("TOPLEFT", 1, -1)
    titleBar:SetPoint("TOPRIGHT", -1, -1)
    titleBar:SetHeight(TITLE)
    titleBar:EnableMouse(true)
    titleBar:RegisterForDrag("LeftButton")
    titleBar:SetScript("OnDragStart", function()
        window:StartMoving()
    end)
    titleBar:SetScript("OnDragStop", function()
        window:StopMovingOrSizing()
    end)
    local titleBg = titleBar:CreateTexture(nil, "BACKGROUND")
    titleBg:SetAllPoints()
    titleBg:SetColorTexture(C.panel[1], C.panel[2], C.panel[3], 1)
    local accent = titleBar:CreateTexture(nil, "ARTWORK")
    accent:SetPoint("TOPLEFT")
    accent:SetPoint("TOPRIGHT")
    accent:SetHeight(2)
    accent:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)
    -- the Wooty logo before the title (2.3.0, as in Wooty Enchanting and the dialogs)
    local icon = titleBar:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("LEFT", PAD - 4, -1)
    icon:SetTexture(ns.ICON)
    icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    window.icon = icon
    local title = text(titleBar, "GameFontNormalLarge")
    title:SetPoint("LEFT", icon, "RIGHT", 8, 0)
    title:SetText(UI.TITLE)
    local version = text(titleBar, "GameFontHighlightSmall", C.dim[1], C.dim[2], C.dim[3])
    version:SetPoint("LEFT", title, "RIGHT", 8, -1)
    version:SetText("v" .. ns.VERSION)

    local close = CreateFrame("Button", nil, titleBar)
    close:SetSize(TITLE, TITLE)
    close:SetPoint("RIGHT")
    local closeText = text(close, "GameFontNormalLarge", 0.7, 0.7, 0.7)
    closeText:SetPoint("CENTER", 0, 1)
    closeText:SetText("x")
    close:SetScript("OnEnter", function()
        closeText:SetTextColor(1, 0.4, 0.4)
    end)
    close:SetScript("OnLeave", function()
        closeText:SetTextColor(0.7, 0.7, 0.7)
    end)
    close:SetScript("OnClick", function()
        window:Hide()
    end)

    StaticPopupDialogs["WOOTYPORTALS_LINKS"] = {
        text = "Links\n%s\nPress Ctrl+C (Cmd+C on Mac) to copy.",
        button1 = CLOSE or "Close",
        hasEditBox = true, editBoxWidth = 300, maxLetters = 0,
        whileDead = true, hideOnEscape = true,
        OnShow = function(dialog, url)
            local box = dialog.GetEditBox and dialog:GetEditBox() or dialog.editBox
            box:SetFocus()
            selectLink(box, url)
        end,
        EditBoxOnTextChanged = function(box, url)
            if box:GetParent():IsShown() and box:GetText() ~= url then selectLink(box, url) end
        end,
        EditBoxOnEscapePressed = StaticPopup_StandardEditBoxOnEscapePressed,
    }
    local youtube = createLinkButton(titleBar, close, "YouTube", Options.YOUTUBE)
    createLinkButton(titleBar, youtube, "Discord", Options.DISCORD, "UI-ChatIcon-Discord")

    -- sidebar
    local sidebar = CreateFrame("Frame", nil, window)
    sidebar:SetPoint("TOPLEFT", 1, -(TITLE + 1))
    sidebar:SetPoint("BOTTOMLEFT", 1, 1)
    sidebar:SetWidth(SIDEBAR)
    local sidebarBg = sidebar:CreateTexture(nil, "BACKGROUND")
    sidebarBg:SetAllPoints()
    sidebarBg:SetColorTexture(0, 0, 0, 0.28)

    for index, tab in ipairs(tabs) do
        local nav = CreateFrame("Button", nil, sidebar)
        nav:SetPoint("TOPLEFT", 0, -10 - (index - 1) * 32)
        nav:SetSize(SIDEBAR, 30)
        nav.bg = nav:CreateTexture(nil, "BACKGROUND")
        nav.bg:SetAllPoints()
        nav.stripe = nav:CreateTexture(nil, "ARTWORK")
        nav.stripe:SetPoint("TOPLEFT")
        nav.stripe:SetPoint("BOTTOMLEFT")
        nav.stripe:SetWidth(3)
        nav.stripe:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)
        nav.label = text(nav, "GameFontHighlight")
        nav.label:SetPoint("LEFT", PAD, 0)
        nav.label:SetText(tab[2])
        nav:SetScript("OnEnter", function(self)
            if currentTab ~= tab[1] then
                self.bg:SetColorTexture(1, 1, 1, 0.04)
            end
        end)
        nav:SetScript("OnLeave", function(self)
            if currentTab ~= tab[1] then
                self.bg:SetColorTexture(0, 0, 0, 0)
            end
        end)
        nav:SetScript("OnClick", function()
            Options.Select(tab[1])
        end)
        navButtons[tab[1]] = nav
    end

    local hint = text(sidebar, "GameFontHighlightSmall", C.dim[1], C.dim[2], C.dim[3])
    hint:SetPoint("BOTTOMLEFT", PAD, 12)
    hint:SetText(ns.customerMode and "/wooty tour to open this" or "/wooty to open this")

    -- scrolling content area
    scrollFrame = pageScroll(window)
    function window.Reflow()
        local sideWidth = SIDEBAR
        local navHeight = 30
        for _, nav in pairs(navButtons) do
            sideWidth = math.max(sideWidth, measure("GameFontHighlight", nav.label:GetText()) + PAD * 2)
            navHeight = math.max(navHeight, nav.label:GetStringHeight() + 12)
        end
        local _, titleHeight = measure("GameFontNormalLarge")
        local titleH = math.max(TITLE, titleHeight + 18)
        local winWidth = math.max(WIDTH, sideWidth + PAGE_WIDTH + PAD * 2 + 8)
        window:SetSize(winWidth, math.max(HEIGHT, titleH + #tabs * (navHeight + 2) + 110))
        titleBar:SetHeight(titleH)
        close:SetSize(titleH, titleH)
        sidebar:ClearAllPoints()
        sidebar:SetPoint("TOPLEFT", 1, -(titleH + 1))
        sidebar:SetPoint("BOTTOMLEFT", 1, 1)
        sidebar:SetWidth(sideWidth)
        for index, tab in ipairs(tabs) do
            local nav = navButtons[tab[1]]
            nav:ClearAllPoints()
            nav:SetPoint("TOPLEFT", 0, -10 - (index - 1) * (navHeight + 2))
            nav:SetSize(sideWidth, navHeight)
        end
        hint:SetWidth(sideWidth - PAD * 2)
        hint:SetWordWrap(true)
        scrollFrame:ClearAllPoints()
        scrollFrame:SetPoint("TOPLEFT", sideWidth + PAD + 1, -(titleH + PAD))
        local board = currentTab == "board" and pages.board
        if board then
            board.footer.Reflow()
            board.footer:SetPoint("BOTTOMLEFT", sideWidth + PAD + 1, PAD)
            scrollFrame:SetPoint("BOTTOMRIGHT", board.footer, "TOPRIGHT", 0, 8)
        else
            scrollFrame:SetPoint("BOTTOMRIGHT", -PAD, PAD)
        end
        for _, page in pairs(pages) do reflow(page) end
        scrollFrame.UpdateThumb()
    end
    window.Reflow()
end

UI.OnFontsChanged(function()
    if window then window.Reflow() end
    if exportFrame then exportFrame.Reflow() end
end)

-- Shows a tab, building it the first time and refreshing its values every time.
-- A page whose stale() says its layout is out of date is built again.
-- keepScroll: stay where the page was scrolled to (a change made on the page itself).
-- Portals found free (or not) while the window is open: redraw that one box.
function Options.RefreshRunes()
    if runesBox then runesBox.Refresh() end
end

function Options.Select(name, keepScroll)
    if ns.customerMode and name ~= "tour" then return ns.Customer.Settings() end
    if not window then
        create()
    end
    name = name or currentTab
    local scroll = keepScroll and name == currentTab and scrollFrame:GetVerticalScroll() or 0
    currentTab = name
    if name ~= "tour" then sharingDraft = nil end
    if name == "board" then ns.Board.Request() end

    for _, tab in ipairs(roleTabs()) do
        local key, _, build, rebuild = tab[1], tab[2], tab[3], tab[4]
        local nav = navButtons[key]
        local selected = key == name
        nav.stripe:SetShown(selected)
        nav.bg:SetColorTexture(1, 1, 1, selected and 0.07 or 0)
        nav.label:SetTextColor(selected and 1 or 0.72, selected and 1 or 0.72, selected and 1 or 0.72)

        if selected then
            if (rebuild or (pages[key] and pages[key].stale and pages[key].stale())) and pages[key] then
                pages[key].frame:Hide()
                pages[key].frame:SetParent(nil)
                pages[key] = nil
            end
            if not pages[key] then
                pages[key] = newPage()
                build(pages[key])
            else
                for _, refresh in ipairs(pages[key].refreshers) do
                    refresh()
                end
            end
        elseif pages[key] then
            pages[key].frame:Hide()
        end
        if pages[key] and pages[key].footer then pages[key].footer:SetShown(selected) end
    end

    local page = pages[name]
    reflow(page)
    page.frame:Show()
    window.Reflow()
    scrollFrame:SetScrollChild(page.frame)
    scrollFrame:SetVerticalScroll(scroll)
    scrollFrame.UpdateThumb()
end

function Options.Toggle(name)
    if ns.customerMode and name ~= "tour" then return ns.Customer.Settings() end
    if window and window:IsShown() and not name then
        window:Hide()
        return
    end
    if not window then
        create()
    end
    window:Show()
    ns.Cities.StandAside() -- the Count me notice waits
    Options.Select(name or currentTab)
end
