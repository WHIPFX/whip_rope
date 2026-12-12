--[[
    Rope physics: a chain of Verlet nodes held to length by a constraint solver, its ends pinned to what holds them,
    and the pull it puts on what it is tied to. Per-step numbers are tuned for a 1/60 s step and scaled by
    Rope.StepScale, so it feels the same at any frame rate.
]]

local DAMPING = Rope.Const.DAMPING
local REF_DT = Rope.Const.REF_DT

--- A step of `dt` seconds, in 1/60 s steps.
function Rope.StepScale(dt) return (dt or REF_DT) / REF_DT end

--- A share kept each 1/60 s step (`keep`: 0..1), for a step `r` of them long.
function Rope.KeptOver(keep, r) return keep ^ r end

--- A rope's link length: its own, as the server made it, not Config.Rope's.
local function linkOf(rope) return rope.linkLength end
Rope.LinkLength = linkOf

--- A rope's length: its links end to end.
function Rope.LengthOf(rope) return (#rope.nodes - 1) * linkOf(rope) end

-- Hands

local HAND_BONE = 57005   -- SKEL_R_Hand

--- A ped's right hand. The bone index is looked up each time: a ped handle can be reused by a ped whose model numbers
--- bones differently.
function Rope.HandOf(ped)
    return GetWorldPositionOfEntityBone(ped, GetPedBoneIndex(ped, HAND_BONE))
end

function Rope.GetPlayerHandPosition()
    return Rope.HandOf(PlayerPedId())
end

--- Another player's right hand, or nil when they are not on this game (never our own hand instead).
function Rope.GetPlayerHandPositionByServerId(serverId)
    local ped = Rope.PedOf(serverId)
    if not ped then return nil end
    return Rope.HandOf(ped)
end

-- Nodes

function Rope.CreateNode(position, pinned, mass)
    local nodeMass = mass or Config.Physics.DefaultNodeMass
    return {
        position = position,
        previousPosition = vector3(position.x, position.y, position.z),
        pinned = pinned or false,
        mass = nodeMass,
        invMass = 1.0 / nodeMass,
    }
end

--- A rope's `count` nodes, `link` metres apart, hanging straight down from `originPos` (the same on every game).
function Rope.BuildRopeNodes(originPos, count, link)
    local nodes = {}
    for i = 1, count do
        nodes[i] = Rope.CreateNode(originPos - vector3(0, 0, (i - 1) * link), false)
    end
    return nodes
end

--- An end node back to an ordinary node's mass (it carried a car's, or a hanging player's).
function Rope.ResetNodeMass(node)
    if not node then return end
    local m = Config.Physics.DefaultNodeMass or 0.5
    node.mass = m
    node.invMass = 1.0 / m
end

-- How taut it is

-- Stretch is measured against the rope's length, and only counts while the rope is straight (end-to-end distance over
-- length along the nodes): a sagging rope pulls nothing.
function Rope.ComputeRopeTension(rope)
    local nodes = rope.nodes
    local nodeCount = #nodes
    local theoretical = (nodeCount - 1) * linkOf(rope)

    local measured = 0.0
    for i = 1, nodeCount - 1 do
        measured = measured + #(nodes[i + 1].position - nodes[i].position)
    end

    local endpointDistance = #(nodes[nodeCount].position - nodes[1].position)
    local straightness = measured > 0.001 and endpointDistance / measured or 0.0
    local isTaut = straightness >= (Config.Physics.TautThreshold or 0.95)
    local overstretch = math.max(0, endpointDistance - theoretical)

    -- One reused table, refilled each call: read it before the next call
    local t = rope.tensionReading
    if not t then t = {}; rope.tensionReading = t end
    t.endpointDistance = endpointDistance
    t.theoreticalLength = theoretical
    t.measuredLength = measured
    t.straightness = straightness
    t.isTaut = isTaut
    t.overstretch = overstretch
    t.overstretchRatio = isTaut and overstretch / theoretical or 0.0
    return t
end

-- The ends

-- Each end's field names, made once: Rope.EndKey[which].Type is 'originType' or 'tailType'.
local KEYED = { 'Type', 'HeldBy', 'Position', 'Entity', 'Offset', 'Anchor', 'ObjectActivated', 'NetId', 'Mass',
    'StillPos', 'MovedAt', 'PullN', 'PullDir', 'HeldUntil', 'Tension', 'GripFor', 'LastCoupleType', 'CoupleGraceUntil',
    'SmoothedForce', 'Point' }
local KEY = { origin = {}, tail = {} }
for which, t in pairs(KEY) do
    for _, f in ipairs(KEYED) do t[f] = which .. f end
end
Rope.EndKey = KEY

