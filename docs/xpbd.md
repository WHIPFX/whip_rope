# The XPBD rope (Config.Physics.Solver = 'xpbd')

whip_rope has two rope engines. **Classic** (the original) moves the nodes with Verlet steps and pulls them to length
with repeated passes; how hard a rope pulls on what it is tied to is a separate, tuned model (Coupling.ElasticPull,
the backstop, the pull back, the snap-back's stored energy). **XPBD** (extended position-based dynamics) solves the
rope and what it is tied to together, with real masses, so the pull, the stretch limit, the snap-back and the tension
all come out of the one solve. Owners pick one in /whip → Settings → Rope → Rope engine; each engine's own settings
show only while it is picked. Every game uses the server's choice, and a rope already out switches over in place.

## What XPBD does each step (client/xpbd.lua)

The step keeps classic's four parts (Rope.StepBegin / StepSolve / StepWorld / StepEnds, each handing over to
Rope.Xpbd when it is the engine), so client/main.lua's loop and client/contact.lua's ropes-against-each-other drive
both the same way. Rope.SolvePasses() is classic's passes or XPBD's substeps.

1. **Begin.** The ends are read as classic reads them (Rope.AnchorThisFrame). Each node's speed is taken from its
   last move (position - previousPosition over the last step), so the two engines share one node format and a rope
   can switch engines between steps. A car or prop this game moves joins the solve as a **body**: a node with the
   thing's mass, starting at the tie point with the thing's own speed (GTA keeps the thing's gravity, wheels and
   brakes, so the rope gives the body none). A spot, a frozen prop or a thing another game moves (where it is by now,
   on the line the two games share) is **fixed**: no mass to the solve, moved smoothly from last step's place to this
   one's. A hand is fixed too, but pulls with at most its **grip**. The rope's own nodes weigh Xpbd.RopeMass per
   metre; the node a player hangs from weighs Xpbd.HangMass more.
2. **Substeps** (Xpbd.Substeps, one pass each). Gravity and the air's damping, then every constraint once, each with
   its own compliance (1 / stiffness; EA = RatedPull / Stretch is the force that would stretch the rope its own
   length again):
   - **links**: each link resists stretching with compliance link / EA, and squashing only a little (a rope, not a
     rod). While both ends are held the links take the rope's present stretch as their length, so they shape the
     rope while the tether carries the load;
   - **bend** (Xpbd.Bend > 0): a pair of links resists folding (a stiff cable, a hose);
   - **reach**: no node further in a straight line from a fixed end than the rope between them, with the rope's
     compliance for that length, and never past the hard stretch. A straight line is never longer than the rope, so a
     slack or draped rope is left alone; a taut one carries a heavy node (a hanging player) straight to the end;
   - **tether** (both ends held): elastic past the rope's length (compliance L / EA), rigid past its hard stretch
     (Xpbd.HardStretch, or a resource's opts.maxStretch: classic's backstop and hard length in one). It carries a
     heavy pull straight between two bodies, which a chain of light nodes cannot in one pass;
   - **damping**: Xpbd.Damping of the speed along every stretched link and the tether, per 1/60 s.
   A hand's grip is one budget per substep shared by every constraint on it (Grip × h²): past it, the rope runs on.
   Every constraint's multiplier λ on an end is added up as the impulse through that end, pulls and pushes alike.
3. **World.** Speeds are written back as previousPosition (no node faster than 40 m/s), and classic's ground, wall,
   car and people collision runs unchanged (client/collision.lua), once per step.
4. **Ends.** A body's change in speed over the step is the rope's pull on it: handed to GTA (Rope.Phys.push, or
   SetEntityVelocity for a prop) by the game that moves it, at most Xpbd.MaxAcceleration × dt in one step. Between two
   driven cars on one rope it is still a strap (Keep.SplitRelease). Each end's impulse over the step is its tension
   (rope.originTension / rope.tailTension, N, also PullN for everything that read classic's pull). A hand at its grip
   counts up rope.originGripFor / tailGripFor (client/drag.lua drags the player or lets go). Past Xpbd.BreakAt, with
   Xpbd.Breaking on, the rope snaps at the end this game pulls with (whip_rope:snap; the server lets it go everywhere).

## What XPBD replaces in classic

| Classic | XPBD |
|---|---|
| ConstraintIterations passes, a stiffness that depends on them | Substeps; stiffness is a setting of its own (Stretch at the RatedPull) |
| ElasticPull / StiffPull / ElasticCurve on the straight-line stretch | link, reach and tether compliance: the pull is the solve's force |
| Damping / YankAbsorb / Rebound / StiffRebound / ForceRise / ForceFall | Xpbd.Damping along stretched constraints |
| MaxAcceleration / VehicleMaxAcceleration ceilings on a tuned force | real masses; MaxAcceleration only as a safety net on what GTA is handed |
| the backstop (MaxStretch, BackstopPull) and the hard length (opts.maxStretch) | the tether's and reach's hard stretch |
| the pull back (ReturnRate / ReturnSpeed ...) | the rope's own elasticity |
| the snap-back's stored energy | the same elasticity: a stretched rope let go springs back by itself |
| ComputeRopeTension (stretch of the straight line) | the impulse through each end (N) |
| a hanging player as ExtraWeight gravity on a SolverMass node | the node carries HangMass |
| HandPull, and a drag / let-go past ElasticStretch | Grip (N): the hand's pull capped in the solve, drag / let-go at the grip |

Kept, in both engines: who moves what (the network owner), the guess of where another game's end is by now, the line
halfway between two games' views, a car pulled along the ground rather than lifted, free rolling, the aircraft twist,
collision, ropes against each other, sync, the look.

## Measured (tests/run.lua, 24 nodes, 6 m, defaults)

| | Classic | XPBD |
|---|---|---|
| Hanging rope, stretch | 0.70% | 0.00% |
| Hanging rope, tension at the top vs its weight (88.3 N) | not known | 88.1 N |
| Rope between posts, what the posts hold vs its weight (84.5 N) | not known | 84.3 N |
| Player (80 kg) on a rope between posts: posts hold vs 869 N | not known | 867 N, steady (moves under 1 mm) |
| Car held by a post, engine pushing 7500 N: tension | not known | 7500 N |
| Car towing car at 10 m/s: speed gap after 8 s | 0.09 m/s | 0.00 m/s |
| Same tow at 30 / 60 / 144 fps | | 9.94 / 9.93 / 9.93 m/s |
| A car pulled by hand (grip 3000 N on 1.5 t) | | at most 1.9 m/s² |
| Cost of a step (plain Lua 5.4, rope between posts) | ~520 µs (16 passes) | ~195 µs (8 substeps) |
| Classic on this branch vs main | identical to the last digit | |

What the tests can't show: how GTA's own physics answers a push (the harness's cars are simple: mass, rolling
friction, a handbrake and a driver holding a speed). The forces handed to GTA are the same kind classic hands it
(ApplyForceToEntity as a change in speed), so it should feel alike; the numbers above say what the rope asks for.

## Tests (tests/)

`lua54 tests/run.lua [name ...]` runs the rope's real client files headlessly against a small stand-in world
(tests/harness.lua: a CfxLua-style vector3, natives, entities with mass, a ground and boxes, ray probes), steps them
as client/main.lua does, and checks the numbers. `ROPE_BASE=<a checkout of main>` adds the classic comparison
(tests/trace.lua prints every node of a few classic runs to the last digit). `lua54 tests/syntax.lua <files>` parses
files as CfxLua does (backtick hashes allowed).
