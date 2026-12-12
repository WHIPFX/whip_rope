--[[
    What a player does with a rope: take an end, put it down, let it go, tie it, hang off it, coil it up.
    Each action changes the rope here at once and tells the server, which tells every game or sends the real rope
    back (whip_rope:correction). Every end change goes through Rope.ApplyEnd.
]]

local DebugPrint = Rope.Util.DebugPrint
local Notify = Rope.Util.Notify

-- What an end is (cleared and set again whenever it changes), after its 'origin' / 'tail' prefix
local END_STATE = { 'HeldBy', 'Position', 'Entity', 'NetId', 'Offset', 'Edge', 'Mass', 'GivenMass', 'WorldPos',
                     'ObjectModel', 'Point', 'LocalTo', 'MissingSince', 'Still', 'Tied' }

local function v3(t)
    if type(t) ~= 'table' and type(t) ~= 'vector3' then return nil end
    if not t.x or not t.y or not t.z then return nil end
    return vector3(t.x + 0.0, t.y + 0.0, t.z + 0.0)
end

-- How heavy things are (read on this game, never sent)

local CLASS_MASS = {
    [0] = 1200, [1] = 1400, [2] = 1600, [3] = 1300, [4] = 1500, [5] = 1400, [6] = 1300, [7] = 1200,
    [8] = 500, [9] = 1800, [10] = 2500, [11] = 2000, [12] = 2200, [13] = 100, [14] = 5000,
    [15] = 3000, [16] = 5000, [17] = 2000, [18] = 2500, [19] = 3000, [20] = 3500, [21] = 8000,
}

function Rope.GetVehicleMass(vehicle)
    local mass = GetVehicleHandlingFloat(vehicle, 'CHandlingData', 'fMass')
    if mass and mass > 0 then return mass end
    return CLASS_MASS[GetVehicleClass(vehicle)] or 1500
end

--- A guess (the game can't read a prop's weight): a frozen prop is an anchor; anything else about 100 kg per
--- cubic metre of its box.
function Rope.GetObjectMass(object)
    if IsEntityPositionFrozen(object) then return 10000.0 end
    local min, max = GetModelDimensions(GetEntityModel(object))
    local size = max - min
    return math.max(50.0, size.x * size.y * size.z * 100.0)
end

-- What an end is tied to, on this game

-- A map prop has no network id: every game finds its own copy, by model, where it stood.
local function FindWorldProp(model, worldPos)
    if not model or not worldPos then return nil end
    local found = GetClosestObjectOfType(worldPos.x, worldPos.y, worldPos.z, 1.5, model, false, false, false)
    if found and found ~= 0 and DoesEntityExist(found) then return found end
    return nil
end

-- An unfrozen map prop is made draggable and kept from being culled (each game moves its own copy); a frozen one is
-- an anchor, left alone.
local function WakeWorldProp(object)
    if IsEntityPositionFrozen(object) then return false end
    local ok = pcall(function()
        SetEntityAsMissionEntity(object, true, true)
        SetEntityDynamic(object, true)
        SetEntityLodDist(object, 500)
        ActivatePhysics(object)
    end)
    return ok
end

-- A car only this game has (not networked): the nearest of its model to where it was tied
local LOCAL_CAR_REACH = 1.5   -- m

local function FindLocalVehicle(model, worldPos)
    if not model or not worldPos then return nil end
    local best, bestD = nil, LOCAL_CAR_REACH
    for _, veh in ipairs(GetGamePool('CVehicle')) do
        if GetEntityModel(veh) == model and not NetworkGetEntityIsNetworked(veh) then
            local d = #(GetEntityCoords(veh) - worldPos)
            if d < bestD then best, bestD = veh, d end
        end
    end
    return best
end

--- An `edge` end's offset: the car's nose ('front') or tail ('back'), a third of the way up, from its model.
local function edgeOffset(entity, edge)
    local mn, mx = GetModelDimensions(GetEntityModel(entity))
    return vector3(0.0, edge == 'front' and mx.y or mn.y, mn.z + (mx.z - mn.z) * 0.3)
end

--- The car or prop an end is tied to (nil while not streamed in), and its mass. The watchdog retries it.
function Rope.ResolveEndEntity(rope, which)
    local endType = rope[which .. 'Type']
    if endType ~= 'vehicle' and endType ~= 'object' then return nil end

    local entity
    local netId = rope[which .. 'NetId']
    if netId then
        entity = Rope.EntityOfNet(netId)
        -- A take car shown here as a local copy: the rope goes on the copy
        local copy = entity and endType == 'vehicle' and Rope.Copies[entity]
        if copy and DoesEntityExist(copy) then entity = copy end
    elseif endType == 'vehicle' then
        if rope[which .. 'LocalTo'] == Rope.MyServerId() then
            entity = FindLocalVehicle(rope[which .. 'ObjectModel'], rope[which .. 'WorldPos'])
        end
    elseif endType == 'object' then
        entity = FindWorldProp(rope[which .. 'ObjectModel'], rope[which .. 'WorldPos'])
        -- Woken to be dragged, unless the end stays an anchor (`still`)
        if entity and not rope[which .. 'ObjectActivated'] and not rope[which .. 'Still'] then
            rope[which .. 'ObjectActivated'] = WakeWorldProp(entity)
        end
    end

    rope[which .. 'Entity'] = entity
    if entity then
        rope[which .. 'Mass'] = endType == 'vehicle' and Rope.GetVehicleMass(entity)
            or rope[which .. 'GivenMass'] or Rope.GetObjectMass(entity)
        local edge = rope[which .. 'Edge']
        if edge and endType == 'vehicle' then rope[which .. 'Offset'] = edgeOffset(entity, edge) end
    end
    return entity
end

--- What a prop end's resource says it weighs (kg), or nil.
local function givenMass(e)
    local kg = tonumber(e.mass)
    return kg and kg > 0 and kg or nil
end

local function close(a, b) return a ~= nil and b ~= nil and #(a - b) < 0.01 end

