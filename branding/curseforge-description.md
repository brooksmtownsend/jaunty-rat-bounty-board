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

### Minimap button

There are no commands to remember: everything lives on the rat button on your minimap.

- **Left-click**: claim the dead enemy player you're targeting, if the card didn't pop on its own
- **Right-click**: open the board and options, where you can see the whole week's board and your kills, click your name to link your character, preview the card, show your last card, and toggle options
- **Drag**: move the button around the minimap

Slash commands are still there if you want them: `/bounty` opens the board, `/bounty claim` claims, and `/bounty help` lists the rest.

### How kills are detected

The game no longer lets addons read the combat log, so the addon can't see who landed the killing blow. Instead it watches enemy players you're fighting (your target, focus, mouseover and nameplates). A kill counts when a matching enemy dies while you're in combat with them:

- If they were your target or focus, it counts.
- If you only saw them on a nameplate, it counts when you also get an honorable kill.

If a kill doesn't register, target the corpse and left-click the minimap button.

### For officers

Each week the board lives in `Bounties.lua`. To start a new week, update the week label and the list of hunters and targets, then share the new version. Everyone's kill counts reset when they next log in.
