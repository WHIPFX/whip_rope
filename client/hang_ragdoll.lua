--[[
    Hanging as a ragdoll (Config.PlayerHang.Style = 'ragdoll'): GTA's Euphoria body tied by its right hand to an
    invisible anchor at the rope's node. The anchor keeps its collision: without it there is no physics body and the
    tie pulls the body to 0, 0, 0. The ragdoll and the tie are renewed whenever GTA ends them. The body never pushes
    the rope (Rope.OnRope) and the rope's probes look through the anchor (rope.probeIgnore).
    PlayerHang.Hand: 'free' (a ball joint), 'settle' (locked once the hand stops turning) or 'locked' (at once).
]]

Rope.HangRig = {}

local ANCHOR_MODEL = `prop_golf_ball`
local R_HAND = 57005               -- SKEL_R_Hand
local KEEP_MS = 60000              -- ms: each ragdoll's length (its timer is also reset every frame)
local NM_RESEND_MS = 400           -- ms: the grab resent this often (the rope moves)
local DRIVE_MAX = 25.0             -- m/s: the fastest a driven anchor is sent
local CARRY_MAX = 150.0            -- m/s: a node moving faster than this jumped: the anchor gets no speed
local ANCHOR_MASS = 2000.0         -- kg: a driven anchor the body does not drag down
local SETTLE_STILL_DEG = 1.5       -- 'settle': the hand turning less than this a frame...
local SETTLE_STILL_FRAMES = 8      -- ...this many frames in a row
local SETTLE_MAX_MS = 1500         -- ...or this long at most
local TIE_MISS = 3.0               -- m: a hand this far from the node once tied is a missed tie
local TASKS = { relax = 0, script = 1, balance = 2 }

local function cfg() return Config.PlayerHang or {} end
local function task() return TASKS[cfg().RagdollTask] or 2 end

local function debugLine(text)
    if Rope.Util and Rope.Util.DebugPrint then Rope.Util.DebugPrint('[hang] ' .. text) end
end

-- ---- Euphoria (NM messages: PlayerHang.GrabMessage / DangleMessage, 0 = not sent; GrabHands 'both' needs the grab) ----

---@diagnostic disable-next-line: undefined-global -- not in the natives library; nil where missing (sendNm skips them)
local NM = { bool = SetNmMessageBool, float = SetNmMessageFloat, int = SetNmMessageInt, vec3 = SetNmMessageVec3 }

local function sendNm(ped, id, args)
    CreateNmMessage(true, id)
    for _, a in ipairs(args or {}) do
        local set = NM[a[1]]
        if set then
            if a[1] == 'vec3' then set(a[2], a[3], a[4], a[5]) else set(a[2], a[3]) end
        end
    end
    GivePedNmMessage(ped)
end

local function sendGrab(ped, p)
    local id = math.tointeger(tonumber(cfg().GrabMessage)) or 0
    if id <= 0 then return end
    sendNm(ped, id, {
        { 'bool', 'useRight', true }, { 'bool', 'useLeft', cfg().GrabHands == 'both' },
        { 'vec3', 'pos1', p.x, p.y, p.z }, { 'vec3', 'pos2', p.x, p.y, p.z },
        { 'int', 'instanceIndex', -1 }, { 'bool', 'dontLetGo', true }, { 'bool', 'lookAtGrab', true },
        { 'float', 'grabStrength', -1.0 }, { 'float', 'stickyHands', 4.0 },
        { 'float', 'pullUpStrengthRight', 0.0 }, { 'float', 'pullUpStrengthLeft', 0.0 },
        { 'float', 'grabHoldMaxTimer', 100.0 },
    })
end

local function sendDangle(ped)
    local id = math.tointeger(tonumber(cfg().DangleMessage)) or 0
    if id > 0 then sendNm(ped, id, {}) end
end

-- ---- the hand ----

local function turnBetween(a, b)
    local function d(x, y) return math.abs((x - y + 180.0) % 360.0 - 180.0) end
    return math.max(d(a.x, b.x), d(a.y, b.y), d(a.z, b.z))
end

local function handRotation(ped)
    if not GetEntityBoneRotation then return nil end
    return GetEntityBoneRotation(ped, GetPedBoneIndex(ped, R_HAND))
end

local function boneOf(ped)
    if cfg().TieBone == 'ragdoll' then return GetPedRagdollBoneIndex(ped, R_HAND) end
    return GetPedBoneIndex(ped, R_HAND)
