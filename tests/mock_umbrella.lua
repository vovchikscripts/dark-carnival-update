-- Подмножество API для автономного теста. Конкретное поведение задаёт dark_carnival_smoke.lua.
Enum = {
    AbilityBehavior = {
        DOTA_ABILITY_BEHAVIOR_NO_TARGET = 4,
        DOTA_ABILITY_BEHAVIOR_AUTOCAST = 4096,
        DOTA_ABILITY_BEHAVIOR_VECTOR_TARGETING = 1073741824,
    },
    Attributes = {
        DOTA_ATTRIBUTE_STRENGTH = 0,
        DOTA_ATTRIBUTE_AGILITY = 1,
        DOTA_ATTRIBUTE_INTELLECT = 2,
    },
    ButtonCode = {
        KEY_SPACE = 65,
        KEY_F7 = 98,
        KEY_F8 = 99,
        KEY_MOUSE1 = 119,
        KEY_MOUSE2 = 120,
        KEY_MOUSE3 = 121,
    },
    DrawFlags = {
        RoundCornersLeft = 80,
        RoundCornersAll = 240,
        ShadowCutOutShapeBackground = 512,
    },
    FontCreate = {
        FONTFLAG_ANTIALIAS = 16,
    },
    GameState = {
        DOTA_GAMERULES_STATE_HERO_SELECTION = 2,
        DOTA_GAMERULES_STATE_STRATEGY_TIME = 3,
        DOTA_GAMERULES_STATE_GAME_IN_PROGRESS = 5,
        DOTA_GAMERULES_STATE_POST_GAME = 6,
        DOTA_GAMERULES_STATE_DISCONNECT = 7,
    },
    ModifierState = {
        MODIFIER_STATE_ROOTED = 0,
        MODIFIER_STATE_DISARMED = 1,
        MODIFIER_STATE_ATTACK_IMMUNE = 2,
        MODIFIER_STATE_SILENCED = 3,
        MODIFIER_STATE_MUTED = 4,
        MODIFIER_STATE_STUNNED = 5,
        MODIFIER_STATE_HEXED = 6,
        MODIFIER_STATE_INVISIBLE = 7,
        MODIFIER_STATE_INVULNERABLE = 8,
        MODIFIER_STATE_MAGIC_IMMUNE = 9,
        MODIFIER_STATE_UNSELECTABLE = 14,
        MODIFIER_STATE_COMMAND_RESTRICTED = 20,
        MODIFIER_STATE_NO_UNIT_COLLISION = 27,
        MODIFIER_STATE_OUT_OF_GAME = 33,
        MODIFIER_STATE_UNTARGETABLE = 37,
        MODIFIER_STATE_TETHERED = 45,
        MODIFIER_STATE_FEARED = 47,
        MODIFIER_STATE_TAUNTED = 48,
    },
    PlayerOrderIssuer = {
        DOTA_ORDER_ISSUER_HERO_ONLY = 2,
        DOTA_ORDER_ISSUER_PASSED_UNIT_ONLY = 3,
    },
    TargetTeam = {
        DOTA_UNIT_TARGET_TEAM_FRIENDLY = 1,
        DOTA_UNIT_TARGET_TEAM_ENEMY = 2,
        DOTA_UNIT_TARGET_TEAM_BOTH = 3,
    },
    TeamType = {
        TEAM_ENEMY = 0,
        TEAM_FRIEND = 1,
        TEAM_BOTH = 2,
    },
    UnitOrder = {
        DOTA_UNIT_ORDER_MOVE_TO_POSITION = 1,
        DOTA_UNIT_ORDER_MOVE_TO_TARGET = 2,
        DOTA_UNIT_ORDER_ATTACK_MOVE = 3,
        DOTA_UNIT_ORDER_ATTACK_TARGET = 4,
        DOTA_UNIT_ORDER_CAST_POSITION = 5,
        DOTA_UNIT_ORDER_CAST_TARGET = 6,
        DOTA_UNIT_ORDER_CAST_NO_TARGET = 8,
        DOTA_UNIT_ORDER_CAST_TOGGLE = 9,
        DOTA_UNIT_ORDER_HOLD_POSITION = 10,
        DOTA_UNIT_ORDER_TRAIN_ABILITY = 11,
        DOTA_UNIT_ORDER_PICKUP_ITEM = 14,
        DOTA_UNIT_ORDER_PICKUP_RUNE = 15,
        DOTA_UNIT_ORDER_SELL_ITEM = 17,
        DOTA_UNIT_ORDER_MOVE_ITEM = 19,
        DOTA_UNIT_ORDER_STOP = 21,
        DOTA_UNIT_ORDER_MOVE_TO_DIRECTION = 28,
        DOTA_UNIT_ORDER_VECTOR_TARGET_POSITION = 30,
        DOTA_UNIT_ORDER_SET_ITEM_COMBINE_LOCK = 32,
    },
}

local function stub() end
local function namespace(names)
    local ns = {}
    for name in names:gmatch("%S+") do ns[name] = stub end
    return ns
