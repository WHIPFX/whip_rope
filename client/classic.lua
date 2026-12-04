--[[
    whip_rope — THE THREE ROPE ENGINES (Config.Physics.Solver, /whip → Settings → Rope engine)

      'classic'  main's rope, exactly. client/classic/physics.lua, collision.lua and contact.lua are main 1.0.2's own
                 files (12d7add), byte for byte: never edit them. They are loaded here into a table of their own,
                 Rope.Classic, so they do not replace this branch's functions of the same names; while Classic is the
                 engine, a rope's step, its length limit, ropes against ropes and what wakes a resting rope are theirs
                 (the dispatches at the top of client/physics.lua's, collision.lua's and contact.lua's own).
      'verlet'   this branch's Verlet rope: main's, with what was changed here since (client/physics.lua,
                 collision.lua, contact.lua). Its tuning (passes, easy stretch, pulls, backstop) is on the settings page.
      'xpbd'     the XPBD engine (client/xpbd.lua). Experimental. The default.

    Classic's files see `Rope` as Rope.Classic: what they define stays in it, and anything they read that they did not
    define is this resource's own (Rope.Const, Rope.System, Rope.Frame, the shared lists such as Rope.OnRope, which
    collision.lua's `Rope.OnRope = Rope.OnRope or {}` picks up as it is: this file loads after collision.lua). Any other
    global they set stays in their own table too. Everything else (keeping cars, syncing games, the looks, hanging,
    holding) is the same for all three.
]]

local ENGINES = { classic = true, verlet = true, xpbd = true }
local DEFAULT = 'xpbd'

--- The engine in use: 'classic', 'verlet' or 'xpbd' (an unknown setting reads as the default).
function Rope.Engine()
    local s = Config.Physics and Config.Physics.Solver
    if s == 'classic' and not Rope.ClassicReady then return 'verlet' end   -- (main's files failed to load: said once)
    return ENGINES[s] and s or DEFAULT
end

-- CLASSIC'S SETTINGS, AS MAIN HAS THEM. The settings page's Verlet tuning (its easy stretch, pulls, backstop, draw-back
-- and snap-back) is Config.Coupling's and Config.Physics's own, which main's code reads too: tuned for Verlet, Classic
-- would no longer be main's. main's page had none of them, so Classic reads these as config.lua has them (taken as this
-- file loads, before any saved setting is put on); everything else in Config is the live one, as main reads it.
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

-- main's three files, each run with `Rope` as Rope.Classic (and Config as above)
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

--- A rope's step in Classic (main's UpdateRopePhysics). A rope another engine stepped before keeps its nodes, not its
--- solve state.
function Rope.ClassicStep(rope, deltaTime)
    if rope.engine ~= 'classic' then rope.engine, rope.xp = 'classic', nil end
    return classic.UpdateRopePhysics(rope, deltaTime)
end
