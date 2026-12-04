--[[
    A resource's rope (server/api.lua) on this game, and the client exports. Its `opts`: locked (nobody grabs, ties,
    coils or hangs off it), look (its own pieces), collide (its own world probing), heldAt (a held end sits on the
    prop of that model in the hand) and watch (tell the server when it is pulled past `stretch` for `holdMs`, or a
    map prop it is tied to breaks).
]]

local WATCH_TICK_MS = 100
local HELD_LOOK_MS = 500   -- ms: a hand with no such prop found in it is looked in again after this

--- Load a rope's own look models before it is drawn (drawn before they load, it keeps the usual pieces). Waits: from
--- a thread.
function Rope.LoadOwnLook(rope)
    local look = rope.opts and rope.opts.look
    if not look then return end
    for _, model in ipairs({ look.model, look.modelNoShadow }) do
        if model and IsModelInCdimage(model) and not HasModelLoaded(model) then Whip.core:LoadModel(model) end
    end
end

--- The model of a rope's own pieces (the no-shadow one when Visuals.SegmentShadows is off), or nil.
function Rope.OwnLookModel(rope)
    local look = rope.opts and rope.opts.look
    if not look then return nil end
    if Config.Visuals.SegmentShadows == false and look.modelNoShadow then return look.modelNoShadow end
    return look.model
end

--- For a rope with `heldAt`: the held end on the prop of that model in `heldBy`'s hand, at its offset, or nil (the
--- hand is used). The prop found is kept on the rope while it is still on that player.
function Rope.HeldPropEnd(rope, heldBy)
    local at = rope.opts and rope.opts.heldAt
    local ped = at and heldBy and Rope.PedOf(heldBy)
    if not ped then return nil end
    local n = rope.heldProp
    if not (n and DoesEntityExist(n) and IsEntityAttachedToEntity(n, ped)) then
        rope.heldProp = nil
        local now = GetGameTimer()
        if rope.heldPropLookAt and now < rope.heldPropLookAt then return nil end
        rope.heldPropLookAt = now + HELD_LOOK_MS
        local hand = GetWorldPositionOfEntityBone(ped, GetPedBoneIndex(ped, 57005))
        n = GetClosestObjectOfType(hand.x, hand.y, hand.z, 0.6, at.model, false, false, false)
        if not n or n == 0 or not IsEntityAttachedToEntity(n, ped) then return nil end
        rope.heldProp = n
    end
    local o = at.offset
    return GetOffsetFromEntityInWorldCoords(n, o.x + 0.0, o.y + 0.0, o.z + 0.0)
end

--- The car or prop a rope's end is tied to on this game, or false and why (not tied, not streamed in, no such rope).
---@param id number   the rope's id from CreateRope
---@param which string 'origin' | 'tail'
---@return number|false entity
---@return string|nil why
exports('GetRopeEndEntity', function(id, which)
    local rope = Rope.GetRopeByServerId(tonumber(id))
    if not rope then return false, 'no such rope here' end
    if which ~= 'origin' and which ~= 'tail' then return false, "which is 'origin' or 'tail'" end
    local entity = rope[which .. 'Entity']
    if entity and DoesEntityExist(entity) then return entity end
    return false, 'not tied to a car or prop here'
end)

--- The pull at each end (N): XPBD's tension through it, or the Verlet engines' pull on a car or prop there.
local function pullsOf(rope)
    local xpbd = Rope.Xpbd.On()
    return (xpbd and rope.originTension or rope.originPullN) or 0.0, (xpbd and rope.tailTension or rope.tailPullN) or 0.0
end

--- The pull at each end now, or false and why.
---@param id number   the rope's id from CreateRope
---@return table|false tension { origin = N, tail = N, engine = 'classic' | 'verlet' | 'xpbd' }
---@return string|nil why
exports('GetRopeTension', function(id)
    local rope = Rope.GetRopeByServerId(tonumber(id))
    if not rope then return false, 'no such rope here' end
    local origin, tail = pullsOf(rope)
    return { origin = origin, tail = tail, engine = Rope.Engine() }
end)