end

Abilities = namespace([[
    GetAll
]])
Ability = namespace([[
    CanBeUpgraded CastNoTarget CastPosition CastTarget GetAutoCastState GetBehavior GetCastPoint
    GetCastRange GetCooldown GetCooldownLength GetCurrentCharges GetLevel GetLevelSpecialValueFor
    GetManaCost GetName GetOwner GetTargetTeam GetToggleState IsActivated IsAttributes IsCastable
    IsChannelling IsHidden IsInAbilityPhase IsInnate IsPassive IsUltimate Toggle ToggleMod
]])
Config = namespace([[
    ReadInt ReadString WriteInt WriteString
]])
Engine = namespace([[
    ExecuteCommand GetBuildVersion GetCheatDirectory GetLevelNameShort IsInGame LookAt
    ReloadScriptSystem RunScript
]])
Entities = namespace([[
    Contains GetAll
]])
Entity = namespace([[
    Get GetAbsOrigin GetClassName GetField GetHealth GetIndex GetMaxHealth GetOwner GetRotation
    GetTeamNum GetUnitDesignerName GetUnitName IsAbility IsAlive IsControllableByPlayer IsDormant
    IsEntity IsHero IsNPC IsPlayer IsSameTeam OwnedBy
]])
GC = namespace([[
    GetSteamID SendMessage
]])
GameRules = namespace([[
    GetDOTATime GetGameEndTime GetGameStartTime GetGameState GetGameTime GetLobbyObjectJson GetMatchID
    IsPaused
]])
GlobalVars = namespace([[
    GetCurTime GetFrameCount
]])
GridNav = namespace([[
    BuildPath IsTraversable IsTraversableFromTo
]])
HTTP = namespace([[
    Request
]])
Hero = namespace([[
    GetAbilityPoints GetCurrentXP GetPlayerID GetPrimaryAttribute
]])
Heroes = namespace([[
    GetAll GetLocal InRadius
]])
Humanizer = namespace([[
    IsSafeToCastOrder OrdersCanBeCastedThisTick
]])
Input = namespace([[
    GetWorldCursorPos IsKeyDown IsKeyDownOnce
]])
Item = namespace([[
    GetCost GetPlayerOwnerID IsCombineLocked IsRecipe
]])
LinearProjectiles = namespace([[
    GetAll
]])
Localizer = namespace([[
    Get
]])
Log = namespace([[
    Write
]])
Menu = namespace([[
    Create Find Opened Style
]])
Modifier = namespace([[
    GetAbility GetCaster GetCreationTime GetDieTime GetDuration GetLastAppliedTime GetName
    GetPreviousTick GetStackCount GetThinkInterval
]])
NPC = namespace([[
    GetAbility GetAbilityByIndex GetArmorDamageMultiplier GetAttackAnimPoint GetAttackRange
    GetAttackRangeBonus GetAttacksPerSecond GetBarriers GetBonusDamage GetCastRangeBonus GetCurrentLevel
    GetHullRadius GetItem GetItemByIndex GetMagicalArmorValue GetMana GetMaxMana GetMinDamage
    GetModifier GetModifierByIndex GetModifiers GetMoveSpeed GetPhysicalArmorValue
    GetProjectileCollisionSize GetSecondsPerAttack GetTimeToFace GetTimeToFacePosition GetTrueDamage
    GetUnitName HasModifier HasScepter HasShard HasState IsAncient IsAttacking IsBoss
    IsChannellingAbility IsConsideredHero IsControllableByPlayer IsHero IsIllusion IsRanged IsRoshan
    IsRunning IsSilenced IsStunned IsVisible IsWaitingToSpawn MoveTo
]])
NPCs = namespace([[
    GetAll InRadius
]])
NetChannel = namespace([[
    GetAvgLatency SendNetMessage
]])
Panorama = namespace([[
    CreatePanel GetPanelByName
]])
PhysicalItem = namespace([[
    GetItem
]])
PhysicalItems = namespace([[
    Contains GetAll
]])
Player = namespace([[
    AttackTarget GetPlayerData GetPlayerID GetTeamData GetTeamPlayer GetTotalGold PrepareUnitOrders
]])
Players = namespace([[
    GetAll GetLocal
]])
PowerTreads = namespace([[
    GetStats
]])
Render = namespace([[
    Circle FilledCircle FilledRect FilledTriangle Image Line LoadFont LoadImage PolyLine PopClip
    PushClip Rect ScreenSize Shadow Text TextSize WorldToScreen
]])
Runes = namespace([[
    GetAll
]])
Steam = namespace([[
    GetPersonaName
]])
TempTrees = namespace([[
    Count GetAll
]])
Tree = namespace([[
    IsActive
]])
Trees = namespace([[
    GetAll InRadius
]])
World = namespace([[
    GetGroundZ
]])

-- Сеть в тесте отключена. Ответы статистики и Telegram здесь не декодируются.
package.preload["assets.JSON"] = function()
    return {encode = function() return "{}" end, decode = function() return {} end}
end
