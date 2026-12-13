--[[
    How a rope is drawn (Config.Visuals.Style): 'segments', 'gtawhip', 'gta' or 'poly' (client/mesh.lua), or
    'balls' (a prop per node), along its nodes or a Catmull-Rom spline through them. Also the stand-in ped for
    someone hanging off a rope, and the debug overlay.
]]

local DebugPrint = Rope.Util.DebugPrint

Rope.HANG_ANIM_DICT = 'missrappel'
Rope.HANG_ANIM_NAME = 'rappel_idle'
-- Climbing (stream/whip_rope_climb.ycd): a loop in place, hand over hand up a rope in front of the body
Rope.CLIMB_ANIM_DICT = 'whip_rope_climb'
Rope.CLIMB_ANIM_NAME = 'climb_rope_loop'
local CLIMB_ANIM_SPEED = 0.6    -- m/s: the climb the loop was made for (played faster or slower by the climb's own)
local CLIMB_ANIM_LEAST = 0.1    -- the slowest the loop is played (of its own speed) while it climbs
local CLIMB_STILL_PACE = 0.05   -- m/s: slower than this, a climber is still and holds the pose with both hands on
local CLIMB_HOLD_NEAR = 0.03    -- of the loop: this near its start or middle, both hands are on the rope
local CLIMB_LOOP_S = 40 / 30    -- s: the loop's length, until the game says (GetAnimDuration)
local CLIMB_EASE_MS = 350       -- ms: a body taking hold goes from where it was to its place on the rope in this long
local CLIMB_BLEND_IN = 3.0      -- the loop's first blend in (8 is a snap): the arms go up to the rope
local climbLength = nil
local CLIMB_ROPE_AHEAD = 0.25   -- m: the rope runs this far in front of a climbing body's hips...
local CLIMB_HIPS_BELOW = 0.66   -- m: ...which sit this far under where it hangs
-- A climbing body is carried by an invisible anchor moved along the rope (as the ragdoll's: client/hang_ragdoll.lua)
local CLIMB_ANCHOR_MODEL = `prop_golf_ball`
local CLIMB_ASK_MS = 250        -- ms: a loop not playing is asked for again no sooner (it starts a frame or two late)
local CLIMB_OFF_MS = 500        -- ms: after letting go mid-climb, a loop that starts late is stopped for this long

-- ============================================================================
-- WHICH LOOK
-- ============================================================================

Rope.STYLES = { segments = true, gtawhip = true, gta = true, poly = true, balls = true }

-- A look that will not load: the one to try next
local FALLBACK = { gtawhip = 'gta', gta = 'segments', poly = 'segments', segments = 'balls' }

local lookGeneration = 0      -- bumped on every change of look; a rope still loading the old one tries again

--- The model of a rope's pieces: its resource's own look once loaded (`rope` given), else the usual; with shadows, or
--- the cheaper one without when Visuals.SegmentShadows is off.
function Rope.SegmentModel(rope)
    local noShadow = Config.Visuals.SegmentShadows == false
    local look = rope and rope.opts and rope.opts.look
    if look then
        local own = look.model
        if noShadow and look.modelNoShadow then own = look.modelNoShadow end
        if own and HasModelLoaded(own) then return own end
    end
    if noShadow then return Config.Visuals.SegmentModelNoShadow end
    return Config.Visuals.SegmentModel
end

--- The look ropes are drawn in on this game now.
function Rope.CurrentStyle()
    local style = Config.Visuals.Style or 'segments'
    if not Rope.STYLES[style] then style = 'balls' end
    -- The rope pieces need their model streamed; without it, balls
    if style == 'segments' and not IsModelInCdimage(Rope.SegmentModel()) then style = 'balls' end
    return style
end

function Rope.GtaRopeType()
    return Config.Visuals.GtaRopeType or 4
end

-- ============================================================================
-- LOADING A LOOK
-- ============================================================================

local loadedModels = {}

-- A look's model (or GTA's rope textures, or a texture dictionary), loaded once. Waits: from a thread.
local function ensureLookLoaded(style)
    if style == 'gta' then return Rope.Mesh.EnsureGtaTextures() end
    if style == 'gtawhip' then return Rope.Mesh.LoadWhipRope() end
    if style == 'poly' then return Rope.Mesh.LoadPolyTextures() end
    local model = style == 'segments' and Rope.SegmentModel() or Config.Visuals.PropModel
    if loadedModels[model] then return true end
    if not Whip.core:LoadModel(model) then
        DebugPrint('the rope look did not load:', style)
        return false
    end
    loadedModels[model] = true
    return true
end

--- The current look, loaded, or the next in FALLBACK that loads (nil when none will). Waits: from a thread.
function Rope.LoadLook()
    local style = Rope.CurrentStyle()
    while style do
        if style ~= 'segments' or IsModelInCdimage(Rope.SegmentModel()) then
            if ensureLookLoaded(style) then return style end
        end
        style = FALLBACK[style]
    end
    return nil
end

--- Load one look. Waits: from a thread.
Rope.EnsureLookLoaded = ensureLookLoaded

function Rope.LookGeneration() return lookGeneration end

--- Every rope drawn again in the look there is now (a setting changed).
function Rope.RedrawRopes()
    lookGeneration = lookGeneration + 1
    for _, rope in pairs(Rope.System.ropes) do
        Rope.DestroyRopeVisuals(rope)
        Rope.EnsureRopeProps(rope)
    end
end

--- whip_rope stopping: every model it loaded, let go.
function Rope.ReleaseLookModels()
    for model in pairs(loadedModels) do SetModelAsNoLongerNeeded(model) end
    loadedModels = {}
    Rope.Mesh.ReleaseGtaTextures()
    Rope.Mesh.ReleasePolyTextures()
end

-- The look changed: every rope redrawn
Whip.onConfigChanged('Visuals.Style', function(value, old)
    if value ~= old then Rope.RedrawRopes() end
end)

-- ============================================================================
-- PROPS (the balls)
-- ============================================================================

local function CreateRopeProp(position)
    local prop = CreateObject(Config.Visuals.PropModel, position.x, position.y, position.z,
        false, false, false)   -- not networked: every game draws its own rope
    if not DoesEntityExist(prop) then return nil end
    SetEntityCollision(prop, false, false)
    FreezeEntityPosition(prop, true)
    SetEntityLodDist(prop, 500)
    return prop
end

--- Only ever one of our own props (never whatever a stale handle now names).
function Rope.DeleteRopeProp(prop)
    if DoesEntityExist(prop) and GetEntityModel(prop) == Config.Visuals.PropModel then
        DeleteEntity(prop)
    end
end

-- ============================================================================
-- THE SPLINE
-- ============================================================================

-- Vector first in every product (vector * number): some runtimes (FiveM for GTA V Enhanced) have no number * vector
local function CatmullRom(p0, p1, p2, p3, t)
    local t2 = t * t
    local t3 = t2 * t
    local b = p0 * 2.0 - p1 * 5.0 + p2 * 4.0 - p3
    local c = p1 * 3.0 - p0 - p2 * 3.0 + p3
    local point = (p1 * 2.0 + (p2 - p0) * t + b * t2 + c * t3) * 0.5
    local tangent = ((p2 - p0) + b * (2.0 * t) + c * (3.0 * t2)) * 0.5
    return point, tangent
end

-- The k-th prop's place along the rope (1-based)
local function SampleSpline(nodes, nodeCount, samplesPerSegment, k)
    local segIndex = math.floor((k - 1) / samplesPerSegment) + 1
    local t = ((k - 1) % samplesPerSegment) / samplesPerSegment
    if segIndex >= nodeCount then
        segIndex = nodeCount - 1
        t = 1.0
    end
    local p0 = nodes[math.max(1, segIndex - 1)].position
    local p1 = nodes[segIndex].position
    local p2 = nodes[math.min(nodeCount, segIndex + 1)].position
    local p3 = nodes[math.min(nodeCount, segIndex + 2)].position
    return CatmullRom(p0, p1, p2, p3, t)
end

-- ============================================================================
-- THE ROPE'S LOOK
-- ============================================================================

--- Points drawn per gap between nodes: the rope's own (CreateRope's samples), else Config.Visuals'.
local function Samples(rope)
    return (rope.opts and rope.opts.samples) or Config.Visuals.SplineSamplesPerSegment or 1
