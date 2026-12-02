--[[
    whip_rope — HOW THE ROPE IS DRAWN, BEYOND A PROP PER NODE

    'segments': one rope piece per gap between two points (the nodes, or the spline's samples).
    The piece is whip_rope_seg (docs/whip_rope_seg.txt): a capsule SegmentLength (0.25 m) long on its
    own +Y, centred on its origin. Each frame SetEntityMatrix puts it
      * at the middle of the two points,
      * with +Y along the gap, scaled to the gap's length (a stretched rope stretches its pieces).
        With no overlap the rounded caps sit on the nodes, so neighbours meet and the strands line up;
        overlap puts lumps on bends,
      * with X and Z scaled by the thickness, both equally (unequal scaling breaks the lighting).

    The roll is carried from piece to piece (a rotation-minimising frame), so the strand twist runs
    across joints instead of jumping.
]]

Rope.Mesh = {}

local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
local function cross(a, b)
    return vector3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
end

local WORLD_UP = vector3(0.0, 0.0, 1.0)
local WORLD_X = vector3(1.0, 0.0, 0.0)

--- A first "right" square to `t`: across it, level with the ground (or along X for a rope hanging
--- straight down).
local function startRight(t)
    local r = cross(t, WORLD_UP)
    local len = #r
    if len < 1e-4 then
        r = cross(t, WORLD_X)
        len = #r
    end
    return r / len
end

--- Every piece's matrix along `points` (vector3s, in order), into `out[k]` = { f, r, u, at } with the
--- scales applied: f along the gap, as (its length + overlap) / the model's own length; r and u the
--- thickness (the SAME on both, or the model's lighting bends). Pure: no natives.
---@param points vector3[]
---@param thickness number    scale on the model's own X and Z
---@param overlap number      metres added to each piece's length
---@param modelLength number  the model's own length along +Y (metres)
function Rope.Mesh.Frames(points, thickness, overlap, out, modelLength)
    out = out or {}
    modelLength = modelLength or 1.0
    local right, lastT = nil, vector3(0.0, 1.0, 0.0)
    for k = 1, #points - 1 do
        local a, b = points[k], points[k + 1]
        local d = b - a
        local len = #d
        -- Two points on top of each other: the piece keeps the last one's way
        local t = len > 1e-5 and d / len or lastT
        lastT = t
        -- Carry the last right on: take away its part along the new gap
        if right then
            local r = right - t * dot(right, t)
            local rl = #r
            right = rl > 1e-4 and r / rl or startRight(t)
        else
            right = startRight(t)
        end
        local up = cross(right, t)
        local f = out[k] or {}
        f.f = t * ((len + overlap) / modelLength)
        f.r = right * thickness
        f.u = up * thickness
        f.at = (a + b) * 0.5
        out[k] = f
    end
    for k = #points, #out do out[k] = nil end
    return out
end

-- ============================================================================
-- THE PIECES ON THIS GAME
-- ============================================================================

--- The pieces for a rope, of `model` (loaded already: client/visuals.lua's Rope.LoadLook).
function Rope.Mesh.Create(rope, pointCount, model)
    rope.segments = {}
    rope.segmentFrames = {}
    rope.segmentLast = nil
    rope.segmentModel = model
    local at = rope.nodes[1].position
    for _ = 1, pointCount - 1 do
        local prop = CreateObject(model, at.x, at.y, at.z, false, false, false)
        if DoesEntityExist(prop) then
            SetEntityCollision(prop, false, false)
            FreezeEntityPosition(prop, true)
            SetEntityLodDist(prop, 500)
            rope.segments[#rope.segments + 1] = prop
        end
    end
end

--- Deletes only our own pieces (checked by the model they were made with, which the shadows setting may
--- have changed since), never whatever a stale handle now names.
function Rope.Mesh.Delete(rope)
    local model = rope.segmentModel
    for _, prop in ipairs(rope.segments or {}) do
        if DoesEntityExist(prop) and GetEntityModel(prop) == model then DeleteEntity(prop) end
    end
    rope.segments = {}
    rope.segmentLast = nil
end

-- ============================================================================
-- GTA'S OWN ROPE, PINNED ALONG OURS (Config.Visuals.Style = 'gta')
-- ============================================================================
-- One of GTA's ropes with every vertex pinned each frame along ours: one continuous textured tube, no
-- props or seams, and no physics of its own. Drawing only; our simulation and sync are unchanged.

local ropeTexturesLoaded = false

--- GTA's rope textures, once. Waits (at most 3 s): from a thread.
function Rope.Mesh.EnsureGtaTextures()
    if ropeTexturesLoaded then return true end
    RopeLoadTextures()
    local deadline = GetGameTimer() + 3000
    while not RopeAreTexturesLoaded() and GetGameTimer() < deadline do Wait(50) end
    ropeTexturesLoaded = RopeAreTexturesLoaded() and true or false
    return ropeTexturesLoaded
end

--- The point `s` metres along `points` (cum: the running lengths), walking on from index `k`.
local function along(points, cum, s, k)
    local n = #points
    while k < n - 1 and cum[k + 1] < s do k = k + 1 end
    local seg = cum[k + 1] - cum[k]
    local t = seg > 1e-6 and (s - cum[k]) / seg or 0.0
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    return points[k] + (points[k + 1] - points[k]) * t, k
end
Rope.Mesh.Along = along

--- GTA's rope of `ropeType` for one of ours (its textures loaded already: Rope.Mesh.EnsureGtaTextures).
function Rope.Mesh.CreateGta(rope, ropeType)
    if not ropeTexturesLoaded then return false end
    local a = rope.nodes[1].position
    local len = (#rope.nodes - 1) * Rope.LinkLength(rope)
    local handle = AddRope(a.x, a.y, a.z, 0.0, 0.0, 0.0, len, ropeType or 4,
        ---@diagnostic disable-next-line: redundant-parameter -- the last (0) is the native's unkPtr, passed in by FiveM; the natives library leaves it out
        len, 0.5, 0.0, false, false, false, 1.0, false, 0)
    if not handle or not DoesRopeExist(handle) then return false end
    RopeSetUpdatePinverts(handle)
    rope.gtaRope = handle
    return true
end

function Rope.Mesh.DeleteGta(rope)
    local handle = rope.gtaRope
    rope.gtaRope = nil
    if handle and DoesRopeExist(handle) then DeleteRope(handle) end
end

--- Every frame: each of GTA's vertices onto our rope, spaced evenly along its length.
function Rope.Mesh.UpdateGta(rope, points)
    local handle = rope.gtaRope
    if not handle then return end
    local count = GetRopeVertexCount(handle)
    if not count or count < 2 then return end
    local cum = rope.gtaCum or {}
    cum[1] = 0.0
    for k = 2, #points do cum[k] = cum[k - 1] + #(points[k] - points[k - 1]) end
    rope.gtaCum = cum
    local total = cum[#points]
    local k = 1
    for v = 0, count - 1 do
        local p
        p, k = along(points, cum, total * v / (count - 1), k)
        PinRopeVertex(handle, v, p.x, p.y, p.z)
    end
end

--- Done with GTA's rope textures (whip_rope stopping).
function Rope.Mesh.ReleaseGtaTextures()
    if ropeTexturesLoaded then
        RopeUnloadTextures()
        ropeTexturesLoaded = false
    end
end

local MOVE_EPS = 0.01   -- a piece whose two ends moved less than this keeps its matrix

--- Every frame: each piece onto its gap.
function Rope.Mesh.Update(rope, points)
    local segs = rope.segments
    if not segs or #segs == 0 then return end
    rope.segmentLast = rope.segmentLast or {}
    local last = rope.segmentLast
    -- A rope lying still: skip working out the frames at all
    local any = false
    for k = 1, math.min(#segs, #points - 1) do
        local l = last[k]
        if not l or #(l.a - points[k]) > MOVE_EPS or #(l.b - points[k + 1]) > MOVE_EPS then
            any = true
            break
        end
    end
    if not any then return end
    -- A rope with its own look keeps that look's thickness (its piece is made at its size: a pump's hose)
    local look = rope.opts and rope.opts.look
    local thickness = look and (look.thickness or 1.0) or Config.Visuals.SegmentThickness or 1.0
    local frames = Rope.Mesh.Frames(points, thickness,
        Config.Visuals.SegmentOverlap or 0.0, rope.segmentFrames, Config.Visuals.SegmentLength or 0.25)
    rope.segmentFrames = frames
    for k, prop in ipairs(segs) do
        local fr = frames[k]
        if fr then
            local a, b = points[k], points[k + 1]
            local l = last[k]
            if not l or #(l.a - a) > MOVE_EPS or #(l.b - b) > MOVE_EPS then
                SetEntityMatrix(prop, fr.f.x, fr.f.y, fr.f.z, fr.r.x, fr.r.y, fr.r.z,
                    fr.u.x, fr.u.y, fr.u.z, fr.at.x, fr.at.y, fr.at.z)
                if l then l.a, l.b = a, b else last[k] = { a = a, b = b } end
            end
        end
    end
end

-- ============================================================================
-- GTA'S OWN ROPE IN WHIP'S LOOK (Config.Visuals.Style = 'gtawhip')
-- ============================================================================
-- GTA's rope renderer with a rope type of our own: whip's textures, radius and sides, registered with REGISTER_ROPE_DATA
-- (a FiveM native; its values are those of common:/data/ropedata.xml). Drawn as 'gta' is (Rope.Mesh.CreateGta and
-- Rope.Mesh.UpdateGta): one rope object a rope, no entities, lit and shadowed by the game's own rope shader.
-- The game holds a fixed number of rope types and forgets none until the session ends, and registering one puts its rope
-- textures back to loading. So a type is registered once for each set of settings and kept (at most MAX_TYPES; past
-- that the last is reused), and GTA's rope textures are loaded again after each.

local MAX_TYPES = 6
local whipTypes = {}      -- [the settings, as one string] = rope type
local whipTypeCount = 0
local whipTypeNow = nil   -- the type for the settings now (Rope.Mesh.LoadWhipRope)
local poolFull = false    -- the game took no more: not asked again this session (FiveM warns in F8 each time)

local function whipSettings()
    local v = Config.Visuals
    return {
        sections = math.max(3, math.floor(tonumber(v.WhipSections) or 8)),
        radius = math.max(0.001, tonumber(v.WhipRadius) or 0.0175),
        diffuse = v.WhipDiffuse or 'whip_rope_seg_d',
        normal = v.WhipNormal or 'whip_rope_seg_n',
        mapping = tonumber(v.WhipDistanceMapping) or 8.0,
        uvAround = tonumber(v.WhipUVScaleAround) or 1.0,
        uvAlong = tonumber(v.WhipUVScaleAlong) or 1.0,
        fresnel = tonumber(v.WhipSpecularFresnel) or 0.97,
        falloff = tonumber(v.WhipSpecularFalloff) or 40.0,
        shine = tonumber(v.WhipSpecularIntensity) or 0.1,
        bump = tonumber(v.WhipBumpiness) or 1.0,
    }
end

local function whipKey(w)
    return table.concat({ w.sections, w.radius, w.diffuse, w.normal, w.mapping, w.uvAround, w.uvAlong, w.fresnel,
        w.falloff, w.shine, w.bump }, '|')
end

--- Whip's rope type for the settings now, registered with GTA when it is new, and GTA's rope textures loaded (whip's
--- own texture dictionary first, where they can be found). False when the game takes no more rope types (FiveM says so
--- in F8) or the textures will not load. Waits: from a thread.
function Rope.Mesh.LoadWhipRope()
    local w = whipSettings()
    local key = whipKey(w)
    local t = whipTypes[key]
    if not t then
        local dict = Config.Visuals.WhipTextureDict or 'whip_rope_seg'
        RequestStreamedTextureDict(dict, false)
        local deadline = GetGameTimer() + 3000
        while not HasStreamedTextureDictLoaded(dict) and GetGameTimer() < deadline do Wait(50) end
        if whipTypeCount >= MAX_TYPES or poolFull then
            t = whipTypeNow
        else
            t = RegisterRopeData(w.sections, w.radius, w.diffuse, w.normal, w.mapping, w.uvAround, w.uvAlong,
                w.fresnel, w.falloff, w.shine, w.bump, -1)
            if type(t) == 'number' then
                whipTypes[key] = t
                whipTypeCount = whipTypeCount + 1
                -- Registering put GTA's rope textures back to loading: loaded again below, with ours among them
                ropeTexturesLoaded = false
            else
                poolFull = true
            end
        end
        if type(t) ~= 'number' then return false end
    end
    whipTypeNow = t
    return Rope.Mesh.EnsureGtaTextures()
end

--- The rope type 'gtawhip' draws in now (after Rope.Mesh.LoadWhipRope), or nil.
function Rope.Mesh.WhipRopeType() return whipTypeNow end

-- ============================================================================
-- DRAWN TRIANGLES (Config.Visuals.Style = 'poly')
-- ============================================================================
-- The rope drawn every frame from textured triangles (DRAW_TEXTURED_POLY_WITH_THREE_COLOURS), with no entity and no GTA
-- rope: nothing for the game to keep, move or sync. Nothing stays on screen once it stops being drawn, so client/main.lua
-- draws these every frame, ropes asleep or at rest too, while they are within PolyDistance of the camera.
-- A drawn triangle takes no light or shadow of its own, so the light is baked into each corner's colour: brighter facing
-- the camera and the sky, darker at the rope's edges, dimmer at night. The texture is the rope pieces' own.
--   PolySides 1   a strip turned to face the camera: 2 triangles a gap
--   PolySides 2   the same strip with a centre line, shaded round: 4 a gap
--   PolySides 3+  a tube of that many sides, only the sides facing the camera drawn
-- GTA shows a drawn triangle from one side only: PolyFaces says which ('front': the corners turn anticlockwise seen from
-- the camera; 'back': clockwise; 'both': each drawn twice, one of each).

local DRAW_TRI_HASH = 0x736D7AA1B750856B   -- DRAW_TEXTURED_POLY_WITH_THREE_COLOURS (b877+)
local drawTri = DrawTexturedPolyWithThreeColours or function(...) Citizen.InvokeNative(DRAW_TRI_HASH, ...) end
local UV_W = 1.0

local polyLoaded = {}

--- The drawn rope's texture dictionary, streamed in. Waits: from a thread.
function Rope.Mesh.LoadPolyTextures()
    local dict = Config.Visuals.PolyTextureDict or 'whip_rope_seg'
    if polyLoaded[dict] then return true end
    RequestStreamedTextureDict(dict, false)
    local deadline = GetGameTimer() + 3000
    while not HasStreamedTextureDictLoaded(dict) and GetGameTimer() < deadline do Wait(50) end
    polyLoaded[dict] = HasStreamedTextureDictLoaded(dict) and true or false
    return polyLoaded[dict]
end

--- Let the drawn rope's textures go (whip_rope stopping).
function Rope.Mesh.ReleasePolyTextures()
    for dict, loaded in pairs(polyLoaded) do
        if loaded then SetStreamedTextureDictAsNoLongerNeeded(dict) end
    end
    polyLoaded = {}
end

--- The light of day on a drawn rope (1 at noon, 0.35 at night), from the game's clock: once a frame.
local lightFrame, lightNow = -1, 1.0
local function daylight()
    if lightFrame == Rope.Frame then return lightNow end
    local h = GetClockHours() + GetClockMinutes() / 60.0
    local sun = math.sin((h - 6.0) / 12.0 * math.pi)
    lightNow = 0.35 + 0.65 * math.max(0.0, math.min(1.0, sun * 1.5))
    lightFrame = Rope.Frame
    return lightNow
end

--- One triangle (corners a, b, c: { x, y, z, shade, u, v }), turned the way PolyFaces says.
local function tri(a, b, c, faces, cx, cy, cz, dict, tex)
    local ux, uy, uz = b[1] - a[1], b[2] - a[2], b[3] - a[3]
    local vx, vy, vz = c[1] - a[1], c[2] - a[2], c[3] - a[3]
    local nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
    -- Seen from the camera, a b c turn anticlockwise when their normal points at it
    local towardCamera = nx * (cx - a[1]) + ny * (cy - a[2]) + nz * (cz - a[3]) > 0.0
    if faces == 'both' or (faces == 'front') == towardCamera then
        drawTri(a[1], a[2], a[3], b[1], b[2], b[3], c[1], c[2], c[3],
            a[4], a[4], a[4], 255, b[4], b[4], b[4], 255, c[4], c[4], c[4], 255,
            dict, tex, a[5], a[6], UV_W, b[5], b[6], UV_W, c[5], c[6], UV_W)
    end
    if faces == 'both' or (faces == 'front') ~= towardCamera then
        drawTri(a[1], a[2], a[3], c[1], c[2], c[3], b[1], b[2], b[3],
            a[4], a[4], a[4], 255, c[4], c[4], c[4], 255, b[4], b[4], b[4], 255,
            dict, tex, a[5], a[6], UV_W, c[5], c[6], UV_W, b[5], b[6], UV_W)
    end
end

-- Corner tables, reused frame to frame (a drawn rope makes no garbage)
local corners = {}
local function corner(k)
    local c = corners[k]
    if not c then c = {}; corners[k] = c end
    return c
end
local function setCorner(c, x, y, z, shade, u, v)
    c[1], c[2], c[3], c[4], c[5], c[6] = x, y, z, shade, u, v
    return c
end

--- A strip along `points` turned to face the camera; `round`: with a centre line, shaded round.
local function strip(points, cx, cy, cz, r, light, round, faces, dict, tex, lays)
    local n = #points
    local s = 0.0
    local lastSx, lastSy, lastSz = 1.0, 0.0, 0.0
    local edge = (round and 0.55 or 0.85) * light * 255.0
    local mid = light * 255.0
    local prev = 0
    for i = 1, n do
        local p = points[i]
        local a, b = points[i > 1 and i - 1 or 1], points[i < n and i + 1 or n]
        local tx, ty, tz = b.x - a.x, b.y - a.y, b.z - a.z
        local ox, oy, oz = cx - p.x, cy - p.y, cz - p.z
        -- Across the rope, square to the way to the camera
        local sx, sy, sz = ty * oz - tz * oy, tz * ox - tx * oz, tx * oy - ty * ox
        local sl = math.sqrt(sx * sx + sy * sy + sz * sz)
        if sl > 1e-9 then
            sx, sy, sz = sx / sl, sy / sl, sz / sl
            lastSx, lastSy, lastSz = sx, sy, sz
        else
            sx, sy, sz = lastSx, lastSy, lastSz
        end
        if i > 1 then s = s + #(p - points[i - 1]) end
        local v = s * lays
        local base = i % 2 == 0 and 0 or 3
        local L = setCorner(corner(base + 1), p.x + sx * r, p.y + sy * r, p.z + sz * r, edge, 0.25, v)
        local C = setCorner(corner(base + 2), p.x, p.y, p.z, mid, 0.5, v)
        local R = setCorner(corner(base + 3), p.x - sx * r, p.y - sy * r, p.z - sz * r, edge, 0.75, v)
        if i > 1 then
            local pb = prev
            local L0, C0, R0 = corners[pb + 1], corners[pb + 2], corners[pb + 3]
            if round then
                tri(L0, C0, C, faces, cx, cy, cz, dict, tex)
                tri(L0, C, L, faces, cx, cy, cz, dict, tex)
                tri(C0, R0, R, faces, cx, cy, cz, dict, tex)
                tri(C0, R, C, faces, cx, cy, cz, dict, tex)
            else
                tri(L0, R0, R, faces, cx, cy, cz, dict, tex)
                tri(L0, R, L, faces, cx, cy, cz, dict, tex)
            end
        end
        prev = base
    end
end

--- A tube corner's light: facing the camera, and a little from the sky above.
local function tubeShade(q, cx, cy, cz, light)
    local ox, oy, oz = cx - q[1], cy - q[2], cz - q[3]
    local ol = math.sqrt(ox * ox + oy * oy + oz * oz)
    local face = ol > 1e-6 and (q[4] * ox + q[5] * oy + q[6] * oz) / ol or 1.0
    local k = 0.45 + 0.45 * math.max(0.0, face) + 0.15 * q[6]
    return math.max(0.0, math.min(1.2, k)) * light * 255.0
end

--- A tube of `sides` along `points`: a frame carried along the rope (no twist), only the sides facing the camera drawn.
local ring = { {}, {} }   -- the two rings in use: [k][j] = { x, y, z, nx, ny, nz }
local function tube(points, cx, cy, cz, r, light, sides, faces, dict, tex, lays)
    local n = #points
    local s = 0.0
    local rx, ry, rz = nil, nil, nil
    for i = 1, n do
        local p = points[i]
        local a, b = points[i > 1 and i - 1 or 1], points[i < n and i + 1 or n]
        local tx, ty, tz = b.x - a.x, b.y - a.y, b.z - a.z
        local tl = math.sqrt(tx * tx + ty * ty + tz * tz)
        if tl < 1e-9 then tx, ty, tz, tl = 0.0, 1.0, 0.0, 1.0 end
        tx, ty, tz = tx / tl, ty / tl, tz / tl
        if not rx then
            -- First: across the rope and level (or along X for a rope hanging straight down)
            rx, ry, rz = ty, -tx, 0.0
            if rx * rx + ry * ry < 1e-8 then rx, ry, rz = 1.0, 0.0, 0.0 end
        end
        -- Carried on: what the last "right" has along the new way taken out
        local d = rx * tx + ry * ty + rz * tz
        rx, ry, rz = rx - tx * d, ry - ty * d, rz - tz * d
        local rl = math.sqrt(rx * rx + ry * ry + rz * rz)
        rx, ry, rz = rx / rl, ry / rl, rz / rl
        local upx, upy, upz = ty * rz - tz * ry, tz * rx - tx * rz, tx * ry - ty * rx
        if i > 1 then s = s + #(p - points[i - 1]) end
        local cur = ring[i % 2 + 1]
        for j = 0, sides - 1 do
            local ang = j / sides * 2.0 * math.pi
            local c, sn = math.cos(ang), math.sin(ang)
            local nx, ny, nz = rx * c + upx * sn, ry * c + upy * sn, rz * c + upz * sn
            local q = cur[j] or {}
            cur[j] = q
            q[1], q[2], q[3], q[4], q[5], q[6] = p.x + nx * r, p.y + ny * r, p.z + nz * r, nx, ny, nz
        end
        cur.v = s * lays
        if i > 1 then
            local old = ring[(i - 1) % 2 + 1]
            for j = 0, sides - 1 do
                local j2 = (j + 1) % sides
                local A0, A1, B0, B1 = old[j], old[j2], cur[j], cur[j2]
                -- Facing the camera: the side's middle normal against the way to the camera
                local mx, my, mz = (A0[4] + A1[4]) * 0.5, (A0[5] + A1[5]) * 0.5, (A0[6] + A1[6]) * 0.5
                if mx * (cx - A0[1]) + my * (cy - A0[2]) + mz * (cz - A0[3]) > 0.0 then
                    local u0, u1 = j / sides, (j + 1) / sides
                    local a0 = setCorner(corner(1), A0[1], A0[2], A0[3], tubeShade(A0, cx, cy, cz, light), u0, old.v)
                    local a1 = setCorner(corner(2), A1[1], A1[2], A1[3], tubeShade(A1, cx, cy, cz, light), u1, old.v)
                    local b1 = setCorner(corner(3), B1[1], B1[2], B1[3], tubeShade(B1, cx, cy, cz, light), u1, cur.v)
                    local b0 = setCorner(corner(4), B0[1], B0[2], B0[3], tubeShade(B0, cx, cy, cz, light), u0, cur.v)
                    tri(a0, a1, b1, faces, cx, cy, cz, dict, tex)
                    tri(a0, b1, b0, faces, cx, cy, cz, dict, tex)
                end
            end
        end
    end
end

--- The camera this frame, for the drawn ropes.
local function camera()
    local c = GetFinalRenderedCamCoord()
    return c.x, c.y, c.z
end

--- Is a drawn rope near enough the camera to draw?
local function inView(rope, cx, cy, cz)
    local far = tonumber(Config.Visuals.PolyDistance) or 60.0
    local nodes = rope.nodes
    local n = #nodes
    for _, k in ipairs({ 1, math.ceil(n / 2), n }) do
        local p = nodes[k].position
        local dx, dy, dz = p.x - cx, p.y - cy, p.z - cz
        if dx * dx + dy * dy + dz * dz <= far * far then return true end
    end
    return false
end

--- Draw one rope from triangles along `points`, this frame.
function Rope.Mesh.DrawPoly(rope, points)
    local v = Config.Visuals
    local cx, cy, cz = camera()
    if not inView(rope, cx, cy, cz) then return 0 end
    local r = tonumber(v.PolyRadius) or 0.0175
    local sides = math.max(1, math.min(16, math.floor(tonumber(v.PolySides) or 2)))
    local faces = v.PolyFaces or 'both'
    local light = daylight() * (tonumber(v.PolyBrightness) or 1.0)
    local dict, tex = v.PolyTextureDict or 'whip_rope_seg', v.PolyTexture or 'whip_rope_seg_d'
    local lays = tonumber(v.PolyLaysPerMetre) or 8.0
    if sides <= 2 then
        strip(points, cx, cy, cz, r, light, sides == 2, faces, dict, tex, lays)
    else
        tube(points, cx, cy, cz, r, light, sides, faces, dict, tex, lays)
    end
    return 1
end

--- Every rope drawn from triangles, this frame (client/main.lua, every frame: asleep and at rest too).
function Rope.Mesh.DrawPolyRopes(ropes)
    for _, rope in pairs(ropes) do
        if rope.lookStyle == 'poly' and rope.lookReady then
            Rope.Mesh.DrawPoly(rope, Rope.RopePoints(rope))
        end
    end
end

--- Is any rope drawn from triangles near the camera? Then the loop runs every frame, so it never flickers out.
function Rope.Mesh.PolyInView(ropes)
    local cx, cy, cz
    for _, rope in pairs(ropes) do
        if rope.lookStyle == 'poly' and rope.lookReady then
            if not cx then cx, cy, cz = camera() end
            if inView(rope, cx, cy, cz) then return true end
        end
    end
    return false
end
