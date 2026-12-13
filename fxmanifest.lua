fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'whip_rope'
description 'A physics rope: carry it as an item, tie it to cars, props and the map where you aim, tow with it, hang off it. A whip satellite.'
author 'Whippy'
version '1.1.0'
whip_updates 'WHIPFX/whip_rope'   -- whip_core checks this repository's releases for a newer version

shared_script '@whip_core/lib/satellite.lua'
shared_script 'config.lua'
shared_script 'shared/settings.lua'   -- the pulling and item settings as a page in /whip → Settings

client_scripts {
    '@whip_core/lib/cost.lua', -- timers for whip_core's /whipcost
    'client/state.lua',        -- the state every client file shares
    'client/physics.lua',      -- how the rope moves, and its pull on what it is tied to (the Verlet engine)
    'client/xpbd.lua',         -- the XPBD engine: the rope and what it pulls solved together (Physics.Solver)
    'client/collision.lua',    -- the ground, walls, people walking through it, explosions
    'client/contact.lua',      -- ropes against each other
    'client/classic.lua',      -- the three engines; Classic runs from client/classic/ (files, below)
    'client/mesh.lua',         -- the rope's model pieces, and GTA's own rope along them
    'client/attach.lua',       -- props riding on a resource's rope (CreateRope's attach), in every look
    'client/visuals.lua',      -- the rope's look, and someone hanging off it
    'client/hang_ragdoll.lua', -- someone hanging off it as a ragdoll (Config.PlayerHang.Style)
    'client/interaction.lua',  -- making, grabbing, tying, untying and hanging
    'client/climb.lua',        -- climbing up and down a rope you hang off (Config.PlayerHang.Climb)
    'client/swing.lua',        -- swinging on a rope you hang off (Config.PlayerHang.Swing)
    'client/grip.lua',         -- gripping a rope anywhere along it, standing (Config.Grip)
    'client/hands.lua',        -- the rope drawn through the fist that holds it (Config.Hands)
    'client/sync.lua',         -- keeps every player's rope the same
    'client/drag.lua',         -- a held end pulled: dragged along behind a car, or out of your hands
    'client/keep.lua',         -- takes control of what this player pulls
    'client/ui.lua',           -- whip's prompts and wheel entries, the hint capsule
    'client/main.lua',         -- the loops, the commands, cleaning up
    'client/api.lua',          -- the client side of the rope exports
    'client/bench.lua',        -- /ropebench: what each rope look costs (developer mode)
}

server_scripts {
    'server/state.lua',   -- every rope's ends, who holds what, the checks
    'server/keep.lua',    -- which player controls what a rope pulls
    'server/item.lua',    -- the rope as an inventory item: using it, getting it back
    'server/main.lua',    -- the events
    'server/api.lua',     -- exports for other resources: CreateRope, SetRopeEnd, RemoveRope, GetRope
    'server/director.lua', -- the Director's rope cards
}

-- the item's picture, and the Classic engine's files (run by client/classic.lua, not as scripts)
files {
    'html/img/items/*.webp',
    'client/classic/*.lua',
}

-- the rope piece models, and the climb animation whip_rope_climb.ycd (in stream/)
data_file 'DLC_ITYP_REQUEST' 'stream/whip_rope_seg.ytyp'

dependencies { 'whip_core' }
whip_requires '1.6.2'   -- the least whip_core version (the setup report flags an older one)
