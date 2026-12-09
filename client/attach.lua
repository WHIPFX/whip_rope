--[[
    Props riding on a resource's rope (CreateRope's `attach`, server/api.lua): a ratchet on a strap, a fitting on a
    hose, a tag. Each sits `at` metres along the rope from its `from` end ('origin' or 'tail'), on the rope's points as
    they are now, turned with the piece it is on as the rope's own pieces are (Rope.Mesh.Frames: +Y along the rope
    toward the tail, X level, Z up), and moved by `offset` in that frame. So a prop that lies flat on a flat strap lies
    flat as the strap does.
    Local props, nothing colliding with them, made and taken away with the rope's look (client/visuals.lua), in every
    look: the game draws them, not the look. A model this game does not have is left out.
]]

Rope.Attach = {}

local dot = Rope.Geo.dot

local MOVE_EPS = 0.01        -- metres a point of the rope must move before the props are put again
local TURN_EPS = 0.9995      -- a prop whose way along the rope turned less than this (a cosine: about 2 degrees) ...
local PLACE_EPS = 0.01       -- ... and moved less than this, in metres, is left where it is

--- Load the models a rope's props are, before its look is made. Waits: from a thread.
function Rope.Attach.Load(rope)
    local list = rope.opts and rope.opts.attach
    if not list then return end
    for _, a in ipairs(list) do
        if IsModelInCdimage(a.model) and not HasModelLoaded(a.model) then Whip.core:LoadModel(a.model) end
    end
end

--- Make a rope's props (their models loaded: Rope.Attach.Load). Any it had go first.
function Rope.Attach.Create(rope)
    Rope.Attach.Delete(rope)
    local list = rope.opts and rope.opts.attach
    if not list or not rope.nodes[1] then return end
    local at = rope.nodes[1].position
    local made = {}
    for _, a in ipairs(list) do
        if HasModelLoaded(a.model) then
            local prop = CreateObject(a.model, at.x, at.y, at.z, false, false, false)
            if DoesEntityExist(prop) then
                SetEntityCollision(prop, false, false)
                FreezeEntityPosition(prop, true)
                made[#made + 1] = { prop = prop, model = a.model, spec = a }
            end
        end
    end
    rope.attached = #made > 0 and made or nil
    rope.attachLast = nil
end

--- Take a rope's props away: only our own (checked by model), never whatever a stale handle now names.
function Rope.Attach.Delete(rope)
    for _, m in ipairs(rope.attached or {}) do
        if DoesEntityExist(m.prop) and GetEntityModel(m.prop) == m.model then DeleteEntity(m.prop) end
    end
    rope.attached = nil
    rope.attachLast = nil
end

--- Has any of the rope's points moved since its props were last put? Notes where they are now.
local function moved(rope, points)
    local last = rope.attachLast
    local any = not last or #last ~= #points
    if not any then
        for k = 1, #points do
            if #(last[k] - points[k]) > MOVE_EPS then
                any = true
                break
            end
        end
    end
    if any then
        last = last or {}
        for k = 1, #points do last[k] = points[k] end
        for k = #points + 1, #last do last[k] = nil end
        rope.attachLast = last
    end
    return any
end

--- Each time the rope's look is updated: each prop onto its place along `points` (origin to tail).
function Rope.Attach.Update(rope, points)
    local list = rope.attached
    if not list or #points < 2 or not moved(rope, points) then return end
    -- how far along the rope each point is, and every piece's frame
    local along = rope.attachAlong or {}
    along[1] = 0.0
    for k = 2, #points do along[k] = along[k - 1] + #(points[k] - points[k - 1]) end
    for k = #points + 1, #along do along[k] = nil end
    rope.attachAlong = along
    local frames = Rope.Mesh.Frames(points, 1.0, 0.0, rope.attachFrames, 1.0)
    rope.attachFrames = frames
    local total = along[#points]

    for _, m in ipairs(list) do
        local a = m.spec
        local s = a.from == 'tail' and total - a.at or a.at
        s = math.max(0.0, math.min(total, s))
        -- the piece it is on, and where on it
        local k = 1
        while k < #points - 1 and along[k + 1] < s do k = k + 1 end
        local gap = along[k + 1] - along[k]
        local share = gap > 1e-6 and (s - along[k]) / gap or 0.0
        local at = points[k] + (points[k + 1] - points[k]) * share
        local fr = frames[k]
        local length = #fr.f
        local fwd = length > 1e-6 and fr.f / length or vector3(0.0, 1.0, 0.0)
        local right, up = fr.r, fr.u
        local o = a.offset
        if o then at = at + right * o.x + fwd * o.y + up * o.z end
        local last = m.last
        if not last or #(last.at - at) > PLACE_EPS or dot(last.fwd, fwd) < TURN_EPS then
            SetEntityMatrix(m.prop, fwd.x, fwd.y, fwd.z, right.x, right.y, right.z, up.x, up.y, up.z, at.x, at.y, at.z)
            if last then last.at, last.fwd = at, fwd else m.last = { at = at, fwd = fwd } end
        end
    end
end
