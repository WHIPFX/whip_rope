--[[
    The `Rope` namespace every client file shares (loaded first). A rope (Rope.System.ropes[id]):
    {
        id = number,                  -- the server's id, and its key
        serverRopeId = number,        -- the same id
        nodes = { { position, previousPosition, pinned, mass, invMass }, ... },
        linkLength = number,          -- m between nodes, the server's for this rope (Rope.LinkLength)
        lookStyle, lookReady, propsLoading, props, segments, gtaRope,   -- how it is drawn (client/visuals.lua)
        isLocallyOwned = boolean,     -- this game's player put it out
        ownerServerId = number,
        createdAt = number,

        -- Each end: the same fields with an 'origin' or 'tail' prefix
        originType = 'held' | 'free' | 'fixed' | 'vehicle' | 'object',
        originHeldBy = number|nil,    -- the server id of whoever holds it
        originPosition = vector3|nil, -- where a fixed end is
        originEntity = number|nil,    -- the car or prop it is tied to, on this game
        originNetId = number|nil,
        originOffset = vector3|nil,   -- where on it, in its own space
        originMass = number|nil,      -- read on this game, or originGivenMass
        originGivenMass = number|nil, -- a prop's weight from the resource that tied it
        originWorldPos = vector3|nil, -- a map prop's own spot (it has no network id)
        originObjectModel = number|nil,
        originObjectActivated = boolean, -- a map prop this game woke up to be dragged

        peakTension, prevTension, storedEnergy, isSnapBackActive,   -- its stored spring (the snap-back)
    }
]]

Rope = {
    System = {
        ropes = {},              -- [serverRopeId] = rope
        recentExplosions = {},   -- { { position, time }, ... }
    },

    -- Who hangs off which rope: [serverId] = { serverRopeId, nodeIndex, at }. `at`: where along the rope, in nodes
    -- (2.5: halfway between nodes 2 and 3); `nodeIndex` the node nearest it, which takes their weight. Climbing
    -- moves `at` (client/climb.lua).
    HangingPlayers = {},

    -- s: how late this game sees the other end of a rope two games move: [serverRopeId] = s (client/keep.lua)
    Lag = {},

    -- Where the other game sees the tail from the origin on those ropes: [serverRopeId] = { v = vector3, at = when }
    TheirSpan = {},

    -- Cars a recorded drive moves on this game: [netId] = true. The rope never pulls them.
    Driven = {},

    -- Local copies of take cars: Copies[real car] = its copy, CopyOf[copy] = the real car. A rope tied to the real
    -- car is drawn on its copy and never pulls it.
    Copies = {},
    CopyOf = {},

    -- Stand-in peds for hanging players: [serverId] = { ped, realPed } (our ragdoll hang: { ped = realPed, own = true })
    Clones = {},

    -- We hang as a ragdoll, our own ped the body on the rope
    HangOwnBody = false,

    -- Who is about, looked at every Config.PlayerInteraction.PedCacheInterval
    PedCache = {
        peds = {},       -- { { ped, x, y, z }, ... }
        lastUpdate = 0,
        updateInterval = Config.PlayerInteraction.PedCacheInterval,
    },

    -- Read every step
    Const = {
        DAMPING = Config.Physics.Damping,
        CONSTRAINT_ITERATIONS = Config.Physics.ConstraintIterations,
        -- s: the longest step (a slower frame is split), and what per-step numbers are tuned for (Rope.StepScale)
        REF_DT = 1.0 / 60.0,
        MAX_STEPS = 4,   -- most steps in one frame: a longer hitch drops its backlog
        IDLE_MS = 1000,  -- ms: how long the slow loops sleep while no rope exists
    },

    Util = {},
    UI = {},   -- client/ui.lua: whip's prompts and the hint capsule

    -- A rope's two ends, for loops over them (never changed)
    ENDS = { 'origin', 'tail' },

    -- [ped] = serverRopeId: a stand-in hanging off that rope, which it never pushes (its body is just under the hand)
    OnRope = {},

    Geo = {},   -- vector helpers every file shares (below)

    -- The loop's frame number, for what is read once a frame
    Frame = 0,
}

-- ============================================================================
-- Geometry
-- ============================================================================

local Geo = Rope.Geo
local EPS = 1e-9

function Geo.dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
local dot = Geo.dot

function Geo.cross(a, b) return vector3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) end

function Geo.clamp01(v) if v < 0.0 then return 0.0 elseif v > 1.0 then return 1.0 end return v end
local clamp01 = Geo.clamp01

--- The nearest points of segments p1-q1 and p2-q2, as how far along each (0..1).
function Geo.nearest(p1, q1, p2, q2)
    local d1, d2, rr = q1 - p1, q2 - p2, p1 - p2
    local a, e, f = dot(d1, d1), dot(d2, d2), dot(d2, rr)
    if a <= EPS and e <= EPS then return 0.0, 0.0 end
    if a <= EPS then return 0.0, clamp01(f / e) end
    local c = dot(d1, rr)
    if e <= EPS then return clamp01(-c / a), 0.0 end
    local b = dot(d1, d2)
    local denom = a * e - b * b
    local s = denom > EPS and clamp01((b * f - c * e) / denom) or 0.0
    local t = (b * s + f) / e
    if t < 0.0 then
        return clamp01(-c / a), 0.0
    elseif t > 1.0 then
        return clamp01((b - c) / a), 1.0
    end
    return s, t
