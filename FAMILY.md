# The Wooty family

Wooty Portals is the first of a small family of WoW: Forever add-ons that share a
name, a look and a way of finding each other in game. Wooty Lockpicking by LJay
is in the family too. If you'd like to make one, this page is for you, and the
[GuidesForGamers Discord](https://discord.gg/kUDCVyyY2u) is the place to say hello.

## Naming

- Call it **Wooty \<Thing\>**: Wooty Portals, Wooty Lockpicking, Wooty Fishing.
- Folder and `.toc` name without the space, for example `WootyFishing/WootyFishing.toc`.
- In the `.toc` title, colour "Wooty" the family blue, as Wooty Portals does:
  `## Title: |cff69ccf0Wooty|r Fishing`.
- Slash commands: something short and your own (`/wooty` belongs to Wooty Portals).
- Saved variables: prefix them with your folder name (`WootyFishingDB`) so
  they never clash with another family member's.

## The W logo

The family mark is a cream **W** on the thing the add-on is about: a portal for
Wooty Portals, a padlock for Wooty Lockpicking. The plain W is the family's own
mark, for the Discord and anything that speaks for all of the add-ons.

- Ask in the Discord before you use it. You'll get your add-on's version (the W
  on your thing) in the sizes CurseForge, Discord and the game need, so the
  family looks the same everywhere.
- Use it for family add-ons only, and don't change the W itself (colour, shape
  or angle). Your thing behind it is yours to pick.
- Keep Blizzard art out of the mark. In game, ship it as your own `.tga` file.

## How Wooty add-ons talk in game

Everything here comes from Wooty Portals' own code (`Net.lua`, `Transport.lua`,
`Discovery.lua`, `Board.lua`), which is in this repository.

**WootyNet.** A hidden chat channel that carries only add-on messages, so Wooty
players find each other without joining a visible channel. Wooty Portals joins
it a little after login, once General and Trade have taken `/1` and `/2` (or
after 90 seconds), so it never takes their numbers. It removes WootyNet from
every chat window and filters its join, leave and notice lines, and it never
sends visible chat there. It doesn't join when the player already has the
game's limit of ten channels, and it stops trying for the session if the server
refuses it (a password, a ban) or the player leaves it by hand. Players can
turn it off in Settings › General or with `/wooty net off`, and Wooty then
leaves the channel.

**Messages.** Wooty Portals sends add-on messages (`SendAddonMessage`) with the
prefix `WOOTY`. Each message is `1|<kind>|<field>|<field>…` (format version 1,
a one-letter kind, then that kind's fields in a fixed order), at most 255
characters. Every field has a type and is checked on the way in; a message with
an unknown kind, a bad field, a field too many or the wrong route is dropped,
and so are a player's own messages echoed back. No message carries
a customer's name. Sends go through one queue, at most one every 1.25 seconds.

| Kinds | What they carry | Routes |
| --- | --- | --- |
| `R`, `B`, `W` | Leaderboard rows: level, the week, copper and tips for the week and in total, buyers, version. `B` asks for rows, `W` withdraws yours. | WootyNet, the WootyPortals channel, guild, party, raid, whisper |
| `O`, `N`, `F` (`S`, `Q` for 2.0 clients) | On call offers: busy or not, the cities sold, town, resting, queue length, version. `N` asks for offers, `F` ends yours. An offer is forgotten after 90 seconds unless it's sent again. | WootyNet, the WootyPortals channel, guild; replies by whisper |
| `C`, `A`, `D`, `X`, `P`, `U` | A customer booking an on-call mage and the ride's progress. | Whisper only |
| `H` | Checks which party members run Wooty. | Party only |

**Routes.** WootyNet comes first. Older clients only listen on the visible
WootyPortals channel, so a player in both sends to both. Guild, party, raid and
whispers work without either channel. Sends wait while the game's chat is
locked down or the player is inside an instance.

**Limits the game sets.** Add-on messages and channels stay within one faction,
so Horde and Alliance players never see each other's rows or offers. The
leaderboard repeats a player's row about every 30 minutes, not on every change.

### If your add-on talks too

- Use your own prefix (for example `WOOTYFISH`, at most 16 characters). Never send with
  `WOOTY`; Wooty Portals reads every message on it as its own.
- You may send on WootyNet while the player is already in it: look its number up
  with `GetChannelName("WootyNet")`. That way you don't take another of the
  player's ten channel slots, and a player who turned WootyNet off isn't in it.
- If you join WootyNet yourself, behave as `Net.lua` does: wait for `/1` and
  `/2`, hide the channel and its notices, send no visible chat, stop on a
  refusal or a `/leave`, and give the player a way to turn it off.
- Send only what your add-on needs, say in your add-on what it shares, and keep
  your sends slow (Wooty uses one every 1.25 seconds at most).

## The starter add-on

[`starter/WootyExample`](starter/WootyExample) is the smallest Wooty family
add-on: a `.toc`, one Lua file and a README. It loads, has a slash command, and
can say hello to other players of your add-on over WootyNet. Copy the folder,
rename it to `Wooty<Thing>`, and follow its README.
