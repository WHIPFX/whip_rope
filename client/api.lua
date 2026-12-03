--[[
    whip_rope — A RESOURCE'S ROPE, ON THIS GAME

    How a rope a resource made (server/api.lua) behaves here, from its `opts`:

      locked    nobody grabs, ties, coils or hangs off it: no prompts, and holding its end is not holding a rope
                (client/state.lua MyHeld, client/ui.lua, client/interaction.lua)
      look      its own pieces (client/visuals.lua, client/mesh.lua), loaded here before it is drawn
      collide   its own probing of the world (client/collision.lua)
      heldAt    a held end sits on the prop of that model in the hand (a nozzle's back), not the hand itself
                (client/physics.lua asks Rope.HeldPropEnd)
      watch     pulled past `stretch` for `holdMs`, said to the server (whip_rope:stretched) by the game that runs
                one of its ends — a car or prop's owner, or the player holding it; a map prop it is tied to blown up
                (`broken`), said by a game near it (whip_rope:endBroken). The server checks, and tells its resource.
]]

local WATCH_TICK_MS = 100
local HELD_LOOK_MS = 500   -- a hand with no such prop found in it is looked in again after this

--- Its own look's models in memory before it is drawn (client/interaction.lua's Rope.EnsureRopeProps): client/visuals.lua
--- draws in its own look only when loaded, and the rope's own when it will not load, so one drawn before they load
--- keeps the rope's own pieces for good. Waits: from a thread.
function Rope.LoadOwnLook(rope)
    local look = rope.opts and rope.opts.look
    if not look then return end
    for _, model in ipairs({ look.model, look.modelNoShadow }) do
        if model and IsModelInCdimage(model) and not HasModelLoaded(model) then Whip.core:LoadModel(model) end
    end
end

--- The model a rope's pieces are drawn in: its own look's (with shadows, or the no-shadow one when the rope's are
--- off: Visuals.SegmentShadows), or nil for the rope's own.
function Rope.OwnLookModel(rope)
    local look = rope.opts and rope.opts.look
    if not look then return nil end
    if Config.Visuals.SegmentShadows == false and look.modelNoShadow then return look.modelNoShadow end
    return look.model
end

--- Where a held end is, for a rope with `heldAt`: on the prop of that model in `heldBy`'s hand (on every game, tied
--- to the hand), at its offset — or nil when this game has none on them (the hand then, client/physics.lua). The prop
--- found is kept on the rope while it is still on that player.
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

--- The car or prop a rope's end is tied to on this game, or nil (not tied to one, not streamed in here yet, or no such
--- rope here). An end moved with SetRopeEnd (server/api.lua) has reached this game once this answers the new one.
---@param id number   the rope's id, as CreateRope gave it
---@param which string 'origin' | 'tail'
---@return number|nil entity
exports('GetRopeEndEntity', function(id, which)
    local rope = Rope.GetRopeByServerId(tonumber(id))
    if not rope or (which ~= 'origin' and which ~= 'tail') then return nil end
    local entity = rope[which .. 'Entity']
    if entity and DoesEntityExist(entity) then return entity end
    return nil
end)

--- How hard the rope pulls at each end right now, in newtons, as this game works it out. With the XPBD engine
--- (Config.Physics.Solver) it is the real tension through each end, at a hand or a post too; with Classic, what its
--- pull model hands a car or prop tied there (0 at a hand, a post or the ground). false and why when there is no such
--- rope on this game.
---@param id number   the rope's id, as CreateRope gave it
---@return table|false tension { origin = N, tail = N, engine = 'classic' | 'xpbd' }
---@return string|nil why
exports('GetRopeTension', function(id)
    local rope = Rope.GetRopeByServerId(tonumber(id))
    if not rope then return false, 'no such rope here' end
    local xpbd = Rope.Xpbd.On()
    return {
        origin = (xpbd and rope.originTension or rope.originPullN) or 0.0,
        tail = (xpbd and rope.tailTension or rope.tailPullN) or 0.0,
        engine = xpbd and 'xpbd' or 'classic',
    }
end)

