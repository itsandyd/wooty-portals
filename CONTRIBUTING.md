# Contributing to Wooty Portals

Thanks for helping. Wooty Portals is a World of Warcraft: Forever add-on, and this
repository holds its source exactly as released on CurseForge.

## Questions and ideas

Ask in the [GuidesForGamers Discord](https://discord.gg/kUDCVyyY2u). It's the
quickest way to get an answer, and other mages there may already know.

## Reporting a bug

Open an issue with the **Bug report** form. The most useful reports include:

- the Wooty Portals version (`/wooty` shows it in the Settings title);
- whether you were selling as a mage or buying as a customer;
- what you did, what you expected and what happened instead;
- any error text (with `/console scriptErrors 1` turned on);
- for a missed or wrong invite, the chat line exactly as it was typed.
  `/wooty test <message>` shows what Wooty decides for a line.

Please leave out other players' names when you paste chat.

## Suggesting a feature

Open an issue with the **Feature request** form, and say who it helps (mages,
customers or both) and how you'd use it in game.

## Pull requests

1. Fork the repository and make your change on a branch.
2. Keep each pull request to one change, in the style of the code around it.
3. Say what it fixes or adds, and how you tested it in game.
4. Say if it changes anything Wooty sends to other players: WootyNet, the
   leaderboard, whispers, or party, guild and channel messages.

Changes are reviewed and tested before they go into a CurseForge release, and
this repository is updated with each release. Because the repository mirrors
the released files, a merged change may arrive here as part of the next release
rather than as your own commit.

By contributing, you agree that your work is released under the MIT licence in
[LICENSE](LICENSE).

## Making your own Wooty add-on

See [FAMILY.md](FAMILY.md) for the Wooty family: naming, the W logo, how Wooty
add-ons talk in game, and a starter add-on to copy.
