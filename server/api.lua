--[[
    whip_rope — ROPES FOR EVERY RESOURCE

    Exports for other resources: a rope between a hand, a car, a prop or a fixed point, its ends moved as they like.

      CreateRope(spec)              makes a rope: its id, or false and why. spec:
        origin, tail      ENDs (server/state.lua): { type = 'held', heldBy }, { type = 'fixed', pos },
                          { type = 'vehicle', netId, offset | edge = 'front' | 'back' },
                          { type = 'object', netId (0: a map prop), model, worldPos, offset, point, still?, mass? }
                          (mass: kg; left out, guessed from the prop's size)
        length = 3.0      metres (default Config.Rope.Length)
        link = 0.25       metres between nodes (default the item rope's); at most 64 nodes, longer links past that
        player = source   the player it is for: their game builds it first, and their nearness keeps it simulated
        kind = 'hose'     a tag of the resource's own
        locked = true     players can't grab, tie, put down, coil or hang off it; the resource moves it (SetRopeEnd)
        take = false      (unlocked) players can't pick its ends up or untie them; 'tail' or 'origin': only that end
        prompts = false   whip_rope puts up no prompts of its own on it (its ends, Hang): the resource offers its own
        hang = false      (unlocked) players can't hang off it
        look = { model, modelNoShadow, thickness }   its own pieces (docs/whip_rope_seg.txt), as model hashes
        attach = { { model, at, from, offset }, ... }   props riding on it, up to 8 (client/attach.lua): `model` (a
                          hash or a name) sits `at` metres along the rope from `from` ('origin', the default, or
                          'tail'), turned with the rope there (+Y along it toward the tail, X level, Z up) and moved
                          by `offset` ({ x, y, z } in that frame). Drawn in every look; a model a game does not have
                          is left out there.
        samples = 3       points drawn per gap between nodes along a smooth curve (default
                          Config.Visuals.SplineSamplesPerSegment): a rope seen up close, climbed or held, has no
                          straight pieces with corners between them; each costs a piece more per gap
        collide = { spacing = 1, vehicles = true, props = true }   world probing (default Config.WorldCollision)
                    + sweep = true, clear = 0.1, hangClear = 0.35: every node is kept out of the map along its whole
                      move (no tunnelling into walls, however fast it swings), `clear` m off the surface, and the
                      node a player hangs from `hangClear` m (their body)
        heldAt = { model, offset }   a held end sits at `offset` on the prop of `model` in that hand
        watch = { stretch = 0.35, holdMs = 250, broken = true }   raises ropeStretched and ropeEndBroken (below)
        maxStretch = 0.2  a hard length 20% past its own; left out, the rope is elastic
      SetRopeEnd(id, which, end)    moves end 'origin' | 'tail': true, or false and why
      SetRopeLength(id, length, seconds)   its length made `length` metres (0.5 to 100) over `seconds` (0 or left out:
                                    at once), as a winch takes a rope in or lets it out: true, or false and why. Its
                                    links grow or shrink; there are as many as it was made with
      SetRopeRules(id, rules)       { take?, hang?, stretch? } from now on (stretch false stops the watch): true, or
                                    false and why
      RemoveRope(id)                takes it away: true, or false and why
      GetRope(id)                   { kind, origin, tail, length }, or false and why

    A resource's rope stays when its player leaves, goes when the resource stops, and is never an item.

    Server events: whip_rope:ropeStretched (id, resource), whip_rope:ropeEndBroken (id, which, resource),
    whip_rope:ropeRemoved (id, resource, why) when whip_rope took it away itself (an admin's /clearropes).
    Client event (client/drag.lua): whip_rope:pulledFromHand (id, which, resource), the holder dragged off and let go,
    or died; a locked rope's end stays theirs till the resource moves it.

    Client exports (client/api.lua):
      GetRopeEndEntity(id, which)   the car or prop that end is tied to on this game, or false and why
      GetRopeTension(id), GetRopeState(id), GetRopeNode(id, index)   how hard it pulls, its state, where a node is
      HangOnRope(id, node?), LetGoOfRope(), GetHangState()   this player hangs off it, lets go, and their hang state
      ClimbRope(dir)                this player climbs the rope they hang off: 1 up, -1 down, 0 their own keys again
]]

local WHICH = { origin = true, tail = true }

local function vec(t)
    if type(t) ~= 'table' and type(t) ~= 'vector3' then return nil end
    local x, y, z = tonumber(t.x or t[1]), tonumber(t.y or t[2]), tonumber(t.z or t[3])
    if not (x and y and z) then return nil end
    return { x = x + 0.0, y = y + 0.0, z = z + 0.0 }
end

--- A resource's end made into one the games read, or nil and why.
local function endOf(e)
    if type(e) ~= 'table' then return nil, 'an end is a table: { type = ... }' end
    local t = e.type
    if t == 'held' then
        -- Someone online now (GetPlayerName throws outside 1-65535)
        local src = tonumber(e.heldBy)
        if not src or src < 1 or src > 65535 or not GetPlayerName(src) then
            return nil, 'a held end names heldBy (a player online now)'
        end
        return { type = 'held', heldBy = src }
    elseif t == 'fixed' then
        local pos = vec(e.pos)
        if not pos then return nil, 'a fixed end names pos' end
        -- tied: to the map there (players see "Untie the rope"), not put down
        return { type = 'fixed', pos = pos, tied = e.tied == true or nil }
    elseif t == 'vehicle' then
        local netId = tonumber(e.netId)
        if not netId or netId <= 0 then return nil, 'a vehicle end names netId' end
        if e.edge and e.edge ~= 'front' and e.edge ~= 'back' then return nil, "a vehicle end's edge is 'front' or 'back'" end
        return { type = 'vehicle', netId = netId, offset = vec(e.offset) or { x = 0.0, y = 0.0, z = 0.0 },
            edge = e.edge or nil }
    elseif t == 'object' then
        local netId = tonumber(e.netId) or 0
        local out = { type = 'object', netId = netId, offset = vec(e.offset) or { x = 0.0, y = 0.0, z = 0.0 } }
        local kg = tonumber(e.mass)
        if kg and kg > 0 then out.mass = math.min(kg, 100000.0) + 0.0 end
        if netId <= 0 then
            -- A map prop: by its model where it stands (every game has its own)
            out.model = tonumber(e.model)
            out.worldPos = vec(e.worldPos)
            if not out.model or not out.worldPos then return nil, 'a map prop end names model and worldPos' end
            out.point = vec(e.point) or out.worldPos
            out.still = e.still == true or nil
        end
        return out
    elseif t == 'free' then
        return { type = 'free' }
    end
    return nil, ('unknown end type "%s"'):format(tostring(t))
end

--- Where a rope is first laid out: its origin's point, else its tail's.
local function startOf(rope)
    for _, which in ipairs(Ropes.ENDS) do
        local e = rope[which]
        local p = e.point or e.pos or e.worldPos
        if p then return { x = p.x, y = p.y, z = p.z } end
        local at = Ropes.endPos(e)
        if at then return Ropes.wire(at) end
    end
    return nil
end

--- The most props a rope carries (`attach`): each is a prop on every game near it, moved with the rope.
local MAX_ATTACH = 8

--- How a resource's rope behaves, from its spec: only what the games read.
local function optsOf(spec)
    local o = {}
    o.locked = spec.locked == true or nil
    -- Unlocked: whether players may pick its ends up (or untie them) and hang off it
    -- take = 'tail' | 'origin': only that end may be picked up (noTake names the other); false: neither
    if spec.take == 'tail' then o.noTake = 'origin' elseif spec.take == 'origin' then o.noTake = 'tail'
    else o.noTake = spec.take == false or nil end
    o.noPrompts = spec.prompts == false or nil
    o.noHang = spec.hang == false or nil
    if type(spec.look) == 'table' then
        o.look = {
            model = tonumber(spec.look.model),
            modelNoShadow = tonumber(spec.look.modelNoShadow),
            thickness = tonumber(spec.look.thickness),
        }
    end
    local samples = tonumber(spec.samples)
    if samples then o.samples = math.max(1, math.min(math.floor(samples), 4)) end
    if type(spec.collide) == 'table' then
        local vehicles, props = spec.collide.vehicles, spec.collide.props
        if vehicles ~= nil then vehicles = vehicles == true end
        if props ~= nil then props = props == true end
        local clear, hangClear = tonumber(spec.collide.clear), tonumber(spec.collide.hangClear)
        o.collide = { spacing = math.max(1, math.floor(tonumber(spec.collide.spacing) or 2)), vehicles = vehicles,
                      props = props, sweep = spec.collide.sweep == true or nil,
                      clear = clear and math.max(0.0, math.min(clear, 1.0)) or nil,
                      hangClear = hangClear and math.max(0.0, math.min(hangClear, 1.0)) or nil }
    end
    if type(spec.heldAt) == 'table' and spec.heldAt.model then
        local m = spec.heldAt.model
        o.heldAt = { model = type(m) == 'number' and m or GetHashKey(tostring(m)), offset = vec(spec.heldAt.offset) or { x = 0.0, y = 0.0, z = 0.0 } }
    end
    if type(spec.watch) == 'table' then
        o.watch = {
            stretch = tonumber(spec.watch.stretch),
            holdMs = tonumber(spec.watch.holdMs) or 250,
            broken = spec.watch.broken == true or nil,
        }
    end
    local hard = tonumber(spec.maxStretch)
    if hard then o.maxStretch = math.max(0.0, math.min(2.0, hard)) end
    if type(spec.attach) == 'table' then
        local list = {}
        for i = 1, math.min(#spec.attach, MAX_ATTACH) do
            local a = spec.attach[i]
            local m = type(a) == 'table' and a.model or nil
            m = type(m) == 'number' and m or (type(m) == 'string' and m ~= '' and GetHashKey(m)) or nil
            local at = type(a) == 'table' and tonumber(a.at) or nil
            if m and at then
                list[#list + 1] = { model = m, at = math.max(0.0, math.min(100.0, at)) + 0.0,
                                    from = a.from == 'tail' and 'tail' or 'origin', offset = vec(a.offset) }
            end
        end
        if #list > 0 then o.attach = list end
    end
    return o
end

--- The most nodes a resource's rope has: past it the links get longer, printed once per resource.
local MAX_NODES = 64
local clampSaid = {}

--- A rope for `resource`: its id, or nil and why.
function Ropes.create(spec, resource)
    if type(spec) ~= 'table' then return nil, 'spec is a table' end
    local origin, why = endOf(spec.origin)
    if not origin then return nil, 'origin: ' .. why end
    local tail
    tail, why = endOf(spec.tail)
    if not tail then return nil, 'tail: ' .. why end

    local length = math.max(0.5, math.min(100.0, tonumber(spec.length) or Config.Rope.Length))
    local link = math.max(0.05, tonumber(spec.link) or Config.Rope.SegmentLength)
    local nodes = math.max(4, math.floor(length / link + 0.5) + 1)
    -- Every node costs every game near it each frame: MAX_NODES at most, with longer links
    if nodes > MAX_NODES then
        if not clampSaid[resource] then
            clampSaid[resource] = true
            print(('[whip_rope] %s asked for a rope of %d nodes (%.1f m at %.2f m links): made with %d, links of %.2f m'):format(
                tostring(resource), nodes, length, link, MAX_NODES, length / (MAX_NODES - 1)))
        end
        nodes = MAX_NODES
    end

    local rope = {
        owner = tonumber(spec.player) or 0, createdAt = os.time(),
        kind = type(spec.kind) == 'string' and spec.kind:sub(1, 32) or nil,
        nodes = nodes, link = length / (nodes - 1),
        origin = origin, tail = tail,
        byResource = resource,
        opts = optsOf(spec),
    }
    rope.originPosition = startOf(rope)
    if not rope.originPosition then return nil, 'neither end is anywhere yet' end
    -- A loose end lies where the rope is laid out (Ropes.loose: so it can be found)
    for _, which in ipairs(Ropes.ENDS) do
        if rope[which].type == 'free' and not rope[which].at then rope[which].at = rope.originPosition end
    end
    return Ropes.add(rope)
end

--- Move one end of `resource`'s rope.
function Ropes.setEnd(id, which, e, resource)
    local rope = Ropes.all[tonumber(id)]
    if not rope or rope.byResource ~= resource then return false, 'not your rope' end
    if not WHICH[which] then return false, "which is 'origin' or 'tail'" end
    local made, why = endOf(e)
    if not made then return false, why end
    -- Let go: loose where that end was (Ropes.loose)
    if made.type == 'free' then made = Ropes.loose(rope[which]) end
    rope[which] = made
    Ropes.sendEnds(rope, which == 'origin', which == 'tail')
    return true
end

local MOST_WIND_S = 60.0

--- `resource`'s rope made `length` metres long over `seconds`: every game takes its links in or out over that time,
--- and a game that sees it later builds it at the new length.
function Ropes.setLength(id, length, seconds, resource)
    local rope = Ropes.all[tonumber(id)]
    if not rope or rope.byResource ~= resource then return false, 'not your rope' end
    length = tonumber(length)
    if not length or length ~= length then return false, 'length is in metres' end
    length = math.max(0.5, math.min(100.0, length))
    local secs = math.max(0.0, math.min(MOST_WIND_S, tonumber(seconds) or 0.0))
    rope.link = length / (rope.nodes - 1)
    TriggerClientEvent('whip_rope:length', -1, rope.id, rope.link, secs)
    return true
end

--- `resource`'s rope's rules from now on: `rules` = { take?, hang?, stretch? }; a field left out stays, stretch false
--- stops the stretch watch.
function Ropes.setRules(id, rules, resource)
    local rope = Ropes.all[tonumber(id)]
    if not rope or rope.byResource ~= resource then return false, 'not your rope' end
    if type(rules) ~= 'table' then return false, 'rules is { take?, hang?, stretch? }' end
    local o = rope.opts or {}
    rope.opts = o
    if rules.take == 'tail' then o.noTake = 'origin'
    elseif rules.take == 'origin' then o.noTake = 'tail'
    elseif rules.take ~= nil then o.noTake = rules.take == false or nil end
    if rules.hang ~= nil then o.noHang = rules.hang == false or nil end
    if rules.stretch == false then
        if o.watch then o.watch.stretch = nil end
    elseif rules.stretch ~= nil then
        local s = tonumber(rules.stretch)
        if not s or s <= 0 then return false, 'stretch is how far past its length, 0.35 for 35%' end
        o.watch = o.watch or {}
        o.watch.stretch = math.min(s, 2.0)
        o.watch.holdMs = o.watch.holdMs or 250
    end
    TriggerClientEvent('whip_rope:opts', -1, rope.id, o)
    return true
end

--- Take `resource`'s rope away.
function Ropes.removeOwn(id, resource)
    local rope = Ropes.all[tonumber(id)]
    if not rope or rope.byResource ~= resource then return false, 'not your rope' end
    Ropes.remove(rope.id)
    return true
end

-- ============================================================================
-- THE EXPORTS
-- ============================================================================

exports('CreateRope', function(spec)
    local id, why = Ropes.create(spec, GetInvokingResource() or GetCurrentResourceName())
    if not id then return false, why end
    return id
end)

exports('SetRopeEnd', function(id, which, e)
    return Ropes.setEnd(id, which, e, GetInvokingResource() or GetCurrentResourceName())
end)

exports('SetRopeLength', function(id, length, seconds)
    return Ropes.setLength(id, length, seconds, GetInvokingResource() or GetCurrentResourceName())
end)

exports('RemoveRope', function(id)
    return Ropes.removeOwn(id, GetInvokingResource() or GetCurrentResourceName())
end)

exports('SetRopeRules', function(id, rules)
    return Ropes.setRules(id, rules, GetInvokingResource() or GetCurrentResourceName())
end)

exports('GetRope', function(id)
    local rope = Ropes.all[tonumber(id)]
    if not rope then return false, 'no such rope' end
    return { kind = rope.kind, origin = rope.origin, tail = rope.tail, length = Ropes.length(rope) }
end)

-- A resource stopping takes its ropes with it
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then return end
    local theirs = {}
    for id, rope in pairs(Ropes.all) do
        if rope.byResource == res then theirs[#theirs + 1] = id end
    end
    for _, id in ipairs(theirs) do Ropes.remove(id) end
end)

-- ============================================================================
-- THE NOTICES (from client/api.lua's watch, checked here)
-- ============================================================================

--- Pulled past `watch.stretch`: believed when its ends are its length plus 60% of that stretch apart (some of the
--- stretch is slack taken up) and the sender is near it.
local function onStretched(source, _, ropeId)
    local rope = Ropes.all[ropeId]
    local w = rope and rope.opts and rope.opts.watch
    if not w or not w.stretch then return end
    local a, b = Ropes.endPos(rope.origin), Ropes.endPos(rope.tail)
    if not a or not b then return end
    if #(a - b) < Ropes.length(rope) * (1.0 + w.stretch * 0.6) then return end
    if not Ropes.near(source, rope) then return end
    TriggerEvent('whip_rope:ropeStretched', rope.id, rope.byResource)
    Ropes.changed('stretched', rope, source)
end

-- Explosions seen lately (OneSync's explosionEvent): { { x, y, z, at }, ... }
local BLAST_REACH = 15.0     -- m from the prop
local BLAST_KEEP_MS = 10000
local blasts = {}

AddEventHandler('explosionEvent', function(_, ev)
    if type(ev) ~= 'table' then return end
    local x, y, z = tonumber(ev.posX), tonumber(ev.posY), tonumber(ev.posZ)
    if not (x and y and z) then return end
    local now = GetGameTimer()
    for i = #blasts, 1, -1 do
        if now - blasts[i].at > BLAST_KEEP_MS then table.remove(blasts, i) end
    end
    blasts[#blasts + 1] = { x = x, y = y, z = z, at = now }
end)

local function blastNear(p)
    local now = GetGameTimer()
    for _, b in ipairs(blasts) do
        if now - b.at <= BLAST_KEEP_MS and #(vector3(b.x, b.y, b.z) - p) <= BLAST_REACH then return true end
    end
    return false
end

--- A game says a map prop an end is tied to was blown up: believed only with an explosion seen near it.
local function onEndBroken(source, _, ropeId, which)
    local rope = Ropes.all[ropeId]
    local w = rope and rope.opts and rope.opts.watch
    if not w or not w.broken or not WHICH[which] then return end
    local e = rope[which]
    local at = e.type == 'object' and Ropes.endPos(e)
    if not at or not blastNear(at) then return end
    if not Ropes.near(source, rope) then return end
    TriggerEvent('whip_rope:ropeEndBroken', rope.id, which, rope.byResource)
end

Whip.register(function()
    exports.whip_core:SecureEvent('whip_rope:stretched', {
        rateLimit = 500, burst = 2, params = { { 'ropeId', 'id', 1, 2147483647 } },
    }, onStretched)
    exports.whip_core:SecureEvent('whip_rope:endBroken', {
        rateLimit = 500, burst = 2,
        params = { { 'ropeId', 'id', 1, 2147483647 }, { 'which', 'enum', Ropes.ENDS } },
    }, onEndBroken)
end)
