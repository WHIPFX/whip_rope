# The XPBD rope (Config.Physics.Solver = 'xpbd')

whip_rope has two rope engines. **Classic** (the original) moves the nodes with Verlet steps and pulls them to length
with repeated passes; how hard a rope pulls on what it is tied to is a separate, tuned model (Coupling.ElasticPull,
the backstop, the pull back, the snap-back's stored energy). **XPBD** (extended position-based dynamics) solves the
rope and what it is tied to together, with real masses, so the pull, the stretch limit, the snap-back and the tension
all come out of the one solve. Owners pick one in /whip → Settings → Rope → Rope engine; each engine's own settings
show only while it is picked. Every game uses the server's choice, and a rope already out switches over in place.

## What XPBD does each step (client/xpbd.lua)

1. **Begin.** The ends are read as classic reads them (Rope.AnchorThisFrame). Each node's speed is taken from its
   last move (position - previousPosition over the last step), so the two engines share one node format and a rope
   can switch engines between steps. A car or prop at an end joins the solve as a body: a node with the thing's
   mass, starting at the tie point with the thing's own speed (GTA keeps the thing's gravity, wheels and brakes, so
   the rope gives the body none). A hand, a spot on the map, a frozen prop, a thing another game moves, or one
   that is wedged is a fixed point (no mass to the solve), moved smoothly from last frame's place to this one's.
2. **Substeps** (Xpbd.Substeps, one pass each). Gravity and air damping, then every constraint once:
   - **links**: each link resists stretching with the rope's compliance (1 / stiffness), squashing much more softly
     (a rope, not a rod);
   - **bend** (optional): a link pair resists folding (a stiff cable, a hose);
   - **tether**: the two ends may never be further apart than the rope's hard limit (its length × 1 + HardStretch);
     this carries a heavy pull straight between two bodies, so a chain of light nodes never has to;
   - **reach**: no node is further from a fixed end than the rope between them allows at the hard limit.
   Each constraint keeps its Lagrange multiplier λ; λ / h² is the force it carries, in newtons.
3. **World.** Speeds are written back as previousPosition, and classic's ground, wall, car and people collision runs
   unchanged (client/collision.lua), once per step.
4. **Ends.** A body's change in speed over the step is the rope's pull on it: handed to GTA (ApplyForceToEntity,
   or SetEntityVelocity for a prop), by the game that moves that thing only, as classic does. The tension at each end
   (the end link's and the tether's force) is kept as rope.originTension / rope.tailTension (N) and as PullN for
   everything that read classic's pull.

## What XPBD replaces in classic

| Classic | XPBD |
|---|---|
| ConstraintIterations passes per step, stiffness that depends on them | Substeps; stiffness is a setting of its own (Stretch at the rated pull) |
| ElasticPull / StiffPull / ElasticCurve curve on the straight-line stretch | link and tether compliance: the pull is the solve's force |
| Damping / YankAbsorb / Rebound / StiffRebound / ForceRise / ForceFall | constraint damping (Xpbd.Damping): energy is lost in the rope, as a real rope loses it |
| MaxAcceleration / VehicleMaxAcceleration ceilings on a tuned force | real masses; only a safety cap on what GTA is handed in one frame |
| the backstop (MaxStretch, BackstopPull) and the hard length (opts.maxStretch) | the tether's hard limit (HardStretch, or the rope's opts.maxStretch) |
| the pull back (ReturnRate / ReturnSpeed ...) | the rope's own elasticity (a towed car rolls back as the rope relaxes) |
| the snap-back's stored energy | the same elasticity: a stretched rope let go springs back by itself |
| ComputeRopeTension (stretch of the straight line) | λ: the force each link and the tether carry |
| a hanging player as ExtraWeight gravity on a 5 kg node | the node carries the player's weight (Xpbd.HangMass) |
| a held end leaving the hand / a drag starting past ElasticStretch | the rope's pull at the hand over Xpbd.Grip (N) |

What stays the same in both: who moves what (the network owner), the guess of where another game's end is by now,
the line halfway between two games' views, a car pulled along the ground rather than lifted, free rolling, the
aircraft twist, collision, ropes against each other, sync, the look.

## Tests (tests/)

`lua54 tests/run.lua` runs the rope's real client files headlessly against a small stand-in world (tests/harness.lua:
natives, entities with mass, a ground and boxes), with both engines, and checks the numbers: sag, tension against
weight, towing, snap-back, a hanging player, frame-rate independence, switching engine mid-rope, nothing NaN.
