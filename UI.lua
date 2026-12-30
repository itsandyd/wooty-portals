-- UI.lua: the shop bar (open/closed switch, one button per portal, today's
-- gold) and the customer list that hangs underneath it.
-- 2.3.0: Wooty Enchanting's look in Portals blue. The bar has a header with
-- the Wooty logo and title and its switches on the right; the customer list is
-- its own panel with headings, inset rows with a gap between them, a hover
-- highlight and the status as a coloured tag. Layout only: what every button
-- does is unchanged.
local ADDON, ns = ...
local UI = {}
ns.UI = UI

local WIDTH = 300 -- the bar's width at the default font; larger text widens it
local MIN_WIDTH = 300
local HEADER = 26 -- the header row and the state line under it, measured in reflowBar
local TOP_H = 28 -- the header row: logo, title and the switches (2.3.0)
local PORTAL = 34
local PORTAL_H = 54 -- square icon/countdown plus a separate waiting-count band
local ROW = 24
local HEAD_H = 16 -- the column headings over the customer list (2.2.0): Player / Going to / Status
-- the customer list (2.3.0, Wooty Enchanting's): rows sit LIST_INSET in from
-- the list's sides, under the headings, ROW_GAP apart; text sits TEXT_INSET
-- into a row and a status tag pads its words by TAG_PAD
local LIST_INSET, TEXT_INSET, TAG_PAD = 8, 8, 5
-- Enchanting's spacing: headings LIST_TOP down, rows HEAD_GAP under them and
-- ROW_GAP apart, LIST_BOTTOM under the last. Compact (a long list, a raid,
-- that wouldn't fit below the bar otherwise): 2.2.3's metrics throughout,
-- rows 1 apart with no extra padding and base-font buttons (setCompact)
local LIST_TOP, HEAD_GAP, ROW_GAP, LIST_BOTTOM, compact = 4, 2, 3, 6, false
local function setCompact(on)
    compact = on
    if on then
        LIST_TOP, HEAD_GAP, ROW_GAP, LIST_BOTTOM = 0, 0, 1, 0
    else
        LIST_TOP, HEAD_GAP, ROW_GAP, LIST_BOTTOM = 4, 2, 3, 6
    end
end
local SUPPLY_W, SUPPLY_H = 84, 20 -- the Food and Water buttons on the bar
local FILL_W = 32 -- a row's food and water order button ("2 W+F"), left of the x
local FLAT = "Interface\\Buttons\\WHITE8x8"
local BACKDROP = { bgFile = FLAT, edgeFile = FLAT, edgeSize = 1 }

-- Wooty Enchanting's palette roles in Portals blue (2.3.0). The neutrals are
-- the ones both add-ons share; everything Enchanting draws in purple is drawn
-- from Portals' blue accent (69ccf0, the mage class colour) here.
local COLOR = {
    bg = { 0.05, 0.06, 0.09, 0.92 }, -- 0d0f17: the bar, the list and dialogs
    panel = { 0.10, 0.12, 0.16, 1 }, -- 1a1f29: rows, buttons, title bars
    field = { 0.03, 0.035, 0.05, 1 }, -- 08090d: text boxes
    edge = { 0, 0, 0, 1 }, -- the 1px edge on everything
    accent = { 0.41, 0.80, 0.94 }, -- 69ccf0: Portals blue
    hover = { 0.16, 0.19, 0.25, 1 }, -- 293040: a row or button under the mouse
    thumb = { 0.29, 0.41, 0.50, 1 }, -- 4a6980: scroll thumbs
    grip = { 0.56, 0.66, 0.73, 1 }, -- 8fa8ba: the line on a thumb
    open = { 0.20, 0.62, 0.30 }, -- 339e4d: the shop open, an On call shift
    gold = { 1, 0.82, 0 },
    dim = { 0.6, 0.6, 0.6 },
}
UI.ACCENT_HEX = "69ccf0"
UI.TITLE = "|cff69ccf0Wooty|r |cffffffffPortals|r"
UI.HOVER = COLOR.hover

-- Each status's colour on a row's tag: the words in it, the tag a dark
-- shade of it with a mid edge (UI.TagColors), so the words stay readable.
local STATUS = {
    where = { 1, 0.5, 0.25 }, -- where? / asking...
    replied = { 0.5, 0.9, 0.6 }, -- a short reply to your advert
    waiting = { 0.7, 0.55, 1 }, -- on the waiting list
    order = { 0.95, 0.95, 0.5 }, -- food and water only
    gone = { 0.4, 1, 0.4 },
    paid = { 1, 0.82, 0 }, -- tipped: the amount
    busy = { 1, 0.65, 0.2 }, -- in someone else's group
    invited = { 0.6, 0.6, 0.6 },
    place = { 1, 0.5, 0.3 }, -- somewhere else: the zone
    here = { 0.41, 0.80, 0.94 }, -- seen nearby: Portals blue
    joined = { 0.9, 0.9, 0.9 },
}
UI.STATUS = STATUS
local TAG_FILL, TAG_EDGE = 0.22, 0.55
function UI.TagColors(r, g, b)
    return { r * TAG_FILL, g * TAG_FILL, b * TAG_FILL, 1 }, { r * TAG_EDGE, g * TAG_EDGE, b * TAG_EDGE, 1 }
end

local bar, ticketFrame, nextButton
local portalButtons = {} -- [cityKey] = button
local rows = {}
local applyNames -- the clickable names: see that section
local reflowBar
local layoutCalls -- the call rows' geometry: see the Refresh section
local layoutOnce, listHeight, listRoom -- reflowBar's parts
local layoutDirty, rowCount = true, 0
local pendingTextLayout, pendingScale = false, false
local pendingLayout = false
-- true while /wooty demo is up: the portal buttons and the next-portal key
-- neither cast nor announce (secure attributes change only out of combat)
local portalsLocked = false
local pendingShow = nil

local function skin(frame, color)
    frame:SetBackdrop(BACKDROP)
    frame:SetBackdropColor(unpack(color))
    frame:SetBackdropBorderColor(unpack(COLOR.edge))
end

-- The bar's background transparency (2.2.0, idea from Khromium): the bar and
-- the customer rows only; text, icons and buttons stay solid. Colours aren't
-- restricted in combat, so this applies at once. At the default (0.92) every
-- background looks as it did before.
local function barAlpha()
    local alpha = tonumber(ns.db and ns.db.barAlpha) or COLOR.bg[4]
    return math.max(0.2, math.min(1, alpha))
end
-- A row shows as much as barAlpha() / 0.92 of what's behind it, as before
-- 2.3.0. Rows now sit on the list's own panel (at barAlpha()), so their own
-- alpha is what tops the panel up to that.
local function rowAlpha()
    local panel = barAlpha()
    local want = math.min(1, panel / COLOR.bg[4])
    if panel >= 1 then return 1 end
    return math.max(0, math.min(1, (want - panel) / (1 - panel)))
end
UI.RowAlpha = rowAlpha

local function label(parent, font, justify)
    local text = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
    text:SetJustifyH(justify or "LEFT")
    text:SetWordWrap(false)
    return text
end

local function setLayoutText(region, value)
    if (region:GetText() or "") ~= value then
        region:SetText(value)
        layoutDirty = true
    end
end

local function tooltip(frame, build, anchor)
    frame:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, anchor or "ANCHOR_TOP")
        build(GameTooltip)
        GameTooltip:Show()
    end)
    frame:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)
end

-- Builds a frame's tooltip again if it's the one on show, so what it says
-- keeps up while the cursor rests there (an order button between its two clicks).
local function retip(frame)
    if GameTooltip.IsOwned and GameTooltip:IsOwned(frame) then
        frame:GetScript("OnEnter")(frame)
    end
end

-- shared with the settings window so both look the same
UI.COLOR, UI.Skin, UI.Label, UI.Tooltip = COLOR, skin, label, tooltip

function UI.StyleEditBox(box)
    skin(box, COLOR.field)
    box:SetAutoFocus(false)
    box:SetFontObject(ChatFontNormal)
    box:SetScript("OnEscapePressed", box.ClearFocus)
    box:SetScript("OnEditFocusGained", function(self) self:SetBackdropBorderColor(unpack(COLOR.accent)) end)
    box:SetScript("OnEditFocusLost", function(self) self:SetBackdropBorderColor(unpack(COLOR.edge)) end)
end

local function tint(f)
    return { COLOR.accent[1] * f, COLOR.accent[2] * f, COLOR.accent[3] * f, 1 }
end

local primaryFill = tint(0.45)
-- Forever's text-size manager changes these font objects independently of
-- their base fonts. Older clients expose only the base names.
local customerFonts = {
    GameFontHighlight = "UserScaledFontGameHighlight",
    GameFontHighlightSmall = "UserScaledFontGameHighlightSmall",
    GameFontDisable = "UserScaledFontGameDisable",
    GameFontNormal = "UserScaledFontGameNormal",
    GameFontNormalLarge = "UserScaledFontGameNormalLarge",
}
function UI.CustomerFont(base)
    local scaled = customerFonts[base]
    return scaled and _G[scaled] and scaled or base
end

function UI.CustomerButton(parent, title, primary)
    local button = CreateFrame("Button", nil, parent, "BackdropTemplate")
    local fill = primary and primaryFill or COLOR.panel
    skin(button, fill)
    local normal = UI.CustomerFont("GameFontHighlight")
    local caption = label(button, normal, "CENTER")
    caption:SetAllPoints()
    button:SetFontString(caption)
    button:SetNormalFontObject(normal)
    button:SetDisabledFontObject(UI.CustomerFont("GameFontDisable"))
    button:SetText(title)
    button:SetPushedTextOffset(0, -1)

    -- Native highlight keeps working when a tooltip sets the mouse scripts.
    local highlight = button:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.10)
    button:SetHighlightTexture(highlight)

    local selected = false
    local function update()
        local color = button:IsEnabled() and (selected and COLOR.open or fill) or COLOR.panel
        button:SetBackdropColor(unpack(color))
    end
    function button:SetSelected(value)
        selected = value
        update()
    end
    button:SetScript("OnEnable", update)
    button:SetScript("OnDisable", update)
    return button
end

UI.Tint = tint

-- The bar's buttons (2.3.0, Wooty Enchanting's UI.Button): flat, white text in
-- the small font Forever's text-size setting scales, a light highlight under
-- the mouse; a primary one is filled with the blue accent. reflowBar sizes them
-- from that font, so they grow with it.
local function barFont() return UI.CustomerFont("GameFontHighlightSmall") end
local function flatButton(parent, title, primary, name, template)
    local b = CreateFrame("Button", name, parent, template or "BackdropTemplate")
    skin(b, primary and primaryFill or COLOR.panel)
    b.text = label(b, barFont(), "CENTER")
    b.text:SetAllPoints()
    b.text:SetText(title)
    local highlight = b:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.10)
    b:SetHighlightTexture(highlight)
    return b
end


-- Measure inherited fonts, never replace their size. Separate probes avoid
-- disturbing visible wrapping or edit focus when a layout is measured again.
local measures, fontListeners = {}, {}
local measureFrame = CreateFrame("Frame", nil, UIParent)
measureFrame:Hide()
local function measure(font, words, width)
    local probe = measures[font]
    if not probe then
        probe = measureFrame:CreateFontString(nil, "OVERLAY", font)
        probe:SetNonSpaceWrap(true)
        measures[font] = probe
    end
    probe:SetWidth(width or 0)
    probe:SetWordWrap(width ~= nil)
    probe:SetText(words or "Ag")
    return math.ceil(probe:GetStringWidth()), math.ceil(probe:GetStringHeight())
end
UI.Measure = measure

-- A button's words in the scaled font, or, while the button can't grow (in
-- combat), in the base font when the scaled one has outgrown it; reflowBar
-- puts the scaled font back after combat.
-- The font a locked button's words will use in a button room high: the
-- scaled one while it fits that height, else the base one (as captionFont).
local function lockedFont(words, room)
    local font = barFont()
    local _, h = measure(font, words)
    return h + 2 > room and "GameFontHighlightSmall" or font
end

local function captionFont(b, locked, base)
    local font = base and "GameFontHighlightSmall" or barFont()
    if locked and not base then
        local w, h = measure(font, b.text:GetText())
        if w + 4 > b:GetWidth() or h + 2 > b:GetHeight() then font = "GameFontHighlightSmall" end
    end
    if b.text.fontName ~= font then
        b.text:SetFontObject(font)
        b.text.fontName = font
    end
