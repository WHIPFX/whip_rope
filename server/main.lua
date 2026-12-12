--[[
    whip_rope — WHAT PLAYERS ASK, CHECKED

    Every request from a player's game is a whip SecureEvent. Their game has already done what it asks,
    so a refusal sends back the rope as it really is (Ropes.correct) and the reason.
]]

local WHICH = Ropes.ENDS

-- Refused: their game puts the rope back as it is, and whip shows `why`
local function refuse(source, ropeId, why)
    Ropes.correct(source, ropeId)
    return false, why
end

-- May they grab, tie, put down or coil it? Never a locked rope: its resource moves it (server/api.lua)
local function mayHandle(source, rope)
    if Ropes.locked(rope) then return false end
    return Config.Rules.AnyoneCanHandle or rope.owner == source
end

local function holds(source, rope, which)
    if Ropes.locked(rope) then return false end
    local e = rope[which]
    return e.type == 'held' and e.heldBy == source
end

--- The rope whose `which` end `source` holds, or nil and why (nil: no reason to show).
local function heldRope(source, ropeId, which)
    local rope = Ropes.all[ropeId]
    if not rope then return nil, 'That rope is gone' end
    if not holds(source, rope, which) then return nil end
    return rope
end

local function tieReach() return (Config.Rules.Reach or 3.0) + 7.0 end   -- the client's reach, plus ping
local TIE_SIZE = 4.0     -- m: added to the reach for a car's or prop's size
local POINT_REACH = 15.0 -- m: the most a tie point may be from the middle of what it is on

-- ============================================================================
-- THE ENDS
-- ============================================================================

