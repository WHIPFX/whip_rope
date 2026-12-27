-- CreateRope's `freeze`: the real loop of client/main.lua with ropes let go on the ground. lua54 tests/freeze.lua
package.path = (arg[0]:gsub('[\\/][^\\/]*$', '')) .. '/?.lua;' .. package.path
local H = require('harness')
local vec, W = H.vec, H.world
local made = {}
CreateThread = function(f) made[#made + 1] = f end
Citizen.CreateThread = CreateThread
Wait = function(ms) if coroutine.isyieldable() then coroutine.yield(ms) end end
Citizen.Wait = Wait
H.load()
local function check(c, what) assert(c, what) print('ok  ' .. what) end
local me, walk = vec(3, 3, 1), 0.0
GetEntityCoords = function(e) if e == W.pedId then return me end return W.entities[e] and W.entities[e].pos or vec(0, 0, 0) end
GetEntitySpeed = function(e) return e == W.pedId and walk or 0.0 end
PlayerPedId = function() return W.pedId end
IsPedRagdoll = function() return false end
GetGamePool = function(p) return p == 'CPed' and { W.pedId } or {} end

local loop
for _, f in ipairs(made) do   -- the physics loop: the one that steps ropes
    for i = 1, 60 do local n = debug.getupvalue(f, i) if not n then break end if n == 'restCheck' then loop = f end end
end
assert(loop, 'no physics loop')
local boot = #made

local function world(freeze, n)
    H.reset() H.config(Config.Physics.Solver)
    me, walk = vec(3, 3, 1), 0.0
    local ropes = {}
    for i = 1, n do
        local a, b = vec(-4 + i * 0.6, 6, 0.48), vec(0, 0.3, 0.02)
        ropes[i] = H.rope({ origin = { fixed = a }, tail = { fixed = b }, start = a, link = (#(a - b) * 1.25 + 0.8) / 31, count = 32,
            opts = { freeze = freeze or nil, locked = true, collide = { spacing = 2, vehicles = false, props = false } } })
    end
    local co, ready = coroutine.create(loop), 0
    return ropes, function(s, each)
        local t = os.clock()
        for f = 1, math.floor(s * 60) do
            W.frameDt = 1 / 60 W.ms = W.ms + 1000 / 60 W.t = W.t + 1 / 60
            if each then each(f) end
            if W.ms >= ready then local ok, w = coroutine.resume(co) assert(ok, w) ready = W.ms + (w or 0) end
        end
        return (os.clock() - t) * 1000 / (s * 60)
    end
end
local function resting(ropes) local n = 0 for _, r in ipairs(ropes) do if r.resting then n = n + 1 end end return n end
local function shape(ropes) local t = {} for i, r in ipairs(ropes) do t[i] = {} for k, nd in ipairs(r.nodes) do t[i][k] = nd.position end end return t end
local function moved(ropes, t) local m = 0 for i, r in ipairs(ropes) do for k, nd in ipairs(r.nodes) do m = math.max(m, #(nd.position - t[i][k])) end end return m end
local function about(f) me, walk = vec(3 * math.cos(f / 40), 3 + 3 * math.sin(f / 40), 1), 1.5 end

local plain, runPlain = world(false, 12)
runPlain(14, about)
local before = runPlain(3, about)
check(resting(plain) == 0, ('without freeze: someone walking about keeps all 12 stepping, %.2f ms a frame'):format(before))

local ropes, run = world(true, 12)
local first = shape(ropes)
run(3)
check(moved(ropes, first) > 0.3, 'they fall and move by the physics first')
run(10.5, about)
check(resting(ropes) == 12, 'frozen by 12 s, with someone walking through them')
local low, long, side = 9, 0, 0
for _, r in ipairs(ropes) do
    for k = 5, #r.nodes - 5 do low = math.min(low, r.nodes[k].position.z) long = math.max(long, r.nodes[k].position.z) end
    local a, b = r.nodes[1].position, r.nodes[#r.nodes].position
    for _, nd in ipairs(r.nodes) do local p = nd.position side = math.max(side, math.abs((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / #(b - a)) end
end
check(low > -0.05 and side > 0.1, ('lying on the ground, snaking up to %.2f m aside'):format(side))
local at = shape(ropes)
local cost = run(5, about)
check(moved(ropes, at) == 0 and cost < 0.2, ('people about no longer move them: %.3f ms a frame'):format(cost))
me = vec(400, 0, 1) run(2) check(ropes[1].simulated == false, 'far away: asleep')
me = vec(3, 3, 1) run(2) check(moved(ropes, at) == 0 and resting(ropes) == 12, 'back again: the same shape')
H.setEnd(ropes[1], 'tail', { fixed = vec(1.5, 1.0, 0.02) }) run(0.5)
check(not ropes[1].resting and resting(ropes) == 11, 'an end moved: only that one wakes')
run(13, about) check(resting(ropes) == 12, 'and freezes again')
H.setEnd(ropes[2], 'tail', { hand = true }) run(14)
check(not ropes[2].resting, 'held in a hand: never frozen')

-- The shape told once, checked by the server's own files, and taken by every other game (and whoever comes later)
do
    local sent, handlers, frozenEv, resource, api = {}, {}, {}, 'hoses', {}
    Keepers = { soon = function() end, resend = function() end, onSpan = function() end }
    GetResourceKvpString = function() return nil end
    TriggerClientEvent = function(n, to, ...) sent[#sent + 1] = { n = n, to = to, a = { ... } } end
    TriggerEvent = function(n, ...) if n == 'whip_rope:ropeFrozen' then frozenEv[#frozenEv + 1] = { ... } end end
    GetPlayers = function() return { '1' } end
    GetPlayerPed = function() return W.pedId end
    DoesEntityExist = function() return true end
    GetInvokingResource = function() return resource end
    local wasReg = Whip.register
    Whip.register = function(f) f() end
    exports = setmetatable({ whip_core = { SecureEvent = function(_, n, s, f) handlers[n] = { s = s, f = f } end } },
        { __call = function(_, n, f) api[n] = f end })
    for _, f in ipairs({ 'server/state.lua', 'server/api.lua' }) do assert(load(LoadResourceFile('whip_rope', f), '@' .. f))() end
    Whip.register = wasReg
    local told = {}
    TriggerServerEvent = function(n, ...) told[#told + 1] = { n = n, a = { ... } } end
    local function threads(from) for i = from, #made do local co = coroutine.create(made[i]) while coroutine.status(co) ~= 'dead' do assert(coroutine.resume(co)) end end end

    local _, go = world(true, 0)
    threads(boot + 1) told = {}   -- what the ropes above had queued
    local a, b = { x = 0.0, y = 6.0, z = 0.48 }, { x = 0.0, y = 0.3, z = 0.02 }
    local function spec(shape, kind) return { origin = { type = 'fixed', pos = a }, tail = { type = 'fixed', pos = b }, length = 7.9, link = 0.3, locked = true,
        freeze = kind ~= 'plain' or nil, shape = shape, collide = { spacing = 2, vehicles = false, props = false } } end
    local id = assert(api.CreateRope(spec()))
    local n0 = #made
    local r1 = Rope.AddRopeFromServer(Ropes.payload(Ropes.all[id]))
    check(not r1.resting, 'a new rope with no shape: it falls')
    go(16) threads(n0 + 1)
    check(r1.resting and #told == 1 and told[1].n == 'whip_rope:frozen', 'frozen: told once')
    local good = told[1].a[2]
    check(#good == #r1.nodes * 12, ('%d nodes in %d letters'):format(#r1.nodes, #good))

    local se = handlers['whip_rope:frozen']
    local function refused(shape, what) se.f(1, nil, id, shape) check(Ropes.all[id].shape == nil and #frozenEv == 0, 'refused: ' .. what) end
    local function with(i, k, mm) local at = (i - 1) * 12 + k * 4 return good:sub(1, at) .. ('%04x'):format(mm & 0xFFFF) .. good:sub(at + 5) end
    refused(good:sub(13), 'a node short') refused(good:sub(1, -2) .. 'g', 'not hex') refused(with(9, 2, 4000), 'a node 4 m up')
    refused(with(1, 0, 500), 'its first end elsewhere') refused(with(#r1.nodes, 1, 0), 'its last end elsewhere') refused(('0'):rep(#good), 'all in one place')
    me = vec(60, 0, 1) refused(good, 'said from afar') me = vec(3, 3, 1)
    sent = {}
    se.f(1, nil, id, good)
    check(Ropes.all[id].shape == good and #frozenEv == 1 and frozenEv[1][2] == 'hoses' and sent[1].n == 'whip_rope:shape' and sent[1].to == -1, 'the first good one is kept and told to all')
    se.f(1, nil, id, with(5, 2, 100)) check(Ropes.all[id].shape == good and #frozenEv == 1, 'a second one changes nothing')

    local was = {} for i, nd in ipairs(r1.nodes) do was[i] = nd.position end
    local function same(r) local m = 0 for i, nd in ipairs(r.nodes) do m = math.max(m, #(nd.position - was[i])) end return m < 0.002 end
    local function rejoin(p) for k in pairs(Rope.System.ropes) do Rope.System.ropes[k] = nil end return Rope.AddRopeFromServer(p) end
    local r2 = rejoin(Ropes.payload(Ropes.all[id]))
    check(r2.rest.origin.at == r2.originPosition and r2.rest.tail.at == r2.tailPosition, 'its ends kept as they are')
    check(r2.resting and same(r2), 'whoever logs in: frozen in the same shape from the first frame')
    told = {} n0 = #made
    local ms = go(5, about) threads(n0 + 1)
    check(r2.simulated == true and r2.resting and same(r2) and #told == 0, ('not simulated nor told again, people about: %.3f ms a frame'):format(ms))
    me = vec(400, 0, 1) go(1) me = vec(3, 3, 1) go(1) check(r2.resting and same(r2), 'went away and came back: the same')
    local plainPay = Ropes.payload(Ropes.all[id]) plainPay.shape = nil
    local r3 = rejoin(plainPay) go(1) check(r3.simulated == true and not r3.resting and not same(r3), 'one still falling here')
    check(Rope.FreezeAs(r3, good) and same(r3) and r3.resting, 'takes the first one\'s shape')
    go(1) check(same(r3) and r3.resting, 'and stays')

    -- over a restart: the resource gives the shape back
    local id2 = assert(api.CreateRope(spec(good)))
    check(Ropes.all[id2].shape == good and Ropes.all[id2].nodes == #good // 12, 'made with its old shape: kept')
    check(Ropes.all[assert(api.CreateRope(spec(with(9, 2, 4000))))].shape == nil, 'made with a bad one: left out')
    local p = Ropes.all[assert(api.CreateRope(spec(good, 'plain')))] check(p.shape == nil and not p.opts.freeze, 'without freeze: no shape')
    api.SetRopeEnd(id2, 'tail', { type = 'fixed', pos = { x = 1.0, y = 0.3, z = 0.02 } }) check(Ropes.all[id2].shape == nil, 'an end moved: forgotten')
    api.SetRopeLength(id, 8.5, 1.0) check(Ropes.all[id].shape == nil, 'its length changed: forgotten')

    -- its length changed, near and far: it lies anew
    me = vec(3, 3, 1)
    local net = {}
    RegisterNetEvent = function(n, f) if f then net[n] = f end end
    assert(load(LoadResourceFile('whip_rope', 'client/sync.lua'), '@client/sync.lua'))()
    for _, secs in ipairs({ 0, 1 }) do
        local r5 = rejoin(plainPay) assert(Rope.FreezeAs(r5, good) and r5.resting)
        n0 = #made
        net['whip_rope:length'](r5.serverRopeId, r5.linkLength * 1.05, secs)
        check(not r5.resting and r5.shape == nil and (r5.winding or false) == (secs > 0), ('let out over %d s: it wakes'):format(secs))
        if secs > 0 then
            check(not Rope.FreezeAs(r5, good), 'an old shape that comes meanwhile is left out')
            local co = coroutine.create(made[n0 + 1])
            while coroutine.status(co) ~= 'dead' do W.ms = W.ms + 100 assert(coroutine.resume(co)) end
            check(not r5.winding, 'and done, it may rest again')
        end
    end

    -- fell before the floor was loaded: falls again, never told
    me = vec(3, 3, 1)
    local r4 = rejoin(plainPay)
    Rope.SyncProbe = function() return true end
    told = {} n0 = #made go(50) threads(n0 + 1)
    check(#told == 0 and r4.resting and r4.buried == 4, "under the floor: falls again 3 times, then rests, never told")
end
print('all ok')
