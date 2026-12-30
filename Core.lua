-- Core.lua: namespace, saved settings, city data and small client helpers.
local ADDON, ns = ...
_G.WootyPortals = ns

ns.VERSION = "2.12.3"
-- How many chat channels a character can be in: the game's own number, or 20 if it
-- doesn't give a sensible one.
local chatConstants = type(Constants) == "table" and Constants.ChatFrameConstants
local maxChannels = type(chatConstants) == "table" and chatConstants.MaxChatChannels
ns.MAX_CHANNELS = type(maxChannels) == "number" and maxChannels >= 10 and maxChannels <= 100
    and maxChannels % 1 == 0 and maxChannels or 20
-- Wooty's own icon (original art, design/export-logo.cjs): the .toc, the title bar and, if picked, the minimap button
ns.ICON = "Interface\\AddOns\\WootyPortals\\Media\\wooty-portals.tga"

-- Prepend each release. Plain strings apply to both roles. Role-specific
-- entries can include a button that opens a setting without changing it.
ns.NEWS_HISTORY = {
    {
        version = "2.12.3",
        { mage = "The waiting-list whisper now starts \"I'm full right now.\" instead of \"My party's full right now.\", so it's right in a raid too. If you changed that message, yours stays as it is." },
    },
    {
        version = "2.12.2",
        { mage = "Fixed: in a raid you lead, Wooty stopped inviting at your party's limit and told the next person your party was full. Now it invites up to 10 customers, or the number you set for Customers at once in a raid in Settings > Targeting. If your party becomes a raid while people are waiting, they're invited right away, in order. There's nothing to set up." },
    },
    {
        version = "2.12.1",
        "Fixed: in 10 or more chat channels, Wooty stopped joining its own channels and told you 10 was the game's limit. The game allows more, so Wooty now joins up to the game's own number, 20. There's nothing to set up.",
        { mage = "Fixed: the Water button on a customer's row said \"1 stack of water for\" and their name, as if they'd ordered it. Hover it and it now says it's not an order, and with a trade open it still says Water, not Fill. Real orders look the same as before." },
        { mage = "Right-clicking the status of a customer who ordered food or water now whispers \"One moment!\" until you have all of it, then \"Trade me!\". Hover the status to see the words first." },
        { customer = "Fixed: in Find a mage, if a row changed to another mage while you held the mouse button on it, letting go could call or whisper the new mage. Now it does nothing and asks you to choose again." },
    },
    {
        version = "2.12.0",
        { mage = {
            text = "Customers can now find your open shop in Find a mage, if you want. When you open your shop, Wooty asks once per character. Yes, list me shows your name to customers in the same city while your shop is open in a city on your Cities tab, and also turns on Count me. No thanks, or closing the question, leaves you off. Nobody is listed without a yes, and an earlier OK to Count me isn't one. What's shared is what Count me already sends: your character name, city and Wooty version, now with a mark that says you may be listed. It goes through your guild, the hidden WootyNet channel and the WootyPortals channel (those you're in). You appear after about a minute. Customers don't see which portals you sell, so they may ask for one you don't have. Closing your shop or leaving the city takes you off; if that message is lost or you log out, your name can stay for up to 9 minutes. To change your answer, tick or untick List me on the Cities tab (type /wooty cities).",
            button = "Open Cities", open = function() ns.Options.Toggle("cities") end,
          },
          customer = {
            text = "Find a mage now also shows open shops in the city you're in, not only mages who are On call. Click Whisper to open a message asking for the portal you picked; edit it if you like, then press Enter to send. Only mages with Wooty 2.12.0 who agreed to be listed appear. After you log in, the list can take a few minutes to fill, and a mage may have left in the last 9 minutes or not sell that portal. This shares nothing new about you.",
            button = "Find a mage", open = function() ns.Customer.Open() end,
          } },
    },
    {
        version = "2.11.0",
        { mage = {
            text = "Quick messages: right-click a customer's status on the bar to whisper them the line that fits. Waiting list, or with you and waiting for a portal: \"One moment!\" In your group but somewhere else: where you are. With you and their portal is open: \"Portal is up!\" With you and they ordered food or water: \"Trade me!\" Hover the status to see the words first. Nothing is sent without your click, and the same words go to a person at most once every 10 seconds. Edit the words in Settings > Messages.",
            button = "Messages settings", open = function() ns.Options.Toggle("messages") end,
          } },
        { mage = {
            text = "Every customer in your group now has a Water button on their row. Click it once to open a trade and again to put in 1 stack, or up to 6 if you change it in Settings > Food & Water. You still accept the trade yourself. Someone with an order has their order button instead.",
            button = "Food & Water settings", open = function() ns.Options.Toggle("goods") end,
          } },
        { mage = "Shift + left-click Water or Food on the bar to conjure the best rank you know. Shift + right-click a customer's name to open a whisper to them. The clicks without Shift do what they did before." },
        { mage = "If you know Evocation, a button for it shows on the bar while it's ready. The game doesn't let add-ons see your mana, so it can't wait until you're low. It can't appear or go away during combat; it catches up afterwards. And an open portal's button now flashes at 29 and 15 seconds left. The flashes are only for you: they send nothing." },
    },
    {
        version = "2.10.0",
        { mage = {
            text = "New Prepaid tab, for customers who paid you up front for unlimited portals. To add someone, open Settings > Prepaid and type their full name, the gold they paid and how many days it lasts, then click Save. If they're in your group, you can left-click where they're going on the bar and choose Mark as prepaid. They get a Prepaid tag and no tip reminders. They still have to ask, and your block list, room, waiting list and runes apply as usual. The tab shows the portals they've used, what the runes cost you and the gold left after that. The gold you type isn't added to your tips. Wooty tells you once when someone's time ends, and nothing renews by itself. Send status whispers them their end date and count, only when you click it. It stays on your computer: other players' add-ons are never told.",
            button = "Open Prepaid", open = function() ns.Options.Toggle("prepaid") end,
          } },
        { mage = "Fixed for people who invite you while you're in a group: food or water they order while your invite is waiting is no longer forgotten, and an order they make after tipping is usually kept. And two more ways the game tells Wooty someone's class now count, so a class you skip gets fewer invites by mistake." },
    },
    {
        version = "2.9.1",
        { mage = {
            text = "While your shop is open, someone who tries to invite you while you're already in a group now gets one invite from you. If they asked for a city, food or water in the last 3 minutes, that's kept. Nothing happens if you've blocked them, there's no room, others are waiting, you're out of runes, you aren't the leader or Wooty sent them an invite in the last minute. The same goes if you only invite people who name a destination and they haven't. If they're still in their own group, the invite fails and Wooty doesn't try again. The game doesn't say what class they are, so a class you skip is only left out if Wooty has already seen theirs, in chat for example. It's on for everyone. To turn it off, untick Invite people who invite me while I'm in a group in Settings > Targeting.",
            button = "Targeting settings", open = function() ns.Options.Toggle("targeting") end,
          } },
        { mage = "Fixed: after \"pst\", a request to join or an invite of their own lets someone in automatically, a message with one of your ignored words in it no longer gets a reply or an order row before they've joined." },
    },
    {
        version = "2.9.0",
        { mage = {
            text = "While your shop is open, someone who whispers just \"pst\", \"interested\" or \"me pls\" within 5 minutes of your advert or yell is now invited automatically, as if they'd whispered \"inv\". \"Yes\" still only gets a row with an Invite button, and so does \"pst\" when there's no room, you're out of runes or they asked for a portal, food or water in the last 3 minutes. Someone in another group gets one invite, with no repeats. Only adverts and yells Wooty sends count. It's on for everyone. To turn it off, untick Invite people who answer my ad with just \"pst\" in Settings > Targeting.",
            button = "Targeting settings", open = function() ns.Options.Toggle("targeting") end,
          } },
        { mage = {
            text = "Someone who asks to join your group while your shop is open is now accepted automatically. When there's no room, they've ordered food or water or asked for a portal in the last 3 minutes, or you've blocked them or skip their class, the game's own window stays up and you decide. The same goes when a group member suggests someone. It's on for everyone. To turn it off, untick Accept requests to join my group in Settings > Targeting.",
            button = "Targeting settings", open = function() ns.Options.Toggle("targeting") end,
          } },
    },
    {
        version = "2.8.3",
        { mage = "In public chat, a line that only says \"WTB TB to UC\" now counts as a portal request without the word portal, when the city they're in is yours. It needs a buy word and two cities joined by \"to\", \"2\", \">\", \"-\" or \"from\". A please, a tip or a price is usually fine, but with other words in it Wooty may still ignore it. Your skipped classes, block list, room and runes apply as usual." },
    },
    {
        version = "2.8.2",
        { mage = {
            text = "The Cities tab can now count most open Wooty shops. When you open your shop, a one-time notice asks about Count me. OK or its x turns it on, and Turn it off leaves it off. Escape closes it without an answer, and it's back the next time you open your shop. Nothing is sent until you answer. If you'd already ticked Count me, nothing changes. With it on, while your shop is open in a city on the list, other Wooty players' add-ons receive your character name, the city and your Wooty version, through your guild, the hidden WootyNet channel and the WootyPortals channel (those you're in). The tab only shows a number. After you close your shop they can go on counting you for up to 9 minutes. To turn it off, untick Count me on the Cities tab (type /wooty cities). It's set for each character.",
            button = "Open Cities", open = function() ns.Options.Toggle("cities") end,
          },
          customer = "Wooty now asks each mage once whether their open shop may count on the Cities tab. Your add-on ignores those messages, and nothing new is sent from this character." },
        { mage = "With \"Invite food and water buyers\" on, someone invited for water now shows what they ordered, such as \"2 water\", instead of \"where to?\"." },
        { customer = "In a portal city, Write a request in Find a mage now writes \"WTB port to Thunder Bluff from Orgrimmar\", so mages with an open shop there can invite you. Anywhere else it still asks for a pickup." },
    },
    {
        version = "2.8.1",
        { mage = "Fixed: \"water and a port\" in party chat no longer drops the portal from the customer's row or saves their tip as a food and water sale. It now counts as asking for both, just like \"water and a port pls\"." },
    },
    {
        version = "2.8.0",
        { mage = {
            text = "Someone who whispers just \"pst\", \"me pls\" or \"interested\" within 2 minutes of your advert or yell now gets a row on your bar with an Invite button. Nothing is sent to them and nobody is invited until you click. With no room, Invite puts them on the waiting list. The row goes after 3 minutes. It's on for everyone. To turn it off, untick Show a row when someone answers my advert with just \"pst\" in Settings > Targeting.",
            button = "Targeting settings", open = function() ns.Options.Toggle("targeting") end,
          } },
        { mage = {
            text = "Right-click \"where to?\" on a customer's row to whisper them \"Where to?\". It shows \"sent\" when it went, and won't send again for 10 seconds. Left-click a destination to pick any city you sell from a small menu, instead of stepping through them. Edit the whisper in Settings > Messages.",
            button = "Messages settings", open = function() ns.Options.Toggle("messages") end,
          } },
    },
    {
        version = "2.7.1",
        { mage = {
            text = "Someone who orders food or water and only names a city (\"wtb mage water org\") now gets an order row instead of an invite when you're in another city. Buyers who only wanted food or water get their own thank-you and Wooty line after they tip. If you'd changed or emptied yours, your version is used for them too. Edit both in Settings > Messages.",
            button = "Messages settings", open = function() ns.Options.Toggle("messages") end,
          } },
    },
    {
        version = "2.7.0",
        { mage = {
            text = "The Cities tab can now count open shops, not only On call mages. To be counted, tick Count me on the Cities tab (type /wooty cities). It's off unless you tick it, for each character. While your shop is open in a city on the list, other Wooty players' add-ons then receive your character name, the city and your Wooty version, through your guild, the hidden WootyNet channel and the WootyPortals channel (those you're in). The list only shows a count. Untick it to stop. Mages who haven't ticked it, or haven't updated, aren't counted unless they're On call, so the real numbers may be higher. Changed in 2.8.2: a one-time notice now asks about it when you open your shop.",
            button = "Open Cities", open = function() ns.Options.Toggle("cities") end,
          },
          customer = "Mages can now choose to tell other Wooty mages which city their open shop is in. Your add-on ignores those messages, and nothing new is sent from this character." },
    },
    {
        version = "2.6.0",
        { mage = {
            text = "New Cities tab, to help you pick where to set up. For each portal city it shows how many people Wooty heard ask for a portal in the last hour, and how many Wooty mages have a recent On call offer there. Mages with an ordinary open shop aren't counted. It counts while your shop is closed too, but only what's said in the channels you've joined (even hidden ones, but not LocalDefense) and in /say and /yell near you, so give it a while after you log in. Open it from Settings or type /wooty cities. The buyer counts stay on your computer and are gone when you log out or /reload. Nothing new is shared.",
            button = "Open Cities", open = function() ns.Options.Toggle("cities") end,
          } },
    },
    {
        version = "2.5.1",
        { mage = {
            text = "Right-click Food or Water on the bar to yell the best you have for sale, full stacks first, with its level and your price if you set one. Tick what you sell and set prices in Settings > Food & Water. It goes to the same chat as your portal announcements (/yell unless you changed it), and you can edit the words in Settings > Messages. Left-click still opens the list of ranks.",
            button = "Food & Water settings", open = function() ns.Options.Toggle("goods") end,
          } },
        { mage = "Fixed for games not in English, or when item names haven't loaded yet: Wooty could take your conjured water for food. It now tells them apart, so \"Invite food and water buyers\" invites the right people, and order replies, adverts and trades use the right item." },
    },
    {
        version = "2.5.0",
        { mage = {
            text = "Your characters on the same realm and faction now share one leaderboard. Every mage any of them has met shows on all of them, so your alts see what your mage heard. Each character joins it after you've played it once on 2.5.0. Mages who turn sharing off, players you block, and the other faction stay hidden as before. Your own row shows on your alts only while that character shares its numbers. Nothing new is sent to other players.",
            button = "Sharing settings", open = function() ns.Options.Toggle("stats") end,
          },
          customer = "Your characters on the same realm and faction now share one leaderboard. Every mage any of them has met shows on all of them. Each character joins it after you've played it once on 2.5.0. Mages who turn sharing off, players you block, and the other faction stay hidden as before." },
    },
    {
        version = "2.4.5",
        { mage = "With \"Invite food and water buyers\" on, someone who orders food or water and says they're in another city (\"WTB water in UC\") is no longer invited. They get an order row instead, so you can go to them." },
    },
    {
        version = "2.4.4",
        { mage = "The food and water order reply now reads \"3 stacks of water, up to level 55\", since your stacks can be different levels." },
    },
    {
        version = "2.4.3",
        { mage = "The automatic reply to a food or water order now says how many full stacks you really have in your bags, instead of repeating the number they asked for." },
    },
    {
        version = "2.4.1",
        "If you're in too many chat channels, Wooty now tells you once that it couldn't join its hidden channel, and the leaderboard warns that you may miss updates. This note used to say 10 was the limit. The game allows more, and 2.12.1 fixed it.",
    },
    {
        version = "2.4.0",
        { mage = {
            text = "New option in Settings: automatically block players who go through your portal without tipping (off by default). Tick \"Block players who go through without tipping\" at the bottom of the Messages page. If they tip you later, the block is lifted.",
            button = "Messages settings", open = function() ns.Options.Toggle("messages") end,
          } },
    },
    {
        version = "2.3.1",
        "Right-clicking a mage on the leaderboard no longer hides them, and anyone you hid comes back.",
    },
    {
        version = "2.3.0",
        { mage = "A fresh look: the bar and settings now match Wooty Enchanting's clean style, in Portals blue.",
          customer = "The tour window (/wooty tour) has a fresh look to match Wooty Enchanting: the Wooty logo now sits beside its title." },
    },
    {
        version = "2.2.4",
        { mage = {
            text = "Wooty re-invites buyers who were busy much sooner and no longer ignores them for 10 minutes, so you win more customers from other mages. The 'leave your group' whisper now goes only to people who whisper you, and is friendlier. Wooty also notices 'anyone selling ports?' as a request.",
            button = "Targeting settings", open = function() ns.Options.Toggle("targeting") end,
          } },
    },
    {
        version = "2.2.3",
        { mage = {
            text = "Portals that use no runes (for example from a talent) are now noticed automatically, so invites work with an empty rune stack. The 'My portals don't use runes' box is now on the General page.",
            button = "General settings", open = function() ns.Options.Toggle("general") end,
          } },
    },
    {
        version = "2.2.2",
        { mage = "Fixed trades that could get stuck so no one could trade you until a /reload. If a trade Wooty opens for you never shows up, Wooty now cancels it after about a minute, and /wooty trade cancel clears one at any time.",
          customer = "Fixed trades that could get stuck so no one could trade you until a /reload." },
        "Fixed the 'blocked from an action' popup some players saw, especially with a gamepad. Wooty no longer adds anything to right-click menus. The /who button on the bar's \"where?\" rows still works.",
    },
    {
        version = "2.2.1",
        { mage = {
            text = "The minimap button shows the portal icon again: Orgrimmar for Horde, Stormwind for Alliance. To keep the Wooty icon there instead, pick Wooty under Minimap button icon in Settings › General. The game's add-on list and Wooty's windows keep the Wooty icon.",
            button = "General settings", open = function() ns.Options.Toggle("general") end,
          },
          customer = "The minimap button shows the portal icon again: Orgrimmar for Horde, Stormwind for Alliance." },
    },
    {
        version = "2.2.0",
        { mage = {
            text = "The leaderboard now fills in mages you haven't been online with. When someone asks for the board, sharing mages pass on a few of the latest rows they saw themselves in the last week. Your own row can be passed on the same way, only to Wooty players on your realm and faction; nothing new about you is shared. Grey rows came from another player: hover to see who passed them on. Turning off Share my numbers in Settings › Stats also asks others to drop your row.",
            button = "Sharing settings", open = function() ns.Options.Toggle("stats") end,
          },
          customer = "The leaderboard now shows mages who were online while you weren't. Sharing mages pass on the latest rows they saw in the last week. Grey rows came from another player: hover to see who passed them on." },
        { mage = "Wooty no longer invites food and water buyers who ask for a level you can't make yet; it shows a note instead." },
        "Wooty has its own icon: a W stepping out of a portal. You'll see it on the minimap button, in the game's add-on list and on Wooty's windows.",
        { mage = "Ideas from Khromium: every change below started as an idea from Khromium, a Wooty mage. Thank you!",
          customer = "Ideas from Khromium: mages using Wooty now understand more city spellings, like \"ogr\" for Orgrimmar and \"from ogrimar\", so they skip fewer people by mistake. Thank you, Khromium!" },
        { mage = "Wooty reads \"ogr\" as Orgrimmar and a misspelt city after from, frm or @ (\"portal from ogrimar\") as where they are. People in another city are skipped, and people standing in yours are no longer skipped by mistake. Nothing to set up." },
        { mage = {
            text = "New: \"where?\" rows. In Settings › Targeting › Who to skip, tick Trade, LFG, World and WootyPortals: skip requests that don't say where they are, then tick Instead of skipping them, hold them on the bar. Those requests wait on the bar with a /who button. Nothing is sent to them. Click /who: if they're in your town they're invited as usual, otherwise the row goes. With no answer they're skipped as before. Rows go after 90 seconds.",
            button = "Who to skip", open = function() ns.Options.Toggle("targeting") end,
        } },
        { mage = {
            text = "The customer list on the bar has headings: Player, Going to, Status. To see it with sample customers while your shop is closed, type /wooty demo or click Show sample customers in Settings › General. Nothing is sent, invited or traded. Click Clear demo or any x to clear it. Settings › General also has a Background opacity slider beside Bar size.",
            button = "General settings", open = function() ns.Options.Toggle("general") end,
        } },
        { mage = {
            text = "Short city names: in Settings › Messages › Portal announcement, tick Short city names to use ORG, UC, TB, SW, IF and DARN in your portal yells and the channel advert. Whispers and party chat keep the full names.",
            button = "Messages settings", open = function() ns.Options.Toggle("messages") end,
        } },
    },
    {
        version = "2.1.2",
        "No more \"No player named ... is currently playing\" lines in your chat from Wooty. It no longer whispers leaderboard data to players it already reaches through WootyNet, and the game's note about a player who just logged off is hidden when Wooty sent the whisper.",
        "The leaderboard shows gold the way the game does, like 57g 40s, instead of 57.4.",
        "Each leaderboard page fills the window down to the Previous and Next buttons.",
    },
    {
        version = "2.1.1",
        { mage = {
            text = "Wooty now finds other Wooty players by itself, so the leaderboard and On call work without the WootyPortals channel. It uses a hidden channel, WootyNet, that never shows in your chat. To stop it, untick Share data with other Wooty players in the background in Settings › General.",
            button = "General settings", open = function() ns.Options.Toggle("general") end,
          },
          customer = "Wooty now finds on-call mages and leaderboard totals by itself, without the WootyPortals channel. It uses a hidden channel, WootyNet, that never shows in your chat. To stop it, type /wooty net off." },
        { mage = {
            text = "Leaderboard sharing is now on for every mage, including yours if it was off. Others see your character name, level, Wooty version, gold tipped and paid rides this week and all time, and your customer count. Never customer names or chat. To turn it off, untick Share my numbers in Settings › Stats. It stays off.",
            button = "Sharing settings", open = function() ns.Options.Toggle("stats") end,
        } },
        "The leaderboard now finds mages who share their numbers in your guild, party or raid as well as in the WootyPortals channel.",
        "The leaderboard keeps its page count and sharing note at the bottom while you scroll the rows.",
        { mage = "Type /wooty to open Settings. Click the Discord or YouTube icon at the top and press Ctrl+C (Cmd+C on Mac) to copy the link.",
          customer = "Type /wooty tour to open the tour. Click the Discord or YouTube icon at the top and press Ctrl+C (Cmd+C on Mac) to copy the link." },
    },
    {
        version = "2.1.0",
        {
            mage = {
                text = "On the mage bar, click Open shop for chat buyers or On call to list your town and destinations. Only one can be active. Click Offer pickup to answer a public request. When a customer calls, click Accept to invite them.",
                button = "Pickup settings", open = function() ns.Options.Toggle("general") end,
            },
            customer = {
                text = "Type /wooty to open Find a mage and choose a destination. Choose Meet in town or Pick me up, then click Call beside an on-call mage. If there are no offers, click Write a request, choose a channel and click Open in chat. Edit your message and press Enter to send.",
                button = "Open finder", open = function() ns.Customer.Open() end,
            },
        },
        { mage = "In Settings › General, tick Take remote rides with Liminal Passage. Carry a Scroll of Liminal Passage and a portal rune. Once you and the caller are grouped and resting at supported inns or capitals, click Liminal Passage, then their portal.",
          customer = "For pickup, stay resting at a supported inn or capital until the mage arrives. Accept the party invite if the game asks. Click Leaderboard for mage totals." },
        { mage = {
            text = "In Settings › Stats, tick Share my numbers on the mage leaderboard to share your name, level, Wooty version, weekly and all-time gold tipped and paid rides, and all-time customer count. Customer names and chat stay private.",
            button = "Sharing settings", open = function() ns.Options.Toggle("stats") end,
        } },
        "Find a mage now lists on-call mages on Forever and leaves the Who window closed. Whispers and invites keep both parts of a name when the realm is missing.",
    },
    {
        version = "2.0.0",
        {
            customer = {
                text = "Type /wooty, pick a destination and click Refresh offers. Choose Meet in town or Pick me up, then Call.",
                button = "Open finder", open = function() ns.Customer.Open() end,
            },
            mage = {
                text = "Use Open shop for chat buyers or On call for finder bookings. For pickups, tick Take remote rides with Liminal Passage in Settings › General.",
                button = "Call settings", open = function() ns.Options.Toggle("general") end,
            },
        },
        "Remote pickups need a Scroll of Liminal Passage on the mage. Both players must be in the same party and resting at a supported inn or capital.",
        { mage = "Open /wooty board for mage totals. Choose whether to share yours in Settings › Stats.",
          customer = "Open /wooty board to see weekly and all-time tips." },
        { mage = "In Settings › Messages, edit the one-time Wooty invitation for new tippers." },
    },
    {
        version = "1.2.2",
        "This window is new: after each update it lists what changed, once. Type /wooty new to see it again.",
        { mage = {
            text = "Ignored words now stop food and water invites too. Set your portal words, buy words, city names and ignored words in Settings > Targeting. Try a chat line with /wooty test <message>.",
            button = "Targeting settings", open = function() ns.Options.Toggle("targeting") end,
        } },
    },
    {
        version = "1.2.1",
        { mage = "A single dash between cities now gives the right route: uc-org means Undercity to Orgrimmar." },
        { mage = "Wooty understands porty, poratl, portail and potral as portal words, orig, ogri, orgimar and porg for Orgrimmar, and purchasing and ltb as buy words. Close misspellings of portal, teleport and a city after a portal word are understood automatically." },
        { customer = "Mages using Wooty can understand more portal requests in chat, including uc-org for a route from Undercity to Orgrimmar and common misspellings of portal and teleport." },
    },
}
ns.WHATS_NEW = ns.NEWS_HISTORY[1]