end
function UI.OnFontsChanged(fn)
    fontListeners[#fontListeners + 1] = fn
end
local function fontSignature()
    local parts = {}
    for _, font in ipairs({ "GameFontHighlightSmall", "GameFontHighlight", "GameFontNormalSmall", "GameFontNormal",
        "GameFontNormalLarge", "GameFontDisableSmall", "NumberFontNormal", "NumberFontNormalLarge", "ChatFontNormal" }) do
        local w, h = measure(font, "Wooty Portals 0123456789")
        local path, height, flags = measures[font]:GetFont()
        parts[#parts + 1] = tostring(path) .. ":" .. tostring(height) .. ":" .. tostring(flags) .. ":" .. w .. ":" .. h
    end
    for _, font in pairs(customerFonts) do
        if _G[font] then
            local w, h = measure(font, "Wooty Portals 0123456789")
            parts[#parts + 1] = w .. ":" .. h
        end
    end
    return table.concat(parts, ";")
end
local lastFonts, fontElapsed = nil, 0
function UI.CheckFonts()
    local signature = fontSignature()
    if signature == lastFonts then return end
    lastFonts = signature
    for _, fn in ipairs(fontListeners) do fn() end
end
local fontWatch = CreateFrame("Frame", nil, UIParent)
fontWatch:SetScript("OnUpdate", function(_, elapsed)
    fontElapsed = fontElapsed + elapsed
    if fontElapsed >= 0.5 then
        fontElapsed = 0
        UI.CheckFonts() -- also catches another addon's changes to inherited fonts
    end
end)
if EventRegistry and EventRegistry.RegisterCallback then
    EventRegistry:RegisterCallback("TextSizeManager.OnTextScaleUpdated", UI.CheckFonts, UI)
end


---------------------------------------------------------------------------
-- Portal buttons
---------------------------------------------------------------------------
-- A portal button's frame name, which the keys in Bindings.xml click.
function UI.PortalButtonName(key)
    return "WootyPortalsPortal" .. (key:gsub("%s", ""))
end

-- Addon SecureActionButtonTemplate buttons use the player's cast edge.
-- Only announce the city selected on that edge, even if the queue changes
-- between a binding's press and release.
local function afterPortalClick(button, mouseButton, down)
    if portalsLocked then
        if not down then
            ns.Print(UI.DemoOn() and "Demo is on, so the portal buttons don't cast or yell. Click Clear demo to use them."
                or "The demo is cleared; the portal buttons come back after combat.")
        end
        return
    end
    local city = button.city
    if mouseButton == "RightButton" then
        if city and not down then ns.Shop.Announce(city, true) end
        return
    end
    if mouseButton ~= "LeftButton" or (not not down) ~= SecureActionButton_ShouldUseOnKeyDown(button) then return end
    if not city then
        ns.Print("Nobody in your party is waiting for a portal.")
    elseif ns.db.announceOnCast then
        local action = SecureButton_GetModifiedAttribute(button, "type", mouseButton)
        if (action == "spell" or action == "macro") and ns.Shop.CanCast(city) then
            ns.Shop.Announce(city)
        end
    end
end

local function setAttribute(button, key, value)
    if button:GetAttribute(key) ~= value then
        button:SetAttribute(key, value)
    end
end

-- /click is registered in Forever's secure command registry. Its destination
-- is one native raidtarget button shared by every input. A pending marker
-- never suppresses the preceding /cast or the right-click announcement.
local MARK_CLICK = "/click [group] WootyPortalsSelfMarker"
local OPEN_MARK_CLICK = "/click [nocombat,group] WootyPortalsSelfMarker"
local function configurePortal(button, city)
    if portalsLocked then city = nil end -- the demo: the click does nothing
    local marker = ns.db.markSelf and MARK_CLICK
    local spell = city and (city.castName or city.spellName) -- the client's own name for the spell
    setAttribute(button, "type1", city and (marker and "macro" or "spell") or nil)
    setAttribute(button, "spell1", spell or nil)
    setAttribute(button, "macrotext1", city and marker and ("/cast " .. spell .. "\n" .. marker) or nil)
    setAttribute(button, "type2", city and marker and "macro" or nil)
    setAttribute(button, "macrotext2", city and marker or nil)
end

local function createPortalButton(city)
    local button = CreateFrame("Button", UI.PortalButtonName(city.key), bar, "SecureActionButtonTemplate")
    button:SetSize(PORTAL, PORTAL_H)
    button:RegisterForClicks("AnyUp", "AnyDown")
    button.city = city

    local edge = button:CreateTexture(nil, "BACKGROUND")
    edge:SetPoint("TOPLEFT", -1, 1)
    edge:SetPoint("BOTTOMRIGHT", 1, -1)
    edge:SetColorTexture(0, 0, 0, 1)
    button.edge = edge

    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetPoint("TOP", 0, 0)
    icon:SetSize(PORTAL, PORTAL)
    icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    button.icon = icon

    local highlight = button:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.18)

    local cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate")
    cooldown:SetAllPoints(icon)
    if cooldown.SetHideCountdownNumbers then
        cooldown:SetHideCountdownNumbers(true) -- the addon draws its own countdown
    end
    button.cooldown = cooldown

    -- number of waiting customers who want this portal
    local badgeHolder = CreateFrame("Frame", nil, button)
    badgeHolder:SetAllPoints()
    badgeHolder:SetFrameLevel(cooldown:GetFrameLevel() + 2)
    local badge = badgeHolder:CreateFontString(nil, "OVERLAY", "NumberFontNormalLarge")
    badge:SetPoint("BOTTOMRIGHT", -2, 2)
    badge:SetTextColor(0.3, 1, 0.3)
    button.badge = badge

    -- seconds left on an open portal; the border and number warn from 30s down
    local timer = badgeHolder:CreateFontString(nil, "OVERLAY", "NumberFontNormalLarge")
    timer:SetPoint("CENTER", icon, "CENTER", 0, 0)
    button.timer = timer

    -- a brief flash over the icon at 29 and 15 seconds (2.11.0); only colour, so combat doesn't matter
    local flash = badgeHolder:CreateTexture(nil, "ARTWORK")
    flash:SetAllPoints(icon)
    flash:SetColorTexture(1, 1, 1, 1)
    flash:Hide()
    function button.Flash()
        local gone = 0
        flash:SetAlpha(0)
        flash:Show()
        badgeHolder:SetScript("OnUpdate", function(self, elapsed) -- three pulses
            gone = gone + elapsed
            if gone >= 1.2 then
                self:SetScript("OnUpdate", nil)
                flash:Hide()
            else
                flash:SetAlpha(0.7 * math.abs(math.sin(gone / 0.4 * math.pi)))
            end
        end)
    end

    button:SetScript("PostClick", afterPortalClick)

    tooltip(button, function(tip)
        tip:SetText("Portal: " .. city.key, 1, 1, 1)
        tip:AddLine("Left-click: cast" .. (ns.db.announceOnCast and " and announce it" or ""), 0.8, 0.8, 0.8)
        tip:AddLine("Right-click: announce only", 0.8, 0.8, 0.8)
        tip:AddLine("\"" .. ns.Shop.AnnounceText(city, true) .. "\"", 0.6, 0.6, 0.6, true)
        if nextButton and nextButton.city == city then
            tip:AddLine("Most of your customers want this one. Your next-portal key casts it.", 1, 1, 1, true)
        end
        if not ns.DestEnabled(city.key) then
            tip:AddLine("Not accepting requests for this city (see Targeting).", 1, 0.5, 0.3)
        end
    end)

    portalButtons[city.key] = button
    return button
end

-- Creates, shows and positions a button for each portal the character knows.
-- Secure buttons cannot be touched in combat, so that case waits for it to end.
function UI.LayoutPortals()
    if not bar then
        return
    end
    if InCombatLockdown() then
        pendingLayout = true
        return
    end
    pendingLayout = false
    layoutDirty = true

    local shown = 0
    for _, city in ipairs(ns.myPortals or {}) do
        local button = portalButtons[city.key]
        if city.known then
            button = button or createPortalButton(city)
            configurePortal(button, city)
            button.icon:SetTexture(city.icon)
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", bar, "TOPLEFT", 8 + shown * (PORTAL + 6), -(HEADER + 6))
            button:Show()
            shown = shown + 1
        elseif button then
            button:Hide()
        end
    end
    bar.empty:SetShown(shown == 0)
    UI.LearnedConjure()
    UI.CheckEvocation()
    UI.Refresh()
end

-- Evocation (2.11.0): a button at the right end of the portals while you know
-- it, it's ready and your mana is under 20%. Forever keeps mana from add-ons,
-- in or out of combat: then it shows whenever Evocation is ready. A secure
-- button can't come or go in combat, so it catches up afterwards. Its place is
-- kept free on the bar, so nothing moves when it does.
local EVOCATION, LOW_MANA = 12051, 0.2
local evocation
local function knowsEvocation() return ns.SpellKnownByID(EVOCATION) == true end
local function manaLow() -- true, false, or nil when the game won't say
    if not (UnitPower and UnitPowerMax) then return nil end
    local ok, mana = pcall(UnitPower, "player", 0)
    local fine, most = pcall(UnitPowerMax, "player", 0)
    if not (ok and fine) or ns.IsSecret(mana, most) or type(mana) ~= "number" or type(most) ~= "number" or most <= 0 then return nil end
    return mana / most < LOW_MANA
end

function UI.CheckEvocation()
    if not bar or InCombatLockdown() then return end
    local ready = knowsEvocation() and ns.Shop.SpellReady(EVOCATION)
    if ready == nil then return end -- can't say right now: as it was
    local show = ready and manaLow() ~= false
    if not evocation then
        if not show then return end
        evocation = CreateFrame("Button", "WootyPortalsEvocation", bar, "SecureActionButtonTemplate")
        evocation:RegisterForClicks("AnyUp", "AnyDown")
        evocation:SetAttribute("type1", "spell")
        evocation:SetAttribute("spell1", EVOCATION)
        local edge = evocation:CreateTexture(nil, "BACKGROUND")
        edge:SetPoint("TOPLEFT", -1, 1)
        edge:SetPoint("BOTTOMRIGHT", 1, -1)
        edge:SetColorTexture(COLOR.accent[1], COLOR.accent[2], COLOR.accent[3], 1)
        local icon = evocation:CreateTexture(nil, "ARTWORK")
        icon:SetAllPoints()
        icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
        icon:SetTexture(ns.SpellTexture(EVOCATION) or "Interface\\Icons\\Spell_Nature_Purge")
        local highlight = evocation:CreateTexture(nil, "HIGHLIGHT")
        highlight:SetAllPoints()
        highlight:SetColorTexture(1, 1, 1, 0.18)
        tooltip(evocation, function(tip)
            local name = ns.SpellName(EVOCATION)
            tip:SetText(not ns.IsSecret(name) and name or "Evocation", 1, 1, 1)
            tip:AddLine("Left-click: cast", 0.8, 0.8, 0.8)
            tip:AddLine(manaLow() == nil and "Here whenever it's ready: the game doesn't let add-ons see your mana." or "Your mana is under 20%.", 0.6, 0.6, 0.6, true)
        end)
        evocation:Hide()
        layoutDirty = true
        reflowBar()
    end
    if evocation:IsShown() ~= show then evocation:SetShown(show) end
end

-- Runs every second: counts each open portal down on its button.
function UI.PortalTimers()
    UI.CheckEvocation()
    for key, button in pairs(portalButtons) do
        local left = math.ceil(ns.Shop.PortalLeft(key))
        if left <= 0 then
            if button.closing ~= nil then
                button.closing = nil
                button.timer:SetText("")
                UI.Refresh() -- puts the normal border back
            end
        else
            button.timer:SetText(left)
            -- once each per portal; one first seen later than that (you were away) isn't flashed for it
            if left > 29 then button.flashed = nil end
            for _, at in ipairs({ 29, 15 }) do
                if left <= at and left > at - 3 and (button.flashed or 60) > at then
                    button.flashed = at
                    button.Flash()
                end
            end
            local closing = left <= 30
            if closing then
                button.timer:SetTextColor(1, left <= 10 and 0.2 or 0.55, 0.1)
                button.edge:SetColorTexture(1, left <= 10 and 0.2 or 0.55, 0.1, 1)
            else
                button.timer:SetTextColor(1, 1, 1)
            end
            button.closing = closing
        end
    end
end

function UI.PortalCast(key)
    local button = portalButtons[key]
    if button then
        button.cooldown:SetCooldown(GetTime(), 60)
    end
    UI.PortalTimers()
    UI.Refresh()
end

---------------------------------------------------------------------------
-- Key bindings (Bindings.xml, which the game loads by name). The next-portal
-- key clicks WootyPortalsNext, a hidden secure button that casts the portal
-- most joined customers are waiting for (UI.Refresh picks it). Its spell can
-- only change out of combat; a change in combat waits for UI.AfterCombat.
---------------------------------------------------------------------------
local nextWanted -- the city key it should cast, or nil with nobody waiting

local function applyNext()
    if InCombatLockdown() then
        return
    end
    if not nextButton then
        nextButton = CreateFrame("Button", "WootyPortalsNext", UIParent, "SecureActionButtonTemplate")
        nextButton:RegisterForClicks("AnyUp", "AnyDown")
        nextButton:Hide()
        nextButton:SetScript("PostClick", afterPortalClick)
    end
    local city = nextWanted and ns.CityByKey[nextWanted]
    nextButton.city = city
    configurePortal(nextButton, city)
end

-- The AD button's click, and the advert key on its press (a key's release,
-- keystate "up", does nothing; a click passes no keystate).
function UI.Advertise(keystate)
    if ns.customerMode ~= false or keystate == "up" then
        return
    end
    ns.Channel.OnClick()
    ns.Shop.Advertise()
end

-- Names in the game's key binding screen. The list is fixed, so it has both
-- factions' cities; a key for a portal this character can't cast does nothing.
BINDING_HEADER_WOOTYPORTALS = "Wooty Portals"
_G["BINDING_NAME_CLICK WootyPortalsNext:LeftButton"] = "Portal most customers are waiting for"
BINDING_NAME_WOOTYPORTALS_AD = "Post the channel advert"
for _, city in ipairs(ns.CITIES) do
    if not city.later then
        _G["BINDING_NAME_CLICK " .. UI.PortalButtonName(city.key) .. ":LeftButton"] = "Portal: " .. city.key
    end
end

---------------------------------------------------------------------------
-- Customer rows
---------------------------------------------------------------------------
-- The cities menu (2.8.0): a left-click on a row's destination opens it beside
-- the row, a click on a city sets it. Plain buttons, so it works in combat.
local cityMenu
local function cityMenuButton(index)
    local b = cityMenu.buttons[index]
    if not b then
        b = flatButton(cityMenu, "")
        b:SetScript("OnClick", function(self)
            local entry = UI.CityMenuEntry()
            cityMenu:Hide()
            if entry and self.prepaid then ns.Options.Prepaid(entry) return end
            if entry and ns.DestEnabled(self.key) then ns.Shop.SetDestination(entry, self.key) end
        end)
        cityMenu.buttons[index] = b
    end
    return b
end

-- Whose menu is up, if they're still on the bar: from the waiting list or a
-- short reply's row, their entry moves on to a ticket.
function UI.CityMenuEntry()
    if not (cityMenu and cityMenu:IsShown()) then return nil end
    local entry = cityMenu.entry
    while entry.movedTo do entry = entry.movedTo end
    for _, row in ipairs(rows) do
        if row.ticket == entry and ns.Shop.CanSetDestination(entry) then return entry end
    end
end

local function openCityMenu(row)
    local entry = row.ticket
    local again = UI.CityMenuEntry() == entry
    if cityMenu then cityMenu:Hide() end
    if again or not ns.Shop.CanSetDestination(entry) then return end
    local keys = {}
    for _, city in ipairs(ns.myPortals or {}) do
        if ns.DestEnabled(city.key) then keys[#keys + 1] = city.key end
    end
    local prepaid = entry.joined and (ns.Shop.Prepaid(entry) and "Prepaid details" or "Mark as prepaid") or nil -- the last one (2.10.0)
    if #keys == 0 and not prepaid then
        ns.Print("You have no portals ticked for sale. See Settings > Targeting.")
        return
    end
    if not cityMenu then
        cityMenu = CreateFrame("Frame", "WootyPortalsCityMenu", UIParent, "BackdropTemplate")
        cityMenu:SetFrameStrata("DIALOG")
        cityMenu:SetClampedToScreen(true)
        cityMenu:EnableMouse(true)
        skin(cityMenu, COLOR.bg)
        cityMenu.title = label(cityMenu, "GameFontNormalSmall")
        cityMenu.title:SetPoint("TOPLEFT", 8, -7)
        cityMenu.buttons = {}
        tinsert(UISpecialFrames, "WootyPortalsCityMenu") -- Escape closes it
        pcall(cityMenu.RegisterEvent, cityMenu, "GLOBAL_MOUSE_DOWN") -- and so does a click elsewhere
        cityMenu:SetScript("OnEvent", function(self)
            local at = self.at
            if self:IsShown() and not self:IsMouseOver() and not (at and at:IsMouseOver()) then self:Hide() end
        end)
    end
    cityMenu.entry, cityMenu.at = entry, row.dest
    cityMenu.title:SetText(entry.name)
    local titleW, titleH = measure("GameFontNormalSmall", entry.name)
    local width, height = titleW, 20
    for _, key in ipairs(keys) do
        local w, h = measure(barFont(), key)
        width, height = math.max(width, w + 14), math.max(height, h + 8)
    end
    if prepaid then
        local w, h = measure(barFont(), prepaid)
        width, height = math.max(width, w + 14), math.max(height, h + 8)
        keys[#keys + 1] = prepaid
    end
    for index, key in ipairs(keys) do
        local b = cityMenuButton(index)
        b.prepaid = prepaid ~= nil and index == #keys
        b.key = not b.prepaid and key or nil
        b.text:SetText(key)
        b.text:SetTextColor(unpack(key == entry.dest and COLOR.accent or { 1, 1, 1 }))
        b:SetSize(width, height)
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", 8, -(titleH + 12 + (index - 1) * (height + 2)))
        b:Show()
    end
    for index = #keys + 1, #cityMenu.buttons do cityMenu.buttons[index]:Hide() end
    cityMenu:SetScale(bar:GetScale())
    cityMenu:SetSize(width + 16, titleH + 18 + #keys * (height + 2))
    cityMenu:ClearAllPoints()
    cityMenu:SetPoint("TOPLEFT", row.dest, "BOTTOMLEFT", 0, 0)
    cityMenu:Show()
end

-- A row's tooltip: who they are and where they stand. False with nobody on it.
local function rowTip(tip, ticket)
    if not ticket then
        return false
    end
    tip:SetText(ticket.name, 1, 1, 1)
    if ticket.demo then
        tip:AddLine("A sample customer (/wooty demo). Nothing is sent, invited or traded. Click x or Clear demo to clear them.", 0.41, 0.80, 0.94, true)
        return true
    end
    if ticket.message then
        tip:AddLine("\"" .. ticket.message .. "\"", 0.8, 0.8, 0.8, true)
    end
    tip:AddLine("Came from: " .. (ticket.src == "MANUAL" and "your own invite" or ticket.src == "JOIN" and "a request to join your group"
        or ticket.src == "BACK" and "their invite while you were in a group" or (ticket.src or "?")), 0.6, 0.6, 0.6)
    if ticket.queued then
        tip:AddLine("On the waiting list: invited as soon as a spot opens", 0.7, 0.55, 1, true)
    elseif ticket.orderOnly then
        tip:AddLine("Food and water only: they weren't invited", 0.95, 0.95, 0.5, true)
    elseif ticket.whereOnly then
        tip:AddLine("Didn't say where they are, so they weren't invited. Click /who to check.", 1, 0.5, 0.25, true)
    elseif ticket.pstOnly then
        tip:AddLine("A short reply to your advert or yell. Click Invite to invite them.", 0.5, 0.9, 0.6, true)
    end
    if ticket.order and ns.db.orders then
        tip:AddLine("Wants " .. ns.Shop.OrderText(ticket.order), 0.95, 0.95, 0.5)
    end
    local pass = ns.Shop.Prepaid(ticket)
    if pass then
        tip:AddLine("Prepaid " .. ns.Shop.PassEnds(pass) .. (ns.Shop.PassRuns(pass) and "" or " (ended, but this ride is still covered)")
            .. ". " .. ns.Shop.PassUsed(pass) .. " used.", 0.41, 0.80, 0.94, true)
    end
    local rides = ns.Shop.FreeRideText(ticket.name, ticket)
    if rides then
        tip:AddLine(rides, 1, 0.5, 0.3)
    end
    if ticket.paid > 0 then
        tip:AddLine("Tipped " .. ns.Money(ticket.paid), 1, 0.82, 0)
    end
    if ticket.place then
        tip:AddLine("Currently in " .. ticket.place, 1, 0.5, 0.3)
    end
    return true
end

-- A row's background: the panel, or the hover colour under the mouse, at the
-- rows' share of the bar's opacity.
local function rowColor(row)
    local c = row.hovered and COLOR.hover or COLOR.panel
    row:SetBackdropColor(c[1], c[2], c[3], rowAlpha())
end

-- The hover highlight (2.3.0): the row lights while the mouse is on it or on
-- one of its buttons. Hooked after the tooltip, which sets the same scripts.
local function hoverRow(row, frame)
    frame:HookScript("OnEnter", function()
        row.hovered = true
        rowColor(row)
    end)
    frame:HookScript("OnLeave", function()
        row.hovered = nil
        rowColor(row)
    end)
end

-- Where row index starts under the list's top, with every row ROW high.
local function rowTop(index)
    return LIST_TOP + HEAD_H + HEAD_GAP + (index - 1) * (ROW + ROW_GAP)
end

-- Rows can move between a press and its release (one above expires, say), so a
-- click counts only for whoever was there when that mouse button went down.
-- Each button has its own press: a second one can't point the first elsewhere.
local function goodsButton(ticket) -- what their food and water button is: "water" (2.11.0), "order" or nil
    return ticket and (ns.Shop.WaterButton(ticket) and "water" or ticket.order and "order") or nil
end
local function watchPress(button, row)
    button.presses = {}
    button:SetScript("OnMouseDown", function(self, mouseButton)
        self.presses[mouseButton or "LeftButton"] = { entry = row.ticket, ask = ns.Pst.AskState(row.ticket) == "send",
            quick = select(2, ns.Pst.QuickState(row.ticket)), goods = goodsButton(row.ticket) }
    end)
end
-- Whether it's still them, whether a right-click could have asked them then, what one on their
-- status would have sent, and what their food and water button was.
-- A click with no press (a gamepad add-on's) has only its own moment to go by.
local function samePress(button, row, mouseButton)
    local press = button.presses[mouseButton or "LeftButton"]
    button.presses[mouseButton or "LeftButton"] = nil
    if not press then return true, true, (select(2, ns.Pst.QuickState(row.ticket))), goodsButton(row.ticket) end
    local pressed = press.entry
    while pressed and pressed.movedTo do pressed = pressed.movedTo end
    return pressed == row.ticket, press.ask, press.quick, press.goods
end

-- The destination tooltip's line for a right-click, from the click's own check; nil where it does nothing.
local ASK_WHY = { asked = "you just asked them", blocked = "they're on your block list", empty = "your \"Where to?\" whisper is empty",
                  locked = "the game has locked chat for now", paused = "your shop isn't taking new customers right now", gone = "their row is about to go" }
local function askLine(ticket)
    local state, text = ns.Pst.AskState(ticket)
    if state == "send" then return "Right-click: whisper them \"" .. text .. "\"" end
    return state and "Right-click: nothing, " .. ASK_WHY[state] or nil
end

-- The status tooltip's line for a right-click (2.11.0), the same way.
local QUICK_WHY = { asked = "you just sent them that", blocked = "they're on your block list", empty = "that quick message is empty",
                    locked = "the game has locked chat for now" }
local function quickLine(ticket)
    if not ticket or ticket.demo then return nil end
    local state, text = ns.Pst.QuickState(ticket)
    if state == "send" then return "Right-click: whisper them \"" .. text .. "\"" end
    return "Right-click: nothing, " .. (QUICK_WHY[state] or "no quick message fits this status")
end

local function createRow(index)
    local row = CreateFrame("Frame", nil, ticketFrame, "BackdropTemplate")
    row:SetSize(WIDTH - LIST_INSET * 2, ROW)
    row:SetPoint("TOPLEFT", LIST_INSET, -rowTop(index))
    skin(row, COLOR.panel)
    rowColor(row)
    row:EnableMouse(true)

    row.name = label(row, "GameFontNormalSmall")
    row.name:SetPoint("LEFT", TEXT_INSET, 0)
    row.name:SetWidth(78)
    row.name:SetWordWrap(true)
    row.name:SetNonSpaceWrap(true)

    local dest = CreateFrame("Button", nil, row)
    dest:SetPoint("LEFT", 90, 0)
    dest:SetSize(82, ROW)
    dest.text = label(dest, "GameFontHighlightSmall")
    dest.text:SetAllPoints()
    dest:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    watchPress(dest, row)
    dest:SetScript("OnClick", function(_, mouseButton)
        local same, could = samePress(dest, row, mouseButton)
        if not same then
            return
        elseif mouseButton ~= "RightButton" then
            openCityMenu(row)
        elseif row.ticket then
            ns.Pst.AskWhere(row.ticket, could)
        end
        retip(dest)
    end)
    tooltip(dest, function(tip)
        local ticket = row.ticket
        if not ticket then
            return
        elseif ticket.call then
            tip:SetText("The caller requested " .. ticket.dest, 1, 1, 1)
        elseif ticket.orderOnly then
            tip:SetText("Food and water only: they didn't ask for a portal", 1, 1, 1)
        elseif ticket.whereOnly then
            tip:SetText("Click /who first: the destination can't be changed on this row", 1, 1, 1)
        elseif ticket.demo then
            tip:SetText("A sample row: clicks do nothing here", 1, 1, 1)
        else
            tip:SetText(ns.Shop.GoodsOnly(ticket) and "Food and water only, so far. Left-click if they want a portal too." or "Left-click: choose their city", 1, 1, 1)
            local line = askLine(ticket)
            if line then tip:AddLine(line, 1, 1, 1, true) end
            if ticket.joined then tip:AddLine("The menu can also mark them as prepaid.", 0.8, 0.8, 0.8, true) end
        end
        dest.says = askLine(ticket)
    end)
    -- while the cursor rests on it: a block, a chat lock or new words change what it says
    local waited = 0
    dest:SetScript("OnUpdate", function(self, elapsed)
        waited = waited + elapsed
        if waited < 0.25 then return end
        waited = 0
        if GameTooltip.IsOwned and GameTooltip:IsOwned(self) and askLine(row.ticket) ~= self.says then retip(self) end
    end)
    dest.text:SetWordWrap(true)
    dest.text:SetNonSpaceWrap(true)
    row.dest = dest

    -- the status as a coloured tag (2.3.0): its words, on a dark shade of
    -- their colour with a mid edge, hugging the words (positionRow sizes them)
    row.status = label(row, "GameFontHighlightSmall", "RIGHT")
    row.status:SetPoint("RIGHT", -24, 0)
    row.status:SetWidth(66)
    row.status:SetWordWrap(true)
    row.status:SetNonSpaceWrap(true)
    row.tagEdge = row:CreateTexture(nil, "BORDER")
    row.tagEdge:SetPoint("TOPLEFT", row.status, "TOPLEFT", -TAG_PAD, 3)
    row.tagEdge:SetPoint("BOTTOMRIGHT", row.status, "BOTTOMRIGHT", TAG_PAD, -3)
    row.tag = row:CreateTexture(nil, "ARTWORK")
    row.tag:SetPoint("TOPLEFT", row.tagEdge, "TOPLEFT", 1, -1)
    row.tag:SetPoint("BOTTOMRIGHT", row.tagEdge, "BOTTOMRIGHT", -1, 1)

    -- the tag takes clicks (2.11.0): a button over it, with the row's own tooltip
    local state = CreateFrame("Button", nil, row)
    state:SetPoint("TOPLEFT", row.tagEdge, "TOPLEFT", 0, 0)
    state:SetPoint("BOTTOMRIGHT", row.tagEdge, "BOTTOMRIGHT", 0, 0)
    state:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    watchPress(state, row)
    state:SetScript("OnClick", function(_, mouseButton)
        local same, _, words = samePress(state, row, mouseButton)
        if GameTooltip.IsOwned and GameTooltip:IsOwned(state) and state.says ~= quickLine(row.ticket) then words = nil end -- not what it's showing
        if same and row.ticket and mouseButton == "RightButton" then ns.Pst.QuickSend(row.ticket, words) end
        retip(state)
    end)
    tooltip(state, function(tip)
        rowTip(tip, row.ticket)
        state.says = quickLine(row.ticket)
        if state.says then tip:AddLine(state.says, 1, 1, 1, true) end
    end)
    -- while the cursor rests on it: they arrive, a portal opens, 10 seconds pass
    local stateWaited = 0
    state:SetScript("OnUpdate", function(self, elapsed)
        stateWaited = stateWaited + elapsed
        if stateWaited < 0.25 then return end
        stateWaited = 0
        if GameTooltip.IsOwned and GameTooltip:IsOwned(self) and quickLine(row.ticket) ~= self.says then retip(self) end
    end)
    -- "sent" for a moment over the status, whose words keep their place under it
    row.sent = label(state, "GameFontHighlightSmall", "CENTER")
    row.sent:SetPoint("CENTER", 0, 0)
    row.sent:SetText("sent")
    row.sent:SetTextColor(0.25, 1, 0.25)
    row.sent:Hide()
    row.state = state

    local remove = flatButton(row, "x")
    remove:SetSize(18, 18)
    remove:SetPoint("RIGHT", -4, 0)
    remove.text:SetTextColor(1, 0.45, 0.45)
    watchPress(remove, row)
    remove:SetScript("OnClick", function(_, mouseButton)
        if not samePress(remove, row, mouseButton) then return end
        local ticket = row.ticket
        if ticket and ticket.demo then
            UI.Demo(false) -- a sample row: just clears the demo, never blocks anyone
        elseif ticket then
            if IsShiftKeyDown and IsShiftKeyDown() then -- shift-click: block them, then the usual x
                ns.Shop.Block(ticket.name, "blocked from the row")
            end
            ns.Shop.Remove(ticket)
        end
    end)
    row.remove = remove
    -- a food and water order: a few letters ("2 W") left of the x. A click opens
    -- a trade with them; while it's open the button says "Fill" and a second
    -- click puts the stacks in
    local fill = flatButton(row, "", true)
    fill:SetSize(FILL_W, 16)
    fill:SetPoint("RIGHT", -25, 0)
    watchPress(fill, row)
    fill:SetScript("OnClick", function(_, mouseButton)
        local same, _, _, goods = samePress(fill, row, mouseButton)
        if not same or fill.invitedAt and GetTime() - fill.invitedAt < 0.4 then
            return -- or a double-click on Invite: this row may be someone else's by the second one
        elseif row.ticket and row.ticket.demo then
            return -- a sample row: nothing to do
        elseif row.ticket and row.ticket.whereOnly then
            ns.Shop.WhereWho(row.ticket) -- the click itself sends the /who
        elseif row.ticket and row.ticket.pstOnly then
            fill.invitedAt = GetTime()
            ns.Shop.InvitePst(row.ticket)
        elseif row.ticket and goods ~= goodsButton(row.ticket) then
            retip(fill) -- an order came or was filled during the click: the button is another one now
        elseif row.ticket then
            ns.Shop.FillOrder(ns.Shop.WaterButton(row.ticket) or row.ticket)
            retip(fill)
        end
    end)
    tooltip(fill, function(tip)
        if row.ticket and row.ticket.whereOnly then
            tip:SetText("Where are they? (/who)", 1, 1, 1)
            tip:AddLine("Runs /who on them. In your town: invited as usual. Somewhere else: the row goes. No answer: skipped, as without this option.", 0.8, 0.8, 0.8, true)
            return
        end
        if row.ticket and row.ticket.pstOnly then
            tip:SetText("Invite them", 1, 1, 1)
            tip:AddLine("With no room they go on the waiting list. The row goes after 3 minutes.", 0.8, 0.8, 0.8, true)
            return
        end
        local entry = ns.Shop.WaterButton(row.ticket) or row.ticket
        if not (entry and entry.order) then
            return
        end
        for index, line in ipairs(ns.Shop.OrderTooltip(entry)) do
            if index == 1 then
                tip:SetText(line[1], 1, 1, 1)
            else
                tip:AddLine(line[1], line[2], line[3], line[4], true)
            end
        end
    end)
    fill:Hide()
    row.fill = fill

    tooltip(remove, function(tip)
        local ticket = row.ticket
        tip:SetText(ticket and ticket.queued and "Take them off the waiting list"
            or ticket and ticket.orderOnly and "Drop their order"
            or ticket and ticket.whereOnly and "Drop this request"
            or ticket and ticket.pstOnly and "Drop this row" or "Remove from the party", 1, 1, 1)
        tip:AddLine("Shift-click: block them too, so they're never invited again", 0.8, 0.8, 0.8, true)
    end)

    tooltip(row, function(tip)
        rowTip(tip, row.ticket)
    end)
    for _, frame in ipairs({ row, dest, state, remove, fill }) do hoverRow(row, frame) end

    rows[index] = row
    return row
end

-- A row's status: its words and the STATUS colour they're tagged in.
local function ticketStatus(ticket)
    local text, kind = "joined", "joined"
    if ticket.whereOnly then
        text, kind = not ticket.demo and ns.Shop.WhoPending(ticket) and "asking..." or "where?", "where"
    elseif ticket.pstOnly then
        text, kind = "replied", "replied"
    elseif ticket.queued then
        local _, place = ns.Shop.Queued(ticket.name)
        text, kind = "waiting " .. (place or "?"), "waiting"
    elseif ticket.orderOnly then -- food and water, no portal
        text, kind = "order", "order"
    elseif ticket.travelled then
        text, kind = "gone", "gone"
    elseif ticket.paid > 0 then
        text, kind = ns.Money(ticket.paid), "paid"
    elseif ticket.busy and ticket.busy.on then -- invited while in someone else's group; tried again for a while
        text, kind = "in a group", "busy"
    elseif not ticket.joined then
        text, kind = "invited", "invited"
    elseif ticket.place then
        text, kind = ticket.place, "place"
    elseif ticket.seenNear then
        text, kind = "here", "here"
    end
    local c = STATUS[kind]
    return text, c[1], c[2], c[3]
end

-- The "Going to" column. Someone here for food or water only (2.8.2) shows what
-- they ordered, until it's filled or they ask for a portal too (Shop.GoodsOnly).
local function goingTo(ticket)
    if ticket.dest and not ticket.orderOnly then return ticket.dest end
    if ticket.orderOnly or not ns.Shop.GoodsOnly(ticket) then
        return ticket.orderOnly and "|cff808080no portal|r" or ns.Pst.JustAsked(ticket) and "|cff40ff40sent|r" or "|cffff8040where to?|r"
    elseif ns.db.orders and ticket.order then
        local order = ticket.order
        return "|cfff2f280" .. (order.water and order.food and ns.Shop.OrderShort(order)
            or order.water and order.water .. " water" or (order.food or 0) .. " food") .. "|r"
    end
    return "|cff808080no portal|r"
end

-- Demo mode (2.2.0, idea from Khromium): sample rows that only the bar
-- reads. They are never in ns.tickets, the waiting list, orders or where?
-- rows, so the shop's timer, invites, whispers, trades, stats and WootyNet
-- never see them, and every action on a row ignores entry.demo
-- (Shop.ActionName gives them no name, so the secure name buttons stay clear).
local demoRows
local function realRows()
    return next(ns.tickets) or ns.queue[1] or next(ns.orders) or next(ns.held) or next(ns.Pst.rows)
end

function UI.DemoOn()
    return demoRows ~= nil
end

local function sortedTickets()
    local list = {}
    for _, ticket in pairs(ns.tickets) do
        list[#list + 1] = ticket
    end
    table.sort(list, function(a, b)
        if a.joined ~= b.joined then
            return a.joined
        end
        if a.created ~= b.created then
            return a.created < b.created
        end
        return a.name < b.name
    end)
    return list
end

-- Every row, top to bottom: customers, the waiting list in order, then food
-- and water orders from anyone else, oldest first.
local function rowEntries()
    local list = sortedTickets()
    for _, entry in ipairs(ns.queue) do
        list[#list + 1] = entry
    end
    if ns.db.orders then
        local orders = {}
        for _, entry in pairs(ns.orders) do
            orders[#orders + 1] = entry
        end
        table.sort(orders, function(a, b)
            if a.created ~= b.created then
                return a.created < b.created
            end
            return a.name < b.name
        end)
        for _, entry in ipairs(orders) do
            list[#list + 1] = entry
        end
    end
    local held = {} -- where? rows (2.2.0), oldest first
    for _, entry in pairs(ns.held) do
        held[#held + 1] = entry
    end
    table.sort(held, function(a, b)
        if a.created ~= b.created then
            return a.created < b.created
        end
        return a.name < b.name
    end)
    for _, entry in ipairs(held) do
        list[#list + 1] = entry
    end
    for _, entry in ipairs(ns.Pst.List()) do -- short replies to your advert (2.8.0)
        list[#list + 1] = entry
    end
    for _, entry in ipairs(demoRows or {}) do
        list[#list + 1] = entry
    end
    return list
end

-- Shift held, without Ctrl or Alt.
local function onlyShift()
    return IsShiftKeyDown and IsShiftKeyDown() and not (IsControlKeyDown and IsControlKeyDown()) and not (IsAltKeyDown and IsAltKeyDown()) or false
end

---------------------------------------------------------------------------
-- Supplies: Food and Water buttons on the bar (with totals) that open a
-- menu listing every rank and how many you're carrying, plus a rune count.
---------------------------------------------------------------------------
local SLOT_W, SLOT_H, PER_LINE = 36, 42, 7
local supply = {} -- food / water buttons, the rune label
local menu, menuKind
local menuSlots = {}

local function supplyItems(kind)
    local list, total = {}, 0
    for _, item in ipairs(ns.Shop.ScanGoods(true)) do
        if item.kind == kind and item.rank then -- conjured ranks only
            list[#list + 1] = item
            total = total + item.count
        end
    end
    return list, total
end

local function menuSlot(index)
    local slot = menuSlots[index]
    if slot or InCombatLockdown() then
        return slot -- secure buttons can't be made mid-fight
    end
    slot = CreateFrame("Button", nil, menu, "SecureActionButtonTemplate")
    slot:SetSize(SLOT_W, SLOT_H)
    slot:SetPoint("TOPLEFT", 6 + ((index - 1) % PER_LINE) * SLOT_W, -(5 + math.floor((index - 1) / PER_LINE) * SLOT_H))
    slot:RegisterForClicks("AnyUp", "AnyDown")
    slot.icon = slot:CreateTexture(nil, "ARTWORK")
    slot.icon:SetSize(26, 26)
    slot.icon:SetPoint("TOP", 0, 0)
    slot.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    local highlight = slot:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints(slot.icon)
    highlight:SetColorTexture(1, 1, 1, 0.2)
    -- how many, on the icon like a bag stack; the level needed to use it underneath
    slot.count = slot:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
    slot.count:SetPoint("BOTTOMRIGHT", slot.icon, "BOTTOMRIGHT", 1, 0)
    slot.level = label(slot, "GameFontNormalSmall", "CENTER")
    slot.level:SetPoint("BOTTOM", 0, 2)
    slot.level:SetWidth(SLOT_W)
    slot:SetScript("PostClick", function(self, mouseButton, down)
        if mouseButton == "RightButton" and not down and self.item then
            ns.Shop.TradeItem(self.item.itemID)
        end
    end)
    tooltip(slot, function(tip)
        local item = slot.item
        if not item then
            return
        end
        tip:SetText(item.name, 1, 1, 1)
        tip:AddLine("Level " .. (item.level or "?") .. " " .. item.kind .. ", " .. item.count .. " in your bags", 0.8,
            0.8, 0.8)
        if slot.canConjure then
            tip:AddLine("Left-click: conjure", 0.8, 0.8, 0.8)
        elseif item.spellID then
            tip:AddLine("You haven't learned this rank.", 1, 0.5, 0.3)
        end
        if item.count > 0 then
            tip:AddLine("Right-click: add a stack to the open trade, or open one with your target first", 0.8, 0.8, 0.8,
                true)
        end
    end)
    menuSlots[index] = slot
    return slot
end

-- The customer list hangs under the supply bar while that is open. Out of
-- combat only (the menu can't open or close in it), as are its names.
local function placeTickets()
    if ticketFrame then
        ticketFrame:ClearAllPoints()
        ticketFrame:SetPoint("TOPLEFT", (menu and menu:IsShown()) and menu or bar, "BOTTOMLEFT", 0, -2)
        applyNames() -- they hang the same way
        if layoutCalls then layoutCalls() end -- and calls hanging below them move
    end
    for kind, button in pairs(supply) do
        if button.SetBackdropBorderColor then
            if menu and menu:IsShown() and menuKind == kind then
                button:SetBackdropBorderColor(COLOR.accent[1], COLOR.accent[2], COLOR.accent[3], 1)
            else
                button:SetBackdropBorderColor(unpack(COLOR.edge))
            end
        end
    end
end

local function fillMenu()
    local locked = InCombatLockdown() -- in combat only the numbers can change
    local list = supplyItems(menuKind)
    for index, item in ipairs(list) do
        local slot = menuSlot(index)
        if slot then
            local none = item.count == 0
            slot.item = item
            slot.icon:SetTexture(item.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
            slot.icon:SetDesaturated(none)
            slot.icon:SetAlpha(none and 0.4 or 1)
            slot.count:SetText(none and "" or item.count)
            slot.level:SetText("Lv " .. (item.level or "?"))
            if none then
                slot.level:SetTextColor(0.5, 0.5, 0.5)
            else
                slot.level:SetTextColor(unpack(COLOR.gold))
            end
            if not locked then
                local spell = ns.Shop.ConjureSpell(item)
                slot.canConjure = spell ~= nil
                slot:SetAttribute("type1", spell and "spell" or nil)
                slot:SetAttribute("spell1", spell)
                slot:Show()
            end
        end
    end
    if not locked then
        for index = #list + 1, #menuSlots do
            menuSlots[index]:Hide()
        end
        local _, levelH = measure("GameFontNormalSmall")
        local _, countH = measure("NumberFontNormal")
        SLOT_W, SLOT_H = 36, math.max(42, math.max(26, countH + 4) + levelH + 8)
        for index = 1, #list do
            local slot = menuSlots[index]
            SLOT_W = math.max(SLOT_W, measure("GameFontNormalSmall", slot.level:GetText()) + 8,
                measure("NumberFontNormal", slot.count:GetText()) + 8)
        end
        local columns = math.max(1, math.min(PER_LINE, math.floor((WIDTH - 12) / SLOT_W)))
        for index = 1, #list do
            local slot = menuSlots[index]
            slot:ClearAllPoints()
            slot:SetPoint("TOPLEFT", 6 + ((index - 1) % columns) * SLOT_W,
                -(5 + math.floor((index - 1) / columns) * SLOT_H))
            slot:SetSize(SLOT_W, SLOT_H)
            slot.icon:SetSize(math.max(26, SLOT_W - 8), math.max(26, SLOT_H - levelH - 8))
            slot.level:SetWidth(SLOT_W - 4)
        end
        menu:SetWidth(WIDTH)
        menu:SetHeight(10 + math.max(1, math.ceil(#list / columns)) * SLOT_H)
    end
end

local function toggleMenu(kind)
    if InCombatLockdown() then
        ns.Print("The food and water bar can't open or close in combat.")
        return
    end
    if not menu then
        menu = CreateFrame("Frame", "WootyPortalsSupply", UIParent, "BackdropTemplate")
        menu:SetWidth(WIDTH)
        menu:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -2)
        menu:SetFrameStrata("MEDIUM")
        skin(menu, COLOR.bg)
        menu:Hide()
    end
    if menu:IsShown() and menuKind == kind then
        menu:Hide()
    else
        menuKind = kind
        menu:SetScale(bar:GetScale())
        fillMenu()
        menu:Show()
    end
    placeTickets()
    if reflowBar(true) then applyNames() end -- the menu takes room from the list
end

local function createSupplyButton(kind, title, x)
    local button = flatButton(bar, title)
    button:SetSize(SUPPLY_W, SUPPLY_H)
    button:SetPoint("TOPLEFT", bar, "TOPLEFT", x, -(HEADER + PORTAL_H + 12))
    button.title = title
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:SetScript("OnClick", function(_, mouseButton)
        if mouseButton ~= "RightButton" then
            toggleMenu(kind)
        else
            ns.Shop.AnnounceSupply(kind)
        end
    end)
    tooltip(button, function(tip)
        tip:SetText(title .. " in your bags", 1, 1, 1)
        tip:AddLine("Left-click: see every rank and how many you have", 0.8, 0.8, 0.8, true)
        tip:AddLine("Shift + left-click: conjure the best " .. kind .. " you know", 0.8, 0.8, 0.8, true)
        tip:AddLine("Right-click: announce the " .. kind .. " you have for sale", 0.8, 0.8, 0.8, true)
        local text, why = ns.Shop.SupplyNow(kind)
        button.says = (text or "") .. "|" .. (why or "")
        if text then tip:AddLine("\"" .. text .. "\"", 0.6, 0.6, 0.6, true) end
        if why then tip:AddLine(why, 1, 0.5, 0.3, true) end
    end)
    -- while the cursor rests on it: a new area, On call, a ride or the demo changes what it says
    local waited = 0
    button:SetScript("OnUpdate", function(self, elapsed)
        waited = waited + elapsed
        if waited < 0.25 then return end
        waited = 0
        if GameTooltip.IsOwned and GameTooltip:IsOwned(self) then
            local text, why = ns.Shop.SupplyNow(kind)
            if (text or "") .. "|" .. (why or "") ~= self.says then retip(self) end
        end
    end)
    return button
end

-- Shift + left-click on Food or Water conjures the best rank you know
-- (2.11.0). Only a secure button can cast, so one lies over each; every other
-- click it gets goes on to the button under it. The spell is set out of
-- combat and stays for the fight. Made out of combat: until then (a bar built
-- mid-fight) the plain button is there on its own.
local conjure = {} -- [kind] = the button over it
local function setConjure()
    if not supply.food or InCombatLockdown() then return end
    for kind, name in pairs({ food = "WootyPortalsConjureFood", water = "WootyPortalsConjureWater" }) do
        local button, under = conjure[kind], supply[kind]
        if not button then
            button = CreateFrame("Button", name, bar, "SecureActionButtonTemplate")
            button:SetAllPoints(under)
            button:SetFrameLevel(under:GetFrameLevel() + 2)
            button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
            button:SetAttribute("useOnKeyDown", false)
            button:SetAttribute("shift-type1", "spell")
            button:SetScript("PostClick", function(_, mouseButton)
                if mouseButton == "LeftButton" and onlyShift() then return end -- that click cast it
                under:GetScript("OnClick")(under, mouseButton)
            end)
            button:SetScript("OnEnter", function() under:GetScript("OnEnter")(under) end)
            button:SetScript("OnLeave", function() under:GetScript("OnLeave")(under) end)
            local highlight = button:CreateTexture(nil, "HIGHLIGHT")
            highlight:SetAllPoints()
            highlight:SetColorTexture(1, 1, 1, 0.10)
            button:SetHighlightTexture(highlight)
            conjure[kind] = button
        end
        setAttribute(button, "shift-spell1", ns.Shop.BestConjure(kind))
    end
end

UI.LearnedConjure = setConjure -- a new rank learnt (UI.LayoutPortals, above)

function UI.RefreshSupply()
    if not bar then
        return
    end
    if not supply.food then
        supply.food = createSupplyButton("food", "Food", 8)
        supply.water = createSupplyButton("water", "Water", 8 + SUPPLY_W + 4)
        supply.runes = label(bar, "GameFontHighlightSmall", "RIGHT")
        supply.runes:SetPoint("TOPRIGHT", bar, "TOPRIGHT", -8, -(HEADER + PORTAL_H + 12 + 4))
    end
    for _, kind in ipairs({ "food", "water" }) do
        local _, total = supplyItems(kind)
        local button = supply[kind]
        retip(button) -- the yell it shows follows your bags
        setLayoutText(button.text, button.title .. "  " .. (total > 0 and "|cff40ff40" or "|cff808080") .. total .. "|r")
    end
    -- white, orange under the warning level, red at none; "Runes free" when portals use none
    local runes = ns.Shop.RuneCount()
    if ns.Shop.PortalsFree() then
        setLayoutText(supply.runes, "Runes free")
    else
        local color = runes == 0 and "|cffff4040" or runes < (tonumber(ns.db.runeWarn) or 0) and "|cffff8040"
            or "|cffffffff"
        setLayoutText(supply.runes, "Runes  " .. color .. runes .. "|r")
    end
    setConjure()
    if reflowBar() then
        applyNames()
    elseif menu and menu:IsShown() then
        fillMenu()
    end
end

---------------------------------------------------------------------------
-- Clickable names: a secure button over each row's name. Left-click targets
-- them (their unit in the group, else /targetexact), right-click opens a
-- trade with them (Shop.TradeWith, inside the click). The buttons belong to
-- the bar, not the rows: a secure child would make a row protected, and rows
-- come and go in combat. Secure buttons can't change in combat, so they catch
-- up when it ends (UI.AfterCombat refreshes); until then a name targets
-- whoever it had, and a left-click that went to someone else says so.
---------------------------------------------------------------------------
local nameButtons = {}

local function createNameButton(index)
    local button = CreateFrame("Button", nil, bar, "SecureActionButtonTemplate")
    button:SetSize(78, ROW) -- the name's width, from 9 in
    button:SetFrameLevel(ticketFrame:GetFrameLevel() + 10) -- above the rows, so it gets the mouse
    button:RegisterForClicks("AnyUp", "AnyDown")
    -- target on the release, whatever the game's cast-on-key-down setting, so
    -- PostClick's check below looks at the group as the click saw it
    button:SetAttribute("useOnKeyDown", false)
    local highlight = button:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.08)
    button:SetScript("PostClick", function(self, mouseButton, down)
        if down then
            return
        end
        local ticket = rows[index] and rows[index].ticket -- the row as it is now
        if mouseButton == "RightButton" and onlyShift() then
            ns.Shop.WhisperTo(ticket)
        elseif mouseButton == "RightButton" then
            ns.Shop.TradeWith(ticket)
        elseif mouseButton == "LeftButton" and self.who then
            -- who the click really went to: whoever holds the unit now (units
            -- shift when someone leaves), or the name it was given
            local got = self.who
            if self.unit then
                got = ns.Transport.UnitAddress(self.unit)
            end
            if not (ticket and ns.Shop.PeerKey(ticket.fullName or ticket.name) == ns.Shop.PeerKey(got)) then
                ns.Print(got and ("The list changed in combat, so that click targeted " .. got
                    .. ". Names catch up when combat ends.")
                    or ("The group changed in combat, so that click didn't target " .. self.who
                    .. ". Names catch up when combat ends."))
            end
        end
    end)
    tooltip(button, function(tip)
        if rowTip(tip, rows[index] and rows[index].ticket) then
            tip:AddLine("Left-click: target", 0.8, 0.8, 0.8)
            tip:AddLine("Right-click: open trade", 0.8, 0.8, 0.8)
            tip:AddLine("Shift + right-click: whisper them", 0.8, 0.8, 0.8)
        end
    end)
    -- the row under it lights too (only its colour: nothing secure changes)
    for script, on in pairs({ OnEnter = true, OnLeave = false }) do
        button:HookScript(script, function()
            local row = rows[index]
            if row then
                row.hovered = on or nil
                rowColor(row)
            end
        end)
    end
    nameButtons[index] = button
    return button
end

-- A button over each row with someone on it, pointed at them and hanging
-- where the list does; the rest hidden and cleared. Not in combat.
function applyNames()
    if InCombatLockdown() then
        return
    end
    local anchor = (menu and menu:IsShown()) and menu or bar
    local units = {}
    if rowCount > 0 then
        for _, unit in ns.Shop.GroupUnits() do
            local name = UnitExists(unit) and ns.Transport.UnitAddress(unit)
            if name then units[ns.Shop.PeerKey(name)] = unit end
        end
    end
    for index, row in ipairs(rows) do
        local name = row.ticket and ns.Shop.ActionName(row.ticket)
        local button = nameButtons[index] or (name and createNameButton(index))
        if button then
            local unit = name and units[ns.Shop.PeerKey(name)]
            setAttribute(button, "type1", name and (unit and "target" or "macro"))
            setAttribute(button, "unit1", unit)
            setAttribute(button, "macrotext1", name and not unit and ("/targetexact " .. name) or nil)
            button.who, button.unit = name, unit
            local width = row.name:GetWidth()
            if button.layoutWidth ~= width or button.layoutHeight ~= ROW then
                button:SetSize(width, ROW)
                button.layoutWidth, button.layoutHeight = width, ROW
            end
            if button.anchor ~= anchor or button.rowHeight ~= ROW or button.headHeight ~= HEAD_H or button.rowGap ~= ROW_GAP then
                button:ClearAllPoints()
                button:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", LIST_INSET + TEXT_INSET, -2 - rowTop(index)) -- over row index
                button.anchor, button.rowHeight, button.headHeight, button.rowGap = anchor, ROW, HEAD_H, ROW_GAP
            end
            if button:IsShown() ~= (name ~= nil) then button:SetShown(name ~= nil) end
        end
    end
end

local function minimumColumns()
    -- in the font the row buttons' words use: the base one when compact
    local font = compact and "GameFontHighlightSmall" or barFont()
    return { name = 78, dest = 82, status = 66,
        fill = math.max(FILL_W, measure(font, "6W 5F") + 10, measure(font, "6 W+F") + 10, measure(font, "Fill") + 10),
        remove = math.max(18, measure(font, "x") + 10) }
end

-- Inside a row, from the right: the x 4 in, the order button 3 left of it,
-- then 8 to the status tag's edge and TAG_PAD to its words.
local function fillRight(c) return c.remove + 4 + 3 end
local function tagRight(c) return fillRight(c) + c.fill + 8 end
local function statusRight(c) return tagRight(c) + TAG_PAD end

local function columnsWidth(c)
    return LIST_INSET * 2 + TEXT_INSET + c.name + 8 + c.dest + 8 + TAG_PAD + c.status + statusRight(c)
end

local function rowTextHeight(row, c)
    local _, name = measure("GameFontNormalSmall", row.name:GetText(), c.name)
    local _, dest = measure("GameFontHighlightSmall", row.dest.text:GetText(), c.dest)
    local _, status = measure("GameFontHighlightSmall", row.status:GetText(), c.status)
    if compact then -- 2.2.3's row: base-font buttons, less padding
        local _, button = measure("GameFontHighlightSmall")
        return math.max(22, name + 8, dest + 8, status + 8, button + 10)
    end
    local _, button = measure(barFont())
    return math.max(24, name + 10, dest + 10, status + 12, button + 12)
end

-- The headings line up with the columns positionRow sets, LIST_TOP down the
-- list, over the inset rows.
local heads
local function positionHeads(width, c)
    if not heads then return end
    heads:ClearAllPoints()
    heads:SetPoint("TOPLEFT", 0, -LIST_TOP)
    heads:SetSize(width, HEAD_H)
    heads.name:ClearAllPoints()
    heads.name:SetPoint("LEFT", LIST_INSET + TEXT_INSET, 0)
    heads.name:SetWidth(c.name)
    heads.dest:ClearAllPoints()
    heads.dest:SetPoint("LEFT", LIST_INSET + TEXT_INSET + c.name + 8, 0)
    heads.dest:SetWidth(c.dest)
    heads.status:ClearAllPoints()
    heads.status:SetPoint("RIGHT", -(LIST_INSET + statusRight(c)), 0)
    heads.status:SetWidth(c.status)
end

-- locked: a row whose height can't change (its secure name is fixed in
-- combat), so its status stays on one line and its tag inside the row
local function positionRow(row, top, width, height, c, locked)
    if locked then
        -- a font change in combat: the order button and x take the width
        -- their words need now, out of the status column (the name keeps its
        -- width, so its secure button still matches). Widths are measured in
        -- the font each will use (round 4 fix), so a status that fitted keeps its room.
        local room = height - (compact and 4 or 6)
        local words = row.fill.text:GetText()
        local function font(text) return compact and "GameFontHighlightSmall" or lockedFont(text, room) end
        local fill = row.fill:IsShown() and measure(font(words), words) + 10 or 0
        local remove = measure(font("x"), "x") + 10
        if fill > c.fill or remove > c.remove then
            local grown = {}
            for key, value in pairs(c) do grown[key] = value end
            grown.fill, grown.remove = math.max(c.fill, fill), math.max(c.remove, remove)
            grown.status = math.max(1, c.status - (grown.fill - c.fill) - (grown.remove - c.remove))
            c = grown
        end
    end
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", LIST_INSET, -top)
    row:SetSize(width - LIST_INSET * 2, height)
    row.name:SetWidth(c.name)
    row.name:SetWordWrap(not locked) -- a locked row can't grow: one line, the tooltip has it all
    local inset = compact and 4 or 6
    row.dest:ClearAllPoints()
    row.dest:SetPoint("LEFT", TEXT_INSET + c.name + 8, 0)
    row.dest:SetSize(c.dest, height)
    row.remove:SetSize(c.remove, height - inset)
    row.fill:ClearAllPoints()
    row.fill:SetPoint("RIGHT", -fillRight(c), 0)
    row.fill:SetSize(c.fill, height - inset)
    row.status:ClearAllPoints()
    row.status:SetPoint("RIGHT", -statusRight(c), 0)
    row.status:SetWordWrap(not locked)
    -- the tag hugs its words, up to the column's width
    row.status:SetWidth(math.min(c.status, measure("GameFontHighlightSmall", row.status:GetText()) + 1))
    captionFont(row.fill, locked, compact)
    captionFont(row.remove, locked, compact)
    -- the tag only where its words fit the row (a locked row's may not);
    -- measured whole, as the game measures a cut line by what's shown
    local statusW, statusH = measure("GameFontHighlightSmall", row.status:GetText())
    local tagged = not locked or (statusH + 6 <= height and statusW <= c.status + 1)
    row.tag:SetShown(tagged)
    row.tagEdge:SetShown(tagged)
end

local columns
local function combatRowColumns()
    local c = minimumColumns()
    local preferred = columns or c
    for index = 1, rowCount do
        local fill = rows[index].fill
        if fill:IsShown() then
            c.fill = math.max(c.fill, measure(compact and "GameFontHighlightSmall" or barFont(), fill.text:GetText()) + 10)
        end
    end
    -- Keep the current font's action buttons at full width. The other three
    -- columns can wrap within the space left by the combat-locked bar.
    local actionsAndGaps = columnsWidth(c) - c.name - c.dest - c.status
    local labelSpace = math.max(3, WIDTH - actionsAndGaps)
    local fraction = math.min(1, labelSpace / (preferred.name + preferred.dest + preferred.status))
    c.name = math.max(1, math.floor(preferred.name * fraction))
    c.dest = math.max(1, math.floor(preferred.dest * fraction))
    c.status = math.max(1, math.min(preferred.status, labelSpace - c.name - c.dest))
    return c
end

local function layoutCombatRows()
    -- Secure names are siblings of the list. Keep occupied hitboxes aligned.
    -- New rows below them can grow independently while the bar is locked.
    -- tight: the new rows take compact metrics (2.2.3's), for when the list
    -- would otherwise run past the room below the bar (round 12 fix)
    local function place(tight)
        local flexibleColumns -- per pass: a tight pass measures its buttons in the base font
        local top = LIST_TOP + HEAD_H + HEAD_GAP
        local gap = ROW_GAP
        for index = 1, rowCount do
            local row, hit = rows[index], nameButtons[index]
            local c, height, locked = columns, ROW, true
            gap = ROW_GAP
            if not (c and hit and hit:IsShown()) then
                locked = false
                local was = compact
                compact = compact or tight
                flexibleColumns = flexibleColumns or combatRowColumns()
                c = flexibleColumns
                height = math.max(compact and 22 or ROW, rowTextHeight(row, c))
                positionRow(row, top, WIDTH, height, c, locked)
                if compact then gap = 1 end
                compact = was
            else
                positionRow(row, top, WIDTH, height, c, locked)
            end
            top = top + height + gap
        end
        return top - gap + LIST_BOTTOM
    end
    local height = place(false)
    if not compact and height > listRoom() then
        local anyLocked = false
        for index = 1, rowCount do
            local hit = nameButtons[index]
            if columns and hit and hit:IsShown() then anyLocked = true end
        end
        if anyLocked then
            height = place(true) -- the locked rows keep their place; only new ones tighten
        else
            -- nothing secure in the list yet: all of it compact, headings too
            setCompact(true)
            positionHeads(WIDTH, columns or minimumColumns())
            height = place(false)
        end
    end
    ticketFrame:SetSize(WIDTH, height)
end

reflowBar = function(force)
    if not (bar and bar.title and supply.food) or not (force or layoutDirty) then return end
    layoutDirty = false
    if InCombatLockdown() then
        pendingTextLayout = true
        layoutCombatRows()
        -- the bar can't grow in combat: today's gold gets its width, the state
        -- line the rest, on one line if wrapping wouldn't fit its room
        local goldW = measure("GameFontNormalSmall", bar.gold:GetText())
        local stateW = math.max(1, WIDTH - 16 - (goldW > 0 and goldW + 8 or 0))
        bar.gold:SetWidth(goldW)
        bar.title:SetWidth(stateW)
        local _, stateH = measure("GameFontHighlightSmall", bar.title:GetText(), stateW)
        bar.title:SetWordWrap(stateH <= HEADER - TOP_H - 4)
        for _, b in ipairs({ bar.toggle, bar.onCall, bar.ad, supply.food, supply.water }) do captionFont(b, true) end
        layoutCalls()
        return
    end
    pendingTextLayout = false
    -- Enchanting's spacing first; compact if the list then wouldn't fit below the bar
    local function layout()
        layoutOnce()
        if menu then -- the menu sized for this layout first: its height takes from the list's room
            menu:SetScale(bar:GetScale())
            if menu:IsShown() then fillMenu() else menu:SetWidth(WIDTH) end
        end
    end
    setCompact(false)
    layout()
    if rowCount > 0 and listHeight() > listRoom() then
        setCompact(true)
        layout()
    end
    layoutCalls() -- calls hanging under the bar move with its new height
    return true
end

-- The list's height as laid out now, and the room for it under the bar (and
-- the food menu, when open), in the bar's units: from where the bar is, or
-- with the bar at the screen's top when the client can't say.
listHeight = function()
    return rowTop(math.max(1, rowCount) + 1) - ROW_GAP + LIST_BOTTOM
end
listRoom = function()
    local menuH = (menu and menu:IsShown()) and menu:GetHeight() + 2 or 0
    local bottom = bar.GetBottom and bar:GetBottom()
    if type(bottom) == "number" then return bottom - 2 - menuH end
    local screen = UIParent:GetHeight() / math.max(0.01, bar:GetScale())
    return screen - bar:GetHeight() - 2 - menuH
end

-- One layout of the bar and list for the current fonts and mode.
layoutOnce = function()
    for _, b in ipairs({ bar.toggle, bar.onCall, bar.ad, supply.food, supply.water }) do captionFont(b, false, compact) end
    -- the bar's buttons fit their text in the scaled small font (2.3.0,
    -- Wooty Enchanting's b.Fit); a switch is sized for its wider words.
    -- Compact: the base font, as in 2.2.3
    local font = compact and "GameFontHighlightSmall" or barFont()
    local function size(words, minW)
        local w, h = measure(font, words)
        return math.max(minW or 0, w + 14), math.max(20, h + 8)
    end
    local toggleW, buttonH = size("Close shop", 62)
    toggleW = math.max(toggleW, (size("Open shop")))
    local callW = size("On call", 56)
    local adW = math.max((size(bar.ad.text:GetText(), 30)), (size("600")))
    local brandW, brandH = measure("GameFontNormal", bar.brand:GetText())
    local goldW, goldH = measure("GameFontNormalSmall", bar.gold:GetText())
    local foodW, foodH = size(supply.food.text:GetText(), 84)
    local waterW, waterH = size(supply.water.text:GetText(), 84)
    local runeW, runeH = measure("GameFontHighlightSmall", supply.runes:GetText())
    SUPPLY_H = math.max(foodH, waterH, runeH + 8)
    columns = minimumColumns()
    local _, headFont = measure("GameFontDisableSmall")
    HEAD_H = math.max(14, headFont + 4)
    columns.name = math.max(columns.name, measure("GameFontDisableSmall", "Player"))
    columns.dest = math.max(columns.dest, measure("GameFontDisableSmall", "Going to") + 8)
    columns.status = math.max(columns.status, measure("GameFontDisableSmall", "Status"))
    for index = 1, rowCount do
        local row = rows[index]
        local name = measure("GameFontNormalSmall", row.name:GetText())
        local status = measure("GameFontHighlightSmall", row.status:GetText())
        columns.name = math.max(columns.name, math.min(180, name))
        columns.dest = math.max(columns.dest, math.min(180, measure("GameFontHighlightSmall", row.dest.text:GetText()) + 8))
        columns.status = math.max(columns.status, math.min(180, status))
        columns.fill = math.max(columns.fill, measure(font, row.fill.text:GetText()) + 10)
    end
    -- the header row: logo and title on the left, then the switches, AD and the gear
    local switches = toggleW + 4 + callW + 4 + adW + 6 + 16 + 7
    WIDTH = math.max(MIN_WIDTH, 6 + 18 + 6 + brandW + 10 + switches,
        16 + goldW + 8 + 100, -- the state line keeps room beside today's gold
        8 + foodW + 4 + waterW + 12 + runeW + 8,
        columnsWidth(columns))
    local badgeW, badgeH = measure("NumberFontNormalLarge", "99")
    PORTAL = math.max(34, badgeW + 8, badgeH + 8)
    PORTAL_H = PORTAL + badgeH + 6
    local portals = 0
    for _, city in ipairs(ns.myPortals or {}) do if city.known then portals = portals + 1 end end
    local spare = knowsEvocation() and PORTAL + 6 or 0 -- the Evocation button's place (2.11.0)
    WIDTH = math.max(WIDTH, 16 + portals * (PORTAL + 6) - 6 + spare)
    local _, emptyH = measure("GameFontDisableSmall", bar.empty:GetText(), WIDTH - 16 - spare)
    if portals == 0 then
        bar.empty:SetWidth(WIDTH - 16 - spare)
        bar.empty:SetWordWrap(true)
        PORTAL_H = math.max(PORTAL_H, emptyH + 12)
    end
    TOP_H = compact and math.max(26, brandH + 10, buttonH + 6) or math.max(28, brandH + 12, buttonH + 8)
    local stateW = WIDTH - 16 - (goldW > 0 and goldW + 8 or 0)
    local _, stateH = measure("GameFontHighlightSmall", bar.title:GetText(), stateW)
    if compact and goldW > 0 then
        -- compact keeps 2.2.4's height: the state gets the whole width it had
        -- there (gold sat in the header then), the bar widening for the gold
        local _, fullH = measure("GameFontHighlightSmall", bar.title:GetText(), WIDTH - 16)
        if stateH > fullH then
            WIDTH = WIDTH + goldW + 8
            stateW, stateH = WIDTH - 16 - goldW - 8, fullH
        end
    end
    HEADER = TOP_H + math.max(stateH, goldH) + (compact and 2 or 4)
    bar:SetSize(WIDTH, HEADER + PORTAL_H + 12 + SUPPLY_H + 6)
    bar.icon:ClearAllPoints()
    bar.icon:SetPoint("TOPLEFT", 6, -1 - math.floor((TOP_H - 18) / 2))
    bar.brand:SetWidth(WIDTH - 6 - 18 - 6 - 10 - switches)
    bar.settings:ClearAllPoints()
    bar.settings:SetPoint("TOPRIGHT", -7, -1 - math.floor((TOP_H - 16) / 2))
    bar.toggle:SetSize(toggleW, buttonH)
    bar.onCall:SetSize(callW, buttonH)
    bar.ad:SetSize(adW, buttonH)
    bar.title:ClearAllPoints()
    bar.title:SetPoint("TOPLEFT", 8, -(TOP_H + 2))
    bar.title:SetWidth(stateW)
    bar.title:SetWordWrap(true)
    bar.gold:ClearAllPoints()
    bar.gold:SetPoint("TOPRIGHT", -8, -(TOP_H + 2))
    bar.gold:SetWidth(goldW)
    for _, button in pairs(portalButtons) do
        button:SetSize(PORTAL, PORTAL_H)
        button.icon:SetSize(PORTAL, PORTAL)
    end
    local shown = 0
    for _, city in ipairs(ns.myPortals or {}) do
        local button = city.known and portalButtons[city.key]
        if button then
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", bar, "TOPLEFT", 8 + shown * (PORTAL + 6), -(HEADER + 6))
            shown = shown + 1
        end
    end
    bar.empty:ClearAllPoints()
    bar.empty:SetPoint("TOPLEFT", 8, -(HEADER + 12))
    if evocation then
        evocation:SetSize(PORTAL, PORTAL)
        evocation:ClearAllPoints()
        evocation:SetPoint("TOPRIGHT", bar, "TOPRIGHT", -8, -(HEADER + 6))
    end
    for _, entry in ipairs({ { supply.food, 8, foodW }, { supply.water, 12 + foodW, waterW } }) do
        entry[1]:ClearAllPoints()
        entry[1]:SetPoint("TOPLEFT", bar, "TOPLEFT", entry[2], -(HEADER + PORTAL_H + 12))
        entry[1]:SetSize(entry[3], SUPPLY_H)
    end
    supply.runes:ClearAllPoints()
    supply.runes:SetPoint("RIGHT", supply.water, "RIGHT", runeW + 12, 0)
    supply.runes:SetWidth(runeW)
    local _, rowFont = measure("GameFontHighlightSmall")
    local function rowHeight()
        local h = compact and math.max(22, rowFont + 10) or math.max(24, rowFont + 12)
        for index = 1, rowCount do h = math.max(h, rowTextHeight(rows[index], columns)) end
        return h
    end
    ROW = rowHeight()
    positionHeads(WIDTH, columns)
    for index = 1, rowCount do
        positionRow(rows[index], rowTop(index), WIDTH, ROW, columns)
    end
    ticketFrame:SetSize(WIDTH, listHeight())
end

UI.OnFontsChanged(function() if reflowBar(true) then applyNames() end end)

local markerButton, requestedAt, requestedIcon, acknowledged
local MARK_SETTLE = 3 -- same retry window as 1.1.4 for an unacknowledged request

local function settleMarker()
    if not requestedAt then return end
    local current = GetRaidTargetIndex("player")
    if not ns.IsSecret(current) and current == requestedIcon then acknowledged = true end
    if not InCombatLockdown() and (acknowledged or GetTime() - requestedAt >= MARK_SETTLE) then
        markerButton:SetAttribute("pending", nil)
        requestedAt, requestedIcon, acknowledged = nil, nil, nil
    end
end

local function prepareMarker()
    if InCombatLockdown() then return end
    settleMarker()
    setAttribute(markerButton, "type1", ns.db.markSelf and "raidtarget" or nil)
    -- PreClick refreshes this outside combat. In lockdown the native action
    -- checks the live raid rank, which may have changed since combat began.
    local skip = IsInRaid() and not UnitIsGroupLeader("player") and not UnitIsGroupAssistant("player")
    setAttribute(markerButton, "skipOutsideCombat", skip or nil)
    setAttribute(markerButton, "marker", math.max(1, math.min(8, math.floor(tonumber(ns.db.markIcon) or 1))))
end

local function createMarker()
    local button = CreateFrame("Button", "WootyPortalsSelfMarker", UIParent, "SecureActionButtonTemplate")
    button:Hide()
    button:RegisterForClicks("LeftButtonUp")
    button:SetAttribute("useOnKeyDown", false) -- /click defaults to a left-button release
    button:SetAttribute("unit", "player")
    button:SetAttribute("action", "set")
    button:SetScript("PreClick", prepareMarker)
    -- Only the native button is gated. The restricted snippet has no clock.
    -- In lockdown it can consume a request, but cannot retry it until combat
    -- ends. The client still enforces the player's actual raid permissions.
    SecureHandlerWrapScript(button, "OnClick", button, [[
        if button ~= "LeftButton" or down or not self:GetEffectiveAttribute("type", button)
            or self:GetAttribute("pending") or not SecureCmdOptionParse("[group] yes")
            or (self:GetAttribute("skipOutsideCombat") and SecureCmdOptionParse("[nocombat] yes")) then
            return false
        end
        self:SetAttribute("pending", true)
    ]])
    button:SetScript("PostClick", function(self)
        if self:GetAttribute("pending") and not requestedAt then
            requestedAt, requestedIcon = GetTime(), self:GetAttribute("marker")
            settleMarker()
            if requestedAt then C_Timer.After(MARK_SETTLE, settleMarker) end
        end
    end)
    button:RegisterEvent("RAID_TARGET_UPDATE")
    button:SetScript("OnEvent", settleMarker)
    return button
end

local function prepareToggle(button)
    if not InCombatLockdown() then
        setAttribute(button, "type1", ns.db.markSelf and not ns.open and "macro" or nil)
    end
end

local function refreshMarkerInputs()
    if not bar or InCombatLockdown() then return end
    if not ns.db.markSelf and not markerButton then return end
    markerButton = markerButton or createMarker()
    prepareMarker()
    if not bar.markerToggle then
        local button = CreateFrame("Button", "WootyPortalsShopSwitch", bar, "SecureActionButtonTemplate")
        button:SetAllPoints(bar.toggle)
        button:SetFrameLevel(bar.toggle:GetFrameLevel() + 2)
        button:RegisterForClicks("LeftButtonUp")
        button:SetAttribute("useOnKeyDown", false)
        button:SetAttribute("macrotext1", OPEN_MARK_CLICK)
        button:SetScript("PreClick", prepareToggle)
        button:SetScript("PostClick", function(_, input, down)
            if input == "LeftButton" and not down then bar.toggle:GetScript("OnClick")(bar.toggle) end
        end)
        button:SetScript("OnEnter", bar.toggle:GetScript("OnEnter"))
        button:SetScript("OnLeave", bar.toggle:GetScript("OnLeave"))
        -- it takes the mouse over the switch, so it carries the switch's hover highlight
        local highlight = button:CreateTexture(nil, "HIGHLIGHT")
        highlight:SetAllPoints()
        highlight:SetColorTexture(1, 1, 1, 0.10)
        button:SetHighlightTexture(highlight)
        bar.markerToggle = button
    end
    prepareToggle(bar.markerToggle)
end

function UI.ConfigureMarker()
    if not bar or InCombatLockdown() then return end
    refreshMarkerInputs()
    for _, button in pairs(portalButtons) do configurePortal(button, button.city) end
    if nextButton then configurePortal(nextButton, nextButton.city) end
end

---------------------------------------------------------------------------
-- Refresh
---------------------------------------------------------------------------
-- Calls stack above the bar, leaving the ticket list and its protected name
-- hitboxes in place. Only the item button is protected.
local callRows, scrollButton = {}, nil

-- A call's button fits its words in the bar's font, as it is now (Forever's
-- text size can change it); RefreshCalls fits them again each time.
local function fitCall(b)
    local w, h = measure(barFont(), b.text:GetText())
    b:SetSize(w + 14, math.max(24, h + 8))
end

local function callAction(row, title, fn, primary)
    local b = flatButton(row, title, primary)
    fitCall(b)
    b:SetScript("OnMouseDown", function(self) self.pressedCall = row.call end)
    b:SetScript("OnClick", function(self)
        if not self.pressedCall or self.pressedCall == row.call then fn(row.call) end
        self.pressedCall = nil
    end)
    return b
end

local function callRow(i)
    local row = CreateFrame("Button", nil, bar, "BackdropTemplate")
    skin(row, COLOR.panel)
    row.info = label(row, "GameFontHighlightSmall")
    row.info:SetWordWrap(true)
    row.info:SetNonSpaceWrap(true)
    row.info:SetPoint("LEFT", 6, 0)
    row.decline = callAction(row, "Decline", ns.MageCalls.Decline)
    row.decline:SetPoint("RIGHT", -4, 0)
    row.accept = callAction(row, "Accept", ns.MageCalls.Accept, true)
    row.accept:SetPoint("RIGHT", row.decline, "LEFT", -3, 0)
    row.offer = callAction(row, "Offer pickup", ns.MageCalls.OfferPickup, true)
    row.offer:SetPoint("RIGHT", -4, 0)
    tooltip(row.offer, function(tip)
        tip:SetText("Offer pickup")
        tip:AddLine("Share your availability in Find a mage. The customer must call you before you can accept.", 1, 1, 1, true)
    end)
    row:RegisterForClicks("RightButtonUp")
    row:SetScript("OnMouseDown", function(self) self.pressedCall = self.call end)
    row:SetScript("OnClick", function(self, button)
        if button == "RightButton" and (not self.pressedCall or self.pressedCall == self.call) then
            ns.MageCalls.Block(self.call)
        end
        self.pressedCall = nil
    end)
    tooltip(row, function(tip)
        if row.call then
            tip:SetText(row.call.sender)
            tip:AddLine("Right-click to block this caller.", 1, 0.8, 0.4)
        end
    end)
    callRows[i] = row
    return row
end

local function makeScrollButton()
    scrollButton = flatButton(bar, "Liminal Passage", true, "WootyPortalsLiminalPassage",
        "SecureActionButtonTemplate,SecureHandlerStateTemplate,BackdropTemplate")
    local b = scrollButton
    fitCall(b)
    b:SetFrameLevel(bar:GetFrameLevel() + 5)
    b:RegisterForClicks("LeftButtonUp")
    b:SetAttribute("useOnKeyDown", false)
    b:SetAttribute("_onstate-combat", [[if newstate == "combat" then self:Hide() end]])
    RegisterStateDriver(b, "combat", "[combat] combat; peace")
    b:SetScript("OnMouseDown", function(self) self.pressedCall = self.call end)
    b:SetScript("PreClick", function(self)
        if InCombatLockdown() then return end
        local unit
        if not self.pressedCall or self.pressedCall == self.call then unit = ns.MageCalls.PrepareScroll(self.call) end
        self.pressedCall = nil
        -- The unit token is resolved on this click. No target change, name
        -- interpolation or fallback to the mage's current target.
        self:SetAttribute("macrotext1", unit and ("/use [@" .. unit .. ",exists,help,nodead,nocombat] item:213548"))
        self:SetAttribute("type1", unit and "macro")
    end)
    b:SetScript("PostClick", function(self)
        if not InCombatLockdown() then
            self:SetAttribute("type1", nil)
            self:SetAttribute("macrotext1", nil)
        end
    end)
    b:Hide()
    return b
end

-- Sizes and places the call rows on show and their buttons for the bar as it
-- is now. Geometry only: it never asks MageCalls anything, so the bar or list
-- changing size (reflowBar, placeTickets) can't change which calls show
-- (2.3.0 review fix). Runs in combat too; the secure Liminal Passage button
-- is only fitted and moved out of combat.
layoutCalls = function()
    local shown = {}
    for _, row in ipairs(callRows) do
        if row.call then shown[#shown + 1] = row end
    end
    if #shown == 0 then return end
    local height = 2
    for _, row in ipairs(shown) do
        for _, b in ipairs({ row.accept, row.decline, row.offer }) do fitCall(b) end
        local actionWidth = row.accept:GetWidth() + row.decline:GetWidth() + 14
        if row.call.publicLead then
            actionWidth = row.offer:GetWidth() + 12
        elseif row.active then
            actionWidth = measure(barFont(), "Liminal Passage") + 26
        end
        local w = math.max(60, WIDTH - actionWidth - 8)
        local _, h = measure("GameFontHighlightSmall", row.info:GetText(), w)
        h = math.max(30, h + 10, row.accept:GetHeight() + 6)
        height = height + h + 1
        row:SetSize(WIDTH, h)
        row.info:SetWidth(w)
    end
    local barTop, screenTop = bar:GetTop(), UIParent:GetTop()
    local below = barTop and screenTop and barTop + height > screenTop * UIParent:GetEffectiveScale() / bar:GetEffectiveScale()
    local anchor, origin, sign = "BOTTOMLEFT", "TOPLEFT", 1
    local offset = 2
    if below then
        anchor, origin, sign = "TOPLEFT", "BOTTOMLEFT", -1
        if menu and menu:IsShown() then offset = offset + menu:GetHeight() + 2 end
        if ticketFrame:IsShown() then offset = offset + ticketFrame:GetHeight() + 2 end
    end
    for _, row in ipairs(shown) do
        row:ClearAllPoints()
        row:SetPoint(anchor, bar, origin, 0, sign * offset)
        if row.active and scrollButton and scrollButton.call == row.call and not InCombatLockdown() then
            fitCall(scrollButton) -- secure: only out of combat, as here
            scrollButton:ClearAllPoints()
            scrollButton:SetPoint("RIGHT", bar, below and "BOTTOMRIGHT" or "TOPRIGHT", -4, sign * (offset + row:GetHeight() / 2))
        end
        offset = offset + row:GetHeight() + 1
    end
end

function UI.RefreshCalls()
    if not bar or not ns.MageCalls then return end
    local list, ride = ns.MageCalls.Rows()
    if ride then table.insert(list, 1, ride) end
    if #list == 0 and #callRows == 0 then return end
    for i, c in ipairs(list) do
        local row = callRows[i] or callRow(i)
        row.call = c
        local active = c == ride
        row.active = active
        local action = c.mode == "remote" and "Pickup at " or "Meet in "
        local info = c.name .. " · " .. action .. c.town .. " → " .. c.destination
        if c.publicLead then
            info = c.name .. " · Public pickup at " .. c.town .. " → " .. c.destination
        elseif active then
            if c.away then info = info .. " · Arrived"
            elseif not c.ticket.joined then info = info .. " · Waiting for party"
            elseif not ns.MageCalls.ScrollUnit(c) then info = info .. " · Waiting for scroll, party and rest" end
        end
        row.info:SetText(info)
        row.offer:SetShown(c.publicLead == true)
        row.accept:SetShown(not active and not c.publicLead)
        row.decline:SetShown(not active and not c.publicLead)
        row:Show()
    end
    for i = #list + 1, #callRows do
        callRows[i].call = nil
        callRows[i].active = nil
        callRows[i]:Hide()
    end
    if ride and not InCombatLockdown() then
        local b = scrollButton or makeScrollButton()
        b.call = ride
    end
    layoutCalls()
    if ride and not InCombatLockdown() then
        scrollButton:SetShown(ns.MageCalls.ScrollUnit(ride) ~= nil)
    end
    if not ride and scrollButton and not InCombatLockdown() then
        scrollButton.call = nil
        scrollButton:Hide()
    end
end

function UI.Refresh()
    if not bar then
        return
    end

    local color = ns.open and COLOR.open or COLOR.panel
    bar.toggle:SetBackdropColor(color[1], color[2], color[3], 1)
    bar.toggle.text:SetText(ns.open and "Close shop" or "Open shop")
    local callColor = ns.onCall and COLOR.open or COLOR.panel
    bar.onCall:SetBackdropColor(callColor[1], callColor[2], callColor[3], 1)
    local state = "Closed · Open your shop or go On call"
    if ns.onCall then
        state = "On call · " .. ns.MageCalls.ShiftState()
    elseif ns.MageCalls and ns.MageCalls.HasRide() then
        state = ns.open and "Shop open · Finishing booked ride" or "Closed · Finishing booked ride"
    elseif ns.open then
        state = "Shop open"
    end
    setLayoutText(bar.title, ns.shiftNote and (state .. " · " .. ns.shiftNote) or state)

    local gold, count = ns.Stats.Today()
    setLayoutText(bar.gold, count > 0 and ns.Money(gold) or "")

    -- how many joined customers want each portal, and when the first of them joined
    local waiting, first = {}, {}
    if demoRows and (realRows() or ns.open or ns.onCall) then
        demoRows = nil -- a real customer, the shop or a shift clears the samples
        ns.Print("Demo cleared.")
    end
    local tickets = rowEntries()
    if rowCount ~= #tickets then
        rowCount = #tickets
        layoutDirty = true
    end
    for _, ticket in ipairs(tickets) do
        local key = not ticket.demo and ticket.dest -- sample rows never set the next portal
        if ticket.joined and not ticket.travelled and key then
            waiting[key] = (waiting[key] or 0) + 1
            first[key] = math.min(first[key] or math.huge, ticket.joinedAt or 0)
        end
    end
    -- the next-portal key's: the most wanted one this character can cast; a tie
    -- goes to whoever joined first
    nextWanted = nil
    for key, count in pairs(waiting) do
        local city, best = ns.CityByKey[key], nextWanted
        if city and city.known and (not best or count > waiting[best] or count == waiting[best]
            and (first[key] < first[best] or first[key] == first[best] and key < best)) then
            nextWanted = key
        end
    end
    if (demoRows ~= nil) ~= portalsLocked and not InCombatLockdown() then
        portalsLocked = demoRows ~= nil
        for _, button in pairs(portalButtons) do configurePortal(button, button.city) end
    end
    applyNext()
    local nextKey = nextButton and nextButton.city and nextButton.city.key -- what the key casts right now

    for key, button in pairs(portalButtons) do
        local wanted = waiting[key]
        button.badge:SetText(wanted and tostring(wanted) or "")
        if button.closing then
            -- the countdown owns the border for the last 30 seconds
        elseif key == nextKey then
            button.edge:SetColorTexture(1, 1, 1, 1) -- the next-portal key's: white
        elseif wanted then
            button.edge:SetColorTexture(0.3, 1, 0.3, 1)
        else
            button.edge:SetColorTexture(0, 0, 0, 1)
        end
        button.icon:SetDesaturated(not ns.DestEnabled(key))
    end

    for index, ticket in ipairs(tickets) do
        local row = rows[index] or createRow(index)
        row.ticket = ticket
        local classColor = ticket.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[ticket.class]
        if classColor then
            row.name:SetTextColor(classColor.r, classColor.g, classColor.b)
        else
            row.name:SetTextColor(1, 1, 1)
        end
        -- an orange ! after someone who took earlier portals without a tip (the tooltip says how many)
        setLayoutText(row.name, ticket.name .. (not ticket.demo and ns.Shop.FreeRides(ticket.name, ticket) > 0 and " |cffff8040!|r" or "")
            .. (ns.Shop.Prepaid(ticket) and " |cff69ccf0Prepaid|r" or ""))
        setLayoutText(row.dest.text, goingTo(ticket))
        retip(row.dest) -- the row may be someone else's now, or ready to be asked again
        -- Orders have their own measured column to the left of the x.
        local order = ns.db.orders and ticket.order
        if ticket.whereOnly then
            row.fill:Show()
            setLayoutText(row.fill.text, "/who")
        elseif ticket.pstOnly then
            row.fill:Show()
            setLayoutText(row.fill.text, "Invite")
        else
            local water = ns.Shop.WaterButton(ticket) -- everyone else in your group (2.11.0)
            row.fill:SetShown(order and true or water ~= nil)
            setLayoutText(row.fill.text, (order or water) and (water and "Water" or ns.Shop.OrderReady(ticket) and "Fill" or ns.Shop.OrderShort(order)) or "")
            order = order or water
        end
        if order and not ticket.whereOnly then
            retip(row.fill) -- "open a trade" becomes "put in N stacks" under a resting cursor
        end

        local text, r, g, b = ticketStatus(ticket)
        setLayoutText(row.status, text)
        row.status:SetTextColor(r, g, b)
        local fill, edge = UI.TagColors(r, g, b)
        row.tag:SetColorTexture(unpack(fill))
        row.tagEdge:SetColorTexture(unpack(edge))
        local sent = ns.Pst.JustSent(ticket)
        row.sent:SetShown(sent)
        row.status:SetAlpha(sent and 0 or 1)
        retip(row.state)
        row:Show()
    end
    for index = #tickets + 1, #rows do
        rows[index].ticket = nil
        rows[index]:Hide()
    end
    if cityMenu and cityMenu:IsShown() and not UI.CityMenuEntry() then cityMenu:Hide() end -- they've gone
    ticketFrame:SetShown(#tickets > 0)
    if heads and heads.clear then heads.clear:SetShown(demoRows ~= nil) end
    UI.AdState()
    reflowBar()
    applyNames()
    UI.RefreshCalls()
    refreshMarkerInputs()
end

-- The AD button shows the repeat advert: seconds to go, green when due,
-- orange when held. Text and colour only, so it's safe in combat.
local AD_PAUSED = { 1, 0.5, 0.25 }
function UI.AdState()
    if not (bar and bar.ad) then
        return
    end
    local state, detail = ns.Shop.AdRepeatState()
    local text = bar.ad.text
    if state == "waiting" then
        text:SetText(detail)
        text:SetTextColor(unpack(COLOR.dim))
    else
        text:SetText("AD")
        text:SetTextColor(unpack(state == "due" and COLOR.open or state == "paused" and AD_PAUSED or COLOR.accent))
    end
end

---------------------------------------------------------------------------
-- The bar
---------------------------------------------------------------------------
local function savePosition()
    local point, _, _, x, y = bar:GetPoint()
    ns.db.bar.point, ns.db.bar.x, ns.db.bar.y = point, x, y
end

function UI.ResetPosition()
    if InCombatLockdown() then
        ns.Print("Can't move the bar in combat.")
        return
    end
    ns.db.bar.point, ns.db.bar.x, ns.db.bar.y = "CENTER", 0, 200
    bar:ClearAllPoints()
    bar:SetPoint("CENTER", UIParent, "CENTER", 0, 200)
    if reflowBar(true) then applyNames() end
    UI.ShowBar(true)
end

function UI.ShowBar(show)
    if ns.customerMode then return end
    ns.db.barShown = show and true or false
    if cityMenu and not show then cityMenu:Hide() end
    if not bar then
        return
    end
    if InCombatLockdown() then
        pendingShow = true
        return
    end
    bar:SetShown(ns.db.barShown)
    if menu and not ns.db.barShown then
        local wasOpen = menu:IsShown()
        menu:Hide()
        placeTickets()
        if wasOpen and reflowBar(true) then applyNames() end -- the menu's room is the list's again
    end
end

-- for the gear's right-click, /wooty bar, the minimap button and the add-on
-- menu; says how to get a hidden bar back
function UI.ToggleBar()
    UI.ShowBar(not ns.db.barShown)
    if not ns.db.barShown then
        ns.Print("Bar hidden. Type /wooty bar to show it again.")
    end
end

function UI.HeadingHeight() return HEAD_H end

-- The customer list's geometry (2.3.0): rows and headings sit inset in the
-- list's own panel, ROW high and gap apart; text sits text into a row.
function UI.ListGeometry()
    return { inset = LIST_INSET, top = LIST_TOP, gap = ROW_GAP, bottom = LIST_BOTTOM, text = TEXT_INSET,
        tagPad = TAG_PAD, row = ROW, head = HEAD_H }
end

-- No entries in the game's right-click menus (2.2.2). 2.2.0 added "Where are
-- they? (/who)" to the chat and unit frame menus through Menu.ModifyMenu; a
-- gamepad player then got "blocked from an action only available to the
-- Blizzard UI". Any add-on code in those menus can taint the game's own
-- Target, Focus and Invite, so Wooty stays out of them. The bar's where?
-- rows keep their /who button.

-- Show or clear the sample rows. quiet: no chat line (the shop opening).
function UI.Demo(on, quiet)
    if not on then
        if demoRows then
            demoRows = nil
            if not quiet then ns.Print("Demo cleared.") end
            UI.Refresh()
        end
        return
    end
    if not bar then
        ns.Print("Demo mode is for the mage's bar.")
        return
    elseif InCombatLockdown() then
        ns.Print("Try the demo after combat.")
        return
    elseif ns.open or ns.onCall or realRows() then
        ns.Print("The demo is for a closed shop: close it, end any On call shift and finish with your customers first.")
        return
    end
    local now = time()
    local function row(name, fields)
        local entry = { name = name, fullName = name, demo = true, created = now, paid = 0, joined = false,
                        travelled = false }
        for key, value in pairs(fields) do entry[key] = value end
        return entry
    end
    demoRows = {
        row("Anna Sample", { class = "PRIEST", dest = "Undercity", joined = true, seenNear = true }),
        row("Bram Example", { class = "WARRIOR", dest = "Thunder Bluff", joined = true, paid = 2500 }),
        row("Cora Demo", { class = "ROGUE", dest = "Undercity" }),
        row("Dex Preview", { class = "HUNTER", dest = "Thunder Bluff", whereOnly = true }),
        row("Elle Trial", { class = "DRUID", orderOnly = true, order = { water = 2 } }),
    }
    if not ns.db.barShown then UI.ShowBar(true) end
    ns.Print("Demo: sample customers on the bar. Nothing is sent, invited or traded, and the portal buttons don't cast or yell. /wooty demo or Clear demo clears them.")
    UI.Refresh()
end

function UI.ApplyAlpha()
    if not bar then return end
    bar:SetBackdropColor(COLOR.bg[1], COLOR.bg[2], COLOR.bg[3], barAlpha())
    ticketFrame:SetBackdropColor(COLOR.bg[1], COLOR.bg[2], COLOR.bg[3], barAlpha())
    for _, row in ipairs(rows) do rowColor(row) end
end

function UI.ApplyScale()
    if not bar then return end
    if InCombatLockdown() then pendingScale = true; return end
    pendingScale = false
    bar:SetScale(ns.db.scale or 1)
    if reflowBar(true) then applyNames() end
end

function UI.AfterCombat()
    if pendingScale then UI.ApplyScale() end
    if pendingTextLayout then layoutDirty = true end
    if pendingLayout then
        UI.LayoutPortals()
    end
    if pendingShow then
        pendingShow = nil
        UI.ShowBar(ns.db.barShown) -- as out of combat: closes the food menu with the bar, re-fits the list
    end
    if menu and menu:IsShown() then
        fillMenu()
    end
    setConjure()
    UI.CheckEvocation()
    UI.Refresh() -- gives the next-portal key a change that came in combat
end

function UI.Build()
    if ns.customerMode then return end
    if bar then
        return
    end

    bar = CreateFrame("Frame", "WootyPortalsBar", UIParent, "BackdropTemplate")
    bar:SetSize(WIDTH, HEADER + PORTAL_H + 12 + SUPPLY_H + 6)
    bar:SetPoint(ns.db.bar.point or "CENTER", UIParent, ns.db.bar.point or "CENTER", ns.db.bar.x or 0,
        ns.db.bar.y or 200)
    bar:SetScale(ns.db.scale or 1)
    bar:SetFrameStrata("MEDIUM")
    bar:SetClampedToScreen(true)
    skin(bar, COLOR.bg)
    bar:SetBackdropColor(COLOR.bg[1], COLOR.bg[2], COLOR.bg[3], barAlpha())
    bar:SetMovable(true)
    bar:EnableMouse(true)
    bar:RegisterForDrag("LeftButton")
    bar:SetScript("OnDragStart", function(self)
        if not ns.db.locked and not InCombatLockdown() then
            self:StartMoving()
        end
    end)
    bar:SetScript("OnDragStop", function(self)
        if InCombatLockdown() then
            pendingTextLayout = true -- the room below may have changed: lay out after combat
            return -- the game blocks this in combat; it ends the drag itself
        end
        self:StopMovingOrSizing()
        savePosition()
        if reflowBar(true) then applyNames() end -- the room below it changed: compact or not
    end)

    local accent = bar:CreateTexture(nil, "ARTWORK")
    accent:SetPoint("TOPLEFT", 1, -1)
    accent:SetPoint("TOPRIGHT", -1, -1)
    accent:SetHeight(2)
    accent:SetColorTexture(COLOR.accent[1], COLOR.accent[2], COLOR.accent[3], 1)

    -- the header (2.3.0, Wooty Enchanting's): the Wooty logo and title on the
    -- left; on the right the gear, AD, On call and the open/closed switch
    -- (reflowBar places and sizes them); the shop's state and today's gold
    -- on a line under it
    local icon = bar:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetPoint("TOPLEFT", 6, -6)
    icon:SetTexture(ns.ICON)
    icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    bar.icon = icon
    local brand = label(bar, "GameFontNormal")
    brand:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    brand:SetText(UI.TITLE)
    bar.brand = brand

    local settings = CreateFrame("Button", nil, bar)
    bar.settings = settings
    settings:SetSize(16, 16)
    settings:SetPoint("TOPRIGHT", -7, -7)
    settings:SetNormalTexture("Interface\\Buttons\\UI-OptionsButton")
    settings:SetHighlightTexture("Interface\\Buttons\\UI-OptionsButton", "ADD")
    settings:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    settings:SetScript("OnClick", function(_, button)
        ns.Channel.OnClick()
        if button == "RightButton" then
            UI.ToggleBar()
        else
            ns.Options.Toggle()
        end
    end)
    tooltip(settings, function(tip)
        tip:SetText("Settings and stats", 1, 1, 1)
        tip:AddLine("Right-click to hide this bar. /wooty bar brings it back.", 0.8, 0.8, 0.8, true)
    end)

    local ad = flatButton(bar, "AD")
    ad:SetSize(30, 20)
    ad:SetPoint("RIGHT", settings, "LEFT", -6, 0)
    ad.text:SetTextColor(unpack(COLOR.accent))
    ad:SetScript("OnClick", function()
        UI.Advertise()
    end)
    tooltip(ad, function(tip)
        tip:SetText("Advertise in chat channels", 1, 1, 1)
        tip:AddLine(ns.Shop.AdText(), 0.8, 0.8, 0.8, true)
        local wait = ns.Shop.AdWait()
        if wait > 0 then
            tip:AddLine("Ready again in " .. wait .. "s", 1, 0.5, 0.25)
        end
        local state, detail = ns.Shop.AdRepeatState()
        if state == "waiting" then
            tip:AddLine("Repeat: next advert due in " .. detail .. "s", 0.8, 0.8, 0.8, true)
        elseif state == "due" then
            tip:AddLine("Repeat: due. Your next key press or click on the world posts it.", 0.3, 1, 0.3, true)
        elseif state == "paused" then
            tip:AddLine("Repeat paused: " .. detail, 1, 0.5, 0.25, true)
        end
    end)
    bar.ad = ad
    UI.AdState()

    local call = flatButton(bar, "On call", false, "WootyPortalsOnCallSwitch")
    call:SetSize(56, 20)
    call:SetPoint("RIGHT", ad, "LEFT", -4, 0)
    call:SetScript("OnClick", function() ns.MageCalls.SetOnCall(not ns.onCall) end)
    tooltip(call, function(tip)
        tip:SetText("On call", 1, 1, 1)
        tip:AddLine("List your town and destinations for Wooty players. You choose which calls to accept. Starting a shift closes your shop.", 0.8, 0.8, 0.8, true)
    end)
    bar.onCall = call

    -- open / closed switch
    local toggle = flatButton(bar, "Open shop")
    toggle:SetSize(62, 20)
    toggle:SetPoint("RIGHT", call, "LEFT", -4, 0)
    toggle:SetScript("OnClick", function()
        ns.Channel.OnClick()
        ns.Shop.Toggle()
    end)
    tooltip(toggle, function(tip)
        tip:SetText(ns.open and "Shop is open" or "Shop is closed", 1, 1, 1)
        tip:AddLine("Click to " .. (ns.open and "stop" or "start") .. " inviting people who ask for a portal.", 0.8,
            0.8, 0.8, true)
    end)
    bar.toggle = toggle

    local title = label(bar, "GameFontHighlightSmall")
    title:SetPoint("TOPLEFT", 8, -(TOP_H + 2))
    title:SetWordWrap(true)
    title:SetTextColor(0.8, 0.8, 0.8)
    bar.title = title

    bar.gold = label(bar, "GameFontNormalSmall", "RIGHT")
    bar.gold:SetPoint("TOPRIGHT", -8, -(TOP_H + 2))
    bar.gold:SetTextColor(unpack(COLOR.gold))

    bar.empty = label(bar, "GameFontDisableSmall")
    bar.empty:SetPoint("TOPLEFT", 8, -(HEADER + 16))
    bar.empty:SetText("No portal spells found on this character.")
    bar.empty:Hide()

    -- the customer list: its own panel under the bar (2.3.0, Wooty Enchanting's)
    ticketFrame = CreateFrame("Frame", "WootyPortalsTickets", bar, "BackdropTemplate")
    ticketFrame:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -2)
    ticketFrame:SetSize(WIDTH, 1)
    skin(ticketFrame, COLOR.bg)
    ticketFrame:SetBackdropColor(COLOR.bg[1], COLOR.bg[2], COLOR.bg[3], barAlpha())
    ticketFrame:Hide()
    -- the column headings (2.2.0, idea from Khromium)
    heads = CreateFrame("Frame", nil, ticketFrame)
    heads.name = label(heads, "GameFontDisableSmall")
    heads.name:SetText("Player")
    heads.dest = label(heads, "GameFontDisableSmall")
    heads.dest:SetText("Going to")
    heads.status = label(heads, "GameFontDisableSmall", "RIGHT")
    heads.status:SetText("Status")
    bar.heads = heads
    local clear = CreateFrame("Button", nil, heads)
    clear:SetPoint("RIGHT", -LIST_INSET, 0)
    clear:SetSize(70, 14)
    clear.text = label(clear, "GameFontNormalSmall", "RIGHT")
    clear.text:SetAllPoints()
    clear.text:SetText("Clear demo")
    clear.text:SetTextColor(unpack(COLOR.accent))
    clear:SetScript("OnClick", function() UI.Demo(false) end)
    clear:Hide()
    heads.clear = clear
    positionHeads(WIDTH, minimumColumns())

    -- a new window size or UI scale changes the room for the list
    UIParent:HookScript("OnSizeChanged", function()
        if bar and reflowBar(true) then applyNames() end
    end)

    bar:SetShown(ns.db.barShown)
    UI.LayoutPortals()
    UI.Refresh()
    UI.RefreshSupply()
    UI.MinimapButton()
end

---------------------------------------------------------------------------
-- The minimap button and the game's add-on menu (the Addon Compartment).
-- Plain frames, no library. The button has the usual name, size and textures
-- so minimap add-ons that gather buttons (EllesmereUIMinimap and the like)
-- find and restyle it. Once one has taken it off the minimap it is theirs: it
-- is only placed while its parent is the minimap, and only shown or hidden
-- when it's made or the setting changes.
---------------------------------------------------------------------------
local minimapButton

-- Left-click opens the finder or toggles the shop bar. Right-click opens the character's settings.
local function menuClick(mouseButton)
    if not ns.db or not (bar or ns.customerMode) then
        return
    end
    if type(mouseButton) == "table" then
        mouseButton = mouseButton.buttonName -- newer clients' add-on menu passes the click's details
    end
    ns.Channel.OnClick()
    if ns.customerMode then
        if mouseButton == "RightButton" then ns.Customer.Settings() else ns.Customer.Open() end
        return
    end
    if mouseButton == "RightButton" then
        ns.Options.Toggle()
    else
        UI.ToggleBar()
    end
end

local function menuTooltip(tip, drag)
    tip:SetText("Wooty Portals", 1, 1, 1)
    tip:AddLine(ns.customerMode and "Left-click: find a mage" or "Left-click: show or hide the bar", 0.8, 0.8, 0.8)
    tip:AddLine("Right-click: settings", 0.8, 0.8, 0.8)
    if drag then
        tip:AddLine("Drag: move this button", 0.8, 0.8, 0.8)
    end
end

-- { top left, top right, bottom left, bottom right }: true where the
-- minimap's edge is round, for each name GetMinimapShape gives
local ROUND_CORNERS = {
    ROUND = { true, true, true, true },
    SQUARE = { false, false, false, false },
    ["CORNER-TOPLEFT"] = { true, false, false, false },
    ["CORNER-TOPRIGHT"] = { false, true, false, false },
    ["CORNER-BOTTOMLEFT"] = { false, false, true, false },
    ["CORNER-BOTTOMRIGHT"] = { false, false, false, true },
    ["SIDE-LEFT"] = { true, false, true, false },
    ["SIDE-RIGHT"] = { false, true, false, true },
    ["SIDE-TOP"] = { true, true, false, false },
    ["SIDE-BOTTOM"] = { false, false, true, true },
    ["TRICORNER-TOPLEFT"] = { true, true, true, false },
    ["TRICORNER-TOPRIGHT"] = { true, true, false, true },
    ["TRICORNER-BOTTOMLEFT"] = { true, false, true, true },
    ["TRICORNER-BOTTOMRIGHT"] = { false, true, true, true },
}

-- Where the button's centre goes, from the minimap's centre, for an angle in
-- degrees (0 right, 90 top) on a minimap of this shape and size: on the
-- circle 5 past a round edge, pushed out along the edge 5 past a square one.
-- An unknown shape counts as round.
function UI.MinimapOffset(angle, shape, width, height)
    local radians = math.rad(tonumber(angle) or 0)
    local x, y = math.cos(radians), math.sin(radians)
    local w, h = (tonumber(width) or 140) / 2 + 5, (tonumber(height) or 140) / 2 + 5
    local corner = (y > 0 and 1 or 3) + (x < 0 and 0 or 1)
    if (ROUND_CORNERS[shape] or ROUND_CORNERS.ROUND)[corner] then
        return x * w, y * h
    end
    local diagonal = math.sqrt(2)
    return math.max(-w, math.min(x * w * diagonal, w)), math.max(-h, math.min(y * h * diagonal, h))
end

local function minimapSettings()
    return ns.customerMode and ns.char.customer or ns.db
end

-- The faction's portal spell icon, or Wooty's own if picked in Settings (2.2.1).
function UI.MinimapIcon()
    if ns.db and ns.db.minimapIcon == "wooty" then
        return ns.ICON
    end
    return UnitFactionGroup("player") == "Alliance" and "Interface\\Icons\\Spell_Arcane_PortalStormwind"
        or "Interface\\Icons\\Spell_Arcane_PortalOrgrimmar"
end

local function placeMinimapButton()
    if minimapButton:GetParent() ~= Minimap then
        return -- another add-on has taken it into its own panel
    end
    local fine, shape = pcall(function()
        return GetMinimapShape and GetMinimapShape()
    end)
    local x, y = UI.MinimapOffset(minimapSettings().minimapAngle, fine and shape or "ROUND", Minimap:GetWidth(),
        Minimap:GetHeight())
    minimapButton:ClearAllPoints()
    minimapButton:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

-- while it's dragged: the angle from the minimap's centre to the cursor
local function followCursor()
    if minimapButton:GetParent() ~= Minimap then
        return
    end
    local centerX, centerY = Minimap:GetCenter()
    if not centerX then
        return
    end
    local cursorX, cursorY = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    minimapSettings().minimapAngle = math.deg(math.atan2(cursorY / scale - centerY, cursorX / scale - centerX)) % 360
    placeMinimapButton()
end

local function createMinimapButton()
    local button = CreateFrame("Button", "WootyPortalsMinimapButton", Minimap)
    minimapButton = button
    button:SetSize(31, 31)
    button:SetFrameStrata("MEDIUM")
    button:SetFrameLevel(Minimap:GetFrameLevel() + 8)

    local background = button:CreateTexture(nil, "BACKGROUND")
    background:SetSize(20, 20)
    background:SetPoint("TOPLEFT", 7, -5)
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    button.icon = button:CreateTexture(nil, "ARTWORK")
    button.icon:SetSize(20, 20)
    button.icon:SetPoint("TOPLEFT", 7, -5)
    button.icon:SetTexture(UI.MinimapIcon())
    button.icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)
    local border = button:CreateTexture(nil, "OVERLAY")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:SetScript("OnClick", function(_, mouseButton)
        menuClick(mouseButton)
    end)
    tooltip(button, function(tip)
        menuTooltip(tip, true)
    end, "ANCHOR_LEFT")
    -- dragged round the edge; "Lock the bar in place" is only the bar's
    button:RegisterForDrag("LeftButton")
    button:SetScript("OnDragStart", function(self)
        GameTooltip:Hide()
        self:SetScript("OnUpdate", followCursor)
    end)
    button:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    placeMinimapButton()
end

-- Applies the setting: makes the button the first time it's wanted (never
-- while it's off, so minimap add-ons don't gather it), then shows or hides
-- it with Show and Hide, which minimap add-ons watch (SetShown they don't).
function UI.MinimapButton()
    if not (Minimap and ns.db) then
        return
    end
    if not minimapButton then
        if not minimapSettings().minimapButton then
            return
        end
        createMinimapButton()
    end
    minimapButton.icon:SetTexture(UI.MinimapIcon())
    if minimapSettings().minimapButton then
        minimapButton:Show()
    else
        minimapButton:Hide()
    end
end

-- /wooty minimap
function UI.ToggleMinimapButton()
    minimapSettings().minimapButton = not minimapSettings().minimapButton
    UI.MinimapButton()
    ns.Print(minimapSettings().minimapButton and "Minimap button shown."
        or "Minimap button hidden. Type /wooty minimap to show it again.")
end

-- The game's add-on menu calls these by the names in WootyPortals.toc.
function WootyPortals_OnAddonCompartmentClick(_, mouseButton)
    menuClick(mouseButton)
end

function WootyPortals_OnAddonCompartmentEnter(_, menuButton)
    if not (ns.db and (bar or ns.customerMode)) or type(menuButton) ~= "table" or type(menuButton.GetObjectType) ~= "function" then
        return
    end
    GameTooltip:SetOwner(menuButton, "ANCHOR_LEFT")
    menuTooltip(GameTooltip, false)
    GameTooltip:Show()
end

function WootyPortals_OnAddonCompartmentLeave()
    if ns.db and (bar or ns.customerMode) then
        GameTooltip:Hide()
    end
end

---------------------------------------------------------------------------
-- The one-time "join the community channel?" question, in the settings
-- window's look. Join, Not now, or Escape, which closes it and answers nothing;
-- any close without an answer (the game's too) is passed to onDismiss.
---------------------------------------------------------------------------
local PROMPT_W, PROMPT_PAD, PROMPT_TITLE = 380, 18, 34
local PROMPT_TEXT_W = PROMPT_W - PROMPT_PAD * 2
local prompt

local function answer(callback)
    prompt.answered = true -- so OnHide doesn't take it for a dismissal
    prompt:Hide()
    callback() -- right in the click: joining a channel may need one
end

local function promptButton(title, color, hover, parent)
    local button = CreateFrame("Button", nil, parent or prompt, "BackdropTemplate")
    skin(button, color)
    button.text = label(button, "GameFontHighlight", "CENTER")
    button.text:SetAllPoints()
    button.text:SetText(title)
    button:SetScript("OnEnter", function(self)
        self:SetBackdropColor(unpack(hover))
    end)
    button:SetScript("OnLeave", function(self)
        self:SetBackdropColor(unpack(color))
    end)
    return button
end

-- A small window in the settings window's look: a title bar to drag it by,
-- closed by Escape. Returns the frame, its title bar and title.
local function dialog(name)
    local frame = CreateFrame("Frame", name, UIParent, "BackdropTemplate")
    frame:SetWidth(PROMPT_W)
    frame:SetPoint("CENTER", 0, 80)
    frame:SetFrameStrata("DIALOG")
    frame:SetClampedToScreen(true)
    skin(frame, { COLOR.bg[1], COLOR.bg[2], COLOR.bg[3], 0.97 })
    frame:EnableMouse(true)
    frame:SetMovable(true)
    frame:Hide()
    tinsert(UISpecialFrames, name)

    -- title bar, which is also the drag handle
    local titleBar = CreateFrame("Frame", nil, frame)
    titleBar:SetPoint("TOPLEFT", 1, -1)
    titleBar:SetPoint("TOPRIGHT", -1, -1)
    titleBar:SetHeight(PROMPT_TITLE)
    titleBar:EnableMouse(true)
    titleBar:RegisterForDrag("LeftButton")
    titleBar:SetScript("OnDragStart", function()
        frame:StartMoving()
    end)
    titleBar:SetScript("OnDragStop", function()
        frame:StopMovingOrSizing()
    end)
    local titleBg = titleBar:CreateTexture(nil, "BACKGROUND")
    titleBg:SetAllPoints()
    titleBg:SetColorTexture(COLOR.panel[1], COLOR.panel[2], COLOR.panel[3], 1)
    local accent = titleBar:CreateTexture(nil, "ARTWORK")
    accent:SetPoint("TOPLEFT")
    accent:SetPoint("TOPRIGHT")
    accent:SetHeight(2)
    accent:SetColorTexture(COLOR.accent[1], COLOR.accent[2], COLOR.accent[3], 1)
    local icon = titleBar:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("LEFT", 16, -1)
    icon:SetTexture(ns.ICON)
    icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    local title = label(titleBar, "GameFontNormalLarge")
    title:SetPoint("LEFT", icon, "RIGHT", 8, 0)
    title:SetText(UI.TITLE)
    return frame, titleBar, title
end

UI.Dialog = dialog

local function createPrompt()
    local titleBar, title
    prompt, titleBar, title = dialog("WootyPortalsChannelPrompt")
    prompt:SetScript("OnShow", function(self) -- also when a hidden UIParent comes back
        if self.onShown then
            self.onShown()
        end
    end)
    prompt:SetScript("OnHide", function(self)
        if self.answered or self:IsShown() then -- still shown: only a parent (UIParent) was hidden
            return
        end
        if self.onDismiss then
            self.onDismiss()
        end
    end)

    local heading = label(prompt, "GameFontNormal")
    heading:SetPoint("TOPLEFT", PROMPT_PAD, -(1 + PROMPT_TITLE + 16))
    heading:SetTextColor(unpack(COLOR.accent))
    heading:SetText("Join the community channel?")

    local body = label(prompt, "GameFontHighlight")
    body:SetPoint("TOPLEFT", heading, "BOTTOMLEFT", 0, -8)
    body:SetWidth(PROMPT_TEXT_W)
    body:SetWordWrap(true)
    body:SetJustifyV("TOP")
    body:SetSpacing(3)
    body:SetText("WootyPortals is a chat channel anyone can join. Many players post there looking for a portal, so it's a good place to find customers. Mages also swap tips, good spots and busy times.")

    local joinWidth = math.floor(PROMPT_TEXT_W * 0.6)
    prompt.join = promptButton("Join", tint(0.45), tint(0.6))
    prompt.join:SetBackdropBorderColor(unpack(COLOR.accent))
    prompt.join:SetSize(joinWidth, 28)
    prompt.join:SetPoint("TOPLEFT", body, "BOTTOMLEFT", 0, -16)
    prompt.join:SetScript("OnClick", function()
        answer(prompt.onJoin)
    end)
    prompt.notNow = promptButton("Not now", COLOR.panel, COLOR.hover)
    prompt.notNow:SetSize(PROMPT_TEXT_W - joinWidth - 8, 28)
    prompt.notNow:SetPoint("TOPLEFT", prompt.join, "TOPRIGHT", 8, 0)
    prompt.notNow:SetScript("OnClick", function()
        answer(prompt.onDecline)
    end)

    local hint = label(prompt, "GameFontHighlightSmall")
    hint:SetPoint("TOPLEFT", prompt.join, "BOTTOMLEFT", 0, -12)
    hint:SetTextColor(unpack(COLOR.dim))
    hint:SetText("Leave any time with |cff69ccf0/wooty channel off|r")

    function prompt.Reflow()
        local titleW, titleH = measure("GameFontNormalLarge", title:GetText())
        local width = math.max(PROMPT_W, titleW + 76)
        local textW = width - PROMPT_PAD * 2
        local headerH = math.max(PROMPT_TITLE, titleH + 18)
        prompt:SetWidth(width)
        titleBar:SetHeight(headerH)
        heading:ClearAllPoints()
        heading:SetPoint("TOPLEFT", PROMPT_PAD, -(1 + headerH + 16))
        heading:SetWidth(textW)
        heading:SetWordWrap(true)
        body:SetWidth(textW)
        hint:SetWidth(textW)
        hint:SetWordWrap(true)
        local joinW = math.floor(textW * 0.6)
        local buttonH = math.max(28, select(2, measure("GameFontHighlight")) + 12)
        prompt.join:SetSize(joinW, buttonH)
        prompt.notNow:SetSize(textW - joinW - 8, buttonH)
        prompt:SetHeight(1 + headerH + 16 + heading:GetStringHeight() + 8 + body:GetStringHeight() + 16 + buttonH + 12
            + hint:GetStringHeight() + 16)
    end
    prompt.Reflow()

    -- Enter answers Join. Without the propagate switch a keyboard-enabled
    -- frame would swallow every key, so old clients just don't get Enter.
    if prompt.SetPropagateKeyboardInput then
        prompt:SetScript("OnKeyDown", function(self, key)
            if not InCombatLockdown() then -- add-ons can't change this in combat
                self:SetPropagateKeyboardInput(key ~= "ENTER") -- Escape and the rest go on to the game
            end
            if key == "ENTER" then
                answer(self.onJoin)
            end
        end)
    end
end

function UI.ChannelPrompt(onJoin, onDecline, onDismiss, onShown)
    if not prompt then
        createPrompt()
    end
    prompt.onJoin, prompt.onDecline, prompt.onDismiss, prompt.onShown = onJoin, onDecline, onDismiss, onShown
    if prompt.SetPropagateKeyboardInput and not InCombatLockdown() then
        prompt:EnableKeyboard(true)
        prompt:SetPropagateKeyboardInput(true)
    end
    prompt.answered = false
    prompt.Reflow()
    prompt:Show()
end

function UI.ChannelPromptVisible()
    return prompt ~= nil and prompt:IsVisible() and true or false
end

UI.OnFontsChanged(function()
    if prompt then prompt.Reflow() end
end)

---------------------------------------------------------------------------
-- The one-time "Count me" notice (2.8.2, Cities.lua says when). Only a click
-- answers it: OK and the x are yes, "Turn it off" is no. However else it closes
-- (Escape, a loading screen, a stun, another window) it's unanswered.
---------------------------------------------------------------------------
local counting

-- A question with a heading, words, two buttons, an x and a line under them.
-- words: { name, heading, body, yes, no, hint }; yes, no and x: what each click does.
local function createQuestion(words, yes, no, x)
    local frame, titleBar, title = dialog(words.name)

    local heading = label(frame, "GameFontNormal")
    heading:SetTextColor(unpack(COLOR.accent))
    heading:SetWordWrap(true)
    heading:SetText(words.heading)
    local body = label(frame, "GameFontHighlight")
    body:SetPoint("TOPLEFT", heading, "BOTTOMLEFT", 0, -8)
    body:SetWordWrap(true)
    body:SetJustifyV("TOP")
    body:SetSpacing(3)
    body:SetText(words.body)
    frame.ok = promptButton(words.yes, tint(0.45), tint(0.6), frame)
    frame.ok:SetBackdropBorderColor(unpack(COLOR.accent))
    frame.ok:SetPoint("TOPLEFT", body, "BOTTOMLEFT", 0, -16)
    frame.ok:SetScript("OnClick", yes)
    frame.off = promptButton(words.no, COLOR.panel, COLOR.hover, frame)
    frame.off:SetPoint("TOPLEFT", frame.ok, "TOPRIGHT", 8, 0)
    frame.off:SetScript("OnClick", no)
    frame.close = promptButton("x", COLOR.panel, COLOR.hover, titleBar)
    frame.close:SetPoint("RIGHT", -7, -1)
    frame.close:SetScript("OnClick", x)
    local hint = label(frame, "GameFontHighlightSmall")
    hint:SetPoint("TOPLEFT", frame.ok, "BOTTOMLEFT", 0, -12)
    hint:SetTextColor(unpack(COLOR.dim))
    hint:SetWordWrap(true)
    hint:SetText(words.hint)

    function frame.Reflow()
        local titleW, titleH = measure("GameFontNormalLarge", title:GetText())
        local xW, xH = measure("GameFontHighlight", "x")
        local close = math.max(20, xW + 12, xH + 4)
        local yesW, wordH = measure("GameFontHighlight", words.yes)
        local okW = math.max(yesW, (measure("GameFontHighlight", words.no)))
        local width = math.max(PROMPT_W, 44 + titleW + 12 + close + 8, (okW + 24) * 2 + 8 + PROMPT_PAD * 2)
        local textW = width - PROMPT_PAD * 2
        local headerH = math.max(PROMPT_TITLE, titleH + 18, close + 8)
        frame:SetWidth(width)
        titleBar:SetHeight(headerH)
        frame.close:SetSize(close, close)
        heading:ClearAllPoints()
        heading:SetPoint("TOPLEFT", PROMPT_PAD, -(1 + headerH + 16))
        for _, line in ipairs({ heading, body, hint }) do line:SetWidth(textW) end
        local buttonW, buttonH = math.floor((textW - 8) / 2), math.max(28, wordH + 12)
        frame.ok:SetSize(buttonW, buttonH)
        frame.off:SetSize(buttonW, buttonH)
        frame:SetHeight(1 + headerH + 16 + heading:GetStringHeight() + 8 + body:GetStringHeight() + 16 + buttonH + 12
            + hint:GetStringHeight() + 16)
    end
    return frame
end

function UI.CountNotice()
    counting = counting or createQuestion({
        name = "WootyPortalsCountNotice", heading = "Count me", yes = "OK", no = "Turn it off",
        body = "Your open shop can now count on the Cities tab. Other Wooty players' add-ons receive your character name, city and Wooty version. The tab only shows a number.",
        hint = "OK or the x turns it on. Escape closes this without an answer. Change it any time on the Cities tab: |cff69ccf0/wooty cities|r",
    }, function() ns.Cities.Decide(true) end, function() ns.Cities.Decide(false) end, function() ns.Cities.Decide(true) end)
    counting.Reflow()
    counting:Show()
end

-- "Let customers see you in Find a mage?" (2.12.0): only Yes, list me is a yes.
-- However else it closes is a no, unless Wooty or a loading screen closed it.
local listing

function UI.ListQuestion()
    if not listing then
        local function no() ns.Cities.DecideListing(false) end
        listing = createQuestion({
            name = "WootyPortalsListQuestion", heading = "Let customers see you in Find a mage?", yes = "Yes, list me", no = "No thanks",
            body = "Wooty tells your customers it finds mages for them. Say yes and they can find you while your shop is open: your name and city. You're also counted on the Cities tab.",
            hint = "Closing this counts as no. Change it any time on the Cities tab: |cff69ccf0/wooty cities|r",
        }, function() ns.Cities.DecideListing(true) end, no, no)
        listing:SetScript("OnHide", function(self)
            -- still shown: only the whole interface went (Alt+Z), and it comes back with it
            if self:IsShown() or not self.waiting then return end
            self.waiting = false
            ns.Cities.QuestionClosed()
        end)
    end
    listing.Reflow()
    listing.waiting = true
    listing:Show()
end

-- Either of the two is up.
function UI.CountNoticeShown()
    return (counting ~= nil and counting:IsShown() or listing ~= nil and listing:IsShown()) and true or false
end

-- Closing them here is no answer by itself.
function UI.HideCountNotice()
    if counting then counting:Hide() end
    if listing then
        listing.waiting = false
        listing:Hide()
    end
end

UI.OnFontsChanged(function()
    if counting then counting.Reflow() end
    if listing then listing.Reflow() end
end)

---------------------------------------------------------------------------
-- Release notes share the dialog style. Only the history scrolls, so the
-- version switch and dismissal stay reachable with long notes or large fonts.
---------------------------------------------------------------------------
local news

function UI.ReadNews()
    if not news then return end
    local count, unread = ns.UnseenReleases()
    if news.mode ~= "latest" or (count == 1 and unread[ns.VERSION]) then ns.MarkNewsSeen() end
end

-- Draw the arrows and slider thumb with solid textures. The stock scroll
-- template's button art is missing on some Forever clients.
local function newsScrollBar(scroll, parent)
    local rail = CreateFrame("Frame", nil, parent)
    rail:SetWidth(16)
    rail:SetPoint("TOPLEFT", scroll, "TOPRIGHT", 4, 0)
    rail:SetPoint("BOTTOMLEFT", scroll, "BOTTOMRIGHT", 4, 0)

    local slider = CreateFrame("Slider", nil, rail, "BackdropTemplate")
    skin(slider, { 0.055, 0.065, 0.085, 1 })
    slider:SetOrientation("VERTICAL")
    slider:SetPoint("TOPLEFT", 0, -17)
    slider:SetPoint("BOTTOMRIGHT", 0, 17)
    local thumb = slider:CreateTexture(nil, "ARTWORK")
    thumb:SetColorTexture(unpack(COLOR.thumb))
    slider:SetThumbTexture(thumb)
    local grip = slider:CreateTexture(nil, "OVERLAY")
    grip:SetColorTexture(unpack(COLOR.grip))
    grip:SetSize(6, 2)
    grip:SetPoint("CENTER", thumb, "CENTER")
    slider:SetScript("OnValueChanged", function(_, value) scroll:SetVerticalScroll(value) end)

    local function step(delta)
        slider:SetValue(slider:GetValue() + delta * 40)
    end
    local function arrow(anchor, direction)
        local button = CreateFrame("Button", nil, rail, "BackdropTemplate")
        skin(button, COLOR.panel)
        button:SetSize(16, 16)
        button:SetPoint(anchor)
        for i = 0, 3 do
            local line = button:CreateTexture(nil, "ARTWORK")
            line:SetColorTexture(unpack(COLOR.accent))
            line:SetSize(2 + i * 2, 1)
            line:SetPoint("CENTER", 0, direction * (i - 1.5))
        end
        button:SetScript("OnClick", function() step(direction) end)
        return button
    end
    rail.up, rail.down = arrow("TOP", -1), arrow("BOTTOM", 1)
    local function wheel(_, delta) step(-delta) end
    for _, frame in ipairs({scroll, rail}) do
        frame:EnableMouseWheel(true)
        frame:SetScript("OnMouseWheel", wheel)
    end
    function rail.Layout(height, view)
        rail:SetShown(height > view)
        local track = math.max(1, view - 34)
        local fraction = math.min(1, view / math.max(1, height))
        thumb:SetSize(10, math.min(track, math.max(12, math.floor(track * fraction + 0.5))))
        slider:SetMinMaxValues(0, math.max(0, height - view))
    end
    return rail, slider
end

local function createNews()
    local titleBar, title
    news, titleBar, title = dialog("WootyPortalsWhatsNew")
    local heading = label(news, "GameFontNormal")
    heading:SetTextColor(unpack(COLOR.accent))
    heading:SetWordWrap(true)

    local scroll = CreateFrame("ScrollFrame", "WootyPortalsNewsScroll", news)
    scroll:SetPoint("TOPLEFT", heading, "BOTTOMLEFT", 0, -8)
    local rail, slider = newsScrollBar(scroll, news)
    news.scroll, news.rail = scroll, rail
    local content = CreateFrame("Frame", nil, scroll)
    scroll:SetScrollChild(content)
    local sections = {}
    local role = ns.customerMode and "customer" or "mage"
    for _, release in ipairs(ns.NEWS_HISTORY) do
        local section = CreateFrame("Frame", nil, content)
        sections[#sections + 1] = section
        section.heading = label(section, "GameFontNormal")
        section.heading:SetPoint("TOPLEFT")
        section.heading:SetText(release.version)
        section.body = label(section, "GameFontHighlight")
        section.body:SetWordWrap(true)
        section.body:SetJustifyV("TOP")
        section.body:SetSpacing(3)
        local lines, previous = {}, section.body
        section.actions = {}
        for _, entry in ipairs(release) do
            local note = type(entry) == "string" and entry or entry[role]
            if note then
                lines[#lines + 1] = "|cff" .. UI.ACCENT_HEX .. "-|r " .. (type(note) == "string" and note or note.text)
                if type(note) == "table" and note.open then
                    local action = promptButton(note.button, COLOR.panel, COLOR.hover, section)
                    action:SetPoint("TOPLEFT", previous, "BOTTOMLEFT", 0, -6)
                    action:SetScript("OnClick", function()
                        UI.ReadNews()
                        news:Hide()
                        note.open()
                    end)
                    section.actions[#section.actions + 1] = action
                    previous = action
                end
            end
        end
        section.body:SetText(#lines > 0 and table.concat(lines, "\n\n") or "No changes for your role in this version.")
    end
    news.sections = sections
    news.ok = promptButton("Got it", tint(0.45), tint(0.6), news)
    news.ok:SetBackdropBorderColor(unpack(COLOR.accent))
    news.ok:SetPoint("TOPLEFT", scroll, "BOTTOMLEFT", 0, -12)
    news.ok:SetScript("OnClick", function()
        UI.ReadNews()
        news:Hide()
    end)
    news.history = promptButton("Show all versions", COLOR.panel, COLOR.hover, news)
    news.history:SetPoint("TOPLEFT", news.ok, "TOPRIGHT", 8, 0)
    news.history:SetScript("OnClick", function()
        UI.WhatsNew(news.mode == "all" and "latest" or "all")
    end)
    local hint = label(news, "GameFontHighlightSmall")
    hint:SetPoint("TOPLEFT", news.ok, "BOTTOMLEFT", 0, -8)
    hint:SetTextColor(unpack(COLOR.dim))
    hint:SetWordWrap(true)

    function news.Reflow()
        local screenWidth, screenHeight = UIParent:GetWidth(), UIParent:GetHeight()
        local _, titleH = measure("GameFontNormalLarge", title:GetText())
        local buttonH = math.max(28, select(2, measure("GameFontHighlight")) + 12)
        local buttonW = measure("GameFontHighlight", news.history.text:GetText()) + 24
        local okWidth = math.max(85, measure("GameFontHighlight", "Got it") + 24)
        local width = math.min(screenWidth * 0.95, math.max(490, buttonW + okWidth + 8 + PROMPT_PAD * 2))
        local textW = width - PROMPT_PAD * 2
        local headerH = math.max(PROMPT_TITLE, titleH + 18)
        titleBar:SetHeight(headerH)
        heading:ClearAllPoints()
        heading:SetPoint("TOPLEFT", PROMPT_PAD, -(1 + headerH + 10))
        heading:SetWidth(textW)
        hint:SetWidth(textW)
        news.ok:SetSize(okWidth, buttonH)
        news.history:SetSize(math.min(buttonW, textW - okWidth - 8), buttonH)
        local column = textW - 20
        local height = 0
        for _, section in ipairs(sections) do
            if section:IsShown() then
                section:ClearAllPoints()
                section:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -height)
                section.body:ClearAllPoints()
                local header = 0
                if section.heading:IsShown() then
                    header = section.heading:GetStringHeight() + 4
                    section.body:SetPoint("TOPLEFT", section.heading, "BOTTOMLEFT", 0, -4)
                else
                    section.body:SetPoint("TOPLEFT", section)
                end
                section.body:SetWidth(column)
                for _, action in ipairs(section.actions) do
                    action:SetSize(math.min(column, measure("GameFontHighlight", action.text:GetText()) + 24), buttonH)
                end
                local rowH = header + section.body:GetStringHeight() + #section.actions * (buttonH + 6)
                section:SetSize(column, rowH)
                height = height + rowH + 16
            end
        end
        height = math.max(1, height - 16)
        content:SetSize(column, height)
        local chrome = 1 + headerH + 10 + heading:GetStringHeight() + 8 + 12 + buttonH + 8 + hint:GetStringHeight() + 12
        -- Extremely short screens still need a readable row between the
        -- heading and footer. Shrink the dialog only when they cannot fit.
        local cap = screenHeight * 0.6
        local scale = math.min(1, cap / (chrome + buttonH * 2))
        news:SetScale(scale)
        local view = math.min(height, cap / scale - chrome)
        scroll:SetSize(column, view)
        scroll:UpdateScrollChildRect()
        rail.Layout(height, view)
        news:SetSize(width, chrome + view)
    end
    UIParent:HookScript("OnSizeChanged", function(_, width, height)
        if news:IsShown() and width > 0 and height > 0 then news.Reflow() end
    end)
    function news.SetMode(mode)
        news.mode = mode
        local since = ns.NewsSince()
        local _, unread = ns.UnseenReleases()
        local count, version = 0, nil
        for i, section in ipairs(sections) do
            local v = section.heading:GetText()
            local visible = mode == "all" or (mode == "latest" and i == 1) or (mode == "update" and unread[v])
            section:SetShown(not not visible)
            if visible then count, version = count + 1, v end
        end
        for _, section in ipairs(sections) do section.heading:SetShown(count > 1) end
        local summary = "Recent updates"
        if count == 1 then summary = "What's new in " .. version
        elseif mode == "all" then summary = "All versions"
        elseif type(since) == "string" and since:match("^%d+%.%d+%.%d+$") then summary = "What's new since " .. since end
        hint:SetText(mode == "all" and "See this again with |cff69ccf0/wooty new|r" or "Missed an update? Click Show all versions.")
        heading:SetText(summary)
        news.history.text:SetText(mode == "all" and "Latest version" or "Show all versions")
        news.Reflow()
        slider:SetValue(0)
        scroll:SetVerticalScroll(0)
    end
end

function UI.WhatsNew(mode)
    if not news then createNews() end
    news.SetMode(mode or "latest")
    news:Show()
    if ns.Cities then ns.Cities.StandAside() end
    if mode ~= "update" then UI.ReadNews() end
end

-- open, even while the whole UI is hidden (Alt+Z)
function UI.WhatsNewShown()
    return news ~= nil and news:IsShown() and true or false
end

function UI.WhatsNewVisible()
    return news ~= nil and news:IsVisible() and true or false
end

UI.OnFontsChanged(function()
    if news then news.Reflow() end
end)
