--[[
    whip_rope — THE TESTS (plain Lua 5.4: lua54 tests/run.lua [name ...])

    Each scenario builds a little world with tests/harness.lua and steps the rope's real client files through it, then
    checks what came out against physics (weights, forces, speeds) or against what it must never do (NaN, a node
    flung off, a rope through the ground). Most run with both engines; the checks are for XPBD, classic's numbers are
    printed beside them for comparison. `lua54 tests/run.lua classic_unchanged` compares this branch's classic engine
    with another copy of the resource (ROPE_BASE=<dir>, e.g. a checkout of main): the same steps, the same numbers.
]]

package.path = (arg[0]:gsub('[\\/][^\\/]*$', '')) .. '/?.lua;' .. package.path
local H = require('harness')
local vec = H.vec
H.load()
local HERE_ROOT = H.root

local failures, passes = 0, 0
local only = {}
for i = 1, #arg do only[arg[i]] = true end

local function check(cond, what)
    if cond then
        passes = passes + 1
    else
        failures = failures + 1
        print('    FAIL: ' .. what)
    end
end

local function fmt(v) return ('%.2f'):format(v) end

local tests, order = {}, {}
local function test(name, fn)
    tests[name] = fn
    order[#order + 1] = name
end

local G = 9.81

-- The rope's own weight hanging below a fixed end (the fixed node's own mass is held by the end, not the rope)
local function ropeWeight(rope)
    local link = Rope.LinkLength(rope)
    local nodeKg = math.max(0.05, (Config.Xpbd.RopeMass or 1.5) * link)
    return (#rope.nodes - 1) * nodeKg * G
end

-- ============================================================================

test('hanging', function()
    for _, engine in ipairs({ 'classic', 'xpbd' }) do
        H.reset()
        H.config(engine)
        local rope = H.rope({ origin = { fixed = vec(0, 0, 10) }, start = vec(0, 0, 10) })
        H.run(8.0, 60)
        local stretch = H.length(rope) / H.natural(rope) - 1
        print(('  %-7s stretch %s%%  tension %s N  (its weight %s N)'):format(engine, fmt(stretch * 100),
            fmt(rope.originTension or 0), fmt(ropeWeight(rope))))
        check(H.finite(rope), engine .. ': finite')
        if engine == 'xpbd' then
            check(stretch < 0.01, 'xpbd: a hanging rope stretches under 1% (' .. fmt(stretch * 100) .. '%)')
            local w = ropeWeight(rope)
            check(math.abs(rope.originTension - w) / w < 0.05, 'xpbd: tension at the top = its weight within 5%')
        end
    end
end)

test('sag_between_posts', function()
    H.reset()
    H.config('xpbd')
    local rope = H.rope({ origin = { fixed = vec(0, 0, 5) }, tail = { fixed = vec(5, 0, 5) } })
    H.run(8.0, 60)
    local o, t = rope.originTension, rope.tailTension
    local up = (rope.originPullDir and rope.originPullDir.z or 0) * o + (rope.tailPullDir and rope.tailPullDir.z or 0) * t
    local w = ropeWeight(rope) - (Config.Xpbd.RopeMass * Rope.LinkLength(rope)) * G   -- both end nodes on a post
    print(('  ends %s / %s N, lifting %s N of %s N, lowest %s m'):format(fmt(o), fmt(t), fmt(-up), fmt(w), fmt(H.lowest(rope))))
    check(H.finite(rope), 'finite')
    check(math.abs(o - t) / math.max(o, t) < 0.05, 'the two posts carry the same within 5%')
    -- the rope pulls the posts down (and in): their pull's upward part is minus the weight between them
    check(math.abs(-up - w) / w < 0.08, 'the posts hold its weight within 8%')
    check(H.lowest(rope) < 4.6, 'it sags')
end)

test('hanging_player', function()
    for _, engine in ipairs({ 'classic', 'xpbd' }) do
        H.reset()
        H.config(engine)
        local rope = H.rope({ origin = { fixed = vec(0, 0, 6) }, tail = { fixed = vec(5, 0, 6) } })
        local mid = math.floor(#rope.nodes / 2)
        Rope.HangingPlayers[42] = { serverRopeId = rope.serverRopeId, nodeIndex = mid }
        if engine == 'classic' then Rope.SetHangingNodeMass(rope.nodes[mid]) end
        H.run(6.0, 60)
        local held, nHeld, lo, hi = 0.0, 0, math.huge, -math.huge
        H.run(2.0, 60, function()
            if engine == 'xpbd' then
                local u = -(rope.originPullDir.z * rope.originTension + rope.tailPullDir.z * rope.tailTension)
                held, nHeld = held + u, nHeld + 1
                lo, hi = math.min(lo, u), math.max(hi, u)
            end
        end)
        local stretch = H.length(rope) / H.natural(rope) - 1
        local dip = 6 - rope.nodes[mid].position.z
        local line = ('  %-7s dips %s m, stretch %s%%'):format(engine, fmt(dip), fmt(stretch * 100))
        if engine == 'xpbd' then
            local mean = held / nHeld
            local w = (Config.Xpbd.HangMass + (#rope.nodes - 2) * Config.Xpbd.RopeMass * Rope.LinkLength(rope)) * G
            line = line .. ('  posts hold %s N of %s N (swinging %s..%s)'):format(fmt(mean), fmt(w), fmt(lo), fmt(hi))
            check(math.abs(mean - w) / w < 0.05, 'xpbd: the posts hold the player and the rope within 5% (2 s mean)')
            check(stretch < Config.Xpbd.HardStretch + 0.01, 'xpbd: never past the hard stretch')
            check(dip > 1.0, 'xpbd: a player\'s weight pulls the rope well down')
        end
        print(line)
        check(H.finite(rope), engine .. ': finite')
    end
end)

--- A car tied by its back to a post, driven away (heading pi: forward is -y).
local function towPost(engine, overrides, seconds)
    H.reset()
    H.config(engine, overrides)
    local car = H.addVehicle({ pos = vec(0, -6.5, 0.7), heading = math.pi, driver = true, targetSpeed = 8.0, engine = 5.0,
        netId = 7 })
    local rope = H.rope({ origin = { fixed = vec(0, 0, 0.8) }, tail = { vehicle = car, offset = vec(0, -2.2, 0.0) } })
    local most, sumT, nT = 0.0, 0.0, 0
    local farthest = 0.0
    H.run(seconds or 6.0, 60, function(t)
        local tie = GetOffsetFromEntityInWorldCoords(car, 0, -2.2, 0)
        local d = #(tie - vec(0, 0, 0.8))
        if d > farthest then farthest = d end
        if t > 4.0 then
            sumT, nT = sumT + (rope.tailTension or 0), nT + 1
        end
        if (rope.tailTension or 0) > most then most = rope.tailTension end
    end)
    return rope, car, farthest, most, nT > 0 and sumT / nT or 0
end

test('tow_post', function()
    for _, engine in ipairs({ 'classic', 'xpbd' }) do
        local rope, car, farthest, most, mean = towPost(engine)
        local v = #H.entity(car).vel
        print(('  %-7s farthest %s m (rope %s)  car %s m/s at the end  tension mean %s N peak %s N'):format(engine,
            fmt(farthest), fmt(H.natural(rope)), fmt(v), fmt(mean), fmt(most)))
        check(H.finite(rope), engine .. ': finite')
        if engine == 'xpbd' then
            local L = H.natural(rope)
            check(farthest < L * (1 + Config.Xpbd.HardStretch) + 0.4, 'xpbd: the post holds the car at the hard stretch')
            check(v < 1.0, 'xpbd: the car is held')
            -- the engine pushes 5 m/s² on 1500 kg: the rope holds about that
            check(mean > 4500 and mean < 11000, 'xpbd: held with about the engine\'s push (' .. fmt(mean) .. ' N)')
        end
    end
end)

--- Car A driven away, towing car B (no driver: free rolling) by a 6 m rope.
local function towCar(engine, fps, overrides, seconds, between)
    H.reset()
    H.config(engine, overrides)
    local a = H.addVehicle({ pos = vec(0, -10, 0.7), heading = math.pi, driver = true, targetSpeed = 10.0, engine = 4.0,
        netId = 1 })
    local b = H.addVehicle({ pos = vec(0, -3, 0.7), heading = math.pi, netId = 2 })
    local rope = H.rope({ origin = { vehicle = a, offset = vec(0, -2.2, 0) }, tail = { vehicle = b, offset = vec(0, 2.2, 0) } })
    local rel, nRel, most = 0.0, 0, 0.0
    local longest = 0.0
    H.run(seconds or 10.0, fps or 60, function(t)
        if between then between(t, rope, a, b) end
        local va, vb = H.entity(a).vel, H.entity(b).vel
        if t > (seconds or 10.0) - 2.0 then rel, nRel = rel + math.abs(#va - #vb), nRel + 1 end
        local ta = GetOffsetFromEntityInWorldCoords(a, 0, -2.2, 0)
        local tb = GetOffsetFromEntityInWorldCoords(b, 0, 2.2, 0)
        local d = #(ta - tb)
        if d > longest then longest = d end
        if (rope.originTension or 0) > most then most = rope.originTension end
    end)
    return rope, a, b, nRel > 0 and rel / nRel or 0, longest, most
end

test('tow_car', function()
    for _, engine in ipairs({ 'classic', 'xpbd' }) do
        local rope, a, b, rel, longest, most = towCar(engine)
        local va, vb = #H.entity(a).vel, #H.entity(b).vel
        print(('  %-7s towing car %s m/s, towed %s m/s, speed gap (last 2 s) %s, longest %s m, peak %s N'):format(engine,
            fmt(va), fmt(vb), fmt(rel), fmt(longest), fmt(most)))
        check(H.finite(rope), engine .. ': finite')
        if engine == 'xpbd' then
            check(vb > 7.5, 'xpbd: the towed car comes up to speed (' .. fmt(vb) .. ')')
            check(rel < 1.0, 'xpbd: no yo-yo between them (' .. fmt(rel) .. ' m/s)')
            check(longest < H.natural(rope) * (1 + Config.Xpbd.HardStretch) + 0.6, 'xpbd: the rope holds its hard stretch')
        end
    end
end)

test('frame_rates', function()
    local speeds = {}
    for _, fps in ipairs({ 30, 60, 144 }) do
        local rope, _, b, rel = towCar('xpbd', fps)
        speeds[fps] = #H.entity(b).vel
        print(('  %3d fps: towed %s m/s, gap %s'):format(fps, fmt(speeds[fps]), fmt(rel)))
        check(H.finite(rope), fps .. ' fps: finite')
    end
    check(math.abs(speeds[30] - speeds[144]) < 1.0 and math.abs(speeds[60] - speeds[144]) < 1.0,
        'the same tow at 30, 60 and 144 fps (within 1 m/s)')
end)

test('hand_tow', function()
    H.reset()
    H.config('xpbd')
    local car = H.addVehicle({ pos = vec(0, 4.5, 0.7), heading = 0.0, netId = 3 })
    local rope = H.rope({ origin = { hand = true }, tail = { vehicle = car, offset = vec(0, -2.2, 0) } })
    H.world.handPos = vec(0, 0, 1.2)
    local accMost, last = 0.0, 0.0
    local gripMost = 0.0
    local speed = 1.5
    H.run(10.0, 60, function(t)
        if t > 6.0 then speed = 7.0 end
        H.world.handPos = H.world.handPos + vec(0, -speed / 60, 0)
        local v = #H.entity(car).vel
        local acc = (v - last) * 60
        last = v
        if t > 0.5 and acc > accMost then accMost = acc end
        gripMost = math.max(gripMost, rope.originGripFor or 0)
    end)
    local grip = Config.Xpbd.Grip / 1500
    print(('  the car\'s hardest pull %s m/s² (grip allows %s), hand at its grip for %s s'):format(fmt(accMost),
        fmt(grip), fmt(gripMost)))
    check(H.finite(rope), 'finite')
    check(accMost < grip * 1.3, 'a hand pulls a car no harder than its grip')
    check(gripMost > 0.3, 'running off faster than the car can follow: the hand is at its grip (the hold loop lets go)')
end)

test('snap_back', function()
    for _, engine in ipairs({ 'classic', 'xpbd' }) do
        H.reset()
        H.config(engine)
        local rope = H.rope({ origin = { fixed = vec(0, 0, 3) }, tail = { fixed = vec(6.9, 0, 3) } })
        H.run(2.0, 60)
        H.setEnd(rope, 'tail', nil)
        local fastest = 0.0
        H.run(1.0, 60, function() fastest = math.max(fastest, H.maxNodeSpeed(rope, 1 / 60)) end)
        H.run(5.0, 60)
        local still = H.maxNodeSpeed(rope, 1 / 60)
        print(('  %-7s let go at 15%% stretch: fastest node %s m/s, after 6 s %s m/s'):format(engine, fmt(fastest), fmt(still)))
        check(H.finite(rope), engine .. ': finite')
        if engine == 'xpbd' then
            check(fastest > 3.0, 'xpbd: a stretched rope let go springs back')
            check(fastest <= 40.0 + 1e-6, 'xpbd: never faster than 40 m/s')
            check(still < 0.5, 'xpbd: it settles')
        end
    end
end)

test('engine_switch', function()
    local fastest = 0.0
    local rope, _, b = towCar('classic', 60, nil, 6.0, function(t, r)
        if t > 2.0 and t < 4.0 then Config.Physics.Solver = 'xpbd' elseif t >= 4.0 then Config.Physics.Solver = 'classic' end
        fastest = math.max(fastest, H.maxNodeSpeed(r, 1 / 60))
    end)
    print(('  classic -> xpbd -> classic: fastest node %s m/s, towed %s m/s'):format(fmt(fastest), fmt(#H.entity(b).vel)))
    check(H.finite(rope), 'finite through two switches')
    check(fastest < 40.0, 'no node flung by a switch')
end)

test('breaking', function()
    local rope = towPost('xpbd', { ['Xpbd.Breaking'] = true, ['Xpbd.BreakAt'] = 4000.0 }, 4.0)
    local sent = nil
    for _, e in ipairs(H.events) do if e.name == 'whip_rope:snap' then sent = e end end
    print(('  snap sent: %s, tail now %s'):format(tostring(sent ~= nil), tostring(rope.tailType)))
    check(sent ~= nil, 'a rope pulled past its strength tells the server it snapped')
    check(sent and sent.args[2] == 'tail', 'at the end this game pulls with')
    check(rope.tailType == 'free', 'the end comes loose here at once')
    local rope2 = towPost('xpbd', { ['Xpbd.Breaking'] = false }, 4.0)
    local none = true
    for _, e in ipairs(H.events) do if e.name == 'whip_rope:snap' then none = false end end
    check(none and rope2.tailType == 'vehicle', 'Breaking off: it never snaps')
end)

test('hard_length', function()
    H.reset()
    H.config('xpbd')
    local car = H.addVehicle({ pos = vec(0, -9.0, 0.7), heading = math.pi, driver = true, targetSpeed = 6.0, engine = 4.0, netId = 9 })
    local prop = H.addProp({ pos = vec(0, 0, 0.25), mass = 200, netId = 10 })
    local rope = H.rope({ opts = { maxStretch = 0.2 }, origin = { object = prop, offset = vec(0, 0, 0) },
        tail = { vehicle = car, offset = vec(0, -2.2, 0) } })
    local farthest = 0.0
    H.run(8.0, 60, function()
        local d = #(GetOffsetFromEntityInWorldCoords(car, 0, -2.2, 0) - H.entity(prop).pos)
        farthest = math.max(farthest, d)
    end)
    local vp, vc = #H.entity(prop).vel, #H.entity(car).vel
    print(('  dragged prop %s m/s behind car %s m/s, farthest %s m of %s m x 1.2'):format(fmt(vp), fmt(vc), fmt(farthest),
        fmt(H.natural(rope))))
    check(H.finite(rope), 'finite')
    check(farthest < H.natural(rope) * 1.2 + 0.5, 'never far past its hard length')
    check(math.abs(vp - vc) < 1.5, 'the prop is dragged along at the car\'s speed')
end)

test('ground_drag', function()
    H.reset()
    H.config('xpbd')
    local car = H.addVehicle({ pos = vec(0, -3, 0.7), heading = math.pi, driver = true, targetSpeed = 5.0, netId = 11 })
    local rope = H.rope({ origin = { vehicle = car, offset = vec(0, -2.2, 0) },
        layout = function(i, _, link) return vec(0, -0.8 + (i - 1) * link, 0.06) end })
    local lowest = math.huge
    H.run(6.0, 60, function() lowest = math.min(lowest, H.lowest(rope)) end)
    print(('  dragged along the ground: lowest node %s m, rope %s m long'):format(fmt(lowest), fmt(H.length(rope))))
    check(H.finite(rope), 'finite')
    check(lowest > -0.05, 'never through the ground')
    check(H.length(rope) < H.natural(rope) * 1.05, 'trails behind at its length')
end)

test('performance', function()
    for _, engine in ipairs({ 'classic', 'xpbd' }) do
        H.reset()
        H.config(engine)
        local rope = H.rope({ origin = { fixed = vec(0, 0, 5) }, tail = { fixed = vec(5, 0, 5) } })
        local steps = 3000
        local t0 = os.clock()
        for _ = 1, steps do Rope.UpdateRopePhysics(rope, 1 / 60) end
        local us = (os.clock() - t0) / steps * 1e6
        print(('  %-7s %s us a step (%s passes)'):format(engine, fmt(us), Rope.SolvePasses()))
        check(H.finite(rope), engine .. ': finite')
    end
end)

test('settings_page', function()
    -- The page as shared/settings.lua gave it to Whip.configPage, against config.lua's defaults
    local page = H.configPage
    check(page ~= nil, 'the settings page was declared')
    if not page then return end
    local rows, byKey = {}, {}
    for _, g in ipairs(page.groups) do
        for _, r in ipairs(g.settings) do
            rows[#rows + 1] = r
            byKey[r.key] = r
        end
    end
    local function at(path)
        local t = H.defaults
        for part in path:gmatch('[^%.]+') do
            if type(t) ~= 'table' then return nil end
            t = t[part]
        end
        return t
    end
    local bad = {}
    for _, r in ipairs(rows) do
        local v = at(r.key)
        local ok = v ~= nil
        if ok and (r.type == 'number' or r.type == 'int') then
            ok = type(v) == 'number' and (not r.min or v >= r.min) and (not r.max or v <= r.max)
            if r.type == 'int' then ok = ok and math.type(v) == 'integer' or (ok and v == math.floor(v)) end
        elseif ok and r.type == 'bool' then
            ok = type(v) == 'boolean'
        elseif ok and r.type == 'enum' then
            local found = false
            for _, o in ipairs(r.options or {}) do if o.value == v then found = true end end
            ok = found
        end
        if r.shownWhen then
            local dep = byKey[r.shownWhen.path]
            ok = ok and dep ~= nil
        end
        if not ok then bad[#bad + 1] = r.key end
    end
    check(#bad == 0, 'every row names a setting config.lua has, in range, and shows by a row on the page (bad: '
        .. table.concat(bad, ', ') .. ')')
    local solver = byKey['Physics.Solver']
    local values = {}
    for _, o in ipairs(solver and solver.options or {}) do values[o.value] = true end
    check(values.classic and values.xpbd, 'the engine can be set to classic or xpbd')
    local wrong = {}
    for _, r in ipairs(rows) do
        local isX = r.key:match('^Xpbd%.') ~= nil
        local w = r.shownWhen
        if isX and not (w and w.path == 'Physics.Solver' and w.equals == 'xpbd') then wrong[#wrong + 1] = r.key end
        if w and w.path == 'Physics.Solver' and w.equals == 'classic' and isX then wrong[#wrong + 1] = r.key end
    end
    check(#wrong == 0, 'every XPBD setting shows only with XPBD (' .. table.concat(wrong, ', ') .. ')')
    local classicRows = 0
    for _, r in ipairs(rows) do
        if r.shownWhen and r.shownWhen.path == 'Physics.Solver' and r.shownWhen.equals == 'classic' then
            classicRows = classicRows + 1
        end
    end
    print(('  %d rows; %d shown only with Classic'):format(#rows, classicRows))
    check(classicRows >= 5, 'Classic has its own rows too')
end)

test('carry_together', function()
    -- Two ropes, one sagging onto the other, with ropes taking each other's weight (contact between substeps)
    H.reset()
    H.config('xpbd', { ['RopeContact.Enabled'] = true, ['RopeContact.Carry'] = true })
    local a = H.rope({ origin = { fixed = vec(0, -2.8, 3) }, tail = { fixed = vec(0, 2.8, 3) } })
    local b = H.rope({ origin = { fixed = vec(-2.8, 0, 3.8) }, tail = { fixed = vec(2.8, 0, 3.8) } })
    local through = false
    H.run(4.0, 60, function()
        -- where they cross (x ~ 0, y ~ 0): b must stay above a
        local za, zb = math.huge, math.huge
        for _, n in ipairs(a.nodes) do if math.abs(n.position.y) < 0.3 and n.position.z < za then za = n.position.z end end
        for _, n in ipairs(b.nodes) do if math.abs(n.position.x) < 0.3 and n.position.z < zb then zb = n.position.z end end
        if zb < za - 0.08 then through = true end
    end)
    print(('  lowest of each where they cross: a %s, b %s'):format(fmt(H.lowest(a)), fmt(H.lowest(b))))
    check(Rope.Carrying(), 'carry mode is on (ropes step together)')
    check(H.finite(a) and H.finite(b), 'finite')
    check(not through, 'the upper rope rests on the lower one, never through it')
end)

test('hand_lets_go', function()
    -- Holding a rope tied to a car that drives off: past a moment at the grip, the hold loop lets go
    H.reset()
    H.config('xpbd', { ['Drag.Enabled'] = false })
    local car = H.addVehicle({ pos = vec(0, 4.5, 0.7), heading = 0.0, driver = true, targetSpeed = 9.0, engine = 5.0, netId = 4 })
    local rope = H.rope({ origin = { hand = true }, tail = { vehicle = car, offset = vec(0, -2.2, 0) } })
    H.world.handPos = vec(0, 0, 1.2)
    local frames = 0
    H.run(5.0, 60, function()
        frames = frames + 1
        if frames % 12 == 0 then Rope.CheckHeldEnds() end
    end)
    local released = false
    for _, e in ipairs(H.events) do if e.name == 'whip_rope:release' then released = true end end
    print(('  released: %s, origin now %s'):format(tostring(released), tostring(rope.originType)))
    check(released, 'a car pulling harder than the grip takes the rope out of the hand')
    check(rope.originType == 'free', 'the end is loose here at once')
end)

-- The classic engine on this branch against another copy of the resource (ROPE_BASE): same world, same numbers.
test('classic_unchanged', function()
    local base = os.getenv('ROPE_BASE')
    if not base then
        print('  (skipped: set ROPE_BASE to a checkout of main)')
        return
    end
    -- (io.popen runs through cmd.exe on Windows: a Git Bash path /c/... becomes C:/...)
    local function native(path) return (path:gsub('^/(%a)/', '%1:/')) end
    local function trace(root)
        local cmd = ('"%s" "%s/tests/trace.lua" "%s"'):format(native(arg[-1]), native(HERE_ROOT), native(root))
        if package.config:sub(1, 1) == '\\' then cmd = '"' .. cmd .. '"' end
        local p = io.popen(cmd)
        if not p then return '' end
        local out = p:read('a')
        p:close()
        return out
    end
    local mine, theirs = trace(HERE_ROOT), trace(base)
    print(('  this branch %d bytes of trace, base %d'):format(#mine, #theirs))
    check(#mine > 1000 and mine == theirs, 'classic steps every node exactly as before')
end)

-- ============================================================================

for _, name in ipairs(order) do
    if not next(only) or only[name] then
        print(name)
        local ok, err = xpcall(tests[name], debug.traceback)
        if not ok then
            failures = failures + 1
            print('    ERROR: ' .. tostring(err))
        end
    end
end

local unknown = {}
for k, n in pairs(H.unknown) do unknown[#unknown + 1] = k .. '=' .. n end
table.sort(unknown)
if #unknown > 0 then print('natives with no stand-in (answered nil): ' .. table.concat(unknown, ' ')) end
print(('%d passed, %d failed'):format(passes, failures))
os.exit(failures == 0 and 0 or 1)
