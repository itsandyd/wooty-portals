-- Match.lua: reads a chat line and decides whether it is a portal request
-- worth an invite. Pure Lua with no game API calls, so it can be tested
-- outside the client.
local ADDON, ns = ...
local Match = {}
ns.Match = Match

local function set(list)
    local out = {}
    for _, word in ipairs(list) do
        out[word] = true
    end
    return out
end

local SERVICE = set { "port", "portal", "ports", "portals", "porting", "prt", "tele", "teleport", "tp", "protal",
                      "portla", "pport", "pportal", "porta", "porty", "poratl", "portail", "potral" }
local STRONG_INTENT = set { "wtb", "lf", "lfm", "need", "needs", "looking", "buying", "buy", "want", "wanting",
                            "seeking", "paying", "purchasing", "ltb" }
local SOFT_INTENT = set { "anyone", "any", "can", "could", "pls", "plz", "please", "tip", "tipping", "someone",
                          "somebody", "?" }
local SELLER = set { "wts", "selling", "lfw", "offering", "sell" }
-- someone asking whether anyone sells is buying (2.2.4): "anyone selling ports?",
-- "who sells ports", "is anyone here selling a port to uc", "any mages in org
-- selling ports?" (asksWhoSells, below).
local SELL_ASKED = set { "selling", "sell", "sells" }
local SELLER_PHRASES = { "tips appreciated", "tips welcome", "portals open", "portal open", "ports open",
                         "portal service", "port service", "free port", "opening portal", "pst for",
                         "whisper for", "open for business" }
-- offers too, but a buyer can say them: "wtb port to any city", "wtb port, 50s for tip",
-- "can i get water for a tip", "port me to any city pls"
local OFFER_PHRASES = { "for tips", "for tip", "for a tip", "tips only", "any city", "all cities", "every city",
                        "any capital", "all capitals", "any major city", "all major cities" }
