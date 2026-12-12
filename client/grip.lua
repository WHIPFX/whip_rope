--[[
    whip_rope — GRIPPING A ROPE ANYWHERE ALONG IT (Config.Grip)

    A player stands holding one node of a rope in their hand: it is held there like a held end (the solver sweeps it
    to the hand each step), and both sides of the rope hang from it. They walk with it; the part to a pinned end is a
    leash, so they go no further from that end than the rope between it and their hand. A key lets go.
    Every game holds every gripper's node to that player's hand (Rope.Grips, from whip_rope:gripped).
]]

Rope.Grip = {}
local G = Rope.Grip

local grips = {}   -- [serverId] = { serverRopeId, nodeIndex }
Rope.Grips = grips

local LEASH_LET_GO = 2.0   -- m past the leash in one frame (a fall, a teleport): the rope leaves the hand

function G.Enabled()
    local c = Config.Grip
    return c ~= nil and c.Enabled ~= false
end

--- The grip this game's player has, or nil.
function G.Mine()
    return grips[Rope.MyServerId()]
end

--- The hand of `serverId`'s ped (Config.Grip.Bone), or nil when their ped is not here.
function G.Hand(serverId)
    local ped = Rope.PedOf(serverId)
    if not ped then return nil end
    return GetPedBoneCoords(ped, (Config.Grip and Config.Grip.Bone) or 57005, 0.0, 0.0, 0.0)
end

