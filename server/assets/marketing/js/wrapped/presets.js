/*
 * Tuist Wrapped: the world, as data.
 *
 * The page is one cloud of particles in a 3D world. Each page section names
 * a stop (`data-scene`): a formation the particles take there (a generator
 * from scenes.js and its parameters), where that formation stands, the
 * camera that looks at it and the lamp that lights it. Scrolling morphs the cloud from one stop's
 * formation into the next and moves the camera between them, so sections
 * change by the same particles rearranging, never by cutting.
 *
 * The playground (`/wrapped?playground`) edits a copy of these values live
 * and copies them back out as JSON, so what is tuned in the browser is what
 * ships: paste the result over RENDER and PLACES.
 */

export const RENDER = {
  // How many particles the cloud has (device tiers scale it down).
  particles: 1000000,
  // Vertical field of view in degrees, and how much it widens mid-flight.
  fov: 55,
  travelFov: 16,
  // Point diameter in CSS pixels at three world units from the camera.
  pointSize: 1.05,
  // Overall brightness of the points.
  exposure: 1.05,
  // Share of the particles to draw.
  density: 1,
  // Depth of field: blur diameter in screen heights per unit of defocus
  // (1 / distance - 1 / focus), and the largest blur disc, in screen heights.
  aperture: 0.004,
  maxBlur: 0.02,
  // Distance fog: how fast points dim past `fogStart` world units.
  fog: 0.05,
  fogStart: 3,
  // How far points drift at rest (world units), and how fast.
  wave: 0.035,
  waveSpeed: 0.18,
  // Slow camera sway at rest, in world units.
  sway: 0.1,
  // Camera shift toward the pointer, in world units at the screen edge.
  parallax: 0.22,
  // How far behind its surface a formation's solid body starts to hide
  // things, in world units (the racks' minis, see rackSolids in
  // scenes.js). A body's own particles drift, and scrolling hands them to
  // the flow field: this is how far under the surface one may sink and
  // still be seen. Too little, and a rack goes black in patches while the
  // page scrolls; too much, and the next mini shows through.
  bodyDepth: 0.3,
  // The water under a funnel's particles stands in the rays' light too:
  // a wave between where the rays start and a place keeps them off it, in
  // the air and on the water behind. So do the letters of the title, in
  // the air alone (see BEAM_FS).
  // `shadowSlack` is how far behind the water's surface its shadow starts,
  // in world units: too little, and the water shades itself in stripes;
  // too much, and a low wave casts no shadow. `shadowSide` is which side
  // of the water stands in the way: 1 the side that faces the rays from
  // inside the funnel (they come in through the wall behind them), -1 the
  // other, 0 neither.
  shadowSlack: 0.06,
  shadowSide: 1,
  // How far the pointer swings the lamp and the rays: the share of the way
  // from where a beam is aimed to the place under the pointer (0 leaves
  // the lights where they are, 1 keeps a beam on the pointer).
  lightPointer: 0.5,
  // Pointer push on nearby points: strength and radius, in screen heights.
  pointerForce: 0.03,
  pointerRadius: 0.2,
  // How quickly the camera catches up with the scroll position (1/s).
  damping: 4,
  // Seconds the first formation takes to appear.
  intro: 3.2,
  // Morphs between formations. `stagger` is the share of a morph over which
  // particles set off one after another, in the order the next formation
  // fills up, and `flight` the shares the shortest and the longest flight
  // take (the first to leave have the least way to go). The camera passes
  // no particle on its way to the next stop: one still in place when the
  // camera comes within `lead` world units of it leaves then. Together
  // they keep a formation standing around the camera until it gets there,
  // while its far end is already taking the next one's shape. `turbulence`
  // is how far particles tumble off course on the way, in world units;
  // `swirl` (1 or -1) is the way they circle the axis.
  stagger: 0.9,
  flight: [0.3, 0.55],
  lead: 1.3,
  turbulence: 0.22,
  swirl: 1,
  // The veil: how strongly the cloud in front of a title hides its letters,
  // and how far one point's shadow spreads, in screen heights.
  veil: 0.12,
  veilSize: 0.012,
  // The flow field: a noise field that picks up patches of the cloud and
  // carries them off, after which each particle comes back to its place.
  // `fieldIdle` and `fieldScroll` are the share of the cloud that
  // flows at rest and at full scroll speed (0 none, 1 all of it);
  // `fieldPointer` is what the pointer adds around itself. `fieldStrength`
  // is the speed in world units per second, `fieldFrequency` how tightly
  // the field curls, `fieldSpeed` how fast it changes shape, and
  // `fieldDecay` how many such outings a particle makes per second.
  fieldIdle: 0.3,
  fieldScroll: 0.95,
  fieldPointer: 0.6,
  fieldStrength: 0.3,
  fieldFrequency: 0.8,
  fieldSpeed: 0.12,
  fieldDecay: 0.4,
  // What else scrolling does to the cloud. Per screen scrolled:
  // `scrollSpin` radians about the axis (back again when scrolling up). At
  // full scroll speed: the drift grows `scrollWave` times larger and faster
  // and the lens widens by `scrollFov` degrees.
  scrollSpin: 0.5,
  scrollWave: 2.5,
  scrollFov: 7,
  // How a particle is drawn: 1 as a solid grain that hides what is behind
  // it, or 0 as a soft point that adds its light to what is behind it,
  // which reads pointSize, aperture, maxBlur and the veil instead of the
  // grain values.
  solid: 1,
  // A solid grain: `grain` is its diameter in world units, `grainMax` the
  // largest it is drawn, in screen heights, however close it comes, and
  // `grainLight` its brightness; above 1, the brightest grains are clipped
  // to white. Most grains are drawn at about half of `grainMax` and a few
  // at all of it, which gives the sizes measured on Shopify's Spring '26
  // Edition: typically 0.002 screen heights across, from 0.001 to 0.003
  // (2.4 CSS pixels on a 1170 pixel high window, from 1.2 to 3.5).
  // A grain is a thing in the world, so it is smaller the further off it
  // is: one nearer than 2.3 units is drawn at `grainMax`, which is the
  // size of the grains around the camera in the first place, and one
  // further off is smaller. A place the camera looks at from further off
  // than that says how many times as far its grains keep their full size
  // (`grainReach` on the place, 1 without it), so that they are the size
  // of the first place's, and stay that size as the camera comes nearer.
  // Such a place has no lens either (`lens: 0` on the place): no grain of
  // it turns into a disc or shrinks as it comes close to the camera.
  grain: 0.009,
  grainMax: 0.0038,
  grainLight: 2.2,
  // The dust on a funnel's water: the grains too fine and too many to be
  // particles, drawn on the surface under them and lit by the same lamp.
  // `dust` is the share of the surface's cells that hold a speck on a
  // crest (0 none) and `dustTrough` the share of those a trough keeps,
  // `dustLight` how bright a speck is, and `dustCell` how many pixels wide
  // a cell is at least: smaller is finer dust.
  dust: 0.55,
  dustTrough: 0.08,
  dustLight: 3.2,
  dustCell: 3.5,
  // The lens, for solid grains. One nearer than `focusNear` world units is
  // out of focus and becomes a soft disc, `lensBlur` screen heights wide
  // per unit of defocus (1 / distance - 1 / focusNear) and `lensMax` at
  // most. `discs` is the share of the particles that blur this way; the
  // others shrink away as they lose focus, and the black water under them
  // opens, so the foreground is discs with the tunnel showing through.
  // `discLight` is how much of its light a disc keeps as it spreads, and
  // `discCover` how much of what is behind it it hides (0 adds its light to
  // it, 1 covers it).
  focusNear: 1.5,
  lensBlur: 0.028,
  lensMax: 0.04,
  discs: 0.35,
  discLight: 1.8,
  discCover: 0.35,
  // The lamp, the world's one light. Every place says where it stands and
  // where it points (see `lamp` in PLACES); these are how grains take its
  // light. `lampSpill` is the share of the light that falls outside the
  // beam, `lampFill` the share that reaches a face turned away from the
  // lamp, `lampFlash` how bright the flash of a grain that mirrors it into
  // the lens is, and `lampRough` how far grains are turned from the
  // surface they lie on (0 not at all), which is what makes some of them
  // flash. `lampShadow` is how dark the shadow is that a funnel's wave
  // casts on the water behind it (0 none, 1 black). Grains read as lit,
  // not as lights of their own, while their brightness follows the lamp:
  // keep the flash and the roughness low, and `grainLight` low enough that
  // only the middle of the beam reaches white.
  lampSpill: 0.5,
  lampFill: 0.3,
  lampFlash: 0.25,
  lampRough: 0.08,
  lampShadow: 0.6,
  // The rays, a place's second light (see `rays` in PLACES): light that
  // comes in shafts, through gaps that drift. `rayAir` is how bright the
  // shafts are in the air, from `rayNear` world units in front of the
  // camera to `rayFar`, and `rayPatch` how bright the patch of light is
  // where a shaft lands on the water, as a share of the lamp's light, and
  // `rayShade` how much of the lamp's light the water between two shafts
  // loses (0 none): the lamp alone lights the water nearly white, so it is
  // the shade that makes the patches show.
  // `rayCount` is how many shafts there are across the rays, `rayDark`
  // the share of them that is dark (the higher, the fewer and thinner the
  // shafts), `raySoft` how soft the edge of a shaft is (near 0 a hard
  // edge; at a half and above the shafts melt into one another, which
  // reads as diffused light) and `rayDrift` how fast the gaps move. The
  // world stays dark: the air shows only where a shaft passes, so keep
  // `rayAir` low, or the shafts run into one grey haze. Wide, far-reaching
  // rays light much more air than narrow ones: 0.5 is plenty for the
  // vortex's, where 1 washes the screen grey.
  // rayAir: 0.5,
  rayAir: 0,
  rayPatch: 1.3,
  rayShade: 0.45,
  raySoft: 0.6,
  rayCount: 9,
  rayDark: 0.45,
  rayDrift: 0.03,
  rayNear: 0.5,
  rayFar: 7,
  // How far the light reaches into a formation that is laid out ahead of
  // time (the rings; a place may have a `dusk` of its own instead): all of
  // it is lit within `duskNear` world units of
  // the camera and none of it beyond `duskFar`. The end of the way to the
  // next stop is dark, and what is there comes out of the dark as the
  // camera closes in, while its last particles are still arriving.
  duskNear: 3.9,
  duskFar: 5.2,
  // The glow of the lit cloud, the light its grains scatter into the air
  // around them: how much of it is added close around the grains, and how
  // much far around them (0 none). It is what makes a lit wave read as a
  // body of light, where grains alone are white dots on black.
  glow: 0.2,
  glowWide: 0.35,
};