-- Missing or unrecognizable last-seen versions get the latest four releases.
-- Use numeric components so that e.g. 2.0.10 sorts after 2.0.9.
local function versionParts(version)
    if type(version) == "string" then
        local a, b, c = version:match("^(%d+)%.(%d+)%.(%d+)$")
        if a then return tonumber(a), tonumber(b), tonumber(c) end
    end
end

local function newer(a, b)
    local x, y, z = versionParts(a)
    local i, j, k = versionParts(b)
    if not x then return false end
    if not i then return true end
    if x ~= i then return x > i end
    if y ~= j then return y > j end
    return z > k
end

local function newsRole()
    return ns.customerMode and "customer" or "mage"
end

function ns.NewsSince()
    local roleSeen = ns.db.newsSeen[newsRole()]
    local characterSeen = ns.char.newsSince
    return newer(characterSeen, roleSeen) and characterSeen or roleSeen
end

function ns.UnseenReleases()
    local visible, count = {}, 0
    if ns.WHATS_NEW.version ~= ns.VERSION then return count, visible end
    local since = ns.NewsSince()
    local acknowledged = ns.db.newsRead and ns.db.newsRead[newsRole()]
    local gap = 0
    for _, release in ipairs(ns.NEWS_HISTORY) do
        if not newer(release.version, since) then break end
        gap = gap + 1
    end
    if not ns.NEWS_HISTORY[gap + 1] or ns.NEWS_HISTORY[gap + 1].version ~= since then
        gap = math.min(gap, 4)
    end
    for i = 1, gap do
        local version = ns.NEWS_HISTORY[i].version
        if not (acknowledged and acknowledged[version]) then
            visible[version], count = true, count + 1
        end
    end
    return count, visible