end

-- The rope's points this frame (its nodes, or more along the spline), into the rope's own list
local function RopePoints(rope)
    local nodes = rope.nodes
    local nodeCount = #nodes
    local samples = Samples(rope)
    local pts = rope.lookPoints or {}
    local count = (nodeCount - 1) * samples + 1
    if samples == 1 then
        -- One point a gap: the spline at each node is the node, so skip the sums
        for k = 1, count do pts[k] = nodes[k].position end
    else
        for k = 1, count do pts[k] = SampleSpline(nodes, nodeCount, samples, k) end
    end
    for k = count + 1, #pts do pts[k] = nil end
    rope.lookPoints = pts
    -- Through the hands that hold it (client/hands.lua)
    if Rope.Hands then Rope.Hands.Apply(rope, pts) end
    return pts
end
Rope.RopePoints = RopePoints

--- Draw a rope in `style` (already loaded) where it lies now. False when GTA would not make its rope (the watchdog
--- retries).
function Rope.CreateRopeVisuals(rope, style)
    rope.props = {}
    rope.propLastPos = {}
    if not Config.Visuals.RenderProps then return false end

    if style == 'segments' then
        local points = RopePoints(rope)
        -- A resource's rope in its own pieces; the usual ones when those will not load
        Rope.Mesh.Create(rope, #points, Rope.SegmentModel(rope))
        Rope.Mesh.Update(rope, points)
    elseif style == 'gta' then
        if not Rope.Mesh.CreateGta(rope, Rope.GtaRopeType()) then return false end
        Rope.Mesh.UpdateGta(rope, RopePoints(rope))
    elseif style == 'gtawhip' then
        -- GTA's rope in whip's own rope type
        local t = Rope.Mesh.WhipRopeType()
        if not t or not Rope.Mesh.CreateGta(rope, t) then return false end
        Rope.Mesh.UpdateGta(rope, RopePoints(rope))
    elseif style == 'poly' then
        -- Nothing to make: drawn every frame (Rope.Mesh.DrawPolyRopes)
    else
        style = 'balls'
        local nodes = rope.nodes
        local nodeCount = #nodes
        local samples = Samples(rope)
        for k = 1, (nodeCount - 1) * samples + 1 do
            local prop = CreateRopeProp(SampleSpline(nodes, nodeCount, samples, k))
            if prop then rope.props[#rope.props + 1] = prop end
        end
    end
    -- The props riding on it (a resource's `attach`, client/attach.lua), in whichever look
    Rope.Attach.Create(rope)
    if rope.attached then Rope.Attach.Update(rope, RopePoints(rope)) end
    rope.lookStyle = style
    rope.lookReady = true
    return true
end

--- Take a rope's look away (all of it, whichever look it was drawn in).
function Rope.DestroyRopeVisuals(rope)
    for _, prop in ipairs(rope.props or {}) do Rope.DeleteRopeProp(prop) end
    rope.props = {}
    rope.propLastPos = {}
    Rope.Mesh.Delete(rope)
    Rope.Mesh.DeleteGta(rope)
    Rope.Attach.Delete(rope)
    rope.lookReady = false
    rope.lookStyle = nil
end

local MIN_MOVE_DIST_SQ = 0.02 * 0.02   -- under 2 cm a prop is not moved

function Rope.UpdateRopeVisuals(rope)
    if not Config.Visuals.RenderProps or not rope.lookReady then return end
    -- The props riding on it first, in every look (the points worked out once for both)
    local points = rope.attached and RopePoints(rope) or nil
    if points then Rope.Attach.Update(rope, points) end
    if rope.lookStyle == 'segments' then
        return Rope.Mesh.Update(rope, points or RopePoints(rope))
    elseif rope.lookStyle == 'gta' or rope.lookStyle == 'gtawhip' then
        return Rope.Mesh.UpdateGta(rope, points or RopePoints(rope))
    elseif rope.lookStyle == 'poly' then
        return   -- drawn every frame by client/main.lua
    end

    local nodes = rope.nodes
    local nodeCount = #nodes
    local samples = Samples(rope)
    local rotate = Config.Visuals.RotateProps
    local lastPositions = rope.propLastPos

    for k, prop in ipairs(rope.props) do
        local pos, tangent = SampleSpline(nodes, nodeCount, samples, k)
        local lastPos = lastPositions[k]
        local moved = true
        if lastPos then
            local dx, dy, dz = pos.x - lastPos.x, pos.y - lastPos.y, pos.z - lastPos.z
            moved = dx * dx + dy * dy + dz * dz >= MIN_MOVE_DIST_SQ
        end
        if moved and DoesEntityExist(prop) then
            SetEntityCoords(prop, pos.x, pos.y, pos.z, false, false, false, false)
            lastPositions[k] = pos
            if rotate then
                local len = #tangent
                if len > 0.01 then
                    local dir = tangent / len
                    local heading = math.deg(math.atan(dir.x, dir.y)) + 90
                    local pitch = math.deg(math.acos(math.max(-1, math.min(1, dir.z))))
                    SetEntityRotation(prop, pitch, 0.0, heading, 2, true)
                end
            end
        end
    end
end

-- ============================================================================
-- THE STAND-IN FOR SOMEONE HANGING OFF IT
-- ============================================================================
-- A hanging player's ped is hidden from other games, and each draws a stand-in hanging from its own copy of the rope.
-- On their own game, a ragdoll hang uses their real ped as the body; an animation hang uses a stand-in, with the
-- hidden ped put under the hand every frame.

--- A stand-in for `serverId` dressed as `realPed` (our own ragdoll hang: `realPed` itself, rigged). Waits: from a
--- thread.
function Rope.CreatePlayerClone(serverId, realPed)
    if Rope.Clones[serverId] then return Rope.Clones[serverId].ped end

    if serverId == Rope.MyServerId() and Rope.HangOwnBody then
        local hangData = Rope.HangingPlayers[serverId]
        local rope = hangData and Rope.System.ropes[hangData.serverRopeId]
        local point = rope and Rope.HangPoint(rope, hangData)
        -- Taken hold of in the climbing pose (HangOnRope's steady): no rig yet; ClimbBody makes it once the rope sways
        if hangData and hangData.climbing and DoesAnimDictExist(Rope.CLIMB_ANIM_DICT) then
            Rope.Clones[serverId] = { ped = realPed, realPed = realPed, own = true, wantsRig = true }
            return realPed
        end
        local cloneData = { ped = realPed, realPed = realPed, own = true, rigging = true }
        Rope.Clones[serverId] = cloneData
        ---@type table|false|nil, string|nil
        local rig, why = nil, 'no node'
        if point then rig, why = Rope.HangRig.start(cloneData, rope, point) end
        cloneData.rigging = nil
        -- Let go meanwhile: no rig left behind
        if not Rope.HangingPlayers[serverId] or Rope.Clones[serverId] ~= cloneData then
            Rope.HangRig.stop(cloneData)
            return nil
        end
        if rig then return realPed end
        Rope.Clones[serverId] = nil
        DebugPrint('our ragdoll hang could not be made', why, ': a stand-in with the animation instead')
        Rope.HangPedOn(realPed, false)   -- our ped as under a stand-in: no collision, no ragdoll, put under the hand
    end

    local pedModel = GetEntityModel(realPed)
    if not Whip.core:LoadModel(pedModel) then
        DebugPrint('the stand-in model did not load for', serverId)
        return nil
    end
    -- The wait above: they may have let go meanwhile, or another call made one
    if not Rope.HangingPlayers[serverId] or Rope.Clones[serverId] or not DoesEntityExist(realPed) then
        SetModelAsNoLongerNeeded(pedModel)
        return Rope.Clones[serverId] and Rope.Clones[serverId].ped or nil
    end

    local c = GetEntityCoords(realPed)
    local clonePed = CreatePed(4, pedModel, c.x, c.y, c.z, GetEntityHeading(realPed), false, false)
    SetModelAsNoLongerNeeded(pedModel)
    if not DoesEntityExist(clonePed) then return nil end

    ClonePedToTarget(realPed, clonePed)
    SetEntityInvincible(clonePed, true)
    SetBlockingOfNonTemporaryEvents(clonePed, true)
    SetPedCanBeTargetted(clonePed, false)
    SetPedCanBeTargettedByPlayer(clonePed, PlayerId(), false)

    local cloneData = { ped = clonePed, realPed = realPed }
    Rope.Clones[serverId] = cloneData

    -- Ragdoll style: a Euphoria body hanging by its right hand from the node (client/hang_ragdoll.lua). Failing
    -- that, or the 'animation' style: the looped hang animation, no collision, no ragdoll.
    if (Config.PlayerHang.Style or 'ragdoll') == 'ragdoll' then
        local hangData = Rope.HangingPlayers[serverId]
        local rope = hangData and Rope.System.ropes[hangData.serverRopeId]
        local point = rope and Rope.HangPoint(rope, hangData)
        -- In the climbing pose from the start (steady): no rig yet; ClimbBody makes it once the rope sways
        if hangData and hangData.climbing and DoesAnimDictExist(Rope.CLIMB_ANIM_DICT) then
            cloneData.wantsRig = true
            point = nil
        end
        if point then
            cloneData.rigging = true
            local rig, why = Rope.HangRig.start(cloneData, rope, point)
            cloneData.rigging = nil
            if rig then return clonePed end
            DebugPrint('the ragdoll hang could not be made for', serverId, why, ': the animation instead')
        end
        if Rope.Clones[serverId] ~= cloneData or not DoesEntityExist(clonePed) then return nil end
    end

    SetEntityCollision(clonePed, false, false)
    SetPedCanRagdoll(clonePed, false)
    if Whip.core:LoadAnimDict(Rope.HANG_ANIM_DICT) and DoesEntityExist(clonePed) then
        TaskPlayAnim(clonePed, Rope.HANG_ANIM_DICT, Rope.HANG_ANIM_NAME, 8.0, -8.0, -1, 1, 0, false, false, false)
    end
    return clonePed
end

--- A body out of its climb (ClimbBody put it in): off its anchor, which goes; out of the loop; the rope may meet it
--- again. Our own ped is solid again. `why` for the log.
function Rope.EndClimb(serverId, cloneData, why)
    local climb = cloneData.climb
    if not climb then return end
    cloneData.climb = nil
    local ped = cloneData.ped
    local there = DoesEntityExist(ped)
    if climb.anchor then
        if there then DetachEntity(ped, true, true) end
        if DoesEntityExist(climb.anchor) then DeleteEntity(climb.anchor) end
    end
    if there then
        if Rope.OnRope[ped] == climb.ropeKey then Rope.OnRope[ped] = nil end
        StopAnimTask(ped, Rope.CLIMB_ANIM_DICT, Rope.CLIMB_ANIM_NAME, -8.0)
        if cloneData.own then SetEntityCollision(ped, true, true) end
    end
    DebugPrint('[climb]', serverId, ('climb over (%s) after %d ms: the loop asked for %d times, playing %d of %d frames, tied to its anchor %d times')
        :format(why, GetGameTimer() - climb.startedAt, climb.asked, climb.played, climb.frames, climb.tied))
end

--- Our ped let go mid-climb. A loop asked for in its last frame on the rope starts after its tasks were cleared, and
--- would play on with nobody climbing: for CLIMB_OFF_MS it is stopped wherever it shows (unless they hang again).
local function ClimbLoopOff(ped)
    local dict, name = Rope.CLIMB_ANIM_DICT, Rope.CLIMB_ANIM_NAME
    CreateThread(function()
        local me, untilMs = Rope.MyServerId(), GetGameTimer() + CLIMB_OFF_MS
        while GetGameTimer() < untilMs do
            Wait(0)
            if not DoesEntityExist(ped) or Rope.HangingPlayers[me] then return end
            if IsEntityPlayingAnim(ped, dict, name, 3) then
                StopAnimTask(ped, dict, name, -8.0)
                DebugPrint('[climb]', me, 'the climb loop showed after letting go: stopped')
            end
        end
    end)
end

function Rope.DeletePlayerClone(serverId)
    local cloneData = Rope.Clones[serverId]
    if not cloneData then return end
    -- A rig still being made sees this and takes itself down
    cloneData.gone = true
    local climbing = cloneData.climb ~= nil
    DebugPrint('[climb]', serverId, 'body let go:', climbing and 'climbing' or (cloneData.rigging and 'its rig being made')
        or (cloneData.rig and 'on its rig') or 'no rig', cloneData.own and '(our own ped)' or '(a stand-in)')
    Rope.EndClimb(serverId, cloneData, 'let go')
    Rope.HangRig.stop(cloneData)
    local ped = cloneData.ped
    -- Our own ped (a ragdoll hang's body) is never deleted. Once it has climbed it is made solid again here, whatever
    -- it was at when let go: climbing, or still, its rig not yet made again (HangRig.start is what makes it solid).
    if cloneData.own and cloneData.climbed and DoesEntityExist(ped) then
        SetEntityCollision(ped, true, true)
        if climbing then ClimbLoopOff(ped) end
    end
    if not cloneData.own and DoesEntityExist(ped) then DeleteEntity(ped) end
    Rope.Clones[serverId] = nil
end

function Rope.DeleteAllClones()
    for serverId in pairs(Rope.Clones) do
        Rope.DeletePlayerClone(serverId)
    end
end

-- The spot under a node a hanging ped is drawn at: hands at the node (or `drop` under it), never through the ground
local function HangSpot(nodePos, drop)
    local targetZ = nodePos.z - (drop or 1.0)
    local hit, hitPos = Rope.SyncProbe(nodePos.x, nodePos.y, nodePos.z + 0.5,
        nodePos.x, nodePos.y, nodePos.z - 2.0, 1 + 16, 0)
    if hit and targetZ < hitPos.z + 1.0 then targetZ = hitPos.z + 1.0 end
    return nodePos.x, nodePos.y, targetZ
end

local function PlaceClone(cloneData, x, y, z)
    local clonePed = cloneData.ped
    if not DoesEntityExist(clonePed) then return end
    SetEntityCoordsNoOffset(clonePed, x, y, z, false, false, false)
    if HasAnimDictLoaded(Rope.HANG_ANIM_DICT)
        and not IsEntityPlayingAnim(clonePed, Rope.HANG_ANIM_DICT, Rope.HANG_ANIM_NAME, 3) then
        TaskPlayAnim(clonePed, Rope.HANG_ANIM_DICT, Rope.HANG_ANIM_NAME, 8.0, -8.0, -1, 1, 0, false, false, false)
    end
end

--- A body into its climb (`hangData.climbing`: from its first move until it has been still Climb.SettleMs, so never
--- frame by frame), or out of it and back to how it hung. Never while its rig is being made: that is finished first,
--- then taken down whole.
-- m: a wall this near where someone climbs is faced (the rope between them and it), never put at their back
local CLIMB_WALL_REACH = 1.2

--- The way a climbing body faces (degrees): towards the nearest wall beside the rope when there is one (a rope down
--- a building, from a ledge), else turned to the rope from where they took hold.
function Rope.ClimbHeading(hangData, rope)
    local point = rope and Rope.HangPoint(rope, hangData)
    if point then
        local z = point.z - 0.4   -- chest high: under a ledge's lip, at the wall it hangs down
        local best, bestDir = CLIMB_WALL_REACH, nil
        for i = 0, 15 do
            local a = i * math.pi / 8.0
            local dx, dy = math.cos(a), math.sin(a)
            local hit, pos = Rope.SyncProbe(point.x, point.y, z,
                point.x + dx * CLIMB_WALL_REACH, point.y + dy * CLIMB_WALL_REACH, z, 1, 0)   -- the map: not rope pieces
            if hit and pos then
                local d = #(vector2(pos.x, pos.y) - vector2(point.x, point.y))
                if d < best then best, bestDir = d, { dx, dy } end
            end
        end
        if bestDir then return math.deg(math.atan(-bestDir[1], bestDir[2])) % 360.0 end
    end
    return hangData.heading
end

local function ClimbBody(serverId, cloneData, hangData, rope)
    local climbing = hangData.climbing == true
    if cloneData.rigging or climbing == (cloneData.climb ~= nil) then return end
    local ped = cloneData.ped
    if not DoesEntityExist(ped) then return end
    if climbing then
        -- The animation not streamed here: the body stays as it hangs, and is moved along the rope so
        if not DoesAnimDictExist(Rope.CLIMB_ANIM_DICT) then
            if not cloneData.noLoop then
                cloneData.noLoop = true
                DebugPrint('[climb]', serverId, 'no', Rope.CLIMB_ANIM_DICT, 'animation here: the body climbs as it hangs')
            end
            return
        end
        local rigged = cloneData.rig ~= nil or cloneData.wantsRig == true
        cloneData.wantsRig = nil
        cloneData.climb = { heading = Rope.ClimbHeading(hangData, rope) or GetEntityHeading(ped), rigged = rigged,
            ropeKey = hangData.serverRopeId, startedAt = GetGameTimer(), asked = 0, played = 0, frames = 0, tied = 0 }
        cloneData.climbed = true
        Rope.HangRig.stop(cloneData)
        -- Beside the rope, it never pushes it (the rig's stop said the rope may meet it again)
        Rope.OnRope[ped] = hangData.serverRopeId
        if IsPedRagdoll(ped) then ClearPedTasksImmediately(ped) end
        SetEntityCollision(ped, false, false)
        SetPedCanRagdoll(ped, false)
        -- Both used once they are in (PlaceClimber)
        RequestAnimDict(Rope.CLIMB_ANIM_DICT)
        RequestModel(CLIMB_ANCHOR_MODEL)
        DebugPrint('[climb]', serverId, ('climb begins at %.2f: %s, %s'):format(hangData.at or hangData.nodeIndex,
            cloneData.own and 'our own ped' or 'a stand-in', rigged and 'its rig taken down' or 'no rig'))
        return
    end

    local rigged = cloneData.climb.rigged
    Rope.EndClimb(serverId, cloneData, 'still')
    if not rigged then return end   -- the animation's stand-in: PlaceClone plays the hang loop again
    -- A ragdoll again: its rig made in a thread (it waits), as it first was
    cloneData.rigging = true
    local askedAt = GetGameTimer()
    CreateThread(function()
        local hang = Rope.HangingPlayers[serverId]
        local rope = hang and Rope.System.ropes[hang.serverRopeId]
        local point = rope and Rope.HangPoint(rope, hang)
        ---@type table|false|nil, string|nil
        local rig, why = nil, 'no node'
        if point and Rope.Clones[serverId] == cloneData and not cloneData.gone then
            rig, why = Rope.HangRig.start(cloneData, rope, point)
        end
        cloneData.rigging = nil
        -- Let go meanwhile: no rig left behind
        if cloneData.gone or not Rope.HangingPlayers[serverId] or Rope.Clones[serverId] ~= cloneData then
            Rope.HangRig.stop(cloneData)
            DebugPrint('[climb]', serverId, 'let go while its rig was made again: nothing left tied')
            return
        end
        if rig then
            DebugPrint('[climb]', serverId, ('a ragdoll again: its rig made in %d ms'):format(GetGameTimer() - askedAt))
            return
        end
        DebugPrint('[climb]', serverId, 'the ragdoll hang could not be made again:', why, ': the animation instead')
        if cloneData.own then
            -- As when it is first made: our ped under a stand-in with the animation
            Rope.Clones[serverId] = nil
            Rope.HangPedOn(ped, false)
            Rope.EnsureClone(serverId)
        elseif DoesEntityExist(ped) then
            SetEntityCollision(ped, false, false)
            SetPedCanRagdoll(ped, false)
        end
    end)
end

--- A climbing body beside the rope, facing it: its hips CLIMB_HIPS_BELOW under `point` with the rope
--- CLIMB_ROPE_AHEAD in front of them, in the climb loop at the pace it climbs (`pace`, m/s).
--- The body is tied to an invisible anchor and the anchor is what moves: a ped put somewhere every frame has its
--- tasks ended by it (the loop would start over each frame and never be seen moving), and falls between frames.
local function PlaceClimber(serverId, cloneData, point, pace, dir, lean)
    local ped = cloneData.ped
    if not DoesEntityExist(ped) then return end
    local climb = cloneData.climb
    local heading = climb.heading
    local x, y, z = HangSpot(point, CLIMB_HIPS_BELOW)   -- z: its hips, never through the ground
    if IsPedRagdoll(ped) then ClearPedTasksImmediately(ped) end
    -- Taking hold: from where the body was (its anchor's place for it) to the rope, eased
    local h = math.rad(heading)
    if not climb.from then
        local p = GetEntityCoords(ped)
        climb.from = vector3(p.x - math.sin(h) * CLIMB_ROPE_AHEAD, p.y + math.cos(h) * CLIMB_ROPE_AHEAD, p.z)
        -- a body far from it (a stand-in just made) is not eased in
        if #(climb.from - vector3(x, y, z)) > 3.0 then climb.from = vector3(x, y, z) end
    end
    local u = math.min((GetGameTimer() - climb.startedAt) / CLIMB_EASE_MS, 1.0)
    if u < 1.0 then
        u = u * u * (3.0 - 2.0 * u)
        x = climb.from.x + (x - climb.from.x) * u
        y = climb.from.y + (y - climb.from.y) * u
        z = climb.from.z + (z - climb.from.z) * u
    end

    local anchor = climb.anchor
    if anchor and not DoesEntityExist(anchor) then
        anchor, climb.anchor = nil, nil
        RequestModel(CLIMB_ANCHOR_MODEL)
    end
    if not anchor and HasModelLoaded(CLIMB_ANCHOR_MODEL) then
        anchor = CreateObject(CLIMB_ANCHOR_MODEL, x, y, z + CLIMB_HIPS_BELOW, false, false, false)
        SetModelAsNoLongerNeeded(CLIMB_ANCHOR_MODEL)
        if DoesEntityExist(anchor) then
            SetEntityVisible(anchor, false, false)
            SetEntityCollision(anchor, false, false)
            FreezeEntityPosition(anchor, true)
            climb.anchor = anchor
        else
            anchor = nil
        end
    end
    if anchor then
        SetEntityCoordsNoOffset(anchor, x, y, z + CLIMB_HIPS_BELOW, false, false, false)
        -- Leaning along the rope above the hands (Climb.Lean): the body turns about where it hangs
        local pitch, roll = Rope.Climb.LeanAngles(lean, heading, lean and Rope.Climb.LeanWalls(climb, point, heading))
        SetEntityRotation(anchor, pitch, roll, heading, 2, false)
        if not IsEntityAttachedToEntity(ped, anchor) then
            AttachEntityToEntity(ped, anchor, 0, 0.0, -CLIMB_ROPE_AHEAD, -CLIMB_HIPS_BELOW, 0.0, 0.0, 0.0,
                false, false, false, false, 2, true)
            climb.tied = climb.tied + 1
            if climb.tied == 1 or climb.tied % 50 == 0 then
                DebugPrint('[climb]', serverId, ('tied to its anchor (%d)'):format(climb.tied))
            end
        end
    else
        -- Until the anchor's model is in: put there itself, its tasks kept (the fifth argument)
        SetEntityCoordsNoOffset(ped, x + math.sin(h) * CLIMB_ROPE_AHEAD, y - math.cos(h) * CLIMB_ROPE_AHEAD, z,
            true, false, false)
        SetEntityHeading(ped, heading)
        SetEntityVelocity(ped, 0.0, 0.0, 0.0)
    end

    local dict, name = Rope.CLIMB_ANIM_DICT, Rope.CLIMB_ANIM_NAME
    if not HasAnimDictLoaded(dict) then return end
    climb.frames = climb.frames + 1
    local now = GetGameTimer()
    if IsEntityPlayingAnim(ped, dict, name, 3) then
        climb.played = climb.played + 1
        if not climb.playing then
            climb.playing = true
            DebugPrint('[climb]', serverId, ('the climb loop plays, %d ms into the climb (asked for %d times)')
                :format(now - climb.startedAt, climb.asked))
        end
    else
        if climb.playing then
            climb.playing = false
            DebugPrint('[climb]', serverId, 'the game ended the climb loop: asked for again')
        end
        -- Asked for once, and again only if it has not started (asking every frame would start it over every frame)
        if not climb.askedAt or now - climb.askedAt >= CLIMB_ASK_MS then
            climb.askedAt, climb.asked = now, climb.asked + 1
            TaskPlayAnim(ped, dict, name, climb.asked == 1 and CLIMB_BLEND_IN or 8.0, -8.0, -1, 1, 0, false, false, false)
        end
    end
    if not IsEntityPlayingAnim(ped, dict, name, 3) then return end
    -- The loop's clock is ours: forward climbing up, backward climbing down (the hands on the rope go with it), and
    -- still, on the short way to the nearest moment both hands hold the rope (its start or middle), held there
    SetEntityAnimSpeed(ped, dict, name, 0.0)
    local t = GetEntityAnimCurrentTime(ped, dict, name) or 0.0
    local rate
    if (pace or 0.0) >= CLIMB_STILL_PACE then
        rate = (dir or 1) * math.max(pace / CLIMB_ANIM_SPEED, CLIMB_ANIM_LEAST)
    else
        local nearest = math.floor(t * 2.0 + 0.5) / 2.0
        if math.abs(t - nearest) <= CLIMB_HOLD_NEAR then
            rate = 0.0
        else
            rate = nearest > t and 1.0 or -1.0
        end
    end
    if rate ~= 0.0 then
        climbLength = climbLength or GetAnimDuration(dict, name)
        local len = (climbLength and climbLength > 0) and climbLength or CLIMB_LOOP_S
        SetEntityAnimCurrentTime(ped, dict, name, (t + rate * GetFrameTime() / len) % 1.0)
    end
end

--- Every frame: each hanging player's climb (client/climb.lua), their stand-in where they hang on the rope, and our
--- own ped, drawn here as the body (a ragdoll hang) or put with its stand-in.
function Rope.UpdateHangingVisuals(rope)
    -- Not gated on PlayerHang.Enabled: a hang already on is drawn until it ends
    local serverRopeId = rope.serverRopeId
    if not serverRopeId then return end
    local myServerId = Rope.MyServerId()

    for serverId, hangData in pairs(Rope.HangingPlayers) do
        if hangData.serverRopeId == serverRopeId then
            Rope.Swing.Update(serverId, hangData, rope)
            Rope.Climb.Update(serverId, hangData, rope)
            local point = Rope.HangPoint(rope, hangData)
            if point then
                -- The spot under it (a ray), worked out only when something is put there
                local x, y, z
                local cloneData = Rope.Clones[serverId]
                if cloneData then
                    -- Their hidden real ped may still be solid where the stand-in hangs: the two never touch
                    if not cloneData.own and DoesEntityExist(cloneData.ped) and DoesEntityExist(cloneData.realPed) then
                        SetEntityNoCollisionEntity(cloneData.ped, cloneData.realPed, true)
                    end
                    -- A climber is put beside the rope; a ragdoll hangs by its tie; the animation's stand-in is put
                    -- there
                    ClimbBody(serverId, cloneData, hangData, rope)
                    if cloneData.climb then
                        PlaceClimber(serverId, cloneData, point, hangData.pace or hangData.speed, hangData.dir,
                            hangData.lean)
                    elseif cloneData.rig then
                        Rope.HangRig.update(cloneData, point)
                    elseif not cloneData.rigging then
                        x, y, z = HangSpot(point)
                        PlaceClone(cloneData, x, y, z)
                    end
                end

                if serverId == myServerId then
                    local ped = PlayerPedId()
                    if Rope.HangOwnBody then
                        -- Hidden by the ped hold but the body here: shown locally (both natives last one frame)
                        SetEntityLocallyVisible(ped)
                        SetLocalPlayerVisibleLocally(false)
                    else
                        if not x then x, y, z = HangSpot(point) end
                        if IsPedRagdoll(ped) then ClearPedTasksImmediately(ped) end
                        SetEntityCoordsNoOffset(ped, x, y, z, false, false, false)
                        SetEntityVelocity(ped, 0.0, 0.0, 0.0)
                    end
                end
            end
        end
    end
end

-- ============================================================================
-- DEBUG (Config.Debug, or /ropedebug for yourself)
-- ============================================================================

local function DrawDebugText(x, y, text)
    SetTextFont(0)
    SetTextScale(0.35, 0.35)
    SetTextColour(255, 255, 255, 255)
    SetTextOutline()
    SetTextEntry('STRING')
    AddTextComponentString(text)
    DrawText(x, y)
end

function Rope.DrawRopeDebug(rope)
    local nodes = rope.nodes
    local nodeCount = #nodes
    for i = 1, nodeCount do
        local p = nodes[i].position
        if Config.DrawDebugSpheres then
            local r, g, b = 255, 255, 0
            if i == 1 then r, g, b = 0, 255, 0 elseif i == nodeCount then r, g, b = 255, 0, 0 end
            DrawMarker(28, p.x, p.y, p.z, 0, 0, 0, 0, 0, 0, 0.06, 0.06, 0.06, r, g, b, 200,
                ---@diagnostic disable-next-line: param-type-mismatch -- no texture: nil (the natives library types them string)
                false, false, 2, false, nil, nil, false)
        end
        if Config.DrawDebugLines and i < nodeCount then
            local q = nodes[i + 1].position
            DrawLine(p.x, p.y, p.z, q.x, q.y, q.z, 255, 255, 255, 200)
        end
    end
end

local function EndString(rope, which, me)
    local t = rope[which .. 'Type']
    if t == 'held' then
        local by = rope[which .. 'HeldBy']
        return by == me and 'ME' or ('#' .. tostring(by))
    elseif t == 'vehicle' or t == 'object' then
        local mass = rope[which .. 'Mass']
        local label = t == 'vehicle' and 'VEH' or 'OBJ'
        local entity = rope[which .. 'Entity']
        if not entity or not DoesEntityExist(entity) then return label .. '(away)' end
        -- Whether the rope moves it at all, whether this game does (only its owner pulls it), and its speed
        local how
        if not Rope.BodyOf(rope, which) then
            how = 'anchor, not pulled'
        elseif Rope.Phys.weMove(entity) then
            how = 'moved here'
        else
            how = 'moved by another game'
        end
        return ('%s(%.0fkg, %.1fm/s, %s)'):format(label, mass or 0, GetEntitySpeed(entity), how)
    end
    return tostring(t)
end

function Rope.DrawDebugOverlay()
    local y = 0.1
    local spacing = 0.02
    local me = Rope.MyServerId()

    local ropeCount = 0
    for _ in pairs(Rope.System.ropes) do ropeCount = ropeCount + 1 end
    DrawDebugText(0.01, y, ('whip_rope — %d rope(s)'):format(ropeCount))
    y = y + spacing
    -- Ground mode (Config.WorldCollision.Ground), rays a second and grid points kept
    DrawDebugText(0.01, y, ('Ground: %s | rays %d a second | grid points kept %d | links touching another rope %d%s'):format(
        Config.WorldCollision.Ground == 'grid' and 'GRID' or 'RAYS', Rope.RaysPerSecond(), Rope.GridPoints(),
        Rope.Touching or 0, Rope.Carrying() and ' (taking each other\'s weight)' or ''))
    y = y + spacing

    local hang = Rope.HangingPlayers[me]
    local _, heldKey, heldEnd = Rope.MyHeld()
    if hang then
        DrawDebugText(0.01, y, ('HANGING on rope %d, node %d (at %.2f%s)'):format(hang.serverRopeId, hang.nodeIndex,
            hang.at or hang.nodeIndex, hang.climbing and ', climbing' or ''))
        y = y + spacing
    elseif heldKey then
        DrawDebugText(0.01, y, ('HOLDING the %s of rope %s'):format(heldEnd, tostring(heldKey)))
        y = y + spacing
    end
    y = y + spacing

    for ropeKey, rope in pairs(Rope.System.ropes) do
        DrawDebugText(0.01, y, ('Rope #%s (srv:%s) | O:%s T:%s | %s'):format(
            tostring(ropeKey), tostring(rope.serverRopeId),
            EndString(rope, 'origin', me), EndString(rope, 'tail', me),
            rope.simulated == false and 'asleep (far)' or (rope.resting and 'at rest' or 'simulated')))
        y = y + spacing
        if Rope.Xpbd.On() then
            -- XPBD: the pull through each end, the stretch, time at each grip
            local stretch = (rope.xp and rope.xp.strain or 0.0) * 100
            DrawDebugText(0.01, y, ('  XPBD %d substeps | Tension O:%.2f T:%.2f kN | Stretch %.1f%% | At grip O:%.2fs T:%.2fs'):format(
                Rope.Xpbd.Passes(), (rope.originTension or 0) / 1000, (rope.tailTension or 0) / 1000, stretch,
                rope.originGripFor or 0, rope.tailGripFor or 0))
            y = y + spacing
        elseif rope.debugRopeLength then
            DrawDebugText(0.01, y, ('  Len:%.2fm | Along:%.2fm | Ends:%.2fm | Straight:%.0f%% | Over:%.2fm'):format(
                rope.debugRopeLength or 0, rope.debugActualLength or 0, rope.debugDistance or 0,
                (rope.debugStraightness or 0) * 100, rope.debugOverstretch or 0))
            y = y + spacing
            DrawDebugText(0.01, y, ('  Tension %.1f kN | Pull O:%.1f T:%.1f m/s² | Held fast: %.2f | Drawing back: %.2f m/s | Snap:%s'):format(
                (rope.debugTension or 0) / 1000, rope.debugOriginForce or 0, rope.debugTailForce or 0,
                rope.debugLimitDv or 0, rope.debugReturnDv or 0, rope.isSnapBackActive and 'ACTIVE' or 'idle'))
            y = y + spacing
        end
        y = y + spacing * 0.5
    end
end
