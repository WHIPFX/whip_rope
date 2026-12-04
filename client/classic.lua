--[[
    whip_rope: the three rope engines (Config.Physics.Solver)
      'classic'  the main branch's rope: client/classic/*.lua, byte for byte (never edit them), loaded into Rope.Classic
                 so they do not replace this branch's functions of the same names
      'verlet'   this branch's Verlet rope (client/physics.lua, collision.lua, contact.lua)
      'xpbd'     the XPBD engine (client/xpbd.lua), the default
    Classic's files see `Rope` as Rope.Classic; what they read but did not define is this resource's own.
]]

local ENGINES = { classic = true, verlet = true, xpbd = true }
local DEFAULT = 'xpbd'

--- The engine in use: 'classic', 'verlet' or 'xpbd' (an unknown setting reads as the default).
function Rope.Engine()
    local s = Config.Physics and Config.Physics.Solver
    if s == 'classic' and not Rope.ClassicReady then return 'verlet' end   -- Classic failed to load
    return ENGINES[s] and s or DEFAULT
end

-- Classic reads the settings page's Verlet tuning as config.lua has it (taken at load, before saved settings apply),
-- so tuning Verlet never changes Classic; the rest of Config is live.
local PINNED = {
    Coupling = { ElasticStretch = true, ElasticPull = true, StiffPull = true, MaxStretch = true, PullBack = true },
    Physics = { EnergyStorageEnabled = true },
}
local pinned = {}
for section, keys in pairs(PINNED) do
    pinned[section] = {}
    for key in pairs(keys) do pinned[section][key] = Config[section] and Config[section][key] end
end
local function sectionView(section)
    return setmetatable({}, { __index = function(_, key)
        if PINNED[section][key] then return pinned[section][key] end
        local live = Config[section]
        return live and live[key]
    end })
end
local classicConfig = setmetatable({ Coupling = sectionView('Coupling'), Physics = sectionView('Physics') },
    { __index = function(_, key) return Config[key] end })

-- Classic's three files, each run with `Rope` as Rope.Classic and Config as above
local FILES = { 'client/classic/physics.lua', 'client/classic/collision.lua', 'client/classic/contact.lua' }
local classic = setmetatable({}, { __index = Rope })
Rope.Classic = classic
Rope.ClassicReady = false
do
    local env = setmetatable({ Rope = classic, Config = classicConfig }, { __index = _G })
    local resource = GetCurrentResourceName()
    local ok, err = pcall(function()
        for _, path in ipairs(FILES) do
            local text = LoadResourceFile(resource, path)
            if not text then error('cannot read ' .. path .. ' (is it in the manifest\'s files?)') end
            local chunk, why = load(text, '@' .. resource .. '/' .. path, 't', env)
            if not chunk then error(why) end
            chunk()
        end
    end)
    Rope.ClassicReady = ok
    if not ok then
        print(('^1[whip_rope] the Classic engine (main\'s rope) did not load, Verlet stands in for it: %s^7'):format(tostring(err)))
    end
end

--- Is Classic the engine in use (and loaded)?
function Rope.UseClassic()
    return Rope.ClassicReady and Rope.Engine() == 'classic'
end

--- A rope's step in Classic; a rope switched from another engine keeps its nodes, not its solve state.
function Rope.ClassicStep(rope, deltaTime)
    if rope.engine ~= 'classic' then rope.engine, rope.xp = 'classic', nil end
    return classic.UpdateRopePhysics(rope, deltaTime)
end