export const PLACES = {
  // The hero: the inside of a whirlpool, a funnel of ocean swell with the
  // title hanging in it. Its eye is dark; scrolling flattens the funnel
  // into the growth rings.
  vortex: {
    generator: "maelstrom",
    position: [0, 0, 0],
    // Stretch applied after the spin, and the x stretch on tall screens,
    // where the world is seen through a slit.
    scale: [1.5, 1, 1],
    portraitScaleX: 0.75,
    // Funnels only: how far it is turned about its axis, in radians, which
    // decides which of its waves stands where on screen.
    turn: 2.03,
    // Funnels only. The water runs through waves that stay where they are:
    // `stream` is how far its particles run down the funnel a second, in
    // lengths of it, and how far they circle it, in radians (the funnel
    // twists, so running down it already carries them around; this adds to
    // it). Scrolling a screen carries them as far as `streamScroll` seconds
    // would: on when scrolling down, back when scrolling up.
    stream: [0.01, -0.025],
    streamScroll: 10,
    // Funnels only: the purple streak, a ribbon of purple water that runs
    // down the funnel with the stream. `width` is the share of the way
    // around the funnel it takes up and `at` where around the funnel it
    // runs, in radians. The water is all white at first: the streak starts
    // at the mouth `after[0]` seconds after the page has loaded, and has
    // grown into the eye by `after[1]`. `light` is the light it gives off
    // of its own, as a share of a fully lit grain's, which keeps it one
    // unbroken ribbon through the parts of the funnel the lamp leaves dark.
    streak: { width: 0.1, at: 5.5, light: 0.45, after: [3, 9] },
    // Funnels only: where along it (0 mouth, 1 eye) the light dies. The
    // particles run down the lit part and start over at the mouth where
    // the light is dead. The rest of the funnel stays in the dark, and is
    // what the next formation takes first (see `bark` in the rings).
    dark: [0.58, 0.78],
    // Funnels only: how far through the morph into the next formation the
    // dark end of the funnel holds on before it leaves (0 to 1). It has
    // the shortest way to go: let go at once, it stands there finished
    // long before the camera and the rest of the funnel arrive.
    hold: 0.4,
    // Brightness of this formation, times RENDER.exposure.
    exposure: 1,
    // The lamp, a spotlight: where it stands and what its beam is aimed at,
    // both from the camera's station (to its right, above it, ahead of it,
    // in world units), the distance at which its light has halved, and the
    // angle from the middle of its beam to its edge, in degrees. It hangs
    // on the funnel's axis, a little ahead of the camera, and shines into
    // the eye, so it lights the wall all the way around and its light
    // grazes it: the face of a ridge turned to the lamp is lit, the hollow
    // behind it is not, and the ridges between the camera and the lamp
    // catch it as a rim. A lamp by one wall leaves the opposite half of
    // the funnel dark; one at the camera lights every face alike, which
    // looks flat.
    lamp: { position: [0.25, 0.35, 1.3], aim: [0.25, 0.35, 7], reach: 3, beam: 89 },
    // The rays: light that comes in shafts (see `rayAir` in RENDER), laid
    // out like the lamp, and how bright it is here (`light`, 0 none). They
    // start above the funnel, a little ahead of the camera and to its
    // left, above the top of the screen, and point down and on into the
    // funnel, like the sun through the top of a wave. They are wide and
    // reach far, so their soft shafts come down across the whole picture
    // and land on the waves as patches of light. A source inside the
    // screen with a short reach gathers all the shafts into one fan in
    // the eye, which looks like a lamp hung there.
    rays: { position: [-0.4, 1.3, 1.2], aim: [0.2, -0.7, 4.4], reach: 4, beam: 75, light: 0.6 },
    // The camera is inside the funnel, nearer its lower left wall than its
    // axis, and looks at the eye, so the eye is the centre of the screen
    // and the walls close around the view.
    camera: { position: [-0.25, -0.35, 1.5], target: [0, 0, -5], roll: 0, focus: 4 },
    // Drawn in the world, so the cloud passes in front of it. `width` is the
    // share of the screen width it spans from the camera above. It stands
    // on the camera's line of sight, in front of the eye; the solid water
    // opens in front of it, so a wave crosses it as grains only.
    title: { text: "Tuist Wrapped", position: [-0.18, -0.26, -0.2], width: 0.74, portraitWidth: 0.8 },
    params: {
      seed: 2026,
      // The funnel: its length and where its mouth is on the z axis (a
      // little in front of the camera: nearer water would stand beside the
      // camera, out of sight, and have to join the next formation from
      // behind it), its
      // radius at the mouth and at the eye and how the one tapers into the
      // other, how many turns it twists over its length, and how far its
      // axis meanders.
      length: 6.8,
      mouthZ: 0.7,
      mouthRadius: 1.4,
      eyeRadius: 0.7,
      taper: 0.75,
      twist: -0.6,
      snake: 0.04,
      // Swell: the main wave's height as a share of the radius, its crests
      // around and along the funnel, where it sits (radians), how sharp
      // its crests are, and the height of the smaller waves across it.
      swell: 0.34,
      swellArms: 3,
      swellTurns: 2,
      swellPhase: 2.5,
      peak: 1.5,
      chop: 0.09,
      // Ridges, the waves between the swell and the foam in size: their
      // height as a share of the radius, how many trains of them cross one
      // another, the shortest and the longest in world units, which way
      // they roll and how far one may turn from that (as for the foam
      // below), how sharp their crests are (1 a ridge line, above it
      // rounder), and how far a slow bend of the wall warps them (radians
      // of their phase).
      ridge: 0.18,
      ridges: 7,
      ridgeMin: 0.45,
      ridgeMax: 1.5,
      ridgeHeading: 0.95,
      ridgeSpread: 0.9,
      ridgePeak: 1,
      ridgeWarp: 1.2,
      // How far they gather the particles toward their crests (world
      // units for a slope of one), how much of the light the hollow
      // between two of them loses, and how much brighter the water on a
      // crest is.
      ridgeGather: 0.025,
      ridgeHollow: 0.85,
      ridgeFoam: 0.5,
      // Foam: how hard the surface is folded into bright lines (above
      // about 1 the lines double up), the shortest and longest wave doing
      // it in world units, how many there are, which way they roll (0
      // around the funnel, 1.57 straight down it; in between, the lines
      // swirl into the eye) and how far (radians) one may turn from that,
      // and how much brighter than the water the lines get.
      foam: 0.55,
      foamMin: 0.1,
      foamMax: 0.7,
      foamWaves: 24,
      foamHeading: 0.85,
      foamSpread: 1.1,
      foamContrast: 0.35,
      // How far the foam's waves lift the surface, as a share of the
      // radius, and the surface's thickness in world units.
      ripple: 0.045,
      thickness: 0.008,
      // How far behind the particles the solid water lies, as a share of
      // the radius.
      skin: 0.035,
      // How much of the light the water down in a trough loses to the
      // crests around it (0 none, 1 all of it).
      hollow: 0.85,
      // How much light the water between the foam gives back, as a share
      // of the foam's.
      water: 0.55,
      // The lip: the share of the points in a thin wave thrown across the
      // title, from where to where (x in the title's half widths and y in
      // its half heights from its centre, z in world units in front of
      // it), how far it bends off that line and how thick it is (both in
      // half heights), and the share of it that is spray.
      lip: 0,
      lipFrom: [-0.1, -0.8, 0.25],
      lipTo: [1.45, 0.95, 0.06],
      lipBend: 0.16,
      lipWidth: 0.075,
      lipSpray: 0.1,
      // Share of the points thrown off the crests, and how far.
      spray: 0.02,
      sprayHeight: 0.08,
    },
  },
  // The year as growth rings: the funnel's particles, settled into its
  // cross-section. The far end of the funnel becomes the bark, and its
  // wall follows the camera in and fills the rings inward from it.
  rings: {
    generator: "rings",
    position: [0, 0, -6],
    // The cut fills the screen and runs off its top and bottom, so the
    // camera is inside its outline: stretched to reach the sides of a wide
    // screen, and not at all on a tall one.
    scale: [1.5, 1, 1],
    portraitScaleX: 0.58,
    spin: 0.004,
    exposure: 1.2,
    // The pulse: a wave that runs out through the rings from the core, the
    // last of the whirlpool. `height` is how far it lifts them (world
    // units), `crests` how many radians of it a unit of radius holds,
    // `arms` how many arms it has around the core (0 makes rings of it,
    // more a spiral that turns), and `speed` how fast it runs, in radians
    // a second.
    pulse: { height: 0.035, crests: 13, arms: 2, speed: 0.5 },
    // The lamp stands at the camera's upper left, just in front of the
    // cut, and shines across its face, so every step, fold and wave of it
    // has a lit side and a dark one, and its light dies on the way down
    // into the core. Light from behind the camera lights them all alike,
    // which looks flat.
    lamp: { position: [-1.4, 0.9, 0.6], aim: [0.3, -0.2, 1.8], reach: 2.8, beam: 75 },
    // No shafts here: the rays go out on the way in from the vortex.
    rays: { position: [-0.4, 1.3, 1.2], aim: [0.2, -0.7, 4.4], reach: 4, beam: 75, light: 0 },
    camera: { position: [0, 0, -4.2], target: [0, 0, -6], roll: 0, focus: 1.8 },
    params: {
      seed: 2026,
      rings: 26,
      inner: 0.58,
      outer: 1.15,
      lump: 0.07,
      wiggle: 0.02,
      irregularity: 0.8,
      lineShare: 0.45,
      lineWidth: 0.0025,
      innerFade: 10,
      arcContrast: 0.55,
      // How much fainter the faintest rings are than the brightest (0 all
      // alike, 1 some of them gone).
      ringContrast: 0.55,
      halo: 0.05,
      haloWidth: 1.4,
      // The share of the particles, from the last, that are the outer
      // rings: in a morph they are the far end of the formation before,
      // and the first to take their place. It is the share of the funnel
      // that stays in the dark (one less the end of the vortex's `dark`).
      bark: 0.22,
      purpleRing: 0.72,
      // How purple the dust beside the purple ring's line is (0 a thin
      // purple line, 1 a purple band).
      purpleDust: 0,
      // How bright the purple ring's line is. Much above this it washes
      // out to pink.
      purpleShade: 0.4,
      cracks: 4,
      crackDepth: 1.3,
      crackWidth: 2.2,
      bowl: 1.2,
      // Fibres: the share of the dust between the lines that is drawn up
      // into thin strokes along the radius, like the rays of the wood, how
      // many strokes there are, how many rings the longest cross (most are
      // shorter than one), and how bright they are (as a share of a
      // line's).
      fibres: 0.6,
      fibreCount: 5000,
      fibreRings: 6,
      fibreShade: 0.95,
      // The share of the dust that lies on fine lines beside a ring's
      // line, fainter than it and at no regular distance from it.
      fineLines: 0.3,
      // Relief. Bands of `terraceRings` rings stand up to `terrace` world
      // units above or below the dish, with a step between them; a few
      // slow folds warp the face by up to `warp`; and a ring's line stands
      // `ridge` proud of the dust beside it.
      terrace: 0.045,
      terraceRings: 4,
      warp: 0.05,
      ridge: 0.006,
    },
  },
  // The machines that ran it: an aisle between two rows of Mac mini racks.
  // The trunk splits down its main crack and each half falls back into the
  // row of racks on its side, while the camera flies through the gap, and
  // scrolling on walks the camera down the aisle.
  racks: {
    generator: "racks",
    // Its grains are the size of the first place's, down the aisle too
    // (see `grain` above).
    grainReach: 3,
    // Its floor is this far below the axis the camera flies along, and the
    // near end of the aisle just behind the rings.
    position: [0, -1.9, -6.4],
    scale: [1, 1, 1],
    // On a tall screen the aisle is narrower, so the racks stay in sight.
    portraitScaleX: 0.5,
    spin: 0,
    // It has an up and a down: scrolling does not turn it about the axis.
    level: true,
    // The cloud does not whirl into it. The formation before it parts down
    // the middle, each half into the row on its side (see partTrunk in
    // scenes.js), and has come upright by then.
    parts: true,
    // Dimmer than its grains' size would have it: at the first place's
    // size they cover more of the picture than finer ones did.
    exposure: 0.58,
    // Lit this far from the camera, and dark beyond: the far end of the
    // aisle comes out of the dark as the camera walks toward it.
    dusk: [7, 13],
    // The walk: how many screens of scrolling it takes, and how far it
    // moves the camera.
    // It ends at the last of the three racks on either side, which is
    // then all that is left of the aisle ahead, with the dark past it.
    walk: { screens: 3, by: [0, 0, -9.3] },
    // The lamp goes with the camera, a little above it and ahead of it,
    // and shines down the aisle.
    lamp: { position: [0, 0.6, 1.5], aim: [0, -0.2, 4], reach: 8, beam: 85 },
    // The rays stand where they are, high behind the left-hand row and
    // down the aisle, and fall across it to its floor in narrow shafts
    // (`count`, in place of RENDER.rayCount). The racks stand in their
    // way: what gets into the aisle comes over the row and between its
    // shelves, and the minis cut their shadows out of it, in the air and
    // on the row across (see takeShadows in world-gl.js). The camera walks
    // in under them. Out here no wall ends a line of sight, so they are
    // kept faint, or the air between the racks turns grey.
    rays: { position: [-6, 7, 9], aim: [1.5, -1.9, 5], reach: 18, beam: 30, light: 0.4, count: 14 },
    camera: { position: [0, 0, -7.6], target: [0, 0, -12], roll: 0, focus: 2.6 },
    params: {
      seed: 2026,
      // World units to a metre of rack, half the aisle's width, how many
      // racks stand in a row and how many stand on top of each other, and
      // how high above the floor the eye is (see `position`). The racks
      // are six times life size: the visitor is the size of a cord's plug.
      size: 6,
      aisle: 2.3,
      racks: 3,
      tiers: 1,
      eye: 1.9,
      // How many shelves a rack has, three minis on each. The measured
      // model has four, with a cable manager under each and as much air
      // over a mini as the mini is high. Six fit the same frame without
      // the air and with a manager still under each, which is what makes
      // the racks look full; seven and eight have no room for one.
      shelves: 6,
      // An edge is worth a strip of its face this wide, in millimetres,
      // which is how bright the outlines are against the faces.
      outline: 10,
      // How densely the frame's faces and the minis are strewn, and how
      // wide a strip a cord is worth, in millimetres. The minis are most of
      // the cloud, and near enough solid; the frame is mostly its outlines.
      // With these, a little over half of a rack's particles are its
      // minis, a fifth its small things, and a tenth each its frame and
      // its cords. Fewer on the minis, and they stop reading as solid.
      frame: 0.3,
      minis: 10,
      cords: 50,
      // How many times as densely as the frame the small things are
      // strewn: plugs, latches, fingers, outlets, screws.
      detail: 4,
      // How much larger than life the ports are, so they read at this size.
      ports: 1.4,
      // The share of the minis that are busy: their status light, cords
      // and switch light are purple.
      busy: 0.3,
      // The floor: its share of the particles, how many lines it has and
      // how many of them are purple, how far past the aisle's sides they
      // reach, how far they bend, how high the floor rolls, and how far in
      // front of the aisle's near end it starts.
      floor: 0.1,
      floorLines: 46,
      floorPurple: 3,
      floorReach: 0.5,
      floorWave: 0.12,
      floorRelief: 0.03,
      floorAhead: 1.5,
    },
  },
  // The cache: an hourglass of grains that run through its waist (see the
  // hourglass in scenes.js), with the four figures of the cache on its
  // outline.
  cache: {
    generator: "hourglass",
    // Its grains are the size of the first place's (see `grain` above).
    grainReach: 3,
    // It stands past the far end of the aisle, where the racks' walk
    // ends, and the camera comes out of the aisle to it.
    position: [0, 0, -25.6],
    scale: [1, 1, 1],
    // On a tall screen it is a quarter as wide, which leaves room beside
    // it for the figures, and three quarters as long, which still runs it
    // off the top and the bottom of the screen.
    portraitScale: [0.24, 0.72, 0.48],
    spin: 0,
    level: true,
    // The cloud does not whirl into it. The racks' room is wrung into it
    // as one piece (see u_wring in shaders.js). Its far end is turned
    // about the aisle, `turn` radians at the very end and less back from
    // there, over the last `over` of its length: the racks beside the
    // camera stand as they are. Then it closes to a funnel that draws out
    // ahead of the camera and stands up as this. `end` is where along z
    // the far end of the room is, `length` how long the room is with its
    // floor, and `walls` how far from the aisle's middle the racks'
    // fronts are. The end does not stop at `turn`: it winds on, `spin`
    // radians a second, for as long as the page stays between the two.
    wrings: { end: -22.5, length: 17.6, walls: 2.6, turn: 2.6, over: 0.2, spin: 0.5 },
    exposure: 0.52,
    // All of it is lit.
    dusk: [30, 40],
    // How fast its grains run along their lines, in world units a second:
    // down through the waist.
    flow: -0.16,
    // The share of its light a grain keeps on the far side of it, behind
    // its sheet (0 for a sheet nothing shows through).
    far: 0.06,
    // The lamp stands level with the camera, to its left: from above, it
    // would leave the upper half, which faces down, in the dark.
    lamp: { position: [-2.4, 0.5, 0.2], aim: [0.2, 0, 3.6], reach: 9, beam: 70 },
    // No shafts here: it stands in the dark.
    rays: { position: [-3, 4, 1], aim: [0, 0, 3.6], reach: 8, beam: 40, light: 0 },
    camera: { position: [0, 0.1, -22], target: [0, 0, -25.6], roll: 0, focus: 3.4 },
    // Where the markers of its figures stand on its outline, in the order
    // of the page's: how far along its axis from the waist, as a share of
    // half its length, and on the left of it (-1) or the right (1).
    // It leans to the right, so there is the most room beside it above
    // the waist on the left and below it on the right: the other two
    // stand nearer the waist.
    markers: [
      { along: 0.26, side: -1 },
      { along: -0.14, side: -1 },
      { along: 0.14, side: 1 },
      { along: -0.26, side: 1 },
    ],
    params: {
      seed: 11,
      // How far its axis leans over to the right, in radians.
      tilt: 0.3,
      // How far its sheet is wrung about the axis besides, in radians at
      // either end: its folds curve through the waist.
      wrung: 0.91,
      // Half its length, how wide its waist is, and how far out a line
      // leans for a unit along the axis: the flare of its two ends. It is
      // long enough for both ends to be off the screen: an end in sight
      // shows its rim, where the outline curls over.
      half: 3,
      waist: 0.7,
      flare: 1,
      // Its folds: how deep they are, as a share of the waist, and how
      // much thinner the grains are in a trough than on a crest.
      folds: 0.42,
      gather: 0.9,
      // How much darker a trough is than a crest.
      contrast: 0.9,
      // How thick the sheet is.
      skin: 0.018,
      // The share of the grains on a second sheet inside the first, the
      // share on single lines, and how many of those there are.
      inner: 0.22,
      lines: 0.05,
      strands: 60,
      // The share that is loose around it, and how far from the sheet.
      dust: 0.05,
      dustSpread: 0.22,
      // Its purple stream: where round the waist the lines it runs on
      // cross it, in radians (a quarter turn is the middle of the side
      // toward the camera), and half its width, as a share of half the way
      // round. It is made of grains that stay purple and run down the
      // sheet with the rest, along its lines and through its twist, and it
      // sways `purpleSway` radians to either side on the way, which runs
      // down with it too.
      purpleAt: 1.57,
      purple: 0.065,
      purpleSway: 0.45,
    },
  },
  // Kura, the cache's servers round the world: a globe of dots with a town
  // of small bars on every region that served, which add up to what it
  // served (see the globe in scenes.js). The camera comes to the whole of
  // it first, and scrolling on takes it down to Europe, where the bars
  // rise, and then west all the way: over the Atlantic, across North
  // America and over the Pacific to Southeast Asia. Each region's figure
  // stands over its bars while the camera passes.
  globe: {
    generator: "globe",
    // Its grains are the size of the first place's, from far off and from
    // close to its ground alike (see `grain` above).
    grainReach: 3,
    lens: 0,
    // It stands on past the hourglass: the camera flies on through where
    // that stood.
    position: [0, 0, -33],
    scale: [1, 1, 1],
    spin: 0,
    level: true,
    // The hourglass does not whirl into it, and its grains do not fly to
    // it: it is drawn into it (see u_pour in shaders.js), all of it, and
    // nothing runs out of its ends. The scroll reels both its halves in
    // toward the waist, every grain along its own line, over the part of
    // the way here in `over`, which starts once the hourglass's figures
    // have gone. A grain lands on the globe where the hourglass's lines
    // meet it, between the two of `lands` along the hourglass's axis from
    // its waist, above it or below, drawn onto it over the last `reach`
    // of its way, and glides over the globe to its place from there,
    // which takes the one with the furthest to go as long as the grains
    // take to run `glide`. All three are in the hourglass's measures. So
    // the waist swells into the globe, which is covered from two bands,
    // a grain at a time, while the hourglass grows shorter from both
    // ends. Its solid body, which hides its far side, comes over `body`
    // of the way.
    pours: { over: [0.08, 0.97], lands: [0.25, 0.85], reach: 0.5, glide: 3.5, body: [0.3, 0.6] },
    exposure: 0.55,
    dusk: [30, 40],
    // The lamp stands up and to the left of the camera.
    lamp: { position: [-2.2, 1.6, 0.2], aim: [0, 0, 3.2], reach: 9, beam: 75 },
    // No shafts here either.
    rays: { position: [-3, 4, 1], aim: [0, 0, 3.6], reach: 8, beam: 40, light: 0 },
    camera: { position: [0, 0, -29.4], target: [0, 0, -33], roll: 0, focus: 3.2 },
    // Nothing pushes its dots about: it keeps a round outline.
    still: true,
    // The walk: from the whole globe, which stands to the right of the
    // section's words, down to Europe, and from there one sweep west round
    // the globe, which ends at Southeast Asia. Its keys are given from the
    // globe's middle, in radii (see stationed in stage.js). The camera
    // stands south of the ground it looks at, above it, and looks north
    // across it, with the ground's way up as its own (`above`): it tracks
    // west sideways at much the same height, and what it passes crosses
    // the screen from left to right. It stops at Europe only (`rest`).
    // The keys are closer together across North America, so the camera
    // passes it at half the pace it crosses the oceans at. Do not send it
    // back east, and do not have it climb between two continents. The
    // globe has grown four times by Europe (`grow`), so a bar is many
    // grains wide.
    // On a tall screen the globe stands in the upper half, over the words,
    // and the camera stays further off from the ground, so a continent's
    // regions fit across it (`tall`, `tallTarget`).
    // The keys' numbers follow from `lat`, `lon` and the regions below:
    // work them out again when those change.
    walk: {
      screens: 4,
      stills: [0, 0.22, 0.595, 1],
      path: [
        { at: 0, position: [-1.25, -1, 3.6], target: [-1.25, 0, 0], tall: [0, -1.9, 5.6], tallTarget: [0, -0.95, 0] },
        // Europe: EU West on the left, EU East on the right. It stops here.
        {
          at: 0.22,
          position: [-0.067, -0.402, 1.211],
          target: [-0.038, -0.018, 0.964],
          above: [-0.04, -0.018, 0.999],
          tall: [-0.1, -0.862, 1.466],
          tallTarget: [-0.038, -0.049, 0.911],
          grow: 4,
          rest: true,
        },
        // Over the Atlantic.
        {
          at: 0.33,
          position: [-0.842, -0.25, 1.048],
          target: [-0.439, 0.109, 0.853],
          above: [-0.455, 0.113, 0.883],
          tall: [-1.384, -0.758, 1.278],
          tallTarget: [-0.43, 0.065, 0.781],
          grow: 4,
        },
        // The east coast: US East, then US Central.
        {
          at: 0.45,
          position: [-1.275, 0.406, 0.411],
          target: [-0.669, 0.455, 0.525],
          above: [-0.694, 0.472, 0.544],
          tall: [-2.148, 0.308, 0.211],
          tallTarget: [-0.648, 0.397, 0.453],
          grow: 4,
        },
        // North America, which it passes more slowly: US West on the left, US Central on the right.
        {
          at: 0.595,
          position: [-1.145, 0.805, 0.042],
          target: [-0.613, 0.67, 0.328],
          above: [-0.635, 0.694, 0.339],
          tall: [-1.909, 0.972, -0.404],
          tallTarget: [-0.591, 0.604, 0.262],
          grow: 4,
        },
        // The west coast.
        {
          at: 0.74,
          position: [-0.786, 1.133, -0.243],
          target: [-0.425, 0.849, 0.172],
          above: [-0.44, 0.88, 0.178],
          tall: [-1.304, 1.513, -0.874],
          tallTarget: [-0.409, 0.777, 0.112],
          grow: 4,
        },
        // Over the Pacific.
        {
          at: 0.82,
          position: [0.168, 1.21, -0.67],
          target: [0.102, 0.951, -0.13],
          above: [0.106, 0.985, -0.135],
          tall: [0.255, 1.524, -1.418],
          tallTarget: [0.097, 0.87, -0.167],
          grow: 4,
        },
        // The western Pacific.
        {
          at: 0.9,
          position: [1.004, 0.627, -0.616],
          target: [0.703, 0.636, -0.18],
          above: [0.729, 0.659, -0.186],
          tall: [1.363, 0.586, -1.174],
          tallTarget: [0.665, 0.576, -0.202],
          grow: 4,
        },
        // Asia Pacific Southeast, which served little: the camera comes nearer.
        {
          at: 1,
          position: [1.166, -0.181, -0.192],
          target: [0.99, -0.002, 0.031],
          above: [1, -0.002, 0.031],
          tall: [1.366, -0.395, -0.46],
          tallTarget: [0.95, -0.016, 0.012],
          grow: 4,
        },
      ],
    },
    // The part of the walk over which the bars rise out of their regions.
    rises: [0.08, 0.2],
    // The markers of the regions' figures, in the order of the page's:
    // which region each stands over (`at`, an index into `regions`). A
    // figure shows while the camera passes its region: while the way from
    // the region to the camera is no further from straight up than the
    // angle this is the cosine of (`markersFacing`).
    markers: [{ at: 1 }, { at: 4 }, { at: 0 }, { at: 5 }, { at: 6 }],
    markersFacing: 0.2,
    params: {
      seed: 7,
      // The place on the world that faces the visitor: Europe, where the
      // walk starts, with the Atlantic and North America's east on its left.
      lat: 52,
      lon: 15,
      radius: 1,
      // The regions, and the terabytes each served. US East and South
      // America West have no published figure: a ring, no bar.
      // The two regions of the United States that have one have their bars
      // strewn over the land around them (`spread`: how far east and west,
      // and how far north and south, in radii), so the country is a field
      // of bars from coast to coast and not two towns.
      regions: [
        { lat: 45.52, lon: -122.99, tb: 67.3, spread: [0.13, 0.14] },
        { lat: 41.88, lon: -87.63, tb: 190.3, spread: [0.27, 0.12] },
        { lat: 38.75, lon: -77.67 },
        { lat: -33.45, lon: -70.67 },
        { lat: 48.86, lon: 2.35, tb: 124.0 },
        { lat: 52.23, lon: 21.01, tb: 58.5 },
        { lat: 1.35, lon: 103.82, tb: 1.4 },
      ],
      // The share of the points in the bars. A region has a bar for every
      // `tbPerBar` terabytes it served, and its bars' heights add up to
      // `barUnit` radii for each terabyte. A bar is `barWidth` wide, the
      // grid they stand on `barPitch` from cell to cell, and a town's edge
      // `barSpread` cells ragged. A bar lower than `barLow` of its town's
      // tallest is purple.
      bars: 0.14,
      tbPerBar: 2.5,
      barUnit: 0.012,
      barWidth: 0.011,
      barPitch: 0.021,
      barSpread: 2.2,
      barLow: 0.45,
      // The share in the rings round the regions' feet: a ring is
      // `ringMargin` wider than its town, or than the reach its bars are
      // strewn over, and `ringRadius` without one.
      rings: 0.012,
      ringRadius: 0.035,
      ringMargin: 0.006,
      // The share of the sea's dots that are kept, and how bright the land
      // and the sea are.
      sea: 0.18,
      landShade: 0.8,
      seaShade: 0.28,
      // How large its solid ball is, which hides its far side, as a share
      // of its radius.
      core: 0.985,
    },
  },
  // Selective testing: blinds (see the blinds in scenes.js). Thin lines of
  // grains run across the picture, and the scroll parts them in the
  // middle, where the section's words then stand.
  blinds: {
    generator: "blinds",
    // Its grains are the size of the first place's (see `grain` above).
    grainReach: 3,
    lens: 0,
    // It is the ground the globe's walk ends over, the way that ground
    // lies (`ground` in its parameters).
    position: [3.9981, -0.008, -32.8761],
    scale: [1, 1, 1],
    spin: 0,
    level: true,
    // Nothing pushes its grains about: a line stays a line.
    still: true,
    // The globe does not whirl into it, and its dots do not fly to it:
    // the globe is unrolled flat about the place the camera is over, and
    // the lines are made of that ground (see u_ground in shaders.js). The
    // globe lets go of its roundness over `flat` of the way here, while
    // the camera rises over it. A dot of the ground that is within `near`
    // of its place on a line, in world units, is combed into it: it
    // starts between the two of `gathers`, the left of the picture first,
    // and takes `span` of the way. The rest of the ground goes dark where
    // it is, over `fades`, and comes up on its line in the same order.
    // Keep the map beyond the last line until it has risen out of view.
    unrolls: { flat: [0.04, 0.5], fades: [0.44, 0.55], gathers: [0.36, 0.9], span: 0.25, near: 0.15 },
    exposure: 1,
    dusk: [30, 40],
    // The camera stays where it is while the scroll parts the lines. The
    // section's words come once they are parted (`reveal`).
    walk: { screens: 1.6, by: [0, 0, 0], reveal: [0.62, 0.88], stills: [1] },
    // The lamp stands at the camera and lights all of it alike.
    lamp: { position: [0, 0, 0.2], aim: [0, 0, 3.4], reach: 11, beam: 100 },
    // No shafts here.
    rays: { position: [-3, 4, 1], aim: [0, 0, 3.6], reach: 8, beam: 40, light: 0 },
    // The camera is straight in front of the lines, which run across the
    // picture: the way the globe's walk was going is up it. The picture
    // is 3.54 high there, and 6.29 wide on a screen of 16 to 9.
    camera: {
      position: [7.3964, -0.0148, -32.7707],
      target: [3.9981, -0.008, -32.8761],
      above: [-0.0232, 0.6162, 0.7872],
      roll: 0,
      focus: 3.4,
    },
    // How the lines are parted (see `slatted` in shaders.js).
    parting: {
      // The part of the walk that parts them.
      over: [0.06, 0.7],
      // The opening: half its width, as a share of half the picture's,
      // half its height, in world units, and how round it is (the higher,
      // the longer and finer its two ends). On a tall screen it is wider
      // than the picture, higher and rounder, so the words fit in it.
      width: 0.84,
      height: 0.86,
      round: 1.5,
      tall: { width: 1.2, height: 1.25, round: 0.8 },
      // How many times brighter the lines are where they lie closest,
      // along the opening's edges.
      light: 2.4,
      // The lines along the opening's edges sway: how far, in world
      // units, how long the sway is along a line, how fast it turns, in
      // radians a second, and the share of it a line far from the
      // opening has. And how much scrolling hurries it on, or back.
      sway: { height: 0.045, length: 3.4, pace: 0.8, rest: 0.12 },
      scroll: 1,
    },
    params: {
      seed: 29,
      // How much of the picture the lines cover, across and up it, which
      // is more than any screen shows, how far apart they lie, and how
      // thick one is.
      size: [9, 4.6],
      pitch: 0.062,
      thick: 0.0006,
      // The share of distant globe dots that fill gaps between local ones.
      fill: 0.14,
      // How bright the dimmest line and the brightest are, and how much
      // of its light a line loses along its dimmer stretches.
      shade: [0.2, 0.75],
      streak: 0.7,
      // The share of the lines that have a stretch of purple, and how
      // short and how long that is.
      purple: 0.16,
      purpleLength: [0.8, 2.6],
      // The ground the lines lie on, which is the globe's, unrolled flat
      // about the place its walk ends over: the way up there, which is
      // toward the camera, the ways across it and ahead over it, which
      // are across the picture and up it, and the globe's radius by then.
      // The place's position and camera follow from these: work them out
      // again when the globe's walk changes.
      ground: {
        up: [0.9995, -0.002, 0.031],
        across: [0.0207, 0.7876, -0.6159],
        ahead: [-0.0232, 0.6162, 0.7872],
        size: 4,
      },
    },
  },

  // Flaky tests: the blinds gather into parallel traces. The bottom
  // line and the tallest peak are measured in screen heights.
  signal: {
    signal: { baseline: 0.91, height: 0.175, density: 0.15 },
  },

  // The traces form an hourglass as the camera closes in on its neck.
  sand: {
    sand: { zoom: 2.65, speed: 1.1, density: 0.45 },
  },

  // The sand gathers into Xcode. Hold it briefly before the marks part.
  systems: {
    systems: { split: [0.1, 0.9], density: 0.052 },
    walk: { screens: 2, by: [0, 0, 0], stills: [1] },
  },

  // The final formation divides a smaller point budget between the illustrated tiles.
  recap: {
    generator: "recap",
    params: {
      vortex: 44000,
      rings: 23000,
      mini: 18000,
      globe: 32000,
      cache: 27000,
      signal: 5500,
      blinds: 8000,
      systems: 12000,
      sand: 17000,
    },
  },
};