end

function ns.MarkNewsSeen()
    local count, shown = ns.UnseenReleases()
    if count == 0 then return end
    local role = newsRole()
    if newer(ns.char.newsSince, ns.db.newsSeen[role]) then
        -- This alt joined after older releases still owed to established
        -- characters. Acknowledge only its newer releases for the whole role.
        ns.db.newsRead = ns.db.newsRead or {}
        local read = ns.db.newsRead[role] or {}
        ns.db.newsRead[role] = read
        for version in pairs(shown) do read[version] = true end
    else
        ns.db.newsSeen[role] = ns.VERSION
        local read = ns.db.newsRead and ns.db.newsRead[role]
        for version in pairs(read or {}) do
            if not newer(version, ns.VERSION) then read[version] = nil end
        end
    end
end

ns.onCall = false -- a shift starts with a click and ends on logout or reload
ns.open = false -- the shop always starts closed
ns.tickets = {} -- active customers, keyed by their row name (qualified when needed)
ns.queue = {} -- the waiting list while the party is full: ticket-shaped entries, in order
ns.orders = {} -- food and water orders from people who aren't customers, by name: ticket-shaped, orderOnly = true
ns.held = {} -- "where?" rows (2.2.0): requests that didn't say where they are, by name: ticket-shaped, whereOnly = true

