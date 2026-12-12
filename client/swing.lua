--[[
    Swinging on a rope you hang off (Config.PlayerHang.Swing). Holding sprint, the move keys push where you hang the
    way they point from the camera (forward, back, left, right), so the rope swings like a pendulum; let go of the keys
    and it swings on and settles by itself. The swinger's game reads the keys and tells the server the way every
    Swing.SendMs while it changes or goes on (whip_rope:hangSwing); the server checks it and tells every other game
    (whip_rope:hangSwung), which pushes its own copy of the rope the same way. Each game steps its own rope, so the
    swings match closely, not to the centimetre.
]]

Rope.Swing = {}
local S = Rope.Swing

local SPRINT = 21                              -- held: the move keys swing instead of climbing
local FORWARD, BACK, LEFT, RIGHT = 32, 33, 34, 35
local QUANT = 0.1                              -- a way is sent rounded to this, so a camera drifting sends nothing
local HEARD_SENDS = 3                          -- someone else's swing stops this many sends after their last word

local function cfg() return Config.PlayerHang.Swing or {} end

function S.Enabled() return cfg().Enabled ~= false end

local function quant(v) return math.floor(v / QUANT + 0.5) * QUANT end

--- The way this player's keys swing (world x, y, at most 1 long), or 0, 0: sprint held and a move key down.
function S.Keys()
    if not IsDisabledControlPressed(0, SPRINT) and not IsControlPressed(0, SPRINT) then return 0.0, 0.0 end
    local f = (IsDisabledControlPressed(0, FORWARD) and 1 or 0) - (IsDisabledControlPressed(0, BACK) and 1 or 0)
    local r = (IsDisabledControlPressed(0, RIGHT) and 1 or 0) - (IsDisabledControlPressed(0, LEFT) and 1 or 0)
    if f == 0 and r == 0 then return 0.0, 0.0 end
    local h = math.rad(GetGameplayCamRot(2).z)
    -- forward is where the camera looks, right a quarter turn clockwise of it
    local x = f * -math.sin(h) + r * math.cos(h)
    local y = f * math.cos(h) + r * math.sin(h)
    local len = math.sqrt(x * x + y * y)
    return x / len, y / len
end

--- Is this player holding sprint to swing (their move keys are then the swing's, not the climb's)?
function S.Held()
    return S.Enabled() and (IsDisabledControlPressed(0, SPRINT) or IsControlPressed(0, SPRINT))
end

--- Is someone's hang being swung now?
function S.Active(hangData)
    return hangData.swingX ~= nil
end

--- The server says `serverId` swings this way (0, 0: they stopped). Our own word back is ignored: our keys lead.
function S.Heard(serverId, hangData, x, y)
    if serverId == Rope.MyServerId() then return end
    if x == 0.0 and y == 0.0 then
        hangData.swingX, hangData.swingY, hangData.swingUntil = nil, nil, nil
    else
        hangData.swingX, hangData.swingY = x, y
        hangData.swingUntil = GetGameTimer() + (cfg().SendMs or 150) * HEARD_SENDS
    end
end

--- Every frame, for each hang on a rope drawn here: ours from the keys (the server told as it changes, and every
--- SendMs while it goes on), anyone else's ended once the server has gone quiet about it.
function S.Update(serverId, hangData, rope)
    local now = GetGameTimer()
    if serverId ~= Rope.MyServerId() then
        if hangData.swingUntil and now >= hangData.swingUntil then
            hangData.swingX, hangData.swingY, hangData.swingUntil = nil, nil, nil
        end
        return
    end
    local x, y = 0.0, 0.0
    if S.Enabled() and not (rope.opts and (rope.opts.locked or rope.opts.noHang)) and not IsEntityDead(PlayerPedId()) then
        x, y = S.Keys()
    end
    x, y = quant(x), quant(y)
    local swinging = x ~= 0.0 or y ~= 0.0
    hangData.swingX, hangData.swingY = swinging and x or nil, swinging and y or nil
    local sentX, sentY = hangData.swingSentX or 0.0, hangData.swingSentY or 0.0
    local changed = x ~= sentX or y ~= sentY
    if changed or (swinging and now - (hangData.swingSentAt or 0) >= (cfg().SendMs or 150)) then
        hangData.swingSentX, hangData.swingSentY, hangData.swingSentAt = x, y, now
        TriggerServerEvent('whip_rope:hangSwing', rope.serverRopeId, x, y)
    end
end

--- Before a step: every swinging hang on `rope` pushes the node they hang from (shared between the two either side
--- of `at`) the way they swing, Push m/s² a second, while where they hang goes slower than MaxSpeed. The push is a
--- move of the node, which the step turns into speed.
function S.Push(rope, dt)
    if not S.Enabled() or not dt or dt <= 0.0 then return end
    local id = rope.serverRopeId
    if not id or next(Rope.HangingPlayers) == nil then return end
    local push = (tonumber(cfg().Push) or 3.0) * dt * dt
    local most = tonumber(cfg().MaxSpeed) or 3.5
    for _, h in pairs(Rope.HangingPlayers) do
        if h.serverRopeId == id and h.swingX and (h.sway or 0.0) < most then
            local at = h.at or h.nodeIndex
            local i = math.floor(at)
            local far = at - i
            local d = vector3(h.swingX * push, h.swingY * push, 0.0)
            local a, b = rope.nodes[i], rope.nodes[i + 1]
            if a and not a.pinned then a.position = a.position + d * (1.0 - far) end
            if b and far > 0.0 and not b.pinned then b.position = b.position + d * far end
        end
    end
end

--- Our hang ended: the swing with it (the server hears of the hang's end, and tells the others).
function S.Ended(hangData)
    hangData.swingX, hangData.swingY, hangData.swingUntil = nil, nil, nil
    hangData.swingSentX, hangData.swingSentY, hangData.swingSentAt = nil, nil, nil
end
