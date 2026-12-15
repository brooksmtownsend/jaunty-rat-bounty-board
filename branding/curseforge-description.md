## Summary (short field)

Jaunty Rat's weekly PvP bounty board: kill your assigned race/class target and get a screenshot-ready card for Discord.

## Description

**Jaunty Rat Bounty Board** is the Jaunty Rat guild's weekly world PvP bounty hunt.

Each week every hunter on the board is assigned a race/class combination, like a Night Elf Druid or a Dwarf Hunter. Find one out in the world, take them down, and a **Bounty Claimed** card pops up. Screenshot it and post it in Discord.

### The card shows

- The victim's name in their class colour, plus their level, race, class and guild
- Who claimed it, and whether it's a first kill or a repeat
- Where and when it happened
- Your board for the week, with a ✓ or ✗ for each bounty

The **Screenshot** button hides itself and saves a clean shot to your Screenshots folder.

### Commands

| Command | What it does |
| --- | --- |
| `/bounty` | Show your board in chat |
| `/bounty test` | Preview the card |
| `/bounty last` | Show your last claim card again |
| `/bounty claim` | Claim a dead enemy player you're targeting, if the card didn't pop |
| `/bounty me <name>` | Link an alt to your name on the board |
| `/bounty loose` | Also count matching enemies you didn't have targeted |
| `/bounty reset` | Clear your progress |

### How kills are detected

The game no longer lets addons read the combat log, so the addon can't see who landed the killing blow. Instead it watches enemy players you're fighting (your target, focus, mouseover and nameplates). A kill counts when a matching enemy dies while you're in combat with them:

- If they were your target or focus, it counts.
- If you only saw them on a nameplate, it counts when you also get an honorable kill.

If a kill doesn't register, target the corpse and type `/bounty claim`.

### For officers

Each week the board lives in `Bounties.lua`. To start a new week, update the week label and the list of hunters and targets, then share the new version. Everyone's kill counts reset when they next log in.
