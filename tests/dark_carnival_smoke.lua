-- Запуск из корня репозитория в Lua 5.4
-- lua tests/dark_carnival_smoke.lua
-- DC_MODERN=0 проверяет 2.1, 1 проверяет 3.6, 2 проверяет функции 2.1 внутри 3.6.
-- Без переменной выполняются все три набора на русском и английском языках.
-- DC_UMBRELLA_ROOT задаёт каталог с types/umbrella.lua и assets/JSON.lua для расширенной проверки.
-- Другой файл скрипта — переменная окружения DC_SCRIPT (так сравнивается поведение до и после правок),
-- DC_VERBOSE=1 — печатать журнал скрипта.
-- Проверяет не игровую механику, а то, что код не падает и не замирает: загрузка меню на двух языках, кадры вне
-- игры, бой на карте camp (приказы идут, враги умирают), события (частицы, снаряды, анимации, урон, приказы,
-- сетевые сообщения), конец матча и второй матч, в котором игровое время начинается заново.
-- Значения, которые возвращают заглушки, выдуманы для теста. Ошибки колбэков скрипт сам ловит в pcall и пишет
-- в Log.Write строкой "[DarkCarnival] Error in ..." — тест собирает такие строки и считает их провалом.

local ROOT = os.getenv("DC_UMBRELLA_ROOT")
local SCRIPT = os.getenv("DC_SCRIPT") or "dark_carnival/dark_carnival.lua"
local VERBOSE = os.getenv("DC_VERBOSE") == "1"
-- Lua из Nmap ставит на _G «строгий» метатейбл (чтение необъявленного глобала — ошибка). В чите обычный Lua:
-- скрипт проверяет необязательные глобалы внутренних скриптов чита (ZHelpers и т.п.) простым чтением.
setmetatable(_G, nil)
-- В Lua чита нет rawget (четырнадцатый тест, 2026-12-09: «attempt to call a nil value (global 'rawget')» — самоигра
-- падала, пока на полу лежал дроп). Тест держит свои копии, а глобального rawget у скрипта нет, как в игре.
local rawget, rawset = rawget, rawset
_G.rawget = nil
if ROOT then
    dofile(ROOT .. "/types/umbrella.lua")
    package.preload["assets.JSON"] = function() return dofile(ROOT .. "/assets/JSON.lua") end
else
    dofile("tests/mock_umbrella.lua")
end

-- ---------------------------------------------------------------- значения-структуры
local VecMT = {}
VecMT.__index = VecMT
function Vector(x, y, z) return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, VecMT) end
function VecMT:Length2D() return math.sqrt(self.x ^ 2 + self.y ^ 2) end
function VecMT:Length() return math.sqrt(self.x ^ 2 + self.y ^ 2 + self.z ^ 2) end
function VecMT:Distance2D(o) return math.sqrt((self.x - o.x) ^ 2 + (self.y - o.y) ^ 2) end
function VecMT:Clone() return Vector(self.x, self.y, self.z) end
function VecMT:Normalized()
    local l = self:Length()
    if l == 0 then return Vector(0, 0, 0) end
    return Vector(self.x / l, self.y / l, self.z / l)
end
function VecMT:GetForward() return Vector(1, 0, 0) end
VecMT.__add = function(a, b) return Vector(a.x + b.x, a.y + b.y, a.z + b.z) end
VecMT.__sub = function(a, b) return Vector(a.x - b.x, a.y - b.y, a.z - b.z) end
VecMT.__mul = function(a, b)
    if type(b) == "number" then return Vector(a.x * b, a.y * b, a.z * b) end
    return Vector(a.x * b.x, a.y * b.y, a.z * b.z)
end
VecMT.__eq = function(a, b) return a.x == b.x and a.y == b.y and a.z == b.z end
function Vec2(x, y) return { x = x or 0, y = y or 0 } end
function Color(r, g, b, a) return { r = r or 255, g = g or 255, b = b or 255, a = a or 255 } end
local AngleMT = { __index = { GetForward = function() return Vector(1, 0, 0) end } }
function Angle(p, y, r) return setmetatable({ pitch = p or 0, yaw = y or 0, roll = r or 0 }, AngleMT) end

-- ---------------------------------------------------------------- значения по умолчанию для всего API
-- Is*/Has*/Can*/Contains -> false, списки -> {}, остальное -> nil; нужное тесту переопределено ниже.
local NAMESPACES = { "Engine", "GameRules", "GlobalVars", "Heroes", "Players", "NPCs", "Entities", "Entity", "NPC",
    "Ability", "Item", "Player", "Hero", "GridNav", "Render", "Input", "Config", "HTTP", "Log", "Panorama", "GC",
    "NetChannel", "Localizer", "Menu", "Modifier", "Modifiers", "PhysicalItems", "PhysicalItem", "LinearProjectiles",
    "Trees", "Tree", "Humanizer", "World", "Particle", "Event", "Camps", "Couriers", "Towers", "Tower", "Abilities",
    "CustomEntities", "Rune", "Runes", "FogOfWar", "ConVar", "Steam", "GameLocalizer", "Chat", "MiniMap" }
for _, ns in ipairs(NAMESPACES) do
    local tbl = _G[ns]
    if type(tbl) == "table" then
        for name, fn in pairs(tbl) do
            if type(fn) == "function" then
                if name:find("^Is") or name:find("^Has") or name:find("^Can") or name == "Contains" then
                    tbl[name] = function() return false end
                elseif name == "GetAll" or name:find("InRadius$") or name == "GetModifiers" then
                    tbl[name] = function() return {} end
                end
            end
        end
    else
        _G[ns] = {}
    end
end

-- ---------------------------------------------------------------- мир
local TICK = 13 / 256                 -- как в brewmaster_smoke: «некруглый» тик, чтобы сравнения таймеров не попадали в равенство
local B_PASSIVE, B_NO_TARGET, B_UNIT, B_POINT, B_AOE = 2, 4, 8, 16, 32
local world = { t = 100.0, clock = 500.0, in_game = true, level = "camp", state = Enum.GameState.DOTA_GAMERULES_STATE_GAME_IN_PROGRESS,
    match_id = 7000001, ents = {}, by_idx = {}, hero = nil, player = nil }
local next_idx = 100
local orders, order_count, log_lines, commands = {}, 0, {}, {}

