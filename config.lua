--[[
    whip_rope settings: a rope item players tie to cars and props, tow with and hang off. The settings most servers
    change are also on /whip → Settings → Rope; the rest are here only.
]]

Config = {}

-- The item

Config.Item = {
    Name = 'rope',              -- the item's key (whip_core's item list)
    Label = 'Rope',
    Weight = 2.0,               -- kg
    MaxStack = 5,

    -- How long coiling a rope back up into an item takes (ms)
    CoilDuration = 3000,

    -- A player who logs out or disconnects with ropes out gets them back as items (false: they are gone)
    GiveBackOnLogout = true,
}

-- Who may do what

Config.Rules = {
    -- Anyone may grab, untie or coil up anyone's rope (false: only its owner; anyone may still hang off it)
    AnyoneCanHandle = true,

    -- Tying a rope to a car needs that car's keys (whip's vehicle keys)
    NeedKeysToTie = false,

    -- A rope can be tied to the map itself: a wall, a rock, the ground (false: only to cars and props)
    TieToMap = true,

    -- How far a player can be from what they tie to (metres)
    Reach = 3.0,
}

-- While you hold an end

Config.Holding = {
    -- The fastest a player may go with a rope end in hand: 'walk', 'jog' (no sprint) or 'sprint'
    Speed = 'jog',

    -- The walk while holding, a movement clipset (this one is /walk's "Trash 2"); 'none': the player's own walk
    WalkStyle = 'missfbi4prepp1_garbageman',
}

-- Dragged along: a player holding a rope whose other end goes away on a car or prop is pulled over and dragged
Config.Drag = {
    Enabled = true,
    Seconds = 3.0,      -- how long the ride lasts before they let go
    MinSpeed = 2.0,     -- m/s: the other end must be going away at least this fast (slower: only pulled from the hands)
    Pull = 6.0,         -- how hard they are pulled after it: m/s for every metre past the rope's length
    MaxSpeed = 18.0,    -- m/s: never pulled faster than the other end plus this
}

-- Debug

Config.Debug = false              -- prints, and the overlay (/ropedebug toggles it for yourself)
Config.DrawDebugLines = false     -- lines between the nodes
Config.DrawDebugSpheres = false   -- a sphere at each node
-- Every this many seconds (and as ropes come and go) the client log gets a line of what whip_rope has alive: ropes,
-- their pieces, stand-ins, anchors, and handles that no longer name anything (to read a crash's log by). 0: never.
Config.LogCensus = 0

-- The rope itself

Config.Rope = {
    -- Length (m) and physics nodes, for ropes put out from now on; keep Length / (SegmentCount - 1) near 0.25 m
    Length = 6,
    SegmentCount = 24,

    -- Most ropes one player may have out at once
    MaxRopes = 5,

    -- Metres from you past which a rope is not simulated on your game (unless you hold it, hang off it or drive its car)
    SimulateRange = 120.0,
}

-- The gap between two nodes, worked out from the two above: change those instead
Config.Rope.SegmentLength = Config.Rope.Length / (Config.Rope.SegmentCount - 1)

-- A petrol pump's hose is set in whip_fuel's config.lua.

-- Physics

Config.Physics = {
    -- The rope engine (also on the settings page; a rope already out switches over where it is):
    --   'classic'  nodes pulled to length by passes, the pull from Config.Coupling (client/classic/)
    --   'verlet'   the same kind of rope, its pull from Config.Coupling
    --   'xpbd'     experimental: the rope and what it is tied to solved together with real masses (Config.Xpbd)
    Solver = 'xpbd',

    -- The most physics steps a second (0: one every frame)
    MaxFps = 0,

    Gravity = vector3(0.0, 0.0, -9.8),

    -- Velocity kept per 1/60 s (1.0 = none lost, 0.9 = heavy damping); per-step numbers here are for a 1/60 s step
    Damping = 0.99,

    -- Constraint passes per step: more = a stiffer rope that stretches less under load
    ConstraintIterations = 16,

    -- A free node's mass (kg); it only weights the constraints
    DefaultNodeMass = 0.5,

    -- How straight the rope must be (end-to-end distance / its length) before it pulls at all
    TautThreshold = 0.95,

    -- A taut rope that is let go springs back a little (snap-back)
    EnergyStorageEnabled = true,
    EnergyAccumulationRate = 0.8,
    EnergyDecayRate = 0.95,
    SnapBackMultiplier = 2.0,
    SnapBackThreshold = 0.3,
}

-- The XPBD engine (Physics.Solver = 'xpbd'; docs/xpbd.md): these replace Coupling, snap-back and the hang weight
Config.Xpbd = {
    -- Substeps per 1/60 s of rope (more: steadier, and costs more on every game near it)
    Substeps = 8,

    -- The rope's own weight (kg a metre)
    RopeMass = 1.5,

    -- It pulls RatedPull newtons at Stretch of its length (0.15 = 15%), then StiffPull more for every metre past it
    Stretch = 0.15,
    RatedPull = 7500.0,
    StiffPull = 36000.0,

    -- The least pull (N) handed to a car or prop; below it the rope only lies on it (a push wakes a parked car)
    MinPull = 75.0,

    -- Past this stretch (0.35: 35% longer) a backstop holds it; a resource's rope with opts.maxStretch uses that instead
    HardStretch = 0.35,

    -- How much of its own wobble the rope swallows each 1/60 s (0: it bounces like a spring; 1: dead).
    Damping = 0.3,

    -- The damper between its two ends: newtons per m/s they come apart or together (a quarter of it coming apart)
    PullDamping = 1050.0,

    -- The share of its pull a stretched rope gives back springing back (1: all of it), up to RatedPull and past it
    Rebound = 0.6,
    StiffRebound = 0.15,

    -- How much it resists bending (0: a floppy rope; 1: a stiff cable or a hose).
    Bend = 0.0,

    -- What a player hanging off it weighs (kg)
    HangMass = 80.0,

    -- The most a player's hand holds with (N); pulled harder for a moment, the rope leaves the hand or drags the player
    Grip = 3000.0,

    -- The hardest the rope pulls (m/s²) on the lighter of the two things it pulls, never less than a 1.5 t car's worth
    MaxAcceleration = 20.0,

    -- Pulled past BreakAt newtons, the rope snaps: the end on the thing pulling it comes loose, for everyone.
    Breaking = false,
    BreakAt = 120000.0,
}

-- Looks

Config.Visuals = {
    RenderProps = true,

    -- How the rope is drawn (also on the settings page):
    --   'segments'  rope pieces (whip_rope_seg), one per gap between nodes, stretched to fit
    --   'gtawhip'   GTA's own rope renderer with whip's textures (no entities)
    --   'gta'       GTA's own rope in one of the game's looks (GtaRopeType)
    --   'poly'      textured triangles drawn every frame (no entities; light baked in, no shadow)
    --   'balls'     a tennis ball per node
    -- A look that will not load falls back: 'gtawhip' to 'gta', 'poly' and 'gta' to 'segments', then to 'balls'.
    Style = 'segments',

    -- 'segments': the piece's model, its own length (m), how thick (1 = 3.5 cm) and how far neighbours overlap
    -- (0: the rounded caps meet on the node)
    SegmentModel = `whip_rope_seg`,
    SegmentModelNoShadow = `whip_rope_seg_ns`,
    SegmentShadows = true,           -- false: the no-shadow model, a little cheaper
    SegmentLength = 0.25,
    SegmentThickness = 1.0,
    SegmentOverlap = 0.0,

    -- 'gta': which of GTA's rope types to pin
    GtaRopeType = 4,

    -- 'gtawhip': the rope type registered with GTA's renderer, textured as the rope pieces (stream/whip_rope_seg.ytd)
    WhipRadius = 0.0175,             -- m (the rope pieces are 3.5 cm thick)
    WhipSections = 8,                -- sides around the rope
    WhipTextureDict = 'whip_rope_seg',
    WhipDiffuse = 'whip_rope_seg_d',
    WhipNormal = 'whip_rope_seg_n',
    WhipDistanceMapping = 8.0,       -- how often the strand pattern repeats along it (a metre)
    WhipUVScaleAround = 1.0,         -- the texture's scale around the rope
    WhipUVScaleAlong = 1.0,          -- and along it
    WhipSpecularFresnel = 0.97,
    WhipSpecularFalloff = 40.0,
    WhipSpecularIntensity = 0.1,     -- shine
    WhipBumpiness = 1.0,             -- how deep the strands look (the normal map)

    -- 'poly': drawn triangles
    PolySides = 2,                   -- 1: a flat strip facing the camera; 2: that strip shaded round; 3-8: a tube
    PolyRadius = 0.0175,             -- m
    PolyFaces = 'both',              -- 'front', 'back' or 'both' (always shows, at twice the triangles)
    PolyBrightness = 1.0,            -- the light baked into it (1: about as the rope pieces look by day)
    PolyDistance = 60.0,             -- m: not drawn further from the camera than this
    PolyTextureDict = 'whip_rope_seg',
    PolyTexture = 'whip_rope_seg_d',
    PolyLaysPerMetre = 8.0,          -- how often the strand pattern repeats along it

    -- 'balls'
    PropModel = `prop_tennis_ball`,   -- a prop per node (backticks = its hash)
    RotateProps = false,              -- turn each prop along the rope (not needed for a ball)

    -- Points drawn per gap between nodes, along a smooth curve (all styles): 1 the nodes only
    SplineSamplesPerSegment = 1,
}

-- The world

-- What a rope collides with: the map always; turning the others off saves work, and the rope passes through them
Config.WorldCollision = {
    CheckSpacing = 2,         -- check every Nth node (2 = every other; the ends always)
    GroundOffset = 0.05,      -- how far above the ground a node rests (m)
    GroundFriction = 0.7,     -- 0 = slides freely, 1 = stops dead
    WallOffset = 0.06,        -- how far from a wall a node stays (m)
    Props = true,             -- props and objects (bins, crates, fences); a resource's rope can set its own
    Vehicles = true,          -- cars; a resource's rope can set its own
    -- How a node finds the ground: 'rays' (a ray down every step) or 'grid' (looked up once per 25 cm and kept)
    Ground = 'rays',
}

-- Ropes against each other (client/contact.lua): one laid over another rests on it instead of passing through
Config.RopeContact = {
    Enabled = true,           -- false: ropes pass through each other (also on the settings page)
    Gap = 0.04,               -- how close two ropes come (m): about the rope's thickness
    Slide = 0.85,             -- the share of their slide along each other kept per 1/60 s (1 = slippery, 0 = they catch)
    -- Ropes take each other's weight: a rope caught on another pulls what it is tied to along that bent path
    Carry = false,
}

-- People walking or running through the rope push it about (players and NPCs alike)
Config.PlayerInteraction = {
    Enabled = true,           -- false: people walk straight through a rope (holding and hanging work either way)
    Radius = 0.5,
    WalkForce = 1.5,
    RunForce = 3.0,
    RagdollForce = 5.0,
    PedCacheInterval = 300,   -- ms between looks at who is about
}

-- Explosions throw it
Config.ExplosionInteraction = {
    Enabled = true,
    Radius = 15.0,
    Force = 20.0,
    Falloff = true,
}

-- Ends and hanging

Config.Grab = {
    GrabRadius = 1.5,   -- metres from an end its prompt is offered within
}

-- Gripping a rope anywhere along it (client/grip.lua): standing, one node held in the hand, both sides hanging from it.
-- The part of the rope to a tied end is a leash: no further from that end than the rope between it and the hand.
-- A resource offers the grip (export GripRope); a rope whose ends may not be taken (take = false) may not be gripped.
Config.Grip = {
    Enabled = true,
    Reach = 1.6,        -- m from the hand to the rope
    Bone = 57005,       -- the hand (SKEL_R_Hand)
    LetGoKey = 73,      -- X
    -- The leash: the rope between the end and the hand, times this. Over 1 the hand stretches the rope, and hanging off
    -- it from there lets the stretch fling the body (1.05 threw it 2 m up in tests/run.lua grip_to_hang)
    LeashSlack = 1.0,
    HoldWalk = true,    -- gripping walks as holding an end does (Config.Holding: its walk, closed fist, and top speed)
}

-- The rope drawn through the fist that holds it (climbing, hanging, holding an end or gripping it): drawing only
Config.Hands = {
    Enabled = true,
    Hang = true,        -- hanging or climbing
    Hold = true,        -- holding an end, or gripping it along its length
    GripRadius = 0.024, -- m: the rope's radius plus half a finger (as the climb animation was made)
    MaxSnap = 0.6,      -- m: a hand further than this from the rope does not pull it to itself
    Bend = 0.35,        -- m along the rope either side of the fist that bends with it (0: one point, a sharp corner)
}

Config.PlayerHang = {
    Enabled = true,
    GrabRadius = 1.5,   -- metres from the rope its Hang prompt is offered within
    -- How heavy a hanging player is to the rope's solver (kg); keep it small, or the rope stretches like a bungee
    SolverMass = 5.0,
    -- Extra pull down on the node they hang from, in g, so the rope sags under them
    ExtraWeight = 2.0,
    -- Shot while hanging: they let go and fall, limp for ShotRagdollMs (false: a hanging player can't be hurt)
    ShotKnocksOff = true,
    ShotRagdollMs = 3000,

    -- Every hang starts in the climbing pose, both hands on the rope (as a resource's `steady` hang does); the rope
    -- swaying hard under them (Climb.Sway) makes them hang as Style says. false: only `steady` hangs start so
    Steady = false,
    -- How a hanging player looks: 'ragdoll' (GTA's body physics, hanging by the right hand) or 'animation' (a loop)
    Style = 'ragdoll',
    -- The ragdoll's behaviour: 'balance' (keeps trying to find its feet), 'relax' (limp) or 'script' (not for online use)
    RagdollTask = 'balance',
    -- The hand on the rope: 'free', 'settle' (free until the arm swings up the rope, then held) or 'locked' (held at
    -- its angle as it grabs)
    Hand = 'free',
    -- The point it hangs from: 'frozen' (put on the rope every frame) or 'driven' (pushed after it, looser)
    Point = 'frozen',
    -- Which bone numbering of the hand the hold uses: 'ped' (correct) or 'ragdoll'
    TieBone = 'ped',
    -- GTA's Euphoria "grab" and "dangle" message numbers (0: not sent, and only the right hand holds)
    GrabMessage = 0,
    DangleMessage = 0,
    -- With the grab on: 'right' or 'both' hands on the rope
    GrabHands = 'right',

    -- Climbing the rope you hang from: forward climbs up it, back climbs down. "Up" is the way along the rope that
    -- rises from where you hang; on a level stretch, the way you look. The ends are never climbed onto.
    Climb = {
        Enabled = true,
        UpSpeed = 0.6,      -- m/s along the rope
        DownSpeed = 1.2,    -- m/s along the rope
        -- Still this long (ms), the body goes back from the climb animation to its Style above (with HoldPose: only
        -- once the rope also sways, below)
        SettleMs = 1000,
        -- A climber who stops holds the climbing pose, hands on the rope, rather than going back to its Style. Only
        -- the rope swaying under them (Sway) makes them hang as Style says again; climbing again takes the pose back.
        HoldPose = true,
        -- m/s: where they hang moving this fast (a tied end moved, a car or helicopter pulling it, a swing) for
        -- SwayMs, a still climber loses the pose. false: never; they swing in the pose, both hands on the rope (only
        -- a shot or letting go makes them limp)
        Sway = false,
        SwayMs = 300,
        -- In the pose, the body hangs along the rope above their hands, not upright: it leans as the rope swings,
        -- eased over LagS seconds (its inertia), never more than MaxDeg from upright. false: always upright
        Lean = { MaxDeg = 50.0, LagS = 0.15 },
        -- Climbing tires (false: it never does). A full bar climbs UpCost a metre up and DownCost a metre down
        -- (100 = full): as set, 50 m up and 50 m down on one bar. Empty, they can only climb down. It fills again
        -- at Regen a second while off the rope.
        Stamina = { UpCost = 1.4, DownCost = 0.5, Regen = 10.0 },
        -- How often a climbing player's game tells the server where on the rope it is (ms); other games ease
        -- between what they are told
        SendMs = 200,
    },
    -- Swinging on the rope you hang from: holding sprint, the move keys push where you hang the way they point from
    -- the camera, so the rope swings; let go and it swings on and settles. A swing keeps the climbing pose.
    -- Grabbing a rope in the air: jumping or falling past one, the interact key takes hold of the node nearest the
    -- hands (prompts are not offered in the air, so this is the key alone)
    AirGrab = {
        Enabled = true,
        Radius = 1.4,       -- m from the hands to the rope
        HandsUp = 0.5,      -- the hands: this far above the ped's centre
        Key = 38,           -- E (INPUT_PICKUP)
    },
    Swing = {
        Enabled = true,
        Push = 3.0,         -- m/s² given to where you hang, the way the keys point
        MaxSpeed = 3.5,     -- m/s: where you hang going this fast, the keys push no more
        -- How often a swinging player's game tells the server the way (ms), and as it changes
        SendMs = 150,
    },
}

-- Pulling (the rope tows what it is tied to). Pulls are the acceleration they give a BaseMass (1.5 t) car, in m/s².

Config.Coupling = {
    Enabled = true,

    -- How far the rope stretches easily, as a share of its length added (0.15: a 6 m rope to 6.9 m)
    ElasticStretch = 0.15,

    -- Its pull at that stretch (m/s²)
    ElasticPull = 5.0,

    -- How the pull grows over that stretch: 1 evenly, higher softer at first
    ElasticCurve = 1.0,

    -- Pull added per metre past ElasticStretch (m/s²), up to MaxAcceleration
    StiffPull = 24.0,

    -- How that climb grows: 1 evenly, higher gentle at first and steeper the further it goes
    StiffCurve = 1.0,

    -- Share of its pull the rope gives back while springing back (0-1)
    Rebound = 0.6,

    -- The same past the easy stretch
    StiffRebound = 0.15,

    -- Pull taken away per m/s the ends close in, so it does not slingshot (m/s² per m/s)
    Damping = 0.7,

    -- The share of Damping used while the rope is stretching (towing always stretches it)
    YankAbsorb = 0.25,

    -- The damping may raise the pull to at most this times the rope's own
    MaxDampingBoost = 1.5,

    -- How fast the pull follows changes per step (0-1): up quickly, down gently
    ForceRise = 0.5,
    ForceFall = 0.3,

    -- The rope's strongest pull before the backstop (m/s²), measured on the lighter end
    MaxAcceleration = 20.0,

    -- The most the rope may accelerate any one vehicle (m/s²)
    VehicleMaxAcceleration = 60.0,

    -- The most the rope may accelerate a prop (m/s²)
    PropMaxAcceleration = 20.0,

    -- The backstop: past this share of its length added (1.0: a 6 m rope at 12 m) it pulls harder, up to BackstopPull
    MaxStretch = 1.0,

    -- How hard the backstop pulls at most (m/s²)
    BackstopPull = 40.0,

    -- Over how many metres past the backstop that pull comes in
    BackstopRamp = 0.5,

    -- A rope with a hard length (a pump's hose): how much faster (m/s) what it drags comes back inside the length
    HardCatchUp = 2.0,

    -- The most a rope with a hard length stretches, as a multiple of its hard stretch (2: 30% becomes 60%)
    HardCeiling = 2.0,

    -- Pull back: a stretched rope nothing holds open draws its ends back to slack (false: it stays stretched)
    PullBack = true,
    ReturnSpeed = 3.0,     -- m/s, at most
    ReturnRate = 1.0,      -- m/s for each metre stretched
    ReturnAccel = 6.0,     -- m/s², how fast it builds
    ReturnPull = 30.0,     -- m/s², the most it uses to get a braked car moving

    -- A towed car nobody is driving rolls freely: its handbrake is let off while the rope pulls it
    FreeRolling = true,

    -- No pull for this long after an end is tied (ms), so the rope settles first
    AttachGraceMs = 400,

    -- The most a player holding the other end pulls a car or prop by hand (m/s²).
    HandPull = 2.0,

    -- A car on its wheels keeps only GroundLift of an upward pull; a rope steeper than SteepRope lifts it properly
    GroundLift = 0.15,
    SteepRope = 0.7,

    -- The car every pull above is for, and the mass assumed when unknown (kg)
    BaseMass = 1500.0,
}

-- Who moves what a rope pulls: the player pulling it (driving the car at one end, or holding it) is given it, so it
-- follows their car at once (false: whoever GTA picked moves it)
Config.Keep = {
    Enabled = true,
    SplitRelease = 0.5,   -- m/s: two driven cars on one rope closing faster than this get no pull back
    GuessShare = 1.0,     -- the other driven car is guessed ahead by this share of the lag (0: where it is seen)
    AircraftTwist = 0.1,  -- with an aircraft at one end: each pulled this share from its middle to its tie point
}

-- Keeping every game's rope alike

Config.Sync = {
    -- The rope's owner sends where a few key nodes are (someone hanging, a fast loose end)
    DriftEnabled = true,
    DriftRateMs = 250,
    DriftLerp = 0.25,   -- how hard other games pull theirs toward it (0-1)
}