--- A rope's state here for tests and tools (stretch, end pulls, node speeds, rest), or false and why.
---@param id number   the rope's id from CreateRope
---@return table|false state
---@return string|nil why
exports('GetRopeState', function(id)
    local rope = Rope.GetRopeByServerId(tonumber(id))
    if not rope then return false, 'no such rope here' end
    local nodes = rope.nodes
    local n = #nodes
    local length = (n - 1) * Rope.LinkLength(rope)
    local span = n > 1 and #(nodes[n].position - nodes[1].position) or 0.0
    -- Each node's speed since the calling resource last asked (over its last step the first time)
    local now = GetGameTimer()
    local who = GetInvokingResource() or GetCurrentResourceName()
    rope.stateSeen = rope.stateSeen or {}
    local last = rope.stateSeen[who]
    local seen = last and last.snap
    local elapsed = seen and (now - last.at) / 1000.0 or 0.0
    if not seen or #seen ~= n or elapsed <= 0.0 or elapsed > 1.0 then seen = nil end
    local dt = rope.lastStepDt or Rope.Const.REF_DT
    if dt <= 0 then dt = Rope.Const.REF_DT end
    local sum, top = 0.0, 0.0
    local snap = {}
    for i = 1, n do
        local node = nodes[i]
        snap[i] = node.position
        if i > 1 and i < n then
            local v
            if seen then
                v = #(node.position - seen[i]) / elapsed
            else
                v = #(node.position - (node.previousPosition or node.position)) / dt
            end
            sum = sum + v * v
            if v > top then top = v end
        end
    end
    if elapsed > 0.0 or not last then rope.stateSeen[who] = { snap = snap, at = now } end
    local origin, tail = pullsOf(rope)
    return {
        engine = Rope.Engine(),
        simulated = rope.simulated ~= false,
        resting = rope.resting == true,
        nodes = n,
        length = length,
        span = span,
        stretch = length > 0 and span / length - 1.0 or 0.0,
        -- the pull on each end (N): XPBD's tension through it, classic's pull on what is tied there
        origin = origin,
        tail = tail,
        -- what a car or prop there is pulled with (N), both engines
        originPull = rope.originPullN or 0.0,
        tailPull = rope.tailPullN or 0.0,
        tension = rope.debugTension or 0.0,
        nodeSpeed = n > 2 and math.sqrt(sum / (n - 2)) or 0.0,
        nodeSpeedMax = top,
        originMass = rope.originMass or false,
        tailMass = rope.tailMass or false,
        look = rope.lookStyle or false,
        -- Why it is not resting, and what last woke it and how often
        restWhy = rope.resting and 'resting' or rope.restWhy or false,
        wokeWhy = rope.wokeWhy or false,
        wokeCount = rope.wokeCount or 0,
        -- The last node that kept it from resting: which, of how many, its move (m), its height over the ground
        -- (false: none), and when
        restMoved = rope.restMoved and {
            node = rope.restMoved.node, of = rope.restMoved.of, x = rope.restMoved.x, y = rope.restMoved.y,
            z = rope.restMoved.z, ground = rope.restMoved.ground, at = rope.restMoved.at,
        } or false,
        -- Caught on another rope, pulling what it is tied to over it (ropes taking each other's weight)
        onOtherRope = rope.wrap ~= nil,
    }
end)

--- Where node `index` of a rope is here ({ x, y, z }; 1 the origin, the last the tail), or false and why.
---@param id number
---@param index number
exports('GetRopeNode', function(id, index)
    local rope = Rope.GetRopeByServerId(tonumber(id))
    if not rope then return false, 'no such rope here' end
    local node = rope.nodes[math.floor(tonumber(index) or 0)]
    if not node then return false, 'no such node' end
    local p = node.position
    return { x = p.x, y = p.y, z = p.z }
end)

--- Hang this game's player off rope `id` from `node` (2 .. last but one; nearest if nil): true, or false and why.
exports('HangOnRope', function(id, node)
    return Rope.HangOnRope(tonumber(id), node)
end)

--- This game's player lets go of the rope they hang from: true, or false when they hang from none.
exports('LetGoOfRope', function()
    return Rope.DetachPlayerFromRope(true)
end)

--- This game's player's hang: { hanging = false }, or its rope, node, body, tie and rearm/retie counts.
exports('GetHangState', function()
    local me = Rope.MyServerId()
    local h = Rope.HangingPlayers[me]
    if not h then return { hanging = false } end
    local rope = Rope.System.ropes[h.serverRopeId]
    local node = rope and rope.nodes[h.nodeIndex]
    local c = Rope.Clones[me]
    local rig = c and c.rig
    local p = node and node.position
    return {
        hanging = true, rope = h.serverRopeId, node = h.nodeIndex,
        nodePos = p and { x = p.x, y = p.y, z = p.z } or false,
        ownBody = Rope.HangOwnBody == true,
        body = c and c.ped or false,
        tied = rig and rig.tied == true or false,
        point = rig and (rig.driven and 'driven' or 'frozen') or false,
        rearmed = rig and rig.rearmed or 0,
        retied = rig and rig.retied or 0,
    }
end)

--- Does this game run one of the rope's ends (this player's hand, or a car or prop it moves)?
local function runsAnEnd(rope)
    local me = Rope.MyServerId()
    for _, which in ipairs(Rope.ENDS) do
        if rope[which .. 'Type'] == 'held' and rope[which .. 'HeldBy'] == me then return true end
        if Rope.Phys.movesHere(rope, which) then return true end
    end
    return false
