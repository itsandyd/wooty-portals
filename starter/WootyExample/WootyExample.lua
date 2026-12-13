-- Wooty Example: the smallest Wooty family add-on. Copy the folder, rename
-- every "WootyExample" and "Wooty Example" to your add-on's name, and build
-- from here. See FAMILY.md in the Wooty Portals repository.
local ADDON = ...
local PREFIX = "WOOTYEXAMPLE" -- your own add-on message prefix: at most 16 characters, never "WOOTY"

local function say(text)
    print("|cff69ccf0Wooty|r Example: " .. text)
end

-- The game has these on C_ChatInfo; older clients have them as globals.
local function api(name)
    return (C_ChatInfo and C_ChatInfo[name]) or _G[name]
end

-- WootyNet's number, only while the player is already in it. This add-on
-- never joins it, so it takes no channel slot and respects /wooty net off.
local function wootyNet()
    if api("InChatMessagingLockdown") and api("InChatMessagingLockdown")() then return nil end
    local id = GetChannelName("WootyNet")
    if type(id) == "number" and id > 0 then return id end
end

local function hello()
    local id = wootyNet()
    if not id then
        say("WootyNet isn't joined, so there's no one to say hello to.")
        return
    end
    api("SendAddonMessage")(PREFIX, "hello", "CHANNEL", id)
    say("said hello on WootyNet.")
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" and ... == ADDON then
        WootyExampleDB = WootyExampleDB or { hellos = 0 }
        api("RegisterAddonMessagePrefix")(PREFIX)
    elseif event == "CHAT_MSG_ADDON" then
        local prefix, message, _, sender = ...
        -- The channel echoes your own messages back; skip those.
        local me = UnitName("player")
        if prefix == PREFIX and message == "hello" and sender ~= me and sender:sub(1, #me + 1) ~= me .. "-" then
            WootyExampleDB.hellos = WootyExampleDB.hellos + 1
            say(sender .. " says hello.")
        end
    end
end)

SLASH_WOOTYEXAMPLE1 = "/wootyexample"
SlashCmdList.WOOTYEXAMPLE = function(msg)
    if msg == "hello" then
        hello()
    else
        say("loaded. /wootyexample hello says hello to other players of this add-on.")
    end
end