/*
 * Playground controls: [path, min, max, step]. Paths under `params` rebuild
 * the place's point cloud; everything else applies on the next frame.
 */
export const CONTROLS = {
  render: [
    ["fov", 30, 90, 1],
    ["travelFov", 0, 40, 1],
    ["pointSize", 0.5, 4, 0.05],
    ["exposure", 0.1, 2, 0.05],
    ["density", 0.1, 1, 0.05],
    ["aperture", 0, 0.1, 0.001],
    ["maxBlur", 0.01, 0.2, 0.005],
    ["fog", 0, 0.6, 0.01],
    ["fogStart", 0, 8, 0.1],
    ["wave", 0, 0.2, 0.005],
    ["waveSpeed", 0, 2, 0.05],
    ["sway", 0, 0.5, 0.01],
    ["parallax", 0, 0.8, 0.01],
    ["lightPointer", 0, 1.5, 0.05],
    ["bodyDepth", 0, 1, 0.02],
    ["shadowSlack", 0, 0.4, 0.01],
    ["shadowSide", -1, 1, 1],
    ["pointerForce", 0, 0.2, 0.005],
    ["pointerRadius", 0.05, 0.6, 0.01],
    ["damping", 1, 12, 0.5],
    ["stagger", 0, 0.9, 0.05],
    ["flight.0", 0.05, 1, 0.05],
    ["flight.1", 0.05, 1, 0.05],
    ["lead", 0, 4, 0.1],
    ["turbulence", 0, 1, 0.01],
    ["swirl", -1, 1, 2],
    ["veil", 0, 1, 0.01],
    ["veilSize", 0.002, 0.05, 0.001],
    ["scrollSpin", -3, 3, 0.05],
    ["scrollWave", 0, 10, 0.1],
    ["fieldIdle", 0, 1, 0.01],
    ["fieldScroll", 0, 1, 0.01],
    ["fieldPointer", 0, 1, 0.01],
    ["fieldStrength", 0, 3, 0.05],
    ["fieldFrequency", 0.1, 3, 0.05],
    ["fieldSpeed", 0, 1, 0.01],
    ["fieldDecay", 0.1, 2, 0.05],
    ["scrollFov", 0, 30, 1],
    ["solid", 0, 1, 1],
    ["grain", 0.002, 0.06, 0.001],
    ["grainMax", 0.001, 0.05, 0.001],
    ["grainLight", 0.2, 4, 0.05],
    ["dust", 0, 1, 0.05],
    ["dustTrough", 0, 1, 0.05],
    ["dustLight", 0, 6, 0.1],
    ["dustCell", 1.5, 8, 0.1],
    ["focusNear", 0.3, 4, 0.05],
    ["lensBlur", 0, 0.15, 0.002],
    ["lensMax", 0.005, 0.1, 0.001],
    ["discs", 0, 0.3, 0.005],
    ["discLight", 0.5, 12, 0.1],
    ["discCover", 0, 1, 0.05],
    ["lampSpill", 0, 1, 0.01],
    ["lampFill", 0, 1, 0.01],
    ["lampFlash", 0, 6, 0.1],
    ["lampRough", 0, 1.5, 0.05],
    ["lampShadow", 0, 1, 0.05],
    ["rayAir", 0, 6, 0.05],
    ["rayPatch", 0, 3, 0.05],
    ["rayShade", 0, 1, 0.05],
    ["raySoft", 0.02, 1, 0.02],
    ["rayCount", 1, 60, 1],
    ["rayDark", 0.2, 0.8, 0.01],
    ["rayDrift", 0, 0.3, 0.005],
    ["rayNear", 0, 2, 0.05],
    ["rayFar", 2, 12, 0.25],
    ["duskNear", 1, 12, 0.1],
    ["duskFar", 1, 14, 0.1],
    ["glow", 0, 3, 0.05],
    ["glowWide", 0, 3, 0.05],
  ],
  vortex: [
    ["scale.0", 0.6, 2.5, 0.05],
    ["scale.1", 0.3, 1.5, 0.05],
    ["streak.width", 0, 0.3, 0.005],
    ["streak.at", 0, 6.28, 0.02],
    ["streak.light", 0, 1, 0.05],
    ["streak.after.0", 0, 10, 0.5],
    ["streak.after.1", 1, 30, 0.5],
    ["dark.0", 0, 1, 0.01],
    ["dark.1", 0, 1, 0.01],
    ["turn", -3.14, 3.14, 0.02],
    ["stream.0", 0, 0.2, 0.002],
    ["stream.1", -0.5, 0.5, 0.01],
    ["streamScroll", 0, 20, 0.5],
    ["hold", 0, 0.9, 0.02],
    ["exposure", 0.2, 3, 0.05],
    ["lamp.position.0", -3, 3, 0.05],
    ["lamp.position.1", -3, 3, 0.05],
    ["lamp.position.2", -3, 8, 0.05],
    ["lamp.aim.0", -3, 3, 0.05],
    ["lamp.aim.1", -3, 3, 0.05],
    ["lamp.aim.2", 0, 8, 0.1],
    ["lamp.reach", 0.5, 12, 0.1],
    ["lamp.beam", 10, 90, 1],
    ["rays.position.0", -4, 4, 0.05],
    ["rays.position.1", -4, 4, 0.05],
    ["rays.position.2", -8, 4, 0.1],
    ["rays.aim.0", -3, 3, 0.05],
    ["rays.aim.1", -3, 3, 0.05],
    ["rays.aim.2", 0, 10, 0.1],
    ["rays.reach", 0.5, 14, 0.1],
    ["rays.beam", 5, 89, 1],
    ["rays.light", 0, 1, 0.05],
    ["camera.position.0", -2, 2, 0.05],
    ["camera.position.1", -2, 2, 0.05],
    ["camera.position.2", -2, 3, 0.05],
    ["camera.target.0", -2, 2, 0.05],
    ["camera.target.1", -2, 2, 0.05],
    ["camera.target.2", -8, 0, 0.1],
    ["camera.roll", -30, 30, 1],
    ["camera.focus", 1, 14, 0.1],
    ["title.position.0", -2, 2, 0.01],
    ["title.position.1", -2, 2, 0.01],
    ["title.position.2", -6, 0.5, 0.05],
    ["title.width", 0.3, 0.95, 0.01],
    ["params.seed", 1, 9999, 1],
    ["params.length", 6, 30, 0.5],
    ["params.mouthRadius", 1, 5, 0.05],
    ["params.eyeRadius", 0.2, 2.5, 0.05],
    ["params.taper", 0.3, 2, 0.05],
    ["params.twist", -3, 3, 0.05],
    ["params.snake", 0, 0.6, 0.01],
    ["params.swell", 0, 0.6, 0.01],
    ["params.swellArms", 0, 6, 1],
    ["params.swellTurns", -4, 4, 1],
    ["params.swellPhase", 0, 6.28, 0.02],
    ["params.peak", 0.6, 3, 0.05],
    ["params.chop", 0, 0.3, 0.005],
    ["params.ridge", 0, 0.3, 0.005],
    ["params.ridges", 1, 16, 1],
    ["params.ridgeMin", 0.2, 2, 0.05],
    ["params.ridgeMax", 0.4, 4, 0.05],
    ["params.ridgeHeading", 0, 1.57, 0.01],
    ["params.ridgeSpread", 0, 3.14, 0.02],
    ["params.ridgePeak", 0.6, 2, 0.05],
    ["params.ridgeWarp", 0, 4, 0.05],
    ["params.ridgeGather", 0, 0.06, 0.001],
    ["params.ridgeHollow", 0, 1, 0.05],
    ["params.ridgeFoam", 0, 1.5, 0.05],
    ["params.foam", 0, 3, 0.05],
    ["params.foamMin", 0.05, 1, 0.01],
    ["params.foamMax", 0.2, 4, 0.05],
    ["params.foamWaves", 1, 40, 1],
    ["params.foamHeading", 0, 1.57, 0.01],
    ["params.foamSpread", 0, 3.14, 0.02],
    ["params.foamContrast", 0.02, 1, 0.01],
    ["params.ripple", 0, 0.2, 0.005],
    ["params.thickness", 0, 0.1, 0.002],
    ["params.skin", 0, 0.2, 0.005],
    ["params.hollow", 0, 1, 0.05],
    ["params.water", 0, 1, 0.01],
    ["params.lip", 0, 0.05, 0.001],
    ["params.lipFrom.0", -2, 2, 0.01],
    ["params.lipFrom.1", -2, 2, 0.01],
    ["params.lipFrom.2", 0, 1, 0.01],
    ["params.lipTo.0", -2, 2, 0.01],
    ["params.lipTo.1", -2, 2, 0.01],
    ["params.lipTo.2", 0, 1, 0.01],
    ["params.lipBend", 0, 0.5, 0.01],
    ["params.lipWidth", 0.01, 0.4, 0.005],
    ["params.lipSpray", 0, 0.5, 0.01],
    ["params.spray", 0, 0.3, 0.005],
    ["params.sprayHeight", 0, 0.5, 0.01],
  ],
  rings: [
    ["position.2", -20, -2, 0.1],
    ["camera.position.2", -20, 0, 0.1],
    ["pulse.height", 0, 0.2, 0.005],
    ["pulse.crests", 0, 40, 0.5],
    ["pulse.arms", 0, 6, 1],
    ["pulse.speed", -3, 3, 0.05],
    ["camera.focus", 1, 10, 0.1],
    ["spin", -0.1, 0.1, 0.002],
    ["exposure", 0.2, 3, 0.05],
    ["lamp.position.0", -3, 3, 0.05],
    ["lamp.position.1", -3, 3, 0.05],
    ["lamp.position.2", -3, 8, 0.05],
    ["lamp.aim.0", -3, 3, 0.05],
    ["lamp.aim.1", -3, 3, 0.05],
    ["lamp.aim.2", 0, 8, 0.1],
    ["lamp.reach", 0.5, 12, 0.1],
    ["lamp.beam", 10, 90, 1],
    ["rays.position.0", -4, 4, 0.05],
    ["rays.position.1", -4, 4, 0.05],
    ["rays.position.2", -8, 4, 0.1],
    ["rays.aim.0", -3, 3, 0.05],
    ["rays.aim.1", -3, 3, 0.05],
    ["rays.aim.2", 0, 10, 0.1],
    ["rays.reach", 0.5, 14, 0.1],
    ["rays.beam", 5, 89, 1],
    ["rays.light", 0, 1, 0.05],
    ["params.seed", 1, 9999, 1],
    ["params.rings", 6, 60, 1],
    ["params.inner", 0.2, 0.9, 0.01],
    ["params.outer", 0.8, 1.6, 0.01],
    ["params.lump", 0, 0.12, 0.005],
    ["params.wiggle", 0, 0.04, 0.001],
    ["params.irregularity", 0, 1, 0.05],
    ["params.lineShare", 0, 1, 0.02],
    ["params.lineWidth", 0.001, 0.02, 0.0005],
    ["params.innerFade", 1, 16, 1],
    ["params.arcContrast", 0, 1, 0.05],
    ["params.ringContrast", 0, 1, 0.05],
    ["params.halo", 0, 0.3, 0.01],
    ["params.bark", 0.05, 0.6, 0.01],
    ["params.purpleRing", 0, 1, 0.02],
    ["params.purpleDust", 0, 1, 0.05],
    ["params.purpleShade", 0, 1, 0.05],
    ["params.cracks", 0, 5, 1],
    ["params.crackDepth", 0.2, 1.6, 0.05],
    ["params.crackWidth", 0.2, 3, 0.05],
    ["params.bowl", 0, 3, 0.05],
    ["params.fibres", 0, 1, 0.05],
    ["params.fibreCount", 100, 8000, 100],
    ["params.fibreRings", 1, 12, 1],
    ["params.fineLines", 0, 1, 0.05],
    ["params.fibreShade", 0, 1, 0.05],
    ["params.terrace", 0, 0.2, 0.005],
    ["params.terraceRings", 1, 12, 1],
    ["params.warp", 0, 0.3, 0.005],
    ["params.ridge", 0, 0.03, 0.001],
  ],
  racks: [
    ["grainReach", 1, 4, 0.1],
    ["position.1", -3, 0, 0.05],
    ["position.2", -20, -2, 0.1],
    ["camera.position.2", -20, 0, 0.1],
    ["camera.focus", 1, 10, 0.1],
    ["walk.by.2", -14, 0, 0.5],
    ["exposure", 0.2, 3, 0.05],
    ["dusk.0", 1, 12, 0.5],
    ["dusk.1", 2, 20, 0.5],
    ["lamp.position.0", -3, 3, 0.05],
    ["lamp.position.1", -3, 3, 0.05],
    ["lamp.position.2", -3, 8, 0.05],
    ["lamp.aim.0", -3, 3, 0.05],
    ["lamp.aim.1", -3, 3, 0.05],
    ["lamp.aim.2", 0, 8, 0.1],
    ["lamp.reach", 0.5, 12, 0.1],
    ["lamp.beam", 10, 90, 1],
    ["rays.position.0", -6, 6, 0.1],
    ["rays.position.1", -2, 10, 0.1],
    ["rays.position.2", -4, 12, 0.1],
    ["rays.aim.0", -3, 3, 0.05],
    ["rays.aim.1", -3, 3, 0.05],
    ["rays.aim.2", 0, 10, 0.1],
    ["rays.reach", 0.5, 20, 0.5],
    ["rays.beam", 5, 89, 1],
    ["rays.light", 0, 1, 0.05],
    ["rays.count", 1, 30, 1],
    ["params.seed", 1, 9999, 1],
    ["params.size", 1, 8, 0.1],
    ["params.aisle", 0.5, 3, 0.05],
    ["params.racks", 1, 8, 1],
    ["params.tiers", 1, 3, 1],
    ["params.shelves", 1, 8, 1],
    ["params.detail", 0, 12, 0.5],
    ["params.eye", 0, 4, 0.05],
    ["params.outline", 0, 20, 0.5],
    ["params.frame", 0, 3, 0.05],
    ["params.minis", 0, 20, 0.5],
    ["params.cords", 0, 120, 2],
    ["params.ports", 1, 3, 0.05],
    ["params.busy", 0, 1, 0.05],
    ["params.floor", 0, 0.5, 0.01],
    ["params.floorLines", 4, 120, 1],
    ["params.floorPurple", 0, 12, 1],
    ["params.floorReach", 0, 2, 0.05],
    ["params.floorWave", 0, 0.5, 0.01],
    ["params.floorRelief", 0, 0.2, 0.005],
    ["params.floorAhead", 0, 4, 0.1],
  ],
  cache: [
    ["exposure", 0.2, 3, 0.05],
    ["grainReach", 1, 4, 0.1],
    ["flow", -1, 1, 0.02],
    ["far", 0, 1, 0.01],
    ["position.0", -3, 3, 0.05],
    ["position.1", -3, 3, 0.05],
    ["position.2", -30, -14, 0.1],
    ["camera.position.1", -3, 3, 0.05],
    ["camera.position.2", -26, -12, 0.1],
    ["camera.focus", 1, 10, 0.1],
    ["lamp.position.0", -6, 6, 0.1],
    ["lamp.position.1", -6, 6, 0.1],
    ["lamp.position.2", -3, 8, 0.1],
    ["lamp.reach", 0.5, 20, 0.1],
    ["lamp.beam", 10, 90, 1],
    ["markers.0.along", -1, 1, 0.02],
    ["markers.1.along", -1, 1, 0.02],
    ["markers.2.along", -1, 1, 0.02],
    ["markers.3.along", -1, 1, 0.02],
    ["params.seed", 1, 9999, 1],
    ["params.tilt", -0.8, 0.8, 0.01],
    ["params.wrung", -2, 2, 0.02],
    ["params.half", 0.5, 6, 0.05],
    ["params.waist", 0.05, 2, 0.01],
    ["params.flare", 0.1, 2, 0.01],
    ["params.folds", 0, 0.8, 0.01],
    ["params.gather", 0, 1, 0.01],
    ["params.contrast", 0, 1, 0.01],
    ["params.skin", 0, 0.2, 0.002],
    ["params.inner", 0, 0.6, 0.01],
    ["params.lines", 0, 0.6, 0.01],
    ["params.strands", 1, 300, 1],
    ["params.dust", 0, 0.4, 0.01],
    ["params.dustSpread", 0, 1, 0.01],
    ["params.purpleAt", 0, 6.28, 0.02],
    ["params.purple", 0, 0.5, 0.005],
    ["params.purpleSway", 0, 1.5, 0.02],
  ],
  globe: [
    ["exposure", 0.2, 3, 0.05],
    ["grainReach", 1, 4, 0.1],
    ["pours.lands.0", -1, 1.5, 0.05],
    ["pours.lands.1", -1, 1.5, 0.05],
    ["pours.reach", 0.1, 2, 0.05],
    ["pours.glide", 0.5, 6, 0.1],
    ["position.2", -45, -28, 0.1],
    ["rises.0", 0, 1, 0.01],
    ["rises.1", 0, 1, 0.01],
    ["lamp.position.0", -6, 6, 0.1],
    ["lamp.position.1", -6, 6, 0.1],
    ["lamp.reach", 0.5, 20, 0.1],
    ["params.lat", -90, 90, 1],
    ["params.lon", -180, 180, 1],
    ["markersFacing", 0, 0.8, 0.02],
    ["params.bars", 0, 0.4, 0.005],
    ["params.tbPerBar", 0.5, 20, 0.5],
    ["params.barUnit", 0.001, 0.05, 0.001],
    ["params.barWidth", 0.002, 0.05, 0.001],
    ["params.barPitch", 0.004, 0.06, 0.001],
    ["params.barSpread", 0, 6, 0.1],
    ["params.barLow", 0, 1, 0.05],
    ["params.rings", 0, 0.1, 0.002],
    ["params.ringRadius", 0.01, 0.2, 0.005],
    ["params.ringMargin", 0, 0.1, 0.002],
    ["params.sea", 0, 1, 0.01],
    ["params.landShade", 0, 1.5, 0.05],
    ["params.seaShade", 0, 1.5, 0.05],
    ["params.core", 0.8, 1, 0.005],
  ],
  blinds: [
    ["exposure", 0.2, 3, 0.05],
    ["grainReach", 1, 4, 0.1],
    ["unrolls.near", 0, 2, 0.05],
    ["walk.reveal.0", 0, 1, 0.01],
    ["walk.reveal.1", 0, 1, 0.01],
    ["parting.over.0", 0, 1, 0.01],
    ["parting.over.1", 0, 1, 0.01],
    ["parting.width", 0.3, 1.5, 0.01],
    ["parting.height", 0.2, 1.6, 0.01],
    ["parting.round", 0.3, 3, 0.05],
    ["parting.light", 1, 5, 0.1],
    ["parting.sway.height", 0, 0.3, 0.005],
    ["parting.sway.length", 0.5, 8, 0.1],
    ["parting.sway.pace", -4, 4, 0.05],
    ["parting.sway.rest", 0, 1, 0.02],
    ["parting.scroll", 0, 5, 0.1],
    ["params.pitch", 0.02, 0.15, 0.002],
    ["params.thick", 0, 0.01, 0.0002],
    ["params.fill", 0, 1, 0.01],
    ["params.shade.0", 0, 1, 0.02],
    ["params.shade.1", 0, 1.5, 0.02],
    ["params.streak", 0, 1, 0.05],
    ["params.purple", 0, 0.6, 0.02],
  ],
  signal: [
    ["signal.baseline", 0.75, 0.98, 0.01],
    ["signal.height", 0, 0.3, 0.005],
    ["signal.density", 0.02, 1, 0.01],
  ],
  sand: [
    ["sand.zoom", 1, 3.2, 0.05],
    ["sand.speed", 0, 2, 0.05],
    ["sand.density", 0.01, 1, 0.01],
  ],
};
