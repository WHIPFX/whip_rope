--[[
    Climbing a rope you hang off (Config.PlayerHang.Climb). A hang is at `at`, a place along the rope in nodes (2.5:
    halfway between nodes 2 and 3), from node 2 to the last but one; forward moves it up the rope and back moves it
    down. The climber's game moves it and tells the server every Climb.SendMs (whip_rope:hangMove); the server checks
    it and tells every other game (whip_rope:hangMoved), which eases its own toward it. The node nearest `at` takes
    their weight, so the rope is only weighed anew when that changes. The body's side is in client/visuals.lua.
]]

Rope.Climb = {}
local C = Rope.Climb

local FORWARD, BACK = 32, 33   -- controls: move up only, move down only (blocked while hanging, so read disabled)
local LEVEL = 0.15             -- a stretch rising less than this a metre is level: up is the way you look
-- A link squeezed shorter than this share of its length is climbed as if this long, so a climb is never more nodes a
-- second than the server allows (server/main.lua)
local SHORT = 0.75
local ARRIVED = 0.001          -- nodes: someone eased this near where the server has them is there
-- Someone else's climb is eased to where the server last had them over this many sends' time: at the pace they
-- climb, a little behind them, and a late message does not stop it short
local EASE_SENDS = 1.5
local EASE_LEAST = 0.25        -- the share of the fastest climb an easing hang never goes slower than
-- A climb's pace (hangData.pace, what its body's loop is played at) follows its speed at this rate a second: a frame
-- that went nowhere (a hitch, someone else's climb between two messages) never stops the loop and starts it again
local PACE_EASE = 8.0
local LEAN_SPAN = 0.6          -- m up the rope from their hands: the line a leaning body hangs along

local driven = 0               -- the ClimbRope export's: 1 up, -1 down, 0 the player's own keys
local FULL = 100.0             -- a full stamina bar
local stamina = FULL           -- this player's (Climb.Stamina), not sent anywhere
local offSince = nil           -- when this player last left a rope (it fills again from then)

local function cfg() return Config.PlayerHang.Climb or {} end

function C.Enabled() return cfg().Enabled ~= false end

-- m/s along the rope: up, down
local function speeds()
    return tonumber(cfg().UpSpeed) or 0.6, tonumber(cfg().DownSpeed) or 1.2
end

local function staminaCfg()
    local st = cfg().Stamina
    return type(st) == 'table' and st or nil
end

--- This player's stamina for climbing (0 .. 100), filled for the time they have been off a rope; nil when climbing
--- never tires.
function C.Stamina()
    local st = staminaCfg()
    if not st then return nil end
    if offSince and not Rope.IsPlayerHanging() then
        local now = GetGameTimer()
        stamina = math.min(FULL, stamina + (tonumber(st.Regen) or 10.0) * (now - offSince) / 1000.0)
        offSince = now
    end
    return stamina
end

--- `at` kept to where a rope can be hung from: node 2 to the last but one.
function C.Clamp(rope, at)
    return math.min(math.max(at, 2), #rope.nodes - 1)
end

--- `at` moved `metres` along the rope, `way` 1 towards the tail or -1 towards the origin: link by link, each as long
--- as it is now, and never past the last node before an end.
function C.Advance(rope, at, way, metres)
    local nodes = rope.nodes
    local first, last = 2, #nodes - 1
    local short = Rope.LinkLength(rope) * SHORT
    while metres > 0.0 do
        if (way > 0 and at >= last) or (way < 0 and at <= first) then break end
        -- The link it is on, and how much of it is left that way
        local i = way > 0 and math.floor(at) or math.ceil(at) - 1
        local len = math.max(#(nodes[i + 1].position - nodes[i].position), short)
        local reach = (way > 0 and i + 1 - at or at - i) * len
        if metres < reach then return at + way * metres / len end
        at, metres = way > 0 and i + 1 or i, metres - reach
    end
    return math.min(math.max(at, first), last)
end

--- The way along the rope a climb goes from `at` (1 towards the tail, -1 towards the origin): `want` 1 up, -1 down.
--- Up is the way whose next node is the higher, read either side of the node nearest `at` (their weight makes a dip
--- there); on a level stretch, the way `looking` (a heading, degrees) points along it.
function C.Way(rope, at, want, looking)
    local i = math.floor(at + 0.5)
    local a, b = rope.nodes[i - 1], rope.nodes[i + 1]
    if not a or not b then return 0 end
    local along = b.position - a.position
    local run = #along
    if run > 0.001 and math.abs(along.z) >= run * LEVEL then return (along.z > 0 and 1 or -1) * want end
    local h = math.rad(looking or 0.0)
    return ((along.x * -math.sin(h) + along.y * math.cos(h)) >= 0.0 and 1 or -1) * want
end

--- The heading (degrees) of someone at `from` turned to face `point` on the rope; `fallback` right under or over it.
function C.Facing(from, point, fallback)
    local dx, dy = point.x - from.x, point.y - from.y
    if dx * dx + dy * dy < 0.01 then return fallback end
    return math.deg(math.atan(-dx, dy)) % 360.0
end

--- A hang put at `at`. The node nearest it takes their weight; the one that had it is an ordinary node again, unless
--- someone else hangs there. true when the node changed (the rope is weighed anew only then).
function C.SetAt(rope, hangData, at)
    hangData.at = at
    local index, old = math.floor(at + 0.5), hangData.nodeIndex
    if index == old then return false end
    hangData.nodeIndex = index
    local shared = false
    for _, other in pairs(Rope.HangingPlayers) do
        if other ~= hangData and other.serverRopeId == hangData.serverRopeId and other.nodeIndex == old then
            shared = true
            break
        end
    end
    if not shared then Rope.ResetNodeMass(rope.nodes[old]) end
    Rope.SetHangingNodeMass(rope.nodes[index])
    return true
end

--- The server says where `serverId` is on the rope (whip_rope:hangMoved). Someone else: their hang here is eased
--- toward it (C.Update). Ourselves: the server refused our climb, and this is where it has us.
function C.Heard(serverId, hangData, rope, at)
    at = C.Clamp(rope, at)
    if serverId == Rope.MyServerId() then
        Rope.Util.DebugPrint('[climb]', serverId, ('the server refused our climb to %.2f: it has us at %.2f')
            :format(hangData.at or hangData.nodeIndex, at))
        C.SetAt(rope, hangData, at)
        hangData.sent, hangData.target = at, nil
    else
        hangData.target = at
        -- nodes a second
        hangData.easeRate = math.abs(at - hangData.at) / ((cfg().SendMs or 200) * EASE_SENDS / 1000.0)
    end
end

--- Our own climb this frame: the keys (or ClimbRope) to a way along the rope, `at` moved, the server told. Answers
--- how far it went (m).
local function climbOurs(hangData, rope, dt, now)
    if hangData.sent == nil then hangData.sent = hangData.at end
    local want = driven
    if want == 0 then
        want = (IsDisabledControlPressed(0, FORWARD) and 1 or 0) - (IsDisabledControlPressed(0, BACK) and 1 or 0)
        -- A key down as they took hold (walking up to the rope) climbs once it is let go and pressed again
        if want == 0 then hangData.keysFree = true elseif not hangData.keysFree then want = 0 end
    end
    if not C.Enabled() or (rope.opts and (rope.opts.locked or rope.opts.noHang)) or IsEntityDead(PlayerPedId()) then
        want = 0
    end
    -- Sprint held: the move keys swing (client/swing.lua)
    if driven == 0 and Rope.Swing.Held() then want = 0 end
    -- The way is chosen as the key goes down and kept while it is held: a rope swinging under them never turns a
    -- climb round
    if want ~= hangData.want then
        hangData.want = want
        hangData.way = want ~= 0 and C.Way(rope, hangData.at, want, GetGameplayCamRot(2).z) or 0
    end

    -- Tired out: only down
    local st = staminaCfg()
    if st and want > 0 and (C.Stamina() or FULL) <= 0.0 then
        if not hangData.tiredSaid then
            hangData.tiredSaid = true
            Rope.Util.Notify('Too tired to climb up', 'error')
        end
        want = 0
    end

    local moved = 0.0
    if want ~= 0 and hangData.way ~= 0 then
        local up, down = speeds()
        local step = (want > 0 and up or down) * dt
        local to = C.Advance(rope, hangData.at, hangData.way, step)
        if to ~= hangData.at then
            C.SetAt(rope, hangData, to)
            moved = step
            if st then
                local cost = want > 0 and (tonumber(st.UpCost) or 1.4) or (tonumber(st.DownCost) or 0.5)
                stamina = math.max(0.0, stamina - cost * step)
                if stamina > 0.0 then hangData.tiredSaid = nil end
            end
        end
    end
    -- The server is told every SendMs while it moves, and once more where it stops
    if hangData.at ~= hangData.sent and (moved == 0.0 or now - (hangData.sentAt or 0) >= (cfg().SendMs or 200)) then
        hangData.sent, hangData.sentAt = hangData.at, now
        TriggerServerEvent('whip_rope:hangMove', rope.serverRopeId, hangData.at)
    end
    return moved
end

--- Someone else's climb this frame: `at` eased toward where the server last had them at the pace C.Heard worked
--- out, never faster than the fastest climb. Answers how far it went (m).
local function climbTheirs(hangData, rope, dt)
    local target = hangData.target
    if not target then return 0.0 end
    local gap = target - hangData.at
    local way = gap > 0 and 1 or -1
    gap = math.abs(gap)
    if gap <= ARRIVED then
        C.SetAt(rope, hangData, target)
        hangData.target = nil
        return 0.0
    end
    local up, down = speeds()
    local most = math.max(up, down) * dt
    local reach = math.abs(C.Advance(rope, hangData.at, way, most) - hangData.at)   -- nodes, at the fastest climb
    if reach <= 0.0 then return 0.0 end
    local step = math.min(math.max((hangData.easeRate or 0.0) * dt, reach * EASE_LEAST), gap, reach)
    C.SetAt(rope, hangData, hangData.at + way * step)
    return most * step / reach
end

--- Every frame, for each hang on a rope drawn here: its climb (ours from the keys, anyone else's from what the
--- server said), how fast it goes (hangData.speed, m/s; hangData.pace, the same eased) and whether its body climbs
--- (hangData.climbing: from its first move until it has been still Climb.SettleMs).
function C.Update(serverId, hangData, rope)
    hangData.at = hangData.at or hangData.nodeIndex
    local now, dt = GetGameTimer(), math.min(math.max(GetFrameTime(), 0.0), 0.25)
    local ours = serverId == Rope.MyServerId()
    local moved
    local wasAt = hangData.at
    if ours then moved = climbOurs(hangData, rope, dt, now) else moved = climbTheirs(hangData, rope, dt) end
    hangData.speed = dt > 0.0 and moved / dt or 0.0
    -- Up or down the rope (hangData.dir: 1 up, -1 down; kept while still), for the loop's way (client/visuals.lua)
    if hangData.at ~= wasAt then
        local a, b = Rope.HangPoint(rope, { at = wasAt }), Rope.HangPoint(rope, hangData)
        if a and b then hangData.dir = b.z >= a.z and 1 or -1 end
    end
    local pace = hangData.pace or 0.0
    hangData.pace = pace + (hangData.speed - pace) * math.min(dt * PACE_EASE, 1.0)
    -- How fast where they hang moves (the rope swaying, an end pulled), eased: a still climber's balance
    local point = Rope.HangPoint(rope, hangData)
    if point and hangData.lastPoint and dt > 0.0 then
        local v = #(point - hangData.lastPoint) / dt
        local sway = hangData.sway or 0.0
        hangData.sway = sway + (v - sway) * math.min(dt * PACE_EASE, 1.0)
    end
    hangData.lastPoint = point
    if hangData.climbing then C.Lean(rope, hangData, dt) else hangData.lean = nil end
    -- Swinging is done in the climbing pose, and keeps it however fast the rope goes (client/swing.lua)
    local swinging = Rope.Swing.Active(hangData)
    if swinging and not hangData.climbing and C.Enabled() then
        hangData.climbing = true
        if ours then TriggerEvent('whip_rope:climbing', true) end
    end
    if swinging then hangData.movedAt, hangData.swayFrom = now, nil end
    if moved > 0.0 then
        hangData.movedAt = now
        hangData.swayFrom = nil
        if not hangData.climbing then
            hangData.climbing = true
            if ours then TriggerEvent('whip_rope:climbing', true) end
        end
    elseif hangData.climbing and now - (hangData.movedAt or now) >= (cfg().SettleMs or 1000) then
        local off = true
        if cfg().HoldPose ~= false then
            -- Held, until the rope sways under them long enough
            local sway = cfg().Sway
            if sway ~= false and (hangData.sway or 0.0) >= (tonumber(sway) or 1.2) then
                hangData.swayFrom = hangData.swayFrom or now
            else
                hangData.swayFrom = nil
            end
            off = hangData.swayFrom ~= nil and now - hangData.swayFrom >= (tonumber(cfg().SwayMs) or 300)
        end
        if off then
            hangData.climbing, hangData.swayFrom = false, nil
            if ours then TriggerEvent('whip_rope:climbing', false) end
        end
    end
end

local function leanCfg()
    local l = cfg().Lean
    return type(l) == 'table' and l or nil
end

--- The way up the rope from where `hangData` hangs (a unit vector): toward the point LEAN_SPAN up it, the line a
--- body in the pose hangs along. nil with no such line.
function C.LeanTarget(rope, hangData)
    local at = hangData.at or hangData.nodeIndex
    local way = C.Way(rope, at, 1, hangData.heading or 0.0)
    if way == 0 then return nil end
    local a = Rope.HangPoint(rope, { at = at })
    local b = Rope.HangPoint(rope, { at = C.Advance(rope, at, way, LEAN_SPAN) })
    if not a or not b then return nil end
    local d = b - a
    local len = #d
    if len < 0.05 then return nil end
    return d / len
end

--- hangData.lean eased toward C.LeanTarget over Lean.LagS: the body's tilt, a little behind the rope.
function C.Lean(rope, hangData, dt)
    local l = leanCfg()
    if not l then hangData.lean = nil return end
    local target = C.LeanTarget(rope, hangData) or vector3(0.0, 0.0, 1.0)
    local lean = hangData.lean or target
    local lag = tonumber(l.LagS) or 0.15
    local u = lag > 0.0 and math.min(dt / lag, 1.0) or 1.0
    lean = lean + (target - lean) * u
    local len = #lean
    hangData.lean = len > 1e-6 and lean / len or target
end

--- The pitch and roll (degrees, rotation order 2) that stand a body facing `heading` along `lean` (a unit vector),
--- each kept within Lean.MaxDeg, and never toward a wall in `walls` ({ front, back, left, right } true: one there).
--- 0, 0 with no lean.
function C.LeanAngles(lean, heading, walls)
    local l = leanCfg()
    if not l or not lean then return 0.0, 0.0 end
    local most = tonumber(l.MaxDeg) or 50.0
    local h = math.rad(heading or 0.0)
    local fwd = lean.x * -math.sin(h) + lean.y * math.cos(h)
    local side = lean.x * math.cos(h) + lean.y * math.sin(h)
    local up = math.max(lean.z, 0.05)
    local function keep(a) return math.max(-most, math.min(most, a)) end
    local pitch, roll = keep(-math.deg(math.atan(fwd, up))), keep(math.deg(math.atan(side, up)))
    if walls then
        -- pitch below 0 leans the top forward; roll above 0 to its right
        if (pitch < 0.0 and walls.front) or (pitch > 0.0 and walls.back) then pitch = 0.0 end
        if (roll > 0.0 and walls.right) or (roll < 0.0 and walls.left) then roll = 0.0 end
    end
    return pitch, roll
end

local LEAN_WALL = 0.9    -- m from the hands: a wall this near is never leaned into
local LEAN_LOOK_MS = 250 -- how often the walls about a climber are looked for

--- The walls about a body hanging at `point` facing `heading` (C.LeanAngles' `walls`), looked for every
--- LEAN_LOOK_MS into `cache`.
function C.LeanWalls(cache, point, heading)
    local now = GetGameTimer()
    if cache.wallsAt and now - cache.wallsAt < LEAN_LOOK_MS then return cache.walls end
    local h = math.rad(heading or 0.0)
    local fx, fy, rx, ry = -math.sin(h), math.cos(h), math.cos(h), math.sin(h)
    local function wall(dx, dy)
        for _, down in ipairs({ 0.1, 0.6 }) do   -- at the hands, and the chest
            local z = point.z - down
            if Rope.SyncProbe(point.x, point.y, z, point.x + dx * LEAN_WALL, point.y + dy * LEAN_WALL, z, 1, 0) then
                return true
            end
        end
        return false
    end
    cache.walls = { front = wall(fx, fy), back = wall(-fx, -fy), right = wall(rx, ry), left = wall(-rx, -ry) }
    cache.wallsAt = now
    return cache.walls
end

--- A hang that starts in the climbing pose (HangOnRope's `steady`: taken hold of calmly, not jumped at): its body
--- climbs from the first frame, as if it had just stopped climbing.
function C.Steady(hangData)
    if not C.Enabled() then return end
    hangData.climbing = true
    hangData.movedAt = GetGameTimer()
end

--- Our hang ended: ClimbRope's hold with it, and a climb under way is over.
function C.Ended(hangData)
    driven = 0
    C.Stamina()
    offSince = GetGameTimer()
    if hangData.climbing then
        hangData.climbing = false
        TriggerEvent('whip_rope:climbing', false)
    end
end

--- Climb for this game's player without their keys (the ClimbRope export): `dir` 1 up, -1 down, 0 their own keys
--- again. true, or false and why.
function C.Drive(dir)
    dir = tonumber(dir) or 0
    if not Rope.IsPlayerHanging() then return false, 'not hanging on a rope' end
    if dir ~= 0 and not C.Enabled() then return false, 'climbing is off' end
    driven = dir > 0 and 1 or (dir < 0 and -1 or 0)
    return true
end