-- Pick up a loose or put-down end, or untie a tied one
local function onTake(source, _, ropeId, which)
    local rope = Ropes.all[ropeId]
    if not rope then return refuse(source, ropeId, 'That rope is gone') end
    if rope[which].type == 'held' then return refuse(source, ropeId, 'Someone is holding that end') end
    if not mayHandle(source, rope) then return refuse(source, ropeId, "That rope isn't yours") end
    local noTake = rope.opts and rope.opts.noTake
    if noTake == true or noTake == which then return refuse(source, ropeId, "That rope can't be picked up") end
    if Ropes.heldBy(source) then return refuse(source, ropeId, 'Your hands are full') end
    if Ropes.hanging[source] or Ropes.gripping[source] then return refuse(source, ropeId, 'Let go of the rope first') end
    -- A car only one game has: the server can't see it, so only that player may take it, and is believed
    local e = rope[which]
    local localCar = e.type == 'vehicle' and (e.netId or 0) == 0
    if localCar and e.localTo ~= source then
        return refuse(source, ropeId, 'Only the player who tied it can untie that')
    end
    -- Within reach of the end (a tied end's tie point), plus ping; a loose end may have moved, so near the rope instead
    local at = not localCar and e.type ~= 'free' and Ropes.endPos(e) or nil
    local me = Ropes.pedPos(source)
    if not me then return refuse(source, ropeId) end
    if at and #(me - at) > (Config.Grab.GrabRadius or 1.5) + 7.0 then
        return refuse(source, ropeId, 'Too far away')
    end
    if not at and not localCar and not Ropes.near(source, rope) then return refuse(source, ropeId, 'Too far away') end

    rope[which] = { type = 'held', heldBy = source }
    Ropes.sendEnds(rope, which == 'origin', which == 'tail', source)
end

-- Put the held end down at a spot on the ground
local function onPlace(source, _, ropeId, which, x, y, z)
    local rope, why = heldRope(source, ropeId, which)
    if not rope then return refuse(source, ropeId, why) end
    local me = Ropes.pedPos(source)
    if not me or #(me - vector3(x, y, z)) > 10.0 then return refuse(source, ropeId, 'Too far away') end

    rope[which] = { type = 'fixed', pos = { x = x, y = y, z = z } }
    Ropes.takeOtherIfLoose(rope, which, source)
    Ropes.sendEnds(rope, true, true, source)
end

-- Tie the held end to the map (a wall, a rock, the ground) at the spot the player aims at
local function onTieMap(source, _, ropeId, which, x, y, z)
    local rope, why = heldRope(source, ropeId, which)
    if not rope then return refuse(source, ropeId, why) end
    if Config.Rules.TieToMap == false then return refuse(source, ropeId, "Ropes can't be tied to the map here") end
    local me = Ropes.pedPos(source)
    if not me or #(me - vector3(x, y, z)) > tieReach() then return refuse(source, ropeId, 'Too far away') end

    rope[which] = { type = 'fixed', pos = { x = x, y = y, z = z }, tied = true }
    Ropes.takeOtherIfLoose(rope, which, source)
    Ropes.sendEnds(rope, true, true, source)
end

-- Let the held end go: it hangs loose where it is
local function onRelease(source, _, ropeId, which)
    local rope, why = heldRope(source, ropeId, which)
    if not rope then return refuse(source, ropeId, why) end
    rope[which] = Ropes.loose(rope[which])   -- where their hand was
    Ropes.sendEnds(rope, which == 'origin', which == 'tail', source)
end

-- Tie the held end to a car, at a point on it
local function onTieVehicle(source, _, ropeId, which, netId, ox, oy, oz)
    local rope, why = heldRope(source, ropeId, which)
    if not rope then return refuse(source, ropeId, why) end
    local vehicle = Ropes.entityOf(netId, 2)
    if not vehicle then return refuse(source, ropeId, "That car isn't there") end
    local me = Ropes.pedPos(source)
    if not me or #(me - GetEntityCoords(vehicle)) > tieReach() + TIE_SIZE then
        return refuse(source, ropeId, 'Too far away')
    end
    if Config.Rules.NeedKeysToTie and not exports.whip_core:HasVehicleKey(source, { netId = netId }) then
        return refuse(source, ropeId, 'You need the keys to this car')
    end

    -- whip's id for the car, if any: a Director Test's car gives the rope back as it goes (server/item.lua)
    local car = Whip.core:GetVehicle({ netId = netId })
    rope[which] = { type = 'vehicle', netId = netId, offset = { x = ox, y = oy, z = oz },
                    vehicleId = type(car) == 'table' and tonumber(car.vehicleId) or nil }
    Ropes.takeOtherIfLoose(rope, which, source)
    Ropes.sendEnds(rope, true, true, source)
end

-- Tie the held end to a car only this player's game has (a whip_scenes car, not networked). The server can't see
-- it, so it only checks reach; no keys check (whip keeps none for it).
local function onTieLocalVehicle(source, _, ropeId, which, model, wx, wy, wz, ox, oy, oz, px, py, pz)
    local rope, why = heldRope(source, ropeId, which)
    if not rope then return refuse(source, ropeId, why) end
    local me = Ropes.pedPos(source)
    if not me then return refuse(source, ropeId) end
    local worldPos, point = vector3(wx, wy, wz), vector3(px, py, pz)
    if #(me - worldPos) > tieReach() + TIE_SIZE then return refuse(source, ropeId, 'Too far away') end
    if #(point - worldPos) > POINT_REACH then return refuse(source, ropeId) end

    rope[which] = {
        type = 'vehicle', netId = 0, model = model, localTo = source,
        worldPos = Ropes.wire(worldPos), offset = { x = ox, y = oy, z = oz }, point = Ropes.wire(point),
    }
    Ropes.takeOtherIfLoose(rope, which, source)
    Ropes.sendEnds(rope, true, true, source)
end

-- Tie the held end to a prop: a networked one (netId) or one of the map's (its model, where it stands)
local function onTieObject(source, _, ropeId, which, netId, model, wx, wy, wz, ox, oy, oz, px, py, pz)
    local rope, why = heldRope(source, ropeId, which)
    if not rope then return refuse(source, ropeId, why) end
    local me = Ropes.pedPos(source)
    if not me then return refuse(source, ropeId) end

    local worldPos = vector3(wx, wy, wz)
    if netId > 0 then
        -- Networked: the server knows where it is and what it is
        local object = Ropes.entityOf(netId, 3)
        if not object then return refuse(source, ropeId, "That isn't there") end
        worldPos = GetEntityCoords(object)
        model = GetEntityModel(object)
    end
    -- A map prop the server cannot see: kept within reach of the player, its tie point on it
    if #(me - worldPos) > tieReach() + TIE_SIZE then return refuse(source, ropeId, 'Too far away') end
    local point = vector3(px, py, pz)
    if #(point - worldPos) > POINT_REACH then return refuse(source, ropeId) end

    rope[which] = {
        type = 'object', netId = netId, model = model,
        worldPos = Ropes.wire(worldPos), offset = { x = ox, y = oy, z = oz }, point = Ropes.wire(point),
    }
    Ropes.takeOtherIfLoose(rope, which, source)
    Ropes.sendEnds(rope, true, true, source)
end

-- A map prop (seen by the rope's owner) or a local car (seen by its player) an end was tied to is gone: loose there
local function onLost(source, _, ropeId, which)
    local rope = Ropes.all[ropeId]
    if not rope then return refuse(source, ropeId) end
    local e = rope[which]
    local mapProp = e.type == 'object' and (e.netId or 0) == 0 and rope.owner == source
    local localCar = e.type == 'vehicle' and (e.netId or 0) == 0 and e.localTo == source
    if not mapProp and not localCar then return refuse(source, ropeId) end
    rope[which] = Ropes.loose(e)   -- where it was tied
    Ropes.sendEnds(rope, which == 'origin', which == 'tail', source)
end

-- A rope snapped (XPBD with Xpbd.Breaking): the end on a car or prop comes loose. Only a game near the rope that moves
-- one of the things it is tied to may say so.
local function movedBy(source, e)
    if e.type ~= 'vehicle' and e.type ~= 'object' then return false end
    local netId = tonumber(e.netId) or 0
    if netId <= 0 then return e.localTo == source end   -- a car only that game has
    local entity = Ropes.entityOf(netId)
    return entity ~= nil and NetworkGetEntityOwner(entity) == source
end

local function onSnap(source, _, ropeId, which)
    if Config.Physics.Solver ~= 'xpbd' or not (Config.Xpbd and Config.Xpbd.Breaking) then
        return refuse(source, ropeId)
    end
    local rope = Ropes.all[ropeId]
    if not rope then return refuse(source, ropeId) end
    if Ropes.locked(rope) then return refuse(source, ropeId) end
    local e = rope[which]
    if e.type ~= 'vehicle' and e.type ~= 'object' then return refuse(source, ropeId) end
    if not Ropes.near(source, rope) then return refuse(source, ropeId) end
    if not movedBy(source, rope.origin) and not movedBy(source, rope.tail) then return refuse(source, ropeId) end
    rope[which] = Ropes.loose(e)
    Ropes.sendEnds(rope, which == 'origin', which == 'tail', source)
end

-- ============================================================================
-- HANGING
-- ============================================================================

local CLIMB_SLACK = 0.5   -- nodes: what a climb may be ahead of the fastest climb (onHangMove)

local function refuseHang(source, why)
    TriggerClientEvent('whip_rope:unhung', source, source)
    return false, why
end

local function onHang(source, _, ropeId, nodeIndex, steady)
    if not Config.PlayerHang.Enabled then return refuseHang(source, 'Hanging on ropes is off') end
    local rope = Ropes.all[ropeId]
    if not rope then return refuseHang(source, 'That rope is gone') end
    if Ropes.locked(rope) then return refuseHang(source) end
    if rope.opts and rope.opts.noHang then return refuseHang(source, "That rope can't be hung from") end
    if nodeIndex < 2 or nodeIndex > rope.nodes - 1 then return refuseHang(source) end
    if Ropes.heldBy(source) then return refuseHang(source, 'Your hands are full') end
    if Ropes.gripping[source] then Ropes.ungrip(source, true) end   -- from holding it to hanging off it
    if not Ropes.near(source, rope) then return refuseHang(source, 'Too far away') end
    local ped = GetPlayerPed(source)
    if ped ~= 0 and GetVehiclePedIsIn(ped, false) ~= 0 then return refuseHang(source, 'Get out of the vehicle first') end

    -- One hang at a time: an earlier one ends first, so its listeners hear it
    if Ropes.hanging[source] then Ropes.unhang(source, true) end
    Ropes.hanging[source] = { serverRopeId = ropeId, nodeIndex = nodeIndex, at = nodeIndex + 0.0,
        movedAt = GetGameTimer(), allowance = CLIMB_SLACK, steady = steady == true or nil }
    TriggerClientEvent('whip_rope:hung', -1, source, ropeId, nodeIndex, nodeIndex + 0.0, steady == true)
    Ropes.changed('hang', rope, source)
end

--- The most nodes a second a climb goes on this rope: the faster way's speed over its link length, and half again
--- (ping, and links squeezed short on their game: client/climb.lua).
local function climbRate(rope)
    local climb = Config.PlayerHang.Climb or {}
    return math.max(tonumber(climb.UpSpeed) or 0.6, tonumber(climb.DownSpeed) or 1.2) / rope.link * 1.5
end

-- A climb refused: their game puts them back where the server has them on that rope
local function refuseClimb(source, ropeId)
    local hang = Ropes.hanging[source]
    if hang and hang.serverRopeId == ropeId then TriggerClientEvent('whip_rope:hangMoved', source, source, hang.at) end
    return false
end

-- Climbing: where along the rope they hang now (`at`, in nodes). Believed on the rope's hanging nodes and no faster
-- than a climb goes: an allowance of nodes that fills at climbRate and each move spends, so many small moves go no
-- further than one.
local function onHangMove(source, _, ropeId, at)
    local hang = Ropes.hanging[source]
    local rope = Ropes.all[ropeId]
    -- Not hanging on it (let go since, or a hang the server refused): nothing to put back
    if not hang or hang.serverRopeId ~= ropeId or not rope then return false end
    local climb = Config.PlayerHang.Climb
    if not climb or climb.Enabled == false or Ropes.locked(rope) or (rope.opts and rope.opts.noHang) then
        return refuseClimb(source, ropeId)
    end
    if at ~= at or at < 2 or at > rope.nodes - 1 then return refuseClimb(source, ropeId) end
    local now, rate = GetGameTimer(), climbRate(rope)
    local allowance = math.min(hang.allowance + rate * (now - hang.movedAt) / 1000.0, rate + CLIMB_SLACK)
    local step = math.abs(at - hang.at)
    if step > allowance then return refuseClimb(source, ropeId) end
    hang.at, hang.movedAt, hang.allowance = at, now, allowance - step

    -- Their own game moved it already
    for _, id in ipairs(GetPlayers()) do
        local target = tonumber(id)
        if target ~= source then TriggerClientEvent('whip_rope:hangMoved', target, source, at) end
    end
    -- Listeners hear only of another node
    local nodeIndex = math.floor(at + 0.5)
    if nodeIndex ~= hang.nodeIndex then
        hang.nodeIndex = nodeIndex
        Ropes.changed('hangMove', rope, source)
    end
end

-- A swinger's way (x, y on the ground, at most 1 long; 0, 0 as they stop), every Swing.SendMs while it goes on.
-- Only a way is believed: each game pushes its own rope by it, Swing.Push at most.
local function onHangSwing(source, _, ropeId, x, y)
    local hang = Ropes.hanging[source]
    local rope = Ropes.all[ropeId]
    if not hang or hang.serverRopeId ~= ropeId or not rope then return false end
    local swing = Config.PlayerHang.Swing
    if not swing or swing.Enabled == false or Ropes.locked(rope) or (rope.opts and rope.opts.noHang) then return false end
    local len = math.sqrt(x * x + y * y)
    if len > 1.0 then x, y = x / len, y / len end
    for _, id in ipairs(GetPlayers()) do
        local target = tonumber(id)
        if target ~= source then TriggerClientEvent('whip_rope:hangSwung', target, source, x, y) end
    end
end

local function onUnhang(source)
    Ropes.unhang(source, true)
end

-- Gripping a rope anywhere along it, standing (Config.Grip): believed near the rope, hands free, not hanging. Their
-- game holds the node already; every other game is told, and holds it to their hand too.
local function refuseGrip(source, why)
    TriggerClientEvent('whip_rope:gripped', source, source, 0, 0)
    return false, why
end
local function onGrip(source, _, ropeId, nodeIndex)
    if not Config.Grip or Config.Grip.Enabled == false then return refuseGrip(source, 'Gripping ropes is off') end
    local rope = Ropes.all[ropeId]
    if not rope then return refuseGrip(source, 'That rope is gone') end
    if Ropes.locked(rope) or (rope.opts and rope.opts.noTake == true) then return refuseGrip(source) end
    if nodeIndex < 2 or nodeIndex > rope.nodes - 1 then return refuseGrip(source) end
    if Ropes.heldBy(source) then return refuseGrip(source, 'Your hands are full') end
    if Ropes.hanging[source] then return refuseGrip(source, 'Let go of the rope first') end
    if not Ropes.near(source, rope) then return refuseGrip(source, 'Too far away') end
    local ped = GetPlayerPed(source)
    if ped ~= 0 and GetVehiclePedIsIn(ped, false) ~= 0 then return refuseGrip(source, 'Get out of the vehicle first') end
    Ropes.gripping[source] = { serverRopeId = ropeId, nodeIndex = nodeIndex }
    for _, id in ipairs(GetPlayers()) do
        local target = tonumber(id)
        if target ~= source then TriggerClientEvent('whip_rope:gripped', target, source, ropeId, nodeIndex) end
    end
    Ropes.changed('grip', rope, source)
end
local function onUngrip(source)
    Ropes.ungrip(source, true)
end

-- A shooter's game says it shot a hanging player: believed if the target hangs and the shooter is someone else,
-- armed and in range; then the target falls off
local SHOT_RANGE = 300.0 + 20.0   -- the client's, plus ping

local function onShot(source, _, target)
    if not Config.PlayerHang.ShotKnocksOff then return false end
    if target == source or not Ropes.hanging[target] then return false end
    local ped = GetPlayerPed(source)
    if not ped or ped == 0 then return false end
    -- 0 when the server does not know yet: allowed, the range still holds
    if GetSelectedPedWeapon(ped) == `WEAPON_UNARMED` then return false end
    local me, them = Ropes.pedPos(source), Ropes.pedPos(target)
    if not me or not them or #(me - them) > SHOT_RANGE then return false end

    Ropes.debug('player', target, 'shot off the rope by', source)
    TriggerClientEvent('whip_rope:shotOff', target, me.x, me.y, me.z)
    Ropes.unhang(target, true)
end

-- ============================================================================
-- COILING IT UP (a bar the server times; the item to whoever coiled it)
-- ============================================================================

local function coilEnded(source) TriggerClientEvent('whip_rope:coilEnded', source) end

local function onCoil(source, player, ropeId)
    local rope = Ropes.all[ropeId]
    if not rope then coilEnded(source) return false, 'That rope is gone' end
    local held = Ropes.heldBy(source, true)
    if held ~= rope then coilEnded(source) return false, 'Hold one of its ends first' end
    -- A resource's rope is never an item
    if rope.byResource or not mayHandle(source, rope) then coilEnded(source) return false, "That rope isn't yours to coil up" end
    if rope.coiling then coilEnded(source) return false, 'Someone is already coiling it up' end

    rope.coiling = source
    local done = Whip.core:Progress(source, {
        label = 'Coiling up the rope',
        duration = Config.Item.CoilDuration or 3000,
        icon = 'pickup',
        item = Config.Item.Name,   -- the rope's picture in the bar's disc (the glyph if it has none)
        canCancel = true,
    })
    if Ropes.all[ropeId] == rope then rope.coiling = nil end
    coilEnded(source)
    if done ~= true then return false end   -- cancelled, or gone: nothing to say

    -- The bar ran: is it still there, still in their hands?
    if Ropes.all[ropeId] ~= rope or Ropes.heldBy(source, true) ~= rope then return false end
    Ropes.remove(ropeId)
    -- Not given: owed instead, never lost
    if not Ropes.giveItem(source, 1, 'rope coiled up') then
        Ropes.owe(player and player.charId, 1)
    end
end

-- ============================================================================
-- KEEPING EVERY GAME'S ROPE ALIKE
-- ============================================================================

-- The players near enough to a rope to simulate it (the drift is theirs only)
local function playersNear(rope)
    local points = {}
    for _, which in ipairs(WHICH) do
        local p = Ropes.endPos(rope[which])
        if p then points[#points + 1] = p end
    end
    local ownerAt = Ropes.pedPos(rope.owner)
    if ownerAt then points[#points + 1] = ownerAt end
    local range = (Config.Rope.SimulateRange or 120.0) + Ropes.length(rope) + 20.0
    local out = {}
    for _, id in ipairs(GetPlayers()) do
        local src = tonumber(id)
        local at = src and Ropes.pedPos(src)
        if at then
            for _, p in ipairs(points) do
                if #(at - p) <= range then out[#out + 1] = src break end
            end
        end
    end
    return out
end

-- How far a node can be from an end (m): twice its length, plus ping. A node said to be further is not believed.
local function driftReach(rope) return Ropes.length(rope) * 2.0 + 5.0 end

--- The owner's `nodes` that can be where they say: within driftReach of an end the server knows, or of the owner.
local function believable(rope, nodes)
    local points = {}
    for _, which in ipairs(WHICH) do
        local p = Ropes.endPos(rope[which])
        if p then points[#points + 1] = p end
    end
    if not points[1] then points[1] = Ropes.pedPos(rope.owner) end
    if not points[1] then return {} end
    local reach, out = driftReach(rope), {}
    for _, n in ipairs(nodes) do
        if n.i <= rope.nodes then
            local at = vector3(n.x, n.y, n.z)
            for _, p in ipairs(points) do
                if #(at - p) <= reach then out[#out + 1] = n break end
            end
        end
    end
    return out
end

-- A rope owner's batch, { { r = ropeId, n = { { i, x, y, z }, ... } }, ... }, passed on to the players near each
-- rope; a rope named twice counts once
local function onDrift(source, _, batch)
    local seen = {}
    for _, entry in ipairs(batch) do
        local rope = not seen[entry.r] and Ropes.all[entry.r]
        seen[entry.r] = true
        local nodes = rope and rope.owner == source and believable(rope, entry.n) or {}
        if nodes[1] then
            for _, target in ipairs(playersNear(rope)) do
                if target ~= source then
                    TriggerClientEvent('whip_rope:drift', target, entry.r, source, nodes)
                end
            end
        end
    end
end

-- A game asks for every rope. `restarted`: whip_rope restarted there, so its hang and kept list are gone.
local function onReady(source, _, restarted)
    if restarted then
        Ropes.unhang(source)
        Ropes.ungrip(source)
        Keepers.resend(source)
    end
    for _, rope in pairs(Ropes.all) do
        TriggerClientEvent('whip_rope:spawned', source, Ropes.payload(rope))
    end
    for hangingSource, hang in pairs(Ropes.hanging) do
        TriggerClientEvent('whip_rope:hung', source, hangingSource, hang.serverRopeId, hang.nodeIndex, hang.at,
            hang.steady == true)
    end
    for gripSource, grip in pairs(Ropes.gripping) do
        TriggerClientEvent('whip_rope:gripped', source, gripSource, grip.serverRopeId, grip.nodeIndex)
    end
end

-- ============================================================================
-- REGISTERED WITH WHIP
-- ============================================================================

Whip.register(function()
    local SE = function(name, schema, fn) exports.whip_core:SecureEvent('whip_rope:' .. name, schema, fn) end
    local ID = { 'ropeId', 'id', 1, 2147483647 }
    local END = { 'which', 'enum', WHICH }
    local function coord(name) return { name, 'number', -20000.0, 20000.0 } end
    local function off(name) return { name, 'number', -20.0, 20.0 } end
    -- A refusal before the handler (rate, a bad value): their game puts the rope back
    local function correctOnReject(src, _, raw)
        Ropes.correct(src, tonumber(type(raw) == 'table' and raw[1]))
    end
    -- Ends change in quick runs; a refusal is corrected
    local endSchema = function(params)
        return { rateLimit = 150, burst = 6, onReject = correctOnReject, params = params }
    end

    SE('take', endSchema({ ID, END }), onTake)
    SE('place', endSchema({ ID, END, coord('x'), coord('y'), coord('z') }), onPlace)
    SE('tieMap', endSchema({ ID, END, coord('x'), coord('y'), coord('z') }), onTieMap)
    SE('release', endSchema({ ID, END }), onRelease)
    SE('tieVehicle', endSchema({ ID, END, { 'netId', 'id', 1, 2147483647 }, off('ox'), off('oy'), off('oz') }), onTieVehicle)
    SE('tieLocalVehicle', endSchema({ ID, END, { 'model', 'number', -2147483648, 4294967295 },
        coord('wx'), coord('wy'), coord('wz'), off('ox'), off('oy'), off('oz'),
        coord('px'), coord('py'), coord('pz') }), onTieLocalVehicle)
    SE('tieObject', endSchema({ ID, END, { 'netId', 'id', 0, 2147483647 },   -- 0: a map prop
        { 'model', 'number', -2147483648, 4294967295 },
        coord('wx'), coord('wy'), coord('wz'), off('ox'), off('oy'), off('oz'),
        coord('px'), coord('py'), coord('pz') }), onTieObject)
    -- An explosion can take several tied props at once
    SE('lost', { rateLimit = 250, burst = 10, onReject = correctOnReject, params = { ID, END } }, onLost)
    -- A rope pulled past its strength (XPBD, Xpbd.Breaking): rare, one end at a time
    SE('snap', { rateLimit = 500, burst = 2, onReject = correctOnReject, params = { ID, END } }, onSnap)

    SE('hang', {
        rateLimit = 500, burst = 3,
        onReject = function(src) TriggerClientEvent('whip_rope:unhung', src, src) end,
        -- steady: taken hold of calmly, the body starts in the climbing pose (optional: older games send none)
        params = { ID, { 'nodeIndex', 'id', 1, 4096 }, { 'steady', 'bool', false } },
    }, onHang)
    -- A climber's place on the rope: every Climb.SendMs (200 by default) while they move, and once as they stop
    -- A swinger's way: as it changes, and every Swing.SendMs (150 by default) while it goes on
    SE('hangSwing', {
        rateLimit = 60, burst = 6, sheet = 'light',
        params = { ID, { 'x', 'number', -1.0, 1.0 }, { 'y', 'number', -1.0, 1.0 } },
    }, onHangSwing)
    SE('hangMove', {
        rateLimit = 100, burst = 4, sheet = 'light',
        onReject = function(src, _, raw) refuseClimb(src, tonumber(type(raw) == 'table' and raw[1])) end,
        params = { ID, { 'at', 'number', 2.0, 4096.0 } },
    }, onHangMove)
    -- Letting go must never be refused: down, dead or not, however often
    SE('unhang', { rateLimit = false, whileDead = true }, onUnhang)
    SE('grip', {
        rateLimit = 300, burst = 3,
        onReject = function(src) TriggerClientEvent('whip_rope:gripped', src, src, 0, 0) end,
        params = { ID, { 'nodeIndex', 'id', 1, 4096 } },
    }, onGrip)
    -- letting go is never refused
    SE('ungrip', { rateLimit = false, whileDead = true }, onUngrip)
    -- At most one a second for each player shot at (the client's), a few people hanging at once
    SE('shot', { rateLimit = 200, burst = 5, params = { { 'target', 'id', 1, 2147483647 } } }, onShot)

    SE('coil', {
        rateLimit = 1000, burst = 2,
        onReject = function(src) TriggerClientEvent('whip_rope:coilEnded', src) end,
        params = { ID },
    }, onCoil)

    -- One batch every DriftRateMs (250 by default), however many ropes the owner has out
    SE('drift', {
        rateLimit = 100, burst = 4, sheet = 'light',
        params = { { 'batch', 'list', {
            { 'r', 'id', 1, 2147483647 },
            { 'n', 'list', { { 'i', 'id', 1, 4096 }, coord('x'), coord('y'), coord('z') }, 8 },
        }, 20 } },
    }, onDrift)

    -- A rope two games move: each game's batch every 250 ms, passed on to the other (server/keep.lua)
    SE('span', {
        rateLimit = 100, burst = 4, sheet = 'light',
        params = { { 'batch', 'list', {
            { 'r', 'id', 1, 2147483647 },
            { 'x', 'number', -1000.0, 1000.0 }, { 'y', 'number', -1000.0, 1000.0 }, { 'z', 'number', -1000.0, 1000.0 },
        }, 20 } },
    }, Keepers.onSpan)

    SE('ready', { rateLimit = 2000, burst = 2, whileDead = true, params = { { 'restarted', 'bool', false } } }, onReady)
end)

-- ============================================================================
-- THINGS NOBODY ASKED FOR
-- ============================================================================

-- A car or networked prop an end was tied to stopped existing (despawned, put in a garage, deleted):
-- that end hangs loose, where it was last seen (rope.seen, the server's own: never sent)
CreateThread(function()
    while true do
        Wait(2000)
        for _, rope in pairs(Ropes.all) do
            local changed = { origin = false, tail = false }
            for _, which in ipairs(WHICH) do
                local e = rope[which]
                if (e.type == 'vehicle' or e.type == 'object') and (e.netId or 0) > 0 then
                    local entity = Ropes.entityOf(e.netId)
                    local seen = rope.seen and rope.seen[which]
                    if not entity then
                        rope[which] = Ropes.loose(e, seen and seen.netId == e.netId and seen.at or nil)
                        changed[which] = true
                    else
                        rope.seen = rope.seen or {}
                        rope.seen[which] = { netId = e.netId, at = Ropes.endPos(e) }
                    end
                end
            end
            if changed.origin or changed.tail then
                Ropes.debug('rope', rope.id, 'came loose: what it was tied to is gone')
                Ropes.sendEnds(rope, changed.origin, changed.tail)
            end
        end
    end
end)

-- Every few seconds, every game is told which ropes there are and where their ends are: it builds
-- the ones that came near it and drops the ones that are gone. Once more after the last one goes.
CreateThread(function()
    local sentEmpty = true
    while true do
        Wait(5000)
        if next(Ropes.all) or not sentEmpty then
            local list = {}
            for id, rope in pairs(Ropes.all) do
                list[#list + 1] = { id = id, owner = rope.owner, originPosition = rope.originPosition,
                                    origin = rope.origin, tail = rope.tail }
            end
            TriggerClientEvent('whip_rope:list', -1, { maxId = Ropes.nextId - 1, ropes = list })
            sentEmpty = #list == 0
        end
    end
end)

-- Dying lets go of the rope, both ways
AddEventHandler('whip_core:player:died', function(e)
    local source = type(e) == 'table' and e.source
    if not source then return end
    Ropes.unhang(source)
    Ropes.letGo(source)
end)

-- Leaving: a disconnect fires both of these (playerGone is safe twice)
AddEventHandler('whip_core:player:logout', function(e)
    local source = type(e) == 'table' and e.source
    if source then Ropes.playerGone(source) end
end)
AddEventHandler('playerDropped', function()
    local src = source
    Ropes.playerGone(src)
end)

-- ============================================================================
-- ADMIN COMMANDS (the console, or whip.devtools in developer mode)
-- ============================================================================

Whip.command('ropes', { dev = true, whileDead = true }, function()
    local n = 0
    print('=== whip_rope: ropes out ===')
    for id, rope in pairs(Ropes.all) do
        local function say(e)
            if e.type == 'held' then return 'held by #' .. tostring(e.heldBy) end
            if e.type == 'vehicle' or e.type == 'object' then return ('%s (net %s)'):format(e.type, tostring(e.netId)) end
            return e.type
        end
        -- (a resource's rope has owner 0; GetPlayerName throws outside 1-65535)
        local owner = tonumber(rope.owner) or 0
        local name = rope.byResource and ('resource ' .. tostring(rope.byResource))
            or (owner >= 1 and owner <= 65535 and GetPlayerName(owner)) or '?'
        print(('  #%d  owner %s (%s)  origin: %s  tail: %s  %ds old'):format(id,
            name, tostring(rope.owner), say(rope.origin), say(rope.tail), os.time() - rope.createdAt))
        n = n + 1
    end
    print(('%d rope(s); %d player(s) hanging'):format(n, (function()
        local h = 0
        for _ in pairs(Ropes.hanging) do h = h + 1 end
        return h
    end)()))
end)

-- Every rope taken in, each given back to its owner (now or at next login); a resource's rope goes and its resource is
-- told (whip_rope:ropeRemoved)
Whip.command('clearropes', { dev = true, whileDead = true }, function()
    local ids = {}
    for id in pairs(Ropes.all) do ids[#ids + 1] = id end
    for _, id in ipairs(ids) do
        local rope = Ropes.all[id]
        local charId = not rope.byResource and Whip.core:GetCharId(rope.owner)
        if rope.byResource then
            Ropes.remove(id, 'cleared by an admin')
        elseif charId and charId == rope.ownerCharId then
            Ropes.remove(id)
            if not Ropes.giveItem(rope.owner, 1, 'ropes cleared by an admin') then
                Ropes.owe(rope.ownerCharId, 1)
            end
        else
            Ropes.owe(rope.ownerCharId, 1)
            Ropes.remove(id)
        end
    end
    print(('[whip_rope] cleared %d rope(s)'):format(#ids))
end)
