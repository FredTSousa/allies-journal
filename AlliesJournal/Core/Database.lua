local addon = AlliesJournal

-- Player list colors, each {r, g, b, a}: the window behind everything, the
-- darker panel behind the cards, and the card backgrounds by state.
addon.DEFAULT_BROWSER_COLORS = {
    window   = { 0.1647, 0.1490, 0.1098, 1 },
    list     = { 0, 0, 0, 0.45 },
    online   = { 0.4392, 0.3686, 0.1176, 0.046875 },
    selected = { 0.25, 0.50, 0.95, 0.55 },
    offline  = { 0.10, 0.10, 0.10, 0.25 },
}
addon.BROWSER_COLOR_LABELS = {
    { "window", "Window background" },
    { "list", "List panel behind the cards" },
    { "online", "Online player card" },
    { "selected", "Selected player card" },
    { "offline", "Offline / not recent card" },
}

-- Default text for the two tooltip templates (see RenderTooltipTemplate
-- below). Kept as the addon's own defaults so Options.lua's reset buttons
-- and Init.lua's first-run defaults both read from one place.
--
-- The world version leads with a blank line to visually separate our
-- content from Blizzard's own tooltip text (item/unit info) already above
-- it. The LFG version has no such content above it - we're usually the
-- FIRST thing GameTooltip shows for a row - so that same blank line would
-- just be unwanted empty space at the top, hence no leading blank here.
-- The first-version defaults, kept so a saved template that is still
-- exactly one of these (never edited) is upgraded to the current default.
addon.OLD_WORLD_TOOLTIP_TEMPLATE = table.concat({
    " ", "|cffffd100Reviewed ({count})|r", "Social: {social}", "{socialNote}", "Perf: {performance}", "{performanceNote}",
}, "\n")
addon.OLD_LFG_TOOLTIP_TEMPLATE = table.concat({
    "|cffffd100Reviewed ({count})|r", "{memberNote}", "Social: {social}", "{socialNote}", "Perf: {performance}", "{performanceNote}",
}, "\n")

-- Defaults from 0.1.x ("Reviewed"), for the same upgrade check.
addon.OLD_WORLD_TOOLTIP_TEMPLATE_2 = table.concat({
    " ", "{roleIcon}|cffffd100Reviewed ({count})|r  |cff808080{date}|r", "|cff808080{encounter}|r",
    "Social: {social}", "{socialNote}", "Perf: {performance}", "{performanceNote}",
}, "\n")
addon.OLD_LFG_TOOLTIP_TEMPLATE_2 = table.concat({
    "{roleIcon}|cffffd100Reviewed ({count})|r  |cff808080{date}|r", "{memberNote}",
    "Social: {social}", "{socialNote}", "Perf: {performance}", "{performanceNote}",
}, "\n")

-- Defaults from 0.2.0 (before simple notes), for the same upgrade check.
addon.OLD_WORLD_TOOLTIP_TEMPLATE_3 = table.concat({
    " ", "{roleIcon}|cffffd100Journal ({count})|r  |cff808080{date}|r", "|cff808080{encounter}|r",
    "Social: {social}", "{socialNote}", "Perf: {performance}", "{performanceNote}",
}, "\n")
addon.OLD_LFG_TOOLTIP_TEMPLATE_3 = table.concat({
    "{roleIcon}|cffffd100Journal ({count})|r  |cff808080{date}|r", "{memberNote}",
    "Social: {social}", "{socialNote}", "Perf: {performance}", "{performanceNote}",
}, "\n")

addon.DEFAULT_WORLD_TOOLTIP_TEMPLATE = table.concat({
    " ",
    "{roleIcon}|cffffd100Journal ({count})|r  |cff808080{date}|r",
    "|cff808080{encounter}|r",
    "{socialLine}",
    "{socialNote}",
    "{performanceLine}",
    "{performanceNote}",
}, "\n")