---------------------------------------------------------------------------
-- Cities
---------------------------------------------------------------------------
-- aliases: words that always mean this city.
-- weak:    words that only count next to a marker ("to if", "port og"),
--          because they are also ordinary words or other abbreviations.
-- later:   a portal from a later expansion that WoW: Forever doesn't have. Never
--          offered or shown, but still recognised in chat so those requests
--          are skipped as "not selling" instead of being invited.
-- maybe:   a portal only some characters or game versions have. Found by its
--          name in the spellbook, and offered only once the character knows it.
ns.CITIES = {
    { key = "Orgrimmar", faction = "Horde", spellID = 11417, zones = { "Orgrimmar" },
      aliases = { "orgrimmar", "org", "orgri", "orgim", "orgrimar", "ogrimmar", "orgr", "orig", "ogri", "orgimar", "ogr" }, weak = { "og" } },
    { key = "Thunder Bluff", faction = "Horde", spellID = 11420, zones = { "Thunder Bluff" },
      aliases = { "thunder bluff", "thunderbluff", "tb" }, weak = { "thunder", "bluff" } },
    { key = "Undercity", faction = "Horde", spellID = 11418, zones = { "Undercity" },
      aliases = { "undercity", "under city", "uc" }, weak = {} },
    { key = "Silvermoon", faction = "Horde", spellID = 32267, zones = { "Silvermoon City" }, later = true,
      aliases = { "silvermoon", "silver moon", "smc", "silv" }, weak = {} },
    { key = "Stonard", faction = "Horde", zones = {}, maybe = true,
      aliases = { "stonard" }, weak = {} },
    { key = "Stormwind", faction = "Alliance", spellID = 10059, zones = { "Stormwind City", "Stormwind" },
      aliases = { "stormwind", "storm wind", "sw" }, weak = {} },
    { key = "Ironforge", faction = "Alliance", spellID = 11416, zones = { "Ironforge" },
      aliases = { "ironforge", "iron forge" }, weak = { "if" } },
    { key = "Darnassus", faction = "Alliance", spellID = 11419, zones = { "Darnassus" },
      aliases = { "darnassus", "darn", "darna", "darnas", "darnasus", "darnassuss" }, weak = {} },
    { key = "Exodar", faction = "Alliance", spellID = 32266, zones = { "The Exodar" }, later = true,
      aliases = { "exodar", "exo" }, weak = {} },
    { key = "Theramore", faction = "Alliance", zones = {}, maybe = true,
      aliases = { "theramore", "thera" }, weak = {} },
    { key = "Dalaran", faction = "Both", zones = {}, maybe = true,
      aliases = { "dalaran", "dala" }, weak = {} },
    { key = "Shattrath", faction = "Both", spellID = 33691, hordeSpellID = 35717, zones = { "Shattrath City" }, later = true,
      aliases = { "shattrath", "shatt", "shat", "shath" }, weak = {} },
}

-- Places people stand in when they ask for a portal but that no portal leads
-- to. "from <place>" is skipped as another location, and a request whose only
-- destination is one of these is skipped too (they want a warlock summon).
-- Matched with spaces ignored, so "winter spring" and "bootybay" count.
ns.PLACES = {
    "ratchet", "booty bay", "gadgetzan", "gadget", "everlook", "crossroads", "xroads", "tarren mill",
    "darkshire", "goldshire", "menethil", "southshore", "tanaris", "stv", "winterspring", "kargath",
    "grom'gol", "gromgol", "light's hope", "lhc", "epl", "wpl", "silithus", "cenarion hold", "azshara",
    "felwood", "hillsbrad", "barrens", "desolace", "feralas", "un'goro", "ungoro", "badlands",
}
-- Short forms that only count next to a marker ("to bb", "bb port", "from ws"),
-- so "bb" as a goodbye or a name in a longer line is ignored.
ns.PLACE_SHORT = { bb = "booty bay", ws = "winterspring" }

-- Short city names for the advert and the portal announcements, when ticked
-- (2.2.0, idea from Khromium). Whispers and party lines keep the full name.
ns.SHORT_CITY = {
    Orgrimmar = "ORG", Undercity = "UC", ["Thunder Bluff"] = "TB", Silvermoon = "SMC", Stonard = "STONARD",
    Stormwind = "SW", Ironforge = "IF", Darnassus = "DARN", Exodar = "EXO", Theramore = "THERA",
    Dalaran = "DALA", Shattrath = "SHATT",
}

function ns.CityName(key, short)
    return short and ns.db and ns.db.shortCityNames and ns.SHORT_CITY[key] or key
end

ns.CityByKey = {}
for _, city in ipairs(ns.CITIES) do
    ns.CityByKey[city.key] = city
end