end

local function tie(rig, fixed)
    AttachEntityToEntityPhysically(rig.ped, rig.anchor, rig.bone, 0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        1000000.0, fixed == true, true, false, false, 2)
end

-- ---- the anchor, and the rope's view of it ----

--- The anchor at `p`: invisible, heavy, no gravity, free to move.
local function makeAnchor(p)
    if not Whip.core:LoadModel(ANCHOR_MODEL, 3000) then return nil end
    local anchor = CreateObject(ANCHOR_MODEL, p.x, p.y, p.z, false, false, false)
    SetModelAsNoLongerNeeded(ANCHOR_MODEL)
    if not DoesEntityExist(anchor) then return nil end
    SetEntityVisible(anchor, false, false)
    FreezeEntityPosition(anchor, false)
    SetEntityDynamic(anchor, true)
    SetEntityHasGravity(anchor, false)
    if SetObjectPhysicsParams then
        pcall(SetObjectPhysicsParams, anchor, ANCHOR_MASS, -1.0, -1.0, -1.0, -1.0, -1.0, -1.0, -1.0, -1.0, -1.0, -1.0)
    end
    ActivatePhysics(anchor)
    return anchor
end

local function onRope(rig, rope)
    Rope.OnRope[rig.ped] = rope.serverRopeId
    rope.probeIgnore = rope.probeIgnore or {}
    rope.probeIgnore[rig.anchor] = true
    rig.ropeKey = rope.serverRopeId
end

local function offRope(rig)
    if rig.ped and Rope.OnRope[rig.ped] then Rope.OnRope[rig.ped] = nil end
    local rope = rig.ropeKey and Rope.System.ropes[rig.ropeKey]
    if rope and rope.probeIgnore then rope.probeIgnore[rig.anchor] = nil end
end

-- ============================================
-- The rig: made, kept each frame, taken down
-- ============================================

--- Two frames on: is `rig` still this body's (not let go meanwhile, the body still there)?
local function stillOurs(cloneData, rig, ped)
    Wait(0); Wait(0)
    return cloneData.rig == rig and DoesEntityExist(ped)
end