--- For the solvers: this rope's gripped nodes with the hand each is in, { { i, at }, ... }, or nil.
function G.On(rope)
    local id = rope.serverRopeId
    if not id or next(grips) == nil then return nil end
    local out = nil
    for sid, g in pairs(grips) do
        if g.serverRopeId == id and rope.nodes[g.nodeIndex] then
            local hand = G.Hand(sid)
            if hand then
                out = out or {}
                out[#out + 1] = { i = g.nodeIndex, at = hand }
            end
        end
    end
    return out
end

--- Nodes pinned by a grip in the last step are loose again (a grip let go, or moved), before this step pins its own.
function G.Unpin(rope)
    local pinned = rope.gripPinned
    if not pinned then return end
    for i in pairs(pinned) do
        local node = rope.nodes[i]
        if node and i ~= 1 and i ~= #rope.nodes then node.pinned = false end
    end
    rope.gripPinned = nil
end

--- The classic engine: each gripped node put in the hand and pinned (its constraints leave pinned nodes be).
function G.PinClassic(rope)
    G.Unpin(rope)
    local gripped = G.On(rope)
    if not gripped then return end
    rope.gripPinned = {}
    for _, g in ipairs(gripped) do
        local node = rope.nodes[g.i]
        node.position, node.previousPosition, node.pinned = g.at, g.at, true
        rope.gripPinned[g.i] = true
    end
end

--- The node of `rope` nearest `pos` that can be gripped (never an end), and how far.
local function nearestNode(rope, pos)
    local best, bestI = math.huge, nil
    for i = 2, #rope.nodes - 1 do
        local d = #(pos - rope.nodes[i].position)
        if d < best then best, bestI = d, i end
    end
    return bestI, best
end

--- May this game's player grip rope `ropeId` now? true, or false and why.
function G.Can(ropeId)
    if not G.Enabled() then return false, 'gripping a rope is off' end
    local rope = Rope.System.ropes[ropeId]
    if not rope then return false, 'no such rope here' end
    if rope.opts and (rope.opts.locked or rope.opts.noTake == true) then return false, "that rope can't be taken hold of" end
    if Rope.IsPlayerHanging() then return false, 'Let go of the rope first' end
    if Rope.MyHeld() then return false, 'Your hands are full' end
    if IsPedInAnyVehicle(PlayerPedId(), false) then return false, 'Get out of the vehicle first' end
    return true
end

--- Grip rope `ropeId` at `nodeIndex` (2 .. last but one; nil: the node nearest the hand, within Config.Grip.Reach).
--- true, or false and why.
function G.Take(ropeId, nodeIndex)
    local ok, why = G.Can(ropeId)
    if not ok then return false, why end
    local rope = Rope.System.ropes[ropeId]
    local me = Rope.MyServerId()
    if nodeIndex then
        nodeIndex = math.floor(tonumber(nodeIndex) or 0)
        if nodeIndex < 2 or nodeIndex > #rope.nodes - 1 then return false, 'no such node' end
    else
        local hand = G.Hand(me) or GetEntityCoords(PlayerPedId())
        local d
        nodeIndex, d = nearestNode(rope, hand)
        if not nodeIndex or d > ((Config.Grip and Config.Grip.Reach) or 1.6) then return false, 'too far from the rope' end
    end
    if grips[me] then G.Release(true) end
    grips[me] = { serverRopeId = rope.serverRopeId, nodeIndex = nodeIndex }
    TriggerServerEvent('whip_rope:grip', rope.serverRopeId, nodeIndex)
    return true
end

--- Let go of the rope this game's player grips. `tell` false when the server already knows.
function G.Release(tell)
    local me = Rope.MyServerId()
    if not grips[me] then return false end
    grips[me] = nil
    if tell ~= false then TriggerServerEvent('whip_rope:ungrip') end
    return true
end

--- The server's word: `serverId` grips `serverRopeId` at `nodeIndex` (0: lets go, or a grip of ours refused).
function G.Heard(serverId, serverRopeId, nodeIndex)
    if not serverId then return end
    if not nodeIndex or nodeIndex == 0 then
        grips[serverId] = nil
        return
    end
    -- Our own grip was set when we took it
    if serverId == Rope.MyServerId() then return end
    grips[serverId] = { serverRopeId = serverRopeId, nodeIndex = nodeIndex }
end

--- Everyone off a rope that is going.
function G.ForgetRope(serverRopeId)
    for sid, g in pairs(grips) do
        if g.serverRopeId == serverRopeId then grips[sid] = nil end
    end
end

--- The leash: how far this game's player's hand may be from each pinned end of the rope, along the rope between them
--- (its links), and their ped put back inside it on the ground (sideways only). Past it by LEASH_LET_GO at once (a
--- fall, a teleport): the rope leaves the hand. Answers false when it let go.
function G.Leash(rope, g, ped, hand)
    local nodes = rope.nodes
    local link = Rope.LinkLength(rope)
    local slack = (Config.Grip and Config.Grip.LeashSlack) or 1.0
    for _, which in ipairs({ 'origin', 'tail' }) do
        local node = which == 'origin' and nodes[1] or nodes[#nodes]
        if node.pinned then
            local along = (which == 'origin' and (g.nodeIndex - 1) or (#nodes - g.nodeIndex)) * link * slack
            local e = node.position
            local dx, dy, dz = hand.x - e.x, hand.y - e.y, hand.z - e.z
            local d = math.sqrt(dx * dx + dy * dy + dz * dz)
            if d > along then
                if d > along + LEASH_LET_GO or math.abs(dz) >= along then
                    G.Release(true)
                    return false
                end
                local h = math.sqrt(dx * dx + dy * dy)
                local maxH = math.sqrt(along * along - dz * dz)
                if h > maxH and h > 1e-3 then
                    local back = h - maxH
                    local ox, oy = dx / h, dy / h
                    local p = GetEntityCoords(ped)
                    -- Put back with its tasks kept (the fifth argument): dropping them every frame the rope is
                    -- taut froze the walk, so the player could neither walk along the leash nor back
                    SetEntityCoordsNoOffset(ped, p.x - ox * back, p.y - oy * back, p.z, true, false, false)
                    -- and no speed left outward, only along the leash or back in
                    local v = GetEntityVelocity(ped)
                    local out = v.x * ox + v.y * oy
                    if out > 0.0 then SetEntityVelocity(ped, v.x - ox * out, v.y - oy * out, v.z) end
                end
            end
        end
    end
    return true
end

-- This game's grip: the let-go key, the leash, and let go when the rope or the player can't go on holding it
CreateThread(function()
    while true do
        local g = G.Mine()
        if not g then
            Wait(250)
        else
            Wait(0)
            local rope = Rope.System.ropes[g.serverRopeId]
            local ped = PlayerPedId()
            if not rope or not rope.nodes[g.nodeIndex] or not G.Enabled() or IsEntityDead(ped)
                or IsPedInAnyVehicle(ped, false) or Rope.IsPlayerHanging() then
                G.Release(true)
            elseif IsControlJustPressed(0, (Config.Grip and Config.Grip.LetGoKey) or 73) then
                G.Release(true)
            else
                local hand = G.Hand(Rope.MyServerId())
                if hand then G.Leash(rope, g, ped, hand) end
            end
        end
    end
end)