end

-- The watch: ten times a second for every watched rope here, idle while no rope is awake
CreateThread(function()
    local since, told, brokenTold = {}, {}, {}
    while true do
        Wait(Rope.AnyAwake() and WATCH_TICK_MS or Rope.Const.IDLE_MS)
        local now = GetGameTimer()
        for key, rope in pairs(Rope.System.ropes) do
            local w = rope.opts and rope.opts.watch
            if w and rope.serverRopeId then
                -- Pulled past its stretch, held that long
                if w.stretch and runsAnEnd(rope) then
                    local nodes = rope.nodes
                    local length = (#nodes - 1) * Rope.LinkLength(rope)
                    local stretch = #(nodes[1].position - nodes[#nodes].position) / length - 1.0
                    if stretch > w.stretch then
                        since[key] = since[key] or now
                        if now - since[key] >= (w.holdMs or 250) and (not told[key] or now - told[key] > 3000) then
                            told[key] = now
                            TriggerServerEvent('whip_rope:stretched', rope.serverRopeId)
                        end
                    else
                        since[key] = nil
                    end
                else
                    since[key] = nil
                end
                -- A map prop an end is tied to, blown up where it stands
                if w.broken then
                    local toldAt = brokenTold[key] or {}
                    brokenTold[key] = toldAt
                    for _, which in ipairs({ 'origin', 'tail' }) do
                        local ent = rope[which .. 'Type'] == 'object' and not rope[which .. 'NetId'] and rope[which .. 'Entity']
                        if ent and DoesEntityExist(ent) and HasObjectBeenBroken(ent) then
                            if not toldAt[which] or now - toldAt[which] > 3000 then
                                toldAt[which] = now
                                TriggerServerEvent('whip_rope:endBroken', rope.serverRopeId, which)
                            end
                        else
                            toldAt[which] = nil
                        end
                    end
                end
            end
        end
        for key in pairs(since) do if not Rope.System.ropes[key] then since[key], told[key] = nil, nil end end
        for key in pairs(brokenTold) do if not Rope.System.ropes[key] then brokenTold[key] = nil end end
    end
end)