---------------------------------------------------------------------------
-- Saved settings
---------------------------------------------------------------------------
local DEFAULTS = {
    channels = { WHISPER = true, SAY = true, YELL = true, GENERAL = true, TRADE = true, LFG = true,
                 DEFENSE = false, OTHER = false, WOOTY = true }, -- WOOTY: the WootyPortals community channel
    destinations = {}, -- [cityKey] = false to stop selling a portal you know

    skipOtherOrigin = true, -- "portal from Thunder Bluff" while I'm in Orgrimmar
    skipMyCityDestination = true, -- wants a portal TO the city I'm standing in
    skipUnknownOrigin = false, -- Trade/LFG/World requests that don't say where they are
    whereRows = false, -- with skipUnknownOrigin: hold them on the bar as "where?" with a /who button (2.2.0)
    requireDestination = false,
    strictPublic = true, -- public chat needs "portal" plus a buy word or a destination
    destinationOnly = true, -- whispers and /say: a city name alone is enough
    skipSellers = true,
    skipClasses = { MAGE = true }, -- classes never to auto-invite (other mages don't need a portal)
    quietParty = true, -- don't repeat the same party line when several people join or tip together
    replyInParty = true, -- talk to customers in party chat once they've joined; whispers otherwise
    turnInvites = true, -- a buyer who invites me to their group: decline it and invite them instead
    markSelf = false, -- a secure self marker from a portal click/key or the out-of-combat open click
    markIcon = 1, -- 1 star, 2 circle, 3 diamond, 4 triangle, 5 moon, 6 square, 7 cross, 8 skull
    blockedWords = "", -- whole words or phrases; *word* matches anywhere (1.2.0; older entries were starred once)
    extraService = "", -- your extra portal words, comma separated (1.2.0)
    extraIntent = "", -- your extra buy words
    cityWords = {}, -- [city key] = your extra names for that city
    alwaysPhrases = "", -- a line with one of these is a request (still skips sellers, the block list and the rest)
    blockedPlayers = "", -- the old comma list; InitDB moves it into blocked
    blocked = {}, -- [lowercase name, no realm] = { name = as typed, at = time(), reason = text }
    recruited = {}, -- [Transport.Key(customer)] = true after the one-time thank-you went out
    prepaid = {}, -- [full name and realm] = someone who paid up front (Shop.SavePrepaid, 2.10.0): never sent to anyone's add-on
    freeRides = {}, -- [lowercase name] = { name, n = portals taken without a tip, last = time() }: shown, never acted on

    maxTickets = 4,
    raidWhenFull = false, -- a full party you lead becomes a raid when people are waiting (messages then go to raid chat)
    raidMax = 10, -- customers at once in a raid, and in a party too while raidWhenFull is on; maxTickets is ignored then
    inviteCooldown = 120,
    declineCooldown = 600, -- seconds before re-inviting someone who said no, never answered, or left from another city
    -- seenVersion (no default): the version whose What's new was seen; none = updated from a version without What's new
    tour = { done = 0 }, -- the settings tour: done = the tour version finished or skipped, step = where it was left, shown = logins it opened at
    -- Party or Whisper for each message that goes to one customer (1.1.9): "party" uses
    -- party chat while they're in your party (when replyInParty is on), "whisper" always whispers
    via = { invite = "party", inviteOpen = "party", inviteClosing = "party", inviteNoDest = "party",
            wrongCity = "party", stock = "party", promo = "party", tip = "party", recruit = "party",
            noTip = "party", farewell = "party", unpaid = "whisper" },
    busyPublic = false, -- the "leave your group" whisper also goes to buyers who asked in public chat (1.1.8; off from 2.2.4)
    busyInvites = 3, -- invites to a buyer already in a group, the first included (1 to 5; Shop.BusyInvites; 2 before 2.2.4)
    stripRealm = true,
    sound = true,
    alertSound = "wooty", -- which of ns.SOUNDS plays for invites and joins
    afkProtection = true,
    afkThreshold = 4,
    locked = false,
    scale = 1,
    shortCityNames = false, -- ORG, UC, TB... in the advert and the portal announcements (2.2.0)
    barAlpha = 0.92, -- the bar's background opacity, 0.2 to 1; text and buttons stay solid (2.2.0)
    barShown = true,
    minimapButton = true, -- the button on the minimap's edge (UI.MinimapButton)
    minimapAngle = 215, -- where it sits on the edge, in degrees: 0 right, 90 top
    minimapIcon = "portal", -- the minimap button's icon: "portal" (your faction's portal spell) or "wooty" (2.2.1)

    runeCost = 1800, -- what one Rune of Portals costs you, in copper; taken off tips to show profit
    runeWarn = 5, -- say so after a portal leaves fewer runes than this; 0 never warns
    runesFree = false, -- portals use no rune (ticked by hand, or learnt from a cast): no cost, no warnings
    runesFreeAuto = true, -- with no rune in the bags, ask the game each session whether portals still cast (2.2.3); off once unticked by hand
    portalPrice = 1800, -- suggested starting tip in copper (a Rune of Portals costs about 18s); 0 to not mention one
    adChannels = { GENERAL = true, TRADE = true, LFG = false, DEFENSE = false, YELL = false, SAY = false },
    adStock = true, -- add ticked food and water to the advert
    pstRows = true, -- a short reply to your advert ("pst", "me pls") gets a row with an Invite button (2.8.0)
    pstInvite = true, -- a clear one ("pst", "me pls", not "yes") is invited as if they'd whispered "inv" (2.9.0)
    joinRequests = true, -- someone who asks to join your group while the shop is open is accepted (2.9.0)
    inviteBack = true, -- someone who invites you while you're in a group gets an invite from you, if there's room (2.9.1)
    orders = true, -- "wtb 2 stacks water" in chat: a button on their row opens a trade, a second click puts it in
    waterButtonStacks = 1, -- stacks the water button on a customer's row puts in the trade, 1 to 6 (2.11.0)
    inviteOrders = false, -- invite someone who orders food or water (no portal) as you would a portal buyer
    adRepeat = false, -- post the advert again on the next key press once adRepeatEvery has passed
    adRepeatEvery = 90, -- seconds; never under 60
    -- adRepeatWarned (no default): the one-time chat warning about repeat adverts was printed
    announceOnCast = true,
    announceChannel = "YELL",

    send = { invite = true, portalUp = true, inviteOpen = true, inviteClosing = true, lastCall = true, inviteNoDest = true, tip = true, noTip = true, farewell = false,
             wrongCity = true, stock = true, promo = false, recruit = true, busy = true, queued = true, order = true, unpaid = false },
    -- block someone who went through without tipping, UNPAID_WAIT s later (2.4.0); off unless ticked, never turned on for anyone
    autoBlockNonTippers = false,
    messages = {
        invite = "Wooty woot! Your portal to %destination% is spinning up, come on over. I'm in %location%! Tips start at %price%, pay what you like.",
        inviteOpen = "Wooty woot! Portal to %destination% is open, come on over. I'm in %location%!",
        inviteClosing = "Wooty woot! Portal to %destination% is open but closes in about %seconds% seconds, hurry over. I'm in %location%!",
        portalUp = "Portal to %destination% is open! Click it to go through. It closes in 60 seconds.",
        lastCall = "Last call for %destination%! The portal closes in %seconds% seconds, hop in now.",
        inviteNoDest = "Wooty woot! Where are you headed? Tell me your destination and I'll whip up a portal.",
        tip = "Wooty woot! Thanks for the tip, %name%, you're a legend. Come ride again anytime!",
        recruit = "Need a port again? Get Wooty Portals on CurseForge, it finds mages for you.",
        -- after a sale of only food or water (2.7.1), instead of tip and recruit
        tipGoods = "Wooty woot! Thanks for the tip, %name%, you're a legend. Enjoy, and come back anytime!",
        recruitGoods = "Need water or a port again? Get Wooty Portals on CurseForge, it finds mages for you.",
        noTip = "Enjoy your journey and thanks for choosing Wooty Portals. Safe travels!",
        farewell = "Thanks for riding Wooty Portals, safe travels!",
        unpaid = "Hope the trip went well, %name%! If you can spare a few silver for the portal, tips are always appreciated.",
        wrongCity = "Heads up: I'm in %location%, so I can only open portals from here.",
        busy = "No worries if you found a mage! If not, leave your group and I'll invite you again.",
        queued = "I'm full right now. You're next in line, I'll invite you as soon as a spot opens.",
        stock = "I also have %stock% if you need any. Pay what you like, just ask!",
        prepaidStatus = "You're prepaid %ends%. %count% so far!", -- the Send status button (2.10.0)
        whereTo = "Where to?", -- a right-click on a row's "where to?" (2.8.0)
        quickWait = "One moment!", -- a right-click on a row's status (2.11.0): which one goes out follows where they stand
        quickWhere = "I'm in %location%!",
        quickUp = "Portal is up!",
        quickTrade = "Trade me!",
        order = "Sure! I have %stock%. I'm in %location%, trade me when you're here.",
        promo = "Add your optional customer message here.",
        ad = "Wooty Portals open in %location%! Portals to %portals%. Tips start at %price%, pay what you like. PST for an invite!",
        adStock = "Mage food and water too: %stock%.",
        announce = "Portal to %destination% opening in %location%! Tips start at %price%. PST for an invite!",
        announceOpen = "Portal to %destination% is open in %location%! Tips start at %price%. PST for an invite!",
        announceLast = "Last call! Portal to %destination% in %location% closes in %seconds% seconds. PST now for an invite!",
        -- "selling": other Wooty mages would read "Mage level 25 water in ORG!" in /say as an order
        announceStock = "Mage selling %stock% in %location%! PST or trade me.",
    },

    spots = {}, -- [city or zone] = "on top of the bank": added to %location% while standing there
    goods = {}, -- [itemID] = { sell = bool, price = copper per stack of 20 }

    bar = { point = "CENTER", x = 0, y = 200 },

    stats = { sales = {}, requests = {}, casts = {}, runeBuys = {}, open = {}, openHour = {}, funnel = {}, activity = {} },
}