--- A rope's state on this game, in plain numbers, for a test or a tool that compares the engines (whip_test): how
--- stretched it is, how hard it pulls at each end, how fast its nodes move, whether it sleeps. false and why when
--- there is no such rope here.
---@param id number   the rope's id, as CreateRope gave it
---@return table|false state
---@return string|nil why
exports('GetRopeState', function(id)
    local rope = Rope.GetRopeByServerId(tonumber(id))
    if not rope then return false, 'no such rope here' end
    local nodes = rope.nodes
    local n = #nodes
    local length = (n - 1) * Rope.LinkLength(rope)
    local span = n > 1 and #(nodes[n].position - nodes[1].position) or 0.0
    -- Each node's speed: how far it has moved since the last time this was asked (what is seen; the engines' own
    -- velocities differ in kind), or over its last step the first time
    local now = GetGameTimer()
    local seen = rope.stateSeen
    local elapsed = seen and (now - rope.stateSeenAt) / 1000.0 or 0.0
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
    if elapsed > 0.0 or not rope.stateSeen then rope.stateSeen, rope.stateSeenAt = snap, now end
    return {
        engine = Rope.Xpbd.On() and 'xpbd' or 'classic',
        simulated = rope.simulated ~= false,
        resting = rope.resting == true,
        nodes = n,
        length = length,
        span = span,
        stretch = length > 0 and span / length - 1.0 or 0.0,
        -- the pull on each end (N): XPBD's tension through it, classic's pull on what is tied there
        origin = (Rope.Xpbd.On() and rope.originTension or rope.originPullN) or 0.0,
        tail = (Rope.Xpbd.On() and rope.tailTension or rope.tailPullN) or 0.0,
        -- what a car or prop there is pulled with (N), both engines
        originPull = rope.originPullN or 0.0,
        tailPull = rope.tailPullN or 0.0,
        tension = rope.debugTension or 0.0,
        nodeSpeed = n > 2 and math.sqrt(sum / (n - 2)) or 0.0,
        nodeSpeedMax = top,
        originMass = rope.originMass or false,
        tailMass = rope.tailMass or false,
        look = rope.lookStyle or false,
        -- Why it is not resting (main.lua's look, ten times a second), and what last woke it and how often
        restWhy = rope.resting and 'resting' or rope.restWhy or false,
        wokeWhy = rope.wokeWhy or false,
        wokeCount = rope.wokeCount or 0,
        -- The last node that kept it from resting by moving: which, of how many, its move (m) since it was last still,
        -- its height over the ground it last found (false: none), and when (GetGameTimer)
        restMoved = rope.restMoved and {
            node = rope.restMoved.node, of = rope.restMoved.of, x = rope.restMoved.x, y = rope.restMoved.y,
            z = rope.restMoved.z, ground = rope.restMoved.ground, at = rope.restMoved.at,
        } or false,
        -- Caught on another rope, pulling what it is tied to over it (ropes taking each other's weight)
        onOtherRope = rope.wrap ~= nil,
    }
end)

--- Where a rope's node is on this game ({ x, y, z }: 1 its origin, the last its tail), or false and why.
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

--- Hang this game's player off a rope, as its Hang prompt does (the same checks, here and on the server), from node
--- `node` (2 .. its last but one), or the node nearest them when left out. For a test or a tool. true, or false and
--- why. Nobody hangs off a locked rope, nor one made with hang = false.
exports('HangOnRope', function(id, node)
    if not Rope.GetRopeByServerId(tonumber(id)) then return false, 'no such rope here' end
    return Rope.HangOnRope(tonumber(id), node)
end)

--- This game's player lets go of the rope they hang from. true, or false when they hang from none.
exports('LetGoOfRope', function()
    return Rope.DetachPlayerFromRope(true)
end)

--- This game's player's hang: { hanging = false }, or which rope and node, where that node is, the body on it (a
--- ped: their own as a ragdoll, else a stand-in), whether the ragdoll's tie is made, and how often the game ended the
--- ragdoll (rearmed) or broke the tie (retied) and it was made again.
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

--- Does this game run one of the rope's ends (and so say how it is pulled)? A car or networked prop it owns, or a
--- hand that is this player's.
local function runsAnEnd(rope)
    local me = Rope.MyServerId()
    for _, which in ipairs({ 'origin', 'tail' }) do
        local t = rope[which .. 'Type']
        if t == 'held' and rope[which .. 'HeldBy'] == me then return true end
        local ent = (t == 'vehicle' or t == 'object') and rope[which .. 'Entity']
        if ent and DoesEntityExist(ent) and NetworkGetEntityIsNetworked(ent) and NetworkGetEntityOwner(ent) == PlayerId() then
            return true
        end
    end
    return false
end

-- The watch: one thread, ten times a second, for every watched rope here (resting while no rope is awake: asleep, far
-- away, a rope's stretch and its map props cannot change)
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