--- Hang the stand-in `cloneData.ped` from `nodePos` on `rope`. Waits a few frames: from a thread. Returns the rig
--- (kept on cloneData.rig), or false and why.
function Rope.HangRig.start(cloneData, rope, nodePos)
    local ped = cloneData.ped
    if not DoesEntityExist(ped) then return false, 'no stand-in' end
    local driven = cfg().Point == 'driven'
    local anchor = makeAnchor(nodePos)
    if not anchor then return false, 'no anchor' end
    -- Let go while the anchor's model loaded: never tie a body nobody hangs any more
    if cloneData.gone then
        DeleteEntity(anchor)
        return false, 'gone while it was made'
    end
    local rig = { ped = ped, anchor = anchor, driven = driven, hand = cfg().Hand or 'free', task = task(),
                  startedAt = GetGameTimer(), lastNm = 0, tied = false, stillFrames = 0 }
    cloneData.rig = rig
    onRope(rig, rope)

    SetEntityCollision(ped, true, true)   -- a ragdoll needs its body (the animation's stand-in has none)
    SetPedCanRagdoll(ped, true)
    SetPedToRagdoll(ped, KEEP_MS, KEEP_MS, rig.task, false, false, false)
    if not stillOurs(cloneData, rig, ped) then return false, 'gone while it was made' end

    rig.bone = boneOf(ped)
    local locked = rig.hand == 'locked'
    if locked then
        local r = handRotation(ped)
        if r then rig.anchorRot = r; SetEntityRotation(anchor, r.x, r.y, r.z, 2, false) end
    end
    rig.settling = rig.hand == 'settle' and GetEntityBoneRotation ~= nil
    rig.locked = locked
    tie(rig, locked)
    rig.settleFrom = GetGameTimer()
    if not stillOurs(cloneData, rig, ped) then return false, 'gone while it was made' end

    -- The hand must be at the node (a tie that missed pulls the body to 0, 0, 0)
    if #(GetPedBoneCoords(ped, R_HAND, 0.0, 0.0, 0.0) - GetEntityCoords(anchor)) > TIE_MISS then
        Rope.HangRig.stop(cloneData)
        return false, 'the tie missed'
    end
    rig.tied = true
    sendNm(ped, 0, {})   -- stopAllBehaviours, then the grab and dangle (if they are set)
    sendGrab(ped, nodePos)
    sendDangle(ped)
    return rig
end

--- Every frame: the anchor at the node, the ragdoll and the tie kept, the hand locked once settled, the grab resent.
function Rope.HangRig.update(cloneData, nodePos)
    local rig = cloneData.rig
    if not rig or not rig.tied then return end
    local ped, anchor = rig.ped, rig.anchor
    if not DoesEntityExist(ped) or not DoesEntityExist(anchor) then return end

    ResetPedRagdollTimer(ped)
    if not IsPedRagdoll(ped) then
        SetPedToRagdoll(ped, KEEP_MS, KEEP_MS, rig.task, false, false, false)
        rig.rearmed = (rig.rearmed or 0) + 1
        if rig.rearmed == 1 or rig.rearmed % 50 == 0 then debugLine(('the game ended the ragdoll (%d): again'):format(rig.rearmed)) end
    end
    if not IsEntityAttachedToEntity(ped, anchor) then
        tie(rig, rig.locked)
        rig.retied = (rig.retied or 0) + 1
        if rig.retied == 1 or rig.retied % 50 == 0 then debugLine(('the tie broke (%d): tied again'):format(rig.retied)) end
    end

    -- PlayerHang.Point 'driven': the anchor's speed set to reach the node
    if rig.driven then
        local v = (nodePos - GetEntityCoords(anchor)) / math.max(GetFrameTime(), 0.008)
        local speed = #v
        if speed > DRIVE_MAX then v = v * (DRIVE_MAX / speed) end
        SetEntityVelocity(anchor, v.x, v.y, v.z)
    else
        -- 'frozen': on the node with the node's speed, so the tie carries the body along rather than braking it
        local last, dt = rig.lastNode, GetFrameTime()
        local vx, vy, vz = 0.0, 0.0, 0.0
        if last and dt > 0.0 then
            vx, vy, vz = (nodePos.x - last.x) / dt, (nodePos.y - last.y) / dt, (nodePos.z - last.z) / dt
            if vx * vx + vy * vy + vz * vz > CARRY_MAX * CARRY_MAX then vx, vy, vz = 0.0, 0.0, 0.0 end
        end
        rig.lastNode = nodePos
        SetEntityCoordsNoOffset(anchor, nodePos.x, nodePos.y, nodePos.z, false, false, false)
        SetEntityVelocity(anchor, vx, vy, vz)
    end
    -- A locked hand keeps its angle; a free hand's anchor is never spun by the body
    if rig.locked and rig.anchorRot then
        SetEntityRotation(anchor, rig.anchorRot.x, rig.anchorRot.y, rig.anchorRot.z, 2, false)
    end
    if SetEntityAngularVelocity then SetEntityAngularVelocity(anchor, 0.0, 0.0, 0.0) end

    -- 'settle': locked once the hand has stopped turning (or SETTLE_MAX_MS)
    if rig.settling then
        local r = handRotation(ped)
        if r then
            if rig.lastRot and turnBetween(r, rig.lastRot) < SETTLE_STILL_DEG then rig.stillFrames = rig.stillFrames + 1
            else rig.stillFrames = 0 end
            rig.lastRot = r
            if rig.stillFrames >= SETTLE_STILL_FRAMES or GetGameTimer() - rig.settleFrom >= SETTLE_MAX_MS then
                rig.settling, rig.locked, rig.anchorRot = false, true, r
                SetEntityRotation(anchor, r.x, r.y, r.z, 2, false)
                DetachEntity(ped, true, true)
                tie(rig, true)
            end
        end
    end

    local now = GetGameTimer()
    if now - rig.lastNm >= NM_RESEND_MS then rig.lastNm = now; sendGrab(ped, nodePos) end
end

--- Take the rig down: the tie undone, Euphoria stopped, the anchor gone, the rope told
function Rope.HangRig.stop(cloneData)
    local rig = cloneData and cloneData.rig
    if not rig then return end
    cloneData.rig = nil
    offRope(rig)
    if DoesEntityExist(rig.ped) then
        DetachEntity(rig.ped, true, true)
        sendNm(rig.ped, 0, {})
    end
    if DoesEntityExist(rig.anchor) then DeleteEntity(rig.anchor) end
end
