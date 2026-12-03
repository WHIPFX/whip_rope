--[[
    whip_rope — THE XPBD ROPE (Config.Physics.Solver = 'xpbd'; docs/xpbd.md)

    The rope and what it is tied to, solved together with real masses by extended position-based dynamics: each
    step is cut into Xpbd.Substeps, and in each every constraint is met once, each with its own compliance (1 /
    stiffness). The force a constraint needed is its Lagrange multiplier over the substep squared, in newtons: that is
    the rope's tension, its pull on a car, its snap, its grip on a hand. Nothing below is a tuned stand-in for a force.

    Shared with classic: the node format (position, previousPosition, pinned), so ropes switch engine in place; where
    the ends are (Rope.AnchorThisFrame); who moves what (the network owner); collision; ropes against each other; sync.

    THE ENDS, in the solve:
      a BODY   a car or prop this game moves: a node with the thing's mass, starting at its tie point with its own
               speed. GTA keeps its gravity, wheels and brakes, so the solve gives it none. Its change in speed over the
               step is the rope's pull, handed to GTA after the step (Rope.Phys.push, as classic hands its pull).
      FIXED    a spot, a frozen or wedged prop, a car another game moves (where it is by now): no mass to the solve,
               moved smoothly from where it was to where it is.
      a HAND   fixed, but it pulls with at most Xpbd.Grip: past that the rope runs on (and the hold loop lets go or
               drags the player, client/drag.lua).

    THE PULL FOR A STRETCH is classic's (Rope.ElasticPull × Coupling.BaseMass, at their defaults): RatedPull at Stretch of
    its length, in a straight line up to there, then StiffPull more for every metre past it. The constraints are as
    stiff as that curve is at the rope's present stretch (its secant: pull over stretch), so the same stretch pulls
    with the same force in both engines.

    THE CONSTRAINTS, every substep:
      links    each link resists stretching with the rope's compliance (link length / EA, EA from the curve above)
               and squashing only a little (a rope, not a rod). While the rope is taut its links take its present
               stretch as their length, so the tether below carries the load between the ends;
      bend     (Xpbd.Bend > 0) a pair of links resists folding, for a stiff cable or a hose;
      reach    no node is further from a fixed end than the rope between them at its hard stretch;
      tether   between two held ends: elastic past the rope's length (the whole rope's compliance), and rigid past
               its hard stretch (Xpbd.HardStretch, or a resource's opts.maxStretch: the backstop and the hard length
               in one). It carries a heavy pull straight between two bodies, which a chain of light nodes cannot.
      Damping: Xpbd.Damping of the speed along each stretched link (the rope's own wobble), and a damper of
               Xpbd.PullDamping newtons for each m/s between the two ends (classic's), so a stretch's bounce dies.
      A body is handed its pull only once the rope pulls with MinPull or more (classic's floor).
]]

Rope.Xpbd = {}
local X = Rope.Xpbd
local REF_DT = Rope.Const.REF_DT
local SQUASH = 0.3            -- the share of a squash met each substep (a rope, not a rod)
local MAX_NODE_SPEED = 40.0   -- m/s: no node is faster (a snap-back of a hard-pulled rope stays on screen)
local MIN_BODY_KG = 50.0      -- the lightest a body counts as (classic's floor too)
local OPENING_DAMPING = 0.25  -- the share of PullDamping while the ends open (classic's Coupling.YankAbsorb)

local function num(v, d)
    v = tonumber(v)
    if v == nil or v ~= v then return d end
    return v
end

--- Is the XPBD engine the one in use?
function X.On()
    return Config.Physics ~= nil and Config.Physics.Solver == 'xpbd'
end

--- The settings, read each step (the settings page changes them live), with their defaults.
local function settings()
    local c = Config.Xpbd or {}
    return {
        substeps = math.floor(math.max(1, math.min(64, num(c.Substeps, 8)))),
        ropeMass = math.max(0.05, num(c.RopeMass, 1.5)),
        stretch = math.max(0.001, num(c.Stretch, 0.15)),
        ratedPull = math.max(100.0, num(c.RatedPull, 7500.0)),
        stiffPull = math.max(0.0, num(c.StiffPull, 36000.0)),
        minPull = math.max(0.0, num(c.MinPull, 75.0)),
        hard = math.max(0.0, num(c.HardStretch, 0.35)),
        damping = math.max(0.0, math.min(1.0, num(c.Damping, 0.3))),
        pullDamping = math.max(0.0, num(c.PullDamping, 1050.0)),
        rebound = math.max(0.05, math.min(1.0, num(c.Rebound, 0.6))),
        bend = math.max(0.0, math.min(1.0, num(c.Bend, 0.0))),
        hangMass = math.max(1.0, num(c.HangMass, 80.0)),
        grip = math.max(10.0, num(c.Grip, 3000.0)),
        maxAccel = math.max(1.0, num(c.MaxAcceleration, 80.0)),
        breaking = c.Breaking == true,
        breakAt = math.max(1000.0, num(c.BreakAt, 120000.0)),
    }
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

--- How many substeps a step is cut into (client/contact.lua runs them one at a time with Carry on).
function X.Passes() return settings().substeps end

-- The per-rope solve state: rope.xp. Scalar arrays (positions, last positions, speeds, inverse masses) so the inner
-- loops never build a vector; written back to the nodes after every substep, since ropes against each other
-- (client/contact.lua) move nodes between them.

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
    if not id then return nil end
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
    local endType = rope[which .. 'Type']
    local stateKey, graceKey = which .. 'XpCoupleType', which .. 'XpGraceUntil'
    if rope[stateKey] ~= endType then
        rope[stateKey] = endType
        rope[graceKey] = now + num(Config.Coupling and Config.Coupling.AttachGraceMs, 400)
    end
    return now >= (rope.originXpGraceUntil or 0) and now >= (rope.tailXpGraceUntil or 0)
end

--- How one end takes part in this step: e.role = 'loose' | 'body' | 'fixed' | 'hand', with where it starts, where it
--- is going (fixed), its speed and inverse mass (body).
local function setupEnd(rope, s, k, which, dt, now)
    local P = Rope.Phys
    local e = s.ends[k]
    local idx = k == 1 and 1 or s.n
    local node = rope.nodes[idx]
    e.which, e.idx, e.entity, e.isVehicle = which, idx, nil, false
    e.jx, e.jy, e.jz = 0.0, 0.0, 0.0
    local anchor = P.anchorThisFrame(rope, which)
    if not anchor then
        e.role = 'loose'
        node.pinned = false
        return
    end
    node.pinned = true
    node.ground = nil
    local endType = rope[which .. 'Type']
    local cpl = Config.Coupling or {}
    local entity, mass, isVehicle = P.bodyOf(rope, which)
    if entity then P.trackStill(rope, which, anchor) end
    local other = which == 'origin' and 'tail' or 'origin'

    -- A body: this game moves it and the rope may pull it (tied long enough). A wedged one stays a body: GTA keeps it
    -- where it is however the rope pulls, and the rope stays as stretched as that leaves it.
    local body = entity ~= nil and cpl.Enabled ~= false and P.weMove(entity) and settled(rope, which, now)
    -- A car driven away from a rope with a hard length whose other end is an anchor (a pump on its island) is never
    -- held: the pump's own watch tears it away at its stretch (as classic)
    local otherAt = P.anchorThisFrame(rope, other)
    if body and isVehicle and otherAt and rope.opts and rope.opts.maxStretch and not P.bodyOf(rope, other) then
        local away = anchor - otherAt
        local d = #away
        if d > 0.01 and P.drivenAway(rope, which, away / d) then body = false end
    end

    if body then
        ---@cast mass -nil
        local v = GetEntityVelocity(entity)
        -- A frame split into several steps: GTA has not moved the thing since the frame began, so it starts where it
        -- will be by now, at the speed the steps before have handed it
        local f = e.frame == Rope.Frame and e or nil
        local dvx, dvy, dvz = f and e.fdx or 0.0, f and e.fdy or 0.0, f and e.fdz or 0.0
        local elapsed = f and e.ft or 0.0
        if not f then e.frame, e.fdx, e.fdy, e.fdz, e.ft = Rope.Frame, 0.0, 0.0, 0.0, 0.0 end
        local vx, vy, vz = v.x + dvx, v.y + dvy, v.z + dvz
        e.role, e.entity, e.isVehicle = 'body', entity, isVehicle
        e.w = 1.0 / math.max(mass, MIN_BODY_KG)
        e.sx, e.sy, e.sz = anchor.x + vx * elapsed, anchor.y + vy * elapsed, anchor.z + vz * elapsed
        e.vx, e.vy, e.vz = vx, vy, vz
        e.ft = elapsed + dt
        return
    end

    -- Fixed: where it is now (another game's thing: where it is by now; X.Begin then puts it on the line the two games
    -- share)
    local target = anchor
    e.otherGame = false
    if entity and not P.weMove(entity) then
        target = P.pullPoint(rope, which, anchor)
        e.otherGame = true
    end
    local from = node.position
    -- Far from where it was (just tied, a teleport): straight there, no sweep
    if #(target - from) > 2.0 then from = target end
    e.role = endType == 'held' and 'hand' or 'fixed'
    e.w = 0.0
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
    local now = GetGameTimer()
    local n = s.n
    s.dt, s.cfg = dt, cfg
    s.h = dt / cfg.substeps
    s.pending = false

    -- People walking through it and explosions push the nodes (their push becomes speed below)
    local cost = WhipCost.start()
    Rope.ApplyPlayerInteraction(rope, dt)
    Rope.ApplyExplosionInteraction(rope, dt)
    WhipCost.stop('rope: step, people + explosions', cost)

    cost = WhipCost.start()
    setupEnd(rope, s, 1, 'origin', dt, now)
    setupEnd(rope, s, 2, 'tail', dt, now)

    -- Masses: the rope's own weight per node, a hanging player on theirs; the ends as set up above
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
        local sp = math.sqrt(ux * ux + uy * uy + uz * uz)
        if sp ~= sp then ux, uy, uz, sp = 0.0, 0.0, 0.0, 0.0 end
        if sp > MAX_NODE_SPEED then
            local k = MAX_NODE_SPEED / sp
            ux, uy, uz = ux * k, uy * k, uz * k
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
            w[i] = e.w
        end
    end

    -- Two games: this game's body at one end, the other game's thing at the other. Both games pull along the line
    -- halfway between what each sees (classic's sharedSpan), so the far end is put on that line.
    local e1, e2 = s.ends[1], s.ends[2]
    for k = 1, 2 do
        local mine, theirs = s.ends[k], s.ends[3 - k]
        if mine.role == 'body' and theirs.otherGame and theirs.role == 'fixed' then
            local span = vector3(theirs.tx - mine.sx, theirs.ty - mine.sy, theirs.tz - mine.sz)
            local sharedSpanNow = Rope.Phys.sharedSpan(rope, mine.which, span, dt)
            theirs.tx, theirs.ty, theirs.tz = mine.sx + sharedSpanNow.x, mine.sy + sharedSpanNow.y, mine.sz + sharedSpanNow.z
        end
    end

    -- How stretched it is between two held ends: the links take that as their length this step, and the tether
    -- carries the pull (see the header)
    local L = (n - 1) * link
    s.L, s.link = L, link
    s.hard = (rope.opts and tonumber(rope.opts.maxStretch)) or cfg.hard
    s.tethered = e1.role ~= 'loose' and e2.role ~= 'loose'
    local past = 0.0
    if s.tethered then
        local dx, dy, dz = x[n] - x[1], y[n] - y[1], z[n] - z[1]
        local d = math.sqrt(dx * dx + dy * dy + dz * dz)
        s.strain = math.max(0.0, math.min(s.hard, d / L - 1.0))
        past = math.max(0.0, d - L)
    else
        -- Let go: the stretch it had comes back out of the links over the next steps (its snap-back)
        s.strain = 0.0
    end
    -- EA: the force (N) that would stretch it by all its length, as stiff as the pull curve is at this stretch; a
    -- link's compliance is its length over EA
    s.EA = stiffnessAt(cfg, past, L)
    -- The force a hand may carry, as a cap on a substep's multiplier
    s.gripCap = cfg.grip * s.h * s.h
    s.substep = 0
    -- The ends where this step starts them (a body at its tie point): the first substep reads the nodes
    writeNodes(rope, s)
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
--- and pushes alike: the sum is what really went through the end (pulls counted alone read high when few substeps
--- leave the end link going slack and taut by turns).
local function onEnd(e, dl, ux, uy, uz, toward, h)
    -- dl < 0 pulls the end toward the rope (`toward` the other node: +1 when the end is the constraint's first node)
    if dl == 0.0 then return end
    local m = -dl / h * toward
    e.jx, e.jy, e.jz = e.jx + ux * m, e.jy + uy * m, e.jz + uz * m
end

--- One substep (k of the step's s.cfg.substeps).
local function substep(rope, s, k)
    local cfg, h, n = s.cfg, s.h, s.n
    local x, y, z, px, py, pz, vx, vy, vz, w = s.x, s.y, s.z, s.px, s.py, s.pz, s.vx, s.vy, s.vz, s.w
    local e1, e2 = s.ends[1], s.ends[2]

    -- Where the last substep left it (ropes against each other may have moved nodes since): its speed from that
    readNodes(rope, s)
    if s.pending then
        for i = 1, n do
            vx[i], vy[i], vz[i] = (x[i] - px[i]) / h, (y[i] - py[i]) / h, (z[i] - pz[i]) / h
        end
    end

    -- Gravity on the rope (never on a body: GTA gives it its own), the air's damping, and on by its speed
    local g = Config.Physics.Gravity
    local gx, gy, gz = g.x * h, g.y * h, g.z * h
    local keep = (Config.Physics.Damping or 0.99) ^ (h / REF_DT)
    for i = 1, n do
        px[i], py[i], pz[i] = x[i], y[i], z[i]
        if w[i] > 0.0 and not ((i == 1 and e1.role == 'body') or (i == n and e2.role == 'body')) then
            local ux, uy, uz = (vx[i] + gx) * keep, (vy[i] + gy) * keep, (vz[i] + gz) * keep
            local sp = ux * ux + uy * uy + uz * uz
            if sp > MAX_NODE_SPEED * MAX_NODE_SPEED then
                local m = MAX_NODE_SPEED / math.sqrt(sp)
                ux, uy, uz = ux * m, uy * m, uz * m
            end
            vx[i], vy[i], vz[i] = ux, uy, uz
        end
        if w[i] > 0.0 then
            x[i], y[i], z[i] = x[i] + vx[i] * h, y[i] + vy[i] * h, z[i] + vz[i] * h
        end
    end
    -- Fixed ends and hands: along the way from where they were to where they are
    local t = k / cfg.substeps
    for _, e in ipairs(s.ends) do
        if e.role == 'fixed' or e.role == 'hand' then
            local i = e.idx
            x[i], y[i], z[i] = e.sx + (e.tx - e.sx) * t, e.sy + (e.ty - e.sy) * t, e.sz + (e.tz - e.sz) * t
        end
    end

    -- A hand's grip this substep: one budget for every constraint on it
    for _, e in ipairs(s.ends) do
        if e.role == 'hand' then
            e.grip = e.grip or {}
            e.grip.left = s.gripCap
        else
            e.grip = nil
        end
    end
    local grip1, grip2 = e1.grip, e2.grip

    -- How stretched it is now, between two held ends: the links (and the reach below) take that as their length, so
    -- the tether alone carries the pull (stretched past it they would pull alongside it, and the rope would be twice as
    -- stiff as its curve); and every constraint is as stiff as the curve is at this stretch.
    if s.tethered then
        local dx, dy, dz = x[n] - x[1], y[n] - y[1], z[n] - z[1]
        local d = math.sqrt(dx * dx + dy * dy + dz * dz)
        s.strain = math.max(0.0, math.min(s.hard, d / s.L - 1.0))
        s.EA = stiffnessAt(cfg, math.max(0.0, d - s.L), s.L)
    end

    -- THE LINKS: alternately from each end, so neither end is favoured. Taut, they take the present stretch.
    local link = s.link * (1.0 + s.strain)
    local alpha = s.link / s.EA
    local from, to, step = 1, n - 1, 1
    if k % 2 == 0 then from, to, step = n - 1, 1, -1 end
    for i = from, to, step do
        local budget = (i == 1 and grip1) or (i == n - 1 and grip2) or nil
        local dl, ux, uy, uz = distance(s, i, i + 1, link, alpha, SQUASH, budget)
        if i == 1 and e1.role ~= 'loose' then onEnd(e1, dl, ux, uy, uz, 1.0, h) end
        if i == n - 1 and e2.role ~= 'loose' then onEnd(e2, dl, ux, uy, uz, -1.0, h) end
    end

    -- BEND: link pairs resist folding (a stiff cable, a hose)
    if cfg.bend > 0.0 then
        local share = cfg.bend * 0.5
        for i = 1, n - 2 do
            distance(s, i, i + 2, 2.0 * link, 0.0, share, nil)
        end
    end

    -- REACH: no node further in a straight line from a fixed end (a hand, a post) than the rope between them at the
    -- stretch the whole rope has now, with the rope's own give past that (that length over EA), and never past its
    -- hard stretch. A straight line is never longer than the rope, so a slack, draped or evenly stretched rope is left
    -- alone; a taut one carries a heavy node (a hanging player) straight to the end, as the tether carries a body,
    -- instead of through every light node between.
    local hardK = 1.0 + s.hard
    local nowK = 1.0 + s.strain
    for _, e in ipairs(s.ends) do
        if e.role == 'fixed' or e.role == 'hand' then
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

    -- THE TETHER: two held ends never further apart than the rope allows, elastic past its length, rigid past its hard
    -- stretch. A hand carries at most its grip. Springing back (the ends closing faster than 5 cm/s) it gives back only
    -- Xpbd.Rebound of its pull, as a real rope does and as classic's Coupling.Rebound: a car held on it settles instead
    -- of bouncing back and forth on it.
    if s.tethered then
        local budget = grip1 or grip2
        local alphaT = s.L / s.EA
        if cfg.rebound < 1.0 then
            local dx, dy, dz = x[n] - x[1], y[n] - y[1], z[n] - z[1]
            local d = math.sqrt(dx * dx + dy * dy + dz * dz)
            if d > s.L then
                local rel = (((x[n] - px[n]) - (x[1] - px[1])) * dx + ((y[n] - py[n]) - (y[1] - py[1])) * dy
                    + ((z[n] - pz[n]) - (z[1] - pz[1])) * dz) / d
                if rel < -0.05 * h then alphaT = alphaT / math.max(cfg.rebound, 0.05) end
            end
        end
        local dl, ux, uy, uz = distance(s, 1, n, s.L, alphaT, 0.0, budget)
        onEnd(e1, dl, ux, uy, uz, 1.0, h)
        onEnd(e2, dl, ux, uy, uz, -1.0, h)
        dl, ux, uy, uz = distance(s, 1, n, s.L * (1.0 + s.hard), 0.0, 0.0, budget)
        onEnd(e1, dl, ux, uy, uz, 1.0, h)
        onEnd(e2, dl, ux, uy, uz, -1.0, h)
    end

    -- DAMPING, so nothing swings or bounces for ever. Done on positions (this substep's move), so it costs nothing extra
    -- to keep in step.
    --   Between each pair of neighbours, Xpbd.Damping of how they move apart per 1/60 s, every way (along the link and
    --   across it): the rope's own wobble, and an end hanging under a tie point swinging like a pendulum, which damping
    --   along the link alone never touched (a parked car's rope swung on for ever). Nodes moving together (a rope
    --   dragged along) are left alone.
    --   Between the two ends, a damper of Xpbd.PullDamping newtons for each m/s they open or close (classic's
    --   Coupling.Damping on a BaseMass car), a quarter of it while they open (classic's YankAbsorb): taking up the slack
    --   stretches the rope and the yank is felt, and springing back loses most of its fling. A share of the speed would
    --   grow with what is tied on: between two cars it swallowed every yank, and the rope pulled like a chain.
    local function apply(i, j, cx, cy, cz)
        -- Moves i by +c·w[i] and j by -c·w[j]; a hand within what is left of its grip. c: an impulse × h (kg·m)
        local ei = (i == 1 and e1) or (i == n and e2) or nil
        local ej = (j == 1 and e1) or (j == n and e2) or nil
        local cut = math.sqrt(cx * cx + cy * cy + cz * cz)
        if cut < 1e-12 then return end
        local ux, uy, uz = cx / cut, cy / cut, cz / cut
        local budget = (ei and ei.grip) or (ej and ej.grip)
        if budget then
            if cut > budget.left then cut = budget.left end
            budget.left = budget.left - cut
        end
        local wi, wj = w[i], w[j]
        x[i], y[i], z[i] = x[i] + ux * cut * wi, y[i] + uy * cut * wi, z[i] + uz * cut * wi
        x[j], y[j], z[j] = x[j] - ux * cut * wj, y[j] - uy * cut * wj, z[j] - uz * cut * wj
        -- (as a constraint's multiplier: -cut pulls i toward +u)
        if ei and ei.role ~= 'loose' then onEnd(ei, -cut, ux, uy, uz, 1.0, h) end
        if ej and ej.role ~= 'loose' then onEnd(ej, -cut, ux, uy, uz, -1.0, h) end
    end
    if cfg.damping > 0.0 then
        local share = 1.0 - (1.0 - cfg.damping) ^ (h / REF_DT)
        for i = 1, n - 1 do
            local j = i + 1
            local wsum = w[i] + w[j]
            if wsum > 0.0 then
                -- how j moved against i this substep, every way
                local rx = (x[j] - px[j]) - (x[i] - px[i])
                local ry = (y[j] - py[j]) - (y[i] - py[i])
                local rz = (z[j] - pz[j]) - (z[i] - pz[i])
                local k = share / wsum
                apply(i, j, rx * k, ry * k, rz * k)
            end
        end
    end
    if s.tethered and cfg.pullDamping > 0.0 then
        local dx, dy, dz = x[n] - x[1], y[n] - y[1], z[n] - z[1]
        local d2 = dx * dx + dy * dy + dz * dz
        local wsum = w[1] + w[n]
        if d2 >= s.L * s.L and wsum > 0.0 then
            local d = math.sqrt(d2)
            local ux, uy, uz = dx / d, dy / d, dz / d
            -- how fast the ends open (+) or close, over this substep
            local rel = ((x[n] - px[n]) - (x[1] - px[1])) * ux + ((y[n] - py[n]) - (y[1] - py[1])) * uy
                + ((z[n] - pz[n]) - (z[1] - pz[1])) * uz
            -- c × the speed over this substep, never more than stops the two coming apart (or together)
            local c = cfg.pullDamping * (rel > 0.0 and OPENING_DAMPING or 1.0) * h
            local cut = rel * math.min(c, 1.0 / wsum)
            apply(1, n, ux * cut, uy * cut, uz * cut)
        end
    end

    writeNodes(rope, s)
    s.pending = true
    s.substep = k
end

--- Substeps `from` to `to` of this step (Rope.StepSolve's parts: client/contact.lua runs them one at a time).
function X.Solve(rope, from, to)
    local s = rope.xp
    if not s or not s.cfg then return end
    local cost = WhipCost.start()
    for k = from, to do substep(rope, s, k) end
    WhipCost.stop('rope: step, solver', cost)
end

--- The end of the solve: speeds back into the nodes (as Verlet's last positions, so collision and classic read them
--- as they always have), then the ground and the walls.
function X.World(rope, dt)
    local s = rope.xp
    if not s or not s.cfg then return end
    local cost = WhipCost.start()
    readNodes(rope, s)
    local n, h = s.n, s.h
    local x, y, z, px, py, pz, vx, vy, vz = s.x, s.y, s.z, s.px, s.py, s.pz, s.vx, s.vy, s.vz
    local bad = false
    for i = 1, n do
        if s.pending then
            vx[i], vy[i], vz[i] = (x[i] - px[i]) / h, (y[i] - py[i]) / h, (z[i] - pz[i]) / h
        end
        if x[i] ~= x[i] or y[i] ~= y[i] or z[i] ~= z[i] or vx[i] ~= vx[i] then bad = true end
    end
    s.pending = false
    if bad then
        -- Something went wrong (a NaN): laid out afresh between its ends, never left broken
        rope.xp = nil
        Rope.SettleRope(rope)
        WhipCost.stop('rope: step, solver', cost)
        return
    end
    local nodes = rope.nodes
    for i = 1, n do
        local node = nodes[i]
        if not node.pinned then
            -- No faster than MAX_NODE_SPEED (the constraints' corrections can add to what the prediction was capped at)
            local sp = vx[i] * vx[i] + vy[i] * vy[i] + vz[i] * vz[i]
            if sp > MAX_NODE_SPEED * MAX_NODE_SPEED then
                local m = MAX_NODE_SPEED / math.sqrt(sp)
                vx[i], vy[i], vz[i] = vx[i] * m, vy[i] * m, vz[i] * m
            end
            node.previousPosition = vector3(x[i] - vx[i] * dt, y[i] - vy[i] * dt, z[i] - vz[i] * dt)
        end
    end
    WhipCost.stop('rope: step, solver', cost)

    cost = WhipCost.start()
    Rope.ApplyWorldCollision(rope, dt)
    WhipCost.stop('rope: step, ground + walls', cost)
end

-- THE PULL

--- A body's change in speed this step, handed to GTA (by the game that moves it), at most MaxAcceleration × dt.
local function handOver(rope, s, e, dt)
    local i = e.idx
    local dvx, dvy, dvz = s.vx[i] - e.vx, s.vy[i] - e.vy, s.vz[i] - e.vz
    local mag = math.sqrt(dvx * dvx + dvy * dvy + dvz * dvz)
    if mag < 1e-5 then return end
    local most = s.cfg.maxAccel * dt
    if mag > most then
        local k = most / mag
        dvx, dvy, dvz = dvx * k, dvy * k, dvz * k
    end
    -- Two driven cars on one rope: a strap, nothing given back once they come together faster than SplitRelease
    local other = e.which == 'origin' and 'tail' or 'origin'
    local otherEntity = rope[other .. 'Entity']
    if otherEntity and DoesEntityExist(otherEntity) and not Rope.Phys.weMove(otherEntity)
        and (rope[other .. 'Type'] == 'vehicle' or rope[other .. 'Type'] == 'object') then
        local ov, mv = GetEntityVelocity(otherEntity), GetEntityVelocity(e.entity)
        local ax, ay, az = s.x[s.n] - s.x[1], s.y[s.n] - s.y[1], s.z[s.n] - s.z[1]
        local d = math.sqrt(ax * ax + ay * ay + az * az)
        if d > 0.001 then
            local sign = e.which == 'origin' and 1.0 or -1.0
            local closing = ((ov.x - mv.x) * ax + (ov.y - mv.y) * ay + (ov.z - mv.z) * az) / d * sign
            local release = Config.Keep and tonumber(Config.Keep.SplitRelease) or 0.5
            if closing < -release then return end
        end
    end
    if e.isVehicle then
        Rope.Phys.push(rope, e.which, e.entity, true, dvx, dvy, dvz)
    else
        local v = GetEntityVelocity(e.entity)
        SetEntityVelocity(e.entity, v.x + dvx, v.y + dvy, v.z + dvz)
    end
    e.fdx, e.fdy, e.fdz = (e.fdx or 0.0) + dvx, (e.fdy or 0.0) + dvy, (e.fdz or 0.0) + dvz
end

--- The ends after the step: each body is handed its pull, every end's tension is kept, the ends go back on what holds
--- them, a hand's grip is watched, and a rope pulled past its strength snaps.
function X.Ends(rope, dt)
    local s = rope.xp
    if not s or not s.cfg then return end
    local cost = WhipCost.start()
    local nodes = rope.nodes
    local most = 0.0
    -- Straight enough to tow (classic's Physics.TautThreshold: a rope that visibly sags never tows). A slack rope's
    -- weight, and the jolt of it falling, are nothing to a car: never handed over.
    local n = s.n
    local sx, sy, sz = s.x[n] - s.x[1], s.y[n] - s.y[1], s.z[n] - s.z[1]
    local taut = s.tethered and (sx * sx + sy * sy + sz * sz) >= (s.L * (Config.Physics.TautThreshold or 0.95)) ^ 2
    for _, e in ipairs(s.ends) do
        local which = e.which
        local tension = math.sqrt(e.jx * e.jx + e.jy * e.jy + e.jz * e.jz) / dt
        if e.role == 'loose' then tension = 0.0 end
        rope[which .. 'Tension'] = tension
        rope[which .. 'PullN'] = tension
        if tension > 1e-3 then
            rope[which .. 'PullDir'] = vector3(e.jx, e.jy, e.jz) / (tension * dt)
        end
        if tension > most then most = tension end
        -- Handed to GTA only while the rope is taut and really pulls (MinPull, classic's own floor): every push wakes
        -- the car and lets a parked one's handbrake off (Rope.Phys.push). With an end loose there is nothing to tow.
        if e.role == 'body' and taut and tension >= s.cfg.minPull and Rope.Phys.weMove(e.entity) then
            handOver(rope, s, e, dt)
        end
        -- The hand at its grip, for how long (client/drag.lua lets go or drags past a moment of it)
        local gripKey = which .. 'GripFor'
        if e.role == 'hand' and tension >= s.cfg.grip * 0.97 then
            rope[gripKey] = (rope[gripKey] or 0.0) + dt
        else
            rope[gripKey] = 0.0
        end
        -- Back on what holds it (drawn there, and where the next step starts it)
        if e.role ~= 'loose' then
            local a = Rope.Phys.anchorThisFrame(rope, which)
            if a then
                local node = nodes[e.idx]
                node.position, node.previousPosition = a, a
            end
        end
    end
    rope.debugTension = most
    rope.debugStrain = s.strain
    WhipCost.stop('rope: step, ends + pull', cost)

    -- Pulled past its strength: it snaps at the end this game is pulling with (Config.Xpbd.Breaking)
    if s.cfg.breaking and most > s.cfg.breakAt and not rope.snapSent then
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
        substeps = settings().substeps,
    }
end

