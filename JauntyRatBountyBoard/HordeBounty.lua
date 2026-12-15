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
        Print(("Hunting as %s: %d bounties (%d claimed). Right-click the minimap button for the board."):format(memberName, #myBounties, done))
    else
        Print("This character isn't linked to the bounty board yet. Right-click the minimap button and click your name.")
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
-- Actions (shared by the minimap button, board window and slash commands)
-- ---------------------------------------------------------------------------

local RefreshBoard -- defined with the board window

local function Warn(msg)
    Print(msg)
    if UIErrorsFrame then UIErrorsFrame:AddMessage(msg, 1, 0.82, 0) end
end

local function ManualClaim()
    if #myBounties == 0 then
        Warn("Link your character first: right-click the minimap button and click your name.")
        return
    end
    if not (IsEnemyPlayer("target") and IsDead("target")) then
        Warn("Target a dead enemy player to claim a bounty.")
        return
    end
    local snap, secret = Snapshot("target")
    if not snap then
        Warn(secret and "Can't read your target in combat. Try again after combat." or "Couldn't read your target.")
        return
    end
    local index = MatchBounty(snap)
    if not index then
        Warn(("%s %s isn't on your board."):format(snap.race, snap.class))
        return
    end
    recentVictims[snap.name .. "-" .. (snap.realm or "")] = GetTime()
    Claim(snap, index)
    if RefreshBoard then RefreshBoard() end
end

local function PreviewCard()
    local b = myBounties[1] or { race = "Night Elf", class = "Druid" }
    local claim = {
        index = 1, name = "Testvictim", race = Title(b.race or "Human"),
        class = Title(b.class or "Warrior"), classFile = (b.class or "WARRIOR"):upper():gsub("%s", ""),
        level = 60, guild = "Some Alliance Guild", hunter = HunterLabel(),
        zone = GetRealZoneText and GetRealZoneText() or GetZoneText(), subzone = GetSubZoneText(),
        when = date("%Y-%m-%d %H:%M"),
    }
    ShowCard(claim, true)
end

local function ShowLastCard()
    if db.last then ShowCard(db.last) else Print("No bounty claimed yet this week.") end
end

local function LinkTo(name)
    local key = FindEntry(name)
    if not key then
        Print("No board entry named '" .. tostring(name) .. "'.")
        return
    end
    db.member = key
    ResolveMember()
    Print("Linked " .. myName .. " to " .. key .. ".")
    if RefreshBoard then RefreshBoard() end
end

local function Unlink()
    db.member = nil
    ResolveMember()
    Print(memberName and ("Unlinked. Matched by character name to " .. memberName .. ".") or "Unlinked.")
    if RefreshBoard then RefreshBoard() end
end

local function SetLoose(on)
    db.loose = on and true or false
    Print("Loose mode " .. (db.loose and "|cff20ff20ON|r: any matching enemy you see die while you're in combat counts."
        or "|cffff2020OFF|r: only your target/focus, or a kill confirmed by an honor kill."))
end

StaticPopupDialogs["JAUNTYRAT_BOUNTY_RESET"] = {
    text = "Reset your bounty progress for this week?",
    button1 = YES or "Yes",
    button2 = NO or "No",
    OnAccept = function()
        db.kills, db.history, db.last = {}, {}, nil
        Print("Your board progress has been reset.")
        if RefreshBoard then RefreshBoard() end
    end,
    timeout = 0, whileDead = true, hideOnEscape = true,
}

-- Class token for a class written loosely in Bounties.lua ("Druid" -> "DRUID").
local function ClassFileFor(class)
    local n = Norm(class)
    if not n then return nil end
    for token, name in pairs(LOCALIZED_CLASS_NAMES_MALE or {}) do
        if Norm(token) == n or Norm(name) == n then return token end
    end
end

-- ---------------------------------------------------------------------------
-- Board / options window
-- ---------------------------------------------------------------------------

local Board
local ROW_H = 18

local function SortedHunters()
    local names = {}
    for key in pairs(HordeBounty_List or {}) do names[#names + 1] = key end
    table.sort(names, function(a, b) return a:lower() < b:lower() end)
    return names
end

local function BuildBoard()
    local f = CreateFrame("Frame", "JauntyRatBountyBoardFrame", UIParent, "BackdropTemplate")
    f:SetWidth(470)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetPoint("CENTER")
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    f:Hide()
    tinsert(UISpecialFrames, "JauntyRatBountyBoardFrame") -- Escape closes it

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -6, -6)

    local logo = f:CreateTexture(nil, "ARTWORK")
    logo:SetTexture("Interface\\AddOns\\JauntyRatBountyBoard\\logo")
    logo:SetSize(44, 44)
    logo:SetPoint("TOPLEFT", 20, -18)

    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    f.title:SetPoint("TOPLEFT", logo, "TOPRIGHT", 10, -2)
    f.title:SetText("Jaunty Rat Bounty Board")

    f.week = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.week:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -4)

    f.status = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.status:SetPoint("TOPLEFT", 24, -74)
    f.status:SetPoint("TOPRIGHT", -24, -74)
    f.status:SetJustifyH("LEFT")

    local function Header(text, x, w, justify)
        local s = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        s:SetPoint("TOPLEFT", x, -96)
        s:SetWidth(w)
        s:SetJustifyH(justify or "LEFT")
        s:SetText(text)
    end
    Header("Hunter", 28, 190)
    Header("Bounty", 222, 150)
    Header("Your kills", 372, 70, "CENTER")

    -- One row per bounty; a hunter with several bounties gets several rows.
    f.rows = {}
    local y = -112
    for _, hunter in ipairs(SortedHunters()) do
        for i, b in ipairs(HordeBounty_List[hunter]) do
            local row = CreateFrame("Button", nil, f)
            row:SetPoint("TOPLEFT", 20, y)
            row:SetPoint("TOPRIGHT", -20, y)
            row:SetHeight(ROW_H)
            row.hunter, row.index, row.bounty = hunter, i, b

            row.bg = row:CreateTexture(nil, "BACKGROUND")
            row.bg:SetAllPoints()
            row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")

            row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            row.name:SetPoint("LEFT", 8, 0)
            row.name:SetWidth(190)
            row.name:SetJustifyH("LEFT")
            row.name:SetText(i == 1 and hunter or "")

            row.target = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            row.target:SetPoint("LEFT", 202, 0)
            row.target:SetWidth(150)
            row.target:SetJustifyH("LEFT")
            local _, _, _, colorStr = ClassColor(ClassFileFor(b.class))
            row.target:SetText("|c" .. colorStr .. BountyLabel(b) .. "|r")

            row.kills = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            row.kills:SetPoint("LEFT", 352, 0)
            row.kills:SetWidth(70)
            row.kills:SetJustifyH("CENTER")

            row:SetScript("OnClick", function(self)
                if self.hunter ~= memberName then LinkTo(self.hunter) end
            end)
            row:SetScript("OnEnter", function(self)
                if self.hunter == memberName then return end
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:AddLine("Click to link " .. myName .. " to " .. self.hunter)
                GameTooltip:Show()
            end)
            row:SetScript("OnLeave", function() GameTooltip:Hide() end)

            f.rows[#f.rows + 1] = row
            y = y - ROW_H
        end
    end

    -- Options
    y = y - 14
    local function Check(label, yOff, onClick)
        local cb = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
        cb:SetSize(24, 24)
        cb:SetPoint("TOPLEFT", 22, yOff)
        local text = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        text:SetPoint("LEFT", cb, "RIGHT", 4, 0)
        text:SetText(label)
        cb:SetScript("OnClick", function(self) onClick(self:GetChecked() and true or false) end)
        return cb
    end
    f.loose = Check("Count matching enemies I didn't have targeted", y, SetLoose)
    y = y - 24
    f.minimap = Check("Show minimap button", y, function(on)
        db.hideMinimap = not on
        if JauntyRatBountyMinimapButton then JauntyRatBountyMinimapButton:SetShown(on) end
        if not on then Print("Minimap button hidden. Type /bounty to open the board.") end
    end)
    y = y - 34

    local function Btn(label, w, onClick)
        local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        b:SetSize(w, 22)
        b:SetText(label)
        b:SetScript("OnClick", onClick)
        return b
    end
    f.bPreview = Btn("Preview card", 100, PreviewCard)
    f.bPreview:SetPoint("TOPLEFT", 22, y)
    f.bLast = Btn("Last card", 84, ShowLastCard)
    f.bLast:SetPoint("LEFT", f.bPreview, "RIGHT", 6, 0)
    f.bUnlink = Btn("Unlink", 70, Unlink)
    f.bUnlink:SetPoint("LEFT", f.bLast, "RIGHT", 6, 0)
    f.bReset = Btn("Reset progress", 116, function() StaticPopup_Show("JAUNTYRAT_BOUNTY_RESET") end)
    f.bReset:SetPoint("LEFT", f.bUnlink, "RIGHT", 6, 0)

    f:SetHeight(-y + 22 + 22)
    f:SetScript("OnShow", function() RefreshBoard() end)
    Board = f
end

RefreshBoard = function()
    if not Board or not Board:IsShown() then return end
    local f = Board
    f.week:SetText(HordeBounty_Week and ("Week of " .. HordeBounty_Week) or "")

    if memberName then
        local _, done = BoardText()
        f.status:SetText(("Hunting as |cffffd100%s|r: %d/%d claimed"):format(memberName, done, #myBounties))
    else
        f.status:SetText("|cffff8040" .. myName .. " isn't linked yet. Click your name below.|r")
    end

    for n, row in ipairs(f.rows) do
        local mine = row.hunter == memberName
        if mine then
            row.bg:SetColorTexture(0.77, 0.12, 0.23, 0.35)
            local k = db.kills[row.index] or 0
            row.kills:SetText((k > 0 and CHECK or CROSS) .. " " .. k)
        else
            row.bg:SetColorTexture(1, 1, 1, (n % 2 == 0) and 0.04 or 0)
            row.kills:SetText("|cff666666-|r")
        end
    end

    f.loose:SetChecked(db.loose and true or false)
    f.minimap:SetChecked(not db.hideMinimap)
    f.bUnlink:SetEnabled(db.member ~= nil)
    f.bLast:SetEnabled(db.last ~= nil)
end

local function ToggleBoard()
    if not Board then BuildBoard() end
    if Board:IsShown() then Board:Hide() else Board:Show() end
end

-- ---------------------------------------------------------------------------
-- Minimap button: left-click claims, right-click opens the board, drag moves.
-- ---------------------------------------------------------------------------

local function CreateMinimapButton()
    if JauntyRatBountyMinimapButton or not Minimap then return end
    local b = CreateFrame("Button", "JauntyRatBountyMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetSize(20, 20)
    bg:SetPoint("TOPLEFT", 7, -5)

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetTexture("Interface\\AddOns\\JauntyRatBountyBoard\\logo")
    icon:SetSize(20, 20)
    icon:SetPoint("TOPLEFT", 7, -5)
    if icon.SetMask then pcall(icon.SetMask, icon, "Interface\\CharacterFrame\\TempPortraitAlphaMask") end

    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")

    local function UpdatePosition()
        local a = math.rad(db.minimapAngle or 215)
        local r = (Minimap:GetWidth() / 2) + 10
        b:ClearAllPoints()
        b:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
    end

    local dragEnded = 0
    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local s = Minimap:GetEffectiveScale()
            db.minimapAngle = math.deg(math.atan2(cy / s - my, cx / s - mx))
            UpdatePosition()
        end)
    end)
    b:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
        dragEnded = GetTime()
    end)

    b:SetScript("OnClick", function(_, button)
        if GetTime() - dragEnded < 0.2 then return end
        if button == "RightButton" then ToggleBoard() else ManualClaim() end
    end)

    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("Jaunty Rat Bounty Board")
        if HordeBounty_Week then GameTooltip:AddLine(HordeBounty_Week, 1, 1, 1) end
        if memberName then
            local _, done = BoardText()
            GameTooltip:AddLine(("Hunting as %s: %d/%d claimed"):format(memberName, done, #myBounties), 0.8, 0.8, 0.8)
            for _, bounty in ipairs(myBounties) do
                GameTooltip:AddLine("   " .. BountyLabel(bounty), 0.8, 0.8, 0.8)
            end
        else
            GameTooltip:AddLine("Not linked yet. Right-click to pick your name.", 1, 0.5, 0.25)
        end
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("|cffffffffLeft-click|r  claim your dead target")
        GameTooltip:AddLine("|cffffffffRight-click|r  board & options")
        GameTooltip:AddLine("|cffffffffDrag|r  move this button")
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)

    UpdatePosition()
    b:SetShown(not db.hideMinimap)
end

-- Retail-style addon compartment (the menu under the minimap), if this client has one.
function JauntyRatBounty_OnCompartmentClick(_, button)
    if button == "RightButton" then ToggleBoard() else ManualClaim() end
end

local baseLogin = handlers.PLAYER_LOGIN
handlers.PLAYER_LOGIN = function(...)
    baseLogin(...)
    CreateMinimapButton()
end

-- Refresh the open board after a claim.
local baseClaim = Claim
Claim = function(...)
    baseClaim(...)
    RefreshBoard()
end

-- ---------------------------------------------------------------------------
-- Slash commands (everything is also on the minimap button)
-- ---------------------------------------------------------------------------

SLASH_HORDEBOUNTY1 = "/bounty"
SLASH_HORDEBOUNTY2 = "/hb"
SlashCmdList.HORDEBOUNTY = function(raw)
    raw = (raw or ""):match("^%s*(.-)%s*$")
    local msg = raw:lower()

    if msg == "" or msg == "board" or msg == "options" then
        ToggleBoard()
    elseif msg:match("^me%s") then
        LinkTo(raw:match("^%S+%s+(.+)$"))
    elseif msg == "test" then
        PreviewCard()
    elseif msg == "last" then
        ShowLastCard()
    elseif msg == "claim" then
        ManualClaim()
    elseif msg == "loose" then
        SetLoose(not db.loose)
        RefreshBoard()
    elseif msg == "minimap" then
        db.hideMinimap = not db.hideMinimap
        if JauntyRatBountyMinimapButton then JauntyRatBountyMinimapButton:SetShown(not db.hideMinimap) end
        RefreshBoard()
    elseif msg == "reset" then
        StaticPopup_Show("JAUNTYRAT_BOUNTY_RESET")
    else
        Print("/bounty  - open the board & options")
        Print("/bounty claim  - claim a dead enemy player you're targeting")
        Print("/bounty me <board name>  - link this character to a board entry")
        Print("/bounty test | last | loose | minimap | reset")
    end
end
