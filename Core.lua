-- Deathroller: two-player deathroll add-on for World of Warcraft: Forever
--
-- Core: game rules, addon-message protocol, saved stats, events and slash commands.
-- The windows live in GameUI.lua and StatsUI.lua; they read state from ns.state
-- and are told to refresh through ns.UI (see the bottom of this section).
--
-- How it works
--   * Players coordinate over hidden addon messages (challenge / accept / forfeit).
--   * The rolls themselves are real /rolls. Each client reads the server's
--     "X rolls N (1-M)" system message, so neither side can fake a result.
--   * If a roll is only seen through the opponent's addon message (you were out of
--     range of each other and not grouped), it is still applied but marked "unverified".

local ADDON_NAME, ns = ...

ns.PREFIX         = "GUPSDEATHROLL"   -- addon message prefix (max 16 chars), unique to this add-on
ns.PROTO          = 3             -- bump when the message format changes
ns.VERSION        = "?"           -- from the TOC, set on ADDON_LOADED
ns.START_ROLL     = 100           -- every deathroll starts at 1-100
ns.INVITE_TIMEOUT = 60            -- seconds to answer a challenge
ns.OPEN_TIMEOUT   = 60            -- seconds for someone to /roll 100 on an open challenge
ns.STALL_TIME     = 120           -- a player without the add-on this quiet can be ended with no result
ns.HISTORY_SIZE   = 1000          -- games kept for the stats window
ns.MAX_WAGER      = 9999999       -- the wager box allows 7 digits

-- Shared state the UI files read. Never replace this table, only its fields.
local S = { game = nil, invite = nil, me = nil }
ns.state = S

-- UI hooks, filled in by GameUI.lua / StatsUI.lua. Safe to call before they exist.
ns.UI = ns.UI or {}
local function UI(name, ...)
    local fn = ns.UI[name]
    if fn then return fn(...) end
end

local DB                           -- SavedVariables, set on ADDON_LOADED

-- Options (DB.settings). Change with ns.SetSetting so the UI can react.
ns.DEFAULTS = {
    autoFocus     = false,     -- put the cursor in the roll box when your turn starts
    prefillRoll   = false,     -- start the roll box with "/roll "
    animation     = true,      -- dice animation before each result
    revealSpeed   = "normal",  -- fast / normal / slow
    hideRollChat  = true,      -- hide game roll lines in chat until revealed
    sound         = true,
    closeCallFx   = true,      -- pulse, red trim and a warning sound when the range gets small
    announceChallenges = false, -- emote when you challenge someone or accept a challenge
    announceResults    = true,  -- show an "Announce" button on the result screen
    announceMilestones = true,  -- include milestones (streaks, biggest pot, ...) in that announcement
    announceChannel    = "EMOTE", -- where results go: EMOTE (people nearby), PARTY or GUILD
    allowSpectators    = true,  -- others with the add-on can watch your games
    ffaGroupChat       = true,  -- Free For All also posts to raid/party chat when you're in a group
    tips          = true,      -- helpful tips in chat
    minimap       = true,      -- show the minimap button
    minimapAngle  = 215,       -- degrees around the minimap
    scale         = 1,         -- window size
}

-- The reveal is part of the game, not a preference: always animated, normal speed,
-- with roll lines held back from chat (ignores anything saved by v0.6.0).
local FIXED = { animation = true, revealSpeed = true, hideRollChat = true }

function ns.Setting(key)
    if FIXED[key] then return ns.DEFAULTS[key] end
    local v = DB and DB.settings and DB.settings[key]
    if v == nil then return ns.DEFAULTS[key] end
    return v
end

function ns.SetSetting(key, value)
    DB.settings[key] = value
    if ns.UI.OnSettingChanged then ns.UI.OnSettingChanged(key, value) end
end
local ROLL_PATTERN                 -- Lua pattern built from RANDOM_ROLL_RESULT

---------------------------------------------------------------------------
-- Helpers (exported on ns for the UI files)
---------------------------------------------------------------------------

local function Print(msg)
    print("|cffe03c3cGup's Deathroller|r: " .. tostring(msg))
end

local function Debug(msg)
    if DB and DB.debug then print("|cff888888[Deathroller debug]|r " .. (tostring(msg):gsub("|", "||"))) end
end

local function Sound(key)
    if ns.Setting("sound") and SOUNDKIT and SOUNDKIT[key] then PlaySound(SOUNDKIT[key]) end
end

local function IsSecret(v)
    -- Midnight-era "secret values" also exist in Forever; never inspect one.
    return issecretvalue and issecretvalue(v) or false
end

-- WoW Forever is realmless: "First Last" is unique across the whole region, and
-- the "-REALM" tag some APIs add (e.g. "-CAMWOWUS1REALM3PvE") is an internal shard
-- that differs between players and isn't a valid whisper address. Drop any tag.
local function FullName(name)
    if not name or IsSecret(name) then return nil end
    name = strtrim((name:match("^[^%-]+") or ""))
    if name == "" then return nil end
    return name
end

local function SameName(a, b)
    a, b = FullName(a), FullName(b)
    return a ~= nil and b ~= nil and a:lower() == b:lower()
end

local function Short(name)
    return FullName(name) or "?"
end

local function FirstName(name)
    name = Short(name)
    return name:match("^(%S+)") or name
end

local function Num(n)
    return BreakUpLargeNumbers and BreakUpLargeNumbers(n) or tostring(n)
end

-- Typed names may be lowercase: capitalise the start of each word ("meudayr darkpaw").
local function NormalizeTypedName(name)
    name = name:gsub("(%S)(%S*)", function(first, rest) return first:upper() .. rest end)
    return FullName(name)
end

-- In Forever, UnitName() returns only the first name. GetUnitName(unit, true)
-- returns "First Last" (plus a realm tag, which FullName strips).
local function UnitFullCharName(unit)
    local name = GetUnitName and GetUnitName(unit, true)
    if not name or IsSecret(name) then name = UnitName(unit) end
    return FullName(name)
end

ns.UnitFullCharName = function(unit) return UnitFullCharName(unit) end

local function TargetName()
    if not UnitIsPlayer("target") then return nil end
    return UnitFullCharName("target")
end

local function NewId()
    return ("%d%04d"):format(time(), math.random(0, 9999))
end

ns.Print, ns.Debug, ns.Sound, ns.IsSecret = Print, Debug, Sound, IsSecret
ns.FullName, ns.SameName, ns.Short, ns.FirstName, ns.Num = FullName, SameName, Short, FirstName, Num

function ns.GetDB() return DB end

-- Chance that the player about to roll from 1..n ends up losing (rolls the 1 first).
-- Rolling k > 1 hands the opponent a roll from k (k = n included), so:
--   L(n) = 1/n + (1/n) * sum_{k=2..n} (1 - L(k))   =>   L(n) = (2 + S) / (n + 1),
-- where S = sum_{k=2..n-1} (1 - L(k)). L(2) = 2/3; L(100) is almost exactly 1/2.
local loseMemo, loseSum = { [1] = 1 }, 0
function ns.LoseChance(n)
    n = math.max(1, math.floor(n))
    for k = #loseMemo + 1, n do
        loseMemo[k] = (2 + loseSum) / (k + 1)
        loseSum = loseSum + (1 - loseMemo[k])
    end
    return loseMemo[n]
end

function ns.IsMyTurn()
    local g = S.game
    return g ~= nil and g.state == "active" and SameName(g.turn, S.me)
end

-- Head-to-head record against a player: wins, losses, net gold (all 0 if never played).
function ns.HeadToHead(name)
    local o = DB and DB.opponents[FullName(name) or ""]
    if not o then
        -- older saves may have stored a differently-cased key
        for key, rec in pairs(DB and DB.opponents or {}) do
            if SameName(key, name) then o = rec; break end
        end
    end
    if not o then return 0, 0, 0 end
    return o.w, o.l, o.net