local CHAR_DEFAULTS = {
    remoteCalls = false,
    channel = true, -- join the WootyPortals community channel at login
    channelPrompted = false, -- the one-time "join the channel?" question was answered or seen
    -- channelPromptTries (no default): showings the game closed before they could be read
    channelWelcomed = false, -- the one-time "joined /N" line was printed
    channelShown = false, -- the channel was added to the main chat tab once
    countMe = false, -- tell other Wooty mages which city the open shop is in (Cities tab, 2.7.0). Since 2.8.2 a notice asks...
    countMeAsked = false, -- ...and this says they've answered it, or ticked or unticked the box themselves
    listMe = false, -- customers may see this mage's open shop, by name, in Find a mage (2.12.0). Only "Yes, list me" or its box...
    listMeAsked = false, -- ...and this says they've answered that question, or used its box
    wootyNet = true, -- share data with other Wooty players over the hidden WootyNet channel
}

local function mergeDefaults(target, defaults)
    for key, value in pairs(defaults) do
        if type(value) == "table" then
            if type(target[key]) ~= "table" then
                target[key] = {}
            end
            mergeDefaults(target[key], value)
        elseif target[key] == nil then
            target[key] = value
        end
    end
end

-- Older versions (1.1.0 on) set blockedPlayers to "" at every login; 2.5.0
-- leaves false. Finding "" (or no save) means an older version ran since the
-- last 2.5.x login, so every character's copy on the shared leaderboard is
-- out of date until that character plays on 2.5.x again (docs/shared-board-design.md).
local function bumpSharedEpoch(older)
    local sb = ns.db.sharedBoards
    if type(sb) ~= "table" then
        sb = {}
        ns.db.sharedBoards = sb
    end
    local epoch = sb.epoch
    if type(epoch) ~= "number" or epoch ~= epoch or epoch < 0 or epoch > 2 ^ 50 then
        -- A bad epoch: newer than every copy's, so all turn stale and none is lost.
        local top = 0
        for _, scope in pairs(sb) do
            for _, e in pairs(type(scope) == "table" and type(scope.chars) == "table" and scope.chars or {}) do
                local n = type(e) == "table" and e.epoch
                if type(n) == "number" and n == n and n > top and n <= 2 ^ 50 then top = n end
            end
        end
        sb.epoch = math.floor(top) + 1
    elseif older then
        sb.epoch = math.floor(epoch) + 1
    end
end

-- 2.7.1: food and water sales got their own thank-you and Wooty line. A mage
-- who changed or emptied the old ones keeps their own words for those sales too.
-- Runs before the defaults are filled in, on whichever character logs in first.
local OLD_TIP = "Wooty woot! Thanks for the tip, you're a legend. Come ride again anytime!"
local OLD_RECRUIT = "Thanks! Need a portal again? /join WootyPortals and ask there."
local function keepOwnWords(db)
    local messages = db.messages
    if type(messages) ~= "table" then return end
    local tip, recruit = messages.tip, messages.recruit
    if messages.tipGoods == nil and tip ~= nil and tip ~= DEFAULTS.messages.tip and tip ~= OLD_TIP then
        messages.tipGoods = tip
    end
    if messages.recruitGoods == nil and recruit ~= nil and recruit ~= DEFAULTS.messages.recruit
        and (recruit ~= OLD_RECRUIT or db.recruitTextMigrated) then -- put back after the move: their choice
        messages.recruitGoods = recruit
    end
end

