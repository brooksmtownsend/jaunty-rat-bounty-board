-- Jaunty Rat Bounty Board
-- Pops a screenshot-ready card when you kill an enemy player who matches one of
-- your assigned race/class bounties (see Bounties.lua).
--
-- WoW: Forever runs Midnight's addon restrictions: addons cannot read the
-- combat log (COMBAT_LOG_EVENT_UNFILTERED), and some unit info can come back as
-- a "secret value" while in combat. So kills are detected by watching enemy
-- player units we can see (target, focus, mouseover, nameplates) go from alive
-- to dead, and anything unreadable in combat is re-checked once combat ends.

local ADDON = ...
local HB = CreateFrame("Frame")

local CREDIT_WINDOW   = 4    -- seconds between a death and an honor-kill update to count as yours
local ALIVE_WINDOW    = 60   -- the victim must have been seen alive this recently
local COMBAT_WINDOW   = 10   -- you must have been in combat this recently
local DEDUPE_WINDOW   = 60   -- ignore the same victim dying again within this
local DEFER_TIMEOUT   = 20   -- how long to keep retrying unreadable (secret) units

local db
local myName
local memberName         -- board name this character is linked to
local myBounties = {}
local aliveAt = {}       -- unit token -> GetTime() when last seen alive as an enemy player
local recentVictims = {} -- name key -> GetTime()
local pending            -- a bounty-matching death waiting for honor-kill confirmation
local deferred = {}      -- deaths whose info was secret: { unit=, direct=, t= }
local lastHK = 0
local lastCombat = 0

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cffc41f3bJaunty Rat Bounty:|r " .. msg)
end

local function IsSecret(v)
    return issecretvalue ~= nil and v ~= nil and issecretvalue(v)
end

-- Runs f in pcall; secret values used in comparisons raise errors, which we
-- treat as "can't tell right now".
local function Try(f, ...)
    local ok, a, b = pcall(f, ...)
    if ok then return a, b end
end

local ALIASES = { scourge = "undead", undead = "undead" }

local function Norm(s)
    if s == nil or IsSecret(s) then return nil end
    s = tostring(s):lower():gsub("[%s_%-']", "")
    return ALIASES[s] or s
end

local function ClassColor(classFile)
    local c = classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
    if c then return c.r, c.g, c.b, c.colorStr end
    return 1, 1, 1, "ffffffff"
end

local function Title(s)
    if not s or s == "" then return "Any" end
    return (s:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b:lower() end))
end

local function BountyLabel(b)
    local race = b.race and b.race ~= "" and Title(b.race) or nil
    local class = b.class and b.class ~= "" and Title(b.class) or nil
    if race and race:lower() == "any" then race = nil end
    if class and class:lower() == "any" then class = nil end
    if race and class then return race .. " " .. class end
    if race then return race .. " (any class)" end
    if class then return class .. " (any race)" end
    return "Anyone"
end

local function MatchBounty(snap)
    local race1, race2 = Norm(snap.race), Norm(snap.raceFile)
    local class1, class2 = Norm(snap.class), Norm(snap.classFile)
    for i, b in ipairs(myBounties) do
        local br, bc = Norm(b.race), Norm(b.class)
        local raceOK = (not br) or br == "" or br == "any" or br == race1 or br == race2
        local classOK = (not bc) or bc == "" or bc == "any" or bc == class1 or bc == class2
        if raceOK and classOK then return i end
    end
end

-- Finds the board entry for a name. "A / B" entries match either part.
local function FindEntry(name)
    local n = Norm(name)
    if not n or not HordeBounty_List then return nil end
    for key in pairs(HordeBounty_List) do
        if Norm(key) == n then return key end
        for part in key:gmatch("[^/]+") do
            if Norm(part) == n then return key end
        end
    end
    -- Fallback in case the game reports only the first name ("Joking" for
    -- "Joking Djinn"): accept it if exactly one entry starts with that name.
    local found
    for key in pairs(HordeBounty_List) do
        for part in key:gmatch("[^/]+") do
            if Norm(part:match("^%s*(%S+)")) == n then
                if found and found ~= key then return nil end
                found = key
            end
        end
    end
    return found
end

local function ResolveMember()
    memberName = (db.member and FindEntry(db.member))
        or (HordeBounty_Characters and HordeBounty_Characters[myName] and FindEntry(HordeBounty_Characters[myName]))
        or FindEntry(myName)
    myBounties = (memberName and HordeBounty_List[memberName]) or {}