end

---------------------------------------------------------------------------
-- Addon messages
---------------------------------------------------------------------------

local function Send(target, ...)
    local msg = table.concat({ ... }, "|")
    local result = C_ChatInfo.SendAddonMessage(ns.PREFIX, msg, "WHISPER", target)
    Debug(("-> %s : %s  (result %s)"):format(target, msg, tostring(result)))
    -- Older APIs return a boolean, newer ones an Enum.SendAddonMessageResult (0 = success).
    if result == false or (type(result) == "number" and result ~= 0) then
        Print(("Couldn't send to %s. Are they online? (Trial accounts can't send addon messages.)")
            :format(Short(target)))
        return false
    end
    return true
end

---------------------------------------------------------------------------
-- Roll parsing
---------------------------------------------------------------------------

-- Turn the localised "%s rolls %d (%d-%d)" into a Lua pattern.
local function BuildRollPattern()
    local fmt = RANDOM_ROLL_RESULT or "%s rolls %d (%d-%d)"
    fmt = fmt:gsub("%%%d+%$", "%%")                          -- drop positional "%1$"
    fmt = fmt:gsub("([%(%)%.%[%]%*%+%-%?%^%$])", "%%%1")    -- escape magic chars
    fmt = fmt:gsub("%%s", "(.+)"):gsub("%%d", "(%%d+)")
    return fmt                                               -- unanchored: tolerate extra text
end

-- Strip colour codes, hyperlinks and brackets so "[Doctor Gup]" etc. still parse.
local function CleanChat(msg)
    msg = msg:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    msg = msg:gsub("|H.-|h(.-)|h", "%1")
    msg = msg:gsub("[%[%]]", "")
    return strtrim(msg)
end

local FALLBACK_PATTERN = "(.+) rolls (%d+) %((%d+)%D+(%d+)%)"

local function ParseRoll(msg)
    if not ROLL_PATTERN then return nil end
    local clean = CleanChat(msg)
    local who, roll, lo, hi = clean:match(ROLL_PATTERN)
    if not who then who, roll, lo, hi = clean:match(FALLBACK_PATTERN) end
    if not who then return nil end
    return FullName(who), tonumber(roll), tonumber(lo), tonumber(hi)
end

ns.ParseRoll = function(msg) return ParseRoll(msg) end

-- Are game roll lines being hidden from chat (so the reveal should print them)?
function ns.IsGameRollLineHidden()
    return ns.Setting("hideRollChat") and ns.Setting("animation") and ns.chatFilterActive == true
end

-- Used by the chat filter: is this "X rolls N (1-M)" line part of the current game?
function ns.IsGameRollLine(msg)
    local g = S.game
    if IsSecret(msg) then return false end
    if (not g or g.state == "done") and ns.IsWatchedRollLine then          -- a game you're watching
        return ns.Setting("hideRollChat") and ns.Setting("animation") and ns.IsWatchedRollLine(msg) or false
    end
    if not g then return false end
    if not (ns.Setting("hideRollChat") and ns.Setting("animation")) then return false end
    local who, roll, lo, hi = ParseRoll(msg)
    if not who then return false end
    -- before our own handler has processed it
    if g.state == "active" and lo == 1 and hi == g.max and SameName(who, g.turn) then
        return true
    end
    if g.state == "open" and lo == 1 and hi == g.max and not SameName(who, S.me)
        and (not g.only or SameName(who, g.only)) then
        return true                                          -- someone taking an open challenge
    end
    -- after our handler processed it (chat frames may run either side of us)
    for i = #g.rolls, math.max(1, #g.rolls - 1), -1 do
        local r = g.rolls[i]
        if SameName(r.who, who) and r.roll == roll and r.max == hi and GetTime() - r.t < 10 then
            return true
        end
    end
    return false
end

---------------------------------------------------------------------------
-- Game logic
---------------------------------------------------------------------------

-- Compact roll sequence for history tooltips: "m72,o40,m1" (m = me, o = opponent).
local function EncodeRolls(rolls)
    local parts = {}
    for i, r in ipairs(rolls) do
        parts[i] = (SameName(r.who, S.me) and "m" or "o") .. r.roll
    end
    return table.concat(parts, ",")
end

---------------------------------------------------------------------------
-- Debts: DB.debts[name] = { amount = gold (positive: they owe you, negative: you
-- owe them), games = wagered games since it was last settled, since = time() }
-- Repeat games against the same player net out.
---------------------------------------------------------------------------

local function DebtKey(name)
    for key in pairs(DB.debts) do
        if SameName(key, name) then return key end
    end
    return FullName(name)
end

-- Amount owed (+ they owe you, - you owe them) and the record, for a player.
function ns.GetDebt(name)
    if not DB or not name then return 0 end
    local d = DB.debts[DebtKey(name)]
    if not d then return 0 end
    return d.amount, d
end

local function AdjustDebt(name, delta, fromGame)
    local key = DebtKey(name)
    local d = DB.debts[key] or { amount = 0, games = 0, since = time() }
    local wasZero = d.amount == 0
    d.amount = d.amount + delta
    if fromGame then d.games = d.games + 1 end
    if wasZero then d.since = time() end
    d.last = time()
    -- anything under 1g left over counts as settled
    if math.abs(d.amount) < 1 then DB.debts[key] = nil else DB.debts[key] = d end
    UI("RefreshStats")
    UI("RefreshTrade")
end

function ns.ClearDebt(name, how)
    local key = DebtKey(name)
    local d = DB.debts[key]
    if not d then return end
    DB.debts[key] = nil
    local amt = Num(math.floor(math.abs(d.amount) + 0.5)) .. "g"
    if how == "forgive" then
        Print(d.amount > 0 and ("Forgave %s's %s debt."):format(Short(key), amt)
            or ("Cleared the %s you owed %s."):format(amt, Short(key)))
    else
        Print(("Marked the %s debt with %s as paid."):format(amt, Short(key)))
    end
    UI("RefreshStats")
    UI("RefreshTrade")
end

-- Totals for the stats window and minimap tooltip.
function ns.DebtTotals()
    local owedToMe, iOwe, nOwedToMe, nIOwe = 0, 0, 0, 0
    for _, d in pairs(DB and DB.debts or {}) do
        if d.amount > 0 then owedToMe = owedToMe + d.amount; nOwedToMe = nOwedToMe + 1
        else iOwe = iOwe - d.amount; nIOwe = nIOwe + 1 end
    end
    return owedToMe, iOwe, nOwedToMe, nIOwe
end

