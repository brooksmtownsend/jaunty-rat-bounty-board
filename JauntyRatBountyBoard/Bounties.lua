-- ============================================================================
-- JAUNTY RAT BOUNTY BOARD
-- An officer edits this file each week and hands the same copy to every member.
--
-- HordeBounty_Week: label for this board. Changing it resets everyone's
--   kill counts the next time they log in.
--
-- HordeBounty_List: character name -> that hunter's race/class targets.
--   Use the full character name ("Joking Djinn"). Characters are matched
--   automatically; spacing/capitalisation don't matter. "A / B" means either
--   character counts for that entry.
--   If someone plays an alt that isn't listed, they can link it in game with:
--   /bounty me <name on the board>
--
-- Race/class spelling is loose: "Night Elf", "NightElf", "nightelf" all match.
-- Leave class out (or "Any") to match any class of that race, and vice versa.
-- ============================================================================

HordeBounty_Week = "Dec 13th - Dec 20th"

HordeBounty_List = {
    ["Joking Djinn"]            = { { race = "Human",     class = "Warrior" } },
    ["Mingomongo Tazdongo"]     = { { race = "Night Elf", class = "Druid" } },
    ["Mommies Man"]             = { { race = "Human",     class = "Mage" } },
    ["Rumple Killskin"]         = { { race = "Gnome",     class = "Rogue" } },
    ["Celebrean Stormblessed"]  = { { race = "Dwarf",     class = "Shaman" } },
    ["Dirk Dinkler"]            = { { race = "Dwarf",     class = "Hunter" } },
    ["Eightlayer Dip"]          = { { race = "Night Elf", class = "Druid" } },
    ["Minkus Micmac"]           = { { race = "Human",     class = "Hunter" } },
    ["Tanknspank Mckraka"]      = { { race = "Human",     class = "Warlock" } },
    ["Totimothy Bruhks"]        = { { race = "Dwarf",     class = "Paladin" } },
    ["Dos Beef / Nightbreeze"]  = { { race = "Gnome",     class = "Warlock" } },
}

-- Optional: link alts to a board entry so they count too.
-- ["Alt Name"] = "Joking Djinn",
HordeBounty_Characters = {
}

-- Optional: guild name shown on the popup card.
HordeBounty_GuildTag = nil   -- e.g. "<Blood and Thunder>"
