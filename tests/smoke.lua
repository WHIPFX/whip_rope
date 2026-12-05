-- Loads every client file through the harness and steps one hanging rope with each engine.
-- lua54 tests/smoke.lua
package.path = (arg[0]:gsub('[\\/][^\\/]*$', '')) .. '/?.lua;' .. package.path
local H = require('harness')
H.load()
for _, engine in ipairs({ 'classic', 'xpbd' }) do
    H.reset()
    H.config(engine)
    local rope = H.rope({ origin = { fixed = H.vec(0, 0, 10) }, tail = nil, start = H.vec(0, 0, 10) })
    H.run(3.0, 60)
    print(engine, 'finite', H.finite(rope), 'length', ('%.3f'):format(H.length(rope)),
        'natural', ('%.3f'):format(H.natural(rope)), 'lowest z', ('%.2f'):format(H.lowest(rope)),
        'origin tension', ('%.1f'):format(rope.originTension or -1))
end
local names = {}
for k, n in pairs(H.unknown) do names[#names + 1] = k .. '=' .. n end
table.sort(names)
print('unknown natives: ' .. table.concat(names, ' '))
