-- whip_rope tests (plain Lua 5.4): lua54 tests/run.lua [name ...]
-- Each test builds a little world with tests/harness.lua, steps the rope's real client files through it and checks
-- the result against physics (weights, forces, speeds) or what must never happen (NaN, a node flung off, a rope
-- through the ground). Most run both engines: XPBD is checked, classic's numbers are printed beside it.
-- classic_unchanged compares the classic engine with another copy of the resource (ROPE_BASE=<dir>).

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
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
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
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        H.reset()
        H.config(engine)
        local rope = H.rope({ origin = { fixed = vec(0, 0, 6) }, tail = { fixed = vec(5, 0, 6) } })
        local mid = math.floor(#rope.nodes / 2)
        Rope.HangingPlayers[42] = { serverRopeId = rope.serverRopeId, nodeIndex = mid }
        if engine == 'verlet' then Rope.SetHangingNodeMass(rope.nodes[mid]) end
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
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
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

test('new_tie_waits_in_both_engines', function()
    -- A rope re-tied (the tie clears LastCoupleType) pulls nothing for Coupling.AttachGraceMs, in Verlet and XPBD alike
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        local rope = towCar(engine, 60, nil, 3.0)
        local tiedAt = H.world.ms
        rope.originLastCoupleType, rope.tailLastCoupleType = nil, nil
        H.run(0.2, 60)
        check((rope.tailCoupleGraceUntil or 0) > tiedAt, engine .. ': the new tie starts the wait again')
        check((rope.tailPullN or 0) == 0, ('%s: no pull on the towed car during the wait (%s N)'):format(engine,
            fmt(rope.tailPullN or 0)))
    end
end)

test('moves_here', function()
    -- What counts as this game running a rope end: a car or prop it moves, a car only this game has; never a map prop
    -- (every game has its own) or a recorded take's copy
    H.reset()
    H.config('xpbd')
    local own = H.addVehicle({ pos = vec(0, 0, 0.7), netId = 1 })
    local theirs = H.addVehicle({ pos = vec(5, 0, 0.7), netId = 2, owner = H.world.me + 1 })
    local localCar = H.addVehicle({ pos = vec(10, 0, 0.7), networked = false })
    local copy = H.addVehicle({ pos = vec(15, 0, 0.7), networked = false })
    local mapProp = H.addProp({ pos = vec(20, 0, 0.25), networked = false })
    Rope.CopyOf[copy] = own
    local function endOn(kind, id)
        local r = {}
        H.setEnd(r, 'origin', kind == 'object' and { object = id } or { vehicle = id })
        return Rope.Phys.movesHere(r, 'origin')
    end
    check(endOn('vehicle', own), 'a car this game owns')
    check(not endOn('vehicle', theirs), 'not a car another game owns')
    check(endOn('vehicle', localCar), 'a car only this game has')
    check(not endOn('vehicle', copy), 'not a recorded take\'s copy')
    check(not endOn('object', mapProp), 'not a map prop')
    Rope.CopyOf[copy] = nil
end)

test('tow_car', function()
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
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

test('parked_slack', function()
    -- Two parked cars on a slack rope: the rope lies still, neither car is pushed, and both handbrakes stay on.
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        H.reset()
        H.config(engine)
        local a = H.addVehicle({ pos = vec(0, -10, 0.7), heading = math.pi, netId = 1 })
        local b = H.addVehicle({ pos = vec(0, -3, 0.7), heading = math.pi, netId = 2 })
        local rope = H.rope({ origin = { vehicle = a, offset = vec(0, -2.2, 0) }, tail = { vehicle = b, offset = vec(0, 2.2, 0) } })
        -- What is seen: how far each node goes over the last second (the engines' own velocities differ in kind)
        local at5 = nil
        H.run(6.0, 60, function(t)
            if not at5 and t >= 5.0 then
                at5 = {}
                for i = 1, #rope.nodes do at5[i] = rope.nodes[i].position end
            end
        end)
        local farthest = 0.0
        for i = 2, #rope.nodes - 1 do
            local d = #(rope.nodes[i].position - at5[i])
            if d > farthest then farthest = d end
        end
        local ea, eb = H.entity(a), H.entity(b)
        print(('  %-7s pushed %s / %s, handbrakes %s / %s, the most a node moved in the last second %s m, pull %s N'):format(
            engine, fmt(ea.pushed or 0), fmt(eb.pushed or 0), tostring(ea.handbrake), tostring(eb.handbrake),
            ('%.3f'):format(farthest), fmt(math.max(rope.originPullN or 0, rope.tailPullN or 0))))
        check((ea.pushed or 0) == 0 and (eb.pushed or 0) == 0, engine .. ': neither car is pushed')
        check(ea.handbrake == true and eb.handbrake == true, engine .. ': both handbrakes stay on')
        check(farthest < 0.05, engine .. ': the rope lies still (a node moved ' .. ('%.3f'):format(farthest) .. ' m)')
    end
end)

--- A weak car (1.3 t, 3 m/s² of its own) pulling a 7 t truck nobody drives, snagged (frozen) or free: what each engine
--- does with it. { carMoved, truckMoved, longest (m between the tie points), meanPull (N) }.
local function truck(engine, snagged, seconds)
    H.reset()
    H.config(engine)
    local a = H.addVehicle({ pos = vec(0, -10, 0.7), heading = math.pi, driver = true, targetSpeed = 8.0, engine = 3.0,
        mass = 1300.0, netId = 1 })
    local b = H.addVehicle({ pos = vec(0, -3, 0.7), heading = math.pi, mass = 7000.0, netId = 2, frozen = snagged })
    local rope = H.rope({ origin = { vehicle = a, offset = vec(0, -2.2, 0) }, tail = { vehicle = b, offset = vec(0, 2.2, 0) } })
    local a0, b0 = H.entity(a).pos, H.entity(b).pos
    local longest, pull, frames = 0.0, 0.0, 0
    H.run(seconds, 60, function()
        local d = #(GetOffsetFromEntityInWorldCoords(a, 0, -2.2, 0) - GetOffsetFromEntityInWorldCoords(b, 0, 2.2, 0))
        if d > longest then longest = d end
        pull, frames = pull + math.max(rope.originPullN or 0, rope.tailPullN or 0), frames + 1
    end)
    return { carMoved = #(H.entity(a).pos - a0), truckMoved = #(H.entity(b).pos - b0), longest = longest,
             meanPull = pull / math.max(1, frames), rope = rope }
end

test('truck_snag_and_tow', function()
    -- A weak car against a snagged truck, and towing it free: XPBD's car is held back, not stopped dead, and the
    -- truck towed no lighter than classic's (the baseline).
    local r = {}
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        r[engine] = { snag = truck(engine, true, 6.0), tow = truck(engine, false, 8.0) }
        local sn, tw = r[engine].snag, r[engine].tow
        print(('  %-7s snagged: car went %s m, rope at most %s m, pull %s N | free: car %s m, truck %s m, rope at most %s m'):format(
            engine, fmt(sn.carMoved), fmt(sn.longest), fmt(sn.meanPull), fmt(tw.carMoved), fmt(tw.truckMoved), fmt(tw.longest)))
        check(H.finite(sn.rope) and H.finite(tw.rope), engine .. ': finite')
    end
    local c, x = r.verlet, r.xpbd
    check(x.snag.longest >= c.snag.longest * 0.8, ('xpbd: against the snag the rope stretches as classic\'s (%s m, classic %s m)'):format(
        fmt(x.snag.longest), fmt(c.snag.longest)))
    check(x.snag.carMoved >= c.snag.carMoved * 0.6, ('xpbd: the car is held back, not stopped dead (%s m, classic %s m)'):format(
        fmt(x.snag.carMoved), fmt(c.snag.carMoved)))
    check(x.tow.truckMoved <= c.tow.truckMoved * 1.5 + 0.5, ('xpbd: the free truck no lighter than classic\'s (%s m, classic %s m)'):format(
        fmt(x.tow.truckMoved), fmt(c.tow.truckMoved)))
    check(x.tow.truckMoved >= c.tow.truckMoved * 0.5, ('xpbd: and towed (%s m, classic %s m)'):format(
        fmt(x.tow.truckMoved), fmt(c.tow.truckMoved)))
    local L = H.natural(x.tow.rope)
    check(x.tow.longest - L >= (c.tow.longest - L) * 0.5, ('xpbd: towing, the rope stretches as classic\'s, not a chain (%s m, classic %s m)'):format(
        fmt(x.tow.longest), fmt(c.tow.longest)))
end)

test('taut_straight', function()
    -- A car towing a car: how far the middle of the taut rope sits below the line between its ends, and how fast it
    -- moves up and down. XPBD's is no wavier than classic's.
    local wave = {}
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        H.reset()
        H.config(engine)
        local a = H.addVehicle({ pos = vec(0, -10, 0.7), heading = math.pi, driver = true, targetSpeed = 10.0, engine = 4.0, netId = 1 })
        local b = H.addVehicle({ pos = vec(0, -3, 0.7), heading = math.pi, netId = 2 })
        local rope = H.rope({ origin = { vehicle = a, offset = vec(0, -2.2, 0) }, tail = { vehicle = b, offset = vec(0, 2.2, 0) } })
        local sagMax, moveSum, frames, lastSag = 0.0, 0.0, 0, nil
        H.run(10.0, 60, function(t)
            if t < 4.0 then return end
            local nodes = rope.nodes
            local n = #nodes
            local p1, pn = nodes[1].position, nodes[n].position
            if #(pn - p1) < H.natural(rope) * 0.98 then lastSag = nil return end
            local sag = (p1.z + pn.z) * 0.5 - nodes[math.floor(n / 2)].position.z
            if math.abs(sag) > sagMax then sagMax = math.abs(sag) end
            if lastSag then moveSum, frames = moveSum + math.abs(sag - lastSag) * 60, frames + 1 end
            lastSag = sag
        end)
        wave[engine] = frames > 0 and moveSum / frames or 0.0
        print(('  %-7s the middle at most %s m below the line, moving up and down %s m/s'):format(engine, fmt(sagMax), fmt(wave[engine])))
        check(frames > 100, engine .. ': the rope was taut for the run')
    end
    check(wave.xpbd <= wave.verlet, ('xpbd\'s taut rope no wavier than classic\'s (%s m/s, classic %s)'):format(fmt(wave.xpbd), fmt(wave.verlet)))
end)

test('taut_settles', function()
    -- A rope pulled taut between two posts, at the game's frame rates: it lies still once settled, and the bounce of
    -- being pulled taut dies as fast as classic's.
    local function bounce(engine, stretch, fps)
        H.reset()
        H.config(engine)
        local rope = H.rope({ origin = { fixed = vec(0, 0, 1) }, tail = { fixed = vec(0, 0, 1) } })
        local L = H.natural(rope)
        local lo, hi, sum, n, last = 9, -9, 0.0, 0, nil
        H.run(6.0, fps, function(t)
            rope.tailPosition = vec(math.min(1.0, t) * L * (1 + stretch), 0, 1)
            if t > 3.0 and t <= 5.0 then
                local z = rope.nodes[math.floor(#rope.nodes / 2)].position.z
                if z < lo then lo = z end
                if z > hi then hi = z end
            end
            if t > 5.0 then
                if last then
                    for i = 2, #rope.nodes - 1 do sum, n = sum + #(rope.nodes[i].position - last[i]) * fps, n + 1 end
                end
                last = last or {}
                for i = 1, #rope.nodes do last[i] = rope.nodes[i].position end
            end
        end)
        return hi - lo, n > 0 and sum / n or 0.0
    end
    for _, stretch in ipairs({ 0.15, 1.05 }) do
        local cSwing = bounce('verlet', stretch, 60)
        for _, fps in ipairs({ 60, 290, 384 }) do
            local swing, still = bounce('xpbd', stretch, fps)
            print(('  %3.0f%% at %3d fps: the middle swings %s m (3-5 s; classic %s), nodes %s m/s after 5 s'):format(
                stretch * 100, fps, ('%.3f'):format(swing), ('%.3f'):format(cSwing), ('%.3f'):format(still)))
            check(still < 0.1, ('xpbd at %d%%, %d fps: the rope lies still once settled (%s m/s)'):format(stretch * 100, fps,
                ('%.3f'):format(still)))
            check(swing <= cSwing + 0.01, ('xpbd at %d%%, %d fps: its bounce dies as fast as classic\'s (%s m, classic %s)'):format(
                stretch * 100, fps, ('%.3f'):format(swing), ('%.3f'):format(cSwing)))
        end
    end
end)

test('people_push', function()
    -- People walking through a rope push it; someone standing on it does not, nor someone sitting in a car. Each is
    -- compared with the same run with nobody there, with what it costs a step in game calls.
    local COUNTED = { 'GetEntityVelocity', 'IsPedRagdoll', 'DoesEntityExist', 'IsEntityDead', 'GetEntityCoords',
        'GetPlayerFromServerId', 'GetPlayerPed' }
    local function run(engine, kind)
        H.reset()
        H.config(engine)
        local rope = H.rope({ origin = { fixed = vec(0, 0, 0.3) }, tail = { fixed = vec(5, 0, 0.3) } })
        H.run(3.0, 60)
        local ped = nil
        if kind then
            local car = kind == 'seated' and H.addVehicle({ pos = vec(2.5, -3, 0.7), netId = 7 }) or nil
            ped = H.addEntity({ kind = 'ped', pos = vec(2.5, -3, 0.3), mass = 80, frozen = true, seatedIn = car })
        end
        local calls, saved = 0, {}
        for _, name in ipairs(COUNTED) do
            local f = _G[name]
            saved[name] = f
            _G[name] = function(...) calls = calls + 1 return f(...) end
        end
        local steps = 0
        H.run(4.0, 60, function()
            steps = steps + 1
            if ped then
                local e = H.entity(ped)
                if kind == 'standing' then
                    e.vel, e.pos = vec(0, 0, 0), vec(2.5, 0.0, 0.3)
                else
                    e.vel = vec(0, 1.5, 0)
                    e.pos = e.pos + vec(0, 1.5 / 60, 0)
                end
            end
        end)
        for name, f in pairs(saved) do _G[name] = f end
        local at = {}
        for i = 1, #rope.nodes do at[i] = rope.nodes[i].position end
        return at, calls / steps
    end
    local function apart(a, b)
        local most = 0.0
        for i = 1, #a do most = math.max(most, #(a[i] - b[i])) end
        return most
    end
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        local none, c0 = run(engine, nil)
        local walk, cw = run(engine, 'walking')
        local stand, cs = run(engine, 'standing')
        local seated, cc = run(engine, 'seated')
        print(('  %-7s the rope moved by them: walking %s m, standing on it %s m, sitting in a car %s m; game calls a step over nobody there: %s / %s / %s'):format(
            engine, fmt(apart(walk, none)), fmt(apart(stand, none)), fmt(apart(seated, none)), fmt(cw - c0), fmt(cs - c0), fmt(cc - c0)))
        check(apart(walk, none) > 0.1, engine .. ': someone walking through the rope pushes it')
        check(apart(stand, none) < 0.01, engine .. ': someone standing on it does not')
        check(apart(seated, none) < 0.01, engine .. ': nor someone sitting in a car')
        check(cs - c0 <= 2.01, engine .. ': someone standing by costs at most two game calls a step (' .. fmt(cs - c0) .. ')')
        -- (but the look at who is about, every 300 ms, spread over the steps)
        check(cc - c0 <= 0.1, engine .. ': someone sitting in a car costs nothing a step (' .. fmt(cc - c0) .. ')')
    end
end)

test('braked_truck', function()
    -- A strong car on a rope to a 7 t truck held on its brakes: the truck stays, the pull stays within its ceiling, the
    -- rope stretches no further than classic's, and the car is held back, never flung.
    local classicLongest = nil
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        H.reset()
        H.config(engine)
        local a = H.addVehicle({ pos = vec(0, -10, 0.7), heading = math.pi, driver = true, targetSpeed = 12.0, engine = 6.0,
            mass = 1400.0, netId = 1 })
        local b = H.addVehicle({ pos = vec(0, -3, 0.7), heading = math.pi, mass = 7000.0, netId = 2, brakes = 8.0 })
        local rope = H.rope({ origin = { vehicle = a, offset = vec(0, -2.2, 0) }, tail = { vehicle = b, offset = vec(0, 2.2, 0) } })
        local b0 = H.entity(b).pos
        local longest, most, yank, lastV = 0.0, 0.0, 0.0, nil
        H.run(7.0, 60, function()
            local d = #(GetOffsetFromEntityInWorldCoords(a, 0, -2.2, 0) - GetOffsetFromEntityInWorldCoords(b, 0, 2.2, 0))
            if d > longest then longest = d end
            most = math.max(most, rope.originPullN or 0, rope.tailPullN or 0, rope.originTension or 0, rope.tailTension or 0)
            local v = H.entity(a).vel
            if lastV then
                local back = -((v - lastV) * 60).y   -- the car drives toward -y: a pull back is +y
                if -back > yank then yank = -back end
            end
            lastV = v
        end)
        local L = H.natural(rope)
        local truckMoved = #(H.entity(b).pos - b0)
        print(('  %-7s truck moved %s m, rope at most %s m (%s%%), hardest pull %s N, car pulled back at most %s m/s²'):format(
            engine, fmt(truckMoved), fmt(longest), fmt((longest / L - 1) * 100), fmt(most), fmt(yank)))
        check(H.finite(rope), engine .. ': finite')
        if engine == 'verlet' then classicLongest = longest end
        if engine == 'xpbd' then
            check(truckMoved < 0.5, 'xpbd: the braked truck stays (' .. fmt(truckMoved) .. ' m)')
            check(most < 70000, 'xpbd: the pull stays within its ceiling (' .. fmt(most) .. ' N)')
            check(longest <= classicLongest + 0.05, ('xpbd: the rope stretches no further than classic\'s (%s m, classic %s m)'):format(
                fmt(longest), fmt(classicLongest)))
            check(yank < 35, 'xpbd: the car is held back, never flung (' .. fmt(yank) .. ' m/s²; the first version 74)')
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
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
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
    local rope, _, b = towCar('verlet', 60, nil, 6.0, function(t, r)
        if t > 2.0 and t < 4.0 then Config.Physics.Solver = 'xpbd' elseif t >= 4.0 then Config.Physics.Solver = 'verlet' end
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

test('pump_torn_off', function()
    -- whip_fuel's hose (3 m, hard length 30%, told at 35% for 250 ms) on a pump that cannot move, and a car driving off
    -- with it: free to its ceiling so the pump is told to tear, held there while the server answers (700 ms), then the
    -- hose moved onto a frozen copy of the pump, let go 300 ms later and dragged
    H.reset()
    H.config('xpbd', { ['Drag.Enabled'] = false })
    local OUTLET = vec(0, 0, 1.2)
    local pump = H.addProp({ pos = vec(0, 0, 0), mass = 1400, frozen = true, netId = 0 })
    local car = H.addVehicle({ pos = vec(1.8, 0, 0.7), heading = 0.0, driver = true, targetSpeed = 8.0, engine = 5.0,
        netId = 21 })
    local rope = H.rope({ count = 25, link = 0.125, start = vec(0, 0, 1.2),
        opts = { maxStretch = 0.3, watch = { stretch = 0.35, holdMs = 250 } },
        origin = { object = pump, offset = OUTLET }, tail = { vehicle = car, offset = vec(-0.9, -1.2, 0.3) } })
    local function span()
        local n = rope.nodes
        return #(n[#n].position - n[1].position) / Rope.LengthOf(rope) - 1.0
    end
    local t, over, toldAt, tornAt, copy, longest = 0.0, 0.0, nil, nil, nil, 0.0
    H.run(10.0, 60, function()
        t = t + 1 / 60
        local s = span()
        longest = math.max(longest, s)
        if not toldAt then
            over = s > 0.35 and over + 1 / 60 or 0.0
            if over >= 0.25 then toldAt = t end
        elseif not tornAt and t >= toldAt + 0.7 then
            copy = H.addProp({ pos = vec(0, 0, 0), mass = 1400, frozen = true, netId = 30 })
            H.setEnd(rope, 'origin', { object = copy, offset = OUTLET })
            rope.originLastCoupleType = nil
            tornAt = t
        elseif tornAt and t >= tornAt + 0.3 then
            H.entity(copy).frozen = false
        end
    end)
    local vc, vp = #H.entity(car).vel, copy and #H.entity(copy).vel or 0.0
    print(('  told at %s s; the hose at most %s%%; at 10 s the car %s m/s, the pump %s m/s'):format(fmt(toldAt or -1),
        fmt(longest * 100), fmt(vc), fmt(vp)))
    check(toldAt ~= nil, 'pulled past 35% long enough: the pump is told to tear')
    check(longest < 1.5, 'held at its ceiling while the server answers (' .. fmt(longest * 100) .. '%)')
    check(vc > 5.0 and math.abs(vc - vp) < 1.0, 'the car drags the torn pump along')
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
    -- A rope between posts stepped at 60 and 300 fps: XPBD's substeps follow the step's length, so at 300 fps it costs
    -- less than classic.
    local perSecond = {}
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        perSecond[engine] = {}
        for _, fps in ipairs({ 60, 300 }) do
            H.reset()
            H.config(engine)
            local rope = H.rope({ origin = { fixed = vec(0, 0, 5) }, tail = { fixed = vec(5, 0, 5) } })
            local steps = fps * 10
            local t0 = os.clock()
            for _ = 1, steps do Rope.UpdateRopePhysics(rope, 1 / fps) end
            local spent = os.clock() - t0
            perSecond[engine][fps] = spent / 10 * 1000
            print(('  %-7s %3d fps: %s us a step (%s passes), %s ms of every second'):format(engine, fps,
                fmt(spent / steps * 1e6), Rope.SolvePasses(1 / fps), fmt(perSecond[engine][fps])))
            check(H.finite(rope), engine .. ' at ' .. fps .. ' fps: finite')
        end
    end
    check(perSecond.xpbd[300] < perSecond.verlet[300], ('xpbd at 300 fps costs less than classic (%s ms a second, classic %s)'):format(
        fmt(perSecond.xpbd[300]), fmt(perSecond.verlet[300])))
    H.config('xpbd')
    check(Rope.SolvePasses(1 / 300) == 2 and Rope.SolvePasses(1 / 60) == 8,
        ('xpbd cuts a step by its length: %d substeps at 300 fps, %d at 60'):format(Rope.SolvePasses(1 / 300), Rope.SolvePasses(1 / 60)))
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
    check(values.classic and values.verlet and values.xpbd, 'the engine can be set to classic, verlet or xpbd')
    -- Choices only: an engine's tuning and a look's own settings stay in config.lua
    local tuning = {}
    for _, r in ipairs(rows) do
        if r.key:match('^Xpbd%.') or r.key:match('^Coupling%.') or r.key:match('^Keep%.')
            or (r.key:match('^Physics%.') and r.key ~= 'Physics.Solver')
            or (r.key:match('^Visuals%.') and r.key ~= 'Visuals.Style') then
            tuning[#tuning + 1] = r.key
        end
    end
    check(#tuning == 0, 'no engine or look tuning on the page (' .. table.concat(tuning, ', ') .. ')')
    local looks = {}
    for _, o in ipairs(byKey['Visuals.Style'] and byKey['Visuals.Style'].options or {}) do looks[o.value] = true end
    check(looks.segments and not looks.balls, 'the looks offered are for players (no test balls)')
    print(('  %d rows'):format(#rows))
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

--- A rope (b) between two cars held up in the air, falling across another (a) stretched between two fixed points
--- 100 m up: does `a` catch `b`, and the cars hang either side of it? (Ropes taking each other's weight.)
--- { caught (b on a, both cars above 80 m, CATCH_HOLD_S after they were let go), heldFor (s from the let-go until b
--- first left a, or the cars fell below 80 m), z1, z2, apart (m between the cars' heights then), lowestA }
local CATCH_HOLD_S = 4.0
local function catch(engine)
    H.reset()
    H.config(engine, { ['RopeContact.Enabled'] = true, ['RopeContact.Carry'] = true })
    local mid = vec(0, 0, 100)
    local a = H.rope({ origin = { fixed = mid + vec(-5.1, 0, 0) }, tail = { fixed = mid + vec(5.1, 0, 0) }, count = 41,
        link = 0.25, start = mid + vec(-5.1, 0, 0) })
    local c1 = H.addVehicle({ pos = mid + vec(0, -5, 2.5), heading = 0.0, mass = 1400.0, netId = 11, frozen = true })
    local c2 = H.addVehicle({ pos = mid + vec(0, 5, 2.5), heading = 0.0, mass = 1400.0, netId = 12, frozen = true })
    local b = H.rope({ origin = { vehicle = c1, offset = vec(0, 0, 0.7) }, tail = { vehicle = c2, offset = vec(0, 0, 0.7) },
        count = 41, link = 0.25, start = mid + vec(0, -5, 3.2) })
    -- Held up while both ropes settle, then let go
    H.run(2.0, 60)
    local e1, e2 = H.entity(c1), H.entity(c2)
    e1.frozen, e2.frozen = false, false
    local t, wasOn, heldFor, at = 0.0, false, nil, nil
    H.run(CATCH_HOLD_S + 2.0, 60, function()
        t = t + 1 / 60
        local on = b.wrap ~= nil
        if on then wasOn = true end
        local up = e1.pos.z > 80 and e2.pos.z > 80
        if not heldFor and ((wasOn and not on) or not up) then heldFor = t end
        if not at and t >= CATCH_HOLD_S then
            at = { z1 = e1.pos.z, z2 = e2.pos.z, on = on, up = up }
        end
    end)
    at = at or { z1 = e1.pos.z, z2 = e2.pos.z, on = b.wrap ~= nil, up = false }
    return {
        z1 = at.z1, z2 = at.z2, apart = math.abs(at.z1 - at.z2), lowestA = H.lowest(a), a = a, b = b,
        heldFor = heldFor or t, caught = wasOn and at.on and at.up and (heldFor == nil or heldFor >= CATCH_HOLD_S),
    }
end

test('catch_falling_cars', function()
    -- A rope hung between two cars falls across a rope stretched in the air: it is caught, and the cars hang level either
    -- side. XPBD is checked; classic's cars tear through, as in game, and are only printed.
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        local r = catch(engine)
        print(('  %-7s %s s after the let-go: cars at %s / %s m (rope a 100 m up, its lowest %s), %s m apart; held %s s: %s'):format(
            engine, fmt(CATCH_HOLD_S), fmt(r.z1), fmt(r.z2), fmt(r.lowestA), fmt(r.apart), fmt(r.heldFor),
            r.caught and 'caught' or 'FELL'))
        check(H.finite(r.a) and H.finite(r.b), engine .. ': finite')
        if engine == 'verlet' then goto continue end
        check(r.caught, engine .. ': the lower rope catches the falling one, and both cars hang off it for ' .. fmt(CATCH_HOLD_S) .. ' s')
        if r.caught then
            check(r.apart < 1.5, engine .. ': the two cars, as heavy as each other, hang level (' .. fmt(r.apart) .. ' m apart)')
        end
        ::continue::
    end
end)

test('tank_chain', function()
    -- A tank towing 8 parked cars in a line, each tied to the one ahead: the pull passes down the line, and the tank's
    -- rope never stretches without end.
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        H.reset()
        H.config(engine, { ['Drag.Enabled'] = false })
        local tank = H.addVehicle({ pos = vec(0, 8, 0.7), heading = 0.0, driver = true, targetSpeed = 6.0, engine = 4.0,
            mass = 60000.0, netId = 100 })
        local cars, ropes = {}, {}
        for i = 1, 8 do
            cars[i] = H.addVehicle({ pos = vec(0, -6.5 * (i - 1), 0.7), heading = 0.0, mass = 1500.0, netId = i, brakes = 6.0 })
        end
        local function tie(ahead, behind, back)
            return H.rope({ origin = { vehicle = ahead, offset = vec(0, -back, 0) }, tail = { vehicle = behind, offset = vec(0, 2.2, 0) },
                count = 17, link = 0.25 })
        end
        ropes[1] = tie(tank, cars[1], 5.0)
        for i = 2, 8 do ropes[i] = tie(cars[i - 1], cars[i], 2.2) end
        local last0 = H.entity(cars[8]).pos
        local longest = 0.0
        H.run(10.0, 60, function()
            local r = ropes[1]
            local d = 0.0
            for k = 2, #r.nodes do d = d + #(r.nodes[k].position - r.nodes[k - 1].position) end
            longest = math.max(longest, d / H.natural(r) - 1)
        end)
        local moved = H.entity(cars[8]).pos.y - last0.y
        local fine = true
        for _, r in ipairs(ropes) do fine = fine and H.finite(r) end
        print(('  %-7s the last of 8 cars moved %s m in 10 s; the tank\'s rope stretched %s%% at most'):format(engine,
            fmt(moved), fmt(longest * 100)))
        check(fine, engine .. ': finite')
        if engine == 'xpbd' then
            check(moved > 5.0, 'xpbd: the pull passes down the line: the last car moves (' .. fmt(moved) .. ' m)')
            check(longest < 1.5, 'xpbd: the tank\'s rope never stretches without end (' .. fmt(longest * 100) .. '%)')
        end
    end
end)

test('tank_held_by_ground', function()
    -- A tank pulling a car (or a line of three) whose last is tied to the ground: the tank is held, and every rope
    -- stays at its hard stop.
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        for _, line in ipairs({ 1, 3 }) do
            H.reset()
            H.config(engine, { ['Drag.Enabled'] = false })
            local tank = H.addVehicle({ pos = vec(0, 8, 0.7), heading = 0.0, driver = true, targetSpeed = 6.0, engine = 4.0,
                mass = 60000.0, netId = 100 })
            local cars, ropes = {}, {}
            for i = 1, line do
                cars[i] = H.addVehicle({ pos = vec(0, -6.5 * (i - 1), 0.7), heading = 0.0, mass = 1500.0, netId = i, brakes = 6.0 })
            end
            local function tie(origin, tail)
                ropes[#ropes + 1] = H.rope({ origin = origin, tail = tail, count = 17, link = 0.25 })
            end
            tie({ vehicle = tank, offset = vec(0, -5.0, 0) }, { vehicle = cars[1], offset = vec(0, 2.2, 0) })
            for i = 2, line do tie({ vehicle = cars[i - 1], offset = vec(0, -2.2, 0) }, { vehicle = cars[i], offset = vec(0, 2.2, 0) }) end
            tie({ vehicle = cars[line], offset = vec(0, -2.2, 0) }, { fixed = vec(0, -6.5 * (line - 1) - 6.2, 0.3) })
            local t, at12, longest = 0.0, nil, 0.0
            H.run(20.0, 60, function()
                t = t + 1 / 60
                if t >= 12.0 then
                    at12 = at12 or H.entity(tank).pos
                    for _, r in ipairs(ropes) do
                        local d = 0.0
                        for k = 2, #r.nodes do d = d + #(r.nodes[k].position - r.nodes[k - 1].position) end
                        longest = math.max(longest, d / H.natural(r) - 1)
                    end
                end
            end)
            local crept = #(H.entity(tank).pos - at12)
            local fine = true
            for _, r in ipairs(ropes) do fine = fine and H.finite(r) end
            print(('  %-7s %d car(s), the last tied to the ground: the tank moved %s m in the last 8 s; ropes at most %s%%'
                .. ' stretched then'):format(engine, line, fmt(crept), fmt(longest * 100)))
            check(fine, engine .. ': finite')
            if engine == 'xpbd' then
                check(crept < 0.3, ('xpbd, %d car(s): the tank is held (%s m in 8 s)'):format(line, fmt(crept)))
                check(longest < 0.6, ('xpbd, %d car(s): no rope stretches on (%s%%)'):format(line, fmt(longest * 100)))
            end
        end
    end
end)

-- ============================================================================
-- HARD CASES (XPBD checked, classic printed)
-- ============================================================================

-- A rope's way along its nodes, as a share past its length
local function stretchOf(r) return H.length(r) / H.natural(r) - 1 end

test('ropes_share_a_car', function()
    -- Several ropes from a tank to a car tied to the ground: the rope to the ground holds, and their hard stops never
    -- add up to a kick on the car.
    for _, n in ipairs({ 3, 5 }) do
        for _, engine in ipairs({ 'verlet', 'xpbd' }) do
            H.reset()
            H.config(engine, { ['Drag.Enabled'] = false, ['RopeContact.Enabled'] = false })
            local tank = H.addVehicle({ pos = vec(0, 8, 0.7), driver = true, targetSpeed = 6.0, engine = 4.0, mass = 60000.0, netId = 1 })
            local car = H.addVehicle({ pos = vec(0, 0, 0.7), mass = 1500.0, netId = 2 })
            for i = 1, n do
                local x = (i - (n + 1) / 2) * 0.1
                H.rope({ origin = { vehicle = tank, offset = vec(x, -5.0, 0) }, tail = { vehicle = car, offset = vec(x, 2.2, 0) },
                    count = 16, link = 0.4 })
            end
            local ground = H.rope({ origin = { vehicle = car, offset = vec(0, -2.2, 0) }, tail = { fixed = vec(0, -6.2, 0.3) },
                count = 16, link = 0.4 })
            local pv, kick, longest, t = H.entity(car).vel, 0.0, 0.0, 0.0
            H.run(15.0, 60, function()
                t = t + 1 / 60
                local v = H.entity(car).vel
                kick = math.max(kick, #(v - pv) * 60)
                pv = v
                if t > 10 then longest = math.max(longest, stretchOf(ground)) end
            end)
            print(('  %-7s %d ropes from the tank: the rope to the ground %s%% at most (10-15 s), the car kicked %s m/s² at most'):format(
                engine, n, fmt(longest * 100), fmt(kick)))
            if engine == 'xpbd' then
                check(longest < 0.5, ('xpbd, %d ropes: the rope to the ground holds (%s%%)'):format(n, fmt(longest * 100)))
                check(kick < 70.0, ('xpbd, %d ropes: no kick on the car (%s m/s²)'):format(n, fmt(kick)))
            end
        end
    end
end)

test('car_between_posts', function()
    -- A car tied to two posts on either side, both ropes stretched past their hard stop: it sits still.
    for _, sides in ipairs({ { 11.8, 11.8 }, { 12.5, 10.5 } }) do
        for _, engine in ipairs({ 'verlet', 'xpbd' }) do
            H.reset()
            H.config(engine, { ['Drag.Enabled'] = false })
            local car = H.addVehicle({ pos = vec(0, 0, 0.7), mass = 1500.0, netId = 1 })
            H.rope({ origin = { fixed = vec(0, sides[1], 0.7) }, tail = { vehicle = car, offset = vec(0, 2.2, 0) }, count = 16, link = 0.4 })
            H.rope({ origin = { fixed = vec(0, -sides[2], 0.7) }, tail = { vehicle = car, offset = vec(0, -2.2, 0) }, count = 16, link = 0.4 })
            local fastest, t = 0.0, 0.0
            H.run(8.0, 60, function()
                t = t + 1 / 60
                if t > 3 then fastest = math.max(fastest, #H.entity(car).vel) end
            end)
            print(('  %-7s posts %s / %s m: the car at most %s m/s after 3 s'):format(engine, fmt(sides[1]), fmt(sides[2]), fmt(fastest)))
            if engine == 'xpbd' then check(fastest < 0.02, 'xpbd: the car between two posts sits still (' .. fmt(fastest) .. ' m/s)') end
        end
    end
end)

test('breaking_counts_the_hard_stop', function()
    -- A tank driven off a post on a rope that breaks at 120 kN snaps it: what goes through the hard stop counts.
    H.reset()
    H.config('xpbd', { ['Drag.Enabled'] = false, ['Xpbd.Breaking'] = true, ['Xpbd.BreakAt'] = 120000.0 })
    local tank = H.addVehicle({ pos = vec(0, 9, 0.7), driver = true, targetSpeed = 15, engine = 4.0, mass = 60000, netId = 1 })
    local rope = H.rope({ origin = { fixed = vec(0, 0, 0.5) }, tail = { vehicle = tank, offset = vec(0, -5.0, 0) }, count = 16, link = 0.4 })
    H.run(10.0, 60)
    print(('  the tank\'s end now %s'):format(tostring(rope.tailType)))
    check(rope.tailType == 'free', 'a tank driven off a post snaps a rope that breaks')
    -- and a car (its pull and hard stop well under it) does not
    H.reset()
    H.config('xpbd', { ['Drag.Enabled'] = false, ['Xpbd.Breaking'] = true, ['Xpbd.BreakAt'] = 120000.0 })
    local car = H.addVehicle({ pos = vec(0, 5, 0.7), driver = true, targetSpeed = 15, engine = 5.0, netId = 2 })
    local rope2 = H.rope({ origin = { fixed = vec(0, 0, 0.5) }, tail = { vehicle = car, offset = vec(0, -2.2, 0) }, count = 16, link = 0.4 })
    H.run(10.0, 60)
    check(rope2.tailType == 'vehicle', 'a car driven off a post does not snap it')
end)

test('hand_far_lets_go', function()
    -- A hand holding a rope to a parked car jumps 30 m (a teleport, a fall): past the hard stretch it lets go.
    H.reset()
    H.config('xpbd', { ['Drag.Enabled'] = false })
    H.world.handPos = vec(0, 0, 1.2)
    local car = H.addVehicle({ pos = vec(0, 5, 0.7), netId = 1 })
    local rope = H.rope({ origin = { hand = true }, tail = { vehicle = car, offset = vec(0, -2.2, 0) }, count = 16, link = 0.4 })
    local f, goneAt = 0, nil
    H.run(6.0, 60, function()
        f = f + 1
        if f % 12 == 0 then Rope.CheckHeldEnds() end
        if f == 180 then H.world.handPos = vec(0, -30, 1.2) end
        if not goneAt and rope.originType == 'free' then goneAt = f end
    end)
    print(('  let go %s'):format(goneAt and ('%.2f s after the jump'):format((goneAt - 180) / 60) or 'never'))
    check(goneAt ~= nil and goneAt - 180 < 120, 'xpbd: a hand 30 m away lets go within 2 s')
end)

test('let_go_springs_back', function()
    -- Let go at its grip behind a car driving off, the rope's end springs back at no more than MAX_NODE_SPEED past the
    -- car's speed: no leap.
    H.reset()
    H.config('xpbd', { ['Drag.Enabled'] = false })
    H.world.handPos = vec(0, 0, 1.2)
    local car = H.addVehicle({ pos = vec(0, 5, 0.7), driver = true, targetSpeed = 10, engine = 5.0, netId = 1 })
    local rope = H.rope({ origin = { hand = true }, tail = { vehicle = car, offset = vec(0, -2.2, 0) }, count = 16, link = 0.4 })
    local f, last, most = 0, nil, 0.0
    H.run(4.0, 60, function()
        f = f + 1
        if f % 12 == 0 then Rope.CheckHeldEnds() end
        local p = rope.nodes[1].position
        if rope.originType == 'free' and last then most = math.max(most, #(p - last)) end
        last = p
    end)
    print(('  let go: %s; its end moved %s m in a frame at most'):format(tostring(rope.originType), fmt(most)))
    check(rope.originType == 'free', 'xpbd: the hand let go')
    check(most < 1.0, 'xpbd: its end springs back, no leap (' .. fmt(most) .. ' m in a frame)')
end)

test('fast_helicopter', function()
    -- A car under a helicopter at 55 m/s: no node goes more than 40 m/s faster than the rope's ends, so the rope keeps up.
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        H.reset()
        H.config(engine, { ['Drag.Enabled'] = false })
        local heli = H.addVehicle({ pos = vec(0, 0, 7.6), mass = 5000, frozen = true, netId = 1 })
        local car = H.addVehicle({ pos = vec(0, 0, 0.7), netId = 2 })
        local rope = H.rope({ origin = { vehicle = heli, offset = vec(0, 0, -1.0) }, tail = { vehicle = car, offset = vec(0, 0, 0.7) },
            count = 16, link = 0.4 })
        local vx, t, longest = 0.0, 0.0, 0.0
        H.run(14.0, 60, function()
            t = t + 1 / 60
            local e = H.entity(heli)
            local vz = (t > 2 and t < 6) and 3.0 or 0.0
            if t > 6 then vx = math.min(55.0, vx + 10.0 / 60) end
            e.pos, e.vel = e.pos + vec(vx / 60, 0, vz / 60), vec(vx, 0, vz)
            if t > 12 then longest = math.max(longest, stretchOf(rope)) end
        end)
        print(('  %-7s at 55 m/s the rope %s%% long at most (12-14 s); the car %s m behind'):format(engine, fmt(longest * 100),
            fmt(H.entity(heli).pos.x - H.entity(car).pos.x)))
        if engine == 'xpbd' then check(longest < 0.45, 'xpbd: the rope keeps up at 55 m/s (' .. fmt(longest * 100) .. '%)') end
    end
end)

test('lift_held_at_its_stop', function()
    -- An 8 t helicopter on four ropes to a truck wedged behind a building, flown away at full power (20 m/s²). Held at
    -- the hard stop it is slow, but it is held there, not still: the stop keeps holding it, and the rope is drawn back
    -- rather than creeping on.
    H.reset()
    H.config('xpbd', { ['Drag.Enabled'] = false, ['RopeContact.Enabled'] = false })
    local HOVER = 7.5
    local heli = H.addVehicle({ pos = vec(0, 0, HOVER), mass = 8000, netId = 1, halfHeight = 1.5 })
    local wedgedAt = vec(0, 0, 0.9)
    local truck = H.addVehicle({ pos = wedgedAt, mass = 2700, netId = 2, halfHeight = 0.9 })
    local ropes = {}
    for _, x in ipairs({ -1, 1 }) do
        for _, y in ipairs({ -1, 1 }) do
            ropes[#ropes + 1] = H.rope({ origin = { vehicle = heli, offset = vec(0.3 * x, 0.3 * y, -1.6) },
                tail = { vehicle = truck, offset = vec(0.9 * x, 2.2 * y, 0.5) } })
        end
    end
    local function most()
        local m = -1.0
        for _, r in ipairs(ropes) do m = math.max(m, stretchOf(r)) end
        return m
    end
    local t, at3 = 0.0, nil
    H.run(12.0, 60, function()
        t = t + 1 / 60
        -- the pilot: full power away, holding the hover height
        local e = H.entity(heli)
        local ax = e.vel.x < 20.0 and 20.0 or 0.0
        local az = 9.81 + math.max(-6.0, math.min(6.0, 4.0 * (HOVER - e.pos.z) - 3.0 * e.vel.z))
        e.vel = e.vel + vec(ax, -e.vel.y * 2.0, az) * (1 / 60)
        -- the building puts the truck back
        local tr = H.entity(truck)
        tr.pos, tr.vel = wedgedAt, vec(0, 0, 0)
        if not at3 and t >= 3.0 then at3 = most() end
    end)
    local final = most()
    print(('  stretched %s%% at 3 s, %s%% at 12 s; the helicopter %s m out'):format(fmt(at3 * 100), fmt(final * 100),
        fmt(H.entity(heli).pos.x)))
    check(final < at3, 'held at its stop: drawn back, never creeping on')
    check(H.entity(heli).pos.x < 9.0, 'the helicopter is held near the hard stop')
end)

test('tow_at_15_fps', function()
    -- A tow at 15 fps (four steps a frame): the towed car keeps up and is never flung.
    H.reset()
    H.config('xpbd', { ['Drag.Enabled'] = false })
    local a = H.addVehicle({ pos = vec(0, 8, 0.7), driver = true, targetSpeed = 15, engine = 6.0, netId = 1 })
    local b = H.addVehicle({ pos = vec(0, 0, 0.7), netId = 2 })
    H.rope({ origin = { vehicle = a, offset = vec(0, -2.2, 0) }, tail = { vehicle = b, offset = vec(0, 2.2, 0) }, count = 16, link = 0.4 })
    local fastest = 0.0
    H.run(12.0, 15, function() fastest = math.max(fastest, #H.entity(a).vel, #H.entity(b).vel) end)
    print(('  tower %s m/s, towed %s m/s, fastest %s m/s'):format(fmt(#H.entity(a).vel), fmt(#H.entity(b).vel), fmt(fastest)))
    check(fastest < 17.5, 'xpbd: nothing flung at 15 fps (' .. fmt(fastest) .. ' m/s)')
    check(#H.entity(b).vel > 0.9 * #H.entity(a).vel, 'xpbd: the towed car keeps up at 15 fps')
end)

test('rope_dragged_over_lying_ropes', function()
    -- Ropes taking each other's weight: a car drags a rope across eight ropes lying tied on the ground, and it slides
    -- over them (only a rope draped over another holds there).
    H.reset()
    H.config('xpbd', { ['Drag.Enabled'] = false, ['RopeContact.Enabled'] = true, ['RopeContact.Carry'] = true })
    local lying = {}
    for i = 1, 8 do
        local y = -2 - i * 1.2
        lying[i] = H.rope({ origin = { fixed = vec(-3, y, 0.05) }, tail = { fixed = vec(3, y, 0.05) }, count = 16, link = 0.4,
            layout = function(k, count) return vec(-3 + 6 * (k - 1) / (count - 1), y, 0.05) end })
    end
    local car = H.addVehicle({ pos = vec(0, 4, 0.7), heading = math.pi, driver = true, targetSpeed = 5, engine = 4.0, netId = 1 })
    H.rope({ origin = { vehicle = car, offset = vec(0, -2.2, 0) }, count = 16, link = 0.4,
        layout = function(k, count) return vec(0, 6.2 + 6 * (k - 1) / (count - 1), 0.05) end })
    local longest = 0.0
    H.run(12.0, 60, function()
        for _, r in ipairs(lying) do longest = math.max(longest, stretchOf(r)) end
    end)
    print(('  the ropes lying there stretched %s%% at most'):format(fmt(longest * 100)))
    check(longest < 0.1, 'xpbd: a rope dragged over ropes lying on the ground slides over them (' .. fmt(longest * 100) .. '%)')
end)

test('bundled_ropes', function()
    -- Twenty ropes from a tank to a car, side by side: ropes tied to the same two things are not held against each other.
    H.reset()
    H.config('xpbd', { ['Drag.Enabled'] = false, ['RopeContact.Enabled'] = true })
    local tank = H.addVehicle({ pos = vec(0, 8, 0.7), driver = true, targetSpeed = 6, engine = 4.0, mass = 60000, netId = 1 })
    local car = H.addVehicle({ pos = vec(0, 0, 0.7), netId = 2 })
    for i = 1, 20 do
        local x = (i - 10.5) * 0.08
        H.rope({ origin = { vehicle = tank, offset = vec(x, -5.0, 0) }, tail = { vehicle = car, offset = vec(x, 2.2, 0) }, count = 16, link = 0.4 })
    end
    local find, near = Rope.TouchFind, 0
    Rope.TouchFind = function(...)
        local list = find(...)
        near = math.max(near, #list)
        return list
    end
    local ok, err = pcall(H.run, 3.0, 60)
    Rope.TouchFind = find
    check(ok, 'twenty ropes step (' .. tostring(err) .. ')')
    print(('  ropes looked at against each other: %d'):format(near))
    check(near == 0, 'ropes tied to the same two things are not looked at against each other')
end)

test('folded_rope_on_the_ground', function()
    -- A slack rope folded up on the ground behind a car pulling away at 240 fps: no node sinks into the ground.
    for _, engine in ipairs({ 'verlet', 'xpbd' }) do
        H.reset()
        H.config(engine, { ['Drag.Enabled'] = false })
        local a = H.addVehicle({ pos = vec(0, 8, 0.7), driver = true, targetSpeed = 15, engine = 6.0, netId = 1 })
        local b = H.addVehicle({ pos = vec(0, 0, 0.7), netId = 2 })
        local rope = H.rope({ origin = { vehicle = a, offset = vec(0, -2.2, 0) }, tail = { vehicle = b, offset = vec(0, 2.2, 0) },
            count = 16, link = 0.4 })
        local lowest = math.huge
        H.run(4.0, 240, function() lowest = math.min(lowest, H.lowest(rope)) end)
        print(('  %-7s its lowest node %s m (the ground at 0)'):format(engine, fmt(lowest)))
        if engine == 'xpbd' then check(lowest > -0.05, 'xpbd: no node sinks into the ground (' .. fmt(lowest) .. ' m)') end
    end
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

-- ============================================================================
-- ROPE LOOKS (client/visuals.lua, client/mesh.lua)
-- ============================================================================

--- A rope between two posts, drawn in `style` (loaded as a game loads it, falling back as it does).
local function lookRope(style, overrides)
    H.reset()
    H.config('xpbd', overrides)
    Config.Visuals.Style = style
    local rope = H.rope({ origin = { fixed = vec(0, 0, 5) }, tail = { fixed = vec(5, 0, 5) } })
    local loaded = Rope.LoadLook()
    local made = loaded and Rope.CreateRopeVisuals(rope, loaded)
    return rope, loaded, made
end

--- Distance from p to the rope's drawn line (its points).
local function offLine(p, points)
    local best = math.huge
    for k = 1, #points - 1 do
        local a, b = points[k], points[k + 1]
        local ab = b - a
        local t = ((p - a).x * ab.x + (p - a).y * ab.y + (p - a).z * ab.z) / math.max(1e-12, ab.x * ab.x + ab.y * ab.y + ab.z * ab.z)
        t = math.max(0, math.min(1, t))
        best = math.min(best, #(p - (a + ab * t)))
    end
    return best
end

local function facesCamera(t)
    local a, b, c = t[1], t[2], t[3]
    local u, v = b - a, c - a
    local n = vec(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
    local cam = H.world.cam
    return n.x * (cam.x - a.x) + n.y * (cam.y - a.y) + n.z * (cam.z - a.z) > 0
end

test('look_segments', function()
    local rope, loaded, made = lookRope('segments')
    H.run(0.5, 60)
    print(('  pieces made %d, placed %d times'):format(H.calls.CreateObject or 0, H.calls.SetEntityMatrix or 0))
    check(loaded == 'segments' and made, 'the rope pieces load and are made')
    check((H.calls.CreateObject or 0) == #rope.nodes - 1, 'a piece for every gap')
    check((H.calls.SetEntityMatrix or 0) >= #rope.nodes - 1, 'and each placed by its matrix')
    Rope.DestroyRopeVisuals(rope)
    check(next(H.objects) == nil, 'and taken away again')
end)

--- Props riding on a rope (client/attach.lua): on the rope at their distance along it, turned with it, in every look.
test('look_attach', function()
    -- every matrix a prop is given, kept: the harness only counts them
    local placed = {}
    local was = SetEntityMatrix
    SetEntityMatrix = function(e, fx, fy, fz, rx, ry, rz, ux, uy, uz, x, y, z)
        placed[e] = { f = vec(fx, fy, fz), r = vec(rx, ry, rz), u = vec(ux, uy, uz), at = vec(x, y, z) }
        return was(e, fx, fy, fz, rx, ry, rz, ux, uy, uz, x, y, z)
    end
    local ok, err = pcall(function()
        for _, style in ipairs({ 'segments', 'gta', 'poly', 'balls' }) do
            H.reset()
            H.config('xpbd')
            Config.Visuals.Style = style
            local rope = H.rope({ origin = { fixed = vec(0, 0, 5) }, tail = { fixed = vec(5, 0, 5) },
                opts = { attach = { { model = 7001, at = 1.0, from = 'origin' },
                                    { model = 7002, at = 0.5, from = 'tail', offset = { x = 0.0, y = 0.0, z = 0.1 } } } } })
            local loaded = Rope.LoadLook()
            local made = loaded and Rope.CreateRopeVisuals(rope, loaded)
            H.run(1.0, 60)
            Rope.UpdateRopeVisuals(rope)
            local points = Rope.RopePoints(rope)
            local total = 0.0
            for k = 2, #points do total = total + #(points[k] - points[k - 1]) end
            --- how far along the rope from its origin the point nearest `p` is
            local function alongTo(p)
                local best, bestS, s = math.huge, 0.0, 0.0
                for k = 1, #points - 1 do
                    local a, b = points[k], points[k + 1]
                    local ab = b - a
                    local len = #ab
                    local t = math.max(0, math.min(1, ((p - a).x * ab.x + (p - a).y * ab.y + (p - a).z * ab.z) / math.max(1e-12, len * len)))
                    local d = #(p - (a + ab * t))
                    if d < best then best, bestS = d, s + len * t end
                    s = s + len
                end
                return bestS, best
            end
            local attached = rope.attached or {}
            check(made and #attached == 2, style .. ': both props made with the look')
            for i, m in ipairs(attached) do
                local mat = placed[m.prop]
                check(mat ~= nil, style .. ': prop ' .. i .. ' placed')
                if mat then
                    local p = i == 2 and (mat.at - mat.u * 0.1) or mat.at
                    local s, off = alongTo(p)
                    local want = i == 1 and 1.0 or total - 0.5
                    print(('  %s prop %d: %.3f m along (wanted %.3f), %.4f m off the line, its X %.3f off level'):format(
                        style, i, s, want, off, math.abs(mat.r.z)))
                    check(off < 0.005, style .. ': prop ' .. i .. ' sits on the rope')
                    check(math.abs(s - want) < 0.02, style .. ': prop ' .. i .. ' at its distance along it')
                    check(math.abs(#mat.f - 1) < 1e-6 and math.abs(#mat.r - 1) < 1e-6 and math.abs(#mat.u - 1) < 1e-6,
                        style .. ': prop ' .. i .. ' turned, not stretched')
                    check(math.abs(mat.r.z) < 0.05, style .. ': prop ' .. i .. "'s X lies level")
                end
            end
            Rope.DestroyRopeVisuals(rope)
            check(rope.attached == nil and next(H.objects) == nil, style .. ': taken away with the look')
        end
    end)
    SetEntityMatrix = was
    if not ok then error(err) end
end)

test('look_gtawhip', function()
    -- (Loaded afresh: the rope types registered are kept for a whole session, as the game keeps them)
    H.load()
    local rope, loaded, made = lookRope('gtawhip')
    H.run(0.5, 60)
    local frames = 30
    print(('  look %s, registered %d, rope type %s, pins %d (%d a frame)'):format(tostring(loaded),
        H.calls.RegisterRopeData or 0, tostring(H.lastRopeType), H.calls.PinRopeVertex or 0,
        math.floor((H.calls.PinRopeVertex or 0) / frames)))
    check(loaded == 'gtawhip' and made, 'whip\'s look loads and the rope is made')
    check(H.lastRopeType == Rope.Mesh.WhipRopeType() and H.lastRopeType >= 8, 'drawn in whip\'s own rope type')
    check((H.calls.RopeLoadTextures or 0) >= 1, 'GTA\'s rope textures loaded again after registering')
    local d = H.lastRopeData
    check(d and math.abs(d[2] - Config.Visuals.WhipRadius) < 1e-9 and d[3] == 'whip_rope_seg_d' and d[4] == 'whip_rope_seg_n',
        'registered with whip\'s radius and textures')
    check((H.calls.PinRopeVertex or 0) >= 16 * frames, 'every vertex pinned every frame')
    -- Registered once for the same settings, again only for new ones, and never more than six
    local before = H.calls.RegisterRopeData or 0
    Rope.Mesh.LoadWhipRope()
    Rope.Mesh.LoadWhipRope()
    check((H.calls.RegisterRopeData or 0) == before, 'the same settings: no second registration')
    for k = 1, 10 do
        Config.Visuals.WhipRadius = 0.01 + k * 0.001
        Rope.Mesh.LoadWhipRope()
    end
    print(('  after ten new radii: %d registrations in all'):format(H.calls.RegisterRopeData or 0))
    check((H.calls.RegisterRopeData or 0) <= 6 + 1, 'never more than six rope types of ours (the game\'s pool is small)')
    Rope.DestroyRopeVisuals(rope)
    check(next(H.ropes) == nil, 'the GTA rope is deleted with the look')

    -- The game takes no more rope types: whip's look falls back to GTA's own rope, and asks no more
    H.load()
    H.reset()
    H.ropeDataLeft = 0
    H.config('xpbd')
    Config.Visuals.Style = 'gtawhip'
    local fell = Rope.LoadLook()
    local asked = H.calls.RegisterRopeData or 0
    Rope.LoadLook()
    check(fell == 'gta', 'no rope type left: GTA\'s own rope instead (' .. tostring(fell) .. ')')
    check((H.calls.RegisterRopeData or 0) == asked, 'and the game is not asked again')
    H.load()
end)

test('look_poly', function()
    local rope, loaded, made = lookRope('poly')
    H.run(0.4, 60)
    local gaps = #rope.nodes - 1
    local tris = #H.tris
    local worst, badUv, badShade = 0.0, 0, 0
    local points = Rope.RopePoints(rope)
    for _, t in ipairs(H.tris) do
        for k = 1, 3 do worst = math.max(worst, offLine(t[k], points)) end
        for _, u in ipairs(t.uv) do if u ~= u then badUv = badUv + 1 end end
        for _, sh in ipairs(t.shades) do if sh < 0 or sh > 255 then badShade = badShade + 1 end end
    end
    print(('  %d triangles a frame for %d gaps (strip shaded round, both sides), furthest corner %s m off the rope'):format(
        tris, gaps, ('%.4f'):format(worst)))
    check(loaded == 'poly' and made, 'the drawn look loads')
    check(tris == gaps * 4 * 2, 'a round strip: 4 triangles a gap, each drawn both ways')
    check(worst <= Config.Visuals.PolyRadius * 1.01, 'every corner on the rope, within its radius')
    check(badUv == 0 and badShade == 0, 'texture coordinates and colours in range')
    check(H.tris[1].dict == 'whip_rope_seg' and H.tris[1].tex == 'whip_rope_seg_d', 'in the rope pieces\' texture')
    check(H.calls.CreateObject == nil and next(H.ropes) == nil, 'no entity and no GTA rope at all')

    Config.Visuals.PolySides = 1
    H.run(1 / 60, 60)
    check(#H.tris == gaps * 2 * 2, 'a flat strip: 2 a gap')
    Config.Visuals.PolyFaces = 'front'
    H.run(1 / 60, 60)
    local front = true
    for _, t in ipairs(H.tris) do if not facesCamera(t) then front = false end end
    check(#H.tris == gaps * 2 and front, 'front only: half, every one turned to the camera')
    Config.Visuals.PolyFaces = 'back'
    H.run(1 / 60, 60)
    local back = true
    for _, t in ipairs(H.tris) do if facesCamera(t) then back = false end end
    check(#H.tris == gaps * 2 and back, 'back only: the other half')

    Config.Visuals.PolySides, Config.Visuals.PolyFaces = 6, 'front'
    H.run(1 / 60, 60)
    local perGap = #H.tris / gaps
    print(('  a 6-sided tube: %s triangles a gap (only the sides facing the camera)'):format(('%.1f'):format(perGap)))
    check(perGap >= 4 and perGap <= 8, 'a tube draws only the sides that face the camera')
    worst = 0.0
    for _, t in ipairs(H.tris) do for k = 1, 3 do worst = math.max(worst, offLine(t[k], points)) end end
    check(worst <= Config.Visuals.PolyRadius * 1.01 + 1e-6, 'the tube on the rope too')

    -- At rest and asleep it is still drawn (nothing stays on screen by itself); far off it is not
    rope.resting, rope.simulated = true, false
    H.run(1 / 60, 60)
    check(#H.tris > 0, 'drawn while the rope rests and sleeps')
    check(Rope.Mesh.PolyInView(Rope.System.ropes), 'and the loop keeps running every frame for it')
    H.world.cam = vec(500, 0, 5)
    H.run(1 / 60, 60)
    check(#H.tris == 0 and not Rope.Mesh.PolyInView(Rope.System.ropes), 'not drawn past its distance')

    -- Night: darker
    H.world.cam = vec(2.5, -6.0, 5.0)
    rope.resting, rope.simulated = false, true
    H.run(1 / 60, 60)
    local day = H.tris[1].shades[1]
    H.world.hours = 0
    H.run(1 / 60, 60)
    check(H.tris[1].shades[1] < day * 0.6, 'dimmer at night')
end)

test('look_own_pieces', function()
    -- A resource's rope in pieces of its own (a pump's hose) keeps them under the looks with none
    H.reset()
    H.config('xpbd')
    Config.Visuals.Style = 'poly'
    local rope = H.rope({ origin = { fixed = vec(0, 0, 5) }, tail = { fixed = vec(5, 0, 5) } })
    rope.opts = { look = { model = 12345 } }
    H.runThreads = true
    Rope.EnsureRopeProps(rope)
    H.runThreads = false
    print(('  a hose under drawn triangles is drawn in: %s'):format(tostring(rope.lookStyle)))
    check(rope.lookStyle == 'segments', 'its own pieces, not whip\'s rope texture')
    Rope.DestroyRopeVisuals(rope)
end)

test('bench', function()
    H.reset()
    H.config('xpbd')
    local rows, base
    H.runThreads = true
    local started = Rope.Bench.Run(3, 1, function(r, b) rows, base = r, b end)
    H.runThreads = false
    check(started, 'the bench starts')
    check(rows ~= nil and #rows == 5, 'every look measured')
    local made = true
    for _, r in ipairs(rows or {}) do
        if r.err or r.made ~= 3 then made = false print('    ' .. r.look .. ': ' .. tostring(r.err)) end
    end
    check(made, 'three test ropes made in each look')
    check(next(H.objects) == nil and next(H.ropes) == nil, 'nothing left behind: no props, no GTA ropes')
    check(next(Rope.System.ropes) == nil, 'and the test ropes were never real ropes')
    check(base and base.frames > 10, 'the baseline ran')
end)

-- Classic and Verlet against another copy of the resource (ROPE_BASE, main): the same trace to the last digit. Verlet's
-- changes (rope on rope, the ground's corner cases) are outside what the trace touches, so it matches too.
test('classic_unchanged', function()
    local base = os.getenv('ROPE_BASE')
    if not base then
        print('  (skipped: set ROPE_BASE to a checkout of main)')
        return
    end
    -- (io.popen runs through cmd.exe on Windows: a Git Bash path /c/... becomes C:/...)
    local function native(path) return (path:gsub('^/(%a)/', '%1:/')) end
    local function trace(root, engine)
        local cmd = ('"%s" "%s/tests/trace.lua" "%s" %s'):format(native(arg[-1]), native(HERE_ROOT), native(root), engine)
        if package.config:sub(1, 1) == '\\' then cmd = '"' .. cmd .. '"' end
        local p = io.popen(cmd)
        if not p then return '' end
        local out = p:read('a')
        p:close()
        return out
    end
    local theirs = trace(base, 'classic')
    local classic, verlet = trace(HERE_ROOT, 'classic'), trace(HERE_ROOT, 'verlet')
    print(('  main %d bytes of trace; this branch: Classic %d, Verlet %d'):format(#theirs, #classic, #verlet))
    check(#theirs > 1000 and classic == theirs, 'Classic steps every node exactly as main')
    check(verlet == theirs, 'Verlet steps this trace exactly as main too')
end)

-- Classic is main's code, loaded apart (client/classic.lua), and the settings page's Verlet tuning never reaches it.
test('classic_is_mains_code', function()
    check(Rope.ClassicReady == true, 'main\'s engine files loaded')
    check(Rope.Classic.UpdateRopePhysics ~= nil and Rope.Classic.UpdateRopePhysics ~= Rope.UpdateRopePhysics,
        'Classic steps with main\'s own UpdateRopePhysics, not this branch\'s')
    check(Rope.Classic.ApplyWorldCollision ~= Rope.ApplyWorldCollision and Rope.Classic.TouchRopes ~= Rope.TouchRopes,
        'and main\'s own collision and rope-on-rope contact')
    local rope = towCar('classic', 60, nil, 1.0)
    check(rope.engine == 'classic', 'a rope stepped in Classic says so (' .. tostring(rope.engine) .. ')')
    -- The same tow with the Verlet tuning turned right down: Classic's pull is main's, so not a digit changes
    local tuned = { ['Coupling.ElasticPull'] = 0.5, ['Coupling.StiffPull'] = 1.0, ['Coupling.MaxStretch'] = 3.0,
                    ['Coupling.PullBack'] = false }
    local _, _, b1, rel1, long1 = towCar('classic', 60, nil, 6.0)
    local _, _, b2, rel2, long2 = towCar('classic', 60, tuned, 6.0)
    print(('  Classic tow, as config.lua: longest %s m; with the Verlet tuning turned down: longest %s m'):format(fmt(long1), fmt(long2)))
    check(long1 == long2 and rel1 == rel2, 'the settings page\'s Verlet tuning does not reach Classic')
    local _, _, _, _, long3 = towCar('verlet', 60, tuned, 6.0)
    check(long3 > long1 + 0.5, ('but it does reach Verlet (longest %s m against %s m)'):format(fmt(long3), fmt(long1)))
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
