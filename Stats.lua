-- Stats.lua: records sales, requests and open time, and turns them into a
-- report about where, when and what to sell.
local ADDON, ns = ...
local Stats = {}
ns.Stats = Stats

local MAX_SALES = 3000
local MAX_REQUESTS = 3000
local MAX_ACTIVITY = 60
local WEEKDAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

local function data()
    return ns.db.stats
end

local function push(list, entry, cap)
    list[#list + 1] = entry
    while #list > cap do
        table.remove(list, 1)
    end
end

-- A tip landed. entry: { n = name, c = class, d = destination, tip = copper, src = channel }
function Stats.Sale(entry, buyer)
    -- An explicit false is an anonymous trade or a manual tip without a name.
    if buyer == nil then buyer = entry.n end
    entry.t = time()
    entry.z = ns.MyCity() or ns.MyZone()
    push(data().sales, entry, MAX_SALES)
    if ns.Board then ns.Board.RecordSale(entry, buyer) end
end

-- A portal was cast for the shop, which used up one rune (none when runesFree).
-- Returns the entry, so the cost can be put right once the bags show what it used.
function Stats.Cast(destination)
    local entry = { t = time(), z = ns.MyCity() or ns.MyZone(), d = destination,
                    c = ns.Shop.PortalsFree() and 0 or (ns.db.runeCost or 0) }
    push(data().casts, entry, MAX_SALES)
    return entry
end

-- Runes bought from a vendor: how many, and what each cost.
function Stats.RunesBought(count, each)
    push(data().runeBuys, { t = time(), n = count, c = each or 0 }, MAX_SALES)
end

-- Portals cast before casts were being recorded: count of them, dated to the
-- first tip on record so profit covers the same period as the tips.
function Stats.BackfillCasts(count)
    local stats = data()
    local first = (stats.sales[1] and stats.sales[1].t) or time()
    if stats.casts[1] and stats.casts[1].t < first then
        first = stats.casts[1].t
    end
    for _ = 1, count do
        table.insert(stats.casts, 1, { t = first, c = ns.db.runeCost or 0, old = true })
    end
end

-- A portal request was seen, whether or not it was served.
-- entry: { src = channel, o = origin, d = destination, r = result code }
function Stats.Request(entry)
    entry.t = time()
    entry.z = ns.MyCity() or ns.MyZone()
    push(data().requests, entry, MAX_REQUESTS)
end

-- step: invited, joined, paid, travelled, noshow
function Stats.Funnel(step)
    local funnel = data().funnel
    funnel[step] = (funnel[step] or 0) + 1
end

-- Called while the shop is open so earnings can be compared per hour open.
function Stats.OpenTime(seconds)
    if ns.Board then ns.Board.OpenTime(seconds) end
    local zone = ns.MyCity() or ns.MyZone()
    local hour = tonumber(date("%H"))
    local stats = data()
    stats.open[zone] = (stats.open[zone] or 0) + seconds
    stats.openHour[hour] = (stats.openHour[hour] or 0) + seconds
end

-- Remembers what the addon decided about a chat line, for the Activity tab.
-- Returns the record, so a decision that changes (an invite the game refused) can be corrected.
function Stats.Activity(sender, src, message, decision)
    local entry = { t = time(), n = sender, src = src, m = message, r = decision }
    push(data().activity, entry, MAX_ACTIVITY)
    return entry
end

-- Spreadsheet text (CSV) for copying out of the game. kind: "sales" or "requests".
function Stats.Export(kind)
    local function cell(value)
        value = tostring(value == nil and "" or value)
        if value:find('[,"\n]') then
            value = '"' .. value:gsub('"', '""') .. '"'
        end
        return value
    end
    local function row(...)
        local cells = { ... }
        for i = 1, select("#", ...) do
            cells[i] = cell(cells[i])
        end
        return table.concat(cells, ",")
    end

    local lines = {}
    if kind == "requests" then
        lines[1] = "date,time,weekday,player,class,channel,from,to,my_location,result"
        for _, r in ipairs(data().requests) do
            lines[#lines + 1] = row(date("%Y-%m-%d", r.t), date("%H:%M", r.t), date("%a", r.t), r.n, r.c, r.src, r.o, r.d,
                r.z, r.r)
        end
    else
        lines[1] = "date,time,weekday,customer,class,destination,my_location,source,tip_copper,tip_gold"
        for _, s in ipairs(data().sales) do
            lines[#lines + 1] = row(date("%Y-%m-%d", s.t), date("%H:%M", s.t), date("%a", s.t), s.n, s.c, s.d, s.z,
                s.src, s.tip, string.format("%.4f", (s.tip or 0) / 10000))
        end
    end
    return table.concat(lines, "\n"), #lines - 1
end

-- The Stats page report as plain text, worded exactly as shown in game.
function Stats.ExportReport()
    local lines = { "Wooty Portals stats, " .. date("%Y-%m-%d %H:%M"), "" }
    for _, line in ipairs(Stats.Report()) do
        lines[#lines + 1] = line:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("^%s+$", "")
    end
    return table.concat(lines, "\n")
end

function Stats.Reset()
    local stats = data()
    stats.sales, stats.requests, stats.open, stats.openHour, stats.funnel = {}, {}, {}, {}, { since = time() }
    stats.casts, stats.runeBuys = {}, {}
end

function Stats.Today()
    local today = date("%Y-%m-%d")
    local gold, count = 0, 0
    local sales = data().sales
    for i = #sales, 1, -1 do
        local sale = sales[i]
        if date("%Y-%m-%d", sale.t) ~= today then
            break
        end
        gold = gold + sale.tip
        count = count + 1
    end
    return gold, count
end

local function bucket(map, key)
    key = key or "Unknown"
    local entry = map[key]
    if not entry then
        entry = { key = key, gold = 0, count = 0 }
        map[key] = entry
    end
    return entry
end

local function sorted(map, field)
    local list = {}
    for _, entry in pairs(map) do
        list[#list + 1] = entry
    end
    table.sort(list, function(a, b)
        if a[field] ~= b[field] then
            return a[field] > b[field]
        end
        return tostring(a.key) < tostring(b.key)
    end)
    return list
end

local function duration(seconds)
    seconds = seconds or 0
    if seconds >= 3600 then
        return string.format("%.1fh", seconds / 3600)
    end
    return string.format("%dm", math.floor(seconds / 60))
end

local function perHour(gold, seconds)
    if not seconds or seconds < 60 then
        return nil
    end
    return gold / (seconds / 3600)
end

local function percent(part, whole)
    if not whole or whole == 0 then
        return "-"
    end
    return string.format("%d%%", math.floor(part / whole * 100 + 0.5))
end

local GOLD = "|cffffd100"
local DIM = "|cff9d9d9d"
local HEAD = "|cff69ccf0"

-- Returns the whole report as a list of text lines.
function Stats.Report()
    local stats = data()
    local sales, requests = stats.sales, stats.requests
    local lines = {}
    local function add(text)
        lines[#lines + 1] = text or " "
    end

    local now = time()
    local today = date("%Y-%m-%d")
    local total, todayGold, todayCount, weekGold, weekCount = 0, 0, 0, 0, 0
    local byDest, byZone, byHour, byDay, byCustomer = {}, {}, {}, {}, {}

    for _, sale in ipairs(sales) do
        total = total + sale.tip
        if date("%Y-%m-%d", sale.t) == today then
            todayGold = todayGold + sale.tip
            todayCount = todayCount + 1
        end
        if now - sale.t <= 7 * 86400 then
            weekGold = weekGold + sale.tip
            weekCount = weekCount + 1
        end
        for _, pair in ipairs({
            { byDest, sale.d or "Not recorded" }, { byZone, sale.z }, { byHour, tonumber(date("%H", sale.t)) },
            { byDay, tonumber(date("%w", sale.t)) + 1 }, { byCustomer, sale.n },
        }) do
            local entry = bucket(pair[1], pair[2])
            entry.gold = entry.gold + sale.tip
            entry.count = entry.count + 1
        end
    end

    local openTotal = 0
    for _, seconds in pairs(stats.open) do
        openTotal = openTotal + seconds
    end

    add(HEAD .. "Earnings|r")
    add(string.format("Today: %s%s|r from %d tips", GOLD, ns.Money(todayGold), todayCount))
    add(string.format("Last 7 days: %s%s|r from %d tips", GOLD, ns.Money(weekGold), weekCount))
    add(string.format("All time: %s%s|r from %d tips", GOLD, ns.Money(total), #sales))
    if #sales > 0 then
        add(string.format("Average tip: %s%s|r", GOLD, ns.Money(total / #sales)))
    end
    local rate = perHour(total, openTotal)
    if rate then
        add(string.format("Shop open for %s, earning %s%s|r per hour open", duration(openTotal), GOLD, ns.Money(rate)))
    end

    -- Profit: tips minus the runes the portals used up. Runes are only known
    -- from the first recorded cast, so "since" compares like with like.
    local casts = stats.casts or {}
    add()
    add(HEAD .. "Portals and runes|r")
    do
        local castsToday, bought, boughtToday, spent = 0, 0, 0, 0
        for _, cast in ipairs(casts) do
            if date("%Y-%m-%d", cast.t) == today then
                castsToday = castsToday + 1
            end
        end
        for _, buy in ipairs(stats.runeBuys or {}) do
            bought = bought + buy.n
            spent = spent + buy.n * (buy.c or 0)
            if date("%Y-%m-%d", buy.t) == today then
                boughtToday = boughtToday + buy.n
            end
        end
        add(string.format("Portals cast: %d today, %d all time", castsToday, #casts))
        add(string.format("Runes bought: %d today, %d all time (%s spent)", boughtToday, bought, ns.Money(spent)))
        add(string.format("Runes in your bags now: %d, at %s each", ns.Shop.RuneCount(), ns.Money(ns.db.runeCost or 0)))
    end

    add()
    add(HEAD .. "Profit after runes|r")
    if #casts == 0 then
        add(string.format("%sNo portals recorded yet. Each one will be counted at %s from now on.|r", DIM,
            ns.Money(ns.db.runeCost or 0)))
    else
        local since = casts[1].t
        local castsToday, costToday, costSince, tipsSince = 0, 0, 0, 0
        for _, cast in ipairs(casts) do
            costSince = costSince + (cast.c or 0)
            if date("%Y-%m-%d", cast.t) == today then
                castsToday = castsToday + 1
                costToday = costToday + (cast.c or 0)
            end
        end
        for _, sale in ipairs(sales) do
            if sale.t >= since then
                tipsSince = tipsSince + sale.tip
            end
        end
        local function signed(copper)
            return (copper < 0 and "-" or "") .. ns.Money(math.abs(copper))
        end
        add(string.format("Today: %d portals cast, runes cost %s. Tips %s, profit %s%s|r", castsToday,
            ns.Money(costToday), ns.Money(todayGold), GOLD, signed(todayGold - costToday)))
        add(string.format("Since %s: %d portals, runes cost %s. Tips %s, profit %s%s|r", date("%d %b", since), #casts,
            ns.Money(costSince), ns.Money(tipsSince), GOLD, signed(tipsSince - costSince)))
        add(string.format("Average per portal: %s in tips against a %s rune", ns.Money(tipsSince / #casts),
            ns.Money(costSince / #casts)))
    end

    local funnel = stats.funnel
    if (funnel.invited or 0) + (funnel.handJoined or 0) > 0 then
        add()
        add(HEAD .. "Customers" .. (funnel.since and (" since " .. date("%d %b", funnel.since)) or "") .. "|r")
        add(string.format("Auto-invited %d  >  joined %d (%s)  >  tipped %d (%s of joined)", funnel.invited or 0,
            funnel.joined or 0, percent(funnel.joined or 0, funnel.invited), funnel.paid or 0,
            percent(funnel.paid or 0, funnel.joined)))
        if (funnel.handJoined or 0) > 0 then
            add(string.format("Invited by hand: %d joined, %d tipped (%s)", funnel.handJoined, funnel.handPaid or 0,
                percent(funnel.handPaid or 0, funnel.handJoined)))
        end
        add(string.format("%sNever joined or left without a portal: %d|r", DIM, funnel.noshow or 0))
    end

    -- Demand: every request seen, served or not.
    local demandDest, demandOrigin, demandSource, missedDest = {}, {}, {}, {}
    local counted = {}
    for _, request in ipairs(requests) do
        -- one person repeating the same line every minute is one request, and
        -- a class you never invite (another mage advertising) is not demand
        local key = request.n and (request.n .. "|" .. (request.o or "") .. "|" .. (request.d or ""))
        if request.r == "class" or (key and counted[key]) then
            request = { src = request.src }
        elseif key then
            counted[key] = true
        end
        if request.d then
            bucket(demandDest, request.d).count = bucket(demandDest, request.d).count + 1
        end
        bucket(demandSource, request.src).count = bucket(demandSource, request.src).count + 1
        if request.r == "origin" and request.o then
            bucket(demandOrigin, request.o).count = bucket(demandOrigin, request.o).count + 1
        elseif request.r == "dest_off" and request.d then
            bucket(missedDest, request.d).count = bucket(missedDest, request.d).count + 1
        end
    end

    -- Advice, once there is enough to go on.
    local advice = {}
    if #sales >= 10 then
        local bestDest
        for _, entry in ipairs(sorted(byDest, "gold")) do
            if entry.key ~= "Not recorded" then
                bestDest = entry
                break
            end
        end
        if bestDest then
            advice[#advice + 1] = string.format("Best earner: portals to %s (%s over %d tips).", bestDest.key,
                ns.Money(bestDest.gold), bestDest.count)
        end
        local bestZone, bestZoneRate
        for zone, entry in pairs(byZone) do
            local zoneRate = perHour(entry.gold, stats.open[zone])
            if zoneRate and (stats.open[zone] or 0) >= 900 and (not bestZoneRate or zoneRate > bestZoneRate) then
                bestZone, bestZoneRate = zone, zoneRate
            end
        end
        if bestZone then
            advice[#advice + 1] = string.format("Best place to stand: %s (%s per hour open).", bestZone,
                ns.Money(bestZoneRate))
        end
        local bestHour, bestHourRate
        for hour, entry in pairs(byHour) do
            local hourRate = perHour(entry.gold, stats.openHour[hour])
            if hourRate and (stats.openHour[hour] or 0) >= 900 and (not bestHourRate or hourRate > bestHourRate) then
                bestHour, bestHourRate = hour, hourRate
            end
        end
        if bestHour then
            advice[#advice + 1] = string.format("Best hour: %02d:00 (%s per hour open).", bestHour,
                ns.Money(bestHourRate))
        end
    end
    local topOrigin = sorted(demandOrigin, "count")[1]
    if topOrigin and topOrigin.count >= 5 then
        advice[#advice + 1] = string.format("%d people asked for a portal from %s while you were elsewhere.",
            topOrigin.count, topOrigin.key)
    end
    local topMissed = sorted(missedDest, "count")[1]
    if topMissed and topMissed.count >= 3 then
        advice[#advice + 1] = string.format("%d people wanted %s, which you are not selling.", topMissed.count,
            topMissed.key)
    end
    add()
    add(HEAD .. "What to do|r")
    if #advice == 0 then
        add(DIM .. "Not enough data yet. Advice appears after about 10 tips.|r")
    else
        for _, line in ipairs(advice) do
            add(line)
        end
    end

    local function section(title, map, label, extra)
        local list = sorted(map, "gold")
        if #list == 0 then
            return
        end
        add()
        add(HEAD .. title .. "|r")
        for index, entry in ipairs(list) do
            if index > 12 then
                break
            end
            add(string.format("%s: %s%s|r, %d %s, avg %s%s", label and label(entry.key) or tostring(entry.key),
                GOLD, ns.Money(entry.gold), entry.count, entry.count == 1 and "tip" or "tips",
                ns.Money(entry.gold / entry.count), extra and extra(entry) or ""))
        end
    end

    section("By destination", byDest)
    section("By location", byZone, nil, function(entry)
        local zoneRate = perHour(entry.gold, stats.open[entry.key])
        return zoneRate and string.format(", %s/hr over %s open", ns.Money(zoneRate), duration(stats.open[entry.key]))
                   or ""
    end)
    section("By hour of day", byHour, function(hour)
        return string.format("%02d:00", hour)
    end, function(entry)
        local hourRate = perHour(entry.gold, stats.openHour[entry.key])
        return hourRate and string.format(", %s/hr over %s open", ns.Money(hourRate),
            duration(stats.openHour[entry.key])) or ""
    end)
    section("By weekday", byDay, function(day)
        return WEEKDAYS[day] or "?"
    end)
    section("Top customers", byCustomer)

    -- who went through without tipping (Shop.NonTippers): a list to act on later
    local nonTippers = ns.Shop and ns.Shop.NonTippers and ns.Shop.NonTippers() or {}
    if #nonTippers > 0 then
        add()
        add(HEAD .. "Went through without tipping|r")
        for index, entry in ipairs(nonTippers) do
            if index > 25 then
                add(DIM .. string.format("and %d more", #nonTippers - 25) .. "|r")
                break
            end
            add(string.format("%s: %d portal%s without a tip, last on %s%s", entry.name, entry.n,
                entry.n == 1 and "" or "s", date("%d %b", entry.last), entry.blocked and (DIM .. " (blocked)|r") or ""))
        end
        add(DIM .. "Block one with /wooty block <name>, or all of them with the button above. Forgotten after 90 days.|r")
    end

    local function countSection(title, map)
        local list = sorted(map, "count")
        if #list == 0 then
            return
        end
        add()
        add(HEAD .. title .. "|r")
        local parts = {}
        for index, entry in ipairs(list) do
            if index > 12 then
                break
            end
            parts[#parts + 1] = string.format("%s %d", tostring(entry.key), entry.count)
        end
        add(table.concat(parts, ", "))
    end

    countSection("Requests seen, by destination wanted", demandDest)
    countSection("Requests skipped because they were in another city", demandOrigin)
    countSection("Requests for portals you are not selling", missedDest)
    countSection("Requests by chat channel", demandSource)

    return lines
end