local function add(e)
    next_idx = next_idx + 1
    e.idx = next_idx
    world.ents[#world.ents + 1] = e
    world.by_idx[e.idx] = e
    return e
end
local function ability(name, extra)
    local a = { kind = "ability", name = name, level = 1, behavior = B_NO_TARGET, cast_point = 0.3, range = 600, cd = 0,
        cd_len = 8, mana_cost = 50, specials = {}, alive = true, pos = Vector(0, 0, 0), team = 2 }
    for k, v in pairs(extra or {}) do a[k] = v end
    return add(a)
end
local function npc(name, team, x, y, extra)
    local e = { kind = "npc", name = name, team = team, pos = Vector(x, y, 128), hp = 600, max_hp = 600, alive = true,
        mana = 400, max_mana = 400, mods = {}, states = {}, abilities = {}, items = {}, class = "CDOTA_BaseNPC_Creep",
        speed = 320, attack_range = 150, damage = 40 }
    for k, v in pairs(extra or {}) do e[k] = v end
    return add(e)
end

local function build_match()
    world.ents, world.by_idx = {}, {}
    local hero = npc("npc_dota_hero_lina", 2, 0, 0, { is_hero = true, hp = 2400, max_hp = 2400, mana = 900, max_mana = 900,
        class = "CDOTA_Unit_Hero_Lina", attack_range = 670, damage = 180, level = 12 })
    local spells = {
        ability("lina_dragon_slave_dc", { behavior = B_POINT + B_UNIT, target_team = 2, range = 1075,
            specials = { dragon_slave_width_end = 200, dragon_slave_distance = 1075, dragon_slave_speed = 1200 } }),
        ability("lina_light_strike_array_dc", { behavior = B_POINT + B_AOE, range = 625, cast_point = 0.45,
            specials = { light_strike_array_aoe = 250 } }),
        ability("lina_fiery_soul_dc", { behavior = B_PASSIVE }),
        ability("lina_laguna_blade_dc", { behavior = B_UNIT, target_team = 2, range = 750, ult = true, cd_len = 60 }),
    }
    for i, a in ipairs(spells) do hero.abilities[i - 1] = a; hero.abilities[a.name] = a end
    local items = {
        ability("item_shivas_guard", { specials = { blast_radius = 900 }, cd_len = 27 }),
        ability("item_phase_boots", { cd_len = 8 }),
        ability("item_magic_wand", { charges = 12, cd_len = 13 }),
    }
    for i, a in ipairs(items) do hero.items[i - 1] = a; hero.items[a.name] = a end
    world.hero = hero
    world.player = add({ kind = "player", name = "player", team = 2, pos = Vector(0, 0, 0), alive = true })
    world.allies = {
        npc("npc_dota_hero_axe", 2, -300, 200, { is_hero = true, hp = 3000, max_hp = 3000, class = "CDOTA_Unit_Hero_Axe" }),
        npc("npc_dota_hero_sniper", 2, -400, -200, { is_hero = true, hp = 1500, max_hp = 1500, class = "CDOTA_Unit_Hero_Sniper" }),
    }
    world.enemies = {}
    for i = 1, 7 do
        local a = i / 7 * math.pi * 2
        world.enemies[i] = npc("npc_dota_dark_carnival_clown_melee", 3, 500 * math.cos(a) + 200, 500 * math.sin(a), {})
    end
    world.enemies[8] = npc("npc_dota_dark_carnival_strongman_captain", 3, 900, 300,
        { hp = 4000, max_hp = 4000, ancient = true, considered_hero = true, damage = 120 })
    npc("npc_dota_dark_carnival_funhouse_event_npc_funhouse_shopkeeper", 2, -2500, 0, { hp = 1, max_hp = 1 })
    npc("npc_dota_crate", 3, 300, -700, { hp = 1, max_hp = 1 })
    npc("npc_dota_building_airlock_indicator", 2, 2600, 400, { hp = 1, max_hp = 1 })
    npc("npc_dota_dark_carnival_rescue_prison", 3, -900, 900, { hp = 800, max_hp = 800 })
    world.gamemode = add({ kind = "entity", name = "", class = "CDOTA_DarkCarnival_GameMode", team = 0, pos = Vector(0, 0, 0), alive = true,
        fields = { m_nPhaseTimeLeft = 45, m_nCurrentRoundNumber = 3 } })
    order_count = 0
end

-- ---------------------------------------------------------------- меню
local widgets = {}                    -- "путь/имя" -> виджет
local language_ru = false
local WidgetMT = {}
WidgetMT.__index = function(_, key)
    local m = rawget(WidgetMT, key)
    if m then return m end
    return function(self) return self end        -- оформление (Icon, Image, Disabled, …) тесту безразлично
end
local function widget(kind, path, value, extra)
    local w = setmetatable({ kind = kind, path = path, value = value, callbacks = {} }, WidgetMT)
    for k, v in pairs(extra or {}) do w[k] = v end
    widgets[path] = w
    return w
end
function WidgetMT:Get(id)
    if self.kind == "multi" then
        if id == nil then return self.enabled end
        return self.enabled[id] == true
    end
    return self.value
end
function WidgetMT:Set(a, b)
    if self.kind == "multi" and type(a) == "string" then self.enabled[a] = b == true else self.value = a end
    for _, cb in ipairs(self.callbacks) do cb(self) end
end
function WidgetMT:List()
    if self.kind == "multi" then
        local out = {}
        for _, it in ipairs(self.items) do out[#out + 1] = it[1] end
        return out
    end
    return self.items or {}
end
function WidgetMT:ListEnabled()
    local out = {}
    for _, it in ipairs(self.items or {}) do if self.enabled[it[1]] then out[#out + 1] = it[1] end end
    return out
end
function WidgetMT:Update(items, _)
    assert(type(items) == "table", "Update: items")
    self.items, self.enabled = items, {}
    for _, it in ipairs(items) do self.enabled[it[1]] = it[3] == true end
end
function WidgetMT:ForceLocalization(text) assert(type(text) == "string", "ForceLocalization: text"); self.text = text end
function WidgetMT:ToolTip(text) if text ~= nil then assert(type(text) == "string", "ToolTip: text"); self.tip = text end return self.tip or "" end
function WidgetMT:SetCallback(cb, force) assert(type(cb) == "function"); self.callbacks[#self.callbacks + 1] = cb; if force then cb(self) end end
function WidgetMT:IsDown() return self.down == true end
function WidgetMT:IsPressed() local p = self.pressed == true; self.pressed = false; return p end
function WidgetMT:Visible(v) if v ~= nil then self.visible = v end return self.visible ~= false end

local GroupMT = {}
GroupMT.__index = GroupMT
local function group_of(path) return setmetatable({ path = path }, GroupMT) end
function WidgetMT:Gear(name) return group_of(self.path .. "/" .. name) end
function GroupMT:ForceLocalization(text) assert(type(text) == "string") end
function GroupMT:Find(name) return widgets[self.path .. "/" .. name] end
function GroupMT:Switch(name, default, icon)
    assert(type(name) == "string" and type(default) == "boolean", "Switch(name, default)")
    return widget("switch", self.path .. "/" .. name, default)
end
function GroupMT:Bind(name, key, icon)
    assert(type(name) == "string" and math.type(key) == "integer", "Bind(name, key): клавиша обязательна (GOTCHAS, раздел 13)")
    return widget("bind", self.path .. "/" .. name, key)
end
function GroupMT:Slider(name, min, max, default, fmt)
    assert(type(min) == "number" and type(max) == "number" and type(default) == "number", "Slider(name, min, max, default)")
    return widget("slider", self.path .. "/" .. name, default)
end
function GroupMT:Combo(name, items, default)
    assert(type(items) == "table" and math.type(default) == "integer", "Combo(name, items, default)")
    return widget("combo", self.path .. "/" .. name, default, { items = items })
end
function GroupMT:MultiSelect(name, items, expanded)
    assert(type(items) == "table", "MultiSelect(name, items)")
    local w = widget("multi", self.path .. "/" .. name, nil, { items = items, enabled = {} })
    for _, it in ipairs(items) do w.enabled[it[1]] = it[3] == true end
    return w
end
function GroupMT:Label(text, icon) assert(type(text) == "string", "Label(text)"); return widget("label", self.path .. "/" .. text, text) end
function GroupMT:Button(name, cb) assert(type(cb) == "function", "Button(name, callback)"); return widget("button", self.path .. "/" .. name, nil) end
function GroupMT:Input(name, default) return widget("input", self.path .. "/" .. name, default or "") end

Menu.Create = function(a, b, c, d, e)
    assert(type(a) == "string" and type(b) == "string" and type(c) == "string" and type(d) == "string" and type(e) == "string",
        "Menu.Create: пять строк")
    return group_of(table.concat({ a, b, c, d, e }, "/"))
end
Menu.Find = function(a, b, c, d, e, f)
    if a == "SettingsHidden" and f == "Language" then
        return setmetatable({ kind = "combo", value = language_ru and 1 or 0, items = { "en", "ru" }, callbacks = {} }, WidgetMT)
    end
    return widgets[table.concat({ a, b, c, d, e, f }, "/")]
end
Menu.Style = function() return Color(40, 40, 50, 255) end
Menu.Opened = function() return false end

-- ---------------------------------------------------------------- движок, правила, списки
Engine.IsInGame = function() return world.in_game end
Engine.GetLevelNameShort = function() return world.in_game and world.level or "" end
Engine.GetCheatDirectory = function() return (os.getenv("TEMP") or "C:\\Temp") .. "\\dc_smoke_no_such_dir" end
Engine.ExecuteCommand = function(cmd) assert(type(cmd) == "string"); commands[#commands + 1] = cmd end
Engine.RunScript = function(js, panel) assert(type(js) == "string"); return true end
GameRules.GetGameTime = function() return world.t end
GameRules.GetDOTATime = function() return world.t end
GameRules.GetGameState = function() return world.state end
GameRules.GetMatchID = function() return world.match_id end
GameRules.GetGameEndTime = function() return 0 end
GameRules.GetLobbyObjectJson = function() return '{"custom_difficulty": 2}' end
GlobalVars.GetCurTime = function() return world.t end
Heroes.GetLocal = function() return world.in_game and world.hero or nil end
Players.GetLocal = function() return world.in_game and world.player or nil end
Players.GetAll = function() return { world.player } end
local function all_npcs()
    local out = {}
    for _, e in ipairs(world.ents) do if e.kind == "npc" then out[#out + 1] = e end end
    return out
end
NPCs.GetAll = all_npcs
Heroes.GetAll = function()
    local out = {}
    for _, e in ipairs(world.ents) do if e.kind == "npc" and e.is_hero then out[#out + 1] = e end end
    return out
end
Entities.GetAll = function() return world.ents end
Entities.Contains = function(e) return type(e) == "table" and world.by_idx[e.idx] == e end
local function in_radius(pos, radius, team, team_type, heroes_only)
    assert(type(pos) == "table" and type(radius) == "number" and team ~= nil and team_type ~= nil, "InRadius(pos, radius, team, teamType)")
    local out = {}
    for _, e in ipairs(world.ents) do
        if e.kind == "npc" and e.alive and (not heroes_only or e.is_hero) then
            local same = e.team == team
            local want = (team_type == Enum.TeamType.TEAM_ENEMY and not same) or (team_type == Enum.TeamType.TEAM_FRIEND and same)
                or team_type == Enum.TeamType.TEAM_BOTH
            if want and e.pos:Distance2D(pos) <= radius then out[#out + 1] = e end
        end
    end
    return out
end
NPCs.InRadius = function(pos, radius, team, team_type) return in_radius(pos, radius, team, team_type, false) end
Heroes.InRadius = function(pos, radius, team, team_type) return in_radius(pos, radius, team, team_type, true) end

-- ---------------------------------------------------------------- сущности
local function is_ent(e) return type(e) == "table" and e.idx ~= nil end
local function need(e, what) assert(is_ent(e), what .. ": аргумент не сущность (" .. tostring(e) .. ")") end
Entity.IsEntity = is_ent
Entity.IsNPC = function(e) return is_ent(e) and e.kind == "npc" end
Entity.IsAbility = function(e) return is_ent(e) and e.kind == "ability" end
Entity.IsPlayer = function(e) return is_ent(e) and e.kind == "player" end
Entity.IsAlive = function(e) need(e, "Entity.IsAlive"); return e.alive == true end
Entity.IsDormant = function(e) need(e, "Entity.IsDormant"); return false end
Entity.GetAbsOrigin = function(e) need(e, "Entity.GetAbsOrigin"); return e.pos:Clone() end
Entity.GetIndex = function(e) need(e, "Entity.GetIndex"); return e.idx end
Entity.Get = function(i) return world.by_idx[i] end
Entity.GetTeamNum = function(e) need(e, "Entity.GetTeamNum"); return e.team end
Entity.IsSameTeam = function(a, b) return a.team == b.team end
Entity.GetHealth = function(e) need(e, "Entity.GetHealth"); return e.hp or 0 end
Entity.GetMaxHealth = function(e) need(e, "Entity.GetMaxHealth"); return e.max_hp or 0 end
Entity.GetClassName = function(e) need(e, "Entity.GetClassName"); return e.class or "" end
Entity.GetUnitName = function(e) need(e, "Entity.GetUnitName"); return e.name end
Entity.GetOwner = function(e) return nil end
Entity.GetRotation = function(e) return Angle(0, 0, 0) end
Entity.GetField = function(e, name) need(e, "Entity.GetField"); assert(type(name) == "string"); return e.fields and e.fields[name] or (name == "m_iCurrentCharges" and e.charges) or nil end

local function need_npc(e, what) assert(is_ent(e) and e.kind == "npc", what .. ": arg is not a NPC (" .. tostring(e and e.kind) .. ")") end
NPC.GetUnitName = function(e) need_npc(e, "NPC.GetUnitName"); return e.name end
NPC.IsHero = function(e) need_npc(e, "NPC.IsHero"); return e.is_hero == true end
NPC.IsConsideredHero = function(e) return e.is_hero == true or e.considered_hero == true end
NPC.IsAncient = function(e) return e.ancient == true end
NPC.IsRanged = function(e)
    if e.ranged ~= nil then return e.ranged end                 -- щупальце: дальность 700, но атаки нет (не дальнее)
    return (e.attack_range or 150) > 300
end
NPC.IsVisible = function(e) return true end
NPC.HasState = function(e, st) need_npc(e, "NPC.HasState"); assert(st ~= nil, "NPC.HasState: состояние nil"); return e.states[st] == true end
NPC.HasModifier = function(e, name) need_npc(e, "NPC.HasModifier"); assert(type(name) == "string"); return e.mods[name] == true end
NPC.GetModifier = function(e, name)       -- объект модификатора есть, только если тест задал время его создания
    local made = e.mod_made and e.mod_made[name]
    if e.mods and e.mods[name] and made then return { name = name, made = made } end
    return nil
end
Modifier.GetCreationTime = function(m) assert(type(m) == "table" and m.made, "Modifier.GetCreationTime: arg is not a Modifier"); return m.made end
NPC.GetModifiers = function(e) return e.mod_list or {} end   -- список модификаторов задаётся явно (mod_list)
NPC.GetMana = function(e) need_npc(e, "NPC.GetMana"); return e.mana end
NPC.GetMaxMana = function(e) need_npc(e, "NPC.GetMaxMana"); return e.max_mana end
NPC.GetAbility = function(e, name) need_npc(e, "NPC.GetAbility"); assert(type(name) == "string"); return e.abilities[name] end
NPC.GetAbilityByIndex = function(e, i) need_npc(e, "NPC.GetAbilityByIndex"); assert(math.type(i) == "integer"); return e.abilities[i] end
NPC.GetItem = function(e, name) need_npc(e, "NPC.GetItem"); return e.items[name] end
NPC.GetItemByIndex = function(e, i) need_npc(e, "NPC.GetItemByIndex"); assert(math.type(i) == "integer"); return e.items[i] end
NPC.GetAttackRange = function(e) need_npc(e, "NPC.GetAttackRange"); return e.attack_range end
NPC.GetAttackRangeBonus = function(e) return 0 end
NPC.GetCastRangeBonus = function(e) return 0 end
NPC.GetHullRadius = function(e) return 24 end
NPC.GetMoveSpeed = function(e) return e.speed end
NPC.GetCurrentLevel = function(e) return e.level or 1 end
NPC.GetMinDamage = function(e) return e.damage end
NPC.GetBonusDamage = function(e) return 0 end
NPC.GetTrueDamage = function(e) return e.damage end
NPC.GetArmorDamageMultiplier = function(e) return 0.8 end
NPC.GetSecondsPerAttack = function(e) return 1.0 end
NPC.GetAttacksPerSecond = function(e) return 1.0 end
NPC.GetAttackAnimPoint = function(e) return 0.3 end
NPC.GetTimeToFace = function(e) return 0.1 end
NPC.IsRunning = function(e) return e.move_to ~= nil end
NPC.IsControllableByPlayer = function(e, pid) need_npc(e, "NPC.IsControllableByPlayer"); return e == world.hero or e.controllable == true end
NPC.IsAttacking = function(e) return e.attack ~= nil end

local function need_ab(a, what) assert(is_ent(a) and a.kind == "ability", what .. ": arg is not an Ability (" .. tostring(a) .. ")") end
Ability.GetName = function(a) need_ab(a, "Ability.GetName"); return a.name end
Ability.GetLevel = function(a) need_ab(a, "Ability.GetLevel"); return a.level end
Ability.IsHidden = function(a) need_ab(a, "Ability.IsHidden"); return a.hidden == true end
Ability.IsActivated = function(a) return true end
Ability.IsPassive = function(a) need_ab(a, "Ability.IsPassive"); return a.behavior == B_PASSIVE end
Ability.IsUltimate = function(a) return a.ult == true end
Ability.IsCastable = function(a, mana)
    need_ab(a, "Ability.IsCastable")
    return a.behavior ~= B_PASSIVE and a.cd <= world.t and (mana or 0) >= a.mana_cost
end
Ability.GetBehavior = function(a) need_ab(a, "Ability.GetBehavior"); return a.behavior end
Ability.GetTargetTeam = function(a) return a.target_team or 0 end
Ability.GetCastPoint = function(a) need_ab(a, "Ability.GetCastPoint"); return a.cast_point end
Ability.GetCastRange = function(a) need_ab(a, "Ability.GetCastRange"); return a.range end
Ability.GetCooldown = function(a) return math.max(0, a.cd - world.t) end
Ability.GetCooldownLength = function(a) return a.cd_len end
Ability.GetManaCost = function(a) return a.mana_cost end
Ability.GetToggleState = function(a) return false end
Ability.IsInAbilityPhase = function(a) need_ab(a, "Ability.IsInAbilityPhase"); return a.phase == true end
-- модификатор в макете — таблица { name, caster, ability, duration }
local function need_mod(m, what) assert(type(m) == "table" and type(m.name) == "string", what .. ": arg is not a Modifier") end
Modifier.GetName = function(m) need_mod(m, "Modifier.GetName"); return m.name end
Modifier.GetCaster = function(m) need_mod(m, "Modifier.GetCaster"); return m.caster end
Modifier.GetAbility = function(m) need_mod(m, "Modifier.GetAbility"); return m.ability end
Modifier.GetDuration = function(m) need_mod(m, "Modifier.GetDuration"); return m.duration or -1 end
Ability.GetLevelSpecialValueFor = function(a, key, lvl)
    need_ab(a, "Ability.GetLevelSpecialValueFor")
    assert(type(key) == "string" and (lvl == nil or math.type(lvl) == "integer"), "GetLevelSpecialValueFor(ability, name, lvl): lvl — целое")
    return a.specials[key] or 0
end
local script                         -- таблица колбэков проверяемого скрипта (заполняется в run)
local CAST_ORDER = { CastNoTarget = "DOTA_UNIT_ORDER_CAST_NO_TARGET", CastTarget = "DOTA_UNIT_ORDER_CAST_TARGET",
    CastPosition = "DOTA_UNIT_ORDER_CAST_POSITION", Toggle = "DOTA_UNIT_ORDER_CAST_TOGGLE" }
local function cast(kind)
    return function(a, ...)
        need_ab(a, "Ability." .. kind)
        orders[kind] = (orders[kind] or 0) + 1
        order_count = order_count + 1
        a.cd = world.t + a.cd_len
        world.hero.mana = math.max(0, world.hero.mana - a.mana_cost)
        -- любое применение бьёт всех врагов рядом: волна редеет, и бот доходит до состояний «после боя»
        for _, e in ipairs(world.enemies or {}) do
            if e.alive and e.pos:Distance2D(world.hero.pos) <= 900 then
                e.hp = e.hp - 130
                if e.hp <= 0 then e.alive, e.hp = false, 0 end
            end
        end
        -- Как в игре (второй тест, 2026-12-09): каст через Ability.Cast* приходит в OnUnitOrderAdded БЕЗ
        -- идентификатора, хотя скрипт его передаёт, и дважды. Скрипт принимал свой каст за чужой приказ.
        if script and script.OnUnitOrderAdded then
            local data = { player = world.player, order = Enum.UnitOrder[CAST_ORDER[kind]], target = nil, position = Vector(0, 0, 0),
                ability = a, orderIssuer = Enum.PlayerOrderIssuer.DOTA_ORDER_ISSUER_PASSED_UNIT_ONLY, npc = world.hero,
                queue = false, showEffects = false, identifier = "" }
            script.OnUnitOrderAdded(data)
            script.OnUnitOrderAdded(data)
        end
    end
end
Ability.CastNoTarget, Ability.CastTarget, Ability.CastPosition, Ability.Toggle = cast("CastNoTarget"), cast("CastTarget"), cast("CastPosition"), cast("Toggle")

Hero.GetAbilityPoints = function(h) return 0 end
Hero.GetCurrentXP = function(h) return 1000 end
Hero.GetPrimaryAttribute = function(h) return 2 end
Player.GetTeamData = function(p) return { selected_hero_id = 25 } end
Player.GetPlayerData = function(p) return { valid = true, fakeClient = false, connectionState = 2 } end
Player.GetPlayerID = function(p) return 0 end
Player.GetTotalGold = function(p) return 1500 end
Player.PrepareUnitOrders = function(player, kind, target, pos, ab, issuer, unit, queue, effects, callback, fast, id)
    assert(player == world.player, "PrepareUnitOrders: player")
    assert(math.type(kind) == "integer", "PrepareUnitOrders: тип приказа — целое")
    assert(type(pos) == "table" and pos.x == pos.x and pos.y == pos.y, "PrepareUnitOrders: pos (NaN или nil)")
    -- управляемый юнит игрока (голем сувенира): умеет только ходить и атаковать
    if unit ~= world.hero and type(unit) == "table" and unit.controllable then
        local O = Enum.UnitOrder
        assert(not callback, "PrepareUnitOrders: приказ голему не должен идти через колбэки приказов")
        unit.orders = (unit.orders or 0) + 1
        unit.move_to, unit.attack = nil, nil
        if kind == O.DOTA_UNIT_ORDER_MOVE_TO_POSITION then
            unit.move_to = Vector(pos.x, pos.y, 128)
        elseif kind == O.DOTA_UNIT_ORDER_ATTACK_TARGET and target then
            need_npc(target, "PrepareUnitOrders: цель атаки голема")
            unit.attack = target
        else
            error("PrepareUnitOrders: голем умеет только ходить и атаковать (приказ " .. kind .. ")")
        end
        return
    end
    assert(unit == world.hero, "PrepareUnitOrders: issuer_npc")
    -- приказ с callback = true проходит через OnPrepareUnitOrders и приходит в OnUnitOrderAdded со своим
    -- идентификатором, как в игре: без этого скрипт считал каждый свой приказ отменённым чужим фильтром
    if callback and script then
        local data = { player = player, order = kind, target = target, position = pos, ability = ab, orderIssuer = issuer,
            npc = unit, queue = queue, showEffects = effects, identifier = id }
        if script.OnPrepareUnitOrders and script.OnPrepareUnitOrders(data) == false then return end
        if script.OnUnitOrderAdded then script.OnUnitOrderAdded(data) end
    end
    orders[kind] = (orders[kind] or 0) + 1
    order_count = order_count + 1
    local hero, O = world.hero, Enum.UnitOrder
    -- задержка приказа (только где сценарий её задал, world.order_lag): в игре приказ доходит и герой
    -- разворачивается не сразу; до тех пор он делает то, что делал
    if world.order_lag and (kind == O.DOTA_UNIT_ORDER_MOVE_TO_POSITION or kind == O.DOTA_UNIT_ORDER_STOP
        or kind == O.DOTA_UNIT_ORDER_HOLD_POSITION) then
        local to = (kind == O.DOTA_UNIT_ORDER_MOVE_TO_POSITION and pos) and Vector(pos.x, pos.y, 128) or nil
        -- (тот же приказ ещё раз не откладывает уже идущий: ни ждущий, ни исполняемый)
        local h = assert(world.hero, "PrepareUnitOrders: героя нет")
        local same_as
        if h.pending then same_as = h.pending.move_to else same_as = h.move_to end
        if to and same_as and same_as:Distance2D(to) < 60 then return end
        h.pending = { at = world.t + world.order_lag, move_to = to }
        return
    end
    hero.move_to, hero.attack = nil, nil
    if kind == O.DOTA_UNIT_ORDER_MOVE_TO_POSITION or kind == O.DOTA_UNIT_ORDER_ATTACK_MOVE then
        hero.move_to = Vector(pos.x, pos.y, 128)
    elseif kind == O.DOTA_UNIT_ORDER_MOVE_TO_TARGET and target then
        hero.move_to = target.pos:Clone()
    elseif kind == O.DOTA_UNIT_ORDER_ATTACK_TARGET and target then
        need_npc(target, "PrepareUnitOrders: цель атаки")
        hero.attack = target
    elseif kind == O.DOTA_UNIT_ORDER_PICKUP_ITEM then
        assert(type(target) == "table" and target.kind == "physical", "PrepareUnitOrders: поднять можно только предмет с пола")
        hero.pickup = target                  -- герой идёт к предмету и берёт его (см. simulate)
        hero.move_to = target.pos:Clone()
    end
end
-- предметы на полу: сущности kind = "physical" с полем item = { name, owner }
PhysicalItems.GetAll = function()
    local out = {}
    for _, e in ipairs(world.ents) do if e.kind == "physical" and e.alive then out[#out + 1] = e end end
    return out
end
PhysicalItems.Contains = function(e) return type(e) == "table" and e.kind == "physical" and e.alive == true end
PhysicalItem.GetItem = function(e) assert(type(e) == "table" and e.kind == "physical", "PhysicalItem.GetItem: не предмет на полу"); return e.item end
Item.GetPlayerOwnerID = function(i) assert(type(i) == "table" and i.kind == "ability", "Item.GetPlayerOwnerID: не предмет"); return i.owner or -1 end
Hero.GetPlayerID = function(h) return h == world.hero and 0 or 1 end
Player.AttackTarget = function(player, unit, target) order_count = order_count + 1; world.hero.attack = target end
NPC.MoveTo = function(unit, pos) order_count = order_count + 1; unit.move_to = Vector(pos.x, pos.y, 128) end

GridNav.IsTraversable = function(pos) assert(type(pos) == "table" and pos.x == pos.x, "GridNav.IsTraversable: pos"); return true end
GridNav.BuildPath = function(a, b) return { a, b } end

-- ---------------------------------------------------------------- отрисовка, ввод, хранилище, сеть
for name in pairs(Render) do Render[name] = function() end end
Render.LoadFont = function(name, flags, weight) assert(type(name) == "string"); return 1 end
Render.LoadImage = function(path) assert(type(path) == "string"); return 1 end
Render.TextSize = function(font, size, text) assert(font ~= nil and type(size) == "number" and type(text) == "string", "Render.TextSize(font, size, text)"); return Vec2(#text * 6, size) end
Render.Text = function(font, size, text, pos, color) assert(font ~= nil and type(text) == "string" and type(pos) == "table" and type(color) == "table", "Render.Text(font, size, text, pos, color)") end
Render.ScreenSize = function() return Vec2(1920, 1080) end
local zone_draws = 0                  -- линии и ломаные на земле: так рисуются опасные зоны
Render.PolyLine = function(points, color, thickness)
    assert(type(points) == "table" and #points > 1 and type(color) == "table", "Render.PolyLine(points, color)")
    zone_draws = zone_draws + 1
end
Render.Line = function(a, b, color, thickness)
    assert(type(a) == "table" and type(b) == "table" and type(color) == "table", "Render.Line(a, b, color)")
    zone_draws = zone_draws + 1
end
Render.WorldToScreen = function(v) return Vec2(960 + v.x / 10, 540 - v.y / 10), true end
Input.IsKeyDown = function() return false end
Input.IsKeyDownOnce = function() return false end
Input.GetWorldCursorPos = function() return Vector(400, 0, 128) end
local config = {}
Config.ReadInt = function(file, key, default) local v = config[file .. "/" .. key]; if v == nil then return default end return v end
Config.ReadString = function(file, key, default) local v = config[file .. "/" .. key]; if v == nil then return default or "" end return v end
Config.WriteInt = function(file, key, v) assert(math.type(v) == "integer", "Config.WriteInt: целое"); config[file .. "/" .. key] = v end
Config.WriteString = function(file, key, v) assert(type(v) == "string", "Config.WriteString: строка"); config[file .. "/" .. key] = v end
local requests = {}
HTTP.Request = function(method, url, data, cb)
    assert(type(cb) == "function", "HTTP.Request: callback")
    requests[#requests + 1] = {method=method, url=url, cb=cb}
    return false  -- simulate offline mirrors. Never send requests during tests.
end
-- панели HUD: дерево таблиц; world.hud = nil — HUD нет вовсе (первая часть прогона)
local PanelMT = {}
PanelMT.__index = PanelMT
local function panel(id, classes, children, extra)
    local p = setmetatable({ id = id, classes = {}, children = children or {}, visible = true }, PanelMT)
    for _, c in ipairs(classes or {}) do p.classes[c] = true end
    for _, ch in ipairs(p.children) do ch.parent = p end
    for k, v in pairs(extra or {}) do p[k] = v end
    return p
end
function PanelMT:IsValid() return self.dead ~= true end
function PanelMT:IsVisible() return self.visible end
function PanelMT:SetVisible(v) self.visible = v == true end
function PanelMT:HasClass(c) assert(type(c) == "string", "HasClass: строка"); return self.classes[c] == true end
function PanelMT:GetClassList() local out = {}; for c in pairs(self.classes) do out[#out + 1] = c end table.sort(out); return out end
function PanelMT:GetChildCount() return #self.children end
function PanelMT:GetChild(i) assert(math.type(i) == "integer", "GetChild: целый индекс"); return self.children[i + 1] end
function PanelMT:GetParent() return self.parent end
function PanelMT:GetID() return self.id end
function PanelMT:GetPanelType() return self.kind or "Panel" end
function PanelMT:GetText() return self.text or "" end
function PanelMT:GetImageSrc() return self.src or "" end
function PanelMT:GetBounds() return { x = 100, y = 100, w = 64, h = 64 } end
function PanelMT:FindChildTraverse(id)
    assert(type(id) == "string", "FindChildTraverse: строка")
    for _, ch in ipairs(self.children) do
        if ch.id == id then return ch end
        local found = ch:FindChildTraverse(id)
        if found then return found end
    end
    return nil
end
local function kill(p)
    p.dead = true
    for _, ch in ipairs(p.children) do kill(ch) end
end
-- stage: классы DarkCarnivalGameHUD; objectives: { Тип = выполнено }. Прежнее дерево «умирает» (IsValid() == false):
-- скрипт держит найденные панели в кэше и обязан найти новые
local function build_hud(stage_classes, objectives)
    if world.hud then kill(world.hud) end
    local rows = {}
    for kind, done in pairs(objectives) do
        rows[#rows + 1] = panel("Objective" .. kind, { "DarkCarnival_StageObjective_" .. kind, done and "Complete" or "Pending" })
    end
    local bar = {}
    for i, name in ipairs({ "lina_dragon_slave", "lina_light_strike_array", "lina_laguna_blade" }) do
        bar[i] = panel("Ability" .. i, { "AbilityPanel" }, {
            panel("AbilityImage", {}, {}, { kind = "Image", src = "file://{images}/spellicons/" .. name .. ".png" }) })
    end
    world.hud = panel("DotaHud", {}, {
        panel("DarkCarnivalGameHUD", stage_classes, { panel("StageObjectiveList", {}, rows) }),
        panel("abilities", {}, bar),
        panel("CustomUIRoot", {}, {}),
    })
end
Panorama.GetPanelByName = function(id, is_type)
    assert(type(id) == "string")
    if not world.hud or world.hud.dead then return nil end
    if id == "DotaHud" then return world.hud end
    return world.hud:FindChildTraverse(id)
end
Localizer.Get = function(s) return s end
GC.GetSteamID = function() return "76561198000000001" end
GC.SendMessage = function() end
NetChannel.SendNetMessage = function(name, json) assert(type(name) == "string" and type(json) == "string"); return true end
Log.Write = function(text)
    text = tostring(text)
    log_lines[#log_lines + 1] = text
    if VERBOSE then io.stdout:write("    | ", text, "\n") end
end
print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    Log.Write(table.concat(parts, " "))
end
local real_clock = os.clock            -- настоящие часы: сколько времени уходит на кадр скрипта
rawset(os, "clock", function() return world.clock end)   -- часы скрипта идут вместе с кадрами макета

package.loaded["protobuf"] = {
    decodeToJSONfromObject = function(obj) return type(obj) == "table" and obj.json or "{}" end,
    decodeToJSON = function() return "{}" end,
    encodeFromJSON = function() return { binary = "", size = 0 } end,
}

-- DC_PROFILE=1: счётчики вызовов API за «большую волну» — в игре каждый вызов уходит в C++, их число и есть цена кадра
local PROFILE = os.getenv("DC_PROFILE") == "1"
local api_calls = {}
if PROFILE then
    for _, ns in ipairs(NAMESPACES) do
        for name, fn in pairs(_G[ns]) do
            if type(fn) == "function" then
                local key = ns .. "." .. name
                _G[ns][name] = function(...)
                    api_calls[key] = (api_calls[key] or 0) + 1
                    return fn(...)
                end
            end
        end
    end
    -- методы панелей HUD: FindChildTraverse считается по числу пройденных панелей
    for name, fn in pairs(PanelMT) do
        if type(fn) == "function" then
            local key = "UIPanel:" .. name
            PanelMT[name] = function(...)
                api_calls[key] = (api_calls[key] or 0) + 1
                return fn(...)
            end
        end
    end
end
local function profile_report(title, frames_n)
    local rows, total = {}, 0
    for key, n in pairs(api_calls) do rows[#rows + 1] = { key, n }; total = total + n end
    table.sort(rows, function(a, b) return a[2] > b[2] end)
    io.stdout:write(string.format("%s: вызовов API за кадр %.0f\n", title, total / frames_n))
    for i = 1, math.min(22, #rows) do io.stdout:write(string.format("  %-36s %8.1f\n", rows[i][1], rows[i][2] / frames_n)) end
end

-- ---------------------------------------------------------------- прогон
local errors, seen_err = {}, {}
local function collect_errors(stage)
    for _, line in ipairs(log_lines) do
        if line:find("[DarkCarnival] Error in", 1, true) and not seen_err[line] then
            seen_err[line] = true
            errors[#errors + 1] = stage .. ": " .. line
        end
    end
    log_lines = {}
end

local function call(name, ...)
    local fn = script[name]
    if fn then return fn(...) end
end

-- движение героя и урон по цели атаки: мир отвечает на приказы, иначе бот «застревает» по своим же сторожам
local function simulate()
    local hero = world.hero
    if not hero or not hero.alive then return end
    local prev = hero.pos:Clone()
    if hero.pending and world.t >= hero.pending.at then
        hero.move_to, hero.attack, hero.pending = hero.pending.move_to, nil, nil
    end
    if hero.move_to then
        local d = hero.pos:Distance2D(hero.move_to)
        local step = hero.speed * TICK
        if d <= step then
            hero.pos, hero.move_to = hero.move_to, nil
        else
            hero.pos = Vector(hero.pos.x + (hero.move_to.x - hero.pos.x) / d * step, hero.pos.y + (hero.move_to.y - hero.pos.y) / d * step, 128)
        end
    elseif hero.attack then
        local tgt = hero.attack
        if not tgt.alive then
            hero.attack = nil
        elseif hero.pos:Distance2D(tgt.pos) > hero.attack_range + 60 then
            local d = hero.pos:Distance2D(tgt.pos)
            hero.pos = Vector(hero.pos.x + (tgt.pos.x - hero.pos.x) / d * hero.speed * TICK, hero.pos.y + (tgt.pos.y - hero.pos.y) / d * hero.speed * TICK, 128)
        else
            tgt.hp = tgt.hp - hero.damage * TICK
            if tgt.hp <= 0 then tgt.alive, tgt.hp, hero.attack = false, 0, nil end
        end
    end
    if hero.pickup and hero.pickup.alive and hero.pos:Distance2D(hero.pickup.pos) < 120 then
        hero.pickup.alive, hero.pickup = false, nil       -- предмет поднят
    end
    -- ограда, которой нет в сетке проходимости (как край площадки над лестницей): за x = barrier_x не пройти
    if world.barrier_x and hero.pos.x > world.barrier_x then hero.pos = Vector(world.barrier_x, hero.pos.y, 128) end
    -- стены, которых нет в сетке проходимости (дом на карте-городке, двадцатый тест): отрезок x = w.x от w.y1 до
    -- w.y2; шаг через него не проходит (движок, которому дали точку за домом, ведёт героя в стену)
    for _, w in ipairs(world.walls or {}) do
        if (prev.x - w.x) * (hero.pos.x - w.x) < 0 then
            local cy = prev.y + (hero.pos.y - prev.y) * (w.x - prev.x) / (hero.pos.x - prev.x)
            if cy >= w.y1 and cy <= w.y2 then hero.pos = prev end
        end
    end
    hero.mana = math.min(hero.max_mana, hero.mana + 6 * TICK)
    -- управляемые юниты игрока (голем): ход и атака, как у героя
    for _, u in ipairs(world.ents) do
        if u.controllable and u.alive and u.kind == "npc" then
            if u.move_to then
                local d = u.pos:Distance2D(u.move_to)
                local step = (u.speed or 300) * TICK
                if d <= step then
                    u.pos, u.move_to = u.move_to, nil
                else
                    u.pos = Vector(u.pos.x + (u.move_to.x - u.pos.x) / d * step, u.pos.y + (u.move_to.y - u.pos.y) / d * step, 128)
                end
            elseif u.attack then
                local tgt = u.attack
                local d = u.pos:Distance2D(tgt.pos)
                if not tgt.alive then
                    u.attack = nil
                elseif d > (u.attack_range or 150) + 60 then
                    u.pos = Vector(u.pos.x + (tgt.pos.x - u.pos.x) / d * u.speed * TICK, u.pos.y + (tgt.pos.y - u.pos.y) / d * u.speed * TICK, 128)
                else
                    u.hits = (u.hits or 0) + 1
                end
            end
        end
    end
    -- враги идут к герою
    for _, e in ipairs(world.enemies or {}) do
        if e.alive then
            local d = e.pos:Distance2D(hero.pos)
            if d > 140 then
                e.pos = Vector(e.pos.x + (hero.pos.x - e.pos.x) / d * 200 * TICK, e.pos.y + (hero.pos.y - e.pos.y) / d * 200 * TICK, 128)
            end
        end
    end
end

local spent, spent_frames = 0, 0
local function frame()
    world.t, world.clock = world.t + TICK, world.clock + TICK
    local c0 = real_clock()
    call("OnUpdateEx")
    if world.in_game then call("OnUpdate") end
    call("OnFrame")
    if world.in_game then call("OnDraw") end
    spent, spent_frames = spent + (real_clock() - c0), spent_frames + 1
    simulate()
end
local function frames(n) for _ = 1, n do frame() end end

local function events()
    local hero, foe = world.hero, world.enemies[1]
    assert(hero and foe, "events(): сначала build_match()")
    call("OnParticleCreate", { index = 501, name = "rolling_globe_drop", fullName = "particles/gameplay/rolling_globe_drop.vpcf",
        entity = hero, entity_id = hero.idx, entityForModifiers = hero, entity_for_modifiers_id = hero.idx, attachType = 0, particleNameIndex = 1 })
    call("OnParticleUpdate", { index = 501, controlPoint = 0, position = Vector(100, 100, 128) })
    call("OnParticleUpdate", { index = 501, controlPoint = 2, position = Vector(0, 1.5, 0) })
    call("OnParticleUpdateFallback", { index = 501, controlPoint = 1, position = Vector(0, 0, 0) })
    call("OnParticleUpdateEntity", { index = 501, controlPoint = 0, entity = hero, entIdx = hero.idx, position = Vector(100, 100, 128) })
    call("OnParticleDestroy", { index = 501, destroyImmediately = true })
    call("OnParticleCreate", { index = 502, name = "unknown_effect", fullName = "particles/unknown_effect.vpcf", entity_id = -1 })
    call("OnParticleDestroy", { index = 502 })
    call("OnLinearProjectileCreate", { handle = 9001, source = foe, origin = foe.pos:Clone(), velocity = Vector(-600, 0, 0),
        maxSpeed = 600, acceleration = Vector(0, 0, 0), distance = 1200, startRadius = 100, endRadius = 100, name = "particles/x.vpcf",
        fowRadius = 0, stickyFowReveal = false, colorGemColor = Vector(0, 0, 0) })
    call("OnLinearProjectileDestroy", { handle = 9001 })
    call("OnUnitAnimation", { unit = hero, sequenceVariant = 0, playbackRate = 1.0, castpoint = 0.3, type = 0, activity = 1503,
        sequence = 1, sequenceName = "attack_anim", lag_compensation_time = 0 })
    call("OnEntityHurt", { source = foe, target = hero, ability = nil, damage = 55 })
    call("OnChatEvent", { type = 21, value = 0, playerid_1 = 0, playerid_2 = -1, value2 = 0, value3 = 0 })
    call("OnChatEvent", { type = 83, value = 0, playerid_1 = 0, playerid_2 = -1, value2 = 0, value3 = 0 })
    local O, I = Enum.UnitOrder, Enum.PlayerOrderIssuer
    local prep = call("OnPrepareUnitOrders", { player = world.player, order = O.DOTA_UNIT_ORDER_MOVE_TO_POSITION, target = nil,
        position = Vector(500, 500, 128), ability = nil, orderIssuer = I.DOTA_ORDER_ISSUER_PASSED_UNIT_ONLY, npc = hero,
        queue = false, showEffects = false, identifier = "dodger" })
    assert(prep ~= false, "OnPrepareUnitOrders не должен отменять чужой приказ")
    call("OnUnitOrderAdded", { player = world.player, order = O.DOTA_UNIT_ORDER_MOVE_TO_POSITION, position = Vector(500, 500, 128),
        npc = hero, identifier = "dc_selfplay" })
    call("OnPostReceivedNetMessage", { message_id = 148, msg_object = {} })
    call("OnPostReceivedNetMessage", { message_id = 466, msg_object = {} })
    call("OnPostReceivedNetMessage", { message_id = 12, msg_object = {} })
    assert(call("OnGCMessage", { msg_type = 7388, size = 0, binary_buffer_recv = {} }) ~= false, "OnGCMessage не должен глушить сообщение")
    call("OnEntityDestroy", world.enemies[2])
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64(data)
    local out = {}
    for i = 1, #data, 3 do
        local a, b, c = data:byte(i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local q = { (n >> 18) & 63, (n >> 12) & 63, (n >> 6) & 63, n & 63 }
        out[#out + 1] = B64:sub(q[1] + 1, q[1] + 1) .. B64:sub(q[2] + 1, q[2] + 1)
            .. (b and B64:sub(q[3] + 1, q[3] + 1) or "=") .. (c and B64:sub(q[4] + 1, q[4] + 1) or "=")
    end
    return table.concat(out)
end
-- событие сервера (как ui_notification): имя и поля — целые или строки
local function server_event(name, fields)
    local parts = { "VBKV\0\0\0\0", "\0", name, "\0" }
    for k, v in pairs(fields or {}) do
        if type(v) == "string" then
            parts[#parts + 1] = "\1" .. k .. "\0" .. v .. "\0"
        else
            parts[#parts + 1] = "\2" .. k .. "\0" .. string.pack("<i4", v)
        end
    end
    parts[#parts + 1] = "\11\11"
    call("OnPostReceivedNetMessage", { message_id = 148,
        msg_object = { json = '{"event_name":"' .. name .. '","data":"' .. base64(table.concat(parts)) .. '"}' } })
end

local function set_switch(path, value)
    local w = widgets["Miscellaneous/Other/Dark Carnival/" .. path]
    assert(w, "в меню нет виджета " .. path)
    w:Set(value)
end

-- Сетка проходимости трассы «Одноколёсного дерби» из файлов режима (dota_addons/dark_carnival,
-- maps/events/unicycle_track.vpk, файл unicycle_track.gnv): 64x64 клетки по 64, строки с севера на юг,
-- «#» — не пройти (ограда, настил, деревья), «.» — можно. Начало координат карты — середина сетки.
local UNI_GRID = {
    "..........######################################################",
    "...........#####################################################",
    "............####################################################",
    ".............................................###################",
    ".............................................###################",
    "..............................................##################",
    "...............................................#################",
    "...................................................#############",
    ".....................................................###########",
    "......................................................##########",
    ".......................................................#########",
    ".........................................................#######",
    ".........................................................#######",
    "............#########################.................##########",
    "............#########..######..#######.................#########",
    ".............######..................##.................########",
    ".............######..................##.................########",
    "...............###....................###................#######",
    "..............###......................###................######",
    ".............##..........................##..................###",
    ".............##..........................##...#..............###",
    ".............##..........................######..............###",
    ".............##..........................######..............###",
    ".............##..........................######..............###",
    ".............##..........................########............###",
    ".............##...........................#######.............##",
    ".............####..........................#######............##",
    ".............#####...........................####............###",
    ".............#####............................###............###",
    "..............####.............##.............###............###",
    "..............####............####............####...........###",
    ".............######..........######...........####...........###",
    ".............######..........######............###...........###",
    "..............#####...........#######..........####..........###",
    "..............#####............#######.........####..........###",
    ".............######..............######.........###..........###",
    ".............######..............######.........####.........###",
    "..............#######...........#######.........####.........###",
    "..............########..........#######.........####.........###",
    ".............##########..........######..........###.........###",
    ".............##########..........######..........###.........###",
    "..............########...........######......................###",
    "..............#######............######......................###",
    ".............###.................######......................###",
    ".............###.................######......................###",
    ".............###..................#######....................###",
    "............####...................#######...................###",
    ".....................................######..................###",
    ".....................................######..................###",
    ".....................................######................#####",
    ".....................................######...............######",
    ".....................................######..............#######",
    ".....................................######......##......######.",
    "....................................#######....################.",
    "....................................#######...################..",
    ".....................................######..###############....",
    ".....................................######################.....",
    "..................########################################......",
    ".................#################################..............",
    "................################################................",
    "................###########################.....................",
    "........................................##......................",
    "................................................................",
    "................................................................",
}

local function menu_inventory()
    local counts = {}
    for path, obj in pairs(widgets) do
        if obj.kind ~= "label" and not path:find("/Minigames Helpers/", 1, true) then
            local key = obj.kind .. " " .. path:match("([^/]+)$")
            counts[key] = (counts[key] or 0) + 1
        end
    end
    return counts
end

local classic_menu = {}
local function run(ru, integrated)
    language_ru = ru
    widgets, orders, commands, config = {}, {}, {}, {}
    local tag = ru and "RU" or "EN"
    -- переключатель встроенного «Tightrope Helper» чита: включён, как у пользователя в первом тесте
    widgets["Miscellaneous/Other/Dark Carnival//Minigames Helpers/Tightrope Helper"] =
        setmetatable({ kind = "switch", value = true, callbacks = {} }, WidgetMT)
    -- новый помощник шара во встроенном скрипте чита (2026-12-09): выключен, сценарий м8 его включает
    widgets["Miscellaneous/Other/Dark Carnival//Minigames Helpers/Rolling Globe Helper"] =
        setmetatable({ kind = "switch", value = false, callbacks = {} }, WidgetMT)
    if not integrated then widget("switch", "Miscellaneous/Other/Dark Carnival/Dark Carnival/Version/Classic 2.1", true) end
    requests = {}
    script = dofile(SCRIPT)
    assert(type(script) == "table", "скрипт должен вернуть таблицу колбэков")
    for _, name in ipairs({ "OnUpdate", "OnUpdateEx", "OnDraw", "OnFrame", "OnGameEnd", "OnPrepareUnitOrders" }) do
        assert(type(script[name]) == "function", "нет колбэка " .. name)
    end
    local n = 0
    for _ in pairs(widgets) do n = n + 1 end
    assert(n > 40, "меню не создано")
    local page = ru and "Автоигра" or "Self-Play"
    if not integrated then classic_menu[ru] = menu_inventory() end
    local debug_path = "/Compatibility/Debug Log"
    if integrated then
        local current = menu_inventory()
        for name, count in pairs(classic_menu[ru] or {}) do
            assert((current[name] or 0) >= count, "В 3.6 отсутствует настройка 2.1 " .. name)
        end
        tag = tag .. " 3.6+"
        page = ru and "Бот" or "Autoplay"
        debug_path = "/Compatibility/Brain Trace Logs/Log Settings/Debug Log"
        local root = "Miscellaneous/Other/Dark Carnival/"
        assert(not widgets[root .. "Dark Carnival/Version/Classic 2.1"]:Get())
        assert(widgets[root .. page .. "/Dodger v4/Show Hazard Hitboxes"])
        for _, name in ipairs({"Airlock Routes 2.1", "Wave Tactics 2.1", "Boss Tactics 2.1"}) do
            set_switch(page .. "/What It Does/" .. name, true)
        end
        set_switch(page .. "/Compatibility/Native Dodger", false)
        set_switch((ru and "Лавка" or "Shop") .. "/Auto-Buy/Purchase Planner 2.1", true)
        widgets[root .. page .. "/Self-Play/Exit Positioning"]:Set(0)
    end
    assert(widgets["Miscellaneous/Other/Dark Carnival/" .. page .. "/Self-Play/Enable"], "нет главного тумблера автоигры")

    -- 1. главное меню: игры нет
    world.in_game = false
    frames(40)
    collect_errors(tag .. " меню")
    assert(#requests == 0, "2.1: фоновая загрузка вне режима")

    -- 2. матч: всё выключено, потом включена автоигра
    world.in_game, world.t = true, 60.0
    build_match()
    frames(30)
    assert(order_count == 0, "выключенная автоигра отдала приказ")
    set_switch(page .. debug_path, true)     -- подробный журнал: заодно проверяются его строки
    for path, w in pairs(widgets) do                         -- все модули включены: помощник сборки, статистика, ESP
        if w.kind == "switch" and path:find("/Enable$") and not path:find("/Self%-Play/Enable$") then w:Set(true) end
    end
    set_switch(page .. "/Self-Play/Enable", true)
    frames(420)                        -- ~21 с боя
    events()
    frames(200)
    collect_errors(tag .. " матч 1")
    assert(order_count > 5, "за 30 с боя автоигра отдала приказов: " .. order_count)
    local killed = 0
    for _, e in ipairs(world.enemies) do if not e.alive then killed = killed + 1 end end
    local first_orders, first_killed = order_count, killed

    -- 2б. большая волна: 45 врагов вокруг героя — самый тяжёлый для расчётов случай
    for i = 1, 45 do
        local a = i / 45 * math.pi * 2
        world.enemies[#world.enemies + 1] = npc("npc_dota_dark_carnival_clown_melee", 3,
            world.hero.pos.x + (350 + (i % 5) * 90) * math.cos(a), world.hero.pos.y + (350 + (i % 5) * 90) * math.sin(a),
            { hp = 5000, max_hp = 5000 })
    end
    spent, spent_frames, api_calls = 0, 0, {}
    frames(400)
    collect_errors(tag .. " большая волна")
    local wave_ms = spent / math.max(1, spent_frames) * 1000
    if PROFILE and not ru then profile_report("большая волна (HUD нет)", spent_frames) end

    -- 2в. этап на выживание по HUD: задание Survive, таймер фазы, выход — удержание выхода, доп. задание,
    --     два разных запроса пути за один тик
    for _, e in ipairs(world.enemies) do e.hp = 1200 end
    build_hud({ "combat_survive_arena" }, { Survive = false, GetBackstage = false })
    api_calls = {}
    frames(360)
    if PROFILE and not ru then profile_report("этап Survive (с HUD)", 360) end
    collect_errors(tag .. " этап Survive")
    local survive_orders = order_count
    -- 2в'. до конца этапа 5 секунд, выход закрыт, а до точки ожидания у выхода не дойти (ограда): бот
    --      остаётся там, куда дошёл, и дерётся оттуда, а не ломится в закрытую дверь (второй тест в игре)
    do
        local left_was = world.gamemode.fields.m_nPhaseTimeLeft
        world.gamemode.fields.m_nPhaseTimeLeft = 5
        world.hero.pos = Vector(1800, 400, 128)             -- в нескольких шагах от закрытой двери (до выхода 800)
        world.hero.move_to, world.hero.attack = nil, nil
        for _, e in ipairs(world.enemies) do e.alive = false end
        world.barrier_x = world.hero.pos.x + 150
        frames(70)
        world.barrier_x = nil
        local held = false
        for _, line in ipairs(log_lines) do
            if line:find("exit hold out of reach", 1, true) then held = true end
        end
        assert(held, "выход закрыт, до точки ожидания не дойти: бот не остановился держать позицию")
        -- 2в''. у закрытой двери, до конца этапа 12 с, врагов нет: бот ждёт и ставит тотемы (просьба пользователя,
        --       семнадцатый тест: «стоит у выхода — пусть спамит тотемами»)
        world.gamemode.fields.m_nPhaseTimeLeft = 12
        world.hero.pos = Vector(2450, 400, 128)
        world.hero.move_to, world.hero.attack = nil, nil
        world.hero.mana = world.hero.max_mana               -- (ниже 35% маны бот тотемы не тратит)
        local ward = ability("venomancer_plague_ward", { behavior = B_POINT, cast_point = 0.3, range = 850, cd_len = 5, mana_cost = 20 })
        world.hero.abilities[4], world.hero.abilities.venomancer_plague_ward = ward, ward
        frames(60)
        local spam = false
        for _, line in ipairs(log_lines) do
            if line:find("idle cast venomancer_plague_ward", 1, true) then spam = true end
        end
        world.hero.abilities[4], world.hero.abilities.venomancer_plague_ward = nil, nil
        assert(spam, "у выхода: бот ждёт, а тотемы не ставит")
        world.gamemode.fields.m_nPhaseTimeLeft = left_was
        collect_errors(tag .. " закрытый выход")
    end
    -- 2г. таймер вышел, выход открыт: бот идёт за кулисы
    world.gamemode.fields.m_nPhaseTimeLeft = 0
    build_hud({ "combat_survive_arena" }, { Survive = true, GetBackstage = false })
    -- на пути к выходу (он справа, x = 2600) ограда, которой нет в сетке: бот должен заметить, что стоит,
    -- и пойти в обход (метки стены, обход края, маршрут движка) — первый тест в игре, 2026-12-08.
    -- Остаток волны убран: проверяется ограда, а не толпа (сколько её доживёт, зависит от того, на кого
    -- бот тратит ульту)
    for _, e in ipairs(world.enemies) do e.alive = false end
    world.barrier_x = world.hero.pos.x + 150
    frames(200)
    world.barrier_x = nil
    local noticed = false
    for _, line in ipairs(log_lines) do
        if line:find("engine route", 1, true) or line:find("walk blocked", 1, true) or line:find("skirt", 1, true)
            or line:find("stuck going", 1, true) or line:find("narrow bridge", 1, true) then
            noticed = true
        end
    end
    assert(noticed, "бот упирается в ограду на пути к выходу и не ищет обход")
    collect_errors(tag .. " выход открыт")
    -- 2г'. выход открыт, а на полу в 1500 от героя книга (item_dark_carnival_attribute_tome_pickup, даёт статы
    --      навсегда): бот сначала поднимает её (шестой тест в игре: книгу оставили лежать)
    do
        local hero = assert(world.hero, "сценарий книги: героя нет")
        hero.move_to, hero.attack = nil, nil
        local hp0 = hero.pos:Clone()
        local tome = add({ kind = "physical", name = "", team = 0, alive = true, pos = Vector(hp0.x - 1400, hp0.y + 500, 128),
            item = ability("item_dark_carnival_attribute_tome_pickup", { owner = -1 }) })
        frames(160)
        assert(not tome.alive, string.format("выход открыт, книга на полу не поднята (до неё %.0f)", hero.pos:Distance2D(tome.pos)))
        -- герой обратно у выхода, как без книги: дальше сценарии рассчитаны на это место
        hero.pos, hero.move_to = hp0:Clone(), nil
        frames(20)
        collect_errors(tag .. " книга на полу")
    end
    -- 2д. за кулисами: лавка, плита; затем новая HUD-панель (старая «умерла», как при пересоздании интерфейса)
    build_hud({ "Airlock" }, { GoShopping = false, StandOnPressurePlate = false })
    frames(240)
    collect_errors(tag .. " за кулисами")
    -- 2д'. герой стоит «готовым» на плите рядом с лавкой, союзник открывает лавку (событие приходит всем, без
    --      номера игрока): бот не принимает чужую лавку за свою и с плиты не сходит (третий тест в игре: сходил
    --      и возвращался каждые две секунды)
    do
        local hero = assert(world.hero, "сценарий чужой лавки: героя нет")
        local keeper
        for _, e in ipairs(world.ents) do
            if e.name == "npc_dota_dark_carnival_funhouse_event_npc_funhouse_shopkeeper" then keeper = e end
        end
        assert(keeper, "в макете нет лавочника")
        hero.pos = Vector(keeper.pos.x + 200, keeper.pos.y, 128)
        hero.move_to, hero.attack = nil, nil
        hero.mods.modifier_dark_carnival_pressure_plate_standing = true
        frames(90)                         -- своя лавка давно закрыта, свой клик по лавочнику — тоже давно
        local function shop_tasks()
            local n = 0
            for _, line in ipairs(log_lines) do
                if line:find("task shop", 1, true) then n = n + 1 end
            end
            return n
        end
        local before = shop_tasks()
        server_event("interact_event_npc", { event_npc_name = keeper.name, entindex_event_npc = keeper.idx })
        frames(30)
        assert(shop_tasks() == before, "бот принял лавку союзника за свою (стоя на плите рядом с лавочником)")
        hero.mods.modifier_dark_carnival_pressure_plate_standing = nil
        collect_errors(tag .. " чужая лавка")
    end
    -- 2д''. в шлюзе с NPC, разговор с которым по HUD уже выполнен (восемнадцатый тест: чит перезагрузил скрипты
    --       посреди шлюза, записи о визитах пропали, и бот стоял у Брызгуна, повторно диалог не открывающего, пока
    --       игрок не отвёл его на плиту). Бот к нему не идёт
    do
        local hero = assert(world.hero, "сценарий выполненного разговора: героя нет")
        build_hud({ "Airlock" }, { GoShopping = true, TalkToEventNPC = true, StandOnPressurePlate = false })
        local splashy = npc("npc_dota_dark_carnival_funhouse_event_npc_splashy", 2, hero.pos.x + 500, hero.pos.y + 300, { hp = 1, max_hp = 1 })
        local function talks()
            local n = 0
            for _, line in ipairs(log_lines) do
                if line:find("task talk splashy", 1, true) then n = n + 1 end
            end
            return n
        end
        local before = talks()
        frames(60)
        splashy.alive = false
        assert(talks() == before, "бот идёт говорить с NPC, хотя задание «Поговорите» по HUD уже выполнено")
        -- NPC, у которого диалог не открывается: бот у него не стоит до 11-секундного предела
        build_hud({ "Airlock" }, { GoShopping = true, TalkToEventNPC = false, StandOnPressurePlate = false })
        local ditto = npc("npc_dota_dark_carnival_funhouse_event_npc_ditto", 2, hero.pos.x - 400, hero.pos.y + 200, { hp = 1, max_hp = 1 })
        local gave_up = false
        for _ = 1, 150 do
            frame()
            for i = #log_lines, math.max(1, #log_lines - 20), -1 do
                if log_lines[i]:find("talk timeout npc_dota_dark_carnival_funhouse_event_npc_ditto", 1, true) then gave_up = true end
            end
            if gave_up then break end
        end
        ditto.alive = false
        assert(gave_up, "бот стоит у NPC без диалога дольше 7 с")
        collect_errors(tag .. " выполненный разговор")
    end
    kill(world.hud)                    -- интерфейс пересоздаётся: 20 кадров панелей нет вовсе
    frames(20)
    build_hud({ "combat_gauntlet" }, {})
    frames(120)
    collect_errors(tag .. " новый HUD")
    assert(order_count > survive_orders, "после смены этапов бот перестал отдавать приказы")
    kill(world.hud)                    -- HUD нет: и закэшированные скриптом панели этого дерева мертвы
    world.hud = nil

    -- 2е. карта опасных зон: каст врага (событие анимации и опрос), thinker на земле, метка-частица, линейный
    --     снаряд, зона вокруг Р'шана. Зоны рисуются («Draw Danger Zones»), по этому и видно, что они заведены;
    --     после конца атак и ухода Р'шана рисовать должно быть нечего.
    do
        set_switch(page .. "/Compatibility/Draw Danger Zones", true)
        local hero = world.hero
        assert(hero, "сценарий опасных зон: героя нет")
        local giant = npc("npc_dota_dark_carnival_giga_clown", 3, hero.pos.x + 400, hero.pos.y, { hp = 9000, max_hp = 9000 })
        giant.abilities[0] = ability("giga_clown_melee_smash", { phase = true, cast_point = 0.6, range = 300 })
        giant.abilities[1] = ability("dark_carnival_flamethrower", { cast_point = 0.4 })
        world.enemies[#world.enemies + 1] = giant
        local frog = npc("npc_dota_dark_carnival_stun_frog", 3, hero.pos.x - 500, hero.pos.y + 100, { hp = 9000, max_hp = 9000 })
        frog.abilities[0] = ability("dark_carnival_frogmen_tendrils_of_the_deep", { cast_point = 0.5 })
        world.enemies[#world.enemies + 1] = frog
        local roshan = npc("npc_dota_cosmic_roshan", 3, hero.pos.x, hero.pos.y + 500, { hp = 90000, max_hp = 90000 })
        frames(3)
        call("OnUnitAnimation", { unit = giant, sequenceVariant = 0, playbackRate = 1.0, castpoint = 0.6, type = 0, activity = 1510,
            sequence = 3, sequenceName = "smash", lag_compensation_time = 0 })
        frog.abilities[0].phase = true                       -- этот каст увидит только опрос: события анимации нет
        local thinker = npc("npc_dota_thinker", 3, hero.pos.x + 150, hero.pos.y - 150, { hp = 1, max_hp = 1 })
        local pie = { name = "modifier_pie_target_thinker", caster = giant, duration = 1.2 }
        call("OnModifierCreate", thinker, pie)
        call("OnModifierCreate", hero, { name = "modifier_phased", caster = hero, duration = 3 })
        call("OnParticleCreate", { index = 601, name = "calldown_marker", fullName = "particles/enemies/calldown_marker.vpcf",
            entity = giant, entity_id = giant.idx, attachType = 0, particleNameIndex = 2 })
        call("OnParticleUpdate", { index = 601, controlPoint = 0, position = Vector(hero.pos.x - 200, hero.pos.y - 200, 128) })
        call("OnParticleUpdate", { index = 601, controlPoint = 1, position = Vector(300, 0, 0) })
        call("OnParticleCreate", { index = 602, name = "cleave_warning", fullName = "particles/enemies/cleave_warning.vpcf",
            entity = giant, entity_id = giant.idx, attachType = 0, particleNameIndex = 3 })
        call("OnParticleUpdate", { index = 602, controlPoint = 0, position = giant.pos:Clone() })
        call("OnParticleUpdate", { index = 602, controlPoint = 1, position = Vector(500, 140, 0) })
        call("OnLinearProjectileCreate", { handle = 9101, source = frog, origin = frog.pos:Clone(), velocity = Vector(900, 0, 0),
            maxSpeed = 900, acceleration = Vector(0, 0, 0), distance = 1000, particleIndex = 5,
            name = "bubble_cannon", fullName = "particles/enemies/bubble_cannon.vpcf", fowRadius = 0, colorGemColor = 0 })
        -- снаряд своего героя и «свой» эффект зоной не становятся
        call("OnLinearProjectileCreate", { handle = 9102, source = hero, origin = hero.pos:Clone(), velocity = Vector(0, 1200, 0),
            distance = 1075, particleIndex = 6, name = "lina_dragon_slave", fullName = "particles/units/heroes/hero_lina/lina_spell_dragon_slave.vpcf" })
        zone_draws = 0
        frames(6)
        assert(zone_draws > 0, "карта опасных зон ничего не нарисовала: угрозы не заведены")
        local seen_zones = zone_draws
        -- атаки кончились, Р'шан ушёл: через несколько секунд зон нет
        giant.abilities[0].phase, frog.abilities[0].phase = false, false
        call("OnModifierDestroy", thinker, pie)
        call("OnParticleDestroy", { index = 601 })
        call("OnParticleDestroy", { index = 602 })
        call("OnLinearProjectileDestroy", { handle = 9101 })
        roshan.alive, thinker.alive = false, false
        frames(100)
        zone_draws = 0
        frames(10)
        assert(zone_draws == 0, "опасные зоны не исчезли после конца атак: рисуется " .. zone_draws)
        collect_errors(tag .. " опасные зоны")
        set_switch(page .. "/Compatibility/Draw Danger Zones", false)
        giant.alive, frog.alive = false, false
        io.stdout:write(string.format("%s: опасные зоны — нарисовано линий за 6 кадров: %d, после конца атак: 0\n", tag, seen_zones))
    end

    -- 2ж. первый тест в игре (2026-12-08): доджер чита пропускал атаки (выключены в его списке), бот сам
    --     заходил в них; Chakram оставался лежать; встроенный помощник канатоходца падал, а бот его ждал.
    local function logged(part)
        for _, line in ipairs(log_lines) do if line:find(part, 1, true) then return true end end
        return false
    end
    do
        local hero = assert(world.hero, "сценарий первого теста: героя нет")
        for _, e in ipairs(world.enemies) do e.alive = false end
        -- а) замах гиганта по месту героя: бот выходит из круга сам (доджер чита молчит)
        local giant = npc("npc_dota_dark_carnival_giga_clown", 3, hero.pos.x - 200, hero.pos.y, { hp = 9000, max_hp = 9000 })
        giant.abilities[0] = ability("giga_clown_melee_smash", { phase = true, cast_point = 0.6, range = 300 })
        world.enemies[#world.enemies + 1] = giant
        local start = hero.pos:Clone()
        frames(12)
        assert(logged("danger: stepping out"), "бот не вышел из круга замаха, который вот-вот упадёт")
        assert(hero.pos:Distance2D(start) > 120, string.format("бот стоит в круге замаха: сдвинулся на %.0f", hero.pos:Distance2D(start)))
        giant.abilities[0].phase, giant.alive = false, false
        frames(60)
        collect_errors(tag .. " выход из атаки")

        -- б) враг за зоной вокруг Р'шана (неуязвимого): бот к нему через зону не идёт
        local p = hero.pos
        local roshan = npc("npc_dota_cosmic_roshan", 3, p.x + 1000, p.y, { hp = 90000, max_hp = 90000 })
        roshan.states[Enum.ModifierState.MODIFIER_STATE_INVULNERABLE] = true
        local clown = npc("npc_dota_dark_carnival_clown_melee", 3, p.x + 1450, p.y, { hp = 50000, max_hp = 50000 })
        world.enemies[#world.enemies + 1] = clown
        local closest = math.huge
        for _ = 1, 40 do
            frame()
            closest = math.min(closest, hero.pos:Distance2D(roshan.pos))
        end
        assert(closest > 650, string.format("бот зашёл в зону Р'шана: %.0f от него", closest))
        assert(logged("danger: held back"), "бот не придержал приказ, ведущий в зону")
        roshan.alive, clown.alive = false, false
        frames(80)
        collect_errors(tag .. " не заходить в зону")

        -- в) Chakram выпущен, где лежит — неизвестно (приказ не наш, скрипт перезагружен), боя рядом нет:
        --    самоигра его зовёт назад
        --    (не сразу: его мог кинуть встроенный скрипт героя, и он ещё летит)
        local back = ability("shredder_return_chakram", { behavior = B_NO_TARGET, cast_point = 0, mana_cost = 0, cd_len = 0 })
        hero.abilities.shredder_return_chakram = back
        hero.mana = hero.max_mana                          -- зовёт назад не нехватка маны
        frames(10)
        assert(not logged("recall chakram"), "чужой Chakram позван назад сразу, ещё в полёте")
        local casts = orders.CastNoTarget or 0
        frames(60)
        assert(logged("recall chakram") and (orders.CastNoTarget or 0) > casts, "Chakram не позван назад")
        back.hidden = true
        hero.abilities.shredder_return_chakram = nil
        frames(10)
        collect_errors(tag .. " Chakram")

        -- в2) Timber Chain: дерево в досягаемости, по пути к нему три врага — цепь летит в это дерево
        local chain = ability("shredder_timber_chain_dc", { behavior = B_POINT, range = 900, cast_point = 0.3,
            specials = { radius = 225 } })
        hero.abilities.shredder_timber_chain_dc = chain
        hero.mana = hero.max_mana
        local hp0 = hero.pos
        local tree = add({ kind = "tree", name = "tree", team = 0, pos = Vector(hp0.x + 700, hp0.y, 128), alive = true })
        local along = {}
        for i, off in ipairs({ { 250, 30 }, { 400, -40 }, { 550, 0 } }) do
            along[i] = npc("npc_dota_dark_carnival_clown_melee", 3, hp0.x + off[1], hp0.y + off[2], { hp = 50000, max_hp = 50000 })
            world.enemies[#world.enemies + 1] = along[i]
        end
        local trees_in_radius = Trees.InRadius
        Trees.InRadius = function(pos, r, active)
            assert(type(r) == "number" and active == true, "Trees.InRadius(pos, radius, active)")
            return { tree }
        end
        local position_casts = orders.CastPosition or 0
        frames(14)
        Trees.InRadius = trees_in_radius
        assert(logged("cast timber chain") and (orders.CastPosition or 0) > position_casts, "Timber Chain не брошен в дерево с врагами по пути")
        for _, e in ipairs(along) do e.alive = false end
        hero.abilities.shredder_timber_chain_dc = nil
        frames(10)
        collect_errors(tag .. " Timber Chain")

        -- в3) Firesnap Cookie на себя — прыжок на 425 вперёд (герой смотрит вдоль +x): враги за спиной —
        --     не прыгает, враги там, куда приземлится, — прыгает
        local cookie = ability("snapfire_firesnap_cookie", { behavior = B_UNIT, cast_point = 0.2, range = 650, cd_len = 18,
            specials = { jump_horizontal_distance = 425, impact_radius = 300 } })
        hero.abilities[4], hero.abilities.snapfire_firesnap_cookie = cookie, cookie
        local saved_cd = {}
        for i = 0, 3 do saved_cd[i] = hero.abilities[i].cd; hero.abilities[i].cd = world.t + 9999 end
        hero.mana = hero.max_mana
        local hp1 = hero.pos:Clone()
        local behind = {
            npc("npc_dota_dark_carnival_clown_melee", 3, hp1.x - 300, hp1.y, { hp = 50000, max_hp = 50000, speed = 0 }),
            npc("npc_dota_dark_carnival_clown_melee", 3, hp1.x - 350, hp1.y + 40, { hp = 50000, max_hp = 50000, speed = 0 }),
        }
        for _, e in ipairs(behind) do world.enemies[#world.enemies + 1] = e end
        local self_casts = orders.CastTarget or 0
        frames(20)
        assert((orders.CastTarget or 0) == self_casts, "Cookie прыгнул от врагов: они за спиной")
        for _, e in ipairs(behind) do e.alive = false end
        local p2 = hero.pos
        local ahead = {
            npc("npc_dota_dark_carnival_clown_melee", 3, p2.x + 425, p2.y, { hp = 50000, max_hp = 50000 }),
            npc("npc_dota_dark_carnival_clown_melee", 3, p2.x + 450, p2.y + 60, { hp = 50000, max_hp = 50000 }),
        }
        for _, e in ipairs(ahead) do world.enemies[#world.enemies + 1] = e end
        frames(20)
        assert((orders.CastTarget or 0) > self_casts, "Cookie не прыгнул во врагов перед героем")
        for _, e in ipairs(ahead) do e.alive = false end
        for i = 0, 3 do hero.abilities[i].cd = saved_cd[i] end
        hero.abilities[4], hero.abilities.snapfire_firesnap_cookie = nil, nil
        frames(10)
        collect_errors(tag .. " Firesnap Cookie")

        if integrated then
            set_switch(page .. "/What It Does/Wave Tactics 2.1", false)
            set_switch(page .. "/What It Does/Boss Tactics 2.1", false)
            set_switch(page .. "/Compatibility/Native Dodger", true)
            set_switch(page .. "/Self-Play/Exit Positioning", 3)
            frames(5)
        end
        -- в4) абуз Power Treads: герой силовой, на время замаха заклинания PT уходят в интеллект, после — обратно
        local CYCLE = { [0] = 2, [2] = 1, [1] = 0 }        -- сила -> интеллект -> ловкость -> сила
        local pt = ability("item_power_treads", { behavior = B_NO_TARGET, cast_point = 0, mana_cost = 0, cd_len = 0, attr = 0 })
        hero.items.item_power_treads = pt
        local get_stats, cast_nt, primary = PowerTreads.GetStats, Ability.CastNoTarget, Hero.GetPrimaryAttribute
        PowerTreads.GetStats = function(item) return item.attr end
        Ability.CastNoTarget = function(a, ...)
            if a == pt then a.attr = CYCLE[a.attr]; return end
            return cast_nt(a, ...)
        end
        Hero.GetPrimaryAttribute = function() return 0 end
        for i = 0, 3 do hero.abilities[i].cd = world.t + 9999 end
        local lsa = hero.abilities[1]                       -- Light Strike Array: замах 0.45
        lsa.cd = 0
        hero.mana = hero.max_mana
        local p3 = hero.pos
        local pack = {}
        for i = 1, 3 do
            pack[i] = npc("npc_dota_dark_carnival_clown_melee", 3, p3.x + 380 + i * 30, p3.y + i * 20, { hp = 50000, max_hp = 50000 })
            world.enemies[#world.enemies + 1] = pack[i]
        end
        local saw_int = false
        for _ = 1, 40 do
            frame()
            if pt.attr == 2 then saw_int = true end
        end
        assert(saw_int, "PT не ушли в интеллект на время каста")
        assert(pt.attr == 0, "PT не вернулись в силу после каста: атрибут " .. tostring(pt.attr))
        for _, e in ipairs(pack) do e.alive = false end
        for i = 0, 3 do hero.abilities[i].cd = saved_cd[i] end
        PowerTreads.GetStats, Ability.CastNoTarget, Hero.GetPrimaryAttribute = get_stats, cast_nt, primary
        hero.items.item_power_treads = nil
        frames(10)
        collect_errors(tag .. " Power Treads")

        -- г0) канатоходец: наша отметка «готов» пропала, пока герой стоял один на своей плите, — занавес открыт (из
        --     скрипта v2.4.3 другого автора). Бот идёт на канат к логическому юниту, а не ищет стартовую плиту
        do
            build_hud({}, {})
            frames(3)
            build_hud({ "bonus_tight_rope" }, {})
            local hero_at = hero.pos:Clone()
            local mates_at = {}
            for i, m in ipairs(world.allies) do mates_at[i] = m.pos; m.pos = Vector(-14000 - 900 - i * 200, -2900, 128) end
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-14000, -2000, 128)
            local p37 = hero.pos:Clone()
            local logic = npc("npc_dota_dark_carnival_tight_rope", 2, p37.x + 1500, p37.y, { hp = 1, max_hp = 1 })
            frames(5)                                   -- (бот находит логический юнит каната, пока ищет плиту)
            hero.move_to = nil                          -- (без перестановки: прыжок героя — тоже признак)
            hero.mods.modifier_dark_carnival_tight_rope_ready = true
            frames(10)
            local pad = hero.pos:Clone()
            hero.mods.modifier_dark_carnival_tight_rope_ready = nil
            frames(40)
            local moved = hero.pos.x - pad.x
            logic.alive = false
            for i, m in ipairs(world.allies) do m.pos = mates_at[i] end
            hero.pos, hero.move_to, hero.attack = hero_at, nil, nil
            build_hud({}, {})
            frames(5)
            assert(logged("rope curtain open: ready mark dropped on the pad"), "канат: пропавшая на плите отметка «готов» не замечена")
            assert(moved > 300, string.format("канат: занавес открыт, а бот не идёт на канат (сдвинулся на %.0f)", moved))
            collect_errors(tag .. " канат: занавес открыт")
        end

        if integrated then
            set_switch(page .. "/What It Does/Wave Tactics 2.1", true)
            set_switch(page .. "/What It Does/Boss Tactics 2.1", true)
            set_switch(page .. "/Compatibility/Native Dodger", false)
            set_switch(page .. "/Self-Play/Exit Positioning", 0)
        end
        -- г) канатоходец: встроенный помощник включён, но приказов не отдаёт (его скрипт упал) — бот идёт сам;
        --    пока помощник отдаёт приказы, бот ему не мешает
        build_hud({ "bonus_tight_rope" }, {})
        -- союзники уже идут по канату, а наш герой не на нём: заход начался без нас (по таймеру),
        -- искать стартовую кнопку незачем
        local ally = world.allies[1]
        ally.mods.modifier_dark_carnival_walking_tight_rope = true
        -- союзник с отметкой «иду по канату» стоит на месте: он на своей стартовой плите (отметку дают уже
        -- там), заход ещё не начался — бот не должен решить, что опоздал (четвёртый тест в игре: решил и
        -- простоял все 45 секунд подготовки)
        frames(25)
        assert(not logged("started without us"), "союзник стоит на стартовой плите каната, а бот решил, что заход начался без него")
        -- союзник пошёл по канату (сдвинулся на 400): вот теперь заход начался без нас
        ally.pos = Vector(ally.pos.x + 400, ally.pos.y, 128)
        frames(5)
        local idle_before = order_count
        frames(30)
        assert(order_count == idle_before and logged("started without us"),
            "канат уже пошёл без нас, а бот ищет стартовую кнопку (приказов " .. (order_count - idle_before) .. ")")
        ally.mods.modifier_dark_carnival_walking_tight_rope = nil
        hero.mods.modifier_dark_carnival_walking_tight_rope = true
        local before, rope_start = order_count, hero.pos:Clone()
        frames(60)
        assert(order_count > before and hero.pos:Distance2D(rope_start) > 100,
            "на канате при молчащем помощнике бот стоит (приказов " .. (order_count - before) .. ")")
        local O, I = Enum.UnitOrder, Enum.PlayerOrderIssuer
        local helper = { player = world.player, order = O.DOTA_UNIT_ORDER_MOVE_TO_POSITION, target = nil, ability = nil,
            orderIssuer = I.DOTA_ORDER_ISSUER_PASSED_UNIT_ONLY, npc = hero, queue = false, showEffects = false,
            identifier = "dark_carnival_tightrope" }
        local own_before
        for i = 1, 40 do
            helper.position = Vector(hero.pos.x + 300, hero.pos.y, 128)
            call("OnPrepareUnitOrders", helper)
            call("OnUnitOrderAdded", helper)
            hero.move_to = helper.position:Clone()  -- приказ помощника исполняется
            if i == 10 then own_before = order_count end
            frame()
        end
        assert(order_count == own_before, "бот мешает работающему помощнику канатоходца: своих приказов " .. (order_count - own_before))
        hero.mods.modifier_dark_carnival_walking_tight_rope = nil
        kill(world.hud)
        world.hud = nil
        frames(20)
        collect_errors(tag .. " канатоходец")
        io.stdout:write(tag .. ": выход из атаки, зона Р'шана, Chakram, канатоходец без помощника — OK\n")

        -- д) ящик за пропастью (карта с мостами): по прямой близко, пути нет — бот его не бьёт и не
        --    мечется; ящик на своей стороне разбивает
        for _, e in ipairs(world.enemies) do e.alive = false end
        for _, e in ipairs(world.ents) do                     -- ящики прошлых сценариев не мешают
            if e.name == "npc_dota_crate" then e.alive = false end
        end
        local p0 = hero.pos:Clone()
        local is_traversable = GridNav.IsTraversable
        GridNav.IsTraversable = function(pos)
            return not (pos.x > p0.x + 250 and pos.x < p0.x + 350)
        end
        world.barrier_x = p0.x + 240                          -- и в макете через пропасть не пройти
        local far_crate = npc("npc_dota_crate", 3, p0.x + 600, p0.y, { hp = 1, max_hp = 1 })
        local hit_far = false
        for _ = 1, 40 do
            frame()
            if hero.attack == far_crate then hit_far = true end
        end
        assert(not hit_far, "бот бьёт ящик за пропастью, до которого нет пути")
        local near_crate = npc("npc_dota_crate", 3, p0.x - 300, p0.y + 50, { hp = 1, max_hp = 1 })
        local hit_near = false
        for _ = 1, 60 do
            frame()
            if hero.attack == near_crate or not near_crate.alive then hit_near = true end
        end
        GridNav.IsTraversable, world.barrier_x = is_traversable, nil
        assert(hit_near, "ящик на своей стороне бот не разбил")
        far_crate.alive, near_crate.alive = false, false
        frames(10)
        collect_errors(tag .. " ящик за пропастью")
        io.stdout:write(tag .. ": ящик за пропастью пропущен, ящик рядом разбит — OK\n")

        -- е) толпа больше, чем по силам (режим уклонения), и один отбившийся от неё: здоровый герой бьёт
        --    отбившегося, а не только пятится (во втором тесте герой в уклонении стоял без дела)
        hero.move_to, hero.attack = nil, nil
        local p1 = hero.pos:Clone()
        local pack = {}
        for i = 1, 10 do                                      -- стоят на месте: их нет в world.enemies
            local a = i / 10 * math.pi * 2                    -- в 550: в счёте толпы (900), но не вплотную
            pack[i] = npc("npc_dota_dark_carnival_clown_melee", 3, p1.x - 550 + 60 * math.cos(a), p1.y + 60 * math.sin(a),
                { damage = 150, hp = 5000, max_hp = 5000 })
        end
        local straggler = npc("npc_dota_dark_carnival_clown_melee", 3, p1.x + 320, p1.y, { hp = 5000, max_hp = 5000 })
        -- герой ближнего боя и не танк (как Legion Commander в тесте): дальнобойный сам уходит из радиуса толпы
        local was_range, was_max = hero.attack_range, hero.max_hp
        hero.attack_range, hero.max_hp = 150, 1200
        local hit_straggler = false
        for _ = 1, 80 do
            hero.hp = hero.max_hp                              -- здоровье не падает: проверяем выбор, а не урон
            for i, u in ipairs(pack) do                        -- толпа идёт следом, держась в 550 (как в игре)
                local a = i / 10 * math.pi * 2
                u.pos = Vector(hero.pos.x - 550 + 60 * math.cos(a), hero.pos.y + 60 * math.sin(a), 128)
            end
            frame()
            if hero.attack == straggler then hit_straggler = true end
        end
        hero.attack_range, hero.max_hp, hero.hp = was_range, was_max, was_max
        assert(hit_straggler, "в уклонении от толпы здоровый герой не бьёт отбившегося от неё")
        for _, u in ipairs(pack) do u.alive = false end
        straggler.alive = false
        frames(10)
        collect_errors(tag .. " толпа и отбившийся")
        io.stdout:write(tag .. ": уклонение от толпы, отбившийся побит — OK\n")

        -- ж) «Геройский залп»: пушки — не юниты. Союзник уже сидит в пушке (у него заклинание выстрела) далеко
        --    от нас — бот идёт к пушкам, а не к плите шлюза; место пушки запоминается в конфиге; освободилась —
        --    бот идёт в неё; после выстрела (заклинания нет) не бегает, игра сама вернёт его в пушку
        build_hud({ "bonus_hero_cannonball" }, {})
        hero.move_to, hero.attack = nil, nil
        local gunner = world.allies[2]
        local p2 = hero.pos:Clone()
        local spot1 = Vector(p2.x + 1500, p2.y + 600, 128)
        gunner.pos = spot1:Clone()
        gunner.abilities.dark_carnival_hero_cannonball_fire = ability("dark_carnival_hero_cannonball_fire", { behavior = B_POINT })
        frames(40)
        assert(hero.pos:Distance2D(spot1) < p2:Distance2D(spot1) - 300 and logged("to the cannons"),
            "в «Геройском залпе» бот не идёт к пушкам союзников")
        assert((config["dc_shared/cannon_spots"] or ""):find(string.format("%d,%d", math.floor(spot1.x + 0.5), math.floor(spot1.y + 0.5)), 1, true),
            "место пушки союзника не запомнено")
        gunner.pos = Vector(spot1.x + 900, spot1.y, 128)            -- пересел в другую пушку: первая свободна
        frames(60)
        assert(logged("to a cannon") and hero.pos:Distance2D(spot1) < 120, "бот не дошёл до свободной пушки")
        -- в пушке: мишени — не юниты (сущности с моделью утки), одна из них красная. Выстрел сразу, по паре белых.
        local fire = ability("dark_carnival_hero_cannonball_fire", { behavior = B_POINT, cd_len = 3, mana_cost = 0 })
        local function duck(x, y, model)
            return add({ kind = "prop", name = "", class = "C_DynamicProp", team = 0, alive = true, pos = Vector(x, y, 128),
                fields = { m_ModelName = model } })
        end
        local c0 = hero.pos:Clone()
        local ducks = {
            duck(c0.x + 300, c0.y + 900, "models/props_gameplay/dark_carnival/duck_target.vmdl"),
            duck(c0.x + 360, c0.y + 980, "models/props_gameplay/dark_carnival/duck_target.vmdl"),
            duck(c0.x - 700, c0.y, "models/props_gameplay/dark_carnival/duck_target_red.vmdl"),
        }
        local shots, cast_position = {}, Ability.CastPosition
        Ability.CastPosition = function(a, pos, ...)
            shots[#shots + 1] = pos
            return cast_position(a, pos, ...)
        end
        hero.abilities.dark_carnival_hero_cannonball_fire = fire
        frames(4)
        assert(#shots == 1, "в пушке с мишенями на поле бот не выстрелил сразу (выстрелов " .. #shots .. ")")
        assert(shots[1]:Distance2D(ducks[1].pos) < 150 and shots[1]:Distance2D(ducks[3].pos) > 600,
            "выстрел не по белым уткам")
        assert(logged("cannonball field:"), "нет записи в журнале о том, что стоит на поле")
        -- мишеней не осталось: бот не стреляет наугад, пока не знает, где приземляются герои; союзник
        -- приземлился на поле (стоит без заклинания вдали от пушек) — через 2 с выстрел рядом с этим местом
        for _, d in ipairs(ducks) do world.by_idx[d.idx] = nil end
        for i = #world.ents, 1, -1 do if world.ents[i].kind == "prop" then table.remove(world.ents, i) end end
        fire.cd = 0
        frames(50)
        assert(#shots == 1 and logged("no target"), "без мишеней и без мест приземления бот стреляет наугад")
        local lander = world.allies[1]                                -- сидел в своей пушке, выстрелил, приземлился
        lander.pos = Vector(c0.x - 900, c0.y + 300, 128)
        lander.abilities.dark_carnival_hero_cannonball_fire = ability("dark_carnival_hero_cannonball_fire", { behavior = B_POINT })
        frames(25)
        lander.abilities.dark_carnival_hero_cannonball_fire = nil
        lander.pos = Vector(c0.x + 1100, c0.y + 500, 128)
        frames(80)
        assert(#shots >= 2 and logged("cannon blind") and shots[2]:Distance2D(lander.pos) < 400,
            "без мишеней бот сидит в пушке, хотя знает, где приземлился союзник")
        Ability.CastPosition = cast_position
        hero.abilities.dark_carnival_hero_cannonball_fire = nil      -- выстрелил: летит
        local flight_orders = order_count
        frames(30)
        assert(order_count == flight_orders and logged("in flight"), "после выстрела бот бегает по полю ("
            .. (order_count - flight_orders) .. " приказов)")
        -- ж') семнадцатый тест: мишени — один класс без модели (в игре все 80 читались одинаково), бот бил куда
        --     попало, и по красным уткам тоже. Что за мишень, видно по эффекту попадания (очки / золотые очки /
        --     взрыв); бот запоминает, какой высоты (m_flModelHeight) была мишень в том месте, и дальше бьёт
        --     золотую, а не кучку обычных рядом с красной
        do
            local function target(x, y, mh)
                return add({ kind = "prop", name = "", class = "CDOTA_DarkCarnival_HeroCannonballTarget", team = 0, alive = true,
                    pos = Vector(x, y, 128), fields = { m_flModelHeight = mh } })
            end
            local c1 = hero.pos:Clone()
            local normals = { target(c1.x + 600, c1.y + 900, 60), target(c1.x + 680, c1.y + 960, 60), target(c1.x + 640, c1.y + 1040, 60) }
            local red = target(c1.x + 700, c1.y + 1000, 90)
            local golden = target(c1.x - 900, c1.y + 700, 120)
            -- для обучения: ещё по одной мишени каждого вида, по которым «попали» союзники
            local hit_n, hit_r, hit_g = target(c1.x + 1500, c1.y - 600, 60), target(c1.x + 1600, c1.y - 600, 90), target(c1.x + 1700, c1.y - 600, 120)
            frames(25)                                         -- мишени найдены (поиск раз в секунду)
            call("OnParticleCreate", { index = 9701, name = "hero_cannonball_points_golden", fullName = "particles/gameplay/hero_cannonball_points_golden.vpcf",
                entity = hit_g, entity_id = hit_g.idx, attachType = 0 })
            call("OnParticleCreate", { index = 9702, name = "techies_land_mine_explode", fullName = "particles/units/heroes/hero_techies/techies_land_mine_explode.vpcf",
                entity_id = -1, attachType = 0 })
            call("OnParticleUpdate", { index = 9702, controlPoint = 0, position = hit_r.pos:Clone() })
            call("OnParticleCreate", { index = 9703, name = "hero_cannonball_points", fullName = "particles/gameplay/hero_cannonball_points.vpcf",
                entity_id = -1, attachType = 0 })
            call("OnParticleUpdate", { index = 9703, controlPoint = 0, position = hit_n.pos:Clone() })
            for _, e in ipairs({ hit_n, hit_r, hit_g }) do world.by_idx[e.idx] = nil end
            local shots2, cast_position2 = {}, Ability.CastPosition
            Ability.CastPosition = function(a, pos, ...)
                shots2[#shots2 + 1] = pos
                return cast_position2(a, pos, ...)
            end
            fire.cd = 0
            hero.abilities.dark_carnival_hero_cannonball_fire = fire
            frames(8)
            Ability.CastPosition = cast_position2
            hero.abilities.dark_carnival_hero_cannonball_fire = nil
            assert(logged("cannon: learned"), "пушка: бот не узнаёт виды мишеней по эффектам попаданий")
            assert(#shots2 >= 1 and shots2[1]:Distance2D(golden.pos) < 150, string.format(
                "пушка: выстрел не по золотой мишени (до неё %.0f, до красной %.0f)",
                #shots2 > 0 and shots2[1]:Distance2D(golden.pos) or -1, #shots2 > 0 and shots2[1]:Distance2D(red.pos) or -1))
            for _, e in ipairs(normals) do world.by_idx[e.idx] = nil end
            world.by_idx[red.idx], world.by_idx[golden.idx] = nil, nil
            for i = #world.ents, 1, -1 do if world.ents[i].kind == "prop" then table.remove(world.ents, i) end end
        end
        gunner.abilities.dark_carnival_hero_cannonball_fire = nil
        kill(world.hud)
        world.hud = nil
        frames(10)
        collect_errors(tag .. " Геройский залп")
        io.stdout:write(tag .. ": к пушкам, в свободную пушку, выстрел по уткам (не юнитам), запасной выстрел, полёт без приказов — OK\n")

        -- з) предметы на полу: свой (владелец — наш игрок) бот поднимает приказом, чужой (ближе к нам) не трогает
        hero.move_to, hero.attack = nil, nil
        local p3 = hero.pos:Clone()
        local theirs = add({ kind = "physical", name = "", team = 0, alive = true, pos = Vector(p3.x - 250, p3.y, 128),
            item = ability("item_dark_carnival_affix_axe_berserkers_call_radius", { owner = 1 }) })
        local ours = add({ kind = "physical", name = "", team = 0, alive = true, pos = Vector(p3.x + 500, p3.y + 100, 128),
            item = ability("item_dark_carnival_affix_lina_dragon_slave_dc_damage", { owner = 0 }) })
        frames(80)
        assert(not ours.alive, "свой предмет на полу бот не поднял")
        assert(theirs.alive, "бот поднял чужой предмет")
        theirs.alive = false
        frames(5)
        collect_errors(tag .. " предметы на полу")
        io.stdout:write(tag .. ": свой предмет с пола поднят, чужой оставлен — OK\n")

        -- я) зелья на полу (тринадцатый тест: бот подбирал их на полном здоровье, а выпиваются они сразу при
        --    подборе): на полном здоровье и мане бот проходит мимо, раненый идёт к зелью здоровья, а зелье маны
        --    при полной мане оставляет. Что за дроп, бот читает по модели (поле m_ModelName, как у плит; модели — из
        --    npc_items_custom.txt режима). Поле m_sPickupName в игре не читалось (до восемнадцатого теста все дропы
        --    были «?»): эта строка в client.dll — из данных другого режима
        do
            hero.move_to, hero.attack = nil, nil
            local p5 = hero.pos:Clone()
            local hp_drop = add({ kind = "pickup", class = "CDOTA_DarkCarnival_Pickup", name = "", team = 0, alive = true,
                pos = Vector(p5.x + 400, p5.y, 128), fields = { m_ModelName = "models/props_gameplay/bottle_rejuvenation.vmdl" } })
            local mana_drop = add({ kind = "pickup", class = "CDOTA_DarkCarnival_Pickup", name = "", team = 0, alive = true,
                pos = Vector(p5.x - 300, p5.y, 128), fields = { m_ModelName = "models/props_gameplay/bottle_mango001.vmdl" } })
            hero.hp, hero.mana = hero.max_hp, hero.max_mana
            frames(40)
            assert(logged("drop seen"), "зелья: модели дропов не записаны в журнал")
            assert(not logged("task pickup"), "зелья: бот идёт за зельем на полном здоровье и мане")
            hero.hp = math.floor(hero.max_hp * 0.5)
            local nearest = 99999
            for _ = 1, 60 do
                frame()
                nearest = math.min(nearest, hero.pos:Distance2D(hp_drop.pos))
            end
            assert(nearest < 120, string.format("зелья: раненый бот не дошёл до зелья здоровья (ближе всего %.0f)", nearest))
            assert(hero.pos:Distance2D(mana_drop.pos) > 300 or nearest < 120, "зелья: бот пошёл за зельем маны при полной мане")
            world.by_idx[hp_drop.idx], world.by_idx[mana_drop.idx] = nil, nil
            hp_drop.alive, mana_drop.alive = false, false
            hero.hp = hero.max_hp
            frames(5)
            -- по виду (из скрипта v2.4.3 другого автора): жизнь в 450 берётся раньше мешка золота в 350 (бонус жизни
            -- 420, золота 260: как будто ближе на столько)
            hero.move_to, hero.attack = nil, nil
            local p5b = hero.pos:Clone()
            local heart = add({ kind = "pickup", class = "CDOTA_DarkCarnival_Pickup", name = "", team = 0, alive = true,
                pos = Vector(p5b.x, p5b.y + 450, 128), fields = { m_ModelName = "models/props_gameplay/heart001.vmdl" } })
            local gold = add({ kind = "pickup", class = "CDOTA_DarkCarnival_Pickup", name = "", team = 0, alive = true,
                pos = Vector(p5b.x, p5b.y - 350, 128), fields = { m_ModelName = "models/props_gameplay/gold_bag.vmdl" } })
            local heart_first
            for _ = 1, 50 do
                frame()
                if heart_first == nil then
                    if hero.pos:Distance2D(heart.pos) < 120 then heart_first = true
                    elseif hero.pos:Distance2D(gold.pos) < 120 then heart_first = false end
                end
            end
            world.by_idx[heart.idx], world.by_idx[gold.idx] = nil, nil
            heart.alive, gold.alive = false, false
            frames(5)
            assert(heart_first == true, "дропы по виду: бот пошёл к мешку золота раньше, чем к жизни (" .. tostring(heart_first) .. ")")
            collect_errors(tag .. " зелья на полу")
            io.stdout:write(tag .. ": зелья на полу — только когда нужны — OK\n")
        end

        -- и) босс-герой («кошмарный», за него награда) среди обычных крипов: первый удар — по нему, хотя
        --    крипы ближе и слабее (во втором тесте бот бил крипов, а босс стоял рядом)
        hero.move_to, hero.attack = nil, nil
        local p4 = hero.pos:Clone()
        local mobs = {}
        for i = 1, 3 do
            mobs[i] = npc("npc_dota_dark_carnival_clown_melee", 3, p4.x + 220, p4.y - 120 + i * 60, { hp = 400, max_hp = 600 })
        end
        local tusk = npc("npc_dota_dark_carnival_undead_tusk", 3, p4.x + 430, p4.y, { hp = 9000, max_hp = 9000 })
        local first_hit
        for _ = 1, 60 do
            hero.hp = hero.max_hp
            frame()
            if hero.attack and not first_hit then first_hit = hero.attack end
        end
        assert(first_hit == tusk, "босс-герой рядом, а первый удар по " .. tostring(first_hit and first_hit.name))
        for _, u in ipairs(mobs) do u.alive = false end
        tusk.alive = false
        frames(10)
        collect_errors(tag .. " босс среди крипов")
        io.stdout:write(tag .. ": босс-герой среди крипов выбран первым — OK\n")

        -- к) доп. задание «кнопки»: на ближней кнопке уже стоит союзник — бот встаёт на свободную. И с ролями в
        --    пати тоже (в скрипте v2.4 условие было перепутано: выбиралась занятая кнопка)
        world.gamemode.fields.m_nPhaseTimeLeft = 120
        build_hud({ "combat_survive_arena" }, { Survive = false, GetBackstage = false })
        for _, e in ipairs(world.ents) do
            if e.name == "npc_dota_dark_carnival_rescue_prison" then e.alive = false end
        end
        local p5 = hero.pos:Clone()
        local near_btn = npc("npc_dota_dark_carnival_press_button", 2, p5.x + 350, p5.y, { hp = 1, max_hp = 1 })
        local far_btn = npc("npc_dota_dark_carnival_press_button", 2, p5.x + 500, p5.y + 500, { hp = 1, max_hp = 1 })
        world.allies[1].pos = near_btn.pos:Clone()                   -- стоит на ближней кнопке
        world.allies[2].pos = Vector(p5.x - 4000, p5.y, 128)         -- далеко: в раскладе ролей не участвует
        for _, roles in ipairs({ false, true }) do
            for path, w in pairs(widgets) do if path:find("/Party Roles$") then w:Set(roles) end end
            hero.pos, hero.move_to, hero.attack = p5:Clone(), nil, nil
            frames(120)
            assert(hero.pos:Distance2D(far_btn.pos) < 60, string.format(
                "кнопки (роли в пати %s): бот не встал на свободную кнопку — до неё %.0f, до занятой %.0f",
                tostring(roles), hero.pos:Distance2D(far_btn.pos), hero.pos:Distance2D(near_btn.pos)))
        end
        for path, w in pairs(widgets) do if path:find("/Party Roles$") then w:Set(false) end end
        near_btn.alive, far_btn.alive = false, false
        world.allies[1].pos = Vector(p5.x - 4000, p5.y + 300, 128)
        collect_errors(tag .. " кнопки")

        -- л) доп. задание «круг захвата»: враги у края круга — бот дерётся, не выходя из круга
        hero.pos, hero.move_to, hero.attack = p5:Clone(), nil, nil
        local ring = npc("npc_dota_dark_carnival_capture_point", 2, p5.x + 400, p5.y, { hp = 1, max_hp = 1 })
        local ring_mobs = {}
        for i = 1, 3 do
            ring_mobs[i] = npc("npc_dota_dark_carnival_clown_melee", 3, ring.pos.x + 330, ring.pos.y - 100 + i * 50, { hp = 9000, max_hp = 9000 })
        end
        frames(60)                                                   -- дойти до круга
        local ring_orders, worst = order_count, 0
        for _ = 1, 140 do
            hero.hp = hero.max_hp
            frame()
            worst = math.max(worst, hero.pos:Distance2D(ring.pos))
        end
        assert(worst <= 175, string.format("круг захвата: бот вышел из круга (до центра %.0f при радиусе 155)", worst))
        assert(order_count > ring_orders, "круг захвата: бот в круге не дерётся")
        ring.alive = false
        for _, u in ipairs(ring_mobs) do u.alive = false end

        -- л2) доп. задание «аванпосты» (тринадцатый тест: захват не начинался, после трёх попыток бот уходил, игрок
        --     брал аванпосты руками). Аванпост своей команды; захват — скрытая способность героя
        --     ability_dark_carnival_channel_outpost (канал 6 с), атака по аванпосту ничего не начинает. В макете канал
        --     видит только сама способность (Ability.IsChannelling), не NPC.IsChannellingAbility
        do
            hero.pos, hero.move_to, hero.attack = p5:Clone(), nil, nil
            frames(10)
            local post = npc("npc_dota_dark_carnival_channel_outpost", 2, p5.x + 600, p5.y + 200, { hp = 1, max_hp = 1 })
            local capture = ability("ability_dark_carnival_channel_outpost", { behavior = B_UNIT, hidden = true, cast_point = 0,
                range = 300, cd_len = 0, mana_cost = 0 })
            hero.abilities[7], hero.abilities.ability_dark_carnival_channel_outpost = capture, capture
            local prepare, cast_target, is_chan = Player.PrepareUnitOrders, Ability.CastTarget, Ability.IsChannelling
            local channel_from, frame_no, taken = nil, 0, false
            Player.PrepareUnitOrders = function(...)
                channel_from = nil                             -- любой другой приказ сбивает канал
                return prepare(...)
            end
            Ability.CastTarget = function(a, target, ...)
                local r = cast_target(a, target, ...)
                if a == capture and target == post and hero.pos:Distance2D(post.pos) <= 330 then channel_from = frame_no end
                return r
            end
            Ability.IsChannelling = function(a)
                if a == capture then return channel_from ~= nil end
                return is_chan(a)
            end
            for i = 1, 300 do
                frame_no = i
                frame()
                if channel_from and frame_no - channel_from >= 118 then taken = true break end   -- 6 с канала
            end
            Player.PrepareUnitOrders, Ability.CastTarget, Ability.IsChannelling = prepare, cast_target, is_chan
            hero.abilities[7], hero.abilities.ability_dark_carnival_channel_outpost = nil, nil
            assert(logged("cast ability_dark_carnival_channel_outpost"), "аванпост: бот не применяет скрытую способность захвата")
            assert(taken, "аванпост: захват не продержался 6 с (бот сбил канал или не начал его)")
            post.alive = false
            frames(5)
            collect_errors(tag .. " аванпост")
        end

        -- л2') аванпост, который берётся только правым кликом (восемнадцатый тест: заклинание читалось неактивным,
        --      бот слал «атаку» — она ничего не начинает, игрок жал правую кнопку сам). Правый клик по юниту своей
        --      команды — приказ MOVE_TO_TARGET; в макете захват начинает только он, каст заклинания отклоняется
        do
            hero.pos, hero.move_to, hero.attack = p5:Clone(), nil, nil
            frames(10)
            local post = npc("npc_dota_dark_carnival_channel_outpost", 2, p5.x - 600, p5.y + 200, { hp = 1, max_hp = 1 })
            local capture = ability("ability_dark_carnival_channel_outpost", { behavior = B_UNIT, hidden = true, cast_point = 0,
                range = 300, cd_len = 0, mana_cost = 0 })
            hero.abilities[7], hero.abilities.ability_dark_carnival_channel_outpost = capture, capture
            local prepare, is_chan, is_act = Player.PrepareUnitOrders, Ability.IsChannelling, Ability.IsActivated
            local channel_from, frame_no, taken = nil, 0, false
            local MOVE_TO_TARGET = Enum.UnitOrder.DOTA_UNIT_ORDER_MOVE_TO_TARGET
            Player.PrepareUnitOrders = function(player, kind, target, ...)
                if kind == MOVE_TO_TARGET and target == post and hero.pos:Distance2D(post.pos) <= 330 then
                    channel_from = channel_from or frame_no
                else
                    channel_from = nil
                end
                return prepare(player, kind, target, ...)
            end
            Ability.IsActivated = function(a) return a ~= capture end
            Ability.IsChannelling = function(a)
                if a == capture then return channel_from ~= nil end
                return is_chan(a)
            end
            for i = 1, 300 do
                frame_no = i
                frame()
                if channel_from and frame_no - channel_from >= 118 then taken = true break end
            end
            Player.PrepareUnitOrders, Ability.IsChannelling, Ability.IsActivated = prepare, is_chan, is_act
            hero.abilities[7], hero.abilities.ability_dark_carnival_channel_outpost = nil, nil
            assert(logged("channel: right-click outpost"), "аванпост (правый клик): бот не даёт приказ «идти к цели» по аванпосту")
            assert(taken, "аванпост (правый клик): захват не начался или не продержался 6 с")
            post.alive = false
            frames(5)
            collect_errors(tag .. " аванпост правым кликом")
        end
        kill(world.hud)
        world.hud = nil
        frames(10)
        collect_errors(tag .. " круг захвата")

        -- м) «Катание на мяче» до старта: герой стоит «готовым» на плите у входа, а площадка с мячами в стороне
        --    (видны thinker'ы раунда) — бот идёт на площадку (во втором тесте его пришлось вести туда руками)
        build_hud({ "bonus_rolling_globe" }, {})
        hero.move_to, hero.attack = nil, nil
        hero.mods.modifier_dark_carnival_pressure_plate_standing = true
        local p6 = hero.pos:Clone()
        local arena = Vector(p6.x - 1800, p6.y + 1200, 128)
        local globe_marks = {}
        for i = 1, 5 do
            globe_marks[i] = npc("npc_dota_thinker", 2, arena.x + (i - 3) * 150, arena.y + ((i % 2) * 2 - 1) * 120, { hp = 1, max_hp = 1,
                mod_list = { { name = "modifier_dark_carnival_rolling_globe_thinker" } } })
        end
        frames(60)
        assert(logged("globe: to the arena") and hero.pos:Distance2D(arena) < p6:Distance2D(arena) - 500,
            string.format("катание на мяче: бот не идёт на площадку (до неё %.0f из %.0f)", hero.pos:Distance2D(arena), p6:Distance2D(arena)))
        for _, u in ipairs(globe_marks) do u.alive = false end
        hero.mods.modifier_dark_carnival_pressure_plate_standing = nil
        kill(world.hud)
        world.hud = nil
        frames(10)
        collect_errors(tag .. " катание на мяче")

        -- м8) встроенный «Rolling Globe Helper» чита (новый, 2026-12-09) включён и отдаёт приказы: бот ему не мешает
        --     (два водителя одного героя дерутся); помощник замолчал — бот играет сам; кто вёл, видно в журнале
        do
            build_hud({ "bonus_rolling_globe" }, {})
            local w = widgets["Miscellaneous/Other/Dark Carnival//Minigames Helpers/Rolling Globe Helper"]
            w:Set(true)
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-12000, 1000, 128)
            -- (площадка видна по союзникам в 1600, как в м2: боту есть куда идти, когда помощник замолчит)
            local mates_at = {}
            for i, mate in ipairs(world.allies) do
                mates_at[i] = mate.pos
                mate.pos = Vector(hero.pos.x + 1600 + (i * 2 - 3) * 120, hero.pos.y + 600, 128)
            end
            local O, I = Enum.UnitOrder, Enum.PlayerOrderIssuer
            frames(3)
            local before = order_count
            for _ = 1, 30 do
                call("OnUnitOrderAdded", { player = world.player, order = O.DOTA_UNIT_ORDER_MOVE_TO_POSITION, target = nil,
                    ability = nil, position = hero.pos:Clone(), orderIssuer = I.DOTA_ORDER_ISSUER_PASSED_UNIT_ONLY, npc = hero,
                    queue = false, showEffects = false, identifier = "dark_carnival_rolling_globe" })
                frame()
            end
            local during = order_count - before
            local before2 = order_count
            frames(60)
            local after = order_count - before2
            for i, mate in ipairs(world.allies) do mate.pos = mates_at[i] end
            w:Set(false)
            kill(world.hud)
            world.hud = nil
            frames(5)
            assert(logged("sideshow left to Umbrella's helper"), "помощник шара: бот не заметил, что раунд ведёт встроенный помощник")
            assert(during == 0, "помощник шара: бот отдаёт приказы, пока раунд ведёт встроенный помощник (" .. during .. ")")
            assert(after > 0, "помощник шара: помощник замолчал, а бот так и не играет сам")
            collect_errors(tag .. " помощник шара")
        end

        -- м2) пятнадцатый тест: thinker'ов раунда ещё нет, площадку видно только по союзникам, ушедшим дальше 700.
        --     Подходя, бот терял её (союзники ближе 700), шёл к линии старта и кнопке у входа и обратно — каждые
        --     полсекунды, пока игрок не поставил его сам. Площадка держится весь раунд: бот доходит и стоит на ней
        do
            build_hud({ "bonus_rolling_globe" }, {})
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-12000, -3000, 128)
            local p6b = hero.pos:Clone()
            local platform = Vector(p6b.x + 1600, p6b.y + 600, 128)
            -- площадка, «запомненная» в прошлом матче (семнадцатый тест: комнаты в новом матче лежат иначе, и бот
            -- шёл туда, прочь от мячей) — её бот не слушает
            Config.WriteString("dc_shared", "globe_arenas", string.format("%d,%d", math.floor(p6b.x - 2500), math.floor(p6b.y - 2500)))
            local mates_at = {}
            for i, mate in ipairs(world.allies) do
                mates_at[i] = mate.pos
                mate.pos = Vector(platform.x + (i * 2 - 3) * 120, platform.y + 60, 128)
            end
            local away_late, flips = 0, 0
            for i = 1, 160 do
                frame()
                if i > 120 then away_late = math.max(away_late, hero.pos:Distance2D(platform)) end
            end
            for _, line in ipairs(log_lines) do
                if line:find("globe: to the start line", 1, true) then flips = flips + 1 end
            end
            for i, mate in ipairs(world.allies) do mate.pos = mates_at[i] end
            assert(away_late <= 560, string.format("катание на мяче: бот не стоит на площадке, найденной по союзникам (до неё до %.0f)", away_late))
            assert(flips == 0, "катание на мяче: бот уходит с пути на площадку к линии старта (" .. flips .. " раз)")
            kill(world.hud)
            world.hud = nil
            frames(10)
            collect_errors(tag .. " катание на мяче: площадка по союзникам")
        end

        -- м3) «Цирковое побоище» (бой игроков, восемнадцатый тест): после «выход открыт» бот шёл за кулисы и по пути
        --     кастовал заклинания и предметы в союзников — класс этапа на HUD держится до следующего этапа. Во время
        --     боя союзник — цель, после — нет
        do
            build_hud({ "bonus_player_battle" }, {})
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-12000, 6000, 128)
            local mate = world.allies[1]
            local mate_at = mate.pos
            mate.pos = Vector(hero.pos.x + 400, hero.pos.y, 128)
            frames(3)
            server_event("ui_notification", { notification_type = 5 })
            local hit_mate = false
            for _ = 1, 40 do
                frame()
                if hero.attack == mate then hit_mate = true end
            end
            assert(hit_mate, "побоище: во время боя бот не бьёт союзника (бой игроков не включился)")
            server_event("ui_notification", { notification_type = 2 })
            hero.attack = nil
            local at_mate = 0
            local cast_target, cast_pos = Ability.CastTarget, Ability.CastPosition
            Ability.CastTarget = function(a, target, ...)
                if target == mate then at_mate = at_mate + 1 end
                return cast_target(a, target, ...)
            end
            Ability.CastPosition = function(a, pos, ...)
                if pos and pos:Distance2D(mate.pos) < 350 then at_mate = at_mate + 1 end
                return cast_pos(a, pos, ...)
            end
            for _ = 1, 40 do
                frame()
                if hero.attack == mate then at_mate = at_mate + 1 end
            end
            Ability.CastTarget, Ability.CastPosition = cast_target, cast_pos
            mate.pos = mate_at
            -- (следующий этап: выход снова закрыт)
            server_event("ui_notification", { notification_type = 0 })
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(at_mate == 0, "побоище: после открытия выхода бот всё ещё бьёт и кастует в союзника (" .. at_mate .. " раз)")
            collect_errors(tag .. " побоище")
        end

        -- м4) голем сувенира «Хаотичное жертвоприношение» (восемнадцатый тест: стоял, где появился). Управляемый
        --     юнит игрока умеет только ходить и атаковать: бьёт врага рядом с героем, без врагов идёт за героем
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-12000, 9000, 128)
            local p32 = hero.pos:Clone()
            local golem = npc("npc_dota_warlock_golem_dc", 2, p32.x, p32.y - 700, { hp = 1500, max_hp = 1500, speed = 320,
                attack_range = 225, controllable = true })
            local foe = npc("npc_dota_practice_golem_target", 3, p32.x + 450, p32.y + 250, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local attacked = false
            for _ = 1, 80 do
                frame()
                if golem.attack == foe then attacked = true end
            end
            assert(logged("golem: taking control of npc_dota_warlock_golem_dc"), "голем: бот не взял голема под контроль")
            assert(attacked and (golem.hits or 0) > 0, string.format("голем: не атакует врага рядом с героем (приказов %d, до врага %.0f)",
                golem.orders or 0, golem.pos:Distance2D(foe.pos)))
            foe.alive = false
            golem.attack = nil
            golem.pos = Vector(p32.x - 1200, p32.y - 300, 128)
            frames(60)
            local d = golem.pos:Distance2D(hero.pos)
            assert(d < 420, string.format("голем: без врагов не идёт за героем (до героя %.0f)", d))
            golem.alive = false
            frames(10)
            collect_errors(tag .. " голем сувенира")
        end

        -- м5) дверь за кулисы (восемнадцатый тест): «Выживите» пройдено, выход открыт; у двери бот шагает внутрь к
        --     союзнику, стоящему на плите в 1000 за дверью, — и доходит до него, а не мечется между ним и точкой
        --     двери каждые полсекунды
        do
            build_hud({ "combat_survive_arena" }, { Survive = true, GetBackstage = false })
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-6000, 12000, 128)
            local p34 = hero.pos:Clone()
            local door = Vector(p34.x + 600, p34.y, 128)
            local mate = world.allies[1]
            local mate_at = mate.pos
            mate.pos = Vector(door.x + 700, door.y + 700, 128)
            mate.mods.modifier_dark_carnival_pressure_plate_standing = true
            server_event("dark_carnival_show_airlock_arrow", { x = math.floor(door.x), y = math.floor(door.y), z = 128 })
            server_event("ui_notification", { notification_type = 2 })
            local reached = false
            for _ = 1, 200 do
                frame()
                if hero.pos:Distance2D(mate.pos) < 200 then reached = true break end
            end
            local near_door = hero.pos:Distance2D(door)
            mate.pos, mate.mods.modifier_dark_carnival_pressure_plate_standing = mate_at, nil
            server_event("dark_carnival_hide_airlock_arrow", {})
            server_event("ui_notification", { notification_type = 0 })
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(reached, string.format("дверь за кулисы: бот не дошёл до союзника за дверью (от двери %.0f)", near_door))
            collect_errors(tag .. " дверь за кулисы")
        end

        -- м6) этап финального босса начинается под HUD шлюза (восемнадцатый тест: класс «Airlock» держится на время
        --     вступления, список заданий пуст — бот 12 с стоял на кнопке шлюза, пока команда шла к арене). После
        --     «этап начался» бот уходит с кнопки по логике этапа
        do
            build_hud({ "Airlock" }, { StandOnPressurePlate = false })
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-9000, -12000, 128)
            local p35 = hero.pos:Clone()
            for i = 0, 3 do
                add({ kind = "prop", name = "", class = "C_DynamicProp", team = 0, alive = true,
                    pos = Vector(p35.x + 250 + (i % 2) * 170, p35.y + (i // 2) * 170, 128),
                    fields = { m_ModelName = "models/props_gameplay/dark_carnival/star_pad.vmdl" } })
            end
            frames(60)
            -- (класс этапа финального босса — combat_15_cogliacci, из журнала игры; «Airlock» остаётся рядом)
            build_hud({ "Airlock", "combat_15_cogliacci" }, {})
            local mates_at = {}
            for i, m in ipairs(world.allies) do
                mates_at[i] = m.pos
                m.pos = Vector(p35.x + 1800, p35.y + 1500 + i * 120, 128)
            end
            local king = npc("npc_dota_boss_cogliacci", 3, p35.x + 2000, p35.y + 1500, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            server_event("ui_notification", { notification_type = 0 })
            frames(100)
            local away = hero.pos:Distance2D(p35)
            king.alive = false
            for i, m in ipairs(world.allies) do m.pos = mates_at[i] end
            for i = #world.ents, 1, -1 do
                local e = world.ents[i]
                if e.kind == "prop" then
                    world.by_idx[e.idx] = nil
                    table.remove(world.ents, i)
                end
            end
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(away > 700, string.format("этап под HUD шлюза: бот остался у кнопок шлюза (отошёл на %.0f)", away))
        end

        -- м7) этап с боссом, герой один, босс в 3000 и пока неуязвим (из скрипта v2.4.3 другого автора: подход к боссу
        --     по всей карте, в том числе неуязвимому). Бот идёт к нему и встаёт в ~420, а не стоит у входа
        do
            build_hud({ "combat_9_lich_automaton" }, { DefeatBoss = false })
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-3000, 14000, 128)
            local p36 = hero.pos:Clone()
            local mates_at = {}
            for i, m in ipairs(world.allies) do mates_at[i] = m.pos; m.pos = Vector(9000 + i * 100, -14000, 128) end
            local boss = npc("npc_dota_practice_boss_automaton", 3, p36.x + 3000, p36.y, { hp = 90000, max_hp = 90000, speed = 0,
                attack_range = 0, damage = 0 })
            boss.states[Enum.ModifierState.MODIFIER_STATE_INVULNERABLE] = true
            frames(160)
            local d = hero.pos:Distance2D(boss.pos)
            boss.alive = false
            for i, m in ipairs(world.allies) do m.pos = mates_at[i] end
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(d < 700, string.format("босс по всей карте: бот не подошёл к неуязвимому боссу (до него %.0f)", d))
            collect_errors(tag .. " подход к боссу")
            collect_errors(tag .. " этап под HUD шлюза")
        end

        -- н) «Игра в ящики» (третий тест в игре): ящики стоят с первой секунды и идёт таймер подготовки — бот
        --    сначала встаёт на свободную стартовую кнопку (три заняты союзниками), а не идёт к ящикам; после
        --    перемешивания открывает ровно три ящика, не бегая между двумя, и на этом останавливается
        world.gamemode.fields.m_nPhaseTimeLeft = 40
        build_hud({ "bonus_mystery_box" }, {})
        -- в чистом месте: рядом с указателем выхода макета кнопки отсеиваются как «старые» (он уже был шлюзом
        -- в прошлых сценариях), и какая кнопка выбрана, зависело от того, где герой оказался до этого
        hero.pos = Vector(-6000, 5000, 128)
        hero.move_to, hero.attack = nil, nil
        local p7 = hero.pos:Clone()
        local boxes = {}
        for i = 1, 12 do
            boxes[i] = npc("npc_dota_dark_carnival_ringmaster_box", 2, p7.x - 650 + ((i - 1) % 6) * 260,
                p7.y + 700 + ((i - 1) // 6) * 260,
                { hp = 100000, max_hp = 100000, class = "CDOTA_DarkCarnival_RingmasterBox", fields = { m_nBoxState = 0 } })
        end
        local pads = {}
        for i = 1, 4 do
            pads[i] = add({ kind = "prop", name = "", class = "C_DynamicProp", team = 0, alive = true,
                pos = Vector(p7.x - 300 + i * 220, p7.y - 500, 128),
                fields = { m_ModelName = "models/props_gameplay/dark_carnival/star_pad.vmdl" } })
        end
        local third = npc("npc_dota_hero_hoodwink", 2, 0, 0, { is_hero = true, hp = 1000, max_hp = 1000, class = "CDOTA_Unit_Hero_Hoodwink" })
        for i, mate in ipairs({ world.allies[1], world.allies[2], third }) do
            mate.pos = pads[i + 1].pos:Clone()
            mate.mods.modifier_dark_carnival_mystery_box_silence = true
        end
        -- у героя осталась отметка плиты шлюза (поставлена до начала раунда): «готовым» она его не делает
        -- (четвёртый тест в игре: бот с ней считал себя готовым и на кнопку не пошёл)
        hero.mods.modifier_dark_carnival_pressure_plate_standing = true
        hero.mod_made = { modifier_dark_carnival_pressure_plate_standing = world.t - 60 }
        -- mystery_box_silence у всех героев в комнате с первой секунды (десятый тест: «ready by silence», а
        -- кнопок рядом нет) — «готовым» она не делает. Кнопка, как и другие стартовые кнопки, даёт свежую
        -- отметку плиты, пока герой на ней стоит [неясно: в игре не проверено — журнал «mystery marks» покажет]
        hero.mods.modifier_dark_carnival_mystery_box_silence = true
        local on_since
        for _ = 1, 120 do
            frame()
            if hero.pos:Distance2D(pads[1].pos) < 55 then
                on_since = on_since or world.t
                hero.mod_made.modifier_dark_carnival_pressure_plate_standing = on_since
            else
                on_since = nil
                hero.mod_made.modifier_dark_carnival_pressure_plate_standing = world.t - 60
            end
        end
        hero.mods.modifier_dark_carnival_pressure_plate_standing = nil
        hero.mod_made = nil
        assert(hero.pos:Distance2D(pads[1].pos) < 60, string.format(
            "игра в ящики: до старта бот не встал на свободную кнопку (до неё %.0f; кнопка %.0f,%.0f, герой %.0f,%.0f)",
            hero.pos:Distance2D(pads[1].pos), pads[1].pos.x, pads[1].pos.y, hero.pos.x, hero.pos.y))
        assert(not logged("mystery pick"), "игра в ящики: бот пошёл к ящикам до старта")
        -- перемешивание (18), затем выбор (7)
        hero.mods.modifier_dark_carnival_mystery_box_silence = nil
        server_event("ui_notification", { notification_type = 18 })
        frames(20)
        server_event("ui_notification", { notification_type = 7 })
        -- Ящик открывает только скрытая способность героя dark_carnival_mystery_box_open (цель — ящик, дальность
        -- 200, канал 1 с; npc_abilities_event_rounds.txt) — её и кастует игра по правому клику на ящик. Приказы
        -- «подойти»/«атаковать» ничего не открывают (десятый тест: все открытые ящики открыл пользователь сам).
        -- Состояние ящика (m_nBoxState) после открытия в макете не меняется: бот узнаёт об открытии по событию раунда.
        local opener = ability("dark_carnival_mystery_box_open", { behavior = B_UNIT, hidden = true, cast_point = 0, range = 200,
            cd_len = 0, mana_cost = 0 })
        hero.abilities[6], hero.abilities.dark_carnival_mystery_box_open = opener, opener
        local opened, walked_to, channel, channel_frame = 0, {}, nil, 0
        local frame_no = 0
        local prepare, cast_target = Player.PrepareUnitOrders, Ability.CastTarget
        local is_channelling = NPC.IsChannellingAbility
        Player.PrepareUnitOrders = function(player, kind, target, ...)
            if type(target) == "table" and target.name == "npc_dota_dark_carnival_ringmaster_box" then walked_to[target] = true end
            channel = nil                                      -- любой другой приказ сбивает канал
            return prepare(player, kind, target, ...)
        end
        Ability.CastTarget = function(a, target, ...)
            if a == opener and type(target) == "table" and not target.opened and hero.pos:Distance2D(target.pos) <= 230 then
                walked_to[target] = true
                channel, channel_frame = target, frame_no
            end
            return cast_target(a, target, ...)
        end
        NPC.IsChannellingAbility = function(e) return e == hero and channel ~= nil end
        for i = 1, 400 do
            frame_no = i
            frame()
            hero.attack = nil                                  -- ящик не бьют
            if channel and frame_no - channel_frame >= 20 then  -- канал 1 с
                channel.opened = true
                opened = opened + 1
                server_event("event_round_ability_used", {})
                channel = nil
            end
        end
        Ability.CastTarget, NPC.IsChannellingAbility = cast_target, is_channelling
        hero.abilities[6], hero.abilities.dark_carnival_mystery_box_open = nil, nil
        Player.PrepareUnitOrders = prepare
        local tried = 0
        for _ in pairs(walked_to) do tried = tried + 1 end
        assert(opened == 3, "игра в ящики: открыто ящиков " .. opened .. " (нужно ровно три)")
        assert(tried == 3, "игра в ящики: бот метался между ящиками — начинал открывать " .. tried)
        assert(logged("mystery: done"), "игра в ящики: после трёх ящиков бот не остановился")
        for _, b in ipairs(boxes) do b.alive = false; world.by_idx[b.idx] = nil end
        for i = #world.ents, 1, -1 do
            local e = world.ents[i]
            if e.kind == "prop" or e.name == "npc_dota_dark_carnival_ringmaster_box" then table.remove(world.ents, i) end
        end
        third.alive = false
        world.allies[1].mods.modifier_dark_carnival_mystery_box_silence = nil
        world.allies[2].mods.modifier_dark_carnival_mystery_box_silence = nil
        kill(world.hud)
        world.hud = nil
        frames(10)
        collect_errors(tag .. " игра в ящики")

        -- о) начало этапа с заданием «Встаньте на кнопку», в поле зрения восемь плит: четыре старые (шлюз, из
        --    которого вышли; герой стоит на одной и «отмечен») и четыре новые, на одной уже стоит союзник.
        --    Бот уходит со старой плиты на свободную новую, а не стоит «готовым» и не пересаживается на
        --    соседнюю старую (третий тест в игре: 9 секунд из 15 простоял на старой)
        world.gamemode.fields.m_nPhaseTimeLeft = 15
        build_hud({ "combat_survive_arena" }, { StandOnPressurePlate = false, Survive = false, GetBackstage = false })
        hero.pos = Vector(-6000, -5000, 128)                          -- тоже в чистом месте
        hero.move_to, hero.attack = nil, nil
        local p8 = hero.pos:Clone()
        local function plate(x, y)
            return add({ kind = "prop", name = "", class = "C_DynamicProp", team = 0, alive = true, pos = Vector(x, y, 128),
                fields = { m_ModelName = "models/props_gameplay/dark_carnival/star_pad.vmdl" } })
        end
        local old_plates, new_plates = {}, {}
        for i = 0, 3 do
            old_plates[i + 1] = plate(p8.x + (i % 2) * 170, p8.y + (i // 2) * 170)      -- герой стоит на первой
            new_plates[i + 1] = plate(p8.x + 1300 + (i % 2) * 170, p8.y - 500 + (i // 2) * 170)
        end
        local ready_mate = world.allies[1]
        ready_mate.pos = new_plates[1].pos:Clone()
        ready_mate.mods.modifier_dark_carnival_pressure_plate_standing = true
        world.allies[2].pos = Vector(p8.x + 900, p8.y - 300, 128)                        -- идёт к новым плитам
        local function on_plate(list)
            for i, pl in ipairs(list) do
                if hero.pos:Distance2D(pl.pos) < 50 then return i end
            end
        end
        -- отметка «на плите» у героя стоит ещё со шлюза: создана до начала этапа
        local PLATE_MOD = "modifier_dark_carnival_pressure_plate_standing"
        hero.mods[PLATE_MOD] = true
        hero.mod_made = { [PLATE_MOD] = world.t - 30 }
        local old_visits, was_on, left_new = 0, 1, 0
        local stood_new
        for _ = 1, 260 do
            -- игра отмечает героя на любой плите, старой тоже; новая отметка — с текущим временем
            local marked = (on_plate(old_plates) or on_plate(new_plates)) and true or nil
            if marked and not hero.mods[PLATE_MOD] then hero.mod_made[PLATE_MOD] = world.t end
            hero.mods[PLATE_MOD] = marked
            frame()
            -- кадры на ДРУГОЙ старой плите: пройти по ней по дороге можно, задержаться — нет
            local now_on = on_plate(old_plates)
            if now_on and now_on ~= was_on then old_visits = old_visits + 1 end
            -- встал на новую плиту — должен стоять: задание не закрыто, пока не встанут все четверо
            local on_new = on_plate(new_plates)
            if on_new then stood_new = true elseif stood_new then left_new = left_new + 1 end
        end
        hero.mod_made = nil
        assert(left_new == 0, "восемь плит: встав на новую плиту, бот сошёл с неё, не дождавшись остальных (кадров вне плиты: " .. left_new .. ")")
        local stands = on_plate(new_plates)
        assert(stands and stands ~= 1, string.format(
            "восемь плит: бот не встал на свободную новую плиту (до ближайшей новой %.0f, на старой: %s)",
            math.min(hero.pos:Distance2D(new_plates[2].pos), hero.pos:Distance2D(new_plates[3].pos), hero.pos:Distance2D(new_plates[4].pos)),
            tostring(on_plate(old_plates) or "-")))
        assert(old_visits < 15, "восемь плит: бот пересел на другую старую плиту (кадров на ней: " .. old_visits .. ")")
        ready_mate.mods.modifier_dark_carnival_pressure_plate_standing = nil
        hero.mods.modifier_dark_carnival_pressure_plate_standing = nil
        for i = #world.ents, 1, -1 do
            local e = world.ents[i]
            if e.kind == "prop" then
                world.by_idx[e.idx] = nil
                table.remove(world.ents, i)
            end
        end
        kill(world.hud)
        world.hud = nil
        frames(10)
        collect_errors(tag .. " восемь плит")

        -- п) доджер чита раз за разом уводит героя от босса (пилы «Колеса чудес» летят от босса): пока доджер
        --    отдаёт приказы, бот не идёт обратно к боссу, до которого не достаёт (третий тест в игре: шёл и
        --    ловил пилы, 1700 за удар)
        hero.move_to, hero.attack = nil, nil
        local p9 = hero.pos:Clone()
        local saw_boss = npc("npc_dota_boss_cogliacci", 3, p9.x + 1300, p9.y, { hp = 90000, max_hp = 90000 })
        frames(20)
        local safe = Vector(p9.x - 200, p9.y + 300, 128)
        local safe_d, closest = safe:Distance2D(saw_boss.pos), math.huge
        do
            local O, I = Enum.UnitOrder, Enum.PlayerOrderIssuer
            for i = 1, 110 do
                if i % 22 == 1 then                           -- раз в 1,1 с доджер отправляет героя в безопасное место
                    local dodge = { player = world.player, order = O.DOTA_UNIT_ORDER_MOVE_TO_POSITION, target = nil, ability = nil,
                        position = safe, orderIssuer = I.DOTA_ORDER_ISSUER_PASSED_UNIT_ONLY, npc = hero, queue = false,
                        showEffects = false, identifier = "dark_carnival_dodger" }
                    call("OnPrepareUnitOrders", dodge)
                    call("OnUnitOrderAdded", dodge)
                    hero.move_to, hero.attack = safe:Clone(), nil
                end
                frame()
                if i > 30 then closest = math.min(closest, hero.pos:Distance2D(saw_boss.pos)) end
            end
        end
        assert(closest > safe_d - 110, string.format(
            "доджер уводит героя, а бот возвращается к боссу: подошёл на %.0f ближе безопасного места", safe_d - closest))
        saw_boss.alive = false
        frames(30)
        collect_errors(tag .. " пилы")

        -- р) «Одноколёсное дерби» (пятый тест в игре, 2026-12-09: бот ехал «по кольцу» вокруг середины площадки
        --    и застрял в деревьях, 40 золота против 570 у первого). Трасса макета — настоящая сетка проходимости
        --    карты режима, одноколёсник — по данным режима: скорость до 750, разгон 175, поворот 90–130 °/с,
        --    удар о стену — оглушение на 1 с, банан — на 1,5 с. Монеты — частица rolling_globe_drop на
        --    thinker'ах, бананы — thinker'ы без частицы. За 45 с бот должен пройти не меньше 1,7 круга.
        do
            for _, e in ipairs(world.enemies or {}) do e.alive = false end
            hero.move_to, hero.attack = nil, nil
            local OX, OY = 20480, -12288                      -- начало карты трассы в мире (в игре было 10240, 6144)
            local wall
            wall = function(x, y)
                local c, r = math.floor((x - OX) / 64) + 32, math.floor((y - OY) / 64) + 32
                if r < 0 or r > 63 or c > 63 or c < -4 then return nil end   -- вне плитки: как в остальном макете
                if c < 0 then return false end                -- западнее плитки мир продолжается (там стартовое место)
                return UNI_GRID[64 - r]:sub(c + 1, c + 1) == "#"
            end
            local is_traversable = GridNav.IsTraversable
            GridNav.IsTraversable = function(pos)
                local b = wall(pos.x, pos.y)
                if b == nil then return is_traversable(pos) end
                return not b
            end
            local function drop(e)
                e.alive = false
                for i, x in ipairs(world.ents) do if x == e then table.remove(world.ents, i) break end end
                world.by_idx[e.idx] = nil
            end
            local starts = { { -1408, -192 }, { -1600, -448 }, { -1792, -768 }, { -1984, -1024 } }
            local wheels = {}
            for i, sl in ipairs(starts) do
                wheels[i] = npc("npc_dota_ringmaster_unicycle", 2, OX + sl[1], OY + sl[2], { hp = 100, max_hp = 100 })
            end
            hero.pos = Vector(OX + starts[4][1], OY + starts[4][2], 128)
            local old_speed = hero.speed
            hero.speed = 0                                    -- дальше героя двигает «физика» одноколёсника
            local boost = ability("unicycle_race_speed_boost", { cd_len = 5, mana_cost = 0 })
            local brake = ability("unicycle_race_slow_down", { cd_len = 1, mana_cost = 0 })
            hero.abilities.unicycle_race_speed_boost, hero.abilities.unicycle_race_slow_down = boost, brake
            local ride = { th = math.rad(90), v = 0, stun = 0, go = false }
            local get_rotation, is_stunned = Entity.GetRotation, NPC.IsStunned
            Entity.GetRotation = function(e)
                if e ~= hero then return get_rotation(e) end
                return setmetatable({}, { __index = { GetForward = function() return Vector(math.cos(ride.th), math.sin(ride.th), 0) end } })
            end
            NPC.IsStunned = function(e) return e == hero and ride.stun > 0 end
            build_hud({ "bonus_unicycle_race" }, {})
            frames(5)

            -- вершины трассы (path_corner track0..track20 карты) — по ним режим раскладывает монеты и бананы
            local corners = { { -1628, -529 }, { -1628, 192 }, { -1628, 896 }, { -1628, 1472 }, { -960, 1472 }, { -64, 1600 },
                { 640, 1472 }, { 1152, 1024 }, { 1536, 448 }, { 1600, -256 }, { 1472, -896 }, { 1024, -960 }, { 704, -192 },
                { 320, 576 }, { -256, 704 }, { -640, 320 }, { -448, -192 }, { -192, -768 }, { -576, -1280 }, { -960, -1280 },
                { -1472, -1152 } }
            local function along(dist, side)
                local i = 1
                while true do
                    local a, b = corners[i], corners[i % #corners + 1]
                    local dx, dy = b[1] - a[1], b[2] - a[2]
                    local len = math.sqrt(dx * dx + dy * dy)
                    if dist <= len then
                        local x, y = OX + a[1] + dx * dist / len - dy / len * side, OY + a[2] + dy * dist / len + dx / len * side
                        if wall(x, y) ~= false then x, y = OX + a[1] + dx * dist / len, OY + a[2] + dy * dist / len end
                        return x, y
                    end
                    dist, i = dist - len, i % #corners + 1
                end
            end
            local coins, bananas = {}, {}
            for chain = 0, 7 do
                for k = 0, 5 do
                    local x, y = along(1500 + chain * 1500 + k * 140, 120 * math.sin(k * 140 / 800 * 2 * math.pi))
                    local coin = npc("npc_dota_thinker", 2, x, y, { hp = 1, max_hp = 1 })
                    coin.fx = 7000 + #coins
                    coins[#coins + 1] = coin
                    call("OnParticleCreate", { index = coin.fx, name = "rolling_globe_drop", fullName = "particles/gameplay/rolling_globe_drop.vpcf",
                        entity = coin, entity_id = coin.idx, entityForModifiers = coin, entity_for_modifiers_id = coin.idx, attachType = 0, particleNameIndex = 1 })
                    call("OnParticleUpdate", { index = coin.fx, controlPoint = 0, position = Vector(x, y, 128) })
                    call("OnParticleUpdate", { index = coin.fx, controlPoint = 2, position = Vector(0, 0.7, 0) })
                end
            end
            for i, side in ipairs({ 0, 60, -90, 120, -40, 90, -120, 30 }) do
                local x, y = along(1100 + (i - 1) * 1500, side)
                bananas[i] = npc("npc_dota_thinker", 2, x, y, { hp = 1, max_hp = 1 })
            end

            local crashes, slips, got, travelled, line = 0, 0, 0, 0, 0
            local function physics()
                if not ride.go then return end
                if ride.stun > 0 then ride.stun = ride.stun - TICK return end
                local aim = hero.move_to
                if aim then
                    local turn = math.atan(aim.y - hero.pos.y, aim.x - hero.pos.x) - ride.th
                    while turn > math.pi do turn = turn - 2 * math.pi end
                    while turn < -math.pi do turn = turn + 2 * math.pi end
                    local rate = math.rad(130 - 40 * math.min(1, ride.v / 750)) * TICK
                    ride.th = ride.th + math.max(-rate, math.min(rate, turn))
                end
                if brake.cd - world.t > brake.cd_len - 0.5 then
                    ride.v = math.max(0, ride.v - 1000 * TICK)
                elseif boost.cd - world.t > boost.cd_len - 2.0 then
                    ride.v = math.max(ride.v, 750)
                else
                    ride.v = math.min(750, ride.v + 175 * TICK)
                end
                local cx, sy = math.cos(ride.th), math.sin(ride.th)
                local nx, ny = hero.pos.x + cx * ride.v * TICK, hero.pos.y + sy * ride.v * TICK
                local hit = false
                for k = 0, 7 do
                    if wall(nx + math.cos(k * math.pi / 4) * 75, ny + math.sin(k * math.pi / 4) * 75) then hit = true end
                end
                if hit then
                    crashes = crashes + 1
                    hero.pos = Vector(hero.pos.x - cx * 70, hero.pos.y - sy * 70, 128)
                    ride.v, ride.stun = 0, 1.0
                    return
                end
                travelled = travelled + ride.v * TICK
                if hero.pos.y < OY and ny >= OY and nx < OX - 1280 then line = line + 1 end
                hero.pos = Vector(nx, ny, 128)
                for i = #coins, 1, -1 do
                    local coin = coins[i]
                    if hero.pos:Distance2D(coin.pos) < 70 then
                        got = got + 1
                        call("OnParticleDestroy", { index = coin.fx, destroyImmediately = true })
                        drop(coin)
                        table.remove(coins, i)
                    end
                end
                for i = #bananas, 1, -1 do
                    if hero.pos:Distance2D(bananas[i].pos) < 125 then
                        slips = slips + 1
                        ride.v, ride.stun = 0, 1.5
                        drop(bananas[i])
                        table.remove(bananas, i)
                    end
                end
            end

            -- до старта одноколёсник стоит: ускорение (перезарядка 5 с) до старта не тратится
            for _ = 1, 50 do frame(); physics() end
            assert(logged("unicycle track at") and logged("by unicycles"), "дерби: бот не узнал трассу по стартовым местам одноколёсников")
            assert(not logged("steering by sight"), "дерби: бот едет «на глаз», хотя трасса известна")
            assert(boost.cd == 0, "дерби: ускорение потрачено до старта заезда")
            ride.go = true
            for _ = 1, math.floor(45 / TICK) do frame(); physics() end
            assert(crashes <= 1, "дерби: бот врезался в ограду " .. crashes .. " раз(а)")
            assert(slips <= 2, "дерби: бот наехал на " .. slips .. " бананов из 8")
            assert(travelled >= 22000 and line >= 2, string.format(
                "дерби: за 45 с пройдено %.0f (круг — около 13000), стартовая черта пересечена %d раз(а), ударов %d, бананов %d",
                travelled, line, crashes, slips))
            assert(got >= 12, "дерби: собрано монет: " .. got .. " из 48")
            if os.getenv("DC_VERBOSE") then
                io.stdout:write(string.format("%s: дерби: пройдено %.0f, черта %d, ударов %d, бананов %d, монет %d\n", tag, travelled, line, crashes, slips, got))
            end

            -- то же без подсказок: скрипт «проснулся» посреди заезда, одноколёсники уже не на стартовых местах —
            -- карта находится перебором по сетке плиток. Бананы убраны: частицы монет созданы до «пробуждения»,
            -- без них скрипт не отличит банан от монеты и thinker'ы не трогает (это проверяет не этот шаг).
            for _, e in ipairs(bananas) do drop(e) end
            bananas = {}
            kill(world.hud)
            world.hud = nil
            frames(10)
            for _, wheel in ipairs(wheels) do drop(wheel) end
            hero.pos, hero.move_to = Vector(OX - 64, OY + 1600, 128), nil
            ride.th, ride.v, ride.stun = 0, 300, 0
            build_hud({ "bonus_unicycle_race" }, {})
            local c0, t0 = crashes, travelled
            for _ = 1, 160 do frame(); physics() end
            assert(logged("by grid"), "дерби: без одноколёсников на старте бот не нашёл трассу по сетке")
            assert(crashes == c0 and travelled - t0 > 3500, string.format(
                "дерби: с середины трассы пройдено %.0f за 8 с, ударов %d", travelled - t0, crashes - c0))

            -- плитка трассы лежит повёрнутой на 90° (девятый тест: в другом месте карты бот не узнал трассу и
            -- ехал «на глаз»): мир = начало + поворот(карта), поворот (x, y) -> (-y, x)
            kill(world.hud)
            world.hud = nil
            frames(10)
            local TX, TY = 30720, 12288
            wall = function(x, y)
                local a, b = x - TX, y - TY
                local mx, my = b, -a                               -- обратный поворот
                local c, r = math.floor(mx / 64) + 32, math.floor(my / 64) + 32
                if r < 0 or r > 63 or c > 63 or c < -4 then return nil end
                if c < 0 then return false end
                return UNI_GRID[64 - r]:sub(c + 1, c + 1) == "#"
            end
            local turned = {}
            for i, sl in ipairs(starts) do
                turned[i] = npc("npc_dota_ringmaster_unicycle", 2, TX - sl[2], TY + sl[1], { hp = 100, max_hp = 100 })
            end
            hero.pos, hero.move_to = Vector(TX - starts[4][2], TY + starts[4][1], 128), nil
            ride.th, ride.v, ride.stun = math.pi, 0, 0                 -- на карте старт на север, после поворота — на запад
            build_hud({ "bonus_unicycle_race" }, {})
            local c1, t1 = crashes, travelled
            for _ = 1, 300 do frame(); physics() end
            assert(logged("turn 2") and not logged("steering by sight"),
                "дерби: повёрнутая трасса не узнана (бот едет «на глаз»)")
            assert(crashes - c1 <= 1 and travelled - t1 > 5000, string.format(
                "дерби: на повёрнутой трассе пройдено %.0f за 15 с, ударов %d", travelled - t1, crashes - c1))
            for _, wheel in ipairs(turned) do drop(wheel) end

            for _, e in ipairs(coins) do
                call("OnParticleDestroy", { index = e.fx, destroyImmediately = true })
                drop(e)
            end
            for _, e in ipairs(bananas) do drop(e) end
            hero.abilities.unicycle_race_speed_boost, hero.abilities.unicycle_race_slow_down = nil, nil
            GridNav.IsTraversable, Entity.GetRotation, NPC.IsStunned = is_traversable, get_rotation, is_stunned
            hero.speed, hero.move_to = old_speed, nil
            kill(world.hud)
            world.hud = nil
            frames(10)
            collect_errors(tag .. " дерби")
        end

        -- с) уровень со щупальцами (пятый тест, Venomancer): щупальце не ходит и не атакует, но игра даёт ему
        --    дальность атаки 700 и урон 350+ — бот считал его ближником с угрозой 12 и всю стадию отступал от
        --    него и от крипов рядом. Теперь: бьёт крипов, не отступая; удар щупальца — полоса от щупальца к
        --    точке удара, из неё бот выходит вбок или за её конец.
        do
            for _, e in ipairs(world.enemies or {}) do e.alive = false end
            frames(5)
            collect_errors(tag .. " перед щупальцем")
            hero.move_to, hero.attack = nil, nil
            local old_range = hero.attack_range
            hero.attack_range = 450                           -- как у Venomancer
            hero.pos = Vector(-6000, -9000, 128)
            local p8 = hero.pos:Clone()
            local tendril = npc("npc_dota_dark_carnival_tendril_of_beyond", 3, p8.x - 750, p8.y,
                { hp = 4000, max_hp = 4000, attack_range = 700, damage = 372, ranged = false, speed = 0, class = "CDOTA_BaseNPC" })
            -- (способность у щупальца с самого появления, как в игре: карта опасности запоминает по имени юнита,
            -- какие у него способности из её списка)
            tendril.abilities[0] = ability("dark_carnival_tendril_of_beyond_strike",
                { behavior = B_POINT, phase = false, cast_point = 1.2, range = 700, cd_len = 3 })
            local creeps = {}
            for i = 1, 3 do
                creeps[i] = npc("npc_dota_dark_carnival_clown_melee", 3, p8.x + 520, p8.y + (i - 2) * 110, { hp = 500, max_hp = 500 })
                world.enemies[#world.enemies + 1] = creeps[i]
            end
            local attacks0 = orders[Enum.UnitOrder.DOTA_UNIT_ORDER_ATTACK_TARGET] or 0
            local far = 0
            for _ = 1, 140 do
                frame()
                far = math.max(far, hero.pos:Distance2D(p8))
            end
            local dead = 0
            for _, c in ipairs(creeps) do if not c.alive then dead = dead + 1 end end
            local attacks = (orders[Enum.UnitOrder.DOTA_UNIT_ORDER_ATTACK_TARGET] or 0) - attacks0
            assert(not logged("task kite") and not logged("task evade"),
                "щупальце: бот отступает от щупальца, которое не ходит и не атакует")
            assert(dead >= 2 and attacks >= 2, string.format("щупальце: крипов убито %d из 3, приказов атаки %d", dead, attacks))
            for _, c in ipairs(creeps) do c.alive = false end
            frames(5)
            collect_errors(tag .. " щупальце: бой")

            -- замах щупальца по герою (стоит в 400 к востоку от него; щупальце смотрит на восток)
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(tendril.pos.x + 400, tendril.pos.y, 128)
            local p9 = hero.pos:Clone()
            tendril.abilities[0].phase = true
            -- что рисует карта опасности: полоса удара начинается у щупальца (прежний круг в 150 вокруг героя,
            -- стоявшего в 400 от щупальца, к нему не подходил)
            set_switch(page .. "/Compatibility/Draw Danger Zones", true)
            local render_line, near_tendril = Render.Line, false
            local ts = Render.WorldToScreen(tendril.pos)
            Render.Line = function(a, b, color, thickness)
                for _, q in ipairs({ a, b }) do
                    if math.abs(q.x - ts.x) <= 16 and math.abs(q.y - ts.y) <= 16 then near_tendril = true end
                end
                return render_line(a, b, color, thickness)
            end
            for _ = 1, 22 do frame() end
            Render.Line = render_line
            set_switch(page .. "/Compatibility/Draw Danger Zones", false)
            assert(near_tendril, "щупальце: зона удара нарисована не от щупальца (полосы к точке удара нет)")
            local off_line = math.abs(hero.pos.y - p9.y)
            local past_tip = hero.pos.x - (p9.x + 150)
            assert(logged("danger: stepping out"), "щупальце: бот не выходит из-под удара")
            assert(off_line >= 170 or past_tip >= 40, string.format(
                "щупальце: бот остался в полосе удара (сбоку %.0f, за концом %.0f)", off_line, past_tip))
            tendril.abilities[0].phase = false
            -- эффект удара: его точки один раз пишутся в журнал (сверить форму с игрой)
            call("OnParticleCreate", { index = 8801, name = "tendril_of_beyond_strike",
                fullName = "particles/enemies/tendril_of_beyond/tendril_of_beyond_strike.vpcf", entity = tendril, entity_id = tendril.idx })
            call("OnParticleUpdate", { index = 8801, controlPoint = 0, position = tendril.pos:Clone() })
            call("OnParticleUpdate", { index = 8801, controlPoint = 1, position = p9:Clone() })
            call("OnParticleDestroy", { index = 8801, destroyImmediately = true })
            assert(logged("danger: tendril_of_beyond_strike CP0"), "щупальце: точки эффекта удара не записаны в журнал")
            tendril.alive = false
            hero.attack_range = old_range
            frames(10)
            collect_errors(tag .. " щупальце: удар")
        end

        -- т) Snakekiss (лечение на союзника, событийная способность Venomancer) шёл только на себя: теперь — на
        --    союзника с самым низким здоровьем в досягаемости (ниже 60%); пока доджер ведёт героя, его не кастуют
        --    (каст заменяет приказ доджера, и герой встаёт под снаряд)
        do
            for _, e in ipairs(world.enemies or {}) do e.alive = false end
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-6000, 9000, 128)
            local p10 = hero.pos:Clone()
            hero.hp = hero.max_hp
            local kiss = ability("venomancer_snakekiss", { behavior = B_UNIT, target_team = 1, cast_point = 0.2, range = 600,
                cd_len = 16, mana_cost = 80, specials = { base_heal = 70, tick_heal = 20, duration = 7 } })
            hero.abilities[4], hero.abilities.venomancer_snakekiss = kiss, kiss
            local saved_cd = {}
            for i = 0, 3 do saved_cd[i] = hero.abilities[i].cd; hero.abilities[i].cd = world.t + 9999 end
            hero.mana = hero.max_mana
            local mate = world.allies[2]
            local mate_pos, mate_hp = mate.pos, mate.hp
            mate.pos, mate.hp = Vector(p10.x - 350, p10.y + 100, 128), mate.max_hp * 0.3
            local foes = {}
            for i = 1, 3 do
                foes[i] = npc("npc_dota_dark_carnival_clown_melee", 3, p10.x + 380, p10.y + (i - 2) * 90, { hp = 50000, max_hp = 50000, speed = 0 })
                world.enemies[#world.enemies + 1] = foes[i]
            end
            local cast_target, targets = Ability.CastTarget, {}
            Ability.CastTarget = function(a, target, ...)
                if a == kiss then targets[#targets + 1] = target end
                return cast_target(a, target, ...)
            end
            -- доджер ведёт героя в сторону: пока он идёт, Snakekiss не кастуется
            local O, I = Enum.UnitOrder, Enum.PlayerOrderIssuer
            local away = Vector(p10.x - 100, p10.y - 450, 128)
            local dodge = { player = world.player, order = O.DOTA_UNIT_ORDER_MOVE_TO_POSITION, target = nil, ability = nil,
                position = away, orderIssuer = I.DOTA_ORDER_ISSUER_PASSED_UNIT_ONLY, npc = hero, queue = false,
                showEffects = false, identifier = "dark_carnival_dodger" }
            call("OnPrepareUnitOrders", dodge)
            call("OnUnitOrderAdded", dodge)
            hero.move_to = away:Clone()
            local walking = true
            for _ = 1, 30 do
                frame()
                if walking and hero.pos:Distance2D(away) < 30 then walking = false end
                if walking then assert(#targets == 0, "Snakekiss скастован, пока доджер ведёт героя: каст сбивает уклонение") end
            end
            assert(not walking, "доджер не довёл героя: бот перебил его ход")
            -- союзник на 30% здоровья рядом: лечение — ему
            mate.pos = Vector(hero.pos.x - 300, hero.pos.y + 100, 128)
            frames(30)
            assert(#targets >= 1 and targets[1] == mate, "Snakekiss не на союзника с 30% здоровья (цель: " ..
                tostring(targets[1] and (targets[1].name or "?") or "нет") .. ")")
            Ability.CastTarget = cast_target
            mate.pos, mate.hp = mate_pos, mate_hp
            for _, e in ipairs(foes) do e.alive = false end
            for i = 0, 3 do hero.abilities[i].cd = saved_cd[i] end
            hero.abilities[4], hero.abilities.venomancer_snakekiss = nil, nil
            frames(10)
            collect_errors(tag .. " Snakekiss")
        end

        -- у) мяч босса (Bounce Attack) после трёх отскоков катится дальше со скоростью 500 и бьёт (дальность до 4000,
        --    радиус 175–200): карта опасности ведёт мяч как движущуюся опасность, и бот уходит с его пути
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-2000, 9000, 128)
            local p11 = hero.pos:Clone()
            local ball = npc("npc_dota_cogliacci_bounce_ball", 3, p11.x + 1100, p11.y + 20, { hp = 100, max_hp = 100, speed = 0 })
            local closest = math.huge
            for _ = 1, 70 do
                frame()
                ball.pos = Vector(ball.pos.x - 500 * TICK, ball.pos.y, 128)
                closest = math.min(closest, hero.pos:Distance2D(ball.pos))
            end
            assert(logged("danger: stepping out"), "мяч: бот не уходит с пути катящегося мяча")
            assert(closest > 200, string.format("мяч: прокатился через героя (ближе всего %.0f)", closest))
            ball.alive = false
            frames(10)
            collect_errors(tag .. " катящийся мяч")
        end

        -- ф) плеть босса: полоса шириной 450 от босса к цели, а не конус 700 — герой в 560 перед боссом отходит
        --    вбок и остаётся рядом, а не убегает от босса
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(2000, 9000, 128)
            local p12 = hero.pos:Clone()
            -- (учебный босс: имя главного уже встречалось в сценарии с пилами без способностей, а карта опасности
            -- запоминает по имени юнита, какие у него способности из её списка; в игре они у босса всегда)
            local boss = npc("npc_dota_practice_cogliacci", 3, p12.x - 560, p12.y, { hp = 900000, max_hp = 900000, speed = 0 })
            local whip = ability("dark_carnival_cogliacci_whip", { behavior = B_POINT, cast_point = 0, range = 99999, cd_len = 3.5 })
            boss.abilities[0] = whip
            local is_channelling = Ability.IsChannelling
            Ability.IsChannelling = function(a) return a.channelling == true end
            frames(3)
            whip.channelling = true
            local farthest = 0
            for _ = 1, 30 do
                frame()
                farthest = math.max(farthest, hero.pos:Distance2D(boss.pos))
            end
            whip.channelling = false
            Ability.IsChannelling = is_channelling
            local side = math.abs(hero.pos.y - p12.y)
            assert(logged("danger: stepping out"), "плеть: бот не выходит из-под удара")
            assert(side >= 240, string.format("плеть: бот остался на линии удара (в стороне на %.0f)", side))
            assert(farthest < 900, string.format("плеть: бот убежал от босса на %.0f", farthest))
            boss.alive = false
            frames(10)
            collect_errors(tag .. " плеть")
        end

        -- э) трещины плети (двенадцатый тест: семь попаданий по 1400–1500 — бот выходил из полосы от замаха,
        --    которая каждые 0,5 с перенаправлялась на него, и заходил обратно под трещины). Эффект
        --    cogliacci_whip_aoe — кольцо: точки из журнала шестнадцатого теста — CP0 = CP1 = CP2 центр кольца рядом с
        --    героем, CP3 = (радиус, 0, 0), CP4 — цвет. Бот выходит из кольца, полоса от замаха больше не рисуется,
        --    а точки эффекта пишутся в журнал. Земля между боссом и кольцом свободна (полосы от босса нет)
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(4000, 9000, 128)
            local p17 = hero.pos:Clone()
            local boss = npc("npc_dota_practice_cogliacci_fx", 3, p17.x - 600, p17.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local whip = ability("dark_carnival_cogliacci_whip", { behavior = B_POINT, cast_point = 0, range = 99999, cd_len = 3.5 })
            boss.abilities[0] = whip
            frames(3)
            local ring_at = Vector(p17.x + 120, p17.y + 60, 130)
            call("OnParticleCreate", { index = 9101, name = "cogliacci_whip_aoe", fullName = "particles/enemies/cogliacci/cogliacci_whip_aoe.vpcf",
                entity = boss, entity_id = boss.idx, attachType = 2 })
            for cp = 0, 2 do
                call("OnParticleUpdate", { index = 9101, controlPoint = cp, position = ring_at:Clone() })
            end
            call("OnParticleUpdate", { index = 9101, controlPoint = 3, position = Vector(296, 0, 0) })
            call("OnParticleUpdate", { index = 9101, controlPoint = 4, position = Vector(0, 255, 0) })
            local is_channelling = Ability.IsChannelling
            Ability.IsChannelling = function(a) return a.channelling == true end
            whip.channelling = true
            frames(30)
            whip.channelling = false
            Ability.IsChannelling = is_channelling
            local off_ring = hero.pos:Distance2D(ring_at)
            assert(logged("from cogliacci_whip_aoe"), "трещины плети: бот не вышел из кольца эффекта cogliacci_whip_aoe")
            assert(off_ring > 296, string.format("трещины плети: бот остался в кольце (от центра %.0f при радиусе 296)", off_ring))
            assert(not logged("from dark_carnival_cogliacci_whip"), "трещины плети: снова полоса от замаха, хотя эффект уже есть")
            call("OnParticleDestroy", { index = 9101 })
            frames(3)
            assert(logged("danger: whip fx lived"), "трещины плети: точки эффекта не записаны в журнал")
            boss.alive = false
            frames(10)
            collect_errors(tag .. " трещины плети")
        end

        -- э2) пилы Короля кукол (семнадцатый тест: бот шёл к месту, откуда они вылетают, и умирал). Веер из 7 пил
        --     радиусом 70 вылетает из точки в 900 от героя, полосы через 20° — у героя между ними ~300. Бот не должен
        --     попасть под пилу и не должен идти к точке вылета; пролетевшая часть полосы снова безопасна
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-2000, -12000, 128)
            local p24 = hero.pos:Clone()
            local spawn = Vector(p24.x - 900, p24.y, 128)
            -- босс у точки вылета, вне досягаемости атаки героя: бот хотел бы подойти к нему
            local king = npc("npc_dota_practice_cogliacci_saws", 3, spawn.x - 100, spawn.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local saws, t0 = {}, world.t
            for i = 1, 7 do
                local a = math.rad((i - 4) * 20)
                local v = Vector(math.cos(a) * 700, math.sin(a) * 700, 0)
                saws[i] = { o = spawn:Clone(), v = v }
                call("OnLinearProjectileCreate", { handle = 9600 + i, source = nil, origin = spawn:Clone(), velocity = v,
                    maxSpeed = 700, acceleration = Vector(0, 0, 0), distance = 2400,
                    fullName = "particles/enemies/cogliacci/cogliacci_wheel_projectile_linear.vpcf", name = "cogliacci_wheel_projectile_linear",
                    fowRadius = 0, stickyFowReveal = false, colorGemColor = Vector(0, 0, 0), particleIndex = 0 })
            end
            local hits, nearest_spawn = 0, 99999
            for _ = 1, 70 do
                frame()
                local dt = world.t - t0
                for _, s in ipairs(saws) do
                    local sx, sy = s.o.x + s.v.x * dt / 1, s.o.y + s.v.y * dt / 1
                    if dt * 700 <= 2400 and hero.pos:Distance2D(Vector(sx, sy, 128)) < 70 + 24 then hits = hits + 1 end
                end
                nearest_spawn = math.min(nearest_spawn, hero.pos:Distance2D(spawn))
            end
            for i = 1, 7 do call("OnLinearProjectileDestroy", { handle = 9600 + i }) end
            king.alive = false
            assert(hits == 0, "пилы: бот попал под пилу (кадров с касанием " .. hits .. ")")
            assert(nearest_spawn >= 700, string.format("пилы: бот пошёл к месту вылета пил (ближе всего %.0f)", nearest_spawn))
            assert(logged("danger: saw from"), "пилы: направления пил не записаны в журнал")
            frames(10)
            collect_errors(tag .. " пилы")
        end

        -- э2') пилы как эффекты (восемнадцатый тест: OnLinearProjectileCreate для пил в игре не приходит ни разу —
        --      есть только эффект cogliacci_wheel_projectile_linear без владельца; бот стоял и бил босса под
        --      семью попаданиями по 700–1800). Тот же веер из 7 пил, но только эффектами: вариант «v» — CP0 место
        --      вылета и CP1 скорость один раз, вариант «m» — сервер двигает CP0 каждый кадр, CP1 нет. Бот выходит
        --      из полосы и не идёт к месту вылета; точки эффектов пишутся в журнал
        do
            local function saw_fan(variant, x0, y0, base)
                hero.move_to, hero.attack = nil, nil
                hero.pos = Vector(x0, y0, 128)
                local spawn = Vector(x0 - 900, y0, 128)
                local king = npc("npc_dota_practice_cogliacci_fx_saws_" .. variant, 3, spawn.x - 100, spawn.y,
                    { hp = 900000, max_hp = 900000, speed = 0, attack_range = 0, damage = 0 })
                frames(2)
                local saws, t0 = {}, world.t
                for i = 1, 7 do
                    local a = math.rad((i - 4) * 20)
                    local v = Vector(math.cos(a) * 700, math.sin(a) * 700, 0)
                    saws[i] = { o = spawn:Clone(), v = v, idx = base + i }
                    call("OnParticleCreate", { index = base + i, name = "cogliacci_wheel_projectile_linear",
                        fullName = "particles/enemies/cogliacci/cogliacci_wheel_projectile_linear.vpcf",
                        entity = nil, entity_id = -1, attachType = 2 })
                    call("OnParticleUpdate", { index = base + i, controlPoint = 0, position = spawn:Clone() })
                    if variant == "v" then
                        call("OnParticleUpdate", { index = base + i, controlPoint = 1, position = v:Clone() })
                    end
                end
                local hits, nearest_spawn = 0, 99999
                for _ = 1, 70 do
                    local dt = world.t - t0
                    if variant == "m" and dt * 700 <= 2400 then
                        for _, s in ipairs(saws) do
                            call("OnParticleUpdate", { index = s.idx, controlPoint = 0,
                                position = Vector(s.o.x + s.v.x * dt, s.o.y + s.v.y * dt, 128) })
                        end
                    end
                    frame()
                    dt = world.t - t0
                    for _, s in ipairs(saws) do
                        local sx, sy = s.o.x + s.v.x * dt, s.o.y + s.v.y * dt
                        if dt * 700 <= 2400 and hero.pos:Distance2D(Vector(sx, sy, 128)) < 70 + 24 then hits = hits + 1 end
                    end
                    nearest_spawn = math.min(nearest_spawn, hero.pos:Distance2D(spawn))
                end
                for _, s in ipairs(saws) do call("OnParticleDestroy", { index = s.idx, destroyImmediately = false }) end
                king.alive = false
                assert(hits == 0, "пилы-эффекты (" .. variant .. "): бот попал под пилу (кадров с касанием " .. hits .. ")")
                assert(nearest_spawn >= 700, string.format("пилы-эффекты (%s): бот пошёл к месту вылета пил (ближе всего %.0f)",
                    variant, nearest_spawn))
                frames(10)
            end
            saw_fan("v", 3000, -12000, 9700)
            saw_fan("m", 6000, -12000, 9720)
            assert(logged("danger: saw fx lived"), "пилы-эффекты: точки эффектов пил не записаны в журнал")
            collect_errors(tag .. " пилы-эффекты")
        end

        -- э2'') ряд пил, как в игре (восемнадцатый тест, журнал точек 88 пил): пилы волны стоят в ряд через 150,
        --       CP1 при появлении — (0, 0, X), через 250 / X с пила срывается на север или юг со скоростью 740 (CP1 —
        --       скорость), CP4 — точка в стороне арены. Герой в 300 к северу напротив средней пилы; соседние срываются
        --       следом. Бот не должен попасть ни под одну
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(9000, -12000, 128)
            local p33 = hero.pos:Clone()
            -- (300, а не 750, как в игре: в макете нет задержки приказа и поворота, реакция мгновенная, и пилу,
            -- сорвавшуюся дальше, выходит обойти и без предсказания)
            local row_y = p33.y - 300
            -- {смещение столбца, задержка срыва, направление по y}
            local plan = { {0, 0.6, 1}, {-1, 0.9, 1}, {1, 1.0, 1}, {-2, 1.3, -1}, {2, 1.5, 1}, {-3, 2.2, 1}, {3, 2.0, -1},
                {-4, 1.8, 1}, {4, 0.7, -1}, {-5, 2.4, -1}, {5, 1.1, 1}, {-6, 1.6, 1}, {6, 0.8, -1} }
            local saws, t0 = {}, world.t
            for i, s in ipairs(plan) do
                local at = Vector(p33.x + s[1] * 150, row_y, 192)
                saws[i] = { idx = 9900 + i, o = at, delay = s[2], vy = 740 * s[3], gone = false }
                call("OnParticleCreate", { index = 9900 + i, name = "cogliacci_wheel_projectile_linear",
                    fullName = "particles/enemies/cogliacci/cogliacci_wheel_projectile_linear.vpcf", entity = nil, entity_id = -1, attachType = 2 })
                call("OnParticleUpdate", { index = 9900 + i, controlPoint = 0, position = at:Clone() })
                call("OnParticleUpdate", { index = 9900 + i, controlPoint = 1, position = Vector(0, 0, 250 / s[2]) })
                call("OnParticleUpdate", { index = 9900 + i, controlPoint = 4, position = Vector(p33.x - 90, row_y + 1580, 128) })
            end
            local hits = 0
            for _ = 1, 100 do
                frame()
                local dt = world.t - t0
                for _, s in ipairs(saws) do
                    if not s.gone and dt >= s.delay then
                        s.gone, s.at = true, world.t
                        call("OnParticleUpdate", { index = s.idx, controlPoint = 1, position = Vector(5, s.vy, 0) })
                    end
                    local sx, sy = s.o.x, s.o.y
                    if s.gone then sy = s.o.y + s.vy * (world.t - s.at) end
                    if s.gone and math.abs(sy - s.o.y) <= 2400 and hero.pos:Distance2D(Vector(sx, sy, 128)) < 70 + 24 then hits = hits + 1 end
                end
            end
            for _, s in ipairs(saws) do call("OnParticleDestroy", { index = s.idx, destroyImmediately = false }) end
            assert(hits == 0, "ряд пил: бот попал под пилу (кадров с касанием " .. hits .. ")")
            frames(10)
            collect_errors(tag .. " ряд пил")
        end

        -- э3) каст, который не срабатывает (семнадцатый тест: ульт Venomancer «кастовался» 10 раз подряд — следующий
        --     приказ сбивал его до замаха): бот ждёт, пока заклинание сработает, а не сработавшее 4 с не трогает
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-6000, -12000, 128)
            local p25 = hero.pos:Clone()
            local dummy = npc("npc_dota_dark_carnival_clown_melee", 3, p25.x + 400, p25.y, { hp = 900000, max_hp = 900000, speed = 0 })
            world.enemies = { dummy }
            -- все заклинания готовы, но ни одно не срабатывает: приказ уходит, а перезарядка не начинается
            local spells = {}
            for _, nm in ipairs({ "lina_dragon_slave_dc", "lina_light_strike_array_dc", "lina_laguna_blade_dc" }) do
                spells[#spells + 1] = hero.abilities[nm]
                hero.abilities[nm].cd = 0
            end
            local cast_target, cast_position = Ability.CastTarget, Ability.CastPosition
            local function never(orig)
                return function(a, ...)
                    local r = orig(a, ...)
                    a.cd = 0
                    return r
                end
            end
            Ability.CastTarget, Ability.CastPosition = never(cast_target), never(cast_position)
            local function count()
                local n = 0
                for _, line in ipairs(log_lines) do if line:find("%] [%d.]+ cast lina_") then n = n + 1 end end
                return n
            end
            local before = count()
            frames(80)
            local tries = count() - before
            Ability.CastTarget, Ability.CastPosition = cast_target, cast_position
            assert(logged("cast did not go off"), "каст: бот не замечает, что заклинание не сработало")
            assert(tries <= 5, "каст: бот снова и снова отдаёт несработавшие касты (" .. tries .. " раз за 4 с)")
            dummy.alive = false
            world.enemies = {}
            frames(5)
            collect_errors(tag .. " несработавший каст")
        end

        -- э4) гуль (Lifestealer-автомат, «Зубастый зубач 2.0») залезает в союзника рядом с героем: вокруг носителя
        --     круг 450 (вылезая, он бьёт всех вокруг) — бот выходит из него; потом залезает в нашего героя — бот
        --     уводит героя от союзника. Имя модификатора в игре неизвестно: узнаётся по способности
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-9000, -12000, 128)
            local p26 = hero.pos:Clone()
            local ghoul = npc("npc_dota_life_stealer_automaton", 3, p26.x - 1500, p26.y + 1500, { hp = 900000, max_hp = 900000, speed = 0 })
            local mate = world.allies[1]
            local mate_pos = mate.pos
            mate.pos = Vector(p26.x + 250, p26.y, 128)
            local infest_ally = ability("dark_carnival_life_stealer_automaton_infest", { behavior = B_UNIT, cast_point = 0.2, range = 250 })
            local m1 = { name = "modifier_test_life_stealer_infest_host", caster = ghoul, ability = infest_ally, duration = 3 }
            call("OnModifierCreate", mate, m1)
            local away = 0
            for _ = 1, 40 do
                frame()
                away = math.max(away, hero.pos:Distance2D(mate.pos))
            end
            call("OnModifierDestroy", mate, m1)
            assert(logged("danger: infest") and logged("from infest_burst"), "гуль: бот не видит круга вокруг носителя или не выходит из него")
            assert(away > 450, string.format("гуль: бот остался в круге вокруг носителя (дальше всего %.0f из 450)", away))
            -- гуль в нашем герое: союзник в 250 — уводим героя от него
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(p26.x, p26.y - 2000, 128)
            mate.pos = Vector(hero.pos.x + 250, hero.pos.y, 128)
            local m2 = { name = "modifier_test_life_stealer_infest_host", caster = ghoul, ability = infest_ally, duration = 3 }
            call("OnModifierCreate", hero, m2)
            local far = 0
            for _ = 1, 40 do
                frame()
                far = math.max(far, hero.pos:Distance2D(mate.pos))
            end
            call("OnModifierDestroy", hero, m2)
            assert(logged("infest: away from the allies"), "гуль в нас: бот не уводит героя от союзников")
            assert(far >= 560, string.format("гуль в нас: союзник остался рядом (дальше всего %.0f)", far))
            mate.pos = mate_pos
            ghoul.alive = false
            frames(10)
            collect_errors(tag .. " гуль")
        end

        -- ю) дальний герой держит босса на расстоянии (двенадцатый тест: Король кукол без атаки оказывался вплотную,
        --    и герой так и стоял рядом): между выстрелами бот отходит почти на дальность атаки и продолжает бить
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-4000, 4000, 128)
            local p18 = hero.pos:Clone()
            local boss = npc("npc_dota_practice_cogliacci_walk", 3, p18.x - 200, p18.y, { hp = 900000, max_hp = 900000,
                attack_range = 0, damage = 0, speed = 0 })
            local attacks0 = orders[Enum.UnitOrder.DOTA_UNIT_ORDER_ATTACK_TARGET] or 0
            local last_swing, nearest_late = -99, 99999
            for i = 1, 160 do
                frame()
                -- замахи героя: по ним идут часы атак в бою
                if hero.attack == boss and world.t - last_swing >= 1.0 then
                    last_swing = world.t
                    call("OnUnitAnimation", { unit = hero, sequenceVariant = 0, playbackRate = 1.0, castpoint = 0.3, type = 0,
                        activity = 1503, sequence = 1, sequenceName = "attack_anim", lag_compensation_time = 0 })
                end
                if i > 80 then nearest_late = math.min(nearest_late, hero.pos:Distance2D(boss.pos)) end
            end
            local attacks = (orders[Enum.UnitOrder.DOTA_UNIT_ORDER_ATTACK_TARGET] or 0) - attacks0
            assert(nearest_late >= 450, string.format("дистанция: герой стоит вплотную к боссу (%.0f)", nearest_late))
            assert(attacks >= 3, string.format("дистанция: герой перестал бить босса (приказов атаки %d)", attacks))
            boss.alive = false
            frames(10)
            collect_errors(tag .. " дистанция до босса")
        end

        -- х) Морфлинг (седьмой тест): «Адаптивный удар» (ловкость) — канал без замаха, радиус 350, удар через 1,4 с;
        --    карта опасности видит его по каналу, и бот выходит из круга, называя в журнале, из какой зоны
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(6000, 9000, 128)
            local p13 = hero.pos:Clone()
            local morph = npc("npc_dota_morphling_automaton", 3, p13.x - 700, p13.y, { hp = 900000, max_hp = 900000, speed = 0 })
            local strike = ability("dark_carnival_morphling_automaton_agi_adaptive_strike", { behavior = B_POINT, cast_point = 0,
                range = 2400, cd_len = 1.8 })
            morph.abilities[0] = strike
            local is_channelling = Ability.IsChannelling
            Ability.IsChannelling = function(a) return a.channelling == true end
            frames(3)
            strike.channelling = true
            for _ = 1, 26 do frame() end
            strike.channelling = false
            Ability.IsChannelling = is_channelling
            assert(logged("danger: stepping out") and logged("from dark_carnival_morphling_automaton_agi_adaptive_strike"),
                "Морфлинг: бот не вышел из-под «Адаптивного удара» (канал без замаха)")
            assert(hero.pos:Distance2D(p13) >= 350, string.format("Морфлинг: бот остался в круге удара (сдвинулся на %.0f)",
                hero.pos:Distance2D(p13)))
            morph.alive = false
            frames(10)
            collect_errors(tag .. " Морфлинг")
        end

        -- ш) «Остротомёт» (npc_dota_ranged_clown, девятый тест: пять попаданий): выстрел — полоса шириной 80 на
        --    1500 после замаха 0,8 с; бот выходит из полосы вбок
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-9000, 9000, 128)
            local p16 = hero.pos:Clone()
            local clown = npc("npc_dota_ranged_clown", 3, p16.x - 900, p16.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 600, damage = 250 })
            local shot = ability("ranged_clown_attack", { behavior = B_POINT, cast_point = 0.8, range = 1500, cd_len = 2.5 })
            clown.abilities[0] = shot
            frames(3)
            shot.phase = true
            for _ = 1, 16 do frame() end
            shot.phase = false
            assert(logged("from ranged_clown_attack"), "остротомёт: бот не выходит из полосы выстрела")
            assert(math.abs(hero.pos.y - p16.y) >= 110, string.format("остротомёт: бот остался на линии выстрела (в стороне %.0f)",
                math.abs(hero.pos.y - p16.y)))
            frames(60)                                         -- полоса от замаха кончилась
            -- снаряд (четырнадцатый тест: три попадания и ни одного шага из полосы самого снаряда): у снарядов
            -- крипов режима бывают «геройские» эффекты, а их карта опасности считала нашими. Здесь эффект с
            -- /heroes/hero_ от врага, замах не виден — бот выходит из полосы по снаряду
            hero.move_to, hero.attack = nil, nil
            hero.pos = p16:Clone()
            local dir = 1
            call("OnLinearProjectileCreate", { handle = 9401, source = clown, origin = clown.pos:Clone(),
                velocity = Vector(950 * dir, 0, 0), maxSpeed = 950, acceleration = Vector(0, 0, 0), distance = 1452,
                fullName = "particles/units/heroes/hero_test/test_linear_projectile.vpcf", name = "test_linear_projectile",
                fowRadius = 0, stickyFowReveal = false, colorGemColor = Vector(0, 0, 0), particleIndex = 0 })
            local off = 0
            for _ = 1, 20 do
                frame()
                off = math.max(off, math.abs(hero.pos.y - p16.y))
            end
            call("OnLinearProjectileDestroy", { handle = 9401 })
            assert(logged("danger: projectile particles/units/heroes/hero_test/test_linear_projectile.vpcf from npc_dota_ranged_clown"),
                "остротомёт: снаряд не записан в журнал")
            assert(logged("from test_linear_projectile") and off >= 150, string.format(
                "остротомёт: бот не выходит из полосы вражеского снаряда с «геройским» эффектом (в стороне %.0f)", off))
            clown.alive = false
            frames(10)
            collect_errors(tag .. " остротомёт")
        end

        -- щ) десятый тест: зона «на герое» от удара, нацеленного на союзника. Гигант смотрит вдоль +x, прямо перед
        --    ним в 350 стоит союзник; наш герой в стороне (под 45°) — из «круга» он выходить не должен
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(9000, 9000, 128)
            local p17 = hero.pos:Clone()
            local mate = world.allies[1]
            local mate_pos = mate.pos
            mate.pos = Vector(p17.x - 250 + 350, p17.y - 250, 128)
            local giant = npc("npc_dota_giant_melee_clown", 3, p17.x - 250, p17.y - 250, { hp = 900000, max_hp = 900000, speed = 0 })
            giant.abilities[0] = ability("giant_clown_melee_smash", { behavior = B_POINT, phase = true, cast_point = 0.6, range = 300 })
            for _ = 1, 12 do frame() end
            assert(not logged("from giant_clown_melee_smash"), "удар по союзнику: бот выходит из «круга», которого на нём нет")
            giant.abilities[0].phase = false
            giant.alive = false
            mate.pos = mate_pos
            frames(10)
            collect_errors(tag .. " удар по союзнику")
        end

        -- ъ) Морфлинг: зоны Ion Shell (thinker'ы от его копии Dark Seer, радиус 360) и копии Aether Remnant
        --    (смотрят полосой 800 вперёд и притягивают) — бот выходит из обеих
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-12000, 0, 128)
            local p18 = hero.pos:Clone()
            local morph = npc("npc_dota_morphling_automaton", 3, p18.x - 1500, p18.y, { hp = 900000, max_hp = 900000, speed = 0 })
            local shell_ab = ability("dark_carnival_morphling_automaton_dark_seer_ion_shell", { behavior = B_NO_TARGET })
            local shell = npc("npc_dota_thinker", 3, p18.x + 100, p18.y + 50, { hp = 1, max_hp = 1, speed = 0 })
            frames(3)
            call("OnModifierCreate", shell, { name = "modifier_dark_carnival_morphling_ion_shell_zone", caster = morph,
                ability = shell_ab, duration = 8 })
            for _ = 1, 26 do frame() end
            assert(logged("from modifier_dark_carnival_morphling_ion_shell_zone") and hero.pos:Distance2D(shell.pos) > 360,
                string.format("Морфлинг: бот не вышел из зоны Ion Shell (до её центра %.0f)", hero.pos:Distance2D(shell.pos)))
            call("OnModifierDestroy", shell, { name = "modifier_dark_carnival_morphling_ion_shell_zone", caster = morph,
                ability = shell_ab, duration = 8 })
            shell.alive = false
            frames(10)
            hero.move_to, hero.attack = nil, nil
            local p19 = hero.pos:Clone()
            local remnant = npc("npc_dota_dark_carnival_morphling_aether_remnant", 4, p19.x - 400, p19.y, { hp = 100, max_hp = 100, speed = 0 })
            for _ = 1, 26 do frame() end
            assert(logged("from aether_remnant") and math.abs(hero.pos.y - p19.y) >= 160 + 30, string.format(
                "Морфлинг: бот остался на линии копии Aether Remnant (в стороне %.0f)", math.abs(hero.pos.y - p19.y)))
            remnant.alive, morph.alive = false, false
            frames(10)
            collect_errors(tag .. " Морфлинг: зоны")
        end

        -- ы) разбег Primal Beast (одиннадцатый тест): замах 2,5 с, за который он разворачивается к цели, потом
        --    1,3 с на скорости 1700. Здесь он начинает замах, глядя в сторону (+y), и поворачивается к герою (+x):
        --    полоса идёт за поворотом, и бот выходит из неё
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(12000, -12000, 128)
            local p20 = hero.pos:Clone()
            local beast = npc("npc_dota_creature_primal_beast", 3, p20.x - 900, p20.y, { hp = 900000, max_hp = 900000, speed = 0 })
            local charge = ability("dark_carnival_primal_beast_boss_onslaught", { behavior = B_UNIT, cast_point = 0.05, range = 1500, cd_len = 10 })
            beast.abilities[0] = charge
            local yaw = math.pi / 2
            local get_rotation = Entity.GetRotation
            Entity.GetRotation = function(e)
                if e ~= beast then return get_rotation(e) end
                return setmetatable({}, { __index = { GetForward = function() return Vector(math.cos(yaw), math.sin(yaw), 0) end } })
            end
            frames(3)
            charge.phase = true
            frame(); frame()
            charge.phase = false
            for _ = 1, 40 do
                yaw = math.max(0, yaw - 0.12)                 -- разворот к герою
                frame()
            end
            Entity.GetRotation = get_rotation
            assert(logged("from dark_carnival_primal_beast_boss_onslaught"), "разбег: бот не выходит из полосы развернувшегося зверя")
            assert(math.abs(hero.pos.y - p20.y) >= 220, string.format("разбег: бот остался на линии разбега (в стороне %.0f)",
                math.abs(hero.pos.y - p20.y)))
            beast.alive = false
            frames(10)
            collect_errors(tag .. " разбег зверя")
        end

        -- ы0) топот Primal Beast (Trample, семнадцатый тест): 5,5 с всё в 300 от него получает удар — бот отходит
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(12000, -3000, 128)
            local p28 = hero.pos:Clone()
            local beast2 = npc("npc_dota_practice_primal_beast_trample", 3, p28.x - 200, p28.y, { hp = 900000, max_hp = 900000, speed = 0 })
            local trample = ability("dark_carnival_primal_beast_trample", { behavior = B_NO_TARGET, cast_point = 0.25, cd_len = 15 })
            beast2.abilities[0] = trample
            frames(3)
            trample.phase = true
            frame(); frame()
            trample.phase = false
            local far = 0
            for _ = 1, 30 do
                frame()
                far = math.max(far, hero.pos:Distance2D(beast2.pos))
            end
            assert(logged("from dark_carnival_primal_beast_trample") and far > 300, string.format(
                "топот: бот не выходит из круга 300 вокруг зверя (дальше всего %.0f)", far))
            beast2.alive = false
            frames(10)
            collect_errors(tag .. " топот зверя")
        end

        -- ы4) взмах Жабени-шамана (восемнадцатый тест: 340–730 за удар, ни одного шага — способности не было в
        --     списке): замах 0,85 с, точка в 400 от него, радиус 115. Бот выходит из конуса 515 к моменту удара
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(12000, -9000, 128)
            local p29 = hero.pos:Clone()
            local shaman = npc("npc_dota_practice_frog_shaman_t18", 3, p29.x - 380, p29.y, { hp = 900000, max_hp = 900000, speed = 0 })
            local swing = ability("dark_carnival_frog_shaman_swing", { behavior = B_POINT, cast_point = 0.85, range = 400, cd_len = 4 })
            shaman.abilities[0], shaman.abilities.dark_carnival_frog_shaman_swing = swing, swing
            frames(3)
            local t0 = world.t
            swing.phase = true
            while world.t - t0 < 0.85 + 0.1 do frame() end
            swing.phase = false
            local d = hero.pos:Distance2D(shaman.pos)
            local dx, dy = hero.pos.x - shaman.pos.x, hero.pos.y - shaman.pos.y
            local off = math.deg(math.abs(math.atan(dy, dx)))
            assert(logged("from dark_carnival_frog_shaman_swing"), "взмах шамана: бот не увидел замах")
            assert(d > 515 or off > 60, string.format("взмах шамана: к удару бот в конусе (%.0f от шамана, %.0f° от направления)", d, off))
            shaman.alive = false
            frames(10)
            collect_errors(tag .. " взмах шамана")
        end

        -- ы5) удар гули (Swipe: конус 500, ~0,6 с от начала до удара — не успеть выйти, восемнадцатый тест: 13 ударов
        --     подряд по дальнему герою). Пока удар готов, дальний герой держится дальше 500 и стреляет оттуда
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(12000, -12000, 128)
            local p30 = hero.pos:Clone()
            local ghoul2 = npc("npc_dota_life_stealer_automaton", 3, p30.x - 380, p30.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 150, damage = 0 })
            local swipe = ability("dark_carnival_life_stealer_automaton_swipe", { behavior = B_POINT, cast_point = 0.36, range = 500, cd_len = 2 })
            ghoul2.abilities[1], ghoul2.abilities.dark_carnival_life_stealer_automaton_swipe = swipe, swipe
            local shot = false
            for _ = 1, 40 do
                frame()
                if hero.attack == ghoul2 then shot = true end
            end
            local d = hero.pos:Distance2D(ghoul2.pos)
            assert(d >= 530, string.format("удар гули: дальний герой остался в досягаемости удара (%.0f от гули)", d))
            assert(shot, "удар гули: дальний герой не стреляет по гуле из-за края удара")
            ghoul2.alive = false
            frames(10)
            collect_errors(tag .. " удар гули")
        end

        -- ы6) сосулька лича при доджере Umbrella (восемнадцатый тест: доджер дал «стоять» (HOLD_POSITION) под
        --     сосулькой — 739, а под Chain Frost водил героя — 835 дважды; свой уход бота на это время был выключен).
        --     Лич в 1100 начинает замах 0,8 с, доджер держит героя; бот сам выходит из полосы до прихода снаряда
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(15000, -9000, 128)
            local p31 = hero.pos:Clone()
            local lich = npc("npc_dota_practice_lich_automaton_t18", 3, p31.x - 1100, p31.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local icicle = ability("dark_carnival_lich_automaton_icicle", { behavior = B_POINT, cast_point = 0.8, range = 2500, cd_len = 2 })
            lich.abilities[0], lich.abilities.dark_carnival_lich_automaton_icicle = icicle, icicle
            frames(3)
            local O, I = Enum.UnitOrder, Enum.PlayerOrderIssuer
            -- (доджер шлёт приказы весь замах и полёт — уступка не кончается сама; «стоять» действует у первых двух)
            local function hold(stop)
                local h = { player = world.player, order = O.DOTA_UNIT_ORDER_HOLD_POSITION, target = nil, ability = nil,
                    position = hero.pos:Clone(), orderIssuer = I.DOTA_ORDER_ISSUER_PASSED_UNIT_ONLY, npc = hero, queue = false,
                    showEffects = false, identifier = "dark_carnival_dodger" }
                call("OnPrepareUnitOrders", h)
                call("OnUnitOrderAdded", h)
                if stop then hero.move_to = nil end
            end
            local t0 = world.t
            icicle.phase = true
            hold(true)
            local fired, shot_at, hits, holds = false, nil, 0, 1
            local from = lich.pos:Clone()
            for _ = 1, 60 do
                frame()
                local dt = world.t - t0
                if dt < 2.0 and dt >= holds * 0.25 then
                    holds = holds + 1
                    hold(holds <= 2)
                end
                if not fired and dt >= 0.8 then
                    fired, shot_at = true, world.t
                    icicle.phase = false
                    call("OnLinearProjectileCreate", { handle = 9801, source = lich, origin = from:Clone(), velocity = Vector(1200, 0, 0),
                        maxSpeed = 1200, acceleration = Vector(0, 0, 0), distance = 2500,
                        fullName = "particles/enemies/lich_icicle.vpcf", name = "lich_icicle",
                        fowRadius = 0, stickyFowReveal = false, colorGemColor = Vector(0, 0, 0), particleIndex = 0 })
                end
                if fired then
                    local fx = from.x + 1200 * (world.t - shot_at)
                    if math.abs(fx - hero.pos.x) < 100 + 24 and math.abs(hero.pos.y - from.y) < 100 + 24 then hits = hits + 1 end
                end
            end
            call("OnLinearProjectileDestroy", { handle = 9801 })
            assert(hits == 0, "сосулька лича: бот остался под ней, пока доджер держал героя (кадров с касанием " .. hits .. ")")
            assert(logged("danger: over the dodger"), "сосулька лича: бот не перехватил ход у доджера")
            lich.alive = false
            frames(10)
            collect_errors(tag .. " сосулька лича")
        end

        -- ы1) снежок Таска (bone ball): замах 1,5 с, потом катится за целью, как Snowball Таска, а не прямо
        --     (семнадцатый тест). Таск начинает замах, глядя в сторону, и поворачивается к герою — полоса за ним
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(12000, -6000, 128)
            local p27 = hero.pos:Clone()
            -- (своё имя: юнит с именем undead_tusk уже встречался в тесте без способностей)
            local tusk = npc("npc_dota_practice_undead_tusk", 3, p27.x - 900, p27.y, { hp = 900000, max_hp = 900000, speed = 0 })
            local ball = ability("dark_carnival_undead_tusk_bone_ball", { behavior = B_UNIT, cast_point = 0.05, range = 1250, cd_len = 10 })
            tusk.abilities[0] = ball
            local yaw = math.pi / 2
            local get_rotation = Entity.GetRotation
            Entity.GetRotation = function(e)
                if e ~= tusk then return get_rotation(e) end
                return setmetatable({}, { __index = { GetForward = function() return Vector(math.cos(yaw), math.sin(yaw), 0) end } })
            end
            frames(3)
            ball.phase = true
            frame(); frame()
            ball.phase = false
            local side, away = 0, 0
            for i = 1, 80 do
                yaw = math.max(0, yaw - 0.12)                 -- поворот к герою за замах
                if i > 30 then                                -- замах кончился: катится к герою (350 в секунду)
                    local dx, dy = hero.pos.x - tusk.pos.x, hero.pos.y - tusk.pos.y
                    local d = math.max(1, math.sqrt(dx * dx + dy * dy))
                    yaw = math.atan(dy, dx)
                    tusk.pos = Vector(tusk.pos.x + dx / d * 350 * TICK, tusk.pos.y + dy / d * 350 * TICK, 128)
                end
                frame()
                side = math.max(side, math.abs(hero.pos.y - p27.y))
                away = math.max(away, hero.pos.x - p27.x)
            end
            Entity.GetRotation = get_rotation
            -- (с двадцать девятого теста от шара, который катится за героем, бот бежит прочь, а не вбок: см. ю12)
            assert(logged("from dark_carnival_undead_tusk_bone_ball") and (side >= 220 or away >= 300), string.format(
                "снежок: бот не уходит от повернувшегося Таска (в стороне %.0f, прочь %.0f)", side, away))
            tusk.alive = false
            frames(10)
            collect_errors(tag .. " снежок Таска")
        end

        -- ы2) Морфлинг берёт чужие заклинания посреди боя (тринадцатый тест: ни одного из них карта опасности не
        --     видела — список способностей юнита запоминался при первой встрече). Scatterblast появляется у него
        --     позже; в облике Snapfire он разворачивается к цели за замах (как Primal Beast) — полоса идёт следом
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(12000, -9000, 128)
            local p21 = hero.pos:Clone()
            local morph = npc("npc_dota_morphling_automaton", 3, p21.x - 800, p21.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            morph.abilities[0] = ability("dark_carnival_morphling_automaton_agi_adaptive_strike", { behavior = B_POINT, cast_point = 0,
                range = 2400, cd_len = 1.8 })
            local yaw = math.pi / 2
            local get_rotation = Entity.GetRotation
            Entity.GetRotation = function(e)
                if e ~= morph then return get_rotation(e) end
                return setmetatable({}, { __index = { GetForward = function() return Vector(math.cos(yaw), math.sin(yaw), 0) end } })
            end
            frames(10)
            local blast = ability("dark_carnival_morphling_automaton_snapfire_scatterblast", { behavior = B_POINT, cast_point = 0.4,
                range = 1400, cd_len = 1 })
            morph.abilities[5] = blast                         -- взял заклинание посреди боя
            frames(25)
            blast.phase = true
            local side_max = 0
            for _ = 1, 16 do
                yaw = math.max(0, yaw - 0.12)                 -- разворот к герою за замах
                frame()
                side_max = math.max(side_max, math.abs(hero.pos.y - p21.y))
            end
            blast.phase = false
            for _ = 1, 20 do                                   -- выстрел летит; потом бот вправе вернуться к бою
                frame()
                side_max = math.max(side_max, math.abs(hero.pos.y - p21.y))
            end
            Entity.GetRotation = get_rotation
            assert(logged("from dark_carnival_morphling_automaton_snapfire_scatterblast"),
                "Scatterblast: бот не видит заимствованного заклинания Морфлинга или полоса не идёт за его поворотом")
            -- куда бот шёл из последней полосы: туда, где развернувшийся выстрел (700 поперёк) его не заденет
            -- (дойти до конца он не обязан: выстрел в макете летит мгновенно, и дальше бот вправе вернуться к бою)
            local exit_y
            for _, line in ipairs(log_lines) do
                local y = line:match("stepping out to [%-%d]+,([%-%d]+) from dark_carnival_morphling_automaton_snapfire_scatterblast")
                if y then exit_y = tonumber(y) end
            end
            assert(exit_y and math.abs(exit_y - p21.y) >= 400 and side_max >= 200, string.format(
                "Scatterblast: бот не уходит с линии развернувшегося выстрела (цель шага в стороне %s, сдвинулся на %.0f)",
                exit_y and string.format("%.0f", math.abs(exit_y - p21.y)) or "-", side_max))
            collect_errors(tag .. " Scatterblast")

            -- волна (Waveform): ширина в данных режима — радиус снаряда, 250 у силовой, то есть 500 поперёк (в игре
            -- розовая метка была вдвое шире нашей полосы). Удар по союзнику в 900 перед Морфлингом, наш герой в 280
            -- от линии: при ширине 250 он был бы вне полосы, при 500 — внутри и отходит
            hero.move_to, hero.attack = nil, nil
            local ally = world.allies[1]
            local ally_pos = ally.pos:Clone()
            yaw = 0
            ally.pos = Vector(morph.pos.x + 900, morph.pos.y, 128)
            hero.pos = Vector(morph.pos.x + 700, morph.pos.y + 280, 128)
            local p22 = hero.pos:Clone()
            Entity.GetRotation = function(e)
                if e ~= morph then return get_rotation(e) end
                return setmetatable({}, { __index = { GetForward = function() return Vector(math.cos(yaw), math.sin(yaw), 0) end } })
            end
            local wave = ability("dark_carnival_morphling_automaton_str_waveform", { behavior = B_POINT, cast_point = 1.2, range = 2000,
                cd_len = 6 })
            morph.abilities[6] = wave
            frames(25)
            wave.phase = true
            local off_max = 0
            for _ = 1, 26 do
                if _ == 17 then wave.phase = false end
                frame()
                off_max = math.max(off_max, math.abs(hero.pos.y - morph.pos.y))
            end
            Entity.GetRotation = get_rotation
            ally.pos = ally_pos
            assert(logged("from dark_carnival_morphling_automaton_str_waveform"), "волна: бот в 280 от линии не считает себя в полосе 500")
            assert(off_max >= 320, string.format("волна: бот остался в полосе (от линии не дальше %.0f)", off_max))
            morph.alive = false
            hero.pos = p22
            frames(10)
            collect_errors(tag .. " волна Морфлинга")
        end

        -- ы3) шестнадцатый тест: волну Морфлинг кастует издалека (дальность 2000), а касты карта опасности смотрела
        --     только в 1600 — каждая попавшая волна шла без шага. И пила в облике Тимбера: радиус 250 по всему пути,
        --     полоса 120 была узка — бот отходил, и пила его всё равно задевала
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-12000, 12000, 128)
            local p23 = hero.pos:Clone()
            local far_morph = npc("npc_dota_morphling_automaton", 3, p23.x - 1900, p23.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local far_wave = ability("dark_carnival_morphling_automaton_str_waveform", { behavior = B_POINT, cast_point = 1.2, range = 2000,
                cd_len = 6 })
            far_morph.abilities[0] = far_wave
            for _ = 1, 25 do                                   -- (держим героя в 1900: бот пошёл бы к врагу)
                hero.pos, hero.move_to, hero.attack = p23:Clone(), nil, nil
                frame()
            end
            hero.pos, hero.move_to, hero.attack = p23:Clone(), nil, nil
            far_wave.phase = true
            local moved = 0
            -- (волна идёт к герою ~2,5 с после начала каста; уходить бот начинает, когда до неё 1,6 с)
            for i = 1, 60 do
                if i == 17 then far_wave.phase = false end
                frame()
                moved = math.max(moved, math.abs(hero.pos.y - p23.y))
            end
            assert(logged("from dark_carnival_morphling_automaton_str_waveform") and moved >= 250, string.format(
                "волна издалека: бот не видит каста волны с 1900 или не выходит из неё (в стороне %.0f)", moved))
            collect_errors(tag .. " волна издалека")

            -- пила: снаряд проходит в 200 от героя, его путь — полоса 500 поперёк
            hero.move_to, hero.attack = nil, nil
            hero.pos = p23:Clone()
            frames(5)
            call("OnLinearProjectileCreate", { handle = 9501, source = far_morph, origin = Vector(p23.x - 900, p23.y + 200, 128),
                velocity = Vector(900, 0, 0), maxSpeed = 900, acceleration = Vector(0, 0, 0), distance = 1800,
                fullName = "particles/units/heroes/hero_shredder/shredder_chakram_morphling_dc.vpcf", name = "shredder_chakram_morphling_dc",
                fowRadius = 0, stickyFowReveal = false, colorGemColor = Vector(0, 0, 0), particleIndex = 0 })
            local off = 0
            for _ = 1, 24 do
                frame()
                off = math.max(off, p23.y + 200 - hero.pos.y, hero.pos.y - (p23.y + 200))
            end
            call("OnLinearProjectileDestroy", { handle = 9501 })
            assert(logged("from shredder_chakram_morphling_dc") and off >= 320, string.format(
                "пила Тимбера: бот не выходит из её пути шириной 500 (от линии до %.0f)", off))
            far_morph.alive = false
            frames(10)
            collect_errors(tag .. " пила Тимбера")
        end

        -- ц) прожектор Короля кукол (восьмой тест: 5700 урона от тьмы, герой стоял в тумане): свет — частица на
        --    thinker'е, двигается вместе с ним, позиции приходят через OnParticleUpdateEntity; бот идёт в круг
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-9000, -9000, 128)
            local p14 = hero.pos:Clone()
            local king = npc("npc_dota_boss_cogliacci", 3, p14.x + 1500, p14.y + 1500, { hp = 900000, max_hp = 900000, speed = 0 })
            local light = npc("npc_dota_thinker", 3, p14.x + 800, p14.y, { hp = 1, max_hp = 1, speed = 0 })
            frames(20)                                         -- босс найден (поиск раз в 0,8 с)
            call("OnParticleCreate", { index = 8901, name = "cogliacci_spotlight_lightshaft",
                fullName = "particles/enemies/cogliacci/cogliacci_spotlight_lightshaft.vpcf", entity = light, entity_id = light.idx,
                entityForModifiers = light, entity_for_modifiers_id = light.idx, attachType = 1, particleNameIndex = 1 })
            for i = 1, 70 do
                if i % 5 == 1 then
                    call("OnParticleUpdateEntity", { index = 8901, controlPoint = 0, entity = light, entIdx = light.idx, attachType = 1,
                        position = Vector(0, 0, 0), includeWearables = false })
                end
                frame()
            end
            assert(logged("task spotlight"), "прожектор: бот не идёт в круг света")
            assert(hero.pos:Distance2D(light.pos) < 230, string.format("прожектор: бот не в круге (до света %.0f)",
                hero.pos:Distance2D(light.pos)))
            call("OnParticleDestroy", { index = 8901, destroyImmediately = true })
            light.alive, king.alive = false, false
            frames(10)
            collect_errors(tag .. " прожектор")
        end

        -- ч) пила летит в героя, отойти уже не успеть: пузырь Wand of the Brine на себя (просьба после восьмого теста)
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(9000, -9000, 128)
            local p15 = hero.pos:Clone()
            local wand = ability("item_wand_of_the_brine", { behavior = B_UNIT, target_team = 1, cast_point = 0, range = 700,
                cd_len = 20, mana_cost = 150 })
            hero.items.item_wand_of_the_brine = wand
            hero.mana = hero.max_mana
            local saw_src = npc("npc_dota_boss_cogliacci", 3, p15.x - 900, p15.y, { hp = 900000, max_hp = 900000, speed = 0 })
            local cast_target, saved_on = Ability.CastTarget, nil
            Ability.CastTarget = function(a, target, ...)
                if a == wand then saved_on = target end
                return cast_target(a, target, ...)
            end
            frames(3)
            call("OnLinearProjectileCreate", { handle = 9301, source = saw_src, origin = Vector(p15.x - 300, p15.y, 128),
                velocity = Vector(2400, 0, 0), maxSpeed = 2400, acceleration = Vector(0, 0, 0), distance = 1200, startRadius = 70,
                endRadius = 70, name = "particles/enemies/cogliacci/cogliacci_wheel_projectile_linear.vpcf",
                fullName = "particles/enemies/cogliacci/cogliacci_wheel_projectile_linear.vpcf",
                fowRadius = 0, stickyFowReveal = false, colorGemColor = Vector(0, 0, 0) })
            frames(4)
            Ability.CastTarget = cast_target
            assert(saved_on == hero and logged("danger: saved by item_wand_of_the_brine"),
                "пила: отойти не успеть, а пузыря Wand of the Brine на себя нет")
            call("OnLinearProjectileDestroy", { handle = 9301 })
            hero.items.item_wand_of_the_brine = nil
            saw_src.alive = false
            frames(10)
            collect_errors(tag .. " спасение пузырём")
        end
        -- ь) Largo (перенесено из v2.4.2 другого автора): у толпы — базовые заклинания, затем Amphibian Rhapsody
        --    (переключатель; в песне открыты слоты песен), в песне — ноты; толпа убита — песня выключена.
        --    Ритм макет не воспроизводит: проверяется, что код Largo работает без ошибок и отдаёт эти приказы
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-9000, 9000, 128)
            local p16 = hero.pos:Clone()
            local saved_name, saved_class, saved_abilities = hero.name, hero.class, hero.abilities
            hero.name, hero.class = "npc_dota_hero_largo", "CDOTA_Unit_Hero_Largo"
            hero.mana, hero.hp = hero.max_mana, hero.max_hp
            local kit = {
                ability("largo_frogstomp", { behavior = B_POINT + B_AOE, range = 600, cast_point = 0.2, mana_cost = 40,
                    specials = { radius = 250 } }),
                ability("largo_catchy_lick", { behavior = B_UNIT, target_team = 2, range = 500, cast_point = 0.2, mana_cost = 40 }),
                ability("largo_croak_of_genius", { behavior = B_UNIT, target_team = 1, range = 700, cast_point = 0.1, mana_cost = 40 }),
                ability("largo_amphibian_rhapsody", { behavior = 512, ult = true, cd_len = 1, mana_cost = 0, cast_point = 0 }),
                ability("largo_song_fight_song", { hidden = true, mana_cost = 5, cd_len = 0.4, cast_point = 0 }),
                ability("largo_song_double_time", { hidden = true, mana_cost = 5, cd_len = 0.4, cast_point = 0 }),
                ability("largo_song_good_vibrations", { hidden = true, mana_cost = 5, cd_len = 0.4, cast_point = 0 }),
            }
            hero.abilities = {}
            for i, a in ipairs(kit) do hero.abilities[i - 1] = a; hero.abilities[a.name] = a end
            local toggle, no_target = Ability.Toggle, Ability.CastNoTarget
            local singing, notes, basics = false, 0, {}
            Ability.Toggle = function(a, ...)
                if a == kit[4] then
                    singing = not singing
                    for k = 5, 7 do kit[k].hidden = not singing end
                end
                return toggle(a, ...)
            end
            Ability.CastNoTarget = function(a, ...)
                if a == kit[5] or a == kit[6] or a == kit[7] then notes = notes + 1 end
                return no_target(a, ...)
            end
            local pack = {}
            for i = 1, 5 do
                pack[i] = npc("npc_dota_dark_carnival_clown_melee", 3, p16.x + 260 + i * 25, p16.y + (i - 3) * 60,
                    { hp = 6000, max_hp = 6000 })
            end
            for _ = 1, 140 do
                hero.hp = hero.max_hp
                hero.mana = math.max(hero.mana, 300)
                frame()
                for k = 1, 3 do if kit[k].cd > world.t then basics[k] = true end end
            end
            local song_on_seen = logged("[DC-Largo] song on")
            for _, u in ipairs(pack) do u.alive = false end
            for _ = 1, 80 do
                hero.hp = hero.max_hp
                frame()
            end
            Ability.Toggle, Ability.CastNoTarget = toggle, no_target
            assert(basics[1] and basics[2] and basics[3], string.format("Largo: не все базовые заклинания (Frogstomp %s, Lick %s, Croak %s)",
                tostring(basics[1]), tostring(basics[2]), tostring(basics[3])))
            assert(song_on_seen, "Largo: у толпы песня (Amphibian Rhapsody) не включена")
            assert(notes > 0, "Largo: в песне ни одной ноты")
            assert(not singing and logged("[DC-Largo] song off"), "Largo: толпы нет, а песня не выключена")
            hero.name, hero.class, hero.abilities = saved_name, saved_class, saved_abilities
            frames(10)
            collect_errors(tag .. " Largo")
        end

        -- т2) Overwhelming Odds Легионки (урон растёт с каждым задетым юнитом: damage_per_unit, радиус 600, замах 0,3 —
        --     npc_abilities_custom.txt режима): на 42% здоровья в толпе из 10 бот её не кидал (на бегу шли только
        --     заклинания с замахом до 0,28 с); на двух крипах, когда к герою идёт пачка, — ждёт пачку (до 2,5 с)
        --     (сценарий в конце прохода: вставленный в середину, он сдвигал время ряда пил, а тот настроен впритык)
        do
            for _, e in ipairs(world.enemies or {}) do e.alive = false end
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-6000, 9000, 128)
            local p = hero.pos:Clone()
            local saved_cd, saved_icd = {}, {}
            for i = 0, 3 do saved_cd[i] = hero.abilities[i].cd; hero.abilities[i].cd = world.t + 9999 end
            for i = 0, 2 do saved_icd[i] = hero.items[i].cd; hero.items[i].cd = world.t + 9999 end
            local function odds()
                local a = ability("legion_commander_overwhelming_odds_dc", { behavior = B_NO_TARGET + B_AOE, cast_point = 0.3,
                    range = 0, cd_len = 13, mana_cost = 90,
                    specials = { radius = 600, damage = 40, damage_per_hero = 40, damage_per_unit = 14 } })
                hero.abilities[4], hero.abilities.legion_commander_overwhelming_odds_dc = a, a
                return a
            end
            odds()
            local cast_nt, casts = Ability.CastNoTarget, {}
            Ability.CastNoTarget = function(a, ...)
                if a == hero.abilities[4] then
                    local n = 0
                    for _, e in ipairs(world.enemies) do
                        if e.alive and e.pos:Distance2D(hero.pos) <= 600 then n = n + 1 end
                    end
                    casts[#casts + 1] = { t = world.t, hits = n }
                end
                return cast_nt(a, ...)
            end
            hero.mana = hero.max_mana
            -- 1) толпа вплотную, здоровье 42%
            hero.hp = hero.max_hp * 0.42
            local foes = {}
            for i = 1, 10 do
                local ang = i / 10 * math.pi * 2
                foes[i] = npc("npc_dota_dark_carnival_clown_melee", 3, p.x + 150 * math.cos(ang), p.y + 150 * math.sin(ang),
                    { hp = 50000, max_hp = 50000 })
                world.enemies[#world.enemies + 1] = foes[i]
            end
            for _ = 1, 40 do
                frame()
                hero.hp = hero.max_hp * 0.42
                if #casts > 0 then break end
            end
            assert(#casts >= 1, "Overwhelming Odds: герой на 42% в толпе из 10 её не кинул")
            for _, e in ipairs(foes) do e.alive = false end
            frames(10)
            -- 2) полное здоровье, два крипа рядом, ещё шесть в 950 идут к герою
            hero.move_to, hero.attack = nil, nil
            hero.pos = p:Clone()
            hero.hp = hero.max_hp
            hero.mana = hero.max_mana
            casts = {}
            odds()
            local t0 = world.t
            foes = {}
            for i = 1, 2 do
                foes[#foes + 1] = npc("npc_dota_dark_carnival_clown_melee", 3, p.x + 230, p.y + (i - 1.5) * 120, { hp = 50000, max_hp = 50000 })
            end
            for i = 1, 6 do
                local ang = math.pi + (i - 3.5) * 0.25
                foes[#foes + 1] = npc("npc_dota_dark_carnival_clown_melee", 3, p.x + 950 * math.cos(ang), p.y + 950 * math.sin(ang),
                    { hp = 50000, max_hp = 50000 })
            end
            for _, e in ipairs(foes) do world.enemies[#world.enemies + 1] = e end
            for _ = 1, 90 do
                frame()
                if #casts > 0 then break end
            end
            assert(#casts >= 1, "Overwhelming Odds: пачка подошла, а герой её так и не кинул")
            assert(casts[1].t - t0 >= 1.0, string.format("Overwhelming Odds: кинута на %d крипа через %.2f с, не дождавшись пачки",
                casts[1].hits, casts[1].t - t0))
            Ability.CastNoTarget = cast_nt
            for _, e in ipairs(foes) do e.alive = false end
            for i = 0, 3 do hero.abilities[i].cd = saved_cd[i] end
            for i = 0, 2 do hero.items[i].cd = saved_icd[i] end
            hero.abilities[4], hero.abilities.legion_commander_overwhelming_odds_dc = nil, nil
            hero.hp = hero.max_hp
            frames(10)
            collect_errors(tag .. " Overwhelming Odds")
        end

        -- ь2) Largo, девятнадцатый тест (2026-12-09): в песне базовые заклинания спрятаны, и с готовым Catchy Lick он
        --     шёл бить босса с руки — теперь через 3 с песни выходит из неё ради Lick (Frogstomp и Croak на кулдауне,
        --     старое правило ждало 8,5 с и Frogstomp). Во время уклонения (ход ведёт доджер чита) Lick идёт, только
        --     когда цель почти впереди и на месте героя ничего не падает: босс позади или метка удара под ногами — нет
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-9000, 6000, 128)
            local p = hero.pos:Clone()
            local saved_name, saved_class, saved_abilities = hero.name, hero.class, hero.abilities
            hero.name, hero.class = "npc_dota_hero_largo", "CDOTA_Unit_Hero_Largo"
            hero.mana, hero.hp = hero.max_mana, hero.max_hp
            local kit = {
                ability("largo_frogstomp", { behavior = B_POINT + B_AOE, range = 600, cast_point = 0.2, mana_cost = 40,
                    specials = { radius = 250 } }),
                ability("largo_catchy_lick", { behavior = B_UNIT, target_team = 2, range = 500, cast_point = 0.2, mana_cost = 40 }),
                ability("largo_croak_of_genius", { behavior = B_UNIT, target_team = 1, range = 700, cast_point = 0.1, mana_cost = 40 }),
                ability("largo_amphibian_rhapsody", { behavior = 512, ult = true, cd_len = 1, mana_cost = 0, cast_point = 0 }),
                ability("largo_song_fight_song", { hidden = true, mana_cost = 5, cd_len = 0.4, cast_point = 0 }),
                ability("largo_song_double_time", { hidden = true, mana_cost = 5, cd_len = 0.4, cast_point = 0 }),
                ability("largo_song_good_vibrations", { hidden = true, mana_cost = 5, cd_len = 0.4, cast_point = 0 }),
            }
            hero.abilities = {}
            for i, a in ipairs(kit) do hero.abilities[i - 1] = a; hero.abilities[a.name] = a end
            local toggle = Ability.Toggle
            local singing = false
            -- (в песне слоты Q/W/E — песни, базовые спрятаны, как в игре)
            local function set_song(on)
                singing = on
                for k = 5, 7 do kit[k].hidden = not on end
                for k = 1, 3 do kit[k].hidden = on end
            end
            Ability.Toggle = function(a, ...)
                if a == kit[4] then set_song(not singing) end
                return toggle(a, ...)
            end
            local boss = npc("npc_dota_practice_largo_boss_t19", 3, p.x + 380, p.y,
                { hp = 900000, max_hp = 900000, ancient = true, considered_hero = true, speed = 0 })
            -- 1) песня у босса, готов только Lick
            kit[1].cd, kit[3].cd, kit[2].cd = world.t + 9999, world.t + 9999, 0
            set_song(true)
            local lick_at
            for _ = 1, 120 do
                hero.hp, hero.mana = hero.max_hp, hero.max_mana
                frame()
                if not lick_at and kit[2].cd > world.t then lick_at = world.t end
            end
            assert(logged("[DC-Largo] song off for Lick"), "Largo: в песне у босса с готовым Catchy Lick из песни не выходит")
            assert(lick_at, "Largo: из песни вышел, а Catchy Lick так и не скастован")
            assert(logged("[DC-Largo] song summary:"), "Largo: у песни нет итоговой строки в журнале")
            collect_errors(tag .. " Largo: из песни ради Lick")
            -- 2) уклонение: доджер чита ведёт героя на 450 вбок
            set_song(false)
            kit[4].cd = world.t + 9999          -- (в песню не возвращается)
            local get_ttf = NPC.GetTimeToFacePosition
            NPC.GetTimeToFacePosition = function(e, pos)   -- (лицом макетный герой всегда к +x)
                local dx, dy = pos.x - e.pos.x, pos.y - e.pos.y
                return (dx > 0 and math.abs(dy) < dx) and 0.05 or 0.5
            end
            local O, I = Enum.UnitOrder, Enum.PlayerOrderIssuer
            local function dodge_walk(n)
                local away = Vector(hero.pos.x, hero.pos.y + 450, 128)
                local d = { player = world.player, order = O.DOTA_UNIT_ORDER_MOVE_TO_POSITION, target = nil, ability = nil,
                    position = away, orderIssuer = I.DOTA_ORDER_ISSUER_PASSED_UNIT_ONLY, npc = hero, queue = false,
                    showEffects = false, identifier = "dark_carnival_dodger" }
                call("OnPrepareUnitOrders", d)
                call("OnUnitOrderAdded", d)
                hero.move_to = away:Clone()
                for _ = 1, n do
                    hero.hp, hero.mana = hero.max_hp, hero.max_mana
                    frame()
                end
            end
            -- а) босс впереди, на месте героя чисто — Lick во время уклонения
            frames(30)
            hero.move_to, hero.attack = nil, nil
            boss.pos = Vector(hero.pos.x + 380, hero.pos.y, 128)
            kit[2].cd = 0
            collect_errors(tag .. " Largo: до уклонения")
            dodge_walk(9)
            assert(logged("largo: basic spell while dodging"), "Largo: во время уклонения с целью впереди Catchy Lick не скастован")
            collect_errors(tag .. " Largo: Lick при уклонении")
            -- б) босс позади — нет
            frames(30)
            hero.move_to, hero.attack = nil, nil
            boss.pos = Vector(hero.pos.x - 380, hero.pos.y, 128)
            kit[2].cd = 0
            collect_errors(tag .. " Largo: до уклонения")
            dodge_walk(9)
            assert(not logged("largo: basic spell while dodging"), "Largo: Lick при уклонении в цель позади (разворот сбивает уклонение)")
            collect_errors(tag .. " Largo: цель позади")
            -- в) босс впереди, но под ногами метка удара — нет
            frames(30)
            hero.move_to, hero.attack = nil, nil
            boss.pos = Vector(hero.pos.x + 380, hero.pos.y, 128)
            kit[2].cd = 0
            collect_errors(tag .. " Largo: до уклонения")
            call("OnParticleCreate", { index = 9951, name = "calldown_marker_ring", fullName = "particles/enemies/calldown_marker_ring.vpcf",
                entity = boss, entity_id = boss.idx, attachType = 0, particleNameIndex = 2 })
            call("OnParticleUpdate", { index = 9951, controlPoint = 0, position = hero.pos:Clone() })
            call("OnParticleUpdate", { index = 9951, controlPoint = 1, position = Vector(350, 0, 0) })
            dodge_walk(9)
            assert(not logged("largo: basic spell while dodging"), "Largo: Lick при уклонении, стоя в метке удара")
            call("OnParticleDestroy", { index = 9951, destroyImmediately = true })
            NPC.GetTimeToFacePosition = get_ttf
            Ability.Toggle = toggle
            boss.alive = false
            hero.name, hero.class, hero.abilities = saved_name, saved_class, saved_abilities
            frames(10)
            collect_errors(tag .. " Largo: метка под ногами")
        end

        -- ь3) Pugna-автомат (девятнадцатый тест): Decrepify — замах 2,5 с, потом волны снарядов от него самого (рядом
        --     с ним снаряды идут сплошь); бот стоял вплотную и умер с первой волной. Теперь к концу замаха он дальше
        --     800. Life Drain на нашем герое рвётся расстоянием (1000 + 400): бот уходит дальше 1450 от того, кто тянет
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-12000, 3000, 128)
            local p = hero.pos:Clone()
            local pugna = npc("npc_dota_practice_pugna_automaton_t19", 3, p.x + 150, p.y, { hp = 900000, max_hp = 900000, speed = 0 })
            local dec = ability("dark_carnival_pugna_automaton_decrepify", { behavior = B_NO_TARGET + B_AOE, cast_point = 2.5, cd_len = 22 })
            pugna.abilities[0], pugna.abilities.dark_carnival_pugna_automaton_decrepify = dec, dec
            frames(3)
            dec.phase = true
            frames(48)
            local d_end = hero.pos:Distance2D(pugna.pos)
            dec.phase = false
            assert(d_end >= 760, string.format("Decrepify: к концу замаха герой в %.0f от Pugna (нужно дальше 800)", d_end))
            frames(70)
            collect_errors(tag .. " Decrepify")
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(pugna.pos.x - 300, pugna.pos.y, 128)
            hero.mod_list = { { name = "modifier_dark_carnival_pugna_automaton_life_drain", caster = pugna, made = world.t, duration = 10 } }
            local far = 0
            for _ = 1, 110 do
                frame()
                far = math.max(far, hero.pos:Distance2D(pugna.pos))
            end
            hero.mod_list = nil
            assert(logged("from life_drain"), "Life Drain: бот не выходит из досягаемости того, кто тянет")
            assert(far >= 1400, string.format("Life Drain: дальше всего %.0f от Pugna (рвётся за 1400)", far))
            pugna.alive = false
            frames(10)
            collect_errors(tag .. " Life Drain")
        end

        -- ю) шлюз, девятнадцатый тест: сундук открыл союзник, своя примочка («Island Elixir») лежала у лавки, а бот
        --    прошёл мимо (пол он смотрел только 1,6 с после своего же канала на сундуке) — теперь поднимает. Диалог
        --    NPC открылся, пока герой шёл, — герой останавливается (диалог Дузи закрылся сам: герой ушёл к лавке).
        --    Тайм-аут разговора 11 с считает время без продвижения к NPC: долгий путь к Дузе кончился тайм-аутом у
        --    самой цели. Ящик на этапе босса: бот его не бьёт и идёт к боссу (10 с у ящиков на старте финального)
        do
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(4000, -6000, 128)
            local p = hero.pos:Clone()
            -- (как в игре: ещё и поговорить с NPC в другой стороне; со старым правилом бот шёл к нему мимо примочки)
            build_hud({ "Airlock" }, { OpenEliteChest = true, TalkToEventNPC = false, StandOnPressurePlate = false })
            local aug = add({ kind = "physical", name = "", team = 0, alive = true, pos = Vector(p.x + 700, p.y + 550, 128),
                item = ability("item_dark_carnival_affix_largo_song_good_vibrations_heal", { owner = 0 }) })
            local far_npc = npc("npc_dota_dark_carnival_funhouse_event_npc_tippy", 2, p.x - 1500, p.y - 200, { hp = 1, max_hp = 1 })
            for _ = 1, 100 do
                frame()
                if not aug.alive then break end
            end
            far_npc.alive = false
            assert(not aug.alive, "шлюз: своя примочка на полу не поднята (сундук открыл союзник)")
            collect_errors(tag .. " шлюз: примочка на полу")
            -- диалог открылся на ходу
            local O = Enum.UnitOrder
            hero.move_to, hero.attack = Vector(hero.pos.x + 1500, hero.pos.y, 128), nil
            local stops = orders[O.DOTA_UNIT_ORDER_STOP] or 0
            local doozy = npc("npc_dota_dark_carnival_funhouse_event_npc_doozy", 2, hero.pos.x + 150, hero.pos.y, { hp = 1, max_hp = 1 })
            server_event("interact_event_npc", { event_npc_name = doozy.name, entindex_event_npc = doozy.idx })
            assert((orders[O.DOTA_UNIT_ORDER_STOP] or 0) > stops and hero.move_to == nil,
                "диалог NPC открылся, пока герой шёл, — герой не остановлен (уход закрывает диалог)")
            frames(30)
            server_event("interact_event_npc_response", { event_npc_name = doozy.name, entindex_event_npc = doozy.idx, dismiss = 1 })
            doozy.alive = false
            frames(10)
            collect_errors(tag .. " шлюз: диалог на ходу")
            -- долгий путь к NPC: тайм-аут не по пути, а у цели
            build_hud({ "Airlock" }, { OpenEliteChest = true, TalkToEventNPC = false, StandOnPressurePlate = false })
            hero.move_to, hero.attack = nil, nil
            local speed = hero.speed
            hero.speed = 120
            local zappy = npc("npc_dota_dark_carnival_funhouse_event_npc_zappy", 2, hero.pos.x - 1800, hero.pos.y, { hp = 1, max_hp = 1 })
            local d_out
            for _ = 1, 360 do
                frame()
                for i = #log_lines, math.max(1, #log_lines - 20), -1 do
                    if log_lines[i]:find("talk timeout npc_dota_dark_carnival_funhouse_event_npc_zappy", 1, true) then
                        d_out = hero.pos:Distance2D(zappy.pos)
                    end
                end
                if d_out then break end
            end
            hero.speed = speed
            zappy.alive = false
            assert(d_out, "долгий путь к NPC: тайм-аута нет и у самой цели")
            assert(d_out <= 320, string.format("долгий путь к NPC: тайм-аут разговора в %.0f от NPC, ещё на подходе", d_out))
            kill(world.hud)
            world.hud = nil
            frames(10)
            collect_errors(tag .. " шлюз: долгий путь к NPC")
            -- ящик на этапе финального босса
            build_hud({ "combat_15_cogliacci" }, {})
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(7000, -9000, 128)
            local q = hero.pos:Clone()
            local mates_at = {}
            for i, m in ipairs(world.allies) do mates_at[i] = m.pos; m.pos = Vector(q.x + 2600, q.y + 900 + i * 120, 128) end
            local king = npc("npc_dota_boss_cogliacci", 3, q.x + 3000, q.y + 800, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local crate = npc("npc_dota_crate", 3, q.x - 350, q.y + 150, { hp = 1, max_hp = 1, speed = 0 })
            frames(80)
            local hit_crate = not crate.alive or logged("task pickup")
            local closer = q:Distance2D(king.pos) - hero.pos:Distance2D(king.pos)
            crate.alive, king.alive = false, false
            for i, m in ipairs(world.allies) do m.pos = mates_at[i] end
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(not hit_crate, "этап босса: бот бьёт ящик у входа вместо того, чтобы идти к боссу")
            assert(closer > 300, string.format("этап босса: бот не идёт к боссу (ближе на %.0f)", closer))
            collect_errors(tag .. " этап босса: ящик")
        end

        -- ю2) двадцатый тест (карта-городок): маркер выхода за домом, которого нет в сетке проходимости, — бот 2 с
        --     упирался в стену, пока команда обходила. Теперь, не приблизившись к выходу за 1,2 с, он идёт путём, которым
        --     прошёл союзник (в макете стена — отрезок длиной 3200, обход сверху). И попадание вражеской способности
        --     пишется в журнал с тем, что карта опасности знала в этом месте
        do
            build_hud({ "combat_survive_arena" }, { Survive = true, GetBackstage = false })
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(9000, 3000, 128)
            local p = hero.pos:Clone()
            local door = Vector(p.x + 1000, p.y, 128)
            world.walls = { { x = p.x + 500, y1 = p.y - 1600, y2 = p.y + 1600 } }
            local mate = world.allies[1]
            local mate_at = mate.pos
            local route = { Vector(p.x - 100, p.y + 400, 128), Vector(p.x + 200, p.y + 1200, 128), Vector(p.x + 400, p.y + 1800, 128),
                Vector(p.x + 700, p.y + 1800, 128), Vector(p.x + 900, p.y + 1000, 128), Vector(door.x - 50, door.y + 150, 128) }
            for _, r in ipairs(route) do
                mate.pos = r
                frames(9)
            end
            hero.move_to, hero.attack = nil, nil
            hero.pos = p:Clone()
            server_event("dark_carnival_show_airlock_arrow", { x = math.floor(door.x), y = math.floor(door.y), z = 128 })
            server_event("ui_notification", { notification_type = 2 })
            local reached = false
            for _ = 1, 320 do
                frame()
                if hero.pos:Distance2D(door) < 260 then reached = true break end
            end
            local left_at = hero.pos:Clone()
            world.walls = nil
            mate.pos = mate_at
            server_event("dark_carnival_hide_airlock_arrow", {})
            server_event("ui_notification", { notification_type = 0 })
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(reached, string.format("выход за домом: бот не обошёл стену путём союзника (стоит в %.0f,%.0f от точки старта)",
                left_at.x - p.x, left_at.y - p.y))
            assert(logged("exit: no way straight, the teammates' way"), "выход за домом: в журнале нет строки об обходе")
            collect_errors(tag .. " выход за домом")
            -- попадание: строка с тем, что знала карта
            local clown = npc("npc_dota_practice_ranged_clown_t20", 3, hero.pos.x + 900, hero.pos.y, { hp = 900, max_hp = 900, speed = 0 })
            local shot = ability("ranged_clown_attack", { behavior = B_POINT, cast_point = 0.8, range = 1500, cd_len = 2.5 })
            clown.abilities[0] = shot
            call("OnEntityHurt", { source = clown, target = hero, ability = shot, damage = 205 })
            assert(logged("danger: hit by ranged_clown_attack 205"), "попадание способностью не записано в журнал с картой опасности")
            clown.alive = false
            frames(5)
            collect_errors(tag .. " запись попадания")
        end

        -- ю3) двадцать второй тест: снаряд «Остротомёта» с его настоящим эффектом (ranged_tower_good_linear) был
        --     «мелочью» (опасность 1) — полоса снаряда не давала шага, а полоса замаха с выстрелом пропадала; Gush
        --     автомата Тайда — волна шириной 500, кастуется издалека (была полоса 300 на 1400); Backstroke — Тайд сам
        --     летит к точке; ранний герой держится дальше взмаха Жабени-шамана (515), пока взмах готов
        do
            build_hud({ "combat_survive_arena" }, { Survive = false })
            local function lane_off(from, n)
                local off = 0
                for _ = 1, n do
                    frame()
                    off = math.max(off, math.abs(hero.pos.y - from.y))
                end
                return off
            end
            -- выстрел «Остротомёта»: замах не виден, есть только снаряд
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-3000, -14000, 128)
            local p = hero.pos:Clone()
            local clown = npc("npc_dota_ranged_clown", 3, p.x - 900, p.y, { hp = 900000, max_hp = 900000, speed = 0, attack_range = 600 })
            call("OnLinearProjectileCreate", { handle = 9411, source = clown, origin = clown.pos:Clone(),
                velocity = Vector(950, 0, 0), maxSpeed = 950, acceleration = Vector(0, 0, 0), distance = 1452,
                fullName = "particles/base_attacks/ranged_tower_good_linear.vpcf", name = "ranged_tower_good_linear",
                fowRadius = 0, stickyFowReveal = false, colorGemColor = Vector(0, 0, 0), particleIndex = 0 })
            local off = lane_off(p, 20)
            call("OnLinearProjectileDestroy", { handle = 9411 })
            clown.alive = false
            assert(off >= 150, string.format("остротомёт: из полосы его настоящего снаряда бот не выходит (в стороне %.0f)", off))
            frames(20)
            collect_errors(tag .. " снаряд остротомёта")
            -- Gush из 2000 (Тайд смотрит на героя, макетный юнит лицом к +x)
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(3000, -14000, 128)
            p = hero.pos:Clone()
            local tide = npc("npc_dota_practice_tidehunter_t22", 3, p.x - 2000, p.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local gush = ability("dark_carnival_tidehunter_automaton_gush", { behavior = B_POINT, cast_point = 1.0, range = 5000, cd_len = 6 })
            tide.abilities[0] = gush
            frames(3)
            gush.phase = true
            frames(20)
            gush.phase = false
            off = lane_off(p, 90)
            assert(off >= 280, string.format("Gush: из волны шириной 500, пущенной из 2000, бот не вышел (в стороне %.0f)", off))
            tide.alive = false
            frames(20)
            collect_errors(tag .. " Gush")
            -- Backstroke из 1500
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(3000, -11000, 128)
            p = hero.pos:Clone()
            local tide2 = npc("npc_dota_practice_tidehunter_t22b", 3, p.x - 1500, p.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local stroke = ability("dark_carnival_tidehunter_automaton_backstroke", { behavior = B_POINT, cast_point = 1.0, range = 3000, cd_len = 15 })
            tide2.abilities[0] = stroke
            frames(3)
            stroke.phase = true
            frames(20)
            stroke.phase = false
            off = lane_off(p, 60)
            assert(logged("from dark_carnival_tidehunter_automaton_backstroke") and off >= 230, string.format(
                "Backstroke: бот не вышел из полосы полёта Тайда (в стороне %.0f)", off))
            tide2.alive = false
            frames(20)
            collect_errors(tag .. " Backstroke")
            -- Жабеня-шаман со взмахом наготове в 450: дальний герой отходит за 515 и бьёт оттуда
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-3000, -11000, 128)
            p = hero.pos:Clone()
            local shaman = npc("npc_dota_dark_carnival_frog_shaman", 3, p.x - 450, p.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 1, damage = 0 })
            local swing = ability("dark_carnival_frog_shaman_swing", { behavior = B_POINT, cast_point = 0.85, range = 400, cd_len = 4 })
            shaman.abilities[0], shaman.abilities.dark_carnival_frog_shaman_swing = swing, swing
            local far_s = 0
            for _ = 1, 40 do
                frame()
                far_s = math.max(far_s, hero.pos:Distance2D(shaman.pos))
            end
            shaman.alive = false
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(far_s >= 540, string.format("Жабеня-шаман: со взмахом наготове дальний герой стоит в его досягаемости (%.0f)", far_s))
            collect_errors(tag .. " дистанция до шамана")
        end

        -- ю4) двадцать третий тест: Icicle Bomb лича — бомба летит к герою (1200 в с), взрыв 275, из него 8 сосулек
        --     по 200 шириной (у центра их полосы сплошные). Было: только круг 275, герой стоял в трёх полосах сразу
        --     (769 дважды). Теперь с самого каста он уходит от места падения (850) и к взрыву уже далеко; направления
        --     сосулек первых залпов пишутся в журнал
        do
            build_hud({ "combat_survive_arena" }, { Survive = false })
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-3000, -8000, 128)
            local p = hero.pos:Clone()
            local lich = npc("npc_dota_practice_lich_automaton_t23", 3, p.x - 1000, p.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local bomb = ability("dark_carnival_lich_automaton_icicle_bomb", { behavior = B_POINT + B_AOE, cast_point = 0.75,
                range = 2500, cd_len = 8 })
            lich.abilities[0] = bomb
            frames(3)
            local t0 = world.t
            bomb.phase = true
            local burst_at = 0.75 + 1000 / 1200
            local d_burst
            for _ = 1, 60 do
                frame()
                local dt = world.t - t0
                if dt >= 0.75 then bomb.phase = false end
                if not d_burst and dt >= burst_at then
                    d_burst = hero.pos:Distance2D(p)
                    for k = 0, 7 do
                        local a = math.rad(k * 45)
                        call("OnLinearProjectileCreate", { handle = 9960 + k, source = lich, origin = p:Clone(),
                            velocity = Vector(math.cos(a) * 1200, math.sin(a) * 1200, 0), maxSpeed = 1200,
                            acceleration = Vector(0, 0, 0), distance = 1500, fullName = "particles/enemies/lich_icicle.vpcf",
                            name = "lich_icicle", fowRadius = 0, stickyFowReveal = false, colorGemColor = Vector(0, 0, 0),
                            particleIndex = 0 })
                    end
                end
            end
            for k = 0, 7 do call("OnLinearProjectileDestroy", { handle = 9960 + k }) end
            lich.alive = false
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(d_burst and d_burst >= 400, string.format("Icicle Bomb: к взрыву герой в %.0f от места падения (нужно уйти дальше)",
                d_burst or -1))
            assert(logged("danger: icicle out of the bomb heading"), "Icicle Bomb: направления сосулек не записаны в журнал")
            collect_errors(tag .. " Icicle Bomb")
        end

        -- ю5) двадцать четвёртый тест: этап, который начинается на кнопках (15 с отсчёта до ui_notification 19). Герой
        --     на кнопке, «Встаньте на кнопку» выполнено — бот уходил к ящику и зельям, кнопка снималась, и так по кругу.
        --     До начала раунда он стоит; после — идёт к ящику. И этап финального босса (список заданий пуст): герой с
        --     отметкой кнопки шлюза, поставленной до этапа, — бот 12,5 с стоял на ней; теперь уходит к команде
        do
            local PLATE_MOD = "modifier_dark_carnival_pressure_plate_standing"
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-6000, -4000, 128)
            local p = hero.pos:Clone()
            build_hud({ "combat_survive_arena" }, { Survive = false, GetBackstage = false, StandOnPressurePlate = false })
            server_event("ui_notification", { notification_type = 0 })
            build_hud({ "combat_survive_arena" }, { Survive = false, GetBackstage = false, StandOnPressurePlate = true })
            hero.mods[PLATE_MOD] = true
            hero.mod_made = hero.mod_made or {}
            hero.mod_made[PLATE_MOD] = world.t
            local crate = npc("npc_dota_crate", 3, p.x + 350, p.y + 100, { hp = 1, max_hp = 1, speed = 0 })
            hero.hp = hero.max_hp * 0.5
            local potion = add({ kind = "pickup", class = "CDOTA_DarkCarnival_Pickup", name = "", team = 0, alive = true,
                pos = Vector(p.x - 300, p.y + 250, 128), fields = { m_ModelName = "models/props_gameplay/salve.vmdl" } })
            local away = 0
            for _ = 1, 60 do
                frame()
                hero.hp = hero.max_hp * 0.5
                away = math.max(away, hero.pos:Distance2D(p))
            end
            local broke_early = not crate.alive or logged("task pickup")
            server_event("ui_notification", { notification_type = 19 })
            hero.mods[PLATE_MOD], hero.mod_made[PLATE_MOD] = nil, nil
            frames(60)
            local went_after = not crate.alive or logged("task pickup")
            crate.alive = false
            world.by_idx[potion.idx] = nil
            potion.alive = false
            hero.hp = hero.max_hp
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(not broke_early and away < 120, string.format(
                "до начала раунда бот ушёл с кнопки к ящику или зелью (отошёл на %.0f)", away))
            assert(went_after, "раунд начался, а бот так и не пошёл к ящику")
            collect_errors(tag .. " до начала раунда")
            -- этап финального босса: старая отметка кнопки шлюза
            hero.move_to, hero.attack = nil, nil
            hero.pos = Vector(-6000, -1000, 128)
            local q = hero.pos:Clone()
            build_hud({ "combat_15_cogliacci" }, {})
            server_event("ui_notification", { notification_type = 0 })
            hero.mods[PLATE_MOD] = true
            hero.mod_made[PLATE_MOD] = world.t - 30
            local mates_at = {}
            for i, m in ipairs(world.allies) do
                mates_at[i] = m.pos
                m.pos = Vector(q.x + 1500 + (i % 2) * 170, q.y + 300 + (i // 2) * 170, 128)
                m.mods[PLATE_MOD] = true
            end
            for i = 0, 3 do
                add({ kind = "prop", name = "", class = "C_DynamicProp", team = 0, alive = true,
                    pos = Vector(q.x + 1500 + (i % 2) * 170, q.y + 300 + (i // 2) * 170, 128),
                    fields = { m_ModelName = "models/props_gameplay/dark_carnival/star_pad.vmdl" } })
            end
            local king = npc("npc_dota_boss_cogliacci", 3, q.x + 1500, q.y + 3600, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            frames(100)
            local moved = hero.pos:Distance2D(q)
            king.alive = false
            hero.mods[PLATE_MOD], hero.mod_made[PLATE_MOD] = nil, nil
            for i, m in ipairs(world.allies) do m.pos = mates_at[i]; m.mods[PLATE_MOD] = nil end
            for i = #world.ents, 1, -1 do
                local e = world.ents[i]
                if e.kind == "prop" then
                    world.by_idx[e.idx] = nil
                    table.remove(world.ents, i)
                end
            end
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(moved > 600, string.format("финальный босс: бот стоит на старой кнопке шлюза (отошёл на %.0f)", moved))
            collect_errors(tag .. " старая кнопка у финального босса")
        end

        -- ю6) пилы, двадцать пятый тест: «ужасно уворачивается» (четыре попадания по 1800, пятнадцать шагов за 10 с,
        --     над героем две-три полосы). Полный ряд волны: 20 пил через 150, срыв каждой в своё время (0,6–2,4 с) вверх
        --     или вниз со скоростью 740; к герою летят четыре из пяти, он в 800 от ряда посередине, босс у ряда (бот
        --     хочет его бить), через 3 с вторая волна, приказ доходит через 0,3 с. Ни одного касания
        do
            build_hud({ "combat_15_cogliacci" }, {})
            hero.move_to, hero.attack, hero.pending = nil, nil, nil
            hero.pos = Vector(5000, 6000, 128)
            local p = hero.pos:Clone()
            local row_y = p.y - 800
            -- босс у ряда: бот хочет его бить и подходит на дальность атаки, ближе к ряду
            local king = npc("npc_dota_boss_cogliacci", 3, p.x + 60, row_y - 250, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            world.order_lag = 0.3
            local saws, t0 = {}, world.t
            -- две волны по 20, вторая через 3 с; к герою летят четыре из пяти
            local function wave(base, w0)
                for i = 1, 20 do
                    local col = i - 10
                    local delay = w0 + 0.6 + ((i * 7) % 19) * 0.1
                    local dir = (i % 5 == 0) and -1 or 1
                    local at = Vector(p.x + col * 150, row_y, 192)
                    local s = { idx = base + i, o = at, delay = delay, vy = 740 * dir, gone = false, made = w0 }
                    saws[#saws + 1] = s
                end
            end
            wave(9970, 0)
            wave(10010, 3.0)
            local function make(s)
                s.made_done = true
                call("OnParticleCreate", { index = s.idx, name = "cogliacci_wheel_projectile_linear",
                    fullName = "particles/enemies/cogliacci/cogliacci_wheel_projectile_linear.vpcf", entity = nil, entity_id = -1, attachType = 2 })
                call("OnParticleUpdate", { index = s.idx, controlPoint = 0, position = s.o:Clone() })
                call("OnParticleUpdate", { index = s.idx, controlPoint = 1, position = Vector(0, 0, 250 / (s.delay - s.made)) })
                call("OnParticleUpdate", { index = s.idx, controlPoint = 4, position = Vector(p.x - 90, row_y + 1580, 128) })
            end
            local hits, steps = 0, 0
            for _ = 1, 200 do
                local dt0 = world.t - t0
                for _, s in ipairs(saws) do
                    if not s.made_done and dt0 >= s.made then make(s) end
                end
                frame()
                local dt = world.t - t0
                for _, s in ipairs(saws) do
                    if s.made_done and not s.gone and dt >= s.delay then
                        s.gone, s.at = true, world.t
                        call("OnParticleUpdate", { index = s.idx, controlPoint = 1, position = Vector(5, s.vy, 0) })
                    end
                    if s.gone then
                        local sy = s.o.y + s.vy * (world.t - s.at)
                        if math.abs(sy - s.o.y) <= 2400 and hero.pos:Distance2D(Vector(s.o.x, sy, 128)) < 70 + 24 then hits = hits + 1 end
                    end
                end
            end
            king.alive = false
            for i = #log_lines, 1, -1 do
                if log_lines[i]:find("danger: saws, walking to", 1, true) or log_lines[i]:find("danger: stepping out to", 1, true) then
                    steps = steps + 1
                end
            end
            for _, s in ipairs(saws) do call("OnParticleDestroy", { index = s.idx, destroyImmediately = false }) end
            world.order_lag, hero.pending = nil, nil
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(hits == 0, string.format("ряд из 20 пил: бот попал под пилу (кадров с касанием %d, шагов %d)", hits, steps))
            collect_errors(tag .. " ряд из 20 пил")
        end

        -- ю7) двадцать шестой тест (карта-городок): до открытия выхода бот идёт ждать к двери, а место ожидания за
        --     домом, которого нет в сетке проходимости; дойти не вышло — он ждал там, куда дошёл, в углу в 600 от
        --     двери, и обход был у него за спиной. Теперь он идёт путём союзника, дошедшего до двери
        do
            build_hud({ "combat_survive_arena" }, { Survive = false, GetBackstage = false })
            hero.move_to, hero.attack, hero.pending = nil, nil, nil
            hero.pos = Vector(-12000, 12000, 128)
            local h0 = hero.pos:Clone()
            server_event("ui_notification", { notification_type = 0 })
            local left_was = world.gamemode.fields.m_nPhaseTimeLeft
            world.gamemode.fields.m_nPhaseTimeLeft = 8
            -- (дальше 1500 от места, где этап начался: ближе — это дверь, которой вошли, см. exit_spot)
            local door = npc("npc_dota_building_airlock_indicator", 2, h0.x + 1800, h0.y, { hp = 1, max_hp = 1 })
            world.walls = { { x = h0.x + 1000, y1 = h0.y - 1600, y2 = h0.y + 1600 } }
            local mate = world.allies[1]
            local mate_at = mate.pos
            local route = { Vector(h0.x - 100, h0.y + 400, 128), Vector(h0.x + 300, h0.y + 1200, 128), Vector(h0.x + 800, h0.y + 1800, 128),
                Vector(h0.x + 1200, h0.y + 1800, 128), Vector(h0.x + 1500, h0.y + 1000, 128), Vector(door.pos.x - 150, door.pos.y + 150, 128) }
            for _, r in ipairs(route) do
                mate.pos = r
                frames(9)
            end
            hero.move_to, hero.attack, hero.pending = nil, nil, nil
            hero.pos = h0:Clone()
            -- (обход в макете длинный: к началу следа и вдоль него вокруг стены, ~4000)
            local best = math.huge
            for _ = 1, 420 do
                frame()
                best = math.min(best, hero.pos:Distance2D(door.pos))
                if best <= 500 then break end
            end
            world.walls = nil
            door.alive = false
            mate.pos = mate_at
            world.gamemode.fields.m_nPhaseTimeLeft = left_was
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(best <= 500, string.format("ожидание у двери за домом: бот так и не обошёл дом (ближе всего к двери %.0f)", best))
            collect_errors(tag .. " ожидание у двери за домом")
        end

        -- ю8) двадцать седьмой тест: бой с боссом (Pugna) — его Decrepify и Life Drain отогнали героя, и он 15 с бил
        --     крипов рядом с собой. Босс в 1400 (дальше атаки), три крипа в 300 (в её радиусе): бот идёт к боссу
        do
            build_hud({ "combat_4_pugna_automaton" }, { DefeatBoss = false })
            hero.move_to, hero.attack, hero.pending = nil, nil, nil
            hero.pos = Vector(-3000, 3000, 128)
            local p = hero.pos:Clone()
            local mates_at = {}
            for i, m in ipairs(world.allies) do mates_at[i] = m.pos; m.pos = Vector(9000 + i * 100, -14000, 128) end
            local boss = npc("npc_dota_practice_t27_boss_automaton", 3, p.x + 1400, p.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local creeps = {}
            for i = 1, 3 do
                creeps[i] = npc("npc_dota_dark_carnival_clown_melee", 3, p.x - 300, p.y + (i - 2) * 120, { hp = 50000, max_hp = 50000, speed = 0 })
            end
            local closest = math.huge
            for _ = 1, 80 do
                frame()
                closest = math.min(closest, hero.pos:Distance2D(boss.pos))
            end
            local shot_creeps = false
            for _, c in ipairs(creeps) do if c.hp < c.max_hp then shot_creeps = true end end
            boss.alive = false
            for _, c in ipairs(creeps) do c.alive = false end
            for i, m in ipairs(world.allies) do m.pos = mates_at[i] end
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(closest <= 800, string.format("бой с боссом: бот не идёт к боссу, а стоит у крипов (ближе всего к боссу %.0f%s)",
                closest, shot_creeps and ", крипов бил" or ""))
            collect_errors(tag .. " бой с боссом: босс, а не крипы")
        end

        -- ю9) двадцать восьмой тест. Песня Ларго: между тактами игра держит песни на перезарядке (0,35 с, хотя нот не
        --     было), и бот со своим счётом такта 10 с бегал в песне, не сыграв ни ноты. В макете песни доступны 0,4 с
        --     в начале каждой секунды, счёт бота сдвинут на полсекунды: ноты должны идти, как только песни вернулись
        do
            build_hud({ "combat_survive_arena" }, { Survive = false })
            hero.move_to, hero.attack, hero.pending = nil, nil, nil
            hero.pos = Vector(-9000, 2000, 128)
            local p = hero.pos:Clone()
            local saved_name, saved_class, saved_abilities = hero.name, hero.class, hero.abilities
            hero.name, hero.class = "npc_dota_hero_largo", "CDOTA_Unit_Hero_Largo"
            hero.mana, hero.hp = hero.max_mana, hero.max_hp
            local kit = {
                ability("largo_frogstomp", { behavior = B_POINT + B_AOE, range = 600, cast_point = 0.2, mana_cost = 40,
                    specials = { radius = 250 } }),
                ability("largo_catchy_lick", { behavior = B_UNIT, target_team = 2, range = 500, cast_point = 0.2, mana_cost = 40 }),
                ability("largo_croak_of_genius", { behavior = B_UNIT, target_team = 1, range = 700, cast_point = 0.1, mana_cost = 40 }),
                ability("largo_amphibian_rhapsody", { behavior = 512, ult = true, cd_len = 1, mana_cost = 0, cast_point = 0 }),
                ability("largo_song_fight_song", { mana_cost = 5, cd_len = 0.2, cast_point = 0 }),
                ability("largo_song_double_time", { mana_cost = 5, cd_len = 0.2, cast_point = 0 }),
                ability("largo_song_good_vibrations", { mana_cost = 5, cd_len = 0.2, cast_point = 0 }),
            }
            hero.abilities = {}
            for i, a in ipairs(kit) do hero.abilities[i - 1] = a; hero.abilities[a.name] = a end
            for k = 1, 4 do kit[k].cd = world.t + 9999 end
            for k = 1, 3 do kit[k].hidden = true end
            local boss = npc("npc_dota_practice_largo_boss_t28", 3, p.x + 400, p.y,
                { hp = 900000, max_hp = 900000, ancient = true, considered_hero = true, speed = 0, attack_range = 0, damage = 0 })
            local no_target = Ability.CastNoTarget
            local notes, used_until = 0, 0
            Ability.CastNoTarget = function(a, ...)
                if a == kit[5] or a == kit[6] or a == kit[7] then
                    notes = notes + 1
                    -- (одна нота на окно: до начала следующего)
                    used_until = math.floor(world.t - 0.5) + 1.5
                end
                return no_target(a, ...)
            end
            for _ = 1, 170 do
                -- окно песен: первые 0,4 с каждой секунды, считая от x,5 (а не от начала песни у бота)
                local phase = (world.t - 0.5) % 1.0
                local open = phase < 0.4 and world.t >= used_until
                for k = 5, 7 do kit[k].cd = open and 0 or (world.t + (phase < 0.4 and (1.0 - phase) or (1.0 - phase))) end
                hero.mana, hero.hp = hero.max_mana, hero.max_hp
                frame()
            end
            Ability.CastNoTarget = no_target
            boss.alive = false
            hero.name, hero.class, hero.abilities = saved_name, saved_class, saved_abilities
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(notes >= 5, string.format("песня Ларго: игра держит ритм, а бот сыграл за 8,5 с только %d нот", notes))
            collect_errors(tag .. " песня Ларго по ритму игры")
        end

        -- ю10) «тартилерия» — пирожковая катапульта: бросок на 5000 (замах 0,7, пирог 950 в с, круг 275); из-за 3100 её
        --      каст карта опасности не видела, и пирог прилетал в место, где на карте ничего не было (591)
        do
            build_hud({ "combat_survive_arena" }, { Survive = false })
            hero.move_to, hero.attack, hero.pending = nil, nil, nil
            hero.pos = Vector(9000, 12000, 128)
            local p = hero.pos:Clone()
            local cat = npc("npc_dota_practice_pie_catapult_t28", 3, p.x - 4000, p.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local pie = ability("pie_catapult_pie_launch", { behavior = B_POINT + B_AOE, cast_point = 0.7, range = 5000, cd_len = 5 })
            cat.abilities[0] = pie
            -- (герой стоит: иначе он идёт бить катапульту и уходит из круга и без карты опасности)
            local speed = hero.speed
            hero.speed = 0
            frames(3)
            pie.phase = true
            frames(14)
            pie.phase = false
            frames(100)
            hero.speed = speed
            cat.alive = false
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(logged("from pie_catapult_pie_launch"), "катапульта из 4000: карта опасности не видит пирог, летящий в героя")
            collect_errors(tag .. " катапульта издалека")
        end

        -- ю11) Bloodstone (активка — вампиризм заклинаний 70% на 5 с, перезарядка 30): жался в каждом бою, где рядом два
        --      крипа. На полном здоровье с тремя врагами рядом — нет; здоровье пошло вниз (100% -> 70% за секунду) — да
        do
            build_hud({ "combat_survive_arena" }, { Survive = false })
            hero.move_to, hero.attack, hero.pending = nil, nil, nil
            hero.pos = Vector(-3000, 12000, 128)
            local p = hero.pos:Clone()
            local stone = ability("item_bloodstone", { behavior = B_NO_TARGET, cast_point = 0, cd_len = 30, mana_cost = 0 })
            local saved_item = hero.items[3]
            hero.items[3], hero.items.item_bloodstone = stone, stone
            local foes = {}
            for i = 1, 3 do
                foes[i] = npc("npc_dota_dark_carnival_clown_melee", 3, p.x + 500, p.y + (i - 2) * 150, { hp = 50000, max_hp = 50000, speed = 0 })
            end
            for _ = 1, 40 do
                hero.hp = hero.max_hp
                frame()
            end
            local early = stone.cd > world.t
            for k = 1, 20 do
                hero.hp = hero.max_hp * (1 - 0.015 * k)
                frame()
            end
            for _ = 1, 20 do frame() end
            local later = stone.cd > world.t
            for _, f in ipairs(foes) do f.alive = false end
            hero.items[3], hero.items.item_bloodstone = saved_item, nil
            hero.hp = hero.max_hp
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(not early, "Bloodstone нажат на полном здоровье (рядом три врага)")
            assert(later, "Bloodstone не нажат, когда здоровье пошло вниз (100% -> 70% за секунду)")
            collect_errors(tag .. " Bloodstone")
        end

        -- ю12) двадцать девятый тест. Снежок Таска катится за героем (350 в с, 4 с после замаха 1,5 с): бот шагал вбок,
        --      Таск поворачивал следом, и шар догонял (321 и 511). Таск в 700, лицом к герою, весь замах и бег
        --      поворачивается за ним; касание — ближе 220 + 25 в с + 24. Герой 320 в с — медленнее шара
        do
            build_hud({ "combat_survive_arena" }, { Survive = false })
            hero.move_to, hero.attack, hero.pending = nil, nil, nil
            hero.pos = Vector(-9000, -12000, 128)
            local p = hero.pos:Clone()
            local tusk = npc("npc_dota_practice_undead_tusk_t29", 3, p.x - 700, p.y, { hp = 900000, max_hp = 900000, speed = 0,
                attack_range = 0, damage = 0 })
            local ball = ability("dark_carnival_undead_tusk_bone_ball", { behavior = B_UNIT, cast_point = 0.1, range = 1250, cd_len = 21 })
            tusk.abilities[0] = ball
            local yaw = 0
            local get_rotation = Entity.GetRotation
            Entity.GetRotation = function(e)
                if e ~= tusk then return get_rotation(e) end
                return setmetatable({}, { __index = { GetForward = function() return Vector(math.cos(yaw), math.sin(yaw), 0) end } })
            end
            frames(3)
            ball.phase = true
            frame(); frame()
            ball.phase = false
            local windup, roll = math.floor(1.5 / TICK), math.floor(4.0 / TICK)
            local touch, closest = 0, math.huge
            for i = 1, windup + roll do
                local dx, dy = hero.pos.x - tusk.pos.x, hero.pos.y - tusk.pos.y
                local d = math.max(1, math.sqrt(dx * dx + dy * dy))
                yaw = math.atan(dy, dx)
                if i > windup then
                    tusk.pos = Vector(tusk.pos.x + dx / d * 350 * TICK, tusk.pos.y + dy / d * 350 * TICK, 128)
                    if d < 220 + 25 * (i - windup) * TICK + 24 then touch = touch + 1 end
                    closest = math.min(closest, d)
                end
                frame()
            end
            Entity.GetRotation = get_rotation
            tusk.alive = false
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(logged("from dark_carnival_undead_tusk_bone_ball"), "снежок за героем: карта опасности его не видит")
            assert(touch == 0, string.format("снежок за героем: шар догнал героя (кадров касания %d, ближе всего %.0f)", touch, closest))
            collect_errors(tag .. " снежок за героем")
        end

        -- ю13) двадцать девятый тест. Аванпосты у Ларго: заклинание захвата по имени не нашлось («spell none», десять
        --      кликов — и ничего). Сначала заклинания нет совсем — в журнале слоты героя; потом оно только в слоте 27
        --      (NPC.GetAbility по имени его не отдаёт), и захват начинает только его каст
        do
            build_hud({ "combat_survive_arena" }, { Survive = false, GetBackstage = false })
            -- (на часах этапа 2 минуты: с 15 с до конца бот ждёт у выхода, а не идёт к доп. заданиям)
            local left_was = world.gamemode.fields.m_nPhaseTimeLeft
            world.gamemode.fields.m_nPhaseTimeLeft = 120
            hero.move_to, hero.attack, hero.pending = nil, nil, nil
            hero.pos = Vector(-9000, 9000, 128)
            local p = hero.pos:Clone()
            local post_a = npc("npc_dota_dark_carnival_channel_outpost", 2, p.x + 600, p.y - 200, { hp = 1, max_hp = 1 })
            frames(10)
            post_a.alive = false
            frames(45)
            assert(logged("channel: no capture spell on the hero"), "аванпост без заклинания: в журнале нет слотов героя")
            local post = npc("npc_dota_dark_carnival_channel_outpost", 2, p.x + 600, p.y + 200, { hp = 1, max_hp = 1 })
            local capture = ability("ability_dark_carnival_channel_outpost", { behavior = B_UNIT, hidden = true, cast_point = 0,
                range = 300, cd_len = 0, mana_cost = 0 })
            hero.abilities[27] = capture
            local prepare, cast_target, is_chan = Player.PrepareUnitOrders, Ability.CastTarget, Ability.IsChannelling
            local channel_from, frame_no, taken = nil, 0, false
            Player.PrepareUnitOrders = function(...)
                channel_from = nil                             -- любой другой приказ сбивает канал
                return prepare(...)
            end
            Ability.CastTarget = function(a, target, ...)
                local r = cast_target(a, target, ...)
                if a == capture and target == post and hero.pos:Distance2D(post.pos) <= 330 then channel_from = frame_no end
                return r
            end
            Ability.IsChannelling = function(a)
                if a == capture then return channel_from ~= nil end
                return is_chan(a)
            end
            for i = 1, 300 do
                frame_no = i
                frame()
                if channel_from and frame_no - channel_from >= 118 then taken = true break end   -- 6 с канала
            end
            Player.PrepareUnitOrders, Ability.CastTarget, Ability.IsChannelling = prepare, cast_target, is_chan
            hero.abilities[27] = nil
            post.alive = false
            world.gamemode.fields.m_nPhaseTimeLeft = left_was
            kill(world.hud)
            world.hud = nil
            frames(10)
            assert(taken, "аванпост: заклинание захвата в слоте 27 (по имени не находится) — захват не начат или сбит")
            collect_errors(tag .. " аванпост: заклинание по слотам")
        end
        io.stdout:write(tag .. ": свободная кнопка (с ролями и без), бой в круге захвата без выхода из него, катание на мяче: на площадку до старта; игра в ящики: кнопка до старта и ровно три ящика; восемь плит: со старой на свободную новую; после доджера назад к боссу не идёт; одноколёсное дерби: два круга по настоящей трассе, и по повёрнутой; щупальце: бой с крипами без отступления, выход из полосы удара; Snakekiss на раненого союзника и не во время хода доджера; катящийся мяч; плеть — шаг вбок; удар Морфлинга по каналу; прожектор на thinker'е; пузырь от пилы; выстрел остротомёта; удар по союзнику не на нас; Ion Shell и Aether Remnant; разбег зверя с разворотом; Largo: заклинания, песня и ноты; трещины плети по эффекту; дистанция до босса; Overwhelming Odds в толпе и ожидание пачки; Largo: из песни ради Lick, Lick при уклонении; Pugna: Decrepify и Life Drain; шлюз: примочка с пола, стоп при диалоге, тайм-аут у цели; ящик на этапе босса; выход за домом путём союзника; снаряд остротомёта, Gush, Backstroke, дистанция до шамана; Icicle Bomb; кнопка до начала раунда, старая кнопка у финального босса; ряд из 20 пил; ожидание у двери за домом; бой с боссом: босс, а не крипы; песня Ларго по ритму игры; катапульта издалека; Bloodstone; снежок за героем; аванпост: заклинание по слотам — OK\n")
    end

    -- 3. комбо по клавише
    set_switch(page .. "/Self-Play/Enable", false)
    for path, w in pairs(widgets) do if path:find("/Combo/Combo Key$") then w.down = true end end
    frames(120)
    for path, w in pairs(widgets) do if path:find("/Combo/Combo Key$") then w.down = false end end
    set_switch(page .. "/Self-Play/Enable", true)
    collect_errors(tag .. " комбо")

    -- 4. герой мёртв, затем жив
    world.hero.alive, world.hero.hp = false, 0
    frames(60)
    world.hero.alive, world.hero.hp = true, world.hero.max_hp
    frames(60)
    collect_errors(tag .. " смерть")

    -- 5. конец матча и новый матч: игровое время начинается заново
    world.t = world.t + 1500
    frames(40)
    call("OnGameEnd")
    world.in_game = false
    frames(60)
    world.in_game, world.t, world.match_id, world.hud = true, 5.0, world.match_id + 1, nil
    build_match()
    frames(600)                        -- ~30 с нового матча
    collect_errors(tag .. " матч 2")
    local second_orders = order_count

    -- 5а. открытая лавка без рецептов и без окна сокетов (восемнадцатый тест: 7 FPS при открытой лавке — дважды
    --        в секунду JS-обход всего интерфейса в поисках окна «Заменить примочку?» и раз в 2 с — всей лавки ради
    --        картинок рецептов). Ни одного такого обхода, пока они не нужны
    do
        -- (автоигра выключена: без покупок и без похода к лавке модуль лавки только читает её и следит за окнами —
        -- то, что здесь и проверяется; иначе «завершённый» визит в общем конфиге сбивал следующие сценарии)
        set_switch(page .. "/Self-Play/Enable", false)
        local hero_at = world.hero.pos:Clone()
        -- (враги макета идут к стоящему герою: после сценария они возвращаются на свои места)
        local foes_at = {}
        for i, e in ipairs(world.enemies) do foes_at[i] = e.pos:Clone() end
        world.hud = panel("DotaHud", {}, {
            panel("DarkCarnivalGameHUD", { "Airlock" }, { panel("StageObjectiveList", {}, {}) }),
            panel("CustomUIRoot", { "ShopIsOpen" }, {
                panel("ShopFrame", {}, { panel("BasicItemsContainer", {}, {}), panel("RecipeItemsContainer", {}, {}) }),
            }),
        })
        local run_script = Engine.RunScript
        local walks = {}
        Engine.RunScript = function(js, p)
            if js:find("ReplaceAugment", 1, true) then walks[#walks + 1] = "«Заменить примочку?»" end
            if js:find("dc_item", 1, true) then walks[#walks + 1] = "картинки лавки" end
            return run_script(js, p)
        end
        frames(100)
        Engine.RunScript = run_script
        -- (лавка закрыта; дальше шаг «2д» заново выставляет шлюз)
        kill(world.hud)
        world.hud = nil
        frames(5)
        world.hero.pos, world.hero.move_to, world.hero.attack = hero_at, nil, nil
        for i, e in ipairs(world.enemies) do if foes_at[i] then e.pos = foes_at[i] end end
        set_switch(page .. "/Self-Play/Enable", true)
        assert(#walks == 0, "открытая лавка: JS-обходы интерфейса без нужды (" .. #walks .. ", первый: " .. tostring(walks[1]) .. ")")
        collect_errors(tag .. " открытая лавка")
    end

    -- 5б. перезагрузка скриптов посреди матча (восемнадцатый тест: игра пересоздаёт героя, чит перезагружает
    --     скрипты; память об отработанных комнатах пропадала, и бот шёл к плитам прошлой комнаты за 5400). Комната
    --     у лавочника отработана (новый этап), скрипт перезагружен: в новом шлюзе к старому лавочнику бот не идёт
    do
        local keeper
        for _, e in ipairs(world.ents) do
            if e.name == "npc_dota_dark_carnival_funhouse_event_npc_funhouse_shopkeeper" and e.alive then keeper = e end
        end
        assert(keeper, "перезагрузка: в макете нет лавочника")
        local hero = world.hero
        hero.pos, hero.move_to, hero.attack = Vector(keeper.pos.x + 300, keeper.pos.y, 128), nil, nil
        for _, e in ipairs(world.enemies) do e.alive = false end
        build_hud({ "Airlock" }, { GoShopping = true, StandOnPressurePlate = false })
        frames(10)
        server_event("ui_notification", { notification_type = 0 })     -- новый этап: эта комната отработана
        frames(5)
        assert((config["dc_shared/old_rooms"] or "") ~= "", "перезагрузка: отработанные комнаты не записаны в конфиг")
        call("OnPreReload")
        script = dofile(SCRIPT)
        set_switch(page .. debug_path, true)
        for path, w in pairs(widgets) do
            if w.kind == "switch" and path:find("/Enable$") and not path:find("/Self%-Play/Enable$") then w:Set(true) end
        end
        set_switch(page .. "/Self-Play/Enable", true)
        -- новый шлюз с заданием «Загляните в лавку»; герой в 900 от старого лавочника
        hero.pos = Vector(keeper.pos.x + 900, keeper.pos.y, 128)
        build_hud({ "Airlock" }, { GoShopping = false, StandOnPressurePlate = false })
        local before = 0
        for _, line in ipairs(log_lines) do if line:find("task shop", 1, true) then before = before + 1 end end
        frames(60)
        local after = 0
        for _, line in ipairs(log_lines) do if line:find("task shop", 1, true) then after = after + 1 end end
        kill(world.hud)
        world.hud = nil
        frames(5)
        assert(after == before, "перезагрузка: бот пошёл к лавочнику отработанной комнаты")
        collect_errors(tag .. " перезагрузка посреди матча")
    end

    -- 6. клавиша паузы и выключение
    for path, w in pairs(widgets) do if path:find("/Self%-Play/Pause Key$") then w.pressed = true end end
    frames(20)
    set_switch(page .. "/Self-Play/Enable", false)
    frames(20)
    call("OnPreReload")
    collect_errors(tag .. " выключение")
    -- свои касты бот за чужие приказы не принимает: в макете чужих кастов нет вовсе, значит и уступок им нет
    -- (в игре после каждого своего заклинания он уступал «доджеру» на 0,55 с и стоял)
    for _, line in ipairs(log_lines) do
        assert(not line:find("ext_yield added ext", 1, true), "бот уступает собственному касту: " .. line)
    end
    io.stdout:write(string.format("%s: матч 1 — приказов %d, убито %d из 8; матч 2 (время с нуля) — приказов %d; волна из 45 врагов — %.3f мс на кадр\n",
        tag, first_orders, first_killed, second_orders, wave_ms))
    return second_orders
end

-- Отдельная загрузка 3.6 с тем же игровым API. Все проверки классической версии остаются выше.
-- Inject local references into an in-memory copy. No test hooks are shipped in the game file.
local function features_36(ru)
    language_ru = ru
    widgets, orders, commands, config, requests = {}, {}, {}, {}, {}
    world.in_game, world.level, world.hud, world.t = true, "camp", nil, 12
    world.state = Enum.GameState.DOTA_GAMERULES_STATE_HERO_SELECTION
    build_match()
    local handle = assert(io.open(SCRIPT, "rb"))
    local source = handle:read("a")
    handle:close()
    source = source:gsub("return suite%s*$", "return suite, routines")
        :gsub("routines.ask_points = event.request", "routines.ask_points = event.request; routines.inspect = {event=event,gc=gc}")
        :gsub("local function read_points%(response%)", "routines.balance = gc; local function read_points(response)")
        :gsub("function hb.cull_target", "routines.axe = hb; function hb.cull_target")
        :gsub("function spot.formation_focus", "routines.arena = spot; routines.match = run; function spot.formation_focus")
        :gsub("local function valid_body", "routines.stage = stage; local function valid_body")
    local pb, json = package.loaded.protobuf, package.loaded["assets.JSON"]
    local old_send, old_team = GC.SendMessage, Player.GetTeamData
    local sent, message, decoded = {}, {}, 0
    package.loaded["assets.JSON"] = {
        encode=function() return "{}" end,
        decode=function(_, key) return message[key] or {} end,
    }
    package.loaded.protobuf = {
        encodeFromJSON=function() return {binary="mock", size=4} end,
        decodeToJSON=function(_, data) decoded=decoded+1; return data end,
        decodeToJSONfromObject=pb.decodeToJSONfromObject,
    }
    GC.SendMessage = function(_, id) sent[id] = (sent[id] or 0) + 1; return true end
    Player.GetTeamData = function() return {selected_hero_id=0} end
    local suite, api = assert(load(source, "@dc36_validation.lua"))()
    local open_file = io.open
    local fs = {stage="working"}
    rawset(io,"open",function(path,mode)
        if mode == "rb" and not fs[path] then return nil end
        return {
            read=function() return fs[path] end,
            write=function(self,body)
                fs[path] = body == "upgrade" and "corrupt" or body
                return self
            end,
            close=function() return true end,
        }
    end)
    local ok, staged = pcall(api.stage,"stage","upgrade")
    rawset(io,"open",open_file)
    assert(ok and not staged and fs.stage == "working" and fs["stage.backup"] == "working", "нет восстановления повреждённой записи")
    script = suite
    local function get(path)
        return assert(widgets["Miscellaneous/Other/Dark Carnival/" .. path], path)
    end
    local lobby = ru and "Лобби" or "Lobby"
    local page = ru and "Бот" or "Autoplay"
    local pick = lobby .. "/Hero Select/"
    local farm = get(pick .. "Farm Scarce Tickets")
    assert(not farm:Get())
    local menu = get(pick .. "Heroes")
    for _, name in ipairs(menu:List()) do menu:Set(name, name == "lina" or name == "gyrocopter") end
    get(pick .. "Auto Pick"):Set(true)
    get(page .. "/Self-Play/Enable"):Set(true)
    get(lobby .. "/Upgrades/Spend Upgrade Points"):Set(false)
    local function tick(seconds)
        world.clock = world.clock + seconds
        call("OnFrame")
    end
    local function reply(id, key, data)
        message[key] = data
        local n = decoded
        call("OnGCMessage", {binary_buffer_recv=key, size=#key, msg_type=id})
        assert(decoded == n + 1, "GC должен декодироваться один раз")
    end
    local gc, event = api.inspect.gc, api.inspect.event
    tick(0.55)
    local account = tonumber(GC.GetSteamID()) - 76561197960265728
    local data = {event_id=54, account_id=account+1, active_season_id=2,
        completed_actions={{action_id=9000, times_completed=55}}}
    reply(7388, "points", data)
    assert(not gc.known and gc.cogs == 0, "приняты чужие шестерёнки")
    data.account_id = account
    reply(7388, "points", data)
    assert(gc.known and gc.cogs == 55 and not sent[8944], "кеш либо запрос билетов при выключенной опции")
    farm:Set(true)
    assert(sent[8944] == 1, "нужен один запрос инвентаря")
    reply(8945,"foreign_world",{overworld_id=11, user_data={token_inventory={token_counts={}}}})
    assert(not gc.tokens, "приняты билеты другого акта")
    local inventory = {overworld_id=12, user_data={token_inventory={token_counts={
        {token_id=3,token_count=15}, {token_id=10,token_count=10}, {token_id=6,token_count=1},
    }}}}
    reply(8945,"inv",inventory)
    assert(event.rank({"gyrocopter","lina"})[1] == "lina", "порядок по дефициту")
    local tokens = gc.tokens
    gc.tokens = {}
    assert(event.rank({"axe","mars"})[1] == "axe" and event.rank({"mars","axe"})[1] == "mars", "нарушен порядок при равном счёте")
    gc.tokens = tokens
    tick(1)
    assert(table.concat(commands," "):find("npc_dota_hero_lina",1,true), "автопик обошёл дефицит")
    farm:Set(false)
    farm:Set(true)
    for _ = 1,6 do tick(3.2) end
    assert(sent[8944] == 4, "запрос билетов не остановился после двух повторов")
    farm:Set(false)
    assert(not gc.tokens)
    local classic = get("Dark Carnival/Version/Classic 2.1")
    classic:Set(true)
    local classic_suite, classic_api = assert(load(source, "@dc21_validation.lua"))()
    script = classic_suite
    data.account_id = account + 1
    reply(7388,"points",data)
    assert(not classic_api.balance.known, "классический режим принял чужой баланс")
    data.account_id = account
    reply(7388,"points",data)
    assert(classic_api.balance.cogs == 55, "в классическом режиме нет своего баланса")
    classic:Set(false)
    script = suite
    GC.SendMessage, Player.GetTeamData = old_send, old_team
    package.loaded.protobuf, package.loaded["assets.JSON"] = pb, json
    local hero = assert(world.hero)
    local old_orders, old_lock = Player.PrepareUnitOrders, Item.IsCombineLocked
    local component, lock, writes = ability("item_kaya", {}), false, 0
    hero.items.item_kaya = component
    Item.IsCombineLocked = function(it) assert(it == component); return lock end
    Player.PrepareUnitOrders = function(_, order, target, _, item)
        assert(order == Enum.UnitOrder.DOTA_UNIT_ORDER_SET_ITEM_COMBINE_LOCK and item == component)
        writes, lock = writes + 1, target == 1
        return true
    end
    local plan = {item="item_manta"}
    local part = {item="item_yasha"}
    assert(api.protect_part(plan,part) == false and lock and writes == 1, "компонент не защищён")
    assert(api.protect_part(plan,part) == true and writes == 1, "повторная блокировка")
    world.clock = world.clock + 1
    api.unlock_parts(true)
    assert(not lock and writes == 2, "компонент остался заблокирован")
    api.unlock_parts(true)
    lock = true
    assert(api.protect_part(plan,part))
    api.unlock_parts(true)
    assert(lock and writes == 2, "снята ручная блокировка")
    lock = false
    Player.PrepareUnitOrders = function() return false end
    assert(api.protect_part(plan,part) == nil, "покупка разрешена после отказа в блокировке")
    hero.items.item_kaya_and_sange = ability("item_kaya_and_sange", {})
    assert(api.protect_part({item="item_yasha_and_kaya"},part) == nil, "разрешена вторая пара")
    assert(api.protect_part({item="item_yasha"},nil) == nil, "разрешена конфликтующая автосборка")
    hero.items.item_kaya = nil
    assert(api.protect_part({item="item_yasha"},nil), "запрещена одиночная деталь")
    hero.items.item_kaya_and_sange = nil
    Player.PrepareUnitOrders, Item.IsCombineLocked = old_orders, old_lock
    hero.items.item_kaya = nil
    local units = {}
    for i=1,7 do units[i] = {npc=world.enemies[1],x=i*8,y=0,name="clown"} end
    local cull = api.axe.cull_target
    assert(cull(units,0,0,400,240,false))
    units[7] = nil
    assert(not cull(units,0,0,400,240,false))
    for i=1,3 do units[i].name="captain" end
    assert(cull(units,0,0,400,240,false))
    hero.name = "npc_dota_hero_axe"
    local mate = assert(world.allies[1])
    mate.name, mate.pos = "npc_dota_hero_legion_commander", hero.pos
    mate.mods.modifier_legion_commander_gladiators_unite = true
    api.arena.formation_focus(hero,units,hero.pos,1,world.t,false)
    assert(api.match.guard_zone and api.match.priority == units[1], "танк потерял арену или капитана")
    api.arena.formation_focus(hero,units,hero.pos,1,world.t,true)
    assert(not api.match.guard_zone and not api.match.priority, "арена блокирует выход")
    call("OnGameEnd")
    world.state = Enum.GameState.DOTA_GAMERULES_STATE_GAME_IN_PROGRESS
    world.in_game, world.level = false, ""
    collect_errors("3.6")
    io.stdout:write((ru and "RU" or "EN") .. " 3.6: билеты, GC, блокировки, Axe и арена — OK\n")
end

local function run_update(ru)
    features_36(ru)
    language_ru = ru
    widgets, orders, commands, config, requests = {}, {}, {}, {}, {}
    local tag = ru and "RU 3.6" or "EN 3.6"
    local root = "Miscellaneous/Other/Dark Carnival/"
    local page = ru and "Бот" or "Autoplay"
    local lobby = ru and "Лобби" or "Lobby"
    local shop = ru and "Лавка" or "Shop"
    local function get(path)
        return assert(widgets[root .. path], "Нет настройки " .. path)
    end
    world.in_game, world.hud, world.level, world.t = false, nil, "", 0
    world.state = Enum.GameState.DOTA_GAMERULES_STATE_GAME_IN_PROGRESS
    build_match()
    script = dofile(SCRIPT)
    assert(not get("Dark Carnival/Version/Classic 2.1"):Get())
    assert(not get("Dark Carnival/Version/Apply Umbrella preset"):Get())
    local releases = get("Dark Carnival/Version/Run separate upstream releases")
    assert(not releases:Get())
    assert(not get(shop .. "/Updates/Stage Releases"):Get())
    assert(not get(lobby .. "/Telegram & Party/Telegram Network"):Get())
    get(lobby .. "/Achievements/Farm Souvenirs")
    get(page .. "/Dodger v4/Show Hazard Hitboxes"):Set(true)
    get((ru and "Бой (вручную)" or "Combat") .. "/Combo/Combo Key")
    assert(get(page .. "/Self-Play/Exit Positioning"):Get() == 3)
    assert(get(page .. "/What It Does/Independent Minigames"):Get())
    assert(get(page .. "/What It Does/Power Treads Abuse"):Get())
    assert(get(page .. "/Compatibility/Danger Map"):Get())
    assert(get(page .. "/Compatibility/Dodge Yield"):Get() == 550)
    assert(get(shop .. "/Auto-Buy/Build Guide Panel"):Get())
    assert(get(shop .. "/Auto-Buy/Sell a Weak Item for a Strong One"):Get())
    assert(not get(shop .. "/Auto-Buy/Purchase Planner 2.1"):Get())
    local sp = get(page .. "/Self-Play/Enable")
    local build = get(shop .. "/Build Helper/Enable")
    assert(not sp:Get(), "Автоигра включилась при загрузке")
    frames(160)
    collect_errors(tag .. " меню")
    assert(#requests == 0, "3.6: сетевой запрос в меню")
    build:Set(false)
    world.in_game, world.level, world.t = true, "camp", 60
    frames(40)
    collect_errors(tag .. " выключено")
    assert(order_count == 0 and #requests == 0, "3.6: действия при выключенных модулях")
    build:Set(true)
    get(page .. "/Compatibility/Brain Trace Logs/Log Settings/Debug Log"):Set(true)
    sp:Set(true)
    frames(300)
    events()
    frames(300)
    collect_errors(tag .. " первый матч")
    local first = order_count
    assert(first > 5, "3.6: нет приказов в матче")
    assert(#requests > 0, "3.6: статистика не запрошена")
    for _, req in ipairs(requests) do
        assert(req.method == "GET" and req.url:match("^https://") and req.url:find("dc%-build%-brain"), req.url)
    end
    build_hud({"combat_survive_arena"}, {Survive=false, GetBackstage=false})
    for mode = 0, 3 do
        get(page .. "/Self-Play/Exit Positioning"):Set(mode)
        frames(18)
    end
    get(page .. "/What It Does/Wave Tactics 2.1"):Set(true)
    frames(5)
    local pause = get(page .. "/Self-Play/Pause Key")
    pause.pressed = true
    frames(2)
    local paused = order_count
    frames(15)
    assert(order_count == paused, "Пауза 3.6 не остановила управление волной")
    pause.pressed = true
    frames(4)
    get(page .. "/What It Does/Wave Tactics 2.1"):Set(false)
    assert(not get("Dark Carnival/Version/Classic 2.1"):Get())
    world.t = world.t + 1500
    frames(10)
    call("OnGameEnd")
    world.in_game, world.hud = false, nil
    frames(60)
    world.in_game, world.t, world.match_id = true, 5, world.match_id + 1
    build_match()
    frames(600)
    collect_errors(tag .. " второй матч")
    local second_orders = order_count
    sp:Set(false)
    world.hud = panel("DotaHud", {}, {
        panel("DarkCarnivalGameHUD", {"Airlock"}, {panel("StageObjectiveList", {}, {})}),
        panel("CustomUIRoot", {"ShopIsOpen"}, {
            panel("ShopFrame", {}, {panel("BasicItemsContainer", {}, {}), panel("RecipeItemsContainer", {}, {})}),
        }),
    })
    local plan = get(shop .. "/Auto-Buy/Purchase Planner 2.1")
    local custom = get(shop .. "/Build Helper/Enable/Overlay Settings/Custom RU Guide Panel")
    frames(30)
    plan:Set(true)
    custom:Set(true)
    frames(35)
    plan:Set(false)
    custom:Set(false)
    frames(35)
    kill(world.hud)
    world.hud = nil
    collect_errors(tag .. " открытая лавка")
    assert(second_orders > 5, "3.6: нет приказов во втором матче")
    call("OnPreReload")
    call("OnGameEnd")
    collect_errors(tag .. " завершение")
    world.in_game, world.level = false, ""
    local network = get(lobby .. "/Telegram & Party/Telegram Network")
    local token = get(lobby .. "/Telegram & Party/TG Key")
    local endpoint = get(lobby .. "/Telegram & Party/TG Key/Key Settings/Custom Server URL")
    requests = {}
    token:Set("DC-0000-0000-0000")
    frames(30)
    assert(#requests == 0, "Telegram выключен, но ключ был отправлен")
    endpoint:Set("http://mock.invalid")
    network:Set(true)
    frames(30)
    assert(#requests == 0, "небезопасный URL принят")
    endpoint:Set("https://mock.invalid")
    get(lobby .. "/Telegram & Party/TG Key/Key Settings/Verify Key"):Set(true)
    assert(#requests > 0, "не вызвана проверка ключа")
    for _, req in ipairs(requests) do
        assert(req.method == "POST" and req.url == "https://mock.invalid/api/auth/verify", req.url)
    end
    network:Set(false)
    local count = #requests
    frames(40)
    assert(#requests == count, "после отключения Telegram остался активен")
    requests = {}
    get(shop .. "/Updates/Check"):Set(true)
    assert(#requests > 0, "проверка обновлений не вызвана")
    for _, req in ipairs(requests) do
        assert(req.method == "GET" and req.url:match("^https://") and req.url:match("latest%.txt$"), req.url)
    end
    collect_errors(tag .. " обновления и Telegram")
    -- Check the download path, consent and rollback without writing or executing the downloaded text.
    -- Exercise both branches on each full test run.
    local request, open = HTTP.Request, io.open
    local written, path, reads = nil, nil, 0
    local disk = {}
    local body = 'local DC_VERSION = "3.6.1"' .. string.rep(" ", 155000) .. "return suite"
    local release = "assets.data.dc_release_3_6_1"
    releases:Set(ru)
    rawset(io, "open", function(filename, mode)
        path = filename
        if mode == "rb" and disk[filename] == nil then return nil end
        return {
            write = function(self, data)
                assert(mode == "wb")
                written = data
                disk[filename] = data
                return self
            end,
            read = function() assert(mode == "rb"); reads = reads + 1; return disk[filename] end,
            close = function() return true end,
        }
    end)
    HTTP.Request = function(method, url, _, cb)
        assert(method == "GET" and url:match("^https://"))
        if url:match("latest%.txt$") then
            cb({code="200", response="3.6.1"})
        else
            assert(url:find("dark%-carnival%-v3%.6%.1"))
            if ru then assert(url:match("^https://raw%.githubusercontent%.com/")) end
            cb({code="200", response=body})
        end
        return true
    end
    local ok, err = pcall(function()
        get(shop .. "/Updates/Check"):Set(true)
        assert(not written, "Проверка версии записала файл")
        world.in_game = true
        get(shop .. "/Updates/Check"):Set(true)
        assert(not written, "Установка во время матча")
        world.in_game = false
        call("OnUpdateEx")
    end)
    HTTP.Request = request
    rawset(io, "open", open)
    assert(ok, err)
    local expected = ru and "dc_release_3_6_1.lua" or "dark_carnival.lua.pending"
    assert(path == Engine.GetCheatDirectory() .. "\\assets\\data\\" .. expected)
    assert(reads == 1 and written == body)
    if ru then
        assert(config["dc_merged/installed"] == "3.6.1")
        local sentinel = {OnUpdate = function() end}
        package.preload[release] = function() return sentinel end
        assert(dofile(SCRIPT) == sentinel, "Профиль обновления не загрузился")
        config["dc_merged/previous"] = "3.6.1"
        config["dc_merged/installed"] = "3.6.2"
        package.preload["assets.data.dc_release_3_6_2"] = function() error("broken update") end
        assert(dofile(SCRIPT) == sentinel and config["dc_merged/installed"] == "3.6.1",
            "Нет возврата на последнюю рабочую версию")
        package.preload["assets.data.dc_release_3_6_2"] = nil
        releases:Set(false)
        assert(dofile(SCRIPT) ~= sentinel, "Не сработал возврат к встроенной версии")
        package.preload[release], package.loaded[release] = nil, nil
    else
        assert(not config["dc_merged/installed"], "Автозапуск без разрешения")
    end
    io.stdout:write(string.format("%s: %d / %d приказов, меню, события, запросы и смена матча — OK\n", tag, first, second_orders))
    return second_orders
end

local out = io.stdout
local second = {}
local profile = os.getenv("DC_MODERN")
local function run_profile(fn)
    for _, ru in ipairs({ false, true }) do
        local ok, res = xpcall(fn, debug.traceback, ru)
        if not ok then errors[#errors + 1] = (ru and "RU" or "EN") .. ": " .. tostring(res) else second[#second + 1] = res end
        collect_errors(ru and "RU" or "EN")
    end
end
if not profile or profile == "0" then run_profile(run) end
if not profile or profile == "2" then run_profile(function(ru) return run(ru, true) end) end
if not profile or profile == "1" then run_profile(run_update) end
for _, n in ipairs(second) do
    if n <= 5 then errors[#errors + 1] = "во втором матче (игровое время началось заново) автоигра не работает: приказов " .. n end
end
if #errors > 0 then
    out:write("ОШИБКИ (" .. #errors .. "):\n")
    for _, e in ipairs(errors) do out:write("  " .. e .. "\n") end
    error("dark_carnival_smoke: провал", 0)
end
out:write("dark_carnival_smoke: OK\n")
