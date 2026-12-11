# Rope looks: drawing a rope without a prop for every piece

whip_rope's physics works out where the rope's points are; a **look** draws the rope through them. The rope pieces
look is a frozen, collision-free prop for every gap between two points, placed every frame with SetEntityMatrix: one
entity and one native call a piece, every frame, for every rope near a player. The other looks draw a rope with no
entities at all. Pick one in /whip → Settings → Rope → Rope look (each look's own settings are in config.lua's
Config.Visuals; the balls are there only); /ropebench compares what each costs on your game.

| Look | What it is | Entities | Calls a frame (24 nodes) | Light and shadow |
|---|---|---|---|---|
| `segments` Rope pieces | a prop for each gap, placed by matrix | 23 | 23 | the game's, full |
| `gtawhip` GTA rope in whip's look | GTA's rope renderer, a rope type of ours | 0 (one GTA rope) | 16 (a pin for each of its vertices) | the game's rope shader |
| `gta` GTA rope in a game look | the same, in one of the game's rope types | 0 (one GTA rope) | 16 | the game's rope shader |
| `poly` Drawn triangles | textured triangles, drawn every frame | 0 | 46 to 184 (by Sides and Faces) | baked into the triangles |
| `balls` A ball on each node | a prop for each point (for testing) | 24 | 24 | the game's |

## What the game offers

From the GTA V native database, FiveM's own (natives_cfx) and FiveM's source:

- **No script control of a model's bones.** GTA has bone getters (GET_ENTITY_BONE_ROTATION and friends) but no setters,
  so one skinned rope model driven by script is not possible.
- **No geometry made at runtime.** REGISTER_ARCHETYPES (FiveM, experimental) only names models that are streamed.
- **GTA's rope renderer can draw any rope we pin.** ADD_ROPE, ROPE_SET_UPDATE_PINVERTS and PIN_ROPE_VERTEX draw a rope
  through points we choose, with no entities. **REGISTER_ROPE_DATA** (FiveM) adds a rope type of our own: its sides,
  radius, diffuse and normal textures (by name), texture scale, shine and bumpiness, as common:/data/ropedata.xml has
  the game's. FiveM keeps the textures as name hashes and finds them when GTA loads its rope textures; registering one
  puts those textures back to loading. Types come from a fixed pool that is only emptied when the session ends, and a
  full pool answers nothing (with a warning in F8).
- **Textured triangles anywhere in the world.** DRAW_TEXTURED_POLY and DRAW_TEXTURED_POLY_WITH_THREE_COLOURS (game build
  877+; made for the Deadline trails) draw one textured triangle for one frame, a colour at each corner. With FiveM's
  runtime textures that is enough to draw anything that bends: a rope, a cloth, a net.
- **Letting GTA do the physics** (props joined by ATTACH_ENTITY_TO_ENTITY_PHYSICALLY_OVERRIDE_INVERSE_MASS) is not
  used: it gives up the exact length and the tension XPBD works out.

## GTA rope in whip's look (`gtawhip`, client/mesh.lua)

A rope type is registered with whip's textures (stream/whip_rope_seg.ytd: whip_rope_seg_d, whip_rope_seg_n, streamed in
first) and the Visuals.Whip* settings, and drawn as the `gta` look is: one GTA rope a rope, every vertex pinned along
our points each frame. Because the game never forgets a type within a session, one is registered for each set of
settings and kept (at most six; past that the last is reused), and when the game takes no more the look falls back to
the game's own rope (and does not ask again that session). GTA's rope textures are loaded again after each registration.

## Drawn triangles (`poly`, client/mesh.lua)

The rope is drawn every frame from the rope pieces' own texture:
- **Sides 1**: a strip turned to face the camera, 2 triangles a gap; **Sides 2**: with a centre line, shaded round, 4 a gap;
  **Sides 3 to 8**: a tube with a frame carried along the rope (no twist), only the sides facing the camera drawn.
- A drawn triangle takes no light, so each corner's colour carries it: brighter facing the camera and the sky, darker at
  the edges, dimmer at night (from the game's clock), times PolyBrightness. There is no shadow.
- GTA shows a drawn triangle from one side only. PolyFaces chooses: `front` (the corners turn anticlockwise seen from
  the camera), `back`, or `both` (the default: each drawn twice, always shows, twice the cost).
- Nothing stays on screen once it stops being drawn, so client/main.lua draws these every frame, ropes asleep or at
  rest too, and its loop never naps while one is within PolyDistance of the camera.

A resource's rope in pieces of its own (a pump's hose) keeps its pieces under both entity-free looks, rather than being
drawn in whip's rope texture.

## Props riding on a rope (`attach`, client/attach.lua)

A resource can hang props on its rope: a ratchet on a strap, a fitting on a hose, a tag (CreateRope's `attach`, up to
8). Each sits `at` metres along the rope from its `from` end, on the rope's points as they are this frame, and turns with
the piece it is on the way the rope pieces turn (+Y along the rope toward the tail, X level, Z up), then moves by its
`offset` in that frame. So a prop made lying along +Y with its top up lies on a flat strap the way the strap lies.

They are frozen, collision-free props on every game near the rope, made and taken away with its look, in every look:
the game draws them, not the look. Each is one more entity, moved only when the rope moves (by 1 cm, or its way along
the rope by 2 degrees), so a rope at rest costs nothing for them. A model a game does not have is left out there; an
older whip_rope ignores `attach`, and the rope is drawn without them.

```lua
exports.whip_rope:CreateRope({
    origin = { type = 'fixed', pos = eye }, tail = { type = 'vehicle', netId = netId, offset = point },
    length = 1.2, locked = true,
    attach = { { model = GetHashKey('my_ratchet'), at = 0.3, from = 'origin' } },
})
```

## Measured (tests/run.lua bench, harness only)

The harness runs the real Lua with stand-in natives, so these are the Lua side of each look only (no native's own cost,
no game time). 3 ropes of 24 nodes:

| Look | Lua a rope, a frame |
|---|---|
| GTA rope in a game look | ~17 us |
| GTA rope in whip's look | ~22 us |
| Rope pieces | ~60 us |
| Drawn triangles (Sides 2, both faces: 184 triangles) | ~280 us |
| Balls | ~290 us |

In game, /ropebench measures the same with the natives' real cost, and the whole game's frame time beside it (the only
place an entity's own cost shows).

## Still to check in game

- Whether GTA's rope textures find whip's textures by name (registered from a streamed dictionary): if not, the
  `gtawhip` rope draws with GTA's default rope texture, in whip's shape and size.
- Which way round the rope shader maps the strand texture: Visuals.WhipDistanceMapping and the two UV scales in config.lua
  line it up.
- Which side of a drawn triangle the game shows (PolyFaces), and whether drawn triangles take the depth of the scene
  the same way props do (they are drawn in the game's own pass for Deadline's trails).
- The real cost of each look, which /ropebench answers.

## /ropebench

`/ropebench [ropes = 10] [seconds = 4]` (developer mode): that many test ropes across your view, swinging, in every look
in turn, then a table in F8: the Lua time a frame for all of them (timed as /whipcost times it), each rope's share, and
the game's frame time against a run with nothing drawn. The test ropes are your game's alone and are gone when it ends.
