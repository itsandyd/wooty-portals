# Wooty Example

The smallest Wooty family add-on for WoW: Forever. It loads, adds
`/wootyexample`, and with `/wootyexample hello` says hello over WootyNet to other
players running it (only while you're already in WootyNet, which Wooty Portals
joins for you).

## Make it yours

1. Copy this folder into `World of Warcraft/_forever_/Interface/AddOns/` and
   rename it `Wooty<Thing>` (for example `WootyFishing`).
2. Rename `WootyExample.toc` and `WootyExample.lua` to match the folder, and
   change the `.lua` name inside the `.toc`.
3. In both files, replace `WootyExample` and `Wooty Example` with your name, and
   pick your own `PREFIX` (at most 16 characters, never `WOOTY`) and slash
   command.
4. Set `## Author:` and `## Version:` in the `.toc`.
5. Restart the game, or `/reload` if the folder was already there when the game
   started.

The naming, the W logo and the WootyNet notes are in
[FAMILY.md](../../FAMILY.md). Questions: the
[GuidesForGamers Discord](https://discord.gg/kUDCVyyY2u).
