--[[
    whip_rope — THE XPBD ROPE (Config.Physics.Solver = 'xpbd'; docs/xpbd.md)

    The rope itself solved by extended position-based dynamics: each step is cut into substeps of about 1/60 s over
    Xpbd.Substeps (so the cost and the feel are the same at 30 fps and at 300), and in each every constraint is met
    once, each with its own compliance (1 / stiffness). Its weight, its swing, its stretch, a hand, a post and a player
    hanging off it all come out of that one solve.

    THE ENDS are held where GTA has them, swept smoothly across the step from where they were: a spot, a post, a frozen
    prop, a hand (which pulls with at most Xpbd.Grip), a car or a prop. A CAR OR PROP IS NOT A PLAIN MASS TO THE ROPE:
    GTA gives it brakes, tyres and an engine the rope cannot see. Solved as plain masses (the first version) a parked
    truck's brakes held it while the solve expected it to roll, the rope ran past its hard stop, and the solve threw
    ever bigger kicks: a braked truck dragged along, the car spun out by its tie point. So GTA moves them, and the rope
    pulls them with a force, as classic does:

    THE PULL between the two ends, from how far apart they are and how fast that changes, is classic's (Rope.ElasticPull
    × Coupling.BaseMass and its damping, at their defaults): RatedPull at Stretch of its length, in a straight line up
    to there, then StiffPull more for every metre past it; a damper of PullDamping newtons for each m/s they open or
    close (a quarter of it while they open); springing back, only Rebound of its easy stretch's pull and StiffRebound of
    what is past it. ONE PULL FOR BOTH ENDS, within the rope's ceiling: the ropes on each car or prop settled together
    so that all told they move it at most MaxAcceleration on it (and its own most): a rope alone between two things gets
    the lower of their two; a hand's grip when a hand holds an end. It is handed to each car or prop this game moves
    (Rope.Phys.push) once the rope is taut and pulls with MinPull or more. PAST ITS HARD STRETCH (Xpbd.HardStretch, or
    a resource's opts.maxStretch) a backstop takes the speed they open at out of the two, by what each weighs (a still
    one holds), the pull and it together at most half as much again as the ceiling. Every rope's ends are done together,
    once every rope has stepped (X.EndsAll): see THE ENDS OF EVERY ROPE, TOGETHER.

    THE CONSTRAINTS, every substep (the rope's own):
      links    each link resists stretching with the rope's compliance (link length / EA, EA as stiff as the pull curve
               is at the present stretch) and squashing only a little (a rope, not a rod). At their own length: taut
               between two held ends they carry the rope's pull, so it lies straight;
      bend     (Xpbd.Bend > 0) a pair of links resists folding, for a stiff cable or a hose;
      reach    (while someone hangs off it) no node further from a held end than the rope between them at its present
               stretch (with the rope's give), nor past its hard stretch: it carries the heavy node to the ends;
      damping  between each pair of neighbouring nodes, Xpbd.Damping of how they move apart per 1/60 s, every way.

    Shared with classic: the node format (position, previousPosition, pinned), so ropes switch engine in place; where
    the ends are (Rope.AnchorThisFrame); who moves what (the network owner); collision; ropes against each other; sync.
]]

