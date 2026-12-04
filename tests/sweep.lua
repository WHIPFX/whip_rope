-- whip_rope — THE SWEEP: some 25 scenarios, each in both engines, looking for what breaks (tows at speed, stop and go,
-- yanks, tanks and bikes, tugs of war, posts, cranes, cliffs, a helicopter, teleports, things deleted mid-tow, hands,
-- rings, cars between posts, twenty ropes, frame rates 15-240 and jittering, short and long ropes, substeps, ropes on
-- ropes, snapping, another player's car, a player hanging on a tow). For each: how far it stretches (most, and at the
-- end), its tension, its whip (nodes against its ends' speed), kicks (a body's change in speed a frame), and cost.
-- Flags what looks wrong. Not a pass or fail: tests/run.lua holds what it found (5 Dec) as tests.
-- lua54 tests/sweep.lua [filter]   (from the whip_rope folder; filter: Lua patterns, comma-separated, on the names;
-- ROPE_LOAD=<another copy> to sweep that one)
package.path = 'tests/?.lua;' .. package.path
local H = require('harness')
local vec = H.vec
H.load(os.getenv('ROPE_LOAD'))
local W = H.world
local filter = arg[1]

-- 16 nodes on a 6 m rope, 6 XPBD substeps (a server's settings at the time)
local COUNT, LINK = 16, 0.4
local BASE = { ['Drag.Enabled'] = false, ['Xpbd.Substeps'] = 6 }

local function merged(a, b)
    local o = {}
    for k, v in pairs(a or {}) do o[k] = v end
    for k, v in pairs(b or {}) do o[k] = v end
    return o
end

local netSeq = 0
local function car(t)
    netSeq = netSeq + 1
    t.netId = t.netId or netSeq
    t.pos = t.pos or vec(0, 0, 0.7)
    t.heading = t.heading or 0.0
    t.mass = t.mass or 1500.0
    if t.driver == nil and t.speed then t.driver = true end
    t.targetSpeed = t.targetSpeed or t.speed
    return H.addVehicle(t)
end
local function prop(t)
    netSeq = netSeq + 1
    t.netId = t.netId or netSeq
    return H.addProp(t)
end
local function rope(origin, tail, t)
    t = t or {}
    return H.rope({ origin = origin, tail = tail, count = t.count or COUNT, link = t.link or LINK, opts = t.opts,
        start = t.start, layout = t.layout })
end
local function back(id, d) return { vehicle = id, offset = vec(0, -(d or 2.2), 0) } end
local function front(id, d) return { vehicle = id, offset = vec(0, d or 2.2, 0) } end

-- ============================================================================
-- The watch: the same numbers for every scenario
-- ============================================================================

local function newWatch()
    return { stretch = 0, stretchAt = 0, tension = 0, node = 0, nodeAt = 0, clampFrames = 0, accel = 0, accelAt = 0,
        accelWho = '', vaccel = 0, speed = 0, nonfinite = false, frames = 0, cpu = 0, endStretch = {}, err = nil,
        skip = {} }
end

local function names(ctx, id) return ctx.label and ctx.label[id] or tostring(id) end

local function measure(ctx, dt)
    local m = ctx.m
    local t = W.t - ctx.t0
    m.frames = m.frames + 1
    local clamped = false
    for i, r in ipairs(ctx.ropes) do
        if not H.finite(r) then m.nonfinite = true end
        local attached = r.originType ~= 'free' and r.tailType ~= 'free'
        local s = H.length(r) / H.natural(r) - 1
        m.endStretch[i] = attached and s or nil
        if attached and s > m.stretch then m.stretch, m.stretchAt = s, t end
        local ten = math.max(r.originTension or 0, r.tailTension or 0, r.originPullN or 0, r.tailPullN or 0)
        if ten > m.tension then m.tension = ten end
        local prev = ctx.prevNodes[r]
        if prev then
            -- (node speeds against the rope's held ends' own: a rope towed at 50 m/s is not whipping)
            local nn = #r.nodes
            local fv, held = vec(0, 0, 0), 0
            for _, k in ipairs({ 1, nn }) do
                if r.nodes[k].pinned and prev[k] then fv, held = fv + (r.nodes[k].position - prev[k]), held + 1 end
            end
            if held > 0 then fv = fv * (1 / held) end
            for k, n in ipairs(r.nodes) do
                local p = prev[k]
                if p and not r.nodes[k].pinned then
                    local sp = #((n.position - p) - fv) / dt
                    if sp > m.node then m.node, m.nodeAt = sp, t end
                    if sp > 41 then clamped = true end
                end
            end
        end
        local list = {}
        for k, n in ipairs(r.nodes) do list[k] = n.position end
        ctx.prevNodes[r] = list
    end
    if clamped then m.clampFrames = m.clampFrames + 1 end
    for id, e in pairs(W.entities) do
        if e.kind ~= 'ped' then
            local pv = ctx.prevVel[id]
            if pv and not m.skip[id] and t > 0.1 then
                local dvx, dvy, dvz = e.vel.x - pv.x, e.vel.y - pv.y, e.vel.z - pv.z
                local a = math.sqrt(dvx * dvx + dvy * dvy) / dt
                if a > m.accel then m.accel, m.accelAt, m.accelWho = a, t, names(ctx, id) end
                local va = math.abs(dvz) / dt
                if va > m.vaccel then m.vaccel = va end
            end
            m.skip[id] = nil
            ctx.prevVel[id] = e.vel
            local sp = #e.vel
            if sp > m.speed and not (ctx.ignoreSpeed and ctx.ignoreSpeed[id]) then m.speed = sp end
        end
    end
end

--- Runs `seconds` at `fps` (or a list of frame times), calling ctx.each(t) before each frame's measuring.
local function run(ctx, seconds, fps)
    local clock = os.clock()
    local frames
    if type(fps) == 'table' then
        local t, i = 0.0, 0
        while t < seconds do
            i = i + 1
            local f = fps[(i - 1) % #fps + 1]
            H.run(1 / f, f, function() if ctx.each then ctx.each(W.t - ctx.t0) end measure(ctx, 1 / f) end)
            t = t + 1 / f
        end
    else
        H.run(seconds, fps or 60, function() if ctx.each then ctx.each(W.t - ctx.t0) end measure(ctx, 1 / (fps or 60)) end)
    end
    ctx.m.cpu = ctx.m.cpu + (os.clock() - clock)
end

-- ============================================================================
-- The scenarios: each sets up the world for `engine`, runs, and says what it expects
-- ============================================================================

local S = {}
local function scenario(name, fn) S[#S + 1] = { name = name, fn = fn } end

local function setup(engine, overrides)
    H.reset()
    H.config(engine, merged(BASE, overrides))
    local ctx = { ropes = {}, prevNodes = {}, prevVel = {}, m = newWatch(), t0 = W.t, label = {}, notes = {} }
    return ctx
end

-- 1. A car towing another, slack to start, at road speeds
for _, speed in ipairs({ 10, 25, 50 }) do
    scenario('tow_' .. speed, function(engine)
        local ctx = setup(engine)
        local a = car({ pos = vec(0, 8, 0.7), speed = speed, engine = 6.0 })
        local b = car({ pos = vec(0, 0, 0.7) })
        ctx.label[a], ctx.label[b] = 'tower', 'towed'
        ctx.ropes[1] = rope(back(a), front(b))
        run(ctx, 15)
        ctx.notes[#ctx.notes + 1] = ('towed at %.1f m/s (tower %.1f)'):format(#H.entity(b).vel, #H.entity(a).vel)
        ctx.expect = { stretchEnd = 0.6, accel = 80, towedSpeed = { b, a } }
        return ctx
    end)
end

-- 2. Tow, the tower brakes to a stop (the towed car rolls on past: no collisions here), then pulls away again
scenario('stop_go', function(engine)
    local ctx = setup(engine)
    local a = car({ pos = vec(0, 8, 0.7), speed = 15, engine = 6.0 })
    local b = car({ pos = vec(0, 0, 0.7) })
    ctx.label[a], ctx.label[b] = 'tower', 'towed'
    ctx.ropes[1] = rope(back(a), front(b))
    ctx.each = function(t)
        local e = H.entity(a)
        if t > 5 and t < 9 then e.targetSpeed = 0 else e.targetSpeed = 15 end
    end
    run(ctx, 15)
    ctx.expect = { stretchEnd = 0.6, accel = 80 }
    return ctx
end)

-- 3. Reverse into the slack, then floor it: the yank
scenario('reverse_yank', function(engine)
    local ctx = setup(engine)
    local a = car({ pos = vec(0, 10, 0.7), speed = -6, engine = 10.0 })
    local b = car({ pos = vec(0, 0, 0.7) })
    ctx.label[a], ctx.label[b] = 'tower', 'towed'
    ctx.ropes[1] = rope(back(a), front(b))
    ctx.each = function(t) if t > 1.2 then H.entity(a).targetSpeed = 30 end end
    run(ctx, 10)
    ctx.expect = { stretchEnd = 0.6, accel = 80 }
    return ctx
end)

-- 4. Mass extremes: a tank pulling a bike, a car pulling light and heavy props
scenario('tank_bike', function(engine)
    local ctx = setup(engine)
    local a = car({ pos = vec(0, 9, 0.7), speed = 25, engine = 3.0, mass = 60000 })
    local b = car({ pos = vec(0, 0, 0.7), mass = 200 })
    ctx.label[a], ctx.label[b] = 'tank', 'bike'
    ctx.ropes[1] = rope(back(a, 5.0), front(b, 1.0))
    run(ctx, 15)
    ctx.expect = { stretchEnd = 0.6, accel = 80, towedSpeed = { b, a } }
    return ctx
end)
for _, kg in ipairs({ 30, 500 }) do
    scenario('car_prop_' .. kg, function(engine)
        local ctx = setup(engine)
        local a = car({ pos = vec(0, 6, 0.7), speed = 15, engine = 5.0 })
        local b = prop({ pos = vec(0, 0, 0.25), mass = kg })
        ctx.label[a], ctx.label[b] = 'car', 'prop'
        ctx.ropes[1] = rope(back(a), { object = b, offset = vec(0, 0, 0.2) })
        run(ctx, 12)
        ctx.expect = { stretchEnd = 0.6, accel = 80 }
        return ctx
    end)
end

-- 5. Tug of war: two drivers pulling opposite ways (equal cars; a tank and a car)
for _, pair in ipairs({ { 1500, 1500 }, { 60000, 1500 } }) do
    scenario(('tug_%d_%d'):format(pair[1], pair[2]), function(engine)
        local ctx = setup(engine)
        local a = car({ pos = vec(0, 5, 0.7), speed = 10, engine = 4.0, mass = pair[1] })
        local b = car({ pos = vec(0, -5, 0.7), heading = math.pi, speed = 10, engine = 4.0, mass = pair[2] })
        ctx.label[a], ctx.label[b] = 'north', 'south'
        ctx.ropes[1] = rope(back(a), back(b))
        run(ctx, 15)
        ctx.notes[#ctx.notes + 1] = ('north at y %.1f, south at y %.1f'):format(H.entity(a).pos.y, H.entity(b).pos.y)
        ctx.expect = { stretchEnd = 0.6, accel = 80 }
        return ctx
    end)
end

-- 6. A car tied to a post driven away hard; and driven round the post in a circle
scenario('post_away', function(engine)
    local ctx = setup(engine)
    local a = car({ pos = vec(0, 4, 0.7), speed = 40, engine = 8.0 })
    ctx.label[a] = 'car'
    ctx.ropes[1] = rope({ fixed = vec(0, 0, 0.5) }, back(a))
    run(ctx, 10)
    ctx.notes[#ctx.notes + 1] = ('car at y %.1f'):format(H.entity(a).pos.y)
    ctx.expect = { stretchEnd = 0.6, accel = 80 }
    return ctx
end)
for _, speed in ipairs({ 8, 16 }) do
    scenario('post_circle_' .. speed, function(engine)
        local ctx = setup(engine)
        local a = car({ pos = vec(7.5, 0, 0.7), heading = 0.0, speed = speed, engine = 6.0 })
        ctx.label[a] = 'car'
        ctx.ropes[1] = rope({ fixed = vec(0, 0, 0.5) }, { vehicle = a, offset = vec(-1.0, 0, 0) })
        ctx.each = function()
            local e = H.entity(a)
            e.heading = math.atan(e.pos.y, e.pos.x)   -- steer along the circle round the post
        end
        run(ctx, 15)
        local p = H.entity(a).pos
        ctx.notes[#ctx.notes + 1] = ('car %.1f m from the post'):format(math.sqrt(p.x * p.x + p.y * p.y))
        ctx.expect = { stretchEnd = 0.6, accel = 80 }
        return ctx
    end)
end

-- 7. Hanging from a fixed point (a crane): a car, and a tank; dropped from 1 m slack
for _, kg in ipairs({ 1500, 60000 }) do
    scenario('crane_' .. kg, function(engine)
        local ctx = setup(engine)
        local a = car({ pos = vec(0, 0, 12 - 6 + 0.5 - 0.7), mass = kg })
        ctx.label[a] = 'hung'
        ctx.ropes[1] = rope({ fixed = vec(0, 0, 12) }, { vehicle = a, offset = vec(0, 0, 0.7) })
        local zs = {}
        ctx.each = function(t) if t > 15 then zs[#zs + 1] = H.entity(a).pos.z end end
        run(ctx, 20)
        local lo, hi = math.huge, -math.huge
        for _, z in ipairs(zs) do lo, hi = math.min(lo, z), math.max(hi, z) end
        ctx.notes[#ctx.notes + 1] = ('last 5 s: z %.2f..%.2f (bob %.2f m), vz %.2f'):format(lo, hi, hi - lo, H.entity(a).vel.z)
        ctx.bob = hi - lo
        ctx.expect = { stretchEnd = 0.6, accel = 80, bob = 0.3 }
        return ctx
    end)
end

-- 8. Dropped off a cliff on a rope tied at the top
for _, kg in ipairs({ 1500, 60000 }) do
    scenario('cliff_' .. kg, function(engine)
        local ctx = setup(engine)
        local a = car({ pos = vec(1.5, 0, 20), mass = kg })
        ctx.label[a] = 'dropped'
        ctx.ropes[1] = rope({ fixed = vec(0, 0, 20) }, { vehicle = a, offset = vec(0, 0, 0.7) })
        local zs = {}
        ctx.each = function(t) if t > 15 then zs[#zs + 1] = H.entity(a).pos.z end end
        run(ctx, 20)
        local lo, hi = math.huge, -math.huge
        for _, z in ipairs(zs) do lo, hi = math.min(lo, z), math.max(hi, z) end
        ctx.notes[#ctx.notes + 1] = ('last 5 s: z %.2f..%.2f, vz %.2f'):format(lo, hi, H.entity(a).vel.z)
        ctx.bob = hi - lo
        ctx.expect = { stretchEnd = 0.6, bob = 0.3 }
        return ctx
    end)
end

-- 9. A helicopter (moved by script, as a frozen thing) lifting a car and flying off, then stopping hard
scenario('heli', function(engine)
    local ctx = setup(engine)
    local heli = car({ pos = vec(0, 0, 7.6), mass = 5000, frozen = true })
    local a = car({ pos = vec(0, 0, 0.7) })
    ctx.label[heli], ctx.label[a] = 'heli', 'carried'
    ctx.ignoreSpeed = { [heli] = true }
    ctx.ropes[1] = rope({ vehicle = heli, offset = vec(0, 0, -1.0) }, { vehicle = a, offset = vec(0, 0, 0.7) })
    local vx = 0.0
    ctx.each = function(t)
        local e = H.entity(heli)
        local dt = W.frameDt
        local vz = (t > 2 and t < 6) and 3.0 or 0.0
        local want = (t > 6 and t < 14) and 30.0 or 0.0
        local rate = (t >= 14) and 60.0 or 10.0   -- stops in half a second
        if vx < want then vx = math.min(want, vx + rate * dt) elseif vx > want then vx = math.max(want, vx - rate * dt) end
        e.pos = e.pos + vec(vx * dt, 0, vz * dt)
        e.vel = vec(vx, 0, vz)
    end
    run(ctx, 20)
    ctx.notes[#ctx.notes + 1] = ('car %.1f m below the heli, %.1f m behind'):format(H.entity(heli).pos.z - H.entity(a).pos.z,
        H.entity(heli).pos.x - H.entity(a).pos.x)
    ctx.expect = { stretchEnd = 0.6, accel = 80 }
    return ctx
end)

-- 10. Teleports: a car tied to a post is moved 40 m away, then back
scenario('teleport', function(engine)
    local ctx = setup(engine)
    local a = car({ pos = vec(0, 4, 0.7) })
    ctx.label[a] = 'car'
    ctx.ropes[1] = rope({ fixed = vec(0, 0, 0.5) }, back(a))
    ctx.each = function(t)
        local e = H.entity(a)
        if not ctx.away and t > 3 then
            ctx.away = true
            e.pos, e.vel = vec(0, 44, 0.7), vec(0, 0, 0)
            ctx.m.skip[a] = true
        elseif ctx.away and not ctx.backAgain and t > 10 then
            ctx.backAgain = true
            e.pos, e.vel = vec(0, 4, 0.7), vec(0, 0, 0)
            ctx.m.skip[a] = true
        end
        if t > 9.9 and not ctx.said then
            ctx.said = true
            ctx.notes[#ctx.notes + 1] = ('7 s after the teleport the car is at y %.1f'):format(e.pos.y)
        end
    end
    run(ctx, 15)
    ctx.expect = { stretchEnd = 0.6, accel = 80 }
    return ctx
end)

-- 11. The towed car is deleted mid-tow; the tower is deleted mid-tow
for _, who in ipairs({ 'towed', 'tower' }) do
    scenario('delete_' .. who, function(engine)
        local ctx = setup(engine)
        local a = car({ pos = vec(0, 8, 0.7), speed = 12, engine = 6.0 })
        local b = car({ pos = vec(0, 0, 0.7) })
        ctx.label[a], ctx.label[b] = 'tower', 'towed'
        ctx.ropes[1] = rope(back(a), front(b))
        local gone = who == 'towed' and b or a
        ctx.each = function(t)
            if t > 5 and W.entities[gone] then
                W.netToEntity[W.entities[gone].netId] = nil
                W.entities[gone] = nil
            end
        end
        run(ctx, 10)
        local r = ctx.ropes[1]
        ctx.notes[#ctx.notes + 1] = ('ends now %s / %s'):format(tostring(r.originType), tostring(r.tailType))
        ctx.expect = { accel = 80 }
        return ctx
    end)
end

-- 12. A hand holding a rope a car drives off with; a hand that jumps 30 m (a teleport)
scenario('hand_car', function(engine)
    local ctx = setup(engine)
    W.handPos = vec(0, 0, 1.2)
    local a = car({ pos = vec(0, 5, 0.7), speed = 10, engine = 5.0 })
    ctx.label[a] = 'car'
    ctx.ropes[1] = rope({ hand = true }, back(a))
    local f = 0
    ctx.each = function() f = f + 1; if f % 12 == 0 then Rope.CheckHeldEnds() end end
    run(ctx, 8)
    ctx.notes[#ctx.notes + 1] = ('origin now %s'):format(tostring(ctx.ropes[1].originType))
    ctx.expect = { accel = 80 }
    return ctx
end)
scenario('hand_jump', function(engine)
    local ctx = setup(engine)
    W.handPos = vec(0, 0, 1.2)
    local a = car({ pos = vec(0, 5, 0.7) })
    ctx.label[a] = 'car'
    ctx.ropes[1] = rope({ hand = true }, back(a))
    local f = 0
    ctx.each = function(t)
        f = f + 1
        if f % 12 == 0 then Rope.CheckHeldEnds() end
        if t > 3 and t < 3.02 then W.handPos = vec(0, -30, 1.2) end
    end
    run(ctx, 8)
    ctx.notes[#ctx.notes + 1] = ('origin now %s, car at y %.1f'):format(tostring(ctx.ropes[1].originType), H.entity(a).pos.y)
    ctx.expect = { accel = 80 }
    return ctx
end)

-- 13. A ring: three cars tied in a triangle, one driven away
scenario('ring', function(engine)
    local ctx = setup(engine)
    local a = car({ pos = vec(0, 6, 0.7), speed = 10, engine = 5.0 })
    local b = car({ pos = vec(-4, 0, 0.7) })
    local c = car({ pos = vec(4, 0, 0.7) })
    ctx.label[a], ctx.label[b], ctx.label[c] = 'driven', 'left', 'right'
    ctx.ropes[1] = rope(back(a), { vehicle = b, offset = vec(0, 0, 0) })
    ctx.ropes[2] = rope(back(a), { vehicle = c, offset = vec(0, 0, 0) })
    ctx.ropes[3] = rope({ vehicle = b, offset = vec(1, 0, 0) }, { vehicle = c, offset = vec(-1, 0, 0) })
    run(ctx, 12)
    ctx.expect = { stretchEnd = 0.6, accel = 80 }
    return ctx
end)

-- 14. A car between two posts, both ropes stretched past the hard stop (even; uneven)
for _, sides in ipairs({ { 11.8, 11.8 }, { 12.5, 10.5 } }) do
    scenario(('between_posts_%.1f_%.1f'):format(sides[1], sides[2]), function(engine)
        local ctx = setup(engine)
        local a = car({ pos = vec(0, 0, 0.7) })
        ctx.label[a] = 'car'
        ctx.ropes[1] = rope({ fixed = vec(0, sides[1], 0.7) }, front(a))
        ctx.ropes[2] = rope({ fixed = vec(0, -sides[2], 0.7) }, back(a))
        local vs = 0.0
        ctx.each = function(t) if t > 5 then vs = math.max(vs, #H.entity(a).vel) end end
        run(ctx, 10)
        ctx.notes[#ctx.notes + 1] = ('car at y %.2f, fastest after 5 s %.3f m/s; pulls %.0f / %.0f N'):format(H.entity(a).pos.y, vs,
            ctx.ropes[1].tailPullN or 0, ctx.ropes[2].tailPullN or 0)
        ctx.expect = { accel = 80 }
        return ctx
    end)
end

-- 15. Twenty ropes between a tank and a car (and the car tied to the ground)
for _, tied in ipairs({ false, true }) do
    scenario('twenty_ropes' .. (tied and '_tied' or ''), function(engine)
        local ctx = setup(engine)
        local tank = car({ pos = vec(0, 8, 0.7), speed = 6, engine = 4.0, mass = 60000 })
        local a = car({ pos = vec(0, 0, 0.7) })
        ctx.label[tank], ctx.label[a] = 'tank', 'car'
        for i = 1, 20 do
            local x = (i - 10.5) * 0.08
            ctx.ropes[#ctx.ropes + 1] = rope({ vehicle = tank, offset = vec(x, -5.0, 0) }, { vehicle = a, offset = vec(x, 2.2, 0) })
        end
        if tied then ctx.ropes[#ctx.ropes + 1] = rope(back(a), { fixed = vec(0, -6.2, 0.3) }) end
        run(ctx, 12)
        ctx.notes[#ctx.notes + 1] = ('tank went %.1f m, car %.1f m'):format(H.entity(tank).pos.y - 8, H.entity(a).pos.y)
        ctx.expect = { stretchEnd = 0.6, accel = 80 }
        return ctx
    end)
end

-- 16. Frame rates: a tow at 15 m/s at low, high and jittering frame rates
for _, fps in ipairs({ 15, 30, 144, 240, 'jitter' }) do
    scenario('fps_' .. tostring(fps), function(engine)
        local ctx = setup(engine)
        local a = car({ pos = vec(0, 8, 0.7), speed = 15, engine = 6.0 })
        local b = car({ pos = vec(0, 0, 0.7) })
        ctx.label[a], ctx.label[b] = 'tower', 'towed'
        ctx.ropes[1] = rope(back(a), front(b))
        run(ctx, 12, fps == 'jitter' and { 30, 144, 60, 25, 120 } or fps)
        ctx.expect = { stretchEnd = 0.6, accel = 80, towedSpeed = { b, a } }
        return ctx
    end)
end

-- 17. Rope lengths: a long rope (63 nodes, 25 m) and a short one (4 nodes, 1.2 m) towing at 20 m/s
for _, n in ipairs({ 4, 63 }) do
    scenario('rope_nodes_' .. n, function(engine)
        local ctx = setup(engine)
        local L = (n - 1) * LINK
        local a = car({ pos = vec(0, 4.4 + L * 0.7, 0.7), speed = 20, engine = 6.0 })
        local b = car({ pos = vec(0, 0, 0.7) })
        ctx.label[a], ctx.label[b] = 'tower', 'towed'
        ctx.ropes[1] = rope(back(a), front(b), { count = n })
        run(ctx, 12)
        ctx.expect = { stretchEnd = 0.6, accel = 80, towedSpeed = { b, a } }
        return ctx
    end)
end

-- 18. Substeps: 1 and 12, on a tow and a crane
for _, sub in ipairs({ 1, 2, 3, 4, 12 }) do
    scenario('substeps_' .. sub, function(engine)
        local ctx = setup(engine, { ['Xpbd.Substeps'] = sub })
        local a = car({ pos = vec(0, 8, 0.7), speed = 15, engine = 6.0 })
        local b = car({ pos = vec(0, 0, 0.7) })
        local c = car({ pos = vec(20, 0, 12 - 6 + 0.5 - 0.7) })
        ctx.label[a], ctx.label[b], ctx.label[c] = 'tower', 'towed', 'hung'
        ctx.ropes[1] = rope(back(a), front(b))
        ctx.ropes[2] = rope({ fixed = vec(20, 0, 12) }, { vehicle = c, offset = vec(0, 0, 0.7) })
        run(ctx, 12)
        ctx.expect = { stretchEnd = 0.6, accel = 80 }
        return ctx
    end)
end

-- 19. Ropes on ropes: a car drags a loose rope across eight ropes lying tied on the ground
scenario('rope_pile', function(engine)
    local ctx = setup(engine, { ['RopeContact.Enabled'] = true, ['RopeContact.Carry'] = os.getenv('CARRY') ~= '0' })
    for i = 1, 8 do
        local y = -2 - i * 1.2
        ctx.ropes[#ctx.ropes + 1] = rope({ fixed = vec(-3, y, 0.05) }, { fixed = vec(3, y, 0.05) }, {
            layout = function(k, count) return vec(-3 + 6 * (k - 1) / (count - 1), y, 0.05) end })
    end
    local a = car({ pos = vec(0, 4, 0.7), heading = math.pi, speed = 5, engine = 4.0 })
    ctx.label[a] = 'dragger'
    -- its rope trails behind it (+y), loose at the far end; it drives toward -y, over the others
    ctx.ropes[#ctx.ropes + 1] = rope(back(a), nil, {
        layout = function(k, count) return vec(0, 6.2 + 6 * (k - 1) / (count - 1), 0.05) end })
    run(ctx, 6)
    -- and the other way: the car drives over them dragging its rope after it
    run(ctx, 6)
    ctx.expect = { accel = 80 }
    return ctx
end)

-- 20. Snapping: Breaking on, a car driven off a post
scenario('snap', function(engine)
    local ctx = setup(engine, { ['Xpbd.Breaking'] = true, ['Xpbd.BreakAt'] = 40000.0 })
    local a = car({ pos = vec(0, 4, 0.7), speed = 20, engine = 6.0 })
    ctx.label[a] = 'car'
    ctx.ropes[1] = rope({ fixed = vec(0, 0, 0.5) }, back(a))
    run(ctx, 8)
    ctx.notes[#ctx.notes + 1] = ('tail now %s'):format(tostring(ctx.ropes[1].tailType))
    ctx.expect = { accel = 80 }
    return ctx
end)

-- 21. Another player's car on the far end (their game moves it): my car drives off
scenario('other_game', function(engine)
    local ctx = setup(engine)
    local a = car({ pos = vec(0, 8, 0.7), speed = 12, engine = 6.0 })
    local b = car({ pos = vec(0, 0, 0.7), owner = 7 })
    ctx.label[a], ctx.label[b] = 'mine', 'theirs'
    ctx.ropes[1] = rope(back(a), front(b))
    run(ctx, 10)
    ctx.notes[#ctx.notes + 1] = ('mine at y %.1f (%.1f m/s), theirs at y %.1f'):format(H.entity(a).pos.y, #H.entity(a).vel, H.entity(b).pos.y)
    ctx.expect = { accel = 80 }
    return ctx
end)

-- 22. A player hanging off a rope between two cars driving along
scenario('hang_tow', function(engine)
    local ctx = setup(engine)
    local a = car({ pos = vec(0, 9, 0.7), speed = 8, engine = 5.0 })
    local b = car({ pos = vec(0, 0, 0.7), speed = 8, engine = 5.0 })
    ctx.label[a], ctx.label[b] = 'front', 'back'
    local r = rope(back(a), front(b))
    ctx.ropes[1] = r
    local mid = math.floor(#r.nodes / 2)
    Rope.HangingPlayers[42] = { serverRopeId = r.serverRopeId, nodeIndex = mid }
    if engine == 'classic' then Rope.SetHangingNodeMass(r.nodes[mid]) end
    ctx.each = function(t) if t > 6 then H.entity(a).targetSpeed = 20 end end
    run(ctx, 12)
    ctx.expect = { stretchEnd = 0.6, accel = 80 }
    return ctx
end)

-- ============================================================================

local function judge(ctx)
    local m, e, flags = ctx.m, ctx.expect or {}, {}
    if m.err then flags[#flags + 1] = 'ERROR' end
    if m.nonfinite then flags[#flags + 1] = 'NONFINITE' end
    local worst = 0
    for _, s in pairs(m.endStretch) do worst = math.max(worst, s) end
    if e.stretchEnd and worst > e.stretchEnd then flags[#flags + 1] = ('STRETCHED %.0f%%'):format(worst * 100) end
    if e.accel and m.accel > e.accel then flags[#flags + 1] = ('KICK %.0f m/s2 (%s)'):format(m.accel, m.accelWho) end
    if e.towedSpeed then
        local v, tower = #H.entity(e.towedSpeed[1]).vel, #H.entity(e.towedSpeed[2]).vel
        if v < tower * 0.9 then flags[#flags + 1] = ('SLOW TOW %.1f m/s behind %.1f'):format(v, tower) end
    end
    if e.bob and ctx.bob and ctx.bob > e.bob then flags[#flags + 1] = ('BOBS %.2f m'):format(ctx.bob) end
    if m.clampFrames > 0 then flags[#flags + 1] = ('NODE CAP %d frames'):format(m.clampFrames) end
    return flags
end

print(('%-22s %-7s %7s %7s %8s %7s %8s %8s %7s %8s  %s'):format('scenario', 'engine', 'stretch', 'end', 'tension',
    'whip', 'kick', 'vkick', 'fastest', 'us/frame', 'flags / notes'))
local function wanted(name)
    if not filter then return true end
    for f in filter:gmatch('[^,]+') do if name:match(f) then return true end end
    return false
end
for _, sc in ipairs(S) do
    if wanted(sc.name) then
        for _, engine in ipairs({ 'classic', 'xpbd' }) do
            local ok, ctx = pcall(sc.fn, engine)
            if not ok then
                print(('%-22s %-7s ERROR %s'):format(sc.name, engine, tostring(ctx)))
            else
                local m = ctx.m
                local worst = 0
                for _, s in pairs(m.endStretch) do worst = math.max(worst, s) end
                local flags = judge(ctx)
                print(('%-22s %-7s %6.0f%% %6.0f%% %7.1fk %6.1f %8.1f %8.1f %7.1f %8.0f  %s%s'):format(sc.name, engine,
                    m.stretch * 100, worst * 100, m.tension / 1000, m.node, m.accel, m.vaccel, m.speed,
                    m.frames > 0 and m.cpu / m.frames * 1e6 or 0, #flags > 0 and ('!! ' .. table.concat(flags, ', ') .. ' ') or '',
                    table.concat(ctx.notes, '; ')))
            end
        end
    end
end