end

local function HunterLabel()
    if not memberName then return myName end
    if memberName:find("/", 1, true) then
        -- Shared entry ("Dos Beef / Nightbreeze"): show the character that got the kill.
        for part in memberName:gmatch("[^/]+") do
            local p = part:match("^%s*(.-)%s*$")
            if Norm(p) == Norm(myName) then return p end
        end
        return myName
    end
    local m, me = Norm(memberName), Norm(myName)
    if m == me or m:sub(1, #me) == me then return memberName end
    return memberName .. " |cffaaaaaa(" .. myName .. ")|r"
end

local function InCombatRecently()
    return UnitAffectingCombat("player") or (GetTime() - lastCombat) < COMBAT_WINDOW
end

local function IsWatchedToken(unit)
    return unit == "target" or unit == "focus" or unit == "mouseover"
        or (type(unit) == "string" and unit:match("^nameplate%d+$") ~= nil)
end

-- Returns true if unit is an attackable enemy *player*. Errors (secrets) -> nil.
local function IsEnemyPlayer(unit)
    return Try(function()
        if not UnitExists(unit) then return false end
        if not UnitIsPlayer(unit) then return false end
        return UnitCanAttack("player", unit) and true or false
    end)
end

local function IsDead(unit)
    return Try(function() return UnitIsDeadOrGhost(unit) and true or false end)
end

-- Reads victim info. Returns snap, or nil + true if values are secret right now.
local function Snapshot(unit)
    local name, realm = UnitName(unit)
    local race, raceFile = UnitRace(unit)
    local class, classFile = UnitClass(unit)
    if IsSecret(name) or IsSecret(race) or IsSecret(raceFile) or IsSecret(class) or IsSecret(classFile) then
        return nil, true
    end
    if not name or not race or not class then return nil, false end
    local level = UnitLevel(unit)
    if IsSecret(level) then level = nil end
    local guild = GetGuildInfo(unit)
    if IsSecret(guild) then guild = nil end
    if IsSecret(realm) or realm == "" then realm = nil end
    return {
        name = name, realm = realm, race = race, raceFile = raceFile,
        class = class, classFile = classFile, level = level, guild = guild,
    }
end

local function IsDirect(unit)
    if unit == "target" or unit == "focus" then return true end
    return Try(function()
        return (UnitIsUnit(unit, "target") or UnitIsUnit(unit, "focus")) and true or false
    end) or false
end

-- ---------------------------------------------------------------------------
-- Popup card
-- ---------------------------------------------------------------------------

local Card

local function BuildCard()
    local f = CreateFrame("Frame", "HordeBountyCard", UIParent, "BackdropTemplate")
    f:SetSize(380, 260)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local p, _, rp, x, y = self:GetPoint()
        db.point = { p, rp, x, y }
    end)
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    f:Hide()

    local function FS(font, y, justify)
        local s = f:CreateFontString(nil, "OVERLAY", font)
        s:SetPoint("TOPLEFT", 24, y)
        s:SetPoint("TOPRIGHT", -24, y)
        s:SetJustifyH(justify or "CENTER")
        return s
    end

    f.header   = FS("GameFontNormalHuge", -22)
    f.guildTag = FS("GameFontDisableSmall", -50)
    f.victim   = FS("GameFontNormalHuge", -70)
    f.detail   = FS("GameFontHighlight", -98)
    f.vguild   = FS("GameFontDisable", -116)

    f.divider = f:CreateTexture(nil, "ARTWORK")
    f.divider:SetColorTexture(0.77, 0.12, 0.23, 0.8)
    f.divider:SetHeight(1)
    f.divider:SetPoint("TOPLEFT", 30, -138)
    f.divider:SetPoint("TOPRIGHT", -30, -138)

    f.info = FS("GameFontHighlightSmall", -148, "LEFT")
    f.info:SetSpacing(3)

    f.board = FS("GameFontHighlightSmall", -220, "LEFT")
    f.board:SetSpacing(2)

    f.close = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    f.close:SetSize(90, 22)
    f.close:SetPoint("BOTTOMRIGHT", -20, 16)
    f.close:SetText(CLOSE or "Close")
    f.close:SetScript("OnClick", function() f:Hide() end)

    f.shot = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    f.shot:SetSize(110, 22)
    f.shot:SetPoint("RIGHT", f.close, "LEFT", -6, 0)
    f.shot:SetText("Screenshot")
    f.shot:SetScript("OnClick", function()
        f.close:Hide(); f.shot:Hide()
        C_Timer.After(0.1, function()
            local ok = pcall(Screenshot)
            if not ok then
                f.close:Show(); f.shot:Show()
                Print("Couldn't take the screenshot. Press your Screenshot key (Print Screen by default) instead.")
            end
        end)
        -- Fallback in case SCREENSHOT_* events never arrive.
        C_Timer.After(3, function() f.close:Show(); f.shot:Show() end)
    end)

    f:SetScript("OnShow", function(self)
        self:ClearAllPoints()
        if db.point then
            self:SetPoint(db.point[1], UIParent, db.point[2], db.point[3], db.point[4])
        else
            self:SetPoint("TOP", UIParent, "TOP", 0, -140)
        end
    end)

    Card = f