Rope.Xpbd = {}
local X = Rope.Xpbd
local REF_DT = Rope.Const.REF_DT
local SQUASH = 0.3            -- the share of a squash met each substep (a rope, not a rod)
local MAX_NODE_SPEED = 40.0   -- m/s: no node is faster than the rope's ends between them (a snap-back stays on screen)
local MIN_BODY_KG = 50.0      -- the lightest a body counts as (classic's floor too)
local OPENING_DAMPING = 0.25  -- the share of PullDamping while the ends open (classic's Coupling.YankAbsorb)
local MAX_DAMPING_BOOST = 1.5 -- the damper adds at most half the pull again (classic's Coupling.MaxDampingBoost)
local BASE_KG = 1500.0        -- a car's worth: the ceiling is never less than MaxAcceleration on this (classic's BaseMass)
local VEHICLE_MOST = 60.0     -- m/s²: the most a vehicle is pulled with (classic's VehicleMaxAcceleration)
local PROP_MOST = 20.0        -- m/s²: the most a prop is pulled with, never fired off (classic's PropMaxAcceleration)
local BACKSTOP = 40.0         -- m/s² on a BASE_KG car: the most the backstop pulls with (classic's BackstopPull)
local BACKSTOP_SHARE = 1.5    -- the pull and the backstop together: at most this times the rope's ceiling on a thing
local HARD_CATCH = 2.0        -- /s: against an anchor, the share of the way past the hard stretch closed back a second
local HARD_CATCH_MAX = 0.5    -- m/s: and no faster
local HELD_AT = 0.9           -- a rope this share of its hard stretch on holds what it is tied to (an anchor, held down)
local CLOSING = -0.05         -- m/s: the ends closing faster than this, the rope springs back (classic's)
local MAX_STRAIN = 3.0        -- the links never take more stretch than this (a rope 4 times its length is gone)
local PULL_ALONG = 0.5        -- m: an end is pulled toward the node about this far along the rope (the way it leaves)
local TAUT_AT = 0.98          -- the ends this share of its length apart: taut (its swing across the line is damped)
local TAUT_SWING = 0.05       -- the share of a taut rope's speed across its line taken out per 1/60 s

local function num(v, d)
    v = tonumber(v)
    if v == nil or v ~= v then return d end
    return v
end

--- Is the XPBD engine the one in use?
function X.On()
    -- (client/classic.lua's Rope.Engine: one reading of the setting for all three engines)
    if Rope.Engine then return Rope.Engine() == 'xpbd' end
    return Config.Physics ~= nil and Config.Physics.Solver == 'xpbd'
end

--- The settings, read each step (the settings page changes them live), with their defaults. One table, filled afresh
--- each time (a new one every step was the most of what this engine left for Lua's collector).
local current = {}
local currentFrame = -1
local function settings()
    -- Once a frame: every rope and every step in it reads the same (the settings page's change shows the next frame)
    if currentFrame == Rope.Frame then return current end
    currentFrame = Rope.Frame
    local c = Config.Xpbd or {}
    local t = current
    t.substeps = math.floor(math.max(1, math.min(64, num(c.Substeps, 8))))
    t.ropeMass = math.max(0.05, num(c.RopeMass, 1.5))
    t.stretch = math.max(0.001, num(c.Stretch, 0.15))
    t.ratedPull = math.max(100.0, num(c.RatedPull, 7500.0))
    t.stiffPull = math.max(0.0, num(c.StiffPull, 36000.0))
    t.minPull = math.max(0.0, num(c.MinPull, 75.0))
    t.hard = math.max(0.0, num(c.HardStretch, 0.35))
    t.damping = math.max(0.0, math.min(1.0, num(c.Damping, 0.3)))
    t.pullDamping = math.max(0.0, num(c.PullDamping, 1050.0))
    t.rebound = math.max(0.05, math.min(1.0, num(c.Rebound, 0.6)))
    t.stiffRebound = math.max(0.0, math.min(1.0, num(c.StiffRebound, 0.15)))
    t.bend = math.max(0.0, math.min(1.0, num(c.Bend, 0.0)))
    t.hangMass = math.max(1.0, num(c.HangMass, 80.0))
    t.grip = math.max(10.0, num(c.Grip, 3000.0))
    t.maxAccel = math.max(1.0, num(c.MaxAcceleration, 20.0))
    t.breaking = c.Breaking == true
    t.breakAt = math.max(1000.0, num(c.BreakAt, 120000.0))
    return t
end
X.Settings = settings

--- The rope's pull (N) at `x` metres past its length `L` (see the header).
local function pullAt(cfg, x, L)
    local give = math.max(L * cfg.stretch, 0.01)
    if x <= give then return cfg.ratedPull * x / give end
    return cfg.ratedPull + cfg.stiffPull * (x - give)
end
X.PullAt = pullAt

--- EA (N: the force that would stretch it by all its length) as stiff as the curve is at `x` metres past `L`: the
--- curve's secant, so a constraint with compliance length / EA pulls with pullAt(x) at that stretch.
local function stiffnessAt(cfg, x, L)
    local give = math.max(L * cfg.stretch, 0.01)
    if x <= give then return cfg.ratedPull / give * L end
    return pullAt(cfg, x, L) / x * L
end

--- How many substeps a step of `dt` is cut into: Xpbd.Substeps a 1/60 s, to the nearest, at least one (a step at 300
--- fps is a fifth of 1/60 s: one substep, not eight; each substep is within half as long again of the length Substeps
--- gives). Without dt: Xpbd.Substeps. client/contact.lua runs them one at a time.
function X.Passes(dt)
    local per = math.floor(math.max(1, math.min(64, num(Config.Xpbd and Config.Xpbd.Substeps, 8))))
    if not dt or dt <= 0 then return per end
    return math.max(1, math.min(64, math.floor(per * X.StepTime(dt) / REF_DT + 0.5)))
end

-- THE SOLVE'S STEP TIME, EASED. A game's frame times jitter (one 3.6 ms, the next 4.4), and with one pass of each
-- constraint a substep the solve is a little softer the longer its substep: a taut rope's sag changed with every frame's
-- time, and a rope taut between two parked cars buzzed (in game, 3 Dec: its nodes 0.3 to 0.9 m/s frame to frame, a
-- few millimetres up and down; offline, still posts, 0 m/s at a steady 264 fps and 0.3 to 0.45 m/s with a game's
-- jitter). The solve steps each frame by an eased time instead: EASE of the way to the frame's own each frame, never
-- more than STEP_BAND from it, the same for every rope that frame (ropes against each other step together). The rope
-- still steps every frame, its ends where they are now, and keeps to real time on average.
local EASE, STEP_BAND = 0.1, 0.5
local easedDt, easedFrame, easedFrom = nil, -2, nil

--- The time the solve steps by for a step of `dt` this frame (every rope's, every step of it).
function X.StepTime(dt)
    local frame = Rope.Frame or 0
    if frame == easedFrame then
        -- (Every step of a frame is as long: main.lua cuts it evenly. One of another length the same frame is a tool's
        -- or a test's question: as it comes, the eased time left alone.)
        if dt == easedFrom then return easedDt end
        return dt
    end
    local e
    if easedDt and frame == easedFrame + 1 then
        e = easedDt + (dt - easedDt) * EASE
        local lo, hi = dt / (1.0 + STEP_BAND), dt * (1.0 + STEP_BAND)
        if e < lo then e = lo elseif e > hi then e = hi end
    else
        e = dt   -- (the first step, or after frames without one: as it comes)
    end
    easedDt, easedFrame, easedFrom = e, frame, dt
    return e
end

-- The per-rope solve state: rope.xp. Scalar arrays (positions, last positions, speeds, inverse masses) so the inner
-- loops never build a vector; read from the nodes as a solve starts and written back as it ends (client/contact.lua
-- runs one substep at a time, moving nodes between them).

local function stateOf(rope)
    local n = #rope.nodes
    local s = rope.xp
    if not s or s.n ~= n then
        s = { n = n, x = {}, y = {}, z = {}, px = {}, py = {}, pz = {}, vx = {}, vy = {}, vz = {}, w = {},
              ends = { {}, {} }, strain = 0.0 }
        rope.xp = s
    end
    return s
end

local function readNodes(rope, s)
    local nodes, x, y, z = rope.nodes, s.x, s.y, s.z
    for i = 1, s.n do
        local p = nodes[i].position
        x[i], y[i], z[i] = p.x, p.y, p.z
    end
end

local function writeNodes(rope, s)
    local nodes, x, y, z = rope.nodes, s.x, s.y, s.z
    for i = 1, s.n do
        nodes[i].position = vector3(x[i], y[i], z[i])
    end
end

--- The node a player hangs from on this rope, and how many hang there: [index] = count.
local function hangers(rope)
    local out = nil
    local id = rope.serverRopeId
    if not id or next(Rope.HangingPlayers) == nil then return nil end
    for _, h in pairs(Rope.HangingPlayers) do
        if h.serverRopeId == id and h.nodeIndex then
            out = out or {}
            out[h.nodeIndex] = (out[h.nodeIndex] or 0) + 1
        end
    end
    return out
end

-- THE ENDS

--- Has this end's thing been tied long enough to pull (Coupling.AttachGraceMs, as classic)?
local function settled(rope, which, now)
    local K = Rope.EndKey[which]
    local endType = rope[K.Type]
    local stateKey, graceKey = K.XpCoupleType, K.XpGraceUntil
    if rope[stateKey] ~= endType then
        rope[stateKey] = endType
        rope[graceKey] = now + num(Config.Coupling and Config.Coupling.AttachGraceMs, 400)
    end
    return now >= (rope.originXpGraceUntil or 0) and now >= (rope.tailXpGraceUntil or 0)
end

--- How one end takes part in this step: e.role = 'loose' | 'fixed' | 'hand' | 'body' (a car or prop this game moves and
--- pulls). Every held end is held in the solve, swept from where it was (its node) to where it is now (e.t).
local function setupEnd(rope, s, k, which, dt, now)
    local P = Rope.Phys
    local e = s.ends[k]
    local idx = k == 1 and 1 or s.n
    local node = rope.nodes[idx]
    e.which, e.idx, e.entity, e.isVehicle, e.mass, e.still = which, idx, nil, false, nil, false
    e.jx, e.jy, e.jz = 0.0, 0.0, 0.0
    local anchor = P.anchorThisFrame(rope, which)
    if not anchor then
        e.role = 'loose'
        node.pinned = false
        return
    end
    node.pinned = true
    node.ground = nil
    local endType = rope[Rope.EndKey[which].Type]
    local cpl = Config.Coupling or {}
    local entity, mass, isVehicle = P.bodyOf(rope, which)
    if entity then P.trackStill(rope, which, anchor) end

    -- A body: this game moves it and the rope may pull it (tied long enough). A wedged one stays a body: GTA keeps it
    -- where it is however the rope pulls.
    local body = entity ~= nil and cpl.Enabled ~= false and P.weMove(entity) and settled(rope, which, now)
    -- A car driven away from a rope with a hard length whose other end is an anchor (a pump on its island) is never
    -- held: the pump's own watch tears it away at its stretch (as classic). (The other end looked at only for such a
    -- rope.)
    if body and isVehicle and rope.opts and rope.opts.maxStretch then
        local other = which == 'origin' and 'tail' or 'origin'
        local otherAt = P.anchorThisFrame(rope, other)
        if otherAt and not P.bodyOf(rope, other) then
            local away = anchor - otherAt
            local d = #away
            if d > 0.01 and P.drivenAway(rope, which, away / d) then body = false end
        end
    end

    -- Where it is now (another game's thing: where it is by now; X.Begin then puts it on the line the two games share)
    local target = anchor
    e.otherGame = false
    if entity and not P.weMove(entity) then
        target = P.pullPoint(rope, which, anchor)
        e.otherGame = true
    end
    local from = node.position
    -- Far from where it was (just tied, a teleport): straight there, no sweep
    if #(target - from) > 2.0 then from = target end
    if body then
        ---@cast mass -nil
        e.role, e.entity, e.isVehicle = 'body', entity, isVehicle
        e.mass = math.max(mass, MIN_BODY_KG)
        e.still = P.isStill(rope, which)
    else
        e.role = endType == 'held' and 'hand' or 'fixed'
    end
    e.sx, e.sy, e.sz = from.x, from.y, from.z
    e.tx, e.ty, e.tz = target.x, target.y, target.z
    e.vx, e.vy, e.vz = (target.x - from.x) / dt, (target.y - from.y) / dt, (target.z - from.z) / dt
end

--- The start of a step: the ends, people and explosions, every node's speed, and the masses.
function X.Begin(rope, dt)
    local s = stateOf(rope)
    local cfg = settings()
    if rope.engine ~= 'xpbd' then
        -- Switched from classic: its spring and its snap-back's energy are classic's own
        rope.engine = 'xpbd'
        rope.originSmoothedForce, rope.tailSmoothedForce = 0, 0
        rope.storedEnergy, rope.isSnapBackActive = 0, false
        rope.returnCmd = nil
    end
    local now = Rope.Now()
    local n = s.n
    s.dt, s.cfg = dt, cfg
    s.substeps = X.Passes(dt)
    s.h = X.StepTime(dt) / s.substeps
    s.pending = false

    -- People walking through it and explosions push the nodes (their push becomes speed below)
    local cost = WhipCost.start()
    Rope.ApplyPlayerInteraction(rope, dt)
    Rope.ApplyExplosionInteraction(rope, dt)
    WhipCost.stop('rope: step, people + explosions', cost)

    cost = WhipCost.start()
    setupEnd(rope, s, 1, 'origin', dt, now)
    setupEnd(rope, s, 2, 'tail', dt, now)
    -- How fast the rope as a whole goes: its held ends' speed between them. No node goes MAX_NODE_SPEED faster than that
    -- (a cap on its own speed held a rope under a helicopter at 55 m/s to 40: it trailed behind, pulled the car under
    -- it back and down, and read 90% stretched, 5 Dec).
    -- (A car or prop's own speed, as GTA has it: how far its end moved this step says nothing in a frame of several
    -- steps, four times its speed in the first at 15 fps and none in the rest, and the rope's nodes were let run
    -- with the first and a towed car was flung, 5 Dec. A hand or a post: as it moved.)
    do
        local fx, fy, fz, held = 0.0, 0.0, 0.0, 0
        for k = 1, 2 do
            local e = s.ends[k]
            if e.role ~= 'loose' then
                local entity = rope[Rope.EndKey[e.which].Entity]
                if entity and DoesEntityExist(entity) then
                    local v = GetEntityVelocity(entity)
                    fx, fy, fz = fx + v.x, fy + v.y, fz + v.z
                else
                    fx, fy, fz = fx + e.vx, fy + e.vy, fz + e.vz
                end
                held = held + 1
            end
        end
        if held > 0 then fx, fy, fz = fx / held, fy / held, fz / held end
        s.fvx, s.fvy, s.fvz = fx, fy, fz
    end

    -- Masses: the rope's own weight per node, a hanging player on theirs; the held ends none (they are held)
    local link = Rope.LinkLength(rope)
    local nodeKg = math.max(0.05, cfg.ropeMass * link)
    local hang = hangers(rope)
    local nodes, w = rope.nodes, s.w
    local lastDt = rope.lastStepDt or dt
    if lastDt <= 0 then lastDt = dt end
    rope.lastStepDt = dt
    local x, y, z, vx, vy, vz = s.x, s.y, s.z, s.vx, s.vy, s.vz
    for i = 1, n do
        local node = nodes[i]
        local p, q = node.position, node.previousPosition or node.position
        x[i], y[i], z[i] = p.x, p.y, p.z
        local ux, uy, uz = (p.x - q.x) / lastDt, (p.y - q.y) / lastDt, (p.z - q.z) / lastDt
        if ux ~= ux or uy ~= uy or uz ~= uz then ux, uy, uz = 0.0, 0.0, 0.0 end
        local rx, ry, rz = ux - s.fvx, uy - s.fvy, uz - s.fvz
        local sp = math.sqrt(rx * rx + ry * ry + rz * rz)
        if sp > MAX_NODE_SPEED then
            local k = MAX_NODE_SPEED / sp
            ux, uy, uz = s.fvx + rx * k, s.fvy + ry * k, s.fvz + rz * k
        end
        vx[i], vy[i], vz[i] = ux, uy, uz
        local kg = nodeKg + (hang and hang[i] and hang[i] * cfg.hangMass or 0.0)
        w[i] = 1.0 / kg
    end
    for k = 1, 2 do
        local e = s.ends[k]
        local i = e.idx
        if e.role ~= 'loose' then
            x[i], y[i], z[i] = e.sx, e.sy, e.sz
            vx[i], vy[i], vz[i] = e.vx, e.vy, e.vz
            w[i] = 0.0
        end
    end

    -- Two games: this game's body at one end, the other game's thing at the other. Both games pull along the line
    -- halfway between what each sees (classic's sharedSpan), so the far end is put on that line.
    local e1, e2 = s.ends[1], s.ends[2]
    for k = 1, 2 do
        local mine, theirs = s.ends[k], s.ends[3 - k]
        if mine.role == 'body' and theirs.otherGame then
            local span = vector3(theirs.tx - mine.tx, theirs.ty - mine.ty, theirs.tz - mine.tz)
            local sharedSpanNow = Rope.Phys.sharedSpan(rope, mine.which, span, dt)
            theirs.tx, theirs.ty, theirs.tz = mine.tx + sharedSpanNow.x, mine.ty + sharedSpanNow.y, mine.tz + sharedSpanNow.z
        end
    end

    local L = (n - 1) * link
    s.L, s.link = L, link
    s.hard = (rope.opts and tonumber(rope.opts.maxStretch)) or cfg.hard
    s.tethered = e1.role ~= 'loose' and e2.role ~= 'loose'
    if not s.tethered then
        -- Let go: the stretch it had comes back out of the links over the next steps (its snap-back)
        s.strain = 0.0
        s.EA = stiffnessAt(cfg, 0.0, L)
    end
    -- The force a hand may carry, as a cap on a substep's multiplier
    s.gripCap = cfg.grip * s.h * s.h
    s.substep = 0
    s.hang = hang
    -- The ends where this step starts them (the rest are where they were). The arrays are the nodes now: the solve
    -- need not read them again unless something moves them first.
    for k = 1, 2 do
        local i = s.ends[k].idx
        if s.ends[k].role ~= 'loose' then nodes[i].position = vector3(x[i], y[i], z[i]) end
    end
    s.fresh, s.written = true, false
    WhipCost.stop('rope: step, solver', cost)
end

-- One distance constraint between i and j (unilateral: only `rest` or more apart, unless squash > 0), met once with
-- compliance `alpha`. `grip` (a hand's): { left = what the hand may still pull with this substep }, shared by every
-- constraint on it. Returns the multiplier used (negative: pulling together) and the direction i -> j.
local function distance(s, i, j, rest, alpha, squash, grip)
    local x, y, z, w = s.x, s.y, s.z, s.w
    local dx, dy, dz = x[j] - x[i], y[j] - y[i], z[j] - z[i]
    local d = math.sqrt(dx * dx + dy * dy + dz * dz)
    if d < 1e-6 then return 0.0, 0.0, 0.0, 0.0 end
    local C = d - rest
    local wi, wj = w[i], w[j]
    local wsum = wi + wj
    if wsum <= 0.0 then return 0.0, 0.0, 0.0, 0.0 end
    local h = s.h
    local dl
    if C > 0.0 then
        dl = -C / (wsum + alpha / (h * h))
        if grip then
            if -dl > grip.left then dl = -grip.left end
            grip.left = grip.left + dl
        end
    elseif squash > 0.0 then
        dl = -C / wsum * squash
    else
        return 0.0, 0.0, 0.0, 0.0
    end
    local k = dl / d
    local ax, ay, az = dx * k, dy * k, dz * k
    x[i], y[i], z[i] = x[i] - ax * wi, y[i] - ay * wi, z[i] - az * wi
    x[j], y[j], z[j] = x[j] + ax * wj, y[j] + ay * wj, z[j] + az * wj
    -- (the impulse direction on i: toward j when pulling, as dl < 0)
    return dl, dx / d, dy / d, dz / d
end

--- The impulse a constraint put on an end this substep, added to what the end carries (N·s), for its tension. Pulls
--- and pushes alike: the sum is what really went through the end.
local function onEnd(e, dl, ux, uy, uz, toward, h)
    -- dl < 0 pulls the end toward the rope (`toward` the other node: +1 when the end is the constraint's first node)
    if dl == 0.0 then return end
    local m = -dl / h * toward
    e.jx, e.jy, e.jz = e.jx + ux * m, e.jy + uy * m, e.jz + uz * m
end

--- Damping between neighbours i and j = i + 1: moves i by +c·w[i] and j by -c·w[j] (c: an impulse × h, kg·m); a hand
--- within what is left of its grip.
local function dampPair(s, i, j, cx, cy, cz)
    local cut = math.sqrt(cx * cx + cy * cy + cz * cz)
    if cut < 1e-12 then return end
    local n, h = s.n, s.h
    local e1, e2 = s.ends[1], s.ends[2]
    local ei = (i == 1 and e1) or nil
    local ej = (j == n and e2) or nil
    local ux, uy, uz = cx / cut, cy / cut, cz / cut
    local budget = (ei and ei.grip) or (ej and ej.grip)
    if budget then
        if cut > budget.left then cut = budget.left end
        budget.left = budget.left - cut
    end
    local x, y, z, w = s.x, s.y, s.z, s.w
    local wi, wj = w[i], w[j]
    x[i], y[i], z[i] = x[i] + ux * cut * wi, y[i] + uy * cut * wi, z[i] + uz * cut * wi
    x[j], y[j], z[j] = x[j] - ux * cut * wj, y[j] - uy * cut * wj, z[j] - uz * cut * wj
    -- (as a constraint's multiplier: -cut pulls i toward +u)
    if ei and ei.role ~= 'loose' then onEnd(ei, -cut, ux, uy, uz, 1.0, h) end
    if ej and ej.role ~= 'loose' then onEnd(ej, -cut, ux, uy, uz, -1.0, h) end
end

--- One substep (k of the step's s.substeps), on the solve's own arrays (X.Solve reads and writes the nodes).
local function substep(s, k)
    local cfg, h, n = s.cfg, s.h, s.n
    local x, y, z, px, py, pz, vx, vy, vz, w = s.x, s.y, s.z, s.px, s.py, s.pz, s.vx, s.vy, s.vz, s.w
    local e1, e2 = s.ends[1], s.ends[2]

    -- The speed from where the last substep left it (ropes against each other may have moved nodes since); then
    -- gravity on the rope, the air's damping, and on by its speed. One pass over the nodes for both.
    local g = Config.Physics.Gravity
    local gx, gy, gz = g.x * h, g.y * h, g.z * h
    local keep = (Config.Physics.Damping or 0.99) ^ (h / REF_DT)
    local pending = s.pending
    local fvx, fvy, fvz = s.fvx, s.fvy, s.fvz
    local fastest = MAX_NODE_SPEED * MAX_NODE_SPEED
    for i = 1, n do
        if pending then
            vx[i], vy[i], vz[i] = (x[i] - px[i]) / h, (y[i] - py[i]) / h, (z[i] - pz[i]) / h
        end
        px[i], py[i], pz[i] = x[i], y[i], z[i]
        if w[i] > 0.0 then
            local ux, uy, uz = (vx[i] + gx) * keep, (vy[i] + gy) * keep, (vz[i] + gz) * keep
            local rx, ry, rz = ux - fvx, uy - fvy, uz - fvz
            local sp = rx * rx + ry * ry + rz * rz
            if sp > fastest then
                local m = MAX_NODE_SPEED / math.sqrt(sp)
                ux, uy, uz = fvx + rx * m, fvy + ry * m, fvz + rz * m
            end
            vx[i], vy[i], vz[i] = ux, uy, uz
            x[i], y[i], z[i] = x[i] + ux * h, y[i] + uy * h, z[i] + uz * h
        end
    end
    -- The held ends: along the way from where they were to where they are, and a hand's grip for this substep
    local t = k / s.substeps
    for _, e in ipairs(s.ends) do
        if e.role ~= 'loose' then
            local i = e.idx
            x[i], y[i], z[i] = e.sx + (e.tx - e.sx) * t, e.sy + (e.ty - e.sy) * t, e.sz + (e.tz - e.sz) * t
        end
        if e.role == 'hand' then
            e.grip = e.grip or {}
            e.grip.left = s.gripCap
        else
            e.grip = nil
        end
    end
    local grip1, grip2 = e1.grip, e2.grip

    -- How stretched it is now, between two held ends: every constraint is as stiff as the pull curve is at this
    -- stretch (and the reach below takes it as its length). Its own length along its nodes at the last step's end
    -- (s.path): draped over another rope its ends are close and the straight line between them said it was slack,
    -- and its links were as soft as a slack rope's (cars hung from one 30 m under a 10 m rope). Straight, before it has one.
    if s.tethered then
        local d = s.path
        if not d then
            local dx, dy, dz = x[n] - x[1], y[n] - y[1], z[n] - z[1]
            d = math.sqrt(dx * dx + dy * dy + dz * dz)
        end
        s.strain = math.max(0.0, math.min(MAX_STRAIN, d / s.L - 1.0))
        s.EA = stiffnessAt(cfg, math.max(0.0, d - s.L), s.L)
    end

    -- THE LINKS, at their own length: stretched between two held ends they carry the rope's pull, so a taut rope lies
    -- straight. (Given the stretch as their length, they carried nothing, sagged, and every change in the span made
    -- them sag anew: a taut rope waved like jelly.) From both ends inward, a link from each in turn, so neither end is
    -- favoured in any one pass. (Alternating the way from pass to pass favoured one end each frame at one substep a
    -- frame, and the rope's error leapt from end to end: it flickered.) The end links count what they pull on their
    -- end and share a hand's grip; the rest are written out here, for speed.
    local link = s.link
    local alpha = link / s.EA
    local ah = alpha / (h * h)
    local links = n - 1
    for t = 0, links - 1 do
        local i = (t % 2 == 0) and (1 + t // 2) or (links - t // 2)
        if i == 1 or i == n - 1 then
            local budget = (i == 1 and grip1) or (i == n - 1 and grip2) or nil
            local dl, ux, uy, uz = distance(s, i, i + 1, link, alpha, SQUASH, budget)
            if i == 1 and e1.role ~= 'loose' then onEnd(e1, dl, ux, uy, uz, 1.0, h) end
            if i == n - 1 and e2.role ~= 'loose' then onEnd(e2, dl, ux, uy, uz, -1.0, h) end
        else
            local j = i + 1
            local dx, dy, dz = x[j] - x[i], y[j] - y[i], z[j] - z[i]
            local d = math.sqrt(dx * dx + dy * dy + dz * dz)
            if d > 1e-6 then
                local C = d - link
                local wi, wj = w[i], w[j]
                local f = 0.0
                if C > 0.0 then f = -C / (wi + wj + ah) elseif C < 0.0 then f = -C / (wi + wj) * SQUASH end
                if f ~= 0.0 then
                    local kf = f / d
                    local ax, ay, az = dx * kf, dy * kf, dz * kf
                    x[i], y[i], z[i] = x[i] - ax * wi, y[i] - ay * wi, z[i] - az * wi
                    x[j], y[j], z[j] = x[j] + ax * wj, y[j] + ay * wj, z[j] + az * wj
                end
            end
        end
    end

    -- BEND: link pairs resist folding (a stiff cable, a hose)
    if cfg.bend > 0.0 then
        local share = cfg.bend * 0.5
        for i = 1, n - 2 do
            distance(s, i, i + 2, 2.0 * link, 0.0, share, nil)
        end
    end

    -- REACH, while someone hangs off it: no node further in a straight line from a held end than the rope between them
    -- at the stretch the whole rope has now, with the rope's own give past that (that length over EA), and never past
    -- its hard stretch (or the present stretch, past that: the ends are where GTA has them). It carries the heavy node
    -- to the ends instead of through every light node between; a rope with nobody on it needs none (the links hold it).
    local nowK = 1.0 + s.strain
    local hardK = 1.0 + math.max(s.hard, s.strain)
    for _, e in ipairs(s.ends) do
        if s.hang and e.role ~= 'loose' then
            local a = e.idx
            for i = 2, n - 1 do
                local along = (a == 1 and (i - 1) or (n - i)) * s.link
                local reach = along * nowK
                local dx, dy, dz = x[i] - x[a], y[i] - y[a], z[i] - z[a]
                if dx * dx + dy * dy + dz * dz > reach * reach then
                    local dl, ux, uy, uz = distance(s, a, i, reach, along / s.EA, 0.0, e.grip)
                    onEnd(e, dl, ux, uy, uz, 1.0, h)
                    local far = along * hardK
                    dx, dy, dz = x[i] - x[a], y[i] - y[a], z[i] - z[a]
                    if dx * dx + dy * dy + dz * dz > far * far then
                        dl, ux, uy, uz = distance(s, a, i, far, 0.0, 0.0, e.grip)
                        onEnd(e, dl, ux, uy, uz, 1.0, h)
                    end
                end
            end
        end
    end

    -- DAMPING between each pair of neighbours, Xpbd.Damping of how they move apart per 1/60 s, every way (along the
    -- link and across it): the rope's own wobble, and an end hanging under a tie point swinging like a pendulum, which
    -- damping along the link alone never touched (a parked car's rope swung on for ever). Nodes moving together (a rope
    -- dragged along) are left alone.
    if cfg.damping > 0.0 then
        local share = 1.0 - (1.0 - cfg.damping) ^ (h / REF_DT)
        for i = 1, n - 1 do
            local j = i + 1
            local wi, wj = w[i], w[j]
            local wsum = wi + wj
            if wsum > 0.0 then
                local kk = share / wsum
                local cx = ((x[j] - px[j]) - (x[i] - px[i])) * kk
                local cy = ((y[j] - py[j]) - (y[i] - py[i])) * kk
                local cz = ((z[j] - pz[j]) - (z[i] - pz[i])) * kk
                if i == 1 or j == n then
                    -- (an end: counted on it, within a hand's grip)
                    dampPair(s, i, j, cx, cy, cz)
                else
                    x[i], y[i], z[i] = x[i] + cx * wi, y[i] + cy * wi, z[i] + cz * wi
                    x[j], y[j], z[j] = x[j] - cx * wj, y[j] - cy * wj, z[j] - cz * wj
                end
            end
        end
    end

    -- Let go (an end loose), no node moves MAX_NODE_SPEED faster than its held end in a substep, the constraints'
    -- corrections and all: the rope springs back over a few frames instead of leaping (its end jumped 2.8 m in one frame
    -- as a hand let go, 5 Dec). Not while held at both ends: there it held back a rope caught on another, which slid off.
    if not s.tethered then
        local most = MAX_NODE_SPEED * h
        local mostSq = most * most
        local fx, fy, fz = s.fvx * h, s.fvy * h, s.fvz * h
        for i = 1, n do
            if w[i] > 0.0 then
                local rx, ry, rz = x[i] - px[i] - fx, y[i] - py[i] - fy, z[i] - pz[i] - fz
                local sq = rx * rx + ry * ry + rz * rz
                if sq > mostSq then
                    local m = most / math.sqrt(sq)
                    x[i], y[i], z[i] = px[i] + fx + rx * m, py[i] + fy + ry * m, pz[i] + fz + rz * m
                end
            end
        end
    end

    s.pending = true
    s.substep = k
end

--- Substeps `from` to `to` of this step (Rope.StepSolve's parts: client/contact.lua runs them one at a time). The nodes
--- read as it starts, unless the solve's arrays are them already (X.Begin read them and nothing has moved them since;
--- between passes ropes against each other move them), and written back as it ends.
function X.Solve(rope, from, to)
    local s = rope.xp
    if not s or not s.cfg then return end
    local cost = WhipCost.start()
    if not s.fresh then readNodes(rope, s) end
    s.fresh = false
    for k = from, math.min(to, s.substeps) do substep(s, k) end
    writeNodes(rope, s)
    s.written = true
    WhipCost.stop('rope: step, solver', cost)
end

--- The end of the solve: speeds back into the nodes (as Verlet's last positions, so collision and classic read them
--- as they always have), then the ground and the walls. One pass over the nodes: each one's speed, a NaN looked for,
--- a taut rope's swing damped, and its last position written.
function X.World(rope, dt)
    local s = rope.xp
    if not s or not s.cfg then return end
    local cost = WhipCost.start()
    -- The nodes as the solve left them: its arrays, unless ropes held apart after the last pass moved them
    if not s.written or Rope.Carrying() then readNodes(rope, s) end
    s.written = false
    local n, h = s.n, s.h
    local x, y, z, px, py, pz, vx, vy, vz = s.x, s.y, s.z, s.px, s.py, s.pz, s.vx, s.vy, s.vz

    -- A TAUT ROPE'S SWING ACROSS ITS LINE (a skipping rope's wave): TAUT_SWING of each node's speed across the line
    -- between the ends, against the line's own speed there, per 1/60 s. Neighbours move almost together in that wave,
    -- so the damping between them hardly touched it: a rope made taut, or held taut by a car shaking at the end of it,
    -- waved up and down for seconds. Only while taut: a slack rope swings, and a rope dragged along is left alone.
    local e1, e2 = s.ends[1], s.ends[2]
    local cut, ux, uy, uz, ax, ay, az, bx, by, bz = 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
    if s.tethered then
        local dx, dy, dz = x[n] - x[1], y[n] - y[1], z[n] - z[1]
        local d = math.sqrt(dx * dx + dy * dy + dz * dz)
        if d > 1e-3 and d >= s.L * TAUT_AT then
            ux, uy, uz = dx / d, dy / d, dz / d
            cut = 1.0 - (1.0 - TAUT_SWING) ^ (dt / REF_DT)
            ax, ay, az = e1.vx, e1.vy, e1.vz
            bx, by, bz = e2.vx - ax, e2.vy - ay, e2.vz - az
        end
    end

    local pending = s.pending
    s.pending = false
    local nodes = rope.nodes
    local fastest = MAX_NODE_SPEED * MAX_NODE_SPEED
    local fvx, fvy, fvz = s.fvx or 0.0, s.fvy or 0.0, s.fvz or 0.0
    -- THE ROPE'S OWN LENGTH, along its nodes (s.path): how far it is really stretched, straight, draped over another
    -- rope, or bent round a post. Its pull (X.Ends) and its links' stiffness (the substeps) are worked out from it.
    local path = 0.0
    for i = 1, n do
        if pending then
            vx[i], vy[i], vz[i] = (x[i] - px[i]) / h, (y[i] - py[i]) / h, (z[i] - pz[i]) / h
        end
        if i > 1 then
            local dx, dy, dz = x[i] - x[i - 1], y[i] - y[i - 1], z[i] - z[i - 1]
            path = path + math.sqrt(dx * dx + dy * dy + dz * dz)
        end
        if x[i] ~= x[i] or y[i] ~= y[i] or z[i] ~= z[i] or vx[i] ~= vx[i] then
            -- Something went wrong (a NaN): laid out afresh between its ends, never left broken
            rope.xp = nil
            Rope.SettleRope(rope)
            WhipCost.stop('rope: step, solver', cost)
            return
        end
        local node = nodes[i]
        if not node.pinned then
            local wx, wy, wz = vx[i], vy[i], vz[i]
            if cut > 0.0 and i > 1 and i < n then
                local f = (i - 1) / (n - 1)
                local rx, ry, rz = wx - (ax + bx * f), wy - (ay + by * f), wz - (az + bz * f)
                local along = rx * ux + ry * uy + rz * uz
                wx = wx - (rx - ux * along) * cut
                wy = wy - (ry - uy * along) * cut
                wz = wz - (rz - uz * along) * cut
            end
            -- No faster than MAX_NODE_SPEED past its ends' speed (the constraints' corrections can add to what the
            -- prediction was capped at)
            local rx, ry, rz = wx - fvx, wy - fvy, wz - fvz
            local sp = rx * rx + ry * ry + rz * rz
            if sp > fastest then
                local m = MAX_NODE_SPEED / math.sqrt(sp)
                wx, wy, wz = fvx + rx * m, fvy + ry * m, fvz + rz * m
            end
            vx[i], vy[i], vz[i] = wx, wy, wz
            node.previousPosition = vector3(x[i] - wx * dt, y[i] - wy * dt, z[i] - wz * dt)
        end
    end
    s.path = path
    WhipCost.stop('rope: step, solver', cost)

    cost = WhipCost.start()
    Rope.ApplyWorldCollision(rope, dt)
    WhipCost.stop('rope: step, ground + walls', cost)
    -- Stepped: its ends wait for X.EndsAll (with every other rope's)
    s.awaiting = true
end

-- THE PULL

--- The pull between the two ends (N) when they are `d` apart and opening at `rate` m/s (closing: below 0): classic's
--- curve, its damper (a quarter of it while opening, at most half the pull again) and its rebound. 0 when slack.
local function pullOver(cfg, d, L, rate, ceiling)
    local past = d - L
    if past <= 0.0 then return 0.0 end
    local spring = math.min(pullAt(cfg, past, L), ceiling)
    if rate < CLOSING then
        -- Springing back it gives back Rebound of its easy stretch's pull and StiffRebound of what is past that (both
        -- within the ceiling), as classic: a rope pulled hard does not throw the car back with it
        local easy = math.min(spring, cfg.ratedPull)
        spring = easy * cfg.rebound + (spring - easy) * cfg.stiffRebound
    end
    local damper = cfg.pullDamping * rate * (rate > 0.0 and OPENING_DAMPING or 1.0)
    return math.max(0.0, math.min(spring + damper, spring * MAX_DAMPING_BOOST))
end
local function pullBetween(s, cfg, d, rate, ceiling) return pullOver(cfg, d, s.L, rate, ceiling) end

--- A point `u` along the rope (a node, and how far on to the next), as x, y, z.
local function pointAlong(nodes, u)
    local k = math.floor(u)
    local p = nodes[k].position
    if k >= #nodes then return p.x, p.y, p.z end
    local q, f = nodes[k + 1].position, u - k
    return p.x + (q.x - p.x) * f, p.y + (q.y - p.y) * f, p.z + (q.z - p.z) * f
end

--- How far the rope runs from `u0` to `u1` along it (u0 < u1), through its nodes.
local function lengthAlong(nodes, u0, u1)
    local x0, y0, z0 = pointAlong(nodes, u0)
    local total = 0.0
    for k = math.floor(u0) + 1, math.floor(u1) do
        local p = nodes[k].position
        local dx, dy, dz = p.x - x0, p.y - y0, p.z - z0
        total = total + math.sqrt(dx * dx + dy * dy + dz * dz)
        x0, y0, z0 = p.x, p.y, p.z
    end
    local x1, y1, z1 = pointAlong(nodes, u1)
    local dx, dy, dz = x1 - x0, y1 - y0, z1 - z0
    return total + math.sqrt(dx * dx + dy * dy + dz * dz)
end

--- The most the ropes on a car or prop may pull it with, all told (N): MaxAcceleration on it, never less than a car's
--- worth, and its own most (classic's ceiling, per thing: a rope between two takes the lower of theirs, as classic's
--- MaxAcceleration on the lighter of the two).
local function capOf(cfg, e)
    local kg = e.mass
    return math.min(cfg.maxAccel * math.max(BASE_KG, kg), (e.isVehicle and VEHICLE_MOST or PROP_MOST) * kg)
end
local PULLED = { x = 0.0, y = 0.0, z = 0.0 }   -- (the way an end is pulled, for Rope.Phys.pullAgainst: no new table)

--- Is `entity` held where it is, against the way `rope` pulls it (dx, dy, dz), by another rope at its hard stop tied to
--- the ground, or to a thing held so in turn, however far down a line? To this rope's hard stop it is then an anchor, as
--- a post. (A tank pulling a car also tied to the ground yanked the car along at its rope's hard stop, a chain, and the
--- rope to the ground stretched for ever, in game 5 Dec. A line of cars held back only by each other is no anchor: it
--- is dragged, as before.) Each thing is looked at once a question (SEEN, stamped), so a ring of ropes ends.
local SEEN, seenStamp = {}, 0
local function heldDown(rope, entity, dx, dy, dz)
    SEEN[entity] = seenStamp
    for _, other in pairs(Rope.System.ropes) do
        local o = other.xp
        -- (at its hard stop: within HELD_AT of its hard stretch, as the backstop's catch-up keeps it right there)
        if other ~= rope and other.simulated ~= false and o and o.tethered and o.path and o.L
            and o.path >= o.L * (1.0 + o.hard * HELD_AT) then
            for k = 1, 2 do
                local w = k == 1 and 'origin' or 'tail'
                local d = other[w .. 'PullDir']
                if other[w .. 'Entity'] == entity and d and d.x * dx + d.y * dy + d.z * dz < -0.5 then
                    local far = k == 1 and 'tail' or 'origin'
                    local farType = other[far .. 'Type']
                    if farType == 'fixed' then return true end
                    local farEntity, fd = other[far .. 'Entity'], other[far .. 'PullDir']
                    if fd and farEntity and SEEN[farEntity] ~= seenStamp
                        and (farType == 'vehicle' or farType == 'object')
                        and heldDown(other, farEntity, fd.x, fd.y, fd.z) then
                        return true
                    end
                end
            end
        end
    end
    return false
end

local function anchored(rope, entity, dx, dy, dz)
    seenStamp = seenStamp + 1
    if seenStamp > 1e9 then
        seenStamp = 1
        SEEN = {}
    end
    return heldDown(rope, entity, dx, dy, dz)
end

--- Two driven cars on one rope (the other end another game's): a strap, nothing given back once they come together
--- faster than Keep.SplitRelease.
local function strapLets(rope, e, ux, uy, uz)
    local K = Rope.EndKey[e.which == 'origin' and 'tail' or 'origin']
    local otherEntity = rope[K.Entity]
    if not (otherEntity and DoesEntityExist(otherEntity) and not Rope.Phys.weMove(otherEntity)
        and (rope[K.Type] == 'vehicle' or rope[K.Type] == 'object')) then
        return true
    end
    local ov, mv = GetEntityVelocity(otherEntity), GetEntityVelocity(e.entity)
    -- (u: from the origin to the tail; the other end's speed toward this one is closing)
    local sign = e.which == 'origin' and 1.0 or -1.0
    local opening = ((ov.x - mv.x) * ux + (ov.y - mv.y) * uy + (ov.z - mv.z) * uz) * sign
    local release = Config.Keep and tonumber(Config.Keep.SplitRelease) or 0.5
    return opening >= -release
end

--- A change in speed (m/s, world axes) handed to a body this game moves: a car pushed as classic pushes it, a prop's
--- speed topped up.
local function give(rope, e, dvx, dvy, dvz)
    if e.isVehicle then
        -- (whole: a car feels half of an impulse, so it is given twice as much: client/physics.lua)
        Rope.Phys.push(rope, e.which, e.entity, true, dvx, dvy, dvz, true)
    else
        local v = GetEntityVelocity(e.entity)
        SetEntityVelocity(e.entity, v.x + dvx, v.y + dvy, v.z + dvz)
    end
end

-- THE ENDS OF EVERY ROPE, TOGETHER (X.EndsAll, once every rope has taken its step). Each rope's pull is settled with
-- the other ropes on the same cars and props, this step's against this step's: the ropes on a thing may move it at most
-- its cap (capOf) all told; past that, those pulling the way it would go are cut back together until they do, and the
-- ropes holding it the other way are left as they are. Then the hard stops, rope by rope, each seeing what those before
-- it did to the same thing, within one BACKSTOP on each thing a step. (Each rope alone, with the others' pulls of the
-- step before: two ropes the other way on one car fed back on each other, and it buzzed between two posts and then
-- crept; three ropes from a tank each counted all of a rope to the ground holding the car back, and tore it free; and
-- the hard stops of many ropes on one car added up to a kick of 290 m/s²; 5 Dec.)

local SETTLE_PASSES = 12   -- at most: a pull cut back on one thing changes what the next one down a line takes
local endsStamp = 0
local BODY, BODY_LIST, BODY_N = {}, {}, 0      -- [entity] = this step's record of what pulls it; the things in order
local LIST, ONE = {}, {}                        -- the ropes this step; (X.Ends: a batch of one)
local tidyAt = 0

--- This step's record of a car or prop with ropes on it.
local function bodyRec(entity)
    local r = BODY[entity]
    if not r then
        r = { s = {}, k = {}, x = {}, y = {}, z = {}, p = {} }
        BODY[entity] = r
    end
    if r.stamp ~= endsStamp then
        r.stamp, r.n = endsStamp, 0
        r.fx, r.fy, r.fz = 0.0, 0.0, 0.0     -- what the ropes pull it with this step (N)
        r.dx, r.dy, r.dz = 0.0, 0.0, 0.0     -- the change in its speed the hard stops gave it this step (m/s)
        BODY_N = BODY_N + 1
        BODY_LIST[BODY_N] = entity
    end
    return r
end

--- A rope on it: its state `s` (false: a rope at rest, pulling `p` as it came to rest), the end `k`, the way it pulls.
local function addTo(r, s, k, p, ux, uy, uz)
    local i = r.n + 1
    r.n = i
    r.s[i], r.k[i], r.p[i], r.x[i], r.y[i], r.z[i] = s, k, p, ux, uy, uz
end

--- How long the rope runs between its ends and how fast that changes, the way each end is pulled, and its spring.
local function measure(rope, s)
    local cfg = s.cfg
    local nodes = rope.nodes
    local e1, e2 = s.ends[1], s.ends[2]

    -- How long the rope runs between its ends: ITS OWN LENGTH along its nodes (s.path, X.World), however it lies,
    -- straight, draped over another rope, or bent round a post. Each end is pulled the way the rope leaves it (a for
    -- the origin, b for the tail: toward its node about PULL_ALONG along), and it opens as fast as each end moves away
    -- from that. (Straight from end to end, a rope draped over another between two cars read as slack, the cars hanging
    -- side by side; measured over where it rested on the other (rope.wrap), it read slack again the moment the cars
    -- crashed into each other and bounced it off for a frame, and they fell through. ux, uy, uz: the straight line,
    -- origin to tail, for the two-games strap.)
    local d, ux, uy, uz, rate = 0.0, 0.0, 0.0, 0.0, 0.0
    local ax, ay, az, bx, by, bz = 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
    if s.tethered then
        local n = s.n
        local dx, dy, dz = e2.tx - e1.tx, e2.ty - e1.ty, e2.tz - e1.tz
        local straight = math.sqrt(dx * dx + dy * dy + dz * dz)
        if straight > 1e-3 then ux, uy, uz = dx / straight, dy / straight, dz / straight end
        d = s.path or straight
        local k = math.max(2, math.min(n - 1, 1 + math.ceil(PULL_ALONG / s.link)))
        local p, q = nodes[k].position, nodes[n + 1 - k].position
        local fx, fy, fz = p.x - e1.tx, p.y - e1.ty, p.z - e1.tz
        local lx, ly, lz = q.x - e2.tx, q.y - e2.ty, q.z - e2.tz
        local fa = math.sqrt(fx * fx + fy * fy + fz * fz)
        local lb = math.sqrt(lx * lx + ly * ly + lz * lz)
        if fa > 1e-3 then ax, ay, az = fx / fa, fy / fa, fz / fa else ax, ay, az = ux, uy, uz end
        if lb > 1e-3 then bx, by, bz = lx / lb, ly / lb, lz / lb else bx, by, bz = -ux, -uy, -uz end
        -- (each end moving away from where it is pulled opens it)
        rate = -(e1.vx * ax + e1.vy * ay + e1.vz * az) - (e2.vx * bx + e2.vy * by + e2.vz * bz)
    end
    s.d, s.rate = d, rate
    s.ux, s.uy, s.uz = ux, uy, uz
    s.ax, s.ay, s.az, s.bx, s.by, s.bz = ax, ay, az, bx, by, bz
    s.hand = e1.role == 'hand' or e2.role == 'hand'
    -- Its spring at this stretch, within a hand's grip: what it would pull with, before the things it pulls cap it
    local raw = (s.tethered and d > s.L) and pullAt(cfg, d - s.L, s.L) or 0.0
    if s.hand then raw = math.min(raw, cfg.grip) end
    s.P1, s.P2, s.scaled1, s.scaled2 = raw, raw, false, false

    -- CAUGHT ON ANOTHER ROPE (rope.wrap, with Carry), resting on it away from both ends, it is held where it rests
    -- (client/contact.lua): each end's side, from the end to where the rope first rests on the other, is a rope of its
    -- own, its own length, stretch, pull and hard stop. (One pull for both, from the whole length, two cars caught over a
    -- rope hung either side of it as on a pulley with no friction: once one sank a little and the other rose, nothing
    -- stopped them, and they hung 2 m apart and more, 5 Dec.)
    s.sides = false
    local w = rope.wrap
    if s.tethered and w and w.firstAlong and w.lastAlong then
        local n = s.n
        local f, l = w.firstAlong, w.lastAlong
        if f >= 2.0 and l <= n - 1.0 and f <= l then
            s.sides = true
            s.d1, s.L1 = lengthAlong(nodes, 1, f), (f - 1.0) * s.link
            s.d2, s.L2 = lengthAlong(nodes, l, n), (n - l) * s.link
            s.rate1 = -(e1.vx * ax + e1.vy * ay + e1.vz * az)
            s.rate2 = -(e2.vx * bx + e2.vy * by + e2.vz * bz)
            local p1 = s.d1 > s.L1 and pullAt(cfg, s.d1 - s.L1, s.L1) or 0.0
            local p2 = s.d2 > s.L2 and pullAt(cfg, s.d2 - s.L2, s.L2) or 0.0
            if e1.role == 'hand' then p1 = math.min(p1, cfg.grip) end
            if e2.role == 'hand' then p2 = math.min(p2, cfg.grip) end
            s.P1, s.P2 = p1, p2
        end
    end
end

--- What rope `s` pulls its end `k` with, as settled so far.
local function pullOn(s, k) return k == 1 and s.P1 or s.P2 end

--- The pulls settled on each thing: the ropes pulling the way it would go cut back together, until all the ropes on it
--- together move it at most its cap (a rope alone between two things: the lower of their caps, classic's ceiling). A
--- rope cut back on one thing pulls the other end as little (one pull for both ends), which can let the next thing
--- down a line take more: over again until nothing changes.
local function settlePulls()
    for _ = 1, SETTLE_PASSES do
        local changed = false
        for b = 1, BODY_N do
            local r = BODY[BODY_LIST[b]]
            local fx, fy, fz = 0.0, 0.0, 0.0
            for i = 1, r.n do
                local s = r.s[i]
                local p = s and pullOn(s, r.k[i]) or r.p[i]
                fx, fy, fz = fx + r.x[i] * p, fy + r.y[i] * p, fz + r.z[i] * p
            end
            local f = math.sqrt(fx * fx + fy * fy + fz * fz)
            if f > r.cap * 1.0001 then
                local nx, ny, nz = fx / f, fy / f, fz / f
                -- A: what the ropes that can be cut back pull it on with; B: the rest (holding it back, or at rest)
                local A, B = 0.0, 0.0
                for i = 1, r.n do
                    local s = r.s[i]
                    local c = (r.x[i] * nx + r.y[i] * ny + r.z[i] * nz) * (s and pullOn(s, r.k[i]) or r.p[i])
                    if s and c > 0.0 then A = A + c else B = B + c end
                end
                if A > 0.0 then
                    local k = math.max(0.0, (r.cap - B) / A)
                    if k < 0.9999 then
                        for i = 1, r.n do
                            local s = r.s[i]
                            if s and r.x[i] * nx + r.y[i] * ny + r.z[i] * nz > 0.0 then
                                -- (one pull for both ends; a rope caught on another, each side its own)
                                if s.sides then
                                    if r.k[i] == 1 then s.P1, s.scaled1 = s.P1 * k, true
                                    else s.P2, s.scaled2 = s.P2 * k, true end
                                else
                                    local p = s.P1 * k
                                    s.P1, s.P2, s.scaled1, s.scaled2 = p, p, true, true
                                end
                                changed = true
                            end
                        end
                    end
                end
            end
        end
        if not changed then return end
    end
end

--- One side's pull, of a rope caught on another (its side from end `e`, `dk` long, `Lk` its length, opening at `rk`):
--- as settled on the thing at its end (`P`, cut back or not), within a hand's grip.
local function sidePull(cfg, e, P, scaled, dk, Lk, rk)
    local c = P
    if not scaled then c = e.rec and math.max(P, e.rec.cap) or math.huge end
    if e.role == 'hand' then c = math.min(c, cfg.grip) end
    local p = dk > 1e-3 and pullOver(cfg, dk, Lk, rk, c) or 0.0
    return math.min(p, c)
end

--- One rope's pull, as settled, handed to each car or prop this game moves; every end's tension; a hand's grip.
local function pullEnds(rope, s, dt)
    local cfg = s.cfg
    local e1, e2 = s.ends[1], s.ends[2]
    local d, rate, hand = s.d, s.rate, s.hand
    local ux, uy, uz = s.ux, s.uy, s.uz
    local ax, ay, az, bx, by, bz = s.ax, s.ay, s.az, s.bx, s.by, s.bz
    -- ONE PULL FOR BOTH ENDS (a rope pulls each end as hard), within its ceiling: as settled on the things it pulls; a
    -- rope nothing cut back may pull up to the lower of their caps (its damper too), and a hand within its grip. (Each
    -- end with its own ceiling, a car stuck at full throttle let the truck at the other end take 122 kN while the car
    -- felt 30 kN, and the rope flung the car back.)
    local ceiling = s.P1
    if not s.scaled1 then
        local lowest = math.huge
        if e1.rec then lowest = math.min(lowest, e1.rec.cap) end
        if e2.rec then lowest = math.min(lowest, e2.rec.cap) end
        ceiling = lowest < math.huge and math.max(ceiling, lowest) or math.huge
    end
    if hand then ceiling = math.min(ceiling, cfg.grip) end
    s.ceiling = ceiling
    local pull = d > 1e-3 and pullBetween(s, cfg, d, rate, ceiling) or 0.0
    -- (A hand holds at its grip, or past the rope's hard stretch whatever it pulls: a player 30 m away from the car at
    -- the other end, the rope closing as the car crept toward them, never let go, 5 Dec)
    local atGrip = hand and (pull >= cfg.grip * 0.97 or d > s.L * (1.0 + s.hard))
    if pull > ceiling then pull = ceiling end
    -- Caught on another rope: each side its own pull, within its own ceiling (as settled on the thing at its end)
    local pull1, pull2 = pull, pull
    if s.sides then
        pull1 = sidePull(cfg, e1, s.P1, s.scaled1, s.d1, s.L1, s.rate1)
        pull2 = sidePull(cfg, e2, s.P2, s.scaled2, s.d2, s.L2, s.rate2)
        pull = math.max(pull1, pull2)
        atGrip = (e1.role == 'hand' and (pull1 >= cfg.grip * 0.97 or s.d1 > s.L1 * (1.0 + s.hard)))
            or (e2.role == 'hand' and (pull2 >= cfg.grip * 0.97 or s.d2 > s.L2 * (1.0 + s.hard)))
    end
    s.pull = pull

    -- Each end: the pull on it (toward the other end), handed over to a body; its tension, the greater of that and
    -- the load the solve found through it (the rope's weight, a hanging player)
    local most = 0.0
    for k = 1, 2 do
        local e = s.ends[k]
        local which = e.which
        local K = Rope.EndKey[which]
        -- the way this end is pulled (toward the other end, or toward where the rope rests)
        local px, py, pz
        if k == 1 then px, py, pz = ax, ay, az else px, py, pz = bx, by, bz end
        local mine = 0.0
        local onThis = k == 1 and pull1 or pull2
        if e.role == 'body' then
            mine = onThis
            if mine >= cfg.minPull and Rope.Phys.weMove(e.entity) and strapLets(rope, e, ux, uy, uz) then
                local dv = mine / e.mass * dt
                give(rope, e, px * dv, py * dv, pz * dv)
                local r = e.rec
                r.fx, r.fy, r.fz = r.fx + px * mine, r.fy + py * mine, r.fz + pz * mine
            else
                mine = 0.0
            end
        elseif e.role == 'hand' then
            -- (A hand: the pull it holds against, for its grip. A post: what the solve put through it, below: its own
            -- length along its nodes is a little past its length hanging under its own weight, and the curve's pull
            -- there is no load the posts carry.)
            mine = onThis
        end
        local tx, ty, tz = e.jx / dt, e.jy / dt, e.jz / dt
        if mine * mine > tx * tx + ty * ty + tz * tz then
            tx, ty, tz = px * mine, py * mine, pz * mine
        end
        local tension = e.role == 'loose' and 0.0 or math.sqrt(tx * tx + ty * ty + tz * tz)
        rope[K.Tension] = tension
        -- What a car or prop is pulled with (other ropes on it read it; a rope pulling nothing may rest)
        rope[K.PullN] = e.role == 'body' and mine or 0.0
        e.given = e.role == 'body' and mine or 0.0
        -- Which way the rope pulls this end (all it carries, the pull and the rope's own load)
        if tension > 1e-3 then rope[K.PullDir] = vector3(tx / tension, ty / tension, tz / tension) end
        if tension > most then most = tension end
        -- The hand at its grip, for how long (client/drag.lua lets go or drags past a moment of it)
        local gripKey = K.GripFor
        if e.role == 'hand' and atGrip then
            rope[gripKey] = (rope[gripKey] or 0.0) + dt
        else
            rope[gripKey] = 0.0
        end
    end

    s.most = most
end

--- How fast a rope `past` metres past its hard stretch closes back (m/s): HARD_CATCH of it a second, at most
--- HARD_CATCH_MAX, once a frame (per side `which`, caught on another rope). Its ends' speeds are read where GTA has them,
--- once a frame: asked in each of a frame's steps (four at 15 fps), it drew back four times over and flung a towed car.
local function catchOf(s, past, which)
    local frame = Rope.Frame or 0
    local key = which == 'tail' and 'caughtTail' or (which == 'origin' and 'caughtOrigin' or 'caught')
    if s[key] == frame then return 0.0 end
    s[key] = frame
    return math.min(past * HARD_CATCH, HARD_CATCH_MAX)
end

--- One side's hard stop, of a rope caught on another: its side from body end `e` (`dk` long, `Lk` its length, opening
--- at `rk`, pulled the way px, py, pz) against where it rests, as against a post. Answers its force (N).
local function sideStop(rope, s, e, dk, Lk, rk, px, py, pz, dt)
    local hardAt = Lk * (1.0 + s.hard)
    if e.role ~= 'body' or dk <= hardAt then return 0.0 end
    local cfg, r = s.cfg, e.rec
    local open = rk - (r.dx * px + r.dy * py + r.dz * pz)
    PULLED.x, PULLED.y, PULLED.z = px, py, pz
    local against = Rope.Phys.pullAgainst(rope, e.entity, PULLED)
    local away = -(r.fx * px + r.fy * py + r.fz * pz)
    if away > 0.0 then open = open + away * dt / e.mass end
    if not anchored(rope, e.entity, px, py, pz) then open = open + catchOf(s, dk - hardAt, e.which) end
    if open <= 0.0 then return 0.0 end
    local room = BACKSTOP * dt - math.sqrt(r.dx * r.dx + r.dy * r.dy + r.dz * r.dz)
    local j = math.min(open, math.max(0.0, room)) * e.mass
    local most2 = BACKSTOP_SHARE * cfg.maxAccel * math.max(BASE_KG, e.mass) + against
    j = math.min(j, math.max(0.0, most2 - e.given) * dt)
    if j <= 0.0 then return 0.0 end
    local dv = j / e.mass
    if Rope.Phys.weMove(e.entity) then give(rope, e, px * dv, py * dv, pz * dv) end
    r.dx, r.dy, r.dz = r.dx + px * dv, r.dy + py * dv, r.dz + pz * dv
    return j / dt
end

--- THE BACKSTOP: past its hard stretch the speed the ends open at is taken out of the two, by what each weighs (a
--- still one holds, the moving one takes it all), at most BACKSTOP from each thing a step, all the ropes on it told:
--- a hard stop that is felt, never a kick. Only what this game moves is moved.
local function backstop(rope, s, dt)
    local cfg = s.cfg
    local e1, e2 = s.ends[1], s.ends[2]
    local d, rate, hand = s.d, s.rate, s.hand
    local ax, ay, az, bx, by, bz = s.ax, s.ay, s.az, s.bx, s.by, s.bz
    s.stop = 0.0
    if s.sides then
        -- (caught on another rope: each side its own hard stop, against where it rests)
        s.stop = math.max(sideStop(rope, s, e1, s.d1, s.L1, s.rate1, ax, ay, az, dt),
            sideStop(rope, s, e2, s.d2, s.L2, s.rate2, bx, by, bz, dt))
        return
    end
    local hardAt = s.L * (1.0 + s.hard)
    if not s.tethered or d <= hardAt then return end
    local w1 = e1.role == 'body' and 1.0 / e1.mass or 0.0
    local w2 = e2.role == 'body' and 1.0 / e2.mass or 0.0
    -- (A still end holds; the one that moves takes it all. So does one another rope at its hard stop holds to the
    -- ground (anchored): a car tied back to a post is no chain to drag, and the tank pulling it is stopped. An end
    -- other ropes merely hold back is yanked as any: at its hard stop the rope is a chain, and drags what it is
    -- tied to, which drags what is tied to that. Held, as classic holds it, a tank towing 8 cars in a line was
    -- stopped at the first rope's hard stop and the line stalled, 4 Dec.)
    -- (Held to the ground outranks still: a tank crawling against such a car reads as still, and shared by
    -- weight the car took the hard stop and was yanked on, 5 Dec.)
    local fix1, fix2 = 0, 0
    if w1 > 0.0 and w2 > 0.0 then
        fix1 = anchored(rope, e1.entity, ax, ay, az) and 2 or e1.still and 1 or 0
        fix2 = anchored(rope, e2.entity, bx, by, bz) and 2 or e2.still and 1 or 0
        if fix1 ~= fix2 then
            if fix1 > fix2 then w1 = 0.0 else w2 = 0.0 end
        end
    end
    if w1 + w2 <= 0.0 then return end
    local r1, r2 = w1 > 0.0 and e1.rec or nil, w2 > 0.0 and e2.rec or nil
    -- How fast they open: as they moved, less what the hard stops before this one gave the same things this step
    local open = rate
    if r1 then open = open - (r1.dx * ax + r1.dy * ay + r1.dz * az) end
    if r2 then open = open - (r2.dx * bx + r2.dy * by + r2.dz * bz) end
    -- What is past its hard stretch closes back at HARD_CATCH a second (at most HARD_CATCH_MAX): a driver held there at
    -- full throttle stays there rather than creep on a frame's worth of its engine every frame (a tank against a car
    -- tied to the ground crept 5 cm/s, its rope stretching for ever), and a rope pulled long between two moving things
    -- comes back (a car swinging under a helicopter that stopped dead stayed 110-160% long for seconds); 5 Dec.
    local catch = catchOf(s, d - hardAt)
    local against = 0.0
    if not hand and (w1 > 0.0) ~= (w2 > 0.0) then
        -- Against an anchor (one thing to slow): the speed all the ropes' pulls on it this step will open it by, past
        -- what this rope pulls it back with, is taken out too, so it holds rather than lets it creep a step's worth every
        -- step (a car held to the ground while a tank pulled it crept on at 0.15 m/s, the tank with it, 5 Dec)
        local e, r = e1, r1
        PULLED.x, PULLED.y, PULLED.z = ax, ay, az
        if w2 > 0.0 then e, r, PULLED.x, PULLED.y, PULLED.z = e2, r2, bx, by, bz end
        against = Rope.Phys.pullAgainst(rope, e.entity, PULLED)
        local away = -(r.fx * PULLED.x + r.fy * PULLED.y + r.fz * PULLED.z)
        if away > 0.0 then open = open + away * dt / e.mass end
        -- (no drawing back against another hard stop holding it to the ground the other way: a car between two posts
        -- was pulled to and fro by the two)
        if not anchored(rope, e.entity, PULLED.x, PULLED.y, PULLED.z) then open = open + catch end
    elseif not hand and fix1 == 0 and fix2 == 0 then
        open = open + catch
    end
    if open <= 0.0 then return end
    -- No thing takes more than BACKSTOP (m/s²) from the hard stops on it, all told: a car's worth on a car, a tank's on a
    -- tank (capped as a car's force, a tank drove on and the rope stretched for ever, 4 Dec; each rope its own, twenty
    -- ropes on one car kicked it with 290 m/s², 5 Dec)
    local room = BACKSTOP * dt
    local j = open / (w1 + w2)
    if r1 then j = math.min(j, math.max(0.0, room - math.sqrt(r1.dx * r1.dx + r1.dy * r1.dy + r1.dz * r1.dz)) / w1) end
    if r2 then j = math.min(j, math.max(0.0, room - math.sqrt(r2.dx * r2.dx + r2.dy * r2.dy + r2.dz * r2.dz)) / w2) end
    -- With the pull above, never more than half as much again as the rope's ceiling (both ends free), or as the ceiling
    -- of the one thing it slows (the other still: a car on a parked truck is stopped as hard as it could pull, a tank
    -- as a tank): a hard stop felt, never a kick. A hand holds no harder than its grip. Against an anchor, other ropes
    -- pulling the thing the other way add to it (the ceiling limits NET acceleration): a rope tied to the ground holds
    -- a car however hard a tank pulls it away (capped at a car's own, the tank's rope out-pulled it and the rope to the
    -- ground stretched for ever, 5 Dec).
    local most2
    if hand then
        most2 = cfg.grip
    elseif w1 > 0.0 and w2 > 0.0 then
        most2 = BACKSTOP_SHARE * s.ceiling
    else
        most2 = BACKSTOP_SHARE * cfg.maxAccel * math.max(BASE_KG, w1 > 0.0 and e1.mass or e2.mass) + against
    end
    j = math.min(j, math.max(0.0, most2 - math.max(e1.given, e2.given)) * dt)
    if j <= 0.0 then return end
    if r1 then
        local dv = j * w1
        if Rope.Phys.weMove(e1.entity) then give(rope, e1, ax * dv, ay * dv, az * dv) end
        r1.dx, r1.dy, r1.dz = r1.dx + ax * dv, r1.dy + ay * dv, r1.dz + az * dv
    end
    if r2 then
        local dv = j * w2
        if Rope.Phys.weMove(e2.entity) then give(rope, e2, bx * dv, by * dv, bz * dv) end
        r2.dx, r2.dy, r2.dz = r2.dx + bx * dv, r2.dy + by * dv, r2.dz + bz * dv
    end
    s.stop = j / dt
    rope.debugLimitDv = j * (w1 + w2)
end

--- The rope's ends back on what holds them, and a rope pulled past its strength snapped.
local function finishEnds(rope, s)
    local cfg = s.cfg
    local nodes = rope.nodes
    -- Back on what holds them (drawn there, and where the next step starts them)
    for _, e in ipairs(s.ends) do
        if e.role ~= 'loose' then
            local a = Rope.Phys.anchorThisFrame(rope, e.which)
            if a then
                local node = nodes[e.idx]
                node.position, node.previousPosition = a, a
            end
        end
    end
    -- What goes through it: its tension, or its pull and its hard stop together (the hard stop counted, so a tank held
    -- by it snaps a rope that breaks: since the hard stop held a tank, it never did, 5 Dec)
    local most = math.max(s.most or 0.0, (s.pull or 0.0) + (s.stop or 0.0))
    rope.debugTension = most
    rope.debugStrain = s.strain

    -- Pulled past its strength: it snaps at the end this game is pulling with (Config.Xpbd.Breaking)
    if cfg.breaking and most > cfg.breakAt and not rope.snapSent then
        for _, e in ipairs(s.ends) do
            local entity = rope[e.which .. 'Entity']
            local t = rope[e.which .. 'Type']
            if (t == 'vehicle' or t == 'object') and entity and DoesEntityExist(entity) and Rope.Phys.weMove(entity) then
                rope.snapSent = true
                X.Snap(rope, e.which)
                break
            end
        end
    end
end

--- The ends of every rope in `ropes` (keyed or a list) that has taken this step (X.Begin to X.World), together: their
--- pulls settled on the things they share, handed over, then their hard stops (see THE ENDS OF EVERY ROPE above).
function X.EndsAll(ropes, dt)
    local cost = WhipCost.start()
    endsStamp = endsStamp + 1
    BODY_N = 0
    local count = 0
    for _, rope in pairs(ropes) do
        local s = rope.xp
        if s and s.cfg and s.awaiting then
            s.awaiting = false
            count = count + 1
            LIST[count] = rope
            rope.xpEnds = endsStamp
            measure(rope, s)
            for k = 1, 2 do
                local e = s.ends[k]
                if e.role == 'body' then
                    local r = bodyRec(e.entity)
                    r.cap = capOf(s.cfg, e)
                    if k == 1 then addTo(r, s, 1, 0.0, s.ax, s.ay, s.az) else addTo(r, s, 2, 0.0, s.bx, s.by, s.bz) end
                    e.rec = r
                else
                    e.rec = nil
                end
            end
        end
    end
    for i = count + 1, #LIST do LIST[i] = nil end
    if count == 0 then
        WhipCost.stop('rope: step, ends + pull', cost)
        return
    end
    -- Ropes at rest on the same things (not stepping): what they pulled with as they came to rest
    for _, rope in pairs(Rope.System.ropes) do
        if rope.xpEnds ~= endsStamp and rope.simulated ~= false then
            for k = 1, 2 do
                local K = Rope.EndKey[k == 1 and 'origin' or 'tail']
                local entity = rope[K.Entity]
                local r = entity and BODY[entity]
                local p, dir = rope[K.PullN], rope[K.PullDir]
                if r and r.stamp == endsStamp and p and p > 0.0 and dir then addTo(r, false, k, p, dir.x, dir.y, dir.z) end
            end
        end
    end
    settlePulls()
    for i = 1, count do
        local rope = LIST[i]
        pullEnds(rope, rope.xp, dt)
    end
    for i = 1, count do
        local rope = LIST[i]
        backstop(rope, rope.xp, dt)
    end
    WhipCost.stop('rope: step, ends + pull', cost)
    for i = 1, count do
        local rope = LIST[i]
        finishEnds(rope, rope.xp)
    end
    -- (now and then, the things no rope pulls any more forgotten)
    tidyAt = tidyAt + 1
    if tidyAt >= 600 then
        tidyAt = 0
        for entity, r in pairs(BODY) do
            if endsStamp - (r.stamp or 0) > 600 then BODY[entity] = nil end
        end
    end
end

--- One rope's ends (a rope stepped on its own: Rope.UpdateRopePhysics). The game's loop steps them all, then X.EndsAll.
function X.Ends(rope, dt)
    ONE[1] = rope
    X.EndsAll(ONE, dt)
    ONE[1] = nil
end

--- The rope snaps at `which`: that end comes loose on this game now, and the server is told (it lets it go
--- everywhere, server/main.lua onSnap).
function X.Snap(rope, which)
    Rope.ApplyEnd(rope, which, { type = 'free' })
    Rope.Util.Notify('The rope snapped', 'error')
    TriggerServerEvent('whip_rope:snap', rope.serverRopeId, which)
end

--- For /ropedebug and the exports: the rope's state in plain numbers.
function X.Reading(rope)
    local s = rope.xp
    return {
        originN = rope.originTension or 0.0,
        tailN = rope.tailTension or 0.0,
        strain = s and s.strain or 0.0,
        substeps = s and s.substeps or settings().substeps,
    }
end