local function RecordResult(g)
    local s = DB.stats
    local opp = g.opponent
    local o = DB.opponents[opp] or { w = 0, l = 0, net = 0 }
    DB.opponents[opp] = o
    local previousBiggest = s.biggestWin

    if g.won then
        s.wins = s.wins + 1; o.w = o.w + 1
        s.goldWon = s.goldWon + g.wager; o.net = o.net + g.wager
        s.streak = math.max(s.streak, 0) + 1
        s.bestStreak = math.max(s.bestStreak, s.streak)
        s.biggestWin = math.max(s.biggestWin, g.wager)
    else
        s.losses = s.losses + 1; o.l = o.l + 1
        s.goldLost = s.goldLost + g.wager; o.net = o.net - g.wager
        s.streak = math.min(s.streak, 0) - 1
    end
    o.last = time()

    table.insert(DB.history, 1, {
        t = time(), opp = opp, won = g.won, wager = g.wager,
        start = g.startMax, rolls = #g.rolls, reason = g.reason,
        seq = EncodeRolls(g.rolls),
        noAddon = g.noAddon or nil,                          -- played in chat, they had no add-on
    })
    while #DB.history > ns.HISTORY_SIZE do table.remove(DB.history) end

    -- Milestones (wins only): shown on the result screen, and announced if you choose.
    -- label = short text for the window, emote = what your character says.
    local m, oppName = {}, Short(opp)
    if g.won then
        local st = s.streak
        if st == 3 or (st >= 5 and st % 5 == 0) then
            m[#m + 1] = { label = st .. "-win streak", emote = ("is on a %d-win deathroll streak!"):format(st),
                          chat = ("On a %d-win deathroll streak!"):format(st) }
        end
        if s.wins == 1 or s.wins == 10 or s.wins == 25 or (s.wins >= 50 and s.wins % 50 == 0) then
            m[#m + 1] = { label = s.wins == 1 and "First deathroll win" or (s.wins .. " wins"),
                          emote = s.wins == 1 and "wins their first ever deathroll!" or ("has now won %d deathrolls!"):format(s.wins),
                          chat = s.wins == 1 and "My first ever deathroll win!" or ("That's %d deathroll wins!"):format(s.wins) }
        end
        if g.wager > 0 and g.wager > previousBiggest and previousBiggest > 0 then
            m[#m + 1] = { label = "Biggest pot yet", emote = ("just won their biggest pot yet: %sg!"):format(Num(g.wager)),
                          chat = ("My biggest pot yet: %sg!"):format(Num(g.wager)) }
        end
        if o.w == 1 and o.l >= 3 then
            m[#m + 1] = { label = "First win vs " .. FirstName(oppName),
                          emote = ("finally beats %s after %d losses!"):format(oppName, o.l),
                          chat = ("Finally beat %s after %d losses!"):format(oppName, o.l) }
        end
    end
    g.milestones = m

    if g.wager > 0 then AdjustDebt(opp, g.won and g.wager or -g.wager, true) end
end

local function EndGame(loser, reason)
    local g = S.game
    if not g or g.state == "done" then return end
    g.state  = "done"
    g.won    = not SameName(loser, S.me)
    g.reason = reason
    RecordResult(g)

    local opp = Short(g.opponent)
    if g.won then
        Print(("|cff4cd964You win!|r %s %s.%s"):format(opp,
            reason == "forfeit" and "forfeited" or "rolled a 1",
            g.wager > 0 and (" %s owes you %sg."):format(opp, Num(g.wager)) or ""))
    else
        Print(("|cffff4d4dYou lose.|r %s%s"):format(
            reason == "forfeit" and "You forfeited." or "You rolled a 1.",
            g.wager > 0 and (" You owe %s %sg."):format(opp, Num(g.wager)) or ""))
    end
    for _, m in ipairs(g.milestones or {}) do Print("|cffffcc40Milestone:|r " .. m.label) end
    Sound(g.won and "READY_CHECK" or "RAID_WARNING")
    UI("Update")
    UI("RefreshStats")
end

-- Apply one roll. `verified` = seen in the server's system message.
local function HandleRoll(who, roll, lo, hi, verified, rawText)
    local g = S.game
    if not g then return end

    -- An addon-message roll already applied, now confirmed by the system message.
    local last = g.rolls[#g.rolls]
    if verified and last and not last.verified and SameName(last.who, who)
        and last.roll == roll and last.max == hi then
        last.verified = true
        UI("Update")
        return
    end

    -- Open (chat) challenge: the first fitting /roll 100 from someone else accepts it
    -- and is their first roll. Only rolls the server printed count.
    if g.state == "open" then
        if not verified or lo ~= 1 or hi ~= g.max then return end
        if SameName(who, S.me) then
            Print(("Your own roll doesn't count. Wait for %s to /roll %d."):format(
                g.only and Short(g.only) or "someone", g.max))
            return
        end
        if g.only and not SameName(who, g.only) then
            Debug(("open roll ignored: waiting for %s, not %s"):format(g.only, who))
            return
        end
        g.opponent, g.turn, g.state = who, who, "active"
        Print(("%s accepted your challenge! Their roll comes first."):format(Short(who)))
        Sound("READY_CHECK")
    end

    if g.state ~= "active" then Debug("roll ignored: game is " .. g.state); return end
    local isMe = SameName(who, S.me)
    if not isMe and not SameName(who, g.opponent) then
        Debug(("roll ignored: '%s' is neither me ('%s') nor opponent ('%s')"):format(who, tostring(S.me), g.opponent))
        return
    end
    if not SameName(who, g.turn) then
        Debug(("roll ignored: it's %s's turn, not %s's"):format(g.turn, who))
        return
    end
    if lo ~= 1 or hi ~= g.max then
        if verified then
            Print(("%s rolled %d-%d, but this turn is 1-%s. Ignored."):format(Short(who), lo, hi, Num(g.max)))
        end
        return
    end

    local entry = { who = who, roll = roll, max = hi, verified = verified, t = GetTime() }
    table.insert(g.rolls, entry)
    if isMe and verified and not g.noAddon then
        Send(g.opponent, "ROLL", g.id, roll, hi)        -- backup in case they can't see chat
    end

    -- Game state moves on now (so nothing else can be rolled for this turn);
    -- the window and chat only find out after the dice animation.
    if roll == 1 then
        g.state = "ending"
    else
        g.max  = roll
        g.turn = isMe and g.opponent or S.me
    end
    local line = rawText or (RANDOM_ROLL_RESULT or "%s rolls %d (%d-%d)"):format(Short(who), roll, 1, hi)
    local function Done()
        if roll == 1 then
            EndGame(who, "roll")
        else
            if not isMe then Sound("IG_MAINMENU_OPTION_CHECKBOX_ON") end   -- your turn
            if isMe and g.noAddon then
                -- they might wander off: let the window offer to end it once they've gone quiet
                C_Timer.After(ns.STALL_TIME + 0.5, function() if S.game == g then UI("Update") end end)
            end
            UI("Update")
        end
    end
    if ns.UI.Reveal then ns.UI.Reveal(entry, line, Done) else Done() end
end

---------------------------------------------------------------------------
-- Public announcements (emotes). WoW only lets an add-on emote straight after a
-- click or key press, so these are only called from /dr commands and buttons.
---------------------------------------------------------------------------

-- Emotes. Since Forever 1.60.1 an add-on emote outside instances needs a hardware
-- event, and on Forever a click on an add-on window doesn't count: only a key press
-- does. So an emote is sent at once when we're handling a key press (a /dr command,
-- Enter in our windows) or inside an instance. After a click it waits in a small
-- "Press Enter to post" bar (GameUI). If WoW blocks one even then, we stop trying
-- until /reload rather than pile up errors. Games never depend on an emote.
local lastEmote, lastLockdownNote = 0, 0
local emoteBlocked, emoting, emoteWasBlocked = false, false, false
local queue = {}                       -- { text, t } waiting for Enter
local quiet = {}                       -- quiet emotes waiting for any key (see below)
ns.EMOTE_WAIT = 30                     -- unposted announcements are dropped after this

