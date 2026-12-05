-- Prints every node of a few runs of a Verlet-kind engine, to the last digit, for tests/run.lua's classic_unchanged.
-- lua54 tests/trace.lua <resource dir> [classic|verlet]   (a copy of main has one engine and runs it whichever is named)
package.path = (arg[0]:gsub('[\\/][^\\/]*$', '')) .. '/?.lua;' .. package.path
local H = require('harness')
local vec = H.vec
H.load(arg[1])
local ENGINE = arg[2] or 'classic'

local function dump(rope)
    local out = {}
    for _, n in ipairs(rope.nodes) do
        out[#out + 1] = ('%.9f %.9f %.9f'):format(n.position.x, n.position.y, n.position.z)
    end
    return table.concat(out, '|')
end

-- A tow, a rope between posts with a player hanging on it, and a rope dragged along the ground, all in ENGINE
H.reset()
H.config(ENGINE)
local a = H.addVehicle({ pos = vec(0, -10, 0.7), heading = math.pi, driver = true, targetSpeed = 10.0, engine = 4.0, netId = 1 })
local b = H.addVehicle({ pos = vec(0, -3, 0.7), heading = math.pi, netId = 2 })
local tow = H.rope({ origin = { vehicle = a, offset = vec(0, -2.2, 0) }, tail = { vehicle = b, offset = vec(0, 2.2, 0) } })
local hang = H.rope({ origin = { fixed = vec(20, 0, 6) }, tail = { fixed = vec(25, 0, 6) } })
Rope.HangingPlayers[42] = { serverRopeId = hang.serverRopeId, nodeIndex = 12 }
Rope.SetHangingNodeMass(hang.nodes[12])
local c = H.addVehicle({ pos = vec(40, -3, 0.7), heading = math.pi, driver = true, targetSpeed = 5.0, netId = 3 })
local drag = H.rope({ origin = { vehicle = c, offset = vec(0, -2.2, 0) },
    layout = function(i, _, link) return vec(40, -0.8 + (i - 1) * link, 0.06) end })
for second = 1, 6 do
    H.run(1.0, 60)
    print(second, dump(tow))
    print(second, dump(hang))
    print(second, dump(drag))
    local va, vb = H.entity(a).vel, H.entity(b).vel
    print(second, ('%.9f %.9f %.9f %.9f'):format(va.x, va.y, vb.x, vb.y))
end
