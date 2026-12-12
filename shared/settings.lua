-- ============================================
-- whip_rope — the settings page in /whip → Settings → Rope
-- ============================================
-- Saved values override config.lua on both sides and take effect at once, for ropes already out too, except the
-- length and node count: those count for ropes put out after a change. Everything else is in config.lua.

-- The gap between two nodes, worked out again when the length or count changes
local function relink()
    Config.Rope.SegmentLength = Config.Rope.Length / (Config.Rope.SegmentCount - 1)
end
Whip.onConfigChanged('Rope.Length', relink)
Whip.onConfigChanged('Rope.SegmentCount', relink)

Whip.configPage({
    label = 'Rope',
    groups = {
        { label = 'Rope', settings = {
            { key = 'Rope.Length', type = 'number', min = 2, max = 30, step = 0.5, unit = 'm', label = 'Rope length',
              help = 'For ropes put out from now on.' },
            { key = 'Rope.SegmentCount', type = 'int', min = 8, max = 64, label = 'Rope nodes',
              help = 'More: a smoother rope, more work for every player near it. About 4 a metre.' },
            { key = 'Rope.MaxRopes', type = 'int', min = 1, max = 20, label = 'Ropes out per player' },
        } },
        { label = 'Engine and look', settings = {
            { key = 'Physics.Solver', type = 'enum', label = 'Rope engine',
              options = {
                  { value = 'classic', label = 'Classic' },
                  { value = 'verlet', label = 'Verlet' },
                  { value = 'xpbd', label = 'XPBD (Experimental)' },
              },
              help = 'Classic: the rope as it was in 1.0.2. Ropes already out switch over.' },
            { key = 'Visuals.Style', type = 'enum', label = 'Rope look',
              options = {
                  { value = 'segments', label = 'Rope pieces' },
                  { value = 'gtawhip', label = 'GTA rope in whip\'s look' },
                  { value = 'gta', label = 'GTA rope' },
                  { value = 'poly', label = 'Drawn triangles' },
              },
              help = 'Rope pieces use a prop for each gap; the others use none. /ropebench compares them.' },
        } },
        { label = 'Rules', settings = {
            { key = 'Rules.AnyoneCanHandle', type = 'bool', label = 'Anyone can handle any rope',
              help = 'Off: only the player who put a rope out grabs, unties or coils it.' },
            { key = 'Rules.NeedKeysToTie', type = 'bool', label = 'Tying to a car needs its keys' },
            { key = 'Rules.TieToMap', type = 'bool', label = 'Ropes can be tied to the map',
              help = 'A wall, a rock or the ground holds an end like a post.' },
            { key = 'PlayerHang.Enabled', type = 'bool', label = 'Players can hang off a rope' },
            { key = 'PlayerHang.Climb.Enabled', type = 'bool', label = 'Players can climb a rope they hang off',
              help = 'Forward climbs up it, back climbs down.' },
            { key = 'Grip.Enabled', type = 'bool', label = 'Players can grip a rope anywhere along it',
              help = 'Standing, one point of the rope in the hand; the part to a tied end is a leash.' },
            { key = 'Hands.Enabled', type = 'bool', label = 'The rope is drawn through the hands that hold it',
              help = 'Climbing, hanging, holding an end or gripping it: drawing only.' },
            { key = 'PlayerHang.AirGrab.Enabled', type = 'bool', label = 'Players can grab a rope in the air',
              help = 'Jumping or falling past a rope, the interact key takes hold of it.' },
            { key = 'PlayerHang.Swing.Enabled', type = 'bool', label = 'Players can swing on a rope they hang off',
              help = 'Holding sprint, the move keys swing the rope.' },
        } },
        { label = 'What the rope bumps into', settings = {
            { key = 'WorldCollision.Props', type = 'bool', label = 'Props and objects',
              help = 'The ground and buildings always count.' },
            { key = 'WorldCollision.Vehicles', type = 'bool', label = 'Cars',
              help = 'Tying to a car works either way.' },
            { key = 'PlayerInteraction.Enabled', type = 'bool', label = 'People' },
            { key = 'RopeContact.Enabled', type = 'bool', label = 'Other ropes' },
        } },
    },
})
