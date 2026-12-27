--[[
    whip_rope — THE LOOPS, THE COMMANDS, CLEANING UP

    The physics steps once a frame by the game's frame time, in time with what the rope holds (at a fixed rate a
    hanging body is jerked). Config.Physics.MaxFps caps it; a frame longer than 1/60 s is split into equal steps, at
    most MAX_STEPS. A rope further than Config.Rope.SimulateRange sleeps and is laid out afresh when you come back; a
    slack rope lying still near you rests (A ROPE AT REST, below).
]]

local REF_DT = Rope.Const.REF_DT
local MAX_STEPS = Rope.Const.MAX_STEPS
local JUMP = 22

local debugOn = Config.Debug == true
-- Is the overlay up (client/visuals.lua)? The physics works out its numbers only then (client/physics.lua).
Rope.DebugShown = debugOn
local failed = {}   -- [ropeKey] = true once its error was printed

local function report(ropeKey, what, err)
    if failed[ropeKey] then return end
    failed[ropeKey] = true
    print(('[whip_rope] rope %s: %s failed: %s'):format(tostring(ropeKey), what, tostring(err)))
end

-- m/s: what an end is tied to slower than this is at rest, and this game owning it is no reason to simulate it
local MOVING = 0.2

-- Does this game move what that end is tied to, and is it moving? (only the owner of a car pulls it; a car only this
-- game has, a scene's, only this game can)
local function weMoveEnd(rope, which)
    return Rope.Phys.movesHere(rope, which) and GetEntitySpeed(rope[which .. 'Entity']) >= MOVING
end

-- A rope its resource wants frozen once it has settled (CreateRope's `freeze`)
local FREEZE_AFTER = 12000   -- ms after nobody holds it: frozen even if it still creeps
local FREEZE_RANGE = 20.0    -- m: it falls only this near us, where the ground is sure to be loaded
local function freezes(rope) return rope.opts ~= nil and rope.opts.freeze == true end

-- One we hold or hang off, one tied to a moving car this game moves, or one with an end within SimulateRange; never
-- one held or tied somewhere this game cannot see (its end would hang from nothing)
local function shouldSimulate(rope, me, myId)
    if (rope.originType == 'held' and rope.originHeldBy == myId)
        or (rope.tailType == 'held' and rope.tailHeldBy == myId) then
        return true
    end
    local hang = Rope.HangingPlayers[myId]
    if hang and hang.serverRopeId == rope.serverRopeId then return true end
    if weMoveEnd(rope, 'origin') or weMoveEnd(rope, 'tail') then return true end

    -- Where its ends are NOW (a sleeping rope's nodes stay where it fell asleep)
    local a = Rope.AnchorThisFrame(rope, 'origin')
    local b = Rope.AnchorThisFrame(rope, 'tail')
    if (not a and rope.originType ~= 'free') or (not b and rope.tailType ~= 'free') then return false end
    local nodes = rope.nodes
    a, b = a or nodes[1].position, b or nodes[#nodes].position
    local range = Config.Rope.SimulateRange or 120.0
    if freezes(rope) and rope.originType ~= 'held' and rope.tailType ~= 'held' then range = math.min(range, FREEZE_RANGE) end
    return #(me - a) < range or #(me - b) < range
end

-- ============================================================================
-- A ROPE AT REST
-- ============================================================================
-- A slack rope lying still near you would cost its whole step every frame for nothing. Once no node has moved more
-- than REST_MOVE in REST_AFTER it RESTS: not stepped, pulled or drawn again until something could move it (an end
-- moved, held, tied or let go; someone hanging off it; someone, a car or an explosion near it: Rope.DisturbedNear;
-- another rope stepping near it). A rope held, hung from, springing back or resting on another never rests.
-- One made with `freeze` rests for good: only an end moved, or its length, wakes it.

-- Judged by how far nodes have gone, not their speed: a node lying still keeps a little Verlet speed from gravity and
-- the ground's push back, and never reads as still by it.
local REST_MOVE = 0.01     -- m: no node further than this from where it was...
local REST_AFTER = 1500    -- ms: ...this long ago, and the rope rests
-- ...or than this for a rope taut or pulling (XPBD, nobody driving either end): a car pulled on its brakes rocks a
-- few mm on its springs, and the rope with it
local REST_MOVE_TAUT = 0.03
local REST_ANCHOR = 0.01   -- m an end may move before a resting rope wakes
local REST_NEAR = 0.5      -- m between a resting rope's box and a stepping rope's that wakes it
local REST_LOOK_MS = 100   -- ms between looks at whether a stepping rope may rest
local ENDS = Rope.ENDS

local function hungFrom(rope)
    for _, h in pairs(Rope.HangingPlayers) do
        if h.serverRopeId == rope.serverRopeId then return true end
    end
    return false
end

-- Each end's field names, made once: a resting rope is looked at every frame
local KEY = Rope.EndKey

--- What an end is tied to (as Rope.AnchorThisFrame keys it): who holds it, where it is put down, or the car or prop.
local function endRef(rope, which)
    local K = KEY[which]
    local t = rope[K.Type]
    if t == 'held' then return rope[K.HeldBy] end
    if t == 'fixed' then return rope[K.Position] end
    return rope[K.Entity]
end

--- May this rope rest, as it is now? false and why not (kept as rope.restWhy: GetRopeState reads it).
local function mayRest(rope)
    if rope.originType == 'held' or rope.tailType == 'held' then return false, 'an end is held' end
    if hungFrom(rope) then return false, 'someone hangs off it' end
    if rope.winding then return false, 'it is taken in or let out' end
    if rope.isSnapBackActive or (rope.storedEnergy or 0) > 0.05 then return false, 'it is springing back' end
    if rope.wrap and not freezes(rope) then return false, 'it lies on another rope' end
    local nodes = rope.nodes
    local n = #nodes
    if n < 2 then return false, 'too short' end
    local pulling = (rope.originPullN or 0) > 0 or (rope.tailPullN or 0) > 0
    local taut = #(nodes[n].position - nodes[1].position) > Rope.LengthOf(rope)
    if pulling or taut then
        -- A pull that moves nothing (XPBD) may rest once still, unless someone drives either end; an end that moves
        -- wakes it (stillResting)
        if not Rope.Xpbd.On() then
            return false, pulling and 'it pulls what it is tied to' or 'its ends are further apart than its length'
        end
        for _, which in ipairs(ENDS) do
            local entity = rope[which .. 'Type'] == 'vehicle' and rope[which .. 'Entity']
            if entity and DoesEntityExist(entity) and GetPedInVehicleSeat(entity, -1) ~= 0 then
                return false, 'it pulls a car someone drives'
            end
        end
        return true, nil, true
    end
    return true, nil, false
end

local boxOf, boxesMeet = Rope.Geo.boxOf, Rope.Geo.boxesMeet

--- The rope begins to rest: what each end is tied to and where (rope.rest.origin / .tail: type, ref, offset, at), and
--- its box, kept to look at (stillResting).
local function beginRest(rope)
    local r = rope.rest or { box = {}, origin = {}, tail = {} }
    rope.rest = r
    for _, which in ipairs(ENDS) do
        local K, kept = KEY[which], r[which]
        kept.type, kept.ref, kept.offset = rope[K.Type], endRef(rope, which), rope[K.Offset]
        kept.at = Rope.AnchorThisFrame(rope, which)
    end
    boxOf(rope.nodes, 0.0, r.box)
    rope.resting, rope.freezeFrom = true, nil
    Rope.Util.DebugPrint('rope', rope.serverRopeId, 'is at rest')
end

-- How a frozen rope lies, told once to the server so every other game has it so at once (shape: every
-- node in mm from its origin end, 3 numbers of 4 hex digits; server/api.lua checks it).
local toTell, telling = {}, false   -- [rope] = true: one goes every TELL_MS (the server's rate limit)
local TELL_MS = 300
local BURIED_TRIES = 3

local function shapeOf(rope)
    local a, out = rope.originPosition, {}
    for i, node in ipairs(rope.nodes) do
        local d = node.position - a
        for k, v in ipairs({ d.x, d.y, d.z }) do
            local n = math.floor(v * 1000.0 + 0.5)
            if n < -32768 or n > 32767 then return nil end
            out[(i - 1) * 3 + k] = ('%04x'):format(n & 0xFFFF)
        end
    end
    return table.concat(out)
end

--- Under a floor (it fell before the floor was loaded here)?
local function buried(rope)
    local under, flags = 0, Rope.WorldFlags(rope)
    for _, node in ipairs(rope.nodes) do
        local p = node.position
        if Rope.SyncProbe(p.x, p.y, p.z + 0.6, p.x, p.y, p.z + 0.05, flags, 0) then under = under + 1 end
    end
    return under * 3 > #rope.nodes
end

local function tell(rope)
    toTell[rope] = true
    if telling then return end
    telling = true
    CreateThread(function()
        while next(toTell) do
            local r = next(toTell)
            toTell[r] = nil
            local shape = r.resting and not r.shape and Rope.System.ropes[r.id] == r and shapeOf(r)
            if shape then TriggerServerEvent('whip_rope:frozen', r.serverRopeId, shape) Wait(TELL_MS) end
        end
        telling = false
    end)
end

--- It has settled: at rest; a rope that freezes tells how it lies, or falls again if it went through the floor.
local function settled(rope)
    if freezes(rope) and rope.originType == 'fixed' and rope.tailType == 'fixed' then
        if buried(rope) then
            rope.buried = (rope.buried or 0) + 1
            if rope.buried <= BURIED_TRIES then
                rope.freezeFrom = nil
                return Rope.SettleRope(rope)
            end
        else
            rope.buried = nil
            tell(rope)
        end
    end
    beginRest(rope)
end

--- The rope frozen as `shape` has it, not simulated: true, or false when it cannot be.
function Rope.FreezeAs(rope, shape)
    if type(shape) ~= 'string' or not freezes(rope) or #shape ~= #rope.nodes * 12 or rope.winding then return false end
    if rope.originType ~= 'fixed' or rope.tailType ~= 'fixed' then return false end
    Rope.SettleRope(rope)
    local a = rope.originPosition
    for i, node in ipairs(rope.nodes) do
        local v = {}
        for k = 0, 2 do
            local at = (i - 1) * 12 + k * 4 + 1
            local n = tonumber(shape:sub(at, at + 3), 16) or 0
            v[k + 1] = (n >= 32768 and n - 65536 or n) / 1000.0
        end
        local p = vector3(a.x + v[1], a.y + v[2], a.z + v[3])
        node.position, node.previousPosition = p, p
    end
    beginRest(rope)
    -- (its ends as they are, not as last read this frame)
    rope.rest.origin.at, rope.rest.tail.at = rope.originPosition, rope.tailPosition
    rope.shape, rope.buried = shape, nil
    if rope.lookReady then Rope.UpdateRopeVisuals(rope) end
    return true
end

--- Each frame a rope steps: free to rest, and no node further than REST_MOVE from where it was REST_AFTER ago (a
--- snapshot taken when it last moved more, rope.restSnap), it rests.
local function noteRest(rope, now)
    local may, why, taut = mayRest(rope)
    if not may then rope.stillSince, rope.restWhy, rope.freezeFrom = nil, why, nil return end
    if freezes(rope) then
        rope.freezeFrom = rope.freezeFrom or now
        if now - rope.freezeFrom >= FREEZE_AFTER then return settled(rope) end
    end
    local nodes, snap = rope.nodes, rope.restSnap
    if rope.stillSince and snap and #snap == #nodes then
        local lim = taut and REST_MOVE_TAUT or REST_MOVE
        local lim2 = lim * lim
        for i = 1, #nodes do
            local p, q = nodes[i].position, snap[i]
            local dx, dy, dz = p.x - q.x, p.y - q.y, p.z - q.z
            if dx * dx + dy * dy + dz * dz > lim2 then
                rope.stillSince = nil
                -- Which node moved and how far, kept (rope.restMoved) for GetRopeState
                rope.restWhy = (i == 1 or i == #nodes) and 'an end moved' or 'the rope moved'
                local m = rope.restMoved or {}
                m.node, m.of, m.x, m.y, m.z, m.at = i, #nodes, dx, dy, dz, now
                m.ground = nodes[i].ground and nodes[i].ground.hit and (p.z - nodes[i].ground.z) or false
                rope.restMoved = m
                break
            end
        end
    else
        rope.stillSince = nil
        rope.restWhy = 'just started looking'
    end
    if not rope.stillSince then
        snap = snap or {}
        for i = 1, #nodes do snap[i] = nodes[i].position end
        for i = #nodes + 1, #snap do snap[i] = nil end
        rope.restSnap, rope.stillSince = snap, now
        return
    end
    rope.restWhy = 'still, waiting'
    if now - rope.stillSince >= REST_AFTER then settled(rope) end
end

--- Is a resting rope still at rest? `boxes`: the boxes of the ropes stepping this frame (`count` of them). Answers
--- false and why once something could move it.
local function stillResting(rope, boxes, count)
    local r = rope.rest
    for _, which in ipairs(ENDS) do
        local K, kept = KEY[which], r[which]
        if rope[K.Type] ~= kept.type or endRef(rope, which) ~= kept.ref or rope[K.Offset] ~= kept.offset then
            return false, 'an end held, tied or let go'
        end
        local at, was = Rope.AnchorThisFrame(rope, which), kept.at
        if (at == nil) ~= (was == nil) or (at and #(at - was) > REST_ANCHOR) then return false, 'an end moved' end
    end
    if hungFrom(rope) then return false, 'someone hangs off it' end
    if freezes(rope) then return true end   -- frozen: nothing near it wakes it
    local why = Rope.DisturbedNear(rope, r.box)
    if why then return false, why end
    for i = 1, count do
        if boxesMeet(r.box, boxes[i]) then return false, 'another rope near it' end
    end
    return true
end

local stepBoxes = {}   -- this frame's stepping ropes' boxes (restCheck), kept to be filled again

--- Each frame, before any rope steps: every resting rope looked at, and woken by anything that could move it.
local function restCheck(ropes)
    local anyResting, count = false, 0
    for _, rope in pairs(ropes) do
        if rope.simulated ~= false and rope.resting then anyResting = true break end
    end
    if not anyResting then return end
    for _, rope in pairs(ropes) do
        if rope.simulated ~= false and not rope.resting and rope.nodes[1] then
            count = count + 1
            stepBoxes[count] = boxOf(rope.nodes, REST_NEAR, stepBoxes[count] or {})
        end
    end
    for ropeKey, rope in pairs(ropes) do
        if rope.simulated ~= false and rope.resting then
            local ok, still, why = pcall(stillResting, rope, stepBoxes, count)
            if not ok then
                report(ropeKey, 'the rest check', still)
                Rope.WakeRope(rope)
            elseif not still then
                Rope.WakeRope(rope)
                rope.shape = nil
                rope.wokeWhy, rope.wokeCount = why, (rope.wokeCount or 0) + 1
                Rope.Util.DebugPrint('rope', rope.serverRopeId, 'wakes:', why)
            end
        end
    end
end

-- ============================================================================
-- PHYSICS AND PROPS
-- ============================================================================

CreateThread(function()
    local acc = 0.0
    local ropes = Rope.System.ropes

    while true do
        if not next(ropes) then
            acc = 0.0
            Wait(250)
        else
            local frameCost = WhipCost.start()
            local now = GetGameTimer()
            -- The game's own frame time (a float: GetGameTimer's whole milliseconds are ±15% of a frame at 300 fps)
            local frameDt = math.min(math.max(GetFrameTime(), 0.0), 0.25)
            acc = acc + frameDt
            -- This frame, for what is read once a frame (Rope.AnchorThisFrame, client/physics.lua)
            Rope.Frame = Rope.Frame + 1

            -- Who sleeps, twice a second (where we are read only when a rope is due)
            local partCost = WhipCost.start()
            local me
            local myId = Rope.MyServerId()
            for ropeKey, rope in pairs(ropes) do
                if now >= (rope.simCheckAt or 0) then
                    rope.simCheckAt = now + 500
                    me = me or GetEntityCoords(PlayerPedId())
                    local ok, sim = pcall(shouldSimulate, rope, me, myId)
                    -- (one frozen keeps the shape it froze in)
                    if ok and sim and rope.simulated == false and not (rope.resting and freezes(rope)) then
                        rope.freezeFrom = nil
                        -- Waking: laid out afresh between its ends where they are now
                        local laid, err = pcall(Rope.SettleRope, rope)
                        if not laid then report(ropeKey, 'laying it out', err) end
                    end
                    if ok then
                        rope.simulated = sim
                    else
                        report(ropeKey, 'the range check', sim)
                    end
                end
            end
            WhipCost.stop('rope: frame, who sleeps', partCost)

            -- Ropes at rest: still, or woken by what could move them (A ROPE AT REST, above)
            partCost = WhipCost.start()
            restCheck(ropes)
            WhipCost.stop('rope: frame, the ropes at rest', partCost)

            -- The steps: the time since the last, once it is at least 1/MaxFps (every frame with no cap), in equal
            -- steps of 1/60 s at most, MAX_STEPS at most (a longer hitch drops its backlog)
            local maxFps = tonumber(Config.Physics.MaxFps) or 0
            local minDt = maxFps > 0 and 1.0 / maxFps or 0.0
            if acc > 0.0 and acc >= minDt then
                local total = math.min(acc, REF_DT * MAX_STEPS)
                local steps = math.max(1, math.ceil(total / REF_DT - 1e-6))
                local dt = total / steps
                for _ = 1, steps do
                    if Rope.Carrying() then
                        -- Ropes taking each other's weight: stepped together, held apart between passes (client/contact.lua)
                        Rope.StepTogether(ropes, dt, report)
                    else
                        if Rope.Xpbd.On() then
                            -- XPBD: every rope's step, then all their ends together (ropes on the same car settled
                            -- with each other: client/xpbd.lua X.EndsAll)
                            for ropeKey, rope in pairs(ropes) do
                                if rope.simulated ~= false and not rope.resting then
                                    local ok, err = pcall(Rope.UpdateRopeBody, rope, dt)
                                    if not ok then report(ropeKey, 'the physics', err) end
                                end
                            end
                            local ok, err = pcall(Rope.Xpbd.EndsAll, ropes, dt)
                            if not ok then report('ends', 'the ropes\' ends', err) end
                        else
                            for ropeKey, rope in pairs(ropes) do
                                if rope.simulated ~= false and not rope.resting then
                                    local ok, err = pcall(Rope.UpdateRopePhysics, rope, dt)
                                    if not ok then report(ropeKey, 'the physics', err) end
                                end
                            end
                        end
                        -- Ropes against each other, once every rope has taken this step (client/contact.lua)
                        local cost = WhipCost.start()
                        local ok, err = pcall(Rope.TouchRopes, ropes, dt)
                        if not ok then report('contact', 'ropes against each other', err) end
                        WhipCost.stop('rope: step, ropes against each other', cost)
                    end
                end
                acc = 0.0
            end

            local xpbd = Rope.Xpbd.On()
            for ropeKey, rope in pairs(ropes) do
                if rope.simulated ~= false and not rope.resting then
                    -- The length limit, once a frame (not XPBD: it holds its length in its own step)
                    local ok, err = true, nil
                    if not xpbd then
                        local cost = WhipCost.start()
                        ok, err = pcall(Rope.ApplyRopeLimit, rope, frameDt)
                        if not ok then report(ropeKey, 'the length limit', err) end
                        WhipCost.stop('rope: frame, length limit', cost)
                    end
                    local cost = WhipCost.start()
                    ok, err = pcall(Rope.UpdateRopeVisuals, rope)
                    if ok then ok, err = pcall(Rope.UpdateHangingVisuals, rope) end
                    if not ok then report(ropeKey, 'drawing it', err) end
                    WhipCost.stop('rope: frame, drawing', cost)
                    -- May it rest? Looked at every REST_LOOK_MS, as a look compares every node (Classic: every frame)
                    if now >= (rope.restLookAt or 0) or Rope.UseClassic() then
                        rope.restLookAt = now + REST_LOOK_MS
                        cost = WhipCost.start()
                        ok, err = pcall(noteRest, rope, now)
                        if not ok then report(ropeKey, 'the rest check', err) end
                        WhipCost.stop('rope: frame, may it rest', cost)
                    end
                end
            end

            -- Ropes drawn from triangles: every frame, asleep or at rest too (nothing stays on screen by itself)
            local polyCost = WhipCost.start()
            local drew, drawErr = pcall(Rope.Mesh.DrawPolyRopes, ropes)
            if not drew then report('drawing', 'the drawn ropes', drawErr) end
            WhipCost.stop('rope: frame, drawn triangles', polyCost)

            -- Hanging: jump lets go (move controls are blocked, so read the disabled one) — not in its
            -- first half second, so nothing pressed along with the hold drops it straight away
            if Rope.IsPlayerHanging() and now - (Rope.HangStartedAt or 0) > 500
                and IsDisabledControlJustPressed(0, JUMP) then
                Rope.DetachPlayerFromRope()
            end

            -- Someone hanging (a stand-in about): a shot of ours through them knocks them off
            if next(Rope.Clones) then
                local ok, err = pcall(Rope.CheckShotsAtHanging)
                if not ok then report('shots', 'looking for shots at hanging players', err) end
            end

            if debugOn then
                Rope.DrawDebugOverlay()
                if Config.DrawDebugLines or Config.DrawDebugSpheres then
                    for _, rope in pairs(ropes) do Rope.DrawRopeDebug(rope) end
                end
            end
            WhipCost.stop('rope: frame, everything', frameCost)

            -- Nothing awake, hanging, in view or on the overlay: the loop looks again in a quarter of a second
            if not Rope.AnyAwake() and not Rope.IsPlayerHanging() and not next(Rope.Clones) and not debugOn
                and not Rope.Mesh.PolyInView(ropes) then
                acc = 0.0
                Wait(250)
            else
                Wait(0)
            end
        end
    end
end)

-- ============================================================================
-- EXPLOSIONS NEAR A ROPE
-- ============================================================================

CreateThread(function()
    while true do
        Wait(Rope.AnyAwake() and 100 or Rope.Const.IDLE_MS)   -- only awake ropes are looked at
        local cfg = Config.ExplosionInteraction
        if cfg.Enabled and next(Rope.System.ropes) then
            for _, rope in pairs(Rope.System.ropes) do
                if rope.simulated ~= false then
                    local centre = rope.nodes[math.ceil(#rope.nodes / 2)].position
                    if IsExplosionInSphere(-1, centre.x, centre.y, centre.z, cfg.Radius) then
                        local at = Rope.FindExplosionPosition(centre, cfg.Radius)
                        if at then
                            local now = GetGameTimer()
                            local seen = false
                            for _, e in ipairs(Rope.System.recentExplosions) do
                                if #(e.position - at) < 5.0 and now - e.time < 200 then seen = true break end
                            end
                            if not seen then
                                table.insert(Rope.System.recentExplosions, { position = at, time = now })
                            end
                        end
                    end
                end
            end
        end
    end
end)

-- ============================================================================
-- COMMANDS
-- ============================================================================

--- For a developer-mode command: allowed (whip_core decides)? Says so when not.
function Rope.DevAllowed()
    if Whip.core:HasDevTools() == true then return true end
    Rope.Util.Notify('That command needs developer mode on (/w)', 'error')
    return false
end
local devAllowed = Rope.DevAllowed

-- The overlay, for yourself
RegisterCommand('ropedebug', function()
    if not devAllowed() then return end
    debugOn = not debugOn
    Rope.DebugShown = debugOn
    Rope.Util.Notify('Rope debug ' .. (debugOn and 'on' or 'off'), 'info')
end, false)

-- What this game has, in F8
RegisterCommand('ropestatus', function()
    if not devAllowed() then return end
    local _, heldKey, heldEnd = Rope.MyHeld()
    print('=== whip_rope ===')
    local look = Rope.CurrentStyle()
    local ropeType = look == 'gta' and Rope.GtaRopeType() or look == 'gtawhip' and Rope.Mesh.WhipRopeType() or nil
    print('Look:', look .. (ropeType and (' type ' .. tostring(ropeType)) or ''))
    print('Holding:', heldKey and (heldEnd .. ' of rope ' .. tostring(heldKey)) or 'nothing')
    local hang = Rope.HangingPlayers[Rope.MyServerId()]
    print('Hanging:', hang and ('rope ' .. hang.serverRopeId .. ', node ' .. hang.nodeIndex) or 'no')
    for ropeKey, rope in pairs(Rope.System.ropes) do
        print(('  rope %s: origin=%s tail=%s owner=%s %s'):format(tostring(ropeKey),
            tostring(rope.originType), tostring(rope.tailType), tostring(rope.ownerServerId),
            rope.simulated == false and '(asleep)' or ''))
    end
end, false)

-- ============================================================================
-- CLEANING UP
-- ============================================================================
-- Whatever whip_core holds for us (the ped hold, the control block, the walk, the prompts, the text)
-- it lets go of itself when we stop; the ped's own flags, the rope's look and the stand-ins are ours.

AddEventHandler('onResourceStop', function(resourceName)
    if resourceName ~= GetCurrentResourceName() then return end
    if Rope.IsPlayerHanging() then Rope.DetachPlayerFromRope(false) end
    Rope.DeleteAllClones()
    for ropeKey, rope in pairs(Rope.System.ropes) do
        Rope.DestroyRopeVisuals(rope)
        Rope.System.ropes[ropeKey] = nil
    end
    Rope.ReleaseLookModels()
end)
