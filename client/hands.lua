--[[
    whip_rope — THE ROPE THROUGH THE HAND (Config.Hands)

    The rope is drawn through the fist that holds it: each frame, the drawn point nearest a holding hand is put at the
    middle of that hand's grip. Drawing only: where the solver holds the rope does not change.

    The middle of a grip is worked out as the climb animation was made (stream/whip_rope_climb.ycd): on each finger, a
    circle of the rope's radius (plus half a finger) touching its first and second bones; the grip's middle is the
    middle of the four. A hand open too wide to hold anything falls back to the middle of the second knuckles.

    Who holds a rope where:
      - climbing (the climb loop): the hand the loop has on the rope at that moment, both at its start and middle;
      - hanging as a ragdoll: the right hand;
      - holding an end, or gripping it along its length (client/grip.lua): the right hand.
]]

Rope.Hands = {}
local H = Rope.Hands

local FINGERS = { 1, 2, 3, 4 }   -- index to little finger (0 is the thumb)
local OPEN_SUM = 0.2             -- |u1 + u2| under this: the finger is straight, no grip to work out from it

local boneCache = {}             -- [model] = { L = { [i] = { knuckle, pip, dip } }, R = ... } (bone indices)

local function cfg() return Config.Hands or {} end

function H.Enabled()
    return cfg().Enabled ~= false
end

--- The bone indices of a model's fingers (by name: the model's own numbering), once per model.
local function bonesOf(ped)
    local model = GetEntityModel(ped)
    local b = boneCache[model]
    if b then return b end
    b = {}
    for _, side in ipairs({ 'L', 'R' }) do
        b[side] = {}
        for _, i in ipairs(FINGERS) do
            local f = {}
            for j = 0, 2 do
                f[j + 1] = GetEntityBoneIndexByName(ped, ('SKEL_%s_Finger%d%d'):format(side, i, j))
            end
            b[side][i] = f
        end
        b[side].hand = GetEntityBoneIndexByName(ped, ('SKEL_%s_Hand'):format(side))
    end
    boneCache[model] = b
    return b
end

--- The middle of `ped`'s grip in its `side` ('L' / 'R') hand, or nil (no such bones).
function H.Grip(ped, side)
    local bones = bonesOf(ped)[side]
    local rho = cfg().GripRadius or 0.024
    local sum, n = vector3(0.0, 0.0, 0.0), 0
    local pips, open = vector3(0.0, 0.0, 0.0), false
    for _, i in ipairs(FINGERS) do
        local f = bones[i]
        for j = 1, 3 do if not f[j] or f[j] == -1 then return nil end end
        local k = GetWorldPositionOfEntityBone(ped, f[1])
        local pip = GetWorldPositionOfEntityBone(ped, f[2])
        local dip = GetWorldPositionOfEntityBone(ped, f[3])
        pips = pips + pip
        local a, b = k - pip, dip - pip
        local la, lb = #a, #b
        if la < 1e-4 or lb < 1e-4 then return nil end
        local u1, u2 = a / la, b / lb
        local s = u1 + u2
        local ls = #s
        if ls < OPEN_SUM then
            open = true
        else
            -- half the angle at the joint; the circle's middle sits rho / sin(half) out along the bisector
            local cosA = u1.x * u2.x + u1.y * u2.y + u1.z * u2.z
            local half = math.acos(math.max(-1.0, math.min(1.0, cosA))) * 0.5
            sum = sum + pip + (s / ls) * (rho / math.max(math.sin(half), 0.5))
            n = n + 1
        end
    end
    if open or n == 0 then return pips / 4 end
    return sum / n
end

-- The climb loop's grips (of the loop, 0..1): the left hand holds from its start for 21 of 40 frames, the right
-- from its middle for as long, so both hold for a frame at each change
local CLIMB_LEFT = { 0.0, 21 / 40 }
local CLIMB_RIGHT = { 0.5, 1.0 + 1 / 40 }

local function inSpan(t, span)
    return (t >= span[1] and t <= span[2]) or (t + 1.0 >= span[1] and t + 1.0 <= span[2])
end