-- Set while handling a key press (slash commands, Enter in our windows).
-- One key press allows one message: a second one in the same handler (the Free
-- For All's emote and its raid post, say) waits in the Enter box instead.
ns.keyPress = false
local keyPressUsed = false
function ns.WithKeyPress(fn, ...)
    local was, wasUsed = ns.keyPress, keyPressUsed
    ns.keyPress, keyPressUsed = true, false
    local ok, err = pcall(fn, ...)
    ns.keyPress, keyPressUsed = was, wasUsed
    if not ok then error(err, 0) end
end

local function PurgeStale()
    while queue[1] and GetTime() - queue[1].t >= ns.EMOTE_WAIT do table.remove(queue, 1) end
end

-- What's waiting for Enter: the next emote, how many in all, and when it expires.
function ns.PendingEmote()
    PurgeStale()
    local item = queue[1]
    if not item then return nil, 0 end
    return item.text, #queue, item.t + ns.EMOTE_WAIT, item.chatType
end

-- Called from the ADDON_ACTION_BLOCKED / _FORBIDDEN events, which fire during the call.
function ns.OnActionBlocked(addon)
    if addon ~= ADDON_NAME or not emoting then return end
    emoteWasBlocked = true
    if not emoteBlocked then
        emoteBlocked = true
        wipe(queue); wipe(quiet)
        UI("UpdateEmotePrompt")
        Print("WoW blocked an announcement from this add-on, so it won't post emotes again until you /reload. Your games aren't affected.")
    end
end

local function SendNow(text, chatType)
    local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
    if not send then return false end
    emoting, emoteWasBlocked = true, false
    local ok = pcall(send, text, chatType or "EMOTE")
    emoting = false
    if emoteWasBlocked then ok = false end
    if not ok then Debug("emote blocked: " .. text) end
    lastEmote = GetTime()
    return ok
end

-- A key went down while the "Press Enter to post" bar is showing. Returns true if
-- we used the key (Enter posts, Esc skips); every other key passes through.
function ns.EmotePromptKey(key)
    PurgeStale()
    if not queue[1] then UI("UpdateEmotePrompt"); return false end
    if key == "ENTER" or key == "NUMPADENTER" then
        local item = table.remove(queue, 1)        -- one emote per key press
        if not emoteBlocked then SendNow(item.text, item.chatType) end
    elseif key == "ESCAPE" then
        table.remove(queue, 1)
    else
        return false
    end
    UI("UpdateEmotePrompt")
    return true
end

function ns.SkipEmotes()
    wipe(queue)
    UI("UpdateEmotePrompt")
end

-- Quiet emotes: challenge / accept / call-off courtesy lines. You already chose to
-- announce these in Options, so they never ask; after a click they just go out on
-- your next key press that isn't typing in a box (moving, a keybind...). The
-- watcher passes every key on, so it never gets in the way of /roll.
local quietWatcher = CreateFrame("Frame")
ns.quietWatcher = quietWatcher
local function WatchQuiet(on)
    if InCombatLockdown and InCombatLockdown() then return end   -- keyboard setup is off-limits in combat
    quietWatcher:EnableKeyboard(on)
    if on then quietWatcher:SetPropagateKeyboardInput(true) end
end
quietWatcher:SetScript("OnKeyDown", function()
    while quiet[1] and GetTime() - quiet[1].t >= ns.EMOTE_WAIT do table.remove(quiet, 1) end
    local item = table.remove(quiet, 1)              -- one per key press
    if item and not emoteBlocked then SendNow(item.text, item.chatType) end
    if not quiet[1] then WatchQuiet(false) end
end)

-- Returns true if sent or waiting for Enter (second value "queued"), or false plus a
-- reason: "combat", "lockdown", "blocked".
-- chatType: EMOTE (default), PARTY, RAID or GUILD. Forever wants a key press for all of them.
-- The "Post next announcement" key binding (Options > Keybindings > AddOns). A
-- key binding counts as a key press, so it posts the next waiting message from
-- anywhere, even when the Enter box isn't focused.
function ns.PostNextAnnouncement()
    PurgeStale()
    local item = table.remove(queue, 1)
    if item then
        if not emoteBlocked then SendNow(item.text, item.chatType) end
        UI("UpdateEmotePrompt")
        return true
    end
    while quiet[1] and GetTime() - quiet[1].t >= ns.EMOTE_WAIT do table.remove(quiet, 1) end
    item = table.remove(quiet, 1)
    if item then
        if not emoteBlocked then SendNow(item.text, item.chatType) end
        if not quiet[1] then WatchQuiet(false) end
        return true
    end
    return false
end

BINDING_HEADER_DOCTORGUPSDEATHROLLER = "Doctor Gup's Deathroller"
BINDING_NAME_DOCTORGUPSDEATHROLLER_POSTNEXT = "Post next announcement"
function DoctorGupsDeathroller_PostNext() ns.PostNextAnnouncement() end

-- quietly: never show the Enter bar (see quiet emotes above).
local function Emote(text, chatType, quietly)
    chatType = chatType or "EMOTE"
    if emoteBlocked then return false, "blocked" end
    if InCombatLockdown and InCombatLockdown() then return false, "combat" end
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then
        if GetTime() - lastLockdownNote > 30 then
            lastLockdownNote = GetTime()
            Print("Announcements are paused here: WoW doesn't let add-ons post emotes in this area right now.")
        end
        return false, "lockdown"
    end
    local inInstance = chatType == "EMOTE" and IsInInstance and IsInInstance()
    if inInstance or (ns.keyPress and not keyPressUsed) then
        if not inInstance then keyPressUsed = true end
        local ok = SendNow(text, chatType)
        return ok, (not ok) and "blocked" or nil
    end
    if quietly then
        quiet[#quiet + 1] = { text = text, chatType = chatType, t = GetTime() }
        lastEmote = GetTime()
        WatchQuiet(true)
        return true, "queued"
    end
    queue[#queue + 1] = { text = text, chatType = chatType, t = GetTime() }
    lastEmote = GetTime()
    UI("UpdateEmotePrompt")
    C_Timer.After(ns.EMOTE_WAIT + 0.05, function() UI("UpdateEmotePrompt") end)   -- expire
    return true, "queued"
end

ns.Emote, ns.AdjustDebt, ns.NewId = Emote, AdjustDebt, NewId

local function WagerText(wager, fmt)
    return wager > 0 and fmt:format(Num(wager)) or ""
end

local function AnnounceChallenge(g)
    if not ns.Setting("announceChallenges") then return end
    if g.double then
        -- double or nothing always gets its own line, even right after the last game
        Emote(("goes double or nothing against %s for %sg!"):format(Short(g.opponent), Num(g.wager)), nil, true)
        return
    end
    if GetTime() - lastEmote < 20 then return end           -- don't spam rematches
    Emote(("challenges %s to a deathroll%s!"):format(Short(g.opponent), WagerText(g.wager, " for %sg")), nil, true)
end

-- The "Announce" button on the result screen.
-- Where a result can be announced. PARTY means your group: raid chat in a raid.
ns.ANNOUNCE_CHANNELS = {
    { key = "EMOTE", label = "Emote", where = "people nearby" },
    { key = "PARTY", label = "Party", where = "your party" },
    { key = "GUILD", label = "Guild", where = "your guild" },
}

-- Can you announce there right now? Returns ok, or false plus why not.
function ns.ChannelAvailable(key)
    if key == "PARTY" and not (IsInGroup and IsInGroup()) then return false, "You're not in a group." end
    if key == "GUILD" and not (IsInGuild and IsInGuild()) then return false, "You're not in a guild." end
    return true
end

local function ChatType(key)
    if key == "PARTY" and IsInRaid and IsInRaid() then return "RAID" end
    return key
end

-- channel: EMOTE / PARTY / GUILD (default: the saved choice). Choosing one here
-- also makes it the default for next time.
function ns.AnnounceResult(channel, keepDefault)
    local g = S.game
    if not g or g.state ~= "done" or g.announced then return end
    channel = channel or ns.Setting("announceChannel")
    local okHere, whyNot = ns.ChannelAvailable(channel)
    if not okHere then Print(whyNot); return end
    if not keepDefault and channel ~= ns.Setting("announceChannel") then ns.SetSetting("announceChannel", channel) end

    local opp, first = Short(g.opponent), FirstName(g.opponent)
    local n = #g.rolls
    local rolls = (n == 1) and "1 roll" or (n .. " rolls")
    -- emotes read "Doctor Gup wins ...", party/guild lines are said in your own voice
    local emote = channel == "EMOTE"
    local line
    if g.won and g.reason == "forfeit" then
        if n == 0 then
            line = (emote and "wins a deathroll against %s%s - %s forfeited before the first roll."
                or "Won a deathroll against %s%s - %s forfeited before the first roll."):format(opp, WagerText(g.wager, " for %sg"), first)
        else
            line = (emote and "wins a deathroll against %s%s after %s - %s forfeited."
                or "Won a deathroll against %s%s after %s - %s forfeited."):format(opp, WagerText(g.wager, " for %sg"), rolls, first)
        end
    elseif g.won then
        line = (emote and "wins a deathroll against %s%s in %s!" or "Won a deathroll against %s%s in %s!")
            :format(opp, WagerText(g.wager, " for %sg"), rolls)
    elseif g.reason == "forfeit" then
        if n == 0 then
            line = (emote and "forfeits a deathroll to %s%s before the first roll." or "Forfeited a deathroll to %s%s before the first roll.")
                :format(opp, WagerText(g.wager, " (%sg)"))
        else
            line = (emote and "forfeits a deathroll to %s%s after %s." or "Forfeited a deathroll to %s%s after %s.")
                :format(opp, WagerText(g.wager, " (%sg)"), rolls)
        end
    else
        line = (emote and "loses a deathroll to %s%s after %s." or "Lost a deathroll to %s%s after %s.")
            :format(opp, WagerText(g.wager, " (%sg)"), rolls)
    end
    local ok, why = Emote(line, ChatType(channel))
    if not ok then
        if why == "combat" then Print("Couldn't announce right now: you're in combat.") end
        return
    end
    if ns.Setting("announceMilestones") then
        for i, m in ipairs(g.milestones or {}) do
            if i > 2 then break end
            Emote(emote and m.emote or (m.chat or m.label), ChatType(channel))
        end
    end
    g.announced = channel
    UI("Update")
end

local function ProximityTip()
    if ns.Setting("tips") and not IsInGroup() then
        Print("Tip: stand near each other or group up, so both of you can see every roll in chat.")
    end
end

-- opts.double: this is a double-or-nothing rematch (shown to the other player)
function ns.StartChallenge(target, wager, opts)
    local max = ns.START_ROLL
    if ns.StopWatching then ns.StopWatching(true) end
    if ns.FFA_IsActive and ns.FFA_IsActive() then Print("Finish your Free For All first."); return end
    if S.game and S.game.state ~= "done" then
        Print("You're already in a deathroll. Finish it or /dr forfeit first.")
        return
    end
    if SameName(target, S.me) then Print("You can't deathroll yourself."); return end
    wager = math.max(0, math.floor(tonumber(wager) or 0))

    local g = {
        id = NewId(), opponent = target, challenger = S.me,
        max = max, startMax = max, wager = wager,
        turn = S.me, rolls = {}, state = "pending",
        expires = GetTime() + ns.INVITE_TIMEOUT,
        double = opts and opts.double or nil,
    }
    S.game = g
    -- extra fields (older versions ignore them): is the challenger announcing? double or nothing?
    -- and a final 1 = "flip for who rolls first" (1.1.x ignores it and lets the challenger start)
    local announcing = ns.Setting("announceChallenges") and 1 or 0
    if not Send(target, "CHAL", ns.PROTO, g.id, max, wager, announcing, g.double and 1 or 0, 1) then
        S.game = nil; UI("Update"); return
    end

    Print(("Challenged %s: 1-%s%s. Waiting for an answer..."):format(Short(target), Num(max),
        wager > 0 and (" for %sg"):format(Num(wager)) or ""))
    AnnounceChallenge(g)
    UI("Update")

    C_Timer.After(ns.INVITE_TIMEOUT, function()
        if S.game == g and g.state == "pending" then
            Print(("No answer from %s. Do they have Deathroller installed?"):format(Short(target)))
            S.game = nil
            UI("Update")
        end
    end)
end

-- Chat challenges, for players without the add-on: your character emotes the challenge
-- and they accept by typing /roll 100, which is also their first roll. No coin flip:
-- the other side can't take part in one. only = one named player (Challenge in chat,
-- rematches), nil = an open challenge anyone nearby can take.
function ns.StartOpenChallenge(wager, only, opts)
    local max = ns.START_ROLL
    if ns.StopWatching then ns.StopWatching(true) end
    if ns.FFA_IsActive and ns.FFA_IsActive() then Print("Finish your Free For All first."); return end
    if S.game and S.game.state ~= "done" then
        Print("You're already in a deathroll. Finish it or /dr forfeit first.")
        return
    end
    if only and SameName(only, S.me) then Print("You can't deathroll yourself."); return end
    wager = math.max(0, math.min(ns.MAX_WAGER, math.floor(tonumber(wager) or 0)))
    local double = opts and opts.double or nil

    local line
    if double then
        line = ("goes double or nothing against %s for %sg! %s, /roll %d to accept."):format(
            Short(only), Num(wager), FirstName(only), max)
    elseif only then
        line = ("challenges %s to a deathroll%s! %s, /roll %d to accept."):format(
            Short(only), WagerText(wager, " for %sg"), FirstName(only), max)
    else
        line = ("issues an open deathroll challenge%s! /roll %d to accept."):format(WagerText(wager, " for %sg"), max)
    end
    local posted, why = Emote(line)   -- posted can also mean "queued for your next key press"
    if not posted and why == "combat" then Print("Couldn't post the challenge: you're in combat."); return end

    local g = {
        id = NewId(), opponent = only, only = only, challenger = S.me, noAddon = true,
        max = max, startMax = max, wager = wager, rolls = {}, state = "open",
        expires = GetTime() + ns.OPEN_TIMEOUT, double = double,
    }
    S.game = g
    if only then
        Print(("Challenge posted. %s has %d seconds to type /roll %d, and that roll comes first."):format(
            Short(only), ns.OPEN_TIMEOUT, max))
    else
        Print(("Open challenge posted. The first player nearby to type /roll %d in the next %d seconds is your opponent, and that roll comes first. They don't need the add-on."):format(
            max, ns.OPEN_TIMEOUT))
    end
    if not posted then
        -- the game works without the emote; people just need to be told
        Print(("WoW wouldn't let the add-on post the challenge, so tell people yourself, for example in /say: \"%s, /roll %d to accept.\""):format(
            only and FirstName(only) or "Deathroll me", max))
    end
    ProximityTip()
    UI("Update")

    C_Timer.After(ns.OPEN_TIMEOUT, function()
        if S.game == g and g.state == "open" then
            Print(only and ("%s didn't /roll %d in time."):format(Short(only), max)
                or "No one took your open challenge.")
            S.game = nil
            UI("Update")
        end
    end)
end

-- Open the wager window for a player (from /dr with a target, or /dr challenge Name).
function ns.OpenChallenge(target, wager)
    if ns.FFA_IsActive and ns.FFA_IsActive() then Print("Finish your Free For All first."); return end
    if S.game and S.game.state ~= "done" then
        Print("You're already in a deathroll. Finish it or /dr forfeit first.")
        UI("Update")
        return
    end
    if target and SameName(target, S.me) then Print("You can't deathroll yourself."); return end
    UI("ShowChallengeSetup", target, math.max(0, math.floor(tonumber(wager) or 0)))   -- nil target = open challenge
end

-- Your gold, in whole gold pieces.
function ns.MyGold()
    return math.floor((GetMoney and GetMoney() or 0) / 10000)
end

function ns.Rematch()
    local g = S.game
    if not (g and g.state == "done") then return end
    if g.noAddon then ns.StartOpenChallenge(g.wager, g.opponent)
    else ns.StartChallenge(g.opponent, g.wager) end
end

-- Same opponent, twice the pot. Only for games that had gold on them.
function ns.CanDouble(g)
    return g and g.state == "done" and g.wager > 0 and g.wager * 2 <= ns.MAX_WAGER
end

function ns.DoubleOrNothing()
    local g = S.game
    if not ns.CanDouble(g) then return end
    if g.noAddon then ns.StartOpenChallenge(g.wager * 2, g.opponent, { double = true })
    else ns.StartChallenge(g.opponent, g.wager * 2, { double = true }) end
end

local function CancelChallenge()
    local g = S.game
    if g and g.state == "pending" then
        Send(g.opponent, "CANC", g.id)
        Print("Challenge cancelled.")
        S.game = nil
        UI("Update")
    end
end

function ns.Forfeit()
    local g = S.game
    if not g then return end
    if g.state == "pending" then CancelChallenge(); return end
    if g.state == "open" then
        Emote("calls off the deathroll.", nil, true)             -- people saw the challenge, so say so
        Print("Challenge cancelled.")
        S.game = nil
        UI("Update")
        return
    end
    if g.state ~= "active" then return end
    if g.noAddon then
        if ns.IsStalled(g) then ns.EndWithoutResult(); return end
        EndGame(S.me, "forfeit")
        ns.AnnounceResult("EMOTE", true)               -- they can only find out from an emote
        return
    end
    Send(g.opponent, "FORF", g.id)
    EndGame(S.me, "forfeit")
end

-- A chat game where the other player hasn't rolled for a while.
function ns.IsStalled(g)
    g = g or S.game
    if not (g and g.noAddon and g.state == "active") or SameName(g.turn, S.me) then return false end
    local last = g.rolls[#g.rolls]
    return last ~= nil and GetTime() - last.t >= ns.STALL_TIME
end

function ns.EndWithoutResult()
    local g = S.game
    if not g then return end
    Emote(("calls off the deathroll with %s."):format(Short(g.opponent)), nil, true)
    Print(("Ended with no result: %s stopped rolling."):format(Short(g.opponent)))
    S.game = nil
    UI("Update")
end

-- Clear a finished game (the window was closed).
function ns.ClearFinished()
    if S.game and S.game.state == "done" then S.game = nil end
end

-- true = the accepting player rolls first (its own function so tests can pin it)
function ns.CoinFlip() return math.random(1, 2) == 1 end

-- announce: whether to emote the accept (the popup's checkbox). nil = use your setting.
function ns.AcceptInvite(announce)
    if ns.StopWatching then ns.StopWatching(true) end
    local inv = S.invite
    if not inv then return end
    S.invite = nil
    UI("HideInvite")
    if S.game and S.game.state ~= "done" then Send(inv.from, "BUSY", inv.id); return end

    -- Coin flip for who rolls first. The accepting side flips and tells the challenger;
    -- a challenger on 1.1.x doesn't ask for a flip, so they keep rolling first.
    local iStart = inv.coinFlip and ns.CoinFlip()
    S.game = {
        id = inv.id, opponent = inv.from, challenger = inv.from,
        max = inv.max, startMax = inv.max, wager = inv.wager,
        turn = iStart and S.me or inv.from, rolls = {}, state = "active", double = inv.double or nil,
    }
    Send(inv.from, "ACC", inv.id, iStart and 1 or 0)
    if iStart then
        Print(("Deathroll on! Coin flip: you roll first. Type /roll %d."):format(inv.max))
        Sound("IG_MAINMENU_OPTION_CHECKBOX_ON")
    else
        Print(("Deathroll on! %s%s rolls first."):format(inv.coinFlip and "Coin flip: " or "", Short(inv.from)))
    end
    if announce == nil then announce = ns.Setting("announceChallenges") end
    if announce then
        if inv.double then
            Emote(("accepts %s's double or nothing for %sg!"):format(Short(inv.from), Num(inv.wager)), nil, true)
        else
            Emote(("accepts %s's deathroll challenge%s!"):format(Short(inv.from), WagerText(inv.wager, " for %sg")), nil, true)
        end
    end
    ProximityTip()
    UI("Update")
end

function ns.DeclineInvite(timedOut)
    local inv = S.invite
    if not inv then return end
    Send(inv.from, "DEC", inv.id)
    S.invite = nil
    UI("HideInvite")
    if timedOut then Print(("You didn't answer %s's challenge in time."):format(Short(inv.from))) end
end

---------------------------------------------------------------------------
-- Version check: before you challenge someone, ask their add-on what version it is.
-- PING|id  ->  PONG|id|proto|version|busy
-- probe.status: checking, ok, different (same protocol, other version), incompatible,
--               busy, noreply, offline
---------------------------------------------------------------------------

local probe
local lastPong = {}
ns.PROBE_TIMEOUT = 3

-- Compare "0.9.1"-style versions: -1, 0 or 1.
-- Only the leading "1.2.3" counts: "v1.1.0", "1.1.0-forever" and "v1.1.0-beta1" all read as 1.1.0.
local function VersionNumbers(v)
    local a, b, c = tostring(v):match("(%d+)%.(%d+)%.?(%d*)")
    if not a then return nil end
    return { tonumber(a), tonumber(b), tonumber(c) or 0 }
end

local function CompareVersions(a, b)
    local pa, pb = VersionNumbers(a) or { 0, 0, 0 }, VersionNumbers(b) or { 0, 0, 0 }
    for i = 1, 3 do
        if pa[i] ~= pb[i] then return pa[i] < pb[i] and -1 or 1 end
    end
    return 0
end
ns.CompareVersions = CompareVersions

-- Tell the player, once per session, when someone they play has a newer version.
-- (WoW never says an add-on update exists; the CurseForge app only does when it's opened.)
local newestSeen
local function NoteTheirVersion(theirs)
    if not VersionNumbers(ns.VERSION) or not VersionNumbers(theirs) then return end   -- dev copies have no number
    if CompareVersions(theirs, ns.VERSION) <= 0 then return end
    if newestSeen and CompareVersions(theirs, newestSeen) <= 0 then return end         -- already told you
    newestSeen = theirs
    Print(("A newer version of Doctor Gup's Deathroller (%s) is out. You have %s. Update it in the CurseForge app.")
        :format(theirs, ns.VERSION))
end
ns.NoteTheirVersion = NoteTheirVersion

function ns.CheckPlayer(target)
    local p = { target = target, id = NewId(), status = "checking" }
    probe = p
    -- proto and version ride along so the other player learns if you're newer (1.1.0 and older ignore them)
    if not Send(target, "PING", p.id, ns.PROTO, ns.VERSION) then p.status = "offline" end
    UI("ProbeUpdated", p)
    C_Timer.After(ns.PROBE_TIMEOUT, function()
        if probe == p and p.status == "checking" then
            p.status = "noreply"
            UI("ProbeUpdated", p)
        end
    end)
    return p
end

-- "No player named X is currently playing." for the player we're checking?
local notFoundPattern
local function IsNotFound(msg, name)
    if not notFoundPattern then
        local fmt = (ERR_CHAT_PLAYER_NOT_FOUND_S or "No player named '%s' is currently playing."):gsub("['\"]", "")
        fmt = fmt:gsub("([%(%)%.%[%]%*%+%-%?%^%$])", "%%%1"):gsub("%%%%s", "(.+)"):gsub("%%s", "(.+)")
        notFoundPattern = "^" .. fmt .. "$"
    end
    local who = msg:gsub("['\"]", ""):match(notFoundPattern)
    return who ~= nil and SameName(who, name)
end

local function OnAddonMessage(text, sender)
    sender = FullName(sender)
    if not sender or SameName(sender, S.me) then return end
    if text:sub(1, 3) == "FFA" then ns.FFA_OnAddon(text, sender); return end   -- Free For All
    if (text:sub(1, 1) == "W" or text:sub(1, 4) == "LIVE") and ns.Spec_OnAddon then   -- spectating
        ns.Spec_OnAddon(text, sender); return
    end
    local cmd, a, b, c, d, e, f, g7 = strsplit("|", text)

    if cmd == "PING" then
        if GetTime() - (lastPong[sender] or 0) < 0.25 then return end  -- don't let anyone spam replies
        lastPong[sender] = GetTime()
        local busy = (S.game and S.game.state ~= "done") or S.invite
        Send(sender, "PONG", a or "", ns.PROTO, ns.VERSION, busy and 1 or 0)
        if c then NoteTheirVersion(c) end
        return
    end

    if cmd == "PONG" then
        local p = probe
        if not p or p.id ~= a or not SameName(p.target, sender) then return end
        p.theirProto, p.theirVersion = tonumber(b), c or "?"
        NoteTheirVersion(p.theirVersion)
        if p.theirProto ~= ns.PROTO then p.status = "incompatible"
        elseif d == "1" then p.status = "busy"
        elseif CompareVersions(p.theirVersion, ns.VERSION) ~= 0 then p.status = "different"
        else p.status = "ok" end
        UI("ProbeUpdated", p)
        return
    end

    if cmd == "CHAL" then
        local proto, id, max, wager = tonumber(a), b, tonumber(c), tonumber(d) or 0
        if proto ~= ns.PROTO then
            Print(("%s uses a different Deathroller version. Ask them to update (or update yourself)."):format(Short(sender)))
            return
        end
        if not id or max ~= ns.START_ROLL then return end
        if (S.game and S.game.state ~= "done") or S.invite then Send(sender, "BUSY", id); return end

        S.invite = { from = sender, id = id, max = max, wager = math.max(0, math.floor(wager)),
                     expires = GetTime() + ns.INVITE_TIMEOUT, announced = (e == "1"), double = (f == "1"),
                     coinFlip = (g7 == "1") }
        UI("ShowInvite", S.invite)
        Sound("READY_CHECK")
        return
    end

    if cmd == "CANC" then
        if S.invite and S.invite.id == a and SameName(S.invite.from, sender) then
            S.invite = nil
            UI("HideInvite")
            Print(("%s cancelled the challenge."):format(Short(sender)))
        end
        return
    end

    -- Everything below belongs to the current game with this opponent.
    local g = S.game
    if not g or g.id ~= a or not SameName(g.opponent, sender) then
        Debug(("ignored %s from %s (game %s, opponent %s)"):format(cmd, sender,
            g and g.id or "none", g and g.opponent or "none"))
        return
    end

    if cmd == "ACC" and g.state == "pending" then
        g.state = "active"
        if b == "1" then                                     -- they won the coin flip
            g.turn = sender
            Print(("%s accepted. Coin flip: %s rolls first."):format(Short(sender), Short(sender)))
        else
            g.turn = S.me
            Print(("%s accepted. %s roll first: type /roll %d."):format(Short(sender),
                b == "0" and "Coin flip: you" or "You", g.max))
        end
        ProximityTip()
        Sound("IG_MAINMENU_OPTION_CHECKBOX_ON")
        UI("Update")
    elseif (cmd == "DEC" or cmd == "BUSY") and g.state == "pending" then
        Print(cmd == "DEC" and ("%s declined."):format(Short(sender))
            or ("%s is busy with another deathroll."):format(Short(sender)))
        S.game = nil
        UI("Update")
    elseif cmd == "ROLL" then
        local roll, max = tonumber(b), tonumber(c)
        if roll and max then HandleRoll(sender, roll, 1, max, false) end
    elseif cmd == "FORF" then
        EndGame(sender, "forfeit")
    end
end

-- The roll box in the game window: only the real command counts, "/roll 72" or "/roll 1-72".
-- Returns true if a roll was made, or false plus a reason.
function ns.TryRollCommand(text)
    text = strtrim(text or ""):lower()
    local n = tonumber(text:match("^/roll%s+(%d+)$") or text:match("^/roll%s+1%s*%-%s*(%d+)$"))
    Debug(("roll box: '%s' -> %s"):format(text, tostring(n)))
    if not ns.IsMyTurn() then return false, "turn" end
    if n ~= S.game.max then return false, "wrong" end
    RandomRoll(1, n)          -- Enter is a key press, so this counts as a player action
    return true
end

function ns.ResetStats()
    DB.stats = { wins = 0, losses = 0, goldWon = 0, goldLost = 0, streak = 0, bestStreak = 0, biggestWin = 0 }
    DB.opponents = {}
    DB.history = {}
    Print("Stats reset.")
    UI("RefreshStats")
end

---------------------------------------------------------------------------
-- Trades: when you trade someone you have a deathroll debt with, show the banner
-- (TradeUI.lua) and, when the trade completes, count the gold toward the debt.
-- S.trade = { partner, count (checkbox), give, get (copper), money, applied }
---------------------------------------------------------------------------

local function TradeGold()
    local give = GetPlayerTradeMoney and GetPlayerTradeMoney() or 0
    local get = GetTargetTradeMoney and GetTargetTradeMoney() or 0
    return give, get
end

local function ApplyTrade(t)
    if t.applied then return end
    t.applied = true
    if not t.count then return end
    local debt = ns.GetDebt(t.partner)
    local who = Short(t.partner)
    if debt > 0 and t.get > 0 then
        local credit = math.min(debt, t.get / 10000)
        AdjustDebt(t.partner, -credit)
        local left = ns.GetDebt(t.partner)
        Print(left > 0 and ("%s paid %sg. They still owe you %sg."):format(who, Num(math.floor(credit + 0.5)), Num(math.floor(left + 0.5)))
            or ("%s paid up. Debt settled!"):format(who))
    elseif debt < 0 and t.give > 0 then
        local credit = math.min(-debt, t.give / 10000)
        AdjustDebt(t.partner, credit)
        local left = ns.GetDebt(t.partner)
        Print(left < 0 and ("You paid %s %sg. You still owe %sg."):format(who, Num(math.floor(credit + 0.5)), Num(math.floor(-left + 0.5)))
            or ("You paid %s. Debt settled!"):format(who))
    end
end

local function OnTradeEvent(event, ...)
    if event == "TRADE_SHOW" then
        local partner = ns.UnitFullCharName("NPC")
        if partner and ns.GetDebt(partner) ~= 0 then
            S.trade = { partner = partner, count = true, give = 0, get = 0, money = GetMoney() }
            UI("ShowTrade", S.trade)
        else
            S.trade = nil
        end
        return
    end
    local t = S.trade
    if not t then return end

    if event == "TRADE_MONEY_CHANGED" or event == "TRADE_ACCEPT_UPDATE" then
        t.give, t.get = TradeGold()
        t.money = GetMoney()
        UI("RefreshTrade")
    elseif event == "UI_INFO_MESSAGE" then
        local _, msg = ...
        if msg and not IsSecret(msg) and ERR_TRADE_COMPLETE and msg == ERR_TRADE_COMPLETE then ApplyTrade(t) end
    elseif event == "TRADE_CLOSED" then
        UI("HideTrade")
        -- Backup check: if our gold changed by exactly the traded amounts, it went through.
        C_Timer.After(1, function()
            if not t.applied and (t.give > 0 or t.get > 0)
                and GetMoney() == t.money - t.give + t.get then
                ApplyTrade(t)
            end
            if S.trade == t then S.trade = nil end
        end)
    end
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

local function Help()
    Print("commands")
    print("   /dr (or /gup)  - with a player targeted: challenge them (choose your wager)")
    print("   /dr challenge First Last  - challenge someone who isn't targeted")
    print("   /dr watch [First Last]  - watch your target's (or that player's) game")
    print("   /dr ffa [roll]  - Free For All: anyone types 1 to join, everyone rolls, lowest pays highest the difference")
    print("   /dr open [gold]  - open challenge: the first player nearby to /roll 100 takes it (no add-on needed)")
    print("   On your turn, type /roll N in the window's box (or in chat) and press Enter.")
    print("   /dr forfeit   - give up / cancel your challenge")
    print("   /dr show      - reopen the game window")
    print("   /dr stats     - open/close the stats window")
    print("   /dr options   - settings (auto-focus, animation, minimap button, ...)")
    print("   /dr minimap   - show/hide the minimap button")
    print("   /dr version   - show your Deathroller version")
    print("   /dr debug     - show what the add-on sends, receives and reads (for troubleshooting)")
end

SLASH_GUPSDEATHROLLER1 = "/deathroll"
SLASH_GUPSDEATHROLLER2 = "/dr"
SLASH_GUPSDEATHROLLER3 = "/deathroller"
SLASH_GUPSDEATHROLLER4 = "/gup"          -- always free, in case another deathroll add-on also uses /dr
local OnSlash
SlashCmdList.GUPSDEATHROLLER = function(input)
    ns.WithKeyPress(OnSlash, input)      -- typed + Enter: emotes can go out at once
end
OnSlash = function(input)
    local args = {}
    for word in (input or ""):gmatch("%S+") do args[#args + 1] = word end
    local cmd = (args[1] or ""):lower()

    if cmd == "challenge" or cmd == "c" or cmd == "duel" then
        -- "/dr c Meudayr Darkpaw 20", "/dr c Meudayr Darkpaw", or "/dr c 20" with a target.
        -- Names have a space in Forever, so the gold (if any) is the last word.
        local words = { select(2, unpack(args)) }
        local wager = 0
        local last = words[#words] and tonumber((words[#words]:gsub("[gG]$", "")))
        if last then wager = last; words[#words] = nil end

        local target
        if #words > 0 then
            target = NormalizeTypedName(table.concat(words, " "))
        else
            target = TargetName()
        end
        if not target then Print("Target a player and type /dr, or use /dr challenge First Last."); return end
        ns.OpenChallenge(target, wager)
    elseif cmd == "watch" or cmd == "spectate" then
        local name = table.concat(args, " ", 2)
        ns.Watch(name ~= "" and NormalizeTypedName(name) or nil)
    elseif cmd == "unwatch" or cmd == "stopwatch" then
        ns.StopWatching()
    elseif cmd == "ffa" or cmd == "freeforall" then
        local n = tonumber(((args[2] or ""):gsub("[gG]$", "")))
        if n then ns.FFA_Start(n) else UI("ShowFFASetup") end
    elseif cmd == "open" then
        ns.OpenChallenge(nil, tonumber(((args[2] or ""):gsub("[gG]$", ""))))
    elseif cmd == "forfeit" or cmd == "ff" or cmd == "cancel" then
        if ns.FFA_IsActive() and not (S.game and S.game.state ~= "done") then ns.FFA_Cancel()
        else ns.Forfeit() end
    elseif cmd == "show" then
        if S.game then UI("Update") else Print("No deathroll in progress.") end
    elseif cmd == "options" or cmd == "config" or cmd == "settings" or cmd == "o" then
        UI("ToggleOptions")
    elseif cmd == "minimap" then
        ns.SetSetting("minimap", not ns.Setting("minimap"))
        Print("Minimap button " .. (ns.Setting("minimap") and "shown." or "hidden. /dr minimap brings it back."))
    elseif cmd == "version" or cmd == "v" then
        Print("version " .. ns.VERSION)
    elseif cmd == "debug" then
        DB.debug = not DB.debug
        Print("Debug messages " .. (DB.debug and "on." or "off."))
        Debug(("me = '%s', roll pattern = %s"):format(tostring(S.me), tostring(ROLL_PATTERN)))
        UI("OnSettingChanged", "debug", DB.debug)
    elseif cmd == "stats" then
        UI("ToggleStats")
    elseif cmd == "" then
        -- Main entry point: a game in progress comes first, then a targeted player
        -- (opens the wager window), otherwise the last game or your stats.
        local target = TargetName()
        if S.game and S.game.state ~= "done" then UI("Update")
        elseif target and not SameName(target, S.me) then ns.OpenChallenge(target)
        elseif S.game then UI("Update")
        else UI("ToggleStats") end
    else
        Help()
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("CHAT_MSG_SYSTEM")
events:RegisterEvent("CHAT_MSG_ADDON")
for _, e in ipairs({ "TRADE_SHOW", "TRADE_CLOSED", "TRADE_MONEY_CHANGED", "TRADE_ACCEPT_UPDATE", "UI_INFO_MESSAGE" }) do
    events:RegisterEvent(e)
end
-- typing "1" to join a Free For All (nearby: say/yell; group chat works too)
local JOIN_CHAT = { CHAT_MSG_SAY = true, CHAT_MSG_YELL = true, CHAT_MSG_PARTY = true,
    CHAT_MSG_PARTY_LEADER = true, CHAT_MSG_RAID = true, CHAT_MSG_RAID_LEADER = true }
for e in pairs(JOIN_CHAT) do events:RegisterEvent(e) end
for _, e in ipairs({ "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }) do
    pcall(events.RegisterEvent, events, e)          -- tells us when WoW refuses an emote
end

events:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= ADDON_NAME then return end
        DoctorGupsDeathrollerDB = DoctorGupsDeathrollerDB or {}
        DB = DoctorGupsDeathrollerDB
        DB.stats = DB.stats or { wins = 0, losses = 0, goldWon = 0, goldLost = 0 }
        DB.stats.streak = DB.stats.streak or 0
        DB.stats.bestStreak = DB.stats.bestStreak or 0
        DB.stats.biggestWin = DB.stats.biggestWin or 0
        DB.opponents = DB.opponents or {}
        DB.history = DB.history or {}
        DB.settings = DB.settings or {}
        DB.debts = DB.debts or {}
        local meta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
        ns.VERSION = meta and meta(ADDON_NAME, "Version") or "?"

    elseif event == "PLAYER_LOGIN" then
        S.me = UnitFullCharName("player")
        ROLL_PATTERN = BuildRollPattern()
        C_ChatInfo.RegisterAddonMessagePrefix(ns.PREFIX)
        UI("Init")
        UI("InitMinimap")
        UI("InitOptions")

    elseif event == "CHAT_MSG_SYSTEM" then
        local msg = ...
        if probe and probe.status == "checking" and not IsSecret(msg) and IsNotFound(msg, probe.target) then
            probe.status = "offline"
            UI("ProbeUpdated", probe)
        end
        if ROLL_PATTERN and not IsSecret(msg) and ns.FFA_IsActive
            and (ns.FFA_IsActive() or ns.FFA_IsPlaying()) then
            local who, roll, lo, hi = ParseRoll(msg)
            if who then
                if ns.FFA_IsActive() then ns.FFA_OnRoll(who, roll, lo, hi) end
                if SameName(who, S.me) then ns.FFA_OnMyRoll(roll, lo, hi) end
            end
        end
        if not S.game or not ROLL_PATTERN then return end
        if IsSecret(msg) then Debug("system message is a secret value; can't read it"); return end
        local who, roll, lo, hi = ParseRoll(msg)
        Debug(("system: %s  ->  %s"):format(msg, who and ("%s %d (%d-%d)"):format(who, roll, lo, hi) or "not a roll"))
        if who then HandleRoll(who, roll, lo, hi, true, msg) end

    elseif JOIN_CHAT[event] then
        local msg, author = ...
        if ns.FFA_OnChat then ns.FFA_OnChat(msg, author, event) end     -- "1" to join a Free For All

    elseif event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
        ns.OnActionBlocked(...)

    elseif event:find("^TRADE_") or event == "UI_INFO_MESSAGE" then
        OnTradeEvent(event, ...)

    elseif event == "CHAT_MSG_ADDON" then
        local prefix, text, channel, sender = ...
        if IsSecret(prefix) or prefix ~= ns.PREFIX or IsSecret(text) or IsSecret(sender) then return end
        Debug(("<- %s [%s] : %s"):format(tostring(sender), tostring(channel), tostring(text)))
        OnAddonMessage(text, sender)
    end
end)

-- Addon compartment (the add-ons button by the minimap): left-click stats, right-click options.
function DoctorGupsDeathroller_OnCompartmentClick(_, button)
    if button == "RightButton" then UI("ToggleOptions")
    elseif S.game then UI("Update")
    else UI("ToggleStats") end
end
