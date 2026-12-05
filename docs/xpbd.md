# The XPBD rope (Config.Physics.Solver = 'xpbd')

whip_rope has three rope engines. **Classic** is whip_rope 1.0.2's rope, its own code unchanged (client/classic/, run
by client/classic.lua in a table of its own). **Verlet** is the same kind of rope with its own tuning and collision
(client/physics.lua, collision.lua, contact.lua). Both move the nodes with Verlet steps and pull them to length with
repeated passes; how hard a rope pulls on what it is tied to is a separate, tuned model (Coupling.ElasticPull, the
backstop, the pull back, the snap-back's stored energy). Below, "classic" means this Verlet-kind rope.

**XPBD** (extended position-based dynamics), experimental and the default, solves the rope itself with real masses and
compliances: its weight, its swing, its stretch, a hand on it, a post, a player hanging off it. Cars and props are
pulled with a force from its stretch, as classic pulls them.

Owners pick an engine in /whip → Settings → Rope → Rope engine; each engine's own settings are in config.lua. Every
game uses the server's choice, and a rope already out switches over in place.

## What XPBD does each step (client/xpbd.lua)

The step keeps classic's four parts (Rope.StepBegin / StepSolve / StepWorld / StepEnds, each handing over to
Rope.Xpbd when it is the engine), so client/main.lua's loop and client/contact.lua's ropes-against-each-other drive
both the same way. Rope.SolvePasses(dt) is classic's passes or XPBD's substeps for that step.

1. **Begin.** The ends are read as classic reads them (Rope.AnchorThisFrame). Each node's speed is taken from its
   last move (position - previousPosition over the last step), so the engines share one node format and a rope can
   switch engines between steps. **Every held end is held** in the solve, swept from where it was to where it is now:
   a spot, a post, a frozen prop, a hand, a car or prop (where GTA has it), a thing another game moves (where it is by
   now, on the line the two games share). The rope's nodes weigh Xpbd.RopeMass per metre; the node a player hangs
   from weighs Xpbd.HangMass more.
