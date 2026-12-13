-- whip_rope test harness (plain Lua 5.4, no game): runs the rope's real client files with a CfxLua-style vector3,
-- stand-in natives and a small world (flat ground at z = 0, boxes, ray probes, cars with mass, rolling friction, a
-- handbrake and a driver who holds a speed, props that slide). H.run steps the ropes as client/main.lua does, then
-- moves the bodies for the frame. Natives with no stand-in return nil and are counted in H.unknown.

local H = {
    unknown = {}, events = {}, notices = {}, keys = {},
    -- What the drawing natives were asked (counts by name), the triangles drawn this frame, the GTA ropes made
    calls = {}, tris = {}, ropes = {}, objects = {},
    ropeDataLeft = 100,   -- rope types REGISTER_ROPE_DATA still takes (0: the game's pool is full)
    runThreads = false,   -- CreateThread runs its function at once (only once the resource has loaded), Wait ticks
}

-- ============================================================================
-- vector3 (CfxLua's: arithmetic, # for length, .x .y .z)
-- ============================================================================

local V = {}
V.__index = V
local function vec(x, y, z) return setmetatable({ x = x or 0.0, y = y or 0.0, z = z or 0.0 }, V) end
V.__add = function(a, b) return vec(a.x + b.x, a.y + b.y, a.z + b.z) end
V.__sub = function(a, b) return vec(a.x - b.x, a.y - b.y, a.z - b.z) end
V.__mul = function(a, b)
    -- FiveM for GTA V Enhanced has no number * vector (only vector * number): refused here too
    if type(a) == 'number' then error('number * vector: write vector * number', 2) end
    if type(b) == 'number' then return vec(a.x * b, a.y * b, a.z * b) end
    return vec(a.x * b.x, a.y * b.y, a.z * b.z)
end
V.__div = function(a, b)
    if type(b) == 'number' then return vec(a.x / b, a.y / b, a.z / b) end
    return vec(a.x / b.x, a.y / b.y, a.z / b.z)
end
V.__unm = function(a) return vec(-a.x, -a.y, -a.z) end
V.__len = function(a) return math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z) end
V.__eq = function(a, b) return a.x == b.x and a.y == b.y and a.z == b.z end
V.__tostring = function(a) return ('vector3(%.3f, %.3f, %.3f)'):format(a.x, a.y, a.z) end
vector3 = vec
vec3 = vec
H.vec = vec

local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end

-- ============================================================================
-- The world
-- ============================================================================

local W = {
    ms = 0.0, t = 0.0, frameDt = 1 / 60,
    boxes = {}, entities = {}, nextId = 100, netToEntity = {},
    me = 0, mySid = 1, handPos = vec(0, 0, 1.2), hand = nil,
}
H.world = W

function H.reset()
    W.ms, W.t, W.frameDt = 1000.0, 0.0, 1 / 60
    W.boxes, W.entities, W.nextId, W.netToEntity = {}, {}, 100, {}
    W.rods = {}
    W.handPos = vec(0, 0, 1.2)
    W.cam = vec(2.5, -6.0, 5.0)
    W.hours = 12
    H.events, H.notices, H.keys = {}, {}, {}
    W.camHeading = 0.0
    H.calls, H.tris, H.ropes, H.objects = {}, {}, {}, {}
    H.ropeDataLeft = 100
    if Rope then
        Rope.System.ropes = {}
        Rope.HangingPlayers = {}
        Rope.Lag, Rope.TheirSpan, Rope.Driven = {}, {}, {}
        -- Frames keep counting, with a gap: a once-a-frame cache never takes a frame of the last test as this one's,
        -- or as the one before it
        Rope.Frame = (Rope.Frame or 0) + 1
        -- (who is about is looked at again: the clock starts again from nought)
        if Rope.PedCache then Rope.PedCache.lastUpdate, Rope.PedCache.peds = -1e9, {} end
    end
    W.pedId = H.addEntity({ kind = 'ped', pos = vec(0, 0, 1.0), mass = 80, frozen = true })
end

--- A box the rope and probes collide with (a wall, a post).
function H.addBox(min, max) W.boxes[#W.boxes + 1] = { min = min, max = max } end
--- A round bar along x (a planter's rounded rim, a kerb): its axis at (y, z), radius r, from x0 to x1.
function H.addRod(y, z, r, x0, x1) W.rods = W.rods or {}; W.rods[#W.rods + 1] = { y = y, z = z, r = r, x0 = x0, x1 = x1 } end

function H.addEntity(e)
    local id = W.nextId
    W.nextId = W.nextId + 1
    e.id = id
    e.vel = e.vel or vec(0, 0, 0)
    e.heading = e.heading or 0.0   -- radians about z; 0 faces +y
    e.owner = e.owner or W.me
    if e.networked == nil then e.networked = true end
    e.halfHeight = e.halfHeight or (e.kind == 'vehicle' and 0.7 or 0.25)
    W.entities[id] = e
    if e.netId then W.netToEntity[e.netId] = id end
    return id
end

function H.addVehicle(t)
    t.kind = 'vehicle'
    t.mass = t.mass or 1500.0
    t.pos = t.pos or vec(0, 0, 0.7)
    t.handbrake = t.handbrake ~= false   -- nobody driving: the handbrake is on unless the rope lets it off
    return H.addEntity(t)
end

function H.addProp(t)
    t.kind = 'object'
    t.mass = t.mass or 100.0
    t.pos = t.pos or vec(0, 0, 0.25)
    return H.addEntity(t)
end

function H.entity(id) return W.entities[id] end

local function axes(e)
    local c, s = math.cos(e.heading), math.sin(e.heading)
    local fwd = vec(-s, c, 0.0)
    local right = vec(c, s, 0.0)
    local up = vec(0, 0, 1)
    return fwd, right, up
end

--- GTA, for one frame: drivers, brakes, rolling and sliding friction, the ground.
function H.physics(dt)
    for _, e in pairs(W.entities) do
        if e.kind ~= 'ped' and not e.frozen then
            local fwd, right = axes(e)
            local v = e.vel
            local groundZ = e.halfHeight
            local onGround = e.pos.z <= groundZ + 0.02
            if e.kind == 'vehicle' then
                local vf, vr = dot(v, fwd), dot(v, right)
                -- tyres: almost no slide sideways; in the air no tyre, brake or driver acts
                if onGround then vr = vr * math.max(0.0, 1.0 - 12.0 * dt) end
                if not onGround then
                    e.throttle = 0.0
                elseif e.driver and e.targetSpeed then
                    local want = e.targetSpeed - vf
                    local acc = math.max(-8.0, math.min(e.engine or 5.0, want * 4.0))
                    vf = vf + acc * dt
                    e.throttle = want > 0.05 and 1.0 or (want < -0.05 and -1.0 or 0.0)
                else
                    e.throttle = 0.0
                    -- (brakes: a parked GTA vehicle nobody drives holds on its brakes whatever its handbrake says)
                    local decel = (e.brakes or (e.handbrake and 7.0 or 0.25)) * dt
                    if math.abs(vf) <= decel then vf = 0.0 else vf = vf - decel * (vf > 0 and 1 or -1) end
                end
                local vz = v.z
                if not onGround then vz = vz - 9.81 * dt end
                v = fwd * vf + right * vr + vec(0, 0, vz)
            else
                -- a prop slides with friction 0.5 g on the ground
                local vz = v.z - 9.81 * dt
                if onGround then
                    vz = math.max(vz, 0.0)
                    local hs = math.sqrt(v.x * v.x + v.y * v.y)
                    local decel = 4.9 * dt
                    local k = hs > decel and (hs - decel) / hs or 0.0
                    v = vec(v.x * k, v.y * k, vz)
                else
                    v = vec(v.x, v.y, vz)
                end
            end
            local p = e.pos + v * dt
            if p.z < groundZ then
                p = vec(p.x, p.y, groundZ)
                if v.z < 0 then v = vec(v.x, v.y, 0) end
            end
            e.pos, e.vel = p, v
        end
    end
    -- Cars in the air bump off each other, as GTA's do. Cars on the ground never meet in these tests.
    local air = {}
    for _, e in pairs(W.entities) do
        if e.kind == 'vehicle' and not e.frozen and e.pos.z > e.halfHeight + 0.5 then air[#air + 1] = e end
    end
    for i = 1, #air - 1 do
        for j = i + 1, #air do
            local a, b = air[i], air[j]
            local d = b.pos - a.pos
            local dist = #d
            local apart = 2.0   -- metres between their middles: about a car's width
            if dist < apart and dist > 1e-6 then
                local n = d / dist
                local push = (apart - dist) * 0.5
                a.pos, b.pos = a.pos - n * push, b.pos + n * push
                -- closing speed taken out, shared (equal masses or not: a bump, not a bounce)
                local closing = dot(a.vel - b.vel, n)
                if closing > 0 then
                    a.vel = a.vel - n * (closing * 0.5)
                    b.vel = b.vel + n * (closing * 0.5)
                end
            end
        end
    end
end

-- ============================================================================
-- Ray probes: the ground plane and the boxes
-- ============================================================================

local probes, nextProbe = {}, 1

local function rayBox(o, d, b, tmax)
    local tmin, tfar = 0.0, tmax
    local nx, ny, nz = 0, 0, 0
    for _, ax in ipairs({ 'x', 'y', 'z' }) do
        if math.abs(d[ax]) < 1e-12 then
            if o[ax] < b.min[ax] or o[ax] > b.max[ax] then return nil end
        else
            local t1 = (b.min[ax] - o[ax]) / d[ax]
            local t2 = (b.max[ax] - o[ax]) / d[ax]
            local s = -1
            if t1 > t2 then t1, t2, s = t2, t1, 1 end
            if t1 > tmin then
                tmin = t1
                nx, ny, nz = 0, 0, 0
                if ax == 'x' then nx = s elseif ax == 'y' then ny = s else nz = s end
            end
            if t2 < tfar then tfar = t2 end
            if tmin > tfar then return nil end
        end
    end
    return tmin, vec(nx, ny, nz)
end

local function probe(x1, y1, z1, x2, y2, z2)
    local o, q = vec(x1, y1, z1), vec(x2, y2, z2)
    local d = q - o
    local best, bn = nil, nil
    if d.z < 0 and o.z >= 0 and q.z <= 0 then
        best, bn = o.z / (o.z - q.z), vec(0, 0, 1)
    end
    for _, b in ipairs(W.boxes) do
        local t, n = rayBox(o, d, b, best or 1.0)
        if t and t >= 0 and (not best or t < best) then best, bn = t, n end
    end
    for _, c in ipairs(W.rods or {}) do
        -- where the ray enters the bar (from outside it)
        local oy, oz = o.y - c.y, o.z - c.z
        local A = d.y * d.y + d.z * d.z
        local B = 2 * (oy * d.y + oz * d.z)
        local C = oy * oy + oz * oz - c.r * c.r
        local disc = B * B - 4 * A * C
        if A > 1e-12 and C > 0 and disc >= 0 then
            local t = (-B - math.sqrt(disc)) / (2 * A)
            local x = o.x + d.x * t
            if t >= 0 and t <= (best or 1.0) and x >= c.x0 and x <= c.x1 then
                best, bn = t, vec(0, (oy + d.y * t) / c.r, (oz + d.z * t) / c.r)
            end
        end
    end
    if best then return true, o + d * best, bn end
    return false, vec(0, 0, 0), vec(0, 0, 0)
end

-- ============================================================================
-- Stand-in natives and the CfxLua / WHIP environment
-- ============================================================================

local function ent(e) return W.entities[e] end

local N = {}
N.GetGameTimer = function() return math.floor(W.ms) end
N.GetFrameTime = function() return W.frameDt end
N.PlayerId = function() return W.me end
N.PlayerPedId = function() return W.pedId end
N.GetPlayerServerId = function() return W.mySid end
N.GetPlayerFromServerId = function(sid) return sid == W.mySid and W.me or -1 end
N.GetPlayerPed = function() return W.pedId end
N.DoesEntityExist = function(e) return ent(e) ~= nil end
N.GetEntityCoords = function(e) local x = ent(e); return x and x.pos or vec(0, 0, 0) end
N.GetEntityVelocity = function(e) local x = ent(e); return x and x.vel or vec(0, 0, 0) end
N.GetEntitySpeed = function(e) local x = ent(e); return x and #x.vel or 0.0 end
N.SetEntityVelocity = function(e, x, y, z) local t = ent(e); if t then t.vel = vec(x, y, z) end end
N.GetEntityHeading = function(e) local x = ent(e); return x and math.deg(x.heading) or 0.0 end
N.GetEntityForwardVector = function(e) local x = ent(e); return x and (axes(x)) or vec(0, 1, 0) end
N.GetEntityMatrix = function(e)
    local x = ent(e)
    local fwd, right, up = axes(x)
    return fwd, right, up, x.pos
end
N.GetOffsetFromEntityInWorldCoords = function(e, ox, oy, oz)
    local x = ent(e)
    if not x then return vec(0, 0, 0) end
    local fwd, right, up = axes(x)
    return x.pos + right * ox + fwd * oy + up * oz
end
N.ApplyForceToEntity = function(e, _, fx, fy, fz, _, _, _, _, isDirRel, _, isForceRel)
    local x = ent(e)
    if not x then return end
    local w
    if isDirRel then
        local fwd, right, up = axes(x)
        w = right * fx + fwd * fy + up * fz
    else
        w = vec(fx, fy, fz)
    end
    if not isForceRel then w = w / x.mass end
    -- A car feels half of an impulse given this way, as GTA does (client/physics.lua)
    if x.kind == 'vehicle' then w = w * ((Rope.Phys and Rope.Phys.IMPULSE_FELT) or 0.5) end
    x.vel = x.vel + w
    x.pushed = (x.pushed or 0) + #w
end
N.NetworkGetEntityIsNetworked = function(e) local x = ent(e); return x ~= nil and x.networked end
N.NetworkGetEntityOwner = function(e) local x = ent(e); return x and x.owner or -1 end
N.NetworkGetNetworkIdFromEntity = function(e) local x = ent(e); return x and x.netId or 0 end
N.NetworkGetEntityFromNetworkId = function(id) return W.netToEntity[id] or 0 end
N.NetworkDoesNetworkIdExist = function(id) return W.netToEntity[id] ~= nil end
N.IsEntityPositionFrozen = function(e) local x = ent(e); return x ~= nil and x.frozen == true end
N.GetVehicleClass = function(e) local x = ent(e); return x and x.class or 1 end
N.IsVehicleOnAllWheels = function(e) local x = ent(e); return x ~= nil and x.pos.z <= x.halfHeight + 0.05 end
N.GetPedInVehicleSeat = function(e) local x = ent(e); return (x and x.driver) and W.pedId or 0 end
N.SetVehicleHandbrake = function(e, on) local x = ent(e); if x then x.handbrake = on end end
N.GetVehicleThrottleOffset = function(e) local x = ent(e); return x and x.throttle or 0.0 end
N.IsEntityAVehicle = function(e) local x = ent(e); return x ~= nil and x.kind == 'vehicle' end
N.GetEntityModel = function(e) local x = ent(e); return x and (x.model or 1) or 0 end
N.GetPedBoneIndex = function() return 0 end
N.GetWorldPositionOfEntityBone = function(e) if e == W.pedId then return W.handPos end return N.GetEntityCoords(e) end
-- A ped's hand: 0.4 m above its centre (the grip's tests)
N.GetPedBoneCoords = function(e) local p = N.GetEntityCoords(e); return vec(p.x, p.y, p.z + 0.4) end
N.SetEntityCoordsNoOffset = function(e, x, y, z) local en = ent(e); if en then en.pos = vec(x, y, z) end end
N.GetGamePool = function(pool)
    -- The people about (CPed): every entity of kind 'ped' a test added (the player's own is not one)
    local out = {}
    if pool == 'CPed' then
        for id, e in pairs(W.entities) do if e.kind == 'ped' then out[#out + 1] = id end end
        table.sort(out)
    end
    return out
end
N.IsEntityDead = function(e) local x = ent(e); return x ~= nil and x.dead == true end
N.StartExpensiveSynchronousShapeTestLosProbe = function(x1, y1, z1, x2, y2, z2)
    local id = nextProbe
    nextProbe = nextProbe + 1
    local hit, pos, n = probe(x1, y1, z1, x2, y2, z2)
    probes[id] = { hit, pos, n }
    return id
end
N.StartShapeTestLosProbe = N.StartExpensiveSynchronousShapeTestLosProbe
N.GetShapeTestResult = function(id)
    local r = probes[id]
    probes[id] = nil
    if not r then return 0, 0, vec(0, 0, 0), vec(0, 0, 0), 0 end
    return 2, r[1] and 1 or 0, r[2], r[3], 0
end
N.IsPedDeadOrDying = function() return false end
N.IsPedRagdoll = function(e) local x = ent(e); return x ~= nil and x.ragdoll == true end
N.GetVehiclePedIsIn = function(e) local x = ent(e); return x and x.seatedIn or 0 end
N.Wait = function(ms)
    -- In a thread run by the harness (H.runThreads), a wait is a frame (or ms) gone by
    if H.inThread then
        W.ms = W.ms + math.max(tonumber(ms) or 0, 1000.0 / 60.0)
        Rope.Frame = Rope.Frame + 1
    end
end
N.CreateThread = function(fn)
    if H.runThreads then
        local was = H.inThread
        H.inThread = true
        fn()
        H.inThread = was
    end
end

N.SetTimeout = function() end
-- Kept by name, for a test to call (H.handlers); RegisterNetEvent with a handler too, as on a real game
H.handlers = {}
N.AddEventHandler = function(name, fn)
    H.handlers[name] = H.handlers[name] or {}
    table.insert(H.handlers[name], fn)
end
N.RegisterNetEvent = function(name, fn) if fn then N.AddEventHandler(name, fn) end end
N.RegisterCommand = function() end
N.RegisterKeyMapping = function() end
N.TriggerEvent = function(name, ...) H.events[#H.events + 1] = { name = name, args = { ... }, local_ = true } end
N.TriggerServerEvent = function(name, ...) H.events[#H.events + 1] = { name = name, args = { ... } } end
N.GetCurrentResourceName = function() return 'whip_rope' end
-- A file of the resource being run (client/classic.lua reads client/classic/ so), backtick hashes as CfxLua makes them
N.LoadResourceFile = function(_, path)
    local f = io.open((H.root or '.') .. '/' .. path, 'rb')
    if not f then return nil end
    local text = f:read('a')
    f:close()
    return (text:gsub('`([%w_]+)`', function(name) return tostring(H.joaat(name)) end))
end
N.GetResourceState = function() return 'started' end
N.IsDisabledControlJustPressed = function() return false end
-- The keys a test holds down (H.keys[control] = true), and where its camera looks (W.camHeading, degrees)
N.IsDisabledControlPressed = function(_, control) return H.keys[control] == true end
N.GetGameplayCamRot = function() return vec(0, 0, W.camHeading or 0.0) end
N.DrawLine = function() end
N.DrawMarker = function() end

-- Drawing: every call counted in H.calls; the triangles of this frame in H.tris
local function count(name) H.calls[name] = (H.calls[name] or 0) + 1 end
-- The network clock: the world's, plus the Lua time really spent (so /ropebench reads this machine's Lua cost)
N.GetNetworkTimeAccurate = function() return W.ms + os.clock() * 1000.0 end
N.GetFinalRenderedCamCoord = function() return W.cam end
N.GetGameplayCamCoord = function() return W.cam end
N.GetClockHours = function() return W.hours end
N.GetClockMinutes = function() return 0 end
N.RequestStreamedTextureDict = function() count('RequestStreamedTextureDict') end
N.HasStreamedTextureDictLoaded = function() return true end
N.SetStreamedTextureDictAsNoLongerNeeded = function() end
N.RegisterRopeData = function(...)
    count('RegisterRopeData')
    if H.ropeDataLeft <= 0 then return nil end
    H.ropeDataLeft = H.ropeDataLeft - 1
    H.lastRopeData = { ... }
    H.nextRopeType = (H.nextRopeType or 8) + 1
    return H.nextRopeType - 1
end
N.RopeLoadTextures = function() count('RopeLoadTextures') end
N.RopeAreTexturesLoaded = function() return true end
N.RopeUnloadTextures = function() end
N.AddRope = function(x, y, z, rx, ry, rz, len, ropeType)
    count('AddRope')
    local id = #H.ropes + 1000
    H.ropes[id] = { type = ropeType, length = len, vertices = 16, pins = 0 }
    H.lastRopeType = ropeType
    return id
end
N.DoesRopeExist = function(id) return H.ropes[id] ~= nil end
N.RopeSetUpdatePinverts = function() end
N.GetRopeVertexCount = function(id) return H.ropes[id] and H.ropes[id].vertices or 0 end
N.PinRopeVertex = function(id) count('PinRopeVertex'); if H.ropes[id] then H.ropes[id].pins = H.ropes[id].pins + 1 end end
N.DeleteRope = function(id) H.ropes[id] = nil end
N.DrawTexturedPolyWithThreeColours = function(x1, y1, z1, x2, y2, z2, x3, y3, z3, r1, g1, b1, a1, r2, g2, b2, a2,
                                              r3, g3, b3, a3, dict, tex, u1, v1, w1, u2, v2, w2, u3, v3, w3)
    count('DrawTexturedPolyWithThreeColours')
    H.tris[#H.tris + 1] = { vec(x1, y1, z1), vec(x2, y2, z2), vec(x3, y3, z3), shades = { r1, r2, r3 },
        uv = { u1, v1, u2, v2, u3, v3 }, w = { w1, w2, w3 }, dict = dict, tex = tex }
end
N.IsModelInCdimage = function() return true end
N.HasModelLoaded = function() return true end
N.SetModelAsNoLongerNeeded = function() end
N.CreateObject = function(model, x, y, z)
    count('CreateObject')
    local id = H.addEntity({ kind = 'object', model = model, pos = vec(x, y, z), frozen = true, networked = false })
    H.objects[id] = true
    return id
end
N.DeleteObject = function(id) H.objects[id] = nil; W.entities[id] = nil end
N.DeleteEntity = N.DeleteObject
N.SetEntityAsMissionEntity = function() end
N.SetEntityCollision = function() end
N.FreezeEntityPosition = function() end
N.SetEntityMatrix = function() count('SetEntityMatrix') end
N.SetEntityCoords = function() count('SetEntityCoords') end
N.SetEntityRotation = function() end
N.SetEntityLodDist = function() end
N.SetEntityVisible = function() end

for k, f in pairs(N) do _G[k] = f end
Citizen = { Wait = N.Wait, CreateThread = N.CreateThread, SetTimeout = N.SetTimeout }
exports = setmetatable({}, { __index = function() return setmetatable({}, { __index = function() return function() end end }) end,
    __call = function() end })
json = { encode = function() return '{}' end, decode = function() return {} end }
WhipCost = { start = function() return 0 end, stop = function() end }

-- The WHIP satellite helper, as far as the rope's files use it at load and in a step
local core = setmetatable({}, { __index = function(_, name)
    return function(_, ...)
        if name == 'Notify' then H.notices[#H.notices + 1] = select(1, ...) end
        if name == 'LoadModel' or name == 'HasDevTools' then return true end
        return nil
    end
end })
Whip = setmetatable({
    core = core,
    isReady = function() return false end,
    onConfigChanged = function() end,
    configPage = function(def) H.configPage = def end,
    register = function() end,
    command = function() end,
    playerSetting = function() return nil end,
}, { __index = function() return function() end end })

-- Anything else that looks like a native: nil, counted
setmetatable(_G, { __index = function(_, k)
    if type(k) == 'string' and k:match('^[A-Z]') then
        return function()
            H.unknown[k] = (H.unknown[k] or 0) + 1
            return nil
        end
    end
    return nil
end })

-- ============================================================================
-- Loading the resource
-- ============================================================================

local ROOT = (arg and arg[0] or ''):gsub('[\\/]tests[\\/][^\\/]*$', '')
if ROOT == '' or ROOT == arg[0] then ROOT = '.' end
H.root = ROOT

local CLIENT = {
    'config.lua', 'shared/settings.lua',
    'client/state.lua', 'client/physics.lua', 'client/xpbd.lua', 'client/collision.lua', 'client/contact.lua',
    'client/classic.lua', 'client/mesh.lua', 'client/attach.lua', 'client/visuals.lua', 'client/hang_ragdoll.lua',
    'client/interaction.lua', 'client/climb.lua', 'client/swing.lua', 'client/grip.lua', 'client/hands.lua', 'client/sync.lua',
    'client/drag.lua', 'client/keep.lua', 'client/ui.lua', 'client/main.lua', 'client/api.lua',
    'client/bench.lua',
}

--- GTA's joaat hash (CfxLua turns a backtick name into it at load time)
local function joaat(s)
    local h = 0
    s = s:lower()
    for i = 1, #s do
        h = (h + s:byte(i)) & 0xFFFFFFFF
        h = (h + (h << 10)) & 0xFFFFFFFF
        h = h ~ (h >> 6)
    end
    h = (h + (h << 3)) & 0xFFFFFFFF
    h = h ~ (h >> 11)
    h = (h + (h << 15)) & 0xFFFFFFFF
    return h
end
H.joaat = joaat

--- A file as CfxLua reads it: its backtick hashes made numbers (in comments too, where they change nothing).
local function cfxLoad(path)
    local f = io.open(path, 'rb')
    if not f then return nil, 'no file ' .. path end
    local text = f:read('a')
    f:close()
    text = text:gsub('`([%w_]+)`', function(name) return tostring(joaat(name)) end)
    return load(text, '@' .. path)
end

--- Load the resource's files from root (this checkout by default). A file it does not have is skipped (tests/trace.lua
--- loads copies without client/xpbd.lua).
function H.load(root)
    root = root or ROOT
    H.root = root
    for _, f in ipairs(CLIENT) do
        local chunk, err = cfxLoad(root .. '/' .. f)
        if not chunk and tostring(err):match('^no file') then goto continue end
        if not chunk then error('loading ' .. f .. ': ' .. tostring(err)) end
        local ok, e = pcall(chunk)
        if not ok then error('running ' .. f .. ': ' .. tostring(e)) end
        ::continue::
    end
    -- The defaults as config.lua has them, to put back between tests
    H.defaults = H.deepcopy(Config)
end

function H.deepcopy(t)
    if type(t) ~= 'table' then return t end
    if getmetatable(t) == V then return vec(t.x, t.y, t.z) end
    local o = {}
    for k, v in pairs(t) do o[k] = H.deepcopy(v) end
    return o
end

--- Config back to config.lua's, then `engine` ('classic' | 'xpbd') and any overrides { ['Xpbd.Grip'] = 500, ... }.
function H.config(engine, overrides)
    for k, v in pairs(H.deepcopy(H.defaults)) do Config[k] = v end
    Config.Physics.Solver = engine
    for path, value in pairs(overrides or {}) do
        local t = Config
        local parts = {}
        for p in path:gmatch('[^%.]+') do parts[#parts + 1] = p end
        for i = 1, #parts - 1 do t = t[parts[i]] end
        t[parts[#parts]] = value
    end
end

-- ============================================================================
-- Ropes
-- ============================================================================

local nextRope = 1

--- An end as the rope keeps it. `e`: { fixed = vec } | { hand = true } | { vehicle = id, offset = vec } |
--- { object = id, offset = vec } | nil (loose)
local function setEnd(rope, which, e)
    rope[which .. 'Type'] = 'free'
    if not e then return end
    if e.fixed then
        rope[which .. 'Type'], rope[which .. 'Position'] = 'fixed', e.fixed
    elseif e.hand then
        rope[which .. 'Type'], rope[which .. 'HeldBy'] = 'held', W.mySid
    elseif e.vehicle or e.object then
        local id = e.vehicle or e.object
        local x = W.entities[id]
        rope[which .. 'Type'] = e.vehicle and 'vehicle' or 'object'
        rope[which .. 'Entity'] = id
        rope[which .. 'NetId'] = x.netId or id
        rope[which .. 'Offset'] = e.offset or vec(0, 0, 0)
        rope[which .. 'Mass'] = x.mass
        if e.object then rope[which .. 'ObjectActivated'] = true end
    end
end
H.setEnd = setEnd

--- A rope from `from` with `count` nodes `link` apart, its ends as given, laid out between them (or hanging).
function H.rope(t)
    local id = nextRope
    nextRope = nextRope + 1
    local count = t.count or Config.Rope.SegmentCount
    local link = t.link or Config.Rope.SegmentLength
    local start = t.start or vec(0, 0, 5)
    local rope = {
        id = id, serverRopeId = id, linkLength = link,
        nodes = Rope.BuildRopeNodes(start, count, link),
        props = {}, propLastPos = {}, isLocallyOwned = true, ownerServerId = W.mySid, createdAt = W.ms,
        peakTension = 0, storedEnergy = 0, isSnapBackActive = false,
        opts = t.opts,
    }
    setEnd(rope, 'origin', t.origin)
    setEnd(rope, 'tail', t.tail)
    Rope.System.ropes[id] = rope
    Rope.SettleRope(rope)
    if t.layout then
        for i, node in ipairs(rope.nodes) do
            local p = t.layout(i, count, link)
            node.position, node.previousPosition = p, p
        end
    end
    return rope
end

-- ============================================================================
-- The loop (client/main.lua's, without the sleep and draw)
-- ============================================================================

--- Run for `seconds` at `fps`; onFrame(t) after each frame.
function H.run(seconds, fps, onFrame)
    local frameDt = 1.0 / (fps or 60)
    local REF = Rope.Const.REF_DT
    local frames = math.floor(seconds / frameDt + 0.5)
    for _ = 1, frames do
        W.frameDt = frameDt
        W.ms = W.ms + frameDt * 1000.0
        W.t = W.t + frameDt
        Rope.Frame = Rope.Frame + 1
        local steps = math.max(1, math.ceil(frameDt / REF - 1e-6))
        local dt = frameDt / steps
        local ropes = Rope.System.ropes
        for _ = 1, steps do
            if Rope.Carrying() then
                Rope.StepTogether(ropes, dt, function(_, what, err) error(what .. ': ' .. tostring(err)) end)
            else
                if Rope.Xpbd and Rope.Xpbd.EndsAll and Rope.Xpbd.On() then
                    -- (as client/main.lua: every rope's step, then all their ends together)
                    for _, rope in pairs(ropes) do
                        if rope.simulated ~= false and not rope.resting then Rope.UpdateRopeBody(rope, dt) end
                    end
                    Rope.Xpbd.EndsAll(ropes, dt)
                else
                    for _, rope in pairs(ropes) do
                        if rope.simulated ~= false and not rope.resting then Rope.UpdateRopePhysics(rope, dt) end
                    end
                end
                Rope.TouchRopes(ropes, dt)
            end
        end
        H.tris = {}
        for _, rope in pairs(ropes) do
            Rope.ApplyRopeLimit(rope, frameDt)
            -- The look, as client/main.lua draws it (awake ropes), and the drawn ropes every frame
            if rope.simulated ~= false and not rope.resting and rope.lookReady then Rope.UpdateRopeVisuals(rope) end
        end
        if Rope.Mesh and Rope.Mesh.DrawPolyRopes then Rope.Mesh.DrawPolyRopes(ropes) end
        H.physics(frameDt)
        if onFrame then onFrame(W.t) end
    end
end

-- ============================================================================
-- Measuring
-- ============================================================================

function H.length(rope)
    local L = 0.0
    for i = 1, #rope.nodes - 1 do L = L + #(rope.nodes[i + 1].position - rope.nodes[i].position) end
    return L
end

function H.natural(rope) return (#rope.nodes - 1) * Rope.LinkLength(rope) end

function H.finite(rope)
    for _, n in ipairs(rope.nodes) do
        local p = n.position
        if p.x ~= p.x or p.y ~= p.y or p.z ~= p.z or math.abs(p.x) > 1e6 or math.abs(p.z) > 1e6 then return false end
    end
    return true
end

function H.maxNodeSpeed(rope, dt)
    local most = 0.0
    for _, n in ipairs(rope.nodes) do
        local s = #(n.position - (n.previousPosition or n.position)) / dt
        if s > most then most = s end
    end
    return most
end

function H.lowest(rope)
    local z = math.huge
    for _, n in ipairs(rope.nodes) do if n.position.z < z then z = n.position.z end end
    return z
end

return H