function ns.InitDB()
    local fresh = type(WootyPortalsDB) ~= "table"
    local older = fresh or WootyPortalsDB.blockedPlayers ~= false
    if fresh then
        WootyPortalsDB = {}
    end
    keepOwnWords(WootyPortalsDB)
    mergeDefaults(WootyPortalsDB, DEFAULTS)
    ns.db = WootyPortalsDB
    if type(ns.db.newsSeen) ~= "table" then
        local prior = ns.db.seenVersion
        -- The 2.0.1 trial recorded the first role to read it for both roles.
        -- Offer that release once to each. Leave the original value intact.
        if prior == "2.0.1" then prior = "2.0.0" end
        if fresh then prior = ns.VERSION end
        ns.db.newsSeen = { mage = prior, customer = prior }
    end
    -- Classify each character before filling in its saved defaults, including
    -- the first new character played on an upgrading account.
    local newCharacter = type(WootyPortalsCharDB) ~= "table" or not next(WootyPortalsCharDB)
    local newSetup = newCharacter or fresh
    if type(WootyPortalsCharDB) ~= "table" then
        WootyPortalsCharDB = {}
    end
    -- "Count me" is on only if it was ticked before 2.8.2, which had no countMeAsked, or
    -- their answer is saved. Off, and nothing saved about it can send anything.
    local asked = WootyPortalsCharDB.countMeAsked
    local counting = WootyPortalsCharDB.countMe == true and (asked == nil or asked == true)
    WootyPortalsCharDB.countMe, WootyPortalsCharDB.countMeAsked = counting, counting or asked == true
    if not counting then WootyPortalsCharDB.counted = nil end
    -- Listed only with a saved yes, and never while they aren't counted. Without one they're asked.
    local yes, answered = WootyPortalsCharDB.listMe, WootyPortalsCharDB.listMeAsked == true
    WootyPortalsCharDB.listMe, WootyPortalsCharDB.listMeAsked = yes == true and answered and counting, answered
    -- Existing characters keep their choice. Only mage shops join by default.
    local mage = select(2, UnitClass("player")) == "MAGE"
    if WootyPortalsCharDB.channel == nil then WootyPortalsCharDB.channel = mage end
    mergeDefaults(WootyPortalsCharDB, CHAR_DEFAULTS)
    ns.char = WootyPortalsCharDB
    ns.char.takeCalls = nil -- the old shop setting never starts an On call shift
    if not ns.char.tour then
        if newSetup then ns.char.newsSince = ns.VERSION end
        ns.char.tour = { done = newSetup and 0 or 1,
            suggestSharing = mage and newSetup and not ns.char.board or nil }
    end
    -- the block list was a comma string; each name moves into the list once
    if type(ns.db.blockedPlayers) == "string" then
        for item in ns.db.blockedPlayers:gmatch("[^,]+") do
            local key, name = ns.BlockKey(item)
            if key ~= "" and not ns.db.blocked[key] then
                ns.db.blocked[key] = { name = name, at = time(), reason = "from your old list" }
            end
        end
    end
    -- false, not "": older versions write "", which is how 2.5.0 knows they ran
    ns.db.blockedPlayers = false
    bumpSharedEpoch(older)
    if not mage then return end -- a customer does not migrate seller settings or prune the sales history
    -- the thank-you now names the tipper; move over anyone still on the old wording
    if ns.db.messages.tip == OLD_TIP then
        ns.db.messages.tip = DEFAULTS.messages.tip
    end
    if not ns.db.recruitTextMigrated then
        if ns.db.messages.recruit == OLD_RECRUIT then
            ns.db.messages.recruit = DEFAULTS.messages.recruit
        end
        ns.db.recruitTextMigrated = true
    end
    -- 2.2.4: busy buyers are tried more often and told less. Saved settings still
    -- on the old defaults move to the new ones once; a changed one stays as set.
    if not ns.db.busyDefaults224 then
        if ns.db.busyInvites == 2 then ns.db.busyInvites = DEFAULTS.busyInvites end
        if ns.db.busyPublic == true then ns.db.busyPublic = DEFAULTS.busyPublic end
        if ns.db.messages.busy == "You're in a group already. Leave it and I'll invite you again." then
            ns.db.messages.busy = DEFAULTS.messages.busy
        end
        ns.db.busyDefaults224 = true
    end
    -- 2.12.3: the waiting-list whisper no longer says "party", which was wrong in a raid.
    -- The old default moves to the new one once; any other text stays as set.
    if not ns.db.queuedDefault2123 then
        if ns.db.messages.queued == "My party's full right now. You're next in line, I'll invite you as soon as a spot opens." then
            ns.db.messages.queued = DEFAULTS.messages.queued
        end
        ns.db.queuedDefault2123 = true
    end
    -- "already open" was split into an open line and a closing-soon line
    if ns.db.messages.inviteOpen == "Wooty woot! Your portal to %destination% is already open with about %seconds% seconds left, so hurry over. I'm in %location%!" then
        ns.db.messages.inviteOpen = DEFAULTS.messages.inviteOpen
    end
    -- customer counts used to mix hand invites into "joined", so start them afresh
    if not ns.db.stats.funnel.since then
        ns.db.stats.funnel = { since = time() }
    end
    ns.db.autoRemove = nil -- old saved value: the game blocks add-ons from removing party members on a timer, so the setting is gone
    -- 1.2.0: ban words match whole words; ones saved before keep matching anywhere (Andrew: option A)
    if not ns.db.blockedWordsWhole then
        local starred = {}
        for item in (ns.db.blockedWords or ""):gmatch("[^,]+") do
            item = item:gsub("^%s+", ""):gsub("%s+$", "")
            if item ~= "" then
                starred[#starred + 1] = (item:match("^%*.+%*$") or item:match("^%%.+%%$")) and item or ("*" .. item .. "*")
            end
        end
        ns.db.blockedWords = table.concat(starred, ", ")
        ns.db.blockedWordsWhole = true
    end
    if ns.Match and ns.Match.SetCustom then
        ns.Match.SetCustom(ns.db)
    end
    for key, pass in pairs(ns.db.prepaid) do -- only whole records: the list and the rides count on every field
        if type(pass) ~= "table" or type(pass.who) ~= "string" or type(pass.start) ~= "number" or type(pass.gold) ~= "number"
            or type(pass.used) ~= "number" or type(pass.cost) ~= "number" or pass.ends and type(pass.ends) ~= "number" then
            ns.db.prepaid[key] = nil
        end
    end
    -- a non-tipper not seen for 90 days is forgotten
    for key, entry in pairs(ns.db.freeRides) do
        if type(entry) ~= "table" or time() - (tonumber(entry.last) or 0) > 90 * 86400 then
            ns.db.freeRides[key] = nil
        end
    end
end

-- The block list's key for a player, and the name trimmed: lowercase, realm
-- dropped. Names can contain a space ("First Last"); only a hyphen splits a realm.
function ns.BlockKey(name)
    name = type(name) == "string" and (name:gsub("^%s+", ""):gsub("%s+$", "")) or ""
    return (name:match("^([^%-]+)") or ""):gsub("%s+$", ""):lower(), name
end

function ns.DefaultMessage(key)
    return DEFAULTS.messages[key]
end

---------------------------------------------------------------------------
-- Output
---------------------------------------------------------------------------
function ns.Print(message)
    print("|cff69ccf0[Wooty Portals]|r " .. tostring(message))
end

function ns.Money(copper)
    copper = math.floor(tonumber(copper) or 0)
    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper % 10000) / 100)
    local rest = copper % 100
    local parts = {}
    if gold > 0 then
        parts[#parts + 1] = gold .. "g"
    end
    if silver > 0 then
        parts[#parts + 1] = silver .. "s"
    end
    if rest > 0 or #parts == 0 then
        parts[#parts + 1] = rest .. "c"
    end
    return table.concat(parts, " ")
end

-- "1g 50s", "30s", "25" (bare numbers are silver) -> copper
function ns.ParseMoney(text)
    text = (text or ""):lower()
    local gold = tonumber(text:match("(%d+)%s*g")) or 0
    local silver = tonumber(text:match("(%d+)%s*s")) or 0
    local copper = tonumber(text:match("(%d+)%s*c")) or 0
    if gold == 0 and silver == 0 and copper == 0 then
        silver = tonumber(text:match("(%d+)")) or 0
    end
    return gold * 10000 + silver * 100 + copper
end

---------------------------------------------------------------------------
-- Client helpers. Forever answers with Retail's C_* namespaces; older Classic
-- clients still have the globals, so each helper tries both.
---------------------------------------------------------------------------
function ns.IsSecret(...)
    if not issecretvalue then
        return false
    end
    for i = 1, select("#", ...) do
        if issecretvalue((select(i, ...))) then
            return true
        end
    end
    return false
end

function ns.ChatLocked()
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown then
        return C_ChatInfo.InChatMessagingLockdown() and true or false
    end
    return false
end

-- Visible chat has no delivery receipt. A successful local call normally
-- returns nothing; a protected-action refusal can also return nothing.
-- Only recurring posts pass a repeat key. A manual advert can always retry.
local refusedRepeats, reportedRefusal = {}, false
function ns.SendChat(text, chatType, target, repeatKey, manual)
    if ns.IsSecret(text, target) or type(text) ~= "string" or text == "" then return false end
    if repeatKey and refusedRepeats[repeatKey] and not manual then return false end
    -- WootyNet carries add-on data only: never visible chat
    if chatType == "CHANNEL" and ns.Net and ns.Net.IsSlot(target) then return false end
    local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
    local ok, result = ns.Guarded("SendChatMessage", send, text:sub(1, 255), chatType, nil, target)
    if ok and not ns.IsSecret(result) and (result == nil or result == true or result == 0) then return true end
    if repeatKey then refusedRepeats[repeatKey] = true end
    if not reportedRefusal then
        reportedRefusal = true
        ns.Print("The game didn't allow Wooty to send a chat message. Type it yourself, or use the Ad button to retry an advert.")
    end
    return false
end

function ns.TrySendChat(text, chatType, target)
    if ns.ChatLocked() then return false end
    return ns.SendChat(text, chatType, target)
end

function ns.Whisper(name, text)
    if ns.IsSecret(name) or type(name) ~= "string" or name == "" then return false end
    return ns.SendChat(text, "WHISPER", name)
end

-- A player's whole name. On Forever UnitName gives only the first name
-- (a first name) while chat gives the full name; UnitFullName returns the
-- surname as its second value. Elsewhere that second value is a realm.
function ns.UnitName(unit)
    local first, second
    if UnitFullName then
        first, second = UnitFullName(unit)
    end
    if first == nil then
        first = UnitName(unit)
    end
    if ns.IsSecret(first, second) or type(first) ~= "string" or first == "" then
        return nil
    end
    if type(second) == "string" and second ~= "" and not first:find(" ", 1, true) then
        local squashed = second:gsub("%s", "")
        local realm = (GetNormalizedRealmName and GetNormalizedRealmName()) or (GetRealmName and GetRealmName()) or ""
        if squashed ~= (realm or ""):gsub("%s", "") then
            return first .. " " .. second
        end
    end
    return first
end

function ns.Invite(name)
    if C_PartyInfo and C_PartyInfo.InviteUnit then
        C_PartyInfo.InviteUnit(name)
    else
        InviteUnit(name)
    end
end

-- Calls a protected client function; true only if it neither errored nor was
-- refused. A refused call doesn't error: the client fires ADDON_ACTION_BLOCKED
-- (or _FORBIDDEN) during it instead, which this frame catches. Each caller says
-- where it may run; most protected calls need a click or key press.
local currentGuard
local refusalWatch = CreateFrame("Frame")
for _, event in ipairs({ "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }) do
    pcall(refusalWatch.RegisterEvent, refusalWatch, event)
end
refusalWatch:SetScript("OnEvent", function(_, event, addon, func)
    if not currentGuard or ns.IsSecret(addon) or addon ~= ADDON then return end
    if ns.IsSecret(func) or type(func) ~= "string" then func = "UNKNOWN()" end
    local short = func:match("([%w_]+)%s*%(") or func:match("([%w_]+)$")
    local guard = currentGuard
    while guard do
        if not guard.name or not short or short == "UNKNOWN" or short == guard.name then
            guard.blocked = event .. " " .. func
        else
            guard.other = event .. " " .. func
        end
        guard = guard.parent
    end
end)

local function guarded(name, fn, ...)
    if type(fn) ~= "function" then return false, nil, "API unavailable" end
    local call = { name = name, parent = currentGuard }
    currentGuard = call
    local ok, result = pcall(fn, ...)
    currentGuard = call.parent
    if call.blocked then return false, result, call.blocked end
    if not ok then
        local detail = not ns.IsSecret(result) and type(result) == "string" and result or "Lua error"
        return false, result, detail
    end
    return true, result, call.other
end

-- An optional API name narrows attribution to that function. Anonymous
-- wrappers keep the conservative behavior, as do UNKNOWN() refusals.
function ns.Guarded(fn, ...)
    if type(fn) == "string" then return guarded(fn, ...) end
    return guarded(nil, fn, ...)
end

-- Removes someone from the party; true if the game took it. Only ever called
-- from the x button's click: the client blocks it without a hardware event, so
-- never call it from a timer or an event.
function ns.Uninvite(name)
    return ns.Guarded((C_PartyInfo and C_PartyInfo.UninviteUnit) or UninviteUnit, name)
end

function ns.SpellName(spellID)
    if C_Spell and C_Spell.GetSpellName then
        return C_Spell.GetSpellName(spellID)
    elseif GetSpellInfo then
        return (GetSpellInfo(spellID))
    end
end

function ns.SpellTexture(spell)
    if C_Spell and C_Spell.GetSpellTexture then
        return C_Spell.GetSpellTexture(spell)
    elseif GetSpellTexture then
        return (GetSpellTexture(spell))
    end
end

-- Looking a spell up by NAME only resolves for spells in the player's own
-- spellbook, which makes it a rank- and ID-independent "do I know this" test.
local function knownSpellByName(name)
    if C_Spell and C_Spell.GetSpellInfo then
        local info = C_Spell.GetSpellInfo(name)
        if info then
            return info.spellID, info.iconID
        end
    elseif GetSpellInfo then
        local found, _, icon, _, _, _, spellID = GetSpellInfo(name)
        if found then
            return spellID, icon
        end
    end
end

local function spellKnownByID(spellID)
    if not spellID then
        return nil
    end
    if IsPlayerSpell then
        return IsPlayerSpell(spellID) and true or false
    elseif IsSpellKnown then
        return IsSpellKnown(spellID) and true or false
    elseif C_SpellBook and C_SpellBook.IsSpellKnown then
        return C_SpellBook.IsSpellKnown(spellID) and true or false
    end
    return nil -- no way to ask on this client
end

ns.SpellKnownByID = spellKnownByID

-- Works out which portals this character can cast.
function ns.RefreshPortals()
    local faction = UnitFactionGroup("player")
    ns.myPortals = {}
    for _, city in ipairs(ns.CITIES) do
        city.mine = not city.later and (city.faction == "Both" or city.faction == faction)
        city.spellName = "Portal: " .. city.key
        city.known = false
        if city.mine then
            local fallbackID = (faction == "Horde" and city.hordeSpellID) or city.spellID
            local spellID, icon = knownSpellByName(city.spellName)
            if spellID and spellKnownByID(spellID) == false then
                spellID = nil
            end
            if not spellID and spellKnownByID(fallbackID) then
                spellID = fallbackID
            end
            city.known = spellID and true or false
            city.mine = city.known or not city.maybe
            city.castID = spellID or fallbackID
            -- the client's own name for it, which /cast needs on a non-English client
            local castName = city.castID and ns.SpellName(city.castID)
            city.castName = (not ns.IsSecret(castName) and type(castName) == "string" and castName ~= "") and castName
                or city.spellName
            -- a "maybe" portal this character doesn't know has no spell ID at all
            city.icon = icon or (city.castID and ns.SpellTexture(city.castID))
                or "Interface\\Icons\\Spell_Arcane_PortalOrgrimmar"
        end
        if city.mine then
            ns.myPortals[#ns.myPortals + 1] = city
        end
    end
end

function ns.DestEnabled(key)
    local city = ns.CityByKey[key]
    if not city or not city.known then
        return false
    end
    return ns.db.destinations[key] ~= false
end

function ns.MyZone()
    local zone = GetRealZoneText and GetRealZoneText()
    if ns.IsSecret(zone) then return "" end
    if not zone or zone == "" then
        zone = GetZoneText and GetZoneText()
        if ns.IsSecret(zone) then return "" end
    end
    return zone or ""
end

-- The portal city with this zone name, or nil for anywhere else.
function ns.CityForZone(zone)
    for _, city in ipairs(ns.CITIES) do
        for _, name in ipairs(city.zones) do
            if name == zone then
                return city.key
            end
        end
    end
    return nil
end

-- The portal city the player is standing in, or nil out in the world.
function ns.MyCity()
    local zone = ns.MyZone()
    local subZone = GetSubZoneText and GetSubZoneText()
    if ns.IsSecret(subZone) or not subZone then subZone = "" end
    for _, city in ipairs(ns.CITIES) do
        for _, name in ipairs(city.zones) do
            if name == zone then
                return city.key
            end
        end
        -- a town only counts as a portal city for mages who can port to it
        if city.maybe and not city.known then
        elseif city.key == zone or (subZone ~= "" and subZone:find(city.key, 1, true)) then
            return city.key
        end
    end
    return nil
end

-- Where a customer should walk to: the city, or "Kargath, Badlands" out in the
-- world, plus the spot note saved for this place ("on top of the bank").
function ns.Where(short)
    local place = ns.MyCity()
    local key = place or ns.MyZone()
    if not place then
        local subZone = GetSubZoneText and GetSubZoneText() or ""
        place = (subZone ~= "" and subZone ~= key) and (subZone .. ", " .. key) or key
    end
    if place == key and ns.MyCity() then place = ns.CityName(key, short) end
    local spot = ns.db.spots and ns.db.spots[key]
    if spot and spot ~= "" then
        place = place .. ", " .. spot
    end
    return place
end

function ns.SetSpot(text)
    text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    ns.db.spots = ns.db.spots or {}
    ns.db.spots[ns.MyCity() or ns.MyZone()] = text ~= "" and text or nil
end

-- Fills %destination%, %location%, %subzone%, %name%, %tip%, %stock% and %price%.
-- values.short: the advert or a portal announcement, where the cities may be
-- short (ns.CityName). values.location: said instead of where you are.
function ns.Format(text, values)
    values = values or {}
    local fill = {
        destination = values.destination and ns.CityName(values.destination, values.short) or "your destination",
        location = values.location or ns.Where(values.short),
        subzone = (GetSubZoneText and GetSubZoneText()) or "",
        name = values.name or "",
        tip = values.tip or "",
        stock = values.stock or "",
        portals = values.portals or "",
        seconds = values.seconds or "",
        ends = values.ends, -- "until Jan 28" and "14 portals": only in a prepaid customer's status
        count = values.count,
        price = ns.Money(ns.db.portalPrice or 0),
    }
    return (text:gsub("%%(%a+)%%", function(key)
        return fill[key:lower()]
    end))
end

-- Alert sounds to choose from: { key, label, sound file or game sound id }.
ns.SOUNDS = {
    { "wooty", "Wooty woot!", "Interface\\AddOns\\WootyPortals\\Sounds\\wooty-woot.mp3" },
    { "ready", "Ready check", 8960 },
    { "warning", "Raid warning", 8959 },
    { "ping", "Map ping", 3175 },
    { "auction", "Auction bell", 5274 },
}

-- force plays it even with alerts turned off, for previewing in the options.
function ns.PlayAlert(force)
    if not (ns.db.sound or force) then
        return
    end
    local sound = ns.SOUNDS[1][3]
    for _, option in ipairs(ns.SOUNDS) do
        if option[1] == ns.db.alertSound then
            sound = option[3]
        end
    end
    if type(sound) == "string" then
        -- a file that can't be played (missing, or added without restarting the game) falls back to the ready check
        if PlaySoundFile and PlaySoundFile(sound, "Master") then
            return
        end
        sound = 8960
    end
    if PlaySound then
        PlaySound(sound, "Master")
    end
end