-- Where an end ('origin' / 'tail') is held right now, or nil when it is loose.
local function ResolveEndAnchor(rope, which)
    local K = KEY[which]
    local endType = rope[K.Type]

    if endType == 'held' then
        local heldBy = rope[K.HeldBy]
        -- A rope with `heldAt` ends on the prop in that hand (a pump's hose at its nozzle)
        if rope.opts and rope.opts.heldAt then
            local p = Rope.HeldPropEnd(rope, heldBy)
            if p then return p end
        end
        if heldBy == Rope.MyServerId() then
            return Rope.GetPlayerHandPosition()
        elseif heldBy then
            return Rope.GetPlayerHandPositionByServerId(heldBy)
        end
    elseif endType == 'fixed' then
        return rope[K.Position]
    elseif endType == 'vehicle' or endType == 'object' then
        local entity = rope[K.Entity]
        local off = rope[K.Offset]
        -- This game's copy of a take car gone: back on the real car
        if entity and Rope.CopyOf[entity] and not DoesEntityExist(entity) then entity = Rope.CopyGone(rope, which, entity) end
        if entity and DoesEntityExist(entity) and off then
            return GetOffsetFromEntityInWorldCoords(entity, off.x, off.y, off.z)
        end
        -- A world prop not found on this game yet: where it was tied. Never for one being dragged (it would
        -- catapult the other end).
        if endType == 'object' and not rope[K.ObjectActivated] and rope[K.Point] then
            return rope[K.Point]
        end
    end

    return nil
end
Rope.ResolveEndPoint = ResolveEndAnchor

-- The pull's settings (Config.Coupling, Config.Keep) with their defaults, read once a frame into one reused table; a
-- new Config table is read at once.
local tuned, tunedFrame, tunedFrom, tunedKeep = {}, -1, nil, nil
local function tuning()
    local c, k = Config.Coupling, Config.Keep
    if tunedFrame == Rope.Frame and tunedFrom == c and tunedKeep == k then return tuned end
    tunedFrame, tunedFrom, tunedKeep = Rope.Frame, c, k
    local t = tuned
    c = c or {}
    t.enabled = c.Enabled and true or false
    t.attachGraceMs = tonumber(c.AttachGraceMs) or 400
    t.baseMass = c.BaseMass or 1500.0
    t.steepRope = c.SteepRope or 0.7
    t.groundLift = c.GroundLift or 0.15
    t.freeRolling = c.FreeRolling ~= false
    t.elasticStretch = c.ElasticStretch or 0.15
    t.elasticPull = c.ElasticPull or 5.0
    t.elasticCurve = c.ElasticCurve or 1.0
    t.stiffPull = c.StiffPull or 24.0
    t.stiffCurve = c.StiffCurve or 1.0
    t.maxAccel = c.MaxAcceleration or 20.0
    t.vehicleMaxAccel = c.VehicleMaxAcceleration or 60.0
    t.propMaxAccel = c.PropMaxAcceleration or 20.0
    t.handPull = c.HandPull or 2.0
    t.rebound = c.Rebound or 0.6
    t.stiffRebound = c.StiffRebound or 0.15
    t.damping = c.Damping or 0.7
    t.yankAbsorb = c.YankAbsorb or 0.25
    t.maxDampingBoost = c.MaxDampingBoost or 1.5
    t.forceRise = c.ForceRise or 0.5
    t.forceFall = c.ForceFall or 0.3
    t.hardCatchUp = c.HardCatchUp or 2.0
    t.hardCeiling = math.max(1.0, tonumber(c.HardCeiling) or 2.0)
    t.backstopPull = c.BackstopPull or 40.0
    t.backstopRamp = math.max(c.BackstopRamp or 0.5, 0.01)
    t.beyond = math.max(c.MaxStretch or 1.0, (c.ElasticStretch or 0.15) + 0.5)   -- the backstop starts this far past
    t.pullBack = c.PullBack ~= false
    t.returnSpeed = c.ReturnSpeed or 3.0
    t.returnRate = c.ReturnRate or 1.0
    t.returnAccel = c.ReturnAccel or 6.0
    t.returnPull = c.ReturnPull or 30.0
    t.guessShare = k and tonumber(k.GuessShare) or 0.0
    t.aircraftTwist = tonumber(k and k.AircraftTwist) or 1.0
    t.splitRelease = k and tonumber(k.SplitRelease) or 0.5
    return t
end

--- ResolveEndAnchor, cached once per frame (keyed on Rope.Frame and what the end is tied to).
local function anchorThisFrame(rope, which)
    local K = KEY[which]
    local c = rope[K.Anchor]
    local endType = rope[K.Type]
    local ref = endType == 'held' and rope[K.HeldBy]
        or endType == 'fixed' and rope[K.Position]
        or rope[K.Entity]
    local offset = rope[K.Offset]
    if c and c.frame == Rope.Frame and c.endType == endType and c.ref == ref and c.offset == offset then
        return c.pos
    end
    local pos = ResolveEndAnchor(rope, which)
    if not c then c = {}; rope[K.Anchor] = c end
    c.frame, c.endType, c.ref, c.offset, c.pos = Rope.Frame, endType, ref, offset, pos
    return pos
end
Rope.AnchorThisFrame = anchorThisFrame

--- Does this game move this entity? Only its network owner pulls it, or the games would fight. Cached a frame.
local ownedFrame, owned = -1, {}
local function weMove(entity)
    if Rope.Frame ~= ownedFrame then
        ownedFrame = Rope.Frame
        for e in pairs(owned) do owned[e] = nil end
    end
    local ours = owned[entity]
    if ours == nil then
        if not NetworkGetEntityIsNetworked(entity) then
            ours = true
        else
            ours = NetworkGetEntityOwner(entity) == PlayerId()
        end
        owned[entity] = ours
    end
    return ours
end

--- Does this game run what this end is tied to? A car or prop it moves (weMove), but never a map prop (every game has
--- its own) or a recorded take's copy (the rope never moves it).
local function movesHere(rope, which)
    local K = KEY[which]
    local t = rope[K.Type]
    if t ~= 'vehicle' and t ~= 'object' then return false end
    local entity = rope[K.Entity]
    if not entity or not DoesEntityExist(entity) then return false end
    if not NetworkGetEntityIsNetworked(entity) and (t == 'object' or Rope.CopyOf[entity]) then return false end
    return weMove(entity)
end

--- Has this end's thing been tied long enough to pull (Coupling.AttachGraceMs)? Either end just tied holds both. A new
--- tie (interaction.lua clears LastCoupleType) starts the wait again.
local function graceOver(rope, which, now)
    local K = KEY[which]
    local endType = rope[K.Type]
    if rope[K.LastCoupleType] ~= endType then
        rope[K.LastCoupleType] = endType
        rope[K.CoupleGraceUntil] = now + tuning().attachGraceMs
    end
    return now >= (rope.originCoupleGraceUntil or 0) and now >= (rope.tailCoupleGraceUntil or 0)
end

--- The game's clock, read once a frame (GetGameTimer is the same all through a frame).
local nowFrame, nowMs = -1, 0
function Rope.Now()
    if Rope.Frame ~= nowFrame then nowFrame, nowMs = Rope.Frame, GetGameTimer() end
    return nowMs
end

-- A rope two games move (two driven cars on one rope)
-- Each game sees the other end a ping late, so the rope acts as a strap (nothing given back as the two close), pulls
-- toward where the other end is guessed to be by now, and both games pull along the line halfway between what each sees.

--- How late (s) this game sees what an end is tied to: about the two players' pings for another game's, 0 for ours.
local function lagOf(rope, entity)
    if not entity or weMove(entity) then return 0.0 end
    return Rope.Lag[rope.serverRopeId] or 0.0
end

--- Where an end another game moves is guessed to be by now (its speed over GuessShare of the lag). For the pull only.
local function pullPoint(rope, which, there)
    local share = tuning().guessShare
    if not there or share <= 0.0 then return there end
    local entity = rope[KEY[which].Entity]
    local lag = lagOf(rope, entity) * share
    if lag <= 0.0 or not DoesEntityExist(entity) then return there end
    return there + GetEntityVelocity(entity) * lag
end

local SPAN_AVG_S = 0.5      -- s: this game's span is averaged over about this long before the two are compared
local SPAN_KEEP = 40        -- this game's averages kept to compare with (one each 50 ms: two seconds)
local THEIRS_FOR_MS = 1500  -- the other game's word is used this long after it came
local NO_SHIFT = vector3(0.0, 0.0, 0.0)

--- This game's `span` (from `which`) moved halfway to the other game's (Rope.TheirSpan); keeps rope.spanAvg and spanShift.
local function sharedSpan(rope, which, span, dt)
    local sep = which == 'origin' and span or -span
    local k = 1.0 - math.exp(-(dt or REF_DT) / SPAN_AVG_S)
    local avg = rope.spanAvg and rope.spanAvg + (sep - rope.spanAvg) * k or sep
    local now = Rope.Now()
    rope.spanAvg, rope.spanAvgAt = avg, now
    local hist = rope.spanHist
    if not hist then hist = {}; rope.spanHist = hist end
    if #hist == 0 or now - hist[#hist].at >= 50 then
        hist[#hist + 1] = { at = now, v = avg }
        if #hist > SPAN_KEEP then table.remove(hist, 1) end
    end
    local theirs = Rope.TheirSpan[rope.serverRopeId]
    if not theirs or now - theirs.at > THEIRS_FOR_MS then
        rope.spanShift = NO_SHIFT
        return span
    end
    local made = theirs.at - (Rope.Lag[rope.serverRopeId] or 0.0) * 1000
    local mine = hist[1].v
    for i = #hist, 1, -1 do
        if hist[i].at <= made then mine = hist[i].v break end
    end
    local shift = (theirs.v - mine) * 0.5
    rope.spanShift = shift
    return which == 'origin' and span + shift or span - shift
end

--- What an end is tied to, as something the rope pulls: entity, mass, isVehicle, or nil.
local function bodyOf(rope, which)
    local K = KEY[which]
    local endType = rope[K.Type]
    local isVehicle = endType == 'vehicle'
    -- A networked prop, or a map prop this game woke up to drag (a frozen one is an anchor)
    local isObject = endType == 'object' and (rope[K.NetId] ~= nil or rope[K.ObjectActivated])
    if not isVehicle and not isObject then return nil end
    local entity = rope[K.Entity]
    if not entity or not DoesEntityExist(entity) then return nil end
    if isObject and IsEntityPositionFrozen(entity) then return nil end
    -- A car a Director take drives (or this game's copy of it) follows its recording: it pulls, as a hand does, but is
    -- never pulled
    if isVehicle and (Rope.Driven[rope[K.NetId] or 0] or Rope.CopyOf[entity]) then return nil end
    return entity, rope[K.Mass] or tuning().baseMass, isVehicle
end
Rope.BodyOf = bodyOf

-- Is an end an anchor? Against an anchor (a post, or a body that is still or held) the pull is capped by the
-- puller's own mass, and the backstop's and pull-back's push goes to the end that can move.

local ENDS = Rope.ENDS

-- Where an end's tie point has been: it MOVED when it has gone 15 cm since last seen
local function trackStill(rope, which, at)
    local K = KEY[which]
    local posKey, timeKey = K.StillPos, K.MovedAt
    local seen = rope[posKey]
    if not seen or #(at - seen) > 0.15 then rope[posKey], rope[timeKey] = at, Rope.Now() end
end

--- Still: its tie point has not gone 15 cm in 250 ms (by position: our own push gives a stuck thing speed).
local function isStill(rope, which)
    local movedAt = rope[KEY[which].MovedAt]
    return movedAt ~= nil and Rope.Now() - movedAt > 250
end

--- How hard other ropes tied to `entity` pull it against `myDir` (N), from what each pulled with last.
local function pullAgainst(rope, entity, myDir)
    local against = 0.0
    for _, other in pairs(Rope.System.ropes) do
        if other ~= rope and other.simulated ~= false then
            for _, w in ipairs(ENDS) do
                local W = KEY[w]
                local pull, d = other[W.PullN], other[W.PullDir]
                if other[W.Entity] == entity and pull and pull > 0.0 and d then
                    local c = -(d.x * myDir.x + d.y * myDir.y + d.z * myDir.z)
                    if c > 0.0 then against = against + c * pull end
                end
            end
        end
    end
    return against
end

--- Held by other ropes: they pull it the other way with at least half this one's pull (kept half a second).
local function heldByOthers(rope, which)
    local K = KEY[which]
    local entity = rope[K.Entity]
    local mine, myDir = rope[K.PullN] or 0.0, rope[K.PullDir]
    if not entity or mine <= 0.0 or not myDir then return false end
    local against = pullAgainst(rope, entity, myDir)
    local now, key = Rope.Now(), K.HeldUntil
    if against >= mine * 0.5 then rope[key] = now + 500 end
    if against < mine * 0.1 then rope[key] = nil end
    return now < (rope[key] or 0)
end

-- An aircraft and a vehicle another game moves: twisting from a late picture of the other makes a hanging car spin, so
-- both are pushed nearer their middles (Config.Keep.AircraftTwist of the way out to the tie point).

local function isAircraft(entity)
    local class = GetVehicleClass(entity)
    return class == 15 or class == 16   -- helicopters, planes
end

--- How much of the rope's twist the vehicles at its ends get (1: all). Once a frame.
local function twistOf(rope)
    if rope.twistFrame == Rope.Frame then return rope.twist end
    local twist = 1.0
    local eA = rope.originType == 'vehicle' and rope.originEntity
    local eB = rope.tailType == 'vehicle' and rope.tailEntity
    if eA and eB and DoesEntityExist(eA) and DoesEntityExist(eB) and weMove(eA) ~= weMove(eB)
        and (isAircraft(eA) or isAircraft(eB)) then
        twist = tuning().aircraftTwist
    end
    rope.twist, rope.twistFrame = twist, Rope.Frame
    return twist
end

local HANDBRAKE_AGAIN_MS = 500
local handbrakeOff, handbrakeTidied = {}, 0   -- [car] = when its handbrake was last let off
local NO_OFFSET = vector3(0.0, 0.0, 0.0)

-- A car feels half of any impulse ApplyForceToEntity gives it (a speed set is felt whole). Verlet is tuned to the half;
-- XPBD's pull is newtons and passes `whole`.
local IMPULSE_FELT = 0.5

--- Hand a change in speed (m/s, world axes) to what an end is tied to; `whole`: scaled so a car feels all of it.
local function push(rope, which, entity, isVehicle, wx, wy, wz, whole)
    -- A push that is not a number (a rope whose numbers went bad), or on nothing, never reaches the game's physics
    if wx ~= wx or wy ~= wy or wz ~= wz or not DoesEntityExist(entity) then return end
    if whole and isVehicle then
        local k = 1.0 / IMPULSE_FELT
        wx, wy, wz = wx * k, wy * k, wz * k
    end
    local t = tuning()
    -- A car on its wheels keeps only GroundLift of an upward pull (it never lifts the wrong wheels), unless the rope
    -- is steep
    if isVehicle and wz > 0 then
        local len = math.sqrt(wx * wx + wy * wy + wz * wz)
        if len > 0 and wz / len < t.steepRope and IsVehicleOnAllWheels(entity) then
            wz = wz * t.groundLift
        end
    end
    -- A towed car nobody drives rolls: its handbrake is let off, again every HANDBRAKE_AGAIN_MS at most
    if isVehicle and t.freeRolling then
        local now = Rope.Now()
        local at = handbrakeOff[entity]
        if not at or now - at >= HANDBRAKE_AGAIN_MS or now < at then
            if GetPedInVehicleSeat(entity, -1) == 0 then SetVehicleHandbrake(entity, false) end
            handbrakeOff[entity] = now
            if now - handbrakeTidied > 10000 then
                handbrakeTidied = now
                for e, t in pairs(handbrakeOff) do if now - t > 10000 then handbrakeOff[e] = nil end end
            end
        end
    end
    -- A car: at the tie point's X/Y but the origin's height, so it turns toward the rope without tipping. A prop: at
    -- the tie point itself, so one pulled high tips over. The push is converted into the entity's own frame.
    local fwd, right, up = GetEntityMatrix(entity)
    local lx = wx * right.x + wy * right.y + wz * right.z
    local ly = wx * fwd.x + wy * fwd.y + wz * fwd.z
    local lz = wx * up.x + wy * up.y + wz * up.z
    local offset = rope[KEY[which].Offset] or NO_OFFSET
    local twist = isVehicle and twistOf(rope) or 1.0
    if twist < 1.0 then offset = offset * twist end
    ApplyForceToEntity(entity, 1, lx, ly, lz, offset.x, offset.y, isVehicle and 0.0 or offset.z,
        0, true, true, true, false, true)
end

-- A rope caught on another (Config.RopeContact.Carry): stretch and pull follow its path over where it rests
-- (rope.wrap) rather than the straight line between its ends.

--- How long a caught rope runs from `here` (the `which` end) to `there` through where it rests, and which way it
--- leaves `here`; nil when it rests on nothing.
local function wrapped(rope, which, here, there)
    local w = rope.wrap
    if not w then return nil end
    local near, far = w.first, w.last
    if which == 'tail' then near, far = w.last, w.first end
    local toNear = near - here
    local d = #toNear
    if d < 0.01 then return nil end
    return d + w.inner + #(there - far), toNear / d
end

--- The rope's pull at this stretch (m), as the acceleration it gives a BaseMass car: up to ElasticPull over the first
--- ElasticStretch of its length, then climbing by StiffPull × (metres past it)^StiffCurve without limit.
function Rope.ElasticPull(stretch, naturalLength)
    local t = tuning()
    local give = math.max(naturalLength * t.elasticStretch, 0.01)
    local pull = t.elasticPull
    if stretch <= give then
        return pull * (stretch / give) ^ t.elasticCurve
    end
    return pull + t.stiffPull * (stretch - give) ^ t.stiffCurve
end

--- No pull on this end this step: its smoothed pull eases off.
local function noForce(rope, which, r)
    local K = KEY[which]
    rope[K.SmoothedForce] = (rope[K.SmoothedForce] or 0) * Rope.KeptOver(0.75, r)
    rope[K.PullN] = 0.0
    if which == 'origin' then rope.debugOriginForce = 0 else rope.debugTailForce = 0 end
end

--- The most a thing may be pulled with (m/s²): VehicleMaxAcceleration for a vehicle, PropMaxAcceleration for a prop.
local function mostFor(t, vehicle)
    return vehicle and t.vehicleMaxAccel or t.propMaxAccel
end

-- The pull on what an end is tied to: past its length the rope pulls (Rope.ElasticPull) with one tension on both
-- ends, damped and smoothed, as this step's change in speed. Rope.ApplyRopeLimit does the backstop and the pull back.
local function ApplyAnchorCoupling(rope, which, dt)
    local t = tuning()
    if not t.enabled then return end
    local r = Rope.StepScale(dt)
    local K = KEY[which]

    local entity, mass, isVehicle = bodyOf(rope, which)
    if not entity then return noForce(rope, which, r) end
    ---@cast mass -nil -- bodyOf answers a mass with every entity

    -- Just tied: no pull until the rope settles
    if not graceOver(rope, which, Rope.Now()) then return noForce(rope, which, r) end

    -- A rope only carries a load between two held ends
    local nodes = rope.nodes
    local nodeCount = #nodes
    if not nodes[1].pinned or not nodes[nodeCount].pinned then return noForce(rope, which, r) end
    local here = which == 'origin' and nodes[1].position or nodes[nodeCount].position
    local seenThere = which == 'origin' and nodes[nodeCount].position or nodes[1].position
    local otherEnd = which == 'origin' and 'tail' or 'origin'
    local otherType = rope[KEY[otherEnd].Type]
    -- Another game's end: where it is by now (pullPoint), and on the end this game moves, the line halfway between
    -- what the two games see (sharedSpan)
    local there = pullPoint(rope, otherEnd, seenThere)
    local span = there - here
    local otherEntity, otherMass, otherIsVehicle = bodyOf(rope, otherEnd)
    -- Caught on another rope: as long as the way it runs, pulled toward where it rests
    local pathLength, pathDir = wrapped(rope, which, here, there)
    if not pathLength and otherEntity and not weMove(otherEntity) and weMove(entity) then
        span = sharedSpan(rope, which, span, dt)
    end
    local endpointDist = pathLength or #span
    if endpointDist < 0.001 then return noForce(rope, which, r) end
    local dir = pathDir or span / endpointDist

    local naturalLength = (nodeCount - 1) * linkOf(rope)
    local stretch = endpointDist - naturalLength
    if stretch <= 0 then return noForce(rope, which, r) end

    -- Where the other end has been (is it still?), every step it is taut
    if otherEntity then trackStill(rope, otherEnd, seenThere) end

    -- Two games: a strap, nothing given back once the two close faster than SplitRelease (judged by their speeds)
    if otherEntity and not weMove(otherEntity) then
        local rel = GetEntityVelocity(otherEntity) - GetEntityVelocity(entity)
        local release = t.splitRelease
        if rel.x * dir.x + rel.y * dir.y + rel.z * dir.z < -release then return noForce(rope, which, r) end
    end

    -- The pull on a BaseMass car at this stretch, damped fully as the ends close and a little as they open, at most
    -- MaxDampingBoost times the spring
    local spring = Rope.ElasticPull(stretch, naturalLength)
    local rate = rope.endpointRate or 0.0
    -- Springing back it returns Rebound of the easy stretch's pull and StiffRebound of the rest, so it doesn't fling
    -- the car back
    if rate < -0.05 then
        local easy = math.min(spring, t.elasticPull)
        local past = math.max(math.min(spring, t.maxAccel) - easy, 0.0)
        spring = easy * t.rebound + past * t.stiffRebound
    end
    local damping = t.damping
    if rate > 0 then damping = damping * t.yankAbsorb end
    local base = math.min(spring + rate * damping, spring * t.maxDampingBoost)
    if base <= 0 then return noForce(rope, which, r) end
    local tension = base * t.baseMass   -- newtons

    -- One tension on both ends (Newton)
    local closing = rate < -0.05
    local kg = math.max(mass, 50.0)

    -- The other end is a body only while it moves freely; still, or held by other ropes, it is an anchor
    local otherKg = otherEntity and math.max(otherMass --[[@as number]], 50.0) or nil
    if otherKg and (isStill(rope, otherEnd) or heldByOthers(rope, otherEnd)) then otherKg = nil end

    -- The ceiling: MaxAcceleration on the lighter of the two moving things, never less than a BaseMass car's worth
    local ref = otherKg and math.min(kg, otherKg) or kg
    local ceiling = t.maxAccel * math.max(t.baseMass, ref)
    -- Each thing's own most (mostFor)
    ceiling = math.min(ceiling, mostFor(t, isVehicle) * kg)
    if otherKg then ceiling = math.min(ceiling, mostFor(t, otherIsVehicle) * otherKg) end
    -- A player holding the other end pulls no harder than HandPull
    if otherType == 'held' then ceiling = math.min(ceiling, t.handPull * kg) end
    -- Springing back, the ceiling scales by Rebound too
    if closing then ceiling = ceiling * t.rebound end
    -- The ceiling limits net acceleration: other ropes pulling the other way add to what this one may pull
    if otherType ~= 'held' then ceiling = ceiling + pullAgainst(rope, entity, dir) end
    tension = math.min(tension, ceiling)
    local accel = tension / kg
    -- For /ropedebug (ApplyEndPhysics zeroes it before both ends)
    rope.debugTension = math.max(rope.debugTension or 0, tension)

    -- Quick to rise, gentle to fall (a share of the gap closed each 1/60 s)
    local prev = rope[K.SmoothedForce] or 0
    local smoothing = accel > prev and t.forceRise or t.forceFall
    smoothing = 1.0 - Rope.KeptOver(1.0 - smoothing, r)
    local smoothed = prev + (accel - prev) * smoothing
    rope[K.SmoothedForce] = smoothed
    -- What this end is pulled with, and which way (read by heldByOthers)
    rope[K.PullN], rope[K.PullDir] = smoothed * kg, dir
    if which == 'origin' then rope.debugOriginForce = smoothed else rope.debugTailForce = smoothed end
    -- Too little to bother with (judged on the force, so both ends stop at the same point)
    if smoothed * kg < 0.05 * t.baseMass then return end

    -- Only the game in charge of it moves it, by a·dt
    if not weMove(entity) then return end
    local dv = smoothed * dt
    push(rope, which, entity, isVehicle, dir.x * dv, dir.y * dv, dir.z * dv)
end

-- The rope's length (once a frame, from client/main.lua: entity speeds only change between frames)
-- The backstop: past MaxStretch the opening speed between the ends is removed, shared by mass, at most BackstopPull.
-- The pull back: once nothing holds the rope open, it draws its ends back to slack (ReturnRate per metre stretched,
-- at most ReturnSpeed, built up at ReturnAccel, at most ReturnPull); the spring alone can't, as GTA holds a stopped car
-- on its brakes. A driver on the throttle away from the rope is left to the spring.

--- A car whose driver has the throttle on away from the rope (`away`: the way out from the other end).
local function drivenAway(rope, which, away)
    local K = KEY[which]
    if rope[K.Type] ~= 'vehicle' then return false end
    local entity = rope[K.Entity]
    if not entity or not DoesEntityExist(entity) or GetPedInVehicleSeat(entity, -1) == 0 then return false end
    local throttle = GetVehicleThrottleOffset(entity) or 0.0
    if math.abs(throttle) < 0.1 then return false end
    local fwd = GetEntityForwardVector(entity)
    return throttle * (fwd.x * away.x + fwd.y * away.y + fwd.z * away.z) > 0.05
end

-- This frame's ends for the length limit, in one reused table. For A (the origin) and B (the tail): e what it is tied
-- to, veh a vehicle, v its speed, n the way it is drawn in, inv 1 / its mass, held by other ropes.
local lim = {}
local ZERO = vector3(0.0, 0.0, 0.0)

--- Hand `dv` m/s along `n` to what an end is tied to, if this game moves it: a car pushed; a prop's speed topped up,
--- so it slides upright.
local function draw(rope, which, e, veh, v, n, dv)
    if dv <= 0.0 or not weMove(e) then return end
    if veh then push(rope, which, e, true, n.x * dv, n.y * dv, n.z * dv)
    else SetEntityVelocity(e, v.x + n.x * dv, v.y + n.y * dv, v.z + n.z * dv) end
end

--- Takes `need` m/s out of the ends' opening, shared by mass; each game moves only what it is in charge of.
local function together(rope, need, invOrigin, invTail)
    local share = need / (invOrigin + invTail)
    local eA, eB = lim.eA, lim.eB
    if eA and invOrigin > 0.0 and weMove(eA) then
        local dv, n = share * invOrigin, lim.nA
        push(rope, 'origin', eA, lim.vehA, n.x * dv, n.y * dv, n.z * dv)
    end
    if eB and invTail > 0.0 and weMove(eB) then
        local dv, n = share * invTail, lim.nB
        push(rope, 'tail', eB, lim.vehB, n.x * dv, n.y * dv, n.z * dv)
    end
end

--- A hard length (opts.maxStretch, a pump's hose) passed: one pull, at most BackstopPull on a BaseMass car, draws both
--- ends together by mass; at HardCeiling times maxStretch a prop on it is dragged along. A car driving away from an
--- anchor is never held (the pump tears away instead); an end other ropes hold back takes none of it. Answers whether
--- it pulled.
local function holdHardLength(rope, t, d, naturalLength, hard, opening, dt)
    local L = lim
    local okA = L.eA ~= nil and not L.heldA
    local okB = L.eB ~= nil and not L.heldB
    if okA and L.vehA and not okB and drivenAway(rope, 'origin', -L.nA) then okA = false end
    if okB and L.vehB and not okA and drivenAway(rope, 'tail', -L.nB) then okB = false end
    if not (okA or okB) then return false end
    -- Closes back inside the length at up to HardCatchUp m/s faster, from the ends' speeds each frame (never
    -- accumulated, or a prop far past the length is thrown at the car)
    local catchUp = math.min((d - naturalLength * (1.0 + hard)) * 5.0, t.hardCatchUp)
    local close = math.max(opening + catchUp, 0.0)
    local wA, wB = okA and L.invA or 0.0, okB and L.invB or 0.0
    -- The impulse that closes it this frame (kg m/s), at most the hose's strongest pull for this frame
    local jFull = close / (wA + wB)
    local j = math.min(jFull, t.backstopPull * t.baseMass * dt)
    local dvA, dvB = j * wA, j * wB
    -- At the ceiling a prop on it makes up what the pull could not (dragged whatever it weighs); with no prop on it,
    -- the pull has no limit
    local ceiling = naturalLength * (1.0 + hard * t.hardCeiling)
    if j < jFull and d >= ceiling then
        local short = (jFull - j) * (wA + wB)
        local propA, propB = okA and not L.vehA, okB and not L.vehB
        if propA and not propB then dvA = dvA + short
        elseif propB and not propA then dvB = dvB + short
        else dvA, dvB = jFull * wA, jFull * wB end
    end
    if okA then draw(rope, 'origin', L.eA, L.vehA, L.vA, L.nA, dvA) end
    if okB then draw(rope, 'tail', L.eB, L.vehB, L.vB, L.nB, dvB) end
    rope.debugLimitDv = dvA + dvB
    return true
end

--- The pull back: not while opening, while a driver pulls away, while both travel together, or between two games.
--- `returning`: its speed so far.
local function pullBack(rope, t, d, naturalLength, opening, returning, dt)
    local L = lim
    if not t.pullBack or opening > 0.1 then return end
    if L.eA and L.eB and weMove(L.eA) ~= weMove(L.eB) then return end
    if drivenAway(rope, 'origin', -L.nA) or drivenAway(rope, 'tail', -L.nB) then return end
    local returnSpeed = t.returnSpeed
    if math.max(#L.vA, #L.vB) > returnSpeed + 1.5 then return end
    -- Never pushes something other ropes hold, or a stuck prop; a still car is pushed (GTA holds it on its brakes)
    local inO, inT = L.heldA and 0.0 or L.invA, L.heldB and 0.0 or L.invB
    if inO > 0.0 and inT > 0.0 then
        local stuckA = rope.originType == 'object' and isStill(rope, 'origin')
        local stuckB = rope.tailType == 'object' and isStill(rope, 'tail')
        if stuckA ~= stuckB then
            if stuckA then inO = 0.0 else inT = 0.0 end
        end
    end
    if inO + inT <= 0.0 then return end
    local target = math.min(returnSpeed, t.returnRate * (d - naturalLength))
    -- Speed builds at ReturnAccel from the current closing speed, so against GTA's brakes the push grows until it wins
    local closingNow = -opening
    local cmd = math.min(target, math.max(returning or 0.0, closingNow) + t.returnAccel * dt)
    rope.returnCmd, rope.returnAt = cmd, Rope.Now()
    local need = math.min(cmd - closingNow, t.returnPull * dt)
    if need <= 0.0 then return end
    rope.debugReturnDv = need
    together(rope, need, inO, inT)
end

function Rope.ApplyRopeLimit(rope, frameDt)
    -- Classic's own (client/classic.lua)
    if Rope.UseClassic() then return Rope.Classic.ApplyRopeLimit(rope, frameDt) end
    -- The XPBD engine holds the rope to its length inside its own solve (client/xpbd.lua)
    if Rope.Xpbd.On() then
        rope.debugLimitDv, rope.debugReturnDv = 0, 0
        return
    end
    local t = tuning()
    if not t.enabled then return end
    rope.debugLimitDv, rope.debugReturnDv = 0, 0
    -- The pull back's speed so far: kept over a frame or two off, started afresh after longer
    local returning = rope.returnCmd and Rope.Now() - (rope.returnAt or 0) < 300 and rope.returnCmd or nil
    -- Held by a player: players are never pulled; the spring does the pulling by hand
    if rope.originType == 'held' or rope.tailType == 'held' then return end
    local now = Rope.Now()
    if now < (rope.originCoupleGraceUntil or 0) or now < (rope.tailCoupleGraceUntil or 0) then return end

    local a = anchorThisFrame(rope, 'origin')
    local b = anchorThisFrame(rope, 'tail')
    if not a or not b then return end
    a, b = pullPoint(rope, 'origin', a), pullPoint(rope, 'tail', b)   -- another game's end: where it is by now
    local eA, mA, vehA = bodyOf(rope, 'origin')
    local eB, mB, vehB = bodyOf(rope, 'tail')
    if not eA and not eB then return end
    -- How long it is, and which way each end is drawn in (nA the origin, nB the tail): toward each other, or, caught
    -- on another rope, toward where it rests
    local d, nA, nB = wrapped(rope, 'origin', a, b)
    if d then
        local _, toward = wrapped(rope, 'tail', b, a)
        if toward then nB = toward else d = nil end
    end
    if not d then
        local span = b - a
        -- Two games: the line halfway between what the two see (sharedSpan)
        if eA and eB and weMove(eA) ~= weMove(eB) then span = span + (rope.spanShift or NO_SHIFT) end
        d = #span
        if d < 0.001 then return end
        nA = span / d
        nB = -nA
    end
    ---@cast nA -nil -- both set by here, one way or the other
    ---@cast nB -nil
    local naturalLength = (#rope.nodes - 1) * linkOf(rope)
    if d <= naturalLength then return end
    local invA = eA and 1.0 / math.max(mA --[[@as number]], 50.0) or 0.0
    local invB = eB and 1.0 / math.max(mB --[[@as number]], 50.0) or 0.0
    local vA = eA and GetEntityVelocity(eA) or ZERO
    local vB = eB and GetEntityVelocity(eB) or ZERO
    -- How fast it is getting longer: each end moving away from the way it is drawn in
    local opening = -(vA.x * nA.x + vA.y * nA.y + vA.z * nA.z) - (vB.x * nB.x + vB.y * nB.y + vB.z * nB.z)
    local dt = math.min(math.max(frameDt or REF_DT, 0.001), 0.1)
    local heldA, heldB = eA and heldByOthers(rope, 'origin'), eB and heldByOthers(rope, 'tail')
    local L = lim
    L.eA, L.vehA, L.vA, L.nA, L.invA, L.heldA = eA, vehA, vA, nA, invA, heldA
    L.eB, L.vehB, L.vB, L.nB, L.invB, L.heldB = eB, vehB, vB, nB, invB, heldB

    local hard = rope.opts and tonumber(rope.opts.maxStretch)
    if hard and d > naturalLength * (1.0 + hard) and holdHardLength(rope, t, d, naturalLength, hard, opening, dt) then
        return
    end

    -- Two bodies, one held by other ropes (or still) and the other not: the backstop all goes to the one that moves
    if eA and eB then
        if heldA ~= heldB then
            if heldA then invA = 0.0 else invB = 0.0 end
        else
            local stillA, stillB = isStill(rope, 'origin'), isStill(rope, 'tail')
            if stillA ~= stillB then
                if stillA then invA = 0.0 else invB = 0.0 end
            end
        end
    end

    -- The backstop: remove the opening speed, at most BackstopPull, ramping in over BackstopRamp metres, at least 0.5
    -- past the easy give. It only resists; drawing back is the pull back's job.
    local limit = naturalLength * (1.0 + t.beyond)
    if d > limit and opening > 0.0 and invA + invB > 0.0 then
        local ramp = math.min((d - limit) / t.backstopRamp, 1.0)
        local need = math.min(opening, t.backstopPull * ramp * dt)
        rope.debugLimitDv = need
        return together(rope, need, invA, invB)
    end

    return pullBack(rope, t, d, naturalLength, opening, returning, dt)
end

-- Pins each end to whatever holds it; with withCoupling, also pulls what it is tied to (over this step's `dt`).
local function ApplyEndPhysics(rope, withCoupling, dt)
    local nodes = rope.nodes
    local originNode, tailNode = nodes[1], nodes[#nodes]
    if not originNode or not tailNode then return end

    local originPos = anchorThisFrame(rope, 'origin')
    local tailPos = anchorThisFrame(rope, 'tail')

    -- A pinned end forgets the ground it last lay on, or its neighbour keeps using that stale floor
    if originPos then
        originNode.position, originNode.previousPosition, originNode.pinned = originPos, originPos, true
        originNode.ground = nil
    else
        originNode.pinned = false
    end
    if tailPos then
        tailNode.position, tailNode.previousPosition, tailNode.pinned = tailPos, tailPos, true
        tailNode.ground = nil
    else
        tailNode.pinned = false
    end

    if withCoupling then
        -- How fast the ends open (+) or close (-), m/s, over the time since they last moved (once a frame)
        local a, b = nodes[1].position, nodes[#nodes].position
        local pathLength = wrapped(rope, 'origin', a, b)
        local endpointDist = pathLength or #(b - a)
        if (pathLength ~= nil) ~= (rope.rateWrapped == true) then
            rope.rateWrapped = pathLength ~= nil
            rope.prevEndpointDist, rope.rateTime = endpointDist, 0.0
        end
        local prevDist = rope.prevEndpointDist or endpointDist
        rope.rateTime = (rope.rateTime or 0.0) + (dt or REF_DT)
        if math.abs(endpointDist - prevDist) > 1e-5 then
            rope.endpointRate = (endpointDist - prevDist) / rope.rateTime
            rope.prevEndpointDist, rope.rateTime = endpointDist, 0.0
        elseif rope.rateTime > 0.1 then
            rope.endpointRate = 0.0
            rope.prevEndpointDist = endpointDist
        end

        rope.debugTension = 0   -- each end below writes what it pulls with
        ApplyAnchorCoupling(rope, 'origin', dt or REF_DT)
        ApplyAnchorCoupling(rope, 'tail', dt or REF_DT)
    end

    if not originPos or not tailPos then return end

    -- For /ropedebug only, while its overlay is up
    if not Rope.DebugShown then return end
    local tension = Rope.ComputeRopeTension(rope)
    rope.debugRopeLength = tension.theoreticalLength
    rope.debugActualLength = tension.measuredLength
    rope.debugDistance = tension.endpointDistance
    rope.debugStraightness = tension.straightness
    rope.debugOverstretch = tension.overstretch
end

-- Someone hanging off it

-- Their weight: a little extra gravity on the node they hang from, so the rope sags under them.
local function ApplyHangingNodeForces(rope, deltaTime)
    local serverRopeId = rope.serverRopeId
    if not serverRopeId then return end
    local extra = Config.Physics.Gravity * ((Config.PlayerHang.ExtraWeight or 2.0) * deltaTime * deltaTime)
    for _, hangData in pairs(Rope.HangingPlayers) do
        if hangData.serverRopeId == serverRopeId then
            local node = rope.nodes[hangData.nodeIndex]
            if node and not node.pinned then
                node.position = node.position + extra
            end
        end
    end
end

--- The node a hanging player is on: heavier to the solver, within reason (Config.PlayerHang.SolverMass).
function Rope.SetHangingNodeMass(node)
    if not node then return end
    local m = Config.PlayerHang.SolverMass or 5.0
    node.mass = m
    node.invMass = 1.0 / m
end

-- One step (`deltaTime`: the frame's time, or a share of a slow frame's), in four parts so ropes against each other
-- (client/contact.lua) can be held apart between passes. Rope.UpdateRopePhysics is all four in turn.

--- The ends pinned, people and explosions, and every node moved on by its speed and gravity.
function Rope.StepBegin(rope, deltaTime)
    -- The XPBD engine (client/xpbd.lua) steps the rope its own way in the same four parts
    if Rope.Xpbd.On() then return Rope.Xpbd.Begin(rope, deltaTime) end
    if rope.engine ~= 'verlet' then
        -- Switched from another engine: the nodes are shared, its solve state is not
        rope.engine, rope.xp = 'verlet', nil
    end
    local r = Rope.StepScale(deltaTime)
    -- The ends pinned first (no pull until the constraints have run)
    ApplyEndPhysics(rope, false)

    local cost = WhipCost.start()
    Rope.ApplyPlayerInteraction(rope, deltaTime)
    Rope.ApplyExplosionInteraction(rope, deltaTime)
    Rope.Swing.Push(rope, deltaTime)
    Rope.Grip.PinClassic(rope)
    ApplyHangingNodeForces(rope, deltaTime)
    WhipCost.stop('rope: step, people + explosions', cost)

    cost = WhipCost.start()
    local nodes = rope.nodes
    local nodeCount = #nodes
    -- Time-corrected Verlet: speed carried on by this step's length over the last one's, so uneven steps don't fling it
    local gStep = Config.Physics.Gravity * (deltaTime * deltaTime)
    local carry = math.min(math.max(deltaTime / (rope.lastStepDt or deltaTime), 0.5), 2.0)
        * Rope.KeptOver(Config.Physics.Damping or DAMPING, r)
    rope.lastStepDt = deltaTime
    for i = 1, nodeCount do
        local node = nodes[i]
        if not node.pinned then
            local p = node.position
            local velocity = (p - node.previousPosition) * carry
            node.previousPosition = p
            node.position = p + velocity + gStep
        end
    end

    -- How each link shares a correction, once per step (Rope.StepSolve).
    -- M: 1 both move (by W1 / W2), 2 only the first, 3 only the second, 0 neither.
    local lastNode = nodeCount - 1
    local M, W1, W2 = rope.solveM or {}, rope.solveW1 or {}, rope.solveW2 or {}
    rope.solveM, rope.solveW1, rope.solveW2 = M, W1, W2
    for i = 1, lastNode do
        local n1, n2 = nodes[i], nodes[i + 1]
        local pin1, pin2 = n1.pinned, n2.pinned
        if not pin1 and not pin2 then
            local inv1, inv2 = n1.invMass or 2.0, n2.invMass or 2.0
            local total = inv1 + inv2
            if total > 0.0001 then
                M[i], W1[i], W2[i] = 1, inv1 / total, inv2 / total
            else
                M[i] = 0
            end
        elseif not pin1 then
            M[i] = 2
        elseif not pin2 then
            M[i] = 3
        else
            M[i] = 0
        end
    end
    WhipCost.stop('rope: step, solver', cost)
end

--- Constraint passes `from` to `to`: each link pulls its nodes back to length, all of a stretch, 30% of a squash.
function Rope.StepSolve(rope, from, to)
    if Rope.Xpbd.On() then return Rope.Xpbd.Solve(rope, from, to) end
    local cost = WhipCost.start()
    local nodes = rope.nodes
    local nodeCount = #nodes
    local lastNode = nodeCount - 1
    local segLen = linkOf(rope)
    local M, W1, W2 = rope.solveM, rope.solveW1, rope.solveW2
    local P = rope.solveP or {}
    rope.solveP = P
    for i = 1, nodeCount do P[i] = nodes[i].position end
    for _ = from, to do
        for i = 1, lastNode do
            local p1, p2 = P[i], P[i + 1]
            local delta = p2 - p1
            local distance = #delta
            if not (distance < 0.001) then   -- `not <`, not `>=`: a NaN distance is not skipped
                local difference = (segLen - distance) / distance
                local correctionStrength = distance < segLen and 0.3 or 1.0
                local m = M[i]
                if m == 1 then
                    local correction = delta * (difference * correctionStrength)
                    P[i] = p1 - correction * W1[i]
                    P[i + 1] = p2 + correction * W2[i]
                elseif m == 2 then
                    P[i] = p1 - delta * (difference * correctionStrength)
                elseif m == 3 then
                    P[i + 1] = p2 + delta * (difference * correctionStrength)
                end
            end
        end
    end
    for i = 1, nodeCount do nodes[i].position = P[i] end
    WhipCost.stop('rope: step, solver', cost)
end

--- The snap-back of a taut rope let go, then the ground and the walls.
function Rope.StepWorld(rope, deltaTime)
    if Rope.Xpbd.On() then return Rope.Xpbd.World(rope, deltaTime) end
    local r = Rope.StepScale(deltaTime)
    local nodes = rope.nodes
    local nodeCount = #nodes
    local cost = WhipCost.start()
    -- A taut rope let go springs back a little
    if Config.Physics.EnergyStorageEnabled then
        local tension = Rope.ComputeRopeTension(rope)
        local currentTension = tension.overstretchRatio
        -- No reading before: no change, rather than all of it at once
        local tensionDelta = currentTension - (rope.prevTension or currentTension)

        if tensionDelta > 0.001 and currentTension > 0.05 then
            rope.storedEnergy = rope.storedEnergy + tensionDelta * Config.Physics.EnergyAccumulationRate * 10.0
            if currentTension > rope.peakTension then rope.peakTension = currentTension end
        end
        rope.prevTension = currentTension

        if currentTension < rope.peakTension * Config.Physics.SnapBackThreshold and rope.storedEnergy > 0.1 then
            rope.isSnapBackActive = true
        end

        -- Not while it rests on another rope: it would straighten itself through it
        if rope.isSnapBackActive and rope.storedEnergy > 0.05 and not rope.wrap then
            local snapForce = rope.storedEnergy * Config.Physics.SnapBackMultiplier
            for i = 2, nodeCount - 1 do
                local node = nodes[i]
                if not node.pinned then
                    local toCenter = (nodes[i - 1].position + nodes[i + 1].position) * 0.5 - node.position
                    local d = #toCenter
                    if d > 0.01 then
                        -- At most to the midpoint (or it jitters); by deltaTime × r, the same a second at any step
                        node.position = node.position
                            + toCenter * math.min(1.0, snapForce * node.invMass * deltaTime * r / d)
                    end
                end
            end
            rope.storedEnergy = rope.storedEnergy * Rope.KeptOver(Config.Physics.EnergyDecayRate, r)
        else
            rope.isSnapBackActive = false
        end

        if currentTension < 0.02 then
            rope.peakTension = rope.peakTension * Rope.KeptOver(0.98, r)
            rope.storedEnergy = rope.storedEnergy * Rope.KeptOver(0.99, r)
        end
    end
    WhipCost.stop('rope: step, solver', cost)

    -- The ground and walls have the last word
    cost = WhipCost.start()
    Rope.ApplyWorldCollision(rope, deltaTime)
    WhipCost.stop('rope: step, ground + walls', cost)
end

--- The ends pinned again, and the settled rope's pull on what it is tied to (once a step).
function Rope.StepEnds(rope, deltaTime)
    if Rope.Xpbd.On() then return Rope.Xpbd.Ends(rope, deltaTime) end
    local cost = WhipCost.start()
    ApplyEndPhysics(rope, true, deltaTime)
    WhipCost.stop('rope: step, ends + pull', cost)
end

--- How many passes Rope.StepSolve takes in a step of `dt`: the constraint passes, or XPBD's substeps.
function Rope.SolvePasses(dt)
    if Rope.Xpbd.On() then return Rope.Xpbd.Passes(dt) end
    return math.max(1, math.floor(tonumber(Config.Physics.ConstraintIterations) or Rope.Const.CONSTRAINT_ITERATIONS))
end

function Rope.UpdateRopePhysics(rope, deltaTime)
    -- Classic's own step (client/classic.lua)
    if Rope.UseClassic() then return Rope.ClassicStep(rope, deltaTime) end
    Rope.StepBegin(rope, deltaTime)
    Rope.StepSolve(rope, 1, Rope.SolvePasses(deltaTime))
    Rope.StepWorld(rope, deltaTime)
    Rope.StepEnds(rope, deltaTime)
end

--- A rope's step but its ends (XPBD settles every rope's ends together after: Rope.Xpbd.EndsAll).
function Rope.UpdateRopeBody(rope, deltaTime)
    Rope.StepBegin(rope, deltaTime)
    Rope.StepSolve(rope, 1, Rope.SolvePasses(deltaTime))
    Rope.StepWorld(rope, deltaTime)
end

-- Shared with client/xpbd.lua: where the ends are, what moves what, the two-games line, and handing GTA a push
Rope.Phys = {
    anchorThisFrame = anchorThisFrame,
    bodyOf = bodyOf,
    weMove = weMove,
    movesHere = movesHere,
    graceOver = graceOver,
    pullPoint = pullPoint,
    sharedSpan = sharedSpan,
    trackStill = trackStill,
    isStill = isStill,
    drivenAway = drivenAway,
    pullAgainst = pullAgainst,
    heldByOthers = heldByOthers,
    push = push,
    IMPULSE_FELT = IMPULSE_FELT,   -- the share of an impulse a car feels
}
