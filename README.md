# whip_rope

A physics rope for [WHIP](https://github.com/WHIPFX/txAdmin-recipe). Players carry it as an item, tie it to cars,
props and the map, tow with it and hang off it. Other resources make ropes of their own:
[whip_fuel](https://github.com/WHIPFX/whip_fuel)'s pump hose is one.

## Features

- **Tie it anywhere.** Tie an end to a car, a prop, or the wall, rock or ground you look at.
- **Towing.** A taut rope stretches a little, then pulls. A light car moves more than a heavy truck, and a towed car
  nobody drives rolls freely.
- **Hanging and climbing.** Players hang off a rope, swing on it and climb up and down it.
- **Dragged along.** Hold an end tied to a car that drives off, and you're dragged behind it for a few seconds.
- **Part of the world.** The rope lies on the ground, props and cars. People push it aside, explosions throw it, and
  ropes rest on each other.
- **The same for everyone.** Every player sees the same rope, and a towed car follows the car pulling it at any ping.
- **In the Director.** Cards to make, move and remove ropes, and goals for tying a rope, hanging on one or pulling one
  too far.
- **Nothing lost.** A player who leaves with ropes out gets them back as items.
- **Three rope engines.** Classic (whip_rope 1.0.2's rope, exactly), Verlet (the same kind of rope, with its tuning
  in the settings), or XPBD (experimental, the default): the rope solved with real masses, so its weight, stretch,
  snap-back and tension are real forces. Pick one in the settings; ropes switch over where they are.
- **Rope looks.** Rope pieces, or a rope drawn with no entities at all: GTA's own rope renderer in whip's look, or
  textured triangles. Pick one in the settings; `/ropebench` compares what each costs.

## Requirements

- `whip_core`.

## Installation

WHIP's txAdmin recipe installs it.

By hand, put `whip_rope` in your `resources` folder and add this line to `server.cfg`, after `ensure whip_core`:

```cfg
ensure whip_rope
```

## For players

| To | Do |
| --- | --- |
| Put a rope out | Use the **Rope** item. You hold one end. |
| Tie the end you hold | Look at a car, a prop or the map within reach, and press the prompt's key. |
| Pick up or untie an end | Use the prompt on the end. |
| Hang on | Use the prompt on the rope. **Jump** lets go. |
| Climb the rope you hang on | **W** climbs up it, **S** climbs down. On a level rope, up is the way you look. |
| Put the end down, let go, or coil the rope up | Open the wheel (**F1**). Coiling puts the rope back in your pockets. |

While you hold an end, you can walk or jog but not sprint.

## Configuration

- **`/whip` → Settings → Rope:** the rope's length and node count, ropes per player, the rope engine and look, who
  may handle a rope, whether tying to a car needs its keys, tying to the map, hanging and climbing, and what a rope
  bumps into.
- **`config.lua`:** everything else: how the rope pulls, moves and looks, reach, holding and being dragged. Each
  setting is explained there.

### The rope engine

**Rope engine** (`Config.Physics.Solver`) picks how ropes are worked out:

- **Classic**: whip_rope 1.0.2's rope, exactly (`client/classic/`, loaded by `client/classic.lua`). The nodes are
  pulled to length by repeated passes, and how hard the rope pulls a car is a separate tuned model (`Config.Coupling`:
  a spring curve, a backstop, a pull back, a snap-back), as `config.lua` has it at load.
- **Verlet**: the same kind of rope, with its own ground and wall collision and ropes against ropes, and its passes,
  air and pull tuned in `config.lua`.
- **XPBD (Experimental)**, the default: the rope is solved with real masses (`Config.Xpbd`), and the cars and props it
  is tied to are pulled with a force from its stretch. Its tension, its hard stop, the snap when it is let go and a
  hanging player's weight all come out of the one solve. A hand holds with a grip (in newtons): pulled harder, the rope
  leaves the hand or drags the player. A rope can be set to snap past its strength. For the same cost it is the
  stiffer rope.

Every player uses the server's choice, and ropes already out switch over where they are. `docs/xpbd.md` explains the solve.

### The rope look

**Rope look** (`Config.Visuals.Style`) picks how a rope is drawn:

- **Rope pieces** (the default): a prop for every gap between the rope's points, moved every frame.
- **GTA rope in whip's look**: GTA's own rope renderer, with a rope type of whip's registered with FiveM's
  `REGISTER_ROPE_DATA` (whip's textures, radius and sides). One rope object per rope and no entities, lit and shadowed
  by the game.
- **GTA rope in a game look**: the same, in one of the game's own rope types.
- **Drawn triangles**: the rope drawn every frame from textured triangles, with no entity and no GTA rope at all; its
  light is baked in, so it casts no shadow.

A look that will not load on a player's game falls back to the next. A resource's rope with pieces of its own (a pump's
hose) keeps them. Each look's own settings are in `config.lua`; `docs/looks.md` explains each.

See **Rope System** in WHIP's docs (`whip_core/docs.html`).

## Admin commands

These need developer mode on (`/w`).

| Command | Does |
| --- | --- |
| `/ropedebug` | Shows each rope's ends, stretch and pull (with XPBD: its tension at each end), for you only; while it is up, the rope's debug lines (`Config.Debug`) are printed in F8 too |
| `/ropestatus` | Prints the ropes your game has in the F8 console |
| `/ropes` | Lists every rope out, in the server console |
| `/clearropes` | Takes every rope in. Each owner gets theirs back as an item. |
| `/ropebench [ropes] [seconds]` | Draws test ropes in every rope look in turn and prints what each costs in F8, for you only |

`/ropes` and `/clearropes` also run from the server console.

## For developers

Other resources make and control ropes through `exports.whip_rope`: `CreateRope`, `SetRopeEnd`, `SetRopeLength` (a
winch: taken in or let out over a time), `SetRopeRules`, `RemoveRope` and `GetRope` on the server, and `GetRopeEndEntity` and `GetRopeTension` (each end's pull in newtons)
on the client. Events such as `whip_rope:ropeStretched` report what happens to them. See **Rope Exports (whip_rope)**
and **Learning from rope** in WHIP's docs. whip_fuel's `server/hose.lua` is a complete example.

On the client, `HangOnRope(id, node?)` hangs this game's player off a rope and `LetGoOfRope()` drops them.
`ClimbRope(dir)` climbs for them without their keys (`1` up, `-1` down, `0` their own keys again), and
`GetHangState()` answers their hang: its rope, its node, `at` (where along the rope, in nodes: `2.5` is halfway
between nodes 2 and 3) and `climbing`. The client event `whip_rope:climbing` (`true` or `false`) says when their body
starts and stops climbing.

### Tests

`lua54 tests/run.lua [name ...]` runs the rope's real client files headlessly against a small stand-in world
(`tests/harness.lua`), with both engines: weights and tensions, towing, a hand's grip, snap-back, frame rates,
switching engine mid-rope, snapping, a hose's hard length, the ground, ropes resting on each other, the looks, the
settings page, and climbing (with the server's check of it, from `server/main.lua`). Set `ROPE_BASE` to another copy of the resource (a checkout of main) and `classic_unchanged` checks that
the classic engine moves every node exactly as that copy does. `lua54 tests/syntax.lua <files>` parses files as CfxLua
does; `lua54 tests/sweep.lua [filter]` runs some 25 scenarios in both engines and flags what looks wrong.

## License

whip_rope is licensed under the GNU LGPL 3.0; see `COPYING.LESSER`, and `COPYING` for the GPL 3.0 it builds on.
`NOTICE.md` says what the licence doesn't cover; `whip_core`'s `NOTICE.md` is the full list.