end

--- A rope's box, `pad` m all round: { x0, y0, z0, x1, y1, z1 }, into `out` when given.
function Geo.boxOf(nodes, pad, out)
    local p = nodes[1].position
    local x0, y0, z0, x1, y1, z1 = p.x, p.y, p.z, p.x, p.y, p.z
    for i = 2, #nodes do
        p = nodes[i].position
        local x, y, z = p.x, p.y, p.z
        if x < x0 then x0 = x elseif x > x1 then x1 = x end
        if y < y0 then y0 = y elseif y > y1 then y1 = y end
        if z < z0 then z0 = z elseif z > z1 then z1 = z end
    end
    out = out or {}
    out[1], out[2], out[3], out[4], out[5], out[6] = x0 - pad, y0 - pad, z0 - pad, x1 + pad, y1 + pad, z1 + pad
    return out
end

function Geo.boxesMeet(a, b)
    return a[1] <= b[4] and b[1] <= a[4] and a[2] <= b[5] and b[2] <= a[5] and a[3] <= b[6] and b[3] <= a[6]
end

-- ============================================================================
-- Shared lookups
-- ============================================================================

--- An end's node: the first for 'origin', the last for 'tail'.
function Rope.EndNode(rope, which)
    return which == 'origin' and rope.nodes[1] or rope.nodes[#rope.nodes]
end

--- Where on the rope someone hangs: the point `at` along it, between two nodes (their node, with no `at`). nil when
--- the rope has no such node.
function Rope.HangPoint(rope, hangData)
    local at = hangData.at or hangData.nodeIndex
    local i = math.floor(at)
    local a, b = rope.nodes[i], rope.nodes[i + 1]
    if not a then return nil end
    if not b or at == i then return a.position end
    return a.position + (b.position - a.position) * (at - i)
end

function Rope.OtherEnd(which)
    return which == 'origin' and 'tail' or 'origin'
end

--- The entity of a network id on this game, or nil (none, not here, or gone).
function Rope.EntityOfNet(netId)
    netId = tonumber(netId)
    if not netId or netId <= 0 or not NetworkDoesNetworkIdExist(netId) then return nil end
    local e = NetworkGetEntityFromNetworkId(netId)
    if not e or e == 0 or not DoesEntityExist(e) then return nil end
    return e
end

local cachedServerId = nil
function Rope.MyServerId()
    if not cachedServerId then
        cachedServerId = GetPlayerServerId(PlayerId())
    end
    return cachedServerId
end

--- A line in F8 with Config.Debug, or for yourself while /ropedebug's overlay is up.
function Rope.Util.DebugPrint(...)
    if Config.Debug or Rope.DebugShown then
        print('[whip_rope]', ...)
    end
end

--- A toast through whip (nothing when whip_core is down).
function Rope.Util.Notify(msg, kind)
    Whip.core:Notify(msg, kind or 'info')
end

function Rope.GetRopeByServerId(serverRopeId)
    return Rope.System.ropes[serverRopeId]
end

function Rope.IsPlayerHanging()
    return Rope.HangingPlayers[Rope.MyServerId()] ~= nil
end

--- Is any rope here awake (near, or not yet checked)? With every rope asleep the slow loops idle.
---@return boolean
function Rope.AnyAwake()
    for _, rope in pairs(Rope.System.ropes) do
        if rope.simulated ~= false then return true end
    end
    return false
end

--- Step a resting rope again from the next frame: for anything that moves its nodes from outside the step.
function Rope.WakeRope(rope)
    rope.resting, rope.stillSince = nil, nil
end

--- The rope end this player holds: rope, its key, 'origin' | 'tail', or nil. A locked rope's end is its resource's
--- thing in the hand, not a held rope.
function Rope.MyHeld()
    local me = Rope.MyServerId()
    for key, rope in pairs(Rope.System.ropes) do
        if not (rope.opts and rope.opts.locked) then
            if rope.originType == 'held' and rope.originHeldBy == me then return rope, key, 'origin' end
            if rope.tailType == 'held' and rope.tailHeldBy == me then return rope, key, 'tail' end
        end
    end
    return nil
end

--- A player's ped on this game, or nil (GetPlayerPed(-1) would be our own for someone out of range).
function Rope.PedOf(serverId)
    if serverId == Rope.MyServerId() then return PlayerPedId() end
    local player = GetPlayerFromServerId(serverId)
    if player == -1 then return nil end
    local ped = GetPlayerPed(player)
    if not ped or ped == 0 or not DoesEntityExist(ped) then return nil end
    return ped
end