end

local CHECK = "|TInterface\\RaidFrame\\ReadyCheck-Ready:14|t"
local CROSS = "|TInterface\\RaidFrame\\ReadyCheck-NotReady:14|t"

local function BoardText()
    local lines, done = {}, 0
    for i, b in ipairs(myBounties) do
        local n = db.kills[i] or 0
        if n > 0 then done = done + 1 end
        local mark = n > 0 and CHECK or CROSS
        local extra = n > 1 and ("  |cffaaaaaax" .. n .. "|r") or ""
        lines[#lines + 1] = mark .. "  " .. BountyLabel(b) .. extra
    end
    return table.concat(lines, "\n"), done
end

local function ShowCard(claim, isTest)
    if not Card then BuildCard() end
    local f = Card
    local b = myBounties[claim.index]
    local r, g, bl, colorStr = ClassColor(claim.classFile)

    f.header:SetText(isTest and "|cffffd100BOUNTY CLAIMED (TEST)|r" or "|cffff2020BOUNTY CLAIMED|r")
    local tag = HordeBounty_GuildTag or ""
    if HordeBounty_Week then
        tag = tag .. (tag ~= "" and "  -  " or "") .. "Jaunty Rat Bounty Board  -  " .. HordeBounty_Week
    end
    f.guildTag:SetText(tag)
    f.victim:SetText(claim.name .. (claim.realm and ("-" .. claim.realm) or ""))
    f.victim:SetTextColor(r, g, bl)

    local lvl = claim.level and claim.level > 0 and ("Level " .. claim.level .. " ") or ""
    f.detail:SetText(lvl .. claim.race .. " |c" .. colorStr .. claim.class .. "|r")
    f.vguild:SetText(claim.guild and ("<" .. claim.guild .. ">") or "")

    local where = claim.zone or "?"
    if claim.subzone and claim.subzone ~= "" and claim.subzone ~= claim.zone then
        where = where .. " - " .. claim.subzone
    end
    local count = db.kills[claim.index] or 1
    f.info:SetText(
        "|cffffd100Hunter:|r " .. claim.hunter .. "\n" ..
        "|cffffd100Bounty:|r " .. (b and BountyLabel(b) or "?") ..
            (count > 1 and ("  |cffaaaaaa(kill #" .. count .. ")|r") or "  |cff20ff20(first kill!)|r") .. "\n" ..
        "|cffffd100Where:|r " .. where .. "\n" ..
        "|cffffd100When:|r " .. claim.when
    )

    local boardText, done = BoardText()
    f.board:SetText("|cffffd100Board " .. done .. "/" .. #myBounties .. ":|r\n" .. boardText)

    local boardLines = #myBounties + 1
    f:SetHeight(220 + boardLines * 16 + 50)

    f:Show()
    PlaySound(SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959, "Master")
end

-- ---------------------------------------------------------------------------
-- Kill handling
-- ---------------------------------------------------------------------------

local function Claim(snap, index)
    db.kills[index] = (db.kills[index] or 0) + 1
    local _, myRace = UnitRace("player")
    local claim = {
        index = index,
        name = snap.name, realm = snap.realm,
        race = snap.race, raceFile = snap.raceFile,
        class = snap.class, classFile = snap.classFile,
        level = snap.level, guild = snap.guild,
        hunter = HunterLabel(),
        zone = GetRealZoneText and GetRealZoneText() or GetZoneText(),
        subzone = GetSubZoneText(),
        when = date("%Y-%m-%d %H:%M"),
        stamp = time(),
        week = HordeBounty_Week,
    }
    table.insert(db.history, claim)
    db.last = claim
    Print(("Bounty claimed: %s (%s %s) in %s."):format(snap.name, snap.race, snap.class, claim.zone or "?"))
    ShowCard(claim)
end

local function Evaluate(snap, direct)
    local key = snap.name .. "-" .. (snap.realm or "")
    local now = GetTime()
    if recentVictims[key] and now - recentVictims[key] < DEDUPE_WINDOW then return end

    local index = MatchBounty(snap)
    if not index then return end

    if direct or db.loose or (now - lastHK) < CREDIT_WINDOW then
        recentVictims[key] = now
        Claim(snap, index)
    else
        -- Seen on a nameplate/mouseover, not your target: wait briefly for an
        -- honor-kill update to confirm you (or your group) got the kill.
        pending = { snap = snap, index = index, t = now, key = key }
    end
end

local function OnEnemyDeath(unit)
    if not InCombatRecently() then return end
    local direct = IsDirect(unit)
    local snap, secret = Snapshot(unit)
    if snap then
        Evaluate(snap, direct)
    elseif secret then
        deferred[#deferred + 1] = { unit = unit, direct = direct, t = GetTime() }
    end
end

local function Inspect(unit)
    if not IsWatchedToken(unit) then return end
    local enemy = IsEnemyPlayer(unit)
    if not enemy then
        if enemy == false then aliveAt[unit] = nil end
        return
    end
    local dead = IsDead(unit)
    if dead == nil then return end
    if dead then
        local seen = aliveAt[unit]
        if seen and (GetTime() - seen) < ALIVE_WINDOW then
            aliveAt[unit] = nil
            OnEnemyDeath(unit)
        end
    else
        aliveAt[unit] = GetTime()
    end
end

local function RetryDeferred()
    if #deferred == 0 then return end
    local now, keep = GetTime(), {}
    for _, d in ipairs(deferred) do
        if now - d.t < DEFER_TIMEOUT then
            local snap, secret
            if IsEnemyPlayer(d.unit) and IsDead(d.unit) then
                snap, secret = Snapshot(d.unit)
            end
            if snap then
                Evaluate(snap, d.direct)
            elseif secret then
                keep[#keep + 1] = d
            end
        end
    end
    deferred = keep
end

-- ---------------------------------------------------------------------------
-- Events
-- ---------------------------------------------------------------------------

local handlers = {}

function handlers.PLAYER_LOGIN()
    HordeBountyDB = HordeBountyDB or {}
    db = HordeBountyDB
    db.kills = db.kills or {}
    db.history = db.history or {}

    myName = UnitName("player")

    -- New week's board: start counts fresh (history is kept).
    if db.week ~= HordeBounty_Week then
        if db.week ~= nil then Print("New bounty board: " .. tostring(HordeBounty_Week) .. ". Kill counts reset.") end
        db.week = HordeBounty_Week
        db.kills, db.last = {}, nil
    end

    ResolveMember()

    if #myBounties > 0 then
        local _, done = BoardText()
        Print(("Hunting as %s: %d bounties (%d claimed). /bounty for the board."):format(memberName, #myBounties, done))
    else
        Print("This character isn't linked to the bounty board. Type |cffffd100/bounty me <your board name>|r.")
    end

    C_Timer.NewTicker(1, RetryDeferred)
end

function handlers.UNIT_HEALTH(unit) Inspect(unit) end
handlers.UNIT_FLAGS = handlers.UNIT_HEALTH
handlers.NAME_PLATE_UNIT_ADDED = function(unit) aliveAt[unit] = nil; Inspect(unit) end
handlers.NAME_PLATE_UNIT_REMOVED = function(unit) Inspect(unit); aliveAt[unit] = nil end
handlers.PLAYER_TARGET_CHANGED = function() aliveAt.target = nil; Inspect("target") end
handlers.PLAYER_FOCUS_CHANGED = function() aliveAt.focus = nil; Inspect("focus") end
handlers.UPDATE_MOUSEOVER_UNIT = function() aliveAt.mouseover = nil; Inspect("mouseover") end

function handlers.PLAYER_REGEN_DISABLED() lastCombat = GetTime() end
function handlers.PLAYER_REGEN_ENABLED()
    lastCombat = GetTime()
    RetryDeferred()
end

function handlers.PLAYER_PVP_KILLS_CHANGED()
    lastHK = GetTime()
    if pending and (lastHK - pending.t) < CREDIT_WINDOW then
        recentVictims[pending.key] = lastHK
        Claim(pending.snap, pending.index)
    end
    pending = nil
end

local function ShowButtons() if Card then Card.close:Show(); Card.shot:Show() end end
handlers.SCREENSHOT_SUCCEEDED = function()
    ShowButtons()
    Print("Screenshot saved to your Screenshots folder. Drop it in Discord!")
end
handlers.SCREENSHOT_FAILED = ShowButtons

HB:SetScript("OnEvent", function(_, event, ...)
    local h = handlers[event]
    if h then h(...) end
end)

for event in pairs(handlers) do
    -- Some events may not exist on this client; don't let one break the rest.
    if not pcall(HB.RegisterEvent, HB, event) then
        -- silently skip
    end
end

-- ---------------------------------------------------------------------------
-- Slash commands
-- ---------------------------------------------------------------------------

local function PrintBoard()
    if #myBounties == 0 then
        Print("Not linked to a board entry. Type |cffffd100/bounty me <your board name>|r. Board names:")
        local names = {}
        for key in pairs(HordeBounty_List or {}) do names[#names + 1] = key end
        table.sort(names)
        DEFAULT_CHAT_FRAME:AddMessage("   " .. table.concat(names, ", "))
        return
    end
    local text, done = BoardText()
    Print(("%s board for %s: %d/%d claimed"):format(HordeBounty_Week or "Bounty", memberName, done, #myBounties))
    for line in text:gmatch("[^\n]+") do DEFAULT_CHAT_FRAME:AddMessage("   " .. line) end
end

SLASH_HORDEBOUNTY1 = "/bounty"
SLASH_HORDEBOUNTY2 = "/hb"
SlashCmdList.HORDEBOUNTY = function(raw)
    raw = (raw or ""):match("^%s*(.-)%s*$")
    local msg = raw:lower()

    if msg == "" or msg == "board" or msg == "list" then
        PrintBoard()

    elseif msg:match("^me%s") or msg == "me" then
        local name = raw:match("^%S+%s+(.+)$")
        if not name then
            Print("Usage: /bounty me <your board name>")
            PrintBoard()
            return
        end
        local key = FindEntry(name)
        if not key then
            Print("No board entry named '" .. name .. "'.")
            return
        end
        db.member = key
        ResolveMember()
        Print("Linked " .. myName .. " to " .. key .. ".")
        PrintBoard()

    elseif msg == "test" then
        local b = myBounties[1] or { race = "Night Elf", class = "Druid" }
        local claim = {
            index = 1, name = "Testvictim", race = Title(b.race or "Human"),
            class = Title(b.class or "Warrior"), classFile = (b.class or "WARRIOR"):upper():gsub("%s", ""),
            level = 60, guild = "Some Alliance Guild", hunter = HunterLabel(),
            zone = GetRealZoneText and GetRealZoneText() or GetZoneText(), subzone = GetSubZoneText(),
            when = date("%Y-%m-%d %H:%M"),
        }
        ShowCard(claim, true)

    elseif msg == "last" then
        if db.last then ShowCard(db.last) else Print("No bounty claimed yet.") end

    elseif msg == "claim" then
        -- Manual fallback: target the dead enemy player and type /bounty claim.
        if not (IsEnemyPlayer("target") and IsDead("target")) then
            Print("Target a dead enemy player first.")
            return
        end
        local snap, secret = Snapshot("target")
        if not snap then
            Print(secret and "Can't read your target in combat. Try again after combat." or "Couldn't read your target.")
            return
        end
        local index = MatchBounty(snap)
        if not index then
            Print(("%s %s isn't on your board."):format(snap.race, snap.class))
            return
        end
        recentVictims[snap.name .. "-" .. (snap.realm or "")] = GetTime()
        Claim(snap, index)

    elseif msg == "loose" then
        db.loose = not db.loose
        Print("Loose mode " .. (db.loose and "|cff20ff20ON|r: any matching enemy you see die while you're in combat counts."
            or "|cffff2020OFF|r: only your target/focus, or a kill confirmed by an honor-kill update."))

    elseif msg == "reset" then
        db.kills, db.history, db.last = {}, {}, nil
        Print("Your board progress has been reset.")

    else
        Print("/bounty  - show your board")
        Print("/bounty me <board name>  - link this character to your board entry")
        Print("/bounty test  - preview the popup card")
        Print("/bounty last  - show your last claim card again")
        Print("/bounty claim  - claim a dead enemy player you're targeting")
        Print("/bounty loose  - toggle counting enemies you didn't target")
        Print("/bounty reset  - clear your progress")
    end
end
