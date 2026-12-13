--[[
    whip_rope — THE WORLD

    The ground and walls, cars, people walking through the rope, explosions. Every probe is the synchronous shape
    test, so its answer is there in the same step. Config is read each step, so the settings page counts at once.
    A push is scaled by the step's length (`dt`); a friction is a share kept each 1/60 s (Rope.KeptOver).
]]

local REF_DT = Rope.Const.REF_DT

--- What a push of `force` moves a node by in a step of `dt`: force·dt at 1/60 s, so it adds the same speed a second.
local function pushOver(dt) return (dt or REF_DT) * Rope.StepScale(dt) end

-- Every ray the rope casts, counted for /ropedebug's rays a second (to compare the ground's two ways)
local Rays = { n = 0, perSecond = 0, at = 0 }

--- A synchronous ray: hit, hitPos, hitNormal, hitEntity.
local function SyncProbe(x1, y1, z1, x2, y2, z2, flags, ignoreEntity)
    Rays.n = Rays.n + 1
    local handle = StartExpensiveSynchronousShapeTestLosProbe(
        x1, y1, z1, x2, y2, z2, flags, ignoreEntity or 0, 4)
    local _, hit, hitPos, hitNormal, hitEntity = GetShapeTestResult(handle)
    -- (hit is 1 or 0 through FiveM's usual native calls, true or false through its faster ones: use_experimental_fxv2_oal)
    return hit == 1 or hit == true, hitPos, hitNormal, hitEntity
end
Rope.SyncProbe = SyncProbe

--- The rays cast in the last second (the count is rolled over when this is asked, once a second at most).
function Rope.RaysPerSecond()
    local now = GetGameTimer()
    if now - Rays.at >= 1000 then
        Rays.perSecond = Rays.at > 0 and math.floor(Rays.n * 1000 / (now - Rays.at) + 0.5) or 0
        Rays.n, Rays.at = 0, now
    end
    return Rays.perSecond
end

-- ============================================================================
-- PEOPLE WALKING THROUGH IT
-- ============================================================================

-- Who is about, and where, every PedCacheInterval: a step only reads a ped's live position once its
-- cached one is near the rope.
local function refreshPedCache()
    local cache = Rope.PedCache
    local now = Rope.Now()
    if now - cache.lastUpdate <= cache.updateInterval then return end
    cache.lastUpdate = now
    -- Its entries filled again in place: a busy street makes no new table per ped each look
    local list, n = cache.peds, 0
    for _, ped in ipairs(GetGamePool('CPed')) do
        local c = GetEntityCoords(ped)
        n = n + 1
        local e = list[n]
        if not e then e = {}; list[n] = e end
        e.ped, e.x, e.y, e.z = ped, c.x, c.y, c.z
        -- Sitting in a vehicle: they push nothing (the vehicle is what the rope meets: Config.WorldCollision.Vehicles)
        e.seated = GetVehiclePedIsIn(ped, false) ~= 0
    end
    for i = #list, n + 1, -1 do list[i] = nil end
end

-- Is this ped hanging off this rope or holding one of its ends? (They move with it, so never push it.)
local function onTheRope(ped, rope)
    if rope.serverRopeId and Rope.OnRope[ped] == rope.serverRopeId then return true end
    for _, which in ipairs(Rope.ENDS) do
        if rope[which .. 'Type'] == 'held' and Rope.PedOf(rope[which .. 'HeldBy']) == ped then return true end
    end
    local serverRopeId = rope.serverRopeId
    for serverId, hangData in pairs(Rope.HangingPlayers) do
        if hangData.serverRopeId == serverRopeId and Rope.PedOf(serverId) == ped then
            return true
        end
    end
    return false
end

function Rope.ApplyPlayerInteraction(rope, dt)
    local cfg = Config.PlayerInteraction
    if not cfg.Enabled then return end
    local k = pushOver(dt)

    local nodes = rope.nodes
    local nodeCount = #nodes
    if nodeCount == 0 then return end
    local link = Rope.LinkLength(rope)

    refreshPedCache()

    -- The rope's box, from a node every 4 m or so
    local bboxSpacing = math.max(1, math.floor(4.0 / link))
    local minX, minY, minZ = math.huge, math.huge, math.huge
    local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
    for i = 1, nodeCount, bboxSpacing do
        local pos = nodes[i].position
        if pos.x < minX then minX = pos.x end
        if pos.y < minY then minY = pos.y end
        if pos.z < minZ then minZ = pos.z end
        if pos.x > maxX then maxX = pos.x end
        if pos.y > maxY then maxY = pos.y end
        if pos.z > maxZ then maxZ = pos.z end
    end
    local last = nodes[nodeCount].position
    if last.x < minX then minX = last.x end
    if last.y < minY then minY = last.y end
    if last.z < minZ then minZ = last.z end
    if last.x > maxX then maxX = last.x end
    if last.y > maxY then maxY = last.y end
    if last.z > maxZ then maxZ = last.z end

    -- A cached position may be a PedCacheInterval old: a running ped covers a few metres in that
    local r = cfg.Radius + 2.0 + 4.0
    local nodeCheckSpacing = math.max(1, math.floor(cfg.Radius / link))

    for _, entry in ipairs(Rope.PedCache.peds) do
        if not entry.seated and entry.x >= minX - r and entry.x <= maxX + r
            and entry.y >= minY - r and entry.y <= maxY + r
            and entry.z >= minZ - r and entry.z <= maxZ + r then
            local ped = entry.ped
            -- Moving or tumbling first (someone standing by costs two natives), then the rest
            local pedVel = GetEntityVelocity(ped)
            local pedSpeed = #pedVel
            local isRagdoll = pedSpeed < 0.3 and IsPedRagdoll(ped) or false
            if (pedSpeed >= 0.3 or isRagdoll) and DoesEntityExist(ped) and not IsEntityDead(ped)
                and not onTheRope(ped, rope) then
                if pedSpeed >= 0.3 then isRagdoll = IsPedRagdoll(ped) end
                local pedPos = GetEntityCoords(ped)
                local force
                if isRagdoll then
                    force = cfg.RagdollForce
                elseif pedSpeed > 5.0 then
                    force = cfg.RunForce
                else
                    force = cfg.WalkForce
                end

                for i = 1, nodeCount, nodeCheckSpacing do
                    local node = nodes[i]
                    if not node.pinned then
                        local pushDir = node.position - pedPos
                        local dist = #pushDir
                        if dist < cfg.Radius and dist > 0.01 then
                            pushDir = pushDir / dist
                            local pushStrength = force * (1.0 - dist / cfg.Radius) * k
                            node.position = node.position + pushDir * pushStrength
                            if pedSpeed > 0.5 then
                                node.position = node.position + (pedVel / pedSpeed) * (pushStrength * 0.5)
                            end
                        end
                    end
                end
            end
        end
    end
end

-- ============================================================================
-- EXPLOSIONS
-- ============================================================================

function Rope.ApplyExplosionInteraction(rope, dt)
    local cfg = Config.ExplosionInteraction
    if not cfg.Enabled then return end
    local k = pushOver(dt)

    local recentExplosions = Rope.System.recentExplosions
    if #recentExplosions == 0 then return end
    local currentTime = GetGameTimer()

    for i = #recentExplosions, 1, -1 do
        local explosion = recentExplosions[i]
        if currentTime - explosion.time > 100 then
            table.remove(recentExplosions, i)
        else
            for _, node in ipairs(rope.nodes) do
                if not node.pinned then
                    local pushDir = node.position - explosion.position
                    local dist = #pushDir
                    if dist < cfg.Radius and dist > 0.01 then
                        pushDir = pushDir / dist
                        local force = cfg.Force
                        if cfg.Falloff then
                            force = force * (1.0 - dist / cfg.Radius)
                        end
                        node.position = node.position + pushDir * (force * k)
                            + vector3(0, 0, force * 0.3 * k)   -- and up a little
                    end
                end
            end
        end
    end
end

--- Where an explosion near `center` is (halving spheres), or nil.
function Rope.FindExplosionPosition(center, radius)
    if Rope.UseClassic() then return Rope.Classic.FindExplosionPosition(center, radius) end   -- (Classic engine)
    local pos = center
    local r = radius
    local located = false

    for _ = 1, 5 do
        local half = r * 0.5
        local candidates = {
            pos,
            pos + vector3(half, 0, 0), pos - vector3(half, 0, 0),
            pos + vector3(0, half, 0), pos - vector3(0, half, 0),
            pos + vector3(0, 0, half), pos - vector3(0, 0, half),
        }

        local found = nil
        for _, candidate in ipairs(candidates) do
            if IsExplosionInSphere(-1, candidate.x, candidate.y, candidate.z, half) then
                found = candidate
                break
            end
        end

        if not found then break end
        located = true
        pos = found
        r = half
    end

    return located and pos or nil
end

-- ============================================================================
-- THE GROUND AND WALLS
-- ============================================================================

local MAP_FLAG = 1           -- the map itself (the ground, roads, buildings): always probed
local PROPS_FLAG = 16        -- props and objects: Config.WorldCollision.Props
local IGNORE_NEAR = 1.5      -- metres: a node's probes look through an anchor (rope.probeIgnore) this near it

--- What a rope's ground and wall probes see: the map always, props unless turned off (or its opts.collide.props).
function Rope.WorldFlags(rope)
    local props = Config.WorldCollision.Props ~= false
    local own = rope and rope.opts and rope.opts.collide
    if own and own.props ~= nil then props = own.props == true end
    return props and (MAP_FLAG + PROPS_FLAG) or MAP_FLAG
end
-- A node moving sideways looks WALL_LOOK ahead for a wall; a clear look serves while it goes on the same way (within
-- WALL_SAME_WAY, WALL_DRIFT across and up or down), until a wall past its reach could be within wallOffset of it
local WALL_LOOK = 0.30         -- m
local WALL_MARGIN = 0.02
local WALL_DRIFT = 0.02
local WALL_SAME_WAY = 0.98
-- A node resting where it was last probed reuses that ground for this many 1/60 s steps (as long, at any rate)
local GROUND_REUSE_STEPS = 8
local GROUND_REUSE_MOVE = 0.05   -- metres it may have slid since
local GROUND_MISS_DRIFT = 0.01   -- metres up or down a node that found no ground may drift and still find none
local GROUND_PROBE = 0.2         -- m: the ground probe reaches this far above and below a node
local SAG_PROBE = 0.1            -- m: a node not probed this far below both its neighbours, with no ground by them, probes

-- The ground under a node: a probe, or the last one's answer while the node rests where it was. `ignore`: an entity
-- the probe looks through (the rope's probeIgnore). `r`: this step in 1/60 s steps.
local function groundUnder(node, x, y, z, flags, ignore, r)
    local g = node.ground
    if g and g.steps > 0 and math.abs(x - g.x) < GROUND_REUSE_MOVE and math.abs(y - g.y) < GROUND_REUSE_MOVE then
        if g.hit then
            if z < g.z + GROUND_PROBE and z > g.z - GROUND_PROBE then
                g.steps = g.steps - 1
                return true, g.z
            end
        elseif z < g.at + GROUND_MISS_DRIFT and z > g.at - GROUND_MISS_DRIFT then
            -- Nothing within GROUND_PROBE of it there last time, and it has hardly moved since: nothing there now
            g.steps = g.steps - 1
            return false, g.z
        end
    end
    local hit, hitPos = SyncProbe(x, y, z + GROUND_PROBE, x, y, z - GROUND_PROBE, flags, ignore or 0)
    if not g then g = {}; node.ground = g end
    g.x, g.y, g.hit, g.at = x, y, hit, z
    g.z = hit and hitPos.z or z
    g.steps = math.max(1, math.floor(GROUND_REUSE_STEPS / r + 0.5))
    return hit, g.z
end

-- ============================================================================
-- THE GROUND FROM A GRID (Config.WorldCollision.Ground = 'grid')
-- ============================================================================
-- The other way to find the ground: each point of a grid GRID_CELL apart is
-- looked down a GRID_BAND at a time, on from under each surface hit, and every surface kept (GRID_KEEP_MS, or
-- GRID_KEEP_EMPTY_MS if none: the map may not have loaded), per set of flags. A node blends the four points round it
-- instead of casting a ray, so all ropes share the answers. Walls, cars and people still use rays, as does a node
-- near an anchor its rope looks through (rope.probeIgnore).

local GRID_CELL = 0.25          -- metres between the grid's points
local GRID_BAND = 1.0           -- a column is looked down this much at a time (m)
local GRID_SURFACES = 4         -- the most surfaces one look down a slice finds (a ray each)
local GRID_KEEP_MS = 10000
local GRID_KEEP_EMPTY_MS = 1000
local GRID_MAX_COLUMNS = 40000  -- past this many kept, all are let go (a rope towed across the city)
local GRID_REACH = 0.2          -- a surface this far above or below a node is its ground (as the ray's two ends)

local Grid = { byFlags = {}, count = 0, tidiedAt = 0 }

--- A grid point's key: a number (no string made per read). x and y are within ±16 km in quarter metres.
local function columnKey(ix, iy) return (ix + 65536) * 131072 + (iy + 65536) end

--- Look down a column at (x, y) from `top` to `bottom`, adding each surface found.
local function lookDown(col, x, y, top, bottom, flags)
    local from = top
    for _ = 1, GRID_SURFACES do
        if from <= bottom then return end
        local hit, at = SyncProbe(x, y, from, x, y, bottom, flags, 0)
        if not hit then return end
        local z, s, seen = at.z, col.s, false
        for k = 1, #s do
            if math.abs(s[k] - z) < 0.01 then seen = true break end
        end
        if not seen then s[#s + 1] = z end
        from = z - 0.02
    end
end

--- Grid point (ix, iy)'s column, looked down far enough to cover zLo..zHi (looked for afresh once its time is up).
local function column(cols, ix, iy, zLo, zHi, flags, now)
    local key = columnKey(ix, iy)
    local col = cols[key]
    local x, y = ix * GRID_CELL, iy * GRID_CELL
    if not col or now > col.keep then
        if not col then Grid.count = Grid.count + 1 end
        local lo, hi = math.floor(zLo / GRID_BAND) * GRID_BAND, math.ceil(zHi / GRID_BAND) * GRID_BAND
        col = { lo = lo, hi = hi, s = {} }
        lookDown(col, x, y, hi, lo, flags)
        col.found = #col.s > 0
        col.keep = now + (col.found and GRID_KEEP_MS or GRID_KEEP_EMPTY_MS)
        cols[key] = col
        return col
    end
    if zHi > col.hi then
        local hi = math.ceil(zHi / GRID_BAND) * GRID_BAND
        lookDown(col, x, y, hi, col.hi, flags)
        col.hi = hi
    end
    if zLo < col.lo then
        local lo = math.floor(zLo / GRID_BAND) * GRID_BAND
        lookDown(col, x, y, col.lo, lo, flags)
        col.lo = lo
    end
    -- First looked at in the air (nothing found, kept a moment), and the ground found since: kept as long as any
    if not col.found and #col.s > 0 then
        col.found = true
        col.keep = now + GRID_KEEP_MS
    end
    return col
end

--- The ground under a node from the grid: (hit, z), as groundUnder answers. Each of the four points round it gives
--- its highest surface within GRID_REACH of the node; those it has are blended by nearness.
local function gridGround(x, y, z, flags, now)
    local cols = Grid.byFlags[flags]
    if not cols then cols = {}; Grid.byFlags[flags] = cols end
    local fx, fy = x / GRID_CELL, y / GRID_CELL
    local ix, iy = math.floor(fx), math.floor(fy)
    local tx, ty = fx - ix, fy - iy
    local top, bottom = z + GRID_REACH, z - GRID_REACH
    local sum, weights = 0.0, 0.0
    for c = 0, 3 do
        local dx, dy = c % 2, c // 2
        local w = (dx == 1 and tx or 1.0 - tx) * (dy == 1 and ty or 1.0 - ty)
        if w > 0.0 then
            local s = column(cols, ix + dx, iy + dy, bottom, top, flags, now).s
            local best = nil
            for k = 1, #s do
                local h = s[k]
                if h <= top and h >= bottom and (not best or h > best) then best = h end
            end
            if best then sum, weights = sum + best * w, weights + w end
        end
    end
    if weights < 1e-6 then return false, z end
    return true, sum / weights
end

--- Columns past their time let go every few seconds; all of them past GRID_MAX_COLUMNS, or once the rays are back.
local function tidyGrid(now, inUse)
    if not inUse then
        if Grid.count > 0 then Grid.byFlags, Grid.count = {}, 0 end
        return
    end
    if now - Grid.tidiedAt < 5000 then return end
    Grid.tidiedAt = now
    if Grid.count > GRID_MAX_COLUMNS then Grid.byFlags, Grid.count = {}, 0 return end
    local n = 0
    for _, cols in pairs(Grid.byFlags) do
        for key, col in pairs(cols) do
            if now > col.keep then cols[key] = nil else n = n + 1 end
        end
    end
    Grid.count = n
end

--- How many grid points are kept (/ropedebug).
function Rope.GridPoints() return Grid.count end

-- ============================================================================
-- CARS
-- ============================================================================

-- A car is curved all over, so a straight-down probe would lift a node on its side up onto it. Instead a moving
-- node's move is swept (a ray from its last place to a gap past now), and a touching node looks along the surface's
-- normal (kept a few steps while it and the car stay put). Either way it is put CAR_GAP out, its speed into the car
-- taken away, held against gravity by how flat the surface is, and slides with the ground's friction. Only nodes
-- within a car's reach look.

local CAR_FLAG = 2
local CAR_GAP = 0.05       -- how far off a car's surface a node rests (m)
local CAR_WINDOW = 0.15    -- a node touching a car looks this far either side of its surface (m)
local CAR_NEAR = 0.5       -- a node is looked at this far past a car's reach (m)
local CAR_STILL = 0.25     -- m/s: a node slower than this that isn't touching a car is lying still: not swept
local CAR_REUSE_STEPS = 8  -- a touching node reuses its surface this many 1/60 s steps (as long, at any rate)
local CAR_REUSE_MOVE = 0.05   -- metres it may have slid since
local CAR_HOLD_FLAT = 0.7  -- the surface's normal this upright (~45° or flatter) holds a node against gravity fully
local CAR_HOLD_STEEP = 0.3 -- this little upright (~72° or steeper) not at all

local Cars = { at = 0, list = {} }
local reachOf = {}         -- [model] = how far its furthest corner is from its middle (m)

local function carReach(model)
    local r = reachOf[model]
    if not r then
        local mn, mx = GetModelDimensions(model)
        r = math.max(#mn, #mx)
        reachOf[model] = r
    end
    return r
end

-- The cars about, and where, every 250 ms: a step reads a car's live position only once its cached one is near
local function refreshCars()
    local now = Rope.Now()
    if now - Cars.at <= 250 then return end
    Cars.at = now
    -- Its entries filled again in place, as the ped cache's
    local list, n = Cars.list, 0
    for _, veh in ipairs(GetGamePool('CVehicle')) do
        local c = GetEntityCoords(veh)
        n = n + 1
        local e = list[n]
        if not e then e = {}; list[n] = e end
        e.e, e.x, e.y, e.z, e.r = veh, c.x, c.y, c.z, carReach(GetEntityModel(veh))
    end
    for i = #list, n + 1, -1 do list[i] = nil end
end

-- The cars near this rope now, { e, x, y, z, r2 } (r2: how near a node must be to look, squared), or nil. The list
-- and its entries are the rope's own, filled again in place each step (rope.nearList, rope.nearPool): a rope beside
-- cars makes no new table per car each step.
local function carsNear(rope, nodes)
    refreshCars()
    local list = Cars.list
    if not list[1] then return nil end
    local minX, minY, minZ = math.huge, math.huge, math.huge
    local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
    for i = 1, #nodes do
        local p = nodes[i].position
        if p.x < minX then minX = p.x end
        if p.y < minY then minY = p.y end
        if p.z < minZ then minZ = p.z end
        if p.x > maxX then maxX = p.x end
        if p.y > maxY then maxY = p.y end
        if p.z > maxZ then maxZ = p.z end
    end
    local near, pool, n = rope.nearList, rope.nearPool, 0
    for _, c in ipairs(list) do
        -- The cached spot may be 250 ms old: a car at 30 m/s is 7.5 m on
        local m = c.r + CAR_NEAR + 8.0
        if c.x > minX - m and c.x < maxX + m and c.y > minY - m and c.y < maxY + m
            and c.z > minZ - m and c.z < maxZ + m and DoesEntityExist(c.e) then
            local p = GetEntityCoords(c.e)
            local reach = c.r + CAR_NEAR
            if not near then
                near, pool = {}, {}
                rope.nearList, rope.nearPool = near, pool
            end
            n = n + 1
            local e = pool[n]
            if not e then e = {}; pool[n] = e end
            e.e, e.x, e.y, e.z, e.r2 = c.e, p.x, p.y, p.z, reach * reach
            near[n] = e
        end
    end
    if n == 0 or not near then return nil end
    for i = #near, n + 1, -1 do near[i] = nil end
    return near
end

--- Does this rope look at cars (Config.WorldCollision.Vehicles, or its resource's opts.collide.vehicles)?
local function looksAtCars(rope)
    local vehicles = Config.WorldCollision.Vehicles == true
    local own = rope.opts and rope.opts.collide
    if own and own.vehicles ~= nil then vehicles = own.vehicles == true end
    return vehicles
end

-- Whether someone or a car moves, asked of the game once a frame however many resting ropes lie near them: every
-- resting rope asks each frame (Rope.DisturbedNear), and ropes rest side by side (a car's tie-down straps).
-- [entity] = true or false, for the frame `askedFrame` (Rope.Frame).
local askedFrame, moving = -1, {}

--- The answers kept for this frame, the last frame's dropped.
local function thisFrame()
    if askedFrame == Rope.Frame then return end
    askedFrame = Rope.Frame
    for e in pairs(moving) do moving[e] = nil end
end

--- Is this person there, alive, and moving or fallen?
local function pedMoves(ped)
    local moves = moving[ped]
    if moves == nil then
        moves = (DoesEntityExist(ped) and not IsEntityDead(ped) and (GetEntitySpeed(ped) >= 0.3 or IsPedRagdoll(ped)))
            and true or false
        moving[ped] = moves
    end
    return moves
end

--- Is this car there and moving?
local function carMoves(veh)
    local moves = moving[veh]
    if moves == nil then
        moves = (DoesEntityExist(veh) and GetEntitySpeed(veh) > 0.2) and true or false
        moving[veh] = moves
    end
    return moves
end

--- Would anything move a rope at rest in `box` ({ x0, y0, z0, x1, y1, z1 })? Someone moving or fallen, a car moving
--- (if it looks at cars) or an explosion near it, by the step's own margins. Answers what, or nil.
---@return string|nil
function Rope.DisturbedNear(rope, box)
    if Rope.UseClassic() then return Rope.Classic.DisturbedNear(rope, box) end   -- (Classic engine)
    if Rope.System.recentExplosions[1] then return 'an explosion' end
    thisFrame()
    local pi = Config.PlayerInteraction
    if pi.Enabled then
        refreshPedCache()
        local m = pi.Radius + 2.0 + 4.0
        for _, e in ipairs(Rope.PedCache.peds) do
            if e.x >= box[1] - m and e.x <= box[4] + m and e.y >= box[2] - m and e.y <= box[5] + m
                and e.z >= box[3] - m and e.z <= box[6] + m and pedMoves(e.ped) then
                return 'someone moving near it'
            end
        end
    end
    if looksAtCars(rope) then
        refreshCars()
        for _, c in ipairs(Cars.list) do
            local m = c.r + CAR_NEAR + 8.0
            if c.x > box[1] - m and c.x < box[4] + m and c.y > box[2] - m and c.y < box[5] + m
                and c.z > box[3] - m and c.z < box[6] + m and carMoves(c.e) then
                return 'a car moving near it'
            end
        end
    end
    return nil
end

local dot = Rope.Geo.dot

local function nearACar(p, near)
    for i = 1, #near do
        local c = near[i]
        local dx, dy, dz = p.x - c.x, p.y - c.y, p.z - c.z
        if dx * dx + dy * dy + dz * dz < c.r2 then return true end
    end
    return false
end

-- The car `e` among those near, where it is this step (nil: not near)
local function carAt(near, e)
    for i = 1, #near do
        if near[i].e == e then return near[i] end
    end
    return nil
end

-- Every loose node near a car, off it. `friction`: the ground's, kept per this step. node.onCar = the normal of the
-- car's surface it touched last step (nil: none); node.carPlane = that surface as last probed, and where the node
-- and the car were then (nil: none; its table is node.carPlaneKept, filled again at the next probe).
local function pushOffCars(nodes, near, dt, r, friction)
    local kept = Rope.KeptOver
    local slowKept, midKept = kept(0.3, r), kept(0.5, r)   -- (a near-still node's friction)
    local still = CAR_STILL * dt
    local gStep = Config.Physics.Gravity * (dt * dt)
    local reuse = math.max(1, math.floor(CAR_REUSE_STEPS / r + 0.5))
    for i = 1, #nodes do
        local node = nodes[i]
        if not node.pinned then
            local to = node.position
            local touching = node.onCar
            if not nearACar(to, near) then
                node.onCar, node.carPlane = nil, nil
            else
                local from = node.previousPosition
                local move = to - from
                local len = #move
                local hit, at, n = false, nil, nil
                -- Touching: its surface again (kept while it and the car stay put, else probed along its normal)
                if touching then
                    local pl = node.carPlane
                    local car = pl and pl.steps > 0 and carAt(near, pl.e)
                    if car and math.abs(car.x - pl.cx) < 0.01 and math.abs(car.y - pl.cy) < 0.01
                        and math.abs(car.z - pl.cz) < 0.01 and #(to - pl.p) < CAR_REUSE_MOVE then
                        pl.steps = pl.steps - 1
                        hit, at, n = true, pl.at, pl.n
                    else
                        local c = touching
                        local h, hp, hn, he = SyncProbe(
                            to.x + c.x * CAR_WINDOW, to.y + c.y * CAR_WINDOW, to.z + c.z * CAR_WINDOW,
                            to.x - c.x * CAR_WINDOW, to.y - c.y * CAR_WINDOW, to.z - c.z * CAR_WINDOW, CAR_FLAG, 0)
                        node.carPlane = nil
                        if h then
                            if #hn < 0.5 then hn = c elseif dot(hn, c) < 0 then hn = hn * -1.0 end
                            hit, at, n = true, hp, hn / #hn
                            local carNow = carAt(near, he)
                            if carNow then
                                -- the node's own, filled again each time its surface is probed
                                local plane = node.carPlaneKept or {}
                                node.carPlaneKept = plane
                                plane.e, plane.cx, plane.cy, plane.cz, plane.p = he, carNow.x, carNow.y, carNow.z, to
                                plane.at, plane.n, plane.steps = at, n, reuse
                                node.carPlane = plane
                            end
                        end
                    end
                end
                -- Moving, and not on that surface: its move swept
                if not hit and (len > still or (touching and len > 0.0001)) then
                    local d = move / len
                    local h, hp, hn = SyncProbe(from.x, from.y, from.z,
                        to.x + d.x * CAR_GAP, to.y + d.y * CAR_GAP, to.z + d.z * CAR_GAP, CAR_FLAG, 0)
                    if h then
                        if #hn < 0.5 then hn = d * -1.0 elseif dot(hn, d) > 0 then hn = hn * -1.0 end
                        hit, at, n = true, hp, hn / #hn
                    end
                end
                if not hit then
                    node.onCar, node.carPlane = nil, nil
                else
                    ---@cast n -nil -- set with hit
                    local dist = dot(to - at, n)
                    if dist > CAR_GAP * 2 then
                        node.onCar, node.carPlane = nil, nil   -- lifted off it
                    else
                        node.onCar = n
                        if dist < CAR_GAP + 0.01 then
                            -- Held against gravity: its slide down the slope this step taken back
                            local hold = (n.z - CAR_HOLD_STEEP) / (CAR_HOLD_FLAT - CAR_HOLD_STEEP)
                            hold = math.min(math.max(hold, 0.0), 1.0)
                            local v = move
                            if hold > 0 then
                                local slide = (gStep - n * dot(gStep, n)) * hold
                                to = to - slide
                                v = v - slide
                            end
                            local pos = dist < CAR_GAP and (to + n * (CAR_GAP - dist)) or to
                            local vn = dot(v, n)
                            if vn < 0 then v = v - n * vn end
                            local speed = #v
                            local f = friction
                            if speed < 0.05 * r then
                                f = slowKept
                            elseif speed < 0.1 * r then
                                f = midKept
                            end
                            node.position = pos
                            node.previousPosition = pos - v * f
                        end
                    end
                end
            end
        end
    end
end

-- The anchor nearest `pos` its probes look through (within IGNORE_NEAR), or 0. `anchors`: { { e, at }, ... } or nil.
local function ignoreNear(anchors, pos)
    if not anchors then return 0 end
    local best, bestD = 0, IGNORE_NEAR * IGNORE_NEAR
    for _, a in ipairs(anchors) do
        local dx, dy, dz = a.at.x - pos.x, a.at.y - pos.y, a.at.z - pos.z
        local d = dx * dx + dy * dy + dz * dz
        if d < bestD then best, bestD = a.e, d end
    end
    return best
end

--- What this rope's probes look through (rope.probeIgnore = { [entity] = true }): the invisible anchors bodies hang
--- from, which would read as ground. A probe looks through one entity, so each node takes the nearest (ignoreNear).
local function probeAnchors(rope)
    if not rope.probeIgnore then return nil end
    local anchors = nil
    for e in pairs(rope.probeIgnore) do
        if DoesEntityExist(e) then
            anchors = anchors or {}
            anchors[#anchors + 1] = { e = e, at = GetEntityCoords(e) }
        else
            rope.probeIgnore[e] = nil
        end
    end
    return anchors
end

-- This step's world collision settings, in one reused table. The frictions kept for a step of this length are worked
-- out again only when the length or the setting changes.
local wc = { r = -1, ground = -1, groundKept = 1.0, halfKept = 1.0, slowKept = 1.0 }

--- A node on the ground (the grid's, or a ray; always a ray beside an anchor this rope looks through): lifted out,
--- its slide slowed by the ground's friction. Answers its move this step as it is now.
local function onGround(node, velocity, ignore)
    local pos = node.position
    local groundHit, hitZ
    if wc.grid and ignore == 0 then
        groundHit, hitZ = gridGround(pos.x, pos.y, pos.z, wc.flags, wc.now)
    else
        groundHit, hitZ = groundUnder(node, pos.x, pos.y, pos.z, wc.flags, ignore, wc.r)
    end
    if not groundHit then return velocity end
    local groundZ = hitZ + wc.groundOffset
    local penetration = groundZ - pos.z
    if penetration > 0 then
        node.position = vector3(pos.x, pos.y, groundZ)
        if velocity.z < 0 then
            velocity = vector3(velocity.x, velocity.y, 0)
        end
        local friction = wc.groundKept
        velocity = vector3(velocity.x * friction, velocity.y * friction, velocity.z)
        node.previousPosition = node.position - velocity
    elseif penetration > -0.1 then
        local r = wc.r
        local hSpeed = math.sqrt(velocity.x * velocity.x + velocity.y * velocity.y)
        local friction = wc.groundKept
        if hSpeed < 0.05 * r then
            friction = wc.slowKept
        elseif hSpeed < 0.1 * r then
            friction = wc.halfKept
        end
        velocity = vector3(velocity.x * friction, velocity.y * friction, velocity.z)
        node.previousPosition = node.position - velocity
    end
    return velocity
end

--- A node moving sideways against a wall: one ray the way it is going, from the height the ground left it at (not the
--- old height, which would sink it again), and back off the wall along it.
local function offWall(node, velocity, ignore)
    local hSpeed = math.sqrt(velocity.x * velocity.x + velocity.y * velocity.y)
    if hSpeed < 0.005 * wc.r then return end
    local pos = node.position
    local flags, wallOffset = wc.flags, wc.wallOffset
    local dirX, dirY = velocity.x / hSpeed, velocity.y / hSpeed
    -- A clear last look still covers it while it goes on the same way at the same height, short of where a wall past
    -- that look's reach could be within wallOffset; a wall in reach: a ray every step
    local look = node.wallLook
    local covered = false
    if look and look.ignore == (ignore or 0) and look.flags == flags then
        local ox, oy = pos.x - look.x, pos.y - look.y
        local along = ox * look.dx + oy * look.dy
        local across = ox * look.dy - oy * look.dx
        covered = along >= 0.0 and along <= WALL_LOOK - wallOffset - WALL_MARGIN
            and across < WALL_DRIFT and across > -WALL_DRIFT and math.abs(pos.z - look.z) < WALL_DRIFT
            and dirX * look.dx + dirY * look.dy >= WALL_SAME_WAY
    end
    if covered then return end
    local wallHit, wallHitPos = SyncProbe(
        pos.x, pos.y, pos.z,
        pos.x + dirX * WALL_LOOK, pos.y + dirY * WALL_LOOK, pos.z,
        flags, ignore or 0)
    if not wallHit then
        look = look or {}
        look.x, look.y, look.z, look.dx, look.dy = pos.x, pos.y, pos.z, dirX, dirY
        look.ignore, look.flags = ignore or 0, flags
        node.wallLook = look
        return
    end
    node.wallLook = nil
    local dx, dy = pos.x - wallHitPos.x, pos.y - wallHitPos.y
    if math.sqrt(dx * dx + dy * dy) >= wallOffset then return end
    -- Straight back along the ray
    node.position = vector3(
        wallHitPos.x - dirX * wallOffset,
        wallHitPos.y - dirY * wallOffset,
        pos.z)
    local velIntoWall = velocity.x * dirX + velocity.y * dirY
    if velIntoWall > 0 then
        velocity = velocity - vector3(dirX * velIntoWall, dirY * velIntoWall, 0)
        velocity = velocity * wc.halfKept
    end
    node.previousPosition = node.position - velocity
end

--- A loose neighbour's ground right beside `p` (a pinned end's reading is stale), or nil.
local function groundBeside(other, p)
    if other.pinned then return nil end
    local g = other.ground
    if not g or not g.hit then return nil end
    local dx, dy = g.x - p.x, g.y - p.y
    if dx * dx + dy * dy > 0.6 * 0.6 or math.abs(g.z - p.z) > 1.0 then return nil end
    return g.z
end

--- The unchecked nodes in between: never below the lower of their neighbours' ground; one sagging well below both with
--- no ground beside it to go by probes its own.
local function betweenChecked(nodes, checkSpacing, anchors)
    local nodeCount = #nodes
    for i = 2, nodeCount - 1 do
        local node = nodes[i]
        if not node.pinned and i % checkSpacing ~= 0 then
            local p = node.position
            local za, zb = groundBeside(nodes[i - 1], p), groundBeside(nodes[i + 1], p)
            local floorZ = za
            if zb and (not floorZ or zb < floorZ) then floorZ = zb end
            if not floorZ and p.z < math.min(nodes[i - 1].position.z, nodes[i + 1].position.z) - SAG_PROBE then
                local hit, hz = groundUnder(node, p.x, p.y, p.z, wc.flags, ignoreNear(anchors, p), wc.r)
                if hit then floorZ = hz end
            end
            if floorZ then
                floorZ = floorZ + wc.groundOffset
                if p.z < floorZ then
                    local v = p - node.previousPosition
                    local friction = wc.groundKept
                    node.position = vector3(p.x, p.y, floorZ)
                    node.previousPosition = node.position
                        - vector3(v.x * friction, v.y * friction, math.max(v.z, 0.0))
                end
            end
        end
    end
end

--- The nodes a player on this rope hangs from (or climbs between): { [index] = true }, or nil.
local function hangNodes(rope)
    local id = rope.serverRopeId
    if not id or next(Rope.HangingPlayers) == nil then return nil end
    local out = nil
    for _, h in pairs(Rope.HangingPlayers) do
        if h.serverRopeId == id and h.nodeIndex then
            out = out or {}
            local i = math.floor(h.at or h.nodeIndex)
            out[i], out[i + 1], out[h.nodeIndex] = true, true, true
        end
    end
    return out
end

-- A link found clear is not looked at again until one of its nodes has moved this far (m): a rope nearly still casts
-- next to nothing, and a link that was clear cuts no further than this into a corner
local LINK_MOVED = 0.002
-- An edge a link was found over is kept as a constraint (client/xpbd.lua) while the rope stays within EDGE_KEEP (m) of
-- it, and no further than EDGE_ALONG along it from where it was found; the links are kept EDGE_R off it
local EDGE_KEEP, EDGE_ALONG, EDGE_R = 0.3, 1.0, 0.04
local MAX_EDGES = 8

--- Moves `node` by `move`, short of anything in the way, and stops it there (a rope caught on an edge).
local function nudge(node, move, gap, ignore)
    local p = node.position
    local len = #move
    if len < 1e-6 then return end
    local u = move / len
    local hit, hp = SyncProbe(p.x, p.y, p.z, p.x + u.x * (len + gap), p.y + u.y * (len + gap), p.z + u.z * (len + gap),
        wc.flags, ignore)
    if hit then len = math.max(#(hp - p) - gap, 0.0) end
    node.position = p + u * len
    node.previousPosition = node.position
    node.sweptAt = node.position
end

-- Two faces a link was found to cross make an edge only if they meet near where they were hit (within the link's
-- length, at most EDGE_FAR m) and bulge out there (each hit behind the other's face, to EDGE_BULGE m): a rope over a
-- ledge's corner. Hits on two things apart, or a rounded rim seen at two places, would make a line in the air that
-- holds the rope up there.
local EDGE_FAR, EDGE_BULGE = 0.6, 0.02

--- Where the faces hit at `hp` (normal `hn`) and `hp2` (`hn2`) meet nearest `m`, if that is a real edge (EDGE_FAR,
--- EDGE_BULGE) no further than `reach` from both hits; else nil.
function Rope.LinkEdge(m, hp, hn, hp2, hn2, reach)
    local g = hn.x * hn2.x + hn.y * hn2.y + hn.z * hn2.z
    if g >= 0.95 then return nil end
    local r1 = (hp.x - m.x) * hn.x + (hp.y - m.y) * hn.y + (hp.z - m.z) * hn.z
    local r2 = (hp2.x - m.x) * hn2.x + (hp2.y - m.y) * hn2.y + (hp2.z - m.z) * hn2.z
    local det = 1.0 - g * g
    local edge = m + hn * ((r1 - g * r2) / det) + hn2 * ((r2 - g * r1) / det)
    local far = math.min(reach, EDGE_FAR)
    if #(edge - hp) > far or #(edge - hp2) > far then return nil end
    local q1, q2 = hp2 - edge, hp - edge
    if q1.x * hn.x + q1.y * hn.y + q1.z * hn.z > EDGE_BULGE then return nil end
    if q2.x * hn2.x + q2.y * hn2.y + q2.z * hn2.z > EDGE_BULGE then return nil end
    return edge
end

--- How far the link from node `i` passes from the edge line (`p`, `t`), and how far along the edge from `p`.
local function linkToEdge(nodes, i, p, t)
    local a, b = nodes[i].position, nodes[i + 1].position
    local best, along = math.huge, 0.0
    for k = 0, 4 do
        local q = a + (b - a) * (k / 4) - p
        local at = q.x * t.x + q.y * t.y + q.z * t.z
        local off = #(q - t * at)
        if off < best then best, along = off, at end
    end
    return best, along
end

--- An edge the link from node `i` was found over: kept (rope.edges) for the solver, or the one already kept moved there.
local function addEdge(rope, nodes, i, at, n1, n2, d)
    local t = vector3(n1.y * n2.z - n1.z * n2.y, n1.z * n2.x - n1.x * n2.z, n1.x * n2.y - n1.y * n2.x)
    local tl = #t
    if tl < 1e-3 then return end
    t = t / tl
    local edges = rope.edges or {}
    for _, e in ipairs(edges) do
        -- the same edge (the same faces, the point on its line)
        local q = at - e.p
        if math.abs(e.n1.x * n1.x + e.n1.y * n1.y + e.n1.z * n1.z) > 0.99
            and #(q - e.t * (q.x * e.t.x + q.y * e.t.y + q.z * e.t.z)) < 0.05 then
            e.i = i
            return
        end
    end
    if #edges >= MAX_EDGES then table.remove(edges, 1) end
    edges[#edges + 1] = { i = i, p = at, t = t, n1 = n1, n2 = n2, d = d, r = EDGE_R }
    rope.edges = edges
end

--- The edges kept for the solver follow the rope (the link nearest each, of the three about the last one), and go when
--- it has left them.
local function followEdges(rope, nodes)
    local edges = rope.edges
    if not edges then return end
    for k = #edges, 1, -1 do
        local e = edges[k]
        local bestI, best, along = nil, math.huge, 0.0
        for i = math.max(1, e.i - 1), math.min(#nodes - 1, e.i + 1) do
            local off, at = linkToEdge(nodes, i, e.p, e.t)
            if off < best then bestI, best, along = i, off, at end
        end
        if not bestI or best > EDGE_KEEP or math.abs(along) > EDGE_ALONG then
            table.remove(edges, k)
        else
            e.i = bestI
        end
    end
    if #edges == 0 then rope.edges = nil end
end

--- With the nodes (sweepNodes), the links between them: two nodes each clear of a building can still have the link
--- between them cut through its corner (a rope over the edge of a ledge or a roof). A ray along the link, and back,
--- finds the two faces; the node nearer their edge is put on that edge, `gap` out between the faces, and stopped there
--- (the rope caught on it). With a node on the edge the links either side of it lie along the faces, so the rope rests
--- there instead of being pushed off and pulled back each step. Over a thin wall (the faces look apart) the link is
--- lifted over it instead. A pinned node stays: its neighbour goes.
local function sweepLinks(rope, nodes, anchors, gap)
    local up = vector3(0.0, 0.0, 1.0)
    for i = 1, #nodes - 1 do
        local na, nb = nodes[i], nodes[i + 1]
        local a, b = na.position, nb.position
        local seen = na.linkSeen
        local moved = not seen or #(a - seen.a) > LINK_MOVED or #(b - seen.b) > LINK_MOVED
        if moved and not (na.pinned and nb.pinned) then
            local ignore = ignoreNear(anchors, a)
            local hit, hp, hn = SyncProbe(a.x, a.y, a.z, b.x, b.y, b.z, wc.flags, ignore)
            if hit then
                na.linkSeen = nil
                local hit2, hp2, hn2 = SyncProbe(b.x, b.y, b.z, a.x, a.y, a.z, wc.flags, ignore)
                local m = (a + b) * 0.5
                local d = hit2 and (hn + hn2) or hn
                -- The point of the edge (where the two faces meet) nearest the link's middle, if they make one
                local edge = hit2 and #d >= 0.3 and Rope.LinkEdge(m, hp, hn, hp2, hn2, #(b - a)) or nil
                local node, to
                if edge then
                    d = d / #d
                    addEdge(rope, nodes, i, edge, hn, hn2, d)
                    -- The link moved out just enough to pass `gap` over the edge, shared by its two nodes as its
                    -- point nearest the edge lies between them (a node put on the edge was a jump of a hand's width
                    -- over a rounded rim, every time the link cut it again: the rope flailed there)
                    local t = vector3(hn.y * hn2.z - hn.z * hn2.y, hn.z * hn2.x - hn.x * hn2.z, hn.x * hn2.y - hn.y * hn2.x)
                    t = t / math.max(#t, 1e-6)
                    local ab = b - a
                    local q0 = a - edge
                    local bb, bt = ab.x * ab.x + ab.y * ab.y + ab.z * ab.z, ab.x * t.x + ab.y * t.y + ab.z * t.z
                    local den = bb - bt * bt
                    local u = 0.5
                    if den > 1e-9 then
                        local qt = q0.x * t.x + q0.y * t.y + q0.z * t.z
                        local qb = q0.x * ab.x + q0.y * ab.y + q0.z * ab.z
                        u = math.max(0.0, math.min(1.0, (bt * qt - qb) / den))
                    end
                    local q = q0 + ab * u
                    local perp = q - t * (q.x * t.x + q.y * t.y + q.z * t.z)
                    local move = d * gap - perp
                    if move.x * d.x + move.y * d.y + move.z * d.z > 0.0 then
                        local ca, cb = 1.0 - u, u
                        if na.pinned then ca = 0.0 end
                        if nb.pinned then cb = 0.0 end
                        local sum = ca * ca + cb * cb
                        if sum > 1e-6 then
                            if ca > 0.0 then nudge(na, move * (ca / sum), gap, ignore) end
                            if cb > 0.0 then nudge(nb, move * (cb / sum), gap, ignore) end
                        end
                    end
                else
                    -- One face, two looking apart (a thin wall), or no real edge between them: the link lifted
                    -- (the way its face looks)
                    if #d < 0.3 then d = up else d = d / #d end
                    node = nb.pinned and na or nb
                    local other = node == na and nb or na
                    to = node.position + d * (gap * (other.pinned and 2.0 or 1.0))
                    if not other.pinned then nudge(other, d * gap, gap, ignore) end
                    nudge(node, to - node.position, gap, ignore)
                end
            else
                seen = seen or {}
                seen.a, seen.b = a, b
                na.linkSeen = seen
            end
        end
    end
end

--- A resource's rope that asks for it (opts.collide.sweep): every loose node kept out of the map along its whole move
--- this step. A ray from where the last step left it (outside) to where it is now, `clear` past it; a hit puts it back
--- `clear` off the surface along the surface's normal, its speed into the surface taken out. Walls, the parapet a
--- rope hangs over, a swing into the building: nothing tunnels in. The node a player hangs from keeps `hangClear`.
local function sweepNodes(rope, nodes, anchors, own)
    local clear = own.clear or wc.wallOffset
    local hangClear = own.hangClear or clear
    local hung = hangClear ~= clear and hangNodes(rope) or nil
    for i = 1, #nodes do
        local node = nodes[i]
        local p, from = node.position, node.sweptAt
        if not node.pinned and from then
            local gap = hung and hung[i] and hangClear or clear
            local dx, dy, dz = p.x - from.x, p.y - from.y, p.z - from.z
            local d = math.sqrt(dx * dx + dy * dy + dz * dz)
            if d > 0.001 then
                local ux, uy, uz = dx / d, dy / d, dz / d
                local hit, hp, hn = SyncProbe(from.x, from.y, from.z,
                    p.x + ux * gap, p.y + uy * gap, p.z + uz * gap, wc.flags, ignoreNear(anchors, p))
                if hit then
                    -- Back along its own move to `gap` short of the surface (never past where it started): it stays
                    -- on the side it came from, so a rope pulled across a thin ledge does not flip from face to face
                    local back = #(hp - from) - gap
                    if back > 0.0 then
                        p = vector3(from.x + ux * back, from.y + uy * back, from.z + uz * back)
                    else
                        p = from
                    end
                    node.position = p
                    node.previousPosition = p
                end
            end
        end
        node.sweptAt = node.position
    end
    followEdges(rope, nodes)
    sweepLinks(rope, nodes, anchors, clear)
end

function Rope.ApplyWorldCollision(rope, dt)
    local cfg = Config.WorldCollision
    -- This step in 1/60 s steps: the speeds below (moves in a 1/60 s step) are scaled by it
    local r = Rope.StepScale(dt)
    local gf = cfg.GroundFriction or 0.7
    if wc.r ~= r or wc.ground ~= gf then
        local kept = Rope.KeptOver
        wc.r, wc.ground, wc.groundKept, wc.halfKept, wc.slowKept = r, gf, kept(gf, r), kept(0.5, r), kept(0.3, r)
    end
    -- A resource's rope may probe its own way (opts.collide: every Nth node, cars or not, props or not: a pump's hose)
    local own = rope.opts and rope.opts.collide
    local checkSpacing = own and own.spacing or cfg.CheckSpacing or 2
    local vehicles = looksAtCars(rope)
    wc.flags = Rope.WorldFlags(rope)
    wc.groundOffset = cfg.GroundOffset or 0.05
    wc.wallOffset = cfg.WallOffset or 0.06
    -- The ground from the grid (Config.WorldCollision.Ground) or by rays
    wc.grid = cfg.Ground == 'grid'
    wc.now = Rope.Now()
    local anchors = probeAnchors(rope)
    local nodes = rope.nodes
    local nodeCount = #nodes

    -- Cars first: a node's move this step is still from where the last step left it (the ground's friction below
    -- moves that start)
    local near = vehicles and carsNear(rope, nodes) or nil
    if near then
        pushOffCars(nodes, near, dt or REF_DT, r, wc.groundKept)
        rope.nearCars = true
    elseif rope.nearCars then
        rope.nearCars = nil
        for i = 1, nodeCount do nodes[i].onCar = nil end
    end

    tidyGrid(wc.now, wc.grid)
    for i = 1, nodeCount do
        local node = nodes[i]
        -- Every Nth node, and both ends (a loose end is the part most likely to hit something). On the grid every
        -- node reads the ground (no ray to it); walls stay with the checked nodes.
        local checked = i % checkSpacing == 0 or i == 1 or i == nodeCount
        if not node.pinned and (checked or wc.grid) then
            local velocity = node.position - node.previousPosition
            if #velocity >= 0.001 * r then
                local ignore = ignoreNear(anchors, node.position)
                velocity = onGround(node, velocity, ignore)
                if checked then offWall(node, velocity, ignore) end
            end
        end
    end

    -- On the grid every node has read its own ground (above)
    if not wc.grid then betweenChecked(nodes, checkSpacing, anchors) end
    if own and own.sweep then sweepNodes(rope, nodes, anchors, own) end
end