--- The hands `ped` holds the rope with in the climb loop at this moment: 'L', 'R' or both.
local function climbHands(ped, out)
    local dict, name = Rope.CLIMB_ANIM_DICT, Rope.CLIMB_ANIM_NAME
    if not IsEntityPlayingAnim(ped, dict, name, 3) then return end
    local t = GetEntityAnimCurrentTime(ped, dict, name) or 0.0
    if inSpan(t, CLIMB_LEFT) then out[#out + 1] = { ped, 'L' } end
    if inSpan(t, CLIMB_RIGHT) then out[#out + 1] = { ped, 'R' } end
end

--- Every hand on `rope` this frame, as { ped, side } (with `end` = 1 or the last index for a held end).
local function handsOn(rope, out)
    local c = cfg()
    local id = rope.serverRopeId
    -- Hanging off it: climbing, or as a ragdoll
    if c.Hang ~= false then
        for sid, h in pairs(Rope.HangingPlayers) do
            if h.serverRopeId == id then
                local clone = Rope.Clones[sid]
                local ped = clone and clone.ped
                if ped and DoesEntityExist(ped) then
                    if clone.climb then
                        climbHands(ped, out)
                    elseif clone.rig then
                        out[#out + 1] = { ped, 'R' }
                    end
                end
            end
        end
    end
    if c.Hold ~= false then
        -- Gripped along it
        for sid, g in pairs(Rope.Grips or {}) do
            if g.serverRopeId == id then
                local ped = Rope.PedOf(sid)
                if ped then out[#out + 1] = { ped, 'R' } end
            end
        end
        -- Its ends held (a prop in the hand, a pump's nozzle, keeps the end on the prop)
        if not (rope.opts and rope.opts.heldAt) then
            for _, which in ipairs({ 'origin', 'tail' }) do
                local K = Rope.EndKey[which]
                if rope[K.Type] == 'held' and rope[K.HeldBy] then
                    local ped = Rope.PedOf(rope[K.HeldBy])
                    if ped then out[#out + 1] = { ped, 'R', which == 'origin' and 1 or -1 } end
                end
            end
        end
    end
    return out
end

local scratch, used = {}, {}

--- Bend the drawn rope at point `best` by `delta`, fading out over `Hands.Bend` m along it either way (a smooth curve
--- through the fist, not one point pulled aside, which drew a sharp corner there). The ends never move.
local function bend(pts, best, delta)
    local reach = cfg().Bend or 0.35
    pts[best] = pts[best] + delta
    if reach <= 0.0 then return end
    local n = #pts
    for _, way in ipairs({ -1, 1 }) do
        local k, along = best, 0.0
        while true do
            local j = k + way
            if j <= 1 or j >= n then break end
            along = along + #(pts[j] - pts[k] + (k == best and delta or vector3(0.0, 0.0, 0.0)))
            if along >= reach then break end
            if not used[j] then
                local w = 0.5 * (1.0 + math.cos(math.pi * along / reach))
                pts[j] = pts[j] + delta * w
            end
            k = j
        end
    end
end

--- Each holding hand's nearest drawn point (within MaxSnap) put in that hand's grip, the rope about it bent along
--- (Hands.Bend); `pts` changed in place.
function H.Apply(rope, pts)
    if not H.Enabled() then return end
    for k = #scratch, 1, -1 do scratch[k] = nil end
    handsOn(rope, scratch)
    if #scratch == 0 then return end
    local n = #pts
    local far = (cfg().MaxSnap or 0.6) ^ 2
    for k in pairs(used) do used[k] = nil end
    for _, hand in ipairs(scratch) do
        local at = H.Grip(hand[1], hand[2])
        if at then
            local best, bestD
            if hand[3] then
                best = hand[3] == 1 and 1 or n
                local d = pts[best] - at
                bestD = d.x * d.x + d.y * d.y + d.z * d.z
            else
                -- never an end (the ends are where the rope is tied)
                for k = 2, n - 1 do
                    if not used[k] then
                        local d = pts[k] - at
                        local d2 = d.x * d.x + d.y * d.y + d.z * d.z
                        if not bestD or d2 < bestD then best, bestD = k, d2 end
                    end
                end
            end
            if best and bestD <= far then
                if hand[3] then pts[best] = at else bend(pts, best, at - pts[best]) end
                used[best] = true
            end
        end
    end
end
