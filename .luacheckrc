-- luacheck settings for Allies Journal (run by .github/workflows/lint.yml).
-- There's no Lua on the development machine, so CI is where a syntax error
-- or a typo'd local (which Lua reads as an unknown global) gets caught.

std = "lua51"
max_line_length = false
exclude_files = { "AlliesJournal/Libs/**" }

ignore = {
    "212", -- unused argument: event handlers and callbacks take more than they use
    "213", -- unused loop variable
    "542", -- empty if branch
}

-- Globals the addon writes.
globals = {
    "AlliesJournal",
    "AlliesJournalDB",
    "PRTrackerAccountDB", -- Player Reviews' account data, moved over once (Init.lua)
    "PRTrackerDB",        -- Player Reviews' per-character data, merged once (Init.lua)
    "StaticPopupDialogs",
}

-- The WoW API, frames and constants the addon reads. Add a name here when
-- the game gives the addon something new to use; an unknown global warning
-- for anything else is usually a misspelled local, or a local function used
-- above the line that defines it.
read_globals = {
    -- Lua extras the game adds
    "date", "time", "debugprofilestop", "strsplit", "strtrim", "wipe",
    "issecretvalue", "canaccessvalue", "hooksecurefunc",

    -- C_ namespaces and Enum
    "C_BattleNet", "C_ChallengeMode", "C_CreatureInfo", "C_DamageMeter", "C_FriendList",
    "C_GameRules", "C_Item", "C_LFGList", "C_NamePlate", "C_PartyInfo", "C_RecentAllies",
    "C_Texture", "C_Timer", "Enum",

    -- Functions
    "BNGetNumFriends", "ChatEdit_GetActiveWindow", "ChatFrame_AddMessageEventFilter",
    "ChatFrame_SendTell", "CreateColor", "CreateFrame", "GetClassInfo", "GetDifficultyInfo",
    "GetGuildInfo", "GetInstanceInfo", "GetLFGDungeonInfo", "GetNumClasses",
    "GetNumGroupMembers", "GetNumWhoResults", "GetPlayerInfoByGUID", "GetRealZoneText",
    "GetRealmID", "GetRealmName", "GetTime", "GetWhoInfo", "GetZoneText", "HideUIPanel",
    "InCombatLockdown", "IsInGroup", "IsInInstance", "IsInRaid", "IsShiftKeyDown",
    "LibStub", "PlaySound", "RegionalUniqueNamesEnabled", "SendWho", "StaticPopup_Hide", "StaticPopup_Show",
    "UIFrameFadeIn", "UIFrameFlash", "UIFrameFlashStop", "UnitClass", "UnitExists",
    "UnitFactionGroup", "UnitGUID", "UnitGroupRolesAssigned", "UnitIsDeadOrGhost",
    "UnitIsFriend", "UnitIsPlayer", "UnitIsUnit", "UnitLevel", "UnitName", "UnitRace",

    -- Frames, mixins and UI systems
    "GameFontNormalLarge", "GameTooltip", "Menu", "MenuUtil", "PartyFrame",
    "QuickJoinToastButton", "ScrollBoxListViewMixin", "Settings", "SettingsPanel",
    "SocialUIControl", "SocialUIFrame", "SocialUITabType", "TooltipDataProcessor",
    "UIErrorsFrame", "UIParent",

    -- Constants and strings
    "BNET_CLIENT_WOW", "CANCEL", "ERR_TRADE_COMPLETE", "LFG_SUBTYPEID_DUNGEON",
    "LFG_SUBTYPEID_FLEXRAID", "LFG_SUBTYPEID_HEROIC", "LFG_SUBTYPEID_RAID",
    "LOCALIZED_CLASS_NAMES_MALE", "NO", "NUM_CHAT_WINDOWS", "OKAY", "RAID_CLASS_COLORS",
    "SOUNDKIT", "TYPEID_DUNGEON", "WOW_PROJECT_ID", "YES",
}