-- Is `e` the end this rope already has? The server echoes both ends on every change; an unchanged end keeps its
-- entity (a dragged map prop can't be re-found where it first stood).
local function sameEnd(rope, which, e)
    local t = type(e) == 'table' and e.type or 'free'
    if rope[which .. 'Type'] ~= t then return false end
    if t == 'free' then return true end
    if t == 'held' then return rope[which .. 'HeldBy'] == tonumber(e.heldBy) end
    if t == 'fixed' then
        return close(rope[which .. 'Position'], v3(e.pos)) and rope[which .. 'Tied'] == (e.tied == true or nil)
    end
    local netId = tonumber(e.netId)
    if netId and netId <= 0 then netId = nil end
    if rope[which .. 'NetId'] ~= netId or rope[which .. 'Edge'] ~= e.edge then return false end
    -- An edge end's offset is worked out here, from the model
    if not e.edge and not close(rope[which .. 'Offset'], v3(e.offset) or vector3(0.0, 0.0, 0.0)) then return false end
    if t == 'object' and rope[which .. 'GivenMass'] ~= givenMass(e) then return false end
    -- A map prop, or a car only one game has: by model and where it stood (a networked one is just its id)
    if not netId then
        return rope[which .. 'ObjectModel'] == tonumber(e.model) and close(rope[which .. 'WorldPos'], v3(e.worldPos))
            and rope[which .. 'LocalTo'] == tonumber(e.localTo)
    end
    return true
end

--- Set one end (the end it already has changes nothing). `e` is an end as the server sends it:
---   { type = 'held', heldBy } | { type = 'free' } | { type = 'fixed', pos, tied? } (tied: to the map, not put down)
---   | { type = 'vehicle', netId, offset } | { type = 'object', netId (0: a map prop), model, worldPos, offset, point }
---   | { type = 'vehicle', netId = 0, model, worldPos, offset, point, localTo } (a car only localTo's game has)
function Rope.ApplyEnd(rope, which, e)
    if sameEnd(rope, which, e) then return end
    for _, f in ipairs(END_STATE) do rope[which .. f] = nil end
    rope[which .. 'ObjectActivated'] = false

    local endType = type(e) == 'table' and e.type or 'free'
    local node = Rope.EndNode(rope, which)
    rope[which .. 'Type'] = endType

    if endType == 'held' then
        rope[which .. 'HeldBy'] = tonumber(e.heldBy)
    elseif endType == 'fixed' then
        rope[which .. 'Position'] = v3(e.pos) or (node and node.position)
        rope[which .. 'Tied'] = e.tied == true or nil
    elseif endType == 'vehicle' or endType == 'object' then
        local netId = tonumber(e.netId)
        rope[which .. 'NetId'] = (netId and netId > 0) and netId or nil
        rope[which .. 'Offset'] = v3(e.offset) or vector3(0.0, 0.0, 0.0)
        -- At a car's nose or tail: the offset comes from its model once found
        if endType == 'vehicle' and (e.edge == 'front' or e.edge == 'back') then rope[which .. 'Edge'] = e.edge end
        -- A prop's weight from its resource; else Rope.GetObjectMass guesses
        if endType == 'object' then rope[which .. 'GivenMass'] = givenMass(e) end
        if endType == 'object' or not rope[which .. 'NetId'] then
            rope[which .. 'ObjectModel'] = tonumber(e.model)
            rope[which .. 'WorldPos'] = v3(e.worldPos)
            rope[which .. 'Point'] = v3(e.point)
            rope[which .. 'LocalTo'] = tonumber(e.localTo)
            rope[which .. 'Still'] = e.still == true or nil   -- a map prop that stays an anchor
        end
        Rope.ResolveEndEntity(rope, which)
    elseif endType ~= 'free' then
        rope[which .. 'Type'] = 'free'
    end

    -- The end node is ordinary again (pinned while held or tied) and the pull starts over
    Rope.ResetNodeMass(node)
    rope[which .. 'SmoothedForce'] = 0
    rope[which .. 'LastCoupleType'] = nil
end

-- The walk while holding an end

local holdWalk = false

--- The hold's walk style and top speed from Config.Holding, or off. whip_core clears both if this resource stops.
local function applyHoldWalk()
    local h = Config.Holding or {}
    local style = holdWalk and h.WalkStyle or nil
    if style == 'none' or style == '' or style == false then style = nil end
    Whip.core:SetWalkOverride(style)
    local speed = holdWalk and h.Speed or nil
    if speed == 'walk' then
        Whip.core:BlockControls('holdWalk', { walk = true })
    elseif speed == 'jog' then
        Whip.core:BlockControls('holdWalk', { jog = true })
    else
        Whip.core:UnblockControls('holdWalk')
    end
end

--- On while this player holds an end (client/ui.lua follows the hold).
function Rope.SetHoldingWalk(on)
    if on == holdWalk then return end
    holdWalk = on
    applyHoldWalk()
end

--- whip_core restarted or stopped and forgot the override: the next SetHoldingWalk sets it again.
function Rope.ForgetHoldingWalk()
    holdWalk = false
end

-- Taking an end (a loose or put-down one, or untying a tied one)

local function busyReason()
    if Rope.IsPlayerHanging() then return 'Let go of the rope first' end
    if Rope.Grip and Rope.Grip.Mine() then return 'Let go of the rope first' end
    if Rope.MyHeld() then return 'Your hands are full' end
    if IsPedInAnyVehicle(PlayerPedId(), false) then return 'Get out of the vehicle first' end
    return nil
end

--- May this player take this end now? (asked every frame: no waiting, no toasts)
function Rope.CanTakeEnd(ropeId, which)
    local rope = Rope.System.ropes[ropeId]
    if not rope then return false end
    if rope[which .. 'Type'] == 'held' then return false end
    local noTake = rope.opts and rope.opts.noTake
    if noTake == true or noTake == which then return false end
    if not Config.Rules.AnyoneCanHandle and rope.ownerServerId ~= Rope.MyServerId() then return false end
    -- Tied to a car only one game has: only that player can untie it
    if rope[which .. 'Type'] == 'vehicle' and not rope[which .. 'NetId']
        and rope[which .. 'LocalTo'] ~= Rope.MyServerId() then return false end
    return busyReason() == nil
end

function Rope.TakeEnd(ropeId, which)
    local rope = Rope.System.ropes[ropeId]
    if not rope then return false end
    local why = busyReason()
    if why then Notify(why, 'error') return false end
    if rope[which .. 'Type'] == 'held' then Notify('Someone is holding that end', 'error') return false end
    local noTake = rope.opts and rope.opts.noTake
    if noTake == true or noTake == which then Notify("That rope can't be picked up", 'error') return false end

    Rope.ApplyEnd(rope, which, { type = 'held', heldBy = Rope.MyServerId() })
    TriggerServerEvent('whip_rope:take', rope.serverRopeId, which)
    return true
end

-- Putting the held end down, letting it go, tying it

-- Having put one end somewhere, take the other if it is loose (the server does the same)
local function TakeOtherIfLoose(rope, which)
    local other = Rope.OtherEnd(which)
    if rope[other .. 'Type'] == 'free' then
        Rope.ApplyEnd(rope, other, { type = 'held', heldBy = Rope.MyServerId() })
    end
end

-- Where the held end goes when put down: the ground under the hand, or half a metre below it.
local function GroundUnderHand()
    local hand = Rope.GetPlayerHandPosition()
    local hit, hitPos = Rope.SyncProbe(hand.x, hand.y, hand.z, hand.x, hand.y, hand.z - 3.0, 1 + 16, PlayerPedId())
    if hit then return vector3(hitPos.x, hitPos.y, hitPos.z + (Config.WorldCollision.GroundOffset or 0.05)) end
    return hand - vector3(0, 0, 0.5)
end

function Rope.PutDownHeldEnd()
    local rope, _, which = Rope.MyHeld()
    if not rope then return false end
    local pos = GroundUnderHand()
    Rope.ApplyEnd(rope, which, { type = 'fixed', pos = pos })
    TakeOtherIfLoose(rope, which)
    TriggerServerEvent('whip_rope:place', rope.serverRopeId, which, pos.x, pos.y, pos.z)
    return true
end

function Rope.LetGoHeldEnd()
    local rope, _, which = Rope.MyHeld()
    if not rope then return false end
    Rope.ApplyEnd(rope, which, { type = 'free' })
    TriggerServerEvent('whip_rope:release', rope.serverRopeId, which)
    return true
end

--- Can the held end be tied to this? (asked every frame) `world`: the map itself (a wall, the ground; no entity).
function Rope.CanTieTo(entity, world)
    local rope = Rope.MyHeld()
    if not rope then return false end
    if world then return Config.Rules.TieToMap ~= false end
    if not entity or entity == 0 or not DoesEntityExist(entity) then return false end
    -- Any car, networked or local
    if IsEntityAVehicle(entity) then return true end
    -- Never to the rope's own props, nor to a prop something is carrying
    return IsEntityAnObject(entity) and GetEntityModel(entity) ~= Config.Visuals.PropModel
        and not IsEntityAttached(entity)
end

local MAP_TIE_OFF = 0.03   -- m: a map tie's end sits this far off the surface

--- Tie the held end to `entity` at `point` (where the player aims). `world`: to the map there, its surface facing
--- `normal`.
function Rope.TieHeldEnd(entity, point, world, normal)
    local rope, _, which = Rope.MyHeld()
    if not rope or not Rope.CanTieTo(entity, world) or not point then return false end
    if world then
        local out = normal
        if not out or #out < 0.5 then
            -- No normal: back toward the camera
            local cam = GetFinalRenderedCamCoord()
            out = cam - point
            if #out < 0.001 then out = vector3(0.0, 0.0, 1.0) end
        end
        local pos = point + out / #out * MAP_TIE_OFF
        Rope.ApplyEnd(rope, which, { type = 'fixed', pos = pos, tied = true })
        TakeOtherIfLoose(rope, which)
        TriggerServerEvent('whip_rope:tieMap', rope.serverRopeId, which, pos.x, pos.y, pos.z)
        return true
    end
    local off = GetOffsetFromEntityGivenWorldCoords(entity, point.x, point.y, point.z)
    -- A take car's local copy: tie to the real car it shows, at the same point
    local real = Rope.CopyOf[entity]
    if real and DoesEntityExist(real) and NetworkGetEntityIsNetworked(real) then entity = real end

    if IsEntityAVehicle(entity) and not NetworkGetEntityIsNetworked(entity) then
        -- A car only this game has: the server keeps its model and spot; only this game finds it
        local model = GetEntityModel(entity)
        local at = GetEntityCoords(entity)
        Rope.ApplyEnd(rope, which, { type = 'vehicle', netId = 0, model = model, worldPos = at, offset = off,
                                     point = point, localTo = Rope.MyServerId() })
        rope[which .. 'Entity'] = entity   -- this one, not another of its model beside it
        rope[which .. 'Mass'] = Rope.GetVehicleMass(entity)
        TakeOtherIfLoose(rope, which)
        TriggerServerEvent('whip_rope:tieLocalVehicle', rope.serverRopeId, which, model, at.x, at.y, at.z,
            off.x, off.y, off.z, point.x, point.y, point.z)
    elseif IsEntityAVehicle(entity) then
        local netId = NetworkGetNetworkIdFromEntity(entity)
        Rope.ApplyEnd(rope, which, { type = 'vehicle', netId = netId, offset = off })
        TakeOtherIfLoose(rope, which)
        TriggerServerEvent('whip_rope:tieVehicle', rope.serverRopeId, which, netId, off.x, off.y, off.z)
    else
        local netId = NetworkGetEntityIsNetworked(entity) and NetworkGetNetworkIdFromEntity(entity) or 0
        local model = GetEntityModel(entity)
        local at = GetEntityCoords(entity)
        Rope.ApplyEnd(rope, which, { type = 'object', netId = netId, model = model, worldPos = at,
                                     offset = off, point = point })
        TakeOtherIfLoose(rope, which)
        TriggerServerEvent('whip_rope:tieObject', rope.serverRopeId, which, netId, model,
            at.x, at.y, at.z, off.x, off.y, off.z, point.x, point.y, point.z)
    end
    return true
end

-- Coiling it up (a server-timed bar; the item comes back from the server)

Rope.Coiling = false

function Rope.CoilHeldRope()
    local rope = Rope.MyHeld()
    if not rope or Rope.Coiling then return false end
    if not Config.Rules.AnyoneCanHandle and rope.ownerServerId ~= Rope.MyServerId() then
        Notify("That rope isn't yours to coil up", 'error')
        return false
    end
    -- The server's bar draws in the hint capsule: ours steps aside until it ends
    Rope.Coiling = GetGameTimer()
    TriggerServerEvent('whip_rope:coil', rope.serverRopeId)
    return true
end

-- Hanging off it

-- Ped config flags set while hanging, restored on letting go
local HANG_PED_FLAGS = {
    60,    -- IsStanding
    68,    -- IsSitting
    104,   -- OpenDoorArmIK
    72,    -- ClearRadarBlipOnDeath
}
local LET_GO_MS = 1000   -- ms: our ragdoll falls limp this long after letting go
local savedPed = nil

--- Our ped as it hangs. `own`: it is the body on the rope (a ragdoll hang), hidden from other games. Otherwise a
--- stand-in hangs and our ped is hidden. What it changes is saved and put back on letting go.
local function HangPedOn(ped, own)
    -- BOOL natives answer 1 or false, never true
    savedPed = savedPed or { ragdoll = CanPedRagdoll(ped) and true or false, flags = {} }
    Rope.HangOwnBody = own == true
    if own then
        -- Hidden from other games (each hangs its own stand-in of us), unhurt
        Whip.core:HoldPlayerPed('hang', { hidden = true, invincible = true })
    else
        for _, f in ipairs(HANG_PED_FLAGS) do
            if savedPed.flags[f] == nil then savedPed.flags[f] = GetPedConfigFlag(ped, f, true) and true or false end
            SetPedConfigFlag(ped, f, true)
        end
        SetPedCanRagdoll(ped, false)
        SetPedCanRagdollFromPlayerImpact(ped, false)
        SetPedRagdollOnCollision(ped, false)
        -- Hidden, no collision, unhurt, through whip's ped hold so letting go never reveals an invisible admin
        Whip.core:HoldPlayerPed('hang', { hidden = true, noCollision = true, invincible = true })
    end
    -- No walking, jumping or shooting; jump is read (disabled) to let go
    Whip.core:BlockControls('hang', { groups = { 'move', 'combat' } })
end
Rope.HangPedOn = HangPedOn

local function HangPedOff(ped)
    Whip.core:ReleasePlayerPed('hang')
    Whip.core:UnblockControls('hang')
    local saved = savedPed or { ragdoll = true, flags = {} }
    savedPed = nil
    local own = Rope.HangOwnBody
    Rope.HangOwnBody = false
    for f, was in pairs(saved.flags) do SetPedConfigFlag(ped, f, was == true) end
    SetPedCanRagdoll(ped, saved.ragdoll ~= false)
    SetPedCanRagdollFromPlayerImpact(ped, true)
    -- GTA's own default: off
    SetPedRagdollOnCollision(ped, false)
    if own and IsPedRagdoll(ped) and not IsEntityDead(ped) then
        -- The hang's long ragdoll cut to a moment's fall
        SetPedToRagdoll(ped, LET_GO_MS, LET_GO_MS, 0, false, false, false)
    else
        ClearPedTasks(ped)
    end
end

--- The rope node nearest `pos` someone can hang from (never an end), within PlayerHang.GrabRadius.
function Rope.GetNearestRopeNode(pos, onlyRopeId)
    local best = Config.PlayerHang.GrabRadius
    local bestKey, bestIndex
    for ropeKey, rope in pairs(Rope.System.ropes) do
        if (onlyRopeId == nil or ropeKey == onlyRopeId) and not (rope.opts and (rope.opts.locked or rope.opts.noHang)) then
            for i = 2, #rope.nodes - 1 do
                local d = #(pos - rope.nodes[i].position)
                if d < best then best, bestKey, bestIndex = d, ropeKey, i end
            end
        end
    end
    return bestKey, bestIndex, best
end

function Rope.CanHang(ropeId)
    if not Config.PlayerHang.Enabled then return false end
    local rope = Rope.System.ropes[ropeId]
    if not rope then return false end
    if busyReason() then return false end
    return Rope.GetNearestRopeNode(GetEntityCoords(PlayerPedId()), ropeId) ~= nil
end

--- In the air (PlayerHang.AirGrab): the node nearest the hands at `pos` on a rope that may be hung from, within
--- Radius, taken hold of. true, or false and why.
function Rope.AirGrab(pos)
    local A = Config.PlayerHang.AirGrab
    if not (Config.PlayerHang.Enabled and A and A.Enabled) then return false, 'grabbing in the air is off' end
    if busyReason() then return false, busyReason() end
    local hands = vector3(pos.x, pos.y, pos.z + (A.HandsUp or 0.5))
    local best, key, index = A.Radius or 1.4, nil, nil
    for ropeKey, rope in pairs(Rope.System.ropes) do
        if rope.serverRopeId and not (rope.opts and (rope.opts.locked or rope.opts.noHang)) then
            for i = 2, #rope.nodes - 1 do
                local d = #(hands - rope.nodes[i].position)
                if d < best then best, key, index = d, ropeKey, i end
            end
        end
    end
    if not key then return false, 'no rope in reach' end
    return Rope.HangOnRope(key, index)
end

--- The node to hang from at `i`'s place: `i`, or further from the one tied or held end the rope runs to, so the rope
--- between that end and where the body is is at least as long as the way between them. A hand may have walked the rope
--- a little past its length (Config.Grip.LeashSlack); hung from the stretched node, the stretch would fling the body.
--- With both ends tied there is no further: `i`.
function Rope.UnstretchedNode(rope, i)
    local nodes = rope.nodes
    local n = #nodes
    local first, last = nodes[1].pinned, nodes[n].pinned
    if first == last then return i end
    local link = Rope.LinkLength(rope)
    local at = nodes[i].position
    if first then
        local need = math.ceil(#(at - nodes[1].position) / link - 1e-6) + 1
        return math.min(math.max(i, need), n - 1)
    end
    local need = n - math.ceil(#(at - nodes[n].position) / link - 1e-6)
    return math.max(math.min(i, need), 2)
end

--- Hang off the rope from the node nearest the player, or from `atNode` (2 .. last but one). `opts.steady`: taken
--- hold of calmly (stepping onto it from a ledge, not jumping at it), so the body starts in the climbing pose rather
--- than as its Style (`false`: as its Style even with Config.PlayerHang.Steady). true, or false and why.
function Rope.HangOnRope(ropeId, atNode, opts)
    if not Config.PlayerHang.Enabled then return false, 'hanging is off' end
    local rope = Rope.System.ropes[ropeId]
    if not rope then return false, 'no such rope here' end
    if rope.opts and (rope.opts.locked or rope.opts.noHang) then return false, 'that rope may not be hung from' end
    -- From holding it to hanging off it: the grip ends here (the server ends it with the hang)
    if Rope.Grip.Mine() then Rope.Grip.Release(false) end
    local why = busyReason()
    if why then Notify(why, 'error') return false, why end
    local nodeIndex
    if atNode then
        nodeIndex = math.floor(tonumber(atNode) or 0)
        if nodeIndex < 2 or nodeIndex > #rope.nodes - 1 then return false, 'no such node to hang from' end
    else
        local _, nearest = Rope.GetNearestRopeNode(GetEntityCoords(PlayerPedId()), ropeId)
        nodeIndex = nearest
    end
    if not nodeIndex then Notify('Stand closer to the rope', 'error') return false, 'too far from the rope' end
    nodeIndex = Rope.UnstretchedNode(rope, nodeIndex)

    local me = Rope.MyServerId()
    local ped = PlayerPedId()
    -- `heading`: turned to the rope from where they stand, for the body as it climbs
    Rope.HangingPlayers[me] = { serverRopeId = rope.serverRopeId, nodeIndex = nodeIndex, at = nodeIndex + 0.0,
        heading = Rope.Climb.Facing(GetEntityCoords(ped), rope.nodes[nodeIndex].position, GetEntityHeading(ped)) }
    -- Steady unless told (Config.PlayerHang.Steady: every hang starts so, both hands on the rope)
    local said = type(opts) == 'table' and opts.steady or nil
    local steady = Rope.Climb.Enabled() and (said == true or (said == nil and Config.PlayerHang.Steady == true))
    if steady then Rope.Climb.Steady(Rope.HangingPlayers[me]) end
    -- main.lua's let-go (jump) waits half a second from here
    Rope.HangStartedAt = GetGameTimer()
    Rope.SetHangingNodeMass(rope.nodes[nodeIndex])
    -- Ragdoll style: our own ped is the body on the rope; animation style: a stand-in
    HangPedOn(ped, (Config.PlayerHang.Style or 'ragdoll') == 'ragdoll')
    TriggerServerEvent('whip_rope:hang', rope.serverRopeId, nodeIndex, steady)
    -- Our stand-in is made in its own thread: it waits for its model, and this runs in the prompt's callback
    Rope.EnsureClone(me)
    return true
end

--- Stop hanging. `tellServer` false when the server already knows.
function Rope.DetachPlayerFromRope(tellServer)
    local me = Rope.MyServerId()
    local hangData = Rope.HangingPlayers[me]
    if not hangData then return false end
    Rope.HangingPlayers[me] = nil

    local rope = Rope.System.ropes[hangData.serverRopeId]
    if rope then Rope.ResetNodeMass(rope.nodes[hangData.nodeIndex]) end
    local ped = PlayerPedId()
    local own = Rope.HangOwnBody
    DebugPrint('[hang] letting go of rope', hangData.serverRopeId, ('at %.2f%s'):format(hangData.at or hangData.nodeIndex,
        hangData.climbing and ', climbing' or ''))
    Rope.DeletePlayerClone(me)
    -- Our own ped was the body: whatever still ties it (a rig or a climb's anchor that outlived its body) is undone
    if own and IsEntityAttached(ped) then
        DebugPrint('[hang] our ped was still tied to something after its body was let go: untied')
        DetachEntity(ped, true, true)
    end
    HangPedOff(ped)
    Rope.Climb.Ended(hangData)
    Rope.Swing.Ended(hangData)
    if Config.Debug or Rope.DebugShown then
        DebugPrint(('[hang] let go: ragdoll %s, tied %s, solid %s, in the climb loop %s'):format(
            tostring(IsPedRagdoll(ped) and true or false), tostring(IsEntityAttached(ped) and true or false),
            tostring(not GetEntityCollisionDisabled(ped)),
            tostring(IsEntityPlayingAnim(ped, Rope.CLIMB_ANIM_DICT, Rope.CLIMB_ANIM_NAME, 3) and true or false)))
    end

    if tellServer ~= false then TriggerServerEvent('whip_rope:unhang') end
    return true
end

--- Someone else stops hanging (the server said so), or everyone off a rope that is going.
function Rope.ForgetHanging(serverId)
    if serverId == Rope.MyServerId() then
        return Rope.DetachPlayerFromRope(false)
    end
    local hangData = Rope.HangingPlayers[serverId]
    if not hangData then return false end
    Rope.HangingPlayers[serverId] = nil
    local rope = Rope.System.ropes[hangData.serverRopeId]
    if rope then Rope.ResetNodeMass(rope.nodes[hangData.nodeIndex]) end
    Rope.DeletePlayerClone(serverId)
    return true
end

function Rope.DetachAllPlayersFromRope(serverRopeId)
    if not serverRopeId then return end
    for serverId, hangData in pairs(Rope.HangingPlayers) do
        if hangData.serverRopeId == serverRopeId then Rope.ForgetHanging(serverId) end
    end
end

-- Shot while hanging: off the rope (Config.PlayerHang.ShotKnocksOff)
-- Stand-ins have no collision, so the shooter's game checks whether its shot passed through one with nothing solid in
-- the way and tells the server, which checks again and knocks them off. The shot does no damage.

local SHOT_RANGE  = 300.0   -- m: how far a shot's line is followed (as server/main.lua)
local SHOT_REACH  = 0.45    -- m: from a stand-in's body line that counts as a hit
local SHOT_REPEAT = 1000    -- ms: at most one report per player this often
local shotTold = {}         -- [serverId] = when we last told the server

--- Where two segments, p1→q1 and p2→q2, come closest: the distance, and that point on the second.
local function closest(p1, q1, p2, q2)
    local s, t = Rope.Geo.nearest(p1, q1, p2, q2)
    local on2 = p2 + (q2 - p2) * t
    return #((p1 + (q1 - p1) * s) - on2), on2
end

--- The way the camera looks (a shot goes where the crosshair is), as a unit vector.
local function camForward()
    local r = GetFinalRenderedCamRot(2)
    local x, z = math.rad(r.x), math.rad(r.z)
    return vector3(-math.sin(z) * math.cos(x), math.cos(z) * math.cos(x), math.sin(x))
end

--- Every frame while a stand-in is about: reports a shot of ours that went through someone hanging.
function Rope.CheckShotsAtHanging()
    if not Config.PlayerHang.ShotKnocksOff then return end
    local ped = PlayerPedId()
    if not IsPedShooting(ped) then return end
    local me, now = Rope.MyServerId(), GetGameTimer()
    local cam, dir = GetFinalRenderedCamCoord(), camForward()
    -- The look's line from level with us (a third-person camera sits behind us) out to SHOT_RANGE
    local from = cam + dir * math.max(Rope.Geo.dot(GetEntityCoords(ped) - cam, dir), 0.0)
    local to = cam + dir * SHOT_RANGE
    for serverId, clone in pairs(Rope.Clones) do
        local told = shotTold[serverId]
        if serverId ~= me and Rope.HangingPlayers[serverId] and (not told or now - told >= SHOT_REPEAT)
            and DoesEntityExist(clone.ped) then
            local c = GetEntityCoords(clone.ped)
            -- The stand-in's body, hands to feet
            local gap, at = closest(from, to, c + vector3(0.0, 0.0, 0.9), c - vector3(0.0, 0.0, 1.0))
            if gap <= SHOT_REACH then
                -- Nothing solid between our head and them: the map and props (not cars: ours, in a drive-by)
                local head = GetPedBoneCoords(ped, 31086, 0.0, 0.0, 0.0)
                local span = #(at - head)
                local stop = span > 0.4 and (head + (at - head) * ((span - 0.3) / span)) or head
                if not Rope.SyncProbe(head.x, head.y, head.z, stop.x, stop.y, stop.z, 1 + 16, ped) then
                    shotTold[serverId] = now
                    TriggerServerEvent('whip_rope:shot', serverId)
                end
            end
        end
    end
end

--- Shot off the rope (whip_rope:shotOff): let go and fall limp, pushed a little away from the shot.
function Rope.KnockedOffRope(fromX, fromY, fromZ)
    if not Rope.IsPlayerHanging() then return end
    Rope.DetachPlayerFromRope(false)
    local ped = PlayerPedId()
    if IsEntityDead(ped) or not CanPedRagdoll(ped) then return end
    local ms = math.floor(tonumber(Config.PlayerHang.ShotRagdollMs) or 3000)
    SetPedToRagdoll(ped, ms, ms, 0, false, false, false)
    local away = GetEntityCoords(ped) - vector3(fromX, fromY, fromZ)
    local len = #away
    if len > 0.01 then
        away = away / len
        ApplyForceToEntity(ped, 1, away.x * 2.0, away.y * 2.0, 0.0, 0.0, 0.0, 0.0, 0,
            false, true, true, false, true)
    end
end

-- A rope on this game: made from what the server sends, and gone

--- Build a rope from the server's record of it: { serverRopeId, owner, originPosition, origin, tail, nodes, link }.
--- Its props come once the model has loaded.
function Rope.AddRopeFromServer(data)
    local id = data.serverRopeId
    local start = v3(data.originPosition)
    if not id or not start or Rope.System.ropes[id] then return nil end

    -- Its own node count and link length from the server, so it matches every game whatever Config.Rope says now
    local count = math.floor(tonumber(data.nodes) or Config.Rope.SegmentCount)
    local link = tonumber(data.link) or Config.Rope.SegmentLength
    local rope = {
        id = id,
        serverRopeId = id,
        -- A resource's rope: its tag and options
        kind = data.kind,
        opts = type(data.opts) == 'table' and data.opts or nil,
        resource = type(data.resource) == 'string' and data.resource or nil,
        linkLength = link,
        nodes = Rope.BuildRopeNodes(start, count, link),
        props = {},
        propLastPos = {},
        isLocallyOwned = data.owner == Rope.MyServerId(),
        ownerServerId = data.owner,
        createdAt = GetGameTimer(),
        peakTension = 0,
        storedEnergy = 0,
        isSnapBackActive = false,
    }
    Rope.ApplyEnd(rope, 'origin', data.origin)
    Rope.ApplyEnd(rope, 'tail', data.tail)
    Rope.SettleRope(rope)
    Rope.System.ropes[id] = rope
    Rope.EnsureRopeProps(rope)
    if Rope.Census then Rope.Census('rope ' .. tostring(id) .. ' made') end
    return rope
end

--- Draw the rope once its look has loaded, in its own thread. The watchdog retries ropes not drawn yet.
function Rope.EnsureRopeProps(rope)
    if not Config.Visuals.RenderProps or rope.lookReady or rope.propsLoading or rope.ownerStopped then return end
    rope.propsLoading = true
    CreateThread(function()
        for _ = 1, 3 do
            local generation = Rope.LookGeneration()
            local style = Rope.LoadLook()
            if not style or Rope.System.ropes[rope.id] ~= rope or rope.lookReady then break end
            -- A resource's rope in its own pieces (a pump's hose) keeps them under looks that draw no pieces
            if (style == 'gtawhip' or style == 'poly') and rope.opts and rope.opts.look
                and IsModelInCdimage(Rope.SegmentModel()) and Rope.EnsureLookLoaded('segments') then
                style = 'segments'
            end
            -- Its own pieces load first (client/api.lua), and the props riding on it in any look (client/attach.lua)
            if style == 'segments' then Rope.LoadOwnLook(rope) end
            Rope.Attach.Load(rope)
            if Rope.System.ropes[rope.id] ~= rope or rope.lookReady or rope.ownerStopped then break end
            if generation == Rope.LookGeneration() then
                Rope.CreateRopeVisuals(rope, style)
                break
            end
        end
        rope.propsLoading = false
    end)
end

-- Laying a free end out (Rope.SettleRope): from the tied top it falls straight down. Landing on a ledge at least
-- `fell` m below where it last fell from, it goes on over that ledge's nearest edge (the ground beyond it more than
-- `drop` m lower, looked for within `reach` m in `ways` directions) and down again, `past` m out from the edge, so a
-- rope hung down a stepped building is never laid into it; on the ground at last it lies along the way asked for,
-- turned from a wall. Tied on a ledge's top within `lip` m of its edge (a hook caught on a roof's edge), it goes over
-- that edge first, never back across the roof. A rope tied on the ground (it falls nowhere, no edge that near) lies
-- along the ground as it always did.
local DRAPE = { fell = 1.0, drop = 1.0, reach = 4.0, step = 0.25, ways = 12, past = 0.2, ledges = 8, depth = 60.0,
    lip = 1.0 }

--- The first solid straight down from `z`, or nil.
local function downTo(x, y, z, flags)
    local hit, hitPos = Rope.SyncProbe(x, y, z, x, y, z - DRAPE.depth, flags, 0)
    return hit and hitPos.z or nil
end

--- How far `at` sees along `w` (level) before a wall, up to `reach`.
local function clearAlong(at, w, reach, flags)
    local hit, hitPos = Rope.SyncProbe(at.x, at.y, at.z, at.x + w.x * reach, at.y + w.y * reach, at.z, flags, 0)
    if not hit then return reach end
    return #vector3(hitPos.x - at.x, hitPos.y - at.y, 0.0)
end

--- The nearest edge of the ledge `at` lies on (its top `floorZ`): the way to it (level, length 1) and how far, or nil.
--- Of two as near, the one nearer `prefer`.
local function ledgeEdge(at, floorZ, prefer, flags)
    local best, bestD, bestDot = nil, nil, nil
    local look = vector3(at.x, at.y, floorZ + 0.15)
    for k = 0, DRAPE.ways - 1 do
        local a = k * 2.0 * math.pi / DRAPE.ways
        local w = vector3(math.cos(a), math.sin(a), 0.0)
        local limit = clearAlong(look, w, DRAPE.reach, flags) - 0.05
        local function falls(d)
            local z = downTo(at.x + w.x * d, at.y + w.y * d, look.z, flags)
            return not z or z < floorZ - DRAPE.drop
        end
        local d = DRAPE.step
        while d <= limit and not (bestD and d > bestD + 1e-6) do
            if falls(d) then
                -- Between the last step on the ledge and this one, to a few cm
                local lo, hi = d - DRAPE.step, d
                for _ = 1, 4 do
                    local mid = (lo + hi) * 0.5
                    if falls(mid) then hi = mid else lo = mid end
                end
                local dot = w.x * prefer.x + w.y * prefer.y
                if not bestD or hi < bestD - 1e-6 or dot > bestDot then best, bestD, bestDot = w, hi, dot end
                break
            end
            d = d + DRAPE.step
        end
    end
    return best, bestD
end

--- The way to lie along the ground from `at`: `prefer`, or the nearest way to it with room for `want` m (else the
--- way with the most room), and how far that way goes before a wall.
local function lieWay(at, prefer, want, flags)
    local look = vector3(at.x, at.y, at.z + 0.1)
    local base = math.atan(prefer.y, prefer.x)
    local most, mostRoom = prefer, -1.0
    for k = 0, DRAPE.ways do
        -- prefer, then 30 degrees either side of it, then 60...
        local turn = math.ceil(k / 2) * (2.0 * math.pi / DRAPE.ways) * (k % 2 == 0 and 1 or -1)
        local w = vector3(math.cos(base + turn), math.sin(base + turn), 0.0)
        local room = clearAlong(look, w, want, flags) - (Config.WorldCollision.WallOffset or 0.06)
        if room >= want - 1e-3 then return w, want end
        if room > mostRoom then most, mostRoom = w, room end
    end
    return most, math.max(mostRoom, 0.05)
end

--- From `top`, `n` nodes `seg` apart down to the ground (over the ledges on the way) and then along it, away along
--- `dir`. `flags`: what the collision check sees (Rope.WorldFlags).
local function hangFrom(top, n, seg, dir, flags)
    local offset = Config.WorldCollision.GroundOffset or 0.05
    local total = (n - 1) * seg
    -- The path it hangs along: straight down, over each ledge's edge, down again
    local path = { top }
    local p = top
    local floorZ = downTo(top.x, top.y, top.z + 0.5, flags) or (top.z - 1000.0)
    for k = 1, DRAPE.ledges do
        local fell = p.z - (floorZ + offset)
        p = vector3(p.x, p.y, floorZ + offset)
        path[#path + 1] = p
        local first = k == 1 and fell < DRAPE.fell
        if fell < DRAPE.fell and not first then break end
        local w, edge = ledgeEdge(p, floorZ, dir, flags)
        if not w or (first and edge > DRAPE.lip) then break end
        p = p + w * (edge + DRAPE.past)
        path[#path + 1] = p
        floorZ = downTo(p.x, p.y, p.z, flags) or (p.z - 1000.0)
    end
    -- What is left lies along the ground: there and back between `p` and a wall, if one is in the way
    local hung = 0.0
    for i = 2, #path do hung = hung + #(path[i] - path[i - 1]) end
    local way, room = lieWay(p, dir, math.max(total - hung, 0.0), flags)

    local out = {}
    local k, walked = 2, 0.0   -- the path's piece we are on (from path[k - 1]), and its length to there
    for i = 1, n do
        local s = (i - 1) * seg
        while k <= #path and s > walked + #(path[k] - path[k - 1]) do
            walked = walked + #(path[k] - path[k - 1])
            k = k + 1
        end
        if k <= #path then
            local a, b = path[k - 1], path[k]
            local len = #(b - a)
            out[i] = len > 1e-6 and a + (b - a) * ((s - walked) / len) or a
        else
            local m = (s - hung) % (2.0 * room)
            out[i] = p + way * (m <= room and m or 2.0 * room - m)
        end
    end
    return out
end

--- Lay a rope's nodes out at rest: between its ends when both are held or tied, else hanging from the one that is
--- down to the ground and along it.
function Rope.SettleRope(rope)
    local nodes = rope.nodes
    local n = #nodes
    local a = Rope.ResolveEndPoint(rope, 'origin')
    local b = Rope.ResolveEndPoint(rope, 'tail')
    local line
    if not (a and b) then
        local top = a or b or nodes[1].position
        local me = GetEntityCoords(PlayerPedId())
        -- Away from whoever made it (tied it there and stands behind it); from below (a hook thrown up), toward them
        local d = vector3(top.x - me.x, top.y - me.y, 0.0)
        if me.z < top.z - DRAPE.fell then d = -d end
        local len = #d
        line = hangFrom(top, n, Rope.LinkLength(rope), len > 0.1 and d / len or vector3(0.0, 1.0, 0.0),
            Rope.WorldFlags(rope))
    end
    for i = 1, n do
        local p
        if a and b then
            p = a + (b - a) * ((i - 1) / (n - 1))
        elseif b and not a then
            p = line[n - i + 1]
        else
            p = line[i]
        end
        nodes[i].position = p
        nodes[i].previousPosition = p
        nodes[i].ground = nil
    end
    rope.prevEndpointDist, rope.rateTime, rope.endpointRate = nil, nil, 0.0
    -- The edges it lay over (client/collision.lua) are found again where it lies now
    rope.edges = nil
    rope.originLastCoupleType, rope.tailLastCoupleType = nil, nil
    rope.originSmoothedForce, rope.tailSmoothedForce = 0, 0
    -- No stored spring carried over
    rope.storedEnergy, rope.peakTension, rope.prevTension, rope.isSnapBackActive = 0, 0, nil, false
    -- Woken so it is stepped (a rope at rest is not)
    Rope.WakeRope(rope)
end

--- The only way a rope leaves this game: anyone hanging is let down, and its props and prompts go.
function Rope.DeleteRope(ropeKey)
    local rope = Rope.System.ropes[ropeKey]
    if not rope then return false end
    Rope.DetachAllPlayersFromRope(rope.serverRopeId)
    Rope.DestroyRopeVisuals(rope)
    Rope.System.ropes[ropeKey] = nil
    if Rope.UI.OnRopeRemoved then Rope.UI.OnRopeRemoved(ropeKey) end
    if Rope.Census then Rope.Census('rope ' .. tostring(ropeKey) .. ' gone') end
    return true
end

-- A tied prop that broke or went
-- A lost map prop is reported by the rope's owner when near enough to see; a car only one game has, by that game
-- once gone LOCAL_CAR_GRACE_MS. The server watches networked cars and props.

local LOCAL_CAR_GRACE_MS = 3000

local function ReportLostEnd(rope, which)
    DebugPrint('what was tied to the', which, 'of rope', rope.serverRopeId, 'is gone')
    Rope.ApplyEnd(rope, which, { type = 'free' })
    Notify('The rope came loose from what it was tied to', 'info')
    TriggerServerEvent('whip_rope:lost', rope.serverRopeId, which)
end

local cloneTrying = {}   -- [serverId] = true while a stand-in is being made in its own thread

--- A hanging player's stand-in, in a thread of its own (it waits for the model and the animation).
function Rope.EnsureClone(serverId)
    if Rope.Clones[serverId] or cloneTrying[serverId] then return end
    local ped = Rope.PedOf(serverId)
    if not ped then return end
    cloneTrying[serverId] = true
    CreateThread(function()
        pcall(Rope.CreatePlayerClone, serverId, ped)
        cloneTrying[serverId] = nil
    end)
end

-- A take car's copy (whip_core's recorded drives)
-- A car playing a take is shown here as a local copy, the real one hidden. A rope tied to the real car is drawn on
-- the copy while it is there.

--- Forget copies that have gone (handles are reused).
local function forgetGoneCopies()
    for copy, real in pairs(Rope.CopyOf) do
        if not DoesEntityExist(copy) then
            Rope.CopyOf[copy] = nil
            if Rope.Copies[real] == copy then Rope.Copies[real] = nil end
        end
    end
end

--- Each rope end tied to this real car (or to its old copy), found again: on its copy now.
local function retieTo(real)
    for _, rope in pairs(Rope.System.ropes) do
        for _, which in ipairs(Rope.ENDS) do
            if rope[which .. 'Type'] == 'vehicle' and rope[which .. 'NetId'] then
                local e = rope[which .. 'Entity']
                if e == real or (e and Rope.CopyOf[e] == real) then Rope.ResolveEndEntity(rope, which) end
            end
        end
    end
end

AddEventHandler('whip_core:vehicle:copied', function(e)
    if type(e) ~= 'table' then return end
    local copy, real = tonumber(e.entity), tonumber(e.of)
    if not copy or not real or not DoesEntityExist(copy) then return end
    forgetGoneCopies()
    Rope.Copies[real], Rope.CopyOf[copy] = copy, real
    retieTo(real)
end)

--- A copy this rope end was on has gone: the end goes back on the real car. Returns what it is on now, or nil.
function Rope.CopyGone(rope, which, copy)
    local real = Rope.CopyOf[copy]
    Rope.CopyOf[copy] = nil
    if real and Rope.Copies[real] == copy then Rope.Copies[real] = nil end
    return Rope.ResolveEndEntity(rope, which)
end

local function watch()
    if next(Rope.CopyOf) then forgetGoneCopies() end
    local playerPos = GetEntityCoords(PlayerPedId())
    for _, rope in pairs(Rope.System.ropes) do
        Rope.EnsureRopeProps(rope)
        for _, which in ipairs(Rope.ENDS) do
            local t = rope[which .. 'Type']
            if t == 'vehicle' or t == 'object' then
                local entity = rope[which .. 'Entity']
                if not (entity and DoesEntityExist(entity)) then
                    entity = Rope.ResolveEndEntity(rope, which)
                    if entity then
                        rope[which .. 'MissingSince'] = nil
                    elseif t == 'object' and not rope[which .. 'NetId']
                        and rope.isLocallyOwned then
                        local worldPos = rope[which .. 'WorldPos']
                        -- A verdict only from near enough for the prop to be streamed in
                        if worldPos and #(playerPos - worldPos) < 100.0 then
                            ReportLostEnd(rope, which)
                        end
                    elseif t == 'vehicle' and not rope[which .. 'NetId'] and rope.serverRopeId
                        and rope[which .. 'LocalTo'] == Rope.MyServerId() then
                        local since = rope[which .. 'MissingSince'] or GetGameTimer()
                        rope[which .. 'MissingSince'] = since
                        if GetGameTimer() - since > LOCAL_CAR_GRACE_MS then ReportLostEnd(rope, which) end
                    end
                end
            end
        end
    end
    -- Hanging players whose stand-in could not be made yet (their ped was not here)
    local me = Rope.MyServerId()
    for serverId in pairs(Rope.HangingPlayers) do
        if serverId ~= me then Rope.EnsureClone(serverId) end
    end
end

CreateThread(function()
    while true do
        Wait(next(Rope.System.ropes) and 500 or Rope.Const.IDLE_MS)
        if next(Rope.System.ropes) then
            local ok, err = pcall(watch)
            if not ok then print(('[whip_rope] the rope watchdog failed: %s'):format(tostring(err))) end
        end
    end
end)

-- In the air near a rope: the interact key takes hold (Rope.AirGrab). Looked at every frame only while in the air.
CreateThread(function()
    while true do
        local wait = 250
        local A = Config.PlayerHang.AirGrab
        if A and A.Enabled and Config.PlayerHang.Enabled and next(Rope.System.ropes) ~= nil
            and not Rope.IsPlayerHanging() then
            local ped = PlayerPedId()
            if IsEntityInAir(ped) and not IsPedInAnyVehicle(ped, false) then
                wait = 0
                if IsControlJustPressed(0, A.Key or 38) then
                    local ok, err = pcall(Rope.AirGrab, GetEntityCoords(ped))
                    if not ok then print(('[whip_rope] grabbing in the air failed: %s'):format(tostring(err))) end
                end
            end
        end
        Wait(wait)
    end
end)