addon.DEFAULT_LFG_TOOLTIP_TEMPLATE = table.concat({
    "{roleIcon}|cffffd100Journal ({count})|r  |cff808080{date}|r",
    -- Blank for the leader/poster (their name's already on the row);
    -- shows "Group member: X" when the reviewed match is someone ELSE
    -- already in the group, since that's not otherwise visible anywhere.
    "{memberNote}",
    "{socialLine}",
    "{socialNote}",
    "{performanceLine}",
    "{performanceNote}",
}, "\n")

-- "<time>-<random>", rolled again while `store` already has it. A whole
-- group's sessions are saved in the same second, and a repeated id would
-- silently overwrite one player's session with another's (and link both
-- players to it). Same for notes.
local function NewID(prefix, store)
    local id
    repeat
        id = string.format("%s%d-%05d", prefix, time(), math.random(0, 99999))
    until not store[id]
    return id
end

local function GenerateReviewID(reviews)
    return NewID("", reviews)
end

-- The ruleset name AceDB-3.0 uses in place of a realm on clients where
-- character names are unique across the whole region (Forever), or nil.
local function RulesetRealm()
    local ok, label = pcall(function()
        if not (RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled()) then return nil end
        local rules = Enum.GameRule
        local function Active(rule) return rule ~= nil and C_GameRules.IsGameRuleActive(rule) end
        if Active(rules.HardcoreRuleset) then return "Hardcore" end
        if Active(rules.RPRuleset) then return "RP" end
        if Active(rules.PvPRuleset) then return "PvP" end
        return "PvE"
    end)
    return ok and label or nil
end

-- The realm most of the journal's players are saved under, or nil.
local function MostSavedRealm(players)
    local counts, best = {}, nil
    for nameRealm in pairs(players or {}) do
        local realm = type(nameRealm) == "string" and nameRealm:match("%-(.+)$")
        if realm then
            counts[realm] = (counts[realm] or 0) + 1
            if not best or counts[realm] > counts[best] then best = realm end
        end
    end
    return best
end

-- The realm part of every "Name-Realm" the journal saves. Since a client
-- update on 2026-11-21, GetRealmName() returns "" on Forever (its character
-- names are unique across the region, so it has no realm names), and the
-- journal saved everyone met from then on as "Name-": a second entry for
-- anyone already in it. So the last realm name the game did report is kept
-- (g.realmName) and used while it reports none. A journal that never kept
-- one takes the realm most of its players are saved under, and failing
-- that the ruleset name, as AceDB-3.0 does ("PvE").
function addon:GetMyRealm()
    local realm = GetRealmName()
    local g = self.db and self.db.global
    if type(realm) == "string" and realm ~= "" then
        if g then g.realmName = realm end
        return realm
    end
    if not g then return RulesetRealm() or "" end
    if type(g.realmName) ~= "string" or g.realmName == "" then
        -- Looked for once a session: this runs on every tooltip and nameplate.
        if self.noRealmFound then return "" end
        g.realmName = MostSavedRealm(g.players) or RulesetRealm()
        if not g.realmName then self.noRealmFound = true; return "" end
    end
    return g.realmName
end

-- "Name-Realm" for any unit token. On this client's classless character
-- system, UnitName(unit) behaves inconsistently between "player" and any
-- other unit: for "player" it returns the full two-part name ("First
-- Last") combined in the first value, with the real realm correctly in
-- the second. For every other unit, it splits the name across both
-- values instead ("First", "Last") and the real realm is never returned
-- at all - confirmed by reviews saving as "First-Last" (no realm) via
-- target instead of "First Last-Realm" like chat-based capture produces.
-- Since a genuine realm name should equal your own for anyone groupable
-- with you, treat any second value that DOESN'T match your own realm as
-- part of the display name (the surname) rather than a realm, and always
-- supply your realm ourselves (GetMyRealm, which has a stand-in while
-- Forever reports no realm name).
--
-- Both values can be "secret" on this client. They can't be compared here
-- or used as a table key by any caller, so a hidden name counts as no name.
function addon:GetFullName(unit)
    local name, realm = UnitName(unit)
    if not name then return nil end
    if issecretvalue and (issecretvalue(name) or issecretvalue(realm)) then return nil end

    local myRealm = self:GetMyRealm()
    if realm and realm ~= "" and realm ~= myRealm then
        name = name .. " " .. realm
    end

    return name .. "-" .. myRealm
end

-- UnitGUID for another unit. The GUID can be "secret" on this client, and
-- then it can't be compared or used as a table key, so it counts as no GUID.
function addon:GetUnitGUID(unit)
    local guid = UnitGUID(unit)
    if guid and issecretvalue and issecretvalue(guid) then return nil end
    return guid
end

function addon:GetPlayerName()
    return self:GetFullName("player")
end

-- Same "Name-Realm" normalization as GetFullName, but for a plain name
-- string (as returned by CHAT_MSG_* events) rather than a unit token. A
-- blank realm ("Name-") gets yours too.
function addon:NormalizeChatSender(name)
    if not name or name == "" then return nil end
    local short, realm = name:match("^([^-]*)%-?(.*)$")
    if short and short ~= "" and realm == "" then
        name = short .. "-" .. self:GetMyRealm()
    end
    return name
end

function addon:GetShortName(nameRealm)
    return nameRealm and nameRealm:match("^[^-]+") or nameRealm
end

-- Screenshot names (developer tool, /aj fakenames). While on, every name
-- the addon draws itself is swapped for a made-up one, so screenshots of a
-- real journal don't show real players. Display only: nothing saved
-- changes, and whisper, invite, /who, search and matching keep using the
-- real name through GetShortName. Names the game draws (nameplates, unit
-- frames, chat senders, Group Finder leaders) are out of reach.
--
-- The made-up name is worked out from the real one, so a person gets the
-- same name in every window and across a /reload. It is off after a
-- /reload on purpose, so it can't be left on by accident.
local FAKE_FIRST = {
    "Alder", "Bram", "Cael", "Dara", "Edda", "Fenn", "Gale", "Hale", "Iri", "Joss",
    "Kell", "Lune", "Mira", "Nix", "Orin", "Pell", "Quill", "Rook", "Sable", "Tarn",
    "Ula", "Vane", "Wren", "Yara", "Zev", "Ash", "Brin", "Corra", "Dell", "Esk",
    "Fira", "Garr", "Holt", "Ilsa", "Jory", "Kip", "Lark", "Moss", "Nell", "Oda",
}
local FAKE_LAST = {
    "Ambervale", "Briarwood", "Coldwater", "Dunmore", "Emberfall", "Fairwind", "Greywatch", "Hollowell",
    "Ironbark", "Jadeleaf", "Kettleby", "Longstride", "Marrow", "Northgate", "Oakhollow", "Pinecrest",
    "Quickbrook", "Redfern", "Stonefield", "Thistledown", "Underhill", "Vintner", "Westmere", "Yarrow",
    "Ashdown", "Blackmoor", "Copperpot", "Deepwell", "Eastcliff", "Foxglove", "Goldmere", "Highfen",
    "Ivywood", "Kestrel", "Lowmarsh", "Millrace", "Nettle", "Oldbridge", "Peatmoss", "Rushford",
}
local FAKE_GUILDS = {
    "Lantern Watch", "The Long Road", "Hearthside", "Second Wind", "Quiet Company", "Off the Map",
    "Borrowed Time", "The Late Shift", "Campfire Tales", "Loose Change", "Fair Weather", "Odd Hours",
}
local fakeByKey, fakeTaken = {}, {}

local function NameHash(text)
    local h = 5381
    for i = 1, #text do h = (h * 33 + text:byte(i)) % 2147483647 end
    return h
end

local function FakeNameFor(shortName)
    local key = shortName:lower()
    local fake = fakeByKey[key]
    if fake then return fake end
    local h, firsts, lasts = NameHash(key), #FAKE_FIRST, #FAKE_LAST
    -- Two people can land on the same made-up name; step on until a free
    -- one turns up.
    for try = 0, firsts * lasts - 1 do
        local index = h + try
        local candidate = FAKE_FIRST[index % firsts + 1] .. " " .. FAKE_LAST[math.floor(index / firsts) % lasts + 1]
        if not fakeTaken[candidate] then fake = candidate; break end
    end
    fake = fake or ("Player " .. h % 10000)
    fakeByKey[key], fakeTaken[fake] = fake, true
    return fake
end

function addon:IsFakeNames()
    return self.fakeNames and true or false
end

-- The short name to put on screen. Takes "Name-Realm" or a plain name
-- (the character names saved with sessions).
function addon:DisplayName(nameRealm)
    local short = self:GetShortName(nameRealm)
    if not self.fakeNames or type(short) ~= "string" or short == "" then return short end
    return FakeNameFor(short)
end

-- "Name-Realm" for on-screen text, realm part kept.
function addon:DisplayFullName(nameRealm)
    if not self.fakeNames or type(nameRealm) ~= "string" then return nameRealm end
    return self:DisplayName(nameRealm) .. (nameRealm:match("(%-.+)$") or "")
end

function addon:DisplayGuild(guild)
    if not self.fakeNames or type(guild) ~= "string" or guild == "" then return guild end
    return FAKE_GUILDS[NameHash(guild:lower()) % #FAKE_GUILDS + 1]
end

function addon:GetOrCreatePlayer(nameRealm)
    local players = self.db.global.players
    local record = players[nameRealm]
    if not record then
        record = {
            nameRealm = nameRealm,
            lastSeen = { zone = nil, date = nil },
            reviews = {},
            sessions = {},
        }
        players[nameRealm] = record
    else
        -- Migrates a player record saved before sessions existed - `or`
        -- fallback, not a reset, so nothing already there is touched.
        record.sessions = record.sessions or {}
    end
    return record
end

function addon:UpdateLastSeen(nameRealm, zone)
    local record = self:GetOrCreatePlayer(nameRealm)
    record.lastSeen.zone = zone
    record.lastSeen.date = time()
end

-- reviewData: { encounter, role, social, socialNote, performance,
-- performanceNote, dps, hps, groupMaxDps, groupMaxHps, chat, zone }
-- dps/hps are the compact aggregate computed
-- from whichever fights the user selected in the review prompt (see
-- ReviewCapture:AggregateFights) - flat fields, not a meterSnapshot
-- sub-object, matching a session's shape. groupMaxDps/groupMaxHps are the
-- duration-weighted top performer's numbers across those same fights, so
-- dps/hps can be shown relative to the group ("73% of group's best")
-- instead of as a bare, context-free number. chat is kept ONLY on
-- reviews, never on plain sessions - it's the one place long-term chat
-- storage is worth its size, since a review is the thing actually worth
-- having context for later.
function addon:AddReview(nameRealm, reviewData)
    local record = self:GetOrCreatePlayer(nameRealm)
    local id = GenerateReviewID(self.db.global.reviews)

    local review = {
        id = id,
        author = self:GetPlayerName(),
        date = time(),
        encounter = reviewData.encounter,
        role = reviewData.role,
        social = reviewData.social,
        socialNote = reviewData.socialNote or "",
        performance = reviewData.performance,
        performanceNote = reviewData.performanceNote or "",
        -- "simple" (one question) or nil/"detailed" (Social + Performance).
        mode = reviewData.mode,
        dps = reviewData.dps,
        hps = reviewData.hps,
        groupMaxDps = reviewData.groupMaxDps,
        groupMaxHps = reviewData.groupMaxHps,
        groupTotalDps = reviewData.groupTotalDps,
        groupTotalHps = reviewData.groupTotalHps,
        fightsIncluded = reviewData.fightsIncluded or 0,  -- how many fights the user kept checked in the selection UI
        chat = reviewData.chat or {},
        sessionIds = reviewData.sessionIds or {},  -- sessions recorded with this player since their last review
        -- Written afterwards from the Runs window about one saved run.
        forRun = reviewData.forRun and true or nil,
        -- C_RecentAllies interactions (dungeon/raid/duel/etc. completions
        -- Blizzard already tracked) that fell inside this grouped session's
        -- window - see GetRecentAllyInteractionsInWindow.
        interactions = reviewData.interactions or {},
        warcraftLogsRef = "",  -- reserved, empty in v1
    }

    self.db.global.reviews[id] = review
    table.insert(record.reviews, id)

    if reviewData.zone then
        self:UpdateLastSeen(nameRealm, reviewData.zone)
    end

    return review
end

-- The words for the three levels of each question. The stored values stay
-- good / average / bad (colors, filters and pinning all key off them); only
-- what's shown differs: Social is "how was it to play with them", Performance
-- is "how did they play".
addon.RATING_WORDS = {
    social = { good = "Great to play with", average = "Fine", bad = "Not for me" },
    performance = { good = "Strong", average = "Solid", bad = "Struggled" },
    -- Simple notes ask a single question instead of both.
    simple = { good = "Great", average = "Fine", bad = "Not for me" },
}

function addon:RatingWord(axis, value)
    local words = self.RATING_WORDS[axis]
    return words and words[value] or tostring(value or "-")
end

-- Resolves a nameRealm to its real GUID via the C_RecentAllies cache, for
-- when no live unit was available at review time (/pr queuename, or the
-- right-click "Review Player" on a chat name you're not currently
-- grouped with) - SetRecentAllyPinned/SetRecentAllyNote need a GUID, and
-- without this fallback those reviews could never sync at all. Same
-- short-name match as Browser.lua's FindRecentAlly: our own nameRealm
-- strings don't reliably match Blizzard's fullCharacterName format on
-- Forever, but do match characterData.fullName. Only finds someone
-- who's already a recognized recent ally (at least one prior
-- interaction) - someone truly never encountered still can't be pinned,
-- since there's no GUID for them anywhere to find.
function addon:FindRecentAllyGUID(nameRealm)
    if not C_RecentAllies then return nil end
    local ok, list = pcall(C_RecentAllies.GetRecentAllies)
    if not ok or not list then return nil end

    local shortName = self:GetShortName(nameRealm)
    if not shortName then return nil end

    for _, allyData in ipairs(list) do
        local charData = allyData.characterData
        if charData and charData.fullName and charData.fullName:lower() == shortName:lower() then
            return charData.guid
        end
    end
    return nil
end

-- guid -> { review, name, quiet, attempts } for allies whose pin didn't
-- stick on the first try. Blizzard's Recent Allies only knows about
-- someone once its own interaction log has caught up (right after a
-- dungeon it often hasn't yet), and SetRecentAllyPinned silently does
-- nothing for a guid it doesn't know - so a successful-looking call proves
-- nothing. SyncRecentAlly checks IsRecentAllyPinned afterwards and retries
-- (on a timer, and whenever RECENT_ALLY_DATA_UPDATED fires for that guid).
addon.pendingRecentAllies = {}

function addon:IsRecentAllyPinned(guid)
    if not guid or not C_RecentAllies or not C_RecentAllies.IsRecentAllyPinned then return false end
    local ok, pinned = pcall(C_RecentAllies.IsRecentAllyPinned, guid)
    return (ok and pinned) and true or false
end

-- Friends can be missing from Recent Allies, so a pin that never sticks on
-- one isn't worth warning about. Their note is safe in the journal either way.
function addon:IsFriend(guid)
    if not guid then return false end
    if C_FriendList and C_FriendList.IsFriend then
        local ok, isFriend = pcall(C_FriendList.IsFriend, guid)
        if ok and isFriend then return true end
    end
    if C_BattleNet and C_BattleNet.GetAccountInfoByGUID then
        local ok, info = pcall(C_BattleNet.GetAccountInfoByGUID, guid)
        if ok and info then return true end
    end
    return false
end

local function ClassIDFromName(className)
    if not className or not GetNumClasses or not GetClassInfo then return nil end
    for i = 1, GetNumClasses() do
        local name, _, id = GetClassInfo(i)
        if name == className then return id or i end
    end
    return nil
end

-- Looks like a Recent Allies entry so the player list can treat both the same.
local function FriendEntry(level, className, online, afk, dnd, area)
    return {
        fromFriend = true,
        characterData = { level = (level and level > 0) and level or nil, classID = ClassIDFromName(className) },
        stateData = { isOnline = online and true or false, isAFK = afk, isDND = dnd, currentLocation = area },
    }
end

-- Friends aren't in Recent Allies, so nothing there tracks their status: it
-- comes from the friends list instead. Keyed by lowercase short name, because
-- journal entries are keyed by name. The legacy character list is off on
-- Forever (empty, confirmed in-game), which leaves Battle.net. That only
-- reports the character a friend is playing right now, so someone offline
-- just has no entry.
function addon:GetFriendStatuses()
    local statuses = {}
    pcall(function()
        for i = 1, C_FriendList.GetNumFriends() do
            local info = C_FriendList.GetFriendInfoByIndex(i)
            local short = info and self:GetShortName(info.name)
            if short then
                statuses[short:lower()] = FriendEntry(info.level, info.className, info.connected, info.afk, info.dnd, info.area)
            end
        end
    end)
    pcall(function()
        local numFriends = BNGetNumFriends()
        for i = 1, numFriends do
            for j = 1, C_BattleNet.GetFriendNumGameAccounts(i) do
                local game = C_BattleNet.GetFriendGameAccountInfo(i, j)
                local short = game and game.isOnline and game.clientProgram == BNET_CLIENT_WOW
                    and game.wowProjectID == WOW_PROJECT_ID and self:GetShortName(game.characterName)
                if short then
                    statuses[short:lower()] = FriendEntry(game.characterLevel, game.className, true, game.isGameAFK, game.isGameBusy, game.areaName)
                end
            end
        end
    end)
    return statuses
end

-- A Battle.net account's key in g.friendCharacters: a hash of its BattleTag,
-- so no BattleTag is written to the saved file.
local function FriendAccountKey(battleTag)
    local h = 5381
    for i = 1, #battleTag do h = (h * 33 + battleTag:byte(i)) % 2147483647 end
    return "a" .. h
end

local function SameRealmName(a, b)
    if type(a) ~= "string" or type(b) ~= "string" or a == "" or b == "" then return false end
    return a:gsub("%s", ""):lower() == b:gsub("%s", ""):lower()
end

-- Whether a friend's character is one you could invite: on your server and
-- your faction. The realm ID decides when both sides report one, the realm
-- name otherwise (spaces and case ignored). A friend who reports no realm
-- or no faction doesn't count, as with a realm ID of 0 in the game's own
-- friends list. Forever's servers have names like "CAMWOW EU4 Realm 3 PvE".
function addon:IsOnMyServerAndFaction(realmID, realmName, faction)
    if type(faction) ~= "string" or faction ~= UnitFactionGroup("player") then return false end
    local myID = GetRealmID and GetRealmID()
    if type(realmID) == "number" and realmID > 0 and type(myID) == "number" and myID > 0 then
        return realmID == myID
    end
    return SameRealmName(realmName, self:GetMyRealm())
end

-- Every friend you could invite that the journal can put a character name
-- to, for "Show all my friends" in the journal list. Keyed by lowercase
-- short name: { name = character name, entry = FriendEntry }. The legacy
-- list names offline friends too, and only holds your own faction.
-- Battle.net only names the character a friend is playing right now, so the
-- last one seen on your server and faction is remembered per account (with
-- that server and faction) and stands in while they're offline or on
-- another character. Only friends still on the list come back. Also called
-- on friend events while the switch is on, to keep that memory current
-- with the journal closed (see Browser:OnEnable).
function addon:GetFriendCharacters()
    local friends = {}
    pcall(function()
        local myRealm = self:GetMyRealm()
        for i = 1, C_FriendList.GetNumFriends() do
            local info = C_FriendList.GetFriendInfoByIndex(i)
            local short = info and info.name and self:GetShortName(info.name)
            -- A name with "-Realm" is on another realm, unless it's yours.
            local realm = info and info.name and info.name:match("%-(.+)$")
            if short and short ~= "" and (not realm or SameRealmName(realm, myRealm)) then
                friends[short:lower()] = { name = info.name,
                    entry = FriendEntry(info.level, info.className, info.connected, info.afk, info.dnd, info.area) }
            end
        end
    end)
    pcall(function()
        local remembered = self.db.global.friendCharacters
        for i = 1, BNGetNumFriends() do
            local playing
            for j = 1, C_BattleNet.GetFriendNumGameAccounts(i) do
                local game = C_BattleNet.GetFriendGameAccountInfo(i, j)
                local short = game and game.isOnline and game.clientProgram == BNET_CLIENT_WOW
                    and game.wowProjectID == WOW_PROJECT_ID and self:GetShortName(game.characterName)
                local realmName = game and (game.realmName ~= "" and game.realmName or game.realmDisplayName)
                if short and short ~= "" and self:IsOnMyServerAndFaction(game.realmID, realmName, game.factionName) then
                    friends[short:lower()] = { name = short,
                        entry = FriendEntry(game.characterLevel, game.className, true, game.isGameAFK, game.isGameBusy, game.areaName) }
                    playing = playing or { name = short, level = game.characterLevel, className = game.className,
                        realmID = game.realmID, realmName = realmName, faction = game.factionName }
                end
            end
            local account = C_BattleNet.GetFriendAccountInfo(i)
            local tag = account and type(account.battleTag) == "string" and account.battleTag ~= "" and account.battleTag
            if tag then
                local key = FriendAccountKey(tag)
                local last = remembered[key]
                if playing then
                    playing.seen = time()
                    remembered[key] = playing
                elseif last and last.name and not friends[last.name:lower()]
                    and self:IsOnMyServerAndFaction(last.realmID, last.realmName, last.faction) then
                    friends[last.name:lower()] = { name = last.name, entry = FriendEntry(last.level, last.className, false) }
                end
            end
        end
    end)
    return friends
end

-- The actual pin + note calls, with no verification (see SyncRecentAlly).
function addon:ApplyRecentAlly(guid, review)
    local pinOk, pinErr = pcall(C_RecentAllies.SetRecentAllyPinned, guid, true)
    if self.recentAllyDebug then
        self:Print(string.format("[recentally debug] SetRecentAllyPinned(%s, true) ok=%s%s",
            tostring(guid), tostring(pinOk), (not pinOk) and (" err=" .. tostring(pinErr)) or ""))
    end

    local ok, canNote = pcall(C_RecentAllies.CanSetRecentAllyNote, guid)
    if self.recentAllyDebug then
        self:Print(string.format("[recentally debug] CanSetRecentAllyNote ok=%s canNote=%s", tostring(ok), tostring(canNote)))
    end
    if not ok or not canNote then return end

    local social = self:RatingWord("social", review.social)
    local performance = self:RatingWord("performance", review.performance)
    -- Confirmed in-game: this field is capped at 127 chars, so the tag +
    -- ratings prefix has to stay short to leave any room at all for the
    -- one thing actually worth reading here (the note itself). This is
    -- necessarily a compressed teaser, not the full review - the real
    -- review (with both notes, chat, fight data) always stays in our own
    -- SavedVariables record; Browser is still the source of truth.
    local note = (review.mode == "simple")
        and string.format("[AJ] %s", self:RatingWord("simple", review.social))
        or string.format("[AJ] %s, %s", social, performance)
    local extra = (review.performanceNote and review.performanceNote ~= "" and review.performanceNote)
        or (review.socialNote and review.socialNote ~= "" and review.socialNote) or nil
    if extra then
        note = note .. " - " .. extra
    end
    if #note > 127 then
        note = note:sub(1, 124) .. "..."
    end

    local noteOk, noteErr = pcall(C_RecentAllies.SetRecentAllyNote, guid, note)
    if self.recentAllyDebug then
        self:Print(string.format("[recentally debug] SetRecentAllyNote ok=%s%s note=%q",
            tostring(noteOk), (not noteOk) and (" err=" .. tostring(noteErr)) or "", note))
    end
end

-- Mirrors a review's rating onto Blizzard's own C_RecentAllies system
-- (pin + note) alongside our own SavedVariables record - NOT a
-- replacement for it. SavedVariables writes were unreliable on the beta
-- client for a while, and this Blizzard-owned cache has its OWN
-- expiration - confirmed 89 days on a pinned entry, not forever. Our own
-- stored review is the actual durable fallback: RosterTracker calls this
-- again with the stored review every time you re-group with someone
-- already reviewed (quiet), which pushes their 89-day clock back out, and
-- ReviewPrompt's Save() calls it once up front the same way.
--
-- Always verifies the pin afterwards (IsRecentAllyPinned) and tells you
-- the outcome in chat unless `quiet`; a pin that didn't stick is retried
-- for ~10 minutes rather than silently dropped. A fake/test guid or an
-- unsupported client just does nothing.
-- Whether a review should be mirrored to Recent Allies at all. A review
-- with a "bad" rating is only pinned when the player has turned that on in
-- /pr options (default off); every pinning path goes through here, so they
-- all follow the one setting.
function addon:ShouldPinReview(review)
    if not review then return false end
    if review.social == "bad" or review.performance == "bad" then
        return self.db.global.settings.recentAllies.pinBad and true or false
    end
    return true
end

function addon:SyncRecentAlly(guid, review, nameRealm, quiet)
    if not self:ShouldPinReview(review) then
        if not quiet then
            self:Print((self:DisplayName(nameRealm) or "Player") .. " is marked 'Not for me' or 'Struggled', so they aren't pinned in Recent Allies (change this in /aj options).")
        end
        return false
    end
    if not guid then
        if self.recentAllyDebug then self:Print("[recentally debug] sync skipped: no guid for this review.") end
        return
    end
    if not C_RecentAllies then
        if self.recentAllyDebug then self:Print("[recentally debug] sync skipped: C_RecentAllies doesn't exist on this client.") end
        return
    end

    local ok, supported = pcall(C_RecentAllies.IsSystemSupported)
    if not ok or not supported then
        if self.recentAllyDebug then
            self:Print(string.format("[recentally debug] sync skipped: IsSystemSupported ok=%s supported=%s", tostring(ok), tostring(supported)))
        end
        return
    end

    local name = self:DisplayName(nameRealm) or "player"
    -- Copied: callers pass a live form table that gets replaced later.
    local snapshot = {
        social = review.social, performance = review.performance, mode = review.mode,
        socialNote = review.socialNote, performanceNote = review.performanceNote,
    }

    self:ApplyRecentAlly(guid, snapshot)
    if self:IsRecentAllyPinned(guid) then
        self.pendingRecentAllies[guid] = nil
        if not quiet then self:Print(name .. " pinned in Recent Allies.") end
        return true
    end

    -- Already waiting on retries for this guid - just refresh what they'll apply.
    if self.pendingRecentAllies[guid] then
        self.pendingRecentAllies[guid].review = snapshot
        return false
    end

    -- Checked now as well as after the retries: Battle.net can only match a
    -- GUID while they're online, and they may have logged off by then.
    local entry = { review = snapshot, name = name, quiet = quiet, attempts = 0, isFriend = self:IsFriend(guid) }
    self.pendingRecentAllies[guid] = entry
    local delays = { 4, 20, 90, 400 }
    for i, delay in ipairs(delays) do
        -- Tied to this entry: if it's replaced by a newer sync for the same
        -- guid, these timers must not act on the newer one.
        C_Timer.After(delay, function() self:RetryRecentAlly(guid, i == #delays, entry) end)
    end
    return false
end

function addon:RetryRecentAlly(guid, isLast, onlyEntry)
    local pending = self.pendingRecentAllies[guid]
    if not pending or (onlyEntry and pending ~= onlyEntry) then return end
    pending.attempts = pending.attempts + 1

    self:ApplyRecentAlly(guid, pending.review)
    if self:IsRecentAllyPinned(guid) then
        self.pendingRecentAllies[guid] = nil
        if not pending.quiet then self:Print(pending.name .. " pinned in Recent Allies.") end
    elseif isLast then
        self.pendingRecentAllies[guid] = nil
        if not pending.quiet and not pending.isFriend and not self:IsFriend(guid) then
            self:Print(string.format("Couldn't pin %s in Recent Allies - Blizzard doesn't seem to know them yet, or the pin list may be full. /aj pinjournal tries again.", pending.name))
        end
    end
end

-- RECENT_ALLY_DATA_UPDATED(guid): Blizzard just learned something about
-- this ally, which is exactly when a pin that was ignored before can
-- start working. Capped so a pin that keeps failing can't loop through
-- its own update events.
function addon:OnRecentAllyUpdated(event, guid)
    local pending = guid and self.pendingRecentAllies[guid]
    if pending and pending.attempts < 8 then
        self:RetryRecentAlly(guid, false)
    end
end

-- Every C_RecentAllies interaction with this guid that happened between
-- sinceTime and now - the actual grouped session window (RosterTracker's
-- groupedSince), not a guess at the single "closest" interaction to some
-- point in time. RecentAllyInteraction has no ID to link against, only a
-- timestamp, so "everything Blizzard logged while we were actually
-- grouped together" is the natural boundary. Returns {} (never nil) on
-- any failure - a fake/test guid, the API missing, or nothing in range
-- are all the same "nothing to show" case to callers.
function addon:GetRecentAllyInteractionsInWindow(guid, sinceTime)
    if not guid or not sinceTime or not C_RecentAllies then return {} end

    local ok, allyData = pcall(C_RecentAllies.GetRecentAllyByGUID, guid)
    if not ok or not allyData or not allyData.interactionData then return {} end

    local interactions = allyData.interactionData.interactions
    if not interactions then return {} end

    local now = time()
    local inWindow = {}
    for _, interaction in ipairs(interactions) do
        local ts = interaction.timestamp
        if ts and ts >= sinceTime and ts <= now then
            local ctx = interaction.contextData or {}
            table.insert(inWindow, {
                description = interaction.description, timestamp = ts, type = interaction.type,
                locationName = ctx.locationName, difficultyID = ctx.activityDifficultyID,
                difficultyLevel = ctx.activityDifficultyLevel, itemID = ctx.itemID,
            })
        end
    end
    table.sort(inWindow, function(a, b) return a.timestamp < b.timestamp end)
    return inWindow
end

-- Whether a place name (a Recent Allies currentLocation, a Battle.net
-- friend's areaName, a /who area) is a dungeon or raid, so the journal can
-- show who is busy in one. Nothing reports that directly for other
-- players, only the place's name, so it's matched against names:
--  * the classic dungeons and raids, as the English client names them
--    (inside, the zone and instance names can differ, so both are listed),
--    plus Forever's own that were seen before the lists below caught them;
--  * every dungeon and raid in the game's Dungeon Finder data, which is how
--    Forever's new dungeons (Blackrook Hold) are known before you go in;
--  * every place your own sessions were recorded in a dungeon (session.
--    dungeon), which covers Forever's own instances such as Alcaz Prison;
--  * every dungeon or raid you have walked into (LearnDungeonPlace, called
--    on zoning), kept in AlliesJournalDB.instanceNames.
-- /aj dungeons [place] says what each source found (developer tools).
local KNOWN_DUNGEON_PLACES = {
    "Ragefire Chasm", "Wailing Caverns", "The Wailing Caverns", "Deadmines", "The Deadmines",
    "Shadowfang Keep", "Blackfathom Deeps", "The Stockade", "Stormwind Stockade", "Gnomeregan",
    "Razorfen Kraul", "Razorfen Downs", "Scarlet Monastery", "Uldaman", "Zul'Farrak", "Maraudon",
    "Sunken Temple", "The Temple of Atal'Hakkar", "Blackrock Depths", "Blackrock Spire",
    "Lower Blackrock Spire", "Upper Blackrock Spire", "Dire Maul", "Scholomance", "Stratholme",
    "Alcaz Prison", "Blackrook Hold",
    "Molten Core", "Onyxia's Lair", "Blackwing Lair", "Zul'Gurub", "Ruins of Ahn'Qiraj",
    "Ahn'Qiraj Temple", "Temple of Ahn'Qiraj", "Naxxramas",
}

local function PlaceKey(place)
    if type(place) ~= "string" then return nil end
    local key = place:match("^%s*(.-)%s*$"):lower()
    return key ~= "" and key or nil
end

-- The dungeons and raids you have walked into. The first version of this
-- (dungeonNames) also saved the zone name read as you zoned in, which can
-- still be the zone outside at that moment (it saved Feralas for Dire
-- Maul), so that table is dropped rather than trusted.
local function LearnedInstanceNames()
    if not AlliesJournalDB then return {} end
    AlliesJournalDB.dungeonNames = nil
    AlliesJournalDB.instanceNames = AlliesJournalDB.instanceNames or {}
    return AlliesJournalDB.instanceNames
end

-- The Dungeon Finder's own list: single dungeons and raids only (not the
-- random queues, scenarios or holiday bosses). Static game data, but read
-- through pcall in case a client doesn't have it.
local LFG_TYPE_DUNGEON = TYPEID_DUNGEON or 1
local LFG_SUBTYPES = {
    [LFG_SUBTYPEID_DUNGEON or 1] = true, [LFG_SUBTYPEID_HEROIC or 2] = true,
    [LFG_SUBTYPEID_RAID or 3] = true, [LFG_SUBTYPEID_FLEXRAID or 5] = true,
}
local function AddFinderDungeons(add)
    if not GetLFGDungeonInfo then return end
    for id = 1, 4000 do
        local ok, name, typeID, subtypeID = pcall(GetLFGDungeonInfo, id)
        if ok and type(name) == "string" and typeID == LFG_TYPE_DUNGEON and LFG_SUBTYPES[subtypeID] then
            add(name, "Dungeon Finder")
        end
    end
end

-- [place key] = where the name came from. Built once; built again a
-- minute later if the Dungeon Finder had nothing yet, but only a few times:
-- on a client whose Dungeon Finder never has these dungeons, each rebuild is
-- 4000 lookups for nothing. Names learned since are added to it as you go
-- (LearnDungeonPlace).
local FINDER_TRIES = 3

function addon:DungeonPlaces()
    local cached = self.dungeonPlaces
    if cached and (cached.finderCount > 0 or cached.tries >= FINDER_TRIES or GetTime() - cached.builtAt < 60) then
        return cached.places
    end
    local tries = (cached and cached.tries or 0) + 1
    local places, finderCount = {}, 0
    local function Add(name, source)
        local key = PlaceKey(name)
        if key and key ~= "unknown" and key ~= "manual" and not places[key] then
            places[key] = source
            if source == "Dungeon Finder" then finderCount = finderCount + 1 end
        end
    end
    -- The game's list first, so /aj dungeons shows what it really covers.
    pcall(AddFinderDungeons, Add)
    for _, name in ipairs(KNOWN_DUNGEON_PLACES) do Add(name, "built-in list") end
    for _, session in pairs(self.db.global.sessions or {}) do
        if session.dungeon then Add(session.zone, "your dungeon sessions") end
    end
    for name in pairs(LearnedInstanceNames()) do Add(name, "dungeons you went into") end
    self.dungeonPlaces = { places = places, finderCount = finderCount, builtAt = GetTime(), tries = tries }
    return places
end

-- Truthy (the source's name) when the place is a dungeon or raid.
function addon:IsDungeonPlace(place)
    local key = PlaceKey(place)
    return key and self:DungeonPlaces()[key] or false
end

-- Called while inside a dungeon or raid, with GetInstanceInfo's name.
function addon:LearnDungeonPlace(place)
    local key = PlaceKey(place)
    if not key or key == "unknown" or not AlliesJournalDB then return end
    LearnedInstanceNames()[place] = true
    local cached = self.dungeonPlaces
    if cached and not cached.places[key] then cached.places[key] = "dungeons you went into" end
end

-- /aj dungeons [place]: whether a place counts as a dungeon, or with no
-- place, everything each source found, in a window to copy from.
function addon:DescribeDungeonPlaces(place)
    self.dungeonPlaces = nil
    local places = self:DungeonPlaces()
    if place and place ~= "" then
        local source = places[PlaceKey(place) or ""]
        self:Print(source and (place .. " counts as a dungeon or raid (from " .. source .. ").")
            or (place .. " isn't known as a dungeon or raid, so players there aren't shown in blue."))
        return
    end
    local bySource, order, total = {}, {}, 0
    for key, source in pairs(places) do
        total = total + 1
        if not bySource[source] then
            bySource[source] = {}
            table.insert(order, source)
        end
        table.insert(bySource[source], key)
    end
    table.sort(order)
    local lines = {}
    for _, source in ipairs(order) do
        table.sort(bySource[source])
        table.insert(lines, string.format("%s (%d):", source, #bySource[source]))
        table.insert(lines, "  " .. table.concat(bySource[source], ", "))
        table.insert(lines, "")
    end
    self:Print(string.format("%d dungeon and raid names known (%d from the Dungeon Finder).",
        total, self.dungeonPlaces.finderCount))
    self:GetModule("Export"):ShowText("Dungeon and raid names", table.concat(lines, "\n"))
end

-- Your recorded outings, newest first. A "run" is one dungeon run, or one
-- stretch of playing together in the open world. Sessions saved since
-- 1.2.0 carry which one they belong to (session.run, see RosterTracker:
-- RunKey), so someone leaving midway stays in the same run. Older sessions
-- don't: those are put together when they were saved within 2 minutes of
-- each other in the same place, as before. Notes about a run are kept apart
-- under its id: its session.run key when the sessions have one, which stays
-- the same whichever sessions are later cleaned up or forgotten; otherwise
-- the time of its first session. Notes written before the run key was used
-- are found under that first-session id (legacyId) and moved when edited.
-- groupSize is the most other players seen in the group, when the sessions
-- recorded it.
function addon:GetRuns()
    local g = self.db.global
    local owner = {}
    for nameRealm, record in pairs(g.players) do
        for _, sessionId in ipairs(record.sessions or {}) do owner[sessionId] = nameRealm end
    end

    local items = {}
    for sessionId, session in pairs(g.sessions) do
        if session.date and owner[sessionId] then
            table.insert(items, { id = sessionId, session = session, nameRealm = owner[sessionId] })
        end
    end
    table.sort(items, function(a, b) return a.session.date < b.session.date end)

    local function NewRun(s, zone)
        return {
            id = "run" .. (s.run or s.date), legacyId = s.run and ("run" .. s.date) or nil,
            date = s.date, zone = zone, lastDate = s.date,
            members = {}, sessionIds = {}, groupedSeconds = 0, combatSeconds = 0,
            bosses = 0, wipes = 0, mobs = 0,
            -- [nameRealm] = { sessionId, ... }: that person's sessions in
            -- this run, so a note written from the Runs window links them.
            sessionsByMember = {},
        }
    end

    local runs, current, byKey = {}, nil, {}
    for _, item in ipairs(items) do
        local s = item.session
        local zone = s.zone or "Unknown"
        local run
        if s.run then
            run = byKey[s.run]
            if not run then
                run = NewRun(s, zone)
                byKey[s.run] = run
                table.insert(runs, run)
            end
        else
            if not (current and s.date - current.lastDate <= 120 and zone == current.zone) then
                current = NewRun(s, zone)
                table.insert(runs, current)
            end
            run = current
        end
        run.lastDate = s.date
        if s.groupSize then run.groupSize = math.max(run.groupSize or 0, s.groupSize) end
        table.insert(run.members, item.nameRealm)
        run.sessionIds[item.id] = true
        local own = run.sessionsByMember[item.nameRealm]
        if not own then
            own = {}
            run.sessionsByMember[item.nameRealm] = own
        end
        table.insert(own, item.id)
        run.groupedSeconds = math.max(run.groupedSeconds, s.groupedSeconds or 0)
        run.combatSeconds = math.max(run.combatSeconds, s.combatSeconds or 0)
        run.bosses = math.max(run.bosses, s.bosses or 0)
        run.wipes = math.max(run.wipes, s.wipes or 0)
        run.mobs = math.max(run.mobs, s.mobs or 0)
        run.dungeon = run.dungeon or s.dungeon
        -- Put back from the log (see RebuildRaidRuns): no time or numbers.
        run.rebuilt = run.rebuilt or s.rebuilt
    end

    local notes = g.runNotes or {}
    for _, run in ipairs(runs) do
        run.note = notes[run.id] or (run.legacyId and notes[run.legacyId]) or ""
    end
    table.sort(runs, function(a, b) return a.date > b.date end)
    return runs
end

-- legacyId (optional): where an older note on this run was kept, cleared so
-- the note lives only under runId from now on.
function addon:SetRunNote(runId, text, legacyId)
    local g = self.db.global
    g.runNotes = g.runNotes or {}
    text = strtrim(text or "")
    g.runNotes[runId] = text ~= "" and text or nil
    if legacyId and legacyId ~= runId then g.runNotes[legacyId] = nil end
end

function addon:DeleteReview(nameRealm, id)
    self.db.global.reviews[id] = nil

    local record = self.db.global.players[nameRealm]
    if not record then return end

    for i, existingID in ipairs(record.reviews) do
        if existingID == id then
            table.remove(record.reviews, i)
            break
        end
    end
end

-- changes: any subset of { role, social, socialNote, performance,
-- performanceNote } - mutates the existing review in place (same ID,
-- same position in the player's review list, same sessionIds/author/
-- date/encounter) rather than minting a new one via AddReview, so
-- editing a review from the Browser doesn't create a duplicate.
function addon:UpdateReview(id, changes)
    local review = self.db.global.reviews[id]
    if not review then return nil end
    for k, v in pairs(changes) do
        review[k] = v
    end
    return review
end

function addon:GetReview(id)
    return self.db.global.reviews[id]
end

function addon:GetReviewsForPlayer(nameRealm)
    local record = self.db.global.players[nameRealm]
    if not record then return {} end

    local reviews = {}
    for _, id in ipairs(record.reviews) do
        local review = self.db.global.reviews[id]
        if review then table.insert(reviews, review) end
    end
    table.sort(reviews, function(a, b) return a.date > b.date end)
    return reviews
end

-- The newest note on someone, or nil. Called from every busy path (each chat
-- line, unit frame and nameplate update, tooltip, Group Finder member), so it
-- just walks the player's few note ids for the newest date: no new table and
-- no sort, unlike GetReviewsForPlayer.
function addon:GetLatestReview(nameRealm)
    if not nameRealm then return nil end
    local record = self.db.global.players[nameRealm]
    if not record or not record.reviews then return nil end
    local reviews = self.db.global.reviews
    local latest, latestDate
    for _, id in ipairs(record.reviews) do
        local review = reviews[id]
        if review then
            local date = review.date or 0
            if not latest or date > latestDate then
                latest, latestDate = review, date
            end
        end
    end
    return latest
end

-- Reviewed players only - this is what LFGAnnotate's badge matching and
-- the world tooltip hook rely on, and badges should stay scoped to
-- players actually rated, not everyone ever grouped with.
function addon:GetAllPlayers()
    local list = {}
    for _, record in pairs(self.db.global.players) do
        if #record.reviews > 0 then
            table.insert(list, record)
        end
    end
    table.sort(list, function(a, b) return a.nameRealm < b.nameRealm end)
    return list
end

-- Every player with EITHER a review or a recorded session - what the
-- Browser's player-centric list is built from, since the point of session
-- history is remembering people never explicitly reviewed too.
function addon:GetAllKnownPlayers()
    local list = {}
    for _, record in pairs(self.db.global.players) do
        if #record.reviews > 0 or #record.sessions > 0 then
            table.insert(list, record)
        end
    end
    table.sort(list, function(a, b)
        local aDate = (a.lastSeen and a.lastSeen.date) or 0
        local bDate = (b.lastSeen and b.lastSeen.date) or 0
        return aDate > bDate
    end)
    return list
end

-- Search words that act as filters: class:priest role:healer guild:name
-- since:14 (seen in the last 14 days) fav:yes. Anything else is plain text.
local CLASS_ALIASES = {
    dk = "deathknight", ["death"] = "deathknight", dh = "demonhunter", lock = "warlock",
    pally = "paladin", sham = "shaman", dru = "druid", pri = "priest", war = "warrior",
}
local ROLE_ALIASES = { heal = "healer", healer = "healer", tank = "tank", dps = "dps", damage = "dps" }
local FILTER_KEYS = { class = true, role = true, guild = true, since = true, fav = true, favorite = true, tag = true }

function addon:GetPlayerRoles(nameRealm)
    local roles = {}
    local latest = self:GetLatestReview(nameRealm)
    if latest and latest.role then roles[latest.role] = true end
    for _, session in ipairs(self:GetSessionsForPlayer(nameRealm)) do
        if session.role then roles[session.role] = true end
    end
    return roles
end

-- Matches the name, the places you played together and everything you wrote
-- in your notes. Several words all have to match (in any order, anywhere),
-- so "funny healer" finds a note that says "funny" and one that says "healer".
-- classOf(record) may supply a class for players saved before classes were
-- stored (the browser passes one that asks Recent Allies). extra (optional)
-- is more records to search along with the journal's own: the stand-ins the
-- browser makes for friends with nothing in the journal.
function addon:SearchPlayers(query, classOf, extra)
    query = query and strtrim(query:lower()) or ""
    local words, filters = {}, {}
    for word in query:gmatch("%S+") do
        local key, value = word:match("^(%a+):(.+)$")
        if key and FILTER_KEYS[key] then
            table.insert(filters, { key = key, value = value })
        else
            table.insert(words, word)
        end
    end

    local candidates = self:GetAllKnownPlayers()
    for _, record in ipairs(extra or {}) do table.insert(candidates, record) end

    local list = {}
    for _, record in ipairs(candidates) do
        local matches = true
        for _, filter in ipairs(filters) do
            local key, value = filter.key, filter.value
            if key == "class" then
                local classFile = (record.class or (classOf and classOf(record)) or ""):lower()
                value = CLASS_ALIASES[value] or value
                matches = classFile:find(value, 1, true) ~= nil
            elseif key == "role" then
                matches = self:GetPlayerRoles(record.nameRealm)[ROLE_ALIASES[value] or value] == true
            elseif key == "guild" then
                matches = (record.guild or ""):lower():find(value, 1, true) ~= nil
            elseif key == "tag" then
                matches = false
                for tag in pairs(record.tags or {}) do
                    if tag:lower():find(value, 1, true) then matches = true break end
                end
            elseif key == "since" then
                local days = tonumber(value)
                matches = days ~= nil and ((record.lastSeen and record.lastSeen.date) or 0) >= time() - days * 86400
            else -- fav / favorite
                matches = (record.favorite and true or false) == (value ~= "no" and value ~= "false" and value ~= "0")
            end
            if not matches then break end
        end
        if matches and #words > 0 then
            local parts = { record.nameRealm:lower() }
            if record.class then table.insert(parts, record.class:lower()) end
            if record.guild then table.insert(parts, record.guild:lower()) end
            if record.nickname then table.insert(parts, record.nickname:lower()) end
            for tag in pairs(record.tags or {}) do table.insert(parts, tag:lower()) end
            local zone = record.lastSeen and record.lastSeen.zone
            if zone then table.insert(parts, zone:lower()) end
            for _, review in ipairs(self:GetReviewsForPlayer(record.nameRealm)) do
                table.insert(parts, (review.socialNote or ""):lower())
                table.insert(parts, (review.performanceNote or ""):lower())
                table.insert(parts, (review.encounter or ""):lower())
            end
            local haystack = table.concat(parts, "\n")
            for _, word in ipairs(words) do
                if not haystack:find(word, 1, true) then
                    matches = false
                    break
                end
            end
        end
        if matches then table.insert(list, record) end
    end
    return list
end

local function GenerateSessionID(sessions)
    return NewID("s", sessions)
end

-- sessionData: { zone, groupedSeconds, combatSeconds, dps, hps,
-- groupMaxDps, groupMaxHps } - deliberately
-- compact, one flat record per session with no chat and no per-fight
-- breakdown (that detail only exists transiently in ReviewCapture.fights
-- while still grouped, and only survives long-term if a review gets
-- written - see AddReview). groupMaxDps/groupMaxHps are the duration-
-- weighted top performer's numbers, same as on a review, so a session's
-- dps/hps can also be read relative to the group instead of as a bare
-- number. A session records that you played WITH this player for a
-- meaningful stretch, independent of whether a review ever gets written -
-- see RosterTracker's session-eligibility gate for when this gets called.
function addon:AddSession(nameRealm, sessionData)
    local record = self:GetOrCreatePlayer(nameRealm)
    local id = GenerateSessionID(self.db.global.sessions)

    local session = {
        id = id,
        date = time(),
        zone = sessionData.zone,
        groupedSeconds = sessionData.groupedSeconds or 0,
        combatSeconds = sessionData.combatSeconds or 0,
        dps = sessionData.dps,
        hps = sessionData.hps,
        groupMaxDps = sessionData.groupMaxDps,
        groupMaxHps = sessionData.groupMaxHps,
        groupTotalDps = sessionData.groupTotalDps,
        groupTotalHps = sessionData.groupTotalHps,
        -- What happened while grouped; small numbers, left out when zero.
        role = sessionData.role,
        character = sessionData.character,
        dungeon = sessionData.dungeon and true or nil,
        -- Which run/outing it belongs to and how many others were in the
        -- group (see RosterTracker:RunKey); missing on older sessions.
        run = sessionData.run,
        groupSize = sessionData.groupSize,
        bosses = (sessionData.bosses or 0) > 0 and sessionData.bosses or nil,
        quests = (sessionData.quests or 0) > 0 and sessionData.quests or nil,
        mobs = (sessionData.mobs or 0) > 0 and sessionData.mobs or nil,
        wipes = (sessionData.wipes or 0) > 0 and sessionData.wipes or nil,
    }

    self.db.global.sessions[id] = session
    table.insert(record.sessions, id)
    self:UpdateLastSeen(nameRealm, sessionData.zone)

    -- Who they are (latest seen) and how you met (set once, the first time).
    local info = sessionData.info
    if info then
        if info.class then record.class = info.class end
        if info.race then record.race = info.race end
        if info.level then record.level = info.level end
        if info.guild then record.guild = info.guild end
    end
    if not record.met then
        record.met = { date = sessionData.since or time(), zone = sessionData.zone, level = info and info.level or nil,
            character = sessionData.character }
    end

    return session
end

-- Adds a session's numbers to the totals kept on the player before it is
-- deleted, so "Together so far" stays right after a clean-up.
function addon:ArchiveSession(record, session)
    local archive = record.archive
    if not archive then archive = {}; record.archive = archive end
    archive.sessions = (archive.sessions or 0) + 1
    archive.seconds = (archive.seconds or 0) + (session.groupedSeconds or 0)
    if session.dungeon then archive.dungeons = (archive.dungeons or 0) + 1 end
    archive.bosses = (archive.bosses or 0) + (session.bosses or 0)
    archive.quests = (archive.quests or 0) + (session.quests or 0)
    archive.mobs = (archive.mobs or 0) + (session.mobs or 0)
    if session.role then
        archive.roles = archive.roles or {}
        archive.roles[session.role] = (archive.roles[session.role] or 0) + 1
    end
    if session.date then
        archive.first = archive.first and math.min(archive.first, session.date) or session.date
        archive.last = archive.last and math.max(archive.last, session.date) or session.date
    end
end

-- Until December 2026 a raid recorded no sessions, so a raid run (Upper
-- Blackrock Spire, which is run with a raid group) never showed on the Runs
-- list. All that's left of those runs is the "/aj why" log (AlliesJournalDB.
-- promptLog, kept for 7 days): when each person left, skipped with "it was a
-- raid". This puts them back once, as sessions marked rebuilt: who was there
-- and when they left. Time together, fights and numbers were never saved, so
-- they stay empty rather than guessed. People who left within 30 minutes of
-- the one before count as the same run. The place comes from Blizzard's
-- Recent Allies (the place of their last interaction before they left), when
-- it still has them. Returns how many runs and people were put back, or nil
-- when it's waiting for Recent Allies to load.
local OLD_RAID_SKIP = "it was a raid - raids never open the note window"
local REBUILD_GAP = 30 * 60

-- Where Recent Allies last saw this person between from and to, or nil.
local function RecentAllyPlace(guid, from, to)
    if not guid or not (C_RecentAllies and C_RecentAllies.GetRecentAllyByGUID) then return nil end
    local ok, ally = pcall(C_RecentAllies.GetRecentAllyByGUID, guid)
    local list = ok and ally and ally.interactionData and ally.interactionData.interactions
    local place, latest
    for _, interaction in ipairs(list or {}) do
        local t = interaction.timestamp
        local name = interaction.contextData and interaction.contextData.locationName
        local readable = type(t) == "number" and type(name) == "string" and name ~= ""
            and not (issecretvalue and (issecretvalue(t) or issecretvalue(name)))
        if readable and t >= from and t <= to and (not latest or t > latest) then
            place, latest = name, t
        end
    end
    return place
end

function addon:RebuildRaidRuns()
    local db = AlliesJournalDB
    if not db or db.raidRunsRebuilt then return 0, 0 end
    if C_RecentAllies and C_RecentAllies.IsRecentAllyDataReady then
        local ok, ready = pcall(C_RecentAllies.IsRecentAllyDataReady)
        if ok and not ready then return nil end
    end
    db.raidRunsRebuilt = true

    -- Every departure, with the person's log entry before it (where to
    -- start looking in Recent Allies). Leaving the dungeon and then the
    -- group a moment later is one departure.
    local departures = {}
    for nameRealm, entries in pairs(db.promptLog or {}) do
        if type(entries) == "table" then
            local previous, lastKept = nil, nil
            for _, entry in ipairs(entries) do
                local at = type(entry) == "table" and entry.at
                if type(at) == "number" then
                    if entry.detail == OLD_RAID_SKIP and not (lastKept and at - lastKept <= REBUILD_GAP) then
                        lastKept = at
                        table.insert(departures, { nameRealm = nameRealm, at = at, from = previous or (at - 6 * 3600) })
                    end
                    previous = at
                end
            end
        end
    end
    if #departures == 0 then return 0, 0 end
    table.sort(departures, function(a, b) return a.at < b.at end)

    local runs, run = {}, nil
    for _, d in ipairs(departures) do
        if not run or d.at - run.last > REBUILD_GAP then
            run = { first = d.at, last = d.at, people = {}, seen = {}, votes = {} }
            table.insert(runs, run)
        end
        run.last = d.at
        if not run.seen[d.nameRealm] then
            run.seen[d.nameRealm] = true
            table.insert(run.people, d)
            d.guid = self:FindRecentAllyGUID(d.nameRealm)
            local place = RecentAllyPlace(d.guid, d.from, d.at + 600)
            if place then run.votes[place] = (run.votes[place] or 0) + 1 end
        end
    end

    local g = self.db.global
    local people = 0
    for _, r in ipairs(runs) do
        local place, most = nil, 0
        for name, count in pairs(r.votes) do
            if count > most then place, most = name, count end
        end
        place = place or "Raid"
        local dungeon = self:IsDungeonPlace(place) or nil
        for _, d in ipairs(r.people) do
            local record = self:GetOrCreatePlayer(d.nameRealm)
            local id = GenerateSessionID(g.sessions)
            g.sessions[id] = {
                id = id, date = d.at, zone = place, groupedSeconds = 0, combatSeconds = 0,
                dungeon = dungeon, run = "r" .. r.first, groupSize = #r.people, rebuilt = true,
            }
            table.insert(record.sessions, id)
            people = people + 1
            record.lastSeen = record.lastSeen or {}
            if not (record.lastSeen.date and record.lastSeen.date >= d.at) then
                record.lastSeen.zone, record.lastSeen.date = place, d.at
            end
            if not record.met then record.met = { date = d.at, zone = place } end
            if not record.class and d.guid then
                local ok, _, classFile = pcall(GetPlayerInfoByGUID, d.guid)
                if ok and type(classFile) == "string" and not (issecretvalue and issecretvalue(classFile)) then
                    record.class = classFile
                end
            end
        end
    end
    return #runs, people
end

-- Totals for the "Together so far" lines: every recorded session plus the
-- totals kept from sessions that were cleaned up.
function addon:GetTogetherStats(nameRealm)
    local stats = { sessions = 0, seconds = 0, dungeons = 0, bosses = 0, quests = 0, mobs = 0, roles = {} }
    local record = self.db.global.players[nameRealm]
    if not record then return stats end
    local archive = record.archive
    if archive then
        stats.sessions = archive.sessions or 0
        stats.seconds = archive.seconds or 0
        stats.dungeons = archive.dungeons or 0
        stats.bosses = archive.bosses or 0
        stats.quests = archive.quests or 0
        stats.mobs = archive.mobs or 0
        stats.first, stats.last = archive.first, archive.last
        for role, count in pairs(archive.roles or {}) do stats.roles[role] = count end
    end
    for _, session in ipairs(self:GetSessionsForPlayer(nameRealm)) do
        stats.sessions = stats.sessions + 1
        stats.seconds = stats.seconds + (session.groupedSeconds or 0)
        if session.dungeon then stats.dungeons = stats.dungeons + 1 end
        stats.bosses = stats.bosses + (session.bosses or 0)
        stats.quests = stats.quests + (session.quests or 0)
        stats.mobs = stats.mobs + (session.mobs or 0)
        if session.role then stats.roles[session.role] = (stats.roles[session.role] or 0) + 1 end
        if session.date then
            stats.first = stats.first and math.min(stats.first, session.date) or session.date
            stats.last = stats.last and math.max(stats.last, session.date) or session.date
        end
    end
    return stats
end

-- Tags are private labels on a player. A short built-in list plus your own.
addon.PRESET_TAGS = { "Helpful", "Friendly", "Funny", "Patient", "Good teacher", "Quest buddy", "Run again", "Avoid" }

function addon:GetAllTags()
    local tags, seen = {}, {}
    for _, tag in ipairs(self.PRESET_TAGS) do tags[#tags + 1] = tag; seen[tag:lower()] = true end
    for _, tag in ipairs(self.db.global.settings.customTags or {}) do
        if not seen[tag:lower()] then tags[#tags + 1] = tag; seen[tag:lower()] = true end
    end
    return tags
end

-- Adds a tag of your own to the list; returns its final spelling, or nil.
function addon:AddCustomTag(text)
    text = strtrim(text or "")
    if text == "" then return nil end
    text = text:sub(1, 24)
    for _, tag in ipairs(self:GetAllTags()) do
        if tag:lower() == text:lower() then return tag end
    end
    local settings = self.db.global.settings
    settings.customTags = settings.customTags or {}
    table.insert(settings.customTags, text)
    return text
end

function addon:SetTag(nameRealm, tag, on)
    local record = self.db.global.players[nameRealm]
    if not record or not tag then return end
    record.tags = record.tags or {}
    record.tags[tag] = on and true or nil
    if next(record.tags) == nil then record.tags = nil end
end

-- "Helpful, Run again" (at most maxShown, then "+N"); "" when none or hidden.
function addon:GetTagText(record, maxShown)
    if self:IsStreamerMode() or not record or not record.tags then return "" end
    local list = {}
    for tag in pairs(record.tags) do list[#list + 1] = tag end
    table.sort(list)
    if #list == 0 then return "" end
    if maxShown and #list > maxShown then
        local extra = #list - maxShown
        for i = #list, maxShown + 1, -1 do list[i] = nil end
        return table.concat(list, ", ") .. " +" .. extra
    end
    return table.concat(list, ", ")
end

function addon:SetNickname(nameRealm, text)
    local record = self.db.global.players[nameRealm]
    if not record then return end
    text = strtrim(text or ""):sub(1, 30)
    record.nickname = text ~= "" and text or nil
end

function addon:IsStreamerMode()
    return self.db.global.settings.streamerMode and true or false
end

-- The two "what gets recorded" switches. Off means: that kind of data is
-- not captured, not written into new notes or sessions, and not shown
-- anywhere. What is already saved stays in the file untouched - only
-- DeleteSavedNumbers / DeleteSavedChat below ever remove it.
function addon:TracksDamage()
    local tracking = self.db.global.settings.tracking
    return not tracking or tracking.damage ~= false
end

function addon:TracksChat()
    local tracking = self.db.global.settings.tracking
    return not tracking or tracking.chat ~= false
end

local NUMBER_FIELDS = { "dps", "hps", "groupMaxDps", "groupMaxHps", "groupTotalDps", "groupTotalHps" }

-- Removes the damage and healing numbers from every saved note and
-- session, and from whatever is still held in memory for notes not yet
-- written. Grouped time, combat time and the notes themselves are kept.
-- Returns how many notes and sessions had numbers.
function addon:DeleteSavedNumbers()
    local count = 0
    local function Strip(entry)
        local had = false
        for _, field in ipairs(NUMBER_FIELDS) do
            if entry[field] ~= nil then had = true; entry[field] = nil end
        end
        if had then count = count + 1 end
    end
    for _, review in pairs(self.db.global.reviews) do Strip(review) end
    for _, session in pairs(self.db.global.sessions) do Strip(session) end
    self:GetModule("ReviewCapture"):StripAllNumbers()
    self:GetModule("Browser"):RefreshIfShown()
    return count
end

-- Removes the chat saved with every note, and the chat still held in
-- memory for notes not yet written. Returns how many notes had chat.
function addon:DeleteSavedChat()
    local count = 0
    for _, review in pairs(self.db.global.reviews) do
        if review.chat and #review.chat > 0 then count = count + 1 end
        review.chat = {}
    end
    self:GetModule("ChatLog").messages = {}
    for _, snap in pairs(self:GetModule("RosterTracker").recentDepartures) do
        snap.chat = {}
    end
    self:GetModule("Browser"):RefreshIfShown()
    -- The storage sizes in /aj options are worked out again next time.
    self.storageSizes = nil
    return count
end

-- Removes a player and everything kept about them: notes, sessions, tags, the
-- pin and note in Recent Allies. Run notes and other players are untouched.
function addon:ForgetPlayer(nameRealm)
    if AlliesJournalDB.askedAt then AlliesJournalDB.askedAt[nameRealm] = nil end
    local g = self.db.global
    local record = g.players[nameRealm]
    if not record then return false end
    local guid = self:FindRecentAllyGUID(nameRealm)
    for _, id in ipairs(record.reviews or {}) do g.reviews[id] = nil end
    for _, id in ipairs(record.sessions or {}) do g.sessions[id] = nil end
    g.players[nameRealm] = nil
    if guid and C_RecentAllies then
        pcall(C_RecentAllies.SetRecentAllyPinned, guid, false)
        pcall(C_RecentAllies.SetRecentAllyNote, guid, "")
    end
    return true
end

-- Folds player record `from` into `into`, for one person saved under two
-- names: notes, sessions, the Recent Allies log, trades, tags and the
-- cleaned-up totals all end up on `into`. What they're like now (level,
-- guild...) comes from whichever was seen last.
local function MergePlayerRecords(into, from, g)
    local fromNewer = ((from.lastSeen or {}).date or 0) > ((into.lastSeen or {}).date or 0)

    for _, key in ipairs({ "reviews", "sessions" }) do
        local list, have, store = into[key] or {}, {}, g[key]
        into[key] = list
        for _, id in ipairs(list) do have[id] = true end
        for _, id in ipairs(from[key] or {}) do
            if not have[id] then have[id] = true; table.insert(list, id) end
        end
        table.sort(list, function(a, b)
            return ((store[a] and store[a].date) or 0) < ((store[b] and store[b].date) or 0)
        end)
    end

    if from.allyLog then
        local log, seen = into.allyLog or {}, {}
        into.allyLog = log
        for _, entry in ipairs(log) do seen[(entry.t or 0) .. ":" .. (entry.d or "")] = true end
        for _, entry in ipairs(from.allyLog) do
            local key = (entry.t or 0) .. ":" .. (entry.d or "")
            if not seen[key] then seen[key] = true; table.insert(log, entry) end
        end
        -- Newest first, at most 60, as SnapshotRecentAllies keeps it.
        table.sort(log, function(a, b) return (a.t or 0) > (b.t or 0) end)
        while #log > 60 do table.remove(log) end
    end

    if fromNewer and from.lastSeen then into.lastSeen = from.lastSeen end
    if from.met and (not into.met or (from.met.date or 0) < (into.met.date or 0)) then into.met = from.met end
    for _, key in ipairs({ "level", "class", "race", "guild", "who" }) do
        if from[key] ~= nil and fromNewer then into[key] = from[key] end
    end
    if from.friend then into.friend = true end
    if from.favorite then into.favorite = true end
    if from.tags then
        into.tags = into.tags or {}
        for tag, on in pairs(from.tags) do if on then into.tags[tag] = true end end
    end
    if from.trades then
        local trades = into.trades or {}
        into.trades = trades
        trades.count = (trades.count or 0) + (from.trades.count or 0)
        trades.last = math.max(trades.last or 0, from.trades.last or 0)
    end
    if from.archive then
        local archive = into.archive or {}
        into.archive = archive
        for key, value in pairs(from.archive) do
            if key == "roles" and type(value) == "table" then
                archive.roles = archive.roles or {}
                for role, n in pairs(value) do archive.roles[role] = (archive.roles[role] or 0) + n end
            elseif key == "first" then
                archive.first = archive.first and math.min(archive.first, value) or value
            elseif key == "last" then
                archive.last = archive.last and math.max(archive.last, value) or value
            elseif type(value) == "number" then
                archive[key] = (archive[key] or 0) + value
            end
        end
    end
    -- Anything else (a nickname...) only fills a gap.
    for key, value in pairs(from) do
        if into[key] == nil and key ~= "nameRealm" then into[key] = value end
    end
end

-- Moves everything saved under "Name-" (a blank realm, from while Forever
-- reported no realm name and before GetMyRealm) to "Name-<your realm>",
-- merging it into the entry already there for anyone met before: the
-- duplicate cards in the journal. Also fixes the author of notes written
-- then and what the note window and Nearby keep per player. Runs on every
-- load and finds nothing once done. Returns moved, merged.
function addon:RepairBlankRealms()
    local realm = self:GetMyRealm()
    if realm == "" then return 0, 0 end
    local g = self.db.global

    local function Fixed(nameRealm)
        if type(nameRealm) == "string" and nameRealm:match("^[^-]+%-$") then return nameRealm .. realm end
    end
    -- Re-keys every blank-realm key of tbl, combining with an existing entry.
    local function Rekey(tbl, Combine)
        if type(tbl) ~= "table" then return 0, 0 end
        local blank, moved, merged = {}, 0, 0
        for key in pairs(tbl) do
            if Fixed(key) then table.insert(blank, key) end
        end
        for _, old in ipairs(blank) do
            local new, value = Fixed(old), tbl[old]
            tbl[old] = nil
            if tbl[new] ~= nil then
                tbl[new] = Combine(tbl[new], value, new)
                merged = merged + 1
            else
                tbl[new] = value
                moved = moved + 1
            end
        end
        return moved, merged
    end

    local moved, merged = Rekey(g.players, function(into, from)
        MergePlayerRecords(into, from, g)
        return into
    end)
    for nameRealm, record in pairs(g.players) do
        if type(record) == "table" and Fixed(record.nameRealm) then record.nameRealm = nameRealm end
    end
    for _, review in pairs(g.reviews) do
        local author = type(review) == "table" and Fixed(review.author)
        if author then review.author = author end
    end

    -- When the note window last asked about them: the later time.
    Rekey(AlliesJournalDB.askedAt, function(a, b)
        return (type(a) == "number" and type(b) == "number") and math.max(a, b) or a
    end)
    -- "/aj why": both lists, oldest first, at most 6 (as LogDecision keeps them).
    Rekey(AlliesJournalDB.promptLog, function(a, b)
        if type(a) ~= "table" or type(b) ~= "table" then return a end
        for _, entry in ipairs(b) do table.insert(a, entry) end
        table.sort(a, function(x, y) return (x.at or 0) < (y.at or 0) end)
        while #a > 6 do table.remove(a, 1) end
        return a
    end)
    -- Nearby: one entry covering both.
    Rekey(AlliesJournalDB.nearby, function(a, b)
        if type(a) ~= "table" or type(b) ~= "table" then return a end
        local newer = (b.last or 0) > (a.last or 0)
        a.first = math.min(a.first or b.first or 0, b.first or a.first or 0)
        a.count = (a.count or 0) + (b.count or 0)
        a.last = math.max(a.last or 0, b.last or 0)
        for _, key in ipairs({ "zone", "class", "level", "race" }) do
            if b[key] ~= nil and (newer or a[key] == nil) then a[key] = b[key] end
        end
        return a
    end)
    return moved, merged
end

-- Keeps what Blizzard's Recent Allies logged about people in the journal
-- (dungeons, raids, trades...), because that list forgets people after a
-- while. Adds new entries to the player's own record, capped at the newest 60.
function addon:SnapshotRecentAllies()
    if not C_RecentAllies then return 0 end
    local ok, list = pcall(C_RecentAllies.GetRecentAllies)
    if not ok or type(list) ~= "table" then return 0 end

    local byShort = {}
    for nameRealm in pairs(self.db.global.players) do
        local short = self:GetShortName(nameRealm)
        if short then byShort[short:lower()] = nameRealm end
    end

    local added = 0
    for _, ally in ipairs(list) do
        local char = ally.characterData
        local nameRealm = char and type(char.fullName) == "string" and byShort[char.fullName:lower()]
        local interactions = nameRealm and ally.interactionData and ally.interactionData.interactions
        if interactions then
            local record = self.db.global.players[nameRealm]
            local log = record.allyLog
            if not log then log = {}; record.allyLog = log end
            local seen = {}
            for _, entry in ipairs(log) do seen[(entry.t or 0) .. ":" .. (entry.d or "")] = true end
            for _, interaction in ipairs(interactions) do
                local t, d = interaction.timestamp, interaction.description
                local readable = type(t) == "number" and type(d) == "string"
                    and not (issecretvalue and (issecretvalue(t) or issecretvalue(d)))
                if readable then
                    local key = t .. ":" .. d
                    if not seen[key] then
                        seen[key] = true
                        table.insert(log, { t = t, d = d })
                        added = added + 1
                    end
                end
            end
            table.sort(log, function(a, b) return (a.t or 0) > (b.t or 0) end)
            while #log > 60 do table.remove(log) end
        end
    end
    return added
end

-- Demo people, to try the journal out and for screenshots. They are marked
-- (record.demo), left out of backups and removed when you log out.
local DEMO_PEOPLE = {
    { name = "Aria Brightwood", class = "PRIEST", race = "Human", role = "healer", social = "good", guild = "Lantern Watch",
      note = "Healed through everything and kept chat friendly.", zone = "The Deadmines", tags = { "Helpful", "Run again" },
      nickname = "the healer who saved us", favorite = true },
    { name = "Borin Ironvale", class = "WARRIOR", race = "Dwarf", role = "tank", social = "good",
      note = "Explained every boss, patiently.", zone = "Wailing Caverns", tags = { "Patient", "Good teacher" } },
    { name = "Cass Nightwhisper", class = "ROGUE", race = "Night Elf", role = "dps", social = "average",
      note = "Quiet, did their job.", zone = "Shadowfang Keep" },
    { name = "Dax Stormcaller", class = "SHAMAN", race = "Orc", role = "dps", social = "good",
      note = "Funny in chat.", zone = "Ragefire Chasm", tags = { "Funny" } },
    { name = "Elora Vance", class = "MAGE", race = "Gnome", role = "dps", social = "bad",
      note = "Pulled everything and left early.", zone = "The Barrens" },
    { name = "Finn Oakheart", class = "DRUID", race = "Night Elf", role = "dps", social = "good",
      note = "Quest buddy in Westfall.", zone = "Westfall", tags = { "Quest buddy" } },
}

function addon:HasDemo()
    for _, record in pairs(self.db.global.players) do
        if record.demo then return true end
    end
    return false
end

-- on = true adds the demo people (replacing any earlier ones); false removes them.
function addon:SetDemo(on)
    local g = self.db.global
    local old = {}
    for nameRealm, record in pairs(g.players) do
        if record.demo then old[#old + 1] = nameRealm end
    end
    for _, nameRealm in ipairs(old) do self:ForgetPlayer(nameRealm) end
    if on then
        local realm = self:GetMyRealm()
        local mine = self:GetShortName(self:GetPlayerName())
        for i, d in ipairs(DEMO_PEOPLE) do
            local nameRealm = d.name .. "-" .. realm
            local record = self:GetOrCreatePlayer(nameRealm)
            record.demo = true
            record.class, record.race, record.guild, record.level = d.class, d.race, d.guild, 18 + i
            record.nickname, record.favorite = d.nickname, d.favorite
            if d.tags then
                record.tags = {}
                for _, tag in ipairs(d.tags) do record.tags[tag] = true end
            end
            local review = self:AddReview(nameRealm, { encounter = d.zone, role = d.role, social = d.social,
                performance = d.social, socialNote = d.note, performanceNote = "", zone = d.zone })
            for n = 1, 2 do
                local when = time() - 86400 * (i * 2 + n * 5)
                local session = self:AddSession(nameRealm, { zone = d.zone, groupedSeconds = 1500 + i * 240 + n * 120,
                    combatSeconds = 900, role = d.role, character = mine, dungeon = true, bosses = 2 + n,
                    mobs = 40 + i * 12, quests = i, since = when,
                    info = { class = d.class, race = d.race, level = 18 + i, guild = d.guild } })
                session.date = when
                if n == 1 then review.date = when end
            end
            record.lastSeen.date = time() - 86400 * (i * 2 + 5)
        end
    end
    pcall(function() self:GetModule("Browser"):RefreshIfShown() end)
    return on and #DEMO_PEOPLE or #old
end

function addon:ToggleFavorite(nameRealm)
    local record = self.db.global.players[nameRealm]
    if not record then return nil end
    record.favorite = (not record.favorite) or nil
    return record.favorite
end

function addon:DeleteSession(nameRealm, id)
    self.db.global.sessions[id] = nil

    local record = self.db.global.players[nameRealm]
    if not record then return end

    for i, existingID in ipairs(record.sessions) do
        if existingID == id then
            table.remove(record.sessions, i)
            break
        end
    end
end

function addon:GetSessionsForPlayer(nameRealm)
    local record = self.db.global.players[nameRealm]
    if not record then return {} end

    local sessions = {}
    for _, id in ipairs(record.sessions) do
        local session = self.db.global.sessions[id]
        if session then table.insert(sessions, session) end
    end
    table.sort(sessions, function(a, b) return a.date > b.date end)
    return sessions
end

-- Sessions recorded since this player's most recent review (or every
-- session ever recorded, if never reviewed) - used both to link session
-- IDs onto a review when it's saved, and to show "N sessions since last
-- review" in the review prompt before writing one.
function addon:GetUnlinkedSessionsForPlayer(nameRealm)
    -- A note written later about a saved run (forRun) covers only that run,
    -- so it doesn't move the "since the last note" cutoff, and whatever any
    -- note already links is never linked a second time.
    local cutoff, linked = 0, {}
    for _, review in ipairs(self:GetReviewsForPlayer(nameRealm)) do
        if not review.forRun and (review.date or 0) > cutoff then cutoff = review.date end
        for _, id in ipairs(review.sessionIds or {}) do linked[id] = true end
    end

    local unlinked = {}
    for _, session in ipairs(self:GetSessionsForPlayer(nameRealm)) do
        if session.date > cutoff and not linked[session.id] then
            table.insert(unlinked, session.id)
        end
    end
    return unlinked
end

-- The note on this player that links any of these sessions, or nil - how
-- the Runs window knows someone already has a note for that run.
function addon:GetReviewForSessions(nameRealm, sessionIds)
    local wanted = {}
    for _, id in ipairs(sessionIds or {}) do wanted[id] = true end
    for _, review in ipairs(self:GetReviewsForPlayer(nameRealm)) do
        for _, id in ipairs(review.sessionIds or {}) do
            if wanted[id] then return review end
        end
    end
    return nil
end

-- Shared rating-color logic, used anywhere a review needs to become a single
-- color (chat marker, frame badges, LFG annotation): the worse of the two
-- axes wins, since "at a glance, should I be cautious" is the point.
local RATING_HEX = {
    good = "40c040",
    average = "c0c040",
    bad = "c04040",
}
local RATING_RANK = { bad = 3, average = 2, good = 1 }

function addon:GetWorstRatingHex(review)
    local worst = review.social
    if RATING_RANK[review.performance] > (RATING_RANK[worst] or 0) then
        worst = review.performance
    end
    return RATING_HEX[worst] or "ffd100"
end

function addon:GetWorstRatingRGB(review)
    local hex = self:GetWorstRatingHex(review)
    return tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255
end

-- One level of a question as colored text (|cff...|r wrapped),
-- for anywhere a single rating value needs to read as text rather than
-- become a swatch color - tooltips, chat lines.
local RATING_COLOR_FMT = {
    good = "|cff40c040%s|r",
    average = "|cffc0c040%s|r",
    bad = "|cffc04040%s|r",
}

function addon:FormatRatingText(value, axis)
    if not value then return "?" end
    local fmt = RATING_COLOR_FMT[value] or "%s"
    return fmt:format(self:RatingWord(axis, value))
end

-- Shared small colored-square badge, used on unit frames (target/party/raid)
-- and LFG listing rows alike. Uses SetColorTexture (a plain programmatic
-- color fill) rather than a Blizzard icon file, so there's no texture-path
-- guesswork - it always renders regardless of what art assets a given
-- client build has. anchorPoint/relPoint/xOff/yOff let callers place it
-- appropriately for very differently-shaped frames (a small square unit
-- frame vs. a wide list row); defaults suit a small unit frame.
-- anchorTo (optional) lets the badge be positioned relative to a DIFFERENT
-- object than the one it's created on/cached on - e.g. LFGAnnotate creates
-- it on the row (a real Frame, required for :CreateTexture) but anchors it
-- to the specific FontString that matched, since that's guaranteed visible
-- (its text is on screen) where the row's own bounds may not be (pooled
-- list rows can be wider than their visible content, or subject to
-- ScrollBox clipping the row's own edges don't reflect).
function addon:ShowReviewBadge(frame, review, size, anchorPoint, relPoint, xOff, yOff, anchorTo)
    local badge = frame.AlliesJournalBadge
    if not badge then
        -- Sublevel 7 is the highest OVERLAY sublevel, so this draws above
        -- any of the row/frame's own icons that might otherwise sit on top
        -- of a plain sublevel-0 texture in the same screen area.
        badge = frame:CreateTexture(nil, "OVERLAY", nil, 7)
        frame.AlliesJournalBadge = badge
    end
    -- Size applied every call, not just on creation, so /pr options size
    -- changes take effect on already-created badges the next scan/refresh
    -- without needing to recreate the texture. Caller passes its own
    -- size (unit frame vs LFG row use separate settings) rather than this
    -- function reading one shared value.
    size = size or 12
    badge:SetSize(size, size)
    -- Re-anchored every call, not just on first creation: for a stable
    -- unit frame this is a harmless no-op (same target every time), but
    -- for a pooled/recycled frame (LFG rows) the SAME frame object can
    -- later be reused for a DIFFERENT reviewed player with a different
    -- anchorTo region - without this, the badge would stay stuck pointing
    -- at whichever FontString it first matched, going stale as the list
    -- refreshes.
    badge:ClearAllPoints()
    badge:SetPoint(anchorPoint or "TOPLEFT", anchorTo or frame, relPoint or "TOPLEFT", xOff or -4, yOff or 4)

    -- A real texture file (e.g. an icon), tinted by rating, when Options >
    -- Badge Icon has one set - otherwise the original flat color fill.
    -- Wrapped in pcall since a bad/typo'd path throws on SetTexture; falls
    -- back to plain white (still tinted, still visible) rather than
    -- leaving a texture in a broken state from a half-failed call. This
    -- previously tried Interface\COMMON\FavoritesIcon hardcoded and it was
    -- barely visible on unit frames / invisible in LFG rows - rather than
    -- guess again, this is now a live, user-editable setting so different
    -- icons can be tried in-game directly.
    local r, g, b = self:GetWorstRatingRGB(review)
    local icon = self.db.global.settings.badge.icon
    if icon and icon.path and icon.path ~= "" then
        local ok = pcall(function()
            badge:SetTexture(icon.path)
            badge:SetTexCoord(icon.left or 0, icon.right or 1, icon.top or 0, icon.bottom or 1)
        end)
        if not ok then
            badge:SetTexture(nil)
            badge:SetColorTexture(1, 1, 1)
        end
        badge:SetVertexColor(r, g, b)
    else
        badge:SetTexture(nil)
        badge:SetColorTexture(r, g, b)
    end
    badge:Show()
end

function addon:HideReviewBadge(frame)
    if frame.AlliesJournalBadge then
        frame.AlliesJournalBadge:Hide()
    end
end

-- Inline tank/healer/DPS icon (pixel coordinates into the 64x64 portrait
-- roles sheet), with a trailing space; "" when the role is unknown.
local ROLE_ICON_COORDS = { tank = "0:19:22:41", healer = "20:39:1:20", dps = "20:39:22:41" }
function addon:RoleIconText(role, size)
    local coords = role and ROLE_ICON_COORDS[role]
    if not coords then return "" end
    size = size or 14
    return string.format("|TInterface\\LFGFrame\\UI-LFG-ICON-PORTRAITROLES:%d:%d:0:0:64:64:%s|t ", size, size, coords)
end

-- Placeholder values available to the tooltip template (Options > Tooltip
-- Content). nameRealm is optional (LFG rows have it via the matched
-- player record; without it, count falls back to 1 rather than 0, since a
-- review clearly exists if this is even being called). `extra`, when
-- given, is merged in on top - used by LFGAnnotate to add memberNote
-- (which reviewed member of the group matched, when it's not the
-- leader/poster) without the world tooltip needing to know that concept.
function addon:GetReviewTooltipVars(review, nameRealm, extra)
    local vars = {
        social = self:FormatRatingText(review.social, review.mode == "simple" and "simple" or "social"),
        performance = review.mode == "simple" and "" or self:FormatRatingText(review.performance, "performance"),
        -- Whole lines, so a simple note shows one line and a detailed one two
        -- (an empty line is dropped by the template).
        socialLine = review.mode == "simple"
            and ("How was it: " .. self:FormatRatingText(review.social, "simple"))
            or ("Social: " .. self:FormatRatingText(review.social, "social")),
        performanceLine = review.mode == "simple" and ""
            or ("Perf: " .. self:FormatRatingText(review.performance, "performance")),
        socialNote = review.socialNote or "",
        performanceNote = review.performanceNote or "",
        count = tostring(nameRealm and #self:GetReviewsForPlayer(nameRealm) or 1),
        author = review.author or "",
        date = review.date and date("%Y-%m-%d", review.date) or "",
        encounter = review.encounter or "",
        role = review.role or "",
        roleIcon = self:RoleIconText(review.role),
    }
    if extra then
        for k, v in pairs(extra) do vars[k] = v end
    end
    -- Your nickname and tags for them, as extra lines under the template.
    local record = nameRealm and self.db.global.players[nameRealm]
    if self:IsStreamerMode() then
        vars.socialNote, vars.performanceNote = "", ""
    elseif record then
        local lines = {}
        if record.nickname and record.nickname ~= "" then
            table.insert(lines, "|cff909090Nickname:|r " .. record.nickname)
        end
        local tagText = self:GetTagText(record)
        if tagText ~= "" then table.insert(lines, "|cff909090Tags:|r " .. tagText) end
        vars.__extra = lines
    end
    return vars
end

-- Splits a template string on newlines and substitutes {placeholder}
-- tokens into each line using `vars`. A line that's nothing but a single
-- placeholder (e.g. a line containing only "{socialNote}") is dropped
-- entirely when that value is empty, so an unfilled optional field
-- doesn't leave a blank gap; any other line is substituted and kept as-is
-- even if that leaves parts of it empty (e.g. "Note: {socialNote}" stays
-- as "Note: " - only a SOLE placeholder line gets the drop behavior).
function addon:RenderTooltipTemplate(template, vars)
    local lines = {}
    for line in (template .. "\n"):gmatch("(.-)\n") do
        local soloKey = strtrim(line):match("^{(%a[%w]*)}$")
        if soloKey then
            local value = vars[soloKey]
            if value and value ~= "" then
                table.insert(lines, value)
            end
        else
            table.insert(lines, (line:gsub("{(%a[%w]*)}", function(key)
                return vars[key] or ("{" .. key .. "}")
            end)))
        end
    end
    for _, line in ipairs(vars.__extra or {}) do table.insert(lines, line) end
    return lines
end

local function SerializeValue(v)
    local t = type(v)
    if t == "string" then
        return string.format("%q", v)
    elseif t == "number" or t == "boolean" then
        return tostring(v)
    elseif t == "table" then
        local parts = {}
        for k, val in pairs(v) do
            local key
            if type(k) == "number" then
                key = "[" .. k .. "]"
            else
                key = "[" .. string.format("%q", tostring(k)) .. "]"
            end
            table.insert(parts, key .. "=" .. SerializeValue(val))
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return "nil"
end

-- Plain-text backup/restore, independent of whatever is (or isn't)
-- surviving to disk on its own - SavedVariables didn't reliably persist
-- during the Forever beta, and this remains as a safety net. Dumps
-- db.global as a loadable Lua literal the player can copy somewhere safe
-- and restore later via ImportData.
function addon:ExportData()
    return "return " .. SerializeValue(self.db.global)
end

-- Exposes the same serializer for reuse anywhere else a Lua value needs
-- to become copyable/pasteable text - e.g. ReviewCapture's save-for-
-- replay diagnostic, so captured fight data can be dumped and reloaded
-- later without needing to regroup with someone to test the review
-- prompt's UI again.
function addon:Serialize(value)
    return SerializeValue(value)
end

-- Exposes the same serializer ExportData uses as a byte-size estimate for
-- any sub-tree, not just the whole DB - the basis for the per-category
-- breakdown below.
function addon:EstimateSize(value)
    return #SerializeValue(value)
end

-- Shared "N bytes" -> "N.N KB" formatter, used everywhere GetStorageStats/
-- PreviewSessionCleanup results get displayed (the /aj stats command, and
-- the Storage section and Clean Up confirmation in /aj options).
function addon:FormatBytes(n)
    n = n or 0
    if n < 1024 then return n .. "B" end
    return string.format("%.1fKB", n / 1024)
end

-- Splits a review into its {chat, everything else} parts for size
-- accounting - chat only ever lives on reviews (sessions are always
-- chat-free), so this is where the "chat" category comes from.
local function ReviewSizeParts(addonSelf, review)
    local chatBytes = addonSelf:EstimateSize(review.chat or {})
    local rest = {}
    for k, v in pairs(review) do
        if k ~= "chat" then rest[k] = v end
    end
    return chatBytes, addonSelf:EstimateSize(rest)
end

-- Per-category size breakdown (chat/sessions/reviews/players), so storage
-- growth can be attributed to a specific category instead of guessed at
-- from one aggregate number. Sessions are deliberately compact (no chat,
-- no per-fight detail) so they get one bucket rather than a sub-split.
-- Rendered in Browser's header and reachable via /pr stats.
--
-- The sizes mean writing the whole journal out as text, about twice over,
-- which is slow on a big journal. maxAge (seconds) lets a caller reuse the
-- last sizes when they're recent enough; the counts are always fresh. With
-- no maxAge everything is worked out now.
function addon:GetStorageStats(maxAge)
    local g = self.db.global
    local sessionCount, reviewCount, playerCount = 0, 0, 0
    for _ in pairs(g.reviews) do reviewCount = reviewCount + 1 end
    for _ in pairs(g.sessions) do sessionCount = sessionCount + 1 end
    for _ in pairs(g.players) do playerCount = playerCount + 1 end

    local sizes = self.storageSizes
    if not (maxAge and sizes and GetTime() - sizes.at < maxAge) then
        local chatBytes, reviewsBytes = 0, 0
        for _, review in pairs(g.reviews) do
            local c, r = ReviewSizeParts(self, review)
            chatBytes = chatBytes + c
            reviewsBytes = reviewsBytes + r
        end
        sizes = {
            at = GetTime(),
            chatBytes = chatBytes,
            reviewsBytes = reviewsBytes,
            sessionsBytes = self:EstimateSize(g.sessions),
            playersBytes = self:EstimateSize(g.players),
            totalBytes = self:EstimateSize(g),
        }
        self.storageSizes = sizes
    end

    return {
        chatBytes = sizes.chatBytes,
        reviewsBytes = sizes.reviewsBytes,
        sessionsBytes = sizes.sessionsBytes,
        playersBytes = sizes.playersBytes,
        totalBytes = sizes.totalBytes,
        sessionCount = sessionCount,
        reviewCount = reviewCount,
        playerCount = playerCount,
    }
end

-- Sessions eligible for cleanup: older than `daysThreshold` days AND
-- belonging to a player with ZERO reviews - a reviewed player's sessions
-- are never auto-suggested, since they're the reference data behind why
-- that rating was given. Unreviewed players never have chat attached to
-- their sessions anyway (only a review ever carries chat), so there's
-- nothing to sub-split here - just the compact session bytes freed.
-- Returns the eligible {nameRealm, id} list plus bytes freed, so a
-- confirmation prompt can show exactly what's being removed before
-- ApplySessionCleanup actually deletes anything - this is preview-only,
-- never called on any automatic schedule.
function addon:PreviewSessionCleanup(daysThreshold)
    local g = self.db.global
    local cutoff = time() - (daysThreshold * 86400)
    local eligible = {}
    local bytesFreed = 0

    for nameRealm, record in pairs(g.players) do
        if #record.reviews == 0 then
            for _, id in ipairs(record.sessions) do
                local session = g.sessions[id]
                if session and session.date < cutoff then
                    table.insert(eligible, { nameRealm = nameRealm, id = id })
                    bytesFreed = bytesFreed + self:EstimateSize(session)
                end
            end
        end
    end

    return eligible, bytesFreed
end

function addon:ApplySessionCleanup(eligible)
    local g = self.db.global
    for _, entry in ipairs(eligible) do
        local record, session = g.players[entry.nameRealm], g.sessions[entry.id]
        if record and session then self:ArchiveSession(record, session) end
        self:DeleteSession(entry.nameRealm, entry.id)
    end
    return #eligible
end

local function DeepCopy(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for k, v in pairs(value) do copy[k] = DeepCopy(v) end
    return copy
end

-- Imported values win over the current ones, field by field; anything the
-- import has nothing for (a setting added since it was made) keeps its value.
-- Lists (custom tags, colors) are taken whole rather than merged by position.
local function MergeSettings(into, from)
    for key, value in pairs(from) do
        if type(value) == "table" and type(into[key]) == "table" and #value == 0 and next(value) ~= nil then
            MergeSettings(into[key], value)
        else
            into[key] = DeepCopy(value)
        end
    end
end

-- One player from an export. Someone the journal doesn't have is taken
-- whole, so their class, tags, nickname, totals and Recent Allies log come
-- too. For someone it has, their notes and sessions are joined, the later
-- "last seen" wins, and anything else is only filled in where the journal has
-- nothing: never added together, since an export is usually of this same
-- journal (adding would double trades and cleaned-up totals).
local function ImportPlayer(players, nameRealm, from)
    local record = players[nameRealm]
    if not record then
        record = DeepCopy(from)
        record.reviews, record.sessions = {}, {}
        players[nameRealm] = record
    end
    record.nameRealm = nameRealm
    record.reviews = record.reviews or {}
    record.sessions = record.sessions or {}
    if type(record.lastSeen) ~= "table" then record.lastSeen = {} end

    for _, key in ipairs({ "reviews", "sessions" }) do
        local list, have = record[key], {}
        for _, id in ipairs(list) do have[id] = true end
        for _, id in ipairs(type(from[key]) == "table" and from[key] or {}) do
            if not have[id] then
                have[id] = true
                table.insert(list, id)
            end
        end
    end

    local seen = from.lastSeen
    if type(seen) == "table" and seen.date and (not record.lastSeen.date or seen.date > record.lastSeen.date) then
        record.lastSeen.date, record.lastSeen.zone = seen.date, seen.zone
    end

    for key, value in pairs(from) do
        if record[key] == nil then record[key] = DeepCopy(value) end
    end
end

-- Always merges, never replaces: existing reviews/players win, only
-- genuinely new IDs get added - so restoring an old backup can never undo
-- anything added since it was made.
function addon:ImportData(text)
    text = text and strtrim(text) or ""
    if text == "" then
        return false, "No data pasted."
    end

    local loader = loadstring or load
    local chunk, err = loader(text)
    if not chunk then
        return false, "Couldn't parse (" .. tostring(err) .. ") - make sure the full export text was pasted."
    end

    -- An export is plain data, so run it with no access to any globals: a
    -- pasted string from someone else can't call anything this way.
    if setfenv then setfenv(chunk, {}) end
    local okRun, imported = pcall(chunk)
    if not okRun or type(imported) ~= "table" then
        return false, "Pasted text didn't evaluate to a valid export."
    end

    local reviewsMerged, sessionsMerged, playersTouched = 0, 0, 0

    if type(imported.reviews) == "table" then
        for id, review in pairs(imported.reviews) do
            if not self.db.global.reviews[id] then
                self.db.global.reviews[id] = review
                reviewsMerged = reviewsMerged + 1
            end
        end
    end

    if type(imported.sessions) == "table" then
        for id, session in pairs(imported.sessions) do
            if not self.db.global.sessions[id] then
                self.db.global.sessions[id] = session
                sessionsMerged = sessionsMerged + 1
            end
        end
    end

    if type(imported.players) == "table" then
        for nameRealm, importedRecord in pairs(imported.players) do
            if type(nameRealm) == "string" and type(importedRecord) == "table" then
                ImportPlayer(self.db.global.players, nameRealm, importedRecord)
                playersTouched = playersTouched + 1
            end
        end
    end

    -- Run notes: only the ones the journal doesn't have.
    if type(imported.runNotes) == "table" then
        local runNotes = self.db.global.runNotes
        for id, note in pairs(imported.runNotes) do
            if runNotes[id] == nil and type(note) == "string" then runNotes[id] = note end
        end
    end

    -- Settings aren't additive records, so the imported values win (this is
    -- also how /aj options values get backed up and restored, since they're
    -- just as exposed to losing their SavedVariables). They're merged in
    -- field by field rather than swapped for the whole table: an export made
    -- before a setting existed has nothing for it, and the current value
    -- (or its default) has to stay or that part of the addon errors.
    local settingsRestored = false
    if type(imported.settings) == "table" then
        MergeSettings(self.db.global.settings, imported.settings)
        settingsRestored = true
    end
    self.storageSizes = nil

    return true, playersTouched, reviewsMerged, settingsRestored, sessionsMerged
end
