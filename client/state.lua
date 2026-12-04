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

    -- Who hangs off which rope: [serverId] = { serverRopeId, nodeIndex }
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

    -- The loop's frame number, for what is read once a frame
    Frame = 0,
}

local cachedServerId = nil
function Rope.MyServerId()
    if not cachedServerId then
        cachedServerId = GetPlayerServerId(PlayerId())
    end
    return cachedServerId
end

function Rope.Util.DebugPrint(...)
    if Config.Debug then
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
