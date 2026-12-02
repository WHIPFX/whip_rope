# whip_rope

A physics rope for [WHIP](https://github.com/WHIPFX/txAdmin-recipe). Players carry it as an item, tie it to cars,
props and the map, tow with it and hang off it. Other resources make ropes of their own:
[whip_fuel](https://github.com/WHIPFX/whip_fuel)'s pump hose is one.

## Features

- **Tie it anywhere.** Tie an end to a car, a prop, or the wall, rock or ground you look at.
- **Towing.** A taut rope stretches a little, then pulls. A light car moves more than a heavy truck, and a towed car
  nobody drives rolls freely.
- **Hanging.** Players hang off a rope and swing on it.
- **Dragged along.** Hold an end tied to a car that drives off, and you're dragged behind it for a few seconds.
- **Part of the world.** The rope lies on the ground, props and cars. People push it aside, explosions throw it, and
  ropes rest on each other.
- **The same for everyone.** Every player sees the same rope, and a towed car follows the car pulling it at any ping.
- **In the Director.** Cards to make, move and remove ropes, and goals for tying a rope, hanging on one or pulling one
  too far.
- **Nothing lost.** A player who leaves with ropes out gets them back as items.
- **Two rope engines.** Classic, or XPBD: the rope and what it is tied to solved together with real masses, so its
  pull, stretch, snap-back and tension are real forces. Pick one in the settings; ropes switch over where they are.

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
| Put the end down, let go, or coil the rope up | Open the wheel (**F1**). Coiling puts the rope back in your pockets. |

While you hold an end, you can walk or jog but not sprint.

## Configuration

- **`/whip` → Settings → Rope:** who may handle a rope, whether tying to a car needs its keys, tying to the map,
  reach, the rope's length and node count, ropes per player, the rope engine, what a rope bumps into, hanging and
  holding.
- **`config.lua`:** how the rope pulls, moves and looks. Each setting is explained there.

### The rope engine

**Rope engine** (`Config.Physics.Solver`) picks how ropes are worked out:

- **Classic** (the default): the nodes are pulled to length by repeated passes, and how hard the rope pulls a car is
  a separate tuned model (`Config.Coupling`: a spring curve, a backstop, a pull back, a snap-back).
- **XPBD**: the rope and the cars and props it is tied to are solved together with their real masses
  (`Config.Xpbd`). The pull on a car, the hard stop, the snap when it is let go, a hanging player's weight and the
  rope's tension all come out of the one solve. A hand holds with a grip (in newtons): pulled harder, the rope leaves
  the hand or drags the player. A rope can be set to snap past its strength. For the same cost it is the stiffer rope.

The settings page shows each engine's own settings only while it is picked. Every player uses the server's choice,
and ropes already out switch over where they are. `docs/xpbd.md` explains the solve.

See **Rope System** in WHIP's docs (`whip_core/docs.html`).

## Admin commands

These need developer mode on (`/w`).

| Command | Does |
| --- | --- |
| `/ropedebug` | Shows each rope's ends, stretch and pull (with XPBD: its tension at each end), for you only |
| `/ropestatus` | Prints the ropes your game has in the F8 console |
| `/ropes` | Lists every rope out, in the server console |
| `/clearropes` | Takes every rope in. Each owner gets theirs back as an item. |

`/ropes` and `/clearropes` also run from the server console.

## For developers

Other resources make and control ropes through `exports.whip_rope`: `CreateRope`, `SetRopeEnd`, `SetRopeRules`,
`RemoveRope` and `GetRope` on the server, and `GetRopeEndEntity` and `GetRopeTension` (each end's pull in newtons)
on the client. Events such as `whip_rope:ropeStretched` report what happens to them. See **Rope Exports (whip_rope)**
and **Learning from rope** in WHIP's docs. whip_fuel's `server/hose.lua` is a complete example.

### Tests

`lua54 tests/run.lua` runs the rope's real client files headlessly against a small stand-in world
(`tests/harness.lua`), with both engines: weights and tensions, towing, a hand's grip, snap-back, frame rates,
switching engine mid-rope, snapping, a hose's hard length, the ground, ropes resting on each other, and the settings
page. Set `ROPE_BASE` to another copy of the resource (a checkout of main) and `classic_unchanged` checks that the
classic engine moves every node exactly as that copy does. `lua54 tests/syntax.lua <files>` parses files as CfxLua
does.

## License

whip_rope is licensed under the GNU LGPL 3.0; see `COPYING.LESSER`, and `COPYING` for the GPL 3.0 it builds on.
`NOTICE.md` says what the licence doesn't cover; `whip_core`'s `NOTICE.md` is the full list.