2. **Substeps**: Xpbd.Substeps for every 1/60 s of the step, rounded to the nearest, at least one (at 300 fps a step
   takes two). The solve steps by an **eased time** (X.StepTime): a tenth of the way to each frame's own time each
   frame, never more than half as much again from it, the same for every rope that frame. With one pass of each
   constraint a substep, a taut rope's sag depends on the substep's length, so jittering frame times would make it buzz.
   Gravity and the air's damping, then every constraint once, each with its own compliance (1 / stiffness), as stiff
   as the pull curve (below) is at the present stretch:
   - **links**: each link resists stretching with compliance link / EA and squashing only a little (a rope, not a
     rod). At their own length, so stretched between two held ends they carry the rope's pull and a taut rope lies
     straight. Each pass runs from both ends inward;
   - **bend** (Xpbd.Bend > 0): a pair of links resists folding (a stiff cable, a hose);
   - **reach** (only while someone hangs off it): no node further in a straight line from a held end than the rope
     between them at the present stretch (with the rope's give past that), nor past its hard stretch: it carries the
     heavy node to the ends;
   - **damping**: between each pair of neighbouring nodes, Xpbd.Damping of how they move apart per 1/60 s, every way
     (along the link and across it, so an end hanging under a tie point stops swinging). A taut rope's swing across its
     line is damped too (TAUT_SWING, against the line's own speed, so a rope dragged along is left alone).
   A hand's grip is one budget per substep shared by every constraint on it. Every constraint's multiplier on an end
   is added up as the rope's own load through that end (its weight, a hanging player).
3. **World.** Speeds are written back as previousPosition: no node more than 40 m/s faster than the rope's held ends
   (their cars' and props' own speeds as GTA has them), so a rope under a helicopter at 55 m/s keeps up. Classic's
   ground, wall, car and people collision runs unchanged (client/collision.lua), once per step. A rope let go (an end
   loose) moves no node more than 40 m/s past its held end in a substep, corrections and all: it springs back over a
   few frames, never leaps.
4. **Ends, every rope's together** (X.EndsAll, once every rope has taken its step: client/main.lua). Each rope is
   measured, then:
   - **The ropes on each car or prop are settled together.** All told they move it at most its cap (MaxAcceleration
     on it, never less than a 1.5 t car's worth, and its own 60 or 20 m/s²); past that, those pulling the way it would
     go are cut back together, the ropes holding it the other way left as they are, over again until nothing changes
     (one pull for both ends: a rope cut back on one thing pulls the other as little). A rope alone between two things
     gets the lower of their caps, classic's ceiling. The cap limits net acceleration: other ropes pulling a thing the
     other way let the ropes pulling it on pull harder (a tank towing 8 cars in a line drags them all). Then their
     **hard stops** in turn, each seeing what those before it did to the same thing, within one 40 m/s² on each thing
     a step.
   - **The pull.** Between the two ends, from how far apart they are and how fast that changes, classic's model with
     its own settings: **RatedPull** (7500 N) at **Stretch** (15%) of the rope's length, in a straight line up to there,
     then **StiffPull** (36000 N) more for every metre past it; a damper of **PullDamping** (1050) newtons per m/s, a
     quarter of it while they open; springing back, only **Rebound** (0.6) of its easy stretch's pull and
     **StiffRebound** (0.15) of what is past it. **One pull for both ends** (a rope pulls each end as hard), within its
     ceiling as settled above, and a hand's **Grip** when a hand holds an end.
   - **Handed to GTA.** Each car or prop this game moves is pulled (Rope.Phys.push) once the rope is taut and pulls
     with **MinPull** (75 N) or more, **whole**: GTA's ApplyForceToEntity gives a car half of any impulse
     (Rope.Phys.IMPULSE_FELT), so XPBD gives a car twice its pull. Classic gives it once (its tuning allows for the
     half). The harness models it.
   - **The hard stop.** Past the **HardStretch** (35%) a backstop takes the speed the ends open at out of the two, by
     what each weighs (a still one holds; what it slows against one is held there, not still, however slow), the pull
     and it together at most half as much again as that ceiling (the other still: as the ceiling of the one it slows, a
     tank's on a tank), and at most 40 m/s² from any one thing. An
     end other ropes hold back is dragged like any other: at its hard stop the rope is a chain. But an end HELD DOWN
     holds, as a post: another rope at its hard stop (within 90% of it) ties it back to the ground, or to a thing held
     down in turn, however far down a line (a tank pulling a car tied to the ground is stopped; one towing a line of
     cars drags it). Held down outranks still. Against an anchor the backstop also takes out the speed all the ropes'
     pulls on the thing will add this step past its own pull. What is past the hard stretch closes back at 2 a second
     (at most 0.5 m/s), once a frame: a driver at full throttle is held at the hard stop rather than creep, and a rope
     pulled long between two moving things comes back; never against another hard stop holding the same thing to the
     ground the other way. Between two driven cars on one rope it is still a strap (Keep.SplitRelease).
   - **A hard length** (opts.maxStretch, a pump's hose) has a ceiling at Coupling.HardCeiling times it, as classic's.
     A car driven away from an anchor is free up to the ceiling (so the pump is told to tear) and held there. A prop on
     it is never still, and at the ceiling it is dragged whatever it weighs: it takes the whole stop, and the car feels
     neither the pull nor the stop.
   - **What it reports.** Each end's tension (rope.originTension / tailTension, N) is the pull and the rope's own load;
     rope.originPullN / tailPullN what a car or prop there is pulled with (0 when nothing is, so the rope may rest). A
     hand at its grip, or past the rope's hard stretch whatever it pulls, counts up rope.originGripFor / tailGripFor
     (client/drag.lua drags the player or lets go).
   - **Breaking.** Past Xpbd.BreakAt, with Xpbd.Breaking on, the rope snaps at the end this game pulls with; its pull
     and its hard stop together count.
   - **Caught on another rope** (RopeContact.Carry: rope.wrap, client/contact.lua): how far apart the ends are is
     measured along the rope's way over the other, and each end is pulled toward where it rests, not toward the other
     end. Each end's side, from the end to where it rests, is **a rope of its own**: its own length, stretch, pull and
     hard stop, so two cars hung either side stay level.

## Why cars and props are pulled with a force

GTA's cars are not plain masses: their brakes, tyres and engines act on them, and the rope cannot see any of it. A
solve that treats them as plain masses expects a braked truck to roll and throws ever bigger kicks at it. So GTA moves
them, and the rope pulls them with a force, within ceilings, as classic does. XPBD solves what it does well: the rope
between the ends.

## What XPBD replaces in classic

| Classic | XPBD |
|---|---|
| ConstraintIterations passes each step, whatever its length | Substeps for every 1/60 s: the same cost a second at any frame rate |
| ElasticPull / StiffPull / ElasticCurve on the straight-line stretch | Stretch / RatedPull / StiffPull (the same curve by default) |
| Damping / YankAbsorb / Rebound / StiffRebound / MaxDampingBoost / ForceRise / ForceFall | PullDamping (a quarter while opening, at most half the pull again), Rebound and StiffRebound; no smoothing |
| MaxAcceleration / VehicleMaxAcceleration / PropMaxAcceleration ceilings | MaxAcceleration on the lighter thing; 60 and 20 m/s² of a vehicle's and prop's own |
| the backstop (MaxStretch, BackstopPull) and the hard length (opts.maxStretch) | HardStretch (or opts.maxStretch) and its backstop |
| the pull back (ReturnRate / ReturnSpeed ...) | the rope's own pull (GTA's brakes hold a stopped car, as they would) |
| the snap-back's stored energy | the rope's own elasticity: a stretched rope let go springs back by itself |
| ComputeRopeTension (stretch of the straight line) | the pull and the solve's load through each end (N) |
| a hanging player as ExtraWeight gravity on a SolverMass node | the node carries HangMass |
| HandPull, and a drag / let-go past ElasticStretch | Grip (N): a hand's pull capped, drag / let-go at the grip |

The same in both engines: who moves what (the network owner), the guess of where another game's end is by now, the line
halfway between two games' views, a car pulled along the ground rather than lifted, free rolling, the aircraft twist,
collision, ropes against each other, sync, the look.

## Resting

GetRopeState's restWhy / wokeWhy say why a rope rests or woke. A rope laid out slides into place along the ground for
about 10 s, then lies still. Under XPBD a rope taut between parked cars may rest once it and its ends are still and
nobody drives either end: resting, it pulls nothing, and an end that moves wakes it.

## Cost

In both engines, who moves a car is asked once a frame and the game's clock is read once a frame (Rope.Now). A ground
ray that found nothing is reused while the node stays where it looked; a clear look ahead for a wall reaches 30 cm and
serves over 22 cm of travel while the node goes on the same way. Each end's field names are made once (Rope.EndKey).
The rest check looks ten times a second. Someone sitting in a vehicle pushes nothing (the vehicle is what the rope
meets), and someone standing by costs two game calls a step.

XPBD reads its settings once a frame into one table, reads and writes the nodes once a solve, and merges its passes
over the nodes (the speed and the move in one pass, nodes not read back when nothing has moved them, one pass at the
end for each node's speed, the taut damping and its last position).

## Measured (tests/run.lua, 24 nodes, 6 m, defaults)

| | Classic | XPBD |
|---|---|---|
| Hanging rope, stretch | 0.70% | 0.01% |
| Hanging rope, tension at the top vs its weight (88.3 N) | not known | 88.1 N |
| Player (80 kg) on a rope between posts: posts hold vs 869 N | not known | 869 N |
| Car driving away from a post: the rope at its longest | 7.95 m | 7.86 m |
| Car towing car at 10 m/s: speed gap after 8 s / the rope at its longest | 0.09 m/s / 7.53 m | 0.07 m/s / 7.46 m |
| Same tow at 30 / 60 / 144 fps | | 9.95 / 9.97 / 9.96 m/s |
| Weak car (1.3 t) against a snagged 7 t truck: how far the car gets / the rope at its longest | 4.06 m / 7.70 m | 3.93 m / 7.62 m |
| The same truck free, after 8 s: the truck went / the rope at its longest | 10.03 m / 7.59 m | 10.02 m / 7.53 m |
| Strong car (6 m/s²) and a braked 7 t truck: the truck went / the rope at its longest / the car pulled back at most | 0 m / 8.79 m (46%) / 15 m/s² | 0 m / 8.42 m (40%) / 26 m/s² |
| Two parked cars on a slack rope: pushed / handbrakes / a node's move in the last second | none / on / 2 cm | none / on / 0 cm |
| Car towing car, taut: the middle below the line at most / how fast it moves up and down | 0.65 m / 0.36 m/s | 0.37 m / 0.11 m/s |
| A car pulled by hand (grip 3000 N on 1.5 t) | | at most 1.9 m/s² |
| Cost a second, plain Lua 5.4, rope between posts, at 60 / 300 fps | 31 / 159 ms | 6 / 17 ms |
| Game calls a step, a car towing a car at 360 fps | 42 | 37 |

What the harness cannot show: how GTA's own physics answers a push. Its cars are simple (mass, rolling friction, a
handbrake, brakes for a parked truck, a driver holding a speed).

## Testing in game

whip_test's "Rope engines" card (`/test rope`) runs the same scenarios against real GTA cars in both engines, classic
as the baseline, and writes every number to whip_test/rope_results.json (server/tests/92_rope.lua).

## Tests (tests/)

`lua54 tests/run.lua [name ...]` runs the rope's real client files headlessly against a small stand-in world
(tests/harness.lua: a CfxLua-style vector3, natives, entities with mass, a ground and boxes, ray probes), steps them
as client/main.lua does, and checks the numbers. `ROPE_BASE=<a checkout of main>` adds the classic comparison
(tests/trace.lua prints every node of a few classic runs to the last digit). `lua54 tests/syntax.lua <files>` parses
files as CfxLua does (backtick hashes allowed). `lua54 tests/sweep.lua [filter]` runs some 25 scenarios in both
engines looking for what breaks, and flags what looks wrong.

The harness's cars have no grip, brakes or driver in the air, never tip or turn of their own, and never meet on the
ground; nothing is dragged by a rope (client/drag.lua's threads do not run). The tests run under Lua 5.5 too (FiveM
Enhanced): LuaLS's exe is one, `lua-language-server.exe tests/run.lua`.