-- asking, so the phrase is theirs to say: "pls"; "can i", "could someone" (not "i can make
-- portals"); "port me", "get me" (not "trade me"); or a question that opens with who is asked
local OFFER_PLEASE = set { "pls", "plz", "please" }
local OFFER_CAN = set { "i", "we", "u", "you", "ya", "a", "any", "anyone", "any1", "anybody", "someone", "somebody" }
local OFFER_ME = set { "get", "give", "take", "send", "inv", "invite", "summon" }
local OFFER_OPENER = set { "any", "anyone", "any1", "anybody", "someone", "somebody", "can", "could", "who" }
local OFFER_SUBJECT = set { "anyone", "any1", "anybody", "someone", "somebody", "who", "u", "you", "ya", "does", "do",
                            "else" } -- "anyone need water?", "anyone need a port?": a mage offering it
local OFFER_VERB = set { "need", "needs", "want", "wants" }
local CONTACT = set { "pst", "whisper", "w" }
local INVITE = set { "inv", "invite", "invite?", "inv?" }
local DEST_MARK = set { "to", "2", "too", "into", ">" }
local ORIGIN_MARK = set { "from", "frm", "in", "at", "im", "inside", "@" }
local JOINER = set { "or", "and", "n" } -- "to tb or uc" names two destinations
local FILLER = set { "the", "a", "my", "our", "of" }
-- all a line may hold besides one city to be just that city: "uc pls", "hi, tb please ty", "if?"
local COURTESY = set { "pls", "plz", "please", "plox", "thanks", "thank", "thx", "ty", "tyvm", "tysm", "tx", "thnx",
                       "u", "you", "ya", "hi", "hey", "hello", "yo", "?" }
local BARE_MAX = 6 -- words in a line that is just a city

-- phrase -> { key = cityKey or place name, weak = bool, place = bool }
local ALIASES = {}

local function addAlias(phrase, entry)
    phrase = phrase:lower():gsub("'", "")
    ALIASES[phrase] = entry
end

for _, city in ipairs(ns.CITIES) do
    for _, alias in ipairs(city.aliases) do
        addAlias(alias, { key = city.key })
    end
    for _, alias in ipairs(city.weak) do
        addAlias(alias, { key = city.key, weak = true })
    end
end
-- Places are also stored with spaces removed ("bootybay", "tarrenmill"); two
-- words that join into one ("winter spring", "un goro") are matched below.
for _, place in ipairs(ns.PLACES) do
    addAlias(place, { key = place, place = true })
    addAlias(place:gsub(" ", ""), { key = place, place = true })
end
for short, place in pairs(ns.PLACE_SHORT) do
    addAlias(short, { key = place, place = true, weak = true })
end

-- "port to <word>": words that are part of asking, never a place name
local KNOWN = {}
for _, group in ipairs({ SERVICE, STRONG_INTENT, SOFT_INTENT, SELLER, CONTACT, INVITE, DEST_MARK, ORIGIN_MARK,
                         JOINER, FILLER }) do
    for word in pairs(group) do
        KNOWN[word] = true
    end
end
-- Everyday words that must never block a request ("port to anywhere", "port
-- to bank"): a short list of words never judged, not a block list
local GENERIC_WORDS = { "here", "there", "anywhere", "somewhere", "wherever", "anyplace", "city", "cities", "town",
                        "capital", "home", "bank", "both", "horde", "alliance", "raid", "quest", "help", "whoever",
                        "everyone", "dungeon", "instance", "leave", "lazy" }
local GENERIC = set(GENERIC_WORDS)
local TO = set { "to", "2", "into", ">" } -- not "too": "port too slow"

-- City spellings with spaces removed, plus a nickname for each two-word name:
-- its first letter and the second word ("tbluff", "ucity"). Sorted, so a word
-- always reads the same way.
local CITY_OF, SPELLINGS = {}, {}
for phrase, entry in pairs(ALIASES) do
    if not entry.place and not entry.weak then
        CITY_OF[phrase:gsub(" ", "")] = entry.key
        local first, second = phrase:match("^(%a)%a* (%a+)$")
        if first then
            CITY_OF[first .. second] = entry.key
        end
    end
end
for name in pairs(CITY_OF) do
    SPELLINGS[#SPELLINGS + 1] = name
end
table.sort(SPELLINGS)

-- Letters to add, drop or change to turn a into b; limit + 1 if the lengths alone differ by more
local function distance(a, b, limit)
    if math.abs(#a - #b) > limit then
        return limit + 1
    end
    local row = {}
    for j = 0, #b do
        row[j] = j
    end
    for i = 1, #a do
        local diagonal = row[0]
        row[0] = i
        for j = 1, #b do
            local above = row[j]
            row[j] = math.min(above + 1, row[j - 1] + 1, diagonal + (a:byte(i) == b:byte(j) and 0 or 1))
            diagonal = above
        end
    end
    return row[#b]
end

-- The closest of names to a misspelt word: one letter out, or two when both
-- have seven letters or more. Only names of five letters or more; short forms
-- ("uc", "darn", "home") are too easy to hit by accident. sameStart: the
-- first letter must match, so "moon" isn't "smoon".
local function near(word, names, sameStart)
    local best, bestAt
    for _, name in ipairs(names) do
        if #name >= 5 and (not sameStart or name:byte() == word:byte()) then
            local limit = (#word >= 7 and #name >= 7) and 2 or 1
            local d = distance(word, name, limit)
            if d <= limit and (not bestAt or d < bestAt) then
                best, bestAt = name, d
            end
        end
    end
    return best
end

-- The city a word means, if any: a misspelling or nickname ("undrcity",
-- "tbuff"), the start of a name ("under", "orgrim"), or a name with more
-- after it ("silvermooncity"; the longest name wins)
local function nearCity(word)
    local name = near(word, SPELLINGS, true)
    if not name then
        for _, spelling in ipairs(SPELLINGS) do
            if spelling:sub(1, #word) == word then
                name = spelling
                break
            end
        end
    end
    if not name then
        for _, spelling in ipairs(SPELLINGS) do
            if #spelling >= 3 and word:sub(1, #spelling) == spelling and #spelling > #(name or "") then
                name = spelling
            end
        end
    end
    return name and CITY_OF[name]
end

local function tokenize(message)
    local text = " " .. message:lower() .. " "
    -- drop colour codes and hyperlink wrappers
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|h", " "):gsub("|r", ""):gsub("|H[^|]*", "")
    -- "uc-org": one dash between two city names is a route, like "uc->org" (1.2.1)
    text = text:gsub("(%a+)%s*%-%s*(%a+)", function(a, b)
        local from, to = ALIASES[a], ALIASES[b]
        if from and to and not from.place and not to.place and not from.weak and not to.weak and from.key ~= to.key then
            return a .. " > " .. b
        end
    end)
    text = text:gsub("[%-=]+>", " > "):gsub(">+", " > ")
    text = text:gsub("'", ""):gsub("%?", " ? "):gsub("@", " @ ")
    text = text:gsub("[^%w%s>?@]", " ")
    local words = {}
    for word in text:gmatch("%S+") do
        words[#words + 1] = word
    end
    return words, text
end

-- The word before a place, looking past fillers and portal words, so
-- "to tb or the uc" and "to tb or port uc" still see the "or".
local function skipBack(words, index)
    local i = index - 1
    while i >= 1 and (FILLER[words[i]] or SERVICE[words[i]]) do
        i = i - 1
    end
    return words[i]
end

local function previousIndex(words, index)
    local i = index - 1
    while i >= 1 and FILLER[words[i]] do
        i = i - 1
    end
    return i
end

-- The city key when the line names one city and holds nothing else but
-- courtesy, "to" and filler words, weak aliases included; else nil.
local function bareCity(words)
    if #words > BARE_MAX then
        return nil
    end
    local key
    local i = 1
    while i <= #words do
        local entry, last = words[i + 1] and ALIASES[words[i] .. " " .. words[i + 1]], i + 1
        if not entry then
            entry, last = ALIASES[words[i]], i
        end
        if entry then
            if entry.place or (key and key ~= entry.key) then
                return nil
            end
            key = entry.key
        elseif not (COURTESY[words[i]] or TO[words[i]] or FILLER[words[i]]) then
            return nil
        end
        i = last + 1
    end
    return key
end

-- Returns a table describing the message:
--   routed        : with no portal word, a buy word and "tb to uc" and nothing else (routeOf)
--   service, intent, strongIntent, seller, invite : booleans
--   advert        : an advert or offer for more than a bare sell word ("portals to any
--                   city for tips"); seller is true too. "anyone selling water?" isn't one.
--   offer         : "anyone need a port?"; a buyer can say "anyone want to port me", so
--                   only the mage rule (Match.MageVerdict) reads it
--   dest          : city key the sender wants to reach
--   destExplicit  : the destination was marked ("to uc", "uc port")
--   origin        : city key or place name the sender says they are in
--   placeDest     : a place with no portal they asked for ("to winterspring")
--   unknownDest   : the word after "port to" that is no city or place ("auckland")
--   bare          : the line is just one city, with at most please, thanks or a hello
--                   ("uc pls", "IF?"): six words at most, nothing else, nowhere they are
-- close: a whisper or the group's own chat, said to you, where a bare weak
-- alias ("if pls?", "og plz ty") is the city too; elsewhere it needs a marker.
-- Your keywords (Settings > Targeting, 1.2.0): extra portal words, extra buy
-- words and extra names for each city, added to the built-in lists by
-- Match.SetCustom and taken out again when changed. A word or phrase of two
-- letters or more; a city name can't be one of the words used in asking.
local custom = { service = {}, intent = {}, alias = {}, known = {}, phrases = {}, phraseWords = {} }
local CUSTOM_MIN = 2
-- words a request uses that no city name may hold
local NOT_A_CITY = set { "me", "i", "im", "my", "we", "us", "it", "is", "an", "on", "at", "for", "with", "go",
                         "get", "now", "asap", "ok", "lol", "pst", "need", "port", "plz", "gold", "tip", "tips" }

-- a keyword as the matcher sees words: lower case, no punctuation, single spaces
local function normalize(word)
    local text = " " .. (word or ""):lower() .. " "
    text = text:gsub("'", ""):gsub("[^%w%s]", " ")
    return (text:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end
Match.Normalize = normalize

-- These names only describe an explicit starting point. An unqualified zone
-- in chat must not become a destination or a new reason to invite someone.
local originNames, pickupTowns = {}, {}
for _, zone in ipairs({
    "Durotar", "Valley of Trials", "Mulgore", "Elder Rise", "Tirisfal Glades", "Deathknell", "Silverpine Forest", "Elwynn Forest",
    "Dun Morogh", "Teldrassil", "Westfall", "Loch Modan", "Darkshore", "Redridge Mountains",
    "Duskwood", "Wetlands", "The Barrens", "Ashenvale", "Stonetalon Mountains",
    "Thousand Needles", "Hillsbrad Foothills", "Alterac Mountains", "Arathi Highlands",
    "Stranglethorn Vale", "Swamp of Sorrows", "Dustwallow Marsh", "The Hinterlands",
    "Searing Gorge", "Burning Steppes", "Blasted Lands", "Deadwind Pass", "Un'Goro Crater",
    "Western Plaguelands", "Eastern Plaguelands", "Moonglade",
    "Eversong Woods", "Ghostlands", "Azuremyst Isle", "Bloodmyst Isle",
    "Hellfire Peninsula", "Zangarmarsh", "Terokkar Forest", "Nagrand", "Blade's Edge Mountains",
    "Netherstorm", "Shadowmoon Valley", "Isle of Quel'Danas",
}) do
    originNames[normalize(zone)] = zone
end
for short, zone in pairs({ stv = "Stranglethorn Vale", epl = "Eastern Plaguelands", wpl = "Western Plaguelands",
    barrens = "The Barrens", hillsbrad = "Hillsbrad Foothills", ungoro = "Un'Goro Crater" }) do
    originNames[short] = zone
end
for _, city in ipairs(ns.CITIES) do
    for _, zone in ipairs(city.zones) do originNames[normalize(zone)] = city.key end
end

-- MageCalls registers its supported settlements and inn names at load time.
function Match.SetPickupTowns(inns)
    for name, town in pairs(inns) do
        pickupTowns[normalize(name)] = town
    end
    for short, town in pairs({ xroads = "The Crossroads", gadget = "Gadgetzan", menethil = "Menethil Harbor",
        gromgol = "Grom'gol Base Camp", ["lights hope"] = "Light's Hope Chapel", lhc = "Light's Hope Chapel" }) do
        if pickupTowns[normalize(town)] then pickupTowns[short] = town end
    end
end

local function knownOrigin(name)
    local entry = ALIASES[name]
    if entry and not entry.place then return entry.key end
    return pickupTowns[name] or originNames[name] or (entry and (pickupTowns[entry.key] or entry.key))
end

local function samePlace(origin, localName)
    if not localName or localName == "" then return false end
    local a, b = normalize(origin), normalize(localName)
    return a == b or (knownOrigin(a) or a) == (knownOrigin(b) or b)
end

local pickupHeader = "^%s*lf mage pickup %(liminal passage%)"


local function visibleText(message)
    if message:find("|", 1, true) then
        return (message:gsub("|H[^|]*|h", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|[hr]", ""))
    end
    return message
end

-- How many of the line's "sell" and "selling" ask who sells (2.2.4); whether
-- any sell word does; whether the line answers itself; and whether a portal
-- word is in it outside item links. Each part of the line between punctuation
-- is read on its own. A part counts when it opens with who is asked (after at
-- most two openers: hi, is there, can, could), or opens with a buy word and
-- asks later ("wtb port to uc anyone selling"); then at most three words such
-- as here, still, mages or a city ("in org"), then the sell word. "selling
-- ports", "i sell ports", "a mage who sells ports, pst" and "Ports anyone!
-- Selling portals" still sell, and so does a line that answers itself: "who's
-- selling ports? I am!", "Me! 1g each", "This guy! PST". Only read with a
-- portal word outside item links (Match.Parse), and not for the reagent
-- ("anyone selling Rune of Portals?"): food and water lines, rune lines and
-- other items ("[Portals Deck]") are as before.
local SELL_LEAD = set { "hi", "hey", "hello", "yo", "so", "is", "are", "does", "do", "also", "and", "or", "ok", "um",
                        "there", "can", "could", "would", "will" }
local SELL_QUESTION = set { "is", "are", "there", "does", "do", "can", "could", "would", "will" }
local SELL_BUY = set { "wtb", "lf", "lfm", "need", "needs", "looking", "buying", "buy", "ltb", "want" }
-- A reply after the question that opens with who answers ("me", "i", "im",
-- "this guy"...) is read with the rest of the line, in this order: a buy word
-- makes it a buyer's ("i can tip 1g", "im looking for a port", "me 2 uc pls");
-- a price makes it a seller's ("me 1g each", "me @ org bank, 2 gold each");
-- a city after "to" or where they are makes it a buyer's ("me to uc", "i am in
-- org"); otherwise it answers the question ("I am!", "This guy! PST", "me
-- ports to all cities"): a seller.
local SELF_FIRST = set { "me", "i", "im", "we", "this", "your", "ur", "yours", "right", "mine", "here" }
local SELF_ANSWER = set { "me", "me here", "me too", "me me", "me pst", "me w", "me whisper", "i am", "i do", "i sell",
                          "i can", "i will", "im selling", "i sell them", "we do", "we are", "we sell", "this guy",
                          "right here", "yours truly", "mine", "here", "me i do", "i am selling", "i do sell" }
local SELF_OPENS = { "im your ", "i am your ", "your mage", "ur mage", "this guy ", "me ", "i do ", "i am ", "im ",
                     "we do ", "we are ", "i sell ", "we sell ", "im selling ", "i am selling ", "right here ",
                     "yours truly " }
local SELF_BUY = set { "need", "needs", "want", "wanna", "tip", "tipping", "pay", "paying", "wtb", "buy", "buying",
                       "looking", "lf", "pls", "plz", "please", "inv", "invite", "have", "got", "give", "trying",
                       "waiting", "going", "headed", "heading" }
local SELF_PRICE = set { "gold", "silver", "each", "ea", "per" }
local SELF_WHERE = set { "in", "at", "@", "from", "near", "by", "outside", "inside", "infront", "behind", "around" }
local SELF_REACH = set { "pst", "whisper", "pm", "msg", "hmu", "wisp", "w" }
local SELF_MAYBE = set { "me", "me too", "me me" } -- a buyer might say these too: read on with the rest
local SELF_CONTACT = set { "pst", "w", "whisper", "msg", "pm", "hmu", "wisp", "me", "for", "inv", "invite" }
-- true when words (the reply and the rest of the line) answer "who sells?" as the seller
local function selfAnswer(words)
    for index, word in ipairs(words) do -- "tip what you like", "pay what you want": a seller's terms
        local nextWord = words[index + 1]
        if (word == "tip" or word == "tips" or word == "pay") and (nextWord == "what" or nextWord == "whatever")
            and words[index - 1] ~= "can" and words[index - 1] ~= "will" then
            return true
        end
    end
    local contact = false -- "/w me for inv", "whisper inv", "pm me inv": how to reach the seller
    for index, word in ipairs(words) do
        local before, twoBack = words[index - 1], words[index - 2]
        if (word == "inv" or word == "invite") and (before == "for" or (before ~= "me" and SELF_CONTACT[before])
            or ((before == "an" or before == "a") and twoBack == "for") -- "/w me for an invite"
            or (before == "me" and twoBack ~= "me" and SELF_CONTACT[twoBack])) then
            contact = true
        elseif (word == "please" or word == "pls" or word == "plz") and SELF_REACH[words[index + 1]] then
            -- "please whisper me": either's words; decided after where they are (below)
        elseif ((word == "tip" or word == "tips") and (before == "for" or (before == "a" and twoBack == "for")))
            or ((word == "need" or word == "want") and (before == "you" or before == "u")) then
            contact = true -- "any city for a tip", "/w me if you need one": the seller's terms
        elseif SELF_BUY[word] then
            return false
        end
    end
    for _, word in ipairs(words) do
        if SELF_PRICE[word] or word:match("^%d+[gs]$") then return true end
    end
    if contact then return true end -- "Me! @ Org bank, /w inv"
    for index, word in ipairs(words) do -- "Me! @ Org bank, all cities": what they offer
        local nextWord = words[index + 1]
        if (word == "all" or word == "every" or word == "any") and nextWord
            and (nextWord:match("^cit") or nextWord:match("^capital")) then
            return true
        end
    end
    for index, word in ipairs(words) do -- "me to uc": where they're going, a buyer ("ports to uc" is an offer)
        if (word == "to" or word == "2") and words[index + 1] and ALIASES[words[index + 1]]
            and not SERVICE[words[index - 1]] then
            return false
        end
    end
    -- "I'm outside the AH, PST", "im at org bank": a buyer saying where they are
    local first = (words[1] == "i" and words[2] == "am" or words[1] == "we" and words[2] == "are") and 3
        or (words[1] == "im" and 2)
    while first and (words[first] == "right" or words[first] == "just" or words[first] == "standing"
        or words[first] == "currently" or words[first] == "still" or words[first] == "stuck") do
        first = first + 1 -- "im right outside the ah", "im just by the bank"
    end
    if first and words[first] and (SELF_WHERE[words[first]] or ALIASES[words[first]] or words[first] == "next"
        or (words[first] == "on" and words[first + 1] and (words[first + 1] == "top" or words[first + 1] == "the"
            or words[first + 1] == "bank" or ALIASES[words[first + 1]]))) then -- "im on top of the bank", "im on the bank"
        return false
    end
    for _, word in ipairs(words) do -- "Me! @ Org bank, PST": how to reach them, a seller
        if SELF_REACH[word] then return true end
    end
    for index, word in ipairs(words) do
        local after = words[index + 1]
        if SELF_WHERE[word] or (word == "im" and after and ALIASES[after]) then -- "im org": where they are
            return false
        end
    end
    local last = #words -- "right here, pst": contact words after the answer change nothing
    while last > 1 and SELF_CONTACT[words[last]] do last = last - 1 end
    local joined = table.concat(words, " ", 1, last)
    if SELF_ANSWER[joined] then return true end
    for _, opening in ipairs(SELF_OPENS) do
        if (joined .. " "):sub(1, #opening) == opening then return true end
    end
    return false
end
local SELL_WHO = set { "anyone", "any1", "anybody", "someone", "somebody", "who", "whos", "u", "you", "any" }
local SELL_BETWEEN = set { "here", "still", "else", "is", "are", "mage", "mages", "currently", "around", "atm", "rn",
                           "in", "at", "@", "now", "today", "on", "out", "there", "can", "could", "who", "that", "to",
                           "able", "willing", "please", "pls", "plz", "want", "wanna",
                           "know", "knows", "a", "whos", "any", "someone", "somebody", "anybody", "anyone",
                           "of", "near", "outside", "the", "bank", "ah", "auction", "house", "looking", "by", "online", "be", "available", "if", "theres" }
-- the sell word asked about from words[at] (an asker), or nil: "any mages in org
-- still selling", "any mages in thunder bluff selling"
local SELL_PLACE = set { "in", "at", "@", "near", "outside", "inside", "from", "by", "around" }
local function sellAfter(words, at)
    local j, units = at + 1, 0
    while units < 5 and words[j] do -- up to five words between, a two-word place counting as one
        local free = words[j] == "know" or words[j] == "knows" or words[j] == "if" or words[j] == "of"
        if SELL_PLACE[words[j]] and words[j + 1] and ALIASES[words[j + 1]] then
            j = j + 2 -- "in org", "near uc": one
        elseif SELL_PLACE[words[j]] and words[j + 1] == "the" and words[j + 2] and ALIASES[words[j + 2]] then
            j = j + 3 -- "near the org bank"
        elseif words[j + 1] and ALIASES[words[j] .. " " .. words[j + 1]] then
            j = j + 2
        elseif SELL_BETWEEN[words[j]] or (ALIASES[words[j]] and not SELL_ASKED[words[j]]) then
            j = j + 1
        else
            break
        end
        if not free then units = units + 1 end -- "know if", "know of": part of asking
    end
    return SELL_ASKED[words[j]] and words[j] or nil
end
local function asksWhoSells(message)
    local asked, any, answered, service = 0, false, false, false
    local raw = message:gsub("|Hitem:[^|]*|h%[[^%]]*%]|h", " ") -- item links: their names say nothing here
    local text = visibleText(raw):lower():gsub("'", ""):gsub("@", " @ "):gsub("%s+%-+%s+", ". ") -- " - " ends a part
    if text:find("rune of portal", 1, true) or text:find("runes of portal", 1, true) or text:find("portal rune", 1, true) then
        return 0, false, false, false -- the reagent, not a portal
    end
    local parts, replied = {}, false
    for part in text:gmatch("[^%.!,;:|%(%)%[%]%?/]+") do
        local words = {}
        for word in part:gmatch("[%w@]+") do
            words[#words + 1] = word
            if SERVICE[word] then service = true end
        end
        if words[1] then parts[#parts + 1] = words end
    end
    for index, words in ipairs(parts) do
        if any and not replied and SELF_FIRST[words[1]] then -- the first reply after the question decides
            replied = true
            local last = #words -- "I am!", "This guy!" on their own: an answer, whatever comes after
            while last > 1 and SELF_CONTACT[words[last]] do last = last - 1 end
            local alone = table.concat(words, " ", 1, last)
            if SELF_ANSWER[alone] and not SELF_MAYBE[alone] then
                answered = true
            else
                local rest = {}
                for later = index, #parts do
                    for _, word in ipairs(parts[later]) do rest[#rest + 1] = word end
                end
                answered = selfAnswer(rest)
            end
        end
        local i = 1
        while i <= 3 and SELL_LEAD[words[i]] do i = i + 1 end -- "hey is there", "hi can"
        local question = i > 1 and SELL_QUESTION[words[i - 1]] -- "are there", "is there": a question opener
        do -- "im in org anyone selling ports", "in thunder bluff anyone selling": where they are first
            local at = (words[i] == "im" and i + 1) or (words[i] == "i" and words[i + 1] == "am" and i + 2) or i
            if SELL_PLACE[words[at]] and words[at + 1] then
                if words[at + 2] and ALIASES[words[at + 1] .. " " .. words[at + 2]] then
                    i = at + 3
                elseif ALIASES[words[at + 1]] then
                    i = at + 2
                end
            end
        end
        local found
        if SELL_WHO[words[i]] then
            found = sellAfter(words, i)
        elseif question and (words[i] == "mage" or words[i] == "mages") then
            found = sellAfter(words, i) -- "are there mages selling ports?"
        elseif question and words[i] == "a" and (words[i + 1] == "mage" or words[i + 1] == "mages") then
            found = sellAfter(words, i + 1) -- "is there a mage selling ports?", not "a mage who sells ports"
        elseif SELL_BUY[words[i]] or (SERVICE[words[i]] and (words[i + 1] == "to" or words[i + 1] == "2")
                and words[i + 2] and ALIASES[words[i + 2]])
            or (SERVICE[words[i]] and words[i + 1] and ALIASES[words[i + 1]]) -- "port uc anyone selling?"
            or (words[i + 1] and SERVICE[words[i + 1]] and ALIASES[words[i]]) then -- "uc port anyone selling?"
            -- "wtb port to uc anyone selling", "port to uc anyone selling?"
            for k = i + 1, #words do
                if words[k] == "work" then break end -- "looking for work, mage selling ports": an advert
                found = (SELL_WHO[words[k]] or words[k] == "mage" or words[k] == "mages") and sellAfter(words, k)
                if found then break end
            end
        end
        if found then
            any = true
            if found ~= "sells" then asked = asked + 1 end
        end
    end
    return asked, any, answered, service
end

-- Only return fields from the Wooty draft grammar. A lead needs both a
-- supported town and an affirmative resting claim. All headers, including
-- incomplete edits, are kept out of the city shop independently below.
function Match.ParsePublicPickup(message)
    if type(message) ~= "string" then return end
    local body = visibleText(message):lower():match(pickupHeader .. ":%s*(.-)%s*$")
    if not body then return end
    body = body:gsub("%.%s+suggested tip (%d+[gsc])%.?$", ". tip %1")
    body = body:gsub("%.%s+tip %d+[gsc]%.?$", ""):gsub("%.$", "")
    local where, service, destination = body:match("^(.-), need a (%a+) to ([%a][%a ']*%a)$")
    if service ~= "ride" and service ~= "portal" then return end
    local city = destination and ALIASES[destination]
    if not city or city.place or city.custom then return end
    local location = where:match("^resting at ([%a][%a '%-]*)$")
    local resting = location ~= nil
    location = location or where:match("^at ([%a][%a '%-]*)$")
    if not location and where ~= "location unknown" then return end
    local town
    if location then
        local name = normalize(location)
        if not pickupTowns[name] then name = name:gsub(" inn$", "") end
        -- Public drafts use shared names. A receiver's personal nickname
        -- cannot establish the sender's pickup town.
        if not custom.alias[name] then town = knownOrigin(name) end
        if not (ns.MageCalls and ns.MageCalls.IsRemoteTown(town)) then town = nil end
    end
    return { dest = city.key, town = town, resting = resting }
end

local explicitMarker = set { "from", "frm", "at", "in", "inside", "@" }
local chatWords = set { "trade", "general", "lfg", "world", "chat", "group", "party", "channel", "guild",
    "mage", "mages", "someone", "now", "advance", "front", "person", "return", "time", "minutes", "moment" }
local placeEnding = set { "village", "camp", "hill", "hills", "valley", "harbor", "harbour", "town", "keep",
    "forest", "glade", "glades", "ridge", "retreat", "post", "landing", "isle", "crossing", "inn" }

-- Look ahead only through contiguous words. Keep the longest registered
-- name, so "Grom'gol Base Camp" and "The Barrens" retain their identity.
-- "from ogrimar", "@ Undercty": a close misspelling of a portal city right
-- after an explicit from, frm or @ is that city (2.2.0, ideas from Khromium).
-- Stricter than straight after a portal word: only full names of seven
-- letters or more (never nicknames like "swind", which "swing" is one letter
-- from), same first letter, one letter out (never two: "standard" is not
-- Stonard), and never an asking or everyday word. Checked against a dictionary.
local function nearOrigin(word)
    word = word:lower()
    if #word < 5 or not word:match("^%a+$") or KNOWN[word] or GENERIC[word] then return nil end
    -- one letter out only, even for long words ("standard" is not Stonard)
    for _, name in ipairs(SPELLINGS) do
        if #name >= 7 and name:byte() == word:byte() and distance(word, name, 1) <= 1 then
            -- and never far from the city's own name: one letter from a
            -- misspelt alias ("orginar" from "orgimar") isn't enough
            local key = CITY_OF[name]
            local real = key:lower():gsub("[%s']", "")
            if distance(word, real, 2) <= 2 then return key end
        end
    end
end

local function originAfter(rest, from, fuzzy)
    local phrase, known, proper = "", nil, true
    local inferred
    rest = rest:gsub("^%s*[:%[(]%s*", " ")
    for n = 1, 4 do
        local raw, following = rest:match("^%s+([%w']+)(.*)$")
        if not raw then break end
        phrase = n == 1 and raw or phrase .. " " .. raw
        local name = normalize(phrase)
        known = knownOrigin(name) or knownOrigin((name:gsub("^the ", ""))) or known
            or (fuzzy and n == 1 and nearOrigin(raw))
        local word = raw:lower()
        local connector = n > 1 and (word == "of" or word == "the")
        proper = proper and (connector or not (KNOWN[word] or GENERIC[word] or COURTESY[word] or NOT_A_CITY[word]
            or chatWords[word] or custom.phraseWords[word])
            and (raw:match("^%u%l") or (n > 1 and placeEnding[word])))
        local nextWord = following:lower():match("^%s+(%w+)")
        if proper and not connector and word ~= "inn" and (nextWord == "to" or nextWord == "inn"
                or (from and (not nextWord or COURTESY[nextWord]))
                or (n >= 2 and (placeEnding[word] or not nextWord or COURTESY[nextWord]))) then
            inferred = phrase
        end
        rest = following
    end
    return known or inferred
end

local function explicitOrigin(message)
    -- Capitals distinguish an unfamiliar proper place from ordinary speech.
    local plain = message:gsub("@", " @ ")
    local fallback
    for marker, pos in plain:gmatch("([%a'@]+)()") do
        marker = marker:lower()
        if explicitMarker[marker] then
            -- A mage's location can occur before the passenger's own "from" clause.
            local from = marker == "from" or marker == "frm"
            local origin = originAfter(plain:sub(pos), from, from or marker == "@")
            if from and origin then return origin end
            fallback = fallback or origin
        end
    end
    return fallback
end

local function eachItem(text, fn)
    for item in (text or ""):gmatch("[^,]+") do
        local word = normalize(item)
        if #word >= CUSTOM_MIN then
            fn(word)
        end
    end
end

function Match.SetCustom(db)
    -- take the last set out
    for word in pairs(custom.service) do SERVICE[word] = nil end
    for word in pairs(custom.intent) do STRONG_INTENT[word] = nil end
    for phrase in pairs(custom.alias) do ALIASES[phrase] = nil end
    for word in pairs(custom.known) do KNOWN[word] = nil end
    custom = { service = {}, intent = {}, alias = {}, known = {}, phrases = {}, phraseWords = {} }
    if not db then
        return
    end
    local function add(kind, set, word)
        if word:find(" ", 1, true) then
            custom.phrases[#custom.phrases + 1] = { word = word, kind = kind }
            for part in word:gmatch("%S+") do custom.phraseWords[part] = true end
        elseif not set[word] then
            set[word], custom[kind][word] = true, true
            if not KNOWN[word] then
                KNOWN[word], custom.known[word] = true, true
            end
        end
    end
    eachItem(db.extraService, function(word) add("service", SERVICE, word) end)
    eachItem(db.extraIntent, function(word) add("intent", STRONG_INTENT, word) end)
    for _, city in ipairs(ns.CITIES) do
        eachItem(db.cityWords and db.cityWords[city.key], function(word)
            local fine, count = true, 0
            for part in word:gmatch("%S+") do
                count = count + 1
                if KNOWN[part] or COURTESY[part] or GENERIC[part] or NOT_A_CITY[part] or OFFER_CAN[part]
                    or OFFER_SUBJECT[part] or OFFER_ME[part] or (knownOrigin(part) and not custom.alias[part]) then
                    fine = false -- "me", "to tb": words that already mean something in a request
                end
            end
            if fine and count <= 2 and not knownOrigin(word) then
                ALIASES[word], custom.alias[word] = { key = city.key, custom = true }, true
                for part in word:gmatch("%S+") do custom.phraseWords[part] = true end
            end
        end)
    end
end

-- Your keywords in a line, in the order you listed them: { "ogri", "want to buy" }.
function Match.CustomWordsIn(message)
    local words = tokenize(message or "")
    local spaced = " " .. table.concat(words, " ") .. " "
    local found = {}
    for _, kind in ipairs({ "service", "intent", "alias" }) do
        for word in pairs(custom[kind]) do
            if spaced:find(" " .. word .. " ", 1, true) then found[#found + 1] = word end
        end
    end
    for _, entry in ipairs(custom.phrases) do
        if spaced:find(" " .. entry.word .. " ", 1, true) then found[#found + 1] = entry.word end
    end
    table.sort(found)
    return found
end

-- Whether a line holds one of these words or phrases (comma separated):
-- whole words by default, so "tb" isn't in "wtb"; *word* or %word% anywhere,
-- even inside a word. Returns the item that matched.
function Match.ListIn(list, message)
    -- colour codes and link wrappers dropped first; punctuation kept for *word*
    local lowered = visibleText(message or ""):lower()
    local spaced = " " .. normalize(table.concat((tokenize(message or "")), " ")) .. " "
    for item in (list or ""):gmatch("[^,]+") do
        item = item:gsub("^%s+", ""):gsub("%s+$", ""):lower()
        local inside = item:match("^%*(.+)%*$") or item:match("^%%(.+)%%$")
        if inside then
            if lowered:find(inside, 1, true) then return inside end
        else
            local word = normalize(item)
            if word ~= "" and spaced:find(" " .. word .. " ", 1, true) then return item end
        end
    end
end

-- A misspelt portal word (1.2.1): five letters or more, the same first letter
-- as portal or teleport, and one letter out or two letters swapped
-- ("poratl", "potral", "telport"). Everyday words that are that close never count.
local PORTAL_SPELLINGS = { "portal", "teleport", "portals" }
local NOT_PORTAL = set { "postal", "portly", "porter", "potato", "pirate", "petal", "tells", "teller", "tempo" }
local function swappedOnce(a, b)
    if #a ~= #b then return false end
    local i = 1
    while i <= #a and a:byte(i) == b:byte(i) do i = i + 1 end
    return i < #a and a:byte(i) == b:byte(i + 1) and a:byte(i + 1) == b:byte(i) and a:sub(i + 2) == b:sub(i + 2)
end
local function portalTypo(word)
    if #word < 5 or SERVICE[word] or KNOWN[word] or ALIASES[word] or NOT_PORTAL[word] or custom.phraseWords[word]
            or not word:match("^%a+$") then
        return false
    end
    for _, name in ipairs(PORTAL_SPELLINGS) do
        if name:byte() == word:byte() and (distance(word, name, 1) <= 1 or swappedOnce(word, name)) then
            return true
        end
    end
    return false
end

-- "wtb tb to uc", "want to buy TB > UC", "need uc from tb": the two cities, where
-- they are and where they're going, or nil (2.8.3). With no portal word the line
-- has to be nothing but that: a buy word, the two cities joined once, and the
-- words below, so whatever else is wanted ("water", "a tank", "a summon", "linen")
-- makes it something else. A missed buyer is better than a wrong invite.
local ROUTE_WORDS = set { "to", "from", "for", "a", "the", "i", "im", "me", "we", "us", "go", "get", "going", "looking",
                          "someone", "anyone", "somebody", "anybody", "any", "mage", "mages", "can", "could", "will", "ill",
                          "now", "asap", "atm", "rn", "well", "good", "inv", "invite" }
-- only a buyer says these; with "need", "want" or "looking for" the line may be an
-- offer ("need TB to UC? 50s PST"), so then a "?", "pst" or a price makes it nothing
local ROUTE_BUY = set { "wtb", "buy", "buying", "ltb", "purchasing", "lf" }
local ROUTE_ASKER = set { "anyone", "any1", "anybody", "someone", "somebody", "any", "who", "u", "you", "ya", "mage", "mages" }
local ROUTE_REACH = set { "pst", "whisper", "w", "?" }
local ROUTE_PAY = set { "tip", "tips", "tipping", "pay" }
local ROUTE_PAYS = set { "will", "ill", "can", "paying", "pay", "tip", "tipping" } -- "will tip", "paying 50s"
local ROUTE_UNIT = set { "s", "g", "silver", "silv", "gold" } -- not copper: that's ore too
local function routeOf(message)
    local plain = visibleText(message)
    if plain:find("[\128-\255]") then return nil end -- words in other alphabets can't be read here
    local words = tokenize(plain)
    local from, to, buys, sure, asker, unsure
    local function city(i)
        local entry = words[i + 1] and ALIASES[words[i] .. " " .. words[i + 1]]
        if entry then return entry, i + 2 end
        return ALIASES[words[i]], i + 1
    end
    local i, priced = 1, nil -- priced: where the last price ended
    while words[i] do
        local word, before, a, after = words[i], words[i - 1], city(i)
        local price = (word:match("^%d+[sg]$") or word:match("^%d+g%d+s$")) and i + 1
            or word:match("^%d+$") and ROUTE_UNIT[words[i + 1]] and i + 2
        if price then
            if STRONG_INTENT[before] and before ~= "paying" then return nil end -- "wtb 20 gold": what they're after
            unsure = unsure or not (ROUTE_PAYS[before] or priced == i)
            i, priced = price, price
        elseif a then
            local join = words[after]
            local b, last
            if words[after + 1] then b, last = city(after + 1) end
            if from or a.place or not b or b.place or a.key == b.key then return nil end
            if join == "to" or join == "2" or join == ">" then from, to = a.key, b.key
            elseif join == "from" then from, to = b.key, a.key
            else return nil end
            local more = words[last]
            if words[last - 1] == "if" and to == b.key and more and not (OFFER_PLEASE[more] or more == "?" or more:match("^%d")) then
                return nil -- "need SW 2, if u can": not Ironforge; only a please, a "?" or a price may follow it
            end
            i = last
        elseif STRONG_INTENT[word] and word ~= "lfm" then
            if asker then return nil end -- "anyone need tb to uc": someone offering it
            if buys and custom.intent[word] then return nil end -- "wtb summon tb to uc", with "summon" a buy word of your own
            buys, sure, i = true, sure or ROUTE_BUY[word] or custom.intent[word], i + 1
        elseif ROUTE_PAY[word] then
            if before == "for" or before == "a" or STRONG_INTENT[before] then return nil end -- "looking for tips"
            unsure = unsure or not (ROUTE_PAYS[before] or word == "tipping")
            i = i + 1
        elseif ROUTE_REACH[word] then
            unsure, i = true, i + 1
        elseif asker and (word == "go" or word == "going") then
            return nil -- "lf someone going tb to uc": company
        elseif ROUTE_WORDS[word] or COURTESY[word] then
            asker, i = asker or ROUTE_ASKER[word], i + 1
        else
            return nil
        end
    end
    if buys and from and (sure or not unsure) then return from, to end
end

local LANDMARK = { bank = true, ah = true, auction = true, inn = true, gate = true, gates = true, mailbox = true,
                   flight = true, fp = true, zep = true, zeppelin = true, tower = true }
function Match.Parse(message, close)
    -- "out of uc", "near the org bank", "around thunder bluff": where they are, as "from",
    -- only with a known city straight after ("near Auction House", "around, uc port" stay) (2.2.4)
    message = message or ""
    local typed = message
    for _, marker in ipairs({ "near", "outside", "by", "around" }) do
        local ci = marker:gsub("%a", function(c) return "[" .. c:upper() .. c .. "]" end)
        message = message:gsub("%f[%a]" .. ci .. "(%s+)(%a+)(%s+)(%a+)(%s*)(%a*)", function(gap, a, gap2, b, gap3, c)
            if SERVICE[c:lower()] then return nil end -- "around thunder bluff port": where they're going
            if ALIASES[(a .. " " .. b):lower()] or (a:lower() == "the" and ALIASES[b:lower()]) then
                return "from" .. gap .. a .. gap2 .. b .. gap3 .. c
            end
        end):gsub("%f[%a]" .. ci .. "(%s+)(%a+)(%s*)(%a*)", function(gap, a, gap2, b)
            -- a short name that is also a word ("if", "og") only before a landmark: "around IF bank", not "around if so"
            local entry = ALIASES[a:lower()]
            -- "around uc port": where they're going, not where they are
            if entry and (not entry.weak or LANDMARK[b:lower()]) and not SERVICE[b:lower()] then
                return "from" .. gap .. a .. gap2 .. b
            end
        end)
    end
    message = message:gsub("%f[%a][Oo][Uu][Tt]%s+[Oo][Ff](%s+[Tt][Hh][Ee]%s+%a+)", function(rest)
        if ALIASES[rest:lower():gsub("^%s+the%s+", "")] then return "from" .. rest end -- "out of the undercity"
    end):gsub("%f[%a]([Oo][Uu][Tt]%s+[Oo][Ff])(%s+)(%a+)(%s+)(%a+)", function(_, gap, a, gap2, b)
        if ALIASES[(a .. " " .. b):lower()] then return "from" .. gap .. a .. gap2 .. b end
    end):gsub("%f[%a]([Oo][Uu][Tt]%s+[Oo][Ff])(%s+)(%a+)", function(_, gap, a)
        if ALIASES[a:lower()] then return "from" .. gap .. a end
    end)
    local words, text = tokenize(message)
    do -- portal typos read as "portal"; "porg" is "port org" (1.2.1)
        local fixed = {}
        for _, word in ipairs(words) do
            if word == "porg" and not (ALIASES[word] or SERVICE[word] or STRONG_INTENT[word] or custom.phraseWords[word]) then
                fixed[#fixed + 1], fixed[#fixed + 2] = "port", "org"
            elseif portalTypo(word) then
                fixed[#fixed + 1] = "portal"
            else
                fixed[#fixed + 1] = word
            end
        end
        if #fixed ~= #words or table.concat(fixed, " ") ~= table.concat(words, " ") then
            text = " " .. table.concat(fixed, " ") .. " " -- so "portl open" is the advert "portal open"
        end
        words = fixed
    end
    -- Your multi-word keywords: the line's own words decide seller, offer, buy
    -- and portal words (so "portal service" stays an advert); only where the
    -- places are read does a portal phrase stand in as "port", so the city
    -- after it reads as usual. Buy phrases change nothing there.
    local placeWords, phraseService, phraseIntent = words, false, false
    if #custom.phrases > 0 then
        local spaced, changed = " " .. table.concat(words, " ") .. " ", false
        for _, entry in ipairs(custom.phrases) do
            if spaced:find(" " .. entry.word .. " ", 1, true) then
                if entry.kind == "service" then
                    phraseService = true
                    local found = spaced:find(" " .. entry.word .. " ", 1, true)
                    while found do
                        spaced = spaced:sub(1, found) .. "port" .. spaced:sub(found + #entry.word + 1)
                        changed = true
                        found = spaced:find(" " .. entry.word .. " ", 1, true)
                    end
                else
                    phraseIntent = true
                end
            end
        end
        if changed then
            placeWords = {}
            for word in spaced:gmatch("%S+") do placeWords[#placeWords + 1] = word end
        end
    end
    local plain = visibleText(message or "")
    local result = { words = #words, pickupOnly = plain:lower():find(pickupHeader) and true or nil }
    local hasOriginMarker, sellWords = nil, 0
    local askedSells, askedSell, answered, linkFreeService = asksWhoSells(message or "")
    for _, word in ipairs(words) do
        if explicitMarker[word] then hasOriginMarker = true end
        if SERVICE[word] then
            result.service = true
        end
        if STRONG_INTENT[word] then
            result.intent = true
            result.strongIntent = true
        elseif SOFT_INTENT[word] then
            result.intent = true
        end
        if SELLER[word] and SELL_ASKED[word] then
            sellWords = sellWords + 1 -- "sell", "selling": a seller's unless it asks who sells (below)
        elseif SELLER[word] then
            result.seller = true
        end
        if CONTACT[word] then
            result.contact = true
        end
        if INVITE[word] then
            result.invite = true
        end
    end

    local buyWord = result.strongIntent -- one of their own, not asking who sells
    if answered and (result.service or phraseService) then
        result.seller = true -- "who sells ports? me! 1g each": they answer it themselves
    elseif askedSell and (linkFreeService or phraseService
            or (result.service and not (message or ""):find("|Hitem:", 1, true))) then -- a misspelt "portl" too
        result.askSell, result.intent, result.strongIntent = true, true, true -- a buy word, not a seller's
        if sellWords > askedSells then result.seller = true end -- "anyone selling ports? im selling water"
    elseif sellWords > 0 then
        result.seller = true -- "anyone selling water?" reads as before 2.2.4
    end
    if hasOriginMarker then result.origin = explicitOrigin(plain) end
    for _, phrase in ipairs(SELLER_PHRASES) do
        -- "anyone selling portal services?" asks; the phrase alone is an advert
        if text:find(phrase, 1, true) and not (result.askSell and phrase:find("service", 1, true)) then
            result.advert = true
        end
    end
    local spaced = " " .. table.concat(words, " ") .. " " -- whole words: "for tips" isn't "for tipping"
    local asked = result.strongIntent or (OFFER_OPENER[words[1]] and words[#words] == "?")
    for index, word in ipairs(words) do
        local before, after = words[index - 1], words[index + 1]
        asked = asked or OFFER_PLEASE[word] or ((word == "can" or word == "could") and OFFER_CAN[after])
            or (word == "me" and (SERVICE[before] or OFFER_ME[before]))
    end
    for _, phrase in ipairs(OFFER_PHRASES) do
        if not asked and spaced:find(" " .. phrase .. " ", 1, true) then
            result.advert = true
        end
    end
    result.seller = result.seller or result.advert
    -- "portal to UC, pst" with no buy word is an advert, not a request; asking
    -- who sells is one ("anyone selling a port to uc? pst price")
    if result.contact and result.service and not buyWord and not result.askSell then
        result.seller = true
    end
    for index, word in ipairs(words) do
        -- not "anyone want to port me to uc?" or "i do need a port"
        if OFFER_VERB[word] and OFFER_SUBJECT[words[index - 1]] and words[index - 2] ~= "i"
            and words[index + 2] ~= "me" and words[index + 3] ~= "me" then
            result.offer = true
        end
    end

    if phraseService then
        result.service = true
    end
    if phraseIntent then
        result.intent, result.strongIntent = true, true
    end
    words = placeWords -- places are read with your portal phrases as "port"

    -- Find every place mentioned, longest phrase first.
    local mentions = {}
    local i = 1
    while i <= #words do
        local entry, last
        if words[i + 1] then
            entry = ALIASES[words[i] .. " " .. words[i + 1]]
            local joined = ALIASES[words[i] .. words[i + 1]]
            if not entry and joined and joined.place then
                -- "winter spring", "un goro"; only next to a marker, so
                -- "does anyone ever look" isn't Everlook
                entry = { key = joined.key, place = true, weak = true }
            end
            last = i + 1
        end
        if not entry then
            entry = ALIASES[words[i]]
            last = i
        end
        if entry then
            local beforeAt = previousIndex(words, i)
            local before = words[beforeAt]
            local after = words[last + 1]
            local role, soft, portAt -- portAt: the portal word in "uc port" / "port to org"
            if DEST_MARK[before] then
                role = "dest"
                if SERVICE[words[beforeAt - 1]] then
                    portAt = beforeAt - 1 -- "port to org", "portal 2 org"
                end
            elseif ORIGIN_MARK[before] then
                role = "origin"
            elseif after == ">" or after == "to" or after == "2" then
                role = "origin" -- "tb to uc", "tb > uc"
            elseif SERVICE[after] or SERVICE[before] then
                role, soft = "dest", true -- "org port", "port org"
                portAt = SERVICE[after] and last + 1 or nil
            end
            -- weak aliases need a marker unless the message is just the city
            if not entry.weak or role or #words <= 2 then
                mentions[#mentions + 1] = { key = entry.key, place = entry.place, role = role, soft = soft,
                                            portAt = portAt, joined = JOINER[skipBack(words, i)],
                                            custom = entry.custom, first = i, last = last }
            end
            i = last + 1
        else
            -- "port to auckland": a word in the destination's seat that is no
            -- city, place or asking word. A near miss is a misspelt city, or
            -- a misspelt everyday word ("anywere"), which isn't judged either.
            local word, after = words[i], words[i + 1]
            local at = words[i - 1] == "the" and i - 2 or i - 1
            local portTo = TO[words[at]] and SERVICE[words[at - 1]] -- "port to <word>"
            local afterPort = not portTo and (SERVICE[words[i - 1]] or words[i - 1] == ">") -- "portal orgimar" (1.2.1)
            if (portTo or afterPort) and #word >= 4 and word:match("^%a+$")
                    and not KNOWN[word] and not GENERIC[word] then
                if afterPort then
                    -- only a close misspelling of a city here, never a longer word that starts like one
                    -- ("port organized ..."), and never judged an unknown place ("wtb port asap")
                    local name = near(word, SPELLINGS, true)
                    if name and CITY_OF[name] then
                        mentions[#mentions + 1] = { key = CITY_OF[name], role = "dest", soft = true, first = i, last = i,
                                                    portAt = SERVICE[words[i - 1]] and i - 1 or nil }
                    end
                else
                    local city = nearCity(word)
                    if city then
                        mentions[#mentions + 1] = { key = city, role = "dest", portAt = at - 1, first = i, last = i }
                    elseif not result.unknownDest and not near(word, GENERIC_WORDS)
                            and (not after or TO[after] or JOINER[after] or STRONG_INTENT[after]
                            or SOFT_INTENT[after] or after:match("^%d")) then
                        result.unknownDest = word
                    end
                end
            end
            i = i + 1
        end
    end

    local destAt, softDest, displaced
    for index, mention in ipairs(mentions) do
        if mention.role == "origin" and not result.origin then
            result.origin = mention.key
        elseif mention.place then
            if mention.role == "dest" and not result.placeDest then
                result.placeDest = mention.key -- "to winterspring", "bb port"
            end
        elseif mention.role == "dest" and (not result.dest or (softDest and not mention.soft
                and mention.portAt == softDest.portAt and mention.key ~= result.dest)) then
            -- "uc port to org": one portal word between two cities, so "to org"
            -- is the destination and the loose "uc port" is where they are
            displaced = result.dest
            result.dest = mention.key
            result.destExplicit = true
            destAt = index
            softDest = mention.soft and mention.portAt and mention
        end
    end
    if displaced and not result.origin then
        result.origin = displaced
    end
    -- "to tb uc", "tb, uc", "tb port (uc)": another place named after the
    -- destination, with no marker of its own, is where they are
    if destAt and not result.origin then
        for index = destAt + 1, #mentions do
            local mention = mentions[index]
            if mention.key ~= result.dest and (not mention.role or mention.soft) and not mention.joined then
                result.origin = mention.key
                break
            end
        end
    end
    if not result.dest then
        for _, mention in ipairs(mentions) do
            if not mention.role and not mention.place then
                result.dest = mention.key
                break
            end
        end
    end
    result.mentions, result.placeWords = mentions, words -- for Match.OrderCity
    if result.strongIntent and not (result.service or result.seller or result.offer) then
        local from, to = routeOf(typed)
        result.routed = from ~= nil and from == result.origin and to == result.dest or nil
    end
    local bare = bareCity(words)
    result.bare = bare ~= nil and not result.origin -- "uc to" says where they are
    if close and result.bare and not result.dest then
        result.dest = bare -- only a weak alias is left without one here
    end

    return result
end

---------------------------------------------------------------------------
-- Food and water orders: "wtb 2 stacks water", "20 food pls"
---------------------------------------------------------------------------
local ITEM = { water = "water", waters = "water", drink = "water", drinks = "water", food = "food", foods = "food",
               bread = "food", breads = "food", muffin = "food", muffins = "food", rye = "food",
               pumpernickel = "food", sourdough = "food" }
local ITEM_PAIR = { ["sweet roll"] = true, ["sweet rolls"] = true, ["cinnamon roll"] = true, ["cinnamon rolls"] = true }
-- the item word, but not something a mage sells: "water breathing", "buff food", "need to drink"
local NOT_NEXT = { water = set { "breathing", "breath", "walking", "walk", "elemental", "elementals", "ele", "eles",
                                 "shield", "totem", "spirit", "spirits", "pouch", "pouches", "quest", "sample", "samples" },
                   food = set { "buff", "buffs", "poisoning", "quest" } }
local NOT_BEFORE = { water = set { "holy" }, food = set { "buff", "pet", "stat", "raid" } }
local VERB_BEFORE = set { "to", "i", "me", "can", "cant", "gotta", "must", "will", "ill", "lets", "u", "you", "we",
                          "gonna", "wanna" } -- "drink" as a verb
local NEGATE = set { "no", "not", "dont", "nah", "nope", "without", "didnt", "doesnt", "havent", "nvm", "neither" }
local NEGATE_JOIN = set { "and", "or", "nor", "n" } -- "dont need food or water": no to both
local NEGATE_SKIP = set { "any", "more", "need", "needs", "want", "the", "a", "some", "i" }
local THANK = set { "thanks", "thank", "thx", "ty", "tyvm", "tysm", "tx", "thnx", "ty4" }
local THANK_SKIP = set { "u", "you", "ya", "so", "much", "very", "again" }
local BUY = set { "wtb", "lf", "need", "needs", "needing", "buying", "buy", "want", "wanting", "wants", "seeking",
                  "paying", "looking" }
local BUY_STRONG = set { "wtb", "lf", "buying", "buy", "looking", "paying", "seeking" }
local ASK = set { "any", "anyone", "any1", "anybody", "someone", "somebody", "who", "can", "could", "u", "you", "got",
                  "have", "has" } -- with a "?": "any water?", "can someone make food?"
local PLEASE = set { "pls", "plz", "please", "can", "could", "any", "anyone", "any1", "anybody", "someone",
                     "somebody", "more", "another" }
local ORDER_SELLER = set { "wts", "lfw", "offering" } -- always selling
local SELL_WORD = set { "selling", "sell", "sells" } -- selling, unless someone is asked: "anyone selling water?"
local SELL_ASKER = set { "anyone", "any1", "anybody", "someone", "somebody", "who", "u", "you", "ya", "any" }
local ORDER_CONTACT = set { "pst", "whisper", "whisp", "msg", "pm" }
local GROUP_TALK = set { "lfm", "lfg", "tank", "healer", "healers", "heals", "dps" }
local STACK_WORD = set { "stack", "stacks", "stk", "stks", "x" }
local NUMBER_WORD = { a = 1, an = 1, one = 1, two = 2, three = 3, four = 4, five = 5, six = 6 }
local PRICE_UNIT = set { "s", "g", "c", "sil", "silver", "gold", "copper", "gp" }
local LEVEL_WORD = set { "lvl", "level", "lv", "lev" }
local ITEM_LEVEL = set { 15, 25, 35, 45, 55, 65 } -- conjured food and water's item levels: "water 55"
-- a bare number right before the item that reads as its level ("WTB 55 WATER",
-- "wtb 55 mage water"): only the top two item levels, which no one counts in
local LEVEL_BEFORE = set { 45, 55 }
local LEVEL_FILLER = set { "mage", "conjured" } -- words that may sit between that number and the item
local ORDER_WORDS = {} -- a city name of your own made of these isn't a place in an order (Match.OrderCity)
for _, group in ipairs({ ITEM, BUY, STACK_WORD, NUMBER_WORD, PRICE_UNIT, LEVEL_WORD, LEVEL_FILLER, ASK, PLEASE, NEGATE_SKIP,
                         set { "sweet", "cinnamon", "roll", "rolls", "mages", "silv", "each", "ea", "per", "half", "full", "whole", "single", "double",
                               "silvers", "golds", "coppers", "of",
                               "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen",
                               "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty", "forty", "fifty",
                               "sixty", "seventy", "eighty", "ninety", "hundred", "couple", "few", "dozen", -- and the conjured waters' names
                               "fresh", "purified", "spring", "mineral", "sparkling", "crystal" } }) do
    for word in pairs(group) do ORDER_WORDS[word] = true end
end
local ORDER_MAX = 6 -- stacks in one trade window
local ITEM_HINT = { "water", "drink", "food", "bread", "muffin", "rye", "pumpernickel", "sourdough", "roll" }

-- A number at words[j] as stacks: "2 stacks", "2x", "x2" and "a stack" are
-- stacks (20 or more there is a count); a bare number is a count of items.
local function stacksAt(words, j)
    local word, after = words[j], words[j + 1]
    local n = tonumber(word)
    if not n then
        return STACK_WORD[after] and after ~= "x" and NUMBER_WORD[word] or nil
    end
    if STACK_WORD[after] or words[j - 1] == "x" then
        return n >= 20 and math.ceil(n / 20) or math.max(1, n)
    end
    return math.max(1, math.ceil(n / 20))
end

-- An order for conjured food or water in a chat line, or nil:
--   { kind = "water" | "food" | "both", stacks = total, water = n, food = n, level = n }
-- water and food are stacks of 20 (only the kinds asked for); level is the
-- level they gave ("lvl 45 water"). loose: a whisper, /say, a customer, or a
-- line that asks for a portal too, where the item word is enough; public chat
-- also needs a buy word, and an advert or a mage's "anyone need water?" isn't one.
function Match.ParseOrder(message, loose)
    -- an item link's numbers ("|Hitem:8079::60|h") would read as quantities: drop the link part first
    local plain = visibleText(message or "")
    local lowered = plain:lower()
    local hinted = false
    for _, hint in ipairs(ITEM_HINT) do
        if lowered:find(hint, 1, true) then
            hinted = true
            break
        end
    end
    if not hinted then
        return nil
    end
    -- adverts, in any chat: "portals to any city for tips in water 55", "portal service"
    if Match.Parse(plain).advert then
        return nil
    end
    local split = lowered:gsub("(%d)(%a)", "%1 %2"):gsub("(%a)(%d)", "%1 %2") -- "2x", "x2", "20s", "lvl45"
    local words, text = tokenize(split)
    local has = {}
    for _, word in ipairs(words) do
        has[word] = true
    end
    local function any(group)
        for word in pairs(group) do
            if has[word] then
                return true
            end
        end
        return false
    end
    local question = has["?"] and any(ASK)

    -- sellers, everywhere: "wts water", "selling water, anyone?"; but someone
    -- asking "anyone selling water?" or "who sells food" is a buyer
    if any(ORDER_SELLER) then
        return nil
    end
    for index, word in ipairs(words) do
        if SELL_WORD[word] and not (SELL_ASKER[words[index - 1]] or SELL_ASKER[words[index - 2]]) then
            return nil
        end
    end
    -- a mage offering, in any chat: "anyone need water?", "need food?", "who needs water"
    for index, word in ipairs(words) do
        if OFFER_VERB[word] and (OFFER_SUBJECT[words[index - 1]] or (index == 1 and has["?"])) then
            return nil
        end
    end
    if not loose then
        if not (any(BUY) or question) or any(GROUP_TALK) or lowered:find("%f[%a]lf%d") then
            return nil
        end
        -- "portals, food and water, pst": an advert, unless they say they're buying
        if (any(ORDER_CONTACT) or text:find(" w me ", 1, true)) and not any(BUY_STRONG) then
            return nil
        end
    end
    -- "thanks, the water was great": thanks with nothing asked
    if any(THANK) and not (any(BUY) or any(PLEASE) or has["?"] or lowered:find("%d")) then
        return nil
    end

    -- every mention of food or water that is one
    local mentions = {}
    local i, negatedAt = 1, nil -- negatedAt: the last word of the last item said no to
    while i <= #words do
        local word, kind, last = words[i], nil, i
        if words[i + 1] and ITEM_PAIR[word .. " " .. words[i + 1]] then
            kind, last = "food", i + 1
        else
            kind = ITEM[word]
        end
        if kind then
            local keep = not (NOT_NEXT[kind][words[last + 1]] or NOT_BEFORE[kind][words[i - 1]])
            if keep and (word == "drink" or word == "drinks") and VERB_BEFORE[words[i - 1]] then
                keep = false
            end
            -- said no to: "no water", "dont need any food", or joined to one that
            -- was ("dont need food or water", "no food/water")
            local j, k = i - 1, i - 1
            while j >= 1 and NEGATE_SKIP[words[j]] do
                j = j - 1
            end
            while k >= 1 and NEGATE_JOIN[words[k]] do
                k = k - 1
            end
            if NEGATE[words[j]] or (negatedAt and k == negatedAt) then
                keep, negatedAt = false, last
            end
            for k = i - 1, 1, -1 do -- "thanks for the water": thanked for, not asked for
                local before = words[k]
                if not keep or BUY[before] or PLEASE[before] or before == "?" then
                    break
                elseif before == "for" or before == "4" then
                    local t = k - 1
                    while t >= 1 and THANK_SKIP[words[t]] do
                        t = t - 1
                    end
                    keep = not THANK[words[t]]
                    break
                end
            end
            if keep then
                mentions[#mentions + 1] = { kind = kind, first = i, last = last }
            end
        end
        i = last + 1
    end
    if #mentions == 0 then
        return nil
    end

    -- numbers that are a price ("30s", "1g") or a level ("lvl 45") aren't quantities
    local taken, level = {}, nil
    for j, word in ipairs(words) do
        local n = tonumber(word)
        if n and LEVEL_WORD[words[j - 1]] then
            taken[j] = true
            if n >= 1 and n <= 80 then
                level = level or n
                for _, mention in ipairs(mentions) do -- "lvl 45 food and lvl 55 water": the item after it
                    if mention.first > j then
                        mention.level = mention.level or n
                        break
                    end
                end
            end
        elseif n and PRICE_UNIT[words[j + 1]] then
            taken[j] = true
        end
    end
    -- nor is an item level next to the item: "water 55" is Conjured Crystal
    -- Water, not 55 of them ("water 55 stacks" and "water x 55" are counts), and
    -- so is a bare 45 or 55 right before it ("wtb 55 mage water", "wtb 2x 55
    -- water"; "55 stacks of water" and "x 55 water" are counts). A number between
    -- two items goes the way the line reads: "water 55 food 45" after each,
    -- "55 water, 45 food" before each.
    local function after()
        for _, mention in ipairs(mentions) do
            local j = mention.last + 1
            if ITEM_LEVEL[tonumber(words[j])] and not taken[j] and not STACK_WORD[words[j + 1]] then
                taken[j], level, mention.level = true, level or tonumber(words[j]), mention.level or tonumber(words[j])
            end
        end
    end
    local function before(mention)
        local j = mention.first - 1
        while LEVEL_FILLER[words[j]] do
            j = j - 1
        end
        -- "x 55" counts, but "2x 55" is 2 stacks of 55
        local counted = words[j - 1] == "x" and not (tonumber(words[j - 2]) and not taken[j - 2])
        if LEVEL_BEFORE[tonumber(words[j])] and not taken[j] and not counted then
            return j
        end
    end
    local prefix = before(mentions[1]) ~= nil
    if not prefix then
        after()
    end
    for _, mention in ipairs(mentions) do
        local j = before(mention)
        if j then
            taken[j], level, mention.level = true, level or tonumber(words[j]), mention.level or tonumber(words[j])
        end
    end
    if prefix then
        after()
    end

    -- how many: "water x2" or "water 2 stacks" right after it, else a number
    -- before it ("2 stacks of water", "20 water"), else a number after it
    -- ("water 20"), else the item it is joined to ("2 stacks of food and water")
    for _, mention in ipairs(mentions) do
        local a, b = mention.last + 1, mention.last + 2
        if not taken[a] and not taken[b] and tonumber(words[b]) and words[a] == "x" then
            mention.n, taken[b] = stacksAt(words, b), true
        elseif not taken[a] and tonumber(words[a]) and STACK_WORD[words[b]] then
            mention.n, taken[a] = stacksAt(words, a), true
        end
    end
    -- "water 40 food 20": the first item has a number right after it and none
    -- before, so each number right after an item is that item's
    local first = mentions[1]
    if tonumber(words[first.last + 1]) and not taken[first.last + 1] and not tonumber(words[first.first - 1]) then
        for _, mention in ipairs(mentions) do
            local j = mention.last + 1
            if not mention.n and tonumber(words[j]) and not taken[j] then
                mention.n, taken[j] = stacksAt(words, j), true
            end
        end
    end
    for index, mention in ipairs(mentions) do
        local stop = mentions[index - 1] and mentions[index - 1].last or 0
        for j = mention.first - 1, math.max(stop + 1, mention.first - 6), -1 do
            local n = not mention.n and not taken[j] and stacksAt(words, j)
            if n then
                mention.n, taken[j] = n, true
                break
            end
        end
    end
    for index, mention in ipairs(mentions) do
        local stop = mentions[index + 1] and mentions[index + 1].first or #words + 1
        for j = mention.last + 1, math.min(stop - 1, mention.last + 3) do
            local n = not mention.n and not taken[j] and stacksAt(words, j)
            if n then
                mention.n, taken[j] = n, true
            end
        end
    end
    local JOIN = { ["and"] = true, n = true, ["or"] = true, also = true }
    for index, mention in ipairs(mentions) do
        for _, other in ipairs({ mentions[index - 1] or false, mentions[index + 1] or false }) do
            if not mention.n and other and other.n and other.kind ~= mention.kind then
                local from, to = math.min(other.last, mention.last), math.max(other.first, mention.first)
                local joined = true
                for j = from + 1, to - 1 do
                    joined = joined and JOIN[words[j]] or false
                end
                mention.n = joined and other.n or nil
            end
        end
    end

    local order, own = { level = level }, {}
    for _, mention in ipairs(mentions) do
        order[mention.kind] = math.max(order[mention.kind] or 0, mention.n or 1)
        own[mention.kind] = own[mention.kind] or mention.level
    end
    -- "wtb 45 food and 55 water": a level for each kind; "water and food 55" shares one
    if own.water and own.food and own.water ~= own.food then
        order.levels = own
    end
    return Match.FinishOrder(order)
end

-- Whether players of this faction can be in a city on this client
local function canBeIn(key, faction)
    local city = ns.CityByKey[key]
    return not city.later and (city.faction == "Both" or city.faction == faction)
end

-- A name that is also an ordinary word: "if", "og", "some darn water", "50 silv"
local function ambiguous(word)
    local entry = ALIASES[word]
    return entry and not entry.place and (entry.weak or word == "darn" or word == "silv") or false
end

-- "2stacks", "50s", "1g50s", "mage": a count, a price or a word of the order
local function orderWord(word)
    for letters in word:gmatch("%a+") do
        if not ORDER_WORDS[letters] then return false end
    end
    return true
end

-- A town or zone Wooty knows, spelt as one word: "razorhill"
local function squeezedPlace(word)
    for _, names in ipairs({ pickupTowns, originNames }) do
        for name, place in pairs(names) do
            if not ns.CityByKey[place] and name:gsub(" ", "") == word then return true end
        end
    end
end

-- Whether a line offers a choice or a way: "org or ...", "org / ...", "org bank
-- -> ...". Between words of the order it doesn't: "food or water", "45/55".
-- Nor beside these: "55 or higher", "pst or whisper me", "now or later".
local OR_WORDS = set { "higher", "lower", "above", "below", "better", "best", "less", "fewer", "so", "all", "max", "both",
                       "either", "pst", "whisper", "whisp", "w", "pm", "msg", "inv", "invite", "trade", "mail", "me", "now",
                       "later", "today", "tonight", "soon", "cheap", "cheaper", "free", "tip", "tips" }
local function choiceOrRoute(text)
    if text:find("<%s*[%-=]") or text:find("\226[\134\135]") then return true end -- "<-", and arrow characters
    local words = {}
    for _, word in ipairs((tokenize(visibleText(text):gsub("[/\\]", " or ")))) do
        if word ~= "?" then words[#words + 1] = word end
    end
    for i, word in ipairs(words) do
        if word == ">" or word == "to" or word == "or"
            and not (words[i - 1] and words[i + 1] and (orderWord(words[i - 1]) or OR_WORDS[words[i - 1]])
                and (orderWord(words[i + 1]) or OR_WORDS[words[i + 1]])) then
            return true
        end
    end
    return false
end

-- A city name of your own that is all order words, counts or prices ("mage",
-- "x2"): never a place in an order
local function ordinaryName(mention, words)
    if not mention.custom then return false end
    for i = mention.first, mention.last do
        if not orderWord(words[i]) then return false end
    end
    return true
end

-- Whether every city in the line is only such a name; towns no portal goes to
-- don't matter.
function Match.OnlyOrdinaryNames(parsed)
    local found = false
    for _, mention in ipairs(parsed.mentions) do
        if ordinaryName(mention, parsed.placeWords) then
            found = true
        elseif not mention.place then
            return false
        end
    end
    return found
end

-- Whether an order names a city it isn't said from, clearly or not: "wtb water
-- uc or org", "sw or if" in Stormwind. isHere(key): the city you're in.
function Match.OtherCity(parsed, faction, isHere)
    local words, named = parsed.placeWords, {}
    for _, mention in ipairs(parsed.mentions) do
        local ordinary = ordinaryName(mention, words)
        for i = mention.first, mention.last do named[i] = ordinary or mention.last > mention.first end
        if not ordinary and ns.CityByKey[mention.key] and not isHere(mention.key)
            and (mention.role == "dest" or mention.last > mention.first or not ambiguous(words[mention.first])) then
            return true
        end
    end
    for i, word in ipairs(words) do
        local entry = not named[i] and ambiguous(word) and ALIASES[word]
        if entry and canBeIn(entry.key, faction) and not isHere(entry.key) then return true end
    end
    return false
end

-- The one city a food or water order names ("wtb mage water org"), or nil
-- (2.7.1): a water buyer goes nowhere, so it's where they are. Only for a line
-- Match.ParseOrder reads as an order, and only a clear one. Anything else
-- reads as it did in 2.7.0: a portal word, a place already said ("in org"), a
-- direction ("to org"), a second city or place ("org or ..."), or an ambiguous name of a city
-- your faction can be in (Alliance: "sw or if", "sw if you can"; for Horde "if"
-- is only a word, so it's ignored).
function Match.OrderCity(parsed, faction, text)
    if parsed.service or parsed.origin then return nil end
    local words, key, named, own = parsed.placeWords, nil, {}, {}
    for _, mention in ipairs(parsed.mentions) do
        local ordinary = ordinaryName(mention, words)
        for i = mention.first, mention.last do
            named[i] = mention.last > mention.first -- "thunder bluff": not the ambiguous "thunder"
        end
        if not ordinary and (mention.last > mention.first or not ambiguous(words[mention.first])) then
            if mention.place or mention.role or (key and key ~= mention.key) then return nil end
            key = mention.key
            for i = mention.first, mention.last do own[i] = true end
        end
    end
    if not key or not canBeIn(key, faction) or choiceOrRoute(text) then return nil end
    for i, word in ipairs(words) do
        if not named[i] and ambiguous(word) and canBeIn(ALIASES[word].key, faction) then return nil end
        -- a second place Parse leaves out: "org or bb", "org / un goro", "org or razor hill"
        local joined, phrase = words[i + 1] and ALIASES[word .. words[i + 1]], word
        if joined and joined.place or squeezedPlace(word) then return nil end
        for n = i, math.min(i + 3, #words) do
            if n > i then phrase = phrase .. " " .. words[n] end
            local place, part = knownOrigin(phrase), false
            for k = i, n do part = part or own[k] end
            -- "theramore isle" is the city's own name; "swamp of sorrows" isn't, whatever you call "swamp"
            if place and not ns.CityByKey[place] and not (part and place:find(key, 1, true) == 1) then return nil end
        end
    end
    return key
end

-- The level an order asks for one kind at, or nil: its own ("45 food and 55
-- water") or the order's shared one.
function Match.OrderLevel(order, kind)
    return order and (order.levels and order.levels[kind] or order.level)
end

-- Caps an order's water and food at the six trade slots between them (both
-- asked for: three each at most, the larger cut first) and fills in kind and stacks.
function Match.FinishOrder(order)
    local water, food = math.min(order.water or 0, ORDER_MAX), math.min(order.food or 0, ORDER_MAX)
    while water + food > ORDER_MAX do
        if water >= food then
            water = water - 1
        else
            food = food - 1
        end
    end
    order.water, order.food = water > 0 and water or nil, food > 0 and food or nil
    if order.levels and not (order.water and order.food) then -- one kind left: its own level is the order's
        order.level = order.levels[order.water and "water" or "food"] or order.level
        order.levels = nil
    end
    order.kind = order.water and order.food and "both" or order.water and "water" or "food"
    order.stacks = water + food
    return order
end

local function splitList(text)
    local out = {}
    for item in (text or ""):gmatch("[^,]+") do
        item = item:gsub("^%s+", ""):gsub("%s+$", ""):lower()
        if item ~= "" then
            out[#out + 1] = item
        end
    end
    return out
end
Match.SplitList = splitList

-- channels shared between cities, so the sender may be anywhere
local PUBLIC_LINKED = { TRADE = true, LFG = true, OTHER = true, WOOTY = true }

-- Mages learn their first city portals (Stormwind, Ironforge, Orgrimmar,
-- Undercity) at 40, Darnassus and Thunder Bluff at 50, the teleports at 20
-- and 30, and Conjure Water rank 1 at level 4. "water 55" is Conjured Crystal
-- Water (rank 7, mage level 60; the item needs level 55).
-- Source: warcraft.wiki.gg Classic infoboxes, checked 2026-12-02.
Match.PORTAL_LEVEL = 40

-- What another mage's line in public chat is. class: their class token
-- ("MAGE"); level: their level when the game shows it, else nil.
--   "seller" : 40 or over, so they make portals, food and water themselves:
--              their portal and food or water lines are selling, never a
--              request or an order. Level unknown: a sell word, an advert or
--              an offer ("anyone need a port?").
--   "buyer"  : under 40, so they can't make a portal: the usual rules, and the
--              "skip mages" tick doesn't apply to them.
--   "asking" : level unknown with a buy word ("wtb port to uc", "need water"):
--              not an advert, so it's judged as a request and an order is
--              taken (public chat needs the buy word), but the "skip mages"
--              tick still decides the invite.
--   nil      : not a mage; a whisper (it's to you: the usual rules); or level
--              unknown and nothing either way, where the tick decides the
--              portal and an order needs a buy word, as for "asking".
function Match.MageVerdict(parsed, src, class, level)
    if class ~= "MAGE" or src == "WHISPER" then
        return nil
    elseif level then
        return level >= Match.PORTAL_LEVEL and "seller" or "buyer"
    elseif parsed.advert or parsed.offer or (parsed.seller and not parsed.strongIntent) then
        return "seller" -- "wtb water, anyone selling?" has a buy word: asking
    elseif parsed.strongIntent then
        return "asking"
    end
    return nil
end

-- Decides what to do with a parsed message.
--   src : WHISPER, SAY, YELL, GENERAL, TRADE, LFG, DEFENSE, OTHER, WOOTY (the WootyPortals channel),
--         PARTY (party or raid chat: someone already in your group)
--   env : { db = settings, myCity = city key or nil, myTown and myZone = optional local names, destEnabled = function(key),
--           sender = short name (no realm), message = raw text,
--           class = class token or nil, level = their level or nil (Match.MageVerdict) }
-- Returns: invite (bool), code, human readable reason, isRequest (worth logging)
function Match.Decide(parsed, src, env)
    if parsed.pickupOnly then
        return false, "pickup", "requests a Liminal Passage pickup", false
    end
    local db = env.db
    local private = (src == "WHISPER" or src == "SAY")

    -- Is this a portal request at all?
    local isRequest
    if src == "PARTY" then
        -- the group talks about portals all the time ("the portal is up"): strict, or a line
        -- that is just a city ("uc pls"), whatever strictPublic says
        isRequest = (parsed.service and (parsed.intent or parsed.dest ~= nil))
            or (db.destinationOnly and parsed.bare and parsed.dest ~= nil)
    elseif private and db.destinationOnly then
        isRequest = parsed.service or parsed.dest ~= nil or (src == "WHISPER" and parsed.invite)
    elseif db.strictPublic then
        isRequest = parsed.service and (parsed.intent or parsed.dest ~= nil)
    else
        isRequest = parsed.service
    end

    -- your "always invite" phrases make it a request; everything below still applies (1.2.0)
    local always = not (isRequest or src == "PARTY") and Match.ListIn(db.alwaysPhrases, env.message)
    -- public chat: "wtb tb to uc" has no portal word but can't be much else (2.8.3)
    local routed = parsed.routed and not (isRequest or always or private or src == "PARTY")
    if always or routed then
        isRequest = true
    end

    -- sellers before the strict test, so an advert says so rather than "not a portal request"
    local mage = Match.MageVerdict(parsed, src, env.class, env.level)
    if src ~= "WHISPER" and db.skipSellers and (parsed.service or isRequest) and (parsed.seller or mage == "seller") then
        if mage == "seller" and env.level then
            return false, "seller", "a level " .. env.level .. " mage sells portals, they don't buy them", false
        end
        return false, "seller", "looks like another mage advertising", false
    end
    if not isRequest then
        return false, "nomatch", "not a portal request", false
    end

    if db.blocked and db.blocked[(env.sender or ""):lower()] then -- keyed by lowercase name (ns.BlockKey)
        return false, "blocked", "player is on your block list", false
    end
    local banned = Match.ListIn(db.blockedWords, env.message) -- whole words; *word* anywhere (1.2.0)
    if banned then
        return false, "blocked", "contains blocked word \"" .. banned .. "\"", false
    end

    if parsed.origin and (db.skipOtherOrigin or routed) and parsed.origin ~= env.myCity
        and not samePlace(parsed.origin, env.myTown) and not samePlace(parsed.origin, env.myZone)
        and not samePlace(parsed.origin, env.mySubzone) then
        return false, "origin", "they are in " .. parsed.origin .. ", not here", true
    end
    if parsed.dest and parsed.dest == env.myCity and db.skipMyCityDestination then
        return false, "mycity", "wants a portal to " .. parsed.dest .. ", where you already are", true
    end
    if parsed.dest and not env.destEnabled(parsed.dest) then
        return false, "dest_off", "you are not selling " .. parsed.dest, true
    end
    if not parsed.dest and parsed.placeDest then
        local place = parsed.placeDest:gsub("(%a)([%w]*)", function(a, b) return a:upper() .. b end)
        return false, "place", "wants " .. place .. ", which you don't portal to", true
    end
    if not parsed.dest and parsed.unknownDest then
        local word = parsed.unknownDest:gsub("^%a", string.upper)
        return false, "unknown_dest", "wants a port to " .. word .. ", which isn't a portal city", true
    end
    if not parsed.dest and db.requireDestination then
        return false, "nodest", "no destination given", true
    end
    if not parsed.origin and PUBLIC_LINKED[src] and db.skipUnknownOrigin then
        return false, "unknown_origin", "did not say where they are", true
    end

    return true, "invite", "invite", true
end
