--[[
    whip_rope — /ropebench (developer mode): what each rope look costs on this game

    /ropebench [ropes = 10] [seconds = 4]

    Hangs that many test ropes across the view in front of you and draws them in every look in turn (the rope pieces,
    GTA's rope in whip's look, GTA's rope, drawn triangles, the balls), each swinging so every look has new points to
    draw every frame, then prints a table in F8:

      script     the time this resource spends drawing them, a frame (timed as /whipcost times it: the network clock,
                 whole milliseconds summed over hundreds of frames). What the look costs in Lua and its natives.
      frame      the game's own frame time while they were up, against the same seconds with nothing drawn: everything,
                 the game keeping and drawing entities too. Noisier, but the only place an entity's own cost shows.

    The test ropes are this game's alone (no server, no sync, not in Rope.System.ropes) and gone when it ends. Stand
    still and keep the view steady while it runs: the frame time is the whole game's.
]]

Rope.Bench = {}

local LOOKS = { 'segments', 'gtawhip', 'gta', 'poly', 'balls' }
local running = false

--- Test ropes, `count` of them, one behind the other across the view.
local function testRopes(count, center, right, fwd)
    local ropes = {}
    local n = Config.Rope.SegmentCount
    local link = Config.Rope.SegmentLength
    for k = 1, count do
        ropes[k] = {
            id = 'bench' .. k,
            linkLength = link,
            nodes = Rope.BuildRopeNodes(center, n, link),
            props = {},
            propLastPos = {},
            benchFrom = center - right * 2.5 + fwd * ((k - 1) * 0.8),
            benchPhase = k * 0.7,
        }
    end
    return ropes
end

--- Each test rope hung across the view, swinging toward and away from you.
local function sway(ropes, right, fwd, t)
    for _, rope in ipairs(ropes) do
        local n = #rope.nodes
        for i = 1, n do
            local s = (i - 1) / (n - 1)
            local bow = math.sin(math.pi * s)
            local p = rope.benchFrom + right * (s * 5.0) - vector3(0.0, 0.0, bow)
                + fwd * (0.6 * bow * math.sin(t * 2.0 + rope.benchPhase))
            local node = rope.nodes[i]
            node.position, node.previousPosition = p, p
        end
    end
end

--- Draw `ropes` in `look` every frame for `seconds` (nil ropes: nothing drawn, the baseline), timing it.
local function measure(ropes, look, seconds, right, fwd)
    local frames, scriptMs, frameS = 0, 0.0, 0.0
    local started = GetGameTimer()
    while GetGameTimer() - started < seconds * 1000 do
        if ropes then sway(ropes, right, fwd, (GetGameTimer() - started) / 1000.0) end
        local c0 = GetNetworkTimeAccurate()
        if ropes then
            for _, rope in ipairs(ropes) do
                if look == 'poly' then
                    Rope.Mesh.DrawPoly(rope, Rope.RopePoints(rope))
                else
                    Rope.UpdateRopeVisuals(rope)
                end
            end
        end
        scriptMs = scriptMs + (GetNetworkTimeAccurate() - c0)
        frames = frames + 1
        frameS = frameS + GetFrameTime()
        Wait(0)
    end
    return {
        frames = frames,
        scriptUs = frames > 0 and scriptMs * 1000.0 / frames or 0.0,
        frameMs = frames > 0 and frameS * 1000.0 / frames or 0.0,
    }
end

--- One look: loaded, `count` test ropes made in it, measured, taken away. A row for the table.
local function benchLook(look, count, seconds, center, right, fwd)
    local ok, loaded = pcall(Rope.EnsureLookLoaded, look)
    if not ok or not loaded then return { look = look, err = 'would not load' } end
    local ropes = testRopes(count, center, right, fwd)
    sway(ropes, right, fwd, 0.0)
    local made = 0
    for _, rope in ipairs(ropes) do
        local okMade, drawn = pcall(Rope.CreateRopeVisuals, rope, look)
        if okMade and drawn then made = made + 1 end
    end
    local okRun, result = pcall(measure, ropes, look, seconds, right, fwd)
    for _, rope in ipairs(ropes) do pcall(Rope.DestroyRopeVisuals, rope) end
    if not okRun then return { look = look, made = made, err = tostring(result) } end
    return { look = look, made = made, result = result }
end

--- The table, in F8.
local function report(rows, base, count, seconds)
    print(('=== /ropebench: %d ropes of %d nodes, %d s a look ==='):format(count, Config.Rope.SegmentCount, seconds))
    print(('%-10s %5s %12s %10s %10s %10s'):format('look', 'made', 'script us', 'per rope', 'frame ms', 'vs none'))
    print(('%-10s %5s %12s %10s %10.2f'):format('nothing', '', '', '', base.frameMs))
    for _, r in ipairs(rows) do
        if r.err then
            print(('%-10s %5s  %s'):format(r.look, tostring(r.made or '-'), r.err))
        else
            local res = r.result
            print(('%-10s %5d %12.1f %10.1f %10.2f %+10.2f'):format(r.look, r.made, res.scriptUs,
                res.scriptUs / math.max(1, r.made), res.frameMs, res.frameMs - base.frameMs))
        end
    end
    print('script: this resource\'s time drawing them, a frame. frame: the whole game\'s frame time (noisier).')
end

--- Run the bench in a thread of its own. `done(rows, base)` is told when it finishes (tests read it).
function Rope.Bench.Run(count, seconds, done)
    if running then return false end
    running = true
    count = math.max(1, math.min(50, math.floor(tonumber(count) or 10)))
    seconds = math.max(1, math.min(15, tonumber(seconds) or 4))
    CreateThread(function()
        local ped = PlayerPedId()
        local at = GetEntityCoords(ped)
        local f = GetEntityForwardVector(ped)
        local fwd = vector3(f.x, f.y, 0.0)
        local fl = #fwd
        fwd = fl > 0.01 and fwd / fl or vector3(0.0, 1.0, 0.0)
        local right = vector3(fwd.y, -fwd.x, 0.0)
        local center = at + fwd * 4.0 + vector3(0.0, 0.0, 1.5)
        local base = measure(nil, nil, seconds, right, fwd)
        local rows = {}
        for _, look in ipairs(LOOKS) do
            rows[#rows + 1] = benchLook(look, count, seconds, center, right, fwd)
        end
        report(rows, base, count, seconds)
        running = false
        Rope.Util.Notify('Rope bench done: the table is in F8', 'success')
        if done then done(rows, base) end
    end)
    return true
end

-- /ropebench [ropes] [seconds], developer mode only (whip_core decides)
RegisterCommand('ropebench', function(_, args)
    if Whip.core:HasDevTools() ~= true then
        Rope.Util.Notify('That command needs developer mode on (/w)', 'error')
        return
    end
    if not Rope.Bench.Run(args[1], args[2]) then
        Rope.Util.Notify('The rope bench is already running', 'error')
        return
    end
    Rope.Util.Notify('Rope bench running: stand still for about half a minute', 'info')
end, false)
